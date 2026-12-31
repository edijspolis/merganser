//! Finds the commit that broke something: git picks one in the middle, you say whether it works, and so on.

use gix::ObjectId;

use super::cli::{self, git, look};
use super::repo::Repo;
use super::{ops, stashes, Fault, FaultKind, Outcome};

/// What someone found out about a commit.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mark {
    Works,
    Broken,
    /// It can't be tried.
    Skip,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Hunt {
    pub broken: Option<ObjectId>,
    pub works: Vec<ObjectId>,
    pub skipped: Vec<ObjectId>,
    /// The commit to try now.
    pub at: Option<ObjectId>,
    /// How many commits may still be the one, and about how many more have to be tried.
    pub left: u32,
    pub steps: u32,
    pub found: Option<ObjectId>,
    /// It is one of these, but none of them can be tried.
    pub either: Vec<ObjectId>,
    /// The branch or commit this began on.
    pub home: String,
    /// There is an answer to take back.
    pub back: bool,
}

/// The name of the stash with what was changed before it began.
pub const ASIDE: &str = "Before looking for what broke";

fn note(repo: &Repo, name: &str) -> String {
    std::fs::read_to_string(repo.git_dir.join(name)).unwrap_or_default()
}

pub fn under_way(repo: &Repo) -> bool {
    repo.git_dir.join("BISECT_START").exists()
}

/// The words that are used for broken and for working commits, as git lets you choose others.
fn words(repo: &Repo) -> (String, String) {
    let text = note(repo, "BISECT_TERMS");
    let mut lines = text.lines().map(str::trim).filter(|l| !l.is_empty()).map(String::from);
    (lines.next().unwrap_or("bad".into()), lines.next().unwrap_or("good".into()))
}

/// Undoes how git wrote down several names in one line: `'a' 'it'\''s'`.
fn names(line: &str) -> Vec<String> {
    let (mut all, mut now, mut inside, mut chars) = (Vec::new(), None::<String>, false, line.trim().chars());
    while let Some(c) = chars.next() {
        match c {
            '\'' => {
                inside = !inside;
                now.get_or_insert_default();
            }
            '\\' if !inside => now.get_or_insert_default().extend(chars.next()),
            ' ' if !inside => all.extend(now.take()),
            c => now.get_or_insert_default().push(c),
        }
    }
    all.extend(now);
    all
}

/// What comes after `# first bad commit: [` in the log. Git 2.56 puts quotes around the word, as in `# first 'bad' commit: [`.
fn verdict<'a>(line: &'a str, says: &str, bad: &str) -> Option<&'a str> {
    let rest = line.strip_prefix("# ")?.strip_prefix(says)?.strip_prefix(' ')?;
    let rest = rest.strip_prefix(bad).or_else(|| rest.strip_prefix('\'')?.strip_prefix(bad)?.strip_prefix('\''))?;
    rest.strip_prefix(" commit: [")
}

/// Where the search stands. Nothing, when there is none.
pub fn read(repo: &Repo) -> Outcome<Option<Hunt>> {
    if !under_way(repo) {
        return Ok(None);
    }
    let (bad, good) = words(repo);
    let mut hunt = Hunt { home: note(repo, "BISECT_START").trim().trim_start_matches("refs/heads/").into(), ..Hunt::default() };
    let refs = cli::done(look(&repo.root).args(["for-each-ref", "--format=%(objectname) %(refname)", "refs/bisect"]), None)?.text();
    for (id, name) in refs.lines().filter_map(|l| l.split_once(" refs/bisect/")) {
        let Ok(id) = ObjectId::from_hex(id.as_bytes()) else { continue };
        if name == bad {
            hunt.broken = Some(id);
        } else if name.starts_with(&format!("{good}-")) {
            hunt.works.push(id);
        } else if name.starts_with("skip-") {
            hunt.skipped.push(id);
        }
    }
    let log = note(repo, "BISECT_LOG");
    hunt.back = steps(&log).1.is_some();
    // what git found out last is at the end
    let about = |line: &str, says: &str| ObjectId::from_hex(verdict(line, says, &bad)?.split(|c: char| !c.is_ascii_hexdigit()).next()?.as_bytes()).ok();
    for line in log.lines().rev().take_while(|l| l.starts_with('#')) {
        hunt.found = hunt.found.or(about(line, "first"));
        hunt.either.extend(about(line, "possible first"));
    }
    hunt.at = repo.head(&repo.gix()?)?.id;
    if hunt.broken.is_some() && !hunt.works.is_empty() {
        let vars = cli::done(&mut range(repo, &hunt, &["--bisect-vars"]), None)?.text();
        hunt.left = vars.lines().find_map(|l| l.strip_prefix("bisect_all=")?.trim_matches('\'').parse().ok()).unwrap_or(0);
        // each try halves what is left
        hunt.steps = (u32::BITS - hunt.left.saturating_sub(1).leading_zeros()).max(1);
    }
    Ok(Some(hunt))
}

fn range(repo: &Repo, hunt: &Hunt, how: &[&str]) -> std::process::Command {
    let mut c = look(&repo.root);
    c.arg("rev-list").args(how);
    if repo.git_dir.join("BISECT_FIRST_PARENT").exists() {
        c.arg("--first-parent");
    }
    c.args(hunt.broken.iter().map(ToString::to_string)).arg("--not").args(hunt.works.iter().map(ToString::to_string));
    c.arg("--").args(names(&note(repo, "BISECT_NAMES")));
    c
}

/// The commits that may still be the one.
pub fn suspects(repo: &Repo, hunt: &Hunt) -> Outcome<Vec<ObjectId>> {
    if let Some(id) = hunt.found {
        return Ok(vec![id]);
    }
    if !hunt.either.is_empty() {
        return Ok(hunt.either.clone());
    }
    if hunt.broken.is_none() || hunt.works.is_empty() {
        return Ok(Vec::new());
    }
    let out = cli::done(&mut range(repo, hunt, &[]), None)?.out;
    Ok(out.split(|b| *b == b'\n').filter_map(|l| ObjectId::from_hex(l).ok()).collect())
}

/// Begins between a commit that worked and one that is broken.
pub fn start(repo: &Repo, works: ObjectId, broken: ObjectId, stash_first: bool) -> Outcome<()> {
    repo.nothing_under_way()?;
    let (works, broken) = (works.to_string(), broken.to_string());
    if works == broken || !cli::run(look(&repo.root).args(["merge-base", &works, &broken]), None)?.ok() {
        return Err(Fault::other("There is nothing between these two commits."));
    }
    if cli::run(look(&repo.root).args(["merge-base", "--is-ancestor", &broken, &works]), None)?.ok() {
        return Err(Fault::other("The broken commit is older than the one that works, so there is nothing in between that broke it."));
    }
    let stashed = if stash_first { ops::stash(repo, ASIDE)? } else { None };
    let ran = cli::run(git(&repo.root).args(["bisect", "start", &broken, &works]), None)?;
    if !ran.ok() && ran.code != 2 {
        cli::run(git(&repo.root).args(["bisect", "reset"]), None)?;
        if let Some(id) = stashed {
            stashes::bring_back(repo, id, false)?;
        }
        return Err(fault(&ran));
    }
    Ok(())
}

fn fault(ran: &cli::Ran) -> Fault {
    let fault = Fault::from_git(&ran.printed());
    if fault.detail.contains("The merge base ") {
        return Fault { message: "The commit where the two sides part is broken, too, so it was repaired on the working side and not broken on yours.".into(), ..fault };
    }
    fault
}

fn expect(repo: &Repo) -> Outcome<()> {
    if under_way(repo) {
        Ok(())
    } else {
        Err(Fault::new(FaultKind::Stale, "Nobody is looking for a broken commit here any more."))
    }
}

/// Says what is known about a commit, and goes to the next one to try.
pub fn mark(repo: &Repo, id: ObjectId, mark: Mark, stash_first: bool) -> Outcome<()> {
    expect(repo)?;
    let (bad, good) = words(repo);
    if stash_first {
        ops::stash(repo, ASIDE)?;
    }
    let word = match mark {
        Mark::Works => &good,
        Mark::Broken => &bad,
        Mark::Skip => "skip",
    };
    let ran = cli::run(git(&repo.root).args(["bisect", word, &id.to_string()]), None)?;
    // 2 says that only commits are left that can't be tried
    if ran.ok() || ran.code == 2 {
        Ok(())
    } else {
        Err(fault(&ran))
    }
}

/// The commands git wrote down, and where the last answer begins, if one was given since the start.
fn steps(log: &str) -> (Vec<&str>, Option<usize>) {
    let all: Vec<&str> = log.lines().filter(|l| l.starts_with("git bisect ")).collect();
    let last = all.last().copied().filter(|l| !l.starts_with("git bisect start"));
    // an answer is there twice when changed files were in the way the first time
    let from = last.map(|l| all.iter().rposition(|o| *o != l).map_or(0, |i| i + 1));
    (all, from)
}

/// Takes the last answer back.
pub fn back(repo: &Repo) -> Outcome<()> {
    expect(repo)?;
    let log = note(repo, "BISECT_LOG");
    let (all, last) = steps(&log);
    let last = last.ok_or_else(|| Fault::other("There is no answer to take back."))?;
    let clean = cli::run(look(&repo.root).args(["diff", "--quiet", "HEAD"]), None)?.ok();
    if !clean {
        // git would stop halfway, with half of the answers gone
        return Err(Fault::new(FaultKind::LocalChanges, "Your uncommitted changes are in the way. Commit or stash them first."));
    }
    let (dir, terms) = (ops::scratch(repo)?, note(repo, "BISECT_TERMS"));
    let file = dir.0.join("log");
    std::fs::write(&file, all[..last].join("\n") + "\n")?;
    let home = note(repo, "BISECT_START");
    let ran = cli::run(git(&repo.root).args(["bisect", "replay"]).arg(&file), None)?;
    if !under_way(repo) {
        return Err(fault(&ran));
    }
    if note(repo, "BISECT_START") != home {
        // git 2.56 takes the commit that was tried last for where it began
        std::fs::write(repo.git_dir.join("BISECT_START"), home)?;
    }
    if !repo.git_dir.join("BISECT_TERMS").exists() && !terms.is_empty() {
        std::fs::write(repo.git_dir.join("BISECT_TERMS"), terms)?;
    }
    Ok(())
}

/// Ends the search and goes back to where it began.
pub fn stop(repo: &Repo, stash_first: bool) -> Outcome<()> {
    expect(repo)?;
    if stash_first {
        ops::stash(repo, "While looking for what broke")?;
    }
    cli::done(git(&repo.root).args(["bisect", "reset"]), None)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn reads_the_verdict() {
        use super::verdict;
        for line in ["# first bad commit: [12ab] Oops", "# first 'bad' commit: [12ab] Oops"] {
            assert_eq!(verdict(line, "first", "bad"), Some("12ab] Oops"));
            assert_eq!((verdict(line, "possible first", "bad"), verdict(line, "first", "slow")), (None, None));
        }
        assert_eq!(verdict("# possible first 'slow' commit: [3]", "possible first", "slow"), Some("3]"));
        assert_eq!(verdict("# bad: [12ab] first bad commit: [3]", "first", "bad"), None);
    }

    #[test]
    fn reads_names() {
        assert_eq!(super::names(" 'a b' 'it'\\''s'\n"), ["a b", "it's"]);
        assert!(super::names("\n").is_empty());
    }
}

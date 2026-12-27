//! Commits that no branch, tag or server has any more. Git keeps them for some weeks, and writes down where its
//! branches have been, so they can be found and brought back.

use std::collections::{HashMap, HashSet};
use std::path::Path;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look};
use super::fault::unreadable;
use super::repo::Repo;
use super::{stashes, Outcome};

/// Nobody looks through more than this.
const LINES: usize = 200;
/// How many commits of each are listed.
const EACH: usize = 100;
/// How many lost commits are read at most.
const READ: usize = 5000;

/// How it came that nothing has it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Why {
    /// It was amended, and this is how it was before.
    Amended,
    /// The branch was rebased or cleaned up.
    Rewritten,
    /// The branch was moved to another commit.
    Moved,
    /// The branch was deleted.
    Deleted,
    /// It was made while no branch was checked out.
    Loose,
    /// Someone replaced the branch on the server.
    Replaced,
    /// A stash that was deleted, or changes that were thrown away.
    Stash,
    Unknown,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Gone {
    pub id: ObjectId,
    pub title: String,
    pub author: String,
    pub email: String,
    pub time: i64,
    parents: Vec<ObjectId>,
}

impl Gone {
    /// Git makes a stash out of two or three commits, and this is the one that holds them together.
    fn is_stash(&self) -> bool {
        (2..4).contains(&self.parents.len()) && (self.title.starts_with("On ") || self.title.starts_with("WIP on ")) && self.title.contains(": ")
    }
}

/// Lost commits that hang together.
#[derive(Clone, Debug)]
pub struct Line {
    pub why: Why,
    /// The branch they were on.
    pub branch: Option<String>,
    /// When they got lost, as far as anyone knows.
    pub left: i64,
    /// What is lost, newest first. Of many, these are only the first ones.
    pub commits: Vec<Gone>,
    pub count: u32,
}

/// Everything that is lost, the latest first. With `deep`, git goes through all it has, which finds deleted stashes
/// and branches you never had checked out, too, but takes a while in a big repository.
pub fn find(repo: &Repo, deep: bool) -> Outcome<Vec<Line>> {
    let lib = repo.gix()?;
    let mut from = String::new();
    if deep {
        let ran = cli::run(look(&repo.root).args(["fsck", "--no-reflogs", "--connectivity-only", "--no-progress"]), None)?;
        // it also fails when something else is wrong with the repository, and still says what it found
        ran.out.lines().filter_map(|l| l.strip_prefix(b"dangling commit ")).for_each(|id| from += &format!("{}\n", id.to_str_lossy()));
    }
    // only the last stash has a name of its own
    stashes::list(repo, &lib).iter().for_each(|s| from += &format!("^{}\n", s.id));
    let mut c = look(&repo.root);
    c.args(["log", "-z", "--topo-order", "--no-show-signature", "--no-color", "--format=%H%x00%P%x00%an%x00%ae%x00%ct%x00%s", &format!("-{READ}")]);
    let out = cli::done(c.args(["--reflog", "--stdin", "--not", "--all"]), Some(from.as_bytes()))?.out;
    let fields: Vec<String> = out.split(|b| *b == 0).map(|f| f.to_str_lossy().into_owned()).collect();
    let mut all = Vec::new();
    for [hex, up, author, email, time, title] in fields.as_chunks::<6>().0 {
        let id = |hex: &str| ObjectId::from_hex(hex.as_bytes()).map_err(unreadable);
        let title = if title.is_empty() { "No message".into() } else { title.clone() };
        let parents = up.split_whitespace().map(id).collect::<Outcome<_>>()?;
        all.push(Gone { id: id(hex)?, title, author: author.clone(), email: email.clone(), time: time.parse().unwrap_or(0), parents });
    }
    if all.is_empty() {
        return Ok(Vec::new());
    }

    let log = Log::read(repo, &lib);
    let known: HashMap<ObjectId, usize> = all.iter().enumerate().map(|(i, g)| (g.id, i)).collect();
    // parents always come after their children
    let (mut held, mut lines) = (HashSet::new(), Vec::new());
    for g in &all {
        let left = log.left.get(&g.id);
        // the steps in between of a rebase were never meant to stay
        if !deep && left.is_some_and(|l| l.step) && !held.contains(&g.id) {
            continue;
        }
        let stash = g.is_stash();
        // what a stash was made on isn't a part of it
        let below = if stash { &g.parents[1..] } else { &g.parents[..] };
        held.extend(below.iter().copied());
        if held.contains(&g.id) {
            continue;
        }
        if stash {
            let (branch, title) = (stashes::Stash { id: g.id, raw: g.title.clone(), time: g.time }).told();
            lines.push(Line { why: Why::Stash, branch, left: g.time, commits: vec![Gone { title, ..g.clone() }], count: 1 });
            continue;
        }
        let (why, branch, time) = left.map_or((Why::Unknown, None, g.time), |l| (l.why, l.branch.clone(), l.time));
        lines.push(Line { why, branch, left: time, commits: vec![g.clone()], count: 1 });
    }
    lines.sort_by_key(|l| std::cmp::Reverse(l.left));
    lines.truncate(LINES);
    for line in lines.iter_mut().filter(|l| l.why != Why::Stash) {
        let mut seen = HashSet::from([known[&line.commits[0].id]]);
        let mut next: Vec<usize> = seen.iter().copied().collect();
        while let Some(i) = next.pop() {
            next.extend(all[i].parents.iter().filter_map(|p| known.get(p).copied()).filter(|p| seen.insert(*p)));
        }
        let mut order: Vec<usize> = seen.into_iter().collect();
        order.sort_unstable();
        line.count = order.len() as u32;
        line.commits = order.into_iter().take(EACH).map(|i| all[i].clone()).collect();
    }
    Ok(lines)
}

/// Puts a deleted stash back on the list.
pub fn put_back_stash(repo: &Repo, id: ObjectId) -> Outcome<()> {
    let title = super::commit::message(repo, id)?;
    cli::done(git(&repo.root).args(["stash", "store", "--quiet", "-m", title.lines().next().unwrap_or("Stash")]).arg(id.to_string()), None)?;
    Ok(())
}

/// How a branch, or you, went away from a commit.
struct Left {
    why: Why,
    branch: Option<String>,
    time: i64,
    /// Only a rebase was here, on its way.
    step: bool,
    /// The branch itself knows more about it than where you were.
    sure: bool,
}

#[derive(Default)]
struct Log {
    left: HashMap<ObjectId, Left>,
}

impl Log {
    fn read(repo: &Repo, lib: &gix::Repository) -> Log {
        let mut log = Log::default();
        let logs = repo.common_dir.join("logs");
        let now = |head: &gix::Repository| head.head_name().ok().flatten().map(|n| n.shorten().to_str_lossy().into_owned());
        let exists = |name: &str| matches!(lib.try_find_reference(&format!("refs/heads/{name}")), Ok(Some(_)));
        log.head(&repo.git_dir.join("logs/HEAD"), now(lib), &exists);
        // other folders of the same repository
        for other in std::fs::read_dir(repo.common_dir.join("worktrees")).into_iter().flatten().flatten() {
            if other.path() != repo.git_dir {
                log.head(&other.path().join("logs/HEAD"), None, &exists);
            }
        }
        if repo.git_dir != repo.common_dir {
            log.head(&logs.join("HEAD"), None, &exists);
        }
        let mut found = Vec::new();
        for (kind, mine) in [("refs/heads", true), ("refs/remotes", false)] {
            files(&logs.join(kind), "", &mut |path, name| found.push((path.to_path_buf(), name.to_string(), mine)));
        }
        for (path, name, mine) in found {
            for (old, time, what) in entries(&path) {
                let why = if mine { reason(&what).unwrap_or(Why::Moved) } else { Why::Replaced };
                log.add(old, Left { why, branch: Some(name.clone()), time, step: false, sure: true });
            }
        }
        log
    }

    /// Goes through where you have been, from the end, because only leaving a branch tells which one it was.
    fn head(&mut self, path: &Path, mut on: Option<String>, exists: &dyn Fn(&str) -> bool) {
        for (old, time, what) in entries(path).into_iter().rev() {
            if let Some(from) = what.strip_prefix("checkout: moving from ").and_then(|w| w.split(" to ").next()) {
                // without a branch, git writes the commit here
                on = Some(from.to_string()).filter(|f| f.len() < 40 || ObjectId::from_hex(f.as_bytes()).is_err());
            }
            let why = reason(&what).unwrap_or(match &on {
                None => Why::Loose,
                Some(b) if exists(b) => Why::Moved,
                Some(_) => Why::Deleted,
            });
            let step = what.starts_with("rebase") && !what.contains("(start)");
            self.add(old, Left { why, branch: on.clone(), time, step, sure: false });
        }
    }

    fn add(&mut self, id: ObjectId, left: Left) {
        let better = |old: &Left| (left.sure, !left.step, left.time) > (old.sure, !old.step, old.time);
        if self.left.get(&id).is_none_or(better) {
            self.left.insert(id, left);
        }
    }
}

/// What git wrote down, if that says enough.
fn reason(what: &str) -> Option<Why> {
    let is = |words: &[&str]| words.iter().any(|w| what.starts_with(w));
    if is(&["commit (amend)"]) {
        Some(Why::Amended)
    } else if is(&["rebase", "clean up commits"]) || what.starts_with("pull") && what.contains("(finish)") {
        Some(Why::Rewritten)
    } else if is(&["reset:", "undo", "branch: Reset"]) {
        Some(Why::Moved)
    } else {
        None
    }
}

/// Each time something moved: where it was before, when, and why. Oldest first.
fn entries(path: &Path) -> Vec<(ObjectId, i64, String)> {
    let log = std::fs::read(path).unwrap_or_default();
    let read = |line: &[u8]| {
        // each line: the one before, this one, who and when, a tab, and why
        let (who, what) = line.split_once_str("\t").unwrap_or((line, b""));
        let mut ids = who.split_str(" ").map(|id| ObjectId::from_hex(id).ok());
        let (old, new) = (ids.next()??, ids.next()??);
        let time = who.rsplit_str(" ").nth(1)?.to_str().ok()?.parse().ok()?;
        (old != new && !old.is_null()).then(|| (old, time, what.to_str_lossy().into_owned()))
    };
    log.lines().filter_map(read).collect()
}

/// All files in a folder and the ones inside it, with their names from there.
fn files(dir: &Path, name: &str, each: &mut dyn FnMut(&Path, &str)) {
    for file in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let part = file.file_name().to_string_lossy().into_owned();
        let name = if name.is_empty() { part } else { format!("{name}/{part}") };
        match file.file_type() {
            Ok(t) if t.is_dir() => files(&file.path(), &name, each),
            Ok(t) if t.is_file() => each(&file.path(), &name),
            _ => {}
        }
    }
}

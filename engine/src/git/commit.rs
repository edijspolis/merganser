//! Commits exactly what is ticked, down to single lines, without touching anything else.
//!
//! The commit is put together in an index of its own. The real index only learns about the files
//! that went in, so whatever else was staged stays staged.

use std::collections::HashSet;
use std::path::PathBuf;
use std::process::Command;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git};
use super::diff::{self, ChangeKind, Hunk, LineKind};
use super::fault::unreadable;
use super::repo::Repo;
use super::status::{self, Change};
use super::{Fault, FaultKind, Outcome};

/// A file to commit.
#[derive(Clone, Debug)]
pub struct Pick {
    pub path: String,
    /// The changed lines to leave behind, counted from 0.
    pub left_out: Vec<u32>,
    /// The diff those numbers belong to.
    pub stamp: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Made {
    pub id: ObjectId,
    pub before: Option<ObjectId>,
}

/// A place to put files together without anybody noticing.
pub(super) struct OwnIndex(PathBuf);

impl OwnIndex {
    /// Starts from the real index, because that one remembers which files needn't be read again.
    fn new(repo: &Repo) -> Outcome<Self> {
        let own = OwnIndex(repo.git_dir.join(format!("merganser-index-{}", std::process::id())));
        let real = repo.git_dir.join("index");
        if real.exists() {
            let written = real.metadata()?.modified()?;
            std::fs::copy(real, &own.0)?;
            // git compares files with this time to know which ones may have changed right after it looked
            std::fs::File::options().write(true).open(&own.0)?.set_modified(written)?;
        }
        Ok(own)
    }

    /// Starts with nothing in it.
    pub(super) fn empty(repo: &Repo) -> Self {
        static COUNT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        let n = COUNT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        OwnIndex(repo.git_dir.join(format!("merganser-files-{}-{n}", std::process::id())))
    }

    /// Keeps what is in it as a tree.
    pub(super) fn tree(&self, repo: &Repo) -> Outcome<ObjectId> {
        let ran = cli::done(self.git(repo).arg("write-tree"), None)?;
        ObjectId::from_hex(ran.text().as_bytes()).map_err(unreadable)
    }

    pub(super) fn git(&self, repo: &Repo) -> Command {
        let mut c = git(&repo.root);
        c.env("GIT_INDEX_FILE", &self.0);
        c
    }
}

impl Drop for OwnIndex {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
        let _ = std::fs::remove_file(self.0.with_extension("lock"));
    }
}

/// Commits what is ticked. With `skip`, the checks of the repository don't get to say anything about it.
pub fn commit(repo: &Repo, picks: &[Pick], message: &str, skip: bool) -> Outcome<Made> {
    if picks.is_empty() {
        return Err(Fault::other("Nothing is ticked, so there is nothing to commit."));
    }
    write(repo, picks, message, None, skip)
}

/// Puts a new version in the place of the newest commit, which has to be `last`: with another message, with more in
/// it, or both. The author stays who it was.
pub fn amend(repo: &Repo, last: ObjectId, picks: &[Pick], message: &str, skip: bool) -> Outcome<Made> {
    write(repo, picks, message, Some(last), skip)
}

/// The whole message of a commit.
pub fn message(repo: &Repo, id: ObjectId) -> Outcome<String> {
    Ok(cli::done(cli::look(&repo.root).args(["log", "-1", "--no-show-signature", "--format=%B"]).arg(id.to_string()), None)?.text().trim().to_string())
}

/// What a repository has to say about messages before one is written.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Start {
    pub template: String,
    /// The comments in the template. Git never puts them into a commit.
    pub guide: String,
    pub checks: bool,
}

pub fn start_of_message(repo: &Repo) -> Outcome<Start> {
    let lib = repo.gix()?;
    let set = |key: &str| lib.config_snapshot().string(key).map(|v| v.to_str_lossy().into_owned());
    let mark = set("core.commentString").or_else(|| set("core.commentChar")).filter(|m| !m.is_empty() && m != "auto").unwrap_or_else(|| "#".into());
    // one that isn't there or is no text is no reason to keep anyone from writing
    let text = set("commit.template").map(|p| placed(repo, &p)).filter(|p| p.metadata().is_ok_and(|m| m.is_file() && m.len() < 65536)).and_then(|p| std::fs::read(p).ok()).unwrap_or_default();
    let text = String::from_utf8_lossy(&text);
    let (notes, lines): (Vec<&str>, Vec<&str>) = text.lines().map(str::trim_end).partition(|l| l.starts_with(&mark));
    let notes: Vec<&str> = notes.iter().map(|l| l.trim_start_matches(&mark).trim()).collect();
    // what is left of the lines around the comments would only be a gap
    let mut template: Vec<&str> = Vec::new();
    for line in lines {
        if !line.is_empty() || template.last().is_some_and(|l| !l.is_empty()) {
            template.push(line);
        }
    }
    Ok(Start { template: template.join("\n").trim_end_matches('\n').into(), guide: notes.join("\n").trim().into(), checks: checks(repo, &lib) })
}

/// Where a path in git's settings leads.
fn placed(repo: &Repo, path: &str) -> PathBuf {
    match path.strip_prefix("~/").and_then(|rest| Some(std::env::home_dir()?.join(rest))) {
        Some(at) => at,
        None => repo.root.join(path),
    }
}

/// The folder with the programs that git runs around a commit.
fn hooks(repo: &Repo, lib: &gix::Repository) -> PathBuf {
    let set = lib.config_snapshot().string("core.hooksPath").map(|p| p.to_str_lossy().into_owned());
    set.map_or_else(|| repo.common_dir.join("hooks"), |p| placed(repo, &p))
}

/// Something looks at commits before they are made, and could be skipped.
fn checks(repo: &Repo, lib: &gix::Repository) -> bool {
    let dir = hooks(repo, lib);
    ["pre-commit", "commit-msg"].iter().any(|name| dir.join(name).metadata().is_ok_and(|m| m.is_file() && runs(&m)))
}

#[cfg(unix)]
fn runs(file: &std::fs::Metadata) -> bool {
    std::os::unix::fs::PermissionsExt::mode(&file.permissions()) & 0o111 != 0
}

#[cfg(not(unix))]
fn runs(_: &std::fs::Metadata) -> bool {
    true
}

/// The latest messages you wrote here, newest first, each once and without the people who wrote it with you.
pub fn your_messages(repo: &Repo) -> Outcome<Vec<String>> {
    let lib = repo.gix()?;
    let you = cli::lent(&repo.root).map(|(_, email)| email).or_else(|| lib.author().and_then(Result::ok).map(|a| a.email.to_string()));
    let Some(you) = you.filter(|_| repo.head(&lib).is_ok_and(|h| h.id.is_some())) else { return Ok(Vec::new()) };
    let ran = cli::done(cli::look(&repo.root).args(["log", "-z", "-n", "3000", "--no-merges", "--no-show-signature", "--no-color", "--format=%aE%x00%B", "HEAD", "--branches"]), None)?;
    let fields: Vec<&[u8]> = ran.out.split(|b| *b == 0).collect();
    let mut seen = HashSet::new();
    let own = fields.as_chunks::<2>().0.iter().filter(|[mail, _]| String::from_utf8_lossy(mail).trim().eq_ignore_ascii_case(&you)).map(|[_, text]| {
        let text = String::from_utf8_lossy(text);
        let lines: Vec<&str> = text.lines().filter(|l| !l.get(..15).is_some_and(|s| s.eq_ignore_ascii_case("co-authored-by:"))).collect();
        lines.join("\n").trim().to_string()
    });
    // those that git or a clean-up wrote are of no use for another commit
    let ours = |t: &String| !t.is_empty() && !["Revert \"", "fixup! ", "squash! ", "amend! "].iter().any(|s| t.starts_with(s));
    Ok(own.filter(ours).filter(|t| seen.insert(t.clone())).take(15).collect())
}

/// Who else wrote commits here, those from the latest ones first.
pub fn people(repo: &Repo) -> Outcome<Vec<(String, String)>> {
    let lib = repo.gix()?;
    if repo.head(&lib)?.id.is_none() {
        return Ok(Vec::new());
    }
    let you = lib.author().and_then(Result::ok).map(|a| a.email.to_string().to_lowercase()).unwrap_or_default();
    let ran = cli::done(cli::look(&repo.root).args(["log", "-n", "5000", "--no-show-signature", "--format=%aN%x09%aE", "HEAD", "--branches", "--remotes"]), None)?;
    let mut seen = std::collections::HashSet::from([you]);
    let all = String::from_utf8_lossy(&ran.out).lines().filter_map(|l| l.rsplit_once('\t')).filter(|(name, mail)| !name.is_empty() && !mail.is_empty()).map(|(n, m)| (n.to_string(), m.to_string())).collect::<Vec<_>>();
    Ok(all.into_iter().filter(|(_, mail)| seen.insert(mail.to_lowercase())).take(500).collect())
}

/// The files of the last commit with these changes, in an index of their own, and every path that has to do with them.
fn filled(repo: &Repo, lib: &gix::Repository, picks: &[Pick]) -> Outcome<(OwnIndex, Vec<u8>)> {
    let status = status::read_some(repo, &picks.iter().map(|p| p.path.as_str()).collect::<Vec<_>>())?;
    let index = OwnIndex::new(repo)?;
    let start: &[&str] = if repo.head(lib)?.id.is_some() { &["read-tree", "--reset", "HEAD"] } else { &["read-tree", "--empty"] };
    cli::done(index.git(repo).args(start), None)?;

    // files to take as they are, entries to write by hand, and everything the real index must hear about
    let (mut whole, mut entries, mut touched) = (Vec::new(), Vec::new(), Vec::new());
    let push = |list: &mut Vec<u8>, text: &str| {
        list.extend_from_slice(text.as_bytes());
        list.push(0);
    };
    for pick in picks {
        let change = status.changes.iter().find(|c| c.sum.path == pick.path).ok_or_else(|| moved_on(&pick.path))?;
        let partly = if pick.left_out.is_empty() { None } else { Some(part_of(repo, lib, change, pick)?) };
        for path in change.sum.old_path.iter().chain([&pick.path]) {
            push(&mut touched, path);
        }
        if let Some(old) = &change.sum.old_path {
            push(&mut entries, &format!("0 {}\t{old}", ObjectId::null(lib.object_hash())));
        }
        match (partly, change.sum.kind) {
            (Some((mode, id)), _) => push(&mut entries, &format!("{mode} {id}\t{}", pick.path)),
            (None, ChangeKind::Deleted) => push(&mut entries, &format!("0 {}\t{}", ObjectId::null(lib.object_hash()), pick.path)),
            (None, _) => push(&mut whole, &pick.path),
        }
    }
    if !entries.is_empty() {
        cli::done(index.git(repo).args(["update-index", "-z", "--index-info"]), Some(&entries))?;
    }
    if !whole.is_empty() {
        cli::done(index.git(repo).args(["update-index", "-z", "--add", "--remove", "--stdin"]), Some(&whole))?;
    }
    Ok((index, touched))
}

/// What the last commit would hold with these changes in it.
pub(super) fn tree_with(repo: &Repo, lib: &gix::Repository, picks: &[Pick]) -> Outcome<ObjectId> {
    filled(repo, lib, picks)?.0.tree(repo)
}

/// Only these new files, and nothing else.
pub(super) fn only(repo: &Repo, picks: &[Pick]) -> Outcome<ObjectId> {
    let index = OwnIndex::empty(repo);
    let paths: Vec<u8> = picks.iter().flat_map(|p| p.path.bytes().chain([0])).collect();
    cli::done(index.git(repo).args(["read-tree", "--empty"]), None)?;
    cli::done(index.git(repo).args(["update-index", "-z", "--add", "--stdin"]), Some(&paths))?;
    index.tree(repo)
}

/// The tree to compare that with. Before the first commit, that is an empty one.
pub(super) fn start(repo: &Repo) -> Outcome<String> {
    let index = OwnIndex::empty(repo);
    if repo.head(&repo.gix()?)?.id.is_some() {
        return Ok("HEAD^{tree}".into());
    }
    cli::done(index.git(repo).args(["read-tree", "--empty"]), None)?;
    Ok(index.tree(repo)?.to_string())
}

fn write(repo: &Repo, picks: &[Pick], message: &str, last: Option<ObjectId>, skip: bool) -> Outcome<Made> {
    if let Some(last) = last {
        repo.expect_head(last)?;
    }
    let lib = repo.gix()?;
    if super::repo::doing(&lib).is_some() {
        return Err(Fault::new(FaultKind::Unfinished, "Finish or cancel what is under way first."));
    }
    let head = repo.head(&lib)?;
    let (index, touched) = filled(repo, &lib, picks)?;

    let mut c = index.git(repo);
    c.args(["commit", "--quiet", "--file=-"]).args(last.is_some().then_some("--amend")).args(skip.then_some("--no-verify"));
    // a new message alone can't empty a commit, but the commit may have been empty before
    c.args((last.is_some() && picks.is_empty()).then_some("--allow-empty"));
    let ran = cli::run(&mut c, Some(message.trim().as_bytes()))?;
    if !ran.ok() {
        if last.is_some() && ran.printed().contains("You asked to amend the most recent commit") {
            return Err(Fault::other("That would leave nothing in the last commit. Untick something.").detail(ran.printed()));
        }
        return Err(refused(repo, &lib, &ran.printed(), skip));
    }
    // without any paths, git would unstage everything
    if !touched.is_empty() {
        cli::done(git(&repo.root).args(["reset", "--quiet", "--pathspec-from-file=-", "--pathspec-file-nul"]), Some(&touched))?;
    }
    let id = repo.head(&repo.gix()?)?.id.ok_or_else(|| Fault::other("Git said it committed, but there is no commit."))?;
    Ok(Made { id, before: head.id })
}

fn moved_on(path: &str) -> Fault {
    Fault::new(FaultKind::Stale, format!("{path} changed in the meantime. Look at it again before you commit."))
}

/// A hook has its own words, which git passes on without a prefix.
fn refused(repo: &Repo, lib: &gix::Repository, printed: &str, skipped: bool) -> Fault {
    let fault = Fault::from_git(printed);
    let ours = ["fatal:", "error:", "Aborting commit", "nothing to commit", "nothing added", "On branch"].iter().any(|p| printed.trim_start().starts_with(p));
    let hooks = std::fs::read_dir(hooks(repo, lib)).into_iter().flatten().flatten().any(|h| !h.file_name().to_string_lossy().ends_with(".sample"));
    if fault.kind == FaultKind::Other && !ours && (hooks || printed.contains("hook")) {
        // some can't be skipped, such as one that prepares the message
        let kind = if !skipped && checks(repo, lib) { FaultKind::Check } else { FaultKind::Other };
        return Fault { kind, message: "A check in this repository stopped the commit.".into(), ..fault };
    }
    fault
}

/// Writes the version of a file that has only the wanted changes, and returns its mode and id.
pub(super) fn part_of(repo: &Repo, lib: &gix::Repository, change: &Change, pick: &Pick) -> Outcome<(String, ObjectId)> {
    let seen = status::seen(repo, &change.sum)?;
    if diff::stamp(&seen.hunks) != pick.stamp {
        return Err(moved_on(&pick.path));
    }
    let text = blend(seen.old.as_deref().unwrap_or_default(), &seen.hunks, &pick.left_out.iter().copied().collect());
    if change.sum.kind == ChangeKind::New {
        // lines of a new file are still in the form they have on disk, so git must convert them
        let ran = cli::done(git(&repo.root).args(["hash-object", "-w", "--stdin"]).arg(format!("--path={}", pick.path)), Some(&text))?;
        let id = ObjectId::from_hex(ran.text().as_bytes()).map_err(unreadable)?;
        return Ok((mode_on_disk(&repo.root.join(&pick.path)).into(), id));
    }
    let id = lib.write_blob(&text).map_err(unreadable)?.detach();
    let head = repo.head(&lib)?.id.ok_or_else(|| Fault::other("There is no commit yet."))?;
    let tree = lib.find_commit(head).map_err(unreadable)?.tree().map_err(unreadable)?;
    let entry = tree.lookup_entry_by_path(change.sum.old_path.as_ref().unwrap_or(&pick.path)).map_err(unreadable)?;
    let mode = entry.map_or_else(|| "100644".into(), |e| format!("{:o}", e.mode().value()));
    Ok((mode, id))
}

fn mode_on_disk(path: &std::path::Path) -> &'static str {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if path.metadata().is_ok_and(|m| m.permissions().mode() & 0o111 != 0) {
            return "100755";
        }
    }
    let _ = path;
    "100644"
}

/// The old text with only the wanted changes in it.
pub fn blend(old: &[u8], hunks: &[Hunk], left_out: &HashSet<u32>) -> Vec<u8> {
    let mut lines: Vec<(&[u8], bool)> = Vec::new();
    let mut olds = old.split_inclusive(|b| *b == b'\n').map(|l| l.strip_suffix(b"\n").map_or((l, true), |l| (l, false)));
    let (mut at, mut n) = (0usize, 0u32);
    for h in hunks {
        let bare = h.lines.iter().all(|l| l.kind == LineKind::Added);
        let start = if bare { h.old_start } else { h.old_start - 1 } as usize;
        lines.extend(olds.by_ref().take(start.saturating_sub(at)));
        at = at.max(start);
        for l in &h.lines {
            let wanted = l.kind == LineKind::Same || !left_out.contains(&n);
            n += (l.kind != LineKind::Same) as u32;
            match l.kind {
                LineKind::Added => {
                    if wanted {
                        lines.push((&l.text, l.unfinished));
                    }
                }
                _ => {
                    at += 1;
                    let line = olds.next();
                    if l.kind == LineKind::Same || !wanted {
                        lines.extend(line);
                    }
                }
            }
        }
    }
    lines.extend(olds);
    let mut out = Vec::with_capacity(old.len());
    let last = lines.len().saturating_sub(1);
    for (i, (text, unfinished)) in lines.into_iter().enumerate() {
        out.extend_from_slice(text);
        if i != last || !unfinished {
            out.push(b'\n');
        }
    }
    out
}

/// Takes the newest commit back and leaves its changes staged.
pub fn undo(repo: &Repo, made: &Made) -> Outcome<()> {
    repo.expect_head(made.id)?;
    match made.before {
        Some(before) => cli::done(git(&repo.root).args(["reset", "--soft"]).arg(before.to_string()), None)?,
        None => cli::done(git(&repo.root).args(["update-ref", "-d", "HEAD"]).arg(made.id.to_string()), None)?,
    };
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::git::diff::compare;

    #[test]
    fn all_is_the_new_text_and_none_the_old() {
        // small texts over few letters make every shape of change turn up
        let mut seed = 7u32;
        let mut next = |n: u32| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed >> 16) % n
        };
        for _ in 0..4000 {
            let mut text = || {
                let mut t: String = (0..next(12)).map(|_| ["a\n", "b\n", "c\n", "\n"][next(4) as usize]).collect();
                if next(3) == 0 {
                    t.pop();
                }
                t
            };
            let (old, new) = (text(), text());
            let hunks = compare(old.as_bytes(), new.as_bytes());
            let changed = hunks.iter().flat_map(|h| &h.lines).filter(|l| l.kind != LineKind::Same).count() as u32;
            let blended = |out: HashSet<u32>| String::from_utf8(blend(old.as_bytes(), &hunks, &out)).unwrap();
            assert_eq!(blended(HashSet::new()), new, "from {old:?}");
            assert_eq!(blended((0..changed).collect()), old, "to {new:?}");
        }
    }

    #[test]
    fn some_lines_only() {
        let hunks = compare(b"a\nb\nc\nd\n", b"a\nB\nc\nd\ne\n");
        // 0: -b, 1: +B, 2: +e
        assert_eq!(blend(b"a\nb\nc\nd\n", &hunks, &HashSet::from([0, 1])), b"a\nb\nc\nd\ne\n");
        assert_eq!(blend(b"a\nb\nc\nd\n", &hunks, &HashSet::from([0, 2])), b"a\nb\nB\nc\nd\n");
    }

    #[test]
    fn a_line_added_after_an_unfinished_one() {
        let hunks = compare(b"a\nb", b"a\nb\nc");
        // 0: -b without its break, 1: +b, 2: +c
        assert_eq!(blend(b"a\nb", &hunks, &HashSet::from([0, 1])), b"a\nb\nc");
    }
}

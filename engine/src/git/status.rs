//! What the working files have that the last commit doesn't.

use std::collections::HashMap;
use std::path::Path;
use std::process::Command;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look};
use super::diff::{self, ChangeKind, FileDiff, FileSum, Hunk, LineKind, RawLine, HUGE};
use super::fault::unreadable;
use super::repo::Repo;
use super::{big, parts, Outcome};

/// The tree with nothing in it, to compare with before the first commit.
pub const EMPTY_TREE: &str = "4b825dc642cb6eb9a060e54bf8d69288fbee4904";
/// Counting lines in more new files than this isn't worth the wait.
const MOST_COUNTED: usize = 600;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Change {
    pub sum: FileSum,
    /// Staged, at least in part.
    pub staged: bool,
    /// The changed lines that aren't staged while others in the file are, counted from 0.
    pub left_out: Vec<u32>,
    /// The diff those numbers belong to, when there are any.
    pub stamp: u64,
    /// A submodule that isn't as new as the one that belongs here. Committing it would take that back.
    pub older: bool,
    /// Git knows its name, but nothing of it is staged (`git add -N`).
    pub announced: bool,
}

#[derive(Clone, Debug, Default)]
pub struct Status {
    pub changes: Vec<Change>,
    /// Files with conflicts.
    pub clashes: Vec<String>,
}

/// More files than this, or names longer than this together, are looked for among all the others.
const MOST_NAMED: usize = 100;
const LONGEST_NAMED: usize = 16_000;

pub fn read(repo: &Repo) -> Outcome<Status> {
    // files that only look changed are read each time, until git may write down that they aren't; once will do
    let counting = if repo.first_status() { git(&repo.root) } else { look(&repo.root) };
    read_in(repo, counting, &[])
}

/// Like [`read`], when only these files matter. In a big repository that saves looking at all the others, but there may
/// still be some of those in the answer.
pub fn read_some(repo: &Repo, paths: &[&str]) -> Outcome<Status> {
    if paths.is_empty() {
        return Ok(Status::default());
    }
    if paths.len() > MOST_NAMED || paths.iter().map(|p| p.len() + 1).sum::<usize>() > LONGEST_NAMED {
        return read(repo);
    }
    // git only sees that a file was renamed when it may look at both names
    let ran = cli::done(look(&repo.root).args(["diff", "--cached", "--name-status", "-z", "--no-ext-diff", "-M", "--diff-filter=R", base(repo)?, "--"]), None)?;
    let mut fields = ran.out.split(|b| *b == 0).map(|f| f.to_str_lossy().into_owned());
    let mut all: Vec<String> = paths.iter().map(|p| p.to_string()).collect();
    while let (Some(_), Some(old), Some(new)) = (fields.next(), fields.next(), fields.next()) {
        if paths.contains(&old.as_str()) || paths.contains(&new.as_str()) {
            all.extend([old, new]);
        }
    }
    all.sort_unstable();
    all.dedup();
    let some = read_in(repo, look(&repo.root), &all)?;
    // a file that was only announced (`git add -N`) may be a renamed one, too, and one that isn't here needs another look
    let unsure = |p: &&str| some.changes.iter().find(|c| c.sum.path == **p).is_none_or(|c| c.announced);
    if paths.iter().any(|p| unsure(&p)) {
        return read(repo);
    }
    Ok(some)
}

/// Looks at these files, or at all when there are none.
fn read_in(repo: &Repo, mut counting: Command, paths: &[String]) -> Outcome<Status> {
    let base = base(repo)?;
    let (status, sums) = std::thread::scope(|s| {
        let sums = s.spawn(|| cli::done(counting.args(["diff", "--numstat", "-z", "--no-ext-diff", "--no-textconv", "-M", base, "--"]).args(paths), None));
        let status = cli::done(look(&repo.root).args(["status", "--porcelain=v2", "-z", "--untracked-files=all", "--"]).args(paths), None);
        (status, sums.join().expect("numstat thread"))
    });
    let (status, sums) = (status?, line_counts(&sums?.out));

    let (mut out, mut fresh, mut half) = (Status::default(), Vec::new(), Vec::new());
    let mut parts = cli::fields(&status.out).map(|p| p.to_str_lossy());
    while let Some(part) = parts.next() {
        // the path is the last field, so it may contain spaces
        let field = |of: usize, n: usize| part.splitn(of, ' ').nth(n).unwrap_or_default().to_string();
        let (path, old) = match part.as_bytes()[0] {
            b'1' => (field(9, 8), None),
            b'2' => (field(10, 9), parts.next().map(|p| p.into_owned())),
            b'u' => {
                out.clashes.push(field(11, 10));
                continue;
            }
            // a folder here is another repository, which belongs to itself
            b'?' if !part.ends_with('/') => {
                fresh.push(part[2..].to_string());
                continue;
            }
            _ => continue,
        };
        let (xy, sub) = (field(9, 1), field(9, 2));
        let (x, y) = (xy.as_bytes()[0], xy.as_bytes()[1]);
        if sub.starts_with('S') && x == b'.' && !sub.contains('C') {
            continue; // files changed inside a submodule; they are committed there
        }
        let (path, old_path, kind) = match (x, y) {
            (b'A', b'D') => continue, // came and went between commits
            (b'R', b'D') => (old.unwrap_or(path), None, ChangeKind::Deleted),
            (_, b'D') | (b'D', _) => (path, None, ChangeKind::Deleted),
            (b'R', _) | (_, b'R') => (path, old, ChangeKind::Renamed),
            (b'A' | b'C', _) | (_, b'A') => (path, None, ChangeKind::New),
            _ => (path, None, ChangeKind::Edited),
        };
        let kind = if sub.starts_with('S') { ChangeKind::Submodule } else { kind };
        let lines = sums.get(&path);
        if kind == ChangeKind::Edited && lines.is_none() {
            continue; // staged once, then put back the way it was
        }
        if x != b'.' && y != b'.' && kind != ChangeKind::Deleted {
            half.push(out.changes.len());
        }
        let (added, removed) = lines.copied().flatten().unwrap_or_default();
        let older = kind == ChangeKind::Submodule && x == b'.' && parts::between(&repo.root, &path, gitlink(repo, &path)?, parts::at(repo, &path)).is_none_or(|m| m.came.is_empty());
        out.changes.push(Change { older, sum: FileSum { path, old_path, kind, added, removed, binary: lines == Some(&None) }, staged: x != b'.', left_out: Vec::new(), stamp: 0, announced: x == b'.' && y == b'A' });
    }
    for i in half {
        let (left_out, stamp) = not_staged(repo, &out.changes[i].sum, base)?;
        (out.changes[i].left_out, out.changes[i].stamp) = (left_out, stamp);
    }
    fresh.retain(|p| !out.changes.iter().any(|c| c.sum.path == *p));
    out.changes.extend(count_new(&repo.root, fresh));
    out.changes.sort_by_cached_key(|c| (c.sum.path.to_lowercase(), c.sum.path.clone()));
    Ok(out)
}

/// How many files changed, without looking into them.
pub fn count(repo: &Repo) -> Outcome<u32> {
    let ran = cli::done(look(&repo.root).args(["status", "--porcelain=v2", "-z", "--untracked-files=normal", "--no-renames"]), None)?;
    Ok(cli::fields(&ran.out).count() as u32)
}

/// The names of the changed files. A new folder counts as one.
pub fn names(repo: &Repo) -> Outcome<Vec<String>> {
    let ran = cli::done(look(&repo.root).args(["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--no-renames"]), None)?;
    Ok(cli::fields(&ran.out).filter_map(|f| Some(f.get(3..)?.to_str_lossy().into_owned())).collect())
}

/// What to compare the working files with.
pub fn base(repo: &Repo) -> Outcome<&'static str> {
    Ok(if repo.head(&repo.gix()?)?.id.is_some() { "HEAD" } else { EMPTY_TREE })
}

/// Reads `--numstat -z`. Files that aren't text have no numbers.
fn line_counts(out: &[u8]) -> HashMap<String, Option<(u32, u32)>> {
    let mut all = HashMap::new();
    let mut parts = out.split(|b| *b == 0);
    while let Some(part) = parts.next() {
        let text = part.to_str_lossy();
        let mut f = text.splitn(3, '\t');
        let (Some(added), Some(removed), Some(path)) = (f.next(), f.next(), f.next()) else { continue };
        // for a rename the old and the new path follow
        let path = if path.is_empty() { parts.nth(1).map(|p| p.to_str_lossy().into_owned()).unwrap_or_default() } else { path.to_string() };
        all.insert(path, added.parse().ok().zip(removed.parse().ok()));
    }
    all
}

fn count_new(root: &Path, paths: Vec<String>) -> Vec<Change> {
    let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(8);
    let share = paths.len().div_ceil(threads).max(16);
    std::thread::scope(|s| {
        let parts: Vec<_> = paths
            .chunks(share)
            .enumerate()
            .map(|(n, part)| {
                s.spawn(move || {
                    let one = |(i, path): (usize, &String)| {
                        let worth = n * share + i < MOST_COUNTED;
                        let bytes = if worth { content(&root.join(path)).ok().flatten() } else { None };
                        let binary = bytes.as_deref().is_some_and(diff::is_binary);
                        let added = bytes.filter(|_| !binary).map_or(0, |b| b.iter().filter(|c| **c == b'\n').count() + !(b.is_empty() || b.ends_with(b"\n")) as usize);
                        let sum = FileSum { path: path.clone(), old_path: None, kind: ChangeKind::New, added: added as u32, removed: 0, binary };
                        Change { sum, staged: false, left_out: Vec::new(), stamp: 0, older: false, announced: false }
                    };
                    part.iter().enumerate().map(one).collect::<Vec<_>>()
                })
            })
            .collect();
        parts.into_iter().flat_map(|p| p.join().expect("counting thread")).collect()
    })
}

/// A file's bytes, or where a link points. Nothing when it is too big to look into.
pub fn content(path: &Path) -> std::io::Result<Option<Vec<u8>>> {
    let meta = path.symlink_metadata()?;
    if meta.is_symlink() {
        return Ok(Some(std::fs::read_link(path)?.to_string_lossy().into_owned().into_bytes()));
    }
    if meta.len() > HUGE as u64 {
        return Ok(None);
    }
    std::fs::read(path).map(Some)
}

/// One changed file, with what it takes to show it or to commit some of its lines.
pub struct Seen {
    pub hunks: Vec<Hunk>,
    pub old: Option<Vec<u8>>,
    pub new: Option<Vec<u8>>,
    pub note: Option<String>,
    /// Set when all there is are pictures, and changes with them.
    pub picture: Option<u64>,
}

pub fn seen(repo: &Repo, sum: &FileSum) -> Outcome<Seen> {
    let file = repo.root.join(&sum.path);
    let only = |note: String| Ok(Seen { hunks: Vec::new(), old: None, new: None, note: Some(note), picture: None });
    if sum.kind == ChangeKind::Submodule {
        return only(diff::part_note(gitlink(repo, &sum.path)?, parts::at(repo, &sum.path)));
    }
    let old = if sum.kind == ChangeKind::New { None } else { committed(repo, sum.old_path.as_deref().unwrap_or(&sum.path))? };
    if old.as_deref().is_some_and(|b| big::pointer(b).is_some()) || big::kept(repo, &sum.path) {
        let there = (sum.kind != ChangeKind::Deleted).then_some(file.as_path());
        let (note, picture) = big::told_now(repo, old.as_deref(), there)?;
        let new = there.filter(|f| picture.is_some() && f.metadata().is_ok_and(|m| m.len() <= HUGE as u64)).and_then(|f| std::fs::read(f).ok());
        let (old, new) = big::full(&repo.gix()?, (old, new));
        return Ok(Seen { hunks: Vec::new(), old, new, note: Some(note), picture });
    }
    let new = match sum.kind {
        ChangeKind::Deleted => None,
        _ => match content(&file)? {
            Some(bytes) => Some(bytes),
            None => return only(format!("Too big to show, {}.", diff::size(file.metadata()?.len() as usize))),
        },
    };
    if let Some(note) = diff::blocked(old.as_deref(), new.as_deref()) {
        let picture = diff::pictures(old.as_deref(), new.as_deref());
        return Ok(Seen { hunks: Vec::new(), old, new, note: Some(note), picture });
    }
    // git compares edited files itself, as it knows how each one is stored
    let hunks = match (&old, &new) {
        (Some(_), Some(_)) => {
            let mut c = look(&repo.root);
            c.args(["diff", "--no-color", "--no-ext-diff", "--no-textconv", "--diff-algorithm=histogram", "-U3", "--inter-hunk-context=2", "-M", base(repo)?, "--"]).args(&sum.old_path).arg(&sum.path);
            let mut hunks = read_patch(&cli::done(&mut c, None)?.out);
            diff::polish(&mut hunks, old.as_deref().unwrap_or_default());
            hunks
        }
        (old, new) => diff::compare(old.as_deref().unwrap_or_default(), new.as_deref().unwrap_or_default()),
    };
    let note = hunks.is_empty().then(|| match sum.kind {
        ChangeKind::Renamed => "The file moved. Its content is the same.".to_string(),
        ChangeKind::Edited => "Only the file's permissions or type changed.".to_string(),
        _ => "The file is empty.".to_string(),
    });
    Ok(Seen { hunks, old, new, note, picture: None })
}

/// The commit of a submodule that belongs to the last commit.
fn gitlink(repo: &Repo, path: &str) -> Outcome<Option<ObjectId>> {
    let git = repo.gix()?;
    let Some(id) = repo.head(&git)?.id else { return Ok(None) };
    let tree = git.find_commit(id).and_then(|c| c.tree()).map_err(unreadable)?;
    Ok(tree.lookup_entry_by_path(path).map_err(unreadable)?.filter(|e| e.mode().is_commit()).map(|e| e.object_id()))
}

/// A file as the last commit has it.
fn committed(repo: &Repo, path: &str) -> Outcome<Option<Vec<u8>>> {
    let git = repo.gix()?;
    let Some(id) = repo.head(&git)?.id else { return Ok(None) };
    let tree = git.find_commit(id).and_then(|c| c.tree()).map_err(unreadable)?;
    let Some(entry) = tree.lookup_entry_by_path(path).map_err(unreadable)? else { return Ok(None) };
    let blob = entry.object().map_err(unreadable)?.detach();
    Ok(Some(blob.data))
}

pub fn file(repo: &Repo, sum: &FileSum, all: bool, loose: bool) -> Outcome<FileDiff> {
    let mut s = seen(repo, sum)?;
    if loose && s.note.is_none() && s.old.is_some() && s.new.is_some() {
        s.hunks = diff::compare_loose(s.old.as_deref().unwrap_or_default(), s.new.as_deref().unwrap_or_default());
        s.note = s.hunks.is_empty().then(|| diff::ONLY_SPACES.into());
    }
    let (lines, hidden, widest) = diff::lines_of(&sum.path, &s.hunks, s.old.as_deref(), s.new.as_deref(), all, loose);
    let part = if sum.kind == ChangeKind::Submodule { parts::between(&repo.root, &sum.path, gitlink(repo, &sum.path)?, parts::at(repo, &sum.path)) } else { None };
    Ok(FileDiff { part, path: sum.path.clone(), old_path: sum.old_path.clone(), kind: sum.kind, lines, hidden, widest, note: s.note, picture: s.picture.is_some(), stamp: s.picture.unwrap_or_else(|| diff::stamp(&s.hunks)) })
}

/// A changed file as the last commit has it and as it is now.
pub fn versions(repo: &Repo, sum: &FileSum) -> Outcome<diff::Versions> {
    let s = seen(repo, sum)?;
    Ok((s.old, s.new))
}

/// Reads the hunks of a patch that covers one file.
pub fn read_patch(patch: &[u8]) -> Vec<Hunk> {
    let mut out: Vec<Hunk> = Vec::new();
    // lines still to come in the open hunk, on both sides
    let (mut old_left, mut new_left) = (0u32, 0u32);
    for line in patch.split(|b| *b == b'\n') {
        if line.starts_with(b"\\") {
            if let Some(last) = out.last_mut().and_then(|h| h.lines.last_mut()) {
                last.unfinished = true;
            }
        } else if old_left > 0 || new_left > 0 {
            let kind = match line.first() {
                Some(b'+') => LineKind::Added,
                Some(b'-') => LineKind::Removed,
                _ => LineKind::Same,
            };
            old_left = old_left.saturating_sub((kind != LineKind::Added) as u32);
            new_left = new_left.saturating_sub((kind != LineKind::Removed) as u32);
            let text = line.get(1..).unwrap_or_default().to_vec();
            out.last_mut().expect("a hunk is open").lines.push(RawLine { kind, text, unfinished: false });
        } else if let Some(rest) = line.strip_prefix(b"@@ -") {
            // 12,7 +12,9 @@ inside
            let text = rest.to_str_lossy();
            let Some((ranges, inside)) = text.split_once(" @@") else { continue };
            let Some((old, new)) = ranges.split_once(" +") else { continue };
            let range = |r: &str| r.split_once(',').map_or_else(|| (r.parse().unwrap_or(0), 1), |(a, n)| (a.parse().unwrap_or(0), n.parse().unwrap_or(0)));
            let (old, new): ((u32, u32), (u32, u32)) = (range(old), range(new));
            (old_left, new_left) = (old.1, new.1);
            out.push(Hunk { old_start: old.0, new_start: new.0, lines: Vec::new(), inside: inside.trim().to_string() });
        }
    }
    out
}

/// Finds the changed lines that a half staged file has beyond what is staged.
fn not_staged(repo: &Repo, sum: &FileSum, base: &str) -> Outcome<(Vec<u32>, u64)> {
    let mut c = look(&repo.root);
    c.args(["diff", "--cached", "--no-color", "--no-ext-diff", "--no-textconv", "--diff-algorithm=histogram", "-U3", "-M", base, "--"]).args(&sum.old_path).arg(&sum.path);
    let staged = read_patch(&cli::done(&mut c, None)?.out);
    let mut known: HashMap<(LineKind, Vec<u8>), Vec<u32>> = HashMap::new();
    for (kind, at, text) in placed(&staged) {
        known.entry((kind, text)).or_default().push(at);
    }
    let now = seen(repo, sum)?.hunks;
    let mut out = Vec::new();
    for (n, (kind, at, text)) in placed(&now).into_iter().enumerate() {
        let near = if kind == LineKind::Removed { 0 } else { 2 };
        let places = known.entry((kind, text)).or_default();
        match places.iter().enumerate().map(|(i, p)| (p.abs_diff(at), i)).min().filter(|(far, _)| *far <= near) {
            Some((_, i)) => drop(places.remove(i)),
            None => out.push(n as u32),
        }
    }
    Ok((out, diff::stamp(&now)))
}

/// The changed lines, each with its place in the old file.
fn placed(hunks: &[Hunk]) -> Vec<(LineKind, u32, Vec<u8>)> {
    let mut out = Vec::new();
    for h in hunks {
        let mut at = h.old_start;
        for l in &h.lines {
            if l.kind != LineKind::Same {
                out.push((l.kind, at, l.text.strip_suffix(b"\r").unwrap_or(&l.text).to_vec()));
            }
            at += (l.kind != LineKind::Added) as u32;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_what_git_prints() {
        let hunks = read_patch(b"diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,3 +1,3 @@ fn main() {\n a\n---- dashes\n+++ pluses\n c\n@@ -9 +9 @@\n-old\n\\ No newline at end of file\n+new\n");
        assert_eq!(hunks.len(), 2);
        assert_eq!((hunks[0].old_start, hunks[0].inside.as_str(), hunks[0].lines.len()), (1, "fn main() {", 4));
        assert_eq!(hunks[0].lines[1].text, b"--- dashes");
        assert!(hunks[1].lines[0].unfinished && !hunks[1].lines[1].unfinished);
    }

    #[test]
    fn reads_line_counts() {
        let all = line_counts(b"3\t1\ta b.txt\0-\t-\tpic.png\x002\t0\t\0old\0new\0");
        assert_eq!(all["a b.txt"], Some((3, 1)));
        assert_eq!((all["pic.png"], all["new"]), (None, Some((2, 0))));
    }
}

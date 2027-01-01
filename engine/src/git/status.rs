//! What the working files have that the last commit doesn't.

use std::collections::{BTreeSet, HashMap};
use std::path::Path;
use std::process::Command;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look};
use super::diff::{self, ChangeKind, FileDiff, FileSum, Hunk, LineKind, RawLine, HUGE};
use super::fault::unreadable;
use super::repo::Repo;
use super::{big, parts, trees, Outcome};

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
pub(super) const LONGEST_NAMED: usize = 16_000;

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
    let ran = cli::done(look(&repo.root).args(["diff", "--cached", "--name-status", "-z", "--no-ext-diff", "-M", "--diff-filter=R", &base(repo)?, "--"]), None)?;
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
        let sums = s.spawn(|| cli::done(counting.args(["diff", "--numstat", "-z", "--no-ext-diff", "--no-textconv", "-M", &base, "--"]).args(paths), None));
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
        let older = kind == ChangeKind::Submodule && x == b'.' && parts::between(&repo.root, &path, gitlink(repo, &path, head(repo)?)?, parts::at(repo, &path)).is_none_or(|m| m.came.is_empty());
        out.changes.push(Change { older, sum: FileSum { path, old_path, kind, added, removed, binary: lines == Some(&None) }, staged: x != b'.', left_out: Vec::new(), stamp: 0, announced: x == b'.' && y == b'A' });
    }
    let sums: Vec<&FileSum> = half.iter().map(|i| &out.changes[*i].sum).collect();
    for (i, found) in half.iter().zip(not_staged(repo, &sums, &base)?) {
        (out.changes[*i].left_out, out.changes[*i].stamp) = found;
    }
    fresh.retain(|p| !out.changes.iter().any(|c| c.sum.path == *p));
    out.changes.extend(count_new(&repo.root, fresh));
    out.changes.sort_by_cached_key(|c| super::order::by_path(&c.sum.path));
    Ok(out)
}

/// How many files changed, without looking into them.
pub fn count(repo: &Repo) -> Outcome<u32> {
    Ok(names(repo)?.len() as u32)
}

/// The names of the changed files. A new folder counts as one.
pub fn names(repo: &Repo) -> Outcome<Vec<String>> {
    let ran = cli::done(look(&repo.root).args(["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--no-renames"]), None)?;
    let others = trees::places(repo);
    let mut all = Vec::new();
    for field in cli::fields(&ran.out) {
        let Some(name) = field.get(3..).map(|n| n.to_str_lossy().into_owned()) else { continue };
        // another folder of this repository may be in here, and that is no change
        let holds = field.starts_with(b"??") && name.ends_with('/') && others.iter().any(|o| o.starts_with(repo.root.join(&name)));
        if !holds || !fresh(repo, &[&name])?.is_empty() {
            all.push(name);
        }
    }
    Ok(all)
}

/// The new files, all of them or those in some places. A folder that is another repository belongs to itself.
fn fresh(repo: &Repo, places: &[&str]) -> Outcome<Vec<String>> {
    let ran = cli::done(look(&repo.root).args(["ls-files", "--others", "--exclude-standard", "-z", "--"]).args(places), None)?;
    Ok(cli::fields(&ran.out).filter(|f| !f.ends_with(b"/")).map(|f| f.to_str_lossy().into_owned()).collect())
}

/// Every changed file by its name, also those in new folders.
pub fn each_name(repo: &Repo) -> Outcome<Vec<String>> {
    each_name_in(look(&repo.root))
}

/// The same, with a git that may write down which files only looked changed.
pub(super) fn each_name_in(mut asking: Command) -> Outcome<Vec<String>> {
    let ran = cli::done(asking.args(["status", "--porcelain=v1", "-z", "--untracked-files=all", "--no-renames"]), None)?;
    Ok(cli::fields(&ran.out).filter_map(|f| Some(f.get(3..)?.to_str_lossy().into_owned())).filter(|n| !n.ends_with('/')).collect())
}

/// What to compare with: a commit, or nothing at all.
pub(super) fn named(repo: &Repo, since: Option<ObjectId>) -> Outcome<String> {
    Ok(match since {
        Some(id) => id,
        None => ObjectId::empty_tree(repo.gix()?.object_hash()),
    }
    .to_string())
}

/// The files that aren't as they were in a commit, whether that was committed since or not.
pub fn since(repo: &Repo, from: Option<ObjectId>) -> Outcome<Vec<FileSum>> {
    let base = named(repo, from)?;
    let ask = |how: &str| cli::done(look(&repo.root).args(["diff", how, "-z", "--no-abbrev", "--no-ext-diff", "--no-textconv", "-M", &base, "--"]), None);
    let (raw, sums, new) = std::thread::scope(|s| {
        let (raw, sums) = (s.spawn(|| ask("--raw")), s.spawn(|| ask("--numstat")));
        let new = fresh(repo, &[]);
        (raw.join().expect("raw thread"), sums.join().expect("numstat thread"), new)
    });
    let (raw, sums, new) = (raw?, line_counts(&sums?.out), new?);
    let mut all: Vec<FileSum> = Vec::new();
    let mut fields = raw.out.split(|b| *b == 0).map(|f| f.to_str_lossy());
    while let Some(head) = fields.next().filter(|h| h.starts_with(':')) {
        // :100644 100644 id id R086
        let about: Vec<&str> = head.split(' ').collect();
        let (Some(how), Some(first)) = (about.get(4), fields.next()) else { break };
        let (path, old_path) = match how.as_bytes().first() {
            Some(b'R' | b'C') => (fields.next().unwrap_or_default().into_owned(), Some(first.into_owned())),
            _ => (first.into_owned(), None),
        };
        // one with conflicts is there twice
        if all.iter().any(|f| f.path == path) {
            continue;
        }
        let part = [about[0], about[1]].iter().any(|m| m.ends_with("160000"));
        let (kind, old_path) = match how.as_bytes().first() {
            Some(b'D') => (ChangeKind::Deleted, None),
            _ if part => (ChangeKind::Submodule, None),
            Some(b'A' | b'C') => (ChangeKind::New, None),
            Some(b'R') => (ChangeKind::Renamed, old_path),
            _ => (ChangeKind::Edited, None),
        };
        let lines = sums.get(&path);
        let (added, removed) = lines.copied().flatten().unwrap_or_default();
        all.push(FileSum { path, old_path, kind, added, removed, binary: lines == Some(&None) });
    }
    let new = new.into_iter().filter(|p| !all.iter().any(|f| f.path == *p)).collect();
    all.extend(count_new(&repo.root, new).into_iter().map(|c| c.sum));
    all.sort_by_cached_key(|f| super::order::by_path(&f.path));
    Ok(all)
}

/// What to compare the working files with.
pub fn base(repo: &Repo) -> Outcome<String> {
    if repo.head(&repo.gix()?)?.id.is_some() {
        return Ok("HEAD".into());
    }
    named(repo, None)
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
    seen_since(repo, sum, head(repo)?)
}

fn head(repo: &Repo) -> Outcome<Option<ObjectId>> {
    Ok(repo.head(&repo.gix()?)?.id)
}

fn seen_since(repo: &Repo, sum: &FileSum, since: Option<ObjectId>) -> Outcome<Seen> {
    let (mut seen, open) = sides(repo, &repo.gix()?, sum, since, || big::kept(repo, &sum.path))?;
    if open {
        let mut c = look(&repo.root);
        c.args(NOW).args([seen.way(), "-M", &named(repo, since)?, "--"]).args(&sum.old_path).arg(&sum.path);
        seen.fill(sum, read_patch(&cli::done(&mut c, None)?.out));
    }
    Ok(seen)
}

/// How git compares files with what they are now, and with what is staged.
const NOW: [&str; 6] = ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "-U3", "--inter-hunk-context=2"];
const STAGED: [&str; 6] = ["diff", "--cached", "--no-color", "--no-ext-diff", "--no-textconv", "-U3"];

impl Seen {
    fn way(&self) -> &'static str {
        diff::way_of_git(self.old.as_deref(), self.new.as_deref())
    }

    /// Takes over what git found.
    fn fill(&mut self, sum: &FileSum, mut hunks: Vec<Hunk>) {
        diff::polish(&mut hunks, self.old.as_deref().unwrap_or_default());
        self.note = nothing(sum, &hunks);
        self.hunks = hunks;
    }
}

/// What to say about a file without changed lines.
fn nothing(sum: &FileSum, hunks: &[Hunk]) -> Option<String> {
    hunks.is_empty().then(|| match sum.kind {
        ChangeKind::Renamed => "The file moved. Its content is the same.".to_string(),
        ChangeKind::Edited => "Only the file's permissions or type changed.".to_string(),
        _ => "The file is empty.".to_string(),
    })
}

/// A changed file, and whether git still has to compare its two sides.
fn sides(repo: &Repo, git: &gix::Repository, sum: &FileSum, since: Option<ObjectId>, kept: impl FnOnce() -> bool) -> Outcome<(Seen, bool)> {
    let file = repo.root.join(&sum.path);
    let only = |note: String| Ok((Seen { hunks: Vec::new(), old: None, new: None, note: Some(note), picture: None }, false));
    if sum.kind == ChangeKind::Submodule {
        return only(diff::part_note(gitlink(repo, &sum.path, since)?, parts::at(repo, &sum.path)));
    }
    let old = if sum.kind == ChangeKind::New { None } else { committed(git, sum.old_path.as_deref().unwrap_or(&sum.path), since)? };
    if old.as_deref().is_some_and(|b| big::pointer(b).is_some()) || kept() {
        let there = (sum.kind != ChangeKind::Deleted).then_some(file.as_path());
        let (note, picture) = big::told_now(repo, old.as_deref(), there)?;
        let new = there.filter(|f| picture.is_some() && f.metadata().is_ok_and(|m| m.len() <= HUGE as u64)).and_then(|f| std::fs::read(f).ok());
        let (old, new) = big::full(git, (old, new));
        return Ok((Seen { hunks: Vec::new(), old, new, note: Some(note), picture }, false));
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
        return Ok((Seen { hunks: Vec::new(), old, new, note: Some(note), picture }, false));
    }
    // git compares edited files itself, as it knows how each one is stored
    if old.is_some() && new.is_some() {
        return Ok((Seen { hunks: Vec::new(), old, new, note: None, picture: None }, true));
    }
    let hunks = diff::compare(old.as_deref().unwrap_or_default(), new.as_deref().unwrap_or_default());
    let note = nothing(sum, &hunks);
    Ok((Seen { hunks, old, new, note, picture: None }, false))
}

/// The commit of a submodule that belongs to a commit.
fn gitlink(repo: &Repo, path: &str, of: Option<ObjectId>) -> Outcome<Option<ObjectId>> {
    let git = repo.gix()?;
    let Some(id) = of else { return Ok(None) };
    let tree = git.find_commit(id).and_then(|c| c.tree()).map_err(unreadable)?;
    Ok(tree.lookup_entry_by_path(path).map_err(unreadable)?.filter(|e| e.mode().is_commit()).map(|e| e.object_id()))
}

/// A file as a commit has it.
fn committed(git: &gix::Repository, path: &str, of: Option<ObjectId>) -> Outcome<Option<Vec<u8>>> {
    let Some(id) = of else { return Ok(None) };
    let tree = git.find_commit(id).and_then(|c| c.tree()).map_err(unreadable)?;
    let Some(entry) = tree.lookup_entry_by_path(path).map_err(unreadable)? else { return Ok(None) };
    let blob = entry.object().map_err(unreadable)?.detach();
    Ok(Some(blob.data))
}

pub fn file(repo: &Repo, sum: &FileSum, all: bool, loose: bool) -> Outcome<FileDiff> {
    file_since(repo, sum, head(repo)?, all, loose)
}

/// One file of [`since`].
pub fn file_since(repo: &Repo, sum: &FileSum, since: Option<ObjectId>, all: bool, loose: bool) -> Outcome<FileDiff> {
    let mut s = seen_since(repo, sum, since)?;
    if loose && s.note.is_none() && s.old.is_some() && s.new.is_some() {
        s.hunks = diff::compare_loose(s.old.as_deref().unwrap_or_default(), s.new.as_deref().unwrap_or_default());
        s.note = s.hunks.is_empty().then(|| diff::ONLY_SPACES.into());
    }
    let (lines, hidden, widest) = diff::lines_of(&sum.path, &s.hunks, s.old.as_deref(), s.new.as_deref(), all, loose);
    let part = if sum.kind == ChangeKind::Submodule { parts::between(&repo.root, &sum.path, gitlink(repo, &sum.path, since)?, parts::at(repo, &sum.path)) } else { None };
    Ok(FileDiff { part, path: sum.path.clone(), old_path: sum.old_path.clone(), kind: sum.kind, lines, hidden, widest, note: s.note, picture: s.picture.is_some(), stamp: s.picture.unwrap_or_else(|| diff::stamp(&s.hunks)) })
}

/// A changed file as the last commit has it and as it is now.
pub fn versions(repo: &Repo, sum: &FileSum) -> Outcome<diff::Versions> {
    versions_since(repo, sum, head(repo)?)
}

pub fn versions_since(repo: &Repo, sum: &FileSum, since: Option<ObjectId>) -> Outcome<diff::Versions> {
    let s = seen_since(repo, sum, since)?;
    Ok((s.old, s.new))
}

/// Reads the hunks of a patch that covers one file.
pub fn read_patch(patch: &[u8]) -> Vec<Hunk> {
    read_patches(patch).concat()
}

/// Reads the hunks of a patch, file by file.
fn read_patches(patch: &[u8]) -> Vec<Vec<Hunk>> {
    let mut files: Vec<Vec<Hunk>> = Vec::new();
    // lines still to come in the open hunk, on both sides
    let (mut old_left, mut new_left) = (0u32, 0u32);
    for line in patch.split(|b| *b == b'\n') {
        if line.starts_with(b"\\") {
            if let Some(last) = files.last_mut().and_then(|f| f.last_mut()).and_then(|h| h.lines.last_mut()) {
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
            files.last_mut().and_then(|f| f.last_mut()).expect("a hunk is open").lines.push(RawLine { kind, text, unfinished: false });
        } else if line.starts_with(b"diff --git ") {
            files.push(Vec::new());
        } else if let Some(rest) = line.strip_prefix(b"@@ -") {
            // 12,7 +12,9 @@ inside
            let text = rest.to_str_lossy();
            let Some((ranges, inside)) = text.split_once(" @@") else { continue };
            let Some((old, new)) = ranges.split_once(" +") else { continue };
            let range = |r: &str| r.split_once(',').map_or_else(|| (r.parse().unwrap_or(0), 1), |(a, n)| (a.parse().unwrap_or(0), n.parse().unwrap_or(0)));
            let (old, new): ((u32, u32), (u32, u32)) = (range(old), range(new));
            (old_left, new_left) = (old.1, new.1);
            if files.is_empty() {
                files.push(Vec::new());
            }
            files.last_mut().expect("just made").push(Hunk { old_start: old.0, new_start: new.0, lines: Vec::new(), inside: inside.trim().to_string() });
        }
    }
    files
}

/// How many renamed files git gets at once. It may compare each old one with each new one.
const MOST_RENAMED: usize = 200;

/// Has git compare files, as many at once as it can take. Those it says nothing clear about are missing in the answer.
fn compared(repo: &Repo, how: &[&str], base: &str, files: &[(&FileSum, &'static str)]) -> Outcome<HashMap<String, Vec<Hunk>>> {
    let mut found = HashMap::new();
    let was: HashMap<&str, Option<&str>> = files.iter().map(|(f, _)| (f.path.as_str(), f.old_path.as_deref())).collect();
    let ways: BTreeSet<&str> = files.iter().map(|(_, way)| *way).collect();
    for way in ways {
        let mut left: Vec<&FileSum> = files.iter().filter(|f| f.1 == way).map(|f| f.0).collect();
        while !left.is_empty() {
            let (mut length, mut renamed) = (0, 0);
            // both names of a renamed file stay together
            let fit = left.iter().take_while(|f| {
                length += f.path.len() + 1 + f.old_path.as_ref().map_or(0, |o| o.len() + 1);
                renamed += f.old_path.is_some() as usize;
                length <= LONGEST_NAMED && renamed <= MOST_RENAMED
            });
            let some: Vec<&FileSum> = left.drain(..fit.count().max(1)).collect();
            // first a list with every name as it is, and then the patches in the same order
            let names = some.iter().flat_map(|f| f.old_path.iter().chain([&f.path]));
            let ran = cli::done(look(&repo.root).args(how).args([way, "--raw", "-z", "-p", "-M", base, "--"]).args(names), None)?;
            let (mut rest, mut names) = (ran.out.as_slice(), Vec::new());
            while let Some((about, name, after)) = rest.strip_prefix(b":").and_then(|r| {
                let (about, r) = r.split_once_str(b"\0")?;
                let (name, r) = r.split_once_str(b"\0")?;
                // `:100644 100644 id id R086`, and then both names
                let how = about.rsplit(|b| *b == b' ').next().and_then(|h| h.first().copied())?;
                let (old, name, r) = if how == b'R' { r.split_once_str(b"\0").map(|(new, r)| (Some(name), new, r))? } else { (None, name, r) };
                Some(((how, old), name, r))
            }) {
                names.push((name.to_str_lossy().into_owned(), about.0, about.1.map(|o| o.to_str_lossy().into_owned())));
                rest = after;
            }
            let patches = read_patches(rest.strip_prefix(b"\0").unwrap_or(rest));
            // a file that became a link has two patches, for example
            if patches.len() == names.len() && names.iter().all(|n| matches!(n.1, b'M' | b'A' | b'R' | b'D')) {
                // among many files, git may find that one came from another than it says when it only sees two
                let clear = |(name, how, old): &(String, u8, Option<String>)| *how != b'D' && was.get(name.as_str()) == Some(&old.as_deref());
                found.extend(names.into_iter().zip(patches).filter(|(n, _)| clear(n)).map(|(n, patch)| (n.0, patch)));
            }
        }
    }
    Ok(found)
}

/// Finds the changed lines that half staged files have beyond what is staged. Asking git about each one by itself took
/// six seconds for 400 files.
fn not_staged(repo: &Repo, sums: &[&FileSum], base: &str) -> Outcome<Vec<(Vec<u32>, u64)>> {
    if sums.is_empty() {
        return Ok(Vec::new());
    }
    let since = head(repo)?;
    let kept = big::kept_of(repo, &sums.iter().map(|s| s.path.as_str()).collect::<Vec<_>>());
    let git = repo.gix()?;
    let mut all = Vec::with_capacity(sums.len());
    for sum in sums {
        all.push(sides(repo, &git, sum, since, || kept.contains(&sum.path))?);
    }
    let open: Vec<_> = sums.iter().zip(&all).filter(|(_, a)| a.1).map(|(s, a)| (*s, a.0.way())).collect();
    let mut now = compared(repo, &NOW, base, &open)?;
    for (sum, (seen, open)) in sums.iter().zip(&mut all).filter(|(_, a)| a.1) {
        match now.remove(&sum.path).filter(|_| *open) {
            Some(hunks) => seen.fill(sum, hunks),
            None => *seen = seen_since(repo, sum, since)?,
        }
    }
    // both have to be compared the same way
    let worth: Vec<_> = sums.iter().zip(&all).filter(|(_, a)| !a.0.hunks.is_empty()).map(|(s, a)| (*s, a.0.way())).collect();
    let mut staged = compared(repo, &STAGED, base, &worth)?;
    let mut out = Vec::with_capacity(sums.len());
    for (sum, (seen, _)) in sums.iter().zip(all) {
        let staged = match staged.remove(&sum.path) {
            Some(hunks) => hunks,
            None if seen.hunks.is_empty() => Vec::new(),
            None => {
                let mut c = look(&repo.root);
                c.args(STAGED).args([seen.way(), "-M", base, "--"]).args(&sum.old_path).arg(&sum.path);
                read_patch(&cli::done(&mut c, None)?.out)
            }
        };
        out.push(beyond(&staged, &seen.hunks));
    }
    Ok(out)
}

/// The changed lines that are there now and not in what is staged, and which diff that counts in.
fn beyond(staged: &[Hunk], now: &[Hunk]) -> (Vec<u32>, u64) {
    let mut known: HashMap<(LineKind, Vec<u8>), Vec<u32>> = HashMap::new();
    for (kind, at, text) in placed(staged) {
        known.entry((kind, text)).or_default().push(at);
    }
    let mut out = Vec::new();
    for (n, (kind, at, text)) in placed(now).into_iter().enumerate() {
        let near = if kind == LineKind::Removed { 0 } else { 2 };
        let places = known.entry((kind, text)).or_default();
        match places.iter().enumerate().map(|(i, p)| (p.abs_diff(at), i)).min().filter(|(far, _)| *far <= near) {
            Some((_, i)) => drop(places.remove(i)),
            None => out.push(n as u32),
        }
    }
    (out, diff::stamp(now))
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
    #[test]
    fn many_files_are_compared_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let git = |args: &[&str]| assert!(std::process::Command::new("git").current_dir(dir.path()).args(["-c", "user.name=T", "-c", "user.email=t@example.com"]).args(args).output().unwrap().status.success(), "{args:?}");
        let names = ["a b.txt", "ķēde \"x\".txt", "tab\there.txt", "-dash.txt", "*.txt", "z.txt"];
        let write = |more: &str| names.iter().for_each(|n| std::fs::write(dir.path().join(n), format!("one\ntwo\n{more}")).unwrap());
        git(&["init", "-q"]);
        write("");
        git(&["add", "."]);
        git(&["commit", "-qm", "One"]);
        write("diff --git a/x b/x\n@@ -1 +1 @@\n");
        std::fs::write(dir.path().join("new.txt"), "new\n").unwrap();
        git(&["add", "."]);
        write("three\n");
        let repo = Repo::open(dir.path()).unwrap();
        let way = diff::way_of_git(None, None);
        let sum = |path: &str, old: Option<&str>| FileSum { path: path.into(), old_path: old.map(Into::into), kind: ChangeKind::Edited, added: 0, removed: 0, binary: false };
        let sums: Vec<_> = names.iter().chain(&["new.txt"]).map(|n| sum(n, None)).collect();
        let all: Vec<_> = sums.iter().map(|s| (s, way)).collect();
        for how in [&NOW, &STAGED] {
            let found = compared(&repo, how, "HEAD", &all).unwrap();
            assert_eq!(found.len(), all.len(), "{:?}", found.keys());
            for name in sums.iter().map(|s| &s.path) {
                let one = cli::done(look(&repo.root).args(how).args([way, "-M", "HEAD", "--", name]), None).unwrap();
                assert_eq!(diff::stamp(&found[name]), diff::stamp(&read_patch(&one.out)), "{name}");
                assert_eq!(found[name].len(), 1, "{name}");
            }
        }
    }

    #[test]
    fn many_renamed_files_are_compared_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let git = |args: &[&str]| assert!(std::process::Command::new("git").current_dir(dir.path()).args(["-c", "user.name=T", "-c", "user.email=t@example.com"]).args(args).output().unwrap().status.success(), "{args:?}");
        let text = |n: usize| (0..30).map(|l| format!("line {l} of {n}\n")).collect::<String>();
        let (old, new) = (|n: usize| format!("was/a b {n}.txt"), |n: usize| format!("is/ķ \t{n}.txt"));
        git(&["init", "-q"]);
        std::fs::create_dir(dir.path().join("was")).unwrap();
        // more than git gets at once
        let many = MOST_RENAMED + 20;
        (0..many).for_each(|n| std::fs::write(dir.path().join(old(n)), text(n)).unwrap());
        std::fs::write(dir.path().join("same.txt"), text(900)).unwrap();
        git(&["add", "."]);
        git(&["commit", "-qm", "One"]);
        std::fs::create_dir(dir.path().join("is")).unwrap();
        (0..many).for_each(|n| std::fs::rename(dir.path().join(old(n)), dir.path().join(new(n))).unwrap());
        (0..many).for_each(|n| std::fs::write(dir.path().join(new(n)), text(n) + "staged\n").unwrap());
        std::fs::write(dir.path().join("same.txt"), text(900) + "staged\n").unwrap();
        git(&["add", "."]);
        (0..many).for_each(|n| std::fs::write(dir.path().join(new(n)), format!("first\n{}staged\n", text(n))).unwrap());
        std::fs::write(dir.path().join("same.txt"), text(900) + "staged\nlater\n").unwrap();

        let repo = Repo::open(dir.path()).unwrap();
        let all = read(&repo).unwrap().changes;
        assert_eq!(all.len(), many + 1);
        let way = diff::way_of_git(None, None);
        let sums: Vec<_> = all.iter().map(|c| (&c.sum, way)).collect();
        for (how, lines) in [(&NOW, 2), (&STAGED, 1)] {
            let found = compared(&repo, how, "HEAD", &sums).unwrap();
            // none of them had to be asked about by itself
            assert_eq!(found.len(), all.len());
            for (sum, _) in sums.iter().step_by(20) {
                let one = cli::done(look(&repo.root).args(how).args([way, "-M", "HEAD", "--"]).args(&sum.old_path).arg(&sum.path), None).unwrap();
                assert_eq!(diff::stamp(&found[&sum.path]), diff::stamp(&read_patch(&one.out)), "{}", sum.path);
                let changed = found[&sum.path].iter().flat_map(|h| &h.lines).filter(|l| l.kind != LineKind::Same).count();
                assert_eq!(changed, lines, "{}", sum.path);
            }
        }
        // what was typed after staging is left out of both kinds
        for c in &all {
            assert_eq!((c.sum.old_path.is_some(), c.staged, c.left_out.len()), (c.sum.path != "same.txt", true, 1), "{}", c.sum.path);
        }
        // one that isn't what git finds is left to be asked about by itself
        let wrong = sum_of(&new(0), &old(1));
        assert!(compared(&repo, &STAGED, "HEAD", &[(&wrong, way)]).unwrap().is_empty());
    }

    fn sum_of(path: &str, old: &str) -> FileSum {
        FileSum { path: path.into(), old_path: Some(old.into()), kind: ChangeKind::Renamed, added: 0, removed: 0, binary: false }
    }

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

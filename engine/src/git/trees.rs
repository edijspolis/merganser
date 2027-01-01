//! Several folders for one repository, each with a branch of its own. Git calls them worktrees.

use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look};
use super::repo::{doing, Repo};
use super::diff::{ChangeKind, FileDiff, FileSum, Versions};
use super::{branches, compare, fault::unreadable, ops, patch, remotes, status, Fault, FaultKind, Outcome};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Tree {
    pub path: String,
    pub branch: Option<String>,
    pub id: Option<ObjectId>,
    /// The folder the others came from. It can't be removed.
    pub main: bool,
    /// The one that is open.
    pub here: bool,
    /// Why git keeps it from being removed, if it does.
    pub locked: Option<String>,
    /// The folder isn't there any more.
    pub gone: bool,
}

/// What goes when a folder goes.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Stake {
    pub changed: Vec<String>,
    /// Commits that are on no branch.
    pub loose: u32,
    /// A merge or similar isn't finished.
    pub doing: bool,
    /// Submodules were downloaded there.
    pub nested: bool,
}

/// Takes `.` and `..` out of a path without looking at the disk.
pub fn tidy(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for part in path.components() {
        match part {
            Component::CurDir => {}
            Component::ParentDir => drop(out.pop()),
            part => out.push(part),
        }
    }
    out
}

/// The path of a folder the way git lists it, which on Windows is with slashes. The list is searched for it.
fn as_listed(path: &str) -> String {
    if cfg!(windows) { path.replace('\\', "/") } else { path.into() }
}

/// How to get from one folder to a path.
pub fn between(from: &Path, to: &Path) -> PathBuf {
    let same = from.components().zip(to.components()).take_while(|(a, b)| a == b).count();
    let up = from.components().skip(same).map(|_| Component::ParentDir);
    up.chain(to.components().skip(same)).collect()
}

/// The folders where branches are open, except this one. Git doesn't let two folders have the same branch.
pub fn elsewhere(repo: &Repo) -> HashMap<String, String> {
    if repo.common_dir.join("reftable").is_dir() {
        // what they have open isn't in files, so git has to say it
        let all = if places(repo).is_empty() { Vec::new() } else { list(repo).unwrap_or_default() };
        return all.into_iter().filter(|t| !t.here).filter_map(|t| Some((t.branch?, as_listed(&t.path)))).collect();
    }
    let on = |dir: &Path| Some(std::fs::read_to_string(dir.join("HEAD")).ok()?.trim().strip_prefix("ref: refs/heads/")?.to_string());
    let mut all = HashMap::new();
    if repo.git_dir != repo.common_dir && repo.common_dir.ends_with(".git") {
        if let (Some(branch), Some(root)) = (on(&repo.common_dir), repo.common_dir.parent()) {
            all.insert(branch, as_listed(&root.to_string_lossy()));
        }
    }
    for dir in std::fs::read_dir(repo.common_dir.join("worktrees")).into_iter().flatten().flatten().map(|e| e.path()) {
        if std::fs::canonicalize(&dir).ok() == std::fs::canonicalize(&repo.git_dir).ok() {
            continue;
        }
        let Ok(file) = std::fs::read_to_string(dir.join("gitdir")) else { continue };
        if let (Some(branch), Some(root)) = (on(&dir), tidy(&dir.join(file.trim())).parent()) {
            all.insert(branch, as_listed(&root.to_string_lossy()));
        }
    }
    all
}

/// Fails when a branch is open in another folder.
pub fn only_here(repo: &Repo, branch: &str) -> Outcome<()> {
    match elsewhere(repo).get(branch) {
        Some(path) => Err(Fault::other(format!("{branch} is open in another folder, {path}."))),
        None => Ok(()),
    }
}

/// All folders of the repository, the main one first.
pub fn list(repo: &Repo) -> Outcome<Vec<Tree>> {
    let text = cli::done(look(&repo.root).args(["worktree", "list", "--porcelain"]), None)?.text();
    let real = |p: &str| std::fs::canonicalize(p).unwrap_or_else(|_| p.into());
    let here = std::fs::canonicalize(&repo.root)?;
    let mut all = Vec::new();
    for (i, block) in text.split("\n\n").filter(|b| !b.trim().is_empty()).enumerate() {
        let (mut t, mut bare) = (Tree { main: i == 0, ..Tree::default() }, false);
        for line in block.lines() {
            let (what, rest) = line.split_once(' ').unwrap_or((line, ""));
            match what {
                "worktree" => t.path = rest.into(),
                "HEAD" => t.id = ObjectId::from_hex(rest.as_bytes()).ok().filter(|id| !id.is_null()),
                "branch" => t.branch = Some(rest.trim_start_matches("refs/heads/").into()),
                "locked" => t.locked = Some(rest.into()),
                "prunable" => t.gone = true,
                "bare" => bare = true,
                _ => {}
            }
        }
        // a locked one is never called prunable
        t.gone |= !t.main && !Path::new(&t.path).join(".git").exists();
        t.here = !t.gone && real(&t.path) == here;
        if !bare {
            all.push(t);
        }
    }
    all.sort_by_key(|t| (!t.main, t.path.to_lowercase()));
    Ok(all)
}

fn find(repo: &Repo, path: &str) -> Outcome<Tree> {
    list(repo)?.into_iter().find(|t| t.path == path).ok_or_else(|| Fault::new(FaultKind::Stale, "This folder isn't on the list any more."))
}

/// Finds out what would be lost with a folder.
pub fn stake(repo: &Repo, path: &str) -> Outcome<Stake> {
    at_stake(repo, &find(repo, path)?)
}

fn at_stake(repo: &Repo, tree: &Tree) -> Outcome<Stake> {
    let mut stake = Stake::default();
    if let (Some(id), None) = (tree.id, &tree.branch) {
        let ran = cli::done(look(&repo.root).args(["rev-list", "--count", &id.to_string(), "--not", "--branches", "--tags", "--remotes"]), None)?;
        stake.loose = ran.text().trim().parse().map_err(unreadable)?;
    }
    if !tree.gone {
        let there = Repo::open(Path::new(&tree.path))?;
        stake.changed = status::names(&there)?;
        stake.doing = doing(&there.gix()?).is_some();
        stake.nested = std::fs::read_dir(there.git_dir.join("modules")).is_ok_and(|mut d| d.next().is_some());
    }
    Ok(stake)
}

/// Where the other folders of this repository are, as they wrote it down themselves. Asks nobody, so it costs nothing.
pub fn places(repo: &Repo) -> Vec<PathBuf> {
    let all = std::fs::read_dir(repo.common_dir.join("worktrees")).into_iter().flatten().flatten();
    // this is the path of the .git file in the folder
    all.filter_map(|e| Some(Path::new(std::fs::read_to_string(e.path().join("gitdir")).ok()?.trim_end()).parent()?.to_path_buf())).collect()
}

/// What someone did in a folder that isn't here yet.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Work {
    pub tree: Tree,
    /// Files that aren't committed.
    pub changed: u32,
    /// Commits that the branch here lacks.
    pub commits: u32,
    /// When that was, as far as the files and commits tell.
    pub time: i64,
    /// All of it is here as well, committed or not.
    pub same: bool,
}

/// More changed files than this don't make the time any better.
const MOST_ASKED: usize = 300;

/// What goes on in the other folders, the latest first, and after them this one. Nothing when there is only one.
pub fn at_work(repo: &Repo) -> Outcome<Vec<Work>> {
    at_work_when(repo, SLOW)
}

/// The same, with another idea of what is slow.
pub fn at_work_when(repo: &Repo, slow: Duration) -> Outcome<Vec<Work>> {
    if places(repo).is_empty() {
        return Ok(Vec::new());
    }
    let all = list(repo)?;
    let head = all.iter().find(|t| t.here).and_then(|t| t.id);
    let (here, others): (Vec<_>, Vec<_>) = all.into_iter().filter(|t| !t.gone).partition(|t| t.here);
    let mut busy = Vec::new();
    // a few at a time, as each one reads a whole folder
    for some in others.chunks(4) {
        busy.extend(std::thread::scope(|s| {
            let asked: Vec<_> = some.iter().map(|t| s.spawn(move || work(repo, t, head, slow))).collect();
            // one that can't be read doesn't hide the rest
            asked.into_iter().filter_map(|a| a.join().ok()?.ok()).collect::<Vec<_>>()
        }));
    }
    busy.sort_by_key(|w| std::cmp::Reverse(w.time));
    busy.extend(here.into_iter().map(|tree| Work { tree, changed: 0, commits: 0, time: 0, same: true }));
    Ok(busy)
}

/// Looking into a folder took long, when its index was like this.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Looked {
    index: SystemTime,
    /// Git had its chance to write down what it found out.
    told: bool,
}

/// Longer than this is worth doing something about.
const SLOW: Duration = Duration::from_millis(150);
/// Someone who wrote the index a moment ago may be about to do it again.
const QUIET: Duration = Duration::from_secs(5);

/// The changed files of another folder. Right after git filled a folder it can't tell by the times of the files that they
/// are unchanged, so it reads them, each time, until it may write that down. That takes a lock for a moment, which could
/// be in the way of whoever works there. So it is done only where it helps, when nobody is at it, and once for each index.
fn changed(repo: &Repo, there: &Repo, slow: Duration) -> Outcome<Vec<String>> {
    let index = || there.git_dir.join("index").metadata().and_then(|m| m.modified()).ok();
    let known = || repo.looks.lock().unwrap().get(&there.root).copied();
    let before = index();
    let tell = before.is_some_and(|at| known() == Some(Looked { index: at, told: false }) && at.elapsed().is_ok_and(|t| t >= QUIET));
    let start = Instant::now();
    let files = status::each_name_in(if tell { git(&there.root) } else { look(&there.root) })?;
    if let Some(at) = if tell { index() } else { before } {
        // it may be a big folder, where nothing helps
        if tell || start.elapsed() >= slow && known().is_none_or(|k| k.index != at) {
            repo.looks.lock().unwrap().insert(there.root.clone(), Looked { index: at, told: tell });
        }
    }
    Ok(files)
}

fn work(repo: &Repo, tree: &Tree, head: Option<ObjectId>, slow: Duration) -> Outcome<Work> {
    let there = Repo::open(Path::new(&tree.path))?;
    let files = changed(repo, &there, slow)?;
    let stamp = |f: &String| Some(there.root.join(f).symlink_metadata().ok()?.modified().ok()?.duration_since(std::time::UNIX_EPOCH).ok()?.as_secs() as i64);
    let mut time = files.iter().take(MOST_ASKED).filter_map(stamp).max().unwrap_or(0);
    let mut commits = 0;
    // the folder they all came from goes on by itself, so only what isn't committed is news there
    if let (Some(id), false) = (tree.id.filter(|id| Some(*id) != head), tree.main) {
        let mut c = look(&repo.root);
        c.args(["rev-list", "--count", &id.to_string()]).args(head.map(|h| format!("^{h}")));
        commits = cli::done(&mut c, None)?.text().trim().parse().map_err(unreadable)?;
        if commits > 0 {
            let ran = cli::done(look(&repo.root).args(["log", "-1", "--no-show-signature", "--format=%ct", &id.to_string()]), None)?;
            time = time.max(ran.text().trim().parse().unwrap_or(0));
        }
    }
    // while someone works there, one of these files differs, and the rest needn't be asked
    let mut same = files.len() <= MOST_ASKED && files.iter().all(|f| alike(repo, &there, f));
    if let (true, true, Some(here), Some(id)) = (same, commits > 0, head, tree.id) {
        let since = compare::base(repo, here, id)?.unwrap_or(here);
        let ran = cli::done(look(&there.root).args(["diff", "--name-only", "-z", "--no-renames", "--no-ext-diff", &since.to_string(), "--"]), None)?;
        same = cli::fields(&ran.out).all(|f| alike(repo, &there, &f.to_str_lossy()));
    }
    Ok(Work { tree: tree.clone(), changed: files.len() as u32, commits, time, same })
}

/// Whether a file is the same in two folders, or in neither of them.
fn alike(one: &Repo, other: &Repo, path: &str) -> bool {
    let (one, other) = (one.root.join(path), other.root.join(path));
    let (Ok(a), Ok(b)) = (one.symlink_metadata(), other.symlink_metadata()) else {
        return one.symlink_metadata().is_err() && other.symlink_metadata().is_err();
    };
    // a submodule is a folder, and what is in it can't be told that easily
    if a.is_dir() || b.is_dir() || a.is_symlink() != b.is_symlink() || a.len() != b.len() || runs(&a) != runs(&b) {
        return false;
    }
    if a.is_symlink() {
        return std::fs::read_link(&one).ok() == std::fs::read_link(&other).ok();
    }
    same_bytes(&one, &other).unwrap_or(false)
}

#[cfg(unix)]
fn runs(m: &std::fs::Metadata) -> bool {
    std::os::unix::fs::PermissionsExt::mode(&m.permissions()) & 0o100 != 0
}

#[cfg(not(unix))]
fn runs(_: &std::fs::Metadata) -> bool {
    false
}

/// Compares piece by piece, as files can be big.
fn same_bytes(one: &Path, other: &Path) -> std::io::Result<bool> {
    use std::io::BufRead;
    let mut a = std::io::BufReader::with_capacity(1 << 16, std::fs::File::open(one)?);
    let mut b = std::io::BufReader::with_capacity(1 << 16, std::fs::File::open(other)?);
    loop {
        let (x, y) = (a.fill_buf()?, b.fill_buf()?);
        let n = x.len().min(y.len());
        if n == 0 {
            return Ok(x.len() == y.len());
        }
        if x[..n] != y[..n] {
            return Ok(false);
        }
        a.consume(n);
        b.consume(n);
    }
}

/// Everything a folder has that the branch here lacks, committed or not.
#[derive(Clone, Debug)]
pub struct Review {
    pub tree: Tree,
    /// The commit it is compared with: the last one that both have.
    pub since: Option<ObjectId>,
    pub commits: compare::Only,
    pub files: Vec<FileSum>,
    /// How many of them aren't committed, at least in part.
    pub open: u32,
    /// How many of them are different here.
    pub missing: u32,
}

pub fn review(repo: &Repo, path: &str) -> Outcome<Review> {
    let tree = find(repo, path)?;
    let there = open(&tree)?;
    let head = repo.head(&repo.gix()?)?.id;
    let (since, commits) = match (head, tree.id) {
        (Some(here), Some(id)) => {
            let met = compare::meet(repo, here, id)?;
            // without a commit in common, all that differs is what there is to say
            (met.base.or(Some(here)), met.right)
        }
        (_, id) => (id, compare::Only::default()),
    };
    let (files, open) = std::thread::scope(|s| {
        let open = s.spawn(|| status::each_name(&there));
        (status::since(&there, since), open.join().expect("status thread"))
    });
    let files = files?;
    let missing = files.iter().filter(|f| !is_here(repo, &there, f)).count() as u32;
    Ok(Review { tree, since, commits, files, open: open?.len() as u32, missing })
}

fn is_here(repo: &Repo, there: &Repo, file: &FileSum) -> bool {
    alike(repo, there, &file.path) && file.old_path.as_ref().is_none_or(|old| alike(repo, there, old))
}

/// Changes the files here the way a folder changed them, all of them or none, and commits nothing. The folder stays as
/// it is. Says how many files that were, and how to take it back.
pub fn bring(repo: &Repo, path: &str) -> Outcome<(u32, ops::Undo)> {
    repo.nothing_under_way()?;
    let r = review(repo, path)?;
    let there = open(&r.tree)?;
    let files: Vec<FileSum> = r.files.into_iter().filter(|f| !is_here(repo, &there, f)).collect();
    if files.is_empty() {
        return Err(Fault::other("All of that is here already."));
    }
    if let Some(f) = files.iter().find(|f| f.kind == ChangeKind::Submodule) {
        return Err(Fault::other(format!("{} is a submodule, and those can't be copied. Commit it there, and merge the branch.", f.path)));
    }
    let text = patch::since(&there, &status::named(&there, r.since)?, &files)?;
    let undo = patch::apply(repo, &text).map_err(|f| match f.kind {
        FaultKind::Stale => Fault::other(format!("Nothing was copied, as it doesn't fit here. {}", f.detail)).detail("If you copied from that folder before, undo that first. Otherwise commit what is there, and merge the branch: then you can decide line by line."),
        _ => f,
    })?;
    Ok((files.len() as u32, undo))
}

fn open(tree: &Tree) -> Outcome<Repo> {
    if tree.gone {
        return Err(Fault::new(FaultKind::Stale, "This folder isn't there any more."));
    }
    Repo::open(Path::new(&tree.path))
}

/// One file of a review.
pub fn review_file(repo: &Repo, path: &str, since: Option<ObjectId>, sum: &FileSum, all: bool, loose: bool) -> Outcome<FileDiff> {
    status::file_since(&open(&find(repo, path)?)?, sum, since, all, loose)
}

pub fn review_versions(repo: &Repo, path: &str, since: Option<ObjectId>, sum: &FileSum) -> Outcome<Versions> {
    status::versions_since(&open(&find(repo, path)?)?, sum, since)
}

/// What to put into a new folder.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Start<'a> {
    Branch(&'a str),
    /// One that exists only on the server.
    Remote(&'a str),
    /// A new one, from where you are.
    New(&'a str),
}

/// Makes a folder with a branch in it. A path that isn't absolute begins at the repository.
pub fn add(repo: &Repo, start: Start, path: &str) -> Outcome<String> {
    let path = tidy(&repo.root.join(path.trim()));
    let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    if path.starts_with(&repo.root) || path.starts_with(&repo.common_dir) {
        return Err(Fault::other("Choose a folder outside this one, or git takes it for a part of it."));
    }
    if std::fs::read_dir(&path).map_or(path.exists(), |mut d| d.next().is_some()) {
        return Err(Fault::other(format!("There already is something in {name}. Choose another folder.")));
    }
    let to = path.to_str().ok_or_else(|| Fault::other("Git can't use the name of that folder."))?;
    let mut c = git(&repo.root);
    c.args(["worktree", "add", "--quiet"]);
    match start {
        Start::Branch(branch) => {
            only_here(repo, branch)?;
            c.args(["--", to, branch]);
        }
        Start::Remote(branch) => {
            let names = remotes::names(&repo.gix()?);
            let (server, bare) = remotes::split(&names, branch).unwrap_or(("copy", branch));
            let taken = branches::at(repo, &format!("refs/heads/{bare}"))?.is_some();
            let local = if taken { format!("{server}-{bare}") } else { bare.into() };
            c.args(["--track", "-b", &local, "--", to]).arg(format!("refs/remotes/{branch}"));
        }
        Start::New(branch) => {
            branches::check_name(repo, branch)?;
            c.args(["--no-track", "-b", branch, "--", to, "HEAD"]);
        }
    }
    cli::done(&mut c, None)?;
    Ok(as_listed(to))
}

/// Removes a folder. Changes in it are stashed first, or lost, or else they keep it from going.
pub fn remove(repo: &Repo, path: &str, stash: bool, lose: bool) -> Outcome<Option<ObjectId>> {
    let tree = find(repo, path)?;
    let name = Path::new(path).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    if tree.main || tree.here {
        return Err(Fault::other(if tree.main { "The other folders need this one, so it can't be removed." } else { "This folder is open. Open another one first." }));
    }
    if let Some(why) = &tree.locked {
        return Err(Fault::other(format!("{name} is locked, so it stays. In a terminal, \"git worktree unlock\" changes that.")).detail(why));
    }
    let stake = at_stake(repo, &tree)?;
    let mut stashed = None;
    if !lose {
        if stake.doing {
            return Err(Fault::new(FaultKind::Unfinished, format!("Something in {name} isn't finished. Open it and finish or cancel that first.")));
        }
        if stake.loose > 0 {
            return Err(Fault::other(format!("{name} has commits that are on no branch. Open it and start a branch there first.")));
        }
        if stake.nested {
            return Err(Fault::other(format!("{name} has submodules, and commits in them may be nowhere else.")));
        }
        if !stake.changed.is_empty() {
            if !stash {
                return Err(Fault::new(FaultKind::LocalChanges, format!("{name} has changes that aren't committed.")));
            }
            stashed = ops::stash(&Repo::open(Path::new(path))?, &format!("From the folder {name}"))?;
        }
    }
    let mut c = git(&repo.root);
    c.args(["worktree", "remove"]).args(lose.then_some("--force")).args(["--", path]);
    cli::done(&mut c, None)?;
    Ok(stashed)
}

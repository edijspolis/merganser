//! Several folders for one repository, each with a branch of its own. Git calls them worktrees.

use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};

use gix::ObjectId;

use super::cli::{self, git, look};
use super::repo::{doing, Repo};
use super::{branches, fault::unreadable, ops, remotes, status, Fault, FaultKind, Outcome};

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

/// How to get from one folder to a path.
pub fn between(from: &Path, to: &Path) -> PathBuf {
    let same = from.components().zip(to.components()).take_while(|(a, b)| a == b).count();
    let up = from.components().skip(same).map(|_| Component::ParentDir);
    up.chain(to.components().skip(same)).collect()
}

/// The folders where branches are open, except this one. Git doesn't let two folders have the same branch.
pub fn elsewhere(repo: &Repo) -> HashMap<String, String> {
    let on = |dir: &Path| Some(std::fs::read_to_string(dir.join("HEAD")).ok()?.trim().strip_prefix("ref: refs/heads/")?.to_string());
    let mut all = HashMap::new();
    if repo.git_dir != repo.common_dir && repo.common_dir.ends_with(".git") {
        if let (Some(branch), Some(root)) = (on(&repo.common_dir), repo.common_dir.parent()) {
            all.insert(branch, root.to_string_lossy().into_owned());
        }
    }
    for dir in std::fs::read_dir(repo.common_dir.join("worktrees")).into_iter().flatten().flatten().map(|e| e.path()) {
        if std::fs::canonicalize(&dir).ok() == std::fs::canonicalize(&repo.git_dir).ok() {
            continue;
        }
        let Ok(file) = std::fs::read_to_string(dir.join("gitdir")) else { continue };
        if let (Some(branch), Some(root)) = (on(&dir), tidy(&dir.join(file.trim())).parent()) {
            all.insert(branch, root.to_string_lossy().into_owned());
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
    Ok(to.into())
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

//! Repositories inside this one. Git calls them submodules, and each commit says which of their commits it goes with.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look, Stop};
use super::ops::Undo;
use super::repo::Repo;
use super::{keys, lines, ops, Fault, FaultKind, Outcome};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Part {
    pub path: String,
    pub url: String,
    /// The commit that belongs here.
    pub wanted: Option<ObjectId>,
    /// The commit that is here. Nothing, when it wasn't downloaded.
    pub at: Option<ObjectId>,
    pub branch: Option<String>,
    /// The commit that belongs here was downloaded.
    pub known: bool,
    /// Commits that are here but don't belong here, and the other way round.
    pub ahead: u32,
    pub behind: u32,
    /// Commits that are on no branch, so that going elsewhere would leave them behind.
    pub loose: u32,
    /// Files in it were changed.
    pub changed: bool,
}

/// How many of them to look at at once.
const TOGETHER: usize = 8;
/// More commits than this aren't listed.
const MOST: usize = 50;

pub fn any(repo: &Repo) -> bool {
    repo.root.join(".gitmodules").is_file()
}

/// The submodules by their path, with the address of each.
fn named(repo: &Repo) -> Outcome<BTreeMap<String, String>> {
    if !any(repo) {
        return Ok(BTreeMap::new());
    }
    // while the file is in conflict, it can't be read
    let ran = cli::run(look(&repo.root).args(["config", "-z", "--file", ".gitmodules", "--get-regexp", r"^submodule\..*\.(path|url)$"]), None)?;
    let (mut paths, mut urls) = (BTreeMap::new(), BTreeMap::new());
    for entry in cli::fields(&ran.out) {
        let text = entry.to_str_lossy();
        let Some((key, value)) = text.split_once('\n') else { continue };
        if let Some(name) = key.strip_suffix(".path") {
            paths.insert(name.to_string(), value.to_string());
        } else if let Some(name) = key.strip_suffix(".url") {
            urls.insert(name.to_string(), value.to_string());
        }
    }
    Ok(paths.into_iter().map(|(name, path)| (path, urls.remove(&name).unwrap_or_default())).collect())
}

/// The repository at a path in this one, if it was downloaded.
fn inside(root: &Path, path: &str) -> Option<Repo> {
    let there = root.join(path);
    // without this, git would find the outer one
    there.join(".git").symlink_metadata().ok()?;
    Repo::open(&there).ok()
}

fn count(repo: &Repo, args: &[&str]) -> Outcome<u32> {
    let ran = cli::done(look(&repo.root).args(["rev-list", "--count"]).args(args), None)?;
    ran.text().trim().parse().map_err(super::fault::unreadable)
}

fn has(repo: &Repo, id: ObjectId) -> bool {
    cli::run(look(&repo.root).args(["cat-file", "-e", &format!("{id}^{{commit}}")]), None).is_ok_and(|r| r.ok())
}

/// All submodules and how they are.
pub fn list(repo: &Repo) -> Outcome<Vec<Part>> {
    let named = named(repo)?;
    if named.is_empty() {
        return Ok(Vec::new());
    }
    let listed = cli::done(look(&repo.root).args(["ls-files", "--stage", "-z", "--"]).args(named.keys()), None)?;
    let mut parts = Vec::new();
    for entry in cli::fields(&listed.out) {
        // `160000 <id> 0<tab>path`; in a conflict there is one for each side, and yours counts
        let text = entry.to_str_lossy();
        let Some((about, path)) = text.split_once('\t') else { continue };
        let mut words = about.split(' ');
        let (Some("160000"), Some(id), Some("0" | "2")) = (words.next(), words.next(), words.next()) else { continue };
        let url = named.get(path).cloned().unwrap_or_default();
        parts.push(Part { path: path.into(), url, wanted: ObjectId::from_hex(id.as_bytes()).ok(), ..Part::default() });
    }
    for some in parts.chunks_mut(TOGETHER) {
        std::thread::scope(|s| {
            let work: Vec<_> = some.iter_mut().map(|p| s.spawn(|| look_into(repo, p))).collect();
            work.into_iter().try_for_each(|w| w.join().expect("submodule thread"))
        })?;
    }
    Ok(parts)
}

fn look_into(repo: &Repo, part: &mut Part) -> Outcome<()> {
    let Some(there) = inside(&repo.root, &part.path) else { return Ok(()) };
    let head = there.head(&there.gix()?)?;
    let (Some(at), Some(wanted)) = (head.id, part.wanted) else { return Ok(()) };
    (part.at, part.branch) = (Some(at), head.branch);
    part.known = at == wanted || has(&there, wanted);
    part.changed = super::status::count(&there)? > 0;
    let (at, wanted) = (at.to_string(), wanted.to_string());
    if part.known && at != wanted {
        part.ahead = count(&there, &[&at, "--not", &wanted])?;
        part.behind = count(&there, &[&wanted, "--not", &at])?;
    }
    if part.branch.is_none() {
        part.loose = count(&there, &[at.as_str(), "--not", "--branches", "--tags", "--remotes"].into_iter().chain(part.known.then_some(wanted.as_str())).collect::<Vec<_>>())?;
    }
    Ok(())
}

/// A branch that was made so that commits don't get lost.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Kept {
    pub path: String,
    pub branch: String,
}

/// Puts commits that are on no branch on one, in a submodule and those inside it.
fn keep(repo: &Repo, path: &str, shown: &str, kept: &mut Vec<Kept>) -> Outcome<()> {
    let Some(there) = inside(&repo.root, path) else { return Ok(()) };
    let head = there.head(&there.gix()?)?;
    if let (Some(at), None) = (head.id, head.branch) {
        if count(&there, &[&at.to_string(), "--not", "--branches", "--tags", "--remotes"])? > 0 {
            let branch = format!("kept-{}", at.to_hex_with_len(7));
            cli::done(git(&there.root).args(["branch", "--no-track", &branch, &at.to_string()]), None)?;
            kept.push(Kept { path: shown.into(), branch });
        }
    }
    for inner in named(&there)?.keys() {
        keep(&there, inner, &format!("{shown}/{inner}"), kept)?;
    }
    Ok(())
}

/// Downloads submodules, or moves them to the commits that belong here. Commits in them that are on no branch get one first.
pub fn update(repo: &Repo, paths: &[String], stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<Vec<Kept>> {
    let known = named(repo)?;
    if let Some(odd) = paths.iter().find(|p| !known.contains_key(*p)) {
        return Err(Fault::new(FaultKind::Stale, format!("There is no submodule at {odd} any more.")));
    }
    let mut kept = Vec::new();
    for (i, path) in paths.iter().enumerate() {
        let part = |p: f64| (i as f64 + p) / paths.len() as f64;
        step(part(0.0));
        keep(repo, path, path, &mut kept)?;
        let args = ["submodule", "update", "--init", "--recursive", "--progress", "--", path];
        let fresh = if cfg!(windows) { untouched(repo, path)? } else { None };
        keys::talk(&repo.root, &args, stop, |s| step(part(ops::progress(s).unwrap_or(0.0)))).map_err(|f| {
            if let (Some(store), FaultKind::Stopped) = (&fresh, f.kind) {
                sweep(store, &repo.root.join(path));
            }
            excuse(f, path)
        })?;
    }
    Ok(kept)
}

/// Where git will keep a submodule, when there is nothing of it on this computer yet.
fn untouched(repo: &Repo, path: &str) -> Outcome<Option<PathBuf>> {
    let Some(name) = name_of(repo, path)? else { return Ok(None) };
    let (store, folder) = (repo.git_dir.join("modules").join(name), repo.root.join(path));
    let empty = match folder.read_dir() {
        Ok(mut all) => all.next().is_none(),
        Err(e) => e.kind() == std::io::ErrorKind::NotFound,
    };
    Ok((empty && store.symlink_metadata().is_err()).then_some(store))
}

/// Clears away what a stopped download left. Elsewhere git does so itself, but on Windows it can't be asked to stop,
/// and the next try would go on with the half of it that is there.
fn sweep(store: &Path, folder: &Path) {
    for left in [store, folder] {
        // the programs that were stopped may hold on to their files for a moment
        for _ in 0..20 {
            match std::fs::remove_dir_all(left) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => std::thread::sleep(std::time::Duration::from_millis(50)),
                _ => break,
            }
        }
    }
    let _ = std::fs::create_dir_all(folder);
}

/// The name git knows the submodule at a path by, which needn't be the path.
fn name_of(repo: &Repo, path: &str) -> Outcome<Option<String>> {
    let ran = cli::run(look(&repo.root).args(["config", "-z", "--file", ".gitmodules", "--get-regexp", r"^submodule\..*\.path$"]), None)?;
    let found = cli::fields(&ran.out).find_map(|e| {
        let text = e.to_str_lossy().into_owned();
        let (key, value) = text.split_once('\n')?;
        (value == path).then(|| key.strip_prefix("submodule.")?.strip_suffix(".path").map(String::from))?
    });
    Ok(found)
}

/// Puts another repository inside this one. That still has to be committed.
pub fn add(repo: &Repo, url: &str, path: &str, stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<Undo> {
    repo.nothing_under_way()?;
    let (url, path) = (url.trim(), path.trim().trim_end_matches(['/', '\\']));
    if url.is_empty() || path.is_empty() {
        return Err(Fault::other("It needs an address and a folder."));
    }
    if Path::new(path).components().any(|c| !matches!(c, std::path::Component::Normal(_))) {
        return Err(Fault::other("The folder has to be inside this repository."));
    }
    if repo.root.join(path).symlink_metadata().is_ok() {
        return Err(Fault::other(format!("There is something at {path} already.")));
    }
    // one that was removed leaves its commits there, and git would take those for the new one
    let stores = repo.common_dir.join("modules");
    let mut name = path.to_string();
    for n in 2.. {
        if stores.join(&name).symlink_metadata().is_err() {
            break;
        }
        name = format!("{path}-{n}");
    }
    let args = ["submodule", "add", "--progress", "--name", &name, "--", url, path];
    if let Err(fault) = keys::talk(&repo.root, &args, stop, |s| step(ops::progress(s).unwrap_or(0.0))) {
        // what came so far is of no use to anyone
        if name_of(repo, path)?.is_none() {
            for left in [stores.join(&name), repo.root.join(path)] {
                let _ = std::fs::remove_dir_all(left);
            }
        }
        let fault = if fault.detail.contains("You appear to have cloned an empty repository") || fault.detail.contains("does not have a commit checked out") {
            Fault { kind: FaultKind::Other, message: "That repository has no commits yet, so there is nothing to put here.".into(), ..fault }
        } else if fault.detail.contains("ignored by one of your .gitignore files") {
            Fault { message: format!("Git ignores {path} here, because of a rule in .gitignore."), ..fault }
        } else {
            excuse(fault, path)
        };
        return Err(fault);
    }
    // it brings submodules of its own, but it is there without them, too
    let inner = ["submodule", "update", "--init", "--recursive", "--progress", "--", path];
    keys::talk(&repo.root, &inner, stop, |s| step(ops::progress(s).unwrap_or(0.0))).ok();
    Ok(Undo::Unpart(path.into()))
}

/// A submodule that was removed, and how things were before.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Gone {
    path: String,
    name: String,
    wanted: ObjectId,
    at: Option<ObjectId>,
    branch: Option<String>,
    /// `.gitmodules` before and after, as it was on disk.
    before: Vec<u8>,
    after: Option<Vec<u8>>,
    staged: Option<lines::Staged>,
}

/// Takes a submodule out of this repository. Its commits stay in git's own folder, so that it can come back.
pub fn remove(repo: &Repo, path: &str) -> Outcome<Undo> {
    repo.nothing_under_way()?;
    let missing = || Fault::new(FaultKind::Stale, format!("There is no submodule at {path} any more."));
    let part = list(repo)?.into_iter().find(|p| p.path == path).ok_or_else(missing)?;
    let (name, wanted) = (name_of(repo, path)?.ok_or_else(missing)?, part.wanted.ok_or_else(missing)?);
    if part.changed {
        return Err(Fault::other(format!("Files in {path} were changed. Open it, and commit or throw that away first.")));
    }
    let list = repo.root.join(".gitmodules");
    let (before, staged) = (std::fs::read(&list)?, lines::staged(repo, ".gitmodules")?);
    // the second letter tells what isn't staged
    if cli::done(look(&repo.root).args(["status", "--porcelain", "--untracked-files=all", "--", ".gitmodules"]), None)?.out.get(1).is_some_and(|c| *c != b' ') {
        return Err(Fault::new(FaultKind::LocalChanges, "Your changes to .gitmodules are in the way. Commit or stash them first."));
    }
    if part.at.is_some() {
        // older ones keep their commits in their own folder, which goes away now
        cli::done(git(&repo.root).args(["submodule", "--quiet", "absorbgitdirs", "--", path]), None)?;
    }
    cli::done(git(&repo.root).args(["rm", "--quiet", "--force", "--", path]), None)?;
    // git leaves the folders around it, even when nothing else is in them
    for up in Path::new(path).ancestors().skip(1).filter(|p| !p.as_os_str().is_empty()) {
        if std::fs::remove_dir(repo.root.join(up)).is_err() {
            break;
        }
    }
    let _ = cli::run(git(&repo.root).args(["config", "--remove-section", &format!("submodule.{name}")]), None)?;
    let mut after = std::fs::read(&list).ok();
    if after.as_ref().is_some_and(|t| t.trim_ascii().is_empty()) {
        // without any submodules, the file says nothing
        cli::done(git(&repo.root).args(["rm", "--quiet", "--force", "--", ".gitmodules"]), None)?;
        after = None;
    }
    Ok(Undo::Part(Box::new(Gone { path: path.into(), name, wanted, at: part.at, branch: part.branch, before, after, staged })))
}

/// Undoes that.
pub(super) fn put_back(repo: &Repo, gone: &Gone, stop: &Stop) -> Outcome<()> {
    let (list, path) = (repo.root.join(".gitmodules"), &gone.path);
    if std::fs::read(&list).ok() != gone.after || repo.root.join(path).read_dir().is_ok_and(|mut d| d.next().is_some()) {
        return Err(Fault::new(FaultKind::Stale, "The submodules have changed since, so this can't be undone here any more."));
    }
    std::fs::write(&list, &gone.before)?;
    let mut entries = format!("160000 {}\t{path}\0", gone.wanted);
    if let Some((mode, id)) = &gone.staged {
        entries += &format!("{mode} {id}\t.gitmodules\0");
    }
    cli::done(git(&repo.root).args(["update-index", "-z", "--index-info"]), Some(entries.as_bytes()))?;
    // one that wasn't downloaded is an empty folder
    std::fs::create_dir_all(repo.root.join(path))?;
    let Some(at) = gone.at else { return Ok(()) };
    keys::talk(&repo.root, &["submodule", "update", "--init", "--", path], stop, |_| {}).map_err(|f| excuse(f, path))?;
    let there = inside(&repo.root, path).ok_or_else(|| Fault::other(format!("{path} couldn't be put back.")))?;
    let mut c = git(&there.root);
    match &gone.branch {
        Some(branch) => c.args(["switch", "--quiet", branch]),
        None => c.args(["switch", "--quiet", "--detach", &at.to_string()]),
    };
    cli::done(&mut c, None).map(drop)
}

/// Takes back that a submodule was added, and what was downloaded for it, unless you made commits in it.
pub(super) fn forget(repo: &Repo, path: &str) -> Outcome<()> {
    let yours = match inside(&repo.root, path) {
        Some(there) => count(&there, &["--all", "--not", "--remotes"])? > 0,
        None => false,
    };
    let Undo::Part(gone) = remove(repo, path)? else { return Ok(()) };
    if !yours {
        let _ = std::fs::remove_dir_all(repo.common_dir.join("modules").join(&gone.name));
    }
    Ok(())
}

fn excuse(fault: Fault, path: &str) -> Fault {
    if fault.kind == FaultKind::LocalChanges {
        Fault { kind: FaultKind::Other, message: format!("Changed files in {path} are in the way. Open it and commit or stash them first."), ..fault }
    } else if fault.detail.contains("not our ref") || fault.detail.contains("did not contain") {
        Fault { message: format!("The server of {path} doesn't have the commit that belongs here. Whoever made it may not have pushed it yet."), ..fault }
    } else if fault.detail.contains("transport 'file' not allowed") {
        Fault { message: format!("{path} comes from a folder on this computer, and git doesn't allow that unless you set protocol.file.allow."), ..fault }
    } else {
        ops::no_repository(fault)
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Told {
    pub id: String,
    pub title: String,
    pub author: String,
    pub time: i64,
}

/// What a submodule gained and lost when it went from one commit to another.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Move {
    pub came: Vec<Told>,
    pub left: Vec<Told>,
    /// Those that aren't listed.
    pub more: u32,
}

/// Nothing, when the submodule isn't here or doesn't know these commits.
pub fn between(root: &Path, path: &str, from: Option<ObjectId>, to: Option<ObjectId>) -> Option<Move> {
    let (from, to) = (from?, to?);
    let there = inside(root, path)?;
    let mut out = Move::default();
    for (list, a, b) in [(&mut out.came, from, to), (&mut out.left, to, from)] {
        let range = format!("{a}..{b}");
        let ran = cli::done(look(&there.root).args(["log", "-z", "--format=%H%x1f%s%x1f%an%x1f%ct", &format!("--max-count={MOST}"), &range, "--"]), None).ok()?;
        for line in cli::fields(&ran.out) {
            let text = line.to_str_lossy();
            let mut f = text.split('\x1f').map(String::from);
            list.push(Told { id: f.next()?, title: f.next()?, author: f.next()?, time: f.next()?.parse().ok()? });
        }
        if list.len() == MOST {
            out.more += count(&there, &[&range]).ok()?.saturating_sub(MOST as u32);
        }
    }
    Some(out)
}

/// The commit that is checked out in a submodule.
pub fn at(repo: &Repo, path: &str) -> Option<ObjectId> {
    let there = inside(&repo.root, path)?;
    there.head(&there.gix().ok()?).ok()?.id
}

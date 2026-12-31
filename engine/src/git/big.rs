//! Big files that git keeps outside of its commits, with Git LFS. A commit only has a short text that points to each one.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::process::Command;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look, Stop};
use super::diff::{self, Versions, HUGE};
use super::fault::unreadable;
use super::repo::Repo;
use super::{keys, ops, remotes, Fault, FaultKind, Outcome};

/// What a commit has in place of a big file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Pointer {
    pub oid: String,
    pub size: u64,
}

/// A pointer is never longer than this.
const SHORT: usize = 1024;

pub fn pointer(bytes: &[u8]) -> Option<Pointer> {
    if bytes.len() > SHORT || !bytes.starts_with(b"version https://git-lfs.github.com/spec/") {
        return None;
    }
    let text = bytes.to_str().ok()?;
    let field = |name: &str| text.lines().find_map(|l| l.strip_prefix(name));
    let oid = field("oid sha256:").filter(|o| o.len() == 64 && o.bytes().all(|b| b.is_ascii_hexdigit()))?;
    Some(Pointer { oid: oid.into(), size: field("size ")?.parse().ok()? })
}

/// Whether this repository keeps big files that way. Quick, and wrong only when that is set up in an unusual place.
pub fn any(repo: &Repo) -> bool {
    repo.common_dir.join("lfs").is_dir() || std::fs::read_to_string(repo.root.join(".gitattributes")).is_ok_and(|t| t.contains("filter=lfs"))
}

/// Whether a file belongs to those, going by its name.
pub fn kept(repo: &Repo, path: &str) -> bool {
    any(repo) && cli::run(look(&repo.root).args(["check-attr", "-z", "filter", "--", path]), None).is_ok_and(|r| r.out.split(|b| *b == 0).nth(2) == Some(b"lfs"))
}

/// Those of these files that belong to them.
pub fn kept_of(repo: &Repo, paths: &[&str]) -> HashSet<String> {
    if paths.is_empty() || !any(repo) {
        return HashSet::new();
    }
    let ran = cli::run(look(&repo.root).args(["check-attr", "-z", "--stdin", "filter"]), Some(paths.join("\0").as_bytes()));
    let out = ran.map(|r| r.out).unwrap_or_default();
    let fields: Vec<_> = out.split(|b| *b == 0).collect();
    fields.chunks_exact(3).filter(|f| f[2] == b"lfs").map(|f| f[0].to_str_lossy().into_owned()).collect()
}

/// Where the big files are on this computer.
fn store(lib: &gix::Repository) -> PathBuf {
    let set = lib.config_snapshot().string("lfs.storage").map(|s| s.to_str_lossy().into_owned());
    lib.common_dir().join(set.unwrap_or_else(|| "lfs".into())).join("objects")
}

fn place(store: &Path, p: &Pointer) -> PathBuf {
    store.join(&p.oid[..2]).join(&p.oid[2..4]).join(&p.oid)
}

/// One side of a change: how big the file is, and what is in it, when it is here and can be shown.
struct Version {
    size: u64,
    here: bool,
    bytes: Option<Vec<u8>>,
}

fn side(store: &Path, bytes: Vec<u8>) -> Version {
    let Some(p) = pointer(&bytes) else { return Version { size: bytes.len() as u64, here: true, bytes: Some(bytes) } };
    let file = place(store, &p);
    let here = file.metadata().is_ok_and(|m| m.len() == p.size);
    Version { size: p.size, here, bytes: (here && p.size <= HUGE as u64).then(|| std::fs::read(file).ok()).flatten() }
}

/// What to show for a big file in place of its lines: a sentence, and a number when there are pictures to see. Nothing,
/// when neither version is one.
pub fn told(lib: &gix::Repository, old: Option<&[u8]>, new: Option<&[u8]>) -> Option<(String, Option<u64>)> {
    if ![old, new].into_iter().flatten().any(|b| pointer(b).is_some()) {
        return None;
    }
    let store = store(lib);
    let [old, new] = [old, new].map(|b| b.map(|b| side(&store, b.to_vec())));
    Some(tell(old, new))
}

fn tell(old: Option<Version>, new: Option<Version>) -> (String, Option<u64>) {
    let away = [&old, &new].into_iter().flatten().any(|s| !s.here);
    let text = match (&old, &new) {
        (Some(o), Some(n)) if o.size != n.size => format!("It went from {} to {}.", diff::size(o.size as usize), diff::size(n.size as usize)),
        (_, Some(n)) => format!("It is {}.", diff::size(n.size as usize)),
        (Some(o), None) => format!("It was {}.", diff::size(o.size as usize)),
        (None, None) => String::new(),
    };
    let shown = |s: &Option<Version>| s.is_some() && s.as_ref().is_some_and(|s| s.bytes.is_none());
    let picture = if shown(&old) || shown(&new) { None } else { diff::pictures(old.and_then(|s| s.bytes).as_deref(), new.and_then(|s| s.bytes).as_deref()) };
    (format!("A big file, kept in LFS. {text}{}", if away { " Not everything of it was downloaded." } else { "" }), picture)
}

/// The same for a file as it is on disk now.
pub fn told_now(repo: &Repo, old: Option<&[u8]>, path: Option<&Path>) -> Outcome<(String, Option<u64>)> {
    let store = store(&repo.gix()?);
    let new = match path {
        Some(file) if file.metadata()?.len() > HUGE as u64 => Some(Version { size: file.metadata()?.len(), here: true, bytes: None }),
        Some(file) => Some(side(&store, std::fs::read(file)?)),
        None => None,
    };
    Ok(tell(old.map(|b| side(&store, b.to_vec())), new))
}

/// Puts the files themselves in place of what points to them, where they are here.
pub fn full(lib: &gix::Repository, (old, new): Versions) -> Versions {
    let store = store(lib);
    let one = |b: Option<Vec<u8>>| b.and_then(|b| if pointer(&b).is_some() { side(&store, b).bytes } else { Some(b) });
    (one(old), one(new))
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Big {
    pub path: String,
    pub size: u64,
    /// The file is in its folder, and not only what points to it.
    pub here: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Kind {
    pub pattern: String,
    /// Whoever wants to change such a file should lock it first.
    pub lockable: bool,
}

#[derive(Clone, Debug, Default)]
pub struct All {
    pub installed: bool,
    pub files: Vec<Big>,
    pub kinds: Vec<Kind>,
}

/// Git LFS finds its files with a pattern, so it would find none if git took paths literally.
fn lfs(dir: &Path) -> Command {
    let mut c = git(dir);
    c.env("GIT_LITERAL_PATHSPECS", "0").arg("lfs");
    c
}

pub fn installed() -> bool {
    cli::run(lfs(&std::env::temp_dir()).arg("version"), None).is_ok_and(|r| r.ok())
}

fn needed() -> Outcome<()> {
    if installed() { Ok(()) } else { Err(missing()) }
}

pub fn missing() -> Fault {
    Fault::other("Git LFS isn't installed where git runs. Install the package git-lfs there first.")
}

/// The big files of the checked out commit.
pub fn files(repo: &Repo) -> Outcome<Vec<Big>> {
    if !any(repo) {
        return Ok(Vec::new());
    }
    let staged = cli::done(look(&repo.root).args(["ls-files", "--stage", "-z"]), None)?.out;
    let entries: Vec<(ObjectId, &[u8])> = cli::fields(&staged)
        .filter_map(|e| {
            let (about, path) = e.split_once_str("\t")?;
            let mut words = about.split_str(" ");
            words.next().filter(|m| m.starts_with(b"100"))?;
            Some((ObjectId::from_hex(words.next()?).ok()?, path))
        })
        .collect();
    let names = entries.iter().fold(Vec::new(), |mut all, (_, p)| {
        all.extend_from_slice(p);
        all.push(0);
        all
    });
    let out = cli::done(look(&repo.root).args(["check-attr", "-z", "--stdin", "filter"]), Some(&names))?.out;
    let mut fields = out.split(|b| *b == 0);
    let mut ours = HashSet::new();
    while let (Some(path), Some(_), Some(value)) = (fields.next(), fields.next(), fields.next()) {
        if value == b"lfs" {
            ours.insert(path);
        }
    }
    let lib = repo.gix()?;
    let mut all = Vec::new();
    for (id, path) in entries.into_iter().filter(|(_, p)| ours.contains(p)) {
        if lib.find_header(id).map_err(unreadable)?.size() > SHORT as u64 {
            continue;
        }
        let Some(p) = pointer(&lib.find_blob(id).map_err(unreadable)?.data) else { continue };
        let path = path.to_str_lossy().into_owned();
        let file = repo.root.join(&path);
        // a file that is gone or changed isn't one to download
        let here = match file.metadata() {
            Ok(m) if m.len() <= SHORT as u64 => std::fs::read(&file).map_or(true, |b| pointer(&b).is_none()),
            _ => true,
        };
        all.push(Big { path, size: p.size, here });
    }
    Ok(all)
}

pub fn read(repo: &Repo) -> Outcome<All> {
    let text = std::fs::read_to_string(repo.root.join(".gitattributes")).unwrap_or_default();
    let kinds = text.lines().filter_map(|l| {
        let l = l.trim();
        let mut words = l.split_whitespace();
        let pattern = words.next().filter(|p| !p.starts_with('#'))?.replace("[[:space:]]", " ");
        let rest: Vec<&str> = words.collect();
        rest.contains(&"filter=lfs").then(|| Kind { pattern: pattern.trim_matches('"').into(), lockable: rest.contains(&"lockable") })
    });
    Ok(All { installed: installed(), files: files(repo)?, kinds: kinds.collect() })
}

/// Sets this repository up, unless that was done for all of them.
fn prepare(repo: &Repo) -> Outcome<()> {
    needed()?;
    if repo.gix()?.config_snapshot().string("filter.lfs.clean").is_none() {
        cli::done(lfs(&repo.root).args(["install", "--local"]), None)?;
    }
    Ok(())
}

/// Keeps files of a kind in LFS from now on, such as `*.psd`.
pub fn track(repo: &Repo, pattern: &str) -> Outcome<()> {
    let pattern = pattern.trim();
    if pattern.is_empty() || pattern.starts_with(['-', '!', '#']) || pattern.contains(['\n', '"']) {
        return Err(Fault::other("Write which files, such as *.psd."));
    }
    prepare(repo)?;
    cli::done(lfs(&repo.root).args(["track", "--", pattern]), None)?;
    Ok(())
}

pub fn untrack(repo: &Repo, pattern: &str) -> Outcome<()> {
    needed()?;
    cli::done(lfs(&repo.root).args(["untrack", "--", pattern]), None)?;
    Ok(())
}

fn talk(repo: &Repo, args: &[&str], stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<cli::Ran> {
    let args: Vec<&str> = ["lfs"].iter().chain(args).copied().collect();
    keys::talk(&repo.root, &args, stop, |s| step(ops::progress(s).unwrap_or(0.0)))
}

/// Downloads the big files that are missing from their folders, or only these.
pub fn download(repo: &Repo, paths: &[String], stop: &Stop, step: impl FnMut(f64)) -> Outcome<()> {
    prepare(repo)?;
    let list = paths.iter().map(|p| escape(p)).collect::<Vec<_>>().join(",");
    let mut args = vec!["pull"];
    if !paths.is_empty() {
        args.extend(["--include", list.as_str(), "--exclude", ""]);
    }
    talk(repo, &args, stop, step)?;
    Ok(())
}

/// A path the way git-lfs wants patterns.
fn escape(path: &str) -> String {
    let mut out = String::from("/");
    for c in path.chars() {
        // it has no way to write a comma
        if "*?[]\\".contains(c) {
            out.push('\\');
        }
        out.push(if c == ',' { '?' } else { c });
    }
    out
}

/// Downloads the big files a commit needs, before git puts them in their folders. That way it can be stopped, and git
/// doesn't end up halfway. A server that can't be reached doesn't matter: git then leaves what points to them.
pub fn bring(repo: &Repo, rev: &str, stop: &Stop, step: impl FnMut(f64)) -> Outcome<()> {
    let lib = repo.gix()?;
    let skips = lib.config_snapshot().string("filter.lfs.process").is_none_or(|p| p.contains_str("--skip"));
    if !any(repo) || skips {
        return Ok(());
    }
    let names = remotes::names(&lib);
    let Some(remote) = names.iter().find(|r| rev.starts_with(&format!("{r}/"))).or_else(|| names.iter().find(|r| *r == "origin")).or(names.first()) else { return Ok(()) };
    match talk(repo, &["fetch", remote, rev], stop, step) {
        Err(f) if matches!(f.kind, FaultKind::SignIn | FaultKind::Stopped) => Err(f),
        _ => Ok(()),
    }
}

/// Old versions that a server has, too, and how many there are.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Old {
    pub count: u32,
    pub size: String,
}

/// Finds out what [`clear`] would delete.
pub fn old(repo: &Repo) -> Outcome<Old> {
    needed()?;
    let ran = cli::done(lfs(&repo.root).args(["prune", "--dry-run"]), None)?;
    Ok(ran.printed().split(['\r', '\n']).find_map(read_old).unwrap_or_default())
}

/// `3 files would be pruned (700 KB), done.`
fn read_old(line: &str) -> Option<Old> {
    let (count, rest) = line.trim().split_once(" files would be pruned (").or_else(|| line.trim().split_once(" file would be pruned ("))?;
    Some(Old { count: count.rsplit(' ').next()?.parse().ok()?, size: rest.split(')').next()?.into() })
}

/// Deletes old versions, after asking the server whether it has each of them.
pub fn clear(repo: &Repo, stop: &Stop, step: impl FnMut(f64)) -> Outcome<()> {
    needed()?;
    talk(repo, &["prune", "--verify-remote"], stop, step)?;
    Ok(())
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Lock {
    pub path: String,
    pub owner: String,
    pub id: String,
    pub yours: bool,
}

/// Which files are locked on the server, and by whom.
pub fn locks(repo: &Repo, stop: &Stop) -> Outcome<Vec<Lock>> {
    needed()?;
    let ran = talk(repo, &["locks", "--verify"], stop, |_| {}).map_err(no_locks)?;
    Ok(ran.text().lines().filter_map(read_lock).collect())
}

/// `O art/logo.psd<tab>ann<tab>ID:12`, where the O is there for your own.
fn read_lock(line: &str) -> Option<Lock> {
    let (rest, id) = line.rsplit_once("\tID:")?;
    let (path, owner) = rest.rsplit_once('\t')?;
    let (yours, path) = path.strip_prefix("O ").map_or((false, path.strip_prefix("  ").unwrap_or(path)), |p| (true, p));
    Some(Lock { path: path.trim_end().into(), owner: owner.trim().into(), id: id.trim().into(), yours })
}

pub fn lock(repo: &Repo, path: &str, stop: &Stop) -> Outcome<()> {
    needed()?;
    talk(repo, &["lock", "--", path], stop, |_| {}).map_err(no_locks)?;
    Ok(())
}

pub fn unlock(repo: &Repo, id: &str, force: bool, stop: &Stop) -> Outcome<()> {
    needed()?;
    let id = format!("--id={id}");
    let args: Vec<&str> = ["unlock"].into_iter().chain(force.then_some("--force")).chain([id.as_str()]).collect();
    talk(repo, &args, stop, |_| {}).map_err(no_locks)?;
    Ok(())
}

fn no_locks(fault: Fault) -> Fault {
    let has = |s: &str| fault.detail.contains(s);
    if has("missing protocol") {
        Fault { message: "Locks are on a server, and this repository has none.".into(), ..fault }
    } else if fault.kind == FaultKind::Other && (has("404") || has("501") || has("not support") || has("not implemented") || has("Not found") || has("Not Found")) {
        Fault { message: "This server doesn't know about locks.".into(), ..fault }
    } else {
        fault
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_what_points_to_a_file() {
        let oid = "f8c4ad287ffbcb58278a3addcfac07b64adbf8eb896c0afd50a412e996e1e2d9";
        let text = format!("version https://git-lfs.github.com/spec/v1\noid sha256:{oid}\nsize 300000\n");
        assert_eq!(pointer(text.as_bytes()), Some(Pointer { oid: oid.into(), size: 300_000 }));
        for bad in [text.replace("sha256:f8", "sha256:/."), text.replace("size", "sighs"), text.replace("version", "Version"), format!("{text}{}", "x".repeat(2000))] {
            assert_eq!(pointer(bad.as_bytes()), None);
        }
    }

    #[test]
    fn reads_what_git_lfs_prints() {
        assert_eq!(read_old("3 files would be pruned (700 KB), done."), Some(Old { count: 3, size: "700 KB".into() }));
        assert_eq!(read_old("prune: 1 file would be pruned (1.2 MB)"), Some(Old { count: 1, size: "1.2 MB".into() }));
        assert_eq!(read_old("4 local objects, 1 retained, done."), None);
        let lock = |p: &str, o: &str, id: &str, yours| Some(Lock { path: p.into(), owner: o.into(), id: id.into(), yours });
        assert_eq!(read_lock("O art/a b.psd  \tann\tID:12"), lock("art/a b.psd", "ann", "12", true));
        assert_eq!(read_lock("  c.psd\tBob B\tID:x-1"), lock("c.psd", "Bob B", "x-1", false));
        assert_eq!(escape("a [1],b*.psd"), "/a \\[1\\]?b\\*.psd");
    }
}

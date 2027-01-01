//! Branches, tags and the other names for commits, and git's log of where each of them was.
//!
//! Git keeps them in one of two ways. In files of their own, which are read here, or all together in tables (reftable),
//! the way of new repositories from git 3.0 on. Only git itself reads the tables, and what it says is remembered until
//! they change.

use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use gix::bstr::ByteSlice;
use gix::objs::Kind;
use gix::ObjectId;

use super::cli::{self, look};
use super::fault::unreadable;
use super::Outcome;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Ref {
    /// The full one, such as `refs/heads/fix`.
    pub name: String,
    /// What it points to: a commit, or a note about one.
    pub own: ObjectId,
    /// What that comes down to in the end.
    pub id: ObjectId,
    /// It only stands for another name.
    pub to: Option<String>,
}

/// One line of a log.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Entry {
    /// Nothing when this was the beginning, or nobody knows any more.
    pub old: Option<ObjectId>,
    pub new: ObjectId,
    pub time: i64,
    pub what: String,
}

/// What git said about the tables of one folder.
struct Tables {
    /// The names of the tables. Git never changes one, it makes others.
    stamp: Vec<u8>,
    /// The branch you are on, by its full name, also before its first commit.
    here: Option<String>,
    all: BTreeMap<String, Ref>,
}

static KNOWN: Mutex<Option<HashMap<PathBuf, Arc<Tables>>>> = Mutex::new(None);

/// More folders than this aren't remembered.
const MOST_KNOWN: usize = 32;

/// Whether the names are in tables. That can change while a repository is open, with `git refs migrate`.
fn in_tables(common_dir: &Path) -> bool {
    common_dir.join("reftable").is_dir()
}

/// Changes whenever one of the names in the tables does. Empty without tables.
pub fn stamp(git_dir: &Path, common_dir: &Path) -> Vec<u8> {
    let read = |dir: &Path| std::fs::read(dir.join("reftable/tables.list")).unwrap_or_default();
    let mut all = read(common_dir);
    if git_dir != common_dir {
        // what every folder has for itself, such as HEAD
        all.push(0);
        all.extend(read(git_dir));
    }
    all
}

fn place(lib: &gix::Repository) -> &Path {
    lib.workdir().unwrap_or(lib.git_dir())
}

fn tables(lib: &gix::Repository) -> Outcome<Arc<Tables>> {
    // first this, so that a change in the meantime is noticed the next time
    let stamp = stamp(lib.git_dir(), lib.common_dir());
    let known = |f: &mut dyn FnMut(&mut HashMap<PathBuf, Arc<Tables>>)| f(KNOWN.lock().unwrap_or_else(|e| e.into_inner()).get_or_insert_default());
    let mut found = None;
    known(&mut |all| found = all.get(lib.git_dir()).filter(|t| t.stamp == stamp && !stamp.is_empty()).cloned());
    if let Some(found) = found {
        return Ok(found);
    }
    let out = cli::done(look(place(lib)).args(["for-each-ref", "--include-root-refs", "--format=%(refname)%00%(objectname)%00%(symref)"]), None)?.out;
    let mut all = BTreeMap::new();
    for line in out.lines() {
        let mut parts = line.split(|b| *b == 0).map(|p| p.to_str_lossy().into_owned());
        let (Some(name), Some(id), Some(to)) = (parts.next(), parts.next(), parts.next()) else { continue };
        let own = ObjectId::from_hex(id.as_bytes()).map_err(unreadable)?;
        let Some(id) = peeled(lib, own) else { continue };
        all.insert(name.clone(), Ref { name, own, id, to: Some(to).filter(|t| !t.is_empty()) });
    }
    let here = match all.get("HEAD") {
        Some(head) => head.to.clone(),
        // git leaves it out before the first commit
        None => Some(cli::run(look(place(lib)).args(["symbolic-ref", "--quiet", "HEAD"]), None)?.text().trim().to_string()).filter(|t| !t.is_empty()),
    };
    let fresh = Arc::new(Tables { stamp, here, all });
    known(&mut |all| {
        if all.len() >= MOST_KNOWN {
            all.clear();
        }
        all.insert(lib.git_dir().into(), fresh.clone());
    });
    Ok(fresh)
}

/// What a note about a commit is about, or the thing itself. Nothing when it isn't there.
fn peeled(lib: &gix::Repository, id: ObjectId) -> Option<ObjectId> {
    if lib.find_header(id).ok()?.kind() != Kind::Tag {
        return Some(id);
    }
    Some(lib.find_object(id).ok()?.peel_tags_to_end().ok()?.id)
}

/// The branch you are on, by its full name, and the commit. Before the first commit, there is none.
pub fn head(lib: &gix::Repository) -> Outcome<(Option<String>, Option<ObjectId>)> {
    if in_tables(lib.common_dir()) {
        let t = tables(lib)?;
        return Ok((t.here.clone(), t.all.get("HEAD").map(|r| r.id)));
    }
    let head = lib.head().map_err(unreadable)?;
    let branch = head.referent_name().map(|n| n.as_bstr().to_str_lossy().into_owned());
    Ok((branch, head.try_into_peeled_id().map_err(unreadable)?.map(|id| id.detach())))
}

/// What a full name, or one such as `HEAD`, comes down to.
pub fn find(lib: &gix::Repository, name: &str) -> Outcome<Option<ObjectId>> {
    if in_tables(lib.common_dir()) {
        return Ok(tables(lib)?.all.get(name).map(|r| r.id).or_else(|| in_file(lib, name)));
    }
    let Some(found) = lib.try_find_reference(name).map_err(unreadable)? else { return Ok(None) };
    Ok(Some(found.into_fully_peeled_id().map_err(unreadable)?.detach()))
}

/// Whether there is something of this full name, even if it can't be read.
pub fn exists(lib: &gix::Repository, name: &str) -> Outcome<bool> {
    if in_tables(lib.common_dir()) {
        return Ok(tables(lib)?.all.contains_key(name));
    }
    Ok(lib.try_find_reference(name).map_err(unreadable)?.is_some())
}

/// All names that begin with this, such as `refs/tags/`, in order. Those that lead nowhere are left out.
pub fn below(lib: &gix::Repository, prefix: &str) -> Outcome<Vec<Ref>> {
    if in_tables(lib.common_dir()) {
        let t = tables(lib)?;
        return Ok(t.all.range(prefix.to_string()..).take_while(|(n, _)| n.starts_with(prefix)).map(|(_, r)| r.clone()).collect());
    }
    let refs = lib.references().map_err(unreadable)?;
    let mut all = Vec::new();
    for mut r in refs.prefixed(prefix).map_err(unreadable)?.flatten() {
        let name = r.name().as_bstr().to_str_lossy().into_owned();
        let (own, to) = match r.target() {
            gix::refs::TargetRef::Object(id) => (Some(id.to_owned()), None),
            gix::refs::TargetRef::Symbolic(to) => (None, Some(to.as_bstr().to_str_lossy().into_owned())),
        };
        match r.peel_to_id().map(|id| id.detach()) {
            Ok(id) => all.push(Ref { name, own: own.unwrap_or(id), id, to }),
            // the main branch of a server is worth knowing by name alone
            Err(_) if to.is_some() => all.push(Ref { name, own: ObjectId::null(lib.object_hash()), id: ObjectId::null(lib.object_hash()), to }),
            Err(_) => {}
        }
    }
    Ok(all)
}

/// The commit that is being copied (`CHERRY_PICK_HEAD`) or undone (`REVERT_HEAD`) right now.
pub fn under_way(lib: &gix::Repository, name: &str) -> Option<ObjectId> {
    if in_tables(lib.common_dir()) {
        return tables(lib).ok()?.all.get(name).map(|r| r.id);
    }
    in_file(lib, name)
}

/// The first commit in a file of this name. Git keeps `MERGE_HEAD` in one even when all others are in tables.
fn in_file(lib: &gix::Repository, name: &str) -> Option<ObjectId> {
    ObjectId::from_hex(std::fs::read(lib.git_dir().join(name)).ok()?.lines().next()?.trim_ascii()).ok()
}

/// The log of one name, oldest first. Nothing when there is none.
pub fn log(lib: &gix::Repository, name: &str) -> Vec<Entry> {
    if in_tables(lib.common_dir()) {
        // git complains about a name that it doesn't know
        if !tables(lib).is_ok_and(|t| t.all.contains_key(name)) {
            return Vec::new();
        }
        return told(lib, &[name, "--"]).remove(name).unwrap_or_default();
    }
    let dir = if name == "HEAD" { lib.git_dir() } else { lib.common_dir() };
    written(&dir.join("logs").join(name))
}

/// The logs of all branches here and on servers by their full names, and where you have been, in every folder of the
/// repository: `HEAD` is this one's, and the others end with `/HEAD` and don't begin with `refs/`.
pub fn logs(lib: &gix::Repository) -> Vec<(String, Vec<Entry>)> {
    if in_tables(lib.common_dir()) {
        return told(lib, &["--all"]).into_iter().filter(|(n, _)| n.starts_with("refs/heads/") || n.starts_with("refs/remotes/") || n.ends_with("HEAD")).collect();
    }
    let (here, common) = (lib.git_dir(), lib.common_dir());
    let mut all = vec![("HEAD".to_string(), written(&here.join("logs/HEAD")))];
    for other in std::fs::read_dir(common.join("worktrees")).into_iter().flatten().flatten().filter(|o| o.path() != here) {
        all.push((format!("worktrees/{}/HEAD", other.file_name().to_string_lossy()), written(&other.path().join("logs/HEAD"))));
    }
    if here != common {
        all.push(("main-worktree/HEAD".into(), written(&common.join("logs/HEAD"))));
    }
    for kind in ["refs/heads", "refs/remotes"] {
        files(&common.join("logs").join(kind), kind, &mut |path, name| all.push((name.to_string(), written(path))));
    }
    all
}

/// The logs that git finds for this, each of them oldest first.
fn told(lib: &gix::Repository, which: &[&str]) -> BTreeMap<String, Vec<Entry>> {
    let mut c = look(place(lib));
    c.args(["log", "-g", "-z", "--date=raw", "--no-show-signature", "--no-color", "--format=%gD%x00%H%x00%gs"]).args(which);
    let out = cli::run(&mut c, None).map(|r| r.out).unwrap_or_default();
    let fields: Vec<_> = out.split(|b| *b == 0).collect();
    let mut all: BTreeMap<String, Vec<Entry>> = BTreeMap::new();
    for [place, id, what] in fields.as_chunks::<3>().0 {
        // refs/heads/fix@{1798801517 +0200}
        let place = place.to_str_lossy();
        let Some((name, time)) = place.rsplit_once("@{") else { continue };
        let (Some(time), Ok(new)) = (time.split(' ').next().and_then(|t| t.parse().ok()), ObjectId::from_hex(id)) else { continue };
        all.entry(name.into()).or_default().push(Entry { old: None, new, time, what: what.to_str_lossy().into_owned() });
    }
    for log in all.values_mut() {
        log.reverse();
        // it only says where each line went, which is where the next one came from
        for i in 1..log.len() {
            log[i].old = Some(log[i - 1].new);
        }
    }
    all
}

/// A log in a file of its own.
fn written(path: &Path) -> Vec<Entry> {
    let read = |line: &[u8]| {
        // each line: the one before, this one, who and when, a tab, and why
        let (who, what) = line.split_once_str("\t").unwrap_or((line, b""));
        let mut ids = who.split_str(" ").map(|id| ObjectId::from_hex(id).ok());
        let (old, new) = (ids.next()??, ids.next()??);
        let time = who.rsplit_str(" ").nth(1)?.to_str().ok()?.parse().ok()?;
        Some(Entry { old: Some(old).filter(|o| !o.is_null()), new, time, what: what.to_str_lossy().into_owned() })
    };
    std::fs::read(path).unwrap_or_default().lines().filter_map(read).collect()
}

/// All files in a folder and the ones inside it, with their names from there.
fn files(dir: &Path, name: &str, each: &mut dyn FnMut(&Path, &str)) {
    for file in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let name = format!("{name}/{}", file.file_name().to_string_lossy());
        match file.file_type() {
            Ok(t) if t.is_dir() => files(&file.path(), &name, each),
            Ok(t) if t.is_file() => each(&file.path(), &name),
            _ => {}
        }
    }
}

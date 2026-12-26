//! Names for commits that stay where they are, such as versions.

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::branches::{self, Deleted};
use super::cli::{self, git, look, Stop};
use super::fault::unreadable;
use super::ops::{self, Undo};
use super::repo::Repo;
use super::{keys, Fault, FaultKind, Outcome};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Tag {
    pub name: String,
    /// What the name points to: the commit, or a note with a message about it.
    pub id: ObjectId,
    pub commit: ObjectId,
    /// What the commit says.
    pub summary: String,
    /// What was written about the tag itself.
    pub message: Option<String>,
    pub time: i64,
}

/// All tags on commits, newest first.
pub fn list(repo: &Repo) -> Outcome<Vec<Tag>> {
    let lib = repo.gix()?;
    let refs = lib.references().map_err(unreadable)?;
    let mut all: Vec<Tag> = refs.tags().map_err(unreadable)?.flatten().filter_map(|r| read(&lib, r)).collect();
    all.sort_by(|a, b| b.time.cmp(&a.time).then_with(|| b.name.cmp(&a.name)));
    Ok(all)
}

fn read(lib: &gix::Repository, mut r: gix::Reference<'_>) -> Option<Tag> {
    let name = r.name().shorten().to_str_lossy().into_owned();
    let id = r.try_id()?.detach();
    let commit = lib.find_commit(r.peel_to_id().ok()?.detach()).ok()?;
    let mut tag = Tag { name, id, commit: commit.id, summary: commit.message().ok()?.summary().to_str_lossy().trim().into(), message: None, time: commit.time().ok()?.seconds };
    if let Ok(note) = lib.find_tag(id) {
        let note = note.decode().ok()?;
        // a signature isn't something to read
        let text = note.message.to_str_lossy();
        let text = text.split("-----BEGIN ").next().unwrap_or_default().trim();
        tag.message = Some(text.to_string()).filter(|t| !t.is_empty());
        if let Some(Ok(when)) = note.tagger().ok().flatten().map(|t| t.time()) {
            tag.time = when.seconds;
        }
    }
    Some(tag)
}

fn full(name: &str) -> String {
    format!("refs/tags/{name}")
}

/// Tags a commit. With a message, git also keeps who did it and when.
pub fn make(repo: &Repo, name: &str, commit: ObjectId, message: &str) -> Outcome<Undo> {
    let (name, message, commit) = (name.trim(), message.trim(), commit.to_string());
    // a dash in front would be an option to git
    if name.starts_with('-') || !cli::run(look(&repo.root).args(["check-ref-format", &full(name)]), None)?.ok() {
        return Err(Fault::other("Git can't use that name. Try letters, numbers, dots and dashes."));
    }
    let mut c = git(&repo.root);
    c.arg("tag");
    if message.is_empty() {
        c.args(["--no-sign", name, &commit]);
    } else {
        c.args(["-a", "--cleanup=whitespace", "-F", "-", name, &commit]);
    }
    cli::done(&mut c, Some(message.as_bytes())).map_err(|f| if f.detail.contains("already exists") { Fault::other(format!("There is already a tag called {name}.")) } else { f })?;
    let id = branches::at(repo, &full(name))?.ok_or_else(|| Fault::other("The tag is gone again."))?;
    Ok(Undo::Untag { name: name.into(), id })
}

/// Takes a tag away again, as long as it still is the same one.
pub fn untag(repo: &Repo, name: &str, id: ObjectId) -> Outcome<()> {
    cli::done(git(&repo.root).args(["update-ref", "-d", &full(name), &id.to_string()]), None)
        .map_err(|f| Fault { kind: FaultKind::Stale, message: format!("{name} was changed in the meantime, so it is still there."), ..f })?;
    Ok(())
}

/// Puts a deleted tag back.
pub fn put_back(repo: &Repo, name: &str, id: ObjectId) -> Outcome<()> {
    let nothing = ObjectId::null(id.kind()).to_string();
    cli::done(git(&repo.root).args(["update-ref", &full(name), &id.to_string(), &nothing]), None)
        .map_err(|f| Fault { kind: FaultKind::Stale, message: format!("There is another tag called {name} by now."), ..f })?;
    Ok(())
}

/// Deletes a tag, and first the one on a server if that is wanted, too.
pub fn delete(repo: &Repo, name: &str, id: ObjectId, server: Option<&str>, stop: &Stop) -> Outcome<Deleted> {
    if branches::at(repo, &full(name))? != Some(id) {
        return Err(Fault::new(FaultKind::Stale, format!("{name} was changed in the meantime, so it is still there.")));
    }
    let (mut undo, mut names) = (Vec::new(), Vec::new());
    if let Some(remote) = server {
        let gone = branches::delete_ref(repo, remote, &full(name), id, name, stop).map_err(|f| match f.kind {
            FaultKind::Stale => Fault { message: format!("{name} on {remote} isn't the same as yours, so nothing was deleted."), ..f },
            _ => f,
        })?;
        if gone {
            undo.push(Undo::There { remote: remote.into(), to: full(name), id });
            names.push(format!("{remote}/{name}"));
        }
    }
    let trouble = untag(repo, name, id).err();
    if trouble.is_none() {
        undo.push(Undo::Tag { name: name.into(), id });
        names.push(name.into());
    }
    match trouble {
        Some(fault) if names.is_empty() => Err(fault),
        trouble => Ok(Deleted { undo: Undo::All(undo), names, trouble }),
    }
}

/// The tags a server has, and what they point to.
pub fn on_server(repo: &Repo, remote: &str, stop: &Stop) -> Outcome<Vec<(String, ObjectId)>> {
    let ran = keys::talk(&repo.root, &["ls-remote", "--tags", "--refs", remote], stop, |_| {})?;
    let read = |line: &str| {
        let (id, name) = line.split_once('\t')?;
        Some((name.strip_prefix("refs/tags/")?.to_string(), ObjectId::from_hex(id.as_bytes()).ok()?))
    };
    Ok(ran.text().lines().filter_map(read).collect())
}

/// Sends tags to a server. It never replaces one that is there.
pub fn push(repo: &Repo, remote: &str, names: &[String], stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<()> {
    let what: Vec<String> = names.iter().map(|n| format!("{0}:{0}", full(n))).collect();
    let args: Vec<&str> = ["push", "--progress", remote].into_iter().chain(what.iter().map(String::as_str)).collect();
    keys::talk(&repo.root, &args, stop, |s| step(ops::progress(s).unwrap_or(0.0))).map_err(|f| match f.kind {
        FaultKind::Behind => Fault { kind: FaultKind::Other, message: format!("{remote} has another tag with that name already."), ..f },
        _ => f,
    })?;
    Ok(())
}

/// Gets the tags of a server that aren't here yet. Yours stay as they are.
pub fn fetch(repo: &Repo, remote: &str, stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<()> {
    match keys::talk(&repo.root, &["fetch", "--progress", "--tags", remote], stop, |s| step(ops::progress(s).unwrap_or(0.0))) {
        // git counts it as a failure when it leaves a different one alone
        Err(f) if f.detail.contains("would clobber existing tag") => Ok(()),
        other => other.map(|_| ()),
    }
}

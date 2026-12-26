//! What can be done to branches, also to those you're not on.

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look, Stop};
use super::ops::{self, Joined, Undo};
use super::repo::Repo;
use super::{keys, stashes, Fault, FaultKind, Outcome};

/// A branch that has to go.
#[derive(Clone, Debug)]
pub struct Doomed {
    pub name: String,
    /// Where it was when someone decided that.
    pub id: ObjectId,
    /// It exists here, and not only on the server.
    pub local: bool,
    /// The branch on the server that has to go with it, such as `origin/fix`.
    pub server: Option<String>,
}

#[derive(Debug)]
pub struct Deleted {
    pub undo: Undo,
    /// What is gone, here or on the server.
    pub names: Vec<String>,
    /// Why the rest is still there.
    pub trouble: Option<Fault>,
}

pub fn check_name(repo: &Repo, name: &str) -> Outcome<()> {
    if cli::run(look(&repo.root).args(["check-ref-format", "--branch", name]), None)?.ok() {
        Ok(())
    } else {
        Err(Fault::other("Git can't use that name. Try letters, numbers and dashes."))
    }
}

/// Gives a branch another name. The one on the server keeps its name, and the two still belong together.
pub fn rename(repo: &Repo, name: &str, to: &str) -> Outcome<Undo> {
    repo.nothing_under_way()?;
    let to = to.trim();
    check_name(repo, to)?;
    cli::done(git(&repo.root).args(["branch", "-m", "--", name, to]), None).map_err(|f| {
        if f.detail.contains("already exists") {
            Fault::other(format!("There is already a branch called {to}."))
        } else {
            f
        }
    })?;
    Ok(Undo::Rename { name: to.into(), to: name.into() })
}

pub(super) fn at(repo: &Repo, full: &str) -> Outcome<Option<ObjectId>> {
    let ran = cli::run(look(&repo.root).args(["rev-parse", "--verify", "--quiet", full]), None)?;
    Ok(ObjectId::from_hex(ran.text().as_bytes()).ok())
}

/// The server and the branch there that this one follows, in git's own words.
fn follows(repo: &Repo, name: &str) -> Outcome<Option<(String, String)>> {
    let lib = repo.gix()?;
    let config = lib.config_snapshot();
    let text = |key: &str| config.string(format!("branch.{name}.{key}").as_str()).map(|v| v.to_str_lossy().into_owned());
    Ok(text("remote").zip(text("merge")))
}

/// Deletes branches, on the server first. What was deleted before something went wrong stays deleted, and can be undone.
pub fn delete(repo: &Repo, doomed: &[Doomed], stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<Deleted> {
    repo.nothing_under_way()?;
    let (mut there, mut here, mut names, mut trouble) = (Vec::new(), Vec::new(), Vec::new(), None);
    for (i, d) in doomed.iter().enumerate() {
        step(i as f64 / doomed.len() as f64);
        let mut one = || -> Outcome<()> {
            if d.local && at(repo, &format!("refs/heads/{}", d.name))? != Some(d.id) {
                return Err(Fault::new(FaultKind::Stale, format!("{} changed in the meantime, so it is still there.", d.name)));
            }
            if let Some(server) = &d.server {
                there.extend(delete_there(repo, server, stop)?);
                names.push(server.clone());
            }
            if d.local {
                here.push(delete_here(repo, &d.name)?);
                names.push(d.name.clone());
            }
            Ok(())
        };
        if let Err(fault) = one() {
            let hopeless = matches!(fault.kind, FaultKind::Stopped | FaultKind::SignIn | FaultKind::Offline);
            trouble = trouble.or(Some(fault));
            if hopeless {
                break;
            }
        }
    }
    match trouble {
        Some(fault) if names.is_empty() => Err(fault),
        // a branch can only follow the one on the server when that is back
        trouble => Ok(Deleted { undo: Undo::All(there.into_iter().chain(here).collect()), names, trouble }),
    }
}

/// Deletes a local branch. Undo puts it back, so nothing is lost by it.
pub fn delete_here(repo: &Repo, name: &str) -> Outcome<Undo> {
    let id = at(repo, &format!("refs/heads/{name}"))?.ok_or_else(|| Fault::new(FaultKind::Stale, format!("There is no branch called {name} any more.")))?;
    let follows = follows(repo, name)?;
    cli::done(git(&repo.root).args(["branch", "--quiet", "-D", "--", name]), None)?;
    Ok(Undo::Branch { name: name.into(), id, follows })
}

/// Deletes a branch on the server, as long as it still is where we last saw it.
fn delete_there(repo: &Repo, name: &str, stop: &Stop) -> Outcome<Option<Undo>> {
    let lib = repo.gix()?;
    let remotes: Vec<String> = lib.remote_names().iter().map(|n| n.to_str_lossy().into_owned()).collect();
    let split = remotes.iter().filter_map(|r| Some((r, name.strip_prefix(r.as_str())?.strip_prefix('/')?))).max_by_key(|(r, _)| r.len());
    let (remote, branch) = split.ok_or_else(|| Fault::other(format!("No server is known for {name}.")))?;
    let ours = format!("refs/remotes/{name}");
    let Some(id) = at(repo, &ours)? else { return Ok(None) };
    let full = format!("refs/heads/{branch}");
    if delete_ref(repo, remote, &full, id, name, stop)? {
        return Ok(Some(Undo::There { remote: remote.clone(), to: full, id }));
    }
    cli::done(git(&repo.root).args(["update-ref", "-d", &ours]), None)?;
    Ok(None)
}

/// Deletes a branch or tag on a server, as long as it still is at `id`. False means that it was gone already.
pub(super) fn delete_ref(repo: &Repo, remote: &str, full: &str, id: ObjectId, name: &str, stop: &Stop) -> Outcome<bool> {
    let lease = format!("--force-with-lease={full}:{id}");
    match keys::talk(&repo.root, &["push", "--progress", &lease, remote, &format!(":{full}")], stop, |_| {}) {
        Ok(_) => Ok(true),
        Err(f) if matches!(f.kind, FaultKind::Stopped | FaultKind::SignIn | FaultKind::Offline) => Err(f),
        Err(f) => {
            // maybe someone else was faster
            if keys::talk(&repo.root, &["ls-remote", remote, full], stop, |_| {})?.text().is_empty() {
                return Ok(false);
            }
            Err(if f.kind == FaultKind::Behind {
                Fault { kind: FaultKind::Stale, message: format!("Someone changed {name} in the meantime, so it is still there. Fetch to see what's new."), ..f }
            } else if f.detail.contains("[remote rejected]") {
                Fault { message: format!("The server doesn't let you delete {name}."), ..f }
            } else {
                f
            })
        }
    }
}

/// Brings a branch you're not on up to date with the server. Nothing comes back when there was nothing new.
pub fn pull(repo: &Repo, name: &str, stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<Option<Undo>> {
    let full = format!("refs/heads/{name}");
    let from = at(repo, &full)?;
    let (remote, theirs) = follows(repo, name)?.ok_or_else(|| Fault::other(format!("{name} doesn't follow a branch on a server.")))?;
    // without a + in front, git only ever moves it forward
    keys::talk(&repo.root, &["fetch", "--progress", &remote, &format!("{theirs}:{full}")], stop, |s| step(ops::progress(s).unwrap_or(0.0))).map_err(|f| {
        if f.kind == FaultKind::Behind {
            Fault { kind: FaultKind::Other, message: format!("{name} and the server both have new commits. Switch to {name} to bring them together."), ..f }
        } else {
            f
        }
    })?;
    let to = at(repo, &full)?;
    Ok(from.zip(to).filter(|(from, to)| from != to).map(|(from, to)| Undo::Point { name: name.into(), from, to }))
}

/// Moves the commits only this branch has on top of another branch.
pub fn rebase(repo: &Repo, onto: &str, remote: bool, stash_first: bool) -> Outcome<(Joined, Option<ObjectId>)> {
    repo.nothing_under_way()?;
    repo.here()?;
    let stashed = if stash_first { ops::stash(repo, &format!("Before rebasing onto {onto}"))? } else { None };
    let how = ops::join(repo, &["rebase", "--quiet"], &format!("refs/{}/{onto}", if remote { "remotes" } else { "heads" }));
    if let (Some(id), Err(_) | Ok(Joined::Nothing)) = (stashed, &how) {
        stashes::bring_back(repo, id, false)?;
        return Ok((how?, None));
    }
    Ok((how?, stashed))
}

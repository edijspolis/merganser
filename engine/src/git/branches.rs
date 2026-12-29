//! What can be done to branches, also to those you're not on.

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look, Stop};
use super::ops::{self, Joined, Undo};
use super::repo::Repo;
use super::fault::unreadable;
use super::{away, compare, keys, remotes, stashes, trees, Fault, FaultKind, Outcome};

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
    away::follow(repo, name, to);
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
            if d.local {
                trees::only_here(repo, &d.name)?;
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
    away::forget(repo, &[format!("refs/heads/{name}")]);
    Ok(Undo::Branch { name: name.into(), id, follows })
}

/// Deletes a branch on the server, as long as it still is where we last saw it.
fn delete_there(repo: &Repo, name: &str, stop: &Stop) -> Outcome<Option<Undo>> {
    let lib = repo.gix()?;
    let remotes = remotes::names(&lib);
    let (remote, branch) = remotes::split(&remotes, name).ok_or_else(|| Fault::other(format!("No server is known for {name}.")))?;
    let ours = format!("refs/remotes/{name}");
    let Some(id) = at(repo, &ours)? else { return Ok(None) };
    let full = format!("refs/heads/{branch}");
    if delete_ref(repo, remote, &full, id, name, stop)? {
        return Ok(Some(Undo::There { remote: remote.into(), to: full, id }));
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

/// Where someone's proposed changes ended up.
#[derive(Debug)]
pub struct Taken {
    /// Nothing, when you were on that branch already.
    pub undo: Option<Undo>,
    pub name: String,
    /// The branch is new, so undoing has to delete it, too.
    pub made: bool,
}

fn request_number<'a>(from: &str, theirs: &'a str) -> Outcome<&'a str> {
    let number = ["refs/pull/", "refs/merge-requests/"].iter().find_map(|p| theirs.strip_prefix(p)?.strip_suffix("/head"));
    let number = number.filter(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit())).ok_or_else(|| Fault::other("That isn't a pull request."))?;
    if from.is_empty() || from.starts_with('-') {
        return Err(Fault::other("That doesn't look like the address of a repository."));
    }
    Ok(number)
}

/// Gets the commits someone proposes, without a branch or anything else to show for it, and says from where to where
/// their changes go. `into` is the branch they are for, and `base` where that was once, which matters after merging.
pub fn peek(repo: &Repo, from: &str, theirs: &str, into: &str, base: &str, stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<(ObjectId, ObjectId)> {
    request_number(from, theirs)?;
    // a server names these, and a colon in there could write to a branch of yours
    check_name(repo, into)?;
    let base = ObjectId::from_hex(base.as_bytes()).ok();
    let mut get = |second: &str| -> Outcome<(ObjectId, ObjectId)> {
        let args = ["fetch", "--progress", "--no-tags", "--", from, theirs, second];
        keys::talk(&repo.root, &args, stop, |s| step(ops::progress(s).unwrap_or(0.0))).map_err(ops::no_repository)?;
        let got = std::fs::read(repo.git_dir.join("FETCH_HEAD")).map_err(unreadable)?;
        let mut ids = got.lines().filter_map(|l| ObjectId::from_hex(l.split(|b| *b == b'\t').next()?).ok());
        ids.next().zip(ids.next()).ok_or_else(|| Fault::other("The server didn't send anything."))
    };
    let (head, tip) = match (get(&format!("refs/heads/{into}")), base) {
        // the branch it was for may be gone by now
        (Err(f), Some(base)) if !matches!(f.kind, FaultKind::Stopped | FaultKind::SignIn) => get(&base.to_string()).map_err(|_| f)?,
        (got, _) => got?,
    };
    let start = compare::base(repo, tip, head)?;
    let known = |id: &ObjectId| cli::run(look(&repo.root).args(["cat-file", "-e", &format!("{id}^{{commit}}")]), None).is_ok_and(|r| r.ok());
    let start = match base.filter(|b| start == Some(head) && known(b)) {
        // everything is in there already, so it has to be as it was before
        Some(old) => compare::base(repo, old, head)?,
        None => start,
    };
    Ok((start.unwrap_or(tip), head))
}

/// Gets what someone proposes from a fork and switches to it. `from` is a remote or an address, `theirs` is where that
/// server keeps it, such as `refs/pull/12/head`, and `name` is what the branch should be called here. A branch you got
/// earlier is brought up to date, unless one of you went another way since.
pub fn take(repo: &Repo, from: &str, theirs: &str, name: &str, stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<Taken> {
    repo.nothing_under_way()?;
    let number = request_number(from, theirs)?;
    // whoever proposed it chose the name, and git may not like it
    let name = if check_name(repo, name).is_ok() { name.to_string() } else { format!("request-{number}") };
    let args = ["fetch", "--progress", "--no-tags", "--", from, theirs];
    keys::talk(&repo.root, &args, stop, |s| step(ops::progress(s).unwrap_or(0.0))).map_err(ops::no_repository)?;
    let new = at(repo, "FETCH_HEAD")?.ok_or_else(|| Fault::other("The server didn't send anything."))?;
    let Some(old) = at(repo, &format!("refs/heads/{name}"))? else {
        return Ok(Taken { undo: Some(ops::new_branch(repo, &name, Some(&new.to_string()))?), name, made: true });
    };
    let within = |a: ObjectId, b: ObjectId| Ok::<_, Fault>(cli::run(look(&repo.root).args(["merge-base", "--is-ancestor", &a.to_string(), &b.to_string()]), None)?.ok());
    let behind = !within(new, old)?;
    if behind && !within(old, new)? {
        return Err(Fault::other(format!("Your branch {name} and the pull request went different ways. Rename or delete {name}, then try again.")));
    }
    let back = ops::switch(repo, &name, false, false)?;
    let same = matches!(&back, Undo::Switch { to, detached: false, .. } if *to == name);
    if !behind {
        return Ok(Taken { undo: Some(back).filter(|_| !same), name, made: false });
    }
    if let Err(fault) = cli::done(git(&repo.root).args(["merge", "--ff-only", "--quiet", "--no-stat", &new.to_string()]), None) {
        ops::undo(repo, &back, stop)?;
        return Err(fault);
    }
    let undo = (!same).then(|| Undo::All(vec![back, Undo::Point { name: name.clone(), from: old, to: new }]));
    Ok(Taken { undo, name, made: false })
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

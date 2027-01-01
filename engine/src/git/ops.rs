//! The everyday commands: switching, merging, copying commits, stashing and talking to the server.

use std::path::{Path, PathBuf};
use std::process::Command;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look, Stop};
use super::commit::{self, Made};
use super::fault::unreadable;
use super::repo::{cut_off, doing, Doing, Repo};
use super::{away, branches, keys, lines, parts, patch, refs, remotes, rewrite, stashes, tags, trees, Fault, FaultKind, Outcome};

/// How to take the last action back.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Undo {
    /// Take a commit back and keep its changes.
    Commit(Made),
    /// Move the branch, and the files with it, to where it was.
    Move(Made),
    /// Move the branch to where it was, and leave the files as they are.
    Rewrite(Made),
    /// Take a patch back, which is kept under this id.
    Patch(ObjectId),
    /// Take a new stash off the list, as its changes are back already.
    Unstow(ObjectId),
    /// Take a new submodule away.
    Unpart(String),
    /// Bring a submodule back.
    Part(Box<parts::Gone>),
    /// Go back to a branch, or to a commit when no branch was checked out. A stash may wait there.
    Switch { to: String, detached: bool, stashed: Option<ObjectId> },
    /// Bring a stash back.
    Unstash(ObjectId),
    /// Put everything aside again, under this name.
    Stow(String),
    /// Put deleted stashes back on the list.
    Stashes(Vec<(ObjectId, String)>),
    /// Put changes back that were thrown away.
    Restore(ObjectId),
    /// Put single lines back into a file.
    Lines(lines::Edit),
    /// Put a deleted branch back, and let it follow what it followed.
    Branch { name: String, id: ObjectId, follows: Option<(String, String)> },
    /// Put a deleted branch back on the server.
    There { remote: String, to: String, id: ObjectId },
    /// Put a deleted tag back.
    Tag { name: String, id: ObjectId },
    /// Take a new tag away.
    Untag { name: String, id: ObjectId },
    /// Give a branch its old name.
    Rename { name: String, to: String },
    /// Move a branch you're not on back to where it was.
    Point { name: String, from: ObjectId, to: ObjectId },
    /// Forget a new server.
    Unremote(String),
    /// Give a server its old name and addresses.
    Remote(remotes::Before),
    /// Bring back a server, or some of its branches.
    Gone(remotes::Gone),
    /// Take a rule for ignored files away.
    Ignore { file: PathBuf, before: Option<Vec<u8>>, after: Vec<u8> },
    /// Several of these, one after the other.
    All(Vec<Undo>),
}

/// How joining other commits into the branch went.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Joined {
    /// There was nothing to bring in.
    Nothing,
    Done(Made),
    /// Someone has to decide.
    Clash,
}

impl Repo {
    /// Fails when the branch moved since the app last looked.
    pub fn expect_head(&self, id: ObjectId) -> Outcome<()> {
        if self.head(&self.gix()?)?.id == Some(id) {
            Ok(())
        } else {
            Err(Fault::new(FaultKind::Stale, "The branch has moved on, so this can't be undone here any more."))
        }
    }

    pub(super) fn nothing_under_way(&self) -> Outcome<()> {
        match doing(&self.gix()?) {
            None => Ok(()),
            Some(Doing::Bisect) => Err(Fault::new(FaultKind::Unfinished, "Stop looking for the broken commit first.")),
            Some(_) => Err(Fault::new(FaultKind::Unfinished, "Finish or cancel what is under way first.")),
        }
    }

    fn head_id(&self) -> Outcome<Option<ObjectId>> {
        Ok(self.head(&self.gix()?)?.id)
    }

    pub(super) fn here(&self) -> Outcome<String> {
        self.head(&self.gix()?)?.branch.ok_or_else(|| Fault::other("You're not on a branch right now. Switch to one first."))
    }
}

/// Switches to a branch. A branch that so far exists only on the server gets a local one that follows it.
pub fn switch(repo: &Repo, name: &str, remote_only: bool, stash_first: bool) -> Outcome<Undo> {
    repo.nothing_under_way()?;
    let head = repo.head(&repo.gix()?)?;
    let stashed = if stash_first { stash(repo, &format!("Before switching to {name}"))? } else { None };
    let mut c = git(&repo.root);
    c.args(["switch", "--quiet"]);
    if remote_only {
        let lib = repo.gix()?;
        let names = remotes::names(&lib);
        let (server, bare) = remotes::split(&names, name).unwrap_or(("copy", name));
        // yours of that name may follow another server
        let taken = refs::exists(&lib, &format!("refs/heads/{bare}"))?;
        let local = if taken { format!("{server}-{bare}") } else { bare.into() };
        c.args(["--track", "-c", &local]).arg(format!("refs/remotes/{name}"));
    } else {
        c.arg(name);
    }
    if let Err(fault) = cli::done(&mut c, None) {
        if let Some(id) = stashed {
            stashes::bring_back(repo, id, false)?;
        }
        return Err(fault);
    }
    // whoever goes to a branch wants to see it, also after leaving it again
    let mut seen = vec![format!("refs/{}/{name}", if remote_only { "remotes" } else { "heads" })];
    seen.extend(repo.head(&repo.gix()?)?.branch.map(|b| format!("refs/heads/{b}")));
    away::forget(repo, &seen);
    let detached = head.branch.is_none();
    Ok(Undo::Switch { to: head.branch.or(head.id.map(|id| id.to_string())).unwrap_or_default(), detached, stashed })
}

/// Starts a branch and switches to it, from `at` or from where you are.
pub fn new_branch(repo: &Repo, name: &str, at: Option<&str>) -> Outcome<Undo> {
    repo.nothing_under_way()?;
    let name = name.trim();
    branches::check_name(repo, name)?;
    let head = repo.head(&repo.gix()?)?;
    cli::done(git(&repo.root).args(["switch", "--quiet", "--no-track", "-c", name]).args(at), None).map_err(|f| {
        if f.detail.contains("already exists") {
            Fault::other(format!("There is already a branch called {name}."))
        } else {
            f
        }
    })?;
    away::forget(repo, &[format!("refs/heads/{name}")]);
    let detached = head.branch.is_none();
    Ok(Undo::Switch { to: head.branch.or(head.id.map(|id| id.to_string())).unwrap_or_default(), detached, stashed: None })
}

/// Merges a branch into the current one.
pub fn merge(repo: &Repo, name: &str, remote: bool) -> Outcome<Joined> {
    merge_how(repo, name, remote, &[])
}

/// The same with a commit that says so, even when the current branch could just move forward.
pub fn merge_apart(repo: &Repo, name: &str, remote: bool) -> Outcome<Joined> {
    merge_how(repo, name, remote, &["--no-ff"])
}

fn merge_how(repo: &Repo, name: &str, remote: bool, how: &[&str]) -> Outcome<Joined> {
    // a plain name keeps git's own wording of the message, "Merge branch 'main' into storm-alerts"
    let full = format!("refs/{}/{name}", if remote { "remotes" } else { "heads" });
    let plain = cli::run(look(&repo.root).args(["rev-parse", "--symbolic-full-name", name]), None)?.text();
    join(repo, &[&["merge", "--no-edit", "--no-stat", "--quiet"], how].concat(), if plain == full { name } else { &full })
}

/// Written while a branch comes in as one commit: that commit, the end of the branch, and its name.
const SQUASH: &str = "merganser-squash";

/// The branch that is coming in as one commit, and its end, when git stopped in the middle of that.
pub fn squashing(repo: &gix::Repository) -> Option<(ObjectId, String)> {
    let note = std::fs::read_to_string(repo.git_dir().join(SQUASH)).ok()?;
    let (made, rest) = note.trim().split_once(' ')?;
    let (tip, name) = rest.split_once(' ')?;
    // one that was left behind says nothing about what goes on now
    (refs::under_way(repo, "CHERRY_PICK_HEAD")?.to_string() == made).then_some((ObjectId::from_hex(tip.as_bytes()).ok()?, name.to_string()))
}

/// Clears the note about that away once it is over.
pub(super) fn forget_squash(repo: &Repo) {
    let note = repo.git_dir.join(SQUASH);
    if note.exists() && repo.gix().is_ok_and(|lib| refs::under_way(&lib, "CHERRY_PICK_HEAD").is_none()) {
        let _ = std::fs::remove_file(note);
    }
}

/// The end of a branch, and the commit where it and the current branch parted.
fn parted(repo: &Repo, name: &str, remote: bool) -> Outcome<(ObjectId, ObjectId)> {
    let id = |text: String| ObjectId::from_hex(text.trim().as_bytes()).map_err(unreadable);
    let full = format!("refs/{}/{name}^{{commit}}", if remote { "remotes" } else { "heads" });
    let tip = cli::done(look(&repo.root).args(["rev-parse", "--verify", &full]), None)?.text();
    let base = cli::run(look(&repo.root).args(["merge-base", "HEAD", &tip]), None)?;
    if !base.ok() {
        return Err(Fault::other(if cut_off(&repo.gix()?).is_empty() {
            "The two have no commit in common, so it can't be told what the branch changed."
        } else {
            "The commit where the two parted isn't on this computer. Get older commits first."
        }));
    }
    Ok((id(tip)?, id(base.text())?))
}

/// The messages of the commits that a branch would bring in, the oldest first. Merges are left out.
pub fn squash_words(repo: &Repo, name: &str, remote: bool) -> Outcome<Vec<String>> {
    let (tip, base) = parted(repo, name, remote)?;
    let ran = cli::done(look(&repo.root).args(["log", "-z", "--reverse", "--no-merges", "--no-show-signature", "--no-color", "--format=%B", &format!("{tip}"), "--not", "HEAD", &base.to_string(), "--"]), None)?;
    Ok(cli::fields(&ran.out).map(|m| m.to_str_lossy().trim().to_string()).collect())
}

/// Brings in everything of a branch as one new commit, which knows nothing of that branch. To git, this is copying a
/// commit, so when both sides changed the same lines it can be settled, cancelled and undone like that.
pub fn squash(repo: &Repo, name: &str, remote: bool, message: &str) -> Outcome<Joined> {
    repo.nothing_under_way()?;
    let (tip, base) = parted(repo, name, remote)?;
    if tip == base {
        return Ok(Joined::Nothing);
    }
    let tree = rewrite::tree_of(&repo.gix()?, tip)?;
    let made = cli::done(git(&repo.root).args(["commit-tree", "-p", &base.to_string(), "-F", "-", &tree.to_string()]), Some(format!("{}\n", message.trim()).as_bytes()))?.text();
    let made = made.trim().to_string();
    let note = repo.git_dir.join(SQUASH);
    std::fs::write(&note, format!("{made} {tip} {name}\n"))?;
    let how = in_turn(repo, "cherry-pick", &[], &[made]);
    if !matches!(how, Ok(Joined::Clash)) {
        let _ = std::fs::remove_file(&note);
    }
    how
}

/// Copies a commit onto the current branch.
pub fn cherry_pick(repo: &Repo, ids: &[String]) -> Outcome<Joined> {
    in_turn(repo, "cherry-pick", &[], ids)
}

/// Adds commits that undo these, in this order.
pub fn revert(repo: &Repo, ids: &[String], some_merge: bool) -> Outcome<Joined> {
    // for a commit that isn't a merge, its only parent is the first one, too
    in_turn(repo, "revert", if some_merge { &["--no-edit", "-m", "1"] } else { &["--no-edit"] }, ids)
}

fn in_turn(repo: &Repo, name: &str, how: &[&str], ids: &[String]) -> Outcome<Joined> {
    repo.nothing_under_way()?;
    let cut = cut_off(&repo.gix()?);
    if ids.iter().any(|id| ObjectId::from_hex(id.as_bytes()).is_ok_and(|id| cut.contains(&id))) {
        // to git it's the first commit ever, and undoing that means deleting every file
        return Err(Fault::other("What came before this commit isn't on this computer, so nobody can tell what it changed. Get older commits first."));
    }
    let before = repo.head_id()?;
    let ran = cli::run(git(&repo.root).arg(name).args(how).args(ids), None)?;
    let ran = past_empty(repo, name, ran)?;
    if !ran.ok() && !stopped_at_one(repo) && !unmerged(repo)? {
        // it couldn't even begin with one of them, so there is nothing to decide
        back_out(repo, name, before)?;
        return Err(Fault::from_git(&ran.printed()));
    }
    joined(repo, before, ran)
}

/// Cancels what is under way, and all of it when it was about several commits.
pub(super) fn back_out(repo: &Repo, name: &str, start: Option<ObjectId>) -> Outcome<()> {
    if doing(&repo.gix()?).is_some() {
        cli::done(git(&repo.root).args([name, "--abort"]), None)?;
    }
    // git leaves the commits it copied already when it stumbles over changed files afterwards
    if let Some(start) = start.filter(|s| repo.head_id().is_ok_and(|now| now != Some(*s))) {
        cli::done(git(&repo.root).args(["reset", "--quiet", "--keep"]).arg(start.to_string()), None)?;
    }
    Ok(())
}

/// Where the branch was before git began to copy or revert the first of several commits.
pub(super) fn sequence_start(repo: &Repo) -> Option<ObjectId> {
    if !matches!(doing(&repo.gix().ok()?)?, Doing::CherryPick | Doing::Squash | Doing::Revert) {
        return None;
    }
    let start = ObjectId::from_hex(std::fs::read(repo.git_dir.join("sequencer/head")).ok()?.trim_ascii()).ok()?;
    // a note that was left behind by something else says nothing about this branch
    let behind = cli::run(look(&repo.root).args(["merge-base", "--is-ancestor", &start.to_string(), "HEAD"]), None).is_ok_and(|r| r.ok());
    behind.then_some(start)
}

/// Goes on without the commits that turn out to change nothing.
pub(super) fn past_empty(repo: &Repo, name: &str, mut ran: cli::Ran) -> Outcome<cli::Ran> {
    while !ran.ok() && stopped_at_one(repo) && nothing_left(repo)? {
        ran = cli::run(git(&repo.root).args([name, "--skip"]), None)?;
    }
    Ok(ran)
}

fn stopped_at_one(repo: &Repo) -> bool {
    repo.gix().is_ok_and(|lib| ["CHERRY_PICK_HEAD", "REVERT_HEAD"].iter().any(|n| refs::under_way(&lib, n).is_some()))
}

/// Git stops, too, when a copied commit turns out to change nothing.
fn nothing_left(repo: &Repo) -> Outcome<bool> {
    let changed = |args: &[&str]| cli::run(look(&repo.root).args(args), None).map(|r| !r.ok());
    Ok(!unmerged(repo)? && !changed(&["diff", "--quiet", "--cached", "HEAD"])?)
}

pub fn unmerged(repo: &Repo) -> Outcome<bool> {
    Ok(!cli::done(look(&repo.root).args(["ls-files", "--unmerged", "-z"]), None)?.out.is_empty())
}

pub(super) fn join(repo: &Repo, args: &[&str], what: &str) -> Outcome<Joined> {
    repo.nothing_under_way()?;
    let before = repo.head_id()?;
    if !cut_off(&repo.gix()?).is_empty() && before.is_some() && !cli::run(look(&repo.root).args(["merge-base", "HEAD", what]), None)?.ok() {
        return Err(Fault::other("The commit where the two parted isn't on this computer. Get older commits first."));
    }
    let ran = cli::run(git(&repo.root).args(args).arg(what), None)?;
    joined(repo, before, ran)
}

/// Works out what a command that adds commits did.
pub fn joined(repo: &Repo, before: Option<ObjectId>, ran: cli::Ran) -> Outcome<Joined> {
    let lib = repo.gix()?;
    if ran.ok() {
        let now = repo.head(&lib)?.id;
        return Ok(match now {
            Some(id) if now != before => Joined::Done(Made { id, before }),
            _ => Joined::Nothing,
        });
    }
    if doing(&lib).is_some() {
        Ok(Joined::Clash)
    } else {
        Err(Fault::from_git(&ran.printed()))
    }
}

/// What it would mean for the current branch to end at another commit.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Span {
    /// Commits that leave the branch.
    pub leaves: u32,
    /// Those of them that no other branch, tag or server has.
    pub only: u32,
    /// Commits that come in.
    pub joins: u32,
}

pub fn span(repo: &Repo, to: ObjectId) -> Outcome<Span> {
    let (branch, to) = (repo.here()?, to.to_string());
    let count = |args: &[&str]| -> Outcome<u32> { Ok(cli::done(look(&repo.root).args(["rev-list", "--count"]).args(args), None)?.text().trim().parse().unwrap_or(0)) };
    Ok(Span {
        leaves: count(&["HEAD", "--not", &to])?,
        only: count(&["HEAD", "--not", &to, &format!("--exclude={branch}"), "--branches", "--remotes", "--tags"])?,
        joins: count(&[&to, "--not", "HEAD"])?,
    })
}

/// Moves the current branch, which has to be at `head`, to another commit. With `keep`, the files stay as they are,
/// so whatever the commits after it did is there to be committed again. Without it, the files go along, and your own
/// uncommitted changes stay, or are put aside first when they are in the way. Also says what was put aside.
pub fn move_to(repo: &Repo, head: ObjectId, to: ObjectId, keep: bool, stash_first: bool) -> Outcome<(Undo, Option<ObjectId>)> {
    repo.nothing_under_way()?;
    repo.here()?;
    repo.expect_head(head).map_err(|f| Fault { message: "The branch has moved on in the meantime. Look at it again.".into(), ..f })?;
    let (made, target) = (Made { id: to, before: Some(head) }, to.to_string());
    if keep {
        if !cli::run(look(&repo.root).args(["merge-base", "--is-ancestor", &target, "HEAD"]), None)?.ok() {
            return Err(Fault::other("That commit isn't part of this branch, so there are no changes to keep."));
        }
        cli::done(git(&repo.root).args(["reset", "--quiet", "--soft", &target]), None)?;
        return Ok((Undo::Commit(made), None));
    }
    let stashed = if stash_first { stash(repo, "Before moving the branch")? } else { None };
    if let Err(fault) = cli::done(git(&repo.root).args(["reset", "--quiet", "--keep", &target]), None) {
        if let Some(id) = stashed {
            stashes::bring_back(repo, id, false)?;
        }
        return Err(if fault.detail.contains("not uptodate") || fault.detail.contains("would be overwritten") {
            Fault { kind: FaultKind::LocalChanges, message: "Your uncommitted changes are in the way. Commit or stash them first.".into(), ..fault }
        } else {
            fault
        });
    }
    let back = Undo::Move(made);
    Ok(match stashed {
        Some(id) => (Undo::All(vec![back, Undo::Unstash(id)]), stashed),
        None => (back, None),
    })
}

/// Puts every change aside, new files included. Nothing comes back when there was nothing to put aside.
pub fn stash(repo: &Repo, message: &str) -> Outcome<Option<ObjectId>> {
    after_the_first(repo)?;
    let before = stash_id(repo)?;
    // git clears away the new files with a pattern of its own, which some versions take for a name when paths are literal
    cli::done(git(&repo.root).env("GIT_LITERAL_PATHSPECS", "0").args(["stash", "push", "--quiet", "--include-untracked", "-m", message]), None)?;
    Ok(stash_id(repo)?.filter(|id| Some(*id) != before))
}

/// Git keeps a stash on top of a commit, and says nothing when there is none.
fn after_the_first(repo: &Repo) -> Outcome<()> {
    match repo.head(&repo.gix()?)?.id {
        Some(_) => Ok(()),
        None => Err(Fault::other("This works from the first commit on. Make that one first.")),
    }
}

/// Throws away the changes to some files. They go into a stash that is taken off the list at once,
/// so undo can still find them until git cleans up, weeks later.
pub fn discard(repo: &Repo, paths: &[String]) -> Outcome<Option<Undo>> {
    repo.nothing_under_way()?;
    after_the_first(repo)?;
    let before = stash_id(repo)?;
    // a file that is staged as moved or deleted has to be back in the index, or stash can't find it
    let _ = cli::run(git(&repo.root).args(["reset", "--quiet", "--pathspec-from-file=-", "--pathspec-file-nul"]), Some(paths.join("\0").as_bytes()))?;
    cli::done(git(&repo.root).args(["stash", "push", "--quiet", "--include-untracked", "-m", "Thrown away", "--pathspec-from-file=-", "--pathspec-file-nul"]), Some(paths.join("\0").as_bytes()))?;
    let Some(id) = stash_id(repo)?.filter(|id| Some(*id) != before) else { return Ok(None) };
    cli::done(git(&repo.root).args(["stash", "drop", "--quiet", "stash@{0}"]), None)?;
    Ok(Some(Undo::Restore(id)))
}

fn stash_id(repo: &Repo) -> Outcome<Option<ObjectId>> {
    let ran = cli::run(look(&repo.root).args(["rev-parse", "--verify", "--quiet", "refs/stash"]), None)?;
    Ok(ObjectId::from_hex(ran.text().as_bytes()).ok())
}

/// A folder for a moment.
pub struct Scratch(pub PathBuf);

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

pub fn scratch(repo: &Repo) -> Outcome<Scratch> {
    static COUNT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
    let n = COUNT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let dir = repo.git_dir.join(format!("merganser-{}-{n}", std::process::id()));
    std::fs::create_dir_all(&dir)?;
    Ok(Scratch(dir))
}

pub fn undo(repo: &Repo, step: &Undo, stop: &Stop) -> Outcome<()> {
    repo.nothing_under_way()?;
    match step {
        Undo::Commit(made) => commit::undo(repo, made),
        Undo::Move(made) => {
            repo.expect_head(made.id)?;
            let to = made.before.ok_or_else(|| Fault::other("There is nothing before this commit."))?;
            let lib = repo.gix()?;
            let files = |id: ObjectId| lib.find_commit(id).map_err(unreadable)?.tree_id().map(|t| t.detach()).map_err(unreadable);
            if files(to)? == files(made.id)? {
                // no file is any different, so what is staged can stay staged
                cli::done(git(&repo.root).args(["update-ref", "-m", "undo", "HEAD", &to.to_string(), &made.id.to_string()]), None)?;
            } else {
                cli::done(git(&repo.root).args(["reset", "--quiet", "--keep"]).arg(to.to_string()), None)?;
            }
            Ok(())
        }
        Undo::Rewrite(made) => {
            repo.expect_head(made.id)?;
            let to = made.before.ok_or_else(|| Fault::other("There is nothing before this commit."))?;
            rewrite::go(repo, &repo.gix()?, made.id, to, "undo")
        }
        Undo::Patch(kept) => patch::take_back(repo, *kept),
        Undo::Unstow(id) => stashes::delete(repo, &[*id]).map(drop),
        Undo::Unpart(path) => parts::forget(repo, path),
        Undo::Part(gone) => parts::put_back(repo, gone, stop),
        Undo::Switch { to, detached, stashed } => {
            cli::done(git(&repo.root).args(["switch", "--quiet"]).args(detached.then_some("--detach")).arg(to), None)?;
            if let Some(id) = stashed {
                stashes::bring_back(repo, *id, false)?;
            }
            Ok(())
        }
        Undo::Unstash(id) => {
            stashes::bring_back(repo, *id, false)?;
            Ok(())
        }
        Undo::Stow(name) => {
            stash(repo, name)?;
            Ok(())
        }
        Undo::Stashes(all) => stashes::put_back(repo, all),
        Undo::Ignore { .. } => super::ignore::take_back(step),
        Undo::Restore(id) => {
            let lib = repo.gix()?;
            let from = lib.find_commit(*id).ok().and_then(|c| c.parent_ids().next().map(|p| p.detach()));
            // there are other commits by now, and git would leave conflicts behind where they changed the same
            if from != repo.head(&lib)?.id {
                stashes::fits(repo, *id)?;
            }
            cli::done(git(&repo.root).args(["stash", "apply", "--quiet"]).arg(id.to_string()), None)?;
            Ok(())
        }
        Undo::Lines(edit) => lines::put_back(repo, edit),
        Undo::Branch { name, id, follows } => {
            cli::done(git(&repo.root).args(["branch", "--quiet", "--", name]).arg(id.to_string()), None)?;
            if let Some((remote, merge)) = follows {
                for (key, value) in [("remote", remote), ("merge", merge)] {
                    cli::done(git(&repo.root).arg("config").arg(format!("branch.{name}.{key}")).arg(value), None)?;
                }
            }
            Ok(())
        }
        Undo::There { remote, to, id } => {
            keys::talk(&repo.root, &["push", "--progress", remote, &format!("{id}:{to}")], stop, |_| {})?;
            Ok(())
        }
        Undo::Tag { name, id } => tags::put_back(repo, name, *id),
        Undo::Untag { name, id } => tags::untag(repo, name, *id),
        Undo::Rename { name, to } => {
            cli::done(git(&repo.root).args(["branch", "-m", "--", name, to]), None)?;
            away::follow(repo, name, to);
            Ok(())
        }
        Undo::Point { name, from, to } => {
            if repo.head(&repo.gix()?)?.branch.as_deref() == Some(name) {
                return Err(Fault::new(FaultKind::Stale, format!("You're on {name} now, so this can't be undone here any more.")));
            }
            trees::only_here(repo, name)?;
            let [from, to] = [from, to].map(ToString::to_string);
            cli::done(git(&repo.root).args(["update-ref", "-m", "undo pull", &format!("refs/heads/{name}"), &from, &to]), None)
                .map_err(|f| Fault { kind: FaultKind::Stale, message: format!("{name} has moved on, so this can't be undone here any more."), ..f })?;
            Ok(())
        }
        Undo::Unremote(name) => remotes::remove(repo, name).map(|_| ()),
        Undo::Remote(before) => remotes::change_back(repo, before),
        Undo::Gone(gone) => remotes::put_back(repo, gone),
        Undo::All(steps) => steps.iter().try_for_each(|s| undo(repo, s, stop)),
    }
}

/// Asks every server what is new.
pub fn fetch(repo: &Repo, stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<()> {
    keys::talk(&repo.root, &["fetch", "--all", "--progress"], stop, |s| step(progress(s).unwrap_or(0.0)))?;
    Ok(())
}

/// Asks every server what is new while you do something else. It leaves tidying up for later, and what the last
/// fetch in a terminal brought stays `FETCH_HEAD`.
pub fn fetch_quietly(repo: &Repo, stop: &Stop) -> Outcome<()> {
    let lib = repo.gix()?;
    let config = lib.config_snapshot();
    let ssh = config.string("core.sshCommand").map(|s| s.to_string());
    let mut fault: Option<Fault> = None;
    // one by one, because with --all older versions of git write FETCH_HEAD anyway
    for name in lib.remote_names() {
        let name = name.to_str_lossy();
        if ["skipFetchAll", "skipDefaultUpdate"].iter().any(|k| config.boolean(format!("remote.{name}.{k}").as_str()) == Some(true)) {
            continue;
        }
        match keys::talk_quietly(&repo.root, &["fetch", "--quiet", "--no-auto-maintenance", "--no-write-fetch-head", "--", &name], ssh.clone(), stop) {
            Err(f) if f.kind == FaultKind::Stopped => return Err(f),
            // the others may still answer; being turned away matters most
            Err(f) if fault.is_none() || f.kind == FaultKind::SignIn => fault = Some(f),
            _ => {}
        }
    }
    fault.map_or(Ok(()), Err)
}

/// Fetches, then brings the server's side of this branch in the way git is set up to.
pub fn pull(repo: &Repo, stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<Joined> {
    repo.nothing_under_way()?;
    let (before, branch, lib) = (repo.head_id()?, repo.here()?, repo.gix()?);
    let config = lib.config_snapshot();
    let set = ["pull.rebase".to_string(), "pull.ff".into(), format!("branch.{branch}.rebase")].iter().any(|k| config.string(k.as_str()).is_some());
    let args = ["pull", "--no-edit", "--progress", "--no-rebase"];
    match keys::talk(&repo.root, if set { &args[..3] } else { &args }, stop, |s| step(progress(s).unwrap_or(0.0))) {
        Ok(ran) => joined(repo, before, ran),
        Err(_) if doing(&repo.gix()?).is_some() => Ok(Joined::Clash),
        Err(fault) => Err(fault),
    }
}

/// Where a push of the current branch goes.
struct Way {
    branch: String,
    remote: String,
    /// The full name of the branch over there.
    to: String,
    /// The branch follows that one already.
    follows: bool,
}

impl Way {
    fn find(repo: &Repo) -> Outcome<Way> {
        Way::of(repo, repo.here()?)
    }

    fn of(repo: &Repo, branch: String) -> Outcome<Way> {
        let lib = repo.gix()?;
        let config = lib.config_snapshot();
        let text = |key: String| config.string(key.as_str()).map(|v| v.to_str_lossy().into_owned());
        let remotes: Vec<String> = lib.remote_names().iter().map(|n| n.to_str_lossy().into_owned()).collect();
        let known = |r: &String| remotes.contains(r);
        let remote = text(format!("branch.{branch}.pushRemote"))
            .or_else(|| text("remote.pushDefault".into()))
            .or_else(|| text(format!("branch.{branch}.remote")))
            .filter(known)
            .or_else(|| remotes.iter().find(|r| *r == "origin").or(remotes.first()).cloned())
            .ok_or_else(|| Fault::other("This repository isn't connected to a server, so there's nowhere to push to."))?;
        let follows = text(format!("branch.{branch}.merge")).filter(|_| text(format!("branch.{branch}.remote")).as_ref() == Some(&remote));
        Ok(Way { to: follows.clone().unwrap_or_else(|| format!("refs/heads/{branch}")), follows: follows.is_some(), branch, remote })
    }

    fn send(&self, repo: &Repo, args: &[String], stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<String> {
        let what = format!("refs/heads/{}:{}", self.branch, self.to);
        let all: Vec<&str> = ["push", "--progress"].into_iter().chain(args.iter().map(String::as_str)).chain([self.remote.as_str(), &what]).collect();
        keys::talk(&repo.root, &all, stop, |s| step(progress(s).unwrap_or(0.0)))?;
        Ok(format!("{}/{}", self.remote, self.to.trim_start_matches("refs/heads/")))
    }
}

/// Sends the current branch. The first time, the branch starts to follow the one it makes on the server.
pub fn push(repo: &Repo, stop: &Stop, step: impl FnMut(f64)) -> Outcome<String> {
    push_branch(repo, repo.here()?, stop, step)
}

/// The same for a branch you may not be on.
pub fn push_branch(repo: &Repo, name: String, stop: &Stop, step: impl FnMut(f64)) -> Outcome<String> {
    let way = Way::of(repo, name)?;
    let first = if way.follows { vec![] } else { vec!["--set-upstream".into()] };
    way.send(repo, &first, stop, step)
}

/// Sends the current branch to a server of your choice. It goes on following what it followed; if that was nothing,
/// it follows this from now on.
pub fn push_to(repo: &Repo, remote: &str, stop: &Stop, step: impl FnMut(f64)) -> Outcome<String> {
    let branch = repo.here()?;
    let way = Way::of(repo, branch.clone())?;
    if way.remote == remote {
        return push(repo, stop, step);
    }
    let follows = repo.gix()?.config_snapshot().string(format!("branch.{branch}.merge").as_str()).is_some();
    let first = if follows { vec![] } else { vec!["--set-upstream".into()] };
    Way { to: format!("refs/heads/{branch}"), remote: remote.into(), follows, branch }.send(repo, &first, stop, step)
}

/// What the server would lose if the current branch took the place of the one there.
#[derive(Clone, Debug)]
pub struct Lost {
    /// The newest commit on the server, as far as we know.
    pub tip: ObjectId,
    pub count: u32,
    /// The newest few of them: what they say, who wrote them, and that person's email address.
    pub some: Vec<[String; 3]>,
}

pub fn lost(repo: &Repo) -> Outcome<Lost> {
    let way = Way::find(repo)?;
    if !way.follows {
        return Err(Fault::other("This branch is pushed to another place than it is pulled from, so it can't replace anything from here."));
    }
    let ask = |args: &[&str]| cli::done(look(&repo.root).args(args), None).map(|r| r.text());
    let up = ask(&["for-each-ref", "--format=%(upstream)", &format!("refs/heads/{}", way.branch)])?;
    let tip = ask(&["rev-parse", "--verify", up.trim()])?;
    let beyond = format!("HEAD..{tip}");
    let count = ask(&["rev-list", "--count", &beyond])?.trim().parse().unwrap_or(0);
    let log = ask(&["log", "-3", "--no-show-signature", "--format=%s%x00%an%x00%ae", &beyond])?;
    let some = log.lines().filter_map(|l| l.split('\0').map(String::from).collect::<Vec<_>>().try_into().ok()).collect();
    Ok(Lost { tip: ObjectId::from_hex(tip.as_bytes()).map_err(unreadable)?, count, some })
}

/// Puts the current branch in the place of the one on the server, but only while that one still ends at `tip`.
/// Whatever someone else pushed since then stops it.
pub fn push_over(repo: &Repo, tip: ObjectId, stop: &Stop, step: impl FnMut(f64)) -> Outcome<String> {
    let way = Way::find(repo)?;
    way.send(repo, &[format!("--force-with-lease={}:{tip}", way.to)], stop, step).map_err(|f| {
        if f.kind == FaultKind::Behind {
            Fault { kind: FaultKind::Stale, message: "Someone changed this branch on the server in the meantime, so nothing was replaced.".into(), ..f }
        } else if f.detail.contains("[remote rejected]") {
            Fault { message: "The server doesn't let you replace commits on this branch.".into(), ..f }
        } else {
            f
        }
    })
}

/// The folder a clone of `url` gets: the last part of the address.
pub fn clone_name(url: &str) -> Option<String> {
    let name = url.trim().trim_end_matches('/').trim_end_matches(".git").rsplit(['/', ':', '\\']).next()?.trim();
    let bad = name.is_empty() || name.starts_with('.') || name.contains(['<', '>', '"', '|', '?', '*']) || !url.trim().contains(['/', ':', '\\']);
    (!bad).then(|| name.to_string())
}

/// Whether an address is a folder of the computer git runs on. As git sees it, `host:path` isn't one, but `./a:b` is.
pub fn is_local(url: &str) -> bool {
    let url = url.trim();
    if let Some((kind, _)) = url.split_once("://") {
        return kind.eq_ignore_ascii_case("file");
    }
    url.split(':').next().is_none_or(|before| before.len() == url.len() || before.contains('/'))
}

/// How many commits of each branch a clone gets when only recent ones are asked for.
pub const RECENT: u32 = 50;

/// Clones `url` into a new folder inside `parent`. With `recent`, older history stays on the server.
pub fn clone(url: &str, parent: &Path, recent: bool, stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<PathBuf> {
    let url = url.trim();
    let name = clone_name(url).ok_or_else(|| Fault::other("That doesn't look like the address of a repository."))?;
    let to = parent.join(&name);
    if to.exists() {
        return Err(Fault::other(format!("There is already something called {name} in {}.", parent.display())));
    }
    std::fs::create_dir_all(parent)?;
    // git would get one branch only, and with all of them also what every tag stands for, which is most of the history
    let depth = format!("--depth={RECENT}");
    let some = [depth.as_str(), "--no-single-branch", "--no-tags"];
    let args: Vec<&str> = ["clone", "--progress"].into_iter().chain(some.into_iter().filter(|_| recent)).chain(["--", url, &name]).collect();
    let ran = keys::talk(parent, &args, stop, |s| {
        if let Some(p) = progress(s) {
            step(p);
        }
    });
    if let Err(fault) = ran {
        // it wasn't there before, so whatever is left of it is ours to clear away
        let _ = std::fs::remove_dir_all(&to);
        return Err(no_repository(fault));
    }
    if recent {
        // from now on, tags come along with their commits, and those that belong to these come now
        // (`clone.defaultRemoteName` may have given the server another name)
        for name in cli::done(look(&to).arg("remote"), None)?.out.to_str_lossy().lines() {
            cli::run(git(&to).args(["config", "--unset", &format!("remote.{name}.tagOpt")]), None)?;
        }
        if keys::talk(&to, &["fetch", "--quiet"], stop, |_| {}).is_err_and(|f| f.kind == FaultKind::Stopped) {
            let _ = std::fs::remove_dir_all(&to);
            return Err(Fault::new(FaultKind::Stopped, "Stopped."));
        }
    }
    Ok(to)
}

/// Gets older history that was left on the server: so many more commits of each branch, or with 0 all there are.
pub fn older(repo: &Repo, more: u32, stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<()> {
    let start = cut_off(&repo.gix()?);
    let mut names = remotes::names(&repo.gix()?);
    names.sort_by_key(|n| n != "origin");
    let how = if more == 0 { "--unshallow".into() } else { format!("--deepen={more}") };
    let enough = |now: &Vec<ObjectId>| now.is_empty() || (more > 0 && *now != start);
    let mut trouble = None;
    for name in names {
        // another server may have what is still missing
        if enough(&cut_off(&repo.gix()?)) {
            break;
        }
        match keys::talk(&repo.root, &["fetch", "--progress", &how, "--", &name], stop, |s| step(progress(s).unwrap_or(0.0))) {
            Err(f) if f.kind == FaultKind::Stopped => return Err(f),
            Err(f) => trouble = trouble.or(Some(no_repository(f))),
            Ok(_) => {}
        }
    }
    if enough(&cut_off(&repo.gix()?)) {
        return Ok(());
    }
    Err(trouble.unwrap_or_else(|| Fault::other("The server has no older commits of these branches.")))
}

/// Says it plainly when there is nothing at an address.
pub(super) fn no_repository(fault: Fault) -> Fault {
    if ["not found", "does not exist", "not appear to be a git repository"].iter().any(|s| fault.detail.contains(s)) {
        Fault { message: "There's no repository at that address, or you aren't allowed to see it.".into(), ..fault }
    } else {
        fault
    }
}

/// Turns git's separate steps into one number that only grows.
pub(super) fn progress(step: &str) -> Option<f64> {
    let p = cli::percent(step)?;
    let (from, to) = [
        ("Counting objects", 0.0, 0.04),
        ("Compressing objects", 0.04, 0.10),
        ("Receiving objects", 0.10, 0.80),
        ("Writing objects", 0.10, 0.95),
        ("Resolving deltas", 0.80, 0.95),
        ("Updating files", 0.95, 1.0),
        ("Downloading LFS objects", 0.0, 1.0),
        ("Uploading LFS objects", 0.0, 0.95),
        ("Filtering content", 0.95, 1.0),
    ]
    .iter()
    .find(|(name, ..)| step.contains(name))
    .map(|(_, from, to)| (*from, *to))?;
    Some(from + (to - from) * p)
}

/// Starts a repository in a folder.
pub fn init(path: &Path) -> Outcome<()> {
    cli::done(git(path).arg("init"), None)?;
    Ok(())
}

/// The name and email address git writes into commits, in this repository or usually, and whether the repository has them
/// of its own. Empty when there are none.
pub fn identity(repo: Option<&Path>) -> Outcome<(String, String, bool)> {
    if let Some((name, email)) = repo.and_then(cli::lent) {
        return Ok((name, email, false));
    }
    let get = |key: &str| {
        let mut c = cli::look(repo.unwrap_or(&anywhere()));
        c.arg("config");
        if repo.is_none() {
            c.args(["--global", "--includes"]);
        }
        // it fails when there is none, or no settings at all
        let ran = cli::run(c.args(["--show-scope", "--get", key]), None)?;
        let text = if ran.ok() { ran.text() } else { String::new() };
        let (scope, value) = text.split_once('\t').unwrap_or_default();
        Ok::<_, Fault>((value.to_string(), repo.is_some() && matches!(scope, "local" | "worktree")))
    };
    let ((name, one), (email, other)) = (get("user.name")?, get("user.email")?);
    Ok((name, email, one || other))
}

/// A folder to run git in when it isn't about a repository.
fn anywhere() -> PathBuf {
    std::env::home_dir().filter(|h| h.is_dir()).unwrap_or_else(std::env::temp_dir)
}

/// Tells git who is committing, for one repository or for all of them. Without a name and an address, the repository
/// goes by the usual ones again.
pub fn set_identity(repo: Option<&Path>, name: &str, email: &str, everywhere: bool) -> Outcome<()> {
    let (name, email) = (name.trim(), email.trim());
    let scope = if everywhere { "--global" } else { "--local" };
    let config = || {
        let mut c: Command = git(repo.unwrap_or(&anywhere()));
        c.args(["config", scope]);
        c
    };
    let all = || {
        for (key, value) in [("user.name", name), ("user.email", email)] {
            if !name.is_empty() || !email.is_empty() {
                cli::done(config().args(["--replace-all", key, value]), None)?;
            } else if !everywhere && cli::run(config().args(["--get-all", key]), None)?.ok() {
                cli::done(config().args(["--unset-all", key]), None)?;
            }
        }
        Ok(())
    };
    let done = all();
    cli::forget_own();
    done
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn knows_folders_of_this_computer() {
        for url in ["/srv/a.git", "./a:b", "../a", "file:///srv/a", "FILE:///a", "a/b:c"] {
            assert!(is_local(url), "{url}");
        }
        for url in ["https://a.test/b", "git@a.test:b/c", "a.test:b", "ssh://a.test/b", " https://a.test/b"] {
            assert!(!is_local(url), "{url}");
        }
    }

    #[test]
    fn names_a_clone_after_its_address() {
        let name = |u| clone_name(u).unwrap_or_default();
        assert_eq!(name("https://git.example.com/harbour/lighthouse-map.git"), "lighthouse-map");
        assert_eq!(name("git@example.com:duck.git"), "duck");
        assert_eq!(name("ssh://git@example.com/a/b/"), "b");
        assert_eq!((name("hello"), name(""), name("https://example.com/..")), ("".into(), "".into(), "".into()));
    }

    #[test]
    fn progress_only_grows() {
        let steps = [
            "Cloning into 'x'...",
            "remote: Counting objects:  50% (1/2)",
            "Receiving objects:  10% (1/10)",
            "Receiving objects: 100% (10/10), done.",
            "Resolving deltas:  50% (1/2)",
            "Updating files: 100% (3/3)",
        ];
        let got: Vec<f64> = steps.iter().filter_map(|s| progress(s)).collect();
        assert!(got.len() == 5 && got.windows(2).all(|w| w[0] < w[1]), "{got:?}");
    }
}

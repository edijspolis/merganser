//! Cleaning up commits that nobody else has yet: another order, fewer of them, better messages.
//!
//! As long as every commit stays in its place, only the commits are written anew and no file is touched. For
//! anything else git's own rebase does the work, so that conflicts are settled like those of any other rebase.

use std::collections::HashSet;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look};
use super::commit::Made;
use super::fault::unreadable;
use super::ops::{self, Joined};
use super::repo::{doing, Repo};
use super::{stashes, Fault, FaultKind, Outcome};

/// Nobody goes through more than this by hand.
pub const MOST: usize = 100;

/// Tells our rebases from others. It is in the folder that git removes when a rebase ends.
pub(super) const SIGN: &str = "rebase-merge/merganser";

/// A commit that no server has.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Loose {
    pub id: ObjectId,
    pub message: String,
    pub author: String,
    pub email: String,
    pub time: i64,
    /// Another branch of yours has it, too.
    pub shared: bool,
}

/// A commit that comes out of it: these, oldest first, made into one.
#[derive(Clone, Debug)]
pub struct Step {
    pub ids: Vec<ObjectId>,
    /// What it says from now on. Otherwise it keeps the message of the first one.
    pub message: Option<String>,
}

/// The newest commits of this branch that aren't on any server, newest first, down to the first merge.
pub fn loose(repo: &Repo) -> Outcome<Vec<Loose>> {
    let lib = repo.gix()?;
    let head = repo.head(&lib)?;
    let (Some(branch), Some(id)) = (head.branch, head.id) else { return Ok(Vec::new()) };
    let mut c = look(&repo.root);
    c.args(["log", "-z", "--first-parent", "--no-show-signature", "--no-color", "--format=%H%x00%P%x00%an%x00%ae%x00%ct%x00%B"]);
    let out = cli::done(c.arg(format!("-{MOST}")).args([&id.to_string(), "--not", "--remotes"]), None)?.out;
    let own = cli::done(look(&repo.root).args(["rev-list", &id.to_string(), "--not", &format!("--exclude={branch}"), "--branches", "--remotes"]), None)?.text();
    let own: HashSet<&str> = own.lines().collect();
    let cut = lib.shallow_commits().ok().flatten();
    let fields: Vec<String> = out.split(|b| *b == 0).map(|f| f.to_str_lossy().into_owned()).collect();
    let (mut all, mut next) = (Vec::new(), id.to_string());
    for [hex, up, author, email, time, message] in fields.as_chunks::<6>().0 {
        let id = ObjectId::from_hex(hex.as_bytes()).map_err(unreadable)?;
        if *hex != next || up.contains(' ') || cut.as_ref().is_some_and(|c| c.contains(&id)) {
            break;
        }
        next.clone_from(up);
        let shared = !own.contains(hex.as_str());
        all.push(Loose { id, message: message.trim().into(), author: author.clone(), email: email.clone(), time: time.parse().unwrap_or(0), shared });
    }
    Ok(all)
}

/// Makes the commits of [`loose`] into these, oldest first. Those that aren't in any step go away.
pub fn tidy(repo: &Repo, head: ObjectId, steps: &[Step], stash_first: bool) -> Outcome<(Joined, Option<ObjectId>)> {
    repo.nothing_under_way()?;
    repo.expect_head(head).map_err(|_| moved_on())?;
    let old: Vec<ObjectId> = loose(repo)?.iter().rev().map(|c| c.id).collect();
    let wanted: Vec<ObjectId> = steps.iter().flat_map(|s| s.ids.iter().copied()).collect();
    if wanted.iter().any(|id| !old.contains(id)) || wanted.iter().collect::<HashSet<_>>().len() != wanted.len() {
        return Err(moved_on());
    }
    if wanted.is_empty() {
        return Err(Fault::other("At least one of these commits has to stay."));
    }
    if steps.iter().any(|s| s.ids.is_empty() || s.message.as_ref().is_some_and(|m| m.trim().is_empty())) {
        return Err(Fault::other("Every commit needs a message."));
    }
    // whatever is the same up to the first change stays the same
    let same = steps.iter().zip(&old).take_while(|(s, id)| s.ids == [**id] && s.message.is_none()).count();
    let (steps, rest) = (&steps[same..], &old[same..]);
    if rest.is_empty() {
        return Ok((Joined::Nothing, None));
    }
    let lib = repo.gix()?;
    let base = lib.find_commit(rest[0]).map_err(unreadable)?.parent_ids().next().map(|p| p.detach());
    if wanted == old {
        return Ok((in_place(repo, &lib, head, base, steps)?, None));
    }
    let stashed = if stash_first { ops::stash(repo, "Before cleaning up commits")? } else { None };
    let how = replay(repo, &lib, head, base, steps);
    if let (Some(id), Err(_) | Ok(Joined::Nothing)) = (stashed, &how) {
        stashes::bring_back(repo, id, false)?;
        return Ok((how?, None));
    }
    Ok((how?, stashed))
}

fn moved_on() -> Fault {
    Fault::new(FaultKind::Stale, "The branch has moved on in the meantime. Look at its commits again.")
}

/// Nothing changes places, so every new commit holds what the last of its old ones did.
fn in_place(repo: &Repo, lib: &gix::Repository, head: ObjectId, base: Option<ObjectId>, steps: &[Step]) -> Outcome<Joined> {
    let mut at = base;
    for s in steps {
        at = Some(write(repo, lib, s.ids[0], s.ids[s.ids.len() - 1], at, s.message.as_deref())?);
    }
    let id = at.ok_or_else(moved_on)?;
    cli::done(git(&repo.root).args(["update-ref", "-m", "clean up commits", "HEAD", &id.to_string(), &head.to_string()]), None).map_err(|f| Fault { detail: f.detail, ..moved_on() })?;
    Ok(Joined::Done(Made { id, before: Some(head) }))
}

/// Writes a new version of a commit, with the files of another one.
fn write(repo: &Repo, lib: &gix::Repository, of: ObjectId, files: ObjectId, up: Option<ObjectId>, message: Option<&str>) -> Outcome<ObjectId> {
    let commit = lib.find_commit(of).map_err(unreadable)?;
    let tree = lib.find_commit(files).map_err(unreadable)?.tree_id().map_err(unreadable)?;
    let who = commit.author().map_err(unreadable)?;
    let message = match message {
        Some(m) => m.trim().to_string(),
        None => super::commit::message(repo, of)?,
    };
    let mut c = git(&repo.root);
    c.arg("commit-tree").args(up.iter().flat_map(|up| ["-p".to_string(), up.to_string()]));
    c.args((lib.config_snapshot().boolean("commit.gpgSign") == Some(true)).then_some("-S")).args(["-F", "-", &tree.to_string()]);
    c.env("GIT_AUTHOR_NAME", who.name.to_str_lossy().as_ref()).env("GIT_AUTHOR_EMAIL", who.email.to_str_lossy().as_ref()).env("GIT_AUTHOR_DATE", format!("@{}", who.time));
    let ran = cli::done(&mut c, Some(format!("{message}\n").as_bytes()))?;
    ObjectId::from_hex(ran.text().as_bytes()).map_err(unreadable)
}

fn replay(repo: &Repo, lib: &gix::Repository, head: ObjectId, base: Option<ObjectId>, steps: &[Step]) -> Outcome<Joined> {
    let mut todo = String::new();
    for s in steps {
        // git copies a commit along with its message, so a new message goes into the original
        let first = match &s.message {
            Some(m) => {
                let up = lib.find_commit(s.ids[0]).map_err(unreadable)?.parent_ids().next().map(|p| p.detach());
                write(repo, lib, s.ids[0], s.ids[0], up, Some(m))?
            }
            None => s.ids[0],
        };
        todo += &format!("pick {first}\n");
        s.ids[1..].iter().for_each(|id| todo += &format!("fixup {id}\n"));
    }
    if todo.is_empty() {
        // only the newest ones go, and git takes an empty list for a change of mind
        todo += "noop\n";
    }
    let dir = ops::scratch(repo)?;
    let file = dir.0.join("todo");
    std::fs::write(&file, todo)?;
    let mut c = git(&repo.root);
    c.env("GIT_SEQUENCE_EDITOR", format!("cp '{}'", file.to_string_lossy().replace('\\', "/").replace('\'', r"'\''")));
    c.args(["-c", "rebase.updateRefs=false", "-c", "rebase.missingCommitsCheck=ignore"]);
    c.args(["rebase", "--interactive", "--quiet", "--no-autosquash", "--no-autostash", "--no-rebase-merges", "--empty=keep"]);
    c.arg(base.map_or("--root".into(), |b| b.to_string()));
    let ran = cli::run(&mut c, None)?;
    if !ran.ok() && doing(&repo.gix()?).is_some() {
        if !ops::unmerged(repo)? {
            // it stopped for another reason than a conflict, and nobody could go on from there
            cli::done(git(&repo.root).args(["rebase", "--abort"]), None)?;
            return Err(Fault::from_git(&ran.printed()));
        }
        std::fs::write(repo.git_dir.join(SIGN), "")?;
    }
    ops::joined(repo, Some(head), ran)
}

/// Goes on after a conflict. Git would drop lines with a # from the message, and leave out a commit that has nothing
/// in it any more, so that the next one is squashed into the wrong commit.
pub(super) fn carry_on(repo: &Repo) -> Outcome<cli::Ran> {
    let done = std::fs::read_to_string(repo.git_dir.join("rebase-merge/done")).unwrap_or_default();
    let last = done.lines().rfind(|l| !l.trim().is_empty()).unwrap_or_default();
    let mut c = git(&repo.root);
    c.args(["commit", "--quiet", "--no-verify", "--allow-empty"]);
    // what is squashed goes into the commit before, which has its message already
    c.args(if last.starts_with("fixup") { ["--amend", "--no-edit"] } else { ["-C", "REBASE_HEAD"] });
    cli::done(&mut c, None)?;
    cli::run(git(&repo.root).args(["rebase", "--continue"]), None)
}

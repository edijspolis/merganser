//! Changing what is in an older commit that nobody else has yet: splitting it, taking lines out, or adding to it.
//!
//! No file on disk is touched. The commits after it are written anew on top, and where their files differ now, git
//! merges them in an index of its own. When that would take a decision, nothing happens at all.

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look};
use super::commit::{self, Made, OwnIndex, Pick};
use super::diff::{self, ChangeKind};
use super::fault::unreadable;
use super::ops::{self, Joined};
use super::repo::Repo;
use super::tidy::{self, moved_on, Loose};
use super::{Fault, FaultKind, Outcome};

pub(super) fn tree_of(lib: &gix::Repository, id: ObjectId) -> Outcome<ObjectId> {
    Ok(lib.find_commit(id).map_err(unreadable)?.tree_id().map_err(unreadable)?.detach())
}

/// A commit without any before it is compared with nothing.
fn empty_tree(repo: &Repo) -> Outcome<ObjectId> {
    let ran = cli::done(git(&repo.root).args(["hash-object", "-t", "tree", "-w", "--stdin"]), Some(b""))?;
    ObjectId::from_hex(ran.text().as_bytes()).map_err(unreadable)
}

/// Where a commit is among those that can be changed, which come newest first.
fn place(repo: &Repo, head: ObjectId, id: ObjectId) -> Outcome<(Vec<Loose>, usize)> {
    repo.nothing_under_way()?;
    repo.expect_head(head).map_err(|_| moved_on())?;
    let all = tidy::loose(repo)?;
    let at = all.iter().position(|c| c.id == id).ok_or_else(|| Fault::other("This commit is on a server already, or part of a merge, so it stays as it is."))?;
    Ok((all, at))
}

/// Keeps some of the changes of a commit, and makes the others into a commit right after it. Without a message for that
/// one, they are left in the files on disk, uncommitted.
pub fn split(repo: &Repo, head: ObjectId, id: ObjectId, keep: &[Pick], message: &str, rest: Option<&str>) -> Outcome<Joined> {
    let (all, at) = place(repo, head, id)?;
    if message.trim().is_empty() || rest.is_some_and(|m| m.trim().is_empty()) {
        return Err(Fault::other("Every commit needs a message."));
    }
    let lib = repo.gix()?;
    let up = lib.find_commit(id).map_err(unreadable)?.parent_ids().next().map(|p| p.detach());
    let before = up.map_or_else(|| empty_tree(repo), |up| tree_of(&lib, up))?;
    let (whole, part) = (tree_of(&lib, id)?, part_of(repo, &lib, id, before, keep)?);
    if part == before {
        return Err(Fault::other("Nothing would be left in this commit. Keep something in it."));
    }
    if part == whole {
        return Err(Fault::other("Nothing is left out, so there is nothing to split off."));
    }
    let first = tidy::write(repo, &lib, id, part, up, Some(message))?;
    match rest {
        Some(rest) => {
            let second = tidy::write(repo, &lib, id, whole, Some(first), Some(rest))?;
            on_top(repo, &lib, head, &all[..at], (id, second), "")
        }
        None => on_top(repo, &lib, head, &all[..at], (id, first), " Split them off into a commit of their own instead."),
    }
}

/// Puts uncommitted changes into an older commit, gives it another message, or both.
pub fn amend(repo: &Repo, head: ObjectId, id: ObjectId, picks: &[Pick], message: &str) -> Outcome<Joined> {
    let (all, at) = place(repo, head, id)?;
    if message.trim().is_empty() {
        return Err(Fault::other("Every commit needs a message."));
    }
    let lib = repo.gix()?;
    let (now, old) = (tree_of(&lib, head)?, tree_of(&lib, id)?);
    let wanted = commit::tree_with(repo, &lib, picks)?;
    let hint = " Commit this on its own, then move it down with \"Clean up\". There you can settle such things.";
    let files = merge(repo, &lib, now, old, wanted)?.ok_or_else(|| Fault::new(FaultKind::Other, format!("The commits after this one changed the same lines, so it can't go in there directly.{hint}")))?;
    if files == old && message.trim() == all[at].message {
        return Ok(Joined::Nothing);
    }
    let up = lib.find_commit(id).map_err(unreadable)?.parent_ids().next().map(|p| p.detach());
    let new = tidy::write(repo, &lib, id, files, up, Some(message))?;
    on_top(repo, &lib, head, &all[..at], (id, new), hint)
}

/// Writes the commits after `old` anew on top of `new`, and moves the branch there.
fn on_top(repo: &Repo, lib: &gix::Repository, head: ObjectId, later: &[Loose], (mut old, mut new): (ObjectId, ObjectId), hint: &str) -> Outcome<Joined> {
    for c in later.iter().rev() {
        let title = c.message.lines().next().unwrap_or_default();
        let files = merge(repo, lib, tree_of(lib, old)?, tree_of(lib, new)?, tree_of(lib, c.id)?)?;
        let files = files.ok_or_else(|| Fault::other(format!("\"{title}\" changed the same lines later, so this would end in a conflict.{hint}")))?;
        (old, new) = (c.id, tidy::write(repo, lib, c.id, files, Some(new), None)?);
    }
    let made = Made { id: new, before: Some(head) };
    go(repo, lib, head, new, "change an older commit")?;
    Ok(Joined::Done(made))
}

/// Moves the branch from one commit to another and leaves the files on disk alone. What is staged follows only in files
/// that differ.
pub(super) fn go(repo: &Repo, lib: &gix::Repository, from: ObjectId, to: ObjectId, why: &str) -> Outcome<()> {
    let trees = [from, to].map(|id| tree_of(lib, id));
    let [a, b] = trees;
    let (a, b) = (a?, b?);
    cli::done(git(&repo.root).args(["update-ref", "-m", why, "HEAD", &to.to_string(), &from.to_string()]), None).map_err(|f| Fault { detail: f.detail, ..moved_on() })?;
    let differ = cli::done(look(&repo.root).args(["diff-tree", "-r", "-z", "--no-renames", "--name-only", &a.to_string(), &b.to_string()]), None)?.out;
    // without any paths, git would unstage everything
    if !differ.is_empty() {
        cli::done(git(&repo.root).args(["reset", "--quiet", "--pathspec-from-file=-", "--pathspec-file-nul"]), Some(&differ))?;
    }
    Ok(())
}

/// The files from before a commit with only some of its changes.
fn part_of(repo: &Repo, lib: &gix::Repository, id: ObjectId, before: ObjectId, picks: &[Pick]) -> Outcome<ObjectId> {
    let pairs = diff::pairs(lib, id)?;
    let trees = [before, tree_of(lib, id)?].map(|t| lib.find_tree(t).map_err(unreadable));
    let [old, new] = trees;
    let (old, new) = (old?, new?);
    let entry = |tree: &gix::Tree<'_>, path: &str| Ok::<_, Fault>(tree.lookup_entry_by_path(path).map_err(unreadable)?.map(|e| (format!("{:o}", e.mode().value()), e.object_id())));
    let blob = |id: Option<ObjectId>| id.map_or(Ok(Vec::new()), |id| lib.find_blob(id).map(|mut b| b.take_data()).map_err(unreadable));
    let odd = || Fault::new(FaultKind::Stale, "This commit looks different now. Look at it again.");
    let mut list = Vec::new();
    let mut put = |path: &str, entry: Option<(String, ObjectId)>| {
        let (mode, id) = entry.unwrap_or_else(|| ("0".into(), ObjectId::null(gix::hash::Kind::Sha1)));
        list.extend_from_slice(format!("{mode} {id}\t{path}\0").as_bytes());
    };
    for pick in picks {
        let pair = pairs.iter().find(|p| p.sum.path == pick.path).ok_or_else(odd)?;
        let from = pair.sum.old_path.as_deref().unwrap_or(&pick.path);
        let after = if pick.left_out.is_empty() {
            entry(&new, &pick.path)?
        } else {
            if pair.sum.kind == ChangeKind::Submodule {
                return Err(odd());
            }
            let was = blob(pair.old)?;
            let hunks = diff::compare(&was, &blob(pair.new)?);
            if diff::stamp(&hunks) != pick.stamp {
                return Err(odd());
            }
            let text = commit::blend(&was, &hunks, &pick.left_out.iter().copied().collect());
            // with a line of it left, a deleted file is still there
            let mode = entry(&new, &pick.path)?.or(entry(&old, from)?).ok_or_else(odd)?.0;
            Some((mode, lib.write_blob(&text).map_err(unreadable)?.detach()))
        };
        if from != pick.path {
            put(from, None);
        }
        put(&pick.path, after);
    }
    let index = OwnIndex::empty(repo);
    cli::done(index.git(repo).args(["read-tree", &before.to_string()]), None)?;
    cli::done(index.git(repo).args(["update-index", "-z", "--index-info"]), Some(&list))?;
    index.tree(repo)
}

/// Brings what `theirs` did to `base` into `ours`, all of them trees. Nothing comes back when someone has to decide.
pub(super) fn merge(repo: &Repo, lib: &gix::Repository, base: ObjectId, ours: ObjectId, theirs: ObjectId) -> Outcome<Option<ObjectId>> {
    if base == ours || ours == theirs {
        return Ok(Some(theirs));
    }
    if base == theirs {
        return Ok(Some(ours));
    }
    let index = OwnIndex::empty(repo);
    cli::done(index.git(repo).args(["read-tree", "-i", "-m", "--aggressive"]).args([base, ours, theirs].map(|t| t.to_string())), None)?;
    let open = cli::done(index.git(repo).args(["ls-files", "--unmerged", "-z"]), None)?.out;
    let mut sides: Vec<(String, [Option<(String, ObjectId)>; 3])> = Vec::new();
    for line in cli::fields(&open) {
        let text = line.to_str().map_err(unreadable)?;
        let (about, path) = text.split_once('\t').ok_or_else(|| Fault::other("Git listed its files in an unknown way."))?;
        let words: Vec<&str> = about.split(' ').collect();
        let [mode, id, stage] = words[..] else { return Err(Fault::other("Git listed its files in an unknown way.")) };
        if sides.last().is_none_or(|(p, _)| p != path) {
            sides.push((path.into(), [None, None, None]));
        }
        let stage = stage.parse::<usize>().unwrap_or(1).clamp(1, 3) - 1;
        sides.last_mut().expect("just added").1[stage] = Some((mode.into(), ObjectId::from_hex(id.as_bytes()).map_err(unreadable)?));
    }
    let mut list = Vec::new();
    for (path, stages) in &sides {
        let [Some(base), Some(ours), Some(theirs)] = stages else { return Ok(None) };
        if [base, ours, theirs].iter().any(|(mode, _)| !mode.starts_with("100")) {
            return Ok(None);
        }
        let dir = ops::scratch(repo)?;
        let names = ["ours", "base", "theirs"].map(|n| dir.0.join(n));
        for (name, (_, id)) in names.iter().zip([ours, base, theirs]) {
            std::fs::write(name, lib.find_blob(*id).map_err(unreadable)?.take_data())?;
        }
        let ran = cli::run(look(&repo.root).args(["merge-file", "-p", "-q"]).args(&names), None)?;
        if !ran.ok() {
            return Ok(None);
        }
        let id = lib.write_blob(&ran.out).map_err(unreadable)?.detach();
        let mode = if ours.0 == base.0 { &theirs.0 } else { &ours.0 };
        list.extend_from_slice(format!("{mode} {id}\t{path}\0").as_bytes());
    }
    if !list.is_empty() {
        cli::done(index.git(repo).args(["update-index", "-z", "--index-info"]), Some(&list))?;
    }
    index.tree(repo).map(Some)
}

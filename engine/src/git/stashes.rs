//! Changes put aside for later. Git numbers them anew whenever the list changes, so here they go by their id.

use std::collections::HashSet;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look};
use super::commit::{self, Pick};
use super::diff::{self, ChangeKind, FileDiff, FileSum, LineKind};
use super::fault::unreadable;
use super::ops::{self, Undo};
use super::repo::Repo;
use super::{branches, lines, rewrite, status, Fault, FaultKind, Outcome};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Stash {
    pub id: ObjectId,
    /// As git keeps it: `On main: Gust warnings`.
    pub raw: String,
    pub time: i64,
}

impl Stash {
    /// The branch it was made on, unless that was no branch.
    pub fn branch(&self) -> Option<&str> {
        let (on, _) = self.raw.split_once(": ")?;
        on.strip_prefix("On ").or(on.strip_prefix("WIP on ")).filter(|b| !b.starts_with('('))
    }

    /// Both of these.
    pub(super) fn told(&self) -> (Option<String>, String) {
        (self.branch().map(Into::into), self.name())
    }

    /// What it is called. Those without a name are told by the commit they were made on.
    pub fn name(&self) -> String {
        match self.raw.split_once(": ") {
            Some((on, rest)) if on.starts_with("WIP on ") => format!("Changes after \"{}\"", rest.split_once(' ').map_or(rest, |(_, title)| title)),
            Some((on, rest)) if on.starts_with("On ") => rest.into(),
            _ => self.raw.clone(),
        }
    }
}

/// The ids and names in git's own order, which its numbers follow.
fn numbered(repo: &Repo) -> Vec<(ObjectId, String)> {
    // each line: the one before, this one, who and when, a tab, and the name
    let log = std::fs::read(repo.common_dir.join("logs/refs/stash")).unwrap_or_default();
    let mut all: Vec<_> = log
        .lines()
        .filter_map(|line| {
            let (who, name) = line.split_once_str("\t").unwrap_or((line, b""));
            Some((ObjectId::from_hex(who.split_str(" ").nth(1)?).ok()?, name.to_str_lossy().into_owned()))
        })
        .collect();
    all.reverse();
    all
}

/// All stashes, newest first.
pub fn list(repo: &Repo, lib: &gix::Repository) -> Vec<Stash> {
    // what was cleared can leave the log behind
    if !matches!(lib.try_find_reference("refs/stash"), Ok(Some(_))) {
        return Vec::new();
    }
    let read = |(id, raw): (ObjectId, String)| Some(Stash { id, raw, time: lib.find_commit(id).ok()?.time().ok()?.seconds });
    let mut all: Vec<Stash> = numbered(repo).into_iter().filter_map(read).collect();
    all.sort_by_key(|s| std::cmp::Reverse(s.time));
    all
}

fn gone() -> Fault {
    Fault::other("That stash isn't there any more.")
}

/// What git calls a stash right now.
fn number(repo: &Repo, id: ObjectId) -> Outcome<String> {
    numbered(repo).iter().position(|(i, _)| *i == id).map(|n| format!("stash@{{{n}}}")).ok_or_else(gone)
}

/// The commit with the new files in it, which git keeps apart from the rest.
fn untracked(lib: &gix::Repository, id: ObjectId) -> Outcome<Option<ObjectId>> {
    Ok(lib.find_commit(id).map_err(|_| gone())?.parent_ids().nth(2).map(|p| p.detach()))
}

/// The files in a stash, new ones included.
pub fn files(lib: &gix::Repository, id: ObjectId) -> Outcome<Vec<FileSum>> {
    let extra = untracked(lib, id)?;
    let mut all = diff::detail(lib, None, id)?.files;
    if let Some(extra) = extra {
        let known: HashSet<String> = all.iter().map(|f| f.path.clone()).collect();
        all.extend(diff::detail(lib, None, extra)?.files.into_iter().filter(|f| !known.contains(&f.path)));
        all.sort_by(|a, b| a.path.cmp(&b.path));
    }
    Ok(all)
}

/// How many files are in a stash.
pub fn count(lib: &gix::Repository, id: ObjectId) -> Outcome<usize> {
    let mut all: HashSet<String> = diff::paths(lib, id)?.into_iter().collect();
    if let Some(extra) = untracked(lib, id)? {
        all.extend(diff::paths(lib, extra)?);
    }
    Ok(all.len())
}

/// What a stash does to one file.
pub fn in_stash(lib: &gix::Repository, id: ObjectId, path: &str, all: bool, loose: bool) -> Outcome<FileDiff> {
    match untracked(lib, id)? {
        Some(extra) if !diff::paths(lib, id)?.iter().any(|p| p == path) => diff::in_commit(lib, extra, path, all, loose),
        _ => diff::in_commit(lib, id, path, all, loose),
    }
}

/// The same file before and after, as it is in the store.
pub fn versions(lib: &gix::Repository, id: ObjectId, path: &str) -> Outcome<diff::Versions> {
    match untracked(lib, id)? {
        Some(extra) if !diff::paths(lib, id)?.iter().any(|p| p == path) => diff::versions(lib, extra, path),
        _ => diff::versions(lib, id, path),
    }
}

/// Brings a stash back, and takes it off the list unless you want to keep it there.
/// Checks first that it fits, because git leaves a mess behind when it doesn't.
/// The way to undo it only comes back when no other changes were around, as they'd be mixed up now.
pub fn bring_back(repo: &Repo, id: ObjectId, keep: bool) -> Outcome<Option<Undo>> {
    repo.nothing_under_way()?;
    let name = numbered(repo).into_iter().find(|(i, _)| *i == id).ok_or_else(gone)?.1;
    fits(repo, id)?;
    let clean = cli::done(look(&repo.root).args(["status", "--porcelain"]), None)?.out.is_empty();
    cli::done(git(&repo.root).args(["stash", "apply", "--quiet"]).arg(id.to_string()), None)?;
    if keep {
        return Ok(None);
    }
    drop_one(repo, id)?;
    let name = Stash { id, raw: name, time: 0 }.name();
    Ok(clean.then_some(Undo::Stow(name)))
}

/// Whether a stash can come back without any conflict.
pub(super) fn fits(repo: &Repo, id: ObjectId) -> Outcome<()> {
    let lib = repo.gix()?;
    let tree = |id: ObjectId| lib.find_commit(id).map_err(unreadable)?.tree().map_err(unreadable);
    let base = lib.find_commit(id).map_err(|_| gone())?.parent_ids().next().ok_or_else(gone)?.detach();
    let head = repo.head(&lib)?.id.ok_or_else(|| Fault::other("This works from the first commit on. Make that one first."))?;
    let (base, now, kept) = (tree(base)?, tree(head)?, tree(id)?);
    let at = |tree: &gix::Tree<'_>, path: &str| Ok::<_, Fault>(tree.lookup_entry_by_path(path).map_err(unreadable)?.map(|e| e.object_id()));
    let blob = |id: ObjectId| Ok::<_, Fault>(lib.find_blob(id).map_err(unreadable)?.take_data());
    let stale = |path: &str| Fault::new(FaultKind::Stale, format!("The stash no longer fits here, because {path} has changed since."));

    let names = |args: &[&str]| -> Outcome<Vec<String>> {
        let ran = cli::done(look(&repo.root).args(args), None)?;
        Ok(ran.out.split(|b| *b == 0).filter(|p| !p.is_empty()).map(|p| p.to_str_lossy().into_owned()).collect())
    };
    let stash = id.to_string();
    let touched = names(&["diff", "--name-only", "--no-renames", "-z", &format!("{stash}^1"), &stash])?;
    // git itself only looks out for changes that aren't staged
    let staged: HashSet<String> = names(&["diff", "--cached", "--name-only", "--no-renames", "-z"])?.into_iter().collect();
    if let Some(path) = touched.iter().find(|p| staged.contains(*p)) {
        return Err(Fault::new(FaultKind::LocalChanges, format!("Your changes to {path} are in the way. Commit or stash them first.")));
    }
    for path in &touched {
        let (base, now, kept) = (at(&base, path)?, at(&now, path)?, at(&kept, path)?);
        if base == now || now == kept {
            continue;
        }
        let (Some(base), Some(now), Some(kept)) = (base, now, kept) else { return Err(stale(path)) };
        let dir = ops::scratch(repo)?;
        let mut files = Vec::new();
        for (name, id) in [("now", now), ("base", base), ("kept", kept)] {
            let file = dir.0.join(name);
            std::fs::write(&file, blob(id).map_err(|_| stale(path))?)?;
            files.push(file);
        }
        if !cli::run(look(&repo.root).args(["merge-file", "-p", "-q"]).args(&files), None)?.ok() {
            return Err(stale(path));
        }
    }
    // git only finds out about these when the rest is back already
    for path in untracked(&lib, id)?.map_or(Ok(Vec::new()), |extra| diff::paths(&lib, extra))? {
        if at(&now, &path)?.is_some() {
            return Err(stale(&path));
        }
        if repo.root.join(&path).symlink_metadata().is_ok() {
            return Err(Fault::other(format!("There is a file called {path} here already, and the stash has one, too. Move yours away first.")));
        }
    }
    Ok(())
}

/// Puts only some of the uncommitted changes aside, down to single lines. The others stay where they are.
pub fn some(repo: &Repo, picks: &[Pick], message: &str) -> Outcome<Undo> {
    repo.nothing_under_way()?;
    let lib = repo.gix()?;
    let head = repo.head(&lib)?;
    let up = head.id.ok_or_else(|| Fault::other("This works from the first commit on. Make that one first."))?;
    let moved_on = |path: &str| Fault::new(FaultKind::Stale, format!("{path} changed in the meantime. Look at it again first."));
    let changes = status::read(repo)?.changes;
    let (mut old, mut new, mut lines) = (Vec::new(), Vec::new(), Vec::new());
    for pick in picks {
        let sum = &changes.iter().find(|c| c.sum.path == pick.path).ok_or_else(|| moved_on(&pick.path))?.sum;
        match sum.kind {
            ChangeKind::Submodule => return Err(Fault::other(format!("{} is a repository of its own, so it can't be stashed here.", sum.path))),
            ChangeKind::New if !pick.left_out.is_empty() => return Err(Fault::other(format!("{} is new, so it can only be stashed as a whole.", sum.path))),
            ChangeKind::New => new.push(pick.clone()),
            _ => old.push(pick.clone()),
        }
        if !pick.left_out.is_empty() {
            let changed = status::seen(repo, sum)?.hunks.iter().flat_map(|h| &h.lines).filter(|l| l.kind != LineKind::Same).count() as u32;
            lines.push((sum.clone(), (0..changed).filter(|n| !pick.left_out.contains(n)).collect::<Vec<_>>(), pick.stamp));
        }
    }
    if old.is_empty() && new.is_empty() {
        return Err(Fault::other("Nothing is ticked, so there is nothing to stash."));
    }
    // the same shape that git gives a stash: the changes, on top of the last commit and what was staged, which is
    // nothing here, and the new files apart
    let here = head.branch.unwrap_or_else(|| "(no branch)".into());
    let title = cli::done(look(&repo.root).args(["log", "-1", "--no-show-signature", "--format=%h %s"]), None)?.text();
    let raw = format!("On {here}: {}", message.split_whitespace().collect::<Vec<_>>().join(" "));
    let write = |tree: ObjectId, ups: &[ObjectId], text: &str| -> Outcome<ObjectId> {
        let mut c = git(&repo.root);
        c.args(["commit-tree", "-F", "-"]).args(ups.iter().flat_map(|up| ["-p".into(), up.to_string()])).arg(tree.to_string());
        ObjectId::from_hex(cli::done(&mut c, Some(text.as_bytes()))?.text().as_bytes()).map_err(unreadable)
    };
    let staged = write(rewrite::tree_of(&lib, up)?, &[up], &format!("index on {here}: {title}\n"))?;
    let mut ups = vec![up, staged];
    if !new.is_empty() {
        ups.push(write(commit::only(repo, &new)?, &[], &format!("untracked files on {here}: {title}\n"))?);
    }
    let id = write(commit::tree_with(repo, &lib, &old)?, &ups, &format!("{raw}\n"))?;

    // the lines go first, as those are the ones that git may not let go
    let mut back = Vec::new();
    let mut take = || -> Outcome<()> {
        for (sum, lines, stamp) in &lines {
            back.push(lines::discard(repo, sum, lines, *stamp)?);
        }
        let whole: Vec<String> = picks.iter().filter(|p| p.left_out.is_empty()).filter_map(|p| changes.iter().find(|c| c.sum.path == p.path)).flat_map(|c| c.sum.old_path.iter().chain([&c.sum.path])).cloned().collect();
        if !whole.is_empty() {
            back.extend(ops::discard(repo, &whole)?);
        }
        put_back(repo, &[(id, raw.clone())])
    };
    if let Err(fault) = take() {
        for step in back.iter().rev() {
            ops::undo(repo, step, &cli::Stop::default())?;
        }
        return Err(fault);
    }
    back.push(Undo::Unstow(id));
    Ok(Undo::All(back))
}

fn drop_one(repo: &Repo, id: ObjectId) -> Outcome<()> {
    cli::done(git(&repo.root).args(["stash", "drop", "--quiet", &number(repo, id)?]), None)?;
    Ok(())
}

/// Takes stashes off the list. Git still has them for some weeks, so undo can put them back.
pub fn delete(repo: &Repo, ids: &[ObjectId]) -> Outcome<Undo> {
    let known = numbered(repo);
    let mut gone_now = Vec::new();
    for id in ids {
        // someone else may have been faster
        let Some((_, raw)) = known.iter().find(|(i, _)| i == id) else { continue };
        match drop_one(repo, *id) {
            Ok(()) => gone_now.push((*id, raw.clone())),
            Err(fault) if gone_now.is_empty() => return Err(fault),
            Err(_) => break,
        }
    }
    if gone_now.is_empty() {
        return Err(gone());
    }
    Ok(Undo::Stashes(gone_now))
}

/// Puts deleted stashes back on the list, the last one first.
pub fn put_back(repo: &Repo, all: &[(ObjectId, String)]) -> Outcome<()> {
    for (id, raw) in all.iter().rev() {
        cli::done(git(&repo.root).args(["stash", "store", "--quiet", "-m", raw]).arg(id.to_string()), None)?;
    }
    Ok(())
}

/// Opens a stash on a branch of its own, at the commit where it was made. That always fits.
pub fn branch(repo: &Repo, id: ObjectId, name: &str) -> Outcome<()> {
    repo.nothing_under_way()?;
    let name = name.trim();
    branches::check_name(repo, name)?;
    cli::done(git(&repo.root).args(["stash", "branch", name, &number(repo, id)?]), None).map_err(|f| {
        if f.detail.contains("already exists") && f.detail.contains("branch named") {
            Fault::other(format!("There is already a branch called {name}."))
        } else {
            f
        }
    })?;
    Ok(())
}

//! Takes single changed lines of a file back, on disk and in what is staged.

use std::collections::HashSet;

use gix::ObjectId;

use super::cli::{self, git, look};
use super::commit::{self, Pick};
use super::diff::{self, ChangeKind, FileSum, Hunk, LineKind, RawLine};
use super::fault::unreadable;
use super::ops::Undo;
use super::repo::Repo;
use super::{status, Fault, FaultKind, Outcome};

/// What git has staged for a file: its mode and content.
pub type Staged = (String, ObjectId);

/// A file before and after lines were taken out of it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Edit {
    pub path: String,
    pub before: ObjectId,
    pub after: ObjectId,
    /// The same for what is staged, if that had to change as well.
    pub staged: Option<(Staged, Staged)>,
}

/// Throws some of the changed lines of a file away. They are counted from 0 in the diff with this stamp.
/// The file as it was stays in git's store, so undo can find it until git cleans up, weeks later.
pub fn discard(repo: &Repo, sum: &FileSum, lines: &[u32], stamp: u64) -> Outcome<Undo> {
    repo.nothing_under_way()?;
    let moved_on = || Fault::new(FaultKind::Stale, format!("{} changed in the meantime. Look at it again first.", sum.path));
    let file = repo.root.join(&sum.path);
    if !matches!(sum.kind, ChangeKind::New | ChangeKind::Edited | ChangeKind::Renamed) || file.symlink_metadata()?.is_symlink() {
        return Err(Fault::other("Single lines of this file can't be thrown away, only all of its changes."));
    }
    let change = status::read_some(repo, &[&sum.path])?.changes.into_iter().find(|c| c.sum.path == sum.path).ok_or_else(moved_on)?;
    let seen = status::seen(repo, &change.sum)?;
    let changed = seen.hunks.iter().flat_map(|h| &h.lines).filter(|l| l.kind != LineKind::Same).count() as u32;
    if diff::stamp(&seen.hunks) != stamp || lines.iter().any(|n| *n >= changed) {
        return Err(moved_on());
    }
    let disk = seen.new.ok_or_else(moved_on)?;
    let gone: HashSet<u32> = lines.iter().copied().collect();
    let text = without(&disk, &seen.hunks, &gone).ok_or_else(|| Fault::other("Git stores this file in another form than it has here, so only all of its changes can be thrown away."))?;

    let lib = repo.gix()?;
    let keep = |bytes: &[u8]| lib.write_blob(bytes).map(|id| id.detach()).map_err(unreadable);
    let (before, after) = (keep(&disk)?, keep(&text)?);
    // what was staged of these lines would still go into a commit made elsewhere
    let staged = match staged(repo, &sum.path)?.filter(|_| change.staged) {
        Some(old) => {
            let left_out: HashSet<u32> = change.left_out.iter().copied().chain(gone).collect();
            let pick = Pick { path: sum.path.clone(), left_out: left_out.into_iter().collect(), stamp };
            let (_, id) = commit::part_of(repo, &lib, &change, &pick)?;
            Some((old.clone(), (old.0, id)))
        }
        None => None,
    };
    // someone may have saved the file while we were at it
    if status::content(&file)?.as_ref() != Some(&disk) {
        return Err(moved_on());
    }
    std::fs::write(&file, &text)?;
    if let Some((_, new)) = &staged {
        stage(repo, &sum.path, new)?;
    }
    Ok(Undo::Lines(Edit { path: sum.path.clone(), before, after, staged }))
}

/// Puts the lines back, unless the file has changed since.
pub fn put_back(repo: &Repo, edit: &Edit) -> Outcome<()> {
    let lib = repo.gix()?;
    let file = repo.root.join(&edit.path);
    let read = |id: ObjectId| lib.find_blob(id).map(|mut b| b.take_data()).map_err(unreadable);
    let link = file.symlink_metadata().map_or(true, |m| m.is_symlink());
    if link || status::content(&file)? != Some(read(edit.after)?) {
        return Err(Fault::new(FaultKind::Stale, format!("{} has changed since, so this can't be undone here any more.", edit.path)));
    }
    std::fs::write(&file, read(edit.before)?)?;
    if let Some((old, new)) = &edit.staged {
        if staged(repo, &edit.path)?.as_ref() == Some(new) {
            stage(repo, &edit.path, old)?;
        }
    }
    Ok(())
}

pub(super) fn staged(repo: &Repo, path: &str) -> Outcome<Option<Staged>> {
    let ran = cli::done(look(&repo.root).args(["--literal-pathspecs", "ls-files", "--stage", "-z", "--", path]), None)?;
    let text = ran.text();
    let mut parts = text.split(['\0', '\t']).next().unwrap_or_default().split(' ');
    Ok(parts.next().map(String::from).zip(parts.next().and_then(|id| ObjectId::from_hex(id.as_bytes()).ok())))
}

fn stage(repo: &Repo, path: &str, (mode, id): &Staged) -> Outcome<()> {
    cli::done(git(&repo.root).args(["update-index", "-z", "--index-info"]), Some(format!("{mode} {id}\t{path}\0").as_bytes()))?;
    Ok(())
}

/// A file on disk without some of its changes. Nothing when the lines on disk aren't those of the diff,
/// other than in how they end.
fn without(disk: &[u8], hunks: &[Hunk], gone: &HashSet<u32>) -> Option<Vec<u8>> {
    let there: Vec<&[u8]> = disk.split_inclusive(|b| *b == b'\n').map(|l| l.strip_suffix(b"\n").unwrap_or(l)).collect();
    // git may keep lines without the carriage return they have here
    let (mut crlf, mut plain) = (0, 0);
    for h in hunks {
        let own = h.lines.iter().filter(|l| l.kind != LineKind::Removed);
        for (n, l) in own.enumerate() {
            let real = *there.get((h.new_start as usize + n).checked_sub(1)?)?;
            if real == l.text {
                plain += (!l.unfinished) as u32;
            } else if real.strip_suffix(b"\r") == Some(&l.text) {
                crlf += 1;
            } else {
                return None;
            }
        }
    }
    // the same change seen from the other side: what was removed gets added
    let back: Vec<Hunk> = hunks
        .iter()
        .map(|h| Hunk {
            old_start: h.new_start,
            new_start: h.old_start,
            inside: String::new(),
            lines: h
                .lines
                .iter()
                .map(|l| match l.kind {
                    LineKind::Removed => {
                        let mut text = l.text.clone();
                        if crlf > plain && !l.unfinished {
                            text.push(b'\r');
                        }
                        RawLine { kind: LineKind::Added, text, unfinished: l.unfinished }
                    }
                    LineKind::Added => RawLine { kind: LineKind::Removed, ..l.clone() },
                    _ => l.clone(),
                })
                .collect(),
        })
        .collect();
    let changed = hunks.iter().flat_map(|h| &h.lines).filter(|l| l.kind != LineKind::Same).count() as u32;
    Some(commit::blend(disk, &back, &(0..changed).filter(|n| !gone.contains(n)).collect()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::git::diff::compare;

    #[test]
    fn taking_all_back_gives_the_old_text() {
        let mut seed = 11u32;
        let mut next = |n: u32| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed >> 16) % n
        };
        for _ in 0..4000 {
            let mut text = || {
                let mut t: String = (0..next(12)).map(|_| ["a\n", "b\n", "c\n", "\n"][next(4) as usize]).collect();
                if next(3) == 0 {
                    t.pop();
                }
                t
            };
            let (old, new) = (text(), text());
            let hunks = compare(old.as_bytes(), new.as_bytes());
            let changed = hunks.iter().flat_map(|h| &h.lines).filter(|l| l.kind != LineKind::Same).count() as u32;
            let taken = |gone: HashSet<u32>| String::from_utf8(without(new.as_bytes(), &hunks, &gone).unwrap()).unwrap();
            assert_eq!(taken((0..changed).collect()), old, "from {new:?}");
            assert_eq!(taken(HashSet::new()), new, "of {old:?}");
        }
    }
}

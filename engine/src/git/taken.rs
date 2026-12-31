//! Branches whose work came into another one without git knowing: as one commit (a squash merge), or commit by commit
//! (a rebase, as GitHub does it). Their own commits aren't there, but others with the same changes are.

use std::collections::hash_map::DefaultHasher;
use std::collections::{HashMap, HashSet};
use std::hash::{Hash, Hasher};

use gix::bstr::{BString, ByteSlice};
use gix::object::tree::EntryMode;
use gix::ObjectId;

use super::diff::{self, Hunk, HUGE};
use super::graph::{Bits, MISSING};
use super::history::{self, History};
use super::Outcome;

/// Branches with more commits or files than this aren't looked into.
const MOST_COMMITS: usize = 1000;
const MOST_FILES: usize = 3000;
/// So many commits that changed the same files are compared with one change, the oldest first.
const MOST_ALIKE: usize = 2000;
/// Clocks differ, so a commit that took over the work may look this much older, in seconds.
const CLOCKS: i64 = 24 * 60 * 60;

/// The newest commits of branches that have nothing any more that isn't also in the main branch, or in the one you're on.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Taken {
    pub main: Vec<ObjectId>,
    pub here: Vec<ObjectId>,
}

/// Looks at the branches that end at these rows. This never asks a server for anything.
pub fn find(history: &History, tips: &[u32], main: Option<u32>) -> Outcome<Taken> {
    let mut h = DefaultHasher::new();
    let ids = |rows: &[u32]| rows.iter().map(|r| history.graph.ids[*r as usize]).collect::<Vec<_>>();
    (ids(tips), main.map(|m| ids(&[m])), history.head_row.map(|m| ids(&[m])), history.graph.len()).hash(&mut h);
    let key = h.finish();
    if let Some(known) = history.taken(key) {
        return Ok(known);
    }
    let into = |target: Option<u32>| -> Outcome<Vec<ObjectId>> { Ok(target.map(|t| into(history, tips, t)).transpose()?.map_or_else(Vec::new, |rows| ids(&rows))) };
    let main_ids = into(main)?;
    let found = Taken { here: if history.head_row == main { main_ids.clone() } else { into(history.head_row)? }, main: main_ids };
    history.keep_taken(key, found.clone());
    Ok(found)
}

/// A side of a file: what it is, and its content.
type OneSide = Option<(EntryMode, ObjectId)>;

/// What a step from one state of all files to another changed.
struct WholeStep {
    files: Vec<(BString, OneSide, OneSide)>,
    /// The changed lines, once someone asked.
    hunks: Vec<Option<Option<Vec<Hunk>>>>,
}

impl WholeStep {
    fn between(repo: &gix::Repository, before: ObjectId, after: ObjectId, names: impl IntoIterator<Item = BString>) -> Option<WholeStep> {
        let (before, after) = (repo.find_tree(before).ok()?, repo.find_tree(after).ok()?);
        let side = |tree: &gix::Tree, name: &BString| -> Option<OneSide> { Some(tree.lookup_entry(name.split_str("/")).ok()?.map(|e| (e.mode(), e.object_id()))) };
        let mut files = names.into_iter().map(|n| Some((n.clone(), side(&before, &n)?, side(&after, &n)?))).collect::<Option<Vec<_>>>()?;
        files.sort_unstable_by(|a, b| a.0.cmp(&b.0));
        let hunks = files.iter().map(|_| None).collect();
        Some(WholeStep { files, hunks })
    }

    /// Whether another step did just the same. Lines may have moved, but what is around them has to be the same, too.
    fn same(&mut self, repo: &gix::Repository, other: &mut WholeStep) -> bool {
        let kind = |s: &OneSide| s.map(|s| s.0);
        let like = self.files.len() == other.files.len()
            && self.files.iter().zip(&other.files).all(|(a, b)| a.0 == b.0 && kind(&a.1) == kind(&b.1) && kind(&a.2) == kind(&b.2) && ((a.1, a.2) == (b.1, b.2) || a.1.is_some() && a.2.is_some()));
        like && (0..self.files.len()).all(|i| {
            let (a, b) = (&self.files[i], &other.files[i]);
            if (a.1, a.2) == (b.1, b.2) {
                return true;
            }
            let (Some(a), Some(b)) = (self.lines(repo, i), other.lines(repo, i)) else { return false };
            a.len() == b.len() && a.iter().zip(b).all(|(a, b)| a.lines == b.lines)
        })
    }

    /// The changed lines of a file, if it is one with lines and is on this computer.
    fn lines(&mut self, repo: &gix::Repository, i: usize) -> Option<&[Hunk]> {
        let file = &self.files[i];
        self.hunks[i]
            .get_or_insert_with(|| {
                let text = |side: &OneSide| {
                    let (mode, id) = (*side)?;
                    let small = mode.is_blob() && repo.find_header(id).ok()?.size() <= HUGE as u64;
                    let blob = small.then(|| repo.find_object(id).ok()).flatten()?;
                    (!diff::is_binary(&blob.data)).then(|| blob.data.clone())
                };
                Some(diff::compare(&text(&file.1)?, &text(&file.2)?))
            })
            .as_deref()
    }
}

/// Which of these rows have everything in the branch that ends at `target`, although they aren't part of it.
fn into(history: &History, tips: &[u32], target: u32) -> Outcome<Vec<u32>> {
    let Some(repo) = history.reader() else { return Ok(Vec::new()) };
    let g = &history.graph;
    let done = g.reach([target]);
    let tips: Vec<u32> = tips.iter().copied().collect::<HashSet<_>>().into_iter().filter(|r| !done.get(*r)).collect();
    let Some(oldest) = tips.iter().map(|r| g.times[*r as usize]).min() else { return Ok(Vec::new()) };

    // every commit that may have taken something over, by the files it changed
    let later: Vec<u32> = (0..g.len() as u32).filter(|r| done.get(*r) && g.parents(*r).len() == 1 && g.times[*r as usize] >= oldest - CLOCKS).collect();
    let mut by_files: HashMap<Box<[u32]>, Vec<u32>> = HashMap::new();
    for (row, files) in later.iter().zip(history.files_of(&later)).rev() {
        if let Some(files) = files.filter(|f| !f.is_empty()) {
            by_files.entry(files).or_default().push(*row);
        }
    }
    if by_files.is_empty() {
        return Ok(Vec::new());
    }

    let tree = |row: u32| Some(repo.find_commit(g.ids[row as usize]).ok()?.tree_id().ok()?.detach());
    let mut steps: HashMap<u32, Option<WholeStep>> = HashMap::new();
    let mut someone_did = |step: &mut WholeStep, files: &[u32], since: i64, before: &Bits| {
        let alike = by_files.get(files).into_iter().flatten().filter(|r| g.times[**r as usize] >= since && !before.get(**r)).take(MOST_ALIKE);
        alike.into_iter().any(|row| {
            let other = steps.entry(*row).or_insert_with(|| WholeStep::between(&repo, tree(g.parents(*row)[0])?, tree(*row)?, step.files.iter().map(|f| f.0.clone())));
            other.as_mut().is_some_and(|o| step.same(&repo, o))
        })
    };

    let mut found = Vec::new();
    for tip in tips {
        let own = g.beyond(tip, &done);
        let from: HashSet<u32> = own.iter().flat_map(|r| g.parents(*r)).copied().filter(|p| !own.contains(p)).collect();
        // where it began, or the last time the other branch was merged into it
        let mut starts: Vec<u32> = from.iter().copied().collect();
        starts.sort_unstable();
        let Some(base) = starts.first().copied().filter(|_| own.len() <= MOST_COMMITS && !from.contains(&MISSING)) else { continue };
        let before = g.reach([base]);
        if !starts.iter().all(|s| before.get(*s)) {
            continue;
        }
        let since = g.times[tip as usize] - CLOCKS;
        let Some((old, new)) = tree(base).zip(tree(tip)) else { continue };
        // the other branch came back into it after it was taken over, and since then they are the same
        if old == new && own.iter().any(|r| g.parents(*r).len() > 1) {
            found.push(tip);
            continue;
        }
        let as_one = || -> Option<(WholeStep, Box<[u32]>)> {
            let names = history::between(&repo, old, new).filter(|n| !n.is_empty() && n.len() <= MOST_FILES)?;
            let numbers = history.numbers(&names)?;
            Some((WholeStep::between(&repo, old, new, names)?, numbers))
        };
        if as_one().is_some_and(|(mut step, files)| someone_did(&mut step, &files, since, &before)) {
            found.push(tip);
            continue;
        }
        // one by one, when nothing else was merged into it
        let mut rows: Vec<u32> = own.into_iter().collect();
        rows.sort_unstable();
        if rows.len() < 2 || rows.iter().any(|r| g.parents(*r).len() != 1) {
            continue;
        }
        let files = history.files_of(&rows);
        let mut any = false;
        let all = rows.iter().zip(files).all(|(row, files)| {
            let Some(files) = files else { return false };
            if files.is_empty() {
                return true;
            }
            any = true;
            let step = || WholeStep::between(&repo, tree(g.parents(*row)[0])?, tree(*row)?, history.names(&files));
            by_files.contains_key(&files) && step().is_some_and(|mut s| someone_did(&mut s, &files, since, &before))
        });
        if all && any {
            found.push(tip);
        }
    }
    found.sort_unstable();
    Ok(found)
}

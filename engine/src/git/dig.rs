//! Finds the commits that added or removed a piece of text.

use std::collections::HashMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Mutex;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::Stop;
use super::diff::{self, ChangeKind};
use super::fault::unreadable;
use super::repo::Repo;
use super::{Fault, FaultKind, Outcome};

/// A commit after which the text is there more or less often than before.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Find {
    pub id: ObjectId,
    pub title: String,
    pub author: String,
    pub email: String,
    pub time: i64,
    pub places: Vec<Place>,
}

/// How often the text was in a file before and after the commit.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Place {
    pub path: String,
    pub before: u32,
    pub after: u32,
}

/// What to look for.
struct Needle {
    text: Vec<u8>,
    exact: bool,
}

impl Needle {
    fn new(text: &str, exact: bool) -> Needle {
        Needle { text: if exact { text.into() } else { text.to_lowercase().into_bytes() }, exact }
    }

    fn count(&self, bytes: &[u8]) -> u32 {
        let times = |b: &[u8]| b.find_iter(&self.text).count() as u32;
        if self.exact {
            times(bytes)
        } else if self.text.is_ascii() {
            times(&bytes.to_ascii_lowercase())
        } else {
            times(bytes.to_str_lossy().to_lowercase().as_bytes())
        }
    }
}

/// Commits are handed out in stretches, as the new version of a file in one of them is often the old one in the next.
const STRETCH: usize = 16;

/// Looks through these commits, and tells about those that added or removed the text, in the same order. A file that
/// only moved doesn't count, and like in git, neither does a merge.
pub fn dig(repo: &Repo, ids: &[ObjectId], text: &str, exact: bool, stop: &Stop) -> Outcome<Vec<Find>> {
    let needle = Needle::new(text, exact);
    if needle.text.is_empty() {
        return Ok(Vec::new());
    }
    let shared = repo.gix()?.into_sync();
    let (next, out) = (AtomicUsize::new(0), Mutex::new(Vec::new()));
    let work = || -> Outcome<()> {
        let mut lib = shared.to_thread_local();
        lib.object_cache_size(8 * 1024 * 1024);
        let mut known = HashMap::new();
        loop {
            let from = next.fetch_add(STRETCH, Ordering::Relaxed);
            for at in from..(from + STRETCH).min(ids.len()) {
                if stop.asked() {
                    return Err(Fault::new(FaultKind::Stopped, "Stopped."));
                }
                if let Some(find) = one(&lib, ids[at], &needle, &mut known)? {
                    out.lock().unwrap_or_else(|e| e.into_inner()).push((at, find));
                }
            }
            if from + STRETCH >= ids.len() {
                return Ok(());
            }
        }
    };
    let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(8).min(ids.len().div_ceil(STRETCH));
    std::thread::scope(|s| {
        let all: Vec<_> = (0..threads).map(|_| s.spawn(work)).collect();
        all.into_iter().try_for_each(|t| t.join().unwrap_or_else(|_| Err(Fault::other("The search broke off."))))
    })?;
    let mut out = out.into_inner().unwrap_or_else(|e| e.into_inner());
    out.sort_by_key(|(at, _)| *at);
    Ok(out.into_iter().map(|(_, f)| f).collect())
}

fn one(lib: &gix::Repository, id: ObjectId, needle: &Needle, known: &mut HashMap<ObjectId, u32>) -> Outcome<Option<Find>> {
    let commit = lib.find_commit(id).map_err(unreadable)?;
    if commit.parent_ids().count() > 1 {
        return Ok(None);
    }
    let mut count = |id: Option<ObjectId>| -> Outcome<u32> {
        let Some(id) = id else { return Ok(0) };
        if let Some(n) = known.get(&id) {
            return Ok(*n);
        }
        // nobody looks for words in something this large, and reading it would hold up the rest
        let n = if lib.find_header(id).map_err(unreadable)?.size() > diff::HUGE as u64 { 0 } else { needle.count(&lib.find_blob(id).map_err(unreadable)?.data) };
        if known.len() > 20_000 {
            known.clear();
        }
        known.insert(id, n);
        Ok(n)
    };
    let mut places = Vec::new();
    for pair in diff::pairs(lib, id)? {
        if pair.sum.kind == ChangeKind::Submodule || pair.old == pair.new {
            continue;
        }
        let (before, after) = (count(pair.old)?, count(pair.new)?);
        if before != after {
            places.push(Place { path: pair.sum.path, before, after });
        }
    }
    if places.is_empty() {
        return Ok(None);
    }
    let (message, author) = (commit.message().map_err(unreadable)?, commit.author().map_err(unreadable)?);
    Ok(Some(Find {
        id,
        title: message.summary().to_str_lossy().trim().to_string(),
        author: author.name.trim().to_str_lossy().into_owned(),
        email: author.email.trim().to_str_lossy().into_owned(),
        time: commit.time().map(|t| t.seconds).unwrap_or_default(),
        places,
    }))
}

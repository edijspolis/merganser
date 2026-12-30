//! A finished look at history. It never changes; a newer look replaces it.

use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

use gix::bstr::{BStr, BString, ByteSlice};
use gix::objs::TreeRefIter;
use gix::ObjectId;
use serde::{Deserialize, Serialize};

use super::fault::unreadable;
use super::graph::{Bits, Graph};
use super::signs::{self, SignKind};
use super::{Fault, FaultKind, Outcome};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum MarkKind {
    Local,
    Remote,
    Tag,
}

/// A name that points at a commit.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Mark {
    pub name: String,
    pub kind: MarkKind,
    pub color: u8,
}

#[derive(Clone, Debug)]
pub struct Row {
    pub id: ObjectId,
    /// The texts are read. Until then they are empty.
    pub known: bool,
    pub summary: String,
    pub author: String,
    pub email: String,
    pub time: i64,
    /// It carries a signature, which nobody has checked yet.
    pub signed: Option<SignKind>,
    /// The commit's author is the person at this computer.
    pub you: bool,
    pub parents: u32,
    pub lane: u16,
    pub color: u8,
    /// This commit is checked out.
    pub here: bool,
    /// The current branch contains it.
    pub mine: bool,
    pub marks: Vec<Mark>,
    /// Lines from this row to the next, packed by [`super::graph::pack`].
    pub links: Vec<u32>,
}

/// What a commit says and who wrote it.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Words {
    summary: String,
    author: String,
    email: String,
    signed: Option<SignKind>,
}

/// The texts read so far. Commits never change, so one look can hand them on to the next.
pub type Known = Arc<Mutex<HashMap<ObjectId, Arc<Words>>>>;

pub struct History {
    pub graph: Graph,
    pub head_row: Option<u32>,
    pub you: Option<String>,
    marks: HashMap<u32, Vec<Mark>>,
    mine: Bits,
    /// Where the commits are, unless that is another computer.
    disk: Option<Disk>,
    known: Known,
}

struct Disk {
    shared: gix::ThreadSafeRepository,
    /// Kept warm for reading rows while scrolling.
    reader: Mutex<gix::Repository>,
}

impl History {
    pub fn new(shared: Option<gix::ThreadSafeRepository>, graph: Graph, marks: HashMap<u32, Vec<Mark>>, mine: Bits, head_row: Option<u32>, you: Option<String>, known: Known) -> Self {
        let disk = shared.map(|shared| {
            let mut reader = shared.to_thread_local();
            reader.object_cache_size_if_unset(2 * 1024 * 1024);
            Disk { shared, reader: Mutex::new(reader) }
        });
        History { graph, head_row, you, marks, mine, disk, known }
    }

    /// Everything but the texts as bytes, for another computer.
    pub fn pack(&self) -> Vec<Vec<u8>> {
        let mut marks: Vec<_> = self.marks.iter().collect();
        marks.sort_unstable_by_key(|(row, _)| **row);
        let rest = postcard::to_stdvec(&(self.head_row, &self.you, marks)).unwrap_or_default();
        self.graph.pack().into_iter().chain([self.mine.pack(), rest]).collect()
    }

    /// The opposite of [`History::pack`]. It can't read any texts itself; [`History::learn`] gives it those.
    pub fn unpack(parts: &[Vec<u8>], known: Known) -> Option<Self> {
        let (graph, [mine, rest]) = parts.split_last_chunk()?;
        let (head_row, you, marks): (_, _, Vec<(u32, Vec<Mark>)>) = postcard::from_bytes(rest).ok()?;
        Some(History::new(None, Graph::unpack(graph)?, marks.into_iter().collect(), Bits::unpack(mine), head_row, you, known))
    }

    /// The commits in a window of rows whose texts nobody has read yet.
    pub fn unread(&self, start: u32, count: u32) -> Vec<ObjectId> {
        let known = self.known();
        self.range(start, count).map(|r| self.graph.ids[r as usize]).filter(|id| !known.contains_key(id)).collect()
    }

    pub fn learn(&self, words: impl IntoIterator<Item = (ObjectId, Words)>) {
        self.known().extend(words.into_iter().map(|(id, w)| (id, Arc::new(w))));
    }

    /// The texts of these commits, as far as they are read.
    pub fn told(&self, ids: impl IntoIterator<Item = ObjectId>) -> Vec<(ObjectId, Words)> {
        let known = self.known();
        ids.into_iter().filter_map(|id| Some((id, Words::clone(known.get(&id)?)))).collect()
    }

    /// A window of rows, without touching the disk: this runs while drawing, and a disk that is busy or asleep would
    /// stop the whole window. Rows nobody has [read](Self::read) yet come without their texts.
    pub fn rows(&self, start: u32, count: u32) -> Vec<Row> {
        let known = self.known();
        self.range(start, count).map(|row| self.row(row, known.get(&self.graph.ids[row as usize]).map(|w| &**w))).collect()
    }

    /// The same with every text, from the disk if need be.
    pub fn read(&self, start: u32, count: u32) -> Vec<Row> {
        let missing = self.unread(start, count);
        if let Some(disk) = self.disk.as_ref().filter(|_| !missing.is_empty()) {
            let words: Vec<_> = {
                let repo = disk.reader.lock().unwrap_or_else(|e| e.into_inner());
                missing.into_iter().map(|id| (id, Arc::new(words(&repo, id)))).collect()
            };
            self.known().extend(words);
        }
        self.rows(start, count)
    }

    fn known(&self) -> MutexGuard<'_, HashMap<ObjectId, Arc<Words>>> {
        self.known.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn range(&self, start: u32, count: u32) -> std::ops::Range<u32> {
        start..(start.saturating_add(count) as usize).min(self.graph.len()) as u32
    }

    fn row(&self, row: u32, words: Option<&Words>) -> Row {
        let (g, r) = (&self.graph, row as usize);
        let text = |of: fn(&Words) -> &String| words.map(of).cloned().unwrap_or_default();
        let email = text(|w| &w.email);
        Row {
            id: g.ids[r],
            known: words.is_some(),
            signed: words.and_then(|w| w.signed),
            you: self.is_you(&email),
            summary: text(|w| &w.summary),
            author: text(|w| &w.author),
            email,
            time: g.times[r],
            parents: g.parents(row).len() as u32,
            lane: g.lanes[r],
            color: g.colors[r],
            here: self.head_row == Some(row),
            mine: self.mine.get(row),
            marks: self.marks.get(&row).cloned().unwrap_or_default(),
            links: g.links(row).to_vec(),
        }
    }

    pub fn is_you(&self, email: &str) -> bool {
        !email.is_empty() && self.you.as_deref() == Some(email.to_lowercase().as_str())
    }

    pub fn contains(&self, id: &ObjectId) -> bool {
        self.graph.row(id).is_some_and(|r| self.mine.get(r))
    }

    /// Rows whose message, author or hash contains every word.
    pub fn search(&self, text: &str) -> Outcome<Vec<u32>> {
        self.search_while(&Sought { words: text.split_whitespace().map(String::from).collect(), ..Sought::default() }, || true)
    }

    /// The rows of the commits that someone is after, for as long as that one still wants to know.
    pub fn search_while(&self, sought: &Sought, wanted: impl Fn() -> bool + Sync) -> Outcome<Vec<u32>> {
        let Some(disk) = self.disk.as_ref().filter(|_| *sought != Sought::default() && !self.graph.is_empty()) else { return Ok(Vec::new()) };
        let small = |all: &[String]| all.iter().map(|w| w.to_lowercase()).collect::<Vec<_>>();
        let (words, author) = (small(&sought.words), sought.author.to_lowercase());
        let author: Vec<&str> = author.split_whitespace().collect();
        let place = (!sought.file.trim().is_empty()).then(|| Place::new(&sought.file));
        let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(8);
        // a few at a time for whoever is free, as some take much longer than others
        const BLOCK: usize = 256;
        let next = AtomicUsize::new(0);
        let mut found = std::thread::scope(|s| {
            let parts: Vec<_> = (0..threads)
                .map(|_| {
                    s.spawn(|| -> Outcome<Vec<u32>> {
                        let mut repo = disk.shared.to_thread_local();
                        if place.is_some() {
                            // one commit's folders are nearly those of the next
                            repo.object_cache_size_if_unset(16 * 1024 * 1024);
                        }
                        let (mut out, mut state) = (Vec::new(), gix::diff::tree::State::default());
                        loop {
                            let from = next.fetch_add(BLOCK, Ordering::Relaxed);
                            for row in from..(from + BLOCK).min(self.graph.len()) {
                                if row % 64 == 0 && !wanted() {
                                    return Err(Fault::new(FaultKind::Stopped, "Stopped."));
                                }
                                let time = self.graph.times[row];
                                if sought.since.is_some_and(|t| time < t) || sought.until.is_some_and(|t| time >= t) {
                                    continue;
                                }
                                let id = self.graph.ids[row];
                                if (!words.is_empty() || !author.is_empty()) && !self.says(&repo.find_commit(id).map_err(unreadable)?, &words, &author) {
                                    continue;
                                }
                                if place.as_ref().is_none_or(|p| p.changed_in(&repo, id, &mut state)) {
                                    out.push(row as u32);
                                }
                            }
                            if from + BLOCK >= self.graph.len() {
                                return Ok(out);
                            }
                        }
                    })
                })
                .collect();
            parts.into_iter().map(|p| p.join().expect("search thread")).collect::<Outcome<Vec<_>>>()
        })?
        .concat();
        found.sort_unstable();
        Ok(found)
    }

    /// Whether these words are in the message, the name or the hash of a commit, and these in who wrote it.
    fn says(&self, commit: &gix::Commit, words: &[String], author: &[&str]) -> bool {
        let who = commit.author().map(|a| format!("{} {}", a.name, a.email)).unwrap_or_default();
        let you = if self.is_you(who.rsplit(' ').next().unwrap_or_default()) { "you" } else { "" };
        let who = format!("{}\n{you}", who.to_lowercase());
        if !author.iter().all(|w| who.contains(w)) {
            return false;
        }
        if words.is_empty() {
            return true;
        }
        let (all, hash) = (format!("{}\n{who}", commit.message_raw_sloppy().to_str_lossy().to_lowercase()), commit.id.to_string());
        // a hash only matches from its start, or every short word of digits would find something
        words.iter().all(|w| all.contains(w.as_str()) || w.len() >= 4 && hash.starts_with(w.as_str()))
    }
}

/// What someone is after. All of it has to be so.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Sought {
    /// In the message, the author or the start of the hash.
    pub words: Vec<String>,
    /// In the name or the email of who wrote it. `you` is you.
    pub author: String,
    /// From this second on.
    pub since: Option<i64>,
    /// Before this second.
    pub until: Option<i64>,
    /// In the path of a file it changed. A star stands for anything.
    pub file: String,
}

/// A part of a path, or several with anything in between.
struct Place(Vec<String>);

impl Place {
    fn new(text: &str) -> Self {
        Place(text.trim().replace('\\', "/").to_lowercase().split('*').filter(|p| !p.is_empty()).map(String::from).collect())
    }

    fn fits(&self, path: &BStr) -> bool {
        let path = path.to_str_lossy().to_lowercase();
        let mut rest = path.as_str();
        self.0.iter().all(|p| rest.find(p.as_str()).map(|at| rest = &rest[at + p.len()..]).is_some())
    }

    /// Whether a commit changed such a file. A merge only did when the file isn't as it was on any side.
    fn changed_in(&self, repo: &gix::Repository, id: ObjectId, state: &mut gix::diff::tree::State) -> bool {
        let mut look = || -> Option<bool> {
            let commit = repo.find_commit(id).ok()?;
            let now = commit.tree().ok()?;
            let parents: Vec<_> = commit.parent_ids().map(|p| p.detach()).collect();
            let mut left: Option<HashSet<BString>> = None;
            for parent in parents.iter().map(Some).chain(parents.is_empty().then_some(None)) {
                // in a clone without the older part, nobody knows what the last one changed
                let before = match parent {
                    Some(p) => repo.find_commit(*p).ok()?.tree().ok()?,
                    None => repo.empty_tree(),
                };
                let mut seen = Changed { place: self, among: left.as_ref(), first: parents.len() < 2, found: HashSet::new(), path: BString::default(), waiting: VecDeque::new() };
                match gix::diff::tree(TreeRefIter::from_bytes(&before.data, id.kind()), TreeRefIter::from_bytes(&now.data, id.kind()), &mut *state, &repo.objects, &mut seen) {
                    Ok(()) | Err(gix::diff::tree::Error::Cancelled) => {}
                    Err(_) => return None,
                }
                if seen.found.is_empty() {
                    return Some(false);
                }
                left = Some(seen.found);
            }
            Some(true)
        };
        look().unwrap_or(false)
    }
}

/// Collects the changed files that fit.
struct Changed<'a> {
    place: &'a Place,
    /// Only these count, if given.
    among: Option<&'a HashSet<BString>>,
    /// One is enough.
    first: bool,
    found: HashSet<BString>,
    path: BString,
    waiting: VecDeque<BString>,
}

impl gix::diff::tree::Visit for Changed<'_> {
    fn pop_front_tracked_path_and_set_current(&mut self) {
        self.path = self.waiting.pop_front().unwrap_or_default();
    }

    fn push_back_tracked_path_component(&mut self, part: &BStr) {
        self.push_path_component(part);
        self.waiting.push_back(self.path.clone());
    }

    fn push_path_component(&mut self, part: &BStr) {
        if !part.is_empty() {
            if !self.path.is_empty() {
                self.path.push(b'/');
            }
            self.path.extend_from_slice(part);
        }
    }

    fn pop_path_component(&mut self) {
        let end = self.path.rfind_byte(b'/').unwrap_or(0);
        self.path.truncate(end);
    }

    fn visit(&mut self, change: gix::diff::tree::visit::Change) -> gix::diff::tree::visit::Action {
        use gix::diff::tree::visit::Change::*;
        let folder = match change {
            Addition { entry_mode, .. } | Deletion { entry_mode, .. } => entry_mode.is_tree(),
            Modification { previous_entry_mode, entry_mode, .. } => entry_mode.is_tree() && previous_entry_mode.is_tree(),
        };
        if !folder && self.among.is_none_or(|a| a.contains(&self.path)) && self.place.fits(self.path.as_bstr()) {
            self.found.insert(self.path.clone());
            if self.first {
                return std::ops::ControlFlow::Break(());
            }
        }
        std::ops::ControlFlow::Continue(())
    }
}

fn words(repo: &gix::Repository, id: ObjectId) -> Words {
    let Ok(commit) = repo.find_commit(id) else {
        return Words { summary: "This commit can't be read".into(), ..Words::default() };
    };
    let summary = commit.message().map(|m| m.summary().to_str_lossy().into_owned()).unwrap_or_default();
    let summary = if summary.trim().is_empty() { "No message".into() } else { summary };
    let (author, email) = commit.author().map(|a| (a.name.trim().to_str_lossy().into_owned(), a.email.trim().to_str_lossy().into_owned())).unwrap_or_default();
    Words { summary, author, email, signed: signs::kind(&commit) }
}

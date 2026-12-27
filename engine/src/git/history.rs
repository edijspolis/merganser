//! A finished look at history. It never changes; a newer look replaces it.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};

use gix::bstr::ByteSlice;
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
        self.search_while(text, || true)
    }

    /// The same, for as long as someone still wants to know.
    pub fn search_while(&self, text: &str, wanted: impl Fn() -> bool + Sync) -> Outcome<Vec<u32>> {
        let words: Vec<String> = text.split_whitespace().map(str::to_lowercase).collect();
        let Some(disk) = self.disk.as_ref().filter(|_| !words.is_empty() && !self.graph.is_empty()) else { return Ok(Vec::new()) };
        let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(8);
        let chunk = self.graph.len().div_ceil(threads);
        let found = std::thread::scope(|s| {
            let parts: Vec<_> = self
                .graph
                .ids
                .chunks(chunk)
                .enumerate()
                .map(|(part, ids)| {
                    let (words, shared, wanted) = (&words, &disk.shared, &wanted);
                    s.spawn(move || -> Outcome<Vec<u32>> {
                        let repo = shared.to_thread_local();
                        let mut out = Vec::new();
                        for (i, id) in ids.iter().enumerate() {
                            if i % 64 == 0 && !wanted() {
                                return Err(Fault::new(FaultKind::Stopped, "Stopped."));
                            }
                            let commit = repo.find_commit(*id).map_err(unreadable)?;
                            let author = commit.author().map(|a| format!("{} {}", a.name, a.email)).unwrap_or_default();
                            let hash = id.to_string();
                            let you = if self.is_you(author.rsplit(' ').next().unwrap_or_default()) { "you" } else { "" };
                            let all = format!("{}\n{author}\n{you}", commit.message_raw_sloppy().to_str_lossy()).to_lowercase();
                            // a hash only matches from its start, or every short word of digits would find something
                            if words.iter().all(|w| all.contains(w.as_str()) || w.len() >= 4 && hash.starts_with(w.as_str())) {
                                out.push((part * chunk + i) as u32);
                            }
                        }
                        Ok(out)
                    })
                })
                .collect();
            parts.into_iter().map(|p| p.join().expect("search thread")).collect::<Outcome<Vec<_>>>()
        })?;
        Ok(found.concat())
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

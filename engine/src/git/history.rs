//! A finished look at history. It never changes; a newer look replaces it.

use std::collections::HashMap;
use std::sync::Mutex;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::fault::unreadable;
use super::graph::{Bits, Graph};
use super::Outcome;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MarkKind {
    Local,
    Remote,
    Tag,
}

/// A name that points at a commit.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Mark {
    pub name: String,
    pub kind: MarkKind,
    pub color: u8,
}

#[derive(Clone, Debug)]
pub struct Row {
    pub id: ObjectId,
    pub summary: String,
    pub author: String,
    pub email: String,
    pub time: i64,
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

pub struct History {
    pub graph: Graph,
    pub head_row: Option<u32>,
    pub you: Option<String>,
    marks: HashMap<u32, Vec<Mark>>,
    mine: Bits,
    shared: gix::ThreadSafeRepository,
    /// Kept warm for reading rows while scrolling.
    reader: Mutex<gix::Repository>,
}

impl History {
    pub fn new(shared: gix::ThreadSafeRepository, graph: Graph, marks: HashMap<u32, Vec<Mark>>, mine: Bits, head_row: Option<u32>, you: Option<String>) -> Self {
        let mut reader = shared.to_thread_local();
        reader.object_cache_size_if_unset(2 * 1024 * 1024);
        History { graph, head_row, you, marks, mine, shared, reader: Mutex::new(reader) }
    }

    /// Reads a window of rows. A screenful takes well under a millisecond, so this may run while drawing.
    pub fn rows(&self, start: u32, count: u32) -> Vec<Row> {
        let repo = self.reader.lock().unwrap_or_else(|e| e.into_inner());
        let end = (start.saturating_add(count) as usize).min(self.graph.len()) as u32;
        (start..end).map(|row| self.read_row(&repo, row)).collect()
    }

    fn read_row(&self, repo: &gix::Repository, row: u32) -> Row {
        let (g, r) = (&self.graph, row as usize);
        let (mut summary, mut author, mut email) = (String::from("This commit can't be read"), String::new(), String::new());
        if let Ok(commit) = repo.find_commit(g.ids[r]) {
            summary = commit.message().map(|m| m.summary().to_str_lossy().into_owned()).unwrap_or_default();
            if let Ok(a) = commit.author() {
                (author, email) = (a.name.trim().to_str_lossy().into_owned(), a.email.trim().to_str_lossy().into_owned());
            }
        }
        Row {
            id: g.ids[r],
            you: self.is_you(&email),
            summary: if summary.trim().is_empty() { "No message".into() } else { summary },
            author,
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
        let words: Vec<String> = text.split_whitespace().map(str::to_lowercase).collect();
        if words.is_empty() || self.graph.is_empty() {
            return Ok(Vec::new());
        }
        let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(8);
        let chunk = self.graph.len().div_ceil(threads);
        let found = std::thread::scope(|s| {
            let parts: Vec<_> = self
                .graph
                .ids
                .chunks(chunk)
                .enumerate()
                .map(|(part, ids)| {
                    let (words, shared) = (&words, &self.shared);
                    s.spawn(move || -> Outcome<Vec<u32>> {
                        let repo = shared.to_thread_local();
                        let mut out = Vec::new();
                        for (i, id) in ids.iter().enumerate() {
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

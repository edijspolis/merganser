//! A finished look at history. It never changes; a newer look replaces it.

use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, RwLock};

use gix::bstr::{BStr, BString, ByteSlice};
use gix::objs::tree::EntryMode;
use gix::objs::TreeRefIter;
use gix::ObjectId;
use serde::{Deserialize, Serialize};

use super::fault::unreadable;
use super::graph::{Bits, Graph};
use super::repo::index_of;
use super::signs::{self, SignKind};
use super::taken::Taken;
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

/// The files each commit changed, as far as they are known. Finding that out is most of the work when someone filters
/// by file, and commits never change, so the next letter they type is quick.
#[derive(Default)]
pub struct Touched(RwLock<Files>, Mutex<Option<(u64, Taken)>>);

#[derive(Default)]
struct Files {
    /// Every path once.
    paths: Vec<Arc<BString>>,
    numbers: HashMap<Arc<BString>, u32>,
    of: HashMap<ObjectId, Box<[u32]>>,
    /// About how much memory all of this takes.
    size: usize,
}

/// Beyond so many bytes, nothing more is remembered.
const ROOM: usize = 160 << 20;

impl Files {
    fn add(&mut self, id: ObjectId, files: HashSet<BString>) {
        if self.size >= ROOM || self.of.contains_key(&id) {
            return;
        }
        self.size += 64 + 4 * files.len();
        let numbers = files.into_iter().map(|f| {
            if let Some(n) = self.numbers.get(&f) {
                return *n;
            }
            let (n, f) = (self.paths.len() as u32, Arc::new(f));
            self.size += 100 + f.len();
            self.paths.push(f.clone());
            self.numbers.insert(f, n);
            n
        });
        let numbers = numbers.collect();
        self.of.insert(id, numbers);
    }
}

pub struct History {
    pub graph: Graph,
    pub head_row: Option<u32>,
    pub you: Option<String>,
    marks: HashMap<u32, Vec<Mark>>,
    mine: Bits,
    /// Where the commits are, unless that is another computer.
    disk: Option<Disk>,
    known: Known,
    touched: Arc<Touched>,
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
        History { graph, head_row, you, marks, mine, disk, known, touched: Arc::default() }
    }

    /// The same, with what an earlier look found out about files.
    pub fn remembering(self, touched: Arc<Touched>) -> Self {
        History { touched, ..self }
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
        let index = place.as_ref().and_then(|_| index_of(&disk.shared.to_thread_local()));
        // which of the known files are meant, and the commits that are known already
        let known: Vec<Option<bool>> = place.as_ref().map_or_else(Vec::new, |p| {
            let files = self.touched.0.read().unwrap_or_else(|e| e.into_inner());
            let fits: Vec<bool> = files.paths.iter().map(|f| p.fits(f.as_bstr())).collect();
            self.graph.ids.iter().map(|id| files.of.get(id).map(|all| all.iter().any(|n| fits[*n as usize]))).collect()
        });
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
                            let mut news = Vec::new();
                            for row in from..(from + BLOCK).min(self.graph.len()) {
                                if row % 64 == 0 && !wanted() {
                                    self.keep(news);
                                    return Err(Fault::new(FaultKind::Stopped, "Stopped."));
                                }
                                let time = self.graph.times[row];
                                if sought.since.is_some_and(|t| time < t) || sought.until.is_some_and(|t| time >= t) {
                                    continue;
                                }
                                let (id, fits) = (self.graph.ids[row], known.get(row).copied().flatten());
                                if fits == Some(false) {
                                    continue;
                                }
                                if (!words.is_empty() || !author.is_empty()) && !self.says(&repo.find_commit(id).map_err(unreadable)?, &words, &author) {
                                    continue;
                                }
                                let fits = fits.unwrap_or_else(|| {
                                    let Some(place) = place.as_ref() else { return true };
                                    let Some(files) = changed(&repo, index.as_ref(), id, &mut state) else { return false };
                                    let fits = files.iter().any(|f| place.fits(f.as_bstr()));
                                    news.push((id, files));
                                    fits
                                });
                                if fits {
                                    out.push(row as u32);
                                }
                            }
                            self.keep(news);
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

    /// Reads objects for a longer piece of work.
    pub(super) fn reader(&self) -> Option<gix::Repository> {
        let mut repo = self.disk.as_ref()?.shared.to_thread_local();
        repo.object_cache_size_if_unset(16 * 1024 * 1024);
        Some(repo)
    }

    /// The files that these commits changed, as sorted numbers. [`History::names`] tells what those stand for.
    pub(super) fn files_of(&self, rows: &[u32]) -> Vec<Option<Box<[u32]>>> {
        let Some(disk) = &self.disk else { return vec![None; rows.len()] };
        let unread: Vec<ObjectId> = {
            let files = self.touched.0.read().unwrap_or_else(|e| e.into_inner());
            rows.iter().map(|r| self.graph.ids[*r as usize]).filter(|id| !files.of.contains_key(id)).collect()
        };
        if !unread.is_empty() {
            let index = index_of(&disk.shared.to_thread_local());
            // this goes on behind everything else, so it leaves room for that
            let threads = std::thread::available_parallelism().map_or(2, |n| n.get() / 2).clamp(1, 4);
            let next = AtomicUsize::new(0);
            std::thread::scope(|s| {
                for _ in 0..threads {
                    s.spawn(|| {
                        let Some(repo) = self.reader() else { return };
                        let mut state = gix::diff::tree::State::default();
                        while let Some(some) = unread.chunks(256).nth(next.fetch_add(1, Ordering::Relaxed)) {
                            self.keep(some.iter().filter_map(|id| Some((*id, changed(&repo, index.as_ref(), *id, &mut state)?))).collect());
                        }
                    });
                }
            });
        }
        let files = self.touched.0.read().unwrap_or_else(|e| e.into_inner());
        let sorted = |all: &[u32]| {
            let mut all = all.to_vec();
            all.sort_unstable();
            all.into_boxed_slice()
        };
        rows.iter().map(|r| files.of.get(&self.graph.ids[*r as usize]).map(|f| sorted(f))).collect()
    }

    pub(super) fn names(&self, numbers: &[u32]) -> Vec<BString> {
        let files = self.touched.0.read().unwrap_or_else(|e| e.into_inner());
        numbers.iter().map(|n| BString::clone(&files.paths[*n as usize])).collect()
    }

    /// The opposite, when all of these files are known.
    pub(super) fn numbers(&self, names: &HashSet<BString>) -> Option<Box<[u32]>> {
        let files = self.touched.0.read().unwrap_or_else(|e| e.into_inner());
        let mut all = names.iter().map(|n| files.numbers.get(n).copied()).collect::<Option<Vec<_>>>()?;
        all.sort_unstable();
        Some(all.into())
    }

    /// What [`super::taken`] found out last, if that was about the same.
    pub(super) fn taken(&self, key: u64) -> Option<Taken> {
        self.touched.1.lock().unwrap_or_else(|e| e.into_inner()).as_ref().filter(|t| t.0 == key).map(|t| t.1.clone())
    }

    pub(super) fn keep_taken(&self, key: u64, found: Taken) {
        *self.touched.1.lock().unwrap_or_else(|e| e.into_inner()) = Some((key, found));
    }

    fn keep(&self, news: Vec<(ObjectId, HashSet<BString>)>) {
        if !news.is_empty() {
            let mut files = self.touched.0.write().unwrap_or_else(|e| e.into_inner());
            news.into_iter().for_each(|(id, all)| files.add(id, all));
        }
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
}

/// The files a commit changed. A merge only changed those that aren't as they were on any side.
fn changed(repo: &gix::Repository, index: Option<&gix::commitgraph::Graph>, id: ObjectId, state: &mut gix::diff::tree::State) -> Option<HashSet<BString>> {
    let known = index.and_then(|g| {
        let commit = g.commit_by_id(id)?;
        let parents = commit.iter_parents().map(|p| Some(g.commit_at(p.ok()?).root_tree_id().to_owned())).collect::<Option<Vec<_>>>()?;
        Some((commit.root_tree_id().to_owned(), parents))
    });
    let tree_of = |id: ObjectId| Some(repo.find_commit(id).ok()?.tree_id().ok()?.detach());
    let (now, parents) = match known {
        Some(both) => both,
        None => {
            let commit = repo.find_commit(id).ok()?;
            // in a clone without the older part, nobody knows what the last one changed
            (commit.tree_id().ok()?.detach(), commit.parent_ids().map(|p| tree_of(p.detach())).collect::<Option<Vec<_>>>()?)
        }
    };
    let mut found = HashSet::new();
    if parents.len() > 1 {
        differing(repo, Some(now), &parents.into_iter().map(Some).collect::<Vec<_>>(), &mut BString::default(), &mut found)?;
        return Some(found);
    }
    walked(repo, parents.first().copied(), now, state)
}

/// The files that differ between two states of all files.
pub(super) fn between(repo: &gix::Repository, before: ObjectId, now: ObjectId) -> Option<HashSet<BString>> {
    walked(repo, Some(before), now, &mut gix::diff::tree::State::default())
}

fn walked(repo: &gix::Repository, before: Option<ObjectId>, now: ObjectId, state: &mut gix::diff::tree::State) -> Option<HashSet<BString>> {
    let kind = now.kind();
    let now = repo.find_tree(now).ok()?;
    let before = before.map_or_else(|| Some(repo.empty_tree()), |p| repo.find_tree(p).ok())?;
    let mut seen = Changed { found: HashSet::new(), path: BString::default(), waiting: VecDeque::new() };
    gix::diff::tree(TreeRefIter::from_bytes(&before.data, kind), TreeRefIter::from_bytes(&now.data, kind), state, &repo.objects, &mut seen).ok()?;
    Some(seen.found)
}

/// The files in a folder that aren't as they were on any side. A folder that is as it was on one of them has none, so
/// nearly all of them can be passed over.
fn differing(repo: &gix::Repository, now: Option<ObjectId>, sides: &[Option<ObjectId>], path: &mut BString, found: &mut HashSet<BString>) -> Option<()> {
    type Entries = HashMap<BString, (EntryMode, ObjectId)>;
    let read = |id: &Option<ObjectId>| -> Option<Entries> {
        let Some(id) = id else { return Some(Entries::new()) };
        let tree = repo.find_tree(*id).ok()?;
        let all = tree.iter().map(|e| e.ok().map(|e| (e.filename().to_owned(), (e.mode(), e.object_id())))).collect();
        all
    };
    let (now, sides) = (read(&now)?, sides.iter().map(read).collect::<Option<Vec<_>>>()?);
    // what is gone has to have been on every side
    let gone = sides[0].keys().filter(|n| !now.contains_key(*n));
    for name in now.keys().chain(gone) {
        let (here, there) = (now.get(name), sides.iter().map(|s| s.get(name)).collect::<Vec<_>>());
        if there.contains(&here) {
            continue;
        }
        let length = path.len();
        if length > 0 {
            path.push(b'/');
        }
        path.extend_from_slice(name);
        let file = |e: Option<&(EntryMode, ObjectId)>| e.copied().filter(|e| !e.0.is_tree());
        let folder = |e: Option<&(EntryMode, ObjectId)>| e.filter(|e| e.0.is_tree()).map(|e| e.1);
        if there.iter().all(|e| file(*e) != file(here)) {
            found.insert(path.clone());
        }
        let folders: Vec<_> = there.iter().map(|e| folder(*e)).collect();
        if !folders.contains(&folder(here)) {
            differing(repo, folder(here), &folders, path, found)?;
        }
        path.truncate(length);
    }
    Some(())
}

/// Collects the changed files.
struct Changed {
    found: HashSet<BString>,
    path: BString,
    waiting: VecDeque<BString>,
}

impl gix::diff::tree::Visit for Changed {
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
        if !folder {
            self.found.insert(self.path.clone());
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

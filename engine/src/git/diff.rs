//! Differences between two versions of a file, as lines ready to show or to turn back into a patch.

use std::hash::{DefaultHasher, Hash, Hasher};
use std::ops::Range;

use gix::bstr::ByteSlice;
use gix::diff::blob::{diff_with_slider_heuristics, sources::byte_lines, Algorithm, Diff, InternedInput};
use gix::object::tree::diff::ChangeDetached;
use gix::ObjectId;

use super::fault::unreadable;
use super::history::History;
use super::repo::cut_off;
use super::lex::{Lang, State};
use super::signs::{self, SignKind};
use super::{big, parts, words, Outcome};

/// Unchanged lines shown around a change.
const CONTEXT: u32 = 3;
/// Diffs longer than this are cut until asked for in full.
pub const LONG: usize = 4000;
/// Files larger than this aren't compared line by line.
pub const HUGE: usize = 8 * 1024 * 1024;
/// Longer lines are cut on screen; minified files have lines of a megabyte.
const WIDE: usize = 1200;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum LineKind {
    Same,
    Added,
    Removed,
    /// Lines were left out here. The text names the function around the next change.
    Gap,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ChangeKind {
    New,
    Edited,
    Deleted,
    Renamed,
    /// A pointer to another repository moved.
    Submodule,
    Conflict,
}

/// A line as it is in the file, without its line break.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct RawLine {
    pub kind: LineKind,
    pub text: Vec<u8>,
    /// The file ends here without a line break.
    pub unfinished: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, Default)]
pub struct Hunk {
    pub old_start: u32,
    pub new_start: u32,
    pub lines: Vec<RawLine>,
    pub inside: String,
}

/// A line ready to show.
#[derive(Clone, Debug)]
pub struct Line {
    pub kind: LineKind,
    pub old_no: u32,
    pub new_no: u32,
    pub text: String,
    /// Pairs of length and kind packed as `length << 3 | kind`, with lengths in UTF-16 units as Dart counts them.
    pub spans: Vec<u32>,
    /// The words that changed, when this line has another version: start and end by turns, in the same units.
    pub marks: Vec<u32>,
    /// The number of that other version, on the other side. 0 when there is none.
    pub mate: u32,
}

#[derive(Clone, Debug)]
pub struct FileDiff {
    pub path: String,
    pub old_path: Option<String>,
    pub kind: ChangeKind,
    pub lines: Vec<Line>,
    /// Lines that aren't sent because the diff is long.
    pub hidden: u32,
    /// The longest line, in characters.
    pub widest: u32,
    /// Shown in place of lines, for pictures and the like.
    pub note: Option<String>,
    /// Every version there is of this file is a picture that can be shown.
    pub picture: bool,
    /// Changes when the diff does.
    pub stamp: u64,
    /// What a submodule gained and lost.
    pub part: Option<parts::Move>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FileSum {
    pub path: String,
    pub old_path: Option<String>,
    pub kind: ChangeKind,
    pub added: u32,
    pub removed: u32,
    pub binary: bool,
}

#[derive(Clone, Debug)]
pub struct Detail {
    /// What came before isn't on this computer, so nobody knows what it changed.
    pub cut: bool,
    pub id: ObjectId,
    pub short: String,
    pub title: String,
    pub body: String,
    pub author: String,
    pub email: String,
    pub time: i64,
    pub you: bool,
    pub signed: Option<SignKind>,
    pub parents: Vec<ObjectId>,
    /// The current branch contains it.
    pub mine: bool,
    pub files: Vec<FileSum>,
}

pub fn is_binary(bytes: &[u8]) -> bool {
    bytes[..bytes.len().min(8000)].contains(&0)
}

/// How to compare texts with so many lines in all. Histogram reads best, but goes through everything again for each
/// change: with 200,000 lines and every seventh changed it took 8 seconds. Git's usual way takes a few milliseconds.
fn way(lines: usize) -> Algorithm {
    if lines > 20_000 {
        Algorithm::Myers
    } else {
        Algorithm::Histogram
    }
}

/// The same for git, whose histogram is even slower with such files.
pub fn way_of_git(old: Option<&[u8]>, new: Option<&[u8]>) -> &'static str {
    let lines = |text: Option<&[u8]>| text.map_or(0, |t| t.iter().filter(|b| **b == b'\n').count());
    match way(lines(old) + lines(new)) {
        Algorithm::Histogram => "--diff-algorithm=histogram",
        _ => "--diff-algorithm=myers",
    }
}

/// Compares two texts.
pub fn compare(old: &[u8], new: &[u8]) -> Vec<Hunk> {
    let input = InternedInput::new(byte_lines(old), byte_lines(new));
    let diff = diff_with_slider_heuristics(way(input.before.len() + input.after.len()), &input);
    hunks_of(diff.hunks().map(|h| (h.before, h.after)).collect(), &split(old), &split(new))
}

/// Compares two texts as if there were no spaces in them. Lines that only differ in those are shown as they are now.
pub fn compare_loose(old: &[u8], new: &[u8]) -> Vec<Hunk> {
    let bare = |line: &&[u8]| line.iter().copied().filter(|b| !b.is_ascii_whitespace()).collect::<Vec<u8>>();
    let (old, new) = (split(old), split(new));
    let mut input = InternedInput::default();
    input.update_before(old.iter().map(bare));
    input.update_after(new.iter().map(bare));
    let diff = diff_with_slider_heuristics(way(input.before.len() + input.after.len()), &input);
    let mut places: Vec<Change> = diff.hunks().map(|h| (h.before, h.after)).collect();
    for i in 0..places.len() {
        let above = if i == 0 { (0, 0) } else { (places[i - 1].0.end, places[i - 1].1.end) };
        let below = places.get(i + 1).map_or((old.len() as u32, new.len() as u32), |p| (p.0.start, p.1.start));
        let (gone, came) = &mut places[i];
        if gone.start == gone.end {
            settle(came, gone, &new, &old, &input.after, (above.1, below.1));
        } else if came.start == came.end {
            settle(gone, came, &old, &new, &input.before, (above.0, below.0));
        }
    }
    hunks_of(places, &old, &new)
}

/// Where lines changed, in the old text and in the new one.
type Change = (Range<u32>, Range<u32>);

/// When lines only came or only went, it is often just as true to say so of the ones a bit above or below. This picks
/// the place where the lines that stay are the same to the last space.
fn settle<T: PartialEq>(here: &mut Range<u32>, there: &mut Range<u32>, mine: &[&[u8]], other: &[&[u8]], bare: &[T], room: (u32, u32)) {
    let exact = |a: u32, b: u32| mine[a as usize] == other[b as usize];
    let same = |a: u32, b: u32| bare[a as usize] == bare[b as usize];
    while here.start > room.0 && same(here.start - 1, here.end - 1) && !exact(here.start - 1, there.start - 1) && exact(here.end - 1, there.start - 1) {
        (*here, *there) = (here.start - 1..here.end - 1, there.start - 1..there.start - 1);
    }
    while here.end < room.1 && same(here.start, here.end) && !exact(here.end, there.start) && exact(here.start, there.start) {
        (*here, *there) = (here.start + 1..here.end + 1, there.start + 1..there.start + 1);
    }
}

/// The lines of a text, with their line breaks.
fn split(text: &[u8]) -> Vec<&[u8]> {
    text.split_inclusive(|b| *b == b'\n').collect()
}

fn hunks_of(changes: Vec<Change>, old: &[&[u8]], new: &[&[u8]]) -> Vec<Hunk> {
    let line = |kind, bytes: &[u8]| {
        let unfinished = !bytes.ends_with(b"\n");
        RawLine { kind, text: bytes.strip_suffix(b"\n").unwrap_or(bytes).to_vec(), unfinished }
    };
    let total = old.len() as u32;
    let mut out: Vec<Hunk> = Vec::new();
    // where the last hunk stopped, in both files
    let (mut old_at, mut new_at) = (0u32, 0u32);
    // both sides have as many of these, so the new one is as far from there
    let same = |hunk: &mut Hunk, from: u32, to: u32, there: u32| hunk.lines.extend((from..to).map(|i| line(LineKind::Same, new[(i - from + there) as usize])));
    for (before, after) in changes {
        let gap = before.start - old_at;
        // one or two lines are shown rather than hidden behind a row that says so
        let joined = !out.is_empty() && gap <= CONTEXT * 2 + 2;
        if joined {
            same(out.last_mut().expect("not empty"), old_at, before.start, new_at);
        } else {
            if let Some(last) = out.last_mut() {
                same(last, old_at, old_at + CONTEXT, new_at);
            }
            let lead = if out.is_empty() && gap <= CONTEXT + 2 { gap } else { gap.min(CONTEXT) };
            let mut hunk = Hunk { old_start: before.start - lead + 1, new_start: new_at + gap - lead + 1, ..Default::default() };
            hunk.inside = enclosing((0..before.start - lead).rev().map(|i| old[i as usize]));
            same(&mut hunk, before.start - lead, before.start, new_at + gap - lead);
            out.push(hunk);
        }
        let hunk = out.last_mut().expect("just pushed");
        hunk.lines.extend(before.clone().map(|i| line(LineKind::Removed, old[i as usize])));
        hunk.lines.extend(after.clone().map(|i| line(LineKind::Added, new[i as usize])));
        (old_at, new_at) = (before.end, after.end);
    }
    if let Some(last) = out.last_mut() {
        same(last, old_at, (old_at + CONTEXT).min(total), new_at);
    }
    // git counts an empty side from 0
    for h in &mut out {
        if h.lines.iter().all(|l| l.kind == LineKind::Added) {
            h.old_start -= 1;
        }
        if h.lines.iter().all(|l| l.kind == LineKind::Removed) {
            h.new_start -= 1;
        }
    }
    out
}

/// The nearest line above that starts with a letter, which is how git names a hunk. Imports say nothing about a place.
fn enclosing<'a>(above: impl Iterator<Item = &'a [u8]>) -> String {
    const DULL: &[&[u8]] = &[b"import", b"from", b"use", b"using", b"package", b"require", b"include"];
    let word = |l: &[u8]| l.iter().take_while(|b| b.is_ascii_alphanumeric()).count();
    let starts = |l: &[u8]| l.first().is_some_and(|b| b.is_ascii_alphabetic() || matches!(b, b'_' | b'$')) && !DULL.contains(&&l[..word(l)]);
    above.take(400).find(|l| starts(l)).map(|l| l.to_str_lossy().trim_end().chars().take(80).collect()).unwrap_or_default()
}

/// Gives hunks from git the manners of [`compare`]: a line or two at the start of a file are shown rather than
/// hidden behind a row that says so, and imports don't name a place.
pub fn polish(hunks: &mut [Hunk], old: &[u8]) {
    let lines: Vec<&[u8]> = old.split(|b| *b == b'\n').collect();
    for (i, h) in hunks.iter_mut().enumerate() {
        let above = &lines[..(h.old_start.saturating_sub(1) as usize).min(lines.len())];
        if i == 0 && h.old_start == h.new_start && (1..=2).contains(&above.len()) {
            h.lines.splice(0..0, above.iter().map(|l| RawLine { kind: LineKind::Same, text: l.to_vec(), unfinished: false }));
            (h.old_start, h.new_start) = (1, 1);
        }
        h.inside = if h.old_start > 1 { enclosing(above.iter().rev().copied()) } else { String::new() };
    }
}

fn count(old: &[u8], new: &[u8]) -> (u32, u32) {
    let input = InternedInput::new(byte_lines(old), byte_lines(new));
    let diff = Diff::compute(way(input.before.len() + input.after.len()), &input);
    (diff.count_additions(), diff.count_removals())
}

/// Turns hunks into lines to show, coloured with the help of the whole files where we have them. With `loose`,
/// spaces aren't marked as changed.
pub fn lines_of(path: &str, hunks: &[Hunk], old: Option<&[u8]>, new: Option<&[u8]>, all: bool, loose: bool) -> (Vec<Line>, u32, u32) {
    let lang = Lang::of(path);
    let last = |side: fn(&Hunk) -> u32| hunks.last().map_or(0, |h| side(h) as usize + h.lines.len());
    let mut old_read = Reader::new(lang, old, last(|h| h.old_start));
    let mut new_read = Reader::new(lang, new, last(|h| h.new_start));
    let (mut out, mut hidden, mut widest) = (Vec::new(), 0u32, 0u32);
    for hunk in hunks {
        let (mut o, mut n) = (hunk.old_start, hunk.new_start);
        if !all && out.len() >= LONG {
            hidden += hunk.lines.len() as u32;
            continue;
        }
        if !out.is_empty() || o > 1 || n > 1 {
            out.push(Line { kind: LineKind::Gap, old_no: 0, new_no: 0, text: hunk.inside.clone(), spans: Vec::new(), marks: Vec::new(), mate: 0 });
        }
        let mut loose = State::Code;
        for (at, raw) in hunk.lines.iter().enumerate() {
            if !all && out.len() >= LONG + 200 {
                hidden += (hunk.lines.len() - at) as u32;
                break;
            }
            let text = shown(&raw.text);
            let spans = match raw.kind {
                LineKind::Removed => old_read.spans(o, &raw.text, &text, &mut loose),
                _ => new_read.spans(n, &raw.text, &text, &mut loose),
            };
            let (old_no, new_no) = (if raw.kind == LineKind::Added { 0 } else { o }, if raw.kind == LineKind::Removed { 0 } else { n });
            o += (raw.kind != LineKind::Added) as u32;
            n += (raw.kind != LineKind::Removed) as u32;
            widest = widest.max(text.chars().count() as u32);
            out.push(Line { kind: raw.kind, old_no, new_no, text, spans, marks: Vec::new(), mate: 0 });
        }
    }
    mark(&mut out, loose);
    (out, hidden, widest)
}

/// Finds lines that were edited, and what is different about them.
fn mark(lines: &mut [Line], loose: bool) {
    let mut at = 0;
    while at < lines.len() {
        let run = |from: usize, kind| lines[from..].iter().take_while(|l| l.kind == kind).count();
        let gone = run(at, LineKind::Removed);
        let came = run(at + gone, LineKind::Added);
        if gone > 0 && came > 0 {
            let (old, new) = lines[at..at + gone + came].split_at_mut(gone);
            let text = |side: &[Line]| side.iter().map(|l| l.text.as_str()).collect::<Vec<_>>().join("\n");
            let (a, b) = (text(old), text(new));
            let (left, right) = words::edits(&a.split('\n').collect::<Vec<_>>(), &b.split('\n').collect::<Vec<_>>(), loose);
            for (line, edit) in old.iter_mut().zip(left) {
                (line.marks, line.mate) = (edit.marks, edit.mate.map_or(0, |m| new[m].new_no));
            }
            for (line, edit) in new.iter_mut().zip(right) {
                (line.marks, line.mate) = (edit.marks, edit.mate.map_or(0, |m| old[m].old_no));
            }
        }
        at += (gone + came).max(1);
    }
}

/// Knows for every line of a file whether it starts inside a comment or string.
struct Reader<'a> {
    lang: Option<&'static Lang>,
    lines: Vec<(&'a [u8], State)>,
}

impl<'a> Reader<'a> {
    fn new(lang: Option<&'static Lang>, text: Option<&'a [u8]>, last: usize) -> Self {
        let mut lines = Vec::new();
        if let (Some(lang), Some(text)) = (lang, text.filter(|t| t.len() < 1024 * 1024)) {
            let mut state = State::Code;
            for raw in text.split(|b| *b == b'\n').take(last) {
                let raw = raw.strip_suffix(b"\r").unwrap_or(raw);
                lines.push((raw, state));
                lang.read(&shown(raw), &mut state);
            }
        }
        Reader { lang, lines }
    }

    fn spans(&mut self, no: u32, raw: &[u8], text: &str, loose: &mut State) -> Vec<u32> {
        let Some(lang) = self.lang else { return Vec::new() };
        let raw = raw.strip_suffix(b"\r").unwrap_or(raw);
        // without the whole file, carry on from the line before
        let mut state = match self.lines.get((no as usize).wrapping_sub(1)) {
            Some((known, state)) if *known == raw => *state,
            _ => *loose,
        };
        let mut at = 0;
        let out = lang.read(text, &mut state).into_iter().map(|(len, kind)| {
            at += len;
            (text[at - len..at].encode_utf16().count() as u32) << 3 | kind as u32
        });
        let out = out.collect();
        *loose = state;
        out
    }
}

/// A line as people see it: tabs opened up, no carriage return, not endless.
pub fn shown(raw: &[u8]) -> String {
    let raw = raw.strip_suffix(b"\r").unwrap_or(raw);
    let cut = raw.len() > WIDE * 4;
    let text = raw[..raw.len().min(WIDE * 4)].to_str_lossy();
    let mut out = String::with_capacity(text.len() + 8);
    for (n, c) in text.chars().enumerate() {
        if n >= WIDE {
            break;
        }
        match c {
            '\t' => (0..4 - out.chars().count() % 4).for_each(|_| out.push(' ')),
            c if c.is_control() => out.push('\u{fffd}'),
            c => out.push(c),
        }
    }
    if cut || text.chars().count() > WIDE {
        out.push('…');
    }
    out
}

pub fn stamp(hunks: &[Hunk]) -> u64 {
    let mut h = DefaultHasher::new();
    hunks.hash(&mut h);
    h.finish()
}

/// Why two versions can't be compared line by line, if they can't.
pub fn blocked(old: Option<&[u8]>, new: Option<&[u8]>) -> Option<String> {
    let (o, n) = (old.unwrap_or_default(), new.unwrap_or_default());
    if is_binary(o) || is_binary(n) {
        Some(match (old.is_some(), new.is_some()) {
            (true, true) => format!("Not a text file. It went from {} to {}.", size(o.len()), size(n.len())),
            (false, _) => format!("Not a text file, {}.", size(n.len())),
            (_, false) => format!("Not a text file. It was {}.", size(o.len())),
        })
    } else if o.len().max(n.len()) > HUGE {
        Some(format!("Too big to show, {}.", size(o.len().max(n.len()))))
    } else {
        None
    }
}

/// Whether this is a picture of a kind the app can draw.
fn is_picture(b: &[u8]) -> bool {
    let bmp = || b.starts_with(b"BM") && b.get(2..6).is_some_and(|n| n == (b.len() as u32).to_le_bytes());
    b.starts_with(b"\x89PNG\r\n\x1a\n") || b.starts_with(b"\xff\xd8\xff") || b.starts_with(b"GIF8") || b.starts_with(b"\0\0\x01\0") || (b.starts_with(b"RIFF") && b.get(8..12) == Some(b"WEBP")) || bmp()
}

/// Something that changes when one of the two pictures does. Nothing when they aren't both pictures.
pub fn pictures(old: Option<&[u8]>, new: Option<&[u8]>) -> Option<u64> {
    let mut all = old.iter().chain(&new).peekable();
    all.peek()?;
    if !all.all(|b| is_picture(b) && b.len() <= HUGE) {
        return None;
    }
    let mut h = DefaultHasher::new();
    (old, new).hash(&mut h);
    Some(h.finish())
}

/// What to say when two versions have the same words, but not the same spaces.
pub const ONLY_SPACES: &str = "Only spaces changed.";

/// Puts a diff together from two whole files.
pub fn whole(path: String, old_path: Option<String>, kind: ChangeKind, old: Option<Vec<u8>>, new: Option<Vec<u8>>, all: bool, loose: bool) -> FileDiff {
    let mut out = FileDiff { path, old_path, kind, lines: Vec::new(), hidden: 0, widest: 0, note: blocked(old.as_deref(), new.as_deref()), picture: false, stamp: 0, part: None };
    if out.note.is_none() {
        let how = if loose { compare_loose } else { compare };
        let hunks = how(old.as_deref().unwrap_or_default(), new.as_deref().unwrap_or_default());
        (out.lines, out.hidden, out.widest) = lines_of(&out.path, &hunks, old.as_deref(), new.as_deref(), all, loose);
        out.stamp = stamp(&hunks);
        if hunks.is_empty() {
            out.note = Some(
                match kind {
                    _ if old.is_some() && new.is_some() && old != new => ONLY_SPACES,
                    ChangeKind::Renamed => "The file moved. Its content is the same.",
                    ChangeKind::Edited => "Only the file's permissions or type changed.",
                    _ => "The file is empty.",
                }
                .into(),
            );
        }
    } else if let Some(stamp) = pictures(old.as_deref(), new.as_deref()) {
        (out.picture, out.stamp) = (true, stamp);
    }
    out
}

pub fn size(bytes: usize) -> String {
    match bytes {
        0..1024 => format!("{bytes} bytes"),
        1024..1_048_576 => format!("{} KB", bytes.div_ceil(1024)),
        _ => format!("{:.1} MB", bytes as f64 / 1_048_576.0),
    }
}

/// The bytes of a file before and after a change, where there are any.
pub type Versions = (Option<Vec<u8>>, Option<Vec<u8>>);

/// One changed file between two trees, with the blobs to compare.
pub struct Pair {
    pub sum: FileSum,
    pub old: Option<ObjectId>,
    pub new: Option<ObjectId>,
}

/// The files a commit changes, compared with its first parent.
pub fn pairs(repo: &gix::Repository, id: ObjectId) -> Outcome<Vec<Pair>> {
    let commit = repo.find_commit(id).map_err(unreadable)?;
    let tree = commit.tree().map_err(unreadable)?;
    // a parent that a shallow clone left out counts as nothing before
    let parent = commit.parent_ids().next().and_then(|p| repo.find_commit(p).ok()).and_then(|c| c.tree().ok());
    between(repo, parent.as_ref(), &tree)
}

/// The files that differ between two trees, without their numbers of lines.
pub fn between(repo: &gix::Repository, old: Option<&gix::Tree>, new: &gix::Tree) -> Outcome<Vec<Pair>> {
    let changes = repo.diff_tree_to_tree(old, Some(new), None).map_err(unreadable)?;
    let text = |b: &gix::bstr::BString| b.to_str_lossy().into_owned();
    let mut out = Vec::new();
    for c in changes {
        let (path, old_path, old, new, modes, kind) = match c {
            ChangeDetached::Addition { location, entry_mode, id, .. } => (text(&location), None, None, Some(id), [entry_mode; 2], ChangeKind::New),
            ChangeDetached::Deletion { location, entry_mode, id, .. } => (text(&location), None, Some(id), None, [entry_mode; 2], ChangeKind::Deleted),
            ChangeDetached::Modification { location, previous_entry_mode, previous_id, entry_mode, id } => {
                (text(&location), None, Some(previous_id), Some(id), [previous_entry_mode, entry_mode], ChangeKind::Edited)
            }
            ChangeDetached::Rewrite { source_location, source_entry_mode, source_id, entry_mode, location, id, copy, .. } => {
                let kind = if copy { ChangeKind::New } else { ChangeKind::Renamed };
                (text(&location), (!copy).then(|| text(&source_location)), (!copy).then_some(source_id), Some(id), [source_entry_mode, entry_mode], kind)
            }
        };
        if modes.iter().any(|m| m.is_tree()) {
            continue;
        }
        let kind = if modes.iter().any(|m| m.is_commit()) { ChangeKind::Submodule } else { kind };
        out.push(Pair { sum: FileSum { path, old_path, kind, added: 0, removed: 0, binary: false }, old, new });
    }
    out.sort_by_cached_key(|p| super::order::by_path(&p.sum.path));
    Ok(out)
}

fn blob(repo: &gix::Repository, id: Option<ObjectId>) -> Outcome<Option<Vec<u8>>> {
    id.map(|id| repo.find_blob(id).map(|mut b| b.take_data()).map_err(unreadable)).transpose()
}

/// Counts the lines that came and went.
pub fn tally(repo: &gix::Repository, files: &mut [Pair]) {
    let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(8);
    let share = files.len().div_ceil(threads).max(8);
    let shared = repo.clone().into_sync();
    std::thread::scope(|s| {
        for part in files.chunks_mut(share) {
            let shared = &shared;
            s.spawn(move || {
                let repo = shared.to_thread_local();
                for f in part.iter_mut().filter(|f| f.sum.kind != ChangeKind::Submodule) {
                    let (Ok(old), Ok(new)) = (blob(&repo, f.old), blob(&repo, f.new)) else { continue };
                    let (old, new) = (old.unwrap_or_default(), new.unwrap_or_default());
                    if big::pointer(&old).is_some() || big::pointer(&new).is_some() || is_binary(&old) || is_binary(&new) || old.len().max(new.len()) > HUGE {
                        f.sum.binary = true;
                    } else {
                        (f.sum.added, f.sum.removed) = count(&old, &new);
                    }
                }
            });
        }
    });
}

/// The files a commit changes.
pub fn paths(repo: &gix::Repository, id: ObjectId) -> Outcome<Vec<String>> {
    Ok(pairs(repo, id)?.into_iter().map(|p| p.sum.path).collect())
}

/// Everything about a commit except the content of its diffs.
pub fn detail(repo: &gix::Repository, history: Option<&History>, id: ObjectId) -> Outcome<Detail> {
    let commit = repo.find_commit(id).map_err(unreadable)?;
    let message = commit.message().map_err(unreadable)?;
    let author = commit.author().map_err(unreadable)?;
    let email = author.email.trim().to_str_lossy().into_owned();
    // git takes such a commit for the first one ever, which added every file there is
    let cut = cut_off(repo).contains(&id);
    let mut files = if cut { Vec::new() } else { pairs(repo, id)? };
    tally(repo, &mut files);
    Ok(Detail {
        cut,
        id,
        short: commit.id().shorten_or_id().to_string(),
        title: Some(message.summary().to_str_lossy().trim().to_string()).filter(|t| !t.is_empty()).unwrap_or_else(|| "No message".into()),
        body: message.body.map(|b| b.to_str_lossy().trim().to_string()).unwrap_or_default(),
        author: author.name.trim().to_str_lossy().into_owned(),
        you: history.is_some_and(|h| h.is_you(&email)),
        email,
        signed: signs::kind(&commit),
        time: commit.time().map(|t| t.seconds).unwrap_or_default(),
        parents: commit.parent_ids().map(|p| p.detach()).collect(),
        mine: history.is_some_and(|h| h.contains(&id)),
        files: files.into_iter().map(|f| f.sum).collect(),
    })
}

/// The diff of one file in a commit, against its first parent.
pub fn in_commit(repo: &gix::Repository, id: ObjectId, path: &str, all: bool, loose: bool) -> Outcome<FileDiff> {
    let pair = pairs(repo, id)?.into_iter().find(|p| p.sum.path == path).ok_or_else(|| super::Fault::other("This commit doesn't change that file."))?;
    of_pair(repo, &pair, all, loose)
}

/// Says how a submodule changed.
pub fn part_note(old: Option<ObjectId>, new: Option<ObjectId>) -> String {
    let short = |id: ObjectId| id.to_hex_with_len(7).to_string();
    match (old, new) {
        (None, Some(new)) => format!("Another repository inside this one, at {}.", short(new)),
        (Some(old), None) => format!("There was another repository here, at {}.", short(old)),
        (Some(old), Some(new)) if old != new => format!("Another repository inside this one. It moved from {} to {}.", short(old), short(new)),
        _ => "Another repository inside this one.".into(),
    }
}

/// The lines of one changed file.
pub fn of_pair(repo: &gix::Repository, pair: &Pair, all: bool, loose: bool) -> Outcome<FileDiff> {
    let FileSum { path, old_path, kind, .. } = pair.sum.clone();
    if kind == ChangeKind::Submodule {
        let part = repo.workdir().and_then(|root| parts::between(root, &path, pair.old, pair.new));
        let note = Some(part_note(pair.old, pair.new));
        return Ok(FileDiff { path, old_path, kind, lines: Vec::new(), hidden: 0, widest: 0, note, picture: false, stamp: 0, part });
    }
    let (old, new) = (blob(repo, pair.old)?, blob(repo, pair.new)?);
    if let Some((note, picture)) = big::told(repo, old.as_deref(), new.as_deref()) {
        return Ok(FileDiff { path, old_path, kind, lines: Vec::new(), hidden: 0, widest: 0, note: Some(note), picture: picture.is_some(), stamp: picture.unwrap_or_default(), part: None });
    }
    Ok(whole(path, old_path, kind, old, new, all, loose))
}

/// A file before and after a commit.
pub fn versions(repo: &gix::Repository, id: ObjectId, path: &str) -> Outcome<Versions> {
    let pair = pairs(repo, id)?.into_iter().find(|p| p.sum.path == path).ok_or_else(|| super::Fault::other("This commit doesn't change that file."))?;
    both(repo, &pair)
}

pub fn both(repo: &gix::Repository, pair: &Pair) -> Outcome<Versions> {
    Ok(big::full(repo, (blob(repo, pair.old)?, blob(repo, pair.new)?)))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(hunks: &[Hunk]) -> String {
        let mut out = String::new();
        for h in hunks {
            out += &format!("@{},{}@{}\n", h.old_start, h.new_start, h.inside);
            for l in &h.lines {
                out += match l.kind {
                    LineKind::Added => "+",
                    LineKind::Removed => "-",
                    _ => " ",
                };
                out += &String::from_utf8_lossy(&l.text);
                out += if l.unfinished { "$\n" } else { "\n" };
            }
        }
        out
    }

    #[test]
    fn keeps_three_lines_around_and_joins_close_changes() {
        let old: String = (1..=30).map(|n| format!("{n}\n")).collect();
        let new = old.replace("\n10\n", "\nten\n").replace("\n15\n", "\n").replace("\n28\n", "\n28\nmore\n");
        assert_eq!(text(&compare(old.as_bytes(), new.as_bytes())), "@7,7@\n 7\n 8\n 9\n-10\n+ten\n 11\n 12\n 13\n 14\n-15\n 16\n 17\n 18\n@26,25@\n 26\n 27\n 28\n+more\n 29\n 30\n");
    }

    #[test]
    fn a_missing_last_line_break_is_a_change() {
        assert_eq!(text(&compare(b"a\nb", b"a\nb\n")), "@1,1@\n a\n-b$\n+b\n");
    }

    #[test]
    fn new_and_emptied_files() {
        assert_eq!(text(&compare(b"", b"a\nb\n")), "@0,1@\n+a\n+b\n");
        assert_eq!(text(&compare(b"a\n", b"")), "@1,0@\n-a\n");
    }

    #[test]
    fn lines_are_numbered_on_both_sides() {
        let (lines, hidden, widest) = lines_of("a.ts", &compare(b"let a = 1;\nx\n", b"let b = 2;\n\tyy\nx\n"), None, None, false, false);
        let nos: Vec<_> = lines.iter().map(|l| (l.kind, l.old_no, l.new_no)).collect();
        assert_eq!(nos, [(LineKind::Removed, 1, 0), (LineKind::Added, 0, 1), (LineKind::Added, 0, 2), (LineKind::Same, 2, 3)]);
        assert_eq!((hidden, widest, lines[2].text.as_str()), (0, 10, "    yy"));
        assert_eq!(lines[0].spans.iter().map(|s| s >> 3).sum::<u32>(), 10);
    }

    #[test]
    fn a_comment_opened_far_above_still_counts() {
        let old = format!("/*\n{}*/\nlet a = 1;\n", "words\n".repeat(20));
        let new = old.replacen("words\nwords\n*/", "words\nreturn\n*/", 1);
        let (lines, ..) = lines_of("a.ts", &compare(old.as_bytes(), new.as_bytes()), Some(old.as_bytes()), Some(new.as_bytes()), false, false);
        let changed = lines.iter().find(|l| l.kind == LineKind::Added).unwrap();
        assert_eq!(changed.spans, [6 << 3 | 2]);
    }

    #[test]
    fn huge_files_are_compared_at_once() {
        let old: String = (0..200_000).map(|n| format!("row {n}\n")).collect();
        let new: String = (0..200_000).map(|n| if n % 7 == 3 { format!("other  {n}\n") } else { format!("row {n}\n") }).collect();
        let quick = std::time::Instant::now();
        let hunks = compare(old.as_bytes(), new.as_bytes());
        assert_eq!(count(old.as_bytes(), new.as_bytes()), (28_571, 28_571));
        assert_eq!(compare_loose(old.as_bytes(), new.as_bytes()).len(), hunks.len());
        assert!(quick.elapsed().as_secs() < 5, "{:?}", quick.elapsed());
        // each side is whole again when the other one is left out
        let side = |not: LineKind| hunks.iter().flat_map(|h| &h.lines).filter(|l| l.kind != not).map(|l| l.text.clone()).collect::<Vec<_>>();
        let lines = |text: &str| text.lines().take(199_999).map(|l| l.as_bytes().to_vec()).collect::<Vec<_>>();
        assert_eq!(hunks.len(), 1);
        assert!(side(LineKind::Added)[..199_990] == lines(&old)[..199_990] && side(LineKind::Removed)[..199_990] == lines(&new)[..199_990]);
        assert_eq!(way_of_git(Some(old.as_bytes()), Some(new.as_bytes())), "--diff-algorithm=myers");
        assert_eq!(way_of_git(Some(b"a\n"), None), "--diff-algorithm=histogram");
    }

    #[test]
    fn spaces_can_be_ignored() {
        let (old, new) = (b"if a {\ngo( 1 );\n}\nend\n" as &[u8], b"if a {\n\tif b {\n\t\tgo(1);\n\t}\n}\nend\nstop\n" as &[u8]);
        assert_eq!(text(&compare_loose(old, new)), "@1,1@\n if a {\n+\tif b {\n \t\tgo(1);\n+\t}\n }\n end\n+stop\n");
        assert_eq!(text(&compare_loose(b"{\n\t{\n\t}\n}\n", b"{\n}\n")), "@1,1@\n {\n-\t{\n-\t}\n }\n");
        assert!(compare_loose(b"a  b\r\nc", b"ab\n c\n").is_empty());
        let said = |new: &[u8]| whole("a".into(), None, ChangeKind::Edited, Some(b"a b".to_vec()), Some(new.to_vec()), false, true).note;
        assert_eq!((said(b"a  b"), said(b"a c")), (Some(ONLY_SPACES.to_string()), None));
    }

    #[test]
    fn edited_lines_know_each_other() {
        let (lines, ..) = lines_of("a", &compare(b"x\nlead is 15\n", b"x\nnew\nlead is 40\n"), None, None, false, false);
        let all: Vec<_> = lines.iter().map(|l| (l.old_no, l.new_no, l.mate, l.marks.clone())).collect();
        assert_eq!(all, [(1, 1, 0, vec![]), (2, 0, 3, vec![8, 10]), (0, 2, 0, vec![]), (0, 3, 2, vec![8, 10])]);
    }

    #[test]
    fn endless_lines_are_cut() {
        assert_eq!(shown("x".repeat(5000).as_bytes()).chars().count(), WIDE + 1);
    }
}

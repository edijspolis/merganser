//! Files that two sides changed in the same place, and what someone decided about them.

use std::collections::BTreeMap;
use std::hash::{DefaultHasher, Hash, Hasher};

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look};
use super::diff::{self, Line, LineKind};
use super::fault::unreadable;
use super::lex::{Lang, State};
use super::ops::{self, Joined};
use super::repo::{doing, Doing, Repo};
use super::{refs, tidy, Fault, FaultKind, Outcome};

/// Longer than any row of signs in a real file, so git's marks can't be mistaken for content.
const MARK: usize = 61;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Take {
    Ours,
    Theirs,
    /// Your lines first, then the other side's.
    Both,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ClashKind {
    /// Some lines need a decision.
    Lines,
    /// You deleted the file, the other side changed it.
    WeDeleted,
    /// The other side deleted the file, you changed it.
    TheyDeleted,
    /// The file has to be taken whole from one side, like a picture.
    Whole,
    /// Someone already sorted it out in another program.
    Settled,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum Piece {
    Text(Vec<Vec<u8>>),
    Spot { ours: Vec<Vec<u8>>, theirs: Vec<Vec<u8>> },
}

#[derive(Clone, Debug, Hash)]
pub struct ClashFile {
    pub path: String,
    pub kind: ClashKind,
    pub pieces: Vec<Piece>,
    /// The pieces come from the file on disk, because someone changed it there.
    from_disk: bool,
    /// Mode and id of the base, our side and their side.
    stages: [Option<(String, ObjectId)>; 3],
}

#[derive(Clone, Debug)]
pub struct Clash {
    pub doing: Option<Doing>,
    /// The branch you're on.
    pub ours: String,
    /// What is coming in.
    pub theirs: String,
    pub files: Vec<ClashFile>,
}

/// The decisions for one file. Files that are taken whole have a single one.
#[derive(Clone, Debug)]
pub struct Choice {
    pub path: String,
    pub takes: Vec<Take>,
    /// Lines that someone wrote themselves. They count more than what was taken.
    pub edits: Vec<Edit>,
    pub stamp: u64,
}

/// Lines written by hand, in the place of others.
#[derive(Clone, Debug)]
pub struct Edit {
    /// The number of the piece.
    pub piece: usize,
    /// Which of its lines they replace. A place with a decision is always replaced as a whole.
    pub from: usize,
    pub to: usize,
    /// Without the ends of the lines, which will be those of the file.
    pub lines: Vec<String>,
}

impl ClashFile {
    pub fn spots(&self) -> usize {
        match self.kind {
            ClashKind::Lines => self.pieces.iter().filter(|p| matches!(p, Piece::Spot { .. })).count(),
            ClashKind::Settled => 0,
            _ => 1,
        }
    }

    pub fn stamp(&self) -> u64 {
        let mut h = DefaultHasher::new();
        self.hash(&mut h);
        h.finish()
    }

    fn spot(&self, n: usize) -> Option<[&[Vec<u8>]; 2]> {
        let mut all = self.pieces.iter().filter_map(|p| match p {
            Piece::Spot { ours, theirs } => Some([ours.as_slice(), theirs.as_slice()]),
            _ => None,
        });
        all.nth(n)
    }

    /// Whether these edits are about lines that exist, and none about the same ones as another.
    fn fits(&self, edits: &[Edit]) -> bool {
        let each = edits.iter().all(|e| match self.pieces.get(e.piece) {
            Some(Piece::Text(t)) => e.from <= e.to && e.to <= t.len(),
            Some(Piece::Spot { .. }) => edits.iter().filter(|o| o.piece == e.piece).count() == 1,
            None => false,
        });
        each && edits.windows(2).all(|w| w[0].piece < w[1].piece || (w[0].piece == w[1].piece && w[0].to <= w[1].from))
    }

    /// The whole text with the decisions in place. The edits are in order.
    fn text(&self, takes: &[Take], edits: &[Edit]) -> Vec<u8> {
        let all = || self.pieces.iter().flat_map(|p| match p {
            Piece::Text(t) => t.iter().chain(&[]),
            Piece::Spot { ours, theirs } => ours.iter().chain(theirs),
        });
        let windows = all().filter(|l| l.ends_with(b"\r\n")).count() * 2 > all().count();
        let end: &[u8] = if windows { b"\r\n" } else { b"\n" };
        let written: Vec<Vec<Vec<u8>>> = edits.iter().map(|e| e.lines.iter().map(|l| [l.as_bytes(), end].concat()).collect()).collect();
        let mut lines: Vec<&[u8]> = Vec::new();
        let mut takes = takes.iter();
        // the last line is one that someone wrote
        let mut by_hand = false;
        for (n, piece) in self.pieces.iter().enumerate() {
            let mine = || edits.iter().zip(&written).filter(move |(e, _)| e.piece == n);
            match piece {
                Piece::Text(t) => {
                    let mut at = 0;
                    for (e, new) in mine() {
                        lines.extend(t[at..e.from].iter().map(|l| l.as_slice()));
                        lines.extend(new.iter().map(|l| l.as_slice()));
                        at = e.to;
                        by_hand = !new.is_empty();
                    }
                    lines.extend(t[at..].iter().map(|l| l.as_slice()));
                    by_hand &= at == t.len();
                }
                Piece::Spot { ours, theirs } => {
                    let take = takes.next().copied().unwrap_or(Take::Ours);
                    if let Some((_, new)) = mine().next() {
                        lines.extend(new.iter().map(|l| l.as_slice()));
                        by_hand = !new.is_empty();
                        continue;
                    }
                    by_hand = false;
                    lines.extend(ours.iter().filter(|_| take != Take::Theirs).map(|l| l.as_slice()));
                    lines.extend(theirs.iter().filter(|_| take != Take::Ours).map(|l| l.as_slice()));
                }
            }
        }
        let last = lines.len().saturating_sub(1);
        let mut out = Vec::new();
        for (i, line) in lines.into_iter().enumerate() {
            out.extend_from_slice(line);
            if i != last && !line.ends_with(b"\n") {
                out.extend_from_slice(end);
            }
        }
        // a file that ends without a new line still does
        let open = match self.pieces.last() {
            Some(Piece::Text(t)) => t.last(),
            Some(Piece::Spot { ours, theirs }) => ours.last().or(theirs.last()),
            None => None,
        };
        if by_hand && open.is_some_and(|l| !l.ends_with(b"\n")) {
            out.truncate(out.len() - end.len());
        }
        out
    }

    /// The pieces as they are in the file, but without the ends of the lines: plain text, ours and theirs. Nothing comes
    /// back when they aren't text that can be written back the same.
    pub fn plain(&self) -> Option<Vec<[Vec<String>; 3]>> {
        let read = |lines: &[Vec<u8>]| -> Option<Vec<String>> {
            let one = |l: &Vec<u8>| {
                let l = l.strip_suffix(b"\n").unwrap_or(l);
                String::from_utf8(l.strip_suffix(b"\r").unwrap_or(l).to_vec()).ok()
            };
            lines.iter().map(one).collect()
        };
        let piece = |p: &Piece| match p {
            Piece::Text(t) => Some([read(t)?, Vec::new(), Vec::new()]),
            Piece::Spot { ours, theirs } => Some([Vec::new(), read(ours)?, read(theirs)?]),
        };
        self.pieces.iter().map(piece).collect()
    }

    /// The pieces as coloured lines: plain text, ours and theirs.
    pub fn shown(&self) -> Vec<[Vec<Line>; 3]> {
        let lang = Lang::of(&self.path);
        let mut state = State::Code;
        let read = |lines: &[Vec<u8>], state: &mut State| -> Vec<Line> { lines.iter().map(|raw| coloured(lang, diff::shown(raw.strip_suffix(b"\n").unwrap_or(raw)), state)).collect() };
        let mut out = Vec::new();
        for piece in &self.pieces {
            match piece {
                Piece::Text(t) => out.push([read(t, &mut state), Vec::new(), Vec::new()]),
                Piece::Spot { ours, theirs } => {
                    let mut other = state;
                    let ours = read(ours, &mut state);
                    out.push([Vec::new(), ours, read(theirs, &mut other)]);
                }
            }
        }
        out
    }
}

fn coloured(lang: Option<&'static Lang>, text: String, state: &mut State) -> Line {
    let mut at = 0;
    let spans = lang.map(|l| l.read(&text, state)).unwrap_or_default().into_iter().map(|(len, kind)| {
        at += len;
        (text[at - len..at].encode_utf16().count() as u32) << 3 | kind as u32
    });
    let spans = spans.collect();
    Line { kind: LineKind::Same, old_no: 0, new_no: 0, text, spans, marks: Vec::new(), mate: 0 }
}

/// Lines that someone wrote, in the colours of the file they are for. With `open`, they are as people see them, and
/// otherwise as they are.
pub fn colour(path: &str, lines: Vec<String>, open: bool) -> Vec<Line> {
    let (lang, mut state) = (Lang::of(path), State::Code);
    lines.into_iter().map(|l| coloured(lang, if open { diff::shown(l.as_bytes()) } else { l }, &mut state)).collect()
}

/// The lines of a file with conflicts as they really are, so that someone can change them.
pub fn plain(repo: &Repo, path: &str, stamp: u64) -> Outcome<Vec<[Vec<String>; 3]>> {
    let clash = read(repo)?;
    let file = clash.files.iter().find(|f| f.path == path && f.stamp() == stamp);
    let file = file.ok_or_else(|| Fault::new(FaultKind::Stale, format!("{path} changed in the meantime. Look at its decisions again.")))?;
    file.plain().ok_or_else(|| Fault::other(format!("{path} isn't written in UTF-8, so it can't be edited here.")))
}

pub fn read(repo: &Repo) -> Outcome<Clash> {
    let lib = repo.gix()?;
    let doing = doing(&lib);
    let (ours, theirs) = names(repo, &lib, doing)?;
    let list = cli::done(look(&repo.root).args(["ls-files", "--unmerged", "-z"]), None)?;
    let mut all: BTreeMap<String, [Option<(String, ObjectId)>; 3]> = BTreeMap::new();
    for entry in cli::fields(&list.out) {
        // 100644 <id> 2\tpath
        let text = entry.to_str_lossy();
        let Some((head, path)) = text.split_once('\t') else { continue };
        let f: Vec<&str> = head.split(' ').collect();
        if let [mode, id, stage] = f[..] {
            let id = ObjectId::from_hex(id.as_bytes()).map_err(unreadable)?;
            all.entry(path.to_string()).or_default()[stage.parse::<usize>().unwrap_or(1).clamp(1, 3) - 1] = Some((mode.to_string(), id));
        }
    }
    let mut all: Vec<_> = all.into_iter().collect();
    all.sort_by_cached_key(|(path, _)| super::order::by_path(path));
    let files = all.into_iter().map(|(path, stages)| read_file(repo, &lib, path, stages)).collect::<Outcome<Vec<_>>>()?;
    Ok(Clash { doing, ours, theirs, files })
}

fn read_file(repo: &Repo, lib: &gix::Repository, path: String, stages: [Option<(String, ObjectId)>; 3]) -> Outcome<ClashFile> {
    let mut file = ClashFile { path, kind: ClashKind::Whole, pieces: Vec::new(), from_disk: false, stages };
    let [base, ours, theirs] = &file.stages;
    let (Some(ours), Some(theirs)) = (ours, theirs) else {
        file.kind = match (ours, theirs) {
            (Some(_), None) => ClashKind::TheyDeleted,
            (None, Some(_)) => ClashKind::WeDeleted,
            _ => ClashKind::Settled, // both sides deleted it
        };
        return Ok(file);
    };
    let plain = |e: &(String, ObjectId)| e.0.starts_with("100");
    if !plain(ours) || !plain(theirs) {
        return Ok(file);
    }
    let blob = |e: &(String, ObjectId)| lib.find_blob(e.1).map(|mut b| b.take_data()).map_err(unreadable);
    let (o, t) = (blob(ours)?, blob(theirs)?);
    let b = base.as_ref().filter(|b| plain(b)).map(blob).transpose()?.unwrap_or_default();
    if diff::blocked(Some(&o), Some(&t)).is_some() {
        return Ok(file);
    }
    let dir = ops::scratch(repo)?;
    let names = [("ours", &o), ("base", &b), ("theirs", &t)].map(|(name, text)| (dir.0.join(name), text));
    for (name, text) in &names {
        std::fs::write(name, text)?;
    }
    file.kind = ClashKind::Lines;
    // what git left on disk, if nobody touched it since
    let left = cli::run(look(&repo.root).args(["merge-file", "-p", "-q"]).args(names.iter().map(|n| &n.0)), None)?.out;
    match std::fs::read(repo.root.join(&file.path)) {
        Ok(now) if !same_but_labels(&now, &left) => match split(&now, 7) {
            Some(pieces) if pieces.iter().any(|p| matches!(p, Piece::Spot { .. })) => {
                (file.pieces, file.from_disk) = (pieces, true);
                return Ok(file);
            }
            Some(_) => {
                file.kind = ClashKind::Settled;
                return Ok(file);
            }
            None => {}
        },
        _ => {}
    }
    let mut c = look(&repo.root);
    c.args(["-c", "merge.conflictStyle=merge", "merge-file", "-p", "-q"]).arg(format!("--marker-size={MARK}")).args(names.iter().map(|n| &n.0));
    file.pieces = split(&cli::run(&mut c, None)?.out, MARK).unwrap_or_default();
    Ok(file)
}

/// A file as it was before both changes, on our side and on theirs, with the line ends that are usual in a folder. A side
/// without the file is empty.
pub fn sides(repo: &Repo, path: &str) -> Outcome<(Vec<u8>, Vec<u8>, Vec<u8>)> {
    let clash = read(repo)?;
    let file = clash.files.iter().find(|f| f.path == path).ok_or_else(|| Fault::new(FaultKind::Stale, "This file has no conflict any more."))?;
    let one = |n: usize| -> Outcome<Vec<u8>> {
        match &file.stages[n] {
            Some(_) => Ok(cli::done(look(&repo.root).args(["cat-file", "--filters"]).arg(format!(":{}:{path}", n + 1)), None)?.out),
            None => Ok(Vec::new()),
        }
    };
    Ok((one(0)?, one(1)?, one(2)?))
}

/// Puts a file back to how git left it, with every conflict in it still open.
pub fn restart(repo: &Repo, path: &str) -> Outcome<()> {
    cli::done(git(&repo.root).args(["checkout", "--merge", "--", path]), None).map(drop)
}

/// Compares two texts with conflict marks, whatever the marks call the two sides.
fn same_but_labels(a: &[u8], b: &[u8]) -> bool {
    let clean = |t: &[u8]| -> Vec<Vec<u8>> {
        let mark = |l: &[u8]| ["<<<<<<<", "|||||||", ">>>>>>>"].iter().any(|m| l.starts_with(m.as_bytes()));
        t.split(|c| *c == b'\n').map(|l| l.strip_suffix(b"\r").unwrap_or(l)).map(|l| if mark(l) { l[..7].to_vec() } else { l.to_vec() }).collect()
    };
    clean(a) == clean(b)
}

/// Takes a text with conflict marks apart. Nothing comes back when the marks make no sense.
fn split(text: &[u8], size: usize) -> Option<Vec<Piece>> {
    let mut out = Vec::new();
    let (mut plain, mut ours, mut theirs) = (Vec::new(), Vec::new(), Vec::new());
    let mut at = 0; // 0 outside, 1 ours, 2 base, 3 theirs
    for line in text.split_inclusive(|b| *b == b'\n') {
        let is = |c: u8| line.len() >= size && line[..size].iter().all(|b| *b == c) && matches!(line.get(size), None | Some(b' ' | b'\n' | b'\r'));
        match at {
            0 if is(b'<') => at = 1,
            1 if is(b'|') => at = 2,
            1 | 2 if is(b'=') => at = 3,
            3 if is(b'>') => {
                if !plain.is_empty() {
                    out.push(Piece::Text(std::mem::take(&mut plain)));
                }
                out.push(Piece::Spot { ours: std::mem::take(&mut ours), theirs: std::mem::take(&mut theirs) });
                at = 0;
            }
            0 if is(b'>') => return None,
            0 => plain.push(line.to_vec()),
            1 => ours.push(line.to_vec()),
            2 => {}
            _ => theirs.push(line.to_vec()),
        }
    }
    if !plain.is_empty() {
        out.push(Piece::Text(plain));
    }
    (at == 0).then_some(out)
}

fn short(lib: &gix::Repository, name: &str) -> Option<String> {
    let id = refs::find(lib, name).ok()??;
    Some(gix::prelude::ObjectIdExt::attach(id, lib).shorten_or_id().to_string())
}

/// What the two sides are called.
fn names(repo: &Repo, lib: &gix::Repository, doing: Option<Doing>) -> Outcome<(String, String)> {
    let head = repo.head(lib)?;
    let here = head.branch.or_else(|| short(lib, "HEAD")).unwrap_or_default();
    let text = |name: &str| std::fs::read_to_string(repo.git_dir.join(name)).unwrap_or_default().trim().to_string();
    Ok(match doing {
        Some(Doing::CherryPick) => (here, short(lib, "CHERRY_PICK_HEAD").unwrap_or_default()),
        Some(Doing::Squash) => (here, ops::squashing(lib).map(|s| s.1).unwrap_or_default()),
        Some(Doing::Revert) => (here, short(lib, "REVERT_HEAD").unwrap_or_default()),
        Some(Doing::CleanUp) => ("an earlier commit".into(), "this commit".into()),
        Some(Doing::Rebase) => {
            let dir = if repo.git_dir.join("rebase-merge").exists() { "rebase-merge" } else { "rebase-apply" };
            let onto = text(&format!("{dir}/onto"));
            let branch = ObjectId::from_hex(onto.as_bytes()).ok().and_then(|id| {
                let all = refs::below(lib, "refs/heads/").ok()?;
                all.iter().find(|r| r.own == id).map(|r| r.name.trim_start_matches("refs/heads/").to_string())
            });
            (branch.unwrap_or_else(|| onto.chars().take(7).collect()), text(&format!("{dir}/head-name")).trim_start_matches("refs/heads/").to_string())
        }
        // Merge branch 'main' into storm-alerts
        Some(Doing::Merge) => (here, text("MERGE_MSG").lines().next().and_then(|l| l.split('\'').nth(1)).map(String::from).or_else(|| short(lib, "MERGE_HEAD")).unwrap_or_default()),
        _ => (here, "the stash".into()),
    })
}

/// The commit that last touched one side of a decision.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Said {
    pub summary: String,
    pub who: String,
    pub email: String,
    pub time: i64,
}

pub fn said(repo: &Repo, path: &str, spot: usize, theirs: bool) -> Outcome<Option<Said>> {
    let clash = read(repo)?;
    let Some(file) = clash.files.iter().find(|f| f.path == path) else { return Ok(None) };
    let log = |args: &[&str]| -> Outcome<Option<Said>> {
        let ran = cli::run(look(&repo.root).args(["log", "-1", "--no-show-signature", "--format=%s%x00%an%x00%ae%x00%ct"]).args(args), None)?;
        let text = ran.text();
        let f: Vec<&str> = text.split('\0').collect();
        Ok(if let [s, n, e, t] = f[..] { Some(Said { summary: s.into(), who: n.into(), email: e.into(), time: t.trim().parse().unwrap_or(0) }) } else { None })
    };
    // the branch itself knows who wrote each line, unlike the one commit it becomes
    let squashed = ops::squashing(&repo.gix()?).map(|s| s.0.to_string());
    let rev = match (theirs, clash.doing) {
        (false, _) => "HEAD",
        (true, Some(Doing::Squash)) => squashed.as_deref().unwrap_or("CHERRY_PICK_HEAD"),
        (true, Some(Doing::Merge)) => "MERGE_HEAD",
        // a single commit comes in, so it said it
        (true, Some(Doing::CherryPick)) => return log(&["CHERRY_PICK_HEAD"]),
        (true, Some(Doing::Rebase | Doing::CleanUp)) => return log(&["REBASE_HEAD"]),
        (true, Some(Doing::Revert)) => return Ok(log(&["REVERT_HEAD"])?.map(|s| Said { summary: format!("Undo \"{}\"", s.summary), ..s })),
        (true, _) => return log(&["refs/stash"]),
    };
    let base = match clash.doing {
        Some(Doing::Squash) => cli::run(look(&repo.root).args(["merge-base", "HEAD", squashed.as_deref().unwrap_or("CHERRY_PICK_HEAD")]), None)?.text(),
        Some(Doing::Merge) => cli::run(look(&repo.root).args(["merge-base", "HEAD", "MERGE_HEAD"]), None)?.text(),
        _ => String::new(),
    };
    let since = if base.is_empty() { rev.to_string() } else { format!("{}..{rev}", base.lines().next().unwrap_or_default()) };
    if let Some(range) = file.spot(spot).and_then(|_| place(repo, file, spot, theirs).transpose()).transpose()? {
        let ran = cli::run(look(&repo.root).args(["blame", "--porcelain", "-L", &range, &since, "--", path]), None)?;
        if let Some(said) = newest(&ran.text()) {
            return Ok(Some(said));
        }
    }
    log(&[&since, "--", path])
}

/// Where the lines of one side are in that side's version of the file, as `from,to`.
fn place(repo: &Repo, file: &ClashFile, spot: usize, theirs: bool) -> Outcome<Option<String>> {
    let side = |s: [&[Vec<u8>]; 2]| -> Vec<Vec<u8>> { s[theirs as usize].iter().map(|l| l.trim_end().to_vec()).collect() };
    let Some((_, id)) = &file.stages[1 + theirs as usize] else { return Ok(None) };
    let text = repo.gix()?.find_blob(*id).map_err(unreadable)?.take_data();
    let lines: Vec<&[u8]> = text.split(|b| *b == b'\n').map(|l| l.trim_end()).collect();
    let mut from = 0;
    for n in 0..=spot {
        let Some(want) = file.spot(n).map(side) else { return Ok(None) };
        if want.is_empty() {
            if n == spot {
                return Ok(None);
            }
            continue;
        }
        let Some(at) = (from..=lines.len().saturating_sub(want.len())).find(|i| lines[*i..*i + want.len()].iter().zip(&want).all(|(a, b)| *a == b.as_slice())) else { return Ok(None) };
        from = at + want.len();
        if n == spot {
            return Ok(Some(format!("{},{}", at + 1, from)));
        }
    }
    Ok(None)
}

/// The newest commit in the output of `git blame --porcelain`, older history aside.
fn newest(blame: &str) -> Option<Said> {
    let mut all: Vec<(Said, bool)> = Vec::new();
    for line in blame.lines() {
        if line.starts_with('\t') {
            continue;
        }
        let (key, value) = line.split_once(' ').unwrap_or((line, ""));
        if key == "author" {
            all.push((Said { summary: String::new(), who: value.into(), email: String::new(), time: 0 }, false));
        }
        let Some((said, old)) = all.last_mut() else { continue };
        match key {
            "author-mail" => said.email = value.trim_matches(['<', '>']).into(),
            "committer-time" => said.time = value.parse().unwrap_or(0),
            "summary" => said.summary = value.into(),
            "boundary" => *old = true,
            _ => {}
        }
    }
    all.into_iter().filter(|(_, old)| !old).map(|(s, _)| s).max_by_key(|s| s.time)
}

/// Writes the decisions down and carries on with whatever was under way.
pub fn finish(repo: &Repo, choices: &[Choice]) -> Outcome<Joined> {
    let clash = read(repo)?;
    let lib = repo.gix()?;
    // halfway through a rebase, HEAD is a place nobody wants to go back to
    let start = || ["rebase-merge", "rebase-apply"].iter().find_map(|d| ObjectId::from_hex(std::fs::read(repo.git_dir.join(d).join("orig-head")).ok()?.trim()).ok());
    let before = if matches!(clash.doing, Some(Doing::Rebase | Doing::CleanUp)) { start() } else { None }.or(repo.head(&lib)?.id);
    // check everything before writing anything
    let mut plan = Vec::new();
    let none = (Vec::new(), Vec::new());
    for file in &clash.files {
        let (takes, edits) = if file.spots() == 0 {
            (&none.0, &none.1)
        } else {
            let choice = choices.iter().find(|c| c.path == file.path);
            let choice = choice.filter(|c| c.stamp == file.stamp()).ok_or_else(|| Fault::new(FaultKind::Stale, format!("{} changed in the meantime. Look at its decisions again.", file.path)))?;
            if choice.takes.len() != file.spots() {
                return Err(Fault::other(format!("{} still needs a decision.", file.path)));
            }
            if !file.fits(&choice.edits) {
                return Err(Fault::other(format!("The changes to {} don't fit the file.", file.path)));
            }
            (&choice.takes, &choice.edits)
        };
        plan.push((file, takes, edits));
    }
    for (file, takes, edits) in plan {
        let on_disk = repo.root.join(&file.path);
        let [_, ours, theirs] = &file.stages;
        let side = || if takes.first() == Some(&Take::Theirs) { theirs.clone() } else { ours.clone() };
        let entry = match file.kind {
            ClashKind::Settled => {
                stage(repo, &file.path)?;
                continue;
            }
            ClashKind::Lines if file.from_disk => {
                std::fs::write(&on_disk, file.text(takes, edits))?;
                stage(repo, &file.path)?;
                continue;
            }
            ClashKind::Lines => {
                let id = lib.write_blob(file.text(takes, edits)).map_err(unreadable)?.detach();
                let mode = |n: usize| file.stages[n].as_ref().map(|s| s.0.clone());
                // a changed permission wins over an unchanged one
                Some((if mode(1) == mode(0) { mode(2) } else { mode(1) }.unwrap_or_else(|| "100644".into()), id))
            }
            _ => side(),
        };
        match entry {
            Some((mode, id)) => {
                cli::done(git(&repo.root).args(["update-index", "-z", "--index-info"]), Some(format!("{mode} {id}\t{}\0", file.path).as_bytes()))?;
                if mode != "160000" {
                    cli::done(git(&repo.root).args(["checkout-index", "--force", "--quiet", "-z", "--stdin"]), Some(format!("{}\0", file.path).as_bytes()))?;
                }
            }
            None => {
                cli::done(git(&repo.root).args(["update-index", "--force-remove", "--"]).arg(&file.path), None)?;
                if on_disk.symlink_metadata().is_ok() {
                    std::fs::remove_file(on_disk)?;
                }
            }
        }
    }
    carry_on(repo, clash.doing, before)
}

fn stage(repo: &Repo, path: &str) -> Outcome<()> {
    cli::done(git(&repo.root).args(["update-index", "--add", "--remove", "--"]).arg(path), None)?;
    Ok(())
}

fn carry_on(repo: &Repo, doing: Option<Doing>, before: Option<ObjectId>) -> Outcome<Joined> {
    let Some(name) = doing.and_then(command) else { return Ok(Joined::Nothing) };
    // of several commits, some may be in the branch already
    let before = ops::sequence_start(repo).or(before);
    let ran = if doing == Some(Doing::CleanUp) { tidy::carry_on(repo)? } else { cli::run(git(&repo.root).args([name, "--continue"]), None)? };
    let ran = if matches!(doing, Some(Doing::CherryPick | Doing::Squash | Doing::Revert)) { ops::past_empty(repo, name, ran)? } else { ran };
    ops::forget_squash(repo);
    if ran.ok() || ops::unmerged(repo)? {
        return ops::joined(repo, before, ran);
    }
    Err(Fault::from_git(&ran.printed()))
}

fn command(doing: Doing) -> Option<&'static str> {
    match doing {
        Doing::Merge => Some("merge"),
        Doing::CherryPick | Doing::Squash => Some("cherry-pick"),
        Doing::Revert => Some("revert"),
        Doing::Rebase | Doing::CleanUp => Some("rebase"),
        Doing::Bisect | Doing::Other => None,
    }
}

/// Puts everything back the way it was before.
pub fn cancel(repo: &Repo) -> Outcome<()> {
    let name = doing(&repo.gix()?).and_then(command).ok_or_else(|| Fault::other("There is nothing to cancel."))?;
    ops::back_out(repo, name, ops::sequence_start(repo))?;
    ops::forget_squash(repo);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn takes_marks_apart() {
        let text = b"a\n<<<<<<< HEAD\nours\n||||||| base\nold\n=======\ntheirs\n>>>>>>> main\nb\n";
        let got = split(text, 7).unwrap();
        assert_eq!(got.len(), 3);
        assert_eq!(got[1], Piece::Spot { ours: vec![b"ours\n".to_vec()], theirs: vec![b"theirs\n".to_vec()] });
        assert!(split(b"<<<<<<< HEAD\nours\n", 7).is_none());
        assert_eq!(split(b"Title\n=======\n", 7).unwrap(), [Piece::Text(vec![b"Title\n".to_vec(), b"=======\n".to_vec()])]);
    }

    #[test]
    fn puts_in_what_was_written() {
        let file = |text: &[u8]| ClashFile { path: "a.txt".into(), kind: ClashKind::Lines, pieces: split(text, 7).unwrap(), from_disk: false, stages: [None, None, None] };
        let edit = |piece, from, to, lines: &[&str]| Edit { piece, from, to, lines: lines.iter().map(|l| l.to_string()).collect() };
        let f = file(b"a\nb\nc\n<<<<<<<\nours\n=======\ntheirs\n>>>>>>>\nd\ne");
        let say = |f: &ClashFile, edits: &[Edit]| {
            assert!(f.fits(edits));
            String::from_utf8(f.text(&[Take::Theirs], edits)).unwrap()
        };
        assert_eq!(say(&f, &[]), "a\nb\nc\ntheirs\nd\ne");
        assert_eq!(say(&f, &[edit(0, 0, 1, &["A", "AA"]), edit(0, 2, 2, &["new"]), edit(1, 0, 0, &["mine"]), edit(2, 1, 2, &["E"])]), "A\nAA\nb\nnew\nc\nmine\nd\nE", "no new line at the end, as before");
        assert_eq!(say(&f, &[edit(1, 0, 0, &[]), edit(2, 0, 2, &[])]), "a\nb\nc\n");
        assert_eq!(say(&f, &[edit(2, 2, 2, &["f"])]), "a\nb\nc\ntheirs\nd\ne\nf");
        for wrong in [vec![edit(3, 0, 0, &[])], vec![edit(0, 2, 4, &[])], vec![edit(0, 1, 3, &[]), edit(0, 2, 3, &[])], vec![edit(1, 0, 0, &[]), edit(1, 0, 0, &[])], vec![edit(2, 0, 1, &[]), edit(0, 0, 1, &[])]] {
            assert!(!f.fits(&wrong), "{wrong:?}");
        }
        // the ends of the lines are those of the file
        let w = file(b"a\r\n<<<<<<<\r\nours\r\n=======\r\ntheirs\r\n>>>>>>>\r\n\tb\r\n");
        assert_eq!(say(&w, &[edit(0, 0, 1, &["x"]), edit(1, 0, 0, &["m", "n"])]), "x\r\nm\r\nn\r\n\tb\r\n");
        assert_eq!(w.plain().unwrap()[2][0], ["\tb"], "tabs stay tabs");
        assert!(file(b"\xff\n").plain().is_none());
    }

    #[test]
    fn labels_dont_matter() {
        assert!(same_but_labels(b"<<<<<<< HEAD\r\nx\r\n", b"<<<<<<< a/b\nx\n"));
        assert!(!same_but_labels(b"<<<<<<< HEAD\nx\n", b"<<<<<<< HEAD\ny\n"));
    }
}

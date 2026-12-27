//! The story of a single file: the commits that changed it, and who last changed each of its lines.

use std::borrow::Cow;
use std::collections::HashMap;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, look, Stop};
use super::diff::{self, ChangeKind, Hunk, Line, LineKind, RawLine};
use super::fault::unreadable;
use super::repo::Repo;
use super::{Fault, Outcome};

/// A commit that changed the file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Step {
    pub id: ObjectId,
    pub summary: String,
    pub author: String,
    pub email: String,
    pub time: i64,
    pub kind: ChangeKind,
    /// What the file was called after it, and before when that was something else.
    pub path: String,
    pub old_path: Option<String>,
}

/// The commits that changed a file, newest first, also from before it was renamed.
/// They start at `from`, or where you are. The flag says that there are more than `most`.
pub fn history(repo: &Repo, path: &str, from: Option<ObjectId>, most: usize, stop: &Stop) -> Outcome<(Vec<Step>, bool)> {
    let Some(from) = from.map_or_else(|| Ok(repo.head(&repo.gix()?)?.id), |id| Ok::<_, Fault>(Some(id)))? else { return Ok((Vec::new(), false)) };
    let mut c = look(&repo.root);
    c.args(["log", "--follow", "--no-show-signature", "--no-color", "-z", "--name-status", "--format=%x01%H%x00%s%x00%an%x00%ae%x00%ct"]);
    c.arg(format!("-n{}", most + 1)).arg(from.to_string()).arg("--").arg(path);
    let ran = cli::watched(&mut c, stop, |_| {})?;
    let mut steps = read_log(&ran.out, path);
    let more = steps.len() > most;
    steps.truncate(most);
    Ok((steps, more))
}

fn read_log(out: &[u8], path: &str) -> Vec<Step> {
    let mut parts = out.split(|b| *b == 0).map(|p| p.to_str_lossy()).peekable();
    let (mut steps, mut now) = (Vec::new(), path.to_string());
    while let Some(part) = parts.next() {
        let Some(id) = part.strip_prefix('\u{1}').and_then(|id| ObjectId::from_hex(id.as_bytes()).ok()) else { continue };
        let mut next = || parts.next().unwrap_or_default().into_owned();
        let (summary, author, email, time) = (next(), next(), next(), next().trim().parse().unwrap_or(0));
        let mut step = Step { id, summary, author, email, time, kind: ChangeKind::Edited, path: now.clone(), old_path: None };
        // a merge may come without a file
        if let Some(status) = parts.next_if(|p| !p.starts_with('\u{1}')) {
            let mut name = || parts.next_if(|p| !p.starts_with('\u{1}')).map(|p| p.into_owned());
            let status = status.trim();
            step.kind = match status.chars().next() {
                Some('A' | 'C') => ChangeKind::New,
                Some('D') => ChangeKind::Deleted,
                Some('R') => ChangeKind::Renamed,
                _ => ChangeKind::Edited,
            };
            let first = name();
            if status.starts_with(['R', 'C']) {
                step.path = name().unwrap_or(step.path);
                step.old_path = first.filter(|_| step.kind == ChangeKind::Renamed);
            } else if let Some(first) = first {
                step.path = first;
            }
            now = step.old_path.clone().unwrap_or_else(|| step.path.clone());
        }
        steps.push(step);
    }
    steps
}

/// A commit that some lines come from.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Origin {
    /// Nothing for lines that aren't committed yet.
    pub id: Option<ObjectId>,
    pub summary: String,
    pub author: String,
    pub email: String,
    pub time: i64,
    /// What the file was called there.
    pub path: String,
    /// The version before it, and the file's name in that.
    pub before: Option<(ObjectId, String)>,
}

#[derive(Clone, Debug, Default)]
pub struct Blame {
    pub origins: Vec<Origin>,
    pub lines: Vec<Line>,
    /// For every line the number of its origin.
    pub from: Vec<u32>,
    pub hidden: u32,
    pub widest: u32,
    /// Shown in place of lines, for pictures and the like.
    pub note: Option<String>,
}

/// Who last changed each line, in the version of a commit, or in the file as it is on disk now.
pub fn blame(repo: &Repo, path: &str, at: Option<ObjectId>, all: bool, stop: &Stop) -> Outcome<Blame> {
    if let Some(note) = unfit(repo, path, at)? {
        return Ok(Blame { note: Some(note), ..Default::default() });
    }
    let mut c = look(&repo.root);
    c.args(["blame", "--porcelain"]).args(at.map(|id| id.to_string())).arg("--").arg(path);
    let ran = cli::watched(&mut c, stop, |_| {}).map_err(|f| if f.detail.contains("no such path") { Fault::other("This file isn't committed yet, so all of it is yours.") } else { f })?;
    let (origins, raw, mut from) = read_blame(&ran.out);
    let text = raw.join(&b'\n');
    let lines = raw.iter().map(|t| RawLine { kind: LineKind::Same, text: t.to_vec(), unfinished: false }).collect();
    let hunk = Hunk { old_start: 1, new_start: 1, lines, inside: String::new() };
    let (lines, hidden, widest) = diff::lines_of(path, &[hunk], None, Some(&text), all, false);
    from.truncate(lines.len());
    let note = lines.is_empty().then(|| "The file is empty.".to_string());
    Ok(Blame { origins, lines, from, hidden, widest, note })
}

/// Why a file has no lines to show, if it hasn't.
fn unfit(repo: &Repo, path: &str, at: Option<ObjectId>) -> Outcome<Option<String>> {
    let text = match at {
        Some(id) => {
            let lib = repo.gix()?;
            let tree = lib.find_commit(id).map_err(unreadable)?.tree().map_err(unreadable)?;
            let Some(entry) = tree.lookup_entry_by_path(path).map_err(unreadable)? else { return Ok(Some("The file isn't there in this version.".into())) };
            if !entry.mode().is_blob_or_symlink() {
                return Ok(Some("This is a folder or another repository, not a file.".into()));
            }
            let text = lib.find_blob(entry.object_id()).map_err(unreadable)?.take_data();
            text
        }
        None => {
            let file = repo.root.join(path);
            match file.symlink_metadata() {
                Err(_) => return Ok(Some("The file isn't there any more.".into())),
                Ok(m) if m.is_dir() => return Ok(Some("This is a folder or another repository, not a file.".into())),
                Ok(m) if m.is_symlink() => return Ok(None),
                Ok(m) if m.len() > diff::HUGE as u64 => return Ok(Some(format!("Too big to show, {}.", diff::size(m.len() as usize)))),
                Ok(_) => std::fs::read(file)?,
            }
        }
    };
    Ok(diff::blocked(None, Some(&text)))
}

type Read<'a> = (Vec<Origin>, Vec<&'a [u8]>, Vec<u32>);

/// Reads `git blame --porcelain`, which tells about a commit only the first time it comes up.
fn read_blame(out: &[u8]) -> Read<'_> {
    let (mut origins, mut lines, mut from): Read = Default::default();
    let mut known: HashMap<ObjectId, u32> = HashMap::new();
    let mut now = 0;
    for line in out.split(|b| *b == b'\n') {
        if let Some(text) = line.strip_prefix(b"\t") {
            lines.push(text);
            from.push(now);
            continue;
        }
        let line = line.to_str_lossy();
        let (key, value) = line.split_once(' ').unwrap_or((&line, ""));
        if let (40 | 64, Ok(id)) = (key.len(), ObjectId::from_hex(key.as_bytes())) {
            now = *known.entry(id).or_insert_with(|| {
                origins.push(Origin { id: Some(id).filter(|i| !i.is_null()), summary: String::new(), author: String::new(), email: String::new(), time: 0, path: String::new(), before: None });
                origins.len() as u32 - 1
            });
            continue;
        }
        let Some(origin) = origins.get_mut(now as usize) else { continue };
        match key {
            "author" => origin.author = value.into(),
            "author-mail" => origin.email = value.trim_matches(['<', '>']).into(),
            "committer-time" => origin.time = value.parse().unwrap_or(0),
            "summary" => origin.summary = value.into(),
            "filename" => origin.path = unquoted(value),
            "previous" => origin.before = value.split_once(' ').and_then(|(id, path)| Some((ObjectId::from_hex(id.as_bytes()).ok()?, unquoted(path)))),
            _ => {}
        }
    }
    (origins, lines, from)
}

/// Git writes unusual names as `"\305\276 b.txt"`.
fn unquoted(name: &str) -> String {
    let Some(inside) = name.strip_prefix('"').and_then(|n| n.strip_suffix('"')) else { return name.into() };
    let (mut out, mut rest) = (Vec::new(), inside.as_bytes());
    while let Some((&b, tail)) = rest.split_first() {
        rest = tail;
        if b != b'\\' {
            out.push(b);
            continue;
        }
        let Some((&c, tail)) = rest.split_first() else { break };
        rest = tail;
        out.push(match c {
            b'0'..=b'3' if rest.len() >= 2 => {
                let n = (c - b'0') * 64 + (rest[0] - b'0') * 8 + (rest[1] - b'0');
                rest = &rest[2..];
                n
            }
            b'n' => b'\n',
            b't' => b'\t',
            b'r' => b'\r',
            b'a' => 7,
            b'b' => 8,
            b'v' => 11,
            b'f' => 12,
            c => c,
        });
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Files git knows about whose path has all of these words in it, the likeliest first.
pub fn find(repo: &Repo, text: &str, most: usize) -> Outcome<Vec<String>> {
    let lib = repo.gix()?;
    let index = lib.index_or_empty().map_err(unreadable)?;
    Ok(likeliest(index.entries().iter().map(|e| e.path(&index).to_str_lossy()), text, most))
}

/// Those of the paths that have all of these words in them, the likeliest first.
pub fn likeliest<'a>(paths: impl Iterator<Item = Cow<'a, str>>, text: &str, most: usize) -> Vec<String> {
    let words: Vec<String> = text.split_whitespace().map(str::to_lowercase).collect();
    let Some(last) = words.last() else { return Vec::new() };
    let mut found: Vec<((u8, usize), String)> = Vec::new();
    for path in paths {
        let low = path.to_lowercase();
        if !words.iter().all(|w| low.contains(w.as_str())) {
            continue;
        }
        let name = low.rsplit('/').next().unwrap_or(&low);
        let rank = if name.starts_with(last.as_str()) { 0 } else { 2 - name.contains(last.as_str()) as u8 };
        found.push(((rank, path.len()), path.into_owned()));
    }
    found.sort();
    // a file in a conflict is in there up to three times
    found.dedup();
    found.into_iter().take(most).map(|(_, p)| p).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn takes_the_quotes_off_names() {
        assert_eq!(unquoted("a b.txt"), "a b.txt");
        assert_eq!(unquoted(r#""\305\276 \"b\"\\\t.txt""#), "ž \"b\"\\\t.txt");
    }
}

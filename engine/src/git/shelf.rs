//! All files as they were at a commit.

use std::path::Path;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, look};
use super::diff::{self, ChangeKind, FileDiff, Hunk, LineKind, RawLine, Versions};
use super::fault::unreadable;
use super::repo::Repo;
use super::{big, files, Fault, Outcome};

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum ItemKind {
    Folder,
    File,
    Link,
    /// Another repository.
    Part,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Item {
    pub name: String,
    pub kind: ItemKind,
    /// In bytes, for files.
    pub size: u64,
}

fn kind(mode: gix::objs::tree::EntryMode) -> ItemKind {
    if mode.is_tree() {
        ItemKind::Folder
    } else if mode.is_commit() {
        ItemKind::Part
    } else if mode.is_link() {
        ItemKind::Link
    } else {
        ItemKind::File
    }
}

fn tree(lib: &gix::Repository, id: ObjectId) -> Outcome<gix::Tree<'_>> {
    lib.find_commit(id).map_err(unreadable)?.tree().map_err(unreadable)
}

/// What is in a folder, folders first. The outermost one is called nothing.
pub fn folder(repo: &Repo, id: ObjectId, path: &str) -> Outcome<Vec<Item>> {
    let lib = repo.gix()?;
    let mut tree = tree(&lib, id)?;
    if !path.is_empty() {
        let entry = tree.lookup_entry_by_path(path).map_err(unreadable)?.filter(|e| e.mode().is_tree());
        let inside = entry.ok_or_else(|| Fault::other("The folder isn't there in this version."))?.object_id();
        tree = lib.find_tree(inside).map_err(unreadable)?;
    }
    let mut out = Vec::new();
    for e in tree.iter() {
        let e = e.map_err(unreadable)?;
        let kind = kind(e.mode());
        // what an object is like can be read without all of it
        let size = if kind == ItemKind::File { lib.find_header(e.object_id()).map_err(unreadable)?.size() } else { 0 };
        out.push(Item { name: e.filename().to_str_lossy().into_owned(), kind, size });
    }
    out.sort_by_cached_key(|i| (i.kind != ItemKind::Folder, i.name.to_lowercase(), i.name.clone()));
    Ok(out)
}

/// Files whose path has all of these words in it, the likeliest first.
pub fn find(repo: &Repo, id: ObjectId, text: &str, most: usize) -> Outcome<Vec<String>> {
    let lib = repo.gix()?;
    let all = tree(&lib, id)?.traverse().breadthfirst.files().map_err(unreadable)?;
    Ok(files::likeliest(all.iter().filter(|e| !e.mode.is_tree()).map(|e| e.filepath.to_str_lossy()), text, most))
}

fn entry(lib: &gix::Repository, id: ObjectId, path: &str) -> Outcome<(ItemKind, bool, ObjectId)> {
    let e = tree(lib, id)?.lookup_entry_by_path(path).map_err(unreadable)?.ok_or_else(|| Fault::other("The file isn't there in this version."))?;
    Ok((kind(e.mode()), e.mode().is_executable(), e.object_id()))
}

/// The lines of a file. None of them counts as changed.
pub fn read(repo: &Repo, id: ObjectId, path: &str, all: bool) -> Outcome<FileDiff> {
    let lib = repo.gix()?;
    let (kind, _, blob) = entry(&lib, id, path)?;
    let mut out = FileDiff { path: path.into(), old_path: None, kind: ChangeKind::New, lines: Vec::new(), hidden: 0, widest: 0, note: None, picture: false, stamp: 0, part: None };
    match kind {
        ItemKind::Folder => return Err(Fault::other("This is a folder, not a file.")),
        ItemKind::Part => {
            out.note = Some(diff::part_note(None, Some(blob)));
            return Ok(out);
        }
        _ => {}
    }
    let bytes = lib.find_blob(blob).map_err(unreadable)?.take_data();
    if kind == ItemKind::Link {
        out.note = Some(format!("A link to {}.", diff::shown(&bytes)));
        return Ok(out);
    }
    if let Some((note, picture)) = big::told(&lib, None, Some(&bytes)) {
        (out.note, out.picture, out.stamp) = (Some(note), picture.is_some(), picture.unwrap_or_default());
        return Ok(out);
    }
    if let Some(note) = diff::blocked(None, Some(&bytes)) {
        let picture = diff::pictures(None, Some(&bytes));
        (out.note, out.picture, out.stamp) = (Some(note), picture.is_some(), picture.unwrap_or_default());
        return Ok(out);
    }
    if bytes.is_empty() {
        out.note = Some("The file is empty.".into());
        return Ok(out);
    }
    let text = bytes.strip_suffix(b"\n").unwrap_or(&bytes);
    let lines = text.split(|b| *b == b'\n').map(|t| RawLine { kind: LineKind::Same, text: t.to_vec(), unfinished: false }).collect();
    let hunk = Hunk { old_start: 1, new_start: 1, lines, inside: String::new() };
    (out.lines, out.hidden, out.widest) = diff::lines_of(path, &[hunk], None, Some(&bytes), all, false);
    Ok(out)
}

/// The bytes of a picture, with nothing before it.
pub fn picture(repo: &Repo, id: ObjectId, path: &str) -> Outcome<Versions> {
    let lib = repo.gix()?;
    let (_, _, blob) = entry(&lib, id, path)?;
    let bytes = lib.find_blob(blob).map_err(unreadable)?.take_data();
    Ok(big::full(&lib, (None, Some(bytes))))
}

/// A file as git would put it into a folder, with the line ends that are usual there, and whether it is a program.
pub fn copy(repo: &Repo, id: ObjectId, path: &str) -> Outcome<(Vec<u8>, bool)> {
    let (kind, runs, _) = entry(&repo.gix()?, id, path)?;
    if kind != ItemKind::File {
        return Err(Fault::other("Only a file can be saved."));
    }
    let bytes = cli::done(look(&repo.root).args(["cat-file", "--filters"]).arg(format!("{id}:{path}")), None)?.out;
    if big::pointer(&bytes).is_some() {
        return Err(Fault::other("The content of this big file isn't here, and it couldn't be downloaded."));
    }
    Ok((bytes, runs))
}

/// Writes a file next to its place first, so that nothing is lost when the disk is full.
pub fn save(bytes: &[u8], runs: bool, to: &Path) -> Outcome<()> {
    let name = to.file_name().ok_or_else(|| Fault::other("The file needs a name."))?;
    let part = to.with_file_name(format!(".{}.{}.part", name.to_string_lossy(), std::process::id()));
    let put = || -> std::io::Result<()> {
        std::fs::write(&part, bytes)?;
        #[cfg(unix)]
        if runs {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&part)?.permissions().mode();
            // whoever may read it may run it
            std::fs::set_permissions(&part, std::fs::Permissions::from_mode(mode | (mode & 0o444) >> 2))?;
        }
        #[cfg(not(unix))]
        let _ = runs;
        std::fs::rename(&part, to)
    };
    put().map_err(|e| {
        let _ = std::fs::remove_file(&part);
        Fault::other(format!("{} couldn't be saved.", name.to_string_lossy())).detail(e.to_string())
    })
}

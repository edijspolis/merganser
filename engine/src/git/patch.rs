//! Changes as a file that can be sent to someone, and such files put to use here.

use std::path::Path;

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, git, look};
use super::commit::{self, Pick};
use super::fault::unreadable;
use super::ops::{self, Joined, Undo};
use super::repo::Repo;
use super::diff::{ChangeKind, FileSum};
use super::{status, Fault, FaultKind, Outcome};

/// Whatever the settings say, others have to be able to read it.
pub(super) const PLAIN: [&str; 7] = ["--binary", "--full-index", "--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/"];

const MOST: u64 = 100 << 20;

/// These commits with their messages, oldest first, the way they would be mailed.
pub fn of_commits(repo: &Repo, ids: &[ObjectId]) -> Outcome<Vec<u8>> {
    let mut all = Vec::new();
    for id in ids {
        let mut c = look(&repo.root);
        c.args(["-c", "format.attach=", "-c", "format.thread=false", "-c", "format.coverLetter=false", "format-patch", "-1", "--stdout", "--no-numbered", "--no-notes", "--no-base"]).args(PLAIN);
        all.extend(cli::done(c.arg(id.to_string()), None)?.out);
    }
    if all.is_empty() {
        return Err(Fault::other("There are no changes in this that a patch could hold."));
    }
    Ok(all)
}

/// Some of the uncommitted changes.
pub fn of_changes(repo: &Repo, picks: &[Pick]) -> Outcome<Vec<u8>> {
    let lib = repo.gix()?;
    let after = commit::tree_with(repo, &lib, picks)?;
    let before = commit::start(repo)?;
    let out = cli::done(look(&repo.root).arg("diff").args(PLAIN).args([&before, &after.to_string()]), None)?.out;
    if out.is_empty() {
        return Err(Fault::other("There are no changes in this that a patch could hold."));
    }
    Ok(out)
}

/// A copy of the index, for git to write into without anyone noticing.
pub(super) fn own_index(repo: &Repo, dir: &ops::Scratch) -> Outcome<std::path::PathBuf> {
    let index = dir.0.join("index");
    let real = repo.git_dir.join("index");
    if real.exists() {
        let written = real.metadata()?.modified()?;
        std::fs::copy(real, &index)?;
        // git compares files with this time to know which ones may have changed right after it looked
        std::fs::File::options().write(true).open(&index)?.set_modified(written)?;
    }
    Ok(index)
}

/// These files as they are now, against how they were in a commit. New ones are in it, too.
pub fn since(repo: &Repo, base: &str, files: &[FileSum]) -> Outcome<Vec<u8>> {
    // git only compares new files that it was told about, which must not happen in the index of someone who works here
    let dir = ops::scratch(repo)?;
    let index = own_index(repo, &dir)?;
    let list = |names: Vec<&str>| names.iter().flat_map(|n| n.bytes().chain([0])).collect::<Vec<u8>>();
    let new = list(files.iter().filter(|f| f.kind == ChangeKind::New).map(|f| f.path.as_str()).collect());
    if !new.is_empty() {
        let mut c = git(&repo.root);
        c.env("GIT_INDEX_FILE", &index).args(["--literal-pathspecs", "add", "--intent-to-add", "--pathspec-from-file=-", "--pathspec-file-nul"]);
        cli::done(&mut c, Some(&new))?;
    }
    // a command can't take any number of names, and on Windows the least. Both names of a renamed file stay together
    let (mut out, mut left) = (Vec::new(), files);
    while !left.is_empty() {
        let mut length = 0;
        let fit = left.iter().take_while(|f| {
            length += f.path.len() + 1 + f.old_path.as_ref().map_or(0, |o| o.len() + 1);
            length <= status::LONGEST_NAMED
        });
        let (some, rest) = left.split_at(fit.count().max(1));
        let mut c = look(&repo.root);
        c.env("GIT_INDEX_FILE", &index).args(["--literal-pathspecs", "diff"]).args(PLAIN).args(["-M", base, "--"]);
        c.args(some.iter().flat_map(|f| f.old_path.iter().chain([&f.path])));
        out.extend(cli::done(&mut c, None)?.out);
        left = rest;
    }
    Ok(out)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Letter {
    pub title: String,
    pub author: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Touched {
    pub path: String,
    pub added: u32,
    pub removed: u32,
    pub binary: bool,
}

/// What a patch file holds.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Patch {
    /// The commits in it, oldest first. There are none in a plain diff.
    pub letters: Vec<Letter>,
    pub files: Vec<Touched>,
    /// Why it can't be applied to the files as they are now, if that is so.
    pub trouble: Option<String>,
}

/// Reads such a file from this computer.
pub fn open(from: &Path) -> Outcome<Vec<u8>> {
    if from.metadata()?.len() > MOST {
        return Err(Fault::other("This file is too big for a patch."));
    }
    Ok(std::fs::read(from)?)
}

/// Where each commit begins, as `From <id> <date>` at the start of a line.
fn mailed(bytes: &[u8]) -> bool {
    let line = bytes.lines().next().unwrap_or_default();
    let id = line.strip_prefix(b"From ").unwrap_or_default();
    let long = id.iter().take_while(|b| b.is_ascii_hexdigit()).count();
    matches!(long, 40 | 64) && id.get(long) == Some(&b' ')
}

/// Git drops the carriage returns that mail adds, which must stay when they belong to the files.
fn keeps_cr(bytes: &[u8]) -> bool {
    mailed(bytes) && !bytes.lines_with_terminator().next().unwrap_or_default().ends_with(b"\r\n")
}

/// The same patch without the carriage returns that some programs put after every line.
fn plain(bytes: &[u8]) -> Vec<u8> {
    let mut lines = bytes.lines_with_terminator().filter(|l| l.starts_with(b"diff --git ") || l.starts_with(b"--- ") || l.starts_with(b"+++ ") || l.starts_with(b"@@ ")).peekable();
    if lines.peek().is_some() && lines.all(|l| l.ends_with(b"\r\n")) {
        bytes.replace("\r\n", "\n")
    } else {
        bytes.to_vec()
    }
}

pub fn read(repo: &Repo, bytes: &[u8]) -> Outcome<Patch> {
    let no = |f: Fault| Fault { kind: FaultKind::Other, message: "This file isn't a patch, or it is damaged.".into(), ..f };
    let text = plain(bytes);
    let ran = cli::done(look(&repo.root).args(["apply", "--numstat", "-z"]), Some(&text)).map_err(no)?;
    let mut files: Vec<Touched> = Vec::new();
    for line in cli::fields(&ran.out) {
        let line = line.to_str_lossy();
        let mut f = line.splitn(3, '\t');
        let (Some(added), Some(removed), Some(path)) = (f.next(), f.next(), f.next()) else { continue };
        let (binary, added, removed) = (added == "-", added.parse().unwrap_or(0), removed.parse().unwrap_or(0));
        // several commits may change the same file
        match files.iter_mut().find(|t| t.path == path) {
            Some(t) => (t.added, t.removed, t.binary) = (t.added + added, t.removed + removed, t.binary || binary),
            None => files.push(Touched { path: path.into(), added, removed, binary }),
        }
    }
    if files.is_empty() {
        return Err(no(Fault::other("")));
    }
    let mut letters = Vec::new();
    if mailed(&text) {
        let dir = ops::scratch(repo)?;
        let at = |name: &str| dir.0.join(name);
        cli::done(look(&repo.root).args(["mailsplit", "--keep-cr"]).arg(format!("-o{}", dir.0.display())), Some(&text)).map_err(no)?;
        let mut names: Vec<_> = std::fs::read_dir(&dir.0)?.flatten().map(|e| e.file_name()).collect();
        names.sort();
        for name in names {
            let one = std::fs::read(dir.0.join(name))?;
            let about = cli::done(look(&repo.root).arg("mailinfo").args([at("message"), at("diff")]), Some(&one)).map_err(no)?.text();
            let get = |key: &str| about.lines().find_map(|l| l.strip_prefix(key)).unwrap_or_default().trim().to_string();
            letters.push(Letter { title: get("Subject:"), author: get("Author:") });
        }
    }
    let trouble = check(repo, &text, false)?;
    Ok(Patch { letters, files, trouble })
}

/// Says why a patch doesn't fit the files on disk. With `back`, it is about taking it back.
fn check(repo: &Repo, text: &[u8], back: bool) -> Outcome<Option<String>> {
    let ran = cli::run(look(&repo.root).args(["apply", "--check"]).args(back.then_some("--reverse")), Some(text))?;
    if ran.ok() {
        return Ok(None);
    }
    // `error: patch failed: src/a.txt:12`, `error: src/a.txt: No such file or directory`
    let line = |end: &str| ran.err.lines().find_map(|l| l.strip_prefix("error: ")?.strip_suffix(end)).map(String::from);
    Ok(Some(if let Some(path) = line(": already exists in working directory") {
        format!("There is a file called {path} here already.")
    } else if let Some(path) = line(": No such file or directory") {
        format!("{path} isn't here.")
    } else if let Some(path) = ran.err.lines().find_map(|l| l.strip_prefix("error: patch failed: ")?.rsplit_once(':')) {
        format!("{} looks different here.", path.0)
    } else {
        Fault::from_git(&ran.err).message
    }))
}

/// Changes the files the way a patch says, all of them or none.
pub fn apply(repo: &Repo, bytes: &[u8]) -> Outcome<Undo> {
    repo.nothing_under_way()?;
    let text = plain(bytes);
    if let Some(why) = check(repo, &text, false)? {
        return Err(Fault::new(FaultKind::Stale, format!("The patch doesn't fit here. {why}")).detail(why));
    }
    let kept = repo.gix()?.write_blob(&text).map_err(unreadable)?.detach();
    cli::done(git(&repo.root).args(["apply", "--whitespace=nowarn"]), Some(&text))?;
    Ok(Undo::Patch(kept))
}

/// Takes a patch back, unless those lines have changed since.
pub fn take_back(repo: &Repo, kept: ObjectId) -> Outcome<()> {
    let text = repo.gix()?.find_blob(kept).map_err(unreadable)?.take_data();
    if let Some(why) = check(repo, &text, true)? {
        return Err(Fault::new(FaultKind::Stale, format!("This can't be undone here any more. {why}")));
    }
    cli::done(git(&repo.root).args(["apply", "--reverse", "--whitespace=nowarn"]), Some(&text))?;
    Ok(())
}

/// Makes the commits in a patch file here, all of them or none. Where the files have moved on, git tries to merge.
pub fn commit(repo: &Repo, bytes: &[u8], stash_first: bool) -> Outcome<(Joined, Option<ObjectId>)> {
    repo.nothing_under_way()?;
    if !mailed(bytes) {
        return Err(Fault::other("There are no commits in this file, only changes."));
    }
    let patch = read(repo, bytes)?;
    let head = repo.head(&repo.gix()?)?.id;
    let mine = if stash_first { Vec::new() } else { status::read(repo)?.changes };
    if let Some(c) = mine.iter().find(|c| c.staged || patch.files.iter().any(|f| f.path == c.sum.path || Some(&f.path) == c.sum.old_path.as_ref())) {
        return Err(Fault::new(FaultKind::LocalChanges, format!("Your changes to {} are in the way. Commit or stash them first.", c.sum.path)));
    }
    let stashed = if stash_first { ops::stash(repo, "Before applying a patch")? } else { None };
    let mut c = git(&repo.root);
    c.args(["am", "--quiet", "--3way", "--whitespace=nowarn", if keeps_cr(bytes) { "--keep-cr" } else { "--no-keep-cr" }]);
    let ran = cli::run(&mut c, Some(bytes))?;
    if !ran.ok() {
        if repo.git_dir.join("rebase-apply").exists() {
            cli::done(git(&repo.root).args(["am", "--abort"]), None)?;
        }
        if let Some(id) = stashed {
            super::stashes::bring_back(repo, id, false)?;
        }
        let printed = ran.printed();
        // `Patch failed at 0002 Say more`
        let at = printed.lines().find_map(|l| l.strip_prefix("Patch failed at ")?.split_once(' ')).map(|(_, title)| title.to_string());
        return Err(match at {
            Some(title) => Fault::other(format!("\"{title}\" doesn't fit here, as those files look different. Go to the commit it was made for, and try there.")).detail(printed),
            None => Fault::from_git(&printed),
        });
    }
    Ok((ops::joined(repo, head, ran)?, stashed))
}

//! What each request to a program that writes code did to the files. That program, which is Claude Code, runs us when a
//! request begins and when it is done, and each time we write down what all files look like.
//!
//! These looks are trees in git's own store that nothing points to. So they are in nobody's history, are never pushed,
//! and git throws them away by itself after two weeks.

use std::collections::{HashMap, HashSet};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use gix::bstr::ByteSlice;
use gix::ObjectId;
use serde::{Deserialize, Serialize};

use super::cli::{self, git, look};
use super::fault::unreadable;
use super::{ops, patch, Fault, FaultKind, Outcome, Repo};
use crate::far::mount;

/// Where they are, in the folder git has for this set of files.
pub const FOLDER: &str = "merganser";

const DAY: i64 = 86_400_000;
/// Git keeps what nothing points to for 14 days.
const KEPT: i64 = 10 * DAY;
const MOST: usize = 200;
/// A new file bigger than this is more likely something that was made than something that was written.
const BIG: u64 = 50 << 20;
/// With more than this in new files, looking would take too long and fill the disk.
const ALL_BIG: u64 = 500 << 20;
/// So much of a request is kept, which is enough to know it by.
const WORDS: usize = 300;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Turn {
    #[serde(skip)]
    pub id: String,
    session: String,
    pub text: String,
    /// The program went on by itself with what it was asked before.
    #[serde(default)]
    pub again: bool,
    /// In milliseconds, like the next one.
    pub asked: i64,
    pub done: Option<i64>,
    before: String,
    after: Option<String>,
    branch: Option<String>,
    end_branch: Option<String>,
    #[serde(default)]
    pub files: u32,
    /// Another session worked on the same files meanwhile.
    #[serde(skip)]
    pub beside: bool,
}

impl Turn {
    /// The files are those of another branch since, so the difference isn't only what was written.
    pub fn switched(&self) -> bool {
        self.done.is_some() && self.branch != self.end_branch
    }

    fn save(&self, dir: &Path) -> Outcome<()> {
        let text = serde_json::to_vec(self).map_err(|e| Fault::other(e.to_string()))?;
        std::fs::create_dir_all(dir)?;
        let new = dir.join(format!("{}.new", self.id));
        let mut to = std::fs::File::options();
        to.write(true).create(true).truncate(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut to, 0o600);
        to.open(&new)?.write_all(&text)?;
        Ok(std::fs::rename(new, dir.join(format!("{}.json", self.id)))?)
    }
}

fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis() as i64)
}

fn folder(repo: &Repo) -> PathBuf {
    repo.git_dir.join(FOLDER)
}

/// All that were written down, oldest first.
fn all(repo: &Repo) -> Vec<Turn> {
    let mut all: Vec<Turn> = std::fs::read_dir(folder(repo)).into_iter().flatten().flatten().filter_map(|e| {
        let path = e.path();
        let id = path.file_name()?.to_str()?.strip_suffix(".json")?.to_string();
        Some(Turn { id, ..serde_json::from_slice(&std::fs::read(&path).ok()?).ok()? })
    }).collect();
    all.sort_by(|a, b| (a.asked, &a.id).cmp(&(b.asked, &b.id)));
    all
}

/// What all files look like now, new ones too, but not those that git ignores.
fn files_now(repo: &Repo) -> Outcome<ObjectId> {
    if !repo.git_dir.join("index").exists() {
        // nothing was ever added. To git that is the same as an empty one, but gix looks for the last commit then, which
        // it can't find when branches are in tables
        cli::done(git(&repo.root).args(["read-tree", "--empty"]), None)?;
    }
    let dir = ops::scratch(repo)?;
    let index = patch::own_index(repo, &dir)?;
    let (mut left_out, mut sum) = (Vec::new(), 0);
    for path in cli::fields(&cli::done(look(&repo.root).args(["ls-files", "--others", "--exclude-standard", "-z"]), None)?.out) {
        let path = path.to_str_lossy();
        // a folder is a repository of its own
        let size = if path.ends_with('/') { u64::MAX } else { repo.root.join(&*path).symlink_metadata().map_or(0, |m| m.len()) };
        if size > BIG {
            left_out.extend(format!(":(exclude,top,literal){}\0", path.trim_end_matches('/')).into_bytes());
        } else {
            sum += size;
        }
    }
    if sum > ALL_BIG {
        return Err(Fault::other("There are too many big files that git doesn't know."));
    }
    let mut c = git(&repo.root);
    c.env("GIT_INDEX_FILE", &index).env("GIT_LITERAL_PATHSPECS", "0");
    c.args(["-c", "advice.addEmbeddedRepo=false", "-c", "core.safecrlf=false", "add", "--all", "--pathspec-from-file=-", "--pathspec-file-nul"]);
    cli::done(&mut c, Some(&[b":(top)\0".as_slice(), &left_out].concat()))?;
    write_tree(repo, &index)
}

fn write_tree(repo: &Repo, index: &Path) -> Outcome<ObjectId> {
    let ran = cli::done(git(&repo.root).env("GIT_INDEX_FILE", index).arg("write-tree"), None)?;
    ObjectId::from_hex(ran.text().trim().as_bytes()).map_err(unreadable)
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Entry {
    mode: String,
    id: String,
}

impl Entry {
    fn part(&self) -> bool {
        self.mode == "160000"
    }
}

/// The files that differ between two looks: how each is in the first and in the second.
fn differ(repo: &Repo, from: &str, to: &str) -> Outcome<Vec<(Vec<u8>, Entry, Entry)>> {
    let out = cli::done(look(&repo.root).args(["diff-tree", "-r", "-z", "--raw", "--no-renames", "--no-abbrev", from, to]), None)?.out;
    let mut fields = cli::fields(&out);
    let mut all = Vec::new();
    while let (Some(about), Some(path)) = (fields.next(), fields.next()) {
        let about = about.to_str_lossy();
        let mut words = about.trim_start_matches(':').split(' ').map(String::from);
        let mut word = || words.next().ok_or_else(|| Fault::other("Git gave an answer that makes no sense."));
        let (old, new, old_id, new_id) = (word()?, word()?, word()?, word()?);
        all.push((path.to_vec(), Entry { mode: old, id: old_id }, Entry { mode: new, id: new_id }));
    }
    Ok(all)
}

#[derive(Deserialize)]
struct Call {
    hook_event_name: String,
    session_id: String,
    cwd: PathBuf,
    #[serde(default)]
    prompt: String,
}

/// Something the program told itself, such as that work in the background is done. Those begin with a tag like
/// `<task-notification>`, while people who write a tag write one of HTML.
fn from_itself(prompt: &str) -> bool {
    let name = prompt.trim_start().strip_prefix('<').and_then(|t| t.split(['>', ' ', '\n']).next()).unwrap_or_default();
    name.contains('-') && name.bytes().all(|b| b.is_ascii_lowercase() || b == b'-')
}

/// Hears from the program that a request begins or is done. What goes wrong here must never be in its way.
pub fn hear(said: &[u8]) -> Outcome<()> {
    let call: Call = serde_json::from_slice(said).map_err(|e| Fault::other(e.to_string()))?;
    // over the network it would keep you waiting
    if !call.cwd.is_absolute() || mount::find(&call.cwd).is_some() {
        return Ok(());
    }
    let repo = Repo::open(&call.cwd)?;
    let dir = folder(&repo);
    let mine: Vec<Turn> = all(&repo).into_iter().filter(|t| t.session == call.session_id).collect();
    let last = mine.last().cloned();
    let open = last.clone().filter(|t| t.done.is_none());
    let begins = match call.hook_event_name.as_str() {
        "UserPromptSubmit" => true,
        "Stop" if open.is_some() => false,
        _ => return Ok(()),
    };
    let files = files_now(&repo)?.to_string();
    let branch = repo.head(&repo.gix()?)?.branch;
    let ended = match open {
        // one that was stopped halfway is done when the next one begins
        Some(t) => {
            let count = differ(&repo, &t.before, &files)?.iter().filter(|(_, a, b)| !a.part() && !b.part()).count() as u32;
            let t = Turn { done: Some(now()), after: Some(files.clone()), end_branch: branch.clone(), files: count, ..t };
            t.save(&dir)?;
            Some(t)
        }
        None => last,
    };
    if begins {
        let again = from_itself(&call.prompt);
        match ended {
            // nothing happened in between, so it is all one
            Some(t) if again && t.after.as_ref() == Some(&files) => Turn { done: None, after: None, ..t }.save(&dir)?,
            ended => {
                let text = if again { ended.map(|t| t.text).unwrap_or_default() } else { call.prompt.trim().chars().take(WORDS).collect() };
                let asked = now();
                let id = format!("{asked:013}-{}", std::process::id());
                Turn { id, session: call.session_id, text, again, asked, done: None, before: files, after: None, branch, end_branch: None, files: 0, beside: false }.save(&dir)?;
            }
        }
    }
    let (kept, since) = (all(&repo), now() - KEPT);
    for (i, t) in kept.iter().enumerate() {
        if t.asked < since || i + MOST < kept.len() {
            let _ = std::fs::remove_file(dir.join(format!("{}.json", t.id)));
        }
    }
    Ok(())
}

/// The requests that changed something, and those that aren't done, the latest first.
pub fn list(repo: &Repo) -> Outcome<Vec<Turn>> {
    let all = all(repo);
    if all.is_empty() {
        return Ok(all);
    }
    let (lib, now) = (repo.gix()?, now());
    // git may have cleaned up early, and nobody waits for a day
    let there = |id: &str| ObjectId::from_hex(id.as_bytes()).is_ok_and(|id| lib.has_object(id));
    let fits = |t: &Turn| t.asked > now - KEPT && there(&t.before) && t.after.as_ref().map_or(t.asked > now - DAY, |id| there(id));
    let all: Vec<Turn> = all.into_iter().filter(fits).collect();
    let until = |t: &Turn| t.done.unwrap_or(i64::MAX);
    let beside = |t: &Turn| all.iter().any(|o| o.session != t.session && o.asked < until(t) && t.asked < until(o) && (o.files > 0 || o.done.is_none()));
    let mut shown: Vec<Turn> = all.iter().filter(|t| t.files > 0 || t.done.is_none()).map(|t| Turn { beside: beside(t), ..t.clone() }).collect();
    shown.reverse();
    Ok(shown)
}

fn find(repo: &Repo, id: &str) -> Outcome<Turn> {
    list(repo)?.into_iter().find(|t| t.id == id).ok_or_else(|| Fault::new(FaultKind::Stale, "This request isn't on the list any more."))
}

/// What is to be done to take a request back.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Way {
    /// Make the files look like this.
    To(ObjectId),
    /// Nothing of it is left.
    Nothing,
    /// These were changed at the same places since.
    Clash(Vec<String>),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct View {
    pub turn: Turn,
    /// How the files were before and after it.
    pub from: ObjectId,
    pub to: ObjectId,
    pub way: Way,
    /// It moved submodules, which stay where they are.
    pub parts: bool,
}

struct Plan {
    view: View,
    now: ObjectId,
}

fn plan(repo: &Repo, id: &str) -> Outcome<Plan> {
    let turn = find(repo, id)?;
    let hex = |id: &str| ObjectId::from_hex(id.as_bytes()).map_err(unreadable);
    let now = files_now(repo)?;
    let (from, to) = (hex(&turn.before)?, turn.after.as_deref().map_or(Ok(now), hex)?);
    let (before, after, here) = (from.to_string(), to.to_string(), now.to_string());
    let did = differ(repo, &after, &before)?;
    let parts = did.iter().any(|(_, a, b)| a.part() || b.part());
    // where a file is as it was before, there is nothing left to do
    let left: HashMap<Vec<u8>, Entry> = differ(repo, &here, &before)?.into_iter().map(|(path, now, _)| (path, now)).collect();
    let (mut gone, mut set, mut mixed) = (Vec::new(), Vec::new(), Vec::new());
    for (path, was, old) in did.into_iter().filter(|(_, a, b)| !a.part() && !b.part()) {
        match left.get(&path) {
            None => {}
            Some(now) if *now == was => {
                let to = if old.mode == "000000" { &mut gone } else { &mut set };
                to.extend(format!("{} {}\t", old.mode, old.id).into_bytes());
                to.extend(path);
                to.push(0);
            }
            Some(_) => mixed.push(path),
        }
    }
    let way = if gone.is_empty() && set.is_empty() && mixed.is_empty() {
        Way::Nothing
    } else {
        let dir = ops::scratch(repo)?;
        let index = dir.0.join("index");
        let with = || {
            let mut c = git(&repo.root);
            c.env("GIT_INDEX_FILE", &index);
            c
        };
        cli::done(with().args(["read-tree", &here]), None)?;
        // a file may take the place of a folder, which has to go first
        cli::done(with().args(["update-index", "-z", "--index-info"]), Some(&[gone, set].concat()))?;
        let clash = merge(repo, with, &after, &before, &mixed)?;
        if clash.is_empty() {
            let to = write_tree(repo, &index)?;
            if to == now { Way::Nothing } else { Way::To(to) }
        } else {
            Way::Clash(clash)
        }
    };
    Ok(Plan { view: View { turn, from, to, way, parts }, now })
}

/// Takes changes out of files that others changed since. Says which of them can't be told apart.
fn merge(repo: &Repo, with: impl Fn() -> std::process::Command, after: &str, before: &str, paths: &[Vec<u8>]) -> Outcome<Vec<String>> {
    let mut clash = HashSet::new();
    for path in paths {
        let name = path.to_str_lossy().into_owned();
        let os = gix::path::from_bstr(path.as_bstr()).map_err(unreadable)?;
        let text = cli::done(look(&repo.root).arg("diff").args(patch::PLAIN).args(["--no-renames", after, before, "--"]).arg(&*os), None)?.out;
        if !cli::run(with().args(["apply", "--cached", "--3way", "--whitespace=nowarn"]), Some(&text))?.ok() {
            clash.insert(name);
        }
    }
    let mut clash: Vec<String> = clash.into_iter().collect();
    clash.sort();
    Ok(clash)
}

pub fn view(repo: &Repo, id: &str) -> Outcome<View> {
    plan(repo, id).map(|p| p.view)
}

/// Takes back what one request did to the files, and leaves what came after it. All of it or nothing, and nothing is
/// committed. Says how many files that were, and how to take it back.
pub fn take_back(repo: &Repo, id: &str) -> Outcome<(u32, ops::Undo)> {
    repo.nothing_under_way()?;
    let Plan { view, now } = plan(repo, id)?;
    if view.turn.switched() {
        return Err(Fault::other("This request ended on another branch than it began, so it can't be undone by itself."));
    }
    let to = match view.way {
        Way::To(to) => to,
        Way::Nothing => return Err(Fault::other("Nothing of this request is left in your files.")),
        Way::Clash(files) => {
            let which = if files.len() == 1 { files[0].clone() } else { format!("{} and {} more", files[0], files.len() - 1) };
            return Err(Fault::new(FaultKind::Stale, format!("Nothing was undone, as the same lines were changed again later in {which}.")).detail(files.join("\n")));
        }
    };
    let (now, to) = (now.to_string(), to.to_string());
    let text = cli::done(look(&repo.root).arg("diff").args(patch::PLAIN).args(["--no-renames", &now, &to]), None)?.out;
    let files = differ(repo, &now, &to)?.len() as u32;
    let undo = patch::apply(repo, &text).map_err(|f| match f.kind {
        FaultKind::Stale => Fault::new(FaultKind::Stale, "The files are being changed right now. Nothing was undone.").detail(f.detail),
        _ => f,
    })?;
    Ok((files, undo))
}

#[cfg(test)]
mod tests {
    use super::from_itself;

    #[test]
    fn tells_people_from_programs() {
        assert!(from_itself("<task-notification>\n<task-id>1"));
        assert!(from_itself(" <agent-message from=\"a\">"));
        for text in ["Fix it", "<div> is too wide", "<", "<my-Tag>", "a <task-notification>", ""] {
            assert!(!from_itself(text), "{text}");
        }
    }
}

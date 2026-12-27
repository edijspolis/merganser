//! Where you, or a branch, have been. Git writes each step down and keeps that for some months.

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, look};
use super::fault::unreadable;
use super::repo::Repo;
use super::Outcome;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum What {
    Committed,
    Amended,
    Switched,
    Merged,
    Pulled,
    Rebased,
    Tidied,
    CherryPicked,
    Reverted,
    Moved,
    Undone,
    /// The branch was made.
    Started,
    Renamed,
    Cloned,
    Other,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Step {
    /// Where this step led, and where it began.
    pub id: ObjectId,
    pub before: Option<ObjectId>,
    pub time: i64,
    pub what: What,
    /// The branch it was about, or what git wrote down when nothing else is known.
    pub name: Option<String>,
    /// The branch, or the commit, you came from.
    pub from: Option<String>,
    pub title: String,
    pub author: String,
    pub email: String,
}

/// The latest steps, newest first, and whether there are more. Without a `branch`, these are your own.
pub fn steps(repo: &Repo, branch: Option<&str>, most: usize) -> Outcome<(Vec<Step>, bool)> {
    let name = branch.map_or("HEAD".into(), |b| format!("refs/heads/{b}"));
    if !cli::run(look(&repo.root).args(["rev-parse", "--verify", "--quiet", &name]), None)?.ok() {
        return Ok((Vec::new(), false)); // no commit yet
    }
    let mut c = look(&repo.root);
    c.args(["log", "-g", "-z", "--date=unix", "--no-show-signature", "--no-color", "--format=%H%x00%gd%x00%gs%x00%s%x00%an%x00%ae", &format!("-{}", most + 1)]);
    let out = cli::done(c.arg(&name).arg("--"), None)?.out;
    let fields: Vec<_> = out.split(|b| *b == 0).map(|f| f.to_str_lossy()).collect();
    let mut lines = Vec::new();
    for [hex, place, why, title, author, email] in fields.as_chunks::<6>().0 {
        let time = place.rsplit_once("@{").and_then(|(_, t)| t.trim_end_matches('}').parse().ok()).unwrap_or(0);
        let (what, name, from) = read(why);
        let step = Step { id: ObjectId::from_hex(hex.as_bytes()).map_err(unreadable)?, before: None, time, what, name, from, title: title.to_string(), author: author.to_string(), email: email.to_string() };
        lines.push((step, way(why)));
    }
    let more = lines.len() > most;
    let (mut all, mut i) = (Vec::new(), 0);
    while i < lines.len().min(most) {
        let (mut step, way) = lines[i].clone();
        i += 1;
        // a rebase has a line for each commit it moves, and only the whole of it is a step of yours
        if way != Way::None {
            while lines.get(i).is_some_and(|l| l.1 == Way::Along) {
                i += 1;
            }
        }
        step.before = lines.get(i).map(|l| l.0.id);
        // stashing, for one, writes a line that leads nowhere
        if step.before != Some(step.id) || matches!(step.what, What::Switched | What::Renamed) {
            all.push(step);
        }
    }
    Ok((all, more))
}

/// Which part of a rebase a line is about.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Way {
    None,
    Along,
    End,
}

fn way(why: &str) -> Way {
    let head = why.split(": ").next().unwrap_or("");
    if head.ends_with("(finish)") || head.ends_with("(abort)") || head == "rebase finished" {
        Way::End
    } else if head.ends_with(')') && ["rebase", "pull", "clean up commits"].iter().any(|w| head.starts_with(w)) {
        Way::Along
    } else {
        Way::None
    }
}

/// What git wrote down, and the names in it.
fn read(why: &str) -> (What, Option<String>, Option<String>) {
    let some = |s: &str| {
        let s = s.trim_start_matches("refs/heads/").trim_start_matches("refs/remotes/");
        let commit = s.len() == 40 && ObjectId::from_hex(s.as_bytes()).is_ok();
        Some(if commit { &s[..7] } else { s }.to_string())
    };
    let (head, rest) = why.split_once(": ").unwrap_or((why, ""));
    let (verb, about) = head.split_once(' ').unwrap_or((head, ""));
    match verb {
        "commit" if about == "(amend)" => (What::Amended, None, None),
        "commit" if about == "(merge)" => (What::Merged, None, None),
        "commit" => (What::Committed, None, None),
        "checkout" => match rest.strip_prefix("moving from ").and_then(|r| r.split_once(" to ")) {
            Some((from, to)) => (What::Switched, some(to), some(from)),
            None => (What::Switched, None, None),
        },
        "merge" => (What::Merged, some(about), None),
        "pull" | "fetch" => (What::Pulled, None, None),
        "rebase" => (What::Rebased, None, None),
        "clean" => (What::Tidied, None, None),
        "cherry-pick" => (What::CherryPicked, None, None),
        "revert" => (What::Reverted, None, None),
        "reset" => (What::Moved, None, None),
        "undo" => (What::Undone, None, None),
        "clone" => (What::Cloned, None, None),
        "branch" | "Branch" => match (rest.strip_prefix("Created from "), rest.strip_prefix("renamed ").and_then(|r| r.split_once(" to "))) {
            (Some(from), _) => (What::Started, None, some(from)),
            (_, Some((from, to))) => (What::Renamed, some(to), some(from)),
            _ => (What::Moved, None, None),
        },
        _ => (What::Other, Some(why.to_string()).filter(|w| !w.is_empty()), None),
    }
}

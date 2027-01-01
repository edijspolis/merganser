//! What went wrong, in words a person can act on.

use std::fmt;

use super::keys::{self, Ask};

pub type Outcome<T> = Result<T, Fault>;

/// The kinds of failure the app reacts to differently. Everything else is `Other`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FaultKind {
    /// The git program is missing.
    NoGit,
    /// The folder is not a repository.
    NotARepository,
    /// Git refuses to work here because another user owns the folder.
    Untrusted,
    /// Uncommitted changes are in the way.
    LocalChanges,
    /// The remote turned us away, or wants to know who you are.
    SignIn,
    /// The remote cannot be reached.
    Offline,
    /// The remote has commits this branch lacks.
    Behind,
    /// Another program holds the lock.
    Busy,
    /// Git does not know who is committing.
    NoIdentity,
    /// The repository moved on since the app last looked.
    Stale,
    /// A merge or similar is in the way.
    Unfinished,
    /// You stopped it.
    Stopped,
    /// A check of the repository said no, and can be skipped.
    Check,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Fault {
    pub kind: FaultKind,
    /// One sentence for the person.
    pub message: String,
    /// What git printed, for those who want it.
    pub detail: String,
    /// The server to sign in to, when a username and password could help.
    pub ask: Option<Ask>,
}

impl Fault {
    pub fn new(kind: FaultKind, message: impl Into<String>) -> Self {
        Fault { kind, message: message.into(), detail: String::new(), ask: None }
    }

    pub fn other(message: impl Into<String>) -> Self {
        Fault::new(FaultKind::Other, message)
    }

    pub fn detail(mut self, detail: impl Into<String>) -> Self {
        self.detail = detail.into();
        self
    }

    /// Reads what git printed when it failed.
    pub fn from_git(printed: &str) -> Self {
        let has = |s: &str| printed.contains(s);
        let ask = keys::asked(printed);
        let (kind, message) = if has("dubious ownership") || has("unsafe repository") {
            (FaultKind::Untrusted, "Another user owns this folder, so git won't work in it until you trust it.".into())
        } else if has("would be overwritten by") || has("local changes would be overwritten") || has("commit your changes or stash them") || has("rebase: You have unstaged changes") || has("rebase: Your index contains uncommitted changes") {
            (FaultKind::LocalChanges, in_the_way(printed))
        } else if ask.as_ref().is_some_and(|a| a.denied) {
            (FaultKind::SignIn, "Your account on this server isn't allowed to do that.".into())
        } else if ask.is_some()
            || has("could not read Username")
            || has("could not read Password")
            || has("Authentication failed")
            || has("Permission denied (")
            || has("terminal prompts disabled")
            || has("Host key verification failed")
        {
            keys::refusal(printed)
        } else if has("Could not resolve host") || has("Connection refused") || has("Connection timed out") || has("Network is unreachable") || has("Failed to connect") {
            (FaultKind::Offline, "The server can't be reached.".into())
        } else if has("[rejected]") || has("non-fast-forward") || has("fetch first") || has("[remote rejected]") {
            if has("[remote rejected]") {
                (FaultKind::Other, "The server refused the push.".into())
            } else {
                (FaultKind::Behind, "The server has commits you don't have yet. Pull them first.".into())
            }
        } else if has(".lock': File exists") {
            (FaultKind::Busy, "Another git program is working in this repository. Try again when it's done.".into())
        } else if has("Please tell me who you are") || has("empty ident name") || has("unable to auto-detect email") {
            (FaultKind::NoIdentity, "Git doesn't know your name and email yet.".into())
        } else if has("'lfs' is not a git command") || has("git-lfs: not found") || has("git-lfs: command not found") {
            return Fault { detail: printed.trim().to_string(), ..super::big::missing() };
        } else if has("[404]") && has("LFS") || has("Object does not exist on the server") {
            (FaultKind::Other, "The server doesn't have some of the big files. Whoever committed them may not have pushed them.".into())
        } else if let Some((branch, folder)) = open_elsewhere(printed) {
            (FaultKind::Other, format!("{branch} is open in another folder, {folder}."))
        } else if has("unknown repository extension") && printed.to_lowercase().contains("refstorage") || has("unknown ref storage format") {
            (FaultKind::Other, "This repository keeps its branches in a newer way, called reftable. It takes git 2.45 or newer to open it.".into())
        } else if has("not a git repository") {
            (FaultKind::NotARepository, "This folder isn't a git repository.".into())
        } else {
            (FaultKind::Other, first_line(printed))
        };
        Fault { kind, message, detail: printed.trim().to_string(), ask }
    }
}

/// Names the files whose changes block git, which it lists on indented lines.
fn in_the_way(printed: &str) -> String {
    let files: Vec<&str> = printed.lines().filter(|l| l.starts_with('\t')).map(str::trim).collect();
    match files.as_slice() {
        [] => "Your uncommitted changes are in the way. Commit or stash them first.".into(),
        [one] => format!("Your changes to {one} are in the way. Commit or stash them first."),
        [one, rest @ ..] => format!("Your changes to {one} and {} more are in the way. Commit or stash them first.", rest.len()),
    }
}

/// Reads `'fix' is already checked out at '/home/me/shop-fix'`, which newer versions of git put a little differently.
fn open_elsewhere(printed: &str) -> Option<(&str, &str)> {
    let line = printed.lines().find(|l| l.contains(" checked out at '") || l.contains(" used by worktree at '"))?;
    let mut names = line.split('\'').skip(1).step_by(2);
    Some((names.next()?.trim_start_matches("refs/heads/"), names.next()?))
}

fn first_line(printed: &str) -> String {
    let line = printed.lines().map(str::trim).find(|l| !l.is_empty() && !l.starts_with("hint:")).unwrap_or("Git stopped without saying why.");
    let line = line.trim_start_matches("fatal: ").trim_start_matches("error: ");
    let mut c = line.chars();
    c.next().map(|f| f.to_uppercase().collect::<String>() + c.as_str()).unwrap_or_default()
}

impl fmt::Display for Fault {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for Fault {}

impl From<std::io::Error> for Fault {
    fn from(e: std::io::Error) -> Self {
        Fault::other(format!("Couldn't use a file: {e}."))
    }
}

/// gix reports failures through its own error type; its text is meant for developers, so it goes in the detail.
pub fn unreadable(e: impl fmt::Display) -> Fault {
    Fault::other("Part of this repository can't be read.").detail(e.to_string())
}

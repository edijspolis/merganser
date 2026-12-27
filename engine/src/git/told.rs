//! Keeps the git commands that ran, for whoever wants to know. It is only in memory, and starts empty each time.

use std::collections::VecDeque;
use std::ffi::OsStr;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// This many of each kind are kept, so that all the looking doesn't push out what changed something.
const KEPT: usize = 400;
const LONGEST: usize = 4000;

#[derive(Clone, Debug)]
pub struct Told {
    number: u64,
    dir: PathBuf,
    /// The command as you would type it.
    pub text: String,
    /// Whether it may have changed something, here or on a server.
    pub changes: bool,
    /// Seconds since 1970.
    pub time: i64,
    /// Nothing while it is running.
    pub took: Option<Duration>,
    pub code: i32,
    /// What it said when it went wrong.
    pub said: String,
}

struct Book {
    next: u64,
    changing: VecDeque<Told>,
    looking: VecDeque<Told>,
}

static BOOK: Mutex<Book> = Mutex::new(Book { next: 0, changing: VecDeque::new(), looking: VecDeque::new() });

/// A command that is running now.
pub struct Running {
    number: u64,
    changes: bool,
    since: Instant,
}

pub fn begins(c: &Command) -> Running {
    let quiet = c.get_envs().any(|(k, v)| k == "GIT_OPTIONAL_LOCKS" && v == Some(OsStr::new("0")));
    let args: Vec<String> = c.get_args().map(|a| a.to_string_lossy().into_owned()).collect();
    let args = without_ours(&args);
    let changes = !quiet && !only_asks(args);
    let text = cut(args.iter().fold("git".to_string(), |all, a| all + " " + &quoted(&hidden(a))));
    let time = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64);
    let mut book = BOOK.lock().unwrap_or_else(|e| e.into_inner());
    book.next += 1;
    let number = book.next;
    let one = Told { number, dir: c.get_current_dir().unwrap_or(Path::new("")).into(), text, changes, time, took: None, code: 0, said: String::new() };
    let list = if changes { &mut book.changing } else { &mut book.looking };
    list.push_back(one);
    if list.len() > KEPT {
        list.pop_front();
    }
    Running { number, changes, since: Instant::now() }
}

impl Running {
    pub fn ends(self, code: i32, said: &str) {
        let mut book = BOOK.lock().unwrap_or_else(|e| e.into_inner());
        let list = if self.changes { &mut book.changing } else { &mut book.looking };
        if let Some(one) = list.iter_mut().rev().find(|t| t.number == self.number) {
            (one.took, one.code) = (Some(self.since.elapsed()), code);
            if code != 0 {
                one.said = cut(said.trim().split_inclusive([' ', '\n', '\'', '"']).map(hidden).collect());
            }
        }
    }
}

/// What ran in one of these folders or below, the newest first.
pub fn all(dirs: &[&Path], changes_only: bool, most: usize) -> Vec<Told> {
    let book = BOOK.lock().unwrap_or_else(|e| e.into_inner());
    let here = |t: &&Told| dirs.iter().any(|d| t.dir.starts_with(d));
    let mut out: Vec<Told> = book.changing.iter().filter(here).cloned().collect();
    if !changes_only {
        out.extend(book.looking.iter().filter(here).cloned());
    }
    out.sort_by_key(|t| std::cmp::Reverse(t.number));
    out.truncate(most);
    out
}

/// Leaves out the settings Merganser adds to every command of a kind for itself.
fn without_ours(args: &[String]) -> &[String] {
    let mut rest = args;
    while let [flag, value, more @ ..] = rest {
        if flag != "-c" || !(value.starts_with("credential.") || value == "diff.autoRefreshIndex=false") {
            break;
        }
        rest = more;
    }
    rest
}

/// Commands that only ask something, although they were free to change things.
fn only_asks(args: &[String]) -> bool {
    let mut words = args.iter().map(String::as_str);
    let mut word = words.next();
    while word == Some("-c") {
        words.next();
        word = words.next();
    }
    match word {
        Some("rev-parse" | "rev-list" | "cat-file" | "ls-files" | "ls-remote" | "ls-tree" | "merge-base" | "check-ref-format" | "check-ignore" | "check-attr" | "for-each-ref" | "log" | "show" | "diff" | "status" | "version" | "--version" | "var") => true,
        Some("config") => args.iter().any(|a| a.starts_with("--get") || a == "--list" || a == "-l"),
        Some("lfs") => matches!(words.next(), Some("version" | "env" | "ls-files" | "locks")),
        Some("credential") => words.next() == Some("fill"),
        _ => false,
    }
}

/// An address without the password that may be in it.
fn hidden(word: &str) -> String {
    let Some(at) = word.find("://").map(|i| i + 3) else { return word.into() };
    let end = word[at..].find('/').map_or(word.len(), |i| at + i);
    match word[at..end].rfind('@').map(|i| at + i) {
        // a name alone may be a token, too
        Some(sign) if word[..at].starts_with("http") || word[at..sign].contains(':') => format!("{}***{}", &word[..at], hidden(&word[sign..])),
        _ => word.into(),
    }
}

fn quoted(word: &str) -> String {
    let plain = |c: char| c.is_alphanumeric() || "-_./:=@%+,^~{}".contains(c);
    if !word.is_empty() && word.chars().all(plain) {
        word.into()
    } else {
        format!("'{}'", word.replace('\'', r"'\''"))
    }
}

fn cut(text: String) -> String {
    match text.char_indices().nth(LONGEST) {
        Some((at, _)) => format!("{}…", &text[..at]),
        None => text,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hides_passwords() {
        assert_eq!(hidden("https://me:secret@far.test/a@b.git"), "https://***@far.test/a@b.git");
        assert_eq!(hidden("https://ghp_abc@far.test/a.git"), "https://***@far.test/a.git");
        assert_eq!(hidden("--url=https://me:p@ss@far.test"), "--url=https://***@far.test");
        for fine in ["ssh://git@far.test/a.git", "git@far.test:a/b.git", "https://far.test/a@b", "a:b@c"] {
            assert_eq!(hidden(fine), fine);
        }
    }

    #[test]
    fn writes_what_you_would_type() {
        assert_eq!([quoted("a/b.txt"), quoted("it's here"), quoted("")], ["a/b.txt", r"'it'\''s here'", "''"]);
        let args = ["-c", "credential.x.helper=!f", "-c", "diff.autoRefreshIndex=false", "-c", "core.x=1", "config", "--get", "a"].map(String::from);
        assert_eq!(without_ours(&args)[..2], ["-c", "core.x=1"].map(String::from));
        assert!(only_asks(without_ours(&args)));
        assert!(!only_asks(&["config", "a", "b"].map(String::from)));
    }
}

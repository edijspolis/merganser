//! Any two versions next to each other: which commits only one of them has, and which files differ.

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, look};
use super::diff::{self, FileDiff, FileSum, Pair, Versions};
use super::fault::unreadable;
use super::repo::Repo;
use super::{Fault, Outcome};

/// How many commits of each side are listed.
const MOST: usize = 200;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Commit {
    pub id: ObjectId,
    pub title: String,
    pub author: String,
    pub email: String,
    pub time: i64,
}

/// What one of the two has and the other lacks, newest first. Of many, only the first are listed.
#[derive(Clone, Debug, Default)]
pub struct Only {
    pub commits: Vec<Commit>,
    pub count: u32,
}

#[derive(Clone, Debug)]
pub struct Meeting {
    /// The last commit both have, unless they have nothing in common.
    pub base: Option<ObjectId>,
    pub left: Only,
    pub right: Only,
}

/// Finds out how two commits are related.
pub fn meet(repo: &Repo, left: ObjectId, right: ObjectId) -> Outcome<Meeting> {
    if left == right {
        return Ok(Meeting { base: Some(left), left: Only::default(), right: Only::default() });
    }
    let (base, count, ours, theirs) = std::thread::scope(|s| {
        let base = s.spawn(|| base(repo, left, right));
        let count = s.spawn(|| count(repo, left, right));
        let ours = s.spawn(|| only(repo, left, right));
        let theirs = only(repo, right, left);
        (joined(base), joined(count), joined(ours), theirs)
    });
    let count = count?;
    Ok(Meeting { base: base?, left: Only { commits: ours?, count: count.0 }, right: Only { commits: theirs?, count: count.1 } })
}

fn joined<T>(work: std::thread::ScopedJoinHandle<'_, Outcome<T>>) -> Outcome<T> {
    work.join().unwrap_or_else(|_| Err(Fault::other("Comparing these didn't work.")))
}

pub(super) fn base(repo: &Repo, left: ObjectId, right: ObjectId) -> Outcome<Option<ObjectId>> {
    let ran = cli::run(look(&repo.root).args(["merge-base", &left.to_string(), &right.to_string()]), None)?;
    match (ran.code, ran.out.lines().next()) {
        (0, Some(hex)) => ObjectId::from_hex(hex.trim()).map(Some).map_err(unreadable),
        // this is how git says that there is none
        (1, _) => Ok(None),
        _ => Err(Fault::from_git(&ran.printed())),
    }
}

fn count(repo: &Repo, left: ObjectId, right: ObjectId) -> Outcome<(u32, u32)> {
    let out = cli::done(look(&repo.root).args(["rev-list", "--count", "--left-right", &format!("{left}...{right}")]), None)?.out;
    let text = out.to_str_lossy();
    let mut all = text.split_whitespace().map(|n| n.parse().unwrap_or(0));
    Ok((all.next().unwrap_or(0), all.next().unwrap_or(0)))
}

fn only(repo: &Repo, has: ObjectId, lacks: ObjectId) -> Outcome<Vec<Commit>> {
    let mut c = look(&repo.root);
    c.args(["log", "-z", "--no-show-signature", "--no-color", "--format=%H%x00%an%x00%ae%x00%ct%x00%s", &format!("-{MOST}")]);
    let out = cli::done(c.args([has.to_string(), format!("^{lacks}")]), None)?.out;
    let fields: Vec<String> = out.split(|b| *b == 0).map(|f| f.to_str_lossy().into_owned()).collect();
    let read = |[hex, author, email, time, title]: &[String; 5]| {
        Ok(Commit {
            id: ObjectId::from_hex(hex.as_bytes()).map_err(unreadable)?,
            title: if title.is_empty() { "No message".into() } else { title.clone() },
            author: author.clone(),
            email: email.clone(),
            time: time.parse().unwrap_or(0),
        })
    };
    fields.as_chunks::<5>().0.iter().map(read).collect()
}

/// The files that differ between two commits, or two trees. Finding them takes a while when the two are far apart, so this is kept
/// for as long as you look at them.
pub struct Between {
    from: ObjectId,
    to: ObjectId,
    pairs: Vec<Pair>,
}

impl Between {
    pub fn read(lib: &gix::Repository, from: ObjectId, to: ObjectId) -> Outcome<Between> {
        let tree = |id| lib.find_object(id).map_err(unreadable)?.peel_to_tree().map_err(unreadable);
        let mut pairs = diff::between(lib, Some(&tree(from)?), &tree(to)?)?;
        diff::tally(lib, &mut pairs);
        Ok(Between { from, to, pairs })
    }

    pub fn is(&self, from: ObjectId, to: ObjectId) -> bool {
        (self.from, self.to) == (from, to)
    }

    pub fn files(&self) -> Vec<FileSum> {
        self.pairs.iter().map(|p| p.sum.clone()).collect()
    }

    fn pair(&self, path: &str) -> Outcome<&Pair> {
        self.pairs.iter().find(|p| p.sum.path == path).ok_or_else(|| Fault::other("That file is the same in both."))
    }

    pub fn file(&self, lib: &gix::Repository, path: &str, all: bool, loose: bool) -> Outcome<FileDiff> {
        diff::of_pair(lib, self.pair(path)?, all, loose)
    }

    pub fn versions(&self, lib: &gix::Repository, path: &str) -> Outcome<Versions> {
        diff::both(lib, self.pair(path)?)
    }
}

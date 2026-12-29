//! Branches that were put away, so that the river doesn't show them. The list is in the repository, where every folder
//! of it and every computer that opens it finds the same one. Git itself takes no notice of it.

use std::collections::BTreeSet;
use std::io::ErrorKind;

use super::fault::unreadable;
use super::repo::Repo;
use super::{Fault, Outcome};

/// The file with their full names, one on each line.
pub const FILE: &str = "merganser-hidden";

/// Their full names, such as `refs/heads/fix`.
pub fn read(repo: &Repo) -> BTreeSet<String> {
    let text = std::fs::read(repo.common_dir.join(FILE)).unwrap_or_default();
    String::from_utf8_lossy(&text).lines().filter(|l| l.starts_with("refs/")).map(String::from).collect()
}

fn write(repo: &Repo, all: &BTreeSet<String>) -> Outcome<()> {
    let (file, part) = (repo.common_dir.join(FILE), repo.common_dir.join(format!("{FILE}-{}", std::process::id())));
    let failed = |e: std::io::Error| Fault::other("The list of hidden branches can't be saved.").detail(e.to_string());
    if all.is_empty() {
        return std::fs::remove_file(file).or_else(|e| if e.kind() == ErrorKind::NotFound { Ok(()) } else { Err(failed(e)) });
    }
    let text: String = all.iter().flat_map(|name| [name, "\n"]).collect();
    std::fs::write(&part, text).and_then(|()| std::fs::rename(&part, file)).map_err(|e| {
        let _ = std::fs::remove_file(&part);
        failed(e)
    })
}

/// Puts branches away, or takes them out again. They go by their full names.
pub fn put(repo: &Repo, names: &[String], away: bool) -> Outcome<()> {
    let before = read(repo);
    let mut all = before.clone();
    if away {
        all.extend(names.iter().cloned());
        // a new branch with the name of an old one shouldn't start out of sight
        let lib = repo.gix()?;
        let mut there = BTreeSet::new();
        for name in all {
            if name.starts_with("refs/") && lib.try_find_reference(name.as_str()).map_err(unreadable)?.is_some() {
                there.insert(name);
            }
        }
        all = there;
    } else {
        all.retain(|n| !names.contains(n));
    }
    if all == before { Ok(()) } else { write(repo, &all) }
}

/// A branch you go to, or that is gone, isn't put away any more. That is no reason for anything else to fail.
pub(super) fn forget(repo: &Repo, names: &[String]) {
    let _ = put(repo, names, false);
}

/// Goes along with a branch that gets another name.
pub(super) fn follow(repo: &Repo, name: &str, to: &str) {
    let (old, new) = (format!("refs/heads/{name}"), format!("refs/heads/{to}"));
    let mut all = read(repo);
    if all.remove(&old) {
        all.insert(new);
        let _ = write(repo, &all);
    }
}

//! Git's own index of the history: every commit with its time, its parents and what files it changed, in one file.
//! With it, reading 92,000 commits takes 0.08 s in place of 0.9 s, and git itself is quicker, too.

use std::path::Path;
use std::sync::atomic::Ordering;

use super::cli;
use super::repo::Repo;
use super::Outcome;

/// So many commits that aren't in the index are worth a new one. Fewer are read quickly enough.
pub const WORTH: u32 = 5000;

/// The most commits whose files are looked at in one go, which takes about ten seconds. The rest follows another time.
const FILES: u32 = 100_000;

/// Has git bring its index up to date when that pays off, while everything else goes on. True when it does.
pub fn tend(repo: &Repo) -> bool {
    if repo.uncharted.load(Ordering::Relaxed) < WORTH {
        return false;
    }
    repo.uncharted.store(0, Ordering::Relaxed);
    let root = repo.root.clone();
    // nobody waits for it, and nothing is lost without it
    std::thread::spawn(move || write(&root).ok());
    true
}

/// Writes the index. Git adds to the one it has, and leaves everything else alone. It never does so in a clone
/// without older history, and this doesn't either when the settings say that git shouldn't.
pub fn write(root: &Path) -> Outcome<()> {
    let set = |args: &[&str]| cli::run(cli::look(root).arg("config").args(args), None);
    if ["core.commitGraph", "gc.writeCommitGraph"].iter().any(|k| set(&["--type=bool", "--get", k]).is_ok_and(|r| r.text() == "false")) {
        return Ok(());
    }
    let args = ["commit-graph", "write", "--reachable", "--split", "--no-progress"];
    // where files are only fetched when needed, looking at them all would fetch them all
    let sparse = set(&["--get-regexp", r"^(remote\..*\.promisor|extensions\.partialclone)$"])?.ok();
    if !sparse {
        let most = format!("--max-new-filters={FILES}");
        if cli::run(cli::git(root).args(args).args(["--changed-paths", &most]), None)?.ok() {
            return Ok(());
        }
    }
    // git before 2.30 doesn't know all of this
    cli::done(cli::git(root).args(args), None)?;
    Ok(())
}

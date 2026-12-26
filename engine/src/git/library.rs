//! The repositories on this computer.

use std::path::{Path, PathBuf};

use super::repo::{Doing, Repo};
use super::{status, Outcome};

/// How many rows of history the list draws next to each name.
const ROWS: usize = 24;
/// Folders that never hold a repository someone works in, but may hold thousands of folders.
const SKIP: &[&str] = &["node_modules", "target", "build", "dist", "vendor", "venv", "__pycache__", "Library", "AppData", "snap", "$RECYCLE.BIN", "System Volume Information"];

/// What the list says about a repository.
#[derive(Clone, Debug)]
pub struct Peek {
    pub name: String,
    pub branch: Option<String>,
    /// When the newest commit on the branch was made.
    pub time: Option<i64>,
    pub ahead: u32,
    pub behind: u32,
    pub changes: u32,
    pub doing: Option<Doing>,
    /// Lane, colour and lines of the newest commits.
    pub rows: Vec<(u16, u8, Vec<u32>)>,
}

/// Finds repositories in a folder and the folders inside it, up to `deep` levels down.
pub fn find(folder: &Path, deep: usize) -> Vec<PathBuf> {
    let (mut out, mut level, mut left) = (Vec::new(), vec![folder.to_path_buf()], 30_000usize);
    for _ in 0..=deep {
        let mut next = Vec::new();
        for dir in level {
            if dir.join(".git").exists() {
                out.push(dir);
                continue;
            }
            for entry in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
                let name = entry.file_name();
                let name = name.to_string_lossy();
                if left == 0 || name.starts_with('.') || SKIP.contains(&name.as_ref()) || !entry.file_type().is_ok_and(|t| t.is_dir()) {
                    continue;
                }
                left -= 1;
                next.push(entry.path());
            }
        }
        level = next;
    }
    out.sort();
    out
}

pub fn peek(path: &Path) -> Outcome<Peek> {
    let repo = Repo::open(path)?;
    let (look, changes) = std::thread::scope(|s| {
        let changes = s.spawn(|| status::count(&repo));
        (repo.snapshot(300), changes.join().expect("status thread"))
    });
    let look = look?;
    let here = look.branches.iter().find(|b| b.here);
    let g = &look.history.graph;
    let rows = (0..g.len().min(ROWS)).map(|r| (g.lanes[r], g.colors[r], g.links(r as u32).to_vec())).collect();
    Ok(Peek {
        name: repo.name(),
        branch: look.head.branch.clone(),
        time: look.history.head_row.map(|r| g.times[r as usize]),
        ahead: here.map_or(0, |b| b.ahead),
        behind: here.map_or(0, |b| b.behind),
        changes: changes?,
        doing: look.doing,
        rows,
    })
}

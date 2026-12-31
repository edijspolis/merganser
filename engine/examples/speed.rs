//! Times the engine on a repository of your choice, without changing it:
//! `cargo run --release --example speed -- /path/to/repository`

use std::time::Instant;

use merganser_engine::git::{diff, history::Sought, repo::Repo, status};

fn main() {
    let path = std::env::args().nth(1).expect("give the path of a repository");
    let time = |what: &str, start: Instant| println!("{what:<34}{:>9.1} ms", start.elapsed().as_secs_f64() * 1000.0);
    let t = Instant::now();
    let repo = Repo::open(path.as_ref()).unwrap();
    time("open", t);
    let t = Instant::now();
    let first = repo.snapshot(1000).unwrap();
    time("first 1,000 commits", t);
    let t = Instant::now();
    let all = repo.snapshot(usize::MAX).unwrap();
    let g = &all.history.graph;
    time(&format!("all {} commits", g.len()), t);
    let t = Instant::now();
    repo.snapshot(usize::MAX).unwrap();
    time("look again", t);
    println!("{:<34}{:>9} lanes, {} branches, {} hidden", "", g.widest, all.branches.len(), all.hidden);
    for how in ["first time", "again"] {
        let t = Instant::now();
        let taken = all.taken().unwrap();
        time(&format!("{} squashed or rebased, {how}", taken.main.len()), t);
    }
    for start in [0, g.len() as u32 / 2, g.len().saturating_sub(40) as u32] {
        let t = Instant::now();
        all.history.read(start, 40);
        time(&format!("40 rows from {start}"), t);
    }
    let t = Instant::now();
    let found = all.history.search("fix scroll").unwrap().len();
    time(&format!("search, {found} found"), t);
    for file in ["scroll_view", "scroll_view.d", "widgets/*.dart"] {
        let t = Instant::now();
        let found = all.history.search_while(&Sought { file: file.into(), ..Sought::default() }, || true).unwrap().len();
        time(&format!("{file}, {found} found"), t);
    }
    let git = repo.gix().unwrap();
    let t = Instant::now();
    let d = diff::detail(&git, None, g.ids[0]).unwrap();
    time(&format!("a commit with {} files", d.files.len()), t);
    if let Some(f) = d.files.first() {
        let t = Instant::now();
        diff::in_commit(&git, g.ids[0], &f.path, false, false).unwrap();
        time("one of its diffs", t);
    }
    let t = Instant::now();
    let s = status::read(&repo).unwrap();
    time(&format!("{} changed files", s.changes.len()), t);
    let t = Instant::now();
    repo.pulse();
    time("has anything moved?", t);
    drop(first);
}

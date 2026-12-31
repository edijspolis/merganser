//! Repositories with the longer SHA-256 hashes. `GIT_DEFAULT_HASH=sha256 cargo test` runs all the other tests with them.

mod lab;

use lab::{run, Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::commit::{self, commit};
use merganser_engine::git::repo::Repo;
use merganser_engine::git::{diff, ops, patch, rewrite, status};

#[test]
fn works_with_longer_hashes() {
    let lab = Lab::new();
    for name in ["server", "a"] {
        std::fs::create_dir_all(lab.path(name)).unwrap();
    }
    run(&lab.path("server"), &["init", "-q", "--bare", "--object-format=sha256"]);
    run(&lab.path("a"), &["init", "-q", "--object-format=sha256"]);
    let b = Bench { repo: Repo::open(&lab.path("a")).unwrap() };
    // compared with nothing, as there is no commit yet
    b.write("a.txt", "1\n2\n3\n");
    b.write("gone.txt", "g\n");
    b.git(&["add", "a.txt"]);
    assert_eq!(b.changes(), ["New a.txt +3 -0 *", "New gone.txt +1 -0"]);
    commit(&b.repo, &[b.pick("a.txt", &[2]), b.pick("gone.txt", &[])], "First", false).unwrap();
    assert_eq!(b.git(&["show", "HEAD:a.txt"]), "1\n2");
    assert_eq!(b.changes(), ["Edited a.txt +1 -0"]);

    std::fs::remove_file(b.repo.root.join("gone.txt")).unwrap();
    commit(&b.repo, &[b.pick("a.txt", &[]), b.pick("gone.txt", &[])], "Second", false).unwrap();
    let head = b.look().head.id.unwrap();
    assert_eq!(head.to_string(), b.git(&["rev-parse", "HEAD"]));
    assert_eq!(head.to_string().len(), 64);
    let lib = b.repo.gix().unwrap();
    let files: Vec<_> = diff::detail(&lib, None, head).unwrap().files.into_iter().map(|f| (f.path, f.added, f.removed)).collect();
    assert_eq!(files, [("a.txt".to_string(), 1, 0), ("gone.txt".to_string(), 0, 1)]);

    // an older commit in two, which writes entries for deleted files by hand
    let stamp = diff::in_commit(&lib, head, "a.txt", true, false).unwrap().stamp;
    let keep = [commit::Pick { path: "a.txt".into(), left_out: vec![], stamp }];
    rewrite::split(&b.repo, head, head, &keep, "Kept", Some("Rest")).unwrap();
    assert_eq!(b.git(&["log", "--format=%s"]), "Rest\nKept\nFirst");
    b.git(&["fsck", "--strict"]);

    b.git(&["remote", "add", "origin", &lab.path("server").display().to_string()]);
    ops::push(&b.repo, &Stop::default(), |_| {}).unwrap();
    assert_eq!(run(&lab.path("server"), &["rev-parse", "main"]), b.git(&["rev-parse", "HEAD"]));

    // git's own index of the history has the longer hashes, too
    b.git(&["commit-graph", "write", "--reachable", "--changed-paths"]);
    assert_eq!(b.rows().iter().map(|r| r.summary.as_str()).collect::<Vec<_>>(), ["Rest", "Kept", "First"]);
    assert!(status::read(&b.repo).unwrap().changes.is_empty());

    // a commit as a patch, and back
    let sent = patch::of_commits(&b.repo, &[b.look().head.id.unwrap()]).unwrap();
    b.git(&["reset", "-q", "--hard", "HEAD~1"]);
    patch::commit(&b.repo, &sent, false).unwrap();
    assert_eq!(b.git(&["log", "--format=%s"]), "Rest\nKept\nFirst");
}

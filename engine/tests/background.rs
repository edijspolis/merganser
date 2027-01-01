//! Fetching while you do something else, and who commits.

mod lab;

use std::path::Path;
use std::time::{Duration, Instant};

use lab::{run, Lab};
use merganser_engine::api::library::{git_identity, set_git_identity};
use merganser_engine::api::session::open_session;
use merganser_engine::api::types::{Identity, ProblemKind};
use merganser_engine::git::ops;

/// A clone of a repository on a server that has gone on since.
fn behind(lab: &Lab) -> lab::Bench {
    let up = lab.empty("up");
    up.write("a.txt", "one\n");
    up.save("First");
    run(&lab.path("."), &["clone", "-q", "--bare", "up", "server.git"]);
    run(&lab.path("."), &["clone", "-q", "server.git", "a"]);
    up.write("a.txt", "two\n");
    up.save("Second");
    up.git(&["push", "-q", "../server.git", "HEAD"]);
    lab.open("a")
}

fn head(folder: &Path, what: &str) -> String {
    run(folder, &["rev-parse", what])
}

#[test]
fn fetches_without_leaving_traces() {
    let lab = Lab::new();
    let b = behind(&lab);
    b.git(&["fetch", "-q"]);
    let last = std::fs::read_to_string(lab.path("a/.git/FETCH_HEAD")).unwrap();
    let up = lab.open("up");
    up.write("a.txt", "three\n");
    up.save("Third");
    up.git(&["push", "-q", "../server.git", "HEAD"]);
    let s = open_session(lab.path("a").to_string_lossy().into_owned()).unwrap();
    s.fetch_quietly().unwrap();
    assert_eq!(head(&lab.path("a"), "@{upstream}"), head(&lab.path("up"), "HEAD"));
    assert_eq!(std::fs::read_to_string(lab.path("a/.git/FETCH_HEAD")).unwrap(), last);

    // a server that is gone doesn't keep the others from answering
    b.git(&["remote", "add", "zoo", "../server.git"]);
    b.git(&["remote", "add", "skipped", "../server.git"]);
    b.git(&["config", "remote.skipped.skipFetchAll", "true"]);
    b.git(&["remote", "set-url", "origin", "../nowhere.git"]);
    assert!(!matches!(s.fetch_quietly().unwrap_err().kind, ProblemKind::Stopped));
    assert_eq!(b.git(&["for-each-ref", "--format=%(refname)", "refs/remotes/zoo/main", "refs/remotes/skipped"]), "refs/remotes/zoo/main");
}

#[test]
fn makes_way() {
    let lab = Lab::new();
    let b = behind(&lab);
    // a server that takes its time
    b.git(&["config", "remote.origin.uploadpack", "sleep 5; git-upload-pack"]);
    let s = open_session(lab.path("a").to_string_lossy().into_owned()).unwrap();
    std::thread::scope(|t| {
        let quiet = t.spawn(|| s.fetch_quietly());
        std::thread::sleep(Duration::from_millis(500));
        // a second one doesn't start
        assert!(matches!(s.fetch_quietly().unwrap_err().kind, ProblemKind::Stopped));
        // work on this computer doesn't wait for it
        let start = Instant::now();
        s.new_branch("mine".into(), None).unwrap();
        assert!(start.elapsed() < Duration::from_secs(1));
        assert!(!quiet.is_finished());
        // the server is needed for something else now
        s.push().unwrap();
        assert!(start.elapsed() < Duration::from_secs(4), "{:?}", start.elapsed());
        assert!(matches!(quiet.join().unwrap().unwrap_err().kind, ProblemKind::Stopped));
    });
    assert_eq!(head(&lab.path("server.git"), "mine"), head(&lab.path("a"), "HEAD"));
}

#[test]
fn knows_who_commits() {
    let lab = Lab::new();
    lab.empty("a").git(&["config", "user.email", "work@example.com"]);
    let who = |name: &str, email: &str, own: bool| Identity { name: name.into(), email: email.into(), own };
    let before = git_identity(None).unwrap();
    set_git_identity(" Ann ".into(), "ann@example.com".into()).unwrap();
    assert_eq!(git_identity(None).unwrap(), who("Ann", "ann@example.com", false));
    let at = |p: &str| git_identity(Some(lab.path(p).to_string_lossy().into_owned())).unwrap();
    assert_eq!(at("a"), who("Ann", "work@example.com", true));
    // its own ones come and go without touching the usual ones
    let root = lab.path("a");
    ops::set_identity(Some(&root), " Ann W. ", "ann@work.example", false).unwrap();
    assert_eq!(at("a"), who("Ann W.", "ann@work.example", true));
    for _ in 0..2 {
        ops::set_identity(Some(&root), "", "", false).unwrap();
        assert_eq!(at("a"), who("Ann", "ann@example.com", false));
    }
    // even when a key is there twice
    run(&root, &["config", "--add", "user.email", "one@example.com"]);
    run(&root, &["config", "--add", "user.email", "two@example.com"]);
    ops::set_identity(Some(&root), "Ann W.", "ann@work.example", false).unwrap();
    assert_eq!(at("a"), who("Ann W.", "ann@work.example", true));
    // the other tests share these settings
    set_git_identity(before.name, before.email).unwrap();
}

//! Names for commits, checked with git itself.

mod lab;

use gix::ObjectId;
use lab::{run, Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::ops::{self, Undo};
use merganser_engine::git::tags::{self, Tag};
use merganser_engine::git::FaultKind;

fn quiet(_: f64) {}

fn undo(b: &Bench, step: &Undo) {
    ops::undo(&b.repo, step, &Stop::default()).unwrap();
}

fn head(b: &Bench) -> ObjectId {
    b.look().head.id.unwrap()
}

fn find(b: &Bench, name: &str) -> Option<Tag> {
    tags::list(&b.repo).unwrap().into_iter().find(|t| t.name == name)
}

/// A repository with one commit and a server that has it, too.
fn two(lab: &Lab) -> (Bench, Bench) {
    run(&lab.path("."), &["init", "-q", "--bare", "server.git"]);
    let a = lab.empty("a");
    a.write("a.txt", "one\n");
    a.save("First");
    a.git(&["remote", "add", "origin", "../server.git"]);
    a.git(&["push", "-q", "-u", "origin", "main"]);
    run(&lab.path("."), &["clone", "-q", "server.git", "mara"]);
    (a, lab.open("mara"))
}

#[test]
fn makes_and_lists_them() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "one\n");
    b.save("First");
    let first = head(&b);
    let plain = tags::make(&b.repo, " v1.0 ", first, " ").unwrap();
    tags::make(&b.repo, "release/žagars", first, "The big one\n\n# and a heading").unwrap();
    // a branch of the same name doesn't get in the way
    b.git(&["branch", "v1.0"]);
    let (v1, big) = (find(&b, "v1.0").unwrap(), find(&b, "release/žagars").unwrap());
    assert_eq!((v1.id, v1.commit, v1.message, v1.summary.as_str()), (first, first, None, "First"));
    assert!(big.id != first && big.commit == first);
    assert_eq!(big.message.as_deref(), Some("The big one\n\n# and a heading"));
    assert_eq!(b.look().tags, 2);

    assert_eq!(tags::make(&b.repo, "v1.0", first, "").unwrap_err().message, "There is already a tag called v1.0.");
    for bad in ["", "-d", "a b", "a..b", "x.lock"] {
        assert!(tags::make(&b.repo, bad, first, "").is_err(), "{bad}");
    }
    undo(&b, &plain);
    assert_eq!((find(&b, "v1.0"), b.git(&["branch", "--list", "v1.0"]).is_empty()), (None, false));

    // things that aren't commits can have tags, too, but there is nothing to show for them
    b.git(&["tag", "tree", "HEAD^{tree}"]);
    assert_eq!(tags::list(&b.repo).unwrap().len(), 1);
}

#[test]
fn newest_come_first() {
    let lab = Lab::new();
    let b = lab.empty("a");
    for (name, time) in [("old", 1_600_000_000), ("new", 1_700_000_000), ("mid", 1_650_000_000)] {
        let date = format!("{time} +0000");
        let git = |args: &[&str]| assert!(std::process::Command::new("git").current_dir(&b.repo.root).args(args).env("GIT_AUTHOR_DATE", &date).env("GIT_COMMITTER_DATE", &date).status().unwrap().success());
        git(&["commit", "-q", "--allow-empty", "-m", name]);
        git(&["tag", name]);
    }
    let names: Vec<_> = tags::list(&b.repo).unwrap().into_iter().map(|t| t.name).collect();
    assert_eq!(names, ["new", "mid", "old"]);
}

#[test]
fn pushes_and_fetches() {
    let lab = Lab::new();
    let (a, mara) = two(&lab);
    let stop = Stop::default();
    for name in ["v1", "v2", "v3"] {
        tags::make(&a.repo, name, head(&a), name).unwrap();
    }
    a.git(&["branch", "v1"]);
    tags::push(&a.repo, "origin", &["v1".into(), "v2".into()], &stop, quiet).unwrap();
    let there = tags::on_server(&a.repo, "origin", &stop).unwrap();
    assert_eq!(there, ["v1", "v2"].map(|n| (n.to_string(), find(&a, n).unwrap().id)));
    assert_eq!(run(&lab.path("server.git"), &["branch", "--list", "v1"]), "", "only the tag goes there");

    // Mara has another v1
    tags::make(&mara.repo, "v1", head(&mara), "Mara's").unwrap();
    let hers = find(&mara, "v1").unwrap().id;
    assert!(tags::push(&mara.repo, "origin", &["v1".into()], &stop, quiet).unwrap_err().message.contains("another tag"));
    tags::fetch(&mara.repo, "origin", &stop, quiet).unwrap();
    assert_eq!((find(&mara, "v1").unwrap().id, find(&mara, "v2").unwrap().id), (hers, find(&a, "v2").unwrap().id));
}

#[test]
fn deletes_here_and_there() {
    let lab = Lab::new();
    let (a, mara) = two(&lab);
    let stop = Stop::default();
    let there = || run(&lab.path("server.git"), &["tag"]);
    tags::make(&a.repo, "v1", head(&a), "One").unwrap();
    tags::push(&a.repo, "origin", &["v1".into()], &stop, quiet).unwrap();
    let id = find(&a, "v1").unwrap().id;

    let gone = tags::delete(&a.repo, "v1", id, None, &stop).unwrap();
    assert_eq!((gone.names.as_slice(), there().as_str(), find(&a, "v1")), (["v1".to_string()].as_slice(), "v1", None));
    undo(&a, &gone.undo);
    assert_eq!(find(&a, "v1").unwrap().message.as_deref(), Some("One"));

    let gone = tags::delete(&a.repo, "v1", id, Some("origin"), &stop).unwrap();
    assert_eq!((gone.names.len(), there().as_str(), find(&a, "v1")), (2, "", None));
    undo(&a, &gone.undo);
    assert_eq!((there().as_str(), find(&a, "v1").unwrap().id), ("v1", id));

    // Mara's v1 is another one, so the server's stays, and hers as well
    tags::make(&mara.repo, "v1", head(&mara), "Mara's").unwrap();
    let hers = find(&mara, "v1").unwrap().id;
    let fault = tags::delete(&mara.repo, "v1", hers, Some("origin"), &stop).unwrap_err();
    assert_eq!((fault.kind, there().as_str()), (FaultKind::Stale, "v1"));
    assert!(fault.message.contains("isn't the same as yours") && find(&mara, "v1").is_some(), "{fault:?}");

    // one that never was on the server
    tags::make(&a.repo, "v2", head(&a), "").unwrap();
    let gone = tags::delete(&a.repo, "v2", head(&a), Some("origin"), &stop).unwrap();
    assert_eq!(gone.names, ["v2"]);
    undo(&a, &gone.undo);
    assert_eq!((there().as_str(), find(&a, "v2").is_some()), ("v1", true));

    // changed by another program since you looked
    a.git(&["tag", "-f", "v2", "v1"]);
    assert_eq!(tags::delete(&a.repo, "v2", head(&a), None, &stop).unwrap_err().kind, FaultKind::Stale);
}

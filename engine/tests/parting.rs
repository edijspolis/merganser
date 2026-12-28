//! Putting only some changes aside, and submodules that come and go.

mod lab;

use lab::{Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::ops::{self, Undo};
use merganser_engine::git::{parts, stashes, FaultKind};

fn undo(b: &Bench, step: &Undo) {
    ops::undo(&b.repo, step, &Stop::default()).unwrap();
}

fn messy(lab: &Lab) -> Bench {
    let b = lab.empty("a");
    b.write("a.txt", "one\ntwo\nthree\nfour\nfive\nsix\nseven\n");
    b.write("crlf.txt", "x\r\ny\r\nz\r\n");
    b.write("gone.txt", "g\n");
    b.write("other.txt", "o\n");
    b.save("First");
    b.write("a.txt", "ONE\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n");
    b.write("crlf.txt", "X\r\ny\r\nZ\r\n");
    b.write("new.txt", "n\n");
    b.write("mine.txt", "m\n");
    b.write("other.txt", "O\n");
    std::fs::remove_file(b.repo.root.join("gone.txt")).unwrap();
    b
}

#[test]
fn stashes_what_is_picked() {
    let lab = Lab::new();
    let b = messy(&lab);
    let before = b.changes();
    let picks = [b.pick("a.txt", &[2, 3]), b.pick("crlf.txt", &[0, 1]), b.pick("gone.txt", &[]), b.pick("new.txt", &[])];
    let step = stashes::some(&b.repo, &picks, "Some of\nit").unwrap();
    assert_eq!(b.changes(), ["Edited a.txt +1 -1", "Edited crlf.txt +1 -1", "New mine.txt +1 -0", "Edited other.txt +1 -1"]);
    assert_eq!(b.text("a.txt"), "one\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n");
    assert_eq!(b.text("crlf.txt"), "X\r\ny\r\nz\r\n");
    let kept = b.look().stashes;
    assert_eq!((kept.len(), kept[0].name().as_str(), kept[0].branch()), (1, "Some of it", Some("main")));
    let files = stashes::files(&b.repo.gix().unwrap(), kept[0].id).unwrap();
    assert_eq!(files.iter().map(|f| format!("{} +{} -{}", f.path, f.added, f.removed)).collect::<Vec<_>>(), ["a.txt +1 -1", "crlf.txt +1 -1", "gone.txt +0 -1", "new.txt +1 -0"]);
    undo(&b, &step);
    assert_eq!((b.changes(), b.look().stashes.len()), (before, 0));

    // commit the rest, and the others come back on top
    stashes::some(&b.repo, &picks, "Again").unwrap();
    b.save("Rest");
    stashes::bring_back(&b.repo, b.look().stashes[0].id, false).unwrap();
    assert_eq!(b.text("a.txt"), "ONE\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n");
    assert_eq!(b.text("new.txt"), "n\n");
    assert_eq!(b.changes().len(), 4);
}

#[test]
fn leaves_all_as_it_was_when_it_cannot() {
    let lab = Lab::new();
    let b = messy(&lab);
    b.write("new.txt", "n\nm\n");
    let before = b.changes();
    let some = |picks: &[_]| stashes::some(&b.repo, picks, "x").unwrap_err();
    assert_eq!(some(&[b.pick("new.txt", &[0])]).message, "new.txt is new, so it can only be stashed as a whole.");
    assert_eq!(some(&[]).message, "Nothing is ticked, so there is nothing to stash.");
    let mut odd = b.pick("a.txt", &[0]);
    odd.stamp = 1;
    assert_eq!(some(&[b.pick("other.txt", &[]), odd]).kind, FaultKind::Stale);
    assert_eq!((b.changes(), b.look().stashes.len()), (before, 0));
}

#[test]
fn stashes_moved_and_staged_files() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("old.txt", "one\ntwo\nthree\nfour\nfive\nsix\n");
    b.write("b.txt", "b\n");
    b.save("First");
    b.git(&["mv", "old.txt", "moved.txt"]);
    b.write("b.txt", "B\n");
    b.git(&["add", "-A"]);
    let step = stashes::some(&b.repo, &[b.pick("moved.txt", &[])], "Move").unwrap();
    assert_eq!(b.changes(), ["Edited b.txt +1 -1 *"]);
    assert_eq!(b.text("old.txt"), "one\ntwo\nthree\nfour\nfive\nsix\n");
    undo(&b, &step);
    assert!(b.repo.root.join("moved.txt").exists() && !b.repo.root.join("old.txt").exists());
}

fn outer(lab: &Lab) -> (Bench, Bench) {
    let (part, all) = (lab.empty("part"), lab.empty("all"));
    part.write("p", "one\n");
    part.save("One");
    all.write("a", "one\n");
    all.save("One");
    (part, all)
}

fn add(b: &Bench, url: &str, path: &str) -> Undo {
    parts::add(&b.repo, url, path, &Stop::default(), |p| assert!((0.0..=1.0).contains(&p))).unwrap()
}

#[test]
fn a_submodule_comes_and_goes() {
    let lab = Lab::new();
    let (part, b) = outer(&lab);
    let url = part.repo.root.to_str().unwrap();
    let step = add(&b, url, "lib/part");
    assert_eq!(b.text("lib/part/p"), "one\n");
    let all = parts::list(&b.repo).unwrap();
    assert_eq!((all.len(), all[0].path.as_str(), all[0].at == all[0].wanted), (1, "lib/part", true));
    undo(&b, &step);
    assert_eq!(b.git(&["status", "--porcelain", "--ignored"]), "");
    assert!(!b.repo.git_dir.join("modules/lib/part").exists() && !b.repo.root.join("lib").exists());
    assert!(!b.git(&["config", "--list", "--local"]).contains("submodule."));

    add(&b, url, "lib/part");
    b.save("With part");
    let before = b.git(&["ls-files", "--stage"]);
    let there = b.repo.root.join("lib/part");
    lab::run(&there, &["switch", "-q", "main"]);
    b.write("lib/part/p", "mine\n");
    assert!(parts::remove(&b.repo, "lib/part").unwrap_err().message.contains("were changed"));
    lab::run(&there, &["commit", "-q", "-am", "Mine"]);
    let mine = lab::run(&there, &["rev-parse", "HEAD"]);
    let step = parts::remove(&b.repo, "lib/part").unwrap();
    assert!(!there.exists() && !b.repo.root.join(".gitmodules").exists());
    assert_eq!(b.changes().iter().filter(|c| c.starts_with("Deleted .gitmodules") || c.starts_with("Submodule")).count(), 2, "{:?}", b.changes());
    undo(&b, &step);
    assert_eq!(b.git(&["ls-files", "--stage"]), before);
    assert_eq!((lab::run(&there, &["rev-parse", "HEAD"]), lab::run(&there, &["branch", "--show-current"])), (mine, "main".into()), "not even a commit that nobody has is lost");

    // the old one keeps its commits when another one takes its place
    parts::remove(&b.repo, "lib/part").unwrap();
    b.save("Without");
    add(&b, url, "lib/part");
    assert_eq!(b.text("lib/part/p"), "one\n");
    assert!(b.repo.git_dir.join("modules/lib/part").exists() && b.repo.git_dir.join("modules/lib/part-2").exists());
}

#[test]
fn one_of_several_goes_and_one_that_is_not_here() {
    let lab = Lab::new();
    let (part, b) = outer(&lab);
    let url = part.repo.root.to_str().unwrap();
    add(&b, url, "one");
    add(&b, url, "two");
    b.save("Both");
    lab::run(&lab.path("."), &["clone", "-q", "all", "copy"]);
    let c = lab.open("copy");
    let step = parts::remove(&c.repo, "one").unwrap();
    let left = |b: &Bench| parts::list(&b.repo).unwrap().into_iter().map(|p| p.path).collect::<Vec<_>>();
    assert_eq!(left(&c), ["two"]);
    undo(&c, &step);
    assert_eq!((left(&c), c.git(&["status", "--porcelain"])), (vec!["one".into(), "two".into()], String::new()));
}

#[test]
fn says_what_is_wrong_with_a_new_one() {
    let lab = Lab::new();
    let (part, b) = outer(&lab);
    let url = part.repo.root.to_str().unwrap().to_string();
    let try_it = |url: &str, path: &str| parts::add(&b.repo, url, path, &Stop::default(), |_| {}).unwrap_err().message;
    assert_eq!(try_it("", "x"), "It needs an address and a folder.");
    assert_eq!(try_it(&url, "../x"), "The folder has to be inside this repository.");
    assert_eq!(try_it(&url, "a"), "There is something at a already.");
    try_it(lab.path("nowhere").to_str().unwrap(), "x");
    lab.empty("void");
    assert_eq!(try_it(lab.path("void").to_str().unwrap(), "x"), "That repository has no commits yet, so there is nothing to put here.");
    assert_eq!(b.git(&["status", "--porcelain", "--ignored"]), "");
    assert!(!b.repo.git_dir.join("modules/x").exists());
    b.write(".gitignore", "out\n");
    assert_eq!(try_it(&url, "out"), "Git ignores out here, because of a rule in .gitignore.");
}

//! Changes as a file: saving some, and putting others to use.

mod lab;

use gix::ObjectId;
use lab::{Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::ops::{self, Joined, Undo};
use merganser_engine::git::{patch, FaultKind};

fn id(b: &Bench, rev: &str) -> ObjectId {
    ObjectId::from_hex(b.git(&["rev-parse", rev]).as_bytes()).unwrap()
}

/// Two repositories that begin alike. In the first one, two commits follow.
fn pair(lab: &Lab) -> (Bench, Bench) {
    let a = lab.empty("a");
    a.write("a.txt", "one\ntwo\nthree\nfour\nfive\nsix\nseven\n");
    a.write("crlf.txt", "x\r\ny\r\n");
    a.save("First");
    lab::run(&lab.path("."), &["clone", "-q", "a", "b"]);
    a.write("a.txt", "one\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n");
    a.write("crlf.txt", "x\r\nY\r\n");
    a.write("naïve name.txt", "ü\n");
    a.save("Größer: seven\n\nAnd a story.");
    a.write("pic.bin", b"\0\x01\x02".repeat(50));
    a.write("a.txt", "ONE\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n");
    a.save("Second");
    (a, lab.open("b"))
}

#[test]
fn carries_commits_over() {
    let lab = Lab::new();
    let (a, b) = pair(&lab);
    // settings that make patches odd are left aside
    for (key, value) in [("diff.noprefix", "true"), ("format.attach", "x"), ("color.ui", "always"), ("format.coverLetter", "true")] {
        a.git(&["config", key, value]);
    }
    let file = patch::of_commits(&a.repo, &[id(&a, "HEAD~1"), id(&a, "HEAD")]).unwrap();
    let p = patch::read(&b.repo, &file).unwrap();
    assert_eq!(p.letters.iter().map(|l| (l.title.as_str(), l.author.as_str())).collect::<Vec<_>>(), [("Größer: seven", "Tester"), ("Second", "Tester")]);
    assert_eq!(p.files.iter().map(|f| (f.path.as_str(), f.added, f.removed, f.binary)).collect::<Vec<_>>(), [("a.txt", 2, 2, false), ("crlf.txt", 1, 1, false), ("naïve name.txt", 1, 0, false), ("pic.bin", 0, 0, true)]);
    assert_eq!(p.trouble, None);

    let before = id(&b, "HEAD");
    let (Joined::Done(made), None) = patch::commit(&b.repo, &file, false).unwrap() else { panic!() };
    assert_eq!(id(&b, "HEAD^{tree}"), id(&a, "HEAD^{tree}"));
    assert_eq!(b.git(&["log", "-2", "--format=%B"]), "Second\n\nGrößer: seven\n\nAnd a story.");
    ops::undo(&b.repo, &Undo::Move(made), &Stop::default()).unwrap();
    assert_eq!(id(&b, "HEAD"), before);

    // or only as changes
    let step = patch::apply(&b.repo, &file).unwrap();
    assert_eq!(id(&b, "HEAD"), before);
    assert_eq!(b.text("crlf.txt"), "x\r\nY\r\n");
    assert_eq!(b.changes().len(), 4);
    ops::undo(&b.repo, &step, &Stop::default()).unwrap();
    assert_eq!(b.changes(), Vec::<String>::new());
    let step = patch::apply(&b.repo, &file).unwrap();
    b.write("a.txt", "something else\n");
    assert_eq!(ops::undo(&b.repo, &step, &Stop::default()).unwrap_err().kind, FaultKind::Stale);
    assert_eq!(b.text("a.txt"), "something else\n");
}

#[test]
fn holds_only_what_was_picked() {
    let lab = Lab::new();
    let (_, b) = pair(&lab);
    b.write("a.txt", "ONE\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n");
    b.write("new.txt", "new\n");
    b.write("other.txt", "other\n");
    let before = b.changes();
    let file = patch::of_changes(&b.repo, &[b.pick("a.txt", &[0, 1]), b.pick("new.txt", &[])]).unwrap();
    assert_eq!(b.changes(), before);
    b.git(&["stash", "-u", "-q"]);
    patch::apply(&b.repo, &file).unwrap();
    assert_eq!(b.changes(), ["Edited a.txt +1 -1", "New new.txt +1 -0"]);
    assert_eq!(b.text("a.txt"), "one\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n");
    assert_eq!(patch::read(&b.repo, &file).unwrap().letters, []);
    assert!(patch::commit(&b.repo, &file, false).unwrap_err().message.contains("only changes"));
}

#[test]
fn before_the_first_commit() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "a\n");
    let file = patch::of_changes(&b.repo, &[b.pick("a.txt", &[])]).unwrap();
    let c = lab.empty("c");
    patch::apply(&c.repo, &file).unwrap();
    assert_eq!(c.text("a.txt"), "a\n");
}

#[test]
fn says_why_it_does_not_fit() {
    let lab = Lab::new();
    let (a, b) = pair(&lab);
    let (first, second) = (patch::of_commits(&a.repo, &[id(&a, "HEAD~1")]).unwrap(), patch::of_commits(&a.repo, &[id(&a, "HEAD")]).unwrap());
    for junk in [&b""[..], b"hello\n", b"\0\0\0", b"diff --git a/x b/x\n@@ -1 +1 @@\n"] {
        assert_eq!(patch::read(&b.repo, junk).unwrap_err().message, "This file isn't a patch, or it is damaged.");
    }
    // files outside of here are none of its business
    let evil = b"--- /dev/null\n+++ b/../evil.txt\n@@ -0,0 +1 @@\n+evil\n";
    assert!(patch::apply(&b.repo, evil).is_err());
    assert!(!lab.path("evil.txt").exists());

    b.write("a.txt", "mine\n");
    assert_eq!(patch::read(&b.repo, &first).unwrap().trouble.unwrap(), "a.txt looks different here.");
    assert!(patch::apply(&b.repo, &first).unwrap_err().message.starts_with("The patch doesn't fit here."));
    let fault = patch::commit(&b.repo, &first, false).unwrap_err();
    assert_eq!((fault.kind, fault.message.as_str()), (FaultKind::LocalChanges, "Your changes to a.txt are in the way. Commit or stash them first."));
    let (Joined::Done(made), Some(stash)) = patch::commit(&b.repo, &first, true).unwrap() else { panic!() };
    ops::undo(&b.repo, &Undo::All(vec![Undo::Move(made), Undo::Unstash(stash)]), &Stop::default()).unwrap();
    assert_eq!(b.text("a.txt"), "mine\n");

    // when the commits don't fit, all is as it was, what you changed yourself included
    b.save("Mine");
    b.write("crlf.txt", "changed\r\n");
    b.write("a.txt", "mine, too\n");
    let now = id(&b, "HEAD");
    let fault = patch::commit(&b.repo, &second, true).unwrap_err();
    assert!(fault.message.starts_with("\"Second\" doesn't fit here"), "{}", fault.message);
    assert_eq!((id(&b, "HEAD"), b.changes().len(), b.look().doing), (now, 2, None));
    assert_eq!(b.git(&["stash", "list"]), "");
}

#[test]
fn takes_files_from_windows() {
    let lab = Lab::new();
    let (a, b) = pair(&lab);
    a.write("a.txt", "ONE\ntwo\nthree\nfour\nfive\nsix\nseven\n");
    a.git(&["stash", "-q"]);
    let text = "--- a/a.txt\r\n+++ b/a.txt\r\n@@ -1,2 +1,2 @@\r\n-one\r\n+ONE\r\n two\r\n";
    patch::apply(&b.repo, text.as_bytes()).unwrap();
    assert_eq!(b.text("a.txt"), "ONE\ntwo\nthree\nfour\nfive\nsix\nseven\n");
}

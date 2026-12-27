//! Moving a branch to another commit.

mod lab;

use gix::ObjectId;
use lab::{Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::ops::{self, Span, Undo};
use merganser_engine::git::FaultKind;

fn id(hex: &str) -> ObjectId {
    ObjectId::from_hex(hex.as_bytes()).unwrap()
}

/// Three commits, of which the last two change a file and add one each.
fn three(lab: &Lab) -> (Bench, Vec<ObjectId>) {
    let b = lab.empty("a");
    b.write("other.txt", "1\n");
    let ids = ["1", "2", "3"].iter().map(|n| {
        b.write("a.txt", format!("{n}\n"));
        b.write(&format!("new{n}.txt"), n);
        id(&b.save(n))
    });
    let ids = ids.collect();
    (b, ids)
}

/// The commit, the branch, and everything that isn't committed.
fn now(b: &Bench) -> (ObjectId, String, String) {
    (id(&b.git(&["rev-parse", "HEAD"])), b.git(&["branch", "--show-current"]), b.git(&["status", "--porcelain"]))
}

fn undo(b: &Bench, step: &Undo) {
    ops::undo(&b.repo, step, &Stop::default()).unwrap();
}

#[test]
fn keeps_the_changes_or_not() {
    let lab = Lab::new();
    let (b, c) = three(&lab);
    b.write("other.txt", "mine\n");
    b.write("staged.txt", "mine\n");
    b.git(&["add", "staged.txt"]);
    let before = now(&b);

    let (step, _) = ops::move_to(&b.repo, c[2], c[0], true, false).unwrap();
    assert_eq!((now(&b).0, now(&b).1.as_str(), b.text("a.txt").as_str()), (c[0], "main", "3\n"));
    assert_eq!(b.changes().len(), 5, "{:?}", b.changes());
    undo(&b, &step);
    assert_eq!(now(&b), before, "even what was staged is");

    let (step, stashed) = ops::move_to(&b.repo, c[2], c[0], false, false).unwrap();
    assert_eq!((now(&b).0, b.text("a.txt").as_str(), b.repo.root.join("new3.txt").exists(), stashed), (c[0], "1\n", false, None));
    assert_eq!((b.text("other.txt").as_str(), b.text("staged.txt").as_str()), ("mine\n", "mine\n"), "yours is still there");
    undo(&b, &step);
    assert_eq!((now(&b).0, b.text("a.txt").as_str(), b.text("other.txt").as_str()), (c[2], "3\n", "mine\n"));
}

#[test]
fn never_overwrites_your_work() {
    let lab = Lab::new();
    let (b, c) = three(&lab);
    b.write("a.txt", "mine\n");
    let before = now(&b);
    assert_eq!(ops::move_to(&b.repo, c[2], c[0], false, false).unwrap_err().kind, FaultKind::LocalChanges);
    assert_eq!((now(&b), b.text("a.txt").as_str()), (before.clone(), "mine\n"));
    let (step, stashed) = ops::move_to(&b.repo, c[2], c[0], false, true).unwrap();
    assert_eq!((now(&b).0, b.text("a.txt").as_str(), stashed.is_some()), (c[0], "1\n", true));
    undo(&b, &step);
    assert_eq!((now(&b), b.text("a.txt").as_str()), (before, "mine\n"));

    // a new file where a commit has one
    b.git(&["checkout", "-q", "a.txt"]);
    ops::move_to(&b.repo, c[2], c[0], false, false).unwrap();
    b.write("new3.txt", "mine");
    assert_eq!(ops::move_to(&b.repo, c[0], c[2], false, false).unwrap_err().kind, FaultKind::LocalChanges);
    assert_eq!((now(&b).0, b.text("new3.txt").as_str()), (c[0], "mine"));
}

#[test]
fn goes_anywhere_and_counts_what_that_means() {
    let lab = Lab::new();
    let (b, c) = three(&lab);
    let span = |to: ObjectId| ops::span(&b.repo, to).unwrap();
    assert_eq!(span(c[0]), Span { leaves: 2, only: 2, joins: 0 });
    b.git(&["tag", "v2", &c[1].to_string()]);
    assert_eq!(span(c[0]), Span { leaves: 2, only: 1, joins: 0 });
    b.git(&["switch", "-q", "-c", "side", &c[0].to_string()]);
    b.write("side.txt", "x\n");
    let side = id(&b.save("side"));
    assert_eq!(span(c[2]), Span { leaves: 1, only: 1, joins: 2 });
    assert!(ops::move_to(&b.repo, side, c[2], true, false).is_err(), "there is nothing to keep");
    let (step, _) = ops::move_to(&b.repo, side, c[2], false, false).unwrap();
    assert_eq!((now(&b).0, now(&b).1.as_str(), b.git(&["rev-parse", "main"])), (c[2], "side", c[2].to_string()));
    undo(&b, &step);
    assert_eq!(now(&b), (side, "side".into(), String::new()));

    // someone was faster
    assert_eq!(ops::move_to(&b.repo, c[2], c[0], true, false).unwrap_err().kind, FaultKind::Stale);
    let (step, _) = ops::move_to(&b.repo, side, c[0], true, false).unwrap();
    b.save("meanwhile");
    assert_eq!(ops::undo(&b.repo, &step, &Stop::default()).unwrap_err().kind, FaultKind::Stale);
    // without a branch there is nothing to move
    b.git(&["switch", "-q", "--detach"]);
    assert!(ops::span(&b.repo, c[0]).is_err() && ops::move_to(&b.repo, now(&b).0, c[0], false, false).is_err());
}

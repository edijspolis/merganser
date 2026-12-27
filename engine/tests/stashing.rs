//! Changes put aside, checked with git itself.

mod lab;

use lab::{Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::ops::{self, Undo};
use merganser_engine::git::{stashes, FaultKind};
use gix::ObjectId;

fn undo(b: &Bench, step: &Undo) {
    ops::undo(&b.repo, step, &Stop::default()).unwrap();
}

fn names(b: &Bench) -> Vec<String> {
    b.look().stashes.iter().map(|s| s.name()).collect()
}

/// `a.txt` with nine lines, and three stashes: one changes the first line, one the last, one adds files.
fn three(lab: &Lab) -> (Bench, [ObjectId; 3]) {
    let b = lab.empty("a");
    b.write("a.txt", "1\n2\n3\n4\n5\n6\n7\n8\n9\n");
    b.write("b.txt", "b\n");
    b.save("First");
    let stash = |name: &str| ops::stash(&b.repo, name).unwrap().unwrap();
    b.write("a.txt", "one\n2\n3\n4\n5\n6\n7\n8\n9\n");
    let top = stash("Top line");
    b.write("a.txt", "1\n2\n3\n4\n5\n6\n7\n8\nnine\n");
    let end = stash("Last line");
    b.write("b.txt", "bee\n");
    b.write("dir/žagars.txt", "new\n");
    let new = stash("New: with a colon");
    (b, [top, end, new])
}

#[test]
fn lists_and_looks_inside() {
    let lab = Lab::new();
    let (b, [top, _, new]) = three(&lab);
    let all = b.look().stashes;
    assert_eq!(names(&b).iter().filter(|n| *n == "New: with a colon").count(), 1);
    assert!(all.len() == 3 && all.iter().all(|s| s.branch() == Some("main")));
    let lib = b.repo.gix().unwrap();
    let files: Vec<_> = stashes::files(&lib, new).unwrap().into_iter().map(|f| (f.path, f.added, f.removed)).collect();
    assert_eq!(files, [("b.txt".to_string(), 1, 1), ("dir/žagars.txt".to_string(), 1, 0)]);
    assert_eq!((stashes::count(&lib, new).unwrap(), stashes::count(&lib, top).unwrap()), (2, 1));
    assert_eq!(stashes::in_stash(&lib, new, "dir/žagars.txt", false, false).unwrap().lines.iter().filter(|l| l.text == "new").count(), 1);
    assert!(stashes::in_stash(&lib, new, "b.txt", false, false).unwrap().lines.iter().any(|l| l.text == "bee"));

    // the ones git makes without a name, on a branch and on none
    b.write("b.txt", "x\n");
    b.git(&["stash", "-q"]);
    b.git(&["checkout", "-q", "--detach"]);
    b.write("b.txt", "y\n");
    b.git(&["stash", "-q"]);
    let all = b.look().stashes;
    let unnamed: Vec<_> = all.iter().filter(|s| s.name() == "Changes after \"First\"").map(|s| s.branch()).collect();
    assert!(unnamed.len() == 2 && unnamed.contains(&None) && unnamed.contains(&Some("main")), "{all:?}");
    b.git(&["stash", "clear"]);
    assert!(b.look().stashes.is_empty());
}

#[test]
fn brings_back_any_of_them() {
    let lab = Lab::new();
    let (b, [top, end, new]) = three(&lab);
    // from the bottom of the list, and back again
    let step = stashes::bring_back(&b.repo, top, false).unwrap().unwrap();
    assert!(b.text("a.txt").starts_with("one\n") && names(&b).len() == 2 && !names(&b).contains(&"Top line".into()));
    undo(&b, &step);
    assert_eq!((b.changes().len(), names(&b).len()), (0, 3));
    assert!(names(&b).contains(&"Top line".into()));
    // a copy stays
    assert_eq!(stashes::bring_back(&b.repo, new, true).unwrap(), None);
    assert_eq!((names(&b).len(), b.changes().len(), b.text("dir/žagars.txt").as_str()), (3, 2, "new\n"));
    // on top of other changes it works, but can't be told apart afterwards
    assert_eq!(stashes::bring_back(&b.repo, end, false).unwrap(), None);
    assert_eq!((names(&b).len(), b.changes().len()), (2, 3));
    assert_eq!(stashes::bring_back(&b.repo, end, false).unwrap_err().message, "That stash isn't there any more.");
}

#[test]
fn leaves_everything_alone_when_it_does_not_fit() {
    let lab = Lab::new();
    let (b, [top, _, new]) = three(&lab);
    let refused = |id, kind: FaultKind, word: &str| {
        let before = (b.git(&["status", "--porcelain"]), names(&b).len());
        let fault = stashes::bring_back(&b.repo, id, false).unwrap_err();
        assert!(fault.kind == kind && fault.message.contains(word), "{fault:?}");
        assert_eq!((b.git(&["status", "--porcelain"]), names(&b).len()), before);
    };
    // changes to the same file, staged or not
    b.write("a.txt", "mine\n");
    refused(top, FaultKind::LocalChanges, "a.txt");
    b.git(&["add", "a.txt"]);
    refused(top, FaultKind::LocalChanges, "a.txt");
    b.git(&["reset", "-q", "--hard"]);
    // a new file where the stash has one
    b.write("dir/žagars.txt", "mine\n");
    refused(new, FaultKind::Other, "žagars.txt");
    b.save("Mine");
    refused(new, FaultKind::Stale, "žagars.txt");
    // the same line, changed since
    b.write("a.txt", "uno\n2\n3\n4\n5\n6\n7\n8\n9\n");
    b.save("Spanish");
    refused(top, FaultKind::Stale, "a.txt");
    // that is what a branch is for
    assert_eq!(stashes::branch(&b.repo, top, "main").unwrap_err().message, "There is already a branch called main.");
    stashes::branch(&b.repo, top, "from-stash").unwrap();
    assert_eq!((b.git(&["branch", "--show-current"]).as_str(), names(&b).len()), ("from-stash", 2));
    assert!(b.text("a.txt").starts_with("one\n"));
}

#[test]
fn merges_with_what_changed_elsewhere_in_the_file() {
    let lab = Lab::new();
    let (b, [top, ..]) = three(&lab);
    b.write("a.txt", "1\n2\n3\n4\n5\n6\n7\n8\nneun\n");
    b.save("German");
    stashes::bring_back(&b.repo, top, false).unwrap();
    assert_eq!(b.text("a.txt"), "one\n2\n3\n4\n5\n6\n7\n8\nneun\n");
}

#[test]
fn deletes_and_puts_back() {
    let lab = Lab::new();
    let (b, [top, end, new]) = three(&lab);
    let before = b.git(&["stash", "list", "--format=%H %gs"]);
    let pulse = b.repo.pulse();
    let step = stashes::delete(&b.repo, &[end]).unwrap();
    assert_ne!(b.repo.pulse(), pulse, "the app has to notice");
    assert_eq!(names(&b).len(), 2);
    undo(&b, &step);
    let mut ids: Vec<_> = b.look().stashes.iter().map(|s| s.id).collect();
    ids.sort();
    let mut all = vec![top, end, new];
    all.sort();
    assert_eq!(ids, all);
    b.git(&["stash", "clear"]);
    undo(&b, &Undo::Stashes([new, end, top].map(|id| (id, before.lines().find_map(|l| l.strip_prefix(&format!("{id} "))).unwrap().to_string())).to_vec()));
    assert_eq!(b.git(&["stash", "list", "--format=%H %gs"]), before, "all at once, they are back in order");
    let step = stashes::delete(&b.repo, &[new, end, top]).unwrap();
    assert_eq!(b.git(&["stash", "list"]), "");
    undo(&b, &step);
    assert_eq!(b.git(&["stash", "list", "--format=%H %gs"]), before);
}

//! Looking at a few files gives the same answer as looking at all of them.

mod lab;

use lab::{Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::commit::{self, Pick};
use merganser_engine::git::ops::{self, Undo};
use merganser_engine::git::status::{self, Change};

fn pick(path: &str) -> Pick {
    Pick { path: path.into(), left_out: Vec::new(), stamp: 0 }
}

/// Every changed file, asked for alone, has to look as it does among all the others.
fn same_alone(b: &Bench) -> Vec<Change> {
    let all = status::read(&b.repo).unwrap().changes;
    for c in &all {
        let some = status::read_some(&b.repo, &[&c.sum.path]).unwrap().changes;
        assert_eq!(some.iter().find(|s| s.sum.path == c.sum.path), Some(c));
    }
    all
}

fn many_kinds(b: &Bench) {
    for n in 0..6 {
        b.write(&format!("dir/{n}.txt"), format!("file {n}\n").repeat(20 + n));
    }
    b.write("[odd] *.txt", "odd\n");
    b.write("half.txt", "1\n2\n3\n4\n5\n6\n7\n8\n9\n");
    b.save("Start");
    b.write("dir/0.txt", "edited\n");
    b.git(&["rm", "-q", "dir/1.txt"]);
    std::fs::remove_file(b.repo.root.join("dir/2.txt")).unwrap();
    b.git(&["mv", "dir/3.txt", "moved.txt"]);
    b.write("[odd] *.txt", "odd\nand more\n");
    b.write("new/deep/file.txt", "new\n");
    b.write("half.txt", "one\n2\n3\n4\n5\n6\n7\n8\n9\n");
    b.git(&["add", "half.txt"]);
    b.write("half.txt", "one\n2\n3\n4\n5\n6\n7\n8\nnine\n");
    // moved, and git only knows the new name
    std::fs::rename(b.repo.root.join("dir/4.txt"), b.repo.root.join("announced.txt")).unwrap();
    b.git(&["add", "-N", "announced.txt"]);
}

#[test]
fn one_file_looks_the_same_alone() {
    let lab = Lab::new();
    let b = lab.empty("kinds");
    b.write("first.txt", "before any commit\n");
    b.git(&["add", "first.txt"]);
    b.write("second.txt", "not staged\n");
    assert_eq!(same_alone(&b).len(), 2);
    many_kinds(&b);
    assert_eq!(same_alone(&b).len(), 8);
    assert!(status::read_some(&b.repo, &["not/here.txt"]).unwrap().changes.iter().all(|c| c.sum.path != "not/here.txt"));
}

#[test]
fn commits_a_moved_file_with_its_old_name() {
    let lab = Lab::new();
    let b = lab.empty("moved");
    many_kinds(&b);
    commit::commit(&b.repo, &[pick("moved.txt")], "Move it", false).unwrap();
    assert_eq!(b.git(&["show", "--format=", "--name-status", "-M", "HEAD"]), "R100\tdir/3.txt\tmoved.txt");
    commit::commit(&b.repo, &[pick("announced.txt")], "Move another", false).unwrap();
    assert_eq!(b.git(&["show", "--format=", "--name-status", "-M", "HEAD"]), "R100\tdir/4.txt\tannounced.txt");
    commit::commit(&b.repo, &[pick("[odd] *.txt"), pick("dir/1.txt")], "Odd", false).unwrap();
    assert_eq!(b.git(&["show", "--format=", "--name-only", "HEAD"]).lines().count(), 2);
}

#[test]
fn a_file_moved_and_then_deleted() {
    let lab = Lab::new();
    let b = lab.empty("gone");
    b.write("old.txt", "text\n".repeat(9));
    b.save("Start");
    b.git(&["mv", "old.txt", "new.txt"]);
    std::fs::remove_file(b.repo.root.join("new.txt")).unwrap();
    assert_eq!(same_alone(&b)[0].sum.path, "old.txt");
    commit::commit(&b.repo, &[pick("old.txt")], "Gone", false).unwrap();
    assert_eq!(b.git(&["ls-tree", "-r", "HEAD"]), "");
}

#[test]
fn more_files_than_fit_in_a_command() {
    let lab = Lab::new();
    let b = lab.empty("many");
    b.git(&["commit", "-q", "--allow-empty", "-m", "Start"]);
    let names: Vec<String> = (0..150).map(|n| format!("many/{n}.txt")).collect();
    names.iter().for_each(|n| b.write(n, "x\n"));
    b.write("other.txt", "stays\n");
    commit::commit(&b.repo, &names.iter().map(|n| pick(n)).collect::<Vec<_>>(), "Many", false).unwrap();
    assert_eq!(b.changes(), ["New other.txt +1 -0"]);
}

#[test]
fn what_was_thrown_away_comes_back_later_or_not_at_all() {
    let lab = Lab::new();
    let b = lab.empty("later");
    b.write("a.txt", "one\ntwo\nthree\n");
    b.write("b.txt", "b\n");
    b.save("Start");
    b.write("a.txt", "ONE\ntwo\nthree\n");
    let step: Undo = ops::discard(&b.repo, &["a.txt".into()]).unwrap().unwrap();
    // something else was committed since
    b.write("b.txt", "other\n");
    b.save("Other");
    ops::undo(&b.repo, &step, &Stop::default()).unwrap();
    assert_eq!(b.text("a.txt"), "ONE\ntwo\nthree\n");

    let step = ops::discard(&b.repo, &["a.txt".into()]).unwrap().unwrap();
    b.write("a.txt", "first\ntwo\nthree\n");
    b.save("The same line");
    ops::undo(&b.repo, &step, &Stop::default()).unwrap_err();
    assert_eq!((b.text("a.txt").as_str(), b.changes().len()), ("first\ntwo\nthree\n", 0));
}

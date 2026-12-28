//! Several commits at once, files that git should leave alone, and who else is here.

mod lab;

use lab::{Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::conflict::{self, Choice, Take};
use merganser_engine::git::ignore::{self, Scope};
use merganser_engine::git::ops::{self, Joined, Undo};
use merganser_engine::git::{commit, FaultKind};

/// `main`, and a branch `side` with four commits: a.txt, b.txt, a.txt again and c.txt.
fn two_ways(lab: &Lab) -> (Bench, Vec<String>) {
    let b = lab.empty("ways");
    b.write("a.txt", "one\n");
    b.save("Start");
    b.git(&["switch", "-q", "-c", "side"]);
    let mut ids = Vec::new();
    for (file, text) in [("a.txt", "two\n"), ("b.txt", "b\n"), ("a.txt", "three\n"), ("c.txt", "c\n")] {
        b.write(file, text);
        ids.push(b.save(&format!("{file} is {}", text.trim())));
    }
    b.git(&["switch", "-q", "main"]);
    (b, ids)
}

fn titles(b: &Bench, n: &str) -> Vec<String> {
    b.git(&["log", "--format=%s", "-n", n]).lines().map(String::from).collect()
}

fn made(j: Joined) -> commit::Made {
    let Joined::Done(m) = j else { panic!("{j:?}") };
    m
}

#[test]
fn copies_several_and_takes_them_back() {
    let lab = Lab::new();
    let (b, ids) = two_ways(&lab);
    let start = b.git(&["rev-parse", "HEAD"]);
    b.write("mine.txt", "not finished\n");
    let m = made(ops::cherry_pick(&b.repo, &ids).unwrap());
    assert_eq!(titles(&b, "4"), ["c.txt is c", "a.txt is three", "b.txt is b", "a.txt is two"]);
    ops::undo(&b.repo, &Undo::Move(m), &Stop::default()).unwrap();
    assert_eq!((b.git(&["rev-parse", "HEAD"]), b.text("mine.txt").as_str()), (start.clone(), "not finished\n"));

    // those that are here already are passed over, wherever they are
    ops::cherry_pick(&b.repo, &ids[1..2]).unwrap();
    made(ops::cherry_pick(&b.repo, &ids).unwrap());
    assert_eq!(titles(&b, "4"), ["c.txt is c", "a.txt is three", "a.txt is two", "b.txt is b"]);
    assert_eq!(ops::cherry_pick(&b.repo, &[ids[1].clone(), ids[3].clone()]).unwrap(), Joined::Nothing);
    assert_eq!(b.look().doing, None);

    // and all of them undone again, the newest first
    let here: Vec<String> = b.git(&["rev-list", "-n", "4", "HEAD"]).lines().map(String::from).collect();
    made(ops::revert(&b.repo, &here, false).unwrap());
    assert_eq!(b.git(&["diff", "--stat", &start, "HEAD"]), "");
}

#[test]
fn stops_for_a_conflict_and_goes_on() {
    let lab = Lab::new();
    let (b, ids) = two_ways(&lab);
    b.write("a.txt", "other\n");
    let start = b.save("Another way");
    let some = [ids[1].clone(), ids[2].clone(), ids[1].clone(), ids[3].clone()];
    assert_eq!(ops::cherry_pick(&b.repo, &some).unwrap(), Joined::Clash);
    conflict::cancel(&b.repo).unwrap();
    assert_eq!(b.git(&["rev-parse", "HEAD"]), start, "all of it is gone, also what worked");

    assert_eq!(ops::cherry_pick(&b.repo, &some).unwrap(), Joined::Clash);
    let clash = conflict::read(&b.repo).unwrap();
    let choice = |take| [Choice { path: "a.txt".into(), stamp: clash.files[0].stamp(), takes: vec![take], edits: Vec::new() }];
    let m = made(conflict::finish(&b.repo, &choice(Take::Theirs)).unwrap());
    assert_eq!(titles(&b, "3"), ["c.txt is c", "a.txt is three", "b.txt is b"]);
    ops::undo(&b.repo, &Undo::Move(m), &Stop::default()).unwrap();
    assert_eq!(b.git(&["rev-parse", "HEAD"]), start, "undo takes all of them back");

    // deciding for what was here leaves nothing of one, and the others still come
    assert_eq!(ops::cherry_pick(&b.repo, &some).unwrap(), Joined::Clash);
    made(conflict::finish(&b.repo, &choice(Take::Ours)).unwrap());
    assert_eq!(titles(&b, "3"), ["c.txt is c", "b.txt is b", "Another way"]);
}

#[test]
fn cancels_only_what_is_under_way() {
    let lab = Lab::new();
    let (b, _) = two_ways(&lab);
    let old = b.git(&["rev-parse", "HEAD"]);
    b.write("a.txt", "other\n");
    let start = b.save("Another way");
    assert_eq!(ops::merge(&b.repo, "side", false).unwrap(), Joined::Clash);
    // left behind by something that ended badly
    b.write(".git/sequencer/head", format!("{old}\n"));
    conflict::cancel(&b.repo).unwrap();
    assert_eq!(b.git(&["rev-parse", "HEAD"]), start);
}

#[test]
fn never_stops_halfway_over_your_changes() {
    let lab = Lab::new();
    let (b, ids) = two_ways(&lab);
    let start = b.git(&["rev-parse", "HEAD"]);
    b.write("a.txt", "one\nmine\n");
    for some in [vec![ids[1].clone(), ids[0].clone()], vec![ids[0].clone()]] {
        let fault = ops::cherry_pick(&b.repo, &some).unwrap_err();
        assert_eq!(fault.kind, FaultKind::LocalChanges, "{fault:?}");
        assert_eq!((b.git(&["rev-parse", "HEAD"]), b.text("a.txt").as_str(), b.look().doing), (start.clone(), "one\nmine\n", None));
        assert!(!b.repo.root.join("b.txt").exists());
    }
}

#[test]
fn reverts_merges_among_others() {
    let lab = Lab::new();
    let (b, _) = two_ways(&lab);
    b.write("d.txt", "d\n");
    b.save("d");
    let before = b.git(&["rev-parse", "HEAD"]);
    ops::merge(&b.repo, "side", false).unwrap();
    b.write("e.txt", "e\n");
    b.save("e");
    let two: Vec<String> = b.git(&["rev-list", "--first-parent", "-n", "2", "HEAD"]).lines().map(String::from).collect();
    made(ops::revert(&b.repo, &two, true).unwrap());
    assert_eq!(b.git(&["diff", "--stat", &before, "HEAD"]), "");
}

#[test]
fn ignores_files() {
    let lab = Lab::new();
    let b = lab.empty("quiet");
    b.write("start", "");
    b.save("Start");
    for f in ["out/a.log", "out/b.log", "c.log", "odd [1]*.txt", "deep/er/x", "deep/y"] {
        b.write(f, "x");
    }
    let all = b.changes().len();
    let undo = ignore::add(&b.repo, "odd [1]*.txt", Scope::File, false).unwrap();
    assert_eq!((b.text(".gitignore").as_str(), b.changes().len()), ("/odd \\[1]\\*.txt\n", all), "one is gone, and .gitignore is new");
    ops::undo(&b.repo, &undo, &Stop::default()).unwrap();
    assert!(!b.repo.root.join(".gitignore").exists());

    b.write(".gitignore", "# mine\r\n*.tmp");
    ignore::add(&b.repo, "out/a.log", Scope::Ending, false).unwrap();
    assert_eq!(b.text(".gitignore"), "# mine\r\n*.tmp\r\n*.log\r\n");
    let undo = ignore::add(&b.repo, "deep/er/x", Scope::Folder, true).unwrap();
    assert!(b.text(".git/info/exclude").ends_with("/deep/er/\n"));
    let left = b.git(&["status", "--porcelain", "-uall"]);
    assert_eq!(left.lines().map(|l| &l[3..]).collect::<Vec<_>>(), [".gitignore", "deep/y", "\"odd [1]*.txt\""], "{left}");
    b.write(".git/info/exclude", "changed");
    assert_eq!(ops::undo(&b.repo, &undo, &Stop::default()).unwrap_err().kind, FaultKind::Stale);

    // a rule closer to the file wins, and then nothing is written
    b.write("deep/.gitignore", "!y\n");
    let before = b.text(".gitignore");
    assert!(ignore::add(&b.repo, "deep/y", Scope::File, false).is_err());
    assert_eq!(b.text(".gitignore"), before);
    assert!(ignore::add(&b.repo, "Makefile", Scope::Ending, false).is_err());
}

#[test]
fn knows_who_else_is_here() {
    let lab = Lab::new();
    let b = lab.sample();
    let all = commit::people(&b.repo).unwrap();
    assert!(all.iter().any(|(name, mail)| name == "Priya Nair" && mail.contains('@')), "{all:?}");
    let you = b.git(&["config", "user.email"]);
    assert!(all.iter().all(|(_, mail)| *mail != you));
    assert!(commit::people(&lab.empty("new").repo).unwrap().is_empty());
}

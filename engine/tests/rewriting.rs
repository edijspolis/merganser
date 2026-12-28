//! Splitting older commits, taking something out of them and adding to them.

mod lab;

use gix::ObjectId;
use lab::{run, Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::commit::Pick;
use merganser_engine::git::ops::{self, Joined, Undo};
use merganser_engine::git::{diff, rewrite, FaultKind};

fn id(hex: &str) -> ObjectId {
    ObjectId::from_hex(hex.as_bytes()).unwrap()
}

fn head(b: &Bench) -> ObjectId {
    b.look().head.id.unwrap()
}

/// A file of a commit, without some of its changed lines.
fn part(b: &Bench, commit: ObjectId, path: &str, left_out: &[u32]) -> Pick {
    let stamp = diff::in_commit(&b.repo.gix().unwrap(), commit, path, true, false).unwrap().stamp;
    Pick { path: path.into(), left_out: left_out.to_vec(), stamp }
}

fn undo(b: &Bench, how: Joined) {
    let Joined::Done(made) = how else { panic!("{how:?}") };
    ops::undo(&b.repo, &Undo::Rewrite(made), &Stop::default()).unwrap();
}

/// What the newest commits say and which files they change, newest first.
fn told(b: &Bench, most: usize) -> Vec<String> {
    let all = b.git(&["log", &format!("-{most}"), "--format=@%s", "--name-status", "--no-renames"]);
    all.split('@').skip(1).map(|c| c.split_whitespace().collect::<Vec<_>>().join(" ")).collect()
}

/// Three commits, the middle one with several changes.
fn three(lab: &Lab) -> (Bench, ObjectId) {
    let b = lab.empty("a");
    b.write("a.txt", "one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\n");
    b.write("gone.txt", "g\n");
    b.write("old.txt", "moved\nalong\nwith\nall\nof\nit\n");
    b.save("First");
    b.write("a.txt", "ONE\ntwo\nthree\nfour\nfive\nsix\nseven\nEIGHT\n");
    b.write("new.txt", "n\nm\n");
    b.git(&["rm", "-q", "gone.txt"]);
    b.git(&["mv", "old.txt", "moved.txt"]);
    b.git(&["add", "-A"]);
    b.git(&["-c", "user.name=Someone", "commit", "-q", "-m", "Middle\n\nWith a story."]);
    let middle = id(&b.git(&["rev-parse", "HEAD"]));
    b.write("last.txt", "l\n");
    b.save("Last");
    (b, middle)
}

#[test]
fn splits_by_file_and_by_line() {
    let lab = Lab::new();
    let (b, middle) = three(&lab);
    let (before, files) = (head(&b), b.git(&["rev-parse", "HEAD^{tree}"]));
    // uncommitted and staged things are none of its business
    b.write("a.txt", "mine\n");
    b.write("last.txt", "staged\n");
    b.git(&["add", "last.txt"]);
    let status = b.git(&["status", "--porcelain"]);
    // 0: -one, 1: +ONE, 2: -eight, 3: +EIGHT
    let keep = [part(&b, middle, "a.txt", &[2, 3]), part(&b, middle, "moved.txt", &[]), part(&b, middle, "new.txt", &[1])];
    let how = rewrite::split(&b.repo, before, middle, &keep, "Kept", Some("Rest")).unwrap();
    assert_eq!(told(&b, 4), ["Last A last.txt", "Rest M a.txt D gone.txt M new.txt", "Kept M a.txt A moved.txt A new.txt D old.txt", "First A a.txt A gone.txt A old.txt"]);
    assert_eq!(b.git(&["show", "HEAD~2:a.txt"]), "ONE\ntwo\nthree\nfour\nfive\nsix\nseven\neight");
    assert_eq!(b.git(&["show", "HEAD~2:new.txt"]), "n");
    assert_eq!(b.git(&["log", "-3", "--format=%an"]), "Tester\nSomeone\nSomeone");
    assert_eq!(b.git(&["rev-parse", "HEAD^{tree}"]), files);
    assert_eq!(b.git(&["status", "--porcelain"]), status);
    b.git(&["fsck", "--strict"]);
    undo(&b, how);
    assert_eq!(head(&b), before);
    assert_eq!(b.git(&["status", "--porcelain"]), status);
}

#[test]
fn takes_changes_out_and_leaves_them_uncommitted() {
    let lab = Lab::new();
    let (b, middle) = three(&lab);
    let before = head(&b);
    let keep = [part(&b, middle, "a.txt", &[0, 1]), part(&b, middle, "gone.txt", &[])];
    let how = rewrite::split(&b.repo, before, middle, &keep, "Middle", None).unwrap();
    assert_eq!(told(&b, 2), ["Last A last.txt", "Middle M a.txt D gone.txt"]);
    assert_eq!(b.text("a.txt"), "ONE\ntwo\nthree\nfour\nfive\nsix\nseven\nEIGHT\n");
    assert_eq!(b.changes(), ["Edited a.txt +1 -1", "New moved.txt +6 -0", "New new.txt +2 -0", "Deleted old.txt +0 -6"]);
    undo(&b, how);
    assert_eq!((head(&b), b.changes()), (before, Vec::<String>::new()));
}

#[test]
fn the_first_commit_can_be_split_too() {
    let lab = Lab::new();
    let (b, _) = three(&lab);
    let (before, root) = (head(&b), id(&b.git(&["rev-parse", "HEAD~2"])));
    rewrite::split(&b.repo, before, root, &[part(&b, root, "gone.txt", &[])], "Root", Some("Then")).unwrap();
    assert_eq!(told(&b, 9)[2..], ["Then A a.txt A old.txt", "Root A gone.txt"]);
}

#[test]
fn says_no_when_it_makes_no_sense() {
    let lab = Lab::new();
    let (b, middle) = three(&lab);
    let now = head(&b);
    let all: Vec<Pick> = ["a.txt", "gone.txt", "moved.txt", "new.txt"].iter().map(|p| part(&b, middle, p, &[])).collect();
    let says = |keep: &[Pick], message: &str, rest: Option<&str>| rewrite::split(&b.repo, now, middle, keep, message, rest).unwrap_err().message;
    assert_eq!(says(&all, "a", Some("b")), "Nothing is left out, so there is nothing to split off.");
    assert_eq!(says(&[], "a", Some("b")), "Nothing would be left in this commit. Keep something in it.");
    assert_eq!(says(&all[..1], "a", Some(" ")), "Every commit needs a message.");
    let odd = Pick { stamp: 1, left_out: vec![0], ..all[0].clone() };
    assert_eq!(rewrite::split(&b.repo, now, middle, &[odd], "a", None).unwrap_err().kind, FaultKind::Stale);
    assert_eq!(rewrite::split(&b.repo, middle, middle, &all[..1], "a", None).unwrap_err().kind, FaultKind::Stale);
    // what a server has stays
    run(&lab.path("."), &["init", "-q", "--bare", "server.git"]);
    b.git(&["remote", "add", "origin", "../server.git"]);
    b.git(&["push", "-q", "origin", &format!("{middle}:refs/heads/main")]);
    assert!(says(&all[..1], "a", None).contains("on a server already"));
    assert_eq!((head(&b), b.changes()), (now, Vec::<String>::new()));
}

#[test]
fn adds_changes_to_an_older_commit() {
    let lab = Lab::new();
    let (b, middle) = three(&lab);
    b.write("a.txt", "zero\nONE\ntwo\nthree\nfour\nFIVE\nsix\nseven\nEIGHT\nnine\n");
    b.write("more.txt", "more\n");
    let before = head(&b);
    // 0: +zero, 1: -five, 2: +FIVE, 3: +nine
    let how = rewrite::amend(&b.repo, before, middle, &[b.pick("a.txt", &[1, 2]), b.pick("more.txt", &[])], "Middle again").unwrap();
    assert_eq!(told(&b, 2), ["Last A last.txt", "Middle again M a.txt D gone.txt A more.txt A moved.txt A new.txt D old.txt"]);
    assert_eq!(b.git(&["show", "HEAD~1:a.txt"]), "zero\nONE\ntwo\nthree\nfour\nfive\nsix\nseven\nEIGHT\nnine");
    assert_eq!(b.changes(), ["Edited a.txt +1 -1"]);
    undo(&b, how);
    assert_eq!((head(&b), b.changes()), (before, vec!["Edited a.txt +3 -1".into(), "New more.txt +1 -0".into()]));
    // the message alone
    let how = rewrite::amend(&b.repo, before, middle, &[], "Only words").unwrap();
    assert_eq!(b.git(&["log", "-1", "--format=%s", "HEAD~1"]), "Only words");
    undo(&b, how);
    assert_eq!(rewrite::amend(&b.repo, before, middle, &[], "Middle\n\nWith a story.").unwrap(), Joined::Nothing);
}

#[test]
fn later_commits_can_be_in_the_way() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "one\ntwo\nthree\nfour\nfive\nsix\n");
    b.save("First");
    b.write("a.txt", "one\nTWO\nthree\nfour\nfive\nSIX\n");
    let second = id(&b.save("Second"));
    b.write("a.txt", "one\nTwo\nthree\nfour\nfive\nSIX\n");
    b.save("Third");
    b.write("a.txt", "one\nTwo!\nthree\nfour\nfive\nSIX\n");
    let now = head(&b);
    let fault = rewrite::amend(&b.repo, now, second, &[b.pick("a.txt", &[])], "Second").unwrap_err();
    assert!(fault.message.contains("Clean up"), "{}", fault.message);
    // 0: -two, 1: +TWO, 2: -six, 3: +SIX
    let fault = rewrite::split(&b.repo, now, second, &[part(&b, second, "a.txt", &[0, 1])], "Second", None).unwrap_err();
    assert!(fault.message.starts_with("\"Third\" changed the same lines later"), "{}", fault.message);
    assert_eq!((head(&b), b.changes()), (now, vec!["Edited a.txt +1 -1".into()]));
    // other lines of the same file are no trouble
    rewrite::split(&b.repo, now, second, &[part(&b, second, "a.txt", &[2, 3])], "Second", None).unwrap();
    assert_eq!(b.changes(), ["Edited a.txt +2 -2"]);
    assert_eq!(b.git(&["show", "HEAD:a.txt"]), "one\nTwo\nthree\nfour\nfive\nsix");
    assert!(!b.repo.git_dir.read_dir().unwrap().flatten().any(|e| e.file_name().to_string_lossy().starts_with("merganser-")), "nothing is left behind");
}

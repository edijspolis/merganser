//! Branches whose work came into another one as one commit or by a rebase, so git doesn't know that they are merged.

mod lab;

use lab::{Bench, Lab};

const TEXT: &str = "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n13\n14\n15\n16\n17\n18\n19\n20\n";

/// The branches that are taken into the main one, and into the one you're on.
fn taken(b: &Bench) -> (Vec<String>, Vec<String>) {
    let s = b.look();
    let t = s.taken().unwrap();
    assert_eq!(s.taken().unwrap(), t, "remembered");
    let names = |ids: &[gix::ObjectId]| {
        let mut all: Vec<String> = s.branches.iter().filter(|b| ids.contains(&b.id)).map(|b| b.name.clone()).collect();
        all.sort();
        all
    };
    (names(&t.main), names(&t.here))
}

fn main_only(b: &Bench) -> Vec<String> {
    taken(b).0
}

fn start(lab: &Lab) -> Bench {
    let b = lab.empty("a");
    b.write("a.txt", TEXT);
    b.write("b.txt", "b\n");
    b.save("Start");
    b
}

/// A branch with two commits, and back to main.
fn work(b: &Bench, name: &str) {
    b.git(&["switch", "-qc", name]);
    b.write("a.txt", TEXT.replace("10\n", "ten\n"));
    b.save("Ten");
    b.write("a.txt", TEXT.replace("10\n", "ten\nand more\n"));
    b.write("new.txt", "new\n");
    b.save("More");
    b.git(&["switch", "-q", "main"]);
}

fn squash(b: &Bench, name: &str) {
    b.git(&["merge", "-q", "--squash", name]);
    b.git(&["commit", "-qm", "All of it (#1)"]);
}

#[test]
fn knows_a_branch_that_became_one_commit() {
    let lab = Lab::new();
    let b = start(&lab);
    work(&b, "fix");
    assert!(main_only(&b).is_empty(), "nothing took it yet");
    // the same file changes elsewhere before and after, so its lines are at other places
    b.write("a.txt", format!("0\n{TEXT}"));
    b.save("Before");
    squash(&b, "fix");
    b.write("a.txt", b.text("a.txt").replace("20\n", "twenty\n"));
    b.save("After");
    assert_eq!(taken(&b), (vec!["fix".to_string()], vec!["fix".to_string()]));

    // one more commit, and there is something new in it again
    b.git(&["switch", "-q", "fix"]);
    b.write("b.txt", "bb\n");
    b.save("One more");
    b.git(&["switch", "-q", "main"]);
    assert!(main_only(&b).is_empty());
}

#[test]
fn knows_a_branch_that_was_rebased_into_it() {
    let lab = Lab::new();
    let b = start(&lab);
    work(&b, "fix");
    b.write("b.txt", "bb\n");
    b.save("Something else");
    b.git(&["cherry-pick", "fix~1"]);
    assert!(main_only(&b).is_empty(), "half of it is there");
    b.git(&["cherry-pick", "fix"]);
    assert_eq!(main_only(&b), ["fix"]);
}

#[test]
fn tells_the_main_branch_from_yours() {
    let lab = Lab::new();
    let b = start(&lab);
    work(&b, "fix");
    b.git(&["switch", "-qc", "next"]);
    squash(&b, "fix");
    assert_eq!(taken(&b), (vec![], vec!["fix".to_string()]));
    b.git(&["switch", "-q", "main"]);
    assert_eq!(taken(&b), (vec![], vec![]));
}

#[test]
fn follows_a_branch_that_took_in_the_main_one() {
    let lab = Lab::new();
    let b = start(&lab);
    work(&b, "fix");
    b.write("b.txt", "bb\n");
    b.save("Something else");
    b.git(&["switch", "-q", "fix"]);
    b.git(&["merge", "-q", "--no-edit", "main"]);
    b.git(&["switch", "-q", "main"]);
    assert!(main_only(&b).is_empty());
    squash(&b, "fix");
    assert_eq!(main_only(&b), ["fix"]);
    // and once more after that
    b.write("b.txt", "bbb\n");
    b.save("Later");
    b.git(&["switch", "-q", "fix"]);
    b.git(&["merge", "-q", "--no-edit", "main"]);
    b.git(&["switch", "-q", "main"]);
    assert_eq!(main_only(&b), ["fix"]);
}

#[test]
fn never_takes_something_else_for_it() {
    let lab = Lab::new();
    let b = start(&lab);
    // main did and undid the same before the branch began
    b.write("b.txt", "bb\n");
    b.save("Try");
    b.write("b.txt", "b\n");
    b.save("Take it back");
    b.git(&["switch", "-qc", "again"]);
    b.write("b.txt", "bb\n");
    b.save("Try again");
    b.git(&["switch", "-q", "main"]);
    work(&b, "fix");
    // the same files, but not the same lines
    b.write("a.txt", TEXT.replace("10\n", "ten\nand less\n"));
    b.write("new.txt", "new\n");
    b.save("Nearly");
    // pictures only count when they are the same to the byte
    b.git(&["switch", "-qc", "pic"]);
    b.write("pic.png", b"\0one");
    b.save("A picture");
    b.git(&["switch", "-q", "main"]);
    b.write("pic.png", b"\0two");
    b.save("Another picture");
    // it did something and took it back, which nobody has
    b.git(&["switch", "-qc", "nothing"]);
    b.write("b.txt", "c\n");
    b.save("Try c");
    b.write("b.txt", "b\n");
    b.save("No c");
    b.git(&["switch", "-q", "main"]);
    assert!(main_only(&b).is_empty(), "{:?}", main_only(&b));
    b.git(&["switch", "-q", "--orphan", "apart"]);
    b.write("x.txt", "x\n");
    b.save("Nothing in common");
    b.git(&["switch", "-q", "main"]);
    assert!(main_only(&b).is_empty());
}

#[test]
fn works_in_a_clone_with_little_history() {
    let lab = Lab::new();
    let b = start(&lab);
    work(&b, "fix");
    squash(&b, "fix");
    for n in 0..3 {
        b.write("b.txt", format!("{n}\n"));
        b.save("Later");
    }
    let from = format!("file://{}", b.repo.root.display());
    lab::run(&lab.path(""), &["clone", "-q", "--depth", "2", "--no-single-branch", &from, "short"]);
    assert!(main_only(&lab.open("short")).is_empty(), "what is missing isn't guessed");
}

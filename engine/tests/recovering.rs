//! Finding commits that no branch has any more.

mod lab;

use gix::ObjectId;
use lab::{run, Bench, Lab};
use merganser_engine::git::gone::{self, Why};
use merganser_engine::git::ops;
use merganser_engine::git::tidy::{self, Step};

fn id(hex: &str) -> ObjectId {
    ObjectId::from_hex(hex.as_bytes()).unwrap()
}

fn save(b: &Bench, name: &str) -> ObjectId {
    b.write(&format!("{name}.txt"), format!("{name}\n"));
    id(&b.save(name))
}

/// Why, the branch, and the titles.
fn found(b: &Bench, deep: bool) -> Vec<(Why, String, String)> {
    let all = gone::find(&b.repo, deep).unwrap();
    let mut all: Vec<_> = all.into_iter().map(|l| (l.why, l.branch.unwrap_or_default(), l.commits.iter().map(|c| c.title.as_str()).collect::<Vec<_>>().join(" "))).collect();
    // much happens within a second here
    all.sort_by(|a, b| a.2.cmp(&b.2));
    all
}

fn is(why: Why, branch: &str, titles: &str) -> (Why, String, String) {
    (why, branch.into(), titles.into())
}

#[test]
fn nothing_is_lost_at_first() {
    let lab = Lab::new();
    let b = lab.empty("a");
    assert_eq!((found(&b, false), found(&b, true)), (vec![], vec![]), "not even a commit");
    save(&b, "one");
    b.git(&["tag", "v1"]);
    b.git(&["switch", "-q", "-c", "side"]);
    save(&b, "two");
    b.git(&["switch", "-q", "main"]);
    // two stashes, of which only the last has a name in git
    for n in ["x", "y"] {
        b.write("one.txt", n);
        ops::stash(&b.repo, n).unwrap();
    }
    assert_eq!((found(&b, false), found(&b, true)), (vec![], vec![]));
}

#[test]
fn finds_what_went_away_and_says_why() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let one = save(&b, "one");
    // moved back over two commits
    save(&b, "two");
    let three = save(&b, "three");
    b.git(&["reset", "-q", "--hard", &one.to_string()]);
    assert_eq!(found(&b, false), [is(Why::Moved, "main", "three two")]);
    let line = &gone::find(&b.repo, false).unwrap()[0];
    assert_eq!((line.commits[0].id, line.count), (three, 2));
    b.git(&["branch", "again", &three.to_string()]);
    assert_eq!(found(&b, false), [], "it is back");
    // amended
    save(&b, "draft");
    b.git(&["commit", "-q", "--amend", "-m", "final"]);
    assert_eq!(found(&b, false), [is(Why::Amended, "main", "draft")]);
    // a branch that is gone
    b.git(&["switch", "-q", "-c", "feature/old"]);
    save(&b, "idea");
    b.git(&["switch", "-q", "main"]);
    b.git(&["branch", "-q", "-D", "feature/old"]);
    // and work on no branch
    b.git(&["switch", "-q", "--detach"]);
    save(&b, "nowhere");
    b.git(&["switch", "-q", "main"]);
    assert_eq!(found(&b, false), [is(Why::Amended, "main", "draft"), is(Why::Deleted, "feature/old", "idea"), is(Why::Loose, "", "nowhere")]);
}

#[test]
fn leaves_out_the_steps_of_a_rebase() {
    let lab = Lab::new();
    let b = lab.empty("a");
    save(&b, "one");
    let c: Vec<_> = ["two", "three", "four"].iter().map(|n| save(&b, n)).collect();
    let first = b.look().loose.last().copied().unwrap();
    let step = |ids: &[ObjectId]| Step { ids: ids.to_vec(), message: None };
    tidy::tidy(&b.repo, c[2], &[step(&[first]), step(&[c[2], c[0]]), step(&[c[1]])], false).unwrap();
    assert_eq!(found(&b, false), [is(Why::Rewritten, "main", "four three two")]);
    // only messages
    let head = b.look().head.id.unwrap();
    let ids: Vec<_> = b.look().loose.into_iter().rev().collect();
    let new = Step { ids: vec![ids[2]], message: Some("new".into()) };
    tidy::tidy(&b.repo, head, &[step(&ids[..1]), step(&ids[1..2]), new], false).unwrap();
    assert_eq!(found(&b, false), [is(Why::Rewritten, "main", "four three two"), is(Why::Rewritten, "main", "three")]);
}

#[test]
fn looks_deeper_for_stashes_and_unvisited_branches() {
    let lab = Lab::new();
    let b = lab.empty("a");
    save(&b, "one");
    b.write("one.txt", "mine\n");
    b.write("new.txt", "new\n");
    let stash = ops::stash(&b.repo, "Gust warnings").unwrap().unwrap();
    b.git(&["stash", "drop", "-q"]);
    // a branch that was never checked out
    let tree = b.git(&["rev-parse", "HEAD^{tree}"]);
    let far = b.git(&["commit-tree", "-p", "HEAD", "-m", "far away", &tree]);
    b.git(&["branch", "far", &far]);
    b.git(&["branch", "-q", "-D", "far"]);
    assert_eq!(found(&b, false), []);
    assert_eq!(found(&b, true), [is(Why::Stash, "main", "Gust warnings"), is(Why::Unknown, "", "far away")]);
    gone::put_back_stash(&b.repo, stash).unwrap();
    let list = b.look().stashes;
    assert_eq!((list.len(), list[0].id, list[0].name().as_str(), list[0].branch()), (1, stash, "Gust warnings", Some("main")));
    assert_eq!(found(&b, true), [is(Why::Unknown, "", "far away")]);
}

#[test]
fn sees_what_was_replaced_on_the_server() {
    let lab = Lab::new();
    let b = lab.empty("a");
    save(&b, "one");
    run(&lab.path("."), &["init", "-q", "--bare", "-b", "main", "server.git"]);
    b.git(&["remote", "add", "origin", "../server.git"]);
    b.git(&["push", "-q", "-u", "origin", "main"]);
    run(&lab.path("."), &["clone", "-q", "server.git", "other"]);
    let other = lab.open("other");
    other.git(&["config", "user.name", "Mara"]);
    other.git(&["config", "user.email", "mara@example.com"]);
    save(&other, "theirs");
    other.git(&["push", "-q"]);
    b.git(&["fetch", "-q"]);
    other.git(&["commit", "-q", "--amend", "-m", "better"]);
    other.git(&["push", "-q", "--force"]);
    b.git(&["fetch", "-q"]);
    assert_eq!(found(&b, false), [is(Why::Replaced, "origin/main", "theirs")]);
}

#[test]
fn copes_with_other_folders_and_missing_commits() {
    let lab = Lab::new();
    let b = lab.empty("a");
    save(&b, "one");
    b.git(&["worktree", "add", "-q", "-b", "side", "../side"]);
    let side = lab.open("side");
    save(&side, "over there");
    side.git(&["reset", "-q", "--hard", "HEAD~1"]);
    for at in [&b, &side] {
        assert_eq!(found(at, false), [is(Why::Moved, "side", "over there")]);
    }
    // git has cleared it away, but still has it in its log
    b.git(&["prune", "--expire=now"]);
    let lost = save(&b, "lost").to_string();
    b.git(&["reset", "-q", "--hard", "HEAD~1"]);
    std::fs::remove_file(b.repo.common_dir.join("objects").join(&lost[..2]).join(&lost[2..])).unwrap();
    assert_eq!(found(&b, false), [is(Why::Moved, "side", "over there")]);
}

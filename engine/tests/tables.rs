//! Repositories that keep their branches in tables (reftable), the way git 3.0 makes them. Needs git 2.45 or newer, and
//! passes without looking at anything with an older one. To run all the other tests this way, too, set
//! GIT_DEFAULT_REF_FORMAT=reftable.

mod lab;

use lab::{run, try_run, Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::repo::{Doing, Repo};
use merganser_engine::git::{conflict, gone, ops, refs, tags, trees};

/// An empty repository with tables, if git can make one.
fn tables(lab: &Lab) -> Option<Bench> {
    std::fs::create_dir_all(lab.path("a")).unwrap();
    if !try_run(&lab.path("a"), &["init", "-q", "--ref-format=reftable"]).0 {
        eprintln!("this git is too old for reftable, so nothing was tested");
        return None;
    }
    assert!(lab.path("a/.git/reftable").is_dir());
    Some(lab.open("a"))
}

fn names(b: &Bench) -> Vec<String> {
    b.look().branches.into_iter().map(|b| b.name).collect()
}

#[test]
fn reads_branches_and_tags() {
    let lab = Lab::new();
    let Some(b) = tables(&lab) else { return };
    // before the first commit
    let s = b.look();
    assert_eq!((s.head.branch.as_deref(), s.head.id, s.branches.len()), (Some("main"), None, 0));
    b.write("a.txt", "1\n");
    let one = b.save("One");
    assert_eq!((b.look().head.id.unwrap().to_string(), names(&b)), (one.clone(), vec!["main".to_string()]));
    b.git(&["tag", "light"]);
    b.git(&["tag", "-a", "-m", "With a note", "heavy"]);
    b.git(&["switch", "-q", "-c", "team/fix"]);
    let s = b.look();
    assert_eq!((s.head.branch.as_deref(), s.tags), (Some("team/fix"), 2));
    let all = tags::list(&b.repo).unwrap();
    assert!(all.iter().all(|t| t.commit.to_string() == one));
    assert_eq!(all.iter().find(|t| t.name == "heavy").unwrap().message.as_deref(), Some("With a note"));
    // without a branch
    b.git(&["switch", "-q", "--detach"]);
    assert_eq!((b.look().head.branch, b.look().head.id.unwrap().to_string()), (None, one));
}

#[test]
fn notices_every_change() {
    let lab = Lab::new();
    let Some(b) = tables(&lab) else { return };
    b.write("a.txt", "1\n");
    b.save("One");
    b.git(&["worktree", "add", "-q", "-b", "side", "../side"]);
    let mut last = b.repo.pulse();
    let mut moved = |what: &str| {
        let now = b.repo.pulse();
        assert_ne!(std::mem::replace(&mut last, now), now, "{what}");
        assert_eq!(b.repo.pulse(), now, "looking changes nothing");
    };
    b.git(&["branch", "new"]);
    moved("a new branch");
    assert!(names(&b).contains(&"new".to_string()));
    b.git(&["branch", "-D", "new"]);
    moved("a deleted branch");
    assert!(!names(&b).contains(&"new".to_string()));
    b.git(&["symbolic-ref", "HEAD", "refs/heads/elsewhere"]);
    moved("another branch checked out");
    b.git(&["symbolic-ref", "HEAD", "refs/heads/main"]);
    moved("and back");
    run(&lab.path("side"), &["switch", "-q", "-c", "third"]);
    moved("another branch in another folder");
    b.git(&["pack-refs", "--all"]);
    b.look();
}

#[test]
fn knows_what_other_folders_have_open() {
    let lab = Lab::new();
    let Some(b) = tables(&lab) else { return };
    b.write("a.txt", "1\n");
    b.save("One");
    b.git(&["worktree", "add", "-q", "-b", "side", "../side"]);
    let path = |name: &str| std::fs::canonicalize(lab.path(name)).unwrap();
    let there = |repo: &Repo, name: &str| trees::elsewhere(repo).get(name).map(|p| std::fs::canonicalize(p).unwrap());
    assert_eq!((there(&b.repo, "side"), there(&b.repo, "main")), (Some(path("side")), None));
    assert!(trees::only_here(&b.repo, "side").is_err());
    // the same from over there, where HEAD is another one
    let side = lab.open("side");
    assert_eq!(side.look().head.branch.as_deref(), Some("side"));
    assert_eq!((there(&side.repo, "main"), there(&side.repo, "side")), (Some(path("a")), None));
}

/// `main` and `side` both changed the only line.
fn apart(b: &Bench) -> String {
    b.write("a.txt", "1\n");
    b.save("One");
    b.git(&["switch", "-q", "-c", "side"]);
    b.write("a.txt", "side\n");
    let side = b.save("Side");
    b.git(&["switch", "-q", "main"]);
    b.write("a.txt", "main\n");
    b.save("Main");
    side
}

#[test]
fn knows_what_is_under_way() {
    let lab = Lab::new();
    let Some(b) = tables(&lab) else { return };
    let side = apart(&b);
    let doing = || b.look().doing;
    assert_eq!(doing(), None);
    // git keeps what it copies or undoes in the tables, too
    assert!(matches!(ops::cherry_pick(&b.repo, &[side.clone()]), Ok(ops::Joined::Clash)));
    assert_eq!(doing(), Some(Doing::CherryPick));
    assert!(side.starts_with(&conflict::read(&b.repo).unwrap().theirs));
    b.git(&["cherry-pick", "--abort"]);
    assert_eq!(doing(), None);
    let first = b.git(&["rev-parse", "HEAD~"]);
    assert!(matches!(ops::revert(&b.repo, &[first], false), Ok(ops::Joined::Clash)));
    assert_eq!(doing(), Some(Doing::Revert));
    b.git(&["revert", "--abort"]);
    assert!(!try_run(&b.repo.root, &["merge", "side"]).0);
    assert_eq!(doing(), Some(Doing::Merge));
    assert_eq!(conflict::read(&b.repo).unwrap().theirs, "side");
    b.git(&["merge", "--abort"]);
    // a message of your own doesn't say what comes in, and git has that in a file
    assert!(!try_run(&b.repo.root, &["merge", "-m", "Bring it in", "side"]).0);
    let theirs = conflict::read(&b.repo).unwrap().theirs;
    assert!(!theirs.is_empty() && side.starts_with(&theirs), "{theirs}");
    b.git(&["merge", "--abort"]);
    assert!(!try_run(&b.repo.root, &["rebase", "side"]).0);
    assert_eq!(doing(), Some(Doing::Rebase));
    b.git(&["rebase", "--abort"]);
    assert_eq!(doing(), None);
}

#[test]
fn reads_stashes_and_logs() {
    let lab = Lab::new();
    let Some(b) = tables(&lab) else { return };
    apart(&b);
    for name in ["First", "Second"] {
        b.write("a.txt", format!("{name}\n"));
        ops::stash(&b.repo, name).unwrap().unwrap();
    }
    let mut kept: Vec<_> = b.look().stashes.iter().map(|s| s.name()).collect();
    kept.sort();
    assert_eq!(kept, ["First", "Second"]);
    b.git(&["stash", "clear"]); // they would hold on to the commit
    assert!(b.look().stashes.is_empty());
    let before = b.git(&["rev-parse", "HEAD"]);
    b.git(&["commit", "-q", "--amend", "-m", "Main again"]);
    let last = refs::log(&b.repo.gix().unwrap(), "refs/heads/main").pop().unwrap();
    assert_eq!((last.old.unwrap().to_string(), last.what.as_str()), (before.clone(), "commit (amend): Main again"));
    b.git(&["branch", "-D", "side"]);
    let lost = gone::find(&b.repo, false).unwrap();
    let of = |why: gone::Why| lost.iter().find(|l| l.why == why).unwrap_or_else(|| panic!("{lost:?}"));
    assert_eq!(of(gone::Why::Amended).commits[0].id.to_string(), before);
    assert_eq!(of(gone::Why::Deleted).branch.as_deref(), Some("side"));
    let stop = Stop::default();
    ops::fetch_quietly(&b.repo, &stop).unwrap();
}

#[test]
fn goes_on_after_moving_to_tables() {
    let lab = Lab::new();
    if tables(&lab).is_none() {
        return;
    }
    let b = lab.empty("b");
    apart(&b);
    let (before, pulse) = (names(&b), b.repo.pulse());
    let other = if b.repo.git_dir.join("reftable").is_dir() { "files" } else { "reftable" };
    // git can do that since 2.46
    if try_run(&b.repo.root, &["refs", "migrate", &format!("--ref-format={other}")]).0 {
        assert_ne!(b.repo.pulse(), pulse);
        assert_eq!(names(&b), before);
    }
}

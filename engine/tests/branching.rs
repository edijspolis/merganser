//! What can be done to branches, checked with git itself.

mod lab;

use lab::{run, Bench, Lab};
use merganser_engine::git::branches::{self, Doomed};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::conflict::{self, Choice, Take};
use merganser_engine::git::ops::{self, Joined, Undo};
use merganser_engine::git::repo::{Branch, Doing};
use merganser_engine::git::FaultKind;

fn quiet(_: f64) {}

fn undo(b: &Bench, step: &Undo) {
    ops::undo(&b.repo, step, &Stop::default()).unwrap();
}

fn find(b: &Bench, name: &str) -> Option<Branch> {
    b.look().branches.into_iter().find(|b| b.name == name)
}

fn doom(b: &Bench, name: &str, server: bool) -> Doomed {
    let found = find(b, name).unwrap();
    Doomed { name: name.into(), id: found.id, local: !found.remote_only, server: found.server.filter(|_| server) }
}

/// A repository with `main` and `fix` on a server, a clone of it called `mara`, and `fix` one commit beyond `main`.
fn two(lab: &Lab) -> (Bench, Bench) {
    run(&lab.path("."), &["init", "-q", "--bare", "server.git"]);
    let a = lab.empty("a");
    a.write("a.txt", "one\ntwo\nthree\n");
    a.save("First");
    a.git(&["remote", "add", "origin", "../server.git"]);
    a.git(&["push", "-q", "-u", "origin", "main"]);
    a.git(&["checkout", "-q", "-b", "fix"]);
    a.write("fix.txt", "fix\n");
    a.save("Fix");
    a.git(&["push", "-q", "-u", "origin", "fix"]);
    run(&lab.path("."), &["clone", "-q", "server.git", "mara"]);
    (a, lab.open("mara"))
}

#[test]
fn renames_and_keeps_the_server_side() {
    let lab = Lab::new();
    let (a, _) = two(&lab);
    let back = branches::rename(&a.repo, "fix", "repair").unwrap();
    let now = find(&a, "repair").unwrap();
    assert_eq!((now.here, now.upstream.as_deref(), a.look().branches.len()), (true, Some("origin/fix"), 2));
    assert_eq!(branches::rename(&a.repo, "repair", "main").unwrap_err().message, "There is already a branch called main.");
    assert!(branches::rename(&a.repo, "repair", "a b").is_err());
    undo(&a, &back);
    assert_eq!(a.git(&["branch", "--show-current"]), "fix");
}

#[test]
fn deletes_here_and_on_the_server() {
    let lab = Lab::new();
    let (a, mara) = two(&lab);
    let stop = Stop::default();
    let there = || run(&lab.path("server.git"), &["branch", "--list", "--format=%(refname:short)"]);
    a.git(&["checkout", "-q", "main"]);
    let fix = find(&a, "fix").unwrap();
    assert_eq!((fix.server.as_deref(), fix.merged, fix.fresh), (Some("origin/fix"), false, 1));
    assert_eq!(find(&a, "main").unwrap().server, None, "the main branch stays");

    // only here, then back with all it knew
    let gone = branches::delete(&a.repo, &[doom(&a, "fix", false)], &stop, quiet).unwrap();
    assert_eq!((gone.names.as_slice(), there().as_str()), (["fix".to_string()].as_slice(), "fix\nmain"));
    undo(&a, &gone.undo);
    assert_eq!(find(&a, "fix").unwrap().upstream.as_deref(), Some("origin/fix"));

    // here and there, and back
    let gone = branches::delete(&a.repo, &[doom(&a, "fix", true)], &stop, quiet).unwrap();
    assert_eq!((gone.names.len(), there().as_str(), a.look().branches.len()), (2, "main", 1));
    undo(&a, &gone.undo);
    assert_eq!((there().as_str(), find(&a, "fix").unwrap().upstream.as_deref()), ("fix\nmain", Some("origin/fix")));

    // Mara pushed something you haven't seen
    mara.git(&["checkout", "-q", "fix"]);
    mara.write("more.txt", "more\n");
    mara.save("More");
    mara.git(&["push", "-q"]);
    let fault = branches::delete(&a.repo, &[doom(&a, "fix", true)], &stop, quiet).unwrap_err();
    assert_eq!((fault.kind, there().as_str()), (FaultKind::Stale, "fix\nmain"));
    assert!(find(&a, "fix").is_some(), "nothing is lost here either");

    // or deleted it herself
    mara.git(&["push", "-q", "origin", ":fix"]);
    let gone = branches::delete(&a.repo, &[doom(&a, "fix", true)], &stop, quiet).unwrap();
    assert!(gone.trouble.is_none() && a.look().branches.len() == 1);
    assert_eq!(a.git(&["for-each-ref", "refs/remotes/origin/fix"]), "");
    undo(&a, &gone.undo);
    assert_eq!(there(), "main", "what Mara deleted isn't yours to bring back");
}

#[test]
fn keeps_what_it_did_when_the_rest_fails() {
    let lab = Lab::new();
    let (a, _) = two(&lab);
    a.git(&["checkout", "-q", "main"]);
    a.git(&["branch", "old"]);
    assert!(find(&a, "old").unwrap().merged);
    let (old, mut fix) = (doom(&a, "old", true), doom(&a, "fix", true));
    fix.id = old.id;
    let gone = branches::delete(&a.repo, &[fix, old], &Stop::default(), quiet).unwrap();
    assert_eq!((gone.names.as_slice(), gone.trouble.unwrap().kind), (["old".to_string()].as_slice(), FaultKind::Stale));
    assert!(find(&a, "fix").is_some());
    undo(&a, &gone.undo);
    assert!(find(&a, "old").is_some());
}

#[test]
fn spares_a_server_branch_that_others_need() {
    let lab = Lab::new();
    let (a, _) = two(&lab);
    a.git(&["branch", "second", "origin/fix"]);
    a.git(&["branch", "--track", "from-main", "origin/main"]);
    for name in ["fix", "second", "from-main"] {
        assert_eq!(find(&a, name).unwrap().server, None, "{name}");
    }
}

#[test]
fn updates_branches_you_are_not_on() {
    let lab = Lab::new();
    let (a, mara) = two(&lab);
    let stop = Stop::default();
    mara.write("b.txt", "b\n");
    mara.save("Hers");
    mara.git(&["push", "-q"]);
    a.write("a.txt", "in the middle of something\n");

    let step = branches::pull(&a.repo, "main", &stop, quiet).unwrap().unwrap();
    let main = find(&a, "main").unwrap();
    assert_eq!((main.ahead, main.behind, main.here, a.changes().len()), (0, 0, false, 1));
    assert_eq!(a.git(&["log", "-1", "--format=%s", "main"]), "Hers");
    assert!(branches::pull(&a.repo, "main", &stop, quiet).unwrap().is_none());
    undo(&a, &step);
    assert_eq!((a.git(&["log", "-1", "--format=%s", "main"]).as_str(), find(&a, "main").unwrap().behind), ("First", 1));

    // commits on both sides need you to be there
    a.git(&["stash", "-q"]);
    a.git(&["checkout", "-q", "main"]);
    a.write("c.txt", "c\n");
    a.save("Yours");
    a.git(&["checkout", "-q", "fix"]);
    let before = a.git(&["rev-parse", "main"]);
    let fault = branches::pull(&a.repo, "main", &stop, quiet).unwrap_err();
    assert!(fault.message.contains("Switch to main"), "{fault:?}");
    assert_eq!(a.git(&["rev-parse", "main"]), before);
    assert_eq!(ops::push_branch(&a.repo, "main".into(), &stop, quiet).unwrap_err().kind, FaultKind::Behind);

    // a new one gets its place on the server
    a.git(&["branch", "idea"]);
    assert_eq!(ops::push_branch(&a.repo, "idea".into(), &stop, quiet).unwrap(), "origin/idea");
    assert_eq!(find(&a, "idea").unwrap().upstream.as_deref(), Some("origin/idea"));
    assert_eq!(a.git(&["branch", "--show-current"]), "fix");
}

#[test]
fn rebases_and_takes_it_back() {
    let lab = Lab::new();
    let (a, _) = two(&lab);
    a.git(&["checkout", "-q", "main"]);
    a.write("b.txt", "b\n");
    a.save("On main");
    a.git(&["checkout", "-q", "fix"]);
    a.write("fix.txt", "fix\nbetter\n");
    a.save("Better");
    let (old, log) = (a.git(&["rev-parse", "HEAD"]), || a.git(&["log", "--format=%s"]));

    a.write("a.txt", "one\ntwo\nthree\nfour\n");
    assert_eq!(branches::rebase(&a.repo, "main", false, false).unwrap_err().kind, FaultKind::LocalChanges);
    let (Joined::Done(made), Some(stash)) = branches::rebase(&a.repo, "main", false, true).unwrap() else { panic!() };
    assert_eq!((log().as_str(), a.changes().len()), ("Better\nFix\nOn main\nFirst", 0));
    // the server has older versions of these commits, and nothing else, so this isn't something to pull
    let here = a.look().branches[0].clone();
    assert_eq!((here.ahead, here.behind, here.rewritten), (3, 1, true));
    undo(&a, &Undo::All(vec![Undo::Move(made), Undo::Unstash(stash)]));
    assert_eq!((a.git(&["rev-parse", "HEAD"]), a.changes().len()), (old, 1));
    assert_eq!((a.look().branches[0].ahead, a.look().branches[0].behind), (1, 0));

    // nothing to do puts the changes back at once
    a.git(&["branch", "same"]);
    assert_eq!(branches::rebase(&a.repo, "same", false, true).unwrap(), (Joined::Nothing, None));
    assert_eq!((a.changes().len(), a.git(&["stash", "list"]).as_str()), (1, ""));
}

#[test]
fn knows_when_the_server_has_more_than_was_rebased() {
    let lab = Lab::new();
    let (a, mara) = two(&lab);
    a.git(&["checkout", "-q", "main"]);
    a.write("b.txt", "b\n");
    a.save("On main");
    a.git(&["checkout", "-q", "fix"]);
    branches::rebase(&a.repo, "main", false, false).unwrap();
    mara.git(&["checkout", "-q", "fix"]);
    mara.write("more.txt", "more\n");
    mara.save("More");
    mara.git(&["push", "-q"]);
    assert!(a.look().branches[0].rewritten);
    a.git(&["fetch", "-q"]);
    let here = a.look().branches[0].clone();
    assert_eq!((here.behind, here.rewritten), (2, false), "Mara's commit must not be replaced without a thought");
}

#[test]
fn knows_its_own_commits_after_a_rebase() {
    let lab = Lab::new();
    let (a, _) = two(&lab);
    // the branch was made in one go, so its log never saw the commit that the server is at
    a.git(&["checkout", "-q", "main"]);
    a.git(&["checkout", "-q", "-b", "side", "fix"]);
    a.write("fix.txt", "fix\nbetter\n");
    a.save("Better");
    a.git(&["branch", "-D", "fix"]);
    a.git(&["branch", "fix", "side"]);
    a.git(&["branch", "-u", "origin/fix", "fix"]);
    a.git(&["checkout", "-q", "main"]);
    a.git(&["branch", "-D", "side"]);
    a.write("b.txt", "b\n");
    a.save("On main");
    a.git(&["checkout", "-q", "fix"]);
    branches::rebase(&a.repo, "main", false, false).unwrap();
    let here = a.look().branches[0].clone();
    assert_eq!((here.ahead, here.behind, here.rewritten), (3, 1, true));
}

#[test]
fn undoes_a_rebase_that_needed_decisions() {
    let lab = Lab::new();
    let a = lab.empty("a");
    a.write("a.txt", "one\n");
    a.write("b.txt", "one\n");
    a.save("First");
    a.git(&["checkout", "-q", "-b", "fix"]);
    a.write("a.txt", "fix\n");
    a.save("Fix a");
    a.write("b.txt", "fix\n");
    a.save("Fix b");
    let old = a.git(&["rev-parse", "HEAD"]);
    a.git(&["checkout", "-q", "main"]);
    a.write("a.txt", "main\n");
    a.write("b.txt", "main\n");
    a.save("On main");
    a.git(&["checkout", "-q", "fix"]);
    for take in [Take::Theirs, Take::Ours] {
        assert_eq!(branches::rebase(&a.repo, "main", false, false).unwrap().0, Joined::Clash);
        let decide = || {
            let c = conflict::read(&a.repo).unwrap();
            assert_eq!((c.doing, c.ours.as_str(), c.theirs.as_str()), (Some(Doing::Rebase), "main", "fix"));
            let choices: Vec<_> = c.files.iter().map(|f| Choice { path: f.path.clone(), takes: vec![take; f.spots()], edits: Vec::new(), stamp: f.stamp() }).collect();
            conflict::finish(&a.repo, &choices).unwrap()
        };
        assert_eq!(decide(), Joined::Clash, "the second commit clashes, too");
        let Joined::Done(made) = decide() else { panic!() };
        assert_eq!(a.git(&["branch", "--show-current"]), "fix");
        assert_eq!(a.text("b.txt"), if take == Take::Theirs { "fix\n" } else { "main\n" });
        undo(&a, &Undo::Move(made));
        assert_eq!((a.git(&["rev-parse", "HEAD"]), a.git(&["branch", "--show-current"]).as_str()), (old.clone(), "fix"));
    }
    assert_eq!(branches::rebase(&a.repo, "main", false, false).unwrap().0, Joined::Clash);
    conflict::cancel(&a.repo).unwrap();
    assert_eq!((a.git(&["rev-parse", "HEAD"]), a.look().doing), (old, None));
}

#[test]
fn lists_old_branches_too() {
    let lab = Lab::new();
    let a = lab.empty("a");
    a.write("a.txt", "one\n");
    a.save("First");
    for i in 0..45 {
        a.git(&["checkout", "-q", "-b", &format!("b{i}"), "main"]);
        let date = format!("{} +0000", 1_700_000_000 + i * 1000);
        run_at(&a, &date, &["commit", "-q", "--allow-empty", "-m", &format!("Commit {i}")]);
    }
    let look = a.look();
    assert_eq!((look.branches.len(), look.hidden as usize), (46, look.branches.iter().filter(|b| b.hidden).count()));
    assert!(look.hidden > 0 && look.branches.last().unwrap().name == "b0");
}

fn run_at(b: &Bench, date: &str, args: &[&str]) {
    let ok = std::process::Command::new("git").current_dir(&b.repo.root).args(args).env("GIT_AUTHOR_DATE", date).env("GIT_COMMITTER_DATE", date).status().unwrap();
    assert!(ok.success());
}

#[test]
fn takes_what_a_fork_proposes() {
    let lab = Lab::new();
    let (a, mara) = two(&lab);
    // the server keeps it apart from the branches, as GitHub does
    mara.git(&["switch", "-q", "-c", "idea"]);
    mara.write("idea.txt", "one\n");
    mara.save("Idea");
    let propose = || mara.git(&["push", "-q", "-f", "origin", "idea:refs/pull/7/head"]);
    propose();
    let take = |name: &str| branches::take(&a.repo, "origin", "refs/pull/7/head", name, &Stop::default(), quiet);
    let on = || a.git(&["branch", "--show-current"]);
    let tip = |name: &str| a.git(&["log", "-1", "--format=%s", name]);

    let first = take("idea-7").unwrap();
    assert_eq!((first.name.as_str(), first.made, on().as_str(), tip("HEAD").as_str()), ("idea-7", true, "idea-7", "Idea"));
    assert_eq!(a.git(&["for-each-ref", "refs/pull"]), "");
    undo(&a, &first.undo.unwrap());
    assert_eq!(on(), "fix");

    // more came in: the branch follows, and undoing brings all of it back
    mara.write("idea.txt", "two\n");
    mara.save("Better idea");
    propose();
    let second = take("idea-7").unwrap();
    assert_eq!((second.made, on().as_str(), tip("HEAD").as_str()), (false, "idea-7", "Better idea"));
    undo(&a, &second.undo.unwrap());
    assert_eq!((on().as_str(), tip("idea-7").as_str()), ("fix", "Idea"));
    take("idea-7").unwrap();
    assert!(take("idea-7").unwrap().undo.is_none(), "already there");

    // it was rewritten, so yours stays the way it is
    a.git(&["switch", "-q", "fix"]);
    mara.git(&["commit", "-q", "--amend", "-m", "Another idea"]);
    propose();
    assert!(take("idea-7").unwrap_err().message.contains("went different ways"));
    assert_eq!((on().as_str(), tip("idea-7").as_str()), ("fix", "Better idea"));

    // names and places nobody should be able to slip in
    assert_eq!(take("--orphan").unwrap().name, "request-7");
    for (from, theirs) in [("--upload-pack=x", "refs/pull/7/head"), ("origin", "refs/heads/fix"), ("origin", "refs/pull/7/head:refs/heads/main"), ("origin", "refs/pull//head")] {
        assert!(branches::take(&a.repo, from, theirs, "x", &Stop::default(), quiet).is_err());
    }
}

#[test]
fn looks_at_what_a_fork_proposes() {
    let lab = Lab::new();
    let (a, mara) = two(&lab);
    let main = mara.git(&["rev-parse", "origin/main"]);
    mara.git(&["switch", "-q", "-c", "idea", "origin/main"]);
    mara.write("idea.txt", "one\n");
    mara.save("Idea");
    mara.git(&["push", "-q", "origin", "idea:refs/pull/7/head"]);
    let idea = mara.git(&["rev-parse", "idea"]);
    let peek = |theirs: &str, into: &str, base: &str| branches::peek(&a.repo, "origin", theirs, into, base, &Stop::default(), quiet).map(|(from, to)| (from.to_string(), to.to_string()));
    let mine = || (a.git(&["for-each-ref", "refs/heads", "refs/tags"]), a.git(&["branch", "--show-current"]), a.git(&["status", "--porcelain"]));
    let (before, wanted) = (mine(), (main.clone(), idea.clone()));

    assert_eq!(peek("refs/pull/7/head", "main", "").unwrap(), wanted);
    // main went on, which is no part of the proposal
    mara.git(&["switch", "-q", "--detach", "origin/main"]);
    mara.write("later.txt", "x\n");
    mara.save("Later");
    mara.git(&["push", "-q", "origin", "HEAD:main"]);
    assert_eq!(peek("refs/pull/7/head", "main", "").unwrap(), wanted);
    // once it is merged, what counts is where main was before
    let old = mara.git(&["rev-parse", "HEAD"]);
    mara.git(&["merge", "-q", "--no-edit", "idea"]);
    mara.git(&["push", "-q", "origin", "HEAD:main"]);
    assert_eq!(peek("refs/pull/7/head", "main", &old).unwrap(), wanted);
    // the branch it was for is gone
    assert_eq!(peek("refs/pull/7/head", "older", &main).unwrap(), wanted);
    assert!(peek("refs/pull/7/head", "older", "").is_err());
    assert!(peek("refs/pull/8/head", "main", &main).is_err());
    assert_eq!(mine(), before);
    for (theirs, into) in [("refs/pull/7/head", "main:refs/heads/main"), ("refs/pull/7/head", "-x"), ("refs/heads/main", "main")] {
        assert!(peek(theirs, into, &main).is_err());
    }
}

//! Cleaning up commits that nobody else has.

mod lab;

use gix::ObjectId;
use lab::{run, Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::conflict::{self, Choice, Take};
use merganser_engine::git::ops::{self, Joined, Undo};
use merganser_engine::git::repo::Doing;
use merganser_engine::git::tidy::{self, Step};
use merganser_engine::git::FaultKind;

/// A repository where each of these commits changes a file of its own.
fn row(lab: &Lab, names: &[&str]) -> (Bench, Vec<ObjectId>) {
    let b = lab.empty("a");
    let ids = names.iter().map(|n| {
        b.write(&format!("{n}.txt"), format!("{n}\n"));
        id(&b.save(n))
    });
    let ids = ids.collect();
    (b, ids)
}

fn id(hex: &str) -> ObjectId {
    ObjectId::from_hex(hex.as_bytes()).unwrap()
}

fn head(b: &Bench) -> ObjectId {
    b.look().head.id.unwrap()
}

fn step(ids: &[ObjectId], message: Option<&str>) -> Step {
    Step { ids: ids.to_vec(), message: message.map(Into::into) }
}

fn log(b: &Bench) -> Vec<String> {
    b.git(&["log", "--format=%s"]).lines().map(String::from).collect()
}

fn go(b: &Bench, steps: &[Step]) -> Joined {
    tidy::tidy(&b.repo, head(b), steps, false).unwrap().0
}

fn take_back(b: &Bench, how: Joined) {
    let Joined::Done(made) = how else { panic!("{how:?}") };
    ops::undo(&b.repo, &Undo::Move(made), &Stop::default()).unwrap();
}

#[test]
fn finds_what_no_server_has() {
    let lab = Lab::new();
    let (b, c) = row(&lab, &["one", "two", "three", "four"]);
    let found = |b: &Bench| {
        let all: Vec<_> = tidy::loose(&b.repo).unwrap().iter().map(|l| (l.id, l.shared)).collect();
        assert_eq!(b.look().loose, all.iter().map(|l| l.0).collect::<Vec<_>>(), "the quick answer is the same");
        all
    };
    assert_eq!(found(&b), [(c[3], false), (c[2], false), (c[1], false), (c[0], false)]);
    run(&lab.path("."), &["init", "-q", "--bare", "server.git"]);
    b.git(&["remote", "add", "origin", "../server.git"]);
    b.git(&["push", "-q", "origin", &format!("{}:refs/heads/main", c[1])]);
    b.git(&["branch", "other", &c[2].to_string()]);
    assert_eq!(found(&b), [(c[3], false), (c[2], true)]);
    // a merge ends it
    b.git(&["switch", "-q", "-c", "side", "HEAD~1"]);
    b.write("side.txt", "x\n");
    b.save("side");
    b.git(&["switch", "-q", "main"]);
    b.git(&["merge", "-q", "--no-edit", "side"]);
    assert_eq!(found(&b), []);
    b.write("after.txt", "x\n");
    let after = b.save("after");
    assert_eq!(found(&b), [(id(&after), false)]);
    b.git(&["push", "-q", "origin", "main"]);
    assert_eq!(found(&b), []);
    b.git(&["switch", "-q", "--detach"]);
    b.git(&["commit", "-q", "--allow-empty", "-m", "on no branch"]);
    assert_eq!(found(&b), []);
}

#[test]
fn rewords_and_squashes_without_touching_files() {
    let lab = Lab::new();
    let (b, c) = row(&lab, &["one", "two", "three", "four"]);
    // work in progress, staged and not
    b.write("one.txt", "mine\n");
    b.write("new.txt", "new\n");
    b.git(&["add", "new.txt"]);
    let before = (b.git(&["status", "--porcelain"]), b.git(&["rev-parse", "HEAD^{tree}"]));
    let author = b.git(&["log", "-1", "--format=%an %ae %ad", &c[1].to_string()]);
    let how = go(&b, &[step(&c[..1], None), step(&c[1..3], Some("Both\n\n# kept\n#12 too")), step(&c[3..], None)]);
    assert_eq!(log(&b), ["four", "Both", "one"]);
    assert_eq!(b.git(&["log", "-1", "--format=%B", "HEAD~1"]).trim(), "Both\n\n# kept\n#12 too");
    assert_eq!(b.git(&["log", "-1", "--format=%an %ae %ad", "HEAD~1"]), author);
    assert_eq!(b.git(&["show", "--format=", "--name-only", "HEAD~1"]), "three.txt\ntwo.txt");
    assert_eq!(b.git(&["rev-parse", "HEAD~2"]), c[0].to_string(), "what is the same stays the same");
    assert_eq!((b.git(&["status", "--porcelain"]), b.git(&["rev-parse", "HEAD^{tree}"])), before);
    take_back(&b, how);
    assert_eq!((head(&b), b.git(&["status", "--porcelain"])), (c[3], before.0));
    // all of it, down to the very first commit
    go(&b, &[step(&c, Some("Everything"))]);
    assert_eq!((log(&b), b.git(&["rev-parse", "HEAD^{tree}"])), (vec!["Everything".to_string()], before.1));
}

#[test]
fn reorders_and_drops() {
    let lab = Lab::new();
    let (b, c) = row(&lab, &["one", "two", "three", "four"]);
    let how = go(&b, &[step(&c[..1], None), step(&[c[3], c[1]], Some("# Four, then two")), step(&c[2..3], None)]);
    assert_eq!(b.git(&["log", "--format=%B"]).lines().filter(|l| !l.is_empty()).collect::<Vec<_>>(), ["three", "# Four, then two", "one"]);
    assert_eq!(b.git(&["show", "--format=", "--name-only", "HEAD~1"]), "four.txt\ntwo.txt");
    assert_eq!((b.git(&["status", "--porcelain"]).as_str(), b.look().head.branch.as_deref()), ("", Some("main")));
    take_back(&b, how);
    assert_eq!(head(&b), c[3]);
    // only the newest ones
    let how = go(&b, &[step(&c[..1], None), step(&c[1..2], None)]);
    assert_eq!((head(&b), b.repo.root.join("four.txt").exists(), b.look().head.branch.as_deref()), (c[1], false, Some("main")));
    take_back(&b, how);
    assert_eq!((head(&b), b.text("four.txt").as_str()), (c[3], "four\n"));
    // the first commit of all can move and go, too
    let how = go(&b, &[step(&c[2..3], None), step(&c[1..2], Some("Two"))]);
    assert_eq!(log(&b), ["Two", "three"]);
    assert!(!b.repo.root.join("one.txt").exists() && !b.repo.root.join("four.txt").exists());
    take_back(&b, how);
    assert_eq!((head(&b), b.text("one.txt").as_str()), (c[3], "one\n"));
}

#[test]
fn waits_with_changes_in_the_way() {
    let lab = Lab::new();
    let (b, c) = row(&lab, &["one", "two", "three"]);
    b.write("one.txt", "mine\n");
    let steps = [step(&c[..1], None), step(&c[2..], None), step(&c[1..2], None)];
    assert_eq!(tidy::tidy(&b.repo, c[2], &steps, false).unwrap_err().kind, FaultKind::LocalChanges);
    assert_eq!((head(&b), b.look().doing), (c[2], None));
    let (Joined::Done(made), Some(stash)) = tidy::tidy(&b.repo, c[2], &steps, true).unwrap() else { panic!() };
    assert_eq!(log(&b), ["two", "three", "one"]);
    ops::undo(&b.repo, &Undo::All(vec![Undo::Move(made), Undo::Unstash(stash)]), &Stop::default()).unwrap();
    assert_eq!((head(&b), b.text("one.txt").as_str()), (c[2], "mine\n"));
    // a new file in the way of a dropped and re-added one doesn't leave a rebase lying around
    b.git(&["checkout", "-q", "one.txt"]);
    b.git(&["rm", "-q", "two.txt"]);
    let gone = id(&b.save("without two"));
    b.write("two.txt", "not in git\n");
    let steps = [step(&[c[0]], None), step(&[c[2]], None), step(&[c[1]], None), step(&[gone], None)];
    assert!(tidy::tidy(&b.repo, gone, &steps, false).is_err());
    assert_eq!((head(&b), b.look().doing, b.text("two.txt").as_str()), (gone, None, "not in git\n"));
}

#[test]
fn refuses_what_makes_no_sense() {
    let lab = Lab::new();
    let (b, c) = row(&lab, &["one", "two"]);
    let says = |steps: &[Step]| tidy::tidy(&b.repo, c[1], steps, false).unwrap_err();
    assert_eq!(says(&[]).message, "At least one of these commits has to stay.");
    assert_eq!(says(&[step(&c, Some(" \n"))]).message, "Every commit needs a message.");
    assert_eq!(says(&[step(&c, None), step(&c[..1], None)]).kind, FaultKind::Stale);
    assert_eq!(says(&[step(&[ObjectId::null(gix::hash::Kind::Sha1)], None)]).kind, FaultKind::Stale);
    assert_eq!(tidy::tidy(&b.repo, c[0], &[step(&c, None)], false).unwrap_err().kind, FaultKind::Stale);
    assert_eq!(go(&b, &[step(&c[..1], None), step(&c[1..], None)]), Joined::Nothing);
    assert_eq!(head(&b), c[1]);
}

/// Three commits that all change the same line.
fn clashing(lab: &Lab) -> (Bench, Vec<ObjectId>) {
    let b = lab.empty("a");
    let ids = ["base", "one", "two", "three"].iter().map(|n| {
        b.write("a.txt", format!("{n}\n"));
        b.git(&["add", "."]);
        b.git(&["commit", "-q", "--cleanup=verbatim", "-m", &format!("{n}\n\n# about {n}")]);
        id(&b.git(&["rev-parse", "HEAD"]))
    });
    let ids = ids.collect();
    (b, ids)
}

/// Decides everything the same way until it is done.
fn settle(b: &Bench, take: Take) -> Joined {
    for _ in 0..9 {
        let c = conflict::read(&b.repo).unwrap();
        assert_eq!((c.doing, c.theirs.as_str()), (Some(Doing::CleanUp), "this commit"));
        let choices: Vec<_> = c.files.iter().map(|f| Choice { path: f.path.clone(), takes: vec![take; f.spots()], edits: Vec::new(), stamp: f.stamp() }).collect();
        match conflict::finish(&b.repo, &choices).unwrap() {
            Joined::Clash => {}
            how => return how,
        }
    }
    panic!("it never ends")
}

#[test]
fn stops_for_decisions_and_goes_on() {
    let lab = Lab::new();
    let (b, c) = clashing(&lab);
    let messages = |b: &Bench| b.git(&["log", "--reverse", "--format=%B"]).lines().filter(|l| !l.is_empty()).collect::<Vec<_>>().join("|");
    for (take, steps, says) in [
        (Take::Theirs, vec![step(&c[..1], None), step(&c[2..3], None), step(&c[1..2], Some("New one\n\n# note")), step(&c[3..], None)], "base|# about base|two|# about two|New one|# note|three|# about three"),
        // each of these has nothing left in it, and is still there
        (Take::Ours, vec![step(&c[..1], None), step(&c[2..3], None), step(&c[1..2], None), step(&c[3..], None)], "base|# about base|two|# about two|one|# about one|three|# about three"),
        (Take::Theirs, vec![step(&c[..1], None), step(&[c[3], c[1]], Some("Squashed\n\n# note")), step(&c[2..3], None)], "base|# about base|Squashed|# note|two|# about two"),
        (Take::Ours, vec![step(&c[..1], None), step(&[c[3], c[1]], Some("Squashed\n\n# note")), step(&c[2..3], None)], "base|# about base|Squashed|# note|two|# about two"),
        (Take::Both, vec![step(&c[..1], None), step(&[c[3], c[1], c[2]], None)], "base|# about base|three|# about three"),
    ] {
        assert_eq!(go(&b, &steps), Joined::Clash);
        assert_eq!(b.look().doing, Some(Doing::CleanUp));
        let how = settle(&b, take);
        assert_eq!(messages(&b), says);
        assert_eq!((b.look().doing, b.look().head.branch.as_deref(), b.git(&["status", "--porcelain"]).as_str()), (None, Some("main"), ""));
        take_back(&b, how);
        assert_eq!((head(&b), b.text("a.txt").as_str()), (c[3], "three\n"));
    }
    // or never mind
    assert_eq!(go(&b, &[step(&c[..1], None), step(&c[3..], None)]), Joined::Clash);
    conflict::cancel(&b.repo).unwrap();
    assert_eq!((head(&b), b.look().doing), (c[3], None));
}

#[test]
#[cfg(unix)]
fn signs_again_what_was_signed() {
    let lab = Lab::new();
    let (b, c) = row(&lab, &["one", "two", "three"]);
    let key = lab.path("key");
    assert!(std::process::Command::new("ssh-keygen").args(["-q", "-t", "ed25519", "-N", "", "-C", "", "-f"]).arg(&key).status().unwrap().success());
    for (name, value) in [("gpg.format", "ssh".into()), ("user.signingkey", format!("{}.pub", key.display())), ("commit.gpgsign", "true".into())] {
        b.git(&["config", name, &value]);
    }
    let signed = |b: &Bench| b.rows().iter().map(|r| r.signed.is_some()).collect::<Vec<_>>();
    take_back(&b, go(&b, &[step(&c[..1], None), step(&c[1..2], Some("Two")), step(&c[2..], None)]).tap(|| assert_eq!(signed(&b), [true, true, false])));
    go(&b, &[step(&c[..1], None), step(&c[2..], None), step(&c[1..2], Some("Two"))]);
    assert_eq!(signed(&b), [true, true, false]);
}

trait TapIt: Sized {
    fn tap(self, look: impl FnOnce()) -> Self {
        look();
        self
    }
}
impl TapIt for Joined {}

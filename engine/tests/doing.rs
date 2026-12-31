//! Changing repositories. Whatever the app does is checked with git itself.

mod lab;

use lab::{run, try_run, Lab, NOW};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::commit::{self, commit, Pick};
use merganser_engine::git::ops::{self, Joined, Undo};
use merganser_engine::git::repo::{Doing, Repo};
use merganser_engine::git::{branches, conflict, stashes, status, FaultKind};

fn quiet(_: f64) {}

#[test]
fn commits_only_what_is_ticked() {
    let lab = Lab::new();
    let b = lab.sample();
    let (curve, notes) = (b.text("src/chart/curve.ts"), b.text("notes.txt"));
    // leave out the import (line 0) and the last pair
    let made = commit(&b.repo, &[b.pick("src/chart/curve.ts", &[0]), b.pick("src/alerts/sounds.ts", &[])], "Draw gusts\n\nWith a body.\n# kept\n", false).unwrap();
    assert_eq!(b.git(&["rev-parse", "HEAD"]), made.id.to_string());
    assert_eq!(b.git(&["show", "--format=%B", "--name-only", "HEAD"]), "Draw gusts\n\nWith a body.\n# kept\n\n\nsrc/alerts/sounds.ts\nsrc/chart/curve.ts");
    assert!(!b.git(&["show", "HEAD:src/chart/curve.ts"]).contains("import { drawGusts }"));
    assert!(b.git(&["show", "HEAD:src/chart/curve.ts"]).contains("drawGusts(ctx, path, wind)"));
    // files on disk are untouched and only the rest is left
    assert_eq!((b.text("src/chart/curve.ts"), b.text("notes.txt")), (curve, notes));
    assert_eq!(b.changes(), ["New notes.txt +3 -0", "Edited src/chart/curve.ts +1 -0", "New src/chart/gusts.ts +10 -0"]);
    assert_eq!(b.git(&["diff", "--cached", "--name-only"]), "");
    assert_eq!(b.git(&["fsck", "--no-dangling"]), "");
    assert!(std::fs::read_dir(&b.repo.git_dir).unwrap().flatten().all(|f| !f.file_name().to_string_lossy().starts_with("merganser")));

    // and back again, with the same ticks as before
    ops::undo(&b.repo, &Undo::Commit(made), &Stop::default()).unwrap();
    let s = status::read(&b.repo).unwrap();
    let ticks: Vec<_> = s.changes.iter().map(|c| (c.sum.path.as_str(), c.staged, c.left_out.clone())).collect();
    assert_eq!(ticks, [("notes.txt", false, vec![]), ("src/alerts/sounds.ts", true, vec![]), ("src/chart/curve.ts", true, vec![0]), ("src/chart/gusts.ts", false, vec![])]);
    assert_eq!(ops::undo(&b.repo, &Undo::Commit(made), &Stop::default()).unwrap_err().kind, FaultKind::Stale);
}

#[test]
fn leaves_other_staged_files_staged() {
    let lab = Lab::new();
    let b = lab.sample();
    b.git(&["add", "notes.txt"]);
    commit(&b.repo, &[b.pick("src/alerts/sounds.ts", &[])], "Louder", false).unwrap();
    assert_eq!(b.git(&["show", "--format=", "--name-only", "HEAD"]), "src/alerts/sounds.ts");
    assert_eq!(b.git(&["diff", "--cached", "--name-only"]), "notes.txt");
}

#[test]
fn commits_every_kind_of_change() {
    let lab = Lab::new();
    let b = lab.empty("a");
    for (path, text) in [
        ("gone.txt", "1\n2\n"),
        ("ķēde un vējš.txt", "a\n"),
        ("old name.txt", "same\nsame\nsame\nsame\n"),
        ("untrack.txt", "x\n"),
        ("-dash.txt", "x\n"),
        ("*.txt", "star\n"),
        ("now a folder", "x\n"),
        ("crlf.txt", "a\r\nb\r\n"),
    ] {
        b.write(path, text);
    }
    b.save("one");
    for gone in ["gone.txt", "now a folder"] {
        std::fs::remove_file(b.repo.root.join(gone)).unwrap();
    }
    b.write("now a folder/inside.txt", "x\n");
    b.write("ķēde un vējš.txt", "a\nb");
    b.git(&["mv", "old name.txt", "new name.txt"]);
    b.git(&["rm", "-q", "--cached", "untrack.txt"]);
    b.write("-dash.txt", "y\n");
    b.write("*.txt", "star star\n");
    b.write("crlf.txt", "a\r\nB\r\n");
    b.write("run.sh", "#!/bin/sh\n");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(b.repo.root.join("run.sh"), std::fs::Permissions::from_mode(0o755)).unwrap();
        std::os::unix::fs::symlink("run.sh", b.repo.root.join("link")).unwrap();
    }
    let all = status::read(&b.repo).unwrap();
    // one at a time, so that every kind has to work alone
    for c in &all.changes {
        let made = commit(&b.repo, &[b.pick(&c.sum.path, &[])], &format!("Only {}", c.sum.path), false).unwrap_or_else(|f| panic!("{}: {f:?}", c.sum.path));
        let files = b.git(&["-c", "core.quotePath=false", "show", "--format=", "--name-only", "--no-renames", &made.id.to_string()]);
        let mut want: Vec<&str> = c.sum.old_path.iter().map(|p| p.as_str()).chain([c.sum.path.as_str()]).collect();
        want.sort_unstable();
        assert_eq!(files.lines().collect::<Vec<_>>(), want);
    }
    assert_eq!(b.changes(), ["New untrack.txt +1 -0"], "still on disk, as asked, but no longer tracked");
    assert_eq!(b.git(&["ls-files", "-s", "run.sh"]).split(' ').next(), Some("100755"));
    assert_eq!(b.git(&["ls-files", "-s", "link"]).split(' ').next(), Some("120000"));
    assert_eq!(b.git(&["fsck", "--no-dangling"]), "");
}

#[test]
fn single_lines_keep_their_line_ends() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.git(&["config", "core.autocrlf", "input"]);
    b.write("f.txt", "a\nb\nc\n");
    b.save("one");
    b.write("f.txt", "a\r\nB\r\nc\r\nd\r\n");
    b.write("new.txt", "1\r\n2\r\n3\r\n");
    // of f: -b +B +d, take only +d; of the new file take lines 1 and 3
    commit(&b.repo, &[b.pick("f.txt", &[0, 1]), b.pick("new.txt", &[1])], "Some", false).unwrap();
    assert_eq!(b.git(&["show", "HEAD:f.txt"]), "a\nb\nc\nd");
    assert_eq!(b.git(&["show", "HEAD:new.txt"]), "1\n3");
    assert_eq!(b.changes(), ["Edited f.txt +1 -1", "Edited new.txt +1 -0"]);
}

#[test]
fn first_commit_and_back() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "one\ntwo\n");
    b.write("b.txt", "x\n");
    let made = commit(&b.repo, &[b.pick("a.txt", &[1])], "First", false).unwrap();
    assert_eq!((made.before, b.git(&["show", "HEAD:a.txt"]).as_str(), b.git(&["ls-files"]).as_str()), (None, "one", "a.txt"));
    ops::undo(&b.repo, &Undo::Commit(made), &Stop::default()).unwrap();
    assert_eq!(b.look().head.id, None);
    assert_eq!(b.changes(), ["New a.txt +2 -0 *", "New b.txt +1 -0"]);
}

#[test]
fn refuses_what_it_has_not_seen() {
    let lab = Lab::new();
    let b = lab.sample();
    let pick = b.pick("src/alerts/sounds.ts", &[0]);
    b.write("src/alerts/sounds.ts", "all new\n");
    assert_eq!(commit(&b.repo, &[pick], "x", false).unwrap_err().kind, FaultKind::Stale);
    let gone = Pick { path: "nowhere.txt".into(), left_out: vec![], stamp: 0 };
    assert_eq!(commit(&b.repo, &[gone], "x", false).unwrap_err().kind, FaultKind::Stale);
    assert!(commit(&b.repo, &[], "x", false).is_err());
    assert!(commit(&b.repo, &[b.pick("notes.txt", &[])], "  \n", false).unwrap_err().detail.contains("empty commit message"));
    assert_eq!(b.changes().len(), 4);
}

#[cfg(unix)]
#[test]
fn hooks_have_their_say() {
    use std::os::unix::fs::PermissionsExt;
    let lab = Lab::new();
    let b = lab.sample();
    let hook = |name: &str, text: &str| {
        let file = b.repo.git_dir.join("hooks").join(name);
        std::fs::write(&file, text).unwrap();
        std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o755)).unwrap();
    };
    hook("pre-commit", "#!/bin/sh\necho 'Lint: two problems'\nexit 1\n");
    let f = commit(&b.repo, &[b.pick("notes.txt", &[])], "x", false).unwrap_err();
    assert_eq!((f.message.as_str(), f.detail.as_str()), ("A check in this repository stopped the commit.", "Lint: two problems"));
    assert_eq!(f.kind, FaultKind::Check);
    assert!(commit::start_of_message(&b.repo).unwrap().checks);
    // when you say so, nobody asks it
    let made = commit(&b.repo, &[b.pick("notes.txt", &[])], "Anyway", true).unwrap();
    assert_eq!(b.git(&["log", "-1", "--format=%s"]), "Anyway");
    assert_eq!(commit::amend(&b.repo, made.id, &[], "Again", false).unwrap_err().kind, FaultKind::Check);
    commit::amend(&b.repo, made.id, &[], "Again", true).unwrap();
    b.write("notes.txt", "more\n");
    // this one can't be skipped, so nothing offers that
    hook("prepare-commit-msg", "#!/bin/sh\necho 'No'\nexit 1\n");
    assert_eq!(commit(&b.repo, &[b.pick("notes.txt", &[])], "x", true).unwrap_err().kind, FaultKind::Other);
    std::fs::remove_file(b.repo.git_dir.join("hooks/prepare-commit-msg")).unwrap();
    // a hook sees exactly what goes in, and may add to it
    hook("pre-commit", "#!/bin/sh\ngit diff --cached --name-only > .git/seen\necho tidy >> notes.txt\ngit add notes.txt\n");
    commit(&b.repo, &[b.pick("notes.txt", &[])], "x", false).unwrap();
    assert_eq!(b.text(".git/seen"), "notes.txt\n");
    assert!(b.git(&["show", "HEAD:notes.txt"]).ends_with("tidy"));
    assert_eq!(b.changes().len(), 3);
}

#[cfg(unix)]
#[test]
fn finds_checks_in_another_folder() {
    use std::os::unix::fs::PermissionsExt;
    let lab = Lab::new();
    let b = lab.sample();
    let checks = || commit::start_of_message(&b.repo).unwrap().checks;
    assert!(!checks());
    b.git(&["config", "core.hooksPath", ".checks"]);
    b.write(".checks/pre-commit", "#!/bin/sh\necho 'Lint: two problems'\nexit 1\n");
    let file = b.repo.root.join(".checks/pre-commit");
    std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o644)).unwrap();
    // git leaves out what may not run
    assert!(!checks());
    std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o755)).unwrap();
    assert!(checks());
    assert_eq!(commit(&b.repo, &[b.pick("notes.txt", &[])], "x", false).unwrap_err().kind, FaultKind::Check);
}

#[test]
fn reads_the_template() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let read = || commit::start_of_message(&b.repo).unwrap();
    let nothing = commit::Start { template: String::new(), guide: String::new(), checks: false };
    assert_eq!(read(), nothing);
    b.git(&["config", "commit.template", ".github/message"]);
    assert_eq!(read(), nothing, "it isn't there");
    b.write(".github/message", "# Say why, not what.\n[area] \n\n# Which ticket?\n\nTicket:\n#\n");
    assert_eq!((read().template.as_str(), read().guide.as_str()), ("[area]\n\nTicket:", "Say why, not what.\nWhich ticket?"));
    b.git(&["config", "core.commentChar", ";"]);
    b.write(".github/message", "; Short\n#12 \n");
    assert_eq!((read().template.as_str(), read().guide.as_str()), ("#12", "Short"));
}

#[test]
fn finds_what_you_wrote_before() {
    let lab = Lab::new();
    let b = lab.empty("a");
    assert!(commit::your_messages(&b.repo).unwrap().is_empty());
    b.git(&["config", "user.email", "Me@example.com"]);
    for (i, (text, who)) in [("One", "me@example.com"), ("Theirs", "bo@example.com"), ("Two\n\nMore\n\nCo-authored-by: Bo <bo@example.com>", "me@example.com"), ("One", "me@example.com"), ("Revert \"One\"", "me@example.com")].iter().enumerate() {
        b.write("a.txt", &i.to_string());
        b.git(&["add", "."]);
        b.git(&["commit", "-q", "--date", &format!("@{} +0000", 1_700_000_000 + i), "--author", &format!("A <{who}>"), "-m", text]);
    }
    assert_eq!(commit::your_messages(&b.repo).unwrap(), ["One", "Two\n\nMore"]);
}

#[test]
fn asks_who_you_are() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "x\n");
    b.git(&["config", "user.name", ""]);
    b.git(&["config", "user.email", ""]);
    assert_eq!(commit(&b.repo, &[b.pick("a.txt", &[])], "x", false).unwrap_err().kind, FaultKind::NoIdentity);
    ops::set_identity(Some(&b.repo.root), "Ann", "ann@example.com", false).unwrap();
    commit(&b.repo, &[b.pick("a.txt", &[])], "x", false).unwrap();
    assert_eq!(b.git(&["log", "--format=%an %ae"]), "Ann ann@example.com");
}

#[test]
fn switches_and_comes_back() {
    let lab = Lab::new();
    let b = lab.sample();
    let before = b.changes();
    // main has a different curve.ts? No: only sounds and notes travel, so make a file that clashes
    b.write("src/alerts/schedule.ts", "mine\n");
    let f = ops::switch(&b.repo, "main", false, false).unwrap_err();
    assert_eq!((f.kind, f.message.as_str()), (FaultKind::LocalChanges, "Your changes to src/alerts/schedule.ts are in the way. Commit or stash them first."));
    let undo = ops::switch(&b.repo, "main", false, true).unwrap();
    assert_eq!((b.git(&["branch", "--show-current"]).as_str(), b.changes().len()), ("main", 0));
    ops::undo(&b.repo, &undo, &Stop::default()).unwrap();
    assert_eq!((b.git(&["branch", "--show-current"]).as_str(), b.changes().len()), ("storm-alerts", 5));
    assert_eq!(b.git(&["stash", "list"]), "");
    b.git(&["checkout", "-q", "src/alerts/schedule.ts"]);
    assert_eq!(b.changes(), before);
    // changes that fit come along
    ops::switch(&b.repo, "main", false, false).unwrap();
    assert_eq!(b.changes(), before);
}

#[test]
fn a_branch_from_the_server() {
    let lab = Lab::new();
    lab.sample();
    run(&lab.path("."), &["clone", "-q", "tidewatch-server.git", "copy"]);
    let b = lab.open("copy");
    ops::switch(&b.repo, "origin/offline-tables", true, false).unwrap();
    let s = b.look();
    assert_eq!((s.head.branch.as_deref(), s.branches[0].upstream.as_deref()), (Some("offline-tables"), Some("origin/offline-tables")));
    // merging one that is only on the server
    ops::switch(&b.repo, "main", false, false).unwrap();
    let Joined::Done(made) = ops::merge(&b.repo, "origin/offline-tables", true).unwrap() else { panic!() };
    assert_eq!(b.git(&["log", "-1", "--format=%s"]), "Merge remote-tracking branch 'origin/offline-tables'");
    ops::undo(&b.repo, &Undo::Move(made), &Stop::default()).unwrap();
    assert_eq!(b.look().branches[0].ahead, 0);
}

#[test]
fn makes_and_deletes_branches() {
    let lab = Lab::new();
    let b = lab.sample();
    let undo = ops::new_branch(&b.repo, "tide-sounds", None).unwrap();
    assert_eq!(b.git(&["branch", "--show-current"]), "tide-sounds");
    assert_eq!(b.changes().len(), 4, "uncommitted work comes along");
    ops::undo(&b.repo, &undo, &Stop::default()).unwrap();
    let id = b.git(&["rev-parse", "tide-sounds"]);
    let undo = branches::delete_here(&b.repo, "tide-sounds").unwrap();
    assert_eq!(b.git(&["branch", "--list", "tide-sounds"]), "");
    ops::undo(&b.repo, &undo, &Stop::default()).unwrap();
    assert_eq!(b.git(&["rev-parse", "tide-sounds"]), id);
    assert_eq!(ops::new_branch(&b.repo, "main", None).unwrap_err().message, "There is already a branch called main.");
    for bad in ["", "-x", "a b", "a..b", "@{-1}"] {
        assert!(ops::new_branch(&b.repo, bad, None).is_err(), "{bad}");
    }
    assert_eq!(ops::new_branch(&b.repo, "from-release", Some("v2.4")).unwrap_err().kind, FaultKind::LocalChanges);
    ops::stash(&b.repo, "x").unwrap();
    ops::new_branch(&b.repo, "from-release", Some("v2.4")).unwrap();
    assert_eq!(b.git(&["log", "-1", "--format=%s"]), "Release 2.4");
}

#[test]
fn merges_and_takes_it_back() {
    let lab = Lab::new();
    let b = lab.sample();
    let before = b.git(&["rev-parse", "HEAD"]);
    let Joined::Done(made) = ops::merge(&b.repo, "offline-tables", false).unwrap() else { panic!("should merge") };
    assert_eq!(b.git(&["log", "-1", "--format=%s"]), "Merge branch 'offline-tables' into storm-alerts");
    assert_eq!(ops::merge(&b.repo, "offline-tables", false).unwrap(), Joined::Nothing);
    ops::undo(&b.repo, &Undo::Move(made), &Stop::default()).unwrap();
    assert_eq!((b.git(&["rev-parse", "HEAD"]), b.changes().len()), (before, 4), "uncommitted work survives");
    // main can simply move forward to a branch that is ahead of it
    b.git(&["stash", "-u", "-q"]);
    b.git(&["switch", "-q", "-c", "behind", "storm-alerts~2"]);
    assert!(matches!(ops::merge(&b.repo, "storm-alerts", false).unwrap(), Joined::Done(_)));
    assert_eq!(b.git(&["rev-parse", "HEAD"]), b.git(&["rev-parse", "storm-alerts"]));
    assert_eq!(ops::merge(&b.repo, "no-such-branch", false).unwrap_err().kind, FaultKind::Other);
}

#[test]
fn merges_with_a_commit_that_says_so() {
    let lab = Lab::new();
    let b = lab.sample();
    b.git(&["stash", "-u", "-q"]);
    b.git(&["switch", "-q", "-c", "behind", "storm-alerts~2"]);
    let before = b.git(&["rev-parse", "HEAD"]);
    let Joined::Done(made) = ops::merge_apart(&b.repo, "storm-alerts", false).unwrap() else { panic!() };
    assert_eq!(b.git(&["log", "-1", "--format=%P"]), format!("{before} {}", b.git(&["rev-parse", "storm-alerts"])));
    assert_eq!(b.git(&["log", "-1", "--format=%s"]), "Merge branch 'storm-alerts' into behind");
    assert_eq!(ops::merge_apart(&b.repo, "storm-alerts", false).unwrap(), Joined::Nothing);
    ops::undo(&b.repo, &Undo::Move(made), &Stop::default()).unwrap();
    assert_eq!(b.git(&["rev-parse", "HEAD"]), before);
}

#[test]
fn merges_as_one_commit() {
    let lab = Lab::new();
    let b = lab.sample();
    let before = b.git(&["rev-parse", "HEAD"]);
    let words = ops::squash_words(&b.repo, "offline-tables", false).unwrap();
    assert_eq!(words.len().to_string(), b.git(&["rev-list", "--count", "--no-merges", "HEAD..offline-tables"]));
    assert_eq!(words.last().unwrap(), &b.git(&["log", "-1", "--format=%B", "offline-tables"]).trim());
    let Joined::Done(made) = ops::squash(&b.repo, "offline-tables", false, "Offline tables\n\n- one\n# two").unwrap() else { panic!() };
    assert_eq!(b.git(&["log", "-1", "--format=%P %an %B"]).trim(), format!("{before} {} Offline tables\n\n- one\n# two", b.git(&["config", "user.name"])));
    assert_eq!(b.changes().len(), 4, "uncommitted work stays");
    let squashed = b.git(&["rev-parse", "HEAD^{tree}"]);
    // all of it is here, though git doesn't know
    assert_eq!(ops::squash(&b.repo, "offline-tables", false, "Again").unwrap(), Joined::Nothing);
    ops::undo(&b.repo, &Undo::Move(made), &Stop::default()).unwrap();
    assert_eq!((b.git(&["rev-parse", "HEAD"]), b.changes().len()), (before, 4));
    // the files are those that a merge makes
    ops::merge(&b.repo, "offline-tables", false).unwrap();
    assert_eq!(b.git(&["rev-parse", "HEAD^{tree}"]), squashed);
    assert_eq!(ops::squash(&b.repo, "offline-tables", false, "x").unwrap(), Joined::Nothing);
    assert_eq!(ops::squash(&b.repo, "no-such-branch", false, "x").unwrap_err().kind, FaultKind::Other);
    b.git(&["checkout", "-q", "--orphan", "alone"]);
    b.git(&["commit", "-q", "--allow-empty", "-m", "Alone"]);
    assert!(ops::squash(&b.repo, "main", false, "x").unwrap_err().message.contains("no commit in common"));
    assert!(!b.repo.git_dir.join("merganser-squash").exists());
}

#[test]
fn settles_a_merge_as_one_commit() {
    let lab = Lab::new();
    let b = lab.sample();
    let (before, note) = (b.git(&["rev-parse", "HEAD"]), b.repo.git_dir.join("merganser-squash"));
    assert_eq!(ops::squash(&b.repo, "main", false, "All of main").unwrap(), Joined::Clash);
    let clash = conflict::read(&b.repo).unwrap();
    assert_eq!((clash.doing, clash.ours.as_str(), clash.theirs.as_str()), (Some(Doing::Squash), "storm-alerts", "main"));
    let path = clash.files.iter().find(|f| f.spots() > 0).unwrap().path.clone();
    let said = conflict::said(&b.repo, &path, 0, true).unwrap().unwrap();
    assert_ne!(said.summary, "All of main", "whoever wrote it on the branch");
    conflict::cancel(&b.repo).unwrap();
    assert_eq!((b.git(&["rev-parse", "HEAD"]), b.changes().len(), note.exists()), (before.clone(), 4, false));

    ops::squash(&b.repo, "main", false, "All of main").unwrap();
    let choices: Vec<_> = conflict::read(&b.repo).unwrap().files.iter().map(|f| conflict::Choice { path: f.path.clone(), takes: vec![conflict::Take::Theirs; f.spots()], edits: vec![], stamp: f.stamp() }).collect();
    let Joined::Done(made) = conflict::finish(&b.repo, &choices).unwrap() else { panic!() };
    assert_eq!(b.git(&["log", "-1", "--format=%P %s"]), format!("{before} All of main"));
    assert!(!note.exists());
    ops::undo(&b.repo, &Undo::Move(made), &Stop::default()).unwrap();
    assert_eq!(b.git(&["rev-parse", "HEAD"]), before);

    // a real cherry-pick is still called that, whatever was left behind
    std::fs::write(&note, format!("{before} {before} main\n")).unwrap();
    assert_eq!(ops::cherry_pick(&b.repo, &[b.git(&["rev-parse", "main"])]).unwrap(), Joined::Clash);
    assert_eq!(conflict::read(&b.repo).unwrap().doing, Some(Doing::CherryPick));
}

#[test]
fn decides_a_conflict() {
    use conflict::Take::*;
    let lab = Lab::new();
    let b = lab.sample();
    assert_eq!(ops::merge(&b.repo, "main", false).unwrap(), Joined::Clash);
    let c = conflict::read(&b.repo).unwrap();
    assert_eq!((c.doing, c.ours.as_str(), c.theirs.as_str(), c.files.len()), (Some(Doing::Merge), "storm-alerts", "main", 1));
    let f = &c.files[0];
    assert_eq!((f.path.as_str(), f.spots()), ("src/alerts/schedule.ts", 2));
    let shown = f.shown();
    let text = |lines: &[merganser_engine::git::diff::Line]| lines.iter().map(|l| l.text.clone()).collect::<Vec<_>>();
    let spots: Vec<_> = shown.iter().filter(|p| p[0].is_empty()).map(|p| (text(&p[1]), text(&p[2]))).collect();
    assert_eq!(spots[0], (vec!["  const LEAD_MINUTES = 40;".to_string()], vec!["  const LEAD_MINUTES = settings.lead ?? 30;".to_string()]));
    assert_eq!(spots[1], (vec!["      sound: SOUNDS.storm,".to_string()], vec!["      unit: settings.depthUnit,".to_string()]));

    // who wrote each side
    let said = |spot, theirs| conflict::said(&b.repo, "src/alerts/schedule.ts", spot, theirs).unwrap().unwrap();
    assert_eq!((said(0, false).summary.as_str(), said(0, false).time), ("Warn crews 40 minutes before the tide turns", NOW - 12 * 60));
    assert_eq!((said(1, true).summary.as_str(), said(1, true).who.as_str()), ("Show harbour depth in metres or feet", "Tomas Reyes"));

    // nothing else may happen meanwhile
    assert_eq!(ops::switch(&b.repo, "main", false, false).unwrap_err().kind, FaultKind::Unfinished);
    assert_eq!(commit(&b.repo, &[b.pick("notes.txt", &[])], "x", false).unwrap_err().kind, FaultKind::Unfinished);

    let choice = |takes: &[conflict::Take]| conflict::Choice { path: f.path.clone(), takes: takes.to_vec(), edits: Vec::new(), stamp: f.stamp() };
    assert!(conflict::finish(&b.repo, &[]).is_err());
    assert!(conflict::finish(&b.repo, &[choice(&[Theirs])]).is_err(), "one decision is missing");
    let Joined::Done(made) = conflict::finish(&b.repo, &[choice(&[Theirs, Both])]).unwrap() else { panic!("should finish") };
    let text = b.text("src/alerts/schedule.ts");
    assert!(text.contains("settings.lead ?? 30;\n") && !text.contains("= 40;") && text.contains("      sound: SOUNDS.storm,\n      unit: settings.depthUnit,\n") && text.contains("import { SOUNDS }"));
    assert_eq!(b.git(&["show", "HEAD:src/alerts/schedule.ts"]) + "\n", text);
    assert_eq!(b.git(&["log", "-1", "--format=%B"]), "Merge branch 'main' into storm-alerts", "no list of conflicts left in the message");
    assert_eq!((b.changes().len(), b.look().doing), (4, None));
    ops::undo(&b.repo, &Undo::Move(made), &Stop::default()).unwrap();
    assert_eq!(b.changes().len(), 4);
}

#[test]
fn takes_lines_written_by_hand() {
    use conflict::{Choice, Edit, Take::*};
    let lab = Lab::new();
    let b = lab.sample();
    let path = "src/alerts/schedule.ts";
    assert_eq!(ops::merge(&b.repo, "main", false).unwrap(), Joined::Clash);
    let c = conflict::read(&b.repo).unwrap();
    let f = &c.files[0];
    let plain = conflict::plain(&b.repo, path, f.stamp()).unwrap();
    assert_eq!(conflict::plain(&b.repo, path, f.stamp() ^ 1).unwrap_err().kind, FaultKind::Stale);
    assert_eq!(plain[1][1], ["  const LEAD_MINUTES = 40;"]);
    let edit = |piece, from, to, line: &str| Edit { piece, from, to, lines: vec![line.into()] };
    let choice = |edits| Choice { path: path.into(), takes: vec![Theirs, Both], edits, stamp: f.stamp() };
    assert!(conflict::finish(&b.repo, &[choice(vec![edit(99, 0, 0, "x")])]).is_err());
    assert!(b.text(path).contains("<<<<<<<"), "nothing is written when something doesn't fit");
    let Joined::Done(_) = conflict::finish(&b.repo, &[choice(vec![edit(0, 0, 1, "// first"), edit(1, 0, 0, "  const LEAD_MINUTES = settings.lead ?? 40;")])]).unwrap() else { panic!("should finish") };
    let text = b.text(path);
    assert!(text.starts_with("// first\n") && text.contains("settings.lead ?? 40;\n") && !text.contains("30;") && text.contains("sound: SOUNDS.storm,\n      unit: settings.depthUnit,\n"), "{text}");
    assert_eq!(b.git(&["show", &format!("HEAD:{path}")]) + "\n", text);
}

#[test]
fn cancels_a_conflict() {
    let lab = Lab::new();
    let b = lab.sample();
    let before = (b.git(&["rev-parse", "HEAD"]), b.changes(), b.text("src/alerts/schedule.ts"));
    assert_eq!(ops::merge(&b.repo, "main", false).unwrap(), Joined::Clash);
    conflict::cancel(&b.repo).unwrap();
    assert_eq!((b.git(&["rev-parse", "HEAD"]), b.changes(), b.text("src/alerts/schedule.ts")), before);
    assert!(conflict::cancel(&b.repo).is_err());
}

#[test]
fn respects_what_was_fixed_elsewhere() {
    let lab = Lab::new();
    let b = lab.sample();
    ops::merge(&b.repo, "main", false).unwrap();
    let left = b.text("src/alerts/schedule.ts");
    // one spot fixed in an editor
    let from = left.find("<<<<<<<").unwrap();
    let to = left.find(">>>>>>> main\n").unwrap() + ">>>>>>> main\n".len();
    b.write("src/alerts/schedule.ts", format!("{}  const LEAD_MINUTES = 99;\n{}", &left[..from], &left[to..]));
    let c = conflict::read(&b.repo).unwrap();
    assert_eq!(c.files[0].spots(), 1);
    let choice = conflict::Choice { path: c.files[0].path.clone(), takes: vec![conflict::Take::Ours], edits: Vec::new(), stamp: c.files[0].stamp() };
    // then all of it
    b.write("src/alerts/schedule.ts", "by hand\n");
    let c = conflict::read(&b.repo).unwrap();
    assert_eq!((c.files[0].kind, c.files[0].spots()), (conflict::ClashKind::Settled, 0));
    assert!(matches!(conflict::finish(&b.repo, &[choice]).unwrap(), Joined::Done(_)));
    assert_eq!(b.git(&["show", "HEAD:src/alerts/schedule.ts"]), "by hand");
}

#[test]
fn whole_files_in_conflict() {
    use conflict::{Choice, ClashKind, Take};
    let lab = Lab::new();
    let setup = |name: &str| {
        let b = lab.empty(name);
        b.write("pic.png", "\0\0one");
        b.write("they drop.txt", "a\n");
        b.write("we drop.txt", "a\n");
        b.save("one");
        b.git(&["switch", "-q", "-c", "other"]);
        b.write("pic.png", "\0\0theirs");
        std::fs::remove_file(b.repo.root.join("they drop.txt")).unwrap();
        b.write("we drop.txt", "theirs\n");
        b.write("both add.txt", "theirs\nsame\n");
        b.save("theirs");
        b.git(&["switch", "-q", "main"]);
        b.write("pic.png", "\0\0ours");
        b.write("they drop.txt", "ours\n");
        std::fs::remove_file(b.repo.root.join("we drop.txt")).unwrap();
        b.write("both add.txt", "ours\nsame\n");
        b.save("ours");
        assert_eq!(ops::merge(&b.repo, "other", false).unwrap(), Joined::Clash);
        b
    };
    for take in [Take::Ours, Take::Theirs] {
        let b = setup(&format!("{take:?}"));
        let c = conflict::read(&b.repo).unwrap();
        let kinds: Vec<_> = c.files.iter().map(|f| (f.path.as_str(), f.kind)).collect();
        assert_eq!(kinds, [("both add.txt", ClashKind::Lines), ("pic.png", ClashKind::Whole), ("they drop.txt", ClashKind::TheyDeleted), ("we drop.txt", ClashKind::WeDeleted)]);
        let choices: Vec<_> = c.files.iter().map(|f| Choice { path: f.path.clone(), takes: vec![take; f.spots()], edits: Vec::new(), stamp: f.stamp() }).collect();
        assert!(matches!(conflict::finish(&b.repo, &choices).unwrap(), Joined::Done(_)));
        let side = if take == Take::Ours { "HEAD^1" } else { "HEAD^2" };
        for path in ["both add.txt", "pic.png", "they drop.txt", "we drop.txt"] {
            let (now, then) = (try_run(&b.repo.root, &["rev-parse", &format!("HEAD:{path}")]), try_run(&b.repo.root, &["rev-parse", &format!("{side}:{path}")]));
            assert!(now == then || !now.0 && !then.0, "{path} after taking {take:?}");
            assert_eq!(b.repo.root.join(path).exists(), now.0);
        }
        assert_eq!(b.changes(), [] as [&str; 0]);
    }
}

#[test]
fn copies_and_reverts() {
    let lab = Lab::new();
    let b = lab.sample();
    let id = |rev: &str| b.git(&["rev-parse", rev]);
    let Joined::Done(made) = ops::cherry_pick(&b.repo, &[id("offline-tables")]).unwrap_or(Joined::Clash) else {
        // that commit builds on others, so git asks; cancel and take one that stands alone
        conflict::cancel(&b.repo).unwrap();
        let Joined::Done(made) = ops::cherry_pick(&b.repo, &[id("offline-tables~1")]).unwrap() else { panic!() };
        assert_eq!(b.git(&["log", "-1", "--format=%s, %an"]), "Download tide tables on first launch, Priya Nair");
        ops::undo(&b.repo, &Undo::Move(made), &Stop::default()).unwrap();
        // again on top of itself there's nothing left to do
        ops::cherry_pick(&b.repo, &[id("offline-tables~1")]).unwrap();
        assert_eq!(ops::cherry_pick(&b.repo, &[id("offline-tables~1")]).unwrap(), Joined::Nothing);
        assert_eq!(b.look().doing, None);
        let Joined::Done(_) = ops::revert(&b.repo, &[id("HEAD")], false).unwrap() else { panic!() };
        assert_eq!(b.git(&["log", "-1", "--format=%s"]), "Revert \"Download tide tables on first launch\"");
        // undoing a merge
        ops::merge(&b.repo, "offline-tables", false).unwrap();
        assert!(matches!(ops::revert(&b.repo, &[id("HEAD")], true).unwrap(), Joined::Done(_)));
        assert_eq!(b.changes().len(), 4);
        return;
    };
    panic!("expected a conflict first, not {made:?}");
}

#[test]
fn stashes_and_brings_back() {
    let lab = Lab::new();
    let b = lab.sample();
    let before = b.changes();
    let id = ops::stash(&b.repo, "Gust warnings").unwrap().unwrap();
    assert_eq!(b.changes(), [] as [&str; 0]);
    assert_eq!(b.look().stashes[0].raw, "On storm-alerts: Gust warnings");
    assert_eq!(ops::stash(&b.repo, "Nothing").unwrap(), None);
    ops::undo(&b.repo, &Undo::Unstash(id), &Stop::default()).unwrap();
    assert_eq!(b.changes(), before);
    // a stash that no longer fits is left alone
    let id = ops::stash(&b.repo, "Gust warnings").unwrap().unwrap();
    b.write("src/alerts/sounds.ts", "something else\n");
    b.save("Other sounds");
    let f = stashes::bring_back(&b.repo, id, false).unwrap_err();
    assert_eq!(f.message, "The stash no longer fits here, because src/alerts/sounds.ts has changed since.");
    assert_eq!((b.changes().len(), b.look().stashes.len()), (0, 1));
    stashes::branch(&b.repo, id, "gust-warnings").unwrap();
    assert_eq!((b.git(&["branch", "--show-current"]).as_str(), b.changes().len()), ("gust-warnings", 4));
}

#[test]
fn talks_to_the_server() {
    let lab = Lab::new();
    let b = lab.sample();
    let stop = Stop::default();
    assert_eq!(ops::push(&b.repo, &stop, quiet).unwrap(), "origin/storm-alerts");
    assert_eq!(b.look().branches[0].ahead, 0);
    // a new branch gets its place on the server
    ops::new_branch(&b.repo, "tide-sounds", None).unwrap();
    ops::push(&b.repo, &stop, quiet).unwrap();
    assert_eq!(b.look().branches[0].upstream.as_deref(), Some("origin/tide-sounds"));
    ops::switch(&b.repo, "storm-alerts", false, false).unwrap();

    // someone else pushes
    run(&lab.path("."), &["clone", "-q", "-b", "storm-alerts", "tidewatch-server.git", "mara"]);
    let mara = lab.open("mara");
    mara.write("mara.txt", "hello\n");
    mara.save("From Mara");
    ops::push(&mara.repo, &stop, quiet).unwrap();
    assert_eq!(b.look().branches[0].behind, 0);
    ops::fetch(&b.repo, &stop, quiet).unwrap();
    assert_eq!(b.look().branches[0].behind, 1);
    commit(&b.repo, &[b.pick("notes.txt", &[])], "Notes", false).unwrap();
    assert_eq!(ops::push(&b.repo, &stop, quiet).unwrap_err().kind, FaultKind::Behind);
    let Joined::Done(made) = ops::pull(&b.repo, &stop, quiet).unwrap() else { panic!() };
    assert_eq!((b.text("mara.txt").as_str(), b.look().branches[0].ahead, b.look().branches[0].behind), ("hello\n", 2, 0));
    assert_eq!(b.git(&["rev-list", "--parents", "-1", "HEAD"]).split(' ').count(), 3, "a merge");
    ops::undo(&b.repo, &Undo::Move(made), &Stop::default()).unwrap();
    assert_eq!(b.look().branches[0].behind, 1);
    ops::pull(&b.repo, &stop, quiet).unwrap();
    ops::push(&b.repo, &stop, quiet).unwrap();
    assert_eq!(ops::pull(&b.repo, &stop, quiet).unwrap(), Joined::Nothing);

    // pulling can clash, too
    mara.git(&["pull", "-q"]);
    mara.write("notes.txt", "Mara's\n");
    mara.save("Hers");
    ops::push(&mara.repo, &stop, quiet).unwrap();
    b.write("notes.txt", "yours\n");
    commit(&b.repo, &[b.pick("notes.txt", &[])], "Yours", false).unwrap();
    assert_eq!(ops::pull(&b.repo, &stop, quiet).unwrap(), Joined::Clash);
    let c = conflict::read(&b.repo).unwrap();
    assert_eq!((c.theirs.as_str(), c.files[0].path.as_str()), ("storm-alerts", "notes.txt"));
    conflict::cancel(&b.repo).unwrap();

    std::fs::remove_dir_all(lab.path("tidewatch-server.git")).unwrap();
    assert!(ops::fetch(&b.repo, &stop, quiet).is_err());
}

#[test]
fn amends_the_last_commit() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "one\n");
    b.git(&["add", "-A"]);
    b.git(&["commit", "-q", "-m", "First", "--author=Mara <mara@example.com>"]);
    let first = b.look().head.id.unwrap();
    b.write("a.txt", "one\ntwo\nthree\n");
    b.write("other.txt", "x\n");
    b.git(&["add", "other.txt"]);

    // the message alone: whatever is staged or changed stays as it is, and the author, too
    let made = commit::amend(&b.repo, first, &[], "Better\n\n# with more to say", false).unwrap();
    assert_eq!(made.before, Some(first));
    assert_eq!(b.git(&["log", "--format=%an %B"]), "Mara Better\n\n# with more to say");
    assert_eq!(commit::message(&b.repo, made.id).unwrap(), "Better\n\n# with more to say");
    assert_eq!(b.changes(), ["Edited a.txt +2 -0", "New other.txt +1 -0 *"]);

    // with one line more in it
    let more = commit::amend(&b.repo, made.id, &[b.pick("a.txt", &[1])], "Better", false).unwrap();
    assert_eq!((b.git(&["show", "HEAD:a.txt"]).as_str(), b.git(&["rev-list", "--count", "HEAD"]).as_str()), ("one\ntwo", "1"));
    assert_eq!(b.changes(), ["Edited a.txt +1 -0", "New other.txt +1 -0 *"]);
    ops::undo(&b.repo, &Undo::Commit(more), &Stop::default()).unwrap();
    assert_eq!((b.look().head.id, b.text("a.txt").as_str()), (Some(made.id), "one\ntwo\nthree\n"));

    // only the commit you saw
    assert_eq!(commit::amend(&b.repo, first, &[], "Late", false).unwrap_err().kind, FaultKind::Stale);
}

#[test]
fn notices_a_quick_edit_of_the_same_length() {
    // git only looks at whole seconds and the size, unless the file is as new as the index
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "one\n");
    b.save("First");
    b.write("a.txt", "two\n");
    let pick = b.pick("a.txt", &[]);
    std::thread::sleep(std::time::Duration::from_millis(1100));
    commit(&b.repo, &[pick], "Second", false).unwrap();
    assert_eq!(b.git(&["show", "HEAD:a.txt"]), "two");
}

#[test]
fn amends_empty_commits_and_merges() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "one\n");
    b.save("First");
    b.write("a.txt", "two\n");
    b.save("Second");
    b.write("a.txt", "one\n");
    let head = || b.look().head.id.unwrap();
    let second = head();
    let fault = commit::amend(&b.repo, second, &[b.pick("a.txt", &[])], "Second", false).unwrap_err();
    assert!(fault.message.contains("leave nothing"), "{fault:?}");
    assert_eq!((head(), b.changes().len()), (second, 1));
    b.git(&["checkout", "-q", "a.txt"]);
    b.git(&["commit", "-q", "--allow-empty", "-m", "Empty"]);
    commit::amend(&b.repo, head(), &[], "Still empty", false).unwrap();
    b.git(&["checkout", "-q", "-b", "side", "HEAD~1"]);
    b.write("b.txt", "b\n");
    b.save("Side");
    b.git(&["merge", "-q", "--no-edit", "main"]);
    commit::amend(&b.repo, head(), &[], "Joined", false).unwrap();
    assert_eq!(b.git(&["log", "-1", "--format=%s %P"]).split(' ').count(), 3, "still a merge");
}

#[test]
fn replaces_only_what_you_saw_on_the_server() {
    let lab = Lab::new();
    let b = lab.sample();
    let stop = Stop::default();
    let here = || b.look().branches[0].clone();
    let there = || run(&lab.path("tidewatch-server.git"), &["rev-parse", "storm-alerts"]);
    ops::push(&b.repo, &stop, quiet).unwrap();
    let old = here().id;
    // twice, because only the first version is on the server
    commit::amend(&b.repo, old, &[], "Once", false).unwrap();
    commit::amend(&b.repo, here().id, &[], "Twice", false).unwrap();
    assert_eq!((here().ahead, here().behind, here().rewritten), (1, 1, true));
    let lost = ops::lost(&b.repo).unwrap();
    assert_eq!((lost.tip, lost.count, lost.some.len()), (old, 1, 1));
    assert_eq!(ops::push_over(&b.repo, lost.tip, &stop, quiet).unwrap(), "origin/storm-alerts");
    assert_eq!((there(), here().ahead, here().behind, here().rewritten), (here().id.to_string(), 0, 0, false));

    // Mara builds on it while you amend again
    run(&lab.path("."), &["clone", "-q", "-b", "storm-alerts", "tidewatch-server.git", "mara"]);
    let mara = lab.open("mara");
    mara.write("mara.txt", "hello\n");
    let hers = mara.save("From Mara");
    ops::push(&mara.repo, &stop, quiet).unwrap();
    commit::amend(&b.repo, here().id, &[], "Again", false).unwrap();
    let lost = ops::lost(&b.repo).unwrap();
    assert_eq!(ops::push_over(&b.repo, lost.tip, &stop, quiet).unwrap_err().kind, FaultKind::Stale);
    // not even after a fetch in between, because that isn't what you agreed to
    ops::fetch(&b.repo, &stop, quiet).unwrap();
    assert_eq!(ops::push_over(&b.repo, lost.tip, &stop, quiet).unwrap_err().kind, FaultKind::Stale);
    assert_eq!(there(), hers);
    // her commit isn't yours to replace without a thought
    assert_eq!((here().behind, here().rewritten), (2, false));
    let lost = ops::lost(&b.repo).unwrap();
    assert_eq!((lost.count, lost.some[0][0].as_str()), (2, "From Mara"));

    // a server that says no
    run(&lab.path("tidewatch-server.git"), &["config", "receive.denyNonFastForwards", "true"]);
    let fault = ops::push_over(&b.repo, lost.tip, &stop, quiet).unwrap_err();
    assert!(fault.message.contains("doesn't let you"), "{fault:?}");
    assert_eq!(there(), hers);
}

#[test]
fn an_undone_pull_is_not_a_rewrite() {
    let lab = Lab::new();
    let b = lab.sample();
    let stop = Stop::default();
    ops::push(&b.repo, &stop, quiet).unwrap();
    run(&lab.path("."), &["clone", "-q", "-b", "storm-alerts", "tidewatch-server.git", "mara"]);
    let mara = lab.open("mara");
    mara.write("mara.txt", "hello\n");
    mara.save("From Mara");
    ops::push(&mara.repo, &stop, quiet).unwrap();
    let Joined::Done(made) = ops::pull(&b.repo, &stop, quiet).unwrap() else { panic!() };
    ops::undo(&b.repo, &Undo::Move(made), &Stop::default()).unwrap();
    commit(&b.repo, &[b.pick("notes.txt", &[])], "Notes", false).unwrap();
    let here = b.look().branches[0].clone();
    assert_eq!((here.ahead, here.behind, here.rewritten), (1, 1, false));
}

#[test]
fn rebases_when_git_is_set_to() {
    use conflict::{Choice, Take};
    let lab = Lab::new();
    let b = lab.sample();
    let stop = Stop::default();
    ops::push(&b.repo, &stop, quiet).unwrap();
    run(&lab.path("."), &["clone", "-q", "-b", "storm-alerts", "tidewatch-server.git", "mara"]);
    let mara = lab.open("mara");
    mara.write("notes.txt", "Mara's\n");
    mara.save("Hers");
    ops::push(&mara.repo, &stop, quiet).unwrap();
    b.git(&["config", "pull.rebase", "true"]);
    commit(&b.repo, &[b.pick("notes.txt", &[])], "Yours", false).unwrap();
    b.git(&["stash", "-q", "-u"]);
    assert_eq!(ops::pull(&b.repo, &stop, quiet).unwrap(), Joined::Clash);
    let c = conflict::read(&b.repo).unwrap();
    assert_eq!((c.doing, c.theirs.as_str()), (Some(Doing::Rebase), "storm-alerts"));
    assert_eq!(conflict::said(&b.repo, "notes.txt", 0, true).unwrap().unwrap().summary, "Yours");
    let choice = Choice { path: "notes.txt".into(), takes: vec![Take::Both], edits: Vec::new(), stamp: c.files[0].stamp() };
    assert!(matches!(conflict::finish(&b.repo, &[choice]).unwrap(), Joined::Done(_)));
    assert_eq!((b.look().doing, b.look().branches[0].ahead, b.look().branches[0].behind), (None, 1, 0));
    assert!(b.text("notes.txt").starts_with("Mara's\nask Mara"));
}

#[test]
fn clones_with_progress_and_cleans_up() {
    let lab = Lab::new();
    lab.sample();
    let server = format!("file://{}", lab.path("tidewatch-server.git").display());
    let mut steps = Vec::new();
    let to = ops::clone(&server, &lab.path("new/place"), false, &Stop::default(), |p| steps.push(p)).unwrap();
    assert_eq!(to.file_name().unwrap(), "tidewatch-server");
    assert_eq!(Repo::open(&to).unwrap().snapshot(99).unwrap().branches.len(), 4);
    assert!(!steps.is_empty() && steps.windows(2).all(|w| w[0] <= w[1]), "{steps:?}");
    assert!(ops::clone(&server, &lab.path("new/place"), false, &Stop::default(), quiet).unwrap_err().message.contains("already something"));
    let bad = format!("file://{}", lab.path("nothing.git").display());
    let f = ops::clone(&bad, &lab.path("new"), false, &Stop::default(), quiet).unwrap_err();
    assert_eq!(f.message, "There's no repository at that address, or you aren't allowed to see it.");
    assert!(!lab.path("new/nothing").exists());
    let stop = Stop::default();
    stop.stop();
    assert_eq!(ops::clone(&server, &lab.path("stopped"), false, &stop, quiet).unwrap_err().kind, FaultKind::Stopped);
    assert!(!lab.path("stopped/tidewatch-server").exists());
}

#[test]
fn throws_changes_away_and_gets_them_back() {
    let lab = Lab::new();
    let b = lab.sample();
    b.git(&["mv", "README.md", "READ.md"]);
    std::fs::remove_file(b.repo.root.join("package.json")).unwrap();
    b.git(&["stash", "push", "-q", "-m", "older", "src/alerts/sounds.ts"]);
    b.write("src/alerts/sounds.ts", "x\n");
    let on_disk = |path: &str| std::fs::read_to_string(b.repo.root.join(path)).ok();
    let watched = ["README.md", "READ.md", "package.json", "notes.txt", "src/chart/curve.ts", "src/chart/gusts.ts", "src/alerts/sounds.ts"];
    let before = watched.map(on_disk);
    let s = status::read(&b.repo).unwrap();
    let paths: Vec<String> = s.changes.iter().filter(|c| c.sum.path != "src/alerts/sounds.ts").flat_map(|c| c.sum.old_path.iter().chain([&c.sum.path]).cloned().collect::<Vec<_>>()).collect();
    let undo = ops::discard(&b.repo, &paths).unwrap().unwrap();
    assert_eq!(b.changes(), ["Edited src/alerts/sounds.ts +1 -10"]);
    assert_eq!((on_disk("README.md").is_some(), on_disk("notes.txt")), (true, None));
    assert_eq!(b.git(&["stash", "list", "--format=%s"]), "On storm-alerts: older", "nothing of ours is left on the list");
    ops::undo(&b.repo, &undo, &Stop::default()).unwrap();
    assert_eq!(watched.map(on_disk), before);

    let empty = lab.empty("empty");
    empty.write("a.txt", "x\n");
    assert!(ops::discard(&empty.repo, &["a.txt".into()]).unwrap_err().message.starts_with("This works from the first commit on."));
    assert_eq!(empty.text("a.txt"), "x\n");
}

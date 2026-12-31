//! Several folders for one repository.

mod lab;

use std::path::Path;

use lab::{run, Bench, Lab};
use merganser_engine::git::branches::{self, Doomed};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::repo::Repo;
use merganser_engine::git::diff::{ChangeKind, LineKind};
use merganser_engine::git::trees::{add, at_work, at_work_when, between, bring, elsewhere, list, remove, review, review_file, stake, tidy, Start};
use merganser_engine::git::{ops, status, FaultKind};

fn open(path: &str) -> Bench {
    Bench { repo: Repo::open(Path::new(path)).unwrap() }
}

#[test]
fn opens_branches_next_to_each_other() {
    let lab = Lab::new();
    let b = lab.sample();
    b.git(&["stash", "-u", "-q"]);
    let one = add(&b.repo, Start::Branch("offline-tables"), "../tidewatch-offline").unwrap();
    let new = add(&b.repo, Start::New("idea"), lab.path("deep/er/idea").to_str().unwrap()).unwrap();
    let all = list(&b.repo).unwrap();
    assert_eq!(all.iter().map(|t| (t.branch.as_deref().unwrap(), t.main, t.here, t.gone)).collect::<Vec<_>>(), [("storm-alerts", true, true, false), ("idea", false, false, false), ("offline-tables", false, false, false)]);
    assert_eq!(all[2].path, one);
    assert_eq!(elsewhere(&b.repo)["offline-tables"], one);
    let look = b.look();
    let find = |n: &str| look.branches.iter().find(|x| x.name == n).unwrap().elsewhere.clone();
    assert_eq!((find("offline-tables"), find("storm-alerts"), find("main")), (Some(one.clone()), None, None));

    // from there, it looks the same
    let there = open(&new);
    assert_eq!(elsewhere(&there.repo).len(), 2);
    assert_eq!(elsewhere(&there.repo)["storm-alerts"], b.repo.root.to_str().unwrap());
    assert!(list(&there.repo).unwrap()[1].here);
    let before = b.repo.pulse();
    there.git(&["switch", "-q", "--detach"]);
    assert_ne!(b.repo.pulse(), before);

    // a branch can only be in one of them
    let id = look.branches.iter().find(|x| x.name == "offline-tables").unwrap().id;
    for fault in [
        ops::switch(&b.repo, "offline-tables", false, false).unwrap_err(),
        add(&b.repo, Start::Branch("offline-tables"), "../x").unwrap_err(),
        branches::delete(&b.repo, &[Doomed { name: "offline-tables".into(), id, local: true, server: Some("origin/offline-tables".into()) }], &Stop::default(), |_| {}).unwrap_err(),
    ] {
        assert_eq!(fault.message, format!("offline-tables is open in another folder, {one}."));
    }
    assert!(b.look().branches.iter().any(|x| x.name == "offline-tables"));

    // and not everywhere
    let said = |start, path: &str| add(&b.repo, start, path).unwrap_err().message;
    assert!(said(Start::New("x"), "inside").contains("outside this one"));
    assert!(said(Start::New("x"), ".").contains("outside this one"));
    assert!(said(Start::New("x"), "../tidewatch-offline").contains("already is something"));
    assert!(said(Start::New("a b"), "../x").contains("can't use that name"));
    assert!(!b.look().branches.iter().any(|x| x.name == "x"));
}

#[test]
fn loses_nothing_without_a_word() {
    let lab = Lab::new();
    let b = lab.sample();
    let path = add(&b.repo, Start::Branch("offline-tables"), "../other").unwrap();
    let there = open(&path);
    there.write("notes.txt", "mine");
    assert_eq!(stake(&b.repo, &path).unwrap().changed, ["notes.txt"]);
    assert_eq!(remove(&b.repo, &path, false, false).unwrap_err().kind, FaultKind::LocalChanges);
    let stash = remove(&b.repo, &path, true, false).unwrap().unwrap();
    assert!(!Path::new(&path).exists());
    let kept = b.look().stashes;
    assert_eq!((kept[0].id, kept[0].name().as_str()), (stash, "From the folder other"));

    // commits on no branch
    let path = add(&b.repo, Start::Branch("offline-tables"), "../other").unwrap();
    let there = open(&path);
    there.git(&["switch", "-q", "--detach"]);
    there.write("more.txt", "more");
    there.save("Loose");
    assert_eq!(stake(&b.repo, &path).unwrap().loose, 1);
    assert!(remove(&b.repo, &path, true, false).unwrap_err().message.contains("on no branch"));
    there.git(&["switch", "-q", "-c", "kept"]);

    // one that isn't finished, and one that is locked
    there.git(&["bisect", "start"]);
    assert_eq!(remove(&b.repo, &path, true, false).unwrap_err().kind, FaultKind::Unfinished);
    there.git(&["bisect", "reset"]);
    b.git(&["worktree", "lock", "--reason", "on a stick", &path]);
    let fault = remove(&b.repo, &path, true, true).unwrap_err();
    assert!(fault.message.contains("locked") && fault.detail == "on a stick");
    b.git(&["worktree", "unlock", &path]);
    there.write("more.txt", "thrown away");
    assert_eq!(remove(&b.repo, &path, false, true).unwrap(), None);
    assert!(remove(&b.repo, &path, false, true).unwrap_err().kind == FaultKind::Stale);
    assert!(remove(&b.repo, b.repo.root.to_str().unwrap(), false, true).is_err());
}

#[test]
fn forgets_folders_that_are_gone() {
    let lab = Lab::new();
    let b = lab.sample();
    let path = add(&b.repo, Start::Remote("origin/offline-tables"), "../other").unwrap_or_else(|_| add(&b.repo, Start::Branch("offline-tables"), "../other").unwrap());
    std::fs::remove_dir_all(&path).unwrap();
    assert!(list(&b.repo).unwrap()[1].gone);
    remove(&b.repo, &path, false, false).unwrap();
    assert_eq!(list(&b.repo).unwrap().len(), 1);
    assert!(elsewhere(&b.repo).is_empty());
}

#[test]
fn keeps_commits_of_submodules() {
    let lab = Lab::new();
    let (b, part) = (lab.empty("a"), lab.empty("part"));
    part.write("x", "x");
    part.save("x");
    b.git(&["-c", "protocol.file.allow=always", "submodule", "add", "-q", part.repo.root.to_str().unwrap(), "part"]);
    b.save("With a part");
    let path = add(&b.repo, Start::New("side"), "../side").unwrap();
    assert!(!stake(&b.repo, &path).unwrap().nested);
    run(Path::new(&path), &["-c", "protocol.file.allow=always", "submodule", "--quiet", "update", "--init"]);
    assert!(stake(&b.repo, &path).unwrap().nested);
    assert!(remove(&b.repo, &path, true, false).unwrap_err().message.contains("submodules"));
    remove(&b.repo, &path, false, true).unwrap();
    assert!(!Path::new(&path).exists() && b.repo.root.join("part/x").exists());
}

#[test]
fn finds_ways() {
    let way = |a: &str, b: &str| between(Path::new(a), Path::new(b)).to_str().unwrap().to_string();
    assert_eq!((way("/srv/shop", "/srv/shop-fix").as_str(), way("/a/b", "/a/b/c").as_str(), way("/a", "/x/y").as_str()), ("../shop-fix", "c", "../x/y"));
    assert_eq!(tidy(Path::new("/srv/shop/../x/./y")).to_str(), Some("/srv/x/y"));
}

#[test]
fn sees_what_goes_on_in_other_folders() {
    let lab = Lab::new();
    let b = lab.sample();
    assert_eq!(at_work(&b.repo).unwrap(), []);
    b.git(&["stash", "-u", "-q"]);
    // inside this one, where Claude puts them
    let path = b.repo.root.join(".claude/worktrees/fix").to_str().unwrap().replace('\\', "/");
    b.git(&["worktree", "add", "-q", "-b", "claude/fix", &path]);
    let there = open(&path);
    let since = b.look().head.id;
    let quiet = at_work(&b.repo).unwrap();
    assert_eq!(quiet.iter().map(|w| (w.tree.here, w.changed, w.commits, w.same)).collect::<Vec<_>>(), [(false, 0, 0, true), (true, 0, 0, true)]);
    // it is no change here, and what is new next to it still is
    assert_eq!((status::count(&b.repo).unwrap(), status::read(&b.repo).unwrap().changes.len()), (0, 0));
    b.write(".claude/settings.json", "{}\n");
    assert_eq!((status::names(&b.repo).unwrap(), status::read(&b.repo).unwrap().changes.len()), (vec![".claude/".to_string()], 1));
    std::fs::remove_file(b.repo.root.join(".claude/settings.json")).unwrap();

    there.write("deep/new.txt", "one\ntwo\n");
    there.save("First step");
    there.write("deep/new.txt", "one\n2\n");
    there.write("deep/other.txt", "x\n");
    std::fs::remove_file(there.repo.root.join("package.json")).unwrap();
    there.git(&["mv", "README.md", "READ ME.md"]);
    let before = (there.git(&["status", "--porcelain"]), b.git(&["count-objects"]));
    let busy = at_work(&b.repo).unwrap();
    assert_eq!((busy.len(), busy[0].tree.branch.as_deref(), busy[0].commits), (2, Some("claude/fix"), 1));
    assert!(busy[0].changed >= 4 && busy[0].time > 1_700_000_000);

    let r = review(&b.repo, &path).unwrap();
    assert_eq!((r.since, r.commits.count, r.commits.commits[0].title.as_str()), (since, 1, "First step"));
    let files: Vec<_> = r.files.iter().map(|f| (f.path.as_str(), f.kind, f.added, f.removed)).collect();
    assert_eq!(files.iter().map(|f| f.0).collect::<Vec<_>>(), ["deep/new.txt", "deep/other.txt", "package.json", "READ ME.md"]);
    // committed and changed again since, which counts once
    assert_eq!((files[0], files[1]), (("deep/new.txt", ChangeKind::New, 2, 0), ("deep/other.txt", ChangeKind::New, 1, 0)));
    assert_eq!((files[2].1, files[3].1, r.files[3].old_path.as_deref()), (ChangeKind::Deleted, ChangeKind::Renamed, Some("README.md")));
    let text = |i: usize| review_file(&b.repo, &path, r.since, &r.files[i], true, false).unwrap().lines.iter().map(|l| l.text.clone()).collect::<Vec<_>>();
    assert!(text(0).contains(&"2".to_string()) && !text(0).contains(&"two".to_string()));
    assert!(text(2).len() > 1);
    // looking changes nothing
    assert_eq!((there.git(&["status", "--porcelain"]), b.git(&["count-objects"])), before);

    // edits to a file from before the branch count from there, over a commit and what came after it
    there.git(&["reset", "-q", "--hard"]);
    let old = std::fs::read_to_string(there.repo.root.join("README.md")).unwrap();
    there.write("README.md", &format!("top\n{old}"));
    there.save("Second step");
    there.write("README.md", &format!("top\n{old}end\n"));
    let r = review(&b.repo, &path).unwrap();
    let f = r.files.iter().find(|f| f.path == "README.md").unwrap();
    assert_eq!((f.kind, f.added, r.open), (ChangeKind::Edited, 2, 1));
    assert_eq!(review_file(&b.repo, &path, r.since, f, false, false).unwrap().lines.iter().filter(|l| l.kind == LineKind::Added).count(), 2);

    // once the commits are here, only the rest is left
    b.git(&["merge", "-q", "--ff-only", "claude/fix"]);
    let busy = at_work(&b.repo).unwrap();
    assert_eq!((busy[0].commits, busy[0].changed), (0, 1));
    assert_eq!(review(&b.repo, &path).unwrap().files.len(), 1);

    // from there, the first folder only counts for what isn't committed
    b.write("mine.txt", "x\n");
    there.git(&["stash", "-q"]);
    assert_eq!(at_work(&there.repo).unwrap().iter().map(|w| (w.tree.main, w.changed)).collect::<Vec<_>>(), [(true, 1), (false, 0)]);
    std::fs::remove_dir_all(&path).unwrap();
    assert_eq!(at_work(&b.repo).unwrap().len(), 1);
    assert!(review(&b.repo, &path).unwrap_err().message.contains("isn't there any more"));
}

#[test]
fn reviews_conflicts_and_folders_without_commits_in_common() {
    let lab = Lab::new();
    let b = lab.sample();
    b.git(&["stash", "-u", "-q"]);
    let path = add(&b.repo, Start::New("apart"), "../apart").unwrap();
    let there = open(&path);
    there.write("README.md", "theirs\n");
    there.save("Theirs");
    b.write("README.md", "ours\n");
    b.save("Ours");
    let main = b.look().head.branch.unwrap();
    let _ = std::process::Command::new("git").current_dir(&path).args(["-c", "user.name=t", "-c", "user.email=t@example.invalid", "merge", "-q", &main]).output();
    let r = review(&b.repo, &path).unwrap();
    assert_eq!(r.files.iter().filter(|f| f.path == "README.md").count(), 1);
    there.git(&["merge", "--abort"]);
    there.git(&["checkout", "-q", "--orphan", "alone"]);
    there.save("Alone");
    let r = review(&b.repo, &path).unwrap();
    assert_eq!((r.since, r.files.len(), r.commits.count), (b.look().head.id, 1, 1));
}

#[test]
fn brings_work_over() {
    let lab = Lab::new();
    let b = lab.sample();
    b.git(&["stash", "-u", "-q"]);
    b.write("keep.txt", "a\nb\nc\nd\ne\nf\n");
    b.write("gone.txt", "bye\n");
    b.write("old name.txt", "one\ntwo\nthree\nfour\n");
    b.save("Before");
    let path = add(&b.repo, Start::New("claude/x"), "../x").unwrap();
    let there = open(&path);
    there.write("keep.txt", "A\nb\nc\nd\ne\nf\n");
    there.save("Committed there");
    there.write("keep.txt", "A\nb\nc\nd\ne\nF\n");
    std::fs::write(there.repo.root.join("picture.bin"), [0u8, 159, 146, 150, 0, 13, 10]).unwrap();
    there.write("new folder/ä [1].txt", "new\n");
    there.write("empty.txt", "");
    there.git(&["rm", "-q", "gone.txt"]);
    there.git(&["mv", "old name.txt", "new name.txt"]);
    // what you have here stays, also in a file next to it and after a commit of your own
    b.write("mine.txt", "mine\n");
    b.save("Here meanwhile");
    b.write("README.md", "my words\n");
    let head = b.look().head.id;
    let before = (there.git(&["status", "--porcelain"]), there.git(&["diff", "--cached", "--name-only"]));
    assert!(!at_work(&b.repo).unwrap()[0].same);
    assert_eq!(review(&b.repo, &path).unwrap().missing, 6);

    let (n, undo) = bring(&b.repo, &path).unwrap();
    assert_eq!((n, b.look().head.id), (6, head));
    let read = |p: &str| std::fs::read(b.repo.root.join(p)).ok();
    for p in ["keep.txt", "picture.bin", "new folder/ä [1].txt", "empty.txt", "new name.txt"] {
        assert_eq!(read(p), std::fs::read(there.repo.root.join(p)).ok(), "{p}");
        assert!(read(p).is_some(), "{p}");
    }
    assert_eq!((read("gone.txt"), read("old name.txt"), read("README.md")), (None, None, Some(b"my words\n".to_vec())));
    // over there nobody notices
    assert_eq!((there.git(&["status", "--porcelain"]), there.git(&["diff", "--cached", "--name-only"])), before);
    let busy = at_work(&b.repo).unwrap();
    assert_eq!((busy[0].same, busy[0].commits), (true, 1));
    assert_eq!(review(&b.repo, &path).unwrap().missing, 0);
    assert_eq!(bring(&b.repo, &path).unwrap_err().message, "All of that is here already.");

    // it goes on over there
    there.write("later.txt", "later\n");
    assert!(!at_work(&b.repo).unwrap()[0].same);
    let (n, more) = bring(&b.repo, &path).unwrap();
    assert_eq!((n, read("later.txt").is_some()), (1, true));
    there.write("keep.txt", "A\nb\nc\nd\ne\nfff\n");
    there.write("last.txt", "x\n");
    let fault = bring(&b.repo, &path).unwrap_err();
    assert_eq!(fault.message, "Nothing was copied, as it doesn't fit here. keep.txt looks different here.");
    assert!(read("last.txt").is_none(), "all or nothing");

    ops::undo(&b.repo, &more, &Stop::default()).unwrap();
    ops::undo(&b.repo, &undo, &Stop::default()).unwrap();
    assert_eq!(b.git(&["status", "--porcelain"]).trim(), "M README.md");
    bring(&b.repo, &path).unwrap();
    assert!(read("keep.txt").unwrap().ends_with(b"fff\n") && read("last.txt").is_some());
}

#[test]
fn brings_more_files_than_one_command_can_name() {
    let lab = Lab::new();
    let b = lab.sample();
    b.git(&["stash", "-u", "-q"]);
    let name = |what: &str, n: usize| format!("a folder with quite a long name/and one in it/{what} {n:04}.txt");
    let text = |n: usize| (0..9).map(|l| format!("line {l} of {n}\n")).collect::<String>();
    for n in 0..200 {
        b.write(&name("moves", n), text(n));
        b.write(&name("goes", n), format!("{n}\n"));
    }
    b.save("Before");
    let path = add(&b.repo, Start::New("x"), "../x").unwrap();
    let there = open(&path);
    for n in 0..200 {
        there.git(&["mv", &name("moves", n), &name("moved", n)]);
        std::fs::remove_file(there.repo.root.join(name("goes", n))).unwrap();
        there.write(&name("new", n), format!("new {n}\n"));
    }
    let (n, undo) = bring(&b.repo, &path).unwrap();
    assert_eq!((n, review(&b.repo, &path).unwrap().missing), (600, 0));
    assert_eq!(b.text(&name("moved", 199)), text(199));
    assert!(!b.repo.root.join(name("moves", 0)).exists() && !b.repo.root.join(name("goes", 199)).exists());
    ops::undo(&b.repo, &undo, &Stop::default()).unwrap();
    assert_eq!(b.git(&["status", "--porcelain"]), "");
}

#[test]
fn does_not_copy_over_your_own_changes() {
    let lab = Lab::new();
    let b = lab.sample();
    b.git(&["stash", "-u", "-q"]);
    let path = add(&b.repo, Start::New("x"), "../x").unwrap();
    let there = open(&path);
    there.write("README.md", "theirs\n");
    there.write("same.txt", "theirs\n");
    b.write("same.txt", "mine\n");
    assert!(bring(&b.repo, &path).unwrap_err().message.ends_with("There is a file called same.txt here already."));
    std::fs::remove_file(b.repo.root.join("same.txt")).unwrap();
    b.write("README.md", "mine\n");
    assert!(bring(&b.repo, &path).unwrap_err().message.ends_with("README.md looks different here."));
    assert_eq!(b.git(&["status", "--porcelain"]).trim(), "M README.md");
    // a merge that isn't finished comes first
    b.git(&["checkout", "-q", "README.md"]);
    b.git(&["bisect", "start"]);
    assert!(bring(&b.repo, &path).is_err());
}

#[test]
fn lets_git_remember_what_it_read_in_another_folder() {
    use std::time::{Duration, SystemTime};
    let lab = Lab::new();
    let b = lab.sample();
    let path = add(&b.repo, Start::New("x"), "../x").unwrap();
    let there = open(&path);
    there.write("mine.txt", "mine\n");
    let index = there.repo.git_dir.join("index");
    let written = || index.metadata().unwrap().modified().unwrap();
    // git writes the index again when a file only looks changed
    let touch = |ago: u64| {
        let at = SystemTime::now() - Duration::from_secs(ago);
        std::fs::File::options().write(true).open(there.repo.root.join("README.md")).unwrap().set_modified(at - Duration::from_secs(60)).unwrap();
        std::fs::File::options().write(true).open(&index).unwrap().set_modified(at).unwrap();
        written()
    };
    let look = |slow: u64| {
        let all = at_work_when(&b.repo, Duration::from_millis(slow)).unwrap();
        assert_eq!(all[0].changed, 1);
        written()
    };
    // a quick look never writes
    let was = touch(100);
    assert_eq!((look(60_000), look(60_000)), (was, was));
    // someone was busy there just now
    let was = touch(1);
    assert_eq!((look(0), look(0)), (was, was));
    // it takes one slow look to know, and one to write; after that it is left alone
    let was = touch(100);
    assert_eq!(look(0), was);
    let then = look(0);
    assert!(then > was);
    assert_eq!((look(0), look(0)), (then, then));
    assert!(!there.repo.git_dir.join("index.lock").exists());
    // a git that holds the lock is not disturbed, and the answer comes all the same
    let was = touch(100);
    std::fs::write(there.repo.git_dir.join("index.lock"), "").unwrap();
    assert_eq!((look(0), look(0)), (was, was));
    assert!(there.repo.git_dir.join("index.lock").exists());
}

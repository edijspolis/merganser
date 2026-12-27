//! Several folders for one repository.

mod lab;

use std::path::Path;

use lab::{run, Bench, Lab};
use merganser_engine::git::branches::{self, Doomed};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::repo::Repo;
use merganser_engine::git::trees::{add, between, elsewhere, list, remove, stake, tidy, Start};
use merganser_engine::git::{ops, FaultKind};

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

//! Repositories inside a repository.

mod lab;

use lab::{Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::parts::{list, update, Part};
use merganser_engine::git::repo::Repo;
use merganser_engine::git::{diff, status, FaultKind};

/// A repository with a submodule `lib/part`, which has a submodule itself, and a clone of it without either.
fn family(lab: &Lab) -> (Bench, Bench, Bench) {
    let (tiny, part, all) = (lab.empty("tiny"), lab.empty("part"), lab.empty("all"));
    for (b, name) in [(&tiny, "t"), (&part, "p"), (&all, "a")] {
        b.write(name, "one\n");
        b.save("One");
    }
    part.git(&["submodule", "--quiet", "add", tiny.repo.root.to_str().unwrap(), "tiny"]);
    part.save("With tiny");
    all.git(&["submodule", "--quiet", "add", part.repo.root.to_str().unwrap(), "lib/part"]);
    all.save("With part");
    lab::run(&lab.path(""), &["clone", "-q", "all", "copy"]);
    (part, all, lab.open("copy"))
}

fn one(b: &Bench) -> Part {
    let mut all = list(&b.repo).unwrap();
    assert_eq!(all.len(), 1);
    all.remove(0)
}

fn bring(b: &Bench) -> Vec<String> {
    update(&b.repo, &["lib/part".into()], &Stop::default(), |p| assert!((0.0..=1.0).contains(&p))).unwrap().into_iter().map(|k| format!("{} {}", k.path, k.branch)).collect()
}

fn inner(b: &Bench) -> Bench {
    Bench { repo: Repo::open(&b.repo.root.join("lib/part")).unwrap() }
}

#[test]
fn downloads_and_follows() {
    let lab = Lab::new();
    let (part, all, copy) = family(&lab);
    let p = one(&copy);
    assert_eq!((p.path.as_str(), p.url.as_str(), p.at, p.known), ("lib/part", part.repo.root.to_str().unwrap(), None, false));
    assert!(copy.look().parts && !part.repo.root.join("lib").exists());
    assert_eq!(bring(&copy), [] as [&str; 0]);
    assert!(copy.repo.root.join("lib/part/tiny/t").exists(), "also those further in");
    let p = one(&copy);
    assert_eq!((p.at, p.known, p.ahead, p.behind, p.loose, p.changed, p.branch), (p.wanted, true, 0, 0, 0, false, None));

    // someone moves it on
    for n in ["Two", "Three"] {
        part.write("p", n);
        part.save(n);
    }
    let there = inner(&all);
    there.git(&["pull", "-q", "origin", "main"]);
    assert_eq!((one(&all).ahead, one(&all).behind), (2, 0));
    let change = &status::read(&all.repo).unwrap().changes[0];
    assert!(!change.older, "this is something to commit");
    let seen = status::file(&all.repo, &change.sum, false, false).unwrap();
    assert_eq!(seen.part.unwrap().came.iter().map(|c| c.title.as_str()).collect::<Vec<_>>(), ["Three", "Two"]);
    let id = all.save("Newer part");

    copy.git(&["-c", "fetch.recurseSubmodules=no", "-c", "submodule.recurse=no", "pull", "-q"]);
    let p = one(&copy);
    assert!(p.at.is_some() && !p.known && p.at != p.wanted);
    let change = &status::read(&copy.repo).unwrap().changes[0];
    assert!(change.older, "committing this would take the pull back");
    bring(&copy);
    assert_eq!(one(&copy).at, p.wanted);
    assert!(status::read(&copy.repo).unwrap().changes.is_empty());

    // what a commit says about it
    let lib = copy.repo.gix().unwrap();
    let d = diff::in_commit(&lib, gix::ObjectId::from_hex(id.as_bytes()).unwrap(), "lib/part", false, false).unwrap();
    let m = d.part.unwrap();
    assert_eq!((m.came.len(), m.left.len(), m.more), (2, 0, 0));
    assert!(d.note.unwrap().contains("It moved from"));
    copy.git(&["checkout", "-q", "HEAD~1"]);
    assert_eq!((one(&copy).ahead, one(&copy).behind, one(&copy).known), (2, 0, true));
}

#[test]
fn leaves_no_commit_behind() {
    let lab = Lab::new();
    let (_, _, copy) = family(&lab);
    bring(&copy);
    let (there, tiny) = (inner(&copy), Bench { repo: Repo::open(&copy.repo.root.join("lib/part/tiny")).unwrap() });
    there.write("mine", "mine");
    let mine = there.save("Mine");
    tiny.write("mine", "mine");
    let small = tiny.save("Mine, too");
    let p = one(&copy);
    assert_eq!((p.ahead, p.loose, p.changed), (1, 1, true));
    let kept = bring(&copy);
    assert_eq!(kept, [format!("lib/part kept-{}", &mine[..7]), format!("lib/part/tiny kept-{}", &small[..7])]);
    assert_eq!(there.git(&["rev-parse", &format!("kept-{}", &mine[..7])]), mine);
    assert_eq!(one(&copy).at, one(&copy).wanted);
    assert_eq!(bring(&copy), [] as [&str; 0]);

    // files that were changed stay, or keep it from moving
    there.git(&["switch", "-q", "-c", "work"]);
    there.write("p", "edited");
    there.save("Edited");
    there.write("p", "again");
    let fault = update(&copy.repo, &["lib/part".into()], &Stop::default(), |_| {}).unwrap_err();
    assert!(fault.message.contains("Changed files in lib/part are in the way"), "{fault:?}");
    assert_eq!(there.text("p"), "again");
}

#[test]
fn says_what_is_wrong() {
    let lab = Lab::new();
    let (part, all, copy) = family(&lab);
    let said = |b: &Bench, path: &str| update(&b.repo, &[path.into()], &Stop::default(), |_| {}).unwrap_err();
    assert_eq!(said(&copy, "elsewhere").kind, FaultKind::Stale);
    let there = inner(&all);
    there.write("p", "never pushed");
    there.save("Never pushed");
    all.save("Points to it");
    copy.git(&["pull", "-q"]);
    let fault = said(&copy, "lib/part");
    assert!(fault.message.contains("doesn't have the commit"), "{fault:?}");
    std::fs::rename(&part.repo.root, lab.path("moved")).unwrap();
    copy.git(&["submodule", "--quiet", "deinit", "-f", "--all"]);
    std::fs::remove_dir_all(copy.repo.git_dir.join("modules")).unwrap();
    let fault = said(&copy, "lib/part");
    assert!(fault.message.contains("no repository at that address"), "{fault:?}");
    // a file that can't be read isn't the end of the world
    copy.write(".gitmodules", "<<<<<<< ours\n");
    assert!(list(&copy.repo).unwrap().is_empty());
}

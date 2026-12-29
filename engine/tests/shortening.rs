//! Repositories that have only the newer part of their history, and getting the rest.

mod lab;

use lab::{run, Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::{branches, diff, ops};

fn quiet(_: f64) {}

/// A server whose `main` has 130 commits with a tag on each tenth, `old` that parted from it early on, and `new` late.
fn long(lab: &Lab) -> String {
    let a = lab.empty("long");
    // much quicker than one git for each commit
    let mut all = String::new();
    for i in 1..=130 {
        let text = format!("line {i}\n");
        all += &format!("commit refs/heads/main\nmark :{i}\ncommitter Ann <ann@example.com> {} +0000\ndata <<E\nCommit {i}\nE\n", 1_700_000_000 + i * 60);
        all += &format!("M 100644 inline f{}.txt\ndata {}\n{text}\n", i % 20, text.len());
        if i % 10 == 0 {
            all += &format!("reset refs/tags/v{i}\nfrom :{i}\n\n");
        }
    }
    for (name, from) in [("old", 5), ("new", 120)] {
        all += &format!("commit refs/heads/{name}\ncommitter Ann <ann@example.com> 1700009000 +0000\ndata <<E\nOn {name}\nE\nfrom :{from}\nM 100644 inline {name}.txt\ndata 2\nx\n\n");
    }
    std::fs::write(lab.path("all"), all).unwrap();
    assert!(std::process::Command::new("git").current_dir(lab.path("long")).args(["fast-import", "--quiet"]).stdin(std::fs::File::open(lab.path("all")).unwrap()).status().unwrap().success());
    drop(a);
    format!("file://{}", lab.path("long").display())
}

fn recent(lab: &Lab) -> Bench {
    let to = ops::clone(&long(lab), &lab.path("in"), true, &Stop::default(), quiet).unwrap();
    std::fs::rename(to, lab.path("copy")).unwrap();
    lab.open("copy")
}

fn older(b: &Bench, more: u32) {
    ops::older(&b.repo, more, &Stop::default(), quiet).unwrap();
}

#[test]
fn clones_the_recent_part_of_every_branch() {
    let lab = Lab::new();
    let b = recent(&lab);
    let look = b.look();
    assert!(look.shallow && look.history.graph.complete);
    // `new` parted from main ten commits ago, so its 50 reach a little further back
    assert_eq!(b.git(&["rev-list", "--count", "main"]), "59");
    let names: Vec<_> = look.branches.iter().map(|b| b.name.clone()).collect();
    assert!(names.contains(&"origin/old".into()) && names.contains(&"origin/new".into()), "{names:?}");
    // the tags of these commits are there, those of others aren't, and later ones will come by themselves
    assert_eq!(b.git(&["tag"]).lines().count(), 6);
    assert!(!b.git(&["config", "--list", "--local"]).to_lowercase().contains("tagopt"));
    assert!(!lab.open("long").look().shallow);
}

#[test]
fn gets_some_more_and_then_the_rest() {
    let lab = Lab::new();
    let b = recent(&lab);
    let (before, pulse) = (b.look().history.graph.len(), b.repo.pulse());
    older(&b, 20);
    assert_ne!(b.repo.pulse(), pulse);
    let some = b.look();
    assert_eq!((b.git(&["rev-list", "--count", "main"]).as_str(), some.shallow), ("79", true));
    assert_eq!(some.history.graph.len(), before + 20, "the commits that were the last ones have parents now");
    older(&b, 0);
    let all = b.look();
    assert_eq!((all.history.graph.len(), all.shallow, b.git(&["tag"]).lines().count()), (132, false, 13));
    // there is nothing left to get
    older(&b, 0);
    assert_eq!(b.look().history.graph.len(), 132);
}

#[test]
fn says_so_when_the_server_is_gone() {
    let lab = Lab::new();
    let b = recent(&lab);
    std::fs::rename(lab.path("long"), lab.path("away")).unwrap();
    assert!(ops::older(&b.repo, 0, &Stop::default(), quiet).is_err());
    b.git(&["remote", "remove", "origin"]);
    assert!(ops::older(&b.repo, 0, &Stop::default(), quiet).is_err());
    assert!(b.look().shallow);
}

#[test]
fn never_takes_the_last_known_commit_for_the_first_one() {
    let lab = Lab::new();
    let b = recent(&lab);
    let last = b.git(&["rev-list", "main"]).lines().last().unwrap().to_string();
    let detail = |b: &Bench| diff::detail(&b.repo.gix().unwrap(), None, gix::ObjectId::from_hex(last.as_bytes()).unwrap()).unwrap();
    assert!(detail(&b).cut && detail(&b).files.is_empty());
    let (head, files) = (b.git(&["rev-parse", "HEAD"]), b.git(&["ls-files"]));
    assert!(ops::revert(&b.repo, &[last.clone()], false).unwrap_err().message.contains("Get older commits first"));
    assert!(ops::cherry_pick(&b.repo, &[last.clone()]).is_err());
    assert_eq!((b.git(&["rev-parse", "HEAD"]), b.git(&["ls-files"]), b.git(&["status", "--porcelain"])), (head, files, String::new()));
    older(&b, 1);
    assert!(!detail(&b).cut && detail(&b).files.len() == 1);
    assert!(ops::revert(&b.repo, &[last.clone()], false).is_ok());
}

#[test]
fn merges_only_what_it_can_compare() {
    let lab = Lab::new();
    let b = recent(&lab);
    let sorry = "The commit where the two parted isn't on this computer. Get older commits first.";
    assert_eq!(ops::merge(&b.repo, "origin/old", true).unwrap_err().message, sorry);
    assert_eq!(branches::rebase(&b.repo, "origin/old", true, false).unwrap_err().message, sorry);
    assert!(matches!(ops::merge(&b.repo, "origin/new", true).unwrap(), ops::Joined::Done(_)));
    older(&b, 0);
    assert!(matches!(ops::merge(&b.repo, "origin/old", true).unwrap(), ops::Joined::Done(_)));
}

#[test]
fn works_and_pushes_without_the_rest() {
    let lab = Lab::new();
    let b = recent(&lab);
    run(&lab.path("long"), &["checkout", "-q", "--detach"]);
    b.write("mine.txt", "x\n");
    b.save("Mine");
    assert_eq!(b.look().loose.len(), 1);
    ops::push(&b.repo, &Stop::default(), quiet).unwrap();
    assert_eq!(run(&lab.path("long"), &["rev-list", "--count", "main"]).trim(), "131");
    // what others add comes without the old history
    ops::fetch(&b.repo, &Stop::default(), quiet).unwrap();
    assert!(b.look().shallow);
}

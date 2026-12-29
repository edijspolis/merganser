//! Branches that were put away: what leaves the river with them, and what has to stay true without them.

mod lab;

use lab::{run, Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::history::MarkKind;
use merganser_engine::git::repo::Branch;
use merganser_engine::git::{away, branches, ops};

fn put(b: &Bench, names: &[&str], hide: bool) {
    away::put(&b.repo, &names.iter().map(ToString::to_string).collect::<Vec<_>>(), hide).unwrap();
}

fn titles(b: &Bench) -> Vec<String> {
    let h = b.look().history;
    h.read(0, 99).into_iter().map(|r| r.summary).collect()
}

fn find(b: &Bench, name: &str) -> Option<Branch> {
    b.look().branches.into_iter().find(|b| b.name == name)
}

fn on(b: &Bench, branch: &str, from: &str, title: &str) {
    b.git(&["checkout", "-q", "-B", branch, from]);
    b.write(&format!("{title}.txt"), title);
    b.save(title);
}

/// `main`, and `fix` and `idea` with a commit each. All of them are on a server, too, and you're on `main`.
fn three(lab: &Lab) -> Bench {
    run(&lab.path("."), &["init", "-q", "--bare", "server.git"]);
    let a = lab.empty("a");
    a.write("a.txt", "one\n");
    a.save("First");
    a.git(&["remote", "add", "origin", "../server.git"]);
    on(&a, "fix", "main", "Fix");
    on(&a, "idea", "main", "Idea");
    a.git(&["checkout", "-q", "main"]);
    a.git(&["push", "-q", "-u", "origin", "main", "fix", "idea"]);
    a
}

#[test]
fn leaves_the_river_with_its_server_side() {
    let lab = Lab::new();
    let a = three(&lab);
    let (all, pulse) = (titles(&a), a.repo.pulse());
    assert_eq!(all.len(), 3);
    put(&a, &["refs/heads/fix"], true);
    assert_ne!(a.repo.pulse(), pulse, "other windows notice");
    let look = a.look();
    assert!(!titles(&a).contains(&"Fix".to_string()) && titles(&a).contains(&"Idea".to_string()));
    let fix = find(&a, "fix").unwrap();
    assert_eq!((fix.away, fix.hidden, fix.row, look.hidden), (true, true, None, 0));
    assert!(find(&a, "origin/fix").is_none(), "it isn't a second branch");
    assert_eq!(a.git(&["status", "--porcelain"]), "");
    // someone else opens it
    assert!(!titles(&lab.open("a")).contains(&"Fix".to_string()));
    put(&a, &["refs/heads/fix"], false);
    assert_eq!((titles(&a), find(&a, "fix").unwrap().away, a.repo.common_dir.join(away::FILE).exists()), (all, false, false));
}

#[test]
fn keeps_commits_that_another_branch_has() {
    let lab = Lab::new();
    let a = three(&lab);
    a.git(&["branch", "old", "main"]);
    on(&a, "top", "fix", "Top");
    put(&a, &["refs/heads/fix", "refs/heads/old"], true);
    assert!(titles(&a).contains(&"Fix".to_string()));
    let (fix, old) = (find(&a, "fix").unwrap(), find(&a, "old").unwrap());
    assert!(fix.away && !fix.hidden && fix.row.is_some() && old.away && old.merged);
    let rows = a.look().history.read(0, 99);
    let marks: Vec<_> = rows.iter().flat_map(|r| &r.marks).filter(|m| m.kind != MarkKind::Tag).map(|m| m.name.clone()).collect();
    assert!(marks.contains(&"top".into()) && !marks.iter().any(|m| m == "fix" || m == "origin/fix" || m == "old"), "{marks:?}");
}

#[test]
fn never_hides_where_you_are_or_the_main_branch() {
    let lab = Lab::new();
    let a = three(&lab);
    a.git(&["checkout", "-q", "fix"]);
    let all = titles(&a);
    put(&a, &["refs/heads/fix", "refs/heads/main", "refs/remotes/origin/main", "refs/remotes/origin/fix"], true);
    assert_eq!(titles(&a), all);
    assert!(a.look().branches.iter().all(|b| !b.away));
}

#[test]
fn hides_what_only_the_server_has() {
    let lab = Lab::new();
    let a = three(&lab);
    a.git(&["branch", "-q", "-D", "idea"]);
    put(&a, &["refs/remotes/origin/idea"], true);
    assert!(!titles(&a).contains(&"Idea".to_string()) && find(&a, "origin/idea").unwrap().away);
    // your own copy of it is there for good, and so is what it follows
    ops::switch(&a.repo, "origin/idea", true, false).unwrap();
    a.git(&["checkout", "-q", "main"]);
    assert!(titles(&a).contains(&"Idea".to_string()) && !find(&a, "idea").unwrap().away);
}

#[test]
fn one_of_two_servers_can_come_back() {
    let lab = Lab::new();
    let a = three(&lab);
    run(&lab.path("."), &["clone", "-q", "--bare", "server.git", "fork.git"]);
    a.git(&["remote", "add", "fork", "../fork.git"]);
    on(&a, "work", "fix", "Theirs");
    a.git(&["push", "-q", "fork", "work:fix"]);
    a.git(&["checkout", "-q", "main"]);
    a.git(&["branch", "-q", "-D", "work"]);
    assert!(find(&a, "fork/fix").is_some());
    put(&a, &["refs/remotes/fork/fix"], true);
    assert!(!titles(&a).contains(&"Theirs".to_string()) && titles(&a).contains(&"Fix".to_string()));
    assert!(find(&a, "fork/fix").unwrap().away && !find(&a, "fix").unwrap().away);
    // yours takes everything of that name with it
    put(&a, &["refs/remotes/fork/fix"], false);
    put(&a, &["refs/heads/fix"], true);
    assert!(!titles(&a).iter().any(|t| t == "Theirs" || t == "Fix"));
}

#[test]
fn comes_back_when_you_go_there_and_follows_a_new_name() {
    let lab = Lab::new();
    let a = three(&lab);
    put(&a, &["refs/heads/fix", "refs/heads/idea"], true);
    ops::switch(&a.repo, "fix", false, false).unwrap();
    ops::switch(&a.repo, "main", false, false).unwrap();
    assert!(!find(&a, "fix").unwrap().away && find(&a, "idea").unwrap().away);
    let back = branches::rename(&a.repo, "idea", "plan").unwrap();
    assert!(find(&a, "plan").unwrap().away);
    ops::undo(&a.repo, &back, &Stop::default()).unwrap();
    assert!(find(&a, "idea").unwrap().away);
    branches::delete_here(&a.repo, "idea").unwrap();
    a.git(&["branch", "idea", "fix"]);
    assert!(!find(&a, "idea").unwrap().away, "a new one of that name");
    // git may delete one, too
    put(&a, &["refs/heads/idea"], true);
    a.git(&["branch", "-q", "-D", "idea"]);
    put(&a, &["refs/heads/fix", "nonsense", "refs/heads/never"], true);
    assert_eq!(away::read(&a.repo).into_iter().collect::<Vec<_>>(), ["refs/heads/fix"]);
}

#[test]
fn still_knows_what_a_server_has() {
    let lab = Lab::new();
    let a = three(&lab);
    on(&a, "top", "fix", "Top");
    a.git(&["branch", "-q", "-D", "fix"]);
    let loose = a.look().loose;
    assert_eq!(loose.len(), 1);
    // the server's side is out of sight, and still has the commit called Fix
    put(&a, &["refs/remotes/origin/fix"], true);
    assert!(find(&a, "origin/fix").unwrap().away);
    assert_eq!(a.look().loose, loose);
    // also when it went on from there
    a.git(&["checkout", "-q", "--detach", "origin/fix"]);
    a.write("more.txt", "x");
    a.save("More");
    a.git(&["push", "-q", "origin", "HEAD:fix"]);
    a.git(&["checkout", "-q", "top"]);
    let look = a.look();
    assert_eq!((look.loose, look.branches.iter().find(|b| b.name == "origin/fix").unwrap().row), (loose, None));
}

#[test]
fn makes_room_for_older_branches() {
    let lab = Lab::new();
    let a = lab.empty("a");
    a.write("a.txt", "one\n");
    a.save("First");
    for i in 0..45 {
        a.git(&["checkout", "-q", "-b", &format!("b{i}"), "main"]);
        let date = format!("{} +0000", 1_700_000_000 + i * 1000);
        let args = ["commit", "-q", "--allow-empty", "-m", &format!("Commit {i}")];
        assert!(std::process::Command::new("git").current_dir(&a.repo.root).args(args).env("GIT_AUTHOR_DATE", &date).env("GIT_COMMITTER_DATE", &date).status().unwrap().success());
    }
    let before = a.look().hidden;
    let some: Vec<String> = (20..30).map(|i| format!("refs/heads/b{i}")).collect();
    away::put(&a.repo, &some, true).unwrap();
    let look = a.look();
    assert!(before > 0 && look.hidden == 0, "{before} {}", look.hidden);
    assert_eq!(look.branches.iter().filter(|b| b.away).count(), 10);
}

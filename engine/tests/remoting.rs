//! Several servers for one repository.

mod lab;

use lab::{run, Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::ops::{self, Undo};
use merganser_engine::git::remotes;
use merganser_engine::git::FaultKind;

fn quiet(_: f64) {}

fn undo(b: &Bench, step: &Undo) {
    ops::undo(&b.repo, step, &Stop::default()).unwrap();
}

/// Everything git knows about servers, to compare.
fn all(b: &Bench) -> (Vec<String>, String) {
    let mut config: Vec<String> = b.git(&["config", "--local", "--list"]).lines().filter(|l| l.starts_with("remote.") || l.starts_with("branch.")).map(String::from).collect();
    config.sort();
    (config, b.git(&["for-each-ref", "--format=%(refname) %(objectname) %(symref)", "refs/remotes"]))
}

/// A fork that `a` came from, and the project it was forked from, which has gone on since.
fn fork(lab: &Lab) -> Bench {
    let up = lab.empty("up");
    up.write("a.txt", "one\n");
    up.save("First");
    run(&lab.path("."), &["clone", "-q", "--bare", "up", "fork.git"]);
    run(&lab.path("."), &["clone", "-q", "fork.git", "a"]);
    up.write("a.txt", "two\n");
    up.save("Second");
    up.git(&["branch", "fix"]);
    lab.open("a")
}

#[test]
fn adds_fetches_and_takes_back() {
    let lab = Lab::new();
    let b = fork(&lab);
    let before = all(&b);
    let step = remotes::add(&b.repo, " upstream ", " ../up ").unwrap();
    remotes::fetch(&b.repo, "upstream", &Stop::default(), quiet).unwrap();
    let list = remotes::list(&b.repo).unwrap();
    let short: Vec<_> = list.iter().map(|r| (r.name.as_str(), r.branches, r.followers.len(), r.secret)).collect();
    assert_eq!(short, [("origin", 1, 1, false), ("upstream", 2, 0, false)]);
    assert_eq!((list[1].url.as_str(), &list[1].push_url), ("../up", &None));
    assert_eq!(b.look().remotes, ["origin", "upstream"]);

    for (name, url, says) in [
        ("origin", "x", "There already is a remote called origin."),
        ("a b", "x", "Git can't use that name. Try letters, numbers and dashes."),
        ("-f", "x", "Git can't use that name. Try letters, numbers and dashes."),
        ("a/b", "x", "Git can't use that name. Try letters, numbers and dashes."),
        ("", "x", "Git can't use that name. Try letters, numbers and dashes."),
        ("c", " ", "Write its address first."),
        ("c", "--upload-pack=x", "That doesn't look like the address of a repository."),
    ] {
        assert_eq!(remotes::add(&b.repo, name, url).unwrap_err().message, says);
    }
    undo(&b, &step);
    assert_eq!(all(&b), before);
}

#[test]
fn shows_what_another_server_has_for_your_branch() {
    let lab = Lab::new();
    let b = fork(&lab);
    remotes::add(&b.repo, "upstream", "../up").unwrap();
    remotes::fetch(&b.repo, "upstream", &Stop::default(), quiet).unwrap();
    let names = |b: &Bench| b.look().branches.iter().map(|b| (b.name.clone(), b.short.clone(), b.fresh)).collect::<Vec<_>>();
    let is = |n: &str, s: &str, f| (n.to_string(), s.to_string(), f);
    let mut found = names(&b);
    found.sort();
    assert_eq!(found, [is("main", "main", 0), is("upstream/fix", "fix", 1), is("upstream/main", "upstream/main", 1)]);
    // your own copy can't be called main as well
    let step = ops::switch(&b.repo, "upstream/main", true, false).unwrap();
    assert_eq!((b.look().head.branch.as_deref(), b.git(&["rev-parse", "--abbrev-ref", "@{u}"]).as_str()), (Some("upstream-main"), "upstream/main"));
    undo(&b, &step);
    b.git(&["branch", "-D", "upstream-main"]);
    // once yours has it all, there is nothing to say
    ops::merge(&b.repo, "upstream/main", true).unwrap();
    assert_eq!(names(&b).iter().filter(|b| b.0.ends_with("main")).count(), 1);
}

#[test]
fn removes_and_brings_back_everything() {
    let lab = Lab::new();
    let b = fork(&lab);
    b.git(&["config", "--add", "remote.origin.fetch", "+refs/notes/*:refs/notes/*"]);
    b.git(&["config", "remote.pushDefault", "origin"]);
    b.git(&["config", "branch.main.description", "stays"]);
    let before = all(&b);
    let step = remotes::remove(&b.repo, "origin").unwrap();
    assert!(remotes::list(&b.repo).unwrap().is_empty());
    assert_eq!(all(&b).1, "");
    assert_eq!(b.look().branches[0].upstream, None);
    undo(&b, &step);
    assert_eq!(all(&b), before);
    // unless there is a new one by then
    let step = remotes::remove(&b.repo, "origin").unwrap();
    b.git(&["remote", "add", "origin", "elsewhere"]);
    assert_eq!(ops::undo(&b.repo, &step, &Stop::default()).unwrap_err().kind, FaultKind::Stale);
    assert!(remotes::remove(&b.repo, "nobody").is_err());
}

#[test]
fn changes_names_and_addresses_but_keeps_passwords() {
    let lab = Lab::new();
    let b = fork(&lab);
    b.git(&["remote", "set-url", "origin", "https://ann:secret@host/a.git"]);
    let before = all(&b);
    let one = remotes::list(&b.repo).unwrap().remove(0);
    assert_eq!((one.url.as_str(), one.secret), ("https://ann@host/a.git", true));
    let real = |b: &Bench, name: &str| b.git(&["config", "--get-all", &format!("remote.{name}.url")]);

    let step = remotes::edit(&b.repo, "origin", "mine", &one.url, "git@host:a.git").unwrap();
    assert!(!format!("{step:?}").contains("secret"));
    let now = remotes::list(&b.repo).unwrap().remove(0);
    assert_eq!((now.name.as_str(), now.push_url.as_deref(), real(&b, "mine").as_str()), ("mine", Some("git@host:a.git"), "https://ann:secret@host/a.git"));
    assert_eq!(b.look().branches[0].upstream.as_deref(), Some("mine/main"));
    undo(&b, &step);
    assert_eq!(all(&b), before);

    let step = remotes::edit(&b.repo, "origin", "origin", "https://host/b.git", "").unwrap();
    assert_eq!(real(&b, "origin"), "https://host/b.git");
    undo(&b, &step);
    assert_eq!(all(&b), before);

    assert_eq!(remotes::edit(&b.repo, "origin", "origin", "", "").unwrap_err().message, "Write its address first.");
    assert!(remotes::edit(&b.repo, "origin", "a b", &one.url, "").is_err());
    b.git(&["remote", "set-url", "--add", "origin", "https://host/second.git"]);
    let both = all(&b);
    assert!(remotes::edit(&b.repo, "origin", "x", "https://host/c.git", "").unwrap_err().message.contains("several addresses"));
    assert_eq!(all(&b), both, "nothing is half done");
}

#[test]
fn forgets_branches_that_are_gone() {
    let lab = Lab::new();
    let b = fork(&lab);
    remotes::add(&b.repo, "upstream", "../up").unwrap();
    remotes::fetch(&b.repo, "upstream", &Stop::default(), quiet).unwrap();
    let before = all(&b);
    run(&lab.path("up"), &["branch", "-D", "fix"]);
    remotes::fetch(&b.repo, "upstream", &Stop::default(), quiet).unwrap();
    assert_eq!(all(&b), before, "fetching alone leaves it");
    let (gone, step) = remotes::prune(&b.repo, "upstream", &Stop::default(), quiet).unwrap();
    assert_eq!(gone, ["upstream/fix"]);
    assert!(!all(&b).1.contains("upstream/fix"));
    undo(&b, &step);
    assert_eq!(all(&b), before);
}

#[test]
fn pushes_to_the_one_you_choose() {
    let lab = Lab::new();
    let b = fork(&lab);
    run(&lab.path("."), &["init", "-q", "--bare", "backup.git"]);
    remotes::add(&b.repo, "backup", "../backup.git").unwrap();
    b.write("a.txt", "mine\n");
    b.save("Mine");
    let up = |b: &Bench| b.git(&["for-each-ref", "--format=%(upstream:short)", "refs/heads/"]);
    assert_eq!(ops::push_to(&b.repo, "backup", &Stop::default(), quiet).unwrap(), "backup/main");
    assert_eq!(run(&lab.path("backup.git"), &["rev-parse", "main"]), b.git(&["rev-parse", "HEAD"]));
    assert_eq!((up(&b).as_str(), b.look().branches[0].ahead), ("origin/main", 1));
    // a copy that has nothing new isn't a branch of its own
    assert_eq!(b.look().branches.len(), 1);
    assert_eq!(ops::push_to(&b.repo, "origin", &Stop::default(), quiet).unwrap(), "origin/main");
    assert_eq!(b.look().branches[0].ahead, 0);
    b.git(&["switch", "-q", "-c", "new"]);
    ops::push_to(&b.repo, "backup", &Stop::default(), quiet).unwrap();
    assert!(up(&b).contains("backup/new"), "it followed nothing yet");
}

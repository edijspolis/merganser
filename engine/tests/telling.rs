//! The list of git commands that ran, and handing conflicts to other programs.

mod lab;

use lab::Lab;
use merganser_engine::api::library::{ask_program, Running};
use merganser_engine::api::session::open_session;
use merganser_engine::api::types::DecisionKind;
use merganser_engine::git::cli::{self, git, look, Stop};
use merganser_engine::git::told;

#[test]
fn keeps_what_ran() {
    let lab = Lab::new();
    let (b, other) = (lab.empty("a"), lab.empty("ab"));
    b.write("x.txt", "1\n");
    let root = b.repo.root.as_path();
    let texts = |changes| told::all(&[root], changes, 99).into_iter().map(|t| t.text).collect::<Vec<_>>();
    let before = texts(false).len();
    cli::done(git(root).args(["add", "--", "x.txt"]), None).unwrap();
    cli::done(look(root).args(["status", "--short"]), None).unwrap();
    cli::done(git(root).args(["config", "--get", "user.name"]), None).unwrap();
    cli::done(git(root).args(["commit", "-q", "-m", "It's one"]), None).unwrap();
    cli::done(git(&other.repo.root).args(["config", "a.b", "c"]), None).unwrap();
    assert_eq!(texts(true), [r"git commit -q -m 'It'\''s one'", "git add -- x.txt"]);
    assert_eq!(texts(false).len(), before + 4);
    assert!(texts(false).contains(&"git status --short".to_string()));
    assert_eq!(told::all(&[root], false, 2).len(), 2);

    // what went wrong is kept with it, without passwords
    assert!(cli::done(git(root).args(["fetch", "http://me:hush@127.0.0.1:9/x.git"]), None).is_err());
    assert!(cli::watched(git(root).args(["push", "http://me:hush@127.0.0.1:9/x.git"]), &Stop::default(), |_| {}).is_err());
    for t in told::all(&[root], true, 2) {
        assert!(t.took.is_some() && t.code != 0 && !t.said.is_empty(), "{t:?}");
        assert!(!format!("{t:?}").contains("hush"), "{t:?}");
        assert!(t.text.contains("http://***@127.0.0.1:9/x.git"), "{t:?}");
    }
    assert!(told::all(&[root], true, 9).iter().skip(2).all(|t| t.code == 0 && t.said.is_empty()));
}

#[test]
fn hands_a_conflict_to_another_program() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let path = "dir/ž b.ts";
    b.write(".gitattributes", "*.ts text eol=crlf\n");
    let put = |text: &str| b.write(path, text.replace('\n', "\r\n"));
    put("one\ntwo\n");
    b.save("Base");
    b.git(&["checkout", "-q", "-b", "side"]);
    put("one\ntheirs\n");
    b.save("Side");
    b.git(&["checkout", "-q", "main"]);
    put("one\nours\n");
    b.save("Main");
    assert!(!lab::try_run(&b.repo.root, &["merge", "-q", "side"]).0);

    let s = open_session(b.repo.root.to_string_lossy().into_owned()).unwrap();
    let to = lab.path("sides");
    std::fs::create_dir(&to).unwrap();
    let paths = s.put_sides(path.into(), to.to_string_lossy().into_owned()).unwrap();
    let read = |p: &String| std::fs::read_to_string(p).unwrap();
    assert_eq!(paths.iter().map(read).collect::<Vec<_>>(), ["one\r\ntwo\r\n", "one\r\nours\r\n", "one\r\ntheirs\r\n"]);
    assert!(paths[1].ends_with("ž b_LOCAL.ts"));
    let kind = || s.clash().unwrap().files[0].kind;
    assert!(matches!(kind(), DecisionKind::Lines));
    let left = b.text(path);
    put("one\nboth\n");
    assert!(matches!(kind(), DecisionKind::Settled));
    // still with all three versions, so it can go there again, or back to the start
    assert_eq!(s.put_sides(path.into(), to.to_string_lossy().into_owned()).unwrap(), paths);
    s.restart_file(path.into()).unwrap();
    assert!(matches!(kind(), DecisionKind::Lines));
    assert_eq!(b.text(path).lines().count(), left.lines().count());
    assert!(s.put_sides("nothing.ts".into(), to.to_string_lossy().into_owned()).is_err());
    assert_eq!(s.commands(true, 1).unwrap()[0].text, "git checkout --merge -- 'dir/ž b.ts'");
}

#[test]
fn a_side_without_the_file_is_empty() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a", "a");
    b.save("Base");
    b.git(&["checkout", "-q", "-b", "side"]);
    b.write("n.txt", "theirs\n");
    b.save("Side");
    b.git(&["checkout", "-q", "main"]);
    b.write("n.txt", "ours\n");
    b.save("Main");
    assert!(!lab::try_run(&b.repo.root, &["merge", "-q", "side"]).0);
    let s = open_session(b.repo.root.to_string_lossy().into_owned()).unwrap();
    let paths = s.put_sides("n.txt".into(), lab.path("").to_string_lossy().into_owned()).unwrap();
    assert_eq!(std::fs::read(&paths[0]).unwrap(), b"");
}

#[test]
fn runs_other_programs() {
    let words = |all: &[&str]| all.iter().map(|w| w.to_string()).collect::<Vec<_>>();
    let folder = std::env::temp_dir().to_string_lossy().into_owned();
    assert_eq!(ask_program(words(&["echo", "a b"])).as_deref(), Some("a b"));
    assert_eq!(ask_program(words(&["false"])), None);
    assert_eq!(ask_program(words(&["nothing-like-it"])), None);
    let r = Running::start(words(&["sh", "-c", "sleep .2; exit 3"]), folder.clone()).unwrap();
    assert_eq!(r.ended(), None);
    std::thread::sleep(std::time::Duration::from_millis(600));
    assert_eq!((r.ended(), r.ended()), (Some(3), Some(3)));
    assert!(Running::start(words(&["nothing-like-it"]), folder).is_err());
}

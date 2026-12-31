//! The list of git commands that ran, and handing conflicts to other programs.

mod lab;

use lab::Lab;
use merganser_engine::api::library::{ask_program, Errand, Running};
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
    // on Windows it gets a window first, which takes a while
    let code = (0..500).find_map(|_| r.ended().or_else(|| { std::thread::sleep(std::time::Duration::from_millis(10)); None }));
    assert_eq!((code, r.ended()), (Some(3), Some(3)));
    assert!(Running::start(words(&["nothing-like-it"]), folder).is_err());
}

/// Names can come from anyone, and so can a script that is called like a program.
#[cfg(windows)]
#[test]
fn takes_no_name_for_a_command() {
    let lab = Lab::new();
    let script = lab.path("say.cmd");
    std::fs::write(&script, "@git rev-parse --sq-quote %*\r\n").unwrap();
    let words = |all: &[&str]| all.iter().map(|w| w.to_string()).collect::<Vec<_>>();
    for name in ["a&ver", "R&D/a b&ver", "100%OS%", "a^b", "(x),y;z=1"] {
        let said = Some(format!("'{name}'"));
        assert_eq!(ask_program(words(&["git", "rev-parse", "--sq-quote", name])), said);
        assert_eq!(ask_program(words(&[script.to_str().unwrap(), name])), said);
    }
    std::fs::write(lab.path("git.cmd"), "@exit 7\r\n").unwrap();
    let r = Running::start(words(&["git", "--version"]), lab.path("").to_string_lossy().into_owned()).unwrap();
    let code = (0..500).find_map(|_| r.ended().or_else(|| { std::thread::sleep(std::time::Duration::from_millis(10)); None }));
    assert_eq!(code, Some(0));
}

/// One that works in a console can be seen and typed into, also when a script starts it.
#[cfg(windows)]
#[test]
fn gives_a_console_program_a_window() {
    let lab = Lab::new();
    std::fs::write(lab.path("tell.ps1"), "\"$([Console]::IsInputRedirected) $([Console]::IsOutputRedirected) $([Console]::WindowHeight -gt 0)\" | Set-Content $args[0]\r\n").unwrap();
    std::fs::write(lab.path("tell.cmd"), "@powershell -NoProfile -ExecutionPolicy Bypass -File tell.ps1 %*\r\n").unwrap();
    let script = lab.path("tell.cmd").to_string_lossy().into_owned();
    let direct = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "tell.ps1", "direct"].map(String::from).to_vec();
    for (command, to) in [(direct, "direct"), (vec![script, "script".into()], "script")] {
        let r = Running::start(command, lab.path("").to_string_lossy().into_owned()).unwrap();
        let code = (0..3000).find_map(|_| r.ended().or_else(|| { std::thread::sleep(std::time::Duration::from_millis(10)); None }));
        assert_eq!(code, Some(0), "{to}");
        assert_eq!(std::fs::read_to_string(lab.path(to)).unwrap().trim(), "False False True", "{to}");
    }
}

/// Waits for the end of an errand.
fn over(e: &Errand) -> i32 {
    for _ in 0..500 {
        if let Some(code) = e.ended() {
            return code;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    panic!("it goes on and on: {}", e.said());
}

fn errand(all: &[&str]) -> Errand {
    let names = [("BRANCH".to_string(), "a;b $(c)".to_string())].into();
    Errand::start(all.iter().map(|w| w.to_string()).collect(), std::env::temp_dir().to_string_lossy().into_owned(), names).unwrap()
}

#[cfg(unix)]
#[test]
fn keeps_what_an_errand_prints() {
    // both ways of printing, in the order they came, and the code
    let e = errand(&["sh", "-c", "echo one; echo two >&2; echo three; exit 3"]);
    assert_eq!((over(&e), e.said().as_str(), e.cut()), (3, "one\ntwo\nthree\n", false));
    // nobody reads the words but the program itself
    let e = errand(&["echo", "$(id);`id`", "a  b", "&& id"]);
    assert_eq!((over(&e), e.said().as_str()), (0, "$(id);`id` a  b && id\n"));
    // a shell knows the names
    let e = errand(&["sh", "-c", "echo \"$BRANCH\""]);
    assert_eq!((over(&e), e.said().as_str()), (0, "a;b $(c)\n"));
    // colours, a progress line and the title of the window
    let e = errand(&["printf", "\\033]0;hi\\007\\033[1;32mok\\033[0m\\r\\n10%%\\r55%%\\rdone\\nlast\\r"]);
    assert_eq!((over(&e), e.said().as_str()), (0, "ok\ndone\nlast"));
    // of a lot, the end stays
    let e = errand(&["seq", "1", "100000"]);
    assert_eq!(over(&e), 0);
    let said = e.said();
    assert!(e.cut() && said.len() <= 64 * 1024 && said.ends_with("\n99999\n100000\n"), "{}", said.len());
    let first: u32 = said.lines().next().unwrap().parse().unwrap();
    assert_eq!(said.lines().count() as u32, 100_001 - first);
    let e = Errand::start(vec!["nothing-like-it".into()], "/".into(), Default::default());
    assert_eq!(e.err().unwrap().message, "nothing-like-it didn't start");
    assert!(Errand::start(vec![], "/".into(), Default::default()).is_err());
}

#[cfg(unix)]
#[test]
fn stops_an_errand() {
    let quick = std::time::Instant::now();
    // with what it started
    let e = errand(&["sh", "-c", "echo on; sleep 30; echo never"]);
    while e.said().is_empty() {
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    assert_eq!(e.ended(), None);
    e.stop();
    assert_eq!((over(&e), e.said().as_str()), (-1, "on\n"));
    // stopping again does nothing
    e.stop();
    // one that doesn't listen
    let e = errand(&["sh", "-c", "trap '' TERM; echo on; while true; do sleep 1; done"]);
    while e.said().is_empty() {
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    e.stop();
    std::thread::sleep(std::time::Duration::from_millis(200));
    assert_eq!(e.ended(), None);
    e.stop();
    assert_eq!(over(&e), -1);
    // what it leaves running isn't waited for
    let e = errand(&["sh", "-c", "sleep 20 & echo off"]);
    assert_eq!((over(&e), e.said().as_str()), (0, "off\n"));
    assert!(quick.elapsed().as_secs() < 10);
}

#[cfg(unix)]
#[test]
fn finds_a_script_in_the_repository() {
    use std::os::unix::fs::PermissionsExt;
    let lab = Lab::new();
    std::fs::create_dir_all(lab.path("tools")).unwrap();
    std::fs::write(lab.path("tools/plain"), "#!/bin/sh\necho \"$1\" in $(basename \"$PWD\")\n").unwrap();
    std::fs::set_permissions(lab.path("tools/plain"), std::fs::Permissions::from_mode(0o755)).unwrap();
    // written by another program: whatever another test starts meanwhile would hold a file open that this one writes
    assert!(std::process::Command::new("cp").arg(lab.path("tools/plain")).arg(lab.path("tools/go.sh")).status().unwrap().success());
    let folder = lab.path("").to_string_lossy().into_owned();
    let here = lab.path("").file_name().unwrap().to_string_lossy().into_owned();
    for name in ["./tools/go.sh", "tools/go.sh"] {
        let e = Errand::start(vec![name.into(), "x".into()], folder.clone(), Default::default()).unwrap();
        assert_eq!((over(&e), e.said()), (0, format!("x in {here}\n")));
    }
}

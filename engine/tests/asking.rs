//! What requests to a program that writes code did, told by the program that it runs.

mod lab;

use std::io::Write;
use std::path::Path;
use std::process::{Command, Stdio};

use lab::{run, Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::turns::{self, Turn, Way};
use merganser_engine::git::{ops, FaultKind};

/// Runs the real program the way Claude Code does. It has to stay quiet and never fail.
fn tell(at: &Path, event: &str, session: &str, prompt: &str) {
    let said = serde_json::json!({"hook_event_name": event, "session_id": session, "cwd": at, "prompt": prompt, "transcript_path": "x", "more": {"a": [1]}});
    raw(said.to_string().as_bytes());
}

fn raw(said: &[u8]) {
    let mut child = Command::new(env!("CARGO_BIN_EXE_merganser-server")).arg("claude").stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().unwrap();
    child.stdin.take().unwrap().write_all(said).unwrap();
    let out = child.wait_with_output().unwrap();
    assert!(out.status.success() && out.stdout.is_empty() && out.stderr.is_empty(), "{out:?}");
}

fn ask(b: &Bench, session: &str, prompt: &str) {
    tell(&b.repo.root, "UserPromptSubmit", session, prompt);
}

fn stop(b: &Bench, session: &str) {
    tell(&b.repo.root, "Stop", session, "");
}

fn all(b: &Bench) -> Vec<Turn> {
    turns::list(&b.repo).unwrap()
}

fn files(b: &Bench, t: &Turn) -> Vec<String> {
    let v = turns::view(&b.repo, &t.id).unwrap();
    let between = merganser_engine::git::compare::Between::read(&b.repo.gix().unwrap(), v.from, v.to).unwrap();
    between.files().into_iter().map(|f| f.path).collect()
}

fn way(b: &Bench, t: &Turn) -> Way {
    turns::view(&b.repo, &t.id).unwrap().way
}

const TEN: &str = "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n13\n14\n15\n16\n17\n18\n19\n20\n";

fn start(lab: &Lab) -> Bench {
    let b = lab.empty("code");
    b.write("a.txt", TEN);
    b.write("old.txt", "old\n");
    b.write(".gitignore", "out/\n");
    b.save("First");
    // work of your own
    b.write("mine.txt", "mine\n");
    b.write("a.txt", TEN.replace("10\n", "ten\n"));
    b
}

#[test]
fn tells_requests_apart_and_takes_back_one() {
    let lab = Lab::new();
    let b = start(&lab);
    let (status, objects) = (b.git(&["status", "--porcelain"]), b.git(&["for-each-ref"]));
    let pulse = b.repo.pulse();

    ask(&b, "one", "Say two\nand more about it");
    assert_ne!(b.repo.pulse(), pulse, "whoever looks has to notice");
    assert_eq!((all(&b).len(), all(&b)[0].done), (1, None));
    b.write("a.txt", TEN.replace("10\n", "ten\n").replace("\n2\n", "\ntwo\n"));
    b.write("new/b.txt", "b\n");
    b.write("out/made.txt", "ignored\n");
    std::fs::remove_file(b.repo.root.join("old.txt")).unwrap();
    stop(&b, "one");
    // the files and the index are as they were left
    assert_eq!(b.git(&["for-each-ref"]), objects);
    assert!(b.git(&["status", "--porcelain"]).starts_with(" M a.txt") && status.starts_with(" M a.txt"));

    ask(&b, "one", "Say nineteen");
    b.write("a.txt", b.text("a.txt").replace("19\n", "nineteen\n"));
    b.git(&["add", "a.txt"]);
    b.git(&["commit", "-qm", "By the program"]);
    stop(&b, "one");
    ask(&b, "one", "Only a question");
    stop(&b, "one");

    let t = all(&b);
    assert_eq!(t.iter().map(|t| (t.text.as_str(), t.files)).collect::<Vec<_>>(), [("Say nineteen", 1), ("Say two\nand more about it", 3)]);
    assert_eq!(files(&b, &t[1]), ["a.txt", "new/b.txt", "old.txt"]);
    assert_eq!(files(&b, &t[0]), ["a.txt"]);

    let (count, undo) = turns::take_back(&b.repo, &t[1].id).unwrap();
    assert_eq!(count, 3);
    assert_eq!(b.text("a.txt"), TEN.replace("10\n", "ten\n").replace("19\n", "nineteen\n"), "yours and the later one stay");
    assert!(!b.repo.root.join("new/b.txt").exists());
    assert_eq!((b.text("old.txt"), b.text("mine.txt"), b.text("out/made.txt")), ("old\n".into(), "mine\n".into(), "ignored\n".into()));
    assert_eq!(way(&b, &t[1]), Way::Nothing);
    assert!(turns::take_back(&b.repo, &t[1].id).is_err());
    ops::undo(&b.repo, &undo, &Stop::default()).unwrap();
    assert!(b.text("a.txt").contains("two\n") && b.text("new/b.txt") == "b\n" && !b.repo.root.join("old.txt").exists());
    assert!(matches!(way(&b, &t[1]), Way::To(_)));
}

#[test]
fn says_which_later_changes_are_in_the_way() {
    let lab = Lab::new();
    let b = start(&lab);
    ask(&b, "one", "First");
    b.write("a.txt", TEN.replace("\n2\n", "\ntwo\n"));
    b.write("b.txt", "b\n");
    stop(&b, "one");
    ask(&b, "one", "Second");
    b.write("a.txt", TEN.replace("\n2\n", "\nzwei\n"));
    stop(&b, "one");
    let t = all(&b);
    assert_eq!(way(&b, &t[1]), Way::Clash(vec!["a.txt".into()]));
    let f = turns::take_back(&b.repo, &t[1].id).unwrap_err();
    assert!(f.kind == FaultKind::Stale && f.message.contains("a.txt"), "{f:?}");
    assert!(b.repo.root.join("b.txt").exists(), "all or nothing");
    // the later one first, and then it works
    turns::take_back(&b.repo, &t[0].id).unwrap();
    turns::take_back(&b.repo, &t[1].id).unwrap();
    assert_eq!(b.text("a.txt"), TEN.replace("10\n", "ten\n"));
}

#[test]
fn goes_on_with_a_request() {
    let lab = Lab::new();
    let b = start(&lab);
    ask(&b, "one", "Test it all");
    stop(&b, "one");
    assert!(all(&b).is_empty(), "nothing has changed yet");
    // work in the background is done, and nobody touched anything meanwhile
    ask(&b, "one", "<task-notification>\n<id>7</id>");
    b.write("b.txt", "b\n");
    stop(&b, "one");
    let t = all(&b);
    assert_eq!((t.len(), t[0].text.as_str(), t[0].again), (1, "Test it all", false));
    // you did something in between, which isn't a part of it
    b.write("mine.txt", "more\n");
    ask(&b, "one", "<task-notification>\n<id>8</id>");
    b.write("c.txt", "c\n");
    stop(&b, "one");
    let t = all(&b);
    assert_eq!((t.len(), t[0].text.as_str(), t[0].again), (2, "Test it all", true));
    assert_eq!(files(&b, &t[0]), ["c.txt"]);
}

#[test]
fn knows_what_was_stopped_and_who_else_was_there() {
    let lab = Lab::new();
    let b = start(&lab);
    ask(&b, "one", "Stopped halfway");
    b.write("b.txt", "b\n");
    // it can be looked at and taken back all the same
    assert_eq!(files(&b, &all(&b)[0]), ["b.txt"]);
    ask(&b, "two", "Another session");
    b.write("c.txt", "c\n");
    stop(&b, "two");
    assert!(all(&b).iter().all(|t| t.beside));
    ask(&b, "one", "Next");
    let t = all(&b);
    assert_eq!(t.iter().map(|t| (t.text.as_str(), t.done.is_some(), t.files)).collect::<Vec<_>>(), [("Next", false, 0), ("Another session", true, 1), ("Stopped halfway", true, 2)]);
    assert!(!t[0].beside);
    b.git(&["switch", "-qc", "other"]);
    b.write("d.txt", "d\n");
    stop(&b, "one");
    assert!(all(&b)[0].switched());
    assert!(turns::take_back(&b.repo, &all(&b)[0].id).is_err());
}

#[test]
fn leaves_out_what_is_no_code() {
    let lab = Lab::new();
    let b = start(&lab);
    let nested = lab.empty("code/nested");
    nested.write("x.txt", "x\n");
    nested.save("X");
    ask(&b, "one", "Make a lot");
    std::fs::File::create(b.repo.root.join("video [1].bin")).unwrap().set_len(51 << 20).unwrap();
    nested.write("x.txt", "y\n");
    nested.save("Y");
    b.write("ä b.txt", "b\n");
    b.write("bytes.bin", [0u8, 1, 2, 255]);
    stop(&b, "one");
    let t = all(&b);
    assert_eq!(files(&b, &t[0]), ["bytes.bin", "ä b.txt"]);
    turns::take_back(&b.repo, &t[0].id).unwrap();
    assert!(b.repo.root.join("video [1].bin").exists() && !b.repo.root.join("bytes.bin").exists());
}

#[test]
fn stays_out_of_the_way() {
    let lab = Lab::new();
    // none of these is a reason to say anything
    raw(b"");
    raw(b"nonsense");
    raw(b"{\"hook_event_name\": \"Stop\"}");
    std::fs::create_dir_all(lab.path("plain")).unwrap();
    tell(&lab.path("plain"), "UserPromptSubmit", "one", "Hi");
    tell(&lab.path("nowhere"), "UserPromptSubmit", "one", "Hi");
    tell(Path::new("."), "UserPromptSubmit", "one", "Hi");
    // a repository without commits, asked from a folder in it
    let b = lab.empty("fresh");
    b.write("in/a.txt", "a\n");
    stop(&b, "one");
    tell(&b.repo.root.join("in"), "UserPromptSubmit", "one", "Begin");
    b.write("top.txt", "t\n");
    tell(&b.repo.root.join("in"), "Stop", "one", "");
    assert_eq!(files(&b, &all(&b)[0]), ["top.txt"]);
    turns::take_back(&b.repo, &all(&b)[0].id).unwrap();
    assert!(!b.repo.root.join("top.txt").exists() && turns::view(&b.repo, "../../x").is_err());
    // git cleaned up
    run(&b.repo.root, &["-c", "gc.reflogExpire=now", "prune", "--expire=now"]);
    assert!(all(&b).is_empty());
}

#[test]
fn works_in_the_middle_of_a_merge_and_in_another_folder() {
    let lab = Lab::new();
    let b = lab.sample();
    run(&b.repo.root, &["worktree", "add", "-q", "-b", "side", "../side"]);
    let side = lab.open("side");
    ask(&side, "one", "Over there");
    side.write("b.txt", "b\n");
    stop(&side, "one");
    assert!(all(&b).is_empty() && all(&side).len() == 1);
    side.save("B");
    assert_eq!(files(&side, &all(&side)[0]), ["b.txt"]);
    turns::take_back(&side.repo, &all(&side)[0].id).unwrap();
    assert!(side.git(&["status", "--porcelain"]).contains("D b.txt"), "committed or not");

    let c = lab.empty("clash");
    c.write("a.txt", "a\n");
    c.save("A");
    c.git(&["switch", "-qc", "x"]);
    c.write("a.txt", "x\n");
    c.save("X");
    c.git(&["switch", "-q", "main"]);
    c.write("a.txt", "m\n");
    c.save("M");
    assert!(!lab::try_run(&c.repo.root, &["merge", "x"]).0);
    ask(&c, "one", "Settle it");
    c.write("a.txt", "both\n");
    stop(&c, "one");
    assert_eq!(files(&c, &all(&c)[0]), ["a.txt"]);
    assert_eq!(turns::take_back(&c.repo, &all(&c)[0].id).unwrap_err().kind, FaultKind::Unfinished);
}

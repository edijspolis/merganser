//! The story of a single file, checked with git itself.

mod lab;

use gix::ObjectId;
use lab::{Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::diff::{ChangeKind, LineKind};
use merganser_engine::git::files::{self, Blame};
use merganser_engine::git::FaultKind;

const NAME: &str = "dir/ž \"b\".txt";

/// One file that is made, renamed, changed on two branches, and changed once more in the merge.
fn story(lab: &Lab) -> Bench {
    let b = lab.empty("a");
    b.write("a.txt", "1\n2\n3\n4\n5\n6\n7\n8\n9\n");
    b.write("other.txt", "x\n");
    b.save("Make");
    b.write(NAME, b.text("a.txt"));
    std::fs::remove_file(b.repo.root.join("a.txt")).unwrap();
    b.save("Rename");
    b.git(&["checkout", "-q", "-b", "side"]);
    b.write(NAME, b.text(NAME).replace('2', "two"));
    b.save("Side");
    b.git(&["checkout", "-q", "main"]);
    b.write(NAME, b.text(NAME).replace('8', "eight"));
    b.save("Main");
    b.git(&["merge", "-q", "--no-commit", "side"]);
    b.write(NAME, b.text(NAME).replace('5', "five"));
    b.save("Merge");
    b.write("other.txt", "y\n");
    b.save("Something else");
    b
}

fn blame(b: &Bench, path: &str, at: Option<ObjectId>) -> Blame {
    files::blame(&b.repo, path, at, false, &Stop::default()).unwrap()
}

fn said(blame: &Blame) -> Vec<String> {
    blame.lines.iter().zip(&blame.from).map(|(l, f)| format!("{} {}", l.text, blame.origins[*f as usize].summary)).collect()
}

#[test]
fn follows_a_file_through_its_names() {
    let lab = Lab::new();
    let b = story(&lab);
    let all = |from, most| files::history(&b.repo, NAME, from, most, &Stop::default()).unwrap();
    let (steps, more) = all(None, 99);
    let mut names: Vec<_> = steps.iter().map(|s| s.summary.as_str()).collect();
    names[..2].sort();
    assert_eq!((names, more), (vec!["Main", "Side", "Rename", "Make"], false));
    assert_eq!((steps[2].kind, steps[2].path.as_str(), steps[2].old_path.as_deref()), (ChangeKind::Renamed, NAME, Some("a.txt")));
    assert_eq!((steps[3].kind, steps[3].path.as_str()), (ChangeKind::New, "a.txt"));
    // every step can be looked at under the name it had
    let lib = b.repo.gix().unwrap();
    for s in &steps {
        merganser_engine::git::diff::in_commit(&lib, s.id, &s.path, false, false).unwrap();
    }
    let (some, more) = all(None, 2);
    assert_eq!((some.as_slice(), more), (&steps[..2], true));
    let (old, _) = files::history(&b.repo, "a.txt", Some(steps[3].id), 99, &Stop::default()).unwrap();
    assert_eq!(old.len(), 1);

    // a deleted file still has a story
    std::fs::remove_file(b.repo.root.join(NAME)).unwrap();
    b.save("Gone");
    let (steps, _) = all(None, 99);
    assert_eq!((steps[0].summary.as_str(), steps[0].kind, steps.len()), ("Gone", ChangeKind::Deleted, 5));
    assert!(blame(&b, NAME, None).note.unwrap().contains("isn't there"));
    assert!(blame(&b, NAME, Some(steps[0].id)).note.unwrap().contains("isn't there"));
}

#[test]
fn tells_who_changed_each_line() {
    let lab = Lab::new();
    let b = story(&lab);
    let now = blame(&b, NAME, None);
    assert_eq!(said(&now), ["1 Make", "two Side", "3 Make", "4 Make", "five Merge", "6 Make", "7 Make", "eight Main", "9 Make"]);
    let made = now.origins.iter().find(|o| o.summary == "Make").unwrap();
    assert_eq!((made.path.as_str(), &made.before), ("a.txt", &None));
    // the same line before that change
    let side = now.origins.iter().find(|o| o.summary == "Side").unwrap();
    let (before, path) = side.before.clone().unwrap();
    assert_eq!((side.path.as_str(), path.as_str()), (NAME, NAME));
    assert_eq!(said(&blame(&b, &path, Some(before)))[1], "2 Make");

    // what isn't committed yet
    b.write(NAME, b.text(NAME).replace('9', "nine"));
    let now = blame(&b, NAME, None);
    let last = &now.origins[now.from[8] as usize];
    assert_eq!((now.lines[8].text.as_str(), last.id, now.lines[8].new_no), ("nine", None, 9));
    let head = b.look().head.id;
    assert!(blame(&b, NAME, head).origins.iter().all(|o| o.id.is_some()));
}

#[test]
fn says_why_there_is_nothing_to_see() {
    let lab = Lab::new();
    let b = lab.empty("a");
    assert_eq!(files::history(&b.repo, "a.txt", None, 9, &Stop::default()).unwrap(), (vec![], false));
    b.write("a.txt", "");
    b.write("b.bin", [0u8, 1, 2]);
    b.save("First");
    b.write("new.txt", "x\n");
    assert_eq!(blame(&b, "a.txt", None).note.unwrap(), "The file is empty.");
    assert!(blame(&b, "b.bin", None).note.unwrap().starts_with("Not a text file"));
    assert!(blame(&b, "b.bin", b.look().head.id).note.unwrap().starts_with("Not a text file"));
    assert!(files::blame(&b.repo, "new.txt", None, false, &Stop::default()).unwrap_err().message.contains("isn't committed yet"));
    let stop = Stop::default();
    stop.stop();
    assert_eq!(files::history(&b.repo, "a.txt", None, 9, &stop).unwrap_err().kind, FaultKind::Stopped);
}

#[test]
fn cuts_long_files_until_asked() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.rs", (0..9000).map(|n| format!("let a{n} = {n};\r\n")).collect::<String>());
    b.save("First");
    let some = blame(&b, "a.rs", None);
    assert_eq!((some.lines.len(), some.lines.len() + some.hidden as usize), (some.from.len(), 9000));
    assert!(some.hidden > 0 && !some.lines[0].spans.is_empty() && some.lines[0].text == "let a0 = 0;");
    let all = files::blame(&b.repo, "a.rs", None, true, &Stop::default()).unwrap();
    assert_eq!((all.lines.len(), all.from.len(), all.hidden), (9000, 9000, 0));
}

#[test]
fn finds_files_by_parts_of_their_path() {
    let lab = Lab::new();
    let b = lab.empty("a");
    for path in ["src/alerts/schedule.ts", "src/alerts/schedule.test.ts", "docs/reschedule.md", "schedule/readme.md", NAME] {
        b.write(path, "x\n");
    }
    b.git(&["add", "-A"]);
    assert_eq!(files::find(&b.repo, "SCHED", 9).unwrap(), ["src/alerts/schedule.ts", "src/alerts/schedule.test.ts", "docs/reschedule.md", "schedule/readme.md"]);
    assert_eq!(files::find(&b.repo, "alerts test", 9).unwrap(), ["src/alerts/schedule.test.ts"]);
    assert_eq!(files::find(&b.repo, "Ž", 9).unwrap(), [NAME]);
    assert!(files::find(&b.repo, " ", 9).unwrap().is_empty());
}

#[test]
fn follows_some_lines() {
    let lab = Lab::new();
    let b = story(&lab);
    b.write(NAME, &b.text(NAME).replace('9', "nine"));
    let nine = b.save("Nine");
    let find = |from: Option<ObjectId>, lines, most| files::line_history(&b.repo, NAME, from, lines, most, &Stop::default());
    let names = |lines| find(None, lines, 99).unwrap().0.into_iter().map(|(s, _)| s.summary).collect::<Vec<_>>();
    // what git says about them, under every name the file had
    for (first, last) in [(1, 1), (2, 2), (5, 5), (8, 9), (1, 9)] {
        let git = b.git(&["log", "-s", "--format=%s", &format!("-L{first},{last}:{NAME}")]);
        assert_eq!(names((first, last)), git.lines().collect::<Vec<_>>(), "{first} to {last}");
    }
    let (steps, more) = find(None, (8, 9), 99).unwrap();
    assert!(!more);
    let of = |name: &str| steps.iter().find(|s| s.0.summary == name).unwrap();
    let text = |name: &str| of(name).1.as_ref().unwrap().lines.iter().filter(|l| l.kind != LineKind::Gap).map(|l| format!("{:?} {} {} {}", l.kind, l.old_no, l.new_no, l.text)).collect::<Vec<_>>();
    assert_eq!(text("Nine"), ["Same 8 8 eight", "Removed 9 0 9", "Added 0 9 nine"]);
    assert_eq!((of("Make").0.kind, of("Make").0.path.as_str()), (ChangeKind::New, "a.txt"));
    let (some, more) = find(None, (8, 9), 1).unwrap();
    assert_eq!((some.len(), more, some[0].0.id.to_string()), (1, true, nine.clone()));

    // what isn't committed yet moves the lines, and an edited one is still the same line
    b.write(NAME, &format!("new\nnewer\n{}", b.text(NAME).replace("nine", "9!")));
    assert_eq!(names((11, 11)), names_at(&b, 9));
    assert_eq!(names((4, 4)), names_at(&b, 2));
    assert!(find(None, (1, 2), 99).unwrap_err().message.contains("aren't committed yet"));
    b.write("fresh.txt", "1\n");
    assert!(files::line_history(&b.repo, "fresh.txt", None, (1, 1), 9, &Stop::default()).is_err());
    // more lines than there are
    assert!(find(Some(ObjectId::from_hex(nine.as_bytes()).unwrap()), (500, 501), 9).is_err());
}

fn names_at(b: &Bench, line: u32) -> Vec<String> {
    b.git(&["log", "-s", "--format=%s", &format!("-L{line},{line}:{NAME}")]).lines().map(String::from).collect()
}

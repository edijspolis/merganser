//! Throwing single lines away, and pictures.

mod lab;

use lab::{Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::diff::{self, FileSum, LineKind};
use merganser_engine::git::ops::{self, Undo};
use merganser_engine::git::{commit, lines, stashes, status, FaultKind};

fn sum(b: &Bench, path: &str) -> FileSum {
    let all = status::read(&b.repo).unwrap().changes;
    all.into_iter().find(|c| c.sum.path == path).unwrap_or_else(|| panic!("{path} hasn't changed")).sum
}

/// Throws away the changed lines with these texts.
fn drop(b: &Bench, path: &str, texts: &[&str]) -> Undo {
    let sum = sum(b, path);
    let d = status::file(&b.repo, &sum, true, false).unwrap();
    let changed = d.lines.iter().filter(|l| matches!(l.kind, LineKind::Added | LineKind::Removed));
    let which: Vec<u32> = changed.enumerate().filter(|(_, l)| texts.contains(&format!("{}{}", if l.kind == LineKind::Added { "+" } else { "-" }, l.text).as_str())).map(|(n, _)| n as u32).collect();
    assert_eq!(which.len(), texts.len());
    lines::discard(&b.repo, &sum, &which, d.stamp).unwrap()
}

fn undo(b: &Bench, step: &Undo) {
    ops::undo(&b.repo, step, &Stop::default()).unwrap();
}

#[test]
fn takes_lines_back_and_puts_them_there_again() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "one\ntwo\nthree\nfour\n");
    b.save("First");
    let now = "one\nTWO\nthree\nfour\nfive\nsix";
    b.write("a.txt", now);
    let step = drop(&b, "a.txt", &["+five", "-two"]);
    assert_eq!(b.text("a.txt"), "one\ntwo\nTWO\nthree\nfour\nsix");
    undo(&b, &step);
    assert_eq!(b.text("a.txt"), now);
    drop(&b, "a.txt", &["-two", "+TWO", "+five", "+six"]);
    assert!(b.changes().is_empty());

    // a new file, with a name git would take for a pattern
    b.write("[n]ew.txt", "a\nb\nc\n");
    let step = drop(&b, "[n]ew.txt", &["+b"]);
    assert_eq!(b.text("[n]ew.txt"), "a\nc\n");
    b.write("[n]ew.txt", "something else\n");
    let fault = ops::undo(&b.repo, &step, &Stop::default()).unwrap_err();
    assert_eq!((fault.kind, b.text("[n]ew.txt").as_str()), (FaultKind::Stale, "something else\n"));
}

#[test]
fn what_is_staged_goes_along() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "1\n2\n3\n4\n5\n6\n7\n8\n9\n");
    b.save("First");
    b.write("a.txt", "1\nstaged\n2\n3\n4\n5\n6\n7\n8\n9\nalso staged\n");
    b.git(&["add", "a.txt"]);
    b.write("a.txt", "1\nstaged\n2\n3\n4\nnot staged\n5\n6\n7\n8\n9\nalso staged\n");
    let before = b.git(&["diff", "--cached"]);
    let step = drop(&b, "a.txt", &["+staged"]);
    assert_eq!(b.git(&["show", ":a.txt"]), "1\n2\n3\n4\n5\n6\n7\n8\n9\nalso staged");
    assert_eq!(b.text("a.txt"), "1\n2\n3\n4\nnot staged\n5\n6\n7\n8\n9\nalso staged\n");
    undo(&b, &step);
    assert_eq!(b.git(&["diff", "--cached"]), before);
    // the index of a file nobody staged stays as it is
    b.git(&["reset", "-q"]);
    drop(&b, "a.txt", &["+staged"]);
    assert_eq!(b.git(&["diff", "--cached"]), "");
}

#[test]
fn keeps_line_ends_and_permissions() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.git(&["config", "core.autocrlf", "true"]);
    b.write("a.txt", "one\r\ntwo\r\nthree\r\n");
    b.save("First");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(b.repo.root.join("a.txt"), std::fs::Permissions::from_mode(0o755)).unwrap();
    }
    b.write("a.txt", "one\r\nthree\r\nfour\r\n");
    drop(&b, "a.txt", &["-two"]);
    assert_eq!(b.text("a.txt"), "one\r\ntwo\r\nthree\r\nfour\r\n");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(b.repo.root.join("a.txt").metadata().unwrap().permissions().mode() & 0o777, 0o755);
    }
    // carriage returns that git keeps, too
    b.git(&["config", "core.autocrlf", "false"]);
    b.write("b.txt", "one\r\ntwo\r\n");
    b.save("Second");
    b.write("b.txt", "one\r\n");
    drop(&b, "b.txt", &["-two"]);
    assert_eq!(b.text("b.txt"), "one\r\ntwo\r\n");
}

#[test]
fn leaves_alone_what_it_cannot_take_apart() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "one\ntwo\n");
    b.write("gone.txt", "x\n");
    b.write("up.txt", "a\nb\n");
    b.write("moved.txt", "1\n2\n3\n4\n5\n6\n7\n8\n");
    b.save("First");
    // changed since the app looked
    b.write("a.txt", "one\nnew\ntwo\n");
    let (s, stamp) = (sum(&b, "a.txt"), b.pick("a.txt", &[]).stamp);
    b.write("a.txt", "one\nnewer\ntwo\n");
    assert_eq!(lines::discard(&b.repo, &s, &[0], stamp).unwrap_err().kind, FaultKind::Stale);
    assert_eq!(b.text("a.txt"), "one\nnewer\ntwo\n");
    assert!(lines::discard(&b.repo, &s, &[7], b.pick("a.txt", &[]).stamp).is_err());
    // deleted files come back whole
    std::fs::remove_file(b.repo.root.join("gone.txt")).unwrap();
    assert!(lines::discard(&b.repo, &sum(&b, "gone.txt"), &[0], b.pick("gone.txt", &[]).stamp).is_err());
    // a filter that writes files another way than git keeps them
    b.git(&["config", "filter.up.clean", "tr A-Z a-z"]);
    b.git(&["config", "filter.up.smudge", "tr a-z A-Z"]);
    b.write(".git/info/attributes", "up.txt filter=up\n");
    b.write("up.txt", "A\nB\nC\n");
    let fault = lines::discard(&b.repo, &sum(&b, "up.txt"), &[0], b.pick("up.txt", &[]).stamp).unwrap_err();
    assert!(fault.message.contains("another form") && b.text("up.txt") == "A\nB\nC\n", "{fault:?}");
    // a moved file stays where it is now
    b.git(&["mv", "moved.txt", "here.txt"]);
    b.write("here.txt", "1\n2\n3\n4\n5\n6\n7\n8\nmore\n");
    drop(&b, "here.txt", &["+more"]);
    assert_eq!(b.text("here.txt"), "1\n2\n3\n4\n5\n6\n7\n8\n");
    assert!(b.git(&["status", "--porcelain"]).contains("moved.txt -> here.txt"));
}

#[cfg(unix)]
#[test]
fn never_writes_through_a_link() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("real.txt", "a\n");
    std::os::unix::fs::symlink("nowhere", b.repo.root.join("link")).unwrap();
    b.save("First");
    std::fs::remove_file(b.repo.root.join("link")).unwrap();
    std::os::unix::fs::symlink("real.txt", b.repo.root.join("link")).unwrap();
    assert!(lines::discard(&b.repo, &sum(&b, "link"), &[0], b.pick("link", &[]).stamp).is_err());
    assert_eq!(b.text("real.txt"), "a\n");
}

#[test]
fn gives_both_versions_of_a_picture() {
    let png = |n: u8| [b"\x89PNG\r\n\x1a\n\0\0\0".as_slice(), &[n]].concat();
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.png", png(1));
    b.write("data.bin", b"\0\x01");
    let first = b.save("First");
    b.write("a.png", png(2));
    b.write("data.bin", b"\0\x02");
    let s = sum(&b, "a.png");
    let d = status::file(&b.repo, &s, false, false).unwrap();
    assert!(d.picture && d.note.is_some());
    assert_eq!(status::versions(&b.repo, &s).unwrap(), (Some(png(1)), Some(png(2))));
    assert!(!status::file(&b.repo, &sum(&b, "data.bin"), false, false).unwrap().picture);
    b.write("a.png", png(3));
    assert_ne!(status::file(&b.repo, &s, false, false).unwrap().stamp, d.stamp);
    // it can still be committed as a whole
    commit::commit(&b.repo, &[b.pick("a.png", &[])], "Second", false).unwrap();

    let lib = b.repo.gix().unwrap();
    let id = |s: &str| gix::ObjectId::from_hex(s.as_bytes()).unwrap();
    let (first, second) = (id(&first), id(&b.git(&["rev-parse", "HEAD"])));
    assert!(diff::in_commit(&lib, second, "a.png", false, false).unwrap().picture);
    assert_eq!(diff::versions(&lib, second, "a.png").unwrap(), (Some(png(1)), Some(png(3))));
    assert_eq!(diff::versions(&lib, first, "a.png").unwrap(), (None, Some(png(1))));

    b.write("new.png", png(4));
    let stash = ops::stash(&b.repo, "x").unwrap().unwrap();
    assert_eq!(stashes::versions(&b.repo.gix().unwrap(), stash, "new.png").unwrap(), (None, Some(png(4))));
}

//! Searching the history for code, and the files of an old commit, checked with git itself.

mod lab;

use gix::ObjectId;
use lab::{Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::dig::{dig, Find};
use merganser_engine::git::shelf::{self, ItemKind};
use merganser_engine::git::FaultKind;

fn all(b: &Bench) -> Vec<ObjectId> {
    b.git(&["rev-list", "--all"]).lines().map(|l| l.parse().unwrap()).collect()
}

fn found(b: &Bench, text: &str, exact: bool) -> Vec<Find> {
    dig(&b.repo, &all(b), text, exact, &Stop::default()).unwrap()
}

fn told(finds: &[Find]) -> Vec<String> {
    finds.iter().map(|f| format!("{} {}", f.title, f.places.iter().map(|p| format!("{} {}-{}", p.path, p.before, p.after)).collect::<Vec<_>>().join(", "))).collect()
}

#[test]
fn finds_the_same_commits_as_git() {
    let lab = Lab::new();
    let b = lab.sample();
    let mut some = 0;
    for text in ["LEAD_MINUTES", "import", "const", "wind", "}", "tide", "nobody wrote this", "\"", "=> "] {
        for exact in [true, false] {
            let mut args = vec!["log", "--all", "--format=%H", "-S", text];
            if !exact {
                args.push("-i");
            }
            let mut theirs: Vec<ObjectId> = b.git(&args).lines().map(|l| l.parse().unwrap()).collect();
            let mut ours: Vec<ObjectId> = found(&b, text, exact).iter().map(|f| f.id).collect();
            some += ours.len();
            theirs.sort();
            ours.sort();
            assert_eq!(ours, theirs, "{text}, {exact}");
        }
    }
    assert!(some > 30);
}

#[test]
fn tells_where_code_came_and_went() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let long = |s: &str| format!("{s}\n{}", "some more words that stay\n".repeat(20));
    b.write("one.txt", long("Žagata sleeps"));
    b.save("Bird comes");
    b.git(&["mv", "one.txt", "two.txt"]);
    b.save("Bird moves");
    b.write("two.txt", long("Žagata sleeps, Žagata wakes"));
    b.save("Bird wakes");
    b.write("two.txt", long("Žagata wakes, sleeps Žagata"));
    b.save("Bird turns");
    b.git(&["checkout", "-q", "-b", "side"]);
    b.write("three.txt", "žagata");
    b.save("Small bird");
    b.git(&["checkout", "-q", "main"]);
    b.write("four.txt", "x");
    b.save("Else");
    b.git(&["merge", "-q", "-m", "Join", "side"]);
    b.write("two.txt", long("nothing"));
    b.save("Bird goes");
    assert_eq!(told(&found(&b, "Žagata", true)), ["Bird goes two.txt 2-0", "Bird wakes two.txt 1-2", "Bird comes one.txt 0-1"]);
    assert_eq!(told(&found(&b, "ŽAGATA", false)), ["Bird goes two.txt 2-0", "Small bird three.txt 0-1", "Bird wakes two.txt 1-2", "Bird comes one.txt 0-1"]);
    assert!(found(&b, "ŽAGATA", true).is_empty());
    assert!(found(&b, "", true).is_empty());

    let stop = Stop::default();
    stop.stop();
    assert_eq!(dig(&b.repo, &all(&b), "x", true, &stop).unwrap_err().kind, FaultKind::Stopped);
}

#[test]
fn keeps_the_order_over_many_commits() {
    let lab = Lab::new();
    let b = lab.empty("a");
    for n in 0..80 {
        b.write("n.txt", format!("{n}\n{}", if n % 3 == 0 { "yes" } else { "no" }));
        b.save(&format!("Number {n}"));
    }
    let ours: Vec<_> = found(&b, "yes", true).iter().map(|f| f.id.to_string()).collect();
    assert_eq!(ours, b.git(&["log", "--format=%H", "-Syes"]).lines().collect::<Vec<_>>());
    assert!(ours.len() > 50);
}

#[test]
fn shows_the_files_of_an_old_commit() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("b.txt", "one\n\ttwo\n");
    b.write("A.md", "");
    b.write("deep/er/ž \"q\".rs", "fn main() {}");
    b.write("pic.png", b"\x89PNG\r\n\x1a\n\0\0rest");
    b.write("raw.bin", b"a\0b");
    #[cfg(unix)]
    std::os::unix::fs::symlink("b.txt", b.repo.root.join("link")).unwrap();
    let old = b.save("Old").parse().unwrap();
    b.write("b.txt", "new");
    std::fs::remove_dir_all(b.repo.root.join("deep")).unwrap();
    b.save("New");

    let names = |path: &str| -> Vec<_> { shelf::folder(&b.repo, old, path).unwrap().into_iter().map(|i| (i.name, i.kind, i.size)).collect() };
    #[cfg(unix)]
    assert_eq!(
        names(""),
        [("deep", ItemKind::Folder, 0), ("A.md", ItemKind::File, 0), ("b.txt", ItemKind::File, 9), ("link", ItemKind::Link, 0), ("pic.png", ItemKind::File, 14), ("raw.bin", ItemKind::File, 3)]
            .map(|(n, k, s)| (n.to_string(), k, s))
    );
    assert_eq!(names("deep/er"), [("ž \"q\".rs".to_string(), ItemKind::File, 12)]);
    assert_eq!(shelf::folder(&b.repo, old, "b.txt").unwrap_err().message, "The folder isn't there in this version.");
    assert_eq!(shelf::find(&b.repo, old, "DEEP Ž", 9).unwrap(), ["deep/er/ž \"q\".rs"]);
    assert_eq!(shelf::find(&b.repo, old, "b", 9).unwrap(), ["b.txt", "raw.bin"]);
    assert!(shelf::find(&b.repo, old, "er deep nothing", 9).unwrap().is_empty());

    let read = |path: &str| shelf::read(&b.repo, old, path, false).unwrap();
    let lines: Vec<_> = read("b.txt").lines.iter().map(|l| (l.new_no, l.text.clone())).collect();
    assert_eq!(lines, [(1, "one".to_string()), (2, "    two".to_string())]);
    assert_eq!(read("deep/er/ž \"q\".rs").lines.len(), 1);
    assert_eq!(read("A.md").note.as_deref(), Some("The file is empty."));
    assert_eq!(read("raw.bin").note.as_deref(), Some("Not a text file, 3 bytes."));
    #[cfg(unix)]
    assert_eq!(read("link").note.as_deref(), Some("A link to b.txt."));
    assert!(read("pic.png").picture);
    assert_eq!(shelf::picture(&b.repo, old, "pic.png").unwrap(), (None, Some(b"\x89PNG\r\n\x1a\n\0\0rest".to_vec())));
    assert_eq!(shelf::read(&b.repo, old, "no.txt", false).unwrap_err().message, "The file isn't there in this version.");
    assert!(shelf::read(&b.repo, old, "deep", false).is_err());

    let long = "x\n".repeat(9000);
    b.write("long.txt", &long);
    let now = b.save("Long").parse().unwrap();
    let cut = shelf::read(&b.repo, now, "long.txt", false).unwrap();
    assert_eq!(cut.lines.len() + cut.hidden as usize, 9000);
    assert!(cut.hidden > 0);
    assert_eq!(shelf::read(&b.repo, now, "long.txt", true).unwrap().lines.len(), 9000);
}

#[test]
fn saves_an_old_file() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write(".gitattributes", "*.win text eol=crlf\n");
    b.write("ž \"b\".txt", "old\n");
    b.write("a.win", "1\n2\n");
    b.write("run.sh", "#!/bin/sh\n");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(b.repo.root.join("run.sh"), std::fs::Permissions::from_mode(0o755)).unwrap();
    }
    let old = b.save("Old").parse().unwrap();
    b.write("ž \"b\".txt", "new\n");
    b.save("New");
    std::fs::create_dir(lab.path("out")).unwrap();
    let save = |path: &str, name: &str| {
        let (bytes, runs) = shelf::copy(&b.repo, old, path).unwrap();
        shelf::save(&bytes, runs, &lab.path("out").join(name)).unwrap();
        std::fs::read(lab.path("out").join(name)).unwrap()
    };
    assert_eq!(save("ž \"b\".txt", "copy.txt"), b"old\n");
    // over one that is there
    assert_eq!(save("a.win", "copy.txt"), b"1\r\n2\r\n");
    save("run.sh", "run.sh");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = |n: &str| std::fs::metadata(lab.path("out").join(n)).unwrap().permissions().mode() & 0o111;
        assert_ne!(mode("run.sh"), 0);
        assert_eq!(mode("copy.txt"), 0);
    }
    assert_eq!(std::fs::read_dir(lab.path("out")).unwrap().count(), 2, "nothing half finished stays");
    assert_eq!(b.text("ž \"b\".txt"), "new\n");
    let fault = shelf::save(b"x", false, &lab.path("nowhere/x.txt")).unwrap_err();
    assert_eq!(fault.message, "x.txt couldn't be saved.");
    assert!(shelf::copy(&b.repo, old, "nothing").is_err());
}

//! Two branches or commits next to each other.

mod lab;

use gix::ObjectId;
use lab::{Bench, Lab};
use merganser_engine::git::compare::{meet, Between, Only};

fn id(b: &Bench, name: &str) -> ObjectId {
    ObjectId::from_hex(b.git(&["rev-parse", &format!("{name}^{{commit}}")]).trim().as_bytes()).unwrap()
}

fn titles(o: &Only) -> Vec<&str> {
    o.commits.iter().map(|c| c.title.as_str()).collect()
}

/// `main` and `side` both went on after the first commit.
fn forked(lab: &Lab) -> Bench {
    let b = lab.empty("forked");
    b.write("a.txt", "one\ntwo\n");
    b.write("moved.txt", "these lines\nstay the same\nwhen the file\nmoves away\n");
    b.save("Start");
    b.git(&["branch", "-M", "main"]);
    b.git(&["switch", "-q", "-c", "side"]);
    b.write("a.txt", "one\ntwo\nthree\n");
    b.save("Three");
    b.git(&["mv", "moved.txt", "there.txt"]);
    b.save("Move it");
    b.git(&["switch", "-q", "main"]);
    b.write("b.txt", "main only\n");
    b.save("Main goes on");
    b
}

#[test]
fn tells_who_has_what() {
    let lab = Lab::new();
    let b = forked(&lab);
    let (main, side) = (id(&b, "main"), id(&b, "side"));
    let m = meet(&b.repo, main, side).unwrap();
    assert_eq!((m.base, m.left.count, m.right.count), (Some(id(&b, "main~1")), 1, 2));
    assert_eq!(titles(&m.left), ["Main goes on"]);
    let mut right = titles(&m.right);
    right.sort();
    assert_eq!(right, ["Move it", "Three"]);

    // one that lies behind the other, and one that is the same
    let m = meet(&b.repo, id(&b, "side~1"), side).unwrap();
    assert_eq!((m.base, m.left.count, m.right.count), (Some(id(&b, "side~1")), 0, 1));
    let m = meet(&b.repo, side, side).unwrap();
    assert_eq!((m.base, m.left.count, m.right.count), (Some(side), 0, 0));

    // nothing in common
    b.git(&["switch", "-q", "--orphan", "alone"]);
    b.write("c.txt", "c\n");
    b.save("Alone");
    let m = meet(&b.repo, main, id(&b, "alone")).unwrap();
    assert_eq!((m.base, m.left.count, m.right.count), (None, 2, 1));
    assert!(meet(&b.repo, main, ObjectId::from_hex(&[b'1'; 40]).unwrap()).is_err());
}

#[test]
fn shows_the_files_that_differ_as_git_does() {
    let lab = Lab::new();
    let b = forked(&lab);
    let lib = b.repo.gix().unwrap();
    let all = |from: &str, to: &str| {
        let read = Between::read(&lib, id(&b, from), id(&b, to)).unwrap();
        read.files().iter().map(|f| format!("{} {} +{} -{}", f.old_path.as_deref().unwrap_or("-"), f.path, f.added, f.removed)).collect::<Vec<_>>()
    };
    assert_eq!(all("main~1", "side"), ["- a.txt +1 -0", "moved.txt there.txt +0 -0"]);
    assert_eq!(all("main", "side"), ["- a.txt +1 -0", "- b.txt +0 -1", "moved.txt there.txt +0 -0"]);
    assert_eq!(all("side", "main"), ["- a.txt +0 -1", "- b.txt +1 -0", "there.txt moved.txt +0 -0"]);
    assert!(all("main", "main").is_empty());

    let read = Between::read(&lib, id(&b, "main"), id(&b, "side")).unwrap();
    let d = read.file(&lib, "a.txt", false, false).unwrap();
    assert_eq!(d.lines.iter().map(|l| (l.old_no, l.new_no, l.text.as_str())).collect::<Vec<_>>(), [(1, 1, "one"), (2, 2, "two"), (0, 3, "three")]);
    assert_eq!(read.versions(&lib, "b.txt").unwrap(), (Some(b"main only\n".to_vec()), None));
    assert!(read.file(&lib, "nothing.txt", false, false).is_err());
    assert!(read.is(id(&b, "main"), id(&b, "side")) && !read.is(id(&b, "side"), id(&b, "main")));
}

//! Looking for the commit that broke something.

mod lab;

use gix::ObjectId;
use lab::{Bench, Lab};
use merganser_engine::git::bisect::{self, Hunt, Mark};
use merganser_engine::git::repo::Doing;
use merganser_engine::git::{ops, FaultKind};

fn id(hex: &str) -> ObjectId {
    ObjectId::from_hex(hex.as_bytes()).unwrap()
}

/// Commits 1 to `n`, each with its number in a file.
fn count(b: &Bench, n: usize) -> Vec<ObjectId> {
    (1..=n)
        .map(|i| {
            b.write("n", format!("{i}\n"));
            id(&b.save(&i.to_string()))
        })
        .collect()
}

fn now(b: &Bench) -> Hunt {
    bisect::read(&b.repo).unwrap().unwrap()
}

/// Answers until it is found. Everything from the number on is broken.
fn hunt(b: &Bench, broken: usize) -> Hunt {
    for _ in 0..20 {
        let h = now(b);
        if h.found.is_some() || !h.either.is_empty() {
            return h;
        }
        let n: usize = b.text("n").trim().parse().unwrap();
        bisect::mark(&b.repo, h.at.unwrap(), if n >= broken { Mark::Broken } else { Mark::Works }, false).unwrap();
    }
    panic!("never found")
}

#[test]
fn finds_it() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let all = count(&b, 20);
    assert_eq!(bisect::read(&b.repo).unwrap(), None);
    bisect::start(&b.repo, all[0], all[19], false).unwrap();
    let h = now(&b);
    assert_eq!((h.home.as_str(), h.broken, h.works.clone(), h.left, h.back), ("main", Some(all[19]), vec![all[0]], 19, false));
    assert!((3..=5).contains(&h.steps), "{}", h.steps);
    assert_eq!(bisect::suspects(&b.repo, &h).unwrap().len(), 19);
    assert_eq!(b.look().doing, Some(Doing::Bisect));
    assert_eq!(ops::switch(&b.repo, "main", false, false).unwrap_err().kind, FaultKind::Unfinished);
    for broken in 2..=20 {
        let h = hunt(&b, broken);
        assert_eq!((h.found, bisect::suspects(&b.repo, &h).unwrap()), (Some(all[broken - 1]), vec![all[broken - 1]]));
        bisect::stop(&b.repo, false).unwrap();
        assert_eq!((b.git(&["branch", "--show-current"]).as_str(), b.look().doing), ("main", None));
        bisect::start(&b.repo, all[0], all[19], false).unwrap();
    }
}

#[test]
fn takes_answers_back() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let all = count(&b, 9);
    bisect::start(&b.repo, all[0], all[8], false).unwrap();
    let first = now(&b);
    bisect::mark(&b.repo, first.at.unwrap(), Mark::Works, false).unwrap();
    let second = now(&b);
    assert!(second.back && second.left < first.left);
    hunt(&b, 7);
    // from the end, too
    while now(&b).works.len() + usize::from(now(&b).broken != Some(all[8])) > 2 || now(&b).found.is_some() {
        bisect::back(&b.repo).unwrap();
    }
    assert_eq!(now(&b), second);
    bisect::back(&b.repo).unwrap();
    assert_eq!(now(&b), first);
    assert!(bisect::back(&b.repo).is_err());
    bisect::stop(&b.repo, false).unwrap();
    assert!(bisect::back(&b.repo).is_err() && bisect::stop(&b.repo, false).is_err());
}

#[test]
fn goes_around_what_cannot_be_tried() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let all = count(&b, 4);
    bisect::start(&b.repo, all[0], all[3], false).unwrap();
    while now(&b).either.is_empty() {
        bisect::mark(&b.repo, now(&b).at.unwrap(), Mark::Skip, false).unwrap();
    }
    let h = now(&b);
    assert_eq!((h.found, h.either.len(), h.skipped.len()), (None, 3, 2));
    bisect::stop(&b.repo, false).unwrap();
}

#[test]
fn puts_changes_aside_when_they_are_in_the_way() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let all = count(&b, 9);
    b.write("n", "mine\n");
    let stopped = bisect::start(&b.repo, all[0], all[8], false).unwrap_err();
    assert_eq!((stopped.kind, b.look().doing, b.git(&["branch", "--show-current"]).as_str()), (FaultKind::LocalChanges, None, "main"));
    bisect::start(&b.repo, all[0], all[8], true).unwrap();
    assert_eq!(b.look().stashes[0].name(), bisect::ASIDE);
    // the program that is tried may change files, too
    let h = now(&b);
    b.write("n", "built\n");
    assert_eq!(bisect::mark(&b.repo, h.at.unwrap(), Mark::Works, false).unwrap_err().kind, FaultKind::LocalChanges);
    bisect::mark(&b.repo, h.at.unwrap(), Mark::Works, true).unwrap();
    assert_ne!(now(&b).at, h.at);
    bisect::back(&b.repo).unwrap();
    assert_eq!((now(&b).at, now(&b).back), (h.at, false), "one answer, although git heard it twice");
    b.write("n", "built\n");
    assert_eq!(bisect::stop(&b.repo, false).unwrap_err().kind, FaultKind::LocalChanges);
    bisect::stop(&b.repo, true).unwrap();
    assert_eq!(b.text("n"), "9\n");
}

#[test]
fn says_when_it_makes_no_sense() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let all = count(&b, 3);
    for (works, broken) in [(2, 0), (1, 1)] {
        assert!(bisect::start(&b.repo, all[works], all[broken], false).is_err());
    }
    assert_eq!(b.look().doing, None);
}

#[test]
fn goes_on_with_one_from_the_terminal() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let all = count(&b, 9);
    b.git(&["bisect", "start", "--term-old", "fast", "--term-new", "slow"]);
    let h = now(&b);
    assert_eq!((h.broken, h.works.len(), h.left, h.back), (None, 0, 0, false));
    b.git(&["bisect", "slow"]);
    bisect::mark(&b.repo, all[0], Mark::Works, false).unwrap();
    assert_eq!((now(&b).broken, now(&b).works.clone(), now(&b).left), (Some(all[8]), vec![all[0]], 8));
    assert_eq!(hunt(&b, 4).found, Some(all[3]));
    bisect::back(&b.repo).unwrap();
    assert_eq!(hunt(&b, 4).found, Some(all[3]));
    bisect::stop(&b.repo, false).unwrap();
}

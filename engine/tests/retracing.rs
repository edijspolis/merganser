//! Where you have been.

mod lab;

use lab::{Bench, Lab};
use merganser_engine::git::been::{steps, What};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::ops;

fn been(b: &Bench, branch: Option<&str>) -> Vec<String> {
    let (all, _) = steps(&b.repo, branch, 100).unwrap();
    all.into_iter().map(|s| [format!("{:?}", s.what), s.from.unwrap_or_default(), s.name.unwrap_or_default(), s.title].join("|")).collect()
}

#[test]
fn tells_each_step_once() {
    let lab = Lab::new();
    let b = lab.empty("a");
    assert_eq!(been(&b, None), [] as [&str; 0]);
    for n in ["one", "two"] {
        b.write(n, n);
        b.save(n);
    }
    b.git(&["switch", "-q", "-c", "side", "HEAD~1"]);
    for n in ["x", "y"] {
        b.write(n, n);
        b.save(n);
    }
    b.git(&["rebase", "-q", "main"]);
    b.write("x", "changed");
    ops::stash(&b.repo, "aside").unwrap();
    b.git(&["commit", "-q", "--amend", "-m", "z"]);
    assert_eq!(been(&b, None), ["Amended|||z", "Rebased|||y", "Committed|||y", "Committed|||x", "Switched|main|side|one", "Committed|||two", "Committed|||one"]);
    assert_eq!(been(&b, Some("side")), ["Amended|||z", "Rebased|||y", "Committed|||y", "Committed|||x", "Started|HEAD~1||one"]);
    let (all, more) = steps(&b.repo, None, 3).unwrap();
    assert!(more && all.len() <= 3);
    let (all, _) = steps(&b.repo, None, 100).unwrap();
    assert_eq!((all[1].id, all[1].before), (all[0].before.unwrap(), Some(all[2].id)), "a rebase is one step");
    assert!(all.iter().all(|s| s.time > 1_700_000_000));
}

#[test]
fn knows_what_was_done_here() {
    let lab = Lab::new();
    let b = lab.sample();
    let first = ops::switch(&b.repo, "main", false, true).unwrap();
    assert_eq!(been(&b, None)[0], "Switched|storm-alerts|main|Show harbour depth in metres or feet");
    ops::merge(&b.repo, "offline-tables", false).unwrap();
    assert!(been(&b, None)[0].starts_with("Merged||offline-tables|"), "{:?}", been(&b, None));
    b.git(&["reset", "-q", "--hard", "HEAD~1"]);
    assert_eq!(steps(&b.repo, Some("main"), 9).unwrap().0[0].what, What::Moved);
    ops::undo(&b.repo, &first, &Stop::default()).unwrap();
    b.git(&["branch", "-m", "storm-alerts", "gales"]);
    assert_eq!(steps(&b.repo, Some("gales"), 9).unwrap().0[0].what, What::Renamed);
    assert_eq!(been(&b, Some("no-such-branch")), [] as [&str; 0]);
}

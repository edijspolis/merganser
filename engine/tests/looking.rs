//! Reading repositories.

mod lab;

use lab::{run, try_run, Lab};
use merganser_engine::git::diff::{self, ChangeKind, LineKind};
use merganser_engine::git::graph::{Graph, MISSING, OWN};
use merganser_engine::git::history::{MarkKind, Row, Sought};
use merganser_engine::git::repo::{self, Doing, Repo};
use merganser_engine::git::{chart, library, status, FaultKind, order};

/// Every line drawn from a commit must arrive at each of its parents.
fn lines_arrive(g: &Graph) {
    let mut open: Vec<(u32, u32, Vec<u32>)> = Vec::new(); // child, parent, lanes it may be on
    for row in 0..g.len() as u32 {
        let here = g.lanes[row as usize] as u32;
        open.retain(|(child, parent, lanes)| {
            if *parent != row {
                return true;
            }
            assert!(lanes.contains(&here), "the line from row {child} misses its parent at row {row}: on {lanes:?}, wanted {here}");
            false
        });
        for p in g.parents(row) {
            assert!(*p > row, "row {row} comes after its parent");
            if *p != MISSING {
                open.push((row, *p, vec![here]));
            }
        }
        let links: Vec<(u32, u32)> = g.links(row).iter().map(|l| (l & 255, l >> 8 & 255)).collect();
        for (_, _, lanes) in &mut open {
            // lanes past the drawn ones aren't kept
            if lanes.iter().any(|l| *l >= 32) {
                *lanes = (0..256).collect();
                continue;
            }
            let mut next: Vec<u32> = links.iter().filter(|(from, _)| lanes.contains(from)).map(|(_, to)| *to).collect();
            next.sort_unstable();
            next.dedup();
            *lanes = next;
        }
    }
    assert!(open.is_empty());
}

#[test]
fn the_sample_looks_like_the_design() {
    let lab = Lab::new();
    let b = lab.sample();
    let s = b.look();
    assert!(s.history.graph.complete);
    lines_arrive(&s.history.graph);
    let rows = s.history.read(0, 99);
    let lanes: Vec<(&str, u16)> = rows.iter().map(|r| (r.summary.as_str(), r.lane)).collect();
    assert_eq!(
        lanes,
        [
            ("Warn crews 40 minutes before the tide turns", 1),
            ("Show harbour depth in metres or feet", 0),
            ("Fit 30 days of tables on the phone", 2),
            ("Read gusts from the pier sensor", 1),
            ("Merge moon-phase-fix", 0),
            ("Fix the moon phase being a day late", 3),
            ("Download tide tables on first launch", 2),
            ("Add the storm alert screen", 1),
            ("Draw the tide curve three times faster", 0),
            ("Add a failing test for the new moon", 3),
            ("Keep tide tables in SQLite", 2),
            ("Release 2.4", 0),
            ("Pin a favourite harbour to the top", 0),
            ("Say low tide in Portuguese", 0),
            ("Start with the tides of one harbour", 0),
        ]
    );
    assert!(rows[0].here && rows[0].you && rows[0].mine && !rows[1].mine);
    assert_eq!(rows[1].author, "Tomas Reyes");
    let marks = |r: usize| rows[r].marks.iter().map(|m| (m.name.as_str(), m.kind)).collect::<Vec<_>>();
    assert_eq!(marks(0), [("storm-alerts", MarkKind::Local)]);
    assert_eq!(marks(1), [("main", MarkKind::Local)]);
    assert_eq!(marks(3), [("origin/storm-alerts", MarkKind::Remote)]);
    assert_eq!(marks(11), [("v2.4", MarkKind::Tag)]);

    let names: Vec<&str> = s.branches.iter().map(|b| b.name.as_str()).collect();
    assert_eq!(names, ["storm-alerts", "main", "offline-tables", "moon-phase-fix"]);
    let colors: Vec<u8> = s.branches.iter().map(|b| b.color).collect();
    assert_eq!(colors, [1, 0, 2, 3]);
    assert_eq!((s.branches[0].ahead, s.branches[0].behind, s.branches[1].fresh, s.branches[3].fresh), (1, 0, 4, 2));
    assert_eq!((s.remote.as_deref(), s.doing, s.hidden), (Some("origin"), None, 0));
    // your own past runs down lane 1 and then follows main
    assert!(s.history.graph.links(8).iter().any(|l| l & 0xff == 0 && l >> 24 == OWN));
}

#[test]
fn colours_stay_when_you_switch() {
    let lab = Lab::new();
    let b = lab.sample();
    b.look();
    b.git(&["stash", "-u", "-q"]);
    b.git(&["switch", "-q", "offline-tables"]);
    let s = b.look();
    let of = |n: &str| s.branches.iter().find(|b| b.name == n).unwrap().color;
    assert_eq!((of("storm-alerts"), of("main"), of("offline-tables"), of("moon-phase-fix")), (1, 0, 2, 3));
    assert_eq!((s.branches[0].name.as_str(), s.history.read(2, 1)[0].lane), ("offline-tables", 1));
    assert_eq!(s.stashes.len(), 1);
    lines_arrive(&s.history.graph);
}

#[test]
fn searches_messages_people_and_hashes() {
    let lab = Lab::new();
    let b = lab.sample();
    let h = b.look().history;
    assert_eq!(h.search("moon").unwrap().len(), 3);
    assert_eq!(h.search("MARA release").unwrap(), [11]);
    assert_eq!(h.search("oldest phone").unwrap(), [8], "the long part of a message counts too");
    assert_eq!(h.search(&h.graph.ids[4].to_string()[..8]).unwrap(), [4]);
    assert!(h.search("  ").unwrap().is_empty());
    assert_eq!(h.search("you tables").unwrap().len(), 0);
}

#[test]
fn finds_commits_by_author_time_and_file() {
    let lab = Lab::new();
    let b = lab.sample();
    let h = b.look().history;
    let find = |s: Sought| h.search_while(&s, || true).unwrap();
    let none = Sought::default;
    let all = h.read(0, 999);
    let rows = |f: &dyn Fn(usize) -> bool| (0..all.len()).filter(|r| f(*r)).map(|r| r as u32).collect::<Vec<_>>();
    let mara = find(Sought { author: "MARA lind".into(), ..none() });
    assert_eq!(mara, rows(&|r| all[r].author == "Mara Lindqvist"));
    assert!(!mara.is_empty());
    assert_eq!(find(Sought { author: "you".into(), ..none() }), rows(&|r| all[r].you));
    // a name in a message isn't who wrote it
    b.write("a.txt", "a");
    b.save("Thank Mara");
    let h2 = b.look().history;
    assert_eq!(h2.search_while(&Sought { author: "mara".into(), ..none() }, || true).unwrap().len(), mara.len());
    let (new, old) = (all[3].time, all[8].time);
    assert_eq!(find(Sought { since: Some(old), until: Some(new), ..none() }), rows(&|r| all[r].time >= old && all[r].time < new));

    // the same as git says, for every file there ever was
    let git = |args: &[&str]| b.git(args).lines().map(String::from).collect::<Vec<_>>();
    let mut files = git(&["log", "--all", "--format=", "--name-only"]);
    files.sort();
    files.dedup();
    files.retain(|f| !f.is_empty());
    assert!(files.len() > 5);
    let h = b.look().history;
    for f in &files {
        let mut theirs: Vec<u32> = git(&["log", "--branches", "--remotes", "--full-history", "-c", "--name-only", "--no-renames", "--format=%x01%H"]).join("\n").split('\u{1}').filter(|c| c.lines().skip(1).any(|l| l == f)).filter_map(|c| h.graph.row(&gix::ObjectId::from_hex(c.lines().next()?.as_bytes()).ok()?)).collect();
        theirs.sort_unstable();
        let ours: Vec<u32> = h.search_while(&Sought { file: f.clone(), ..none() }, || true).unwrap();
        // others may have this in their path, too
        if files.iter().filter(|o| o.to_lowercase().contains(&f.to_lowercase())).count() == 1 {
            assert_eq!(ours, theirs, "{f}");
        }
    }
    let count = |file: &str| h.search_while(&Sought { file: file.into(), ..none() }, || true).unwrap().len();
    assert!(count("src/") >= count("src/alerts/") && count("src/alerts/") > 0);
    assert_eq!((count("SRC\\Alerts\\"), count("src*sched*.ts"), count("sched*src")), (count("src/alerts/"), count("schedule"), 0));
    let both = h.search_while(&Sought { file: "schedule".into(), author: "you".into(), words: vec!["warn".into()], ..none() }, || true).unwrap();
    assert_eq!(both.len(), 1);
}

#[test]
fn counts_a_file_of_a_merge_only_when_the_merge_changed_it() {
    let lab = Lab::new();
    let b = lab.sample();
    b.git(&["stash", "-u", "-q"]);
    b.git(&["switch", "-q", "-c", "side"]);
    b.write("deep/er/side.txt", "side\n");
    b.save("Side");
    b.git(&["switch", "-q", "-"]);
    b.write("mine.txt", "mine\n");
    b.save("Mine");
    b.git(&["merge", "-q", "--no-commit", "--no-ff", "side"]);
    b.write("mine.txt", "mended\n");
    b.save("Merge side");
    b.git(&["rm", "-rq", "deep"]);
    b.save("Gone again");
    let h = b.look().history;
    let find = |file: &str| h.search_while(&Sought { file: file.into(), ..Sought::default() }, || true).unwrap().into_iter().map(|r| h.read(r, 1)[0].summary.clone()).collect::<Vec<_>>();
    assert_eq!(find("side.txt"), ["Gone again", "Side"]);
    assert_eq!(find("deep/er"), ["Gone again", "Side"]);
    assert_eq!(find("mine.txt"), ["Merge side", "Mine"]);
}

/// What git says about the files each commit changed, a merge only those that differ from every side.
fn told_by_git(b: &lab::Bench) -> Vec<(String, Vec<String>)> {
    let all = b.git(&["log", "--all", "--full-history", "-c", "--name-only", "--no-renames", "--root", "--format=%x01%H"]);
    all.split('\u{1}').skip(1).map(|c| (c.lines().next().unwrap().into(), c.lines().skip(1).filter(|l| !l.is_empty()).map(String::from).collect())).collect()
}

#[test]
fn finds_the_same_files_as_git_in_tangled_merges() {
    let lab = Lab::new();
    let b = lab.empty("tangle");
    let names = ["a", "a.b", "a/x", "a/y/z", "a-b/x", "ab", "c/d", "c/d/e", "c/d/f/g"];
    // always the same, but nobody has to think of the cases
    let mut dice = 7u32;
    let mut roll = |n: u32| {
        dice = dice.wrapping_mul(1_103_515_245).wrapping_add(12_345);
        (dice >> 16) % n
    };
    let blobs = ["one", "two"].map(|text| {
        b.write("text", text);
        b.git(&["hash-object", "-w", "text"])
    });
    let mut tips: Vec<String> = Vec::new();
    for n in 0..120 {
        // a tree with some of the files, where a folder may be a file elsewhere
b.git(&["read-tree", "--empty"]);
        let mut taken: Vec<&str> = Vec::new();
        let mut args = vec!["update-index".to_string(), "--add".into()];
        for name in names {
            let clash = |o: &&str| o.starts_with(&format!("{name}/")) || name.starts_with(&format!("{o}/"));
            if roll(3) > 0 && !taken.iter().any(clash) {
                taken.push(name);
                let mode = if roll(8) == 0 { "100755" } else { "100644" };
                args.extend(["--cacheinfo".into(), format!("{mode},{},{name}", blobs[roll(2) as usize])]);
            }
        }
        b.git(&args.iter().map(String::as_str).collect::<Vec<_>>());
        let tree = b.git(&["write-tree"]);
        let mut args = vec!["commit-tree".to_string(), tree, "-m".into(), format!("{n}")];
        for _ in 0..roll(4).min(tips.len() as u32) {
            let parent = tips[tips.len() - 1 - roll(tips.len().min(5) as u32) as usize].clone();
            if !args.contains(&parent) {
                args.extend(["-p".into(), parent]);
            }
        }
        tips.push(b.git(&args.iter().map(String::as_str).collect::<Vec<_>>()));
        b.git(&["update-ref", &format!("refs/heads/t{n}"), tips.last().unwrap()]);
    }
    // nothing is drawn beyond forty branches, so one has them all
    let mut args = vec!["commit-tree".to_string(), b.git(&["mktree"]), "-m".into(), "All".into()];
    tips.iter().for_each(|t| args.extend(["-p".into(), t.clone()]));
    let all = b.git(&args.iter().map(String::as_str).collect::<Vec<_>>());
    b.git(&["update-ref", "refs/heads/main", &all]);
    let theirs = told_by_git(&b);
    assert!(theirs.iter().filter(|t| !t.1.is_empty()).count() > 60);
    let check = |indexed: bool| {
        let fresh = lab.open("tangle");
        let h = fresh.look().history;
        assert_eq!(repo::index_of(&fresh.repo.gix().unwrap()).is_some(), indexed);
        // twice: the second time it remembers
        for name in names.iter().chain(&names) {
            let mut want: Vec<u32> = theirs.iter().filter(|t| t.1.iter().any(|f| f.contains(name))).map(|t| h.graph.row(&gix::ObjectId::from_hex(t.0.as_bytes()).unwrap()).unwrap()).collect();
            want.sort_unstable();
            let ours = h.search_while(&Sought { file: name.to_string(), ..Sought::default() }, || true).unwrap();
            assert_eq!(ours, want, "{name}, with the index: {indexed}");
        }
    };
    check(false);
    chart::write(&b.repo.root).unwrap();
    check(true);
}

#[test]
fn remembers_files_from_one_look_to_the_next() {
    let lab = Lab::new();
    let b = lab.sample();
    let count = |file: &str| b.look().history.search_while(&Sought { file: file.into(), ..Sought::default() }, || true).unwrap().len();
    let before = count("schedule");
    b.write("schedule/new.txt", "new\n");
    b.git(&["add", "schedule"]);
    b.git(&["commit", "-q", "-m", "New", "--", "schedule"]);
    assert_eq!((count("schedule"), count("schedule/new")), (before + 1, 1));
    // one that was stopped leaves nothing wrong behind
    let fresh = lab.sample();
    let h = fresh.look().history;
    assert!(h.search_while(&Sought { file: "schedule".into(), ..Sought::default() }, || false).is_err());
    assert_eq!(h.search_while(&Sought { file: "schedule".into(), ..Sought::default() }, || true).unwrap().len(), before + 1);
}

#[test]
fn has_git_write_its_index_for_a_long_history() {
    let lab = Lab::new();
    let b = lab.empty("long");
    let mut text = String::new();
    for n in 0..chart::WORTH + 50 {
        text += &format!("commit refs/heads/main\ncommitter T <t@example.com> {} +0000\ndata 1\nx\nM 644 inline f{}\ndata 4\n{:04}\n", 1_700_000_000 + n, n % 9, n % 9999);
    }
    std::fs::write(lab.path("stream"), text).unwrap();
    let done = std::process::Command::new("git").current_dir(&b.repo.root).args(["-c", "fastimport.unpackLimit=0", "fast-import", "--quiet"]).stdin(std::fs::File::open(lab.path("stream")).unwrap()).status().unwrap();
    assert!(done.success());
    b.git(&["reset", "-q", "--hard"]);
    let index = b.repo.root.join(".git/objects/info/commit-graphs/commit-graph-chain");
    // not when the settings are against it
    b.git(&["config", "gc.writeCommitGraph", "false"]);
    chart::write(&b.repo.root).unwrap();
    assert!(!index.exists());
    b.git(&["config", "--unset", "gc.writeCommitGraph"]);

    let first = b.rows();
    let pulse = b.repo.pulse();
    assert!(chart::tend(&b.repo));
    let start = std::time::Instant::now();
    while !index.exists() {
        assert!(start.elapsed().as_secs() < 60, "no index");
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    b.git(&["commit-graph", "verify"]);
    // it isn't a change in the repository, and there is nothing left to do
    assert_eq!(b.repo.pulse(), pulse);
    assert!(!chart::tend(&b.repo));
    let again = lab.open("long");
    let same = |a: &[Row], b: &[Row]| a.len() == b.len() && a.iter().zip(b).all(|(a, b)| (a.id, a.time, a.parents, a.lane) == (b.id, b.time, b.parents, b.lane));
    assert!(same(&first, &again.rows()));
    assert!(!chart::tend(&again.repo));

    // a commit that stands for another one is drawn, whatever the index says
    let (old, new) = (b.git(&["rev-parse", "HEAD~3"]), b.git(&["rev-parse", "HEAD~9"]));
    b.git(&["replace", &old, &new]);
    assert!(repo::index_of(&b.repo.gix().unwrap()).is_none());
}

#[test]
fn shows_a_commit() {
    let lab = Lab::new();
    let b = lab.sample();
    let h = b.look().history;
    let git = b.repo.gix().unwrap();
    let d = diff::detail(&git, Some(&h), h.graph.ids[1]).unwrap();
    assert_eq!((d.title.as_str(), d.author.as_str(), d.mine), ("Show harbour depth in metres or feet", "Tomas Reyes", false));
    let files: Vec<_> = d.files.iter().map(|f| (f.path.as_str(), f.added, f.removed)).collect();
    assert_eq!(files, [("src/alerts/schedule.ts", 2, 1), ("src/screens/Settings.tsx", 1, 0), ("src/units.ts", 4, 1)]);
    let f = diff::in_commit(&git, h.graph.ids[1], "src/units.ts", false, false).unwrap();
    let text: Vec<_> = f.lines.iter().map(|l| (l.kind, l.old_no, l.new_no, l.text.as_str())).collect();
    assert_eq!(text[2], (LineKind::Removed, 3, 0, "export const depth = (m) => m.toFixed(1) + \" m\";"));
    assert_eq!(text[3], (LineKind::Added, 0, 3, "export function depth(metres, unit) {"));
    assert!(!f.lines[3].spans.is_empty());

    // a merge shows what it brought in
    let merge = diff::detail(&git, Some(&h), h.graph.ids[4]).unwrap();
    assert_eq!(merge.parents.len(), 2);
    assert_eq!(merge.files.iter().map(|f| f.path.as_str()).collect::<Vec<_>>(), ["src/moon.ts", "test/moon.test.ts"]);
    assert!(diff::detail(&git, None, h.graph.ids[8]).unwrap().body.contains("21 ms"));
}

#[test]
fn agrees_with_git_about_commits() {
    let lab = Lab::new();
    let b = lab.sample();
    let (h, git) = (b.look().history, b.repo.gix().unwrap());
    for id in &h.graph.ids {
        let shown = b.git(&["show", "--first-parent", "--format=", "--numstat", &id.to_string()]);
        // the same files, but in the order that the app lists them in
        let mut shown: Vec<&str> = shown.lines().collect();
        shown.sort_by_cached_key(|l| order::by_path(l.rsplit('\t').next().unwrap()));
        let mine: Vec<String> = diff::detail(&git, None, *id).unwrap().files.iter().map(|f| format!("{}\t{}\t{}", f.added, f.removed, f.path)).collect();
        assert_eq!(mine, shown);
    }
}

#[test]
fn shows_what_changed() {
    let lab = Lab::new();
    let b = lab.sample();
    assert_eq!(b.changes(), ["New notes.txt +3 -0", "Edited src/alerts/sounds.ts +2 -2", "Edited src/chart/curve.ts +6 -3", "New src/chart/gusts.ts +10 -0"]);
    let s = status::read(&b.repo).unwrap();
    let f = status::file(&b.repo, &s.changes[2].sum, false, false).unwrap();
    assert_eq!(f.lines.iter().filter(|l| l.kind == LineKind::Added).count(), 6);
    assert_eq!(f.lines[1].text, "import { drawGusts } from \"./gusts\";");
    let new = status::file(&b.repo, &s.changes[3].sum, false, false).unwrap();
    assert!(new.lines.iter().all(|l| l.kind == LineKind::Added) && new.lines.len() == 10);
}

#[test]
fn half_staged_files_know_which_lines_are_staged() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("f.ts", (1..=30).map(|n| format!("line {n}\n")).collect::<String>());
    b.save("one");
    let text = b.text("f.ts");
    b.write("f.ts", text.replace("line 3\n", "line three\n"));
    b.git(&["add", "f.ts"]);
    b.write("f.ts", text.replace("line 3\n", "line three\n").replace("line 20\n", "line 20\nmore\nmore\n"));
    b.write("whole.ts", "x\n");
    b.git(&["add", "whole.ts"]);
    b.write("not.ts", "x\n");
    let s = status::read(&b.repo).unwrap();
    let seen: Vec<_> = s.changes.iter().map(|c| (c.sum.path.as_str(), c.staged, c.left_out.clone())).collect();
    assert_eq!(seen, [("f.ts", true, vec![2, 3]), ("not.ts", false, vec![]), ("whole.ts", true, vec![])]);
}

#[test]
fn knows_every_kind_of_change() {
    let lab = Lab::new();
    let b = lab.empty("a");
    for (path, text) in [
        ("gone.txt", "1\n2\n"),
        ("dir with space/ķēde.txt", "a\n"),
        ("old name.txt", "same\nsame\nsame\nsame\n"),
        ("pic.png", "\0\0"),
        ("untrack.txt", "x\n"),
        ("-dash.txt", "x\n"),
        ("put back.txt", "x\n"),
    ] {
        b.write(path, text);
    }
    b.save("one");
    std::fs::remove_file(b.repo.root.join("gone.txt")).unwrap();
    b.write("dir with space/ķēde.txt", "a\nb");
    b.git(&["mv", "old name.txt", "new name.txt"]);
    b.write("pic.png", "\0\0\0");
    b.git(&["rm", "-q", "--cached", "untrack.txt"]);
    b.write("-dash.txt", "y\n");
    b.write("put back.txt", "y\n");
    b.git(&["add", "put back.txt"]);
    b.write("put back.txt", "x\n");
    b.write("came and went.txt", "x\n");
    b.git(&["add", "came and went.txt"]);
    std::fs::remove_file(b.repo.root.join("came and went.txt")).unwrap();
    std::fs::create_dir_all(b.repo.root.join("inner")).unwrap();
    run(&b.repo.root.join("inner"), &["init", "-q"]);
    assert_eq!(
        b.changes(),
        ["Edited -dash.txt +1 -1", "Edited dir with space/ķēde.txt +1 -0", "Deleted gone.txt +0 -2", "Renamed new name.txt +0 -0 *", "Edited pic.png +0 -0", "Deleted untrack.txt +0 -1 *"]
    );
    let s = status::read(&b.repo).unwrap();
    for c in &s.changes {
        let f = status::file(&b.repo, &c.sum, false, false).unwrap();
        match c.sum.path.as_str() {
            "pic.png" => assert_eq!(f.note.as_deref(), Some("Not a text file. It went from 2 bytes to 3 bytes.")),
            "new name.txt" => assert_eq!((f.note.as_deref(), f.old_path.as_deref()), (Some("The file moved. Its content is the same."), Some("old name.txt"))),
            path => assert!(!f.lines.is_empty(), "{path}"),
        }
    }
}

#[test]
fn before_the_first_commit() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let s = b.look();
    assert_eq!((s.head.branch.as_deref(), s.head.id, s.branches.len(), s.history.graph.len()), (Some("main"), None, 0, 0));
    b.write("a.txt", "one\n");
    b.write("b.txt", "two\n");
    b.git(&["add", "b.txt"]);
    assert_eq!(b.changes(), ["New a.txt +1 -0", "New b.txt +1 -0 *"]);
    assert!(s.history.search("x").unwrap().is_empty());
}

#[test]
fn detached_shallow_and_linked() {
    let lab = Lab::new();
    let b = lab.sample();
    // a second folder of the same repository
    b.git(&["worktree", "add", "-q", lab.path("second").to_str().unwrap(), "main"]);
    let second = lab.open("second");
    assert_eq!(second.look().head.branch.as_deref(), Some("main"));
    assert!(second.look().stashes.is_empty());
    let before = second.repo.pulse();
    second.git(&["switch", "-q", "--detach", "v2.4"]);
    assert_ne!(second.repo.pulse(), before);
    let s = second.look();
    assert_eq!((s.head.branch.is_none(), s.branches.iter().any(|b| b.here)), (true, false));
    assert!(s.history.read(0, 99).iter().any(|r| r.here && r.marks.iter().any(|m| m.name == "HEAD")));
    lines_arrive(&s.history.graph);

    let server = format!("file://{}", lab.path("tidewatch-server.git").display());
    run(&lab.path("."), &["clone", "-q", "--depth=2", &server, "shallow"]);
    let s = lab.open("shallow").look();
    assert!(s.history.graph.len() < 6 && s.history.graph.complete, "{}", s.history.graph.len());
    assert_eq!(s.branches.len(), 1);
    lines_arrive(&s.history.graph);
}

#[test]
fn branches_that_only_the_server_has() {
    let lab = Lab::new();
    lab.sample();
    run(&lab.path("."), &["clone", "-q", "tidewatch-server.git", "copy"]);
    let s = lab.open("copy").look();
    let names: Vec<_> = s.branches.iter().map(|b| (b.name.as_str(), b.remote_only)).collect();
    assert_eq!(names, [("main", false), ("origin/offline-tables", true), ("origin/storm-alerts", true), ("origin/moon-phase-fix", true)]);
    let rows = s.history.read(0, 1);
    assert_eq!(rows[0].marks.iter().map(|m| m.name.as_str()).collect::<Vec<_>>(), ["main"], "origin/main says nothing new here");
}

#[test]
fn a_look_after_a_commit_agrees_with_a_fresh_one() {
    let lab = Lab::new();
    let b = lab.sample();
    b.look();
    b.save("Everything");
    let (again, fresh) = (b.look(), Repo::open(&b.repo.root).unwrap().snapshot(usize::MAX).unwrap());
    assert_eq!(again.history.graph.ids, fresh.history.graph.ids);
    assert_eq!(again.history.graph.lanes, fresh.history.graph.lanes);
    assert_eq!(again.history.graph.times, fresh.history.graph.times);
}

#[test]
fn a_cut_look_is_the_top_of_the_full_one() {
    let lab = Lab::new();
    let b = lab.sample();
    let (part, full) = (b.repo.snapshot(6).unwrap(), b.look());
    assert!(!part.history.graph.complete && full.history.graph.complete);
    assert_eq!(part.history.graph.ids[..], full.history.graph.ids[..6]);
    lines_arrive(&part.history.graph);
}

#[test]
fn odd_histories() {
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a", "1");
    b.save("one");
    // two roots, and a merge of three branches at once
    for name in ["x", "y", "z"] {
        b.git(&["switch", "-q", "-c", name, "main"]);
        b.write(name, name);
        b.save(name);
    }
    b.git(&["switch", "-q", "--orphan", "other"]);
    b.write("o", "o");
    b.save("Other root");
    b.git(&["switch", "-q", "main"]);
    b.git(&["merge", "-q", "--no-edit", "x", "y", "z"]);
    b.git(&["merge", "-q", "--no-edit", "--allow-unrelated-histories", "other"]);
    let s = b.look();
    assert_eq!(s.history.graph.len(), 7);
    assert!(s.history.read(0, 9).iter().any(|r| r.parents == 3));
    lines_arrive(&s.history.graph);
    for part in 1..7 {
        lines_arrive(&b.repo.snapshot(part).unwrap().history.graph);
    }
}

#[test]
fn random_histories_connect() {
    // builds commits straight in a stream, which is quick enough for a few thousand
    let lab = Lab::new();
    let mut seed = 11u64;
    let mut next = |n: u64| {
        seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
        (seed >> 33) % n
    };
    for round in 0..12 {
        let b = lab.empty(&format!("r{round}"));
        let mut stream = String::new();
        let mut tips: Vec<u64> = vec![0; 1 + next(9) as usize];
        for mark in 1..=300u64 {
            let at = next(tips.len() as u64) as usize;
            let time = 1_600_000_000 + mark as i64 * 60 - if next(20) == 0 { 90_000 } else { 0 };
            stream += &format!("commit refs/heads/b{at}\nmark :{mark}\ncommitter A <a@example.com> {time} +0000\ndata 1\nx\n");
            if tips[at] > 0 {
                stream += &format!("from :{}\n", tips[at]);
                let other = tips[next(tips.len() as u64) as usize];
                if next(4) == 0 && other > 0 && other != tips[at] {
                    stream += &format!("merge :{other}\n");
                }
            } else if let Some(from) = tips.iter().max().filter(|m| **m > 0 && round % 2 == 0) {
                stream += &format!("from :{from}\n");
            }
            stream += "\n";
            tips[at] = mark;
        }
        std::fs::write(lab.path("stream"), stream).unwrap();
        let ok = std::process::Command::new("git").current_dir(&b.repo.root).args(["fast-import", "--quiet"]).stdin(std::fs::File::open(lab.path("stream")).unwrap()).status().unwrap();
        assert!(ok.success());
        b.git(&["symbolic-ref", "HEAD", "refs/heads/b0"]);
        let s = b.look();
        assert_eq!(s.history.graph.len().to_string(), b.git(&["rev-list", "--count", "--all"]));
        lines_arrive(&s.history.graph);
        for part in [1, 7, 60, 200] {
            lines_arrive(&b.repo.snapshot(part).unwrap().history.graph);
        }
        for branch in &s.branches {
            let count = b.git(&["rev-list", "--count", &format!("HEAD..{}", branch.name)]);
            assert_eq!(branch.fresh.to_string(), count);
        }
    }
}

#[test]
fn says_what_is_wrong_with_a_folder() {
    let lab = Lab::new();
    std::fs::create_dir(lab.path("plain")).unwrap();
    let kind = |p: &str| Repo::open(&lab.path(p)).err().unwrap().kind;
    assert_eq!((kind("plain"), kind("missing")), (FaultKind::NotARepository, FaultKind::NotARepository));
    run(&lab.path("."), &["init", "-q", "--bare", "bare.git"]);
    assert_eq!(kind("bare.git"), FaultKind::NotARepository);
}

#[test]
fn finds_and_peeks() {
    let lab = Lab::new();
    lab.sample();
    lab.empty("deep/er/one");
    lab.empty("node_modules/hidden");
    let found = library::find(&lab.path("."), 3);
    let names: Vec<_> = found.iter().map(|p| p.file_name().unwrap().to_str().unwrap()).collect();
    assert_eq!(names, ["one", "tidewatch"]);
    let p = library::peek(&found[1]).unwrap();
    assert_eq!((p.name.as_str(), p.branch.as_deref(), p.ahead, p.behind, p.changes, p.doing), ("tidewatch", Some("storm-alerts"), 1, 0, 4, None));
    assert_eq!((p.rows.len(), p.rows[0].0), (15, 1));
    assert_eq!(library::peek(&found[0]).unwrap().rows.len(), 0);
}

#[test]
fn notices_what_is_under_way() {
    let lab = Lab::new();
    let b = lab.sample();
    b.git(&["stash", "-u", "-q"]);
    assert!(!try_run(&b.repo.root, &["merge", "main"]).0);
    assert_eq!(b.look().doing, Some(Doing::Merge));
    assert_eq!(status::read(&b.repo).unwrap().clashes, ["src/alerts/schedule.ts"]);
    b.git(&["merge", "--abort"]);
    assert!(!try_run(&b.repo.root, &["rebase", "main"]).0);
    assert_eq!(b.look().doing, Some(Doing::Rebase));
    assert!(matches!(diff::detail(&b.repo.gix().unwrap(), None, b.look().head.id.unwrap()).unwrap().files[0].kind, ChangeKind::Edited | ChangeKind::New));
}

#[test]
fn drawing_never_reads_from_the_disk() {
    let lab = Lab::new();
    let b = lab.sample();
    let first = b.look().history;
    assert!(first.rows(0, 99).iter().all(|r| !r.known && r.summary.is_empty() && !r.links.is_empty() | (r.parents == 0)));
    let read = first.read(0, 3);
    assert!(read.iter().all(|r| r.known && !r.summary.is_empty()));
    // the next look knows them already, even when the disk is gone
    let next = b.look().history;
    std::fs::rename(b.repo.git_dir.join("objects"), b.repo.git_dir.join("away")).unwrap();
    let rows = next.rows(0, 4);
    assert_eq!(rows.iter().map(|r| r.known).collect::<Vec<_>>(), [true, true, true, false]);
    assert_eq!(rows[0].summary, read[0].summary);
}

#[test]
fn a_search_ends_when_nobody_waits_for_it() {
    let lab = Lab::new();
    let b = lab.sample();
    let h = b.look().history;
    let moon = Sought { words: vec!["moon".into()], ..Sought::default() };
    assert_eq!(h.search_while(&moon, || false).unwrap_err().kind, merganser_engine::git::FaultKind::Stopped);
    assert_eq!(h.search_while(&moon, || true).unwrap().len(), 3);
}

#[test]
fn looking_for_changes_leaves_the_index_alone() {
    let lab = Lab::new();
    let b = lab.sample();
    b.git(&["stash", "-u", "-q"]);
    let files = b.git(&["ls-files"]);
    // with another time on them, git has to read them to see that nothing changed
    let touch = |ago: u64| {
        let time = std::time::SystemTime::now() - std::time::Duration::from_secs(ago);
        files.lines().for_each(|f| std::fs::File::options().write(true).open(b.repo.root.join(f)).unwrap().set_modified(time).unwrap());
    };
    let index = || std::fs::read(b.repo.git_dir.join("index")).unwrap();

    touch(500);
    let old = index();
    assert_eq!(b.changes(), [""; 0]);
    let once = index();
    assert_ne!(once, old, "the first time, git may write down that nothing changed");
    touch(300);
    assert_eq!(b.changes(), [""; 0]);
    assert_eq!(status::count(&b.repo).unwrap(), 0);
    assert_eq!(index(), once);
}

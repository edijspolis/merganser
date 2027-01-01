//! Repositories on a server: the real program answers, only ssh is pretended. The folder it would be mounted on is there
//! but empty, so whatever still looks at this computer finds nothing.

mod lab;

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use lab::{run, Lab, NOW};
use merganser_engine::api::library::*;
use merganser_engine::api::session::{open_session, Session};
use merganser_engine::api::types::*;
use merganser_engine::far::wire::{pack, receive, send, unpack, Opened, Reply, Say};
use merganser_engine::git::sample;

/// Everything about the server is in the environment, so one test at a time has it.
static ONE: std::sync::Mutex<()> = std::sync::Mutex::new(());

struct Far {
    lab: Lab,
    _one: std::sync::MutexGuard<'static, ()>,
}

const HOST: &str = "me@far.test";

/// The program without what is only for debuggers, as that is most of it.
fn program() -> &'static Path {
    static SMALL: std::sync::OnceLock<PathBuf> = std::sync::OnceLock::new();
    SMALL.get_or_init(|| {
        let to = Path::new(env!("CARGO_TARGET_TMPDIR")).join("merganser-server");
        let done = Command::new("strip").arg("-o").arg(&to).arg(env!("CARGO_BIN_EXE_merganser-server")).status();
        if done.is_ok_and(|s| s.success()) { to } else { env!("CARGO_BIN_EXE_merganser-server").into() }
    })
}

impl Far {
    fn new() -> Far {
        let one = ONE.lock().unwrap_or_else(|e| e.into_inner());
        let lab = Lab::new();
        for dir in ["server/home", "server/srv", "mount"] {
            std::fs::create_dir_all(lab.path(dir)).unwrap();
        }
        std::fs::write(lab.path("server/home/gitconfig"), "[user]\n\tname = Root\n\temail = root@far.test\n[init]\n\tdefaultBranch = main\n[protocol \"file\"]\n\tallow = always\n").unwrap();
        std::fs::write(lab.path("mounts"), format!("1 0 0:1 / / rw - ext4 /dev/sda rw\n2 1 0:2 / {} rw - fuse.sshfs {HOST}:{} rw\n", lab.path("mount").display(), lab.path("server/srv").display())).unwrap();
        std::env::set_var("PRETEND_SERVER", lab.path("server"));
        std::env::set_var("MERGANSER_MOUNTS", lab.path("mounts"));
        std::env::set_var("MERGANSER_SSH", Path::new(env!("CARGO_MANIFEST_DIR")).join("../tool/pretend/ssh"));
        std::env::set_var("MERGANSER_SERVER", program());
        use_server(HOST.into(), true);
        Far { lab, _one: one }
    }

    /// The sample project on the server, and an empty folder where it would be mounted.
    fn sample() -> Far {
        let far = Far::new();
        sample::create(&far.there(""), NOW).unwrap();
        std::fs::create_dir_all(far.here("tidewatch/lib")).unwrap();
        far
    }

    fn here(&self, name: &str) -> PathBuf {
        self.lab.path("mount").join(name)
    }

    fn there(&self, name: &str) -> PathBuf {
        self.lab.path("server/srv").join(name)
    }

    fn open(&self, name: &str) -> Session {
        let s = open_session(self.here(name).to_string_lossy().into_owned()).map_err(|p| format!("{} {}", p.message, p.detail)).unwrap();
        assert_eq!(s.server().as_deref(), Some("far.test"));
        s
    }

    fn calls(&self) -> usize {
        std::fs::read_to_string(self.lab.path("server/calls")).unwrap_or_default().lines().count()
    }

    fn program(&self) -> Vec<PathBuf> {
        std::fs::read_dir(self.lab.path("server/home/.cache/merganser")).into_iter().flatten().flatten().map(|e| e.path()).collect()
    }

    /// Ends the programs on the server, as a broken connection would.
    fn cut(&self) {
        let own = self.program().pop().unwrap();
        for p in std::fs::read_dir("/proc").unwrap().flatten() {
            if std::fs::read_link(p.path().join("exe")).is_ok_and(|e| e == own) {
                Command::new("kill").arg("-9").arg(p.file_name()).status().unwrap();
            }
        }
    }
}

impl Drop for Far {
    fn drop(&mut self) {
        use_server(HOST.into(), false);
    }
}

fn until(what: &str, mut done: impl FnMut() -> bool) {
    let start = Instant::now();
    while !done() {
        assert!(start.elapsed() < Duration::from_secs(10), "waited too long for {what}");
        std::thread::sleep(Duration::from_millis(10));
    }
}

fn tick(c: &ChangesInfo) -> Vec<TickedFile> {
    c.changes.iter().map(|c| TickedFile { path: c.file.path.clone(), left_out: c.left_out.clone(), stamp: c.stamp }).collect()
}

/// Everything a look says, to compare two of them.
fn all(s: &Session, limit: u32) -> String {
    let look = s.look(limit).unwrap();
    let count = look.state().commits;
    look.read_rows(0, count);
    format!("{:?}\n{:?}", look.state(), look.rows(0, count))
}

#[test]
fn shows_the_same_as_here() {
    let far = Far::sample();
    let (s, near) = (far.open("tidewatch"), open_session(far.there("tidewatch").to_string_lossy().into_owned()).unwrap());
    assert_eq!(near.server(), None);
    assert_eq!((s.name(), s.path()), ("tidewatch".into(), far.here("tidewatch").to_string_lossy().into_owned()));
    assert_eq!(all(&s, 5), all(&near, 5));
    assert_eq!(all(&s, 0), all(&near, 0));

    let (look, near_look) = (s.look(0).unwrap(), near.look(0).unwrap());
    assert!(look.rows(0, 5).iter().all(|r| r.known), "the first screen comes with its texts");
    let id = look.rows(3, 1)[0].id.clone();
    assert_eq!(look.row_of(id.clone()), Some(3));
    let sought = Sought { words: vec!["tide".into()], ..Sought::default() };
    assert_eq!(look.search(sought.clone(), false).unwrap(), near_look.search(sought, false).unwrap());
    let sought = Sought { author: "priya".into(), file: "src/".into(), ..Sought::default() };
    let found = look.search(sought.clone(), false).unwrap();
    assert!(!found.is_empty());
    assert_eq!(found, near_look.search(sought, false).unwrap());
    let info = s.commit_info(&look, id.clone()).unwrap();
    assert_eq!(format!("{info:?}"), format!("{:?}", near.commit_info(&near_look, id.clone()).unwrap()));
    let path = info.files[0].path.clone();
    let diff = |s: &Session| format!("{:?}", s.commit_diff(id.clone(), path.clone(), true, false).unwrap());
    assert_eq!(diff(&s), diff(&near));
    let ids: Vec<_> = look.rows(0, 99).into_iter().map(|r| r.id).collect();
    let code = |s: &Session, l| format!("{:?}", s.search_code(l, ids.clone(), "LEAD_MINUTES".into(), true).unwrap());
    assert_eq!(code(&s, &look), code(&near, &near_look));
    assert!(code(&s, &look).contains("schedule"));
    let shelf = |s: &Session| format!("{:?} {:?} {:?}", s.folder_at(id.clone(), "src".into()).unwrap(), s.find_files_at(id.clone(), "sched".into(), 9).unwrap(), s.file_at(id.clone(), path.clone(), false).unwrap());
    assert_eq!(shelf(&s), shelf(&near));
    // what ran there is known here
    s.commit_diff(id.clone(), path.clone(), true, false).unwrap();
    let ran = s.commands(false, 99).unwrap();
    assert!(ran.iter().all(|c| c.text.starts_with("git ")), "{ran:?}");
    // it is saved on this computer
    let to = far.lab.path("saved.ts");
    s.save_file(id.clone(), path.clone(), to.to_string_lossy().into_owned()).unwrap();
    assert_eq!(std::fs::read_to_string(to).unwrap(), std::fs::read_to_string(far.there("tidewatch").join(&path)).unwrap());
    assert_eq!(format!("{:?}", s.changes().unwrap()), format!("{:?}", near.changes().unwrap()));
    assert_eq!(format!("{:?}", s.blame(&look, path.clone(), None, true).unwrap()), format!("{:?}", near.blame(&near_look, path, None, true).unwrap()));
    assert_eq!(s.here().unwrap(), near.here().unwrap());
    assert_eq!(far.calls(), 1, "all of it goes over one connection");
}

#[test]
fn sends_only_what_is_new_in_a_look() {
    let far = Far::sample();
    let s = far.open("tidewatch");
    all(&s, 0);
    std::fs::write(far.there("tidewatch/new.txt"), "x\n").unwrap();
    run(&far.there("tidewatch"), &["add", "new.txt"]);
    run(&far.there("tidewatch"), &["commit", "-qm", "On top"]);
    run(&far.there("tidewatch"), &["branch", "side", "HEAD~3"]);
    let near = open_session(far.there("tidewatch").to_string_lossy().into_owned()).unwrap();
    let (a, b) = (s.look(0).unwrap(), near.look(0).unwrap());
    let n = b.state().commits;
    b.read_rows(0, n);
    // only the colours go by the order in which branches turned up
    let plain = |rows: Vec<CommitRow>| rows.into_iter().map(|r| (r.id, r.summary, r.author, r.mine, r.lane, r.parents, r.refs.into_iter().map(|r| r.name).collect::<Vec<_>>())).collect::<Vec<_>>();
    a.read_rows(0, n);
    assert_eq!(plain(a.rows(0, n)), plain(b.rows(0, n)));
    assert_eq!(a.rows(0, 1)[0].summary, "On top");
}

#[test]
fn changes_things_there_as_you() {
    let far = Far::sample();
    let s = far.open("tidewatch");
    let before = s.here().unwrap();
    let made = s.commit(tick(&s.changes().unwrap()), "From afar".into(), false).unwrap();
    let dir = far.there("tidewatch");
    // the sample has a name and address of its own, and those count
    assert_eq!(run(&dir, &["log", "-1", "--format=%s %ae"]).trim(), format!("From afar {}", run(&dir, &["config", "user.email"]).trim()));
    s.undo(made.undo.unwrap()).unwrap();
    assert_eq!(s.here().unwrap(), before);

    s.set_identity("x".into(), "x@y".into(), false).unwrap();
    assert_eq!(run(&dir, &["config", "--local", "user.email"]).trim(), "x@y");
    let who = git_identity(Some(s.path())).unwrap();
    assert_eq!((who.email.as_str(), who.own), ("x@y", true));
    s.set_identity("".into(), "".into(), false).unwrap();
    s.commit(tick(&s.changes().unwrap()), "Again".into(), false).unwrap();
    assert_eq!(run(&dir, &["log", "-1", "--format=%an %ae %ce"]).trim(), "Tester tester@example.com tester@example.com", "not the one of the server");
    assert!(s.look(5).unwrap().rows(0, 1)[0].you);
    let who = git_identity(Some(s.path())).unwrap();
    assert_eq!((who.email.as_str(), who.own), ("tester@example.com", false));

    s.new_branch("afar".into(), None).unwrap();
    s.switch_branch("main".into(), false, false).unwrap();
    assert_eq!(s.here().unwrap().0.as_deref(), Some("main"));
    // files that others have to read stay readable
    let mode = std::os::unix::fs::PermissionsExt::mode(&std::fs::metadata(if dir.join(".git/reftable").is_dir() { dir.join(".git/reftable/tables.list") } else { dir.join(".git/refs/heads/afar") }).unwrap().permissions());
    assert_eq!(mode & 0o044, 0o044 & !umask());
}

fn umask() -> u32 {
    let out = Command::new("sh").args(["-c", "umask"]).output().unwrap().stdout;
    u32::from_str_radix(String::from_utf8_lossy(&out).trim(), 8).unwrap()
}

#[test]
fn talks_to_other_servers_from_there() {
    let far = Far::sample();
    let dir = far.there("tidewatch");
    run(&far.there(""), &["init", "-q", "--bare", "hub.git"]);
    let s = far.open("tidewatch");
    if let Some(r) = s.remotes().unwrap().first() {
        s.remove_remote(r.name.clone()).unwrap();
    }
    s.add_remote("origin".into(), far.there("hub.git").to_string_lossy().into_owned()).unwrap();
    s.push().unwrap();
    let branch = s.here().unwrap().0.unwrap();
    assert_eq!(run(&far.there("hub.git"), &["rev-parse", &branch]), run(&dir, &["rev-parse", "HEAD"]));
    s.fetch().unwrap();
    s.fetch_quietly().unwrap();
    let p = s.push_to("nowhere".into()).unwrap_err();
    assert!(!p.message.is_empty());
}

#[test]
fn tells_how_far_a_push_is_and_stops_it() {
    let far = Far::sample();
    run(&far.there(""), &["init", "-q", "--bare", "hub.git"]);
    let hook = far.there("hub.git/hooks/pre-receive");
    std::fs::write(&hook, "#!/bin/sh\necho 'Updating files:  50% (1/2)' >&2\nsleep 2\n").unwrap();
    std::fs::set_permissions(&hook, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    let s = far.open("tidewatch");
    s.add_remote("hub".into(), far.there("hub.git").to_string_lossy().into_owned()).unwrap();
    std::thread::scope(|t| {
        let work = t.spawn(|| s.push_to("hub".into()));
        until("the progress to arrive", || s.progress() > 0.9);
        s.stop();
        assert!(matches!(work.join().unwrap().unwrap_err().kind, ProblemKind::Stopped));
    });
}

/// A web server that turns everyone away, and remembers who came.
fn closed_door() -> (String, std::sync::Arc<std::sync::Mutex<Vec<String>>>) {
    use std::io::{BufRead, BufReader, Write};
    let door = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let (address, heard) = (format!("http://{}", door.local_addr().unwrap()), std::sync::Arc::<std::sync::Mutex<Vec<String>>>::default());
    let log = heard.clone();
    std::thread::spawn(move || {
        for mut s in door.incoming().flatten() {
            let lines = BufReader::new(s.try_clone().unwrap()).lines().map_while(Result::ok).take_while(|l| !l.is_empty());
            log.lock().unwrap().extend(lines.filter(|l| l.to_lowercase().starts_with("authorization")));
            let _ = s.write_all(b"HTTP/1.1 401 No\r\nWWW-Authenticate: Basic realm=\"x\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        }
    });
    (address, heard)
}

#[test]
fn a_password_goes_only_where_it_was_asked_for() {
    let far = Far::sample();
    let (address, heard) = closed_door();
    let (s, near) = (far.open("tidewatch"), open_session(far.there("tidewatch").to_string_lossy().into_owned()).unwrap());
    s.add_remote("web".into(), format!("{address}/x.git")).unwrap();
    let ask = s.fetch_remote("web".into()).unwrap_err().ask.expect("it wants to know who we are");
    assert_eq!((ask.server.clone(), ask.wrong), (address.clone(), false));

    sign_in(ask.server.clone(), "ann".into(), "secret".into(), false).unwrap();
    // git on this computer doesn't get to know it
    assert!(!near.fetch_remote("web".into()).unwrap_err().ask.unwrap().wrong);
    assert!(heard.lock().unwrap().is_empty());
    let ask = s.fetch_remote("web".into()).unwrap_err().ask.unwrap();
    assert!(ask.wrong && heard.lock().unwrap().len() == 1);
    // what was wrong is forgotten
    assert!(!s.fetch_remote("web".into()).unwrap_err().ask.unwrap().wrong);

    // now this computer asks, and the server doesn't hear of it
    near.fetch_remote("web".into()).unwrap_err();
    sign_in(ask.server, "bob".into(), "other".into(), false).unwrap();
    let before = heard.lock().unwrap().len();
    assert!(!s.fetch_remote("web".into()).unwrap_err().ask.unwrap().wrong);
    assert_eq!(heard.lock().unwrap().len(), before);
}

#[test]
fn comes_back_after_the_connection_breaks() {
    let far = Far::sample();
    let s = far.open("tidewatch");
    let look = s.look(0).unwrap();
    let step = s.new_branch("one".into(), None).unwrap();
    let pulse = s.pulse();
    std::fs::write(far.lab.path("server/down"), "").unwrap();
    far.cut();
    until("the end of the connection", || s.cut_off());
    let p = s.changes().unwrap_err();
    assert!(matches!(p.kind, ProblemKind::Offline), "{p:?}");
    assert_eq!(p.message, "far.test can't be reached.");
    assert_eq!(s.pulse(), pulse, "nothing is known, so nothing seems to change");
    assert!(look.rows(0, 3)[0].known, "what is on screen stays");
    let calls = far.calls();
    for _ in 0..20 {
        s.changes().unwrap_err();
    }
    assert_eq!(far.calls(), calls, "it doesn't knock again and again");

    std::fs::remove_file(far.lab.path("server/down")).unwrap();
    reach_server(HOST.into()).unwrap();
    assert_ne!(s.pulse(), pulse, "everything may have changed meanwhile");
    assert!(!s.cut_off());
    let id = look.rows(0, 1)[0].id.clone();
    s.commit_info(&look, id).unwrap();
    let other = s.new_branch("two".into(), None).unwrap();
    assert_ne!(step, other);
    assert_eq!(s.undo(step).unwrap_err().message, "That can't be undone any more.");
    assert_eq!(s.here().unwrap().0.as_deref(), Some("two"));
    s.undo(other).unwrap();
}

#[test]
fn a_change_ends_well_without_the_app() {
    let far = Far::sample();
    let dir = far.there("tidewatch");
    let hook = dir.join(".git/hooks/pre-commit");
    std::fs::create_dir_all(hook.parent().unwrap()).unwrap();
    std::fs::write(&hook, "#!/bin/sh\ntouch started\nsleep 1\n").unwrap();
    std::fs::set_permissions(&hook, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    let near = open_session(dir.to_string_lossy().into_owned()).unwrap();
    let files = tick(&near.changes().unwrap());
    let mut server = Command::new(env!("CARGO_BIN_EXE_merganser-server")).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap();
    let (mut to, mut from) = (server.stdin.take().unwrap(), server.stdout.take().unwrap());
    let mut ask = |session, what: &str, args| send(&mut to, &Say::Ask { ticket: 1, session, what: what.into(), args }).unwrap();
    ask(0, "open", pack(&(&dir, pack(&0u32).unwrap())).unwrap());
    assert!(matches!(receive(&mut from).unwrap(), Reply::Hello(_)));
    let Reply::Answer { result: Ok(opened), .. } = receive(&mut from).unwrap() else { panic!("it opens") };
    ask(unpack::<Opened>(&opened).unwrap().session, "commit", pack(&(files, "Slow", false)).unwrap());
    until("the commit to begin", || dir.join("started").exists());
    drop((to, from));
    assert!(server.wait().unwrap().success());
    assert_eq!(run(&dir, &["log", "-1", "--format=%s"]).trim(), "Slow");
    assert!(!dir.join(".git/index.lock").exists());
}

#[test]
fn works_here_when_the_server_is_away() {
    let far = Far::new();
    sample::create(&far.here(""), NOW).unwrap();
    std::fs::write(far.lab.path("server/down"), "").unwrap();
    let path = far.here("tidewatch").to_string_lossy().into_owned();
    let s = open_session(path.clone()).unwrap();
    assert_eq!((s.server(), s.apart().unwrap().message), (None, "far.test can't be reached.".into()));
    assert!(peek_repository(path).is_ok());
    assert_eq!(far.calls(), 1);
}

#[test]
fn finds_its_way_between_folders() {
    let far = Far::sample();
    assert_eq!(server_of(far.here("tidewatch").to_string_lossy().into_owned()).as_deref(), Some(HOST));
    assert_eq!(server_of(far.there("tidewatch").to_string_lossy().into_owned()), None);
    std::fs::create_dir_all(far.there("tidewatch/lib")).unwrap();
    assert_eq!(far.open("tidewatch/lib").path(), far.here("tidewatch").to_string_lossy(), "a folder inside leads to the repository");
    assert_eq!(find_repositories(far.here("").to_string_lossy().into_owned(), 3), [far.here("tidewatch").to_string_lossy()]);
    assert_eq!(peek_repository(far.here("tidewatch").to_string_lossy().into_owned()).unwrap().name, "tidewatch");
    std::fs::create_dir_all(far.there("fresh")).unwrap();
    let fresh = far.here("fresh").to_string_lossy().into_owned();
    assert!(matches!(open_session(fresh.clone()).err().unwrap().kind, ProblemKind::NotARepository));
    start_repository(fresh.clone()).unwrap();
    assert!(far.there("fresh/.git").exists() && !far.here("fresh/.git").exists());
    assert_eq!(far.open("fresh").look(0).unwrap().state().commits, 0);
    trust_folder(fresh).unwrap();
    assert!(std::fs::read_to_string(far.lab.path("server/home/gitconfig")).unwrap().contains("srv/fresh"));
}

#[test]
fn leaves_nothing_behind() {
    let far = Far::sample();
    let s = far.open("tidewatch");
    let [own] = &far.program()[..] else { panic!("one program, no unfinished ones") };
    assert_eq!(std::os::unix::fs::PermissionsExt::mode(&std::fs::metadata(own).unwrap().permissions()) & 0o777, 0o700);
    assert!(s.changes().is_ok());
    leave_server(HOST.into()).unwrap();
    assert!(!far.lab.path("server/home/.cache/merganser").exists());
    // the open repository goes on until it is closed
    assert!(s.changes().is_ok());
    assert!(open_session(far.here("tidewatch").to_string_lossy().into_owned()).is_err(), "git runs here again, where nothing is");
}

#[test]
fn takes_a_pull_request_there() {
    let far = Far::sample();
    let (s, there) = (far.open("tidewatch"), far.there("tidewatch"));
    run(&there, &["stash", "-u", "-q"]);
    run(&there, &["push", "-q", "origin", "main:refs/pull/7/head"]);
    let taken = s.take_request("origin".into(), "refs/pull/7/head".into(), "moon-7".into()).map_err(|p| p.message).unwrap();
    assert_eq!((taken.name.as_str(), taken.made, run(&there, &["branch", "--show-current"]).trim()), ("moon-7", true, "moon-7"));
    s.undo(taken.undo.unwrap()).map_err(|p| p.message).unwrap();
    assert_eq!(run(&there, &["branch", "--show-current"]).trim(), "storm-alerts");
}

#[test]
fn looks_for_what_broke_there() {
    let far = Far::sample();
    let dir = far.there("tidewatch");
    run(&dir, &["stash", "-u", "-q"]);
    let s = far.open("tidewatch");
    let ids: Vec<String> = run(&dir, &["rev-list", "--first-parent", "HEAD"]).lines().map(String::from).collect();
    s.start_hunt(ids[4].clone(), ids[0].clone(), false).unwrap();
    let look = s.look(0).unwrap();
    let h = s.hunt(&look).unwrap().unwrap();
    assert!(h.left > 1 && h.rows.len() == h.left as usize);
    s.mark_hunt(h.at.unwrap(), HuntMark::Works, false).unwrap();
    s.back_hunt().unwrap();
    s.stop_hunt(false).unwrap();
    assert!(s.hunt(&s.look(0).unwrap()).unwrap().is_none());
    let been = s.been(&look, None, 50).unwrap();
    assert!(!been.steps.is_empty());
}

#[test]
fn has_several_folders_there() {
    let far = Far::sample();
    let s = far.open("tidewatch");
    let made = s.add_tree("offline-tables".into(), false, false, far.here("tidewatch-other").to_string_lossy().into_owned()).unwrap();
    assert_eq!(made, far.here("tidewatch-other").to_string_lossy());
    assert!(far.there("tidewatch-other/.git").exists());
    let all = s.trees().unwrap();
    assert_eq!(all.iter().map(|t| t.near.clone().unwrap()).collect::<Vec<_>>(), [far.here("tidewatch"), far.here("tidewatch-other")].map(|p| p.to_string_lossy().into_owned()));
    std::fs::create_dir_all(far.here("tidewatch-other")).unwrap();
    assert_eq!(far.open("tidewatch-other").here().unwrap().0.as_deref(), Some("offline-tables"));
    let p = s.add_tree("main".into(), false, false, far.lab.path("near").to_string_lossy().into_owned()).unwrap_err();
    assert!(p.message.contains("Choose a folder on far.test"), "{p:?}");
    std::fs::write(far.there("tidewatch-other/new.txt"), "x").unwrap();
    let path = all[1].path.clone();
    assert_eq!(s.tree_stake(path.clone()).unwrap().changed, ["new.txt"]);
    // what goes on there can be seen from here
    let busy = s.busy_trees().unwrap();
    assert_eq!(busy.iter().map(|w| (w.tree.near.clone().unwrap(), w.changed)).collect::<Vec<_>>(), [(made.clone(), 1)]);
    let look = s.look(0).unwrap();
    let r = s.tree_review(&look, path.clone()).unwrap();
    let new = r.files.iter().find(|f| f.path == "new.txt").unwrap().clone();
    assert_eq!((r.open, r.count > 0, r.since.is_some()), (1, true, true));
    assert_eq!(s.tree_diff(path.clone(), r.since.clone(), new.clone(), false, false).unwrap().lines.len(), 1);
    assert!(s.tree_pictures(path.clone(), r.since, new).is_ok());
    assert!(!busy[0].same);
    assert_eq!(s.peek_request("origin".into(), "refs/heads/x".into(), "main".into(), String::new()).unwrap_err().message, "That isn't a pull request.");
    assert!(s.remove_tree(path, true, false).unwrap());
    assert!(!far.there("tidewatch-other").exists());
}

#[test]
fn downloads_submodules_there() {
    let far = Far::sample();
    run(&far.there(""), &["init", "-q", "part"]);
    std::fs::write(far.there("part/x"), "x").unwrap();
    run(&far.there("part"), &["add", "x"]);
    run(&far.there("part"), &["commit", "-qm", "x"]);
    run(&far.there("tidewatch"), &["submodule", "--quiet", "add", far.there("part").to_str().unwrap(), "part"]);
    run(&far.there("tidewatch"), &["commit", "-qm", "With a part"]);
    run(&far.there("tidewatch"), &["submodule", "--quiet", "deinit", "-f", "part"]);
    let s = far.open("tidewatch");
    assert!(s.look(1).unwrap().state().parts);
    assert_eq!(s.parts().unwrap()[0].at, None);
    s.update_parts(vec!["part".into()]).unwrap();
    let p = s.parts().unwrap().remove(0);
    assert!(p.at.is_some() && p.at == p.wanted);
    assert!(far.there("tidewatch/part/x").exists());
}

#[test]
fn keeps_big_files_there() {
    let far = Far::sample();
    if !merganser_engine::git::big::installed() {
        return;
    }
    let s = far.open("tidewatch");
    s.track_big("*.bin".into()).unwrap();
    std::fs::write(far.there("tidewatch/a.bin"), vec![7; 5000]).unwrap();
    run(&far.there(""), &["init", "-q", "--bare", "hub.git"]);
    for args in [&["remote", "set-url", "origin", far.there("hub.git").to_str().unwrap()][..], &["add", "a.bin", ".gitattributes"], &["commit", "-qm", "Big"], &["push", "-q", "origin", "HEAD"]] {
        run(&far.there("tidewatch"), args);
    }
    assert!(s.look(1).unwrap().state().big);
    let all = s.big().unwrap();
    assert_eq!((all.installed, all.files.len(), all.files[0].size, all.files[0].here), (true, 1, 5000, true));
    std::fs::remove_dir_all(far.there("tidewatch/.git/lfs/objects")).unwrap();
    std::fs::remove_file(far.there("tidewatch/a.bin")).unwrap();
    run(&far.there("tidewatch"), &["-c", "lfs.fetchexclude=*", "checkout", "--", "a.bin"]);
    assert_eq!(s.big_missing().unwrap().len(), 1);
    s.download_big(vec![]).unwrap();
    assert!(s.big_missing().unwrap().is_empty());
    assert_eq!(std::fs::read(far.there("tidewatch/a.bin")).unwrap().len(), 5000);
    assert_eq!(s.old_big().unwrap().count, 0);
}

#[test]
fn reads_longer_hashes_there() {
    let far = Far::new();
    for dir in [far.there("long"), far.here("long")] {
        std::fs::create_dir_all(dir).unwrap();
    }
    run(&far.there("long"), &["init", "-q", "--object-format=sha256"]);
    for n in 0..3 {
        run(&far.there("long"), &["commit", "-q", "--allow-empty", "-m", &format!("Commit {n}")]);
    }
    let (s, near) = (far.open("long"), open_session(far.there("long").to_string_lossy().into_owned()).unwrap());
    let here = all(&s, 0);
    assert_eq!(here, all(&near, 0));
    assert!(here.contains("Commit 0") && here.contains(&run(&far.there("long"), &["rev-parse", "HEAD"])), "{here}");
}

#[test]
fn gets_older_history_there() {
    let far = Far::sample();
    let whole = format!("file://{}", far.there("tidewatch").display());
    run(&far.there(""), &["clone", "-q", "--depth=2", "--no-single-branch", &whole, "short"]);
    std::fs::create_dir_all(far.here("short")).unwrap();
    let s = far.open("short");
    assert!(s.look(0).unwrap().state().shallow);
    s.older(0).unwrap();
    assert!(!s.look(0).unwrap().state().shallow);
    assert!(!far.there("short/.git/shallow").exists());
}

#[test]
fn reads_templates_and_earlier_messages_there() {
    let far = Far::sample();
    std::fs::write(far.there("tidewatch/.message"), "Why:\n# In a few words\n").unwrap();
    run(&far.there("tidewatch"), &["config", "commit.template", ".message"]);
    let (s, near) = (far.open("tidewatch"), open_session(far.there("tidewatch").to_string_lossy().into_owned()).unwrap());
    let start = s.message_start().unwrap();
    assert_eq!((start.template.as_str(), start.guide.as_str(), start.checks), ("Why:", "In a few words", false));
    assert_eq!(s.your_messages().unwrap(), near.your_messages().unwrap());
}

#[test]
fn hides_branches_there() {
    let far = Far::sample();
    let (s, near) = (far.open("tidewatch"), open_session(far.there("tidewatch").to_string_lossy().into_owned()).unwrap());
    let before = all(&s, 0);
    // colours go by the order in which branches turned up, so both have to see them all first
    assert_eq!(all(&near, 0), before);
    s.hide_branches(vec!["refs/heads/offline-tables".into()], true).unwrap();
    assert!(s.look(0).unwrap().state().branches.iter().any(|b| b.away && b.name == "offline-tables"));
    assert_eq!(all(&s, 0), all(&near, 0));
    s.hide_branches(vec!["refs/heads/offline-tables".into()], false).unwrap();
    assert_eq!(all(&s, 0), before);
}

#[test]
fn clones_there() {
    let far = Far::sample();
    let config = far.lab.path("server/home/gitconfig");
    // only the server knows what this address stands for
    let more = format!("[url \"file://{}/\"]\n\tinsteadOf = https://hub.test/\n", far.there("").display());
    std::fs::write(&config, std::fs::read_to_string(&config).unwrap() + &more).unwrap();
    let parent = far.here("in").to_string_lossy().into_owned();
    let work = Cloning::new();
    let to = work.run("https://hub.test/tidewatch-server.git".into(), parent.clone(), false).unwrap();
    assert_eq!((to, work.progress() > 0.5, work.server().as_deref()), (format!("{parent}/tidewatch-server"), true, Some("far.test")));
    assert!(far.there("in/tidewatch-server/.git").exists() && !far.here("in/tidewatch-server").exists());
    assert!(!all(&far.open("in/tidewatch-server"), 0).is_empty());
    let recent = Cloning::new().run("https://hub.test/tidewatch-server.git".into(), far.here("some").to_string_lossy().into_owned(), true).unwrap();
    assert!(recent.ends_with("some/tidewatch-server"));

    // what is wrong comes back, with who asks for a password
    let again = Cloning::new().run("https://hub.test/tidewatch-server.git".into(), parent.clone(), false).unwrap_err();
    assert!(again.message.contains("already"), "{}", again.message);
    let (address, heard) = closed_door();
    let clone = || Cloning::new().run(format!("{address}/x.git"), parent.clone(), false).unwrap_err().ask.unwrap();
    assert!(!clone().wrong);
    sign_in(address.clone(), "ann".into(), "secret".into(), false).unwrap();
    assert!(clone().wrong && heard.lock().unwrap().len() == 1);

    // a folder of this computer is cloned from here
    let own = far.lab.empty("own");
    own.write("a", "1");
    own.save("One");
    let work = Cloning::new();
    let to = work.run(far.lab.path("own").to_string_lossy().into_owned(), parent, false).unwrap();
    assert!(Path::new(&to).join(".git").exists() && work.server().is_none());
}

// elsewhere it would wait forever, as it can't break the connection without /proc
#[cfg_attr(not(target_os = "linux"), ignore = "needs /proc")]
#[test]
fn stops_a_clone_there() {
    let far = Far::sample();
    // a server that never says anything
    let quiet = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}/x.git", quiet.local_addr().unwrap());
    let parent = far.here("in").to_string_lossy().into_owned();
    let work = Cloning::new();
    std::thread::scope(|t| {
        let run = t.spawn(|| work.run(address.clone(), parent.clone(), false));
        let _held = quiet.accept().unwrap();
        work.stop();
        assert!(matches!(run.join().unwrap().unwrap_err().kind, ProblemKind::Stopped));
    });
    assert!(!far.there("in/x").exists());
    // nobody waits forever when the connection breaks
    let work = Cloning::new();
    std::thread::scope(|t| {
        let run = t.spawn(|| work.run(address.clone(), parent.clone(), false));
        let _held = quiet.accept().unwrap();
        far.cut();
        assert!(matches!(run.join().unwrap().unwrap_err().kind, ProblemKind::Offline));
    });

    // when the app goes away, the clone does, too
    let dir = far.there("late");
    let mut server = Command::new(env!("CARGO_BIN_EXE_merganser-server")).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap();
    let (mut to, mut from) = (server.stdin.take().unwrap(), server.stdout.take().unwrap());
    let mut ask = |what: &str, args| send(&mut to, &Say::Ask { ticket: 1, session: 0, what: what.into(), args: pack(&(&dir, args)).unwrap() }).unwrap();
    ask("new_clone", pack(&()).unwrap());
    assert!(matches!(receive(&mut from).unwrap(), Reply::Hello(_)));
    let Reply::Answer { result: Ok(number), .. } = receive(&mut from).unwrap() else { panic!("it gets a number") };
    ask("clone", pack(&(unpack::<u32>(&number).unwrap(), &address, false)).unwrap());
    let _held = quiet.accept().unwrap();
    drop((to, from));
    until("the server to end", || server.try_wait().unwrap().is_some());
    assert!(!dir.join("x").exists());
}

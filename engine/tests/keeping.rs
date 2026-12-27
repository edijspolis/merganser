//! Big files that are kept in LFS. These need git-lfs, and pass without a word where it is missing.

mod lab;

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use lab::{run, Bench, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::{big, diff, keys, ops, status, FaultKind};

#[derive(Default)]
struct Shelf {
    files: HashMap<String, Vec<u8>>,
    /// Path, owner and number of each lock.
    locks: Vec<(String, String, u32)>,
    /// Takes its time with each file.
    slow: bool,
    /// Knows about locks.
    locking: bool,
}

/// Keeps big files for `ann` with the password `pw`.
fn server() -> (String, Arc<Mutex<Shelf>>) {
    let door = TcpListener::bind("127.0.0.1:0").unwrap();
    let (address, shelf) = (format!("http://{}", door.local_addr().unwrap()), Arc::<Mutex<Shelf>>::default());
    let (base, ours) = (address.clone(), shelf.clone());
    std::thread::spawn(move || {
        for s in door.incoming().flatten() {
            let (base, ours) = (base.clone(), ours.clone());
            std::thread::spawn(move || drop(answer(s, &base, &ours)));
        }
    });
    (address, shelf)
}

fn answer(mut s: TcpStream, base: &str, shelf: &Mutex<Shelf>) -> std::io::Result<()> {
    let mut from = BufReader::new(s.try_clone()?);
    let mut line = String::new();
    from.read_line(&mut line)?;
    let (method, path) = { let mut w = line.split(' '); (w.next().unwrap_or("").to_string(), w.next().unwrap_or("").to_string()) };
    let (mut size, mut ann) = (0, false);
    loop {
        line.clear();
        if from.read_line(&mut line)? == 0 || line.trim().is_empty() {
            break;
        }
        let (name, value) = line.trim().split_once(": ").unwrap_or_default();
        match name.to_ascii_lowercase().as_str() {
            "content-length" => size = value.parse().unwrap(),
            "authorization" => ann = value == "Basic YW5uOnB3",
            _ => {}
        }
    }
    let mut body = vec![0; size];
    from.read_exact(&mut body)?;
    let mut say = |code: &str, body: &[u8]| {
        write!(s, "HTTP/1.1 {code}\r\nWWW-Authenticate: Basic realm=\"x\"\r\nContent-Type: application/vnd.git-lfs+json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len())?;
        s.write_all(body)
    };
    if !ann {
        return say("401 No", b"{\"message\":\"who?\"}");
    }
    let text = String::from_utf8_lossy(&body).into_owned();
    let field = |name: &str| text.split(&format!("\"{name}\":\"")).skip(1).filter_map(|t| t.split('"').next()).map(String::from).collect::<Vec<_>>();
    let one = |(path, owner, n): &(String, String, u32)| format!(r#"{{"id":"{n}","path":"{path}","locked_at":"2026-01-01T00:00:00Z","owner":{{"name":"{owner}"}}}}"#);
    if let Some(oid) = path.strip_prefix("/o/") {
        if method == "PUT" {
            shelf.lock().unwrap().files.insert(oid.into(), body);
            return say("200 OK", b"");
        }
        let (file, slow) = { let s = shelf.lock().unwrap(); (s.files[oid].clone(), s.slow) };
        if slow {
            write!(s, "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n", file.len())?;
            for part in file.chunks(file.len() / 100 + 1) {
                s.write_all(part)?;
                std::thread::sleep(Duration::from_millis(100));
            }
            return Ok(());
        }
        return say("200 OK", &file);
    }
    let mut shelf = shelf.lock().unwrap();
    if path.ends_with("/objects/batch") {
        let sizes: Vec<&str> = text.split("\"size\":").skip(1).filter_map(|t| t.split(['}', ',']).next()).collect();
        let list = field("oid").into_iter().zip(sizes).map(|(oid, size)| {
            let (has, up) = (shelf.files.contains_key(&oid), text.contains("\"operation\":\"upload\""));
            let way = |what: &str| format!(r#","actions":{{"{what}":{{"href":"{base}/o/{oid}","header":{{"Authorization":"Basic YW5uOnB3"}}}}}}"#);
            let rest = match (up, has) {
                (true, true) => String::new(),
                (true, false) => way("upload"),
                (false, true) => way("download"),
                (false, false) => r#","error":{"code":404,"message":"Object does not exist on the server"}"#.into(),
            };
            format!(r#"{{"oid":"{oid}","size":{size}{rest}}}"#)
        });
        let list = list.collect::<Vec<_>>().join(",");
        return say("200 OK", format!(r#"{{"transfer":"basic","objects":[{list}]}}"#).as_bytes());
    }
    if path.contains("/locks") && shelf.locking {
        if path.ends_with("/verify") {
            let some = |yours: bool| shelf.locks.iter().filter(|l| (l.1 == "ann") == yours).map(one).collect::<Vec<_>>().join(",");
            return say("200 OK", format!(r#"{{"ours":[{}],"theirs":[{}]}}"#, some(true), some(false)).as_bytes());
        }
        if path.ends_with("/unlock") {
            let n = path.rsplit('/').nth(1).unwrap().parse::<u32>().unwrap();
            let i = shelf.locks.iter().position(|l| l.2 == n).unwrap();
            let gone = shelf.locks.remove(i);
            return say("200 OK", format!(r#"{{"lock":{}}}"#, one(&gone)).as_bytes());
        }
        if method == "POST" {
            let new = (field("path").remove(0), "ann".to_string(), shelf.locks.len() as u32 + 1);
            shelf.locks.push(new.clone());
            return say("201 Created", format!(r#"{{"lock":{}}}"#, one(&new)).as_bytes());
        }
        return say("200 OK", format!(r#"{{"locks":[{}]}}"#, shelf.locks.iter().map(one).collect::<Vec<_>>().join(",")).as_bytes());
    }
    say("404 Not Found", b"{\"message\":\"Not found\"}")
}

/// The smallest picture there is.
const DOT: &[u8] = b"GIF89a\x01\x00\x01\x00\x80\x00\x00\xff\xff\xff\x00\x00\x00!\xf9\x04\x00\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;";

fn noise(n: usize, seed: u32) -> Vec<u8> {
    (0..n as u32).map(|i| (i.wrapping_mul(2_654_435_761).wrapping_add(seed) >> 13) as u8).collect()
}

/// A repository with a big file and a picture in LFS, a server for them, and what the server has.
fn studio(lab: &Lab) -> Option<(Bench, String, Arc<Mutex<Shelf>>)> {
    let b = lab.empty("studio");
    if !big::installed() {
        return None;
    }
    let (address, shelf) = server();
    b.write(".lfsconfig", format!("[lfs]\n\turl = {address}/lfs\n"));
    b.write("notes.txt", "hello\n");
    b.save("Notes");
    assert!(!big::any(&b.repo) && big::files(&b.repo).unwrap().is_empty());
    big::track(&b.repo, "*.bin").unwrap();
    big::track(&b.repo, "my art/*.gif").unwrap();
    b.write("sound.bin", noise(300_000, 1));
    b.write("my art/dot.gif", DOT);
    run(&lab.path(""), &["init", "-q", "--bare", "hub.git"]);
    b.git(&["remote", "add", "origin", lab.path("hub.git").to_str().unwrap()]);
    Some((b, address, shelf))
}


#[test]
fn shows_what_is_kept() {
    let lab = Lab::new();
    let Some((b, ..)) = studio(&lab) else { return };
    let changes = status::read(&b.repo).unwrap().changes;
    let see = |path: &str| status::file(&b.repo, &changes.iter().find(|c| c.sum.path == path).unwrap().sum, false, false).unwrap();
    assert_eq!(see("sound.bin").note.unwrap(), "A big file, kept in LFS. It is 293 KB.");
    assert!(see("my art/dot.gif").picture);
    b.save("Big");
    let all = big::read(&b.repo).unwrap();
    assert_eq!(all.files.iter().map(|f| (f.path.as_str(), f.size, f.here)).collect::<Vec<_>>(), [("my art/dot.gif", DOT.len() as u64, true), ("sound.bin", 300_000, true)]);
    assert_eq!(all.kinds.iter().map(|k| k.pattern.as_str()).collect::<Vec<_>>(), ["*.bin", "my art/*.gif"]);

    b.write("sound.bin", noise(200_000, 2));
    let id = b.save("Shorter");
    let lib = b.repo.gix().unwrap();
    let id = gix::ObjectId::from_hex(id.as_bytes()).unwrap();
    let d = diff::in_commit(&lib, id, "sound.bin", false, false).unwrap();
    assert_eq!((d.note.unwrap().as_str(), d.lines.len()), ("A big file, kept in LFS. It went from 293 KB to 196 KB.", 0));
    let (old, new) = diff::versions(&lib, id, "sound.bin").unwrap();
    assert_eq!((old.unwrap().len(), new.unwrap().len()), (300_000, 200_000));
    assert!(diff::detail(&lib, None, id).unwrap().files[0].binary);
    std::fs::remove_dir_all(b.repo.common_dir.join("lfs/objects")).unwrap();
    assert!(diff::in_commit(&lib, id, "sound.bin", false, false).unwrap().note.unwrap().contains("Not everything"));

    big::untrack(&b.repo, "my art/*.gif").unwrap();
    assert_eq!(big::read(&b.repo).unwrap().kinds.len(), 1);
    assert!(big::track(&b.repo, "--help").is_err() && big::track(&b.repo, " ").is_err());
}

#[test]
fn travels_with_a_sign_in() {
    let lab = Lab::new();
    let Some((b, address, shelf)) = studio(&lab) else { return };
    b.save("Big");
    let ask = ops::push(&b.repo, &Stop::default(), |_| {}).unwrap_err().ask.expect("something to sign in to");
    assert_eq!(ask.server, address);
    keys::sign_in(&address, "ann", "wrong", false).unwrap();
    let fault = ops::push(&b.repo, &Stop::default(), |_| {}).unwrap_err();
    assert_eq!(fault.kind, FaultKind::SignIn, "{fault:?}");
    keys::sign_in(&address, "ann", "pw", false).unwrap();
    ops::push(&b.repo, &Stop::default(), |_| {}).unwrap();
    assert_eq!(shelf.lock().unwrap().files.len(), 2);
    b.git(&["switch", "-q", "-c", "side"]);
    b.write("sound.bin", noise(250_000, 3));
    b.save("On the side");
    ops::push(&b.repo, &Stop::default(), |_| {}).unwrap();

    // a clone that has none of them yet
    run(&lab.path(""), &["-c", "filter.lfs.process=", "-c", "filter.lfs.smudge=", "-c", "filter.lfs.required=false", "clone", "-q", "-b", "main", "hub.git", "copy"]);
    let copy = lab.open("copy");
    assert!(big::files(&copy.repo).unwrap().iter().all(|f| !f.here));
    big::download(&copy.repo, &["my art/dot.gif".into()], &Stop::default(), |_| {}).unwrap();
    assert_eq!(big::files(&copy.repo).unwrap().iter().map(|f| f.here).collect::<Vec<_>>(), [true, false]);
    let mut most = 0.0_f64;
    big::download(&copy.repo, &[], &Stop::default(), |p| most = most.max(p)).unwrap();
    assert!(most > 0.9 && big::files(&copy.repo).unwrap().iter().all(|f| f.here));
    assert_eq!(std::fs::read(copy.repo.root.join("sound.bin")).unwrap(), noise(300_000, 1));

    // it can be stopped, and nothing has changed then
    shelf.lock().unwrap().slow = true;
    let (stop, start) = (Stop::default(), Instant::now());
    let mut fault = None;
    std::thread::scope(|s| {
        let work = s.spawn(|| big::bring(&copy.repo, "origin/side", &stop, |_| {}));
        std::thread::sleep(Duration::from_millis(1500));
        stop.stop();
        fault = work.join().unwrap().err();
    });
    assert_eq!(fault.unwrap().kind, FaultKind::Stopped);
    assert!(start.elapsed() < Duration::from_secs(5));
    shelf.lock().unwrap().slow = false;
    big::bring(&copy.repo, "origin/side", &Stop::default(), |_| {}).unwrap();
    ops::switch(&copy.repo, "origin/side", true, false).unwrap();
    assert_eq!(std::fs::read(copy.repo.root.join("sound.bin")).unwrap(), noise(250_000, 3));

    // without a server, git still goes where you want
    std::fs::remove_dir_all(copy.repo.common_dir.join("lfs/objects")).unwrap();
    copy.git(&["config", "lfs.url", "http://127.0.0.1:1/lfs"]);
    big::bring(&copy.repo, "main", &Stop::default(), |_| {}).unwrap();
    ops::switch(&copy.repo, "main", false, false).unwrap();
    assert_eq!(copy.git(&["branch", "--show-current"]), "main");
    assert_eq!(big::files(&copy.repo).unwrap().iter().filter(|f| !f.here).map(|f| f.path.as_str()).collect::<Vec<_>>(), ["sound.bin"]);
    let changed = status::read(&copy.repo).unwrap().changes;
    assert!(changed.is_empty(), "{changed:?}");
    copy.git(&["config", "--unset", "lfs.url"]);
    // and what the server lost
    shelf.lock().unwrap().files.clear();
    let fault = big::download(&copy.repo, &[], &Stop::default(), |_| {}).unwrap_err();
    assert!(fault.message.contains("The server doesn't have"), "{fault:?}");
}

#[test]
fn clears_only_what_the_server_has() {
    let lab = Lab::new();
    let Some((b, address, shelf)) = studio(&lab) else { return };
    keys::sign_in(&address, "ann", "pw", false).unwrap();
    for i in 0..3 {
        b.write("sound.bin", noise(100_000 + i, 9));
        b.git(&["add", "-A"]);
        let date = format!("2020-01-0{}T00:00:00Z", i + 1);
        std::process::Command::new("git").current_dir(&b.repo.root).args(["commit", "-qm", &date]).env("GIT_COMMITTER_DATE", &date).env("GIT_AUTHOR_DATE", &date).status().unwrap();
    }
    assert_eq!(big::old(&b.repo).unwrap().count, 0, "nobody else has them yet");
    ops::push(&b.repo, &Stop::default(), |_| {}).unwrap();
    let old = big::old(&b.repo).unwrap();
    assert_eq!((old.count, old.size.as_str()), (2, "200 KB"));
    let count = || walk(&b.repo.common_dir.join("lfs/objects"));
    let kept = std::mem::take(&mut shelf.lock().unwrap().files);
    assert!(big::clear(&b.repo, &Stop::default(), |_| {}).is_err());
    assert_eq!(count(), 4, "the server lost them, so they stay");
    shelf.lock().unwrap().files = kept;
    big::clear(&b.repo, &Stop::default(), |_| {}).unwrap();
    assert_eq!((count(), big::old(&b.repo).unwrap().count), (2, 0));
}

fn walk(dir: &std::path::Path) -> usize {
    std::fs::read_dir(dir).unwrap().flatten().map(|e| if e.path().is_dir() { walk(&e.path()) } else { 1 }).sum()
}

#[test]
fn locks_files() {
    let lab = Lab::new();
    let Some((b, address, shelf)) = studio(&lab) else { return };
    b.save("Big");
    keys::sign_in(&address, "ann", "pw", false).unwrap();
    let stop = Stop::default();
    let fault = big::locks(&b.repo, &stop).unwrap_err();
    assert_eq!(fault.message, "This server doesn't know about locks.", "{fault:?}");
    shelf.lock().unwrap().locking = true;
    shelf.lock().unwrap().locks.push(("sound.bin".into(), "bob".into(), 77));
    big::lock(&b.repo, "my art/dot.gif", &stop).unwrap();
    let all = big::locks(&b.repo, &stop).unwrap();
    let find = |p: &str| all.iter().find(|l| l.path == p).unwrap();
    assert_eq!((find("my art/dot.gif").yours, find("sound.bin").yours, find("sound.bin").owner.as_str()), (true, false, "bob"));
    big::unlock(&b.repo, &find("my art/dot.gif").id, false, &stop).unwrap();
    big::unlock(&b.repo, &find("sound.bin").id, true, &stop).unwrap();
    assert!(big::locks(&b.repo, &stop).unwrap().is_empty());
}

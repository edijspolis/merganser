//! Talking to a server that wants a username and password.

mod lab;

use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};

use lab::{run, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::repo::Repo;
use merganser_engine::git::{keys, ops, parts, Fault, FaultKind};

/// Serves the repositories in a folder to `ann` with the password `it's "50%" $HOME \n`, and remembers who asked.
struct Server {
    address: String,
    heard: Arc<Mutex<Vec<String>>>,
}

const PASSWORD: &str = r#"it's "50%" $HOME \n"#;
/// `ann` and that password, the way browsers and git send them.
const ANN: &str = "Basic YW5uOml0J3MgIjUwJSIgJEhPTUUgXG4=";
/// `bob:bob`, who may look but not push.
const BOB: &str = "Basic Ym9iOmJvYg==";

impl Server {
    fn start(folder: &Path) -> Server {
        let door = TcpListener::bind("127.0.0.1:0").unwrap();
        let (address, heard) = (format!("http://{}", door.local_addr().unwrap()), Arc::new(Mutex::new(Vec::new())));
        let (folder, log) = (folder.to_path_buf(), heard.clone());
        std::thread::spawn(move || door.incoming().flatten().for_each(|s| answer(s, &folder, &log)));
        Server { address, heard }
    }
}

fn answer(mut s: TcpStream, folder: &PathBuf, log: &Mutex<Vec<String>>) {
    let mut from = BufReader::new(s.try_clone().unwrap());
    let mut line = String::new();
    from.read_line(&mut line).unwrap();
    let (method, target) = { let mut w = line.split(' '); (w.next().unwrap_or("").to_string(), w.next().unwrap_or("").to_string()) };
    let (mut who, mut kind, mut size, mut packed) = (String::new(), String::new(), 0, String::new());
    loop {
        line.clear();
        if from.read_line(&mut line).unwrap_or(0) == 0 || line.trim().is_empty() {
            break;
        }
        let (name, value) = line.trim().split_once(": ").unwrap_or_default();
        match name.to_ascii_lowercase().as_str() {
            "authorization" => who = value.into(),
            "content-type" => kind = value.into(),
            "content-length" => size = value.parse().unwrap(),
            "content-encoding" => packed = value.into(),
            _ => {}
        }
    }
    let mut body = vec![0; size];
    from.read_exact(&mut body).unwrap();
    log.lock().unwrap().push(who.clone());
    if who != ANN && who != BOB {
        let _ = s.write_all(b"HTTP/1.1 401 No\r\nWWW-Authenticate: Basic realm=\"x\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return;
    }
    if who == BOB && target.contains("receive-pack") {
        let _ = s.write_all(b"HTTP/1.1 403 No\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return;
    }
    let (path, query) = target.split_once('?').unwrap_or((&target, ""));
    let mut git = Command::new("git")
        .arg("http-backend")
        .env("GIT_PROJECT_ROOT", folder)
        .env("GIT_HTTP_EXPORT_ALL", "1")
        .env("REMOTE_USER", "ann")
        .env("REQUEST_METHOD", method)
        .env("PATH_INFO", path)
        .env("QUERY_STRING", query)
        .env("CONTENT_TYPE", kind)
        .env("CONTENT_LENGTH", size.to_string())
        .env("HTTP_CONTENT_ENCODING", packed)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    git.stdin.take().unwrap().write_all(&body).unwrap();
    let out = git.wait_with_output().unwrap().stdout;
    let _ = s.write_all(b"HTTP/1.1 200 OK\r\nConnection: close\r\n");
    let _ = s.write_all(&out);
}

fn wants(f: Fault) -> keys::Ask {
    assert_eq!(f.kind, FaultKind::SignIn, "{f:?}");
    f.ask.expect("something to sign in to")
}

#[test]
fn signs_in_with_a_username_and_password() {
    let lab = Lab::new();
    lab.sample();
    let (server, other) = (Server::start(&lab.path(".")), Server::start(&lab.path(".")));
    let (stop, url) = (Stop::default(), format!("{}/tidewatch-server.git", server.address));
    let clone = || ops::clone(&url, &lab.path("clones"), false, &stop, |_| {});

    let ask = wants(clone().unwrap_err());
    assert_eq!((ask.server.as_str(), ask.user.as_str(), ask.wrong, ask.denied, ask.can_keep), (server.address.as_str(), "", false, false, false));
    assert!(!lab.path("clones/tidewatch-server").exists());
    keys::sign_in(&ask.server, "ann", "wrong", false).unwrap();
    assert!(wants(clone().unwrap_err()).wrong);
    // a wrong password isn't tried twice
    assert!(!wants(clone().unwrap_err()).wrong);
    keys::sign_in(&ask.server, "ann", PASSWORD, false).unwrap();
    let to = clone().unwrap();

    // everything else works without asking again, and leaves no trace of the password
    let repo = Repo::open(&to).unwrap();
    run(&to, &["commit", "-q", "--allow-empty", "-m", "Hello"]);
    ops::push(&repo, &stop, |_| {}).unwrap();
    ops::fetch(&repo, &stop, |_| {}).unwrap();
    ops::pull(&repo, &stop, |_| {}).unwrap();
    assert!(!std::fs::read_to_string(to.join(".git/config")).unwrap().contains("50%"));

    // another server gets to see none of it
    run(&to, &["remote", "add", "other", &format!("{}/tidewatch-server.git", other.address)]);
    assert_eq!(wants(ops::fetch(&repo, &stop, |_| {}).unwrap_err()).server, other.address);
    assert!(other.heard.lock().unwrap().iter().all(String::is_empty));
    run(&to, &["remote", "remove", "other"]);

    // someone who may only look
    keys::sign_in(&server.address, "bob", "bob", false).unwrap();
    ops::fetch(&repo, &stop, |_| {}).unwrap();
    run(&to, &["commit", "-q", "--allow-empty", "-m", "Again"]);
    let ask = wants(ops::push(&repo, &stop, |_| {}).unwrap_err());
    assert!(ask.denied && !ask.wrong);
}

#[test]
fn lets_git_remember_what_works() {
    let lab = Lab::new();
    lab.sample();
    let server = Server::start(&lab.path("."));
    let (b, stop, store) = (lab.open("tidewatch"), Stop::default(), lab.path("store"));
    b.git(&["remote", "set-url", "origin", &format!("{}/tidewatch-server.git", server.address.replace("//", "//ann%40home@"))]);
    b.git(&["config", "credential.helper", &format!("store --file='{}'", store.display())]);
    let fetch = || ops::fetch(&b.repo, &stop, |_| {});

    let ask = wants(fetch().unwrap_err());
    assert_eq!((ask.user.as_str(), ask.can_keep), ("ann@home", true));
    keys::sign_in(&ask.server, "ann", "wrong", true).unwrap();
    assert!(wants(fetch().unwrap_err()).wrong);
    assert!(!store.exists(), "only what works is kept");
    keys::sign_in(&ask.server, "ann", PASSWORD, true).unwrap();
    fetch().unwrap();
    assert!(std::fs::read_to_string(&store).unwrap().starts_with("http://ann:it"));
}

#[test]
fn signs_in_for_submodules_and_stops_them() {
    let lab = Lab::new();
    let part = lab.sample();
    let server = Server::start(&lab.path("."));
    let all = lab.empty("all");
    // it came from the same place over there
    run(&all.repo.root, &["submodule", "--quiet", "add", part.repo.root.to_str().unwrap(), "part"]);
    all.git(&["config", "--file", ".gitmodules", "submodule.part.url", &format!("{}/tidewatch-server.git", server.address)]);
    all.git(&["submodule", "--quiet", "sync"]);
    all.save("With part");
    run(&lab.path(""), &["clone", "-q", "all", "copy"]);
    let copy = lab.open("copy");
    all.git(&["-C", "part", "push", "-q", part.repo.root.with_file_name("tidewatch-server.git").to_str().unwrap(), "HEAD:refs/heads/for-all"]);
    let bring = |stop: &Stop| parts::update(&copy.repo, &["part".into()], stop, |_| {});
    let ask = wants(bring(&Stop::default()).unwrap_err());
    assert_eq!(ask.server, server.address);
    keys::sign_in(&ask.server, "ann", PASSWORD, false).unwrap();
    bring(&Stop::default()).unwrap();
    assert!(copy.repo.root.join("part/package.json").exists() || copy.repo.root.join("part/src").exists());

    // one that never answers
    let door = TcpListener::bind("127.0.0.1:0").unwrap();
    all.git(&["config", "--file", ".gitmodules", "submodule.part.url", &format!("http://{}/x.git", door.local_addr().unwrap())]);
    all.save("Elsewhere");
    run(&lab.path(""), &["clone", "-q", "all", "other"]);
    let other = lab.open("other");
    let (stop, start) = (Stop::default(), std::time::Instant::now());
    std::thread::scope(|s| {
        let work = s.spawn(|| parts::update(&other.repo, &["part".into()], &stop, |_| {}));
        let guest = door.accept().unwrap();
        stop.stop();
        assert_eq!(work.join().unwrap().unwrap_err().kind, FaultKind::Stopped);
        drop(guest);
    });
    assert!(start.elapsed().as_secs() < 5);
    // and it can be tried again
    other.git(&["submodule", "--quiet", "deinit", "-f", "--all"]);
    other.git(&["config", "--file", ".gitmodules", "submodule.part.url", &format!("{}/tidewatch-server.git", server.address)]);
    parts::update(&other.repo, &["part".into()], &Stop::default(), |_| {}).unwrap();
}

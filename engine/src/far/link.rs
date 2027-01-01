//! The app's end: one connection for each server, shared by all repositories there.

use std::collections::{HashMap, HashSet};
use std::io::{BufRead, BufReader, BufWriter, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU32, Ordering};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

use serde::{de::DeserializeOwned, Serialize};

use super::mount::{self, Spot};
use super::wire::{pack, receive, send, unpack, version, LookPack, Nudge, Opened, Reply, Say};
use crate::api::types::{AbsorbedInfo, DeletedInfo, Problem, ProblemKind, RepoState, Sought, TreeInfo};
use crate::git::history::{History, Known};
use crate::git::{ops, trees, Fault, FaultKind};

/// How long a connection may take, with the program to be sent first.
const PATIENCE: Duration = Duration::from_secs(120);
/// How often we say that we are still here.
const PING: Duration = Duration::from_secs(30);

fn locked<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

type Answer = Result<Vec<u8>, Problem>;

/// What the thread that listens shares with those who ask.
#[derive(Default)]
struct Ears {
    /// Who waits for an answer. Nobody can any more once the connection is gone.
    waiting: Mutex<Option<HashMap<u32, Sender<Answer>>>>,
    progress: Mutex<HashMap<u32, Arc<AtomicU32>>>,
}

/// A running connection. It ends when nobody holds it any more.
struct Link {
    host: String,
    to: Sender<Say>,
    ears: Arc<Ears>,
    tickets: AtomicU32,
}

impl Link {
    fn alive(&self) -> bool {
        locked(&self.ears.waiting).is_some()
    }

    fn lost(&self) -> Problem {
        Fault::new(FaultKind::Offline, format!("The connection to {} was lost.", mount::short(&self.host))).into()
    }

    fn ask<T: DeserializeOwned>(&self, session: u32, what: &str, args: &impl Serialize) -> Result<T, Problem> {
        let args = pack(args)?;
        let ticket = self.tickets.fetch_add(1, Ordering::Relaxed);
        let (answer, wait) = channel();
        locked(&self.ears.waiting).as_mut().ok_or_else(|| self.lost())?.insert(ticket, answer);
        self.to.send(Say::Ask { ticket, session, what: what.into(), args }).map_err(|_| self.lost())?;
        let bytes = wait.recv().map_err(|_| self.lost())?.map_err(|mut p| {
            if matches!(p.kind, ProblemKind::NoGit) {
                p.message = format!("Git isn't installed on {}.", mount::short(&self.host));
            }
            p
        })?;
        unpack(&bytes)
    }
}

/// A server, connected or not.
pub struct Host {
    name: String,
    live: Mutex<Live>,
    /// Where git over there was asked who you are, and what you answered.
    asked: Mutex<HashSet<String>>,
    keys: Mutex<HashMap<String, (String, String, bool)>>,
}

#[derive(Default)]
struct Live {
    link: Option<Arc<Link>>,
    /// Servers lock out those who knock too often, so each failure makes us wait longer.
    fails: u32,
    last: Option<(Instant, Problem)>,
}

/// The servers you want git to run on.
fn hosts() -> &'static Mutex<HashMap<String, Arc<Host>>> {
    static HOSTS: OnceLock<Mutex<HashMap<String, Arc<Host>>>> = OnceLock::new();
    HOSTS.get_or_init(Mutex::default)
}

fn host(name: &str) -> Option<Arc<Host>> {
    locked(hosts()).get(name).cloned()
}

/// Says whether git should run on this server for the folders it has. Without, the connection ends.
pub fn allow(name: &str, on: bool) {
    let mut all = locked(hosts());
    if on {
        all.entry(name.into()).or_insert_with(|| Arc::new(Host { name: name.into(), live: Mutex::default(), asked: Mutex::default(), keys: Mutex::default() }));
    } else {
        all.remove(name);
    }
}

/// Connects now, however the last try went.
pub fn connect(name: &str) -> Result<(), Problem> {
    let host = host(name).ok_or_else(|| Fault::other("Git isn't meant to run on this server."))?;
    let mut live = locked(&host.live);
    (live.fails, live.last) = (0, None);
    drop(live);
    host.link().map(|_| ())
}

/// Takes our program off a server, and ends the connection.
pub fn leave(name: &str) -> Result<(), Problem> {
    let Some(host) = host(name) else { return Ok(()) };
    let gone = host.link().and_then(|l| l.ask::<()>(0, "leave", &()));
    allow(name, false);
    gone
}

/// Passes the name and email address of this computer on, as commits are yours wherever git runs.
pub fn lend() {
    let all: Vec<_> = locked(hosts()).values().cloned().collect();
    let links: Vec<_> = all.iter().filter_map(|h| locked(&h.live).link.clone()).collect();
    if links.is_empty() {
        return;
    }
    let (name, email, _) = ops::identity(None).unwrap_or_default();
    links.iter().for_each(|l| drop(l.to.send(Say::Lend { name: name.clone(), email: email.clone() })));
}

/// Remembers a username and password for git on the server that needed them, and only there. False if none did.
/// It never waits, as the window does.
pub fn sign_in(server: &str, user: &str, password: &str, keep: bool) -> bool {
    let all: Vec<_> = locked(hosts()).values().filter(|h| locked(&h.asked).contains(server)).cloned().collect();
    for host in &all {
        locked(&host.keys).insert(server.into(), (user.into(), password.into(), keep));
        host.new_keys(server);
    }
    !all.is_empty()
}

/// Git on this computer wants to know who you are, so the next answer is for here.
pub fn asked_here(server: &str) {
    for host in locked(hosts()).values() {
        locked(&host.asked).remove(server);
    }
}

impl Host {
    fn link(&self) -> Result<Arc<Link>, Problem> {
        let mut live = locked(&self.live);
        if let Some(link) = live.link.as_ref().filter(|l| l.alive()) {
            return Ok(link.clone());
        }
        live.link = None;
        let pause = Duration::from_secs(5 << live.fails.saturating_sub(1).min(4));
        if let Some((_, problem)) = live.last.as_ref().filter(|(at, _)| at.elapsed() < pause) {
            return Err(problem.clone());
        }
        match start(&self.name) {
            Ok(link) => {
                let link = Arc::new(link);
                for (server, (user, password, keep)) in locked(&self.keys).iter() {
                    let _ = link.to.send(Say::SignIn { server: server.clone(), user: user.clone(), password: password.clone(), keep: *keep });
                }
                *live = Live { link: Some(link.clone()), fails: 0, last: None };
                Ok(link)
            }
            Err(problem) => {
                live.fails += 1;
                live.last = Some((Instant::now(), problem.clone()));
                Err(problem)
            }
        }
    }

    fn new_keys(&self, server: &str) {
        // without a connection they go out with the next one
        let Ok(live) = self.live.try_lock() else { return };
        if let (Some(link), Some((user, password, keep))) = (&live.link, locked(&self.keys).get(server)) {
            let _ = link.to.send(Say::SignIn { server: server.into(), user: user.clone(), password: password.clone(), keep: *keep });
        }
    }

    fn note(&self, p: &Problem) {
        let Some(ask) = &p.ask else { return };
        locked(&self.asked).insert(ask.server.clone());
        if ask.wrong {
            locked(&self.keys).remove(&ask.server);
        }
    }
}

/// The program for the server, which came with the app.
fn program() -> Option<PathBuf> {
    let named = std::env::var_os("MERGANSER_SERVER").map(PathBuf::from);
    named.or_else(|| Some(std::env::current_exe().ok()?.parent()?.join("merganser-server"))).filter(|p| p.is_file())
}

/// The server a folder is on, if git could run there.
pub fn candidate(path: &Path) -> Option<String> {
    mount::find(path).filter(|_| program().is_some()).map(|s| s.host)
}

/// Runs in the shell of the server. It must not contain a single quote. Anything it says to us begins with `merganser-`,
/// as some shells greet people first. The new file is appended to, because emptying it first would make the disk write all of
/// it down before we go on.
const HELLO: &str = r#"
d=${XDG_CACHE_HOME:-$HOME/.cache}/merganser; f=$d/server-ID; u=$(umask); umask 077
if [ -x "$f" ]; then touch "$f"
else
  case "$(uname -s) $(uname -m)" in "Linux x86_64") ;; *) echo "merganser-other $(uname -s) $(uname -m)"; exit 1 ;; esac
  mkdir -p "$d" && t=$(mktemp "$d/new.XXXXXX") || { echo merganser-full; exit 1; }
  echo merganser-need
  head -c SIZE >> "$t" && [ "$(wc -c < "$t")" -eq SIZE ] && chmod 700 "$t" && mv "$t" "$f" || { rm -f "$t"; echo merganser-full; exit 1; }
  find "$d" -type f \( -name "server-*" -o -name "new.*" \) ! -name "server-ID" -mtime +30 -exec rm -f {} +
fi
umask "$u"; echo merganser-have; exec "$f"
"#;

fn start(host: &str) -> Result<Link, Problem> {
    let near = mount::short(host);
    let program = program().and_then(|p| std::fs::read(p).ok()).ok_or_else(|| Fault::other("The part of Merganser that runs on servers is missing. Installing Merganser again brings it back."))?;
    let id = gix::objs::compute_hash(gix::hash::Kind::Sha1, gix::objs::Kind::Blob, &program).map_err(|e| Fault::other("The part of Merganser that runs on servers can't be read.").detail(e.to_string()))?;
    let script = HELLO.trim().replace("ID", &id.to_string()).replace("SIZE", &program.len().to_string());

    let mut c = Command::new(std::env::var_os("MERGANSER_SSH").unwrap_or_else(|| "ssh".into()));
    c.args(["-T", "-C", "-x", "-a", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3", "-o", "ClearAllForwardings=yes"]);
    c.args(["--", host]).arg(format!("exec sh -c '{script}'"));
    c.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = c.spawn().map_err(|e| Fault::other("The ssh program couldn't start.").detail(e.to_string()))?;
    let (stdin, stdout, stderr) = (child.stdin.take().expect("piped"), child.stdout.take().expect("piped"), child.stderr.take().expect("piped"));
    let grumbling = std::thread::spawn(move || {
        let (mut text, mut from) = (Vec::new(), BufReader::new(stderr));
        while let Ok(n @ 1..) = from.read_until(b'\n', &mut text) {
            if text.len() > 8192 {
                text.truncate(text.len() - n);
            }
        }
        String::from_utf8_lossy(&text).trim().to_string()
    });

    // whatever hangs is ended, and then reading ends too
    let (child, met) = (Arc::new(Mutex::new(child)), Arc::new(AtomicBool::new(false)));
    let (end, met_too) = (child.clone(), met.clone());
    let (over, wait) = channel::<()>();
    std::thread::spawn(move || {
        if wait.recv_timeout(PATIENCE) == Err(RecvTimeoutError::Timeout) && !met_too.load(Ordering::SeqCst) {
            let _ = locked(&end).kill();
        }
    });
    let mut stdin = BufWriter::new(stdin);
    let mut stdout = BufReader::new(stdout);
    let greeted = greet(near, &mut stdin, &mut stdout, &program);
    met.store(true, Ordering::SeqCst);
    drop(over);
    if let Err(problem) = greeted {
        drop((stdin, stdout));
        let _ = locked(&child).kill();
        let _ = locked(&child).wait();
        let said = grumbling.join().unwrap_or_default();
        return Err(problem.unwrap_or_else(|| excuse(near, host, &said)));
    }

    let (to, from_app) = channel();
    let (name, email, _) = ops::identity(None).unwrap_or_default();
    let _ = to.send(Say::Lend { name, email });
    let ears = Arc::new(Ears { waiting: Mutex::new(Some(HashMap::new())), progress: Mutex::default() });
    let listening = ears.clone();
    std::thread::spawn(move || talk(stdin, from_app));
    std::thread::spawn(move || listen(stdout, &listening, &child));
    Ok(Link { host: host.into(), to, ears, tickets: AtomicU32::new(1) })
}

/// Gets the program over there running. When that ends without a reason, ssh has said why.
fn greet(near: &str, to: &mut BufWriter<ChildStdin>, from: &mut BufReader<ChildStdout>, program: &[u8]) -> Result<(), Option<Problem>> {
    let other = |text: String| Some(Problem::from(Fault::other(text)));
    let mut heard = 0;
    loop {
        let mut line = Vec::new();
        heard += from.by_ref().take(4096).read_until(b'\n', &mut line).map_err(|_| None)?;
        let line = String::from_utf8_lossy(&line);
        match line.trim_end() {
            _ if line.is_empty() || heard > 1 << 16 => return Err(None),
            "merganser-need" => to.write_all(program).and_then(|()| to.flush()).map_err(|_| None)?,
            "merganser-have" => break,
            "merganser-full" => return Err(other(format!("Merganser couldn't put its program on {near}. The disk there may be full."))),
            text => {
                if let Some(kind) = text.strip_prefix("merganser-other ") {
                    return Err(other(format!("{near} runs {kind}. Git can only run on servers with Linux on a 64-bit Intel or AMD processor.")));
                }
            }
        }
    }
    match receive(from) {
        Ok(Reply::Hello(v)) if v == version() => Ok(()),
        Ok(_) => Err(other("Merganser was updated while it was running. Close it and start it again.".into())),
        Err(_) => Err(None),
    }
}

/// Puts what ssh printed in words.
fn excuse(near: &str, host: &str, said: &str) -> Problem {
    let text = if said.contains("Permission denied (") {
        format!("{near} didn't accept your SSH key. If the key has a passphrase, unlock it first: run \"ssh {host}\" in a terminal once.")
    } else if said.contains("Host key verification failed") {
        format!("SSH doesn't know {near} yet, or its key has changed. Run \"ssh {host}\" in a terminal to see which.")
    } else if ["refused", "timed out", "resolve", "unreachable", "No route"].iter().any(|s| said.contains(s)) {
        format!("{near} can't be reached.")
    } else {
        format!("Git couldn't be started on {near}.")
    };
    Fault::new(FaultKind::Offline, text).detail(said).into()
}

fn talk(mut to: BufWriter<ChildStdin>, from: Receiver<Say>) {
    loop {
        let say = match from.recv_timeout(PING) {
            Ok(say) => say,
            Err(RecvTimeoutError::Timeout) => Say::Ping,
            Err(RecvTimeoutError::Disconnected) => return,
        };
        if send(&mut to, &say).is_err() {
            return;
        }
    }
}

fn listen(mut from: BufReader<ChildStdout>, ears: &Ears, child: &Mutex<Child>) {
    while let Ok(reply) = receive(&mut from) {
        match reply {
            Reply::Answer { ticket, result } => {
                let who = locked(&ears.waiting).as_mut().and_then(|w| w.remove(&ticket));
                who.map(|w| w.send(result));
            }
            Reply::Progress { session, done } => {
                if let Some(p) = locked(&ears.progress).get(&session) {
                    p.store(done, Ordering::Relaxed);
                }
            }
            Reply::Hello(_) => {}
        }
    }
    // everyone who waits hears that there won't be an answer
    *locked(&ears.waiting) = None;
    let mut child = locked(child);
    let _ = child.kill();
    let _ = child.wait();
}

/// What a history is packed into.
type Parts = Vec<Vec<u8>>;

/// A repository on a server.
pub struct Far {
    host: Arc<Host>,
    spot: Spot,
    /// The session over there, and the connection it belongs to.
    now: Mutex<Option<(Arc<Link>, u32)>>,
    /// Goes up with every connection.
    epoch: AtomicU32,
    cut: AtomicBool,
    pub done: Arc<AtomicU32>,
    pulse: AtomicI64,
    known: Known,
    /// The last look, to be told only what is new.
    last: Mutex<Option<(u32, Arc<Parts>)>>,
    pub root: PathBuf,
}

/// Why a repository on a server can't be used.
pub enum Snag {
    /// The server can't be reached, but the folder may do.
    Server(Problem),
    Repository(Problem),
}

/// The part of a look that the app has itself.
pub struct Seen {
    pub number: u32,
    pub state: RepoState,
    pub history: Arc<History>,
    link: Arc<Link>,
    session: u32,
}

impl Drop for Seen {
    fn drop(&mut self) {
        let _ = self.link.to.send(Say::Nudge { session: self.session, how: Nudge::Forget(self.number) });
    }
}

type Way = (Arc<Host>, Spot, Arc<Link>);

/// The server to ask about a folder, if git should run there and it can be reached.
fn way(path: &Path) -> Option<Result<Way, Problem>> {
    if locked(hosts()).is_empty() {
        return None;
    }
    let spot = mount::find(path)?;
    let host = host(&spot.host)?;
    Some(host.link().map(|link| (host, spot, link)))
}

/// Asks a server about a folder that isn't open. Nothing when that has to be done here.
pub fn about<T: DeserializeOwned>(path: &Path, what: &str, args: impl Serialize) -> Option<Result<T, Problem>> {
    let (_, spot, link) = way(path)?.ok()?;
    Some(pack(&args).and_then(|args| link.ask(0, what, &(spot.there, args))))
}

/// A clone that runs on a server.
pub struct Running {
    link: Arc<Link>,
    number: u32,
    pub host: String,
}

impl Running {
    /// Never waits, as the window asks for it.
    pub fn stop(&self) {
        let _ = self.link.to.send(Say::Nudge { session: self.number, how: Nudge::Stop });
    }
}

/// Clones on the server that has the folder `parent`, and returns the new folder as it is called here. Nothing when that
/// has to be done here. `begun` gets the clone before it starts.
pub fn clone(url: &str, parent: &Path, recent: bool, done: &Arc<AtomicU32>, begun: impl FnOnce(Running)) -> Option<Result<PathBuf, Problem>> {
    // a folder of this computer is something else over there
    if ops::is_local(url) {
        return None;
    }
    let (host, spot, link) = match way(parent)? {
        Ok(way) => way,
        Err(p) => return Some(Err(p)),
    };
    let near = mount::short(&spot.host).to_string();
    let run = || -> Result<PathBuf, Problem> {
        let number: u32 = link.ask(0, "new_clone", &(&spot.there, pack(&())?))?;
        locked(&link.ears.progress).insert(number, done.clone());
        begun(Running { link: link.clone(), number, host: near.clone() });
        let name: Result<String, Problem> = pack(&(number, url, recent)).and_then(|args| link.ask(0, "clone", &(&spot.there, args)));
        locked(&link.ears.progress).remove(&number);
        Ok(parent.join(name?))
    };
    Some(run().map_err(|mut p| {
        host.note(&p);
        if p.detail.contains("Permission denied (") {
            p.message = format!("{near} has no SSH key that is accepted there. Yours stays on this computer.");
        } else if p.detail.contains("Host key verification failed") {
            p.message = format!("{near} doesn't know that server yet. Connect to it once with ssh from there.");
        }
        p
    }))
}

pub fn open(path: &Path) -> Option<Result<Far, Snag>> {
    let (host, spot, link) = match way(path)? {
        Ok(way) => way,
        Err(p) => return Some(Err(Snag::Server(p))),
    };
    let mut far = Far {
        host,
        root: spot.here.clone(),
        spot,
        now: Mutex::default(),
        epoch: AtomicU32::new(0),
        cut: AtomicBool::new(false),
        done: Arc::default(),
        pulse: AtomicI64::new(0),
        known: Known::default(),
        last: Mutex::default(),
    };
    Some(far.begin(&link).map_err(Snag::Repository).map(|opened| {
        far.root = far.spot.here.ancestors().nth(opened.up as usize).unwrap_or(&far.spot.here).into();
        *locked(&far.now) = Some((link, opened.session));
        far
    }))
}

impl Far {
    /// Says where folders over there are here. The one that is open is known at both ends.
    pub fn nearer(&self, mut all: Vec<TreeInfo>) -> Vec<TreeInfo> {
        let root = all.iter().find(|t| t.here).map(|t| PathBuf::from(&t.path));
        for t in &mut all {
            let near = root.as_ref().map(|r| trees::tidy(&self.root.join(trees::between(r, Path::new(&t.path)))));
            t.near = near.filter(|n| self.has(n)).map(|n| n.to_string_lossy().into_owned());
        }
        all
    }

    /// The way from the repository to a folder on the same server, and that folder.
    pub fn farther(&self, path: &str) -> Result<(String, String), Problem> {
        let near = trees::tidy(&self.root.join(path.trim()));
        if !self.has(&near) {
            return Err(Fault::other(format!("Choose a folder on {}, where the repository is.", mount::short(&self.spot.host))).into());
        }
        Ok((trees::between(&self.root, &near).to_string_lossy().into_owned(), near.to_string_lossy().into_owned()))
    }

    fn has(&self, near: &Path) -> bool {
        mount::find(near).is_some_and(|s| s.host == self.spot.host)
    }

    fn begin(&self, link: &Arc<Link>) -> Result<Opened, Problem> {
        // steps to undo are numbered from here on, so that those of an earlier connection fit nothing
        let epoch = self.epoch.fetch_add(1, Ordering::Relaxed);
        let opened: Opened = link.ask(0, "open", &(&self.spot.there, pack(&epoch.wrapping_mul(1_000_000))?))?;
        locked(&link.ears.progress).insert(opened.session, self.done.clone());
        Ok(opened)
    }

    fn reach(&self) -> Result<(Arc<Link>, u32), Problem> {
        let mut now = locked(&self.now);
        if let Some((link, session)) = now.as_ref().filter(|(l, _)| l.alive()) {
            return Ok((link.clone(), *session));
        }
        let link = self.host.link()?;
        let session = self.begin(&link)?.session;
        *locked(&self.last) = None;
        *now = Some((link.clone(), session));
        Ok((link, session))
    }

    pub fn call<T: DeserializeOwned>(&self, what: &str, args: &impl Serialize) -> Result<T, Problem> {
        let (link, session) = self.reach()?;
        link.ask(session, what, args).inspect_err(|p| self.host.note(p))
    }

    /// Some of it may have worked, and the rest asks for a password.
    pub fn noting(&self, done: Result<DeletedInfo, Problem>) -> Result<DeletedInfo, Problem> {
        done.inspect(|d| d.trouble.iter().for_each(|p| self.host.note(p)))
    }

    /// Something for the running work. The window asks for it, so this never waits.
    pub fn nudge(&self, how: Nudge) {
        if let Some((link, session)) = self.now.try_lock().ok().and_then(|n| n.clone()) {
            let _ = link.to.send(Say::Nudge { session, how });
        }
    }

    pub fn host(&self) -> String {
        mount::short(&self.host.name).into()
    }

    /// Whether the connection is gone.
    pub fn cut_off(&self) -> bool {
        // while someone is connecting, it is as it was
        if let Ok(now) = self.now.try_lock() {
            self.cut.store(now.as_ref().is_none_or(|(l, _)| !l.alive()), Ordering::Relaxed);
        }
        self.cut.load(Ordering::Relaxed)
    }

    /// Without a connection nothing changes, and with a new one everything may have.
    pub fn pulse(&self) -> i64 {
        if let Ok(now) = self.call::<i64>("pulse", &()) {
            self.pulse.store(now ^ i64::from(self.epoch.load(Ordering::Relaxed)), Ordering::Relaxed);
        }
        self.pulse.load(Ordering::Relaxed)
    }

    pub fn look(&self, limit: u32) -> Result<Seen, Problem> {
        for again in [false, true] {
            let (link, session) = self.reach()?;
            let base = locked(&self.last).clone().filter(|_| !again);
            let news: LookPack = link.ask(session, "look", &(limit, base.as_ref().map(|b| b.0)))?;
            let empty = Arc::new(vec![Vec::new(); news.history.len()]);
            let old = base.filter(|b| news.base == Some(b.0)).map_or(empty, |b| b.1);
            let parts: Option<Vec<_>> = news.history.iter().zip(old.iter()).map(|(patch, old)| patch.on(old)).collect();
            let Some((parts, history)) = parts.and_then(|p| History::unpack(&p, self.known.clone()).map(|h| (p, h))) else { continue };
            history.learn(news.words.into_iter().filter_map(|(id, w)| Some((gix::ObjectId::try_from(id.as_slice()).ok()?, w))));
            *locked(&self.last) = Some((news.number, Arc::new(parts)));
            return Ok(Seen { number: news.number, state: news.state, history: Arc::new(history), link, session });
        }
        Err(Fault::other("The server gave an answer that makes no sense.").into())
    }
}

impl Seen {
    /// Gets the texts of these rows that aren't here yet.
    pub fn read(&self, start: u32, count: u32) {
        let missing = self.history.unread(start, count);
        if missing.is_empty() {
            return;
        }
        // without them the rows stay as they are, and are asked for again later
        if let Ok(words) = self.link.ask::<Vec<(Vec<u8>, _)>>(self.session, "words", &(self.number, start, count)) {
            self.history.learn(words.into_iter().filter_map(|(id, w)| Some((gix::ObjectId::try_from(id.as_slice()).ok()?, w))));
        }
    }

    pub fn taken(&self) -> Result<AbsorbedInfo, Problem> {
        self.link.ask(self.session, "taken", &self.number)
    }

    pub fn search(&self, sought: Sought, finder: bool) -> Result<Vec<u32>, Problem> {
        self.link.ask(self.session, "search", &(self.number, sought, finder))
    }
}

impl Drop for Far {
    fn drop(&mut self) {
        if let Some((link, session)) = locked(&self.now).take() {
            locked(&link.ears.progress).remove(&session);
            let _ = link.to.send(Say::Nudge { session, how: Nudge::Close });
        }
    }
}

use std::collections::HashMap;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

use flutter_rust_bridge::frb;

use super::types::{DiffLine, Identity, Problem, ProblemKind, RepoPeek};
use crate::far::link;
use crate::git::{cli::Stop, conflict, errand, keys, library, ops, repo::Repo, sample};

/// Finds the repositories in a folder and a few levels below it.
pub fn find_repositories(folder: String, deep: u32) -> Vec<String> {
    let folder = Path::new(&folder);
    if let Some(Ok(found)) = link::about::<Vec<String>>(folder, "find", deep) {
        return found.into_iter().map(|p| if p.is_empty() { folder.into() } else { folder.join(p) }.to_string_lossy().into_owned()).collect();
    }
    library::find(folder, deep as usize).into_iter().map(|p| p.to_string_lossy().into_owned()).collect()
}

/// What the list says about a repository.
pub fn peek_repository(path: String) -> Result<RepoPeek, Problem> {
    if let Some(done) = link::about(Path::new(&path), "peek", ()) {
        return done;
    }
    Ok(library::peek(Path::new(&path))?.into())
}

/// Lets git work in a folder that another user owns.
pub fn trust_folder(path: String) -> Result<(), Problem> {
    if let Some(done) = link::about(Path::new(&path), "trust", ()) {
        return done;
    }
    Ok(Repo::trust(Path::new(&path))?)
}

/// Starts a repository in a folder.
pub fn start_repository(path: String) -> Result<(), Problem> {
    if let Some(done) = link::about(Path::new(&path), "start", ()) {
        return done;
    }
    Ok(ops::init(Path::new(&path))?)
}

/// Builds the sample project inside `folder` and returns its path.
pub fn make_sample(folder: String) -> Result<String, Problem> {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64);
    Ok(sample::create(Path::new(&folder), now)?.to_string_lossy().into_owned())
}

/// Lines of code in the colours of a file. With `open`, tabs are opened up like everywhere else that code is shown.
#[frb(sync)]
pub fn colour_lines(path: String, lines: Vec<String>, open: bool) -> Vec<DiffLine> {
    conflict::colour(&path, lines, open).into_iter().map(Into::into).collect()
}

/// Uses this name and password for a server until the app closes. With `keep`, git's own password store gets them too,
/// once they have worked.
#[frb(sync)]
pub fn sign_in(server: String, user: String, password: String, keep: bool) -> Result<(), Problem> {
    keys::check(&server, &user, &password)?;
    if link::sign_in(&server, &user, &password, keep) {
        return Ok(());
    }
    Ok(keys::sign_in(&server, &user, &password, keep)?)
}

/// Forgets the name and password for a server. What git keeps itself stays there.
#[frb(sync)]
pub fn sign_out(server: String) {
    keys::sign_out(&server);
}

/// The name and email address git writes into commits: in this repository, or usually. Empty when it has none.
pub fn git_identity(path: Option<String>) -> Result<Identity, Problem> {
    if let Some(who) = path.as_deref().and_then(|p| link::about(Path::new(p), "identity", ())) {
        let (name, email, own) = who?;
        return Ok(Identity { name, email, own });
    }
    let (name, email, own) = ops::identity(path.as_deref().map(Path::new))?;
    Ok(Identity { name, email, own })
}

/// Changes what git usually writes into commits.
pub fn set_git_identity(name: String, email: String) -> Result<(), Problem> {
    ops::set_identity(None, &name, &email, true)?;
    link::lend();
    Ok(())
}

/// The folder name a clone of `url` gets, or nothing when that isn't an address.
#[frb(sync)]
pub fn clone_name(url: String) -> Option<String> {
    ops::clone_name(&url)
}

/// The server a folder is on, when it is mounted from there and git could run there.
pub fn server_of(path: String) -> Option<String> {
    link::candidate(Path::new(&path))
}

/// Says whether git should run on a server for the folders it has. Repositories that are open stay as they are.
#[frb(sync)]
pub fn use_server(host: String, on: bool) {
    link::allow(&host, on);
}

/// Connects to a server that git should run on, and puts our program there if it isn't yet.
pub fn reach_server(host: String) -> Result<(), Problem> {
    link::connect(&host)
}

/// Takes our program off a server. Git runs on this computer again.
pub fn leave_server(host: String) -> Result<(), Problem> {
    link::leave(&host)
}

/// On Windows, some programs are scripts, which have to be found first. Its shell must not do that: it would take a part
/// of a name such as `a&b` for a command, and a script in the repository for the program.
fn program(command: &[String], folder: &Path) -> Command {
    let (first, rest) = command.split_first().map_or(("", &[][..]), |(f, r)| (f.as_str(), r));
    let mut c = if cfg!(windows) { Command::new(errand::whereabouts(first, folder)) } else { Command::new(first) };
    c.args(rest);
    c
}

fn unstarted(command: &[String], e: &std::io::Error) -> Problem {
    let name = command.first().map_or("", String::as_str);
    Problem { kind: ProblemKind::Other, message: format!("{name} didn't start"), detail: e.to_string(), ask: None }
}

/// What a program on this computer answers, or nothing when it isn't there or fails.
///
/// The app must not wait for programs itself: while it does, Dart collects every process that ends, those of git too, and
/// git's work here then looks as if it had failed.
pub fn ask_program(command: Vec<String>) -> Option<String> {
    let mut c = program(&command, Path::new(""));
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000); // no console window
    let out = c.stdin(Stdio::null()).stderr(Stdio::null()).output().ok()?;
    out.status.success().then(|| String::from_utf8_lossy(&out.stdout).trim().to_string())
}

/// Another program that was started from here, and may stay open for long.
#[frb(opaque)]
pub struct Running(Mutex<Child>);

impl Running {
    /// What it prints goes where the app's own words go. On Windows, one that works in a console gets a window for it.
    pub fn start(command: Vec<String>, folder: String) -> Result<Running, Problem> {
        let mut c = program(&command, Path::new(&folder));
        c.current_dir(&folder);
        let child = if cfg!(windows) { errand::on_its_own(&mut c) } else { c.stdin(Stdio::null()).spawn() };
        Ok(Running(Mutex::new(child.map_err(|e| unstarted(&command, &e))?)))
    }

    /// The code it ended with, or nothing while it runs.
    #[frb(sync)]
    pub fn ended(&self) -> Option<i32> {
        match self.0.lock().unwrap_or_else(|e| e.into_inner()).try_wait() {
            Ok(None) => None,
            Ok(Some(how)) => Some(how.code().unwrap_or(-1)),
            Err(_) => Some(-1),
        }
    }
}

/// A command of the person's own, which runs while the app goes on. What it prints is kept for them.
#[frb(opaque)]
pub struct Errand(errand::Errand);

impl Errand {
    /// Starts a program with exactly these words. No shell reads them, so that a name can't turn into a command.
    /// `names` are there for a shell that the command itself starts.
    pub fn start(command: Vec<String>, folder: String, names: HashMap<String, String>) -> Result<Errand, Problem> {
        errand::Errand::start(&command, Path::new(&folder), names).map(Errand).map_err(|e| unstarted(&command, &e))
    }

    /// How often it printed something.
    #[frb(sync)]
    pub fn turn(&self) -> u32 {
        self.0.turn()
    }

    /// What it printed, or the last part of it when that is a lot.
    #[frb(sync)]
    pub fn said(&self) -> String {
        self.0.said()
    }

    /// Whether [`Self::said`] leaves out the beginning.
    #[frb(sync)]
    pub fn cut(&self) -> bool {
        self.0.cut()
    }

    /// The code it ended with, or nothing while it runs.
    #[frb(sync)]
    pub fn ended(&self) -> Option<i32> {
        self.0.ended()
    }

    /// Asks it to stop, and makes it stop the second time.
    #[frb(sync)]
    pub fn stop(&self) {
        self.0.stop();
    }
}

/// One clone, from start to end.
#[frb(opaque)]
pub struct Cloning {
    stop: Stop,
    done: Arc<AtomicU32>,
    /// The same clone, when it runs on a server.
    far: Mutex<Option<link::Running>>,
    /// Keeps a second run from sharing the numbers above.
    once: Mutex<()>,
}

impl Cloning {
    #[frb(sync)]
    pub fn new() -> Cloning {
        Cloning { stop: Stop::default(), done: Arc::default(), far: Mutex::default(), once: Mutex::new(()) }
    }

    /// Clones into a new folder inside `parent` and returns that folder. With `recent`, older history stays on the server.
    pub fn run(&self, url: String, parent: String, recent: bool) -> Result<String, Problem> {
        let _once = self.once.lock().unwrap_or_else(|e| e.into_inner());
        let begun = |running: link::Running| {
            let mut far = self.far.lock().unwrap_or_else(|e| e.into_inner());
            let running = far.insert(running);
            // it may have been stopped while we connected
            if self.stop.asked() {
                running.stop();
            }
        };
        if let Some(done) = link::clone(&url, Path::new(&parent), recent, &self.done, begun) {
            return Ok(done?.to_string_lossy().into_owned());
        }
        let to = ops::clone(&url, Path::new(&parent), recent, &self.stop, |p| self.done.store((p * 1000.0) as u32, Ordering::Relaxed))?;
        Ok(to.to_string_lossy().into_owned())
    }

    /// From 0 to 1.
    #[frb(sync)]
    pub fn progress(&self) -> f64 {
        f64::from(self.done.load(Ordering::Relaxed)) / 1000.0
    }

    #[frb(sync)]
    pub fn stop(&self) {
        let far = self.far.lock().unwrap_or_else(|e| e.into_inner());
        self.stop.stop();
        if let Some(running) = far.as_ref() {
            running.stop();
        }
    }

    /// The server it runs on, if it isn't this computer.
    #[frb(sync)]
    pub fn server(&self) -> Option<String> {
        self.far.lock().unwrap_or_else(|e| e.into_inner()).as_ref().map(|r| r.host.clone())
    }
}

impl Default for Cloning {
    fn default() -> Self {
        Self::new()
    }
}

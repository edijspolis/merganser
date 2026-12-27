use std::path::Path;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Mutex;

use flutter_rust_bridge::frb;

use super::types::{Identity, Problem, RepoPeek};
use crate::far::link;
use crate::git::{cli::Stop, keys, library, ops, repo::Repo, sample};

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
        let (name, email) = who?;
        return Ok(Identity { name, email });
    }
    let (name, email) = ops::identity(path.as_deref().map(Path::new))?;
    Ok(Identity { name, email })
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

/// One clone, from start to end.
#[frb(opaque)]
pub struct Cloning {
    stop: Stop,
    done: AtomicU32,
    /// Keeps a second run from sharing the numbers above.
    once: Mutex<()>,
}

impl Cloning {
    #[frb(sync)]
    pub fn new() -> Cloning {
        Cloning { stop: Stop::default(), done: AtomicU32::new(0), once: Mutex::new(()) }
    }

    /// Clones into a new folder inside `parent` and returns that folder.
    pub fn run(&self, url: String, parent: String) -> Result<String, Problem> {
        let _once = self.once.lock().unwrap_or_else(|e| e.into_inner());
        let to = ops::clone(&url, Path::new(&parent), &self.stop, |p| self.done.store((p * 1000.0) as u32, Ordering::Relaxed))?;
        Ok(to.to_string_lossy().into_owned())
    }

    /// From 0 to 1.
    #[frb(sync)]
    pub fn progress(&self) -> f64 {
        f64::from(self.done.load(Ordering::Relaxed)) / 1000.0
    }

    #[frb(sync)]
    pub fn stop(&self) {
        self.stop.stop();
    }
}

impl Default for Cloning {
    fn default() -> Self {
        Self::new()
    }
}

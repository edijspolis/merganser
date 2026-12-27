use std::path::Path;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Mutex;

use flutter_rust_bridge::frb;

use super::types::{Identity, Problem, RepoPeek};
use crate::git::{cli::Stop, keys, library, ops, repo::Repo, sample};

/// Finds the repositories in a folder and a few levels below it.
pub fn find_repositories(folder: String, deep: u32) -> Vec<String> {
    library::find(Path::new(&folder), deep as usize).into_iter().map(|p| p.to_string_lossy().into_owned()).collect()
}

/// What the list says about a repository.
pub fn peek_repository(path: String) -> Result<RepoPeek, Problem> {
    Ok(library::peek(Path::new(&path))?.into())
}

/// Lets git work in a folder that another user owns.
pub fn trust_folder(path: String) -> Result<(), Problem> {
    Ok(Repo::trust(Path::new(&path))?)
}

/// Starts a repository in a folder.
pub fn start_repository(path: String) -> Result<(), Problem> {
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
    Ok(keys::sign_in(&server, &user, &password, keep)?)
}

/// The name and email address git writes into commits: in this repository, or usually. Empty when it has none.
pub fn git_identity(path: Option<String>) -> Result<Identity, Problem> {
    let (name, email) = ops::identity(path.as_deref().map(Path::new))?;
    Ok(Identity { name, email })
}

/// Changes what git usually writes into commits.
pub fn set_git_identity(name: String, email: String) -> Result<(), Problem> {
    Ok(ops::set_identity(None, &name, &email, true)?)
}

/// The folder name a clone of `url` gets, or nothing when that isn't an address.
#[frb(sync)]
pub fn clone_name(url: String) -> Option<String> {
    ops::clone_name(&url)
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

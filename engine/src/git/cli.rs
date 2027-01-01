//! Runs the installed git program.

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use super::{told, Fault, FaultKind, Outcome};

pub struct Ran {
    pub code: i32,
    pub out: Vec<u8>,
    pub err: String,
}

impl Ran {
    pub fn ok(&self) -> bool {
        self.code == 0
    }

    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.out).trim_end_matches(['\n', '\r']).to_string()
    }

    /// Everything git printed; some commands explain a failure on the normal output.
    pub fn printed(&self) -> String {
        let out = String::from_utf8_lossy(&self.out);
        if out.trim().is_empty() {
            self.err.clone()
        } else {
            format!("{}\n{}", self.err.trim_end(), out)
        }
    }
}

/// A git command that never waits for typed input, always speaks English to us, and takes paths literally.
fn plain(dir: &Path) -> Command {
    let mut c = Command::new("git");
    c.current_dir(dir)
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_LITERAL_PATHSPECS", "1")
        // a big file that can't be downloaded shouldn't leave git halfway
        .env("GIT_LFS_SKIP_DOWNLOAD_ERRORS", "1")
        .env("GIT_EDITOR", "true")
        .env("LANGUAGE", "en")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    for name in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_PREFIX"] {
        c.env_remove(name);
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(0x0800_0000); // no console window
    }
    c
}

/// A git command that may change something.
pub fn git(dir: &Path) -> Command {
    let mut c = plain(dir);
    if let Some((name, email)) = lent(dir) {
        c.env("GIT_CONFIG_COUNT", "2").env("GIT_CONFIG_KEY_0", "user.name").env("GIT_CONFIG_VALUE_0", name);
        c.env("GIT_CONFIG_KEY_1", "user.email").env("GIT_CONFIG_VALUE_1", email);
    }
    c
}

/// Like [`git`], for looking only: takes no locks, so it can't get in the way of a git running elsewhere.
pub fn look(dir: &Path) -> Command {
    let mut c = plain(dir);
    // `git diff` writes down what it found out about unchanged files, whatever the variable says
    c.env("GIT_OPTIONAL_LOCKS", "0").args(["-c", "diff.autoRefreshIndex=false"]);
    c
}

/// Who commits, when that isn't up to the computer git runs on. See [`crate::far`].
static LENT: Mutex<Option<(String, String)>> = Mutex::new(None);

/// Whether folders have a name and email address of their own, and when we looked.
static OWN: Mutex<Option<HashMap<PathBuf, (Instant, bool)>>> = Mutex::new(None);

/// Commits as this person from now on, except where a repository says something else itself.
pub fn lend(name: String, email: String) {
    let who = (!name.is_empty() && !email.is_empty()).then_some((name, email));
    *LENT.lock().unwrap_or_else(|e| e.into_inner()) = who;
}

/// Looks again whether folders have a name and email address of their own, as that has just changed.
pub fn forget_own() {
    *OWN.lock().unwrap_or_else(|e| e.into_inner()) = None;
}

/// The name and email address lent to the repository in this folder.
pub fn lent(dir: &Path) -> Option<(String, String)> {
    let who = LENT.lock().unwrap_or_else(|e| e.into_inner()).clone()?;
    let mut own = OWN.lock().unwrap_or_else(|e| e.into_inner());
    let own = own.get_or_insert_default();
    let has_own = match own.get(dir) {
        Some((at, has)) if at.elapsed() < Duration::from_secs(3) => *has,
        _ => {
            let has = run(plain(dir).args(["config", "--local", "--includes", "--get", "user.email"]), None).is_ok_and(|r| r.ok());
            own.insert(dir.into(), (Instant::now(), has));
            has
        }
    };
    (!has_own).then_some(who)
}

fn missing(e: std::io::Error) -> Fault {
    if e.kind() == std::io::ErrorKind::NotFound {
        Fault::new(FaultKind::NoGit, "Git isn't installed on this computer.")
    } else {
        Fault::other(format!("Git couldn't start: {e}."))
    }
}

/// Runs to the end whatever the result.
pub fn run(c: &mut Command, input: Option<&[u8]>) -> Outcome<Ran> {
    if input.is_some() {
        c.stdin(Stdio::piped());
    }
    let told = told::begins(c);
    let mut child = match c.spawn() {
        Ok(child) => child,
        Err(e) => {
            told.ends(-1, &e.to_string());
            return Err(missing(e));
        }
    };
    let out = std::thread::scope(|s| {
        if let (Some(bytes), Some(mut pipe)) = (input, child.stdin.take()) {
            // git may stop reading early; what it says about that matters more than the broken pipe
            s.spawn(move || pipe.write_all(bytes).ok());
        }
        child.wait_with_output()
    })?;
    let ran = Ran { code: out.status.code().unwrap_or(-1), out: out.stdout, err: String::from_utf8_lossy(&out.stderr).into_owned() };
    told.ends(ran.code, &ran.printed());
    Ok(ran)
}

/// Runs and turns a failure into a [`Fault`].
pub fn done(c: &mut Command, input: Option<&[u8]>) -> Outcome<Ran> {
    let ran = run(c, input)?;
    if ran.ok() {
        Ok(ran)
    } else {
        Err(Fault::from_git(&ran.printed()))
    }
}

/// Lets another thread stop a slow command.
#[derive(Default)]
pub struct Stop {
    asked: AtomicBool,
    child: Mutex<Option<Child>>,
    #[cfg(windows)]
    family: Mutex<Option<Family>>,
}

/// A program on Windows with everything it starts. Stopping only git would leave its helpers behind, and those keep
/// what we read from open.
#[cfg(windows)]
struct Family(std::os::windows::io::OwnedHandle);

#[cfg(windows)]
impl Family {
    fn of(child: &Child) -> Option<Self> {
        use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
        use windows_sys::Win32::System::JobObjects::{AssignProcessToJobObject, CreateJobObjectW};
        // SAFETY: the job is a new handle that nobody else closes, and the child is alive as long as it is borrowed
        unsafe {
            let job = CreateJobObjectW(std::ptr::null(), std::ptr::null());
            if job.is_null() {
                return None;
            }
            let job = OwnedHandle::from_raw_handle(job);
            (AssignProcessToJobObject(job.as_raw_handle(), child.as_raw_handle()) != 0).then_some(Self(job))
        }
    }

    fn stop(&self) {
        use std::os::windows::io::AsRawHandle;
        // SAFETY: the handle is open as long as this exists
        unsafe { windows_sys::Win32::System::JobObjects::TerminateJobObject(self.0.as_raw_handle(), 1) };
    }
}

impl Stop {
    /// Starts a program that this can stop, with everything the program starts itself.
    pub fn start(&self, c: &mut Command) -> std::io::Result<()> {
        #[cfg(unix)]
        std::os::unix::process::CommandExt::process_group(c, 0);
        let child = c.spawn()?;
        #[cfg(windows)]
        {
            *self.family.lock().unwrap_or_else(|e| e.into_inner()) = Family::of(&child);
        }
        *self.child.lock().unwrap_or_else(|e| e.into_inner()) = Some(child);
        Ok(())
    }

    /// The code that what was started ended with, or nothing while it runs. Afterwards there is nothing left to stop.
    pub fn ended(&self) -> Option<i32> {
        let mut child = self.child.lock().unwrap_or_else(|e| e.into_inner());
        let code = match child.as_mut()?.try_wait() {
            Ok(None) => return None,
            Ok(Some(how)) => how.code().unwrap_or(-1),
            Err(_) => -1,
        };
        *child = None;
        Some(code)
    }

    /// For a program that doesn't listen when it is asked nicely.
    pub fn force(&self) {
        #[cfg(unix)]
        if let Some(group) = self.child.lock().unwrap_or_else(|e| e.into_inner()).as_ref().and_then(|c| rustix::process::Pid::from_raw(c.id() as i32)) {
            let _ = rustix::process::kill_process_group(group, rustix::process::Signal::KILL);
        }
        #[cfg(not(unix))]
        self.stop();
    }

    pub fn stop(&self) {
        self.asked.store(true, Ordering::SeqCst);
        if let Some(child) = self.child.lock().unwrap_or_else(|e| e.into_inner()).as_mut() {
            // asked nicely, git clears its half finished files away
            #[cfg(unix)]
            if let Some(group) = rustix::process::Pid::from_raw(child.id() as i32) {
                let _ = rustix::process::kill_process_group(group, rustix::process::Signal::TERM);
            }
            #[cfg(windows)]
            if let Some(family) = self.family.lock().unwrap_or_else(|e| e.into_inner()).as_ref() {
                family.stop();
            }
            #[cfg(not(unix))]
            let _ = child.kill();
        }
    }

    pub fn asked(&self) -> bool {
        self.asked.load(Ordering::SeqCst)
    }
}

/// Runs a slow command and reports each step it prints, such as `Receiving objects:  45%`.
pub fn watched(c: &mut Command, stop: &Stop, step: impl FnMut(&str)) -> Outcome<Ran> {
    heard(c, stop, false, step)
}

/// The same for git-lfs, which says how far it is on the normal output.
pub fn watched_aloud(c: &mut Command, stop: &Stop, step: impl FnMut(&str)) -> Outcome<Ran> {
    heard(c, stop, true, step)
}

fn heard(c: &mut Command, stop: &Stop, aloud: bool, mut step: impl FnMut(&str)) -> Outcome<Ran> {
    // some git commands are scripts, which don't pass on that they should stop, so the whole family is told
    #[cfg(unix)]
    std::os::unix::process::CommandExt::process_group(c, 0);
    let told = told::begins(c);
    let mut child = match c.spawn() {
        Ok(child) => child,
        Err(e) => {
            told.ends(-1, &e.to_string());
            return Err(missing(e));
        }
    };
    let (stdout, stderr) = (child.stdout.take().expect("piped"), child.stderr.take().expect("piped"));
    let (mut quiet, loud): (Box<dyn Read + Send>, Box<dyn Read>) = if aloud { (Box::new(stderr), Box::new(stdout)) } else { (Box::new(stdout), Box::new(stderr)) };
    #[cfg(windows)]
    {
        *stop.family.lock().unwrap_or_else(|e| e.into_inner()) = Family::of(&child);
    }
    *stop.child.lock().unwrap_or_else(|e| e.into_inner()) = Some(child);
    if stop.asked() {
        stop.stop(); // asked before there was anything to stop
    }
    let (mut out, mut err) = (Vec::new(), String::new());
    std::thread::scope(|s| {
        s.spawn(|| quiet.read_to_end(&mut out).ok());
        let mut lines = BufReader::new(loud);
        let mut line = Vec::new();
        // progress lines end in a carriage return, so read up to either
        while let Ok(buf) = lines.fill_buf() {
            if buf.is_empty() {
                break;
            }
            let end = buf.iter().position(|b| *b == b'\r' || *b == b'\n');
            let take = end.map_or(buf.len(), |i| i + 1);
            line.extend_from_slice(&buf[..take]);
            lines.consume(take);
            if end.is_some() {
                let text = String::from_utf8_lossy(&line).trim_end().to_string();
                line.clear();
                if !text.is_empty() {
                    step(&text);
                    // an address can have a % in it too
                    if !text.contains('%') || text.starts_with("fatal: ") {
                        err.push_str(&text);
                        err.push('\n');
                    }
                }
            }
        }
    });
    let mut child = stop.child.lock().unwrap_or_else(|e| e.into_inner()).take().expect("put there above");
    if aloud {
        (out, err) = (err.into_bytes(), String::from_utf8_lossy(&out).into_owned());
    }
    let ran = Ran { code: child.wait()?.code().unwrap_or(-1), out, err };
    told.ends(ran.code, &ran.printed());
    if stop.asked() {
        Err(Fault::new(FaultKind::Stopped, "Stopped."))
    } else if ran.ok() {
        Ok(ran)
    } else {
        Err(Fault::from_git(&ran.printed()))
    }
}

/// `Receiving objects:  45% (9/20)` → 0.45
pub fn percent(step: &str) -> Option<f64> {
    let end = step.find('%')?;
    let digits = step[..end].trim_end();
    let start = digits.rfind(|c: char| !c.is_ascii_digit()).map_or(0, |i| i + 1);
    digits[start..].parse::<f64>().ok().map(|n| n / 100.0)
}

/// Splits `-z` output.
pub fn fields(out: &[u8]) -> impl Iterator<Item = &[u8]> {
    out.split(|b| *b == 0).filter(|f| !f.is_empty())
}

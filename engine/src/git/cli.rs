//! Runs the installed git program.

use std::io::{BufRead, BufReader, Read, Write};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;

use super::{Fault, FaultKind, Outcome};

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
pub fn git(dir: &Path) -> Command {
    let mut c = Command::new("git");
    c.current_dir(dir)
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_LITERAL_PATHSPECS", "1")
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

/// Like [`git`], for looking only: takes no locks, so it can't get in the way of a git running elsewhere.
pub fn look(dir: &Path) -> Command {
    let mut c = git(dir);
    c.env("GIT_OPTIONAL_LOCKS", "0");
    c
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
    let mut child = c.spawn().map_err(missing)?;
    let out = std::thread::scope(|s| {
        if let (Some(bytes), Some(mut pipe)) = (input, child.stdin.take()) {
            // git may stop reading early; what it says about that matters more than the broken pipe
            s.spawn(move || pipe.write_all(bytes).ok());
        }
        child.wait_with_output()
    })?;
    Ok(Ran { code: out.status.code().unwrap_or(-1), out: out.stdout, err: String::from_utf8_lossy(&out.stderr).into_owned() })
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
}

impl Stop {
    pub fn stop(&self) {
        self.asked.store(true, Ordering::SeqCst);
        if let Some(child) = self.child.lock().unwrap_or_else(|e| e.into_inner()).as_mut() {
            // asked nicely, git clears its half finished files away
            #[cfg(unix)]
            let _ = Command::new("kill").arg(child.id().to_string()).status();
            #[cfg(not(unix))]
            let _ = child.kill();
        }
    }

    pub fn asked(&self) -> bool {
        self.asked.load(Ordering::SeqCst)
    }
}

/// Runs a slow command and reports each step it prints, such as `Receiving objects:  45%`.
pub fn watched(c: &mut Command, stop: &Stop, mut step: impl FnMut(&str)) -> Outcome<Ran> {
    let mut child = c.spawn().map_err(missing)?;
    let mut stdout = child.stdout.take().expect("piped");
    let stderr = child.stderr.take().expect("piped");
    *stop.child.lock().unwrap_or_else(|e| e.into_inner()) = Some(child);
    if stop.asked() {
        stop.stop(); // asked before there was anything to stop
    }
    let (mut out, mut err) = (Vec::new(), String::new());
    std::thread::scope(|s| {
        s.spawn(|| stdout.read_to_end(&mut out).ok());
        let mut lines = BufReader::new(stderr);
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
    let ran = Ran { code: child.wait()?.code().unwrap_or(-1), out, err };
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

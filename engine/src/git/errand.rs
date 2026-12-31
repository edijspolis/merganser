//! Commands of the person's own, which run while the app goes on.

use std::collections::HashMap;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use super::cli::Stop;

/// What a command printed, and how often that changed.
#[derive(Default)]
struct Printed {
    bytes: Vec<u8>,
    /// The beginning is gone, as it was too much.
    cut: bool,
    turn: u32,
    over: bool,
}

/// A command of the person's own, which runs while the app goes on. What it prints is kept for them.
pub struct Errand {
    stop: Stop,
    asked: AtomicBool,
    printed: Arc<Mutex<Printed>>,
    ended: Mutex<Option<(i32, Instant)>>,
}

/// How much of what a command printed is kept, from the end.
const KEPT: usize = 64 * 1024;

impl Errand {
    pub fn start(command: &[String], folder: &Path, names: HashMap<String, String>) -> io::Result<Self> {
        let (first, rest) = command.split_first().ok_or(io::ErrorKind::NotFound)?;
        let (mut out, into) = io::pipe()?;
        let stop = Stop::default();
        {
            let mut c = Command::new(whereabouts(first, folder));
            c.args(rest).current_dir(folder).envs(names).stdin(Stdio::null());
            c.stdout(into.try_clone()?).stderr(into);
            #[cfg(windows)]
            std::os::windows::process::CommandExt::creation_flags(&mut c, 0x0800_0000); // no console window
            stop.start(&mut c)?;
            // this end of the pipe closes here, or reading would never come to an end
        }
        let printed = Arc::new(Mutex::new(Printed::default()));
        let to = printed.clone();
        std::thread::spawn(move || {
            let mut some = [0; 8192];
            loop {
                let n = match out.read(&mut some) {
                    Ok(n) => n,
                    Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                    Err(_) => 0,
                };
                let mut p = to.lock().unwrap_or_else(|e| e.into_inner());
                if n == 0 {
                    p.over = true;
                    return;
                }
                p.bytes.extend_from_slice(&some[..n]);
                p.turn += 1;
                if p.bytes.len() > 2 * KEPT {
                    let from = p.bytes.len() - KEPT;
                    p.bytes.drain(..from);
                    p.cut = true;
                }
            }
        });
        Ok(Self { stop, asked: AtomicBool::new(false), printed, ended: Mutex::new(None) })
    }

    /// How often it printed something.
    pub fn turn(&self) -> u32 {
        self.printed.lock().unwrap_or_else(|e| e.into_inner()).turn
    }

    /// What it printed, or the last part of it when that is a lot.
    pub fn said(&self) -> String {
        let p = self.printed.lock().unwrap_or_else(|e| e.into_inner());
        let from = p.bytes.len().saturating_sub(KEPT);
        // not from the middle of a line
        let from = if from > 0 || p.cut { from + p.bytes[from..].iter().position(|b| *b == b'\n').map_or(0, |i| i + 1) } else { 0 };
        readable(&String::from_utf8_lossy(&p.bytes[from..]))
    }

    /// Whether [`Self::said`] leaves out the beginning.
    pub fn cut(&self) -> bool {
        let p = self.printed.lock().unwrap_or_else(|e| e.into_inner());
        p.cut || p.bytes.len() > KEPT
    }

    /// The code it ended with, or nothing while it runs.
    pub fn ended(&self) -> Option<i32> {
        let mut ended = self.ended.lock().unwrap_or_else(|e| e.into_inner());
        if ended.is_none() {
            *ended = self.stop.ended().map(|code| (code, Instant::now()));
        }
        let (code, at) = (*ended)?;
        // its last words may still be on the way. What it left running keeps the pipe open, and isn't waited for
        let over = self.printed.lock().unwrap_or_else(|e| e.into_inner()).over;
        (over || at.elapsed() > Duration::from_millis(500)).then_some(code)
    }

    /// Asks it to stop, and makes it stop the second time.
    pub fn stop(&self) {
        if self.asked.swap(true, Ordering::SeqCst) {
            self.stop.force();
        } else {
            self.stop.stop();
        }
    }
}

/// Starts a program that people use by itself, such as an editor. Windows gives one that works in a console a window of
/// its own. A script gets none, but what it starts does, or each start of an editor would come with an empty window.
pub fn on_its_own(c: &mut Command) -> io::Result<Child> {
    #[cfg(windows)]
    {
        use windows_sys::Win32::System::Console::{GetStdHandle, SetStdHandle, STD_ERROR_HANDLE, STD_INPUT_HANDLE, STD_OUTPUT_HANDLE};
        use windows_sys::Win32::System::Threading::{CREATE_NEW_CONSOLE, DETACHED_PROCESS};
        static ONE: Mutex<()> = Mutex::new(());
        let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
        let script = Path::new(c.get_program()).extension().is_some_and(|e| e.eq_ignore_ascii_case("cmd") || e.eq_ignore_ascii_case("bat"));
        std::os::windows::process::CommandExt::creation_flags(c, if script { DETACHED_PROCESS } else { CREATE_NEW_CONSOLE });
        // it only reads from its window and writes to it when it isn't given what the app itself has, as from a terminal
        // SAFETY: these only read and set which handles the process has, and they are put back
        let own = [STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE].map(|which| unsafe {
            let had = GetStdHandle(which);
            SetStdHandle(which, std::ptr::null_mut());
            (which, had)
        });
        let child = c.spawn();
        for (which, had) in own {
            // SAFETY: as above
            unsafe { SetStdHandle(which, had) };
        }
        child
    }
    #[cfg(not(windows))]
    c.spawn()
}

/// Where a program is. One with a folder in its name is looked for from the repository, and any other never is.
pub fn whereabouts(name: &str, folder: &Path) -> PathBuf {
    let path = Path::new(name);
    let full = if path.components().count() > 1 || name.starts_with("./") { folder.join(path) } else { path.to_path_buf() };
    if !cfg!(windows) || path.extension().is_some() {
        return full;
    }
    // Windows only finds `.exe` by itself, and much of what is typed there is a script
    let places = if full.is_absolute() { vec![PathBuf::new()] } else { std::env::var_os("PATH").map_or_else(Vec::new, |p| std::env::split_paths(&p).filter(|p| p.is_absolute()).collect()) };
    let there = places.iter().flat_map(|p| ["exe", "cmd", "bat", "com"].map(|end| p.join(&full).with_extension(end)));
    there.into_iter().find(|p| p.is_file()).unwrap_or(full)
}

/// What a terminal would show: without colours, and with only the last state of a line that is written over.
fn readable(text: &str) -> String {
    let mut plain = String::with_capacity(text.len());
    let mut all = text.chars().peekable();
    while let Some(c) = all.next() {
        match c {
            '\x1b' => match all.next() {
                // `ESC [ … letter`
                Some('[') => while all.next().is_some_and(|c| !('@'..='~').contains(&c)) {},
                // `ESC ] … BEL` or `ESC ] … ESC \`, such as the title of the window
                Some(']') => {
                    while let Some(c) = all.next() {
                        if c == '\x07' || (c == '\x1b' && all.next().is_some()) {
                            break;
                        }
                    }
                }
                _ => {}
            },
            '\r' => {
                while all.next_if_eq(&'\r').is_some() {}
                // at the end of a line it means nothing, and the last one may still be written over
                if all.peek().is_some_and(|c| *c != '\n') {
                    plain.truncate(plain.rfind('\n').map_or(0, |i| i + 1));
                }
            }
            '\n' | '\t' => plain.push(c),
            c if c.is_control() => {}
            c => plain.push(c),
        }
    }
    plain
}

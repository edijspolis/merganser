//! The end on the server: a program that answers one app, over its input and output, and ends when the app goes away.

use std::collections::{HashMap, HashSet, VecDeque};
use std::io::{BufReader, BufWriter};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use gix::ObjectId;

use super::calls;
use super::wire::{pack, receive, send, unpack, version, LookPack, Nudge, Opened, Patch, Reply, Say};
use crate::api::session::{Look, Session};
use crate::api::types::{Problem, RepoPeek};
use crate::git::history::Words;
use crate::git::repo::Repo;
use crate::git::{cli, keys, library, ops, Fault, FaultKind};

/// The app says something every half minute, so after this it is gone.
const SILENCE: Duration = Duration::from_secs(180);
/// How long unfinished work may go on without anyone waiting for it.
const FINISH: Duration = Duration::from_secs(600);
/// Looks an app holds at the same time.
const LOOKS: usize = 8;

fn locked<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// An open repository.
pub struct Desk {
    pub session: Session,
    looks: Mutex<VecDeque<(u32, Arc<Look>)>>,
    count: AtomicU32,
    /// The last look as it was sent.
    sent: Mutex<Option<(u32, Vec<Vec<u8>>)>>,
    /// Commits whose texts the app has.
    told: Mutex<HashSet<ObjectId>>,
}

impl Desk {
    fn known(&self, number: u32) -> Option<Arc<Look>> {
        locked(&self.looks).iter().find(|l| l.0 == number).map(|l| l.1.clone())
    }

    /// The look with this number. One from before the connection broke is gone, and a new one says the same about most things.
    pub fn look(&self, number: u32) -> Result<Arc<Look>, Problem> {
        self.known(number).map_or_else(|| self.session.look(1).map(Arc::new), Ok)
    }

    fn new_look(&self, limit: u32, base: Option<u32>) -> Result<LookPack, Problem> {
        let look = Arc::new(self.session.look(limit)?);
        let history = look.history();
        let words = self.news(history.told(history.graph.ids.iter().copied().take(192).chain(around(history.head_row, &history.graph.ids))));
        let (parts, state) = (history.pack(), look.state());
        // one at a time, or the app would get changes to a look it doesn't have
        let mut sent = locked(&self.sent);
        let number = self.count.fetch_add(1, Ordering::Relaxed) + 1;
        let old = sent.as_ref().filter(|s| Some(s.0) == base).map(|s| &s.1);
        let patches = parts.iter().enumerate().map(|(i, p)| Patch::between(old.map_or(&[], |o| &o[i]), p)).collect();
        let base = base.filter(|_| old.is_some());
        *sent = Some((number, parts));
        let mut looks = locked(&self.looks);
        looks.push_back((number, look));
        if looks.len() > LOOKS {
            looks.pop_front();
        }
        Ok(LookPack { number, base, state, history: patches, words })
    }

    /// Leaves out what the app has been told already.
    fn news(&self, words: Vec<(ObjectId, Words)>) -> Vec<(Vec<u8>, Words)> {
        let mut told = locked(&self.told);
        words.into_iter().filter(|(id, _)| told.insert(*id)).map(|(id, w)| (id.as_bytes().to_vec(), w)).collect()
    }

    fn answer(&self, what: &str, args: &[u8]) -> Result<Vec<u8>, Problem> {
        match what {
            "look" => {
                let (limit, base) = unpack(args)?;
                pack(&self.new_look(limit, base)?)
            }
            "words" => {
                let (look, start, count): (u32, u32, u32) = unpack(args)?;
                let look = self.known(look).ok_or_else(gone)?;
                look.read_rows(start, count);
                let ids = look.history().graph.ids.iter().copied().skip(start as usize).take(count as usize);
                // asked for, so they are missing, whatever was sent before
                let words = look.history().told(ids);
                locked(&self.told).extend(words.iter().map(|w| w.0));
                pack(&words.into_iter().map(|(id, w)| (id.as_bytes().to_vec(), w)).collect::<Vec<_>>())
            }
            "search" => {
                let (look, sought, finder) = unpack(args)?;
                pack(&self.known(look).ok_or_else(gone)?.search(sought, finder)?)
            }
            "taken" => pack(&self.known(unpack(args)?).ok_or_else(gone)?.taken()?),
            "pulse" => pack(&self.session.pulse()),
            "set_identity" => {
                let (name, email) = unpack(args)?;
                pack(&self.session.set_identity(name, email, false)?)
            }
            _ => calls::answer(self, what, args),
        }
    }
}

fn gone() -> Problem {
    Fault::new(FaultKind::Stopped, "Stopped.").into()
}

fn around(row: Option<u32>, ids: &[ObjectId]) -> impl Iterator<Item = ObjectId> + '_ {
    ids.iter().copied().skip(row.unwrap_or(0).saturating_sub(64) as usize).take(192)
}

#[derive(Default)]
struct Server {
    desks: Mutex<HashMap<u32, Arc<Desk>>>,
    /// What ends each clone. They are numbered along with the sessions.
    clones: Mutex<HashMap<u32, Arc<cli::Stop>>>,
    count: AtomicU32,
    /// How many questions are being worked on.
    busy: Mutex<usize>,
    idle: Condvar,
}

pub fn main() {
    let server = Arc::new(Server::default());
    let (out, replies) = channel::<Reply>();
    std::thread::spawn(move || {
        let mut to = BufWriter::new(std::io::stdout());
        // when nobody listens any more, the work still has to come to its end
        replies.iter().for_each(|r| drop(send(&mut to, &r)));
    });
    let _ = out.send(Reply::Hello(version()));

    let heard = Arc::new(Mutex::new(Instant::now()));
    let (last, watched) = (heard.clone(), server.clone());
    std::thread::spawn(move || loop {
        std::thread::sleep(Duration::from_secs(15));
        if locked(&last).elapsed() > SILENCE {
            watched.finish();
        }
    });

    let mut from = BufReader::new(std::io::stdin());
    while let Ok(say) = receive(&mut from) {
        *locked(&heard) = Instant::now();
        match say {
            Say::Ask { ticket, session, what, args } => {
                *locked(&server.busy) += 1;
                let (server, out) = (server.clone(), out.clone());
                std::thread::spawn(move || {
                    let result = catch_unwind(AssertUnwindSafe(|| server.answer(session, &what, &args, &out)));
                    let result = result.unwrap_or_else(|_| Err(Fault::other("Something went wrong on the server.").detail(what).into()));
                    let _ = out.send(Reply::Answer { ticket, result });
                    *locked(&server.busy) -= 1;
                    server.idle.notify_all();
                });
            }
            Say::Nudge { session, how: Nudge::Close } => {
                if let Some(desk) = locked(&server.desks).remove(&session) {
                    desk.session.stop_fetching_quietly();
                }
            }
            Say::Nudge { session, how } => {
                if let (Nudge::Stop, Some(stop)) = (how, locked(&server.clones).get(&session)) {
                    stop.stop();
                }
                let desk = locked(&server.desks).get(&session).cloned();
                let Some(desk) = desk else { continue };
                match how {
                    Nudge::Stop => desk.session.stop(),
                    Nudge::StopReading => desk.session.stop_reading(),
                    Nudge::StopQuiet => desk.session.stop_fetching_quietly(),
                    Nudge::Forget(n) => locked(&desk.looks).retain(|l| l.0 != n),
                    Nudge::Close => {}
                }
            }
            Say::Lend { name, email } => cli::lend(name, email),
            // a name that git can't use was turned down by the app already
            Say::SignIn { server, user, password, keep } => drop(keys::sign_in(&server, &user, &password, keep)),
            Say::Ping => {}
        }
    }
    server.finish();
}

impl Server {
    /// The app is gone. What changes something comes to its end first, as half of it would be worse.
    fn finish(&self) -> ! {
        for desk in locked(&self.desks).values() {
            desk.session.stop_fetching_quietly();
            desk.session.stop_reading();
        }
        // nobody would know of a clone, and git clears away what it has of it
        locked(&self.clones).values().for_each(|s| s.stop());
        let busy = locked(&self.busy);
        let _ = self.idle.wait_timeout_while(busy, FINISH, |n| *n > 0);
        std::process::exit(0);
    }

    fn answer(&self, session: u32, what: &str, args: &[u8], out: &Sender<Reply>) -> Result<Vec<u8>, Problem> {
        if session != 0 {
            let desk = locked(&self.desks).get(&session).cloned();
            return desk.ok_or_else(gone)?.answer(what, args);
        }
        if what == "leave" {
            return pack(&leave());
        }
        let (path, args): (PathBuf, Vec<u8>) = unpack(args)?;
        let path = path.as_path();
        match what {
            "open" => {
                let steps: u32 = unpack(&args)?;
                let number = self.count.fetch_add(1, Ordering::Relaxed) + 1;
                let out = out.clone();
                let tell = move |done| drop(out.send(Reply::Progress { session: number, done }));
                let (session, root) = Session::serving(path, steps, Box::new(tell))?;
                let desk = Desk { session, looks: Mutex::default(), count: AtomicU32::new(0), sent: Mutex::default(), told: Mutex::default() };
                locked(&self.desks).insert(number, Arc::new(desk));
                pack(&Opened { session: number, up: up(path, &root) })
            }
            // on its own, so that the app can stop the clone and hear how far it is from the start
            "new_clone" => {
                let number = self.count.fetch_add(1, Ordering::Relaxed) + 1;
                locked(&self.clones).insert(number, Arc::default());
                pack(&number)
            }
            "clone" => {
                let (number, url, recent): (u32, String, bool) = unpack(&args)?;
                let stop = locked(&self.clones).get(&number).cloned().ok_or_else(gone)?;
                let mut last = 0;
                let done = ops::clone(&url, path, recent, &stop, |p| {
                    let done = (p * 1000.0) as u32;
                    if done != last {
                        last = done;
                        let _ = out.send(Reply::Progress { session: number, done });
                    }
                });
                locked(&self.clones).remove(&number);
                pack(&done?.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default())
            }
            "peek" => pack(&RepoPeek::from(library::peek(path)?)),
            "trust" => pack(&Repo::trust(path)?),
            "start" => pack(&ops::init(path)?),
            "identity" => pack(&ops::identity(Some(path))?),
            "find" => {
                let deep: u32 = unpack(&args)?;
                let inside = |p: PathBuf| Some(p.strip_prefix(path).ok()?.to_str()?.to_string());
                pack(&library::find(path, deep as usize).into_iter().filter_map(inside).collect::<Vec<_>>())
            }
            _ => Err(Fault::other("The server doesn't know how to do that.").detail(what).into()),
        }
    }
}

/// How many folders above `path` the repository begins.
fn up(path: &Path, root: &Path) -> u32 {
    let real = |p: &Path| p.canonicalize().unwrap_or_else(|_| p.into()).components().count();
    real(path).saturating_sub(real(root)) as u32
}

/// Deletes this program, and its folder if nothing else is in there.
fn leave() {
    if let Ok(own) = std::env::current_exe() {
        if own.file_name().is_some_and(|n| n.to_string_lossy().starts_with("server-")) {
            let _ = std::fs::remove_file(&own);
            let _ = own.parent().map(std::fs::remove_dir);
        }
    }
}

use std::collections::HashMap;
use std::path::Path;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, TryLockError};
use std::time::Duration;

use flutter_rust_bridge::frb;
use gix::ObjectId;

use super::types::*;
use crate::far::link::{self, Far, Seen, Snag};
use crate::far::wire::Nudge;
use crate::git::{away, been, big, bisect, branches, chart, cli::Stop, commit, compare, conflict, diff, dig, ignore, files, gone, history::History, lines, ops, parts, patch, remotes, repo::Repo, repo::Snapshot, rewrite, shelf, signs, stashes, status, tags, tidy, told, trees, turns, Fault, FaultKind};

/// A repository that is open in the app.
#[frb(opaque)]
pub struct Session {
    /// The repository, unless it is on a server where git runs, too. Then everything goes there.
    repo: Repo,
    far: Option<Far>,
    /// Why git runs here although it should run on the server.
    apart: Option<Problem>,
    /// Hears how far a fetch, pull or push is.
    tell: Option<Box<dyn Fn(u32) + Send + Sync>>,
    /// Only one command at a time may change the repository.
    turn: Mutex<()>,
    undos: Mutex<(u32, HashMap<u32, ops::Undo>)>,
    stop: Mutex<Arc<Stop>>,
    /// Stops reading about a file.
    reading: Mutex<Arc<Stop>>,
    /// Stops the fetch nobody asked for.
    quiet: Mutex<Arc<Stop>>,
    /// Held for as long as that takes.
    fetching: Mutex<()>,
    done: AtomicU32,
    /// The two commits that were compared last.
    between: Mutex<Option<Arc<compare::Between>>>,
}

/// One look at the branches and the history. It doesn't change; ask for a new one instead.
#[frb(opaque)]
pub struct Look {
    from: From,
    history: Arc<History>,
    /// Counts the searches of the filter and those of the finder.
    searches: [AtomicU32; 2],
}

enum From {
    Here(Snapshot),
    Server(Seen),
}

pub fn open_session(path: String) -> Result<Session, Problem> {
    let path = Path::new(&path);
    let apart = match link::open(path) {
        Some(Ok(far)) => return Ok(Session { far: Some(far), ..Session::new(Repo::elsewhere(path.into())) }),
        Some(Err(Snag::Repository(p))) => return Err(p),
        Some(Err(Snag::Server(p))) => Some(p),
        None => None,
    };
    Ok(Session { apart, ..Session::new(Repo::open(path)?) })
}

fn id_of(hex: &str) -> Result<ObjectId, Problem> {
    ObjectId::from_hex(hex.as_bytes()).map_err(|e| Fault::other("That isn't a commit.").detail(e.to_string()).into())
}

/// Makes sure that these are commits and nothing that git would take for an option.
fn checked(ids: &[String]) -> Result<Vec<String>, Problem> {
    ids.iter().map(|id| Ok(id_of(id)?.to_string())).collect()
}

impl Look {
    #[frb(sync)]
    pub fn state(&self) -> RepoState {
        let s = match &self.from {
            From::Here(s) => s,
            From::Server(seen) => return seen.state.clone(),
        };
        RepoState {
            branch: s.head.branch.clone(),
            head: s.head.id.map(|id| id.to_string()),
            head_row: self.history.head_row,
            branches: s.branches.iter().map(Into::into).collect(),
            remote: s.remote.clone(),
            remotes: s.remotes.clone(),
            loose: s.loose.iter().map(ToString::to_string).collect(),
            underway: s.doing.map(Into::into),
            stashes: s.stashes.iter().map(Into::into).collect(),
            tags: s.tags,
            hidden: s.hidden,
            commits: self.history.graph.len() as u32,
            complete: self.history.graph.complete,
            widest: self.history.graph.widest as u32,
            parts: s.parts,
            big: s.big,
            shallow: s.shallow,
        }
    }

    /// Quick enough to call while drawing, as it never waits for the disk. Texts that [`Look::read_rows`] hasn't read
    /// yet are missing.
    #[frb(sync)]
    pub fn rows(&self, start: u32, count: u32) -> Vec<CommitRow> {
        self.history.rows(start, count).into_iter().map(Into::into).collect()
    }

    /// The row a commit is on.
    pub fn read_rows(&self, start: u32, count: u32) -> Vec<CommitRow> {
        if let From::Server(seen) = &self.from {
            seen.read(start, count);
        }
        self.history.read(start, count).into_iter().map(Into::into).collect()
    }

    #[frb(sync)]
    pub fn row_of(&self, id: String) -> Option<u32> {
        self.history.graph.row(&ObjectId::from_hex(id.as_bytes()).ok()?)
    }

    /// The commits on some of the rows, or with `mine` only those of them that the current branch contains.
    #[frb(sync)]
    pub fn ids(&self, start: u32, count: u32, mine: bool) -> Vec<String> {
        let all = &self.history.graph.ids;
        let from = (start as usize).min(all.len());
        let to = (from + count as usize).min(all.len());
        all[from..to].iter().filter(|id| !mine || self.history.contains(id)).map(|id| id.to_string()).collect()
    }

    /// The rows of the commits you are after.
    /// Each new search ends the one before it, as only the last thing typed matters. The filter and the finder don't
    /// get in each other's way.
    pub fn search(&self, sought: Sought, finder: bool) -> Result<Vec<u32>, Problem> {
        if let From::Server(seen) = &self.from {
            return seen.search(sought, finder);
        }
        let count = &self.searches[finder as usize];
        let turn = count.fetch_add(1, Ordering::Relaxed) + 1;
        Ok(self.history.search_while(&sought.into(), || count.load(Ordering::Relaxed) == turn)?)
    }

    /// The newest commits of branches whose work came into the main branch, or into yours, without git knowing: as one
    /// commit, or by a rebase. The first time takes longer in a long history.
    pub fn taken(&self) -> Result<AbsorbedInfo, Problem> {
        match &self.from {
            From::Server(seen) => seen.taken(),
            From::Here(snapshot) => Ok(snapshot.taken()?.into()),
        }
    }

    pub(crate) fn history(&self) -> &History {
        &self.history
    }

    /// What the server calls it.
    pub(crate) fn number(&self) -> u32 {
        match &self.from {
            From::Here(_) => 0,
            From::Server(seen) => seen.number,
        }
    }
}

impl Session {
    fn new(repo: Repo) -> Session {
        Session {
            repo,
            far: None,
            apart: None,
            tell: None,
            turn: Mutex::default(),
            undos: Mutex::default(),
            stop: Mutex::default(),
            reading: Mutex::default(),
            quiet: Mutex::default(),
            fetching: Mutex::default(),
            done: AtomicU32::new(0),
            between: Mutex::default(),
        }
    }

    /// A session for an app on another computer, and the folder it is about. Steps to undo are counted from `steps`.
    pub(crate) fn serving(path: &Path, steps: u32, tell: Box<dyn Fn(u32) + Send + Sync>) -> Result<(Session, std::path::PathBuf), Problem> {
        let repo = Repo::open(path)?;
        let root = repo.root.clone();
        Ok((Session { tell: Some(tell), undos: Mutex::new((steps, HashMap::new())), ..Session::new(repo) }, root))
    }

    /// The server git runs on for this repository, if it isn't this computer.
    #[frb(sync)]
    pub fn server(&self) -> Option<String> {
        self.far.as_ref().map(Far::host)
    }

    /// The connection to that server is gone. [`Session::pulse`] tries to get it back.
    #[frb(sync)]
    pub fn cut_off(&self) -> bool {
        self.far.as_ref().is_some_and(Far::cut_off)
    }

    /// Why git runs here, when it should run on the server.
    #[frb(sync)]
    pub fn apart(&self) -> Option<Problem> {
        self.apart.clone()
    }

    #[frb(sync)]
    pub fn path(&self) -> String {
        self.root().to_string_lossy().into_owned()
    }

    #[frb(sync)]
    pub fn name(&self) -> String {
        let root = self.root();
        root.file_name().map_or_else(|| root.display().to_string(), |n| n.to_string_lossy().into_owned())
    }

    fn root(&self) -> &Path {
        self.far.as_ref().map_or(&self.repo.root, |f| &f.root)
    }

    /// Changes when a branch, the checked out commit or the index does.
    pub fn pulse(&self) -> i64 {
        if let Some(far) = &self.far {
            return far.pulse();
        }
        self.repo.pulse() as i64
    }

    /// The branch and the commit you're on. Much quicker than a look at everything.
    pub fn here(&self) -> Result<(Option<String>, Option<String>), Problem> {
        if let Some(far) = &self.far {
            return far.here();
        }
        let head = self.repo.head(&self.repo.gix()?)?;
        Ok((head.branch, head.id.map(|id| id.to_string())))
    }

    /// Looks at branches and history. `limit` 0 means all of it.
    pub fn look(&self, limit: u32) -> Result<Look, Problem> {
        if let Some(far) = &self.far {
            let seen = far.look(limit)?;
            return Ok(Look { history: seen.history.clone(), from: From::Server(seen), searches: Default::default() });
        }
        let snapshot = self.repo.snapshot(if limit == 0 { usize::MAX } else { limit as usize })?;
        // what is on screen first: the newest commits, and those around the one you're on
        snapshot.history.read(0, 192);
        snapshot.history.read(snapshot.history.head_row.unwrap_or(0).saturating_sub(64), 192);
        chart::tend(&self.repo);
        Ok(Look { history: snapshot.history.clone(), from: From::Here(snapshot), searches: Default::default() })
    }

    pub fn commit_info(&self, look: &Look, id: String) -> Result<CommitInfo, Problem> {
        if let Some(far) = &self.far {
            return far.commit_info(look, id);
        }
        Ok(diff::detail(&self.repo.gix()?, Some(&look.history), id_of(&id)?)?.into())
    }

    /// Checks the signatures of these commits, which takes a moment for each.
    pub fn check_signatures(&self, ids: Vec<String>) -> Result<Vec<SignInfo>, Problem> {
        if let Some(far) = &self.far {
            return far.check_signatures(ids);
        }
        let ids = ids.iter().map(|id| id_of(id)).collect::<Result<Vec<_>, _>>()?;
        Ok(signs::check(&self.repo, &ids)?.into_iter().map(Into::into).collect())
    }

    /// The diff of one file in a commit. Long ones are cut unless you ask for all of it. With `loose`, spaces are ignored.
    pub fn commit_diff(&self, id: String, path: String, all: bool, loose: bool) -> Result<DiffInfo, Problem> {
        if let Some(far) = &self.far {
            return far.commit_diff(id, path, all, loose);
        }
        Ok(diff::in_commit(&self.repo.gix()?, id_of(&id)?, &path, all, loose)?.into())
    }

    pub fn commit_pictures(&self, id: String, path: String) -> Result<Pictures, Problem> {
        if let Some(far) = &self.far {
            return far.commit_pictures(id, path);
        }
        Ok(diff::versions(&self.repo.gix()?, id_of(&id)?, &path)?.into())
    }

    /// The commits that changed a file, up to `from` or to where you are.
    /// In a large repository this can take a while, so asking for something else about a file ends it.
    pub fn file_history(&self, look: &Look, path: String, from: Option<String>, most: u32) -> Result<FileHistory, Problem> {
        if let Some(far) = &self.far {
            return far.file_history(look, path, from, most);
        }
        let stop = self.start_reading();
        let from = from.map(|id| id_of(&id)).transpose()?;
        let (steps, more) = files::history(&self.repo, &path, from, most as usize, &stop)?;
        Ok(FileHistory {
            steps: steps
                .into_iter()
                .map(|s| {
                    let you = look.history.is_you(&s.email);
                    FileStep::of(s, you)
                })
                .collect(),
            more,
        })
    }

    /// The commits that changed the lines from `first` to `last`, as they are counted in `from` or in the file as it is now.
    pub fn line_history(&self, look: &Look, path: String, from: Option<String>, first: u32, last: u32, most: u32) -> Result<LineHistory, Problem> {
        if let Some(far) = &self.far {
            return far.line_history(look, path, from, first, last, most);
        }
        let stop = self.start_reading();
        let from = from.map(|id| id_of(&id)).transpose()?;
        let (steps, more) = files::line_history(&self.repo, &path, from, (first, last), most as usize, &stop)?;
        let steps = steps.into_iter().map(|(s, diff)| {
            let you = look.history.is_you(&s.email);
            LineStep { step: FileStep::of(s, you), diff: diff.map(Into::into) }
        });
        Ok(LineHistory { steps: steps.collect(), more })
    }

    /// Who last changed each line of a file, in the version of a commit or as it is now.
    pub fn blame(&self, look: &Look, path: String, at: Option<String>, all: bool) -> Result<BlameInfo, Problem> {
        if let Some(far) = &self.far {
            return far.blame(look, path, at, all);
        }
        let stop = self.start_reading();
        let at = at.map(|id| id_of(&id)).transpose()?;
        let b = files::blame(&self.repo, &path, at, all, &stop)?;
        Ok(BlameInfo {
            origins: b
                .origins
                .into_iter()
                .map(|o| {
                    let you = look.history.is_you(&o.email);
                    LineOrigin::of(o, you)
                })
                .collect(),
            lines: b.lines.into_iter().map(Into::into).collect(),
            from: b.from,
            hidden: b.hidden,
            widest: b.widest,
            note: b.note,
        })
    }

    /// Ends what [`Session::file_history`], [`Session::line_history`] or [`Session::blame`] is doing.
    pub fn stop_reading(&self) {
        if let Some(far) = &self.far {
            return far.nudge(Nudge::StopReading);
        }
        self.reading.lock().unwrap_or_else(|e| e.into_inner()).stop();
    }

    /// Files whose path has all of these words in it.
    pub fn find_files(&self, text: String, most: u32) -> Result<Vec<String>, Problem> {
        if let Some(far) = &self.far {
            return far.find_files(text, most);
        }
        Ok(files::find(&self.repo, &text, most as usize)?)
    }

    /// Those of these commits that added or removed a text. With `exact`, capital letters matter. Asking for something
    /// else about a file ends it, so ask for a few hundred at a time.
    pub fn search_code(&self, look: &Look, ids: Vec<String>, text: String, exact: bool) -> Result<Vec<CodeFind>, Problem> {
        if let Some(far) = &self.far {
            return far.search_code(look, ids, text, exact);
        }
        let stop = self.start_reading();
        let ids = ids.iter().map(|id| id_of(id)).collect::<Result<Vec<_>, _>>()?;
        let found = dig::dig(&self.repo, &ids, &text, exact, &stop)?;
        Ok(found
            .into_iter()
            .map(|f| CodeFind {
                commit: BareCommit { id: f.id.to_string(), you: look.history.is_you(&f.email), title: f.title, author: f.author, time: f.time },
                places: f.places.into_iter().map(|p| CodePlace { path: p.path, before: p.before, after: p.after }).collect(),
            })
            .collect())
    }

    /// What is in a folder at a commit, folders first. The outermost one is called nothing.
    pub fn folder_at(&self, id: String, path: String) -> Result<Vec<FolderItem>, Problem> {
        if let Some(far) = &self.far {
            return far.folder_at(id, path);
        }
        let all = shelf::folder(&self.repo, id_of(&id)?, &path)?;
        Ok(all.into_iter().map(|i| FolderItem { name: i.name, kind: i.kind.into(), size: i.size as i64 }).collect())
    }

    /// Files that were there at a commit and whose path has all of these words in it.
    pub fn find_files_at(&self, id: String, text: String, most: u32) -> Result<Vec<String>, Problem> {
        if let Some(far) = &self.far {
            return far.find_files_at(id, text, most);
        }
        Ok(shelf::find(&self.repo, id_of(&id)?, &text, most as usize)?)
    }

    /// The lines of a file as it was at a commit. None of them counts as changed.
    pub fn file_at(&self, id: String, path: String, all: bool) -> Result<DiffInfo, Problem> {
        if let Some(far) = &self.far {
            return far.file_at(id, path, all);
        }
        Ok(shelf::read(&self.repo, id_of(&id)?, &path, all)?.into())
    }

    pub fn picture_at(&self, id: String, path: String) -> Result<Pictures, Problem> {
        if let Some(far) = &self.far {
            return far.picture_at(id, path);
        }
        Ok(shelf::picture(&self.repo, id_of(&id)?, &path)?.into())
    }

    /// Saves a file as it was at a commit, on this computer.
    pub fn save_file(&self, id: String, path: String, to: String) -> Result<(), Problem> {
        let (bytes, runs) = match &self.far {
            Some(far) => far.copy_at(id, path)?,
            None => self.copy_at(id, path)?,
        };
        Ok(shelf::save(&bytes, runs, Path::new(&to))?)
    }

    pub(crate) fn copy_at(&self, id: String, path: String) -> Result<(Vec<u8>, bool), Problem> {
        Ok(shelf::copy(&self.repo, id_of(&id)?, &path)?)
    }

    pub fn changes(&self) -> Result<ChangesInfo, Problem> {
        if let Some(far) = &self.far {
            return far.changes();
        }
        Ok(status::read(&self.repo)?.into())
    }

    pub fn change_diff(&self, file: FileInfo, all: bool, loose: bool) -> Result<DiffInfo, Problem> {
        if let Some(far) = &self.far {
            return far.change_diff(file, all, loose);
        }
        Ok(status::file(&self.repo, &file.into(), all, loose)?.into())
    }

    pub fn change_pictures(&self, file: FileInfo) -> Result<Pictures, Problem> {
        if let Some(far) = &self.far {
            return far.change_pictures(file);
        }
        Ok(status::versions(&self.repo, &file.into())?.into())
    }

    /// Commits what is ticked. With `skip`, the checks of the repository don't get to say anything about it.
    pub fn commit(&self, files: Vec<TickedFile>, message: String, skip: bool) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.commit(files, message, skip);
        }
        let _turn = self.turn();
        let picks: Vec<commit::Pick> = files.into_iter().map(Into::into).collect();
        let made = commit::commit(&self.repo, &picks, &message, skip)?;
        Ok(JoinResult { kind: JoinKind::Done, id: Some(made.id.to_string()), undo: Some(self.remember(ops::Undo::Commit(made))) })
    }

    /// What this repository has to say about messages before you write one.
    pub fn message_start(&self) -> Result<MessageStart, Problem> {
        if let Some(far) = &self.far {
            return far.message_start();
        }
        let commit::Start { template, guide, checks } = commit::start_of_message(&self.repo)?;
        Ok(MessageStart { template, guide, checks })
    }

    /// The latest messages you wrote here, newest first.
    pub fn your_messages(&self) -> Result<Vec<String>, Problem> {
        if let Some(far) = &self.far {
            return far.your_messages();
        }
        Ok(commit::your_messages(&self.repo)?)
    }

    /// The whole message of a commit.
    pub fn message_of(&self, id: String) -> Result<String, Problem> {
        if let Some(far) = &self.far {
            return far.message_of(id);
        }
        Ok(commit::message(&self.repo, id_of(&id)?)?)
    }

    /// Puts a new version in the place of the newest commit, which has to be `last`.
    pub fn amend(&self, last: String, files: Vec<TickedFile>, message: String, skip: bool) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.amend(last, files, message, skip);
        }
        let _turn = self.turn();
        let picks: Vec<commit::Pick> = files.into_iter().map(Into::into).collect();
        let made = commit::amend(&self.repo, id_of(&last)?, &picks, &message, skip)?;
        Ok(JoinResult { kind: JoinKind::Done, id: Some(made.id.to_string()), undo: Some(self.remember(ops::Undo::Commit(made))) })
    }

    pub fn switch_branch(&self, name: String, remote_only: bool, stash_first: bool) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.switch_branch(name, remote_only, stash_first);
        }
        let _turn = self.turn();
        Ok(self.remember(ops::switch(&self.repo, &name, remote_only, stash_first)?))
    }

    /// Starts a branch at `at`, or where you are, and switches to it.
    pub fn new_branch(&self, name: String, at: Option<String>) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.new_branch(name, at);
        }
        let _turn = self.turn();
        Ok(self.remember(ops::new_branch(&self.repo, &name, at.as_deref())?))
    }

    pub fn delete_branch(&self, name: String) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.delete_branch(name);
        }
        let _turn = self.turn();
        Ok(self.remember(branches::delete_here(&self.repo, &name)?))
    }

    /// Deletes branches here and on the server.
    pub fn delete_branches(&self, doomed: Vec<DoomedBranch>) -> Result<DeletedInfo, Problem> {
        if let Some(far) = &self.far {
            return far.noting(far.delete_branches(doomed));
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        let doomed = doomed.into_iter().map(|d| Ok(branches::Doomed { id: id_of(&d.id)?, name: d.name, local: d.local, server: d.server })).collect::<Result<Vec<_>, Problem>>()?;
        let gone = branches::delete(&self.repo, &doomed, &stop, |p| self.step(p))?;
        Ok(DeletedInfo { undo: self.remember(gone.undo), names: gone.names, trouble: gone.trouble.map(Into::into) })
    }

    /// Gets the commits of a pull request to look at, and says from where to where its changes go. No branch changes.
    pub fn peek_request(&self, from: String, theirs: String, into: String, base: String) -> Result<Ends, Problem> {
        if let Some(far) = &self.far {
            return far.peek_request(from, theirs, into, base);
        }
        let _turn = self.turn();
        self.make_way();
        let stop = self.fresh_stop();
        let (from, to) = branches::peek(&self.repo, &from, &theirs, &into, &base, &stop, |p| self.step(p))?;
        Ok(Ends { from: from.to_string(), to: to.to_string() })
    }

    /// Gets a pull request from someone's fork and switches to it.
    pub fn take_request(&self, from: String, theirs: String, name: String) -> Result<TakenInfo, Problem> {
        if let Some(far) = &self.far {
            return far.take_request(from, theirs, name);
        }
        let _turn = self.turn();
        self.make_way();
        let stop = self.fresh_stop();
        let taken = branches::take(&self.repo, &from, &theirs, &name, &stop, |p| self.step(p))?;
        let undo = taken.undo.map(|u| self.remember(u));
        Ok(TakenInfo { undo, name: taken.name, made: taken.made })
    }

    pub fn rename_branch(&self, name: String, to: String) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.rename_branch(name, to);
        }
        let _turn = self.turn();
        Ok(self.remember(branches::rename(&self.repo, &name, &to)?))
    }

    /// Leaves branches out of the river, or brings them back. They go by their full names, such as `refs/heads/fix`.
    pub fn hide_branches(&self, names: Vec<String>, away: bool) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.hide_branches(names, away);
        }
        let _turn = self.turn();
        Ok(away::put(&self.repo, &names, away)?)
    }

    /// Brings a branch you're not on up to date. Nothing comes back when there was nothing new.
    pub fn pull_branch(&self, name: String) -> Result<Option<u32>, Problem> {
        if let Some(far) = &self.far {
            return far.pull_branch(name);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(branches::pull(&self.repo, &name, &stop, |p| self.step(p))?.map(|u| self.remember(u)))
    }

    /// Sends a branch you may not be on, and says where it went.
    pub fn push_branch(&self, name: String) -> Result<String, Problem> {
        if let Some(far) = &self.far {
            return far.push_branch(name);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(ops::push_branch(&self.repo, name, &stop, |p| self.step(p))?)
    }

    /// Moves the commits only the current branch has on top of another one.
    pub fn rebase(&self, name: String, remote_only: bool, stash_first: bool) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.rebase(name, remote_only, stash_first);
        }
        let _turn = self.turn();
        let (how, stashed) = branches::rebase(&self.repo, &name, remote_only, stash_first)?;
        let (ops::Joined::Done(made), Some(stash)) = (how, stashed) else { return Ok(self.joined(how)) };
        let undo = ops::Undo::All(vec![ops::Undo::Move(made), ops::Undo::Unstash(stash)]);
        Ok(JoinResult { kind: JoinKind::Done, id: Some(made.id.to_string()), undo: Some(self.remember(undo)) })
    }

    /// What would change if the current branch ended at this commit.
    pub fn span(&self, id: String) -> Result<SpanInfo, Problem> {
        if let Some(far) = &self.far {
            return far.span(id);
        }
        let s = ops::span(&self.repo, id_of(&id)?)?;
        Ok(SpanInfo { leaves: s.leaves, only: s.only, joins: s.joins })
    }

    /// Moves the current branch from `head` to another commit. With `keep`, your files stay as they are.
    pub fn move_branch(&self, head: String, to: String, keep: bool, stash_first: bool) -> Result<MovedInfo, Problem> {
        if let Some(far) = &self.far {
            return far.move_branch(head, to, keep, stash_first);
        }
        let _turn = self.turn();
        let (undo, stashed) = ops::move_to(&self.repo, id_of(&head)?, id_of(&to)?, keep, stash_first)?;
        Ok(MovedInfo { undo: self.remember(undo), stashed: stashed.is_some() })
    }

    /// How two commits are related, and what only one of them has.
    pub fn compare(&self, look: &Look, left: String, right: String) -> Result<Meeting, Problem> {
        if let Some(far) = &self.far {
            return far.compare(look, left, right);
        }
        let m = compare::meet(&self.repo, id_of(&left)?, id_of(&right)?)?;
        let list = |o: &compare::Only| {
            let bare = |c: &compare::Commit| BareCommit { id: c.id.to_string(), title: c.title.clone(), author: c.author.clone(), you: look.history.is_you(&c.email), time: c.time };
            o.commits.iter().map(bare).collect()
        };
        Ok(Meeting { base: m.base.map(|id| id.to_string()), left: list(&m.left), right: list(&m.right), left_count: m.left.count, right_count: m.right.count })
    }

    fn between(&self, from: &str, to: &str) -> Result<Arc<compare::Between>, Problem> {
        let (from, to) = (id_of(from)?, id_of(to)?);
        let last = self.between.lock().unwrap_or_else(|e| e.into_inner()).clone();
        if let Some(known) = last.filter(|b| b.is(from, to)) {
            return Ok(known);
        }
        let read = Arc::new(compare::Between::read(&self.repo.gix()?, from, to)?);
        *self.between.lock().unwrap_or_else(|e| e.into_inner()) = Some(read.clone());
        Ok(read)
    }

    /// The files that differ between two commits.
    pub fn files_between(&self, from: String, to: String) -> Result<Vec<FileInfo>, Problem> {
        if let Some(far) = &self.far {
            return far.files_between(from, to);
        }
        Ok(self.between(&from, &to)?.files().into_iter().map(Into::into).collect())
    }

    pub fn diff_between(&self, from: String, to: String, path: String, all: bool, loose: bool) -> Result<DiffInfo, Problem> {
        if let Some(far) = &self.far {
            return far.diff_between(from, to, path, all, loose);
        }
        Ok(self.between(&from, &to)?.file(&self.repo.gix()?, &path, all, loose)?.into())
    }

    pub fn pictures_between(&self, from: String, to: String, path: String) -> Result<Pictures, Problem> {
        if let Some(far) = &self.far {
            return far.pictures_between(from, to, path);
        }
        Ok(self.between(&from, &to)?.versions(&self.repo.gix()?, &path)?.into())
    }

    /// Commits that no branch, tag or server has any more, the latest first. With `deep`, git goes through all it has.
    pub fn gone(&self, look: &Look, deep: bool) -> Result<Vec<GoneLine>, Problem> {
        if let Some(far) = &self.far {
            return far.gone(look, deep);
        }
        let commit = |c: gone::Gone| BareCommit { id: c.id.to_string(), you: look.history.is_you(&c.email), title: c.title, author: c.author, time: c.time };
        let line = |l: gone::Line| GoneLine { why: l.why.into(), branch: l.branch, left: l.left, commits: l.commits.into_iter().map(commit).collect(), count: l.count };
        Ok(gone::find(&self.repo, deep)?.into_iter().map(line).collect())
    }

    /// The latest steps you took, or those of a branch.
    pub fn been(&self, look: &Look, branch: Option<String>, most: u32) -> Result<BeenInfo, Problem> {
        if let Some(far) = &self.far {
            return far.been(look, branch, most);
        }
        let (steps, more) = been::steps(&self.repo, branch.as_deref(), most as usize)?;
        let step = |s: been::Step| BeenStep {
            commit: BareCommit { id: s.id.to_string(), you: look.history.is_you(&s.email), title: s.title, author: s.author, time: s.time },
            before: s.before.map(|id| id.to_string()),
            time: s.time,
            what: s.what.into(),
            name: s.name,
            from: s.from,
        };
        Ok(BeenInfo { steps: steps.into_iter().map(step).collect(), more })
    }

    /// Where the search for a broken commit stands, if there is one.
    pub fn hunt(&self, look: &Look) -> Result<Option<HuntInfo>, Problem> {
        if let Some(far) = &self.far {
            return far.hunt(look);
        }
        let Some(h) = bisect::read(&self.repo)? else { return Ok(None) };
        let mut rows: Vec<u32> = bisect::suspects(&self.repo, &h)?.iter().filter_map(|id| look.history.graph.row(id)).collect();
        rows.sort_unstable();
        let (one, all) = (|id: Option<ObjectId>| id.map(|id| id.to_string()), |ids: &[ObjectId]| ids.iter().map(ToString::to_string).collect());
        let (works, skipped, either) = (all(&h.works), all(&h.skipped), all(&h.either));
        Ok(Some(HuntInfo { broken: one(h.broken), works, skipped, at: one(h.at), left: h.left, steps: h.steps, found: one(h.found), either, home: h.home, back: h.back, rows }))
    }

    /// Looks for the commit that broke something, between one that works and one that doesn't.
    pub fn start_hunt(&self, works: String, broken: String, stash_first: bool) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.start_hunt(works, broken, stash_first);
        }
        let _turn = self.turn();
        Ok(bisect::start(&self.repo, id_of(&works)?, id_of(&broken)?, stash_first)?)
    }

    /// Says what you found out about a commit, and goes to the next one to try.
    pub fn mark_hunt(&self, id: String, mark: HuntMark, stash_first: bool) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.mark_hunt(id, mark, stash_first);
        }
        let _turn = self.turn();
        Ok(bisect::mark(&self.repo, id_of(&id)?, mark.into(), stash_first)?)
    }

    /// Takes the last answer back.
    pub fn back_hunt(&self) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.back_hunt();
        }
        let _turn = self.turn();
        Ok(bisect::back(&self.repo)?)
    }

    /// Ends the search and goes back to where it began.
    pub fn stop_hunt(&self, stash_first: bool) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.stop_hunt(stash_first);
        }
        let _turn = self.turn();
        Ok(bisect::stop(&self.repo, stash_first)?)
    }

    /// The repositories inside this one and how they are.
    pub fn parts(&self) -> Result<Vec<PartInfo>, Problem> {
        if let Some(far) = &self.far {
            return far.parts();
        }
        let id = |id: Option<ObjectId>| id.map(|id| id.to_string());
        let one = |p: parts::Part| PartInfo {
            path: p.path,
            url: p.url,
            wanted: id(p.wanted),
            at: id(p.at),
            branch: p.branch,
            known: p.known,
            ahead: p.ahead,
            behind: p.behind,
            loose: p.loose,
            changed: p.changed,
        };
        Ok(parts::list(&self.repo)?.into_iter().map(one).collect())
    }

    /// Downloads submodules, or moves them to the commits that belong here. Returns the branches that keep your commits.
    pub fn update_parts(&self, paths: Vec<String>) -> Result<Vec<KeptPart>, Problem> {
        if let Some(far) = &self.far {
            return far.update_parts(paths);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(parts::update(&self.repo, &paths, &stop, |p| self.step(p))?.into_iter().map(|k| KeptPart { path: k.path, branch: k.branch }).collect())
    }

    /// The big files that are kept in LFS.
    pub fn big(&self) -> Result<BigInfo, Problem> {
        if let Some(far) = &self.far {
            return far.big();
        }
        let a = big::read(&self.repo)?;
        let files = a.files.into_iter().map(|f| BigFile { path: f.path, size: f.size as i64, here: f.here }).collect();
        Ok(BigInfo { installed: a.installed, files, kinds: a.kinds.into_iter().map(|k| BigKind { pattern: k.pattern, lockable: k.lockable }).collect() })
    }

    /// Those that weren't downloaded.
    pub fn big_missing(&self) -> Result<Vec<BigFile>, Problem> {
        if let Some(far) = &self.far {
            return far.big_missing();
        }
        Ok(big::files(&self.repo)?.into_iter().filter(|f| !f.here).map(|f| BigFile { path: f.path, size: f.size as i64, here: f.here }).collect())
    }

    /// Keeps files of a kind in LFS from now on.
    pub fn track_big(&self, pattern: String) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.track_big(pattern);
        }
        let _turn = self.turn();
        Ok(big::track(&self.repo, &pattern)?)
    }

    /// Goes back to keeping them in the commits.
    pub fn untrack_big(&self, pattern: String) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.untrack_big(pattern);
        }
        let _turn = self.turn();
        Ok(big::untrack(&self.repo, &pattern)?)
    }

    /// Downloads these big files, or all that are missing.
    pub fn download_big(&self, paths: Vec<String>) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.download_big(paths);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(big::download(&self.repo, &paths, &stop, |p| self.step(p))?)
    }

    /// Downloads the big files a commit needs before you go there.
    pub fn bring_big(&self, rev: String) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.bring_big(rev);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(big::bring(&self.repo, &rev, &stop, |p| self.step(p))?)
    }

    /// Finds out what [`Session::clear_big`] would delete.
    pub fn old_big(&self) -> Result<BigOld, Problem> {
        if let Some(far) = &self.far {
            return far.old_big();
        }
        let old = big::old(&self.repo)?;
        Ok(BigOld { count: old.count, size: old.size })
    }

    /// Deletes old versions here that the server has.
    pub fn clear_big(&self) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.clear_big();
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(big::clear(&self.repo, &stop, |p| self.step(p))?)
    }

    /// Which files are locked on the server.
    pub fn big_locks(&self) -> Result<Vec<BigLock>, Problem> {
        if let Some(far) = &self.far {
            return far.big_locks();
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(big::locks(&self.repo, &stop)?.into_iter().map(|l| BigLock { path: l.path, owner: l.owner, id: l.id, yours: l.yours }).collect())
    }

    /// Tells everyone that you're changing a file.
    pub fn lock_big(&self, path: String) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.lock_big(path);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(big::lock(&self.repo, &path, &stop)?)
    }

    /// Lets others change it again.
    pub fn unlock_big(&self, id: String, force: bool) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.unlock_big(id, force);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(big::unlock(&self.repo, &id, force, &stop)?)
    }

    /// The folders of this repository.
    pub fn trees(&self) -> Result<Vec<TreeInfo>, Problem> {
        if let Some(far) = &self.far {
            return far.trees().map(|all| far.nearer(all));
        }
        Ok(trees::list(&self.repo)?.into_iter().map(Into::into).collect())
    }

    /// What goes on in the other folders, the latest first.
    pub fn busy_trees(&self) -> Result<Vec<TreeWork>, Problem> {
        let mut all = if let Some(far) = &self.far {
            let mut all = far.busy_trees()?;
            let near = far.nearer(all.iter().map(|w| w.tree.clone()).collect());
            all.iter_mut().zip(near).for_each(|(w, tree)| w.tree = tree);
            all
        } else {
            trees::at_work(&self.repo)?.into_iter().map(|w| TreeWork { tree: w.tree.into(), changed: w.changed, commits: w.commits, time: w.time, same: w.same }).collect()
        };
        // over there, the one that is open is needed to find out where the others are here
        if self.tell.is_none() {
            all.retain(|w| !w.tree.here);
        }
        Ok(all)
    }

    /// Everything a folder has that the branch here lacks.
    pub fn tree_review(&self, look: &Look, path: String) -> Result<TreeReview, Problem> {
        if let Some(far) = &self.far {
            return far.tree_review(look, path);
        }
        let r = trees::review(&self.repo, &path)?;
        let bare = |c: &compare::Commit| BareCommit { id: c.id.to_string(), title: c.title.clone(), author: c.author.clone(), you: look.history.is_you(&c.email), time: c.time };
        Ok(TreeReview { since: r.since.map(|id| id.to_string()), commits: r.commits.commits.iter().map(bare).collect(), count: r.commits.count, files: r.files.into_iter().map(Into::into).collect(), open: r.open, missing: r.missing })
    }

    pub fn tree_diff(&self, path: String, since: Option<String>, file: FileInfo, all: bool, loose: bool) -> Result<DiffInfo, Problem> {
        if let Some(far) = &self.far {
            return far.tree_diff(path, since, file, all, loose);
        }
        Ok(trees::review_file(&self.repo, &path, since.as_deref().map(id_of).transpose()?, &file.into(), all, loose)?.into())
    }

    pub fn tree_pictures(&self, path: String, since: Option<String>, file: FileInfo) -> Result<Pictures, Problem> {
        if let Some(far) = &self.far {
            return far.tree_pictures(path, since, file);
        }
        Ok(trees::review_versions(&self.repo, &path, since.as_deref().map(id_of).transpose()?, &file.into())?.into())
    }

    /// Changes the files here the way a folder changed them, without a commit. That folder stays as it is.
    pub fn bring_tree(&self, path: String) -> Result<BroughtInfo, Problem> {
        if let Some(far) = &self.far {
            return far.bring_tree(path);
        }
        let _turn = self.turn();
        let (files, undo) = trees::bring(&self.repo, &path)?;
        Ok(BroughtInfo { files, undo: self.remember(undo) })
    }

    /// The requests to Claude Code that changed something here, the latest first.
    pub fn turns(&self) -> Result<Vec<TurnInfo>, Problem> {
        // it isn't heard from there
        if self.far.is_some() {
            return Ok(Vec::new());
        }
        let info = |t: turns::Turn| TurnInfo { switched: t.switched(), id: t.id, text: t.text, again: t.again, asked: t.asked / 1000, done: t.done.map(|d| d / 1000), files: t.files, beside: t.beside };
        Ok(turns::list(&self.repo)?.into_iter().map(info).collect())
    }

    /// What one of them did.
    pub fn turn_view(&self, id: String) -> Result<TurnView, Problem> {
        let v = turns::view(&self.repo, &id)?;
        let (from, to) = (v.from.to_string(), v.to.to_string());
        let files = self.between(&from, &to)?.files().into_iter().map(Into::into).collect();
        let (nothing, clash) = match v.way {
            turns::Way::To(_) => (false, Vec::new()),
            turns::Way::Nothing => (true, Vec::new()),
            turns::Way::Clash(files) => (false, files),
        };
        Ok(TurnView { from, to, files, nothing, clash, parts: v.parts })
    }

    /// Takes back what one of them did to the files, and leaves the rest. Nothing is committed.
    pub fn take_back_turn(&self, id: String) -> Result<BroughtInfo, Problem> {
        let _turn = self.turn();
        let (files, undo) = turns::take_back(&self.repo, &id)?;
        Ok(BroughtInfo { files, undo: self.remember(undo) })
    }

    /// Finds out what would be lost with a folder.
    pub fn tree_stake(&self, path: String) -> Result<TreeStake, Problem> {
        if let Some(far) = &self.far {
            return far.tree_stake(path);
        }
        let s = trees::stake(&self.repo, &path)?;
        Ok(TreeStake { changed: s.changed, loose: s.loose, doing: s.doing, nested: s.nested })
    }

    /// Makes a folder with a branch in it, which may be a new one. Returns the folder.
    pub fn add_tree(&self, branch: String, remote_only: bool, fresh: bool, path: String) -> Result<String, Problem> {
        if let Some(far) = &self.far {
            let (from_there, near) = far.farther(&path)?;
            return far.add_tree(branch, remote_only, fresh, from_there).map(|_| near);
        }
        let _turn = self.turn();
        let start = match (remote_only, fresh) {
            (_, true) => trees::Start::New(&branch),
            (true, _) => trees::Start::Remote(&branch),
            _ => trees::Start::Branch(&branch),
        };
        Ok(trees::add(&self.repo, start, &path)?)
    }

    /// Removes a folder. Changes in it are stashed first, or lost, or else they keep it from going. Says whether there is a stash.
    pub fn remove_tree(&self, path: String, stash: bool, lose: bool) -> Result<bool, Problem> {
        if let Some(far) = &self.far {
            return far.remove_tree(path, stash, lose);
        }
        let _turn = self.turn();
        Ok(trees::remove(&self.repo, &path, stash, lose)?.is_some())
    }

    /// Puts a deleted stash back on the list.
    pub fn restore_stash(&self, id: String) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.restore_stash(id);
        }
        let _turn = self.turn();
        Ok(gone::put_back_stash(&self.repo, id_of(&id)?)?)
    }

    /// The newest commits of this branch that no server has, newest first.
    pub fn loose_commits(&self, look: &Look) -> Result<Vec<LooseCommit>, Problem> {
        if let Some(far) = &self.far {
            return far.loose_commits(look);
        }
        let all = tidy::loose(&self.repo)?.into_iter();
        Ok(all.map(|c| LooseCommit { id: c.id.to_string(), you: look.history.is_you(&c.email), message: c.message, author: c.author, time: c.time, shared: c.shared }).collect())
    }

    /// Makes those commits into these, oldest first. The ones that aren't in any step go away.
    pub fn tidy(&self, head: String, steps: Vec<TidyStep>, stash_first: bool) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.tidy(head, steps, stash_first);
        }
        let _turn = self.turn();
        let step = |s: TidyStep| Ok(tidy::Step { ids: s.ids.iter().map(|id| id_of(id)).collect::<Result<_, Problem>>()?, message: s.message });
        let steps = steps.into_iter().map(step).collect::<Result<Vec<_>, Problem>>()?;
        let (how, stashed) = tidy::tidy(&self.repo, id_of(&head)?, &steps, stash_first)?;
        let (ops::Joined::Done(made), Some(stash)) = (how, stashed) else { return Ok(self.joined(how)) };
        let undo = ops::Undo::All(vec![ops::Undo::Move(made), ops::Undo::Unstash(stash)]);
        Ok(JoinResult { kind: JoinKind::Done, id: Some(made.id.to_string()), undo: Some(self.remember(undo)) })
    }

    /// Keeps some of the changes of an older commit, and makes the rest into a commit after it. Without a message for that,
    /// the rest stays in the files, uncommitted.
    pub fn split_commit(&self, head: String, id: String, keep: Vec<TickedFile>, message: String, rest: Option<String>) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.split_commit(head, id, keep, message, rest);
        }
        let _turn = self.turn();
        let keep: Vec<commit::Pick> = keep.into_iter().map(Into::into).collect();
        Ok(self.rewritten(rewrite::split(&self.repo, id_of(&head)?, id_of(&id)?, &keep, &message, rest.as_deref())?))
    }

    /// Puts uncommitted changes into an older commit, and changes its message.
    pub fn amend_older(&self, head: String, id: String, files: Vec<TickedFile>, message: String) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.amend_older(head, id, files, message);
        }
        let _turn = self.turn();
        let picks: Vec<commit::Pick> = files.into_iter().map(Into::into).collect();
        Ok(self.rewritten(rewrite::amend(&self.repo, id_of(&head)?, id_of(&id)?, &picks, &message)?))
    }

    fn rewritten(&self, how: ops::Joined) -> JoinResult {
        let ops::Joined::Done(made) = how else { return self.joined(how) };
        JoinResult { kind: JoinKind::Done, id: Some(made.id.to_string()), undo: Some(self.remember(ops::Undo::Rewrite(made))) }
    }

    /// Saves commits, oldest first, or these uncommitted changes as a patch file on this computer.
    pub fn save_patch(&self, ids: Vec<String>, files: Vec<TickedFile>, to: String) -> Result<(), Problem> {
        let bytes = match &self.far {
            Some(far) => far.patch_of(ids, files)?,
            None => self.patch_of(ids, files)?,
        };
        Ok(shelf::save(&bytes, false, Path::new(&to))?)
    }

    pub(crate) fn patch_of(&self, ids: Vec<String>, files: Vec<TickedFile>) -> Result<Vec<u8>, Problem> {
        if ids.is_empty() {
            let picks: Vec<commit::Pick> = files.into_iter().map(Into::into).collect();
            return Ok(patch::of_changes(&self.repo, &picks)?);
        }
        Ok(patch::of_commits(&self.repo, &ids.iter().map(|id| id_of(id)).collect::<Result<Vec<_>, _>>()?)?)
    }

    /// Says what the patch file at a place on this computer holds, and whether it fits.
    pub fn read_patch(&self, from: String) -> Result<PatchInfo, Problem> {
        let bytes = patch::open(Path::new(&from))?;
        match &self.far {
            Some(far) => far.look_at_patch(bytes),
            None => self.look_at_patch(bytes),
        }
    }

    pub(crate) fn look_at_patch(&self, bytes: Vec<u8>) -> Result<PatchInfo, Problem> {
        Ok(patch::read(&self.repo, &bytes)?.into())
    }

    /// Changes the files the way a patch file on this computer says, or with `commits` makes the commits in it.
    pub fn apply_patch(&self, from: String, commits: bool, stash_first: bool) -> Result<JoinResult, Problem> {
        let bytes = patch::open(Path::new(&from))?;
        match &self.far {
            Some(far) => far.use_patch(bytes, commits, stash_first),
            None => self.use_patch(bytes, commits, stash_first),
        }
    }

    pub(crate) fn use_patch(&self, bytes: Vec<u8>, commits: bool, stash_first: bool) -> Result<JoinResult, Problem> {
        let _turn = self.turn();
        if !commits {
            let undo = patch::apply(&self.repo, &bytes)?;
            return Ok(JoinResult { kind: JoinKind::Done, id: None, undo: Some(self.remember(undo)) });
        }
        let (how, stashed) = patch::commit(&self.repo, &bytes, stash_first)?;
        let (ops::Joined::Done(made), Some(stash)) = (how, stashed) else { return Ok(self.joined(how)) };
        let undo = ops::Undo::All(vec![ops::Undo::Move(made), ops::Undo::Unstash(stash)]);
        Ok(JoinResult { kind: JoinKind::Done, id: Some(made.id.to_string()), undo: Some(self.remember(undo)) })
    }

    /// Puts only these changes aside.
    pub fn stash_some(&self, files: Vec<TickedFile>, message: String) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.stash_some(files, message);
        }
        let _turn = self.turn();
        let picks: Vec<commit::Pick> = files.into_iter().map(Into::into).collect();
        Ok(self.remember(stashes::some(&self.repo, &picks, &message)?))
    }

    /// Puts another repository inside this one.
    pub fn add_part(&self, url: String, path: String) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.add_part(url, path);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        let undo = parts::add(&self.repo, &url, &path, &stop, |p| self.step(p))?;
        Ok(self.remember(undo))
    }

    /// Takes a submodule out.
    pub fn remove_part(&self, path: String) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.remove_part(path);
        }
        let _turn = self.turn();
        let undo = parts::remove(&self.repo, &path)?;
        Ok(self.remember(undo))
    }

    /// Merges a branch. With `apart` there is always a merge commit, even when the branch could just move forward.
    pub fn merge(&self, name: String, remote_only: bool, apart: bool) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.merge(name, remote_only, apart);
        }
        let _turn = self.turn();
        let how = if apart { ops::merge_apart } else { ops::merge };
        Ok(self.joined(how(&self.repo, &name, remote_only)?))
    }

    /// The messages of what a branch would bring in, the oldest first.
    pub fn squash_words(&self, name: String, remote_only: bool) -> Result<Vec<String>, Problem> {
        if let Some(far) = &self.far {
            return far.squash_words(name, remote_only);
        }
        Ok(ops::squash_words(&self.repo, &name, remote_only)?)
    }

    /// Brings in a branch as one new commit.
    pub fn squash(&self, name: String, remote_only: bool, message: String) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.squash(name, remote_only, message);
        }
        let _turn = self.turn();
        Ok(self.joined(ops::squash(&self.repo, &name, remote_only, &message)?))
    }

    /// Copies commits onto the branch, in this order.
    pub fn cherry_pick(&self, ids: Vec<String>) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.cherry_pick(ids);
        }
        let _turn = self.turn();
        Ok(self.joined(ops::cherry_pick(&self.repo, &checked(&ids)?)?))
    }

    /// Undoes commits with new ones, in this order.
    pub fn revert(&self, ids: Vec<String>, some_merge: bool) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.revert(ids, some_merge);
        }
        let _turn = self.turn();
        Ok(self.joined(ops::revert(&self.repo, &checked(&ids)?, some_merge)?))
    }

    /// Who else wrote commits here, those from the latest ones first.
    pub fn people(&self) -> Result<Vec<Person>, Problem> {
        if let Some(far) = &self.far {
            return far.people();
        }
        Ok(commit::people(&self.repo)?.into_iter().map(|(name, email)| Person { name, email }).collect())
    }

    /// Keeps new files out of sight, going by one of them.
    pub fn ignore(&self, path: String, scope: IgnoreScope, only_here: bool) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.ignore(path, scope, only_here);
        }
        let _turn = self.turn();
        Ok(self.remember(ignore::add(&self.repo, &path, scope.into(), only_here)?))
    }

    /// All tags on commits, newest first.
    pub fn tags(&self) -> Result<Vec<TagInfo>, Problem> {
        if let Some(far) = &self.far {
            return far.tags();
        }
        Ok(tags::list(&self.repo)?.into_iter().map(Into::into).collect())
    }

    /// Tags a commit, with a message or without.
    pub fn new_tag(&self, name: String, commit: String, message: String) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.new_tag(name, commit, message);
        }
        let _turn = self.turn();
        Ok(self.remember(tags::make(&self.repo, &name, id_of(&commit)?, &message)?))
    }

    /// Deletes a tag here, and on `server` if that is given.
    pub fn delete_tag(&self, name: String, id: String, server: Option<String>) -> Result<DeletedInfo, Problem> {
        if let Some(far) = &self.far {
            return far.noting(far.delete_tag(name, id, server));
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        let gone = tags::delete(&self.repo, &name, id_of(&id)?, server.as_deref(), &stop)?;
        Ok(DeletedInfo { undo: self.remember(gone.undo), names: gone.names, trouble: gone.trouble.map(Into::into) })
    }

    pub fn server_tags(&self, server: String) -> Result<Vec<ServerTag>, Problem> {
        if let Some(far) = &self.far {
            return far.server_tags(server);
        }
        let stop = self.fresh_stop();
        Ok(tags::on_server(&self.repo, &server, &stop)?.into_iter().map(|(name, id)| ServerTag { name, id: id.to_string() }).collect())
    }

    pub fn push_tags(&self, server: String, names: Vec<String>) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.push_tags(server, names);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(tags::push(&self.repo, &server, &names, &stop, |p| self.step(p))?)
    }

    /// Gets the tags of a server that aren't here yet.
    pub fn fetch_tags(&self, server: String) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.fetch_tags(server);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(tags::fetch(&self.repo, &server, &stop, |p| self.step(p))?)
    }

    /// The servers this repository knows.
    pub fn remotes(&self) -> Result<Vec<RemoteInfo>, Problem> {
        if let Some(far) = &self.far {
            return far.remotes();
        }
        Ok(remotes::list(&self.repo)?.into_iter().map(Into::into).collect())
    }

    pub fn add_remote(&self, name: String, url: String) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.add_remote(name, url);
        }
        let _turn = self.turn();
        Ok(self.remember(remotes::add(&self.repo, &name, &url)?))
    }

    /// Gives a server another name or other addresses. One that is still the way [`Session::remotes`] shows it stays.
    pub fn edit_remote(&self, name: String, to: String, url: String, push_url: String) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.edit_remote(name, to, url, push_url);
        }
        let _turn = self.turn();
        self.make_way();
        Ok(self.remember(remotes::edit(&self.repo, &name, &to, &url, &push_url)?))
    }

    /// Forgets a server. Nothing changes over there.
    pub fn remove_remote(&self, name: String) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.remove_remote(name);
        }
        let _turn = self.turn();
        self.make_way();
        Ok(self.remember(remotes::remove(&self.repo, &name)?))
    }

    pub fn fetch_remote(&self, name: String) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.fetch_remote(name);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(remotes::fetch(&self.repo, &name, &stop, |p| self.step(p))?)
    }

    /// Fetches, and forgets branches that were deleted on that server.
    pub fn prune_remote(&self, name: String) -> Result<DeletedInfo, Problem> {
        if let Some(far) = &self.far {
            return far.prune_remote(name);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        let (names, undo) = remotes::prune(&self.repo, &name, &stop, |p| self.step(p))?;
        Ok(DeletedInfo { undo: self.remember(undo), names, trouble: None })
    }

    /// Sends the current branch to this server, and says where it went.
    pub fn push_to(&self, remote: String) -> Result<String, Problem> {
        if let Some(far) = &self.far {
            return far.push_to(remote);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(ops::push_to(&self.repo, &remote, &stop, |p| self.step(p))?)
    }

    /// Puts all changes aside. Nothing comes back when there were none.
    pub fn stash(&self, message: String) -> Result<Option<u32>, Problem> {
        if let Some(far) = &self.far {
            return far.stash(message);
        }
        let _turn = self.turn();
        Ok(ops::stash(&self.repo, &message)?.map(|id| self.remember(ops::Undo::Unstash(id))))
    }

    /// The files in a stash.
    pub fn stash_files(&self, id: String) -> Result<Vec<FileInfo>, Problem> {
        if let Some(far) = &self.far {
            return far.stash_files(id);
        }
        Ok(stashes::files(&self.repo.gix()?, id_of(&id)?)?.into_iter().map(Into::into).collect())
    }

    /// How many files are in each of these.
    pub fn stash_counts(&self, ids: Vec<String>) -> Result<Vec<u32>, Problem> {
        if let Some(far) = &self.far {
            return far.stash_counts(ids);
        }
        let lib = self.repo.gix()?;
        ids.iter().map(|id| Ok(stashes::count(&lib, id_of(id)?).unwrap_or(0) as u32)).collect()
    }

    pub fn stash_diff(&self, id: String, path: String, all: bool, loose: bool) -> Result<DiffInfo, Problem> {
        if let Some(far) = &self.far {
            return far.stash_diff(id, path, all, loose);
        }
        Ok(stashes::in_stash(&self.repo.gix()?, id_of(&id)?, &path, all, loose)?.into())
    }

    pub fn stash_pictures(&self, id: String, path: String) -> Result<Pictures, Problem> {
        if let Some(far) = &self.far {
            return far.stash_pictures(id, path);
        }
        Ok(stashes::versions(&self.repo.gix()?, id_of(&id)?, &path)?.into())
    }

    /// Brings a stash back, and can leave a copy on the list. It can only be undone when nothing else was changed.
    pub fn unstash(&self, id: String, keep: bool) -> Result<Option<u32>, Problem> {
        if let Some(far) = &self.far {
            return far.unstash(id, keep);
        }
        let _turn = self.turn();
        Ok(stashes::bring_back(&self.repo, id_of(&id)?, keep)?.map(|u| self.remember(u)))
    }

    pub fn delete_stashes(&self, ids: Vec<String>) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.delete_stashes(ids);
        }
        let _turn = self.turn();
        let ids = ids.iter().map(|id| id_of(id)).collect::<Result<Vec<_>, _>>()?;
        Ok(self.remember(stashes::delete(&self.repo, &ids)?))
    }

    /// Opens a stash on a new branch, at the commit where it was made.
    pub fn stash_branch(&self, id: String, name: String) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.stash_branch(id, name);
        }
        let _turn = self.turn();
        Ok(stashes::branch(&self.repo, id_of(&id)?, &name)?)
    }

    /// Throws the changes to these files away.
    pub fn discard(&self, files: Vec<FileInfo>) -> Result<Option<u32>, Problem> {
        if let Some(far) = &self.far {
            return far.discard(files);
        }
        let _turn = self.turn();
        let paths: Vec<String> = files.into_iter().flat_map(|f| f.old_path.into_iter().chain([f.path])).collect();
        Ok(ops::discard(&self.repo, &paths)?.map(|u| self.remember(u)))
    }

    /// Throws some changed lines of a file away, counted in the diff with this stamp.
    pub fn discard_lines(&self, file: FileInfo, lines: Vec<u32>, stamp: i64) -> Result<u32, Problem> {
        if let Some(far) = &self.far {
            return far.discard_lines(file, lines, stamp);
        }
        let _turn = self.turn();
        Ok(self.remember(lines::discard(&self.repo, &file.into(), &lines, stamp as u64)?))
    }

    pub fn undo(&self, step: u32) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.undo(step);
        }
        let _turn = self.turn();
        let known = self.undos.lock().unwrap_or_else(|e| e.into_inner()).1.get(&step).cloned();
        let stop = self.fresh_stop();
        Ok(ops::undo(&self.repo, &known.ok_or_else(|| Fault::other("That can't be undone any more."))?, &stop)?)
    }

    pub fn fetch(&self) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.fetch();
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(ops::fetch(&self.repo, &stop, |p| self.step(p))?)
    }

    /// Gets older history that was left on the server: so many more commits of each branch, or with 0 all there are.
    pub fn older(&self, more: u32) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.older(more);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(ops::older(&self.repo, more, &stop, |p| self.step(p))?)
    }

    /// Fetches without getting in the way of anything: other work goes on, and whatever else talks to a server stops
    /// this first. Then the problem is [`super::types::ProblemKind::Stopped`].
    pub fn fetch_quietly(&self) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.fetch_quietly();
        }
        let stopped = || Fault::new(FaultKind::Stopped, "Stopped.");
        let (stop, _fetching) = {
            let _turn = self.turn.try_lock().map_err(|_| stopped())?;
            let fetching = self.fetching.try_lock().map_err(|_| stopped())?;
            let stop = Arc::new(Stop::default());
            *self.quiet.lock().unwrap_or_else(|e| e.into_inner()) = stop.clone();
            (stop, fetching)
        };
        Ok(ops::fetch_quietly(&self.repo, &stop)?)
    }

    /// Stops [`Session::fetch_quietly`].
    #[frb(sync)]
    pub fn stop_fetching_quietly(&self) {
        if let Some(far) = &self.far {
            return far.nudge(Nudge::StopQuiet);
        }
        self.quiet.lock().unwrap_or_else(|e| e.into_inner()).stop();
    }

    pub fn pull(&self) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.pull();
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(self.joined(ops::pull(&self.repo, &stop, |p| self.step(p))?))
    }

    /// Sends the current branch and says where it went.
    pub fn push(&self) -> Result<String, Problem> {
        if let Some(far) = &self.far {
            return far.push();
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(ops::push(&self.repo, &stop, |p| self.step(p))?)
    }

    /// What the server would lose by [`Session::push_over`].
    pub fn lost(&self, look: &Look) -> Result<LostInfo, Problem> {
        if let Some(far) = &self.far {
            return far.lost(look);
        }
        let lost = ops::lost(&self.repo)?;
        let some = lost.some.into_iter().map(|[summary, who, email]| LostCommit { you: look.history.is_you(&email), summary, who }).collect();
        Ok(LostInfo { tip: lost.tip.to_string(), count: lost.count, some })
    }

    /// Replaces the branch on the server by the current one, as long as it still ends at `tip`.
    pub fn push_over(&self, tip: String) -> Result<String, Problem> {
        if let Some(far) = &self.far {
            return far.push_over(tip);
        }
        let _turn = self.turn();
        let stop = self.fresh_stop();
        Ok(ops::push_over(&self.repo, id_of(&tip)?, &stop, |p| self.step(p))?)
    }

    /// How far the running fetch, pull or push is, from 0 to 1.
    #[frb(sync)]
    pub fn progress(&self) -> f64 {
        f64::from(self.far.as_ref().map_or(&self.done, |f| &*f.done).load(Ordering::Relaxed)) / 1000.0
    }

    /// Stops the running fetch, pull or push.
    #[frb(sync)]
    pub fn stop(&self) {
        if let Some(far) = &self.far {
            return far.nudge(Nudge::Stop);
        }
        self.stop.lock().unwrap_or_else(|e| e.into_inner()).stop();
    }

    pub fn clash(&self) -> Result<ClashInfo, Problem> {
        if let Some(far) = &self.far {
            return far.clash();
        }
        Ok(conflict::read(&self.repo)?.into())
    }

    /// The parts of a file with conflicts as they really are, for changing them.
    pub fn plain_parts(&self, path: String, stamp: i64) -> Result<Vec<PlainPart>, Problem> {
        if let Some(far) = &self.far {
            return far.plain_parts(path, stamp);
        }
        let parts = conflict::plain(&self.repo, &path, stamp as u64)?;
        Ok(parts.into_iter().map(|[text, ours, theirs]| PlainPart { text, ours, theirs }).collect())
    }

    /// Puts the three versions of a file with conflicts into a folder on this computer, for another program to merge:
    /// before both changes, ours and theirs. Returns their paths in this order.
    pub fn put_sides(&self, path: String, folder: String) -> Result<Vec<String>, Problem> {
        let (base, ours, theirs) = match &self.far {
            Some(far) => far.sides(path.clone())?,
            None => self.sides(path.clone())?,
        };
        let name = Path::new(&path).file_name().unwrap_or_default().to_string_lossy().into_owned();
        // the ending stays, as programs choose their colours by it
        let (stem, end) = match name.rfind('.') {
            Some(dot) if dot > 0 => name.split_at(dot),
            _ => (name.as_str(), ""),
        };
        let put = |what: &str, bytes: Vec<u8>| -> Result<String, Problem> {
            let to = Path::new(&folder).join(format!("{stem}_{what}{end}"));
            std::fs::write(&to, bytes).map_err(Fault::from)?;
            Ok(to.to_string_lossy().into_owned())
        };
        Ok(vec![put("BASE", base)?, put("LOCAL", ours)?, put("REMOTE", theirs)?])
    }

    pub(crate) fn sides(&self, path: String) -> Result<(Vec<u8>, Vec<u8>, Vec<u8>), Problem> {
        Ok(conflict::sides(&self.repo, &path)?)
    }

    /// Puts a file back to how git left it, with every conflict in it still open.
    pub fn restart_file(&self, path: String) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.restart_file(path);
        }
        let _turn = self.turn();
        Ok(conflict::restart(&self.repo, &path)?)
    }

    /// The git commands that ran in this repository since Merganser started, the newest first.
    pub fn commands(&self, changes_only: bool, most: u32) -> Result<Vec<GitCommand>, Problem> {
        if let Some(far) = &self.far {
            return far.commands(changes_only, most);
        }
        let all = told::all(&[&self.repo.root, &self.repo.git_dir], changes_only, most as usize);
        Ok(all.into_iter().map(|t| GitCommand { text: t.text, changes: t.changes, time: t.time, took: t.took.map(|d| d.as_millis() as i64), code: t.code, said: t.said }).collect())
    }

    /// The commit behind one side of a decision.
    pub fn who_said(&self, look: &Look, path: String, spot: u32, theirs: bool) -> Result<Option<WhoSaid>, Problem> {
        if let Some(far) = &self.far {
            return far.who_said(look, path, spot, theirs);
        }
        let said = conflict::said(&self.repo, &path, spot as usize, theirs)?;
        Ok(said.map(|s| WhoSaid { you: look.history.is_you(&s.email), summary: s.summary, who: s.who, time: s.time }))
    }

    /// Writes the decisions down and carries on with whatever was under way.
    pub fn finish(&self, decided: Vec<Decided>) -> Result<JoinResult, Problem> {
        if let Some(far) = &self.far {
            return far.finish(decided);
        }
        let _turn = self.turn();
        let choices: Vec<conflict::Choice> = decided.into_iter().map(Into::into).collect();
        Ok(self.joined(conflict::finish(&self.repo, &choices)?))
    }

    /// Puts everything back the way it was before the merge.
    pub fn cancel(&self) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            return far.cancel();
        }
        let _turn = self.turn();
        Ok(conflict::cancel(&self.repo)?)
    }

    /// Tells git who is committing, in this repository or in all of them. With nothing, this repository goes by the usual
    /// name and address again.
    pub fn set_identity(&self, name: String, email: String, everywhere: bool) -> Result<(), Problem> {
        if let Some(far) = &self.far {
            // everywhere means on this computer, and the servers go by that
            return if everywhere { super::library::set_git_identity(name, email) } else { far.call("set_identity", &(name, email)) };
        }
        Ok(ops::set_identity(Some(&self.repo.root), &name, &email, everywhere)?)
    }

    fn turn(&self) -> MutexGuard<'_, ()> {
        self.turn.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn remember(&self, step: ops::Undo) -> u32 {
        let mut undos = self.undos.lock().unwrap_or_else(|e| e.into_inner());
        undos.0 += 1;
        let n = undos.0;
        undos.1.insert(n, step);
        n
    }

    fn joined(&self, how: ops::Joined) -> JoinResult {
        match how {
            ops::Joined::Nothing => JoinResult { kind: JoinKind::Nothing, id: None, undo: None },
            ops::Joined::Clash => JoinResult { kind: JoinKind::Clash, id: None, undo: None },
            ops::Joined::Done(made) => JoinResult { kind: JoinKind::Done, id: Some(made.id.to_string()), undo: Some(self.remember(ops::Undo::Move(made))) },
        }
    }

    fn start_reading(&self) -> Arc<Stop> {
        let stop = Arc::new(Stop::default());
        std::mem::replace(&mut *self.reading.lock().unwrap_or_else(|e| e.into_inner()), stop.clone()).stop();
        stop
    }

    fn fresh_stop(&self) -> Arc<Stop> {
        self.make_way();
        self.step(0.0);
        let stop = Arc::new(Stop::default());
        *self.stop.lock().unwrap_or_else(|e| e.into_inner()) = stop.clone();
        stop
    }

    /// Ends the quiet fetch, so that two of them never write the same branches.
    fn make_way(&self) {
        self.stop_fetching_quietly();
        // git is gone at once, but a program it started may hang on to a dead connection
        for _ in 0..200 {
            match self.fetching.try_lock() {
                Err(TryLockError::WouldBlock) => std::thread::sleep(Duration::from_millis(10)),
                _ => return,
            }
        }
    }

    fn step(&self, p: f64) {
        let now = (p * 1000.0) as u32;
        if self.done.swap(now, Ordering::Relaxed) != now {
            self.tell.iter().for_each(|t| t(now));
        }
    }
}

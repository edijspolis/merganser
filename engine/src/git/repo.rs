//! One opened repository: where it is, which branches it has, and what it is in the middle of.

use std::collections::{HashMap, HashSet};
use std::hash::{DefaultHasher, Hash, Hasher};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, look};
use super::fault::unreadable;
use super::graph::{Anchors, Bits, Graph, COLORS, MAIN_COLOR, OWN_COLOR};
use super::history::{History, Known, Mark, MarkKind, Touched};
use super::stashes::{self, Stash};
use super::taken::{self, Taken};
use super::{away, refs, remotes, trees, turns};
use super::{Fault, FaultKind, Outcome};

/// With more branches than this, only the most recently used ones get a line.
const MOST_TIPS: usize = 40;

pub struct Repo {
    pub root: PathBuf,
    pub git_dir: PathBuf,
    pub common_dir: PathBuf,
    /// A branch keeps its colour for as long as the repository is open.
    colors: Mutex<HashMap<String, u8>>,
    /// The last look, and where the history on this computer was cut off then.
    last: Mutex<Option<(Arc<History>, Vec<ObjectId>)>>,
    known: Known,
    /// The files each commit changed, as far as someone looked for files.
    touched: Arc<Touched>,
    /// How many commits had to be read one by one, because git's index doesn't have them.
    pub(super) uncharted: AtomicU32,
    /// Someone has asked for the changed files.
    asked: AtomicBool,
    /// What it was like to look into the other folders of this repository.
    pub(super) looks: Mutex<HashMap<PathBuf, trees::Looked>>,
}

/// What is checked out. No `id` means the first commit is still to come, no `branch` means a bare commit is checked out.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Head {
    pub branch: Option<String>,
    pub id: Option<ObjectId>,
}

#[derive(Clone, Debug)]
pub struct Branch {
    /// `storm-alerts`, or `origin/storm-alerts` when it exists only there.
    pub name: String,
    /// The same without the server, as long as that leaves no doubt.
    pub short: String,
    pub remote_only: bool,
    pub here: bool,
    pub main: bool,
    pub id: ObjectId,
    pub row: Option<u32>,
    pub time: i64,
    pub color: u8,
    pub upstream: Option<String>,
    /// Commits the upstream lacks, and commits only it has.
    pub ahead: u32,
    pub behind: u32,
    /// Everything only the upstream has are older versions of commits you amended or rebased.
    pub rewritten: bool,
    /// Commits the current branch lacks.
    pub fresh: u32,
    /// The main branch has everything that is in this one.
    pub merged: bool,
    /// Too old to be drawn or put away, so nothing is known about its commits.
    pub hidden: bool,
    /// Someone put it away, so it isn't drawn.
    pub away: bool,
    /// Another folder of this repository where it is open.
    pub elsewhere: Option<String>,
    /// The branch on the server that can go when this one goes, because nothing else needs it.
    pub server: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Doing {
    Merge,
    CherryPick,
    /// Bringing in a branch as one commit, which git takes for a cherry-pick.
    Squash,
    Revert,
    Rebase,
    /// A rebase that puts commits of this branch in order.
    CleanUp,
    /// The search for the commit that broke something.
    Bisect,
    Other,
}

pub struct Snapshot {
    pub head: Head,
    /// Where the main branch ends, here or on the server, whichever is further.
    pub main: Option<u32>,
    pub branches: Vec<Branch>,
    pub remote: Option<String>,
    /// All servers it knows.
    pub remotes: Vec<String>,
    /// The newest commits of this branch that no server has, down to the first merge.
    pub loose: Vec<ObjectId>,
    pub doing: Option<Doing>,
    /// There are submodules.
    pub parts: bool,
    /// Big files are kept in LFS.
    pub big: bool,
    /// Only the newer part of the history is on this computer.
    pub shallow: bool,
    /// Changes put aside, newest first.
    pub stashes: Vec<Stash>,
    /// Branches too old to be drawn.
    pub hidden: u32,
    /// How many tags there are.
    pub tags: u32,
    pub history: Arc<History>,
}

struct Tip {
    name: String,
    remote: bool,
    id: ObjectId,
    time: i64,
}

impl Snapshot {
    /// The branches whose work came into the main one or yours without git knowing. This may take a while the first time.
    pub fn taken(&self) -> Outcome<Taken> {
        let tips: Vec<u32> = self.branches.iter().filter(|b| !b.main && !(b.merged && b.fresh == 0)).filter_map(|b| b.row).collect();
        taken::find(&self.history, &tips, self.main)
    }
}

impl Repo {
    /// Opens the repository that contains `path`.
    pub fn open(path: &Path) -> Outcome<Repo> {
        if !path.is_dir() {
            return Err(Fault::new(FaultKind::NotARepository, "This folder doesn't exist any more."));
        }
        let ask = |what: &[&str]| cli::run(look(path).arg("rev-parse").args(what), None);
        let ran = ask(&["--show-toplevel", "--absolute-git-dir", "--git-common-dir"])?;
        if !ran.ok() {
            if ran.err.contains("must be run in a work tree") {
                return Err(Fault::new(FaultKind::NotARepository, "This repository has no working files, so there's nothing to show.").detail(ran.err));
            }
            return Err(Fault::from_git(&ran.printed()));
        }
        let text = ran.text();
        let mut lines = text.lines().map(PathBuf::from);
        let mut next = || lines.next().ok_or_else(|| Fault::other("Git gave an answer that makes no sense.").detail(text.clone()));
        let (root, git_dir, common) = (next()?, next()?, next()?);
        let common_dir = if common.is_absolute() { common } else { path.join(common) };
        Ok(Repo { root, git_dir, common_dir, colors: Mutex::default(), last: Mutex::default(), known: Known::default(), touched: Arc::default(), uncharted: AtomicU32::new(0), asked: AtomicBool::new(false), looks: Mutex::default() })
    }

    /// A repository on another computer, of which there is no more than the name here.
    pub fn elsewhere(root: PathBuf) -> Repo {
        Repo { git_dir: root.join(".git"), common_dir: root.join(".git"), root, colors: Mutex::default(), last: Mutex::default(), known: Known::default(), touched: Arc::default(), uncharted: AtomicU32::new(0), asked: AtomicBool::new(false), looks: Mutex::default() }
    }

    /// True for the first one who asks.
    pub fn first_status(&self) -> bool {
        !self.asked.swap(true, Ordering::Relaxed)
    }

    /// Tells git that this folder is fine to work in, although another user owns it.
    pub fn trust(path: &Path) -> Outcome<()> {
        // git compares against the folder with .git in it, by its real path: no links and no dots
        let real = gix::path::realpath(path).unwrap_or_else(|_| path.into());
        let root = real.ancestors().find(|p| p.join(".git").exists()).unwrap_or(&real);
        cli::done(cli::git(&std::env::temp_dir()).args(["config", "--global", "--add", "safe.directory"]).arg(root), None)?;
        Ok(())
    }

    pub fn name(&self) -> String {
        self.root.file_name().map_or_else(|| self.root.display().to_string(), |n| n.to_string_lossy().into_owned())
    }

    /// Settings can change under us, so each look opens the repository afresh. It takes about a millisecond.
    pub fn gix(&self) -> Outcome<gix::Repository> {
        gix::open(&self.root).map_err(unreadable)
    }

    /// Changes whenever a branch, the checked out commit or the index does.
    pub fn pulse(&self) -> u64 {
        let mut h = DefaultHasher::new();
        let mut stamp = |p: &Path| {
            if let Ok(m) = p.metadata() {
                (p, m.len(), m.modified().ok()).hash(&mut h);
            }
        };
        ["HEAD", "index", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply", "BISECT_START", "BISECT_LOG", turns::FOLDER].iter().for_each(|n| stamp(&self.git_dir.join(n)));
        // what the other folders have open
        let others = std::fs::read_dir(self.common_dir.join("worktrees")).into_iter().flatten().flatten();
        others.for_each(|e| stamp(&e.path().join("HEAD")));
        ["packed-refs", "config", "logs/refs/stash", "shallow", away::FILE].iter().for_each(|n| stamp(&self.common_dir.join(n)));
        let mut todo = vec![self.common_dir.join("refs")];
        while let Some(dir) = todo.pop() {
            for entry in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
                match entry.file_type() {
                    Ok(t) if t.is_dir() => todo.push(entry.path()),
                    _ => stamp(&entry.path()),
                }
            }
        }
        // branches that are in tables, here and in the other folders
        refs::stamp(&self.git_dir, &self.common_dir).hash(&mut h);
        let others = std::fs::read_dir(self.common_dir.join("worktrees")).into_iter().flatten().flatten();
        others.for_each(|e| refs::stamp(&e.path(), &e.path()).hash(&mut h));
        h.finish()
    }

    pub fn head(&self, repo: &gix::Repository) -> Outcome<Head> {
        let (branch, id) = refs::head(repo)?;
        Ok(Head { branch: branch.map(|b| b.strip_prefix("refs/heads/").map(String::from).unwrap_or(b)), id })
    }

    /// Reads branches and history. With a `limit`, only the newest commits, which is enough for the first screen.
    pub fn snapshot(&self, limit: usize) -> Outcome<Snapshot> {
        let repo = self.gix()?;
        let head = self.head(&repo)?;
        let time_of = |id: ObjectId| repo.find_commit(id).ok().and_then(|c| c.time().ok()).map(|t| t.seconds);

        let (mut tips, mut tags, mut remote_main) = (Vec::new(), Vec::new(), None);
        for kind in ["refs/heads/", "refs/remotes/", "refs/tags/"] {
            for r in refs::below(&repo, kind)? {
                let (name, id) = (r.name[kind.len()..].to_string(), r.id);
                if kind == "refs/remotes/" && name.ends_with("/HEAD") {
                    remote_main = r.to.and_then(|to| to.strip_prefix(kind).map(String::from)).or(remote_main);
                } else if kind == "refs/tags/" {
                    tags.push((name, id));
                } else if let Some(time) = time_of(id) {
                    tips.push(Tip { name, remote: kind == "refs/remotes/", id, time });
                }
            }
        }

        let remotes = remotes::names(&repo);
        let upstream_of = |name: &str| -> Option<String> {
            let full = gix::refs::FullName::try_from(format!("refs/heads/{name}")).ok()?;
            let up = repo.branch_remote_tracking_ref_name(full.as_ref(), gix::remote::Direction::Fetch)?.ok()?;
            Some(up.as_bstr().to_str_lossy().strip_prefix("refs/remotes/")?.to_string())
        };
        // `origin/fix` → `fix`
        let bare = |name: &str| remotes::split(&remotes, name).map_or(name, |(_, b)| b).to_string();
        let mut same_name: HashMap<String, u32> = HashMap::new();
        tips.iter().for_each(|t| *same_name.entry(if t.remote { bare(&t.name) } else { t.name.clone() }).or_default() += 1);

        let main = self.main_branch(&repo, &tips, remote_main.as_deref().map(bare).as_deref(), &head);
        let ups: HashMap<String, String> =
            tips.iter().filter(|t| !t.remote).filter_map(|t| Some((t.name.clone(), upstream_of(&t.name)?))).filter(|(_, u)| tips.iter().any(|t| t.remote && t.name == *u)).collect();
        let is_main = |t: &Tip| main.as_deref() == Some(if t.remote { bare(&t.name) } else { t.name.clone() }.as_str());
        let is_here = |t: &Tip| !t.remote && head.branch.as_deref() == Some(t.name.as_str());
        tips.sort_by_key(|t| (!is_here(t), !(is_main(t) && !t.remote), t.remote, std::cmp::Reverse(t.time)));

        // the branch you're on and the main one are always there, and the remote side of a branch goes where that one goes
        let listed = away::read(self);
        let own_up = head.branch.as_ref().and_then(|b| ups.get(b));
        let asked = |t: &Tip| listed.contains(&format!("refs/{}/{}", if t.remote { "remotes" } else { "heads" }, t.name));
        let (mut kept_ups, mut gone_names) = (HashSet::new(), HashSet::new());
        if !listed.is_empty() {
            for t in tips.iter().filter(|t| !t.remote) {
                if asked(t) && !is_here(t) && !is_main(t) {
                    gone_names.insert(t.name.clone());
                } else {
                    kept_ups.extend(ups.get(&t.name).cloned());
                }
            }
        }
        let gone_ups: HashSet<String> = gone_names.iter().filter_map(|n| ups.get(n)).cloned().collect();
        let away = |t: &Tip| {
            if !t.remote {
                return gone_names.contains(&t.name);
            }
            !is_main(t) && own_up != Some(&t.name) && !kept_ups.contains(&t.name) && (asked(t) || gone_ups.contains(&t.name) || gone_names.contains(&bare(&t.name)))
        };

        // your branch, the main one and their remote sides always count as recent
        let mut by_age: Vec<i64> = tips.iter().filter(|t| !away(t)).map(|t| t.time).collect();
        by_age.sort_unstable_by_key(|t| std::cmp::Reverse(*t));
        let oldest = by_age.get(MOST_TIPS).copied().unwrap_or(i64::MIN);
        let keep = |t: &Tip| !away(t) && (t.time > oldest || oldest == i64::MIN || is_here(t) || is_main(t) || own_up == Some(&t.name));
        let (shown, hidden): (Vec<&Tip>, Vec<&Tip>) = tips.iter().partition(|t| keep(t));

        let color_of = {
            let mut colors = self.colors.lock().unwrap_or_else(|e| e.into_inner());
            let mut next = colors.values().filter(|c| **c > OWN_COLOR).count() as u8;
            for t in &shown {
                let name = if t.remote { bare(&t.name) } else { t.name.clone() };
                if colors.contains_key(&name) {
                    continue;
                }
                let color = if main.as_deref() == Some(&name) {
                    MAIN_COLOR
                } else if is_here(t) && !colors.values().any(|c| *c == OWN_COLOR) {
                    OWN_COLOR
                } else {
                    next += 1;
                    OWN_COLOR + 1 + (next - 1) % (COLORS - OWN_COLOR - 1)
                };
                colors.insert(name, color);
            }
            let colors = colors.clone();
            move |t: &Tip| colors.get(&if t.remote { bare(&t.name) } else { t.name.clone() }).copied().unwrap_or(OWN_COLOR + 1)
        };

        let shallow = cut_off(&repo);
        // where the history was cut off, commits had no parents, and by now they may have
        let before = self.last.lock().unwrap_or_else(|e| e.into_inner()).clone().filter(|l| l.1 == shallow).map(|l| l.0);
        let cached = index_of(&repo);
        let mut uncharted = 0;
        let starts = head.id.into_iter().chain(shown.iter().map(|t| t.id));
        let mut graph = Graph::walk(starts, limit, before.as_deref().map(|h| &h.graph), |id| -> Outcome<(i64, Vec<ObjectId>)> {
            if let Some(c) = cached.as_ref().and_then(|g| g.commit_by_id(id)) {
                let g = cached.as_ref().expect("just used");
                if let Ok(up) = c.iter_parents().map(|p| p.map(|p| g.id_at(p).to_owned())).collect::<Result<Vec<_>, _>>() {
                    return Ok((c.committer_timestamp() as i64, up));
                }
            }
            uncharted += 1;
            let commit = repo.find_commit(*id).map_err(unreadable)?;
            let time = commit.time().map(|t| t.seconds).unwrap_or_default();
            let cut = shallow.contains(id);
            Ok((time, if cut { Vec::new() } else { commit.parent_ids().map(|p| p.detach()).collect() }))
        })?;

        self.uncharted.fetch_add(uncharted, Ordering::Relaxed);

        let rows: HashMap<&str, u32> = tips.iter().filter_map(|t| Some((t.name.as_str(), graph.row(&t.id)?))).collect();
        let row_of = |name: &str| rows.get(name).copied();
        let head_row = head.id.and_then(|id| graph.row(&id));
        // a remote side that is further along on the same line carries the line
        let top_of = |own: Option<u32>, up: Option<u32>| match (own, up) {
            (Some(o), Some(u)) if u < o && graph.on_line(u, o) => Some(u),
            (Some(o), _) => Some(o),
            (None, u) => u,
        };
        let up_of_main = main.as_ref().and_then(|m| ups.get(m).cloned().or_else(|| tips.iter().find(|t| t.remote && bare(&t.name) == *m).map(|t| t.name.clone())));
        let anchors = Anchors {
            main: top_of(main.as_deref().and_then(row_of), up_of_main.as_deref().and_then(row_of)),
            own_top: top_of(head_row, head.branch.as_ref().and_then(|b| ups.get(b)).and_then(|u| row_of(u))),
            head: head_row,
            own_color: shown.iter().find(|t| is_here(t)).map_or(OWN_COLOR, |t| color_of(t)),
            tips: shown.iter().rev().filter_map(|t| Some((graph.row(&t.id)?, color_of(t)))).collect(),
        };
        graph.lay_out(&anchors);

        let mine = head_row.map_or_else(|| Bits::new(graph.len()), |r| graph.reach([r]));
        let mut marks: HashMap<u32, Vec<Mark>> = HashMap::new();
        let mut mark = |id: &ObjectId, name: &str, kind, color| {
            if let Some(row) = graph.row(id) {
                marks.entry(row).or_default().push(Mark { name: name.to_string(), kind, color });
            }
        };
        if head.branch.is_none() {
            head.id.iter().for_each(|id| mark(id, "HEAD", MarkKind::Local, OWN_COLOR));
        }
        let done = anchors.main.map_or_else(|| Bits::new(graph.len()), |r| graph.reach([r]));
        let mut followers: HashMap<&str, u32> = HashMap::new();
        ups.values().for_each(|u| *followers.entry(u).or_default() += 1);
        let own: HashSet<&str> = tips.iter().filter(|t| !t.remote).map(|t| t.name.as_str()).collect();
        let same: HashSet<&str> = {
            let ids: HashMap<&str, ObjectId> = tips.iter().filter(|t| t.remote).map(|t| (t.name.as_str(), t.id)).collect();
            tips.iter().filter(|t| !t.remote).filter_map(|t| Some((ups.get(&t.name)?.as_str(), t.id))).filter(|(u, id)| ids.get(u) == Some(id)).map(|(u, _)| u).collect()
        };
        // yours follows another server, such as your fork, and this one has something it lacks
        let brings_news = |name: &str, row: Option<u32>| ups.contains_key(name) && row.zip(row_of(name)).is_some_and(|(there, here)| !graph.reach([here]).get(there));
        let loose = head_row.filter(|_| head.branch.is_some()).map_or_else(Vec::new, |here| {
            let there = graph.reach(tips.iter().filter(|t| t.remote).filter_map(|t| row_of(&t.name)));
            // the parent may not be loaded yet
            let next = |row: &u32| graph.parents(*row).first().copied().filter(|r| (*r as usize) < graph.len());
            let own = std::iter::successors(Some(here), next).take_while(|r| !there.get(*r) && graph.parents(*r).len() < 2);
            let own: Vec<ObjectId> = own.take(super::tidy::MOST).map(|r| graph.ids[r as usize]).collect();
            let undrawn = tips.iter().filter(|t| t.remote && row_of(&t.name).is_none()).map(|t| (t.id, t.time));
            unshared(&repo, own, undrawn)
        });
        let mut branches = Vec::new();
        let open = super::trees::elsewhere(self);
        for (t, drawn) in shown.iter().map(|t| (t, true)).chain(hidden.iter().map(|t| (t, false))) {
            let up = ups.get(&t.name).filter(|_| !t.remote);
            let tracked = t.remote && followers.contains_key(t.name.as_str());
            if drawn && !(t.remote && same.contains(t.name.as_str())) {
                mark(&t.id, &t.name, if t.remote { MarkKind::Remote } else { MarkKind::Local }, color_of(t));
            }
            let row = graph.row(&t.id);
            // one that was put away by itself stays on the list, or it could never come back
            let alone = t.remote && asked(t) && away(t);
            if tracked || (t.remote && !alone && own.contains(bare(&t.name).as_str()) && !brings_news(&bare(&t.name), row)) {
                continue;
            }
            let (mut ahead, mut behind, mut rewritten) = (0, 0, false);
            if let (Some(r), Some(u)) = (row, up.and_then(|u| row_of(u))) {
                if r != u {
                    ahead = graph.count_beyond(r, &graph.reach([u]));
                    let theirs = graph.beyond(u, &graph.reach([r]));
                    behind = theirs.len() as u32;
                    if ahead > 0 && behind > 0 {
                        let (amended, rebased) = self.replaced(&repo, &t.name);
                        rewritten = theirs.iter().all(|row| amended.contains(&graph.ids[*row as usize])) || was_in(&repo, rebased, graph.ids[u as usize]);
                    }
                }
            }
            branches.push(Branch {
                name: t.name.clone(),
                short: Some(bare(&t.name)).filter(|b| t.remote && same_name[b] == 1).unwrap_or_else(|| t.name.clone()),
                remote_only: t.remote,
                here: is_here(t),
                main: is_main(t),
                id: t.id,
                row,
                time: t.time,
                color: color_of(t),
                upstream: up.cloned(),
                ahead,
                behind,
                rewritten,
                fresh: row.map_or(0, |r| graph.count_beyond(r, &mine)),
                merged: !is_main(t) && row.is_some_and(|r| done.get(r)),
                hidden: !drawn && row.is_none(),
                away: away(t),
                elsewhere: open.get(&t.name).filter(|_| !t.remote).cloned(),
                server: if t.remote { Some(t.name.clone()) } else { up.cloned() }
                    .filter(|s| main.as_ref() != Some(&bare(s)) && !is_main(t) && followers.get(s.as_str()).is_none_or(|n| *n == 1)),
            });
        }
        tags.iter().for_each(|(name, id)| mark(id, name, MarkKind::Tag, MAIN_COLOR));

        let you = cli::lent(&self.root).map(|(_, email)| email).or_else(|| repo.config_snapshot().string("user.email").map(|e| e.to_str_lossy().into_owned())).map(|e| e.to_lowercase());
        let history = Arc::new(History::new(Some(repo.clone().into_sync()), graph, marks, mine, head_row, you, self.known.clone()).remembering(self.touched.clone()));
        *self.last.lock().unwrap_or_else(|e| e.into_inner()) = Some((history.clone(), shallow.clone()));
        let origin = head.branch.as_ref().and_then(|b| repo.branch_remote_name(b.as_str(), gix::remote::Direction::Fetch)).map(|n| n.as_bstr().to_str_lossy().into_owned());
        let remote = origin.filter(|o| remotes.contains(o)).or_else(|| remotes.iter().find(|r| *r == "origin").or(remotes.first()).cloned());
        let old = hidden.iter().filter(|t| !t.remote && !away(t)).count() as u32;
        Ok(Snapshot { head, main: anchors.main, branches, remote, remotes, loose, doing: doing(&repo), parts: super::parts::any(self), big: super::big::any(self), shallow: !shallow.is_empty(), stashes: stashes::list(self, &repo), hidden: old, tags: tags.len() as u32, history })
    }

    /// The commits that were amended on a branch, as they were before, and where it was right before each rebase.
    /// Git writes that down in the branch's log.
    fn replaced(&self, lib: &gix::Repository, branch: &str) -> (HashSet<ObjectId>, HashSet<ObjectId>) {
        let (mut amended, mut rebased) = (HashSet::new(), HashSet::new());
        for refs::Entry { old, what, .. } in refs::log(lib, &format!("refs/heads/{branch}")) {
            let Some(old) = old else { continue };
            if what.starts_with("commit (amend)") {
                amended.insert(old);
            } else if (what.starts_with("rebase") || what.starts_with("pull")) && what.contains("(finish): refs/heads/") {
                rebased.insert(old);
            }
        }
        (amended, rebased)
    }

    /// The branch everything else grows from.
    fn main_branch(&self, repo: &gix::Repository, tips: &[Tip], remote_main: Option<&str>, head: &Head) -> Option<String> {
        let exists = |n: &str| tips.iter().any(|t| t.name == n || t.remote && t.name.ends_with(&format!("/{n}")));
        let set = repo.config_snapshot().string("init.defaultBranch").map(|n| n.to_str_lossy().into_owned());
        let found = remote_main.into_iter().chain(set.as_deref()).chain(["main", "master", "trunk", "develop"]).find(|n| exists(n)).map(String::from);
        found.or_else(|| head.branch.clone())
    }
}

/// The commits whose parents were left out, because only the newer part of the history was asked for.
pub fn cut_off(repo: &gix::Repository) -> Vec<ObjectId> {
    repo.shallow_commits().ok().flatten().map(|all| all.iter().copied().collect()).unwrap_or_default()
}

/// Git's index of the history, unless something here isn't the way the index says.
pub fn index_of(repo: &gix::Repository) -> Option<gix::commitgraph::Graph> {
    let replaced = || refs::below(repo, "refs/replace/").is_ok_and(|all| !all.is_empty());
    if !cut_off(repo).is_empty() || replaced() {
        return None;
    }
    repo.commit_graph_if_enabled().ok().flatten()
}

pub fn doing(repo: &gix::Repository) -> Option<Doing> {
    use gix::state::InProgress::*;
    let written = repo.state();
    // the two that aren't always in files, which the other way of finding out goes by
    let state = match written {
        Some(Rebase | RebaseInteractive | ApplyMailbox | ApplyMailboxRebase) => written,
        _ if refs::under_way(repo, "CHERRY_PICK_HEAD").is_some() => Some(CherryPick),
        None => refs::under_way(repo, "REVERT_HEAD").map(|_| Revert),
        _ => written,
    };
    Some(match state? {
        Merge => Doing::Merge,
        CherryPick if super::ops::squashing(repo).is_some() => Doing::Squash,
        CherryPick | CherryPickSequence => Doing::CherryPick,
        Revert | RevertSequence => Doing::Revert,
        RebaseInteractive if repo.git_dir().join(super::tidy::SIGN).exists() => Doing::CleanUp,
        Rebase | RebaseInteractive | ApplyMailboxRebase => Doing::Rebase,
        Bisect => Doing::Bisect,
        _ => Doing::Other,
    })
}

/// Of the newest commits of a branch, newest first, those that none of these other tips has.
fn unshared(repo: &gix::Repository, mut own: Vec<ObjectId>, tips: impl Iterator<Item = (ObjectId, i64)>) -> Vec<ObjectId> {
    let Some(since) = own.last().and_then(|id| repo.find_commit(*id).ok()?.time().ok()).map(|t| t.seconds) else { return own };
    let tips: Vec<ObjectId> = tips.filter(|t| t.1 >= since).map(|t| t.0).collect();
    if tips.is_empty() {
        return own;
    }
    let newest_first = gix::revision::walk::Sorting::ByCommitTimeCutoff { order: Default::default(), seconds: since };
    let Ok(walk) = repo.rev_walk(tips).sorting(newest_first).all() else { return own };
    for c in walk.map_while(Result::ok) {
        // whoever has a commit has those before it, too
        if let Some(i) = own.iter().position(|id| *id == c.id) {
            own.truncate(i);
        }
        if own.is_empty() {
            break;
        }
    }
    own
}

/// Whether a commit was part of what these older versions of a branch held.
fn was_in(repo: &gix::Repository, old: HashSet<ObjectId>, id: ObjectId) -> bool {
    if old.contains(&id) {
        return true;
    }
    let Some(time) = repo.find_commit(id).ok().and_then(|c| c.time().ok()) else { return false };
    // git clears away old versions after a while
    let old = old.into_iter().filter(|id| repo.has_object(id));
    let newest_first = gix::revision::walk::Sorting::ByCommitTimeCutoff { order: Default::default(), seconds: time.seconds };
    let Ok(walk) = repo.rev_walk(old).sorting(newest_first).all() else { return false };
    // more than this would take longer than the answer is worth
    walk.take(5000).map_while(Result::ok).any(|c| c.id == id)
}

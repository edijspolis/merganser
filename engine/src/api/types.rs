use flutter_rust_bridge::frb;
use serde::{Deserialize, Serialize};

use crate::git::{been, bisect, commit, conflict, diff, fault, files, gone, history, ignore, keys, library, parts, patch, remotes, repo, shelf, signs, stashes::Stash, status, tags};

/// Translates one plain enum into another with the same names.
macro_rules! same_names {
    ($from:path, $to:ident, $($name:ident),+) => {
        impl From<$from> for $to {
            fn from(x: $from) -> Self {
                use $from as F;
                match x { $(F::$name => $to::$name),+ }
            }
        }
    };
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy)]
pub enum ProblemKind {
    NoGit,
    NotARepository,
    Untrusted,
    LocalChanges,
    SignIn,
    Offline,
    Behind,
    Busy,
    NoIdentity,
    Stale,
    Unfinished,
    Stopped,
    Check,
    Other,
}
same_names!(fault::FaultKind, ProblemKind, NoGit, NotARepository, Untrusted, LocalChanges, SignIn, Offline, Behind, Busy, NoIdentity, Stale, Unfinished, Stopped, Check, Other);

/// Something went wrong, in words for the person and in git's own.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Problem {
    pub kind: ProblemKind,
    pub message: String,
    pub detail: String,
    /// The server to sign in to, when a username and password could help.
    pub ask: Option<SignInAsk>,
}

/// Who commits.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
pub struct Identity {
    pub name: String,
    pub email: String,

    /// The repository has them in its own settings, whatever the usual ones are.
    pub own: bool,
}

/// A server that wants to know who you are.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct SignInAsk {
    /// Such as `https://example.com:8080`.
    pub server: String,
    /// The username, when the address has one.
    pub user: String,
    /// It got a username and password, and they were wrong.
    pub wrong: bool,
    /// It knows who you are, but you may not do this.
    pub denied: bool,
    /// Git has a place to keep passwords for this server.
    pub can_keep: bool,
}

impl From<keys::Ask> for SignInAsk {
    fn from(a: keys::Ask) -> Self {
        SignInAsk { server: a.server, user: a.user, wrong: a.wrong, denied: a.denied, can_keep: a.can_keep }
    }
}

impl From<fault::Fault> for Problem {
    fn from(f: fault::Fault) -> Self {
        f.ask.iter().for_each(|a| crate::far::link::asked_here(&a.server));
        Problem { kind: f.kind.into(), message: f.message, detail: f.detail, ask: f.ask.map(Into::into) }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy)]
pub enum Underway {
    Merge,
    CherryPick,
    Squash,
    Revert,
    Rebase,
    CleanUp,
    Bisect,
    Other,
}
same_names!(repo::Doing, Underway, Merge, CherryPick, Squash, Revert, Rebase, CleanUp, Bisect, Other);

#[derive(Serialize, Deserialize, Debug, Clone, Copy)]
pub enum FileState {
    New,
    Edited,
    Deleted,
    Renamed,
    Submodule,
    Conflict,
}
same_names!(diff::ChangeKind, FileState, New, Edited, Deleted, Renamed, Submodule, Conflict);

#[derive(Serialize, Deserialize, Debug, Clone, Copy)]
pub enum LineState {
    Same,
    Added,
    Removed,
    /// Unchanged lines were left out here.
    Gap,
}
same_names!(diff::LineKind, LineState, Same, Added, Removed, Gap);

#[derive(Serialize, Deserialize, Debug, Clone, Copy)]
pub enum RefKind {
    Local,
    Remote,
    Tag,
}
same_names!(history::MarkKind, RefKind, Local, Remote, Tag);

#[derive(Serialize, Deserialize, Debug, Clone, Copy)]
pub enum DecisionKind {
    Lines,
    WeDeleted,
    TheyDeleted,
    Whole,
    Settled,
}
same_names!(conflict::ClashKind, DecisionKind, Lines, WeDeleted, TheyDeleted, Whole, Settled);

#[derive(Serialize, Deserialize, Debug, Clone, Copy)]
pub enum Side {
    Ours,
    Theirs,
    Both,
}

impl From<Side> for conflict::Take {
    fn from(s: Side) -> Self {
        match s {
            Side::Ours => conflict::Take::Ours,
            Side::Theirs => conflict::Take::Theirs,
            Side::Both => conflict::Take::Both,
        }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct BranchInfo {
    pub name: String,
    /// The same without the server, as long as that leaves no doubt.
    pub short: String,
    pub remote_only: bool,
    pub here: bool,
    pub main: bool,
    pub id: String,
    pub row: Option<u32>,
    pub time: i64,
    pub color: u32,
    pub upstream: Option<String>,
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
    /// You put it away, so it isn't drawn.
    pub away: bool,
    /// Another folder of this repository where it is open.
    pub elsewhere: Option<String>,
    /// The branch on the server that can go when this one goes, because nothing else needs it.
    pub server: Option<String>,
}

impl From<&repo::Branch> for BranchInfo {
    fn from(b: &repo::Branch) -> Self {
        BranchInfo {
            name: b.name.clone(),
            short: b.short.clone(),
            remote_only: b.remote_only,
            here: b.here,
            main: b.main,
            id: b.id.to_string(),
            row: b.row,
            time: b.time,
            color: b.color.into(),
            upstream: b.upstream.clone(),
            ahead: b.ahead,
            behind: b.behind,
            rewritten: b.rewritten,
            fresh: b.fresh,
            merged: b.merged,
            hidden: b.hidden,
            away: b.away,
            elsewhere: b.elsewhere.clone(),
            server: b.server.clone(),
        }
    }
}

/// Branches whose work is somewhere else by now without git knowing, by their newest commits.
#[derive(Serialize, Deserialize, Debug, Clone, Default)]
pub struct AbsorbedInfo {
    /// The main branch has everything that is in them.
    pub main: Vec<String>,
    /// The one you're on has it.
    pub here: Vec<String>,
}

impl From<crate::git::taken::Taken> for AbsorbedInfo {
    fn from(t: crate::git::taken::Taken) -> Self {
        let text = |ids: Vec<gix::ObjectId>| ids.iter().map(|id| id.to_string()).collect();
        AbsorbedInfo { main: text(t.main), here: text(t.here) }
    }
}

/// A branch that has to go.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct DoomedBranch {
    pub name: String,
    /// Where it was when you decided that.
    pub id: String,
    /// It exists here, and not only on the server.
    pub local: bool,
    /// The branch on the server that has to go with it.
    pub server: Option<String>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct DeletedInfo {
    pub undo: u32,
    /// What is gone, here or on the server.
    pub names: Vec<String>,
    /// Why the rest is still there.
    pub trouble: Option<Problem>,
}

/// A pull request that is a branch here now.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct TakenInfo {
    /// Goes back to where you were. Nothing, when you were on that branch already.
    pub undo: Option<u32>,
    pub name: String,
    /// The branch is new, and stays after undoing until someone deletes it.
    pub made: bool,
}

/// Changes put aside for later.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct StashInfo {
    pub id: String,
    pub name: String,
    /// The branch it was made on.
    pub branch: Option<String>,
    pub time: i64,
}

impl From<&Stash> for StashInfo {
    fn from(s: &Stash) -> Self {
        StashInfo { id: s.id.to_string(), name: s.name(), branch: s.branch().map(Into::into), time: s.time }
    }
}

/// A name for a commit that stays where it is.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct TagInfo {
    pub name: String,
    /// What the name points to: the commit, or a note with a message about it.
    pub id: String,
    pub commit: String,
    /// What the commit says.
    pub summary: String,
    /// What was written about the tag itself.
    pub message: Option<String>,
    pub time: i64,
}

impl From<tags::Tag> for TagInfo {
    fn from(t: tags::Tag) -> Self {
        TagInfo { name: t.name, id: t.id.to_string(), commit: t.commit.to_string(), summary: t.summary, message: t.message, time: t.time }
    }
}

/// A server the repository knows.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct RemoteInfo {
    pub name: String,
    /// The address, without a password that may be in it.
    pub url: String,
    /// Where pushes go, when that is another address.
    pub push_url: Option<String>,
    /// There is a password in the address, which isn't shown.
    pub secret: bool,
    /// How many of its branches are known here.
    pub branches: u32,
    /// Your branches that follow one of those.
    pub followers: Vec<String>,
}

impl From<remotes::Remote> for RemoteInfo {
    fn from(r: remotes::Remote) -> Self {
        RemoteInfo { name: r.name, url: r.url, push_url: r.push_url, secret: r.secret, branches: r.branches, followers: r.followers }
    }
}

/// What it would mean for the current branch to end at another commit.
#[derive(Serialize, Deserialize, Debug, Clone, Copy)]
pub struct SpanInfo {
    /// Commits that leave the branch.
    pub leaves: u32,
    /// Those of them that no other branch, tag or server has.
    pub only: u32,
    /// Commits that come in.
    pub joins: u32,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy)]
pub struct MovedInfo {
    pub undo: u32,
    /// Your changes were put aside, and are still there.
    pub stashed: bool,
}

/// How it came that no branch has a commit any more.
#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
pub enum GoneWhy {
    /// It was amended, and this is how it was before.
    Amended,
    /// The branch was rebased or cleaned up.
    Rewritten,
    /// The branch was moved to another commit.
    Moved,
    /// The branch was deleted.
    Deleted,
    /// It was made while no branch was checked out.
    Loose,
    /// Someone replaced the branch on the server.
    Replaced,
    /// A stash that was deleted, or changes that were thrown away.
    Stash,
    Unknown,
}
same_names!(gone::Why, GoneWhy, Amended, Rewritten, Moved, Deleted, Loose, Replaced, Stash, Unknown);

/// A commit as one line of a list.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct BareCommit {
    pub id: String,
    pub title: String,
    pub author: String,
    pub you: bool,
    pub time: i64,
}

/// A commit that added or removed the text that was searched for.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct CodeFind {
    pub commit: BareCommit,
    pub places: Vec<CodePlace>,
}

/// How often the text was in a file before and after the commit.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct CodePlace {
    pub path: String,
    pub before: u32,
    pub after: u32,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy)]
pub enum ItemKind {
    Folder,
    File,
    Link,
    /// Another repository.
    Part,
}
same_names!(shelf::ItemKind, ItemKind, Folder, File, Link, Part);

/// Something in a folder, as it was at a commit.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct FolderItem {
    pub name: String,
    pub kind: ItemKind,
    /// In bytes, for files.
    pub size: i64,
}

/// Two commits, and the changes that lead from one to the other.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Ends {
    pub from: String,
    pub to: String,
}

/// How two commits are related.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Meeting {
    /// The last commit both have, unless they have nothing in common.
    pub base: Option<String>,
    /// What only one of them has, newest first. Of many, only the first are listed.
    pub left: Vec<BareCommit>,
    pub right: Vec<BareCommit>,
    pub left_count: u32,
    pub right_count: u32,
}

/// Lost commits that hang together.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct GoneLine {
    pub why: GoneWhy,
    /// The branch they were on.
    pub branch: Option<String>,
    /// When they got lost, as far as anyone knows.
    pub left: i64,
    /// What is lost, newest first. Of many, these are only the first ones.
    pub commits: Vec<BareCommit>,
    pub count: u32,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
pub enum BeenWhat {
    Committed,
    Amended,
    Switched,
    Merged,
    Pulled,
    Rebased,
    Tidied,
    CherryPicked,
    Reverted,
    Moved,
    Undone,
    Started,
    Renamed,
    Cloned,
    Other,
}
same_names!(been::What, BeenWhat, Committed, Amended, Switched, Merged, Pulled, Rebased, Tidied, CherryPicked, Reverted, Moved, Undone, Started, Renamed, Cloned, Other);

/// One step you, or a branch, took.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct BeenStep {
    /// The commit it led to.
    pub commit: BareCommit,
    pub before: Option<String>,
    pub time: i64,
    pub what: BeenWhat,
    /// The branch it was about, or what git wrote down when nothing else is known.
    pub name: Option<String>,
    pub from: Option<String>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct BeenInfo {
    /// Newest first.
    pub steps: Vec<BeenStep>,
    pub more: bool,
}

/// What you found out about a commit.
#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
pub enum HuntMark {
    Works,
    Broken,
    /// It can't be tried.
    Skip,
}

impl From<HuntMark> for bisect::Mark {
    fn from(m: HuntMark) -> Self {
        match m {
            HuntMark::Works => bisect::Mark::Works,
            HuntMark::Broken => bisect::Mark::Broken,
            HuntMark::Skip => bisect::Mark::Skip,
        }
    }
}

/// The search for the commit that broke something.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct HuntInfo {
    pub broken: Option<String>,
    pub works: Vec<String>,
    pub skipped: Vec<String>,
    /// The commit to try now.
    pub at: Option<String>,
    /// How many commits may still be the one, and about how many more have to be tried.
    pub left: u32,
    pub steps: u32,
    pub found: Option<String>,
    /// It is one of these, but none of them can be tried.
    pub either: Vec<String>,
    /// The branch or commit this began on.
    pub home: String,
    /// There is an answer to take back.
    pub back: bool,
    /// The rows of the commits that may still be the one, in order.
    pub rows: Vec<u32>,
}

/// A commit that no server has.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct LooseCommit {
    pub id: String,
    /// All of it.
    pub message: String,
    pub author: String,
    pub you: bool,
    pub time: i64,
    /// Another branch of yours has it, too.
    pub shared: bool,
}

/// A commit that comes out of a clean-up: these, oldest first, made into one.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct TidyStep {
    pub ids: Vec<String>,
    /// What it says from now on. Otherwise it keeps the message of the first one.
    pub message: Option<String>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct ServerTag {
    pub name: String,
    pub id: String,
}

/// A commit in a patch file.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct PatchLetter {
    pub title: String,
    pub author: String,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct PatchedFile {
    pub path: String,
    pub added: u32,
    pub removed: u32,
    pub binary: bool,
}

/// What a patch file holds.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct PatchInfo {
    /// The commits in it, oldest first. There are none in a plain diff.
    pub letters: Vec<PatchLetter>,
    pub files: Vec<PatchedFile>,
    /// Why it can't be applied to the files as they are now, if that is so.
    pub trouble: Option<String>,
}

impl From<patch::Patch> for PatchInfo {
    fn from(p: patch::Patch) -> Self {
        PatchInfo {
            letters: p.letters.into_iter().map(|l| PatchLetter { title: l.title, author: l.author }).collect(),
            files: p.files.into_iter().map(|f| PatchedFile { path: f.path, added: f.added, removed: f.removed, binary: f.binary }).collect(),
            trouble: p.trouble,
        }
    }
}

/// Where the repository stands.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct RepoState {
    /// The branch you're on, unless a bare commit is checked out.
    pub branch: Option<String>,
    /// The commit you're on, unless there is none yet.
    pub head: Option<String>,
    pub head_row: Option<u32>,
    pub branches: Vec<BranchInfo>,
    pub remote: Option<String>,
    /// All servers it knows.
    pub remotes: Vec<String>,
    /// The newest commits of this branch that no server has, newest first. These can be cleaned up.
    pub loose: Vec<String>,
    pub underway: Option<Underway>,
    /// Newest first.
    pub stashes: Vec<StashInfo>,
    /// How many tags there are.
    pub tags: u32,
    /// Old branches that aren't drawn.
    pub hidden: u32,
    pub commits: u32,
    /// Every commit is loaded.
    pub complete: bool,
    pub widest: u32,
    /// There are submodules.
    pub parts: bool,
    /// Big files are kept in LFS.
    pub big: bool,
    /// Only the newer part of the history is on this computer.
    pub shallow: bool,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct RefName {
    pub name: String,
    pub kind: RefKind,
    pub color: u32,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
pub enum SignKind {
    Pgp,
    Ssh,
    X509,
}
same_names!(signs::SignKind, SignKind, Pgp, Ssh, X509);

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
pub enum SignState {
    /// It fits the commit, and you trust the key.
    Good,
    /// It fits the commit, but nobody told git whose key that is.
    Untrusted,
    /// It fits the commit, but the signature or its key has run out.
    Expired,
    /// Whoever owns the key has taken it back.
    Revoked,
    /// The commit isn't what was signed.
    Bad,
    /// Git can't tell, mostly because the key isn't on this computer.
    Unknown,
}
same_names!(signs::SignState, SignState, Good, Untrusted, Expired, Revoked, Bad, Unknown);

/// What came of checking the signature of a commit.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct SignInfo {
    pub id: String,
    pub state: SignState,
    pub signer: String,
    pub key: String,
}

impl From<signs::Sign> for SignInfo {
    fn from(s: signs::Sign) -> Self {
        SignInfo { id: s.id.to_string(), state: s.state.into(), signer: s.signer, key: s.key }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct CommitRow {
    pub id: String,
    /// The texts are read. Until then they are empty.
    pub known: bool,
    pub summary: String,
    pub author: String,
    pub email: String,
    pub time: i64,
    pub you: bool,
    /// It carries a signature of this kind. That doesn't say that it holds.
    pub signed: Option<SignKind>,
    pub parents: u32,
    pub lane: u32,
    pub color: u32,
    pub here: bool,
    /// The current branch contains it.
    pub mine: bool,
    pub refs: Vec<RefName>,
    /// Lines to the next row: lane here, lane there, colour and a flag for your own past, a byte each.
    pub links: Vec<u32>,
}

impl From<history::Row> for CommitRow {
    fn from(r: history::Row) -> Self {
        CommitRow {
            id: r.id.to_string(),
            known: r.known,
            summary: r.summary,
            author: r.author,
            email: r.email,
            time: r.time,
            you: r.you,
            signed: r.signed.map(Into::into),
            parents: r.parents,
            lane: r.lane.into(),
            color: r.color.into(),
            here: r.here,
            mine: r.mine,
            refs: r.marks.into_iter().map(|m| RefName { name: m.name, kind: m.kind.into(), color: m.color.into() }).collect(),
            links: r.links,
        }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct FileInfo {
    pub path: String,
    pub old_path: Option<String>,
    pub state: FileState,
    pub added: u32,
    pub removed: u32,
    pub binary: bool,
}

impl From<diff::FileSum> for FileInfo {
    fn from(f: diff::FileSum) -> Self {
        FileInfo { path: f.path, old_path: f.old_path, state: f.kind.into(), added: f.added, removed: f.removed, binary: f.binary }
    }
}

impl From<FileInfo> for diff::FileSum {
    fn from(f: FileInfo) -> Self {
        let kind = match f.state {
            FileState::New => diff::ChangeKind::New,
            FileState::Edited => diff::ChangeKind::Edited,
            FileState::Deleted => diff::ChangeKind::Deleted,
            FileState::Renamed => diff::ChangeKind::Renamed,
            FileState::Submodule => diff::ChangeKind::Submodule,
            FileState::Conflict => diff::ChangeKind::Conflict,
        };
        diff::FileSum { path: f.path, old_path: f.old_path, kind, added: f.added, removed: f.removed, binary: f.binary }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct CommitInfo {
    pub id: String,
    pub short: String,
    pub title: String,
    pub body: String,
    pub author: String,
    pub email: String,
    pub time: i64,
    pub you: bool,
    pub signed: Option<SignKind>,
    pub parents: Vec<String>,
    pub mine: bool,
    pub files: Vec<FileInfo>,
    /// What came before isn't on this computer, so nobody knows what it changed.
    pub cut: bool,
}

impl From<diff::Detail> for CommitInfo {
    fn from(d: diff::Detail) -> Self {
        CommitInfo {
            id: d.id.to_string(),
            short: d.short,
            title: d.title,
            body: d.body,
            author: d.author,
            email: d.email,
            time: d.time,
            you: d.you,
            signed: d.signed.map(Into::into),
            parents: d.parents.iter().map(|p| p.to_string()).collect(),
            mine: d.mine,
            files: d.files.into_iter().map(Into::into).collect(),
            cut: d.cut,
        }
    }
}

/// A commit that changed a file.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct FileStep {
    pub id: String,
    pub summary: String,
    pub author: String,
    pub you: bool,
    pub time: i64,
    pub state: FileState,
    /// What the file was called after it, and before when that was something else.
    pub path: String,
    pub old_path: Option<String>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct FileHistory {
    pub steps: Vec<FileStep>,
    /// There are older ones, too.
    pub more: bool,
}

/// A commit that changed some lines, and what it did to them.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct LineStep {
    pub step: FileStep,
    /// Nothing for a merge that mixed both sides.
    pub diff: Option<DiffInfo>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct LineHistory {
    pub steps: Vec<LineStep>,
    /// There are older ones, too.
    pub more: bool,
}

/// Where some lines of a file come from.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct LineOrigin {
    /// Nothing for lines that aren't committed yet.
    pub id: Option<String>,
    pub summary: String,
    pub author: String,
    pub you: bool,
    pub time: i64,
    /// What the file was called there.
    pub path: String,
    /// The version before it, and the file's name in that.
    pub before: Option<String>,
    pub before_path: String,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct BlameInfo {
    pub origins: Vec<LineOrigin>,
    pub lines: Vec<DiffLine>,
    /// For every line the number of its origin.
    pub from: Vec<u32>,
    /// Lines that aren't sent because the file is long.
    pub hidden: u32,
    /// The longest line, in characters.
    pub widest: u32,
    /// Shown in place of lines, for pictures and the like.
    pub note: Option<String>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct DiffLine {
    pub state: LineState,
    /// Line numbers before and after, 0 where there is none.
    pub old_no: u32,
    pub new_no: u32,
    pub text: String,
    /// Stretches of one colour, as `length << 3 | kind`.
    pub spans: Vec<u32>,
    /// The words that changed, as start and end by turns.
    pub marks: Vec<u32>,
    /// The number of the other version of this line, on the other side, or 0.
    pub mate: u32,
}

impl From<diff::Line> for DiffLine {
    fn from(l: diff::Line) -> Self {
        DiffLine { state: l.kind.into(), old_no: l.old_no, new_no: l.new_no, text: l.text, spans: l.spans, marks: l.marks, mate: l.mate }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct DiffInfo {
    pub path: String,
    pub old_path: Option<String>,
    pub state: FileState,
    pub lines: Vec<DiffLine>,
    /// Lines that weren't sent because there are so many.
    pub hidden: u32,
    pub widest: u32,
    /// Said in place of lines, for pictures and the like.
    pub note: Option<String>,
    /// The note is about pictures, which can be shown instead.
    pub picture: bool,
    /// Changes when the diff does.
    pub stamp: i64,
    /// What a submodule gained and lost, if that is known.
    pub moved: Option<PartMove>,
}

impl From<diff::FileDiff> for DiffInfo {
    fn from(d: diff::FileDiff) -> Self {
        DiffInfo {
            path: d.path,
            old_path: d.old_path,
            state: d.kind.into(),
            lines: d.lines.into_iter().map(Into::into).collect(),
            hidden: d.hidden,
            widest: d.widest,
            note: d.note,
            picture: d.picture,
            stamp: d.stamp as i64,
            moved: d.part.map(|m| {
                let list = |all: Vec<parts::Told>| all.into_iter().map(|t| PartCommit { id: t.id, title: t.title, author: t.author, time: t.time }).collect();
                PartMove { came: list(m.came), left: list(m.left), more: m.more }
            }),
        }
    }
}

/// A picture before and after a change, as the bytes of its file.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Pictures {
    pub old: Option<Vec<u8>>,
    pub new: Option<Vec<u8>>,
}

impl From<diff::Versions> for Pictures {
    fn from((old, new): diff::Versions) -> Self {
        Pictures { old, new }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct ChangeInfo {
    pub file: FileInfo,
    pub staged: bool,
    /// Changed lines that aren't staged while others in the file are, counted in the diff with this stamp.
    pub left_out: Vec<u32>,
    pub stamp: i64,
    /// A submodule that isn't as new as the one that belongs here.
    pub older: bool,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct ChangesInfo {
    pub changes: Vec<ChangeInfo>,
    pub clashes: Vec<String>,
}

impl From<status::Status> for ChangesInfo {
    fn from(s: status::Status) -> Self {
        let one = |c: status::Change| ChangeInfo { file: c.sum.into(), staged: c.staged, left_out: c.left_out, stamp: c.stamp as i64, older: c.older };
        ChangesInfo { changes: s.changes.into_iter().map(one).collect(), clashes: s.clashes }
    }
}

/// A file to commit, without the lines that are left out.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct TickedFile {
    pub path: String,
    pub left_out: Vec<u32>,
    pub stamp: i64,
}

impl From<TickedFile> for commit::Pick {
    fn from(t: TickedFile) -> Self {
        commit::Pick { path: t.path, left_out: t.left_out, stamp: t.stamp as u64 }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy)]
pub enum JoinKind {
    Nothing,
    Done,
    Clash,
}

/// How a command that adds commits went.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct JoinResult {
    pub kind: JoinKind,
    /// The commit you're on now.
    pub id: Option<String>,
    /// Give this to `undo` to take it back.
    pub undo: Option<u32>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct ClashPart {
    /// Someone has to decide here; `text` is empty then.
    pub spot: bool,
    pub text: Vec<DiffLine>,
    pub ours: Vec<DiffLine>,
    pub theirs: Vec<DiffLine>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct ClashFileInfo {
    pub path: String,
    pub kind: DecisionKind,
    pub spots: u32,
    pub parts: Vec<ClashPart>,
    pub stamp: i64,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct ClashInfo {
    pub underway: Option<Underway>,
    pub ours: String,
    pub theirs: String,
    pub files: Vec<ClashFileInfo>,
}

impl From<conflict::Clash> for ClashInfo {
    fn from(c: conflict::Clash) -> Self {
        let lines = |l: Vec<diff::Line>| l.into_iter().map(Into::into).collect::<Vec<DiffLine>>();
        let part = |[text, ours, theirs]: [Vec<diff::Line>; 3]| ClashPart { spot: text.is_empty(), text: lines(text), ours: lines(ours), theirs: lines(theirs) };
        let file = |f: conflict::ClashFile| ClashFileInfo { kind: f.kind.into(), spots: f.spots() as u32, stamp: f.stamp() as i64, parts: f.shown().into_iter().map(part).collect(), path: f.path };
        ClashInfo { underway: c.doing.map(Into::into), ours: c.ours, theirs: c.theirs, files: c.files.into_iter().map(file).collect() }
    }
}

/// A git command that ran.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct GitCommand {
    /// As you would type it.
    pub text: String,
    /// It may have changed something, here or on a server.
    pub changes: bool,
    /// When it began, in seconds.
    pub time: i64,
    /// In milliseconds, or nothing while it is running.
    pub took: Option<i64>,
    pub code: i32,
    /// What it said when it went wrong.
    pub said: String,
}

/// The decisions for one file.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Decided {
    pub path: String,
    pub sides: Vec<Side>,
    /// What you wrote yourself, in the order of the file. It counts more than the side.
    pub written: Vec<Written>,
    pub stamp: i64,
}

impl From<Decided> for conflict::Choice {
    fn from(d: Decided) -> Self {
        conflict::Choice { path: d.path, takes: d.sides.into_iter().map(Into::into).collect(), edits: d.written.into_iter().map(Into::into).collect(), stamp: d.stamp as u64 }
    }
}

/// Lines you wrote in the place of others.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Written {
    /// The number of the part of the file.
    pub piece: u32,
    /// Which of its lines they replace. A place with a decision is always replaced as a whole.
    pub from: u32,
    pub to: u32,
    pub lines: Vec<String>,
}

impl From<Written> for conflict::Edit {
    fn from(w: Written) -> Self {
        conflict::Edit { piece: w.piece as usize, from: w.from as usize, to: w.to as usize, lines: w.lines }
    }
}

/// The lines of a part as they are in the file, with their tabs.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct PlainPart {
    pub text: Vec<String>,
    pub ours: Vec<String>,
    pub theirs: Vec<String>,
}

/// The commit behind one side of a decision.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct WhoSaid {
    pub summary: String,
    pub who: String,
    pub you: bool,
    pub time: i64,
}

/// A commit that only the server has.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct LostCommit {
    pub summary: String,
    pub who: String,
    pub you: bool,
}

/// What the server would lose if your branch took the place of the one there.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct LostInfo {
    pub tip: String,
    pub count: u32,
    /// The newest few of them.
    pub some: Vec<LostCommit>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct PeekRow {
    pub lane: u32,
    pub color: u32,
    pub links: Vec<u32>,
}

/// What the list of repositories says about one of them.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct RepoPeek {
    pub name: String,
    pub branch: Option<String>,
    pub time: Option<i64>,
    pub ahead: u32,
    pub behind: u32,
    pub changes: u32,
    pub underway: Option<Underway>,
    pub rows: Vec<PeekRow>,
}

#[frb(ignore)]
impl From<library::Peek> for RepoPeek {
    fn from(p: library::Peek) -> Self {
        RepoPeek {
            name: p.name,
            branch: p.branch,
            time: p.time,
            ahead: p.ahead,
            behind: p.behind,
            changes: p.changes,
            underway: p.doing.map(Into::into),
            rows: p.rows.into_iter().map(|(lane, color, links)| PeekRow { lane: lane.into(), color: color.into(), links }).collect(),
        }
    }
}

impl FileStep {
    pub(crate) fn of(s: files::Step, you: bool) -> Self {
        FileStep { id: s.id.to_string(), summary: s.summary, author: s.author, you, time: s.time, state: s.kind.into(), path: s.path, old_path: s.old_path }
    }
}

impl LineOrigin {
    pub(crate) fn of(o: files::Origin, you: bool) -> Self {
        let (before, before_path) = o.before.map(|(id, path)| (id.to_string(), path)).unzip();
        LineOrigin {
            you: you || o.id.is_none(),
            id: o.id.map(|id| id.to_string()),
            summary: o.summary,
            author: o.author,
            time: o.time,
            path: o.path,
            before,
            before_path: before_path.unwrap_or_default(),
        }
    }
}

/// A folder of the repository, with a branch of its own.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TreeInfo {
    /// What git calls it. On a server, that is the folder there.
    pub path: String,
    /// The same as it can be opened here, unless there is no way to it.
    pub near: Option<String>,
    pub branch: Option<String>,
    pub id: Option<String>,
    /// The folder the others came from.
    pub main: bool,
    pub here: bool,
    pub locked: bool,
    /// The folder isn't there any more.
    pub gone: bool,
}

impl From<crate::git::trees::Tree> for TreeInfo {
    fn from(t: crate::git::trees::Tree) -> Self {
        TreeInfo { near: Some(t.path.clone()), path: t.path, branch: t.branch, id: t.id.map(|id| id.to_string()), main: t.main, here: t.here, locked: t.locked.is_some(), gone: t.gone }
    }
}

/// What someone did in another folder of the repository that isn't here yet.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TreeWork {
    pub tree: TreeInfo,
    /// Files that aren't committed.
    pub changed: u32,
    /// Commits that the branch here lacks.
    pub commits: u32,
    pub time: i64,
    /// All of it is here as well, committed or not.
    pub same: bool,
}

/// What was copied from another folder.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct BroughtInfo {
    pub files: u32,
    /// Give this to `undo` to take it back.
    pub undo: u32,
}

/// A request to Claude Code, and when it was.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TurnInfo {
    pub id: String,
    /// The beginning of what you wrote.
    pub text: String,
    /// It went on by itself with that.
    pub again: bool,
    /// In seconds.
    pub asked: i64,
    /// Nothing while it is at work, or when it was stopped.
    pub done: Option<i64>,
    /// How many files it changed, once it is done.
    pub files: u32,
    /// Another session worked here at the same time.
    pub beside: bool,
    /// It ended on another branch than it began.
    pub switched: bool,
}

/// What a request did to the files, and whether that can be taken back.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct TurnView {
    /// The files before and after it, for `files_between` and its like.
    pub from: String,
    pub to: String,
    pub files: Vec<FileInfo>,
    /// Nothing of it is left.
    pub nothing: bool,
    /// Files that were changed again at the same places, so it can't be taken back.
    pub clash: Vec<String>,
    /// It moved submodules, which would stay as they are.
    pub parts: bool,
}

/// Everything a folder has that the branch here lacks, committed or not.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct TreeReview {
    /// The commit it is compared with.
    pub since: Option<String>,
    /// The newest of the commits that only it has, and how many there are.
    pub commits: Vec<BareCommit>,
    pub count: u32,
    pub files: Vec<FileInfo>,
    /// How many of them aren't committed, at least in part.
    pub open: u32,
    /// How many of them are different here.
    pub missing: u32,
}

/// What goes when a folder goes.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TreeStake {
    pub changed: Vec<String>,
    /// Commits that are on no branch.
    pub loose: u32,
    /// A merge or similar isn't finished.
    pub doing: bool,
    /// Submodules were downloaded there.
    pub nested: bool,
}

/// A commit in a submodule.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PartCommit {
    pub id: String,
    pub title: String,
    pub author: String,
    pub time: i64,
}

/// What a submodule gained and lost when it went from one commit to another.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PartMove {
    pub came: Vec<PartCommit>,
    pub left: Vec<PartCommit>,
    /// Those that aren't listed.
    pub more: u32,
}

/// Another repository inside this one.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PartInfo {
    pub path: String,
    pub url: String,
    /// The commit that belongs here.
    pub wanted: Option<String>,
    /// The commit that is here. Nothing, when it wasn't downloaded.
    pub at: Option<String>,
    pub branch: Option<String>,
    /// The commit that belongs here was downloaded.
    pub known: bool,
    /// Commits that are here but don't belong here, and the other way round.
    pub ahead: u32,
    pub behind: u32,
    /// Commits that are on no branch.
    pub loose: u32,
    /// Files in it were changed.
    pub changed: bool,
}

/// A branch that was made in a submodule so that commits don't get lost.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeptPart {
    pub path: String,
    pub branch: String,
}

/// A big file that is kept in LFS.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct BigFile {
    pub path: String,
    pub size: i64,
    /// The file is in its folder, and not only what points to it.
    pub here: bool,
}

/// Files that go into LFS, such as `*.psd`.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct BigKind {
    pub pattern: String,
    /// Whoever wants to change such a file should lock it first.
    pub lockable: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct BigInfo {
    /// Git LFS is there, where git runs.
    pub installed: bool,
    pub files: Vec<BigFile>,
    pub kinds: Vec<BigKind>,
}

/// Old versions that can be deleted here, because a server has them.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct BigOld {
    pub count: u32,
    pub size: String,
}

/// A file that someone has locked on the server.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct BigLock {
    pub path: String,
    pub owner: String,
    pub id: String,
    pub yours: bool,
}

/// What this repository has to say about messages before you write one.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct MessageStart {
    /// What every message begins with, or nothing.
    pub template: String,
    /// What the template says about writing one, which isn't part of the message.
    pub guide: String,
    /// Commits are checked by a program of the repository.
    pub checks: bool,
}

/// The commits you are after. All of it has to be so.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Sought {
    /// In the message, the author or the start of the hash.
    pub words: Vec<String>,
    /// In the name or the email of who wrote it. `you` is you.
    pub author: String,
    /// From this second on.
    pub since: Option<i64>,
    /// Before this second.
    pub until: Option<i64>,
    /// In the path of a file it changed. A star stands for anything.
    pub file: String,
}

impl From<Sought> for history::Sought {
    fn from(s: Sought) -> Self {
        history::Sought { words: s.words, author: s.author, since: s.since, until: s.until, file: s.file }
    }
}

/// Someone who writes commits.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Person {
    pub name: String,
    pub email: String,
}

/// What to ignore, seen from one file: only that, all with the same ending, or its whole folder.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum IgnoreScope {
    File,
    Ending,
    Folder,
}

impl From<IgnoreScope> for ignore::Scope {
    fn from(x: IgnoreScope) -> Self {
        match x {
            IgnoreScope::File => ignore::Scope::File,
            IgnoreScope::Ending => ignore::Scope::Ending,
            IgnoreScope::Folder => ignore::Scope::Folder,
        }
    }
}

//! Everything a session can be asked over a connection.

use super::link::Far;
use super::serve::Desk;
use super::wire::{pack, unpack};
use crate::api::session::Look;
use crate::api::types::*;
use crate::git::Fault;

/// Makes both ends of each call, so that they can't differ: the one that asks and the one that answers. The second list
/// is about a look the app has, which goes by its number.
macro_rules! calls {
    ({ $($name:ident($($arg:ident: $of:ty),*) -> $out:ty;)* } { $($about:ident($($with:ident: $kind:ty),*) -> $gives:ty;)* }) => {
        impl Far {
            $(pub fn $name(&self, $($arg: $of),*) -> Result<$out, Problem> {
                self.call(stringify!($name), &($($arg,)*))
            })*
            $(pub fn $about(&self, look: &Look, $($with: $kind),*) -> Result<$gives, Problem> {
                self.call(stringify!($about), &(look.number(), ($($with,)*)))
            })*
        }

        pub fn answer(desk: &Desk, what: &str, args: &[u8]) -> Result<Vec<u8>, Problem> {
            match what {
                $(stringify!($name) => {
                    let ($($arg,)*): ($($of,)*) = unpack(args)?;
                    let out: $out = desk.session.$name($($arg),*)?;
                    pack(&out)
                })*
                $(stringify!($about) => {
                    let (look, ($($with,)*)): (u32, ($($kind,)*)) = unpack(args)?;
                    let out: $gives = desk.session.$about(&*desk.look(look)?, $($with),*)?;
                    pack(&out)
                })*
                _ => Err(Fault::other("The server doesn't know how to do that.").detail(what).into()),
            }
        }
    };
}

calls! {
    {
        here() -> (Option<String>, Option<String>);
        check_signatures(ids: Vec<String>) -> Vec<SignInfo>;
        commit_diff(id: String, path: String, all: bool, loose: bool) -> DiffInfo;
        commit_pictures(id: String, path: String) -> Pictures;
        find_files(text: String, most: u32) -> Vec<String>;
        folder_at(id: String, path: String) -> Vec<FolderItem>;
        find_files_at(id: String, text: String, most: u32) -> Vec<String>;
        file_at(id: String, path: String, all: bool) -> DiffInfo;
        picture_at(id: String, path: String) -> Pictures;
        copy_at(id: String, path: String) -> (Vec<u8>, bool);
        changes() -> ChangesInfo;
        change_diff(file: FileInfo, all: bool, loose: bool) -> DiffInfo;
        change_pictures(file: FileInfo) -> Pictures;
        commit(files: Vec<TickedFile>, message: String, skip: bool) -> JoinResult;
        message_start() -> MessageStart;
        your_messages() -> Vec<String>;
        message_of(id: String) -> String;
        amend(last: String, files: Vec<TickedFile>, message: String, skip: bool) -> JoinResult;
        switch_branch(name: String, remote_only: bool, stash_first: bool) -> u32;
        new_branch(name: String, at: Option<String>) -> u32;
        delete_branch(name: String) -> u32;
        delete_branches(doomed: Vec<DoomedBranch>) -> DeletedInfo;
        rename_branch(name: String, to: String) -> u32;
        hide_branches(names: Vec<String>, away: bool) -> ();
        pull_branch(name: String) -> Option<u32>;
        push_branch(name: String) -> String;
        peek_request(from: String, theirs: String, into: String, base: String) -> Ends;
        take_request(from: String, theirs: String, name: String) -> TakenInfo;
        rebase(name: String, remote_only: bool, stash_first: bool) -> JoinResult;
        span(id: String) -> SpanInfo;
        move_branch(head: String, to: String, keep: bool, stash_first: bool) -> MovedInfo;
        files_between(from: String, to: String) -> Vec<FileInfo>;
        diff_between(from: String, to: String, path: String, all: bool, loose: bool) -> DiffInfo;
        pictures_between(from: String, to: String, path: String) -> Pictures;
        start_hunt(works: String, broken: String, stash_first: bool) -> ();
        mark_hunt(id: String, mark: HuntMark, stash_first: bool) -> ();
        back_hunt() -> ();
        stop_hunt(stash_first: bool) -> ();
        parts() -> Vec<PartInfo>;
        update_parts(paths: Vec<String>) -> Vec<KeptPart>;
        big() -> BigInfo;
        big_missing() -> Vec<BigFile>;
        track_big(pattern: String) -> ();
        untrack_big(pattern: String) -> ();
        download_big(paths: Vec<String>) -> ();
        bring_big(rev: String) -> ();
        old_big() -> BigOld;
        clear_big() -> ();
        big_locks() -> Vec<BigLock>;
        lock_big(path: String) -> ();
        unlock_big(id: String, force: bool) -> ();
        trees() -> Vec<TreeInfo>;
        busy_trees() -> Vec<TreeWork>;
        bring_tree(path: String) -> BroughtInfo;
        tree_diff(path: String, since: Option<String>, file: FileInfo, all: bool, loose: bool) -> DiffInfo;
        tree_pictures(path: String, since: Option<String>, file: FileInfo) -> Pictures;
        tree_stake(path: String) -> TreeStake;
        add_tree(branch: String, remote_only: bool, fresh: bool, path: String) -> String;
        remove_tree(path: String, stash: bool, lose: bool) -> bool;
        restore_stash(id: String) -> ();
        tidy(head: String, steps: Vec<TidyStep>, stash_first: bool) -> JoinResult;
        split_commit(head: String, id: String, keep: Vec<TickedFile>, message: String, rest: Option<String>) -> JoinResult;
        amend_older(head: String, id: String, files: Vec<TickedFile>, message: String) -> JoinResult;
        patch_of(ids: Vec<String>, files: Vec<TickedFile>) -> Vec<u8>;
        look_at_patch(bytes: Vec<u8>) -> PatchInfo;
        use_patch(bytes: Vec<u8>, commits: bool, stash_first: bool) -> JoinResult;
        stash_some(files: Vec<TickedFile>, message: String) -> u32;
        add_part(url: String, path: String) -> u32;
        remove_part(path: String) -> u32;
        merge(name: String, remote_only: bool, apart: bool) -> JoinResult;
        squash_words(name: String, remote_only: bool) -> Vec<String>;
        squash(name: String, remote_only: bool, message: String) -> JoinResult;
        cherry_pick(ids: Vec<String>) -> JoinResult;
        revert(ids: Vec<String>, some_merge: bool) -> JoinResult;
        people() -> Vec<Person>;
        ignore(path: String, scope: IgnoreScope, only_here: bool) -> u32;
        tags() -> Vec<TagInfo>;
        new_tag(name: String, commit: String, message: String) -> u32;
        delete_tag(name: String, id: String, server: Option<String>) -> DeletedInfo;
        server_tags(server: String) -> Vec<ServerTag>;
        push_tags(server: String, names: Vec<String>) -> ();
        fetch_tags(server: String) -> ();
        remotes() -> Vec<RemoteInfo>;
        add_remote(name: String, url: String) -> u32;
        edit_remote(name: String, to: String, url: String, push_url: String) -> u32;
        remove_remote(name: String) -> u32;
        fetch_remote(name: String) -> ();
        prune_remote(name: String) -> DeletedInfo;
        push_to(remote: String) -> String;
        stash(message: String) -> Option<u32>;
        stash_files(id: String) -> Vec<FileInfo>;
        stash_counts(ids: Vec<String>) -> Vec<u32>;
        stash_diff(id: String, path: String, all: bool, loose: bool) -> DiffInfo;
        stash_pictures(id: String, path: String) -> Pictures;
        unstash(id: String, keep: bool) -> Option<u32>;
        delete_stashes(ids: Vec<String>) -> u32;
        stash_branch(id: String, name: String) -> ();
        discard(files: Vec<FileInfo>) -> Option<u32>;
        discard_lines(file: FileInfo, lines: Vec<u32>, stamp: i64) -> u32;
        undo(step: u32) -> ();
        fetch() -> ();
        older(more: u32) -> ();
        fetch_quietly() -> ();
        pull() -> JoinResult;
        push() -> String;
        push_over(tip: String) -> String;
        clash() -> ClashInfo;
        plain_parts(path: String, stamp: i64) -> Vec<PlainPart>;
        sides(path: String) -> (Vec<u8>, Vec<u8>, Vec<u8>);
        restart_file(path: String) -> ();
        commands(changes_only: bool, most: u32) -> Vec<GitCommand>;
        finish(decided: Vec<Decided>) -> JoinResult;
        cancel() -> ();
    }
    {
        commit_info(id: String) -> CommitInfo;
        file_history(path: String, from: Option<String>, most: u32) -> FileHistory;
        line_history(path: String, from: Option<String>, first: u32, last: u32, most: u32) -> LineHistory;
        blame(path: String, at: Option<String>, all: bool) -> BlameInfo;
        search_code(ids: Vec<String>, text: String, exact: bool) -> Vec<CodeFind>;
        compare(left: String, right: String) -> Meeting;
        tree_review(path: String) -> TreeReview;
        gone(deep: bool) -> Vec<GoneLine>;
        been(branch: Option<String>, most: u32) -> BeenInfo;
        hunt() -> Option<HuntInfo>;
        loose_commits() -> Vec<LooseCommit>;
        lost() -> LostInfo;
        who_said(path: String, spot: u32, theirs: bool) -> Option<WhoSaid>;
    }
}

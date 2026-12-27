//! Signatures on commits: who made them, and whether they hold. Git does the checking, with the keys it knows.

use gix::bstr::ByteSlice;
use gix::ObjectId;

use super::cli::{self, look};
use super::repo::Repo;
use super::Outcome;

/// What a signature was made with.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum SignKind {
    Pgp,
    Ssh,
    X509,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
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

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Sign {
    pub id: ObjectId,
    pub state: SignState,
    pub signer: String,
    pub key: String,
}

/// Whether a commit carries a signature, and of which kind. This doesn't check it.
pub fn kind(commit: &gix::Commit<'_>) -> Option<SignKind> {
    let commit = commit.decode().ok()?;
    let text = commit.extra_headers().pgp_signature()?;
    Some(if text.contains_str("BEGIN SSH SIGNATURE") {
        SignKind::Ssh
    } else if text.contains_str("BEGIN SIGNED MESSAGE") {
        SignKind::X509
    } else {
        SignKind::Pgp
    })
}

/// Checks the signatures of some commits. Each one takes a program of its own, so this is slow.
pub fn check(repo: &Repo, ids: &[ObjectId]) -> Outcome<Vec<Sign>> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    let list: String = ids.iter().map(|id| format!("{id}\n")).collect();
    let mut c = look(&repo.root);
    c.args(["log", "--no-walk=unsorted", "--stdin", "--no-show-signature", "--no-color", "--format=%H%x00%G?%x00%GS%x00%GF%x00%GK"]);
    let ran = cli::done(&mut c, Some(list.as_bytes()))?;
    let read = |line: &[u8]| {
        let parts: Vec<String> = line.split(|b| *b == 0).map(|p| p.to_str_lossy().trim().to_string()).collect();
        let [id, state, signer, print, key] = parts.try_into().ok()?;
        let state = match state.as_str() {
            "G" => SignState::Good,
            "U" => SignState::Untrusted,
            "X" | "Y" => SignState::Expired,
            "R" => SignState::Revoked,
            "B" => SignState::Bad,
            // also N: that's what git says of an SSH signature when it has no list of people
            _ => SignState::Unknown,
        };
        Some(Sign { id: ObjectId::from_hex(id.as_bytes()).ok()?, state, signer, key: if print.is_empty() { key } else { print } })
    };
    Ok(ran.out.lines().filter_map(read).collect())
}

//! What the app and the program on the server say to each other: a length in four bytes, then the message.

use std::io::{self, Read, Write};

use serde::{de::DeserializeOwned, Deserialize, Serialize};

use crate::api::types::{Problem, RepoState};
use crate::git::history::Words;
use crate::git::Fault;

/// No message is longer than this.
const MOST: u32 = 1 << 30;

/// From the app.
#[derive(Serialize, Deserialize)]
pub enum Say {
    /// Session 0 is the server itself.
    Ask {
        ticket: u32,
        session: u32,
        what: String,
        args: Vec<u8>,
    },
    Nudge {
        session: u32,
        how: Nudge,
    },
    /// Who commits.
    Lend {
        name: String,
        email: String,
    },
    SignIn {
        server: String,
        user: String,
        password: String,
        keep: bool,
    },
    /// Still here.
    Ping,
}

/// Something that needs no answer and can't wait for its turn.
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub enum Nudge {
    Stop,
    StopReading,
    StopQuiet,
    /// Nobody needs this look any more.
    Forget(u32),
    Close,
}

/// From the server.
#[derive(Serialize, Deserialize)]
pub enum Reply {
    /// The first one, with the [`version`].
    Hello(u64),
    Answer {
        ticket: u32,
        result: Result<Vec<u8>, Problem>,
    },
    /// How far a session's fetch, pull or push is, in thousandths.
    Progress {
        session: u32,
        done: u32,
    },
}

/// What came of opening a repository.
#[derive(Serialize, Deserialize)]
pub struct Opened {
    pub session: u32,
    /// How many folders up from the one that was asked for it begins.
    pub up: u32,
}

/// A look at branches and history, as changes to one the app has already.
#[derive(Serialize, Deserialize)]
pub struct LookPack {
    pub number: u32,
    pub base: Option<u32>,
    pub state: RepoState,
    pub history: Vec<Patch>,
    /// Texts the app doesn't know yet.
    pub words: Vec<([u8; 20], Words)>,
}

/// Turns one row of bytes into another that begins and ends the same.
#[derive(Debug, Serialize, Deserialize)]
pub struct Patch {
    head: u64,
    tail: u64,
    middle: Vec<u8>,
}

impl Patch {
    pub fn between(old: &[u8], new: &[u8]) -> Patch {
        let head = old.iter().zip(new).take_while(|(a, b)| a == b).count();
        let tail = old[head..].iter().rev().zip(new[head..].iter().rev()).take_while(|(a, b)| a == b).count();
        Patch { head: head as u64, tail: tail as u64, middle: new[head..new.len() - tail].to_vec() }
    }

    pub fn on(&self, old: &[u8]) -> Option<Vec<u8>> {
        let (head, tail) = (usize::try_from(self.head).ok()?, usize::try_from(self.tail).ok()?);
        let end = old.len().checked_sub(tail).filter(|end| head <= *end)?;
        Some([&old[..head], &self.middle, &old[end..]].concat())
    }
}

/// Differs between programs that wouldn't understand each other.
pub fn version() -> u64 {
    let sources = [include_str!("wire.rs"), include_str!("calls.rs"), include_str!("../api/types.rs"), include_str!("../git/history.rs"), include_str!("../git/graph.rs")];
    sources.iter().flat_map(|s| s.bytes()).fold(0xcbf2_9ce4_8422_2325, |h, b| (h ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3))
}

pub fn pack<T: Serialize>(what: &T) -> Result<Vec<u8>, Problem> {
    postcard::to_stdvec(what).map_err(|e| Fault::other("That can't be sent to the server.").detail(e.to_string()).into())
}

pub fn unpack<T: DeserializeOwned>(bytes: &[u8]) -> Result<T, Problem> {
    postcard::from_bytes(bytes).map_err(|e| Fault::other("The server gave an answer that makes no sense.").detail(e.to_string()).into())
}

pub fn send<T: Serialize>(to: &mut impl Write, what: &T) -> io::Result<()> {
    let bytes = postcard::to_stdvec(what).map_err(io::Error::other)?;
    let len = u32::try_from(bytes.len()).ok().filter(|n| *n <= MOST).ok_or_else(|| io::Error::other("too long"))?;
    to.write_all(&len.to_le_bytes())?;
    to.write_all(&bytes)?;
    to.flush()
}

pub fn receive<T: DeserializeOwned>(from: &mut impl Read) -> io::Result<T> {
    let mut len = [0; 4];
    from.read_exact(&mut len)?;
    let len = u32::from_le_bytes(len);
    if len > MOST {
        return Err(io::Error::other("too long"));
    }
    // read as it comes, so that a wrong length doesn't take memory for nothing
    let mut bytes = Vec::new();
    from.take(len.into()).read_to_end(&mut bytes)?;
    if bytes.len() < len as usize {
        return Err(io::ErrorKind::UnexpectedEof.into());
    }
    postcard::from_bytes(&bytes).map_err(io::Error::other)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sends_only_what_changed() {
        let old: Vec<u8> = (0..200).collect();
        let new = [&old[..50], b"new", &old[60..]].concat();
        let p = Patch::between(&old, &new);
        assert!(p.middle.len() < 12);
        assert_eq!(p.on(&old).unwrap(), new);
        for (a, b) in [("", ""), ("", "x"), ("x", ""), ("aaa", "aa"), ("aa", "aaa"), ("abab", "ab")] {
            assert_eq!(Patch::between(a.as_bytes(), b.as_bytes()).on(a.as_bytes()).unwrap(), b.as_bytes(), "{a} to {b}");
        }
        assert!(p.on(b"short").is_none());
    }

    #[test]
    fn stops_at_the_end_of_a_message() {
        let mut bytes = Vec::new();
        send(&mut bytes, &Say::Ping).unwrap();
        send(&mut bytes, &Say::Lend { name: "a".into(), email: "b".into() }).unwrap();
        let mut from = &bytes[..];
        assert!(matches!(receive(&mut from).unwrap(), Say::Ping));
        assert!(matches!(receive(&mut from).unwrap(), Say::Lend { .. }));
        assert!(receive::<Say>(&mut from).is_err());
        assert!(receive::<Say>(&mut &[255u8; 8][..]).is_err());
    }
}

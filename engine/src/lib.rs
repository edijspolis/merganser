//! The part of Merganser that knows git.
//!
//! `git` reads repositories with gix and changes them with the installed git program, so hooks,
//! signing and credentials behave exactly as they do in a terminal. `api` is what the app sees. `far` lets all
//! of it run on a server.

pub mod api;
pub mod far;
mod frb_generated;
pub mod git;

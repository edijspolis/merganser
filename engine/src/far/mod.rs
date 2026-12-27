//! Repositories on another computer.
//!
//! A folder that is mounted over ssh makes every small file a journey, and git reads thousands. So the engine itself runs
//! over there, as a small program that the app starts through the installed ssh, and only questions and answers travel.
//!
//! [`calls`] lists what can be asked, [`link`] is the app's end and [`serve`] the other one, [`wire`] is what they say to
//! each other, and [`mount`] finds out which folders this is about.

pub mod calls;
pub mod link;
pub mod mount;
pub mod serve;
pub mod wire;

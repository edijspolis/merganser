//! Usernames and passwords for servers that want them.
//!
//! Git does the talking and asks its credential helpers first, as always. Only when that isn't enough, the app asks
//! the person and leaves the answer here, in memory. Git gets it through a helper that exists for one command and one
//! server, so no other server ever sees it, and it is never written to a file or a command line.

use std::path::Path;
use std::process::Command;
use std::sync::{Mutex, MutexGuard};

use super::cli::{self, git, Ran, Stop};
use super::{Fault, FaultKind, Outcome};

/// A server that wants to know who you are.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ask {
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

struct Key {
    server: String,
    user: String,
    password: String,
    /// To be handed to git's own store once it has worked.
    keep: bool,
}

static KEYS: Mutex<Vec<Key>> = Mutex::new(Vec::new());

fn keys() -> MutexGuard<'static, Vec<Key>> {
    KEYS.lock().unwrap_or_else(|e| e.into_inner())
}

/// Uses this name and password for a server until the app closes. `keep` lets git remember them for longer.
pub fn sign_in(server: &str, user: &str, password: &str, keep: bool) -> Outcome<()> {
    check(server, user, password)?;
    let mut keys = keys();
    keys.retain(|k| k.server != server);
    keys.push(Key { server: server.into(), user: user.into(), password: password.into(), keep });
    Ok(())
}

/// Forgets who you are on a server.
pub fn sign_out(server: &str) {
    keys().retain(|k| k.server != server);
}

/// Whether git can be told these.
pub fn check(server: &str, user: &str, password: &str) -> Outcome<()> {
    let known = address(server).filter(|(s, _)| s == server).is_some();
    if !known || [user, password].iter().any(|t| t.contains(['\n', '\r', '\0'])) {
        return Err(Fault::other("Git can't use that username and password."));
    }
    Ok(())
}

/// Runs a git command that talks to servers.
pub fn talk(dir: &Path, args: &[&str], stop: &Stop, step: impl FnMut(&str)) -> Outcome<Ran> {
    talk_by(git(dir), dir, args, stop, step)
}

/// The same when nobody asked for it. Nothing git starts for this may open a window to ask something.
/// `ssh` is the command this repository uses for ssh, if it isn't the usual one.
pub fn talk_quietly(dir: &Path, args: &[&str], ssh: Option<String>, stop: &Stop) -> Outcome<Ran> {
    let mut c = git(dir);
    c.env("GIT_ASKPASS", "").env("SSH_ASKPASS_REQUIRE", "never").env("GCM_INTERACTIVE", "never");
    if let Some(ssh) = quiet_ssh(std::env::var("GIT_SSH_COMMAND").ok().or(ssh), std::env::var_os("GIT_SSH").is_some()) {
        c.env("GIT_SSH_COMMAND", ssh);
    }
    talk_by(c, dir, args, stop, |_| {})
}

/// Has ssh give up instead of asking or waiting. Other programs don't know these options, so they stay as they are.
fn quiet_ssh(command: Option<String>, other: bool) -> Option<String> {
    let command = match command {
        None if other => return None,
        c => c.unwrap_or_else(|| "ssh".into()),
    };
    let program = command.split_whitespace().next()?.rsplit(['/', '\\']).next()?;
    matches!(program, "ssh" | "ssh.exe").then(|| format!("{command} -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=10"))
}

fn talk_by(mut c: Command, dir: &Path, args: &[&str], stop: &Stop, step: impl FnMut(&str)) -> Outcome<Ran> {
    let lent = lend(&mut c);
    let aloud = args.first() == Some(&"lfs");
    if aloud {
        c.env("GIT_LFS_FORCE_PROGRESS", "1").env("GIT_LITERAL_PATHSPECS", "0");
    }
    match if aloud { cli::watched_aloud(c.args(args), stop, step) } else { cli::watched(c.args(args), stop, step) } {
        Ok(ran) => {
            keep(dir, &lent);
            Ok(ran)
        }
        Err(mut fault) => {
            // git-lfs doesn't say which server turned it away, which is clear only when there is just one
            if fault.ask.is_none() && fault.detail.contains("too many authentication attempts") {
                fault.kind = FaultKind::SignIn;
                if let [server] = lent.as_slice() {
                    fault.ask = Some(Ask { server: server.clone(), user: String::new(), wrong: true, denied: false, can_keep: false });
                }
            }
            if let Some(ask) = &mut fault.ask {
                if ask.wrong {
                    keys().retain(|k| k.server != ask.server);
                }
                ask.can_keep = can_keep(dir, &ask.server);
            }
            Err(fault)
        }
    }
}

/// Gives a command the names and passwords we have, each for its own server only.
fn lend(c: &mut Command) -> Vec<String> {
    let keys = keys();
    for (i, k) in keys.iter().enumerate() {
        let (user, password) = (format!("MERGANSER_USER_{i}"), format!("MERGANSER_PASSWORD_{i}"));
        // the empty one keeps older passwords in git's store from being tried first
        c.arg("-c").arg(format!("credential.{}.helper=", k.server));
        c.arg("-c").arg(format!(
            "credential.{}.helper=!f() {{ if test \"$1\" = get; then printf 'username=%s\\npassword=%s\\n' \"${user}\" \"${password}\"; fi; }}; f",
            k.server
        ));
        c.env(user, &k.user).env(password, &k.password);
    }
    keys.iter().map(|k| k.server.clone()).collect()
}

/// Hands what has worked to git's own store, if you wanted that.
fn keep(dir: &Path, lent: &[String]) {
    let mut ready = Vec::new();
    for k in keys().iter_mut().filter(|k| k.keep && lent.contains(&k.server)) {
        k.keep = false;
        let (scheme, host) = k.server.split_once("://").unwrap_or_default();
        ready.push(format!("protocol={scheme}\nhost={host}\nusername={}\npassword={}\n\n", k.user, k.password));
    }
    for text in ready {
        // if it can't be kept, we still know it until the app closes
        let _ = cli::run(git(dir).args(["credential", "approve"]), Some(text.as_bytes()));
    }
}

fn can_keep(dir: &Path, server: &str) -> bool {
    cli::run(git(dir).args(["config", "--get-urlmatch", "credential.helper", server]), None).is_ok_and(|r| r.ok() && !r.text().is_empty())
}

/// Finds the server that turned us away in what git printed.
pub fn asked(printed: &str) -> Option<Ask> {
    // what the server itself says starts with "remote: ", and isn't to be trusted with this
    printed.lines().filter_map(|l| l.strip_prefix("fatal: ")).find_map(|line| {
        let wrong = line.starts_with("Authentication failed for '");
        let denied = line.starts_with("unable to access '") && line.ends_with("returned error: 403");
        if !wrong && !denied && !line.starts_with("could not read Username for '") && !line.starts_with("could not read Password for '") {
            return None;
        }
        let (server, user) = address(line.split('\'').nth(1)?)?;
        Some(Ask { server, user, wrong, denied, can_keep: false })
    })
}

/// Splits a web address into its server and the username in it.
fn address(url: &str) -> Option<(String, String)> {
    let (scheme, rest) = url.split_once("://")?;
    let place = rest.split(['/', '?', '#']).next()?;
    let (who, host) = place.rsplit_once('@').unwrap_or(("", place));
    let good = matches!(scheme, "http" | "https") && !host.is_empty() && host.chars().all(|c| c.is_ascii_alphanumeric() || ".-_:[]".contains(c));
    good.then(|| (format!("{scheme}://{}", host.to_ascii_lowercase()), plain(who.split(':').next().unwrap_or(""))))
}

/// `me%40example.com` → `me@example.com`
fn plain(text: &str) -> String {
    let (bytes, mut out, mut i) = (text.as_bytes(), Vec::new(), 0);
    while i < bytes.len() {
        let code = (bytes[i] == b'%').then(|| text.get(i + 1..i + 3)).flatten().and_then(|h| u8::from_str_radix(h, 16).ok());
        out.push(code.unwrap_or(bytes[i]));
        i += if code.is_some() { 3 } else { 1 };
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// What to say when there is no name and password to ask for.
pub fn refusal(printed: &str) -> (FaultKind, String) {
    let text = if printed.contains("Host key verification failed") {
        "This computer doesn't know that server yet. Connect to it once with ssh in a terminal, then try again."
    } else if printed.contains("Permission denied (") {
        "The server didn't accept your SSH key. Set one up, or use the https address of the repository to sign in with a username and password."
    } else {
        "The server didn't accept your sign-in."
    };
    (FaultKind::SignIn, text.into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_who_is_asking() {
        let ask = |s: &str| asked(s).map(|a| (a.server, a.user, a.wrong, a.denied));
        let is = |s: &str, u: &str, w, d| Some((s.to_string(), u.to_string(), w, d));
        assert_eq!(ask("fatal: could not read Username for 'https://GitHub.com': terminal prompts disabled"), is("https://github.com", "", false, false));
        assert_eq!(ask("fatal: could not read Password for 'https://me%40example.com@host:8443': terminal prompts disabled"), is("https://host:8443", "me@example.com", false, false));
        assert_eq!(ask("remote: No.\nfatal: Authentication failed for 'https://bob:secret@host/a/b.git/'"), is("https://host", "bob", true, false));
        assert_eq!(ask("fatal: unable to access 'https://host/a.git/': The requested URL returned error: 403"), is("https://host", "", false, true));
        assert_eq!(ask("fatal: unable to access 'https://host/a.git/': Could not resolve host: host"), None);
        assert_eq!(ask("remote: fatal: Authentication failed for 'https://host/'"), None);
        assert_eq!(ask("fatal: Authentication failed for 'ftp://host/'"), None);
    }

    #[test]
    fn keeps_ssh_from_asking() {
        let quiet = |c: Option<&str>, other| quiet_ssh(c.map(Into::into), other).map(|s| s.split(" -o ").next().unwrap().to_string());
        assert_eq!(quiet(None, false).as_deref(), Some("ssh"));
        assert_eq!(quiet(Some("/usr/bin/ssh -i ~/.ssh/work"), true).as_deref(), Some("/usr/bin/ssh -i ~/.ssh/work"));
        assert_eq!(quiet(None, true), None);
        assert_eq!(quiet(Some("plink -batch"), false), None);
    }

    #[test]
    fn takes_nothing_that_could_say_more_than_it_should() {
        assert!(sign_in("https://a.example", "me", "one\nhost=b", false).is_err());
        assert!(sign_in("https://a.example/x", "me", "one", false).is_err());
        assert!(sign_in("https://a.example.helper=!rm", "me", "one", false).is_err());
    }
}

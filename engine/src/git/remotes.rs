//! The servers a repository knows, and what can be done to that list.

use std::collections::HashMap;

use gix::bstr::ByteSlice;

use super::cli::{self, git, look, Stop};
use super::ops::{self, Undo};
use super::repo::Repo;
use super::{keys, Fault, FaultKind, Outcome};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Remote {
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

/// The addresses of a server, passwords and all. These stay in the engine.
#[derive(Clone, Default, PartialEq, Eq)]
struct Urls {
    fetch: Vec<String>,
    push: Vec<String>,
}

/// How a server was, to bring it back.
#[derive(Clone, PartialEq, Eq)]
pub struct Gone {
    name: String,
    /// Settings that went away.
    config: Vec<(String, String)>,
    refs: Vec<Ref>,
}

/// How a server was before it was changed.
#[derive(Clone, PartialEq, Eq)]
pub struct Before {
    now: String,
    name: String,
    urls: Urls,
}

#[derive(Clone, PartialEq, Eq)]
struct Ref {
    name: String,
    id: String,
    /// It stands for this other one.
    to: String,
}

// addresses can have passwords in them, which have no place in any log
impl std::fmt::Debug for Gone {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Gone({}, {} settings, {} refs)", self.name, self.config.len(), self.refs.len())
    }
}

impl std::fmt::Debug for Before {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Before({}, now {})", self.name, self.now)
    }
}

/// An address the way it can be shown: without a password, or a token in the place of the username.
pub fn shown(url: &str) -> String {
    let Some((scheme, rest)) = url.split_once("://") else { return url.into() };
    let host = rest.find('/').unwrap_or(rest.len());
    let Some(at) = rest[..host].rfind('@') else { return url.into() };
    let who = &rest[..at];
    match who.split_once(':') {
        None if who.len() < 20 => url.into(),
        Some((user, _)) if !user.is_empty() && user.len() < 20 => format!("{scheme}://{user}@{}", &rest[at + 1..]),
        _ => format!("{scheme}://{}", &rest[at + 1..]),
    }
}

/// `origin/fix` → `origin` and `fix`. A server can have a slash in its name, too.
pub fn split<'a>(remotes: &[String], name: &'a str) -> Option<(&'a str, &'a str)> {
    let long = remotes.iter().filter(|r| name.strip_prefix(r.as_str()).is_some_and(|rest| rest.starts_with('/'))).map(String::len).max()?;
    Some((&name[..long], &name[long + 1..]))
}

pub fn names(lib: &gix::Repository) -> Vec<String> {
    lib.remote_names().iter().map(|n| n.to_str_lossy().into_owned()).collect()
}

fn urls(repo: &Repo) -> Outcome<HashMap<String, Urls>> {
    let ran = cli::run(look(&repo.root).args(["config", "-z", "--get-regexp", r"^remote\..*\.(url|pushurl)$"]), None)?;
    let mut all: HashMap<String, Urls> = HashMap::new();
    for field in cli::fields(&ran.out) {
        let text = field.to_str_lossy();
        let Some((key, value)) = text.split_once('\n') else { continue };
        let Some((name, kind)) = key.strip_prefix("remote.").and_then(|k| k.rsplit_once('.')) else { continue };
        let of = all.entry(name.into()).or_default();
        if kind == "url" { &mut of.fetch } else { &mut of.push }.push(value.into());
    }
    Ok(all)
}

pub fn list(repo: &Repo) -> Outcome<Vec<Remote>> {
    let (lib, mut urls) = (repo.gix()?, urls(repo)?);
    let names = names(&lib);
    let ran = cli::done(look(&repo.root).args(["for-each-ref", "--format=%(refname)%00%(symref)%00%(upstream)", "refs/heads/", "refs/remotes/"]), None)?;
    let (mut branches, mut followers): (HashMap<String, u32>, HashMap<String, Vec<String>>) = Default::default();
    let owner = |full: &str| Some(split(&names, full.strip_prefix("refs/remotes/")?)?.0.to_string());
    for line in ran.out.to_str_lossy().lines() {
        let [full, link, up] = line.split('\0').collect::<Vec<_>>()[..] else { continue };
        if let Some(local) = full.strip_prefix("refs/heads/") {
            owner(up).into_iter().for_each(|r| followers.entry(r).or_default().push(local.into()));
        } else if link.is_empty() {
            owner(full).into_iter().for_each(|r| *branches.entry(r).or_default() += 1);
        }
    }
    let mut all: Vec<Remote> = names
        .into_iter()
        .map(|name| {
            let u = urls.remove(&name).unwrap_or_default();
            let (url, push) = (u.fetch.first().cloned().unwrap_or_default(), u.push.first());
            Remote {
                url: shown(&url),
                push_url: push.map(|p| shown(p)),
                secret: shown(&url) != url || push.is_some_and(|p| shown(p) != *p),
                branches: branches.remove(&name).unwrap_or(0),
                followers: followers.remove(&name).unwrap_or_default(),
                name,
            }
        })
        .collect();
    all.sort_by_key(|r| (r.name != "origin", r.name.to_lowercase()));
    Ok(all)
}

fn check_name(repo: &Repo, name: &str) -> Outcome<()> {
    let fits = !name.starts_with('-') && !name.contains('/') && cli::run(look(&repo.root).args(["check-ref-format", &format!("refs/remotes/{name}/x")]), None)?.ok();
    if !fits {
        return Err(Fault::other("Git can't use that name. Try letters, numbers and dashes."));
    }
    if names(&repo.gix()?).iter().any(|n| n == name) {
        return Err(Fault::other(format!("There already is a remote called {name}.")));
    }
    Ok(())
}

fn check_url(url: &str) -> Outcome<()> {
    if url.is_empty() {
        Err(Fault::other("Write its address first."))
    } else if url.starts_with('-') || url.contains(|c: char| c.is_control()) {
        Err(Fault::other("That doesn't look like the address of a repository."))
    } else {
        Ok(())
    }
}

pub fn add(repo: &Repo, name: &str, url: &str) -> Outcome<Undo> {
    let (name, url) = (name.trim(), url.trim());
    check_name(repo, name)?;
    check_url(url)?;
    cli::done(git(&repo.root).args(["remote", "add", "--", name, url]), None)?;
    Ok(Undo::Unremote(name.into()))
}

/// Gives a server another name or other addresses. An address that is still the way it was shown stays as it is,
/// with the password nobody saw. An empty address to push to means the same one.
pub fn edit(repo: &Repo, name: &str, to: &str, url: &str, push_url: &str) -> Outcome<Undo> {
    let (to, url, push_url) = (to.trim(), url.trim(), push_url.trim());
    if to != name {
        check_name(repo, to)?;
    }
    let old = urls(repo)?.remove(name).unwrap_or_default();
    let next = |old: &[String], typed: &str| -> Outcome<Vec<String>> {
        if old.first().map(|u| shown(u)).unwrap_or_default() == typed {
            return Ok(old.to_vec());
        }
        if old.len() > 1 {
            return Err(Fault::other(format!("{name} has several addresses, which can only be changed in git's settings.")));
        }
        if typed.is_empty() {
            return Ok(Vec::new());
        }
        check_url(typed)?;
        Ok(vec![typed.into()])
    };
    let new = Urls { fetch: next(&old.fetch, url)?, push: next(&old.push, push_url)? };
    if new.fetch.is_empty() {
        check_url("")?;
    }
    change(repo, name, to, &old, &new)?;
    Ok(Undo::Remote(Before { now: to.into(), name: name.into(), urls: old }))
}

fn change(repo: &Repo, name: &str, to: &str, old: &Urls, new: &Urls) -> Outcome<()> {
    if to != name {
        cli::done(git(&repo.root).args(["remote", "rename", name, to]), None)?;
    }
    for (kind, old, new) in [("url", &old.fetch, &new.fetch), ("pushurl", &old.push, &new.push)] {
        if old == new {
            continue;
        }
        let key = format!("remote.{to}.{kind}");
        if !old.is_empty() {
            cli::done(git(&repo.root).args(["config", "--local", "--unset-all", &key]), None)?;
        }
        for url in new {
            cli::done(git(&repo.root).args(["config", "--local", "--add", &key, url]), None)?;
        }
    }
    Ok(())
}

pub(super) fn change_back(repo: &Repo, b: &Before) -> Outcome<()> {
    let now = urls(repo)?.remove(&b.now).ok_or_else(|| Fault::new(FaultKind::Stale, format!("There is no remote called {} any more.", b.now)))?;
    if b.now != b.name {
        check_name(repo, &b.name)?;
    }
    change(repo, &b.now, &b.name, &now, &b.urls)
}

fn config(repo: &Repo) -> Outcome<Vec<(String, String)>> {
    let ran = cli::done(look(&repo.root).args(["config", "--local", "-z", "--list"]), None)?;
    // a setting without a value means yes
    Ok(cli::fields(&ran.out).map(|f| f.to_str_lossy().into_owned()).map(|t| t.split_once('\n').map_or_else(|| (t.clone(), "true".into()), |(k, v)| (k.into(), v.into()))).collect())
}

fn refs(repo: &Repo, name: &str) -> Outcome<Vec<Ref>> {
    let ran = cli::done(look(&repo.root).args(["for-each-ref", "--format=%(refname)%00%(objectname)%00%(symref)", &format!("refs/remotes/{name}/")]), None)?;
    let read = |l: &str| {
        let [name, id, to] = l.split('\0').map(String::from).collect::<Vec<_>>().try_into().ok()?;
        Some(Ref { name, id, to })
    };
    Ok(ran.out.to_str_lossy().lines().filter_map(read).collect())
}

/// Forgets a server and everything known about its branches. On the server nothing changes.
pub fn remove(repo: &Repo, name: &str) -> Outcome<Undo> {
    let (refs, before) = (refs(repo, name)?, config(repo)?);
    cli::done(git(&repo.root).args(["remote", "remove", name]), None)?;
    let mut left = config(repo)?;
    let config = before
        .into_iter()
        .filter(|one| match left.iter().position(|l| l == one) {
            Some(i) => {
                left.swap_remove(i);
                false
            }
            None => true,
        })
        .collect();
    Ok(Undo::Gone(Gone { name: name.into(), config, refs }))
}

pub(super) fn put_back(repo: &Repo, gone: &Gone) -> Outcome<()> {
    if !gone.config.is_empty() && names(&repo.gix()?).contains(&gone.name) {
        return Err(Fault::new(FaultKind::Stale, format!("There already is a new remote called {}.", gone.name)));
    }
    for (key, value) in &gone.config {
        cli::done(git(&repo.root).args(["config", "--local", "--add", key, value]), None)?;
    }
    // one that came back by itself in the meantime is newer than ours
    let there = self::refs(repo, &gone.name)?;
    let missing = || gone.refs.iter().filter(|r| !there.iter().any(|t| t.name == r.name));
    let list: String = missing().filter(|r| r.to.is_empty()).map(|r| format!("create {} {}\n", r.name, r.id)).collect();
    cli::done(git(&repo.root).args(["update-ref", "--stdin"]), Some(list.as_bytes()))?;
    for r in missing().filter(|r| !r.to.is_empty()) {
        cli::done(git(&repo.root).args(["symbolic-ref", &r.name, &r.to]), None)?;
    }
    Ok(())
}

/// Asks one server what is new.
pub fn fetch(repo: &Repo, name: &str, stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<()> {
    keys::talk(&repo.root, &["fetch", "--progress", "--", name], stop, |s| step(ops::progress(s).unwrap_or(0.0))).map_err(ops::no_repository)?;
    Ok(())
}

/// Fetches, and forgets the branches that were deleted on the server. Says which, and how to get them back.
pub fn prune(repo: &Repo, name: &str, stop: &Stop, mut step: impl FnMut(f64)) -> Outcome<(Vec<String>, Undo)> {
    let before = refs(repo, name)?;
    keys::talk(&repo.root, &["fetch", "--progress", "--prune", "--", name], stop, |s| step(ops::progress(s).unwrap_or(0.0))).map_err(ops::no_repository)?;
    let after = refs(repo, name)?;
    let gone: Vec<Ref> = before.into_iter().filter(|r| !after.iter().any(|a| a.name == r.name)).collect();
    let names = gone.iter().map(|r| r.name.trim_start_matches("refs/remotes/").to_string()).collect();
    Ok((names, Undo::Gone(Gone { name: name.into(), config: Vec::new(), refs: gone })))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hides_passwords() {
        for (url, safe) in [
            ("https://host/a.git", "https://host/a.git"),
            ("https://ann@host/a.git", "https://ann@host/a.git"),
            ("https://ann:secret@host:80/a@b.git", "https://ann@host:80/a@b.git"),
            ("https://ann:se@cret@host", "https://ann@host"),
            ("https://:secret@host/a", "https://host/a"),
            ("https://ghp_0123456789abcdefghij@host/a", "https://host/a"),
            ("https://ghp_0123456789abcdefghij:x-oauth-basic@host/a", "https://host/a"),
            ("git@host:a/b.git", "git@host:a/b.git"),
            ("ssh://git@host/a.git", "ssh://git@host/a.git"),
            ("/a/b@c", "/a/b@c"),
        ] {
            assert_eq!(shown(url), safe);
        }
    }

    #[test]
    fn splits_names() {
        let all = ["team".to_string(), "team/web".into(), "origin".into()];
        assert_eq!(split(&all, "origin/fix/a"), Some(("origin", "fix/a")));
        assert_eq!(split(&all, "team/web/a"), Some(("team/web", "a")));
        assert_eq!(split(&all, "team/api"), Some(("team", "api")));
        assert_eq!((split(&all, "teams/a"), split(&all, "origin")), (None, None));
    }
}

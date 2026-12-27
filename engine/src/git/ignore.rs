//! Telling git which files never belong into a commit.

use std::path::Path;

use super::cli::{self, look};
use super::ops::Undo;
use super::repo::Repo;
use super::{Fault, FaultKind, Outcome};

/// What to ignore, seen from one file.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Scope {
    /// Only this file.
    File,
    /// Everything with the same ending.
    Ending,
    /// Everything in its folder.
    Folder,
}

/// The rule as git reads it.
pub fn rule(path: &str, scope: Scope) -> Option<String> {
    let (folder, name) = path.trim_end_matches('/').rsplit_once('/').unwrap_or(("", path.trim_end_matches('/')));
    match scope {
        Scope::File => Some(format!("/{}", plain(path))),
        Scope::Ending => name.rsplit_once('.').filter(|(start, end)| !start.is_empty() && !end.is_empty()).map(|(_, end)| format!("*.{}", plain(end))),
        Scope::Folder => (!folder.is_empty()).then(|| format!("/{}/", plain(folder))),
    }
}

/// Keeps git from reading more into a name than a name.
fn plain(name: &str) -> String {
    let mut out = String::new();
    for c in name.chars() {
        if "\\*?[".contains(c) {
            out.push('\\');
        }
        out.push(c);
    }
    if out.ends_with(' ') {
        out.insert(out.len() - 1, '\\');
    }
    out
}

/// Adds the rule to `.gitignore`, or where only this computer sees it.
pub fn add(repo: &Repo, path: &str, scope: Scope, only_here: bool) -> Outcome<Undo> {
    repo.nothing_under_way()?;
    let rule = rule(path, scope).filter(|r| !r.contains(['\n', '\r'])).ok_or_else(|| Fault::other("Git has no rule for a name like this."))?;
    let file = if only_here { repo.common_dir.join("info/exclude") } else { repo.root.join(".gitignore") };
    let before = match std::fs::read(&file) {
        Ok(bytes) => Some(bytes),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(e.into()),
    };
    let mut after = before.clone().unwrap_or_default();
    let end: &[u8] = if after.windows(2).any(|w| w == b"\r\n") { b"\r\n" } else { b"\n" };
    if !after.is_empty() && !after.ends_with(b"\n") {
        after.extend_from_slice(end);
    }
    after.extend_from_slice(rule.as_bytes());
    after.extend_from_slice(end);
    if let Some(folder) = file.parent() {
        std::fs::create_dir_all(folder)?;
    }
    std::fs::write(&file, &after)?;
    let undo = Undo::Ignore { file, before, after };
    // this command takes only names that could be patterns, but doesn't treat them as such
    if !cli::run(look(&repo.root).env("GIT_LITERAL_PATHSPECS", "0").args(["check-ignore", "--quiet", "--"]).arg(format!("./{path}")), None)?.ok() {
        take_back(&undo)?;
        return Err(Fault::other("Another rule here says that git should keep an eye on this file, so it can't be ignored this way."));
    }
    Ok(undo)
}

pub fn take_back(undo: &Undo) -> Outcome<()> {
    let Undo::Ignore { file, before, after } = undo else { return Ok(()) };
    if std::fs::read(file).ok().as_ref() != Some(after) {
        return Err(Fault::new(FaultKind::Stale, format!("{} changed in the meantime.", name(file))));
    }
    match before {
        Some(bytes) => std::fs::write(file, bytes)?,
        None => std::fs::remove_file(file)?,
    }
    Ok(())
}

fn name(file: &Path) -> String {
    file.file_name().unwrap_or_default().to_string_lossy().into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_rules() {
        let is = |path, scope, want: Option<&str>| assert_eq!(rule(path, scope).as_deref(), want);
        is("a b/x[1]*.log", Scope::File, Some("/a b/x\\[1]\\*.log"));
        is("end ", Scope::File, Some("/end\\ "));
        is("a/x.tar.gz", Scope::Ending, Some("*.gz"));
        is(".env", Scope::Ending, None);
        is("a.b/Makefile", Scope::Ending, None);
        is("a/b/x", Scope::Folder, Some("/a/b/"));
        is("x", Scope::Folder, None);
    }
}

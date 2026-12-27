//! Folders that belong to another computer.

use std::path::{Component, Path, PathBuf};

/// A folder over there and where it is here.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Spot {
    /// As ssh wants it: `user@host`.
    pub host: String,
    pub there: String,
    pub here: PathBuf,
}

/// Finds out whether a folder is on a server, mounted with sshfs. The folder itself isn't touched, as that can take long.
pub fn find(path: &Path) -> Option<Spot> {
    // the tests have no server to mount, so they bring a list of their own
    let list = std::env::var_os("MERGANSER_MOUNTS").map_or_else(|| "/proc/self/mountinfo".into(), PathBuf::from);
    among(&std::fs::read_to_string(list).ok()?, path)
}

/// Reads lines such as `36 35 0:50 / /home/me/work rw,nosuid shared:1 - fuse.sshfs me@host:/srv rw`.
fn among(list: &str, path: &Path) -> Option<Spot> {
    if path.components().any(|c| c == Component::ParentDir) {
        return None;
    }
    let mounts = list.lines().filter_map(|line| {
        let (left, right) = line.split_once(" - ")?;
        let point = PathBuf::from(plain(left.split(' ').nth(4)?));
        let mut right = right.split(' ');
        Some((path.strip_prefix(&point).ok()?.to_path_buf(), point.components().count(), right.next()?.to_string(), plain(right.next()?)))
    });
    // of two on the same folder, the later one hides the other
    let (rest, _, kind, from) = mounts.max_by_key(|m| m.1)?;
    if kind != "fuse.sshfs" {
        return None;
    }
    let (host, dir) = split(&from)?;
    let rest = rest.to_str()?;
    let there = match (dir, rest) {
        ("", "") => ".".into(),
        ("", rest) => format!("./{rest}"),
        (dir, "") => dir.into(),
        (dir, rest) => format!("{}/{rest}", dir.trim_end_matches('/')),
    };
    Some(Spot { host, there, here: path.into() })
}

/// `me@host:/srv` → `me@host` and `/srv`. An IPv6 address comes in brackets.
fn split(from: &str) -> Option<(String, &str)> {
    let start = from.find('[').filter(|i| *i == 0 || from.as_bytes()[i - 1] == b'@');
    let colon = match start {
        Some(i) => i + from[i..].find("]:")? + 1,
        None => from.find(':')?,
    };
    let host: String = from[..colon].chars().filter(|c| !"[]".contains(*c)).collect();
    // ssh would take it for an option
    (!host.is_empty() && !host.starts_with('-')).then_some((host, &from[colon + 1..]))
}

/// The list writes a space as `\040`.
fn plain(text: &str) -> String {
    let (bytes, mut out, mut i) = (text.as_bytes(), Vec::new(), 0);
    while i < bytes.len() {
        let code = (bytes[i] == b'\\').then(|| text.get(i + 1..i + 4)).flatten().and_then(|o| u8::from_str_radix(o, 8).ok());
        out.push(code.unwrap_or(bytes[i]));
        i += if code.is_some() { 4 } else { 1 };
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// The name of a host without the user.
pub fn short(host: &str) -> &str {
    host.rsplit_once('@').map_or(host, |(_, h)| h)
}

#[cfg(test)]
mod tests {
    use super::*;

    const LIST: &str = r"22 1 8:1 / / rw shared:1 - ext4 /dev/sda1 rw
50 22 0:50 / /home/me/work rw,nosuid shared:2 - fuse.sshfs root@example.com:/ rw,user_id=1000
51 22 0:51 / /home/me/my\040site rw - fuse.sshfs example.com:/srv/web/ rw
52 22 0:52 / /home/me/home rw - fuse.sshfs me@[::1]: rw
53 50 0:53 / /home/me/work/local rw - ext4 /dev/sdb1 rw
54 22 0:54 / /home/me/odd rw - fuse.sshfs -oProxyCommand=x:/ rw";

    fn at(path: &str) -> Option<(String, String)> {
        among(LIST, Path::new(path)).map(|s| (s.host, s.there))
    }

    #[test]
    fn finds_the_folder_over_there() {
        let is = |host: &str, there: &str| Some((host.to_string(), there.to_string()));
        assert_eq!(at("/home/me/work/var/www/shop"), is("root@example.com", "/var/www/shop"));
        assert_eq!(at("/home/me/work"), is("root@example.com", "/"));
        assert_eq!(at("/home/me/my site/a b"), is("example.com", "/srv/web/a b"));
        assert_eq!(at("/home/me/home/code"), is("me@::1", "./code"));
        assert_eq!(at("/home/me/home"), is("me@::1", "."));
    }

    #[test]
    fn leaves_other_folders_alone() {
        for path in ["/home/me", "/home/me/workshop", "/home/me/work/local/x", "/home/me/odd/x", "/home/me/work/../other"] {
            assert_eq!(at(path), None, "{path}");
        }
    }
}

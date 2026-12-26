//! Folders that belong to someone else. A test of its own, because it makes git distrust everything.

use std::path::Path;
use std::process::Command;

use merganser_engine::git::{repo::Repo, FaultKind};

#[test]
fn trusts_the_folder_however_it_is_written() {
    let dir = std::env::temp_dir().join(format!("merganser-trust-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let dir = dir.canonicalize().unwrap();
    std::env::set_var("GIT_CONFIG_GLOBAL", dir.join("gitconfig"));
    std::env::set_var("GIT_TEST_ASSUME_DIFFERENT_OWNER", "1");
    let ways: [(&str, fn(&Path) -> std::path::PathBuf); 4] = [("plain", |r| r.into()), ("dot", |r| r.join(".")), ("inside", |r| r.join("src")), ("up", |r| r.join("src/.."))];
    for (name, way) in ways {
        let repo = dir.join(name);
        std::fs::create_dir_all(repo.join("src")).unwrap();
        assert!(Command::new("git").args(["init", "--quiet"]).arg(&repo).status().unwrap().success());
        let path = way(&repo);
        assert_eq!(Repo::open(&path).err().map(|f| f.kind), Some(FaultKind::Untrusted), "{name}: git should refuse at first");
        Repo::trust(&path).unwrap();
        assert_eq!(Repo::open(&path).unwrap().root, repo, "{name}");
    }
    #[cfg(unix)]
    {
        let repo = dir.join("linked");
        assert!(Command::new("git").args(["init", "--quiet"]).arg(&repo).status().unwrap().success());
        std::os::unix::fs::symlink(&repo, dir.join("link")).unwrap();
        Repo::trust(&dir.join("link")).unwrap();
        assert_eq!(Repo::open(&dir.join("link")).unwrap().root, repo);
    }
    std::fs::remove_dir_all(&dir).unwrap();
}

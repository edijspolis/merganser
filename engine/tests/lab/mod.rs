//! Throwaway repositories, cut off from the settings of whoever runs the tests.
#![allow(dead_code)]

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::OnceLock;

use merganser_engine::git::commit::Pick;
use merganser_engine::git::history::Row;
use merganser_engine::git::repo::{Repo, Snapshot};
use merganser_engine::git::{sample, status};

pub const NOW: i64 = 1_798_000_000;

pub struct Lab {
    dir: tempfile::TempDir,
}

fn own_settings() -> &'static Path {
    static HOME: OnceLock<PathBuf> = OnceLock::new();
    HOME.get_or_init(|| {
        let home = tempfile::Builder::new().prefix("merganser-home").tempdir().unwrap().keep();
        std::fs::write(
            home.join("gitconfig"),
            "[user]\n\tname = Tester\n\temail = tester@example.com\n[init]\n\tdefaultBranch = main\n[protocol \"file\"]\n\tallow = always\n[advice]\n\tdetachedHead = false\n",
        )
        .unwrap();
        std::env::set_var("GIT_CONFIG_GLOBAL", home.join("gitconfig"));
        std::env::set_var("GIT_CONFIG_NOSYSTEM", "1");
        std::env::set_var("HOME", &home);
        std::env::remove_var("XDG_CONFIG_HOME");
        home
    })
}

impl Lab {
    pub fn new() -> Lab {
        own_settings();
        Lab { dir: tempfile::Builder::new().prefix("merganser-lab").tempdir().unwrap() }
    }

    pub fn path(&self, name: &str) -> PathBuf {
        self.dir.path().join(name)
    }

    /// The sample project, opened.
    pub fn sample(&self) -> Bench {
        Bench { repo: Repo::open(&sample::create(self.dir.path(), NOW).unwrap()).unwrap() }
    }

    /// An empty repository, opened.
    pub fn empty(&self, name: &str) -> Bench {
        std::fs::create_dir_all(self.path(name)).unwrap();
        run(&self.path(name), &["init", "-q"]);
        Bench { repo: Repo::open(&self.path(name)).unwrap() }
    }

    pub fn open(&self, name: &str) -> Bench {
        Bench { repo: Repo::open(&self.path(name)).unwrap() }
    }
}

/// Runs git the way a person would, and insists that it works.
pub fn run(dir: &Path, args: &[&str]) -> String {
    let (ok, text) = try_run(dir, args);
    assert!(ok, "git {args:?}: {text}");
    text
}

pub fn try_run(dir: &Path, args: &[&str]) -> (bool, String) {
    own_settings();
    let out = Command::new("git").current_dir(dir).args(args).output().unwrap();
    let mut text = String::from_utf8_lossy(&out.stdout).into_owned();
    if !out.status.success() {
        text += &String::from_utf8_lossy(&out.stderr);
    }
    (out.status.success(), text.trim_end_matches('\n').to_string())
}

pub struct Bench {
    pub repo: Repo,
}

impl Bench {
    pub fn git(&self, args: &[&str]) -> String {
        run(&self.repo.root, args)
    }

    pub fn write(&self, path: &str, text: impl AsRef<[u8]>) {
        let file = self.repo.root.join(path);
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        std::fs::write(file, text).unwrap();
    }

    pub fn text(&self, path: &str) -> String {
        std::fs::read_to_string(self.repo.root.join(path)).unwrap()
    }

    /// Commits everything the ordinary way.
    pub fn save(&self, message: &str) -> String {
        self.git(&["add", "-A"]);
        self.git(&["commit", "-q", "-m", message]);
        self.git(&["rev-parse", "HEAD"])
    }

    pub fn look(&self) -> Snapshot {
        self.repo.snapshot(usize::MAX).unwrap()
    }

    pub fn rows(&self) -> Vec<Row> {
        let s = self.look();
        s.history.read(0, u32::MAX)
    }

    /// Every changed file as `kind path +added -removed`, with a star when it's staged.
    pub fn changes(&self) -> Vec<String> {
        let s = status::read(&self.repo).unwrap();
        s.changes.iter().map(|c| format!("{:?} {} +{} -{}{}", c.sum.kind, c.sum.path, c.sum.added, c.sum.removed, if c.staged { " *" } else { "" })).collect()
    }

    /// Ticks a file, leaving some of its lines out.
    pub fn pick(&self, path: &str, left_out: &[u32]) -> Pick {
        let s = status::read(&self.repo).unwrap();
        let change = s.changes.iter().find(|c| c.sum.path == path).unwrap_or_else(|| panic!("{path} hasn't changed: {:?}", self.changes()));
        Pick { path: path.into(), left_out: left_out.to_vec(), stamp: status::file(&self.repo, &change.sum, true, false).unwrap().stamp }
    }
}

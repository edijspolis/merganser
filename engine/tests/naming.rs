//! Clones where git calls the server something else than `origin`. That is set for everything that runs here, so it has
//! a file of its own.

mod lab;

use lab::{run, Lab};
use merganser_engine::git::cli::Stop;
use merganser_engine::git::ops;

#[test]
fn gets_the_tags_whatever_the_server_is_called() {
    let lab = Lab::new();
    let a = lab.empty("server");
    a.write("a.txt", "a\n");
    a.save("One");
    a.git(&["tag", "v1"]);
    run(&lab.path("server"), &["config", "--global", "clone.defaultRemoteName", "upstream"]);
    let to = ops::clone(&format!("file://{}", lab.path("server").display()), &lab.path("in"), true, &Stop::default(), |_| {}).unwrap();
    assert_eq!(run(&to, &["remote"]).trim(), "upstream");
    assert_eq!(run(&to, &["tag"]).trim(), "v1");
    // and later ones come by themselves
    a.write("a.txt", "b\n");
    a.save("Two");
    a.git(&["tag", "v2"]);
    run(&to, &["fetch", "--quiet"]);
    assert_eq!(run(&to, &["tag"]).lines().count(), 2);
}

//! Signatures on commits.
#![cfg(unix)]

mod lab;

use std::process::Command;

use gix::ObjectId;
use lab::{Bench, Lab};
use merganser_engine::git::diff;
use merganser_engine::git::signs::{self, Sign, SignKind, SignState};

fn id(text: &str) -> ObjectId {
    ObjectId::from_hex(text.as_bytes()).unwrap()
}

fn one(b: &Bench, commit: &str) -> Sign {
    signs::check(&b.repo, &[id(commit)]).unwrap().remove(0)
}

/// Writes a commit by hand, with this in the place of the signature.
fn craft(b: &Bench, signature: &str, message: &str) -> String {
    let tree = b.git(&["rev-parse", "HEAD^{tree}"]);
    let who = "Tester <tester@example.com> 1700000000 +0000";
    let header = if tree.len() == 64 { "gpgsig-sha256" } else { "gpgsig" };
    b.write(".git/crafted", format!("tree {tree}\nauthor {who}\ncommitter {who}\n{header} {}\n\n{message}\n", signature.replace('\n', "\n ")));
    b.git(&["hash-object", "-t", "commit", "-w", ".git/crafted"])
}

#[test]
fn checks_ssh_signatures() {
    let lab = Lab::new();
    let b = lab.empty("a");
    let key = lab.path("key");
    assert!(Command::new("ssh-keygen").args(["-q", "-t", "ed25519", "-N", "", "-C", "", "-f"]).arg(&key).status().unwrap().success());
    b.git(&["config", "gpg.format", "ssh"]);
    b.git(&["config", "user.signingkey", &format!("{}.pub", key.display())]);
    b.write("a.txt", "1\n");
    let plain = b.save("Plain");
    b.git(&["commit", "-q", "-S", "--allow-empty", "-m", "Signed"]);
    let signed = b.git(&["rev-parse", "HEAD"]);
    let kinds: Vec<_> = b.rows().into_iter().map(|r| r.signed).collect();
    assert_eq!(kinds, [Some(SignKind::Ssh), None]);
    let lib = b.repo.gix().unwrap();
    assert_eq!((diff::detail(&lib, None, id(&signed)).unwrap().signed, diff::detail(&lib, None, id(&plain)).unwrap().signed), (Some(SignKind::Ssh), None));

    // nobody said whose keys to trust
    assert_eq!(one(&b, &signed).state, SignState::Unknown);
    let list = lab.path("people");
    std::fs::write(&list, "").unwrap();
    b.git(&["config", "gpg.ssh.allowedSignersFile", &list.display().to_string()]);
    let s = one(&b, &signed);
    assert_eq!(s.state, SignState::Untrusted);
    assert!(s.key.starts_with("SHA256:"), "{s:?}");
    std::fs::write(&list, format!("mara@example.com {}", std::fs::read_to_string(key.with_extension("pub")).unwrap())).unwrap();
    let s = one(&b, &signed);
    assert_eq!((s.state, s.signer.as_str()), (SignState::Good, "mara@example.com"));

    // the same signature on other words
    let raw = b.git(&["cat-file", "commit", &signed]);
    b.write(".git/crafted", format!("{}\n", raw.replace("\nSigned", "\nForged")));
    let forged = b.git(&["hash-object", "-t", "commit", "-w", ".git/crafted"]);
    assert_eq!(one(&b, &forged).state, SignState::Bad);

    // several at once, in the order they were asked for
    let all = signs::check(&b.repo, &[id(&forged), id(&plain), id(&signed)]).unwrap();
    assert_eq!(all.iter().map(|s| (s.id.to_string(), s.state)).collect::<Vec<_>>(), [(forged, SignState::Bad), (plain, SignState::Unknown), (signed, SignState::Good)]);
    assert!(signs::check(&b.repo, &[]).unwrap().is_empty());
}

#[test]
fn understands_what_gpg_says() {
    use std::os::unix::fs::PermissionsExt;
    let lab = Lab::new();
    let b = lab.empty("a");
    b.write("a.txt", "1\n");
    b.save("First");
    // stands in for gpg: answers with what the signature asks for
    let gpg = lab.path("gpg");
    std::fs::write(
        &gpg,
        "#!/bin/sh\nfor a; do test -f \"$a\" && sig=$a; done\ncat >/dev/null\nsay() { echo \"[GNUPG:] $*\"; }\nwho='0123456789ABCDEF Mara Lindqvist <mara@example.com>'\nsay NEWSIG\ncase $(cat \"$sig\") in\n*good*) say GOODSIG $who; say VALIDSIG AAAA0123456789ABCDEF 2024-01-01 1 0 4 0 1 10 00 AAAA0123456789ABCDEF; say TRUST_ULTIMATE 0 pgp;;\n*stranger*) say GOODSIG $who; say TRUST_UNDEFINED 0 pgp;;\n*old*) say EXPKEYSIG $who;;\n*revoked*) say REVKEYSIG $who;;\n*bad*) say BADSIG $who; exit 1;;\n*) say ERRSIG 0123456789ABCDEF 1 10 00 1700000000 9; exit 2;;\nesac\n",
    )
    .unwrap();
    std::fs::set_permissions(&gpg, std::fs::Permissions::from_mode(0o755)).unwrap();
    b.git(&["config", "gpg.program", &gpg.display().to_string()]);
    use SignState::*;
    for (word, state) in [("good", Good), ("stranger", Untrusted), ("old", Expired), ("revoked", Revoked), ("bad", Bad), ("missing", Unknown)] {
        let commit = craft(&b, &format!("-----BEGIN PGP SIGNATURE-----\n\n{word}\n-----END PGP SIGNATURE-----"), word);
        let s = one(&b, &commit);
        assert_eq!(s.state, state, "{word}");
        assert!(s.key.ends_with("0123456789ABCDEF"), "{word}: {s:?}");
        assert_eq!(s.signer.is_empty(), state == Unknown, "{word}: {s:?}");
        assert_eq!(signs::kind(&b.repo.gix().unwrap().find_commit(id(&commit)).unwrap()), Some(SignKind::Pgp));
    }
    // no program to check it with
    b.git(&["config", "gpg.program", "/nowhere/gpg"]);
    let commit = craft(&b, "-----BEGIN PGP SIGNATURE-----\n\ngood\n-----END PGP SIGNATURE-----", "x");
    assert_eq!(one(&b, &commit).state, Unknown);
}

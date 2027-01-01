//! What Merganser puts on a server to work with the repositories there. It answers over the connection that started it
//! and ends with it.
//!
//! On your own computer, Claude Code runs it as `merganser-server claude` when a request begins and when it is done.

use std::io::Read;

fn main() {
    if std::env::args().nth(1).as_deref() == Some("claude") {
        let mut said = Vec::new();
        // whatever goes wrong, and whatever we'd print, would end up in the conversation
        if std::io::stdin().read_to_end(&mut said).is_ok() {
            let _ = merganser_engine::git::turns::hear(&said);
        }
        return;
    }
    merganser_engine::far::serve::main();
}

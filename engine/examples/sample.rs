//! Builds the sample repository in a folder: `cargo run --release --example sample -- /tmp/try`
fn main() {
    let folder = std::env::args().nth(1).expect("the folder to build it in");
    println!("{}", merganser_engine::api::library::make_sample(folder).expect("the sample"));
}

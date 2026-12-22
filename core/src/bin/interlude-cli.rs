use std::io::{self, BufRead};
fn main() {
    let dir = std::env::var_os("INTERLUDE_DATA_DIR")
        .map(std::path::PathBuf::from)
        .expect("Set INTERLUDE_DATA_DIR to a scratch directory");
    let mut e = interlude_core::Engine::open(&dir).unwrap();
    for line in io::stdin().lock().lines() {
        let line = line.unwrap();
        match serde_json::from_str(&line) {
            Ok(request) => println!("{}", e.call(request)),
            Err(error) => println!("{}", serde_json::json!({"error":error.to_string()})),
        }
    }
}

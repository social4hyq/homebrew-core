#[path = "../platform-source/crates/warp_ohos/src/spawn_env.rs"]
mod spawn_env;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() >= 5 && args[1] == "path" {
        let home = if args[4].is_empty() { None } else { Some(args[4].as_str()) };
        if let Some(value) = spawn_env::host_path(&args[2], &args[3], home) {
            println!("{value}");
            return;
        }
        std::process::exit(1);
    }
    if args.len() >= 3 && args[1] == "libs" {
        let dirs: Vec<&str> = args[3..].iter().map(String::as_str).collect();
        if let Some(value) = spawn_env::host_library_path(&args[2], &dirs) {
            println!("{value}");
            return;
        }
        std::process::exit(1);
    }
    std::process::exit(2);
}

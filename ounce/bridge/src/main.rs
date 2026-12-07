//! `ounce-tool`: the bridge as a multi-call executable, for checking it on the Mac against Apple's tools.
//! Run as `ounce-tool <tool> <args>`, or through a link named after the tool (`ln -s ounce-tool plutil`).
//! `ounce-tool --list` prints the tools it provides.

use std::io::{Read, Write};

fn main() {
    let mut argv: Vec<String> = std::env::args().collect();
    let name = ounce_bridge::tool_name(&argv[0]).to_string();
    if name == "ounce-tool" {
        argv.remove(0);
        if argv.first().map(String::as_str) == Some("--list") {
            for t in ounce_bridge::tools() { println!("{t}"); }
            return;
        }
        if argv.is_empty() {
            eprintln!("usage: ounce-tool <tool> <args>   (tools: {})", ounce_bridge::tools().join(", "));
            std::process::exit(64);
        }
    }
    // Standard input only for tools that read it ("-" as a file); a terminal or an open pipe would block otherwise.
    let mut stdin = Vec::new();
    let reads_stdin = argv.windows(2).any(|w| w[1] == "-" && w[0] != "-o");
    if reads_stdin && argv.first().map(|a| ounce_bridge::tool_name(a)).is_some_and(|t| t == "plutil" || t == "metal") {
        let _ = std::io::stdin().read_to_end(&mut stdin);
    }
    let inv = ounce_bridge::Invocation {
        argv,
        cwd: std::env::current_dir().unwrap_or_default(),
        env: std::env::vars().collect(),
        stdin,
    };
    let o = ounce_bridge::run(&inv);
    let _ = std::io::stdout().write_all(&o.stdout);
    let _ = std::io::stderr().write_all(&o.stderr);
    std::process::exit(o.code);
}

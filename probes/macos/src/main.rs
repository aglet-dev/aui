//! aui-probe: throwaway diagnostics for REQ v0.3.0 Phase 0, items V1 to V3.
//!
//! One binary, two roles. Typed in Terminal it is the front end: it starts the test
//! windows, asks for confirmation where a real app is involved and prints progress.
//! The measuring itself runs either in the same process (`--via cli`) or, by default,
//! in AuiProbe.app started through `open`, because macOS grants permissions per app.

mod args;
mod ipc;
#[cfg(target_os = "macos")]
mod mac;
mod out;
mod pixels;

#[cfg(target_os = "macos")]
mod front;

fn main() {
    let a = match args::parse(std::env::args().skip(1).collect()) {
        Ok(a) => a,
        Err(e) => {
            eprintln!("{e}\n\n{}", args::HELP);
            std::process::exit(2);
        }
    };
    #[cfg(target_os = "macos")]
    front::main(a);
    #[cfg(not(target_os = "macos"))]
    {
        let _ = a;
        eprintln!("aui-probe only runs on macOS.");
        std::process::exit(2);
    }
}

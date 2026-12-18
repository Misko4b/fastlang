mod config;
mod ffi;

use std::env;

const VERSION: &str = env!("CARGO_PKG_VERSION");

fn print_help() {
    println!(
        "FastLang v{VERSION} — zero-lag, zero-animation keyboard layout switcher for macOS

USAGE:
  fastlang              Start FastLang menu-bar daemon
  fastlang --diagnose   Benchmark cached TIS switch latency & check permissions
  fastlang --version    Show version info
  fastlang --help       Show this help

HOTKEY PRESETS (selectable in menu bar):
  Ctrl + Space                   Instant toggle (swallows macOS popup HUD)
  Left Cmd -> EN / Right Cmd -> RU   Dedicated 1-tap keys (zero WinTab conflict)
  Opt + Shift                    Windows-style tap toggle
  Caps Lock                      Instant toggle (Shift + Caps Lock = real CAPS)

PRIVACY:
  - 0 network frameworks, 0 Screen Recording permission, 0 third-party crates"
    );
}

fn main() {
    for arg in env::args().skip(1) {
        match arg.as_str() {
            "--version" | "-v" => {
                println!(
                    "FastLang {VERSION} ({}-apple-darwin, Rust + native Carbon/Cocoa)",
                    std::env::consts::ARCH
                );
                return;
            }
            "--help" | "-h" => {
                print_help();
                return;
            }
            "--diagnose" | "-d" => {
                ffi::run_diagnostics();
                return;
            }
            _ => {}
        }
    }
    ffi::run_app();
}

use std::env;
use std::path::PathBuf;
use std::process::Command;

fn main() {
    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let out_dir = PathBuf::from(env::var("OUT_DIR").unwrap());
    let native_dir = manifest_dir.join("src").join("native");

    let sources = ["input_source.m", "event_tap.m", "app_delegate.m"];

    println!(
        "cargo:rerun-if-changed={}",
        native_dir.join("bridge.h").display()
    );
    for src in &sources {
        println!("cargo:rerun-if-changed={}", native_dir.join(src).display());
    }

    let profile = env::var("PROFILE").unwrap_or_else(|_| "debug".to_string());
    let opt_flag = if profile == "release" { "-O3" } else { "-O1" };

    let mut obj_files = Vec::new();
    for src in &sources {
        let src_path = native_dir.join(src);
        let obj_path = out_dir.join(format!("{}.o", src.trim_end_matches(".m")));

        let status = Command::new("clang")
            .args([
                "-fobjc-arc",
                "-fmodules",
                opt_flag,
                "-Wall",
                "-Wextra",
                "-Wno-unused-parameter",
                "-Wno-deprecated-declarations",
                "-mmacosx-version-min=14.0",
                "-I",
                native_dir.to_str().unwrap(),
                "-c",
                src_path.to_str().unwrap(),
                "-o",
                obj_path.to_str().unwrap(),
            ])
            .status()
            .expect("failed to invoke clang");

        if !status.success() {
            panic!("clang failed compiling {}", src);
        }
        obj_files.push(obj_path);
    }

    let lib_path = out_dir.join("libfastlang_native.a");
    let mut ar_cmd = Command::new("ar");
    ar_cmd.arg("rcs").arg(&lib_path);
    for obj in &obj_files {
        ar_cmd.arg(obj);
    }
    if !ar_cmd.status().expect("failed to invoke ar").success() {
        panic!("ar failed building libfastlang_native.a");
    }

    println!("cargo:rustc-link-search=native={}", out_dir.display());
    println!("cargo:rustc-link-lib=static=fastlang_native");

    // Strictly minimal system frameworks — ZERO network, ZERO ScreenCaptureKit.
    for fw in [
        "Cocoa",
        "AppKit",
        "Foundation",
        "Carbon",
        "CoreGraphics",
        "CoreFoundation",
        "ApplicationServices",
        "IOKit",
    ] {
        println!("cargo:rustc-link-lib=framework={}", fw);
    }
    println!("cargo:rustc-link-lib=objc");
}

#![cfg_attr(all(windows, not(debug_assertions)), windows_subsystem = "windows")]

#[cfg(windows)]
#[path = "../vendor/native-desktop/mod.rs"]
mod desktop;
#[cfg(windows)]
mod win;
#[cfg(windows)]
mod registration;

#[cfg(windows)]
fn main() {
    if std::env::args_os().nth(1).is_some_and(|s| s == "--native-unregister") {
        std::process::exit(i32::from(registration::unregister_self().is_err()));
    }
    if std::env::args_os()
        .nth(1)
        .is_some_and(|s| s == "--native-register")
    {
        std::process::exit(i32::from(
            native_contracts::runtime::register_self("native.clip").is_err(),
        ));
    }
    win::run();
}

#[cfg(not(windows))]
fn main() {
    eprintln!("Clip runs on Windows.");
}

#[cfg(windows)]
mod surface;

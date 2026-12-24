#![cfg(windows)]
// Import the real production module rather than a copy; this short feedback
// loop tests DPAPI and crash/locking without building GPU/UI dependencies.
fn wide_path(path: &std::path::Path) -> Vec<u16> {
    use std::os::windows::ffi::OsStrExt;
    path.as_os_str().encode_wide().chain([0]).collect()
}
#[path = "../../../src/win/store.rs"]
mod store;

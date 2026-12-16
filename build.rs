use std::{env, fs, path::PathBuf, process::Command};

#[path = "src/version_resource.rs"]
mod version_resource;

fn main() {
    println!("cargo:rerun-if-changed=assets/buffer.rc");
    println!("cargo:rerun-if-changed=assets/buffer.ico");
    println!("cargo:rerun-if-changed=src/version_resource.rs");
    println!("cargo:rerun-if-env-changed=CLIP_WINDRES");
    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }

    let target = env::var("TARGET").expect("Cargo provides TARGET");
    let assets = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap()).join("assets");
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let version = env::var("CARGO_PKG_VERSION").expect("Cargo provides CARGO_PKG_VERSION");
    let script = out.join("buffer.rc");
    fs::write(
        &script,
        version_resource::render(
            &fs::read_to_string(assets.join("buffer.rc")).unwrap(),
            &version,
        )
        .expect("Clip version must be representable in VERSIONINFO"),
    )
    .expect("write generated Clip resource script");

    let object = match env::var("CARGO_CFG_TARGET_ENV").as_deref() {
        Ok("msvc") => {
            let object = out.join("buffer.res");
            let mut compiler =
                find_msvc_tools::find(&target, "rc.exe").unwrap_or_else(|| Command::new("rc.exe"));
            run(compiler
                .current_dir(&assets)
                .args(["/nologo", "/fo"])
                .arg(&object)
                .arg(&script));
            object
        }
        Ok("gnu") => {
            let object = out.join("buffer-res.o");
            let compile = |exe: &std::ffi::OsStr| {
                Command::new(exe)
                    .current_dir(&assets)
                    .arg("-i")
                    .arg(&script)
                    .args(["-O", "coff", "-o"])
                    .arg(&object)
                    .status()
            };
            let status = if let Some(exe) = env::var_os("CLIP_WINDRES") {
                compile(&exe)
            } else {
                let arch = target.split('-').next().unwrap();
                let prefixed = format!("{arch}-w64-mingw32-windres");
                match compile(prefixed.as_ref()) {
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                        compile("windres".as_ref())
                    }
                    result => result,
                }
            };
            assert!(
                status
                    .expect("run windres (set CLIP_WINDRES if not on PATH)")
                    .success(),
                "windres failed to compile Clip's version resource"
            );
            object
        }
        _ => panic!("unsupported Windows resource target: {target}"),
    };
    println!(
        "cargo:rustc-link-arg-bin=rust-clipboard={}",
        object.display()
    );
}

fn run(compiler: &mut Command) {
    assert!(
        compiler
            .status()
            .expect("run rc.exe from the Windows SDK")
            .success(),
        "rc.exe failed to compile Clip's version resource"
    );
}

use std::{fs, io, path::Path};

const WIN_V: &str = "use-clip-win-v-v1";

pub(super) fn allows_win_v(profile: &Path) -> bool {
    // Older versions treated a missing file as consent. Only positive consent
    // recorded by the current UI permits taking the system shortcut.
    fs::symlink_metadata(profile.join(WIN_V)).is_ok_and(|m| m.is_dir())
}

pub(super) fn set_win_v(profile: &Path, enabled: bool) -> io::Result<()> {
    let choice = profile.join(WIN_V);
    if enabled {
        fs::create_dir_all(profile)?;
        match fs::create_dir(&choice) {
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists && allows_win_v(profile) => Ok(()),
            result => result,
        }
    } else {
        match fs::remove_dir(&choice) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
            result => result,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_a_positive_choice_enables_win_v() -> io::Result<()> {
        let path = std::env::temp_dir().join(format!("native-clip-consent-{}", std::process::id()));
        fs::create_dir(&path)?;
        assert!(!allows_win_v(&path));
        fs::write(path.join("keep-system-win-v"), b"")?;
        assert!(!allows_win_v(&path));
        fs::write(path.join(WIN_V), b"malformed")?;
        assert!(!allows_win_v(&path));
        assert!(set_win_v(&path, true).is_err());
        fs::remove_file(path.join(WIN_V))?;
        set_win_v(&path, true)?;
        set_win_v(&path, true)?;
        assert!(allows_win_v(&path));
        set_win_v(&path, false)?;
        set_win_v(&path, false)?;
        assert!(!allows_win_v(&path));
        assert!(path.join("keep-system-win-v").is_file());
        fs::remove_file(path.join("keep-system-win-v"))?;
        fs::remove_dir(path)?;
        Ok(())
    }
}

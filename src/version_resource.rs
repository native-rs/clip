use std::fmt::Write as _;

/// Turn the package SemVer into both formats expected by Windows version resources.
pub(crate) fn render(template: &str, version: &str) -> Result<String, &'static str> {
    if version.is_empty()
        || !version
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b".+-".contains(&c))
    {
        return Err("unsupported characters in Cargo package version");
    }
    let mut core = version.split(['-', '+']).next().unwrap_or("").split('.');
    let mut fixed = String::new();
    for _ in 0..3 {
        let n = core
            .next()
            .and_then(|p| p.parse::<u16>().ok())
            .ok_or("Cargo package major, minor and patch must fit Windows 16-bit version fields")?;
        write!(fixed, "{n},").unwrap();
    }
    if core.next().is_some() {
        return Err("expected three Cargo package version fields");
    }
    fixed.push('0');
    Ok(template
        .replace("@VERSION_FIXED@", &fixed)
        .replace("@VERSION_TEXT@", version))
}

#[cfg(test)]
mod tests {
    use super::*;
    const TEMPLATE: &str = include_str!("../assets/buffer.rc");

    #[test]
    fn supplies_all_four_resource_metadata_fields() {
        let s = render(TEMPLATE, "0.9.5").unwrap();
        assert!(s.contains("FILEVERSION 0,9,5,0"));
        assert!(s.contains("PRODUCTVERSION 0,9,5,0"));
        assert!(s.contains("VALUE \"FileVersion\", \"0.9.5\""));
        assert!(s.contains("VALUE \"ProductVersion\", \"0.9.5\""));
        assert!(!s.contains("@VERSION_"));
    }

    #[test]
    fn prerelease_and_build_metadata_stay_in_text_not_numeric_fields() {
        let s = render(TEMPLATE, "12.34.56-beta.1+qa").unwrap();
        assert!(s.contains("FILEVERSION 12,34,56,0"));
        assert_eq!(s.matches("\"12.34.56-beta.1+qa\"").count(), 2);
    }

    #[test]
    fn refuses_bad_fields_instead_of_truncating_or_emitting_an_rc_directive() {
        for version in ["65536.0.0", "0.9", "0.9.5.0", "0.9.5\""] {
            assert!(render(TEMPLATE, version).is_err());
        }
    }
}

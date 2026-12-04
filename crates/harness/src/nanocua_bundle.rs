//! nanocua.app, the computer-use app Harness's agents drive (built from the
//! vendored `apps/nanocua`). It lives in `~/Applications`, where macOS's grants
//! follow it and where the user can open its window. It gets there from
//! `Harness.app/Contents/Resources/nanocua.app` when the engine starts with
//! computer use on, and only when none is there or the one there is older:
//! a newer copy (one a terminal graff installed, say) is never replaced.

use std::path::{Path, PathBuf};

const APP: &str = "nanocua.app";

/// `Contents/Resources` of the app bundle `exe` runs from
/// (`…/Contents/MacOS/<exe>`), or None outside a bundle.
pub fn resources_of(exe: &Path) -> Option<PathBuf> {
    let contents = exe.parent()?.parent()?;
    let macos = exe.parent()?.file_name()?;
    (macos == "MacOS"
        && contents.file_name()? == "Contents"
        && contents.parent()?.extension()? == "app")
        .then(|| contents.join("Resources"))
}

/// At engine start: put the bundled app in place when computer use is on.
/// Returns whether it installed one.
pub fn seed_on_start(enabled: bool, exe: &Path, applications: &Path) -> anyhow::Result<bool> {
    if !enabled {
        return Ok(false);
    }
    match resources_of(exe) {
        Some(resources) => seed(&resources, applications),
        None => Ok(false),
    }
}

/// The app's version from its Info.plist, as integers.
fn version_of(app: &Path) -> Option<Vec<u64>> {
    let output = std::process::Command::new("plutil")
        .args(["-extract", "CFBundleShortVersionString", "raw", "-o", "-"])
        .arg(app.join("Contents/Info.plist"))
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    crate::graff_bundle::parse_dotted(String::from_utf8_lossy(&output.stdout).trim())
}

/// Whether what's installed should give way: never for a newer app (one a
/// terminal graff installed from a later release, say), or for one whose
/// version can't be read.
pub fn should_seed(
    bundled: Option<&[u64]>,
    installed: Option<&[u64]>,
    has_installed: bool,
) -> bool {
    match (bundled, installed) {
        (_, _) if !has_installed => true,
        (Some(bundled), Some(installed)) => bundled > installed,
        _ => false,
    }
}

/// Puts the bundled app in `applications` when it's missing or older.
pub fn seed(resources: &Path, applications: &Path) -> anyhow::Result<bool> {
    let bundled = resources.join(APP);
    if !cfg!(target_os = "macos") || !bundled.is_dir() {
        return Ok(false);
    }
    let target = applications.join(APP);
    if !should_seed(
        version_of(&bundled).as_deref(),
        version_of(&target).as_deref(),
        target.exists(),
    ) {
        return Ok(false);
    }
    install(resources, applications)
}

/// Puts the `nanocua.app` in `from` into `applications`. A folder without one (a
/// tarball CI didn't sign) leaves any installed app alone. `ditto` keeps the
/// signature, which macOS's permissions are tied to.
pub fn install(from: &Path, applications: &Path) -> anyhow::Result<bool> {
    if !cfg!(target_os = "macos") {
        return Ok(false);
    }
    let source = from.join(APP);
    if !source.is_dir() {
        return Ok(false);
    }
    std::fs::create_dir_all(applications)?;
    let target = applications.join(APP);
    let staged = applications.join(".nanocua.app.new");
    let aside = applications.join(".nanocua.app.old");
    let _ = std::fs::remove_dir_all(&staged);
    let status = std::process::Command::new("ditto")
        .arg(&source)
        .arg(&staged)
        .status()?;
    anyhow::ensure!(status.success(), "couldn't copy nanocua.app");
    let _ = std::fs::remove_dir_all(&aside);
    let had_one = target.exists();
    if had_one {
        std::fs::rename(&target, &aside)?;
    }
    if let Err(error) = std::fs::rename(&staged, &target) {
        if had_one {
            let _ = std::fs::rename(&aside, &target);
        }
        return Err(error.into());
    }
    let _ = std::fs::remove_dir_all(&aside);
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_missing_or_older_app_is_replaced() {
        let (v1, v2): (&[u64], &[u64]) = (&[0, 302, 71], &[0, 302, 72]);
        assert!(should_seed(Some(v2), None, false));
        assert!(should_seed(None, None, false));
        assert!(should_seed(Some(v2), Some(v1), true));
        assert!(
            !should_seed(Some(v1), Some(v2), true),
            "a graff update got further"
        );
        assert!(!should_seed(Some(v1), Some(v1), true));
        assert!(
            !should_seed(Some(v2), None, true),
            "an unreadable app is left alone"
        );
        assert!(!should_seed(None, Some(v1), true));
    }

    #[cfg(target_os = "macos")]
    fn fake_app(folder: &Path, version: &str) {
        let contents = folder.join(APP).join("Contents");
        std::fs::create_dir_all(&contents).unwrap();
        std::fs::write(
            contents.join("Info.plist"),
            format!(
                r#"<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>{version}</string></dict></plist>"#
            ),
        )
        .unwrap();
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn a_tarball_replaces_the_installed_app_and_no_app_changes_nothing() {
        let unpacked = tempfile::tempdir().unwrap();
        let apps = tempfile::tempdir().unwrap();
        let target = apps.path().join("Apps");
        let installed = target.join(APP);

        assert!(!install(unpacked.path(), &target).unwrap());
        assert!(!installed.exists());

        fake_app(unpacked.path(), "1.0.0");
        assert!(install(unpacked.path(), &target).unwrap());
        assert_eq!(version_of(&installed), Some(vec![1, 0, 0]));

        fake_app(unpacked.path(), "2.0.0");
        assert!(install(unpacked.path(), &target).unwrap());
        assert_eq!(version_of(&installed), Some(vec![2, 0, 0]));
        assert!(!target.join(".nanocua.app.new").exists());
        assert!(!target.join(".nanocua.app.old").exists());

        // A later tarball with no app leaves the signed one in place.
        std::fs::remove_dir_all(unpacked.path().join(APP)).unwrap();
        assert!(!install(unpacked.path(), &target).unwrap());
        assert_eq!(version_of(&installed), Some(vec![2, 0, 0]));
    }

    #[test]
    fn the_bundle_is_found_from_the_running_program() {
        assert_eq!(
            resources_of(Path::new("/Apps/Harness.app/Contents/MacOS/harness-engine")),
            Some(PathBuf::from("/Apps/Harness.app/Contents/Resources"))
        );
        assert_eq!(
            resources_of(Path::new("/usr/local/bin/harness-engine")),
            None
        );
        assert_eq!(
            resources_of(Path::new("/target/debug/harness-engine")),
            None
        );
        assert_eq!(resources_of(Path::new("harness-engine")), None);
    }

    /// Harness's copy is numbered as upstream numbers it: the release it was
    /// cut from, plus commits after. A copy from a newer release (a terminal
    /// graff's) stays; an older one gives way. With computer use off, nothing
    /// is put in ~/Applications.
    #[cfg(target_os = "macos")]
    #[test]
    fn the_engine_seeds_its_copy_only_when_on_and_never_over_a_newer_one() {
        let root = tempfile::tempdir().unwrap();
        let exe = root
            .path()
            .join("Harness.app/Contents/MacOS/harness-engine");
        std::fs::create_dir_all(exe.parent().unwrap()).unwrap();
        std::fs::write(&exe, b"").unwrap();
        let resources = root.path().join("Harness.app/Contents/Resources");
        fake_app(&resources, "0.302.74.88.3");
        let apps = root.path().join("Applications");

        assert!(!seed_on_start(false, &exe, &apps).unwrap(), "off: nothing");
        assert!(!apps.join(APP).exists());
        assert!(seed_on_start(true, &exe, &apps).unwrap());
        assert_eq!(version_of(&apps.join(APP)), Some(vec![0, 302, 74, 88, 3]));
        assert!(
            !seed_on_start(true, &exe, &apps).unwrap(),
            "same version: untouched"
        );

        // The release it came after gives way; the next release doesn't.
        fake_app(&apps, "0.302.74.88");
        assert!(seed_on_start(true, &exe, &apps).unwrap());
        assert_eq!(version_of(&apps.join(APP)), Some(vec![0, 302, 74, 88, 3]));
        fake_app(&apps, "0.302.74.89");
        assert!(!seed_on_start(true, &exe, &apps).unwrap());
        assert_eq!(version_of(&apps.join(APP)), Some(vec![0, 302, 74, 89]));

        // A program outside a bundle (a dev build) seeds nothing.
        let loose = root.path().join("target/debug/harness-engine");
        assert!(!seed_on_start(true, &loose, &apps).unwrap());
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn starting_the_app_installs_its_nanocua_but_never_goes_backwards() {
        let resources = tempfile::tempdir().unwrap();
        let apps = tempfile::tempdir().unwrap();
        let installed = apps.path().join(APP);

        // A Harness build without one.
        assert!(!seed(resources.path(), apps.path()).unwrap());

        fake_app(resources.path(), "0.302.71");
        assert!(seed(resources.path(), apps.path()).unwrap());
        assert_eq!(version_of(&installed), Some(vec![0, 302, 71]));

        // Same version: nothing to do, so the signed copy isn't churned.
        assert!(!seed(resources.path(), apps.path()).unwrap());

        // A graff update moved it on: the older bundle doesn't win.
        fake_app(apps.path(), "0.302.90");
        assert!(!seed(resources.path(), apps.path()).unwrap());
        assert_eq!(version_of(&installed), Some(vec![0, 302, 90]));
    }
}

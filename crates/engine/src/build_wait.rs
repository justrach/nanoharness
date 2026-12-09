//! Explicit, per-run queue signals from `scripts/heavy-build.sh`.
//!
//! A wrapper creates `<pid>` containing its initial Unix-second timestamp only
//! while it is waiting for the shared build lock. No output/CPU heuristic can
//! establish this state. The private directory dies with the owning run.
//!
//! Before the marker, a wrapper also writes `<pid>.cmd`: the one-line command
//! it was asked to run, so the status can say what waits (#266). A wrapper
//! from before that writes no `.cmd`, and an engine from before it ignores the
//! file (its name is not a pid); either way the wait is still reported.

use std::path::Path;

/// A live wait: when the earliest waiter started, the command it runs when
/// its wrapper recorded one, and how many of the run's wrappers wait.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct BuildWait {
    pub(crate) since: i64,
    pub(crate) command: Option<String>,
    pub(crate) queued: u32,
}

/// Larger than any line the wrapper writes (160 characters of UTF-8).
const COMMAND_FILE_MAX_BYTES: u64 = 1024;

pub(crate) struct BuildWaitMonitor {
    directory: tempfile::TempDir,
}

impl BuildWaitMonitor {
    pub(crate) fn new() -> std::io::Result<Self> {
        Ok(Self {
            directory: tempfile::Builder::new()
                .prefix("harness-build-wait-")
                .tempdir()?,
        })
    }

    pub(crate) fn path(&self) -> &Path {
        self.directory.path()
    }

    #[cfg(test)]
    pub(crate) fn since(&self, now: i64) -> Option<i64> {
        self.wait(now).map(|wait| wait.since)
    }

    pub(crate) fn wait(&self, now: i64) -> Option<BuildWait> {
        // A run cannot need unbounded status work. The wrapper itself is small;
        // more than 64 simultaneously queued builds is already exceptional.
        let markers: Vec<(i64, u32, std::ffi::OsString)> = std::fs::read_dir(self.path())
            .ok()?
            .take(64)
            .filter_map(|entry| {
                let entry = entry.ok()?;
                if !entry.file_type().ok()?.is_file() || entry.metadata().ok()?.len() > 32 {
                    return None;
                }
                let name = entry.file_name();
                let pid = name.to_str()?.parse::<u32>().ok()?;
                if !process_alive(pid) {
                    return None;
                }
                let since = std::fs::read_to_string(entry.path())
                    .ok()?
                    .trim()
                    .parse::<i64>()
                    .ok()?;
                (since > 0 && since <= now).then_some((since, pid, name))
            })
            .collect();
        let (since, _, name) = markers
            .iter()
            .min_by_key(|(since, pid, _)| (*since, *pid))?
            .clone();
        let mut command_file = name;
        command_file.push(".cmd");
        Some(BuildWait {
            since,
            command: read_command(&self.path().join(command_file)),
            queued: u32::try_from(markers.len()).unwrap_or(u32::MAX),
        })
    }
}

/// The command a waiter recorded, or `None` for a missing, linked, oversized
/// or empty file.
fn read_command(path: &Path) -> Option<String> {
    let meta = std::fs::symlink_metadata(path).ok()?;
    if !meta.is_file() || meta.len() > COMMAND_FILE_MAX_BYTES {
        return None;
    }
    let bytes = std::fs::read(path).ok()?;
    harness_proto::build_wait::build_wait_command_text(&String::from_utf8_lossy(&bytes))
}

#[cfg(unix)]
fn process_alive(pid: u32) -> bool {
    if pid == 0 || pid > i32::MAX as u32 {
        return false;
    }
    // Signal zero checks existence without sending a signal. EPERM is also a
    // live process, although normally these wrappers belong to our own user.
    (unsafe { libc::kill(pid as i32, 0) == 0 })
        || std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
}

#[cfg(windows)]
fn process_alive(pid: u32) -> bool {
    use windows_sys::Win32::Foundation::CloseHandle;
    use windows_sys::Win32::System::Threading::{
        GetExitCodeProcess, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION,
    };
    if pid == 0 {
        return false;
    }
    unsafe {
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if process.is_null() {
            return false;
        }
        let mut exit_code = 0;
        let alive = GetExitCodeProcess(process, &mut exit_code) != 0 && exit_code == 259;
        CloseHandle(process);
        alive
    }
}

#[cfg(not(any(unix, windows)))]
fn process_alive(_: u32) -> bool {
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn build_wait_requires_an_explicit_live_marker_and_clears_on_acquisition() {
        let monitor = BuildWaitMonitor::new().unwrap();
        assert_eq!(monitor.since(1_000), None, "silence is not a queue signal");
        let marker = monitor.path().join(std::process::id().to_string());
        std::fs::write(&marker, "760\n").unwrap();
        assert_eq!(monitor.since(1_000), Some(760));
        assert_eq!(
            monitor.since(1_030),
            Some(760),
            "the wait's clock does not restart"
        );
        std::fs::remove_file(marker).unwrap();
        assert_eq!(monitor.since(1_030), None);
    }

    #[test]
    fn build_wait_ignores_dead_invalid_and_future_markers() {
        let monitor = BuildWaitMonitor::new().unwrap();
        for (name, value) in [("0", "1"), ("2147483647", "1"), ("not-a-pid", "1")] {
            std::fs::write(monitor.path().join(name), value).unwrap();
        }
        let own = monitor.path().join(std::process::id().to_string());
        for value in [
            "",
            "not-a-time",
            "-1",
            "0",
            "1001",
            "123456789012345678901234567890123456789",
        ] {
            std::fs::write(&own, value).unwrap();
            assert_eq!(monitor.since(1_000), None, "invalid marker {value:?}");
        }
    }

    #[test]
    fn build_wait_is_run_scoped_and_uses_earliest_wait() {
        let first = BuildWaitMonitor::new().unwrap();
        let second = BuildWaitMonitor::new().unwrap();
        let pid = std::process::id();
        std::fs::write(first.path().join(pid.to_string()), "800").unwrap();
        std::fs::write(first.path().join(format!("0{pid}")), "700").unwrap();
        assert_eq!(first.since(1_000), Some(700));
        assert_eq!(second.since(1_000), None);
        let retired = first.path().to_path_buf();
        drop(first);
        assert!(
            !retired.exists(),
            "retiring a run removes even orphaned markers"
        );
    }

    #[cfg(unix)]
    #[test]
    fn build_wait_does_not_follow_marker_symlinks() {
        let monitor = BuildWaitMonitor::new().unwrap();
        let target = tempfile::NamedTempFile::new().unwrap();
        std::fs::write(target.path(), "760").unwrap();
        std::os::unix::fs::symlink(
            target.path(),
            monitor.path().join(std::process::id().to_string()),
        )
        .unwrap();
        assert_eq!(monitor.since(1_000), None);
    }

    #[test]
    fn build_wait_names_the_earliest_waiters_command_and_counts_waiters() {
        let monitor = BuildWaitMonitor::new().unwrap();
        let pid = std::process::id();
        let first = pid.to_string();
        let second = format!("0{pid}");
        std::fs::write(monitor.path().join(&first), "800").unwrap();
        std::fs::write(monitor.path().join(&second), "700").unwrap();
        std::fs::write(
            monitor.path().join(format!("{first}.cmd")),
            "cargo test -p synthetic-later\n",
        )
        .unwrap();
        // The earliest waiter recorded no command yet: the wait is still live.
        assert_eq!(
            monitor.wait(1_000),
            Some(BuildWait {
                since: 700,
                command: None,
                queued: 2
            })
        );
        std::fs::write(
            monitor.path().join(format!("{second}.cmd")),
            "  zig build test -Dtest-filter=synthetic\nignored second line\n",
        )
        .unwrap();
        assert_eq!(
            monitor.wait(1_000),
            Some(BuildWait {
                since: 700,
                command: Some("zig build test -Dtest-filter=synthetic".into()),
                queued: 2
            })
        );
        // A command file is never itself a waiter.
        std::fs::remove_file(monitor.path().join(&second)).unwrap();
        std::fs::remove_file(monitor.path().join(&first)).unwrap();
        assert_eq!(monitor.wait(1_000), None);
    }

    #[test]
    fn build_wait_ignores_oversized_and_empty_command_files() {
        let monitor = BuildWaitMonitor::new().unwrap();
        let pid = std::process::id().to_string();
        std::fs::write(monitor.path().join(&pid), "760").unwrap();
        let command = monitor.path().join(format!("{pid}.cmd"));
        for value in ["".to_string(), " \n".into(), "x".repeat(2_000)] {
            std::fs::write(&command, value).unwrap();
            assert_eq!(monitor.wait(1_000).unwrap().command, None);
        }
    }

    #[cfg(unix)]
    #[test]
    fn build_wait_does_not_follow_command_symlinks() {
        let monitor = BuildWaitMonitor::new().unwrap();
        let pid = std::process::id().to_string();
        std::fs::write(monitor.path().join(&pid), "760").unwrap();
        let target = tempfile::NamedTempFile::new().unwrap();
        std::fs::write(target.path(), "synthetic secret").unwrap();
        std::os::unix::fs::symlink(target.path(), monitor.path().join(format!("{pid}.cmd")))
            .unwrap();
        assert_eq!(monitor.wait(1_000).unwrap().command, None);
    }
}

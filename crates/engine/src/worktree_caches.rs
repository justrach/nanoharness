//! Build output in the worktrees this engine creates for chats.
//!
//! Two things, with the rules stated in [`harness_proto::worktree_caches`]:
//!
//! - **Idle sweep.** Build-output directories ([`BUILD_OUTPUT_DIRS`]) are
//!   removed from a worktree under the engine's worktrees root once it has
//!   been idle for `idle_days` (default [`DEFAULT_IDLE_DAYS`]). The engine
//!   runs it in the background at most once a day ([`Sweeper::spawn_daily`],
//!   stamped in `<data dir>/worktree-caches/last-sweep`), and on request
//!   (`SweepWorktreeCaches`). `HARNESS_WORKTREE_CACHE_SWEEP=0` turns the
//!   automatic sweep off; `HARNESS_WORKTREE_CACHE_SWEEP_DAYS` changes N.
//! - **Shared Zig cache.** A new worktree with a `build.zig` at its root or at
//!   `apps/<name>/build.zig` gets `.zig-cache` there as a symlink to
//!   `<data dir>/worktree-caches/zig/<repo key>`, one directory per repository
//!   (keyed by its git common dir), when git would ignore that symlink and no
//!   `.zig-cache` exists yet. Not on Windows. Zig's cache is content-addressed
//!   and locks its own files, so worktrees can share it; `zig-out` and Rust
//!   `target` stay per worktree. A shared cache is emptied (the directory
//!   stays, so links to it keep working) when every worktree linking to it is
//!   idle and nothing in it changed for `idle_days`.
//!
//! Safety: only `<root>/<repo>/<name>` directories that are linked git
//! worktrees are considered; symlinks are never followed (a symlink is never
//! build output, and removal never goes through one); a directory with a
//! tracked file, or one git does not ignore, is kept; anything that cannot be
//! checked keeps the worktree.

use std::collections::{BTreeMap, HashMap};
use std::path::{Component, Path, PathBuf};
use std::process::Stdio;
use std::sync::{Arc, Mutex, PoisonError, Weak};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use harness_proto::{
    BUILD_OUTPUT_DIRS, DEFAULT_IDLE_DAYS, SharedCacheResult, WorktreeCacheResult,
    WorktreeCacheSweep,
};
use sha2::{Digest, Sha256};

use crate::EngineError;

/// Turns the automatic sweep off when `0`, `false`, `no` or `off`.
pub const ENABLED_ENV: &str = "HARNESS_WORKTREE_CACHE_SWEEP";
/// Days a worktree must be idle (a whole number, at least 1).
pub const IDLE_DAYS_ENV: &str = "HARNESS_WORKTREE_CACHE_SWEEP_DAYS";

const DAY: Duration = Duration::from_secs(24 * 60 * 60);
/// The first automatic sweep waits for start-up to settle.
const FIRST_SWEEP_DELAY: Duration = Duration::from_secs(10 * 60);
/// How often the background task checks whether a day has passed.
const CHECK_INTERVAL: Duration = Duration::from_secs(60 * 60);
/// Entries looked at in one worktree before its activity counts as
/// unverifiable (and the worktree is kept).
const MAX_WALK_ENTRIES: usize = 2_000_000;
/// Entries looked at for recent writes inside one build-output directory or
/// shared cache before it counts as unverifiable.
const MAX_RECENT_PROBE_ENTRIES: usize = 200_000;

/// Why a worktree was kept, or that it was idle.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Verdict {
    Idle,
    Live,
    Recent,
    Unverified,
    NotWorktree,
}

impl Verdict {
    fn reason(self) -> Option<&'static str> {
        match self {
            Verdict::Idle => None,
            Verdict::Live => Some("live"),
            Verdict::Recent => Some("recent"),
            Verdict::Unverified => Some("unverified"),
            Verdict::NotWorktree => Some("not-a-worktree"),
        }
    }
}

/// The folders something live on this device is working in, or `None` when
/// that can't be known (then nothing is removed).
pub type LivePaths = Arc<dyn Fn() -> Option<Vec<PathBuf>> + Send + Sync>;

/// `<data dir>/worktree-caches`: the shared caches and the daily stamp.
pub fn caches_dir(data_dir: &Path) -> PathBuf {
    data_dir.join("worktree-caches")
}

fn shared_zig_root(data_dir: &Path) -> PathBuf {
    caches_dir(data_dir).join("zig")
}

fn stamp_path(data_dir: &Path) -> PathBuf {
    caches_dir(data_dir).join("last-sweep")
}

/// Whether the automatic sweep runs ([`ENABLED_ENV`]; on unless turned off).
pub fn enabled_from_env() -> bool {
    enabled_value(std::env::var(ENABLED_ENV).ok().as_deref())
}

fn enabled_value(value: Option<&str>) -> bool {
    value.is_none_or(|value| {
        !matches!(
            value.trim().to_ascii_lowercase().as_str(),
            "0" | "false" | "no" | "off"
        )
    })
}

/// N in "idle for N days" ([`IDLE_DAYS_ENV`], default [`DEFAULT_IDLE_DAYS`]).
pub fn idle_days_from_env() -> u32 {
    idle_days_value(std::env::var(IDLE_DAYS_ENV).ok().as_deref())
}

fn idle_days_value(value: Option<&str>) -> u32 {
    value
        .and_then(|value| value.trim().parse::<u32>().ok())
        .filter(|days| *days >= 1)
        .unwrap_or(DEFAULT_IDLE_DAYS)
}

/// Whether a day has passed since the last sweep recorded in `stamp`. A
/// missing or unreadable stamp, or one from the future, is due.
pub fn sweep_due(stamp: &Path, now: SystemTime) -> bool {
    let Some(last) = std::fs::read_to_string(stamp)
        .ok()
        .and_then(|raw| raw.trim().parse::<u64>().ok())
        .map(|ms| UNIX_EPOCH + Duration::from_millis(ms))
    else {
        return true;
    };
    match now.duration_since(last) {
        Ok(elapsed) => elapsed >= DAY,
        Err(_) => true,
    }
}

/// Record a sweep at `now`.
pub fn write_stamp(stamp: &Path, now: SystemTime) -> std::io::Result<()> {
    if let Some(parent) = stamp.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let ms = now
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis();
    let tmp = stamp.with_extension("tmp");
    std::fs::write(&tmp, ms.to_string())?;
    std::fs::rename(tmp, stamp)
}

/// What one sweep works on. Tests build it on tempdirs.
#[derive(Debug, Clone)]
pub struct SweepOptions {
    /// The engine's worktrees root; nothing outside it is touched.
    pub worktrees_root: PathBuf,
    /// The engine data dir (shared caches live under it).
    pub data_dir: PathBuf,
    pub idle_days: u32,
    pub now: SystemTime,
    pub dry_run: bool,
}

impl SweepOptions {
    fn idle(&self) -> Duration {
        DAY * self.idle_days.max(1)
    }

    fn cutoff(&self) -> SystemTime {
        self.now.checked_sub(self.idle()).unwrap_or(UNIX_EPOCH)
    }
}

/// The sweep, run synchronously. Callers on the runtime use [`Sweeper`].
pub fn sweep_blocking(
    options: &SweepOptions,
    live: &(dyn Fn() -> Option<Vec<PathBuf>> + Send + Sync),
) -> WorktreeCacheSweep {
    let mut report = WorktreeCacheSweep {
        dry_run: options.dry_run,
        idle_days: options.idle_days.max(1),
        ..Default::default()
    };
    let Ok(root) = canonicalize(&options.worktrees_root) else {
        return report;
    };
    if !is_real_dir(&root) {
        return report;
    }
    // Shared cache key → whether every worktree linking to it is idle.
    let mut linked: HashMap<String, bool> = HashMap::new();
    for repo_dir in sorted_children(&root) {
        if !is_real_dir(&repo_dir) {
            continue;
        }
        for worktree in sorted_children(&repo_dir) {
            if !is_real_dir(&worktree) {
                continue;
            }
            let (result, verdict) = sweep_worktree(&root, &worktree, options, live);
            for key in shared_cache_links(&worktree, &shared_zig_root(&options.data_dir)) {
                let idle = linked.entry(key).or_insert(true);
                *idle &= verdict == Verdict::Idle;
            }
            report.reclaimed_bytes += result.reclaimed_bytes;
            report.worktrees.push(result);
        }
    }
    let live_known = live().is_some();
    report.shared_caches = sweep_shared_caches(options, &linked, live_known);
    report.reclaimed_bytes += report
        .shared_caches
        .iter()
        .map(|cache| cache.reclaimed_bytes)
        .sum::<u64>();
    report
}

/// `path` resolved as [`std::fs::canonicalize`] does, in the plain form git,
/// chats and terminals use. On Windows `canonicalize` gives the verbatim form
/// (`\\?\C:\…`), which never compares equal to a plain path and shouldn't
/// reach a report. Every path this module compares goes through here, so
/// both sides of a comparison have the same form.
fn canonicalize(path: &Path) -> std::io::Result<PathBuf> {
    let resolved = std::fs::canonicalize(path)?;
    if !cfg!(windows) {
        return Ok(resolved);
    }
    Ok(match resolved.to_str().and_then(plain_drive_path) {
        Some(plain) => PathBuf::from(plain),
        None => resolved,
    })
}

/// The plain form of a verbatim drive path (`\\?\C:\x` → `C:\x`), or `None`
/// when there is none or Windows would read the plain form as a different
/// path (a part ending in `.` or space, or a device name such as `CON`).
/// UNC and device paths stay verbatim. A path left verbatim never matches a
/// plain one, so its worktree is kept.
fn plain_drive_path(text: &str) -> Option<&str> {
    let plain = text.strip_prefix(r"\\?\")?;
    let bytes = plain.as_bytes();
    if bytes.len() < 3 || !bytes[0].is_ascii_alphabetic() || bytes[1] != b':' || bytes[2] != b'\\' {
        return None;
    }
    let reads_differently = plain[3..].split('\\').any(|part| {
        let stem = part.split('.').next().unwrap_or(part).trim_end().as_bytes();
        let device = [&b"CON"[..], b"PRN", b"AUX", b"NUL", b"CONIN$", b"CONOUT$"]
            .iter()
            .any(|name| stem.eq_ignore_ascii_case(name))
            || (stem.len() == 4
                && (stem[..3].eq_ignore_ascii_case(b"COM")
                    || stem[..3].eq_ignore_ascii_case(b"LPT"))
                && stem[3].is_ascii_digit());
        part.ends_with(['.', ' ']) || device
    });
    (!reads_differently).then_some(plain)
}

/// `relative` with `/` between its parts: how git names paths, and how a
/// report lists removed directories on every platform. `None` when a part
/// isn't UTF-8.
fn relative_name(relative: &Path) -> Option<String> {
    let parts: Option<Vec<&str>> = relative
        .components()
        .map(|part| part.as_os_str().to_str())
        .collect();
    Some(parts?.join("/"))
}

/// `worktree` as a managed worktree: a real directory exactly two levels
/// under `root` (`<root>/<repo>/<name>`, no symlink on the way) whose `.git`
/// is a file, as in every linked worktree. `root` must come from
/// [`canonicalize`].
fn managed_worktree(root: &Path, worktree: &Path) -> Result<PathBuf, &'static str> {
    let canonical = canonicalize(worktree).map_err(|_| "unverified")?;
    let Ok(relative) = canonical.strip_prefix(root) else {
        return Err("outside-root");
    };
    let depth = relative
        .components()
        .filter(|c| matches!(c, Component::Normal(_)))
        .count();
    if depth != 2 || relative.components().count() != 2 {
        return Err("not-a-worktree");
    }
    // Canonicalizing resolves symlinks; the path asked about must already be
    // the real one, so a link inside the root can't stand in for a worktree.
    if !worktree.is_absolute() || !same_path(worktree, &canonical) || !is_real_dir(&canonical) {
        return Err("not-a-worktree");
    }
    match std::fs::symlink_metadata(canonical.join(".git")) {
        Ok(meta) if meta.file_type().is_file() => Ok(canonical),
        _ => Err("not-a-worktree"),
    }
}

fn same_path(a: &Path, b: &Path) -> bool {
    a.components().collect::<Vec<_>>() == b.components().collect::<Vec<_>>()
}

fn sweep_worktree(
    root: &Path,
    worktree: &Path,
    options: &SweepOptions,
    live: &(dyn Fn() -> Option<Vec<PathBuf>> + Send + Sync),
) -> (WorktreeCacheResult, Verdict) {
    let mut result = WorktreeCacheResult {
        path: worktree.to_string_lossy().into_owned(),
        ..Default::default()
    };
    let verdict = sweep_worktree_inner(root, worktree, options, live, &mut result);
    if result.kept.is_none() {
        result.kept = verdict.reason().map(str::to_string);
    }
    (result, verdict)
}

fn sweep_worktree_inner(
    root: &Path,
    worktree: &Path,
    options: &SweepOptions,
    live: &(dyn Fn() -> Option<Vec<PathBuf>> + Send + Sync),
    result: &mut WorktreeCacheResult,
) -> Verdict {
    let worktree = match managed_worktree(root, worktree) {
        Ok(path) => path,
        Err("unverified") => return Verdict::Unverified,
        Err(_) => return Verdict::NotWorktree,
    };
    match live_in(&worktree, root, live().as_deref()) {
        None => return Verdict::Unverified,
        Some(true) => return Verdict::Live,
        Some(false) => {}
    }
    let Some(facts) = git_facts(&worktree) else {
        return Verdict::Unverified;
    };
    if !same_path(&facts.toplevel, &worktree) {
        return Verdict::NotWorktree;
    }
    let cutoff = options.cutoff();
    match git_dir_recent(&facts.git_dir, cutoff) {
        Some(false) => {}
        Some(true) => return Verdict::Recent,
        None => return Verdict::Unverified,
    }
    let walk = match walk_worktree(&worktree, cutoff) {
        WalkOutcome::Recent => return Verdict::Recent,
        WalkOutcome::Unverified => return Verdict::Unverified,
        WalkOutcome::Quiet(candidates) => candidates,
    };
    if walk.is_empty() {
        result.kept = Some("nothing-to-remove".into());
        return Verdict::Idle;
    }
    let Some(candidates) = git_ignored_untracked(&worktree, &walk) else {
        return Verdict::Unverified;
    };
    if candidates.is_empty() {
        result.kept = Some("nothing-to-remove".into());
        return Verdict::Idle;
    }
    for candidate in &candidates {
        match recent_inside(&worktree.join(candidate), cutoff, 1) {
            Some(false) => {}
            Some(true) => return Verdict::Recent,
            None => return Verdict::Unverified,
        }
    }
    // Something may have started while the tree was walked.
    match live_in(&worktree, root, live().as_deref()) {
        None => return Verdict::Unverified,
        Some(true) => return Verdict::Live,
        Some(false) => {}
    }
    for candidate in candidates {
        let path = worktree.join(&candidate);
        // Re-check right before removal: still a real directory, still inside.
        if !is_real_dir(&path) || !path.starts_with(&worktree) {
            continue;
        }
        let bytes = disk_usage(&path);
        if !options.dry_run
            && let Err(error) = std::fs::remove_dir_all(&path)
        {
            tracing::warn!(path = %path.display(), %error, "could not remove build output");
            continue;
        }
        result.reclaimed_bytes += bytes;
        result.removed.push(
            relative_name(&candidate).unwrap_or_else(|| candidate.to_string_lossy().into_owned()),
        );
    }
    Verdict::Idle
}

/// Whether something live is in `worktree`: a live folder inside it, or one
/// that contains it while itself inside the worktrees root (a terminal in
/// `<root>/<repo>`). `None` when liveness is unknown.
fn live_in(worktree: &Path, root: &Path, live: Option<&[PathBuf]>) -> Option<bool> {
    let live = live?;
    Some(live.iter().any(|path| {
        let canonical = canonicalize(path).unwrap_or_else(|_| path.clone());
        [path, &canonical].into_iter().any(|path| {
            path.starts_with(worktree) || (worktree.starts_with(path) && path.starts_with(root))
        })
    }))
}

struct GitFacts {
    toplevel: PathBuf,
    git_dir: PathBuf,
    common_dir: PathBuf,
}

fn git(cwd: &Path) -> std::process::Command {
    let mut cmd = harness_adapters::login_shell_command("git").into_std();
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x08000000);
    }
    cmd.current_dir(cwd).stdin(Stdio::null());
    // Tests answer from their fixture's own config and ignore files only.
    #[cfg(test)]
    cmd.env("HOME", tests::NO_HOME)
        .env("XDG_CONFIG_HOME", tests::NO_HOME)
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .env_remove("GIT_INDEX_FILE");
    cmd
}

fn git_facts(worktree: &Path) -> Option<GitFacts> {
    let output = git(worktree)
        .args([
            "rev-parse",
            "--show-toplevel",
            "--git-dir",
            "--git-common-dir",
        ])
        .stderr(Stdio::null())
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let text = String::from_utf8(output.stdout).ok()?;
    let mut lines = text.lines().map(|line| {
        let path = PathBuf::from(line);
        let path = if path.is_absolute() {
            path
        } else {
            worktree.join(path)
        };
        canonicalize(&path).ok()
    });
    Some(GitFacts {
        toplevel: lines.next()??,
        git_dir: lines.next()??,
        common_dir: lines.next()??,
    })
}

/// Commits, checkouts and staging in the worktree show on its git dir.
fn git_dir_recent(git_dir: &Path, cutoff: SystemTime) -> Option<bool> {
    for name in ["HEAD", "index", "logs/HEAD"] {
        match std::fs::symlink_metadata(git_dir.join(name)) {
            Ok(meta) => {
                if changed_after(&meta, cutoff)? {
                    return Some(true);
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(_) => return None,
        }
    }
    Some(false)
}

/// The later of a file's modification and status-change times; `None` when
/// neither can be read.
fn changed_at(meta: &std::fs::Metadata) -> Option<SystemTime> {
    let modified = meta.modified().ok();
    #[cfg(unix)]
    let changed = {
        use std::os::unix::fs::MetadataExt as _;
        u64::try_from(meta.ctime())
            .ok()
            .map(|secs| UNIX_EPOCH + Duration::from_secs(secs))
    };
    #[cfg(not(unix))]
    let changed: Option<SystemTime> = None;
    match (modified, changed) {
        (Some(a), Some(b)) => Some(a.max(b)),
        (a, b) => a.or(b),
    }
}

fn changed_after(meta: &std::fs::Metadata, cutoff: SystemTime) -> Option<bool> {
    changed_at(meta).map(|at| at > cutoff)
}

enum WalkOutcome {
    Recent,
    Unverified,
    /// Nothing changed recently; these build-output directories (relative
    /// to the worktree, outside nested repositories) were found.
    Quiet(Vec<PathBuf>),
}

fn is_build_output_name(name: &std::ffi::OsStr) -> bool {
    name.to_str()
        .is_some_and(|name| BUILD_OUTPUT_DIRS.contains(&name))
}

/// Walk the worktree without following symlinks. Build-output directories are
/// collected, not entered; `.git` entries are not entered; any other entry
/// changed after `cutoff` makes the worktree recent.
fn walk_worktree(worktree: &Path, cutoff: SystemTime) -> WalkOutcome {
    let mut candidates = Vec::new();
    let mut seen = 0usize;
    // (relative path, inside a nested repository)
    let mut stack: Vec<(PathBuf, bool)> = vec![(PathBuf::new(), false)];
    while let Some((relative, nested)) = stack.pop() {
        let dir = worktree.join(&relative);
        let Ok(entries) = std::fs::read_dir(&dir) else {
            return WalkOutcome::Unverified;
        };
        let mut children = Vec::new();
        for entry in entries {
            let Ok(entry) = entry else {
                return WalkOutcome::Unverified;
            };
            children.push(entry.file_name());
        }
        let nested_here = nested
            || (!relative.as_os_str().is_empty() && children.iter().any(|name| name == ".git"));
        for name in children {
            seen += 1;
            if seen > MAX_WALK_ENTRIES {
                return WalkOutcome::Unverified;
            }
            let child = relative.join(&name);
            if relative.as_os_str().is_empty() && name == ".git" {
                continue;
            }
            let Ok(meta) = std::fs::symlink_metadata(worktree.join(&child)) else {
                return WalkOutcome::Unverified;
            };
            let kind = meta.file_type();
            if kind.is_symlink() && is_build_output_name(&name) {
                // A shared-cache link (or a link someone else made): never
                // build output, never followed.
                continue;
            }
            if kind.is_dir() && is_build_output_name(&name) {
                if !nested_here {
                    candidates.push(child);
                }
                continue;
            }
            match changed_after(&meta, cutoff) {
                Some(false) => {}
                Some(true) => return WalkOutcome::Recent,
                None => return WalkOutcome::Unverified,
            }
            if kind.is_dir() && name != ".git" {
                stack.push((child, nested_here));
            }
        }
    }
    candidates.sort();
    WalkOutcome::Quiet(candidates)
}

/// The candidates git ignores and that hold no tracked file. `None` when git
/// can't answer.
fn git_ignored_untracked(worktree: &Path, candidates: &[PathBuf]) -> Option<Vec<PathBuf>> {
    // check-ignore reads its paths as patterns and has no literal mode, so
    // a path with glob characters is kept rather than asked about.
    let (candidates, names): (Vec<PathBuf>, Vec<String>) = candidates
        .iter()
        .filter_map(|path| {
            let name = relative_name(path)?;
            (!name.contains(['*', '?', '[', '\\'])).then(|| (path.clone(), name))
        })
        .unzip();
    if names.is_empty() {
        return Some(Vec::new());
    }
    // Tracked files under any candidate.
    let mut ls = git(worktree);
    ls.args(["--literal-pathspecs", "ls-files", "-z", "--"])
        .args(&names);
    let output = ls.stderr(Stdio::null()).output().ok()?;
    if !output.status.success() {
        return None;
    }
    let tracked: Vec<&[u8]> = output
        .stdout
        .split(|b| *b == 0)
        .filter(|p| !p.is_empty())
        .collect();
    // Ignored, asked as directories (git matches `dir/` patterns only then).
    let mut check = git(worktree);
    check
        .args(["check-ignore", "-z", "--stdin"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    let mut child = check.spawn().ok()?;
    {
        use std::io::Write as _;
        let mut stdin = child.stdin.take()?;
        for name in &names {
            stdin.write_all(name.as_bytes()).ok()?;
            stdin.write_all(b"/\0").ok()?;
        }
    }
    let output = child.wait_with_output().ok()?;
    // 0: some ignored, 1: none ignored, anything else: an error.
    match output.status.code() {
        Some(0) | Some(1) => {}
        _ => return None,
    }
    let ignored: Vec<String> = output
        .stdout
        .split(|b| *b == 0)
        .filter(|p| !p.is_empty())
        .filter_map(|p| std::str::from_utf8(p).ok())
        .map(|p| p.trim_end_matches('/').to_string())
        .collect();
    Some(
        candidates
            .iter()
            .zip(&names)
            .filter(|(_, name)| ignored.iter().any(|ignored| ignored == *name))
            .filter(|(_, name)| {
                let prefix = format!("{name}/");
                !tracked
                    .iter()
                    .any(|path| *path == name.as_bytes() || path.starts_with(prefix.as_bytes()))
            })
            .map(|(candidate, _)| candidate.clone())
            .collect(),
    )
}

/// Whether `dir` or anything up to `depth` levels in changed after `cutoff`
/// (a build writing there now). `None` when it can't be read.
fn recent_inside(dir: &Path, cutoff: SystemTime, depth: usize) -> Option<bool> {
    let meta = std::fs::symlink_metadata(dir).ok()?;
    if changed_after(&meta, cutoff)? {
        return Some(true);
    }
    let mut seen = 0usize;
    let mut stack = vec![(dir.to_path_buf(), 0usize)];
    while let Some((dir, level)) = stack.pop() {
        for entry in std::fs::read_dir(&dir).ok()? {
            let entry = entry.ok()?;
            seen += 1;
            if seen > MAX_RECENT_PROBE_ENTRIES {
                return None;
            }
            let meta = std::fs::symlink_metadata(entry.path()).ok()?;
            if changed_after(&meta, cutoff)? {
                return Some(true);
            }
            if meta.file_type().is_dir() && level + 1 < depth {
                stack.push((entry.path(), level + 1));
            }
        }
    }
    Some(false)
}

/// Bytes on disk under `path`, symlinks not followed.
fn disk_usage(path: &Path) -> u64 {
    let mut total = 0u64;
    let mut stack = vec![path.to_path_buf()];
    while let Some(next) = stack.pop() {
        let Ok(meta) = std::fs::symlink_metadata(&next) else {
            continue;
        };
        total += allocated(&meta);
        if meta.file_type().is_dir()
            && let Ok(entries) = std::fs::read_dir(&next)
        {
            stack.extend(entries.flatten().map(|entry| entry.path()));
        }
    }
    total
}

fn allocated(meta: &std::fs::Metadata) -> u64 {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt as _;
        meta.blocks() * 512
    }
    #[cfg(not(unix))]
    {
        if meta.file_type().is_file() {
            meta.len()
        } else {
            0
        }
    }
}

fn is_real_dir(path: &Path) -> bool {
    std::fs::symlink_metadata(path).is_ok_and(|meta| meta.file_type().is_dir())
}

fn sorted_children(dir: &Path) -> Vec<PathBuf> {
    let mut children: Vec<PathBuf> = std::fs::read_dir(dir)
        .map(|entries| entries.flatten().map(|entry| entry.path()).collect())
        .unwrap_or_default();
    children.sort();
    children
}

// ── shared Zig caches ───────────────────────────────────────────────────────

/// Where a `build.zig` may sit for its `.zig-cache` to be shared, relative to
/// the worktree: the root and `apps/<name>/`.
pub fn zig_project_dirs(worktree: &Path) -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    let has_build = |dir: &Path| {
        std::fs::symlink_metadata(worktree.join(dir).join("build.zig"))
            .is_ok_and(|meta| meta.file_type().is_file())
    };
    if has_build(Path::new("")) {
        dirs.push(PathBuf::new());
    }
    if is_real_dir(&worktree.join("apps")) {
        for app in sorted_children(&worktree.join("apps")) {
            let Some(name) = app.file_name() else {
                continue;
            };
            let relative = Path::new("apps").join(name);
            if is_real_dir(&app) && has_build(&relative) {
                dirs.push(relative);
            }
        }
    }
    dirs
}

/// The shared cache directory name for a repository: its git common dir,
/// hashed.
fn shared_cache_key(common_dir: &Path) -> String {
    let digest = Sha256::digest(common_dir.to_string_lossy().as_bytes());
    digest.iter().take(8).map(|b| format!("{b:02x}")).collect()
}

/// Keys of the shared caches `worktree`'s `.zig-cache` links point at.
fn shared_cache_links(worktree: &Path, shared_root: &Path) -> Vec<String> {
    let shared_root = canonicalize(shared_root).unwrap_or_else(|_| shared_root.into());
    let mut keys = Vec::new();
    let mut dirs = vec![PathBuf::new()];
    if is_real_dir(&worktree.join("apps")) {
        dirs.extend(
            sorted_children(&worktree.join("apps"))
                .into_iter()
                .filter_map(|app| app.file_name().map(|n| Path::new("apps").join(n))),
        );
    }
    for dir in dirs {
        let Ok(target) = std::fs::read_link(worktree.join(&dir).join(".zig-cache")) else {
            continue;
        };
        if let Ok(rest) = target.strip_prefix(&shared_root)
            && let Some(Component::Normal(key)) = rest.components().next()
        {
            keys.push(key.to_string_lossy().into_owned());
        }
    }
    keys
}

/// Give a new worktree's Zig projects the repository's shared `.zig-cache`.
/// Returns the links made, relative to the worktree. Never fails the caller.
pub fn link_shared_zig_caches(data_dir: &Path, worktree: &Path) -> Vec<PathBuf> {
    if cfg!(windows) {
        return Vec::new();
    }
    let dirs = zig_project_dirs(worktree);
    if dirs.is_empty() {
        return Vec::new();
    }
    let Some(facts) = git_facts(worktree) else {
        return Vec::new();
    };
    let shared_root = shared_zig_root(data_dir);
    let shared = shared_root.join(shared_cache_key(&facts.common_dir));
    let mut linked = Vec::new();
    for dir in dirs {
        let relative = dir.join(".zig-cache");
        let path = worktree.join(&relative);
        if std::fs::symlink_metadata(&path).is_ok() {
            continue;
        }
        let Some(name) = relative.to_str().map(|s| s.replace('\\', "/")) else {
            continue;
        };
        if name.contains(['*', '?', '[']) {
            continue;
        }
        if git_tracks(worktree, &name) != Some(false) || git_ignores(worktree, &name) != Some(true)
        {
            continue;
        }
        if let Err(error) = std::fs::create_dir_all(&shared) {
            tracing::warn!(%error, "could not create the shared Zig cache");
            return linked;
        }
        #[cfg(unix)]
        let made = std::os::unix::fs::symlink(&shared, &path);
        #[cfg(not(unix))]
        let made: std::io::Result<()> = Err(std::io::ErrorKind::Unsupported.into());
        if let Err(error) = made {
            tracing::warn!(path = %path.display(), %error, "could not link the shared Zig cache");
            continue;
        }
        // The link itself must be ignored, or it would show as a change.
        if git_ignores(worktree, &name) != Some(true) {
            let _ = std::fs::remove_file(&path);
            continue;
        }
        linked.push(relative);
    }
    linked
}

/// Whether git tracks `name` or anything under it.
fn git_tracks(worktree: &Path, name: &str) -> Option<bool> {
    let output = git(worktree)
        .args(["--literal-pathspecs", "ls-files", "-z", "--", name])
        .stderr(Stdio::null())
        .output()
        .ok()?;
    output
        .status
        .success()
        .then(|| output.stdout.iter().any(|b| *b != 0))
}

/// Whether git ignores `name` as a file (a symlink is one to git).
fn git_ignores(worktree: &Path, name: &str) -> Option<bool> {
    let status = git(worktree)
        .args(["check-ignore", "-q", "--", name])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .ok()?;
    match status.code() {
        Some(0) => Some(true),
        Some(1) => Some(false),
        _ => None,
    }
}

/// Empty each shared cache no busy worktree links to and nothing wrote to
/// for `idle_days`. The directory stays so links keep resolving.
fn sweep_shared_caches(
    options: &SweepOptions,
    linked: &HashMap<String, bool>,
    live_known: bool,
) -> Vec<SharedCacheResult> {
    let shared_root = shared_zig_root(&options.data_dir);
    if !is_real_dir(&shared_root) {
        return Vec::new();
    }
    let cutoff = options.cutoff();
    let mut results = Vec::new();
    for cache in sorted_children(&shared_root) {
        if !is_real_dir(&cache) {
            continue;
        }
        let key = cache
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        let mut result = SharedCacheResult {
            path: cache.to_string_lossy().into_owned(),
            ..Default::default()
        };
        let busy = if !live_known {
            Some("unverified")
        } else if linked.get(&key) == Some(&false) {
            Some("in-use")
        } else {
            match recent_inside(&cache, cutoff, 2) {
                Some(false) => None,
                Some(true) => Some("recent"),
                None => Some("unverified"),
            }
        };
        if let Some(reason) = busy {
            result.kept = Some(reason.into());
            results.push(result);
            continue;
        }
        for entry in sorted_children(&cache) {
            let Ok(meta) = std::fs::symlink_metadata(&entry) else {
                continue;
            };
            let bytes = disk_usage(&entry);
            if !options.dry_run {
                let removed = if meta.file_type().is_dir() {
                    std::fs::remove_dir_all(&entry)
                } else {
                    // A file or a link: the entry itself, never a target.
                    std::fs::remove_file(&entry)
                };
                if let Err(error) = removed {
                    tracing::warn!(path = %entry.display(), %error, "could not empty the shared Zig cache");
                    continue;
                }
            }
            result.reclaimed_bytes += bytes;
        }
        if result.reclaimed_bytes == 0 {
            result.kept = Some("nothing-to-remove".into());
        }
        results.push(result);
    }
    results
}

// ── running it in the engine ────────────────────────────────────────────────

type SweepLocks = Mutex<BTreeMap<PathBuf, Weak<Mutex<()>>>>;
static SWEEPS: std::sync::OnceLock<SweepLocks> = std::sync::OnceLock::new();

/// One sweep per worktrees root at a time, across every engine in the process.
fn sweep_lock(root: &Path) -> Arc<Mutex<()>> {
    let mut locks = SWEEPS
        .get_or_init(Default::default)
        .lock()
        .unwrap_or_else(PoisonError::into_inner);
    locks.retain(|_, lock| lock.strong_count() > 0);
    if let Some(lock) = locks.get(root).and_then(Weak::upgrade) {
        return lock;
    }
    let lock = Arc::new(Mutex::new(()));
    locks.insert(root.to_path_buf(), Arc::downgrade(&lock));
    lock
}

/// The engine's sweep: its worktrees root, data dir and liveness.
#[derive(Clone)]
pub struct Sweeper {
    worktrees_root: PathBuf,
    data_dir: PathBuf,
    idle_days: u32,
    live: LivePaths,
}

impl Sweeper {
    pub fn new(
        worktrees_root: PathBuf,
        data_dir: PathBuf,
        idle_days: u32,
        live: LivePaths,
    ) -> Self {
        Self {
            worktrees_root,
            data_dir,
            idle_days: idle_days.max(1),
            live,
        }
    }

    /// The sweep for this engine's repos and live sessions.
    pub fn for_engine(
        repos: &crate::Repos,
        sessions: crate::SessionsEngine,
        terminals: crate::Terminals,
        previews: Option<crate::preview_bridge::PreviewService>,
        workspace: crate::WorkspaceHost,
    ) -> Self {
        let live: LivePaths = Arc::new(move || {
            engine_live_paths(&sessions, &terminals, previews.as_ref(), &workspace)
        });
        Self::new(
            repos.worktrees_root().to_path_buf(),
            repos.data_dir().to_path_buf(),
            idle_days_from_env(),
            live,
        )
    }

    /// Run one sweep on a background-priority thread. A second sweep of the
    /// same root while one runs is refused rather than queued.
    pub async fn sweep(&self, dry_run: bool) -> Result<WorktreeCacheSweep, EngineError> {
        let options = SweepOptions {
            worktrees_root: self.worktrees_root.clone(),
            data_dir: self.data_dir.clone(),
            idle_days: self.idle_days,
            now: SystemTime::now(),
            dry_run,
        };
        let live = self.live.clone();
        let (tx, rx) = tokio::sync::oneshot::channel();
        std::thread::Builder::new()
            .name("worktree-cache-sweep".into())
            .spawn(move || {
                lower_thread_priority();
                let key = canonicalize(&options.worktrees_root)
                    .unwrap_or_else(|_| options.worktrees_root.clone());
                let lock = sweep_lock(&key);
                let Ok(_guard) = lock.try_lock() else {
                    let _ = tx.send(Err(EngineError::Other(
                        "A worktree cache sweep is already running. Try again when it finishes."
                            .into(),
                    )));
                    return;
                };
                let report = sweep_blocking(&options, &*live);
                if !dry_run
                    && let Err(error) = write_stamp(&stamp_path(&options.data_dir), options.now)
                {
                    tracing::warn!(%error, "could not record the worktree cache sweep");
                }
                let _ = tx.send(Ok(report));
            })
            .map_err(|error| EngineError::Other(format!("worktree cache sweep: {error}")))?;
        rx.await
            .map_err(|_| EngineError::Other("worktree cache sweep stopped".into()))?
    }

    /// Sweep after start-up and then once a day while the engine runs.
    pub fn spawn_daily(self) -> tokio_util::task::AbortOnDropHandle<()> {
        tokio_util::task::AbortOnDropHandle::new(tokio::spawn(async move {
            tokio::time::sleep(FIRST_SWEEP_DELAY).await;
            loop {
                if sweep_due(&stamp_path(&self.data_dir), SystemTime::now()) {
                    match self.sweep(false).await {
                        Ok(report) if report.reclaimed_bytes > 0 => tracing::info!(
                            bytes = report.reclaimed_bytes,
                            worktrees = report
                                .worktrees
                                .iter()
                                .filter(|w| !w.removed.is_empty())
                                .count(),
                            "reclaimed build output from idle worktrees"
                        ),
                        Ok(_) => {}
                        Err(error) => tracing::debug!(%error, "worktree cache sweep skipped"),
                    }
                }
                tokio::time::sleep(CHECK_INTERVAL).await;
            }
        }))
    }
}

/// Folders something live on this device works in: chats with a run, a turn
/// or background work (by their last request's cwd, else the chat's cwd),
/// terminals (project actions and dev servers started from them included),
/// and preview servers. `None` when a live chat's folder can't be found.
pub fn engine_live_paths(
    sessions: &crate::SessionsEngine,
    terminals: &crate::Terminals,
    previews: Option<&crate::preview_bridge::PreviewService>,
    workspace: &crate::WorkspaceHost,
) -> Option<Vec<PathBuf>> {
    let mut paths = Vec::new();
    let chats = sessions.live_chat_cwds();
    let rows = if chats.iter().any(|(_, cwd)| cwd.is_none()) {
        workspace.read_chats().ok()?
    } else {
        Vec::new()
    };
    for (chat_id, cwd) in chats {
        let cwd = match cwd {
            Some(cwd) => cwd,
            None => rows.iter().find(|row| row.id == chat_id)?.cwd.clone()?,
        };
        paths.push(PathBuf::from(crate::repos::expand_home(&cwd)));
    }
    paths.extend(terminals.open_cwds());
    if let Some(previews) = previews {
        for service in &previews.catalog().subscribe().borrow().services {
            for cwd in [&service.cwd, &service.project_cwd] {
                if !cwd.is_empty() {
                    paths.push(PathBuf::from(cwd));
                }
            }
        }
    }
    Some(paths)
}

/// Background priority for the sweeping thread: it walks and deletes large
/// trees and should never compete with the person's work.
fn lower_thread_priority() {
    #[cfg(target_vendor = "apple")]
    // SAFETY: sets the calling thread's own QoS class; no pointers involved.
    unsafe {
        libc::pthread_set_qos_class_self_np(libc::qos_class_t::QOS_CLASS_BACKGROUND, 0);
    }
    #[cfg(target_os = "linux")]
    // SAFETY: on Linux PRIO_PROCESS with a thread id renices that one thread.
    unsafe {
        let tid = libc::syscall(libc::SYS_gettid) as libc::id_t;
        libc::setpriority(libc::PRIO_PROCESS, tid, 10);
    }
}

#[cfg(test)]
#[path = "worktree_caches_tests.rs"]
mod tests;

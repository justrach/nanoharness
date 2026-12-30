//! In-app download of a local model's weights (Settings › Agents › NanoAttention).
//!
//! A download is described by data (`ModelManifest`): where each part comes
//! from, the revision it is pinned to, the folder it lands in, and each
//! file's path, size and SHA-256. HTTP goes through `DownloadTransport` and
//! free space through `DiskProbe`, so tests run on an in-memory fake; the
//! real ones are `HttpTransport` and `VolumeProbe`.
//!
//! A file's bytes arrive in `<name>.part` and are hashed as they are
//! written; the file takes its final name only once the hash matched.
//! Status is read from the files' sizes and never hashes. What the files
//! can't say (paused, cancelled, or why it failed) is kept in
//! `<models root>/<model>.download.json`.
//!
//! The plan and its tests: `docs/test-plans/native-model-download.md`,
//! `model_download_tests.rs`, `model_download_net_tests.rs`.

use std::collections::{HashMap, HashSet};
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU8, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, SystemTime};

use async_trait::async_trait;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

/// Free space kept beyond the bytes still to fetch before a download starts.
pub const FREE_SPACE_MARGIN_BYTES: u64 = 2_000_000_000;

/// Default number of files downloaded concurrently for one model.
pub const DEFAULT_MAX_CONCURRENT_FILES: usize = 4;

/// Bytes one file writes between two looks at the free space. The first
/// chunk of every response is always checked.
const SPACE_CHECK_BYTES: u64 = 32 << 20;

/// Redirects followed for one file before giving up.
const MAX_REDIRECTS: usize = 5;

/// How much of a file is read between two looks at the stop flag while
/// hashing it from disk.
const HASH_BLOCK: u64 = 1 << 20;

/// One file of a part: its path inside the part's folder, and what the
/// finished file must be.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManifestFile {
    pub path: String,
    pub size: u64,
    /// Lowercase hex, 64 characters.
    pub sha256: String,
}

/// One repository's files and the folder (under the models root) they go to.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManifestPart {
    /// `weights` or `draft`.
    pub role: String,
    pub repo: String,
    pub revision: String,
    pub folder: String,
    /// Optional HTTPS directory URL (`https://.../`), overriding the
    /// `https://huggingface.co/<repo>/resolve/<revision>/` default.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base_url: Option<String>,
    pub files: Vec<ManifestFile>,
}

/// Everything one model's in-app download fetches.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelManifest {
    /// `NativeModelKind::as_str()` of the model, e.g. `qwen4`.
    pub model: String,
    pub parts: Vec<ManifestPart>,
}

/// Reads a manifest from JSON and checks it with `validate_manifest`.
pub fn parse_manifest(raw: &str) -> Result<ModelManifest, String> {
    let manifest: ModelManifest = serde_json::from_str(raw)
        .map_err(|e| format!("The download's manifest can't be read: {e}"))?;
    validate_manifest(&manifest)?;
    Ok(manifest)
}

/// Whether every part of `path` is a plain name: nothing absolute, no `..`
/// or `.`, no drive or root, no backslash, no NUL, and no empty part (so no
/// leading, doubled or trailing `/`).
fn stays_inside(path: &str) -> bool {
    !path.contains(['\\', '\0'])
        && path
            .split('/')
            .all(|seg| !seg.is_empty() && seg != "." && seg != "..")
        && Path::new(path)
            .components()
            .all(|part| matches!(part, Component::Normal(_)))
}

/// An address as a message or the restart record may show it: no user name
/// or password, no query (which can carry a signed token), no fragment.
fn redacted_address(address: &str) -> String {
    if let Ok(mut url) = reqwest::Url::parse(address) {
        let _ = url.set_username("");
        let _ = url.set_password(None);
        url.set_query(None);
        url.set_fragment(None);
        return url.to_string();
    }
    let bare = address.split(['?', '#']).next().unwrap_or(address);
    match bare.split_once("://") {
        Some((scheme, rest)) => {
            let authority_end = rest.find('/').unwrap_or(rest.len());
            let rest = match rest[..authority_end].rfind('@') {
                Some(at) => &rest[at + 1..],
                None => rest,
            };
            format!("{scheme}://{rest}")
        }
        None => bare.to_string(),
    }
}

/// Refuses two manifest files that land on one name, as a case-insensitive
/// volume sees it: the same path twice, a file and another's `.part`, a
/// file where another file's folder goes, two folders that differ only by
/// case, and a folder named as the restart record.
fn validate_destinations(manifest: &ModelManifest) -> Result<(), String> {
    let clash = |what: &str| {
        Err(format!(
            "The download's manifest writes two things to one place: {what}"
        ))
    };
    let record = format!("{}.download.json", manifest.model).to_lowercase();
    let mut folders: HashMap<String, &str> = HashMap::new();
    // Every name a file or its `.part` takes, and every folder, lowercased.
    let mut names: HashSet<String> = HashSet::new();
    let mut dirs: HashSet<String> = HashSet::new();
    for part in &manifest.parts {
        let folder = part.folder.to_lowercase();
        if folder == record || folder == format!("{record}.tmp") {
            return clash(&part.folder);
        }
        if let Some(seen) = folders.insert(folder.clone(), &part.folder)
            && seen != part.folder
        {
            return clash(&part.folder);
        }
        dirs.insert(folder.clone());
        for file in &part.files {
            let dest = format!("{folder}/{}", file.path.to_lowercase());
            let mut parent = folder.clone();
            let segments: Vec<&str> = file.path.split('/').collect();
            for seg in &segments[..segments.len().saturating_sub(1)] {
                parent = format!("{parent}/{}", seg.to_lowercase());
                dirs.insert(parent.clone());
            }
            let part_name = format!("{dest}.part");
            if !names.insert(dest) || !names.insert(part_name) {
                return clash(&format!("{}/{}", part.folder, file.path));
            }
        }
    }
    if let Some(both) = names.iter().find(|name| dirs.contains(*name)) {
        return clash(both);
    }
    Ok(())
}

/// Refuses a manifest that could write outside its folders or can't be
/// verified: a file path or folder that is absolute or has a `..` part, an
/// empty path, a hash that isn't 64 lowercase hex characters.
pub fn validate_manifest(manifest: &ModelManifest) -> Result<(), String> {
    // The model names the restart record's file.
    if manifest.model.is_empty()
        || manifest.model.starts_with('.')
        || manifest.model.contains(['/', '\\', '\0'])
    {
        return Err(format!(
            "The download's manifest names a model that can't name a file: {:?}",
            manifest.model
        ));
    }
    for part in &manifest.parts {
        if part.folder.is_empty() {
            return Err(format!(
                "The download's manifest has an empty folder name for {}.",
                part.repo
            ));
        }
        // One folder, directly under the models folder.
        if !stays_inside(&part.folder) || Path::new(&part.folder).components().count() != 1 {
            return Err(DownloadFailure::UnsafePath {
                path: part.folder.clone(),
            }
            .message());
        }
        if let Some(base) = part.base_url.as_deref() {
            let parsed = reqwest::Url::parse(base).ok();
            // A user name or password in the address would be sent to the
            // server and shown in messages: refused, and not repeated.
            let credentials = parsed
                .as_ref()
                .is_some_and(|url| !url.username().is_empty() || url.password().is_some());
            let valid = !credentials
                && parsed.is_some_and(|parsed| {
                    parsed.scheme() == "https"
                        && parsed.host_str().is_some()
                        && base.ends_with('/')
                        && parsed.query().is_none()
                        && parsed.fragment().is_none()
                });
            if !valid {
                let shown = if credentials {
                    redacted_address(base)
                } else {
                    base.to_string()
                };
                return Err(format!(
                    "The download's manifest has a baseUrl that isn't a plain HTTPS folder URL ending in '/': {shown:?}"
                ));
            }
        }
        for file in &part.files {
            if file.path.is_empty() {
                return Err(format!(
                    "The download's manifest has an empty file path in {}.",
                    part.repo
                ));
            }
            if !stays_inside(&file.path) {
                return Err(DownloadFailure::UnsafePath {
                    path: file.path.clone(),
                }
                .message());
            }
            let hex = file.sha256.len() == 64
                && file
                    .sha256
                    .bytes()
                    .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b));
            if !hex {
                return Err(format!(
                    "The download's manifest has no usable SHA-256 for {}: it must be 64 lowercase hex characters.",
                    file.path
                ));
            }
        }
    }
    validate_destinations(manifest)
}

/// The manifests this build ships. Only models listed here download in the
/// app; the others keep their browser link.
pub fn shipped_manifests() -> Vec<ModelManifest> {
    [
        include_str!("../manifests/qwen4.json"),
        include_str!("../manifests/glimmer.json"),
        include_str!("../manifests/glimmer_int8.json"),
    ]
    .into_iter()
    .filter_map(|raw| parse_manifest(raw).ok())
    .collect()
}

/// Where the real app keeps downloaded models: `~/.harness/models`, which
/// `discover_default_checkpoint_for` probes; under `data_dir` without a home.
pub fn default_models_root(data_dir: &Path) -> PathBuf {
    match std::env::var_os("HOME").filter(|home| !home.is_empty()) {
        Some(home) => PathBuf::from(home).join(".harness").join("models"),
        None => data_dir.join("models"),
    }
}

/// `https://huggingface.co/<repo>/resolve/<revision>/<path>`.
pub fn file_url(repo: &str, revision: &str, path: &str) -> String {
    format!("https://huggingface.co/{repo}/resolve/{revision}/{path}")
}

/// Uses `part.base_url` (`<base><path>`) when configured, else `file_url`.
pub fn part_file_url(part: &ManifestPart, path: &str) -> String {
    match part.base_url.as_deref() {
        Some(base) => format!("{base}{path}"),
        None => file_url(&part.repo, &part.revision, path),
    }
}

/// The `Range` header value that asks for a file from byte `from` on.
pub fn range_header(from: u64) -> String {
    format!("bytes={from}-")
}

/// What is on disk for one manifest file.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct FileOnDisk {
    /// The finished file's size, if it exists.
    pub final_size: Option<u64>,
    /// Whether the finished file's hash matched: `None` when not yet checked.
    pub final_verified: Option<bool>,
    /// The `.part` file's size, if it exists.
    pub part_size: Option<u64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FileAction {
    /// Finished and verified: nothing to do.
    Skip,
    /// All the bytes are there but unchecked: hash, then keep or refetch.
    Verify,
    /// Nothing usable on disk: fetch the whole file.
    Download,
    /// A partial `.part`: fetch the rest from byte `from`.
    Resume { from: u64 },
    /// What is there is wrong (size or hash): discard it and fetch again.
    Redownload,
}

/// What one file needs, from what is on disk.
pub fn plan_file(file: &ManifestFile, on_disk: FileOnDisk) -> FileAction {
    let wrong_final = match on_disk.final_size {
        Some(size) if size == file.size => match on_disk.final_verified {
            Some(true) => return FileAction::Skip,
            None => return FileAction::Verify,
            Some(false) => true,
        },
        Some(_) => true,
        None => false,
    };
    match on_disk.part_size {
        Some(part) if part > file.size => FileAction::Redownload,
        Some(part) if part > 0 && part == file.size => FileAction::Verify,
        Some(part) if part > 0 => FileAction::Resume { from: part },
        _ if wrong_final => FileAction::Redownload,
        _ => FileAction::Download,
    }
}

/// Bytes done and bytes total across every file of every part, each given
/// as `(bytes on disk, manifest size)`.
pub fn overall_progress(files: &[(u64, u64)]) -> (u64, u64) {
    files.iter().fold((0, 0), |(done, total), (have, size)| {
        (done + (*have).min(*size), total + size)
    })
}

/// A byte count as people read it, in decimal units with one decimal
/// place, rounded down (`protocol/desktop/model-download.json`).
pub fn format_size(bytes: u64) -> String {
    for (name, unit) in [("GB", 1_000_000_000u64), ("MB", 1_000_000), ("kB", 1_000)] {
        if bytes >= unit {
            return format!("{}.{} {name}", bytes / unit, bytes % unit / (unit / 10));
        }
    }
    if bytes == 1 {
        "1 byte".to_string()
    } else {
        format!("{bytes} bytes")
    }
}

/// Refuses to start when `free` is less than `remaining` plus
/// `FREE_SPACE_MARGIN_BYTES`.
pub fn check_free_space(free: u64, remaining: u64) -> Result<(), DownloadFailure> {
    if remaining == 0 {
        return Ok(());
    }
    let needed = remaining.saturating_add(FREE_SPACE_MARGIN_BYTES);
    if free >= needed {
        Ok(())
    } else {
        Err(DownloadFailure::DiskSpace { needed, free })
    }
}

/// Why a download stopped.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DownloadFailure {
    /// The server answered something other than 200 or 206.
    HttpStatus { file: String, status: u16 },
    /// A redirect led somewhere that isn't HTTPS.
    InsecureRedirect { file: String, location: String },
    /// The body ended before the file's size was reached.
    ShortBody {
        file: String,
        expected: u64,
        received: u64,
    },
    /// The finished bytes don't hash to the manifest's SHA-256.
    HashMismatch { file: String },
    /// The connection failed or dropped.
    Transport { file: String, detail: String },
    /// Reading or writing the destination failed.
    Io { file: String, detail: String },
    /// Not enough free space for what is left plus the margin.
    DiskSpace { needed: u64, free: u64 },
    /// A manifest path that would leave its folder.
    UnsafePath { path: String },
}

impl DownloadFailure {
    /// What failed and why, for the person reading the card.
    pub fn message(&self) -> String {
        match self {
            Self::HttpStatus { file, status } => {
                let meaning = match status {
                    401 | 403 => " (access refused)",
                    404 => " (not found)",
                    408 => " (the request timed out)",
                    429 => " (too many requests)",
                    500..=599 => " (server error)",
                    _ => "",
                };
                format!("Couldn't download {file}: the server answered HTTP {status}{meaning}.")
            }
            Self::InsecureRedirect { file, location } => {
                // A redirect's query can carry a signed token, and its user
                // part a password; the host and path are enough.
                let address = redacted_address(location);
                format!(
                    "Couldn't download {file}: the server redirected to {address}, which isn't HTTPS."
                )
            }
            Self::ShortBody {
                file,
                expected,
                received,
            } => format!(
                "Couldn't download all of {file}: the connection ended at {} of {}.",
                format_size(*received),
                format_size(*expected)
            ),
            Self::HashMismatch { file } => {
                format!("{file} didn't match its SHA-256 after downloading, so it was deleted.")
            }
            Self::Transport { file, detail } => format!("Couldn't download {file}: {detail}."),
            Self::Io { file, detail } => format!("Couldn't write {file}: {detail}."),
            Self::DiskSpace { needed, free } => format!(
                "Not enough disk space for this download: it needs {} and {} is free. Free {}, then download again.",
                format_size(*needed),
                format_size(*free),
                format_size(needed.saturating_sub(*free))
            ),
            Self::UnsafePath { path } => format!(
                "The download's manifest has a path that would leave the models folder: {path}"
            ),
        }
    }

    /// Whether trying again can succeed without the person changing
    /// something first.
    pub fn retryable(&self) -> bool {
        match self {
            Self::HttpStatus { status, .. } => matches!(status, 408 | 429 | 500..=599),
            Self::ShortBody { .. } | Self::HashMismatch { .. } | Self::Transport { .. } => true,
            Self::InsecureRedirect { .. }
            | Self::Io { .. }
            | Self::DiskSpace { .. }
            | Self::UnsafePath { .. } => false,
        }
    }
}

/// A response body, read a chunk at a time. `Ok(None)` is the end.
#[async_trait]
pub trait BodyStream: Send {
    async fn chunk(&mut self) -> Result<Option<Vec<u8>>, String>;
}

pub struct TransportResponse {
    pub status: u16,
    /// A redirect's `Location`. The transport never follows redirects
    /// itself; the downloader decides.
    pub location: Option<String>,
    pub body: Box<dyn BodyStream>,
}

/// One GET, optionally from a byte offset (`Range: bytes=<from>-`).
#[async_trait]
pub trait DownloadTransport: Send + Sync {
    async fn get(&self, url: &str, range_from: Option<u64>) -> Result<TransportResponse, String>;
}

pub trait DiskProbe: Send + Sync {
    /// Free bytes on the volume holding `path`.
    fn free_bytes(&self, path: &Path) -> Result<u64, String>;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DownloadState {
    NotDownloaded,
    Downloading,
    Paused,
    Verifying,
    Failed,
    Complete,
}

/// What the desktop client reads for one model's download.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelDownloadStatus {
    pub model: String,
    pub state: DownloadState,
    pub bytes_done: u64,
    pub bytes_total: u64,
    /// The manifest path being fetched or verified.
    pub current_file: Option<String>,
    /// The weights folder.
    pub destination: String,
    /// Set while `state` is `Failed`.
    pub error: Option<String>,
    /// Whether Retry can help; false while nothing has failed.
    pub retryable: bool,
}

pub type DownloadObserver = Arc<dyn Fn(&ModelDownloadStatus) + Send + Sync>;

/// What a running download was last told: keep going, pause, cancel, or abort
/// siblings after another file failed.
const RUN: u8 = 0;
const PAUSE: u8 = 1;
const CANCEL: u8 = 2;
const ABORT: u8 = 3;

/// One run of a model's download.
struct Job {
    id: u64,
    stop: AtomicU8,
    live: Mutex<Live>,
}

#[derive(Clone)]
struct Live {
    state: DownloadState,
    current_file: Option<String>,
    file_bytes: Vec<u64>,
    bytes_done: u64,
    /// Files currently in Downloading or Verifying: `(file_idx, state, path)`.
    active: Vec<(usize, DownloadState, String)>,
}

/// How a download last ended, when the files alone can't say. This is the
/// restart record's content.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "outcome", rename_all = "snake_case")]
enum Outcome {
    Paused,
    Cancelled,
    Failed { error: String, retryable: bool },
}

#[derive(Default)]
struct Slot {
    /// The run in progress, if any.
    job: Option<Arc<Job>>,
    /// How the last run ended; `None` until the record has been read.
    outcome: Option<Option<Outcome>>,
    /// Finished files whose hash matched in this process, with the size and
    /// modification time they had then.
    verified: HashMap<PathBuf, (u64, Option<SystemTime>)>,
    /// Held by a run while it touches the files, so a run started while
    /// another is still stopping waits for it.
    turn: Arc<tokio::sync::Mutex<()>>,
}

#[derive(Default)]
struct Shared {
    slots: HashMap<String, Slot>,
    next_job: u64,
}

/// Why a run ended before every file was there.
enum End {
    /// It was paused or cancelled.
    Stopped,
    Failed(DownloadFailure),
}

impl From<DownloadFailure> for End {
    fn from(failure: DownloadFailure) -> Self {
        End::Failed(failure)
    }
}

fn part_path_of(path: &Path) -> PathBuf {
    let mut name = path.file_name().unwrap_or_default().to_os_string();
    name.push(".part");
    path.with_file_name(name)
}

fn file_len(path: &Path) -> Option<u64> {
    std::fs::metadata(path)
        .ok()
        .filter(|meta| meta.is_file())
        .map(|meta| meta.len())
}

/// The size of the regular file at `path` itself: a link is not followed,
/// so a `.part` that is a link counts as no `.part`.
fn own_file_len(path: &Path) -> Option<u64> {
    std::fs::symlink_metadata(path)
        .ok()
        .filter(|meta| meta.file_type().is_file())
        .map(|meta| meta.len())
}

fn on_disk(final_path: &Path) -> FileOnDisk {
    FileOnDisk {
        final_size: file_len(final_path),
        final_verified: None,
        part_size: own_file_len(&part_path_of(final_path)),
    }
}

/// Opens `path` for writing without following a link at its name: with
/// `append`, an existing file; else created or emptied.
fn open_for_writing(path: &Path, append: bool) -> std::io::Result<std::fs::File> {
    let mut open = std::fs::OpenOptions::new();
    if append {
        open.append(true);
    } else {
        open.write(true).create(true).truncate(true);
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        open.custom_flags(libc::O_NOFOLLOW);
    }
    open.open(path)
}

/// Removes a link (or anything but a regular file) at a `.part`'s name, so
/// the bytes written next go into a file of the download's own. The link's
/// target is left as it is.
fn clear_foreign_part(path: &Path) -> std::io::Result<()> {
    match std::fs::symlink_metadata(path) {
        Ok(meta) if meta.file_type().is_symlink() => std::fs::remove_file(path),
        Ok(meta) if !meta.file_type().is_file() => Err(std::io::Error::other(format!(
            "{} is in the way and isn't a file",
            path.display()
        ))),
        _ => Ok(()),
    }
}

fn hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0xf) as usize] as char);
    }
    out
}

/// Downloads the models in `manifests` into folders under `models_root`.
pub struct ModelDownloader {
    models_root: PathBuf,
    manifests: Vec<ModelManifest>,
    transport: Arc<dyn DownloadTransport>,
    disk: Arc<dyn DiskProbe>,
    max_concurrent_files: usize,
    shared: Mutex<Shared>,
    observer: Mutex<Option<DownloadObserver>>,
    /// Serializes live progress updates with observer delivery so `bytes_done`
    /// never appears to go backwards across concurrent tasks.
    notify_lock: Mutex<()>,
    hashed: AtomicU64,
    /// How many runs have been started and not yet ended.
    running: tokio::sync::watch::Sender<usize>,
}

/// Ends a run however it ends: its slot is freed and `wait_idle` hears.
struct RunGuard {
    downloader: Arc<ModelDownloader>,
    model: String,
    job: u64,
}

impl Drop for RunGuard {
    fn drop(&mut self) {
        {
            let mut shared = self.downloader.lock();
            if let Some(slot) = shared.slots.get_mut(&self.model)
                && slot.job.as_ref().is_some_and(|job| job.id == self.job)
            {
                slot.job = None;
            }
        }
        self.downloader
            .running
            .send_modify(|n| *n = n.saturating_sub(1));
    }
}

impl ModelDownloader {
    pub fn new(
        models_root: PathBuf,
        manifests: Vec<ModelManifest>,
        transport: Arc<dyn DownloadTransport>,
        disk: Arc<dyn DiskProbe>,
    ) -> Self {
        Self {
            models_root,
            manifests,
            transport,
            disk,
            max_concurrent_files: DEFAULT_MAX_CONCURRENT_FILES,
            shared: Mutex::default(),
            observer: Mutex::new(None),
            notify_lock: Mutex::new(()),
            hashed: AtomicU64::new(0),
            running: tokio::sync::watch::channel(0).0,
        }
    }

    pub fn with_concurrency(mut self, max_concurrent_files: usize) -> Self {
        self.max_concurrent_files = max_concurrent_files.max(1);
        self
    }

    fn lock(&self) -> MutexGuard<'_, Shared> {
        self.shared.lock().unwrap_or_else(|p| p.into_inner())
    }

    fn manifest(&self, model: &str) -> Option<&ModelManifest> {
        self.manifests.iter().find(|m| m.model == model)
    }

    /// The run in progress for `model`, if any.
    fn job_of(&self, model: &str) -> Option<Arc<Job>> {
        self.lock()
            .slots
            .get(model)
            .and_then(|slot| slot.job.clone())
    }

    /// The weights folder: where the card says the download goes.
    fn destination(&self, manifest: &ModelManifest) -> String {
        let part = manifest
            .parts
            .iter()
            .find(|part| part.role == "weights")
            .or(manifest.parts.first());
        match part {
            Some(part) => self.models_root.join(&part.folder).display().to_string(),
            None => self.models_root.display().to_string(),
        }
    }

    /// The restart record: beside the models, one per model.
    fn record_path(&self, model: &str) -> PathBuf {
        self.models_root.join(format!("{model}.download.json"))
    }

    /// A missing or unreadable record is no record: the files then say
    /// what there is to say.
    fn read_record(&self, model: &str) -> Option<Outcome> {
        let raw = std::fs::read_to_string(self.record_path(model)).ok()?;
        serde_json::from_str(&raw).ok()
    }

    /// Writes the record through a temporary file and a rename, so a crash
    /// leaves the old record or the new one; `None` removes it.
    fn write_record(&self, model: &str, outcome: Option<&Outcome>) {
        let path = self.record_path(model);
        let Some(outcome) = outcome else {
            let _ = std::fs::remove_file(&path);
            return;
        };
        let Ok(raw) = serde_json::to_vec_pretty(outcome) else {
            return;
        };
        let tmp = path.with_extension("json.tmp");
        let written = std::fs::create_dir_all(&self.models_root)
            .and_then(|()| open_for_writing(&tmp, false))
            .and_then(|mut file| {
                file.write_all(&raw)?;
                file.sync_all()
            })
            .and_then(|()| std::fs::rename(&tmp, &path));
        if written.is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
    }

    fn outcome_of(&self, slot: &mut Slot, model: &str) -> Option<Outcome> {
        slot.outcome
            .get_or_insert_with(|| self.read_record(model))
            .clone()
    }

    fn disk_file_bytes(&self, manifest: &ModelManifest) -> Vec<u64> {
        manifest
            .parts
            .iter()
            .flat_map(|part| {
                part.files.iter().map(|file| {
                    let on = on_disk(&self.models_root.join(&part.folder).join(&file.path));
                    let have = if on.final_size == Some(file.size) {
                        file.size
                    } else {
                        on.part_size.unwrap_or(0)
                    };
                    have.min(file.size)
                })
            })
            .collect()
    }

    /// Bytes on disk, bytes in all, and whether every file is there under
    /// its final name with its size. Sizes only: nothing is hashed.
    fn disk_state(&self, manifest: &ModelManifest) -> (u64, u64, bool) {
        let mut files = Vec::new();
        let mut all_final = true;
        for part in &manifest.parts {
            for file in &part.files {
                let on = on_disk(&self.models_root.join(&part.folder).join(&file.path));
                let have = if on.final_size == Some(file.size) {
                    file.size
                } else {
                    all_final = false;
                    on.part_size.unwrap_or(0)
                };
                files.push((have, file.size));
            }
        }
        let (done, total) = overall_progress(&files);
        (done, total, all_final)
    }

    fn status_of(&self, manifest: &ModelManifest) -> ModelDownloadStatus {
        let total: u64 = manifest
            .parts
            .iter()
            .flat_map(|part| &part.files)
            .map(|file| file.size)
            .sum();
        let mut status = ModelDownloadStatus {
            model: manifest.model.clone(),
            state: DownloadState::NotDownloaded,
            bytes_done: 0,
            bytes_total: total,
            current_file: None,
            destination: self.destination(manifest),
            error: None,
            retryable: false,
        };
        // A manifest that could leave its folders is never read from disk.
        if validate_manifest(manifest).is_err() {
            return status;
        }
        let (job, outcome) = {
            let mut shared = self.lock();
            let slot = shared.slots.entry(manifest.model.clone()).or_default();
            (slot.job.clone(), self.outcome_of(slot, &manifest.model))
        };
        if let Some(job) = job {
            let live = job.live.lock().unwrap_or_else(|p| p.into_inner()).clone();
            status.bytes_done = live.bytes_done.min(total);
            // A stop that was asked for shows at once; the run ends after
            // the chunk in flight.
            match job.stop.load(Ordering::SeqCst) {
                PAUSE => status.state = DownloadState::Paused,
                CANCEL => status.state = DownloadState::NotDownloaded,
                _ => {
                    status.state = live.state;
                    status.current_file = live.current_file;
                }
            }
            return status;
        }
        let (done, _, all_final) = self.disk_state(manifest);
        status.bytes_done = done;
        if all_final {
            status.state = DownloadState::Complete;
            return status;
        }
        match outcome {
            Some(Outcome::Failed { error, retryable }) => {
                status.state = DownloadState::Failed;
                status.error = Some(error);
                status.retryable = retryable;
            }
            Some(Outcome::Cancelled) => {}
            Some(Outcome::Paused) => status.state = DownloadState::Paused,
            // No record: an engine that was killed part way left these bytes.
            None if done > 0 => status.state = DownloadState::Paused,
            None => {}
        }
        status
    }

    /// The download's state for `model`, from the files on disk and what
    /// this downloader is doing; `None` for a model with no manifest.
    /// Never hashes.
    pub fn status(&self, model: &str) -> Option<ModelDownloadStatus> {
        self.manifest(model).map(|m| self.status_of(m))
    }

    /// Every model with a manifest.
    pub fn statuses(&self) -> Vec<ModelDownloadStatus> {
        self.manifests.iter().map(|m| self.status_of(m)).collect()
    }

    fn known_manifest(&self, model: &str) -> Result<&ModelManifest, String> {
        self.manifest(model)
            .ok_or_else(|| format!("{model} has no in-app download."))
    }

    /// Starts, resumes or retries `model`'s download in the background and
    /// answers at once. A download already running is left as it is.
    pub fn start(self: &Arc<Self>, model: &str) -> Result<ModelDownloadStatus, String> {
        let manifest = self.known_manifest(model)?;
        validate_manifest(manifest)?;
        let runtime = tokio::runtime::Handle::try_current().map_err(|_| {
            format!("Couldn't start the {model} download: the engine isn't running.")
        })?;
        let job = {
            let mut shared = self.lock();
            shared.next_job += 1;
            let id = shared.next_job;
            let slot = shared.slots.entry(manifest.model.clone()).or_default();
            let running = slot
                .job
                .as_ref()
                .is_some_and(|job| job.stop.load(Ordering::SeqCst) == RUN);
            if running {
                None
            } else {
                // Nothing running, or a run that is stopping: this one
                // takes its place and waits its turn at the files.
                let file_bytes = self.disk_file_bytes(manifest);
                let bytes_done = file_bytes.iter().sum();
                let job = Arc::new(Job {
                    id,
                    stop: AtomicU8::new(RUN),
                    live: Mutex::new(Live {
                        state: DownloadState::Downloading,
                        current_file: None,
                        file_bytes,
                        bytes_done,
                        active: Vec::new(),
                    }),
                });
                slot.job = Some(job.clone());
                slot.outcome = Some(None);
                Some(job)
            }
        };
        let Some(job) = job else {
            return Ok(self.status_of(manifest));
        };
        // From here the files say how far it got; an engine killed now
        // comes back as paused, not as the last run's failure.
        self.write_record(model, None);
        self.running.send_modify(|n| *n += 1);
        let guard = RunGuard {
            downloader: self.clone(),
            model: manifest.model.clone(),
            job: job.id,
        };
        let (this, owned) = (self.clone(), manifest.clone());
        runtime.spawn(async move {
            this.run(&owned, &job).await;
            drop(guard);
        });
        Ok(self.status_of(manifest))
    }

    /// Stops after the chunk in flight and keeps what was fetched: `Paused`.
    pub fn pause(&self, model: &str) -> Result<ModelDownloadStatus, String> {
        let manifest = self.known_manifest(model)?;
        if let Some(job) = self.job_of(model) {
            // A cancel already asked for stands.
            let _ = job
                .stop
                .compare_exchange(RUN, PAUSE, Ordering::SeqCst, Ordering::SeqCst);
        }
        Ok(self.status_of(manifest))
    }

    /// Stops after the chunk in flight and returns to `NotDownloaded`. The
    /// `.part` files stay, so a later start continues from them.
    pub fn cancel(&self, model: &str) -> Result<ModelDownloadStatus, String> {
        let manifest = self.known_manifest(model)?;
        match self.job_of(model) {
            Some(job) => job.stop.store(CANCEL, Ordering::SeqCst),
            None => {
                // Paused or failed: forget that, keep the bytes.
                let state = self.status_of(manifest).state;
                if matches!(state, DownloadState::Paused | DownloadState::Failed) {
                    self.write_record(model, Some(&Outcome::Cancelled));
                    let mut shared = self.lock();
                    shared.slots.entry(model.to_string()).or_default().outcome =
                        Some(Some(Outcome::Cancelled));
                }
            }
        }
        Ok(self.status_of(manifest))
    }

    /// Resolves once no download is running.
    pub async fn wait_idle(&self) {
        let mut running = self.running.subscribe();
        while *running.borrow_and_update() != 0 {
            if running.changed().await.is_err() {
                return;
            }
        }
    }

    /// Bytes this downloader has hashed since it was made.
    pub fn hashed_bytes(&self) -> u64 {
        self.hashed.load(Ordering::SeqCst)
    }

    /// Hears every change of state, file or progress.
    pub fn set_observer(&self, observer: DownloadObserver) {
        *self.observer.lock().unwrap_or_else(|p| p.into_inner()) = Some(observer);
    }

    fn notify_locked(&self, manifest: &ModelManifest, _guard: &MutexGuard<'_, ()>) {
        let observer = self
            .observer
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .clone();
        if let Some(observer) = observer {
            observer(&self.status_of(manifest));
        }
    }

    fn notify(&self, manifest: &ModelManifest) {
        let guard = self.notify_lock.lock().unwrap_or_else(|p| p.into_inner());
        self.notify_locked(manifest, &guard);
    }

    fn enter_phase(
        &self,
        manifest: &ModelManifest,
        job: &Job,
        file_idx: usize,
        state: DownloadState,
        file: &str,
    ) {
        let guard = self.notify_lock.lock().unwrap_or_else(|p| p.into_inner());
        {
            let mut live = job.live.lock().unwrap_or_else(|p| p.into_inner());
            if let Some(entry) = live.active.iter_mut().find(|(idx, _, _)| *idx == file_idx) {
                entry.1 = state;
                entry.2 = file.to_string();
            } else {
                live.active.push((file_idx, state, file.to_string()));
            }
            live.state = state;
            live.current_file = Some(file.to_string());
        }
        self.notify_locked(manifest, &guard);
    }

    fn leave_phase(&self, manifest: &ModelManifest, job: &Job, file_idx: usize) {
        let guard = self.notify_lock.lock().unwrap_or_else(|p| p.into_inner());
        {
            let mut live = job.live.lock().unwrap_or_else(|p| p.into_inner());
            live.active.retain(|(idx, _, _)| *idx != file_idx);
            let fallback = live
                .active
                .iter()
                .find(|(_, state, _)| *state == DownloadState::Downloading)
                .or_else(|| live.active.first())
                .map(|(_, state, path)| (*state, path.clone()));
            if let Some((state, path)) = fallback {
                live.state = state;
                live.current_file = Some(path);
            }
        }
        self.notify_locked(manifest, &guard);
    }

    fn set_file_bytes(
        &self,
        manifest: &ModelManifest,
        job: &Job,
        file_idx: usize,
        bytes: u64,
        file_size: u64,
    ) {
        let guard = self.notify_lock.lock().unwrap_or_else(|p| p.into_inner());
        {
            let mut live = job.live.lock().unwrap_or_else(|p| p.into_inner());
            let clamped = bytes.min(file_size);
            let prev = live.file_bytes.get(file_idx).copied().unwrap_or(0);
            if let Some(slot) = live.file_bytes.get_mut(file_idx) {
                *slot = clamped;
            }
            live.bytes_done = live.bytes_done.saturating_sub(prev).saturating_add(clamped);
        }
        self.notify_locked(manifest, &guard);
    }

    fn keep_going(job: &Job) -> Result<(), End> {
        if job.stop.load(Ordering::SeqCst) == RUN {
            Ok(())
        } else {
            Err(End::Stopped)
        }
    }

    fn stamp(path: &Path) -> Option<(u64, Option<SystemTime>)> {
        let meta = std::fs::metadata(path).ok()?;
        Some((meta.len(), meta.modified().ok()))
    }

    /// Whether `path` is as it was when its hash matched in this process.
    fn known_verified(&self, model: &str, path: &Path) -> bool {
        let Some(stamp) = Self::stamp(path) else {
            return false;
        };
        let shared = self.lock();
        shared
            .slots
            .get(model)
            .and_then(|slot| slot.verified.get(path))
            == Some(&stamp)
    }

    fn remember_verified(&self, model: &str, path: &Path) {
        if let Some(stamp) = Self::stamp(path) {
            self.lock()
                .slots
                .entry(model.to_string())
                .or_default()
                .verified
                .insert(path.to_path_buf(), stamp);
        }
    }

    /// Whether run `id` is still `model`'s run: no later start replaced it.
    fn is_current(&self, model: &str, id: u64) -> bool {
        self.lock()
            .slots
            .get(model)
            .and_then(|slot| slot.job.as_ref())
            .is_some_and(|job| job.id == id)
    }

    /// Free space where `part`'s files are written, against what the whole
    /// download still needs plus the margin.
    fn check_space(&self, part: &ManifestPart, remaining: u64) -> Result<(), DownloadFailure> {
        if remaining == 0 {
            return Ok(());
        }
        let folder = self.models_root.join(&part.folder);
        let free = self
            .disk
            .free_bytes(&folder)
            .map_err(|detail| DownloadFailure::Io {
                file: folder.display().to_string(),
                detail: format!("its free space couldn't be read ({detail})"),
            })?;
        check_free_space(free, remaining)
    }

    /// What the running download still has to write, in all.
    fn remaining_of(manifest: &ModelManifest, job: &Job) -> u64 {
        let total: u64 = manifest
            .parts
            .iter()
            .flat_map(|part| &part.files)
            .map(|file| file.size)
            .sum();
        let done = job
            .live
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .bytes_done;
        total.saturating_sub(done)
    }

    /// Makes sure every folder from the models folder down to `dir` is a
    /// real folder, never a link to somewhere else, so nothing is written
    /// outside the models folder; with `create`, makes the missing ones.
    /// The models folder itself may be a link: that is where they go.
    fn real_folders(&self, dir: &Path, create: bool) -> Result<(), String> {
        if create {
            std::fs::create_dir_all(&self.models_root).map_err(|e| e.to_string())?;
        }
        let rel = dir
            .strip_prefix(&self.models_root)
            .map_err(|_| format!("{} isn't inside the models folder", dir.display()))?;
        let mut at = self.models_root.clone();
        for part in rel.components() {
            at.push(part);
            match std::fs::symlink_metadata(&at) {
                Ok(meta) if meta.file_type().is_symlink() => {
                    return Err(format!(
                        "{} is a link to another folder, and the download only writes inside the models folder; remove the link, or choose the folder it points to with Choose weights folder…",
                        at.display()
                    ));
                }
                Ok(meta) if meta.is_dir() => {}
                Ok(_) => return Err(format!("{} is a file, not a folder", at.display())),
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                    if !create {
                        return Ok(());
                    }
                    match std::fs::create_dir(&at) {
                        Ok(()) => {}
                        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                            // Made meanwhile by a file fetched beside this one.
                            let meta = std::fs::symlink_metadata(&at).map_err(|e| e.to_string())?;
                            if !meta.is_dir() || meta.file_type().is_symlink() {
                                return Err(format!("{} isn't a folder", at.display()));
                            }
                        }
                        Err(e) => return Err(e.to_string()),
                    }
                }
                Err(e) => return Err(e.to_string()),
            }
        }
        Ok(())
    }

    /// One run: every file, then the record of how it ended.
    async fn run(self: &Arc<Self>, manifest: &ModelManifest, job: &Arc<Job>) {
        let turn = self
            .lock()
            .slots
            .entry(manifest.model.clone())
            .or_default()
            .turn
            .clone();
        let held = turn.lock().await;
        // A run that stopped before this one began may have left its record.
        if self.is_current(&manifest.model, job.id) {
            self.write_record(&manifest.model, None);
        }
        let result = self.download(manifest, job).await;
        let outcome = match (result, job.stop.load(Ordering::SeqCst)) {
            (Ok(()), _) => None,
            (Err(_), PAUSE) => Some(Outcome::Paused),
            (Err(_), CANCEL) => Some(Outcome::Cancelled),
            (Err(End::Failed(failure)), _) => Some(Outcome::Failed {
                error: failure.message(),
                retryable: failure.retryable(),
            }),
            (Err(End::Stopped), _) => Some(Outcome::Paused),
        };
        // A run that another start has replaced (a cancel still stopping
        // when the next start came) says nothing: the run after it speaks.
        if self.is_current(&manifest.model, job.id) {
            self.write_record(&manifest.model, outcome.as_ref());
            let mut shared = self.lock();
            let slot = shared.slots.entry(manifest.model.clone()).or_default();
            if slot
                .job
                .as_ref()
                .is_some_and(|current| current.id == job.id)
            {
                slot.outcome = Some(outcome);
                slot.job = None;
            }
        }
        drop(held);
        self.notify(manifest);
    }

    async fn download(
        self: &Arc<Self>,
        manifest: &ModelManifest,
        job: &Arc<Job>,
    ) -> Result<(), End> {
        Self::keep_going(job)?;
        let (done, total, _) = self.disk_state(manifest);
        let remaining = total - done;
        if remaining > 0 {
            // Asked where each part is written; one volume is asked once.
            let mut asked = HashSet::new();
            for part in &manifest.parts {
                if asked.insert(part.folder.as_str()) {
                    self.check_space(part, remaining)?;
                }
            }
        }
        let work: Vec<(usize, ManifestPart, ManifestFile)> = manifest
            .parts
            .iter()
            .flat_map(|part| part.files.iter().map(|file| (part.clone(), file.clone())))
            .enumerate()
            .map(|(file_idx, (part, file))| (file_idx, part, file))
            .collect();

        let concurrency = self.max_concurrent_files.max(1);
        let mut next = 0usize;
        let mut in_flight: tokio::task::JoinSet<Result<(), End>> = tokio::task::JoinSet::new();
        let mut first_error: Option<DownloadFailure> = None;

        let spawn_next = |set: &mut tokio::task::JoinSet<Result<(), End>>, idx: usize| {
            let (file_idx, ref part, ref file) = work[idx];
            let (this, manifest, job, part, file) = (
                self.clone(),
                manifest.clone(),
                job.clone(),
                part.clone(),
                file.clone(),
            );
            set.spawn(async move {
                this.settle_file(&manifest, &job, file_idx, &part, &file)
                    .await
            });
        };

        while in_flight.len() < concurrency
            && next < work.len()
            && job.stop.load(Ordering::SeqCst) == RUN
        {
            spawn_next(&mut in_flight, next);
            next += 1;
        }

        while let Some(joined) = in_flight.join_next().await {
            match joined {
                Ok(Ok(())) | Ok(Err(End::Stopped)) => {}
                Ok(Err(End::Failed(failure))) => {
                    if first_error.is_none() {
                        first_error = Some(failure);
                    }
                    let _ =
                        job.stop
                            .compare_exchange(RUN, ABORT, Ordering::SeqCst, Ordering::SeqCst);
                }
                Err(join_err) => {
                    if first_error.is_none() {
                        first_error = Some(DownloadFailure::Transport {
                            file: manifest.model.clone(),
                            detail: format!("download worker failed: {join_err}"),
                        });
                    }
                    let _ =
                        job.stop
                            .compare_exchange(RUN, ABORT, Ordering::SeqCst, Ordering::SeqCst);
                }
            }
            while in_flight.len() < concurrency
                && next < work.len()
                && job.stop.load(Ordering::SeqCst) == RUN
            {
                spawn_next(&mut in_flight, next);
                next += 1;
            }
        }

        let stop = job.stop.load(Ordering::SeqCst);
        if matches!(stop, PAUSE | CANCEL) {
            return Err(End::Stopped);
        }
        if let Some(failure) = first_error {
            return Err(End::Failed(failure));
        }
        if stop != RUN {
            return Err(End::Stopped);
        }
        Ok(())
    }

    /// Feeds the first `len` bytes of `path` to `hasher`, off the async
    /// threads. `Ok(None)` when the run was told to stop meanwhile.
    async fn hash_from_disk(
        self: &Arc<Self>,
        job: &Arc<Job>,
        path: &Path,
        len: u64,
        hasher: Sha256,
    ) -> Result<Option<Sha256>, String> {
        let (this, job, path) = (self.clone(), job.clone(), path.to_path_buf());
        tokio::task::spawn_blocking(move || {
            let mut hasher = hasher;
            let mut file = std::fs::File::open(&path).map_err(|e| e.to_string())?;
            let mut block = vec![0u8; len.clamp(1, HASH_BLOCK) as usize];
            let mut left = len;
            while left > 0 {
                if job.stop.load(Ordering::SeqCst) != RUN {
                    return Ok(None);
                }
                let want = left.min(block.len() as u64) as usize;
                let got = file.read(&mut block[..want]).map_err(|e| e.to_string())?;
                if got == 0 {
                    return Err("the file is shorter than it was a moment ago".to_string());
                }
                hasher.update(&block[..got]);
                this.hashed.fetch_add(got as u64, Ordering::SeqCst);
                left -= got as u64;
            }
            Ok(Some(hasher))
        })
        .await
        .map_err(|e| e.to_string())?
    }

    /// Brings one file to its final name with the manifest's bytes:
    /// verifies what is there, discards what is wrong, fetches the rest.
    async fn settle_file(
        self: &Arc<Self>,
        manifest: &ModelManifest,
        job: &Arc<Job>,
        file_idx: usize,
        part: &ManifestPart,
        file: &ManifestFile,
    ) -> Result<(), End> {
        let res = self
            .settle_file_inner(manifest, job, file_idx, part, file)
            .await;
        if matches!(res, Err(End::Failed(_))) {
            // The files in flight beside this one stop at their next chunk,
            // and no other file is begun.
            let _ = job
                .stop
                .compare_exchange(RUN, ABORT, Ordering::SeqCst, Ordering::SeqCst);
        }
        self.leave_phase(manifest, job, file_idx);
        res
    }

    async fn settle_file_inner(
        self: &Arc<Self>,
        manifest: &ModelManifest,
        job: &Arc<Job>,
        file_idx: usize,
        part: &ManifestPart,
        file: &ManifestFile,
    ) -> Result<(), End> {
        let final_path = self.models_root.join(&part.folder).join(&file.path);
        let part_path = part_path_of(&final_path);
        let io = |detail: String| {
            End::Failed(DownloadFailure::Io {
                file: file.path.clone(),
                detail,
            })
        };
        let folder = final_path
            .parent()
            .unwrap_or(&self.models_root)
            .to_path_buf();
        // Before anything under the part's folder is moved or removed.
        let writable = || self.real_folders(&folder, false).map_err(io);
        let mut verified = self
            .known_verified(&manifest.model, &final_path)
            .then_some(true);
        loop {
            Self::keep_going(job)?;
            let mut on = on_disk(&final_path);
            let final_sized = on.final_size == Some(file.size);
            on.final_verified = if final_sized { verified } else { None };
            match plan_file(file, on) {
                FileAction::Skip => return Ok(()),
                FileAction::Verify => {
                    let target = if final_sized { &final_path } else { &part_path };
                    self.enter_phase(
                        manifest,
                        job,
                        file_idx,
                        DownloadState::Verifying,
                        &file.path,
                    );
                    let Some(hasher) = self
                        .hash_from_disk(job, target, file.size, Sha256::new())
                        .await
                        .map_err(io)?
                    else {
                        return Err(End::Stopped);
                    };
                    let matches = hex(&hasher.finalize()) == file.sha256;
                    if !(final_sized && matches) {
                        writable()?;
                    }
                    if final_sized {
                        if matches {
                            self.remember_verified(&manifest.model, &final_path);
                        }
                        verified = Some(matches);
                    } else if matches {
                        std::fs::rename(&part_path, &final_path).map_err(|e| io(e.to_string()))?;
                        self.remember_verified(&manifest.model, &final_path);
                        return Ok(());
                    } else {
                        // A whole `.part` with the wrong bytes: start it over.
                        std::fs::remove_file(&part_path).map_err(|e| io(e.to_string()))?;
                        self.set_file_bytes(manifest, job, file_idx, 0, file.size);
                    }
                }
                FileAction::Redownload => {
                    writable()?;
                    if on.part_size.is_some_and(|size| size > file.size) {
                        std::fs::remove_file(&part_path).map_err(|e| io(e.to_string()))?;
                    } else {
                        std::fs::remove_file(&final_path).map_err(|e| io(e.to_string()))?;
                        verified = None;
                    }
                    self.set_file_bytes(manifest, job, file_idx, 0, file.size);
                }
                action @ (FileAction::Download | FileAction::Resume { .. }) => {
                    writable()?;
                    // Whatever has the final name here is wrong: nothing
                    // keeps that name while its bytes are fetched.
                    if on.final_size.is_some() {
                        std::fs::remove_file(&final_path).map_err(|e| io(e.to_string()))?;
                        self.set_file_bytes(
                            manifest,
                            job,
                            file_idx,
                            on.part_size.unwrap_or(0),
                            file.size,
                        );
                    }
                    let from = match action {
                        FileAction::Resume { from } => from,
                        _ => 0,
                    };
                    return self
                        .fetch(
                            manifest,
                            job,
                            file_idx,
                            part,
                            file,
                            &final_path,
                            &part_path,
                            from,
                        )
                        .await;
                }
            }
        }
    }

    /// One GET, following redirects to HTTPS addresses only and carrying
    /// the byte range along.
    async fn request(
        &self,
        job: &Job,
        file: &ManifestFile,
        url: String,
        from: Option<u64>,
    ) -> Result<TransportResponse, End> {
        let dropped = |detail: String| DownloadFailure::Transport {
            file: file.path.clone(),
            detail,
        };
        let mut url = url;
        for _ in 0..=MAX_REDIRECTS {
            Self::keep_going(job)?;
            let response = self.transport.get(&url, from).await.map_err(dropped)?;
            if !matches!(response.status, 301 | 302 | 303 | 307 | 308) {
                return Ok(response);
            }
            let Some(location) = response.location.clone() else {
                return Err(DownloadFailure::HttpStatus {
                    file: file.path.clone(),
                    status: response.status,
                }
                .into());
            };
            // A redirect may be relative to the address that sent it.
            let next = reqwest::Url::parse(&url)
                .and_then(|base| base.join(&location))
                .map_err(|_| dropped("the server sent a redirect that isn't an address".into()))?;
            if next.scheme() != "https" {
                return Err(DownloadFailure::InsecureRedirect {
                    file: file.path.clone(),
                    location: redacted_address(next.as_str()),
                }
                .into());
            }
            url = next.into();
        }
        Err(dropped("the server redirected too many times".into()).into())
    }

    /// Streams `file` into its `.part` from byte `from`, hashing as it
    /// goes, then renames it once the hash matches.
    #[allow(clippy::too_many_arguments)]
    async fn fetch(
        self: &Arc<Self>,
        manifest: &ModelManifest,
        job: &Arc<Job>,
        file_idx: usize,
        part: &ManifestPart,
        file: &ManifestFile,
        final_path: &Path,
        part_path: &Path,
        from: u64,
    ) -> Result<(), End> {
        let io = |detail: String| {
            End::Failed(DownloadFailure::Io {
                file: file.path.clone(),
                detail,
            })
        };
        self.enter_phase(
            manifest,
            job,
            file_idx,
            DownloadState::Downloading,
            &file.path,
        );
        let mut from = from;
        loop {
            // The bytes already in the `.part` go through the hash first,
            // so the file is hashed once and never read back afterwards.
            let mut hasher = Sha256::new();
            if from > 0 {
                hasher = match self
                    .hash_from_disk(job, part_path, from, hasher)
                    .await
                    .map_err(io)?
                {
                    Some(hasher) => hasher,
                    None => return Err(End::Stopped),
                };
            }
            // Nothing is asked for while the disk is under the margin.
            self.check_space(part, Self::remaining_of(manifest, job))?;
            let url = part_file_url(part, &file.path);
            let response = self
                .request(job, file, url, (from > 0).then_some(from))
                .await?;
            let mut have = from;
            match response.status {
                200 if from == 0 => {}
                206 if from > 0 => {}
                // The server ignored the range and sent the whole file.
                200 => {
                    hasher = Sha256::new();
                    have = 0;
                }
                // The range can't be served: the `.part` is no use.
                416 if from > 0 => {
                    drop(response);
                    std::fs::remove_file(part_path).map_err(|e| io(e.to_string()))?;
                    self.set_file_bytes(manifest, job, file_idx, 0, file.size);
                    from = 0;
                    continue;
                }
                status => {
                    return Err(DownloadFailure::HttpStatus {
                        file: file.path.clone(),
                        status,
                    }
                    .into());
                }
            }
            // The folder is made only once there are bytes to put in it,
            // and only as real folders inside the models folder.
            if let Some(dir) = part_path.parent() {
                self.real_folders(dir, true).map_err(io)?;
            }
            clear_foreign_part(part_path).map_err(|e| io(e.to_string()))?;
            let mut out = open_for_writing(part_path, have > 0).map_err(|e| io(e.to_string()))?;
            if have != from {
                self.set_file_bytes(manifest, job, file_idx, have, file.size);
            }
            let mut body = response.body;
            // The first chunk is always checked, then every so many bytes.
            let mut since_space_check = SPACE_CHECK_BYTES;
            while have < file.size {
                Self::keep_going(job)?;
                let chunk = match body.chunk().await {
                    Ok(Some(chunk)) => chunk,
                    Ok(None) => {
                        return Err(DownloadFailure::ShortBody {
                            file: file.path.clone(),
                            expected: file.size,
                            received: have,
                        }
                        .into());
                    }
                    Err(detail) => {
                        return Err(DownloadFailure::Transport {
                            file: file.path.clone(),
                            detail,
                        }
                        .into());
                    }
                };
                // Never more than the manifest's size, whatever is sent.
                let take = (file.size - have).min(chunk.len() as u64) as usize;
                if since_space_check >= SPACE_CHECK_BYTES {
                    // The disk can fill while a download runs for hours.
                    self.check_space(part, Self::remaining_of(manifest, job))?;
                    since_space_check = 0;
                }
                since_space_check += take as u64;
                out.write_all(&chunk[..take])
                    .map_err(|e| io(e.to_string()))?;
                hasher.update(&chunk[..take]);
                self.hashed.fetch_add(take as u64, Ordering::SeqCst);
                have += take as u64;
                self.set_file_bytes(manifest, job, file_idx, have, file.size);
            }
            drop(body);
            self.enter_phase(
                manifest,
                job,
                file_idx,
                DownloadState::Verifying,
                &file.path,
            );
            out.sync_all().map_err(|e| io(e.to_string()))?;
            drop(out);
            if hex(&hasher.finalize()) != file.sha256 {
                std::fs::remove_file(part_path).map_err(|e| io(e.to_string()))?;
                self.set_file_bytes(manifest, job, file_idx, 0, file.size);
                return Err(DownloadFailure::HashMismatch {
                    file: file.path.clone(),
                }
                .into());
            }
            std::fs::rename(part_path, final_path).map_err(|e| io(e.to_string()))?;
            self.remember_verified(&manifest.model, final_path);
            return Ok(());
        }
    }
}

/// How long a connection may take to open, and how long it may go without
/// a byte, before it counts as dropped.
const CONNECT_TIMEOUT: Duration = Duration::from_secs(30);
const IDLE_TIMEOUT: Duration = Duration::from_secs(60);

/// The real transport: one HTTP GET per call, streamed, with redirects left
/// to the downloader. A connection that stalls fails as a dropped one.
pub struct HttpTransport {
    client: reqwest::Client,
    idle: Duration,
}

impl Default for HttpTransport {
    fn default() -> Self {
        Self::with_timeouts(CONNECT_TIMEOUT, IDLE_TIMEOUT)
    }
}

impl HttpTransport {
    /// `connect` bounds opening a connection; `idle` bounds each wait for
    /// the response's head and for each piece of its body.
    pub fn with_timeouts(connect: Duration, idle: Duration) -> Self {
        Self::build(connect, idle, true)
    }

    /// `system_proxy` off goes straight to the address (tests on loopback).
    fn build(connect: Duration, idle: Duration, system_proxy: bool) -> Self {
        let mut builder = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(connect)
            .user_agent("codegraff-model-download");
        if !system_proxy {
            builder = builder.no_proxy();
        }
        let client = builder.build().unwrap_or_else(|_| reqwest::Client::new());
        Self { client, idle }
    }
}

fn stalled(idle: Duration) -> String {
    format!(
        "the connection stalled (nothing arrived for {} seconds)",
        idle.as_secs_f32()
    )
}

/// A transport error without the address, which can carry a signed token.
fn describe(error: reqwest::Error) -> String {
    let error = error.without_url();
    let kind = if error.is_connect() {
        "couldn't connect"
    } else if error.is_timeout() {
        "the connection timed out"
    } else {
        "the connection dropped"
    };
    let mut cause: &dyn std::error::Error = &error;
    while let Some(next) = cause.source() {
        cause = next;
    }
    format!("{kind} ({cause})")
}

#[async_trait]
impl DownloadTransport for HttpTransport {
    async fn get(&self, url: &str, range_from: Option<u64>) -> Result<TransportResponse, String> {
        // Bytes as they are stored: the sizes and hashes are of those.
        let mut request = self
            .client
            .get(url)
            .header(reqwest::header::ACCEPT_ENCODING, "identity");
        if let Some(from) = range_from {
            request = request.header(reqwest::header::RANGE, range_header(from));
        }
        let response = tokio::time::timeout(self.idle, request.send())
            .await
            .map_err(|_| stalled(self.idle))?
            .map_err(describe)?;
        let location = response
            .headers()
            .get(reqwest::header::LOCATION)
            .and_then(|value| value.to_str().ok())
            .map(str::to_string);
        Ok(TransportResponse {
            status: response.status().as_u16(),
            location,
            body: Box::new(HttpBody {
                response,
                idle: self.idle,
            }),
        })
    }
}

struct HttpBody {
    response: reqwest::Response,
    idle: Duration,
}

#[async_trait]
impl BodyStream for HttpBody {
    async fn chunk(&mut self) -> Result<Option<Vec<u8>>, String> {
        match tokio::time::timeout(self.idle, self.response.chunk()).await {
            Err(_) => Err(stalled(self.idle)),
            Ok(Err(error)) => Err(describe(error)),
            Ok(Ok(chunk)) => Ok(chunk.map(|bytes| bytes.to_vec())),
        }
    }
}

/// The real free-space probe: what the volume holding `path` has left for
/// this user. `path` need not exist yet; its nearest existing folder is asked.
pub struct VolumeProbe;

impl DiskProbe for VolumeProbe {
    fn free_bytes(&self, path: &Path) -> Result<u64, String> {
        let mut at = path;
        while !at.exists() {
            at = match at.parent() {
                Some(parent) if !parent.as_os_str().is_empty() => parent,
                _ => return Err(format!("no folder exists above {}", path.display())),
            };
        }
        volume_free_bytes(at)
    }
}

#[cfg(unix)]
#[allow(clippy::unnecessary_cast)]
fn volume_free_bytes(path: &Path) -> Result<u64, String> {
    use std::os::unix::ffi::OsStrExt;
    let c_path = std::ffi::CString::new(path.as_os_str().as_bytes()).map_err(|e| e.to_string())?;
    let mut stat = std::mem::MaybeUninit::<libc::statvfs>::zeroed();
    // SAFETY: `c_path` is a NUL-terminated path and `stat` is writable
    // storage of the size `statvfs` fills.
    let rc = unsafe { libc::statvfs(c_path.as_ptr(), stat.as_mut_ptr()) };
    if rc != 0 {
        return Err(std::io::Error::last_os_error().to_string());
    }
    // SAFETY: `statvfs` returned 0, so it filled `stat`.
    let stat = unsafe { stat.assume_init() };
    // Blocks available to an unprivileged user, in fragment-size units.
    Ok((stat.f_bavail as u64).saturating_mul(stat.f_frsize as u64))
}

#[cfg(windows)]
fn volume_free_bytes(path: &Path) -> Result<u64, String> {
    use std::os::windows::ffi::OsStrExt;
    let wide: Vec<u16> = path.as_os_str().encode_wide().chain(Some(0)).collect();
    let mut available = 0u64;
    // SAFETY: `wide` is a NUL-terminated path and `available` is writable;
    // the two totals aren't asked for.
    let ok = unsafe {
        windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW(
            wide.as_ptr(),
            &mut available,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        )
    };
    if ok == 0 {
        return Err(std::io::Error::last_os_error().to_string());
    }
    Ok(available)
}

#[cfg(not(any(unix, windows)))]
fn volume_free_bytes(path: &Path) -> Result<u64, String> {
    Err(format!(
        "free space can't be read for {} on this system",
        path.display()
    ))
}

#[cfg(test)]
#[path = "model_download_tests.rs"]
mod tests;

#[cfg(test)]
#[path = "model_download_net_tests.rs"]
mod net_tests;

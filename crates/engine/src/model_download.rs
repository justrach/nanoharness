//! In-app download of a local model's weights (Settings › Agents › NanoAttention).
//!
//! A download is described by data (`ModelManifest`): where each part comes
//! from, the revision it is pinned to, the folder it lands in, and each
//! file's path, size and SHA-256. HTTP goes through `DownloadTransport` and
//! free space through `DiskProbe`, so tests run on an in-memory fake.
//!
//! The plan and its tests: `docs/test-plans/native-model-download.md`,
//! `model_download_tests.rs`.
//!
//! STUBS ONLY: every function here returns a placeholder. The tests in
//! `model_download_tests.rs` describe the behaviour to write.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use async_trait::async_trait;
use serde::{Deserialize, Serialize};

/// Free space kept beyond the bytes still to fetch before a download starts.
pub const FREE_SPACE_MARGIN_BYTES: u64 = 2_000_000_000;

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
pub fn parse_manifest(_raw: &str) -> Result<ModelManifest, String> {
    Err("not implemented".into())
}

/// Refuses a manifest that could write outside its folders or can't be
/// verified: a file path or folder that is absolute or has a `..` part, an
/// empty path, a hash that isn't 64 lowercase hex characters.
pub fn validate_manifest(_manifest: &ModelManifest) -> Result<(), String> {
    Ok(())
}

/// The manifests this build ships. Only models listed here download in the
/// app; the others keep their browser link.
pub fn shipped_manifests() -> Vec<ModelManifest> {
    Vec::new()
}

/// `https://huggingface.co/<repo>/resolve/<revision>/<path>`.
pub fn file_url(_repo: &str, _revision: &str, _path: &str) -> String {
    String::new()
}

/// The `Range` header value that asks for a file from byte `from` on.
pub fn range_header(_from: u64) -> String {
    String::new()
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
pub fn plan_file(_file: &ManifestFile, _on_disk: FileOnDisk) -> FileAction {
    FileAction::Skip
}

/// Bytes done and bytes total across every file of every part, each given
/// as `(bytes on disk, manifest size)`.
pub fn overall_progress(_files: &[(u64, u64)]) -> (u64, u64) {
    (0, 0)
}

/// A byte count as people read it, in decimal units with one decimal
/// place, rounded down (`protocol/desktop/model-download.json`).
pub fn format_size(_bytes: u64) -> String {
    String::new()
}

/// Refuses to start when `free` is less than `remaining` plus
/// `FREE_SPACE_MARGIN_BYTES`.
pub fn check_free_space(_free: u64, _remaining: u64) -> Result<(), DownloadFailure> {
    Ok(())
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
        String::new()
    }

    /// Whether trying again can succeed without the person changing
    /// something first.
    pub fn retryable(&self) -> bool {
        false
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

/// Downloads the models in `manifests` into folders under `models_root`.
pub struct ModelDownloader {
    #[allow(dead_code)]
    models_root: PathBuf,
    #[allow(dead_code)]
    manifests: Vec<ModelManifest>,
    #[allow(dead_code)]
    transport: Arc<dyn DownloadTransport>,
    #[allow(dead_code)]
    disk: Arc<dyn DiskProbe>,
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
        }
    }

    /// The download's state for `model`, from the files on disk and what
    /// this downloader is doing; `None` for a model with no manifest.
    /// Never hashes.
    pub fn status(&self, _model: &str) -> Option<ModelDownloadStatus> {
        None
    }

    /// Every model with a manifest.
    pub fn statuses(&self) -> Vec<ModelDownloadStatus> {
        Vec::new()
    }

    /// Starts, resumes or retries `model`'s download in the background and
    /// answers at once. A download already running is left as it is.
    pub fn start(self: &Arc<Self>, _model: &str) -> Result<ModelDownloadStatus, String> {
        Err("not implemented".into())
    }

    /// Stops after the chunk in flight and keeps what was fetched: `Paused`.
    pub fn pause(&self, _model: &str) -> Result<ModelDownloadStatus, String> {
        Err("not implemented".into())
    }

    /// Stops after the chunk in flight and returns to `NotDownloaded`. The
    /// `.part` files stay, so a later start continues from them.
    pub fn cancel(&self, _model: &str) -> Result<ModelDownloadStatus, String> {
        Err("not implemented".into())
    }

    /// Resolves once no download is running.
    pub async fn wait_idle(&self) {}

    /// Bytes this downloader has hashed since it was made.
    pub fn hashed_bytes(&self) -> u64 {
        0
    }

    /// Hears every change of state, file or progress.
    pub fn set_observer(&self, _observer: DownloadObserver) {}
}

#[cfg(test)]
#[path = "model_download_tests.rs"]
mod tests;

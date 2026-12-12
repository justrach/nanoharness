//! Managed on-device Parakeet dictation: model status, resumable download +
//! SHA-256 verification, staged audio chunking, and warm `harness-nano
//! --parakeet-worker` transcription.

use std::collections::BTreeMap;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use base64::Engine as _;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::process::{Child, ChildStdin, ChildStdout, Command};
use tokio::task::JoinHandle;
use tokio_util::sync::CancellationToken;

pub const MODEL_ID: &str = "parakeet-unified-en-0.6b";
pub const MODEL_TITLE: &str = "NVIDIA Parakeet Unified English 0.6B";
pub const MODEL_FILE_NAME: &str = "parakeet-unified-en-0.6b-Q8_0.gguf";
pub const MODEL_URL: &str = "https://codegraff.com/parakeet/files/weights/parakeet-unified-en-0.6b-Q8_0.gguf";
pub const MODEL_SHA256: &str = "4b50b6dd862bf6e346929aaf4f5eaacec003bfa3f56462d6c874b41ef2f38795";
pub const MODEL_BYTES: u64 = 731_357_568;
pub const CONVERTED_BYTES: u64 = 765_278_974;
pub const ENGINE_TAG: &str = "nanoattention-0.3.5";

pub const COHERE_MODEL_ID: &str = "cohere-transcribe-2.0-nano";
pub const COHERE_MODEL_TITLE: &str = "Cohere Transcribe 2.0 Nano (14 languages)";
pub const COHERE_FILE_NAME: &str = "model.safetensors";
pub const COHERE_WEIGHTS_URL: &str =
    "https://codegraff.com/cohere-transcribe/files/weights/model.safetensors";
pub const COHERE_WEIGHTS_SHA256: &str =
    "32f9d8a6f586f5972cc31357ef2125c3f9e48d97b935bd5c834154883da48c62";
pub const COHERE_WEIGHTS_BYTES: u64 = 472_493_568;
pub const COHERE_CONFIG_URL: &str =
    "https://codegraff.com/cohere-transcribe/files/weights/config.json";
pub const COHERE_CONFIG_SHA256: &str =
    "f81b6980ce488b6c4be9ffa61f0bb815e4a4bf57cc218a83d9a5b4a822bcda45";
pub const COHERE_CONFIG_BYTES: u64 = 154_797;
pub const COHERE_LICENSE_URL: &str =
    "https://codegraff.com/cohere-transcribe/files/weights/LICENSE";
pub const COHERE_LICENSE_SHA256: &str =
    "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30";
pub const COHERE_LICENSE_BYTES: u64 = 11_358;
pub const COHERE_NOTICE_URL: &str =
    "https://codegraff.com/cohere-transcribe/files/weights/NOTICE";
pub const COHERE_NOTICE_SHA256: &str =
    "cea9330f0bb9d8b550c26f4824740c8a18f7064d3cd7ffb558781ad4cdeff269";
pub const COHERE_NOTICE_BYTES: u64 = 698;
pub const COHERE_CONVERTED_BYTES: u64 = 472_661_154;
pub const COHERE_ENGINE_TAG: &str = "nanoattention-cohere-1";

pub const COHERE_2B_MODEL_ID: &str = "cohere-transcribe-2.0";
pub const COHERE_2B_MODEL_TITLE: &str = "Cohere Transcribe 2.0 (2B, 14 languages)";
pub const COHERE_2B_FILE_NAME: &str = "model.safetensors";
pub const COHERE_2B_WEIGHTS_URL: &str =
    "https://codegraff.com/cohere-transcribe/files/weights-2b/model.safetensors";
pub const COHERE_2B_WEIGHTS_SHA256: &str =
    "a63681352815930f00908af476b94e99c1813e0f9067be6f131626bc30c364f9";
pub const COHERE_2B_WEIGHTS_BYTES: u64 = 2_398_041_920;
pub const COHERE_2B_CONFIG_URL: &str =
    "https://codegraff.com/cohere-transcribe/files/weights-2b/config.json";
pub const COHERE_2B_CONFIG_SHA256: &str =
    "c8f2a71ecacd588349db0a4fa97bb012e2a63b09d3943cff812ecbe26b8eb8ca";
pub const COHERE_2B_CONFIG_BYTES: u64 = 154_794;
pub const COHERE_2B_LICENSE_URL: &str =
    "https://codegraff.com/cohere-transcribe/files/weights-2b/LICENSE";
pub const COHERE_2B_LICENSE_SHA256: &str =
    "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30";
pub const COHERE_2B_LICENSE_BYTES: u64 = 11_358;
pub const COHERE_2B_NOTICE_URL: &str =
    "https://codegraff.com/cohere-transcribe/files/weights-2b/NOTICE";
pub const COHERE_2B_NOTICE_SHA256: &str =
    "32686ea3adf7d81bc05fdc4c92e6f6aa8bd7e2ec711faf74de2775ea08149e84";
pub const COHERE_2B_NOTICE_BYTES: u64 = 692;
pub const COHERE_2B_CONVERTED_BYTES: u64 = 2_398_209_519;
pub const COHERE_2B_ENGINE_TAG: &str = "nanoattention-cohere-2";

pub const SAMPLE_RATE: u32 = 16_000;
pub const MIN_TAKE_SAMPLES: usize = 3_200;
pub const MAX_TAKE_SAMPLES: usize = 1_920_000;
pub const MAX_AUDIO_BYTES: usize = 3_840_000;
pub const MAX_CHUNK_BYTES: usize = 480_000;
pub const MAX_STAGED_TAKES: usize = 4;

const WORKER_CALL_TIMEOUT: Duration = Duration::from_secs(60);
const WORKER_IDLE_TIMEOUT: Duration = Duration::from_secs(5 * 60);
const STAGED_TAKE_TTL: Duration = Duration::from_secs(5 * 60);
const WEIGHTS_NAME: &str = "model.safetensors";
const CONFIG_NAME: &str = "config.json";
const LICENSE_NAME: &str = "LICENSE";
const NOTICE_NAME: &str = "NOTICE";
const MARKER_NAME: &str = "verified";
const DOWNLOAD_USER_AGENT: &str = "Harness/1.0";

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "camelCase")]
pub enum CatalogFormat {
    #[default]
    Gguf,
    Prebuilt,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct DictationCatalog {
    pub model_id: String,
    pub title: String,
    pub file_name: String,
    pub url: String,
    pub sha256: String,
    pub bytes: u64,
    pub converted_bytes: u64,
    pub engine_tag: String,
    #[serde(default)]
    pub format: CatalogFormat,
    #[serde(default)]
    pub config_url: String,
    #[serde(default)]
    pub config_sha256: String,
    #[serde(default)]
    pub config_bytes: u64,
    #[serde(default)]
    pub license_url: String,
    #[serde(default)]
    pub license_sha256: String,
    #[serde(default)]
    pub license_bytes: u64,
    #[serde(default)]
    pub notice_url: String,
    #[serde(default)]
    pub notice_sha256: String,
    #[serde(default)]
    pub notice_bytes: u64,
}

impl Default for DictationCatalog {
    fn default() -> Self {
        Self {
            model_id: MODEL_ID.into(),
            title: MODEL_TITLE.into(),
            file_name: MODEL_FILE_NAME.into(),
            url: MODEL_URL.into(),
            sha256: MODEL_SHA256.into(),
            bytes: MODEL_BYTES,
            converted_bytes: CONVERTED_BYTES,
            engine_tag: ENGINE_TAG.into(),
            format: CatalogFormat::Gguf,
            config_url: String::new(),
            config_sha256: String::new(),
            config_bytes: 0,
            license_url: String::new(),
            license_sha256: String::new(),
            license_bytes: 0,
            notice_url: String::new(),
            notice_sha256: String::new(),
            notice_bytes: 0,
        }
    }
}

impl DictationCatalog {
    pub fn cohere() -> Self {
        Self {
            model_id: COHERE_MODEL_ID.into(),
            title: COHERE_MODEL_TITLE.into(),
            file_name: COHERE_FILE_NAME.into(),
            url: COHERE_WEIGHTS_URL.into(),
            sha256: COHERE_WEIGHTS_SHA256.into(),
            bytes: COHERE_WEIGHTS_BYTES,
            converted_bytes: COHERE_CONVERTED_BYTES,
            engine_tag: COHERE_ENGINE_TAG.into(),
            format: CatalogFormat::Prebuilt,
            config_url: COHERE_CONFIG_URL.into(),
            config_sha256: COHERE_CONFIG_SHA256.into(),
            config_bytes: COHERE_CONFIG_BYTES,
            license_url: COHERE_LICENSE_URL.into(),
            license_sha256: COHERE_LICENSE_SHA256.into(),
            license_bytes: COHERE_LICENSE_BYTES,
            notice_url: COHERE_NOTICE_URL.into(),
            notice_sha256: COHERE_NOTICE_SHA256.into(),
            notice_bytes: COHERE_NOTICE_BYTES,
        }
    }

    pub fn cohere_2b() -> Self {
        Self {
            model_id: COHERE_2B_MODEL_ID.into(),
            title: COHERE_2B_MODEL_TITLE.into(),
            file_name: COHERE_2B_FILE_NAME.into(),
            url: COHERE_2B_WEIGHTS_URL.into(),
            sha256: COHERE_2B_WEIGHTS_SHA256.into(),
            bytes: COHERE_2B_WEIGHTS_BYTES,
            converted_bytes: COHERE_2B_CONVERTED_BYTES,
            engine_tag: COHERE_2B_ENGINE_TAG.into(),
            format: CatalogFormat::Prebuilt,
            config_url: COHERE_2B_CONFIG_URL.into(),
            config_sha256: COHERE_2B_CONFIG_SHA256.into(),
            config_bytes: COHERE_2B_CONFIG_BYTES,
            license_url: COHERE_2B_LICENSE_URL.into(),
            license_sha256: COHERE_2B_LICENSE_SHA256.into(),
            license_bytes: COHERE_2B_LICENSE_BYTES,
            notice_url: COHERE_2B_NOTICE_URL.into(),
            notice_sha256: COHERE_2B_NOTICE_SHA256.into(),
            notice_bytes: COHERE_2B_NOTICE_BYTES,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "camelCase")]
pub struct TargetDeviceParams {
    #[serde(default)]
    pub target_device_id: Option<String>,
    #[serde(default)]
    pub model_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct DictationStatus {
    pub platform_supported: bool,
    pub worker_available: bool,
    pub model_id: String,
    pub title: String,
    pub installed: bool,
    pub phase: String,
    pub part_bytes: u64,
    pub total_bytes: u64,
    pub converted_bytes: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub failure: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct StageAudioChunkParams {
    pub take_id: String,
    pub seq: u64,
    pub audio_base64: String,
    #[serde(default)]
    pub target_device_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct StageChunkReply {
    pub take_id: String,
    pub seq: u64,
    pub staged_bytes: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "camelCase")]
pub struct TranscribeAudioParams {
    #[serde(default)]
    pub take_id: Option<String>,
    #[serde(default)]
    pub audio_base64: Option<String>,
    #[serde(default)]
    pub format: Option<String>,
    #[serde(default)]
    pub sample_rate: Option<u32>,
    #[serde(default)]
    pub target_device_id: Option<String>,
    #[serde(default)]
    pub model_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TranscribeAudioReply {
    pub text: String,
    pub verdict: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Marker {
    pub sha256: String,
    pub weights_bytes: u64,
    pub config_bytes: u64,
    pub engine: String,
}

/// Parses a `verified` marker file (`sha256`, `weights`, `config`, `engine`).
pub fn parse_marker(text: &str) -> Option<Marker> {
    let mut sha256: Option<String> = None;
    let mut weights_bytes: Option<u64> = None;
    let mut config_bytes: Option<u64> = None;
    let mut engine: Option<String> = None;

    for raw in text.split('\n') {
        let line = raw.trim_matches(|c| c == ' ' || c == '\r' || c == '\t');
        if line.is_empty() {
            continue;
        }
        let (key, rest) = line.split_once(' ')?;
        let value = rest.trim_matches(' ');
        match key {
            "sha256" => sha256 = Some(value.to_string()),
            "weights" => weights_bytes = Some(value.parse::<u64>().ok()?),
            "config" => config_bytes = Some(value.parse::<u64>().ok()?),
            "engine" => engine = Some(value.to_string()),
            _ => return None,
        }
    }

    Some(Marker {
        sha256: sha256?,
        weights_bytes: weights_bytes?,
        config_bytes: config_bytes?,
        engine: engine?,
    })
}

/// Checks whether a parsed marker vouches for `sha256`, `engine_tag`, and
/// the current file sizes.
pub fn marker_matches(
    marker: Option<&Marker>,
    sha256: &str,
    engine_tag: &str,
    weights_bytes: Option<u64>,
    config_bytes: Option<u64>,
) -> bool {
    let Some(m) = marker else {
        return false;
    };
    let (Some(w), Some(c)) = (weights_bytes, config_bytes) else {
        return false;
    };
    m.sha256 == sha256 && m.engine == engine_tag && m.weights_bytes == w && m.config_bytes == c
}

fn is_executable_file(path: &Path) -> bool {
    let Ok(meta) = std::fs::metadata(path) else {
        return false;
    };
    if !meta.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        (meta.permissions().mode() & 0o111) != 0
    }
    #[cfg(not(unix))]
    {
        true
    }
}

fn nano_binary_name() -> &'static str {
    if cfg!(windows) {
        "harness-nano.exe"
    } else {
        "harness-nano"
    }
}

/// Pure resolver for the headless `harness-nano` worker binary:
/// `HARNESS_PARAKEET_BINARY` > sibling `harness-nano` > `data_dir/bin/harness-nano`
/// > `HARNESS_NANO_BINARY` (never generic `PATH`).
pub fn resolve_worker_binary_with(
    parakeet_env: Option<&Path>,
    exe_dir: Option<&Path>,
    data_dir: &Path,
    nano_env: Option<&Path>,
) -> Option<PathBuf> {
    let mut candidates: Vec<PathBuf> = Vec::with_capacity(4);
    if let Some(p) = parakeet_env.filter(|p| !p.as_os_str().is_empty()) {
        candidates.push(p.to_path_buf());
    }
    if let Some(dir) = exe_dir {
        candidates.push(dir.join(nano_binary_name()));
    }
    candidates.push(data_dir.join("bin").join(nano_binary_name()));
    if let Some(p) = nano_env.filter(|p| !p.as_os_str().is_empty()) {
        candidates.push(p.to_path_buf());
    }
    candidates.into_iter().find(|p| is_executable_file(p))
}

pub fn resolve_worker_binary(data_dir: &Path) -> Option<PathBuf> {
    let parakeet_env = std::env::var_os("HARNESS_PARAKEET_BINARY")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from);
    let exe_dir = std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(Path::to_path_buf));
    let nano_env = std::env::var_os("HARNESS_NANO_BINARY")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from);
    resolve_worker_binary_with(
        parakeet_env.as_deref(),
        exe_dir.as_deref(),
        data_dir,
        nano_env.as_deref(),
    )
}

/// Validates a staged `takeId` (`[A-Za-z0-9_-]{1,64}`).
pub fn validate_take_id(take_id: &str) -> Result<(), String> {
    if take_id.is_empty() || take_id.len() > 64 {
        return Err("takeId must be 1 to 64 ASCII characters".into());
    }
    if !take_id
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    {
        return Err("takeId must contain only ASCII letters, digits, '_' or '-'".into());
    }
    Ok(())
}

/// Validates audio format (`pcm_s16le`), sample rate (`16000`), even byte length,
/// max duration (`3_840_000` bytes), and single-shot size limit (`480_000` bytes).
pub fn validate_audio_params(
    format: Option<&str>,
    sample_rate: Option<u32>,
    bytes_len: usize,
    is_single_shot: bool,
) -> Result<(), String> {
    if format != Some("pcm_s16le") {
        return Err("Unsupported audio format: expected pcm_s16le".into());
    }
    if sample_rate != Some(SAMPLE_RATE) {
        return Err(format!("Unsupported sampleRate: expected {SAMPLE_RATE}"));
    }
    if !bytes_len.is_multiple_of(2) {
        return Err("pcm_s16le byte length must be even".into());
    }
    if bytes_len > MAX_AUDIO_BYTES {
        return Err(format!(
            "Audio exceeds maximum duration ({MAX_AUDIO_BYTES} bytes)"
        ));
    }
    if is_single_shot && bytes_len > MAX_CHUNK_BYTES {
        return Err(format!(
            "Single-shot audio exceeds {MAX_CHUNK_BYTES} bytes; use StageAudioChunk"
        ));
    }
    Ok(())
}

fn mb(bytes: u64) -> u64 {
    (bytes + 500_000) / 1_000_000
}

fn regular_file_len(path: &Path) -> Option<u64> {
    let meta = std::fs::metadata(path).ok()?;
    meta.is_file().then_some(meta.len())
}

fn model_paths(
    data_dir: &Path,
    catalog: &DictationCatalog,
) -> (PathBuf, PathBuf, PathBuf, PathBuf) {
    let root = data_dir.join("models").join("dictation");
    let folder = root.join(&catalog.model_id);
    let suffix = match catalog.format {
        CatalogFormat::Gguf => ".gguf.part",
        CatalogFormat::Prebuilt => ".safetensors.part",
    };
    let part = root.join(format!("{}{}", catalog.model_id, suffix));
    let staging = root.join(format!("{}.new", catalog.model_id));
    (root, folder, part, staging)
}

fn is_installed(folder: &Path, catalog: &DictationCatalog) -> bool {
    let marker_path = folder.join(MARKER_NAME);
    let Some(marker_len) = regular_file_len(&marker_path) else {
        return false;
    };
    if marker_len > 4096 {
        return false;
    }
    let Ok(marker_text) = std::fs::read_to_string(&marker_path) else {
        return false;
    };
    let parsed = parse_marker(&marker_text);
    let weights_len = regular_file_len(&folder.join(WEIGHTS_NAME));
    let config_len = regular_file_len(&folder.join(CONFIG_NAME));
    if !marker_matches(
        parsed.as_ref(),
        &catalog.sha256,
        &catalog.engine_tag,
        weights_len,
        config_len,
    ) {
        return false;
    }
    if catalog.format == CatalogFormat::Prebuilt {
        if !catalog.license_url.is_empty() && regular_file_len(&folder.join(LICENSE_NAME)).is_none()
        {
            return false;
        }
        if !catalog.notice_url.is_empty() && regular_file_len(&folder.join(NOTICE_NAME)).is_none() {
            return false;
        }
    }
    true
}

fn available_disk_space(path: &Path) -> Option<u64> {
    #[cfg(unix)]
    {
        use std::ffi::CString;
        use std::os::unix::ffi::OsStrExt;

        let mut at = Some(path);
        while let Some(cur) = at {
            if cur.exists() {
                let c_path = CString::new(cur.as_os_str().as_bytes()).ok()?;
                let mut stat: libc::statvfs = unsafe { std::mem::zeroed() };
                let rc = unsafe { libc::statvfs(c_path.as_ptr(), &mut stat) };
                if rc == 0 {
                    let block = if stat.f_frsize > 0 {
                        stat.f_frsize
                    } else {
                        stat.f_bsize
                    };
                    return Some(u64::from(stat.f_bavail).saturating_mul(block));
                }
                return None;
            }
            at = cur.parent();
        }
        None
    }
    #[cfg(not(unix))]
    {
        let _ = path;
        None
    }
}

fn sha256_file(path: &Path) -> Result<String, String> {
    use std::io::Read;
    let mut file = std::fs::File::open(path).map_err(|e| format!("open file: {e}"))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf).map_err(|e| format!("read file: {e}"))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    let digest = hasher.finalize();
    let mut hex = String::with_capacity(64);
    for b in digest {
        use std::fmt::Write;
        let _ = write!(hex, "{b:02x}");
    }
    Ok(hex)
}

struct TempAudioFile {
    path: PathBuf,
}

impl TempAudioFile {
    fn create_0600(bytes: &[u8]) -> Result<Self, String> {
        let path = std::env::temp_dir().join(format!(
            "harness-parakeet-{}-{}.pcm",
            std::process::id(),
            uuid::Uuid::new_v4()
        ));
        #[cfg(unix)]
        {
            use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
            let mut file = std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(&path)
                .map_err(|e| format!("create temp audio file: {e}"))?;
            // Ensure exact 0600 regardless of process umask.
            let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600));
            file.write_all(bytes)
                .map_err(|e| format!("write temp audio file: {e}"))?;
            file.flush()
                .map_err(|e| format!("flush temp audio file: {e}"))?;
        }
        #[cfg(not(unix))]
        {
            let mut file = std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&path)
                .map_err(|e| format!("create temp audio file: {e}"))?;
            file.write_all(bytes)
                .map_err(|e| format!("write temp audio file: {e}"))?;
            file.flush()
                .map_err(|e| format!("flush temp audio file: {e}"))?;
        }
        Ok(Self { path })
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempAudioFile {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.path);
    }
}

struct WorkerProcess {
    binary: PathBuf,
    child: Child,
    stdin: ChildStdin,
    stdout: BufReader<ChildStdout>,
    next_id: u64,
    last_used: Instant,
}

impl WorkerProcess {
    async fn spawn(binary: PathBuf) -> Result<Self, String> {
        let mut child = Command::new(&binary)
            .arg("--parakeet-worker")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .spawn()
            .map_err(|e| format!("spawn parakeet worker {}: {e}", binary.display()))?;

        let stdin = child
            .stdin
            .take()
            .ok_or_else(|| "parakeet worker missing stdin".to_string())?;
        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| "parakeet worker missing stdout".to_string())?;

        let mut proc = Self {
            binary,
            child,
            stdin,
            stdout: BufReader::new(stdout),
            next_id: 1,
            last_used: Instant::now(),
        };
        let ping = proc.request(json!({ "op": "ping" })).await?;
        if ping.get("ok").and_then(Value::as_bool) != Some(true) {
            return Err("parakeet worker ping failed".into());
        }
        Ok(proc)
    }

    async fn request(&mut self, mut payload: Value) -> Result<Value, String> {
        let id = self.next_id;
        self.next_id = self.next_id.wrapping_add(1);
        if let Some(obj) = payload.as_object_mut() {
            obj.insert("id".into(), json!(id));
        }
        let line =
            serde_json::to_string(&payload).map_err(|e| format!("encode worker req: {e}"))?;

        let io_res = tokio::time::timeout(WORKER_CALL_TIMEOUT, async {
            self.stdin
                .write_all(line.as_bytes())
                .await
                .map_err(|e| format!("write worker stdin: {e}"))?;
            self.stdin
                .write_all(b"\n")
                .await
                .map_err(|e| format!("write worker newline: {e}"))?;
            self.stdin
                .flush()
                .await
                .map_err(|e| format!("flush worker stdin: {e}"))?;

            let mut reply_line = String::new();
            let n = self
                .stdout
                .read_line(&mut reply_line)
                .await
                .map_err(|e| format!("read worker stdout: {e}"))?;
            if n == 0 {
                return Err("parakeet worker exited unexpectedly".to_string());
            }
            serde_json::from_str::<Value>(reply_line.trim())
                .map_err(|e| format!("invalid worker JSON: {e}"))
        })
        .await;

        let value = match io_res {
            Ok(Ok(v)) => v,
            Ok(Err(e)) => return Err(e),
            Err(_) => return Err("parakeet worker timed out after 60s".into()),
        };
        self.last_used = Instant::now();
        Ok(value)
    }

    fn kill_now(&mut self) {
        let _ = self.child.start_kill();
    }
}

struct ParakeetRunner {
    worker: Arc<tokio::sync::Mutex<Option<WorkerProcess>>>,
    reaper_cancel: CancellationToken,
    reaper: Mutex<Option<JoinHandle<()>>>,
}

impl ParakeetRunner {
    fn new() -> Self {
        Self {
            worker: Arc::new(tokio::sync::Mutex::new(None)),
            reaper_cancel: CancellationToken::new(),
            reaper: Mutex::new(None),
        }
    }

    fn ensure_reaper(&self) {
        let mut guard = self.reaper.lock().unwrap_or_else(|e| e.into_inner());
        if guard.as_ref().is_some_and(|h| !h.is_finished()) {
            return;
        }
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            return;
        };
        let worker = self.worker.clone();
        let cancel = self.reaper_cancel.clone();
        *guard = Some(handle.spawn(async move {
            let mut interval = tokio::time::interval(Duration::from_secs(30));
            interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
            loop {
                tokio::select! {
                    _ = cancel.cancelled() => break,
                    _ = interval.tick() => {
                        if let Ok(mut w) = worker.try_lock()
                            && let Some(proc) = w.as_ref()
                            && proc.last_used.elapsed() >= WORKER_IDLE_TIMEOUT
                        {
                            if let Some(mut old) = w.take() {
                                old.kill_now();
                            }
                        }
                    }
                }
            }
        }));
    }

    async fn call_worker(&self, binary: &Path, req: Value) -> Result<Value, String> {
        self.ensure_reaper();
        let mut guard = self.worker.lock().await;
        if let Some(proc) = guard.as_ref()
            && proc.binary != binary
        {
            if let Some(mut old) = guard.take() {
                old.kill_now();
            }
        }
        if guard.is_none() {
            let proc = WorkerProcess::spawn(binary.to_path_buf()).await?;
            *guard = Some(proc);
        }
        let proc = guard.as_mut().expect("worker present");
        match proc.request(req).await {
            Ok(val) => Ok(val),
            Err(err) => {
                // Transport/timeout/protocol failure: drop child so the next call respawns cleanly.
                if let Some(mut old) = guard.take() {
                    old.kill_now();
                }
                Err(err)
            }
        }
    }

    async fn convert(&self, binary: &Path, gguf: &Path, out_dir: &Path) -> Result<(), String> {
        let val = self
            .call_worker(
                binary,
                json!({
                    "op": "convert",
                    "ggufPath": gguf.to_string_lossy(),
                    "outDir": out_dir.to_string_lossy(),
                }),
            )
            .await?;
        if val.get("ok").and_then(Value::as_bool) == Some(true) {
            Ok(())
        } else {
            let err = val
                .get("error")
                .and_then(Value::as_str)
                .unwrap_or("parakeet worker convert failed");
            Err(err.to_string())
        }
    }

    async fn transcribe(
        &self,
        binary: &Path,
        model_dir: &Path,
        audio_path: &Path,
    ) -> Result<TranscribeAudioReply, String> {
        let val = self
            .call_worker(
                binary,
                json!({
                    "op": "transcribe",
                    "modelDir": model_dir.to_string_lossy(),
                    "audioPath": audio_path.to_string_lossy(),
                    "sampleRate": SAMPLE_RATE,
                    "format": "pcm_s16le",
                }),
            )
            .await?;
        if val.get("ok").and_then(Value::as_bool) == Some(true) {
            let text = val
                .get("text")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            let verdict = val
                .get("verdict")
                .and_then(Value::as_str)
                .unwrap_or("speech")
                .to_string();
            Ok(TranscribeAudioReply { text, verdict })
        } else {
            let err = val
                .get("error")
                .and_then(Value::as_str)
                .unwrap_or("parakeet worker transcribe failed");
            Err(err.to_string())
        }
    }

    async fn unload_if_running(&self) {
        let mut guard = self.worker.lock().await;
        if let Some(proc) = guard.as_mut() {
            let res = tokio::time::timeout(
                Duration::from_millis(500),
                proc.request(json!({ "op": "unload" })),
            )
            .await;
            if !matches!(res, Ok(Ok(_)))
                && let Some(mut old) = guard.take()
            {
                old.kill_now();
            }
        }
    }

    async fn kill_worker_if_running(&self) {
        let mut guard = self.worker.lock().await;
        if let Some(mut old) = guard.take() {
            old.kill_now();
        }
    }

    fn shutdown(&self) {
        self.reaper_cancel.cancel();
        if let Some(h) = self.reaper.lock().unwrap_or_else(|e| e.into_inner()).take() {
            h.abort();
        }
        if let Ok(mut guard) = self.worker.try_lock()
            && let Some(mut old) = guard.take()
        {
            old.kill_now();
        }
    }
}

#[derive(Debug)]
struct InnerConfig {
    platform_supported: bool,
    catalog: DictationCatalog,
    cohere_catalog: DictationCatalog,
    cohere_2b_catalog: DictationCatalog,
    worker_override: Option<PathBuf>,
    free_space_override: Option<u64>,
}

#[derive(Debug, Clone, Default)]
struct DownloadSnapshot {
    model_id: Option<String>,
    phase: String,
    failure: Option<String>,
}

struct ActiveDownload {
    model_id: String,
    cancel: CancellationToken,
    handle: JoinHandle<()>,
}

struct StagedTake {
    next_seq: u64,
    bytes: Vec<u8>,
    updated_at: Instant,
}

pub struct DictationManager {
    data_dir: PathBuf,
    config: Mutex<InnerConfig>,
    download_snapshot: Arc<Mutex<DownloadSnapshot>>,
    active_download: tokio::sync::Mutex<Option<ActiveDownload>>,
    staged_takes: Mutex<BTreeMap<String, StagedTake>>,
    runner: Arc<ParakeetRunner>,
}

impl Drop for DictationManager {
    fn drop(&mut self) {
        self.runner.shutdown();
    }
}

impl DictationManager {
    pub fn new(data_dir: PathBuf) -> Self {
        Self {
            data_dir,
            config: Mutex::new(InnerConfig {
                platform_supported: cfg!(all(target_os = "macos", target_arch = "aarch64")),
                catalog: DictationCatalog::default(),
                cohere_catalog: DictationCatalog::cohere(),
                cohere_2b_catalog: DictationCatalog::cohere_2b(),
                worker_override: None,
                free_space_override: None,
            }),
            download_snapshot: Arc::new(Mutex::new(DownloadSnapshot {
                model_id: None,
                phase: "idle".into(),
                failure: None,
            })),
            active_download: tokio::sync::Mutex::new(None),
            staged_takes: Mutex::new(BTreeMap::new()),
            runner: Arc::new(ParakeetRunner::new()),
        }
    }

    /// Test helper: override platform support, model catalog/URL, worker path, or free space.
    pub fn configure_test_overrides(
        &self,
        platform_supported: bool,
        catalog: DictationCatalog,
        worker_override: Option<PathBuf>,
        free_space_override: Option<u64>,
    ) {
        let mut cfg = self.config.lock().unwrap_or_else(|e| e.into_inner());
        cfg.platform_supported = platform_supported;
        cfg.catalog = catalog;
        cfg.worker_override = worker_override;
        cfg.free_space_override = free_space_override;
    }

    /// Test helper: override the Cohere Transcribe 2.0 Nano catalog (e.g. loopback mock URLs).
    pub fn set_cohere_catalog_for_test(&self, catalog: DictationCatalog) {
        let mut cfg = self.config.lock().unwrap_or_else(|e| e.into_inner());
        cfg.cohere_catalog = catalog;
    }

    /// Test helper: override the Cohere Transcribe 2.0 (2B) catalog (e.g. loopback mock URLs).
    pub fn set_cohere_2b_catalog_for_test(&self, catalog: DictationCatalog) {
        let mut cfg = self.config.lock().unwrap_or_else(|e| e.into_inner());
        cfg.cohere_2b_catalog = catalog;
    }

    fn snapshot_config(
        &self,
        model_id: Option<&str>,
    ) -> Result<(bool, DictationCatalog, Option<PathBuf>, Option<u64>), String> {
        let cfg = self.config.lock().unwrap_or_else(|e| e.into_inner());
        let catalog = match model_id.map(str::trim).filter(|s| !s.is_empty()) {
            None => cfg.catalog.clone(),
            Some(id) if id == cfg.catalog.model_id || id == MODEL_ID => cfg.catalog.clone(),
            Some(id) if id == cfg.cohere_catalog.model_id || id == COHERE_MODEL_ID => {
                cfg.cohere_catalog.clone()
            }
            Some(id) if id == cfg.cohere_2b_catalog.model_id || id == COHERE_2B_MODEL_ID => {
                cfg.cohere_2b_catalog.clone()
            }
            Some(other) => return Err(format!("Unsupported dictation model: {other}")),
        };
        let worker = match &cfg.worker_override {
            Some(path) => is_executable_file(path).then(|| path.clone()),
            None => resolve_worker_binary(&self.data_dir),
        };
        Ok((
            cfg.platform_supported,
            catalog,
            worker,
            cfg.free_space_override,
        ))
    }

    fn current_status_sync(
        &self,
        catalog: &DictationCatalog,
        platform_supported: bool,
        worker: Option<&PathBuf>,
        active_model_id: Option<&str>,
    ) -> DictationStatus {
        let (_, folder, part, _) = model_paths(&self.data_dir, catalog);
        let task_active = active_model_id == Some(catalog.model_id.as_str());
        // Lock snapshot before inspecting folder/.part so rename + installed phase update atomically.
        let snap = {
            let guard = self
                .download_snapshot
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if guard.model_id.as_deref() == Some(catalog.model_id.as_str()) {
                guard.clone()
            } else {
                DownloadSnapshot {
                    model_id: None,
                    phase: "idle".into(),
                    failure: None,
                }
            }
        };
        let installed = is_installed(&folder, catalog);
        let part_bytes = regular_file_len(&part).unwrap_or(0);

        let (phase, failure) = if task_active {
            (snap.phase, snap.failure)
        } else if installed {
            ("installed".to_string(), None)
        } else if matches!(
            snap.phase.as_str(),
            "failed_check" | "not_found" | "failed_install"
        ) {
            (snap.phase, snap.failure)
        } else if snap.phase == "paused" {
            ("paused".to_string(), snap.failure)
        } else if part_bytes > 0 {
            ("paused".to_string(), None)
        } else {
            ("idle".to_string(), None)
        };

        DictationStatus {
            platform_supported,
            worker_available: worker.is_some(),
            model_id: catalog.model_id.clone(),
            title: catalog.title.clone(),
            installed,
            phase,
            part_bytes,
            total_bytes: catalog.bytes,
            converted_bytes: catalog.converted_bytes,
            failure,
        }
    }

    pub async fn status(&self) -> Result<DictationStatus, String> {
        self.status_for(None).await
    }

    pub async fn status_for(&self, model_id: Option<&str>) -> Result<DictationStatus, String> {
        let (platform_supported, catalog, worker, _) = self.snapshot_config(model_id)?;
        let active_guard = self.active_download.lock().await;
        let active_model_id = active_guard
            .as_ref()
            .filter(|a| !a.handle.is_finished())
            .map(|a| a.model_id.clone());
        drop(active_guard);
        Ok(self.current_status_sync(
            &catalog,
            platform_supported,
            worker.as_ref(),
            active_model_id.as_deref(),
        ))
    }

    pub async fn start_download(&self) -> Result<DictationStatus, String> {
        self.start_download_for(None).await
    }

    pub async fn start_download_for(
        &self,
        model_id: Option<&str>,
    ) -> Result<DictationStatus, String> {
        self.start_download_with_env_for(model_id, |key| std::env::var(key).ok())
            .await
    }

    pub async fn start_download_with_env(
        &self,
        get_env: impl Fn(&str) -> Option<String>,
    ) -> Result<DictationStatus, String> {
        self.start_download_with_env_for(None, get_env).await
    }

    pub async fn start_download_with_env_for(
        &self,
        model_id: Option<&str>,
        get_env: impl Fn(&str) -> Option<String>,
    ) -> Result<DictationStatus, String> {
        if let Some(msg) = crate::privacy::blocked_message("Speech model downloads", get_env) {
            return Err(msg);
        }

        let (platform_supported, catalog, worker, free_space_override) =
            self.snapshot_config(model_id)?;
        if !platform_supported {
            return Err("On-device Parakeet dictation requires an Apple Silicon Mac.".into());
        }
        let Some(worker_bin) = worker else {
            return Err("Parakeet worker binary (harness-nano) was not found on this Mac.".into());
        };

        let mut active_guard = self.active_download.lock().await;
        if let Some(existing) = active_guard.as_ref().filter(|a| !a.handle.is_finished()) {
            if existing.model_id == catalog.model_id {
                return Ok(self.current_status_sync(
                    &catalog,
                    platform_supported,
                    Some(&worker_bin),
                    Some(&existing.model_id),
                ));
            }
            return Err(format!(
                "Another speech model download ({}) is already in progress.",
                existing.model_id
            ));
        }

        let (root, folder, part, staging) = model_paths(&self.data_dir, &catalog);
        if is_installed(&folder, &catalog) {
            return Ok(self.current_status_sync(
                &catalog,
                platform_supported,
                Some(&worker_bin),
                None,
            ));
        }

        let mut have_part = regular_file_len(&part).unwrap_or(0);
        if have_part > catalog.bytes {
            let _ = std::fs::remove_file(&part);
            have_part = 0;
        }
        let need = catalog.bytes.saturating_sub(have_part) + catalog.converted_bytes;
        let free = free_space_override.or_else(|| available_disk_space(&root));
        if let Some(avail) = free
            && avail < need
        {
            return Err(format!(
                "Not enough free space: the speech model needs {} MB and {} MB is free.",
                mb(need),
                mb(avail)
            ));
        }

        std::fs::create_dir_all(&root)
            .map_err(|e| format!("create dictation model dir {}: {e}", root.display()))?;

        {
            let mut snap = self
                .download_snapshot
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            snap.model_id = Some(catalog.model_id.clone());
            snap.phase = "downloading".into();
            snap.failure = None;
        }

        let cancel = CancellationToken::new();
        let task_cancel = cancel.clone();
        let snap_ref = self.download_snapshot.clone();
        let runner = self.runner.clone();
        let data_dir = self.data_dir.clone();
        let active_id = catalog.model_id.clone();

        let handle = tokio::spawn(async move {
            run_download_task(
                data_dir,
                catalog.clone(),
                worker_bin.clone(),
                part,
                staging,
                folder,
                task_cancel,
                snap_ref,
                runner,
            )
            .await;
        });

        *active_guard = Some(ActiveDownload {
            model_id: active_id.clone(),
            cancel,
            handle,
        });
        drop(active_guard);

        let (_, catalog_ref, worker_ref, _) = self.snapshot_config(model_id)?;
        Ok(self.current_status_sync(
            &catalog_ref,
            platform_supported,
            worker_ref.as_ref(),
            Some(&active_id),
        ))
    }

    pub async fn cancel_download(&self) -> Result<DictationStatus, String> {
        self.cancel_download_for(None).await
    }

    pub async fn cancel_download_for(
        &self,
        model_id: Option<&str>,
    ) -> Result<DictationStatus, String> {
        let (platform_supported, catalog, worker, _) = self.snapshot_config(model_id)?;
        let mut active_guard = self.active_download.lock().await;
        let matches_active = active_guard
            .as_ref()
            .is_some_and(|a| a.model_id == catalog.model_id);
        let active = if matches_active {
            active_guard.take()
        } else {
            None
        };
        let other_active = active_guard
            .as_ref()
            .filter(|a| !a.handle.is_finished())
            .map(|a| a.model_id.clone());
        drop(active_guard);

        if let Some(a) = active {
            a.cancel.cancel();
            let _ = tokio::time::timeout(Duration::from_secs(5), a.handle).await;
            let mut snap = self
                .download_snapshot
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if snap.model_id.as_deref() == Some(catalog.model_id.as_str())
                && matches!(
                    snap.phase.as_str(),
                    "downloading" | "checking" | "installing"
                )
            {
                snap.phase = "paused".into();
            }
        }
        Ok(self.current_status_sync(
            &catalog,
            platform_supported,
            worker.as_ref(),
            other_active.as_deref(),
        ))
    }

    pub async fn remove_model(&self) -> Result<DictationStatus, String> {
        self.remove_model_for(None).await
    }

    pub async fn remove_model_for(&self, model_id: Option<&str>) -> Result<DictationStatus, String> {
        let (platform_supported, catalog, worker, _) = self.snapshot_config(model_id)?;
        let active = {
            let mut active_guard = self.active_download.lock().await;
            if active_guard
                .as_ref()
                .is_some_and(|a| a.model_id == catalog.model_id)
            {
                active_guard.take()
            } else {
                None
            }
        };
        if let Some(a) = active {
            a.cancel.cancel();
            let _ = tokio::time::timeout(Duration::from_secs(5), a.handle).await;
        }
        self.runner.unload_if_running().await;

        let (_, folder, part, staging) = model_paths(&self.data_dir, &catalog);
        let _ = std::fs::remove_file(&part);
        let _ = std::fs::remove_dir_all(&staging);
        let _ = std::fs::remove_dir_all(&folder);

        {
            let mut snap = self
                .download_snapshot
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if snap.model_id.as_deref() == Some(catalog.model_id.as_str()) {
                snap.phase = "idle".into();
                snap.failure = None;
            }
        }

        let active_guard = self.active_download.lock().await;
        let other_active = active_guard
            .as_ref()
            .filter(|a| !a.handle.is_finished())
            .map(|a| a.model_id.clone());
        drop(active_guard);

        Ok(self.current_status_sync(
            &catalog,
            platform_supported,
            worker.as_ref(),
            other_active.as_deref(),
        ))
    }

    pub async fn stage_chunk(
        &self,
        params: StageAudioChunkParams,
    ) -> Result<StageChunkReply, String> {
        validate_take_id(&params.take_id)?;
        let decoded = base64::engine::general_purpose::STANDARD
            .decode(params.audio_base64.trim())
            .map_err(|e| format!("Invalid audioBase64: {e}"))?;
        if decoded.is_empty() || !decoded.len().is_multiple_of(2) {
            return Err("Staged audio chunk must be non-empty even PCM16 bytes".into());
        }
        if decoded.len() > MAX_CHUNK_BYTES {
            return Err(format!(
                "Staged audio chunk exceeds {MAX_CHUNK_BYTES} bytes"
            ));
        }

        let now = Instant::now();
        let mut staged = self.staged_takes.lock().unwrap_or_else(|e| e.into_inner());
        staged.retain(|_, take| now.duration_since(take.updated_at) < STAGED_TAKE_TTL);

        if let Some(existing) = staged.get_mut(&params.take_id) {
            if params.seq != existing.next_seq {
                return Err(format!(
                    "Out-of-order audio chunk seq {}: expected {}",
                    params.seq, existing.next_seq
                ));
            }
            let next_len = existing.bytes.len().saturating_add(decoded.len());
            if next_len > MAX_AUDIO_BYTES {
                return Err(format!(
                    "Staged audio exceeds maximum duration ({MAX_AUDIO_BYTES} bytes)"
                ));
            }
            existing.bytes.extend_from_slice(&decoded);
            existing.next_seq = existing.next_seq.saturating_add(1);
            existing.updated_at = now;
            return Ok(StageChunkReply {
                take_id: params.take_id,
                seq: params.seq,
                staged_bytes: existing.bytes.len(),
            });
        }

        if params.seq != 0 {
            return Err(format!(
                "First audio chunk for take {} must have seq 0",
                params.take_id
            ));
        }
        if staged.len() >= MAX_STAGED_TAKES {
            return Err("Too many staged audio takes in progress".into());
        }
        let staged_bytes = decoded.len();
        staged.insert(
            params.take_id.clone(),
            StagedTake {
                next_seq: 1,
                bytes: decoded,
                updated_at: now,
            },
        );
        Ok(StageChunkReply {
            take_id: params.take_id,
            seq: params.seq,
            staged_bytes,
        })
    }

    pub async fn transcribe(
        &self,
        params: TranscribeAudioParams,
    ) -> Result<TranscribeAudioReply, String> {
        let pcm_bytes = match (params.take_id.as_deref(), params.audio_base64.as_deref()) {
            (Some(take_id), None) => {
                validate_take_id(take_id)?;
                validate_audio_params(params.format.as_deref(), params.sample_rate, 0, false)?;
                let take = {
                    let now = Instant::now();
                    let mut staged = self.staged_takes.lock().unwrap_or_else(|e| e.into_inner());
                    staged.retain(|_, t| now.duration_since(t.updated_at) < STAGED_TAKE_TTL);
                    staged.remove(take_id)
                }
                .ok_or_else(|| format!("No staged audio take found for takeId {take_id}"))?;
                validate_audio_params(
                    params.format.as_deref(),
                    params.sample_rate,
                    take.bytes.len(),
                    false,
                )?;
                take.bytes
            }
            (None, Some(b64)) => {
                let decoded = base64::engine::general_purpose::STANDARD
                    .decode(b64.trim())
                    .map_err(|e| format!("Invalid audioBase64: {e}"))?;
                validate_audio_params(
                    params.format.as_deref(),
                    params.sample_rate,
                    decoded.len(),
                    true,
                )?;
                decoded
            }
            (Some(_), Some(_)) => {
                return Err("Specify either takeId or audioBase64, not both".into());
            }
            (None, None) => {
                return Err("Missing audioBase64 or takeId".into());
            }
        };

        let (platform_supported, catalog, worker, _) =
            self.snapshot_config(params.model_id.as_deref())?;
        if !platform_supported {
            return Err("On-device Parakeet dictation requires an Apple Silicon Mac.".into());
        }
        let (_, folder, _, _) = model_paths(&self.data_dir, &catalog);
        if !is_installed(&folder, &catalog) {
            return Err("Dictation model is not downloaded on this Mac.".into());
        }
        let Some(worker_bin) = worker else {
            return Err("Parakeet worker binary (harness-nano) was not found on this Mac.".into());
        };

        let temp_file = TempAudioFile::create_0600(&pcm_bytes)?;
        self.runner
            .transcribe(&worker_bin, &folder, temp_file.path())
            .await
    }

    pub fn shutdown(&self) {
        if let Ok(mut guard) = self.active_download.try_lock()
            && let Some(active) = guard.take()
        {
            active.cancel.cancel();
            active.handle.abort();
        }
        self.runner.shutdown();
    }
}

#[allow(clippy::too_many_arguments)]
async fn run_download_task(
    _data_dir: PathBuf,
    catalog: DictationCatalog,
    worker_bin: PathBuf,
    part: PathBuf,
    staging: PathBuf,
    folder: PathBuf,
    cancel: CancellationToken,
    snap: Arc<Mutex<DownloadSnapshot>>,
    runner: Arc<ParakeetRunner>,
) {
    let model_id_str = catalog.model_id.clone();
    let set_phase = |phase: &str, failure: Option<String>| {
        let mut s = snap.lock().unwrap_or_else(|e| e.into_inner());
        s.model_id = Some(model_id_str.clone());
        s.phase = phase.to_string();
        s.failure = failure;
    };

    if part.exists() && !part.is_file() {
        let _ = std::fs::remove_dir_all(&part);
    }
    let client = match reqwest::Client::builder()
        .user_agent(DOWNLOAD_USER_AGENT)
        .connect_timeout(Duration::from_secs(20))
        .build()
    {
        Ok(c) => c,
        Err(e) => {
            set_phase("paused", Some(format!("HTTP client error: {e}")));
            return;
        }
    };

    let mut offset = regular_file_len(&part).unwrap_or(0);
    if offset > catalog.bytes {
        let _ = std::fs::remove_file(&part);
        offset = 0;
    }

    if offset < catalog.bytes {
        let mut req = client.get(&catalog.url);
        if offset > 0 {
            req = req.header(reqwest::header::RANGE, format!("bytes={offset}-"));
        }

        let resp = tokio::select! {
            _ = cancel.cancelled() => {
                set_phase("paused", None);
                return;
            }
            res = req.send() => match res {
                Ok(r) => r,
                Err(e) => {
                    set_phase("paused", Some(format!("Download request failed: {e}")));
                    return;
                }
            }
        };

        let status = resp.status();
        if status == reqwest::StatusCode::NOT_FOUND || status == reqwest::StatusCode::GONE {
            set_phase(
                "not_found",
                Some(format!(
                    "The speech model isn't at its download address any more (HTTP {}).",
                    status.as_u16()
                )),
            );
            return;
        }
        if !status.is_success() {
            set_phase(
                "paused",
                Some(format!("Download failed with HTTP {}", status.as_u16())),
            );
            return;
        }

        let append = offset > 0 && status == reqwest::StatusCode::PARTIAL_CONTENT;
        let mut file = match if append {
            std::fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(&part)
        } else {
            std::fs::OpenOptions::new()
                .create(true)
                .write(true)
                .truncate(true)
                .open(&part)
        } {
            Ok(f) => f,
            Err(e) => {
                set_phase("paused", Some(format!("Failed to open download file: {e}")));
                return;
            }
        };

        let mut resp = resp;
        loop {
            let chunk = tokio::select! {
                _ = cancel.cancelled() => {
                    let _ = file.flush();
                    set_phase("paused", None);
                    return;
                }
                next = resp.chunk() => match next {
                    Ok(c) => c,
                    Err(e) => {
                        let _ = file.flush();
                        set_phase("paused", Some(format!("Download stream error: {e}")));
                        return;
                    }
                }
            };
            let Some(bytes) = chunk else {
                break;
            };
            if let Err(e) = file.write_all(&bytes) {
                set_phase(
                    "paused",
                    Some(format!("Failed writing model download: {e}")),
                );
                return;
            }
        }
        if let Err(e) = file.flush() {
            set_phase(
                "paused",
                Some(format!("Failed flushing model download: {e}")),
            );
            return;
        }
    }

    if cancel.is_cancelled() {
        set_phase("paused", None);
        return;
    }

    set_phase("checking", None);
    let actual_size = regular_file_len(&part).unwrap_or(0);
    let actual_sha = sha256_file(&part).ok();
    if actual_size != catalog.bytes || actual_sha.as_deref() != Some(catalog.sha256.as_str()) {
        let _ = std::fs::remove_file(&part);
        set_phase(
            "failed_check",
            Some("The download failed its check and was deleted.".into()),
        );
        return;
    }

    if cancel.is_cancelled() {
        set_phase("paused", None);
        return;
    }

    set_phase("installing", None);
    let _ = std::fs::remove_dir_all(&staging);
    if let Err(e) = std::fs::create_dir_all(&staging) {
        set_phase("failed_install", Some(format!("create staging dir: {e}")));
        return;
    }

    match catalog.format {
        CatalogFormat::Gguf => {
            let convert_res = tokio::select! {
                biased;
                _ = cancel.cancelled() => {
                    runner.kill_worker_if_running().await;
                    let _ = std::fs::remove_dir_all(&staging);
                    set_phase("paused", None);
                    return;
                }
                res = runner.convert(&worker_bin, &part, &staging) => res,
            };
            if let Err(e) = convert_res {
                let _ = std::fs::remove_dir_all(&staging);
                if cancel.is_cancelled() {
                    set_phase("paused", None);
                } else {
                    set_phase("failed_install", Some(e));
                }
                return;
            }
        }
        CatalogFormat::Prebuilt => {
            let aux_specs = [
                (
                    CONFIG_NAME,
                    catalog.config_url.as_str(),
                    catalog.config_sha256.as_str(),
                    catalog.config_bytes,
                    true,
                ),
                (
                    LICENSE_NAME,
                    catalog.license_url.as_str(),
                    catalog.license_sha256.as_str(),
                    catalog.license_bytes,
                    false,
                ),
                (
                    NOTICE_NAME,
                    catalog.notice_url.as_str(),
                    catalog.notice_sha256.as_str(),
                    catalog.notice_bytes,
                    false,
                ),
            ];
            for (name, url, expected_sha, expected_bytes, required) in aux_specs {
                if url.is_empty() {
                    if required {
                        let _ = std::fs::remove_dir_all(&staging);
                        set_phase("failed_install", Some(format!("Missing URL for {name}")));
                        return;
                    }
                    continue;
                }
                if let Err((phase, failure)) = download_aux_file(
                    &client,
                    url,
                    &staging.join(name),
                    expected_bytes,
                    expected_sha,
                    &cancel,
                )
                .await
                {
                    let _ = std::fs::remove_dir_all(&staging);
                    set_phase(phase, failure);
                    return;
                }
            }
            let dest_weights = staging.join(WEIGHTS_NAME);
            if let Err(rename_err) = std::fs::rename(&part, &dest_weights) {
                if let Err(copy_err) = std::fs::copy(&part, &dest_weights) {
                    let _ = std::fs::remove_dir_all(&staging);
                    set_phase(
                        "failed_install",
                        Some(format!("stage weights ({rename_err}): {copy_err}")),
                    );
                    return;
                }
            }
        }
    }
    if cancel.is_cancelled() {
        let _ = std::fs::remove_dir_all(&staging);
        set_phase("paused", None);
        return;
    }

    let Some(weights_len) = regular_file_len(&staging.join(WEIGHTS_NAME)) else {
        let _ = std::fs::remove_dir_all(&staging);
        set_phase("failed_install", Some("Converted weights missing".into()));
        return;
    };
    let Some(config_len) = regular_file_len(&staging.join(CONFIG_NAME)) else {
        let _ = std::fs::remove_dir_all(&staging);
        set_phase("failed_install", Some("Converted config missing".into()));
        return;
    };

    let marker_text = format!(
        "sha256 {}\nweights {}\nconfig {}\nengine {}\n",
        catalog.sha256, weights_len, config_len, catalog.engine_tag
    );
    if let Err(e) = std::fs::write(staging.join(MARKER_NAME), marker_text) {
        let _ = std::fs::remove_dir_all(&staging);
        set_phase("failed_install", Some(format!("write marker: {e}")));
        return;
    }

    {
        let mut s = snap.lock().unwrap_or_else(|e| e.into_inner());
        if cancel.is_cancelled() {
            let _ = std::fs::remove_dir_all(&staging);
            s.phase = "paused".into();
            s.failure = None;
            return;
        }
        if folder.exists() {
            let _ = std::fs::remove_dir_all(&folder);
        }
        if let Err(e) = std::fs::rename(&staging, &folder) {
            let _ = std::fs::remove_dir_all(&staging);
            s.phase = "failed_install".into();
            s.failure = Some(format!("rename model dir: {e}"));
            return;
        }
        let _ = std::fs::remove_file(&part);
        s.model_id = Some(model_id_str);
        s.phase = "installed".into();
        s.failure = None;
    }
}

async fn download_aux_file(
    client: &reqwest::Client,
    url: &str,
    dest: &Path,
    expected_bytes: u64,
    expected_sha: &str,
    cancel: &CancellationToken,
) -> Result<(), (&'static str, Option<String>)> {
    let resp = tokio::select! {
        _ = cancel.cancelled() => return Err(("paused", None)),
        res = client.get(url).send() => res.map_err(|e| ("paused", Some(format!("Download request failed: {e}"))))?,
    };
    let status = resp.status();
    if status == reqwest::StatusCode::NOT_FOUND || status == reqwest::StatusCode::GONE {
        return Err((
            "not_found",
            Some(format!(
                "The speech model isn't at its download address any more (HTTP {}).",
                status.as_u16()
            )),
        ));
    }
    if !status.is_success() {
        return Err((
            "paused",
            Some(format!("Download failed with HTTP {}", status.as_u16())),
        ));
    }
    let bytes = tokio::select! {
        _ = cancel.cancelled() => return Err(("paused", None)),
        res = resp.bytes() => res.map_err(|e| ("paused", Some(format!("Download stream error: {e}"))))?,
    };
    if expected_bytes > 0 && bytes.len() as u64 != expected_bytes {
        return Err((
            "failed_check",
            Some("The download failed its check and was deleted.".into()),
        ));
    }
    if !expected_sha.is_empty() {
        let digest = sha2::Sha256::digest(&bytes);
        let mut hex = String::with_capacity(64);
        for b in digest {
            use std::fmt::Write;
            let _ = write!(hex, "{b:02x}");
        }
        if hex != expected_sha {
            return Err((
                "failed_check",
                Some("The download failed its check and was deleted.".into()),
            ));
        }
    }
    std::fs::write(dest, &bytes)
        .map_err(|e| ("failed_install", Some(format!("Failed writing file: {e}"))))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    fn make_executable(path: &Path, body: &str) {
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent).unwrap();
        }
        std::fs::write(path, body).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mut perms = std::fs::metadata(path).unwrap().permissions();
            perms.set_mode(0o755);
            std::fs::set_permissions(path, perms).unwrap();
        }
    }

    fn sha256_hex(bytes: &[u8]) -> String {
        let digest = sha2::Sha256::digest(bytes);
        let mut out = String::with_capacity(64);
        for b in digest {
            use std::fmt::Write;
            let _ = write!(out, "{b:02x}");
        }
        out
    }

    #[test]
    fn transcription_vectors_match() {
        let raw = include_str!("../../../apps/parity/vectors/transcription.json");
        let v: serde_json::Value = serde_json::from_str(raw).unwrap();

        let cat = &v["catalog"];
        let def = DictationCatalog::default();
        assert_eq!(cat["modelId"].as_str().unwrap(), def.model_id);
        assert_eq!(cat["title"].as_str().unwrap(), def.title);
        assert_eq!(cat["fileName"].as_str().unwrap(), def.file_name);
        assert_eq!(cat["sha256"].as_str().unwrap(), def.sha256);
        assert_eq!(cat["bytes"].as_u64().unwrap(), def.bytes);
        assert_eq!(cat["convertedBytes"].as_u64().unwrap(), def.converted_bytes);
        assert_eq!(cat["engineTag"].as_str().unwrap(), def.engine_tag);

        let cohere_cat = &v["cohereCatalog"];
        let cohere_def = DictationCatalog::cohere();
        assert_eq!(cohere_cat["modelId"].as_str().unwrap(), cohere_def.model_id);
        assert_eq!(cohere_cat["title"].as_str().unwrap(), cohere_def.title);
        assert_eq!(
            cohere_cat["fileName"].as_str().unwrap(),
            cohere_def.file_name
        );
        assert_eq!(cohere_cat["sha256"].as_str().unwrap(), cohere_def.sha256);
        assert_eq!(cohere_cat["bytes"].as_u64().unwrap(), cohere_def.bytes);
        assert_eq!(
            cohere_cat["convertedBytes"].as_u64().unwrap(),
            cohere_def.converted_bytes
        );
        assert_eq!(
            cohere_cat["engineTag"].as_str().unwrap(),
            cohere_def.engine_tag
        );

        let cohere_2b_cat = &v["cohere2BCatalog"];
        let cohere_2b_def = DictationCatalog::cohere_2b();
        assert_eq!(
            cohere_2b_cat["modelId"].as_str().unwrap(),
            cohere_2b_def.model_id
        );
        assert_eq!(
            cohere_2b_cat["title"].as_str().unwrap(),
            cohere_2b_def.title
        );
        assert_eq!(
            cohere_2b_cat["fileName"].as_str().unwrap(),
            cohere_2b_def.file_name
        );
        assert_eq!(
            cohere_2b_cat["sha256"].as_str().unwrap(),
            cohere_2b_def.sha256
        );
        assert_eq!(
            cohere_2b_cat["bytes"].as_u64().unwrap(),
            cohere_2b_def.bytes
        );
        assert_eq!(
            cohere_2b_cat["convertedBytes"].as_u64().unwrap(),
            cohere_2b_def.converted_bytes
        );
        assert_eq!(
            cohere_2b_cat["engineTag"].as_str().unwrap(),
            cohere_2b_def.engine_tag
        );

        let lim = &v["audioLimits"];
        assert_eq!(lim["sampleRate"].as_u64().unwrap(), u64::from(SAMPLE_RATE));
        assert_eq!(
            lim["minTakeSamples"].as_u64().unwrap() as usize,
            MIN_TAKE_SAMPLES
        );
        assert_eq!(
            lim["maxTakeSamples"].as_u64().unwrap() as usize,
            MAX_TAKE_SAMPLES
        );
        assert_eq!(
            lim["maxAudioBytes"].as_u64().unwrap() as usize,
            MAX_AUDIO_BYTES
        );
        assert_eq!(
            lim["maxChunkBytes"].as_u64().unwrap() as usize,
            MAX_CHUNK_BYTES
        );

        for case in v["markerCases"].as_array().unwrap() {
            let name = case["name"].as_str().unwrap();
            let text = case["text"].as_str().unwrap();
            let w = case["weightsBytes"].as_u64();
            let c = case["configBytes"].as_u64();
            let expect = case["expectValid"].as_bool().unwrap();
            let parsed = parse_marker(text);
            let ok = marker_matches(parsed.as_ref(), &def.sha256, &def.engine_tag, w, c);
            assert_eq!(ok, expect, "markerCase {name}");
        }
    }

    #[test]
    fn worker_binary_resolution_order_and_ignores_path() {
        let tmp = tempfile::tempdir().unwrap();
        let data_dir = tmp.path().join("data");
        let exe_dir = tmp.path().join("exe");
        let parakeet_override = tmp.path().join("override/parakeet-worker");
        // The resolver looks for `harness-nano.exe` on Windows.
        let sibling = exe_dir.join(nano_binary_name());
        let managed = data_dir.join("bin").join(nano_binary_name());
        let nano_override = tmp.path().join("override").join(nano_binary_name());
        let path_dir = tmp.path().join("generic-path");
        let path_bin = path_dir.join(nano_binary_name());

        make_executable(&parakeet_override, "#!/bin/sh\n");
        make_executable(&sibling, "#!/bin/sh\n");
        make_executable(&managed, "#!/bin/sh\n");
        make_executable(&nano_override, "#!/bin/sh\n");
        make_executable(&path_bin, "#!/bin/sh\n");

        // 1. HARNESS_PARAKEET_BINARY wins over everything.
        assert_eq!(
            resolve_worker_binary_with(
                Some(&parakeet_override),
                Some(&exe_dir),
                &data_dir,
                Some(&nano_override),
            ),
            Some(parakeet_override.clone())
        );

        // 2. Sibling harness-nano beats managed and HARNESS_NANO_BINARY.
        assert_eq!(
            resolve_worker_binary_with(None, Some(&exe_dir), &data_dir, Some(&nano_override),),
            Some(sibling.clone())
        );

        // 3. data_dir/bin/harness-nano beats HARNESS_NANO_BINARY.
        std::fs::remove_file(&sibling).unwrap();
        assert_eq!(
            resolve_worker_binary_with(None, Some(&exe_dir), &data_dir, Some(&nano_override),),
            Some(managed.clone())
        );

        // 4. HARNESS_NANO_BINARY is used as explicit fallback.
        std::fs::remove_file(&managed).unwrap();
        assert_eq!(
            resolve_worker_binary_with(None, Some(&exe_dir), &data_dir, Some(&nano_override),),
            Some(nano_override.clone())
        );

        // 5. Generic PATH is never searched.
        assert_eq!(
            resolve_worker_binary_with(None, Some(&exe_dir), &data_dir, None),
            None
        );

        // 6. Non-executable file is ignored. Unix only: Windows has no execute bit.
        #[cfg(unix)]
        {
            let non_exec = tmp.path().join("non-exec");
            std::fs::write(&non_exec, "not executable").unwrap();
            assert_eq!(
                resolve_worker_binary_with(Some(&non_exec), None, &data_dir, None),
                None
            );
        }
    }

    #[tokio::test]
    async fn audio_and_staging_validation_rejects_bad_inputs() {
        // Pure takeId and audio parameter checks.
        for bad in ["", "../escape", "a/b", "a\\b", "bad\0id"] {
            assert!(validate_take_id(bad).is_err(), "takeId {bad:?} must fail");
        }
        assert!(validate_take_id("take-1_ok").is_ok());

        assert!(validate_audio_params(Some("wav"), Some(16_000), 3200, true).is_err());
        assert!(validate_audio_params(Some("pcm_s16le"), Some(44_100), 3200, true).is_err());
        assert!(validate_audio_params(Some("pcm_s16le"), Some(16_000), 3201, true).is_err());
        assert!(
            validate_audio_params(Some("pcm_s16le"), Some(16_000), MAX_AUDIO_BYTES + 2, false)
                .is_err()
        );
        assert!(
            validate_audio_params(Some("pcm_s16le"), Some(16_000), MAX_CHUNK_BYTES + 2, true)
                .is_err()
        );
        assert!(
            validate_audio_params(Some("pcm_s16le"), Some(16_000), MAX_CHUNK_BYTES, true).is_ok()
        );
        assert!(
            validate_audio_params(Some("pcm_s16le"), Some(16_000), MAX_AUDIO_BYTES, false).is_ok()
        );

        // Staging bounds on DictationManager.
        let dir = tempfile::tempdir().unwrap();
        let mgr = DictationManager::new(dir.path().to_path_buf());
        mgr.configure_test_overrides(true, DictationCatalog::default(), None, Some(1 << 40));

        let valid_chunk = base64::engine::general_purpose::STANDARD.encode(vec![0u8; 6400]);

        // Invalid takeId rejected.
        assert!(
            mgr.stage_chunk(StageAudioChunkParams {
                take_id: "../bad".into(),
                seq: 0,
                audio_base64: valid_chunk.clone(),
                target_device_id: None,
            })
            .await
            .is_err()
        );

        // Out-of-order seq (1 before 0) rejected.
        assert!(
            mgr.stage_chunk(StageAudioChunkParams {
                take_id: "take-seq".into(),
                seq: 1,
                audio_base64: valid_chunk.clone(),
                target_device_id: None,
            })
            .await
            .is_err()
        );

        // Valid seq 0 then duplicate seq 0 rejected.
        assert!(
            mgr.stage_chunk(StageAudioChunkParams {
                take_id: "take-seq".into(),
                seq: 0,
                audio_base64: valid_chunk.clone(),
                target_device_id: None,
            })
            .await
            .is_ok()
        );
        assert!(
            mgr.stage_chunk(StageAudioChunkParams {
                take_id: "take-seq".into(),
                seq: 0,
                audio_base64: valid_chunk.clone(),
                target_device_id: None,
            })
            .await
            .is_err()
        );

        // 4-take cap: takes 1..=3 succeed alongside "take-seq", 5th take rejected.
        for i in 1..MAX_STAGED_TAKES {
            assert!(
                mgr.stage_chunk(StageAudioChunkParams {
                    take_id: format!("cap-{i}"),
                    seq: 0,
                    audio_base64: valid_chunk.clone(),
                    target_device_id: None,
                })
                .await
                .is_ok()
            );
        }
        assert!(
            mgr.stage_chunk(StageAudioChunkParams {
                take_id: "cap-overflow".into(),
                seq: 0,
                audio_base64: valid_chunk,
                target_device_id: None,
            })
            .await
            .is_err()
        );
    }

    #[tokio::test]
    async fn download_refuses_under_privacy_killswitch() {
        let dir = tempfile::tempdir().unwrap();
        let mgr = DictationManager::new(dir.path().to_path_buf());
        mgr.configure_test_overrides(true, DictationCatalog::default(), None, Some(1 << 40));

        let err_dnt = mgr
            .start_download_with_env(|k| (k == "DO_NOT_TRACK").then(|| "1".into()))
            .await
            .unwrap_err();
        assert!(err_dnt.contains("DO_NOT_TRACK"), "{err_dnt}");

        let err_offline = mgr
            .start_download_with_env(|k| (k == "HARNESS_OFFLINE").then(|| "1".into()))
            .await
            .unwrap_err();
        assert!(err_offline.contains("HARNESS_OFFLINE"), "{err_offline}");

        let part_path = dir
            .path()
            .join("models/dictation")
            .join(format!("{MODEL_ID}.gguf.part"));
        assert!(!part_path.exists());
    }

    /// Off Apple Silicon (Windows included) the engine refuses a download and a
    /// transcription before any download or worker starts, which is why the
    /// worker-process tests below run on Unix only.
    #[tokio::test]
    async fn unsupported_platform_refuses_download_and_transcribe_before_the_worker() {
        let dir = tempfile::tempdir().unwrap();
        let mgr = DictationManager::new(dir.path().to_path_buf());
        assert_eq!(
            mgr.status().await.unwrap().platform_supported,
            cfg!(all(target_os = "macos", target_arch = "aarch64"))
        );

        let worker_bin = dir.path().join("never-spawned-worker");
        mgr.configure_test_overrides(
            false,
            DictationCatalog::default(),
            Some(worker_bin),
            Some(1 << 40),
        );
        let download = mgr.start_download_with_env(|_| None).await.unwrap_err();
        assert!(
            download.contains("requires an Apple Silicon Mac"),
            "{download}"
        );
        let pcm = base64::engine::general_purpose::STANDARD.encode(vec![1u8; 6400]);
        let transcribe = mgr
            .transcribe(TranscribeAudioParams {
                take_id: None,
                audio_base64: Some(pcm),
                format: Some("pcm_s16le".into()),
                sample_rate: Some(16_000),
                ..Default::default()
            })
            .await
            .unwrap_err();
        assert!(
            transcribe.contains("requires an Apple Silicon Mac"),
            "{transcribe}"
        );
        assert!(!dir.path().join("models").exists());
    }

    #[cfg(unix)]
    async fn spawn_range_server(
        body: Vec<u8>,
    ) -> (
        u16,
        Arc<Mutex<Vec<Option<u64>>>>,
        tokio::task::JoinHandle<()>,
    ) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let ranges = Arc::new(Mutex::new(Vec::new()));
        let ranges_ref = ranges.clone();
        let handle = tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                let body = body.clone();
                let ranges = ranges_ref.clone();
                tokio::spawn(async move {
                    let mut buf = [0u8; 4096];
                    let n = stream.read(&mut buf).await.unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]);
                    let range_start = req.lines().find_map(|line| {
                        let lower = line.to_ascii_lowercase();
                        lower
                            .strip_prefix("range: bytes=")?
                            .split('-')
                            .next()?
                            .trim()
                            .parse::<u64>()
                            .ok()
                    });
                    ranges.lock().unwrap().push(range_start);
                    if let Some(start) = range_start.filter(|s| (*s as usize) < body.len()) {
                        let start_usize = start as usize;
                        let slice = &body[start_usize..];
                        let header = format!(
                            "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\nContent-Range: bytes {}-{}/{}\r\nConnection: close\r\n\r\n",
                            slice.len(),
                            start_usize,
                            body.len() - 1,
                            body.len()
                        );
                        let _ = stream.write_all(header.as_bytes()).await;
                        let _ = stream.write_all(slice).await;
                    } else {
                        let header = format!(
                            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                            body.len()
                        );
                        let _ = stream.write_all(header.as_bytes()).await;
                        let _ = stream.write_all(&body).await;
                    }
                });
            }
        });
        (port, ranges, handle)
    }

    // Unix only: the engine never starts the speech worker on Windows (`platform_supported` is false there), and this fake worker is a POSIX script.
    #[cfg(unix)]
    #[tokio::test]
    async fn loopback_download_resumes_verifies_converts_and_removes() {
        let dir = tempfile::tempdir().unwrap();
        let synthetic_bytes: Vec<u8> = (0..16_384).map(|i| ((i * 131 + 7) % 251) as u8).collect();
        let synthetic_sha = sha256_hex(&synthetic_bytes);
        let (port, ranges, server) = spawn_range_server(synthetic_bytes.clone()).await;

        let worker_bin = dir.path().join("fake-parakeet-worker.py");
        make_executable(
            &worker_bin,
            r#"#!/usr/bin/env python3
import json, os, sys
for line in sys.stdin:
    req = json.loads(line)
    op = req.get("op")
    if op == "ping":
        print(json.dumps({"id": req["id"], "ok": True}), flush=True)
    elif op == "convert":
        out_dir = req["outDir"]
        os.makedirs(out_dir, exist_ok=True)
        with open(req["ggufPath"], "rb") as src, open(os.path.join(out_dir, "model.safetensors"), "wb") as dst:
            dst.write(src.read())
        with open(os.path.join(out_dir, "config.json"), "w") as cfg:
            cfg.write("{}")
        print(json.dumps({"id": req["id"], "ok": True}), flush=True)
    else:
        print(json.dumps({"id": req["id"], "ok": False, "error": "unexpected"}), flush=True)
"#,
        );

        let catalog = DictationCatalog {
            model_id: "synthetic-parakeet".into(),
            title: "Synthetic Parakeet".into(),
            file_name: "synthetic-parakeet.gguf".into(),
            url: format!("http://127.0.0.1:{port}/synthetic.gguf"),
            sha256: synthetic_sha,
            bytes: synthetic_bytes.len() as u64,
            converted_bytes: synthetic_bytes.len() as u64 + 64,
            engine_tag: ENGINE_TAG.into(),
            ..Default::default()
        };

        // Pre-seed half of the .part file to verify HTTP Range resume.
        let root = dir.path().join("models/dictation");
        std::fs::create_dir_all(&root).unwrap();
        let part_path = root.join("synthetic-parakeet.gguf.part");
        let half = synthetic_bytes.len() / 2;
        std::fs::write(&part_path, &synthetic_bytes[..half]).unwrap();

        let mgr = DictationManager::new(dir.path().to_path_buf());
        mgr.configure_test_overrides(
            true,
            catalog.clone(),
            Some(worker_bin.clone()),
            Some(1 << 40),
        );

        let initial = mgr.start_download_with_env(|_| None).await.unwrap();
        assert_eq!(initial.phase, "downloading");

        let final_status = tokio::time::timeout(std::time::Duration::from_secs(10), async {
            loop {
                let st = mgr.status().await.unwrap();
                if st.installed {
                    return st;
                }
                assert_ne!(st.phase, "failed_check", "{st:?}");
                assert_ne!(st.phase, "failed_install", "{st:?}");
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("loopback download installs");

        assert!(final_status.installed);
        assert_eq!(final_status.phase, "installed");
        assert!(!part_path.exists());
        assert!(root.join("synthetic-parakeet/model.safetensors").exists());
        assert!(root.join("synthetic-parakeet/config.json").exists());
        assert!(root.join("synthetic-parakeet/verified").exists());
        assert!(ranges.lock().unwrap().contains(&Some(half as u64)));

        // Remove cleans model folder, part, and staging.
        let removed = mgr.remove_model().await.unwrap();
        assert!(!removed.installed);
        assert_eq!(removed.phase, "idle");
        assert!(!root.join("synthetic-parakeet").exists());

        server.abort();
    }

    // Unix only: the engine never starts the speech worker on Windows (`platform_supported` is false there), and this fake worker is a POSIX script.
    #[cfg(unix)]
    #[tokio::test]
    async fn transcribe_uses_warm_worker_and_cleans_0600_temp_file() {
        let dir = tempfile::tempdir().unwrap();
        let spawns_log = dir.path().join("spawns.log");
        let modes_log = dir.path().join("modes.log");
        let paths_log = dir.path().join("paths.log");

        let worker_bin = dir.path().join("fake-parakeet-worker.py");
        let script = format!(
            r#"#!/usr/bin/env python3
import json, os, stat, sys
with open({spawns:?}, "a") as f:
    f.write("spawn\n")
for line in sys.stdin:
    req = json.loads(line)
    op = req.get("op")
    if op == "ping":
        print(json.dumps({{"id": req["id"], "ok": True}}), flush=True)
    elif op == "transcribe":
        audio_path = req["audioPath"]
        mode = stat.S_IMODE(os.stat(audio_path).st_mode)
        with open({modes_log:?}, "a") as mf:
            mf.write(f"{{mode:04o}}\n")
        with open({paths_log:?}, "a") as pf:
            pf.write(audio_path + "\n")
        size = os.path.getsize(audio_path)
        if size == 6402:
            print(json.dumps({{"id": req["id"], "ok": False, "error": "synthetic worker error"}}), flush=True)
        else:
            print(json.dumps({{"id": req["id"], "ok": True, "text": "hello world", "verdict": "speech"}}), flush=True)
"#,
            spawns = spawns_log.to_string_lossy().as_ref(),
            modes_log = modes_log.to_string_lossy().as_ref(),
            paths_log = paths_log.to_string_lossy().as_ref(),
        );
        make_executable(&worker_bin, &script);

        let catalog = DictationCatalog {
            model_id: "synthetic-parakeet".into(),
            title: "Synthetic Parakeet".into(),
            file_name: "synthetic-parakeet.gguf".into(),
            url: "https://example.invalid/synthetic.gguf".into(),
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad".into(),
            bytes: 32,
            converted_bytes: 64,
            engine_tag: ENGINE_TAG.into(),
            ..Default::default()
        };

        let mgr = DictationManager::new(dir.path().to_path_buf());
        mgr.configure_test_overrides(true, catalog.clone(), Some(worker_bin), Some(1 << 40));

        // Refuses when model is not installed yet.
        let pcm_small = base64::engine::general_purpose::STANDARD.encode(vec![1u8; 6400]);
        let missing_err = mgr
            .transcribe(TranscribeAudioParams {
                take_id: None,
                audio_base64: Some(pcm_small.clone()),
                format: Some("pcm_s16le".into()),
                sample_rate: Some(16_000),
                ..Default::default()
            })
            .await
            .unwrap_err();
        assert!(
            missing_err.contains("Dictation model is not downloaded on this Mac"),
            "{missing_err}"
        );

        // Install synthetic verified model checkpoint on disk.
        let model_dir = dir.path().join("models/dictation/synthetic-parakeet");
        std::fs::create_dir_all(&model_dir).unwrap();
        std::fs::write(model_dir.join("model.safetensors"), b"weights").unwrap();
        std::fs::write(model_dir.join("config.json"), b"{}").unwrap();
        std::fs::write(
            model_dir.join("verified"),
            format!(
                "sha256 {}\nweights 7\nconfig 2\nengine {}\n",
                catalog.sha256, ENGINE_TAG
            ),
        )
        .unwrap();

        // 1. Single-shot transcribe.
        let r1 = mgr
            .transcribe(TranscribeAudioParams {
                take_id: None,
                audio_base64: Some(pcm_small),
                format: Some("pcm_s16le".into()),
                sample_rate: Some(16_000),
                ..Default::default()
            })
            .await
            .unwrap();
        assert_eq!(r1.text, "hello world");
        assert_eq!(r1.verdict, "speech");

        // 2. Staged multi-chunk transcribe (> 480 KB across 2 chunks) reuses warm worker.
        let chunk = base64::engine::general_purpose::STANDARD.encode(vec![2u8; 300_000]);
        mgr.stage_chunk(StageAudioChunkParams {
            take_id: "take-staged".into(),
            seq: 0,
            audio_base64: chunk.clone(),
            target_device_id: None,
        })
        .await
        .unwrap();
        mgr.stage_chunk(StageAudioChunkParams {
            take_id: "take-staged".into(),
            seq: 1,
            audio_base64: chunk,
            target_device_id: None,
        })
        .await
        .unwrap();
        let r2 = mgr
            .transcribe(TranscribeAudioParams {
                take_id: Some("take-staged".into()),
                audio_base64: None,
                format: Some("pcm_s16le".into()),
                sample_rate: Some(16_000),
                ..Default::default()
            })
            .await
            .unwrap();
        assert_eq!(r2.text, "hello world");

        // 3. Failing worker call still cleans up its temp file.
        let pcm_fail = base64::engine::general_purpose::STANDARD.encode(vec![3u8; 6402]);
        assert!(
            mgr.transcribe(TranscribeAudioParams {
                take_id: None,
                audio_base64: Some(pcm_fail),
                format: Some("pcm_s16le".into()),
                sample_rate: Some(16_000),
                ..Default::default()
            })
            .await
            .is_err()
        );

        let spawns = std::fs::read_to_string(&spawns_log).unwrap();
        assert_eq!(
            spawns.lines().count(),
            1,
            "worker must stay warm across takes"
        );

        let modes = std::fs::read_to_string(&modes_log).unwrap();
        for mode in modes.lines() {
            assert_eq!(mode, "0600", "temp audio file must be 0600");
        }

        let paths = std::fs::read_to_string(&paths_log).unwrap();
        for p in paths.lines() {
            assert!(!Path::new(p).exists(), "temp file leaked: {p}");
        }
        mgr.shutdown();
    }

    #[tokio::test]
    async fn staging_rejects_overlong_take_id_skipped_seq_cumulative_cap_and_expires_after_ttl() {
        // 1. takeId boundary: 64 chars ok, 65 chars rejected.
        let id64 = "a".repeat(64);
        let id65 = "a".repeat(65);
        assert!(validate_take_id(&id64).is_ok());
        assert!(validate_take_id(&id65).is_err());

        // Also reject missing format / sampleRate / both-set / both-missing / oversized single-shot.
        assert!(validate_audio_params(None, Some(16_000), 3200, true).is_err());
        assert!(validate_audio_params(Some("pcm_s16le"), None, 3200, true).is_err());

        let dir = tempfile::tempdir().unwrap();
        let mgr = DictationManager::new(dir.path().to_path_buf());
        mgr.configure_test_overrides(true, DictationCatalog::default(), None, Some(1 << 40));

        // 2. Empty and oversized (> 480,000 bytes) staged chunk rejected.
        let empty_b64 = base64::engine::general_purpose::STANDARD.encode([]);
        assert!(
            mgr.stage_chunk(StageAudioChunkParams {
                take_id: "empty-chunk".into(),
                seq: 0,
                audio_base64: empty_b64,
                target_device_id: None,
            })
            .await
            .is_err()
        );
        let over_chunk_b64 =
            base64::engine::general_purpose::STANDARD.encode(vec![0u8; MAX_CHUNK_BYTES + 2]);
        assert!(
            mgr.stage_chunk(StageAudioChunkParams {
                take_id: "over-chunk".into(),
                seq: 0,
                audio_base64: over_chunk_b64,
                target_device_id: None,
            })
            .await
            .is_err()
        );

        // 3. Skipped seq (0 -> 2) rejected.
        let small_b64 = base64::engine::general_purpose::STANDARD.encode(vec![0u8; 6400]);
        mgr.stage_chunk(StageAudioChunkParams {
            take_id: "skip-seq".into(),
            seq: 0,
            audio_base64: small_b64.clone(),
            target_device_id: None,
        })
        .await
        .unwrap();
        assert!(
            mgr.stage_chunk(StageAudioChunkParams {
                take_id: "skip-seq".into(),
                seq: 2,
                audio_base64: small_b64.clone(),
                target_device_id: None,
            })
            .await
            .is_err()
        );

        // 4. Staging past MAX_AUDIO_BYTES (3,840,000) across multiple <= 480,000-byte chunks rejected.
        let full_chunk =
            base64::engine::general_purpose::STANDARD.encode(vec![1u8; MAX_CHUNK_BYTES]);
        for seq in 0..(MAX_AUDIO_BYTES / MAX_CHUNK_BYTES) as u64 {
            let rep = mgr
                .stage_chunk(StageAudioChunkParams {
                    take_id: "max-total".into(),
                    seq,
                    audio_base64: full_chunk.clone(),
                    target_device_id: None,
                })
                .await
                .unwrap();
            assert_eq!(rep.staged_bytes, (seq as usize + 1) * MAX_CHUNK_BYTES);
        }
        let two_bytes = base64::engine::general_purpose::STANDARD.encode(vec![1u8; 2]);
        assert!(
            mgr.stage_chunk(StageAudioChunkParams {
                take_id: "max-total".into(),
                seq: (MAX_AUDIO_BYTES / MAX_CHUNK_BYTES) as u64,
                audio_base64: two_bytes,
                target_device_id: None,
            })
            .await
            .is_err()
        );

        // 5. Expired take (> 5 min TTL) is pruned on stage_chunk / transcribe and frees its slot.
        mgr.stage_chunk(StageAudioChunkParams {
            take_id: "slot-3".into(),
            seq: 0,
            audio_base64: small_b64.clone(),
            target_device_id: None,
        })
        .await
        .unwrap();
        mgr.stage_chunk(StageAudioChunkParams {
            take_id: "slot-4".into(),
            seq: 0,
            audio_base64: small_b64.clone(),
            target_device_id: None,
        })
        .await
        .unwrap();
        // Currently 4 active takes (skip-seq, max-total, slot-3, slot-4); backdate slot-4 past TTL.
        if let Some(expired_at) =
            Instant::now().checked_sub(STAGED_TAKE_TTL + Duration::from_secs(1))
        {
            mgr.staged_takes
                .lock()
                .unwrap()
                .get_mut("slot-4")
                .unwrap()
                .updated_at = expired_at;
            let err = mgr
                .transcribe(TranscribeAudioParams {
                    take_id: Some("slot-4".into()),
                    audio_base64: None,
                    format: Some("pcm_s16le".into()),
                    sample_rate: Some(16_000),
                    ..Default::default()
                })
                .await
                .unwrap_err();
            assert!(err.contains("No staged audio take found"), "{err}");
            // Slot is now free for a new staged take.
            assert!(
                mgr.stage_chunk(StageAudioChunkParams {
                    take_id: "slot-5".into(),
                    seq: 0,
                    audio_base64: small_b64,
                    target_device_id: None,
                })
                .await
                .is_ok()
            );
        }
        mgr.shutdown();
    }

    // Unix only: the engine never starts the speech worker on Windows (`platform_supported` is false there), and this fake worker is a POSIX script.
    #[cfg(unix)]
    #[tokio::test]
    async fn worker_crash_mid_transcribe_cleans_temp_file_and_recovers_on_next_call() {
        let dir = tempfile::tempdir().unwrap();
        let count_file = dir.path().join("calls.txt");
        let paths_log = dir.path().join("paths.log");

        let worker_bin = dir.path().join("crash-once-worker.py");
        let script = format!(
            r#"#!/usr/bin/env python3
import json, os, sys
for line in sys.stdin:
    req = json.loads(line)
    op = req.get("op")
    if op == "ping":
        print(json.dumps({{"id": req["id"], "ok": True}}), flush=True)
    elif op == "transcribe":
        with open({paths_log:?}, "a") as pf:
            pf.write(req["audioPath"] + "\n")
        n = 0
        if os.path.exists({count_file:?}):
            n = int(open({count_file:?}).read().strip() or "0")
        n += 1
        with open({count_file:?}, "w") as cf:
            cf.write(str(n))
        if n == 1:
            sys.exit(1)
        print(json.dumps({{"id": req["id"], "ok": True, "text": "café 🚀 مرحبا", "verdict": "speech"}}), flush=True)
"#,
            paths_log = paths_log.to_string_lossy().as_ref(),
            count_file = count_file.to_string_lossy().as_ref(),
        );
        make_executable(&worker_bin, &script);

        let catalog = DictationCatalog {
            model_id: "synthetic-parakeet".into(),
            title: "Synthetic Parakeet".into(),
            file_name: "synthetic-parakeet.gguf".into(),
            url: "https://example.invalid/synthetic.gguf".into(),
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad".into(),
            bytes: 32,
            converted_bytes: 64,
            engine_tag: ENGINE_TAG.into(),
            ..Default::default()
        };
        let model_dir = dir.path().join("models/dictation/synthetic-parakeet");
        std::fs::create_dir_all(&model_dir).unwrap();
        std::fs::write(model_dir.join("model.safetensors"), b"weights").unwrap();
        std::fs::write(model_dir.join("config.json"), b"{}").unwrap();
        std::fs::write(
            model_dir.join("verified"),
            format!(
                "sha256 {}\nweights 7\nconfig 2\nengine {}\n",
                catalog.sha256, ENGINE_TAG
            ),
        )
        .unwrap();

        let mgr = DictationManager::new(dir.path().to_path_buf());
        mgr.configure_test_overrides(true, catalog, Some(worker_bin), Some(1 << 40));

        let pcm = base64::engine::general_purpose::STANDARD.encode(vec![1u8; 6400]);

        // 1st call: worker crashes mid-transcribe -> clean error, temp file unlinked.
        let err = mgr
            .transcribe(TranscribeAudioParams {
                take_id: None,
                audio_base64: Some(pcm.clone()),
                format: Some("pcm_s16le".into()),
                sample_rate: Some(16_000),
                ..Default::default()
            })
            .await
            .unwrap_err();
        assert!(err.contains("exited unexpectedly"), "{err}");

        // 2nd call: respawns worker cleanly and returns Unicode/RTL transcript.
        let ok = mgr
            .transcribe(TranscribeAudioParams {
                take_id: None,
                audio_base64: Some(pcm),
                format: Some("pcm_s16le".into()),
                sample_rate: Some(16_000),
                ..Default::default()
            })
            .await
            .unwrap();
        assert_eq!(ok.text, "café 🚀 مرحبا");
        assert_eq!(ok.verdict, "speech");

        let paths = std::fs::read_to_string(&paths_log).unwrap();
        assert_eq!(paths.lines().count(), 2);
        for p in paths.lines() {
            assert!(!Path::new(p).exists(), "temp file leaked after crash: {p}");
        }
        mgr.shutdown();
    }

    // Unix only: the engine never starts the speech worker on Windows (`platform_supported` is false there), and this fake worker is a POSIX script.
    #[cfg(unix)]
    #[tokio::test]
    async fn single_shot_empty_pcm16_handled_cleanly_without_crash() {
        let dir = tempfile::tempdir().unwrap();
        let worker_bin = dir.path().join("empty-check-worker.py");
        make_executable(
            &worker_bin,
            r#"#!/usr/bin/env python3
import json, os, sys
for line in sys.stdin:
    req = json.loads(line)
    op = req.get("op")
    if op == "ping":
        print(json.dumps({"id": req["id"], "ok": True}), flush=True)
    elif op == "transcribe":
        n = os.path.getsize(req["audioPath"])
        verdict = "too_short" if n < 6400 else "speech"
        print(json.dumps({"id": req["id"], "ok": True, "text": "", "verdict": verdict}), flush=True)
"#,
        );
        let catalog = DictationCatalog {
            model_id: "synthetic-parakeet".into(),
            title: "Synthetic Parakeet".into(),
            file_name: "synthetic-parakeet.gguf".into(),
            url: "https://example.invalid/synthetic.gguf".into(),
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad".into(),
            bytes: 32,
            converted_bytes: 64,
            engine_tag: ENGINE_TAG.into(),
            ..Default::default()
        };
        let model_dir = dir.path().join("models/dictation/synthetic-parakeet");
        std::fs::create_dir_all(&model_dir).unwrap();
        std::fs::write(model_dir.join("model.safetensors"), b"weights").unwrap();
        std::fs::write(model_dir.join("config.json"), b"{}").unwrap();
        std::fs::write(
            model_dir.join("verified"),
            format!(
                "sha256 {}\nweights 7\nconfig 2\nengine {}\n",
                catalog.sha256, ENGINE_TAG
            ),
        )
        .unwrap();

        let mgr = DictationManager::new(dir.path().to_path_buf());
        mgr.configure_test_overrides(true, catalog, Some(worker_bin), Some(1 << 40));

        let empty_b64 = base64::engine::general_purpose::STANDARD.encode([]);
        let rep = mgr
            .transcribe(TranscribeAudioParams {
                take_id: None,
                audio_base64: Some(empty_b64),
                format: Some("pcm_s16le".into()),
                sample_rate: Some(16_000),
                ..Default::default()
            })
            .await
            .unwrap();
        assert_eq!(rep.verdict, "too_short");
        assert_eq!(rep.text, "");
        mgr.shutdown();
    }

    // Unix only: the engine never starts the speech worker on Windows (`platform_supported` is false there), and this fake worker is a POSIX script.
    #[cfg(unix)]
    #[tokio::test]
    async fn cancel_download_during_installing_prevents_final_install() {
        let dir = tempfile::tempdir().unwrap();
        let synthetic_bytes: Vec<u8> = (0..4096).map(|i| (i % 251) as u8).collect();
        let synthetic_sha = sha256_hex(&synthetic_bytes);
        let (port, _ranges, server) = spawn_range_server(synthetic_bytes.clone()).await;

        let started_convert = dir.path().join("convert-started");
        let worker_bin = dir.path().join("slow-convert-worker.py");
        let script = format!(
            r#"#!/usr/bin/env python3
import json, os, sys, time
for line in sys.stdin:
    req = json.loads(line)
    op = req.get("op")
    if op == "ping":
        print(json.dumps({{"id": req["id"], "ok": True}}), flush=True)
    elif op == "convert":
        open({started_convert:?}, "w").write("1")
        time.sleep(0.25)
        out_dir = req["outDir"]
        os.makedirs(out_dir, exist_ok=True)
        with open(req["ggufPath"], "rb") as src, open(os.path.join(out_dir, "model.safetensors"), "wb") as dst:
            dst.write(src.read())
        with open(os.path.join(out_dir, "config.json"), "w") as cfg:
            cfg.write("{{}}")
        print(json.dumps({{"id": req["id"], "ok": True}}), flush=True)
"#,
            started_convert = started_convert.to_string_lossy().as_ref(),
        );
        make_executable(&worker_bin, &script);

        let catalog = DictationCatalog {
            model_id: "synthetic-parakeet".into(),
            title: "Synthetic Parakeet".into(),
            file_name: "synthetic-parakeet.gguf".into(),
            url: format!("http://127.0.0.1:{port}/synthetic.gguf"),
            sha256: synthetic_sha,
            bytes: synthetic_bytes.len() as u64,
            converted_bytes: synthetic_bytes.len() as u64 + 64,
            engine_tag: ENGINE_TAG.into(),
            ..Default::default()
        };

        let mgr = DictationManager::new(dir.path().to_path_buf());
        mgr.configure_test_overrides(true, catalog, Some(worker_bin), Some(1 << 40));

        mgr.start_download_with_env(|_| None).await.unwrap();
        // Wait until worker conversion has actually begun (installing phase).
        tokio::time::timeout(Duration::from_secs(5), async {
            while !started_convert.exists() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("convert starts");

        let cancelled = mgr.cancel_download().await.unwrap();
        assert!(!cancelled.installed, "cancelled install must not complete");
        assert_eq!(cancelled.phase, "paused");

        server.abort();
        mgr.shutdown();
    }

    async fn spawn_path_server(
        routes: BTreeMap<String, Vec<u8>>,
    ) -> (u16, tokio::task::JoinHandle<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let handle = tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                let routes = routes.clone();
                tokio::spawn(async move {
                    let mut buf = [0u8; 4096];
                    let n = stream.read(&mut buf).await.unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]);
                    let path = req
                        .lines()
                        .next()
                        .and_then(|l| l.split_whitespace().nth(1))
                        .unwrap_or("/");
                    if let Some(body) = routes.get(path) {
                        let header = format!(
                            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                            body.len()
                        );
                        let _ = stream.write_all(header.as_bytes()).await;
                        let _ = stream.write_all(body).await;
                    } else {
                        let _ = stream
                            .write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                            .await;
                    }
                });
            }
        });
        (port, handle)
    }

    #[test]
    fn cohere_catalog_pins_match() {
        let c = DictationCatalog::cohere();
        assert_eq!(c.model_id, COHERE_MODEL_ID);
        assert_eq!(c.title, COHERE_MODEL_TITLE);
        assert_eq!(c.format, CatalogFormat::Prebuilt);
        assert_eq!(c.url, COHERE_WEIGHTS_URL);
        assert_eq!(c.sha256, COHERE_WEIGHTS_SHA256);
        assert_eq!(c.bytes, COHERE_WEIGHTS_BYTES);
        assert_eq!(c.config_url, COHERE_CONFIG_URL);
        assert_eq!(c.config_sha256, COHERE_CONFIG_SHA256);
        assert_eq!(c.config_bytes, COHERE_CONFIG_BYTES);
        assert_eq!(c.license_url, COHERE_LICENSE_URL);
        assert_eq!(c.license_sha256, COHERE_LICENSE_SHA256);
        assert_eq!(c.license_bytes, COHERE_LICENSE_BYTES);
        assert_eq!(c.notice_url, COHERE_NOTICE_URL);
        assert_eq!(c.notice_sha256, COHERE_NOTICE_SHA256);
        assert_eq!(c.notice_bytes, COHERE_NOTICE_BYTES);
        assert_eq!(c.converted_bytes, COHERE_CONVERTED_BYTES);
        assert_eq!(c.engine_tag, COHERE_ENGINE_TAG);
    }

    #[test]
    fn cohere_2b_catalog_pins_match() {
        let c = DictationCatalog::cohere_2b();
        assert_eq!(c.model_id, COHERE_2B_MODEL_ID);
        assert_eq!(c.title, COHERE_2B_MODEL_TITLE);
        assert_eq!(c.format, CatalogFormat::Prebuilt);
        assert_eq!(c.url, COHERE_2B_WEIGHTS_URL);
        assert_eq!(c.sha256, COHERE_2B_WEIGHTS_SHA256);
        assert_eq!(c.bytes, COHERE_2B_WEIGHTS_BYTES);
        assert_eq!(c.config_url, COHERE_2B_CONFIG_URL);
        assert_eq!(c.config_sha256, COHERE_2B_CONFIG_SHA256);
        assert_eq!(c.config_bytes, COHERE_2B_CONFIG_BYTES);
        assert_eq!(c.license_url, COHERE_2B_LICENSE_URL);
        assert_eq!(c.license_sha256, COHERE_2B_LICENSE_SHA256);
        assert_eq!(c.license_bytes, COHERE_2B_LICENSE_BYTES);
        assert_eq!(c.notice_url, COHERE_2B_NOTICE_URL);
        assert_eq!(c.notice_sha256, COHERE_2B_NOTICE_SHA256);
        assert_eq!(c.notice_bytes, COHERE_2B_NOTICE_BYTES);
        assert_eq!(c.converted_bytes, COHERE_2B_CONVERTED_BYTES);
        assert_eq!(c.engine_tag, COHERE_2B_ENGINE_TAG);
    }

    // Unix only: the engine never starts the speech worker on Windows (`platform_supported` is false there), and this fake worker is a POSIX script.
    #[cfg(unix)]
    #[tokio::test]
    async fn cohere_prebuilt_download_installs_license_verifies_transcribes_and_isolates_parakeet() {
        let dir = tempfile::tempdir().unwrap();
        let weights: Vec<u8> = (0..4096).map(|i| ((i * 37 + 11) % 251) as u8).collect();
        let config = br#"{"model_type":"cohere_asr_v2"}"#.to_vec();
        let license = b"Apache License 2.0".to_vec();
        let notice = b"Cohere Transcribe NOTICE".to_vec();

        let mut routes = BTreeMap::new();
        routes.insert("/model.safetensors".to_string(), weights.clone());
        routes.insert("/config.json".to_string(), config.clone());
        routes.insert("/LICENSE".to_string(), license.clone());
        routes.insert("/NOTICE".to_string(), notice.clone());
        let (port, server) = spawn_path_server(routes).await;

        let worker_bin = dir.path().join("cohere-worker.py");
        make_executable(
            &worker_bin,
            r#"#!/usr/bin/env python3
import json, sys
for line in sys.stdin:
    req = json.loads(line)
    op = req.get("op")
    if op == "ping":
        print(json.dumps({"id": req["id"], "ok": True}), flush=True)
    elif op == "unload":
        print(json.dumps({"id": req["id"], "ok": True}), flush=True)
    elif op == "transcribe":
        if "cohere-transcribe-2.0-nano" in req["modelDir"]:
            print(json.dumps({"id": req["id"], "ok": True, "text": "cohere transcript", "verdict": "speech"}), flush=True)
        else:
            print(json.dumps({"id": req["id"], "ok": False, "error": "wrong modelDir"}), flush=True)
    else:
        print(json.dumps({"id": req["id"], "ok": False, "error": "unexpected op"}), flush=True)
"#,
        );

        let catalog = DictationCatalog {
            model_id: COHERE_MODEL_ID.into(),
            title: COHERE_MODEL_TITLE.into(),
            file_name: COHERE_FILE_NAME.into(),
            url: format!("http://127.0.0.1:{port}/model.safetensors"),
            sha256: sha256_hex(&weights),
            bytes: weights.len() as u64,
            converted_bytes: (weights.len() + config.len() + license.len() + notice.len()) as u64,
            engine_tag: COHERE_ENGINE_TAG.into(),
            format: CatalogFormat::Prebuilt,
            config_url: format!("http://127.0.0.1:{port}/config.json"),
            config_sha256: sha256_hex(&config),
            config_bytes: config.len() as u64,
            license_url: format!("http://127.0.0.1:{port}/LICENSE"),
            license_sha256: sha256_hex(&license),
            license_bytes: license.len() as u64,
            notice_url: format!("http://127.0.0.1:{port}/NOTICE"),
            notice_sha256: sha256_hex(&notice),
            notice_bytes: notice.len() as u64,
        };

        let mgr = DictationManager::new(dir.path().to_path_buf());
        mgr.configure_test_overrides(true, DictationCatalog::default(), Some(worker_bin), Some(1 << 40));
        mgr.set_cohere_catalog_for_test(catalog.clone());

        assert!(mgr.status_for(Some("unknown-model")).await.is_err());

        mgr.start_download_with_env_for(Some(COHERE_MODEL_ID), |_| None)
            .await
            .unwrap();
        let ready = tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                let s = mgr.status_for(Some(COHERE_MODEL_ID)).await.unwrap();
                if s.installed {
                    return s;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .expect("cohere prebuilt download installs");
        assert_eq!(ready.phase, "installed");
        assert_eq!(ready.model_id, COHERE_MODEL_ID);

        let parakeet_status = mgr.status_for(None).await.unwrap();
        assert!(!parakeet_status.installed);
        assert_eq!(parakeet_status.phase, "idle");

        let model_dir = dir.path().join("models/dictation").join(COHERE_MODEL_ID);
        assert_eq!(std::fs::read(model_dir.join(WEIGHTS_NAME)).unwrap(), weights);
        assert_eq!(std::fs::read(model_dir.join(CONFIG_NAME)).unwrap(), config);
        assert_eq!(std::fs::read(model_dir.join(LICENSE_NAME)).unwrap(), license);
        assert_eq!(std::fs::read(model_dir.join(NOTICE_NAME)).unwrap(), notice);

        let pcm = base64::engine::general_purpose::STANDARD.encode(vec![1u8; 6400]);
        let rep = mgr
            .transcribe(TranscribeAudioParams {
                take_id: None,
                audio_base64: Some(pcm),
                format: Some("pcm_s16le".into()),
                sample_rate: Some(16_000),
                model_id: Some(COHERE_MODEL_ID.into()),
                ..Default::default()
            })
            .await
            .unwrap();
        assert_eq!(rep.text, "cohere transcript");

        let removed = mgr.remove_model_for(Some(COHERE_MODEL_ID)).await.unwrap();
        assert!(!removed.installed);
        assert!(!model_dir.exists());

        server.abort();
        mgr.shutdown();
    }

    #[tokio::test]
    async fn cohere_prebuilt_rejects_corrupt_config_hash() {
        let dir = tempfile::tempdir().unwrap();
        let weights = b"weights-ok".to_vec();
        let bad_config = b"{\"corrupt\":true}".to_vec();
        let mut routes = BTreeMap::new();
        routes.insert("/model.safetensors".to_string(), weights.clone());
        routes.insert("/config.json".to_string(), bad_config.clone());
        let (port, server) = spawn_path_server(routes).await;

        let worker_bin = dir.path().join("noop-worker.py");
        make_executable(&worker_bin, "#!/usr/bin/env python3\nimport sys\n");

        let catalog = DictationCatalog {
            model_id: COHERE_MODEL_ID.into(),
            title: COHERE_MODEL_TITLE.into(),
            file_name: COHERE_FILE_NAME.into(),
            url: format!("http://127.0.0.1:{port}/model.safetensors"),
            sha256: sha256_hex(&weights),
            bytes: weights.len() as u64,
            converted_bytes: 128,
            engine_tag: COHERE_ENGINE_TAG.into(),
            format: CatalogFormat::Prebuilt,
            config_url: format!("http://127.0.0.1:{port}/config.json"),
            config_sha256: "0000000000000000000000000000000000000000000000000000000000000000".into(),
            config_bytes: bad_config.len() as u64,
            ..Default::default()
        };

        let mgr = DictationManager::new(dir.path().to_path_buf());
        mgr.configure_test_overrides(true, DictationCatalog::default(), Some(worker_bin), Some(1 << 40));
        mgr.set_cohere_catalog_for_test(catalog);

        mgr.start_download_with_env_for(Some(COHERE_MODEL_ID), |_| None)
            .await
            .unwrap();
        let failed = tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                let s = mgr.status_for(Some(COHERE_MODEL_ID)).await.unwrap();
                if s.phase == "failed_check" {
                    return s;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .expect("corrupt config hash rejected");
        assert!(!failed.installed);

        server.abort();
        mgr.shutdown();
    }
}

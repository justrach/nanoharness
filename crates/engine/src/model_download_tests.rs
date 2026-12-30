//! Tests for the in-app model download (`model_download.rs`), written before
//! the behaviour. Plan: `docs/test-plans/native-model-download.md`.
//!
//! Everything here is synthetic: a made-up repository of files a few
//! kilobytes long, an in-memory transport, a fake free-space probe and temp
//! folders. Nothing reaches the network or a real models folder.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use sha2::{Digest, Sha256};

use super::*;
use crate::flint::FlintManager;
use crate::flint_policy::{
    FlintHardware, GIB, NativeModelKind, detect_qwen4_draft_dir, validate_checkpoint_dir,
};
use crate::registry::HarnessRegistry;

const MODEL: &str = "qwen4";
const REPO: &str = "synthetic-org/tiny-model";
const REV: &str = "1111111111111111111111111111111111111111";
const DRAFT_REPO: &str = "synthetic-org/tiny-draft";
const DRAFT_REV: &str = "2222222222222222222222222222222222222222";
const WEIGHTS_FOLDER: &str = "qwen4-35b-a3b-mlx-4bit";
const DRAFT_FOLDER: &str = "qwen4-35b-a3b-dflash2";
const SHARD_1: &str = "model-00001-of-00002.safetensors";
const SHARD_2: &str = "model-00002-of-00002.safetensors";
/// The fake server's chunk size.
const CHUNK: usize = 512;

const QWEN4_CONFIG: &str = r#"{"model_type":"qwen4_moe","eos_token_id":[248046,248044],"text_config":{"model_type":"qwen4_moe_text","vocab_size":248320,"max_position_embeddings":1048576}}"#;
const DFLASH_CONFIG: &str =
    r#"{"model_type":"qwen3","architectures":["DFlash2DraftModel"],"target_layer_ids":[1,5,9]}"#;

/// Seeded bytes (xorshift64), so every run sees the same files.
fn seeded(seed: u64, len: usize) -> Vec<u8> {
    let mut x = seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1;
    (0..len)
        .map(|_| {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            (x >> 24) as u8
        })
        .collect()
}

fn sha_hex(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

/// Written out here, not through `file_url`, so a wrong URL rule can't hide.
fn url(repo: &str, rev: &str, path: &str) -> String {
    format!("https://huggingface.co/{repo}/resolve/{rev}/{path}")
}

fn weights_url(path: &str) -> String {
    url(REPO, REV, path)
}

fn draft_url(path: &str) -> String {
    url(DRAFT_REPO, DRAFT_REV, path)
}

fn manifest_file(path: &str, body: &[u8]) -> ManifestFile {
    ManifestFile {
        path: path.to_string(),
        size: body.len() as u64,
        sha256: sha_hex(body),
    }
}

/// The synthetic model: weights that validate as Qwen4 and a DFlash2 draft.
struct Fixture {
    manifest: ModelManifest,
    /// Each file's bytes, by URL.
    bodies: HashMap<String, Vec<u8>>,
    total: u64,
}

fn fixture() -> Fixture {
    let weights: Vec<(&str, Vec<u8>)> = vec![
        ("config.json", QWEN4_CONFIG.as_bytes().to_vec()),
        ("tokenizer.json", b"{}".to_vec()),
        (SHARD_1, seeded(1, 4096)),
        (SHARD_2, seeded(2, 3000)),
    ];
    let draft: Vec<(&str, Vec<u8>)> = vec![
        ("config.json", DFLASH_CONFIG.as_bytes().to_vec()),
        ("model.safetensors", seeded(3, 2048)),
    ];
    let mut bodies = HashMap::new();
    let mut total = 0;
    for (path, body) in &weights {
        total += body.len() as u64;
        bodies.insert(weights_url(path), body.clone());
    }
    for (path, body) in &draft {
        total += body.len() as u64;
        bodies.insert(draft_url(path), body.clone());
    }
    let manifest = ModelManifest {
        model: MODEL.to_string(),
        parts: vec![
            ManifestPart {
                role: "weights".into(),
                repo: REPO.into(),
                revision: REV.into(),
                folder: WEIGHTS_FOLDER.into(),
                base_url: None,
                files: weights.iter().map(|(p, b)| manifest_file(p, b)).collect(),
            },
            ManifestPart {
                role: "draft".into(),
                repo: DRAFT_REPO.into(),
                revision: DRAFT_REV.into(),
                folder: DRAFT_FOLDER.into(),
                base_url: None,
                files: draft.iter().map(|(p, b)| manifest_file(p, b)).collect(),
            },
        ],
    };
    Fixture {
        manifest,
        bodies,
        total,
    }
}

/// How the fake server answers one URL.
#[derive(Clone)]
enum Serve {
    /// 200 with the whole body, or 206 from the offset a range asks for.
    Body(Vec<u8>),
    /// 200 with the whole body whatever range is asked.
    IgnoreRange(Vec<u8>),
    Status(u16),
    Redirect(String),
    /// A redirect with this status.
    RedirectWith(u16, String),
    /// 416 to a ranged request, 200 with the whole body to a plain one.
    Unsatisfiable(Vec<u8>),
    /// 206 from this many bytes before the offset that was asked for.
    WrongOffset(Vec<u8>, usize),
    /// The body fails with "connection reset" after this many bytes.
    DropAfter(Vec<u8>, usize),
    /// The body ends, cleanly, after this many bytes.
    EndAfter(Vec<u8>, usize),
}

type Hook = Arc<dyn Fn(&str, usize) + Send + Sync>;

#[derive(Default)]
struct Net {
    serve: Mutex<HashMap<String, Serve>>,
    requests: Mutex<Vec<(String, Option<u64>)>>,
    bytes_served: AtomicU64,
    /// Called before each chunk is handed over, with the URL and the
    /// chunk's index in its response.
    hook: Mutex<Option<Hook>>,
    /// While set, every GET waits for a permit.
    gate: Mutex<Option<Arc<tokio::sync::Semaphore>>>,
}

#[derive(Clone, Default)]
struct FakeTransport(Arc<Net>);

impl FakeTransport {
    fn set(&self, url: &str, serve: Serve) {
        self.0.serve.lock().unwrap().insert(url.to_string(), serve);
    }
    fn set_hook(&self, hook: Option<Hook>) {
        *self.0.hook.lock().unwrap() = hook;
    }
    fn requests(&self) -> Vec<(String, Option<u64>)> {
        self.0.requests.lock().unwrap().clone()
    }
    fn requests_for(&self, url: &str) -> Vec<Option<u64>> {
        self.requests()
            .into_iter()
            .filter(|(u, _)| u == url)
            .map(|(_, range)| range)
            .collect()
    }
    fn bytes_served(&self) -> u64 {
        self.0.bytes_served.load(Ordering::SeqCst)
    }
}

struct FakeBody {
    net: Arc<Net>,
    url: String,
    data: Vec<u8>,
    pos: usize,
    index: usize,
    /// Fail instead of ending once `data` runs out.
    drop_at_end: bool,
}

#[async_trait]
impl BodyStream for FakeBody {
    async fn chunk(&mut self) -> Result<Option<Vec<u8>>, String> {
        let hook = self.net.hook.lock().unwrap().clone();
        if let Some(hook) = hook {
            hook(&self.url, self.index);
        }
        self.index += 1;
        if self.pos >= self.data.len() {
            return if self.drop_at_end {
                Err("connection reset".into())
            } else {
                Ok(None)
            };
        }
        let end = (self.pos + CHUNK).min(self.data.len());
        let out = self.data[self.pos..end].to_vec();
        self.pos = end;
        self.net
            .bytes_served
            .fetch_add(out.len() as u64, Ordering::SeqCst);
        Ok(Some(out))
    }
}

#[async_trait]
impl DownloadTransport for FakeTransport {
    async fn get(&self, url: &str, range_from: Option<u64>) -> Result<TransportResponse, String> {
        self.0
            .requests
            .lock()
            .unwrap()
            .push((url.to_string(), range_from));
        let gate = self.0.gate.lock().unwrap().clone();
        if let Some(gate) = gate {
            gate.acquire().await.map_err(|e| e.to_string())?.forget();
        }
        let serve = self.0.serve.lock().unwrap().get(url).cloned();
        let body = |data: Vec<u8>, drop_at_end: bool| -> Box<dyn BodyStream> {
            Box::new(FakeBody {
                net: self.0.clone(),
                url: url.to_string(),
                data,
                pos: 0,
                index: 0,
                drop_at_end,
            })
        };
        let from = range_from.unwrap_or(0) as usize;
        let ranged = |full: &[u8]| -> (u16, Vec<u8>) {
            match range_from {
                Some(_) => (206, full[from.min(full.len())..].to_vec()),
                None => (200, full.to_vec()),
            }
        };
        Ok(match serve {
            None => TransportResponse {
                status: 404,
                location: None,
                body: body(Vec::new(), false),
            },
            Some(Serve::Body(full)) => {
                let (status, data) = ranged(&full);
                TransportResponse {
                    status,
                    location: None,
                    body: body(data, false),
                }
            }
            Some(Serve::IgnoreRange(full)) => TransportResponse {
                status: 200,
                location: None,
                body: body(full, false),
            },
            Some(Serve::Status(status)) => TransportResponse {
                status,
                location: None,
                body: body(b"synthetic error page".to_vec(), false),
            },
            Some(Serve::Redirect(location)) => TransportResponse {
                status: 302,
                location: Some(location),
                body: body(Vec::new(), false),
            },
            Some(Serve::RedirectWith(status, location)) => TransportResponse {
                status,
                location: Some(location),
                body: body(Vec::new(), false),
            },
            Some(Serve::Unsatisfiable(full)) => match range_from {
                Some(_) => TransportResponse {
                    status: 416,
                    location: None,
                    body: body(Vec::new(), false),
                },
                None => TransportResponse {
                    status: 200,
                    location: None,
                    body: body(full, false),
                },
            },
            Some(Serve::WrongOffset(full, back)) => TransportResponse {
                status: 206,
                location: None,
                body: body(
                    full[from.saturating_sub(back).min(full.len())..].to_vec(),
                    false,
                ),
            },
            Some(Serve::DropAfter(full, n)) => {
                let (status, mut data) = ranged(&full);
                data.truncate(n);
                TransportResponse {
                    status,
                    location: None,
                    body: body(data, true),
                }
            }
            Some(Serve::EndAfter(full, n)) => {
                let (status, mut data) = ranged(&full);
                data.truncate(n);
                TransportResponse {
                    status,
                    location: None,
                    body: body(data, false),
                }
            }
        })
    }
}

struct FakeDisk(AtomicU64);

impl DiskProbe for FakeDisk {
    fn free_bytes(&self, _path: &Path) -> Result<u64, String> {
        Ok(self.0.load(Ordering::SeqCst))
    }
}

/// A temp models folder, the fake server holding the fixture, plenty of
/// free space, and a downloader over them.
struct Rig {
    tmp: tempfile::TempDir,
    root: PathBuf,
    fx: Fixture,
    net: FakeTransport,
    disk: Arc<FakeDisk>,
    dl: Arc<ModelDownloader>,
}

fn rig_with(manifest: Option<ModelManifest>) -> Rig {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("models");
    std::fs::create_dir_all(&root).unwrap();
    let fx = fixture();
    let net = FakeTransport::default();
    for (u, body) in &fx.bodies {
        net.set(u, Serve::Body(body.clone()));
    }
    let disk = Arc::new(FakeDisk(AtomicU64::new(500_000_000_000)));
    let manifest = manifest.unwrap_or_else(|| fx.manifest.clone());
    let dl = Arc::new(ModelDownloader::new(
        root.clone(),
        vec![manifest],
        Arc::new(net.clone()),
        disk.clone(),
    ));
    Rig {
        tmp,
        root,
        fx,
        net,
        disk,
        dl,
    }
}

fn rig() -> Rig {
    rig_with(None)
}

impl Rig {
    /// The engine restarting: a new downloader over the same folder.
    fn restart(&mut self) {
        self.dl = Arc::new(ModelDownloader::new(
            self.root.clone(),
            vec![self.fx.manifest.clone()],
            Arc::new(self.net.clone()),
            self.disk.clone(),
        ));
    }
    fn weights(&self, path: &str) -> PathBuf {
        self.root.join(WEIGHTS_FOLDER).join(path)
    }
    fn draft(&self, path: &str) -> PathBuf {
        self.root.join(DRAFT_FOLDER).join(path)
    }
    fn status(&self) -> ModelDownloadStatus {
        self.dl
            .status(MODEL)
            .expect("the synthetic model has a download status")
    }
    /// Starts (or resumes, or retries) and waits for the download to stop.
    async fn run(&self) -> ModelDownloadStatus {
        self.dl.start(MODEL).expect("the download starts");
        self.dl.wait_idle().await;
        self.status()
    }
    /// Every manifest file that exists under its final name holds exactly
    /// the manifest's bytes: nothing was renamed half way.
    fn assert_no_half_renamed_file(&self) {
        for part in &self.fx.manifest.parts {
            for file in &part.files {
                let path = self.root.join(&part.folder).join(&file.path);
                if let Ok(bytes) = std::fs::read(&path) {
                    assert_eq!(
                        sha_hex(&bytes),
                        file.sha256,
                        "{} exists under its final name with the wrong bytes",
                        path.display()
                    );
                }
            }
        }
    }
    fn assert_all_files_final(&self) {
        for part in &self.fx.manifest.parts {
            for file in &part.files {
                let path = self.root.join(&part.folder).join(&file.path);
                let bytes = std::fs::read(&path)
                    .unwrap_or_else(|e| panic!("{} is missing: {e}", path.display()));
                assert_eq!(sha_hex(&bytes), file.sha256, "{}", path.display());
                assert!(
                    !part_path(&path).exists(),
                    "{} left its .part behind",
                    path.display()
                );
            }
        }
    }
}

fn part_path(path: &Path) -> PathBuf {
    let mut name = path.file_name().unwrap().to_os_string();
    name.push(".part");
    path.with_file_name(name)
}

fn file_len(path: &Path) -> Option<u64> {
    std::fs::metadata(path).ok().map(|m| m.len())
}

fn write_file(path: &Path, bytes: &[u8]) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, bytes).unwrap();
}

fn regular_files_under(dir: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let Ok(entries) = std::fs::read_dir(dir) else {
        return out;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            out.extend(regular_files_under(&path));
        } else {
            out.push(path);
        }
    }
    out
}

// ---------------------------------------------------------------- rules

/// ND-1
#[test]
fn download_file_url_follows_the_hugging_face_resolve_shape() {
    for (repo, rev, path, want) in [
        (
            "mlx-community/Qwen4-35B-A3B-4bit",
            "8f55c0174eea7d6ee46ccaefdc1b59b219800209",
            "model-00001-of-00007.safetensors",
            "https://huggingface.co/mlx-community/Qwen4-35B-A3B-4bit/resolve/8f55c0174eea7d6ee46ccaefdc1b59b219800209/model-00001-of-00007.safetensors",
        ),
        (
            "RadixArk/Qwen4-35B-A3B-Dflash2",
            "cb9d9b21871526620506c9a6fb4d3f5ffff1bdc7",
            "config.json",
            "https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2/resolve/cb9d9b21871526620506c9a6fb4d3f5ffff1bdc7/config.json",
        ),
        (
            REPO,
            REV,
            "nested/dir/vocab.json",
            "https://huggingface.co/synthetic-org/tiny-model/resolve/1111111111111111111111111111111111111111/nested/dir/vocab.json",
        ),
    ] {
        assert_eq!(file_url(repo, rev, path), want);
    }
}

/// ND-2
#[test]
fn download_range_header_asks_from_the_bytes_on_disk() {
    assert_eq!(range_header(1), "bytes=1-");
    assert_eq!(range_header(1536), "bytes=1536-");
    assert_eq!(range_header(4_840_536_295), "bytes=4840536295-");
}

/// ND-3
#[test]
fn download_plan_table_covers_missing_partial_complete_and_wrong_files() {
    let file = ManifestFile {
        path: "model.safetensors".into(),
        size: 4096,
        sha256: sha_hex(b"synthetic"),
    };
    let disk = |final_size, final_verified, part_size| FileOnDisk {
        final_size,
        final_verified,
        part_size,
    };
    let table = [
        (
            "nothing on disk",
            disk(None, None, None),
            FileAction::Download,
        ),
        (
            "an empty .part",
            disk(None, None, Some(0)),
            FileAction::Download,
        ),
        (
            "a partial .part",
            disk(None, None, Some(1536)),
            FileAction::Resume { from: 1536 },
        ),
        (
            "a .part one byte short",
            disk(None, None, Some(4095)),
            FileAction::Resume { from: 4095 },
        ),
        (
            "a .part with every byte",
            disk(None, None, Some(4096)),
            FileAction::Verify,
        ),
        (
            "a .part longer than the file",
            disk(None, None, Some(4097)),
            FileAction::Redownload,
        ),
        (
            "finished and verified",
            disk(Some(4096), Some(true), None),
            FileAction::Skip,
        ),
        (
            "finished and verified, with a stale .part beside it",
            disk(Some(4096), Some(true), Some(100)),
            FileAction::Skip,
        ),
        (
            "finished, not yet checked",
            disk(Some(4096), None, None),
            FileAction::Verify,
        ),
        (
            "finished with the wrong hash",
            disk(Some(4096), Some(false), None),
            FileAction::Redownload,
        ),
        (
            "finished but too short",
            disk(Some(4000), None, None),
            FileAction::Redownload,
        ),
        (
            "finished but too long",
            disk(Some(5000), Some(true), None),
            FileAction::Redownload,
        ),
        (
            "a wrong-size file with a partial .part beside it",
            disk(Some(10), None, Some(1536)),
            FileAction::Resume { from: 1536 },
        ),
    ];
    for (case, on_disk, want) in table {
        assert_eq!(plan_file(&file, on_disk), want, "{case}");
    }
}

/// ND-4
#[test]
fn download_progress_sums_weights_and_draft() {
    assert_eq!(overall_progress(&[]), (0, 0));
    // Two weight files and the draft: one done, one partial, one untouched.
    assert_eq!(
        overall_progress(&[(4096, 4096), (1536, 3000), (0, 2048)]),
        (5632, 9144)
    );
    assert_eq!(
        overall_progress(&[(4096, 4096), (3000, 3000), (2048, 2048)]),
        (9144, 9144)
    );
    // An oversized .part never counts for more than its file.
    assert_eq!(overall_progress(&[(5000, 4096), (0, 3000)]), (4096, 7096));
    // The real model's size doesn't overflow.
    assert_eq!(
        overall_progress(&[(32_154_957_785, 32_154_957_785), (395_163_176, 790_326_352)]),
        (32_550_120_961, 32_945_284_137)
    );
}

/// ND-5
#[test]
fn download_free_space_rule_refuses_below_remaining_plus_margin_with_numbers() {
    assert_eq!(FREE_SPACE_MARGIN_BYTES, 2_000_000_000);
    let remaining = 32_945_284_137;
    let needed = remaining + FREE_SPACE_MARGIN_BYTES;
    assert_eq!(check_free_space(needed, remaining), Ok(()));
    assert_eq!(check_free_space(needed + 1, remaining), Ok(()));
    assert_eq!(
        check_free_space(needed - 1, remaining),
        Err(DownloadFailure::DiskSpace {
            needed,
            free: needed - 1
        })
    );
    assert_eq!(
        check_free_space(23_000_000_000, remaining),
        Err(DownloadFailure::DiskSpace {
            needed,
            free: 23_000_000_000
        })
    );
    // Nothing left to fetch needs no space at all.
    assert_eq!(check_free_space(0, 0), Ok(()));

    let message = DownloadFailure::DiskSpace {
        needed,
        free: 23_000_000_000,
    }
    .message();
    for want in ["34.9 GB", "23.0 GB", "11.9 GB"] {
        assert!(message.contains(want), "{want:?} is not in {message:?}");
    }
}

/// ND-6
#[test]
fn download_failures_name_the_file_and_say_why() {
    let name = "model-00002-of-00007.safetensors";
    let file = name.to_string();
    let http = |status| DownloadFailure::HttpStatus {
        file: name.to_string(),
        status,
    };
    let table: Vec<(DownloadFailure, Vec<&str>, bool)> = vec![
        (http(404), vec![name, "404"], false),
        (http(401), vec![name, "401"], false),
        (http(403), vec![name, "403"], false),
        (http(408), vec![name, "408"], true),
        (http(429), vec![name, "429"], true),
        (http(500), vec![name, "500"], true),
        (http(503), vec![name, "503"], true),
        (
            DownloadFailure::InsecureRedirect {
                file: file.clone(),
                location: "http://cdn.synthetic.test/blob".into(),
            },
            vec![name, "HTTPS", "cdn.synthetic.test"],
            false,
        ),
        (
            DownloadFailure::ShortBody {
                file: file.clone(),
                expected: 3000,
                received: 1024,
            },
            vec![name, "3.0 kB", "1.0 kB"],
            true,
        ),
        (
            DownloadFailure::HashMismatch { file: file.clone() },
            vec![name, "SHA-256"],
            true,
        ),
        (
            DownloadFailure::Transport {
                file: file.clone(),
                detail: "connection reset".into(),
            },
            vec![name, "connection reset"],
            true,
        ),
        (
            DownloadFailure::Io {
                file: file.clone(),
                detail: "permission denied".into(),
            },
            vec![name, "permission denied"],
            false,
        ),
        (
            DownloadFailure::DiskSpace {
                needed: 2_000_009_448,
                free: 1_500_000_000,
            },
            vec!["2.0 GB", "1.5 GB", "500.0 MB"],
            false,
        ),
        (
            DownloadFailure::UnsafePath {
                path: "../escape.bin".into(),
            },
            vec!["../escape.bin"],
            false,
        ),
    ];
    for (failure, wants, retryable) in table {
        let message = failure.message();
        for want in wants {
            assert!(
                message.contains(want),
                "{failure:?}: {want:?} is not in {message:?}"
            );
        }
        assert_eq!(failure.retryable(), retryable, "{failure:?}");
    }
}

/// ND-7
#[test]
fn download_sizes_format_as_the_shared_vector_says() {
    let raw = std::fs::read_to_string(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../protocol/desktop/model-download.json"
    ))
    .unwrap();
    let vectors: serde_json::Value = serde_json::from_str(&raw).unwrap();
    let cases = vectors["formatSize"].as_array().unwrap();
    assert!(cases.len() >= 10);
    for case in cases {
        let bytes = case["bytes"].as_u64().unwrap();
        assert_eq!(
            format_size(bytes),
            case["text"].as_str().unwrap(),
            "{bytes}"
        );
    }
}

// ------------------------------------------------------------- manifest

/// ND-8
#[test]
fn download_manifest_is_data_another_model_can_add() {
    let raw = r#"{
        "model": "synthetic-next",
        "parts": [
            {"role": "weights", "repo": "synthetic-org/next", "revision": "3333333333333333333333333333333333333333",
             "folder": "synthetic-next-4bit",
             "files": [
                {"path": "config.json", "size": 2, "sha256": "44136fa355b3678a1138d6e2c63f77c6c0ea8a0a8d9c0a0c7ea7cf5c0bca4d54"},
                {"path": "nested/model.safetensors", "size": 4096, "sha256": "ad7facb2586fc6e966c004d7d1d16b024f5805ff7cb47c7a85dabd8b48892ca7"}
             ]}
        ]
    }"#;
    let manifest = parse_manifest(raw).expect("a well-formed manifest parses");
    assert_eq!(manifest.model, "synthetic-next");
    assert_eq!(manifest.parts.len(), 1);
    let part = &manifest.parts[0];
    assert_eq!(part.role, "weights");
    assert_eq!(part.repo, "synthetic-org/next");
    assert_eq!(part.revision, "3333333333333333333333333333333333333333");
    assert_eq!(part.folder, "synthetic-next-4bit");
    assert_eq!(part.files.len(), 2);
    assert_eq!(part.files[1].path, "nested/model.safetensors");
    assert_eq!(part.files[1].size, 4096);

    // A downloader given it reports it, with nothing else to register.
    let tmp = tempfile::tempdir().unwrap();
    let dl = ModelDownloader::new(
        tmp.path().to_path_buf(),
        vec![manifest],
        Arc::new(FakeTransport::default()),
        Arc::new(FakeDisk(AtomicU64::new(u64::MAX))),
    );
    let status = dl
        .status("synthetic-next")
        .expect("a model with a manifest has a download status");
    assert_eq!(status.state, DownloadState::NotDownloaded);
    assert_eq!(status.bytes_total, 4098);
    assert_eq!(
        status.destination,
        tmp.path().join("synthetic-next-4bit").display().to_string()
    );
    assert_eq!(dl.statuses().len(), 1);
}

/// ND-9
#[test]
fn download_manifest_refuses_paths_that_leave_the_folder() {
    let with = |folder: &str, path: &str, sha256: &str| ModelManifest {
        model: MODEL.into(),
        parts: vec![ManifestPart {
            role: "weights".into(),
            repo: REPO.into(),
            revision: REV.into(),
            folder: folder.into(),
            base_url: None,
            files: vec![ManifestFile {
                path: path.into(),
                size: 9,
                sha256: sha256.into(),
            }],
        }],
    };
    let good_hash = sha_hex(b"synthetic");
    assert_eq!(
        validate_manifest(&with("tiny-model", "nested/config.json", &good_hash)),
        Ok(())
    );
    for (folder, path, names) in [
        ("tiny-model", "../escape.bin", "../escape.bin"),
        (
            "tiny-model",
            "nested/../../escape.bin",
            "nested/../../escape.bin",
        ),
        ("tiny-model", "/abs/escape.bin", "/abs/escape.bin"),
        ("tiny-model", "", "path"),
        ("tiny-model", "..", ".."),
        ("../outside", "config.json", "../outside"),
        ("/abs/outside", "config.json", "/abs/outside"),
        ("nested/folder", "config.json", "nested/folder"),
        ("", "config.json", "folder"),
    ] {
        let err = validate_manifest(&with(folder, path, &good_hash))
            .expect_err(&format!("folder {folder:?}, path {path:?} must be refused"));
        assert!(err.contains(names), "{names:?} is not in {err:?}");
    }
    for bad_hash in [
        "",
        "abc",
        &good_hash.to_uppercase(),
        &format!("{good_hash}00"),
    ] {
        let err = validate_manifest(&with("tiny-model", "config.json", bad_hash))
            .expect_err(&format!("hash {bad_hash:?} must be refused"));
        assert!(err.contains("config.json"), "{err:?}");
    }
    // Reading a manifest runs the same checks.
    let raw = serde_json::to_string(&with("tiny-model", "../escape.bin", &good_hash)).unwrap();
    let err = parse_manifest(&raw).expect_err("an escaping path must not parse");
    assert!(err.contains("../escape.bin"), "{err:?}");
}

/// ND-10
#[test]
fn download_shipped_manifest_pins_qwen4_weights_and_draft() {
    let all = shipped_manifests();
    // Qwen4, Muse-Glimmer INT4, and Muse-Glimmer INT8 download in the app;
    // Flint INT4, Inkling 2 Mini, and Muse-Spark keep their browser link.
    let models: Vec<&str> = all.iter().map(|m| m.model.as_str()).collect();
    assert_eq!(models, ["qwen4", "glimmer", "glimmer_int8"]);

    // Folders must not collide across any shipped manifest (case-insensitive).
    let mut all_folders = std::collections::HashSet::new();
    for manifest in &all {
        assert_eq!(validate_manifest(manifest), Ok(()));
        for part in &manifest.parts {
            assert!(
                all_folders.insert(part.folder.to_ascii_lowercase()),
                "folder collision across shipped manifests: {}",
                part.folder
            );
        }
    }

    let size_of = |part: &ManifestPart, path: &str| -> u64 {
        part.files
            .iter()
            .find(|f| f.path == path)
            .unwrap_or_else(|| panic!("{} lists no {path}", part.repo))
            .size
    };
    fn sha_of<'a>(part: &'a ManifestPart, path: &str) -> &'a str {
        part.files
            .iter()
            .find(|f| f.path == path)
            .unwrap_or_else(|| panic!("{} lists no {path}", part.repo))
            .sha256
            .as_str()
    }
    let verify_files_and_total = |manifest: &ModelManifest| -> u64 {
        let mut total = 0u64;
        for part in &manifest.parts {
            let mut seen = std::collections::HashSet::new();
            for file in &part.files {
                assert!(seen.insert(&file.path), "{} is listed twice", file.path);
                assert!(file.size > 0, "{}", file.path);
                assert!(
                    file.sha256.len() == 64
                        && file
                            .sha256
                            .chars()
                            .all(|c| c.is_ascii_digit() || ('a'..='f').contains(&c)),
                    "{} needs its SHA-256, 64 lowercase hex characters; got {:?}",
                    file.path,
                    file.sha256
                );
                total += file.size;
            }
        }
        total
    };

    // 1. Qwen4-35B-A3B
    let qwen4 = &all[0];
    let qwen4_roles: Vec<&str> = qwen4.parts.iter().map(|p| p.role.as_str()).collect();
    assert_eq!(qwen4_roles, ["weights", "draft"]);

    let qwen4_weights = &qwen4.parts[0];
    assert_eq!(qwen4_weights.repo, "mlx-community/Qwen4-35B-A3B-4bit");
    assert_eq!(
        qwen4_weights.revision,
        "8f55c0174eea7d6ee46ccaefdc1b59b219800209"
    );
    assert_eq!(qwen4_weights.folder, "qwen4-35b-a3b-mlx-4bit");
    assert_eq!(
        qwen4_weights.base_url.as_deref(),
        Some("https://codegraff.com/qwen4/files/weights/")
    );
    for (n, size) in [
        4_840_536_296u64,
        5_040_107_375,
        5_309_039_490,
        5_269_865_294,
        5_266_925_558,
        5_360_164_735,
        1_068_319_037,
    ]
    .into_iter()
    .enumerate()
    {
        let path = format!("model-{:05}-of-00007.safetensors", n + 1);
        assert_eq!(size_of(qwen4_weights, &path), size, "{path}");
    }
    for path in [
        "config.json",
        "tokenizer.json",
        "tokenizer_config.json",
        "chat_template.jinja",
        "generation_config.json",
        "model.safetensors.index.json",
        "preprocessor_config.json",
        "video_preprocessor_config.json",
        "vocab.json",
        "merges.txt",
        "README.md",
        "LICENSE",
        "NOTICE",
    ] {
        assert!(size_of(qwen4_weights, path) > 0, "{path}");
    }

    let qwen4_draft = &qwen4.parts[1];
    assert_eq!(qwen4_draft.repo, "RadixArk/Qwen4-35B-A3B-Dflash2");
    assert_eq!(
        qwen4_draft.revision,
        "cb9d9b21871526620506c9a6fb4d3f5ffff1bdc7"
    );
    assert_eq!(qwen4_draft.folder, "qwen4-35b-a3b-dflash2");
    assert_eq!(
        qwen4_draft.base_url.as_deref(),
        Some("https://codegraff.com/qwen4/files/draft/")
    );
    assert_eq!(size_of(qwen4_draft, "model.safetensors"), 790_326_352);
    assert_eq!(
        sha_of(qwen4_draft, "model.safetensors"),
        "50dd263ecee4e8e8ec26c1a7c3d3b9630450305483c35cad2f4b60cb7ad3dc9d"
    );
    for path in ["config.json", "README.md", "LICENSE", "NOTICE"] {
        assert!(size_of(qwen4_draft, path) > 0, "{path}");
    }
    let qwen4_total = verify_files_and_total(qwen4);
    assert!(
        (32_945_284_137..33_100_000_000).contains(&qwen4_total),
        "qwen4 totals {qwen4_total} bytes"
    );

    // 2. Muse-Glimmer-1.5-30B-INT4
    let glimmer = &all[1];
    let glimmer_roles: Vec<&str> = glimmer.parts.iter().map(|p| p.role.as_str()).collect();
    assert_eq!(glimmer_roles, ["weights", "draft"]);

    let glimmer_weights = &glimmer.parts[0];
    assert_eq!(
        glimmer_weights.repo,
        "meta-models/Muse-Glimmer-1.5-30B-INT4"
    );
    assert_eq!(
        glimmer_weights.revision,
        "a40eef960bfbb0afd41ced4ba1fc168f46d968bf"
    );
    assert_eq!(glimmer_weights.folder, "muse-glimmer-1.5-30b-int4");
    assert_eq!(
        glimmer_weights.base_url.as_deref(),
        Some("https://codegraff.com/glimmer/files/weights/")
    );
    for (n, size) in [
        5_365_367_904u64,
        5_325_425_088,
        3_674_087_016,
        1_655_356_584,
    ]
    .into_iter()
    .enumerate()
    {
        let path = format!("model-{:05}-of-00004.safetensors", n + 1);
        assert_eq!(size_of(glimmer_weights, &path), size, "{path}");
    }
    for path in [
        "config.json",
        "tokenizer.json",
        "tokenizer_config.json",
        "chat_template.jinja",
        "generation_config.json",
        "model.safetensors.index.json",
        "packed_quant_config.json",
        "processor_config.json",
        "qat_quantization_spec.json",
        "README.md",
        "LICENSE",
        "NOTICE",
        "USAGE_POLICY.md",
    ] {
        assert!(size_of(glimmer_weights, path) > 0, "{path}");
    }

    let glimmer_draft = &glimmer.parts[1];
    assert_eq!(
        glimmer_draft.repo,
        "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
    );
    assert_eq!(
        glimmer_draft.revision,
        "1966a87abdb368b106ae19d1382667ecf6d0b928"
    );
    assert_eq!(glimmer_draft.folder, "muse-glimmer-1.5-30b-int4-assistant");
    assert_eq!(
        glimmer_draft.base_url.as_deref(),
        Some("https://codegraff.com/glimmer/files/draft/")
    );
    assert_eq!(size_of(glimmer_draft, "model.safetensors"), 1_750_416_504);
    assert_eq!(
        sha_of(glimmer_draft, "model.safetensors"),
        "65247c973f2469b9766c89d3792a57f58977aef0231b0509dab86810ba5d962e"
    );
    for path in [
        "config.json",
        "model.safetensors.index.json",
        "packed_quant_config.json",
        "README.md",
        "LICENSE",
        "NOTICE",
        "USAGE_POLICY.md",
    ] {
        assert!(size_of(glimmer_draft, path) > 0, "{path}");
    }
    let glimmer_total = verify_files_and_total(glimmer);
    assert_eq!(glimmer_total, 17_799_248_684);

    // 3. Muse-Glimmer-1.5-30B-INT8
    let glimmer_int8 = &all[2];
    let glimmer_int8_roles: Vec<&str> =
        glimmer_int8.parts.iter().map(|p| p.role.as_str()).collect();
    assert_eq!(glimmer_int8_roles, ["weights", "draft"]);

    let glimmer_int8_weights = &glimmer_int8.parts[0];
    assert_eq!(
        glimmer_int8_weights.repo,
        "netprojects/Muse-Glimmer-1.5-30B-MLX-8bit"
    );
    assert_eq!(
        glimmer_int8_weights.revision,
        "54dcae8677ba027b2f5ac7e573d49c1bd38d978e"
    );
    assert_eq!(glimmer_int8_weights.folder, "muse-glimmer-1.5-30b-mlx-8bit");
    assert_eq!(
        glimmer_int8_weights.base_url.as_deref(),
        Some("https://codegraff.com/glimmer/files/weights-int8/")
    );
    for (n, size) in [
        5_260_158_455u64,
        5_283_410_106,
        5_345_020_212,
        5_312_377_490,
        5_283_410_158,
        5_357_648_193,
        1_598_957_761,
    ]
    .into_iter()
    .enumerate()
    {
        let path = format!("model-{:05}-of-00007.safetensors", n + 1);
        assert_eq!(size_of(glimmer_int8_weights, &path), size, "{path}");
    }
    for path in [
        "config.json",
        "tokenizer.json",
        "tokenizer_config.json",
        "chat_template.jinja",
        "generation_config.json",
        "model.safetensors.index.json",
        "processor_config.json",
        "README.md",
        "LICENSE",
        "NOTICE",
        "USAGE_POLICY.md",
    ] {
        assert!(size_of(glimmer_int8_weights, path) > 0, "{path}");
    }

    let glimmer_int8_draft = &glimmer_int8.parts[1];
    assert_eq!(
        glimmer_int8_draft.repo,
        "meta-models/Muse-Glimmer-1.5-30B-assistant"
    );
    assert_eq!(
        glimmer_int8_draft.revision,
        "f8417c127ef82fd30337acd210ea2a89c9f9f65c"
    );
    assert_eq!(glimmer_int8_draft.folder, "muse-glimmer-1.5-30b-assistant");
    assert_eq!(
        glimmer_int8_draft.base_url.as_deref(),
        Some("https://codegraff.com/glimmer/files/draft-bf16/")
    );
    assert_eq!(
        size_of(glimmer_int8_draft, "model.safetensors"),
        5_544_328_424
    );
    assert_eq!(
        sha_of(glimmer_int8_draft, "model.safetensors"),
        "8efd4ed1bdafd9f0b606a58a5c6d7fe36ae56cc0b64989140a0c5f1a8cbeecfa"
    );
    for path in [
        "config.json",
        "README.md",
        "LICENSE",
        "NOTICE",
        "USAGE_POLICY.md",
    ] {
        assert!(size_of(glimmer_int8_draft, path) > 0, "{path}");
    }
    let glimmer_int8_total = verify_files_and_total(glimmer_int8);
    assert_eq!(glimmer_int8_total, 39_013_826_034);
    assert_eq!(glimmer_total + glimmer_int8_total, 56_813_074_718);
}

// ------------------------------------------------------------ downloads

/// ND-11
#[tokio::test]
async fn download_writes_part_files_and_renames_only_after_verifying() {
    let r = rig();
    let shard = r.weights(SHARD_1);
    let saw_part = Arc::new(AtomicBool::new(false));
    let saw_final_early = Arc::new(AtomicBool::new(false));
    {
        let (shard, saw_part, saw_final_early) =
            (shard.clone(), saw_part.clone(), saw_final_early.clone());
        let shard_url = weights_url(SHARD_1);
        r.net.set_hook(Some(Arc::new(move |u: &str, index: usize| {
            if u == shard_url && index >= 2 {
                if part_path(&shard).exists() {
                    saw_part.store(true, Ordering::SeqCst);
                }
                if shard.exists() {
                    saw_final_early.store(true, Ordering::SeqCst);
                }
            }
        })));
    }
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete);
    assert_eq!(status.bytes_done, r.fx.total);
    assert_eq!(status.bytes_total, r.fx.total);
    assert_eq!(status.error, None);
    assert_eq!(status.current_file, None);
    assert!(
        saw_part.load(Ordering::SeqCst),
        "bytes in flight belong in {SHARD_1}.part"
    );
    assert!(
        !saw_final_early.load(Ordering::SeqCst),
        "{SHARD_1} appeared under its final name before it was verified"
    );
    r.assert_all_files_final();
    // One plain GET per file, and exactly the files' bytes.
    assert_eq!(r.net.requests().len(), r.fx.bodies.len());
    for u in r.fx.bodies.keys() {
        assert_eq!(r.net.requests_for(u), [None], "{u}");
    }
    assert_eq!(r.net.bytes_served(), r.fx.total);
}

/// ND-12
#[tokio::test]
async fn download_reports_downloading_then_verifying_then_complete() {
    let r = rig();
    let seen: Arc<Mutex<Vec<ModelDownloadStatus>>> = Arc::default();
    {
        let seen = seen.clone();
        r.dl.set_observer(Arc::new(move |s: &ModelDownloadStatus| {
            seen.lock().unwrap().push(s.clone());
        }));
    }
    let started = r.dl.start(MODEL).expect("the download starts");
    assert_eq!(started.state, DownloadState::Downloading);
    assert_eq!(started.bytes_total, r.fx.total);
    r.dl.wait_idle().await;

    let seen = seen.lock().unwrap().clone();
    let at = |state: DownloadState, file: &str| {
        seen.iter()
            .position(|s| s.state == state && s.current_file.as_deref() == Some(file))
    };
    let downloading = at(DownloadState::Downloading, SHARD_1)
        .unwrap_or_else(|| panic!("never reported downloading {SHARD_1}"));
    let verifying = at(DownloadState::Verifying, SHARD_1)
        .unwrap_or_else(|| panic!("never reported verifying {SHARD_1}"));
    assert!(downloading < verifying);
    let last = seen.last().unwrap();
    assert_eq!(last.state, DownloadState::Complete);
    assert_eq!(last.current_file, None);
    assert_eq!(last.bytes_done, r.fx.total);
    // Progress only goes up, and the total never changes.
    for pair in seen.windows(2) {
        assert!(pair[0].bytes_done <= pair[1].bytes_done, "{pair:?}");
        assert_eq!(pair[1].bytes_total, r.fx.total);
    }
    // Some report lands part way through the largest file.
    assert!(
        seen.iter()
            .any(|s| s.bytes_done > 0 && s.bytes_done < r.fx.total),
        "no progress was reported between nothing and everything"
    );
}

/// ND-13
#[tokio::test]
async fn download_hash_mismatch_deletes_the_part_and_names_the_file() {
    let r = rig();
    // The right length, the wrong bytes.
    r.net
        .set(&weights_url(SHARD_2), Serve::Body(seeded(99, 3000)));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains(SHARD_2), "{error:?}");
    assert!(error.contains("SHA-256"), "{error:?}");
    assert!(status.retryable);
    assert!(!r.weights(SHARD_2).exists());
    assert!(!part_path(&r.weights(SHARD_2)).exists());
    r.assert_no_half_renamed_file();
    assert!(status.bytes_done < r.fx.total);

    // Retry fetches that file again, whole.
    r.net.set(
        &weights_url(SHARD_2),
        Serve::Body(r.fx.bodies[&weights_url(SHARD_2)].clone()),
    );
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete);
    assert_eq!(status.error, None);
    assert_eq!(r.net.requests_for(&weights_url(SHARD_2)), [None, None]);
    r.assert_all_files_final();
}

/// ND-14
#[tokio::test]
async fn download_interrupted_resumes_from_the_bytes_on_disk() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    let body = r.fx.bodies[&shard_url].clone();
    r.net.set(&shard_url, Serve::DropAfter(body.clone(), 1536));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains(SHARD_1), "{error:?}");
    assert!(error.contains("connection reset"), "{error:?}");
    assert!(status.retryable);
    assert!(!r.weights(SHARD_1).exists());
    assert_eq!(file_len(&part_path(&r.weights(SHARD_1))), Some(1536));

    r.net.set(&shard_url, Serve::Body(body));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete);
    assert_eq!(r.net.requests_for(&shard_url), [None, Some(1536)]);
    // No sibling file re-fetched from byte 0 (either finished/unstarted [None]
    // or resumed cleanly from its .part [None, Some(offset > 0)]).
    for u in r.fx.bodies.keys().filter(|u| **u != shard_url) {
        let reqs = r.net.requests_for(u);
        assert!(
            reqs == [None]
                || (reqs.len() == 2 && reqs[0].is_none() && matches!(reqs[1], Some(n) if n > 0)),
            "{u}: {reqs:?}"
        );
    }
    assert_eq!(r.net.bytes_served(), r.fx.total);
    r.assert_all_files_final();
}

/// ND-15
#[tokio::test]
async fn download_restarts_a_file_when_the_server_ignores_range() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    let body = r.fx.bodies[&shard_url].clone();
    write_file(&part_path(&r.weights(SHARD_1)), &body[..1536]);
    r.net.set(&shard_url, Serve::IgnoreRange(body.clone()));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    // It asked for the rest, got the whole file, and kept exactly one copy.
    assert_eq!(r.net.requests_for(&shard_url).first(), Some(&Some(1536)));
    assert_eq!(std::fs::read(r.weights(SHARD_1)).unwrap(), body);
    r.assert_all_files_final();
}

/// ND-16
#[tokio::test]
async fn download_pause_keeps_parts_and_resume_finishes() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    {
        let (dl, shard_url) = (r.dl.clone(), shard_url.clone());
        r.net.set_hook(Some(Arc::new(move |u: &str, index: usize| {
            if u == shard_url && index == 2 {
                let _ = dl.pause(MODEL);
            }
        })));
    }
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Paused);
    assert_eq!(status.error, None);
    assert_eq!(status.bytes_total, r.fx.total);
    let part = file_len(&part_path(&r.weights(SHARD_1))).expect("the paused file keeps its .part");
    assert!((1024..=1536).contains(&part), "{part} bytes in the .part");
    assert!(!r.weights(SHARD_1).exists());
    assert!(status.bytes_done >= part && status.bytes_done < r.fx.total);
    r.assert_no_half_renamed_file();

    r.net.set_hook(None);
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete);
    assert_eq!(r.net.requests_for(&shard_url), [None, Some(part)]);
    assert_eq!(r.net.bytes_served(), r.fx.total + (1536 - part));
    r.assert_all_files_final();
}

/// ND-17
#[tokio::test]
async fn download_cancel_stops_promptly_and_keeps_parts() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    let last_chunk = Arc::new(AtomicUsize::new(0));
    let requests_at_cancel = Arc::new(AtomicUsize::new(0));
    {
        let (dl, net, shard_url, last_chunk, requests_at_cancel) = (
            r.dl.clone(),
            r.net.clone(),
            shard_url.clone(),
            last_chunk.clone(),
            requests_at_cancel.clone(),
        );
        r.net.set_hook(Some(Arc::new(move |u: &str, index: usize| {
            if u != shard_url {
                return;
            }
            last_chunk.store(index, Ordering::SeqCst);
            if index == 2 {
                requests_at_cancel.store(net.requests().len(), Ordering::SeqCst);
                let _ = dl.cancel(MODEL);
            }
        })));
    }
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::NotDownloaded);
    assert_eq!(status.error, None);
    // The chunk in flight was the last one asked for, and nothing else was
    // requested afterwards.
    assert_eq!(last_chunk.load(Ordering::SeqCst), 2);
    assert_eq!(
        r.net.requests().len(),
        requests_at_cancel.load(Ordering::SeqCst)
    );
    let part = file_len(&part_path(&r.weights(SHARD_1))).expect("cancel keeps the .part");
    assert!((1024..=1536).contains(&part), "{part} bytes in the .part");
    assert!(!r.weights(SHARD_1).exists());
    r.assert_no_half_renamed_file();
    // The kept bytes still count, so the card can say what a new download
    // starts from.
    assert!(status.bytes_done >= part && status.bytes_done < r.fx.total);

    // Downloading again continues from the kept bytes.
    r.net.set_hook(None);
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete);
    assert_eq!(r.net.requests_for(&shard_url), [None, Some(part)]);
    r.assert_all_files_final();
}

/// ND-18
#[tokio::test]
async fn download_started_twice_runs_once() {
    let r = rig();
    let gate = Arc::new(tokio::sync::Semaphore::new(0));
    *r.net.0.gate.lock().unwrap() = Some(gate.clone());
    let first = r.dl.start(MODEL).expect("the download starts");
    let second =
        r.dl.start(MODEL)
            .expect("a second start answers with the running download");
    assert_eq!(first.state, DownloadState::Downloading);
    assert_eq!(second.state, DownloadState::Downloading);
    gate.add_permits(1_000);
    r.dl.wait_idle().await;
    assert_eq!(r.status().state, DownloadState::Complete);
    for u in r.fx.bodies.keys() {
        assert_eq!(r.net.requests_for(u), [None], "{u} was fetched twice");
    }
    assert_eq!(r.net.bytes_served(), r.fx.total);

    // Starting a finished download fetches nothing.
    let again = r.run().await;
    assert_eq!(again.state, DownloadState::Complete);
    assert_eq!(r.net.requests().len(), r.fx.bodies.len());
}

/// ND-19
#[tokio::test]
async fn download_result_validates_as_a_checkpoint_with_its_draft() {
    let r = rig();
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete);
    let weights = r.root.join(WEIGHTS_FOLDER);
    assert_eq!(status.destination, weights.display().to_string());
    let config = validate_checkpoint_dir(&weights).expect("the downloaded folder validates");
    assert_eq!(config.model_kind, NativeModelKind::Qwen4);
    assert_eq!(
        detect_qwen4_draft_dir(&weights),
        Some(r.root.join(DRAFT_FOLDER))
    );
    assert!(r.draft("model.safetensors").exists());
}

/// ND-20
#[tokio::test]
async fn download_refuses_manifest_paths_outside_the_destination() {
    let probe = tempfile::tempdir().unwrap();
    let absolute = probe.path().join("abs-escape.bin").display().to_string();
    for (folder, path, names) in [
        (WEIGHTS_FOLDER, "../escape.bin", "../escape.bin"),
        (
            WEIGHTS_FOLDER,
            "nested/../../escape.bin",
            "nested/../../escape.bin",
        ),
        (WEIGHTS_FOLDER, absolute.as_str(), absolute.as_str()),
        ("../outside", "escape.bin", "../outside"),
    ] {
        let body = seeded(7, 600);
        let manifest = ModelManifest {
            model: MODEL.into(),
            parts: vec![ManifestPart {
                role: "weights".into(),
                repo: REPO.into(),
                revision: REV.into(),
                folder: folder.into(),
                base_url: None,
                files: vec![manifest_file(path, &body)],
            }],
        };
        let r = rig_with(Some(manifest));
        // Whatever URL it might ask for, the server would answer.
        r.net.set(&weights_url(path), Serve::Body(body));
        let err =
            r.dl.start(MODEL)
                .expect_err(&format!("folder {folder:?}, path {path:?} must be refused"));
        r.dl.wait_idle().await;
        assert!(err.contains(names), "{names:?} is not in {err:?}");
        assert!(r.net.requests().is_empty(), "{:?}", r.net.requests());
        // Nothing was written: not beside the models folder, not in it.
        let beside: Vec<_> = std::fs::read_dir(r.tmp.path())
            .unwrap()
            .flatten()
            .map(|e| e.file_name())
            .collect();
        assert_eq!(beside, ["models"]);
        assert!(regular_files_under(r.tmp.path()).is_empty());
        assert!(!probe.path().join("abs-escape.bin").exists());
    }
}

/// ND-21
#[tokio::test]
async fn download_bad_status_names_the_file() {
    for (code, retryable) in [(404u16, false), (403, false), (500, true), (503, true)] {
        let r = rig();
        r.net.set(&weights_url(SHARD_1), Serve::Status(code));
        let status = r.run().await;
        assert_eq!(status.state, DownloadState::Failed, "{code}");
        let error = status.error.clone().expect("a failed download says why");
        assert!(error.contains(SHARD_1), "{error:?}");
        assert!(error.contains(&code.to_string()), "{error:?}");
        assert_eq!(status.retryable, retryable, "{code}");
        // The error page was not kept as the file.
        assert!(!r.weights(SHARD_1).exists());
        assert_eq!(
            file_len(&part_path(&r.weights(SHARD_1))).unwrap_or(0),
            0,
            "{code}: the error page was written into the .part"
        );
        r.assert_no_half_renamed_file();
    }
}

/// ND-22
#[tokio::test]
async fn download_refuses_a_redirect_to_plain_http() {
    let r = rig();
    let insecure = "http://cdn.synthetic.test/blob/shard-1";
    r.net
        .set(&weights_url(SHARD_1), Serve::Redirect(insecure.into()));
    r.net.set(
        insecure,
        Serve::Body(r.fx.bodies[&weights_url(SHARD_1)].clone()),
    );
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains(SHARD_1), "{error:?}");
    assert!(error.contains("HTTPS"), "{error:?}");
    assert!(!status.retryable);
    assert!(
        r.net
            .requests()
            .iter()
            .all(|(u, _)| u.starts_with("https://")),
        "{:?}",
        r.net.requests()
    );
    assert!(!r.weights(SHARD_1).exists());
}

/// ND-23
#[tokio::test]
async fn download_follows_an_https_redirect_with_its_range() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    let cdn = "https://cdn.synthetic.test/blob/shard-1";
    let body = r.fx.bodies[&shard_url].clone();
    write_file(&part_path(&r.weights(SHARD_1)), &body[..1024]);
    r.net.set(&shard_url, Serve::Redirect(cdn.into()));
    r.net.set(cdn, Serve::Body(body));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(r.net.requests_for(cdn), [Some(1024)]);
    r.assert_all_files_final();
}

/// ND-24
#[tokio::test]
async fn download_short_body_names_the_file() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    r.net.set(
        &shard_url,
        Serve::EndAfter(r.fx.bodies[&shard_url].clone(), 1024),
    );
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains(SHARD_1), "{error:?}");
    // What it got, of what it expected (4096 bytes).
    assert!(error.contains("1.0 kB"), "{error:?}");
    assert!(error.contains("4.0 kB"), "{error:?}");
    assert!(status.retryable);
    assert!(!r.weights(SHARD_1).exists());
    r.assert_no_half_renamed_file();
}

/// ND-25
#[tokio::test]
async fn download_refuses_to_start_without_enough_free_space() {
    let r = rig();
    r.disk.0.store(1_500_000_000, Ordering::SeqCst);
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    // Needed (the files plus the 2 GB margin), free, and how much to free.
    for want in ["2.0 GB", "1.5 GB", "500.0 MB"] {
        assert!(error.contains(want), "{want:?} is not in {error:?}");
    }
    assert!(!status.retryable);
    assert!(r.net.requests().is_empty(), "{:?}", r.net.requests());
    for part in &r.fx.manifest.parts {
        for file in &part.files {
            let path = r.root.join(&part.folder).join(&file.path);
            assert!(
                !path.exists() && !part_path(&path).exists(),
                "{}",
                path.display()
            );
        }
    }

    // Exactly enough: the files plus the margin.
    r.disk
        .0
        .store(r.fx.total + FREE_SPACE_MARGIN_BYTES, Ordering::SeqCst);
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
}

/// ND-26
#[tokio::test]
async fn download_free_space_counts_only_what_is_left() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    write_file(
        &part_path(&r.weights(SHARD_1)),
        &r.fx.bodies[&shard_url][..2048],
    );
    // Enough for the remainder and the margin, not for the whole model.
    r.disk.0.store(
        r.fx.total - 2048 + FREE_SPACE_MARGIN_BYTES,
        Ordering::SeqCst,
    );
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(r.net.requests_for(&shard_url), [Some(2048)]);
}

/// ND-27
#[tokio::test]
async fn download_redownloads_wrong_size_and_wrong_hash_files() {
    let r = rig();
    // Too short under its final name, and the right length with other bytes.
    write_file(&r.weights(SHARD_2), &seeded(2, 100));
    write_file(&r.weights("tokenizer.json"), b"[]");
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(r.net.requests_for(&weights_url(SHARD_2)), [None]);
    assert_eq!(r.net.requests_for(&weights_url("tokenizer.json")), [None]);
    assert_eq!(std::fs::read(r.weights("tokenizer.json")).unwrap(), b"{}");
    r.assert_all_files_final();
}

/// ND-28
#[tokio::test]
async fn download_of_a_model_without_a_manifest_is_refused_by_name() {
    let r = rig();
    assert_eq!(r.dl.statuses().len(), 1);
    for model in ["flint", "inkling"] {
        assert_eq!(r.dl.status(model), None);
        let err =
            r.dl.start(model)
                .expect_err("a model without a manifest has no in-app download");
        assert!(err.contains(model), "{model:?} is not in {err:?}");
    }
    r.dl.wait_idle().await;
    assert!(r.net.requests().is_empty());
}

// ---------------------------------------------------------------- state

/// ND-29
#[tokio::test]
async fn download_paused_state_survives_a_restart_without_hashing() {
    let mut r = rig();
    {
        let (dl, shard_url) = (r.dl.clone(), weights_url(SHARD_2));
        r.net.set_hook(Some(Arc::new(move |u: &str, index: usize| {
            if u == shard_url && index == 3 {
                let _ = dl.pause(MODEL);
            }
        })));
    }
    let before = r.run().await;
    assert_eq!(before.state, DownloadState::Paused);
    assert!(before.bytes_done > 0 && before.bytes_done < r.fx.total);
    r.net.set_hook(None);

    r.restart();
    let requests = r.net.requests().len();
    for _ in 0..20 {
        let after = r.status();
        assert_eq!(after.state, DownloadState::Paused);
        assert_eq!(after.bytes_done, before.bytes_done);
        assert_eq!(after.bytes_total, r.fx.total);
        assert_eq!(after.error, None);
    }
    assert_eq!(r.dl.hashed_bytes(), 0, "status polls must not hash");
    assert_eq!(
        r.net.requests().len(),
        requests,
        "status polls must not fetch"
    );

    // Resume finishes from there.
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete);
    // At most the chunk that was in flight is fetched a second time.
    assert!(r.net.bytes_served() <= r.fx.total + CHUNK as u64);
    r.assert_all_files_final();
}

/// ND-30
#[tokio::test]
async fn download_killed_mid_way_restarts_as_paused() {
    let r = rig();
    // Nothing on disk: not downloaded, and it says where it would go.
    let empty = r.status();
    assert_eq!(empty.state, DownloadState::NotDownloaded);
    assert_eq!(empty.bytes_done, 0);
    assert_eq!(empty.bytes_total, r.fx.total);
    assert_eq!(
        empty.destination,
        r.root.join(WEIGHTS_FOLDER).display().to_string()
    );
    assert_eq!(empty.error, None);
    assert!(!empty.retryable);

    // What an engine killed part way leaves: two finished files and a .part.
    write_file(&r.weights("config.json"), QWEN4_CONFIG.as_bytes());
    write_file(&r.weights("tokenizer.json"), b"{}");
    write_file(
        &part_path(&r.weights(SHARD_1)),
        &r.fx.bodies[&weights_url(SHARD_1)][..1000],
    );
    let status = r.status();
    assert_eq!(status.state, DownloadState::Paused);
    assert_eq!(
        status.bytes_done,
        QWEN4_CONFIG.len() as u64 + 2 + 1000,
        "paused at N of M counts finished files and the .part"
    );
    assert_eq!(status.bytes_total, r.fx.total);
    assert_eq!(r.dl.hashed_bytes(), 0);
    assert!(r.net.requests().is_empty());
}

/// ND-31
#[tokio::test]
async fn download_failed_state_survives_a_restart() {
    let mut r = rig();
    r.net.set(&weights_url(SHARD_2), Serve::Status(503));
    let before = r.run().await;
    assert_eq!(before.state, DownloadState::Failed);
    let error = before.error.clone().expect("a failed download says why");
    assert!(
        error.contains(SHARD_2) && error.contains("503"),
        "{error:?}"
    );

    r.restart();
    let after = r.status();
    assert_eq!(after.state, DownloadState::Failed);
    assert_eq!(after.error, Some(error));
    assert_eq!(after.retryable, before.retryable);
    assert_eq!(after.bytes_done, before.bytes_done);
    assert_eq!(r.dl.hashed_bytes(), 0);
}

/// ND-32
#[tokio::test]
async fn download_cancelled_state_survives_a_restart() {
    let mut r = rig();
    {
        let (dl, shard_url) = (r.dl.clone(), weights_url(SHARD_1));
        r.net.set_hook(Some(Arc::new(move |u: &str, index: usize| {
            if u == shard_url && index == 4 {
                let _ = dl.cancel(MODEL);
            }
        })));
    }
    let before = r.run().await;
    assert_eq!(before.state, DownloadState::NotDownloaded);
    assert!(before.bytes_done > 0);
    r.net.set_hook(None);

    r.restart();
    let after = r.status();
    assert_eq!(
        after.state,
        DownloadState::NotDownloaded,
        "a cancelled download does not come back as paused"
    );
    assert_eq!(after.bytes_done, before.bytes_done);
}

/// ND-33
#[tokio::test]
async fn download_complete_state_survives_a_restart() {
    let mut r = rig();
    assert_eq!(r.run().await.state, DownloadState::Complete);
    let requests = r.net.requests().len();
    r.restart();
    for _ in 0..20 {
        let status = r.status();
        assert_eq!(status.state, DownloadState::Complete);
        assert_eq!(status.bytes_done, r.fx.total);
    }
    assert_eq!(r.dl.hashed_bytes(), 0, "status polls must not hash");
    // Starting it again fetches nothing.
    assert_eq!(r.run().await.state, DownloadState::Complete);
    assert_eq!(r.net.requests().len(), requests);
}

// ---------------------------------------------------------- performance

/// ND-34
#[tokio::test]
async fn download_resume_fetches_only_the_remainder() {
    // One 64 kB file whose .part already holds fifteen sixteenths of it.
    let body = seeded(11, 65_536);
    let manifest = ModelManifest {
        model: MODEL.into(),
        parts: vec![ManifestPart {
            role: "weights".into(),
            repo: REPO.into(),
            revision: REV.into(),
            folder: WEIGHTS_FOLDER.into(),
            base_url: None,
            files: vec![manifest_file("big.safetensors", &body)],
        }],
    };
    let r = rig_with(Some(manifest));
    let big_url = weights_url("big.safetensors");
    r.net.set(&big_url, Serve::Body(body.clone()));
    write_file(&part_path(&r.weights("big.safetensors")), &body[..61_440]);

    r.dl.start(MODEL).expect("the download starts");
    r.dl.wait_idle().await;
    let status = r.dl.status(MODEL).expect("a status");
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(r.net.requests_for(&big_url), [Some(61_440)]);
    // 4 kB were missing; a from-scratch fetch would serve 64 kB.
    let served = r.net.bytes_served();
    assert!(
        served * 8 <= body.len() as u64,
        "resuming served {served} bytes of a {}-byte file",
        body.len()
    );
    assert_eq!(std::fs::read(r.weights("big.safetensors")).unwrap(), body);
}

/// ND-35
#[tokio::test]
async fn download_status_polls_do_not_rehash() {
    let r = rig();
    let polls = Arc::new(AtomicUsize::new(0));
    let rehashed = Arc::new(AtomicBool::new(false));
    {
        let (dl, polls, rehashed) = (r.dl.clone(), polls.clone(), rehashed.clone());
        r.net.set_hook(Some(Arc::new(move |_: &str, _: usize| {
            let before = dl.hashed_bytes();
            for _ in 0..5 {
                let _ = dl.status(MODEL);
                polls.fetch_add(1, Ordering::SeqCst);
            }
            if dl.hashed_bytes() != before {
                rehashed.store(true, Ordering::SeqCst);
            }
        })));
    }
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete);
    assert!(polls.load(Ordering::SeqCst) >= 50, "the hook polled");
    assert!(
        !rehashed.load(Ordering::SeqCst),
        "a status poll during the download hashed a file"
    );
    let hashed = r.dl.hashed_bytes();
    // Every byte is hashed to verify it, about once: not once per poll.
    assert!(
        hashed >= r.fx.total,
        "{hashed} bytes hashed of {}",
        r.fx.total
    );
    assert!(
        hashed <= 2 * r.fx.total,
        "{hashed} bytes hashed of {}",
        r.fx.total
    );
    for _ in 0..50 {
        let _ = r.dl.status(MODEL);
    }
    assert_eq!(r.dl.hashed_bytes(), hashed);
}

// -------------------------------------------------- the engine's status

fn manager_over(r: &Rig) -> (FlintManager, Arc<HarnessRegistry>) {
    let registry = Arc::new(HarnessRegistry::new());
    // Saved folders, so `status` probes nothing outside the temp folder.
    for kind in [
        NativeModelKind::Flint,
        NativeModelKind::Inkling,
        NativeModelKind::Qwen4,
    ] {
        registry.set_native_model_prefs(
            kind,
            Some(
                r.tmp
                    .path()
                    .join(format!("no-{}-weights", kind.as_str()))
                    .display()
                    .to_string(),
            ),
            None,
        );
    }
    let mgr = FlintManager::with_model_downloader(
        r.tmp.path().to_path_buf(),
        registry.clone(),
        FlintHardware::new(true, 64 * GIB),
        r.dl.clone(),
    );
    (mgr, registry)
}

/// ND-36
#[tokio::test]
async fn native_status_lists_the_qwen4_download_and_none_for_flint_or_inkling() {
    let r = rig();
    let (mgr, _registry) = manager_over(&r);
    let status = mgr.status();
    assert_eq!(status.downloads.len(), 1, "{:?}", status.downloads);
    let download = &status.downloads[0];
    assert_eq!(download.model, "qwen4");
    assert_eq!(download.state, DownloadState::NotDownloaded);
    assert_eq!(download.bytes_done, 0);
    assert_eq!(download.bytes_total, r.fx.total);

    // As the desktop client reads it.
    let wire = serde_json::to_value(&status).unwrap();
    assert_eq!(
        wire["downloads"],
        serde_json::json!([{
            "model": "qwen4",
            "state": "not_downloaded",
            "bytesDone": 0,
            "bytesTotal": r.fx.total,
            "currentFile": null,
            "destination": r.root.join(WEIGHTS_FOLDER).display().to_string(),
            "error": null,
            "retryable": false,
        }])
    );
}

/// ND-37
#[tokio::test]
async fn native_download_of_flint_or_inkling_points_to_the_browser() {
    let r = rig();
    let (mgr, _registry) = manager_over(&r);
    for (kind, label, link) in [
        (
            NativeModelKind::Flint,
            "Flint INT4",
            "https://codegraff.com/flint",
        ),
        (
            NativeModelKind::Inkling,
            "Inkling 2 Mini",
            "https://huggingface.co/thinkingmachines/Inkling-2-Mini",
        ),
    ] {
        for err in [
            mgr.start_model_download(kind)
                .expect_err("no in-app download"),
            mgr.pause_model_download(kind)
                .expect_err("no in-app download"),
            mgr.cancel_model_download(kind)
                .expect_err("no in-app download"),
        ] {
            assert!(err.contains(label), "{label:?} is not in {err:?}");
            assert!(err.contains(link), "{link:?} is not in {err:?}");
        }
    }
    r.dl.wait_idle().await;
    assert!(r.net.requests().is_empty());
}

/// ND-38
#[tokio::test]
async fn native_download_completion_makes_qwen4_startable_from_its_folder() {
    let r = rig();
    let (mgr, registry) = manager_over(&r);
    let before = mgr.status();
    assert!(!before.qwen4_checkpoint_valid);

    let started = mgr
        .start_model_download(NativeModelKind::Qwen4)
        .expect("the Qwen4 download starts");
    assert_eq!(started.downloads[0].state, DownloadState::Downloading);
    r.dl.wait_idle().await;

    let after = mgr.status();
    assert_eq!(after.downloads[0].state, DownloadState::Complete);
    assert_eq!(after.downloads[0].bytes_done, r.fx.total);
    let weights = r.root.join(WEIGHTS_FOLDER).display().to_string();
    assert_eq!(after.qwen4_checkpoint_dir, weights);
    assert!(
        after.qwen4_checkpoint_valid,
        "{:?}",
        after.qwen4_checkpoint_hint
    );
    assert!(after.qwen4_draft_detected);
    assert_eq!(registry.native_qwen4_checkpoint_dir(), Some(weights));
    // The other models' folders are left as they were.
    assert_eq!(after.flint_checkpoint_dir, before.flint_checkpoint_dir);
    assert_eq!(after.inkling_checkpoint_dir, before.inkling_checkpoint_dir);
}

/// ND-39
#[tokio::test]
async fn native_download_pause_and_cancel_answer_with_the_new_state() {
    let r = rig();
    let (mgr, _registry) = manager_over(&r);
    let gate = Arc::new(tokio::sync::Semaphore::new(0));
    *r.net.0.gate.lock().unwrap() = Some(gate.clone());
    mgr.start_model_download(NativeModelKind::Qwen4)
        .expect("the Qwen4 download starts");
    let paused = mgr
        .pause_model_download(NativeModelKind::Qwen4)
        .expect("pausing answers with a status");
    gate.add_permits(1_000);
    r.dl.wait_idle().await;
    assert_eq!(paused.downloads.len(), 1);
    assert_eq!(mgr.status().downloads[0].state, DownloadState::Paused);

    let cancelled = mgr
        .cancel_model_download(NativeModelKind::Qwen4)
        .expect("cancelling answers with a status");
    assert_eq!(cancelled.downloads[0].state, DownloadState::NotDownloaded);
    assert_eq!(
        mgr.status().downloads[0].state,
        DownloadState::NotDownloaded
    );
}

/// ND-71
#[test]
fn download_part_file_url_prefers_base_url_and_validates_https() {
    let mut part = ManifestPart {
        role: "weights".into(),
        repo: "mlx-community/Qwen4-35B-A3B-4bit".into(),
        revision: "8f55c0174eea7d6ee46ccaefdc1b59b219800209".into(),
        folder: WEIGHTS_FOLDER.into(),
        base_url: None,
        files: vec![ManifestFile {
            path: "config.json".into(),
            size: 2,
            sha256: sha_hex(b"{}"),
        }],
    };
    assert_eq!(
        part_file_url(&part, "config.json"),
        "https://huggingface.co/mlx-community/Qwen4-35B-A3B-4bit/resolve/8f55c0174eea7d6ee46ccaefdc1b59b219800209/config.json"
    );

    part.base_url = Some("https://codegraff.com/qwen4/files/weights/".into());
    assert_eq!(
        part_file_url(&part, "config.json"),
        "https://codegraff.com/qwen4/files/weights/config.json"
    );

    let check = |base_url: &str| {
        let mut p = part.clone();
        p.base_url = Some(base_url.into());
        validate_manifest(&ModelManifest {
            model: MODEL.into(),
            parts: vec![p],
        })
    };
    assert_eq!(check("https://codegraff.com/qwen4/files/weights/"), Ok(()));
    for bad in [
        "http://codegraff.com/qwen4/files/weights/",
        "https://codegraff.com/qwen4/files/weights",
        "https://codegraff.com/qwen4/files/weights/?x=1",
        "https://codegraff.com/qwen4/files/weights/#frag",
        "not-a-url/",
    ] {
        let err = check(bad).expect_err(&format!("bad baseUrl {bad:?} must be refused"));
        assert!(err.contains(bad), "{err:?}");
    }
}

/// ND-72
#[tokio::test]
async fn download_fetches_multiple_files_concurrently_up_to_limit() {
    struct BarrierTransport {
        bodies: HashMap<String, Vec<u8>>,
        barrier: Arc<tokio::sync::Barrier>,
        calls: AtomicUsize,
        in_flight: Arc<AtomicUsize>,
        peak_in_flight: Arc<AtomicUsize>,
    }

    struct TrackedBody {
        data: Vec<u8>,
        pos: usize,
        in_flight: Arc<AtomicUsize>,
        done: bool,
    }

    impl Drop for TrackedBody {
        fn drop(&mut self) {
            if !self.done {
                self.in_flight.fetch_sub(1, Ordering::SeqCst);
                self.done = true;
            }
        }
    }

    #[async_trait]
    impl BodyStream for TrackedBody {
        async fn chunk(&mut self) -> Result<Option<Vec<u8>>, String> {
            if self.pos >= self.data.len() {
                if !self.done {
                    self.in_flight.fetch_sub(1, Ordering::SeqCst);
                    self.done = true;
                }
                return Ok(None);
            }
            let end = (self.pos + CHUNK).min(self.data.len());
            let out = self.data[self.pos..end].to_vec();
            self.pos = end;
            Ok(Some(out))
        }
    }

    #[async_trait]
    impl DownloadTransport for BarrierTransport {
        async fn get(
            &self,
            url: &str,
            _range_from: Option<u64>,
        ) -> Result<TransportResponse, String> {
            let now = self.in_flight.fetch_add(1, Ordering::SeqCst) + 1;
            self.peak_in_flight.fetch_max(now, Ordering::SeqCst);
            if self.calls.fetch_add(1, Ordering::SeqCst) < DEFAULT_MAX_CONCURRENT_FILES {
                tokio::time::timeout(std::time::Duration::from_secs(5), self.barrier.wait())
                    .await
                    .expect("expected files to download concurrently up to the default limit");
            }
            let data = self.bodies.get(url).cloned().unwrap_or_default();
            Ok(TransportResponse {
                status: 200,
                location: None,
                body: Box::new(TrackedBody {
                    data,
                    pos: 0,
                    in_flight: self.in_flight.clone(),
                    done: false,
                }),
            })
        }
    }

    let base_url = "https://codegraff.com/qwen4/files/weights/";
    let mut files = Vec::new();
    let mut bodies = HashMap::new();
    let mut total = 0u64;
    for i in 0..(DEFAULT_MAX_CONCURRENT_FILES + 2) {
        let name = format!("f{i}.bin");
        let body = seeded(100 + i as u64, 1024);
        total += body.len() as u64;
        bodies.insert(format!("{base_url}{name}"), body.clone());
        files.push(manifest_file(&name, &body));
    }
    let manifest = ModelManifest {
        model: MODEL.into(),
        parts: vec![ManifestPart {
            role: "weights".into(),
            repo: REPO.into(),
            revision: REV.into(),
            folder: WEIGHTS_FOLDER.into(),
            base_url: Some(base_url.into()),
            files,
        }],
    };
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("models");
    let peak = Arc::new(AtomicUsize::new(0));
    let transport = Arc::new(BarrierTransport {
        bodies,
        barrier: Arc::new(tokio::sync::Barrier::new(DEFAULT_MAX_CONCURRENT_FILES)),
        calls: AtomicUsize::new(0),
        in_flight: Arc::new(AtomicUsize::new(0)),
        peak_in_flight: peak.clone(),
    });
    let dl = Arc::new(ModelDownloader::new(
        root.clone(),
        vec![manifest.clone()],
        transport,
        Arc::new(FakeDisk(AtomicU64::new(500_000_000_000))),
    ));
    dl.start(MODEL).unwrap();
    dl.wait_idle().await;
    let status = dl.status(MODEL).unwrap();
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(status.bytes_done, total);
    assert_eq!(dl.hashed_bytes(), total);
    assert_eq!(peak.load(Ordering::SeqCst), DEFAULT_MAX_CONCURRENT_FILES);
    for file in &manifest.parts[0].files {
        assert!(root.join(WEIGHTS_FOLDER).join(&file.path).exists());
    }
}

// ------------------------------------------------ breaker: mutation pass
//
// Each test below fails with one mutant of `model_download.rs` that the
// tests above let through, and passes without it.

fn one_file_manifest(folder: &str, path: &str, body: &[u8]) -> ModelManifest {
    ModelManifest {
        model: MODEL.into(),
        parts: vec![ManifestPart {
            role: "weights".into(),
            repo: REPO.into(),
            revision: REV.into(),
            folder: folder.into(),
            base_url: None,
            files: vec![manifest_file(path, body)],
        }],
    }
}

fn record_path(r: &Rig) -> PathBuf {
    r.root.join(format!("{MODEL}.download.json"))
}

/// A downloader as a restarted engine would make it, over `r`'s folder.
fn restarted(r: &Rig) -> ModelDownloader {
    ModelDownloader::new(
        r.root.clone(),
        vec![r.fx.manifest.clone()],
        Arc::new(r.net.clone()),
        r.disk.clone(),
    )
}

/// ND-116
#[test]
fn download_manifest_refuses_backslashes_and_a_bare_dot_folder() {
    let body = seeded(7, 64);
    for (folder, path, names) in [
        (
            WEIGHTS_FOLDER,
            "nested\\..\\escape.bin",
            "nested\\..\\escape.bin",
        ),
        (WEIGHTS_FOLDER, "..\\escape.bin", "..\\escape.bin"),
        ("weights\\..\\..", "a.bin", "weights\\..\\.."),
        ("..", "a.bin", ".."),
        (".", "a.bin", "."),
    ] {
        let err = validate_manifest(&one_file_manifest(folder, path, &body))
            .expect_err(&format!("folder {folder:?}, path {path:?} must be refused"));
        assert!(err.contains(names), "{names:?} is not in {err:?}");
        assert!(err.contains("leave the models folder"), "{err:?}");
    }
}

/// ND-117
#[tokio::test]
async fn download_follows_five_redirects_and_gives_up_on_a_loop() {
    // Five redirects, then the file: followed.
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    let body = r.fx.bodies[&shard_url].clone();
    let hop = |n: usize| format!("https://cdn.synthetic.test/hop/{n}");
    r.net.set(&shard_url, Serve::Redirect(hop(1)));
    for n in 1..5 {
        r.net.set(&hop(n), Serve::Redirect(hop(n + 1)));
    }
    r.net.set(&hop(5), Serve::Body(body));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    r.assert_all_files_final();

    // A loop: the first address and five redirects, then it stops.
    let r = rig();
    let (a, b) = (
        "https://cdn.synthetic.test/loop/a",
        "https://cdn.synthetic.test/loop/b",
    );
    r.net.set(&shard_url, Serve::Redirect(a.into()));
    r.net.set(a, Serve::Redirect(b.into()));
    r.net.set(b, Serve::Redirect(a.into()));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains(SHARD_1), "{error:?}");
    assert!(error.contains("redirected too many times"), "{error:?}");
    let asked = r
        .net
        .requests()
        .iter()
        .filter(|(u, _)| u == &shard_url || u == a || u == b)
        .count();
    assert_eq!(asked, 6, "{:?}", r.net.requests());
    assert!(!r.weights(SHARD_1).exists());
    assert_eq!(file_len(&part_path(&r.weights(SHARD_1))).unwrap_or(0), 0);
}

/// ND-118
#[tokio::test]
async fn download_refuses_a_redirect_to_anything_but_https() {
    for insecure in [
        "ftp://cdn.synthetic.test/blob/shard-1",
        "file:///private/synthetic/shard-1",
        "ws://cdn.synthetic.test/blob/shard-1",
    ] {
        let r = rig();
        r.net
            .set(&weights_url(SHARD_1), Serve::Redirect(insecure.into()));
        r.net.set(
            insecure,
            Serve::Body(r.fx.bodies[&weights_url(SHARD_1)].clone()),
        );
        let status = r.run().await;
        assert_eq!(status.state, DownloadState::Failed, "{insecure}");
        let error = status.error.clone().expect("a failed download says why");
        assert!(error.contains(SHARD_1), "{error:?}");
        assert!(error.contains("HTTPS"), "{error:?}");
        assert!(!status.retryable, "{insecure}");
        assert!(
            r.net
                .requests()
                .iter()
                .all(|(u, _)| u.starts_with("https://")),
            "{:?}",
            r.net.requests()
        );
        assert!(!r.weights(SHARD_1).exists());
    }
}

/// ND-74
#[tokio::test]
async fn download_follows_every_redirect_status() {
    for code in [301u16, 302, 303, 307, 308] {
        let r = rig();
        let shard_url = weights_url(SHARD_1);
        let cdn = "https://cdn.synthetic.test/blob/shard-1";
        r.net.set(&shard_url, Serve::RedirectWith(code, cdn.into()));
        r.net.set(cdn, Serve::Body(r.fx.bodies[&shard_url].clone()));
        let status = r.run().await;
        assert_eq!(
            status.state,
            DownloadState::Complete,
            "{code}: {:?}",
            status.error
        );
        assert_eq!(r.net.requests_for(cdn), [None], "{code}");
        r.assert_all_files_final();
    }
}

/// ND-75
#[tokio::test]
async fn download_starts_a_file_over_when_its_range_cannot_be_served() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    let body = r.fx.bodies[&shard_url].clone();
    write_file(&part_path(&r.weights(SHARD_1)), &body[..1536]);
    r.net.set(&shard_url, Serve::Unsatisfiable(body.clone()));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(r.net.requests_for(&shard_url), [Some(1536), None]);
    assert_eq!(std::fs::read(r.weights(SHARD_1)).unwrap(), body);
    r.assert_all_files_final();
}

/// ND-76
#[tokio::test]
async fn download_with_every_byte_in_part_files_is_not_complete_until_verified() {
    let r = rig();
    for part in &r.fx.manifest.parts {
        for file in &part.files {
            let body = &r.fx.bodies[&url(&part.repo, &part.revision, &file.path)];
            write_file(
                &part_path(&r.root.join(&part.folder).join(&file.path)),
                body,
            );
        }
    }
    let status = r.status();
    assert_eq!(status.bytes_done, r.fx.total);
    assert_eq!(
        status.state,
        DownloadState::Paused,
        "unverified .part files must not read as complete"
    );
    // Starting verifies what is there and fetches nothing.
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert!(r.net.requests().is_empty(), "{:?}", r.net.requests());
    r.assert_all_files_final();
}

/// ND-77
#[tokio::test]
async fn download_with_a_wrong_size_file_is_not_complete() {
    let r = rig();
    assert_eq!(r.run().await.state, DownloadState::Complete);
    // The engine restarts and finds one finished file cut short.
    let mut r = r;
    write_file(&r.weights(SHARD_2), &seeded(2, 100));
    r.restart();
    let status = r.status();
    assert_ne!(status.state, DownloadState::Complete);
    assert_eq!(status.bytes_done, r.fx.total - 3000);
}

/// ND-78
#[tokio::test]
async fn download_never_writes_more_than_the_manifest_size() {
    let r = rig();
    let shard_url = weights_url(SHARD_2);
    let body = r.fx.bodies[&shard_url].clone();
    // The server sends the file and then goes on sending.
    let mut long = body.clone();
    long.extend(seeded(41, 10_000));
    r.net.set(&shard_url, Serve::Body(long));
    let largest = Arc::new(AtomicU64::new(0));
    {
        let (largest, part) = (largest.clone(), part_path(&r.weights(SHARD_2)));
        r.net.set_hook(Some(Arc::new(move |_: &str, _: usize| {
            largest.fetch_max(file_len(&part).unwrap_or(0), Ordering::SeqCst);
        })));
    }
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(std::fs::read(r.weights(SHARD_2)).unwrap(), body);
    assert!(largest.load(Ordering::SeqCst) <= 3000);
    // It stopped asking once it had the file: at most the chunk that
    // crossed the end was served beyond it.
    assert!(
        r.net.bytes_served() <= r.fx.total + CHUNK as u64,
        "{} bytes served for a {} byte model",
        r.net.bytes_served(),
        r.fx.total
    );
    assert_eq!(status.bytes_done, r.fx.total);
}

/// ND-79
#[tokio::test]
async fn download_removes_a_wrong_file_before_fetching_its_bytes() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    let body = r.fx.bodies[&shard_url].clone();
    write_file(&r.weights(SHARD_1), &seeded(5, 100));
    write_file(&part_path(&r.weights(SHARD_1)), &body[..1536]);
    let named_while_fetching = Arc::new(AtomicBool::new(false));
    {
        let (seen, shard_url, path) = (
            named_while_fetching.clone(),
            shard_url.clone(),
            r.weights(SHARD_1),
        );
        r.net.set_hook(Some(Arc::new(move |u: &str, _: usize| {
            if u == shard_url && path.exists() {
                seen.store(true, Ordering::SeqCst);
            }
        })));
    }
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert!(
        !named_while_fetching.load(Ordering::SeqCst),
        "the wrong file kept its final name while its bytes were fetched"
    );
    assert_eq!(r.net.requests_for(&shard_url), [Some(1536)]);
    r.assert_all_files_final();
}

/// ND-80
#[tokio::test]
async fn download_discards_a_part_longer_than_its_file() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    write_file(&part_path(&r.weights(SHARD_1)), &seeded(6, 5000));
    // It counts as the file's size, no more.
    assert_eq!(r.status().bytes_done, 4096);
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(r.net.requests_for(&shard_url), [None]);
    r.assert_all_files_final();
}

/// ND-81
#[tokio::test]
async fn download_cancel_stands_against_a_pause_that_follows_it() {
    let mut r = rig();
    let shard_url = weights_url(SHARD_1);
    {
        let (dl, shard_url) = (r.dl.clone(), shard_url.clone());
        r.net.set_hook(Some(Arc::new(move |u: &str, index: usize| {
            if u == shard_url && index == 2 {
                let _ = dl.cancel(MODEL);
                let paused = dl.pause(MODEL).expect("pausing answers");
                assert_eq!(paused.state, DownloadState::NotDownloaded);
            }
        })));
    }
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::NotDownloaded);
    r.net.set_hook(None);
    r.restart();
    assert_eq!(r.status().state, DownloadState::NotDownloaded);
}

/// ND-82
#[tokio::test]
async fn download_cancel_after_a_failure_returns_to_not_downloaded() {
    let mut r = rig();
    r.net.set(&weights_url(SHARD_1), Serve::Status(503));
    assert_eq!(r.run().await.state, DownloadState::Failed);
    let asked = r.net.requests().len();
    let status = r.dl.cancel(MODEL).expect("cancelling answers");
    assert_eq!(status.state, DownloadState::NotDownloaded);
    assert_eq!(status.error, None);
    assert!(!status.retryable);
    // The bytes of the files before the failed one are kept and counted.
    assert!(status.bytes_done > 0 && status.bytes_done < r.fx.total);
    assert_eq!(r.net.requests().len(), asked);
    r.restart();
    let status = r.status();
    assert_eq!(status.state, DownloadState::NotDownloaded);
    assert_eq!(status.error, None);
}

/// ND-83
#[tokio::test]
async fn download_start_removes_the_last_runs_record_before_it_fetches() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    r.net.set(&shard_url, Serve::Status(500));
    assert_eq!(r.run().await.state, DownloadState::Failed);
    assert!(record_path(&r).exists());

    r.net
        .set(&shard_url, Serve::Body(r.fx.bodies[&shard_url].clone()));
    let gate = Arc::new(tokio::sync::Semaphore::new(0));
    *r.net.0.gate.lock().unwrap() = Some(gate.clone());
    r.dl.start(MODEL).expect("the download starts");
    // An engine killed now comes back as paused, not as the last failure.
    assert!(!record_path(&r).exists());
    let killed = restarted(&r).status(MODEL).unwrap();
    assert_eq!(killed.state, DownloadState::Paused);
    assert_eq!(killed.error, None);
    gate.add_permits(1_000);
    r.dl.wait_idle().await;
    assert_eq!(r.status().state, DownloadState::Complete);
}

/// ND-84
#[test]
fn download_plan_fetches_an_empty_file_whose_part_is_empty() {
    // "An empty `.part` -> download" holds for a file of no bytes too: an
    // empty `.part` is not a whole file waiting to be verified.
    let empty = manifest_file("empty.txt", b"");
    let on = FileOnDisk {
        part_size: Some(0),
        ..FileOnDisk::default()
    };
    assert_eq!(plan_file(&empty, on), FileAction::Download);
}

/// ND-85
#[tokio::test]
async fn download_paused_while_verifying_a_part_leaves_it_a_part() {
    let r = rig();
    // A whole `.part` whose bytes are wrong.
    write_file(&part_path(&r.weights(SHARD_1)), &seeded(99, 4096));
    {
        let dl = Arc::downgrade(&r.dl);
        r.dl.set_observer(Arc::new(move |s: &ModelDownloadStatus| {
            if s.state == DownloadState::Verifying
                && s.current_file.as_deref() == Some(SHARD_1)
                && let Some(dl) = dl.upgrade()
            {
                let _ = dl.pause(MODEL);
            }
        }));
    }
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Paused);
    assert!(
        !r.weights(SHARD_1).exists(),
        "an unverified file has its final name"
    );
    assert_eq!(file_len(&part_path(&r.weights(SHARD_1))), Some(4096));
    r.assert_no_half_renamed_file();
}

/// ND-86
#[tokio::test]
async fn native_download_saves_the_weights_folder_only_once_complete() {
    let r = rig();
    let (mgr, registry) = manager_over(&r);
    let before = registry.native_qwen4_checkpoint_dir();
    let during: Arc<Mutex<Vec<Option<String>>>> = Arc::default();
    {
        let (during, registry) = (during.clone(), registry.clone());
        r.net.set_hook(Some(Arc::new(move |_: &str, _: usize| {
            during
                .lock()
                .unwrap()
                .push(registry.native_qwen4_checkpoint_dir());
        })));
    }
    mgr.start_model_download(NativeModelKind::Qwen4)
        .expect("the Qwen4 download starts");
    r.dl.wait_idle().await;
    let during = during.lock().unwrap().clone();
    assert!(!during.is_empty());
    for seen in &during {
        assert_eq!(seen, &before, "saved before the download was complete");
    }
    assert_eq!(
        registry.native_qwen4_checkpoint_dir(),
        Some(r.root.join(WEIGHTS_FOLDER).display().to_string())
    );
}

/// ND-108
#[tokio::test]
async fn download_wrong_bytes_are_a_hash_mismatch_whatever_holds_the_final_name() {
    let r = rig();
    // A folder has the shard's name, and the shard arrives with wrong bytes.
    // The bytes are checked before anything is moved to that name.
    std::fs::create_dir_all(r.weights(SHARD_2)).unwrap();
    r.net
        .set(&weights_url(SHARD_2), Serve::Body(seeded(99, 3000)));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains(SHARD_2), "{error:?}");
    assert!(error.contains("SHA-256"), "{error:?}");
    assert!(status.retryable);
    assert!(!part_path(&r.weights(SHARD_2)).exists());
    assert!(r.weights(SHARD_2).is_dir());
}

/// ND-109
#[test]
fn download_status_of_an_unsafe_manifest_reads_nothing_from_disk() {
    let body = seeded(7, 600);
    let r = rig_with(Some(one_file_manifest(
        WEIGHTS_FOLDER,
        "../escape.bin",
        &body,
    )));
    // The file the path points at is there, whole, outside the weights folder.
    std::fs::create_dir_all(r.root.join(WEIGHTS_FOLDER)).unwrap();
    write_file(&r.root.join("escape.bin"), &body);
    let status = r.status();
    assert_eq!(status.state, DownloadState::NotDownloaded);
    assert_eq!(status.bytes_done, 0);
}

/// ND-110
#[tokio::test]
async fn download_started_twice_is_one_run_that_pause_stops() {
    let r = rig();
    let gate = Arc::new(tokio::sync::Semaphore::new(0));
    *r.net.0.gate.lock().unwrap() = Some(gate.clone());
    r.dl.start(MODEL).expect("the download starts");
    r.dl.start(MODEL).expect("a second start answers");
    let paused = r.dl.pause(MODEL).expect("pausing answers");
    assert_eq!(paused.state, DownloadState::Paused);
    gate.add_permits(1_000);
    r.dl.wait_idle().await;
    // The pause reached the run that was fetching: nothing went on behind it.
    let status = r.status();
    assert_eq!(status.state, DownloadState::Paused);
    assert!(status.bytes_done < r.fx.total);
    assert!(r.net.requests().len() <= 1, "{:?}", r.net.requests());
}

/// ND-111
#[tokio::test]
async fn download_insecure_redirect_message_leaves_out_the_query() {
    let mut r = rig();
    r.net.set(
        &weights_url(SHARD_1),
        Serve::Redirect(
            "http://cdn.synthetic.test/blob/1?X-Signature=synthetic-token#synthetic-fragment"
                .into(),
        ),
    );
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(
        error.contains("http://cdn.synthetic.test/blob/1"),
        "{error:?}"
    );
    assert!(!error.contains("synthetic-token"), "{error:?}");
    assert!(!error.contains("synthetic-fragment"), "{error:?}");
    // Nor does the record that carries it across a restart.
    let record = std::fs::read_to_string(record_path(&r)).unwrap();
    assert!(!record.contains("synthetic-token"), "{record}");
    r.restart();
    assert_eq!(r.status().error, Some(error));
}

// -------------------------------------------------- breaker: attack pass
//
// Inputs and sequences the plan did not list. The tests marked "defect"
// in the plan fail as committed; the others pin behaviour that held.

/// ND-87
#[tokio::test]
async fn download_wrong_range_offset_never_becomes_the_file() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    let body = r.fx.bodies[&shard_url].clone();
    write_file(&part_path(&r.weights(SHARD_1)), &body[..1536]);
    // 206, but from 512 bytes before the offset that was asked for.
    r.net.set(&shard_url, Serve::WrongOffset(body.clone(), 512));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains(SHARD_1), "{error:?}");
    assert!(error.contains("SHA-256"), "{error:?}");
    assert!(status.retryable);
    assert!(!r.weights(SHARD_1).exists());
    assert!(!part_path(&r.weights(SHARD_1)).exists());
    r.net.set(&shard_url, Serve::Body(body));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    r.assert_all_files_final();
}

/// ND-88
#[tokio::test]
async fn download_handles_an_empty_body_and_an_empty_file() {
    // Nothing arrives for a file that has bytes.
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    r.net.set(
        &shard_url,
        Serve::EndAfter(r.fx.bodies[&shard_url].clone(), 0),
    );
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains(SHARD_1), "{error:?}");
    assert!(error.contains("0 bytes of 4.0 kB"), "{error:?}");
    assert!(status.retryable);
    assert!(!r.weights(SHARD_1).exists());

    // A manifest file that is empty.
    let r = rig_with(Some(one_file_manifest(WEIGHTS_FOLDER, "empty.txt", b"")));
    r.net
        .set(&weights_url("empty.txt"), Serve::Body(Vec::new()));
    let before = r.status();
    assert_eq!(before.state, DownloadState::NotDownloaded);
    assert_eq!((before.bytes_done, before.bytes_total), (0, 0));
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(file_len(&r.weights("empty.txt")), Some(0));
    assert!(!part_path(&r.weights("empty.txt")).exists());
}

/// ND-89
#[tokio::test]
async fn download_survives_start_pause_and_cancel_in_quick_succession() {
    for round in 0..20 {
        let r = rig();
        let shard_url = weights_url(SHARD_1);
        let fired = Arc::new(AtomicBool::new(false));
        {
            let (dl, shard_url, fired) = (r.dl.clone(), shard_url.clone(), fired.clone());
            r.net.set_hook(Some(Arc::new(move |u: &str, index: usize| {
                if u != shard_url || index != 1 || fired.swap(true, Ordering::SeqCst) {
                    return;
                }
                assert_eq!(dl.pause(MODEL).unwrap().state, DownloadState::Paused);
                assert_eq!(dl.start(MODEL).unwrap().state, DownloadState::Downloading);
                assert_eq!(
                    dl.cancel(MODEL).unwrap().state,
                    DownloadState::NotDownloaded
                );
                assert_eq!(
                    dl.cancel(MODEL).unwrap().state,
                    DownloadState::NotDownloaded
                );
                assert_eq!(dl.start(MODEL).unwrap().state, DownloadState::Downloading);
                assert_eq!(dl.pause(MODEL).unwrap().state, DownloadState::Paused);
                assert_eq!(dl.pause(MODEL).unwrap().state, DownloadState::Paused);
                assert_eq!(dl.start(MODEL).unwrap().state, DownloadState::Downloading);
                assert_eq!(dl.start(MODEL).unwrap().state, DownloadState::Downloading);
            })));
        }
        let status = r.run().await;
        assert_eq!(
            status.state,
            DownloadState::Complete,
            "round {round}: {:?}",
            status.error
        );
        // The run that was stopped had one chunk in flight; the last start
        // continued from what it left, and no file was fetched twice.
        assert_eq!(
            r.net.requests_for(&shard_url),
            [None, Some(1024)],
            "round {round}"
        );
        for u in r.fx.bodies.keys().filter(|u| **u != shard_url) {
            assert_eq!(r.net.requests_for(u), [None], "round {round}: {u}");
        }
        assert_eq!(r.net.bytes_served(), r.fx.total, "round {round}");
        assert!(!record_path(&r).exists(), "round {round}");
        r.assert_all_files_final();
    }
}

/// ND-90
#[tokio::test]
async fn download_record_that_claims_more_than_the_files_show_is_not_believed() {
    for record in [
        r#"{"outcome":"complete"}"#.to_string(),
        r#"{"outcome":"verified","bytesDone":99999999}"#.to_string(),
        r#"{"outcome":"failed"}"#.to_string(),
        "[]".to_string(),
        "null".to_string(),
        "x".repeat(1 << 20),
    ] {
        // Nothing on disk: whatever the record says, nothing is downloaded.
        let r = rig();
        write_file(&record_path(&r), record.as_bytes());
        let status = r.status();
        assert_eq!(status.state, DownloadState::NotDownloaded, "{:.40}", record);
        assert_eq!(status.bytes_done, 0);
        assert_eq!(status.error, None);
        assert_eq!(r.dl.hashed_bytes(), 0);
    }

    // A record of a failure whose files are all there since: complete.
    let mut r = rig();
    assert_eq!(r.run().await.state, DownloadState::Complete);
    write_file(
        &record_path(&r),
        br#"{"outcome":"failed","error":"Couldn't download a synthetic file.","retryable":true}"#,
    );
    r.restart();
    let status = r.status();
    assert_eq!(status.state, DownloadState::Complete);
    assert_eq!(status.error, None);

    // A record of a pause whose files are gone: nothing is claimed.
    let mut r = rig();
    write_file(&record_path(&r), br#"{"outcome":"paused"}"#);
    r.restart();
    let status = r.status();
    assert_eq!(status.bytes_done, 0);
    assert_ne!(status.state, DownloadState::Complete);
    assert_ne!(status.state, DownloadState::Downloading);
}

/// ND-91
#[cfg(unix)]
#[tokio::test]
async fn download_into_a_read_only_models_folder_says_so() {
    use std::os::unix::fs::PermissionsExt;
    let r = rig();
    std::fs::set_permissions(&r.root, std::fs::Permissions::from_mode(0o555)).unwrap();
    let status = r.run().await;
    std::fs::set_permissions(&r.root, std::fs::Permissions::from_mode(0o755)).unwrap();
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains("config.json"), "{error:?}");
    assert!(error.contains("ermission denied"), "{error:?}");
    assert!(!status.retryable);
    assert_eq!(status.bytes_done, 0);
    assert!(regular_files_under(&r.root).is_empty());
}

/// ND-92
#[tokio::test]
async fn download_whose_folder_is_removed_part_way_fails_and_can_start_again() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    {
        let (shard_url, folder) = (shard_url.clone(), r.root.join(WEIGHTS_FOLDER));
        r.net.set_hook(Some(Arc::new(move |u: &str, index: usize| {
            if u == shard_url && index == 2 {
                std::fs::remove_dir_all(&folder).unwrap();
            }
        })));
    }
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains(SHARD_1), "{error:?}");
    assert!(!r.weights(SHARD_1).exists());

    r.net.set_hook(None);
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    r.assert_all_files_final();
}

/// ND-93
#[cfg(unix)]
#[tokio::test]
async fn download_replaces_a_symlink_under_a_final_name_and_leaves_its_target() {
    let r = rig();
    let outside = r.tmp.path().join("outside");
    let victim = outside.join("victim.bin");
    // The right size, other bytes.
    write_file(&victim, &seeded(77, 4096));
    std::fs::create_dir_all(r.root.join(WEIGHTS_FOLDER)).unwrap();
    std::os::unix::fs::symlink(&victim, r.weights(SHARD_1)).unwrap();
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(std::fs::read(&victim).unwrap(), seeded(77, 4096));
    assert!(
        !std::fs::symlink_metadata(r.weights(SHARD_1))
            .unwrap()
            .file_type()
            .is_symlink()
    );
    r.assert_all_files_final();
}

/// ND-94 (defect)
#[cfg(unix)]
#[tokio::test]
async fn download_does_not_write_through_a_part_symlink() {
    // A `.part` that is a link to a file outside the models folder.
    let r = rig();
    let outside = r.tmp.path().join("outside");
    let victim = outside.join("victim.bin");
    write_file(&victim, b"synthetic file outside the models folder");
    std::fs::create_dir_all(r.root.join(WEIGHTS_FOLDER)).unwrap();
    std::os::unix::fs::symlink(&victim, part_path(&r.weights(SHARD_1))).unwrap();
    let status = r.run().await;
    let after = std::fs::read(&victim).unwrap();
    assert!(
        after == b"synthetic file outside the models folder",
        "the download wrote through a .part symlink: a 40-byte file outside the models folder is now {} bytes (it ended {:?})",
        after.len(),
        status.state
    );

    // A `.part` that is a link to a name outside that doesn't exist yet.
    let r = rig();
    let outside = r.tmp.path().join("outside");
    std::fs::create_dir_all(&outside).unwrap();
    std::fs::create_dir_all(r.root.join(WEIGHTS_FOLDER)).unwrap();
    std::os::unix::fs::symlink(outside.join("new.bin"), part_path(&r.weights(SHARD_1))).unwrap();
    let status = r.run().await;
    assert!(
        regular_files_under(&outside).is_empty(),
        "the download created {:?} outside the models folder (it ended {:?})",
        regular_files_under(&outside),
        status.state
    );
}

/// ND-95 (defect)
#[cfg(unix)]
#[tokio::test]
async fn download_does_not_write_through_a_folder_symlink() {
    let r = rig();
    let outside = r.tmp.path().join("outside");
    std::fs::create_dir_all(&outside).unwrap();
    std::os::unix::fs::symlink(&outside, r.root.join(WEIGHTS_FOLDER)).unwrap();
    let status = r.run().await;
    assert!(
        regular_files_under(&outside).is_empty(),
        "the download wrote {} files outside the models folder through a folder symlink (it ended {:?})",
        regular_files_under(&outside).len(),
        status.state
    );
}

/// ND-96 (defect)
#[test]
fn download_manifest_refuses_two_files_with_one_destination() {
    let body = seeded(7, 64);
    let part = |folder: &str, paths: &[&str]| ManifestPart {
        role: "weights".into(),
        repo: REPO.into(),
        revision: REV.into(),
        folder: folder.into(),
        base_url: None,
        files: paths.iter().map(|p| manifest_file(p, &body)).collect(),
    };
    let cases: Vec<(&str, Vec<ManifestPart>)> = vec![
        ("the same path twice", vec![part("w", &["a.bin", "a.bin"])]),
        (
            "two paths that differ only by case",
            vec![part("w", &["Config.json", "config.json"])],
        ),
        (
            "a file named as another file's .part",
            vec![part("w", &["a.bin", "a.bin.part"])],
        ),
        (
            "a file and a folder with one name",
            vec![part("w", &["a", "a/b.bin"])],
        ),
        (
            "two parts writing one file",
            vec![part("w", &["a.bin"]), part("w", &["a.bin"])],
        ),
        (
            "two folders that differ only by case",
            vec![part("Weights", &["a.bin"]), part("weights", &["a.bin"])],
        ),
        (
            "a folder named as the restart record",
            vec![part("qwen4.download.json", &["a.bin"])],
        ),
    ];
    let accepted: Vec<&str> = cases
        .into_iter()
        .filter(|(_, parts)| {
            validate_manifest(&ModelManifest {
                model: MODEL.into(),
                parts: parts.clone(),
            })
            .is_ok()
        })
        .map(|(what, _)| what)
        .collect();
    assert!(
        accepted.is_empty(),
        "validate_manifest accepted a manifest with {accepted:?}"
    );
}

/// ND-97 (defect)
#[test]
fn download_manifest_refuses_names_no_file_can_have() {
    let body = seeded(7, 64);
    let mut accepted = Vec::new();
    for (what, model, path) in [
        ("a file path ending in a slash", MODEL, "tokenizer/"),
        ("a file path with a NUL", MODEL, "a\0b.bin"),
        ("a model name with a NUL", "qwen4\0x", "a.bin"),
    ] {
        let mut manifest = one_file_manifest(WEIGHTS_FOLDER, path, &body);
        manifest.model = model.into();
        if validate_manifest(&manifest).is_ok() {
            accepted.push(what);
        }
    }
    assert!(
        accepted.is_empty(),
        "validate_manifest accepted a manifest with {accepted:?}"
    );
}

/// ND-98 (defect)
#[tokio::test]
async fn download_insecure_redirect_message_leaves_out_credentials() {
    let r = rig();
    r.net.set(
        &weights_url(SHARD_1),
        Serve::Redirect(
            "http://synthetic-user:synthetic-pass@cdn.synthetic.test/blob/1?sig=synthetic-token#f"
                .into(),
        ),
    );
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains("cdn.synthetic.test"), "{error:?}");
    assert!(
        !error.contains("synthetic-pass"),
        "the message shows the redirect's password: {error:?}"
    );
    // Nor is it written to the restart record.
    let record = std::fs::read_to_string(record_path(&r)).unwrap();
    assert!(!record.contains("synthetic-pass"), "{record}");
}

/// ND-99 (defect)
#[tokio::test]
async fn download_restarted_over_a_cancel_that_is_still_stopping_leaves_no_record() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    let fired = Arc::new(AtomicBool::new(false));
    // What an engine killed during the second run would come back as.
    let killed: Arc<Mutex<Option<(bool, DownloadState)>>> = Arc::default();
    {
        let (dl, shard_url, fired, killed) = (
            r.dl.clone(),
            shard_url.clone(),
            fired.clone(),
            killed.clone(),
        );
        let (root, manifest, net, disk) = (
            r.root.clone(),
            r.fx.manifest.clone(),
            r.net.clone(),
            r.disk.clone(),
        );
        r.net.set_hook(Some(Arc::new(move |u: &str, index: usize| {
            if u == shard_url && index == 2 && !fired.swap(true, Ordering::SeqCst) {
                // Cancel, and download again before the cancel has stopped.
                let _ = dl.cancel(MODEL);
                let _ = dl.start(MODEL);
            }
            if u == weights_url(SHARD_2) && index == 0 {
                let record = root.join(format!("{MODEL}.download.json")).exists();
                let fresh = ModelDownloader::new(
                    root.clone(),
                    vec![manifest.clone()],
                    Arc::new(net.clone()),
                    disk.clone(),
                );
                *killed.lock().unwrap() = Some((record, fresh.status(MODEL).unwrap().state));
            }
        })));
    }
    let status = r.run().await;
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    let seen = *killed.lock().unwrap();
    let (record, state) = seen.expect("the second run fetched the second shard");
    assert!(
        !record,
        "the run that was cancelled left its record behind while the next run was downloading"
    );
    assert_eq!(
        state,
        DownloadState::Paused,
        "an engine killed during the second run comes back as the cancelled first one"
    );
}

/// ND-100 (defect)
#[tokio::test]
async fn download_stops_when_free_space_falls_under_the_margin_part_way() {
    let r = rig();
    let shard_url = weights_url(SHARD_1);
    {
        let (shard_url, disk) = (shard_url.clone(), r.disk.clone());
        r.net.set_hook(Some(Arc::new(move |u: &str, index: usize| {
            if u == shard_url && index == 0 {
                // Something else fills the disk while the first shard arrives.
                disk.0.store(1_000_000_000, Ordering::SeqCst);
            }
        })));
    }
    let status = r.run().await;
    assert_eq!(
        status.state,
        DownloadState::Failed,
        "the download went on with 1.0 GB free, under its 2 GB margin"
    );
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains("Not enough disk space"), "{error:?}");
    assert!(error.contains("1.0 GB"), "{error:?}");
    assert!(!status.retryable);
    assert!(
        r.net.requests_for(&weights_url(SHARD_2)).is_empty(),
        "the next file was requested with the disk under the margin"
    );
    r.assert_no_half_renamed_file();
}

// ------------------------------------------- implementer: the fix pass
//
// The breaker's defects, where the parallel downloader and a part's
// `baseUrl` reach past the tests above.

/// Lets the downloader's tasks run until `n` requests have been made.
async fn until_requested(r: &Rig, n: usize) {
    for _ in 0..100_000 {
        if r.net.requests().len() >= n {
            return;
        }
        tokio::task::yield_now().await;
    }
    panic!(
        "only {} of {n} requests were made: {:?}",
        r.net.requests().len(),
        r.net.requests()
    );
}

/// The fixture with its weights served from `base` instead.
fn rig_with_weights_base(base: &str) -> Rig {
    let mut manifest = fixture().manifest;
    manifest.parts[0].base_url = Some(base.into());
    let r = rig_with(Some(manifest.clone()));
    for file in &manifest.parts[0].files {
        let body = r.fx.bodies[&weights_url(&file.path)].clone();
        r.net
            .set(&format!("{base}{}", file.path), Serve::Body(body));
    }
    r
}

/// ND-119
#[cfg(unix)]
#[tokio::test]
async fn download_does_not_write_through_part_symlinks_of_files_fetched_together() {
    let r = rig();
    let outside = r.tmp.path().join("outside");
    let victim = outside.join("victim.bin");
    write_file(&victim, b"synthetic file outside the models folder");
    std::fs::create_dir_all(r.root.join(WEIGHTS_FOLDER)).unwrap();
    // Two of the four files fetched at once: one `.part` links to a file
    // outside, one to a name outside that doesn't exist.
    std::os::unix::fs::symlink(&victim, part_path(&r.weights(SHARD_2))).unwrap();
    std::os::unix::fs::symlink(
        outside.join("new.bin"),
        part_path(&r.weights("tokenizer.json")),
    )
    .unwrap();
    let gate = Arc::new(tokio::sync::Semaphore::new(0));
    *r.net.0.gate.lock().unwrap() = Some(gate.clone());
    r.dl.start(MODEL).unwrap();
    // All four weights files are asked for before any answer arrives.
    until_requested(&r, DEFAULT_MAX_CONCURRENT_FILES).await;
    let asked: Vec<String> = r.net.requests().into_iter().map(|(u, _)| u).collect();
    for path in ["config.json", "tokenizer.json", SHARD_1, SHARD_2] {
        assert!(asked.contains(&weights_url(path)), "{asked:?}");
    }
    gate.add_permits(1_000);
    r.dl.wait_idle().await;
    let status = r.status();
    assert_eq!(status.state, DownloadState::Complete, "{:?}", status.error);
    assert_eq!(
        std::fs::read(&victim).unwrap(),
        b"synthetic file outside the models folder"
    );
    assert_eq!(regular_files_under(&outside), vec![victim.clone()]);
    r.assert_all_files_final();
    for path in [SHARD_2, "tokenizer.json"] {
        assert!(std::fs::symlink_metadata(part_path(&r.weights(path))).is_err());
    }
}

/// ND-120
#[tokio::test]
async fn download_stops_every_file_in_flight_when_free_space_falls_under_the_margin() {
    let r = rig();
    let gate = Arc::new(tokio::sync::Semaphore::new(0));
    *r.net.0.gate.lock().unwrap() = Some(gate.clone());
    r.dl.start(MODEL).unwrap();
    until_requested(&r, DEFAULT_MAX_CONCURRENT_FILES).await;
    // Four files are in flight; the disk fills before any byte arrives.
    r.disk.0.store(1_000_000_000, Ordering::SeqCst);
    gate.add_permits(1_000);
    r.dl.wait_idle().await;
    let status = r.status();
    assert_eq!(status.state, DownloadState::Failed);
    let error = status.error.clone().expect("a failed download says why");
    assert!(error.contains("Not enough disk space"), "{error:?}");
    assert!(error.contains("1.0 GB"), "{error:?}");
    assert!(!status.retryable);
    // None of the four was finished, nothing was written, and no other
    // file was begun.
    for path in ["config.json", "tokenizer.json", SHARD_1, SHARD_2] {
        assert!(!r.weights(path).exists(), "{path} was finished");
        assert_eq!(file_len(&part_path(&r.weights(path))).unwrap_or(0), 0);
    }
    assert_eq!(r.net.requests().len(), DEFAULT_MAX_CONCURRENT_FILES);
    assert!(r.net.requests_for(&draft_url("config.json")).is_empty());
    assert!(
        r.net
            .requests_for(&draft_url("model.safetensors"))
            .is_empty()
    );
}

/// ND-121
#[test]
fn download_manifest_refuses_credentials_in_a_base_url_without_repeating_them() {
    let body = seeded(7, 64);
    for base in [
        "https://synthetic-user:synthetic-pass@cdn.synthetic.test/w/",
        "https://synthetic-pass@cdn.synthetic.test/w/",
        "https://:synthetic-pass@cdn.synthetic.test/w/",
    ] {
        let mut manifest = one_file_manifest(WEIGHTS_FOLDER, "a.bin", &body);
        manifest.parts[0].base_url = Some(base.into());
        let err = validate_manifest(&manifest).expect_err(base);
        assert!(err.contains("cdn.synthetic.test"), "{err:?}");
        assert!(!err.contains("synthetic-pass"), "{err:?}");
    }
}

/// ND-122
#[tokio::test]
async fn download_from_a_base_url_refuses_a_redirect_away_from_https_and_hides_its_password() {
    let base = "https://cdn.synthetic.test/qwen4/files/weights/";
    for location in [
        "http://synthetic-user:synthetic-pass@other.synthetic.test/blob?sig=synthetic-token",
        "ftp://synthetic-user:synthetic-pass@other.synthetic.test/blob",
        "file:///synthetic/elsewhere.bin",
    ] {
        let r = rig_with_weights_base(base);
        r.net.set(
            &format!("{base}{SHARD_1}"),
            Serve::Redirect(location.into()),
        );
        let status = r.run().await;
        assert_eq!(status.state, DownloadState::Failed, "{location}");
        assert!(!status.retryable);
        let error = status.error.clone().expect("a failed download says why");
        assert!(error.contains(SHARD_1), "{error:?}");
        assert!(error.contains("HTTPS"), "{error:?}");
        for secret in ["synthetic-pass", "synthetic-user", "synthetic-token"] {
            assert!(!error.contains(secret), "{error:?}");
            let record = std::fs::read_to_string(record_path(&r)).unwrap();
            assert!(!record.contains(secret), "{record}");
        }
        // The weights came from the base, never from the default address,
        // and the address redirected to was never asked.
        assert!(r.net.requests_for(&weights_url(SHARD_1)).is_empty());
        assert!(r.net.requests_for(location).is_empty());
        assert!(!r.weights(SHARD_1).exists());
    }
}

/// ND-123
#[tokio::test]
async fn download_asks_for_free_space_where_each_part_is_written() {
    struct Recording(Mutex<Vec<PathBuf>>);
    impl DiskProbe for Recording {
        fn free_bytes(&self, path: &Path) -> Result<u64, String> {
            self.0.lock().unwrap().push(path.to_path_buf());
            Ok(500_000_000_000)
        }
    }
    let r = rig();
    let probe = Arc::new(Recording(Mutex::new(Vec::new())));
    let dl = Arc::new(ModelDownloader::new(
        r.root.clone(),
        vec![r.fx.manifest.clone()],
        Arc::new(r.net.clone()),
        probe.clone(),
    ));
    dl.start(MODEL).unwrap();
    dl.wait_idle().await;
    assert_eq!(dl.status(MODEL).unwrap().state, DownloadState::Complete);
    let asked = probe.0.lock().unwrap().clone();
    let weights = r.root.join(WEIGHTS_FOLDER);
    let draft = r.root.join(DRAFT_FOLDER);
    assert!(asked.contains(&weights), "{asked:?}");
    assert!(asked.contains(&draft), "{asked:?}");
    assert!(
        asked.iter().all(|p| *p == weights || *p == draft),
        "{asked:?}"
    );
}

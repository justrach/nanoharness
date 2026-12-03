//! Managed on-device Parakeet dictation: model status, resumable download +
//! SHA-256 verification, staged audio chunking, and warm `harness-nano
//! --parakeet-worker` transcription.
//!
//! Test-author phase: public wire types, pure helper signatures, failing unit
//! tests, and minimal compiling stubs that return `unimplemented` / stub
//! defaults.

use std::path::{Path, PathBuf};
use std::sync::Mutex;

use serde::{Deserialize, Serialize};

pub const MODEL_ID: &str = "parakeet-unified-en-0.6b";
pub const MODEL_TITLE: &str = "NVIDIA Parakeet Unified English 0.6B";
pub const MODEL_FILE_NAME: &str = "parakeet-unified-en-0.6b-Q8_0.gguf";
pub const MODEL_URL: &str = "https://huggingface.co/handy-computer/parakeet-unified-en-0.6b-gguf/resolve/7e948f21b7bdbac698d3318db9d350f1096f3b6c/parakeet-unified-en-0.6b-Q8_0.gguf";
pub const MODEL_SHA256: &str = "4b50b6dd862bf6e346929aaf4f5eaacec003bfa3f56462d6c874b41ef2f38795";
pub const MODEL_BYTES: u64 = 731_357_568;
pub const CONVERTED_BYTES: u64 = 765_278_974;
pub const ENGINE_TAG: &str = "nanoattention-0.3.5";

pub const SAMPLE_RATE: u32 = 16_000;
pub const MIN_TAKE_SAMPLES: usize = 3_200;
pub const MAX_TAKE_SAMPLES: usize = 1_920_000;
pub const MAX_AUDIO_BYTES: usize = 3_840_000;
pub const MAX_CHUNK_BYTES: usize = 480_000;
pub const MAX_STAGED_TAKES: usize = 4;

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
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "camelCase")]
pub struct TargetDeviceParams {
    #[serde(default)]
    pub target_device_id: Option<String>,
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

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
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

/// Parses a `verified` marker file.
/// Stub: returns `None` until implemented.
pub fn parse_marker(_text: &str) -> Option<Marker> {
    None
}

/// Checks whether a parsed marker vouches for `sha256`, `engine_tag`, and
/// the current file sizes.
/// Stub: returns `false` until implemented.
pub fn marker_matches(
    _marker: Option<&Marker>,
    _sha256: &str,
    _engine_tag: &str,
    _weights_bytes: Option<u64>,
    _config_bytes: Option<u64>,
) -> bool {
    false
}

/// Pure resolver for the headless `harness-nano` worker binary:
/// `HARNESS_PARAKEET_BINARY` > sibling `harness-nano` > `data_dir/bin/harness-nano`
/// > `HARNESS_NANO_BINARY` (never generic `PATH`).
/// Stub: returns `None` until implemented.
pub fn resolve_worker_binary_with(
    _parakeet_env: Option<&Path>,
    _exe_dir: Option<&Path>,
    _data_dir: &Path,
    _nano_env: Option<&Path>,
) -> Option<PathBuf> {
    None
}

pub fn resolve_worker_binary(_data_dir: &Path) -> Option<PathBuf> {
    None
}

/// Validates a staged `takeId` (rejects empty, path traversal, slashes, null bytes).
/// Stub: returns `Ok(())` until implemented.
pub fn validate_take_id(_take_id: &str) -> Result<(), String> {
    Ok(())
}

/// Validates audio format (`pcm_s16le`), sample rate (`16000`), even byte length,
/// max duration (`3_840_000` bytes), and single-shot size limit (`480_000` bytes).
/// Stub: returns `Ok(())` until implemented.
pub fn validate_audio_params(
    _format: Option<&str>,
    _sample_rate: Option<u32>,
    _bytes_len: usize,
    _is_single_shot: bool,
) -> Result<(), String> {
    Ok(())
}

#[derive(Debug)]
struct InnerConfig {
    platform_supported: bool,
    catalog: DictationCatalog,
    worker_override: Option<PathBuf>,
    free_space_override: Option<u64>,
}

pub struct DictationManager {
    #[allow(dead_code)]
    data_dir: PathBuf,
    config: Mutex<InnerConfig>,
}

impl DictationManager {
    pub fn new(data_dir: PathBuf) -> Self {
        Self {
            data_dir,
            config: Mutex::new(InnerConfig {
                platform_supported: cfg!(all(target_os = "macos", target_arch = "aarch64")),
                catalog: DictationCatalog::default(),
                worker_override: None,
                free_space_override: None,
            }),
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

    pub async fn status(&self) -> Result<DictationStatus, String> {
        Err("unimplemented".into())
    }

    pub async fn start_download(&self) -> Result<DictationStatus, String> {
        self.start_download_with_env(|key| std::env::var(key).ok())
            .await
    }

    pub async fn start_download_with_env(
        &self,
        _get_env: impl Fn(&str) -> Option<String>,
    ) -> Result<DictationStatus, String> {
        Err("unimplemented".into())
    }

    pub async fn cancel_download(&self) -> Result<DictationStatus, String> {
        Err("unimplemented".into())
    }

    pub async fn remove_model(&self) -> Result<DictationStatus, String> {
        Err("unimplemented".into())
    }

    pub async fn stage_chunk(
        &self,
        _params: StageAudioChunkParams,
    ) -> Result<StageChunkReply, String> {
        Err("unimplemented".into())
    }

    pub async fn transcribe(
        &self,
        _params: TranscribeAudioParams,
    ) -> Result<TranscribeAudioReply, String> {
        Err("unimplemented".into())
    }

    pub fn shutdown(&self) {}
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::Engine as _;
    use sha2::Digest as _;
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
        let sibling = exe_dir.join("harness-nano");
        let managed = data_dir.join("bin/harness-nano");
        let nano_override = tmp.path().join("override/harness-nano");
        let path_dir = tmp.path().join("generic-path");
        let path_bin = path_dir.join("harness-nano");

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

        // 6. Non-executable file is ignored.
        let non_exec = tmp.path().join("non-exec");
        std::fs::write(&non_exec, "not executable").unwrap();
        assert_eq!(
            resolve_worker_binary_with(Some(&non_exec), None, &data_dir, None),
            None
        );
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
                target_device_id: None,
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
                target_device_id: None,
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
                target_device_id: None,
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
                target_device_id: None,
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
}

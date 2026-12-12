//! Integration tests exercising all 6 Parakeet dictation ControlRpc methods
//! end-to-end through `EngineCore::rpc_service()` and `is_forwardable`.

use std::ffi::OsString;
use std::path::Path;
use std::sync::{Arc, Mutex as StdMutex};

use base64::Engine as _;
use harness_engine::dictation::{
    COHERE_2B_ENGINE_TAG, COHERE_2B_MODEL_ID, COHERE_2B_MODEL_TITLE, COHERE_ENGINE_TAG,
    COHERE_FILE_NAME, COHERE_MODEL_ID, COHERE_MODEL_TITLE, CatalogFormat, DictationCatalog,
    ENGINE_TAG, MAX_AUDIO_BYTES, MAX_CHUNK_BYTES,
};
use harness_engine::{EngineCore, HarnessRegistry, is_forwardable};
use harness_proto::HarnessId;
use harness_rpc::methods;
use serde_json::json;
use sha2::Digest as _;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::Mutex as AsyncMutex;

static ENV_LOCK: AsyncMutex<()> = AsyncMutex::const_new(());

struct EnvGuard(Vec<(&'static str, Option<OsString>)>);

impl EnvGuard {
    fn set(pairs: &[(&'static str, Option<&str>)]) -> Self {
        let mut prev = Vec::with_capacity(pairs.len());
        for &(k, v) in pairs {
            prev.push((k, std::env::var_os(k)));
            unsafe {
                match v {
                    Some(val) => std::env::set_var(k, val),
                    None => std::env::remove_var(k),
                }
            }
        }
        Self(prev)
    }
}

impl Drop for EnvGuard {
    fn drop(&mut self) {
        for (k, old) in self.0.drain(..).rev() {
            unsafe {
                match old {
                    Some(val) => std::env::set_var(k, val),
                    None => std::env::remove_var(k),
                }
            }
        }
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

fn make_executable(path: &Path, body: &str) {
    std::fs::write(path, body).unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut perms = std::fs::metadata(path).unwrap().permissions();
        perms.set_mode(0o755);
        std::fs::set_permissions(path, perms).unwrap();
    }
}

#[test]
fn all_six_dictation_rpc_methods_are_forwardable() {
    for method in [
        methods::GET_DICTATION_STATUS,
        methods::DOWNLOAD_DICTATION_MODEL,
        methods::CANCEL_DICTATION_DOWNLOAD,
        methods::REMOVE_DICTATION_MODEL,
        methods::STAGE_AUDIO_CHUNK,
        methods::TRANSCRIBE_AUDIO,
    ] {
        assert!(is_forwardable(method), "{method} must be forwardable");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn dictation_rpc_lifecycle_download_stage_transcribe_cancel_remove() {
    let _guard = ENV_LOCK.lock().await;
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir_all(&data).unwrap();

    let synthetic_bytes: Vec<u8> = (0..8192).map(|i| ((i * 97 + 13) % 251) as u8).collect();
    let synthetic_sha = sha256_hex(&synthetic_bytes);

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let pause_gate = Arc::new(StdMutex::new(false));
    let pause_gate_srv = pause_gate.clone();
    let body_srv = synthetic_bytes.clone();
    let server = tokio::spawn(async move {
        loop {
            let Ok((mut stream, _)) = listener.accept().await else {
                break;
            };
            let body = body_srv.clone();
            let gate = pause_gate_srv.clone();
            tokio::spawn(async move {
                let mut buf = [0u8; 4096];
                let _ = stream.read(&mut buf).await;
                if *gate.lock().unwrap() {
                    // Hold connection open briefly while client tests CancelDictationDownload.
                    let _ = stream
                        .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 8192\r\n\r\n")
                        .await;
                    let _ = stream.write_all(&body[..1024]).await;
                    let _ = stream.flush().await;
                    tokio::time::sleep(std::time::Duration::from_secs(5)).await;
                    return;
                }
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = stream.write_all(header.as_bytes()).await;
                let _ = stream.write_all(&body).await;
            });
        }
    });

    let worker_bin = dir.path().join("parakeet-rpc-worker.py");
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
    elif op == "transcribe":
        print(json.dumps({"id": req["id"], "ok": True, "text": "rpc transcript", "verdict": "speech"}), flush=True)
"#,
    );

    let _env = EnvGuard::set(&[
        (
            "HARNESS_PARAKEET_BINARY",
            Some(worker_bin.to_str().unwrap()),
        ),
        ("DO_NOT_TRACK", None),
        ("HARNESS_OFFLINE", None),
    ]);

    let registry = Arc::new(HarnessRegistry::new());
    let core = EngineCore::assemble(&data, registry, HarnessId::Mock, None).unwrap();
    core.dictation.configure_test_overrides(
        true,
        DictationCatalog {
            model_id: "rpc-parakeet".into(),
            title: "RPC Parakeet".into(),
            file_name: "rpc-parakeet.gguf".into(),
            url: format!("http://127.0.0.1:{port}/rpc.gguf"),
            sha256: synthetic_sha,
            bytes: synthetic_bytes.len() as u64,
            converted_bytes: synthetic_bytes.len() as u64 + 64,
            engine_tag: ENGINE_TAG.into(),
            ..Default::default()
        },
        None,
        Some(1 << 40),
    );
    let client = harness_rpc::memory_client(core.rpc_service());

    // 1. Initial status: not installed, worker available.
    let st = client
        .call(methods::GET_DICTATION_STATUS, json!({}))
        .await
        .unwrap();
    assert_eq!(st["platformSupported"], true);
    assert_eq!(st["workerAvailable"], true);
    assert_eq!(st["installed"], false);
    assert_eq!(st["phase"], "idle");

    // 2. Transcribe before download refuses cleanly.
    let pcm = base64::engine::general_purpose::STANDARD.encode(vec![1u8; 6400]);
    let missing_err = client
        .call(
            methods::TRANSCRIBE_AUDIO,
            json!({
                "audioBase64": pcm,
                "format": "pcm_s16le",
                "sampleRate": 16000
            }),
        )
        .await
        .unwrap_err();
    assert!(
        missing_err
            .to_string()
            .contains("Dictation model is not downloaded on this Mac"),
        "{missing_err}"
    );

    // 3. Download + Cancel returns paused.
    *pause_gate.lock().unwrap() = true;
    let dl_start = client
        .call(methods::DOWNLOAD_DICTATION_MODEL, json!({}))
        .await
        .unwrap();
    assert_eq!(dl_start["phase"], "downloading");

    let cancelled = client
        .call(methods::CANCEL_DICTATION_DOWNLOAD, json!({}))
        .await
        .unwrap();
    assert_eq!(cancelled["phase"], "paused");

    // 4. Resume download to completion.
    *pause_gate.lock().unwrap() = false;
    let _ = client
        .call(methods::DOWNLOAD_DICTATION_MODEL, json!({}))
        .await
        .unwrap();

    let installed = tokio::time::timeout(std::time::Duration::from_secs(10), async {
        loop {
            let st = client
                .call(methods::GET_DICTATION_STATUS, json!({}))
                .await
                .unwrap();
            if st["installed"] == true {
                return st;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .expect("RPC download completes");
    assert_eq!(installed["phase"], "installed");

    // 5. Single-shot TranscribeAudio via RPC.
    let single = client
        .call(
            methods::TRANSCRIBE_AUDIO,
            json!({
                "audioBase64": pcm,
                "format": "pcm_s16le",
                "sampleRate": 16000
            }),
        )
        .await
        .unwrap();
    assert_eq!(single["text"], "rpc transcript");
    assert_eq!(single["verdict"], "speech");

    // 6. Staged chunked TranscribeAudio via RPC.
    let big_chunk = base64::engine::general_purpose::STANDARD.encode(vec![2u8; 300_000]);
    let c0 = client
        .call(
            methods::STAGE_AUDIO_CHUNK,
            json!({
                "takeId": "rpc-take-1",
                "seq": 0,
                "audioBase64": big_chunk
            }),
        )
        .await
        .unwrap();
    assert_eq!(c0["stagedBytes"], 300_000);
    let c1 = client
        .call(
            methods::STAGE_AUDIO_CHUNK,
            json!({
                "takeId": "rpc-take-1",
                "seq": 1,
                "audioBase64": big_chunk
            }),
        )
        .await
        .unwrap();
    assert_eq!(c1["stagedBytes"], 600_000);

    let staged = client
        .call(
            methods::TRANSCRIBE_AUDIO,
            json!({
                "takeId": "rpc-take-1",
                "format": "pcm_s16le",
                "sampleRate": 16000
            }),
        )
        .await
        .unwrap();
    assert_eq!(staged["text"], "rpc transcript");

    // 7. RemoveDictationModel cleans up.
    let removed = client
        .call(methods::REMOVE_DICTATION_MODEL, json!({}))
        .await
        .unwrap();
    assert_eq!(removed["installed"], false);
    assert_eq!(removed["phase"], "idle");

    core.shutdown().await;
    server.abort();
}

#[tokio::test(flavor = "multi_thread")]
async fn dictation_rpc_refuses_killswitch_and_invalid_audio_inputs() {
    let _guard = ENV_LOCK.lock().await;
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir_all(&data).unwrap();

    let registry = Arc::new(HarnessRegistry::new());
    let core = EngineCore::assemble(&data, registry, HarnessId::Mock, None).unwrap();
    core.dictation
        .configure_test_overrides(true, DictationCatalog::default(), None, Some(1 << 40));
    let client = harness_rpc::memory_client(core.rpc_service());

    {
        let _env = EnvGuard::set(&[("HARNESS_OFFLINE", Some("1"))]);
        let err = client
            .call(methods::DOWNLOAD_DICTATION_MODEL, json!({}))
            .await
            .unwrap_err();
        assert!(err.to_string().contains("HARNESS_OFFLINE"), "{err}");
    }

    let oversized =
        base64::engine::general_purpose::STANDARD.encode(vec![0u8; MAX_CHUNK_BYTES + 2]);
    assert!(
        client
            .call(
                methods::TRANSCRIBE_AUDIO,
                json!({
                    "audioBase64": oversized,
                    "format": "pcm_s16le",
                    "sampleRate": 16000
                })
            )
            .await
            .is_err()
    );

    assert!(
        client
            .call(
                methods::TRANSCRIBE_AUDIO,
                json!({
                    "audioBase64": base64::engine::general_purpose::STANDARD.encode(vec![0u8; 3200]),
                    "format": "mp3",
                    "sampleRate": 16000
                })
            )
            .await
            .is_err()
    );

    assert!(
        client
            .call(
                methods::STAGE_AUDIO_CHUNK,
                json!({
                    "takeId": "../escape",
                    "seq": 0,
                    "audioBase64": base64::engine::general_purpose::STANDARD.encode(vec![0u8; 3200])
                })
            )
            .await
            .is_err()
    );

    let way_too_big =
        base64::engine::general_purpose::STANDARD.encode(vec![0u8; MAX_AUDIO_BYTES + 2]);
    assert!(
        client
            .call(
                methods::STAGE_AUDIO_CHUNK,
                json!({
                    "takeId": "take-too-big",
                    "seq": 0,
                    "audioBase64": way_too_big
                })
            )
            .await
            .is_err()
    );

    // 65-character takeId rejected over RPC.
    assert!(
        client
            .call(
                methods::STAGE_AUDIO_CHUNK,
                json!({
                    "takeId": "x".repeat(65),
                    "seq": 0,
                    "audioBase64": base64::engine::general_purpose::STANDARD.encode(vec![0u8; 3200])
                })
            )
            .await
            .is_err()
    );

    // Both takeId and audioBase64 supplied or neither supplied rejected over RPC.
    assert!(
        client
            .call(
                methods::TRANSCRIBE_AUDIO,
                json!({
                    "takeId": "x",
                    "audioBase64": base64::engine::general_purpose::STANDARD.encode(vec![0u8; 3200]),
                    "format": "pcm_s16le",
                    "sampleRate": 16000
                })
            )
            .await
            .is_err()
    );
    assert!(
        client
            .call(
                methods::TRANSCRIBE_AUDIO,
                json!({
                    "format": "pcm_s16le",
                    "sampleRate": 16000
                })
            )
            .await
            .is_err()
    );

    core.shutdown().await;
}

async fn run_cohere_rpc_lifecycle(
    model_id: &str,
    title: &str,
    engine_tag: &str,
    is_2b: bool,
) {
    let _guard = ENV_LOCK.lock().await;
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir_all(&data).unwrap();

    let weights = b"cohere-q8-weights".to_vec();
    let config = br#"{"model_type":"cohere_asr_v2"}"#.to_vec();
    let license = b"Apache License 2.0".to_vec();
    let notice = b"Cohere NOTICE".to_vec();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let w_srv = weights.clone();
    let c_srv = config.clone();
    let l_srv = license.clone();
    let n_srv = notice.clone();
    let server = tokio::spawn(async move {
        loop {
            let Ok((mut stream, _)) = listener.accept().await else {
                break;
            };
            let w_srv = w_srv.clone();
            let c_srv = c_srv.clone();
            let l_srv = l_srv.clone();
            let n_srv = n_srv.clone();
            tokio::spawn(async move {
                let mut buf = [0u8; 4096];
                let n = stream.read(&mut buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("/");
                let body = match path {
                    "/model.safetensors" => Some(w_srv),
                    "/config.json" => Some(c_srv),
                    "/LICENSE" => Some(l_srv),
                    "/NOTICE" => Some(n_srv),
                    _ => None,
                };
                if let Some(body) = body {
                    let header = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        body.len()
                    );
                    let _ = stream.write_all(header.as_bytes()).await;
                    let _ = stream.write_all(&body).await;
                } else {
                    let _ = stream
                        .write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                        .await;
                }
            });
        }
    });

    let worker_bin = dir.path().join("cohere-rpc-worker.py");
    make_executable(
        &worker_bin,
        r#"#!/usr/bin/env python3
import json, sys
for line in sys.stdin:
    req = json.loads(line)
    op = req.get("op")
    if op == "ping" or op == "unload":
        print(json.dumps({"id": req["id"], "ok": True}), flush=True)
    elif op == "transcribe":
        print(json.dumps({"id": req["id"], "ok": True, "text": "rpc cohere transcript", "verdict": "speech"}), flush=True)
"#,
    );

    let _env = EnvGuard::set(&[
        ("HARNESS_PARAKEET_BINARY", Some(worker_bin.to_str().unwrap())),
        ("DO_NOT_TRACK", None),
        ("HARNESS_OFFLINE", None),
    ]);

    let registry = Arc::new(HarnessRegistry::new());
    let core = EngineCore::assemble(&data, registry, HarnessId::Mock, None).unwrap();
    core.dictation
        .configure_test_overrides(true, DictationCatalog::default(), None, Some(1 << 40));
    let catalog = DictationCatalog {
        model_id: model_id.into(),
        title: title.into(),
        file_name: COHERE_FILE_NAME.into(),
        url: format!("http://127.0.0.1:{port}/model.safetensors"),
        sha256: sha256_hex(&weights),
        bytes: weights.len() as u64,
        converted_bytes: (weights.len() + config.len() + license.len() + notice.len()) as u64,
        engine_tag: engine_tag.into(),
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
    if is_2b {
        core.dictation.set_cohere_2b_catalog_for_test(catalog);
    } else {
        core.dictation.set_cohere_catalog_for_test(catalog);
    }
    let client = harness_rpc::memory_client(core.rpc_service());

    let st = client
        .call(methods::GET_DICTATION_STATUS, json!({ "modelId": model_id }))
        .await
        .unwrap();
    assert_eq!(st["modelId"], model_id);
    assert_eq!(st["installed"], false);

    let _ = client
        .call(
            methods::DOWNLOAD_DICTATION_MODEL,
            json!({ "modelId": model_id }),
        )
        .await
        .unwrap();
    let installed = tokio::time::timeout(std::time::Duration::from_secs(10), async {
        loop {
            let s = client
                .call(methods::GET_DICTATION_STATUS, json!({ "modelId": model_id }))
                .await
                .unwrap();
            if s["installed"] == true {
                return s;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("Cohere model installs over RPC");
    assert_eq!(installed["phase"], "installed");

    let pcm = base64::engine::general_purpose::STANDARD.encode(vec![1u8; 6400]);
    let reply = client
        .call(
            methods::TRANSCRIBE_AUDIO,
            json!({
                "audioBase64": pcm,
                "format": "pcm_s16le",
                "sampleRate": 16000,
                "modelId": model_id
            }),
        )
        .await
        .unwrap();
    assert_eq!(reply["text"], "rpc cohere transcript");

    let removed = client
        .call(
            methods::REMOVE_DICTATION_MODEL,
            json!({ "modelId": model_id }),
        )
        .await
        .unwrap();
    assert_eq!(removed["installed"], false);
    assert_eq!(removed["phase"], "idle");

    core.shutdown().await;
    server.abort();
}

#[tokio::test(flavor = "multi_thread")]
async fn dictation_rpc_supports_cohere_model_id_lifecycle() {
    run_cohere_rpc_lifecycle(COHERE_MODEL_ID, COHERE_MODEL_TITLE, COHERE_ENGINE_TAG, false).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn dictation_rpc_supports_cohere_2b_model_id_lifecycle() {
    run_cohere_rpc_lifecycle(
        COHERE_2B_MODEL_ID,
        COHERE_2B_MODEL_TITLE,
        COHERE_2B_ENGINE_TAG,
        true,
    )
    .await;
}

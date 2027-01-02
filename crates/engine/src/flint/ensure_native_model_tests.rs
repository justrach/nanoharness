//! Exercise the public RPC against a synthetic engine. No weights, downloads or real workers.
use super::*;
use crate::flint_policy::GIB;
use crate::{EngineCore, HarnessId};
use NativeModelKind::{Flint, Qwen4};
use harness_rpc::{RpcError, RpcService};

const METHOD: &str = "EnsureNativeModel";

fn engine(root: &Path, supported: bool, gib: u64) -> EngineCore {
    let registry = Arc::new(HarnessRegistry::new());
    let mut core = EngineCore::assemble_with_identity(
        root,
        registry.clone(),
        HarnessId::Mock,
        None,
        "fixture-org",
        "fixture-user",
    )
    .unwrap();
    // Resolve every model in the fixture, including those probed by status().
    for kind in [
        Flint,
        Qwen4,
        NativeModelKind::Inkling,
        NativeModelKind::Glimmer,
        NativeModelKind::GlimmerInt8,
        NativeModelKind::Spark,
    ] {
        registry.set_native_checkpoint_dir(kind, root.join(kind.as_str()).display().to_string());
    }
    core.flint = Arc::new(FlintManager::with_hardware(
        root.to_owned(),
        registry,
        FlintHardware::new(supported, gib * GIB),
    ));
    core
}

async fn ensure(core: &EngineCore, kind: NativeModelKind) -> Result<NativeFlintStatus, RpcError> {
    let reply = core
        .rpc_service()
        .handle(METHOD, json!({"modelKind": kind}))
        .await?;
    Ok(serde_json::from_value(reply.into_value()?).expect("a complete NativeFlintStatus"))
}

#[test]
fn device_target_is_forwardable() {
    assert!(crate::rpc::is_forwardable(METHOD));
}

#[tokio::test]
async fn malformed_or_absent_kind_cannot_default_to_flint() {
    let root = tempfile::tempdir().unwrap();
    let core = engine(root.path(), true, 128);
    for params in [
        Value::Null,
        json!({}),
        json!({"modelKind":null}),
        json!({"modelKind":0}),
        json!({"modelKind":"unknown","targetDeviceId":core.device_id}),
        json!(["flint"]),
        json!(["qwen4", "fixture-device"]),
        json!({"modelKind":"flint", "context":8192}),
        json!({"modelKind":"qwen4", "checkpointDir":"synthetic"}),
        json!({"modelKind":"غير معروف"}),
        json!({"modelKind":"x".repeat(8192)}),
    ] {
        let err = core
            .rpc_service()
            .handle(METHOD, params)
            .await
            .err()
            .expect("bad request");
        assert!(matches!(err, RpcError::BadParams(_)), "{err}");
    }
    assert_eq!(core.flint.inner.lock().unwrap().generation, 0);
    assert_eq!(core.registry.native_model_kind(), None);
    core.shutdown().await;
}

#[tokio::test]
async fn unsupported_host_low_memory_and_missing_weights_are_not_starts() {
    for (supported, gib, reason) in [
        (false, 128, "Apple Silicon"),
        (true, 8, "GB"),
        (true, 128, "checkpoint"),
    ] {
        let root = tempfile::tempdir().unwrap();
        let core = engine(root.path(), supported, gib);
        let err = ensure(&core, Qwen4).await.unwrap_err();
        let RpcError::Failed(message) = err else {
            panic!("{err}")
        };
        assert!(
            message.to_lowercase().contains(&reason.to_lowercase()),
            "{message}"
        );
        assert_eq!(core.flint.inner.lock().unwrap().generation, 0);
        assert_eq!(core.flint.status().state, NativeFlintState::Stopped);
        assert_eq!(core.registry.native_model_kind(), None);
        assert!(!root.path().join("qwen4").exists());
        core.shutdown().await;
    }
}

#[cfg(all(
    target_os = "macos",
    target_arch = "aarch64",
    feature = "hf-tokenizers"
))]
mod apple {
    use super::*;
    use std::fs;
    use std::sync::mpsc;
    use tokio::sync::oneshot;

    fn fixture(root: &Path) -> EngineCore {
        let core = engine(root, true, 128);
        fs::create_dir_all(root.join("bin")).unwrap();
        for (kind, exe, cap) in [(Flint, "flint", 131_072), (Qwen4, "nano", 24_000)] {
            // Loading a model is lazy. Only the tokenizer and local listener are started.
            std::os::unix::fs::symlink("/usr/bin/false", root.join("bin").join(exe)).unwrap();
            let dir = root.join(kind.as_str());
            fs::create_dir_all(&dir).unwrap();
            let cfg = json!({
                "model_type": if kind == Qwen4 { "qwen4_moe" } else { "flint" },
                "vocab_size": 150144, "eos_token_id": 150001, "max_position_embeddings": cap
            });
            fs::write(dir.join("config.json"), cfg.to_string()).unwrap();
            fs::write(dir.join("tokenizer.json"), r#"{"version":"1.0","model":{"type":"WordLevel","vocab":{"[UNK]":0},"unk_token":"[UNK]"}}"#).unwrap();
            fs::write(dir.join("model-00001.safetensors"), b"").unwrap();
        }
        core
    }

    async fn running(core: &EngineCore) -> NativeFlintStatus {
        core.flint
            .start(StartNativeFlintParams {
                model_kind: Some(Flint),
                context: Some(8_192),
                checkpoint_dir: None,
            })
            .await
            .unwrap()
    }

    #[tokio::test]
    async fn external_provider_owns_its_catalog_and_cannot_be_replaced() {
        // No process-wide environment mutation in concurrent tests.
        if std::env::var_os("TEST_EXTERNAL_NANO").is_none() {
            for name in ["GRAFF_NANOATTENTION_URL", "NANOATTENTION_API_KEY"] {
                let child = std::process::Command::new(std::env::current_exe().unwrap())
                    .env_remove("GRAFF_NANOATTENTION_URL")
                    .env_remove("NANOATTENTION_API_KEY")
                    .env(name, "fixture")
                    .env("TEST_EXTERNAL_NANO", "1")
                    .args([
                        "--exact",
                        &format!(
                            "{}::external_provider_owns_its_catalog_and_cannot_be_replaced",
                            module_path!().split_once("::").unwrap().1
                        ),
                    ])
                    .output()
                    .unwrap();
                let output = String::from_utf8_lossy(&child.stdout);
                assert!(
                    child.status.success() && output.contains("1 passed"),
                    "{output}"
                );
            }
            return;
        }
        let root = tempfile::tempdir().unwrap();
        let core = fixture(root.path());
        let status = serde_json::to_value(core.flint.status()).unwrap();
        assert_eq!(status["externalOverride"], true);
        assert!(matches!(
            ensure(&core, Qwen4).await,
            Err(RpcError::Failed(_))
        ));
        assert_eq!(core.flint.inner.lock().unwrap().generation, 0);
        assert_eq!(core.registry.native_model_kind(), None);
    }

    #[tokio::test]
    async fn cold_start_caps_the_saved_context_and_reuses_an_idle_custom_choice() {
        let root = tempfile::tempdir().unwrap();
        let core = fixture(root.path());
        core.registry
            .set_native_model_prefs(Flint, None, Some(131_072));
        let rpc = core.rpc_service();
        let reply = rpc
            .handle(
                METHOD,
                json!({"modelKind":"qwen4","targetDeviceId":core.device_id}),
            )
            .await
            .unwrap();
        let started: NativeFlintStatus =
            serde_json::from_value(reply.into_value().unwrap()).unwrap();
        assert_eq!(started.state, NativeFlintState::Running);
        assert_eq!(started.model_kind, Qwen4);
        assert_eq!(
            started.checkpoint_dir,
            root.path().join("qwen4").display().to_string()
        );
        assert_eq!(started.context, 16_384);
        assert_eq!(core.registry.native_model_kind(), Some(Qwen4));
        assert_eq!(core.registry.native_flint_context(), Some(16_384));
        let switched = ensure(&core, Flint).await.unwrap();
        assert_eq!(switched.state, NativeFlintState::Running);
        assert_eq!(switched.model_kind, Flint);
        assert_eq!(switched.context, 16_384);
        assert_eq!(core.registry.native_model_kind(), Some(Flint));
        core.shutdown().await;
    }

    #[tokio::test]
    async fn running_same_kind_keeps_endpoint_generation_and_custom_settings() {
        let root = tempfile::tempdir().unwrap();
        let core = fixture(root.path());
        let before = running(&core).await;
        let generation = core.flint.inner.lock().unwrap().generation;
        let slot = core.registry.graff_native_flint_slot();
        let env = slot.read().unwrap().clone().unwrap();
        // A loaded model stays usable even if its folder is no longer mounted.
        fs::remove_file(root.path().join("flint/config.json")).unwrap();
        let status = ensure(&core, Flint).await.unwrap();
        assert_eq!(status.state, NativeFlintState::Running);
        assert_eq!(status.model_kind, Flint);
        assert_eq!(status.context, 8_192);
        assert_eq!(status.checkpoint_dir, before.checkpoint_dir);
        assert_eq!(status.endpoint_url, before.endpoint_url);
        assert_eq!(core.flint.inner.lock().unwrap().generation, generation);
        assert!(
            slot.read()
                .unwrap()
                .as_ref()
                .is_some_and(|current| current.api_key == env.api_key)
        );
        core.shutdown().await;
    }

    #[tokio::test]
    async fn starting_generation_is_never_superseded() {
        let root = tempfile::tempdir().unwrap();
        let core = fixture(root.path());
        {
            let mut inner = core.flint.inner.lock().unwrap();
            inner.state = NativeFlintState::Starting;
            inner.generation = 44;
        }
        let err = ensure(&core, Flint).await.unwrap_err();
        assert!(matches!(err, RpcError::Failed(_)), "{err}");
        assert_eq!(core.flint.inner.lock().unwrap().generation, 44);
        assert_eq!(core.flint.status().state, NativeFlintState::Starting);
        assert_eq!(core.registry.native_model_kind(), None);
        core.shutdown().await;
    }

    #[tokio::test]
    async fn broken_replacement_preserves_the_running_server_and_preferences() {
        let root = tempfile::tempdir().unwrap();
        let core = fixture(root.path());
        let before = running(&core).await;
        let generation = core.flint.inner.lock().unwrap().generation;
        let slot = core.registry.graff_native_flint_slot();
        let env = slot.read().unwrap().clone().unwrap();
        fs::write(root.path().join("qwen4/tokenizer.json"), b"not a tokenizer").unwrap();
        for kind in [NativeModelKind::Inkling, Qwen4] {
            let err = ensure(&core, kind).await.unwrap_err();
            assert!(matches!(err, RpcError::Failed(_)), "{err}");
            let after = core.flint.status();
            assert_eq!(after.state, NativeFlintState::Running);
            assert_eq!(after.endpoint_url, before.endpoint_url);
            assert_eq!(core.flint.inner.lock().unwrap().generation, generation);
            assert_eq!(core.registry.native_model_kind(), Some(Flint));
            assert_eq!(core.registry.native_flint_context(), Some(8_192));
            assert!(
                slot.read()
                    .unwrap()
                    .as_ref()
                    .is_some_and(|current| current.api_key == env.api_key)
            );
        }
        core.shutdown().await;
    }

    #[tokio::test]
    async fn wrong_weights_preserve_the_active_model() {
        let root = tempfile::tempdir().unwrap();
        let core = fixture(root.path());
        let before = running(&core).await;
        core.registry.set_native_checkpoint_dir(
            Qwen4,
            root.path().join(Flint.as_str()).display().to_string(),
        );
        let reply = ensure(&core, Qwen4).await;
        assert!(matches!(reply, Err(RpcError::Failed(_))), "{reply:?}");
        assert_eq!(core.flint.status().endpoint_url, before.endpoint_url);
        assert_eq!(core.registry.native_model_kind(), Some(Flint));
        core.shutdown().await;
    }

    #[tokio::test]
    async fn exact_context_limit_is_usable() {
        let root = tempfile::tempdir().unwrap();
        let core = fixture(root.path());
        core.registry
            .set_native_model_prefs(Flint, None, Some(131_072));
        let started = ensure(&core, Flint).await.unwrap();
        assert_eq!(started.context, 131_072);
        assert_eq!(core.registry.native_flint_context(), Some(131_072));
        core.shutdown().await;
    }

    // Keep the tokenizer task queued behind a held blocking worker. The first
    // poll has checked the current model, but cannot publish its replacement.
    fn interrupt_preparation(stop: bool) {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .max_blocking_threads(1)
            .build()
            .unwrap();
        runtime.block_on(async {
            let root = tempfile::tempdir().unwrap();
            let core = fixture(root.path());
            let before = running(&core).await;
            let (entered, ready) = oneshot::channel();
            let (release, hold) = mpsc::channel();
            let blocker = tokio::task::spawn_blocking(move || {
                entered.send(()).unwrap();
                hold.recv_timeout(Duration::from_secs(10)).unwrap();
            });
            ready.await.unwrap();
            let mut pending = Box::pin(core.flint.ensure_model(Qwen4));
            tokio::select! {
                biased;
                result = &mut pending => panic!("expected pending preparation, got {result:?}"),
                () = std::future::ready(()) => {}
            }
            let permit = if stop {
                core.flint.stop();
                None
            } else {
                let guard = core.flint.inner.lock().unwrap();
                let gate = guard.server.as_ref().unwrap().gate.clone();
                Some(gate.try_acquire_owned().unwrap())
            };
            let generation = core.flint.inner.lock().unwrap().generation;
            release.send(()).unwrap();
            blocker.await.unwrap();
            let result = pending.await;
            drop(permit);
            assert!(result.is_err(), "{result:?}");
            assert_eq!(core.flint.inner.lock().unwrap().generation, generation);
            assert_eq!(core.registry.native_model_kind(), Some(Flint));
            assert_eq!(core.registry.native_flint_context(), Some(8_192));
            if stop {
                assert_eq!(core.flint.status().state, NativeFlintState::Stopped);
                assert!(
                    core.registry
                        .graff_native_flint_slot()
                        .read()
                        .unwrap()
                        .is_none()
                );
            } else {
                assert_eq!(core.flint.status().endpoint_url, before.endpoint_url);
                assert_eq!(ensure(&core, Qwen4).await.unwrap().model_kind, Qwen4);
            }
            core.shutdown().await;
        });
    }

    #[test]
    fn stop_during_preparation_prevents_late_publication() {
        interrupt_preparation(true);
    }

    #[test]
    fn admission_during_preparation_protects_the_old_model() {
        interrupt_preparation(false);
    }

    struct HeldBackend {
        entered: Option<oneshot::Sender<()>>,
        resume: mpsc::Receiver<()>,
        hold_close: bool,
    }
    impl HeldBackend {
        fn hold(&mut self) {
            self.entered.take().unwrap().send(()).unwrap();
            self.resume
                .recv_timeout(Duration::from_secs(10))
                .expect("release the fixture");
        }
    }
    impl DynBackend for HeldBackend {
        fn model_kind(&self) -> NativeModelKind {
            Flint
        }
        fn model_id(&self) -> &'static str {
            Flint.model_id()
        }
        fn context(&self) -> u32 {
            8_192
        }
        fn complete(
            &mut self,
            _: &crate::flint_protocol::ValidatedRequest,
        ) -> Result<Value, AdapterError> {
            self.hold();
            Ok(json!({"response":"finished"}))
        }
        fn close(&mut self) {
            if self.hold_close {
                self.hold();
            }
        }
    }

    fn hold_backend(
        core: &EngineCore,
        hold_close: bool,
    ) -> (oneshot::Receiver<()>, mpsc::Sender<()>) {
        let (entered, entered_rx) = oneshot::channel();
        let (resume, resume_rx) = mpsc::channel();
        let guard = core.flint.inner.lock().unwrap();
        let server = guard.server.as_ref().unwrap();
        *server.backend.lock().unwrap() = Box::new(HeldBackend {
            entered: Some(entered),
            resume: resume_rx,
            hold_close,
        });
        (entered_rx, resume)
    }

    #[tokio::test]
    async fn cannot_start_until_a_stop_finishes_closing_the_worker() {
        let root = tempfile::tempdir().unwrap();
        let core = fixture(root.path());
        running(&core).await;
        let (entered, resume) = hold_backend(&core, true);
        let manager = core.flint.clone();
        let stopping = tokio::task::spawn_blocking(move || manager.stop());
        tokio::time::timeout(Duration::from_secs(5), entered)
            .await
            .unwrap()
            .unwrap();
        let res = ensure(&core, Qwen4).await;
        resume.send(()).unwrap();
        stopping.await.unwrap();
        assert!(matches!(res, Err(RpcError::Failed(_))), "{res:?}");
        assert_eq!(core.flint.status().state, NativeFlintState::Stopped);
        assert_eq!(core.registry.native_model_kind(), Some(Flint));
        core.shutdown().await;
    }

    #[test]
    fn admitted_http_sequence_blocks_replacement_even_after_backend_unlocks() {
        // Pausing just the HTTP runtime keeps the admission permit checked out
        // between inference and response delivery. No sleeps or socket-size assumptions.
        let runtime = || {
            tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap()
        };
        let http = runtime();
        let caller = runtime();
        let root = tempfile::tempdir().unwrap();
        let (core, before, release, response) = http.block_on(async {
            let core = fixture(root.path());
            let before = running(&core).await;
            let (entered, release) = hold_backend(&core, false);
            let addr = before.endpoint_url.clone().unwrap();
            let key = core
                .flint
                .inner
                .lock()
                .unwrap()
                .server
                .as_ref()
                .unwrap()
                .api_key
                .clone();
            let response = tokio::spawn(async move {
                reqwest::Client::builder()
                    .no_proxy()
                    .build()
                    .unwrap()
                    .post(addr)
                    .bearer_auth(key)
                    .json(
                        &json!({"model":"flint","messages":[{"role":"user","content":"fixture"}]}),
                    )
                    .send()
                    .await
                    .unwrap()
                    .json::<Value>()
                    .await
                    .unwrap()
            });
            tokio::time::timeout(Duration::from_secs(5), entered)
                .await
                .unwrap()
                .unwrap();
            (core, before, release, response)
        });
        release.send(()).unwrap();
        {
            let inner = core.flint.inner.lock().unwrap();
            drop(inner.server.as_ref().unwrap().backend.lock().unwrap());
        }
        let switch = caller.block_on(ensure(&core, Qwen4));
        assert!(matches!(switch, Err(RpcError::Failed(_))), "{switch:?}");
        let same = caller.block_on(ensure(&core, Flint)).unwrap();
        assert_eq!(same.endpoint_url, before.endpoint_url);
        assert_eq!(core.registry.native_model_kind(), Some(Flint));
        http.block_on(async {
            let delivered = tokio::time::timeout(Duration::from_secs(5), response)
                .await
                .unwrap()
                .unwrap();
            assert_eq!(delivered["response"], "finished");
            assert_eq!(ensure(&core, Qwen4).await.unwrap().model_kind, Qwen4);
            core.shutdown().await;
        });
    }
}

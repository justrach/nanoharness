use futures::StreamExt;
use harness_engine::{EngineCore, HarnessRegistry};
use harness_proto::{HarnessId, PreviewService};
use harness_rpc::{RpcService, methods};
use std::{sync::Arc, time::Duration};

fn service(device: &str, cwd: &std::path::Path, id: &str) -> PreviewService {
    PreviewService {
        id: id.into(),
        project_id: "project".into(),
        project_name: "project".into(),
        project_cwd: cwd.to_string_lossy().into_owned(),
        device_id: device.into(),
        device_name: device.into(),
        hostname: format!("{device}.{id}.localhost"),
        name: "Vite".into(),
        port: 5173,
        pid: 123,
        cwd: cwd.to_string_lossy().into_owned(),
        started_at: 1,
        harness_owned: true,
    }
}
#[tokio::test]
async fn preview_watch_follows_the_session_checkout_and_owning_device() {
    let temp = tempfile::tempdir().unwrap();
    let a = temp.path().join("a");
    let b = temp.path().join("b");
    std::fs::create_dir(&a).unwrap();
    std::fs::create_dir(&b).unwrap();
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(harness_adapters::mock::MockHarness {
        script: vec![],
    }));
    let core = EngineCore::assemble(
        &temp.path().join("engine"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace
        .create_chat(
            "chat",
            None,
            Some("peer"),
            None,
            Some(a.to_string_lossy().into_owned()),
        )
        .unwrap();
    let catalog = core.previews.catalog();
    catalog
        .set_remote(
            "peer",
            vec![service("peer", &a, "a"), service("peer", &b, "b")],
        )
        .unwrap();
    catalog
        .set_remote("other", vec![service("other", &a, "other")])
        .unwrap();
    let rpc = core.rpc_service();
    let mut stream = rpc
        .handle(
            methods::WATCH_PREVIEWS,
            serde_json::json!({"chatId":"chat", "targetDeviceId":"peer"}),
        )
        .await
        .unwrap()
        .into_stream()
        .expect("expected preview watch");
    let first = stream.next().await.unwrap();
    assert_eq!(first["services"].as_array().unwrap().len(), 1);
    assert_eq!(first["services"][0]["id"], "a");
    assert_eq!(first["remote"], true);
    core.workspace
        .set_chat_cwd("chat", &b.to_string_lossy())
        .unwrap();
    let next = tokio::time::timeout(Duration::from_secs(2), stream.next())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(next["services"][0]["id"], "b");
    catalog.remove_remote("peer");
    let next = tokio::time::timeout(Duration::from_secs(2), stream.next())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(next["services"], serde_json::json!([]));
    drop(stream);
    core.shutdown().await;
}

#[tokio::test]
async fn open_preview_publishes_monotonic_open_request_for_local_chat_and_clears() {
    let temp = tempfile::tempdir().unwrap();
    let project = temp.path().join("project");
    std::fs::create_dir(&project).unwrap();
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(harness_adapters::mock::MockHarness {
        script: vec![],
    }));
    let core = EngineCore::assemble(
        &temp.path().join("engine"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace
        .create_chat(
            "local-chat",
            None,
            Some(&core.device_id),
            None,
            Some(project.to_string_lossy().into_owned()),
        )
        .unwrap();
    core.workspace
        .create_chat(
            "remote-chat",
            None,
            Some("peer"),
            None,
            Some(project.to_string_lossy().into_owned()),
        )
        .unwrap();

    let rpc = core.rpc_service();
    let mut local_stream = rpc
        .handle(
            methods::WATCH_PREVIEWS,
            serde_json::json!({"chatId": "local-chat"}),
        )
        .await
        .unwrap()
        .into_stream()
        .expect("expected local preview watch");
    let initial = local_stream.next().await.unwrap();
    assert!(initial.get("openRequest").is_none());

    let reply = rpc
        .handle(
            methods::OPEN_PREVIEW,
            serde_json::json!({
                "chatId": "local-chat",
                "url": "http://localhost:3000/research/demo-page",
                "title": "  Demo Page  "
            }),
        )
        .await
        .expect("OpenPreview should succeed for local loopback URL")
        .into_value()
        .unwrap();
    assert_eq!(reply["opened"], true);
    let seq1 = reply["seq"].as_u64().expect("numeric seq");
    assert!(seq1 >= 1, "seq must start at >= 1");
    assert_eq!(reply["url"], "http://localhost:3000/research/demo-page");
    assert_eq!(reply["title"], "Demo Page");

    let next = tokio::time::timeout(Duration::from_secs(2), local_stream.next())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(next["openRequest"]["seq"], seq1);
    assert_eq!(
        next["openRequest"]["url"],
        "http://localhost:3000/research/demo-page"
    );
    assert_eq!(next["openRequest"]["title"], "Demo Page");
    assert_eq!(
        core.previews
            .catalog()
            .open_request_for("local-chat")
            .unwrap()
            .seq,
        seq1
    );

    // Remote chat watch omits openRequest even if a request exists for another chat.
    let mut remote_stream = rpc
        .handle(
            methods::WATCH_PREVIEWS,
            serde_json::json!({"chatId": "remote-chat", "targetDeviceId": "peer"}),
        )
        .await
        .unwrap()
        .into_stream()
        .expect("expected remote preview watch");
    let remote_first = remote_stream.next().await.unwrap();
    assert_eq!(remote_first["remote"], true);
    assert!(remote_first.get("openRequest").is_none());

    // Monotonic sequence IDs via catalog helper and clearing removes openRequest.
    let req2 = core.previews.catalog().request_open(
        "local-chat",
        "http://127.0.0.1:5173/next".into(),
        None,
    );
    assert!(req2.seq > seq1);
    let updated = tokio::time::timeout(Duration::from_secs(2), local_stream.next())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(updated["openRequest"]["seq"], req2.seq);
    assert_eq!(updated["openRequest"]["url"], "http://127.0.0.1:5173/next");

    core.previews.catalog().clear_open_request("local-chat");
    assert!(
        core.previews
            .catalog()
            .open_request_for("local-chat")
            .is_none()
    );
    let cleared = tokio::time::timeout(Duration::from_secs(2), local_stream.next())
        .await
        .unwrap()
        .unwrap();
    assert!(cleared.get("openRequest").is_none());

    drop(remote_stream);
    drop(local_stream);
    core.shutdown().await;
}

#[tokio::test]
async fn open_preview_refuses_invalid_urls_missing_archived_remote_chats_and_unknown_fields() {
    let temp = tempfile::tempdir().unwrap();
    let project = temp.path().join("project");
    std::fs::create_dir(&project).unwrap();
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(harness_adapters::mock::MockHarness {
        script: vec![],
    }));
    let core = EngineCore::assemble(
        &temp.path().join("engine"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace
        .create_chat(
            "local-chat",
            None,
            Some(&core.device_id),
            None,
            Some(project.to_string_lossy().into_owned()),
        )
        .unwrap();
    core.workspace
        .create_chat(
            "archived-chat",
            None,
            Some(&core.device_id),
            None,
            Some(project.to_string_lossy().into_owned()),
        )
        .unwrap();
    core.workspace
        .set_chat_archived("archived-chat", true)
        .unwrap();
    core.workspace
        .create_chat(
            "remote-chat",
            None,
            Some("peer"),
            None,
            Some(project.to_string_lossy().into_owned()),
        )
        .unwrap();

    let rpc = core.rpc_service();
    let refused_urls = [
        "https://example.com/",
        "http://127.0.0.2:3000/",
        "http://0.0.0.0:3000/",
        "http://[::]:3000/",
        "file:///etc/passwd",
        "http://user:pass@localhost:3000/",
        "http://localhost:0/",
        "localhost:3000",
    ];
    for url in refused_urls {
        let err = rpc
            .handle(
                methods::OPEN_PREVIEW,
                serde_json::json!({ "chatId": "local-chat", "url": url }),
            )
            .await
            .map(|_| "ok")
            .expect_err(&format!("url {url:?} must be refused"))
            .to_string();
        assert!(
            !err.contains("unknown method"),
            "OpenPreview must be handled (not unknown method) for {url:?}: {err}"
        );
    }

    for (label, params) in [
        (
            "missing chat",
            serde_json::json!({ "chatId": "no-such-chat", "url": "http://localhost:3000/" }),
        ),
        (
            "archived chat",
            serde_json::json!({ "chatId": "archived-chat", "url": "http://localhost:3000/" }),
        ),
        (
            "remote-device chat",
            serde_json::json!({ "chatId": "remote-chat", "url": "http://localhost:3000/" }),
        ),
        (
            "unknown field",
            serde_json::json!({ "chatId": "local-chat", "url": "http://localhost:3000/", "extra": true }),
        ),
    ] {
        let err = rpc
            .handle(methods::OPEN_PREVIEW, params)
            .await
            .map(|_| "ok")
            .expect_err(&format!("{label} must be refused"))
            .to_string();
        assert!(
            !err.contains("unknown method"),
            "OpenPreview must be handled (not unknown method) for {label}: {err}"
        );
    }

    assert!(
        core.previews
            .catalog()
            .open_request_for("local-chat")
            .is_none()
    );
    assert!(
        core.previews
            .catalog()
            .open_request_for("archived-chat")
            .is_none()
    );
    assert!(
        core.previews
            .catalog()
            .open_request_for("remote-chat")
            .is_none()
    );
    core.shutdown().await;
}

#[tokio::test]
async fn open_preview_clears_when_a_new_user_turn_is_dispatched() {
    let temp = tempfile::tempdir().unwrap();
    let project = temp.path().join("project");
    std::fs::create_dir(&project).unwrap();
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(harness_adapters::mock::MockHarness {
        script: vec![],
    }));
    let core = EngineCore::assemble(
        &temp.path().join("engine"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace
        .create_chat(
            "local-chat",
            None,
            Some(&core.device_id),
            None,
            Some(project.to_string_lossy().into_owned()),
        )
        .unwrap();
    let req = core.previews.catalog().request_open(
        "local-chat",
        "http://localhost:3000/stale".into(),
        Some("Stale".into()),
    );
    assert_eq!(
        core.previews
            .catalog()
            .open_request_for("local-chat")
            .unwrap()
            .seq,
        req.seq
    );
    core.sessions
        .dispatch(
            "local-chat",
            HarnessId::Mock,
            harness_proto::RunRequest {
                turn_origin: Default::default(),
                prompt: "next turn".into(),
                harness: None,
                model: None,
                reasoning: None,
                model_options: serde_json::Map::new(),
                cwd: project.to_string_lossy().into_owned(),
                sandbox: harness_proto::SandboxLevel::WorkspaceWrite,
                auto_approve: true,
                attachments: Vec::new(),
                worktree: None,
                resume: None,
                prompt_quotes: Vec::new(),
            },
            None,
        )
        .await
        .expect("mock dispatch should succeed");
    assert!(
        core.previews
            .catalog()
            .open_request_for("local-chat")
            .is_none()
    );
    core.shutdown().await;
}

// ------------------------------------------------------------------ breaker

#[tokio::test]
async fn watch_previews_omits_open_request_on_remote_chat_even_when_catalog_has_one() {
    // Kills surviving mutant M14 (removing `if snapshot.remote { None }` in WATCH_PREVIEWS).
    let temp = tempfile::tempdir().unwrap();
    let project = temp.path().join("project");
    std::fs::create_dir(&project).unwrap();
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(harness_adapters::mock::MockHarness {
        script: vec![],
    }));
    let core = EngineCore::assemble(
        &temp.path().join("engine"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace
        .create_chat(
            "remote-chat",
            None,
            Some("peer"),
            None,
            Some(project.to_string_lossy().into_owned()),
        )
        .unwrap();
    // Directly populate an open request for the remote chat id in the catalog.
    core.previews.catalog().request_open(
        "remote-chat",
        "http://localhost:3000/leaked".into(),
        Some("Leaked".into()),
    );
    let rpc = core.rpc_service();
    let mut stream = rpc
        .handle(
            methods::WATCH_PREVIEWS,
            serde_json::json!({ "chatId": "remote-chat", "targetDeviceId": "peer" }),
        )
        .await
        .unwrap()
        .into_stream()
        .expect("expected preview watch");
    let first = stream.next().await.unwrap();
    assert_eq!(first["remote"], true);
    assert!(
        first.get("openRequest").is_none(),
        "remote WatchPreviews must omit openRequest even when catalog holds one: {first}"
    );
    drop(stream);
    core.shutdown().await;
}

#[tokio::test]
async fn open_preview_allows_mcp_scoped_rpc_for_local_chat() {
    // Kills surviving mutant M17 (removing OPEN_PREVIEW from McpScopedRpc).
    let temp = tempfile::tempdir().unwrap();
    let project = temp.path().join("project");
    std::fs::create_dir(&project).unwrap();
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(harness_adapters::mock::MockHarness {
        script: vec![],
    }));
    let core = EngineCore::assemble(
        &temp.path().join("engine"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace
        .create_chat(
            "local-chat",
            None,
            Some(&core.device_id),
            None,
            Some(project.to_string_lossy().into_owned()),
        )
        .unwrap();
    let scoped = harness_engine::rpc::McpScopedRpc::new(core.rpc_service());
    let reply = scoped
        .handle(
            methods::OPEN_PREVIEW,
            serde_json::json!({
                "chatId": "local-chat",
                "url": "http://localhost:3000/via-graff",
                "title": "Via Graff"
            }),
        )
        .await
        .expect("McpScopedRpc must permit OpenPreview for graff")
        .into_value()
        .unwrap();
    assert_eq!(reply["opened"], true);
    assert_eq!(
        core.previews
            .catalog()
            .open_request_for("local-chat")
            .unwrap()
            .url,
        "http://localhost:3000/via-graff"
    );
    core.shutdown().await;
}

struct ParkingHarness {
    runs: std::sync::Mutex<
        Vec<
            tokio::sync::mpsc::UnboundedSender<
                Result<harness_proto::AgentEvent, harness_adapters::HarnessError>,
            >,
        >,
    >,
}

#[async_trait::async_trait]
impl harness_adapters::Harness for ParkingHarness {
    fn id(&self) -> HarnessId {
        HarnessId::Mock
    }
    fn display_name(&self) -> &str {
        "Parking"
    }
    fn supports_steering(&self) -> bool {
        true
    }
    fn steering_mode(&self) -> harness_proto::SteeringMode {
        harness_proto::SteeringMode::TurnBoundary
    }
    fn reasoning_levels(&self) -> &[harness_proto::ReasoningLevel] {
        &[harness_proto::ReasoningLevel::Medium]
    }
    async fn models(&self) -> Result<Vec<harness_proto::Model>, harness_adapters::HarnessError> {
        Ok(vec![])
    }
    async fn run(
        &self,
        request: harness_proto::RunRequest,
        controls: harness_adapters::RunControls,
    ) -> Result<
        futures::stream::BoxStream<
            'static,
            Result<harness_proto::AgentEvent, harness_adapters::HarnessError>,
        >,
        harness_adapters::HarnessError,
    > {
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        let _ = tx.send(Ok(harness_proto::AgentEvent::SessionStarted {
            harness: HarnessId::Mock,
            model: "parking-1".into(),
            tools: vec![],
            cwd: request.cwd.clone(),
            session_id: "hs-park".into(),
            assistant_message_id: "a-0".into(),
        }));
        self.runs.lock().unwrap().push(tx.clone());
        let interrupt = controls.interrupt.clone();
        tokio::spawn(async move {
            let _controls = controls;
            interrupt.cancelled().await;
            let _ = tx.send(Ok(harness_proto::AgentEvent::Done {
                status: harness_proto::DoneStatus::Interrupted,
                result: None,
                error: None,
                session_id: None,
            }));
        });
        Ok(Box::pin(futures::stream::poll_fn(move |cx| {
            rx.poll_recv(cx)
        })))
    }
}

#[tokio::test]
async fn open_preview_clears_when_a_parked_run_starts_its_next_turn_not_on_steer() {
    // Kills surviving mutant M15b (skipping clear_open_request in the parked-run
    // branch of SessionsEngine::dispatch_inner).
    let temp = tempfile::tempdir().unwrap();
    let project = temp.path().join("project");
    std::fs::create_dir(&project).unwrap();
    let agent = Arc::new(ParkingHarness {
        runs: std::sync::Mutex::new(Vec::new()),
    });
    let registry = HarnessRegistry::new();
    registry.register(agent.clone());
    let core = EngineCore::assemble(
        &temp.path().join("engine"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.workspace
        .create_chat(
            "local-chat",
            None,
            Some(&core.device_id),
            None,
            Some(project.to_string_lossy().into_owned()),
        )
        .unwrap();
    let req = |prompt: &str| harness_proto::RunRequest {
        turn_origin: Default::default(),
        prompt: prompt.into(),
        harness: None,
        model: None,
        reasoning: None,
        model_options: serde_json::Map::new(),
        cwd: project.to_string_lossy().into_owned(),
        sandbox: harness_proto::SandboxLevel::WorkspaceWrite,
        auto_approve: true,
        attachments: Vec::new(),
        worktree: None,
        resume: None,
        prompt_quotes: Vec::new(),
    };
    core.sessions
        .dispatch("local-chat", HarnessId::Mock, req("turn 1"), None)
        .await
        .unwrap();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while agent.runs.lock().unwrap().is_empty() || !core.sessions.turn_in_flight("local-chat") {
        assert!(
            tokio::time::Instant::now() < deadline,
            "turn 1 never started"
        );
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    // Steering an in-flight turn must preserve openRequest.
    core.previews.catalog().request_open(
        "local-chat",
        "http://localhost:3000/in-flight".into(),
        Some("Live".into()),
    );
    core.sessions
        .dispatch("local-chat", HarnessId::Mock, req("steer"), None)
        .await
        .unwrap();
    assert_eq!(
        core.previews
            .catalog()
            .open_request_for("local-chat")
            .expect("steer must not clear active openRequest")
            .url,
        "http://localhost:3000/in-flight"
    );
    // Park the run by completing turn 1.
    let tx = agent.runs.lock().unwrap()[0].clone();
    let _ = tx.send(Ok(harness_proto::AgentEvent::Done {
        status: harness_proto::DoneStatus::Completed,
        result: None,
        error: None,
        session_id: Some("hs-park".into()),
    }));
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while core.sessions.turn_in_flight("local-chat") {
        assert!(
            tokio::time::Instant::now() < deadline,
            "turn 1 never parked"
        );
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    // Dispatching turn 2 into the parked run must clear the stale openRequest.
    core.sessions
        .dispatch("local-chat", HarnessId::Mock, req("turn 2"), None)
        .await
        .unwrap();
    assert!(
        core.previews
            .catalog()
            .open_request_for("local-chat")
            .is_none(),
        "next turn on parked run must clear stale openRequest"
    );
    core.shutdown().await;
}

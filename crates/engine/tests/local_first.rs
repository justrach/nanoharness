//! Local-first startup boundaries and captured synced-session behavior.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use base64::Engine as _;
use futures::{SinkExt, StreamExt};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tokio_tungstenite::tungstenite::handshake::server::{
    Request as WsRequest, Response as WsResponse,
};
use harness_engine::{
    AuthState, Engine, EngineConfig, EngineInfo, HarnessId, WorkspaceScope, ipc_token_path,
};
use harness_rpc::{connect_ws, connect_ws_with_bearer, memory_client, methods};

fn config(
    data_dir: &std::path::Path,
    edge_url: String,
    codegraff_client_id: Option<&str>,
    edge_token: Option<&str>,
) -> EngineConfig {
    EngineConfig {
        data_dir: data_dir.to_path_buf(),
        edge_url,
        edge_token: edge_token.map(str::to_string),
        ipc_port: 0,
        default_harness: HarnessId::Mock,
        org_id: None,
        codegraff_client_id: codegraff_client_id.map(str::to_string),
    }
}

async fn rejecting_edge() -> (String, Arc<AtomicUsize>, tokio::task::JoinHandle<()>) {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let requests = Arc::new(AtomicUsize::new(0));
    let seen = requests.clone();
    let task = tokio::spawn(async move {
        loop {
            let Ok((mut stream, _)) = listener.accept().await else {
                return;
            };
            let seen = seen.clone();
            tokio::spawn(async move {
                let mut request = [0u8; 4096];
                let read = stream.read(&mut request).await.unwrap_or(0);
                // A Harness app running on this machine with this repo open
                // probes the test's listener for local previews (`HEAD /`,
                // every 2s): that is not traffic from the engine under test.
                if !request[..read].starts_with(b"HEAD / ") {
                    seen.fetch_add(1, Ordering::SeqCst);
                }
                let body = r#"{"error":"revoked"}"#;
                let response = format!(
                    "HTTP/1.1 401 Unauthorized\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(response.as_bytes()).await;
            });
        }
    });
    (format!("http://127.0.0.1:{port}"), requests, task)
}

struct RegistryFixture {
    rows: Vec<serde_json::Value>,
    pulled: bool,
}

impl RegistryFixture {
    fn state(&self) -> String {
        serde_json::json!({
            "t": "state",
            "seq": self.rows.len(),
            "full": true,
            "gcFloor": 0,
            "rows": self.rows,
            "presence": {}
        })
        .to_string()
    }
}

struct DaemonEdge {
    url: String,
    registry: Arc<Mutex<RegistryFixture>>,
    offline: Arc<AtomicBool>,
    active: Arc<Mutex<HashMap<String, usize>>>,
    task: tokio::task::JoinHandle<()>,
}

impl DaemonEdge {
    async fn start() -> Self {
        Self::with_registry_rows(Vec::new()).await
    }

    async fn with_registry_rows(rows: Vec<serde_json::Value>) -> Self {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let active = Arc::new(Mutex::new(HashMap::new()));
        let offline = Arc::new(AtomicBool::new(false));
        let registry = Arc::new(Mutex::new(RegistryFixture {
            rows,
            pulled: false,
        }));
        let registry_for_task = registry.clone();
        let offline_for_task = offline.clone();
        let active_for_task = active.clone();
        let task = tokio::spawn(async move {
            loop {
                let Ok((stream, _)) = listener.accept().await else {
                    return;
                };
                let active = active_for_task.clone();
                let offline = offline_for_task.clone();
                let registry = registry_for_task.clone();
                tokio::spawn(async move {
                    if !offline.load(Ordering::SeqCst) {
                        serve_daemon_edge(stream, active, registry).await;
                    }
                });
            }
        });
        Self {
            url,
            registry,
            offline,
            active,
            task,
        }
    }

    fn active_matching(&self, prefix: &str) -> usize {
        self.active
            .lock()
            .unwrap()
            .iter()
            .filter(|(path, _)| path.starts_with(prefix))
            .map(|(_, count)| *count)
            .sum()
    }

    fn active_total(&self) -> usize {
        self.active.lock().unwrap().values().sum()
    }
}

impl Drop for DaemonEdge {
    fn drop(&mut self) {
        self.task.abort();
    }
}

struct ActiveSocket {
    active: Arc<Mutex<HashMap<String, usize>>>,
    path: String,
}

impl Drop for ActiveSocket {
    fn drop(&mut self) {
        let mut active = self.active.lock().unwrap();
        if let Some(count) = active.get_mut(&self.path) {
            *count -= 1;
            if *count == 0 {
                active.remove(&self.path);
            }
        }
    }
}

async fn serve_daemon_edge(
    mut stream: tokio::net::TcpStream,
    active: Arc<Mutex<HashMap<String, usize>>>,
    registry: Arc<Mutex<RegistryFixture>>,
) {
    let mut peeked = [0u8; 8192];
    let request_len = loop {
        let Ok(read) = stream.peek(&mut peeked).await else {
            return;
        };
        if read == 0 {
            return;
        }
        if peeked[..read].windows(4).any(|bytes| bytes == b"\r\n\r\n") {
            break read;
        }
        tokio::task::yield_now().await;
    };
    let headers = String::from_utf8_lossy(&peeked[..request_len]);
    if !headers
        .lines()
        .any(|line| line.eq_ignore_ascii_case("upgrade: websocket"))
    {
        let mut request = [0u8; 8192];
        let Ok(read) = stream.read(&mut request).await else {
            return;
        };
        let request = String::from_utf8_lossy(&request[..read]);
        let target = request
            .lines()
            .next()
            .and_then(|line| line.split_whitespace().nth(1))
            .unwrap_or("");
        let body = if target.starts_with("/auth/exchange") {
            let claims = serde_json::json!({
                "sub": "user_1",
                "exp": 4_102_444_800_u64,
                "org_id": "org_1"
            });
            let claims =
                base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(claims.to_string());
            serde_json::json!({
                "user": { "id": "user_1", "email": "u@example.com" },
                "accessToken": format!("e30.{claims}.sig"),
                "refreshToken": "harness_rt_synthetic"
            })
            .to_string()
        } else if target.starts_with("/auth/refresh") {
            let claims = serde_json::json!({
                "exp": 4_102_444_800_u64,
                "org_id": "org_1"
            });
            let claims =
                base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(claims.to_string());
            serde_json::json!({
                "accessToken": format!("e30.{claims}.sig"),
                "refreshToken": "rotated-refresh"
            })
            .to_string()
        } else if target.starts_with("/registry/org_1/rows") {
            let mut registry = registry.lock().unwrap();
            registry.pulled = true;
            registry.state()
        } else {
            r#"{"releases":[]}"#.to_string()
        };
        let response = format!(
            "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
            body.len()
        );
        let _ = stream.write_all(response.as_bytes()).await;
        return;
    }

    let path = Arc::new(Mutex::new(String::new()));
    let captured = path.clone();
    let Ok(ws) = tokio_tungstenite::accept_hdr_async(
        stream,
        move |request: &WsRequest, response: WsResponse| {
            *captured.lock().unwrap() = request.uri().path().to_string();
            Ok(response)
        },
    )
    .await
    else {
        return;
    };
    let path = path.lock().unwrap().clone();
    *active.lock().unwrap().entry(path.clone()).or_default() += 1;
    let _active = ActiveSocket {
        active,
        path: path.clone(),
    };
    let (mut sink, mut source) = ws.split();
    while let Some(frame) = source.next().await {
        let Ok(frame) = frame else { return };
        if path.starts_with("/registry/")
            && let WsMessage::Text(text) = frame
        {
            if text == "ping" {
                if sink.send(WsMessage::Text("pong".into())).await.is_err() {
                    return;
                }
            } else if serde_json::from_str::<serde_json::Value>(&text)
                .ok()
                .and_then(|frame| {
                    frame
                        .get("t")
                        .and_then(|value| value.as_str())
                        .map(str::to_string)
                })
                .as_deref()
                == Some("hello")
            {
                let state = registry.lock().unwrap().state();
                if sink.send(WsMessage::Text(state.into())).await.is_err() {
                    return;
                }
            }
        }
    }
}

async fn wait_until(mut check: impl FnMut() -> bool, message: &str) {
    for _ in 0..500 {
        if check() {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    panic!("{message}");
}

#[tokio::test]
async fn signed_out_codegraff_boot_serves_local_data_without_dev_identity() {
    let dir = tempfile::tempdir().unwrap();
    let config = config(
        dir.path(),
        "http://127.0.0.1:1".into(),
        Some("client_test"),
        None,
    );
    let auth = Engine::build_auth(&config).await;
    let scope = Engine::initial_workspace_scope(&auth);
    let profile = Engine::resolve_profile(&config, &auth, scope)
        .unwrap()
        .expect("local profile is ready without auth");

    assert_eq!(scope, WorkspaceScope::Local);
    let runtime = Engine::assemble_runtime(&config, auth, profile)
        .await
        .unwrap();
    let client = memory_client(runtime.core().rpc_service());
    let info: EngineInfo = client
        .call_as(methods::ENGINE_INFO, serde_json::json!({}))
        .await
        .unwrap();
    assert_eq!(info.workspace_scope, WorkspaceScope::Local);
    assert!(
        client
            .call(methods::LIST_HARNESSES, serde_json::json!({}))
            .await
            .unwrap()
            .as_array()
            .is_some_and(|items| !items.is_empty())
    );
    assert!(dir.path().join("profiles/local").is_dir());
    assert!(!dir.path().join("orgs/dev-org/dev-user").exists());
    assert!(runtime.core().links().is_none());
    runtime.shutdown().await;
}

#[tokio::test]
async fn clean_local_auth_construction_does_not_probe_edge_health() {
    let dir = tempfile::tempdir().unwrap();
    let (edge_url, requests, edge_task) = rejecting_edge().await;
    let config = config(dir.path(), edge_url, Some("client_test"), None);

    let auth = Engine::build_auth(&config).await;

    assert_eq!(
        Engine::initial_workspace_scope(&auth),
        WorkspaceScope::Local
    );
    assert_eq!(requests.load(Ordering::SeqCst), 0);
    edge_task.abort();
}

#[tokio::test]
async fn local_runtime_does_not_start_the_edge_updater() {
    let dir = tempfile::tempdir().unwrap();
    let (edge_url, requests, edge_task) = rejecting_edge().await;
    let config = config(dir.path(), edge_url, Some("client_test"), None);
    let auth = Engine::build_auth(&config).await;
    let scope = Engine::initial_workspace_scope(&auth);
    let profile = Engine::resolve_profile(&config, &auth, scope)
        .unwrap()
        .expect("local profile is ready");

    let runtime = Engine::assemble_runtime(&config, auth, profile)
        .await
        .unwrap();

    assert_eq!(scope, WorkspaceScope::Local);
    assert!(runtime.core().links().is_none());
    assert!(
        runtime.core().updater().is_none(),
        "local runtime must not start an Edge updater"
    );
    assert_eq!(requests.load(Ordering::SeqCst), 0);

    runtime.shutdown().await;
    edge_task.abort();
}

#[tokio::test]
async fn revoked_captured_session_stays_on_its_synced_cache() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("session.json"),
        r#"{"refreshToken":"dead","user":{"id":"user_1","email":"u@example.com"},"orgId":"org_1"}"#,
    )
    .unwrap();
    let (edge_url, requests, edge_task) = rejecting_edge().await;
    let config = config(dir.path(), edge_url, Some("client_test"), None);
    let auth = Engine::build_auth(&config).await;
    let scope = Engine::initial_workspace_scope(&auth);
    let profile = Engine::resolve_profile(&config, &auth, scope)
        .unwrap()
        .expect("persisted org resolves before refresh");

    assert!(auth.loaded_codegraff_session());
    assert_eq!(scope, WorkspaceScope::Synced);
    let runtime = Engine::assemble_runtime(&config, auth.clone(), profile)
        .await
        .unwrap();

    // Revocation is detected by the background session probe — assembly no
    // longer blocks on the network round trip — so the SignedOut transition
    // lands shortly after assembly, not during it.
    for _ in 0..200 {
        if auth.state() == AuthState::SignedOut {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    }
    assert_eq!(auth.state(), AuthState::SignedOut);
    assert!(auth.loaded_codegraff_session());
    assert_eq!(runtime.workspace_scope(), WorkspaceScope::Synced);
    assert!(dir.path().join("orgs/org_1/user_1").is_dir());
    assert!(!dir.path().join("profiles/local").exists());
    assert!(requests.load(Ordering::SeqCst) >= 1);
    runtime.shutdown().await;
    edge_task.abort();
}

#[tokio::test]
async fn transient_refresh_failure_keeps_synced_recovery_supervisors_alive() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("session.json"),
        r#"{"refreshToken":"still-valid","user":{"id":"user_1","email":"u@example.com"},"orgId":"org_1"}"#,
    )
    .unwrap();
    let config = config(
        dir.path(),
        "http://127.0.0.1:1".into(),
        Some("client_test"),
        None,
    );
    let auth = Engine::build_auth(&config).await;
    let scope = Engine::initial_workspace_scope(&auth);
    let profile = Engine::resolve_profile(&config, &auth, scope)
        .unwrap()
        .expect("persisted org resolves while Edge is unavailable");

    let runtime = Engine::assemble_runtime(&config, auth.clone(), profile)
        .await
        .unwrap();

    assert_eq!(scope, WorkspaceScope::Synced);
    assert!(
        auth.state().is_signed_in(),
        "network errors are not revocation"
    );
    assert!(
        runtime.core().links().is_some(),
        "peer routing must recover without restarting the app"
    );
    assert!(
        runtime.core().updater().is_some(),
        "the Edge updater supervisor must survive an offline boot"
    );
    runtime.shutdown().await;
}

#[tokio::test]
async fn workspace_recovers_from_an_unreachable_edge_without_restarting() {
    let edge = DaemonEdge::start().await;
    edge.offline.store(true, Ordering::SeqCst);
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("session.json"),
        r#"{"refreshToken":"still-valid","user":{"id":"user_1","email":"u@example.com"},"orgId":"org_1"}"#,
    ).unwrap();
    let config = config(dir.path(), edge.url.clone(), Some("client_test"), None);
    let auth = Engine::build_auth(&config).await;
    let scope = Engine::initial_workspace_scope(&auth);
    let profile = Engine::resolve_profile(&config, &auth, scope)
        .unwrap()
        .unwrap();
    let runtime = Engine::assemble_runtime(&config, auth.clone(), profile)
        .await
        .unwrap();
    let refresh_loop = auth.spawn_refresh_loop();
    assert!(matches!(
        auth.access_token().await,
        Err(harness_rpc::TokenError::TemporarilyUnavailable(_))
    ));
    wait_until(
        || runtime.core().workspace.sync_status().is_some(),
        "temporary token failure must not retire the registry supervisor",
    )
    .await;

    // The same engine must recover through its timers; no Retry or path event.
    edge.offline.store(false, Ordering::SeqCst);
    wait_until(
        || {
            runtime
                .core()
                .workspace
                .sync_status()
                .is_some_and(|s| s.connected)
        },
        "workspace must reconnect after the edge becomes reachable",
    )
    .await;
    assert!(auth.state().is_signed_in());
    assert!(dir.path().join("session.json").exists());
    assert_eq!(scope, WorkspaceScope::Synced);
    refresh_loop.abort();
    runtime.shutdown().await;
}

#[tokio::test]
async fn development_without_an_explicit_bearer_stays_offline() {
    let dir = tempfile::tempdir().unwrap();
    let (edge_url, requests, edge_task) = rejecting_edge().await;
    let config = config(dir.path(), edge_url, None, None);
    let auth = Engine::build_auth(&config).await;
    let scope = Engine::initial_workspace_scope(&auth);
    let profile = Engine::resolve_profile(&config, &auth, scope)
        .unwrap()
        .expect("development profile is ready");

    assert_eq!(scope, WorkspaceScope::Development);
    assert_eq!(auth.access_token().await.as_deref(), Ok("dev-user"));
    let runtime = Engine::assemble_runtime(&config, auth, profile)
        .await
        .unwrap();

    assert_eq!(runtime.workspace_scope(), WorkspaceScope::Development);
    assert!(
        runtime.core().links().is_none(),
        "the synthetic dev identity must not enable Edge"
    );
    assert_eq!(requests.load(Ordering::SeqCst), 0);
    runtime.shutdown().await;
    edge_task.abort();
}

#[tokio::test]
async fn explicit_dev_bearer_keeps_online_routing_enabled() {
    let dir = tempfile::tempdir().unwrap();
    let config = config(
        dir.path(),
        "http://127.0.0.1:1".into(),
        None,
        Some("dev-user@dev-org"),
    );
    let auth = Engine::build_auth(&config).await;
    let scope = Engine::initial_workspace_scope(&auth);
    let profile = Engine::resolve_profile(&config, &auth, scope)
        .unwrap()
        .expect("development profile is ready");

    let runtime = Engine::assemble_runtime(&config, auth, profile)
        .await
        .unwrap();

    assert_eq!(runtime.workspace_scope(), WorkspaceScope::Development);
    assert!(runtime.core().links().is_some());
    assert!(dir.path().join("orgs/dev-org/dev-user").is_dir());
    runtime.shutdown().await;
}

#[tokio::test]
async fn headless_stop_rpc_drains_the_daemon_and_releases_ipc() {
    assert_headless_stop(false).await;
}

#[tokio::test]
async fn headless_stop_for_update_rejects_wrong_pid_and_drains_the_daemon() {
    assert_headless_stop(true).await;
}

async fn assert_headless_stop(update: bool) {
    let dir = tempfile::tempdir().unwrap();
    let port = {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        listener.local_addr().unwrap().port()
    };
    let mut engine_config = config(
        dir.path(),
        "http://127.0.0.1:1".into(),
        Some("client_test"),
        None,
    );
    engine_config.ipc_port = port;
    let daemon = tokio::spawn(Engine::new(engine_config).run());

    let token_path = ipc_token_path(dir.path(), port);
    let token = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if let Ok(raw) = std::fs::read_to_string(&token_path) {
                let t = raw.trim().to_string();
                if !t.is_empty() {
                    break t;
                }
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("headless IPC token file was not written");

    assert!(
        connect_ws(&format!("ws://127.0.0.1:{port}")).await.is_err(),
        "unauthenticated IPC dial must be rejected"
    );

    let client = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if let Ok(client) =
                connect_ws_with_bearer(&format!("ws://127.0.0.1:{port}"), Some(&token)).await
            {
                break client;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("headless IPC did not start");

    let (method, params, expected) = if update {
        // An unrelated engine on the configured port must not be stopped.
        assert!(
            client
                .call(
                    methods::STOP_ENGINE_FOR_UPDATE,
                    serde_json::json!({ "pid": 0 })
                )
                .await
                .is_err()
        );
        let pid = serde_json::json!({ "pid": std::process::id() });
        (methods::STOP_ENGINE_FOR_UPDATE, pid.clone(), pid)
    } else {
        (
            methods::STOP_ENGINE,
            serde_json::json!({}),
            serde_json::json!({ "ok": true }),
        )
    };
    assert_eq!(client.call(method, params).await.unwrap(), expected);
    tokio::time::timeout(std::time::Duration::from_secs(5), daemon)
        .await
        .expect("headless engine did not stop")
        .expect("headless task panicked")
        .expect("headless shutdown failed");

    tokio::net::TcpListener::bind(("127.0.0.1", port))
        .await
        .expect("headless IPC port remained occupied after shutdown");
}

#[tokio::test]
async fn headless_sign_out_closes_joined_edge_rooms_and_stops_daemon() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("session.json"),
        r#"{"refreshToken":"still-valid","user":{"id":"user_1","email":"u@example.com"},"orgId":"org_1"}"#,
    )
    .unwrap();
    let edge = DaemonEdge::start().await;
    let port = {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        listener.local_addr().unwrap().port()
    };
    let mut engine_config = config(dir.path(), edge.url.clone(), Some("client_test"), None);
    engine_config.ipc_port = port;
    let daemon = tokio::spawn(Engine::new(engine_config).run());

    let token_path = ipc_token_path(dir.path(), port);
    let token = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if let Ok(raw) = std::fs::read_to_string(&token_path) {
                let t = raw.trim().to_string();
                if !t.is_empty() {
                    break t;
                }
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("headless IPC token file was not written");

    let client = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if let Ok(client) =
                connect_ws_with_bearer(&format!("ws://127.0.0.1:{port}"), Some(&token)).await
            {
                break client;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("headless IPC did not start");
    wait_until(
        || edge.active_matching("/registry/") > 0,
        "registry room did not connect",
    )
    .await;
    wait_until(
        || edge.active_matching("/device/") > 0,
        "device relay did not connect",
    )
    .await;

    assert_eq!(
        client
            .call(methods::SIGN_OUT, serde_json::json!({}))
            .await
            .expect("SignOut reply must reach the caller before IPC closes"),
        serde_json::json!({ "ok": true })
    );
    tokio::time::timeout(std::time::Duration::from_secs(5), daemon)
        .await
        .expect("headless engine did not stop after sign-out")
        .expect("headless task panicked")
        .expect("headless shutdown failed");
    wait_until(
        || edge.active_total() == 0,
        "authenticated Edge sockets survived daemon sign-out",
    )
    .await;

    tokio::net::TcpListener::bind(("127.0.0.1", port))
        .await
        .expect("headless IPC port remained occupied after sign-out");
}

async fn connect_desktop(config: &EngineConfig) -> harness_rpc::RpcClient {
    let path = ipc_token_path(&config.data_dir, config.ipc_port);
    let url = format!("ws://127.0.0.1:{}", config.ipc_port);
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            // A replacement daemon can rotate the token on the same port.
            if let Ok(token) = std::fs::read_to_string(&path)
                && let Ok(client) = connect_ws_with_bearer(&url, Some(token.trim())).await
            {
                return client;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("headless IPC did not start")
}

#[tokio::test]
async fn manual_workspace_sync_refreshes_the_open_sidebar() {
    use serde_json::json;
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("session.json"),
        r#"{"refreshToken":"still-valid","user":{"id":"user_1","email":"u@example.com"},"orgId":"org_1"}"#,
    )
    .unwrap();
    let edge = DaemonEdge::start().await;
    let mut engine_config = config(dir.path(), edge.url.clone(), Some("client_test"), None);
    engine_config.ipc_port = {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        listener.local_addr().unwrap().port()
    };
    let daemon = tokio::spawn(Engine::new(engine_config.clone()).run());
    let client = connect_desktop(&engine_config).await;
    let info = client.call(methods::ENGINE_INFO, json!({})).await.unwrap();
    assert_eq!(info["workspaceScope"], "synced");

    // Both bootstrap requests must have taken their empty snapshots before
    // we add the chat. The edge never broadcasts it on the live socket.
    let deadline = std::time::Duration::from_secs(5);
    let mut chats = client
        .subscribe(methods::WATCH_CHATS, json!({}))
        .await
        .unwrap();
    tokio::time::timeout(deadline, async {
        assert_eq!(chats.recv().await.unwrap(), json!([]));
        loop {
            let status = client.call(methods::SYNC_STATUS, json!({})).await.unwrap();
            if status["workspace"]["connected"] == true && edge.registry.lock().unwrap().pulled {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("registry bootstrap did not finish");

    edge.registry.lock().unwrap().rows = vec![
        json!({"kind":"spaces", "id":"orchard", "seq":1, "fields":{
            "id":"orchard", "deviceId":"other-mac", "name":"Orchard",
            "path":"/demo/orchard", "createdAt":1000, "gitDetected":false
        }}),
        json!({"kind":"chats", "id":"pears", "seq":2, "fields":{
            "id":"pears", "deviceId":"other-mac", "spaceId":"orchard",
            "title":"Pick pears", "createdAt":1000, "archived":false
        }}),
    ];
    tokio::time::timeout(deadline, async {
        client.call("SyncWorkspaceNow", json!({})).await.unwrap();
        loop {
            let rows = chats
                .recv()
                .await
                .expect("sidebar watch closed during sync");
            if let Some(chat) = rows
                .as_array()
                .unwrap()
                .iter()
                .find(|row| row["id"] == "pears")
            {
                assert_eq!(chat["title"], "Pick pears");
                assert_eq!(chat["deviceId"], "other-mac");
                break;
            }
        }
    })
    .await
    .expect("SyncWorkspaceNow never delivered the new chat to the original watch");
    let status = client
        .call(methods::SYNC_STATUS, json!({"workspaceOnly": true}))
        .await
        .unwrap();
    assert!(
        status["workspace"]["lastSyncMs"]
            .as_u64()
            .is_some_and(|ms| ms > 0)
    );
    assert!(status.get("chats").is_none());

    // Keep the already-synced socket open but reject new HTTP traffic. A
    // sticky handshake or liveness probe cannot confirm this refresh.
    edge.offline.store(true, Ordering::SeqCst);
    let failed = tokio::time::timeout(deadline, client.call("SyncWorkspaceNow", json!({})))
        .await
        .expect("failed pull did not return");
    assert!(matches!(failed, Err(harness_rpc::RpcError::Failed(_))));
    edge.offline.store(false, Ordering::SeqCst);
    let retried = client.call("SyncWorkspaceNow", json!({})).await.unwrap();
    assert_eq!(retried["workspace"]["synced"], true);
    assert!(retried["workspace"]["lastSyncMs"].as_i64().unwrap() > 0);

    client.call(methods::STOP_ENGINE, json!({})).await.unwrap();
    tokio::time::timeout(deadline, daemon)
        .await
        .expect("headless engine did not stop")
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn manual_workspace_sync_refuses_a_local_profile() {
    let dir = tempfile::tempdir().unwrap();
    let (url, requests, edge_task) = rejecting_edge().await;
    let config = config(dir.path(), url, Some("client_test"), None);
    let auth = Engine::build_auth(&config).await;
    let scope = Engine::initial_workspace_scope(&auth);
    assert_eq!(scope, WorkspaceScope::Local);
    let profile = Engine::resolve_profile(&config, &auth, scope)
        .unwrap()
        .unwrap();
    let runtime = Engine::assemble_runtime(&config, auth, profile)
        .await
        .unwrap();
    let client = memory_client(runtime.core().rpc_service());
    let error = client
        .call("SyncWorkspaceNow", serde_json::json!({}))
        .await
        .unwrap_err();
    assert!(
        matches!(error, harness_rpc::RpcError::Failed(_)),
        "{error:?}"
    );
    assert_eq!(requests.load(Ordering::SeqCst), 0);
    runtime.shutdown().await;
    edge_task.abort();
}

#[tokio::test]
async fn signing_in_from_a_local_runtime_stops_it_so_a_synced_engine_can_start() {
    use serde_json::json;
    let dir = tempfile::tempdir().unwrap();
    let edge = DaemonEdge::with_registry_rows(vec![
        json!({"kind":"spaces", "id":"garden", "seq":1, "fields":{
            "id":"garden", "deviceId":"other-mac", "name":"Garden",
            "path":"/demo/garden", "createdAt":1000, "gitDetected":false
        }}),
        json!({"kind":"chats", "id":"seeds", "seq":2, "fields":{
            "id":"seeds", "deviceId":"other-mac", "spaceId":"garden",
            "title":"Plan the garden", "createdAt":1000, "archived":false
        }}),
    ])
    .await;
    let port = {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        listener.local_addr().unwrap().port()
    };
    let mut engine_config = config(dir.path(), edge.url.clone(), Some("client_test"), None);
    engine_config.ipc_port = port;
    let daemon = tokio::spawn(Engine::new(engine_config.clone()).run());
    let client = connect_desktop(&engine_config).await;

    // A clean signed-out install boots the local profile; no Edge traffic.
    let info = client
        .call(methods::ENGINE_INFO, serde_json::json!({}))
        .await
        .unwrap();
    assert_eq!(info["workspaceScope"], "local");
    assert_eq!(edge.active_total(), 0);

    let started = client
        .call(methods::SIGN_IN_HEADLESS, serde_json::json!({}))
        .await
        .expect("headless sign-in starts");
    let url = started["url"].as_str().expect("sign-in URL");
    let state = url
        .split_once("state=")
        .and_then(|(_, rest)| rest.split('&').next())
        .expect("state in the authorize URL");
    assert_eq!(
        client
            .call(
                methods::COMPLETE_SIGN_IN,
                serde_json::json!({ "code": format!("{state}.code") })
            )
            .await
            .expect("sign-in completes"),
        serde_json::json!({ "ok": true })
    );

    // The local runtime has no Edge config, so it hands over: a fresh engine
    // built from the stored session boots the synced profile and joins rooms.
    tokio::time::timeout(std::time::Duration::from_secs(5), daemon)
        .await
        .expect("local runtime must stop after sign-in")
        .expect("headless task panicked")
        .expect("headless shutdown failed");
    let auth = Engine::build_auth(&engine_config).await;
    assert_eq!(
        Engine::initial_workspace_scope(&auth),
        WorkspaceScope::Synced
    );
    drop(auth);
    drop(client);

    // Model the supervisor relaunch on the same port and data directory. A
    // stored login alone doesn't guarantee the sidebar sees any remote rows.
    let replacement = tokio::spawn(Engine::new(engine_config.clone()).run());
    let client = connect_desktop(&engine_config).await;
    let info = client.call(methods::ENGINE_INFO, json!({})).await.unwrap();
    assert_eq!(info["workspaceScope"], "synced");
    for (method, id) in [
        (methods::WATCH_SPACES, "garden"),
        (methods::WATCH_CHATS, "seeds"),
    ] {
        let mut snapshots = client.subscribe(method, json!({})).await.unwrap();
        let row = tokio::time::timeout(std::time::Duration::from_secs(5), async {
            loop {
                let rows = snapshots.recv().await.expect("sidebar watch closed");
                if let Some(row) = rows.as_array().unwrap().iter().find(|row| row["id"] == id) {
                    return row.clone();
                }
            }
        })
        .await
        .unwrap_or_else(|_| panic!("{method} never delivered {id}"));
        assert_eq!(row["deviceId"], "other-mac");
        if method == methods::WATCH_CHATS {
            assert_eq!(row["title"], "Plan the garden");
            assert_eq!(row["spaceId"], "garden");
        }
    }
    assert!(edge.active_matching("/registry/org_1/") > 0);
    client.call(methods::STOP_ENGINE, json!({})).await.unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(5), replacement)
        .await
        .expect("replacement engine did not stop")
        .unwrap()
        .unwrap();
}

/// Replacing a synced/online runtime must be a real ownership boundary: after
/// `shutdown()` returns, no worker may send another Edge request (updater,
/// room joins), and dropping the runtime must actually free
/// the engine graph — the sessions ⇄ doc-host cycle and the strong-`self`
/// worker loops previously kept a replaced runtime alive and polling forever.
#[tokio::test]
async fn online_runtime_shutdown_stops_edge_workers_and_retires_the_graph() {
    let dir = tempfile::tempdir().unwrap();
    let (edge_url, requests, edge_task) = rejecting_edge().await;
    let config = config(dir.path(), edge_url, None, Some("dev-user@dev-org"));
    let auth = Engine::build_auth(&config).await;
    let scope = Engine::initial_workspace_scope(&auth);
    let profile = Engine::resolve_profile(&config, &auth, scope)
        .unwrap()
        .expect("development profile is ready");

    let runtime = Engine::assemble_runtime(&config, auth, profile)
        .await
        .unwrap();
    let retired = runtime.core().doc_host.retirement_probe();

    // Live traffic proof: the woken release checker (and the room joins) must
    // be hitting the counting edge before the boundary is exercised.
    if let Some(updater) = runtime.core().updater() {
        updater.check_now();
    }
    wait_until(
        || requests.load(Ordering::SeqCst) >= 2,
        "edge workers never produced traffic before shutdown",
    )
    .await;

    tokio::time::timeout(std::time::Duration::from_secs(30), runtime.shutdown())
        .await
        .expect("shutdown never returned — an Edge worker did not join");
    let after = requests.load(Ordering::SeqCst);
    drop(runtime);

    wait_until(
        &*retired,
        "engine graph still reachable after shutdown + drop",
    )
    .await;
    // Long enough to cover a couple of worker retry periods: a surviving
    // Edge worker loop would land another request in this window.
    tokio::time::sleep(std::time::Duration::from_millis(2500)).await;
    assert_eq!(
        requests.load(Ordering::SeqCst),
        after,
        "edge received requests after shutdown returned"
    );
    edge_task.abort();
}

//! Host-relay admission: remote control is off until the user opts in on
//! personal computers, enabled in memory for headless cloud sandboxes, and
//! drains parked remote work once turned on.
//!
//! `relay_rpc_refuses_queue_command_until_remote_control_is_on` fails on
//! pre-#179 main, while `sandbox_runtime_admits_remote_commands_and_relay_actions_while_blocking_local_only`,
//! `enabling_remote_control_drains_previously_parked_remote_commands`, and
//! `relay_upload_commit_with_device_id_is_admitted_for_approved_caller` fail on
//! pre-fix `main` (`e9e410fa`). The Allow once, unidentified-caller and
//! refusal-text tests fail on `6f978f72`; each says how.

#![allow(clippy::result_large_err)]

#[path = "support/direct_controls.rs"]
mod direct_controls;

use direct_controls::{ACCOUNT, HOST, ORG, Peer, assemble_host, resolve, unary, with_stub};

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use futures::{SinkExt, StreamExt};
use serde_json::json;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::mpsc;
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tokio_tungstenite::tungstenite::handshake::server::{
    Request as WsRequest, Response as WsResponse,
};

use harness_engine::auth::sandbox_sign_in;
use harness_engine::{
    Auth, AuthConfig, Engine, EngineConfig, EngineCore, HarnessRegistry, RelayRpc,
};
use harness_proto::{HarnessId, WorkspaceScope};
use harness_rpc::{
    DeviceFrameHeader, LinkCache, LinkCacheConfig, RpcError, RpcReply, RpcService, StaticToken,
    decode_device_frame, encode_device_frame, methods,
};

struct Inner;

#[async_trait]
impl RpcService for Inner {
    async fn handle(&self, method: &str, _params: serde_json::Value) -> Result<RpcReply, RpcError> {
        RpcReply::value(&json!({ "method": method }))
    }
}

fn stub_host(path: &std::path::Path) -> (EngineCore, Arc<dyn RpcService>) {
    let core = assemble_host(path, ACCOUNT, ORG, HOST);
    let relay = with_stub(&core, Arc::new(Inner));
    (core, relay)
}

#[tokio::test]
async fn relay_rpc_refuses_queue_command_until_remote_control_is_on() {
    let dir = tempfile::tempdir().unwrap();
    let (core, relay) = stub_host(dir.path());
    let registry = &core.registry;
    let admin = core.rpc_service();
    let phone = Peer::new("phone-1", 1);
    assert!(
        !registry.remote_control(),
        "a fresh computer must not be a remotely driven host"
    );
    let err = unary(relay.as_ref(), methods::QUEUE_COMMAND, json!({}))
        .await
        .expect_err("QueueCommand over the relay must fail while remote control is off");
    assert!(err.to_string().contains("Remote control is off"), "{err}");

    let probe = unary(relay.as_ref(), methods::GET_REMOTE_CONTROL, json!({}))
        .await
        .expect("GetRemoteControl is a probe");
    assert_eq!(probe["method"], methods::GET_REMOTE_CONTROL);

    registry.set_remote_control(true);
    phone.pair(admin.as_ref(), relay.as_ref()).await;
    let parked = phone
        .call(relay.as_ref(), methods::QUEUE_COMMAND, json!({}))
        .await
        .expect_err("first verified QueueCommand needs local approval");
    assert!(parked.to_string().contains("needs approval"), "{parked}");
    let pending = registry.pending_remote_approvals();
    assert_eq!(pending.len(), 1);
    resolve(admin.as_ref(), &pending[0].id, true, true)
        .await
        .unwrap();
    let queued = phone
        .call(relay.as_ref(), methods::QUEUE_COMMAND, json!({}))
        .await
        .expect("QueueCommand is served once this binding is approved");
    assert_eq!(queued["method"], methods::QUEUE_COMMAND);
    core.shutdown().await;
}

/// Synthetic `ApplyCheckoutGitAction` input. The legacy caller label is
/// still tolerated as input, never as consent or proof.
fn git_commit_params(device: &str, message: &str) -> serde_json::Value {
    json!({
        "relayDeviceId": device,
        "chatId": "chat-synthetic",
        "checkoutId": "checkout-synthetic",
        "expectedChecksum": "checksum-synthetic",
        "action": { "kind": "commit", "message": message },
        "targetDeviceId": HOST,
    })
}

/// The owner's report: "Allow once" on a parked relayed action granted
/// nothing, so the retry was refused with the same text.
#[tokio::test]
async fn allow_once_admits_the_same_devices_retry_exactly_once() {
    let dir = tempfile::tempdir().unwrap();
    let (core, relay) = stub_host(dir.path());
    core.registry.set_remote_control(true);
    let phone = Peer::new("phone-1", 1);
    phone
        .pair(core.rpc_service().as_ref(), relay.as_ref())
        .await;
    let params = git_commit_params(&phone.id, "synthetic commit");
    let git = methods::APPLY_CHECKOUT_GIT_ACTION;
    park_and_allow_once(&core, relay.as_ref(), &phone, git, params.clone()).await;
    assert!(core.registry.pending_remote_approvals().is_empty());

    let admitted = phone
        .call(relay.as_ref(), git, params.clone())
        .await
        .expect("Allow once admits the same binding's fresh retry of the same action");
    assert_eq!(admitted["method"], git);
    phone
        .call(relay.as_ref(), git, params)
        .await
        .expect_err("Allow once is spent by the first retry");
    assert!(
        !core.registry.remote_device_approved(&phone.id),
        "Allow once must not approve chat2"
    );
    core.shutdown().await;
}

async fn park_and_allow_once(
    core: &EngineCore,
    relay: &dyn RpcService,
    peer: &Peer,
    method: &str,
    params: serde_json::Value,
) {
    let err = peer
        .call(relay, method, params)
        .await
        .expect_err("an unapproved device's first verified action parks");
    assert!(err.to_string().contains("needs approval"), "{err}");
    let pending = core.registry.pending_remote_approvals();
    assert_eq!(pending.len(), 1, "{pending:?}");
    assert!(pending[0].allow_once, "{pending:?}");
    resolve(core.rpc_service().as_ref(), &pending[0].id, true, false)
        .await
        .unwrap();
}

fn without_caller(mut params: serde_json::Value) -> serde_json::Value {
    params.as_object_mut().unwrap().remove("relayDeviceId");
    params
}

#[tokio::test]
async fn allow_once_admits_no_other_device_method_request_or_local_only_action() {
    let dir = tempfile::tempdir().unwrap();
    let (core, relay) = stub_host(dir.path());
    core.registry.set_remote_control(true);
    let phone = Peer::new("phone-1", 1);
    let other = Peer::new("phone-2", 2);
    let admin = core.rpc_service();
    phone.pair(admin.as_ref(), relay.as_ref()).await;
    other.pair(admin.as_ref(), relay.as_ref()).await;
    let git = methods::APPLY_CHECKOUT_GIT_ACTION;
    let params = git_commit_params(&phone.id, "synthetic commit");
    park_and_allow_once(&core, relay.as_ref(), &phone, git, params.clone()).await;

    let other_device = other
        .call(relay.as_ref(), git, params.clone())
        .await
        .expect_err("another verified device's identical request, claiming the approved label");
    assert!(
        other_device.to_string().contains("needs approval"),
        "{other_device}"
    );
    let other_method = phone.call(
        relay.as_ref(),
        methods::DISCARD_WORKING_TREE,
        json!({"chatId": "chat-synthetic", "checkoutId": "checkout-synthetic", "expectedChecksum": "checksum-synthetic"}),
    ).await.expect_err("another gated method from the same device");
    assert!(
        other_method.to_string().contains("needs approval"),
        "{other_method}"
    );
    let other_request = phone
        .call(
            relay.as_ref(),
            git,
            git_commit_params(&phone.id, "a different message"),
        )
        .await
        .expect_err("the same method with different params");
    assert!(
        other_request.to_string().contains("needs approval"),
        "{other_request}"
    );
    for method in [
        methods::SET_AUTONOMY,
        methods::SET_REMOTE_CONTROL,
        methods::APPROVE_REMOTE_ACTION,
        methods::APPLY_UPDATE,
    ] {
        let err = phone
            .call(relay.as_ref(), method, params.clone())
            .await
            .expect_err(method);
        let text = err.to_string();
        assert!(
            text.contains("only be done on the computer") || text.contains("not forwardable"),
            "{method}: {err}"
        );
    }
    assert!(!core.registry.remote_device_approved(&phone.id));

    // None of those spent it: the approved request still goes through, once.
    phone
        .call(relay.as_ref(), git, params.clone())
        .await
        .expect("the approved request is still admitted");
    phone
        .call(relay.as_ref(), git, params)
        .await
        .expect_err("and only once");
    core.shutdown().await;
}

#[tokio::test(start_paused = true)]
async fn allow_once_is_withdrawn_when_remote_control_goes_off_and_expires() {
    let dir = tempfile::tempdir().unwrap();
    let (core, relay) = stub_host(dir.path());
    let registry = &core.registry;
    registry.set_remote_control(true);
    let phone = Peer::new("phone-1", 1);
    let admin = core.rpc_service();
    phone.pair(admin.as_ref(), relay.as_ref()).await;
    let git = methods::APPLY_CHECKOUT_GIT_ACTION;
    let params = git_commit_params(&phone.id, "synthetic commit");

    park_and_allow_once(&core, relay.as_ref(), &phone, git, params.clone()).await;
    let proof = phone.action(relay.as_ref(), git, &params).await;
    registry.set_remote_control(false);
    let off = direct_controls::submit(relay.as_ref(), &proof)
        .await
        .err()
        .expect("off denies even a signed retry");
    assert!(off.to_string().contains("Remote control is off"), "{off}");
    registry.set_remote_control(true);
    park_and_allow_once(&core, relay.as_ref(), &phone, git, params.clone()).await;

    // The fresh retry still fails once the older grant reaches its lifetime.
    tokio::time::advance(harness_rpc::RELAY_ALLOW_ONCE_TTL).await;
    park_and_allow_once(&core, relay.as_ref(), &phone, git, params.clone()).await;
    tokio::time::advance(harness_rpc::RELAY_ALLOW_ONCE_TTL / 2).await;
    phone
        .call(relay.as_ref(), git, params)
        .await
        .expect("a grant within its lifetime remains usable");
    core.shutdown().await;
}

#[tokio::test]
async fn always_allow_still_persists_and_deny_still_denies() {
    let dir = tempfile::tempdir().unwrap();
    let (core, relay) = stub_host(dir.path());
    core.registry.set_remote_control(true);
    let git = methods::APPLY_CHECKOUT_GIT_ACTION;
    let denied = Peer::new("phone-2", 2);
    let phone = Peer::new("phone-1", 1);
    let admin = core.rpc_service();
    denied.pair(admin.as_ref(), relay.as_ref()).await;
    phone.pair(admin.as_ref(), relay.as_ref()).await;

    let rejected = git_commit_params(&denied.id, "synthetic commit");
    denied
        .call(relay.as_ref(), git, rejected.clone())
        .await
        .expect_err("parks");
    let pending = core.registry.pending_remote_approvals();
    resolve(admin.as_ref(), &pending[0].id, false, false)
        .await
        .unwrap();
    denied
        .call(relay.as_ref(), git, rejected.clone())
        .await
        .expect_err("Deny admits nothing");

    let params = git_commit_params(&phone.id, "synthetic commit");
    phone
        .call(relay.as_ref(), git, params.clone())
        .await
        .expect_err("parks");
    let pending = core.registry.pending_remote_approvals();
    let item = pending
        .iter()
        .find(|p| p.device_id == phone.id)
        .expect("phone-1 parked");
    resolve(admin.as_ref(), &item.id, true, true).await.unwrap();
    for message in ["synthetic commit", "another synthetic commit"] {
        phone
            .call(relay.as_ref(), git, git_commit_params(&phone.id, message))
            .await
            .expect("Always allow admits the binding's signed requests");
    }
    core.shutdown().await;
    drop(core);
    let (reloaded, relay) = stub_host(dir.path());
    phone
        .call(relay.as_ref(), git, params)
        .await
        .expect("verified consent persisted");
    denied
        .call(relay.as_ref(), git, rejected)
        .await
        .expect_err("Deny did not persist consent");
    assert!(!reloaded.registry.remote_device_approved(&phone.id));
    assert!(!reloaded.registry.remote_device_approved(&denied.id));
    reloaded.shutdown().await;
}

#[tokio::test]
async fn a_request_naming_no_device_is_refused_and_parks_nothing() {
    let registry = Arc::new(HarnessRegistry::new());
    registry.set_remote_control(true);
    let client = harness_rpc::memory_client(RelayRpc::wrap(Arc::new(Inner), registry.clone()));
    for params in [
        without_caller(git_commit_params("x", "synthetic commit")),
        git_commit_params("unknown", "synthetic commit"),
    ] {
        let err = client
            .call(methods::APPLY_CHECKOUT_GIT_ACTION, params)
            .await
            .expect_err("an unidentified caller is refused");
        assert!(err.to_string().contains("pairing required"), "{err}");
    }
    assert!(registry.pending_remote_approvals().is_empty());
}

#[tokio::test]
async fn each_refusal_names_its_case_the_host_and_the_device() {
    let dir = tempfile::tempdir().unwrap();
    let core = assemble_host(dir.path(), ACCOUNT, ORG, HOST);
    let registry = &core.registry;
    let names: harness_engine::DeviceNames = Arc::new(|id| match id {
        HOST => Some("Studio Mac".into()),
        "phone-1" => Some("Pocket".into()),
        _ => None,
    });
    let relay = RelayRpc::wrap_named(Arc::new(Inner), registry.clone(), HOST, names);
    let git = methods::APPLY_CHECKOUT_GIT_ACTION;
    let err = |e: RpcError| match e {
        RpcError::Failed(text) => text,
        other => panic!("unexpected {other:?}"),
    };
    let off = err(
        unary(relay.as_ref(), git, git_commit_params("phone-1", "m"))
            .await
            .unwrap_err(),
    );
    assert_eq!(
        off,
        "Remote control is off on Studio Mac. On Studio Mac, turn on Settings → Devices → Allow remote control, then try again."
    );
    registry.set_remote_control(true);
    let phone = Peer::new("phone-1", 1);
    let other = Peer::new("phone-9", 9);
    let admin = core.rpc_service();
    phone.pair(admin.as_ref(), relay.as_ref()).await;
    other.pair(admin.as_ref(), relay.as_ref()).await;
    let needs = err(phone
        .call(relay.as_ref(), git, git_commit_params(&phone.id, "m"))
        .await
        .unwrap_err());
    assert_eq!(
        needs,
        "This action from Pocket needs approval on Studio Mac. On Studio Mac, open Settings → Devices and choose Allow once or Always allow, then try again."
    );
    let terminal = err(phone
        .call(
            relay.as_ref(),
            methods::WRITE_TERMINAL,
            json!({ "terminalId": "t1", "data": "synthetic" }),
        )
        .await
        .unwrap_err());
    assert_eq!(
        terminal,
        "This action from Pocket needs approval on Studio Mac. On Studio Mac, open Settings → Devices and choose Always allow, then try again."
    );
    let unnamed = err(other
        .call(relay.as_ref(), git, git_commit_params(&other.id, "m"))
        .await
        .unwrap_err());
    assert!(
        unnamed.starts_with("This action from this device needs approval on Studio Mac."),
        "{unnamed}"
    );
    let unidentified = err(unary(
        relay.as_ref(),
        git,
        without_caller(git_commit_params("x", "m")),
    )
    .await
    .unwrap_err());
    assert_eq!(
        unidentified,
        "Direct control pairing required. On Studio Mac, open Settings → Devices → Pair a device, then try again."
    );

    let pending = registry.pending_remote_approvals();
    let git_row = pending
        .iter()
        .find(|p| p.device_id == phone.id && p.method.as_deref() == Some(git))
        .expect("git row");
    assert_eq!(
        git_row.summary,
        "ApplyCheckoutGitAction from Pocket (phone-1)"
    );
    assert!(git_row.allow_once);
    let terminal_row = pending
        .iter()
        .find(|p| p.method.as_deref() == Some(methods::WRITE_TERMINAL))
        .expect("terminal row");
    assert!(
        !terminal_row.allow_once,
        "Allow once can't cover a terminal"
    );
    core.shutdown().await;
}

#[tokio::test]
async fn relay_rpc_never_lets_the_edge_flip_the_gate() {
    let registry = Arc::new(HarnessRegistry::new());
    registry.set_remote_control(true);
    let client = harness_rpc::memory_client(RelayRpc::wrap(Arc::new(Inner), registry.clone()));
    let err = client
        .call(methods::SET_REMOTE_CONTROL, json!({ "enabled": true }))
        .await
        .expect_err("SetRemoteControl must stay on local IPC");
    assert!(
        err.to_string().contains("only be done on the computer"),
        "{err}"
    );
    assert!(registry.remote_control());
}

#[tokio::test]
async fn local_ipc_can_change_remote_control() {
    let dir = tempfile::tempdir().expect("tempdir");
    let core = harness_engine::EngineCore::assemble(
        dir.path(),
        Arc::new(HarnessRegistry::new()),
        harness_proto::HarnessId::Mock,
        None,
    )
    .expect("engine assembles");
    let client = harness_rpc::memory_client(core.rpc_service());
    let before = client
        .call(methods::GET_REMOTE_CONTROL, json!({}))
        .await
        .expect("GetRemoteControl");
    assert_eq!(before, json!({ "enabled": false }));
    let after = client
        .call(methods::SET_REMOTE_CONTROL, json!({ "enabled": true }))
        .await
        .expect("SetRemoteControl on local IPC");
    assert_eq!(after, json!({ "enabled": true }));
    assert!(core.registry.remote_control());
    let rejected = client
        .call(
            methods::SET_REMOTE_CONTROL,
            json!({ "enabled": false, "targetDeviceId": "some-other-computer" }),
        )
        .await
        .expect_err("SetRemoteControl must not retarget another device");
    assert!(
        rejected
            .to_string()
            .contains("only be done on the computer"),
        "{rejected}"
    );
    assert!(core.registry.remote_control());
    core.shutdown().await;
}

#[tokio::test]
async fn relay_rpc_never_admits_autonomy_or_updates() {
    let registry = Arc::new(HarnessRegistry::new());
    registry.set_remote_control(true);
    registry.approve_remote_device("phone-1");
    let client = harness_rpc::memory_client(RelayRpc::wrap(Arc::new(Inner), registry.clone()));
    for method in [
        methods::SET_AUTONOMY,
        methods::APPLY_UPDATE,
        methods::APPLY_HARNESS_UPDATE,
        methods::SET_E2EE,
    ] {
        let err = client
            .call(method, json!({ "relayDeviceId": "phone-1" }))
            .await
            .expect_err(method);
        assert!(
            err.to_string().contains("only be done on the computer"),
            "{method}: {err}"
        );
    }
}

#[tokio::test]
async fn remote_chat2_run_parks_until_opt_in_or_approval() {
    use harness_doc::{SessionCommandEntry, SessionCommandPayload, SessionCommandStatus};
    use harness_proto::{HarnessId, RunRequest, SandboxLevel};

    let dir = tempfile::tempdir().expect("tempdir");
    let core = harness_engine::EngineCore::assemble(
        dir.path(),
        Arc::new(HarnessRegistry::new()),
        HarnessId::Mock,
        None,
    )
    .expect("engine assembles");
    let chat = "remote-park";
    let handle = core.doc_host.open(chat).expect("open");
    handle
        .doc()
        .queue_command(&SessionCommandEntry {
            id: "phone-run".into(),
            payload: SessionCommandPayload::Run {
                request: RunRequest {
                    turn_origin: Default::default(),
                    prompt: "list the files".into(),
                    harness: Some(HarnessId::Mock),
                    model: None,
                    reasoning: None,
                    model_options: Default::default(),
                    cwd: dir.path().to_string_lossy().into(),
                    sandbox: SandboxLevel::WorkspaceWrite,
                    auto_approve: true,
                    attachments: Vec::new(),
                    worktree: None,
                    resume: None,
                    prompt_quotes: Vec::new(),
                },
                message_id: "m1".into(),
            },
            issued_by: "phone".into(),
            issued_at: chrono::Utc::now().timestamp_millis(),
            based_on: None,
            expires_at: None,
            status: SessionCommandStatus::Pending,
            resolution: None,
        })
        .expect("queue");
    core.doc_host.drain_commands(&handle).await;
    let commands = handle.doc().read_commands().expect("commands");
    assert_eq!(commands[0].status, SessionCommandStatus::Pending);
    assert!(
        !core.registry.pending_remote_approvals().is_empty(),
        "the host must park a remote Run while remote control is off"
    );

    core.registry.set_remote_control(true);
    core.doc_host.drain_commands(&handle).await;
    let after = handle.doc().read_commands().expect("commands");
    assert_ne!(
        after[0].status,
        SessionCommandStatus::Pending,
        "opting in lets the iOS composer drain"
    );
    core.shutdown().await;
}

#[tokio::test]
async fn local_ipc_exposes_device_identity_and_e2ee_flag() {
    let dir = tempfile::tempdir().expect("tempdir");
    let core = harness_engine::EngineCore::assemble(
        dir.path(),
        Arc::new(HarnessRegistry::new()),
        harness_proto::HarnessId::Mock,
        None,
    )
    .expect("engine assembles");
    let client = harness_rpc::memory_client(core.rpc_service());
    let identity = client
        .call(methods::GET_DEVICE_IDENTITY, json!({}))
        .await
        .expect("GetDeviceIdentity");
    assert_eq!(identity["deviceId"], core.doc_host.device_id());
    assert!(identity["verifyingKey"].as_str().unwrap().len() > 20);
    assert!(identity["ecdhPublic"].as_str().unwrap().len() > 20);
    let e2ee = client
        .call(methods::GET_E2EE, json!({}))
        .await
        .expect("GetE2ee");
    assert_eq!(e2ee, json!({ "enabled": false }));
    let after = client
        .call(methods::SET_E2EE, json!({ "enabled": true }))
        .await
        .expect("SetE2ee on local IPC");
    assert_eq!(after, json!({ "enabled": true }));
    core.shutdown().await;
}

async fn start_sandbox_auth_edge() -> (String, tokio::task::JoinHandle<()>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind edge");
    let url = format!("http://{}", listener.local_addr().expect("addr"));
    let task = tokio::spawn(async move {
        loop {
            let Ok((mut stream, _)) = listener.accept().await else {
                return;
            };
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let mut len = 0;
                let head = loop {
                    let n = stream.read(&mut buf[len..]).await.unwrap_or(0);
                    if n == 0 {
                        return;
                    }
                    len += n;
                    let text = String::from_utf8_lossy(&buf[..len]).to_string();
                    if let Some((head, _)) = text.split_once("\r\n\r\n") {
                        break head.to_string();
                    }
                };
                let path = head.split_whitespace().nth(1).unwrap_or("");
                let (status, payload) = if path == "/auth/sandbox" {
                    (
                        "200 OK",
                        json!({
                            "user": { "id": "42", "email": "sandbox@example.test" },
                            "orgId": "user-42",
                            "accessToken": "e30.eyJzdWIiOiI0MiIsImV4cCI6OTk5OTk5OTk5OX0.sig",
                        })
                        .to_string(),
                    )
                } else {
                    ("404 Not Found", "{}".to_string())
                };
                let reply = format!(
                    "HTTP/1.1 {status}\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{payload}",
                    payload.len()
                );
                let _ = stream.write_all(reply.as_bytes()).await;
            });
        }
    });
    (url, task)
}

#[derive(Default)]
struct RelayRoomState {
    host: Option<mpsc::UnboundedSender<Vec<u8>>>,
    clients: HashMap<String, mpsc::UnboundedSender<Vec<u8>>>,
}

async fn start_fake_device_room() -> (String, tokio::task::JoinHandle<()>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind relay");
    let url = format!(
        "http://127.0.0.1:{}",
        listener.local_addr().expect("addr").port()
    );
    let state = Arc::new(Mutex::new(RelayRoomState::default()));
    let task = tokio::spawn(async move {
        loop {
            let Ok((stream, _)) = listener.accept().await else {
                break;
            };
            let state = state.clone();
            tokio::spawn(async move {
                let mut uri = String::new();
                let Ok(ws) = tokio_tungstenite::accept_hdr_async(
                    stream,
                    |req: &WsRequest, res: WsResponse| {
                        uri = req.uri().to_string();
                        Ok(res)
                    },
                )
                .await
                else {
                    return;
                };
                let query = uri.split_once('?').map(|(_, q)| q).unwrap_or("");
                let is_host = query.contains("role=host");
                let conn_id = query
                    .split('&')
                    .find_map(|kv| kv.strip_prefix("connId="))
                    .unwrap_or("anon")
                    .to_string();
                let (mut sink, mut ws_stream) = ws.split();
                let (tx, mut rx) = mpsc::unbounded_channel::<Vec<u8>>();
                {
                    let mut st = state.lock().expect("lock");
                    if is_host {
                        st.host = Some(tx);
                    } else {
                        st.clients.insert(conn_id.clone(), tx);
                    }
                }
                let writer = tokio::spawn(async move {
                    while let Some(bytes) = rx.recv().await {
                        if sink.send(WsMessage::Binary(bytes)).await.is_err() {
                            break;
                        }
                    }
                });
                while let Some(Ok(message)) = ws_stream.next().await {
                    let WsMessage::Binary(bytes) = message else {
                        continue;
                    };
                    let Ok((header, payload)) = decode_device_frame(&bytes) else {
                        break;
                    };
                    let st = state.lock().expect("lock");
                    if is_host {
                        let Some(to) = header.to else { continue };
                        if let Some(client) = st.clients.get(&to) {
                            let stripped = DeviceFrameHeader::new(header.s, header.k);
                            let _ = client
                                .send(encode_device_frame(&stripped, &payload).expect("encode"));
                        }
                    } else if let Some(host) = &st.host {
                        let mut routed = DeviceFrameHeader::new(header.s, header.k);
                        routed.from = Some(conn_id.clone());
                        let _ = host.send(encode_device_frame(&routed, &payload).expect("encode"));
                    }
                }
                writer.abort();
            });
        }
    });
    (url, task)
}

#[tokio::test]
async fn sandbox_runtime_admits_remote_commands_and_relay_actions_while_blocking_local_only() {
    use harness_doc::{SessionCommandEntry, SessionCommandPayload, SessionCommandStatus};
    use harness_proto::{RunRequest, SandboxLevel};

    let (edge_url, edge_task) = start_sandbox_auth_edge().await;
    let dir = tempfile::tempdir().expect("tempdir");
    let data = dir.path().join("data");
    std::fs::create_dir_all(&data).expect("data dir");
    std::fs::write(
        data.join("harness-prefs.json"),
        r#"{"remoteControl":false}"#,
    )
    .expect("write prefs");
    let token_path = dir.path().join("access.json");
    let synthetic_token = "cg_lt_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    std::fs::write(&token_path, format!(r#"{{"apiKey":"{synthetic_token}"}}"#))
        .expect("write sandbox token");

    let config = EngineConfig {
        data_dir: data.clone(),
        edge_url: edge_url.clone(),
        edge_token: None,
        ipc_port: 0,
        default_harness: HarnessId::Mock,
        org_id: Some("user-42".into()),
        codegraff_client_id: Some("cg_client_test".into()),
    };
    let session = sandbox_sign_in(&edge_url, &token_path)
        .await
        .expect("sandbox sign-in")
        .expect("session");
    let mut auth_config = AuthConfig::new(&edge_url, &data);
    auth_config.codegraff_client_id = Some("cg_client_test".into());
    auth_config.callback_port = None;
    auth_config.sandbox_token_file = Some(token_path);
    let auth = Auth::new(auth_config.with_sandbox_session(session));
    let scope = Engine::initial_workspace_scope(&auth);
    assert_eq!(scope, WorkspaceScope::Synced);
    let profile = Engine::resolve_profile(&config, &auth, scope)
        .expect("resolve profile")
        .expect("synced profile");

    let runtime = Engine::assemble_runtime(&config, auth, profile)
        .await
        .expect("assemble sandbox runtime");

    assert!(
        runtime.core().registry.remote_control(),
        "cloud sandbox must enable remote control in memory even when prefs say false"
    );

    let chat = "sandbox-remote-chat";
    let handle = runtime.core().doc_host.open(chat).expect("open chat");
    handle
        .doc()
        .queue_command(&SessionCommandEntry {
            id: "mac-run".into(),
            payload: SessionCommandPayload::Run {
                request: RunRequest {
                    turn_origin: Default::default(),
                    prompt: "synthetic hi".into(),
                    harness: Some(HarnessId::Mock),
                    model: None,
                    reasoning: None,
                    model_options: Default::default(),
                    cwd: dir.path().to_string_lossy().into(),
                    sandbox: SandboxLevel::WorkspaceWrite,
                    auto_approve: true,
                    attachments: Vec::new(),
                    worktree: None,
                    resume: None,
                    prompt_quotes: Vec::new(),
                },
                message_id: "m-sandbox-1".into(),
            },
            issued_by: "mac-client".into(),
            issued_at: chrono::Utc::now().timestamp_millis(),
            based_on: None,
            expires_at: None,
            status: SessionCommandStatus::Pending,
            resolution: None,
        })
        .expect("queue");
    runtime.core().doc_host.drain_commands(&handle).await;
    let commands = handle.doc().read_commands().expect("commands");
    assert_ne!(
        commands[0].status,
        SessionCommandStatus::Pending,
        "cloud sandbox must drain remote commands without parking for desktop approval"
    );
    assert!(
        runtime
            .core()
            .registry
            .pending_remote_approvals()
            .is_empty()
    );

    let core = runtime.core();
    let stub_relay = with_stub(core, Arc::new(Inner));
    let peer = Peer {
        account: core.auth().user_id().unwrap(),
        ..Peer::new("mac-client", 3)
    };
    let direct = [
        methods::QUEUE_COMMAND,
        methods::RELAY_COMMAND,
        methods::OPEN_TERMINAL,
        methods::UPLOAD_COMMIT,
    ];
    for method in direct {
        let error = unary(
            stub_relay.as_ref(),
            method,
            json!({ "relayDeviceId": peer.id }),
        )
        .await
        .expect_err("sandbox policy must not trust label-only direct actions");
        assert!(
            error.to_string().contains("pairing required"),
            "{method}: {error}"
        );
    }
    assert!(core.registry.pending_remote_approvals().is_empty());
    let admin = core.rpc_service();
    peer.pair(admin.as_ref(), stub_relay.as_ref()).await;
    let error = peer
        .call(stub_relay.as_ref(), methods::QUEUE_COMMAND, json!({}))
        .await
        .unwrap_err();
    assert!(error.to_string().contains("needs approval"), "{error}");
    let item = core.registry.pending_remote_approvals().pop().unwrap();
    resolve(admin.as_ref(), &item.id, true, true).await.unwrap();
    for method in direct {
        let reply = peer
            .call(
                stub_relay.as_ref(),
                method,
                json!({ "entry": { "issuedBy": peer.id } }),
            )
            .await
            .unwrap_or_else(|err| {
                panic!("sandbox relay must admit verified, approved {method}: {err}")
            });
        assert_eq!(reply["method"], method);
    }

    for method in [
        methods::SET_REMOTE_CONTROL,
        methods::SET_AUTONOMY,
        methods::APPLY_UPDATE,
        methods::APPLY_HARNESS_UPDATE,
        methods::SET_HARNESS_UPDATE_POLICY,
        methods::SET_E2EE,
        methods::APPROVE_REMOTE_ACTION,
        methods::DENY_REMOTE_ACTION,
        methods::SWEEP_WORKTREE_CACHES,
    ] {
        let err = RelayRpc::wrap(Arc::new(Inner), core.registry.clone())
            .handle(method, json!({ "relayDeviceId": "mac-client" }))
            .await
            .err()
            .expect(method);
        assert!(
            err.to_string().contains("only be done on the computer"),
            "{method}: {err}"
        );
    }

    let full_relay = harness_rpc::memory_client(runtime.core().relay_rpc_service());
    for method in [
        methods::SET_AUTONOMY,
        methods::APPLY_UPDATE,
        methods::APPLY_HARNESS_UPDATE,
        methods::SET_HARNESS_UPDATE_POLICY,
    ] {
        let err = full_relay
            .call(method, json!({ "relayDeviceId": "mac-client" }))
            .await
            .expect_err(method);
        assert!(
            err.to_string().contains("only be done on the computer"),
            "{method}: {err}"
        );
    }
    for method in [
        methods::SET_REMOTE_CONTROL,
        methods::SET_E2EE,
        methods::APPROVE_REMOTE_ACTION,
        methods::DENY_REMOTE_ACTION,
        methods::STOP_ENGINE,
        methods::MUTATE,
    ] {
        let err = full_relay
            .call(method, json!({ "relayDeviceId": "mac-client" }))
            .await
            .expect_err(method);
        assert!(
            err.to_string().contains("not forwardable"),
            "{method}: {err}"
        );
    }

    runtime.shutdown().await;
    edge_task.abort();
}

#[tokio::test]
async fn enabling_remote_control_drains_previously_parked_remote_commands() {
    use harness_doc::{SessionCommandEntry, SessionCommandPayload, SessionCommandStatus};
    use harness_proto::{RunRequest, SandboxLevel};

    let dir = tempfile::tempdir().expect("tempdir");
    let core = EngineCore::assemble(
        dir.path(),
        Arc::new(HarnessRegistry::new()),
        HarnessId::Mock,
        None,
    )
    .expect("engine assembles");
    let chat = "parked-then-enabled";
    let handle = core.doc_host.open(chat).expect("open");
    handle
        .doc()
        .queue_command(&SessionCommandEntry {
            id: "phone-run-parked".into(),
            payload: SessionCommandPayload::Run {
                request: RunRequest {
                    turn_origin: Default::default(),
                    prompt: "synthetic hello".into(),
                    harness: Some(HarnessId::Mock),
                    model: None,
                    reasoning: None,
                    model_options: Default::default(),
                    cwd: dir.path().to_string_lossy().into(),
                    sandbox: SandboxLevel::WorkspaceWrite,
                    auto_approve: true,
                    attachments: Vec::new(),
                    worktree: None,
                    resume: None,
                    prompt_quotes: Vec::new(),
                },
                message_id: "m-park-1".into(),
            },
            issued_by: "phone".into(),
            issued_at: chrono::Utc::now().timestamp_millis(),
            based_on: None,
            expires_at: None,
            status: SessionCommandStatus::Pending,
            resolution: None,
        })
        .expect("queue");
    core.doc_host.drain_commands(&handle).await;
    assert_eq!(
        handle.doc().read_commands().expect("commands")[0].status,
        SessionCommandStatus::Pending
    );
    assert_eq!(core.registry.pending_remote_approvals().len(), 1);

    let local = harness_rpc::memory_client(core.rpc_service());
    let reply = local
        .call(methods::SET_REMOTE_CONTROL, json!({ "enabled": true }))
        .await
        .expect("SetRemoteControl on local IPC");
    assert_eq!(reply, json!({ "enabled": true }));

    assert!(
        core.registry.pending_remote_approvals().is_empty(),
        "enabling remote control must clear parked command approvals"
    );
    let after = handle.doc().read_commands().expect("commands");
    assert_ne!(
        after[0].status,
        SessionCommandStatus::Pending,
        "enabling remote control must immediately drain previously parked commands"
    );
    core.shutdown().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn relay_upload_commit_with_device_id_is_admitted_for_approved_caller() {
    use harness_doc::SessionCommandPayload;
    use harness_proto::{Device, RunRequest, SandboxLevel};

    let (relay_url, relay_task) = start_fake_device_room().await;
    let dirs = tempfile::tempdir().expect("tempdir");

    let core_b = assemble_host(&dirs.path().join("b"), ACCOUNT, ORG, "device-b");
    core_b.registry.set_remote_control(true);
    let peer = Peer::new("device-a", 3);
    let relay = core_b.relay_rpc_service();
    let admin = core_b.rpc_service();
    peer.pair(admin.as_ref(), relay.as_ref()).await;
    let err = peer
        .call(
            relay.as_ref(),
            methods::UPLOAD_COMMIT,
            json!({ "uploadId": "not-yet-staged", "fileName": "test.png" }),
        )
        .await
        .unwrap_err();
    assert!(err.to_string().contains("needs approval"), "{err}");
    let pending = core_b.registry.pending_remote_approvals().pop().unwrap();
    resolve(admin.as_ref(), &pending.id, true, true)
        .await
        .unwrap();
    let _host = core_b.start_host_relay(&relay_url);

    let core_a = assemble_host(&dirs.path().join("a"), ACCOUNT, ORG, &peer.id);
    let mut link_config =
        LinkCacheConfig::new(relay_url.clone(), Arc::new(StaticToken(ACCOUNT.into())));
    link_config.direct_control = Some(Arc::new(peer));
    link_config.probe_timeout = Duration::from_secs(5);
    core_a.set_links(LinkCache::new(link_config));

    core_a.workspace.upsert_device_row(&Device {
        id: "device-b".into(),
        name: "b".into(),
        platform: "linux".into(),
        last_seen_at: Some(chrono::Utc::now()),
        created_at: None,
        version: Some("0.2.238".into()),
        cursor_sdk_version: None,
        capabilities: harness_proto::capabilities::current(),
    });

    let chat = "chat-upload-relay-auth";
    let client_a = harness_rpc::memory_client(core_a.rpc_service());
    client_a
        .call(
            methods::MUTATE,
            json!({ "op": "createChat", "chatId": chat, "deviceId": "device-b" }),
        )
        .await
        .expect("createChat on A");

    let upload_id = "upload-relay-test";
    let file_name = "shot.png";
    core_a
        .uploads
        .append(upload_id, "c3ludGhldGlj", Some(0))
        .expect("stage chunk");
    core_a
        .uploads
        .commit(upload_id, file_name)
        .expect("commit local upload");

    let pending_ref = format!("pending://{upload_id}/{file_name}");
    let command = serde_json::to_value(SessionCommandPayload::Run {
        request: RunRequest {
            turn_origin: Default::default(),
            prompt: "inspect attachment".into(),
            harness: None,
            model: None,
            reasoning: None,
            model_options: Default::default(),
            cwd: "~".into(),
            sandbox: SandboxLevel::WorkspaceWrite,
            auto_approve: true,
            attachments: vec![pending_ref.clone()],
            worktree: None,
            resume: None,
            prompt_quotes: Vec::new(),
        },
        message_id: "msg-upload-relay-1".into(),
    })
    .expect("command json");

    client_a
        .call(
            methods::QUEUE_COMMAND,
            json!({
                "chatId": chat,
                "command": command,
                "transfers": [{ "uploadId": upload_id, "fileName": file_name }],
            }),
        )
        .await
        .expect("queue with transfer");

    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    loop {
        if core_b.uploads.resolve_pending(&pending_ref).is_some() {
            break;
        }
        assert!(
            core_b.registry.pending_remote_approvals().is_empty(),
            "approved caller upload parked for approval: {:?}",
            core_b.registry.pending_remote_approvals()
        );
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for relayed UploadCommit on approved caller"
        );
        tokio::time::sleep(Duration::from_millis(50)).await;
    }

    core_a.shutdown().await;
    core_b.shutdown().await;
    relay_task.abort();
}

/// A synthetic chat2 Run from `issued_by`, as a phone's composer queues it.
fn phone_run(id: &str, issued_by: &str, cwd: &std::path::Path) -> harness_doc::SessionCommandEntry {
    use harness_doc::{SessionCommandEntry, SessionCommandPayload, SessionCommandStatus};
    use harness_proto::{RunRequest, SandboxLevel};
    SessionCommandEntry {
        id: id.into(),
        payload: SessionCommandPayload::Run {
            request: RunRequest {
                turn_origin: Default::default(),
                prompt: "synthetic prompt".into(),
                harness: Some(HarnessId::Mock),
                model: None,
                reasoning: None,
                model_options: Default::default(),
                cwd: cwd.to_string_lossy().into(),
                sandbox: SandboxLevel::WorkspaceWrite,
                auto_approve: true,
                attachments: Vec::new(),
                worktree: None,
                resume: None,
                prompt_quotes: Vec::new(),
            },
            message_id: format!("{id}-message"),
        },
        issued_by: issued_by.into(),
        issued_at: chrono::Utc::now().timestamp_millis(),
        based_on: None,
        expires_at: None,
        status: SessionCommandStatus::Pending,
        resolution: None,
    }
}

/// #379 (RC-11, RC-12): the phone asks `GetRemoteControl` over the relay
/// before it lets a prompt go, and closes its composer only when the answer
/// says this computer would park the prompt. The answer must match what the
/// host then does with a chat2 Run from that device: an Always-allowed device
/// runs with remote control off, so `deviceAllowed` is part of the answer.
/// Asking parks nothing and changes nothing; a request naming no device
/// learns only the setting; local IPC keeps its `{ "enabled" }` reply.
/// Fails on the base: the relay reply has no `deviceAllowed`.
#[tokio::test]
async fn get_remote_control_tells_a_device_whether_its_prompts_would_run() {
    use harness_doc::SessionCommandStatus;

    let dir = tempfile::tempdir().expect("tempdir");
    let core = EngineCore::assemble(
        dir.path(),
        Arc::new(HarnessRegistry::new()),
        HarnessId::Mock,
        None,
    )
    .expect("engine assembles");
    assert!(!core.registry.remote_control());
    let relay =
        harness_rpc::memory_client(RelayRpc::wrap(core.rpc_service(), core.registry.clone()));
    async fn ask(relay: &harness_rpc::RpcClient, caller: &str) -> serde_json::Value {
        let params = if caller.is_empty() {
            json!({})
        } else {
            json!({ "relayDeviceId": caller })
        };
        relay
            .call(methods::GET_REMOTE_CONTROL, params)
            .await
            .expect("GetRemoteControl is a probe while remote control is off")
    }

    // Not allowed: the answer says so, and a Run from that device parks.
    assert_eq!(
        ask(&relay, "phone-synthetic").await,
        json!({ "enabled": false, "deviceAllowed": false })
    );
    assert!(
        core.registry.pending_remote_approvals().is_empty(),
        "asking must not park anything"
    );
    let handle = core.doc_host.open("rc-gate-synthetic").expect("open");
    handle
        .doc()
        .queue_command(&phone_run("run-before", "phone-synthetic", dir.path()))
        .expect("queue");
    core.doc_host.drain_commands(&handle).await;
    assert_eq!(
        handle.doc().read_commands().expect("commands")[0].status,
        SessionCommandStatus::Pending,
        "the host still parks the prompt itself: the phone's gate is a courtesy"
    );
    assert_eq!(core.registry.pending_remote_approvals().len(), 1);

    // Always allow: the same device's prompts run with remote control off,
    // so the phone must not be told to block them.
    core.registry.approve_remote_device("phone-synthetic");
    assert!(!core.registry.remote_control());
    assert_eq!(
        ask(&relay, "phone-synthetic").await,
        json!({ "enabled": false, "deviceAllowed": true })
    );
    handle
        .doc()
        .queue_command(&phone_run("run-after", "phone-synthetic", dir.path()))
        .expect("queue");
    core.doc_host.drain_commands(&handle).await;
    let after = handle.doc().read_commands().expect("commands");
    let ran = after
        .iter()
        .find(|c| c.id == "run-after")
        .expect("run-after");
    assert_ne!(
        ran.status,
        SessionCommandStatus::Pending,
        "an Always-allowed device's Run executes with remote control off"
    );

    // Another device is told about itself only.
    assert_eq!(
        ask(&relay, "tablet-synthetic").await,
        json!({ "enabled": false, "deviceAllowed": false })
    );
    // A request naming no device learns the setting and nothing else.
    assert_eq!(ask(&relay, "").await, json!({ "enabled": false }));
    // Asking never turned anything on.
    assert!(!core.registry.remote_control());

    // Local IPC (the desktop's own Settings) keeps its exact reply.
    let local = harness_rpc::memory_client(core.rpc_service());
    assert_eq!(
        local
            .call(methods::GET_REMOTE_CONTROL, json!({}))
            .await
            .expect("local GetRemoteControl"),
        json!({ "enabled": false })
    );
    core.shutdown().await;
}

/// #379 (RC-E6): a cloud sandbox serves its owner's devices, so the phone
/// never gates a chat it hosts. Fails on the base: no `deviceAllowed`.
#[tokio::test]
async fn a_cloud_sandbox_tells_every_device_it_runs_their_prompts() {
    let dir = tempfile::tempdir().expect("tempdir");
    let registry = Arc::new(HarnessRegistry::new());
    registry.set_sandbox_host(true);
    let core = EngineCore::assemble(dir.path(), registry, HarnessId::Mock, None)
        .expect("engine assembles");
    let relay =
        harness_rpc::memory_client(RelayRpc::wrap(core.rpc_service(), core.registry.clone()));
    assert_eq!(
        relay
            .call(
                methods::GET_REMOTE_CONTROL,
                json!({ "relayDeviceId": "phone-synthetic" }),
            )
            .await
            .expect("GetRemoteControl"),
        json!({ "enabled": true, "deviceAllowed": true })
    );
    core.shutdown().await;
}

/// #379, breaker: who learns what from `deviceAllowed`. The caller id is
/// whatever the request names (`relayDeviceId`, then `fromDevice`,
/// `deviceId`, `entry.issuedBy`); the device room admits only the account's
/// own signed-in clients, so a caller of the same account can name any id.
/// Through the production relay stack (`relay_rpc_service`), asking about
/// another id answers one bit, Always allowed or not, and an id this computer
/// has never seen answers exactly as a known device it hasn't allowed, so the
/// reply can't list devices. Asking parks, approves, turns on and records
/// nothing, with remote control off or on.
#[tokio::test]
async fn asking_about_any_device_id_reveals_one_bit_and_changes_nothing() {
    let dir = tempfile::tempdir().expect("tempdir");
    let core = EngineCore::assemble(
        dir.path(),
        Arc::new(HarnessRegistry::new()),
        HarnessId::Mock,
        None,
    )
    .expect("engine assembles");
    core.registry.approve_remote_device("tablet-synthetic");
    let relay = harness_rpc::memory_client(core.relay_rpc_service());
    async fn ask(relay: &harness_rpc::RpcClient, params: serde_json::Value) -> serde_json::Value {
        relay
            .call(methods::GET_REMOTE_CONTROL, params)
            .await
            .expect("GetRemoteControl is served over the relay")
    }

    for on in [false, true] {
        core.registry.set_remote_control(on);
        // The one bit: another device's Always allow.
        assert_eq!(
            ask(&relay, json!({ "relayDeviceId": "tablet-synthetic" })).await,
            json!({ "enabled": on, "deviceAllowed": true })
        );
        // A device this computer has never seen reads as one it hasn't allowed.
        let unseen = ask(
            &relay,
            json!({ "relayDeviceId": "never-registered-synthetic" }),
        )
        .await;
        let known = ask(&relay, json!({ "relayDeviceId": "phone-synthetic" })).await;
        assert_eq!(
            unseen, known,
            "the reply must not tell a known device from an unknown one"
        );
        assert_eq!(unseen, json!({ "enabled": on, "deviceAllowed": false }));
        // The older caller keys name a device the same way.
        assert_eq!(
            ask(&relay, json!({ "deviceId": "tablet-synthetic" })).await,
            json!({ "enabled": on, "deviceAllowed": true })
        );
        // No caller, or the placeholder: the setting only.
        assert_eq!(ask(&relay, json!({})).await, json!({ "enabled": on }));
        assert_eq!(
            ask(&relay, json!({ "relayDeviceId": "unknown" })).await,
            json!({ "enabled": on })
        );
    }

    core.registry.set_remote_control(false);
    assert!(
        core.registry.pending_remote_approvals().is_empty(),
        "asking parks nothing"
    );
    for id in ["phone-synthetic", "never-registered-synthetic", "unknown"] {
        assert!(
            !core.registry.remote_device_approved(id),
            "asking about {id} approved nothing"
        );
    }
    assert!(core.registry.remote_device_approved("tablet-synthetic"));
    assert!(!core.registry.remote_control(), "asking turned nothing on");
    core.shutdown().await;
}

// #418, #421, #422: keep the iPhone's actual action parameter shapes in
// the coverage. Legacy stamps may accompany them but only a proof can
// identify the caller. See docs/test-plans/verified-direct-controls.md.

/// Records the params each call reaches the method's handler with.
#[derive(Default)]
struct RecordingInner {
    seen: Mutex<Vec<(String, serde_json::Value)>>,
}

#[async_trait]
impl RpcService for RecordingInner {
    async fn handle(&self, method: &str, params: serde_json::Value) -> Result<RpcReply, RpcError> {
        self.seen.lock().unwrap().push((method.to_string(), params));
        RpcReply::value(&json!({ "method": method }))
    }
}

/// Each first-action method the iPhone sends to a computer, with synthetic
/// params shaped as the iOS call site sends them (no caller).
fn phone_gated_calls() -> Vec<(&'static str, serde_json::Value)> {
    vec![
        (
            methods::UPLOAD_COMMIT,
            json!({ "uploadId": "upload-synthetic", "fileName": "synthetic.png" }),
        ),
        (
            methods::OPEN_TERMINAL,
            json!({ "chatId": "chat-synthetic", "cols": 80, "rows": 24, "cwd": "/synthetic/repo" }),
        ),
        (
            methods::SUBSCRIBE_TERMINAL,
            json!({ "terminalId": "term-synthetic", "afterSeq": 0 }),
        ),
        (
            methods::WRITE_TERMINAL,
            json!({ "terminalId": "term-synthetic", "data": "bHMK" }),
        ),
        (
            methods::RESIZE_TERMINAL,
            json!({ "terminalId": "term-synthetic", "cols": 100, "rows": 30 }),
        ),
        (
            methods::CLOSE_TERMINAL,
            json!({ "terminalId": "term-synthetic" }),
        ),
        (
            methods::SWITCH_REF,
            json!({ "repoPath": "/synthetic/repo", "refName": "feature/synthetic" }),
        ),
        (
            methods::CREATE_WORKTREE,
            json!({ "repoPath": "/synthetic/repo", "branch": "main", "spaceId": "space-synthetic" }),
        ),
        (
            methods::QUEUE_COMMAND,
            json!({
                "chatId": "chat-synthetic",
                "command": { "kind": "dismissInput", "requestId": "req-synthetic" },
            }),
        ),
    ]
}

fn with_caller(mut params: serde_json::Value, caller: serde_json::Value) -> serde_json::Value {
    params
        .as_object_mut()
        .unwrap()
        .insert("relayDeviceId".to_string(), caller);
    params
}

/// RC-ID-10: missing, empty and placeholder labels still park nothing
/// and reach no handler. The remedy is now to pair the device.
#[tokio::test]
async fn phone_gated_calls_naming_no_usable_device_are_refused_and_park_nothing() {
    let registry = Arc::new(HarnessRegistry::new());
    registry.set_remote_control(true);
    let inner = Arc::new(RecordingInner::default());
    let client = harness_rpc::memory_client(RelayRpc::wrap(inner.clone(), registry.clone()));
    for (method, params) in phone_gated_calls() {
        for params in [
            params.clone(),
            with_caller(params.clone(), json!("")),
            with_caller(params.clone(), json!("unknown")),
        ] {
            let err = client
                .call(method, params.clone())
                .await
                .expect_err("a gated call naming no device is refused");
            assert!(
                err.to_string().contains("pairing required"),
                "{method} {params}: {err}"
            );
        }
    }
    assert!(registry.pending_remote_approvals().is_empty());
    assert!(inner.seen.lock().unwrap().is_empty());
}

/// RC-ID-11: a verified phone still reaches ordinary consent, with no
/// side effect before approval. The original method inputs reach the
/// handler unchanged (the legacy display stamp is stripped).
#[tokio::test]
async fn verified_phone_gated_calls_reach_approval_and_then_run() {
    let dir = tempfile::tempdir().unwrap();
    let core = assemble_host(dir.path(), ACCOUNT, ORG, HOST);
    let registry = &core.registry;
    registry.set_remote_control(true);
    let inner = Arc::new(RecordingInner::default());
    let relay = with_stub(&core, inner.clone());
    let admin = core.rpc_service();
    let phone = Peer::new("phone-synthetic", 7);
    phone.pair(admin.as_ref(), relay.as_ref()).await;
    for (method, params) in phone_gated_calls() {
        let err = phone
            .call(relay.as_ref(), method, with_caller(params, json!(phone.id)))
            .await
            .expect_err("an unapproved phone's first action parks");
        assert!(
            err.to_string().contains("needs approval"),
            "{method}: {err}"
        );
    }
    let pending = registry.pending_remote_approvals();
    for (method, _) in phone_gated_calls() {
        assert!(
            pending
                .iter()
                .any(|p| p.device_id == "phone-synthetic" && p.method.as_deref() == Some(method)),
            "{method} has a row for the phone: {pending:?}"
        );
    }
    assert!(
        pending.iter().all(|p| p.device_id == "phone-synthetic"),
        "{pending:?}"
    );
    assert!(inner.seen.lock().unwrap().is_empty(), "nothing ran yet");

    resolve(admin.as_ref(), &pending[0].id, true, true)
        .await
        .unwrap();
    for (method, params) in phone_gated_calls() {
        let reply = phone
            .call(
                relay.as_ref(),
                method,
                with_caller(params.clone(), json!(phone.id)),
            )
            .await
            .unwrap_or_else(|e| panic!("{method} runs for an approved phone: {e}"));
        assert_eq!(reply["method"], method);
        let seen = inner.seen.lock().unwrap().last().cloned().expect("ran");
        assert_eq!(seen, (method.to_string(), params), "{method}");
    }
    core.shutdown().await;
}

/// RC-ID-12: neither payload `deviceId` nor `relayDeviceId` establishes
/// identity; the verified binding is shown on the approval row.
#[tokio::test]
async fn the_proof_outranks_either_caller_label() {
    let dir = tempfile::tempdir().unwrap();
    let (core, relay) = stub_host(dir.path());
    core.registry.set_remote_control(true);
    let phone = Peer::new("phone-synthetic", 7);
    phone
        .pair(core.rpc_service().as_ref(), relay.as_ref())
        .await;
    let err = phone
        .call(
            relay.as_ref(),
            methods::SWITCH_REF,
            json!({
                "repoPath": "/synthetic/repo",
                "refName": "main",
                "deviceId": HOST,
                "relayDeviceId": "another-phone",
            }),
        )
        .await
        .expect_err("parks");
    assert!(err.to_string().contains("needs approval"), "{err}");
    let pending = core.registry.pending_remote_approvals();
    assert_eq!(pending.len(), 1, "{pending:?}");
    assert_eq!(pending[0].device_id, phone.id);
    core.shutdown().await;
}

/// RC-ID-13: the legacy shared stamp no longer authorizes an action, but
/// an independently verified call with that stamp still works and names
/// the actual phone even if the payload names the host as `deviceId`.
#[tokio::test]
async fn phone_calls_stamped_by_the_shared_rule_still_need_proof() {
    let dir = tempfile::tempdir().unwrap();
    let (core, relay) = stub_host(dir.path());
    let registry = &core.registry;
    registry.set_remote_control(true);
    let phone = Peer::new("phone-synthetic", 7);
    phone
        .pair(core.rpc_service().as_ref(), relay.as_ref())
        .await;
    let mut calls = phone_gated_calls();
    calls.push((
        methods::DISCARD_WORKING_TREE,
        json!({ "chatId": "chat-synthetic", "deviceId": "mac-synthetic" }),
    ));
    for (method, params) in calls.iter().cloned() {
        let params = harness_rpc::stamp_relay_caller(params, &phone.id);
        let unsigned = unary(relay.as_ref(), method, params.clone())
            .await
            .unwrap_err();
        assert!(
            unsigned.to_string().contains("pairing required"),
            "{method}: {unsigned}"
        );
        let err = phone
            .call(relay.as_ref(), method, params)
            .await
            .expect_err("an unapproved verified phone's first action parks");
        assert!(
            err.to_string().contains("needs approval"),
            "{method}: {err}"
        );
    }
    let pending = registry.pending_remote_approvals();
    assert_eq!(pending.len(), calls.len(), "{pending:?}");
    assert!(
        pending.iter().all(|p| p.device_id == "phone-synthetic"),
        "{pending:?}"
    );
    core.shutdown().await;
}

/// RC-ID-21: a caller id of only whitespace names no device anyone could
/// recognise on an approval row. The host refuses each gated call naming one
/// as unidentified, parks nothing, runs nothing, and will not approve it.
#[tokio::test]
async fn phone_gated_calls_naming_a_blank_device_are_refused_and_park_nothing() {
    let registry = Arc::new(HarnessRegistry::new());
    registry.set_remote_control(true);
    let inner = Arc::new(RecordingInner::default());
    let client = harness_rpc::memory_client(RelayRpc::wrap(inner.clone(), registry.clone()));
    for (method, params) in phone_gated_calls() {
        for blank in [" ", " \t\n", "\u{a0}"] {
            let params = with_caller(params.clone(), json!(blank));
            let err = client
                .call(method, params.clone())
                .await
                .expect_err("a gated call naming a blank device is refused");
            assert!(
                err.to_string().contains("pairing required"),
                "{method} {params}: {err}"
            );
        }
    }
    assert!(registry.pending_remote_approvals().is_empty());
    assert!(inner.seen.lock().unwrap().is_empty());

    registry.approve_remote_device(" ");
    assert!(
        !registry.remote_device_approved(" "),
        "a blank id is never approved"
    );
}

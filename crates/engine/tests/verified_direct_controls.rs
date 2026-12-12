//! In-process authorization tests. The method names are policy inputs only;
//! the inner service never opens a terminal, touches a checkout, writes an
//! attachment, or starts a host. No sockets, real device keys, or user prefs.

#[path = "support/direct_controls.rs"]
mod direct_controls;

use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use async_trait::async_trait;
use base64::{Engine as _, engine::general_purpose::STANDARD};
use direct_controls::{
    ACCOUNT, HOST, ORG, Peer, assemble_host, challenge, development_auth, offer_confirmation,
    resolve, submit, unary, with_stub,
};
use futures::StreamExt;
use harness_engine::rpc::{McpScopedRpc, RemoteRelayRpc};
use harness_engine::{EngineCore, EngineProfile, HarnessRegistry, RelayRpc};
use harness_proto::HarnessId;
use harness_rpc::{RpcError, RpcReply, RpcService, methods};
use harness_sync::direct_control::{CALL, CHALLENGE, OFFER, Purpose};
use serde_json::{Value, json};

const DIRECT_ACTIONS: &[&str] = &[
    methods::UPLOAD_COMMIT,
    methods::OPEN_TERMINAL,
    methods::SUBSCRIBE_TERMINAL,
    methods::WRITE_TERMINAL,
    methods::RESIZE_TERMINAL,
    methods::CLOSE_TERMINAL,
    methods::SWITCH_REF,
    methods::CREATE_WORKTREE,
    methods::QUEUE_COMMAND,
];

#[derive(Default)]
struct DispatchProbe(AtomicUsize);

#[async_trait]
impl RpcService for DispatchProbe {
    async fn handle(&self, method: &str, params: Value) -> Result<RpcReply, RpcError> {
        tokio::task::yield_now().await;
        self.0.fetch_add(1, Ordering::Relaxed);
        if method == methods::SUBSCRIBE_TERMINAL {
            return Ok(RpcReply::Stream(
                futures::stream::iter([json!({ "output": "synthetic" })]).boxed(),
            ));
        }
        RpcReply::value(&json!({ "ok": true, "method": method, "params": params }))
    }
}

fn host_gate() -> (RemoteRelayRpc, Arc<HarnessRegistry>, Arc<DispatchProbe>) {
    let registry = Arc::new(HarnessRegistry::new());
    let dispatch = Arc::new(DispatchProbe::default());
    let gate = RemoteRelayRpc::new(
        RelayRpc::wrap_named(
            dispatch.clone(),
            registry.clone(),
            "fixture-host",
            Arc::new(|_| None),
        ),
        "fixture-host",
    );
    (gate, registry, dispatch)
}

#[tokio::test]
async fn label_only_direct_actions_do_not_enter_the_consent_queue() {
    let (gate, registry, dispatch) = host_gate();
    registry.set_remote_control(true);

    for &method in DIRECT_ACTIONS {
        // A new device naming itself has provided a display label, not proof.
        // There is no other action input and the registry is never seeded with
        // an approval for this device.
        let reply = gate
            .handle(method, json!({ "relayDeviceId": "fixture-phone" }))
            .await;
        assert!(reply.is_err(), "{method} must refuse an unverified device");
    }

    assert_eq!(dispatch.0.load(Ordering::Relaxed), 0);
    let pending = registry.pending_remote_approvals();
    let parked: Vec<_> = pending
        .iter()
        .filter_map(|item| item.method.as_deref())
        .collect();
    assert!(
        pending.is_empty(),
        "unverified labels must not become ordinary Allow once/Always allow candidates; parked: {parked:?}"
    );
}

#[tokio::test]
async fn direct_control_off_denies_actions_and_preserves_liveness() {
    let (gate, registry, dispatch) = host_gate();
    assert!(!registry.remote_control());

    for &method in DIRECT_ACTIONS {
        let error = gate
            .handle(method, json!({}))
            .await
            .err()
            .expect("remote control is off");
        assert!(
            error.to_string().contains("Remote control is off"),
            "{method}: {error}"
        );
    }
    assert_eq!(dispatch.0.load(Ordering::Relaxed), 0);
    assert!(registry.pending_remote_approvals().is_empty());

    assert!(gate.handle(methods::ENGINE_READY, json!({})).await.is_ok());
    assert_eq!(
        dispatch.0.load(Ordering::Relaxed),
        1,
        "the readiness probe was served"
    );
}

#[tokio::test]
async fn host_local_settings_are_not_exposed_by_remote_control() {
    let (gate, registry, dispatch) = host_gate();
    registry.set_remote_control(true);

    for method in [
        methods::SET_REMOTE_CONTROL,
        methods::APPROVE_REMOTE_ACTION,
        methods::DENY_REMOTE_ACTION,
        "BeginControlPairing",
        "GetControlPairing",
        "ConfirmControlPairing",
        "CancelControlPairing",
        "RevokeControlPairing",
    ] {
        let error = gate
            .handle(method, json!({}))
            .await
            .err()
            .expect("host-local method");
        let reason = error.to_string();
        assert!(
            reason.contains("not forwardable") || reason.contains("only be done on the computer"),
            "{method} must stay local, not just require proof or consent: {reason}"
        );
    }
    assert_eq!(dispatch.0.load(Ordering::Relaxed), 0);
    assert!(registry.pending_remote_approvals().is_empty());
}

struct TestHost {
    core: EngineCore,
    relay: Arc<dyn RpcService>,
    dispatch: Arc<DispatchProbe>,
}

impl TestHost {
    fn new(root: &Path) -> Self {
        Self::open(root, ACCOUNT, ORG, HOST)
    }

    fn open(root: &Path, account: &str, org: &str, host: &str) -> Self {
        let core = assemble_host(root, account, org, host);
        core.registry.set_remote_control(true);
        let dispatch = Arc::new(DispatchProbe::default());
        let relay = with_stub(&core, dispatch.clone());
        Self {
            core,
            relay,
            dispatch,
        }
    }

    fn calls(&self) -> usize {
        self.dispatch.0.load(Ordering::Relaxed)
    }

    async fn get(&self) -> Value {
        unary(
            self.core.rpc_service().as_ref(),
            "GetControlPairing",
            json!({}),
        )
        .await
        .unwrap()
    }

    async fn pair(&self, peer: &Peer) {
        peer.pair(self.core.rpc_service().as_ref(), self.relay.as_ref())
            .await;
    }

    async fn park(&self, peer: &Peer, method: &str, body: Value) -> String {
        let err = peer
            .call(self.relay.as_ref(), method, body)
            .await
            .unwrap_err();
        assert!(err.to_string().contains("needs approval"), "{err}");
        self.core
            .registry
            .pending_remote_approvals()
            .into_iter()
            .rev()
            .find(|p| p.device_id == peer.id && p.method.as_deref() == Some(method))
            .expect("parked action from verified caller")
            .id
    }

    async fn stop(self) {
        self.core.shutdown().await;
    }
}

#[tokio::test(start_paused = true)]
async fn local_pairing_pins_only_a_live_matching_proof_without_consent() {
    let dir = tempfile::tempdir().unwrap();
    let host = TestHost::new(dir.path());
    let relay = host.relay.as_ref();
    let admin = host.core.rpc_service();
    let phone = Peer::new("fixture-phone", 1);
    let other = Peer::new("other-phone", 2);
    let request = json!({"uploadId": "fixture", "fileName": "shot.png"});
    assert!(
        challenge(relay, Purpose::Pair)
            .await
            .unwrap_err()
            .to_string()
            .contains("No active pairing invitation")
    );

    let begin = unary(admin.as_ref(), "BeginControlPairing", json!({}))
        .await
        .unwrap();
    assert!(begin["candidate"].is_null());
    assert_eq!(begin["pairedDevices"], json!([]));
    let ch = challenge(relay, Purpose::Pair).await.unwrap();
    assert_eq!(ch.pairing_id, begin["pairingId"]);
    assert_eq!((&ch.account_id[..], &ch.host_id[..]), (ACCOUNT, HOST));
    let mut wrong = phone.envelope(ch.clone(), Purpose::Pair, OFFER, b"{}");
    other.sign_envelope(&mut wrong, Purpose::Pair, b"{}");
    assert!(offer_confirmation(relay, &wrong).await.is_err());
    assert!(host.get().await["candidate"].is_null());
    let offer = phone.envelope(ch, Purpose::Pair, OFFER, b"{}");
    let confirm = offer_confirmation(relay, &offer).await.unwrap();
    assert!(
        offer_confirmation(relay, &offer).await.is_err(),
        "pair proof is single use"
    );
    let other_offer = other.envelope(
        challenge(relay, Purpose::Pair).await.unwrap(),
        Purpose::Pair,
        OFFER,
        b"{}",
    );
    assert!(offer_confirmation(relay, &other_offer).await.is_err());
    assert_eq!(
        host.get().await["candidate"]["publicKey"],
        phone.public_key()
    );
    assert_eq!(host.get().await["candidate"]["code"], confirm["code"]);
    assert!(
        phone
            .call(relay, methods::UPLOAD_COMMIT, request.clone())
            .await
            .unwrap_err()
            .to_string()
            .contains("pairing required")
    );
    assert!(host.core.registry.pending_remote_approvals().is_empty());

    let mut mismatch = confirm.clone();
    mismatch["code"] = json!("wrong");
    assert!(
        unary(admin.as_ref(), "ConfirmControlPairing", mismatch)
            .await
            .is_err()
    );
    assert!(
        unary(relay, "ConfirmControlPairing", confirm.clone())
            .await
            .is_err()
    );
    assert_eq!(host.get().await["pairedDevices"], json!([]));
    unary(
        admin.as_ref(),
        "CancelControlPairing",
        json!({"pairingId": confirm["pairingId"]}),
    )
    .await
    .unwrap();
    assert!(
        unary(admin.as_ref(), "ConfirmControlPairing", confirm)
            .await
            .is_err()
    );

    unary(admin.as_ref(), "BeginControlPairing", json!({}))
        .await
        .unwrap();
    let (_, expired) = phone.offer(relay).await;
    tokio::time::advance(Duration::from_secs(181)).await;
    assert!(host.get().await["pairingId"].is_null());
    assert!(
        unary(admin.as_ref(), "ConfirmControlPairing", expired)
            .await
            .is_err()
    );

    unary(admin.as_ref(), "BeginControlPairing", json!({}))
        .await
        .unwrap();
    let (_, confirm) = phone.offer(relay).await;
    let completed = unary(admin.as_ref(), "ConfirmControlPairing", confirm.clone())
        .await
        .unwrap();
    assert!(completed["pairingId"].is_null() && completed["candidate"].is_null());
    assert_eq!(
        completed["pairedDevices"],
        json!([{ "deviceId": phone.id, "publicKey": phone.public_key() }])
    );
    assert!(
        unary(admin.as_ref(), "ConfirmControlPairing", confirm)
            .await
            .is_err()
    );
    assert_eq!(host.calls(), 0);
    assert!(host.core.registry.pending_remote_approvals().is_empty());
    host.park(&phone, methods::UPLOAD_COMMIT, request).await;
    assert_eq!(host.calls(), 0);
    host.stop().await;
}

#[tokio::test]
async fn paired_keys_and_consent_persist_only_in_the_original_scope() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    let host = TestHost::new(root);
    let phone = Peer::new("phone", 3);
    let upload = json!({"uploadId": "first", "fileName": "fixture.png"});
    host.core.registry.approve_remote_device(&phone.id); // legacy, not direct trust or consent
    assert!(
        phone
            .call(host.relay.as_ref(), methods::UPLOAD_COMMIT, upload.clone())
            .await
            .unwrap_err()
            .to_string()
            .contains("pairing required")
    );
    host.pair(&phone).await;
    let pending = host
        .park(&phone, methods::UPLOAD_COMMIT, upload.clone())
        .await;
    resolve(host.core.rpc_service().as_ref(), &pending, true, true)
        .await
        .unwrap();
    let stale = phone
        .action(host.relay.as_ref(), methods::UPLOAD_COMMIT, &upload)
        .await;
    host.stop().await;

    for (account, org, device) in [
        ("different-account", ORG, HOST),
        (ACCOUNT, "other-workspace", HOST),
        (ACCOUNT, ORG, "second-host"),
    ] {
        let isolated = TestHost::open(root, account, org, device);
        assert_eq!(isolated.get().await["pairedDevices"], json!([]));
        assert!(submit(isolated.relay.as_ref(), &stale).await.is_err());
        assert!(
            phone
                .call(
                    isolated.relay.as_ref(),
                    methods::UPLOAD_COMMIT,
                    upload.clone()
                )
                .await
                .unwrap_err()
                .to_string()
                .contains("pairing required")
        );
        assert_eq!(isolated.calls(), 0);
        isolated.stop().await;
    }
    let host = TestHost::new(root);
    assert_eq!(
        host.get().await["pairedDevices"][0]["publicKey"],
        phone.public_key()
    );
    assert!(
        submit(host.relay.as_ref(), &stale).await.is_err(),
        "restart clears unused proofs"
    );
    phone
        .call(host.relay.as_ref(), methods::UPLOAD_COMMIT, upload.clone())
        .await
        .unwrap();
    let live = phone
        .action(host.relay.as_ref(), methods::UPLOAD_COMMIT, &upload)
        .await;
    host.core
        .set_auth(development_auth(root, "different-live-account"));
    assert_eq!(host.get().await["pairedDevices"], json!([]));
    assert!(
        challenge(host.relay.as_ref(), Purpose::Action)
            .await
            .is_err()
    );
    host.core.set_auth(development_auth(root, ACCOUNT));
    assert!(submit(host.relay.as_ref(), &live).await.is_err());
    assert_eq!(host.calls(), 1);
    host.stop().await;
}

#[tokio::test]
async fn rotation_and_revocation_invalidate_old_proofs_consents_and_pending_rows() {
    let dir = tempfile::tempdir().unwrap();
    let host = TestHost::new(dir.path());
    let admin = host.core.rpc_service();
    let relay = host.relay.as_ref();
    let old = Peer::new("phone", 4);
    let next = Peer::new("phone", 5);
    let git = json!({"targetDeviceId": HOST, "refName": "fixture"});
    host.pair(&old).await;
    let once = host.park(&old, methods::SWITCH_REF, git.clone()).await;
    resolve(admin.as_ref(), &once, true, false).await.unwrap();
    let old_pending = host.park(&old, methods::CREATE_WORKTREE, git.clone()).await;
    let stale_proof = old.action(relay, methods::SWITCH_REF, &git).await;
    host.pair(&next).await;
    assert!(
        resolve(admin.as_ref(), &old_pending, true, true)
            .await
            .is_err()
    );
    assert!(submit(relay, &stale_proof).await.is_err());
    assert!(
        old.call(relay, methods::SWITCH_REF, git.clone())
            .await
            .unwrap_err()
            .to_string()
            .contains("pairing required")
    );
    let fresh = host.park(&next, methods::SWITCH_REF, git.clone()).await;
    resolve(admin.as_ref(), &fresh, true, true).await.unwrap();
    assert!(
        unary(
            admin.as_ref(),
            "RevokeControlPairing",
            json!({"deviceId": old.id, "publicKey": old.public_key()})
        )
        .await
        .is_err(),
        "stale selection cannot revoke replacement key"
    );
    next.call(relay, methods::SWITCH_REF, git.clone())
        .await
        .unwrap();
    let old_same_key_proof = next.action(relay, methods::SWITCH_REF, &git).await;
    host.pair(&next).await; // confirming again is a new generation, even for an unchanged key
    assert!(submit(relay, &old_same_key_proof).await.is_err());
    let fresh = host.park(&next, methods::SWITCH_REF, git.clone()).await;
    resolve(admin.as_ref(), &fresh, true, true).await.unwrap();
    unary(
        admin.as_ref(),
        "RevokeControlPairing",
        json!({"deviceId": next.id, "publicKey": next.public_key()}),
    )
    .await
    .unwrap();
    assert_eq!(host.get().await["pairedDevices"], json!([]));
    assert_eq!(host.calls(), 1);
    host.stop().await;
    let host = TestHost::new(dir.path());
    assert_eq!(host.get().await["pairedDevices"], json!([]));
    assert!(
        next.call(host.relay.as_ref(), methods::SWITCH_REF, git)
            .await
            .unwrap_err()
            .to_string()
            .contains("pairing required")
    );
    host.stop().await;
}

#[tokio::test]
async fn failed_confirm_or_save_never_enrolls_or_grants_and_incognito_is_inert() {
    let dir = tempfile::tempdir().unwrap();
    let host = TestHost::new(dir.path());
    let admin = host.core.rpc_service();
    let peer = Peer::new("phone", 6);
    let control_root = dir.path().join("direct-control-v1");
    std::fs::write(&control_root, b"synthetic blocker").unwrap();
    unary(admin.as_ref(), "BeginControlPairing", json!({}))
        .await
        .unwrap();
    let (_, confirm) = peer.offer(host.relay.as_ref()).await;
    assert!(
        unary(admin.as_ref(), "ConfirmControlPairing", confirm.clone())
            .await
            .unwrap_err()
            .to_string()
            .contains("No change was made")
    );
    assert_eq!(host.get().await["pairedDevices"], json!([]));
    std::fs::remove_file(&control_root).unwrap();
    unary(admin.as_ref(), "ConfirmControlPairing", confirm)
        .await
        .unwrap();

    let request = json!({"uploadId": "fixture", "fileName": "fixture.png"});
    let pending = host
        .park(&peer, methods::UPLOAD_COMMIT, request.clone())
        .await;
    let backup = dir.path().join("scope-backup");
    std::fs::rename(&control_root, &backup).unwrap();
    std::fs::write(&control_root, b"synthetic blocker").unwrap();
    assert!(resolve(admin.as_ref(), &pending, true, true).await.is_err());
    assert_eq!(
        host.park(&peer, methods::UPLOAD_COMMIT, request).await,
        pending
    );
    assert_eq!(host.calls(), 0);
    std::fs::remove_file(&control_root).unwrap();
    std::fs::rename(&backup, &control_root).unwrap();
    host.stop().await;

    let core = EngineCore::assemble_with_profile(
        EngineProfile::local(dir.path()).unwrap(),
        Arc::new(HarnessRegistry::new()),
        HarnessId::Mock,
        None,
    )
    .unwrap();
    core.set_auth(development_auth(dir.path(), ACCOUNT));
    core.registry.set_remote_control(true);
    let admin = core.rpc_service();
    assert!(
        unary(admin.as_ref(), "BeginControlPairing", json!({}))
            .await
            .is_err()
    );
    assert_eq!(
        unary(admin.as_ref(), "GetControlPairing", json!({}))
            .await
            .unwrap()["pairedDevices"],
        json!([])
    );
    assert!(
        challenge(core.relay_rpc_service().as_ref(), Purpose::Action)
            .await
            .is_err()
    );
    core.shutdown().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn proofs_scope_exact_bytes_and_do_not_replay_or_mix_peer_keys() {
    let dir = tempfile::tempdir().unwrap();
    let host = TestHost::new(dir.path());
    let relay = host.relay.as_ref();
    let phone = Peer::new("phone", 7);
    let other = Peer::new("other-phone", 8);
    host.pair(&phone).await;
    host.pair(&other).await;
    let method = methods::UPLOAD_COMMIT;
    let body = br#"{ "fileName":"fixture.png", "uploadId":"first" }"#;
    let pending = host
        .park(&phone, method, serde_json::from_slice(body).unwrap())
        .await;
    resolve(host.core.rpc_service().as_ref(), &pending, true, true)
        .await
        .unwrap();
    let proof = phone.envelope(
        challenge(relay, Purpose::Action).await.unwrap(),
        Purpose::Action,
        method,
        body,
    );
    let mut mixed = proof.clone();
    other.sign_envelope(&mut mixed, Purpose::Action, body);
    assert!(submit(relay, &mixed).await.is_err());
    for (field, value) in [
        ("accountId", "wrong"),
        ("hostId", "wrong"),
        ("operationId", "substituted"),
        ("method", methods::SWITCH_REF),
        (
            "body",
            &STANDARD.encode(br#"{"uploadId":"first","fileName":"fixture.png"}"#),
        ),
    ] {
        let mut params = serde_json::to_value(&proof).unwrap();
        params[field] = json!(value);
        assert!(
            relay.handle(CALL, params).await.is_err(),
            "modified {field}"
        );
    }
    assert!(host.core.registry.pending_remote_approvals().is_empty());
    assert_eq!(host.calls(), 0);
    let barrier = Arc::new(tokio::sync::Barrier::new(2));
    let join = || {
        let (relay, proof, barrier) = (host.relay.clone(), proof.clone(), barrier.clone());
        tokio::spawn(async move {
            barrier.wait().await;
            submit(relay.as_ref(), &proof)
                .await
                .and_then(RpcReply::into_value)
        })
    };
    let (a, b) = (join(), join());
    let successes: Vec<_> = [a.await.unwrap(), b.await.unwrap()]
        .into_iter()
        .filter_map(Result::ok)
        .collect();
    assert_eq!(successes.len(), 1);
    assert_eq!(
        successes[0]["params"],
        serde_json::from_slice::<Value>(body).unwrap()
    );
    // A separately constructed wrapper for another link uses the same host nonce state.
    let reconnect = with_stub(&host.core, host.dispatch.clone());
    assert!(submit(reconnect.as_ref(), &proof).await.is_err());
    assert_eq!(host.calls(), 1);
    host.stop().await;
}

#[tokio::test(start_paused = true)]
async fn expired_proof_and_unverified_requests_do_not_spend_allow_once() {
    let dir = tempfile::tempdir().unwrap();
    let host = TestHost::new(dir.path());
    let relay = host.relay.as_ref();
    let phone = Peer::new("phone", 9);
    host.pair(&phone).await;
    let git = methods::SWITCH_REF;
    let body = json!({"targetDeviceId": HOST, "refName": "fixture"});
    let parked = host.park(&phone, git, body.clone()).await;
    resolve(host.core.rpc_service().as_ref(), &parked, true, false)
        .await
        .unwrap();
    let expired = phone.action(relay, git, &body).await;
    tokio::time::advance(Duration::from_secs(31)).await;
    assert!(submit(relay, &expired).await.is_err());
    assert!(
        relay
            .handle(
                git,
                json!({"relayDeviceId": phone.id, "targetDeviceId": HOST, "refName": "fixture"})
            )
            .await
            .is_err()
    );
    assert!(
        Peer::new(&phone.id, 10)
            .call(relay, git, body.clone())
            .await
            .is_err()
    );
    host.park(
        &phone,
        git,
        json!({"targetDeviceId": HOST, "refName": "different"}),
    )
    .await;
    let fresh = phone.action(relay, git, &body).await;
    let (first, second) = tokio::join!(submit(relay, &fresh), submit(relay, &fresh));
    assert_ne!(first.is_ok(), second.is_ok());
    assert_eq!(host.calls(), 1);
    host.park(&phone, git, body).await;
    host.stop().await;
}

#[tokio::test]
async fn verified_stream_and_unary_keep_local_off_target_and_consent_boundaries() {
    let dir = tempfile::tempdir().unwrap();
    let host = TestHost::new(dir.path());
    let admin = host.core.rpc_service();
    let relay = host.relay.as_ref();
    let phone = Peer::new("phone", 11);
    host.pair(&phone).await;
    let terminal = methods::SUBSCRIBE_TERMINAL;
    let body = json!({"terminalId": "fixture"});
    let pending = host.park(&phone, terminal, body.clone()).await;
    let row = host.core.registry.pending_remote_approvals().pop().unwrap();
    assert!(!row.allow_once);
    assert!(
        resolve(admin.as_ref(), &pending, true, false)
            .await
            .is_err()
    );
    assert_eq!(host.calls(), 0);
    resolve(admin.as_ref(), &pending, true, true).await.unwrap();
    let proof = phone.action(relay, terminal, &body).await;
    let mut stream = submit(relay, &proof).await.unwrap().into_stream().unwrap();
    assert_eq!(stream.next().await, Some(json!({"output": "synthetic"})));
    assert_eq!(stream.next().await, None);
    assert!(submit(relay, &proof).await.is_err());
    assert!(relay.handle(terminal, body.clone()).await.is_err());
    assert!(relay.handle(methods::OPEN_TERMINAL, body).await.is_err());
    phone
        .call(
            relay,
            methods::CREATE_WORKTREE,
            json!({ "targetDeviceId": HOST }),
        )
        .await
        .unwrap();
    let err = phone
        .call(
            relay,
            methods::CREATE_WORKTREE,
            json!({ "targetDeviceId": "third-host" }),
        )
        .await
        .unwrap_err();
    assert!(err.to_string().contains("cannot re-forward"));
    assert!(
        phone
            .call(
                relay,
                methods::RELAY_COMMAND,
                json!({ "entry": { "issuedBy": HOST } })
            )
            .await
            .is_err()
    );
    assert!(
        phone
            .call(
                relay,
                methods::RELAY_COMMAND,
                json!({ "entry": { "issuedBy": "other-phone" } })
            )
            .await
            .is_err()
    );
    phone
        .call(
            relay,
            methods::RELAY_COMMAND,
            json!({ "entry": { "issuedBy": phone.id }}),
        )
        .await
        .unwrap();
    let agent = McpScopedRpc::new(
        host.core
            .rpc_service_arriving(harness_engine::doc_host::Arrival::AgentToken),
    );
    for method in [
        "BeginControlPairing",
        "GetControlPairing",
        "ConfirmControlPairing",
        "RevokeControlPairing",
        methods::APPROVE_REMOTE_ACTION,
        methods::DENY_REMOTE_ACTION,
        methods::SET_REMOTE_CONTROL,
        CHALLENGE,
        CALL,
        OFFER,
    ] {
        assert!(
            agent.handle(method, json!({})).await.is_err(),
            "MCP {method}"
        );
        assert!(
            phone.call(relay, method, json!({})).await.is_err(),
            "nested {method}"
        );
    }
    assert!(
        unary(
            admin.as_ref(),
            "BeginControlPairing",
            json!({"targetDeviceId": "third-host"})
        )
        .await
        .unwrap_err()
        .to_string()
        .contains("only be done on the computer")
    );
    let proof = phone
        .action(relay, terminal, &json!({"terminalId": "fixture"}))
        .await;
    host.core.registry.set_remote_control(false);
    assert!(
        submit(relay, &proof)
            .await
            .err()
            .unwrap()
            .to_string()
            .contains("Remote control is off")
    );
    assert!(
        challenge(relay, Purpose::Pair)
            .await
            .unwrap_err()
            .to_string()
            .contains("Remote control is off")
    );
    assert!(
        relay
            .handle(OFFER, json!({}))
            .await
            .err()
            .unwrap()
            .to_string()
            .contains("Remote control is off")
    );
    assert_eq!(host.calls(), 3);
    assert!(host.core.registry.pending_remote_approvals().is_empty());
    host.stop().await;
}

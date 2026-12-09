//! In-process authorization tests. The method names are policy inputs only;
//! the inner service never opens a terminal, touches a checkout, writes an
//! attachment, or starts a host. No sockets, real device keys, or user prefs.

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use async_trait::async_trait;
use harness_engine::rpc::RemoteRelayRpc;
use harness_engine::{HarnessRegistry, RelayRpc};
use harness_rpc::{RpcError, RpcReply, RpcService, methods};
use serde_json::{Value, json};

const DIRECT_ACTIONS: &[&str] = &[
    methods::UPLOAD_COMMIT,
    methods::OPEN_TERMINAL,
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
    async fn handle(&self, _method: &str, _params: Value) -> Result<RpcReply, RpcError> {
        self.0.fetch_add(1, Ordering::Relaxed);
        RpcReply::value(&json!({ "ok": true }))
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

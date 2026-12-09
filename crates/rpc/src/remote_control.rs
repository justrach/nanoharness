//! Device-room host relay admission and remote-command consent.
//!
//! The host relay serves the same [`RpcService`] the local IPC socket does. A
//! compromised edge that can inject frames into a live host socket would
//! otherwise get a full ControlRpc surface on every synced computer. Admission
//! is a pure function of the device-local preference, the method name, and
//! whether this remote caller has been approved locally so tests can pin the
//! gates without a Durable Object.

use crate::methods;
use serde::{Deserialize, Serialize};
use std::time::{Duration, Instant};

/// Whether a method may run on the host-relay RPC surface.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RelayAdmit {
    /// Serve it. Either remote control is on, or the method is a liveness /
    /// status probe that must work so a phone can see the setting.
    Allow,
    /// User has not enabled Settings → Devices → Allow remote control.
    RemoteControlOff,
    /// Never served over the relay, even when remote control is on. Changing
    /// the gate itself from the relay, flipping autonomy, or applying a
    /// binary update would let a compromised edge own the computer.
    LocalOnly,
    /// Remote control is on, but this caller has not yet been approved for
    /// execution / file writes / terminals on this computer.
    NeedsApproval,
    /// Like [`Self::NeedsApproval`], but the request named no device, so
    /// there is nobody this computer could approve. Refused, never parked.
    UnidentifiedCaller,
}

/// Error text when [`RelayAdmit::LocalOnly`].
pub const RELAY_LOCAL_ONLY: &str = "This action can only be done on the computer itself.";

/// The host in a refusal when its device row has no name.
pub const RELAY_HOST_FALLBACK: &str = "the computer you're connecting to";

/// The caller in a refusal when its device row has no name. The refusal is
/// read on the device that sent the request.
pub const RELAY_DEVICE_FALLBACK: &str = "this device";

/// The caller id a parked item carried before unidentified callers were
/// refused outright. The engine never records it as an approved device.
pub const UNKNOWN_CALLER: &str = "unknown";

/// What a refused relay caller reads, for each refusal. `host` and `device`
/// are device-row names when this computer knows them; `allow_once` is
/// [`relay_allow_once_method`] for the refused method. `None` for
/// [`RelayAdmit::Allow`].
pub fn relay_refusal_text(
    admit: RelayAdmit,
    allow_once: bool,
    host: Option<&str>,
    device: Option<&str>,
) -> Option<String> {
    let host = host
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(RELAY_HOST_FALLBACK);
    let device = device
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(RELAY_DEVICE_FALLBACK);
    Some(match admit {
        RelayAdmit::Allow => return None,
        RelayAdmit::LocalOnly => RELAY_LOCAL_ONLY.to_string(),
        RelayAdmit::RemoteControlOff => format!(
            "Remote control is off on {host}. On {host}, turn on Settings → Devices → \
             Allow remote control, then try again."
        ),
        RelayAdmit::NeedsApproval => {
            let choice = if allow_once {
                "Allow once or Always allow"
            } else {
                "Always allow"
            };
            format!(
                "This action from {device} needs approval on {host}. On {host}, open \
                 Settings → Devices and choose {choice}, then try again."
            )
        }
        RelayAdmit::UnidentifiedCaller => format!(
            "This action wasn't run: {host} couldn't tell which device sent it, so it \
             can't be approved. Update CodeGraff on this device, then try again."
        ),
    })
}

/// A short reason for the denial log line.
pub fn relay_refusal_reason(admit: RelayAdmit) -> &'static str {
    match admit {
        RelayAdmit::Allow => "allowed",
        RelayAdmit::RemoteControlOff => "remote_control_off",
        RelayAdmit::LocalOnly => "local_only",
        RelayAdmit::NeedsApproval => "needs_approval",
        RelayAdmit::UnidentifiedCaller => "unidentified_caller",
    }
}

/// What `GetRemoteControl` answers a caller on the host relay (#379).
///
/// A phone reads it before it lets a prompt go: `enabled` is this computer's
/// Settings → Devices → Allow remote control, and `device_allowed` says
/// whether this computer already runs the caller's prompts anyway (the
/// person chose Always allow for it, or this is a cloud sandbox), because a
/// chat2 Run from such a device executes with remote control off
/// ([`admit_remote_command`]). Present only when the request names a device
/// this computer could approve. Local IPC keeps answering `{ "enabled" }`.
/// The phone's gate is a courtesy: nothing here admits anything.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RelayRemoteControlStatus {
    pub enabled: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_allowed: Option<bool>,
}

/// The [`RelayRemoteControlStatus`] for the supplied chat2 display label.
/// `caller_approved` is the chat2 courtesy check (a sandbox host, or the
/// label appears on the chat2 Always allow list). Not direct-control consent.
///
/// A caller that names no device this computer could approve (no id, or
/// [`UNKNOWN_CALLER`]) learns the setting only.
pub fn relay_remote_control_status(
    remote_control: bool,
    caller_id: &str,
    caller_approved: bool,
) -> RelayRemoteControlStatus {
    RelayRemoteControlStatus {
        enabled: remote_control,
        device_allowed: relay_caller_identified(caller_id).then_some(caller_approved),
    }
}

/// A parked remote action waiting for a person on the host.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteApproval {
    pub id: String,
    /// `command` (chat2 drain) or `rpc` (ControlRpc).
    pub kind: String,
    pub device_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub chat_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub command_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub method: Option<String>,
    pub summary: String,
    /// Whether Settings → Devices offers "Allow once" for this item. False
    /// where one approval cannot cover the action (terminals).
    #[serde(default = "allow_once_default")]
    pub allow_once: bool,
    /// The parked request's [`RelayOnceGrant::request_digest`] (`rpc` items
    /// only). Kept on this computer: never serialized, so the approval list
    /// a peer can read does not carry it.
    #[serde(skip)]
    pub request_digest: Option<String>,
}

fn allow_once_default() -> bool {
    true
}

/// How long "Allow once" on a parked relayed action waits for the same
/// device to try that action again. Long enough to walk back to the other
/// device; short enough that a forgotten approval doesn't linger.
pub const RELAY_ALLOW_ONCE_TTL: Duration = Duration::from_secs(5 * 60);

/// Legacy identifier-only grant model for policy fixtures. Direct-control
/// admission uses the verifier's binding, not a `RelayOnceGrant`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RelayOnceGrant {
    pub device_id: String,
    pub method: String,
    /// Digest of the parked request's params (the caller id stripped), so the
    /// grant admits that request and no other.
    pub request_digest: String,
    pub granted_at: Instant,
}

impl RelayOnceGrant {
    /// Past [`RELAY_ALLOW_ONCE_TTL`] at `now`.
    pub fn expired(&self, now: Instant) -> bool {
        now.saturating_duration_since(self.granted_at) >= RELAY_ALLOW_ONCE_TTL
    }

    /// Whether this grant admits `method` with params digest `request_digest`
    /// from `device_id` at `now`. Only ever consulted after
    /// [`admit_relay_caller`] answered [`RelayAdmit::NeedsApproval`], so remote
    /// control is on and the method is not local-only; this re-checks the
    /// method class anyway so a grant can never stand in for more.
    pub fn admits(
        &self,
        device_id: &str,
        method: &str,
        request_digest: &str,
        now: Instant,
    ) -> bool {
        relay_allow_once_method(method)
            && relay_caller_identified(device_id)
            && self.device_id == device_id
            && self.method == method
            && !request_digest.is_empty()
            && self.request_digest == request_digest
            && !self.expired(now)
    }
}

/// Whether a chat2 command the host is about to drain may run.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RemoteCommandAdmit {
    /// Issued by this computer.
    Local,
    /// Remote, and either remote control is on (iOS composer) or the user
    /// approved this command / this device.
    Execute,
    /// Park it and show an approval chip. Do not mark processed.
    NeedsApproval,
}

/// Methods the host relay may serve while remote control is off. `ListHarnesses`
/// is the peer-link readiness probe; `GetRemoteControl` lets another device
/// show that this computer has not opted in. Everything else is execution,
/// filesystem, terminals, or settings mutation.
fn relay_probe_method(method: &str) -> bool {
    matches!(
        method,
        methods::GET_REMOTE_CONTROL
            | methods::GET_REMOTE_APPROVALS
            | methods::LIST_HARNESSES
            | methods::ENGINE_INFO
            | methods::ENGINE_READY
            | methods::GET_DEVICE_IDENTITY
            | methods::GET_E2EE
    )
}

/// Never served over the relay, even when remote control is on.
fn relay_local_only_method(method: &str) -> bool {
    matches!(
        method,
        methods::SET_REMOTE_CONTROL
            | methods::SET_AUTONOMY
            | methods::APPLY_UPDATE
            | methods::APPLY_HARNESS_UPDATE
            | methods::SET_HARNESS_UPDATE_POLICY
            | methods::SET_E2EE
            | methods::APPROVE_REMOTE_ACTION
            | methods::DENY_REMOTE_ACTION
            | methods::SWEEP_WORKTREE_CACHES
            | "BeginControlPairing"
            | "GetControlPairing"
            | "ConfirmControlPairing"
            | "CancelControlPairing"
            | "RevokeControlPairing"
    )
}

/// First execution / file write / terminal from a remote caller needs a local
/// approval even when remote control is on.
pub fn relay_first_action_method(method: &str) -> bool {
    matches!(
        method,
        methods::QUEUE_COMMAND
            | methods::RELAY_COMMAND
            | methods::OPEN_TERMINAL
            | methods::SUBSCRIBE_TERMINAL
            | methods::WRITE_TERMINAL
            | methods::RESIZE_TERMINAL
            | methods::CLOSE_TERMINAL
            | methods::WRITE_WORKSPACE_FILE
            | methods::ADD_REPO
            | methods::CLONE_REPO
            | methods::CREATE_REPO
            | methods::FETCH_ALL
            | methods::SWITCH_REF
            | methods::CREATE_WORKTREE
            | methods::DELETE_WORKTREE
            | methods::GRAFF_WORKTREE_ACTION
            | methods::UPSERT_PROJECT_ACTION
            | methods::DELETE_PROJECT_ACTION
            | methods::RUN_PROJECT_ACTION
            | methods::MERGE_CHANGE_REQUEST
            | methods::MCP_SERVER_ACTION
            | methods::INVOKE_NATIVE_EXTENSION
            | methods::BOT_ACTION
            | methods::RUN_BOT
            | methods::UPLOAD_COMMIT
            | methods::APPLY_CHECKOUT_GIT_ACTION
            | methods::DISCARD_WORKING_TREE
            | methods::DISCARD_WORKING_TREE_FILE
    )
}

/// Admit one ControlRpc method on the device-room **host** socket.
///
/// Local IPC is unrestricted: the GUI on this computer still talks to the
/// engine over `127.0.0.1`. This gate applies only to frames that arrived
/// through the edge relay.
pub fn admit_relay_rpc(remote_control: bool, method: &str) -> RelayAdmit {
    admit_relay_action(remote_control, method, true)
}

/// Like [`admit_relay_rpc`], with the per-caller first-action consent.
pub fn admit_relay_action(remote_control: bool, method: &str, caller_approved: bool) -> RelayAdmit {
    if relay_local_only_method(method) {
        return RelayAdmit::LocalOnly;
    }
    if !(remote_control || relay_probe_method(method)) {
        return RelayAdmit::RemoteControlOff;
    }
    if relay_first_action_method(method) && !caller_approved {
        RelayAdmit::NeedsApproval
    } else {
        RelayAdmit::Allow
    }
}

/// Whether a relay caller id names a device this computer could approve:
/// non-empty after trimming whitespace, and not [`UNKNOWN_CALLER`]. An id of
/// only whitespace names nothing anyone could recognise on an approval row.
pub fn relay_caller_identified(device_id: &str) -> bool {
    !device_id.trim().is_empty() && device_id != UNKNOWN_CALLER
}

/// The params key a relayed request names its sending device under. The host
/// reads it before the older keys (`crates/engine/src/rpc.rs`
/// `relay_caller_device`) and strips it before the method's handler runs.
pub const RELAY_CALLER_PARAM: &str = "relayDeviceId";

/// Name the sending device on a relayed request's params: the rule every
/// relay client follows (the engine's `EngineRpc::forward` on a computer,
/// `DeviceRelayClient` on iOS), pinned by
/// `apps/parity/vectors/relay-caller.json` (#418, #421, #422).
/// See `docs/test-plans/ios-relay-caller-id.md` for the rule.
///
/// Params that are not an object go as they are. An object that already
/// names a usable caller keeps it. Otherwise `device_id` is set, unless it is
/// not usable itself (then nothing is stamped, so no client sends a blank
/// caller). "Usable" is [`relay_caller_identified`]; a usable id is sent as
/// given, never trimmed. Every other key is payload and never changes.
pub fn stamp_relay_caller(mut params: serde_json::Value, device_id: &str) -> serde_json::Value {
    if let Some(obj) = params.as_object_mut()
        && relay_caller_identified(device_id)
        && !obj
            .get(RELAY_CALLER_PARAM)
            .and_then(|v| v.as_str())
            .is_some_and(relay_caller_identified)
    {
        obj.insert(
            RELAY_CALLER_PARAM.to_string(),
            serde_json::Value::String(device_id.to_string()),
        );
    }
    params
}

/// [`admit_relay_action`] for a caller id: a request that would need
/// approval but names no device is [`RelayAdmit::UnidentifiedCaller`].
pub fn admit_relay_caller(
    remote_control: bool,
    method: &str,
    caller_id: &str,
    caller_approved: bool,
) -> RelayAdmit {
    match admit_relay_action(remote_control, method, caller_approved) {
        RelayAdmit::NeedsApproval if !relay_caller_identified(caller_id) => {
            RelayAdmit::UnidentifiedCaller
        }
        verdict => verdict,
    }
}

/// Whether one "Allow once" can cover a parked call of `method`. A terminal
/// is a stream of calls (every keystroke is a `WriteTerminal`), so a
/// one-request grant would admit a single keystroke; those offer only
/// "Always allow".
pub fn relay_allow_once_method(method: &str) -> bool {
    relay_first_action_method(method)
        && !matches!(
            method,
            methods::OPEN_TERMINAL
                | methods::SUBSCRIBE_TERMINAL
                | methods::WRITE_TERMINAL
                | methods::RESIZE_TERMINAL
                | methods::CLOSE_TERMINAL
        )
}

/// Chat2 drain consent. Run/Steer from another device are Peer work and only
/// execute when remote control is on or the user approved. Interrupt and
/// question answers still drain so a phone can stop a turn it started.
pub fn admit_remote_command(
    local_device_id: &str,
    issued_by: &str,
    kind: &str,
    remote_control: bool,
    command_approved: bool,
    device_always_allowed: bool,
) -> RemoteCommandAdmit {
    if issued_by.is_empty() || issued_by == local_device_id {
        return RemoteCommandAdmit::Local;
    }
    let needs_consent = matches!(kind, "run" | "steer" | "Run" | "Steer");
    if !needs_consent {
        return RemoteCommandAdmit::Execute;
    }
    if command_approved || device_always_allowed || remote_control {
        RemoteCommandAdmit::Execute
    } else {
        RemoteCommandAdmit::NeedsApproval
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn queue_command_is_refused_until_remote_control_is_on() {
        assert_eq!(
            admit_relay_rpc(false, methods::QUEUE_COMMAND),
            RelayAdmit::RemoteControlOff
        );
        assert_eq!(
            admit_relay_rpc(true, methods::QUEUE_COMMAND),
            RelayAdmit::Allow
        );
    }

    #[test]
    fn terminals_and_file_writes_follow_the_same_gate() {
        for method in [
            methods::OPEN_TERMINAL,
            methods::WRITE_TERMINAL,
            methods::WRITE_WORKSPACE_FILE,
            methods::RELAY_COMMAND,
            methods::MCP_SERVER_ACTION,
        ] {
            assert_eq!(
                admit_relay_rpc(false, method),
                RelayAdmit::RemoteControlOff,
                "{method}"
            );
            assert_eq!(admit_relay_rpc(true, method), RelayAdmit::Allow, "{method}");
        }
    }

    #[test]
    fn repo_mutations_and_project_actions_require_first_action_approval() {
        for method in [
            methods::ADD_REPO,
            methods::CLONE_REPO,
            methods::CREATE_REPO,
            methods::FETCH_ALL,
            methods::SWITCH_REF,
            methods::GRAFF_WORKTREE_ACTION,
            methods::UPSERT_PROJECT_ACTION,
            methods::DELETE_PROJECT_ACTION,
            methods::RUN_PROJECT_ACTION,
            methods::MERGE_CHANGE_REQUEST,
        ] {
            assert_eq!(
                admit_relay_action(true, method, false),
                RelayAdmit::NeedsApproval,
                "{method} must require first-action approval over the relay"
            );
            assert_eq!(
                admit_relay_action(true, method, true),
                RelayAdmit::Allow,
                "{method} should be allowed once caller is approved"
            );
        }
    }

    #[test]
    fn autonomy_and_updates_are_never_served_over_the_relay() {
        for method in [
            methods::SET_REMOTE_CONTROL,
            methods::SET_AUTONOMY,
            methods::APPLY_UPDATE,
            methods::APPLY_HARNESS_UPDATE,
            methods::SET_E2EE,
            // Deletes files on this computer.
            methods::SWEEP_WORKTREE_CACHES,
        ] {
            assert_eq!(
                admit_relay_rpc(false, method),
                RelayAdmit::LocalOnly,
                "{method}"
            );
            assert_eq!(
                admit_relay_rpc(true, method),
                RelayAdmit::LocalOnly,
                "{method}"
            );
        }
    }

    #[test]
    fn first_remote_execution_needs_local_approval() {
        assert_eq!(
            admit_relay_action(true, methods::QUEUE_COMMAND, false),
            RelayAdmit::NeedsApproval
        );
        assert_eq!(
            admit_relay_action(true, methods::WRITE_WORKSPACE_FILE, false),
            RelayAdmit::NeedsApproval
        );
        assert_eq!(
            admit_relay_action(true, methods::OPEN_TERMINAL, true),
            RelayAdmit::Allow
        );
        assert_eq!(
            admit_relay_action(true, methods::LIST_HARNESSES, false),
            RelayAdmit::Allow
        );
    }

    #[test]
    fn probes_work_while_remote_control_is_off() {
        for method in [
            methods::GET_REMOTE_CONTROL,
            methods::LIST_HARNESSES,
            methods::ENGINE_INFO,
            methods::ENGINE_READY,
        ] {
            assert_eq!(
                admit_relay_rpc(false, method),
                RelayAdmit::Allow,
                "{method}"
            );
        }
    }

    #[test]
    fn set_remote_control_is_never_served_over_the_relay() {
        assert_eq!(
            admit_relay_rpc(false, methods::SET_REMOTE_CONTROL),
            RelayAdmit::LocalOnly
        );
        assert_eq!(
            admit_relay_rpc(true, methods::SET_REMOTE_CONTROL),
            RelayAdmit::LocalOnly
        );
    }

    fn grant(device: &str, method: &str, digest: &str, at: Instant) -> RelayOnceGrant {
        RelayOnceGrant {
            device_id: device.into(),
            method: method.into(),
            request_digest: digest.into(),
            granted_at: at,
        }
    }

    #[test]
    fn allow_once_grant_admits_only_its_device_method_request_and_lifetime() {
        let t0 = Instant::now();
        let git = methods::APPLY_CHECKOUT_GIT_ACTION;
        let g = grant("phone-1", git, "digest-a", t0);
        assert!(g.admits("phone-1", git, "digest-a", t0));
        assert!(g.admits(
            "phone-1",
            git,
            "digest-a",
            t0 + RELAY_ALLOW_ONCE_TTL - Duration::from_secs(1)
        ));
        assert!(!g.admits("phone-1", git, "digest-a", t0 + RELAY_ALLOW_ONCE_TTL));
        assert!(!g.admits("phone-2", git, "digest-a", t0), "another device");
        assert!(
            !g.admits("phone-1", methods::DISCARD_WORKING_TREE, "digest-a", t0),
            "another gated method"
        );
        assert!(
            !g.admits(
                "phone-1",
                methods::DISCARD_WORKING_TREE_FILE,
                "digest-a",
                t0
            ),
            "another gated file-discard method"
        );
        assert!(!g.admits("phone-1", git, "digest-b", t0), "another request");
        assert!(!g.admits("phone-1", git, "", t0));

        // Even a grant recorded for them never covers a local-only method,
        // an ungated one, a terminal, or an unidentified caller.
        for method in [
            methods::SET_REMOTE_CONTROL,
            methods::SET_AUTONOMY,
            methods::APPLY_UPDATE,
            methods::APPROVE_REMOTE_ACTION,
            methods::LIST_HARNESSES,
            methods::WRITE_TERMINAL,
        ] {
            assert!(
                !grant("phone-1", method, "d", t0).admits("phone-1", method, "d", t0),
                "{method}"
            );
        }
        for caller in ["", UNKNOWN_CALLER] {
            assert!(!grant(caller, git, "d", t0).admits(caller, git, "d", t0));
        }
    }

    #[test]
    fn terminals_are_not_offered_allow_once() {
        assert!(relay_allow_once_method(methods::APPLY_CHECKOUT_GIT_ACTION));
        assert!(relay_allow_once_method(methods::WRITE_WORKSPACE_FILE));
        assert!(relay_allow_once_method(methods::RELAY_COMMAND));
        for method in [
            methods::OPEN_TERMINAL,
            methods::WRITE_TERMINAL,
            methods::RESIZE_TERMINAL,
            methods::CLOSE_TERMINAL,
            methods::LIST_HARNESSES,
            methods::SET_REMOTE_CONTROL,
        ] {
            assert!(!relay_allow_once_method(method), "{method}");
        }
    }

    #[test]
    fn unidentified_callers_are_refused_not_parked() {
        let git = methods::APPLY_CHECKOUT_GIT_ACTION;
        assert_eq!(
            admit_relay_caller(true, git, "", false),
            RelayAdmit::UnidentifiedCaller
        );
        assert_eq!(
            admit_relay_caller(true, git, UNKNOWN_CALLER, false),
            RelayAdmit::UnidentifiedCaller
        );
        assert_eq!(
            admit_relay_caller(true, git, "phone-1", false),
            RelayAdmit::NeedsApproval
        );
        // The earlier gates keep their answers.
        assert_eq!(
            admit_relay_caller(false, git, "", false),
            RelayAdmit::RemoteControlOff
        );
        assert_eq!(
            admit_relay_caller(true, methods::SET_AUTONOMY, "", true),
            RelayAdmit::LocalOnly
        );
        assert_eq!(
            admit_relay_caller(true, methods::LIST_HARNESSES, "", false),
            RelayAdmit::Allow
        );
        // A sandbox host approves every caller; identity is not asked.
        assert_eq!(admit_relay_caller(true, git, "", true), RelayAdmit::Allow);
    }

    /// A caller id of only whitespace names no device anyone could recognise
    /// on an approval row: the host treats it as unidentified, the same rule
    /// `stamp_relay_caller` uses for "usable". An id with whitespace around a
    /// name is still that device's id, as sent.
    #[test]
    fn a_blank_caller_is_unidentified() {
        let git = methods::APPLY_CHECKOUT_GIT_ACTION;
        for caller in [" ", "   ", "\t", "\n", " \t\r\n ", "\u{a0}", "\u{3000}"] {
            assert!(!relay_caller_identified(caller), "{caller:?}");
            assert_eq!(
                admit_relay_caller(true, git, caller, false),
                RelayAdmit::UnidentifiedCaller,
                "{caller:?}"
            );
            assert_eq!(
                serde_json::to_value(relay_remote_control_status(false, caller, true)).unwrap(),
                serde_json::json!({ "enabled": false }),
                "{caller:?} learns only the setting"
            );
            let t0 = Instant::now();
            assert!(
                !grant(caller, git, "d", t0).admits(caller, git, "d", t0),
                "{caller:?}"
            );
        }
        for caller in [" phone-1", "phone-1 ", "\tphone-1\n"] {
            assert!(relay_caller_identified(caller), "{caller:?}");
            assert_eq!(
                admit_relay_caller(true, git, caller, false),
                RelayAdmit::NeedsApproval,
                "{caller:?}"
            );
        }
    }

    #[test]
    fn each_refusal_names_its_case_the_host_and_the_device() {
        let text =
            |admit, once, host, device| relay_refusal_text(admit, once, host, device).unwrap();
        assert_eq!(
            text(
                RelayAdmit::RemoteControlOff,
                true,
                Some("Studio Mac"),
                Some("Pocket")
            ),
            "Remote control is off on Studio Mac. On Studio Mac, turn on Settings → Devices → \
             Allow remote control, then try again."
        );
        assert_eq!(
            text(
                RelayAdmit::NeedsApproval,
                true,
                Some("Studio Mac"),
                Some("Pocket")
            ),
            "This action from Pocket needs approval on Studio Mac. On Studio Mac, open \
             Settings → Devices and choose Allow once or Always allow, then try again."
        );
        assert_eq!(
            text(
                RelayAdmit::NeedsApproval,
                false,
                Some("Studio Mac"),
                Some("Pocket")
            ),
            "This action from Pocket needs approval on Studio Mac. On Studio Mac, open \
             Settings → Devices and choose Always allow, then try again."
        );
        assert_eq!(
            text(
                RelayAdmit::UnidentifiedCaller,
                true,
                Some("Studio Mac"),
                None
            ),
            "This action wasn't run: Studio Mac couldn't tell which device sent it, so it \
             can't be approved. Update CodeGraff on this device, then try again."
        );
        assert_eq!(
            text(RelayAdmit::LocalOnly, true, Some("Studio Mac"), None),
            RELAY_LOCAL_ONLY
        );
        // Unnamed rows fall back to words the reader can place.
        let unnamed = text(RelayAdmit::NeedsApproval, true, None, Some("  "));
        assert!(unnamed.contains(RELAY_DEVICE_FALLBACK), "{unnamed}");
        assert!(unnamed.contains(RELAY_HOST_FALLBACK), "{unnamed}");
        assert_eq!(
            relay_refusal_text(RelayAdmit::Allow, true, None, None),
            None
        );
    }

    #[test]
    fn the_request_digest_never_leaves_this_computer() {
        let item = RemoteApproval {
            id: "a1".into(),
            kind: "rpc".into(),
            device_id: "phone-1".into(),
            chat_id: None,
            command_id: None,
            method: Some(methods::APPLY_CHECKOUT_GIT_ACTION.into()),
            summary: "ApplyCheckoutGitAction from Pocket".into(),
            allow_once: true,
            request_digest: Some("secret-ish-digest".into()),
        };
        let wire = serde_json::to_value(&item).unwrap();
        assert_eq!(wire["allowOnce"], true);
        assert!(wire.get("requestDigest").is_none(), "{wire}");
        assert!(!wire.to_string().contains("secret-ish-digest"));
        // An item from an engine that predates `allowOnce` keeps the button.
        let old: RemoteApproval = serde_json::from_value(serde_json::json!({
            "id": "a1", "kind": "rpc", "deviceId": "phone-1", "summary": "s",
        }))
        .unwrap();
        assert!(old.allow_once);
        assert_eq!(old.request_digest, None);
    }

    /// #379 (RC-11): what `GetRemoteControl` tells a relay caller. Fails on
    /// the base: the stub never says `deviceAllowed`.
    #[test]
    fn relay_status_says_whether_the_host_runs_an_identified_callers_prompts() {
        let wire = |on, caller, approved| {
            serde_json::to_value(relay_remote_control_status(on, caller, approved)).unwrap()
        };
        assert_eq!(
            wire(false, "phone-synthetic", false),
            serde_json::json!({ "enabled": false, "deviceAllowed": false })
        );
        assert_eq!(
            wire(false, "phone-synthetic", true),
            serde_json::json!({ "enabled": false, "deviceAllowed": true }),
            "Always allow runs this device's prompts with remote control off"
        );
        assert_eq!(
            wire(true, "phone-synthetic", false),
            serde_json::json!({ "enabled": true, "deviceAllowed": false })
        );
        // A caller this computer could never approve learns only the setting.
        for caller in ["", UNKNOWN_CALLER] {
            assert_eq!(
                wire(false, caller, true),
                serde_json::json!({ "enabled": false }),
                "{caller:?}"
            );
        }
        // The answer is what admission does: a chat2 Run from the caller runs
        // exactly when the status says remote control is on or it is allowed.
        for on in [false, true] {
            for approved in [false, true] {
                let status = relay_remote_control_status(on, "phone-synthetic", approved);
                let runs =
                    admit_remote_command("host", "phone-synthetic", "run", on, false, approved)
                        == RemoteCommandAdmit::Execute;
                assert_eq!(
                    status.enabled || status.device_allowed == Some(true),
                    runs,
                    "on={on} approved={approved}"
                );
            }
        }
    }

    /// #379: the host side of `apps/parity/vectors/remote-control-gate.json`.
    /// The replies are byte-for-byte what the phone decodes, and the
    /// settings words the phone points at are the ones this computer's own
    /// refusal names. Fails on the base: the stub omits `deviceAllowed`.
    #[test]
    fn the_remote_control_gate_vector_matches_the_host() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../apps/parity/vectors/remote-control-gate.json");
        let text = std::fs::read_to_string(&path).expect("remote-control-gate.json");
        let vector: serde_json::Value = serde_json::from_str(&text).expect("vector json");
        assert_eq!(vector["method"], methods::GET_REMOTE_CONTROL);
        assert_eq!(vector["callerParam"], "relayDeviceId");
        let refusal = relay_refusal_text(
            RelayAdmit::RemoteControlOff,
            false,
            Some("Studio Mac"),
            None,
        )
        .unwrap();
        for words in vector["copy"]["settingsPath"]
            .as_array()
            .expect("settingsPath")
        {
            let words = words.as_str().expect("settings words");
            assert!(refusal.contains(words), "{words:?} not in {refusal:?}");
        }
        let replies = vector["hostReplies"].as_array().expect("hostReplies");
        assert!(!replies.is_empty());
        for case in replies {
            let name = case["name"].as_str().unwrap_or("?");
            let status = relay_remote_control_status(
                case["remoteControl"].as_bool().expect("remoteControl"),
                case["caller"].as_str().expect("caller"),
                case["callerApproved"].as_bool().expect("callerApproved"),
            );
            assert_eq!(
                serde_json::to_value(status).unwrap(),
                case["reply"],
                "{name}"
            );
            let back: RelayRemoteControlStatus =
                serde_json::from_value(case["reply"].clone()).expect("reply reads back");
            assert_eq!(back, status, "{name}");
        }
    }

    /// #418, #421, #422 (RC-ID-1..9): the engine side of
    /// `apps/parity/vectors/relay-caller.json`. Fails on the base: the stub
    /// stamps nothing.
    #[test]
    fn the_relay_caller_vector_matches_the_engine() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../apps/parity/vectors/relay-caller.json");
        let text = std::fs::read_to_string(&path).expect("relay-caller.json");
        let vector: serde_json::Value = serde_json::from_str(&text).expect("vector json");
        assert_eq!(vector["param"], RELAY_CALLER_PARAM);
        assert_eq!(vector["unknownCaller"], UNKNOWN_CALLER);
        let cases = vector["cases"].as_array().expect("cases");
        assert!(cases.len() >= 20, "{}", cases.len());
        let mut failed = Vec::new();
        for case in cases {
            let name = case["name"].as_str().expect("name");
            let device = case["deviceId"].as_str().expect("deviceId");
            let got = stamp_relay_caller(case["params"].clone(), device);
            if got != case["stamped"] {
                failed.push(format!("{name}: got {got}, want {}", case["stamped"]));
            }
        }
        assert!(failed.is_empty(), "{}", failed.join("\n"));
    }

    /// RC-ID-4: a stamped request is one the host identifies as this device,
    /// whatever else its payload names. Fails on the base: unstamped.
    #[test]
    fn a_stamped_request_is_identified_as_the_device_that_stamped_it() {
        let stamped = stamp_relay_caller(
            serde_json::json!({ "deviceId": "mac-synthetic", "refName": "main" }),
            "phone-synthetic",
        );
        assert_eq!(stamped[RELAY_CALLER_PARAM], "phone-synthetic", "{stamped}");
        let caller = stamped[RELAY_CALLER_PARAM].as_str().unwrap_or("");
        assert!(relay_caller_identified(caller));
        assert_eq!(
            admit_relay_caller(true, methods::SWITCH_REF, caller, false),
            RelayAdmit::NeedsApproval
        );
        // And with no usable id of its own, nothing the host would identify.
        for device in ["", " ", UNKNOWN_CALLER] {
            let unstamped = stamp_relay_caller(serde_json::json!({}), device);
            assert_eq!(unstamped, serde_json::json!({}), "{device:?}");
        }
    }

    #[test]
    fn remote_run_parks_until_opt_in_or_approval() {
        assert_eq!(
            admit_remote_command("host", "phone", "run", false, false, false),
            RemoteCommandAdmit::NeedsApproval
        );
        assert_eq!(
            admit_remote_command("host", "phone", "run", true, false, false),
            RemoteCommandAdmit::Execute
        );
        assert_eq!(
            admit_remote_command("host", "phone", "run", false, true, false),
            RemoteCommandAdmit::Execute
        );
        assert_eq!(
            admit_remote_command("host", "phone", "run", false, false, true),
            RemoteCommandAdmit::Execute
        );
        assert_eq!(
            admit_remote_command("host", "host", "run", false, false, false),
            RemoteCommandAdmit::Local
        );
        assert_eq!(
            admit_remote_command("host", "phone", "interrupt", false, false, false),
            RemoteCommandAdmit::Execute
        );
    }
}

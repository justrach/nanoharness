//! Host-local trust and consent for direct-control v1. No edge membership,
//! chat2 claims or caller labels enter this state machine as credentials.

use std::collections::VecDeque;
use std::fs::File;
use std::io;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use base64::{Engine as _, engine::general_purpose::STANDARD};
use harness_proto::WorkspaceScope;
use harness_rpc::{RELAY_ALLOW_ONCE_TTL, RpcError, RpcReply, parse_params};
use harness_sync::direct_control::{Challenge, Envelope, OFFER, Purpose, valid_public_key};
use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use tokio::{sync::watch, time::Instant};

use crate::EngineProfile;
use crate::auth::{Auth, AuthState};

pub(crate) const BEGIN: &str = "BeginControlPairing";
pub(crate) const GET: &str = "GetControlPairing";
pub(crate) const CONFIRM: &str = "ConfirmControlPairing";
pub(crate) const CANCEL: &str = "CancelControlPairing";
pub(crate) const REVOKE: &str = "RevokeControlPairing";

const INVITATION_TTL: Duration = Duration::from_secs(180);
const CHALLENGE_TTL: Duration = Duration::from_secs(30);
const MAX_CHALLENGES: usize = 512;
const MAX_DEVICE_ID_BYTES: usize = 256;
const MAX_OPERATION_ID_BYTES: usize = 256;
const MAX_NONCE_BYTES: usize = 64;
const MAX_BINDINGS: usize = 256;
const MAX_GRANTS: usize = 128;

#[derive(Debug, thiserror::Error)]
pub(crate) enum Refusal {
    #[error("Direct control needs the computer's signed-in workspace.")]
    Scope,
    #[error("No active pairing invitation.")]
    Invitation,
    #[error(
        "Another device is waiting for confirmation. Check Settings → Devices on the computer."
    )]
    CandidatePending,
    #[error("The pairing details do not match the candidate shown on this computer.")]
    CandidateMismatch,
    #[error("Direct control pairing required.")]
    Unpaired,
    #[error("Direct control verification failed. Request a new proof and try again.")]
    Verification,
    #[error("Direct control settings could not be saved or read. No change was made.")]
    Store,
    #[error("Too many paired devices. Remove an unused device before pairing again.")]
    Capacity,
}

impl From<Refusal> for RpcError {
    fn from(err: Refusal) -> Self {
        Self::Failed(err.to_string())
    }
}

/// An identity and consent generation minted by a verified action, never by a
/// wire/device id. Only this module can construct one. An authentication
/// boundary, revoke or re-pair makes old pending decisions inert.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct VerifiedCaller {
    device_id: String,
    binding_id: String,
    session: u64,
}

impl VerifiedCaller {
    pub(crate) fn device_id(&self) -> &str {
        &self.device_id
    }
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Key {
    device_id: String,
    public_key: String,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Binding {
    key: Key,
    binding_id: String,
    always_allow: bool,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct StoredBindings {
    version: u32,
    account_id: String,
    host_id: String,
    workspace_id: String,
    workspace_scope: WorkspaceScope,
    bindings: Vec<Binding>,
}

struct Scope {
    path: PathBuf,
    auth: Arc<Mutex<Option<Auth>>>,
    identity: StoredBindings,
}

impl Scope {
    fn new(profile: &EngineProfile, host_id: &str, auth: Arc<Mutex<Option<Auth>>>) -> Self {
        let identity = StoredBindings {
            version: 1,
            account_id: profile.user_id().into(),
            host_id: host_id.into(),
            workspace_id: profile.org_id().into(),
            workspace_scope: profile.scope(),
            bindings: Vec::new(),
        };
        // The filename is derived from exact profile/host identity, not a
        // sanitized ID or a relay parameter; partitions cannot overwrite one another.
        let identity_bytes = serde_json::to_vec(&identity).expect("serializable scope");
        let name = format!("{:x}.json", Sha256::digest(&identity_bytes));
        let path = profile.device_root().join("direct-control-v1").join(name);
        Self {
            path,
            auth,
            identity,
        }
    }

    fn read(&self) -> io::Result<StoredBindings> {
        let file = match File::open(&self.path) {
            Ok(file) => file,
            Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(self.identity.clone()),
            Err(err) => return Err(err),
        };
        let saved: StoredBindings = serde_json::from_reader(file)?;
        if saved.version != self.identity.version
            || saved.account_id != self.identity.account_id
            || saved.host_id != self.identity.host_id
            || saved.workspace_id != self.identity.workspace_id
            || saved.workspace_scope != self.identity.workspace_scope
            || saved.bindings.len() > MAX_BINDINGS
            || saved.bindings.iter().enumerate().any(|(i, binding)| {
                !valid_device_id(&binding.key.device_id, &saved.host_id)
                    || !valid_public_key(&binding.key.public_key)
                    || uuid::Uuid::parse_str(&binding.binding_id).is_err()
                    || saved.bindings[..i].iter().any(|prev| {
                        prev.key.device_id == binding.key.device_id
                            || prev.binding_id == binding.binding_id
                    })
            })
        {
            return Err(io::Error::other("invalid direct-control bindings"));
        }
        Ok(saved)
    }

    fn write(&self, value: &StoredBindings) -> io::Result<()> {
        let dir = self.path.parent().expect("bindings parent directory");
        std::fs::create_dir_all(dir)?;
        let mut temp = tempfile::NamedTempFile::new_in(dir)?;
        serde_json::to_writer(&mut temp, value)?;
        temp.as_file().sync_all()?;
        temp.persist(&self.path).map_err(|err| err.error)?;
        Ok(())
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Candidate {
    #[serde(flatten)]
    key: Key,
    code: String,
}

struct Invitation {
    id: String,
    expires: Instant,
    candidate: Option<Candidate>,
}

struct Nonce {
    value: String,
    purpose: Purpose,
    expires: Instant,
}

struct Grant {
    caller: VerifiedCaller,
    method: String,
    request_digest: String,
    expires: Instant,
}

/// Used under the registry's direct-control lock. Freshness, consent, and the
/// remote-control preference are checked before releasing that lock for dispatch.
#[derive(Default)]
pub(crate) struct DirectControls {
    scope: Option<Scope>,
    stored: Option<StoredBindings>,
    auth_rx: Option<watch::Receiver<AuthState>>,
    session: u64,
    invitation: Option<Invitation>,
    challenges: VecDeque<Nonce>,
    grants: Vec<Grant>,
}

impl DirectControls {
    pub(crate) fn new(
        profile: &EngineProfile,
        host_id: &str,
        auth: Arc<Mutex<Option<Auth>>>,
    ) -> Self {
        if profile.scope() == WorkspaceScope::Local {
            return Self::default();
        }
        let scope = Scope::new(profile, host_id, auth);
        let stored = scope.read().ok();
        Self {
            scope: Some(scope),
            stored,
            ..Self::default()
        }
    }

    /// Refresh against live local Auth. Its watch version changes on sign-in,
    /// sign-out and workspace switches, but not same-workspace token refreshes.
    /// Even a switch away and back between direct requests drops old proofs/grants.
    pub(crate) fn refresh_auth(&mut self) -> bool {
        let Some(scope) = &self.scope else {
            return false;
        };
        let auth = scope
            .auth
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let Some(auth) = auth else {
            if self.auth_rx.take().is_some() {
                self.clear_transient();
            }
            return false;
        };
        let receiver = auth.watch_state();
        let replaced = self
            .auth_rx
            .as_ref()
            .is_none_or(|old| !old.same_channel(&receiver));
        if replaced {
            self.auth_rx = Some(receiver);
        }
        let state = self
            .auth_rx
            .as_mut()
            .expect("Auth watcher")
            .borrow_and_update();
        let active = match scope.identity.workspace_scope {
            WorkspaceScope::Development if !auth.codegraff_enabled() => {
                auth.user_id().as_deref() == Some(scope.identity.account_id.as_str())
            }
            WorkspaceScope::Synced if auth.codegraff_enabled() => {
                state
                    .user()
                    .is_some_and(|user| user.id == scope.identity.account_id)
                    && state.org_id() == Some(scope.identity.workspace_id.as_str())
            }
            _ => false,
        } && !scope.identity.account_id.is_empty()
            && !scope.identity.host_id.is_empty();
        let changed = state.has_changed();
        drop(state);
        if replaced || changed {
            self.clear_transient();
        }
        active
    }

    pub(crate) fn clear_transient(&mut self) {
        self.session = self.session.wrapping_add(1);
        self.invitation = None;
        self.challenges.clear();
        self.grants.clear();
    }

    fn active(&mut self) -> Result<(), Refusal> {
        if !self.refresh_auth() {
            return Err(Refusal::Scope);
        }
        if self.stored.is_none() {
            return Err(Refusal::Store);
        }
        Ok(())
    }

    fn prune(&mut self, now: Instant) {
        if self
            .invitation
            .as_ref()
            .is_some_and(|invite| now >= invite.expires)
        {
            self.clear_invitation();
        }
        self.challenges.retain(|nonce| now < nonce.expires);
        self.grants.retain(|grant| now < grant.expires);
    }

    fn clear_invitation(&mut self) {
        self.invitation = None;
        self.challenges
            .retain(|nonce| nonce.purpose != Purpose::Pair);
    }

    pub(crate) fn challenge(
        &mut self,
        purpose: Purpose,
        local_host_id: &str,
        now: Instant,
    ) -> Result<Challenge, Refusal> {
        self.active()?;
        self.prune(now);
        let stored = self.stored.as_ref().ok_or(Refusal::Store)?;
        if stored.host_id != local_host_id {
            return Err(Refusal::Scope);
        }
        let pairing_id = match purpose {
            Purpose::Pair => self
                .invitation
                .as_ref()
                .ok_or(Refusal::Invitation)?
                .id
                .clone(),
            Purpose::Action => String::new(),
        };
        let mut random = [0u8; 32];
        OsRng.fill_bytes(&mut random);
        let nonce = STANDARD.encode(random);
        if self.challenges.len() == MAX_CHALLENGES {
            self.challenges.pop_front();
        }
        self.challenges.push_back(Nonce {
            value: nonce.clone(),
            purpose,
            expires: now + CHALLENGE_TTL,
        });
        Ok(Challenge {
            account_id: stored.account_id.clone(),
            host_id: stored.host_id.clone(),
            nonce,
            pairing_id,
        })
    }

    fn challenge_index(
        &mut self,
        proof: &Envelope,
        purpose: Purpose,
        local_host_id: &str,
        now: Instant,
    ) -> Result<usize, Refusal> {
        self.active()?;
        self.prune(now);
        let stored = self.stored.as_ref().ok_or(Refusal::Store)?;
        if stored.host_id != local_host_id
            || proof.account_id != stored.account_id
            || proof.host_id != stored.host_id
            || !valid_device_id(&proof.device_id, &stored.host_id)
            || proof.operation_id.is_empty()
            || proof.operation_id.len() > MAX_OPERATION_ID_BYTES
            || proof.nonce.len() > MAX_NONCE_BYTES
            || proof.signature.len() != 88
        {
            return Err(Refusal::Verification);
        }
        match purpose {
            Purpose::Pair => {
                let invite = self.invitation.as_ref().ok_or(Refusal::Invitation)?;
                if invite.id != proof.pairing_id || proof.method != OFFER {
                    return Err(Refusal::Verification);
                }
            }
            Purpose::Action if !proof.pairing_id.is_empty() => return Err(Refusal::Verification),
            Purpose::Action => {}
        }
        self.challenges
            .iter()
            .position(|nonce| nonce.purpose == purpose && nonce.value == proof.nonce)
            .ok_or(Refusal::Verification)
    }

    pub(crate) fn offer(
        &mut self,
        proof: &Envelope,
        host: &str,
        now: Instant,
    ) -> Result<String, Refusal> {
        let ix = self.challenge_index(proof, Purpose::Pair, host, now)?;
        // The pair body is exactly the two bytes `{}` (RFC 4648 Base64 `e30=`).
        if proof.body != "e30=" || !proof.verifies(Purpose::Pair, b"{}") {
            return Err(Refusal::Verification);
        }
        self.challenges.remove(ix);
        let invite = self.invitation.as_mut().ok_or(Refusal::Invitation)?;
        if let Some(waiting) = &invite.candidate {
            if waiting.key.device_id == proof.device_id
                && waiting.key.public_key == proof.public_key
            {
                return Ok(waiting.code.clone());
            }
            return Err(Refusal::CandidatePending);
        }
        let code = proof.pairing_code();
        invite.candidate = Some(Candidate {
            key: Key {
                device_id: proof.device_id.clone(),
                public_key: proof.public_key.clone(),
            },
            code: code.clone(),
        });
        Ok(code)
    }

    pub(crate) fn authenticate(
        &mut self,
        proof: &Envelope,
        host: &str,
        now: Instant,
    ) -> Result<(VerifiedCaller, Vec<u8>), Refusal> {
        let ix = self.challenge_index(proof, Purpose::Action, host, now)?;
        let binding = self
            .stored
            .as_ref()
            .and_then(|saved| {
                saved.bindings.iter().find(|binding| {
                    binding.key.device_id == proof.device_id
                        && binding.key.public_key == proof.public_key
                })
            })
            .ok_or(Refusal::Unpaired)?;
        let body = proof.body_bytes().ok_or(Refusal::Verification)?;
        if !proof.verifies(Purpose::Action, &body) {
            return Err(Refusal::Verification);
        }
        self.challenges.remove(ix);
        Ok((
            VerifiedCaller {
                device_id: binding.key.device_id.clone(),
                binding_id: binding.binding_id.clone(),
                session: self.session,
            },
            body,
        ))
    }

    fn binding(&self, caller: &VerifiedCaller) -> Option<&Binding> {
        if caller.session != self.session {
            return None;
        }
        self.stored
            .as_ref()?
            .bindings
            .iter()
            .find(|binding| binding.binding_id == caller.binding_id)
    }

    pub(crate) fn current(&self, caller: &VerifiedCaller) -> bool {
        self.binding(caller).is_some()
    }

    pub(crate) fn always_allowed(&self, caller: &VerifiedCaller) -> bool {
        self.binding(caller)
            .is_some_and(|binding| binding.always_allow)
    }

    pub(crate) fn take_grant(
        &mut self,
        caller: &VerifiedCaller,
        method: &str,
        digest: &str,
        now: Instant,
    ) -> bool {
        if !self.current(caller) || !harness_rpc::relay_allow_once_method(method) {
            return false;
        }
        self.prune(now);
        let Some(ix) = self
            .grants
            .iter()
            .position(|g| &g.caller == caller && g.method == method && g.request_digest == digest)
        else {
            return false;
        };
        self.grants.swap_remove(ix);
        true
    }

    pub(crate) fn grant(
        &mut self,
        caller: &VerifiedCaller,
        method: &str,
        digest: Option<&str>,
        always: bool,
        now: Instant,
    ) -> Result<(), RpcError> {
        self.active()?;
        if !self.current(caller) {
            return Err(RpcError::Failed("unknown remote approval".into()));
        }
        if always {
            let mut next = self.stored.clone().ok_or(Refusal::Store)?;
            if let Some(binding) = next
                .bindings
                .iter_mut()
                .find(|b| b.binding_id == caller.binding_id)
            {
                binding.always_allow = true;
            }
            self.commit(next)?;
            self.grants.retain(|grant| &grant.caller != caller);
        } else {
            let Some(digest) = digest.filter(|_| harness_rpc::relay_allow_once_method(method))
            else {
                return Err(RpcError::Failed(
                    "This action requires Always allow.".into(),
                ));
            };
            self.prune(now);
            self.grants.retain(|g| {
                &g.caller != caller || g.method != method || g.request_digest != digest
            });
            if self.grants.len() == MAX_GRANTS {
                self.grants.remove(0);
            }
            self.grants.push(Grant {
                caller: caller.clone(),
                method: method.into(),
                request_digest: digest.into(),
                expires: now + RELAY_ALLOW_ONCE_TTL,
            });
        }
        Ok(())
    }

    fn commit(&mut self, next: StoredBindings) -> Result<(), Refusal> {
        self.scope
            .as_ref()
            .ok_or(Refusal::Scope)?
            .write(&next)
            .map_err(|_| Refusal::Store)?;
        self.stored = Some(next);
        Ok(())
    }

    fn view(&self) -> Value {
        let devices: Vec<_> = self
            .stored
            .as_ref()
            .into_iter()
            .flat_map(|saved| &saved.bindings)
            .map(|binding| &binding.key)
            .collect();
        json!({
            "pairingId": self.invitation.as_ref().map(|invite| &invite.id),
            "candidate": self.invitation.as_ref().and_then(|invite| invite.candidate.as_ref()),
            "pairedDevices": devices,
        })
    }

    pub(crate) fn admin(
        &mut self,
        method: &str,
        params: Value,
        now: Instant,
    ) -> Result<RpcReply, RpcError> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Empty {}
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase", deny_unknown_fields)]
        struct Confirm {
            pairing_id: String,
            device_id: String,
            public_key: String,
            code: String,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase", deny_unknown_fields)]
        struct Cancel {
            pairing_id: String,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase", deny_unknown_fields)]
        struct Revoke {
            device_id: String,
            public_key: String,
        }

        if method == GET {
            let _: Empty = parse_params(params)?;
            if !self.refresh_auth() {
                return RpcReply::value(
                    &json!({ "pairingId": null, "candidate": null, "pairedDevices": [] }),
                );
            }
            self.active()?;
            self.prune(now);
            return RpcReply::value(&self.view());
        }
        self.active()?;
        self.prune(now);
        match method {
            BEGIN => {
                let _: Empty = parse_params(params)?;
                self.clear_invitation();
                self.invitation = Some(Invitation {
                    id: crate::new_id(),
                    expires: now + INVITATION_TTL,
                    candidate: None,
                });
            }
            CONFIRM => {
                let p: Confirm = parse_params(params)?;
                let invite = self.invitation.as_ref().ok_or(Refusal::Invitation)?;
                let candidate = invite
                    .candidate
                    .as_ref()
                    .ok_or(Refusal::CandidateMismatch)?;
                if invite.id != p.pairing_id
                    || candidate.key.device_id != p.device_id
                    || candidate.key.public_key != p.public_key
                    || candidate.code != p.code
                {
                    return Err(Refusal::CandidateMismatch.into());
                }
                let mut next = self.stored.clone().ok_or(Refusal::Store)?;
                next.bindings
                    .retain(|binding| binding.key.device_id != p.device_id);
                if next.bindings.len() >= MAX_BINDINGS {
                    return Err(Refusal::Capacity.into());
                }
                next.bindings.push(Binding {
                    key: candidate.key.clone(),
                    binding_id: crate::new_id(),
                    always_allow: false,
                });
                self.commit(next)?;
                self.clear_invitation();
                // Pre-confirm proofs (including a re-pair with the same key) and
                // the former binding's unspent grants cannot survive rotation.
                self.challenges
                    .retain(|nonce| nonce.purpose != Purpose::Action);
                self.grants
                    .retain(|grant| grant.caller.device_id != p.device_id);
            }
            CANCEL => {
                let p: Cancel = parse_params(params)?;
                if self
                    .invitation
                    .as_ref()
                    .is_none_or(|invite| invite.id != p.pairing_id)
                {
                    return Err(Refusal::Invitation.into());
                }
                self.clear_invitation();
            }
            REVOKE => {
                let p: Revoke = parse_params(params)?;
                let mut next = self.stored.clone().ok_or(Refusal::Store)?;
                let count = next.bindings.len();
                next.bindings
                    .retain(|b| b.key.device_id != p.device_id || b.key.public_key != p.public_key);
                if next.bindings.len() == count {
                    return Err(RpcError::Failed("Unknown paired device key.".into()));
                }
                self.commit(next)?;
                self.challenges
                    .retain(|nonce| nonce.purpose != Purpose::Action);
                self.grants
                    .retain(|grant| grant.caller.device_id != p.device_id);
                if self
                    .invitation
                    .as_ref()
                    .and_then(|invite| invite.candidate.as_ref())
                    .is_some_and(|candidate| candidate.key.device_id == p.device_id)
                {
                    self.clear_invitation();
                }
            }
            _ => return Err(RpcError::UnknownMethod(method.into())),
        }
        RpcReply::value(&self.view())
    }
}

fn valid_device_id(device_id: &str, host: &str) -> bool {
    harness_rpc::relay_caller_identified(device_id)
        && device_id != host
        && device_id.len() <= MAX_DEVICE_ID_BYTES
        && !device_id.trim().is_empty()
        && !device_id.chars().any(char::is_control)
}

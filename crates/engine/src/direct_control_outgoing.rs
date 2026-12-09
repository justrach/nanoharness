//! Desktop candidate-side signing using the engine's existing device key.

use base64::{Engine as _, engine::general_purpose::STANDARD};
use harness_proto::WorkspaceScope;
use harness_rpc::{DirectControlSigner, LinkCacheConfig, RpcError};
use harness_sync::{
    DeviceKeypair,
    direct_control::{Challenge, Envelope, Purpose},
};
use std::sync::{Arc, Mutex, PoisonError};

use crate::{Auth, EngineCore, EngineProfile};

impl EngineCore {
    /// Configure a peer cache to sign with this engine's own device key in the
    /// resolved runtime profile. This does not establish enrollment with peers.
    pub fn configure_direct_control_links(
        &self,
        config: &mut LinkCacheConfig,
        profile: &EngineProfile,
    ) {
        config.direct_control = if profile.scope() == self.workspace_scope
            && profile.scope() != WorkspaceScope::Local
        {
            Some(Arc::new(OutgoingDirectControl {
                auth: self.auth.clone(),
                profile: profile.clone(),
                device_id: self.device_id.clone(),
                keys: self.registry.ensure_device_keys(),
            }))
        } else {
            None
        };
    }
}

struct OutgoingDirectControl {
    auth: Arc<Mutex<Option<Auth>>>,
    profile: EngineProfile,
    device_id: String,
    keys: DeviceKeypair,
}

impl DirectControlSigner for OutgoingDirectControl {
    fn account_id(&self) -> Option<String> {
        // An old runtime must not borrow the identity of a different login or workspace.
        let auth = self
            .auth
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()?;
        let account_id = self.profile.user_id();
        let same_scope = match self.profile.scope() {
            WorkspaceScope::Development if !auth.codegraff_enabled() => {
                auth.user_id().as_deref() == Some(account_id)
            }
            WorkspaceScope::Synced if auth.codegraff_enabled() => {
                let state = auth.state();
                state.user().is_some_and(|user| user.id == account_id)
                    && state.org_id() == Some(self.profile.org_id())
            }
            _ => false,
        };
        (same_scope && !account_id.is_empty()).then(|| account_id.to_string())
    }

    fn sign(
        &self,
        challenge: Challenge,
        purpose: Purpose,
        method: &str,
        body: &[u8],
    ) -> Result<Envelope, RpcError> {
        if self.account_id().as_deref() != Some(challenge.account_id.as_str()) {
            return Err(RpcError::Failed(
                "Direct control account has changed.".into(),
            ));
        }
        Ok(sign_request(
            &self.keys,
            &self.device_id,
            crate::new_id(),
            challenge,
            purpose,
            method,
            body,
        ))
    }
}

fn sign_request(
    keys: &DeviceKeypair,
    device_id: &str,
    operation_id: String,
    challenge: Challenge,
    purpose: Purpose,
    method: &str,
    body: &[u8],
) -> Envelope {
    let mut envelope = Envelope {
        account_id: challenge.account_id,
        host_id: challenge.host_id,
        device_id: device_id.to_string(),
        public_key: STANDARD.encode(keys.verifying_key()),
        pairing_id: challenge.pairing_id,
        nonce: challenge.nonce,
        operation_id,
        method: method.to_string(),
        body: STANDARD.encode(body),
        signature: String::new(),
    };
    envelope.signature = STANDARD.encode(keys.sign(&envelope.signing_bytes(purpose, body)));
    envelope
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::Deserialize;

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Fixture {
        version: u8,
        fixture_seed_hex: String,
        pairing_code: String,
        vectors: Vec<Vector>,
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Vector {
        purpose: Purpose,
        envelope: Envelope,
        message_hex: String,
    }

    fn from_hex(s: &str) -> Vec<u8> {
        assert!(s.len().is_multiple_of(2));
        (0..s.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap())
            .collect()
    }

    #[test]
    fn sender_matches_shared_direct_control_v1_vectors() {
        let fixture: Fixture = serde_json::from_str(include_str!(
            "../../../protocol/desktop/direct-control-v1.json"
        ))
        .unwrap();
        assert_eq!(fixture.version, 1);
        let seed = from_hex(&fixture.fixture_seed_hex);
        let keys = DeviceKeypair::from_bytes(seed.try_into().unwrap(), [0; 32]);
        let mut tested_opaque_body = false;
        for vector in fixture.vectors {
            let expected = vector.envelope;
            let body = expected.body_bytes().unwrap();
            if expected.method == "UploadCommit" {
                assert_eq!(
                    body,
                    "{\"fileName\":\"synthetic e\u{0301} ✨.png\", \"uploadId\":\"fixture\"}"
                        .as_bytes()
                );
                tested_opaque_body = true;
            }
            let challenge = Challenge {
                account_id: expected.account_id.clone(),
                host_id: expected.host_id.clone(),
                pairing_id: expected.pairing_id.clone(),
                nonce: expected.nonce.clone(),
            };
            let signed = sign_request(
                &keys,
                &expected.device_id,
                expected.operation_id.clone(),
                challenge,
                vector.purpose,
                &expected.method,
                &body,
            );
            assert_eq!(
                signed.signing_bytes(vector.purpose, &body),
                from_hex(&vector.message_hex)
            );
            assert_eq!(
                serde_json::to_value(&signed).unwrap(),
                serde_json::to_value(expected).unwrap()
            );
            if vector.purpose == Purpose::Pair {
                assert_eq!(signed.pairing_code(), fixture.pairing_code);
            }
        }
        assert!(
            tested_opaque_body,
            "fixture must exercise Unicode and whitespace"
        );
    }
}

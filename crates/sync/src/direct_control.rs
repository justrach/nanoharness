//! Direct-control v1 wire encoding. This domain is not chat2 or vault trust.

use base64::{Engine as _, engine::general_purpose::STANDARD};
use ed25519_dalek::{Signature, VerifyingKey};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

pub const CHALLENGE: &str = "DirectControlChallengeV1";
pub const OFFER: &str = "DirectControlOfferV1";
pub const CALL: &str = "DirectControlCallV1";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Purpose {
    Pair,
    Action,
}

impl Purpose {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pair => "pair",
            Self::Action => "action",
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Challenge {
    pub account_id: String,
    pub host_id: String,
    pub nonce: String,
    pub pairing_id: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Envelope {
    pub account_id: String,
    pub host_id: String,
    pub device_id: String,
    pub public_key: String,
    pub pairing_id: String,
    pub nonce: String,
    pub operation_id: String,
    pub method: String,
    pub body: String,
    pub signature: String,
}

impl Envelope {
    /// Decode using the canonical padded standard Base64 alphabet. The RPC
    /// frame limit bounds the encoded body; shorter fields are bounded by the host.
    pub fn body_bytes(&self) -> Option<Vec<u8>> {
        STANDARD.decode(&self.body).ok()
    }

    pub fn signing_bytes(&self, purpose: Purpose, body: &[u8]) -> Vec<u8> {
        let mut message = b"codegraff/direct-control/v1\0".to_vec();
        append_fields(
            &mut message,
            &[
                purpose.as_str(),
                &self.account_id,
                &self.host_id,
                &self.device_id,
                &self.public_key,
                &self.pairing_id,
                &self.nonce,
                &self.operation_id,
                &self.method,
            ],
        );
        message.extend_from_slice(&Sha256::digest(body));
        message
    }

    /// Verify a proof of possession. The host separately checks scope, challenge
    /// lifetime and, on calls, that this exact key was confirmed locally.
    pub fn verifies(&self, purpose: Purpose, body: &[u8]) -> bool {
        let Some(key) = decode_key(&self.public_key) else {
            return false;
        };
        let Ok(sig) = STANDARD.decode(&self.signature) else {
            return false;
        };
        let Ok(sig) = Signature::from_slice(&sig) else {
            return false;
        };
        key.verify_strict(&self.signing_bytes(purpose, body), &sig)
            .is_ok()
    }

    pub fn pairing_code(&self) -> String {
        pairing_code(
            &self.account_id,
            &self.host_id,
            &self.pairing_id,
            &self.device_id,
            &self.public_key,
        )
    }
}

pub fn valid_public_key(public_key: &str) -> bool {
    decode_key(public_key).is_some()
}

fn decode_key(public_key: &str) -> Option<VerifyingKey> {
    if public_key.len() != 44 {
        return None;
    }
    let raw: [u8; 32] = STANDARD.decode(public_key).ok()?.try_into().ok()?;
    let key = VerifyingKey::from_bytes(&raw).ok()?;
    (!key.is_weak()).then_some(key)
}

pub fn pairing_code(
    account_id: &str,
    host_id: &str,
    pairing_id: &str,
    device_id: &str,
    public_key: &str,
) -> String {
    let mut message = b"codegraff/direct-pair/v1\0".to_vec();
    append_fields(
        &mut message,
        &[account_id, host_id, pairing_id, device_id, public_key],
    );
    let digest = Sha256::digest(&message);
    format!(
        "{:02x}{:02x}-{:02x}{:02x}-{:02x}{:02x}",
        digest[0], digest[1], digest[2], digest[3], digest[4], digest[5]
    )
}

fn append_fields(message: &mut Vec<u8>, fields: &[&str]) {
    for field in fields {
        let len = u32::try_from(field.len()).expect("length-prefixed field larger than 4 GiB");
        message.extend_from_slice(&len.to_be_bytes());
        message.extend_from_slice(field.as_bytes());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn direct_control_v1_matches_shared_wire_vectors() {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Fixture {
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
        let fixture: Fixture = serde_json::from_str(include_str!(
            "../../../protocol/desktop/direct-control-v1.json"
        ))
        .unwrap();
        assert!(fixture.vectors.iter().any(|v| v.purpose == Purpose::Pair));
        assert!(fixture.vectors.iter().any(|v| v.purpose == Purpose::Action));
        for vector in fixture.vectors {
            let envelope = vector.envelope;
            let body = envelope.body_bytes().unwrap();
            let bytes = envelope.signing_bytes(vector.purpose, &body);
            let hex: String = bytes.iter().map(|byte| format!("{byte:02x}")).collect();
            assert_eq!(hex, vector.message_hex);
            assert!(envelope.verifies(vector.purpose, &body));
            assert!(!envelope.verifies(vector.purpose, b"{} "));
            let wrong_purpose = match vector.purpose {
                Purpose::Pair => {
                    assert_eq!(envelope.pairing_code(), fixture.pairing_code);
                    Purpose::Action
                }
                Purpose::Action => Purpose::Pair,
            };
            assert!(!envelope.verifies(wrong_purpose, &body));
        }
    }
}

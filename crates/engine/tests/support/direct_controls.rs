//! Synthetic peer on the actual pairing/proof RPC surface. No credentials or host-key fixture.
#![allow(dead_code)] // Each integration target uses a different subset.

use std::{path::Path, sync::Arc};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use harness_engine::rpc::RemoteRelayRpc;
use harness_engine::{Auth, AuthConfig, EngineCore, EngineProfile, HarnessRegistry, RelayRpc};
use harness_proto::HarnessId;
use harness_rpc::{DirectControlSigner, RpcError, RpcReply, RpcService, methods};
use harness_sync::{
    DeviceKeypair,
    direct_control::{CALL, CHALLENGE, Challenge, Envelope, OFFER, Purpose},
};
use serde_json::{Value, json};

pub const ACCOUNT: &str = "fixture-account";
pub const ORG: &str = "fixture-workspace";
pub const HOST: &str = "host-synthetic";

pub fn development_auth(path: &Path, account: &str) -> Auth {
    let mut config = AuthConfig::new("http://127.0.0.1:1", path);
    config.dev_user_id = account.into();
    Auth::new(config)
}

pub fn assemble_host(path: &Path, account: &str, org: &str, host: &str) -> EngineCore {
    std::fs::create_dir_all(path).unwrap();
    std::fs::write(path.join("device-id"), host).unwrap();
    let core = EngineCore::assemble_with_profile(
        EngineProfile::development(path, org, account),
        Arc::new(HarnessRegistry::new()),
        HarnessId::Mock,
        None,
    )
    .expect("synthetic engine");
    core.set_auth(development_auth(path, account));
    core
}

pub fn with_stub(core: &EngineCore, inner: Arc<dyn RpcService>) -> Arc<dyn RpcService> {
    Arc::new(RemoteRelayRpc::new(
        RelayRpc::wrap_named(
            inner,
            core.registry.clone(),
            &core.device_id,
            Arc::new(|_| None),
        ),
        &core.device_id,
    ))
}

pub async fn unary(
    service: &dyn RpcService,
    method: &str,
    params: Value,
) -> Result<Value, RpcError> {
    service.handle(method, params).await?.into_value()
}

pub async fn challenge(relay: &dyn RpcService, purpose: Purpose) -> Result<Challenge, RpcError> {
    let reply = unary(relay, CHALLENGE, json!({ "purpose": purpose })).await?;
    Ok(serde_json::from_value(reply).expect("v1 challenge"))
}

#[derive(Clone)]
pub struct Peer {
    pub id: String,
    pub account: String,
    pub keys: DeviceKeypair,
}

impl Peer {
    pub fn new(device: &str, seed: u8) -> Self {
        Self {
            id: device.into(),
            account: ACCOUNT.into(),
            keys: DeviceKeypair::from_bytes([seed; 32], [0; 32]),
        }
    }

    pub fn public_key(&self) -> String {
        // DeviceKeypair's convenience encoder is chat2 URL-safe, unpadded
        // Base64; direct-control v1 uses standard padded Base64 instead.
        STANDARD.encode(self.keys.verifying_key())
    }

    pub fn envelope(
        &self,
        challenge: Challenge,
        purpose: Purpose,
        method: &str,
        body: &[u8],
    ) -> Envelope {
        let mut envelope = Envelope {
            account_id: challenge.account_id,
            host_id: challenge.host_id,
            device_id: self.id.clone(),
            public_key: self.public_key(),
            nonce: challenge.nonce,
            pairing_id: challenge.pairing_id,
            operation_id: uuid::Uuid::new_v4().to_string(),
            method: method.into(),
            body: STANDARD.encode(body),
            signature: String::new(),
        };
        self.sign_envelope(&mut envelope, purpose, body);
        envelope
    }

    pub fn sign_envelope(&self, envelope: &mut Envelope, purpose: Purpose, body: &[u8]) {
        envelope.signature =
            STANDARD.encode(self.keys.sign(&envelope.signing_bytes(purpose, body)));
    }

    pub async fn action(&self, relay: &dyn RpcService, method: &str, body: &Value) -> Envelope {
        let challenge = challenge(relay, Purpose::Action)
            .await
            .expect("action challenge");
        self.envelope(
            challenge,
            Purpose::Action,
            method,
            &serde_json::to_vec(body).unwrap(),
        )
    }

    pub async fn call(
        &self,
        relay: &dyn RpcService,
        method: &str,
        body: Value,
    ) -> Result<Value, RpcError> {
        let proof = self.action(relay, method, &body).await;
        submit(relay, &proof).await?.into_value()
    }

    pub async fn offer(&self, relay: &dyn RpcService) -> (Envelope, Value) {
        let challenge = challenge(relay, Purpose::Pair)
            .await
            .expect("pair challenge");
        let offer = self.envelope(challenge, Purpose::Pair, OFFER, b"{}");
        let confirm = offer_confirmation(relay, &offer).await.expect("pair offer");
        (offer, confirm)
    }

    pub async fn pair(&self, admin: &dyn RpcService, relay: &dyn RpcService) {
        unary(admin, "BeginControlPairing", json!({}))
            .await
            .unwrap();
        let (_, confirm) = self.offer(relay).await;
        unary(admin, "ConfirmControlPairing", confirm)
            .await
            .unwrap();
    }
}

impl DirectControlSigner for Peer {
    fn account_id(&self) -> Option<String> {
        Some(self.account.clone())
    }

    fn sign(
        &self,
        challenge: Challenge,
        purpose: Purpose,
        method: &str,
        body: &[u8],
    ) -> Result<Envelope, RpcError> {
        assert_eq!(challenge.account_id, self.account);
        Ok(self.envelope(challenge, purpose, method, body))
    }
}

pub async fn offer_confirmation(
    relay: &dyn RpcService,
    offer: &Envelope,
) -> Result<Value, RpcError> {
    let result = unary(relay, OFFER, serde_json::to_value(offer).unwrap()).await?;
    let code = offer.pairing_code();
    assert_eq!(result["code"], code);
    Ok(
        json!({ "pairingId": offer.pairing_id, "deviceId": offer.device_id, "publicKey": offer.public_key, "code": code }),
    )
}

pub async fn submit(relay: &dyn RpcService, proof: &Envelope) -> Result<RpcReply, RpcError> {
    relay
        .handle(CALL, serde_json::to_value(proof).unwrap())
        .await
}

pub async fn resolve(
    admin: &dyn RpcService,
    id: &str,
    allow: bool,
    always: bool,
) -> Result<Value, RpcError> {
    if allow {
        unary(
            admin,
            methods::APPROVE_REMOTE_ACTION,
            json!({ "id": id, "always": always }),
        )
        .await
    } else {
        unary(admin, methods::DENY_REMOTE_ACTION, json!({ "id": id })).await
    }
}

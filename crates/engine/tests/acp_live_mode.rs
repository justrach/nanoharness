//! Real ACP peer -> engine -> workspace config consumed by the desktop composer.
#![cfg(unix)]

use std::{sync::Arc, time::Duration};

use harness_adapters::AcpHarness;
use harness_doc::{
    MessagePart, MessageRole, SessionCommandPayload, TranscriptUpdate,
    transcript_delta::apply_transcript_frame,
};
use harness_engine::{EngineCore, HarnessRegistry};
use harness_proto::{ChatConfig, HarnessId, RunRequest, SandboxLevel};
use harness_rpc::methods;
use serde_json::{Value, json};

async fn verify_update(scenario: &str) {
    let chats: Value =
        serde_json::from_str(include_str!("../../../protocol/desktop/acp-live-mode.json")).unwrap();
    let chat = chats[0]["id"].as_str().unwrap();
    let other = chats[1]["id"].as_str().unwrap();
    let initial: ChatConfig = serde_json::from_value(chats[1]["config"].clone()).unwrap();
    let mut expected: ChatConfig = serde_json::from_value(chats[0]["config"].clone()).unwrap();
    if scenario == "mode-only" {
        expected.model = initial.model.clone();
    }

    let dir = tempfile::tempdir().unwrap();
    let registry = HarnessRegistry::new();
    let fixture =
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/acp-live-mode.py");
    registry.register(Arc::new(AcpHarness::devin().with_executable(fixture)));
    let core =
        EngineCore::assemble(dir.path(), Arc::new(registry), HarnessId::Devin, None).unwrap();
    let client = harness_rpc::memory_client(core.rpc_service());
    let cwd = dir.path().display().to_string();
    for id in [chat, other] {
        core.workspace
            .create_chat(
                id,
                None,
                Some(&core.device_id),
                Some(initial.clone()),
                Some(cwd.clone()),
            )
            .unwrap();
        core.workspace.rename_chat(id, "Synthetic picker").unwrap();
    }
    let _handle = core.doc_host.open(chat).unwrap();
    let mut watch = client
        .subscribe(methods::WATCH_DOC_MESSAGES, json!({"chatId":chat}))
        .await
        .unwrap();
    let command = SessionCommandPayload::Run {
        message_id: "synthetic-user".into(),
        request: RunRequest {
            turn_origin: Default::default(),
            prompt: scenario.into(),
            harness: None,
            model: None,
            reasoning: None,
            model_options: Default::default(),
            cwd,
            sandbox: SandboxLevel::ReadOnly,
            auto_approve: false,
            attachments: Vec::new(),
            worktree: None,
            resume: None,
            prompt_quotes: Vec::new(),
        },
    };
    client
        .call(
            methods::QUEUE_COMMAND,
            json!({"chatId":chat,"command":command}),
        )
        .await
        .unwrap();

    // The peer sends the marker after all updates. Wait on the public stream
    // so a silently dropped ACP notification cannot pass via a timing guess.
    tokio::time::timeout(Duration::from_secs(10), async {
        let mut entries = Vec::new();
        loop {
            let update: TranscriptUpdate =
                serde_json::from_value(watch.recv().await.unwrap()).unwrap();
            apply_transcript_frame(&mut entries, update.frame).unwrap();
            if entries.iter().any(|entry| {
                entry.role == MessageRole::Assistant
                    && entry
                        .parts
                        .iter()
                        .any(|part| matches!(part,MessagePart::Text {text,..} if text == "OK"))
            }) {
                break;
            }
        }
    })
    .await
    .expect("the synthetic ACP peer must reach the transcript");
    let updated = core.workspace.chat_config(chat).unwrap();
    let untouched = core.workspace.chat_config(other).unwrap();
    core.shutdown().await;
    assert_eq!(untouched, initial, "updates must stay in the active chat");
    assert_eq!(
        updated, expected,
        "only the reported picker fields may change"
    );
}

#[tokio::test]
async fn live_mode_and_model_follow_the_active_acp_session() {
    verify_update("model-and-mode").await;
}

#[tokio::test]
async fn live_mode_option_keeps_model_effort_and_other_options() {
    verify_update("mode-only").await;
}

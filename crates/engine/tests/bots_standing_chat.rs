//! A bot's run against a real engine. graff is canned (one made-up bot,
//! `notes`, working in a temporary project); the chats are the engine's own.
//! The unit tests in `src/bots_tests.rs` check what the bot module asks for;
//! this checks the engine accepts it: the chat exists afterwards, titled and
//! in the bot's project, and the next run goes into the same one.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use futures::StreamExt;
use harness_adapters::mock::MockHarness;
use harness_engine::bots::{BotCli, Bots, RunBotParams};
use harness_engine::{EngineCore, EngineError, HarnessRegistry};
use harness_proto::HarnessId;
use harness_rpc::{RpcReply, RpcService, methods};
use serde_json::{Value, json};

struct Canned {
    project: String,
    chat: Mutex<String>,
}

#[async_trait]
impl BotCli for Canned {
    async fn run(&self, args: Vec<String>) -> Result<String, EngineError> {
        let args: Vec<&str> = args.iter().map(String::as_str).collect();
        Ok(match args.as_slice() {
            ["state", "--json"] => json!({ "bots": [{
                "name": "notes", "job": "Draft release notes", "project": self.project,
                "chat": *self.chat.lock().unwrap(),
                "routines": [{ "id": "r1", "instruction": "draft", "message": "[routine r1] draft" }]
            }]})
            .to_string(),
            ["prompt", "notes"] => "You are notes, a graff Bot.".into(),
            ["set", "notes", "chat", id] => {
                *self.chat.lock().unwrap() = (*id).to_owned();
                String::new()
            }
            ["missed", "clear", "notes", "r1"] => String::new(),
            other => return Err(EngineError::Other(format!("unexpected: {}", other.join(" ")))),
        })
    }

    fn enabled(&self) -> bool {
        true
    }
}

async fn snapshot(rpc: &dyn RpcService, method: &str) -> Vec<Value> {
    match rpc.handle(method, json!({})).await.unwrap() {
        reply @ (RpcReply::Stream(_) | RpcReply::StreamRaw(_)) => reply
            .into_stream()
            .unwrap()
            .next()
            .await
            .unwrap()
            .as_array()
            .unwrap()
            .clone(),
        reply @ (RpcReply::Value(_) | RpcReply::Raw(_)) => {
            reply.into_value().unwrap().as_array().unwrap().clone()
        }
    }
}

/// Mutation replies can precede publication to the workspace watches.
/// Keep the last matching row for the assertion if the rename never arrives.
async fn published(rpc: &dyn RpcService, method: &str, id: &str, wait_for_title: bool) -> Value {
    let mut last = Value::Null;
    for _ in 0..100 {
        if let Some(row) = snapshot(rpc, method)
            .await
            .into_iter()
            .find(|c| c["id"] == id)
        {
            if !wait_for_title || row["title"].is_string() {
                return row;
            }
            last = row;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(!last.is_null(), "{method} never published {id}");
    last
}

fn params(value: Value) -> RunBotParams {
    serde_json::from_value(value).unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_bots_run_is_a_titled_chat_in_its_project_and_later_runs_reuse_it() {
    let dir = tempfile::tempdir().unwrap();
    let project = dir.path().join("comet");
    std::fs::create_dir_all(&project).unwrap();
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(MockHarness { script: vec![] }));
    let core = EngineCore::assemble(
        &dir.path().join("data"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .expect("engine core assembles");
    let rpc = core.rpc_service();
    let project_dir = project.to_str().unwrap().to_owned();
    rpc.handle(
        methods::MUTATE,
        json!({ "op": "createSpace", "spaceId": "space-comet", "deviceId": core.device_id,
                "path": project_dir, "gitDetected": false }),
    )
    .await
    .expect("the project is created");

    // The bot chooses its project from the first spaces snapshot it sees.
    published(rpc.as_ref(), methods::WATCH_SPACES, "space-comet", false).await;
    let cli = Arc::new(Canned {
        project: project_dir.clone(),
        chat: Mutex::new(String::new()),
    });
    let bots = Bots::with_cli(cli.clone());
    let ran = bots
        .run(
            rpc.as_ref(),
            params(json!({ "bot": "notes", "message": "draft 0.4" })),
        )
        .await
        .expect("the first run starts");
    let chat_id = ran["chatId"].as_str().unwrap().to_owned();
    assert_eq!(
        *cli.chat.lock().unwrap(),
        chat_id,
        "graff was told the chat"
    );
    // Creating and naming a chat are separate mutations. An untitled
    // intermediate snapshot does not yet describe the finished operation.
    let made = published(rpc.as_ref(), methods::WATCH_CHATS, &chat_id, true).await;
    assert_eq!(made["title"], "notes");
    assert_eq!(made["spaceId"], "space-comet");
    assert_eq!(made["config"]["harness"], "graff");
    assert_eq!(made["archived"], false);

    // A routine, then a message: the same chat, and no second one.
    for request in [
        json!({ "bot": "notes", "routine": "r1" }),
        json!({ "bot": "notes", "message": "shorter" }),
    ] {
        let again = bots
            .run(rpc.as_ref(), params(request))
            .await
            .expect("a later run starts");
        assert_eq!(again["chatId"], chat_id);
    }
    assert_eq!(snapshot(rpc.as_ref(), methods::WATCH_CHATS).await.len(), 1);
}

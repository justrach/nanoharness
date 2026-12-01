//! Direct-child lifecycle on live, owned Preview frames. A fresh or replayed
//! idle snapshot is not an outcome, and a parent finish says nothing about
//! its worker. There is one transcript sink per child for this activation.

use std::collections::HashMap;

use harness_proto::{AgentEvent, DoneStatus};
use serde_json::Value;

#[derive(Default)]
pub(super) struct Children(HashMap<String, Lifecycle>);

#[derive(PartialEq, Eq)]
enum Lifecycle {
    Active,
    Settled,
}

impl Children {
    pub fn update(&mut self, owner: &str, update: &Value) -> Option<AgentEvent> {
        if self.0.get(owner) == Some(&Lifecycle::Settled) {
            return None;
        }
        let event = match update["sessionUpdate"].as_str()? {
            "agent_message_chunk" if update["content"]["type"] == "text" => {
                text(update["content"]["text"].as_str()?.to_owned())?
            }
            "agent_message" => text(
                update["content"]
                    .as_array()?
                    .iter()
                    .filter(|block| block["type"] == "text")
                    .filter_map(|block| block["text"].as_str())
                    .collect(),
            )?,
            "state_update" => match update["state"].as_str()? {
                "running" | "requires_action" => {
                    self.0.entry(owner.into()).or_insert(Lifecycle::Active);
                    return None;
                }
                "idle" if self.0.get(owner) == Some(&Lifecycle::Active) => {
                    self.0.insert(owner.into(), Lifecycle::Settled);
                    let (status, error) = outcome(update);
                    return Some(AgentEvent::Done {
                        status,
                        error,
                        result: None,
                        session_id: None,
                    });
                }
                _ => return None,
            },
            _ => return None,
        };
        self.0.entry(owner.into()).or_insert(Lifecycle::Active);
        Some(event)
    }
}

fn text(text: String) -> Option<AgentEvent> {
    (!text.is_empty()).then_some(AgentEvent::TextDelta { text })
}

fn outcome(update: &Value) -> (DoneStatus, Option<String>) {
    let reason = update["stopReason"].as_str();
    let short = |message: &str| Some(message.to_owned());
    match reason {
        Some("end_turn") => (DoneStatus::Completed, None),
        Some("cancelled") => (DoneStatus::Cancelled, None),
        Some("error" | "refusal") => (
            DoneStatus::Errored,
            super::super::normalize::subagent_reason(update.pointer("/error/message")).or_else(
                || {
                    short(if reason == Some("refusal") {
                        "The subagent refused the request."
                    } else {
                        "The subagent failed without reporting why."
                    })
                },
            ),
        ),
        Some("max_tokens" | "max_turn_requests") => (
            DoneStatus::Errored,
            short("The subagent reached a limit before reporting completion."),
        ),
        _ => (
            DoneStatus::Disconnected,
            short("The subagent became idle without reporting an outcome."),
        ),
    }
}

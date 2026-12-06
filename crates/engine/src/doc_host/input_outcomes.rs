//! What the host did with a question's answer or dismissal (#241).
//!
//! `QueueCommand` acknowledges that a command was queued, not that the host
//! applied it. The host writes the outcome into the chat doc's command
//! ledger; this projects the recent answer and dismissal outcomes onto the
//! `WatchQueue` frame (`commands`), so a client that holds a command id can
//! tell a slow host from a refusal. The shape and statuses are pinned in
//! `protocol/desktop/question-outcomes.json`.

use harness_doc::{
    SessionCommandEntry, SessionCommandKind, SessionCommandPayload, SessionCommandStatus,
    SessionDoc,
};
use serde::Serialize;

/// How many of the newest ledger entries are looked at. A client waits on
/// the command it just queued; fewer than this many other commands land
/// between that and its outcome while a question is open (the agent is
/// parked on it). It also bounds the work done on every doc change, however
/// long the chat's history is.
pub const WINDOW: usize = 32;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InputOutcome {
    pub id: String,
    pub kind: SessionCommandKind,
    pub request_id: String,
    pub status: SessionCommandStatus,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub resolution: Option<String>,
}

/// The answer and dismissal commands among `recent`, oldest first, with
/// the host's status for each. Runs, steers and interrupts are not listed.
pub fn input_outcomes(recent: &[SessionCommandEntry]) -> Vec<InputOutcome> {
    recent
        .iter()
        .filter_map(|c| {
            let request_id = match &c.payload {
                SessionCommandPayload::RespondInput { request_id, .. }
                | SessionCommandPayload::DismissInput { request_id } => request_id.clone(),
                _ => return None,
            };
            Some(InputOutcome {
                id: c.id.clone(),
                kind: c.kind(),
                request_id,
                status: c.status,
                resolution: c.resolution.clone(),
            })
        })
        .collect()
}

/// The answer and dismissal commands among the newest [`WINDOW`] ledger
/// entries. Other kinds are skipped before their payloads are decoded.
pub fn read_recent(doc: &SessionDoc) -> Vec<SessionCommandEntry> {
    use loro::{Container, LoroValue, ToJson, ValueOrContainer};
    let commands = doc.doc().get_list("commands");
    let len = commands.len();
    (len.saturating_sub(WINDOW)..len)
        .filter_map(|i| commands.get(i))
        .filter(|command| match command {
            ValueOrContainer::Container(Container::Map(map)) => matches!(
                map.get("kind").map(|kind| kind.get_deep_value()),
                Some(LoroValue::String(kind))
                    if kind.as_str() == "respondInput" || kind.as_str() == "dismissInput"
            ),
            // Legacy inline values carry no map handle; decode and filter.
            _ => true,
        })
        .filter_map(|command| {
            serde_json::from_value::<SessionCommandEntry>(command.get_deep_value().to_json_value())
                .ok()
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use harness_proto::{RunRequest, TurnOrigin};

    fn entry(
        id: &str,
        payload: SessionCommandPayload,
        status: SessionCommandStatus,
        resolution: Option<&str>,
    ) -> SessionCommandEntry {
        SessionCommandEntry {
            id: id.into(),
            payload,
            issued_by: "synthetic-device".into(),
            issued_at: 1,
            based_on: None,
            expires_at: None,
            status,
            resolution: resolution.map(str::to_owned),
        }
    }

    fn payload(kind: &str) -> SessionCommandPayload {
        match kind {
            "respondInput" => SessionCommandPayload::RespondInput {
                request_id: "synthetic-request".into(),
                answers: vec![],
                from_agent: false,
            },
            "dismissInput" => SessionCommandPayload::DismissInput {
                request_id: "synthetic-request".into(),
            },
            "run" => SessionCommandPayload::Run {
                request: serde_json::from_value::<RunRequest>(serde_json::json!({
                    "prompt": "synthetic prompt",
                    "cwd": "/synthetic",
                    "sandbox": "workspace-write",
                }))
                .expect("a synthetic run request"),
                message_id: "synthetic-message".into(),
            },
            "steer" => SessionCommandPayload::Steer {
                prompt: "synthetic steer".into(),
                turn_origin: TurnOrigin::Human,
                message_id: None,
            },
            "interrupt" => SessionCommandPayload::Interrupt {},
            other => panic!("unknown vector kind {other}"),
        }
    }

    /// The Rust side of `protocol/desktop/question-outcomes.json`: each ledger
    /// entry projects to exactly the frame entry the desktop reads.
    #[test]
    fn desktop_vectors_pin_the_question_outcomes_on_the_queue_frame() {
        let vectors: serde_json::Value = serde_json::from_str(include_str!(
            "../../../../protocol/desktop/question-outcomes.json"
        ))
        .unwrap();
        assert_eq!(vectors["field"], "commands");
        assert_eq!(vectors["window"], WINDOW);
        for status in [
            SessionCommandStatus::Pending,
            SessionCommandStatus::Applied,
            SessionCommandStatus::Rejected,
            SessionCommandStatus::Expired,
            SessionCommandStatus::Superseded,
            SessionCommandStatus::Cancelled,
        ] {
            let name = serde_json::to_value(status).unwrap();
            assert!(
                vectors["statuses"].get(name.as_str().unwrap()).is_some(),
                "the desktop has a rule for {name}"
            );
        }
        for case in vectors["cases"].as_array().unwrap() {
            let ledger = &case["ledger"];
            let status: SessionCommandStatus =
                serde_json::from_value(ledger["status"].clone()).unwrap();
            let command = entry(
                "synthetic-command",
                payload(ledger["kind"].as_str().unwrap()),
                status,
                ledger["resolution"].as_str(),
            );
            let projected = input_outcomes(std::slice::from_ref(&command));
            let want = &case["frame"];
            if want.is_null() {
                assert!(projected.is_empty(), "{}", case["name"]);
            } else {
                assert_eq!(
                    serde_json::to_value(&projected).unwrap(),
                    serde_json::json!([want]),
                    "{}",
                    case["name"]
                );
            }
        }
    }

    #[test]
    fn only_the_newest_window_of_the_ledger_is_read() {
        let doc = SessionDoc::init("synthetic-chat").unwrap();
        let answer = |i: usize| {
            entry(
                &format!("synthetic-answer-{i}"),
                payload("respondInput"),
                SessionCommandStatus::Rejected,
                Some("synthetic reason"),
            )
        };
        doc.queue_command(&answer(0)).unwrap();
        for i in 1..WINDOW {
            doc.queue_command(&entry(
                &format!("synthetic-steer-{i}"),
                payload("steer"),
                SessionCommandStatus::Applied,
                None,
            ))
            .unwrap();
        }
        let ids = |doc: &SessionDoc| {
            input_outcomes(&read_recent(doc))
                .into_iter()
                .map(|o| o.id)
                .collect::<Vec<_>>()
        };
        assert_eq!(ids(&doc), vec!["synthetic-answer-0"]);
        doc.queue_command(&answer(1)).unwrap();
        assert_eq!(
            ids(&doc),
            vec!["synthetic-answer-1"],
            "the oldest entry left the window"
        );
        doc.set_command_status("synthetic-answer-1", SessionCommandStatus::Applied, None)
            .unwrap();
        assert_eq!(
            input_outcomes(&read_recent(&doc))[0].status,
            SessionCommandStatus::Applied
        );
    }
}

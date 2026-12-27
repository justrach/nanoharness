//! Graff's preview predates the standard post-insertion error shape.
use super::{DoneStatus, Outcome, terminal_outcome};
use serde_json::Value;

// Only compare a validated choice against the latest list: a model change
// can replace the advertised selection of a dependent option.
pub(super) fn already_selected(config: Option<&Value>, choice: &Value) -> bool {
    config.is_some_and(|option| option["currentValue"] == *choice)
}

pub(super) fn outcome(state: &Value) -> Option<Outcome> {
    let reason = state["stopReason"].as_str()?;
    // A recorded insertion without a final result must not borrow the
    // terminal state of a different turn on the resumed session.
    if reason == "_unknown" {
        return Some((
            DoneStatus::Disconnected,
            Some("Graff accepted this message but its outcome is unknown".into()),
        ));
    }
    if !matches!(reason, "error" | "_error") {
        return terminal_outcome(reason, None);
    }
    // Treat both sources as untrusted display text, as for child sessions.
    let error = &state["error"];
    let message = error["code"]
        .as_i64()
        .and_then(|_| super::super::normalize::subagent_reason(error.get("message")))
        .or_else(|| super::super::normalize::subagent_reason(state["_meta"].get("graff/error")));
    terminal_outcome("error", message.as_deref())
}

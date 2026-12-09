//! Verified provider/model switching for resumed macOS chats.
use super::{
    graff_models::{canonical_provider, verify_resumed_model},
    request_draining_for_session, scan_available_commands,
};
use crate::HarnessError;
use crate::jsonrpc::{Incoming, RpcClient};
use harness_proto::SlashCommand;
use serde_json::{Value, json};

/// Never infer success from a command's acknowledgement: the fresh catalog
/// must name the exact provider and model before the user's text can be sent.
pub(super) async fn ensure_resumed_model(
    client: &RpcClient,
    incoming: &mut tokio::sync::mpsc::Receiver<Incoming>,
    session_id: &str,
    session: &mut Value,
    initial_commands: &[SlashCommand],
    requested: &str,
) -> Result<(), HarnessError> {
    let catalog = request_draining_for_session(
        client,
        incoming,
        "graff/models",
        json!({}),
        Some(session_id),
    )
    .await?;
    retain_session_metadata(session, &catalog);
    let (provider, model) = requested
        .split_once('/')
        .ok_or_else(|| HarnessError::Protocol("Invalid graff provider/model selection".into()))?;
    if provider.is_empty()
        || model.is_empty()
        || requested
            .chars()
            .any(|c| c.is_whitespace() || c.is_control())
    {
        return Err(HarnessError::Protocol(
            "Invalid graff provider/model selection".into(),
        ));
    }
    // A chat saved on graff's `codex` alias resumes on its canonical route.
    let provider = canonical_provider(provider);
    let canonical = format!("{provider}/{model}");
    let requested = canonical.as_str();
    let Some(route) = offered_route(&catalog, provider, model) else {
        return Err(HarnessError::Protocol(format!(
            "graff cannot switch to {requested}: sign in to that connection and refresh its models before retrying"
        )));
    };
    let mismatch = match verify_resumed_model(&catalog, requested) {
        Ok(()) => return Ok(()),
        Err(error) => error,
    };
    let commands = if session.get("availableCommands").is_some() {
        scan_available_commands(session)
    } else {
        initial_commands.to_vec()
    };
    // Old engines retain their explicit mismatch/recovery behavior. Never
    // manufacture an unadvertised command or submit user text to the old route.
    if !commands.iter().any(|command| command.name == "model") {
        return Err(mismatch);
    }
    let response = request_draining_for_session(
        client, incoming, "session/prompt",
        json!({"sessionId":session_id,"prompt":[{"type":"text","text":format!("/model {route} {model}")}]}),
        Some(session_id),
    ).await?;
    if response["stopReason"] != "end_turn" {
        return Err(HarnessError::Protocol(format!(
            "graff did not complete the switch to {requested}; your message was not sent"
        )));
    }
    retain_session_metadata(session, &response);
    let confirmed = request_draining_for_session(
        client,
        incoming,
        "graff/models",
        json!({}),
        Some(session_id),
    )
    .await?;
    retain_session_metadata(session, &confirmed);
    verify_resumed_model(&confirmed, requested)?;
    if offered_route(&confirmed, provider, model).is_none() {
        return Err(HarnessError::Protocol(format!(
            "graff no longer offers an authenticated connection for {requested}; your message was not sent"
        )));
    }
    Ok(())
}

/// The provider id graff itself lists for an authenticated `provider/model`
/// row, compared by canonical route. A row under the canonical id wins over
/// an older graff's alias row (`codex`), so the switch names what graff offers.
fn offered_route<'a>(catalog: &'a Value, provider: &str, model: &str) -> Option<&'a str> {
    let mut found = None;
    for row in catalog.get("models")?.as_array()? {
        let Some(route) = row["provider"].as_str() else {
            continue;
        };
        if canonical_provider(route) != provider
            || row["name"].as_str() != Some(model)
            || row["authenticated"] != true
        {
            continue;
        }
        if route == provider {
            return Some(route);
        }
        found.get_or_insert(route);
    }
    found
}

fn retain_session_metadata(session: &mut Value, response: &Value) {
    for key in ["configOptions", "availableCommands"] {
        if response[key].is_array() {
            session[key] = response[key].clone();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn offered_route_matches_the_alias_by_canonical_provider() {
        let current = json!({"models": [
            {"provider": "chatgpt-new", "name": "gpt-6-sol", "authenticated": true},
            {"provider": "openai", "name": "gpt-6-sol", "authenticated": false}
        ]});
        assert_eq!(
            offered_route(&current, "chatgpt-new", "gpt-6-sol"),
            Some("chatgpt-new")
        );
        assert_eq!(offered_route(&current, "openai", "gpt-6-sol"), None);
        assert_eq!(offered_route(&current, "chatgpt-new", "gpt-6-astra"), None);
        // An older graff lists the plan as `codex`, alone or beside the new id.
        let older = json!({"models": [
            {"provider": "codex", "name": "gpt-6-sol", "authenticated": true}
        ]});
        assert_eq!(
            offered_route(&older, "chatgpt-new", "gpt-6-sol"),
            Some("codex")
        );
        let both = json!({"models": [
            {"provider": "codex", "name": "gpt-6-sol", "authenticated": true},
            {"provider": "chatgpt-new", "name": "gpt-6-sol", "authenticated": true}
        ]});
        assert_eq!(
            offered_route(&both, "chatgpt-new", "gpt-6-sol"),
            Some("chatgpt-new")
        );
        let signed_out = json!({"models": [
            {"provider": "codex", "name": "gpt-6-sol", "authenticated": false}
        ]});
        assert_eq!(offered_route(&signed_out, "chatgpt-new", "gpt-6-sol"), None);
    }
}

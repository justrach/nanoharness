//! Runs `protocol/desktop/mcp-agents.json` against
//! `harness_proto::mcp_agents`: what each agent Harness runs is given of
//! each of the person's MCP servers, the words for what it isn't, and what
//! the propose tool tells an agent after an add. Then the runtime's
//! fingerprint of a handed set. The desktop runs the same file
//! (`apps/nano/src/mcp_agents_tests.zig`). See
//! `docs/test-plans/mcp-agents.md`. Synthetic values only.

use std::collections::BTreeSet;

use harness_proto::HarnessId;
use harness_proto::mcp_agents::{
    AgentContext, AgentSupport, Decision, McpAgentDecision, PROFILE_ENV, PROPOSE_PROFILE,
    RESERVED_NAMES, Reason, ServerFacts, clause, decide, fingerprint, reach_words, support,
};
use harness_proto::mcp_paste::parse_mcp_paste;
use serde_json::Value;

fn vectors() -> Value {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../protocol/desktop/mcp-agents.json"
    );
    serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
}

fn agent(id: &Value) -> HarnessId {
    serde_json::from_value(id.clone()).unwrap_or_else(|e| panic!("not an agent id {id}: {e}"))
}

fn decision(case: &Value) -> Decision {
    serde_json::from_value(case.clone()).unwrap_or_else(|e| panic!("not a decision {case}: {e}"))
}

fn every_agent() -> [HarnessId; 12] {
    // A new agent fails to compile here until it is placed in the vector.
    let all = [
        HarnessId::ClaudeCode,
        HarnessId::Codex,
        HarnessId::Cursor,
        HarnessId::Devin,
        HarnessId::Grok,
        HarnessId::Hermes,
        HarnessId::Graff,
        HarnessId::Pi,
        HarnessId::Opencode,
        HarnessId::Antigravity,
        HarnessId::Exo,
        HarnessId::Mock,
    ];
    for id in all {
        match id {
            HarnessId::ClaudeCode
            | HarnessId::Codex
            | HarnessId::Cursor
            | HarnessId::Devin
            | HarnessId::Grok
            | HarnessId::Hermes
            | HarnessId::Graff
            | HarnessId::Pi
            | HarnessId::Opencode
            | HarnessId::Antigravity
            | HarnessId::Exo
            | HarnessId::Mock => {}
        }
    }
    all
}

/// MG-V0 (guard: the wire types and constants are written in full).
#[test]
fn the_profile_reserved_names_and_wire_shapes_are_the_vectors() {
    let v = vectors();
    assert_eq!(v["profile"]["env"], PROFILE_ENV);
    assert_eq!(v["profile"]["value"], PROPOSE_PROFILE);
    assert_eq!(
        v["profile"]["tools"],
        serde_json::json!(["propose_mcp_server"])
    );
    let reserved: Vec<&str> = v["reserved"]
        .as_array()
        .unwrap()
        .iter()
        .map(|n| n.as_str().unwrap())
        .collect();
    assert_eq!(reserved, RESERVED_NAMES);
    // Every row's `agents` reads as the wire type and writes back the same.
    for row in v["rows"].as_array().unwrap() {
        for entry in row["agents"].as_array().unwrap() {
            let read: McpAgentDecision = serde_json::from_value(entry.clone())
                .unwrap_or_else(|e| panic!("row decision {entry} doesn't read: {e}"));
            assert_eq!(&serde_json::to_value(&read).unwrap(), entry);
        }
    }
    // And every agent entry reads as `AgentSupport`.
    for entry in v["agents"].as_array().unwrap() {
        let read: AgentSupport = serde_json::from_value(entry.clone())
            .unwrap_or_else(|e| panic!("agent {entry} doesn't read: {e}"));
        assert_eq!(&serde_json::to_value(&read).unwrap(), entry);
    }
}

/// MG-V1: what Harness knows about each agent is the vector's, for every
/// agent there is.
#[test]
fn each_agents_support_is_the_vectors() {
    let v = vectors();
    let listed: Vec<HarnessId> = v["agents"]
        .as_array()
        .unwrap()
        .iter()
        .map(|a| agent(&a["id"]))
        .collect();
    let all: BTreeSet<String> = every_agent().iter().map(|a| format!("{a:?}")).collect();
    let in_vector: BTreeSet<String> = listed.iter().map(|a| format!("{a:?}")).collect();
    assert_eq!(in_vector, all, "the vector names every agent once");
    let mut wrong = Vec::new();
    for entry in v["agents"].as_array().unwrap() {
        let expected: AgentSupport = serde_json::from_value(entry.clone()).unwrap();
        let got = support(expected.id);
        if got != expected {
            wrong.push(format!("{:?}: got {got:?}, want {expected:?}", expected.id));
        }
    }
    assert!(
        wrong.is_empty(),
        "{} agents differ:\n{}",
        wrong.len(),
        wrong.join("\n")
    );
}

/// MG-V2: every agent × every server (each transport, source, sign-in and
/// switch), with and without the agent's HTTP capability and its own
/// servers, decides as the vector says.
#[test]
fn every_agent_and_server_decides_as_the_vector_says() {
    let v = vectors();
    let servers = v["servers"].as_object().unwrap();
    let mut wrong = Vec::new();
    let mut seen_reasons = BTreeSet::new();
    let cases = v["decisions"].as_array().unwrap();
    for case in cases {
        let name = case["server"].as_str().unwrap();
        let s = &servers[name];
        let facts = ServerFacts {
            name,
            transport: s["transport"].as_str().unwrap(),
            source: s["source"].as_str().unwrap(),
            auth: s["auth"].as_str().unwrap(),
            enabled: s["enabled"].as_bool().unwrap(),
        };
        let own: Vec<String> = case["ownNames"]
            .as_array()
            .unwrap()
            .iter()
            .map(|n| n.as_str().unwrap().to_string())
            .collect();
        let ctx = AgentContext {
            own_names: &own,
            http_advertised: case["httpAdvertised"].as_bool(),
        };
        let want = decision(case);
        if let Decision::Withhold { reason } = want {
            seen_reasons.insert(format!("{reason:?}"));
        }
        let got = decide(&facts, agent(&case["agent"]), &ctx);
        if got != want {
            wrong.push(format!(
                "{} / {name} (own {:?}, http {:?}): got {got:?}, want {want:?}",
                case["agent"], own, ctx.http_advertised
            ));
        }
    }
    // The vector reaches every reason.
    assert_eq!(seen_reasons.len(), 11, "reasons covered: {seen_reasons:?}");
    assert!(
        wrong.is_empty(),
        "{} of {} cases differ:\n{}",
        wrong.len(),
        cases.len(),
        wrong.join("\n")
    );
}

/// MG-V3: the words after "Not given to <agent>: ", per agent and reason,
/// with the agent's own sign-in command where Harness knows it.
#[test]
fn the_words_for_a_withheld_server_are_the_vectors() {
    let v = vectors();
    let mut wrong = Vec::new();
    for case in v["withheldWords"].as_array().unwrap() {
        let reason: Reason = serde_json::from_value(case["reason"].clone()).unwrap();
        let got = clause(
            agent(&case["agent"]),
            case["server"].as_str().unwrap(),
            reason,
        );
        if got != case["clause"].as_str().unwrap() {
            wrong.push(format!(
                "{} / {} / {reason:?}: got {got:?}, want {}",
                case["agent"], case["server"], case["clause"]
            ));
        }
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
}

/// MG-V4: what the propose tool tells each agent after an add: nothing new
/// for graff (it picks the server up itself), the next message for the
/// agents Harness restarts, and why for a server it doesn't get.
#[test]
fn what_an_agent_is_told_after_an_add_is_the_vectors() {
    let v = vectors();
    let mut wrong = Vec::new();
    for case in v["reach"].as_array().unwrap() {
        let names: Vec<String> = case["servers"]
            .as_array()
            .unwrap()
            .iter()
            .map(|s| s["name"].as_str().unwrap().to_string())
            .collect();
        let servers: Vec<(&str, Decision)> = case["servers"]
            .as_array()
            .unwrap()
            .iter()
            .zip(&names)
            .map(|(s, n)| (n.as_str(), decision(s)))
            .collect();
        let got = reach_words(agent(&case["agent"]), &servers);
        let want = case["words"].as_str().map(str::to_string);
        if got != want {
            wrong.push(format!(
                "{} {names:?}: got {got:?}, want {want:?}",
                case["agent"]
            ));
        }
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
}

fn drafts(json: &str) -> Vec<harness_proto::mcp_paste::McpServerDraft> {
    parse_mcp_paste(json, None).unwrap_or_else(|e| panic!("synthetic paste must read: {e:?}"))
}

/// MG-R1: the runtime's fingerprint of a handed set is order-free, changes
/// with any name or value (a rotated secret included), is empty for none,
/// and never holds a value.
#[test]
fn a_handed_sets_fingerprint_follows_every_value_and_holds_none() {
    let one = r#"{"mcpServers":{
        "acme-wiki":{"command":"uvx","args":["acme-wiki-mcp"],"env":{"ACME_TOKEN":"synthetic-env-secret"}},
        "acme-board":{"url":"https://mcp.acme.test/board","headers":{"Authorization":"Bearer synthetic-header-secret"}}}}"#;
    let swapped = r#"{"mcpServers":{
        "acme-board":{"url":"https://mcp.acme.test/board","headers":{"Authorization":"Bearer synthetic-header-secret"}},
        "acme-wiki":{"command":"uvx","args":["acme-wiki-mcp"],"env":{"ACME_TOKEN":"synthetic-env-secret"}}}}"#;
    let rotated = r#"{"mcpServers":{
        "acme-wiki":{"command":"uvx","args":["acme-wiki-mcp"],"env":{"ACME_TOKEN":"synthetic-env-secret-2"}},
        "acme-board":{"url":"https://mcp.acme.test/board","headers":{"Authorization":"Bearer synthetic-header-secret"}}}}"#;
    let renamed = r#"{"mcpServers":{
        "acme-wiki-2":{"command":"uvx","args":["acme-wiki-mcp"],"env":{"ACME_TOKEN":"synthetic-env-secret"}},
        "acme-board":{"url":"https://mcp.acme.test/board","headers":{"Authorization":"Bearer synthetic-header-secret"}}}}"#;
    let header = r#"{"mcpServers":{
        "acme-wiki":{"command":"uvx","args":["acme-wiki-mcp"],"env":{"ACME_TOKEN":"synthetic-env-secret"}},
        "acme-board":{"url":"https://mcp.acme.test/board","headers":{"Authorization":"Bearer synthetic-header-secret-2"}}}}"#;
    let argument = r#"{"mcpServers":{
        "acme-wiki":{"command":"uvx","args":["acme-wiki-mcp","--read-only"],"env":{"ACME_TOKEN":"synthetic-env-secret"}},
        "acme-board":{"url":"https://mcp.acme.test/board","headers":{"Authorization":"Bearer synthetic-header-secret"}}}}"#;
    let base = fingerprint(&drafts(one));
    assert!(!base.is_empty(), "a set has a fingerprint");
    assert_eq!(fingerprint(&[]), "", "no servers, no fingerprint");
    assert_eq!(fingerprint(&drafts(swapped)), base, "order doesn't matter");
    for (what, other) in [
        ("a rotated env value", rotated),
        ("a renamed server", renamed),
        ("a rotated header value", header),
        ("another argument", argument),
    ] {
        assert_ne!(fingerprint(&drafts(other)), base, "{what} changes it");
    }
    for secret in [
        "synthetic-env-secret",
        "synthetic-header-secret",
        "acme-wiki-mcp",
        "ACME_TOKEN",
    ] {
        assert!(
            !base.contains(secret),
            "the fingerprint holds {secret:?}: {base}"
        );
    }
}

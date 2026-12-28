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
    PROPOSE_PROFILE_TOOLS, RESERVED_NAMES, Reason, ServerFacts, clause, decide, fingerprint,
    reach_words, support,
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

fn every_agent() -> [HarnessId; 15] {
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
        HarnessId::Gemini,
        HarnessId::GithubCopilotCli,
        HarnessId::LocalAcp,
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
            | HarnessId::Gemini
            | HarnessId::GithubCopilotCli
            | HarnessId::LocalAcp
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
        serde_json::json!(PROPOSE_PROFILE_TOOLS)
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

/// MG-R2 (breaker): the fingerprint is order-free over the handed list
/// itself, not only over a paste (which the parser returns sorted, so
/// MG-R1's reordered JSON can't tell), and it follows every field that
/// changes what the agent starts: the command, the URL, an env variable's
/// name, and where one argument ends and the next begins.
#[test]
fn a_handed_sets_fingerprint_is_order_free_over_the_list_and_follows_every_field() {
    let entry = |wiki: &str, board: &str| {
        format!(r#"{{"mcpServers":{{"acme-wiki":{wiki},"acme-board":{board}}}}}"#)
    };
    let wiki = r#"{"command":"uvx","args":["acme-wiki-mcp","--root","notes"],"env":{"ACME_TOKEN":"synthetic-env-secret"}}"#;
    let board = r#"{"url":"https://mcp.acme.test/board","headers":{"Authorization":"Bearer synthetic-header-secret"}}"#;
    let set = drafts(&entry(wiki, board));
    let base = fingerprint(&set);

    let mut reversed = set.clone();
    reversed.reverse();
    assert_ne!(
        reversed.iter().map(|d| &d.name).collect::<Vec<_>>(),
        set.iter().map(|d| &d.name).collect::<Vec<_>>(),
        "the list really is in another order"
    );
    assert_eq!(
        fingerprint(&reversed),
        base,
        "the list's order doesn't matter"
    );

    for (what, other) in [
        (
            "another command",
            entry(&wiki.replace("\"uvx\"", "\"pipx\""), board),
        ),
        (
            "another URL",
            entry(wiki, &board.replace("/board", "/board-2")),
        ),
        (
            "a renamed env variable",
            entry(&wiki.replace("ACME_TOKEN", "ACME_KEY"), board),
        ),
        (
            "the same characters split into other arguments",
            entry(
                &wiki.replace(r#""--root","notes""#, r#""--roo","tnotes""#),
                board,
            ),
        ),
    ] {
        assert_ne!(fingerprint(&drafts(&other)), base, "{what} changes it");
    }
}

/// MG-V4b (breaker): an agent Harness doesn't hand servers in its frame
/// (graff, the later slices, Exo, the test agent) is told nothing new after
/// an add, whatever was decided for it.
#[test]
fn an_agent_not_handed_servers_in_its_frame_is_told_nothing_after_an_add() {
    let decisions = [
        Decision::Give,
        Decision::ReadsItself,
        Decision::Withhold {
            reason: Reason::NotYet,
        },
        Decision::Withhold {
            reason: Reason::NoMechanism,
        },
        Decision::Withhold {
            reason: Reason::ProjectScope,
        },
    ];
    let mut wrong = Vec::new();
    for agent in every_agent() {
        if harness_proto::mcp_agents::hands_in_frame(agent) {
            continue;
        }
        for d in decisions {
            if let Some(words) = reach_words(agent, &[("acme-wiki", d)]) {
                wrong.push(format!("{agent:?} {d:?}: {words}"));
            }
        }
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
}

/// MG-V5 (design revision B1): a person's server whose name differs from a
/// name Harness gives agents (`harness`, `browse`) or from the agent's own
/// server only by letter case clashes as an exact one would: withheld from
/// that agent with the same reason. A name that differs otherwise is still
/// given, and graff still reads its own files.
#[test]
fn a_name_differing_only_in_letter_case_clashes_as_an_exact_one() {
    let v = vectors();
    let mut wrong = Vec::new();
    let cases = v["caseDecisions"].as_array().unwrap();
    assert!(cases.len() >= 6, "the vector has its case clashes");
    for case in cases {
        let s = &case["server"];
        let name = s["name"].as_str().unwrap();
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
        let got = decide(&facts, agent(&case["agent"]), &ctx);
        if got != want {
            wrong.push(format!(
                "{} / {name} (own {own:?}): got {got:?}, want {want:?}",
                case["agent"]
            ));
        }
    }
    assert!(
        wrong.is_empty(),
        "{} of {} cases differ:\n{}",
        wrong.len(),
        cases.len(),
        wrong.join("\n")
    );
}

/// MG-M1 (design revision B2): a handed value an agent echoes back
/// percent-encoded is masked whichever case its hex digits are in: upper
/// (`%2F`), lower (`%2f`) or mixed.
#[test]
fn a_handed_value_echoed_percent_encoded_in_either_hex_case_is_masked() {
    use harness_proto::mcp_paste::mask_secret_values;
    let value = "synthetic/secret+value=1";
    let upper = "synthetic%2Fsecret%2Bvalue%3D1";
    let lower = "synthetic%2fsecret%2bvalue%3d1";
    let mixed = "synthetic%2Fsecret%2bvalue%3D1";
    let mut shown = Vec::new();
    for (what, echoed) in [("upper", upper), ("lower", lower), ("mixed", mixed)] {
        let text = format!("acme-wiki failed: token={echoed} was refused");
        let masked = mask_secret_values(&text, [value]);
        if masked.contains(echoed) || masked.contains("secret") {
            shown.push(format!("{what}: {masked}"));
        }
        assert!(masked.contains("acme-wiki"), "the server is still named");
    }
    assert!(
        shown.is_empty(),
        "the value still shows:\n{}",
        shown.join("\n")
    );
}

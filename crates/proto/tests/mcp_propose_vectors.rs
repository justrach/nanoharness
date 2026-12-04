//! Runs `protocol/desktop/mcp-propose.json` against
//! `harness_proto::mcp_propose`: the words the engine and the tool server
//! share, the reply shapes, and the agent's reason as the person sees it.
//! Then the repeat rule's notion of "the same server". The tool server
//! runs the same file (`apps/nano/src/mcp/propose_tests.zig`). Synthetic
//! values only.

use harness_proto::McpServerState;
use harness_proto::mcp_paste::parse_mcp_paste;
use harness_proto::mcp_propose::{
    ADD_LABEL, CLOSES_BEFORE_PAUSE, DECLINE_LABEL, HEADER, METHOD, McpProposalReply,
    REASON_MAX_CHARS, REQUEST_PREFIX, WAIT_MS, WORKTREE_NOTE, clean_reason, codes, proposal_key,
};
use serde_json::Value;

fn vectors() -> Value {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../protocol/desktop/mcp-propose.json"
    );
    serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
}

/// MP-V1 (guard: the constants and types are the stub's).
#[test]
fn the_words_and_limits_are_the_ones_both_sides_read() {
    let v = vectors();
    assert_eq!(v["method"], METHOD);
    assert_eq!(v["requestPrefix"], REQUEST_PREFIX);
    assert_eq!(v["header"], HEADER);
    assert_eq!(v["answers"]["add"], ADD_LABEL);
    assert_eq!(v["answers"]["decline"], DECLINE_LABEL);
    assert_eq!(v["reasonMaxChars"], REASON_MAX_CHARS);
    assert_eq!(v["closesBeforePause"], CLOSES_BEFORE_PAUSE);
    assert_eq!(v["waitMs"], WAIT_MS);
    // O6: the words under "Saves to" for a chat in its own worktree.
    assert_eq!(v["worktreeNote"], WORKTREE_NOTE);
    for (state, words) in v["stateWords"].as_object().unwrap() {
        let state: McpServerState = serde_json::from_value(Value::String(state.clone())).unwrap();
        assert_eq!(words, state.label(), "{state:?}");
    }
    for code in [
        codes::PROPOSAL_OPEN,
        codes::DECLINED_HERE,
        codes::PAUSED_HERE,
        codes::NO_TURN,
        codes::NEEDS_PROJECT,
        codes::REASON_TOO_LONG,
    ] {
        assert!(
            v["refusalWords"][code]
                .as_str()
                .is_some_and(|w| !w.is_empty()),
            "{code} has no words"
        );
    }
    // The same words Settings uses for a project-level add with no project.
    assert_eq!(
        v["refusalWords"][codes::NEEDS_PROJECT],
        "Pick a project first: a project-level server is saved in its .mcp.json."
    );
}

/// MP-V2 (guard: the wire types are the stub's).
#[test]
fn the_reply_examples_are_what_the_types_write() {
    for case in vectors()["replies"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let reply: McpProposalReply =
            serde_json::from_value(case["reply"].clone()).unwrap_or_else(|e| panic!("{name}: {e}"));
        assert_eq!(
            serde_json::to_value(&reply).unwrap(),
            case["reply"],
            "{name}"
        );
    }
}

/// MP-R1: the agent's reason is one plain line of at most 280 characters;
/// it can't draw lines, hide text or turn text around on the card.
#[test]
fn reasons_read_as_the_vectors_say() {
    let words = vectors()["refusalWords"][codes::REASON_TOO_LONG].clone();
    for case in vectors()["reasons"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let raw = case["raw"].as_str();
        let got = clean_reason(raw);
        if case["refused"].as_bool() == Some(true) {
            let problem = got.expect_err(name);
            assert_eq!(problem.code, codes::REASON_TOO_LONG, "{name}");
            assert_eq!(problem.message, words, "{name}");
            continue;
        }
        let shown = got.unwrap_or_else(|p| panic!("{name}: refused: {p:?}"));
        assert_eq!(shown.as_deref(), case["shown"].as_str(), "{name}");
        if let Some(shown) = shown {
            assert!(shown.chars().count() <= REASON_MAX_CHARS, "{name}");
            assert!(
                !shown.chars().any(|c| c.is_control()),
                "{name}: a control character is left: {shown:?}"
            );
        }
    }
}

fn key(text: &str, name: Option<&str>) -> String {
    proposal_key(&parse_mcp_paste(text, name).expect(text))
}

/// MP-R2: the repeat rule knows a server by what it would run or reach, so
/// a new name, another spelling or a JSON block of the same command is
/// still the server the person turned down; a different server isn't.
#[test]
fn a_proposal_is_known_by_what_it_would_run_not_its_name_or_spelling() {
    let notes = key("npx -y @acme/notes-mcp", None);
    assert!(!notes.is_empty(), "the key is empty");
    // A new name, extra spaces, and the same server as JSON.
    assert_eq!(notes, key("npx -y @acme/notes-mcp", Some("acme-notes")));
    assert_eq!(notes, key("  npx   -y  @acme/notes-mcp  ", None));
    assert_eq!(
        notes,
        key(
            r#"{"mcpServers":{"renamed":{"command":"npx","args":["-y","@acme/notes-mcp"]}}}"#,
            None
        )
    );
    // Different servers are different proposals.
    for other in [
        "npx -y @acme/docs-mcp",
        "npx -y @acme/notes-mcp --read-only",
        "ACME_TOKEN=synthetic-other npx -y @acme/notes-mcp",
        "https://mcp.example.test/sse",
    ] {
        assert_ne!(notes, key(other, Some("acme-notes")), "{other}");
    }
    // Two servers: the order they come in doesn't matter, and one of them
    // alone is a different proposal.
    let both = key(
        r#"{"mcpServers":{"a":{"url":"https://mcp.acme.test/board"},"b":{"command":"acme-wiki"}}}"#,
        None,
    );
    assert_eq!(
        both,
        key(
            r#"{"mcpServers":{"z":{"command":"acme-wiki"},"y":{"url":"https://mcp.acme.test/board"}}}"#,
            None
        )
    );
    assert_ne!(both, key("https://mcp.acme.test/board", Some("a")));
    // Kept in memory beside secrets, so never the secret itself.
    let secret = "synthetic-key-secret-0123456789";
    let with_secret = key(
        &format!("ACME_TOKEN={secret} npx -y @acme/notes-mcp --api-key {secret}"),
        None,
    );
    assert!(!with_secret.contains(secret), "{with_secret}");
    assert!(!with_secret.contains("synthetic-key"), "{with_secret}");
}

/// MP-V3 (guard): a reader that doesn't know `mcpProposal` (an older
/// engine reading a synced doc, the desktop before Q1's card) reads the
/// question whole and shows `question`, which carries the P5 words.
#[test]
fn a_reader_without_the_card_field_reads_the_question_and_its_words() {
    let card = &vectors()["card"];
    let q: harness_proto::UserInputQuestion =
        serde_json::from_value(card["question"].clone()).expect("the question reads");
    assert!(q.requires_human_ui);
    assert_eq!(q.header, HEADER);
    assert_eq!(q.options, [ADD_LABEL, DECLINE_LABEL]);
    let proposal = &card["question"]["mcpProposal"];
    for piece in [
        proposal["servers"][0]["name"].as_str().unwrap(),
        proposal["savedTo"].as_str().unwrap(),
        proposal["reason"].as_str().unwrap(),
        "ACME_TOKEN",
    ] {
        assert!(q.question.contains(piece), "the words lack {piece:?}");
    }
    assert!(proposal.get("previewId").is_none());
}

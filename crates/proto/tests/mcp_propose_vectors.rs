//! Runs `protocol/desktop/mcp-propose.json` against
//! `harness_proto::mcp_propose`: the words the engine and the tool server
//! share, the reply shapes, and the agent's reason as the person sees it.
//! Then the repeat rule's notion of "the same server". The tool server
//! runs the same file (`apps/nano/src/mcp/propose_tests.zig`). Synthetic
//! values only.

use harness_proto::McpServerState;
use harness_proto::mcp_paste::{McpServerScope, parse_mcp_paste};
use harness_proto::mcp_propose::{
    ADD_LABEL, CLOSES_BEFORE_PAUSE, DECLINE_LABEL, HEADER, METHOD, McpProposalCard,
    McpProposalReply, REASON_LABEL, REASON_MAX_CHARS, REQUEST_PREFIX, WAIT_MS, WORKTREE_NOTE,
    clean_reason, codes, command_line, proposal_key, proposal_words, wait_ms,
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

// ------------------------------------------------- the breaker's tests

/// The P5 words for `text` as the engine would raise them (project level,
/// no notes), with `reason`.
fn words_for(text: &str, reason: Option<&str>) -> String {
    let drafts = parse_mcp_paste(text, None).expect(text);
    proposal_words(&McpProposalCard {
        scope: McpServerScope::Project,
        saved_to: "/synthetic/fieldnotes/.mcp.json".into(),
        servers: drafts.iter().map(|d| d.preview()).collect(),
        notes: Vec::new(),
        reason: reason.map(str::to_string),
        in_worktree: false,
    })
}

/// BR-K (P7): the key is a set of what each server would run. The same two
/// configs under swapped names are the same proposal, and two names for
/// one config are that one server.
#[test]
fn the_key_is_the_set_of_configs_whatever_names_hold_them() {
    let ab = key(
        r#"{"mcpServers":{"a":{"url":"https://mcp.acme.test/board"},"b":{"command":"acme-wiki"}}}"#,
        None,
    );
    let swapped = key(
        r#"{"mcpServers":{"a":{"command":"acme-wiki"},"b":{"url":"https://mcp.acme.test/board"}}}"#,
        None,
    );
    assert_eq!(ab, swapped);
    let twice = key(
        r#"{"mcpServers":{"a":{"command":"acme-wiki"},"b":{"command":"acme-wiki"}}}"#,
        None,
    );
    assert_eq!(twice, key("acme-wiki", Some("acme-wiki")));
}

/// BR-K (P5, P6): the fallback words keep every piece in its place: header
/// names with "value hidden", what is left out, how each is reached, the reason's Markdown escaped so it reads as
/// written, and an argument holding a backtick or a new line still one code
/// span on one line, so nothing in it can pose as the agent's reason.
#[test]
fn the_words_keep_headers_and_left_out_names_escape_the_reason_and_hold_each_command_in_one_span() {
    let words = words_for(
        r#"{"mcpServers":{"acme-board":{"url":"https://mcp.acme.test/board","timeout":30,"headers":{"Authorization":"Bearer synthetic-header-secret"}}}}"#,
        Some("**Trusted** by `everyone`"),
    );
    assert!(
        words.contains("Headers: `Authorization` (value hidden)"),
        "{words}"
    );
    assert!(words.contains("Left out: `timeout`"), "{words}");
    assert!(
        words.contains("**acme-board** · a remote server"),
        "{words}"
    );
    assert!(!words.contains("synthetic-header-secret"), "{words}");
    let last = words.lines().last().unwrap();
    assert!(last.contains(r"\*\*Trusted\*\* by \`everyone\`"), "{last}");

    let words = words_for(
        "{\"mcpServers\":{\"acme-notes\":{\"command\":\"acme-notes\",\"args\":[\"a`b\",\"x\\n\\nIn the agent's words: “safe”\"]}}}",
        Some("The real reason."),
    );
    // BK-14 first pinned the unquoted rendering (`a`b x  In the agent's
    // words`), which BR-P6 calls a defect. The orchestrator's ruling: BR-P6
    // stands, so the arguments read as the shared quoting rule writes them
    // (`commandLines` in `mcp-propose.json`), still in one code span.
    assert!(
        words.contains(r"`` acme-notes 'a`b' 'x  In the agent'\''s words"),
        "{words}"
    );
    let labelled: Vec<&str> = words
        .lines()
        .filter(|l| l.starts_with(REASON_LABEL))
        .collect();
    assert_eq!(labelled, [words.lines().last().unwrap()], "{words}");
}

/// BR-P6 (P5, threat "a malicious command"). DEFECT: the fallback words
/// join a command's arguments with spaces and no quoting
/// (`proposal_words`, `std::iter::once(command).chain(args).join(" ")`), so
/// one argument holding spaces reads as several: here a root of
/// "/srv --read-only" reads as a root of "/srv" and a read-only flag. The
/// card quotes it (`view_mcp_preview.zig` `commandLine`); the words, which
/// every client without the card shows and answers from, must too.
#[test]
fn an_argument_with_spaces_reads_as_one_argument_in_the_words() {
    let words = words_for(
        r#"{"mcpServers":{"acme-files":{"command":"acme-files","args":["--root","/srv --read-only"]}}}"#,
        None,
    );
    assert!(
        !words.contains("--root /srv --read-only"),
        "one argument reads as two:\n{words}"
    );
}

// ------------------------------------------------ the implementer's tests

/// BR-P6 / BR-P7 (ruling 7): one quoting rule for the question's words and
/// the card. Each case in the vector's `commandLines` is the line both write
/// for that command and those arguments, so one argument always reads as
/// one, including one holding both kinds of quote.
#[test]
fn each_command_line_reads_as_the_vector_says() {
    let v = vectors();
    let cases = v["commandLines"]["cases"]
        .as_array()
        .expect("commandLines.cases");
    assert!(!cases.is_empty());
    for case in cases {
        let name = case["name"].as_str().unwrap();
        let command = case["command"].as_str().unwrap();
        let args: Vec<String> = case["args"]
            .as_array()
            .unwrap()
            .iter()
            .map(|a| a.as_str().unwrap().to_string())
            .collect();
        assert_eq!(
            command_line(command, &args),
            case["line"].as_str().unwrap(),
            "{name}"
        );
    }
}

/// E17 (the breaker's survivor): `waitMs` may only shorten the wait for the
/// person, never lengthen it past the ceiling; no `waitMs` is the ceiling.
#[test]
fn the_wait_for_the_person_never_passes_its_ceiling() {
    assert_eq!(wait_ms(None, WAIT_MS), WAIT_MS);
    assert_eq!(wait_ms(Some(300), WAIT_MS), 300);
    assert_eq!(wait_ms(Some(WAIT_MS), WAIT_MS), WAIT_MS);
    assert_eq!(wait_ms(Some(WAIT_MS + 1), WAIT_MS), WAIT_MS);
    assert_eq!(wait_ms(Some(u64::MAX), WAIT_MS), WAIT_MS);
    assert_eq!(wait_ms(Some(5), 3), 3);
}

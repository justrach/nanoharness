//! Runs `protocol/desktop/mcp-add.json` against `harness_proto::mcp_paste`:
//! what a paste reads as, the masked preview, what is written, the notes,
//! and the words of each refusal. The desktop runs the same file
//! (`apps/nano/src/tests_ui_mcp_add.zig`) to show what the engine sends.
//! Then the inputs a vector can't hold: a 1 MB paste, 33 servers.
//! Synthetic values only.

use harness_proto::mcp_paste::{
    MASK, MAX_PASTE_BYTES, MAX_PASTE_SERVERS, McpAddPreview, McpAddPreviewReply, McpPasteErrorCode,
    McpPreviewNote, McpServerDraft, McpServerPreview, McpServerScope, SecretValue, parse_mcp_paste,
    preview_notes, valid_server_name,
};
use serde_json::Value;

fn vectors() -> Value {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../protocol/desktop/mcp-add.json"
    );
    serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
}

fn cases() -> Vec<Value> {
    vectors()["cases"].as_array().unwrap().clone()
}

fn name(case: &Value) -> &str {
    case["name"].as_str().unwrap_or("")
}

fn secrets(case: &Value) -> Vec<String> {
    case["secrets"]
        .as_array()
        .map(|a| {
            a.iter()
                .filter_map(|s| s.as_str().map(String::from))
                .collect()
        })
        .unwrap_or_default()
}

fn parse(case: &Value) -> Result<Vec<McpServerDraft>, harness_proto::mcp_paste::McpPasteError> {
    parse_mcp_paste(case["text"].as_str().unwrap(), case["nameHint"].as_str())
}

fn assert_no_secret(case: &str, what: &str, text: &str, secrets: &[String]) {
    for secret in secrets {
        assert!(
            !text.contains(secret.as_str()),
            "{case}: {what} carries the secret {secret:?}: {text}"
        );
    }
}

#[test]
fn the_mask_is_the_one_the_desktop_expects() {
    assert_eq!(vectors()["mask"].as_str().unwrap(), MASK);
}

#[test]
fn pastes_read_as_the_vectors_say() {
    for case in cases().iter().filter(|c| c.get("servers").is_some()) {
        let drafts = parse(case).unwrap_or_else(|e| panic!("{}: refused: {e:?}", name(case)));
        let previews: Vec<McpServerPreview> = drafts.iter().map(McpServerDraft::preview).collect();
        let want: Vec<McpServerPreview> = serde_json::from_value(case["servers"].clone())
            .unwrap_or_else(|e| panic!("{}: bad vector: {e}", name(case)));
        assert_eq!(previews, want, "{}", name(case));
        // And the wire form is exactly the vector's (no extra or null fields).
        assert_eq!(
            serde_json::to_value(&previews).unwrap(),
            case["servers"],
            "{}",
            name(case)
        );
    }
}

#[test]
fn what_is_written_is_what_was_pasted_secrets_and_all() {
    for case in cases().iter().filter(|c| c.get("entries").is_some()) {
        let drafts = parse(case).unwrap_or_else(|e| panic!("{}: refused: {e:?}", name(case)));
        let mut written = serde_json::Map::new();
        for d in &drafts {
            written.insert(d.name.clone(), d.config_entry());
        }
        assert_eq!(Value::Object(written), case["entries"], "{}", name(case));
    }
}

#[test]
fn refusals_read_as_the_vectors_say() {
    for case in cases().iter().filter(|c| c.get("error").is_some()) {
        let err = match parse(case) {
            Ok(drafts) => panic!("{}: accepted as {} servers", name(case), drafts.len()),
            Err(e) => e,
        };
        let want = &case["error"];
        let code: McpPasteErrorCode = serde_json::from_value(want["code"].clone()).unwrap();
        assert_eq!(err.code, code, "{}: {}", name(case), err.message);
        if let Some(message) = want["message"].as_str() {
            assert_eq!(err.message, message, "{}", name(case));
        } else {
            let prefix = want["messageStartsWith"].as_str().unwrap();
            assert!(
                err.message.starts_with(prefix),
                "{}: {:?} doesn't start with {prefix:?}",
                name(case),
                err.message
            );
        }
        // Display is the words, as a notice shows them.
        assert_eq!(err.to_string(), err.message, "{}", name(case));
    }
}

#[test]
fn no_secret_reaches_a_preview_an_error_or_debug_output() {
    for case in cases().iter().filter(|c| c.get("secrets").is_some()) {
        let secrets = secrets(case);
        let case_name = name(case);
        let outcome = parse(case);
        // Only the outcome the vector expects counts: a refusal of a paste
        // that should read carries no secret for the wrong reason.
        match (&outcome, case.get("servers").is_some()) {
            (Ok(_), false) => panic!("{case_name}: accepted, the vector refuses it"),
            (Err(e), true) => panic!("{case_name}: refused: {e:?}"),
            (Err(e), false) => {
                let code: McpPasteErrorCode =
                    serde_json::from_value(case["error"]["code"].clone()).unwrap();
                assert_eq!(e.code, code, "{case_name}: {}", e.message);
            }
            (Ok(_), true) => {}
        }
        match outcome {
            Ok(drafts) => {
                assert!(!drafts.is_empty(), "{case_name}");
                assert_no_secret(
                    case_name,
                    "the drafts' Debug",
                    &format!("{drafts:?}"),
                    &secrets,
                );
                assert_no_secret(
                    case_name,
                    "the drafts' pretty Debug",
                    &format!("{drafts:#?}"),
                    &secrets,
                );
                let previews: Vec<McpServerPreview> =
                    drafts.iter().map(McpServerDraft::preview).collect();
                assert_no_secret(
                    case_name,
                    "the preview's Debug",
                    &format!("{previews:?}"),
                    &secrets,
                );
                let reply = McpAddPreviewReply::Preview(McpAddPreview {
                    preview_id: "p-synthetic".into(),
                    scope: McpServerScope::Project,
                    saved_to: "/synthetic/fieldnotes/.mcp.json".into(),
                    servers: previews,
                    notes: preview_notes(&drafts, McpServerScope::Project),
                });
                assert_no_secret(
                    case_name,
                    "the serialized reply",
                    &serde_json::to_string(&reply).unwrap(),
                    &secrets,
                );
                // The write does carry them: the mask isn't what's saved.
                let written: String = drafts
                    .iter()
                    .map(|d| d.config_entry().to_string())
                    .collect();
                for secret in &secrets {
                    assert!(
                        written.contains(secret.as_str()),
                        "{case_name}: {secret} not written"
                    );
                }
            }
            Err(err) => {
                assert_no_secret(
                    case_name,
                    "the error's Debug",
                    &format!("{err:?}"),
                    &secrets,
                );
                assert_no_secret(case_name, "the error's words", &err.to_string(), &secrets);
                let reply = McpAddPreviewReply::Problem { problem: err };
                assert_no_secret(
                    case_name,
                    "the serialized problem",
                    &serde_json::to_string(&reply).unwrap(),
                    &secrets,
                );
            }
        }
    }
}

#[test]
fn a_secret_value_never_prints() {
    let secret = SecretValue::new("synthetic-secret-value");
    assert_eq!(secret.expose(), "synthetic-secret-value");
    for shown in [format!("{secret:?}"), format!("{secret:#?}")] {
        assert!(!shown.contains("synthetic-secret-value"), "{shown}");
        assert!(shown.contains(MASK), "{shown}");
    }
}

#[test]
fn notes_read_as_the_vectors_say() {
    for case in vectors()["notes"].as_array().unwrap() {
        let drafts = parse_mcp_paste(case["text"].as_str().unwrap(), None)
            .unwrap_or_else(|e| panic!("{}: refused: {e:?}", name(case)));
        let scope: McpServerScope = serde_json::from_value(case["scope"].clone()).unwrap();
        let want: Vec<McpPreviewNote> = serde_json::from_value(case["notes"].clone()).unwrap();
        assert_eq!(preview_notes(&drafts, scope), want, "{}", name(case));
    }
}

#[test]
fn the_reply_examples_are_what_the_types_write() {
    let reply = &vectors()["reply"];
    let preview: McpAddPreviewReply = serde_json::from_value(reply["preview"].clone()).unwrap();
    assert!(matches!(preview, McpAddPreviewReply::Preview(_)));
    assert_eq!(serde_json::to_value(&preview).unwrap(), reply["preview"]);
    let problem: McpAddPreviewReply = serde_json::from_value(reply["problem"].clone()).unwrap();
    assert!(matches!(problem, McpAddPreviewReply::Problem { .. }));
    assert_eq!(serde_json::to_value(&problem).unwrap(), reply["problem"]);
}

#[test]
fn server_names_are_plain_words_never_paths_or_flags() {
    for ok in [
        "acme-docs",
        "acme_docs",
        "acme.docs",
        "a",
        "A1",
        "docs-mcp",
        &"a".repeat(64),
    ] {
        assert!(valid_server_name(ok), "{ok:?} should be a name");
    }
    for bad in [
        "",
        "-rf",
        "--all",
        ".hidden",
        "_x",
        "../acme",
        "acme/docs",
        "acme\\docs",
        "acme docs",
        "acme;docs",
        "acme\u{7}docs",
        "acme\ndocs",
        "ácme",
        &"a".repeat(65),
    ] {
        assert!(!valid_server_name(bad), "{bad:?} should not be a name");
    }
}

#[test]
fn a_one_megabyte_paste_is_refused_before_it_is_read() {
    // Valid JSON, so only the size can refuse it.
    let filler = "x".repeat(1 << 20);
    let text = format!(
        "{{\"mcpServers\":{{\"acme-docs\":{{\"command\":\"npx\",\"args\":[\"{filler}\"]}}}}}}"
    );
    assert!(text.len() > MAX_PASTE_BYTES);
    let err = parse_mcp_paste(&text, None).unwrap_err();
    assert_eq!(err.code, McpPasteErrorCode::TooLarge);
    assert_eq!(
        err.message,
        "That's more than 64 KB. Paste one server's settings, not a whole file."
    );
    // Just over the limit is refused; at the limit (blank padding) it reads.
    let url = "https://mcp.example.test/sse";
    let at_limit = format!("{url}{}", " ".repeat(MAX_PASTE_BYTES - url.len()));
    assert_eq!(at_limit.len(), MAX_PASTE_BYTES);
    assert!(parse_mcp_paste(&at_limit, None).is_ok());
    let over = format!("{at_limit} ");
    assert_eq!(
        parse_mcp_paste(&over, None).unwrap_err().code,
        McpPasteErrorCode::TooLarge
    );
}

#[test]
fn thirty_two_servers_read_and_thirty_three_are_refused() {
    let block = |n: usize| {
        let servers: Vec<String> = (0..n)
            .map(|i| format!("\"acme-{i:02}\":{{\"command\":\"acme\",\"args\":[\"{i}\"]}}"))
            .collect();
        format!("{{\"mcpServers\":{{{}}}}}", servers.join(","))
    };
    let drafts = parse_mcp_paste(&block(MAX_PASTE_SERVERS), None).unwrap();
    assert_eq!(drafts.len(), MAX_PASTE_SERVERS);
    // In name order.
    assert_eq!(drafts[0].name, "acme-00");
    assert_eq!(drafts[31].name, "acme-31");
    let err = parse_mcp_paste(&block(MAX_PASTE_SERVERS + 1), None).unwrap_err();
    assert_eq!(err.code, McpPasteErrorCode::TooManyServers);
    assert_eq!(
        err.message,
        "That's more than 32 servers. Add them a few at a time."
    );
}

#[test]
fn a_command_line_is_tokenized_never_given_to_a_shell() {
    // Every unquoted shell operator is refused; quoted, each is one plain
    // argument, byte for byte.
    for op in [";", "|", "&", "<", ">", "`", "$("] {
        let bare = format!("acme-docs --x a{op}b");
        let err = parse_mcp_paste(&bare, None).unwrap_err();
        assert_eq!(err.code, McpPasteErrorCode::ShellSyntax, "{bare}");
        assert!(
            err.message.contains(&format!("“{op}”")),
            "{bare}: {}",
            err.message
        );
        for quoted in [
            format!("acme-docs --x 'a{op}b'"),
            format!("acme-docs --x \"a{op}b\""),
        ] {
            // `$(` and a backtick inside double quotes would expand in a
            // shell; Harness keeps them literal only in single quotes.
            if quoted.contains('"') && (op == "$(" || op == "`") {
                let err = parse_mcp_paste(&quoted, None).unwrap_err();
                assert_eq!(err.code, McpPasteErrorCode::ShellSyntax, "{quoted}");
                continue;
            }
            let drafts = parse_mcp_paste(&quoted, None)
                .unwrap_or_else(|e| panic!("{quoted}: refused: {e:?}"));
            let entry = drafts[0].config_entry();
            assert_eq!(entry["command"], "acme-docs", "{quoted}");
            assert_eq!(
                entry["args"],
                serde_json::json!(["--x", format!("a{op}b")]),
                "{quoted}"
            );
        }
    }
    // A backslash keeps the next character plain.
    let drafts = parse_mcp_paste(r"acme-docs --root my\ notes --sep \;", None).unwrap();
    assert_eq!(
        drafts[0].config_entry()["args"],
        serde_json::json!(["--root", "my notes", "--sep", ";"])
    );
}

// ------------------------------------------------- breaker additions
//
// From the mutation pass (docs/test-plans/mcp-add-server.md, "Breaker").

/// Every secret a paste that reads holds is one the engine masks out of
/// graff's words (`secret_values`), not only out of the preview. A header
/// value missing from it reached a notice in the clear when graff echoed it.
#[test]
fn every_secret_in_a_paste_is_one_the_engine_masks_out_of_graffs_words() {
    for case in cases()
        .iter()
        .filter(|c| c.get("secrets").is_some() && c.get("servers").is_some())
    {
        let Ok(drafts) = parse(case) else {
            continue; // refused when it should read: pastes_read_as_the_vectors_say says so
        };
        let masked: Vec<&str> = drafts.iter().flat_map(|d| d.secret_values()).collect();
        for secret in secrets(case) {
            assert!(
                masked.iter().any(|v| v.contains(secret.as_str())),
                "{}: {secret:?} isn't among the values masked out of graff's words",
                name(case)
            );
        }
    }
    // A header is a secret in a JSON paste too.
    let drafts = parse_mcp_paste(
        r#"{"mcpServers":{"acme-board":{"url":"https://mcp.acme.test/board","headers":{"X-Acme-Key":"synthetic-header-only"}}}}"#,
        None,
    )
    .unwrap();
    assert_eq!(drafts[0].secret_values(), ["synthetic-header-only"]);
}

/// JSON that doesn't read says where, in the vector's words, and nothing
/// of serde's own (which can quote the text).
#[test]
fn json_that_does_not_read_says_only_where() {
    let err = parse_mcp_paste(
        r#"{"mcpServers":{"acme-docs":{"command":"npx","env":{"ACME_TOKEN":"synthetic-env-secret"},}}}"#,
        None,
    )
    .unwrap_err();
    assert_eq!(err.code, McpPasteErrorCode::BadJson);
    let rest = err
        .message
        .strip_prefix("That JSON couldn't be read (line 1, column ")
        .unwrap_or_else(|| panic!("{}", err.message));
    let (column, tail) = rest.split_once(')').unwrap();
    assert!(column.parse::<usize>().is_ok(), "{}", err.message);
    assert_eq!(
        tail,
        ". Check for a missing or extra comma, quote or bracket there."
    );
}

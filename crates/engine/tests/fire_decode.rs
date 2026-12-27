//! The native reader accepts the writer's exact shape. Other rows go through serde.
use harness_engine::RunJournal;
use harness_proto::AgentEvent;

fn text(s: &str) -> AgentEvent {
    AgentEvent::TextDelta { text: s.into() }
}

fn reasoning(s: &str) -> AgentEvent {
    AgentEvent::ReasoningDelta { text: s.into() }
}

#[cfg(fire_native)]
#[path = "../src/fire_decode.rs"]
mod fire_decode;
#[cfg(fire_native)]
#[path = "../src/fire_delta.rs"]
mod fire_delta;

#[cfg(fire_native)]
mod native {
    use super::{AgentEvent, fire_decode::decode, reasoning, text};

    #[test]
    fn canonical_deltas_match_serde() {
        #[derive(serde::Serialize)]
        struct Row {
            seq: u64,
            event: AgentEvent,
        }

        let controls: String = ('\0'..='\x1f').collect();
        let wide = "🌙\0é\"\\\n".repeat(8193);
        for seq in [0, 1, 9, 10, 99, 100, 1 << 32, 1 << 63, u64::MAX] {
            for s in [
                "",
                "plain",
                &controls,
                r#""a/b"\n\u0000\"#,
                "\x7fé e\u{301} 中🌙 العربية\u{2028}\u{2029}\u{10ffff}",
                &wide,
            ] {
                for event in [text(s), reasoning(s)] {
                    let row = Row { seq, event };
                    let line = serde_json::to_string(&row).unwrap();
                    assert_eq!(decode(&line), Some((seq, row.event)));
                }
            }
        }
    }

    #[test]
    fn rejects_bad_sequences_and_strings() {
        let row = |seq: &str, text: &str| {
            format!(r#"{{"seq":{seq},"event":{{"type":"textDelta","text":"{text}"}}}}"#)
        };
        assert!(decode(&row("0", r#"\u001f"#)).is_some());
        for seq in [
            "",
            "01",
            "-1",
            "+1",
            "1.0",
            "1e2",
            "18446744073709551616",
            "999999999999999999999",
        ] {
            assert_eq!(decode(&row(seq, "ok")), None, "seq={seq:?}");
        }
        for text in [
            r#"a"b"#, r"\", r"\x01", r"\u001", r"\u001g", r"\ud800", r"\udc00",
        ] {
            assert_eq!(decode(&row("1", text)), None, "text={text:?}");
        }
        for raw in '\0'..='\x1f' {
            assert_eq!(decode(&row("1", &format!("a{raw}b"))), None, "{raw:?}");
        }
    }

    #[test]
    fn declines_damaged_frames_and_delegates_non_control_unicode() {
        for line in [
            r#"{"seq"?1,"event":{"type":"textDelta","text":""}}"#,
            r#"{"seq":1,"event":{"type":"textDelta","text":?"}}"#,
            r#"{"seq":1,"event":{"type":"textDelta","text":""}?"#,
            r#"{"seq"::,"event":{"type":"textDelta","text":""}}"#,
            r#"{"seq":1,"event":{"type":"textDelta","text":"\0"}}"#,
            // Valid JSON; leave U+0100 to serde instead of decoding it as NUL.
            r#"{"seq":1,"event":{"type":"textDelta","text":"\u0100"}}"#,
        ] {
            assert_eq!(decode(line), None, "{line}");
        }
    }

    #[test]
    fn declines_other_shapes_and_incomplete_frames() {
        let line = r#"{"seq":1,"event":{"type":"reasoningDelta","text":"a\"b"}}"#;
        assert!(decode(line).is_some());
        for end in 0..line.len() {
            assert_eq!(decode(&line[..end]), None, "truncated at {end}");
        }
        for suffix in ["x", " ", "\n", "\0", line] {
            assert_eq!(decode(&format!("{line}{suffix}")), None, "{suffix:?}");
        }
        for other in [
            r#"{"event":{"type":"textDelta","text":"x"},"seq":1}"#,
            r#"{"seq":1,"event":{"text":"x","type":"reasoningDelta"}}"#,
            r#"{"seq":1,"event":{"type":"textDelta","text":"x","more":"y"}}"#,
            r#"{"seq":1,"event":{"type":"reasoningDelta","text":"x"},"more":1}"#,
            r#"{"seq":1,"event":{"type":"userMessage","text":"x"}}"#,
            r#"{"seq":1,"event":{"type":"textDelta","text":null}}"#,
        ] {
            assert_eq!(decode(other), None, "{other}");
        }
    }
}

#[test]
fn mixed_replay_preserves_serde_fallback() {
    let dir = tempfile::tempdir().unwrap();
    let rows = r#"{"seq":1,"event":{"type":"textDelta","text":"a\n\u0000"}}
{"seq":2,"event":{"type":"userMessage","text":"b"}}
{"seq":3,"event":{"type":"textDelta","text":"bad"}}garbage
{"event":{"text":"\ud83c\udf19","type":"reasoningDelta"},"seq":4}
{"seq":5,"event":{"type":"textDelta","text":"c","extra":true}}
{"seq":6,"event":{"type":"reasoningDelta","text":"中\"\\"}}
{"seq":7,"event":{"type":"textDelta","text":"\q"}}"#;
    std::fs::write(dir.path().join("mixed.jsonl"), rows).unwrap();
    let journal = RunJournal::open(dir.path()).unwrap();
    let expected = [
        (1, text("a\n\0")),
        (2, AgentEvent::UserMessage { text: "b".into() }),
        (4, reasoning("🌙")),
        (5, text("c")),
        (6, reasoning("中\"\\")),
    ];
    assert_eq!(journal.replay("mixed", 0).unwrap(), expected);
    assert_eq!(journal.replay("mixed", 1).unwrap(), expected[1..]);
    assert_eq!(journal.replay("mixed", 7).unwrap(), expected);
    assert_eq!(
        journal.last_event("mixed").unwrap().as_ref(),
        expected.last()
    );
}

#[test]
fn tail_skips_torn_rows_and_resumes_sequence() {
    let dir = tempfile::tempdir().unwrap();
    let rows = r#"{"seq":1,"event":{"type":"reasoningDelta","text":"a"}}
{"seq":2,"event":{"text":"\u00e9","type":"textDelta"}}
{"seq":3,"event":{"type":"textDelta","text":"cut\u00"#;
    std::fs::write(dir.path().join("tail.jsonl"), rows).unwrap();
    let journal = RunJournal::open(dir.path()).unwrap();
    assert_eq!(journal.last_event("tail").unwrap(), Some((2, text("é"))));
    let next = reasoning("why?\n");
    assert_eq!(journal.append("tail", &next).unwrap(), 3);
    assert_eq!(journal.replay("tail", 2).unwrap(), [(3, next.clone())]);
    assert_eq!(journal.last_event("tail").unwrap(), Some((3, next)));
}

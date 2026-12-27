//! Exercise the same persisted replay path used by session subscribers.
use std::io::{BufWriter, Write};
use std::time::Instant;

use harness_engine::run_journal::RunJournal;
use harness_proto::AgentEvent;

#[test]
fn reconnect_beyond_one_window_costs_less_than_full_history() {
    let dir = tempfile::tempdir().unwrap();
    let journal = RunJournal::open(dir.path()).unwrap();
    let path = dir.path().join("busy.jsonl");
    let mut writer = BufWriter::new(std::fs::File::create(&path).unwrap());
    let text = "x".repeat(256);
    for seq in 1..=32_768 {
        writeln!(
            writer,
            r#"{{"seq":{seq},"event":{{"type":"textDelta","text":"{text}"}}}}"#
        )
        .unwrap();
    }
    writer.write_all(b"{torn").unwrap();
    writer.flush().unwrap();
    drop(writer);

    // The requested suffix spans several 64 KiB windows, but only 1/64 of the rows.
    let start = Instant::now();
    let full = journal.replay("busy", 0).unwrap();
    let full_time = start.elapsed();
    assert_eq!(full.len(), 32_768);
    let start = Instant::now();
    let recent = journal.replay("busy", 32_256).unwrap();
    let recent_time = start.elapsed();
    assert_eq!(recent, full[32_256..]);
    eprintln!(
        "full {full_time:?}, recent {recent_time:?}, result capacity {} vs {}",
        full.capacity(),
        recent.capacity()
    );
    assert!(recent_time * 5 < full_time);
    assert!(recent.capacity() * 8 < full.capacity());
}

#[test]
fn replay_handles_gaps_wide_events_and_replaced_journals() {
    let dir = tempfile::tempdir().unwrap();
    let journal = RunJournal::open(dir.path()).unwrap();
    let path = dir.path().join("wide.jsonl");
    let mut writer = BufWriter::new(std::fs::File::create(&path).unwrap());
    for (seq, size) in [(1, 131_072), (3, 72_000), (9, 2), (10, 140_000)] {
        let text = "y".repeat(size);
        writeln!(
            writer,
            r#"{{"seq":{seq},"event":{{"type":"textDelta","text":"{text}"}}}}"#
        )
        .unwrap();
        writer.write_all(b"\n{torn\n").unwrap();
    }
    writer.flush().unwrap();
    drop(writer);
    let full = journal.replay("wide", 0).unwrap();
    assert_eq!(full.len(), 4);
    assert!(matches!(&full[3].1, AgentEvent::TextDelta { text } if text.len() == 140_000));
    for (cursor, index) in [
        (1, 1),
        (2, 1),
        (3, 2),
        (8, 2),
        (9, 3),
        (10, 4),
        (11, 0),
        (u64::MAX, 0),
    ] {
        assert_eq!(
            journal.replay("wide", cursor).unwrap(),
            full[index..],
            "after {cursor}"
        );
    }
}

#[test]
fn replay_keeps_complete_events_before_a_split_utf8_tail() {
    let dir = tempfile::tempdir().unwrap();
    let journal = RunJournal::open(dir.path()).unwrap();
    let event = AgentEvent::TextDelta { text: "ok".into() };
    let mut file = std::fs::File::create(dir.path().join("split.jsonl")).unwrap();
    for seq in [1, 2] {
        writeln!(
            file,
            r#"{{"seq":{seq},"event":{{"type":"textDelta","text":"ok"}}}}"#
        )
        .unwrap();
    }
    // A crash after the first byte of a multibyte character.
    file.write_all(b"{\"seq\":3,\"event\":{\"type\":\"textDelta\",\"text\":\"\xf0")
        .unwrap();
    drop(file);
    assert_eq!(
        journal.replay("split", 1).unwrap(),
        vec![(2, event.clone())]
    );
    assert_eq!(journal.replay("split", 0).unwrap().len(), 2);
    assert_eq!(journal.append("split", &event).unwrap(), 3);
    assert_eq!(journal.replay("split", 2).unwrap(), vec![(3, event)]);
    assert_eq!(journal.replay("split", 0).unwrap().len(), 3);
}

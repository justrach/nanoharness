//! Fire migration oracle. Uses only synthetic journals; does not require Fire to run.
use std::io::Write;

use harness_engine::run_journal::RunJournal;
use harness_proto::AgentEvent;
use serde::Deserialize;

#[derive(Deserialize)]
struct Case {
    name: String,
    events: Vec<AgentEvent>,
    stale: bool,
    queries: Vec<(u64, Vec<u64>)>,
}

fn cases() -> Vec<Case> {
    serde_json::from_str(include_str!(
        "../../../experiments/fire-engine/journal.json"
    ))
    .unwrap()
}

fn seed(journal: &RunJournal, case: &Case) {
    for (i, event) in case.events.iter().enumerate() {
        assert_eq!(journal.append(&case.name, event).unwrap(), i as u64 + 1);
    }
}

fn check(journal: &RunJournal, case: &Case) {
    for (cursor, seqs) in &case.queries {
        let want: Vec<_> = seqs
            .iter()
            .map(|&seq| (seq, case.events[(seq - 1) as usize].clone()))
            .collect();
        assert_eq!(
            journal.replay(&case.name, *cursor).unwrap(),
            want,
            "{} after {cursor}",
            case.name
        );
    }
}

#[test]
fn journal_vectors() {
    let dir = tempfile::tempdir().unwrap();
    let journal = RunJournal::open(dir.path()).unwrap();
    for case in cases() {
        seed(&journal, &case);
        check(&journal, &case);
    }
}

#[test]
fn recovery_vectors() {
    for case in cases() {
        let dir = tempfile::tempdir().unwrap();
        seed(&RunJournal::open(dir.path()).unwrap(), &case);
        if !case.events.is_empty() {
            std::fs::OpenOptions::new()
                .append(true)
                .open(dir.path().join(format!("{}.jsonl", case.name)))
                .unwrap()
                .write_all(br#"{"seq":42,"event":"#)
                .unwrap();
        }
        let journal = RunJournal::open(dir.path()).unwrap();
        assert_eq!(
            journal.stale_sessions().unwrap().contains(&case.name),
            case.stale
        );
        check(&journal, &case);
        let event = AgentEvent::TextDelta {
            text: "next".into(),
        };
        let last = case.events.len() as u64;
        assert_eq!(journal.append(&case.name, &event).unwrap(), last + 1);
        assert_eq!(
            journal.replay(&case.name, last).unwrap(),
            [(last + 1, event)]
        );
    }
}

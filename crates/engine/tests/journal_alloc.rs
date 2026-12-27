//! Keep this measurement alone in its test executable: the counter is process-wide.
use harness_engine::run_journal::RunJournal;
use harness_proto::AgentEvent;
use std::alloc::{GlobalAlloc, Layout, System};
use std::io::Write;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};

struct Count;
static REQUESTED: AtomicUsize = AtomicUsize::new(0);
#[global_allocator]
static ALLOC: Count = Count;

// SAFETY: allocations and deallocations are forwarded unchanged to System.
unsafe impl GlobalAlloc for Count {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        REQUESTED.fetch_add(layout.size(), Relaxed);
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        unsafe { System.dealloc(ptr, layout) }
    }
}

#[test]
fn warmed_delta_writes_avoid_per_row_allocations() {
    #[derive(serde::Serialize)]
    struct Row<'a> {
        seq: u64,
        event: &'a AgentEvent,
    }
    let dir = tempfile::tempdir().unwrap();
    let journal = RunJournal::open(dir.path()).unwrap();
    let event = AgentEvent::TextDelta {
        text: "a".repeat(1024),
    };
    let reference = dir.path().join("reference");
    let mut file = std::fs::File::create(&reference).unwrap();
    // The previous writer serialized to a String and copied it for framing.
    let mut previous = |seq| {
        let line = serde_json::to_string(&Row { seq, event: &event }).unwrap();
        let mut buf = Vec::with_capacity(line.len() + 2);
        buf.extend_from_slice(line.as_bytes());
        buf.push(b'\n');
        file.write_all(&buf).unwrap();
        file.flush().unwrap();
    };
    previous(1);
    journal.append("live", &event).unwrap();
    let start = REQUESTED.load(Relaxed);
    for seq in 2..=1025 {
        previous(seq);
    }
    let middle = REQUESTED.load(Relaxed);
    for seq in 2..=1025 {
        assert_eq!(journal.append("live", &event).unwrap(), seq);
    }
    let end = REQUESTED.load(Relaxed);
    let (before, after) = (middle - start, end - middle);
    eprintln!("1024 warm writes, cumulative Rust allocation requests: {before} -> {after} bytes");
    assert!(after * 10 < before);
    assert_eq!(
        std::fs::read(reference).unwrap(),
        std::fs::read(dir.path().join("live.jsonl")).unwrap()
    );
}

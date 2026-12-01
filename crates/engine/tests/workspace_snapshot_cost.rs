//! Save a large synthetic registry while a sidebar reader waits for the same
//! lock. Mirrors WorkspaceHost's export + SQLite save; not a UI-frame test.
use std::alloc::{GlobalAlloc, Layout, System};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Barrier, Mutex};
use std::time::Instant;

use harness_doc::{OpKind, RegistryDoc, RegistryRow};
use harness_sync::DocsStore;
use serde_json::json;

struct CountAlloc;
static ALLOCS: AtomicUsize = AtomicUsize::new(0);
#[global_allocator]
static ALLOC: CountAlloc = CountAlloc;

// A dedicated test binary: no other tests allocate during the measured export.
unsafe impl GlobalAlloc for CountAlloc {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        ALLOCS.fetch_add(1, Ordering::Relaxed);
        unsafe { System.alloc(layout) }
    }
    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        unsafe { System.dealloc(ptr, layout) }
    }
}

#[test]
fn workspace_snapshot_preserves_v1_without_copying_every_row() {
    const ROWS: usize = 4096;
    let mut doc = RegistryDoc::new("fixture");
    let rows: Vec<RegistryRow> = (0..ROWS)
        .map(|i| RegistryRow {
            id: format!("chat-{i}"),
            kind: "chats".into(),
            seq: 37,
            deleted: i == 1,
            del_hlc: (i == 1).then(|| "0000000000001-000000-old".into()),
            fields: [
                ("title".into(), json!(format!("Synthetic conversation {i}"))),
                ("note".into(), json!("sample ".repeat(20))),
            ]
            .into(),
            clocks: [("title".into(), "0000000000001-000000-old".into())].into(),
        })
        .collect();
    doc.apply_state(37, true, 3, rows);
    for i in (2..ROWS).step_by(4) {
        doc.write(
            "chats",
            &format!("chat-{i}"),
            OpKind::Update,
            [("title".into(), json!("Pending edit"))].into(),
        );
    }
    let start = ALLOCS.load(Ordering::Relaxed);
    let bytes = doc.to_bytes().unwrap();
    let allocations = ALLOCS.load(Ordering::Relaxed) - start;
    let wire: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(wire["v"], 1);
    assert_eq!(wire["serverSeq"], 37);
    assert_eq!(wire["gcFloor"], 3);
    assert_eq!(wire["rows"].as_array().unwrap().len(), ROWS);
    assert_eq!(wire["pending"].as_array().unwrap().len(), 1024);
    let restored = RegistryDoc::from_bytes(&bytes, "fixture").unwrap();
    assert_eq!(restored.cursor(), doc.cursor());
    assert_eq!(restored.pending_len(), doc.pending_len());
    for id in ["chat-0", "chat-1", "chat-2"] {
        assert_eq!(
            restored.overlay_row("chats", id),
            doc.overlay_row("chats", id)
        );
    }
    let dir = tempfile::tempdir().unwrap();
    let store = DocsStore::open(dir.path()).unwrap();
    let reg = Mutex::new(doc);
    let mut waits = Vec::new();
    for _ in 0..7 {
        let locked = Barrier::new(2);
        std::thread::scope(|scope| {
            let save = scope.spawn(|| {
                let doc = reg.lock().unwrap();
                locked.wait();
                let snapshot = doc.to_bytes().unwrap();
                store.save_snapshot("fixture-registry", &snapshot).unwrap();
                drop(doc);
            });
            locked.wait();
            let start = Instant::now();
            let doc = reg.lock().unwrap();
            let _ = doc.overlay_row("chats", "chat-2").unwrap();
            waits.push(start.elapsed());
            drop(doc);
            save.join().unwrap();
        });
    }
    waits.sort();
    eprintln!(
        "snapshot: {ROWS} rows, 1024 pending, {} bytes, {allocations} export allocations, median contended read {:?}",
        bytes.len(),
        waits[3]
    );
    assert!(
        allocations < ROWS / 4,
        "an export must not allocate once per row"
    );
}

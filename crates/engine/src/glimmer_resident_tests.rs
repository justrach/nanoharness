//! Exercise real subprocess pipes and the app's local RPC with synthetic tokens.
//! No weights, network connection, or hardware-specific runtime required.

use super::*;
use harness_rpc::RpcService;
use std::fs;
use std::os::unix::fs::PermissionsExt;

// A FIFO lets the test observe each phase before releasing the next frame.
// The watchdog only bounds a broken implementation that stops reading/writing.
const FIXTURE: &str = r#"#!/usr/bin/python3 -I
import json, os, select, signal, sys

signal.alarm(15)
os.chdir(os.path.dirname(os.path.realpath(__file__)))
def record(path, text):
    with open(path, "a") as f:
        print(text, file=f)

record("pids", os.getpid())
record("args", json.dumps(sys.argv[1:]))
if "--session" not in sys.argv:
    sys.exit("expected --session")

gate = os.open("gate", os.O_RDWR) if os.path.exists("gate") else None
def pause():
    if gate is not None:
        assert os.read(gate, 1) == b"+"

record("waiting", "before READY")
pause()
if select.select([sys.stdin], [], [], 0)[0]:
    sys.exit("received command before READY")
print("READY", flush=True)
if os.path.exists("stall"):
    signal.pause()  # A large prompt cannot finish writing to this pipe.
for command in sys.stdin:
    record("commands", command.rstrip("\n"))
    if command == "QUIT\n":
        break
    _, limit, tokens = command.split()
    total = len(tokens.split(","))
    print("PREFILL", min(2, total), total, flush=True)
    pause()
    if os.path.exists("fail"):
        with open("fail") as f:
            mode = f.read()
        os.unlink("fail")
        if mode == "eof":
            sys.exit(11)
        if mode == "error":
            print("ERROR synthetic refusal", flush=True)
        else:
            print(mode, flush=True)
        continue
    print("DECODE 1", flush=True)
    pause()
    print("GEN_TOKENS 42,200008", flush=True)
"#;

fn fixture() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    let binary = dir.path().join("nano-glimmer");
    fs::write(&binary, FIXTURE).unwrap();
    fs::set_permissions(binary, fs::Permissions::from_mode(0o755)).unwrap();
    dir
}

fn worker(dir: &Path, model: NativeModelKind, slot: GlimmerProgressSlot) -> ChildGlimmerWorker {
    ChildGlimmerWorker::new_with_progress(
        dir.join("nano-glimmer"),
        dir.join("weights"),
        Some(dir.join("shaders")),
        Some(dir.join("draft")),
        131_072,
        vec![200_008],
        model,
        slot,
    )
    .unwrap()
}

fn request(id: u64, tokens: &[u32], max_tokens: u32, reset: bool) -> WorkerRequest {
    WorkerRequest {
        id,
        tokens: tokens.to_vec(),
        max_tokens,
        reset,
        return_logits: false,
    }
}

fn assert_reaped(dir: &Path, starts: usize) {
    let pids = fs::read_to_string(dir.join("pids")).unwrap();
    assert_eq!(
        pids.lines().count(),
        starts,
        "unexpected number of process launches"
    );
    for pid in pids.lines() {
        let pid = pid.parse::<libc::pid_t>().unwrap();
        // SAFETY: WNOHANG with a null status pointer checks only this fixture child.
        let result = unsafe { libc::waitpid(pid, std::ptr::null_mut(), libc::WNOHANG) };
        let error = std::io::Error::last_os_error();
        assert_eq!(result, -1, "fixture {pid} still running or unreaped");
        assert_eq!(error.raw_os_error(), Some(libc::ECHILD));
    }
}

#[test]
fn one_process_handles_staged_prompt_continuation_and_reset() {
    let dir = fixture();
    let root = dir.path();
    let mut child = worker(root, NativeModelKind::Glimmer, Arc::default());
    let staged = child.request(&request(1, &[10, 20], 0, true)).unwrap();
    assert!(staged.tokens.is_empty());
    assert_eq!(staged.cache_after, 2);
    let first = child.request(&request(2, &[30], 8, false)).unwrap();
    assert_eq!(first.tokens, [42, 200_008]);
    assert!(first.eos);
    assert_eq!((first.id, first.cache_before, first.cache_after), (2, 2, 5));
    let next = child.request(&request(3, &[40], 7, false)).unwrap();
    assert_eq!((next.id, next.cache_before, next.cache_after), (3, 5, 8));
    let reset = child.request(&request(4, &[50], 6, true)).unwrap();
    assert_eq!((reset.id, reset.cache_before, reset.cache_after), (4, 0, 3));
    child.close(true);
    assert_reaped(root, 1);
    assert_eq!(
        fs::read_to_string(root.join("commands")).unwrap(),
        "GENERATE 8 10,20,30\nGENERATE 7 10,20,30,42,200008,40\nGENERATE 6 50\nQUIT\n"
    );
    let args: Vec<String> =
        serde_json::from_str(&fs::read_to_string(root.join("args")).unwrap()).unwrap();
    for flag in [
        "--session",
        "--raw",
        "--model",
        "--prefix-cache",
        "--shaders",
        "--draft",
        "--draft-tree",
        "--max-ctx",
    ] {
        assert!(args.iter().any(|s| s == flag), "missing {flag}");
    }
    assert!(
        !args
            .iter()
            .any(|s| s == "--prompt-tokens" || s == "--max-tokens" || s.contains("10,20"))
    );
}

#[test]
fn prompt_of_65536_tokens_fits_one_stdin_command() {
    let dir = fixture();
    let mut child = worker(dir.path(), NativeModelKind::GlimmerInt8, Arc::default());
    let prompt = vec![123_456; 65_536];
    let reply = child.request(&request(1, &prompt, 8, true)).unwrap();
    assert_eq!(reply.tokens, [42, 200_008]);
    assert_eq!(reply.cache_after, 65_538);
    child.close(true);
    let commands = fs::read_to_string(dir.path().join("commands")).unwrap();
    let csv = commands
        .strip_prefix("GENERATE 8 ")
        .unwrap()
        .strip_suffix("\nQUIT\n")
        .unwrap();
    assert!(csv.split(',').eq(std::iter::repeat_n("123456", 65_536)));
    assert!(
        !fs::read_to_string(dir.path().join("args"))
            .unwrap()
            .contains("123456")
    );
}

fn check_recovery(mode: &str) {
    let dir = fixture();
    let root = dir.path();
    fs::write(root.join("fail"), mode).unwrap();
    let slot: GlimmerProgressSlot = Arc::default();
    let mut child = worker(root, NativeModelKind::Glimmer, slot.clone());
    let error = child.request(&request(1, &[11, 22], 4, true)).unwrap_err();
    if mode == "error" {
        assert!(error.contains("synthetic refusal"), "{error}");
    }
    assert!(
        slot.lock().unwrap().is_none(),
        "progress remained after {mode}"
    );
    assert_reaped(root, 1);
    let retry = child.request(&request(2, &[33], 5, true)).unwrap();
    assert_eq!(retry.tokens, [42, 200_008]);
    assert_eq!((retry.cache_before, retry.cache_after), (0, 3));
    assert!(slot.lock().unwrap().is_none());
    child.close(true);
    assert_reaped(root, 2);
    let commands = fs::read_to_string(root.join("commands")).unwrap();
    assert_eq!(
        commands
            .lines()
            .filter(|line| line.starts_with("GENERATE"))
            .collect::<Vec<_>>(),
        ["GENERATE 4 11,22", "GENERATE 5 33"]
    );
}

#[test]
fn error_frame_clears_progress_and_restarts_worker() {
    check_recovery("error");
}

#[test]
fn unexpected_eof_clears_progress_and_restarts_worker() {
    check_recovery("eof");
}

#[test]
fn invalid_counts_or_empty_output_fail_and_clear_the_session() {
    // The fixture has already sent PREFILL 2 2. A valid result after each
    // bad frame makes ignoring it observable instead of waiting for EOF.
    for frame in [
        "PREFILL 2 3",
        "PREFILL 3 2",
        "PREFILL 1 2",
        "DECODE 0",
        "DECODE 5",
        "DECODE 2\nDECODE 1",
        "DECODE 1\nPREFILL 2 2",
        "DECODE 3",
        "GEN_TOKENS ",
        "GEN_TOKENS ,",
        "GEN_TOKENS 1,2,3,4,5",
    ] {
        check_recovery(&format!("{frame}\nGEN_TOKENS 42,200008"));
    }
}

#[test]
fn missing_token_in_a_result_never_silently_shortens_the_history() {
    check_recovery("GEN_TOKENS 42,,200008");
}

#[tokio::test]
async fn stop_reaps_a_stalled_child_during_loading_or_a_large_prompt_write() {
    for loading in [true, false] {
        let dir = fixture();
        let root = dir.path();
        if loading {
            assert!(
                Command::new("mkfifo")
                    .arg(root.join("gate"))
                    .status()
                    .unwrap()
                    .success()
            );
        } else {
            fs::write(root.join("stall"), "").unwrap();
        }
        let slot: GlimmerProgressSlot = Arc::default();
        let mut child = worker(root, NativeModelKind::Glimmer, slot.clone());
        let cancel = child.cancel.clone();
        let task = tokio::task::spawn_blocking(move || {
            child.request(&request(1, &vec![123_456; 65_536], 4, true))
        });
        let phase = if loading { "loading" } else { "prefill" };
        tokio::time::timeout(Duration::from_secs(5), async {
            while !root.join("waiting").exists()
                || slot
                    .lock()
                    .unwrap()
                    .as_ref()
                    .is_none_or(|p| p.phase != phase)
            {
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("worker never entered the requested phase");
        cancel.cancel();
        let error = tokio::time::timeout(Duration::from_secs(3), task)
            .await
            .expect("Stop waited for the hung child")
            .unwrap()
            .unwrap_err();
        assert!(error.contains("stopped"), "{error}");
        assert!(slot.lock().unwrap().is_none());
        assert_reaped(root, 1);
    }
}

#[test]
fn drop_and_forced_close_reap_the_process() {
    for force in [false, true] {
        let dir = fixture();
        let mut child = worker(dir.path(), NativeModelKind::Glimmer, Arc::default());
        child.request(&request(1, &[1, 2, 3], 4, true)).unwrap();
        if force {
            child.close(false);
            assert_reaped(dir.path(), 1);
        }
        drop(child);
        assert_reaped(dir.path(), 1);
    }
}

async fn progress(rpc: &crate::rpc::EngineRpc) -> Value {
    rpc.handle("GetNativeGlimmerProgress", json!({}))
        .await
        .unwrap()
        .into_value()
        .unwrap()
}

#[tokio::test]
async fn progress_rpc_waits_for_ready_and_reports_only_active_model_counts() {
    let data = tempfile::tempdir().unwrap();
    let core = crate::EngineCore::assemble(
        data.path(),
        Arc::new(HarnessRegistry::new()),
        crate::HarnessId::Mock,
        None,
    )
    .unwrap();
    let rpc = core.rpc_service();
    assert_eq!(progress(&rpc).await, Value::Null);
    for (kind, model) in [
        (NativeModelKind::Glimmer, "glimmer"),
        (NativeModelKind::GlimmerInt8, "glimmer_int8"),
    ] {
        let dir = fixture();
        let gate = dir.path().join("gate");
        assert!(
            Command::new("mkfifo")
                .arg(&gate)
                .status()
                .unwrap()
                .success()
        );
        let mut gate = fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(gate)
            .unwrap();
        let root = dir.path().to_owned();
        let slot = core.flint.glimmer_progress_slot();
        let task = tokio::task::spawn_blocking(move || {
            let mut child = worker(&root, kind, slot);
            let result = child.request(&request(1, &[111, 222, 333], 8, true));
            (child, result)
        });
        for (phase, current, total) in [("loading", 0, 0), ("prefill", 2, 3), ("decode", 1, 8)] {
            let expected = json!({"model":model, "phase":phase, "current":current, "total":total});
            let mut last = Value::Null;
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    last = progress(&rpc).await;
                    if last == expected && dir.path().join("waiting").exists() {
                        return;
                    }
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap_or_else(|_| panic!("expected {expected}, saw {last}"));
            gate.write_all(b"+").unwrap();
        }
        let (mut child, result) = task.await.unwrap();
        assert_eq!(result.unwrap().tokens, [42, 200_008]);
        assert_eq!(progress(&rpc).await, Value::Null);
        child.close(true);
        assert_eq!(progress(&rpc).await, Value::Null);
    }
    core.shutdown().await;
}

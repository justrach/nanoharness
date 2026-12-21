//! Byte parity with the JSONL sent by ChildFlintWorker::request.
#![cfg(fire_native)]
#[path = "../src/fire_delta.rs"]
#[allow(dead_code)]
mod fire_delta;
#[path = "../src/fire_request.rs"]
mod fire_request;

use harness_engine::flint_protocol::{self, WorkerRequest};

// Run separately from correctness CI with --profile headless -- --ignored --nocapture.
#[test]
#[ignore = "timing experiment; use the optimized headless profile"]
fn bench_request_jsonl() {
    use std::{hint::black_box, time::Instant};
    assert!(!cfg!(debug_assertions), "use --profile headless");
    for (label, count, limit) in [
        ("single", 1, 248_077),
        ("followup", 64, 248_077),
        ("prompt", 4096, 248_077),
        ("prefill", 65_536, 248_077),
        ("small-ids", 65_536, 1_000),
        ("wide-ids", 65_536, u32::MAX),
    ] {
        let mut seed = 73u32;
        let req = WorkerRequest {
            id: 1234,
            tokens: (0..count)
                .map(|_| {
                    seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
                    seed % limit
                })
                .collect(),
            max_tokens: 4096,
            reset: count > 64,
            return_logits: false,
        };
        let expected = serde_line(&req);
        assert!(fire_request::line(&req).unwrap() == expected.as_bytes());
        let size = 100 + 11 * count;
        let mut fire = vec![0; size];
        let mut serde = Vec::with_capacity(size);
        let n = fire_request::encode(&mut fire, &req).unwrap();
        assert!(
            fire[..n] == *expected.as_bytes(),
            "{label}: Fire byte mismatch"
        );
        serde_json::to_writer(&mut serde, &req).unwrap();
        serde.push(b'\n');
        assert!(serde == expected.as_bytes());
        let loops = (1_000_000 / expected.len()).max(5);
        let mut times = [[0u64; 15]; 4];
        // Rotate the order; discard the first complete round. Inputs, parity
        // checks and stdout are deliberately outside the timed sections.
        for round in 0..=15 {
            for offset in 0..4 {
                let method = (round + offset) % 4;
                let start = Instant::now();
                for _ in 0..loops {
                    let req = black_box(&req);
                    match method {
                        0 => {
                            black_box(serde_line(req));
                        }
                        1 => {
                            serde.clear();
                            serde_json::to_writer(&mut serde, req).unwrap();
                            serde.push(b'\n');
                            black_box(serde.as_slice());
                        }
                        2 => {
                            black_box(fire_request::line(req).unwrap());
                        }
                        _ => {
                            let n = fire_request::encode(&mut fire, req).unwrap();
                            black_box(&fire[..n]);
                        }
                    }
                }
                let elapsed = start.elapsed().as_nanos() as u64;
                if round > 0 {
                    times[method][round - 1] = elapsed / loops as u64;
                }
            }
        }
        let [old, reused, cold, warm] = times.map(|mut samples| {
            samples.sort_unstable();
            samples[7]
        });
        println!(
            "{label}: {} bytes; ns/frame serde_string={old} serde_reuse={reused} fire_alloc={cold} fire_reuse={warm}",
            expected.len()
        );
    }
}

fn serde_line(req: &WorkerRequest) -> String {
    let mut line = serde_json::to_string(req).unwrap();
    line.push('\n');
    line
}

#[track_caller]
fn check_at(req: &WorkerRequest, expected: &str, capacity: usize) {
    const GUARD: [u8; 33] = [0xa5; 33];
    let start = GUARD.len();
    let end = start + capacity;
    let mut buf = vec![0xa5; end + GUARD.len()];
    let written = fire_request::encode(&mut buf[start..end], req);
    assert_eq!(buf[..start], GUARD, "before dst, capacity={capacity}");
    assert_eq!(buf[end..], GUARD, "after dst, capacity={capacity}");

    let want = (capacity >= expected.len()).then_some(expected.len());
    assert_eq!(written, want, "id={}, capacity={capacity}", req.id);
    if let Some(n) = written {
        // Report only the first mismatch, even for a full native chunk.
        for (i, byte) in buf[start..start + n].iter().enumerate() {
            assert_eq!(*byte, expected.as_bytes()[i], "id={}, byte {i}", req.id);
        }
    }
}

#[track_caller]
fn check(req: &WorkerRequest) {
    let expected = serde_line(req);
    assert!(fire_request::line(req).unwrap() == expected.as_bytes());
    let n = expected.len();
    for capacity in [0, n - 1, n, n + 32] {
        check_at(req, &expected, capacity);
    }
}

#[test]
fn empty_and_singleton_frames_preserve_flags() {
    for reset in [false, true] {
        for return_logits in [false, true] {
            for tokens in [vec![], vec![0]] {
                check(&WorkerRequest {
                    id: 0,
                    tokens,
                    max_tokens: 0,
                    reset,
                    return_logits,
                });
            }
        }
    }
}

#[test]
fn widest_empty_frame_fits_allocation() {
    check(&WorkerRequest {
        id: u64::MAX,
        tokens: vec![],
        max_tokens: u32::MAX,
        reset: false,
        return_logits: false,
    });
}

#[test]
fn wide_interior_triplets_and_million_carry_match_serde() {
    check(&WorkerRequest {
        id: 1,
        tokens: vec![1_001_003, 1_999_999_999],
        max_tokens: 1,
        reset: false,
        return_logits: false,
    });
}

#[test]
fn unsigned_fields_keep_their_full_width() {
    for id in [u32::MAX as u64, 1 << 32, i64::MAX as u64, 1 << 63, u64::MAX] {
        check(&WorkerRequest {
            id,
            tokens: vec![0, i32::MAX as u32, 1 << 31, u32::MAX, 1],
            max_tokens: u32::MAX,
            reset: true,
            return_logits: false,
        });
    }
}

#[test]
fn decimal_width_transitions_match_serde() {
    for exponent in 1..=19 {
        let power = 10u64.pow(exponent);
        for id in [power - 1, power, power + 1] {
            let value = u32::try_from(id).unwrap_or(42);
            check(&WorkerRequest {
                id,
                tokens: vec![7, value, 0, value],
                max_tokens: value,
                reset: false,
                return_logits: true,
            });
        }
    }
}

#[test]
fn every_short_capacity_is_rejected() {
    let req = WorkerRequest {
        id: u64::MAX,
        tokens: vec![3, 12, 100, 123_456, u32::MAX],
        max_tokens: 4096,
        reset: false,
        return_logits: false,
    };
    let expected = serde_line(&req);
    for capacity in 0..=expected.len() {
        check_at(&req, &expected, capacity);
    }
}

#[test]
fn full_native_chunk_matches_serde() {
    assert_eq!(flint_protocol::NATIVE_CHUNK, 65_536);
    let tokens = (0..flint_protocol::NATIVE_CHUNK as u32)
        .map(|i| if i % 2 == 0 { i } else { u32::MAX - i })
        .collect();
    check(&WorkerRequest {
        id: 17,
        tokens,
        max_tokens: 1,
        reset: true,
        return_logits: true,
    });
}

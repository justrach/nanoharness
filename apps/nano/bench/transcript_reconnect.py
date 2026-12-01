"""Offline wire replay: real Rust frame builders + released Zig parser/apply. No IPC."""
import os
import pathlib
import re
import statistics
import subprocess

root = pathlib.Path(__file__).resolve().parents[3]
out = root / 'target/perf-trial/transcript'
out.mkdir(exist_ok=True, parents=True)
env = dict(os.environ, CARGO_PROFILE_DEV_DEBUG='0', CARGO_INCREMENTAL='0',
           ZIG_GLOBAL_CACHE_DIR=str(out/'cache'), ZIG_LOCAL_CACHE_DIR=str(out/'cache-local'))

def run(args, check=True, **kwargs):
    return subprocess.run(args, cwd=out, env=env, check=check, **kwargs)

(out/'frames.rs').write_text(r'''
use harness_doc::*;
use serde_json::{Value, json};
fn row(i: usize) -> SessionMessageEntry {
    SessionMessageEntry {
        id: format!("e{i}"),
        role: MessageRole::Assistant,
        parts: vec![MessagePart::Text {
            id: format!("p{i}"),
            text: format!("reply {i}: {}", "x".repeat(160)),
        }],
        created_at: i as i64,
        device_id: "mock".into(),
        status: Some(MessageStatus::Complete),
        continuation_of: None,
        duration_ms: None,
    }
}
fn reset(rows: &[SessionMessageEntry]) -> Value {
    json!(TranscriptUpdate {
        frame: TranscriptFrame::reset(rows),
        context_usage: None,
        replay_baseline: Some(TranscriptBaseline::capture(rows))
    })
}
fn save(name: &str, v: Value) {
    std::fs::write(name, serde_json::to_vec(&v).unwrap()).unwrap();
}
fn main() {
    let mut rows: Vec<_> = (0..10000).map(row).collect();
    save("held", reset(&rows));
    let known: Vec<_> = rows
        .iter()
        .map(|e| (e.id.clone(), entry_sum_of(e)))
        .collect();
    rows.remove(7);
    rows[2].parts = vec![MessagePart::Text {
        id: "p2".into(),
        text: "edited".into(),
    }];
    rows.push(row(10000));
    save("full", reset(&rows));
    let mut tail = reset(&rows[rows.len() - 128..]);
    tail["historyPending"] = json!(true);
    save("tail", tail);
    let (changed, holds) = tail_since_known(&known, &rows[rows.len() - 48..]);
    let mut preview = reset(&changed);
    preview["historyPending"] = json!(true);
    save("preview", preview);
    let f = delta_from_known(&holds, &rows);
    let sent = match &f {
        TranscriptFrame::Delta { upsert, .. } => {
            upsert.iter().map(|u| u.entry.clone()).collect::<Vec<_>>()
        }
        _ => panic!(),
    };
    let mut d = json!(TranscriptUpdate {
        frame: f,
        context_usage: None,
        replay_baseline: Some(TranscriptBaseline::capture(&sent))
    });
    d["since"] = json!(true);
    d["orderSum"] = json!(order_sum(rows.iter().map(|e| e.id.as_str())));
    save("delta", d);
    for (key, params) in [
        ("opening", json!({"chatId":"mock","openingTail":true})),
        ("direct", json!({"chatId":"mock","openingTail":false})),
        ("since", json!({"chatId":"mock","known":known})),
    ] {
        save(key, json!({"method":"WatchDocMessages","params":params}));
    }
}
''')
# Select crates from one resolved dependency graph via Cargo (no guessing rlib hashes).
manifest=out/'Cargo.toml'
manifest.write_text(f'''[package]\nname="frame-trial"\nversion="0.0.0"\nedition="2024"\n[workspace]\n[dependencies]\nharness-doc={{path="{root}/crates/doc"}}\nserde_json="1"\n[[bin]]\nname="frames"\npath="frames.rs"\n''')
import shutil
shutil.copyfile(root/'Cargo.lock',out/'Cargo.lock')
run([root/'scripts/heavy-build.sh','cargo','run','--offline','--target-dir',out/'build','--quiet'])
(out/'replay.zig').write_text(r'''
const std = @import("std");
const T = @import("client").Transcript;
fn apply(t: *T, bytes: []const u8) !void {
    const p = try std.json.parseFromSlice(std.json.Value, t.gpa, bytes, .{ .allocate = .alloc_always });
    defer p.deinit();
    try t.apply(p.value);
}
test "wire replay" {
    const modes = [_][]const u8{ "opening", "since", "direct" };
    for (0..9) |round| {
        for (0..3) |index| {
            const mode = modes[(round + index) % 3];
            var t: T = .{ .gpa = std.heap.c_allocator };
            defer t.deinit();
            try apply(&t, @embedFile("held"));
            const start = std.Io.Clock.awake.now(std.testing.io);
            if (!std.mem.eql(u8, mode, "direct")) {
                try apply(&t, if (std.mem.eql(u8, mode, "since")) @embedFile("preview") else @embedFile("tail"));
                try std.testing.expectEqualStrings("e9999", t.entries.items[9999].id);
            }
            if (std.mem.eql(u8, mode, "since")) {
                try std.testing.expectError(error.Desync, apply(&t, @embedFile("delta")));
                try std.testing.expectEqual(@as(usize, 10_000), t.entries.items.len);
                try std.testing.expectEqualStrings("e7", t.entries.items[7].id);
                try std.testing.expectEqualStrings("e8", t.entries.items[8].id);
                try std.testing.expectEqualStrings("e9999", t.entries.items[9999].id);
                const held_text = t.entries.items[2].parts.items[0].text.items;
                try std.testing.expectEqual(@as(usize, "reply 2: ".len + 160), held_text.len);
                try std.testing.expect(std.mem.startsWith(u8, held_text, "reply 2: "));
                for (held_text["reply 2: ".len..]) |c| try std.testing.expectEqual(@as(u8, 'x'), c);
            }
            try apply(&t, @embedFile("full"));
            try std.testing.expectEqualStrings("e10000", t.entries.items[9999].id);
            try std.testing.expectEqualStrings("edited", t.entries.items[2].parts.items[0].text.items);
            try std.testing.expectEqualStrings("e8", t.entries.items[7].id);
            std.debug.print("{s} first applicable {} us\n", .{ mode, @as(u64, @intCast(start.durationTo(std.Io.Clock.awake.now(std.testing.io)).toMicroseconds())) });
        }
    }
}
''')
for mode,requests,frames in [('opening',['opening'],['tail','full']),
                             ('since',['since','direct'],['preview','delta','full']),
                             ('direct',['direct'],['full'])]:
    print(mode,'request bytes',[(out/r).stat().st_size for r in requests],
          'response bytes through first applicable reply',[(out/f).stat().st_size for f in frames],flush=True)
replay = run([root/'scripts/heavy-build.sh','zig','test','-O','ReleaseFast','-lc','--dep','client','-Mroot=replay.zig',f'-Mclient={root}/apps/nano/src/transcript.zig','--test-filter','wire replay'], stderr=subprocess.PIPE, text=True, check=False)
print(replay.stderr, end='')
replay.check_returncode()
for mode in ('opening', 'since', 'direct'):
    samples = list(map(int, re.findall(rf'{mode} first applicable (\d+) us', replay.stderr)))
    assert len(samples) == 9, (mode, samples)
    print(mode, 'median client parse/apply (us)', statistics.median(samples))

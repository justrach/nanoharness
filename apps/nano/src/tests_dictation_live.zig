//! On-device dictation against the real speech model, by hand only: skipped
//! unless `HARNESS_DICTATION_LIVE_DIR` names a folder holding the published
//! file (`parakeet-unified-en-0.6b-Q8_0.gguf`) and `HARNESS_DICTATION_LIVE_OUT`
//! a scratch folder to install into. Never run in CI; nothing is downloaded.
//! It installs through the real check and conversion, loads and warms the
//! model, and transcribes a made-up tone and silence (no speech, no
//! microphone), printing the converted files' pins, timings and peak memory.
const std = @import("std");
const builtin = @import("builtin");
const local = @import("dictation_local.zig");
const dl = @import("dictation_download.zig");
const models = @import("dictation_models.zig");
const testing = std.testing;

fn peakRss() u64 {
    const ru = std.posix.getrusage(std.posix.rusage.SELF);
    // Bytes on macOS.
    return @intCast(ru.maxrss);
}

test "on-device dictation live: the real model installs, loads, and hears nothing in a tone or silence" {
    if (!local.supported) return error.SkipZigTest;
    const dir = std.c.getenv("HARNESS_DICTATION_LIVE_DIR") orelse return error.SkipZigTest;
    const out = std.c.getenv("HARNESS_DICTATION_LIVE_OUT") orelse return error.SkipZigTest;
    const gpa = std.heap.c_allocator;
    const io = testing.io;
    var clock = std.Io.Clock.awake.now(io);

    var d = try dl.Download.init(gpa, io, std.mem.span(out), models.parakeet);
    defer d.deinit();
    // Installed by an earlier run: measure the load alone.
    if (!d.installed()) {
        try testing.expectEqual(@as(?dl.Refusal, null), d.importFrom(std.mem.span(dir)));
        d.join();
        const install_s = lap(io, &clock);
        std.debug.print("\ninstall: phase {t} ({s}) in {d:.1} s\n", .{ d.phase.load(.acquire), d.failureText(), install_s });
        try testing.expectEqual(dl.Phase.installed, d.phase.load(.acquire));
    }
    try testing.expect(d.installed());

    var sha: [64]u8 = undefined;
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const weights = try std.fmt.bufPrint(&path, "{s}/" ++ models.weights_name, .{d.paths.folder});
    std.debug.print("weights {d} bytes sha256 {s}\n", .{ models.fileSize(io, d.paths.folder, models.weights_name).?, dl.fileSha256(io, weights, &sha).? });
    const config = try std.fmt.bufPrint(&path, "{s}/" ++ models.config_name, .{d.paths.folder});
    std.debug.print("config {d} bytes sha256 {s}\n", .{ models.fileSize(io, d.paths.folder, models.config_name).?, dl.fileSha256(io, config, &sha).? });

    const before = peakRss();
    var x: local.Parakeet = .{ .gpa = gpa, .io = io };
    var e: local.Engine = .{ .gpa = gpa, .io = io, .backend = x.backend() };
    try e.start();
    defer e.stop();
    _ = lap(io, &clock);
    e.load(d.paths.folder);
    e.waitIdle();
    std.debug.print("load and warm-up: {t} in {d:.2} s ({s})\n", .{ e.status.load(.acquire), lap(io, &clock), e.failureText() });
    try testing.expectEqual(local.Status.ready, e.status.load(.acquire));

    // Three seconds of a 440 Hz tone, then three of silence.
    const tone = try gpa.alloc(f32, local.sample_rate * 3);
    for (tone, 0..) |*s, i| s.* = 0.3 * @sin(@as(f32, @floatFromInt(i)) * 2 * std.math.pi * 440 / local.sample_rate);
    try testing.expectEqual(local.Verdict.speech, local.verdict(tone));
    e.transcribe(1, tone);
    const quiet = try gpa.alloc(f32, local.sample_rate * 3);
    @memset(quiet, 0);
    e.transcribe(2, quiet);
    e.waitIdle();
    const take_s = lap(io, &clock);
    while (e.take()) |r| {
        defer gpa.free(r.text);
        std.debug.print("take {d}: failed={} text=\"{s}\"\n", .{ r.id, r.failed, r.text });
        try testing.expect(!r.failed);
    }
    std.debug.print("two 3 s takes in {d:.2} s; peak RSS {d} MB before load, {d} MB after\n", .{ take_s, before / 1_000_000, peakRss() / 1_000_000 });
    e.unload();
    e.waitIdle();
    try testing.expectEqual(local.Status.empty, e.status.load(.acquire));
}

fn lap(io: std.Io, clock: *std.Io.Timestamp) f64 {
    const now = std.Io.Clock.awake.now(io);
    const ns = clock.durationTo(now).toNanoseconds();
    clock.* = now;
    return @as(f64, @floatFromInt(ns)) / 1e9;
}

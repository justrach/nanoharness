//! On-device dictation: the speech model on a thread of its own (loading
//! takes seconds, a take a moment, and the window waits for neither), the
//! rules that decide where a mic press goes, and what a take must be to be
//! worth transcribing. Apple Silicon Macs only; elsewhere `supported` is
//! false and the existing dictation path is the only one.
//!
//! Engine thread, warm-up and backend after nanowhisper's `engine.zig` and
//! `parakeet.zig` (MIT, Copyright (c) 2026 justrach).
const std = @import("std");
const builtin = @import("builtin");
const asr = @import("parakeet");

/// Whether this build carries the speech engine.
pub const supported = builtin.os.tag == .macos and builtin.cpu.arch == .aarch64;

/// Where a mic press goes.
pub const Route = enum {
    /// Recognized on this Mac.
    local,
    /// On-device dictation is on, its model isn't here yet: Settings.
    setup,
    /// The existing dictation path.
    hosted,
    /// Nowhere: the mic isn't shown.
    none,
};

/// Local only with the switch on and the model installed; with the switch
/// on and no model, setup, never the existing path in its place.
pub fn route(apple_silicon: bool, enabled: bool, installed: bool, cli_probed: bool) Route {
    _ = apple_silicon;
    _ = enabled;
    _ = installed;
    _ = cli_probed;
    return .none;
}

pub const sample_rate = 16000;
/// The longest take: two minutes.
pub const max_take_samples = sample_rate * 120;
/// The shortest worth hearing: 200 ms.
pub const min_take_samples = sample_rate / 5;
/// Below this peak a take is silence (about -50 dBFS).
pub const silence_peak: f32 = 0.003;

pub const Verdict = enum { too_short, silent, speech };

/// Whether a take goes to the model.
pub fn verdict(samples: []const f32) Verdict {
    _ = samples;
    return .speech;
}

/// Whether a take has reached its two minutes.
pub fn takeFull(heard: usize) bool {
    _ = heard;
    return false;
}

/// The model unloads after five minutes unused.
pub const idle_unload_s: f64 = 5 * 60;

/// When a model last used at `last_used` (seconds) unloads.
pub fn unloadAt(last_used: f64) f64 {
    _ = last_used;
    return 0;
}

pub fn unloadDue(last_used: ?f64, now: f64) bool {
    _ = last_used;
    _ = now;
    return false;
}

/// What computes: nanoattention's Parakeet, or a canned answer in tests.
pub const Backend = struct {
    ctx: *anyopaque,
    /// Reads the model in `dir` and warms it, replacing the one loaded.
    load: *const fn (ctx: *anyopaque, dir: []const u8) anyerror!void,
    /// The words in `samples` (16 kHz, one channel), allocated with `gpa`.
    transcribe: *const fn (ctx: *anyopaque, gpa: std.mem.Allocator, samples: []const f32) anyerror![]u8,
    /// Frees the model, on the engine's thread as `load` is.
    unload: *const fn (ctx: *anyopaque) void,
};

pub const Status = enum(u8) { empty, loading, ready, failed };

/// Called from the engine's thread after each job.
pub const Notify = struct {
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque) void,
};

pub const Result = struct {
    id: u64,
    /// The model's words; the taker frees them with the engine's `gpa`.
    text: []u8,
    failed: bool = false,
};

pub const Engine = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    backend: Backend,
    notify: ?Notify = null,
    status: std.atomic.Value(Status) = .init(.empty),
    /// The last failed load's error name.
    failure: [64]u8 = undefined,
    failure_len: std.atomic.Value(usize) = .init(0),

    /// Starts the thread (16 MB of stack). The engine must not move afterwards.
    pub fn start(e: *Engine) !void {
        _ = e;
        return error.Unimplemented;
    }

    /// Finishes the job in hand, drops the rest, frees the model.
    pub fn stop(e: *Engine) void {
        _ = e;
    }

    /// Loads (and warms) the model in `dir` after the work in hand.
    pub fn load(e: *Engine, dir: []const u8) void {
        _ = e;
        _ = dir;
    }

    /// Frees the model after the work in hand.
    pub fn unload(e: *Engine) void {
        _ = e;
    }

    /// Queues a take; `samples` becomes the engine's (its `gpa`).
    pub fn transcribe(e: *Engine, id: u64, samples: []f32) void {
        e.gpa.free(samples);
        _ = id;
    }

    /// The next finished take, if one waits.
    pub fn take(e: *Engine) ?Result {
        _ = e;
        return null;
    }

    /// Blocks until no job is queued or running (tests and shutdown).
    pub fn waitIdle(e: *Engine) void {
        _ = e;
    }

    pub fn failureText(e: *const Engine) []const u8 {
        return e.failure[0..e.failure_len.load(.acquire)];
    }
};

/// The engine's real backend: Parakeet in nanoattention's Metal kernels.
pub const Parakeet = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    model: ?*asr.Model = null,

    pub fn backend(x: *Parakeet) Backend {
        return .{ .ctx = x, .load = load, .transcribe = transcribe, .unload = unload };
    }

    fn load(ctx: *anyopaque, dir: []const u8) anyerror!void {
        _ = ctx;
        _ = dir;
        return error.Unimplemented;
    }

    fn transcribe(ctx: *anyopaque, gpa: std.mem.Allocator, samples: []const f32) anyerror![]u8 {
        _ = ctx;
        _ = gpa;
        _ = samples;
        return error.Unimplemented;
    }

    fn unload(ctx: *anyopaque) void {
        _ = ctx;
    }
};

/// Where takes come from: the Mac's microphone, or made-up samples in tests.
pub const Capture = struct {
    ctx: *anyopaque,
    /// Opens the microphone and starts a take.
    start: *const fn (ctx: *anyopaque) anyerror!void,
    /// Ends the take; what was heard, allocated with `gpa` (empty for none).
    stop: *const fn (ctx: *anyopaque, gpa: std.mem.Allocator) []f32,
    /// Samples heard so far in this take.
    heard: *const fn (ctx: *anyopaque) usize,
    /// The last buffer's loudness, 0 to 1.
    level: *const fn (ctx: *anyopaque) f32,
};

pub const Permission = enum { unknown, denied, granted };

/// The microphone permission: macOS's, or a test's.
pub const Mic = struct {
    ctx: *anyopaque,
    status: *const fn (ctx: *anyopaque) Permission,
    /// Shows the system's question; `answered` runs on the main thread.
    ask: *const fn (ctx: *anyopaque, answered: Answer) void,
};

pub const Answer = struct {
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque, granted: bool) void,
};

// Tests.

const testing = std.testing;

test "on-device dictation: route sends a press on this Mac only with the switch on and the model here" {
    // Every combination, Apple Silicon first.
    const Case = struct { as: bool, on: bool, inst: bool, cli: bool, want: Route };
    const cases = [_]Case{
        .{ .as = true, .on = true, .inst = true, .cli = true, .want = .local },
        .{ .as = true, .on = true, .inst = true, .cli = false, .want = .local },
        // On without the model: setup, even where the existing path could run.
        .{ .as = true, .on = true, .inst = false, .cli = true, .want = .setup },
        .{ .as = true, .on = true, .inst = false, .cli = false, .want = .setup },
        // Off: the existing path where it was found, else nothing.
        .{ .as = true, .on = false, .inst = true, .cli = true, .want = .hosted },
        .{ .as = true, .on = false, .inst = true, .cli = false, .want = .none },
        .{ .as = true, .on = false, .inst = false, .cli = true, .want = .hosted },
        .{ .as = true, .on = false, .inst = false, .cli = false, .want = .none },
        // Intel Macs, Windows, Linux: the existing path only, whatever is set.
        .{ .as = false, .on = true, .inst = true, .cli = true, .want = .hosted },
        .{ .as = false, .on = true, .inst = true, .cli = false, .want = .none },
        .{ .as = false, .on = true, .inst = false, .cli = true, .want = .hosted },
        .{ .as = false, .on = true, .inst = false, .cli = false, .want = .none },
        .{ .as = false, .on = false, .inst = true, .cli = true, .want = .hosted },
        .{ .as = false, .on = false, .inst = true, .cli = false, .want = .none },
        .{ .as = false, .on = false, .inst = false, .cli = true, .want = .hosted },
        .{ .as = false, .on = false, .inst = false, .cli = false, .want = .none },
    };
    for (cases) |c| {
        const got = route(c.as, c.on, c.inst, c.cli);
        if (got != c.want) {
            std.debug.print("route({}, {}, {}, {}) = {t}, want {t}\n", .{ c.as, c.on, c.inst, c.cli, got, c.want });
            return error.WrongRoute;
        }
    }
}

test "on-device dictation: a take under 200 ms or silent goes nowhere" {
    const gpa = testing.allocator;
    const loud = try gpa.alloc(f32, min_take_samples);
    defer gpa.free(loud);
    for (loud, 0..) |*s, i| s.* = if (i % 2 == 0) 0.4 else -0.4;
    try testing.expectEqual(Verdict.speech, verdict(loud));
    // One sample short of 200 ms, however loud.
    try testing.expectEqual(Verdict.too_short, verdict(loud[0 .. min_take_samples - 1]));
    try testing.expectEqual(Verdict.too_short, verdict(&.{}));
    // Long enough, and quiet throughout: the room's hiss.
    const quiet = try gpa.alloc(f32, sample_rate * 2);
    defer gpa.free(quiet);
    for (quiet, 0..) |*s, i| s.* = if (i % 2 == 0) 0.002 else -0.002;
    try testing.expectEqual(Verdict.silent, verdict(quiet));
    @memset(quiet, 0);
    try testing.expectEqual(Verdict.silent, verdict(quiet));
    // One word in it is speech.
    quiet[sample_rate] = -0.2;
    try testing.expectEqual(Verdict.speech, verdict(quiet));
    // At the threshold is still silence; just above is not.
    @memset(quiet, 0);
    quiet[10] = silence_peak;
    try testing.expectEqual(Verdict.silent, verdict(quiet));
    quiet[10] = silence_peak * 1.01;
    try testing.expectEqual(Verdict.speech, verdict(quiet));
}

test "on-device dictation: a take stops at two minutes" {
    try testing.expect(!takeFull(0));
    try testing.expect(!takeFull(max_take_samples - 1));
    try testing.expect(takeFull(max_take_samples));
    try testing.expect(takeFull(max_take_samples + 1));
    try testing.expectEqual(@as(usize, 1_920_000), max_take_samples);
}

test "on-device dictation: the model unloads five minutes after its last use" {
    try testing.expectEqual(@as(f64, 310), unloadAt(10));
    try testing.expect(!unloadDue(null, 1e9));
    try testing.expect(!unloadDue(10, 10));
    try testing.expect(!unloadDue(10, 309.999));
    try testing.expect(unloadDue(10, 310));
    try testing.expect(unloadDue(10, 1000));
}

/// A model that answers with what it was asked, counting its calls.
pub const Echo = struct {
    loads: u32 = 0,
    unloads: u32 = 0,
    takes: u32 = 0,
    warmed: bool = false,
    loaded: bool = false,
    fail_load: bool = false,
    /// What every take returns; "" says nothing was heard.
    answer: []const u8 = "synthetic words",

    pub fn backend(x: *Echo) Backend {
        return .{ .ctx = x, .load = load, .transcribe = transcribe, .unload = unload };
    }

    fn load(ctx: *anyopaque, dir: []const u8) anyerror!void {
        const x: *Echo = @ptrCast(@alignCast(ctx));
        x.loads += 1;
        if (x.fail_load or std.mem.endsWith(u8, dir, ".missing")) return error.SyntheticLoadFailure;
        x.loaded = true;
        x.warmed = true;
    }

    fn transcribe(ctx: *anyopaque, gpa: std.mem.Allocator, samples: []const f32) anyerror![]u8 {
        const x: *Echo = @ptrCast(@alignCast(ctx));
        if (!x.loaded) return error.NoModel;
        x.takes += 1;
        _ = samples;
        return gpa.dupe(u8, x.answer);
    }

    fn unload(ctx: *anyopaque) void {
        const x: *Echo = @ptrCast(@alignCast(ctx));
        if (x.loaded) x.unloads += 1;
        x.loaded = false;
    }
};

test "on-device dictation: the engine loads, warms, answers by number, and unloads on its thread" {
    const gpa = testing.allocator;
    var echo: Echo = .{};
    var e: Engine = .{ .gpa = gpa, .io = testing.io, .backend = echo.backend() };
    try e.start();
    defer e.stop();
    try testing.expectEqual(Status.empty, e.status.load(.acquire));

    // A take before any model fails and says so.
    e.transcribe(1, try gpa.alloc(f32, 10));
    e.waitIdle();
    const none = e.take() orelse return error.NoResult;
    try testing.expect(none.failed);
    try testing.expectEqual(@as(u64, 1), none.id);

    e.load("/synthetic/model");
    try testing.expectEqual(Status.loading, e.status.load(.acquire));
    e.transcribe(2, try gpa.alloc(f32, 320));
    e.waitIdle();
    try testing.expectEqual(Status.ready, e.status.load(.acquire));
    try testing.expect(echo.warmed);
    const got = e.take() orelse return error.NoResult;
    defer gpa.free(got.text);
    try testing.expectEqual(@as(u64, 2), got.id);
    try testing.expectEqualStrings("synthetic words", got.text);
    try testing.expect(!got.failed);
    try testing.expect(e.take() == null);

    e.unload();
    e.waitIdle();
    try testing.expectEqual(Status.empty, e.status.load(.acquire));
    try testing.expectEqual(@as(u32, 1), echo.unloads);

    e.load("/synthetic/gone.missing");
    e.waitIdle();
    try testing.expectEqual(Status.failed, e.status.load(.acquire));
    try testing.expectEqualStrings("SyntheticLoadFailure", e.failureText());
}

test "on-device dictation: the real backend refuses a folder with no model" {
    var x: Parakeet = .{ .gpa = testing.allocator, .io = testing.io };
    const b = x.backend();
    try testing.expectError(if (supported) error.MissingConfig else error.Unsupported, b.load(b.ctx, "/nonexistent/synthetic-model"));
    try testing.expect(x.model == null);
}

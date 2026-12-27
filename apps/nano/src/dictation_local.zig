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
const cohere_asr = @import("cohere");
const models = @import("dictation_models.zig");

/// Whether this build carries the speech engine.
pub const supported = builtin.os.tag == .macos and builtin.cpu.arch == .aarch64;

/// Which speech engine handles composer dictation.
pub const Provider = enum {
    parakeet,
    cohere,
    cohere_2b,
    codex,

    pub fn key(p: Provider) []const u8 {
        return switch (p) {
            .parakeet => "parakeet",
            .cohere => "cohere",
            .cohere_2b => "cohere-2b",
            .codex => "codex",
        };
    }

    pub fn fromKey(raw: ?[]const u8) ?Provider {
        const s = raw orelse return null;
        if (std.mem.eql(u8, s, "parakeet")) return .parakeet;
        if (std.mem.eql(u8, s, "cohere")) return .cohere;
        if (std.mem.eql(u8, s, "cohere-2b")) return .cohere_2b;
        if (std.mem.eql(u8, s, "codex")) return .codex;
        return null;
    }

    pub fn fromModelId(id: []const u8) ?Provider {
        if (std.mem.eql(u8, id, models.parakeet.id)) return .parakeet;
        if (std.mem.eql(u8, id, models.cohere.id)) return .cohere;
        if (std.mem.eql(u8, id, models.cohere_2b.id)) return .cohere_2b;
        return null;
    }

    pub fn isLocal(p: Provider) bool {
        return p == .parakeet or p == .cohere or p == .cohere_2b;
    }

    pub fn model(p: Provider) ?models.Model {
        return switch (p) {
            .parakeet => models.parakeet,
            .cohere => models.cohere,
            .cohere_2b => models.cohere_2b,
            .codex => null,
        };
    }

    pub fn label(p: Provider) []const u8 {
        return switch (p) {
            .parakeet => "Parakeet (On-device)",
            .cohere => "Cohere Transcribe",
            .cohere_2b => "Cohere 2.0 (2B)",
            .codex => "Codex voice",
        };
    }

    pub fn downloadLabel(p: Provider) []const u8 {
        return switch (p) {
            .cohere => "Download (472 MB)",
            .cohere_2b => "Download (2.4 GB)",
            .parakeet => "Download (731 MB)",
            .codex => "Download",
        };
    }
};

/// Resolves the effective dictation provider for this host.
pub fn resolveProvider(apple_silicon: bool, saved: ?[]const u8, legacy_local_dictation: bool) Provider {
    _ = legacy_local_dictation;
    if (!apple_silicon) return .codex;
    if (Provider.fromKey(saved)) |p| {
        return p;
    }
    return .cohere;
}

/// Where a mic press goes.
pub const Route = enum {
    /// Recognized on this Mac.
    local,
    /// The selected speech model is downloading or installing.
    downloading,
    /// The selected speech model needs a download.
    setup,
    /// The existing dictation path (Codex voice).
    hosted,
    /// Nowhere: the mic isn't shown.
    none,
};

/// Resolves where a mic press goes from platform, selected provider,
/// model install/download state, and Codex CLI availability.
pub fn route(apple_silicon: bool, provider: Provider, installed: bool, downloading: bool, cli_probed: bool) Route {
    if (apple_silicon and provider.isLocal()) {
        if (installed) return .local;
        if (downloading) return .downloading;
        return .setup;
    }
    return if (cli_probed) .hosted else .none;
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
    if (samples.len < min_take_samples) return .too_short;
    for (samples) |s| if (@abs(s) > silence_peak) return .speech;
    return .silent;
}

/// Whether a take has reached its two minutes.
pub fn takeFull(heard: usize) bool {
    return heard >= max_take_samples;
}

/// The model unloads after five minutes unused.
pub const idle_unload_s: f64 = 5 * 60;

/// When a model last used at `last_used` (seconds) unloads.
pub fn unloadAt(last_used: f64) f64 {
    return last_used + idle_unload_s;
}

pub fn unloadDue(last_used: ?f64, now: f64) bool {
    const used = last_used orelse return false;
    return now >= unloadAt(used);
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
    mu: std.Io.Mutex = .init,
    /// Work arrived, or quit.
    cv: std.Io.Condition = .init,
    /// The queue ran dry.
    idle_cv: std.Io.Condition = .init,
    jobs: std.ArrayList(Job) = .empty,
    results: std.ArrayList(Result) = .empty,
    /// A job is out of the queue and running.
    busy: bool = false,
    /// Queued + in-flight transcription takes (so live partial previews yield to real takes).
    pending: std.atomic.Value(usize) = .init(0),
    quit: bool = false,
    thread: ?std.Thread = null,

    const Job = union(enum) {
        load: []u8,
        take: struct { id: u64, samples: []f32 },
        unload,
    };

    /// Starts the thread (16 MB of stack). The engine must not move afterwards.
    pub fn start(e: *Engine) !void {
        e.thread = try std.Thread.spawn(.{ .stack_size = 16 << 20 }, run, .{e});
    }

    /// Finishes the job in hand, drops the rest, frees the model.
    pub fn stop(e: *Engine) void {
        const t = e.thread orelse return;
        e.mu.lockUncancelable(e.io);
        e.quit = true;
        e.cv.signal(e.io);
        e.mu.unlock(e.io);
        t.join();
        e.thread = null;
        for (e.jobs.items) |j| e.drop(j);
        e.jobs.deinit(e.gpa);
        e.pending.store(0, .release);
        for (e.results.items) |r| e.gpa.free(r.text);
        e.results.deinit(e.gpa);
    }

    /// Loads (and warms) the model in `dir` after the work in hand.
    pub fn load(e: *Engine, dir: []const u8) void {
        const copy = e.gpa.dupe(u8, dir) catch return e.fail("OutOfMemory");
        e.status.store(.loading, .release);
        e.push(.{ .load = copy });
    }

    /// Frees the model after the work in hand.
    pub fn unload(e: *Engine) void {
        e.push(.unload);
    }

    /// Queues a take; `samples` becomes the engine's (its `gpa`).
    pub fn transcribe(e: *Engine, id: u64, samples: []f32) void {
        e.push(.{ .take = .{ .id = id, .samples = samples } });
    }

    /// The next finished take, if one waits.
    pub fn take(e: *Engine) ?Result {
        e.mu.lockUncancelable(e.io);
        defer e.mu.unlock(e.io);
        if (e.results.items.len == 0) return null;
        return e.results.orderedRemove(0);
    }

    /// Blocks until no job is queued or running (tests and shutdown).
    pub fn waitIdle(e: *Engine) void {
        if (e.thread == null) return;
        e.mu.lockUncancelable(e.io);
        defer e.mu.unlock(e.io);
        while (e.jobs.items.len > 0 or e.busy) e.idle_cv.waitUncancelable(e.io, &e.mu);
    }

    pub fn failureText(e: *const Engine) []const u8 {
        return e.failure[0..e.failure_len.load(.acquire)];
    }

    fn fail(e: *Engine, name: []const u8) void {
        const n = @min(name.len, e.failure.len);
        @memcpy(e.failure[0..n], name[0..n]);
        e.failure_len.store(n, .release);
        e.status.store(.failed, .release);
    }

    fn push(e: *Engine, job: Job) void {
        e.mu.lockUncancelable(e.io);
        defer e.mu.unlock(e.io);
        e.jobs.append(e.gpa, job) catch return e.drop(job);
        if (job == .take) _ = e.pending.fetchAdd(1, .release);
        e.cv.signal(e.io);
    }

    fn drop(e: *Engine, job: Job) void {
        switch (job) {
            .load => |p| e.gpa.free(p),
            .take => |t| e.gpa.free(t.samples),
            .unload => {},
        }
    }

    fn run(e: *Engine) void {
        while (true) {
            e.mu.lockUncancelable(e.io);
            while (e.jobs.items.len == 0 and !e.quit) e.cv.waitUncancelable(e.io, &e.mu);
            if (e.quit) {
                e.mu.unlock(e.io);
                // A model's GPU objects stay with the thread that made them.
                return e.backend.unload(e.backend.ctx);
            }
            const job = e.jobs.orderedRemove(0);
            e.busy = true;
            e.mu.unlock(e.io);
            e.work(job);
            e.drop(job);
            e.mu.lockUncancelable(e.io);
            e.busy = false;
            if (e.jobs.items.len == 0) e.idle_cv.broadcast(e.io);
            e.mu.unlock(e.io);
            if (e.notify) |n| n.func(n.ctx);
        }
    }

    fn work(e: *Engine, job: Job) void {
        switch (job) {
            .load => |dir| {
                if (e.backend.load(e.backend.ctx, dir)) |_| {
                    e.failure_len.store(0, .release);
                    e.status.store(.ready, .release);
                } else |err| e.fail(@errorName(err));
            },
            .unload => {
                e.backend.unload(e.backend.ctx);
                e.status.store(.empty, .release);
            },
            .take => |t| {
                defer _ = e.pending.fetchSub(1, .release);
                var result: Result = .{ .id = t.id, .text = &.{} };
                if (e.backend.transcribe(e.backend.ctx, e.gpa, t.samples)) |text| {
                    result.text = text;
                } else |_| result.failed = true;
                e.mu.lockUncancelable(e.io);
                defer e.mu.unlock(e.io);
                e.results.append(e.gpa, result) catch e.gpa.free(result.text);
            },
        }
    }
};

pub const LoadedModel = union(enum) {
    parakeet: *asr.Model,
    cohere: *cohere_asr.Model,
};

fn isCohereCheckpoint(gpa: std.mem.Allocator, io: std.Io, dir: []const u8) !bool {
    const config_path = try std.fs.path.join(gpa, &.{ dir, models.config_name });
    defer gpa.free(config_path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, config_path, gpa, .limited(2 * 1024 * 1024)) catch
        return error.MissingConfig;
    defer gpa.free(bytes);
    return std.mem.indexOf(u8, bytes, "cohere_asr_v2") != null;
}

/// The engine's real backend: Parakeet and Cohere Transcribe 2.0 Nano / 2B in nanoattention's Metal kernels.
pub const Parakeet = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    model: ?LoadedModel = null,

    pub fn backend(x: *Parakeet) Backend {
        return .{ .ctx = x, .load = load, .transcribe = transcribe, .unload = unload };
    }

    fn load(ctx: *anyopaque, dir: []const u8) anyerror!void {
        const x: *Parakeet = @ptrCast(@alignCast(ctx));
        unload(ctx);
        // Without the speech engine there is nothing to load, whatever the folder holds.
        if (!supported) return error.Unsupported;
        if (try isCohereCheckpoint(x.gpa, x.io, dir)) {
            x.model = .{ .cohere = try cohere_asr.Model.load(x.gpa, dir) };
        } else {
            x.model = .{ .parakeet = try asr.Model.load(x.gpa, x.io, dir) };
        }
        // A second and a half of silence through it: Metal builds each
        // kernel on its first use, and the first take should not wait.
        const quiet = try x.gpa.alloc(f32, warm_up_samples);
        defer x.gpa.free(quiet);
        @memset(quiet, 0);
        if (transcribe(ctx, x.gpa, quiet)) |warm| x.gpa.free(warm) else |_| {}
    }

    fn transcribe(ctx: *anyopaque, gpa: std.mem.Allocator, samples: []const f32) anyerror![]u8 {
        const x: *Parakeet = @ptrCast(@alignCast(ctx));
        const loaded = x.model orelse return error.NoModel;
        return switch (loaded) {
            .parakeet => |m| blk: {
                const result = try m.transcribe(gpa, samples, .{});
                gpa.free(result.tokens);
                break :blk result.text;
            },
            .cohere => |m| blk: {
                const result = try m.transcribe(gpa, samples, .{});
                gpa.free(result.tokens);
                break :blk result.text;
            },
        };
    }

    fn unload(ctx: *anyopaque) void {
        const x: *Parakeet = @ptrCast(@alignCast(ctx));
        if (x.model) |loaded| switch (loaded) {
            .parakeet => |m| m.deinit(),
            .cohere => |m| m.deinit(),
        };
        x.model = null;
    }
};

/// The warm-up's silence: a second and a half.
pub const warm_up_samples = sample_rate * 3 / 2;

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

test "on-device dictation: route sends a press on this Mac by provider, install and download state" {
    const Case = struct { as: bool, p: Provider, inst: bool, dl: bool, cli: bool, want: Route };
    const cases = [_]Case{
        .{ .as = true, .p = .parakeet, .inst = true, .dl = false, .cli = true, .want = .local },
        .{ .as = true, .p = .parakeet, .inst = true, .dl = false, .cli = false, .want = .local },
        .{ .as = true, .p = .parakeet, .inst = true, .dl = true, .cli = true, .want = .local },
        .{ .as = true, .p = .parakeet, .inst = false, .dl = true, .cli = true, .want = .downloading },
        .{ .as = true, .p = .parakeet, .inst = false, .dl = true, .cli = false, .want = .downloading },
        // Parakeet without the model: setup, never the existing Codex path.
        .{ .as = true, .p = .parakeet, .inst = false, .dl = false, .cli = true, .want = .setup },
        .{ .as = true, .p = .parakeet, .inst = false, .dl = false, .cli = false, .want = .setup },
        // Codex selected: hosted where CLI probed, else none.
        .{ .as = true, .p = .codex, .inst = true, .dl = false, .cli = true, .want = .hosted },
        .{ .as = true, .p = .codex, .inst = true, .dl = true, .cli = false, .want = .none },
        // Off Apple Silicon: hosted where CLI probed, else none, regardless of provider.
        .{ .as = false, .p = .parakeet, .inst = true, .dl = false, .cli = true, .want = .hosted },
        .{ .as = false, .p = .parakeet, .inst = false, .dl = true, .cli = false, .want = .none },
        .{ .as = false, .p = .codex, .inst = false, .dl = false, .cli = true, .want = .hosted },
        .{ .as = false, .p = .codex, .inst = false, .dl = false, .cli = false, .want = .none },
    };
    for (cases) |c| {
        const got = route(c.as, c.p, c.inst, c.dl, c.cli);
        if (got != c.want) {
            std.debug.print("route({}, {t}, {}, {}, {}) = {t}, want {t}\n", .{ c.as, c.p, c.inst, c.dl, c.cli, got, c.want });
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

test "on-device dictation: a queued load reads loading until the engine's thread has done it" {
    const gpa = testing.allocator;
    var echo: Echo = .{};
    var e: Engine = .{ .gpa = gpa, .io = testing.io, .backend = echo.backend() };
    // Queued before the thread exists: nothing can have run it yet.
    e.load("/synthetic/model");
    try testing.expectEqual(Status.loading, e.status.load(.acquire));
    try testing.expectEqual(@as(u32, 0), echo.loads);
    try e.start();
    defer e.stop();
    e.waitIdle();
    try testing.expectEqual(Status.ready, e.status.load(.acquire));
    try testing.expectEqual(@as(u32, 1), echo.loads);
}

test "on-device dictation: finished takes come back in the order they were queued" {
    const gpa = testing.allocator;
    var echo: Echo = .{};
    var e: Engine = .{ .gpa = gpa, .io = testing.io, .backend = echo.backend() };
    // Queued before the thread starts, so both finish before either is taken.
    e.load("/synthetic/model");
    e.transcribe(7, try gpa.alloc(f32, 10));
    e.transcribe(8, try gpa.alloc(f32, 10));
    try e.start();
    defer e.stop();
    e.waitIdle();
    const first = e.take() orelse return error.NoResult;
    gpa.free(first.text);
    const second = e.take() orelse return error.NoResult;
    gpa.free(second.text);
    try testing.expectEqual(@as(u64, 7), first.id);
    try testing.expectEqual(@as(u64, 8), second.id);
}

test "on-device dictation: a load that works clears the last load's failure" {
    const gpa = testing.allocator;
    var echo: Echo = .{ .fail_load = true };
    var e: Engine = .{ .gpa = gpa, .io = testing.io, .backend = echo.backend() };
    try e.start();
    defer e.stop();
    e.load("/synthetic/model");
    e.waitIdle();
    try testing.expectEqual(Status.failed, e.status.load(.acquire));
    try testing.expectEqualStrings("SyntheticLoadFailure", e.failureText());
    echo.fail_load = false;
    e.load("/synthetic/model");
    e.waitIdle();
    try testing.expectEqual(Status.ready, e.status.load(.acquire));
    try testing.expectEqualStrings("", e.failureText());
}

/// A load that holds until the test says it's back, or 2 s.
const HeldLoad = struct {
    entered: std.atomic.Value(bool) = .init(false),
    back: std.Io.Event = .unset,

    fn backend(x: *HeldLoad) Backend {
        return .{ .ctx = x, .load = load, .transcribe = transcribe, .unload = unload };
    }

    fn load(ctx: *anyopaque, _: []const u8) anyerror!void {
        const x: *HeldLoad = @ptrCast(@alignCast(ctx));
        x.entered.store(true, .release);
        // A waitIdle that waits for this job never lets the test say it's
        // back first; the bound keeps that case from hanging.
        x.back.waitTimeout(testing.io, .{ .duration = .{ .raw = .fromMilliseconds(2000), .clock = .awake } }) catch {};
    }

    fn transcribe(_: *anyopaque, gpa: std.mem.Allocator, _: []const f32) anyerror![]u8 {
        return gpa.dupe(u8, "");
    }

    fn unload(_: *anyopaque) void {}
};

test "on-device dictation: waiting for the engine waits for the job in hand, not just the queue" {
    var held: HeldLoad = .{};
    var e: Engine = .{ .gpa = testing.allocator, .io = testing.io, .backend = held.backend() };
    try e.start();
    defer e.stop();
    e.load("/synthetic/model");
    var spins: usize = 0;
    while (!held.entered.load(.acquire) and spins < 50_000_000) : (spins += 1) std.Thread.yield() catch {};
    try testing.expect(held.entered.load(.acquire));
    // The queue is empty; the load is out of it and running.
    e.waitIdle();
    const status = e.status.load(.acquire);
    held.back.set(testing.io);
    try testing.expectEqual(Status.ready, status);
}

test "on-device dictation: the real backend refuses a folder with no model" {
    var x: Parakeet = .{ .gpa = testing.allocator, .io = testing.io };
    const b = x.backend();
    try testing.expectError(if (supported) error.MissingConfig else error.Unsupported, b.load(b.ctx, "/nonexistent/synthetic-model"));
    try testing.expect(x.model == null);
}

//! The composer's dictation, as the GPUI app's (`toggle_dictation`,
//! `on_dictation_event`, composer.rs): the mic shows where the device's
//! Codex voice was found at launch; clicked it starts, clicked while
//! listening it finishes (keeping the last words), clicked while starting
//! or finishing it cancels. Words go in at the caret as they're finished.
const std = @import("std");
const Message = @import("app_workers.zig").Message;
const dictation = @import("dictation.zig");
const App = @import("app.zig").App;

pub const State = struct {
    running: ?*dictation.Running = null,
    listening: bool = false,
    finishing: bool = false,
    level: f32 = 0,
    /// The utterance being heard, before it's final.
    partial: std.ArrayList(u8) = .empty,
    /// Where it runs, once the launch's look found it (`probed` then 1).
    runtime: dictation.Runtime = .{ .codex = "", .helper = "" },
    probed: std.atomic.Value(u8) = .init(0),
    /// On-device dictation (Apple Silicon Macs).
    local: Local = .{},

    pub fn stopRunning(s: *State) void {
        if (s.running) |r| {
            r.cancel();
            r.destroy();
            s.running = null;
        }
    }

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.stopRunning();
        if (s.local.root) |r| gpa.free(r);
        s.partial.deinit(gpa);
        if (s.probed.load(.acquire) == 1) {
            gpa.free(s.runtime.codex);
            gpa.free(s.runtime.helper);
        }
    }
};

/// At launch, off the main thread: whether this device can dictate
/// (`probe_dictation`).
pub fn probe(a: *App) void {
    const env = a.env orelse return;
    const job = a.gpa.create(Probe) catch return;
    job.* = .{ .app = a };
    a.workers.start(a.io, Probe.work, .{ job, env }) catch {
        a.gpa.destroy(job);
        return;
    };
}

/// The same look, now: for scenes drawn offscreen, as the GPUI renderer's
/// composer probes before it draws.
pub fn probeNow(a: *App) void {
    const env = a.env orelse return;
    a.offscreen = true;
    adoptProbe(a, detect(a.gpa, a.io, env));
}

fn detect(gpa: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) ?dictation.Runtime {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const found = dictation.detect(arena.allocator(), io, env) catch return null;
    const codex = gpa.dupe(u8, found.codex) catch return null;
    const helper = gpa.dupe(u8, found.helper) catch {
        gpa.free(codex);
        return null;
    };
    return .{ .codex = codex, .helper = helper };
}

fn adoptProbe(a: *App, runtime: ?dictation.Runtime) void {
    const s = &a.dictation;
    if (s.probed.load(.acquire) == 1) {
        a.gpa.free(s.runtime.codex);
        a.gpa.free(s.runtime.helper);
    }
    s.runtime = runtime orelse .{ .codex = "", .helper = "" };
    s.probed.store(if (runtime != null) 1 else 2, .release);
}

const Probe = struct {
    app: *App,
    runtime: ?dictation.Runtime = null,
    message: Message = .{ .finish = finish },

    fn work(job: *Probe, env: *const std.process.Environ.Map) void {
        const a = job.app;
        job.runtime = detect(a.gpa, a.io, env);
        a.workers.post(&job.message);
    }

    fn finish(message: *Message, apply_result: bool) void {
        const job: *Probe = @fieldParentPtr("message", message);
        const a = job.app;
        defer a.gpa.destroy(job);
        if (apply_result) {
            adoptProbe(a, job.runtime);
            a.redraw();
        } else if (job.runtime) |runtime| {
            a.gpa.free(runtime.codex);
            a.gpa.free(runtime.helper);
        }
    }
};

/// The mic shows where dictation can run, and while a session is live.
pub fn shown(a: *const App) bool {
    return a.dictation.running != null or a.dictation.probed.load(.acquire) == 1;
}

/// The mic clicked.
pub fn toggle(a: *App) void {
    const s = &a.dictation;
    if (s.running) |r| {
        if (s.listening and !s.finishing) {
            r.finish();
            s.finishing = true;
        } else r.cancel();
        return a.redraw();
    }
    if (s.probed.load(.acquire) != 1) return a.setNotice(dictation.unavailableMessage(error.Unavailable));
    const env = a.env orelse return;
    s.listening = false;
    s.finishing = false;
    s.level = 0;
    s.partial.clearRetainingCapacity();
    s.running = dictation.Running.start(a.gpa, a.io, env, s.runtime, .{ .ctx = a, .func = sink }) catch
        return a.setNotice("Codex could not start.");
    a.redraw();
}

/// From the session's thread: a copy of the event, to the main thread.
const Delivery = struct {
    a: *App,
    event: std.meta.Tag(dictation.Event),
    level: f32 = 0,
    text: []u8 = &.{},
    message: Message = .{ .finish = deliver },
};

fn sink(ctx: *anyopaque, e: dictation.Event) void {
    const a: *App = @ptrCast(@alignCast(ctx));
    const d = std.heap.page_allocator.create(Delivery) catch return;
    d.* = .{ .a = a, .event = e };
    switch (e) {
        .level => |l| d.level = l,
        .partial, .segment, .failed => |t| d.text = std.heap.page_allocator.dupe(u8, t) catch &.{},
        else => {},
    }
    a.workers.post(&d.message);
}

fn deliver(message: *Message, apply_result: bool) void {
    const d: *Delivery = @fieldParentPtr("message", message);
    defer {
        std.heap.page_allocator.free(d.text);
        std.heap.page_allocator.destroy(d);
    }
    if (apply_result) apply(d.a, d.event, d.level, d.text);
}

/// An event on the main thread (`on_dictation_event`).
pub fn apply(a: *App, event: std.meta.Tag(dictation.Event), level: f32, text: []const u8) void {
    const s = &a.dictation;
    switch (event) {
        .listening => s.listening = true,
        .level => s.level = level,
        .partial => {
            s.partial.clearRetainingCapacity();
            s.partial.appendSlice(a.gpa, text) catch {};
        },
        .segment => {
            s.partial.clearRetainingCapacity();
            insert(a, text);
        },
        // The device's voice failed, not a send.
        .failed => a.setNotice(text),
        .ended => {
            if (s.running) |r| r.destroy();
            s.running = null;
            s.listening = false;
            s.finishing = false;
            s.level = 0;
            s.partial.clearRetainingCapacity();
        },
    }
    a.redraw();
}

/// Dictated words at the composer's caret, spaced from the text around
/// them (`insert_dictation`).
pub fn insert(a: *App, words: []const u8) void {
    var buf: [4096]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buf);
    const text = a.composer.text();
    const at = @min(a.view.composer_caret, text.len);
    const add = dictation.spaced(fba.allocator(), text, at, words) catch return;
    if (add.len == 0) return;
    const n = a.composer.replace(at, at, add);
    a.composer.want_caret = at + n;
    a.view.composer_caret = at + n;
}

// On-device dictation.

const local = @import("dictation_local.zig");
const dl = @import("dictation_download.zig");
const models = @import("dictation_models.zig");

pub const Session = enum { off, listening, transcribing };
pub const ModelState = enum { unloaded, loading, ready, failed };

pub const Local = struct {
    /// `{data_dir}/models/dictation`, once known (owned).
    root: ?[]u8 = null,
    model: models.Model = models.parakeet,
    /// The model's folder is whole and verified (as of the last look).
    installed: bool = false,
    /// The download's phase and size, as the main thread last saw them.
    phase: dl.Phase = .idle,
    part_bytes: u64 = 0,
    session: Session = .off,
    model_state: ModelState = .unloaded,
    /// "Didn't catch anything." shows until then.
    nothing_until: ?f64 = null,
    /// When the model was last used, for the idle unload.
    last_used: ?f64 = null,
    take_id: u64 = 0,
    engine: ?*local.Engine = null,
    download: ?*dl.Download = null,
    /// What computes, captures and asks for the microphone; null: the Mac's own.
    backend: ?local.Backend = null,
    capture: ?local.Capture = null,
    mic: ?local.Mic = null,
    /// Tests: adjusts each new download (its address, converter, disk).
    prepare: ?*const fn (*dl.Download) void = null,
};

pub fn routeFor(a: *const App) local.Route {
    _ = a;
    return .none;
}

/// The composer's caption for on-device dictation, if one shows.
pub fn caption(a: *const App) ?[]const u8 {
    _ = a;
    return null;
}

/// The idle unload, the two-minute cap, the caption's expiry and the
/// download's progress; the next time it wants to look.
pub fn tick(a: *App, now: f64) ?f64 {
    _ = a;
    _ = now;
    return null;
}

/// Waits for the engine's and the download's work and delivers it (tests).
pub fn settleLocal(a: *App) void {
    a.workers.drain();
}

/// The card's switch.
pub fn setLocalEnabled(a: *App, on: bool) void {
    _ = a;
    _ = on;
}

pub fn resumeDownload(a: *App) void {
    _ = a;
}

pub fn cancelDownload(a: *App) void {
    _ = a;
}

pub fn removeModel(a: *App) void {
    _ = a;
}

pub fn importFolder(a: *App, folder: []const u8) void {
    _ = a;
    _ = folder;
}

/// Where the model lives, and whether it's there.
pub fn refreshLocal(a: *App) void {
    _ = a;
}

/// The card's line for a refused start, if any.
pub fn cardFailure(a: *const App) ?[]const u8 {
    _ = a;
    return null;
}

pub fn setCardFailure(a: *App, text: []const u8) void {
    _ = a;
    _ = text;
}

/// A failed conversion's error, for the card.
pub fn setFailureDetail(a: *App, text: []const u8) void {
    _ = a;
    _ = text;
}

const testing = std.testing;

test "worker lifecycle discards pending dictation probe and session events on shutdown" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    const codex = try testing.allocator.dupe(u8, "synthetic-codex");
    const helper = testing.allocator.dupe(u8, "synthetic-helper") catch |err| {
        testing.allocator.free(codex);
        return err;
    };
    const job = testing.allocator.create(Probe) catch |err| {
        testing.allocator.free(codex);
        testing.allocator.free(helper);
        return err;
    };
    job.* = .{ .app = &a, .runtime = .{ .codex = codex, .helper = helper } };
    a.workers.post(&job.message);
    sink(&a, .{ .segment = "words to discard" });
    a.stopWorkers();
    try testing.expect(!shown(&a));
    try testing.expectEqualStrings("", a.composer.text());
}

test "dictated words go in at the caret, spaced; the session's events set the mic's state" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.composer.set("Write  please");
    a.view.composer_caret = 6;
    apply(&a, .listening, 0, "");
    try testing.expect(a.dictation.listening);
    apply(&a, .partial, 0, "the notes");
    try testing.expectEqualStrings("the notes", a.dictation.partial.items);
    apply(&a, .segment, 0, "the notes");
    try testing.expectEqualStrings("Write the notes please", a.composer.text());
    try testing.expectEqual(@as(usize, 0), a.dictation.partial.items.len);
    // Next words follow the last.
    apply(&a, .segment, 0, "now");
    try testing.expectEqualStrings("Write the notes now please", a.composer.text());
    apply(&a, .failed, 0, "Codex: quota");
    try testing.expectEqualStrings("Codex: quota", a.noticeText().?);
    apply(&a, .ended, 0, "");
    try testing.expect(!a.dictation.listening);
}

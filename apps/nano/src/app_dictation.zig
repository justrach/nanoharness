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
    /// System-wide dictation & speak-to-translate (Apple Silicon macOS).
    global: @import("app_dictation_global.zig").Global = .{},

    /// Stops every producer: the existing path's session, global shortcuts/tap,
    /// the speech engine's thread and the download's (joined, before the
    /// workers' inbox is drained).
    pub fn stopRunning(s: *State) void {
        s.global.stop();
        if (s.running) |r| {
            r.cancel();
            r.destroy();
            s.running = null;
        }
        s.local.stop();
    }

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.stopRunning();
        s.global.deinit(gpa);
        s.local.deinit(gpa);
        s.partial.deinit(gpa);
        if (s.probed.load(.acquire) == 1) {
            gpa.free(s.runtime.codex);
            gpa.free(s.runtime.helper);
        }
    }
};

/// At launch, off the main thread: whether this device can dictate
/// (`probe_dictation`). On-device dictation's model is looked for now (a
/// few stats).
pub fn probe(a: *App) void {
    refreshLocal(a);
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

/// The mic shows where a press goes somewhere (this Mac, Settings to get
/// its model, or the existing path), and while a session is live.
pub fn shown(a: *const App) bool {
    if (a.dictation.running != null or a.dictation.local.session != .off) return true;
    return routeFor(a) != .none;
}

/// The mic clicked.
pub fn toggle(a: *App) void {
    const s = &a.dictation;
    if (s.global.isBusy()) return;
    if (s.running) |r| {
        if (s.listening and !s.finishing) {
            r.finish();
            s.finishing = true;
        } else r.cancel();
        return a.redraw();
    }
    if (s.local.session != .off) return localToggle(a);
    switch (routeFor(a)) {
        .local => return localStart(a),
        .downloading => {
            a.setNotice("Downloading speech model…");
            return a.redraw();
        },
        // On-device model selected without its weights: prompt in composer, never Codex.
        .setup => {
            a.setNoticeAction(setupText(a), .download_dictation);
            return a.redraw();
        },
        .hosted, .none => {},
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
    const text = a.composer.text();
    const at = @min(a.view.composer_caret, text.len);
    var buf: [4096]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buf);
    var heap_add: ?[]const u8 = null;
    defer if (heap_add) |s| if (s.len > 0) a.gpa.free(s);
    const add = dictation.spaced(fba.allocator(), text, at, words) catch blk: {
        heap_add = dictation.spaced(a.gpa, text, at, words) catch return;
        break :blk heap_add.?;
    };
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
    provider: local.Provider = .cohere,
    model: models.Model = models.cohere,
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
    /// The card's line for a refused start (killswitch, disk, folder).
    refusal: [240]u8 = undefined,
    refusal_len: usize = 0,
    /// A failed conversion's error name.
    detail: [96]u8 = undefined,
    detail_len: usize = 0,
    /// An unload queued and not yet done.
    unloading: bool = false,
    /// Turn the switch on once the download or import installs.
    enable_on_install: bool = false,
    /// What this App made, and frees.
    gpa: ?std.mem.Allocator = null,
    parakeet: ?*local.Parakeet = null,
    recorder: if (local.supported) ?*mac.Recorder else void = if (local.supported) null else {},

    /// Ends a take (its samples dropped) and joins the engine's and the
    /// download's threads.
    pub fn stop(l: *Local) void {
        if (l.session == .listening) if (l.captureOf()) |cap| {
            const samples = cap.stop(cap.ctx, std.heap.page_allocator);
            std.heap.page_allocator.free(samples);
        };
        l.session = .off;
        if (l.engine) |e| e.stop();
        if (l.download) |d| {
            d.cancel();
            d.join();
        }
    }

    pub fn deinit(l: *Local, gpa: std.mem.Allocator) void {
        l.stop();
        if (l.engine) |e| gpa.destroy(e);
        if (l.parakeet) |p| gpa.destroy(p);
        if (l.download) |d| {
            d.deinit();
            gpa.destroy(d);
        }
        if (local.supported) if (l.recorder) |r| {
            r.deinit();
            gpa.destroy(r);
        };
        if (l.root) |r| gpa.free(r);
        l.* = .{};
    }

    /// Where takes come from: a test's, else the Mac's microphone (never
    /// in a test build: no test may open it).
    pub fn captureOf(l: *Local) ?local.Capture {
        if (l.capture) |c| return c;
        if (comptime !local.supported or builtin.is_test) return null;
        const gpa = l.gpa orelse return null;
        const r = l.recorder orelse blk: {
            const r = gpa.create(mac.Recorder) catch return null;
            r.* = .{ .gpa = gpa };
            l.recorder = r;
            break :blk r;
        };
        return r.capture();
    }

    pub fn micOf(l: *const Local) ?local.Mic {
        if (l.mic) |m| return m;
        if (comptime !local.supported or builtin.is_test) return null;
        return mac.mic;
    }
};

const builtin = @import("builtin");
const mac = if (local.supported) @import("dictation_mac.zig") else struct {};

/// Only the on-device route offers a model download. Keep the size in its
/// action so the explanation can focus on what happens to the spoken words.
const setup_copy = " turns your speech into an editable draft on this Mac.";
pub const setup_text = "Parakeet" ++ setup_copy;
pub const cohere_setup_text = "Cohere Transcribe" ++ setup_copy;
pub const cohere_2b_setup_text = "Cohere Transcribe 2.0 (2B)" ++ setup_copy;
const microphone_text = "The microphone could not be opened. Check that CodeGraff may use it in System Settings.";
const microphone_settings = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone";
/// How long "Didn't catch anything." stays.
const nothing_s: f64 = 3;

pub fn setupText(a: *const App) []const u8 {
    return switch (currentProvider(a)) {
        .cohere => cohere_setup_text,
        .cohere_2b => cohere_2b_setup_text,
        else => setup_text,
    };
}

pub fn downloadButtonLabel(a: *const App) []const u8 {
    return switch (currentProvider(a)) {
        .cohere => "Download (472 MB)",
        .cohere_2b => "Download (2.4 GB)",
        else => "Download (731 MB)",
    };
}

/// The effective dictation provider for this Mac.
pub fn currentProvider(a: *const App) local.Provider {
    return local.resolveProvider(local.supported, a.settings.dictationProvider(), a.settings.get(.local_dictation));
}

/// Switches the active dictation provider and persists it.
/// Cancels any active local take or Codex dictation session when switching away.
/// Never starts an unrequested download silently.
pub fn setProvider(a: *App, provider: local.Provider) void {
    const l = &a.dictation.local;
    l.refusal_len = 0;
    // A download offer belongs to the model the user asked about.
    if (a.noticeAction() == .download_dictation and currentProvider(a) != provider) a.clearNotice();
    a.settings.setDictationProvider(provider.key());
    a.settings.set(.local_dictation, provider.isLocal());
    switch (provider) {
        .codex => {
            l.enable_on_install = false;
            if (l.session != .off) {
                if (l.session == .listening) if (l.captureOf()) |cap| a.gpa.free(cap.stop(cap.ctx, a.gpa));
                l.session = .off;
                l.take_id += 1;
            }
        },
        .parakeet, .cohere, .cohere_2b => {
            const switching_model = l.provider != provider;
            if (switching_model) {
                const target_model = provider.model().?;
                if (l.session != .off) {
                    if (l.session == .listening) if (l.captureOf()) |cap| a.gpa.free(cap.stop(cap.ctx, a.gpa));
                    l.session = .off;
                    l.take_id += 1;
                }
                if (l.engine) |e| {
                    e.unload();
                    l.model_state = .unloaded;
                    l.unloading = false;
                    l.last_used = null;
                }
                if (l.download) |d| {
                    d.deinit();
                    a.gpa.destroy(d);
                    l.download = null;
                }
                l.provider = provider;
                l.model = target_model;
                l.installed = false;
                l.phase = .idle;
                l.part_bytes = 0;
                l.detail_len = 0;
                l.enable_on_install = false;
                refreshLocal(a);
            }
            if (a.dictation.running) |r| {
                r.cancel();
            }
            if (l.download) |d| if (d.running()) {
                l.enable_on_install = true;
            };
        },
    }
    a.redraw();
}

/// Starts downloading the active on-device model directly from the composer notice action.
pub fn startDownloadFromComposer(a: *App) void {
    const l = &a.dictation.local;
    const target: local.Provider = if (currentProvider(a).isLocal()) currentProvider(a) else .cohere;
    a.settings.setDictationProvider(target.key());
    a.settings.set(.local_dictation, true);
    if (l.provider != target) {
        if (target.model()) |m| l.model = m;
        l.provider = target;
    }
    if (l.download) |d| if (d.running()) {
        a.clearNotice();
        return a.redraw();
    };
    a.clearNotice();
    resumeDownload(a);
    if (cardFailure(a)) |err_text| {
        a.setNotice(err_text);
        a.redraw();
    }
}

pub fn routeFor(a: *const App) local.Route {
    const l = &a.dictation.local;
    const busy = l.phase == .downloading or l.phase == .checking or l.phase == .installing;
    return local.route(local.supported, currentProvider(a), l.installed, busy, a.dictation.probed.load(.acquire) == 1);
}

/// The composer's caption for on-device dictation, if one shows.
pub fn caption(a: *const App) ?[]const u8 {
    const l = &a.dictation.local;
    return switch (l.session) {
        .listening => if (l.model_state == .loading) "Loading speech model…" else "Listening — click the mic to stop",
        .transcribing => "Transcribing…",
        .off => if (l.nothing_until != null)
            "Didn't catch anything."
        else if (local.supported and currentProvider(a).isLocal()) switch (l.phase) {
            .downloading => "Downloading speech model…",
            .checking => "Checking the speech model…",
            .installing => "Preparing the speech model…",
            else => null,
        } else null,
    };
}

/// The idle unload, the two-minute cap, the caption's expiry and the
/// download's progress; the next time it wants to look.
pub fn tick(a: *App, now: f64) ?f64 {
    if (comptime !local.supported) return null;
    a.now = now;
    const l = &a.dictation.local;
    var next: ?f64 = null;
    if (l.nothing_until) |t| {
        if (now >= t) {
            l.nothing_until = null;
            a.redraw();
        } else next = soonest(next, t);
    }
    if (l.session == .listening) if (l.captureOf()) |cap| {
        a.dictation.level = cap.level(cap.ctx);
        if (local.takeFull(cap.heard(cap.ctx))) finishTake(a) else next = soonest(next, now + 0.1);
        a.redraw();
    };
    if (l.session == .off and l.model_state == .ready and !l.unloading) if (l.last_used) |used| {
        if (local.unloadDue(used, now)) {
            if (l.engine) |e| e.unload();
            l.unloading = true;
            l.last_used = null;
        } else next = soonest(next, local.unloadAt(used));
    };
    if (l.download) |d| if (d.running()) {
        l.part_bytes = d.partBytes();
        next = soonest(next, now + 0.5);
        a.redraw();
    };
    if (@import("app_dictation_global.zig").tick(a, now)) |t| next = soonest(next, t);
    return next;
}

fn soonest(next: ?f64, t: f64) f64 {
    return if (next) |n| @min(n, t) else t;
}

/// Waits for the engine's and the download's work and delivers it (tests,
/// scenes).
pub fn settleLocal(a: *App) void {
    const l = &a.dictation.local;
    if (l.download) |d| d.join();
    if (l.engine) |e| e.waitIdle();
    a.workers.drain();
    pump(a);
}

/// The press, on the local route: the microphone's permission, then a take.
fn localStart(a: *App) void {
    const l = &a.dictation.local;
    l.nothing_until = null;
    const mic = l.micOf() orelse return micRefused(a);
    switch (mic.status(mic.ctx)) {
        .granted => beginTake(a),
        .denied => micRefused(a),
        .unknown => mic.ask(mic.ctx, .{ .ctx = a, .func = micAnswered }),
    }
}

fn micAnswered(ctx: *anyopaque, granted: bool) void {
    const a: *App = @ptrCast(@alignCast(ctx));
    defer a.redraw();
    if (!granted) return micRefused(a);
    // The question can be up for a while: start only if a press would
    // still dictate on this Mac.
    if (routeFor(a) != .local) return;
    beginTake(a);
}

fn micRefused(a: *App) void {
    a.setNoticeLink(microphone_text, "Open System Settings", microphone_settings);
    a.redraw();
}

fn modelFolder(a: *App, buf: []u8) ?[]const u8 {
    const l = &a.dictation.local;
    if (l.root == null) refreshLocal(a);
    const r = l.root orelse return null;
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ r, l.model.id }) catch null;
}

fn beginTake(a: *App) void {
    const l = &a.dictation.local;
    if (l.session != .off) return;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const folder = modelFolder(a, &buf) orelse {
        a.setNoticeAction(setupText(a), .download_dictation);
        return;
    };
    const e = ensureEngine(a) orelse return a.setNotice("The speech engine couldn't start.");
    const cap = l.captureOf() orelse return micRefused(a);
    cap.start(cap.ctx) catch return micRefused(a);
    // Lazily, on the first press: loaded (and warmed) while the person
    // speaks; the take waits behind it on the engine's queue.
    const global_loaded = a.dictation.global.loaded_provider;
    if (l.model_state != .ready or l.unloading or (global_loaded != null and global_loaded.? != l.provider)) {
        l.model_state = .loading;
        // Queued behind any unload, it supersedes it: the idle clock
        // starts again from this take.
        l.unloading = false;
        a.dictation.global.loaded_provider = l.provider;
        e.load(folder);
    }
    l.session = .listening;
    a.dictation.level = 0;
    a.redraw();
}

/// The mic clicked during a local take: listening, it finishes; while
/// transcribing, it cancels (the words, when they come, are dropped).
fn localToggle(a: *App) void {
    const l = &a.dictation.local;
    switch (l.session) {
        .listening => finishTake(a),
        .transcribing => {
            l.take_id += 1;
            l.session = .off;
        },
        .off => {},
    }
    a.redraw();
}

fn finishTake(a: *App) void {
    const l = &a.dictation.local;
    const cap = l.captureOf() orelse {
        l.session = .off;
        return;
    };
    const samples = cap.stop(cap.ctx, a.gpa);
    a.dictation.level = 0;
    const e = l.engine orelse {
        a.gpa.free(samples);
        l.session = .off;
        return;
    };
    switch (local.verdict(samples)) {
        .too_short, .silent => {
            a.gpa.free(samples);
            l.session = .off;
            heardNothing(a);
        },
        .speech => {
            l.take_id += 1;
            e.transcribe(l.take_id, samples);
            l.session = .transcribing;
        },
    }
    a.redraw();
}

fn heardNothing(a: *App) void {
    a.dictation.local.nothing_until = a.now + nothing_s;
}

fn ensureEngine(a: *App) ?*local.Engine {
    const l = &a.dictation.local;
    if (l.engine) |e| return e;
    l.gpa = a.gpa;
    const backend = l.backend orelse blk: {
        const p = a.gpa.create(local.Parakeet) catch return null;
        p.* = .{ .gpa = a.gpa, .io = a.io };
        l.parakeet = p;
        break :blk p.backend();
    };
    const e = a.gpa.create(local.Engine) catch return null;
    e.* = .{ .gpa = a.gpa, .io = a.io, .backend = backend, .notify = .{ .ctx = a, .func = woke } };
    e.start() catch {
        a.gpa.destroy(e);
        return null;
    };
    l.engine = e;
    return e;
}

/// Ensures the shared on-device engine is running and has `folder` queued for `provider`.
pub fn ensureGlobalEngine(a: *App, provider: local.Provider, model: models.Model, folder: []const u8) ?*local.Engine {
    _ = model;
    const e = ensureEngine(a) orelse return null;
    const l = &a.dictation.local;
    const g = &a.dictation.global;
    const loaded = g.loaded_provider orelse l.provider;
    if (l.model_state != .ready or l.unloading or loaded != provider) {
        l.model_state = .loading;
        l.unloading = false;
        g.loaded_provider = provider;
        e.load(folder);
    }
    return e;
}

/// From the engine's or the download's thread: look again, on the main one.
const Wake = struct {
    a: *App,
    message: Message = .{ .finish = delivered },
};

fn woke(ctx: *anyopaque) void {
    const a: *App = @ptrCast(@alignCast(ctx));
    const w = std.heap.page_allocator.create(Wake) catch return;
    w.* = .{ .a = a };
    a.workers.post(&w.message);
}

fn delivered(message: *Message, apply_result: bool) void {
    const w: *Wake = @fieldParentPtr("message", message);
    defer std.heap.page_allocator.destroy(w);
    if (apply_result) pump(w.a);
}

/// The engine's and the download's news, on the main thread.
fn pump(a: *App) void {
    const l = &a.dictation.local;
    if (l.engine) |e| {
        switch (e.status.load(.acquire)) {
            .empty => if (l.model_state != .loading) {
                l.model_state = .unloaded;
                l.unloading = false;
            },
            .loading => l.model_state = .loading,
            .ready => if (l.model_state != .ready) {
                l.model_state = .ready;
                l.last_used = a.now;
            },
            .failed => if (l.model_state != .failed) {
                l.model_state = .failed;
                loadFailed(a, e.failureText());
            },
        }
        while (e.take()) |r| {
            if (@import("app_dictation_global.zig").ownsResultId(r.id)) {
                @import("app_dictation_global.zig").onEngineResult(a, r);
                continue;
            }
            defer a.gpa.free(r.text);
            // Cancelled, or a take from before.
            if (r.id != l.take_id or l.session != .transcribing) continue;
            l.session = .off;
            l.last_used = a.now;
            const words = std.mem.trim(u8, r.text, " \t\r\n");
            if (r.failed) {
                a.setNotice("The speech model couldn't transcribe that take.");
            } else if (words.len == 0) heardNothing(a) else insert(a, words);
        }
    }
    if (l.download) |d| {
        const was = l.phase;
        l.phase = d.phase.load(.acquire);
        l.part_bytes = d.partBytes();
        const detail = d.failureText();
        const n = @min(detail.len, l.detail.len);
        @memcpy(l.detail[0..n], detail[0..n]);
        l.detail_len = n;
        if (l.phase == .installed and was != .installed) {
            l.installed = d.installed();
            if (l.installed and l.enable_on_install) {
                const target_p = l.provider;
                a.settings.setDictationProvider(target_p.key());
                a.settings.set(.local_dictation, true);
            }
            l.enable_on_install = false;
            if (a.noticeAction() == .download_dictation or std.mem.eql(u8, a.noticeText() orelse "", "Downloading speech model…")) {
                a.clearNotice();
            }
        } else if ((was == .downloading or was == .checking or was == .installing) and !a.view.settings_open) {
            switch (l.phase) {
                .failed_check => a.setNotice(dl.failed_check_text),
                .not_found => a.setNotice(dl.not_found_text),
                .failed_install => a.setNotice("The speech model couldn't be prepared. Remove it in Settings → Agents and try again."),
                else => {},
            }
        }
    }
    a.redraw();
}

/// Loading failed: the take ends, nothing is sent anywhere, and the
/// notice says how to put it right.
fn loadFailed(a: *App, name: []const u8) void {
    const l = &a.dictation.local;
    if (l.session == .listening) if (l.captureOf()) |cap| a.gpa.free(cap.stop(cap.ctx, a.gpa));
    l.session = .off;
    l.take_id += 1;
    var buf: [200]u8 = undefined;
    a.setNotice(std.fmt.bufPrint(&buf, "The speech model couldn't be loaded ({s}). Remove it in Settings → Agents and download it again.", .{name}) catch "The speech model couldn't be loaded. Remove it in Settings → Agents and download it again.");
}

fn ensureDownload(a: *App) ?*dl.Download {
    const l = &a.dictation.local;
    if (l.download) |d| return d;
    if (l.root == null) refreshLocal(a);
    const r = l.root orelse return null;
    const d = a.gpa.create(dl.Download) catch return null;
    d.* = dl.Download.init(a.gpa, a.io, r, l.model) catch {
        a.gpa.destroy(d);
        return null;
    };
    d.notify = .{ .ctx = a, .func = woke };
    if (l.prepare) |prep| prep(d);
    l.gpa = a.gpa;
    l.download = d;
    return d;
}

/// The card's switch. On: the model is downloaded (turning it on is the
/// opt-in); refused, it stays off and the card says why. Off: a download
/// in progress pauses; the model stays until removed.
pub fn setLocalEnabled(a: *App, on: bool) void {
    const l = &a.dictation.local;
    l.refusal_len = 0;
    if (!on) {
        a.settings.set(.local_dictation, false);
        l.enable_on_install = false;
        if (l.session != .off) {
            if (l.session == .listening) if (l.captureOf()) |cap| a.gpa.free(cap.stop(cap.ctx, a.gpa));
            l.session = .off;
            l.take_id += 1;
        }
        if (l.download) |d| d.cancel();
        return a.redraw();
    }
    if (l.installed) {
        a.settings.set(.local_dictation, true);
        return a.redraw();
    }
    // A download or a chosen copy still on its way: on again, and it
    // takes effect when that lands.
    if (l.download) |d| if (d.running()) {
        a.settings.set(.local_dictation, true);
        l.enable_on_install = true;
        return a.redraw();
    };
    startDownload(a);
}

fn startDownload(a: *App) void {
    const l = &a.dictation.local;
    l.refusal_len = 0;
    const env = @import("privacy.zig").Env.fromMap(a.env);
    if (@import("privacy.zig").modelDownloadsOff(env)) |why| return setCardFailure(a, why);
    const d = ensureDownload(a) orelse return setCardFailure(a, "CodeGraff couldn't find its data folder to keep the speech model in.");
    d.env = env;
    if (d.start()) |refusal| return refused(a, refusal);
    if (a.noticeAction() == .download_dictation) a.clearNotice();
    const target_p = l.provider;
    a.settings.setDictationProvider(target_p.key());
    a.settings.set(.local_dictation, true);
    l.enable_on_install = true;
    l.phase = .downloading;
    l.part_bytes = d.partBytes();
    a.redraw();
}

fn refused(a: *App, refusal: dl.Refusal) void {
    var buf: [240]u8 = undefined;
    setCardFailure(a, switch (refusal) {
        .off => |why| why,
        .no_space => |space| dl.noSpaceText(&buf, space),
        .busy => "The speech model is already being downloaded.",
        .missing => dl.missing_text,
    });
}

/// Resume, and "Download again" after a failed check.
pub fn resumeDownload(a: *App) void {
    startDownload(a);
}

pub fn cancelDownload(a: *App) void {
    const l = &a.dictation.local;
    if (l.download) |d| d.cancel() else if (l.phase == .downloading) l.phase = .paused;
    a.redraw();
}

/// Remove and Remove model: the download, the staging folder and the
/// model deleted, keeping the selected provider intact (`Parakeet` stays selected).
pub fn removeModel(a: *App) void {
    const l = &a.dictation.local;
    if (l.session == .listening) if (l.captureOf()) |cap| a.gpa.free(cap.stop(cap.ctx, a.gpa));
    l.session = .off;
    l.take_id += 1;
    if (l.engine) |e| {
        e.unload();
        e.waitIdle();
        l.model_state = .unloaded;
        l.unloading = false;
        l.last_used = null;
    }
    if (ensureDownload(a)) |d| d.remove();
    l.installed = false;
    l.phase = .idle;
    l.part_bytes = 0;
    l.refusal_len = 0;
    l.detail_len = 0;
    l.enable_on_install = false;
    const cur = currentProvider(a);
    a.settings.set(.local_dictation, cur.isLocal());
    a.redraw();
}

/// "Choose folder…": a copy the person already has, through the same check.
pub fn importFolder(a: *App, folder: []const u8) void {
    const l = &a.dictation.local;
    l.refusal_len = 0;
    const d = ensureDownload(a) orelse return setCardFailure(a, "CodeGraff couldn't find its data folder to keep the speech model in.");
    if (d.importFrom(folder)) |refusal| return refused(a, refusal);
    l.enable_on_install = true;
    l.phase = .checking;
    a.redraw();
}

/// Picks the folder, then imports it.
pub fn chooseFolder(a: *App) void {
    const nanoui = @import("nanoui");
    const paths = (nanoui.dialog.open(a.gpa, .{
        .title = "Choose the folder with the speech model",
        .button = "Choose",
        .files = false,
        .directories = true,
    }) catch return) orelse return;
    defer nanoui.dialog.freePaths(a.gpa, paths);
    if (paths.len == 0) return;
    importFolder(a, paths[0]);
}

/// Where the model lives, and whether it's there (and a download left
/// part way by an earlier session, paused).
pub fn refreshLocal(a: *App) void {
    if (comptime !local.supported) return;
    const l = &a.dictation.local;
    const cur = currentProvider(a);
    if (cur.isLocal() and l.provider != cur) {
        if (cur.model()) |m| l.model = m;
        l.provider = cur;
    }
    if (l.root == null) {
        const data = a.settings.dataDir() orelse blk: {
            if (a.env) |env| if (env.get("HARNESS_DATA_DIR")) |dir| if (dir.len > 0) break :blk dir;
            return;
        };
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const r = models.root(&buf, data) catch return;
        l.root = a.gpa.dupe(u8, r) catch return;
    }
    const paths = models.Paths.init(a.gpa, l.root.?, l.model) catch return;
    defer paths.deinit(a.gpa);
    l.installed = models.installed(a.io, paths.folder, l.model);
    if (l.installed) {
        if (l.phase == .idle) l.phase = .installed;
        // A download a crash left after the rename: no longer needed.
        if (l.download == null or !l.download.?.running()) std.Io.Dir.cwd().deleteTree(a.io, paths.part) catch {};
        return;
    }
    const part = std.Io.Dir.cwd().statFile(a.io, paths.part, .{}) catch return;
    l.part_bytes = part.size;
    if (l.phase == .idle and part.size > 0) l.phase = .paused;
}

/// The card's line for a refused start, if any.
pub fn cardFailure(a: *const App) ?[]const u8 {
    const l = &a.dictation.local;
    return if (l.refusal_len == 0) null else l.refusal[0..l.refusal_len];
}

pub fn setCardFailure(a: *App, text: []const u8) void {
    const l = &a.dictation.local;
    const n = @min(text.len, l.refusal.len);
    @memcpy(l.refusal[0..n], text[0..n]);
    l.refusal_len = n;
    a.redraw();
}

/// A failed conversion's error, for the card.
pub fn setFailureDetail(a: *App, text: []const u8) void {
    const l = &a.dictation.local;
    const n = @min(text.len, l.detail.len);
    @memcpy(l.detail[0..n], text[0..n]);
    l.detail_len = n;
}

pub fn failureDetail(a: *const App) []const u8 {
    return a.dictation.local.detail[0..a.dictation.local.detail_len];
}

const testing = std.testing;

test "worker lifecycle discards pending dictation probe and session events on shutdown" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    setProvider(&a, .codex);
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
    try testing.expectEqual(@as(u8, 0), a.dictation.probed.load(.acquire));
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

//! System-wide dictation & speak-to-translate for CodeGraff on Apple Silicon macOS:
//! global trigger (Option hold / double-tap / Opt+Shift hands-free lock / Esc cancel,
//! automatic Ctrl+Option+Space fallback without Accessibility), floating HUD pill,
//! rolling live preview, tidy + replacement rules, optional on-device Apple Translation,
//! direct CodeGraff composer insertion or Cmd+V paste + clipboard restore, Opt+Shift+V
//! re-paste last, and JSONL dictation history.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const App = @import("app.zig").App;
const workers = @import("app_workers.zig");
const local = @import("dictation_local.zig");
const models = @import("dictation_models.zig");
const machine_mod = @import("dictation_machine.zig");
const shortcut_mod = @import("dictation_shortcut.zig");
const text_mod = @import("dictation_text.zig");
const history_mod = @import("dictation_history.zig");
const hud_mod = @import("dictation_hud.zig");
const tap_mod = @import("dictation_tap_mac.zig");
const translate_mod = @import("dictation_translate.zig");

const has_mac = local.supported;
const mac_mic = if (has_mac) @import("dictation_mac.zig") else struct {};
const hotkey_mac = if (has_mac) @import("dictation_hotkey_mac.zig") else struct {};
const system_mac = if (has_mac) @import("dictation_system_mac.zig") else struct {};
const hud_mac = if (has_mac) @import("dictation_hud_mac.zig") else struct {};

/// Bit distinguishing rolling partial previews from real dictation takes.
pub const live_bit: u64 = 1 << 62;
/// Bit distinguishing system-wide takes from composer takes on the shared `local.Engine`.
pub const take_flag: u64 = 1 << 61;

const live_every_ms: u64 = 600;
const live_window_samples: usize = local.sample_rate * 20;
const live_min_samples: usize = local.sample_rate * 8 / 10;
const restore_delay_ms: u64 = 500;
const note_hold_ms: u64 = 2400;

pub const SelectedModel = struct {
    provider: local.Provider,
    model: models.Model,
};

pub const Global = struct {
    started: bool = false,
    machine: machine_mod.Machine = .{},
    tap: tap_mod.Tap = .{},
    hud: hud_mod.Hud = .{},
    hud_window: ?*nanoui.Window = null,
    note_seq: u64 = 0,
    seq: u64 = 1,
    active_take_id: u64 = 0,
    released_ms: i64 = 0,
    take_seconds: f32 = 0,
    take_model_buf: [64]u8 = undefined,
    take_model_len: usize = 0,
    loaded_provider: ?local.Provider = null,

    live_running: bool = false,
    live_text: []u8 = &.{},

    last_text: []u8 = &.{},
    untouched: bool = false,
    pasted_ms: i64 = 0,
    held_clipboard: ?[]u8 = null,
    clipboard_count: isize = 0,

    accessibility_granted: bool = false,
    using_fallback_shortcut: bool = false,
    next_ax_check: f64 = 0,

    helper_path: ?[]u8 = null,
    helper_probed: bool = false,
    pack_state: translate_mod.PackState = .unknown,
    pack_target: translate_mod.Target = .off,
    pack_check_in_flight: bool = false,
    translation_in_flight: bool = false,
    status_notice_buf: [160]u8 = undefined,
    status_notice_len: usize = 0,
    stats_notice_buf: [160]u8 = undefined,
    stats_notice_len: usize = 0,

    history: ?history_mod.History = null,

    pub fn isBusy(g: *const Global) bool {
        return g.machine.phase != .idle or g.translation_in_flight;
    }

    pub fn stop(g: *Global) void {
        if (comptime has_mac and !builtin.is_test) {
            g.tap.stop();
            hotkey_mac.listen(null);
            hotkey_mac.unregisterAll();
        }
        g.live_running = false;
        g.machine.phase = .idle;
        g.machine.locked = false;
        g.active_take_id = 0;
        g.translation_in_flight = false;
    }

    pub fn deinit(g: *Global, gpa: std.mem.Allocator) void {
        g.stop();
        if (g.hud_window) |w| {
            w.close();
            g.hud_window = null;
        }
        gpa.free(g.live_text);
        gpa.free(g.last_text);
        if (g.held_clipboard) |clip| gpa.free(clip);
        if (g.helper_path) |hp| gpa.free(hp);
        if (g.history) |*h| h.deinit();
        g.* = .{};
    }
};

pub fn ownsResultId(id: u64) bool {
    return (id & live_bit) != 0 or (id & take_flag) != 0;
}

pub fn shortcutChoice(a: *const App) shortcut_mod.Choice {
    if (a.settings.text("globalDictationShortcut")) |raw| {
        if (shortcut_mod.Choice.decode(raw)) |c| return c;
    }
    return .dictate;
}

pub fn effectiveShortcutChoice(a: *const App) shortcut_mod.Choice {
    const c = shortcutChoice(a);
    if (c.alone() and !accessibilityGranted(a)) return .fallback;
    return c;
}

pub fn translateTarget(a: *const App) translate_mod.Target {
    return translate_mod.Target.fromKey(a.settings.text("globalDictationTranslateTarget"));
}

pub fn setTranslateTarget(a: *App, target: translate_mod.Target) void {
    a.settings.setText("globalDictationTranslateTarget", target.code());
    a.dictation.global.pack_target = .off;
    a.dictation.global.pack_state = .unknown;
    reconcile(a);
}

pub fn mode(a: *const App) machine_mod.Mode {
    return machine_mod.Mode.fromKey(a.settings.text("globalDictationMode"));
}

pub fn setMode(a: *App, next_mode: machine_mod.Mode) void {
    a.settings.setText("globalDictationMode", next_mode.key());
    reconcile(a);
}

pub fn retention(a: *const App) history_mod.Retention {
    return history_mod.Retention.fromKey(a.settings.text("globalDictationRetention"));
}

pub fn setRetention(a: *App, r: history_mod.Retention) void {
    a.settings.setText("globalDictationRetention", r.key());
    const g = &a.dictation.global;
    if (r == .off) {
        if (g.history) |*h| h.clear();
    }
    reconcile(a);
}

pub fn setShortcut(a: *App, c: shortcut_mod.Choice) void {
    var buf: [32]u8 = undefined;
    a.settings.setText("globalDictationShortcut", c.encode(&buf));
    reconcile(a);
}

pub fn replacementsText(a: *const App) []const u8 {
    return a.settings.text("globalDictationReplacements") orelse "";
}

pub fn setReplacementsText(a: *App, text: []const u8) void {
    a.settings.setText("globalDictationReplacements", text);
}

pub fn statsBackupDir(a: *const App) []const u8 {
    return a.settings.text("globalDictationStatsBackupDir") orelse "";
}

pub fn setStatsBackupDir(a: *App, dir: []const u8) void {
    if (dir.len == 0) {
        a.settings.clearText("globalDictationStatsBackupDir");
    } else {
        a.settings.setText("globalDictationStatsBackupDir", dir);
    }
}

pub fn clearStatsBackupDir(a: *App) void {
    a.settings.clearText("globalDictationStatsBackupDir");
    setStatsNotice(a, "Backup folder unlinked.");
    a.redraw();
}

pub fn statsNotice(a: *const App) []const u8 {
    const g = &a.dictation.global;
    return g.stats_notice_buf[0..g.stats_notice_len];
}

fn setStatsNotice(a: *App, text: []const u8) void {
    const g = &a.dictation.global;
    const n = @min(text.len, g.stats_notice_buf.len);
    @memcpy(g.stats_notice_buf[0..n], text[0..n]);
    g.stats_notice_len = n;
}

pub fn saveStatsBackupNow(a: *App) void {
    const dir = statsBackupDir(a);
    if (dir.len == 0) return;
    const h = ensureHistory(a) orelse return;
    const now_s: i64 = @divFloor(a.nowMs(), 1000);
    h.writeBackupFiles(dir, now_s) catch {
        setStatsNotice(a, "Could not write stats backup files.");
        a.redraw();
        return;
    };
    const base = std.fs.path.basename(dir);
    var msg_buf: [160]u8 = undefined;
    const msg = std.fmt.bufPrint(&msg_buf, "Saved JSON & CSV to {s}.", .{if (base.len > 0) base else dir}) catch "Saved stats backup.";
    setStatsNotice(a, msg);
    a.redraw();
}

pub fn chooseStatsBackupFolder(a: *App) void {
    if (comptime !has_mac or builtin.is_test) return;
    const paths = (nanoui.dialog.open(a.gpa, .{
        .title = "Choose folder for CodeGraff dictation stats backups",
        .button = "Choose",
        .files = false,
        .directories = true,
    }) catch return) orelse return;
    defer nanoui.dialog.freePaths(a.gpa, paths);
    if (paths.len == 0 or paths[0].len == 0) return;
    setStatsBackupDir(a, paths[0]);
    saveStatsBackupNow(a);
}

pub fn copyStatsMarkdown(a: *App) void {
    const h = ensureHistory(a) orelse return;
    const now_s: i64 = @divFloor(a.nowMs(), 1000);
    const md = h.exportMarkdownSummaryAlloc(a.gpa, now_s) catch return;
    defer a.gpa.free(md);
    if (comptime !builtin.is_test) {
        if (!a.offscreen) nanoui.clipboard.writeText(md);
    }
    setStatsNotice(a, "Copied Markdown summary to clipboard.");
    a.redraw();
}

pub fn accessibilityGranted(a: *const App) bool {
    if (comptime !has_mac or builtin.is_test) return false;
    if (a.offscreen) return false;
    return system_mac.accessibility();
}

pub fn start(a: *App) void {
    if (comptime !has_mac or builtin.is_test) return;
    if (a.offscreen) return;
    const g = &a.dictation.global;
    if (g.started) return;
    g.started = true;
    _ = ensureHistory(a);
    ensureHelperResolved(a);
    reconcile(a);
}

pub fn ensureHistory(a: *App) ?*history_mod.History {
    const g = &a.dictation.global;
    if (g.history) |*h| return h;
    const now_s: i64 = @divFloor(a.nowMs(), 1000);
    const keep = retention(a).seconds();
    if (a.settings.dataDir()) |dir| {
        const path = std.fs.path.join(a.gpa, &.{ dir, "dictation_history.jsonl" }) catch return null;
        defer a.gpa.free(path);
        g.history = history_mod.History.open(a.gpa, a.io, path, now_s, keep);
    } else {
        g.history = history_mod.History.open(a.gpa, a.io, null, now_s, keep);
    }
    return &g.history.?;
}

/// Selects whichever local speech model should run system-wide dictation:
/// prefers the active provider when local & installed, else falls back to any
/// installed local model (`cohere_2b` -> `cohere` -> `parakeet`).
pub fn resolveInstalledLocalModel(a: *App) ?SelectedModel {
    if (comptime !has_mac) return null;
    const l = &a.dictation.local;
    if (l.root == null) @import("app_dictation.zig").refreshLocal(a);
    const root = l.root orelse return null;

    const active = @import("app_dictation.zig").currentProvider(a);
    const candidates = [_]local.Provider{ active, .cohere_2b, .cohere, .parakeet };
    for (candidates) |p| {
        if (!p.isLocal()) continue;
        const m = p.model() orelse continue;
        const paths = models.Paths.init(a.gpa, root, m) catch continue;
        defer paths.deinit(a.gpa);
        if (models.installed(a.io, paths.folder, m)) {
            return .{ .provider = p, .model = m };
        }
    }
    return null;
}

pub fn reconcile(a: *App) void {
    const g = &a.dictation.global;
    g.machine.mode = mode(a);
    const tx_on = a.settings.get(.global_dictation_translate);
    const tgt = translateTarget(a);
    g.hud.target_badge = if (tx_on and tgt != .off) tgt.badge() else "";
    g.hud.gesture = shortcutChoice(a).alone();

    if (comptime !has_mac or builtin.is_test) return;
    if (a.offscreen or !g.started) return;

    ensureHelperResolved(a);
    if (tx_on and tgt != .off and g.helper_path != null and !g.pack_check_in_flight and g.pack_target != tgt) {
        startPackCheck(a, tgt);
    }

    if (!a.settings.get(.global_dictation_enabled)) {
        g.tap.stop();
        hotkey_mac.listen(null);
        hotkey_mac.unregisterAll();
        g.using_fallback_shortcut = false;
        setWarmMic(a, false);
        hideHud(a);
        return;
    }

    hotkey_mac.listen(.{ .ctx = a, .func = onHotkey });
    hotkey_mac.register(.paste_last, shortcut_mod.Choice.paste_last.code, shortcut_mod.Choice.paste_last.mods) catch {};

    const ax = system_mac.accessibility();
    g.accessibility_granted = ax;

    const c = shortcutChoice(a);
    if (c.alone()) {
        g.tap.lone.flag = tap_mod.flag_option;
        if (ax and g.tap.start(.{ .ctx = a, .event = onTapEvent, .touched = onTapTouched, .now_ms = nowMsC })) {
            hotkey_mac.unregister(.dictate);
            g.using_fallback_shortcut = false;
        } else {
            g.tap.stop();
            g.using_fallback_shortcut = true;
            hotkey_mac.register(.dictate, shortcut_mod.Choice.fallback.code, shortcut_mod.Choice.fallback.mods) catch {};
        }
    } else {
        g.using_fallback_shortcut = false;
        hotkey_mac.register(.dictate, c.code, c.mods) catch {};
        if (ax) {
            // Keep tap passive (`flag = 0`) so `touched` tracks typing/clicks for smooth joining.
            g.tap.lone.flag = 0;
            _ = g.tap.start(.{ .ctx = a, .event = onTapEvent, .touched = onTapTouched, .now_ms = nowMsC });
        } else {
            g.tap.stop();
        }
    }

    const mic_granted = recorderMicGranted(a);
    const has_model = resolveInstalledLocalModel(a) != null;
    setWarmMic(a, a.settings.get(.global_dictation_warm_mic) and mic_granted and has_model);
}

pub fn tick(a: *App, now: f64) ?f64 {
    if (comptime !has_mac or builtin.is_test) return null;
    if (a.offscreen) return null;
    const g = &a.dictation.global;
    if (!g.started or !a.settings.get(.global_dictation_enabled)) return null;

    var next: ?f64 = null;
    // Periodically notice when the user grants Accessibility in System Settings.
    if (now >= g.next_ax_check) {
        g.next_ax_check = now + 1.5;
        const ax = system_mac.accessibility();
        if (ax != g.accessibility_granted) reconcile(a);
    }
    if (!g.accessibility_granted and shortcutChoice(a).alone()) {
        next = if (next) |n| @min(n, g.next_ax_check) else g.next_ax_check;
    }

    // Stop cleanly at 2 minutes of capture just like composer dictation.
    if (g.machine.phase == .recording) {
        if (a.dictation.local.captureOf()) |cap| {
            if (local.takeFull(cap.heard(cap.ctx))) {
                if (g.machine.full(a.nowMs()) == .finish) finishTake(a);
            } else {
                const soon = now + 0.1;
                next = if (next) |n| @min(n, soon) else soon;
            }
        }
    }
    return next;
}

pub fn pasteLast(a: *App) void {
    const g = &a.dictation.global;
    const h = ensureHistory(a);
    const words = if (h != null and h.?.last() != null) h.?.last().?.text else g.last_text;
    if (words.len == 0) {
        if (comptime has_mac and !builtin.is_test) nanoui.shell.beep();
        return;
    }
    if (!deliverPaste(a, words, true)) {
        showNote(a, "Copied: \u{2318}V to paste", false);
    }
}

pub fn copyHistoryEntry(a: *const App, text: []const u8) void {
    _ = a;
    if (text.len == 0) return;
    nanoui.clipboard.writeText(text);
}

pub fn askMicrophonePermission(a: *App) void {
    if (comptime !has_mac or builtin.is_test) return;
    const mic = a.dictation.local.micOf() orelse return;
    mic.ask(mic.ctx, .{ .ctx = a, .func = onMicPermissionAnswered });
}

fn onMicPermissionAnswered(ctx: *anyopaque, granted: bool) void {
    const a: *App = @ptrCast(@alignCast(ctx));
    _ = granted;
    reconcile(a);
    a.redraw();
}

pub fn onEngineResult(a: *App, r: local.Result) void {
    defer a.gpa.free(r.text);
    const g = &a.dictation.global;

    if ((r.id & live_bit) != 0) {
        if (r.failed or r.id != (live_bit | g.seq) or g.machine.phase != .recording) return;
        const tidy_live = text_mod.tidy(a.gpa, r.text) catch return;
        a.gpa.free(g.live_text);
        g.live_text = tidy_live;
        g.hud.live = tidy_live;
        if (g.hud_window) |w| w.redraw();
        return;
    }

    if (r.id != g.active_take_id or g.machine.phase != .transcribing) return;
    g.active_take_id = 0;
    a.dictation.local.last_used = a.now;

    if (r.failed) {
        g.machine.done();
        showNote(a, "Transcription failed", true);
        return;
    }

    const tidy = text_mod.tidy(a.gpa, r.text) catch {
        g.machine.done();
        hideHud(a);
        return;
    };
    if (tidy.len == 0) {
        a.gpa.free(tidy);
        g.machine.done();
        showNote(a, "No speech", false);
        return;
    }

    const rep_list = text_mod.parseReplacements(a.gpa, replacementsText(a)) catch &.{};
    defer a.gpa.free(rep_list);
    const replaced = text_mod.replace(a.gpa, tidy, rep_list) catch {
        a.gpa.free(tidy);
        g.machine.done();
        hideHud(a);
        return;
    };
    if (replaced.len == 0) {
        a.gpa.free(tidy);
        a.gpa.free(replaced);
        g.machine.done();
        showNote(a, "No speech", false);
        return;
    }

    const tx_on = a.settings.get(.global_dictation_translate);
    const tgt = translateTarget(a);
    if (comptime has_mac and !builtin.is_test) {
        if (tx_on and tgt != .off) {
            ensureHelperResolved(a);
            if (g.helper_path) |hp| {
                startAsyncTranslation(a, tidy, replaced, hp, tgt);
                return;
            }
        }
    }

    g.machine.done();
    finalizeDelivery(a, tidy, replaced, if (tx_on and tgt != .off) "Translate helper unavailable" else null);
    a.gpa.free(tidy);
    a.gpa.free(replaced);
}

const TranslateJob = struct {
    a: *App,
    tidy: []u8,
    replaced: []u8,
    helper_path: []u8,
    target: translate_mod.Target,
    out: ?[]u8 = null,
    warn: ?[]const u8 = null,
    message: workers.Message = .{ .finish = onTranslated },
};

fn startAsyncTranslation(a: *App, tidy: []u8, replaced: []u8, hp: []const u8, tgt: translate_mod.Target) void {
    const g = &a.dictation.global;
    const job = std.heap.page_allocator.create(TranslateJob) catch {
        a.gpa.free(tidy);
        a.gpa.free(replaced);
        g.machine.done();
        hideHud(a);
        return;
    };
    const hp_copy = a.gpa.dupe(u8, hp) catch {
        std.heap.page_allocator.destroy(job);
        a.gpa.free(tidy);
        a.gpa.free(replaced);
        g.machine.done();
        hideHud(a);
        return;
    };
    job.* = .{
        .a = a,
        .tidy = tidy,
        .replaced = replaced,
        .helper_path = hp_copy,
        .target = tgt,
    };
    g.translation_in_flight = true;
    a.workers.start(a.io, runTranslateWorker, .{job}) catch {
        g.translation_in_flight = false;
        a.gpa.free(hp_copy);
        std.heap.page_allocator.destroy(job);
        g.machine.done();
        finalizeDelivery(a, tidy, replaced, "Translation unavailable (pasted original)");
        a.gpa.free(tidy);
        a.gpa.free(replaced);
    };
}

fn runTranslateWorker(job: *TranslateJob) void {
    const res = translate_mod.translate(job.a.gpa, job.a.io, job.helper_path, job.target, job.replaced);
    if (res) |translated| {
        job.out = translated;
    } else |err| switch (err) {
        error.PackNotInstalled => job.warn = "Install language pack in System Settings (pasted original)",
        error.Unsupported => job.warn = "Translation unsupported on this macOS (pasted original)",
        else => job.warn = "Translation unavailable (pasted original)",
    }
    job.a.workers.post(&job.message);
}

fn onTranslated(msg: *workers.Message, apply: bool) void {
    const job: *TranslateJob = @fieldParentPtr("message", msg);
    const a = job.a;
    defer {
        a.gpa.free(job.tidy);
        a.gpa.free(job.replaced);
        a.gpa.free(job.helper_path);
        if (job.out) |o| a.gpa.free(o);
        std.heap.page_allocator.destroy(job);
    }
    if (!apply) return;
    const g = &a.dictation.global;
    g.translation_in_flight = false;
    g.machine.done();
    const chosen = job.out orelse job.replaced;
    finalizeDelivery(a, job.tidy, chosen, job.warn);
}

const PackCheckJob = struct {
    a: *App,
    helper_path: []u8,
    target: translate_mod.Target,
    state: translate_mod.PackState = .unknown,
    message: workers.Message = .{ .finish = onPackChecked },
};

fn startPackCheck(a: *App, target: translate_mod.Target) void {
    const g = &a.dictation.global;
    const hp = g.helper_path orelse return;
    const job = std.heap.page_allocator.create(PackCheckJob) catch return;
    const hp_copy = a.gpa.dupe(u8, hp) catch {
        std.heap.page_allocator.destroy(job);
        return;
    };
    job.* = .{ .a = a, .helper_path = hp_copy, .target = target };
    g.pack_check_in_flight = true;
    a.workers.start(a.io, runPackCheckWorker, .{job}) catch {
        g.pack_check_in_flight = false;
        a.gpa.free(hp_copy);
        std.heap.page_allocator.destroy(job);
    };
}

fn runPackCheckWorker(job: *PackCheckJob) void {
    job.state = translate_mod.checkPack(job.a.gpa, job.a.io, job.helper_path, job.target);
    job.a.workers.post(&job.message);
}

fn onPackChecked(msg: *workers.Message, apply: bool) void {
    const job: *PackCheckJob = @fieldParentPtr("message", msg);
    const a = job.a;
    defer {
        a.gpa.free(job.helper_path);
        std.heap.page_allocator.destroy(job);
    }
    if (!apply) return;
    const g = &a.dictation.global;
    g.pack_check_in_flight = false;
    g.pack_target = job.target;
    g.pack_state = job.state;
    a.redraw();
}

/// Applies output formatting (lowercase, no-final-period, smooth join) and returns
/// an owned slice. Pure & testable across platforms.
pub fn formatOutput(
    gpa: std.mem.Allocator,
    raw: []const u8,
    replacements_spec: []const u8,
    do_lowercase: bool,
    no_final_period: bool,
    prev_text: []const u8,
    join_takes: bool,
) ![]u8 {
    const tidy = try text_mod.tidy(gpa, raw);
    defer gpa.free(tidy);
    if (tidy.len == 0) return gpa.dupe(u8, "");

    const rep_list = try text_mod.parseReplacements(gpa, replacements_spec);
    defer gpa.free(rep_list);
    const words = try text_mod.replace(gpa, tidy, rep_list);
    defer gpa.free(words);

    if (do_lowercase) text_mod.lowercase(words);
    const trimmed = if (no_final_period) text_mod.withoutFinalPeriod(words) else words;
    if (trimmed.len == 0) return gpa.dupe(u8, "");
    if (join_takes and prev_text.len > 0) {
        return text_mod.joined(gpa, prev_text, trimmed);
    }
    return gpa.dupe(u8, trimmed);
}

fn finalizeDelivery(a: *App, tidy_raw: []const u8, delivered_src: []const u8, warn: ?[]const u8) void {
    const g = &a.dictation.global;
    const buf = a.gpa.dupe(u8, delivered_src) catch return hideHud(a);
    defer a.gpa.free(buf);
    if (a.settings.get(.global_dictation_lowercase)) text_mod.lowercase(buf);
    const said = if (a.settings.get(.global_dictation_no_final_period)) text_mod.withoutFinalPeriod(buf) else buf;
    if (said.len == 0) return hideHud(a);

    const follows = a.settings.get(.global_dictation_join_takes) and g.untouched and g.tap.running() and g.last_text.len > 0;
    const out = if (follows)
        text_mod.joined(a.gpa, g.last_text, said) catch return hideHud(a)
    else
        a.gpa.dupe(u8, said) catch return hideHud(a);
    defer a.gpa.free(out);

    var pasted = false;
    if (comptime has_mac and !builtin.is_test) {
        if (!a.view.settings_open and a.selected != null and system_mac.frontmostAppIsSelf()) {
            @import("app_dictation.zig").insert(a, out);
            pasted = true;
        } else {
            pasted = deliverPaste(a, out, true);
        }
    }
    if (pasted) {
        g.untouched = true;
        g.pasted_ms = a.nowMs();
    }
    if (a.gpa.dupe(u8, said)) |copy| {
        a.gpa.free(g.last_text);
        g.last_text = copy;
    } else |_| {}

    const ms: u32 = @intCast(std.math.clamp(a.nowMs() - g.released_ms, 0, std.math.maxInt(u32)));
    const h = ensureHistory(a);
    if (h) |hist| {
        hist.add(.{
            .text = said,
            .raw = if (std.mem.eql(u8, tidy_raw, said)) "" else tidy_raw,
            .seconds = g.take_seconds,
            .ms = ms,
            .model = g.take_model_buf[0..g.take_model_len],
        }, @divFloor(a.nowMs(), 1000), retention(a).seconds());
        if (statsBackupDir(a).len > 0) saveStatsBackupNow(a);
    }
    a.redraw();

    if (warn) |w| {
        showNote(a, w, true);
    } else if (pasted) {
        hideHud(a);
    } else {
        showNote(a, "Copied: \u{2318}V to paste", false);
    }
}

fn deliverPaste(a: *App, words: []const u8, press: bool) bool {
    if (comptime !has_mac or builtin.is_test) return false;
    const g = &a.dictation.global;
    const can_press = press and system_mac.accessibility();
    if (can_press and a.settings.get(.global_dictation_restore_clipboard) and g.held_clipboard == null) {
        g.held_clipboard = nanoui.clipboard.readText(a.gpa) catch null;
    }
    nanoui.clipboard.writeText(words);
    g.clipboard_count = nanoui.clipboard.changeCount();
    if (!can_press) return false;
    system_mac.pressPaste();
    if (g.held_clipboard != null) nanoui.App.after(restore_delay_ms, a, restoreClipboardC);
    return true;
}

fn restoreClipboardC(ctx: ?*anyopaque) callconv(.c) void {
    const a: *App = @ptrCast(@alignCast(ctx orelse return));
    const g = &a.dictation.global;
    const held = g.held_clipboard orelse return;
    g.held_clipboard = null;
    defer a.gpa.free(held);
    if (nanoui.clipboard.changeCount() != g.clipboard_count) return;
    nanoui.clipboard.writeText(held);
}

fn onHotkey(ctx: *anyopaque, slot: hotkey_mac.Slot, down: bool) void {
    const a: *App = @ptrCast(@alignCast(ctx));
    switch (slot) {
        .dictate => applyAction(a, a.dictation.global.machine.key(down, a.nowMs())),
        .paste_last => if (down) pasteLast(a),
        .cancel => if (down) applyAction(a, a.dictation.global.machine.cancel()),
    }
}

fn onTapEvent(ctx: *anyopaque, ev: tap_mod.Event) void {
    const a: *App = @ptrCast(@alignCast(ctx));
    const g = &a.dictation.global;
    switch (ev) {
        .down => applyAction(a, g.machine.key(true, a.nowMs())),
        .up => applyAction(a, g.machine.key(false, a.nowMs())),
        .chord => applyAction(a, g.machine.cancel()),
        .lock => if (g.machine.lock()) {
            if (g.hud_window) |w| w.redraw();
        },
        .none => {},
    }
}

fn onTapTouched(ctx: *anyopaque) void {
    const a: *App = @ptrCast(@alignCast(ctx));
    const g = &a.dictation.global;
    if (a.nowMs() - g.pasted_ms >= 350) g.untouched = false;
}

fn nowMsC(ctx: *anyopaque) i64 {
    const a: *App = @ptrCast(@alignCast(ctx));
    return a.nowMs();
}

fn applyAction(a: *App, action: machine_mod.Action) void {
    switch (action) {
        .none => {},
        .start => beginTake(a),
        .finish => finishTake(a),
        .discard => cancelTake(a),
    }
}

fn beginTake(a: *App) void {
    if (comptime !has_mac or builtin.is_test) return;
    const g = &a.dictation.global;
    // Do not overlap with composer dictation.
    if (a.dictation.running != null or a.dictation.local.session != .off) {
        g.machine.failed();
        return;
    }
    const sel = resolveInstalledLocalModel(a) orelse {
        g.machine.failed();
        showNote(a, "Download a speech model in Settings", true);
        return;
    };
    const l = &a.dictation.local;
    const mic = l.micOf() orelse {
        g.machine.failed();
        showNote(a, "Mic unavailable", true);
        return;
    };
    switch (mic.status(mic.ctx)) {
        .granted => {},
        .denied => {
            g.machine.failed();
            showNote(a, "Allow Microphone in System Settings", true);
            return;
        },
        .unknown => {
            g.machine.failed();
            askMicrophonePermission(a);
            return;
        },
    }

    const folder_paths = models.Paths.init(a.gpa, l.root.?, sel.model) catch {
        g.machine.failed();
        return;
    };
    defer folder_paths.deinit(a.gpa);

    const e = @import("app_dictation.zig").ensureGlobalEngine(a, sel.provider, sel.model, folder_paths.folder) orelse {
        g.machine.failed();
        showNote(a, "Speech engine unavailable", true);
        return;
    };
    _ = e;

    const cap = l.captureOf() orelse {
        g.machine.failed();
        showNote(a, "Mic unavailable", true);
        return;
    };
    cap.start(cap.ctx) catch {
        g.machine.failed();
        showNote(a, "Mic unavailable", true);
        return;
    };

    const lbl = sel.provider.label();
    g.take_model_len = @min(lbl.len, g.take_model_buf.len);
    @memcpy(g.take_model_buf[0..g.take_model_len], lbl[0..g.take_model_len]);

    hotkey_mac.register(.cancel, 53, 0) catch {};
    if (a.settings.get(.global_dictation_sounds)) system_mac.playSound("Tink");

    g.hud.recorder = l.recorder;
    g.hud.machine = &g.machine;
    g.hud.gesture = shortcutChoice(a).alone() and g.tap.running();
    const tx_on = a.settings.get(.global_dictation_translate);
    const tgt = translateTarget(a);
    g.hud.target_badge = if (tx_on and tgt != .off) tgt.badge() else "";
    a.gpa.free(g.live_text);
    g.live_text = &.{};
    g.hud.live = "";
    showHud(a, .listening);
    beginLivePreview(a);
}

fn finishTake(a: *App) void {
    if (comptime !has_mac or builtin.is_test) return;
    const g = &a.dictation.global;
    hotkey_mac.unregister(.cancel);
    g.live_running = false;
    a.gpa.free(g.live_text);
    g.live_text = &.{};
    g.hud.live = "";

    const l = &a.dictation.local;
    const cap = l.captureOf() orelse {
        g.machine.done();
        hideHud(a);
        return;
    };
    const samples = cap.stop(cap.ctx, a.gpa);
    if (a.settings.get(.global_dictation_sounds)) system_mac.playSound("Pop");

    g.take_seconds = @as(f32, @floatFromInt(samples.len)) / @as(f32, @floatFromInt(local.sample_rate));
    if (!machine_mod.heard(samples)) {
        a.gpa.free(samples);
        g.machine.done();
        showNote(a, "No speech", false);
        return;
    }

    const e = l.engine orelse {
        a.gpa.free(samples);
        g.machine.done();
        showNote(a, "Speech engine unavailable", true);
        return;
    };

    g.seq +%= 1;
    if (g.seq == 0) g.seq = 1;
    g.active_take_id = take_flag | g.seq;
    g.released_ms = a.nowMs();
    showHud(a, .writing);
    e.transcribe(g.active_take_id, samples);
}

fn cancelTake(a: *App) void {
    if (comptime !has_mac or builtin.is_test) return;
    const g = &a.dictation.global;
    hotkey_mac.unregister(.cancel);
    g.live_running = false;
    a.gpa.free(g.live_text);
    g.live_text = &.{};
    g.hud.live = "";
    if (a.dictation.local.captureOf()) |cap| {
        const samples = cap.stop(cap.ctx, a.gpa);
        a.gpa.free(samples);
    }
    hideHud(a);
}

fn beginLivePreview(a: *App) void {
    const g = &a.dictation.global;
    if (g.live_running or !a.settings.get(.global_dictation_live_preview)) return;
    g.live_running = true;
    nanoui.App.after(live_every_ms, a, livePreviewTickC);
}

fn livePreviewTickC(ctx: ?*anyopaque) callconv(.c) void {
    const a: *App = @ptrCast(@alignCast(ctx orelse return));
    const g = &a.dictation.global;
    if (g.machine.phase != .recording or !a.settings.get(.global_dictation_live_preview)) {
        g.live_running = false;
        return;
    }
    if (a.dictation.local.engine) |e| {
        if (e.pending.load(.acquire) == 0 and e.status.load(.acquire) == .ready) {
            if (a.dictation.local.recorder) |rec| {
                if (rec.snapshot(a.gpa, live_window_samples)) |heard| {
                    if (heard.len >= live_min_samples) {
                        e.transcribe(live_bit | g.seq, heard);
                    } else {
                        a.gpa.free(heard);
                    }
                } else |_| {}
            }
        }
    }
    nanoui.App.after(live_every_ms, a, livePreviewTickC);
}

fn showHud(a: *App, state: hud_mod.Show) void {
    if (comptime !has_mac or builtin.is_test) return;
    const g = &a.dictation.global;
    g.note_seq +%= 1;
    g.hud.show = state;
    g.hud.bad = false;
    if (g.hud_window == null) {
        const napp = if (a.window) |w| w.app else return;
        g.hud_window = hud_mac.makeHud(napp, &g.hud) catch return;
    }
    if (g.hud_window) |w| {
        hud_mac.placeHud(w, a.settings.get(.global_dictation_hud_bottom));
        hud_mac.showHud(w);
        w.redraw();
    }
}

fn showNote(a: *App, text: []const u8, bad: bool) void {
    if (comptime !has_mac or builtin.is_test) return;
    const g = &a.dictation.global;
    g.note_seq +%= 1;
    const seq = g.note_seq;
    const n = @min(text.len, g.status_notice_buf.len);
    @memcpy(g.status_notice_buf[0..n], text[0..n]);
    g.status_notice_len = n;
    g.hud.show = .note;
    g.hud.note = g.status_notice_buf[0..n];
    g.hud.bad = bad;
    if (g.hud_window == null) {
        const napp = if (a.window) |w| w.app else return;
        g.hud_window = hud_mac.makeHud(napp, &g.hud) catch return;
    }
    if (g.hud_window) |w| {
        hud_mac.placeHud(w, a.settings.get(.global_dictation_hud_bottom));
        hud_mac.showHud(w);
        w.redraw();
    }
    if (bad and a.settings.get(.global_dictation_sounds)) system_mac.playSound("Basso");
    const HideCtx = struct {
        a: *App,
        seq: u64,
        fn run(ptr: ?*anyopaque) callconv(.c) void {
            const c: *@This() = @ptrCast(@alignCast(ptr orelse return));
            const app = c.a;
            const seq_expected = c.seq;
            std.heap.page_allocator.destroy(c);
            if (app.dictation.global.note_seq == seq_expected) hideHud(app);
        }
    };
    const hc = std.heap.page_allocator.create(HideCtx) catch return;
    hc.* = .{ .a = a, .seq = seq };
    nanoui.App.after(note_hold_ms, hc, HideCtx.run);
}

fn hideHud(a: *App) void {
    if (comptime !has_mac or builtin.is_test) return;
    const g = &a.dictation.global;
    g.hud.show = .hidden;
    if (g.hud_window) |w| w.hide();
}

fn ensureHelperResolved(a: *App) void {
    const g = &a.dictation.global;
    if (g.helper_probed) return;
    g.helper_probed = true;
    g.helper_path = translate_mod.resolveHelperPath(a.gpa, a.io);
}

fn recorderMicGranted(a: *App) bool {
    if (comptime !has_mac or builtin.is_test) return false;
    const mic = a.dictation.local.micOf() orelse return false;
    return mic.status(mic.ctx) == .granted;
}

fn setWarmMic(a: *App, on: bool) void {
    if (comptime !has_mac or builtin.is_test) return;
    const l = &a.dictation.local;
    if (on) {
        if (l.captureOf() == null) return;
        if (l.recorder) |r| r.setWarm(true) catch {};
    } else {
        if (l.recorder) |r| r.setWarm(false) catch {};
    }
}

test "app_dictation_global: result ID bitmasks never collide with composer take IDs" {
    try std.testing.expect(!ownsResultId(1));
    try std.testing.expect(!ownsResultId(999_999));
    try std.testing.expect(ownsResultId(live_bit | 1));
    try std.testing.expect(ownsResultId(take_flag | 1));
    try std.testing.expect((live_bit & take_flag) == 0);
}

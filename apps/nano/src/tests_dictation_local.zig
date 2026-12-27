//! On-device dictation through the App and its views: where a mic press
//! goes, what a take inserts, the captions, Settings › Agents' card in each
//! state, and the failures. Made-up samples and a canned model (`Echo`); no
//! microphone, no real weights, no network beyond loopback.
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const dictate = @import("app_dictation.zig");
const local = @import("dictation_local.zig");
const dl = @import("dictation_download.zig");
const models = @import("dictation_models.zig");
const card = @import("view_settings_dictation.zig");
const worker = @import("parakeet_worker.zig");
const parity_dir = @import("parity_options").vectors_dir;
const testing = std.testing;

/// Takes from a list of made-up samples instead of the microphone.
const FakeCapture = struct {
    samples: []const f32 = &.{},
    /// What `heard` reports while a take is on.
    heard_now: usize = 0,
    starts: u32 = 0,
    stops: u32 = 0,
    on: bool = false,
    fail_start: bool = false,

    fn capture(f: *FakeCapture) local.Capture {
        return .{ .ctx = f, .start = start, .stop = stop, .heard = heard, .level = level };
    }

    fn start(ctx: *anyopaque) anyerror!void {
        const f: *FakeCapture = @ptrCast(@alignCast(ctx));
        if (f.fail_start) return error.NoMicrophone;
        f.starts += 1;
        f.on = true;
    }

    fn stop(ctx: *anyopaque, gpa: std.mem.Allocator) []f32 {
        const f: *FakeCapture = @ptrCast(@alignCast(ctx));
        f.stops += 1;
        f.on = false;
        return gpa.dupe(f32, f.samples) catch &.{};
    }

    fn heard(ctx: *anyopaque) usize {
        const f: *FakeCapture = @ptrCast(@alignCast(ctx));
        return if (f.on) f.heard_now else 0;
    }

    fn level(_: *anyopaque) f32 {
        return 0.5;
    }
};

/// The microphone permission, as a test sets it; a question answered at once.
const FakeMic = struct {
    permission: local.Permission = .granted,
    /// How the question is answered.
    grant: bool = true,
    asked: u32 = 0,

    fn mic(f: *FakeMic) local.Mic {
        return .{ .ctx = f, .status = status, .ask = ask };
    }

    fn status(ctx: *anyopaque) local.Permission {
        const f: *FakeMic = @ptrCast(@alignCast(ctx));
        return f.permission;
    }

    fn ask(ctx: *anyopaque, answered: local.Answer) void {
        const f: *FakeMic = @ptrCast(@alignCast(ctx));
        f.asked += 1;
        f.permission = if (f.grant) .granted else .denied;
        answered.func(answered.ctx, f.grant);
    }
};

/// Two seconds of a made-up tone: speech, as far as the rules go.
var tone: [local.sample_rate * 2]f32 = undefined;
fn makeTone() []const f32 {
    for (&tone, 0..) |*s, i| s.* = 0.3 * @sin(@as(f32, @floatFromInt(i)) * 0.0785);
    return &tone;
}

const Fixture = struct {
    a: App,
    echo: local.Echo = .{},
    cap: FakeCapture = .{},
    mic: FakeMic = .{},

    /// The switch on, the model installed (as far as the App knows), the
    /// existing path also found: a press should still stay on this Mac.
    fn init(f: *Fixture) void {
        f.* = .{ .a = .init(testing.allocator, testing.io, 1) };
        f.a.offscreen = true;
        f.cap.samples = makeTone();
        const l = &f.a.dictation.local;
        l.backend = f.echo.backend();
        l.capture = f.cap.capture();
        l.mic = f.mic.mic();
        dictate.setProvider(&f.a, .parakeet);
        l.root = testing.allocator.dupe(u8, "/synthetic/data/models/dictation") catch null;
        l.installed = true;
        f.a.dictation.probed.store(1, .release);
    }

    fn deinit(f: *Fixture) void {
        f.a.deinit();
    }

    /// The engine's and the download's work done, and delivered.
    fn settle(f: *Fixture) void {
        dictate.settleLocal(&f.a);
    }
};

test "on-device dictation: with the switch on and the model here, a press dictates on this Mac, not the existing path" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    try testing.expectEqual(local.Route.local, dictate.routeFor(&f.a));
    try testing.expect(dictate.shown(&f.a));
    f.a.composer.set("Write  please");
    f.a.view.composer_caret = 6;

    dictate.toggle(&f.a);
    try testing.expect(f.a.dictation.running == null);
    try testing.expectEqual(dictate.Session.listening, f.a.dictation.local.session);
    try testing.expectEqual(@as(u32, 1), f.cap.starts);
    // Loaded on the first press, warmed with silence.
    try testing.expectEqualStrings("Loading speech model…", (dictate.caption(&f.a) orelse return error.Missing));
    f.settle();
    try testing.expectEqual(@as(u32, 1), f.echo.loads);
    try testing.expect(f.echo.warmed);
    try testing.expectEqualStrings("Listening — click the mic to stop", (dictate.caption(&f.a) orelse return error.Missing));

    dictate.toggle(&f.a);
    try testing.expectEqual(dictate.Session.transcribing, f.a.dictation.local.session);
    try testing.expectEqualStrings("Transcribing…", (dictate.caption(&f.a) orelse return error.Missing));
    f.settle();
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
    try testing.expectEqualStrings("Write synthetic words please", f.a.composer.text());
    try testing.expect(dictate.caption(&f.a) == null);
    try testing.expect(f.a.noticeText() == null);
    // The second take reuses the loaded model.
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqual(@as(u32, 1), f.echo.loads);
    try testing.expectEqual(@as(u32, 2), f.echo.takes);
}

test "on-device dictation: a take under 200 ms inserts nothing and says so" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.cap.samples = makeTone()[0 .. local.min_take_samples - 1];
    f.a.composer.set("Unchanged");
    _ = dictate.tick(&f.a, 50);
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqualStrings("Unchanged", f.a.composer.text());
    try testing.expectEqual(@as(u32, 0), f.echo.takes);
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
    try testing.expectEqualStrings("Didn't catch anything.", (dictate.caption(&f.a) orelse return error.Missing));
    // The caption goes after a few seconds, or at the next press.
    _ = dictate.tick(&f.a, 53);
    try testing.expect(dictate.caption(&f.a) == null);
}

test "on-device dictation: a silent take, or one the model hears nothing in, inserts nothing" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    const quiet: [local.sample_rate]f32 = @splat(0.001);
    f.cap.samples = &quiet;
    f.a.composer.set("Unchanged");
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqualStrings("Unchanged", f.a.composer.text());
    try testing.expectEqual(@as(u32, 0), f.echo.takes);
    try testing.expectEqualStrings("Didn't catch anything.", (dictate.caption(&f.a) orelse return error.Missing));

    f.cap.samples = makeTone();
    f.echo.answer = "  ";
    dictate.toggle(&f.a);
    try testing.expect(dictate.caption(&f.a) == null or !std.mem.eql(u8, (dictate.caption(&f.a) orelse return error.Missing), "Didn't catch anything."));
    f.settle();
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqual(@as(u32, 1), f.echo.takes);
    try testing.expectEqualStrings("Unchanged", f.a.composer.text());
    try testing.expectEqualStrings("Didn't catch anything.", (dictate.caption(&f.a) orelse return error.Missing));
}

test "on-device dictation: Parakeet without the model prompts in the composer, never the existing path" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.a.dictation.local.installed = false;
    try testing.expectEqual(local.Route.setup, dictate.routeFor(&f.a));
    try testing.expect(dictate.shown(&f.a));
    dictate.toggle(&f.a);
    try testing.expect(!f.a.view.settings_open);
    try testing.expect(f.a.noticeText() != null);
    try testing.expectEqual(@as(?App.NoticeAction, .download_dictation), f.a.noticeAction());
    try testing.expect(f.a.dictation.running == null);
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
    try testing.expectEqual(@as(u32, 0), f.cap.starts);
}

test "voice guidance: setup names the local model and explains that the prompt stays editable" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.mic.permission = .unknown;
    f.a.dictation.local.installed = false;

    const Case = struct { provider: local.Provider, model: []const u8, action: []const u8 };
    for ([_]Case{
        .{ .provider = .parakeet, .model = "Parakeet", .action = "Download (731 MB)" },
        .{ .provider = .cohere, .model = "Cohere", .action = "Download (472 MB)" },
        .{ .provider = .cohere_2b, .model = "Cohere", .action = "Download (2.4 GB)" },
    }) |case| {
        dictate.setProvider(&f.a, case.provider);
        try testing.expectEqual(local.Route.setup, dictate.routeFor(&f.a));
        const text = dictate.setupText(&f.a);
        try testing.expect(std.mem.indexOf(u8, text, case.model) != null);
        try testing.expectEqual(case.provider == .cohere_2b, std.mem.indexOf(u8, text, "2B") != null);
        try testing.expect(std.ascii.findIgnoreCase(text, "edit") != null);
        try testing.expect(std.ascii.findIgnoreCase(text, "on-device") != null or
            std.ascii.findIgnoreCase(text, "this Mac") != null or
            std.ascii.findIgnoreCase(text, "local") != null);
        try testing.expectEqualStrings(case.action, dictate.downloadButtonLabel(&f.a));

        dictate.toggle(&f.a);
        try testing.expectEqualStrings(text, f.a.noticeText() orelse return error.MissingSetup);
        try testing.expect(f.a.noticeLink() == null and f.a.view.last_opened_url == null);
        try testing.expect(f.a.dictation.local.download == null and f.a.dictation.running == null);
        try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
        try testing.expectEqual(@as(u32, 0), f.cap.starts);
        try testing.expectEqual(@as(u32, 0), f.mic.asked);
        f.a.clearNotice();
    }
}

test "voice guidance: a fresh Mac offers Nano and keeps the model size out of the explanation" {
    if (!local.supported) return error.SkipZigTest;
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    dictate.toggle(&a);
    try testing.expectEqual(local.Provider.cohere, dictate.currentProvider(&a));
    try testing.expectEqualStrings(models.cohere.id, a.dictation.local.model.id);
    const copy = a.noticeText() orelse return error.MissingSetup;
    try testing.expect(std.mem.indexOf(u8, copy, "Cohere Transcribe 2.0 Nano") != null);
    try testing.expect(std.mem.indexOf(u8, copy, "before sending") != null);
    try testing.expect(std.mem.indexOf(u8, copy, "MB") == null);
    try testing.expectEqualStrings("Download (472 MB)", dictate.downloadButtonLabel(&a));
    try testing.expect(a.dictation.local.download == null);
}

test "voice guidance: each Cohere model points to its own import files" {
    if (!local.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.dictation.local.root = try testing.allocator.dupe(u8, dir);
    for ([_]local.Provider{ .cohere, .cohere_2b, .parakeet }) |provider| {
        dictate.setProvider(&a, provider);
        dictate.importFolder(&a, dir);
        const reason = dictate.cardFailure(&a) orelse return error.MissingReason;
        try testing.expect(std.mem.indexOf(u8, reason, provider.model().?.file_name) != null);
        if (provider != .parakeet) {
            try testing.expect(std.mem.indexOf(u8, reason, models.config_name) != null);
            try testing.expect(std.ascii.findIgnoreCase(reason, "parakeet") == null);
        }
    }
}

test "voice guidance: switching speech models cannot pair an old description with a new download" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.a.dictation.local.installed = false;
    dictate.toggle(&f.a);
    try testing.expectEqual(@as(?App.NoticeAction, .download_dictation), f.a.noticeAction());

    // A still-visible offer must update as a unit. Dismissing it is also safe.
    dictate.setProvider(&f.a, .cohere_2b);
    if (f.a.noticeAction() != null) {
        try testing.expectEqualStrings(dictate.setupText(&f.a), f.a.noticeText() orelse return error.MissingSetup);
    }
    dictate.toggle(&f.a);
    try testing.expectEqualStrings(dictate.setupText(&f.a), f.a.noticeText() orelse return error.MissingSetup);
    try testing.expectEqualStrings("Download (2.4 GB)", dictate.downloadButtonLabel(&f.a));
    try testing.expect(f.a.dictation.local.download == null);
    dictate.setProvider(&f.a, .codex);
    try testing.expect(f.a.noticeAction() == null and f.a.noticeText() == null);
    try testing.expectEqual(local.Route.hosted, dictate.routeFor(&f.a));

    // If the model becomes available but permission is denied, only the
    // permission remedy applies, with no download left over.
    dictate.setProvider(&f.a, .parakeet);
    dictate.toggle(&f.a);
    f.a.dictation.local.installed = true;
    f.mic.permission = .denied;
    dictate.toggle(&f.a);
    try testing.expect(f.a.noticeAction() == null);
    try testing.expectEqualStrings("Open System Settings", (f.a.noticeLink() orelse return error.NoPermissionRemedy).label);
    try testing.expectEqual(@as(u32, 0), f.cap.starts);
}

test "on-device dictation: a model that won't load says so and nothing falls back to the existing path" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.echo.fail_load = true;
    f.a.composer.set("Unchanged");
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqualStrings("The speech model couldn't be loaded (SyntheticLoadFailure). Remove it in Settings → Agents and download it again.", (f.a.noticeText() orelse return error.Missing));
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
    // The microphone is closed, nothing was sent anywhere, nothing typed.
    try testing.expect(!f.cap.on);
    try testing.expect(f.a.dictation.running == null);
    try testing.expectEqualStrings("Unchanged", f.a.composer.text());
    try testing.expectEqual(local.Route.local, dictate.routeFor(&f.a));
}

test "on-device dictation: a refused microphone says how to allow it, with a link to System Settings" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.mic.permission = .denied;
    dictate.toggle(&f.a);
    try testing.expectEqualStrings("The microphone could not be opened. Check that CodeGraff may use it in System Settings.", (f.a.noticeText() orelse return error.Missing));
    const link = f.a.noticeLink() orelse return error.NoLink;
    try testing.expectEqualStrings("Open System Settings", link.label);
    try testing.expectEqualStrings("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone", link.url);
    try testing.expectEqual(@as(u32, 0), f.cap.starts);
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);

    // Never asked: the system's question first; a no is the same refusal.
    f.a.clearNotice();
    f.mic.permission = .unknown;
    f.mic.grant = false;
    dictate.toggle(&f.a);
    try testing.expectEqual(@as(u32, 1), f.mic.asked);
    try testing.expectEqual(@as(u32, 0), f.cap.starts);
    try testing.expect(f.a.noticeLink() != null);
    // A yes starts the take.
    f.a.clearNotice();
    f.mic.permission = .unknown;
    f.mic.grant = true;
    dictate.toggle(&f.a);
    try testing.expectEqual(@as(u32, 1), f.cap.starts);
    try testing.expectEqual(dictate.Session.listening, f.a.dictation.local.session);
    // Another notice drops the link.
    f.a.setNotice("Something else.");
    try testing.expect(f.a.noticeLink() == null);
}

test "on-device dictation: the model unloads after five minutes idle and loads again on the next press" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    _ = dictate.tick(&f.a, 100);
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqual(dictate.ModelState.ready, f.a.dictation.local.model_state);
    // The next wake is the unload's.
    try testing.expectEqual(@as(?f64, 400), dictate.tick(&f.a, 100));
    _ = dictate.tick(&f.a, 399.5);
    f.settle();
    try testing.expectEqual(@as(u32, 0), f.echo.unloads);
    _ = dictate.tick(&f.a, 400);
    f.settle();
    try testing.expectEqual(@as(u32, 1), f.echo.unloads);
    try testing.expectEqual(dictate.ModelState.unloaded, f.a.dictation.local.model_state);
    dictate.toggle(&f.a);
    try testing.expectEqualStrings("Loading speech model…", (dictate.caption(&f.a) orelse return error.Missing));
    f.settle();
    try testing.expectEqual(@as(u32, 2), f.echo.loads);
}

test "on-device dictation: a take stops by itself at two minutes" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    dictate.toggle(&f.a);
    f.settle();
    f.cap.heard_now = local.max_take_samples - 1;
    _ = dictate.tick(&f.a, 10);
    try testing.expectEqual(dictate.Session.listening, f.a.dictation.local.session);
    f.cap.heard_now = local.max_take_samples;
    _ = dictate.tick(&f.a, 11);
    try testing.expectEqual(dictate.Session.transcribing, f.a.dictation.local.session);
    f.settle();
    try testing.expectEqualStrings("synthetic words", f.a.composer.text());
}

test "on-device dictation: clicking the mic while transcribing cancels; the words don't arrive later" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.a.composer.set("Unchanged");
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    try testing.expectEqual(dictate.Session.transcribing, f.a.dictation.local.session);
    dictate.toggle(&f.a);
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
    f.settle();
    try testing.expectEqualStrings("Unchanged", f.a.composer.text());
}

test "on-device dictation: the mic shows wherever a press goes somewhere" {
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    const Case = struct { p: local.Provider, inst: bool, dl: bool, cli: bool, shown: bool };
    for ([_]Case{
        .{ .p = .parakeet, .inst = true, .dl = false, .cli = false, .shown = local.supported },
        .{ .p = .parakeet, .inst = false, .dl = false, .cli = false, .shown = local.supported },
        .{ .p = .parakeet, .inst = false, .dl = true, .cli = false, .shown = local.supported },
        .{ .p = .codex, .inst = true, .dl = false, .cli = false, .shown = false },
        .{ .p = .codex, .inst = false, .dl = false, .cli = true, .shown = true },
        .{ .p = .codex, .inst = false, .dl = false, .cli = false, .shown = false },
    }) |c| {
        dictate.setProvider(&f.a, c.p);
        f.a.dictation.local.installed = c.inst;
        f.a.dictation.local.phase = if (c.dl) .downloading else .idle;
        f.a.dictation.probed.store(if (c.cli) 1 else 2, .release);
        try testing.expectEqual(c.shown, dictate.shown(&f.a));
    }
}

test "on-device dictation: starting download under the killswitch refuses and stays idle" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    testing.allocator.free(f.a.dictation.local.root.?);
    f.a.dictation.local.root = try testing.allocator.dupe(u8, dir);
    f.a.dictation.local.installed = false;
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HARNESS_OFFLINE", "1");
    f.a.env = &env;

    dictate.startDownloadFromComposer(&f.a);
    try testing.expectEqual(local.Provider.parakeet, dictate.currentProvider(&f.a));
    try testing.expectEqualStrings("Speech model downloads are off because HARNESS_OFFLINE is on.", (f.a.noticeText() orelse return error.Missing));
    try testing.expectEqual(dl.Phase.idle, f.a.dictation.local.phase);
}

test "on-device dictation: downloading installs the model, provider survives a restart, and Remove model keeps Parakeet selected" {
    if (!local.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var settings_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const settings_path = try std.fmt.bufPrint(&settings_path_buf, "{s}/nano-ui-settings.json", .{dir});

    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.a.settings.path = try testing.allocator.dupe(u8, settings_path);
    testing.allocator.free(f.a.dictation.local.root.?);
    f.a.dictation.local.root = null;
    dictate.refreshLocal(&f.a);
    try testing.expect(f.a.dictation.local.root != null);
    try testing.expect(std.mem.endsWith(u8, f.a.dictation.local.root.?, "/models/dictation"));
    try testing.expect(!f.a.dictation.local.installed);

    // The model, served from loopback through the test's preparation.
    const Prep = struct {
        var url: []const u8 = "";
        fn prepare(d: *dl.Download) void {
            d.url = url;
            d.convert = copyConvert;
            d.free_space = plenty;
        }
        fn plenty(_: std.Io, _: []const u8) ?u64 {
            return 1 << 40;
        }
    };
    var syn = try SyntheticModel.make();
    defer syn.deinit();
    f.a.dictation.local.model = syn.pin();
    const server = try OneFile.start(syn.bytes);
    defer server.shutdown();
    var url_buf: [64]u8 = undefined;
    Prep.url = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/synthetic.gguf", .{server.port});
    f.a.dictation.local.prepare = Prep.prepare;

    dictate.startDownloadFromComposer(&f.a);
    f.settle();
    try testing.expectEqual(dl.Phase.installed, f.a.dictation.local.phase);
    try testing.expect(f.a.dictation.local.installed);
    try testing.expectEqual(local.Route.local, dictate.routeFor(&f.a));

    // A restart: Parakeet default + installed model are both still there,
    // and an explicit switch to Codex survives reload.
    {
        var b: App = .init(testing.allocator, testing.io, 1);
        defer b.deinit();
        b.settings.path = try testing.allocator.dupe(u8, settings_path);
        b.settings.load();
        dictate.refreshLocal(&b);
        b.dictation.local.model = syn.pin();
        dictate.refreshLocal(&b);
        try testing.expectEqual(local.Provider.parakeet, dictate.currentProvider(&b));
        try testing.expect(b.dictation.local.installed);
    }

    dictate.removeModel(&f.a);
    try testing.expect(!f.a.dictation.local.installed);
    try testing.expectEqual(local.Provider.parakeet, dictate.currentProvider(&f.a));
    var folder_buf: [std.fs.max_path_bytes]u8 = undefined;
    const folder = try std.fmt.bufPrint(&folder_buf, "{s}/{s}", .{ f.a.dictation.local.root.?, syn.pin().id });
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, folder, .{}));
}

/// The made-up model the App-level download fetches.
const SyntheticModel = struct {
    bytes: []u8,
    sha: [64]u8 = undefined,

    fn make() !SyntheticModel {
        const bytes = try testing.allocator.alloc(u8, 64 * 1024);
        for (bytes, 0..) |*b, i| b.* = @truncate(i *% 131 +% 7);
        var s: SyntheticModel = .{ .bytes = bytes };
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        s.sha = std.fmt.bytesToHex(digest, .lower);
        return s;
    }

    fn pin(s: *const SyntheticModel) models.Model {
        return .{
            .id = "synthetic-speech",
            .title = "Synthetic speech",
            .file_name = "synthetic-speech.gguf",
            .url = "https://example.invalid/synthetic-speech.gguf",
            .sha256 = &s.sha,
            .bytes = s.bytes.len,
            .converted_bytes = s.bytes.len + 64,
            .weights_sha256 = &s.sha,
            .config_sha256 = "",
        };
    }

    fn deinit(s: *SyntheticModel) void {
        testing.allocator.free(s.bytes);
    }
};

fn copyConvert(gpa: std.mem.Allocator, io: std.Io, gguf_path: []const u8, out_dir: []const u8) anyerror!void {
    const data = try std.Io.Dir.cwd().readFileAlloc(io, gguf_path, gpa, .limited(1 << 24));
    defer gpa.free(data);
    try std.Io.Dir.cwd().createDirPath(io, out_dir);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/" ++ models.weights_name, .{out_dir}), .data = data });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/" ++ models.config_name, .{out_dir}), .data = "{}" });
}

/// A loopback server answering every request with the one file.
const OneFile = struct {
    server: std.Io.net.Server,
    port: u16 = 0,
    body: []const u8,
    thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    exited: std.Io.Event = .unset,

    fn start(body: []const u8) !*OneFile {
        const s = try testing.allocator.create(OneFile);
        const addr = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
        s.* = .{ .server = try addr.listen(testing.io, .{ .reuse_address = true }), .body = body };
        s.port = s.server.socket.address.getPort();
        s.thread = try std.Thread.spawn(.{}, run, .{s});
        return s;
    }

    fn run(s: *OneFile) void {
        defer s.exited.set(testing.io);
        while (!s.stop.load(.acquire)) {
            var stream = s.server.accept(testing.io) catch return;
            defer stream.close(testing.io);
            if (s.stop.load(.acquire)) return;
            var rbuf: [4096]u8 = undefined;
            var wbuf: [4096]u8 = undefined;
            var rd = std.Io.net.Stream.Reader.init(stream, testing.io, &rbuf);
            var wr = std.Io.net.Stream.Writer.init(stream, testing.io, &wbuf);
            while (true) {
                const line = rd.interface.takeDelimiterInclusive('\n') catch break;
                if (std.mem.trim(u8, line, "\r\n").len == 0) break;
            }
            wr.interface.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{s.body.len}) catch continue;
            wr.interface.writeAll(s.body) catch continue;
            wr.interface.flush() catch {};
        }
    }

    fn shutdown(s: *OneFile) void {
        s.stop.store(true, .release);
        if (s.thread) |t| @import("test_server_stop.zig").stopAcceptLoop(testing.io, s.port, &s.exited, t);
        s.server.deinit(testing.io);
        testing.allocator.destroy(s);
    }
};

// The card (Settings › Agents) and the captions, drawn.

const Page = struct {
    a: App,
    t: ui.Tester,

    fn open(p: *Page, dark: bool) !void {
        theme.registerFonts();
        p.a = .init(testing.allocator, testing.io, 1);
        p.a.offscreen = true;
        p.a.dark = dark;
        p.a.view.settings_open = true;
        p.a.settings.setSection(.harnesses);
    }

    fn draw(p: *Page) !void {
        try p.t.init(testing.allocator, .init(&p.a, @import("view.zig").view), .{ .width = 1120, .height = 1600, .dark = p.a.dark orelse false, .theme = theme.ui(p.a.dark orelse false) });
        p.t.settle(1);
    }

    fn deinit(p: *Page) void {
        p.t.deinit();
        p.a.deinit();
    }
};

const title = "Transcription";
test "voice guidance: settings puts both Cohere models first and binds each to its own download" {
    if (!local.supported) return error.SkipZigTest;
    var p: Page = undefined;
    try p.open(false);
    try p.draw();
    defer p.deinit();
    const nano = p.t.findText(local.Provider.cohere.label()) orelse return error.MissingNano;
    const large = p.t.findText(local.Provider.cohere_2b.label()) orelse return error.Missing2B;
    const other = p.t.findText(local.Provider.parakeet.label()) orelse return error.MissingOther;
    try testing.expect(nano.x < large.x and large.x < other.x);
    try testing.expect(p.t.hasText("Download (472 MB)"));
    try p.t.clickText(local.Provider.cohere_2b.label());
    p.t.settle(0.3);
    try testing.expect(p.t.hasText("Download (2.4 GB)"));
    try testing.expectEqualStrings(models.cohere_2b.id, p.a.dictation.local.model.id);
}

const licence_line = "Speech model: NVIDIA Parakeet Unified English 0.6B, licensed by NVIDIA Corporation under the NVIDIA Open Model License.";

test "on-device dictation: the card, not downloaded, offers Download (731 MB) and Choose folder…" {
    if (!local.supported) return error.SkipZigTest;
    var p: Page = undefined;
    try p.open(false);
    dictate.setProvider(&p.a, .parakeet);
    try p.draw();
    defer p.deinit();
    try testing.expect(p.t.hasText(title));
    try testing.expect(p.t.hasText("Parakeet (On-device)"));
    try testing.expect(p.t.hasText("Codex voice"));
    try testing.expect(p.t.hasText("Not downloaded"));
    try testing.expect(p.t.hasText("Download (731 MB)"));
    try testing.expect(p.t.hasText("Choose folder…"));
    try testing.expect(p.t.hasText(licence_line));
    try testing.expect(!p.t.hasText("Ready"));
}

test "on-device dictation: the card while downloading shows how far, and Cancel" {
    if (!local.supported) return error.SkipZigTest;
    var p: Page = undefined;
    try p.open(true);
    dictate.setProvider(&p.a, .parakeet);
    p.a.dictation.local.phase = .downloading;
    p.a.dictation.local.part_bytes = 365_678_784;
    try p.draw();
    defer p.deinit();
    try testing.expect(p.t.hasText("Downloading"));
    try testing.expect(p.t.hasText("Downloading speech model… 366 of 731 MB"));
    try testing.expect(p.t.hasText("Cancel"));
    try testing.expect(!p.t.hasText("Choose folder…"));
    try testing.expect(!p.t.hasText("Not downloaded"));
}

test "on-device dictation: the card while the download is checked or prepared still reads Downloading" {
    if (!local.supported) return error.SkipZigTest;
    for ([_]dl.Phase{ .checking, .installing }, [_][]const u8{ "Checking the speech model…", "Preparing the speech model…" }) |phase, note| {
        var p: Page = undefined;
        try p.open(false);
        dictate.setProvider(&p.a, .parakeet);
        p.a.dictation.local.phase = phase;
        p.a.dictation.local.part_bytes = 731_357_568;
        try p.draw();
        defer p.deinit();
        try testing.expect(p.t.hasText("Downloading"));
        try testing.expect(p.t.hasText(note));
        try testing.expect(!p.t.hasText("Ready"));
        try testing.expect(!p.t.hasText("Cancel"));
    }
}

test "on-device dictation: the card, paused, offers Resume and Remove" {
    if (!local.supported) return error.SkipZigTest;
    var p: Page = undefined;
    try p.open(false);
    dictate.setProvider(&p.a, .parakeet);
    p.a.dictation.local.phase = .paused;
    p.a.dictation.local.part_bytes = 365_678_784;
    try p.draw();
    defer p.deinit();
    try testing.expect(p.t.hasText("Paused"));
    try testing.expect(p.t.hasText("Download paused at 366 of 731 MB."));
    try testing.expect(p.t.hasText("Resume"));
    try testing.expect(p.t.hasText("Remove"));
    try testing.expect(!p.t.hasText("Downloading speech model… 366 of 731 MB"));
}

test "on-device dictation: the card, ready, says when the model loads and offers Remove model" {
    if (!local.supported) return error.SkipZigTest;
    var p: Page = undefined;
    try p.open(true);
    dictate.setProvider(&p.a, .parakeet);
    p.a.dictation.local.installed = true;
    p.a.dictation.local.phase = .installed;
    try p.draw();
    defer p.deinit();
    try testing.expect(p.t.hasText("Ready"));
    try testing.expect(p.t.hasText("Loads when you first dictate and unloads after 5 minutes idle."));
    try testing.expect(p.t.hasText("Remove model"));
    try testing.expect(!p.t.hasText("Choose folder…"));
    try testing.expect(!p.t.hasText("Downloading"));
}

test "on-device dictation: the card, Codex selected with the model here, offers Remove model and no download" {
    if (!local.supported) return error.SkipZigTest;
    var p: Page = undefined;
    try p.open(false);
    dictate.setProvider(&p.a, .codex);
    p.a.dictation.local.installed = true;
    try p.draw();
    defer p.deinit();
    try testing.expect(p.t.hasText("Remove model"));
    try testing.expect(!p.t.hasText("Download (731 MB)"));
    try testing.expect(!p.t.hasText("Ready"));
}

test "on-device dictation: each failure on the card names what failed and offers only what helps" {
    if (!local.supported) return error.SkipZigTest;
    const Case = struct { phase: dl.Phase, refusal: []const u8 = "", part: u64 = 0, text: []const u8, has: []const []const u8, lacks: []const []const u8 };
    const cases = [_]Case{
        .{ .phase = .failed_check, .text = "The download failed its check and was deleted.", .has = &.{"Download again"}, .lacks = &.{ "Resume", "Ready" } },
        .{ .phase = .not_found, .text = dl.not_found_text, .has = &.{}, .lacks = &.{ "Resume", "Download again", "Ready" } },
        .{ .phase = .failed_install, .part = 731_357_568, .text = "The speech model couldn't be prepared (SyntheticConvertFailure).", .has = &.{"Remove"}, .lacks = &.{ "Resume", "Ready" } },
        .{ .phase = .wrong_copy, .text = dl.wrong_copy_text, .has = &.{"Choose folder…"}, .lacks = &.{"Ready"} },
        .{ .phase = .idle, .refusal = "Not enough free space: the speech model needs 1508 MB and 120 MB is free.", .text = "Not enough free space: the speech model needs 1508 MB and 120 MB is free.", .has = &.{}, .lacks = &.{ "Resume", "Ready" } },
        .{ .phase = .idle, .refusal = "Speech model downloads are off because DO_NOT_TRACK is on.", .text = "Speech model downloads are off because DO_NOT_TRACK is on.", .has = &.{}, .lacks = &.{ "Resume", "Download again", "Ready" } },
    };
    for (cases) |c| {
        var p: Page = undefined;
        try p.open(false);
        dictate.setProvider(&p.a, .parakeet);
        p.a.dictation.local.phase = c.phase;
        p.a.dictation.local.part_bytes = c.part;
        if (c.phase == .failed_install) dictate.setFailureDetail(&p.a, "SyntheticConvertFailure");
        if (c.refusal.len > 0) dictate.setCardFailure(&p.a, c.refusal);
        try p.draw();
        defer p.deinit();
        if (!p.t.hasText(c.text)) {
            std.debug.print("{t}: missing \"{s}\"\n", .{ c.phase, c.text });
            return error.MissingFailureText;
        }
        for (c.has) |label| if (!p.t.hasText(label)) {
            std.debug.print("{t}: missing {s}\n", .{ c.phase, label });
            return error.MissingRemedy;
        };
        for (c.lacks) |label| if (p.t.hasText(label)) {
            std.debug.print("{t}: offers {s}\n", .{ c.phase, label });
            return error.WrongRemedy;
        };
    }
}

test "on-device dictation: Remove model on the card deletes the model and keeps Parakeet selected" {
    if (!local.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var p: Page = undefined;
    try p.open(false);
    p.a.dictation.local.root = try testing.allocator.dupe(u8, dir);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const folder = try std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir, models.parakeet.id });
    try std.Io.Dir.cwd().createDirPath(testing.io, folder);
    dictate.setProvider(&p.a, .parakeet);
    p.a.dictation.local.installed = true;
    p.a.dictation.local.phase = .installed;
    try p.draw();
    defer p.deinit();
    try p.t.clickText("Remove model");
    p.t.settle(1);
    try testing.expectEqual(local.Provider.parakeet, dictate.currentProvider(&p.a));
    try testing.expect(!p.a.dictation.local.installed);
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, folder, .{}));
    try testing.expect(p.t.hasText("Not downloaded"));
    try testing.expect(p.t.hasText("Download (731 MB)"));
}

test "on-device dictation: the composer's captions say what the mic is doing" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    const l = &f.a.dictation.local;
    l.session = .listening;
    l.model_state = .loading;
    try testing.expectEqualStrings("Loading speech model…", (dictate.caption(&f.a) orelse return error.Missing));
    l.model_state = .ready;
    try testing.expectEqualStrings("Listening — click the mic to stop", (dictate.caption(&f.a) orelse return error.Missing));
    l.session = .transcribing;
    try testing.expectEqualStrings("Transcribing…", (dictate.caption(&f.a) orelse return error.Missing));
    l.session = .off;
    try testing.expect(dictate.caption(&f.a) == null);
    l.nothing_until = 1e9;
    try testing.expectEqualStrings("Didn't catch anything.", (dictate.caption(&f.a) orelse return error.Missing));
}

test "on-device dictation: the composer draws the caption over the field and the mic as listening" {
    if (!local.supported) return error.SkipZigTest;
    theme.registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.account.scope = .local;
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-project","deviceId":"synthetic-device","path":"/work/synthetic-notes","gitDetected":false}]
    , .{});
    defer spaces.deinit();
    try a.spaces.replace(spaces.value);
    dictate.setProvider(&a, .parakeet);
    a.dictation.local.installed = true;
    a.dictation.local.session = .listening;
    a.dictation.local.model_state = .ready;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 780, .theme = theme.ui(false) });
    defer t.deinit();
    t.settle(1);
    try testing.expect(t.hasText("Listening — click the mic to stop"));
    a.dictation.local.session = .transcribing;
    t.settle(1);
    try testing.expect(t.hasText("Transcribing…"));
    try testing.expect(!t.hasText("Listening — click the mic to stop"));
}

test "on-device dictation: the card's picker, pill and remedies follow the state (rules)" {
    const total = models.parakeet.bytes;
    var buf: [256]u8 = undefined;
    const not_dl = card.describe(&buf, .{ .provider = .parakeet, .installed = false, .phase = .idle, .part_bytes = 0, .total_bytes = total });
    try testing.expectEqual(local.Provider.parakeet, not_dl.provider);
    try testing.expectEqualStrings("Not downloaded", (not_dl.pill orelse return error.Missing));
    try testing.expect(not_dl.has(.download));
    try testing.expect(not_dl.has(.choose_folder));

    const going = card.describe(&buf, .{ .provider = .parakeet, .installed = false, .phase = .downloading, .part_bytes = 365_678_784, .total_bytes = total });
    try testing.expectEqual(local.Provider.parakeet, going.provider);
    try testing.expectEqualStrings("Downloading", (going.pill orelse return error.Missing));
    try testing.expect(going.has(.cancel));
    try testing.expect(!going.has(.choose_folder));

    const ready = card.describe(&buf, .{ .provider = .parakeet, .installed = true, .phase = .installed, .part_bytes = 0, .total_bytes = total });
    try testing.expectEqualStrings("Ready", (ready.pill orelse return error.Missing));
    try testing.expect(ready.has(.remove_model));
    try testing.expect(!ready.has(.cancel));

    // Installed beats a stale phase: Ready is only ever shown for a verified model.
    const not_ready = card.describe(&buf, .{ .provider = .parakeet, .installed = false, .phase = .installed, .part_bytes = 0, .total_bytes = total });
    try testing.expect(not_ready.pill == null or !std.mem.eql(u8, not_ready.pill.?, "Ready"));
}

// Breaker: mutants that survived the tests above, and defects found by attack.

/// Points the fixture's model folder at `dir`.
fn useRoot(f: *Fixture, dir: []const u8) !void {
    if (f.a.dictation.local.root) |r| testing.allocator.free(r);
    f.a.dictation.local.root = try testing.allocator.dupe(u8, dir);
}

test "on-device dictation: words from a cancelled take never land in the next one" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.echo.answer = "stale words";
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    // Transcribed, not yet delivered, when the click cancels it.
    const e = f.a.dictation.local.engine orelse return error.NoEngine;
    e.waitIdle();
    dictate.toggle(&f.a);
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
    f.echo.answer = "fresh words";
    dictate.toggle(&f.a);
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqualStrings("fresh words", f.a.composer.text());
}

test "on-device dictation: switching to Codex mid-take closes the microphone and types nothing" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.a.composer.set("Unchanged");
    dictate.toggle(&f.a);
    f.settle();
    try testing.expect(f.cap.on);
    dictate.setProvider(&f.a, .codex);
    try testing.expect(!f.cap.on);
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
    f.settle();
    try testing.expectEqualStrings("Unchanged", f.a.composer.text());
    try testing.expectEqual(@as(u32, 0), f.echo.takes);
}

test "on-device dictation: switching to Parakeet with the model here starts no download" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    dictate.setProvider(&f.a, .codex);
    // Nothing may be fetched; under the killswitch a download would refuse.
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HARNESS_OFFLINE", "1");
    f.a.env = &env;
    dictate.setProvider(&f.a, .parakeet);
    try testing.expectEqual(local.Provider.parakeet, dictate.currentProvider(&f.a));
    try testing.expect(dictate.cardFailure(&f.a) == null);
    try testing.expect(f.a.dictation.local.download == null);
}

test "on-device dictation: an empty download left by an earlier session doesn't read as paused" {
    if (!local.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    try useRoot(&f, dir);
    f.a.dictation.local.installed = false;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/{s}.gguf.part", .{ dir, models.parakeet.id }), .data = "" });
    dictate.refreshLocal(&f.a);
    try testing.expectEqual(dl.Phase.idle, f.a.dictation.local.phase);
}

test "on-device dictation: a press while the idle unload is on its way loads the model again and hears the take" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    _ = dictate.tick(&f.a, 100);
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    f.settle();
    // The unload is queued, its news not yet delivered, when the mic is pressed.
    _ = dictate.tick(&f.a, 400);
    f.a.composer.set("");
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqualStrings("synthetic words", f.a.composer.text());
    try testing.expect(f.a.noticeText() == null);
    try testing.expectEqual(@as(u32, 2), f.echo.loads);
}

test "on-device dictation: a press while the idle unload is on its way still lets the model unload after five idle minutes" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    _ = dictate.tick(&f.a, 100);
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    f.settle();
    _ = dictate.tick(&f.a, 400);
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqual(@as(u32, 1), f.echo.unloads);
    // Five minutes after that take.
    _ = dictate.tick(&f.a, 700);
    f.settle();
    try testing.expectEqual(@as(u32, 2), f.echo.unloads);
    try testing.expectEqual(dictate.ModelState.unloaded, f.a.dictation.local.model_state);
}

test "on-device dictation: \"Didn't catch anything.\" stays the full three seconds" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.cap.samples = makeTone()[0 .. local.min_take_samples - 1];
    _ = dictate.tick(&f.a, 50);
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    f.settle();
    _ = dictate.tick(&f.a, 52.9);
    try testing.expectEqualStrings("Didn't catch anything.", (dictate.caption(&f.a) orelse return error.Missing));
    _ = dictate.tick(&f.a, 53);
    try testing.expect(dictate.caption(&f.a) == null);
}

/// A microphone question the test answers when it chooses.
const LaterMic = struct {
    asked: u32 = 0,
    pending: ?local.Answer = null,

    fn mic(m: *LaterMic) local.Mic {
        return .{ .ctx = m, .status = status, .ask = ask };
    }

    fn status(_: *anyopaque) local.Permission {
        return .unknown;
    }

    fn ask(ctx: *anyopaque, answered: local.Answer) void {
        const m: *LaterMic = @ptrCast(@alignCast(ctx));
        m.asked += 1;
        m.pending = answered;
    }
};

test "on-device dictation: a microphone yes that comes after switching to Codex starts no take" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    var later: LaterMic = .{};
    f.a.dictation.local.mic = later.mic();
    dictate.toggle(&f.a);
    try testing.expectEqual(@as(u32, 1), later.asked);
    const answer = later.pending orelse return error.NotAsked;
    // While the system's question is up, the user switches to Codex.
    dictate.setProvider(&f.a, .codex);
    answer.func(answer.ctx, true);
    try testing.expectEqual(@as(u32, 0), f.cap.starts);
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
    f.settle();
    try testing.expectEqual(@as(u32, 0), f.echo.loads);
}

var install_gate: std.Io.Event = .unset;

/// `copyConvert`, held until the test opens the gate.
fn gatedConvert(gpa: std.mem.Allocator, io: std.Io, gguf_path: []const u8, out_dir: []const u8) anyerror!void {
    install_gate.waitUncancelable(io);
    return copyConvert(gpa, io, gguf_path, out_dir);
}

const GatedPrep = struct {
    fn prepare(d: *dl.Download) void {
        d.convert = gatedConvert;
        d.free_space = plenty;
    }
    fn plenty(_: std.Io, _: []const u8) ?u64 {
        return 1 << 40;
    }
};

/// A folder of the person's with the synthetic model's published file in it.
fn ownCopy(tmp: *testing.TmpDir, syn: *const SyntheticModel, buf: []u8) ![]const u8 {
    const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(folder);
    var file_buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&file_buf, "{s}/synthetic-speech.gguf", .{folder}), .data = syn.bytes });
    return std.fmt.bufPrint(buf, "{s}", .{folder});
}

test "on-device dictation: switching to Codex while a chosen copy installs keeps Codex" {
    if (!local.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var own = testing.tmpDir(.{});
    defer own.cleanup();
    var syn = try SyntheticModel.make();
    defer syn.deinit();
    var folder_buf: [std.fs.max_path_bytes]u8 = undefined;
    const folder = try ownCopy(&own, &syn, &folder_buf);

    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    try useRoot(&f, dir);
    f.a.dictation.local.installed = false;
    f.a.dictation.local.model = syn.pin();
    f.a.dictation.local.prepare = CopyPrep.prepare;
    dictate.importFolder(&f.a, folder);
    dictate.setProvider(&f.a, .codex);
    f.settle();
    try testing.expect(f.a.dictation.local.installed);
    try testing.expectEqual(local.Provider.codex, dictate.currentProvider(&f.a));
}

const CopyPrep = struct {
    fn prepare(d: *dl.Download) void {
        d.convert = copyConvert;
        d.free_space = GatedPrep.plenty;
    }
};

test "on-device dictation: switching back to Parakeet while a chosen copy installs keeps Parakeet" {
    if (!local.supported) return error.SkipZigTest;
    install_gate = .unset;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var own = testing.tmpDir(.{});
    defer own.cleanup();
    var syn = try SyntheticModel.make();
    defer syn.deinit();
    var folder_buf: [std.fs.max_path_bytes]u8 = undefined;
    const folder = try ownCopy(&own, &syn, &folder_buf);

    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    // Opened before the fixture is torn down, whatever fails first.
    defer install_gate.set(testing.io);
    try useRoot(&f, dir);
    f.a.dictation.local.installed = false;
    f.a.dictation.local.model = syn.pin();
    f.a.dictation.local.prepare = GatedPrep.prepare;
    dictate.importFolder(&f.a, folder);
    dictate.setProvider(&f.a, .codex);
    dictate.setProvider(&f.a, .parakeet);
    install_gate.set(testing.io);
    f.settle();
    try testing.expect(f.a.dictation.local.installed);
    try testing.expectEqual(local.Provider.parakeet, dictate.currentProvider(&f.a));
    try testing.expect(dictate.cardFailure(&f.a) == null);
}

test "on-device dictation: a whole download left beside an installed model is deleted at the next look" {
    if (!local.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var syn = try SyntheticModel.make();
    defer syn.deinit();
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    try useRoot(&f, dir);
    f.a.dictation.local.model = syn.pin();
    f.a.dictation.local.installed = false;
    // A crash after the rename, before the download was deleted.
    const p = try models.Paths.init(testing.allocator, dir, syn.pin());
    defer p.deinit(testing.allocator);
    try copyConvert(testing.allocator, testing.io, "/dev/null", p.folder);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    var text: [256]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/" ++ models.marker_name, .{p.folder}), .data = try models.formatMarker(&text, .{ .sha256 = &syn.sha, .weights_bytes = 0, .config_bytes = 2, .engine = models.engine_tag }) });
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = p.part, .data = syn.bytes });
    dictate.refreshLocal(&f.a);
    try testing.expect(f.a.dictation.local.installed);
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, p.part, .{}));
}

test "on-device dictation: the card's rules for a paused download under Codex, a gone file with a part, and a copy installing over a model" {
    const total = models.parakeet.bytes;
    var buf: [256]u8 = undefined;
    // Paused under Codex: no pill, still Resume and Remove.
    const paused_codex = card.describe(&buf, .{ .provider = .codex, .installed = false, .phase = .paused, .part_bytes = 1_000_000, .total_bytes = total });
    try testing.expect(paused_codex.pill == null);
    try testing.expect(paused_codex.has(.resume_download));
    try testing.expect(paused_codex.has(.remove));
    // Gone from its address with part of it here: Remove deletes what came.
    const gone = card.describe(&buf, .{ .provider = .parakeet, .installed = false, .phase = .not_found, .part_bytes = 1_000_000, .total_bytes = total });
    try testing.expect(gone.has(.remove));
    try testing.expect(!gone.has(.resume_download));
    // Still installing over a model that is here: Downloading, not Ready.
    const over = card.describe(&buf, .{ .provider = .parakeet, .installed = true, .phase = .installing, .part_bytes = total, .total_bytes = total });
    try testing.expectEqualStrings("Downloading", (over.pill orelse return error.Missing));
}

// Parakeet transcription picker: shared parity vectors, default picker,
// composer download prompt, settings card, and headless worker protocol.

test "parakeet transcription picker: parity transcription.json matches catalog, provider, route and marker rules" {
    var ar: std.heap.ArenaAllocator = .init(testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const path = try std.fs.path.join(a, &.{ parity_dir, "transcription.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(4 << 20));
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
    const root = v.object;

    // Catalog pin.
    const cat = root.get("catalog").?.object;
    try testing.expectEqualStrings(cat.get("modelId").?.string, models.parakeet.id);
    try testing.expectEqualStrings(cat.get("title").?.string, models.parakeet.title);
    try testing.expectEqualStrings(cat.get("fileName").?.string, models.parakeet.file_name);
    try testing.expectEqualStrings(cat.get("sha256").?.string, models.parakeet.sha256);
    try testing.expectEqual(@as(u64, @intCast(cat.get("bytes").?.integer)), models.parakeet.bytes);
    try testing.expectEqual(@as(u64, @intCast(cat.get("convertedBytes").?.integer)), models.parakeet.converted_bytes);
    try testing.expectEqualStrings(cat.get("engineTag").?.string, models.engine_tag);

    const cohere_cat = root.get("cohereCatalog").?.object;
    try testing.expectEqualStrings(cohere_cat.get("modelId").?.string, models.cohere.id);
    try testing.expectEqualStrings(cohere_cat.get("title").?.string, models.cohere.title);
    try testing.expectEqualStrings(cohere_cat.get("fileName").?.string, models.cohere.file_name);
    try testing.expectEqualStrings(cohere_cat.get("sha256").?.string, models.cohere.sha256);
    try testing.expectEqual(@as(u64, @intCast(cohere_cat.get("bytes").?.integer)), models.cohere.bytes);
    try testing.expectEqual(@as(u64, @intCast(cohere_cat.get("convertedBytes").?.integer)), models.cohere.converted_bytes);
    try testing.expectEqualStrings(cohere_cat.get("engineTag").?.string, models.cohere.engineTag());

    const cohere_2b_cat = root.get("cohere2BCatalog").?.object;
    try testing.expectEqualStrings(cohere_2b_cat.get("modelId").?.string, models.cohere_2b.id);
    try testing.expectEqualStrings(cohere_2b_cat.get("title").?.string, models.cohere_2b.title);
    try testing.expectEqualStrings(cohere_2b_cat.get("fileName").?.string, models.cohere_2b.file_name);
    try testing.expectEqualStrings(cohere_2b_cat.get("sha256").?.string, models.cohere_2b.sha256);
    try testing.expectEqual(@as(u64, @intCast(cohere_2b_cat.get("bytes").?.integer)), models.cohere_2b.bytes);
    try testing.expectEqual(@as(u64, @intCast(cohere_2b_cat.get("convertedBytes").?.integer)), models.cohere_2b.converted_bytes);
    try testing.expectEqualStrings(cohere_2b_cat.get("engineTag").?.string, models.cohere_2b.engineTag());

    // Audio limits.
    const lim = root.get("audioLimits").?.object;
    try testing.expectEqual(@as(usize, @intCast(lim.get("sampleRate").?.integer)), local.sample_rate);
    try testing.expectEqual(@as(usize, @intCast(lim.get("minTakeSamples").?.integer)), local.min_take_samples);
    try testing.expectEqual(@as(usize, @intCast(lim.get("maxTakeSamples").?.integer)), local.max_take_samples);

    // Desktop provider resolution cases.
    for (root.get("desktopProviderCases").?.array.items) |c| {
        const obj = c.object;
        const saved: ?[]const u8 = switch (obj.get("savedProvider").?) {
            .string => |s| s,
            .null => null,
            else => return error.BadVector,
        };
        const got = local.resolveProvider(
            obj.get("appleSilicon").?.bool,
            saved,
            obj.get("legacyLocalDictation").?.bool,
        );
        try testing.expectEqualStrings(obj.get("expect").?.string, got.key());
    }

    // Desktop route cases.
    for (root.get("desktopRouteCases").?.array.items) |c| {
        const obj = c.object;
        const provider = local.Provider.fromKey(obj.get("provider").?.string) orelse return error.BadVector;
        const got = local.route(
            obj.get("appleSilicon").?.bool,
            provider,
            obj.get("installed").?.bool,
            obj.get("downloading").?.bool,
            obj.get("cliProbed").?.bool,
        );
        try testing.expectEqualStrings(obj.get("expect").?.string, @tagName(got));
    }

    // Marker cases.
    for (root.get("markerCases").?.array.items) |c| {
        const obj = c.object;
        const w: ?u64 = switch (obj.get("weightsBytes").?) {
            .integer => |n| @intCast(n),
            .null => null,
            else => return error.BadVector,
        };
        const cfg: ?u64 = switch (obj.get("configBytes").?) {
            .integer => |n| @intCast(n),
            .null => null,
            else => return error.BadVector,
        };
        const ok = models.markerMatches(models.parseMarker(obj.get("text").?.string), models.parakeet, w, cfg);
        try testing.expectEqual(obj.get("expectValid").?.bool, ok);
    }
}

test "parakeet transcription picker: fresh Apple Silicon defaults to Cohere Transcribe and mic prompts one-click download without starting Codex" {
    if (!local.supported) return error.SkipZigTest;
    theme.registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.account.scope = .local;
    // Legacy flag was off and no saved dictationProvider exists yet.
    try testing.expect(!a.settings.get(.local_dictation));
    try testing.expect(a.settings.dictationProvider() == null);
    try testing.expectEqual(local.Provider.cohere, dictate.currentProvider(&a));
    // Even if Codex voice was probed, Apple Silicon must route to setup, never hosted.
    a.dictation.probed.store(1, .release);
    a.dictation.local.installed = false;
    try testing.expectEqual(local.Route.setup, dictate.routeFor(&a));
    try testing.expect(dictate.shown(&a));

    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-project","deviceId":"synthetic-device","path":"/work/synthetic-notes","gitDetected":false}]
    , .{});
    defer spaces.deinit();
    try a.spaces.replace(spaces.value);

    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1100, .height = 680, .theme = theme.ui(false) });
    defer t.deinit();
    t.settle(1);

    dictate.toggle(&a);
    t.settle(1);

    try testing.expect(!a.view.settings_open);
    try testing.expect(a.dictation.running == null);
    try testing.expectEqual(dictate.Session.off, a.dictation.local.session);
    try testing.expectEqual(@as(?App.NoticeAction, .download_dictation), a.noticeAction());
    try testing.expect(t.hasText("Download (472 MB)"));
}

test "parakeet transcription picker: composer download action starts once, blocks duplicate mic press while downloading, and shows killswitch refusal in notice" {
    if (!local.supported) return error.SkipZigTest;
    theme.registerFonts();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);

    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try env.put("DO_NOT_TRACK", "1");
    var clear_env = std.process.Environ.Map.init(testing.allocator);
    defer clear_env.deinit();

    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.account.scope = .local;
    a.dictation.probed.store(1, .release);
    a.dictation.local.root = try testing.allocator.dupe(u8, dir);
    a.dictation.local.installed = false;

    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-project","deviceId":"synthetic-device","path":"/work/synthetic-notes","gitDetected":false}]
    , .{});
    defer spaces.deinit();
    try a.spaces.replace(spaces.value);

    // 1. Killswitch refusal surfaces directly in composer notice and clears action button.
    a.env = &env;

    dictate.toggle(&a);
    try testing.expectEqual(@as(?App.NoticeAction, .download_dictation), a.noticeAction());

    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1100, .height = 680, .theme = theme.ui(false) });
    defer t.deinit();
    t.settle(1);

    try t.clickText("Download (472 MB)");
    t.settle(1);
    try testing.expectEqual(dl.Phase.idle, a.dictation.local.phase);
    try testing.expect(a.dictation.local.download == null);
    try testing.expect(a.noticeAction() == null);
    try testing.expectEqualStrings("Speech model downloads are off because DO_NOT_TRACK is on.", a.noticeText() orelse return error.MissingNotice);

    // 2. Without killswitch, clicking "Download (472 MB)" starts a loopback download once,
    // and pressing mic while .downloading prevents duplicate downloads and never starts Codex.
    a.env = &clear_env;

    const Prep = struct {
        var url: []const u8 = "";
        fn prepare(d: *dl.Download) void {
            d.url = url;
            d.convert = copyConvert;
            d.free_space = GatedPrep.plenty;
        }
    };
    var syn = try SyntheticModel.make();
    defer syn.deinit();
    a.dictation.local.model = syn.pin();
    const server = try OneFile.start(syn.bytes);
    defer server.shutdown();
    var url_buf: [64]u8 = undefined;
    Prep.url = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/synthetic.gguf", .{server.port});
    a.dictation.local.prepare = Prep.prepare;

    a.clearNotice();
    dictate.toggle(&a);
    t.settle(1);
    try t.clickText("Download (472 MB)");
    t.settle(1);

    try testing.expectEqual(dl.Phase.downloading, a.dictation.local.phase);
    try testing.expectEqual(local.Route.downloading, dictate.routeFor(&a));
    try testing.expect(a.noticeAction() == null);

    // Pressing mic while downloading must not spawn a second download or Codex.
    const first_dl = a.dictation.local.download;
    dictate.toggle(&a);
    try testing.expect(a.dictation.running == null);
    try testing.expectEqual(first_dl, a.dictation.local.download);

    dictate.settleLocal(&a);
    try testing.expect(a.dictation.local.installed);
    try testing.expectEqual(local.Route.local, dictate.routeFor(&a));
}

test "parakeet transcription picker: launch probe never auto-downloads the model silently" {
    if (!local.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var settings_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const settings_path = try std.fmt.bufPrint(&settings_path_buf, "{s}/nano-ui-settings.json", .{dir});

    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.settings.path = try testing.allocator.dupe(u8, settings_path);
    a.settings.load();
    a.env = &env;

    dictate.probe(&a);
    dictate.settleLocal(&a);

    try testing.expectEqual(local.Provider.cohere, dictate.currentProvider(&a));
    try testing.expect(!a.dictation.local.installed);
    try testing.expectEqual(dl.Phase.idle, a.dictation.local.phase);
    try testing.expect(a.dictation.local.download == null);
}

test "parakeet transcription picker: switching to Codex routes to hosted, persists across reload, and cancels active take" {
    if (!local.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var settings_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const settings_path = try std.fmt.bufPrint(&settings_path_buf, "{s}/nano-ui-settings.json", .{dir});

    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.a.settings.path = try testing.allocator.dupe(u8, settings_path);
    f.a.composer.set("Keep me");
    dictate.toggle(&f.a);
    f.settle();
    try testing.expect(f.cap.on);
    try testing.expectEqual(dictate.Session.listening, f.a.dictation.local.session);

    dictate.setProvider(&f.a, .codex);
    try testing.expect(!f.cap.on);
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
    try testing.expectEqual(local.Provider.codex, dictate.currentProvider(&f.a));
    try testing.expectEqual(local.Route.hosted, dictate.routeFor(&f.a));
    f.settle();
    try testing.expectEqualStrings("Keep me", f.a.composer.text());

    // Reload from disk: "codex" stays selected instead of snapping back to Parakeet.
    var b: App = .init(testing.allocator, testing.io, 1);
    defer b.deinit();
    b.settings.path = try testing.allocator.dupe(u8, settings_path);
    b.settings.load();
    b.dictation.probed.store(1, .release);
    try testing.expectEqual(local.Provider.codex, dictate.currentProvider(&b));
    try testing.expectEqual(local.Route.hosted, dictate.routeFor(&b));
}

test "parakeet transcription picker: Settings Transcription card renders picker, status pills and actions across states" {
    if (!local.supported) return error.SkipZigTest;
    var p: Page = undefined;
    try p.open(false);
    try p.draw();
    defer p.deinit();

    // Default state on Apple Silicon: Cohere Transcribe selected, Not downloaded pill + Download (472 MB).
    try testing.expect(p.t.hasText("Transcription"));
    try testing.expect(p.t.hasText("Cohere Transcribe"));
    try testing.expect(p.t.hasText("Cohere 2.0 (2B)"));
    try testing.expect(p.t.hasText("Parakeet (On-device)"));
    try testing.expect(p.t.hasText("Codex voice"));
    try testing.expect(p.t.hasText("Not downloaded"));
    try testing.expect(p.t.hasText("Download (472 MB)"));
    try testing.expect(p.t.hasText("Choose folder…"));
    try testing.expect(p.t.hasText(card.cohere_licence));

    // Clicking "Parakeet (On-device)" switches provider via UI and shows 731 MB + NVIDIA licence.
    try p.t.clickText("Parakeet (On-device)");
    p.t.settle(1);
    try testing.expectEqual(local.Provider.parakeet, dictate.currentProvider(&p.a));
    try testing.expect(p.t.hasText("Download (731 MB)"));
    try testing.expect(p.t.hasText(licence_line));

    // Clicking "Cohere 2.0 (2B)" switches provider via UI and shows 2.4 GB + Apache-2.0 licence.
    try p.t.clickText("Cohere 2.0 (2B)");
    p.t.settle(1);
    try testing.expectEqual(local.Provider.cohere_2b, dictate.currentProvider(&p.a));
    try testing.expect(p.t.hasText("Download (2.4 GB)"));
    try testing.expect(p.t.hasText(card.cohere_2b_licence));

    // Clicking "Codex voice" switches provider via UI.
    try p.t.clickText("Codex voice");
    p.t.settle(1);
    try testing.expectEqual(local.Provider.codex, dictate.currentProvider(&p.a));
    try testing.expect(!p.t.hasText("Not downloaded"));
    try testing.expect(!p.t.hasText("Download (731 MB)"));
    try testing.expect(!p.t.hasText("Download (472 MB)"));
    try testing.expect(!p.t.hasText("Download (2.4 GB)"));

    // Clicking back to "Cohere Transcribe" restores Cohere actions.
    try p.t.clickText("Cohere Transcribe");
    p.t.settle(1);
    try testing.expectEqual(local.Provider.cohere, dictate.currentProvider(&p.a));
    try testing.expect(p.t.hasText("Not downloaded"));
    try testing.expect(p.t.hasText("Download (472 MB)"));
}

test "parakeet transcription picker: Remove model deletes files and keeps Parakeet selected in Not downloaded state" {
    if (!local.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);

    var p: Page = undefined;
    try p.open(true);
    dictate.setProvider(&p.a, .parakeet);
    p.a.dictation.local.root = try testing.allocator.dupe(u8, dir);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const folder = try std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir, models.parakeet.id });
    try std.Io.Dir.cwd().createDirPath(testing.io, folder);
    p.a.dictation.local.installed = true;
    p.a.dictation.local.phase = .installed;
    try p.draw();
    defer p.deinit();

    try testing.expect(p.t.hasText("Ready"));
    try testing.expect(p.t.hasText("Remove model"));
    try p.t.clickText("Remove model");
    p.t.settle(1);

    try testing.expectEqual(local.Provider.parakeet, dictate.currentProvider(&p.a));
    try testing.expect(!p.a.dictation.local.installed);
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, folder, .{}));
    try testing.expect(p.t.hasText("Not downloaded"));
    try testing.expect(p.t.hasText("Download (731 MB)"));
    try testing.expect(p.t.hasText("Choose folder…"));
}

test "parakeet transcription picker: worker protocol handles ping, transcribe verdicts, convert, and invalid JSON without crashing" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);

    const ConvertTracker = struct {
        var called: u32 = 0;
        fn convert(_: std.mem.Allocator, io: std.Io, _: []const u8, out_dir: []const u8) anyerror!void {
            called += 1;
            try std.Io.Dir.cwd().createDirPath(io, out_dir);
        }
    };
    ConvertTracker.called = 0;

    var echo: local.Echo = .{ .answer = "hello from parakeet" };
    var h = worker.Handler.init(testing.allocator, testing.io, echo.backend());
    h.convert = ConvertTracker.convert;
    defer h.deinit();

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();

    var ar: std.heap.ArenaAllocator = .init(testing.allocator);
    defer ar.deinit();
    const arena = ar.allocator();

    const runLine = struct {
        fn call(handler: *worker.Handler, aw: *std.Io.Writer.Allocating, a: std.mem.Allocator, line: []const u8) !std.json.Value {
            aw.clearRetainingCapacity();
            try handler.handleLine(line, &aw.writer);
            return std.json.parseFromSliceLeaky(std.json.Value, a, std.mem.trim(u8, aw.written(), "\r\n"), .{});
        }
    }.call;

    // 1. ping
    const ping_v = try runLine(&h, &out, arena, "{\"id\":1,\"op\":\"ping\"}");
    try testing.expect(ping_v.object.get("ok").?.bool);
    try testing.expectEqual(@as(i64, 1), ping_v.object.get("id").?.integer);

    // 2. convert
    const out_dir = try std.fs.path.join(arena, &.{ dir, "converted" });
    const gguf_path = try std.fmt.allocPrint(arena, "{s}/fake.gguf", .{dir});
    // Paths go in as JSON strings: a Windows path's backslashes need escaping.
    const convert_req = try std.fmt.allocPrint(arena, "{{\"id\":2,\"op\":\"convert\",\"ggufPath\":{f},\"outDir\":{f}}}", .{ std.json.fmt(gguf_path, .{}), std.json.fmt(out_dir, .{}) });
    const conv_v = try runLine(&h, &out, arena, convert_req);
    try testing.expect(conv_v.object.get("ok").?.bool);
    try testing.expectEqual(@as(u32, 1), ConvertTracker.called);

    // 3. transcribe: too_short (< 3200 samples), silent (3200 zero samples), speech (16000 tone samples)
    const model_dir = try std.fs.path.join(arena, &.{ dir, "model" });
    try std.Io.Dir.cwd().createDirPath(testing.io, model_dir);

    const short_pcm = try std.fs.path.join(arena, &.{ dir, "short.pcm" });
    {
        const bytes = try arena.alloc(u8, 200);
        @memset(bytes, 0x20);
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = short_pcm, .data = bytes });
    }
    const short_req = try std.fmt.allocPrint(arena, "{{\"id\":3,\"op\":\"transcribe\",\"modelDir\":{f},\"audioPath\":{f},\"sampleRate\":16000,\"format\":\"pcm_s16le\"}}", .{ std.json.fmt(model_dir, .{}), std.json.fmt(short_pcm, .{}) });
    const short_v = try runLine(&h, &out, arena, short_req);
    try testing.expect(short_v.object.get("ok").?.bool);
    try testing.expectEqualStrings("", short_v.object.get("text").?.string);
    try testing.expectEqualStrings("too_short", short_v.object.get("verdict").?.string);
    try testing.expectEqual(@as(u32, 0), echo.takes);

    const silent_pcm = try std.fs.path.join(arena, &.{ dir, "silent.pcm" });
    {
        const bytes = try arena.alloc(u8, local.min_take_samples * 2);
        @memset(bytes, 0);
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = silent_pcm, .data = bytes });
    }
    const silent_req = try std.fmt.allocPrint(arena, "{{\"id\":4,\"op\":\"transcribe\",\"modelDir\":{f},\"audioPath\":{f},\"sampleRate\":16000,\"format\":\"pcm_s16le\"}}", .{ std.json.fmt(model_dir, .{}), std.json.fmt(silent_pcm, .{}) });
    const sil_v = try runLine(&h, &out, arena, silent_req);
    try testing.expect(sil_v.object.get("ok").?.bool);
    try testing.expectEqualStrings("", sil_v.object.get("text").?.string);
    try testing.expectEqualStrings("silent", sil_v.object.get("verdict").?.string);
    try testing.expectEqual(@as(u32, 0), echo.takes);

    const speech_pcm = try std.fs.path.join(arena, &.{ dir, "speech.pcm" });
    {
        const samples = try arena.alloc(u8, local.sample_rate * 2);
        var i: usize = 0;
        while (i < local.sample_rate) : (i += 1) {
            const val: i16 = if (i % 2 == 0) 12000 else -12000;
            std.mem.writeInt(i16, samples[i * 2 ..][0..2], val, .little);
        }
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = speech_pcm, .data = samples });
    }
    const speech_req = try std.fmt.allocPrint(arena, "{{\"id\":5,\"op\":\"transcribe\",\"modelDir\":{f},\"audioPath\":{f},\"sampleRate\":16000,\"format\":\"pcm_s16le\"}}", .{ std.json.fmt(model_dir, .{}), std.json.fmt(speech_pcm, .{}) });
    const sp_v = try runLine(&h, &out, arena, speech_req);
    try testing.expect(sp_v.object.get("ok").?.bool);
    try testing.expectEqualStrings("hello from parakeet", sp_v.object.get("text").?.string);
    try testing.expectEqualStrings("speech", sp_v.object.get("verdict").?.string);
    try testing.expectEqual(@as(u32, 1), echo.takes);

    // 4. Invalid JSON must return an error response without crashing, and subsequent ping succeeds.
    const bad_v = try runLine(&h, &out, arena, "{not valid json");
    try testing.expect(!bad_v.object.get("ok").?.bool);
    try testing.expect(bad_v.object.get("error") != null);

    const ping2_v = try runLine(&h, &out, arena, "{\"id\":6,\"op\":\"ping\"}");
    try testing.expect(ping2_v.object.get("ok").?.bool);
    try testing.expectEqual(@as(i64, 6), ping2_v.object.get("id").?.integer);
}

test "parakeet transcription picker: duplicate composer download click clears notice without error or duplicate download" {
    if (!local.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);

    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();

    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.env = &env;
    a.dictation.local.root = try testing.allocator.dupe(u8, dir);
    a.dictation.local.installed = false;

    const Prep = struct {
        var url: []const u8 = "";
        fn prepare(d: *dl.Download) void {
            d.url = url;
            d.convert = copyConvert;
            d.free_space = GatedPrep.plenty;
        }
    };
    var syn = try SyntheticModel.make();
    defer syn.deinit();
    a.dictation.local.model = syn.pin();
    const server = try OneFile.start(syn.bytes);
    defer server.shutdown();
    var url_buf: [64]u8 = undefined;
    Prep.url = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/synthetic.gguf", .{server.port});
    a.dictation.local.prepare = Prep.prepare;

    // 1. First click starts the download.
    dictate.toggle(&a);
    try testing.expectEqual(@as(?App.NoticeAction, .download_dictation), a.noticeAction());
    dictate.startDownloadFromComposer(&a);
    try testing.expectEqual(dl.Phase.downloading, a.dictation.local.phase);
    const first_dl = a.dictation.local.download;
    try testing.expect(first_dl != null);

    // 2. A rapid repeat call while downloading must clear any notice without setting a refusal error.
    a.setNoticeAction(dictate.setupText(&a), .download_dictation);
    dictate.startDownloadFromComposer(&a);
    try testing.expectEqual(first_dl, a.dictation.local.download);
    try testing.expect(a.noticeText() == null);
    try testing.expect(a.noticeAction() == null);
    try testing.expect(dictate.cardFailure(&a) == null);

    dictate.settleLocal(&a);
    try testing.expect(a.dictation.local.installed);
}

test "parakeet transcription picker: worker protocol handles empty, odd-byte, oversized, invalid rate/format, unicode, and whitespace" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);

    var echo: local.Echo = .{ .answer = "café résumé 🚀 مرحبا" };
    var h = worker.Handler.init(testing.allocator, testing.io, echo.backend());
    defer h.deinit();

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();

    var ar: std.heap.ArenaAllocator = .init(testing.allocator);
    defer ar.deinit();
    const arena = ar.allocator();

    const runLine = struct {
        fn call(handler: *worker.Handler, aw: *std.Io.Writer.Allocating, a: std.mem.Allocator, line: []const u8) !std.json.Value {
            aw.clearRetainingCapacity();
            try handler.handleLine(line, &aw.writer);
            return std.json.parseFromSliceLeaky(std.json.Value, a, std.mem.trim(u8, aw.written(), "\r\n"), .{});
        }
    }.call;

    const model_dir = try std.fs.path.join(arena, &.{ dir, "model" });
    try std.Io.Dir.cwd().createDirPath(testing.io, model_dir);

    // 1. Empty 0-byte PCM16 -> verdict: too_short, backend never invoked.
    const empty_pcm = try std.fs.path.join(arena, &.{ dir, "empty.pcm" });
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = empty_pcm, .data = "" });
    const empty_req = try std.fmt.allocPrint(arena, "{{\"id\":10,\"op\":\"transcribe\",\"modelDir\":{f},\"audioPath\":{f},\"sampleRate\":16000,\"format\":\"pcm_s16le\"}}", .{ std.json.fmt(model_dir, .{}), std.json.fmt(empty_pcm, .{}) });
    const empty_v = try runLine(&h, &out, arena, empty_req);
    try testing.expect(empty_v.object.get("ok").?.bool);
    try testing.expectEqualStrings("too_short", empty_v.object.get("verdict").?.string);
    try testing.expectEqual(@as(u32, 0), echo.takes);

    // 2. Odd-byte PCM16 -> ok: false.
    const odd_pcm = try std.fs.path.join(arena, &.{ dir, "odd.pcm" });
    {
        const bytes = try arena.alloc(u8, 6401);
        @memset(bytes, 0x10);
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = odd_pcm, .data = bytes });
    }
    const odd_req = try std.fmt.allocPrint(arena, "{{\"id\":11,\"op\":\"transcribe\",\"modelDir\":{f},\"audioPath\":{f},\"sampleRate\":16000,\"format\":\"pcm_s16le\"}}", .{ std.json.fmt(model_dir, .{}), std.json.fmt(odd_pcm, .{}) });
    const odd_v = try runLine(&h, &out, arena, odd_req);
    try testing.expect(!odd_v.object.get("ok").?.bool);

    // 3. Oversized (> 3,840,000 bytes) -> ok: false without crashing.
    const huge_pcm = try std.fs.path.join(arena, &.{ dir, "huge.pcm" });
    {
        const bytes = try arena.alloc(u8, local.max_take_samples * 2 + 2);
        @memset(bytes, 0);
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = huge_pcm, .data = bytes });
    }
    const huge_req = try std.fmt.allocPrint(arena, "{{\"id\":12,\"op\":\"transcribe\",\"modelDir\":{f},\"audioPath\":{f},\"sampleRate\":16000,\"format\":\"pcm_s16le\"}}", .{ std.json.fmt(model_dir, .{}), std.json.fmt(huge_pcm, .{}) });
    const huge_v = try runLine(&h, &out, arena, huge_req);
    try testing.expect(!huge_v.object.get("ok").?.bool);

    // 4. Invalid sampleRate & invalid format -> ok: false.
    const speech_pcm = try std.fs.path.join(arena, &.{ dir, "speech.pcm" });
    {
        const samples = try arena.alloc(u8, local.sample_rate * 2);
        var i: usize = 0;
        while (i < local.sample_rate) : (i += 1) {
            const val: i16 = if (i % 2 == 0) 12000 else -12000;
            std.mem.writeInt(i16, samples[i * 2 ..][0..2], val, .little);
        }
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = speech_pcm, .data = samples });
    }
    const bad_rate = try std.fmt.allocPrint(arena, "{{\"id\":13,\"op\":\"transcribe\",\"modelDir\":{f},\"audioPath\":{f},\"sampleRate\":44100,\"format\":\"pcm_s16le\"}}", .{ std.json.fmt(model_dir, .{}), std.json.fmt(speech_pcm, .{}) });
    try testing.expect(!(try runLine(&h, &out, arena, bad_rate)).object.get("ok").?.bool);
    const bad_fmt = try std.fmt.allocPrint(arena, "{{\"id\":14,\"op\":\"transcribe\",\"modelDir\":{f},\"audioPath\":{f},\"sampleRate\":16000,\"format\":\"wav\"}}", .{ std.json.fmt(model_dir, .{}), std.json.fmt(speech_pcm, .{}) });
    try testing.expect(!(try runLine(&h, &out, arena, bad_fmt)).object.get("ok").?.bool);
    const bad_fmt_type = try std.fmt.allocPrint(arena, "{{\"id\":141,\"op\":\"transcribe\",\"modelDir\":{f},\"audioPath\":{f},\"sampleRate\":16000,\"format\":123}}", .{ std.json.fmt(model_dir, .{}), std.json.fmt(speech_pcm, .{}) });
    try testing.expect(!(try runLine(&h, &out, arena, bad_fmt_type)).object.get("ok").?.bool);

    // 5. Non-ASCII / Unicode / RTL transcript round-trips cleanly.
    const uni_req = try std.fmt.allocPrint(arena, "{{\"id\":15,\"op\":\"transcribe\",\"modelDir\":{f},\"audioPath\":{f},\"sampleRate\":16000,\"format\":\"pcm_s16le\"}}", .{ std.json.fmt(model_dir, .{}), std.json.fmt(speech_pcm, .{}) });
    const uni_v = try runLine(&h, &out, arena, uni_req);
    try testing.expect(uni_v.object.get("ok").?.bool);
    try testing.expectEqualStrings("café résumé 🚀 مرحبا", uni_v.object.get("text").?.string);
    try testing.expectEqualStrings("speech", uni_v.object.get("verdict").?.string);

    // 6. Whitespace-only backend response maps to silent + empty text.
    echo.answer = "  \t\n ";
    const ws_req = try std.fmt.allocPrint(arena, "{{\"id\":16,\"op\":\"transcribe\",\"modelDir\":{f},\"audioPath\":{f},\"sampleRate\":16000,\"format\":\"pcm_s16le\"}}", .{ std.json.fmt(model_dir, .{}), std.json.fmt(speech_pcm, .{}) });
    const ws_v = try runLine(&h, &out, arena, ws_req);
    try testing.expect(ws_v.object.get("ok").?.bool);
    try testing.expectEqualStrings("", ws_v.object.get("text").?.string);
    try testing.expectEqualStrings("silent", ws_v.object.get("verdict").?.string);
}

test "parakeet transcription picker: switching provider mid-transcribe drops stale words and handles unicode and whitespace transcripts" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();

    // 1. Start a take, finish capture to enter .transcribing, then switch to Codex and back to Parakeet
    // while the engine's result has already finished or is in flight; stale words must not land.
    f.a.composer.set("Keep");
    f.a.view.composer_caret = 4;
    f.echo.answer = "stale take";
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    try testing.expectEqual(dictate.Session.transcribing, f.a.dictation.local.session);
    const e = f.a.dictation.local.engine orelse return error.NoEngine;
    e.waitIdle();
    dictate.setProvider(&f.a, .codex);
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
    dictate.setProvider(&f.a, .parakeet);
    f.settle();
    try testing.expectEqualStrings("Keep", f.a.composer.text());

    // 2. Non-ASCII / Unicode / RTL transcript inserts cleanly with spacing.
    f.echo.answer = "café 🚀 مرحبا";
    dictate.toggle(&f.a);
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqualStrings("Keep café 🚀 مرحبا", f.a.composer.text());

    // 3. Whitespace-only transcript leaves composer untouched and shows "Didn't catch anything."
    f.echo.answer = "  \t\r\n ";
    dictate.toggle(&f.a);
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqualStrings("Keep café 🚀 مرحبا", f.a.composer.text());
    try testing.expectEqualStrings("Didn't catch anything.", (dictate.caption(&f.a) orelse return error.Missing));
}

test "parakeet transcription picker: long transcript over 4096 bytes inserts cleanly instead of dropping words" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();

    // A 2-minute take (~5,000 bytes) must not be silently dropped by a 4096-byte fixed buffer in insert().
    const long_words = try testing.allocator.alloc(u8, 5000);
    defer testing.allocator.free(long_words);
    @memset(long_words, 'a');
    f.echo.answer = long_words;
    dictate.toggle(&f.a);
    f.settle();
    dictate.toggle(&f.a);
    f.settle();
    try testing.expectEqual(long_words.len, f.a.composer.text().len);
    try testing.expectEqualStrings(long_words, f.a.composer.text());
}

test "parakeet transcription picker: starting download from Settings clears stale composer download notice" {
    if (!local.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);

    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();

    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.env = &env;
    a.dictation.local.root = try testing.allocator.dupe(u8, dir);
    a.dictation.local.installed = false;

    const Prep = struct {
        var url: []const u8 = "";
        fn prepare(d: *dl.Download) void {
            d.url = url;
            d.convert = copyConvert;
            d.free_space = GatedPrep.plenty;
        }
    };
    var syn = try SyntheticModel.make();
    defer syn.deinit();
    a.dictation.local.model = syn.pin();
    const server = try OneFile.start(syn.bytes);
    defer server.shutdown();
    var url_buf: [64]u8 = undefined;
    Prep.url = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/synthetic.gguf", .{server.port});
    a.dictation.local.prepare = Prep.prepare;

    // User clicks composer mic -> setup notice with "Download (472 MB)" action appears.
    dictate.toggle(&a);
    try testing.expectEqual(@as(?App.NoticeAction, .download_dictation), a.noticeAction());

    // User then starts the download from Settings › Agents (resumeDownload -> startDownload).
    dictate.resumeDownload(&a);
    try testing.expectEqual(dl.Phase.downloading, a.dictation.local.phase);
    // The stale "isn't downloaded yet" notice action must not remain stuck in the composer.
    try testing.expect(a.noticeAction() == null);

    dictate.settleLocal(&a);
}

test "parakeet transcription picker: reloading settings without dictationProvider resets stale codex override" {
    if (!local.supported) return error.SkipZigTest;
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();

    dictate.setProvider(&a, .codex);
    try testing.expectEqual(local.Provider.codex, dictate.currentProvider(&a));

    // Reloading settings JSON where dictationProvider was cleared/removed must revert to the Apple Silicon default (.cohere).
    a.settings.apply("{}");
    try testing.expect(a.settings.dictationProvider() == null);
    try testing.expectEqual(local.Provider.cohere, dictate.currentProvider(&a));
}

test "parakeet transcription picker: narrow 607px and fullscreen layout keep composer Download notice and Settings card within bounds" {
    if (!local.supported) return error.SkipZigTest;
    theme.registerFonts();

    const LayoutCase = struct { w: f32, h: f32, full: bool, dark: bool };
    for ([_]LayoutCase{
        .{ .w = 607, .h = 680, .full = false, .dark = false },
        .{ .w = 1440, .h = 900, .full = true, .dark = true },
    }) |lc| {
        var a: App = .init(testing.allocator, testing.io, 1);
        defer a.deinit();
        a.offscreen = true;
        a.dark = lc.dark;
        a.view.full_screen = lc.full;
        a.account.scope = .local;
        a.dictation.probed.store(1, .release);
        a.dictation.local.installed = false;

        const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic-project","deviceId":"synthetic-device","path":"/work/synthetic-notes","gitDetected":false}]
        , .{});
        defer spaces.deinit();
        try a.spaces.replace(spaces.value);

        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = lc.w, .height = lc.h, .dark = lc.dark, .theme = theme.ui(lc.dark) });
        defer t.deinit();
        t.settle(1);

        // 1. Composer Download (472 MB) notice banner at this viewport size.
        dictate.toggle(&a);
        t.settle(1);
        const dl_btn = t.findText("Download (472 MB)") orelse return error.MissingComposerDownload;
        try testing.expect(dl_btn.w > 0 and dl_btn.h > 0);
        try testing.expect(dl_btn.x >= 0 and dl_btn.x + dl_btn.w <= lc.w);
        try testing.expect(dl_btn.y >= 0 and dl_btn.y + dl_btn.h <= lc.h);

        // 2. Settings › Agents › Transcription card at the same viewport size.
        a.view.settings_open = true;
        a.settings.setSection(.harnesses);
        t.settle(1);

        const title_r = t.findText("Transcription") orelse return error.MissingTitle;
        const pill_r = t.findText("Not downloaded") orelse return error.MissingPill;
        const seg_p = t.findText("Parakeet (On-device)") orelse return error.MissingParakeetSeg;
        const seg_co = t.findText("Cohere Transcribe") orelse return error.MissingCohereSeg;
        const seg_co2b = t.findText("Cohere 2.0 (2B)") orelse return error.MissingCohere2BSeg;
        const seg_c = t.findText("Codex voice") orelse return error.MissingCodexSeg;
        const card_dl = t.findText("Download (472 MB)") orelse return error.MissingCardDownload;
        const card_cf = t.findText("Choose folder…") orelse return error.MissingChooseFolder;

        for ([_]ui.Rect{ title_r, pill_r, seg_p, seg_co, seg_co2b, seg_c, card_dl, card_cf }) |r| {
            try testing.expect(r.w > 0 and r.h > 0);
            try testing.expect(r.x >= 0 and r.x + r.w <= lc.w);
        }
        // Title and pill must not overlap horizontally; Download and Choose folder must not overlap.
        try testing.expect(title_r.x + title_r.w <= pill_r.x + 1);
        try testing.expect(card_dl.x + card_dl.w <= card_cf.x + 1);
    }
}

test "cohere transcription: composer setup prompt shows Download (472 MB) and keeps provider cohere" {
    if (!local.supported) return error.SkipZigTest;
    theme.registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.account.scope = .local;
    a.dictation.probed.store(1, .release);
    dictate.setProvider(&a, .cohere);
    a.dictation.local.installed = false;

    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-project","deviceId":"synthetic-device","path":"/work/synthetic-notes","gitDetected":false}]
    , .{});
    defer spaces.deinit();
    try a.spaces.replace(spaces.value);

    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 780, .theme = theme.ui(false) });
    defer t.deinit();
    t.settle(1);

    dictate.toggle(&a);
    t.settle(1);
    try testing.expectEqual(local.Provider.cohere, dictate.currentProvider(&a));
    try testing.expectEqual(@as(?App.NoticeAction, .download_dictation), a.noticeAction());
    try testing.expect(t.hasText("Download (472 MB)"));
}

test "cohere 2b transcription: composer setup prompt shows Download (2.4 GB) and keeps provider cohere_2b" {
    if (!local.supported) return error.SkipZigTest;
    theme.registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.account.scope = .local;
    a.dictation.probed.store(1, .release);
    dictate.setProvider(&a, .cohere_2b);
    a.dictation.local.installed = false;

    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-project","deviceId":"synthetic-device","path":"/work/synthetic-notes","gitDetected":false}]
    , .{});
    defer spaces.deinit();
    try a.spaces.replace(spaces.value);

    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 780, .theme = theme.ui(false) });
    defer t.deinit();
    t.settle(1);

    dictate.toggle(&a);
    t.settle(1);
    try testing.expectEqual(local.Provider.cohere_2b, dictate.currentProvider(&a));
    try testing.expectEqual(@as(?App.NoticeAction, .download_dictation), a.noticeAction());
    try testing.expect(t.hasText("Download (2.4 GB)"));
}

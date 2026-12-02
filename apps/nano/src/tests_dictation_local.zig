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
        l.root = testing.allocator.dupe(u8, "/synthetic/data/models/dictation") catch null;
        l.installed = true;
        f.a.settings.set(.local_dictation, true);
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

test "on-device dictation: the switch on without the model opens Settings › Agents, never the existing path" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.a.dictation.local.installed = false;
    try testing.expectEqual(local.Route.setup, dictate.routeFor(&f.a));
    try testing.expect(dictate.shown(&f.a));
    dictate.toggle(&f.a);
    try testing.expect(f.a.view.settings_open);
    try testing.expectEqual(@import("settings.zig").Section.harnesses, f.a.settings.section);
    try testing.expectEqualStrings("Dictation model isn't downloaded yet. Open Settings → Agents to download it.", (f.a.noticeText() orelse return error.Missing));
    try testing.expect(f.a.dictation.running == null);
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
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
    try testing.expectEqualStrings("The microphone could not be opened. Check that Harness may use it in System Settings.", (f.a.noticeText() orelse return error.Missing));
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
    const Case = struct { on: bool, inst: bool, cli: bool, shown: bool };
    for ([_]Case{
        .{ .on = true, .inst = true, .cli = false, .shown = local.supported },
        .{ .on = true, .inst = false, .cli = false, .shown = local.supported },
        .{ .on = false, .inst = true, .cli = false, .shown = false },
        .{ .on = false, .inst = false, .cli = true, .shown = true },
        .{ .on = false, .inst = false, .cli = false, .shown = false },
    }) |c| {
        f.a.settings.set(.local_dictation, c.on);
        f.a.dictation.local.installed = c.inst;
        f.a.dictation.probed.store(if (c.cli) 1 else 2, .release);
        try testing.expectEqual(c.shown, dictate.shown(&f.a));
    }
}

test "on-device dictation: turning the switch on under the killswitch refuses and leaves it off" {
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
    f.a.settings.set(.local_dictation, false);
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HARNESS_OFFLINE", "1");
    f.a.env = &env;

    dictate.setLocalEnabled(&f.a, true);
    try testing.expect(!f.a.settings.get(.local_dictation));
    try testing.expectEqualStrings("Speech model downloads are off because HARNESS_OFFLINE is on.", (dictate.cardFailure(&f.a) orelse return error.Missing));
    try testing.expectEqual(dl.Phase.idle, f.a.dictation.local.phase);
}

test "on-device dictation: switching on downloads and installs; Remove model deletes it and turns it off; it survives a restart" {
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
    f.a.settings.set(.local_dictation, false);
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

    dictate.setLocalEnabled(&f.a, true);
    try testing.expect(f.a.settings.get(.local_dictation));
    f.settle();
    try testing.expectEqual(dl.Phase.installed, f.a.dictation.local.phase);
    try testing.expect(f.a.dictation.local.installed);
    try testing.expectEqual(local.Route.local, dictate.routeFor(&f.a));

    // A restart: the switch and the model are both still there.
    {
        var b: App = .init(testing.allocator, testing.io, 1);
        defer b.deinit();
        b.settings.path = try testing.allocator.dupe(u8, settings_path);
        b.settings.load();
        b.dictation.local.model = syn.pin();
        dictate.refreshLocal(&b);
        try testing.expect(b.settings.get(.local_dictation));
        try testing.expect(b.dictation.local.installed);
    }

    dictate.removeModel(&f.a);
    try testing.expect(!f.a.dictation.local.installed);
    try testing.expect(!f.a.settings.get(.local_dictation));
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

const title = "On-device dictation";
const card_body = "Type what you say into the composer. Speech is recognized on this Mac and the audio never leaves it. English only.";
const licence_line = "Speech model: NVIDIA Parakeet Unified English 0.6B, licensed by NVIDIA Corporation under the NVIDIA Open Model License.";

test "on-device dictation: the card, off, says what turning it on downloads" {
    if (!local.supported) return error.SkipZigTest;
    var p: Page = undefined;
    try p.open(false);
    try p.draw();
    defer p.deinit();
    try testing.expect(p.t.hasText(title));
    try testing.expect(p.t.hasText(card_body));
    try testing.expect(p.t.hasText("Turning this on downloads a 731 MB speech model."));
    try testing.expect(p.t.hasText(licence_line));
    try testing.expect(p.t.hasText("Choose folder…"));
    try testing.expect(!p.t.hasText("Ready"));
}

test "on-device dictation: the card while downloading shows how far, and Cancel" {
    if (!local.supported) return error.SkipZigTest;
    var p: Page = undefined;
    try p.open(true);
    p.a.settings.set(.local_dictation, true);
    p.a.dictation.local.phase = .downloading;
    p.a.dictation.local.part_bytes = 365_678_784;
    try p.draw();
    defer p.deinit();
    try testing.expect(p.t.hasText("Downloading"));
    try testing.expect(p.t.hasText("Downloading speech model… 366 of 731 MB"));
    try testing.expect(p.t.hasText("Cancel"));
    try testing.expect(!p.t.hasText("Choose folder…"));
    try testing.expect(!p.t.hasText("Turning this on downloads a 731 MB speech model."));
}

test "on-device dictation: the card while the download is checked or prepared still reads Downloading" {
    if (!local.supported) return error.SkipZigTest;
    for ([_]dl.Phase{ .checking, .installing }, [_][]const u8{ "Checking the speech model…", "Preparing the speech model…" }) |phase, note| {
        var p: Page = undefined;
        try p.open(false);
        p.a.settings.set(.local_dictation, true);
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
    p.a.settings.set(.local_dictation, true);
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
    p.a.settings.set(.local_dictation, true);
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

test "on-device dictation: the card, off with the model here, offers Remove model and no download" {
    if (!local.supported) return error.SkipZigTest;
    var p: Page = undefined;
    try p.open(false);
    p.a.dictation.local.installed = true;
    try p.draw();
    defer p.deinit();
    try testing.expect(p.t.hasText("The speech model is on this Mac. Turn this on to use it."));
    try testing.expect(p.t.hasText("Remove model"));
    try testing.expect(!p.t.hasText("Turning this on downloads a 731 MB speech model."));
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
        p.a.settings.set(.local_dictation, c.refusal.len == 0);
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

test "on-device dictation: Remove model on the card deletes the model and turns the switch off" {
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
    p.a.settings.set(.local_dictation, true);
    p.a.dictation.local.installed = true;
    p.a.dictation.local.phase = .installed;
    try p.draw();
    defer p.deinit();
    try p.t.clickText("Remove model");
    p.t.settle(1);
    try testing.expect(!p.a.settings.get(.local_dictation));
    try testing.expect(!p.a.dictation.local.installed);
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, folder, .{}));
    try testing.expect(p.t.hasText("Turning this on downloads a 731 MB speech model."));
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
    a.settings.set(.local_dictation, true);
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

test "on-device dictation: the card's switch, pill and remedies follow the state (rules)" {
    const total = models.parakeet.bytes;
    var buf: [256]u8 = undefined;
    const off = card.describe(&buf, .{ .enabled = false, .installed = false, .phase = .idle, .part_bytes = 0, .total_bytes = total });
    try testing.expect(!off.switch_on);
    try testing.expect(off.pill == null);
    try testing.expectEqualStrings("Turning this on downloads a 731 MB speech model.", off.note);
    try testing.expect(off.has(.choose_folder));

    const going = card.describe(&buf, .{ .enabled = true, .installed = false, .phase = .downloading, .part_bytes = 365_678_784, .total_bytes = total });
    try testing.expect(going.switch_on);
    try testing.expectEqualStrings("Downloading", (going.pill orelse return error.Missing));
    try testing.expect(going.has(.cancel));
    try testing.expect(!going.has(.choose_folder));

    const ready = card.describe(&buf, .{ .enabled = true, .installed = true, .phase = .installed, .part_bytes = 0, .total_bytes = total });
    try testing.expectEqualStrings("Ready", (ready.pill orelse return error.Missing));
    try testing.expect(ready.has(.remove_model));
    try testing.expect(!ready.has(.cancel));

    // Installed beats a stale phase: Ready is only ever shown for a verified model.
    const not_ready = card.describe(&buf, .{ .enabled = true, .installed = false, .phase = .installed, .part_bytes = 0, .total_bytes = total });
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

test "on-device dictation: turning the switch off mid-take closes the microphone and types nothing" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.a.composer.set("Unchanged");
    dictate.toggle(&f.a);
    f.settle();
    try testing.expect(f.cap.on);
    dictate.setLocalEnabled(&f.a, false);
    try testing.expect(!f.cap.on);
    try testing.expectEqual(dictate.Session.off, f.a.dictation.local.session);
    f.settle();
    try testing.expectEqualStrings("Unchanged", f.a.composer.text());
    try testing.expectEqual(@as(u32, 0), f.echo.takes);
}

test "on-device dictation: turning the switch on with the model here only turns it on" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.a.settings.set(.local_dictation, false);
    // Nothing may be fetched; under the killswitch a download would refuse.
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HARNESS_OFFLINE", "1");
    f.a.env = &env;
    dictate.setLocalEnabled(&f.a, true);
    try testing.expect(f.a.settings.get(.local_dictation));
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

test "on-device dictation: a microphone yes that comes after the switch went off starts no take" {
    if (!local.supported) return error.SkipZigTest;
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    var later: LaterMic = .{};
    f.a.dictation.local.mic = later.mic();
    dictate.toggle(&f.a);
    try testing.expectEqual(@as(u32, 1), later.asked);
    const answer = later.pending orelse return error.NotAsked;
    // While the system's question is up, the switch goes off.
    dictate.setLocalEnabled(&f.a, false);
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

test "on-device dictation: turning the switch off while a chosen copy installs keeps it off" {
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
    dictate.setLocalEnabled(&f.a, false);
    f.settle();
    try testing.expect(f.a.dictation.local.installed);
    try testing.expect(!f.a.settings.get(.local_dictation));
}

const CopyPrep = struct {
    fn prepare(d: *dl.Download) void {
        d.convert = copyConvert;
        d.free_space = GatedPrep.plenty;
    }
};

test "on-device dictation: turning the switch off and on again while a chosen copy installs leaves it on" {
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
    dictate.setLocalEnabled(&f.a, false);
    dictate.setLocalEnabled(&f.a, true);
    install_gate.set(testing.io);
    f.settle();
    try testing.expect(f.a.dictation.local.installed);
    try testing.expect(f.a.settings.get(.local_dictation));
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

test "on-device dictation: the card's rules for a paused download with the switch off, a gone file with a part, and a copy installing over a model" {
    const total = models.parakeet.bytes;
    var buf: [256]u8 = undefined;
    // Paused, switched off: no pill, still Resume and Remove.
    const paused_off = card.describe(&buf, .{ .enabled = false, .installed = false, .phase = .paused, .part_bytes = 1_000_000, .total_bytes = total });
    try testing.expect(paused_off.pill == null);
    try testing.expect(paused_off.has(.resume_download));
    try testing.expect(paused_off.has(.remove));
    // Gone from its address with part of it here: Remove deletes what came.
    const gone = card.describe(&buf, .{ .enabled = true, .installed = false, .phase = .not_found, .part_bytes = 1_000_000, .total_bytes = total });
    try testing.expect(gone.has(.remove));
    try testing.expect(!gone.has(.resume_download));
    // Still installing over a model that is here: Downloading, not Ready.
    const over = card.describe(&buf, .{ .enabled = true, .installed = true, .phase = .installing, .part_bytes = total, .total_bytes = total });
    try testing.expectEqualStrings("Downloading", (over.pill orelse return error.Missing));
}

//! Settings › Agents › NanoAttention: the in-app weights download for
//! Qwen4-35B-A3B, under nanoui's Tester. Written before the behaviour.
//! Synthetic status payloads and a scripted engine; no weights, no network,
//! and no browser (the card's link is only recorded under test).
//! Plan: docs/test-plans/native-model-download.md.
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const agents_view = @import("view_settings_agents.zig");
const flint = @import("native_flint.zig");
const testing = std.testing;

const mock_harnesses =
    \\[{"id":"graff","name":"graff","installed":true,"canInstall":false,"enabled":true,"supportsSteering":true,"steeringMode":"step-boundary","reasoningLevels":["medium","high"]}]
;

const dest = "/Users/demo/.harness/models/qwen4-35b-a3b-mlx-4bit";

/// The engine's status with Qwen4 picked and its weights not there yet,
/// carrying `entry` as the one in-app download.
fn statusWith(comptime dl: []const u8) []const u8 {
    return "{\"platformSupported\":true,\"ramSupported\":true,\"ramTier\":\"optimal\",\"totalRamGb\":128,\"minRamGb\":32,\"recommendedContext\":65536,\"maxContext\":131072,\"estimatedFootprintGb\":28,\"modelKind\":\"qwen4\",\"modelId\":\"qwen4-35b-a3b\",\"binaryAvailable\":true,\"flintBinaryAvailable\":true,\"nanoBinaryAvailable\":true," ++
        "\"checkpointDir\":\"" ++ dest ++ "\",\"checkpointValid\":false,\"checkpointHint\":\"Checkpoint folder not found: " ++ dest ++ "\"," ++
        "\"flintCheckpointDir\":\"/Users/demo/models/flint-int4\",\"flintCheckpointValid\":false,\"flintCheckpointHint\":\"Checkpoint folder not found: /Users/demo/models/flint-int4\"," ++
        "\"inklingCheckpointDir\":\"/Users/demo/models/inkling-2-mini\",\"inklingCheckpointValid\":false,\"inklingCheckpointHint\":\"Checkpoint folder not found: /Users/demo/models/inkling-2-mini\"," ++
        "\"qwen4CheckpointDir\":\"" ++ dest ++ "\",\"qwen4CheckpointValid\":false,\"qwen4CheckpointHint\":\"Checkpoint folder not found: " ++ dest ++ "\",\"qwen4DraftDetected\":false," ++
        "\"state\":\"stopped\",\"context\":65536,\"downloads\":[" ++ dl ++ "]}";
}

fn entry(comptime state: []const u8, comptime done: []const u8, comptime file: []const u8, comptime err: []const u8, comptime retryable: []const u8) []const u8 {
    return "{\"model\":\"qwen4\",\"state\":\"" ++ state ++ "\",\"bytesDone\":" ++ done ++ ",\"bytesTotal\":32945284137,\"currentFile\":" ++ file ++ ",\"destination\":\"" ++ dest ++ "\",\"error\":" ++ err ++ ",\"retryable\":" ++ retryable ++ "}";
}

const shard = "model-00003-of-00007.safetensors";
const dropped = "Couldn't download model-00004-of-00007.safetensors: the connection dropped (connection reset). 15.1 GB of 32.9 GB is kept.";
const no_space = "Not enough disk space to download Qwen4-35B-A3B: it needs 34.9 GB and 23.0 GB is free. Free 11.9 GB, then download again.";

const st_not_downloaded = statusWith(entry("not_downloaded", "0", "null", "null", "false"));
const st_cancelled = statusWith(entry("not_downloaded", "12449000000", "null", "null", "false"));
const st_downloading = statusWith(entry("downloading", "12449000000", "\"" ++ shard ++ "\"", "null", "false"));
const st_downloading_later = statusWith(entry("downloading", "19767170483", "\"model-00004-of-00007.safetensors\"", "null", "false"));
const st_paused = statusWith(entry("paused", "12449000000", "null", "null", "false"));
const st_verifying = statusWith(entry("verifying", "12449000000", "\"" ++ shard ++ "\"", "null", "false"));
const st_failed = statusWith(entry("failed", "15189683161", "\"model-00004-of-00007.safetensors\"", "\"" ++ dropped ++ "\"", "true"));
const st_no_space = statusWith(entry("failed", "0", "null", "\"" ++ no_space ++ "\"", "false"));
const st_complete =
    "{\"platformSupported\":true,\"ramSupported\":true,\"ramTier\":\"optimal\",\"totalRamGb\":128,\"minRamGb\":32,\"recommendedContext\":65536,\"maxContext\":131072,\"estimatedFootprintGb\":28,\"modelKind\":\"qwen4\",\"modelId\":\"qwen4-35b-a3b\",\"binaryAvailable\":true,\"flintBinaryAvailable\":true,\"nanoBinaryAvailable\":true," ++
    "\"checkpointDir\":\"" ++ dest ++ "\",\"checkpointValid\":true," ++
    "\"flintCheckpointDir\":\"/Users/demo/models/flint-int4\",\"flintCheckpointValid\":false," ++
    "\"inklingCheckpointDir\":\"/Users/demo/models/inkling-2-mini\",\"inklingCheckpointValid\":false," ++
    "\"qwen4CheckpointDir\":\"" ++ dest ++ "\",\"qwen4CheckpointValid\":true,\"qwen4DraftDetected\":true," ++
    "\"state\":\"stopped\",\"context\":65536,\"downloads\":[" ++ entry("complete", "32945284137", "null", "null", "false") ++ "]}";

/// A scripted engine's replies: the agents list, and `rest` (method: reply
/// pairs, comma first) for the requests under test.
fn replies(comptime status: []const u8, comptime rest: []const u8) []const u8 {
    return "{\"ListHarnesses\":" ++ mock_harnesses ++ ",\"GetNativeFlintStatus\":" ++ status ++ rest ++ "}";
}

/// Settings › Agents on a connected, scripted engine whose native status is
/// `status`.
fn open(a: *App, t: *ui.Tester, comptime status: []const u8, comptime scene: []const u8) !void {
    @import("theme.zig").registerFonts();
    a.* = .init(testing.allocator, testing.io, 1);
    a.offscreen = true;
    a.device_id = try a.gpa.dupe(u8, "local-synthetic");
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, a.gpa, scene, .{});
    a.engine.state = .connected;
    a.view.settings_open = true;
    a.settings.setSection(.harnesses);
    const h = try std.json.parseFromSlice(std.json.Value, testing.allocator, mock_harnesses, .{});
    defer h.deinit();
    agents_view.setList(a, h.value);
    const st = try std.json.parseFromSlice(std.json.Value, testing.allocator, status, .{});
    defer st.deinit();
    agents_view.setFlintStatus(a, st.value);
    try t.init(testing.allocator, .init(a, @import("view.zig").view), .{ .width = 1120, .height = 1200, .dark = false });
    settle(a, t);
}

/// Delivers the scripted engine's answers and draws until nothing is left.
fn settle(a: *App, t: *ui.Tester) void {
    t.settle(1);
    for (0..8) |_| {
        if (!a.engine.pump()) break;
        t.settle(0.2);
    }
    t.frame();
}

fn named(c: *ui.Context, label: []const u8) ?ui.A11yItem {
    for (c.a11y_items.items) |item| if (std.mem.eql(u8, item.label, label)) return item;
    return null;
}

fn countNamed(c: *ui.Context, label: []const u8) usize {
    var n: usize = 0;
    for (c.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, label)) n += 1;
    }
    return n;
}

/// How many `method` requests the app has sent, and whether the last of
/// them names `kind`.
fn sent(a: *App, comptime method: []const u8) usize {
    var n: usize = 0;
    for (a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"method\":\"" ++ method ++ "\"") != null) n += 1;
    }
    return n;
}

fn sentFor(a: *App, comptime method: []const u8, comptime kind: []const u8) bool {
    for (a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"method\":\"" ++ method ++ "\"") == null) continue;
        if (std.mem.indexOf(u8, frame, "\"modelKind\":\"" ++ kind ++ "\"") != null) return true;
    }
    return false;
}

fn expectControl(t: *ui.Tester, label: []const u8) !void {
    const item = named(&t.ctx, label) orelse {
        std.debug.print("no control named \"{s}\"\n", .{label});
        return error.MissingControl;
    };
    const rect = t.ctx.rects.get(item.id) orelse return error.MissingControlRect;
    try testing.expect(rect.h >= 32);
    // Each action is on the card once.
    try testing.expectEqual(@as(usize, 1), countNamed(&t.ctx, label));
}

fn expectNoControl(t: *ui.Tester, label: []const u8) !void {
    if (named(&t.ctx, label) != null) {
        std.debug.print("a control named \"{s}\" is shown\n", .{label});
        return error.UnexpectedControl;
    }
}

fn expectText(t: *ui.Tester, text: []const u8) !void {
    if (!t.containsText(text)) {
        std.debug.print("not on screen: \"{s}\"\n", .{text});
        return error.TextNotShown;
    }
}

fn expectNoText(t: *ui.Tester, text: []const u8) !void {
    if (t.containsText(text)) {
        std.debug.print("on screen but should not be: \"{s}\"\n", .{text});
        return error.TextShown;
    }
}

fn tipOf(t: *ui.Tester, label: []const u8) ![]const u8 {
    try t.hoverText(label);
    t.advance(1);
    t.frame();
    return t.tooltipText() orelse error.MissingTooltip;
}

// ND-45
test "native download card offers Qwen4's weights with their size and folder" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_not_downloaded, replies(st_not_downloaded, ",\"StartNativeModelDownload\":" ++ st_downloading));
    defer {
        t.deinit();
        a.deinit();
    }
    try expectControl(&t, "Download weights");
    for ([_][]const u8{ "Pause", "Resume", "Retry", "Cancel" }) |label| try expectNoControl(&t, label);
    // Said before it is pressed: how much, what, and where it goes.
    const tip = try tipOf(&t, "Download weights");
    for ([_][]const u8{ "about 33 GB", "DFlash2 draft", dest }) |want| {
        if (std.mem.indexOf(u8, tip, want) == null) {
            std.debug.print("the Download note lacks \"{s}\": \"{s}\"\n", .{ want, tip });
            return error.NoteIncomplete;
        }
    }
    try testing.expect(std.mem.indexOf(u8, tip, "browser") == null);

    try t.clickText("Download weights");
    settle(&a, &t);
    // It downloads here: a request for Qwen4, and no browser page.
    try testing.expectEqual(@as(usize, 1), sent(&a, "StartNativeModelDownload"));
    try testing.expect(sentFor(&a, "StartNativeModelDownload", "qwen4"));
    try testing.expectEqualStrings("", a.view.agents.flint_opened_url.items);
    // The engine's answer is on the card at once.
    try expectText(&t, "Downloading " ++ shard);
    try expectControl(&t, "Pause");
    try expectNoControl(&t, "Download weights");
}

// ND-46
test "native download card shows progress with Pause and Cancel while downloading" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_downloading, replies(st_downloading, ",\"PauseNativeModelDownload\":" ++ st_paused));
    defer {
        t.deinit();
        a.deinit();
    }
    try expectText(&t, "Downloading " ++ shard);
    try expectText(&t, "12.4 GB of 32.9 GB");
    try expectText(&t, "37%");
    try expectControl(&t, "Pause");
    try expectControl(&t, "Cancel");
    for ([_][]const u8{ "Download weights", "Resume", "Retry" }) |label| try expectNoControl(&t, label);
    // The setup hint ("Download the … weights (about 32 GB)") is for a card
    // with nothing under way.
    try expectNoText(&t, "pick a context window, then turn the local server on");

    // Flint INT4 and Inkling 2 Mini keep the browser link, download or not.
    inline for (.{ .{ "Flint INT4", flint.download_url }, .{ "Inkling 2 Mini", flint.inkling_download_url } }) |other| {
        try t.clickText(other[0]);
        settle(&a, &t);
        try expectControl(&t, "Download weights");
        try expectNoControl(&t, "Pause");
        try expectNoText(&t, "12.4 GB of 32.9 GB");
        const tip = try tipOf(&t, "Download weights");
        try testing.expect(std.mem.indexOf(u8, tip, "Opens " ++ other[1] ++ " in your browser") != null);
        try t.clickText("Download weights");
        settle(&a, &t);
        try testing.expectEqualStrings(other[1], a.view.agents.flint_opened_url.items);
        try testing.expectEqual(@as(usize, 0), sent(&a, "StartNativeModelDownload"));
    }

    // Back on Qwen4 the download is still there, and Pause pauses it.
    try t.clickText("Qwen4-35B-A3B");
    settle(&a, &t);
    try expectText(&t, "12.4 GB of 32.9 GB");
    try t.clickText("Pause");
    settle(&a, &t);
    try testing.expectEqual(@as(usize, 1), sent(&a, "PauseNativeModelDownload"));
    try testing.expect(sentFor(&a, "PauseNativeModelDownload", "qwen4"));
    try expectText(&t, "Paused at 12.4 GB of 32.9 GB");
    try expectControl(&t, "Resume");
    try expectNoControl(&t, "Pause");
}

// ND-47
test "native download card offers Resume and Cancel while paused" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_paused, replies(st_paused, ",\"StartNativeModelDownload\":" ++ st_downloading ++ ",\"CancelNativeModelDownload\":" ++ st_cancelled));
    defer {
        t.deinit();
        a.deinit();
    }
    try expectText(&t, "Paused at 12.4 GB of 32.9 GB");
    try expectText(&t, "37%");
    try expectControl(&t, "Resume");
    try expectControl(&t, "Cancel");
    for ([_][]const u8{ "Download weights", "Pause", "Retry" }) |label| try expectNoControl(&t, label);
    try expectNoText(&t, "Downloading ");

    try t.clickText("Resume");
    settle(&a, &t);
    try testing.expect(sentFor(&a, "StartNativeModelDownload", "qwen4"));
    try expectText(&t, "Downloading " ++ shard);
    try expectControl(&t, "Pause");

    // Cancel goes back to the offer, and says what a new download keeps.
    try t.clickText("Cancel");
    settle(&a, &t);
    try testing.expectEqual(@as(usize, 1), sent(&a, "CancelNativeModelDownload"));
    try testing.expect(sentFor(&a, "CancelNativeModelDownload", "qwen4"));
    try expectControl(&t, "Download weights");
    for ([_][]const u8{ "Pause", "Resume", "Cancel" }) |label| try expectNoControl(&t, label);
    const tip = try tipOf(&t, "Download weights");
    try testing.expect(std.mem.indexOf(u8, tip, "12.4 GB already downloaded") != null);
}

// ND-48
test "native download card says which file it is verifying" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_verifying, replies(st_verifying, ""));
    defer {
        t.deinit();
        a.deinit();
    }
    try expectText(&t, "Verifying " ++ shard);
    try expectText(&t, "12.4 GB of 32.9 GB");
    try expectNoText(&t, "Downloading ");
    try expectControl(&t, "Cancel");
    for ([_][]const u8{ "Download weights", "Resume", "Retry" }) |label| try expectNoControl(&t, label);
}

// ND-49
test "native download card names what failed and offers Retry when it can help" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_failed, replies(st_failed, ",\"StartNativeModelDownload\":" ++ st_downloading_later));
    defer {
        t.deinit();
        a.deinit();
    }
    try expectText(&t, "Couldn't download model-00004-of-00007.safetensors");
    try expectText(&t, "the connection dropped");
    // How far it got stays visible.
    try expectText(&t, "15.1 GB of 32.9 GB");
    try expectControl(&t, "Retry");
    try expectControl(&t, "Cancel");
    for ([_][]const u8{ "Download weights", "Pause", "Resume" }) |label| try expectNoControl(&t, label);
    // Never a state that reads as fine.
    try expectNoText(&t, "Downloading ");
    try expectNoText(&t, "DFlash2 draft detected");

    try t.clickText("Retry");
    settle(&a, &t);
    try testing.expect(sentFor(&a, "StartNativeModelDownload", "qwen4"));
    try expectText(&t, "Downloading model-00004-of-00007.safetensors");
    try expectText(&t, "60%");
    try expectNoText(&t, "the connection dropped");
    try expectNoControl(&t, "Retry");
}

// ND-50
test "native download card says how much disk to free and offers no Retry" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_no_space, replies(st_no_space, ""));
    defer {
        t.deinit();
        a.deinit();
    }
    try expectText(&t, "Not enough disk space to download Qwen4-35B-A3B");
    try expectText(&t, "Free 11.9 GB");
    // Retrying as things are can't succeed, so no Retry and nothing to
    // pause or cancel; the offer itself is still there for afterwards.
    for ([_][]const u8{ "Retry", "Pause", "Resume", "Cancel" }) |label| try expectNoControl(&t, label);
    try expectControl(&t, "Download weights");
    const tip = try tipOf(&t, "Download weights");
    try testing.expect(std.mem.indexOf(u8, tip, "about 33 GB") != null);
}

// ND-51
test "native download card shows the weights and no download once complete" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_complete, replies(st_complete, ""));
    defer {
        t.deinit();
        a.deinit();
    }
    try expectText(&t, "Weights: " ++ dest ++ " · DFlash2 draft detected");
    for ([_][]const u8{ "Download weights", "Pause", "Resume", "Retry", "Cancel" }) |label| try expectNoControl(&t, label);
    try expectNoText(&t, "32.9 GB of 32.9 GB");
    try expectNoText(&t, "Downloading ");
    // The folder can still be changed by hand.
    try testing.expect(named(&t.ctx, "Choose weights folder…") != null);
}

// ND-52
test "native download card follows the engine until the download ends" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_downloading, "{\"ListHarnesses\":" ++ mock_harnesses ++ ",\"GetNativeFlintStatus\":{\"$seq\":[" ++ st_downloading ++ "," ++ st_downloading_later ++ "," ++ st_complete ++ "]}}");
    defer {
        t.deinit();
        a.deinit();
    }
    try expectText(&t, "12.4 GB of 32.9 GB");
    // Nobody clicks: the card asks again as time passes (an injected clock,
    // half a second a step, a minute at most).
    var now: f64 = 100;
    var saw_later = false;
    var done = false;
    for (0..120) |_| {
        now += 0.5;
        _ = a.tick(now);
        t.advance(0.5);
        settle(&a, &t);
        if (t.containsText("60%")) saw_later = true;
        if (t.containsText("DFlash2 draft detected")) {
            done = true;
            break;
        }
    }
    try testing.expect(saw_later);
    try testing.expect(done);
    try expectNoControl(&t, "Pause");
    // Once complete it stops asking.
    const asked = sent(&a, "GetNativeFlintStatus");
    for (0..40) |_| {
        now += 0.5;
        _ = a.tick(now);
        t.advance(0.5);
        settle(&a, &t);
    }
    try testing.expectEqual(asked, sent(&a, "GetNativeFlintStatus"));
    // And it never asked more than a few times a second.
    try testing.expect(asked <= 2 * 60 * 4);
}

// ND-53
test "native download card keeps its progress across Settings pages" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_paused, replies(st_paused, ""));
    defer {
        t.deinit();
        a.deinit();
    }
    try expectText(&t, "Paused at 12.4 GB of 32.9 GB");
    a.settings.setSection(.appearance);
    settle(&a, &t);
    try expectNoText(&t, "Paused at 12.4 GB of 32.9 GB");
    a.settings.setSection(.harnesses);
    settle(&a, &t);
    try expectText(&t, "Paused at 12.4 GB of 32.9 GB");
    try expectControl(&t, "Resume");
    // Closing and reopening Settings keeps it too.
    @import("view_settings.zig").close(&a);
    settle(&a, &t);
    @import("view_settings.zig").open(&a);
    settle(&a, &t);
    try expectText(&t, "Paused at 12.4 GB of 32.9 GB");
}

// ND-54
test "native download card says why a download request failed" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_not_downloaded, replies(st_not_downloaded, ",\"StartNativeModelDownload\":{\"$err\":\"Couldn't start the Qwen4-35B-A3B download: the models folder is read-only.\"}"));
    defer {
        t.deinit();
        a.deinit();
    }
    try t.clickText("Download weights");
    settle(&a, &t);
    try testing.expectEqual(@as(usize, 1), sent(&a, "StartNativeModelDownload"));
    try expectText(&t, "Couldn't start the Qwen4-35B-A3B download: the models folder is read-only.");
    // Nothing started, so the offer stays and nothing claims progress.
    try expectControl(&t, "Download weights");
    try expectNoControl(&t, "Pause");
    try expectNoText(&t, "Downloading ");
}

// ND-55
test "native download buttons work from the keyboard" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_downloading, replies(st_downloading, ",\"PauseNativeModelDownload\":" ++ st_paused ++ ",\"StartNativeModelDownload\":" ++ st_downloading));
    defer {
        t.deinit();
        a.deinit();
    }
    const pause = named(&t.ctx, "Pause") orelse return error.MissingControl;
    t.ctx.focus = pause.id;
    t.ctx.keyboard_modality = true;
    t.key(.enter);
    settle(&a, &t);
    try testing.expectEqual(@as(usize, 1), sent(&a, "PauseNativeModelDownload"));
    const resume_item = named(&t.ctx, "Resume") orelse return error.MissingControl;
    t.ctx.focus = resume_item.id;
    t.key(.enter);
    settle(&a, &t);
    try testing.expectEqual(@as(usize, 1), sent(&a, "StartNativeModelDownload"));
    try expectControl(&t, "Pause");
}

// ---- Breaker: the mutation pass and the attack pass. The tests the plan
// marks "defect" fail as committed.

/// `s`, `n` times over.
fn repeated(comptime s: []const u8, comptime n: usize) []const u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var out: []const u8 = "";
        for (0..n) |_| out = out ++ s;
        return out;
    }
}

/// The control `label` is drawn, and wholly inside a window `w` wide.
fn expectOnScreenAcross(t: *ui.Tester, label: []const u8, w: f32) !void {
    const item = named(&t.ctx, label) orelse {
        std.debug.print("no control named \"{s}\" at width {d}\n", .{ label, w });
        return error.MissingControl;
    };
    const rect = t.ctx.rects.get(item.id) orelse return error.MissingControlRect;
    if (rect.x < 0 or rect.x + rect.w > w) {
        std.debug.print("\"{s}\" spans {d}..{d} in a window {d} wide\n", .{ label, rect.x, rect.x + rect.w, w });
        return error.ControlOffScreen;
    }
}

// ND-101 (defect)
test "native download card's badge does not ask for weights while they download" {
    if (comptime builtin.os.tag != .macos) return;
    inline for (.{ st_downloading, st_verifying }) |status| {
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try open(&a, &t, status, replies(status, ""));
        defer {
            t.deinit();
            a.deinit();
        }
        try expectText(&t, "12.4 GB of 32.9 GB");
        // The pill beside the title is the card's status. "Weights needed"
        // asks for what is already arriving.
        try expectNoText(&t, "Weights needed");
    }
}

// ND-102
test "native download card sends one request for two presses before the answer" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_not_downloaded, replies(st_not_downloaded, ",\"StartNativeModelDownload\":" ++ st_downloading));
    defer {
        t.deinit();
        a.deinit();
    }
    // What the button does, twice before the engine's answer to the first
    // is delivered.
    agents_view.downloadWeights(&a, .start);
    agents_view.downloadWeights(&a, .start);
    try testing.expectEqual(@as(usize, 1), sent(&a, "StartNativeModelDownload"));
    settle(&a, &t);
    try testing.expectEqual(@as(usize, 1), sent(&a, "StartNativeModelDownload"));
    try expectControl(&t, "Pause");
    // After the answer the card takes requests again.
    try t.clickText("Cancel");
    settle(&a, &t);
    try testing.expectEqual(@as(usize, 1), sent(&a, "CancelNativeModelDownload"));
}

// ND-103
test "native download card keeps asking while a file is verified" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_verifying, "{\"ListHarnesses\":" ++ mock_harnesses ++ ",\"GetNativeFlintStatus\":{\"$seq\":[" ++ st_verifying ++ "," ++ st_verifying ++ "," ++ st_complete ++ "]}}");
    defer {
        t.deinit();
        a.deinit();
    }
    try expectText(&t, "Verifying " ++ shard);
    var now: f64 = 100;
    var done = false;
    for (0..120) |_| {
        now += 0.5;
        _ = a.tick(now);
        t.advance(0.5);
        settle(&a, &t);
        if (t.containsText("DFlash2 draft detected")) {
            done = true;
            break;
        }
    }
    try testing.expect(done);
    try expectNoText(&t, "Verifying ");
}

// ND-104
test "native download card keeps its buttons on screen with very long and non-Latin text" {
    if (comptime builtin.os.tag != .macos) return;
    const long_file = "model-" ++ comptime repeated("x", 600) ++ ".safetensors";
    const long_err = "Couldn't download " ++ long_file ++ ": " ++ comptime repeated("the connection dropped and the server said nothing useful, ", 40) ++ "so it stopped.";
    const rtl_file = "نموذج-الأوزان-模型-00003.safetensors";
    const st_long_failed = comptime statusWith(entry("failed", "15189683161", "\"" ++ long_file ++ "\"", "\"" ++ long_err ++ "\"", "true"));
    const st_long_downloading = comptime statusWith(entry("downloading", "12449000000", "\"" ++ long_file ++ "\"", "null", "false"));
    const st_rtl_downloading = comptime statusWith(entry("downloading", "12449000000", "\"" ++ rtl_file ++ "\"", "null", "false"));
    inline for (.{
        .{ st_long_failed, "Retry" },
        .{ st_long_downloading, "Pause" },
        .{ st_rtl_downloading, "Pause" },
    }) |case| {
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try open(&a, &t, case[0], replies(case[0], ""));
        defer {
            t.deinit();
            a.deinit();
        }
        // A narrow window, the usual one, and a fullscreen one.
        inline for (.{ .{ 820, 620 }, .{ 1120, 920 }, .{ 2560, 1440 } }) |size| {
            t.resize(size[0], size[1]);
            settle(&a, &t);
            try expectOnScreenAcross(&t, case[1], size[0]);
            try expectOnScreenAcross(&t, "Cancel", size[0]);
            try expectText(&t, "GB of 32.9 GB");
        }
    }
    // The non-Latin name is shown as it is.
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_rtl_downloading, replies(st_rtl_downloading, ""));
    defer {
        t.deinit();
        a.deinit();
    }
    try expectText(&t, "Downloading " ++ rtl_file);
}

// ND-105 (defect)
test "native download card states the size and folder when the folder's path is long" {
    if (comptime builtin.os.tag != .macos) return;
    // A legal path, about 400 bytes.
    const long_dest = "/Volumes/Synthetic" ++ comptime repeated("/a-rather-long-folder-name", 14) ++ "/qwen4-35b-a3b-mlx-4bit";
    const long_entry = "{\"model\":\"qwen4\",\"state\":\"not_downloaded\",\"bytesDone\":12449000000,\"bytesTotal\":32945284137,\"currentFile\":null,\"destination\":\"" ++ long_dest ++ "\",\"error\":null,\"retryable\":false}";
    const status = comptime statusWith(long_entry);
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, status, replies(status, ""));
    defer {
        t.deinit();
        a.deinit();
    }
    try expectControl(&t, "Download weights");
    try t.hoverText("Download weights");
    t.advance(1);
    t.frame();
    const tip = t.tooltipText() orelse "";
    for ([_][]const u8{ "about 33 GB", "qwen4-35b-a3b-mlx-4bit", "12.4 GB already downloaded" }) |want| {
        if (std.mem.indexOf(u8, tip, want) == null) {
            std.debug.print("with a {d}-byte folder path the Download note lacks \"{s}\": \"{s}\"\n", .{ long_dest.len, want, tip });
            return error.NoteIncomplete;
        }
    }
}

// ND-106 (defect)
test "native download card says the engine is not connected instead of ignoring a click" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_paused, replies(st_paused, ",\"StartNativeModelDownload\":" ++ st_downloading));
    defer {
        t.deinit();
        a.deinit();
    }
    a.engine.state = .disconnected;
    settle(&a, &t);
    // Not offering the button while offline would do as well.
    if (named(&t.ctx, "Resume") == null) return;
    try t.clickText("Resume");
    settle(&a, &t);
    try testing.expectEqual(@as(usize, 0), sent(&a, "StartNativeModelDownload"));
    if (!t.containsText("not connected") and !t.containsText("offline")) {
        std.debug.print("Resume is shown with the engine disconnected, and clicking it changes nothing and says nothing\n", .{});
        return error.SilentClick;
    }
}

/// Every file is on disk with its size, and the engine did not accept the
/// folder as Qwen4's weights.
const st_complete_not_accepted = statusWith(entry("complete", "32945284137", "null", "null", "false"));

// ND-113
test "native download card says why finished weights were not accepted" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_complete_not_accepted, replies(st_complete_not_accepted, ""));
    defer {
        t.deinit();
        a.deinit();
    }
    // The engine's reason stays on the card; nothing reads as fetched and fine.
    try expectText(&t, "Checkpoint folder not found: " ++ dest);
    try expectNoText(&t, "DFlash2 draft detected");
    try expectNoText(&t, "Downloading ");
}

// ND-114 (defect)
test "native download card offers a way on when finished weights were not accepted" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try open(&a, &t, st_complete_not_accepted, replies(st_complete_not_accepted, ",\"StartNativeModelDownload\":" ++ st_verifying));
    defer {
        t.deinit();
        a.deinit();
    }
    // Starting again is what hashes the files and fetches a wrong one anew,
    // so some control has to start it.
    const way_on = for ([_][]const u8{ "Download weights", "Retry", "Resume", "Verify weights", "Check weights" }) |label| {
        if (named(&t.ctx, label) != null) break label;
    } else {
        std.debug.print("the files are all there, the engine does not accept them, and no control on the card starts the download again to check them\n", .{});
        return error.NoWayOn;
    };
    try t.clickText(way_on);
    settle(&a, &t);
    try testing.expectEqual(@as(usize, 1), sent(&a, "StartNativeModelDownload"));
}

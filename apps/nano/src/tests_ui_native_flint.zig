//! Settings › Agents › Native Flint managed server + unified-memory UI tests
//! (macOS Apple Silicon only; synthetic payloads, no real weights or engine).
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const agents_view = @import("view_settings_agents.zig");
const testing = std.testing;

const mock_harnesses =
    \\[{"id":"graff","name":"graff","installed":true,"canInstall":false,"enabled":true,"supportsSteering":true,"steeringMode":"step-boundary","reasoningLevels":["medium","high"]}]
;

const status_stopped_128gb =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"optimal","totalRamGb":128,"minRamGb":32,"recommendedContext":65536,"maxContext":131072,"estimatedFootprintGb":37,"modelKind":"flint","binaryAvailable":true,"flintBinaryAvailable":true,"nanoBinaryAvailable":true,"checkpointDir":"/Users/demo/models/flint-int4","checkpointValid":true,"flintCheckpointDir":"/Users/demo/models/flint-int4","flintCheckpointValid":true,"inklingCheckpointDir":"/Users/demo/models/inkling-2-mini","inklingCheckpointValid":true,"qwen4CheckpointDir":"/Users/demo/models/qwen4-35b-a3b-mlx-4bit","qwen4CheckpointValid":true,"qwen4DraftDetected":true,"state":"stopped","context":65536}
;

const status_running_128gb =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"optimal","totalRamGb":128,"minRamGb":32,"recommendedContext":65536,"maxContext":131072,"estimatedFootprintGb":37,"modelKind":"flint","binaryAvailable":true,"flintBinaryAvailable":true,"nanoBinaryAvailable":true,"checkpointDir":"/Users/demo/models/flint-int4","checkpointValid":true,"flintCheckpointDir":"/Users/demo/models/flint-int4","flintCheckpointValid":true,"inklingCheckpointDir":"/Users/demo/models/inkling-2-mini","inklingCheckpointValid":true,"qwen4CheckpointDir":"/Users/demo/models/qwen4-35b-a3b-mlx-4bit","qwen4CheckpointValid":true,"qwen4DraftDetected":true,"state":"running","context":65536,"endpointUrl":"http://127.0.0.1:41234/v1/chat/completions"}
;

const status_running_inkling =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"optimal","totalRamGb":128,"minRamGb":32,"recommendedContext":65536,"maxContext":131072,"estimatedFootprintGb":27,"modelKind":"inkling","modelId":"inkling-2-mini","binaryAvailable":true,"flintBinaryAvailable":true,"nanoBinaryAvailable":true,"checkpointDir":"/Users/demo/models/inkling-2-mini","checkpointValid":true,"flintCheckpointDir":"/Users/demo/models/flint-int4","flintCheckpointValid":true,"inklingCheckpointDir":"/Users/demo/models/inkling-2-mini","inklingCheckpointValid":true,"qwen4CheckpointDir":"/Users/demo/models/qwen4-35b-a3b-mlx-4bit","qwen4CheckpointValid":true,"qwen4DraftDetected":true,"state":"running","context":32768,"endpointUrl":"http://127.0.0.1:41235/v1/chat/completions"}
;

const status_running_qwen4 =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"optimal","totalRamGb":128,"minRamGb":32,"recommendedContext":65536,"maxContext":131072,"estimatedFootprintGb":28,"modelKind":"qwen4","modelId":"qwen4-35b-a3b","binaryAvailable":true,"flintBinaryAvailable":true,"nanoBinaryAvailable":true,"checkpointDir":"/Users/demo/models/qwen4-35b-a3b-mlx-4bit","checkpointValid":true,"flintCheckpointDir":"/Users/demo/models/flint-int4","flintCheckpointValid":true,"inklingCheckpointDir":"/Users/demo/models/inkling-2-mini","inklingCheckpointValid":true,"qwen4CheckpointDir":"/Users/demo/models/qwen4-35b-a3b-mlx-4bit","qwen4CheckpointValid":true,"qwen4DraftDetected":true,"state":"running","context":65536,"endpointUrl":"http://127.0.0.1:41236/v1/chat/completions"}
;

const status_low_ram_16gb =
    \\{"platformSupported":true,"ramSupported":false,"ramTier":"insufficient_ram","totalRamGb":16,"minRamGb":32,"recommendedContext":0,"maxContext":0,"estimatedFootprintGb":25,"binaryAvailable":true,"checkpointDir":"/Users/demo/models/flint-int4","checkpointValid":true,"state":"stopped","context":0}
;

const status_tight_32gb =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"tight","totalRamGb":32,"minRamGb":32,"recommendedContext":8192,"maxContext":16384,"estimatedFootprintGb":25,"binaryAvailable":true,"checkpointDir":"/Users/demo/models/flint-int4","checkpointValid":true,"state":"stopped","context":8192}
;

fn openSettingsAgents(a: *App, t: *ui.Tester, dark: bool, status_json: []const u8) !void {
    @import("theme.zig").registerFonts();
    a.* = .init(testing.allocator, testing.io, 1);
    a.dark = dark;
    a.view.settings_open = true;
    a.settings.setSection(.harnesses);
    const h = try std.json.parseFromSlice(std.json.Value, testing.allocator, mock_harnesses, .{});
    defer h.deinit();
    agents_view.setList(a, h.value);
    const st = try std.json.parseFromSlice(std.json.Value, testing.allocator, status_json, .{});
    defer st.deinit();
    agents_view.setFlintStatus(a, st.value);
    try t.init(testing.allocator, .init(a, @import("view.zig").view), .{ .width = 1120, .height = 1200, .dark = dark });
    t.settle(1);
}

fn snap(t: *ui.Tester, name: []const u8) void {
    const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
    var buf: [1024]u8 = undefined;
    const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
    t.screenshot(path) catch {};
}

test "Native Flint card shows RAM headroom, context pills, and running route on macOS" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openSettingsAgents(&a, &t, false, status_stopped_128gb);
    defer {
        t.deinit();
        a.deinit();
    }
    try testing.expect(t.hasText("NanoAttention"));
    try testing.expect(t.hasText("Flint INT4"));
    try testing.expect(t.hasText("Inkling 2 Mini"));
    try testing.expect(t.hasText("Qwen4-35B-A3B"));
    try testing.expect(t.hasText("Off"));
    try testing.expect(t.containsText("128 GB unified memory"));
    try testing.expect(t.hasText("64K"));
    try testing.expect(t.hasText("128K"));
    try testing.expect(t.hasText("Choose weights folder…"));
    snap(&t, "native-flint-stopped-light");

    // Picking another context updates the live RAM estimate.
    try t.clickText("32K");
    t.settle(1);
    try testing.expect(t.containsText("~31 GB estimated for 32K context"));

    // Switching to Inkling 2 Mini updates RAM footprint, weights path, and route label.
    try t.clickText("Inkling 2 Mini");
    t.settle(1);
    try testing.expect(t.containsText("~27 GB estimated for 32K context"));
    try testing.expect(t.containsText("Weights: /Users/demo/models/inkling-2-mini"));
    snap(&t, "native-inkling-stopped-light");

    // Switching to Qwen4-35B-A3B updates RAM footprint, weights path, and DFlash2 detection.
    try t.clickText("Qwen4-35B-A3B");
    t.settle(1);
    try testing.expect(t.containsText("~26 GB estimated for 32K context"));
    try testing.expect(t.containsText("Weights: /Users/demo/models/qwen4-35b-a3b-mlx-4bit · DFlash2 draft detected"));
    snap(&t, "native-qwen4-stopped-light");

    // Switch back to Flint and simulate running state.
    try t.clickText("Flint INT4");
    t.settle(1);
    const running = try std.json.parseFromSlice(std.json.Value, testing.allocator, status_running_128gb, .{});
    defer running.deinit();
    agents_view.setFlintStatus(&a, running.value);
    t.settle(1);
    try testing.expect(t.hasText("Running"));
    try testing.expect(t.containsText("Active in Graff as nanoattention/flint"));
    snap(&t, "native-flint-running-light");

    // Simulate running Inkling 2 Mini state.
    const running_inkling = try std.json.parseFromSlice(std.json.Value, testing.allocator, status_running_inkling, .{});
    defer running_inkling.deinit();
    agents_view.setFlintStatus(&a, running_inkling.value);
    t.settle(1);
    try testing.expect(t.hasText("Running"));
    try testing.expect(t.containsText("Active in Graff as nanoattention/inkling-2-mini"));
    snap(&t, "native-inkling-running-light");

    // Simulate running Qwen4-35B-A3B + DFlash2 state.
    const running_qwen4 = try std.json.parseFromSlice(std.json.Value, testing.allocator, status_running_qwen4, .{});
    defer running_qwen4.deinit();
    agents_view.setFlintStatus(&a, running_qwen4.value);
    t.settle(1);
    try testing.expect(t.hasText("Running"));
    try testing.expect(t.containsText("Active in Graff as nanoattention/qwen4-35b-a3b · DFlash2 draft"));
    snap(&t, "native-qwen4-running-light");
}

test "Native Flint card blocks low-RAM Macs and caps 32 GB Macs cleanly" {
    if (comptime builtin.os.tag != .macos) return;
    {
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openSettingsAgents(&a, &t, false, status_low_ram_16gb);
        defer {
            t.deinit();
            a.deinit();
        }
        try testing.expect(t.hasText("Needs 32 GB RAM"));
        try testing.expect(t.containsText("16 GB unified memory"));
        try testing.expect(!t.hasText("64K"));
        snap(&t, "native-flint-lowram-light");
    }
    {
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openSettingsAgents(&a, &t, true, status_tight_32gb);
        defer {
            t.deinit();
            a.deinit();
        }
        try testing.expect(t.containsText("Tight fit on 32 GB Macs"));
        // Clicking a capped preset (32K on a 32 GB Mac) must not select it.
        try t.clickText("32K");
        t.settle(1);
        try testing.expect(t.containsText("~25 GB estimated for 8K context"));
        snap(&t, "native-flint-tight-dark");
    }
}

fn named(c: *ui.Context, label: []const u8) ?ui.A11yItem {
    for (c.a11y_items.items) |item| if (std.mem.eql(u8, item.label, label)) return item;
    return null;
}

const Kind = @import("native_flint.zig").ModelKind;

test "NanoAttention model choice and buttons are 32-point keyboard controls" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openSettingsAgents(&a, &t, false, status_stopped_128gb);
    defer {
        t.deinit();
        a.deinit();
    }
    for ([_][]const u8{ "Flint INT4", "Inkling 2 Mini", "Qwen4-35B-A3B", "Download weights", "Choose weights folder…" }) |label| {
        const item = named(&t.ctx, label) orelse return error.MissingControl;
        const rect = t.ctx.rects.get(item.id) orelse return error.MissingControlRect;
        try testing.expect(rect.h >= 32);
    }
    try testing.expect(t.containsText("~37 GB estimated for 64K context"));
    // Arrow keys move focus without choosing; Enter chooses.
    t.ctx.focus = named(&t.ctx, "Flint INT4").?.id;
    t.ctx.keyboard_modality = true;
    t.key(.right);
    try testing.expectEqual(named(&t.ctx, "Inkling 2 Mini").?.id, t.ctx.focus);
    try testing.expectEqual(@as(?Kind, .flint), a.view.agents.flint_model);
    t.key(.enter);
    t.settle(0.1);
    try testing.expectEqual(@as(?Kind, .inkling), a.view.agents.flint_model);
    try testing.expect(t.containsText("~31 GB estimated for 64K context"));
    try testing.expect(t.containsText("Weights: /Users/demo/models/inkling-2-mini"));
    t.key(.right);
    try testing.expectEqual(named(&t.ctx, "Qwen4-35B-A3B").?.id, t.ctx.focus);
    t.key(.enter);
    t.settle(0.1);
    try testing.expectEqual(@as(?Kind, .qwen4), a.view.agents.flint_model);
    try testing.expect(t.containsText("~28 GB estimated for 64K context"));
    // The download says where it leads and how big it is before it opens.
    try t.hoverText("Download weights");
    t.advance(1);
    t.frame();
    const tip = t.tooltipText() orelse return error.MissingTooltip;
    try testing.expect(std.mem.indexOf(u8, tip, "about 32 GB") != null);
    try testing.expect(std.mem.indexOf(u8, tip, "32 GB of unified memory") != null);
}

const status_inkling_runtime_missing =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"optimal","totalRamGb":128,"minRamGb":32,"recommendedContext":65536,"maxContext":131072,"estimatedFootprintGb":37,"modelKind":"flint","binaryAvailable":true,"flintBinaryAvailable":true,"nanoBinaryAvailable":false,"checkpointDir":"/Users/demo/models/flint-int4","checkpointValid":true,"flintCheckpointDir":"/Users/demo/models/flint-int4","flintCheckpointValid":true,"inklingCheckpointDir":"/Users/demo/models/inkling-2-mini","inklingCheckpointValid":false,"inklingCheckpointHint":"Checkpoint folder not found: /Users/demo/models/inkling-2-mini","state":"stopped","context":32768}
;

const status_inkling_weights_needed =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"good","totalRamGb":64,"minRamGb":32,"recommendedContext":32768,"maxContext":65536,"estimatedFootprintGb":27,"modelKind":"inkling","binaryAvailable":true,"flintBinaryAvailable":true,"nanoBinaryAvailable":true,"checkpointDir":"/Users/demo/models/flint-int4","checkpointValid":false,"checkpointHint":"/Users/demo/models/flint-int4 holds Flint INT4 weights, not Inkling 2 Mini. Choose a folder of Inkling 2 Mini weights or switch the model.","flintCheckpointDir":"/Users/demo/models/flint-int4","flintCheckpointValid":true,"inklingCheckpointDir":"/Users/demo/models/flint-int4","inklingCheckpointValid":false,"inklingCheckpointHint":"/Users/demo/models/flint-int4 holds Flint INT4 weights, not Inkling 2 Mini. Choose a folder of Inkling 2 Mini weights or switch the model.","state":"stopped","context":32768}
;

const status_inkling_failed =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"good","totalRamGb":64,"minRamGb":32,"recommendedContext":32768,"maxContext":65536,"estimatedFootprintGb":27,"modelKind":"inkling","binaryAvailable":true,"flintBinaryAvailable":true,"nanoBinaryAvailable":true,"checkpointDir":"/Users/demo/models/inkling-2-mini","checkpointValid":true,"flintCheckpointValid":false,"inklingCheckpointDir":"/Users/demo/models/inkling-2-mini","inklingCheckpointValid":true,"state":"error","context":32768,"error":"The nano worker exited while loading /Users/demo/models/inkling-2-mini. Turn the server on again to retry."}
;

const status_unsupported =
    \\{"platformSupported":false,"ramSupported":false,"ramTier":"unsupported_platform","totalRamGb":16,"minRamGb":32,"recommendedContext":0,"maxContext":0,"estimatedFootprintGb":25,"modelKind":"flint","binaryAvailable":false,"state":"stopped","context":0}
;

test "NanoAttention card states each model's setup honestly" {
    if (comptime builtin.os.tag != .macos) return;
    {
        // Not installed: no `nano` runtime; Inkling can't be turned on.
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openSettingsAgents(&a, &t, false, status_inkling_runtime_missing);
        defer {
            t.deinit();
            a.deinit();
        }
        try testing.expect(!t.hasText("Runtime missing"));
        try t.clickText("Inkling 2 Mini");
        t.settle(0.1);
        try testing.expect(t.hasText("Runtime missing"));
        try testing.expect(t.containsText("CodeGraff couldn’t find `nano`"));
        try testing.expect(t.containsText("Reinstall CodeGraff"));
        try testing.expect(t.containsText("NANO_BINARY"));
        try testing.expect(!@import("native_flint.zig").canStartFor(&a.view.agents.flint_status, .inkling, 32_768, false));
    }
    {
        // Weights needed: the engine's reason, then what to fetch and its size.
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openSettingsAgents(&a, &t, true, status_inkling_weights_needed);
        defer {
            t.deinit();
            a.deinit();
        }
        try testing.expect(t.hasText("Weights needed"));
        try testing.expect(t.containsText("holds Flint INT4 weights, not Inkling 2 Mini"));
        try testing.expect(t.containsText("about 20 GB"));
        // The other model's weights are fine, and its pill says so.
        try t.clickText("Flint INT4");
        t.settle(0.1);
        try testing.expect(!t.hasText("Weights needed"));
        try testing.expect(!t.containsText("holds Flint INT4 weights"));
    }
    {
        // Failed: the engine's reason, never a quiet "Off".
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openSettingsAgents(&a, &t, false, status_inkling_failed);
        defer {
            t.deinit();
            a.deinit();
        }
        try testing.expect(t.hasText("Error"));
        try testing.expect(t.containsText("The nano worker exited while loading"));
    }
    {
        // Unsupported on this machine: no model choice to make.
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openSettingsAgents(&a, &t, false, status_unsupported);
        defer {
            t.deinit();
            a.deinit();
        }
        try testing.expect(t.hasText("Apple Silicon only"));
        try testing.expect(named(&t.ctx, "Inkling 2 Mini") == null);
        try testing.expect(named(&t.ctx, "Qwen4-35B-A3B") == null);
        try testing.expect(t.containsText("Requires macOS on Apple Silicon"));
    }
    {
        // Running: the model can't change under the server.
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openSettingsAgents(&a, &t, false, status_running_inkling);
        defer {
            t.deinit();
            a.deinit();
        }
        try testing.expect(t.containsText("Active in Graff as nanoattention/inkling-2-mini"));
        try t.clickText("Flint INT4");
        t.settle(0.1);
        try testing.expectEqual(@as(?Kind, .inkling), a.view.agents.flint_model);
        try testing.expect(t.containsText("Active in Graff as nanoattention/inkling-2-mini"));
    }
}

const status_spark_256gb_blocked =
    \\{"platformSupported":true,"ramSupported":false,"ramTier":"insufficient_ram","totalRamGb":256,"totalRamBytes":274877906944,"metalBudgetGb":230,"minRamGb":512,"recommendedContext":0,"maxContext":0,"estimatedFootprintGb":368,"modelKind":"spark","modelId":"muse-spark","binaryAvailable":true,"flintBinaryAvailable":true,"sparkBinaryAvailable":true,"checkpointDir":"/tmp/muse-spark-open-816b-a42b","checkpointValid":true,"flintCheckpointDir":"/tmp/flint-int4","flintCheckpointValid":true,"sparkCheckpointDir":"/tmp/muse-spark-open-816b-a42b","sparkCheckpointValid":true,"sparkDraftDetected":true,"state":"stopped","context":0}
;

test "NanoAttention card blocks Spark on 256 GB Mac with 512 GB badge" {
    if (comptime builtin.os.tag != .macos) return;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openSettingsAgents(&a, &t, false, status_spark_256gb_blocked);
    defer {
        t.deinit();
        a.deinit();
    }
    try testing.expect(t.hasText("Needs 512 GB RAM"));
    try testing.expect(t.containsText("256 GB unified memory"));
    try testing.expect(t.containsText("needs at least 512 GB"));
    try testing.expect(t.containsText("DFlash2 draft detected"));
    // 256 GB Macs still allow choosing a compatible 2-bit Spark checkpoint folder.
    try testing.expect(t.hasText("Choose weights folder…"));
    // Switching away from blocked Spark to Flint restores Flint's 128K context and startability.
    try t.clickText("Flint INT4");
    t.settle(0.1);
    try testing.expect(t.hasText("Off"));
    try testing.expect(t.hasText("128K"));
    try testing.expect(@import("native_flint.zig").canStartFor(&a.view.agents.flint_status, .flint, 65_536, false));
}

const status_glimmer_128gb =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"optimal","totalRamGb":128,"totalRamBytes":137438953472,"metalBudgetGb":115,"minRamGb":32,"recommendedContext":65536,"maxContext":131072,"estimatedFootprintGb":27,"modelKind":"glimmer","modelId":"muse-glimmer-1.5-30b","binaryAvailable":true,"flintBinaryAvailable":true,"nanoBinaryAvailable":true,"glimmerBinaryAvailable":true,"sparkBinaryAvailable":true,"checkpointDir":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-int4","checkpointValid":true,"glimmerCheckpointDir":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-int4","glimmerCheckpointValid":true,"glimmerDraftDetected":true,"glimmerInt8CheckpointDir":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-mlx-8bit","glimmerInt8CheckpointValid":false,"glimmerInt8CheckpointHint":"Checkpoint folder not found: /Users/demo/.harness/models/muse-glimmer-1.5-30b-mlx-8bit","glimmerInt8DraftDetected":false,"state":"stopped","context":65536,"downloads":[{"model":"glimmer","state":"complete","bytesDone":17799248684,"bytesTotal":17799248684,"currentFile":null,"destination":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-int4","error":null,"retryable":false},{"model":"glimmer_int8","state":"downloading","bytesDone":19500000000,"bytesTotal":39013826034,"currentFile":"model-00004-of-00007.safetensors","destination":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-mlx-8bit","error":null,"retryable":false}]}
;

const status_glimmer_32gb =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"tight","totalRamGb":32,"totalRamBytes":34359738368,"metalBudgetGb":29,"minRamGb":32,"recommendedContext":8192,"maxContext":16384,"estimatedFootprintGb":20,"modelKind":"glimmer","modelId":"muse-glimmer-1.5-30b","binaryAvailable":true,"glimmerBinaryAvailable":true,"checkpointDir":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-int4","checkpointValid":true,"glimmerCheckpointDir":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-int4","glimmerCheckpointValid":true,"glimmerDraftDetected":true,"glimmerInt8CheckpointDir":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-mlx-8bit","glimmerInt8CheckpointValid":true,"glimmerInt8DraftDetected":true,"state":"stopped","context":8192}
;

test "NanoAttention card renders 5-tab family picker with Glimmer INT4/INT8 precision row and 48 GB RAM guard" {
    if (comptime builtin.os.tag != .macos) return;
    {
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openSettingsAgents(&a, &t, false, status_glimmer_128gb);
        defer {
            t.deinit();
            a.deinit();
        }
        // Top-level Model row has 5 family tabs.
        for ([_][]const u8{ "Flint INT4", "Inkling 2 Mini", "Qwen4-35B-A3B", "Muse-Glimmer", "Muse-Spark" }) |label| {
            try testing.expect(named(&t.ctx, label) != null);
        }
        // Precision row appears for Glimmer with INT4 & INT8 options.
        try testing.expect(t.hasText("Precision"));
        try testing.expect(named(&t.ctx, "INT4 · 18 GB") != null);
        try testing.expect(named(&t.ctx, "INT8 · 39 GB") != null);
        try testing.expect(t.containsText("~27 GB estimated for 64K context"));
        try testing.expect(t.containsText("Weights: /Users/demo/.harness/models/muse-glimmer-1.5-30b-int4 · DFlash2 draft detected"));

        // Switching to INT8 updates model, footprint, and shows INT8's in-app download progress.
        try t.clickText("INT8 · 39 GB");
        t.settle(0.1);
        try testing.expectEqual(@as(?Kind, .glimmer_int8), a.view.agents.flint_model);
        try testing.expect(t.containsText("~47 GB estimated for 64K context"));
        try testing.expect(t.containsText("Downloading model-00004-of-00007.safetensors"));
        try testing.expect(t.containsText("19.5 GB of 39.0 GB"));

        // Switching away to Flint hides the Precision row.
        try t.clickText("Flint INT4");
        t.settle(0.1);
        try testing.expect(!t.hasText("Precision"));
        try testing.expect(named(&t.ctx, "INT4 · 18 GB") == null);
        try testing.expect(named(&t.ctx, "INT8 · 39 GB") == null);
    }
    {
        // 32 GB Mac: Glimmer INT4 is startable ("Off"), while switching to INT8 triggers "Needs 48 GB RAM".
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openSettingsAgents(&a, &t, true, status_glimmer_32gb);
        defer {
            t.deinit();
            a.deinit();
        }
        try testing.expect(t.hasText("Off"));
        try testing.expect(@import("native_flint.zig").canStartFor(&a.view.agents.flint_status, .glimmer, 8_192, false));

        try t.clickText("INT8 · 39 GB");
        t.settle(0.1);
        try testing.expectEqual(@as(?Kind, .glimmer_int8), a.view.agents.flint_model);
        try testing.expect(t.hasText("Needs 48 GB RAM"));
        try testing.expect(t.containsText("needs at least 48 GB"));
        try testing.expect(!@import("native_flint.zig").canStartFor(&a.view.agents.flint_status, .glimmer_int8, 8_192, false));
    }
}

const status_glimmer_48gb_64k =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"good","totalRamGb":48,"totalRamBytes":51539607552,"metalBudgetGb":43,"minRamGb":32,"recommendedContext":32768,"maxContext":65536,"estimatedFootprintGb":27,"modelKind":"glimmer","modelId":"muse-glimmer-1.5-30b","binaryAvailable":true,"glimmerBinaryAvailable":true,"checkpointDir":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-int4","checkpointValid":true,"glimmerCheckpointDir":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-int4","glimmerCheckpointValid":true,"glimmerDraftDetected":true,"glimmerInt8CheckpointDir":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-mlx-8bit","glimmerInt8CheckpointValid":true,"glimmerInt8DraftDetected":true,"state":"stopped","context":65536}
;

test "NanoAttention startFlint sends clamped 32K context when switching to Glimmer INT8 on a 48 GB Mac" {
    if (comptime builtin.os.tag != .macos) return;
    const flint = @import("native_flint.zig");
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openSettingsAgents(&a, &t, false, status_glimmer_48gb_64k);
    defer {
        t.deinit();
        a.deinit();
    }
    a.offscreen = true;
    const replies =
        \\{"GetKeepAwake":{"supported":true,"enabled":false}}
    ;
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, a.gpa, replies, .{});
    a.engine.state = .connected;
    // Connecting inserts the keep-awake card above NanoAttention. Resolve
    // its reply before targeting the precision control by its on-screen rect.
    t.frame(); // Issue GetKeepAwake. The next frame delivers its reply.
    t.settle(0.2);
    try testing.expectEqual(@as(?bool, false), a.view.agents.awake.enabled);

    // On a 48 GB Mac, Glimmer INT4 is at 64K, while switching to INT8 caps max context at 32K.
    try testing.expectEqual(@as(u32, 65_536), flint.effectiveContextFor(&a.view.agents.flint_status, .glimmer, null));
    try testing.expectEqual(@as(u32, 32_768), flint.effectiveContextFor(&a.view.agents.flint_status, .glimmer_int8, null));

    try t.clickText("INT8 · 39 GB");
    t.settle(0.1);
    try testing.expectEqual(@as(?Kind, .glimmer_int8), a.view.agents.flint_model);
    try testing.expectEqual(@as(?u32, null), a.view.agents.flint_context);
    try testing.expect(t.containsText("~43 GB estimated for 32K context"));

    agents_view.startFlint(&a);
    var saw_start = false;
    for (a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"method\":\"StartNativeFlint\"") == null) continue;
        saw_start = true;
        try testing.expect(std.mem.indexOf(u8, frame, "\"modelKind\":\"glimmer_int8\"") != null);
        try testing.expect(std.mem.indexOf(u8, frame, "\"context\":32768") != null);
        try testing.expect(std.mem.indexOf(u8, frame, "\"context\":65536") == null);
    }
    try testing.expect(saw_start);
}

//! Synthetic model status through the real RPC mux and transcript renderer.
const std = @import("std");
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const native = @import("native_flint.zig");

const method = "GetNativeGlimmerProgress";
const loading =
    \\{"model":"glimmer","phase":"loading","current":0,"total":0}
;
const prefill =
    \\{"model":"glimmer","phase":"prefill","current":137,"total":512}
;
const decode =
    \\{"model":"glimmer","phase":"decode","current":23,"total":4096}
;
const load_label = "Local Glimmer · Loading model";
const read_label = "Local Glimmer · Reading prompt · 137/512 tokens";
const generate_label = "Local Glimmer · Generating · 23 tokens";
const fallback = "Working out the next step";

fn start(h: *Harness, comptime replies: []const u8) !void {
    try h.init(false);
    errdefer h.deinit();
    for (h.a.chats.items) |*ch| {
        ch.harness = "graff";
        ch.model = native.glimmer_model;
    }
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"a","status":"working"},{"chatId":"b","status":"working"}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    for (h.a.sessions.items) |*s| {
        s.started_ms = h.a.nowMs();
        s.updated_ms = h.a.nowMs();
    }
    const prompt = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Summarize these notes."}]}]}
    , .{});
    defer prompt.deinit();
    try h.a.transcript.apply(prompt.value);
    const scene = "{\"" ++ method ++ "\":{\"$seq\":[" ++ replies ++ "]}}";
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, scene, .{});
    h.a.engine.state = .connected;
}

/// A scene delivers replies on the frame after a call. Only the simulated
/// UI clock advances, independently of how long a machine takes to render.
fn step(h: *Harness, seconds: f64) void {
    h.t.time += seconds;
    h.t.frame();
    h.t.frame();
    h.t.frame();
}

/// A device switch can poll immediately or after the previous call settles.
/// Check the destination of the latest request either way.
fn calls(h: *Harness, count: ?usize, target: ?[]const u8) !void {
    var seen: usize = 0;
    var frames = std.mem.reverseIterator(h.a.engine.sent.items);
    while (frames.next()) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;
        const name = obj.get("method") orelse continue;
        try testing.expect(!std.mem.eql(u8, name.string, "GetNativeFlintStatus"));
        if (!std.mem.eql(u8, name.string, method)) continue;
        seen += 1;
        if (seen != 1) continue;
        const device = obj.get("params").?.object.get("targetDeviceId");
        if (target) |want| {
            try testing.expectEqualStrings(want, (device orelse return error.MissingProgressDevice).string);
        } else try testing.expect(device == null or device.? == .null);
    }
    if (count) |n| try testing.expectEqual(n, seen) else try testing.expect(seen > 0);
}

fn expectProgress(h: *Harness, label: []const u8) !void {
    const nodes = h.t.ctx.nodes.items;
    const viewport = h.t.ctx.rects.get(h.a.view.jump_box) orelse return error.MissingTranscript;
    var found: usize = 0;
    for (nodes) |n| {
        if (n.content != .text or !std.mem.startsWith(u8, n.content.text.str, "Local Glimmer")) continue;
        found += 1;
        try testing.expectEqualStrings(label, n.content.text.str);
        try testing.expect(n.rect.y >= viewport.y and n.rect.y + n.rect.h <= viewport.y + viewport.h);
        try testing.expect(n.rect.x >= viewport.x and n.rect.x + n.rect.w <= viewport.x + viewport.w + 1);
        // Keep the elapsed timer beside progress in the usual single action slot.
        const line = nodes[n.parent];
        try testing.expectEqual(@import("view_working.zig").action_height, nodes[line.parent].rect.h);
        var sibling = line.first_child;
        while (sibling != std.math.maxInt(u32)) : (sibling = nodes[sibling].next) {
            const part = nodes[sibling].content;
            if (part == .text and std.mem.endsWith(u8, part.text.str, "s") and part.text.str.len > 1 and std.ascii.isDigit(part.text.str[0])) break;
        } else return error.MissingProgressTimer;
    }
    try testing.expectEqual(@as(usize, 1), found);
    try testing.expect(!h.t.containsText(fallback));
}

test "glimmer progress: the working row follows real phases and never treats the output limit as a goal" {
    var h: Harness = undefined;
    try start(&h, loading ++ "," ++ prefill ++ "," ++ decode);
    defer h.deinit();
    step(&h, 0);
    try expectProgress(&h, load_label);
    step(&h, 1.1);
    try expectProgress(&h, read_label);
    step(&h, 1.1);
    try expectProgress(&h, generate_label);
    try calls(&h, 3, null);
}

test "glimmer progress: one request in flight and at most one poll per second" {
    var h: Harness = undefined;
    try start(&h, prefill ++ "," ++ decode);
    defer h.deinit();
    h.a.engine.hold = true;
    step(&h, 0);
    step(&h, 3);
    try calls(&h, 1, null);
    try testing.expect(!h.t.containsText("Local Glimmer"));
    h.a.engine.hold = false;
    while (h.a.engine.held.items.len != 0) {
        const frame = h.a.engine.held.orderedRemove(0);
        defer h.a.gpa.free(frame);
        try h.a.engine.mux.dispatch(frame);
    }
    step(&h, 1.1);
    try calls(&h, 2, null);
    try expectProgress(&h, generate_label);
    step(&h, 0.5);
    try calls(&h, 2, null);
}

test "glimmer progress: only a working managed Glimmer chat polls and idle forgets its result" {
    var h: Harness = undefined;
    try start(&h, prefill ++ ",null");
    defer h.deinit();
    const chat = &h.a.chats.items[0];
    for ([_][]const u8{ native.qwen4_model, "other/muse-glimmer-1.5-30b", native.glimmer_model ++ "-other" }) |model| {
        chat.model = model;
        step(&h, 1.1);
        try calls(&h, 0, null);
        try testing.expect(h.t.containsText(fallback));
    }
    chat.model = native.glimmer_model;
    h.a.sessions.items[0].status = .idle;
    step(&h, 1.1);
    try calls(&h, 0, null);
    h.a.sessions.items[0].status = .working;
    step(&h, 1.1);
    try expectProgress(&h, read_label);
    h.a.sessions.items[0].status = .idle;
    step(&h, 2);
    try calls(&h, 1, null);
    try testing.expect(!h.t.containsText("Local Glimmer"));
    h.a.sessions.items[0].status = .working;
    h.t.frame();
    try testing.expect(!h.t.containsText("Local Glimmer"));
    step(&h, 1.1);
    try testing.expect(h.t.containsText(fallback));
}

test "glimmer progress: null, an error or a mismatched precision clears the last sample" {
    const other =
        \\{"model":"glimmer_int8","phase":"prefill","current":3,"total":10}
    ;
    const failure =
        \\{"$err":"unsupported method"}
    ;
    var h: Harness = undefined;
    try start(&h, prefill ++ ",null," ++ prefill ++ "," ++ other ++ "," ++ prefill ++ "," ++ failure);
    defer h.deinit();
    for (0..3) |_| {
        step(&h, 1.1);
        try expectProgress(&h, read_label);
        step(&h, 1.1);
        try testing.expect(!h.t.containsText("Local Glimmer"));
        try testing.expect(h.t.containsText(fallback));
    }
}

test "glimmer progress: a late local reply cannot become the remote chat's progress" {
    const remote =
        \\{"model":"glimmer_int8","phase":"decode","current":42,"total":0}
    ;
    var h: Harness = undefined;
    try start(&h, prefill ++ "," ++ remote);
    defer h.deinit();
    h.a.engine.hold = true;
    step(&h, 0);
    try calls(&h, 1, null);
    h.a.chats.items[1].model = native.glimmer_int8_model;
    h.a.openChat("b", "remote-project");
    step(&h, 0);
    try testing.expect(!h.t.containsText(read_label));
    h.a.engine.hold = false;
    while (h.a.engine.held.items.len > 0) {
        const frame = h.a.engine.held.pop().?;
        defer h.a.gpa.free(frame);
        try h.a.engine.mux.dispatch(frame);
    }
    h.t.frame();
    try testing.expect(!h.t.containsText(read_label));
    step(&h, 1.1);
    try calls(&h, null, "remote");
    try expectProgress(&h, "Local Glimmer · Generating · 42 tokens");
    try testing.expect(!h.t.containsText(read_label));
}

test "glimmer progress: a stalled replacement sample drops the previous counter" {
    var h: Harness = undefined;
    try start(&h, prefill ++ "," ++ decode);
    defer h.deinit();
    step(&h, 0);
    try expectProgress(&h, read_label);
    h.a.engine.hold = true;
    step(&h, 1.1);
    try calls(&h, 2, null);
    step(&h, 1.1);
    try calls(&h, 2, null);
    try testing.expect(!h.t.containsText("Local Glimmer"));
    try testing.expect(h.t.containsText(fallback));
}

test "glimmer progress: a new turn on the same working chat cannot reuse its old sample" {
    var h: Harness = undefined;
    try start(&h, prefill ++ "," ++ decode);
    defer h.deinit();
    step(&h, 0);
    try expectProgress(&h, read_label);
    h.a.engine.hold = true;
    h.a.sessions.items[0].started_ms = h.a.sessions.items[0].started_ms.? + 1;
    step(&h, 0.1);
    try testing.expect(!h.t.containsText("Local Glimmer"));
    try testing.expect(h.t.containsText(fallback));
    try calls(&h, 2, null);
}

test "glimmer progress: malformed counts and phases clear progress without inventing a counter" {
    inline for (.{
        "[]",
        "{}",
        "{\"model\":\"glimmer\",\"phase\":\"decode\",\"current\":-1,\"total\":0}",
        "{\"model\":\"glimmer\",\"phase\":\"prefill\",\"current\":11,\"total\":10}",
        "{\"model\":\"glimmer\",\"phase\":\"decode\",\"current\":1.5,\"total\":10}",
        "{\"model\":\"glimmer\",\"phase\":\"prefill\",\"current\":1,\"total\":\"10\"}",
        "{\"model\":\"glimmer\",\"phase\":\"قراءة · \\u202e\",\"current\":1,\"total\":10}",
        "{\"model\":\"glimmer\",\"phase\":\"decode\",\"current\":18446744073709551615,\"total\":0}",
    }) |bad| {
        var h: Harness = undefined;
        try start(&h, prefill ++ "," ++ bad);
        defer h.deinit();
        step(&h, 0);
        try expectProgress(&h, read_label);
        step(&h, 1.1);
        try calls(&h, 2, null);
        try testing.expect(!h.t.containsText("Local Glimmer"));
        try testing.expect(h.t.containsText(fallback));
    }
}

test "glimmer progress: stopping, leaving, other agents and offline stop polling" {
    const Mode = enum { stopping, settings, other_agent, offline };
    for ([_]Mode{ .stopping, .settings, .other_agent, .offline }) |mode| {
        var h: Harness = undefined;
        try start(&h, prefill ++ "," ++ decode);
        defer h.deinit();
        step(&h, 0);
        try expectProgress(&h, read_label);
        h.a.engine.hold = true;
        switch (mode) {
            .stopping => @import("app_optimistic.zig").interruptChat(&h.a, "a"),
            .settings => h.a.view.settings_open = true,
            .other_agent => h.a.chats.items[0].harness = "codex",
            .offline => h.a.engine.state = .disconnected,
        }
        step(&h, 2);
        try calls(&h, 1, null);
        try testing.expect(!h.t.containsText("Local Glimmer"));
        if (mode == .stopping) {
            try testing.expect(h.a.optimistic.isStopping("a"));
            continue;
        }
        h.a.view.settings_open = false;
        h.a.chats.items[0].harness = "graff";
        h.a.engine.state = .connected;
        h.a.engine_start.connection_generation += 1;
        step(&h, 0);
        try calls(&h, 2, null);
        try testing.expect(!h.t.containsText("Local Glimmer"));
    }
}

test "glimmer progress: an unsupported engine stays quiet until a new connection" {
    var h: Harness = undefined;
    try start(&h, "{\"$err\":\"unsupported method\"}," ++ prefill);
    defer h.deinit();
    step(&h, 0);
    try calls(&h, 1, null);
    try testing.expect(h.t.containsText(fallback));
    step(&h, 5);
    try calls(&h, 1, null);
    h.a.engine_start.connection_generation += 1;
    step(&h, 0);
    try calls(&h, 2, null);
    try expectProgress(&h, read_label);
}

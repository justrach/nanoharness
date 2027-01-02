//! Settings › Agents through the real view and a synthetic engine.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const page = @import("view_settings_agents.zig");
const settings = @import("view_settings.zig");

const label = "Keep awake while agents work";
const off =
    \\{"supported":true,"enabled":false}
;
const on =
    \\{"supported":true,"enabled":true}
;
const unsupported =
    \\{"supported":false,"enabled":true}
;

fn open(h: *Harness, comptime get: []const u8, comptime set: []const u8) !void {
    const replies =
        \\{"ListHarnesses":[{"id":"graff","name":"Graff","enabled":true}],
        \\ "GetNativeFlintStatus":{"state":"stopped","platformSupported":false},
        \\ "GetTitleSettings":{},"GetGraffDraftSubagents":false,"GetGraffCompactAt":80,
        \\ "GetAutonomy":{"autonomy":"workspace","chosen":true},
        \\ "GetKeepAwake":
    ++ get ++ ",\"SetKeepAwake\":" ++ set ++ "}";
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, replies, .{});
    h.a.engine.state = .connected;
    h.a.settings.setSection(.harnesses);
    settings.open(&h.a);
    h.t.settle(0.2);
}

fn control(h: *Harness) ?ui.A11yItem {
    for (h.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, label)) return item;
    return null;
}

fn check(h: *Harness, selected: bool, enabled: bool) !void {
    try testing.expect(h.t.hasText(label));
    const item = control(h) orelse return error.MissingKeepAwakeControl;
    try testing.expectEqual(selected, item.selected);
    try testing.expectEqual(enabled, item.enabled);
}

fn click(h: *Harness) !void {
    const item = control(h) orelse return error.MissingKeepAwakeControl;
    const r = h.t.ctx.rects.get(item.id) orelse return error.MissingKeepAwakeControl;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(0.2);
}

/// Check both request count and the last request's device and intent.
fn calls(h: *Harness, method: []const u8, expected: usize, target: ?[]const u8, enabled: ?bool) !void {
    var count: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;
        if (!std.mem.eql(u8, obj.get("method").?.string, method)) continue;
        count += 1;
        if (count != expected) continue;
        const params = obj.get("params").?.object;
        if (target) |id| {
            const device = params.get("targetDeviceId") orelse return error.MissingTarget;
            try testing.expectEqualStrings(id, device.string);
        } else try testing.expect(params.get("targetDeviceId") == null);
        if (enabled) |want| {
            const sent = params.get("enabled") orelse return error.MissingEnabled;
            try testing.expectEqual(want, sent.bool);
        } else try testing.expect(params.get("enabled") == null);
    }
    try testing.expectEqual(expected, count);
}

fn release(h: *Harness) !void {
    h.a.engine.hold = false;
    while (h.a.engine.held.items.len != 0) {
        const frame = h.a.engine.held.orderedRemove(0);
        defer h.a.gpa.free(frame);
        try h.a.engine.mux.dispatch(frame);
    }
    h.t.settle(0.2);
}

test "keep awake uses only confirmed state and sends one request per change" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h, off, "{\"$seq\":[" ++ on ++ "," ++ off ++ "]}");
    try calls(&h, "GetKeepAwake", 1, null, null);
    try calls(&h, "SetKeepAwake", 0, null, null);
    try check(&h, false, true);
    try testing.expect(h.t.containsText("battery") and h.t.containsText("lid"));
    h.a.engine.hold = true;
    try click(&h);
    try check(&h, false, false);
    try click(&h);
    try calls(&h, "SetKeepAwake", 1, null, true);
    try release(&h);
    try check(&h, true, true);
    try click(&h);
    try calls(&h, "SetKeepAwake", 2, null, false);
    try check(&h, false, true);
}

test "keep awake hides unsupported and malformed replies and reads the saved preference on launch" {
    inline for (.{ unsupported, "{}", "{\"supported\":true,\"enabled\":1}", "{\"supported\":\"true\",\"enabled\":true}", on }) |reply| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        try open(&h, reply, off);
        try calls(&h, "GetKeepAwake", 1, null, null);
        try calls(&h, "SetKeepAwake", 0, null, null);
        if (comptime std.mem.eql(u8, reply, on)) {
            try check(&h, true, true);
        } else {
            try testing.expect(control(&h) == null);
            try testing.expect(!h.t.hasText(label));
        }
    }
}

test "keep awake reports a refused save and lets the user retry" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h, on, "{\"$seq\":[{\"$err\":\"Device is offline\"}," ++ off ++ "]}");
    try check(&h, true, true);
    try click(&h);
    try testing.expect(h.t.containsText("Device is offline"));
    try check(&h, true, true);
    try click(&h);
    try calls(&h, "SetKeepAwake", 2, null, false);
    try check(&h, false, true);
    try testing.expect(!h.t.containsText("Device is offline"));
}

test "keep awake targets the selected device and ignores a late save after switching" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try open(&h, "{\"$seq\":[" ++ off ++ "," ++ on ++ "," ++ unsupported ++ "]}", off);
    try check(&h, false, true);
    page.setTarget(&h.a, "remote");
    h.t.settle(0.2);
    try calls(&h, "GetKeepAwake", 2, "remote", null);
    try check(&h, true, true);
    h.a.engine.hold = true;
    try click(&h);
    try calls(&h, "SetKeepAwake", 1, "remote", false);
    h.a.engine.hold = false;
    page.setTarget(&h.a, null);
    // Pump the local reply before delivering the old one. A single settled
    // frame can leave the new read queued, masking stale state on the next.
    h.t.advance(0.1);
    try calls(&h, "GetKeepAwake", 3, null, null);
    try testing.expect(h.a.view.agents.awake.call == null);
    try testing.expect(control(&h) == null);
    try release(&h);
    try testing.expect(control(&h) == null);
}

test "keep awake and sleep searches find Agents" {
    const catalog = @import("settings_catalog.zig");
    for ([_][]const u8{ "keep awake", "sleep", "battery" }) |query| {
        var buf: [catalog.max_found]catalog.Found = undefined;
        const results = catalog.search(query, &buf);
        try testing.expect(results.len > 0);
        try testing.expectEqual(.harnesses, results[0].section);
        try testing.expectEqualStrings(label, results[0].title orelse return error.MissingDirectResult);
        try testing.expect(catalog.matches(.harnesses, query));
        try testing.expect(!catalog.matchesComputerUse(query));
    }
}

test "keep awake search explains why the selected computer has no switch" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h, unsupported, off);
    try testing.expect(!h.t.hasText(label));
    h.a.view.settings_search_focus = true;
    h.t.settle(0.1);
    h.t.typeText("battery");
    h.t.settle(0.1);
    h.t.textOps(&.{.{ .command = .insert_newline }});
    h.t.settle(0.2);
    try testing.expect(h.t.containsText("unavailable on this computer"));
    try testing.expect(control(&h) == null);
    try calls(&h, "SetKeepAwake", 0, null, null);
}

test "keep awake refreshes after returning directly from agent updates" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h, "{\"$seq\":[" ++ on ++ "," ++ off ++ "]}", off);
    try check(&h, true, true);
    settings.close(&h.a);
    h.t.settle(0.2);
    // The agent update island opens the last settings section directly.
    h.a.view.settings_open = true;
    h.t.advance(0.1);
    try calls(&h, "GetKeepAwake", 2, null, null);
    try check(&h, false, true);
}

test "keep awake reloads on reopening and reconnecting and cannot save while disconnected" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h, "{\"$seq\":[" ++ on ++ "," ++ off ++ "," ++ on ++ "]}", off);
    try check(&h, true, true);
    settings.close(&h.a);
    h.t.settle(0.2);
    settings.open(&h.a);
    h.t.advance(0.1);
    try calls(&h, "GetKeepAwake", 2, null, null);
    try check(&h, false, true);
    h.a.engine.state = .disconnected;
    h.t.settle(0.2);
    try check(&h, false, false);
    try click(&h);
    h.a.engine.state = .connected;
    h.a.engine_start.connection_generation += 1;
    h.t.advance(0.1);
    try calls(&h, "GetKeepAwake", 3, null, null);
    try check(&h, true, true);
    try calls(&h, "SetKeepAwake", 0, null, null);
}

test "keep awake names the failed read and retries from the keyboard" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const reason = "Permission denied · رفض الإذن";
    try open(&h, "{\"$seq\":[{\"$err\":\"" ++ reason ++ "\"}," ++ on ++ "]}", off);
    try calls(&h, "GetKeepAwake", 1, null, null);
    try testing.expect(control(&h) == null);
    try testing.expect(h.t.containsText("load the keep-awake setting") and h.t.containsText(reason));
    const retry = for (h.t.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, "Retry loading keep awake")) break item;
    } else return error.MissingKeepAwakeRetry;
    try testing.expect(retry.enabled);
    h.t.ctx.focus = retry.id;
    h.t.key(.enter);
    h.t.advance(0.1);
    try calls(&h, "GetKeepAwake", 2, null, null);
    try calls(&h, "SetKeepAwake", 0, null, null);
    try check(&h, true, true);
    try testing.expect(!h.t.containsText(reason));
}

test "keep awake preserves the confirmed switch after a malformed save reply" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try open(&h, off, "{\"$seq\":[{\"supported\":true,\"enabled\":\"yes\"}," ++ on ++ "]}");
    try check(&h, false, true);
    h.t.ctx.focus = control(&h).?.id;
    h.t.key(.enter);
    h.t.advance(0.1);
    try calls(&h, "SetKeepAwake", 1, null, true);
    try check(&h, false, true);
    try testing.expect(h.t.containsText("save the keep-awake setting") and h.t.containsText("Unexpected reply"));
    try click(&h);
    try calls(&h, "SetKeepAwake", 2, null, true);
    try check(&h, true, true);
    try testing.expect(!h.t.containsText("Unexpected reply"));
}

test "keep awake wraps the title beside the switch in a narrow settings pane" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h, on, off);
    for ([_]f32{ 760, 500 }, [_]f32{ 400, 224 }) |width, sidebar| {
        h.a.settings.setNumber("sidebarWidth", sidebar);
        h.t.resize(width, 880);
        h.t.advance(0.1);
        try check(&h, true, true);
        const row = h.t.ctx.node(control(&h).?.node_index).rect;
        const title = for (h.t.ctx.nodes.items) |node| {
            if (node.content == .text and std.mem.eql(u8, node.content.text.str, label)) break node;
        } else return error.MissingKeepAwakeTitle;
        try testing.expect(title.content.text.style.wrap and title.rect.h > 24);
        try testing.expect(title.rect.x >= row.x and title.rect.x + title.rect.w <= row.x + row.w - 40);
        try testing.expect(row.x + row.w <= width);
    }
}

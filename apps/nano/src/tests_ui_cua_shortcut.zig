//! Reach the local Mac's input settings after the first message.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const label = "Computer Use";
const draft = "Check the reading list in the sample window.";

const Size = enum { window, full, compact };

fn session(h: *Harness, dark: bool, size: Size) !void {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    try h.init(dark);
    errdefer h.deinit();
    h.a.settings.setText("surface", "opaque");
    h.a.cua.perms.accessibility = true;
    for (h.a.chats.items) |*chat| chat.harness = "graff";
    h.a.composer.set(draft);
    const frame = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"u","role":"user","parts":[{"kind":"text","id":"p","text":"How many books are in my sample list?"}]},
        \\{"id":"a","role":"assistant","status":"complete","parts":[{"kind":"text","id":"r","text":"The sample list has three books."}]}]}
    , .{});
    defer frame.deinit();
    try h.a.transcript.apply(frame.value);
    // Exercise the composer shortcut with the sidebar hidden. Sidebar
    // discovery fixtures dock it explicitly.
    h.a.view.sidebar_open = false;
    switch (size) {
        .window => h.t.resize(1160, 786),
        .full => {
            h.a.setFullScreen(true);
            h.t.resize(1440, 960);
        },
        .compact => h.t.resize(390, 684),
    }
    h.t.settle(0.5);
}

fn shortcut(t: *ui.Tester) !?ui.A11yItem {
    var found: ?ui.A11yItem = null;
    for (t.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, label) or item.role != .button) continue;
        try testing.expect(found == null and item.enabled and !item.hidden);
        found = item;
    }
    return found;
}

fn target(h: *Harness, compact: bool) !ui.A11yItem {
    const t = &h.t;
    const button = try shortcut(t) orelse return error.MissingComputerUseButton;
    const r = t.ctx.node(button.node_index).rect;
    const composer = h.a.view.composer_anchor orelse return error.MissingComposer;
    try testing.expect(r.w >= 32 and r.h >= 32 and r.y >= composer.y + composer.h);
    try testing.expect(r.x >= 0 and r.x + r.w <= t.size.w and r.y + r.h <= t.size.h);
    try testing.expect(t.hasText(label) == !compact);
    for (t.ctx.nodes.items) |node| {
        if (node.content != .image) continue;
        const image = node.content.image;
        if (image.source != .encoded or !std.mem.eql(u8, image.source.encoded, @import("icons_svg").get("monitor"))) continue;
        if (node.rect.x >= r.x and node.rect.x + node.rect.w <= r.x + r.w and
            node.rect.y >= r.y and node.rect.y + node.rect.h <= r.y + r.h) return button;
    }
    return error.MissingMonitorIcon;
}

fn unchanged(h: *Harness) !void {
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    const host = &h.a.cua;
    try testing.expect(!host.isChipVisible() and host.gate.request == null and host.hub.log.calls == 0);
    try testing.expect(!host.asked_accessibility and !host.asked_screen and !host.hub.policy.allow_whole_screen);
}

test "cua session shortcut: click from a local Graff chat to review access and return to the draft" {
    for ([_]Size{ .window, .full }) |size| {
        var h: Harness = undefined;
        try session(&h, size == .full, size);
        defer h.deinit();
        const button = try target(&h, false);
        const r = h.t.ctx.node(button.node_index).rect;
        h.t.click(r.x + r.w - 3, r.y + 3);
        h.t.settle(0.5);
        try testing.expect(h.a.view.settings_open and h.a.settings.section == .harnesses);
        const turn = h.t.findText("Allow clicking and typing") orelse return error.MissingTurnSwitch;
        try testing.expect(turn.y >= 0 and turn.y + turn.h <= h.t.size.h and turn.x + turn.w <= h.t.size.w);
        try unchanged(&h);
        h.press(.{ .key = ui.Shortcut.escape });
        try testing.expect(!h.a.view.settings_open);
        try unchanged(&h);
        _ = try target(&h, false);
    }
}

test "cua session shortcut: compact icon opens the same controls via accessibility" {
    var h: Harness = undefined;
    try session(&h, true, .compact);
    defer h.deinit();
    const button = try target(&h, true);
    h.t.ctx.a11yPress(h.t.ctx.node(button.node_index).id);
    h.t.frame();
    h.t.settle(0.4);
    try testing.expect(h.a.view.settings_open and h.a.settings.section == .harnesses);
    try testing.expect(h.t.hasText("Allow clicking and typing"));
    try unchanged(&h);
}

test "cua session shortcut: remote, unknown and other agents never point to this Mac" {
    var h: Harness = undefined;
    try session(&h, false, .window);
    defer h.deinit();
    h.a.openChat("b", null);
    h.t.settle(0.4);
    try testing.expect(try shortcut(&h.t) == null);
    h.a.openChat("a", null);
    h.a.chats.items[0].harness = "codex";
    h.t.settle(0.4);
    try testing.expect(try shortcut(&h.t) == null);
    h.a.chats.items[0].harness = "graff";
    h.a.chats.items[0].device_id = null;
    h.t.settle(0.4);
    try testing.expect(try shortcut(&h.t) == null);
    h.a.chats.items[0].device_id = "local";
    h.t.settle(0.4);
    _ = try target(&h, false);
}

test "cua session shortcut: active and stopped controls take its place" {
    var h: Harness = undefined;
    try session(&h, false, .window);
    defer h.deinit();
    h.press(.{ .cmd = true, .key = 'b' });
    h.a.cua.setTurnInput(true);
    h.t.settle(0.4);
    try testing.expect(try shortcut(&h.t) == null and h.t.hasText("Stop") and h.t.containsText("Input armed"));
    try testing.expect(try sidebarEntry(&h) != null);
    h.a.cua.setStopped(true);
    h.t.settle(0.4);
    try testing.expect(try shortcut(&h.t) == null and h.t.containsText("Stopped"));
    try testing.expect(try sidebarEntry(&h) != null);
    h.a.cua.setStopped(false);
    h.press(.{ .cmd = true, .key = 'b' });
    h.t.settle(0.4);
    _ = try target(&h, false);
    try unchanged(&h);
}

test "cua session shortcut: synthetic pictures" {
    const dir = std.c.getenv("NANO_CUA_SNAP_DIR") orelse return;
    for ([_]bool{ false, true }) |dark| {
        for ([_]Size{ .window, .full, .compact }) |size| {
            var h: Harness = undefined;
            try session(&h, dark, size);
            defer h.deinit();
            var buf: [1024]u8 = undefined;
            const path = "{s}/{s}-{s}-{s}.png";
            const theme = if (dark) "dark" else "light";
            try h.t.screenshot(try std.fmt.bufPrint(&buf, path, .{ std.mem.span(dir), "session", theme, @tagName(size) }));
            const button = try shortcut(&h.t) orelse continue;
            h.t.ctx.a11yPress(h.t.ctx.node(button.node_index).id);
            h.t.frame();
            h.t.settle(0.5);
            try h.t.screenshot(try std.fmt.bufPrint(&buf, path, .{ std.mem.span(dir), "controls", theme, @tagName(size) }));
        }
    }
}

fn visibleControl(t: *ui.Tester, name: []const u8) !ui.Rect {
    for (t.ctx.nodes.items) |node| {
        if (node.content != .text or !std.mem.eql(u8, node.content.text.str, name)) continue;
        var at = node.parent;
        while (at != std.math.maxInt(u32)) : (at = t.ctx.node(at).parent) {
            const parent = t.ctx.node(at);
            if (!parent.interactive or !parent.style.control) continue;
            const r = parent.rect;
            try testing.expect(r.w >= 32 and r.h >= 32);
            if (r.x < 0 or r.y < 0 or r.x + r.w > t.size.w or r.y + r.h > t.size.h) {
                std.debug.print("Clipped control {s} at {any} in {any}\n", .{ name, r, t.size });
                return error.ClippedControl;
            }
            return r;
        }
    }
    return error.MissingControl;
}

test "cua session shortcut: compact controls fit and both Back and Escape restore the draft" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try session(&h, dark, .compact);
        defer h.deinit();
        for ([_]bool{ false, true }) |escape| {
            const entry = try target(&h, true);
            const icon = h.t.ctx.node(entry.node_index).rect;
            h.t.click(icon.x + icon.w / 2, icon.y + icon.h / 2);
            h.t.settle(0.5);
            try testing.expect(h.a.view.settings_open);
            _ = try visibleControl(&h.t, "Stop");
            _ = try visibleControl(&h.t, "Test connection");
            _ = try visibleControl(&h.t, "Allow clicking and typing");
            const back = try visibleControl(&h.t, if (h.t.hasText("Back")) "Back" else "Back to chats");
            try unchanged(&h);
            if (escape) {
                h.press(.{ .key = ui.Shortcut.escape });
            } else {
                h.t.click(back.x + back.w / 2, back.y + back.h / 2);
                h.t.settle(0.5);
            }
            try testing.expect(!h.a.view.settings_open);
            try unchanged(&h);
            _ = try target(&h, true);
        }
    }
}

fn sidebarEntry(h: *Harness) !?ui.Rect {
    var entry: ?ui.Rect = null;
    for (h.t.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, "Computer Use settings")) continue;
        try testing.expect(entry == null and item.role == .button and item.enabled and !item.hidden);
        const r = h.t.ctx.node(item.node_index).rect;
        try testing.expect(r.x >= 0 and r.x + r.w <= h.a.view.sidebar_width and r.w >= 32);
        try testing.expect(r.y >= 0 and r.y + r.h <= h.t.size.h and r.h >= 32);
        var visible = false;
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text or !std.mem.eql(u8, node.content.text.str, label)) continue;
            const box = node.rect;
            if (box.x >= r.x and box.x + box.w <= r.x + r.w and box.y >= r.y and box.y + box.h <= r.y + r.h)
                visible = true;
        }
        try testing.expect(visible);
        entry = r;
    }
    return entry;
}

test "cua discovery: the sidebar opens local Graff settings and preserves a follow-up" {
    for ([_]@import("motion_rules.zig").UiMode{ .zen, .developer, .design }) |mode| {
        var h: Harness = undefined;
        try session(&h, mode != .zen, if (mode == .developer) .full else .window);
        defer h.deinit();
        h.a.settings.applyUiMode(mode);
        // Entering fullscreen hides the sidebar until the user docks it.
        if (!h.a.view.sidebar_open) h.press(.{ .cmd = true, .key = 'b' });
        h.t.settle(0.5);
        const row = try sidebarEntry(&h) orelse return error.MissingSidebarComputerUse;
        try testing.expect(try shortcut(&h.t) == null);
        h.t.click(row.x + row.w - 4, row.y + row.h / 2);
        h.t.settle(0.5);
        try testing.expect(h.a.view.settings_open and h.a.settings.section == .harnesses);
        _ = try visibleControl(&h.t, "Allow clicking and typing");
        try unchanged(&h);
        h.press(.{ .key = ui.Shortcut.escape });
        try testing.expect(!h.a.view.settings_open);
        try unchanged(&h);
        try testing.expect(try sidebarEntry(&h) != null);
    }
}

test "cua discovery: the sidebar follows the selected computer and the draft" {
    var h: Harness = undefined;
    try session(&h, false, .window);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.press(.{ .cmd = true, .key = 'b' });
    h.a.openChat("b", null);
    h.t.settle(0.4);
    try testing.expect(try sidebarEntry(&h) == null);
    h.a.openChat("a", null);
    h.a.chats.items[0].harness = "codex";
    h.t.settle(0.4);
    try testing.expect(try sidebarEntry(&h) == null);
    h.a.chats.items[0].harness = "graff";
    h.a.chats.items[0].device_id = null;
    h.t.settle(0.4);
    try testing.expect(try sidebarEntry(&h) == null);
    h.a.chats.items[0].device_id = "local";
    h.a.newTab();
    @import("app_agent.zig").setHarness(&h.a, "graff");
    h.a.pickDraftDevice("local");
    h.a.composer.set(draft);
    h.t.settle(0.4);
    try testing.expect(try sidebarEntry(&h) != null);
    h.a.pickDraftDevice("remote");
    h.t.settle(0.4);
    try testing.expect(try sidebarEntry(&h) == null);
}

test "cua discovery: one-turn clicking and typing is visible before optional capture and other clients" {
    for ([_]Size{ .window, .full, .compact }) |size| {
        var h: Harness = undefined;
        try session(&h, size != .window, size);
        defer h.deinit();
        const entry = try target(&h, size == .compact);
        h.t.ctx.a11yPress(h.t.ctx.node(entry.node_index).id);
        h.t.frame();
        h.t.settle(0.5);
        const turn = try visibleControl(&h.t, "Allow clicking and typing");
        for ([_][]const u8{ "Screen Recording", "Allow input for other MCP clients", "Allow whole screen" }) |name| {
            const next = h.t.findText(name) orelse return error.MissingSecondaryPermission;
            try testing.expect(turn.y + turn.h <= next.y);
        }
        var scope = false;
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text or node.rect.y < turn.y or node.rect.y + node.rect.h > turn.y + turn.h) continue;
            const text = node.content.text.str;
            if ((std.ascii.findIgnoreCase(text, "next turn") != null or std.ascii.findIgnoreCase(text, "one Graff turn") != null) and
                std.mem.indexOf(u8, text, "multiple actions across apps") != null and
                std.mem.indexOf(u8, text, "any Graff chat") != null) scope = true;
        }
        try testing.expect(scope);
        try unchanged(&h);
        h.t.click(turn.x + turn.w - 8, turn.y + turn.h / 2);
        h.t.settle(0.4);
        try testing.expect(h.a.cua.hub.turn_input_grants.armed and h.t.hasText("Input armed"));
        try testing.expect(!h.a.cua.hub.policy.allow_input and !h.a.cua.hub.policy.allow_whole_screen);
        try testing.expect(!h.a.cua.asked_screen and h.a.cua.hub.log.calls == 0);
    }
}

test "cua discovery: Cmd+B moves the idle shortcut between sidebar and composer" {
    var h: Harness = undefined;
    try session(&h, false, .window);
    defer h.deinit();
    for (0..2) |_| {
        h.press(.{ .cmd = true, .key = 'b' });
        try testing.expect(try sidebarEntry(&h) != null);
        try testing.expect(try shortcut(&h.t) == null);
        h.press(.{ .cmd = true, .key = 'b' });
        try testing.expect(try sidebarEntry(&h) == null);
        _ = try target(&h, false);
        try unchanged(&h);
    }
}

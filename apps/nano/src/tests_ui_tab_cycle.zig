//! Synthetic regressions for browse-style ⌃Tab / ⌃⇧Tab visual TabCycleHUD
//! and the full-screen left-edge bezel sidebar reveal pill.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const chrome = @import("panel_chrome.zig");
const theme = @import("theme.zig");
const tab_cycle = @import("view_tab_cycle.zig");
const S = ui.Shortcut;
const testing = std.testing;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, dark: bool) !void {
        theme.registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = dark;
        h.a.device_id = try testing.allocator.dupe(u8, "studio");
        try replace(&h.a.devices,
            \\[{"id":"studio","name":"Studio Mac"},{"id":"builder","name":"Build box"}]
        );
        try replace(&h.a.spaces,
            \\[{"id":"fieldnotes","deviceId":"studio","name":"fieldnotes","path":"/synthetic/fieldnotes","gitDetected":true},
            \\ {"id":"harbor","deviceId":"builder","name":"harbor","path":"/synthetic/harbor","gitDetected":true},
            \\ {"id":"sketches","deviceId":"studio","name":"sketches","path":"/synthetic/sketches","gitDetected":false}]
        );
        try replace(&h.a.chats,
            \\[{"id":"cedar","deviceId":"studio","title":"Cedar layout audit","spaceId":"fieldnotes","branch":"feat/hud","archived":false,"lastMessageAt":"2026-11-24T06:00:00Z"},
            \\ {"id":"rowan","deviceId":"builder","title":"Rowan palette review","spaceId":"harbor","branch":"main","preview":"Checking switcher grid spacing.","archived":false,"lastMessageAt":"2026-11-24T05:50:00Z"},
            \\ {"id":"note","deviceId":"studio","title":"Plain studio sketch","spaceId":"sketches","preview":"Quick spatial scratchpad.","archived":false,"lastMessageAt":"2026-11-24T05:40:00Z"}]
        );
        h.a.openChat("cedar", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = dark });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn press(h: *Harness, key: S) void {
        _ = h.t.shortcut(key);
        h.t.settle(1);
    }

    fn snap(h: *Harness, name: []const u8) void {
        const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
        var buf: [1024]u8 = undefined;
        const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
        h.t.screenshot(path) catch {};
    }
};

fn replace(list: anytype, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

fn seedTranscript(h: *Harness) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[
        \\ {"id":"m1","role":"user","parts":[{"kind":"text","text":"Cycle open tabs visually on Ctrl+Tab."}]},
        \\ {"id":"m2","role":"assistant","parts":[{"kind":"text","text":"Showing TabCycleHUD cards with live excerpts and left-edge fullscreen sidebar reveal."}]}
        \\]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
}

test "⌃Tab and ⌃⇧Tab display browse-style TabCycleHUD, switch via card click, hide on Esc, and auto-dismiss" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.openChatInTab("rowan");
    h.a.openChatInTab("note");
    h.a.showTab(0);
    try seedTranscript(&h);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);

    // ⌃Tab advances to tab 1 (rowan) and reveals the centered TabCycleHUD.
    h.press(.{ .key = S.tab, .ctrl = true });
    try testing.expectEqualStrings("rowan", h.a.selected.?);
    try testing.expect(tab_cycle.isOpen(&h.a, h.t.time));
    try testing.expect(h.t.hasText("⌃Tab"));
    try testing.expect(h.t.hasText("Hide"));
    try testing.expect(h.t.hasText("Rowan palette review"));
    try testing.expect(h.t.hasText("Plain studio sketch"));
    h.snap("tab-cycle-hud-dark");

    // In full screen, ⌃⇧Tab moves back to tab 0 (cedar) and renders over #000000 chrome.
    h.a.setFullScreen(true);
    h.t.settle(1);
    h.press(.{ .key = S.tab, .ctrl = true, .shift = true });
    try testing.expectEqualStrings("cedar", h.a.selected.?);
    try testing.expect(tab_cycle.isOpen(&h.a, h.t.time));
    try testing.expect(h.t.containsText("Showing TabCycleHUD cards"));
    h.snap("tab-cycle-hud-fullscreen");

    // Clicking a card in the HUD switches straight to that tab and hides the HUD.
    try h.t.clickText("Plain studio sketch");
    h.t.settle(1);
    try testing.expectEqualStrings("note", h.a.selected.?);
    try testing.expect(!tab_cycle.isOpen(&h.a, h.t.time));

    // Escape hides an open HUD without changing selection.
    h.press(.{ .key = S.tab, .ctrl = true });
    try testing.expect(tab_cycle.isOpen(&h.a, h.t.time));
    h.press(.{ .key = S.escape });
    try testing.expect(!tab_cycle.isOpen(&h.a, h.t.time));

    // Advancing past duration_s auto-dismisses cleanly.
    h.press(.{ .key = S.tab, .ctrl = true });
    try testing.expect(tab_cycle.isOpen(&h.a, h.t.time));
    h.t.advance(@floatCast(tab_cycle.duration_s + 0.1));
    try testing.expect(!tab_cycle.isOpen(&h.a, h.t.time));
}

test "fullscreen left-edge bezel handle opens aligned ⌘B sidebar when clicked" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try seedTranscript(&h);
    h.a.setFullScreen(true);
    h.t.settle(1);
    try testing.expect(!h.a.view.sidebar_open);
    h.snap("fs-left-bezel-handle");

    // Click the vertical pill along the left edge (centered at x=5, y=390).
    h.t.click(5, 390);
    h.t.settle(1);
    try testing.expect(h.a.view.sidebar_open);
    try testing.expectEqual(h.a.view.sidebar_width + chrome.zen_gutter / 2, h.a.view.chrome.x);
    try testing.expectEqual(chrome.fs_top_inset, h.a.view.chrome.y);
    try testing.expectEqual(h.t.ctx.size.w - chrome.zen_gutter, h.a.view.chrome.x + h.a.view.chrome.width);
}

test "fullscreen left-edge hover dwell reveals slide-over sidebar without reflowing canvas, docks on toggle, and hides after leave grace" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try seedTranscript(&h);
    h.a.setFullScreen(true);
    h.t.settle(1);
    try testing.expect(!h.a.view.sidebar_open);
    try testing.expectEqual(@as(f32, 0), h.a.view.sidebar_width);

    // Dwelling along the left bezel (x <= 8) reveals the slide-over sidebar without reflowing the workspace canvas.
    h.t.moveTo(4, 390);
    h.t.advance(0.16);
    h.t.settle(1);
    try testing.expect(h.a.view.fs_left_peek);
    try testing.expect(h.a.view.fs_left_peek_w > 200);
    try testing.expectEqual(@as(f32, 0), h.a.view.sidebar_width);
    try testing.expect(h.t.hasText("All projects"));
    h.snap("fs-left-hover-peek");

    // Moving into the workspace holds across short grace, then tucks back cleanly.
    h.t.moveTo(600, 390);
    h.t.advance(0.10);
    try testing.expect(h.a.view.fs_left_peek);
    h.t.advance(0.26);
    h.t.settle(1);
    try testing.expect(!h.a.view.fs_left_peek);
    try testing.expectEqual(@as(f32, 0), h.a.view.fs_left_peek_w);

    // Escape dismisses an active left-edge peek cleanly even while the pointer rests on the edge;
    // leaving the edge and returning re-arms hover reveal.
    h.t.moveTo(4, 390);
    h.t.advance(0.16);
    h.t.settle(1);
    try testing.expect(h.a.view.fs_left_peek);
    h.press(.{ .key = S.escape });
    try testing.expect(!h.a.view.fs_left_peek);
    h.t.moveTo(600, 390);
    h.t.settle(1);
    h.t.moveTo(4, 390);
    h.t.advance(0.16);
    h.t.settle(1);
    try testing.expect(h.a.view.fs_left_peek);
    // Clicking the sidebar toggle while peeking docks the sidebar permanently.
    h.t.click(22, 23);
    h.t.settle(1);
    try testing.expect(h.a.view.sidebar_open);
    try testing.expect(!h.a.view.fs_left_peek);
}

test "fullscreen pointer FP-1: overshooting the dock button keeps the sidebar under the pointer" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.setFullScreen(true);
    h.t.settle(1);
    h.t.moveTo(4, 390);
    h.t.advance(0.16);
    h.t.settle(1);
    try testing.expect(h.a.view.fs_left_peek);
    h.t.moveTo(22, 1);
    h.t.settle(1);
    try testing.expect(h.a.view.fs_left_peek and !h.a.view.fs_top_peek);
    h.t.click(22, 23);
    h.t.settle(1);
    try testing.expect(h.a.view.sidebar_open and !h.a.view.fs_top_peek);
}

fn leftPicker(h: *Harness, label: []const u8) !ui.Rect {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| {
            if (node.rect.y >= chrome.fs_top_inset or node.rect.x >= h.t.ctx.size.w / 2 or !std.mem.eql(u8, tx.str, label)) continue;
            var i = node.parent;
            while (i != std.math.maxInt(u32)) : (i = h.t.ctx.node(i).parent) {
                if (h.t.ctx.node(i).style.control) return h.t.ctx.node(i).rect;
            }
        },
        else => {},
    };
    return error.MissingDraftPicker;
}

test "fullscreen pointer FP-2: activating a draft keeps both picker targets fixed through a repeat click" {
    for ([_]f32{ 768, 1440 }) |width| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        h.t.resize(width, 780);
        h.a.newTab();
        h.a.splitPane(.horizontal);
        h.a.setFullScreen(true);
        h.t.settle(1);
        try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.focus);
        const strip = @import("view_tab_strip.zig");
        const project = strip.folder(&h.a, .{ .chat = 0 }).?.name;
        const computer = strip.deviceLabel(&h.a, strip.device(&h.a, .{ .chat = 0 }));
        const folder = try leftPicker(&h, project);
        const device = try leftPicker(&h, computer);
        const x = device.x + 3;
        const y = device.y + device.h / 2;
        h.t.click(x, y);
        h.t.settle(1);
        try testing.expectEqual(@as(usize, 0), h.a.tabs.layout().?.focus);
        try testing.expect(h.a.view.strip.menu == .device);
        try testing.expectEqual(folder, try leftPicker(&h, project));
        try testing.expectEqual(device, try leftPicker(&h, computer));
        h.t.click(x, y);
        h.t.settle(1);
        try testing.expect(h.a.view.strip.menu == null);
    }
}

test "fullscreen pointer FP-3: a labeled Tabs button works below the screen edge in single and split chats" {
    for ([_]bool{ false, true }) |split| {
        var h: Harness = undefined;
        try h.init(split);
        defer h.deinit();
        if (split) h.a.splitOpening(.horizontal, "rowan");
        h.a.setFullScreen(true);
        h.t.settle(1);
        const frame = h.a.view.chrome;
        const text = h.t.findText("Tabs") orelse return error.MissingTabsLabel;
        const button = for (h.t.ctx.a11y_items.items) |item| {
            if (item.role != .button or !item.enabled or item.hidden or !std.mem.eql(u8, item.label, "Show tabs and controls")) continue;
            const r = h.t.ctx.node(item.node_index).rect;
            if (text.x >= r.x and text.x + text.w <= r.x + r.w and text.y >= r.y and text.y + text.h <= r.y + r.h) break r;
        } else return error.MissingAccessibleTabsButton;
        try testing.expect(button.h >= 24 and button.y > 2.5 and button.y + button.h / 2 >= 16);
        h.t.click(button.x + button.w / 2, button.y + button.h / 2);
        h.t.settle(1);
        try testing.expect(h.a.view.fs_top_peek);
        try testing.expectEqual(frame, h.a.view.chrome);
        h.press(.{ .key = S.escape });
        try testing.expect(!h.a.view.fs_top_peek);
        try testing.expect(h.t.hasText("Tabs"));
    }
}

test "fullscreen pointer FP-4: docking the sidebar keeps both draft close buttons inside their headers" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.t.resize(768, 684);
    h.a.newTab();
    h.a.splitPane(.horizontal);
    h.a.setFullScreen(true);
    h.t.settle(1);
    h.t.click(22, 23);
    h.t.settle(1);
    try testing.expect(h.a.view.sidebar_open and !h.a.view.fs_top_peek);

    // Check each whole hit target, not just the visible part of its glyph.
    const none = std.math.maxInt(u32);
    var checked: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        if (node.rect.y >= chrome.fs_top_inset or node.rect.x < h.a.view.sidebar_width) continue;
        if (node.content != .image or node.content.image.source != .encoded) continue;
        if (!std.mem.eql(u8, node.content.image.source.encoded, @import("icons_svg").get("close"))) continue;
        var at = node.parent;
        while (at != none and !h.t.ctx.node(at).style.control) at = h.t.ctx.node(at).parent;
        try testing.expect(at != none);
        const target = h.t.ctx.node(at).rect;
        while (at != none and !h.t.ctx.node(at).style.clip) at = h.t.ctx.node(at).parent;
        try testing.expect(at != none);
        const header = h.t.ctx.node(at).rect;
        try testing.expectEqual(chrome.fs_pane_header_h, header.h);
        try testing.expectEqual(target, target.intersect(header));
        checked += 1;
    }
    try testing.expectEqual(@as(usize, 2), checked);
}

test "⌘K command switcher preview actions rename session (⌘R) and duplicate sibling tab (⇧⌘D)" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.openChatInTab("rowan");
    h.a.openChatInTab("cedar");
    h.t.settle(1);
    try testing.expectEqualStrings("cedar", h.a.selected.?);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);

    // Open ⌘K: active item is the inactive tab ("Rowan palette review" in harbor @ Build box).
    h.press(.{ .key = 'k', .cmd = true });
    try testing.expect(h.a.view.palette.open);
    try testing.expect(h.t.hasText("Rowan palette review"));
    try testing.expect(h.t.hasText("⌘R"));
    try testing.expect(h.t.hasText("⇧⌘D"));
    h.snap("cmdk-rich-actions");

    // ⌘R opens the rename dialog pre-filled with the highlighted session title.
    h.press(S.native(.{ .cmd = true, .key = 'r' }));
    try testing.expect(!h.a.view.palette.open);
    try testing.expect(h.a.view.dialogs.rename != null);
    try testing.expectEqualStrings("rowan", h.a.view.dialogs.rename.?.items);
    try testing.expect(h.t.hasText("Rename session"));
    h.snap("cmdk-rename-dialog");
    h.press(.{ .key = S.escape });
    try testing.expect(h.a.view.dialogs.rename == null);

    // ⇧⌘D opens a fresh sibling draft tab pre-targeted to the highlighted session's project & computer.
    h.press(.{ .key = 'k', .cmd = true });
    try testing.expect(h.a.view.palette.open);
    h.press(S.native(.{ .cmd = true, .shift = true, .key = 'd' }));
    try testing.expect(!h.a.view.palette.open);
    try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);
    try testing.expect(h.a.selected == null);
    try testing.expectEqualStrings("harbor", h.a.space.?);
    try testing.expectEqualStrings("builder", h.a.new_device.?);
}

test "fullscreen pointer FP-5: Tabs belongs beside the sidebar and shares the caption row" {
    for ([_]bool{ false, true }) |split| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        if (split) h.a.splitOpening(.horizontal, "rowan");
        h.a.setFullScreen(true);
        h.t.settle(1);
        const sidebar = for (h.t.ctx.a11y_items.items) |item| {
            if (item.role == .button and std.mem.eql(u8, item.label, "Show sidebar"))
                break h.t.ctx.node(item.node_index).rect;
        } else return error.MissingSidebarButton;
        const tabs = h.t.findText("Tabs") orelse return error.MissingTabsLabel;
        const right = sidebar.x + sidebar.w;
        try testing.expect(tabs.x >= right and tabs.x - right <= 36);
        try testing.expect(h.a.view.chrome.y <= chrome.header_height);
        const y = h.a.view.chrome.y;
        h.t.click(tabs.x + tabs.w / 2, tabs.y + tabs.h / 2);
        h.t.settle(1);
        try testing.expect(h.a.view.fs_top_peek);
        try testing.expectEqual(y, h.a.view.chrome.y);
    }
}

test "fullscreen pointer FP-6: dragging from a chat onto the old handle leaves tabs closed" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.setFullScreen(true);
    h.t.settle(1);
    const x = h.t.ctx.size.w / 2;
    h.t.drag(x - 100, 390, x, 5);
    h.t.settle(1);
    try testing.expect(!h.a.view.fs_top_peek);
    h.t.click(x, 5);
    h.t.settle(1);
    try testing.expect(h.a.view.fs_top_peek);
}

test "fullscreen pointer FP-7: the first tab opens under the Tabs button" {
    for ([_]bool{ false, true }) |split| {
        var h: Harness = undefined;
        try h.init(split);
        defer h.deinit();
        h.a.newTab();
        if (split) h.a.splitPane(.horizontal);
        h.a.setFullScreen(true);
        h.t.settle(1);
        const label = h.t.findText("Tabs") orelse return error.MissingTabsLabel;
        const x = label.x + label.w / 2;
        const y = label.y + label.h / 2;
        h.t.click(x, y);
        h.t.settle(1);
        try testing.expect(h.a.view.fs_top_peek);
        h.t.click(x, y);
        h.t.settle(1);
        try testing.expect(!h.a.view.fs_top_peek);
        try testing.expectEqualStrings("cedar", h.a.selected orelse return error.MissedFirstTab);
    }
}

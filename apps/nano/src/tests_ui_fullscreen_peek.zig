//! The fullscreen top peek's bar: its controls never overlap, whatever the
//! window's width or the computer's name, and over a split it draws only
//! the bar, not the window's row of pane headers on the cards. Exit full
//! screen is an icon there with a 32 pt target, named and explained as the
//! labelled button was. Synthetic chats and computers only.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const chrome = @import("panel_chrome.zig");
const testing = std.testing;

const long_computer = "Northwind render farm workstation 07 in the east wing";

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, mode: @import("motion_rules.zig").UiMode, width: f32) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = true;
        h.a.settings.applyUiMode(mode);
        h.a.device_id = try testing.allocator.dupe(u8, "local");
        try replace(&h.a.devices, "[{\"id\":\"local\",\"name\":\"Studio\"},{\"id\":\"far\",\"name\":\"" ++ long_computer ++ "\"}]");
        try replace(&h.a.spaces,
            \\[{"id":"near-project","deviceId":"local","path":"/synthetic/fieldnotes"},
            \\ {"id":"far-project","deviceId":"far","path":"/synthetic/render-lab"}]
        );
        try replace(&h.a.chats,
            \\[{"id":"a","deviceId":"far","title":"Cedar layout audit","spaceId":"far-project","archived":false},
            \\ {"id":"b","deviceId":"local","title":"Rowan palette review","spaceId":"near-project","archived":false}]
        );
        h.a.openChat("a", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = width, .height = 780, .dark = true });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn peek(h: *Harness) void {
        h.a.setFullScreen(true);
        h.t.settle(1);
        h.a.view.fs_top_peek = true;
        // The pointer away from the bar, so no tooltip or hover is up.
        h.t.moveTo(h.t.ctx.size.w / 2, 400);
        h.t.settle(1);
    }

    fn node(h: *Harness, i: u32) @TypeOf(h.t.ctx.nodes.items[0]) {
        return h.t.ctx.nodes.items[i];
    }

    /// Drawn by the peek: in a box on layer 2 or above (the bar's), not
    /// in the cards under it.
    fn inPeek(h: *Harness, i: u32) bool {
        var at = i;
        while (at != std.math.maxInt(u32)) : (at = h.node(at).parent) {
            if (h.node(at).style.layer >= 2) return true;
        }
        return false;
    }

    /// Where `i` shows: its rect cut by every clipping box around it.
    fn visible(h: *Harness, i: u32) ui.Rect {
        var r = h.node(i).rect;
        var at = h.node(i).parent;
        while (at != std.math.maxInt(u32)) : (at = h.node(at).parent) {
            if (h.node(at).style.clip) r = r.intersect(h.node(at).rect);
        }
        return r;
    }

    fn contains(h: *Harness, outer: u32, inner: u32) bool {
        var at = inner;
        while (at != std.math.maxInt(u32)) : (at = h.node(at).parent) {
            if (at == outer) return true;
        }
        return false;
    }

    /// The peek's controls, outermost only (a tab's close button is part
    /// of its tab), with where each shows.
    fn peekControls(h: *Harness, out: *std.ArrayList(u32)) !void {
        for (h.t.ctx.nodes.items, 0..) |n, ix| {
            const i: u32 = @intCast(ix);
            if (!n.style.control or !h.inPeek(i)) continue;
            const r = h.visible(i);
            if (r.w < 0.5 or r.h < 0.5) continue;
            var nested = false;
            var at = n.parent;
            while (at != std.math.maxInt(u32)) : (at = h.node(at).parent) {
                if (h.node(at).style.control and h.inPeek(at)) nested = true;
            }
            if (!nested) try out.append(testing.allocator, i);
        }
    }

    fn exitButton(h: *Harness) ?ui.A11yItem {
        for (h.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, "Exit full screen")) return item;
        return null;
    }
};

fn replace(list: anytype, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

fn overlap(a: ui.Rect, b: ui.Rect) bool {
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h;
}

/// The window widths checked: the narrowest window the app lays out
/// (`tests_ui_strip_folder_search`) to a wide external display.
const widths = [_]f32{ 760, 900, 1000, 1200, 1440, 1920, 2560 };

/// How many pairs of the peek's controls overlap, each printed.
fn overlaps(h: *Harness) !usize {
    var controls: std.ArrayList(u32) = .empty;
    defer controls.deinit(testing.allocator);
    try h.peekControls(&controls);
    // At least the sidebar toggle, the computer picker and Exit.
    try testing.expect(controls.items.len >= 3);
    var n: usize = 0;
    for (controls.items, 0..) |x, i| for (controls.items[i + 1 ..]) |y| {
        if (h.contains(x, y) or h.contains(y, x)) continue;
        const rx = h.visible(x);
        const ry = h.visible(y);
        if (overlap(rx, ry)) {
            std.debug.print("peek controls overlap at width {d}: {any} and {any}\n", .{ h.t.ctx.size.w, rx, ry });
            n += 1;
        }
    };
    for (controls.items) |x| {
        const r = h.visible(x);
        try testing.expect(r.x >= -0.5 and r.x + r.w <= h.t.ctx.size.w + 0.5);
    }
    return n;
}

fn expectNoOverlap(h: *Harness) !void {
    try testing.expectEqual(@as(usize, 0), try overlaps(h));
}

test "fullscreen peek FP-1: the peeked bar's controls never overlap, at every window width and with a long computer name" {
    const caption = @import("window_chrome.zig");
    defer caption.useMetricsOf(@import("builtin").os.tag);
    var overlapping: usize = 0;
    var missing: usize = 0;
    for ([_]std.Target.Os.Tag{ .macos, .windows }) |os| for ([_]@import("motion_rules.zig").UiMode{ .zen, .developer }) |mode| for (widths) |w| {
        caption.useMetricsOf(os);
        var h: Harness = undefined;
        try h.init(mode, w);
        defer h.deinit();
        h.peek();
        errdefer std.debug.print("os={t} mode={t} width={d}\n", .{ os, mode, w });
        try testing.expect(h.t.containsText("Northwind"));
        overlapping += try overlaps(&h);
        // Exit full screen is there, by name, with DESIGN.md's 32 pt target,
        // inside the bar.
        const exit = h.exitButton() orelse {
            missing += 1;
            continue;
        };
        const r = h.t.ctx.nodes.items[exit.node_index].rect;
        try testing.expect(r.w >= 32 and r.h >= 32);
        try testing.expect(r.y >= 0 and r.y + r.h <= chrome.header_height);
        try testing.expect(r.x + r.w <= w);
    };
    try testing.expectEqual(@as(usize, 0), overlapping);
    try testing.expectEqual(@as(usize, 0), missing);
}

test "fullscreen peek FP-2: Exit full screen is one icon, says what it does with its chord, and its whole target exits" {
    var h: Harness = undefined;
    try h.init(.developer, 1200);
    defer h.deinit();
    h.peek();
    const exit = h.exitButton() orelse return error.MissingExitFullScreen;
    const r = h.t.ctx.nodes.items[exit.node_index].rect;
    // An icon, not a label: the words are its name and tooltip only.
    try testing.expect(!h.t.containsText("Exit full screen"));
    try testing.expect(r.w <= 32.5);
    // One exit on screen: the pane header's stands down under the peek.
    var exits: usize = 0;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .image => |im| if (n.rect.y < chrome.header_height and im.source == .encoded and
            std.mem.eql(u8, im.source.encoded, @import("icons_svg").get("collapse-arrows")))
        {
            exits += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), exits);
    h.t.moveTo(r.x + r.w / 2, r.y + r.h / 2);
    h.t.advance(0.8);
    const tip_text = h.t.tooltipText() orelse return error.MissingTooltip;
    try testing.expect(std.mem.startsWith(u8, tip_text, "Exit full screen"));
    try testing.expect(tip_text.len > "Exit full screen".len);
    // A click in the target's corner, outside the 24 pt chip, still exits.
    h.t.click(r.x + 2, r.y + 2);
    h.t.settle(1);
    try testing.expect(!h.a.view.full_screen);
}

test "fullscreen peek FP-3: over a split the peek draws its bar only, not the window's pane headers on the cards" {
    for (widths) |w| {
        var h: Harness = undefined;
        try h.init(.developer, w);
        defer h.deinit();
        h.a.splitOpening(.horizontal, "b");
        h.t.settle(1);
        try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
        h.peek();
        errdefer std.debug.print("width={d}\n", .{w});
        var controls: std.ArrayList(u32) = .empty;
        defer controls.deinit(testing.allocator);
        try h.peekControls(&controls);
        for (controls.items) |i| {
            const r = h.visible(i);
            if (r.y + r.h > chrome.header_height + 0.5) {
                std.debug.print("peek control over the cards: {any}\n", .{r});
                return error.PeekDrawsOnCards;
            }
        }
        try expectNoOverlap(&h);
    }
}

test "fullscreen peek FP-4: an opaque tab backdrop covers the pane captions" {
    var h: Harness = undefined;
    try h.init(.zen, 1360);
    defer h.deinit();
    h.a.splitOpening(.horizontal, "b");
    h.t.settle(1);
    h.peek();

    const left = h.a.view.sidebar_width;
    for (h.t.ctx.nodes.items) |node| {
        if (!node.style.fixed or node.style.layer != 2) continue;
        const rect = node.rect;
        if (rect.x != left or rect.y != 0 or rect.h != chrome.header_height or rect.w != h.t.ctx.size.w - left) continue;
        const fill = node.style.background orelse continue;
        try testing.expectEqual(@as(f32, 1), fill.a);
        return;
    }
    return error.MissingFullscreenTabBackdrop;
}

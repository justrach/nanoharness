//! Tooltips that say what a control does and which key does it too, from
//! the user's own keymap, on made-up chats and projects (the shared
//! tab-strip fixture). Each test names the rule it checks.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const shortcuts = @import("shortcuts.zig");
const tip = @import("view_tooltip.zig");
const kit = @import("view_kit.zig");
const theme = @import("theme.zig");
const mac = @import("builtin").os.tag == .macos;
const none = std.math.maxInt(u32);

fn bind(h: *Harness, key: []const u8, combo: []const u8) !void {
    for (shortcuts.all) |entry| if (entry.slot == null and std.mem.eql(u8, entry.key, key)) {
        h.a.settings.setCombo(entry, combo);
        h.t.settle(1);
        return;
    };
    return error.ShortcutNotFound;
}

fn center(r: ui.Rect) [2]f32 {
    return .{ r.x + r.w / 2, r.y + r.h / 2 };
}

/// The tooltip after resting on `r` past every delay, from cold.
fn tipAt(h: *Harness, r: ui.Rect) ?[]const u8 {
    h.t.moveTo(600, 400);
    h.t.advance(0.5);
    const p = center(r);
    h.t.moveTo(p[0], p[1]);
    h.t.advance(0.8);
    return h.t.tooltipText();
}

/// The first accessible button whose name starts with `prefix`.
fn button(h: *Harness, prefix: []const u8) ?ui.A11yItem {
    for (h.t.ctx.a11y_items.items) |item| if (std.mem.startsWith(u8, item.label, prefix)) return item;
    return null;
}

fn rectOf(h: *Harness, item: ui.A11yItem) ui.Rect {
    return h.t.ctx.nodes.items[item.node_index].rect;
}

fn isIcon(node: anytype, comptime name: []const u8) bool {
    return switch (node.content) {
        .image => |im| im.source == .encoded and std.mem.eql(u8, im.source.encoded, @import("icons_svg").get(name)),
        else => false,
    };
}

/// The box `w`×`h` holding icon `name`, left of `max_x`.
fn iconBox(h: *Harness, comptime name: []const u8, w: f32, hh: f32, max_x: f32) ?ui.Rect {
    for (h.t.ctx.nodes.items, 0..) |node, i| {
        if (!isIcon(node, name)) continue;
        var at: u32 = @intCast(i);
        while (at != none) : (at = h.t.ctx.nodes.items[at].parent) {
            const box = h.t.ctx.nodes.items[at];
            if (box.rect.w == w and box.rect.h == hh and box.rect.x < max_x) return box.rect;
        }
    }
    return null;
}

/// `text`'s first rect left of `max_x`.
fn textLeftOf(h: *Harness, text: []const u8, max_x: f32) ?ui.Rect {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |t| if (std.mem.eql(u8, t.str, text) and node.rect.x < max_x) return node.rect,
        else => {},
    };
    return null;
}

test "tooltip craft: the title bar's sidebar toggle says Hide or Show, with the bound key" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.view.sidebar_open = true;
    h.t.settle(1);
    const hide = button(&h, "Hide sidebar") orelse return error.MissingHideSidebar;
    try testing.expectEqualStrings(if (mac) "Hide sidebar (⌘B)" else "Hide sidebar (Ctrl+B)", tipAt(&h, rectOf(&h, hide)) orelse return error.NoTooltip);
    h.a.view.sidebar_open = false;
    h.t.settle(1);
    const show = button(&h, "Show sidebar") orelse return error.MissingShowSidebar;
    try testing.expectEqualStrings(if (mac) "Show sidebar (⌘B)" else "Show sidebar (Ctrl+B)", tipAt(&h, rectOf(&h, show)) orelse return error.NoTooltip);
    // Rebinding the key changes what the tooltip says.
    try bind(&h, "toggleSidebar", "mod-alt-y");
    const again = button(&h, "Show sidebar") orelse return error.MissingShowSidebar;
    try testing.expectEqualStrings(if (mac) "Show sidebar (⌥⌘Y)" else "Show sidebar (Ctrl+Alt+Y)", tipAt(&h, rectOf(&h, again)) orelse return error.NoTooltip);
}

test "tooltip craft: an unlabelled title-bar glyph explains itself within a quarter second" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.view.sidebar_open = false;
    h.t.settle(1);
    const show = button(&h, "Show sidebar") orelse return error.MissingShowSidebar;
    h.t.moveTo(600, 400);
    h.t.advance(0.5);
    const p = center(rectOf(&h, show));
    h.t.moveTo(p[0], p[1]);
    h.t.advance(0.2);
    try testing.expect(h.t.tooltipText() == null);
    h.t.advance(0.1);
    try testing.expect(h.t.tooltipText() != null);
}

test "tooltip craft: sidebar search names its key, and the sidebar's help waits longer" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.view.sidebar_open = true;
    h.t.settle(1);
    const r = h.a.view.search_anchor orelse return error.MissingSearchButton;
    h.t.moveTo(600, 400);
    h.t.advance(0.5);
    const p = center(r);
    h.t.moveTo(p[0], p[1]);
    // The sidebar is crossed all day: not at half a second…
    h.t.advance(0.55);
    try testing.expect(h.t.tooltipText() == null);
    // …at 0.7.
    h.t.advance(0.2);
    try testing.expectEqualStrings(if (mac) "Search sessions (⌘F)" else "Search sessions (Ctrl+F)", h.t.tooltipText() orelse return error.NoTooltip);
}

test "tooltip craft: a session row's archive and more buttons say what they do" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.view.sidebar_open = true;
    h.t.settle(1);
    const side = h.a.view.sidebar_width;
    const title = textLeftOf(&h, "Alpha", side) orelse return error.MissingRow;
    h.t.moveTo(title.x + 2, title.y + 2);
    h.t.settle(0.2);
    const archive = iconBox(&h, "archive-minimalistic", 18, 18, side) orelse return error.MissingArchive;
    const more = iconBox(&h, "more-horizontal", 18, 18, side);
    // The open chat's row: the archive key acts on it.
    h.t.moveTo(center(archive)[0], center(archive)[1]);
    h.t.advance(0.8);
    try testing.expectEqualStrings(if (mac) "Archive (⇧⌘A)" else "Archive (Ctrl+Shift+A)", h.t.tooltipText() orelse return error.NoArchiveTooltip);
    if (more) |m| {
        h.t.moveTo(center(m)[0], center(m)[1]);
        h.t.advance(0.1);
        try testing.expectEqualStrings("More actions", h.t.tooltipText() orelse return error.NoMoreTooltip);
    }
    // Rebinding the key changes the words.
    try bind(&h, "archiveSession", "mod-alt-y");
    h.t.moveTo(title.x + 2, title.y + 2);
    h.t.settle(0.2);
    h.t.moveTo(center(archive)[0], center(archive)[1]);
    h.t.advance(0.8);
    try testing.expectEqualStrings(if (mac) "Archive (⌥⌘Y)" else "Archive (Ctrl+Alt+Y)", h.t.tooltipText() orelse return error.NoArchiveTooltip);
}

test "tooltip craft: the footer's theme and mode buttons name the action, not the mouse" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.view.sidebar_open = true;
    h.t.settle(1);
    // Every small control in the footer row, hovered in turn.
    var rects: [16]ui.Rect = undefined;
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (!node.style.control or r.x >= h.a.view.sidebar_width or r.y < 700 or r.w > 80 or r.h > 40) continue;
        if (n < rects.len) rects[n] = r;
        n += 1;
    }
    // The mode pill, by its word.
    for ([_][]const u8{ "Zen", "Dev", "Design" }) |word| if (textLeftOf(&h, word, h.a.view.sidebar_width)) |r| {
        if (r.y < 700) continue;
        if (n < rects.len) rects[n] = r;
        n += 1;
    };
    var theme_tip = false;
    var mode_tip = false;
    for (rects[0..@min(n, rects.len)]) |r| {
        const text = tipAt(&h, r) orelse continue;
        try testing.expect(std.mem.indexOf(u8, text, "Click") == null);
        try testing.expect(std.mem.indexOf(u8, text, "click") == null);
        if (std.mem.endsWith(u8, text, " theme")) theme_tip = true;
        if (std.mem.indexOf(u8, text, " mode (") != null) mode_tip = true;
    }
    try testing.expect(theme_tip);
    try testing.expect(mode_tip);
}

test "tooltip craft: the full-screen left handle's tooltip sits beside it, by the pointer" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.setFullScreen(true);
    h.a.view.sidebar_open = false;
    h.t.settle(1);
    // The handle is 10×96 at the left edge, centred; its first 8 points peek.
    const y = @max(@import("panel_chrome.zig").fs_top_inset, (780 - 96) / 2) + 48;
    h.t.moveTo(9.5, y);
    h.t.advance(0.8);
    try testing.expectEqualStrings(if (mac) "Show sidebar (⌘B)" else "Show sidebar (Ctrl+B)", h.t.tooltipText() orelse return error.NoHandleTooltip);
    const box = h.t.tooltipRect() orelse return error.NoHandleTooltip;
    // Right of the handle, level with it: not 50 points below the pointer.
    try testing.expectEqual(@as(f32, 10 + 6), box.x);
    try testing.expectApproxEqAbs(y, box.y + box.h / 2, 1);
}

test "tooltip craft: tab close buttons name the close key" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.openChatInTab("b");
    h.t.settle(1);
    var found = false;
    for (h.t.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, "Close tab")) continue;
        const r = rectOf(&h, item);
        if (r.w == 0) continue;
        const text = tipAt(&h, r) orelse continue;
        try testing.expectEqualStrings(if (mac) "Close tab (⌘W)" else "Close tab (Ctrl+W)", text);
        found = true;
        break;
    }
    try testing.expect(found);
}

const Lone = struct {
    clicks: usize = 0,
    fn view(s: *Lone, c: *ui.Context) void {
        const page = ui.div(c).column().p(60);
        defer page.end();
        if (kit.iconButton(c, theme.colors(true), .@"trash-bin-minimalistic", .{ .label = "Delete draft" })) s.clicks += 1;
    }
};

test "tooltip craft: an icon button with no tooltip given shows its accessible name" {
    var s: Lone = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Lone.view), .{});
    defer t.deinit();
    t.moveTo(72, 72);
    t.advance(0.6);
    try testing.expectEqualStrings("Delete draft", t.tooltipText() orelse return error.NoTooltip);
}

test "tooltip craft: withKey and withChord render the platform's badge" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings(if (mac) "⌘T" else "Ctrl+T", shortcuts.platformBadge(&buf, tip.entry("newSession").default));
    try testing.expectEqualStrings(if (mac) "⌘W" else "Ctrl+W", shortcuts.chordBadge(&buf, shortcuts.close_pane));
    try testing.expectEqualStrings(if (mac) "⌃⌘F" else "F11", shortcuts.chordBadge(&buf, shortcuts.full_screen));
}

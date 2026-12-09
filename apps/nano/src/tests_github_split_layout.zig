//! GitHub beside a ⌘D split keeps the split's panes in view (#396). Four
//! made-up chats, a made-up repository and issue; nothing from a real app.
const std = @import("std");
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const flow = @import("app_github_repository.zig");
const strip = @import("view_tab_strip.zig");
const chrome = @import("panel_chrome.zig");

const titles = [_][]const u8{ "Alder", "Birch", "Cedar", "Dogwood" };
const ids = [_][]const u8{ "a", "b", "c", "d" };
const repository: flow.Repository = .{
    .key = "github.com/demo/orchard",
    .host = "github.com",
    .owner = "demo",
    .name = "orchard",
    .url = "https://github.com/demo/orchard",
};
const issue_title = "Synthetic issue about pruning schedules";
const issue: flow.Page = .{ .repository = repository, .kind = .issue, .detail = .{
    .number = 42,
    .title = issue_title,
    .url = "https://github.com/demo/orchard/issues/42",
    .state = "open",
    .author = "demo-author",
    .createdAt = "2026-11-12",
    .updatedAt = "2026-11-13",
    .body = "A made-up issue for the layout test.",
} };

/// Four chats in a side-by-side split, focus on the first, at `w` × `h`.
fn setup(h: *Harness, dark: bool, w: f32, height: f32) !void {
    try h.init(dark);
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"a","deviceId":"local","title":"Alder","spaceId":"local-project","cwd":"/synthetic/orchard","branch":"main","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Birch","spaceId":"local-project","cwd":"/synthetic/orchard","branch":"main","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Cedar","spaceId":"local-project","cwd":"/synthetic/orchard","branch":"main","archived":false},
        \\ {"id":"d","deviceId":"local","title":"Dogwood","spaceId":"local-project","cwd":"/synthetic/orchard","branch":"main","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    const scene = try std.json.Stringify.valueAlloc(testing.allocator, .{ .BrowseCheckoutGitHub = .{ .@"$seq" = &[_]flow.Page{issue} } }, .{});
    defer testing.allocator.free(scene);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, scene, .{});
    h.a.engine.state = .connected;
    h.a.openChat("a", null);
    for (ids[1..]) |id| {
        h.a.splitPane(.horizontal);
        h.a.openChat(id, null);
    }
    h.a.focusPane(0);
    h.t.resize(w, height);
    h.t.settle(1);
}

/// Opens the issue's link from the focused chat, as a transcript click does.
fn openIssue(h: *Harness) void {
    flow.openLinked(&h.a, @import("github_link.zig").parse("https://github.com/demo/orchard/issues/42").?);
    while (h.a.engine.pump()) {}
    h.t.settle(1);
}

/// A title drawn above the panes: a pane header, or a tab in the strip.
/// A narrow tab cuts its title at the end ("Ce…"); its first letters stay.
fn headRect(h: *Harness, text: []const u8) ?@import("nanoui").ui.Rect {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (node.rect.y < h.a.view.chrome.y and node.rect.x >= h.a.view.sidebar_width) {
            if (std.mem.eql(u8, tx.str, text)) return node.rect;
            if (std.mem.endsWith(u8, tx.str, "…")) {
                const kept = tx.str[0 .. tx.str.len - "…".len];
                if (kept.len >= 2 and std.mem.startsWith(u8, text, kept)) return node.rect;
            }
        },
        else => {},
    };
    return null;
}
fn headed(h: *Harness, text: []const u8) bool {
    return headRect(h, text) != null;
}

/// Which chat each pane holds (an index into `ids`, copied rather than
/// borrowed: focus moves reallocate the app's own strings), its share, and
/// the focused pane.
const Layout = struct { panes: [4]usize, shares: [4]f32, focus: usize };
fn saved(h: *Harness) !Layout {
    const s = h.a.tabs.layout() orelse return error.NoSplit;
    var out: Layout = .{ .panes = undefined, .shares = undefined, .focus = s.focus };
    try testing.expectEqual(@as(usize, 4), s.panes.items.len);
    for (0..4) |ix| {
        const id = if (ix == s.focus) h.a.selected.? else s.panes.items[ix].?;
        out.panes[ix] = for (ids, 0..) |known, n| {
            if (std.mem.eql(u8, known, id)) break n;
        } else return error.UnknownChat;
        out.shares[ix] = s.shares.items[ix];
    }
    return out;
}
fn expectSame(want: Layout, got: Layout) !void {
    try testing.expectEqual(want.focus, got.focus);
    for (0..4) |ix| {
        try testing.expectEqual(want.panes[ix], got.panes[ix]);
        try testing.expectEqual(want.shares[ix], got.shares[ix]);
    }
}

fn snap(h: *Harness, name: []const u8) void {
    const dir = std.c.getenv("NANO_GITHUB_SPLIT_SNAP_DIR") orelse return;
    var buf: [1024]u8 = undefined;
    const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
    h.t.screenshot(path) catch {};
}

test "github split layout keeps four split chats beside an opened GitHub issue in a normal window and in fullscreen (#396)" {
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |full| {
        var h: Harness = undefined;
        try setup(&h, dark, 1512, 945);
        defer h.deinit();
        if (full) {
            h.a.setFullScreen(true);
            h.t.settle(1);
        }
        const before = try saved(&h);
        openIssue(&h);
        snap(&h, if (full) (if (dark) "four-splits-fullscreen-dark" else "four-splits-fullscreen-light") else (if (dark) "four-splits-window-dark" else "four-splits-window-light"));
        try testing.expect(h.a.panels.host_open);
        try testing.expect(h.t.hasText(issue_title));
        // Not one full-width outlet: every chat keeps its pane beside GitHub.
        try testing.expect(strip.layoutExpanded(&h.a) == null);
        try testing.expectEqual(@as(u32, 0), h.a.view.chrome.yielded);
        try testing.expect(h.a.view.chrome.host_width >= chrome.github_min_width);
        for (titles) |t| try testing.expect(h.t.hasText(t));
        if (!full) for (titles) |t| try testing.expect(headed(&h, t));
        const s = h.a.tabs.layout().?;
        for (0..4) |ix| try testing.expect(chrome.paneWidth(h.a.view.chrome.chat_width, s.shares.items, ix, 0, chrome.zen_gutter) >= chrome.pane_min_w);
        // Closing GitHub leaves the split exactly as it was.
        h.a.panels.host_open = false;
        h.t.settle(1);
        try expectSame(before, try saved(&h));
        try testing.expect(strip.layoutExpanded(&h.a) == null);
    };
}

test "github split layout yields the panes farthest from GitHub to rails that bring them back (#396)" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try setup(&h, dark, 1280, 800);
        defer h.deinit();
        const before = try saved(&h);
        openIssue(&h);
        snap(&h, if (dark) "yield-window-dark" else "yield-window-light");
        try testing.expect(strip.layoutExpanded(&h.a) == null);
        try testing.expect(h.t.hasText(issue_title));
        // Alder owns GitHub and has focus; Birch is nearest. Cedar and
        // Dogwood yield, each still a pane with its header over a rail.
        try testing.expectEqual(@as(u32, 0b1100), h.a.view.chrome.yielded);
        try testing.expect(headed(&h, "Alder") and headed(&h, "Birch"));
        try testing.expect(h.a.view.chrome.host_width >= chrome.github_min_width);
        // The rail's rectangle is read back the frame after it is first drawn.
        h.t.frame();
        const rail = h.a.view.strip.panes[2].body_rect orelse return error.MissingRail;
        try testing.expectApproxEqAbs(chrome.yielded_pane_w, rail.w, 0.5);
        // It says what it does, with the chat's own title.
        h.t.moveTo(rail.x + rail.w / 2, rail.y + rail.h / 2);
        h.t.advance(1.5);
        try testing.expectEqualStrings("Show Cedar", h.t.tooltipText() orelse return error.MissingRailTip);
        // Clicking Cedar's rail brings it back; GitHub stays beside Alder,
        // and Birch, now the farther of the others, yields in its place.
        h.t.click(rail.x + rail.w / 2, rail.y + rail.h / 2);
        h.t.settle(1);
        try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.focus);
        try testing.expectEqualStrings("a", h.a.panels.github_repository.owner.?);
        try testing.expect(strip.layoutExpanded(&h.a) == null);
        try testing.expectEqual(@as(u32, 0b1010), h.a.view.chrome.yielded);
        try testing.expect(headed(&h, "Cedar"));
        try testing.expect(h.t.hasText(issue_title));
        // Widening the window, or closing GitHub, returns every pane.
        h.t.resize(1700, 900);
        h.t.settle(1);
        try testing.expectEqual(@as(u32, 0), h.a.view.chrome.yielded);
        for (titles) |t| try testing.expect(headed(&h, t));
        h.a.focusPane(0);
        h.t.resize(1280, 800);
        h.t.settle(1);
        h.a.panels.host_open = false;
        h.t.settle(1);
        try testing.expectEqual(@as(u32, 0), h.a.view.chrome.yielded);
        try expectSame(before, try saved(&h));
    }
}

test "github split layout too narrow for any pane beside GitHub still names every pane in the strip (#396)" {
    // As on this platform, and with Windows' caption buttons beside the strip.
    const caption = @import("window_chrome.zig");
    const own = caption.trailing;
    defer caption.trailing = own;
    for ([_]f32{ own, caption.trailingFor(.windows) }) |trailing| {
        caption.trailing = trailing;
        try narrowOutlet();
    }
}

fn narrowOutlet() !void {
    var h: Harness = undefined;
    try setup(&h, true, 900, 700);
    defer h.deinit();
    const before = try saved(&h);
    openIssue(&h);
    snap(&h, "outlet-narrow-dark");
    // One focused outlet, but the other chats are not silently gone: each
    // keeps its tab in the strip (titles may be cut to the mark where a
    // platform's caption buttons leave less room), and its tab brings it up.
    try testing.expect(strip.layoutExpanded(&h.a) != null);
    try testing.expect(h.t.hasText(issue_title));
    const lane = strip.rendering.layout(&h.t.ctx, &h.a);
    var named: [4]bool = @splat(false);
    var host = false;
    for (lane.targets[0..lane.count]) |target| switch (target) {
        .chat => |ix| named[ix] = true,
        .host => host = true,
        .files => {},
    };
    try testing.expect(host);
    for (named) |n| try testing.expect(n);
    // Where no caption buttons share the bar, every title shows.
    if (@import("window_chrome.zig").trailing == 0) for (titles) |t| try testing.expect(headed(&h, t));
    h.t.frame();
    const cedar = h.a.view.strip.panes[2].slot_rect orelse return error.MissingCedarTab;
    try testing.expect(cedar.w > 0 and cedar.y < h.a.view.chrome.y);
    h.t.click(cedar.x + cedar.w / 2, cedar.y + cedar.h / 2);
    h.t.settle(1);
    const shown = strip.layoutExpanded(&h.a) orelse return error.NoOutlet;
    try testing.expect(shown == .chat and shown.chat == 2);
    h.a.panels.host_open = false;
    h.a.focusPane(0);
    h.t.settle(1);
    try testing.expect(strip.layoutExpanded(&h.a) == null);
    try expectSame(before, try saved(&h));
}

test "github split layout githubRow: all fit, nearest stay, focus stays, outlet last" {
    const pref: f32 = 520;
    // Wide: nothing yields and GitHub keeps its ordinary share.
    {
        const r = chrome.githubRow(2400, 4, 0, 0, 0, 520, pref);
        try testing.expectEqual(@as(u32, 0), r.yielded);
        try testing.expect(!r.outlet);
        try testing.expectEqual(@as(f32, 520), r.host_width);
    }
    // The share would leave GitHub under its minimum: it gets its minimum
    // while every pane can keep its own.
    {
        const r = chrome.githubRow(1255, 4, 0, 0, 0, 375, pref);
        try testing.expectEqual(@as(u32, 0), r.yielded);
        try testing.expectEqual(chrome.github_min_width, r.host_width);
    }
    // Room for two panes: GitHub's own and its nearest, the left on a tie.
    {
        const r = chrome.githubRow(1023, 4, 0, 1, 1, 300, pref);
        try testing.expect(!r.outlet);
        try testing.expectEqual(@as(u32, 0b1100), r.yielded);
        try testing.expect(r.host_width >= chrome.github_min_width);
    }
    // A focused pane far from GitHub's stays too.
    {
        const r = chrome.githubRow(1023, 4, 0, 0, 3, 300, pref);
        try testing.expectEqual(@as(u32, 0b0110), r.yielded);
    }
    // Only one fits and focus is elsewhere: the outlet, not a hidden focus.
    {
        const r = chrome.githubRow(760, 4, 0, 0, 3, 300, pref);
        try testing.expect(r.outlet);
    }
    // Files never yields; it keeps a pane's minimum.
    {
        const r = chrome.githubRow(1100, 4, 1, 0, 0, 300, pref);
        try testing.expectEqual(@as(u32, 0b1110), r.yielded);
    }
    // A single chat beside GitHub: side by side down to the pane minimum.
    {
        try testing.expect(!chrome.githubRow(620, 1, 0, 0, 0, 300, pref).outlet);
        try testing.expect(chrome.githubRow(619, 1, 0, 0, 0, 300, pref).outlet);
    }
}

test "github split layout frame: kept panes share the rest, rails keep their place" {
    for ([_]f32{ 0, 224 }) |sidebar| for ([_]f32{ 900, 1024, 1280, 1440, 1512, 1728, 2560 }) |w| for (1..5) |n| for (0..n) |parent| {
        const f = chrome.zenGithubFrame(w, 900, sidebar, 224, chrome.header_height, n, true, false, 520, parent, parent);
        if (f.compact_host) continue;
        try testing.expect(f.host_width >= chrome.github_min_width);
        try testing.expect(!chrome.yields(f.yielded, parent));
        var shares: [4]f32 = undefined;
        for (shares[0..n]) |*s| s.* = 1 / @as(f32, @floatFromInt(n));
        var total: f32 = 0;
        for (0..n) |ix| {
            const pw = chrome.paneWidth(f.chat_width, shares[0..n], ix, f.yielded, chrome.zen_gutter);
            if (chrome.yields(f.yielded, ix)) {
                try testing.expectEqual(chrome.yielded_pane_w, pw);
            } else try testing.expect(pw >= chrome.pane_min_w - 0.01);
            total += pw;
        }
        total += chrome.zen_gutter * @as(f32, @floatFromInt(n - 1));
        try testing.expectApproxEqAbs(f.chat_width, total, 0.01);
        // The row fills the room the window gives it and no more.
        try testing.expect(f.x + f.width <= w + 0.01);
    };
}

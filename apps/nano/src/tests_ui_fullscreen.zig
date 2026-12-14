//! Synthetic regressions for browse-style minimal black-canvas fullscreen
//! mode: pure #000000 frame surround, zero top bar, auto-collapsed sidebar,
//! split panes edge-to-edge on black, and complete ⌘K keyboard cockpit.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const chrome = @import("panel_chrome.zig");
const panel_chrome = @import("view_panel_chrome.zig");
const theme = @import("theme.zig");
const palette = @import("view_palette.zig");
const icons_svg = @import("icons_svg");
const settings_view = @import("view_settings.zig");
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
            \\[{"id":"studio","name":"Studio Mac"}]
        );
        try replace(&h.a.spaces,
            \\[{"id":"fieldnotes","deviceId":"studio","path":"/synthetic/fieldnotes"},
            \\ {"id":"harbor","deviceId":"studio","path":"/synthetic/harbor"}]
        );
        try replace(&h.a.chats,
            \\[{"id":"cedar","deviceId":"studio","title":"Cedar layout audit","spaceId":"fieldnotes","archived":false,"lastMessageAt":"2026-11-24T01:00:00Z"},
            \\ {"id":"rowan","deviceId":"studio","title":"Rowan palette review","spaceId":"harbor","archived":false,"lastMessageAt":"2026-11-24T00:50:00Z"},
            \\ {"id":"birch","deviceId":"studio","title":"Birch sidebar pass","spaceId":"fieldnotes","archived":false,"lastMessageAt":"2026-11-24T00:40:00Z"}]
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

fn seedTranscript(h: *Harness) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[
        \\ {"id":"m1","role":"user","parts":[{"kind":"text","text":"Hide window chrome in full screen and switch everything through Cmd+K."}]},
        \\ {"id":"m2","role":"assistant","parts":[{"kind":"text","text":"Minimal full screen paints pure #000000 behind the card, removes the top tab strip, collapses the sidebar, and promotes open tabs plus screen controls into Cmd+K."}]}
        \\]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
}

fn replace(list: anytype, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

fn countCardRects(h: *Harness, y: f32, want_h: f32, border: ui.Color) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        if (@abs(node.style.radius - chrome.zen_radius) > 0.1) continue;
        if (@abs(node.rect.y - y) > 0.5 or @abs(node.rect.h - want_h) > 0.5) continue;
        if (node.style.border) |b| if (std.meta.eql(b, border)) {
            n += 1;
        };
    }
    return n;
}

fn pixel(image: anytype, x: usize, y: usize) [4]u8 {
    const i = (y * image.width + x) * 4;
    return image.bytes[i..][0..4].*;
}

// Sample empty padding inside both surfaces, away from text and controls.
fn expectJoinedEdge(h: *Harness) !void {
    const image = try h.t.render(testing.allocator);
    defer image.deinit(testing.allocator);
    const scale: usize = @intFromFloat(h.t.scale);
    const x: usize = @intFromFloat(h.a.view.sidebar_width * h.t.scale);
    const top: usize = @intFromFloat(h.a.view.chrome.y * h.t.scale);
    const bottom: usize = @intFromFloat((h.a.view.chrome.y + h.a.view.chrome.height) * h.t.scale);
    const sidebar = pixel(image, x - 16 * scale, top + 2 * scale);
    const page = pixel(image, x + 16 * scale, top + 2 * scale);
    const seam = pixel(image, x - 1, image.height / 2);
    try testing.expect(!std.meta.eql(sidebar, page));
    try testing.expect(!std.meta.eql(sidebar, seam) and !std.meta.eql(page, seam));
    // The title bar shares the page, down to the rule below the title.
    try testing.expectEqual(page, pixel(image, x + 16 * scale, 0));
    try testing.expectEqual(page, pixel(image, x + 16 * scale, top - scale - 1));
    try testing.expect(!std.meta.eql(page, pixel(image, x + 16 * scale, top - 1)));
    // The toolbar, navigation and footer occupy one borderless column.
    for ([_]usize{ 0, top / 2, top - 1, top, top + 1, image.height / 2, image.height - 1 }) |y| {
        try testing.expectEqual(sidebar, pixel(image, 0, y));
        try testing.expectEqual(sidebar, pixel(image, 3 * scale, y));
    }
    for (0..x - scale) |i| try testing.expectEqual(sidebar, pixel(image, i, image.height - 1));
    for (x + 20 * scale..image.width) |i| try testing.expectEqual(page, pixel(image, i, image.height - 1));
    try testing.expectEqual(page, pixel(image, image.width - 1, top + 2 * scale));
    try testing.expectEqual(page, pixel(image, image.width - 1, image.height / 2));
    // Only sidebar color can show outside either arc.
    const start: usize = 0;
    for ([_]bool{ false, true }) |lower| {
        const y = if (lower) bottom - 1 else start;
        const inside = if (lower) y - 3 * scale else y + 3 * scale;
        for (x - scale..x + 2 * scale) |i| try testing.expectEqual(sidebar, pixel(image, i, y));
        try testing.expectEqual(page, pixel(image, x + 16 * scale, y));
        try testing.expectEqual(page, pixel(image, x + 10 * scale, inside));
        // The divider turns with the corner instead of stopping short.
        var has_stroke = false;
        for (x - scale..x + 8 * scale) |i| {
            const color = pixel(image, i, inside);
            if (!std.meta.eql(color, page) and !std.meta.eql(color, sidebar)) has_stroke = true;
        }
        try testing.expect(has_stroke);
    }
    for ([_]usize{ start + 20 * scale, image.height / 2, bottom - 20 * scale }) |y| {
        for (x - 6 * scale..x - scale) |i| try testing.expectEqual(sidebar, pixel(image, i, y));
        for (x - scale..x) |i| try testing.expectEqual(seam, pixel(image, i, y));
        for (x..x + 6 * scale) |i| try testing.expectEqual(page, pixel(image, i, y));
    }
}

// The pinned navigation, outer gutters and corner cutouts share one black
// surround. Check rendered pixels: a theme-colored layer can hide a black root.
fn expectBlackSurround(h: *Harness) !void {
    const image = try h.t.render(testing.allocator);
    defer image.deinit(testing.allocator);
    const scale: usize = @intFromFloat(h.t.scale);
    const frame = h.a.view.chrome;
    const x: usize = @intFromFloat(frame.x * h.t.scale);
    const y: usize = @intFromFloat(frame.y * h.t.scale);
    const black = [4]u8{ 0, 0, 0, 255 };
    try testing.expectEqual(black, pixel(image, 0, image.height / 2));
    try testing.expectEqual(black, pixel(image, x, y));
    try testing.expectEqual(black, pixel(image, x, image.height - 7 * scale));
    try testing.expectEqual(black, pixel(image, image.width - 2 * scale, image.height / 2));
    try testing.expectEqual(black, pixel(image, image.width / 2, image.height - 2 * scale));
    try testing.expectEqual(h.a.view.sidebar_width + chrome.zen_gutter / 2, frame.x);
    try testing.expectEqual(h.t.ctx.size.w - chrome.zen_gutter, frame.x + frame.width);
    try testing.expectEqual(h.t.ctx.size.h - chrome.zen_gutter, frame.y + frame.height);
}

test "fullscreen keeps a black surround when pinned and restores the joined window on exit" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.settings.applyUiMode(.zen);
        h.a.settings.setText("surface", "opaque");
        h.t.settle(1);
        try testing.expect(h.a.view.strip.active_tab_anchor == null);
        try expectJoinedEdge(&h);

        h.a.setFullScreen(true);
        h.t.settle(1);
        try testing.expectEqual(chrome.zen_gutter, h.a.view.chrome.x);
        h.press(.{ .key = 'b', .cmd = true });
        try testing.expect(h.a.view.sidebar_open);
        try expectBlackSurround(&h);
        h.a.setFullScreen(false);
        h.t.settle(1);
        try expectJoinedEdge(&h);
    }
}

test "joined sidebar follows width changes but leaves a gutter between split chats" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    for ([_]@import("motion_rules.zig").UiMode{ .zen, .design, .developer }, [_]u16{ 224, 300, 400 }) |mode, width| {
        h.a.settings.applyUiMode(mode);
        h.a.settings.setNumber("sidebarWidth", @floatFromInt(width));
        h.t.resize(960 + @as(f32, @floatFromInt(width)), 720);
        h.t.settle(1);
        try testing.expectEqual(@as(f32, @floatFromInt(width)), h.a.view.chrome.x);
        try testing.expectEqual(@as(f32, 960), h.a.view.chrome.width);
        try testing.expectEqual(@as(f32, 720 - 42), h.a.view.chrome.height);
    }

    h.a.splitPane(.horizontal);
    h.a.openChat("rowan", null);
    h.t.settle(1);
    var panes: [2]ui.Rect = undefined;
    var count: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (node.style.background == null or node.style.radius != chrome.zen_radius or !node.style.clip or r.y != h.a.view.chrome.y or r.h != h.a.view.chrome.height or r.x < h.a.view.sidebar_width) continue;
        try testing.expect(count < panes.len);
        try testing.expectEqual(if (count == 0) @as(u4, 0b1000) else 0b0100, node.style.clip_corners);
        try testing.expect(node.style.border == null);
        panes[count] = r;
        count += 1;
    }
    try testing.expectEqual(panes.len, count);
    try testing.expectEqual(h.a.view.sidebar_width, panes[0].x);
    try testing.expectEqual(chrome.zen_gutter, panes[1].x - panes[0].x - panes[0].w);
    try testing.expectEqual(@as(f32, 1360), panes[1].x + panes[1].w);
}

test "minimal fullscreen paints pure #000000 canvas, removes the top bar, and restores windowed chrome on exit" {
    for ([_]bool{ false, true }) |dark| {
        for ([_]bool{ false, true }) |frosted| {
            var h: Harness = undefined;
            try h.init(dark);
            defer h.deinit();
            h.a.settings.setText("surface", if (frosted) "frosted" else "opaque");
            h.a.openChatInTab("rowan");
            h.t.settle(1);
            // The new tab's anchor comes from the preceding layout pass.
            // A settled frame with no animations may be the first one.
            h.t.frame();

            // Windowed baseline shows top bar & sidebar toggle at y < 42.
            try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
            try testing.expect(!h.a.view.full_screen);
            try testing.expect(h.a.view.sidebar_open);
            try testing.expectEqual(@as(f32, chrome.header_height), h.a.view.chrome.y);
            try testing.expect(h.a.view.strip.active_tab_anchor != null);

            // Enter fullscreen: black surround, collapsed sidebar, 10pt top bezel handle + 28pt borderless pane header.
            h.a.setFullScreen(true);
            h.t.settle(1);
            try testing.expect(h.a.view.full_screen);
            try testing.expect(!h.a.view.sidebar_open);
            try testing.expectEqual(@as(f32, 0), h.a.view.sidebar_width);
            try testing.expectEqual(@as(f32, 0), h.t.ctx.title_bar_height);
            try testing.expectEqual(ui.Color.black, h.t.ctx.node(0).style.background.?);
            try testing.expectEqual(ui.Color.black, h.t.ctx.theme.background);
            try testing.expectEqual(@as(f32, chrome.fs_top_inset), h.a.view.chrome.y);
            try testing.expectEqual(@as(f32, 780 - chrome.fs_top_inset - chrome.zen_gutter), h.a.view.chrome.height);
            try testing.expect(h.a.view.strip.active_tab_anchor == null);
            try testing.expect(h.a.view.updates_anchor == null);
            try testing.expectEqual(@as(usize, 1), countCardRects(&h, chrome.fs_top_inset, 780 - chrome.fs_top_inset - chrome.zen_gutter, ui.Color.white.alpha(0.095)));
            // Cards keep their crisp light/dark fill rather than turning black.
            const k = theme.colors(dark);
            try testing.expect(!std.meta.eql(panel_chrome.zenPageBg(k), ui.Color.black));

            // Other open tab label ("Cedar") does not linger in a hidden top bar, while active session ("Rowan") sits in the 28pt strip.
            for (h.t.ctx.nodes.items) |node| {
                if (node.content == .text and node.rect.y < chrome.fs_handle_h) return error.TopTabBarRenderedInFullScreen;
                if (node.content == .text and std.mem.startsWith(u8, node.content.text.str, "Cedar") and node.rect.y < chrome.header_height) {
                    return error.TopTabBarRenderedInFullScreen;
                }
            }
            const strip_title = h.t.findText("Rowan palette review") orelse return error.MissingPaneHeaderTitle;
            try testing.expect(strip_title.y >= chrome.fs_handle_h and strip_title.y + strip_title.h <= chrome.fs_top_inset);

            // Exit fullscreen restores prior sidebar state and 42pt header geometry.
            h.a.setFullScreen(false);
            h.t.settle(1);
            h.t.frame();
            try testing.expect(!h.a.view.full_screen);
            try testing.expect(h.a.view.sidebar_open);
            try testing.expectEqual(@as(f32, chrome.header_height), h.a.view.chrome.y);
            try testing.expect(h.a.view.strip.active_tab_anchor != null);
        }
    }
}

test "split panes sit in borderless 28pt black header strips at 38pt top inset in fullscreen" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.a.openChat("rowan", null);
    h.a.setFullScreen(true);
    h.t.settle(1);

    try testing.expectEqual(@as(f32, chrome.fs_top_inset), h.a.view.chrome.y);
    try testing.expectEqual(@as(f32, 780 - chrome.fs_top_inset - chrome.zen_gutter), h.a.view.chrome.height);
    try testing.expect(!h.t.hasText("Split · 2 panes"));

    var pane_cards: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        if (@abs(node.style.radius - chrome.zen_radius) < 0.1 and
            @abs(node.rect.y - chrome.fs_top_inset) < 0.5 and
            @abs(node.rect.h - (780 - chrome.fs_top_inset - chrome.zen_gutter)) < 0.5 and
            node.rect.w > 400 and node.rect.w < 700)
        {
            pane_cards += 1;
        }
    }
    try testing.expectEqual(@as(usize, 2), pane_cards);
    h.snap("browse-fs-split");
    h.press(.{ .key = 'b', .cmd = true });
    try expectBlackSurround(&h);
}

test "⌘K drives fullscreen entry, open tab switching, sidebar peeking, top handle peek, and fullscreen exit" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.openChatInTab("rowan");
    h.a.openChatInTab("cedar");
    try seedTranscript(&h);
    h.t.settle(1);
    try testing.expectEqualStrings("cedar", h.a.selected.?);
    h.snap("fullscreen-before");

    // Enter full screen via ⌘K.
    h.press(.{ .key = 'k', .cmd = true });
    try testing.expect(h.a.view.palette.open);
    h.t.typeText("full screen");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Enter full screen"));
    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.full_screen);
    try testing.expect(!h.a.view.sidebar_open);
    h.snap("fullscreen-after-clean");

    // Click top bezel pill handle to reveal the floating top tab bar, then Escape to tuck it away.
    try testing.expect(!h.a.view.fs_top_peek);
    h.t.click(600, 5);
    h.t.settle(1);
    try testing.expect(h.a.view.fs_top_peek);
    try testing.expect(h.t.hasText("Rowan palette review"));
    h.press(.{ .key = S.escape });
    try testing.expect(!h.a.view.fs_top_peek);
    try testing.expect(h.a.view.full_screen);

    // Open ⌘K in fullscreen: placeholder mentions open tabs, idle commands show Exit full screen / Toggle sidebar / Split pane right,
    // and Section 0 surfaces Rowan (the inactive open workspace tab).
    h.press(.{ .key = 'k', .cmd = true });
    try testing.expect(h.a.view.palette.open);
    try testing.expect(h.t.hasText("Search open tabs, commands and chats…"));
    try testing.expect(h.t.hasText("Exit full screen"));
    try testing.expect(h.t.hasText("Toggle sidebar"));
    try testing.expect(h.t.hasText("Split pane right"));
    try testing.expect(h.t.hasText("2 open"));
    h.snap("fullscreen-after-palette");
    // First item is the other open tab ("Rowan palette review"): Return switches cleanly without opening a duplicate tab.
    h.press(.{ .key = S.enter });
    try testing.expectEqualStrings("rowan", h.a.selected.?);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);

    // Toggle the docked sidebar in fullscreen through ⌘K.
    h.press(.{ .key = 'k', .cmd = true });
    h.t.typeText("toggle sidebar");
    h.t.settle(1);
    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.sidebar_open);
    try expectBlackSurround(&h);
    h.snap("browse-fs-cmdb");

    // Exit full screen via ⌘K (Cmd+Ctrl+F shortcut also toggles cleanly in headless mode).
    h.press(.{ .key = 'k', .cmd = true });
    h.t.typeText("exit full");
    h.t.settle(1);
    h.press(.{ .key = S.enter });
    try testing.expect(!h.a.view.full_screen);
    try testing.expect(h.a.view.strip.active_tab_anchor != null);

    // Re-enter and exit via Ctrl+Cmd+F keybinding.
    h.press(.{ .key = 'f', .cmd = true, .ctrl = true });
    try testing.expect(h.a.view.full_screen);
    h.press(.{ .key = 'f', .cmd = true, .ctrl = true });
    try testing.expect(!h.a.view.full_screen);
}

fn expectSidebarBorderless(h: *Harness, side_w: f32) !void {
    for (h.t.ctx.nodes.items) |node| {
        if (node.rect.y < chrome.fs_top_inset - 1 or node.rect.x + node.rect.w > side_w + 1) continue;
        if (node.style.radius >= 8 and node.rect.w > 180 and node.rect.h > 400) {
            if (node.style.background) |bg| if (bg.a > 0.05 and (bg.r > 0.02 or bg.g > 0.02 or bg.b > 0.02)) {
                return error.FullscreenSidebarShouldNotFloatAsCard;
            };
            if (node.style.border != null and node.style.border_width > 0) {
                return error.FullscreenSidebarShouldNotHaveCardBorder;
            }
        }
    }
}

fn expectSidebarText(h: *Harness, label: []const u8, max_x: f32, dark: bool) !ui.Rect {
    for (h.t.ctx.nodes.items) |node| {
        if (node.content != .text) continue;
        if (!std.mem.eql(u8, node.content.text.str, label)) continue;
        if (node.rect.x > max_x) continue;
        const fg = node.content.text.style.color orelse return error.MissingTextColor;
        if (dark) {
            if (fg.r < 0.55 or fg.g < 0.55 or fg.b < 0.55) return error.SidebarTextNotLightOnDark;
        } else if (fg.r > 0.55 or fg.g > 0.55 or fg.b > 0.55) return error.SidebarTextNotDarkOnLight;
        return node.rect;
    }
    return error.MissingSidebarText;
}

fn findFooterThemeGlyph(h: *Harness, max_x: f32) ![]const u8 {
    for (h.t.ctx.nodes.items) |node| {
        if (node.content != .image or node.rect.y < 700 or node.rect.x > max_x) continue;
        switch (node.content.image.source) {
            .encoded => |bytes| {
                if (std.mem.eql(u8, bytes, icons_svg.get("sun"))) return "sun";
                if (std.mem.eql(u8, bytes, icons_svg.get("moon"))) return "moon";
                if (std.mem.eql(u8, bytes, icons_svg.get("monitor"))) return "monitor";
            },
            else => {},
        }
    }
    return error.MissingThemeGlyph;
}

test "fullscreen pinned and peeking sidebars share the black bezel in Light and Dark" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.settings.setText("surface", "opaque");
        h.a.settings.applyUiMode(.zen);
        h.a.settings.setText("appearance", if (dark) "dark" else "light");
        try seedTranscript(&h);
        h.t.settle(1);

        // The chat meets the sidebar directly until entering fullscreen.
        _ = try @import("tests_ui_tab_strip.zig").expectDocked(&h.t.ctx, h.a.view.sidebar_width, chrome.header_height);
        h.a.setFullScreen(true);
        h.a.view.sidebar_open = true;
        h.t.settle(1);
        const side_w = h.a.view.sidebar_width;
        try testing.expect(side_w > 200);
        try expectBlackSurround(&h);
        try expectSidebarBorderless(&h, side_w);

        const nav_row_rect = try expectSidebarText(&h, "New chat", side_w, true);
        try testing.expect(nav_row_rect.x >= 10 and nav_row_rect.x <= 44);
        _ = try expectSidebarText(&h, "All projects", side_w, true);
        try testing.expectEqualStrings(if (dark) "moon" else "sun", try findFooterThemeGlyph(&h, side_w));

        // Collapse docked sidebar and trigger left-edge peek: also borderless on #000000 black.
        h.a.view.sidebar_open = false;
        h.t.settle(1);
        h.t.moveTo(4, 390);
        h.t.advance(0.16);
        h.t.settle(1);
        try testing.expect(h.a.view.fs_left_peek);
        const peek_w = h.a.view.fs_left_peek_w;
        try testing.expect(peek_w > 200);
        try expectSidebarBorderless(&h, peek_w);
        _ = try expectSidebarText(&h, "New chat", peek_w, true);
    }
}

test "fullscreen Settings keeps a legible Back control on the black surround" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.setText("surface", "opaque");
    h.a.settings.applyUiMode(.zen);
    h.a.settings.setText("appearance", "light");
    settings_view.open(&h.a);
    h.a.setFullScreen(true);
    h.t.settle(1);

    const side_w = h.a.view.sidebar_width;
    try testing.expect(side_w > 200);
    try expectBlackSurround(&h);
    try expectSidebarBorderless(&h, side_w);
    _ = try expectSidebarText(&h, "Back to chats", side_w, true);
}

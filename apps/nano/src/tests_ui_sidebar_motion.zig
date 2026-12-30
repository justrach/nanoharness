//! Synthetic headless coverage of the shell's sliding sidebar geometry.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const chrome = @import("panel_chrome.zig");
const testing = std.testing;
const sidebar_width = @import("settings.zig").sidebar_default;

/// The first text drawn that starts with `prefix`.
fn textStarting(t: *ui.Tester, prefix: []const u8) ?ui.Rect {
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, prefix)) return n.rect,
        else => {},
    };
    return null;
}

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = false;
        h.a.settings.setText("surface", "opaque");
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic","deviceId":"d","title":"Synthetic sidebar chat","archived":false},
            \\ {"id":"other","deviceId":"d","title":"Other synthetic chat","archived":false}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.a.openChat("synthetic", null);
        const messages = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"reset":[
            \\ {"id":"u1","role":"user","parts":[{"id":"p","kind":"text","text":"First synthetic prompt"}]},
            \\ {"id":"answer","role":"assistant","status":"complete","parts":[{"id":"p","kind":"text","text":"Synthetic sidebar answer"}]},
            \\ {"id":"u2","role":"user","parts":[{"id":"p","kind":"text","text":"Second synthetic prompt"}]}]}
        , .{});
        defer messages.deinit();
        try h.a.transcript.apply(messages.value);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = false });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn sidebarHasText(h: *Harness, label: []const u8) bool {
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |text| if (node.rect.x < h.a.settings.sidebarWidth() and std.mem.eql(u8, text.str, label)) return true,
            else => {},
        };
        return false;
    }

    fn toggle(h: *Harness) void {
        _ = h.t.shortcut(.{ .key = 'b', .cmd = true });
    }

    /// The instrument strip's active tab label (titlebar lane, above the
    /// sidebar's 38-point content start): what the ⌘B tween must carry.
    fn stripTabX(h: *Harness) ?f32 {
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |text| if (node.rect.y < 38 and std.mem.eql(u8, text.str, "Synthetic sidebar chat")) return node.rect.x,
            else => {},
        };
        return null;
    }

    fn stripTabXAt(h: *Harness, at: []const u8) !f32 {
        _ = at;
        return stripTabX(h) orelse error.MissingStripTab;
    }

    fn origin(h: *Harness) f32 {
        // The chat allocation now excludes the trailing workspace gutter;
        // subtracting it from the window no longer measures sidebar motion.
        return h.a.view.sidebar_width;
    }

    fn geometry(h: *Harness) !void {
        const x = h.origin();
        const panel_x = h.a.view.chrome.x;
        const radius = chrome.zen_radius * h.a.view.chrome.leading / chrome.zen_gutter;
        var main = false;
        var side = false;
        var header = false;
        var body = false;
        var rail_ticks: usize = 0;
        for (h.t.ctx.nodes.items) |node| {
            const r = node.rect;
            if (@abs(r.x - x) < 1 and @abs(r.w - (1200 - x)) < 1 and r.h == 780) main = true;
            if (r.w == sidebar_width and r.h == 780) {
                try testing.expectApproxEqAbs(x - sidebar_width, r.x, 1);
                side = true;
            }
            if (node.style.background != null and @abs(node.style.radius - radius) < 0.1 and @abs(r.x - panel_x) < 1 and @abs(r.y - chrome.header_height) < 1 and @abs(r.h - h.a.view.chrome.height) < 1) body = true;
            // The panel's own one-point border, then the rail's16px inset.
            if (r.h == 2 and r.w == 12 and @abs(r.x - (panel_x + 1 + 16)) < 1) rail_ticks += 1;
            switch (node.content) {
                .text => |text| if (std.mem.eql(u8, text.str, "Synthetic sidebar chat") and r.y < 38) {
                    // Active folder tabs follow the animated panel origin,
                    // clearing only the live titlebar controls when collapsed.
                    const left = @max(@import("view_tab_strip.zig").leftInset(&h.a), h.a.view.chrome.leading);
                    // Padding, the mark and status box (`tab_parts`), the title's gap.
                    const tab_parts = @import("tab_parts.zig");
                    try testing.expectApproxEqAbs(x + left + 8 + tab_parts.leadWidth(1, 0) + tab_parts.title_space, r.x, 1);
                    header = true;
                },
                else => {},
            }
        }
        try testing.expect(main and (side or x == 0) and header and body);
        try testing.expectEqual(@as(usize, 2), rail_ticks);
        // Read final layout rather than the composer's previous-frame anchor.
        var composer = false;
        const column = @import("view_settings_appearance.zig").default_transcript_width;
        for (h.t.ctx.nodes.items) |node| {
            if (node.rect.w == column and node.rect.h == 49) {
                try testing.expectApproxEqAbs(panel_x + (h.a.view.chrome.chat_width - column) / 2, node.rect.x, 1);
                composer = true;
            }
        }
        try testing.expect(composer);
        const answer = h.t.findText("Synthetic sidebar answer") orelse return error.MissingVisibleReply;
        try testing.expect(answer.y >= 38 and answer.y + answer.h < h.t.size.h - 89);
    }
};

test "workspace polish: sidebar prose preserves a readable beginning and issue numbers survive" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic","deviceId":"d","title":"Designing a faster search index","archived":false},
        \\ {"id":"other","deviceId":"d","title":"Fix preview regression in #846","archived":false},
        \\ {"id":"more","deviceId":"d","title":"Compare the new color palette.","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.t.settle(1);
    var prose = false;
    var sentence = false;
    var issue = false;
    for (h.t.ctx.nodes.items) |n| {
        if (n.rect.x >= sidebar_width or n.content != .text) continue;
        const s = n.content.text.str;
        if (std.mem.startsWith(u8, s, "Designing a fast") and std.mem.endsWith(u8, s, "…")) prose = true;
        if (std.mem.startsWith(u8, s, "Compare the new") and std.mem.endsWith(u8, s, "…")) sentence = true;
        if (std.mem.endsWith(u8, s, "… #846")) issue = true;
    }
    try testing.expect(prose and issue and sentence);
}

test "adaptive title distinguishes compact history and keeps keyboard navigation" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic","deviceId":"d","title":"Review the latest desktop release notes","archived":false},
        \\ {"id":"other","deviceId":"d","title":"Review the latest mobile release notes","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.t.settle(1);
    for ([_][]const u8{ "desktop", "mobile" }) |word| {
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text or node.rect.x >= sidebar_width) continue;
            const label = node.content.text.str;
            if (std.mem.indexOf(u8, label, word) == null) continue;
            try testing.expect(std.mem.indexOf(u8, label, "…") != null);
            try testing.expect(node.rect.x + node.rect.w <= sidebar_width + 0.5);
            break;
        } else return error.MissingDistinctHistoryTitle;
    }
    for (0..60) |_| {
        h.t.key(.tab);
        const hint = h.t.ctx.tooltip.shown orelse continue;
        if (std.mem.eql(u8, hint.text, "Review the latest mobile release notes")) break;
    } else return error.MissingFocusedTitle;
    h.t.key(.enter);
    try testing.expectEqualStrings("other", h.a.selected orelse return error.MissingSelection);
}

test "adaptive title keeps different beginnings of long final words" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic","deviceId":"d","title":"Discuss rollout for production","archived":false},
        \\ {"id":"other","deviceId":"d","title":"Discuss rollout for postproduction","archived":false},
        \\ {"id":"more","deviceId":"d","title":"Discuss rollout for preproduction","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.t.settle(1);
    for ([_][]const u8{ "preproduction", "postproduction", "production" }) |ending| {
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text or node.rect.x >= sidebar_width) continue;
            const label = node.content.text.str;
            const last = std.mem.lastIndexOfScalar(u8, label, ' ') orelse continue;
            if (!std.mem.eql(u8, label[last + 1 ..], ending)) continue;
            try testing.expect(node.rect.x + node.rect.w <= sidebar_width + 0.5);
            break;
        } else return error.MissingDistinctEnding;
    }
}

test "adaptive title retains the platform alongside a shared issue number" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic","deviceId":"d","title":"Review these desktop release notes #846","archived":false},
        \\ {"id":"other","deviceId":"d","title":"Review these mobile release notes #846","archived":false},
        \\ {"id":"more","deviceId":"d","title":"Review these tablet release notes #846","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.t.settle(1);
    for ([_][]const u8{ "desktop", "mobile", "tablet" }) |platform| {
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text or node.rect.x >= sidebar_width) continue;
            const label = node.content.text.str;
            if (std.mem.indexOf(u8, label, platform) == null) continue;
            try testing.expect(std.mem.endsWith(u8, label, "#846"));
            try testing.expect(node.rect.x + node.rect.w <= sidebar_width + 0.5);
            break;
        } else return error.MissingIssuePlatform;
    }
}

test "sidebar navigation shows distinguishing suffixes and opens the focused session" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic","deviceId":"d","title":"Review release notes for macOS","archived":false},
        \\ {"id":"other","deviceId":"d","title":"Review release notes for Linux","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.t.settle(0.5);
    for ([_][]const u8{ "… macOS", "… Linux" }) |suffix| {
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (n.rect.x < sidebar_width and std.mem.endsWith(u8, tx.str, suffix)) break,
            else => {},
        } else return error.MissingTitleSuffix;
    }
    for (0..60) |_| {
        h.t.key(.tab);
        const hint = h.t.ctx.tooltip.shown orelse continue;
        if (std.mem.eql(u8, hint.text, "Review release notes for Linux")) break;
    } else return error.MissingFocusedTitle;
    h.t.key(.enter);
    try testing.expectEqualStrings("other", h.a.selected orelse return error.MissingSelection);
}

test "Cmd+B has an intermediate main viewport width rather than unmounting immediately" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try testing.expectApproxEqAbs(sidebar_width, h.origin(), 0.01);
    h.toggle();
    h.t.advance(0.08);
    try testing.expect(h.origin() > 0 and h.origin() < sidebar_width);
    try h.geometry();
    h.t.advance(0.3);
    try testing.expectApproxEqAbs(@as(f32, 0), h.origin(), 0.01);
    try h.geometry();
    const composer_id = h.a.view.composer_id;
    h.toggle();
    h.t.advance(0.08);
    try testing.expect(h.origin() > 0 and h.origin() < sidebar_width);
    try h.geometry();
    try testing.expectEqual(composer_id, h.a.view.composer_id);
    // Clipped-off sidebar rows cannot intercept chat-column input.
    // The row cuts its title with an ellipsis when it doesn't fit.
    const row = textStarting(&h.t, "Other") orelse return error.MissingSidebarRow;
    h.t.click(h.origin() + 16, row.y + row.h / 2);
    try testing.expectEqualStrings("synthetic", h.a.selected.?);
    h.t.advance(0.3);
    try testing.expectApproxEqAbs(sidebar_width, h.origin(), 0.01);
    try h.geometry();
}

test "Cmd+B moves on every display frame and eases into rest" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.toggle();
    var previous = h.origin();
    var first_delta: ?f32 = null;
    var last_delta: f32 = 0;
    var frames: usize = 0;
    while (previous > 0.01 and frames < 120) : (frames += 1) {
        h.t.frame();
        const now = h.origin();
        try testing.expect(now >= 0 and now <= previous + 0.01);
        const delta = previous - now;
        if (now > 0.01) try testing.expect(delta > 0.001);
        if (delta > 0) {
            if (first_delta == null) first_delta = delta;
            last_delta = delta;
        }
        previous = now;
    }
    try testing.expect(frames >= 8);
    try testing.expectApproxEqAbs(@as(f32, 0), previous, 0.01);
    try testing.expect(first_delta.? > last_delta);

    h.toggle();
    previous = 0;
    first_delta = null;
    last_delta = 0;
    frames = 0;
    while (previous < sidebar_width - 0.01 and frames < 120) : (frames += 1) {
        h.t.frame();
        const now = h.origin();
        try testing.expect(now >= previous - 0.01 and now <= sidebar_width + 0.01);
        const delta = now - previous;
        if (now < sidebar_width - 0.01) try testing.expect(delta > 0.001);
        if (delta > 0) {
            if (first_delta == null) first_delta = delta;
            last_delta = delta;
        }
        previous = now;
    }
    try testing.expect(frames >= 8);
    try testing.expectApproxEqAbs(sidebar_width, previous, 0.01);
    try testing.expect(first_delta.? > last_delta);
}

test "sidebar reversals sample the current width and settle without idle animation frames" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.view.sidebar_open = false;
    h.t.time = h.t.ctx.time;
    h.t.frame();
    h.t.time = h.t.ctx.time + 0.1;
    h.t.frame();
    // Exact Standard fast spatial spring's sample at t = 0.1s.
    const expected_100ms: f32 = sidebar_width * @as(f32, @floatCast(h.t.ctx.motion_scheme.spatial(.fast).matrix(0.1)[0]));
    try testing.expectApproxEqAbs(expected_100ms, h.origin(), 0.1);
    const closing = h.origin();
    // Retarget at the very same sample time; shortcut() itself advances
    // the Tester's clock across key-down/up frames.
    h.a.view.sidebar_open = true;
    h.t.time = h.t.ctx.time;
    h.t.frame();
    try testing.expectApproxEqAbs(closing, h.origin(), 0.01);
    h.t.advance(0.05);
    try testing.expect(h.origin() > closing and h.origin() < sidebar_width);
    const opening = h.origin();
    h.a.view.sidebar_open = false;
    h.t.time = h.t.ctx.time;
    h.t.frame();
    try testing.expectApproxEqAbs(opening, h.origin(), 0.01);
    h.t.advance(0.3);
    try testing.expectApproxEqAbs(@as(f32, 0), h.origin(), 0.01);
    h.t.ctx.focus = 0;
    h.t.settle(1);
    try testing.expect(!h.t.ctx.animating);
    h.t.advance(1);
    try testing.expect(!h.t.ctx.animating);
}

test "the strip lane rides the Cmd+B tween instead of jumping at the press" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const open_x = try h.stripTabXAt("open");
    // Fully closed: the lane rests clear of the titlebar controls.
    h.toggle();
    h.t.advance(0.3);
    try testing.expectApproxEqAbs(@as(f32, 0), h.origin(), 0.01);
    const closed_x = try h.stripTabXAt("closed");
    try testing.expect(closed_x < open_x);
    // Opening: the press frame samples the same resting lane (the history
    // clearance flips with the tween, not with `sidebar_open`), and every
    // later frame may move only as far as the seam it follows — 1 + the
    // 28-point clearance across the tween, with a point of layout rounding.
    h.toggle();
    var prev_x = closed_x;
    var prev_w = h.origin();
    var x = try h.stripTabXAt("opening press");
    try testing.expect(@abs(x - prev_x) <= @abs(h.origin() - prev_w) * 1.2 + 1);
    var guard: usize = 0;
    while (h.origin() < sidebar_width - 0.01 and guard < 600) : (guard += 1) {
        h.t.frame();
        const w = h.origin();
        x = try h.stripTabXAt("opening");
        try testing.expect(@abs(x - prev_x) <= @abs(w - prev_w) * 1.2 + 1);
        prev_x = x;
        prev_w = w;
    }
    try testing.expectApproxEqAbs(sidebar_width, h.origin(), 0.01);
    try testing.expectApproxEqAbs(open_x, try h.stripTabXAt("open settled"), 1);
    // Closing samples the same continuous lane, press frame included.
    h.toggle();
    x = try h.stripTabXAt("closing press");
    try testing.expect(@abs(x - prev_x) <= @abs(h.origin() - prev_w) * 1.2 + 1);
    prev_x = x;
    prev_w = h.origin();
    guard = 0;
    while (h.origin() > 0.01 and guard < 600) : (guard += 1) {
        h.t.frame();
        const w = h.origin();
        x = try h.stripTabXAt("closing");
        try testing.expect(@abs(x - prev_x) <= @abs(w - prev_w) * 1.2 + 1);
        prev_x = x;
        prev_w = w;
    }
    try testing.expectApproxEqAbs(@as(f32, 0), h.origin(), 0.01);
    try testing.expectApproxEqAbs(closed_x, try h.stripTabXAt("closed settled"), 1);
}

test "mouse and keyboard close search together and restore composer focus" {
    for ([_]bool{ false, true }) |mouse| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        @import("view_sidebar_search.zig").toggle(&h.a);
        h.t.settle(1);
        try testing.expect(h.a.view.search.field_focused);
        if (mouse) h.t.click(@import("window_chrome.zig").leading + 12, 21) else h.toggle();
        h.t.frame();
        try testing.expect(!h.a.view.sidebar_open);
        try testing.expect(!h.a.view.search.open);
        try testing.expect(!h.a.view.search.focus);
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
        h.t.advance(0.08);
        try testing.expect(h.origin() > 0 and h.origin() < sidebar_width);
    }
}

test "Cmd+B preserves file search focus while the sidebar search is open" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    @import("view_sidebar_search.zig").toggle(&h.a);
    h.t.settle(1);
    h.a.panels.files_open = true;
    h.t.settle(1);
    try h.t.clickText("Search files");
    const focused = h.t.ctx.focus;
    try testing.expect(focused != 0 and focused != h.a.view.composer_id);
    try testing.expect(!@import("view_sidebar_search.zig").hasFocus(&h.a));
    h.toggle();
    h.t.frame();
    try testing.expect(!h.a.view.search.open);
    try testing.expectEqual(focused, h.t.ctx.focus);
}

test "Rust byProject settings retain project disclosures filters pins and display choices" {
    const settings = @import("settings.zig");
    const menus = @import("view_sidebar_menus.zig");
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try testing.expect(h.a.settings.path == null);
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"alpha","deviceId":"d","path":"/synthetic/Alpha project"},
        \\ {"id":"beta","deviceId":"d","path":"/synthetic/Beta project"}]
    , .{});
    defer spaces.deinit();
    try h.a.spaces.replace(spaces.value);
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic","deviceId":"d","spaceId":"alpha","title":"Alpha session","archived":false},
        \\ {"id":"other","deviceId":"d","spaceId":"beta","title":"Beta session","archived":false},
        \\ {"id":"pin","deviceId":"d","spaceId":"alpha","title":"Pinned session","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    // This is the exact organization key/value serialized by Rust v0.2.173.
    h.a.settings.apply(
        \\{"sidebarOrganization":"byProject","sidebarGrouped":false,"sidebarCompact":true,"sidebarShowProjectIcon":false,"sidebarShowProjectLabel":false,"sidebarPinnedSessionIdsByProfile":{"local":["pin"]}}
    );
    h.t.settle(1);
    try testing.expectEqual(settings.Organization.by_project, h.a.settings.organization());
    try testing.expect(!h.sidebarHasText("Sessions"));
    try testing.expect(h.sidebarHasText("Alpha project") and h.sidebarHasText("Beta project"));
    try testing.expect(h.sidebarHasText("Alpha session") and h.sidebarHasText("Beta session"));
    const pin = h.t.findText("Pinned session") orelse return error.MissingPinnedSession;
    try testing.expect(pin.y < h.t.findText("Alpha project").?.y);
    try h.t.clickText("Alpha project");
    h.t.settle(1);
    try testing.expect(h.sidebarHasText("Alpha project (1)"));
    try testing.expect(!h.sidebarHasText("Alpha session"));
    try testing.expect(h.sidebarHasText("Pinned session") and h.sidebarHasText("Beta session"));
    h.a.setSpaceFilter("alpha");
    h.t.settle(1);
    try testing.expect(!h.sidebarHasText("Beta session"));
    try testing.expect(h.sidebarHasText("Alpha project (1)"));
    try h.t.clickText("Alpha project (1)");
    h.t.settle(1);
    try testing.expect(h.sidebarHasText("Alpha session") and h.sidebarHasText("Pinned session"));
    h.a.setSpaceFilter(null);
    menus.choose(&h.a, .project_icon);
    menus.choose(&h.a, .location);
    menus.choose(&h.a, .branch);
    h.t.settle(1);
    try testing.expectEqual(settings.Organization.by_project, h.a.settings.organization());
    try testing.expect(h.sidebarHasText("Beta session"));
    try testing.expect(h.a.settings.get(.sidebar_show_project_icon));
    try testing.expect(h.a.settings.get(.sidebar_show_project_label));
    try testing.expect(!h.a.settings.get(.sidebar_show_branch));
    // An explicit flat-list preference must never be treated as a migration.
    menus.choose(&h.a, .in_one_list);
    h.t.settle(1);
    try testing.expect(h.sidebarHasText("Sessions"));
    try testing.expectEqualStrings("inOneList", h.a.settings.text("sidebarOrganization").?);
    menus.choose(&h.a, .by_project);
    h.t.settle(1);
    try testing.expect(!h.sidebarHasText("Sessions"));
    try testing.expectEqualStrings("byProject", h.a.settings.text("sidebarOrganization").?);
    try testing.expect(h.sidebarHasText("Alpha session") and h.sidebarHasText("Beta session"));
    try testing.expectEqualStrings("pin", h.a.settings.pins.items[0]);
}

test "Settings keeps its full navigation and reduced motion snaps both directions" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.ctx.reduced_motion = true;
    h.toggle();
    try testing.expectApproxEqAbs(@as(f32, 0), h.origin(), 0.01);
    h.toggle();
    try testing.expectApproxEqAbs(sidebar_width, h.origin(), 0.01);
    h.toggle();
    _ = h.t.shortcut(.{ .key = ',', .cmd = true });
    try testing.expect(h.a.view.settings_open);
    try testing.expectApproxEqAbs(sidebar_width, h.origin(), 0.01);
    h.toggle();
    h.toggle();
    try testing.expectApproxEqAbs(sidebar_width, h.origin(), 0.01);
    h.t.ctx.focus = 0;
    h.t.frame();
    try testing.expect(!h.t.ctx.animating);
}

test "Cmd+B culls offscreen transcript entries during the sidebar tween" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(gpa, "{\"reset\":[");
    for (0..80) |i| {
        if (i > 0) try text.appendSlice(gpa, ",");
        try text.appendSlice(gpa, try std.fmt.allocPrint(gpa,
            \\{{"id":"u-{d}","role":"user","parts":[{{"id":"p","kind":"text","text":"Synthetic prompt {d}"}}]}},
            \\{{"id":"a-{d}","role":"assistant","status":"complete","parts":[{{"id":"p","kind":"text","text":"Synthetic reply {d} with a body line."}}]}}
        , .{ i, i, i, i }));
    }
    try text.appendSlice(gpa, "]}");
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, text.items, .{});
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);
    const settled_nodes = h.t.ctx.stats.nodes;
    h.toggle();
    h.t.advance(0.08);
    try testing.expect(h.a.view.sidebar_tween != null);
    const tween_nodes = h.t.ctx.stats.nodes;
    try testing.expect(tween_nodes * 2 < settled_nodes);
    try testing.expect(h.t.hasText("Synthetic reply 79 with a body line."));
    h.t.advance(0.3);
    try testing.expect(h.a.view.sidebar_tween == null);
    // The closed tree no longer includes the sidebar. Check all the replies
    // directly rather than counting unrelated chrome and answer dividers.
    var restored: usize = 0;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, "Synthetic reply ")) {
            restored += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 80), restored);
    h.toggle();
    h.t.advance(0.3);
    try testing.expect(h.t.ctx.stats.nodes >= settled_nodes - 1);
}

test "Cmd+B keeps user bubbles and headings inside narrow split panes without horizontal clipping" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();

    const messages = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[
        \\ {"id":"a1","role":"assistant","status":"complete","parts":[{"id":"p1","kind":"text","text":"## Testing"}]},
        \\ {"id":"u1","role":"user","parts":[{"id":"p2","kind":"text","text":"Check the build after I committed"}]}]}
    , .{});
    defer messages.deinit();
    try h.a.transcript.apply(messages.value);

    // Split horizontally and squeeze the left pane so opening the sidebar with
    // Cmd+B drops its width below 224pt (where the old 200pt column floor
    // overflowed both edges of the scroll container).
    _ = try h.a.tabs.split(.horizontal);
    h.a.panels.host_open = true;
    const layout = h.a.tabs.layout().?;
    layout.focus = 0;
    layout.shares.items[0] = 0.32;
    layout.shares.items[1] = 0.68;
    h.t.settle(1);

    const checkBounds = struct {
        fn check(harness: *Harness) !void {
            const pane_left = harness.a.view.chrome.x + 1;
            const pane_w = @import("view_transcript.zig").paneWidth(&harness.t.ctx, &harness.a);
            const pane_right = pane_left + pane_w;
            const k = @import("theme.zig").colors(harness.a.dark orelse false);
            var found_bubble = false;
            for (harness.t.ctx.nodes.items) |node| {
                if (std.meta.eql(node.style.background, k.user_bubble) and node.style.radius == 16) {
                    found_bubble = true;
                    try testing.expect(node.rect.x >= pane_left + 11.5);
                    try testing.expect(node.rect.x + node.rect.w <= pane_right - 11.5);
                }
            }
            try testing.expect(found_bubble);
            const heading = harness.t.findText("Testing") orelse return error.MissingHeading;
            try testing.expect(heading.x >= pane_left + 11.5);
            try testing.expect(heading.x + heading.w <= pane_right - 11.5);
        }
    }.check;

    try checkBounds(&h);
    // Toggle closed across tween frames.
    h.toggle();
    for (0..16) |_| {
        h.t.advance(0.016);
        try checkBounds(&h);
    }
    h.t.advance(0.2);
    try checkBounds(&h);
    // Toggle open across tween frames (where the pane narrows).
    h.toggle();
    for (0..16) |_| {
        h.t.advance(0.016);
        try checkBounds(&h);
    }
    h.t.advance(0.2);
    try checkBounds(&h);
}

fn findSlotContent(ctx: *ui.Context, slot_w: f32, win_h: f32) ?ui.Rect {
    for (ctx.nodes.items) |n| {
        if (@abs(n.rect.x) < 0.01 and @abs(n.rect.y) < 0.01 and @abs(n.rect.w - slot_w) < 0.5 and @abs(n.rect.h - win_h) < 0.5 and n.child_count > 0) {
            return ctx.node(n.first_child).rect;
        }
    }
    return null;
}

test "Cmd+B follows active motion physics scheme across Standard, Expressive, and Crisp" {
    const settings = @import("settings.zig");
    for ([_]bool{ false, true }) |fs| {
        var w_at_50ms: [3]f32 = undefined;
        var peaks: [3]f32 = undefined;
        const schemes = [_]settings.MotionScheme{ .expressive, .standard, .crisp };
        for (schemes, 0..) |scheme, si| {
            var h: Harness = undefined;
            try h.init();
            defer h.deinit();
            h.t.dt = 1.0 / 120.0;
            if (fs) h.a.setFullScreen(true);
            h.a.settings.setMotionScheme(scheme);
            h.a.view.sidebar_open = false;
            h.t.settle(1);
            try testing.expectApproxEqAbs(@as(f32, 0), h.origin(), 0.01);

            h.toggle();
            var peak: f32 = 0;
            var at_50ms: f32 = 0;
            var frames: usize = 0;
            while (h.a.view.sidebar_tween != null and frames < 240) : (frames += 1) {
                h.t.frame();
                const w = h.origin();
                if (frames == 5) at_50ms = w;
                peak = @max(peak, w);
                if (w > sidebar_width + 0.5) {
                    const content = findSlotContent(&h.t.ctx, w, h.t.size.h) orelse return error.MissingSidebarSlotContent;
                    try testing.expectApproxEqAbs(@as(f32, 0), content.x, 0.5);
                    try testing.expect(content.w >= w - 0.5);
                }
            }
            try testing.expect(h.a.view.sidebar_tween == null);
            try testing.expectApproxEqAbs(sidebar_width, h.origin(), 0.01);
            w_at_50ms[si] = at_50ms;
            peaks[si] = peak;

            // Clear focus before testing quiescence and closing.
            h.t.ctx.focus = 0;
            h.t.settle(1);
            try testing.expect(!h.t.ctx.animating);

            h.toggle();
            var saw_zero = false;
            var close_frames: usize = 0;
            while ((h.a.view.sidebar_tween != null or h.origin() > 0.01) and close_frames < 240) : (close_frames += 1) {
                h.t.frame();
                const w = h.origin();
                try testing.expect(w >= 0);
                if (w <= 0.01) saw_zero = true;
                if (saw_zero) try testing.expectApproxEqAbs(@as(f32, 0), w, 0.01);
            }
            try testing.expect(h.a.view.sidebar_tween == null);
            try testing.expectApproxEqAbs(@as(f32, 0), h.origin(), 0.01);
        }

        // Crisp leads Standard, which leads Expressive at 50ms.
        try testing.expect(w_at_50ms[2] > w_at_50ms[1]);
        try testing.expect(w_at_50ms[1] > w_at_50ms[0]);
        // Expressive visibly overshoots; Crisp never overshoots.
        try testing.expect(peaks[0] > sidebar_width + 2.5);
        try testing.expect(peaks[2] <= sidebar_width + 0.01);
    }

    // Reduce motion overrides Expressive scheme and snaps straight to rest.
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.settings.setMotionScheme(.expressive);
    h.a.settings.setText("reduceMotion", "on");
    h.t.settle(1);
    h.toggle();
    try testing.expect(h.a.view.sidebar_tween == null);
    try testing.expectApproxEqAbs(@as(f32, 0), h.origin(), 0.01);
    h.toggle();
    try testing.expect(h.a.view.sidebar_tween == null);
    try testing.expectApproxEqAbs(sidebar_width, h.origin(), 0.01);
}

test "Cmd+B mid-flight reversal preserves spring velocity instead of restarting from zero" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.dt = 1.0 / 120.0;
    h.a.settings.setMotionScheme(.expressive);
    h.t.settle(1);

    h.a.view.sidebar_open = false;
    h.t.time = h.t.ctx.time;
    h.t.frame();
    h.t.time = h.t.ctx.time + 0.08;
    h.t.frame();
    const before_reverse = h.origin();
    try testing.expect(before_reverse > 40 and before_reverse < sidebar_width - 40);

    // Reverse at the exact same sample instant: position holds (C0) and inward
    // velocity carries into the next frame (C1) before accelerating back out.
    h.a.view.sidebar_open = true;
    h.t.time = h.t.ctx.time;
    h.t.frame();
    try testing.expectApproxEqAbs(before_reverse, h.origin(), 0.01);

    h.t.frame();
    try testing.expect(h.origin() < before_reverse - 2.0);
    h.t.advance(1.0);
    try testing.expect(h.a.view.sidebar_tween == null);
    try testing.expectApproxEqAbs(sidebar_width, h.origin(), 0.01);
}

test "fullscreen left-edge peek follows active motion physics scheme" {
    const settings = @import("settings.zig");
    var exp_w_50ms: f32 = 0;
    var exp_peak: f32 = 0;
    var crisp_w_50ms: f32 = 0;
    var crisp_peak: f32 = 0;

    for ([_]settings.MotionScheme{ .expressive, .crisp }) |scheme| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.t.dt = 1.0 / 120.0;
        h.a.settings.setMotionScheme(scheme);
        h.a.setFullScreen(true);
        h.t.moveTo(700, 500);
        h.t.settle(1);

        h.t.moveTo(3, 400);
        var wait: usize = 0;
        while (!h.a.view.fs_left_peek and wait < 120) : (wait += 1) h.t.frame();
        try testing.expect(h.a.view.fs_left_peek);

        var w_50ms: f32 = 0;
        var peak: f32 = 0;
        var frames: usize = 0;
        while (h.a.view.fs_left_peek_tween != null and frames < 240) : (frames += 1) {
            h.t.frame();
            const pw = h.a.view.fs_left_peek_w;
            if (frames == 5) w_50ms = pw;
            peak = @max(peak, pw);
            if (pw > sidebar_width + 0.5) {
                const content = findSlotContent(&h.t.ctx, pw, h.t.size.h) orelse return error.MissingPeekPanelContent;
                try testing.expectApproxEqAbs(@as(f32, 0), content.x, 0.5);
                try testing.expect(content.w >= pw - 0.5);
            }
        }
        try testing.expect(h.a.view.fs_left_peek_tween == null);
        try testing.expectApproxEqAbs(sidebar_width, h.a.view.fs_left_peek_w, 0.01);
        if (scheme == .expressive) {
            exp_w_50ms = w_50ms;
            exp_peak = peak;
        } else {
            crisp_w_50ms = w_50ms;
            crisp_peak = peak;
        }
    }

    try testing.expect(crisp_w_50ms > exp_w_50ms);
    try testing.expect(exp_peak > sidebar_width + 2.5);
    try testing.expect(crisp_peak <= sidebar_width + 0.01);
}

test "SidebarTween.step preserves velocity across mid-flight reversal and stops cleanly at zero" {
    const SidebarTween = @import("app.zig").SidebarTween;
    for ([_]ui.motion.Scheme{ .standard, .expressive, .crisp }) |scheme| {
        const spring = scheme.spatial(.default);
        var slot: ?SidebarTween = null;
        var width: f32 = 224;
        var now: f64 = 10.0;

        // Close toward 0 for 0.08s: picks up negative inward velocity.
        try testing.expect(SidebarTween.step(&slot, &width, 0, now, false, spring));
        now += 0.08;
        try testing.expect(SidebarTween.step(&slot, &width, 0, now, false, spring));
        const pos_at_reverse = width;
        const expected_vel = slot.?.sample(spring, now).vel;
        try testing.expect(expected_vel < -500);

        // Retarget to 224 at the same instant: preserves exact position & velocity.
        try testing.expect(SidebarTween.step(&slot, &width, 224, now, false, spring));
        try testing.expectApproxEqAbs(pos_at_reverse, width, 0.001);
        try testing.expectApproxEqAbs(expected_vel, slot.?.velocity, 0.001);

        // One 120Hz step later, carried inward momentum continues moving inward.
        now += 1.0 / 120.0;
        try testing.expect(SidebarTween.step(&slot, &width, 224, now, false, spring));
        try testing.expect(width < pos_at_reverse);

        // Settles cleanly at 224.
        while (SidebarTween.step(&slot, &width, 224, now, false, spring)) {
            now += 1.0 / 120.0;
            if (now > 15.0) return error.NeverSettledOpen;
        }
        try testing.expect(slot == null);
        try testing.expectEqual(@as(f32, 224), width);

        // Closing stops cleanly at 0 without negative values or rebound.
        while (SidebarTween.step(&slot, &width, 0, now, false, spring)) {
            try testing.expect(width >= 0);
            now += 1.0 / 120.0;
            if (now > 20.0) return error.NeverSettledClose;
        }
        try testing.expect(slot == null);
        try testing.expectEqual(@as(f32, 0), width);
    }
}

test "Cmd+B brings the compact rail into reach within 120ms and accepts a reversal" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.dt = 1.0 / 120.0;
    h.toggle();
    for (0..14) |_| h.t.frame();
    const room = @import("view_sidebar.zig").railWidth(&h.a, h.t.size.w, h.t.size.h, h.origin(), 1);
    try testing.expect(room >= 44);
    try testing.expect(!h.a.view.sidebar_open);
    h.toggle();
    try testing.expect(h.a.view.sidebar_open);
    h.t.advance(0.35);
    try testing.expectApproxEqAbs(sidebar_width, h.origin(), 0.01);
}

test "Cmd+B keeps the Zen toolbar and caption continuous throughout the slide" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const strip = @import("view_tab_strip_render.zig");
    h.a.settings.setText("uiMode", "zen");
    h.t.dt = 1.0 / 120.0;
    h.t.settle(1);
    try testing.expect(strip.usesWindowedChatCaption(&h.a));
    for ([_]bool{ true, false }) |closing| {
        var prev_w = strip.utilityWidth(&h.a);
        var prev_x = h.origin();
        h.toggle();
        for (0..70) |_| {
            h.t.frame();
            const w = strip.utilityWidth(&h.a);
            try testing.expect(@abs(w - prev_w) <= @abs(h.origin() - prev_x) + 1);
            if (closing) try testing.expect(w >= prev_w) else try testing.expect(w <= prev_w);
            prev_w = w;
            prev_x = h.origin();
        }
    }
}

test "Cmd+B never borrows a second header row for only the middle of a split animation" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.settings.setText("uiMode", "zen");
    _ = try h.a.tabs.split(.horizontal);
    h.t.resize(760, 780);
    h.t.dt = 1.0 / 120.0;
    h.t.settle(1);
    for (0..2) |_| {
        var y = h.a.view.chrome.y;
        var changes: usize = 0;
        h.toggle();
        for (0..70) |_| {
            h.t.frame();
            if (h.a.view.chrome.y != y) changes += 1;
            y = h.a.view.chrome.y;
        }
        try testing.expect(changes <= 1);
    }
}

test "Cmd+B keeps both split headers inline at the peak of an Expressive slide" {
    const caption = @import("window_chrome.zig");
    caption.useMetricsOf(.macos);
    defer caption.useMetricsOf(@import("builtin").os.tag);
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.settings.setText("uiMode", "zen");
    h.a.settings.setMotionScheme(.expressive);
    h.a.settings.setNumber("sidebarWidth", 300);
    _ = try h.a.tabs.split(.horizontal);
    h.t.resize(852, 780);
    h.t.dt = 1.0 / 120.0;
    h.t.settle(1);
    try testing.expectEqual(chrome.header_height, h.a.view.chrome.y);
    h.toggle();
    h.t.settle(1);
    try testing.expectEqual(chrome.header_height, h.a.view.chrome.y);
    h.toggle();
    var peak: f32 = 0;
    for (0..70) |_| {
        h.t.frame();
        peak = @max(peak, h.origin());
        try testing.expectEqual(chrome.header_height, h.a.view.chrome.y);
    }
    try testing.expect(peak > 302.5);
}

test "Cmd+B can open search from the rail while the sidebar is still closing" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.dt = 1.0 / 120.0;
    h.toggle();
    for (0..14) |_| h.t.frame();
    try testing.expect(h.a.view.sidebar_tween != null);
    h.t.click(26, 106);
    try testing.expect(h.a.view.search.open);
    try testing.expect(h.a.view.sidebar_open);
    h.t.typeText("orchard");
    try testing.expectEqualStrings("orchard", h.a.view.search.query.text());
}

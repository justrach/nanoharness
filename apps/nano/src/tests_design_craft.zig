//! Design craft regression suite covering #295 sub-issues with synthetic state only.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const mg = @import("menu_geometry.zig");
const menus = @import("view_sidebar_menus.zig");
const testing = std.testing;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, dark: bool) !void {
        theme.registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = dark;
        h.a.account.scope = .local;
        const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"sp-alpha","deviceId":"dev-1","path":"/work/alpha","gitDetected":true,"name":"alpha"},
            \\ {"id":"sp-beta","deviceId":"dev-1","path":"/work/beta","gitDetected":false,"name":"beta"}]
        , .{});
        defer spaces.deinit();
        try h.a.spaces.replace(spaces.value);
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"c-1","deviceId":"dev-1","title":"Refine cache strategy","spaceId":"sp-alpha","archived":false,"createdAt":"2026-10-05T00:00:00Z"},
            \\ {"id":"c-2","deviceId":"dev-1","title":"Inspect build pipeline","spaceId":"sp-beta","archived":false,"createdAt":"2026-10-04T00:00:00Z"}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{
            .width = 1200,
            .height = 780,
            .dark = dark,
            .theme = theme.ui(dark),
        });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }
};

test "design craft: safe triangle holds diagonal right and left paths until grace expires" {
    const anchor_r: ui.Point = .{ .x = 120, .y = 100 };
    const sub_r: ui.Rect = .{ .x = 260, .y = 90, .w = 220, .h = 160 };

    // Diagonal path moving across the sibling row below `anchor_r` toward `sub_r`.
    try testing.expect(mg.pointInSafeTriangle(.{ .x = 190, .y = 128 }, anchor_r, sub_r, .right, 4));
    try testing.expect(mg.shouldHoldSubmenu(.{ .x = 190, .y = 128 }, anchor_r, sub_r, .right, 10.10, 10.00, 0.25));

    // Straight vertical drop onto a sibling row stays outside the triangle.
    try testing.expect(!mg.pointInSafeTriangle(.{ .x = 115, .y = 132 }, anchor_r, sub_r, .right, 4));
    try testing.expect(!mg.shouldHoldSubmenu(.{ .x = 115, .y = 132 }, anchor_r, sub_r, .right, 10.05, 10.00, 0.25));

    // Grace period expiry releases the triangle hold outside the submenu, while inside stays held.
    try testing.expect(!mg.shouldHoldSubmenu(.{ .x = 190, .y = 128 }, anchor_r, sub_r, .right, 10.30, 10.00, 0.25));
    try testing.expect(mg.shouldHoldSubmenu(.{ .x = 300, .y = 150 }, anchor_r, sub_r, .right, 10.90, 10.00, 0.25));

    // Mirrored left-side submenu.
    const anchor_l: ui.Point = .{ .x = 500, .y = 100 };
    const sub_l: ui.Rect = .{ .x = 220, .y = 90, .w = 220, .h = 160 };
    try testing.expect(mg.pointInSafeTriangle(.{ .x = 460, .y = 130 }, anchor_l, sub_l, .left, 4));
    try testing.expect(!mg.pointInSafeTriangle(.{ .x = 505, .y = 130 }, anchor_l, sub_l, .left, 4));
}

test "design craft: sidebar view submenu survives diagonal pointer motion toward submenu" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    h.a.settings.applyUiMode(.developer);
    h.t.settle(0.3);

    menus.openView(&h.a);
    h.t.settle(0.2);

    const org = h.t.findText("Organize") orelse return error.MissingOrganize;
    const sort_lbl = h.t.findText("Sort") orelse return error.MissingSort;

    // Hover Organize near its middle-left to open its submenu cleanly.
    const start_x = org.x + 20;
    const start_y = org.y + org.h / 2;
    h.t.moveTo(start_x, start_y);
    h.t.frame();
    h.t.frame();
    try testing.expectEqual(@as(?usize, 0), h.a.view.menus.open);
    try testing.expect(h.t.hasText("By project"));

    // Move diagonally down-right across the Sort row toward the Organize submenu.
    const sub_title = h.t.findText("By project") orelse return error.MissingSubmenuItem;
    const mid_x = (start_x + sub_title.x) * 0.52;
    const mid_y = sort_lbl.y + sort_lbl.h / 2;
    h.t.moveTo(mid_x, mid_y);
    h.t.advance(0.05);
    h.t.frame();

    // Submenu 0 ("By project") must still be open inside the safe triangle + grace window.
    try testing.expectEqual(@as(?usize, 0), h.a.view.menus.open);
    try testing.expect(h.t.hasText("By project"));

    // Past the 0.25s grace period while paused on Sort, Sort takes over.
    h.t.advance(0.30);
    h.t.frame();
    try testing.expectEqual(@as(?usize, 1), h.a.view.menus.open);
}

test "design craft: command palette fuzzy scoring ranks core and contextual commands accurately" {
    const pal = @import("palette.zig");

    // Empty query preserves exact 5 core items (non-fullscreen).
    try testing.expectEqual(@as(usize, 5), pal.actionsForFullContext("", .{ .dark = true, .has_selected_chat = true, .chat_running = true }).len);

    // Abbreviations match word starts and rank primary commands first.
    const nc = pal.actionsForFullContext("nc", .{ .dark = true });
    try testing.expect(nc.len >= 1);
    try testing.expect(nc.slice()[0].eql(.new_chat));

    const sm = pal.actionsForFullContext("sm", .{ .dark = true });
    try testing.expect(sm.len >= 1);
    try testing.expect(sm.slice()[0].eql(.open_model_picker));

    const od = pal.actionsForFullContext("od", .{ .dark = true, .has_workspace = true });
    try testing.expect(od.len >= 1);
    try testing.expect(od.slice()[0].eql(.open_diffs));

    // Single-character query stays strict substring so "a" never false-matches Switch theme/Open settings.
    try testing.expect(!pal.matchesQuery("a", "Open settings"));
    try testing.expect(!pal.matchesQuery("a", "Switch theme"));

    // Theme & system keep expected top rankings over secondary presets.
    try testing.expect(pal.actionsFor("theme", true).slice()[0].eql(.{ .theme = .toggle }));
    try testing.expect(pal.actionsFor("system", true).slice()[0].eql(.{ .theme = .system }));

    // Contextual gating: Stop running session only appears when chat_running == true; chat actions need selected chat.
    const idle_stop = pal.actionsForFullContext("stop", .{ .dark = true, .has_selected_chat = true, .chat_running = false });
    for (idle_stop.slice()) |e| try testing.expect(!e.eql(.stop_run));

    const active_stop = pal.actionsForFullContext("stop", .{ .dark = true, .has_selected_chat = true, .chat_running = true });
    try testing.expect(active_stop.len >= 1 and active_stop.slice()[0].eql(.stop_run));

    const no_chat_arch = pal.actionsForFullContext("archive", .{ .dark = true, .has_selected_chat = false });
    for (no_chat_arch.slice()) |e| try testing.expect(!e.eql(.archive_chat));

    const with_chat_arch = pal.actionsForFullContext("archive", .{ .dark = true, .has_selected_chat = true });
    try testing.expect(with_chat_arch.len >= 1 and with_chat_arch.slice()[0].eql(.archive_chat));

    // Fuzzy highlight spans cover word starts ("S" and "m" in "Switch model").
    const ranges = try pal.matchRanges(testing.allocator, "Switch model", "sm");
    defer testing.allocator.free(ranges);
    try testing.expectEqual(@as(usize, 2), ranges.len);
    try testing.expectEqualStrings("S", "Switch model"[ranges[0].start..ranges[0].end]);
    try testing.expectEqualStrings("m", "Switch model"[ranges[1].start..ranges[1].end]);
}

test "design craft: command palette executes contextual Switch model and Open diffs actions" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    h.a.openChat("c-1", null);
    h.t.settle(0.2);

    const view_palette = @import("view_palette.zig");
    view_palette.toggle(&h.a, .preserve_tabs);
    h.t.settle(0.1);
    try testing.expect(h.a.view.palette.open);

    h.a.view.palette.query.set("sm");
    h.t.frame();
    try testing.expect(h.t.hasText("Switch model"));
    try h.t.clickText("Switch model");
    h.t.frame();
    try testing.expect(!h.a.view.palette.open);
    try testing.expect(h.a.picker == .model);

    // Close picker and open diffs via fuzzy "od".
    h.a.picker = .none;
    view_palette.toggle(&h.a, .preserve_tabs);
    h.t.frame();
    h.a.view.palette.query.set("od");
    h.t.frame();
    try testing.expect(h.t.hasText("Open diffs"));
    try h.t.clickText("Open diffs");
    h.t.frame();
    try testing.expect(h.a.panels.host_open);
    try testing.expect(h.a.panels.activeTab() != null and h.a.panels.activeTab().?.kind == .diffs);
}

fn colorApproxEql(a_c: ui.Color, b_c: ui.Color) bool {
    return @abs(a_c.r - b_c.r) < 0.02 and
        @abs(a_c.g - b_c.g) < 0.02 and
        @abs(a_c.b - b_c.b) < 0.02 and
        @abs(a_c.a - b_c.a) < 0.02;
}

test "design craft: chat menu, header popovers, and strip menus support keyboard nav and single highlight" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    // 1. Chat context menu keyboard navigation + Copy submenu entry/exit + Escape.
    const cm = @import("view_chat_menu.zig");
    cm.open(&h.a, "c-1", .{ .x = 120, .y = 140 });
    h.t.settle(0.1);
    try testing.expect(h.a.view.chat_menu.open);
    try testing.expect(h.a.view.chat_menu.page == .root);
    try testing.expectEqual(@as(usize, 0), h.a.view.chat_menu_cursor);

    for (0..3) |_| {
        _ = h.t.shortcut(.{ .key = ui.Shortcut.down });
        h.t.frame();
    }
    try testing.expectEqual(@as(usize, 3), h.a.view.chat_menu_cursor);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.right });
    h.t.frame();
    try testing.expect(h.a.view.chat_menu.page == .copy);
    try testing.expect(h.t.hasText("CodeGraff conversation link"));

    _ = h.t.shortcut(.{ .key = ui.Shortcut.left });
    h.t.frame();
    try testing.expect(h.a.view.chat_menu.page == .root);
    try testing.expectEqual(@as(usize, 3), h.a.view.chat_menu_cursor);

    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.t.frame();
    try testing.expect(!h.a.view.chat_menu.open);

    // 2. Account popover keyboard cursor + Escape dismissal.
    h.a.view.account_menu = true;
    h.a.view.account_anchor = .{ .x = 16, .y = 700, .w = 32, .h = 32 };
    h.t.settle(0.1);
    try testing.expectEqual(@as(usize, 0), h.a.view.header_menu_cursor);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.down });
    h.t.frame();
    try testing.expectEqual(@as(usize, 1), h.a.view.header_menu_cursor);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.t.frame();
    try testing.expect(!h.a.view.account_menu);

    // 3. Strip non-folder menu enforces a single active selected highlight when hovering row 1 while cursor was 0.
    const strip = @import("view_tab_strip.zig");
    strip.open(&h.a, .panel, .{ .chat = 0 }, .{ .x = 800, .y = 10, .w = 40, .h = 28 });
    h.t.settle(0.1);
    try testing.expectEqual(@as(usize, 0), h.a.view.strip.cursor);
    const split_row = h.t.findText("Split right") orelse return error.MissingSplitRight;
    h.t.moveTo(split_row.x + split_row.w / 2, split_row.y + split_row.h / 2);
    h.t.frame();
    try testing.expectEqual(@as(usize, 1), h.a.view.strip.cursor);

    const k = theme.colors(true);
    var lit_rows: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        if (node.rect.h == 32) {
            if (node.style.background) |bg| if (colorApproxEql(bg, k.selected)) {
                lit_rows += 1;
            };
        }
    }
    try testing.expectEqual(@as(usize, 1), lit_rows);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.t.frame();
}

test "design craft: OKLCH perceptual color helpers and WCAG onColor contrast" {
    const mc = @import("model_color.zig");

    // Round-trip accuracy across primary and Codegraff amber tones.
    const samples = [_][3]f32{
        .{ 0.91, 0.64, 0.24 },
        .{ 0.23, 0.51, 0.96 },
        .{ 0.36, 0.72, 0.44 },
        .{ 0.82, 0.40, 0.31 },
    };
    for (samples) |rgb| {
        const ok = mc.srgbToOklch(rgb[0], rgb[1], rgb[2]);
        const back = mc.oklchToSrgb(ok);
        try testing.expectApproxEqAbs(rgb[0], back.r, 0.015);
        try testing.expectApproxEqAbs(rgb[1], back.g, 0.015);
        try testing.expectApproxEqAbs(rgb[2], back.b, 0.015);

        const brighter = mc.adjustLightnessOklch(rgb[0], rgb[1], rgb[2], 0.06);
        const ok_b = mc.srgbToOklch(brighter.r, brighter.g, brighter.b);
        try testing.expect(ok_b.l >= ok.l);
        // Hue stays within 5 degrees under lightness shift.
        const dh = @min(@abs(ok_b.h - ok.h), 360.0 - @abs(ok_b.h - ok.h));
        try testing.expect(dh < 5.0);
    }

    // onColor guarantees >= 4.5:1 WCAG contrast on semantic fills in both themes.
    for ([_]bool{ false, true }) |dark| {
        const k = theme.builtin(dark);
        for ([_]ui.Color{ k.accent, k.danger, k.warning, k.success }) |fill| {
            const fg = k.onColor(fill);
            try testing.expect(theme.contrast(fg, fill) >= 4.5);
        }
        const t = theme.ui(dark);
        try testing.expect(t.accent_hover.r != t.accent.r or t.accent_hover.g != t.accent.g or t.accent_hover.b != t.accent.b);
    }
}

test "design craft: Developer user-menu and animated toggleSwitch expose >= 32pt hit boxes" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();

    // Developer user-menu hit box is >= 32x32, while whitespace at (76, 758) stays non-triggering.
    h.a.settings.applyUiMode(.developer);
    h.t.settle(0.3);
    const anchor = h.a.view.account_anchor orelse return error.MissingAccountAnchor;
    try testing.expect(anchor.w >= 32 and anchor.h >= 32);
    h.t.click(76, 758);
    try testing.expect(!h.a.view.account_menu);

    // Settings › Files toggle switches now use >= 32x32 accessible hit targets and reduced-motion snaps immediately.
    h.a.view.settings_open = true;
    h.a.settings.section = .files;
    h.t.ctx.reduced_motion = true;
    h.t.settle(0.2);
    var big_toggles: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        if (node.rect.w >= 40 and node.rect.h >= 40 and node.rect.x > 600) {
            big_toggles += 1;
        }
    }
    try testing.expect(big_toggles >= 1);
}

test "design craft: optimistic archive/rename/delete apply on frame 0 with rollback and Undo toast" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    // 1. Archive hides row immediately on frame 0 and renders non-blocking Undo toast; Undo restores it.
    h.a.settings.set(.sidebar_show_archived, false);
    h.t.frame();
    try testing.expect(h.t.containsText("Refine cache"));
    h.a.setArchived("c-1", true);
    h.t.frame();
    try testing.expect(h.a.findChat("c-1").?.archived);
    try testing.expect(!h.t.containsText("Refine cache"));
    try testing.expect(h.t.hasText("Session archived"));
    try testing.expect(h.t.hasText("Undo"));

    try h.t.clickText("Undo");
    h.t.frame();
    try testing.expect(!h.a.findChat("c-1").?.archived);
    try testing.expect(h.t.containsText("Refine cache"));
    try testing.expect(!h.t.hasText("Session archived"));

    // 2. Scene engine rejection rolls back archive, rename, and delete cleanly with zero leaks.
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"Mutate": {"$seq": [{"$err": "rejected"}, {"ok": true}, {"$err": "rejected"}, {"$err": "rejected"}]}}
    , .{});

    const opt = @import("app_optimistic.zig");

    // Archive rejected -> restored after pump + stale WatchChats snapshot keeps optimistic state before reply.
    h.a.setArchived("c-1", true);
    try testing.expect(h.a.findChat("c-1").?.archived);
    const stale = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"c-1","deviceId":"dev-1","title":"Refine cache strategy","spaceId":"sp-alpha","archived":false,"createdAt":"2026-10-05T00:00:00Z"},
        \\ {"id":"c-2","deviceId":"dev-1","title":"Inspect build pipeline","spaceId":"sp-beta","archived":false,"createdAt":"2026-10-04T00:00:00Z"}]
    , .{});
    defer stale.deinit();
    try h.a.chats.replace(stale.value);
    opt.reconcileChats(&h.a);
    try testing.expect(h.a.findChat("c-1").?.archived);

    _ = h.a.engine.pump();
    try testing.expect(!h.a.findChat("c-1").?.archived);
    try testing.expect(h.a.optimistic.undo == null);

    // Rename succeeds cleanly.
    opt.renameChat(&h.a, "c-1", "Renamed chat");
    h.t.frame();
    try testing.expect(h.t.hasText("Renamed chat"));
    _ = h.a.engine.pump();
    try testing.expectEqualStrings("Renamed chat", h.a.findChat("c-1").?.title.?);

    // Rename rejected -> rolled back.
    opt.renameChat(&h.a, "c-1", "Rejected name");
    try testing.expectEqualStrings("Rejected name", h.a.findChat("c-1").?.title.?);
    _ = h.a.engine.pump();
    try testing.expectEqualStrings("Renamed chat", h.a.findChat("c-1").?.title.?);

    // Delete removes immediately before pump, then frame/pump rejection restores at original index 0.
    opt.deleteChat(&h.a, "c-1");
    try testing.expect(h.a.findChat("c-1") == null);
    try testing.expectEqual(@as(usize, 1), h.a.chats.items.len);
    h.t.frame();
    try testing.expectEqual(@as(usize, 2), h.a.chats.items.len);
    try testing.expectEqualStrings("c-1", h.a.chats.items[0].id);
    try testing.expectEqualStrings("Renamed chat", h.a.chats.items[0].title.?);
    try testing.expect(h.t.hasText("Renamed chat"));
}

test "perceived speed: the archive Undo toast shows with the sidebar closed and in fullscreen" {
    for ([_]bool{ false, true }) |fullscreen| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        h.a.view.sidebar_open = false;
        if (fullscreen) h.a.setFullScreen(true);
        // Away from the fullscreen edges, which would slide the sidebar in.
        h.t.moveTo(600, 400);
        h.t.settle(0.5);
        try testing.expect(!h.t.containsText("Refine cache"));
        // What the command palette's Archive does.
        h.a.setArchived("c-1", true);
        h.t.frame();
        try testing.expect(h.a.findChat("c-1").?.archived);
        try testing.expect(h.t.hasText("Session archived"));
        try h.t.clickText("Undo");
        h.t.frame();
        try testing.expect(!h.a.findChat("c-1").?.archived);
        try testing.expect(!h.t.hasText("Session archived"));
    }
}

fn countText(t: *ui.Tester, text: []const u8) usize {
    var n: usize = 0;
    for (t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, text)) {
            n += 1;
        },
        else => {},
    };
    return n;
}

test "perceived speed: a queued prompt's removal and an archive share one window Undo toast" {
    const queue = @import("queue.zig");
    for ([_]bool{ false, true }) |fullscreen| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        h.a.openChat("c-1", null);
        h.a.caps.queue = true;
        h.a.caps.actions = true;
        const rows = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"items":[{"id":"q-1","text":"Add retry jitter benchmark"},{"id":"q-2","text":"Update timeout docs"}]}
        , .{});
        defer rows.deinit();
        try h.a.queue.replace(queue.items(rows.value));
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"RemoveQueuedMessage":{"removed":true},"QueueMessage":{"id":"q-3"},"Mutate":{"ok":true}}
        , .{});
        h.a.view.sidebar_open = false;
        if (fullscreen) h.a.setFullScreen(true);
        h.t.moveTo(600, 400);
        h.t.settle(0.5);
        // The removal's Undo is the window's toast, with the sidebar closed
        // and in fullscreen.
        h.a.queueRemove("q-1");
        h.t.frame();
        try testing.expect(h.t.hasText("Queued prompt removed"));
        try testing.expectEqual(@as(usize, 1), countText(&h.t, "Undo"));
        // An archive now replaces it: one toast, never two stacked.
        h.a.setArchived("c-2", true);
        h.t.frame();
        try testing.expect(h.t.hasText("Session archived"));
        try testing.expect(!h.t.hasText("Queued prompt removed"));
        try testing.expectEqual(@as(usize, 1), countText(&h.t, "Undo"));
        try h.t.clickText("Undo");
        h.t.frame();
        try testing.expect(!h.a.findChat("c-2").?.archived);
        try testing.expectEqual(@as(usize, 0), countText(&h.t, "Undo"));
        // And the other way round; its Undo puts the prompt back.
        h.a.queueRemove("q-2");
        h.t.frame();
        try testing.expect(h.t.hasText("Queued prompt removed"));
        try h.t.clickText("Undo");
        h.t.frame();
        try testing.expect(!h.t.hasText("Queued prompt removed"));
        var requeued: usize = 0;
        for (h.a.engine.sent.items) |req| {
            if (std.mem.indexOf(u8, req, "\"method\":\"QueueMessage\"") != null and
                std.mem.indexOf(u8, req, "Update timeout docs") != null) requeued += 1;
        }
        try testing.expectEqual(@as(usize, 1), requeued);
    }
}

test "perceived speed: archiving from the palette says so once, in the Undo toast" {
    const S = ui.Shortcut;
    for ([_]bool{ false, true }) |fullscreen| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        h.a.openChat("c-1", null);
        h.a.view.sidebar_open = false;
        if (fullscreen) h.a.setFullScreen(true);
        h.t.moveTo(600, 400);
        h.t.settle(0.5);
        @import("view_palette.zig").toggle(&h.a, .preserve_tabs);
        h.t.settle(0.3);
        h.t.typeText("Inspect build");
        h.t.settle(0.3);
        _ = h.t.shortcut(S.native(.{ .cmd = true, .key = S.backspace }));
        h.t.settle(0.3);
        try testing.expect(h.a.findChat("c-2").?.archived);
        // The toast, not the toast and a composer notice repeating it.
        try testing.expectEqual(@as(usize, 1), countText(&h.t, "Session archived"));
        try testing.expectEqual(@as(usize, 1), countText(&h.t, "Undo"));
    }
}

test "design craft: diff review tracks hunk signatures, comments, shortcuts, and culls offscreen files" {
    const panels = @import("app_panels.zig");
    const diff_mod = @import("diff.zig");

    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    // Build a synthetic multi-file diff (40 files x 30 lines each = 1,200+ lines).
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    const ar = arena.allocator();
    var files = try ar.alloc(diff_mod.File, 40);
    for (0..40) |fi| {
        const path = try std.fmt.allocPrint(ar, "src/module_{d:0>2}.zig", .{fi});
        var lines = try ar.alloc(diff_mod.Line, 30);
        for (0..30) |li| {
            lines[li] = .{
                .kind = if (li % 3 == 0) .add else .context,
                .text = try std.fmt.allocPrint(ar, "line_{d:0>2}_{d:0>2} = {d};", .{ fi, li, li }),
                .old = @intCast(li + 1),
                .new = @intCast(li + 1),
            };
        }
        var hunks = try ar.alloc(diff_mod.Hunk, 1);
        hunks[0] = .{ .header = "@@ -1,30 +1,30 @@", .lines = lines };
        files[fi] = .{
            .path = path,
            .additions = 10,
            .deletions = 0,
            .hunks = hunks,
        };
    }

    h.a.openChat("c-1", null);
    h.a.panels.diff = .{ .arena = arena, .files = files, .additions = 400, .deletions = 0 };
    panels.addDiffsTab(&h.a);
    h.t.settle(0.2);

    // 1. Offscreen diff culling: file 0 lines draw while file 35 lines are culled; total nodes stay bounded.
    try testing.expect(h.t.hasText("src/module_00.zig"));
    try testing.expect(h.t.hasText("line_00_00 = 0;"));
    try testing.expect(!h.t.hasText("line_35_00 = 0;"));
    // Unculled 40 files x 30 lines would allocate >13,000 UI nodes; culling keeps it bounded.
    try testing.expect(h.t.ctx.nodes.items.len < 1500);

    // 2. Summary review counter, toggleReviewed signature invalidation, nextUnreviewedFile, and Comment.
    try testing.expect(h.t.hasText("0/40 reviewed"));
    try testing.expect(h.t.hasText("Next unreviewed"));
    try testing.expectEqual(@as(?usize, 1), panels.nextUnreviewedFile(&h.a.panels, files));

    try h.t.clickText("Mark reviewed");
    h.t.frame();
    try testing.expect(panels.isReviewed(&h.a.panels, files[0]));
    try testing.expect(h.t.hasText("1/40 reviewed"));

    // Mutating a hunk invalidates the cached signature automatically.
    var edited = files[0];
    var hunks_copy = [_]diff_mod.Hunk{.{ .header = "@@ -1,30 +1,31 @@", .lines = edited.hunks[0].lines }};
    edited.hunks = &hunks_copy;
    try testing.expect(!panels.isReviewed(&h.a.panels, edited));

    // Comment pill inserts structured file prefix into composer and focuses it.
    try h.t.clickText("Comment");
    h.t.frame();
    try testing.expectEqualStrings("Regarding `src/module_00.zig`: ", h.a.composer.text());
    try testing.expect(h.t.ctx.focus != 0);

    // Shortcut 'r' is ignored while composer has focus; unfocused ']' steps file and 'r' reviews it.
    _ = h.t.shortcut(.{ .key = 'r' });
    h.t.frame();
    try testing.expect(!panels.isReviewed(&h.a.panels, files[1]));

    // The comment has started a message, so letters go on with it until it
    // is sent or cleared.
    h.t.ctx.focus = 0;
    _ = h.t.shortcut(.{ .key = ']' });
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), h.a.panels.selected_diff_file);
    h.a.composer.set("");

    h.t.ctx.focus = 0;
    _ = h.t.shortcut(.{ .key = ']' });
    h.t.frame();
    try testing.expectEqual(@as(usize, 1), h.a.panels.selected_diff_file);
    _ = h.t.shortcut(.{ .key = 'r' });
    h.t.frame();
    try testing.expect(panels.isReviewed(&h.a.panels, files[1]));
    try testing.expect(h.t.hasText("2/40 reviewed"));
}

test "design craft: unified activity pills and Zen view-menu subtraction" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    // 1. Developer filter bar uses unified "1d", "7d", "All" vocabulary matching the view menu.
    h.a.settings.applyUiMode(.developer);
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("1d"));
    try testing.expect(h.t.hasText("7d"));
    try testing.expect(h.t.hasText("All"));
    try testing.expect(!h.t.hasText("24h"));
    try testing.expect(!h.t.hasText("Wk"));
    try testing.expect(!h.t.hasText("Any"));

    // 2. Developer view menu exposes Compact + extra display rows when uncompacted.
    h.a.settings.set(.sidebar_compact, false);
    menus.openView(&h.a);
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("Compact"));
    try testing.expect(h.t.hasText("Agent icon"));
    try testing.expect(h.t.hasText("Archived"));
    inline for (.{
        .{ "Agent icon", .sidebar_show_harness },
        .{ "Project icon", .sidebar_show_project_icon },
        .{ "Last updated", .sidebar_show_updated },
    }) |field| {
        const was_on = h.a.settings.get(field[1]);
        try h.t.clickText(field[0]);
        h.t.settle(0.3);
        try testing.expectEqual(!was_on, h.a.settings.get(field[1]));
    }
    menus.close(&h.a);

    // 3. Zen view menu subtracts Compact and non-functional Developer row toggles while keeping Archived.
    h.a.settings.applyUiMode(.zen);
    menus.openView(&h.a);
    h.t.settle(0.1);
    try testing.expect(!h.t.hasText("Compact"));
    try testing.expect(!h.t.hasText("Agent icon"));
    try testing.expect(h.t.hasText("Archived"));
}

fn findA11yItem(c: *ui.Context, label: []const u8) ?ui.A11yItem {
    for (c.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, label)) return item;
    }
    return null;
}

const MenuSurfaceProbe = struct {
    selected: bool = true,

    fn view(s: *MenuSurfaceProbe, c: *ui.Context) void {
        const menu_surface = @import("menu_surface.zig");
        const k = theme.colors(false);
        const card = menu_surface.panel(c, k, .{ .x = 20, .y = 20, .w = 200, .layer = 5 });
        defer card.end();
        {
            ui.key(c, "probe-row-selected");
            var row = menu_surface.beginRow(c, k, .{ .selected = s.selected, .height = 32 });
            defer row.end();
            ui.text(c, "Selected row", .{ .size = 13, .color = k.text });
        }
        menu_surface.separator(c, k, 200);
        {
            ui.key(c, "probe-row-second");
            var row = menu_surface.beginRow(c, k, .{ .selected = false, .height = 32 });
            defer row.end();
            ui.text(c, "Second row", .{ .size = 13, .color = k.text });
        }
    }
};

test "design craft: nested radius math and menu_surface single-highlight invariant" {
    const kit = @import("view_kit.zig");
    const menu_surface = @import("menu_surface.zig");

    try testing.expectEqual(@as(f32, 6), kit.nestedRadius(10, 4));
    try testing.expectEqual(@as(f32, 8), kit.nestedRadius(12, 4));
    try testing.expectEqual(@as(f32, 2), kit.nestedRadius(3, 4));

    try testing.expectEqual(@as(f32, 10), menu_surface.outer_radius);
    try testing.expectEqual(@as(f32, 4), menu_surface.padding);
    try testing.expectEqual(@as(f32, 6), menu_surface.inner_radius);

    var probe: MenuSurfaceProbe = .{};
    var tester: ui.Tester = undefined;
    try tester.init(testing.allocator, .init(&probe, MenuSurfaceProbe.view), .{ .width = 320, .height = 200 });
    defer tester.deinit();
    tester.settle(0.1);

    const k = theme.colors(false);
    const second = tester.findText("Second row") orelse return error.MissingSecondRow;
    tester.moveTo(second.x + second.w / 2, second.y + second.h / 2);
    tester.frame();

    var card_radius: ?f32 = null;
    var row_radii: usize = 0;
    var selected_rows: usize = 0;
    for (tester.ctx.nodes.items) |node| {
        if (node.rect.w == 200 and node.style.radius == menu_surface.outer_radius) {
            card_radius = node.style.radius;
        }
        if (node.rect.h == 32 and node.style.radius == menu_surface.inner_radius) {
            row_radii += 1;
            if (node.style.background) |bg| if (colorApproxEql(bg, k.selected)) {
                selected_rows += 1;
            };
        }
    }
    try testing.expectEqual(@as(?f32, menu_surface.outer_radius), card_radius);
    try testing.expectEqual(@as(usize, 2), row_radii);
    try testing.expectEqual(@as(usize, 1), selected_rows);
}

test "design craft: zen sidebar controls meet 32px hit targets and activate via keyboard" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    h.a.settings.applyUiMode(.zen);
    const workspace = @import("workspace.zig");
    const ar = h.a.chats.arena.allocator();
    const list = try ar.alloc(workspace.Chat, h.a.chats.items.len + 1);
    @memcpy(list[0..h.a.chats.items.len], h.a.chats.items);
    list[h.a.chats.items.len] = .{
        .id = "c-arch",
        .title = "Archived session",
        .space_id = null,
        .archived = true,
        .created_ms = 500,
        .preview = null,
        .harness = null,
        .model = null,
        .cwd = null,
    };
    h.a.chats.items = list;
    h.a.chats.revision +%= 1;
    h.t.settle(0.1);

    const labels = [_][]const u8{ "New chat", "Search", "Pull requests", "Archived", "Sign in" };
    for (labels) |label| {
        const item = findA11yItem(&h.t.ctx, label) orelse {
            std.debug.print("Missing sidebar control {s}\n", .{label});
            return error.MissingSidebarA11yControl;
        };
        const rect = h.t.ctx.rects.get(item.id) orelse return error.MissingControlRect;
        try testing.expect(rect.h >= 32);
    }

    const archived = findA11yItem(&h.t.ctx, "Archived").?;
    try testing.expect(!h.a.view.zen_archived_open);
    h.t.ctx.focus = archived.id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expect(h.a.view.zen_archived_open);
}

test "design craft: settings navRow and switchRow meet 32px targets and activate via keyboard" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();

    @import("view_settings.zig").open(&h.a);
    h.t.settle(0.1);

    const notifications = findA11yItem(&h.t.ctx, "Notifications") orelse return error.MissingNotificationsNavRow;
    const notifications_rect = h.t.ctx.rects.get(notifications.id) orelse return error.MissingControlRect;
    try testing.expect(notifications_rect.h >= 32);
    h.t.ctx.focus = notifications.id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expect(h.a.settings.section == .notifications);

    const sound_before = h.a.settings.get(.sound_enabled);
    const sound_row = findA11yItem(&h.t.ctx, "Session sounds") orelse return error.MissingSoundSwitchRow;
    const sound_rect = h.t.ctx.rects.get(sound_row.id) orelse return error.MissingControlRect;
    try testing.expect(sound_rect.h >= 32);
    h.t.ctx.focus = sound_row.id;
    h.t.ctx.keyboard_modality = true;
    _ = h.t.shortcut(.{ .key = ' ' });
    h.t.settle(0.1);
    try testing.expectEqual(!sound_before, h.a.settings.get(.sound_enabled));
}

test "design craft: diff.buildSingleHunkPatch emits single-hunk unified patch" {
    const diff_mod = @import("diff.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const patch =
        \\diff --git a/src/cache.zig b/src/cache.zig
        \\index 1111..2222 100644
        \\--- a/src/cache.zig
        \\+++ b/src/cache.zig
        \\@@ -12,3 +12,4 @@ pub fn lookup() void {
        \\ const slot = 1;
        \\-return slot;
        \\+if (slot == 0) return;
        \\+return slot;
        \\ }
        \\@@ -48,2 +49,2 @@ pub fn evict() void {
        \\-clear();
        \\+expire();
        \\ }
        \\diff --git a/src/new.zig b/src/new.zig
        \\new file mode 100644
        \\--- /dev/null
        \\+++ b/src/new.zig
        \\@@ -0,0 +1 @@
        \\+pub const v = 1;
        \\
    ;
    const files = try diff_mod.parse(arena.allocator(), patch);
    try testing.expectEqual(@as(usize, 2), files.len);

    const hunk0 = try diff_mod.buildSingleHunkPatch(testing.allocator, files[0], 0);
    defer testing.allocator.free(hunk0);
    try testing.expectEqualStrings(
        "--- a/src/cache.zig\n+++ b/src/cache.zig\n@@ -12,3 +12,4 @@ pub fn lookup() void {\n const slot = 1;\n-return slot;\n+if (slot == 0) return;\n+return slot;\n }\n",
        hunk0,
    );

    const added_hunk = try diff_mod.buildSingleHunkPatch(testing.allocator, files[1], 0);
    defer testing.allocator.free(added_hunk);
    try testing.expectEqualStrings(
        "--- /dev/null\n+++ b/src/new.zig\n@@ -0,0 +1 @@\n+pub const v = 1;\n",
        added_hunk,
    );

    try testing.expectError(error.InvalidHunkIndex, diff_mod.buildSingleHunkPatch(testing.allocator, files[0], 9));
}

test "design craft: diff review hunk stepping, inline comments, and per-file/hunk revert" {
    const panels = @import("app_panels.zig");
    const diff_mod = @import("diff.zig");

    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    const ar = arena.allocator();
    const raw_patch =
        \\diff --git a/src/cache.zig b/src/cache.zig
        \\index 1111..2222 100644
        \\--- a/src/cache.zig
        \\+++ b/src/cache.zig
        \\@@ -12,3 +12,4 @@ pub fn lookup() void {
        \\ const slot = 1;
        \\-return slot;
        \\+if (slot == 0) return;
        \\+return slot;
        \\ }
        \\@@ -48,2 +49,2 @@ pub fn evict() void {
        \\-clear();
        \\+expire();
        \\ }
        \\diff --git a/src/notes.md b/src/notes.md
        \\index 3333..4444 100644
        \\--- a/src/notes.md
        \\+++ b/src/notes.md
        \\@@ -1,2 +1,2 @@
        \\ # Notes
        \\-old note
        \\+new note
        \\
    ;
    const files = try diff_mod.parse(ar, raw_patch);

    h.a.openChat("c-1", null);
    h.a.panels.diff = .{
        .arena = arena,
        .checkout_id = try ar.dupe(u8, "chk-1"),
        .checksum = try ar.dupe(u8, "sum-1"),
        .files = files,
        .additions = 4,
        .deletions = 3,
    };
    panels.addDiffsTab(&h.a);
    h.t.settle(0.2);

    // 1. Initial hunk indicator and n/p hunk stepping across files and hunks.
    try testing.expect(h.t.hasText("Hunk 1/3"));
    try testing.expectEqual(@as(usize, 0), h.a.panels.selected_diff_file);
    try testing.expectEqual(@as(usize, 0), h.a.panels.selected_diff_hunk);

    h.t.ctx.focus = 0;
    _ = h.t.shortcut(.{ .key = 'n' });
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), h.a.panels.selected_diff_file);
    try testing.expectEqual(@as(usize, 1), h.a.panels.selected_diff_hunk);
    try testing.expect(h.t.hasText("Hunk 2/3"));

    _ = h.t.shortcut(.{ .key = 'n' });
    h.t.frame();
    try testing.expectEqual(@as(usize, 1), h.a.panels.selected_diff_file);
    try testing.expectEqual(@as(usize, 0), h.a.panels.selected_diff_hunk);
    try testing.expect(h.t.hasText("Hunk 3/3"));

    _ = h.t.shortcut(.{ .key = 'n' });
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), h.a.panels.selected_diff_file);
    try testing.expectEqual(@as(usize, 0), h.a.panels.selected_diff_hunk);
    try testing.expect(h.t.hasText("Hunk 1/3"));

    _ = h.t.shortcut(.{ .key = 'p' });
    h.t.frame();
    try testing.expectEqual(@as(usize, 1), h.a.panels.selected_diff_file);
    try testing.expectEqual(@as(usize, 0), h.a.panels.selected_diff_hunk);
    try testing.expect(h.t.hasText("Hunk 3/3"));

    // 2. Inline comment on active hunk: + Comment -> type -> Save -> anchored card -> Add 1 comment to chat.
    try h.t.clickText("+ Comment");
    h.t.frame();
    try testing.expect(h.a.panels.comment_draft != null);
    h.t.typeText("Verify note accuracy");
    h.t.frame();
    try h.t.clickText("Save");
    h.t.frame();
    try testing.expect(h.a.panels.comment_draft == null);
    try testing.expectEqual(@as(usize, 1), h.a.panels.diff_comments.items.len);
    try testing.expect(h.t.containsText("Verify note accuracy"));
    try testing.expect(h.t.hasText("Add 1 comment to chat"));

    try h.t.clickText("Add 1 comment to chat");
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), h.a.panels.diff_comments.items.len);
    try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "`src/notes.md`") != null);
    try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "Verify note accuracy") != null);

    // Line-anchored comment formats path:L{line}.
    h.a.composer.set("");
    h.t.ctx.focus = 0;
    panels.openCommentDraft(&h.a, "src/cache.zig", 0, 2, 13);
    h.t.frame();
    h.t.typeText("Keep null check");
    h.t.frame();
    try h.t.clickText("Save");
    h.t.frame();
    try testing.expect(h.t.hasText("Add 1 comment to chat"));
    try h.t.clickText("Add 1 comment to chat");
    h.t.frame();
    try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "src/cache.zig:L13") != null);
    try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "Keep null check") != null);

    // 3. Targeted per-hunk and per-file revert confirmation modals and RPC dispatch.
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"DiscardWorkingTreeFile": {"ok": true, "checksum": "sum-2"}}
    , .{});
    h.t.ctx.focus = 0;
    h.a.panels.selected_diff_file = 0;
    h.a.panels.selected_diff_hunk = 0;
    h.t.frame();

    try h.t.clickText("Revert hunk");
    h.t.frame();
    try testing.expect(h.t.hasText("Revert hunk in src/cache.zig?"));
    try h.t.clickText("Discard hunk");
    h.t.frame();
    var hunk_rpcs: usize = 0;
    for (h.a.engine.sent.items) |req| {
        if (std.mem.indexOf(u8, req, "\"method\":\"DiscardWorkingTreeFile\"") != null and
            std.mem.indexOf(u8, req, "\"path\":\"src/cache.zig\"") != null and
            std.mem.indexOf(u8, req, "\"hunkPatch\"") != null)
        {
            hunk_rpcs += 1;
        }
    }
    try testing.expectEqual(@as(usize, 1), hunk_rpcs);

    try h.t.clickText("Revert");
    h.t.frame();
    try testing.expect(h.t.hasText("Revert src/cache.zig?"));
    try h.t.clickText("Discard file");
    h.t.frame();
    var file_rpcs: usize = 0;
    for (h.a.engine.sent.items) |req| {
        if (std.mem.indexOf(u8, req, "\"method\":\"DiscardWorkingTreeFile\"") != null and
            std.mem.indexOf(u8, req, "\"path\":\"src/cache.zig\"") != null and
            std.mem.indexOf(u8, req, "\"hunkPatch\"") == null)
        {
            file_rpcs += 1;
        }
    }
    try testing.expectEqual(@as(usize, 1), file_rpcs);
}

test "design craft: optimistic queue removal shows Undo toast, survives stale WatchQueue, and rolls back on error" {
    const opt = @import("app_optimistic.zig");
    const queue = @import("queue.zig");

    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    h.a.openChat("c-1", null);
    h.a.caps.queue = true;
    h.a.caps.actions = true;
    const q_val = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"items":[{"id":"q-1","text":"Add retry jitter benchmark"},{"id":"q-2","text":"Update timeout docs"}]}
    , .{});
    defer q_val.deinit();
    try h.a.queue.replace(queue.items(q_val.value));
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"RemoveQueuedMessage":{"$seq":[{"removed":true},{"$err":"queue locked"}]},"QueueMessage":{"id":"q-3"}}
    , .{});
    h.t.frame();
    try testing.expect(h.t.hasText("Add retry jitter benchmark"));
    try testing.expect(h.t.hasText("Update timeout docs"));

    // Removing q-1 updates UI state immediately and survives a stale WatchQueue snapshot while in-flight.
    h.a.queueRemove("q-1");
    try testing.expectEqual(@as(usize, 1), h.a.queue.items.len);
    try testing.expectEqualStrings("q-2", h.a.queue.items[0].id);

    try h.a.queue.replace(queue.items(q_val.value));
    opt.reconcileQueue(&h.a);
    try testing.expectEqual(@as(usize, 1), h.a.queue.items.len);
    try testing.expectEqualStrings("q-2", h.a.queue.items[0].id);

    // Frame renders the Undo toast above the composer and pumps the ok reply.
    h.t.frame();
    try testing.expect(!h.t.hasText("Add retry jitter benchmark"));
    try testing.expect(h.t.hasText("Queued prompt removed"));
    try testing.expect(h.t.hasText("Undo"));

    try h.t.clickText("Undo");
    h.t.frame();
    try testing.expect(!h.t.hasText("Queued prompt removed"));
    var requeued: usize = 0;
    for (h.a.engine.sent.items) |req| {
        if (std.mem.indexOf(u8, req, "\"method\":\"QueueMessage\"") != null and
            std.mem.indexOf(u8, req, "Add retry jitter benchmark") != null)
        {
            requeued += 1;
        }
    }
    try testing.expectEqual(@as(usize, 1), requeued);

    // Server error on RemoveQueuedMessage restores the row and surfaces an error notice.
    h.a.queueRemove("q-2");
    try testing.expectEqual(@as(usize, 0), h.a.queue.items.len);
    _ = h.a.engine.pump();
    h.t.frame();
    try testing.expectEqual(@as(usize, 1), h.a.queue.items.len);
    try testing.expectEqualStrings("q-2", h.a.queue.items[0].id);
    try testing.expect(!h.t.hasText("Queued prompt removed"));
    try testing.expect(h.a.noticeText() != null);
}

test "design craft: optimistic session interrupt shows Stopping state, deduplicates clicks, clears on idle, and rolls back on error" {
    const opt = @import("app_optimistic.zig");
    const composer_view = @import("view_composer.zig");

    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    h.a.openChat("c-1", null);
    const work_sess = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"c-1","status":"working","updatedAt":"2026-12-01T00:00:00Z"}]
    , .{});
    defer work_sess.deinit();
    try h.a.sessions.replace(work_sess.value);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"QueueCommand":{"$seq":[{"ok":true},{"$err":"busy"}]}}
    , .{});
    h.t.frame();

    // Two rapid interrupt calls before pump produce only one QueueCommand RPC and enter Stopping state immediately.
    h.a.interrupt();
    h.a.interrupt();
    try testing.expect(h.a.optimistic.isStopping("c-1"));
    try testing.expectEqual(composer_view.SendButton{ .stop = true, .stopping = true, .dimmed = true, .acts = false }, composer_view.sendButton(.{ .empty = true, .running = true, .stopping = true }));
    var sent_interrupts: usize = 0;
    for (h.a.engine.sent.items) |req| {
        if (std.mem.indexOf(u8, req, "\"method\":\"QueueCommand\"") != null) sent_interrupts += 1;
    }
    try testing.expectEqual(@as(usize, 1), sent_interrupts);
    h.t.frame();
    try testing.expect(h.t.hasText("Stopping…"));

    // Ack keeps Stopping state active until session leaves working status.
    _ = h.a.engine.pump();
    try testing.expect(h.a.optimistic.isStopping("c-1"));

    const idle_sess = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"c-1","status":"idle","updatedAt":"2026-12-01T00:00:01Z"}]
    , .{});
    defer idle_sess.deinit();
    try h.a.sessions.replace(idle_sess.value);
    opt.reconcileSessions(&h.a);
    h.t.frame();
    try testing.expect(!h.a.optimistic.isStopping("c-1"));
    try testing.expect(!h.t.hasText("Stopping…"));

    // Error on interrupt rolls back stopping state and surfaces error notice.
    try h.a.sessions.replace(work_sess.value);
    h.a.interrupt();
    try testing.expect(h.a.optimistic.isStopping("c-1"));
    _ = h.a.engine.pump();
    h.t.frame();
    try testing.expect(!h.a.optimistic.isStopping("c-1"));
    try testing.expect(h.a.noticeText() != null);
}

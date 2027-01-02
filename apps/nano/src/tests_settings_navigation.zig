//! Synthetic settings discovery and interaction checks; no account/host access.
const std = @import("std");
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const view = @import("view_settings.zig");
const Section = @import("settings.zig").Section;

fn snap(h: *Harness, name: []const u8) !void {
    if (std.c.getenv("NANO_SETTINGS_SNAP_DIR")) |path| {
        var buf: [1024]u8 = undefined;
        try h.t.screenshot(try std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(path), name }));
    }
}

test "settings navigation finds GitHub links and toggles the saved preference from its label" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        view.open(&h.a);
        h.t.settle(0.2);
        h.t.typeText("GitHub links");
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("2 results"));
        try testing.expect(h.t.hasText("Where GitHub PR and issue links open"));
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, "Where GitHub PR and issue links open")) {
                const text_column = h.t.ctx.nodes.items[node.parent];
                const result_row = h.t.ctx.nodes.items[text_column.parent];
                try testing.expect(result_row.rect.h < 110);
            },
            else => {},
        };
        try snap(&h, if (dark) "search-dark" else "search-light");
        try h.t.clickText("Links & browsing");
        h.t.settle(0.2);
        try testing.expectEqual(Section.browsing, h.a.settings.section);
        try testing.expectEqual(@as(usize, 0), h.a.view.settings_search.text().len);
        try testing.expect(h.t.hasText("Settings / General"));
        try testing.expect(h.t.hasText("Open GitHub links in CodeGraff"));
        try testing.expect(h.a.settings.get(.open_github_links_in_harness));
        try snap(&h, if (dark) "browsing-dark" else "browsing-light");
        try h.t.clickText("Open GitHub links in CodeGraff");
        h.t.settle(0.1);
        try testing.expect(!h.a.settings.get(.open_github_links_in_harness));
        try h.t.clickText("Open GitHub links in CodeGraff");
        h.t.settle(0.1);
        try testing.expect(h.a.settings.get(.open_github_links_in_harness));
        // ⌘F is the way back to the search field from a page.
        h.t.ctx.focus = 0;
        _ = h.t.shortcut(.{ .key = 'f', .cmd = true });
        h.t.settle(0.1);
        h.t.typeText("privacy telemetry");
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("Sounds, alerts and anonymous performance sharing"));
        try h.t.clickText("Notifications");
        h.t.settle(0.2);
        try testing.expectEqual(Section.notifications, h.a.settings.section);
    }
}

test "settings audit clicks the visible GitHub switch and its padded target" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.setSection(.browsing);
    view.open(&h.a);
    h.t.settle(0.2);
    const row = for (h.t.ctx.nodes.items) |node| {
        const text = switch (node.content) {
            .text => |v| v.str,
            else => continue,
        };
        if (!std.mem.eql(u8, text, "Open GitHub links in CodeGraff")) continue;
        break h.t.ctx.nodes.items[h.t.ctx.nodes.items[node.parent].parent].rect;
    } else return error.MissingGitHubLinksRow;
    const x = row.x + row.w - 40;
    const y = row.y + row.h / 2;
    try testing.expect(h.a.settings.get(.open_github_links_in_harness));
    h.t.click(x, y);
    try testing.expect(!h.a.settings.get(.open_github_links_in_harness));
    h.t.click(x, y - 14);
    try testing.expect(h.a.settings.get(.open_github_links_in_harness));
}

test "settings audit fixed workspace mode keys reject capture and override stale custom bindings" {
    const shortcuts = @import("shortcuts.zig");
    const ui = @import("nanoui").ui;
    const sidebar = for (shortcuts.all, 0..) |sc, ix| {
        if (std.mem.eql(u8, sc.key, "toggleSidebar")) break ix;
    } else return error.MissingToggleSidebarShortcut;

    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.a.settings.setSection(.shortcuts);
    view.open(&h.a);
    h.t.settle(0.2);
    const cycle: ui.Shortcut = .{ .key = 'm', .cmd = true, .shift = true };
    const design: ui.Shortcut = .{ .key = 'd', .cmd = true, .alt = true };
    for ([_]ui.Shortcut{ cycle, design }) |chord| {
        h.a.view.recording = sidebar;
        _ = h.t.shortcut(chord);
        try testing.expectEqualStrings(shortcuts.all[sidebar].default, h.a.settings.combo(shortcuts.all[sidebar]));
        try testing.expect(std.mem.indexOf(u8, h.a.view.shortcut_notice.items, "fixed window shortcut") != null);
    }

    // A profile saved by the previous build can already have the bad binding.
    h.a.settings.setCombo(shortcuts.all[sidebar], "mod-shift-m");
    view.close(&h.a);
    h.t.settle(0.2);
    const was_open = h.a.view.sidebar_open;
    _ = h.t.shortcut(cycle);
    try testing.expectEqual(was_open, h.a.view.sidebar_open);
    try testing.expectEqual(.developer, h.a.settings.uiMode());
}

test "settings navigation keeps search and Back reachable on short windows and recovers from no matches" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    view.open(&h.a);
    h.t.resize(900, 520);
    h.t.settle(0.2);
    const search = h.t.findText("Search settings") orelse return error.MissingSearch;
    const back = h.t.findText("Back") orelse return error.MissingBack;
    try testing.expect(search.y >= 0 and search.y + search.h <= 520);
    try testing.expect(back.y >= 0 and back.y + back.h <= 520);
    h.t.typeText("zzzzzzzz");
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("No matching settings"));
    try testing.expect(h.t.hasText("Try links, updates, privacy or text size."));
    try h.t.clickText("Clear");
    h.t.settle(0.1);
    try testing.expectEqual(@as(usize, 0), h.a.view.settings_search.text().len);
    h.t.typeText("hourly updates");
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("App version, automatic updates and release notes"));
    try testing.expect(!h.t.hasText("Connected computers, pairing and remote control"));
    try snap(&h, "compact-search");
    try h.t.clickText("About & Updates");
    h.t.settle(0.2);
    try testing.expectEqual(Section.about, h.a.settings.section);
    try testing.expectEqualStrings("", h.a.view.settings_search.text());
    h.press(.{ .key = 'f', .cmd = true });
    h.t.typeText("connected computers");
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("Connected computers, pairing and remote control"));
    try h.t.clickText("Devices");
    h.t.settle(0.1);
    try testing.expectEqual(Section.devices, h.a.settings.section);
    try testing.expect(h.t.hasText("Settings / Devices and data"));
    try testing.expect(h.t.hasText("Allow remote control"));
    try snap(&h, "devices-remote-control");
    @import("view_settings_devices.zig").addPending(
        &h.a.view.devices,
        h.a.gpa,
        "pending-1",
        "phone",
        "Run from phone: list the files",
        true,
    );
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("Approve remote action"));
    try testing.expect(h.t.hasText("Allow once"));
    try snap(&h, "devices-remote-approval");
    try h.t.clickText("Back");
    h.t.settle(0.1);
    try testing.expect(!h.a.view.settings_open);
}

test "zen settings shows esc hints and closes on Escape or Back to chats" {
    const ui = @import("nanoui").ui;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    view.open(&h.a);
    h.t.settle(0.2);

    try testing.expect(h.t.hasText("Back to chats"));
    try testing.expect(!h.t.hasText("Close"));
    try testing.expect(h.t.hasText("esc"));

    // Escape closes Settings even while Search settings has focus.
    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.t.settle(0.2);
    try testing.expect(!h.a.view.settings_open);

    // Reopen and verify clicking Back to chats [esc] also exits Settings.
    view.open(&h.a);
    h.t.settle(0.2);
    try testing.expect(h.a.view.settings_open);
    try h.t.clickText("Back to chats");
    h.t.settle(0.2);
    try testing.expect(!h.a.view.settings_open);
}

fn startReviewDraft(h: *Harness) !void {
    const panels = @import("app_panels.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    const ar = arena.allocator();
    const files = try @import("diff.zig").parse(ar,
        \\diff --git a/notes.md b/notes.md
        \\--- a/notes.md
        \\+++ b/notes.md
        \\@@ -1 +1 @@
        \\-First
        \\+Second
        \\
    );
    h.a.panels.diff = .{
        .checkout_id = "sample-checkout",
        .checksum = "sample-revision",
        .files = files,
        .additions = 1,
        .deletions = 1,
        .arena = arena,
    };
    panels.addDiffsTab(&h.a);
    h.t.settle(0.2);
    try h.t.clickText("+ Comment");
    h.t.settle(0.2);
    h.t.typeText("Review.");
    h.t.key(.left);
    try testing.expectEqualStrings("Review.", h.a.panels.comment_draft.?.text.text());
    try testing.expectEqual(h.a.panels.comment_draft.?.text.last_id, h.t.ctx.focus);
}

fn visitSettings(h: *Harness) !void {
    h.press(@import("shortcuts.zig").open_settings);
    try testing.expect(h.a.view.settings_open);
    try testing.expect(h.t.hasText("Search settings"));
    h.t.typeText("theme");
    try testing.expectEqualStrings("theme", h.a.view.settings_search.text());
}

fn clearSettingsQuery(h: *Harness) !void {
    h.press(.{ .key = @import("nanoui").ui.Shortcut.escape });
    try testing.expect(h.a.view.settings_open);
    try testing.expectEqualStrings("", h.a.view.settings_search.text());
}

test "reading flow Settings returns to the inline review caret on Escape and Back" {
    for ([_]bool{ false, true }) |back| {
        var h: Harness = undefined;
        try h.init(back);
        defer h.deinit();
        try startReviewDraft(&h);
        try visitSettings(&h);
        if (back) {
            try h.t.clickText("Back");
        } else {
            try clearSettingsQuery(&h);
            h.press(.{ .key = @import("nanoui").ui.Shortcut.escape });
        }
        h.t.settle(0.2);
        try testing.expect(!h.a.view.settings_open);
        try testing.expectEqual(h.a.panels.comment_draft.?.text.last_id, h.t.ctx.focus);
        h.t.typeText(" this");
        try testing.expectEqualStrings("Review this.", h.a.panels.comment_draft.?.text.text());
        try testing.expectEqualStrings("", h.a.composer.text());
    }
}

test "reading flow Settings respects a composer caret alongside a review and drops a stale focus target" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try startReviewDraft(&h);
    try visitSettings(&h);
    @import("app_panels.zig").cancelCommentDraft(&h.a);
    try clearSettingsQuery(&h);
    h.press(.{ .key = @import("nanoui").ui.Shortcut.escape });
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    h.t.typeText("Ask.");
    try h.t.clickText("+ Comment");
    h.t.settle(0.2);
    h.t.typeText("Review.");
    const r = h.t.ctx.rects.get(h.a.view.composer_id) orelse return error.ComposerHidden;
    h.t.click(r.x + r.w - 20, r.y + r.h / 2);
    h.t.key(.left);
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    try visitSettings(&h);
    try clearSettingsQuery(&h);
    h.press(.{ .key = @import("nanoui").ui.Shortcut.escape });
    h.t.typeText(" again");
    try testing.expectEqualStrings("Ask again.", h.a.composer.text());
    try testing.expectEqualStrings("Review.", h.a.panels.comment_draft.?.text.text());
}

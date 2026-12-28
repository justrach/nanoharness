//! Real desktop views, synthetic chats, and a temporary settings file.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const setup = @import("view_setup.zig");
const guide = @import("whats_new.zig");

const entry = "What's New";
const seen = "whatsNewSeen";
const release = "0.2.309";

fn fragment(t: *ui.Tester, words: []const u8) ?ui.Rect {
    for (t.ctx.nodes.items) |node| {
        if (node.content == .text and std.ascii.findIgnoreCasePos(node.content.text.str, 0, words) != null)
            return node.rect;
    }
    return null;
}

fn clickControl(t: *ui.Tester, label: []const u8) !void {
    for (t.ctx.a11y_items.items) |item| {
        if (item.hidden or !item.enabled or !std.mem.eql(u8, item.label, label)) continue;
        const r = t.ctx.node(item.node_index).rect;
        try testing.expect(r.w >= 32 and r.h >= 32);
        t.click(r.x + r.w / 2, r.y + r.h / 2);
        t.settle(1);
        return;
    }
    std.debug.print("Missing enabled control '{s}'\n", .{label});
    return error.MissingControl;
}

fn open(t: *ui.Tester) !void {
    try testing.expect(t.hasText(entry));
    try t.clickText(entry);
    t.settle(1);
    try testing.expect(fragment(t, "Shift-click") != null);
}

test "whats new offers only an unseen guide outside setup" {
    try testing.expect(guide.shouldShow(null, false));
    try testing.expect(guide.shouldShow("0.2.308", false));
    try testing.expect(!guide.shouldShow(release, false));
    try testing.expect(!guide.shouldShow(null, true));
    try testing.expect(!guide.shouldShow("0.2.308", true));
}

test "whats new waits for setup and an explicit click in both sidebars" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    setup.open(&h.a, 0);
    h.t.settle(1);
    try testing.expect(!h.t.hasText(entry));
    try testing.expect(h.a.settings.text(seen) == null);
    setup.finish(&h.a, true);
    for ([_][]const u8{ "zen", "developer" }) |mode| {
        h.a.settings.setText("uiMode", mode);
        h.t.settle(1);
        var count: usize = 0;
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text or !std.mem.eql(u8, node.content.text.str, entry)) continue;
            try testing.expect(node.rect.x < h.a.settings.sidebarWidth());
            count += 1;
        }
        try testing.expectEqual(1, count);
        try testing.expect(fragment(&h.t, "Shift-click") == null);
        try testing.expect(h.a.settings.text(seen) == null);
    }
}

test "whats new teaches the comparison steps and other workflows offline" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try testing.expect(!h.a.engine.up());
    try open(&h.t);
    for ([_][]const u8{ release, "Git", "New worktree", "model", "Compare", "Send", "Continue with", "Watch PR" }) |words| {
        if (fragment(&h.t, words) == null) {
            std.debug.print("Missing guide text '{s}'\n", .{words});
            return error.MissingGuideText;
        }
    }
    try testing.expect(fragment(&h.t, "side by side") != null or fragment(&h.t, "side-by-side") != null or fragment(&h.t, "pane") != null);
    try testing.expect(fragment(&h.t, "separat") != null and
        (fragment(&h.t, "bill") != null or fragment(&h.t, "charg") != null or fragment(&h.t, "cost") != null));
}

test "whats new dismiss survives a restart without opening the guide" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/settings.json", .{tmp.sub_path});
    defer testing.allocator.free(path);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "settings.json", .data =
        \\{"whatsNewSeen":"0.2.308","uiMode":"zen","starBannerDismissed":true}
    });
    for ([_]bool{ false, true }) |restarted| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        h.a.settings.path = try testing.allocator.dupe(u8, path);
        h.a.settings.load();
        h.t.settle(1);
        if (!restarted) {
            try testing.expect(h.t.hasText(entry));
            try clickControl(&h.t, "Dismiss What's New");
        }
        try testing.expect(!h.t.hasText(entry));
        try testing.expect(fragment(&h.t, "Shift-click") == null);
        try testing.expectEqualStrings(release, h.a.settings.text(seen) orelse return error.MissingMarker);
        try testing.expect(h.a.settings.get(.star_banner_dismissed));
    }
}

test "whats new remains available from the account menu" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.setText(seen, release);
    h.t.settle(1);
    try testing.expect(!h.t.hasText(entry));
    try clickControl(&h.t, "Account menu");
    try testing.expect(h.a.view.account_menu);
    try open(&h.t);
    try testing.expect(!h.a.view.account_menu);
    try clickControl(&h.t, "Close What's New");
    try testing.expect(fragment(&h.t, "Shift-click") == null);
    try testing.expect(!h.t.hasText(entry));
}

test "whats new owns input and leaves the current draft intact" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const draft = "Keep this café draft";
    h.a.composer.set(draft);
    const tab = h.a.tabs.active;
    h.press(.{ .key = 'l', .cmd = true });
    try open(&h.t);
    h.t.typeText("unwanted");
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(fragment(&h.t, "Shift-click") == null);
    try testing.expect(!h.t.hasText(entry));
    try testing.expectEqualStrings(release, h.a.settings.text(seen) orelse return error.MissingMarker);
    try testing.expectEqual(tab, h.a.tabs.active);
    try testing.expectEqualStrings("a", h.a.selected orelse return error.NoChat);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    h.a.openChatInTab("b");
    h.t.settle(1);
    h.a.showTab(tab);
    h.t.settle(1);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    try testing.expect(!h.t.hasText(entry));
}

test "whats new scrolls in a short window" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h.t);
    h.t.resize(740, 340);
    h.t.settle(1);
    const before = fragment(&h.t, "Shift-click") orelse return error.MissingSteps;
    h.t.scroll(370, 170, -140);
    h.t.settle(1);
    if (fragment(&h.t, "Shift-click")) |after| try testing.expect(after.y < before.y);
    h.t.scroll(370, 170, -4000);
    h.t.settle(1);
    const later = fragment(&h.t, "Watch PR") orelse return error.MissingWatch;
    try testing.expect(later.y < h.t.size.h and later.y + later.h > 0);
    try clickControl(&h.t, "Close What's New");
    try testing.expect(fragment(&h.t, "Watch PR") == null);
}

test "whats new keeps keyboard focus on Close" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h.t);
    h.press(.{ .key = ui.Shortcut.tab });
    h.press(.{ .key = ui.Shortcut.tab, .shift = true });
    const c = &h.t.ctx;
    for (c.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, "Close What's New")) continue;
        try testing.expectEqual(c.node(item.node_index).id, c.focus);
        h.press(.{ .key = ui.Shortcut.enter });
        try testing.expect(fragment(&h.t, "Shift-click") == null);
        return;
    }
    return error.MissingControl;
}

test "whats new blocks modified Return from sending a draft" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"QueueCommand":{}}
    , .{});
    h.a.engine.state = .connected;
    const draft = "Keep this draft تأكد";
    h.a.composer.set(draft);
    try open(&h.t);
    const sent = h.a.engine.sent.items.len;
    h.press(.{ .key = ui.Shortcut.enter, .cmd = true });
    try testing.expectEqual(sent, h.a.engine.sent.items.len);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    try testing.expectEqual(@as(usize, 0), h.a.pending_sends.items.len);
}

test "whats new closes on a raw Escape key event" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try open(&h.t);
    h.t.key(.escape);
    h.t.settle(1);
    try testing.expect(fragment(&h.t, "Shift-click") == null);
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
}

test "whats new reopens from the Zen account row after a restart" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]bool{ false, true }) |restarted| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        h.a.settings.path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/settings.json", .{tmp.sub_path});
        h.a.settings.load();
        if (!restarted) h.a.settings.setText("uiMode", "zen");
        h.t.settle(1);
        if (restarted) {
            try testing.expect(!h.t.hasText(entry));
            const r = h.a.view.account_anchor orelse return error.NoAccount;
            h.t.secondaryClick(r.x + r.w / 2, r.y + r.h / 2);
            h.t.settle(1);
            try testing.expect(h.a.view.account_menu);
        }
        try open(&h.t);
        try testing.expectEqualStrings(release, h.a.settings.text(seen) orelse return error.MissingMarker);
    }
}

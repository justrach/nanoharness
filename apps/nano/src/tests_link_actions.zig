//! #348: link actions are available on styled text and literal tool output.
const std = @import("std");
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const url = "https://example.invalid/synthetic?q=1";

fn load(h: *Harness, tool: bool) !void {
    h.a.settings.set(.transcript_compact_mode, false);
    const json = if (tool)
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[{"id":"run","kind":"tool","resolved":true,"call":{"kind":"exec","command":"echo synthetic"},"output":"https://example.invalid/synthetic?q=1"}]}]}
    else
        \\{"reset":[{"id":"reply","role":"assistant","parts":[{"id":"text","kind":"text","text":"`https://example.invalid/synthetic?q=1`"}]}]}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(0.3);
    if (tool) {
        try h.t.clickText("Ran 1 command");
        h.t.settle(1);
        try h.t.clickText("echo synthetic");
        h.t.settle(1);
    }
}

fn rightClickLink(h: *Harness) !void {
    const rect = h.t.findText(url) orelse return error.MissingSyntheticLink;
    // richText's layout box fills the column; click the URL glyphs, not
    // the whitespace after its destination.
    h.t.rightClick(rect.x + 8, rect.y + rect.h / 2);
    h.t.settle(0.2);
}

test "link actions 348 inline-code and tool-output context menus copy exact destinations" {
    for ([_]bool{ false, true }) |tool| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        try load(&h, tool);
        try rightClickLink(&h);
        try testing.expect(h.t.hasText("Open in CodeGraff"));
        try testing.expect(h.t.hasText("Open in browser"));
        try h.t.clickText("Copy link");
        h.t.settle(0.2);
        try testing.expectEqualStrings(url, h.t.clipboard.items);
    }
}

test "link actions 348 internal open retains the conversation and a hidden source dismisses its menu" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try load(&h, false);
    try rightClickLink(&h);
    try h.t.clickText("Open in CodeGraff");
    h.t.settle(0.2);
    try testing.expectEqualStrings("a", h.a.panels.tabs.items[0].browser.?.parent);
    try testing.expectEqualStrings(url, h.a.panels.tabs.items[0].browser.?.url);
    h.a.panels.host_open = false;
    h.t.settle(0.2);
    try rightClickLink(&h);
    h.a.openChat("b", null);
    h.t.settle(0.2);
    try testing.expect(!h.t.hasText("Open in browser"));
    try testing.expect(!h.t.hasText("Copy link"));
}

/// #240: the OS browser takes the key window, then gives it back.
fn leaveAndReturn(h: *Harness) void {
    h.t.ctx.input.window_active = false;
    h.t.ctx.window_focused = false;
    h.t.settle(0.2);
    h.t.ctx.input.window_active = true;
    h.t.ctx.window_focused = true;
    h.t.settle(0.2);
}

const ExternalOpener = struct {
    fn open(destination: []const u8) bool {
        return std.mem.eql(u8, destination, url);
    }
};

test "transcript link return: closing the last in-app page gives the prompt the keys" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try load(&h, false);
    try rightClickLink(&h);
    try h.t.clickText("Open in CodeGraff");
    h.t.settle(0.2);
    try testing.expect(h.a.panels.host_open);
    try testing.expect(h.a.view.strip.focused == .host);
    try testing.expect(h.t.ctx.focus != h.a.view.composer_id);

    h.press(.{ .key = 'w', .cmd = true });
    try testing.expect(!h.a.panels.host_open);
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    h.t.typeText("Synthetic follow-up");
    try testing.expectEqualStrings("Synthetic follow-up", h.a.composer.text());
}

test "transcript link return: closing the page while the chat has the keys leaves them be" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try load(&h, false);
    @import("app_browser.zig").openInternalLink(&h.a, "a", url);
    h.t.settle(0.2);
    try testing.expect(h.a.panels.host_open);
    // Back in the chat, reading, before the page closes on its own.
    @import("view_tab_strip.zig").focus(&h.a, .{ .chat = 0 });
    h.t.settle(0.2);
    h.t.ctx.focus = 0;
    h.a.view.focus_composer = false;
    @import("app_panels.zig").closeTab(&h.a, 0);
    h.t.settle(0.2);
    try testing.expect(!h.a.panels.host_open);
    try testing.expectEqual(@as(u64, 0), h.t.ctx.focus);
}

test "transcript link return: the prompt has the keys when the window is key again after the OS browser" {
    const browser = @import("app_browser.zig");
    const saved = browser.open_external_url;
    defer browser.open_external_url = saved;
    browser.open_external_url = ExternalOpener.open;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try load(&h, false);
    try rightClickLink(&h);
    try h.t.clickText("Open in browser");
    h.t.settle(0.2);
    try testing.expect(h.t.ctx.focus != h.a.view.composer_id);
    h.t.ctx.input.window_active = false;
    h.t.ctx.window_focused = false;
    h.t.settle(0.2);
    // Nothing moves while another app has the keys.
    try testing.expect(h.t.ctx.focus != h.a.view.composer_id);
    h.t.ctx.input.window_active = true;
    h.t.ctx.window_focused = true;
    h.t.settle(0.2);

    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    h.t.typeText("Synthetic follow-up");
    try testing.expectEqualStrings("Synthetic follow-up", h.a.composer.text());
}

test "transcript link return: a field the person moved to keeps the keys" {
    const browser = @import("app_browser.zig");
    const saved = browser.open_external_url;
    defer browser.open_external_url = saved;
    browser.open_external_url = ExternalOpener.open;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try load(&h, false);
    try rightClickLink(&h);
    try h.t.clickText("Open in browser");
    h.t.settle(0.2);
    // The person moves on to another field before leaving the window.
    h.a.view.search.open = true;
    h.a.view.search.focus = true;
    h.t.settle(0.2);
    const field = h.t.ctx.focus;
    try testing.expect(field != 0 and field != h.a.view.composer_id);
    leaveAndReturn(&h);
    try testing.expectEqual(field, h.t.ctx.focus);
    try testing.expect(h.a.view.link_return == null);
}

test "transcript link return: the decision waits for the return and yields to anything that took the keys" {
    const LinkReturn = @import("app_browser.zig").LinkReturn;
    // Restores only after the window left and came back, with the keys
    // still where the link left them (or dropped to nothing).
    var r: LinkReturn = .{ .chat = 1 };
    try testing.expectEqual(LinkReturn.Step.wait, r.step(7, true, true, false));
    try testing.expectEqual(LinkReturn.Step.wait, r.step(0, false, true, false));
    try testing.expectEqual(LinkReturn.Step.restore, r.step(0, true, true, false));
    // Another box took the keys, before or after leaving.
    r = .{ .chat = 1 };
    try testing.expectEqual(LinkReturn.Step.wait, r.step(7, true, true, false));
    try testing.expectEqual(LinkReturn.Step.drop, r.step(9, true, true, false));
    r = .{ .chat = 1 };
    try testing.expectEqual(LinkReturn.Step.wait, r.step(7, false, true, false));
    try testing.expectEqual(LinkReturn.Step.drop, r.step(9, true, true, false));
    // Another chat, or a menu or dialog holding the keys on return.
    r = .{ .chat = 1 };
    try testing.expectEqual(LinkReturn.Step.drop, r.step(7, true, false, false));
    r = .{ .chat = 1 };
    try testing.expectEqual(LinkReturn.Step.wait, r.step(7, false, true, false));
    try testing.expectEqual(LinkReturn.Step.drop, r.step(7, true, true, true));
}

test "transcript link return: another chat selected meanwhile keeps its own focus" {
    const browser = @import("app_browser.zig");
    const saved = browser.open_external_url;
    defer browser.open_external_url = saved;
    browser.open_external_url = ExternalOpener.open;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try load(&h, false);
    browser.openExternalLink(&h.a, "a", url);
    h.t.settle(0.2);
    h.a.openChat("b", null);
    h.t.settle(0.2);
    h.t.ctx.focus = 0;
    leaveAndReturn(&h);
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expectEqual(@as(u64, 0), h.t.ctx.focus);
}

test "link actions 348 browser action validates its source and keyboard Copy never navigates" {
    const browser = @import("app_browser.zig");
    const Opener = struct {
        var count: usize = 0;
        fn open(destination: []const u8) bool {
            testing.expectEqualStrings(url, destination) catch return false;
            count += 1;
            return true;
        }
    };
    const saved = browser.open_external_url;
    browser.open_external_url = Opener.open;
    defer browser.open_external_url = saved;
    Opener.count = 0;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try load(&h, false);
    try rightClickLink(&h);
    try h.t.clickText("Open in browser");
    h.t.settle(0.2);
    try testing.expectEqual(@as(usize, 1), Opener.count);
    try rightClickLink(&h);
    h.press(.{ .key = @import("nanoui").ui.Shortcut.down });
    h.press(.{ .key = @import("nanoui").ui.Shortcut.down });
    h.press(.{ .key = @import("nanoui").ui.Shortcut.enter });
    try testing.expectEqualStrings(url, h.t.clipboard.items);
    try testing.expectEqual(@as(usize, 1), Opener.count);
    try testing.expect(h.a.panels.tabs.items.len == 0);
    h.a.openChat("b", null);
    browser.openExternalLink(&h.a, "a", url);
    browser.openExternalLink(&h.a, "b", "javascript:synthetic()");
    try testing.expectEqual(@as(usize, 1), Opener.count);
}

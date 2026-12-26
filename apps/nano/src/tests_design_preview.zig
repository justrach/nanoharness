//! Synthetic local sends and live WatchDocMessages frames. Only the file
//! server is substituted. The real browser panel renders in ui.Tester.
const std = @import("std");
const testing = std.testing;
const App = @import("app.zig").App;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const preview = @import("design_preview.zig");
const feedback = @import("app_send_feedback.zig");

const prompt = "Design a bold type-only farmers market poster with an enormous orange 07 and a black headline. Create only poster.html in this folder, under 15 lines of inline HTML and CSS. No shell, other files, installs, network or external assets. Open poster.html in the built-in browser.";
const revision = "Adjust it. Preview poster.html.";
// Tool and Markdown inputs use forward slashes on every platform. The
// preview joins the filename to the project root with the host separator.
const file = "/synthetic/fieldnotes/poster.html";
const native_file = "/synthetic/fieldnotes" ++ std.fs.path.sep_str ++ "poster.html";
const url = "http://127.0.0.1:7334/00000000000000000000000000000000/poster.html";

test "design preview requires an explicit final sentence naming one HTML file" {
    for ([_][]const u8{
        "Design a poster.html",                  "Do not open poster.html.",              "Never preview poster.html.",
        "Discuss how to open poster.html.",      "Open poster.html. Explain the result.", "Run: open poster.html",
        "Open poster.html && echo done",         "`Open poster.html.`",                   "Example.\n```\nOpen poster.html.\n```",
        "Open https://example.test/poster.html", "Open file:///tmp/poster.html",          "Open /tmp/poster.html",
        "Open ../poster.html",                   "Open ..\\poster.html",                  "Preview folder/poster.html",
        "Preview .hidden.html",                  "Preview poster.html?draft=true",        "Preview poster.svg",
        "Preview poster.html and second.html.",  "Preview poster.html\x00",               "Open poster\u{202e}.html",
    }) |text| try testing.expect(preview.requestedFile(text) == null);
    for ([_][]const u8{ prompt, revision, "Open poster.html", "preview poster.html." }) |text| {
        try testing.expectEqualStrings("poster.html", preview.requestedFile(text) orelse return error.MissingDesignRequest);
    }
}

var calls: usize = 0;
fn fakeUrl(a: *App, path: []const u8) ![]u8 {
    calls += 1;
    try testing.expectEqualStrings(native_file, path);
    return a.gpa.dupe(u8, url);
}

fn init(h: *Harness) !void {
    try h.init(false);
    h.a.engine.state = .connected;
    h.a.engine.hold = true;
    @import("app_previews.zig").sync(&h.a);
    calls = 0;
    preview.testUrlForFile = fakeUrl;
}

fn deinit(h: *Harness) void {
    preview.testUrlForFile = null;
    h.deinit();
}

fn accept(h: *Harness, id: []const u8, text: []const u8) !void {
    const p = try feedback.begin(&h.a, h.a.selected.?, id, text, &.{});
    p.onReply(1, .{ .ok = .null });
}

fn frame(h: *Harness, value: anytype) !void {
    const bytes = try std.json.Stringify.valueAlloc(testing.allocator, value, .{});
    defer testing.allocator.free(bytes);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, bytes, .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    preview.onTranscriptFrame(&h.a, parsed.value.object.get("reset") != null);
    h.t.settle(1);
}

const Turn = struct {
    id: []const u8 = "mine",
    after: ?[]const u8 = null,
    reply: []const u8 = "answer",
    text: []const u8 = prompt,
    tool: []const u8 = "writeFile",
    path: []const u8 = "poster.html",
    resolved: bool = true,
    failed: bool = false,
    reset: bool = false,
};

fn turn(h: *Harness, t: Turn) !void {
    const user = .{ .id = t.id, .role = "user", .parts = .{.{ .id = "prompt", .kind = "text", .text = t.text }} };
    const reply = .{ .id = t.reply, .role = "assistant", .status = "complete", .parts = .{.{
        .id = "tool",
        .kind = "tool",
        .resolved = t.resolved,
        .isError = t.failed,
        .call = .{ .kind = t.tool, .path = t.path },
    }} };
    if (t.reset) return frame(h, .{ .reset = .{ user, reply } });
    try frame(h, .{ .upsert = .{ .{ .after = t.after, .entry = user }, .{ .after = t.id, .entry = reply } } });
}

fn closed(h: *Harness, count: usize) !void {
    try testing.expectEqual(count, calls);
    try testing.expect(h.a.panels.pending_browser == null);
    try testing.expect(!h.a.panels.host_open);
    try testing.expectEqual(0, h.a.panels.tabs.items.len);
}

fn opened(h: *Harness, count: usize) !*@import("app_browser.zig").Browser {
    try testing.expectEqual(count, calls);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(1, h.a.panels.tabs.items.len);
    const tab = h.a.panels.activeTab() orelse return error.MissingDesignTab;
    const b = tab.browser orelse return error.MissingDesignBrowser;
    try testing.expectEqualStrings("a", b.parent);
    try testing.expectEqualStrings(url, b.url);
    try testing.expectEqualStrings(native_file, b.design_path orelse return error.MissingDesignPath);
    try testing.expect(h.t.hasText("poster.html"));
    try testing.expect(b.isLocalPreview() and b.usesEmbeddedWebView());
    try testing.expect(h.t.hasText(if (@import("builtin").os.tag == .macos) "Integrated browser" else "The integrated browser is available on macOS."));
    try testing.expect(h.a.view.composer_anchor != null);
    return b;
}

fn revise(h: *Harness) !void {
    try accept(h, "edit", revision);
    try turn(h, .{ .id = "edit", .after = "answer", .reply = "update", .text = revision, .tool = "editFile", .path = file });
}

test "design preview integrated toolbar shares one row above the page" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    const b = try opened(&h, 1);
    const page = h.t.ctx.rects.get(b.body_node) orelse return error.MissingBrowserPage;
    const chrome = h.a.view.chrome;
    try testing.expectApproxEqAbs(@as(f32, 520), chrome.host_width, 1);
    // The shared workspace body has a one-point inset around its content.
    const top = chrome.y + 1;
    if (page.y - top > 38) return error.PreviewToolbarTallerThanOneRow;
    const mobile = h.t.findText("390") orelse return error.MissingMobilePreset;
    const name = for (h.t.ctx.nodes.items) |node| {
        if (node.rect.x < page.x or node.rect.y < top or node.rect.y >= page.y) continue;
        if (node.content == .text and std.mem.eql(u8, node.content.text.str, "poster.html")) break node.rect;
    } else return error.MissingPreviewFilename;
    try testing.expectApproxEqAbs(name.y + name.h / 2, mobile.y + mobile.h / 2, 3);
    for (h.t.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, "View source")) continue;
        try testing.expect(item.role == .button and item.enabled and !item.hidden);
        const r = h.t.ctx.node(item.node_index).rect;
        try testing.expect(r.x >= page.x and r.x + r.w <= page.x + page.w and r.y >= top and r.y + r.h <= page.y);
        break;
    } else return error.MissingViewSource;
}

test "design preview integrated divider paints one hairline on the page" {
    const panel = @import("view_panel_chrome.zig");
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try init(&h);
        defer deinit(&h);
        h.a.dark = dark;
        h.a.settings.setText("surface", "opaque");
        try accept(&h, "mine", prompt);
        try turn(&h, .{});
        _ = try opened(&h, 1);
        const k = @import("view_settings_appearance.zig").withAccent(@import("theme.zig").colors(dark), &h.a);
        const chrome = h.a.view.chrome;
        const left = chrome.x + chrome.chat_width;
        const right = chrome.x + chrome.width - chrome.host_width;
        try testing.expectApproxEqAbs(@as(f32, 6), right - left, 0.1);
        var filled = false;
        var lines: usize = 0;
        for (h.t.ctx.nodes.items) |node| {
            const bg = node.style.background orelse continue;
            const r = node.rect;
            if (r.y > chrome.y + 1 or r.y + r.h < chrome.y + chrome.height - 1) continue;
            if (r.x <= left and r.x + r.w >= right and std.meta.eql(bg, panel.zenPageBg(k))) filled = true;
            if (r.x < left or r.x + r.w > right or !std.meta.eql(bg, panel.zenEdge(k))) continue;
            try testing.expectEqual(@as(f32, 1), r.w);
            try testing.expectApproxEqAbs((left + right) / 2, r.x + r.w / 2, 0.5);
            lines += 1;
        }
        if (!filled) return error.MissingPreviewDividerPageFill;
        try testing.expectEqual(@as(usize, 1), lines);
    }
}

test "design preview integrated viewport buttons expose the selected width" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    const b = try opened(&h, 1);
    try h.t.clickText("390");
    h.t.settle(1);
    try testing.expectEqual(.mobile, b.viewport);
    for ([_][]const u8{ "Fill", "1440", "768", "390" }) |label| {
        const text = h.t.findText(label) orelse return error.MissingViewportPreset;
        for (h.t.ctx.a11y_items.items) |item| {
            if (item.role != .button or item.hidden or !item.enabled or item.label.len == 0) continue;
            const r = h.t.ctx.node(item.node_index).rect;
            if (!r.contains(.{ .x = text.x + text.w / 2, .y = text.y + text.h / 2 })) continue;
            try testing.expectEqual(std.mem.eql(u8, label, "390"), item.selected);
            break;
        } else return error.MissingAccessibleViewportButton;
    }
}

test "design preview integrated long filename wraps tools in a narrow pane" {
    const expectNoSendToDesign = @import("tests_ui_previews.zig").expectNoSendToDesign;
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    const b = try opened(&h, 1);
    const path = try h.a.gpa.dupe(u8, "/synthetic/fieldnotes/Saturday-farmers-market-type-only-seasonal-orange-edition-revision-twenty-poster.html");
    h.a.gpa.free(b.design_path.?);
    b.design_path = path;
    h.t.resize(h.a.view.sidebar_width + 536, 780);
    h.t.settle(2);
    const page = h.t.ctx.rects.get(b.body_node) orelse return error.MissingBrowserPage;
    try testing.expect(page.w > 250 and page.w < 350);
    const mobile = h.t.findText("390") orelse return error.MissingMobilePreset;
    try expectNoSendToDesign(&h.t);
    for ([_][]const u8{ "View source", "Fill preview pane", "Desktop, 1440 pixels", "Tablet, 768 pixels", "Phone, 390 pixels", "Inspect", "Copy address" }) |label| {
        for (h.t.ctx.a11y_items.items) |item| {
            if (!std.mem.eql(u8, label, item.label) or item.role != .button) continue;
            try testing.expect(item.enabled and !item.hidden);
            const r = h.t.ctx.node(item.node_index).rect;
            try testing.expect(r.x >= page.x and r.x + r.w <= page.x + page.w and r.y + r.h <= page.y);
            if (std.mem.eql(u8, label, "View source")) try testing.expect(r.y + r.h <= mobile.y);
            break;
        } else return error.MissingCompactPreviewAction;
    }
    try h.t.clickText("390");
    h.t.settle(1);
    try testing.expectEqual(.mobile, b.viewport);
    h.t.resize(1200, 780);
    h.t.settle(2);
    try testing.expectEqual(.mobile, b.viewport);
    try expectNoSendToDesign(&h.t);
    // At 580 pt the old icon-only action gained a visible text label.
    h.t.resize(1600, 780);
    h.t.settle(2);
    try testing.expect(h.a.view.chrome.host_width > 582);
    try expectNoSendToDesign(&h.t);
    try testing.expectEqual(.mobile, b.viewport);
    try h.t.clickText("Fill");
    try testing.expectEqual(.fill, b.viewport);
}

test "design preview integrated pane title avoids repeating the source filename" {
    const strip = @import("view_tab_strip.zig");
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    const b = try opened(&h, 1);
    const tab = h.a.panels.activeTab().?;
    try testing.expectEqualStrings("poster.html", b.title.text());
    try testing.expectEqualStrings("poster.html", strip.hostTitle(&h.a, tab));
    try testing.expectEqualStrings("Preview", strip.title(&h.a, .host));
    b.title.set("Saturday Market");
    try testing.expectEqualStrings("Saturday Market", strip.title(&h.a, .host));
    try testing.expectEqualStrings("Saturday Market", strip.hostTitle(&h.a, tab));
}

test "design preview integrated Escape cancels Inspect from the toolbar" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    const b = try opened(&h, 1);
    try h.t.clickText("390");
    h.t.settle(1);
    try h.t.clickText("Inspect");
    h.t.settle(1);
    try testing.expect(b.inspecting);
    h.press(.{ .key = @import("nanoui").ui.Shortcut.escape });
    try testing.expect(!b.inspecting);
    try testing.expectEqual(.mobile, b.viewport);
    try testing.expect(h.a.panels.host_open);
}

test "design preview integrated Escape hides annotations before stopping an agent" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    const b = try opened(&h, 1);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"QueueCommand\":{}}", .{});
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"a","status":"working","updatedAt":1000}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    h.a.settings.set(.escape_stops_active_agent, true);
    h.a.composer.set("Keep the margin");
    try h.t.clickText("390");
    h.t.settle(1);
    try h.t.clickText("Annotate");
    h.t.settle(1);
    try testing.expect(b.annotating and h.t.hasText("Add to chat"));
    const escape = @import("nanoui").ui.Shortcut.escape;
    h.press(.{ .key = escape });
    try testing.expect(!h.a.optimistic.isStopping("a"));
    try testing.expect(!b.annotating and !h.t.hasText("Add to chat") and h.t.hasText("Inspect"));
    try testing.expect(h.a.panels.host_open and h.a.panels.activeTab().?.browser == b);
    try testing.expectEqual(.mobile, b.viewport);
    try testing.expectEqualStrings("Keep the margin", h.a.composer.text());
    try testing.expectEqual(@as(usize, 0), h.a.attachments.items.items.len);
    // The user's existing stop shortcut still works once the tools are gone.
    h.press(.{ .key = escape });
    try testing.expect(h.a.optimistic.isStopping("a"));
}

test "design preview opens once for a write and reuses the browser on revision" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try closed(&h, 0);
    try turn(&h, .{ .resolved = false });
    try closed(&h, 0);
    try turn(&h, .{});
    const b = try opened(&h, 1);
    b.viewport = .mobile;
    try frame(&h, .{ .count = 2 });
    try testing.expect(b == try opened(&h, 1));
    try revise(&h);
    try testing.expect(b == try opened(&h, 2));
    try testing.expectEqual(.mobile, b.viewport);
    @import("app_panels.zig").closeTab(&h.a, h.a.panels.active);
    try frame(&h, .{ .count = 4 });
    try closed(&h, 2);
}

test "design preview ignores failed tools and writes outside the requested root file" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    for ([_]Turn{
        .{ .failed = true },                                    .{ .tool = "readFile" },           .{ .tool = "exec" },
        .{ .path = "other.html" },                              .{ .path = "folder/poster.html" }, .{ .path = "../poster.html" },
        .{ .path = "/synthetic/fieldnotes-other/poster.html" },
    }) |bad| {
        try turn(&h, bad);
        try closed(&h, 0);
    }
    try revise(&h);
    _ = try opened(&h, 1);
}

test "design preview requires this local acknowledged turn" {
    const Event = enum { failed, pending, remote, withdrawn, other_id, other_device, superseded, no_consent };
    for (std.enums.values(Event)) |event| {
        var h: Harness = undefined;
        try init(&h);
        defer deinit(&h);
        if (event == .other_device) h.a.openChat("b", null);
        const text = if (event == .no_consent) "Do not open poster.html." else prompt;
        const p = try feedback.begin(&h.a, h.a.selected.?, if (event == .other_id) "different" else "mine", text, &.{});
        p.remote = event == .remote;
        p.withdrawn = event == .withdrawn;
        if (event != .pending) p.onReply(1, if (event == .failed) .{ .err = "Synthetic rejection" } else .{ .ok = .null });
        if (event == .superseded) {
            try turn(&h, .{ .tool = "readFile" });
            try turn(&h, .{ .id = "other", .after = "answer", .reply = "new-answer" });
        } else try turn(&h, .{ .text = text });
        try closed(&h, 0);
    }
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    _ = try opened(&h, 1);
}

test "design preview ignores reset replay and expires ten minutes after sending" {
    const Event = enum { reset, expired, switch_back, disconnect, fresh };
    for (std.enums.values(Event)) |event| {
        var h: Harness = undefined;
        try init(&h);
        defer deinit(&h);
        const start = h.a.now;
        try accept(&h, "mine", prompt);
        switch (event) {
            .reset => {},
            .expired, .fresh => {
                h.a.now = start + @as(f64, if (event == .expired) 600 else 599.999);
                h.t.time = h.a.now;
            },
            .switch_back => {
                h.a.openChat("b", null);
                h.a.openChat("a", null);
            },
            .disconnect => @import("app_previews.zig").disconnected(&h.a),
        }
        try turn(&h, .{ .reset = event == .reset });
        if (event == .fresh) {
            _ = try opened(&h, 1);
        } else {
            try closed(&h, 0);
            try frame(&h, .{ .count = 2 });
            try closed(&h, 0);
        }
    }
}

test "design preview refreshes only a visible poster on an ordinary follow-up" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    const b = try opened(&h, 1);
    b.viewport = .tablet;
    const change = "Make the headline blue.";
    try accept(&h, "blue", change);
    try turn(&h, .{ .id = "blue", .after = "answer", .reply = "color", .text = change, .tool = "editFile", .resolved = false });
    try testing.expect(b == try opened(&h, 1));
    try turn(&h, .{ .id = "blue", .after = "answer", .reply = "color", .text = change, .tool = "editFile" });
    try testing.expect(b == try opened(&h, 2));
    try testing.expectEqual(.tablet, b.viewport);
    try frame(&h, .{ .count = 4 });
    try testing.expect(b == try opened(&h, 2));
    @import("app_panels.zig").closeTab(&h.a, h.a.panels.active);
    const again = "Make the headline orange.";
    try accept(&h, "orange", again);
    try turn(&h, .{ .id = "orange", .after = "color", .reply = "done", .text = again, .tool = "editFile" });
    try closed(&h, 2);
}

test "design preview skips an edit that finishes while its panel is hidden" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    const b = try opened(&h, 1);

    const change = "Set the title in bold.";
    try accept(&h, "bold", change);
    @import("app_panels.zig").toggleHost(&h.a);
    try turn(&h, .{ .id = "bold", .after = "answer", .reply = "update", .text = change, .tool = "editFile" });
    try testing.expect(!h.a.panels.host_open);
    try testing.expectEqual(1, calls);

    @import("app_panels.zig").toggleHost(&h.a);
    try frame(&h, .{ .count = 4 });
    try testing.expect(b == try opened(&h, 1));
}

test "design preview opens the Orchard card only after the requested index.html is written" {
    const orchard = "Simplify it to a single small editorial card. Write index.html now in Orchard with the file write tool. Under 35 lines. Cream, olive, serif headline, a large pear and 7 selectable dates. Self-contained. No other files, installs, network or shell. Then preview index.html in the built-in browser.";
    for ([_][]const u8{
        "Do not then preview index.html.",
        "Never\nthen preview index.html.",
        "Then do not preview index.html.",
        "Then preview ../index.html.",
        "Then preview index.html and poster.html.",
    }) |text| try testing.expect(preview.requestedFile(text) == null);
    try testing.expectEqualStrings("index.html", preview.requestedFile(orchard) orelse return error.MissingDesignRequest);

    const Card = struct {
        fn resolve(a: *App, path: []const u8) ![]u8 {
            calls += 1;
            try testing.expectEqualStrings("/synthetic/fieldnotes" ++ std.fs.path.sep_str ++ "index.html", path);
            return a.gpa.dupe(u8, "http://127.0.0.1:7334/00000000000000000000000000000000/index.html");
        }
    };
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    preview.testUrlForFile = Card.resolve;
    try accept(&h, "mine", orchard);
    try turn(&h, .{ .text = orchard, .path = "index.html", .resolved = false });
    try closed(&h, 0);
    try turn(&h, .{ .text = orchard, .path = "index.html" });
    try testing.expectEqual(1, calls);
    try testing.expect(h.a.panels.host_open);
    const tab = h.a.panels.activeTab() orelse return error.MissingDesignTab;
    const b = tab.browser orelse return error.MissingDesignBrowser;
    try testing.expect(b.isLocalPreview() and b.usesEmbeddedWebView());
    try testing.expect(h.t.hasText("index.html"));
}

test "design preview distinguishes a wrapped refusal from a new command" {
    try testing.expectEqualStrings("poster.html", preview.requestedFile("Finish the poster.\nOpen poster.html.") orelse return error.MissingDesignRequest);
    for ([_][]const u8{
        "Do not\nopen poster.html.",
        "Never\r\n  preview poster.html.",
    }) |text| try testing.expect(preview.requestedFile(text) == null);
}

test "design preview reports an unreadable file just once" {
    const Denied = struct {
        fn resolve(_: *App, _: []const u8) ![]u8 {
            calls += 1;
            return error.AccessDenied;
        }
    };
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    preview.testUrlForFile = Denied.resolve;
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    try closed(&h, 1);
    try testing.expectEqualStrings("Couldn't preview the HTML file. Check that the file exists in the project folder.", h.a.notice[0..h.a.notice_len]);
    try frame(&h, .{ .count = 2 });
    try closed(&h, 1);
}

test "design preview opens the matching source and drops its association on navigation" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    const b = try opened(&h, 1);
    h.t.settle(1);
    const r = for (h.t.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, "View source")) break h.t.ctx.node(item.node_index).rect;
    } else return error.MissingViewSource;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(1);
    const tab = h.a.panels.activeTab() orelse return error.MissingSource;
    try testing.expectEqual(.file, tab.kind);
    try testing.expectEqualStrings("poster.html", tab.path);
    try testing.expect(!tab.editor.?.preview);
    try testing.expectEqual(1, h.a.panels.tabs.items.len);
    b.navigate("http://127.0.0.1:7334/other");
    try testing.expect(b.design_path == null);
}

test "design preview reloads the changed poster in the same zoomed WebKit view" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    const nanoui = @import("nanoui");
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    _ = objc.msg(objc.Object, objc.class("NSApplication"), "sharedApplication", .{});
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(home);
    try tmp.dir.createDirPath(testing.io, ".graff/views");
    const id = "0123456789abcdef0123456789abcdef";
    const poster = ".graff/views/" ++ id ++ ".html";
    try tmp.dir.writeFile(testing.io, .{ .sub_path = poster, .data = "<!doctype html><title>Orange</title><h1 style='color:orange'>07</h1>" });
    const parent = objc.msg(objc.Object, objc.alloc("NSView"), "initWithFrame:", .{objc.CGRect{ .size = .{ .width = 520, .height = 600 } }});
    defer objc.release(parent);
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    const b = try opened(&h, 1);
    const Probe = struct {
        fn changed(_: *anyopaque) void {}
    };
    // The app's local HTML scheme exercises WebKit without a network listener.
    const n = try @import("browser_native.zig").Native.create(testing.allocator, testing.io, home, .{ .ctx = b, .changed = Probe.changed });
    b.native = n;
    n.mount(parent, .{ .x = 0, .y = 72, .w = 520, .h = 528 });
    n.navigate("graff-view://html/" ++ id);
    for (0..100) |_| {
        if (std.mem.eql(u8, "Orange", n.title())) break;
        nanoui.runFor(0.05);
    }
    try testing.expectEqualStrings("Orange", n.title());
    b.applyZoom(.in);
    const zoom = n.pageZoom();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = poster, .data = "<!doctype html><title>Cobalt</title><h1 style='color:#1642df'>07</h1>" });
    try accept(&h, "blue", "Make the headline blue.");
    try turn(&h, .{ .id = "blue", .after = "answer", .reply = "color", .tool = "editFile", .text = "Make the headline blue." });
    for (0..100) |_| {
        if (std.mem.eql(u8, "Cobalt", n.title())) break;
        nanoui.runFor(0.05);
    }
    try testing.expectEqualStrings("Cobalt", n.title());
    try testing.expect(zoom > 1 and zoom == n.pageZoom());
    try testing.expect(b.native == n);

    // A clean round trip must keep even transient page state.
    try fileReplies(&h, "poster.html");
    const loads = b.loads;
    preview.viewSource(&h.a, b);
    pump(&h);
    try h.t.clickText("Preview");
    pump(&h);
    try testing.expect(b == h.a.panels.activeTab().?.browser);
    try testing.expect(b.native == n);
    try testing.expectEqual(loads, b.loads);
    try testing.expectEqualStrings("Cobalt", n.title());
    try testing.expectEqual(zoom, n.pageZoom());
}

fn firstSend(h: *Harness) !*feedback.Pending {
    // App.send begins the pending send before selecting the newly created chat.
    h.a.tabs.setCurrent(null);
    h.a.select(null, "local-project");
    const pending = try feedback.begin(&h.a, "fresh", "mine", prompt, &.{});
    h.a.openChat("fresh", null);
    try testing.expect(h.a.findChat("fresh") == null);
    return pending;
}

fn publishChat(h: *Harness, remote: bool) !void {
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator, if (remote)
        \\[{"id":"fresh","deviceId":"remote","spaceId":"remote-project","archived":false}]
    else
        \\[{"id":"fresh","deviceId":"local","spaceId":"local-project","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
}

test "design preview waits for a fresh chat and a live write after the initial snapshot" {
    const Snapshot = enum { none, empty, writing };
    for (std.enums.values(Snapshot)) |snapshot| {
        var h: Harness = undefined;
        try init(&h);
        defer deinit(&h);
        const pending = try firstSend(&h);
        if (snapshot == .writing) try publishChat(&h, false);
        pending.onReply(1, .{ .ok = .null });
        switch (snapshot) {
            .none => {},
            .empty => try frame(&h, .{ .reset = [_]std.json.Value{} }),
            .writing => try turn(&h, .{ .reset = true, .resolved = false }),
        }
        try closed(&h, 0);
        if (snapshot != .writing) try publishChat(&h, false);
        try turn(&h, .{ .resolved = false });
        try closed(&h, 0);
        try turn(&h, .{});
        try testing.expectEqual(1, calls);
        const b = (h.a.panels.activeTab() orelse return error.MissingDesignTab).browser orelse return error.MissingDesignBrowser;
        try testing.expectEqualStrings("fresh", b.parent);
        try testing.expectEqualStrings(native_file, b.design_path orelse return error.MissingDesignPath);
    }
}

test "design preview rejects a late first acknowledgment after leaving the new chat" {
    const Event = enum { remote, unrelated, expired, switched };
    for (std.enums.values(Event)) |event| {
        var h: Harness = undefined;
        try init(&h);
        defer deinit(&h);
        const pending = try firstSend(&h);
        if (event == .switched) {
            h.a.openChat("a", null);
            h.a.openChat("fresh", null);
        }
        if (event == .expired) {
            h.a.now += 600;
            h.t.time = h.a.now;
        }
        try publishChat(&h, event == .remote);
        pending.onReply(1, .{ .ok = .null });
        try turn(&h, .{ .id = if (event == .unrelated) "someone-else" else "mine" });
        try closed(&h, 0);
    }
}

fn fileReplies(h: *Harness, path: []const u8) !void {
    const source = try std.json.Stringify.valueAlloc(testing.allocator, .{ .ReadWorkspaceFile = .{
        .checkoutId = "synthetic-checkout",
        .path = path,
        .text = "<h1>07</h1>",
        .contentHash = "original",
        .size = 11,
        .encoding = "utf8",
        .lineEnding = "lf",
        .truncated = false,
    }, .WriteWorkspaceFile = .{ .status = "written", .file = .{ .path = path, .contentHash = "saved" } } }, .{});
    defer testing.allocator.free(source);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, source, .{});
    h.a.engine.hold = false;
}

fn openEditor(h: *Harness, path: []const u8) !*Editor {
    try fileReplies(h, path);
    @import("app_files.zig").openFile(&h.a, path);
    _ = h.a.engine.pump();
    h.t.settle(1);
    const e = (h.a.panels.activeTab() orelse return error.MissingSource).editor orelse return error.MissingEditor;
    try testing.expect(e.editable and !e.preview and !e.dirty());
    return e;
}

test "design preview switches directly from clean HTML source and reuses the browser on edits" {
    const Case = enum { dirty, remote, nested, svg, clean };
    for (std.enums.values(Case)) |case| {
        var h: Harness = undefined;
        try init(&h);
        defer deinit(&h);
        if (case == .remote) h.a.openChat("b", null);
        const e = try openEditor(&h, switch (case) {
            .nested => "sub/poster.html",
            .svg => "poster.svg",
            else => "poster.html",
        });
        if (case == .dirty) {
            e.buffer.set("unsaved");
            e.changed();
            h.t.settle(0.1);
        }
        try h.t.clickText("Preview");
        h.t.settle(1);
        if (case != .clean) {
            try testing.expectEqual(0, calls);
            try testing.expect(h.a.panels.pending_browser == null);
            try testing.expectEqual(1, h.a.panels.tabs.items.len);
            try testing.expect(h.a.panels.activeTab().?.editor == e);
            if (case == .dirty) try testing.expectEqualStrings("unsaved", e.buffer.text());
            continue;
        }
        try testing.expect(!h.t.hasText("Open live preview"));
        try testing.expectEqual(1, calls);
        try testing.expectEqual(1, h.a.panels.tabs.items.len);
        const b = h.a.panels.activeTab().?.browser orelse return error.MissingDesignBrowser;
        try testing.expectEqualStrings(native_file, b.design_path orelse return error.MissingDesignPath);
        try testing.expectEqualStrings(url, b.url);
        b.viewport = .tablet;
        const r = for (h.t.ctx.a11y_items.items) |item| {
            if (std.mem.eql(u8, item.label, "View source")) break h.t.ctx.node(item.node_index).rect;
        } else return error.MissingViewSource;
        h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        h.t.settle(1);
        try testing.expect(h.a.panels.activeTab().?.editor == e and !e.preview);
        try h.t.clickText("Preview");
        h.t.settle(1);
        try testing.expect(h.a.panels.activeTab().?.browser == b);
        const before = calls;
        const change = "Set the title in blue.";
        try accept(&h, "mine", change);
        try turn(&h, .{ .text = change, .tool = "editFile" });
        try testing.expectEqual(before + 1, calls);
        try testing.expectEqual(1, h.a.panels.tabs.items.len);
        try testing.expect(h.a.panels.activeTab().?.browser == b);
        try testing.expectEqual(.tablet, b.viewport);
    }
}

fn showMessage(h: *Harness, role: []const u8, text: []const u8) !void {
    try frame(h, .{ .reset = .{.{ .id = "message", .role = role, .status = "complete", .parts = .{.{ .id = "body", .kind = "text", .text = text }} }} });
}

test "design preview offers Preview on a project HTML link in the local chat only" {
    const Case = struct { destination: []const u8, remote: bool = false, eligible: bool = false };
    for ([_]Case{
        .{ .destination = "poster.html", .remote = true },
        .{ .destination = "poster.md" },
        .{ .destination = "sub/poster.html" },
        .{ .destination = "../poster.html" },
        .{ .destination = "/synthetic/fieldnotes-other/poster.html" },
        .{ .destination = "poster.html", .eligible = true },
        .{ .destination = file, .eligible = true },
        .{ .destination = "file:///synthetic/fieldnotes/%70oster.html", .eligible = true },
    }) |case| {
        var h: Harness = undefined;
        try init(&h);
        defer deinit(&h);
        if (case.remote) h.a.openChat("b", null);
        const text = try std.fmt.allocPrint(testing.allocator, "[Poster]({s})", .{case.destination});
        defer testing.allocator.free(text);
        try showMessage(&h, "assistant", text);
        const r = h.t.findText("Poster") orelse return error.MissingPosterLink;
        h.t.rightClick(r.x + 8, r.y + r.h / 2);
        h.t.settle(0.2);
        try closed(&h, 0);
        try testing.expect(h.t.hasText("Open file") and h.t.hasText("Copy file path"));
        try testing.expectEqual(case.eligible, h.t.hasText("Preview"));
        if (case.eligible) {
            try h.t.clickText("Preview");
            h.t.settle(1);
            _ = try opened(&h, 1);
        }
    }
}

test "design preview renders a standalone assistant browser completion as a caption" {
    const title = "Checked built-in browser access";
    const directive = "::browser-complete{title=\"" ++ title ++ "\"}";
    for ([_]struct { role: []const u8 = "assistant", text: []const u8, literal: bool = true }{
        .{ .role = "user", .text = directive },
        .{ .text = "```\n" ++ directive ++ "\n```" },
        .{ .text = "Example " ++ directive },
        .{ .text = directive, .literal = false },
    }) |case| {
        var h: Harness = undefined;
        try init(&h);
        defer deinit(&h);
        try showMessage(&h, case.role, case.text);
        try testing.expectEqual(case.literal, h.t.containsText("::browser-complete"));
        if (!case.literal) try testing.expect(h.t.containsText(title));
        try testing.expectEqualStrings(case.text, h.a.transcript.entries.items[0].parts.items[0].text.items);
    }
}

test "design preview refreshes a second edit in the same response only once" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    try accept(&h, "mine", prompt);
    try turn(&h, .{});
    const b = try opened(&h, 1);
    b.viewport = .mobile;
    const edit = .{ .upsert = .{.{ .after = "answer", .entry = .{ .id = "spacing", .role = "assistant", .status = "complete", .parts = .{.{
        .id = "second-write",
        .kind = "tool",
        .resolved = true,
        .call = .{ .kind = "editFile", .path = file },
    }} } }} };
    try frame(&h, edit);
    try testing.expect(b == try opened(&h, 2));
    try frame(&h, edit);
    try frame(&h, .{ .count = 3 });
    try testing.expect(b == try opened(&h, 2));
    try testing.expectEqual(.mobile, b.viewport);
}

test "design preview ignores a completed write in a fresh chat snapshot after acknowledgment" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    const pending = try firstSend(&h);
    try publishChat(&h, false);
    pending.onReply(1, .{ .ok = .null });
    try turn(&h, .{ .reset = true });
    try closed(&h, 0);
    try frame(&h, .{ .count = 2 });
    try closed(&h, 0);
}

test "design preview keeps malformed caption text literal and preserves RTL titles" {
    const caption = @import("browser_caption.zig");
    const prefix = "::browser-complete{title=\"";
    const suffix = "\"}";
    inline for ([_][]const u8{
        "",
        "  ",
        "First\" and \"second",
        "First\nsecond",
        "First\rsecond",
    }) |title| {
        try testing.expect(caption.title(prefix ++ title ++ suffix) == null);
    }
    const rtl = "تم فحص المتصفح";
    try testing.expectEqualStrings(rtl, caption.title(prefix ++ rtl ++ suffix) orelse return error.MissingCaption);
}

test "design preview ignores a completed write in a fresh chat snapshot before acknowledgment" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    const pending = try firstSend(&h);
    try publishChat(&h, false);
    try turn(&h, .{ .reset = true });
    try closed(&h, 0);
    pending.onReply(1, .{ .ok = .null });
    try frame(&h, .{ .count = 2 });
    try closed(&h, 0);
}

test "design preview shows revised source in the retained editor after a chat edit" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    const e = try openEditor(&h, "poster.html");
    try testing.expectEqualStrings("<h1>07</h1>", e.buffer.text());
    try h.t.clickText("Preview");
    h.t.settle(1);
    const b = h.a.panels.activeTab().?.browser orelse return error.MissingDesignBrowser;
    try accept(&h, "mine", change_headline);
    updateDisk(&h);
    try turn(&h, .{ .text = change_headline, .tool = "editFile" });
    try testing.expectEqual(2, calls);
    try testing.expect(h.a.panels.activeTab().?.browser == b);
    preview.viewSource(&h.a, b);
    _ = h.a.engine.pump();
    h.t.settle(1);
    try testing.expect(h.a.panels.activeTab().?.editor == e);
    try testing.expectEqualStrings(revised_headline, e.buffer.text());
    try testing.expect(!e.dirty());
}

test "design preview captions an assistant status paragraph without losing the following file link" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    const title = "Checked the browser connection";
    const text = "::browser-complete{title=\"" ++ title ++ "\"}\n\nCreated [poster.html](./poster.html).";
    try showMessage(&h, "assistant", text);
    try testing.expectEqualStrings(text, h.a.transcript.entries.items[0].parts.items[0].text.items);
    try testing.expect(h.t.containsText("Created"));
    try testing.expect(h.t.containsText(title));
    try testing.expect(!h.t.containsText("::browser-complete"));
    // Markdown uses the previous frame's text bounds to place link hit boxes.
    h.t.advance(0.1);
    const r = for (h.t.ctx.a11y_items.items) |item| {
        if (item.role == .link and std.mem.eql(u8, item.label, "poster.html")) {
            try testing.expectEqualStrings("./poster.html", item.value);
            break h.t.ctx.node(item.node_index).rect;
        }
    } else return error.MissingPosterLink;
    h.t.rightClick(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Open file") and h.t.hasText("Preview"));
    try closed(&h, 0);
}

const Editor = @import("app_file_editor.zig").Editor;
const panels = @import("app_panels.zig");
const Pair = struct { page: *@import("app_browser.zig").Browser, editor: *Editor };
const change_headline = "Change 07 to 08.";
const revised_headline = "<h1>08</h1>";

fn pump(h: *Harness) void {
    _ = h.a.engine.pump();
    h.t.settle(1);
}

fn sourceOfMobilePreview(h: *Harness) !Pair {
    try accept(h, "mine", prompt);
    try turn(h, .{});
    const page = try opened(h, 1);
    try h.t.clickText("390");
    h.t.settle(1);
    try fileReplies(h, "poster.html");
    preview.viewSource(&h.a, page);
    pump(h);
    const e = h.a.panels.activeTab().?.editor orelse return error.MissingEditor;
    try testing.expect(e.editable and !e.preview and !e.dirty());
    try testing.expectEqualStrings("<h1>07</h1>", e.buffer.text());
    return .{ .page = page, .editor = e };
}

fn updateDisk(h: *Harness) void {
    const read = h.a.engine.scene.?.value.object.get("ReadWorkspaceFile").?.object;
    read.getPtr("text").?.* = .{ .string = revised_headline };
    read.getPtr("contentHash").?.* = .{ .string = "revised" };
}

fn changeTurn() Turn {
    return .{ .id = "edit", .after = "answer", .reply = "changed", .text = change_headline, .tool = "editFile" };
}

fn fileRequestCount(h: *Harness, method: []const u8) !usize {
    var count: usize = 0;
    for (h.a.engine.sent.items) |request| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, request, .{});
        defer parsed.deinit();
        if (std.mem.eql(u8, parsed.value.object.get("method").?.string, method)) count += 1;
    }
    return count;
}

test "design preview updates visible source once and refreshes the phone only on return" {
    for ([_][]const u8{ "editFile", "writeFile" }) |tool| {
        var h: Harness = undefined;
        try init(&h);
        defer deinit(&h);
        const pair = try sourceOfMobilePreview(&h);
        const loads = pair.page.loads;
        const reads = try fileRequestCount(&h, "ReadWorkspaceFile");
        updateDisk(&h);
        var edit = changeTurn();
        edit.tool = tool;
        edit.path = if (std.mem.eql(u8, tool, "editFile")) file else "./poster.html";
        try accept(&h, edit.id, edit.text);
        try turn(&h, edit);
        pump(&h);
        try frame(&h, .{ .count = 4 });
        pump(&h);
        const e = pair.editor;
        try testing.expectEqualStrings(revised_headline, e.buffer.text());
        try testing.expectEqualStrings("revised", e.hash);
        try testing.expect(e.editable and !e.dirty() and !e.loading);
        try testing.expectEqual(reads + 1, try fileRequestCount(&h, "ReadWorkspaceFile"));
        try testing.expect(h.a.panels.activeTab().?.editor == e and h.t.hasText("Save file"));
        try testing.expectEqual(loads, pair.page.loads);
        try testing.expectEqual(1, calls);
        try h.t.clickText("Preview");
        pump(&h);
        try testing.expectEqual(1, h.a.panels.tabs.items.len);
        try testing.expect(h.a.panels.activeTab().?.browser == pair.page);
        try testing.expectEqual(.mobile, pair.page.viewport);
        try testing.expectEqual(loads + 1, pair.page.loads);
        preview.viewSource(&h.a, pair.page);
        pump(&h);
        try testing.expect(h.a.panels.activeTab().?.editor == e);
        try h.t.clickText("Preview");
        pump(&h);
        try testing.expectEqual(loads + 1, pair.page.loads);
    }
}

test "design preview source ignores unmatched writes and never opens a closed pane" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    const pair = try sourceOfMobilePreview(&h);
    const reads = try fileRequestCount(&h, "ReadWorkspaceFile");
    const loads = pair.page.loads;
    updateDisk(&h);
    try accept(&h, "edit", change_headline);
    for ([_]Turn{
        .{ .id = "edit", .after = "answer", .reply = "changed", .failed = true },
        .{ .id = "edit", .after = "answer", .reply = "changed", .resolved = false },
        .{ .id = "edit", .after = "answer", .reply = "changed", .path = "elsewhere/poster.html" },
        .{ .id = "edit", .after = "answer", .reply = "changed", .path = "../poster.html" },
        .{ .id = "edit", .after = "answer", .reply = "changed", .tool = "readFile" },
    }) |ignored| {
        try turn(&h, ignored);
        pump(&h);
        try testing.expectEqual(reads, try fileRequestCount(&h, "ReadWorkspaceFile"));
        try testing.expectEqualStrings("<h1>07</h1>", pair.editor.buffer.text());
    }
    panels.toggleHost(&h.a);
    try turn(&h, changeTurn());
    pump(&h);
    try testing.expect(!h.a.panels.host_open);
    try testing.expectEqual(reads, try fileRequestCount(&h, "ReadWorkspaceFile"));
    try testing.expectEqual(loads, pair.page.loads);
    try testing.expectEqual(1, calls);
    try testing.expectEqual(1, h.a.panels.tabs.items.len);
}

fn captureComparison(h: *Harness, stage: []const u8) !void {
    const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
    for ([_]bool{ false, true }) |dark| {
        h.a.dark = dark;
        for ([_]bool{ false, true }) |full| {
            h.a.setFullScreen(full);
            h.t.settle(1);
            var path: [1024]u8 = undefined;
            try h.t.screenshot(try std.fmt.bufPrint(&path, "{s}/{s}-{s}-{s}.png", .{
                std.mem.span(dir), stage, if (dark) "dark" else "light", if (full) "fullscreen" else "window",
            }));
        }
    }
    h.a.dark = false;
    h.a.setFullScreen(false);
    h.t.settle(1);
}

test "design preview source protects a draft and compares the changed file without saving" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    const pair = try sourceOfMobilePreview(&h);
    const e = pair.editor;
    h.a.settings.set(.files_autosave_enabled, true);
    const draft = "<h1>My draft</h1>";
    e.buffer.set(draft);
    e.changed();
    updateDisk(&h);
    try accept(&h, "edit", change_headline);
    try turn(&h, changeTurn());
    pump(&h);
    _ = @import("app_file_editor.zig").tick(&h.a, h.a.now + 5);
    try testing.expectEqualStrings(draft, e.buffer.text());
    try testing.expect(h.t.containsText("changed on disk"));
    try testing.expect(h.t.hasText("Compare"));
    try captureComparison(&h, "draft");
    try h.t.clickText("Compare");
    pump(&h);
    try testing.expect(h.t.containsText(revised_headline));
    try captureComparison(&h, "compare");
    try h.t.clickText("Hide comparison");
    pump(&h);
    try testing.expect(!h.t.containsText(revised_headline));
    try testing.expect(h.t.hasText("Compare"));
    try testing.expectEqualStrings(draft, e.buffer.text());
    try testing.expectEqualStrings("original", e.hash);
    try testing.expect(e.dirty());
    try testing.expectEqual(0, try fileRequestCount(&h, "WriteWorkspaceFile"));
    try testing.expectEqual(1, calls);
    try testing.expectEqual(1, h.a.panels.tabs.items.len);
}

test "design preview source preserves marked input on a live edit" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    const pair = try sourceOfMobilePreview(&h);
    const e = pair.editor;
    try testing.expect(e.focused);
    h.t.textOps(&.{.{ .set_marked = .{ .text = "ni", .sel_start = 2, .sel_len = 0 } }});
    try testing.expect(e.composing);
    const reads = try fileRequestCount(&h, "ReadWorkspaceFile");
    updateDisk(&h);
    try accept(&h, "edit", change_headline);
    try turn(&h, changeTurn());
    pump(&h);
    try testing.expect(e.composing);
    try testing.expectEqual(reads, try fileRequestCount(&h, "ReadWorkspaceFile"));
    try testing.expectEqualStrings("original", e.hash);
    h.t.textOps(&.{.{ .insert = "你" }});
    pump(&h);
    try testing.expect(std.mem.indexOf(u8, e.buffer.text(), "你") != null);
    try testing.expect(e.dirty() and h.t.hasText("Compare"));
    try testing.expectEqual(0, try fileRequestCount(&h, "WriteWorkspaceFile"));
}

test "design preview saves source in place and closes both modes with the dirty guard" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    const pair = try sourceOfMobilePreview(&h);
    const loads = pair.page.loads;
    const e = pair.editor;
    e.buffer.set("<h1>Local draft</h1>");
    e.changed();
    h.t.settle(1);
    panels.closeTab(&h.a, h.a.panels.active);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Cancel"));
    try h.t.clickText("Cancel");
    h.t.settle(1);
    try testing.expectEqualStrings("<h1>Local draft</h1>", e.buffer.text());
    try h.t.clickText("Save file");
    pump(&h);
    try testing.expectEqual(1, try fileRequestCount(&h, "WriteWorkspaceFile"));
    try testing.expectEqualStrings("saved", e.hash);
    try testing.expect(!e.dirty());
    try testing.expectEqual(loads, pair.page.loads);
    try h.t.clickText("Preview");
    pump(&h);
    try testing.expect(h.a.panels.activeTab().?.browser == pair.page);
    try testing.expectEqual(loads + 1, pair.page.loads);
    try testing.expectEqual(.mobile, pair.page.viewport);
    const grants = calls;
    panels.closeTab(&h.a, h.a.panels.active);
    try closed(&h, grants);
}

test "design preview source leaves another active editor alone through a late change" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    const pair = try sourceOfMobilePreview(&h);
    try accept(&h, "edit", change_headline);
    const read = h.a.engine.scene.?.value.object.get("ReadWorkspaceFile").?.object;
    read.getPtr("path").?.* = .{ .string = "notes.txt" };
    @import("app_files.zig").openFile(&h.a, "notes.txt");
    pump(&h);
    const notes = h.a.panels.activeTab().?.editor orelse return error.MissingEditor;
    const reads = try fileRequestCount(&h, "ReadWorkspaceFile");
    const loads = pair.page.loads;
    try turn(&h, changeTurn());
    pump(&h);
    try testing.expect(h.a.panels.activeTab().?.editor == notes);
    try testing.expectEqualStrings("notes.txt", notes.path);
    try testing.expect(notes.editable and !notes.loading);
    try testing.expectEqual(reads, try fileRequestCount(&h, "ReadWorkspaceFile"));
    try testing.expectEqual(loads, pair.page.loads);
    try testing.expectEqual(1, calls);
    try testing.expectEqual(2, h.a.panels.tabs.items.len);
}

test "design preview defers a hidden page or editor update until its tab returns" {
    for ([_]bool{ true, false }) |source| {
        var h: Harness = undefined;
        try init(&h);
        defer deinit(&h);
        const pair = try sourceOfMobilePreview(&h);
        if (!source) {
            try h.t.clickText("Preview");
            pump(&h);
        }
        const grants = calls;
        const reads = try fileRequestCount(&h, "ReadWorkspaceFile");
        const loads = pair.page.loads;
        try accept(&h, "edit", change_headline);
        panels.toggleHost(&h.a);
        updateDisk(&h);
        try turn(&h, changeTurn());
        pump(&h);
        try testing.expect(!h.a.panels.host_open);
        try testing.expectEqual(reads, try fileRequestCount(&h, "ReadWorkspaceFile"));
        try testing.expectEqual(grants, calls);
        try testing.expectEqual(loads, pair.page.loads);

        panels.toggleHost(&h.a);
        pump(&h);
        if (source) {
            try testing.expectEqualStrings(revised_headline, pair.editor.buffer.text());
            try testing.expectEqual(reads + 1, try fileRequestCount(&h, "ReadWorkspaceFile"));
            try testing.expectEqual(loads, pair.page.loads);
            try h.t.clickText("Preview");
            pump(&h);
        } else {
            try testing.expectEqual(reads, try fileRequestCount(&h, "ReadWorkspaceFile"));
        }
        try testing.expectEqual(loads + 1, pair.page.loads);
        try testing.expectEqual(.mobile, pair.page.viewport);
        try frame(&h, .{ .count = 4 });
        pump(&h);
        try testing.expectEqual(loads + 1, pair.page.loads);
    }
}

test "design preview updates a parked source only after leaving another file" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    const pair = try sourceOfMobilePreview(&h);
    const poster = h.a.panels.active;
    try accept(&h, "edit", change_headline);
    const read = h.a.engine.scene.?.value.object.get("ReadWorkspaceFile").?.object;
    read.getPtr("path").?.* = .{ .string = "notes.txt" };
    @import("app_files.zig").openFile(&h.a, "notes.txt");
    pump(&h);
    const reads = try fileRequestCount(&h, "ReadWorkspaceFile");
    read.getPtr("path").?.* = .{ .string = "poster.html" };
    updateDisk(&h);
    try turn(&h, changeTurn());
    pump(&h);
    try testing.expectEqualStrings("notes.txt", h.a.panels.activeTab().?.path);
    try testing.expectEqual(reads, try fileRequestCount(&h, "ReadWorkspaceFile"));
    panels.showTab(&h.a, poster);
    pump(&h);
    try testing.expectEqualStrings(revised_headline, pair.editor.buffer.text());
    try testing.expectEqual(reads + 1, try fileRequestCount(&h, "ReadWorkspaceFile"));
    try testing.expectEqual(1, calls);
}

test "design preview refreshes a poster hidden before the edit was acknowledged" {
    for ([_]bool{ true, false }) |source| {
        var h: Harness = undefined;
        try init(&h);
        defer deinit(&h);
        const pair = try sourceOfMobilePreview(&h);
        if (!source) {
            try h.t.clickText("Preview");
            pump(&h);
        }
        panels.toggleHost(&h.a);
        pump(&h);
        const reads = try fileRequestCount(&h, "ReadWorkspaceFile");
        const loads = pair.page.loads;
        const grants = calls;
        try accept(&h, "edit", change_headline);
        updateDisk(&h);
        try turn(&h, changeTurn());
        pump(&h);
        try testing.expect(!h.a.panels.host_open);
        try testing.expectEqual(reads, try fileRequestCount(&h, "ReadWorkspaceFile"));
        try testing.expectEqual(loads, pair.page.loads);
        try testing.expectEqual(grants, calls);
        panels.toggleHost(&h.a);
        pump(&h);
        if (source) {
            try testing.expectEqualStrings(revised_headline, pair.editor.buffer.text());
            try testing.expectEqual(reads + 1, try fileRequestCount(&h, "ReadWorkspaceFile"));
            try h.t.clickText("Preview");
            pump(&h);
        } else {
            try testing.expectEqual(reads, try fileRequestCount(&h, "ReadWorkspaceFile"));
        }
        try testing.expectEqual(loads + 1, pair.page.loads);
        try testing.expectEqual(.mobile, pair.page.viewport);
        try testing.expectEqual(1, h.a.panels.tabs.items.len);
    }
}

test "design preview keeps newer typing when a save acknowledgement follows a disk change" {
    var h: Harness = undefined;
    try init(&h);
    defer deinit(&h);
    const pair = try sourceOfMobilePreview(&h);
    const e = pair.editor;
    const first = "<h1>09</h1>";
    const latest = "<h1>سوق ١٠ 🌷</h1>";
    h.a.settings.set(.files_autosave_enabled, true);
    e.buffer.set(first);
    e.changed();
    h.a.engine.hold = true;
    const ack = h.a.engine.held.items.len;
    try testing.expect(e.save());
    h.a.engine.hold = false;
    try testing.expect(e.pending != null);
    e.buffer.set(latest);
    e.changed();
    try accept(&h, "edit", change_headline);
    updateDisk(&h);
    try turn(&h, changeTurn());
    pump(&h);
    const before = try fileRequestCount(&h, "ReadWorkspaceFile");
    e.compare();
    try testing.expectEqual(before, try fileRequestCount(&h, "ReadWorkspaceFile"));
    try testing.expect(!e.save());
    try testing.expect(e.pending != null and e.conflict);
    try testing.expectEqualStrings(latest, e.buffer.text());
    try h.a.engine.mux.dispatch(h.a.engine.held.items[ack]);
    _ = @import("app_file_editor.zig").tick(&h.a, h.a.now + 5);
    pump(&h);
    try testing.expect(e.pending == null and e.conflict and e.dirty());
    try testing.expectEqualStrings(first, e.baseline);
    try testing.expectEqualStrings("saved", e.hash);
    try testing.expectEqualStrings(latest, e.buffer.text());
    try h.t.clickText("Compare");
    pump(&h);
    try testing.expect(h.t.containsText(revised_headline));
    try testing.expectEqualStrings(latest, e.buffer.text());
    try testing.expectEqual(1, try fileRequestCount(&h, "WriteWorkspaceFile"));
    try testing.expectEqual(1, h.a.panels.tabs.items.len);
}

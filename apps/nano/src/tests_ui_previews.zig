//! End-to-end UI tests for per-chat Web preview, loopback WKWebView routing
//! and the `WatchPreviews` side-panel / command-palette discovery flow.
const std = @import("std");
const testing = std.testing;
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const app_browser = @import("app_browser.zig");
const app_panels = @import("app_panels.zig");
const app_previews = @import("app_previews.zig");
const pal = @import("palette.zig");
const view_palette = @import("view_palette.zig");
const ux = @import("ux_rules.zig").BrowseConnect;
const Harness = @import("tests_ui_tab_strip.zig").Harness;

const preview_scene =
    \\{
    \\  "WatchPreviews": {
    \\    "$items": [{
    \\      "proxyPort": 7331,
    \\      "remote": false,
    \\      "services": [
    \\        { "id": "svc-vite", "name": "vite", "hostname": "acme-web.localhost", "port": 5173, "projectName": "acme", "harnessOwned": true },
    \\        { "id": "svc-next", "name": "next", "hostname": "", "port": 3000, "projectName": "acme", "harnessOwned": false }
    \\      ]
    \\    }]
    \\  }
    \\}
;

const mac = @import("builtin").os.tag == .macos;
const embedded_browser_label = if (mac)
    "Integrated browser"
else
    "The integrated browser is available on macOS.";

fn initMacChat(h: *Harness) !void {
    if (!mac) return error.SkipZigTest;
    try h.init(true);
}

fn clickWebPreview(h: *Harness) !*app_browser.Browser {
    // The empty side-panel picker can also say “Web preview” after a chat switch.
    const mode = h.a.settings.uiMode();
    const label = for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.y < 0 or r.y + r.h > @import("panel_chrome.zig").header_height) continue;
        if (node.content == .text and std.mem.eql(u8, node.content.text.str, "Web preview")) break r;
    } else return error.MissingWebPreviewButton;
    h.t.click(label.x + label.w / 2, label.y + label.h / 2);
    h.t.settle(1);
    try testing.expectEqual(mode, h.a.settings.uiMode());
    try testing.expect(h.a.panels.host_open);
    const tab = h.a.panels.activeTab() orelse return error.MissingWebPreviewTab;
    try testing.expectEqual(app_panels.TabKind.browser, tab.kind);
    const b = tab.browser orelse return error.MissingWebPreviewBrowser;
    try testing.expect(b.web_preview);
    return b;
}

fn submitAddress(h: *Harness, address: []const u8) void {
    h.t.textOps(&.{.{ .command = .select_all }});
    h.t.typeText(address);
    h.t.key(.enter);
    h.t.settle(1);
}

test "design browser keeps the address private to each chat" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();

    try testing.expect(h.a.settings.uiMode() != .design and !h.a.panels.host_open);
    const first = try clickWebPreview(&h);
    try testing.expectEqualStrings("Web preview", first.title.text());
    try testing.expectEqualStrings("a", first.parent);
    try testing.expect(first.url.len == 0 and first.native == null);
    try testing.expect(h.a.browse_conn == null and !h.t.hasText("Install browse"));
    submitAddress(&h, "localhost:5173/pricing");
    try testing.expectEqualStrings("http://localhost:5173/pricing", first.url);
    try testing.expect(first.isLocalPreview() and first.usesEmbeddedWebView());

    h.a.openChat("b", null);
    h.t.settle(1);
    try testing.expect(!h.t.containsText("localhost:5173/pricing"));
    const second = try clickWebPreview(&h);
    try testing.expect(second != first);
    try testing.expectEqualStrings("b", second.parent);
    try testing.expect(second.url.len == 0 and second.address.text().len == 0);

    h.a.openChat("a", null);
    h.t.settle(1);
    const restored = try clickWebPreview(&h);
    try testing.expect(restored == first);
    try testing.expectEqualStrings("http://localhost:5173/pricing", restored.address.text());
}

test "design browser embeds public sites only by explicit opt-in" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();

    const b = try clickWebPreview(&h);
    const site = "https://studio.example.test/cards";
    for ([_][]const u8{ "http://studio.example.test/", site }) |url| {
        submitAddress(&h, url);
        try testing.expectEqualStrings(url, b.url);
        try testing.expect(b.usesEmbeddedWebView() and h.t.hasText(embedded_browser_label));
        try testing.expect(!b.isLocalPreview() and !h.t.hasText("Inspect"));
        try testing.expect(h.a.browse_conn == null and !h.t.hasText("Open externally"));
    }

    app_browser.openLink(&h.a, "a", site);
    h.t.settle(1);
    const ordinary = (h.a.panels.activeTab() orelse return error.MissingLinkTab).browser orelse return error.MissingLinkBrowser;
    try testing.expectEqualStrings(site, ordinary.url);
    try testing.expect(ordinary != b and !ordinary.usesEmbeddedWebView());
}

test "design browser rejects a non-web address" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();

    const b = try clickWebPreview(&h);
    submitAddress(&h, "file:///synthetic/card.html");
    try testing.expect(h.t.hasText("Only http and https addresses are supported."));
    try testing.expect(b.url.len == 0 and b.native == null and h.a.browse_conn == null);
}

test "design browser launcher resumes the retained page without advertising another site" {
    if (!mac) return error.SkipZigTest;
    const site = try std.json.parseFromSlice(std.json.Value, testing.allocator, local_service, .{});
    defer site.deinit();
    var wrong_ports: usize = 0;
    const resume_hint = "Resume this chat’s web preview";
    var resume_tips: usize = 0;
    var resume_hints: usize = 0;
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        const page = try clickWebPreview(&h);
        submitAddress(&h, "localhost:3000/pricing");
        try h.t.clickText("390");
        h.t.settle(1);
        const loads = page.loads;
        const tabs = h.a.panels.tabs.items.len;
        for ([_]bool{ false, true }) |full| {
            app_browser.hideWebPreview(&h.a);
            h.a.setFullScreen(full);
            h.a.previews.applySnapshot(h.a.gpa, site.value);
            h.t.settle(1);
            try testing.expectEqual(@as(u16, 5173), (app_previews.singleSite(&h.a) orelse return error.MissingSite).port);
            var buttons: usize = 0;
            for (h.t.ctx.a11y_items.items) |item| {
                if (item.role != .button or !std.mem.eql(u8, item.label, "Web preview")) continue;
                if (std.mem.eql(u8, item.hint, resume_hint)) resume_hints += 1;
                buttons += 1;
            }
            try testing.expectEqual(@as(usize, 1), buttons);
            if (h.t.hasText(":5173")) wrong_ports += 1;
            try h.t.hoverText("Web preview");
            h.t.advance(1.2);
            h.t.settle(1);
            if (std.mem.eql(u8, h.t.tooltipText() orelse "", resume_hint)) resume_tips += 1;
            if (std.c.getenv("NANO_SNAP_DIR")) |dir| {
                var path: [1024]u8 = undefined;
                try h.t.screenshot(try std.fmt.bufPrint(&path, "{s}/resume-{s}-{s}.png", .{
                    std.mem.span(dir), if (dark) "dark" else "light", if (full) "fullscreen" else "window",
                }));
            }
            try h.t.clickText("Web preview");
            h.t.settle(1);
            try testing.expectEqual(page, app_browser.activeWebPreview(&h.a).?);
            try testing.expectEqualStrings("http://localhost:3000/pricing", page.url);
            try testing.expectEqual(app_browser.Viewport.mobile, page.viewport);
            try testing.expectEqual(loads, page.loads);
            try testing.expectEqual(tabs, h.a.panels.tabs.items.len);
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong_ports);
    try testing.expectEqual(@as(usize, 4), resume_tips);
    try testing.expectEqual(@as(usize, 4), resume_hints);
}

test "design browser opens a chosen service in place and returns without reloading" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();
    h.a.engine.state = .connected;
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, preview_scene, .{});
    app_previews.sync(&h.a);
    _ = h.a.engine.pump();
    h.t.settle(1);

    const b = try clickWebPreview(&h);
    const tabs = h.a.panels.tabs.items.len;
    try testing.expect(b.url.len == 0 and b.native == null);
    try testing.expect(h.t.hasText("next"));
    try h.t.clickText("vite");
    h.t.settle(1);
    try testing.expect(h.a.panels.activeTab().?.browser == b);
    try testing.expectEqualStrings("http://acme-web.localhost:7331/", b.url);
    try testing.expect(b.isLocalPreview() and b.usesEmbeddedWebView());
    try testing.expect(h.t.hasText("Inspect"));
    try h.t.clickText("390");
    h.t.settle(1);
    try testing.expectEqual(app_browser.Viewport.mobile, b.viewport);
    const loads = b.loads;
    app_panels.toggleHost(&h.a);
    h.t.settle(1);
    try testing.expect(!h.a.panels.host_open);

    const resumed = try clickWebPreview(&h);
    try testing.expect(resumed == b);
    try testing.expectEqual(tabs, h.a.panels.tabs.items.len);
    try testing.expectEqualStrings("http://acme-web.localhost:7331/", resumed.url);
    try testing.expectEqual(app_browser.Viewport.mobile, resumed.viewport);
    try testing.expectEqual(loads, resumed.loads);
}

test "loopback URLs render in embedded WKWebView while public URLs stay on browse.app" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    // Open a local dev server inside the side-panel browser.
    app_browser.openInternalLink(&h.a, "a", "http://localhost:5173/");
    h.t.settle(1);
    const local_tab = h.a.panels.activeTab() orelse return error.MissingLocalTab;
    const local_browser = local_tab.browser orelse return error.MissingLocalBrowser;
    try testing.expectEqual(ux.BrowserRoute.local_preview, ux.routeUrl(local_browser.url));
    try testing.expect(local_browser.usesEmbeddedWebView());
    try testing.expect(h.t.hasText(embedded_browser_label));
    try testing.expect(!h.t.hasText("Open externally"));

    // Navigate the same tab to a public website: must route to browse.app, never local WKWebView.
    local_browser.navigate("https://github.com/justrach/nanoharness");
    h.t.settle(1);
    try testing.expectEqual(ux.BrowserRoute.external_browse, ux.routeUrl(local_browser.url));
    try testing.expect(!local_browser.usesEmbeddedWebView());
    try testing.expect(!h.t.hasText(embedded_browser_label));
    try testing.expect(h.t.hasText("Open externally") or h.t.hasText("Open in browse"));
}

test "clicking a localhost transcript link opens embedded loopback WKWebView directly" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    var external_opens: usize = 0;
    const Counter = struct {
        var count: *usize = undefined;
        fn open(_: []const u8) bool {
            count.* += 1;
            return true;
        }
    };
    Counter.count = &external_opens;
    const saved = app_browser.open_external_url;
    defer app_browser.open_external_url = saved;
    app_browser.open_external_url = Counter.open;

    app_browser.openLink(&h.a, "a", "http://127.0.0.1:3000/dashboard");
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), external_opens);
    const tab = h.a.panels.activeTab() orelse return error.MissingLoopbackTab;
    try testing.expectEqual(app_panels.TabKind.browser, tab.kind);
    try testing.expect(tab.browser.?.usesEmbeddedWebView());
    try testing.expectEqualStrings("http://127.0.0.1:3000/dashboard", tab.browser.?.url);
}

test "WatchPreviews populates the side-panel picker and opens an embedded preview" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    h.a.engine.state = .connected;
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, preview_scene, .{});
    app_previews.sync(&h.a);
    _ = h.a.engine.pump();
    h.t.settle(1);

    // WatchPreviews snapshot arrived and sorted services by port (3000 before 5173).
    try testing.expectEqual(@as(usize, 2), h.a.previews.services.len);
    try testing.expectEqualStrings("next", h.a.previews.services[0].name);
    try testing.expectEqualStrings("http://localhost:3000", h.a.previews.services[0].url);
    try testing.expectEqualStrings("vite", h.a.previews.services[1].name);
    try testing.expectEqualStrings("http://acme-web.localhost:7331", h.a.previews.services[1].url);

    // Reconnect re-subscribes WatchPreviews for the same selected chat.
    const sent_before = h.a.engine.sent.items.len;
    app_previews.disconnected(&h.a);
    app_previews.sync(&h.a);
    _ = h.a.engine.pump();
    try testing.expect(h.a.engine.sent.items.len > sent_before);
    try testing.expectEqual(@as(usize, 2), h.a.previews.services.len);

    // Open the empty side-panel picker and check both discovered services.
    app_panels.toggleHost(&h.a);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Live previews"));
    try testing.expect(h.t.hasText("next · :3000"));
    try testing.expect(h.t.hasText("vite · :5173"));

    // Click the discovered Vite preview: opens embedded loopback WKWebView directly.
    try h.t.clickText("vite · :5173");
    h.t.settle(1);
    const btab = h.a.panels.activeTab() orelse return error.MissingPreviewTab;
    try testing.expectEqual(app_panels.TabKind.browser, btab.kind);
    try testing.expect(btab.browser.?.usesEmbeddedWebView());
    try testing.expectEqualStrings("http://acme-web.localhost:7331/", btab.browser.?.url);
    try testing.expect(h.t.hasText(embedded_browser_label));
    try testing.expect(!h.t.hasText("Open externally"));

    // Re-opening the same preview reuses the existing tab instead of duplicating it.
    const tabs_before = h.a.panels.tabs.items.len;
    app_previews.openService(&h.a, 1);
    try testing.expectEqual(tabs_before, h.a.panels.tabs.items.len);
}

test "command palette surfaces Open live preview only when a dev server is active" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    // Without active previews, Open live preview stays absent from the palette.
    const none = try view_palette.entries(&h.a, testing.allocator, "preview");
    defer testing.allocator.free(none);
    for (none) |e| try testing.expect(e != .open_preview);

    // Populate a snapshot directly and verify command palette entry & activation.
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{ "proxyPort": 7331, "services": [{ "id": "s1", "name": "astro", "port": 4321 }] }
    , .{});
    defer parsed.deinit();
    h.a.previews.applySnapshot(h.a.gpa, parsed.value);

    const idle = try view_palette.entries(&h.a, testing.allocator, "");
    defer testing.allocator.free(idle);
    var found_idle = false;
    for (idle) |e| if (e == .open_preview) {
        found_idle = true;
    };
    try testing.expect(found_idle);

    const matched = try view_palette.entries(&h.a, testing.allocator, "live preview");
    defer testing.allocator.free(matched);
    try testing.expect(matched.len > 0);
    try testing.expectEqual(pal.Entry.open_preview, matched[0]);

    view_palette.activate(&h.a, .open_preview);
    h.t.settle(1);
    const tab = h.a.panels.activeTab() orelse return error.MissingActivatedPreview;
    try testing.expectEqual(app_panels.TabKind.browser, tab.kind);
    try testing.expectEqualStrings("http://localhost:4321/", tab.browser.?.url);
    try testing.expect(tab.browser.?.usesEmbeddedWebView());
}

test "topbar opens a single live preview in one click" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    try testing.expect(!app_previews.topbarVisible(&h.a));

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{ "proxyPort": 7331, "services": [{ "id": "s1", "name": "next", "port": 3000 }] }
    , .{});
    defer parsed.deinit();
    h.a.previews.applySnapshot(h.a.gpa, parsed.value);
    h.t.settle(1);

    try testing.expect(app_previews.topbarVisible(&h.a));
    try testing.expect(h.t.hasText(":3000"));
    if (mac) {
        const b = try clickWebPreview(&h);
        try testing.expect(b.isLocalPreview() and h.t.hasText("Inspect"));
        try testing.expect(h.t.hasText(embedded_browser_label) and h.a.browse_conn == null);
    } else {
        try h.t.clickText(":3000");
        h.t.settle(1);
    }

    const tab = h.a.panels.activeTab() orelse return error.MissingTopbarPreviewTab;
    try testing.expectEqual(app_panels.TabKind.browser, tab.kind);
    try testing.expectEqualStrings("http://localhost:3000/", tab.browser.?.url);
    try testing.expect(tab.browser.?.usesEmbeddedWebView());
}

test "design browser: the drawn page matches the native viewport and fits its controls" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();
    const b = try clickWebPreview(&h);
    submitAddress(&h, "localhost:5173");
    try h.t.clickText("1440");
    for ([_]f32{ 1440, 914, 710, 1200 }) |width| {
        h.t.resize(width, 880);
        h.t.settle(1);
        const body = h.t.ctx.rects.get(b.body_node) orelse return error.MissingPreviewBody;
        const page = for (h.t.ctx.nodes.items) |node| {
            if (node.content == .text and std.mem.eql(u8, node.content.text.str, embedded_browser_label)) break h.t.ctx.node(node.parent).rect;
        } else return error.MissingPreviewPage;
        const mounted = app_browser.viewportRect(body, .desktop);
        try testing.expectApproxEqAbs(mounted.x, page.x, 0.5);
        try testing.expectApproxEqAbs(mounted.w, page.w, 0.5);
        try testing.expectApproxEqAbs(mounted.h, page.h, 0.5);
        try testing.expect(page.h > 650);
        for ([_][]const u8{ "Fill preview pane", "Desktop, 1440 pixels", "Tablet, 768 pixels", "Phone, 390 pixels", "Annotate", "Inspect" }) |label| {
            const r = for (h.t.ctx.a11y_items.items) |item| {
                if (std.mem.eql(u8, item.label, label)) break h.t.ctx.node(item.node_index).rect;
            } else return error.MissingPreviewControl;
            try testing.expect(r.x >= body.x - 0.5 and r.x + r.w <= body.x + body.w + 0.5);
            try testing.expect(r.w >= 32 and r.h >= 32);
        }
    }
}

fn widthField(h: *Harness) !ui.access.Element {
    var elements: std.ArrayList(ui.access.Element) = .empty;
    try ui.access.tree(&h.t.ctx, h.t.ctx.alloc(), &elements);
    for (elements.items) |item| {
        if (item.role == .text_field and std.mem.eql(u8, item.label, "Preview width in CSS pixels")) return item;
    }
    return error.MissingPreviewWidthField;
}

fn enterWidth(h: *Harness, width: []const u8) !void {
    const field = (try widthField(h)).rect;
    h.t.click(field.x + field.w / 2, field.y + field.h / 2);
    h.t.textOps(&.{.{ .command = .select_all }});
    h.t.typeText(width);
    h.t.key(.enter);
    h.t.settle(1);
}

test "design browser: custom width snapshots" {
    if (!mac) return error.SkipZigTest;
    const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        _ = try clickWebPreview(&h);
        submitAddress(&h, "localhost:5173/pricing");
        for ([_]bool{ false, true }) |full| {
            h.a.setFullScreen(full);
            h.t.settle(1);
            for ([_][]const u8{ "412", "390", "0" }) |width| {
                if (std.mem.eql(u8, width, "390")) try h.t.clickText(width) else try enterWidth(&h, width);
                h.t.move(0, 0);
                h.t.settle(1);
                var path: [1024]u8 = undefined;
                try h.t.screenshot(try std.fmt.bufPrint(&path, "{s}/width-{s}-{s}-{s}.png", .{
                    std.mem.span(dir), if (dark) "dark" else "light", if (full) "fullscreen" else "window", width,
                }));
            }
        }
    }
}

test "design browser: custom width remains editable and accessible after Return" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();
    const b = try clickWebPreview(&h);
    submitAddress(&h, "localhost:5173/pricing");
    try enterWidth(&h, "412");
    try testing.expectEqual(@as(?f32, 412), b.viewport.widthPx());
    const item = try widthField(&h);
    try testing.expect(!item.selected);
    try testing.expectEqualStrings("412", item.value);
    const access = &h.t.ctx.access;
    try testing.expectEqualStrings("Preview width 412 pixels.", access.announcement[0..access.announcement_len]);
    const field = item.rect;
    h.t.click(field.x + field.w / 2, field.y + field.h / 2);
    try testing.expectEqualStrings("412", (try widthField(&h)).value);
    h.t.typeText("840");
    h.t.key(.enter);
    h.t.settle(1);
    try testing.expectEqualStrings("840", (try widthField(&h)).value);
    try testing.expectEqual(@as(?f32, 840), b.viewport.widthPx());
}

test "design browser: custom width avoids repeating the active preset" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();
    _ = try clickWebPreview(&h);
    submitAddress(&h, "localhost:5173/pricing");
    try enterWidth(&h, "412");
    for ([_][]const u8{ "390", "768", "1440" }) |preset| {
        try h.t.clickText(preset);
        h.t.settle(1);
        var count: usize = 0;
        for (h.t.ctx.nodes.items) |node| {
            if (node.content == .text and std.mem.eql(u8, node.content.text.str, preset)) count += 1;
        }
        try testing.expectEqual(@as(usize, 1), count);
        const item = try widthField(&h);
        try testing.expectEqualStrings("", item.value);
        try testing.expect(std.mem.indexOf(u8, item.hint, preset) != null);
    }
}

test "design browser: custom width" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();
    const b = try clickWebPreview(&h);
    const url = "http://localhost:5173/pricing";
    submitAddress(&h, url);
    const loads = b.loads;

    for ([_][]const u8{ "1024", "0" }) |width| {
        try enterWidth(&h, width);
        if (std.mem.eql(u8, width, "1024")) try testing.expect(h.t.containsText("1024"));
        try testing.expectEqual(@as(?f32, 1024), b.viewport.widthPx());
        const guidance = "Enter a width from 240 to 3840 px. Press Return to apply.";
        try testing.expectEqual(std.mem.eql(u8, width, "0"), h.t.containsText(guidance));
        if (std.mem.eql(u8, width, "0")) {
            const access = &h.t.ctx.access;
            try testing.expectEqualStrings(guidance, access.announcement[0..access.announcement_len]);
            try testing.expectEqualStrings("0", (try widthField(&h)).value);
        }
        try testing.expectEqual(loads, b.loads);
        try testing.expectEqualStrings(url, b.url);
        try testing.expect(h.t.hasText(embedded_browser_label));
    }

    try h.t.clickText("390");
    h.t.settle(1);
    try testing.expectEqual(app_browser.Viewport.mobile, b.viewport);
    try testing.expectEqual(loads, b.loads);
    try testing.expectEqualStrings(url, b.url);
}

pub fn expectNoSendToDesign(t: *ui.Tester) !void {
    try testing.expect(!t.hasText("Send to Design"));
    // The compact toolbar used to expose the action as a pen icon alone.
    for (t.ctx.a11y_items.items) |item| {
        try testing.expect(!std.mem.eql(u8, item.label, "Send to Design"));
    }
}

test "design preview loopback viewport presets keep WebKit active without Send to Design" {
    const rect = ui.Rect{ .x = 0, .y = 40, .w = 600, .h = 700 };
    const mob = app_browser.viewportRect(rect, .mobile);
    try testing.expectEqual(@as(f32, 105), mob.x);
    try testing.expectEqual(@as(f32, 390), mob.w);
    const full = app_browser.viewportRect(rect, .desktop);
    try testing.expectEqual(@as(f32, 600), full.w);

    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    app_browser.openInternalLink(&h.a, "a", "http://localhost:5173/");
    h.t.settle(1);
    const btab = h.a.panels.activeTab() orelse return error.MissingPreviewTab;
    const b = btab.browser orelse return error.MissingPreviewBrowser;
    try testing.expect(b.isLocalPreview());
    try expectNoSendToDesign(&h.t);
    try testing.expect(h.t.hasText("390"));

    const wide = ui.Rect{ .x = 40, .y = 40, .w = 1600, .h = 700 };
    for ([_]struct { []const u8, app_browser.Viewport, f32 }{
        .{ "390", .mobile, 390 },
        .{ "768", .tablet, 768 },
        .{ "1440", .desktop, 1440 },
        .{ "Fill", .fill, wide.w },
    }) |preset| {
        const label, const viewport, const width = preset;
        try h.t.clickText(label);
        h.t.settle(1);
        try testing.expectEqual(viewport, b.viewport);
        const frame = app_browser.viewportRect(wide, b.viewport);
        try testing.expectEqual(width, frame.w);
        try testing.expectEqual(wide.x + wide.w / 2, frame.x + frame.w / 2);
        const active = h.a.panels.activeTab() orelse return error.MissingPreviewTab;
        try testing.expectEqual(app_panels.TabKind.browser, active.kind);
        try testing.expect(active.browser == b and b.usesEmbeddedWebView());
        try testing.expect(h.t.hasText(embedded_browser_label));
        try expectNoSendToDesign(&h.t);
    }
}

const annotation_payload =
    \\{"width":390,"height":704,"marks":[
    \\  {"id":1,"kind":"comment","note":"Try this","x":123,"y":50,"endX":123,"endY":50,
    \\   "element":{"selector":"#cta","text":"Book","styles":{"color":"red","backgroundColor":"blue",
    \\   "fontSize":"16px","fontWeight":"400","padding":"0px","borderRadius":"4px"}}}
    \\]}
;
const annotation_png = @embedFile("icons/close.png");

// Deliver the native capture result without starting WebKit in the UI fixture.
fn deliverAnnotations(b: *app_browser.Browser) bool {
    return @import("preview_feedback.zig").addToDraft(b, annotation_payload, annotation_png);
}

fn openAnnotationPage(h: *Harness) !*app_browser.Browser {
    const b = try clickWebPreview(h);
    submitAddress(h, "localhost:5173/pricing");
    try testing.expect(b.isLocalPreview());
    try testing.expect(h.t.hasText("Annotate") and h.t.hasText("Inspect"));
    try testing.expect(!h.t.hasText("Add to chat"));
    return b;
}

fn expectAnnotationsUnavailable(h: *Harness, b: *app_browser.Browser) !void {
    try testing.expect(!h.t.hasText("Annotate") and !h.t.hasText("Add to chat"));
    try testing.expect(!deliverAnnotations(b));
    try testing.expectEqualStrings("", h.a.composer.text());
    try testing.expectEqual(@as(usize, 0), h.a.attachments.items.items.len);
}

test "preview annotations replace Inspect on local pages and close on public navigation" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();

    const b = try openAnnotationPage(&h);
    try h.t.clickText("Inspect");
    h.t.settle(1);
    try testing.expect(b.inspecting);
    try h.t.clickText("Annotate");
    h.t.settle(1);
    try testing.expect(b.annotating and !b.inspecting);
    try testing.expect(h.t.hasText("Add to chat") and !h.t.hasText("Inspect") and !h.t.hasText("Click element…"));
    try h.t.clickText("390");
    h.t.settle(1);
    try testing.expectEqual(app_browser.Viewport.mobile, b.viewport);
    try testing.expect(b.annotating and h.t.hasText("Add to chat"));

    try h.t.clickText("Annotate");
    h.t.settle(1);
    try testing.expect(!b.annotating and !b.inspecting);
    try testing.expect(h.t.hasText("Inspect") and !h.t.hasText("Add to chat"));
    try h.t.clickText("Annotate");
    h.t.settle(1);
    try testing.expect(b.annotating and h.t.hasText("Add to chat"));

    b.navigate("https://studio.example.test/cards");
    h.t.settle(1);
    try testing.expect(!b.annotating and !b.isLocalPreview());
    try expectAnnotationsUnavailable(&h, b);
}

test "preview annotations are unavailable on saved pages, MCP apps and hosted artifacts" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();
    _ = try openAnnotationPage(&h);

    const view = @import("saved_view.zig").View.init(.html, "0123456789abcdef0123456789abcdef").?;
    app_browser.openSaved(&h.a, "a", view);
    h.t.settle(1);
    const saved = h.a.panels.activeTab().?.browser.?;
    try testing.expect(saved.saved_view != null);
    try expectAnnotationsUnavailable(&h, saved);

    @import("app_mcp_apps.zig").open(&h.a, "a", .{ .server_name = "studio", .resource_uri = "ui://studio/cards.html" });
    h.t.settle(1);
    const mcp = h.a.panels.activeTab().?.browser.?;
    try testing.expect(mcp.mcp_app != null);
    try expectAnnotationsUnavailable(&h, mcp);

    const hosted = try openDraftArtifact(&h);
    h.t.settle(1);
    try testing.expect(h.a.panels.activeTab().?.browser == hosted and hosted.artifact_id != null);
    try expectAnnotationsUnavailable(&h, hosted);
}

test "preview annotations append a PNG and element context to the draft without sending" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();
    const b = try openAnnotationPage(&h);
    try h.t.clickText("390");
    h.t.settle(1);
    try testing.expect(!b.annotating and !h.t.hasText("Add to chat"));
    try testing.expectEqual(@as(usize, 0), h.a.attachments.items.items.len);
    try h.t.clickText("Annotate");
    h.t.settle(1);
    try testing.expectEqual(app_browser.Viewport.mobile, b.viewport);
    try testing.expect(h.t.hasText("Add to chat"));
    h.a.composer.set("Review the pricing page");
    const sent_before = h.a.engine.sent.items.len;

    try testing.expect(deliverAnnotations(b));
    h.t.settle(1);
    const draft = h.a.composer.text();
    try testing.expect(std.mem.startsWith(u8, draft, "Review the pricing page"));
    for ([_][]const u8{ "http://localhost:5173/pricing", "390×704", "Try this", "#cta", "Book" }) |detail| {
        try testing.expect(std.mem.indexOf(u8, draft, detail) != null);
    }
    try testing.expectEqual(@as(usize, 1), h.a.attachments.items.items.len);
    const image = h.a.attachments.items.items[0];
    try testing.expect(image.active(&h.a) and std.mem.endsWith(u8, image.name, ".png"));
    try testing.expectEqualStrings("a", image.owner);
    try testing.expectEqualSlices(u8, annotation_png, image.bytes);
    try testing.expectEqual(sent_before, h.a.engine.sent.items.len);
}

test "preview annotations reject a late capture after switching chats" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();
    const b = try openAnnotationPage(&h);
    try h.t.clickText("Annotate");
    h.t.settle(1);
    try testing.expect(b.annotating);

    h.a.openChat("b", null);
    h.t.settle(1);
    try testing.expectEqualStrings("b", h.a.selected.?);
    h.a.composer.set("Beta draft");
    const sent_before = h.a.engine.sent.items.len;
    try testing.expect(!deliverAnnotations(b));
    try testing.expectEqualStrings("Beta draft", h.a.composer.text());
    try testing.expectEqual(@as(usize, 0), h.a.attachments.items.items.len);
    try testing.expectEqual(sent_before, h.a.engine.sent.items.len);
}

fn openDraftArtifact(h: *Harness) !*app_browser.Browser {
    const initial =
        \\{"reset":[{"id":"m1","role":"assistant","status":"complete","parts":[{"id":"p1","kind":"artifact","artifactId":"art-0123456789abcdef01234567","title":"Draft v1","format":"html","visibility":"private","url":"https://codegraff.com/a/art-0123456789abcdef01234567"}]}]}
    ;
    const p1 = try std.json.parseFromSlice(std.json.Value, testing.allocator, initial, .{});
    defer p1.deinit();
    try h.a.transcript.apply(p1.value);
    const viewer = @import("app_artifact_viewer.zig");
    viewer.onTranscriptFrame(&h.a, true);

    viewer.showLatest(&h.a);
    return h.a.panels.tabs.items[viewer.tabIndex(&h.a, "a").?].browser.?;
}

test "update_artifact live transcript frame refreshes open artifact tab title and invalidates stale frame URL" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    const viewer = @import("app_artifact_viewer.zig");
    const aid = "art-0123456789abcdef01234567";
    const b = try openDraftArtifact(&h);
    try testing.expectEqualStrings(aid, b.artifact_id.?);
    try testing.expectEqualStrings("Draft v1", b.title.text());
    const entry = h.a.hosted_artifacts.entries.getPtr(aid).?;
    entry.frame_url = try h.a.gpa.dupe(u8, "https://sandbox.artifact.codegraff.com/frame/old");

    // Live upsert after update_artifact changes title & visibility: open tab updates and invalidates old frame_url.
    const updated =
        \\{"upsert":[{"entry":{"id":"m1","role":"assistant","status":"complete","parts":[{"id":"p1","kind":"artifact","artifactId":"art-0123456789abcdef01234567","title":"Draft v2","format":"html","visibility":"public","url":"https://codegraff.com/a/art-0123456789abcdef01234567"}]}}]}
    ;
    const p2 = try std.json.parseFromSlice(std.json.Value, testing.allocator, updated, .{});
    defer p2.deinit();
    try h.a.transcript.apply(p2.value);
    viewer.onTranscriptFrame(&h.a, false);

    try testing.expectEqualStrings("Draft v2", b.title.text());
    try testing.expect(entry.frame_url == null);
}

const hero_pick =
    \\{"selector":"#explore","component":"Hero","source":{"file":"/synthetic/fieldnotes/src/Hero.tsx","line":3,"column":5}}
;

test "preview source: inspect to editor and back" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();
    const b = try clickWebPreview(&h);
    submitAddress(&h, "localhost:5173");
    try h.t.clickText("390");
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"ReadWorkspaceFile":{"path":"src/Hero.tsx","checkoutId":"original","text":"function Hero() {\n  return (\n    <button>Explore</button>\n  );\n}","contentHash":"before","size":63,"encoding":"utf8","lineEnding":"lf","truncated":false}}
    , .{});
    h.a.engine.state = .connected;
    h.a.composer.set("Increase the padding.");
    try h.t.clickText("Inspect");
    const loads = b.loads;
    const sent = h.a.engine.sent.items.len;
    @import("dom_inspector.zig").onPicked(&h.a, b, hero_pick);
    try testing.expectEqual(sent, h.a.engine.sent.items.len);
    const draft = try testing.allocator.dupe(u8, h.a.composer.text());
    defer testing.allocator.free(draft);
    try testing.expect(std.mem.startsWith(u8, draft, "Increase the padding.\n\nInspecting `#explore`"));
    try testing.expect(std.mem.indexOf(u8, draft, "`src/Hero.tsx:3:5`") != null);
    try testing.expect(std.mem.indexOf(u8, draft, "/synthetic/") == null);
    h.t.settle(1);
    try h.t.clickText("Open source");
    _ = h.a.engine.pump();
    h.t.settle(1);
    const editor = h.a.panels.activeTab().?.editor orelse return error.MissingSourceEditor;
    try testing.expectEqualStrings("a", editor.target.chatId.?);
    try testing.expectEqualStrings("src/Hero.tsx", editor.path);
    try testing.expect(editor.editable and !editor.dirty());
    const selected = h.t.ctx.focused_text orelse return error.EditorNotFocused;
    try testing.expectEqual(@as(usize, "function Hero() {\n  return (\n    <button>Explore</button>".len), selected.caret);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    try h.t.clickText("Web preview");
    h.t.settle(1);
    try testing.expectEqual(b, app_browser.activeWebPreview(&h.a).?);
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    try testing.expectEqual(app_browser.Viewport.mobile, b.viewport);
    try testing.expectEqual(loads, b.loads);
}

test "preview source: ignore stale picks and clear unavailable targets" {
    const inspector = @import("dom_inspector.zig");
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();
    const b = try clickWebPreview(&h);
    submitAddress(&h, "localhost:5173");
    for ([_][]const u8{
        \\{"selector":"#plain"}
        ,
        \\{"selector":"#plain","source":{"file":"../elsewhere.tsx"}}
    }) |no_source| {
        try h.t.clickText("Inspect");
        inspector.onPicked(&h.a, b, hero_pick);
        h.t.settle(1);
        try testing.expect(h.t.hasText("Open source"));
        try h.t.clickText("Inspect");
        inspector.onPicked(&h.a, b, no_source);
        h.t.settle(1);
        try testing.expect(!h.t.hasText("Open source"));
        try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "`#plain`") != null);
        try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "elsewhere") == null);
    }
    try h.t.clickText("Inspect");
    inspector.onPicked(&h.a, b, hero_pick);
    b.navigate("http://localhost:5173/other");
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Open source"));
    try h.t.clickText("Inspect");
    h.a.openChat("b", null);
    h.a.composer.set("Unrelated draft");
    inspector.onPicked(&h.a, b, hero_pick);
    try testing.expectEqualStrings("Unrelated draft", h.a.composer.text());
}

test "loopback Inspect button toggles inspector and appends clicked element details to composer without sending" {
    const dom_inspector = @import("dom_inspector.zig");
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    h.a.composer.set("Tighten spacing here");
    const sent_before = h.a.engine.sent.items.len;

    app_browser.openInternalLink(&h.a, "a", "http://localhost:5173/pricing");
    h.t.settle(1);
    const btab = h.a.panels.activeTab() orelse return error.MissingPreviewTab;
    const b = btab.browser orelse return error.MissingPreviewBrowser;
    try testing.expect(b.isLocalPreview());
    try testing.expect(!b.inspecting);
    try testing.expect(h.t.hasText("Inspect"));

    // Activate Inspect mode from the toolbar.
    try h.t.clickText("Inspect");
    h.t.settle(1);
    try testing.expect(b.inspecting);
    try testing.expect(h.t.hasText("Click element…"));

    // Deliver a captured element payload: appends to draft, focuses composer, exits inspect mode, never sends.
    dom_inspector.onPicked(&h.a, b,
        \\{"selector":"button.cta","tag":"button","component":"PricingCta","text":"Upgrade","path":"/pricing",
        \\"rect":{"x":12,"y":44,"w":120,"h":36},
        \\"styles":{"display":"inline-flex","position":"static","fontFamily":"Geist","fontSize":"13px","fontWeight":"600","lineHeight":"18px","color":"rgb(255, 255, 255)","backgroundColor":"rgb(232, 163, 61)","padding":"8px 14px","margin":"0px","gap":"6px","borderRadius":"8px"}}
    );
    h.t.settle(1);
    try testing.expect(!b.inspecting);
    try testing.expect(h.t.hasText("Inspect"));
    try testing.expectEqual(sent_before, h.a.engine.sent.items.len);
    try testing.expect(std.mem.startsWith(u8, h.a.composer.text(), "Tighten spacing here\n\nInspecting `button.cta` on `http://localhost:5173/pricing` (Component: `PricingCta`)"));
    try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "`padding: 8px 14px`") != null);

    // Navigating to a public URL turns off inspect mode and hides the local toolbar.
    try h.t.clickText("Inspect");
    h.t.settle(1);
    try testing.expect(b.inspecting);
    b.navigate("https://example.com/");
    h.t.settle(1);
    try testing.expect(!b.inspecting);
    try testing.expect(!h.t.hasText("Click element…"));
}

const feedback = @import("app_send_feedback.zig");

fn reportUsage(h: *Harness, tokens: ?u64) !void {
    const frame = try std.json.Stringify.valueAlloc(testing.allocator, .{
        .contextUsage = .{ .window = 200_000, .tokens = tokens },
    }, .{ .emit_null_optional_fields = false });
    defer testing.allocator.free(frame);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);
}

fn pinUsage(h: *Harness, tokens: ?u64) !void {
    return pinUsageFor(h, tokens,
        \\{"reset":[{"id":"ask","role":"user","parts":[{"id":"p","kind":"text","text":"Check the calendar."}]}]}
    );
}

fn pinUsageFor(h: *Harness, tokens: ?u64, frame: []const u8) !void {
    const doc = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
    defer doc.deinit();
    try h.a.transcript.apply(doc.value);
    try reportUsage(h, tokens);
    h.t.frame(); // The ring reads its anchor from the previous frame.
    const ring = h.a.view.context.anchor orelse return error.MissingMeter;
    h.t.click(ring.x + ring.w / 2, ring.y + ring.h / 2);
    h.t.moveTo(20, 200);
    h.t.settle(1);
    try testing.expect(h.a.view.context.pinned);
}

const context_files_frame =
    \\{"reset":[{"id":"ask","role":"user","parts":[{"id":"p","kind":"text","text":"Check the calendar."}]},
    \\{"id":"done","role":"assistant","status":"complete","parts":[
    \\{"id":"e","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"src/month.css"},"outputBytes":1120},
    \\{"id":"r","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"src/calendar.ts"},"outputBytes":6452,"outputRef":"synthetic"},
    \\{"id":"a","kind":"tool","resolved":true,"call":{"kind":"applyPatch"},"outputBytes":48},
    \\{"id":"w","kind":"tool","resolved":true,"call":{"kind":"writeFile","path":"src/calendar.ts"},"outputBytes":748},
    \\{"id":"t","kind":"text","text":"The calendar is ready."}]}]}
;

fn contextButton(h: *Harness, label: []const u8) ?ui.Rect {
    const card = h.a.view.context.card orelse return null;
    for (h.t.ctx.a11y_items.items) |item| {
        if (item.role != .button or item.hidden or !item.enabled or std.mem.indexOf(u8, item.label, label) == null) continue;
        const r = h.t.ctx.node(item.node_index).rect;
        if (r.x >= card.x and r.y >= card.y and r.x + r.w <= card.x + card.w + 1 and r.y + r.h <= card.y + card.h + 1) return r;
    }
    return null;
}

fn clickContextButton(h: *Harness, label: []const u8) !void {
    const r = contextButton(h, label) orelse return error.MissingContextButton;
    try testing.expect(r.w >= 32 and r.h >= 32);
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(1);
}

test "context preview files opens local evidence and backs out without disturbing preview or draft" {
    var h: Harness = undefined;
    try initMacChat(&h);
    defer h.deinit();
    h.t.resize(1440, 900);
    h.t.settle(1);
    const browser = try clickWebPreview(&h);
    submitAddress(&h, "localhost:5173/month");
    try h.t.clickText("390");
    h.a.composer.set("Keep this draft.");
    try pinUsageFor(&h, 47_800, context_files_frame);
    const loads = browser.loads;
    const sent = h.a.engine.sent.items.len;
    try testing.expect(h.t.hasText("Files"));
    try clickContextButton(&h, "Files");
    try testing.expect(h.t.containsText("Unattributed"));
    try testing.expect(h.t.containsText("280"));
    try testing.expect(h.t.containsText("1,800") or h.t.containsText("1.8k"));
    try testing.expect(contextButton(&h, "src/month.css") != null);
    try clickContextButton(&h, "src/calendar.ts");
    try testing.expect(h.t.containsText("src/calendar.ts"));
    try testing.expect(h.t.containsText("6,452") and h.t.containsText("748"));
    try testing.expect(!h.t.containsText("1,120"));
    try clickContextButton(&h, "Back");
    try testing.expect(h.t.containsText("Unattributed"));
    try clickContextButton(&h, "Back");
    try testing.expect(h.t.hasText("24% used"));
    try testing.expect(!h.t.containsText("Unattributed"));
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(!h.a.view.context.open);
    try testing.expect(h.a.panels.host_open and h.a.panels.activeTab().?.browser == browser);
    try testing.expectEqual(app_browser.Viewport.mobile, browser.viewport);
    try testing.expectEqual(loads, browser.loads);
    try testing.expectEqual(sent, h.a.engine.sent.items.len);
    try testing.expectEqualStrings("Keep this draft.", h.a.composer.text());
}

test "context preview files keyboard selects a row and Escape returns one level at a time" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.composer.set("Don't send this.");
    try pinUsageFor(&h, 47_800, context_files_frame);
    const sent = h.a.engine.sent.items.len;
    h.press(.{ .key = ui.Shortcut.enter });
    try testing.expect(h.t.containsText("Unattributed"));
    h.press(.{ .key = ui.Shortcut.down });
    h.press(.{ .key = ui.Shortcut.enter });
    try testing.expect(h.t.containsText("src/month.css") and h.t.containsText("1,120"));
    try testing.expect(!h.t.containsText("6,452"));
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(h.t.containsText("Unattributed") and !h.t.containsText("1,120"));
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(h.a.view.context.pinned and h.t.hasText("24% used"));
    try testing.expect(!h.t.containsText("Unattributed"));
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(!h.a.view.context.open);
    try testing.expectEqualStrings("Don't send this.", h.a.composer.text());
    try testing.expectEqual(sent, h.a.engine.sent.items.len);
}

test "context preview files drops stale details when usage disappears" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try pinUsageFor(&h, 47_800, context_files_frame);
    try clickContextButton(&h, "Files");
    try clickContextButton(&h, "src/calendar.ts");
    try testing.expect(h.t.containsText("6,452"));
    try reportUsage(&h, 0);
    try testing.expect(h.t.hasText("0% used") and !h.t.containsText("6,452"));
    try testing.expect(contextButton(&h, "Files") == null);
    try reportUsage(&h, 47_800);
    try testing.expect(contextButton(&h, "Files") != null and !h.t.containsText("6,452"));
}

test "context preview shows rounded usage and exact counts" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try pinUsage(&h, 47_800);
    try testing.expect(h.t.hasText("24% used"));
    try testing.expect(h.t.hasText("Context used"));
    try testing.expect(h.t.hasText("47,800 / 200,000 tokens"));
    try testing.expect(h.t.hasText("152,200 tokens remaining"));
    try reportUsage(&h, 62_000);
    try testing.expect(h.t.hasText("31% used"));
    try testing.expect(h.t.hasText("Recent usage"));
    try reportUsage(&h, 0);
    try testing.expect(h.t.hasText("0% used"));
    try testing.expect(!h.t.hasText("Usage unavailable"));
    try testing.expect(h.t.hasText("200,000 tokens remaining"));
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(!h.a.view.context.open);
}

test "context preview distinguishes unavailable usage from zero" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try pinUsage(&h, null);
    try testing.expect(h.t.hasText("Usage unavailable"));
    try testing.expect(h.t.hasText("200,000 token capacity"));
    try testing.expect(!h.t.hasText("Context used"));
    try testing.expect(!h.t.containsText("% used"));
    try testing.expect(!h.t.containsText(" free of "));
    try testing.expect(!h.t.containsText("tokens remaining"));
    h.a.transcript.window = null;
    h.t.settle(1);
    try testing.expect(h.a.view.context.card == null and !h.t.hasText("Usage unavailable"));
}

test "context preview reveal respects reduced motion" {
    inline for (.{ @import("view_context.zig").revealProgress, app_previews.revealProgress }) |progress| {
        try testing.expectEqual(@as(f32, 0), progress(0, false));
        const first = progress(0.02, false);
        const next = progress(0.06, false);
        try testing.expect(first > 0 and first < next and next < 1);
        try testing.expectEqual(@as(f32, 1), progress(0.5, false));
        try testing.expectEqual(@as(f32, 1), progress(0, true));
    }
}

test "context preview reaches full opacity within one control fade" {
    // The host is already at its final width. A local page should not
    // pay for the longer split-pane transition a second time.
    const progress = app_previews.revealProgress;
    try testing.expectEqual(@as(f32, 0), progress(-0.01, false));
    try testing.expect(progress(0.060, false) >= 0.9);
    try testing.expect(progress(0.060, false) < 1);
    try testing.expectEqual(@as(f32, 1), progress(0.160, false));
    try testing.expectEqual(@as(f32, 1), progress(0, true));
}

test "context preview recognizes explicit requests only" {
    for ([_][]const u8{
        "let's open the app",
        "Let’s open the app.",
        "lets open the app!",
        "  OPEN   THE APP  ",
        "please show the website",
        "Can you preview the app?",
        "open the website",
        "show the app",
    }) |prompt| try testing.expect(app_previews.requestsPreview(prompt));
    for ([_][]const u8{
        "",
        "don't open the app",
        "Never open the app",
        "how do I open the app?",
        "open the app store",
        "explain ‘open the app’",
        "open the app at http://localhost:5173",
        "open https://example.test/",
        "open the app\nthen stop",
        "`open the app`",
        "show the application logs",
        "reopen the app",
    }) |prompt| try testing.expect(!app_previews.requestsPreview(prompt));
}

const local_service =
    \\{"remote":false,"services":[{"id":"web","name":"Orchard","port":5173}]}
;

// Hold the scene's terminal reply so the real WatchPreviews subscription
// can receive multiple interleaved snapshots on the same request id.
fn watch(h: *Harness) !void {
    h.a.engine.state = .connected;
    h.a.engine.hold = true;
    if (h.a.engine.scene) |*old| old.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"WatchPreviews":{"$items":[]},"QueueCommand":{}}
    , .{});
    app_previews.sync(&h.a);
    try testing.expect(h.a.previews.watch_id != null);
}

fn snapshot(h: *Harness, id: u64, json: []const u8) !void {
    var buf: [512]u8 = undefined;
    try h.a.engine.mux.dispatch(try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"item\":{s}}}", .{ id, json }));
    h.t.settle(1);
}

fn accepted(h: *Harness) !void {
    const p = try feedback.begin(&h.a, "a", "local-send", "let's open the app", &.{});
    p.onReply(10, .{ .ok = .null });
    h.t.settle(1);
}

fn expectPreview(h: *Harness, expected_url: []const u8) !void {
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    const tab = h.a.panels.activeTab() orelse return error.MissingPreviewTab;
    const b = tab.browser orelse return error.MissingEmbeddedBrowser;
    try testing.expectEqualStrings("a", b.parent);
    try testing.expectEqualStrings(expected_url, b.url);
    try testing.expect(b.usesEmbeddedWebView());
    try testing.expect(h.t.hasText(embedded_browser_label));
    try testing.expect(h.a.view.composer_anchor != null);
}

fn expectClosed(h: *Harness) !void {
    try testing.expect(!h.a.panels.host_open);
    try testing.expect(h.a.panels.pending_browser == null);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
}

test "context preview accepted send opens one embedded browser beside chat" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    try snapshot(&h, h.a.previews.watch_id.?,
        \\{"remote":false,"proxyPort":7331,"services":[{"id":"dev","hostname":"orchard.localhost","port":5173}]}
    );
    h.a.engine.hold = false;
    h.a.composer.set("let's open the app");
    h.a.send();
    try testing.expectEqual(@as(usize, 1), h.a.pending_sends.items.len);
    try testing.expectEqualStrings("let's open the app", h.a.pending_sends.items[0].part.text.items);
    try expectClosed(&h);
    try testing.expect(h.a.engine.pump());
    h.t.settle(1);
    try expectPreview(&h, "http://orchard.localhost:7331/");
    try accepted(&h);
    try expectPreview(&h, "http://orchard.localhost:7331/");
}

test "context preview discovers a late service only once" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    const start = h.a.now;
    try accepted(&h);
    try snapshot(&h, id, "{\"services\":[]}");
    try expectClosed(&h);
    h.a.now = start + 89.999;
    h.t.time = h.a.now;
    try snapshot(&h, id, local_service);
    try expectPreview(&h, "http://localhost:5173/");
    app_panels.closeTab(&h.a, h.a.panels.active);
    try snapshot(&h, id, local_service);
    try expectClosed(&h);
}

test "context preview refuses unsafe or ambiguous discovery" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    for ([_][]const u8{
        \\{"services":[{"port":3000},{"port":5173}]}
        ,
        \\{"remote":true,"services":[{"port":5173}]}
        ,
        \\{"services":[{"hostname":"orchard.localhost.example.test","port":5173}]}
        ,
        \\{"error":"Discovery failed","services":[{"port":5173}]}
        ,
    }) |invalid| {
        try snapshot(&h, id, invalid);
        try accepted(&h);
        try expectClosed(&h);
    }
    try snapshot(&h, id, local_service);
    try expectClosed(&h);
    try accepted(&h);
    try expectPreview(&h, "http://localhost:5173/");
}

test "context preview ignores failed and unrelated sends" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    const failed = try feedback.begin(&h.a, "a", "failed", "open the app", &.{});
    failed.onReply(1, .{ .err = "Synthetic rejection" });
    const remote = try feedback.begin(&h.a, "a", "remote", "open the app", &.{});
    remote.remote = true;
    remote.onReply(2, .{ .ok = .null });
    const withdrawn = try feedback.begin(&h.a, "a", "cancelled", "open the app", &.{});
    withdrawn.withdrawn = true;
    withdrawn.onReply(3, .{ .ok = .null });
    const other = try feedback.begin(&h.a, "b", "other", "open the app", &.{});
    other.onReply(4, .{ .ok = .null });
    const negated = try feedback.begin(&h.a, "a", "no", "don't open the app", &.{});
    negated.onReply(5, .{ .ok = .null });
    try snapshot(&h, h.a.previews.watch_id.?, local_service);
    try expectClosed(&h);
    try accepted(&h);
    try expectPreview(&h, "http://localhost:5173/");
}

test "context preview expires and cancels pending discovery" {
    for ([_]enum { expiry, disconnect, switch_chat }{ .expiry, .disconnect, .switch_chat }) |event| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        try watch(&h);
        const old_id = h.a.previews.watch_id.?;
        const start = h.a.now;
        try accepted(&h);
        switch (event) {
            .expiry => {
                h.a.now = start + 90;
                h.t.time = h.a.now;
            },
            .disconnect => {
                app_previews.disconnected(&h.a);
                app_previews.sync(&h.a);
            },
            .switch_chat => {
                h.a.openChat("b", null);
                h.a.openChat("a", null);
            },
        }
        try snapshot(&h, old_id, local_service);
        try expectClosed(&h);
        if (event != .expiry) {
            const new_id = h.a.previews.watch_id.?;
            try testing.expect(new_id != old_id);
            try snapshot(&h, new_id, local_service);
            try expectClosed(&h);
        }
        try accepted(&h);
        try expectPreview(&h, "http://localhost:5173/");
    }
}

test "context preview ignores remote and withdrawn replies with a service already available" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    try snapshot(&h, h.a.previews.watch_id.?, local_service);
    // Check each reply immediately. A later prompt could clear a stray request.
    const remote = try feedback.begin(&h.a, "a", "remote", "open the app", &.{});
    remote.remote = true;
    remote.onReply(1, .{ .ok = .null });
    try expectClosed(&h);
    const withdrawn = try feedback.begin(&h.a, "a", "withdrawn", "open the app", &.{});
    withdrawn.withdrawn = true;
    withdrawn.onReply(2, .{ .ok = .null });
    try expectClosed(&h);
    try accepted(&h);
    try expectPreview(&h, "http://localhost:5173/");
}

test "context preview ignores late acknowledgments after returning to the same chat" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    const stale = try feedback.begin(&h.a, "a", "stale", "show the app", &.{});
    h.a.openChat("b", null);
    h.a.openChat("a", null);
    try snapshot(&h, h.a.previews.watch_id.?, local_service);
    stale.onReply(1, .{ .ok = .null });
    try expectClosed(&h);
    try accepted(&h);
    try expectPreview(&h, "http://localhost:5173/");
}

test "context preview ignores large and right-to-left additions to a request" {
    for ([_][]const u8{
        "open the app " ++ @as([4096]u8, @splat('x')),
        "open the app \u{202e}stop",
        "لا تفتح التطبيق open the app",
        "open the app\x00 please",
    }) |prompt| try testing.expect(!app_previews.requestsPreview(prompt));
}

test "context preview files reveals the keyboard selection across a long list" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.t.resize(960, 576);
    h.a.composer.set("Unsent note.");
    var doc: std.ArrayList(u8) = .empty;
    defer doc.deinit(testing.allocator);
    try doc.appendSlice(testing.allocator,
        \\{"reset":[{"id":"done","role":"assistant","status":"complete","parts":[
    );
    for (0..24) |i| try doc.print(testing.allocator,
        \\{{"id":"r{d}","kind":"tool","resolved":true,"call":{{"kind":"readFile","path":"café/file-{d}.ts"}},"outputBytes":{d}}},
    , .{ i, i, 1024 - i });
    try doc.appendSlice(testing.allocator,
        \\{"id":"t","kind":"text","text":"Review complete."}]}]}
    );
    try pinUsageFor(&h, 47_800, doc.items);
    const sent = h.a.engine.sent.items.len;
    h.press(.{ .key = ui.Shortcut.enter });
    try testing.expect(contextButton(&h, "café/file-0.ts") != null);
    try testing.expect(contextButton(&h, "café/file-23.ts") == null);
    h.press(.{ .key = ui.Shortcut.up });
    try testing.expect(contextButton(&h, "café/file-23.ts") != null);
    h.press(.{ .key = ui.Shortcut.enter });
    try testing.expect(h.t.hasText("1,001 bytes"));
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(contextButton(&h, "café/file-23.ts") != null);
    h.press(.{ .key = ui.Shortcut.down });
    try testing.expect(contextButton(&h, "café/file-0.ts") != null);
    h.press(.{ .key = ui.Shortcut.enter });
    try testing.expect(h.t.hasText("1,024 bytes"));
    try testing.expectEqualStrings("Unsent note.", h.a.composer.text());
    try testing.expectEqual(sent, h.a.engine.sent.items.len);
}

test "context preview files follows the path across reordering and returns to the list on removal" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try pinUsageFor(&h, 47_800, context_files_frame);
    try clickContextButton(&h, "Files");
    try clickContextButton(&h, "src/month.css");
    try testing.expect(h.t.hasText("1,120 bytes"));
    for ([_]bool{ true, false }) |present| {
        const doc: []const u8 = if (present)
            \\{"reset":[{"id":"a","role":"assistant","status":"complete","parts":[
            \\{"id":"x","kind":"tool","call":{"kind":"readFile","path":"test/month.css"},"outputBytes":400},
            \\{"id":"s","kind":"tool","call":{"kind":"readFile","path":"src/month.css"},"outputBytes":7024}]}]}
        else
            \\{"reset":[{"id":"a","role":"assistant","status":"complete","parts":[
            \\{"id":"x","kind":"tool","call":{"kind":"readFile","path":"test/month.css"},"outputBytes":400}]}]}
        ;
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, doc, .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
        try reportUsage(&h, 46_500);
        try testing.expect(!h.t.hasText("1,120 bytes") and !h.t.hasText("400 bytes"));
        if (present) {
            try testing.expect(h.t.hasText("7,024 bytes"));
            try testing.expect(contextButton(&h, "Back to Files") != null);
        } else {
            try testing.expect(!h.t.hasText("7,024 bytes"));
            try testing.expect(contextButton(&h, "test/month.css") != null);
        }
    }
}

test "context preview files native Return opens evidence without submitting a focused draft" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"QueueCommand":{}}
    , .{});
    h.a.engine.state = .connected;
    h.t.ctx.focus = h.a.view.composer_id;
    h.t.textOps(&.{.{ .insert = "Highlight today." }});
    try testing.expectEqualStrings("Highlight today.", h.a.composer.text());
    try pinUsageFor(&h, 47_800, context_files_frame);
    const id = for (h.t.ctx.a11y_items.items) |item| {
        if (item.role == .button and item.enabled and !item.hidden and std.mem.eql(u8, item.label, "Files")) break h.t.ctx.node(item.node_index).id;
    } else return error.MissingFilesButton;
    h.t.ctx.a11yPress(id);
    h.t.settle(1);
    try testing.expect(contextButton(&h, "src/calendar.ts") != null);
    const sent = h.a.engine.sent.items.len;
    h.t.ctx.focus = h.a.view.composer_id;
    // AppKit can deliver insertNewline: to the focused composer instead of a shortcut.
    h.t.textOps(&.{.{ .command = .insert_newline }});
    h.t.settle(1);
    try testing.expectEqualStrings("Highlight today.", h.a.composer.text());
    try testing.expectEqual(sent, h.a.engine.sent.items.len);
    try testing.expectEqual(@as(usize, 0), h.a.pending_sends.items.len);
    try testing.expect(h.t.hasText("6,452 bytes"));
    try testing.expect(contextButton(&h, "Back to Files") != null);
}

test "context preview files native arrows Tab and cancel stay in the card" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try pinUsageFor(&h, 47_800, context_files_frame);
    h.t.ctx.focus = h.a.view.composer_id;
    h.t.textOps(&.{.{ .insert = "Keep this." }});
    const caret = h.a.view.composer_caret;
    const sent = h.a.engine.sent.items.len;
    h.t.textOps(&.{.{ .command = .insert_newline }});
    h.t.settle(1);
    try testing.expect(h.t.hasText("Unattributed"));
    for ([_]struct { cmd: ui.Command, shift: bool = false, expected: []const u8 }{
        .{ .cmd = .move_down, .expected = "1,120 bytes" },
        .{ .cmd = .move_up, .expected = "6,452 bytes" },
        .{ .cmd = .insert_tab, .expected = "1,120 bytes" },
        .{ .cmd = .insert_tab, .shift = true, .expected = "6,452 bytes" },
    }) |case| {
        h.t.ctx.input.shift = case.shift;
        h.t.textOps(&.{.{ .command = case.cmd }});
        h.t.ctx.input.shift = false;
        h.t.textOps(&.{.{ .command = .move_right }});
        h.t.settle(1);
        try testing.expect(h.t.hasText(case.expected));
        h.t.textOps(&.{.{ .command = .move_left }});
        h.t.settle(1);
        try testing.expect(h.t.hasText("Unattributed"));
        try testing.expectEqual(caret, h.a.view.composer_caret);
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    }
    h.t.textOps(&.{.{ .command = .cancel }});
    h.t.settle(1);
    try testing.expect(h.a.view.context.pinned and h.t.hasText("24% used"));
    try testing.expectEqualStrings("Keep this.", h.a.composer.text());
    try testing.expectEqual(sent, h.a.engine.sent.items.len);
}

test "context preview files keeps IME edits and line breaks without sending modified Return" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"QueueCommand":{}}
    , .{});
    h.a.engine.state = .connected;
    try pinUsageFor(&h, 47_800, context_files_frame);
    try clickContextButton(&h, "Files");
    h.t.ctx.focus = h.a.view.composer_id;
    const sent = h.a.engine.sent.items.len;
    h.t.textOps(&.{.{ .insert = "Day " }});
    h.t.textOps(&.{.{ .set_marked = .{ .text = "あ", .sel_start = 3, .sel_len = 0 } }});
    try testing.expect(h.t.ctx.edits.get(h.a.view.composer_id).?.marked != null);
    h.t.textOps(&.{ .{ .insert = "朝" }, .unmark, .{ .command = .insert_newline } });
    try testing.expectEqualStrings("Day 朝", h.a.composer.text());
    try testing.expect(h.t.hasText("Unattributed"));
    h.t.textOps(&.{ .{ .command = .insert_line_break }, .{ .insert = "Two" } });
    try testing.expectEqualStrings("Day 朝\nTwo", h.a.composer.text());
    h.press(.{ .key = ui.Shortcut.enter, .cmd = true });
    try testing.expect(h.t.hasText("Unattributed"));
    try testing.expectEqualStrings("Day 朝\nTwo", h.a.composer.text());
    try testing.expectEqual(sent, h.a.engine.sent.items.len);
    try testing.expectEqual(@as(usize, 0), h.a.pending_sends.items.len);
}

const preview_question = "Which preview do you want?";
const preview_waiting = "Waiting for a preview server…";
const multiple_sites =
    \\{"services":[{"name":"Market","port":5173},{"name":"Untrusted","port":4000,"hostname":"market.localhost.example.test"},{"name":"Docs","port":3000}]}
;
const untrusted_site =
    \\{"services":[{"name":"Untrusted","port":4000,"hostname":"market.localhost.example.test"}]}
;

fn inlineButton(h: *Harness, name: []const u8) !ui.A11yItem {
    var found: ?ui.A11yItem = null;
    for (h.t.ctx.a11y_items.items) |item| {
        if (item.role != .button or !item.enabled or item.hidden or !std.mem.containsAtLeast(u8, item.label, 1, name)) continue;
        if (found != null) return error.DuplicatePreviewControl;
        found = item;
    }
    return found orelse error.MissingPreviewControl;
}

fn expectInline(h: *Harness, text: []const u8) !void {
    try expectClosed(h);
    const label = h.t.findText(text) orelse return error.MissingInlinePreview;
    const composer = h.a.view.composer_anchor orelse return error.MissingComposer;
    try testing.expect(label.y + label.h <= composer.y and label.y >= composer.y - 220);
    try testing.expect(label.x >= composer.x - 1 and label.x + label.w <= composer.x + composer.w + 1);
    try testing.expect(!h.t.containsText("Several servers are running"));
    _ = try inlineButton(h, "Cancel");
}

fn noInline(h: *Harness) !void {
    try testing.expect(!h.t.hasText(preview_waiting) and !h.t.hasText(preview_question));
}

test "inline preview chooses a named eligible service beside the draft" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try snapshot(&h, id, multiple_sites);
    try noInline(&h);
    try accepted(&h);
    try expectInline(&h, preview_question);
    try testing.expect(!h.t.hasText(preview_waiting));
    try testing.expect(h.t.hasText("Docs") and h.t.containsText("localhost:3000"));
    try testing.expect(h.t.hasText("Market") and h.t.containsText("localhost:5173"));
    try testing.expect(!h.t.containsText("Untrusted") and !h.t.containsText("4000"));
    _ = try inlineButton(&h, "Docs");
    _ = try inlineButton(&h, "Market");
    h.a.composer.set("Keep this synthetic draft");
    h.t.settle(1);
    try h.t.clickText("Market");
    h.t.settle(1);
    try expectPreview(&h, "http://localhost:5173/");
    try noInline(&h);
    try testing.expectEqualStrings("Keep this synthetic draft", h.a.composer.text());
    app_panels.closeTab(&h.a, h.a.panels.active);
    try snapshot(&h, id, local_service);
    try expectClosed(&h);
    try noInline(&h);
}

test "inline preview waits for eligible sites and opens the sole safe proxy" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try accepted(&h);
    try expectInline(&h, preview_waiting);
    try snapshot(&h, id, untrusted_site);
    try expectInline(&h, preview_waiting);
    try testing.expect(!h.t.containsText("Untrusted"));
    try snapshot(&h, id,
        \\{"proxyPort":7331,"services":[{"name":"Untrusted","hostname":"example.test","port":3000},{"name":"Market","hostname":"market.localhost","port":5173}]}
    );
    try expectPreview(&h, "http://market.localhost:7331/");
    try noInline(&h);
}

test "inline preview updates a live choice without choosing for the user" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try accepted(&h);
    try expectInline(&h, preview_waiting);
    try snapshot(&h, id, multiple_sites);
    try expectInline(&h, preview_question);
    try snapshot(&h, id,
        \\{"services":[{"name":"Docs","port":3000}]}
    );
    try expectInline(&h, preview_question);
    try testing.expect(!h.t.hasText("Market"));
    const docs = try inlineButton(&h, "Docs");
    h.t.ctx.a11yPress(h.t.ctx.node(docs.node_index).id);
    h.t.frame();
    h.t.settle(1);
    try expectPreview(&h, "http://localhost:3000/");
    try noInline(&h);
}

test "inline preview Cancel and Escape dismiss only the request while a turn runs" {
    for ([_]bool{ false, true }) |choosing| {
        for ([_]bool{ false, true }) |escape| {
            var h: Harness = undefined;
            try h.init(escape);
            defer h.deinit();
            try watch(&h);
            const id = h.a.previews.watch_id.?;
            const working = try std.json.parseFromSlice(std.json.Value, testing.allocator,
                \\[{"chatId":"a","status":"working"}]
            , .{});
            defer working.deinit();
            try h.a.sessions.replace(working.value);
            if (choosing) try snapshot(&h, id, multiple_sites);
            try accepted(&h);
            try expectInline(&h, if (choosing) preview_question else preview_waiting);
            const before = h.a.engine.sent.items.len;
            if (escape) {
                h.press(.{ .key = ui.Shortcut.escape });
            } else {
                try h.t.clickText("Cancel");
                h.t.settle(1);
            }
            try noInline(&h);
            try testing.expectEqual(before, h.a.engine.sent.items.len);
            try testing.expect(!h.a.optimistic.isStopping("a"));
            try snapshot(&h, id, local_service);
            try expectClosed(&h);
            try noInline(&h);
            try accepted(&h);
            try expectPreview(&h, "http://localhost:5173/");
        }
    }
}

test "inline preview ends on timeout, invalidation or leaving the chat" {
    for ([_]enum { timeout, remote, discovery_error, disconnect, switch_chat, superseded }{ .timeout, .remote, .discovery_error, .disconnect, .switch_chat, .superseded }) |event| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        try watch(&h);
        const id = h.a.previews.watch_id.?;
        const start = h.a.now;
        try accepted(&h);
        try expectInline(&h, preview_waiting);
        switch (event) {
            .timeout => {
                h.t.time = start + 90;
                h.t.frame();
            },
            .remote => try snapshot(&h, id,
                \\{"remote":true,"services":[{"name":"Remote","hostname":"remote.localhost","port":5173}]}
            ),
            .discovery_error => try snapshot(&h, id,
                \\{"error":"Synthetic failure","services":[{"name":"Docs","port":3000}]}
            ),
            .disconnect => app_previews.disconnected(&h.a),
            .switch_chat => {
                h.a.openChat("b", null);
                h.t.settle(1);
                try noInline(&h);
                h.a.openChat("a", null);
            },
            .superseded => {
                const p = try feedback.begin(&h.a, "a", "new-send", "Explain how this works.", &.{});
                p.onReply(11, .{ .ok = .null });
            },
        }
        h.t.settle(1);
        try noInline(&h);
        try expectClosed(&h);
        try snapshot(&h, h.a.previews.watch_id orelse id, local_service);
        try expectClosed(&h);
        try noInline(&h);
    }
}

test "inline preview requires an accepted local request for the selected chat" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    try snapshot(&h, h.a.previews.watch_id.?, multiple_sites);
    for ([_]enum { rejected, negated, remote, withdrawn, other_chat, valid }{ .rejected, .negated, .remote, .withdrawn, .other_chat, .valid }) |kind| {
        const p = try feedback.begin(&h.a, if (kind == .other_chat) "b" else "a", @tagName(kind), if (kind == .negated) "don't open the app" else "Let's open the app", &.{});
        p.remote = kind == .remote;
        p.withdrawn = kind == .withdrawn;
        h.t.settle(1);
        try noInline(&h);
        p.onReply(12, if (kind == .rejected) .{ .err = "Synthetic rejection" } else .{ .ok = .null });
        h.t.settle(1);
        try expectClosed(&h);
        if (kind == .valid) try expectInline(&h, preview_question) else try noInline(&h);
    }
}

test "inline preview keyboard chooses a service without sending the draft" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    try snapshot(&h, h.a.previews.watch_id.?, multiple_sites);
    try accepted(&h);
    h.a.composer.set("A draft to keep");
    h.a.view.focus_composer = true;
    h.t.settle(1);
    const before = h.a.engine.sent.items.len;
    h.press(.{ .key = ui.Shortcut.tab });
    const docs = try inlineButton(&h, "Docs");
    try testing.expectEqual(h.t.ctx.node(docs.node_index).id, h.t.ctx.focus);
    h.press(.{ .key = ui.Shortcut.down });
    const market = try inlineButton(&h, "Market");
    try testing.expectEqual(h.t.ctx.node(market.node_index).id, h.t.ctx.focus);
    h.press(.{ .key = ui.Shortcut.enter });
    try expectPreview(&h, "http://localhost:5173/");
    try testing.expectEqualStrings("A draft to keep", h.a.composer.text());
    try testing.expectEqual(before, h.a.engine.sent.items.len);
}

test "inline preview drops a superseded acknowledgment from the same frame" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    const older = try feedback.begin(&h.a, "a", "first", "Show me the app", &.{});
    const newer = try feedback.begin(&h.a, "a", "second", "Describe the layout", &.{});
    newer.onReply(2, .{ .ok = .null });
    older.onReply(1, .{ .ok = .null });
    try snapshot(&h, h.a.previews.watch_id.?, local_service);
    try noInline(&h);
    try expectClosed(&h);
}

test "inline preview ignores an old accessible button after all sites change" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try snapshot(&h, id, multiple_sites);
    try accepted(&h);
    const button = try inlineButton(&h, "Docs");
    const old_id = h.t.ctx.node(button.node_index).id;
    try snapshot(&h, id, "{\"services\":[]}");
    try expectInline(&h, preview_waiting);
    try snapshot(&h, id, local_service);
    try expectInline(&h, preview_question);
    h.t.ctx.a11yPress(old_id);
    h.t.frame();
    h.t.settle(1);
    try expectInline(&h, preview_question);
    try h.t.clickText("Orchard");
    h.t.settle(1);
    try expectPreview(&h, "http://localhost:5173/");
}

test "inline preview keeps keyboard focus on the same endpoint after rows change" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try snapshot(&h, id, multiple_sites);
    try accepted(&h);
    h.a.view.focus_composer = true;
    h.t.settle(1);
    h.press(.{ .key = ui.Shortcut.tab });
    const docs = try inlineButton(&h, "Docs");
    try testing.expectEqual(h.t.ctx.node(docs.node_index).id, h.t.ctx.focus);
    // Insert a row ahead of Docs and repeat its address under another name.
    try snapshot(&h, id,
        \\{"services":[{"name":"Docs","port":3000},{"name":"نسخة","port":3000},{"name":"القائمة","port":2000}]}
    );
    try expectInline(&h, preview_question);
    const focused = try inlineButton(&h, "localhost:3000");
    try testing.expectEqual(h.t.ctx.node(focused.node_index).id, h.t.ctx.focus);
    h.press(.{ .key = ui.Shortcut.enter });
    try expectPreview(&h, "http://localhost:3000/");
}

test "inline preview keyboard Cancel invalidates a pending acknowledgment" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try snapshot(&h, id, multiple_sites);
    try accepted(&h);
    const pending = try feedback.begin(&h.a, "a", "delayed", "Show the app", &.{});
    h.a.composer.set("Keep this draft");
    h.a.view.focus_composer = true;
    h.t.settle(1);
    const before = h.a.engine.sent.items.len;
    h.press(.{ .key = ui.Shortcut.tab });
    h.press(.{ .key = ui.Shortcut.up });
    const cancel = try inlineButton(&h, "Cancel");
    try testing.expectEqual(h.t.ctx.node(cancel.node_index).id, h.t.ctx.focus);
    h.press(.{ .key = ui.Shortcut.enter });
    try noInline(&h);
    pending.onReply(11, .{ .ok = .null });
    try snapshot(&h, id, local_service);
    try noInline(&h);
    try expectClosed(&h);
    try testing.expectEqualStrings("Keep this draft", h.a.composer.text());
    try testing.expectEqual(before, h.a.engine.sent.items.len);
    try accepted(&h);
    try expectPreview(&h, "http://localhost:5173/");
}

test "inline preview rejects activation at the exact deadline before the next frame" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try snapshot(&h, id, multiple_sites);
    const start = h.a.now;
    try accepted(&h);
    try expectInline(&h, preview_question);
    try testing.expectEqual(@as(?f64, start + 90), app_previews.tick(&h.a, start + 89.999));
    // An activation can race the idle wakeup. Do not let a later frame
    // advance the clock beyond the boundary before checking the result.
    h.a.now = start + 90;
    h.t.time = h.a.now;
    app_previews.choose(&h.a, h.a.previews.local_sites[0]);
    try expectClosed(&h);
    try testing.expect(h.a.previews.request == null);
    try snapshot(&h, id, local_service);
    try noInline(&h);
    try expectClosed(&h);
}

test "inline preview ignores an accessible press from a canceled request for the same sites" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    try snapshot(&h, h.a.previews.watch_id.?, multiple_sites);
    try accepted(&h);
    const original = try inlineButton(&h, "Docs");
    const old_id = h.t.ctx.node(original.node_index).id;
    h.press(.{ .key = ui.Shortcut.escape });
    try noInline(&h);
    try accepted(&h);
    try expectInline(&h, preview_question);
    h.t.ctx.a11yPress(old_id);
    h.t.frame();
    h.t.settle(1);
    try expectInline(&h, preview_question);
    const current = try inlineButton(&h, "Docs");
    h.t.ctx.a11yPress(h.t.ctx.node(current.node_index).id);
    h.t.frame();
    h.t.settle(1);
    try expectPreview(&h, "http://localhost:3000/");
}

fn deliverPreviewSnapshot(h: *Harness, id: u64, payload: []const u8) !void {
    const frame = try std.fmt.allocPrint(testing.allocator, "{{\"id\":{d},\"item\":{s}}}", .{ id, payload });
    defer testing.allocator.free(frame);
    try h.a.engine.mux.dispatch(frame);
    h.t.settle(1);
}

test "agent open preview auto-opens exact sub-route with title when services is empty" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":1,"url":"http://localhost:3000/research/verifiable-prose-rlvr","title":"RLVR Notes"}}
    );
    try testing.expectEqual(@as(usize, 0), h.a.previews.services.len);
    try testing.expect(h.a.panels.host_open);
    const tab = h.a.panels.activeTab() orelse return error.MissingPreviewTab;
    try testing.expectEqual(app_panels.TabKind.browser, tab.kind);
    const b = tab.browser orelse return error.MissingPreviewBrowser;
    try testing.expectEqualStrings("a", b.parent);
    try testing.expectEqualStrings("http://localhost:3000/research/verifiable-prose-rlvr", b.url);
    try testing.expectEqualStrings("RLVR Notes", b.title.text());
    try testing.expect(b.isLocalPreview() and b.usesEmbeddedWebView());
    try testing.expect(h.t.hasText(embedded_browser_label));
    try testing.expect(h.t.containsText("RLVR Notes"));
    try testing.expect(h.t.containsText("http://localhost:3000/research/verifiable-prose-rlvr"));
}

test "agent open preview does not reopen same seq after closing tab or switching chats" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    const payload =
        \\{"remote":false,"services":[],"openRequest":{"seq":4,"url":"http://localhost:3000/research/demo","title":"Demo"}}
    ;
    try deliverPreviewSnapshot(&h, id, payload);
    try testing.expect(h.a.panels.host_open);
    app_panels.closeTab(&h.a, h.a.panels.active);
    h.t.settle(1);
    try expectClosed(&h);

    // Same seq delivered again must not reopen.
    try deliverPreviewSnapshot(&h, id, payload);
    try expectClosed(&h);

    // Switching away and back to chat "a" with the same seq must not reopen.
    h.a.openChat("b", null);
    h.t.settle(1);
    h.a.openChat("a", null);
    h.t.settle(1);
    try watch(&h);
    try deliverPreviewSnapshot(&h, h.a.previews.watch_id.?, payload);
    try expectClosed(&h);
}

test "agent open preview opens newer seq URL in the embedded browser" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":1,"url":"http://localhost:3000/first","title":"First"}}
    );
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqualStrings("http://localhost:3000/first", h.a.panels.activeTab().?.browser.?.url);
    app_panels.closeTab(&h.a, h.a.panels.active);
    h.t.settle(1);
    try expectClosed(&h);

    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":2,"url":"http://127.0.0.1:5173/second?tab=2","title":"Second"}}
    );
    try testing.expect(h.a.panels.host_open);
    const b = h.a.panels.activeTab().?.browser orelse return error.MissingPreviewBrowser;
    try testing.expectEqualStrings("http://127.0.0.1:5173/second?tab=2", b.url);
    try testing.expectEqualStrings("Second", b.title.text());
    try testing.expect(b.usesEmbeddedWebView());
}

test "agent open preview refuses remote, external, unsafe, invalid, zero-seq, settings-open, and archived chat requests" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;

    const prefix = "http://localhost:3000/";
    const pad = try testing.allocator.alloc(u8, 2049 - prefix.len);
    defer testing.allocator.free(pad);
    @memset(pad, 'a');
    const long_payload = try std.fmt.allocPrint(testing.allocator, "{{\"remote\":false,\"services\":[],\"openRequest\":{{\"seq\":9,\"url\":\"{s}{s}\"}}}}", .{ prefix, pad });
    defer testing.allocator.free(long_payload);

    const refused_payloads = [_][]const u8{
        \\{"remote":true,"services":[],"openRequest":{"seq":1,"url":"http://localhost:3000/remote"}}
        ,
        \\{"remote":false,"services":[],"openRequest":{"seq":2,"url":"https://example.com/"}}
        ,
        \\{"remote":false,"services":[],"openRequest":{"seq":3,"url":"file:///etc/passwd"}}
        ,
        \\{"remote":false,"services":[],"openRequest":{"seq":4,"url":"http://127.0.0.2:3000/"}}
        ,
        \\{"remote":false,"services":[],"openRequest":{"seq":5,"url":"http://0.0.0.0:3000/"}}
        ,
        \\{"remote":false,"services":[],"openRequest":{"seq":6,"url":"http://[::]:3000/"}}
        ,
        \\{"remote":false,"services":[],"openRequest":{"seq":7,"url":"http://user:pass@localhost:3000/"}}
        ,
        \\{"remote":false,"services":[],"openRequest":{"seq":8,"url":"http://localhost:0/"}}
        ,
        long_payload,
        \\{"remote":false,"services":[],"openRequest":{"seq":0,"url":"http://localhost:3000/zero"}}
        ,
    };
    for (refused_payloads) |payload| {
        try deliverPreviewSnapshot(&h, id, payload);
        try expectClosed(&h);
    }

    // Settings open blocks auto-opening.
    @import("view_settings.zig").open(&h.a);
    h.t.settle(1);
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":10,"url":"http://localhost:3000/settings-open"}}
    );
    try expectClosed(&h);
    h.a.view.settings_open = false;
    h.t.settle(1);

    // Archived chat blocks auto-opening.
    const archived_chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":true},
        \\ {"id":"b","deviceId":"remote","title":"Beta","spaceId":"remote-project","archived":false}]
    , .{});
    defer archived_chats.deinit();
    try h.a.chats.replace(archived_chats.value);
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":11,"url":"http://localhost:3000/archived"}}
    );
    try expectClosed(&h);
}

test "agent open preview frees consumed sequence keys without leaking" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    try deliverPreviewSnapshot(&h, h.a.previews.watch_id.?,
        \\{"remote":false,"services":[],"openRequest":{"seq":5,"url":"http://localhost:3000/leak-check","title":"Leak check"}}
    );
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(@as(u64, 5), h.a.previews.consumed_open_seq.get("a") orelse 0);
}

// ------------------------------------------------------------------ breaker

test "agent open preview consumes seq on refused URL and settings-open without later replay" {
    // Kills surviving mutant M32 (moving consumed_open_seq update after early returns).
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;

    // Refused URL at seq 10 must record consumed_open_seq = 10, so a later lower
    // valid seq 9 is NOT opened.
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":10,"url":"https://example.com/"}}
    );
    try expectClosed(&h);
    try testing.expectEqual(@as(u64, 10), h.a.previews.consumed_open_seq.get("a") orelse 0);
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":9,"url":"http://localhost:3000/lower"}}
    );
    try expectClosed(&h);

    // Seq 12 delivered while Settings is open must be consumed so closing
    // Settings and replaying seq 12 does NOT unexpectedly open it.
    @import("view_settings.zig").open(&h.a);
    h.t.settle(1);
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":12,"url":"http://localhost:3000/during-settings"}}
    );
    try expectClosed(&h);
    h.a.view.settings_open = false;
    h.t.settle(1);
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":12,"url":"http://localhost:3000/during-settings"}}
    );
    try expectClosed(&h);
}

test "agent open preview clears active manual preview request immediately" {
    // Kills surviving mutant M35 (removing `p.request = null;` in tryAgentOpenPreview).
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try accepted(&h);
    try testing.expect(h.a.previews.request != null);
    // Dispatch directly without calling settle/tick so p.request is only null if
    // tryAgentOpenPreview cleared it immediately.
    const payload =
        \\{"remote":false,"services":[],"openRequest":{"seq":1,"url":"http://localhost:3000/agent-wins","title":"Agent"}}
    ;
    const frame = try std.fmt.allocPrint(testing.allocator, "{{\"id\":{d},\"item\":{s}}}", .{ id, payload });
    defer testing.allocator.free(frame);
    try h.a.engine.mux.dispatch(frame);
    try testing.expect(h.a.previews.request == null);
    h.t.settle(1);
    try expectPreview(&h, "http://localhost:3000/agent-wins");
}

test "agent open preview breaker sequence ordering, per-chat isolation, stale watch, and tab reuse" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    // Use two local chats so duplicate seq across chats tests per-chat isolation.
    const local_chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"local-project","archived":false}]
    , .{});
    defer local_chats.deinit();
    try h.a.chats.replace(local_chats.value);
    try watch(&h);
    const id_a = h.a.previews.watch_id.?;

    // Negative seq must not crash or open.
    try deliverPreviewSnapshot(&h, id_a,
        \\{"remote":false,"services":[],"openRequest":{"seq":-1,"url":"http://localhost:3000/neg"}}
    );
    try expectClosed(&h);

    // Out-of-order: seq 5 opens; closing and receiving seq 3 then seq 4 must not open.
    try deliverPreviewSnapshot(&h, id_a,
        \\{"remote":false,"services":[],"openRequest":{"seq":5,"url":"http://localhost:3000/five","title":"Five"}}
    );
    try testing.expect(h.a.panels.host_open);
    // Same URL at seq 6 focuses/reloads/updates title without duplicating the tab.
    try deliverPreviewSnapshot(&h, id_a,
        \\{"remote":false,"services":[],"openRequest":{"seq":6,"url":"http://localhost:3000/five","title":"Five Updated"}}
    );
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    try testing.expectEqualStrings("Five Updated", h.a.panels.activeTab().?.browser.?.title.text());

    // Different URL at seq 7 opens alongside without crashing.
    try deliverPreviewSnapshot(&h, id_a,
        \\{"remote":false,"services":[],"openRequest":{"seq":7,"url":"http://localhost:3000/seven","title":"Seven"}}
    );
    try testing.expectEqual(@as(usize, 2), h.a.panels.tabs.items.len);
    while (h.a.panels.tabs.items.len > 0) app_panels.closeTab(&h.a, h.a.panels.active);
    h.t.settle(1);
    try expectClosed(&h);

    for ([_][]const u8{
        \\{"remote":false,"services":[],"openRequest":{"seq":3,"url":"http://localhost:3000/three"}}
        ,
        \\{"remote":false,"services":[],"openRequest":{"seq":4,"url":"http://localhost:3000/four"}}
        ,
    }) |stale| {
        try deliverPreviewSnapshot(&h, id_a, stale);
        try expectClosed(&h);
    }

    // Switching to local chat "b": stale delivery on id_a must be ignored, while
    // duplicate seq 5 on chat "b"'s watch MUST open independently of chat "a".
    h.a.openChat("b", null);
    h.t.settle(1);
    try watch(&h);
    const id_b = h.a.previews.watch_id.?;
    try testing.expect(id_b != id_a);
    try deliverPreviewSnapshot(&h, id_a,
        \\{"remote":false,"services":[],"openRequest":{"seq":99,"url":"http://localhost:3000/stale-a"}}
    );
    try expectClosed(&h);
    try deliverPreviewSnapshot(&h, id_b,
        \\{"remote":false,"services":[],"openRequest":{"seq":5,"url":"http://localhost:3000/chat-b-five","title":"B Five"}}
    );
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqualStrings("b", h.a.panels.activeTab().?.browser.?.parent);
    try testing.expectEqualStrings("http://localhost:3000/chat-b-five", h.a.panels.activeTab().?.browser.?.url);

    // Narrow and fullscreen window layout with max 2048-byte URL and 120-char UTF-8 title.
    const prefix = "http://localhost:3000/";
    const pad = try testing.allocator.alloc(u8, 2048 - prefix.len);
    defer testing.allocator.free(pad);
    @memset(pad, 'p');
    var title_120: std.ArrayList(u8) = .empty;
    defer title_120.deinit(testing.allocator);
    for (0..120) |_| try title_120.appendSlice(testing.allocator, "é");
    const max_payload = try std.fmt.allocPrint(testing.allocator, "{{\"remote\":false,\"services\":[],\"openRequest\":{{\"seq\":6,\"url\":\"{s}{s}\",\"title\":\"{s}\"}}}}", .{ prefix, pad, title_120.items });
    defer testing.allocator.free(max_payload);
    h.t.resize(480, 600);
    try deliverPreviewSnapshot(&h, id_b, max_payload);
    h.t.resize(1440, 900);
    h.t.settle(1);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(@as(usize, 2048), h.a.panels.activeTab().?.browser.?.url.len);
}

test "agent open preview accepts u64 seq above i64 max" {
    // Defect D4 (breaker): std.json parses integers > i64::MAX as .number_string,
    // so applySnapshot silently drops valid u64 PreviewOpenRequest.seq values.
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":9223372036854775808,"url":"http://localhost:3000/above-i64-max","title":"High seq"}}
    );
    try testing.expect(h.a.panels.host_open);
    try expectPreview(&h, "http://localhost:3000/above-i64-max");
}

test "agent open preview opens newer seq when host preview pane is expanded" {
    // Defect D5 (breaker): app_browser.sourceOwner passes in_preview=false, so
    // when the user expands the host preview pane, tryAgentOpenPreview records
    // consumed_open_seq and drops the request without opening it.
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":1,"url":"http://localhost:3000/first","title":"First"}}
    );
    try testing.expect(h.a.panels.host_open);
    h.a.view.strip.expanded = .host;
    h.t.settle(1);
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":2,"url":"http://localhost:3000/second","title":"Second"}}
    );
    try testing.expectEqualStrings("http://localhost:3000/second", h.a.panels.activeTab().?.browser.?.url);
}

test "agent open preview rejects control chars and oversized titles from stream" {
    // Defect D7 (breaker): applySnapshot trims openRequest.title but does not
    // reject control characters or titles longer than 120 Unicode codepoints.
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    const id = h.a.previews.watch_id.?;
    try deliverPreviewSnapshot(&h, id,
        \\{"remote":false,"services":[],"openRequest":{"seq":1,"url":"http://localhost:3000/bad-title","title":"line\nbreak"}}
    );
    const tab = h.a.panels.activeTab() orelse return;
    try testing.expect(std.mem.indexOfScalar(u8, tab.browser.?.title.text(), '\n') == null);
}

test "agent open preview handles engine restart resetting sequence to 1" {
    // Defect D8 (breaker): Catalog::next_open_seq resets to 1 on engine restart
    // while Nano retains consumed_open_seq across disconnect/reconnect, so the
    // first open_preview after restart (seq 1) is silently dropped.
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try watch(&h);
    try deliverPreviewSnapshot(&h, h.a.previews.watch_id.?,
        \\{"remote":false,"services":[],"openRequest":{"seq":1,"url":"http://localhost:3000/before-restart","title":"Before"}}
    );
    try testing.expect(h.a.panels.host_open);
    app_panels.closeTab(&h.a, h.a.panels.active);
    h.t.settle(1);
    try expectClosed(&h);

    app_previews.disconnected(&h.a);
    try watch(&h);
    try deliverPreviewSnapshot(&h, h.a.previews.watch_id.?,
        \\{"remote":false,"services":[],"openRequest":{"seq":1,"url":"http://localhost:3000/after-restart","title":"After"}}
    );
    try expectPreview(&h, "http://localhost:3000/after-restart");
}

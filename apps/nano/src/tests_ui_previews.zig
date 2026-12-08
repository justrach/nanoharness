//! End-to-end UI tests for loopback local-preview WKWebView routing and the
//! `WatchPreviews` side-panel / command-palette discovery flow.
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

const embedded_browser_label = if (@import("builtin").os.tag == .macos)
    "Integrated browser"
else
    "The integrated browser is available on macOS.";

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

test "WatchPreviews populates side-panel picker, opens embedded preview, and exposes Design Canvas" {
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

    // Open the empty side-panel picker: Live previews and Design Canvas both appear.
    app_panels.toggleHost(&h.a);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Live previews"));
    try testing.expect(h.t.hasText("next · :3000"));
    try testing.expect(h.t.hasText("vite · :5173"));
    try testing.expect(h.t.hasText("Design Canvas"));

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

    // Show the picker again and click Design Canvas.
    h.a.panels.active = h.a.panels.tabs.items.len;
    h.t.settle(1);
    try h.t.clickText("Design Canvas");
    h.t.settle(1);
    const dtab = h.a.panels.activeTab() orelse return error.MissingDesignTab;
    try testing.expectEqual(app_panels.TabKind.design_canvas, dtab.kind);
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

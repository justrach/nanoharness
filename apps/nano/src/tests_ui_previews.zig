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

test "topbar live preview chip opens loopback preview in one click" {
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
    try h.t.clickText(":3000");
    h.t.settle(1);

    const tab = h.a.panels.activeTab() orelse return error.MissingTopbarPreviewTab;
    try testing.expectEqual(app_panels.TabKind.browser, tab.kind);
    try testing.expectEqualStrings("http://localhost:3000/", tab.browser.?.url);
    try testing.expect(tab.browser.?.usesEmbeddedWebView());
}

test "loopback responsive viewport presets and Send to Design bridge live app into Design Canvas" {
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
    try testing.expect(h.t.hasText("Send to Design"));
    try testing.expect(h.t.hasText("390"));

    // Switch loopback preview to 390px mobile breakpoint and jump straight into Design Canvas.
    try h.t.clickText("390");
    h.t.settle(1);
    try testing.expectEqual(app_browser.Viewport.mobile, b.viewport);

    try h.t.clickText("Send to Design");
    h.t.settle(1);
    const dtab = h.a.panels.activeTab() orelse return error.MissingDesignCanvasTab;
    try testing.expectEqual(app_panels.TabKind.design_canvas, dtab.kind);
    try testing.expectEqual(@import("design_canvas.zig").SourceKind.local_preview, h.a.view.design.source);
    try testing.expectEqual(@import("ux_rules.zig").DesignCanvas.ArtboardPreset.mobile, h.a.view.design.preset);
    try testing.expectEqualStrings("http://localhost:5173/", h.a.view.design.preview_url.text());

    // Deliver a captured PNG snapshot + pin critique and verify Send critique attaches it.
    const png = try @import("design_canvas.zig").renderAnnotatedArtboardPng(testing.allocator, &h.a.view.design, @import("theme.zig").colors(true));
    defer testing.allocator.free(png);
    h.a.view.design.setLocalSnapshot(h.a.gpa, png);
    h.a.view.design.pin_mode = true;
    const pin_ix = h.a.view.design.addPinNorm(0.5, 0.25) orelse return error.PinFailed;
    h.a.view.design.pins[pin_ix].note.set("Tighten hero padding");
    h.a.view.design.focus_pin = null;
    h.t.settle(1);
    try testing.expect(h.t.hasText("Recapture"));

    try h.t.clickText("Send critique to chat");
    h.t.settle(1);
    try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "Target URL: http://localhost:5173/") != null);
    try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "Tighten hero padding") != null);
    try testing.expectEqual(@as(usize, 1), h.a.attachments.items.items.len);
}

test "update_artifact live transcript frame refreshes open artifact tab title and invalidates stale frame URL" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    const aid = "art-0123456789abcdef01234567";
    const initial =
        \\{"reset":[{"id":"m1","role":"assistant","status":"complete","parts":[{"id":"p1","kind":"artifact","artifactId":"art-0123456789abcdef01234567","title":"Draft v1","format":"html","visibility":"private","url":"https://codegraff.com/a/art-0123456789abcdef01234567"}]}]}
    ;
    const p1 = try std.json.parseFromSlice(std.json.Value, testing.allocator, initial, .{});
    defer p1.deinit();
    try h.a.transcript.apply(p1.value);
    @import("app_artifacts.zig").onTranscriptFrame(&h.a, true);

    // Seed an open artifact browser tab with a cached frame URL.
    const b = try app_browser.Browser.create(&h.a, "a");
    b.artifact_id = try h.a.gpa.dupe(u8, aid);
    b.title.set("Draft v1");
    try h.a.panels.tabs.append(h.a.panels.gpa, .{ .kind = .browser, .browser = b, .shown = h.a.panels.bumpShown() });
    h.a.panels.active = h.a.panels.tabs.items.len - 1;
    h.a.panels.host_open = true;
    const entry = h.a.hosted_artifacts.entries.getPtr(aid).?;
    entry.frame_url = try h.a.gpa.dupe(u8, "https://sandbox.artifact.codegraff.com/frame/old");

    // Live upsert after update_artifact changes title & visibility: open tab updates and invalidates old frame_url.
    const updated =
        \\{"upsert":[{"entry":{"id":"m1","role":"assistant","status":"complete","parts":[{"id":"p1","kind":"artifact","artifactId":"art-0123456789abcdef01234567","title":"Draft v2","format":"html","visibility":"public","url":"https://codegraff.com/a/art-0123456789abcdef01234567"}]}}]}
    ;
    const p2 = try std.json.parseFromSlice(std.json.Value, testing.allocator, updated, .{});
    defer p2.deinit();
    try h.a.transcript.apply(p2.value);
    @import("app_artifacts.zig").onTranscriptFrame(&h.a, false);

    try testing.expectEqualStrings("Draft v2", b.title.text());
    try testing.expect(entry.frame_url == null);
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

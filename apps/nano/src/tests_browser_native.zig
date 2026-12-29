//! Real WebKit, hidden and with synthetic pages and an ephemeral data store.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const testing = std.testing;

const Probe = struct {
    changes: usize = 0,
    fn changed(ctx: *anyopaque) void {
        const p: *Probe = @ptrCast(@alignCast(ctx));
        p.changes += 1;
    }
};

fn prepareAppKit() void {
    _ = nanoui.objc.msg(nanoui.objc.Object, nanoui.objc.class("NSApplication"), "sharedApplication", .{});
}

test "context preview fades the actual WebKit view without resizing it" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    prepareAppKit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(home);
    var probe: Probe = .{};
    const n = try @import("browser_native.zig").Native.create(testing.allocator, testing.io, home, .{ .ctx = &probe, .changed = Probe.changed });
    defer n.destroy();
    const parent = objc.msg(objc.Object, objc.alloc("NSView"), "initWithFrame:", .{objc.CGRect{ .size = .{ .width = 520, .height = 600 } }});
    defer objc.release(parent);
    n.mount(parent, .{ .x = 0, .y = 72, .w = 520, .h = 528 });
    const frame = objc.msg(objc.CGRect, n.view, "frame", .{});
    for ([_]f32{ 0, 0.5, 1 }) |progress| {
        n.setReveal(progress);
        try testing.expectEqual(@as(f64, progress), objc.msg(f64, n.view, "alphaValue", .{}));
        try testing.expectEqual(frame, objc.msg(objc.CGRect, n.view, "frame", .{}));
    }
}

test "the native Browser renders a generated page without injecting an app bridge" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    prepareAppKit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const id = "0123456789abcdef0123456789abcdef";
    try tmp.dir.createDirPath(testing.io, ".graff/views");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = ".graff/views/" ++ id ++ ".html", .data = "<!doctype html><title>Synthetic generated page</title><script>document.title='Synthetic page ready'</script><p>Only made-up data.</p>" });
    const home = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(home);
    var probe: Probe = .{};
    const native = try @import("browser_native.zig").Native.create(testing.allocator, testing.io, home, .{ .ctx = &probe, .changed = Probe.changed });
    defer native.destroy();
    const parent = objc.msg(objc.Object, objc.alloc("NSView"), "initWithFrame:", .{objc.CGRect{ .size = .{ .width = 520, .height = 600 } }});
    defer objc.release(parent);
    native.mount(parent, .{ .x = 0, .y = 38, .w = 520, .h = 500 });
    try testing.expect(native.visible);
    try testing.expect(native.allowsBackForwardGestures());
    native.navigate("graff-view://html/" ++ id);
    try testing.expect(!native.allowsBackForwardGestures());
    nanoui.runFor(3);
    try testing.expectEqualStrings("Synthetic page ready", native.title());
    try testing.expect(probe.changes > 0);
    const config = objc.msg(objc.Object, native.view, "configuration", .{});
    const content = objc.msg(objc.Object, config, "userContentController", .{});
    const scripts = objc.msg(objc.Object, content, "userScripts", .{});
    try testing.expectEqual(@as(objc.NSUInteger, 0), objc.msg(objc.NSUInteger, scripts, "count", .{}));
    native.show(false);
    try testing.expect(!native.visible);
    try testing.expect(objc.msg(objc.BOOL, native.view, "isHidden", .{}));
}

const App = @import("app.zig").App;
const app_browser = @import("app_browser.zig");
const Browser = app_browser.Browser;

fn zoomKey(menu: *nanoui.Menu, key: []const u8, code: u16) bool {
    const objc = nanoui.objc;
    const event = objc.msg(objc.Object, objc.class("NSEvent"), "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:", .{
        @as(objc.NSUInteger, 10), objc.CGPoint{}, @as(objc.NSUInteger, 1 << 20), @as(f64, 0), @as(objc.NSInteger, 0), @as(?objc.Object, null), objc.nsString(key), objc.nsString(key), objc.NO, code,
    });
    return objc.msg(objc.BOOL, menu.ns, "performKeyEquivalent:", .{event});
}

fn fixtureBrowser(a: *App, home: []const u8, parent: nanoui.objc.Object, probe: *Probe) !*Browser {
    @import("app_browser.zig").openLink(a, "zoom-fixture", "http://localhost:31997/synthetic");
    @import("app_browser.zig").settleFrame(a);
    const b = a.panels.tabs.items[a.panels.active].browser.?;
    const n = try @import("browser_native.zig").Native.create(testing.allocator, testing.io, home, .{ .ctx = probe, .changed = Probe.changed });
    b.native = n;
    n.mount(parent, .{ .x = 0, .y = 0, .w = 520, .h = 400 });
    n.navigate("graff-view://html/0123456789abcdef0123456789abcdef");
    return b;
}

test "design browser: reset zoom keeps the selected CSS width in a narrow WebKit pane" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    prepareAppKit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, ".graff/views");
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = ".graff/views/0123456789abcdef0123456789abcdef.html",
        .data = "<!doctype html><title>Layout ready</title><style>body{margin:0}</style><main>Sample layout</main>",
    });
    const home = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(home);
    const parent = objc.msg(objc.Object, objc.alloc("NSView"), "initWithFrame:", .{objc.CGRect{ .size = .{ .width = 640, .height = 800 } }});
    defer objc.release(parent);
    var probe: Probe = .{};
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.openChat("zoom-fixture", null);
    const b = try fixtureBrowser(&a, home, parent, &probe);
    const n = b.native.?;
    try waitForTitle(n, "Layout ready");
    try testing.expect(b.isLocalPreview());
    for ([_]bool{ false, true }) |web_preview| {
        b.web_preview = web_preview;
        for ([_]struct { app_browser.Viewport, f32, []const u8 }{
            .{ .desktop, 630, "1440" },
            .{ .tablet, 480, "768" },
            .{ .desktop, 315, "1440" },
            .{ app_browser.Viewport.parse("1024").?, 512, "1024" },
            .{ .mobile, 630, "390" },
            .{ .fill, 630, "630" },
        }) |case| {
            const preset, const width, const css_width = case;
            b.viewport = preset;
            const rect = app_browser.viewportRect(.{ .x = 0, .y = 0, .w = width, .h = 760 }, preset);
            n.mount(parent, rect);
            b.applyZoom(.in);
            b.applyZoom(.reset);
            try testing.expectApproxEqAbs(@as(f64, b.zoom), 1.0, 0.0001);
            try testing.expectApproxEqAbs(@as(f64, rect.w) / (preset.widthPx() orelse rect.w), n.pageZoom(), 0.0001);
            objc.msg(void, n.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString("document.title = String(window.innerWidth)"), @as(?*anyopaque, null) });
            try waitForTitle(n, css_width);
        }
    }
}

test "browser zoom shortcuts route native menu and UI keys to the focused visible WebKit page" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    prepareAppKit();
    @import("theme.zig").registerFonts();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, ".graff/views");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = ".graff/views/0123456789abcdef0123456789abcdef.html", .data = "<!doctype html><title>Synthetic zoom fixture</title><p>Made-up zoom target.</p>" });
    const home = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(home);
    const window = objc.msg(objc.Object, objc.alloc("NSWindow"), "initWithContentRect:styleMask:backing:defer:", .{ objc.CGRect{ .size = .{ .width = 520, .height = 400 } }, @as(objc.NSUInteger, 0), @as(objc.NSUInteger, 2), objc.NO });
    defer objc.release(window);
    const parent = objc.msg(objc.Object, window, "contentView", .{});
    // The two paths share App's production routing, not test-only zoom logic.
    for ([_]bool{ true, false }) |native_menu| {
        var a: App = .init(testing.allocator, testing.io, 1);
        defer a.deinit();
        a.openChat("zoom-fixture", null);
        var t: nanoui.ui.Tester = undefined;
        try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1400, .height = 900 });
        defer t.deinit();
        t.settle(1);
        var probe: Probe = .{};
        const inactive = try fixtureBrowser(&a, home, parent, &probe);
        inactive.native.?.show(false);
        const focused = try fixtureBrowser(&a, home, parent, &probe);
        nanoui.runFor(3);
        try testing.expectEqualStrings("Synthetic zoom fixture", focused.native.?.title());
        try testing.expectEqualStrings("Synthetic zoom fixture", inactive.native.?.title());
        const config = objc.msg(objc.Object, focused.native.?.view, "configuration", .{});
        const store = objc.msg(objc.Object, config, "websiteDataStore", .{});
        try testing.expect(!objc.msg(objc.BOOL, store, "isPersistent", .{}));
        const items = @import("native_menu.zig").viewItems(&a);
        const menu = try nanoui.Menu.create(testing.allocator, "Fixture", &.{.{ .role = .view_menu, .submenu = &items }});
        defer menu.destroy();
        for ([_]struct { key: []const u8, code: u16, zoom: f64 }{
            .{ .key = "=", .code = 24, .zoom = 1.1 },
            .{ .key = "-", .code = 27, .zoom = 1.0 },
            .{ .key = "=", .code = 24, .zoom = 1.1 },
            .{ .key = "0", .code = 29, .zoom = 1.0 },
        }) |key| {
            if (native_menu) try testing.expect(zoomKey(menu, key.key, key.code)) else try testing.expect(t.shortcut(.{ .key = key.key[0], .cmd = true }));
            try testing.expectApproxEqAbs(key.zoom, focused.native.?.pageZoom(), 1e-12);
            try testing.expectApproxEqAbs(key.zoom, focused.zoom, 1e-12);
            try testing.expectEqual(@as(f32, 16), a.settings.uiFontSize());
            try testing.expectApproxEqAbs(@as(f64, 1), inactive.native.?.pageZoom(), 1e-12);
        }
        // A click in WebKit changes AppKit's responder without a UI event.
        // Native focus must still win even if the strip last focused chat.
        a.view.strip.focused = .{ .chat = 0 };
        try testing.expect(objc.msg(objc.BOOL, window, "makeFirstResponder:", .{focused.native.?.view}));
        if (native_menu) try testing.expect(zoomKey(menu, "=", 24)) else try testing.expect(t.shortcut(.{ .key = '=', .cmd = true }));
        try testing.expectApproxEqAbs(@as(f64, 1.1), focused.native.?.pageZoom(), 1e-12);
        try testing.expectEqual(@as(f32, 16), a.settings.uiFontSize());
        if (native_menu) try testing.expect(zoomKey(menu, "0", 29)) else try testing.expect(t.shortcut(.{ .key = '0', .cmd = true }));
        try testing.expect(objc.msg(objc.BOOL, window, "makeFirstResponder:", .{@as(?objc.Object, null)}));
        // A visible but unfocused browser, a hidden native view, and a closed
        // host panel must not steal app text zoom. Stale host focus is covered.
        for (0..3) |state| {
            a.panels.host_open = state != 2;
            a.view.strip.focused = if (state == 0) .{ .chat = 0 } else .host;
            focused.native.?.show(state != 1);
            if (native_menu) try testing.expect(zoomKey(menu, "=", 24)) else try testing.expect(t.shortcut(.{ .key = '=', .cmd = true }));
            try testing.expectEqual(@as(f32, 18), a.settings.uiFontSize());
            try testing.expectApproxEqAbs(@as(f64, 1), focused.native.?.pageZoom(), 1e-12);
            if (native_menu) try testing.expect(zoomKey(menu, "0", 29)) else try testing.expect(t.shortcut(.{ .key = '0', .cmd = true }));
            try testing.expectEqual(@as(f32, 16), a.settings.uiFontSize());
        }
    }
}

fn waitForTitle(native: *const app_browser.Native, expected: []const u8) !void {
    const deadline = std.Io.Clock.awake.now(testing.io).addDuration(.fromSeconds(5));
    while (!std.mem.eql(u8, expected, native.title())) {
        if (std.Io.Clock.awake.now(testing.io).compare(.gte, deadline)) break;
        const pool = nanoui.objc.Pool.push();
        defer pool.pop();
        nanoui.runFor(0.01);
    }
    try testing.expectEqualStrings(expected, native.title());
}

const HiddenPreview = struct {
    const objc = nanoui.objc;
    const button: objc.CGPoint = .{ .x = 50, .y = 32 };
    const input: objc.CGPoint = .{ .x = 50, .y = 80 };

    fn windowPoint(native: *const app_browser.Native, point: objc.CGPoint) objc.CGPoint {
        const bounds = objc.msg(objc.CGRect, native.view, "bounds", .{});
        const flipped = objc.msg(objc.BOOL, native.view, "isFlipped", .{});
        return objc.msg(objc.CGPoint, native.view, "convertPoint:toView:", .{
            objc.CGPoint{ .x = point.x, .y = if (flipped) point.y else bounds.size.height - point.y },
            @as(?objc.Object, null),
        });
    }

    fn settleLayout(surface: *nanoui.Surface, browser: *const Browser) !nanoui.ui.Rect {
        // Native sync during the build consumes the preceding layout's rects.
        surface.frame();
        surface.frame();
        const body = surface.ctx.rects.get(browser.body_node) orelse return error.NoBrowserBody;
        const native = browser.native orelse return error.NoNativePreview;
        try testing.expectEqual(body, native.rect orelse return error.NoNativeRect);
        return body;
    }

    fn themeFrame(window: objc.Object) !objc.Object {
        const content = objc.msg(objc.Object, window, "contentView", .{});
        return objc.msg(?objc.Object, content, "superview", .{}) orelse error.NoThemeFrame;
    }

    fn hit(window: objc.Object, location: objc.CGPoint) !objc.Object {
        const frame = try themeFrame(window);
        const parent = objc.msg(?objc.Object, frame, "superview", .{});
        // hitTest: takes a point in the receiver's superview (window base
        // coordinates if the theme frame has no superview).
        const p = if (parent) |v| objc.msg(objc.CGPoint, v, "convertPoint:fromView:", .{ location, @as(?objc.Object, null) }) else location;
        return objc.msg(?objc.Object, frame, "hitTest:", .{p}) orelse error.NoWindowHit;
    }

    fn inPreview(view: objc.Object, native: *const app_browser.Native) bool {
        return view == native.view or objc.msg(objc.BOOL, view, "isDescendantOf:", .{native.view});
    }

    fn expectChrome(window: objc.Object, native: *const app_browser.Native, body: nanoui.ui.Rect) !void {
        // Halfway up the address bar, immediately above the body.
        try testing.expect(body.y > 19);
        const content = objc.msg(objc.Object, window, "contentView", .{});
        const location = objc.msg(objc.CGPoint, content, "convertPoint:toView:", .{
            objc.CGPoint{ .x = body.x + body.w / 2, .y = body.y - 19 }, @as(?objc.Object, null),
        });
        const target = try hit(window, location);
        try testing.expect(!inPreview(target, native));
        try testing.expectEqual(content, target);
    }

    fn click(surface: *nanoui.Surface, native: *const app_browser.Native, body: nanoui.ui.Rect, point: objc.CGPoint) !void {
        const window = surface.window.nswindow;
        const location = windowPoint(native, point);
        const p = surface.toView(location);
        try testing.expect(p.x >= body.x and p.x < body.x + body.w and p.y >= body.y and p.y < body.y + body.h);
        const target = try hit(window, location);
        if (!inPreview(target, native)) {
            const name = objc.msg(objc.Object, target, "className", .{});
            std.debug.print("Browser body hit {s} instead of WebKit\n", .{objc.fromNSString(name)});
            return error.BrowserBodyDidNotHitWebKit;
        }
        // Deliver only to the window hierarchy's hit target, not the global
        // event queue or NSWindow's window-ordering path.
        const number = objc.msg(objc.NSInteger, window, "windowNumber", .{});
        for ([_]objc.NSUInteger{ 1, 2 }) |kind| { // leftMouseDown, leftMouseUp
            const event = objc.msg(objc.Object, objc.class("NSEvent"), "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:", .{
                kind, location, @as(objc.NSUInteger, 0), @as(f64, 0), number, @as(?objc.Object, null), @as(objc.NSInteger, 0), @as(objc.NSInteger, 1), @as(f32, if (kind == 1) 1 else 0),
            });
            objc.msg(void, target, if (kind == 1) "mouseDown:" else "mouseUp:", .{event});
        }
    }

    fn typeX(window: objc.Object, native: *const app_browser.Native) !void {
        const event = objc.msg(objc.Object, objc.class("NSEvent"), "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:", .{
            @as(objc.NSUInteger, 10),                              objc.CGPoint{},          @as(objc.NSUInteger, 0), @as(f64, 0),
            objc.msg(objc.NSInteger, window, "windowNumber", .{}), @as(?objc.Object, null), objc.nsString("x"),      objc.nsString("x"),
            objc.NO,                                               @as(u16, 7),
        });
        // The preceding click must have moved the responder into WebKit;
        // do not repair focus just to get a successful DOM input event.
        const target = objc.msg(objc.Object, window, "firstResponder", .{});
        try testing.expect(target == native.view or objc.msg(objc.BOOL, target, "isKindOfClass:", .{objc.class("NSView")}) and
            objc.msg(objc.BOOL, target, "isDescendantOf:", .{native.view}));
        objc.msg(void, target, "keyDown:", .{event});
    }
};

test "the native Browser delivers input to a saved generated page without an engine" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    prepareAppKit();
    // HTTP(S), including localhost, routes to browse Connected Apps. A saved
    // generated page exercises the production embedded WebKit path offline.
    const id = "0123456789abcdef0123456789abcdef";
    const address = "graff-view://html/" ++ id;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, ".graff/views");
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = ".graff/views/" ++ id ++ ".html",
        .data =
        \\<!doctype html><title></title>
        \\<style>body { margin: 16px; } button, input { box-sizing: border-box; display: block; width: 180px; height: 36px; margin: 0 0 12px; }</style>
        \\<button type="button">Count</button><input aria-label="Fixture text"><output>count=0; text=</output>
        \\<script>
        \\const button = document.querySelector('button'), field = document.querySelector('input');
        \\const output = document.querySelector('output');
        \\let count = 0;
        \\function show() { document.title = output.textContent = `count=${count}; text=${field.value}`; }
        \\button.addEventListener('click', event => { if (event.isTrusted) { ++count; show(); } });
        \\field.addEventListener('focus', () => { document.title = 'Fixture input focused'; });
        \\field.addEventListener('input', event => { if (event.isTrusted) show(); });
        \\document.title = 'Synthetic generated preview ready';
        \\</script>
        ,
    });
    const home = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(home);
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HOME", home);
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.env = &env;
    a.offscreen = true;
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"preview-fixture","deviceId":"synthetic-local","title":"Synthetic preview","archived":false}]
    , .{});
    defer chats.deinit();
    try a.chats.replace(chats.value);
    a.device_id = try testing.allocator.dupe(u8, "synthetic-local");
    a.openChat("preview-fixture", null);
    app_browser.openSaved(&a, "preview-fixture", @import("saved_view.zig").View.init(.html, id).?);
    app_browser.settleFrame(&a);
    const preview_tab = a.panels.active;
    const browser = (a.panels.activeTab() orelse return error.NoBrowserTab).browser orelse return error.NoBrowserTab;
    try testing.expect(browser.native == null);

    // Same native hierarchy as the app, but never ordered or made key. The
    // synthetic runtime installs no application delegate and starts no engine.
    const nsapp = objc.msg(objc.Object, objc.class("NSApplication"), "sharedApplication", .{});
    var runtime: nanoui.App = .{
        .gpa = testing.allocator,
        .io = testing.io,
        .options = .{ .quit_on_last_window_closed = false },
        .nsapp = nsapp,
        .delegate = nsapp,
        .flags = .{ .hidden = true },
    };
    const window = try runtime.newWindow(.{
        .width = 1400,
        .height = 900,
        .visible = false,
        .title_bar = .hidden,
        .theme = @import("theme.zig").ui(false),
        .content = .{ .view = .init(&a, @import("view.zig").view) },
    });
    defer {
        a.window = null;
        runtime.running = true;
        window.close();
        nanoui.runFor(0.1);
        runtime.windows.deinit(testing.allocator);
    }
    a.window = window;
    const surface = window.surface.?;
    try testing.expect(!objc.msg(objc.BOOL, window.nswindow, "isVisible", .{}));
    try testing.expect(!objc.msg(objc.BOOL, window.nswindow, "isKeyWindow", .{}));
    const body = try HiddenPreview.settleLayout(surface, browser);
    const native = browser.native orelse return error.NoNativePreview;
    try testing.expect(native.visible);
    // This route locks navigation to the saved page and uses no app bridge or
    // persistent website data. The native view is created by the real layout.
    try testing.expect(!native.allowsBackForwardGestures());
    const config = objc.msg(objc.Object, native.view, "configuration", .{});
    const store = objc.msg(objc.Object, config, "websiteDataStore", .{});
    try testing.expect(!objc.msg(objc.BOOL, store, "isPersistent", .{}));
    const controller = objc.msg(objc.Object, config, "userContentController", .{});
    const scripts = objc.msg(objc.Object, controller, "userScripts", .{});
    try testing.expectEqual(@as(objc.NSUInteger, 0), objc.msg(objc.NSUInteger, scripts, "count", .{}));
    try waitForTitle(native, "Synthetic generated preview ready");
    try testing.expectEqualStrings(address, native.url());

    objc.msg(void, try HiddenPreview.themeFrame(window.nswindow), "layoutSubtreeIfNeeded", .{});
    try HiddenPreview.expectChrome(window.nswindow, native, body);
    try HiddenPreview.click(surface, native, body, HiddenPreview.button);
    try waitForTitle(native, "count=1; text=");
    try HiddenPreview.click(surface, native, body, HiddenPreview.input);
    try waitForTitle(native, "Fixture input focused");
    try HiddenPreview.typeX(window.nswindow, native);
    try waitForTitle(native, "count=1; text=x");

    app_browser.openBlank(&a);
    app_browser.settleFrame(&a);
    try testing.expect(a.panels.active != preview_tab);
    surface.frame();
    try testing.expect(!native.visible);
    try testing.expect(objc.msg(objc.BOOL, native.view, "isHidden", .{}));
    try testing.expect(a.panels.activeTab().?.browser.?.native == null);
    @import("app_panels.zig").showTab(&a, preview_tab);
    const restored_body = try HiddenPreview.settleLayout(surface, browser);
    try testing.expectEqual(native, browser.native.?);
    try testing.expect(native.visible);
    objc.msg(void, try HiddenPreview.themeFrame(window.nswindow), "layoutSubtreeIfNeeded", .{});
    try HiddenPreview.expectChrome(window.nswindow, native, restored_body);
    try HiddenPreview.click(surface, native, restored_body, HiddenPreview.button);
    try waitForTitle(native, "count=2; text=x");
    try HiddenPreview.click(surface, native, restored_body, HiddenPreview.input);
    try waitForTitle(native, "Fixture input focused");
    try HiddenPreview.typeX(window.nswindow, native);
    try waitForTitle(native, "count=2; text=xx");
    try testing.expect(!objc.msg(objc.BOOL, window.nswindow, "isVisible", .{}));
    try testing.expect(!objc.msg(objc.BOOL, window.nswindow, "isKeyWindow", .{}));

    const Native = app_browser.Native;
    native.setZoom(Native.nextZoom(native.pageZoom(), .out));
    try testing.expectApproxEqAbs(@as(f64, 0.9090909090909091), native.pageZoom(), 1e-12);
    native.setZoom(Native.nextZoom(native.pageZoom(), .in));
    try testing.expectApproxEqAbs(@as(f64, 1.0), native.pageZoom(), 1e-12);
    native.setZoom(Native.nextZoom(native.pageZoom(), .in));
    try testing.expectApproxEqAbs(@as(f64, 1.1), native.pageZoom(), 1e-12);
    native.setZoom(Native.nextZoom(native.pageZoom(), .reset));
    try testing.expectApproxEqAbs(@as(f64, 1.0), native.pageZoom(), 1e-12);
}

/// The Artifacts pane over real WebKit: generated pages saved as graff saves
/// them, and hosted artifacts that are never given a frame URL, so nothing
/// loads from the network.
const ArtifactPane = struct {
    const objc = nanoui.objc;
    const chat = "artifact-fixture";
    const counter_id = "0123456789abcdef0123456789abcdef";
    const chart_id = "fedcba9876543210fedcba9876543210";
    const art1 = "art-0123456789abcdef01234567";
    const art2 = "art-89abcdef0123456789abcdef";
    /// Laid out where `HiddenPreview.button` and `.input` click.
    const counter_html =
        \\<!doctype html><title>Synthetic counter</title>
        \\<style>body { margin: 16px; font: 14px -apple-system, sans-serif; } button, input { box-sizing: border-box; display: block; width: 180px; height: 36px; margin: 0 0 12px; }</style>
        \\<button type="button">Count</button><input aria-label="Fixture text"><output>count=0; text=</output>
        \\<p>Made-up data for a hidden test.</p>
        \\<script>
        \\const button = document.querySelector('button'), field = document.querySelector('input');
        \\const output = document.querySelector('output');
        \\let count = 0;
        \\function show() { document.title = output.textContent = `count=${count}; text=${field.value}`; }
        \\button.addEventListener('click', event => { if (event.isTrusted) { ++count; show(); } });
        \\field.addEventListener('focus', () => { document.title = 'Fixture input focused'; });
        \\field.addEventListener('input', event => { if (event.isTrusted) show(); });
        \\document.title = 'Synthetic counter ready';
        \\</script>
    ;
    const chart_html =
        \\<!doctype html><title>Synthetic weekly chart</title>
        \\<style>body { margin: 24px; font: 14px -apple-system, sans-serif; color: #1d1d1f; } h1 { font-size: 20px; margin: 0 0 4px; } p { color: #6e6e73; margin: 0 0 16px; }
        \\.bar { height: 22px; border-radius: 5px; margin: 0 0 10px; background: #6e56cf; color: white; font-size: 12px; line-height: 22px; padding-left: 8px; }</style>
        \\<h1>Synthetic weekly chart</h1><p>Made-up numbers for a hidden test.</p>
        \\<div class="bar" style="width: 62%">Mon 62</div><div class="bar" style="width: 88%">Tue 88</div>
        \\<div class="bar" style="width: 41%">Wed 41</div><div class="bar" style="width: 73%">Thu 73</div>
        \\<script>document.title = 'Synthetic chart ready';</script>
    ;

    const Part = union(enum) {
        page: struct { id: []const u8, html: []const u8 },
        hosted: struct { id: []const u8, title: []const u8 },
    };

    /// A transcript frame for the selected chat, read as `App.onDoc` reads one.
    fn push(a: *App, parts: []const Part, reset: bool) !void {
        const gpa = testing.allocator;
        var body: std.ArrayList(u8) = .empty;
        defer body.deinit(gpa);
        for (parts, 0..) |p, i| {
            if (i > 0) try body.append(gpa, ',');
            const text = switch (p) {
                .page => |x| blk: {
                    const html = try std.json.Stringify.valueAlloc(gpa, x.html, .{});
                    defer gpa.free(html);
                    break :blk try std.fmt.allocPrint(gpa, "{{\"id\":\"page-{s}\",\"kind\":\"tool\",\"resolved\":true,\"isError\":false,\"call\":{{\"kind\":\"unknown\",\"name\":\"render_html\",\"input\":{{\"html\":{s}}}}},\"view\":{{\"kind\":\"html\",\"id\":\"{s}\"}}}}", .{ x.id[0..8], html, x.id });
                },
                .hosted => |x| try std.fmt.allocPrint(gpa, "{{\"id\":\"show-artifact:{s}\",\"kind\":\"artifact\",\"artifactId\":\"{s}\",\"title\":\"{s}\",\"format\":\"html\",\"visibility\":\"private\",\"url\":\"https://codegraff.com/a/{s}\"}}", .{ x.id, x.id, x.title, x.id }),
            };
            defer gpa.free(text);
            try body.appendSlice(gpa, text);
        }
        const text = if (reset)
            try std.fmt.allocPrint(gpa, "{{\"reset\":[{{\"id\":\"m1\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{s}]}}]}}", .{body.items})
        else
            try std.fmt.allocPrint(gpa, "{{\"upsert\":[{{\"entry\":{{\"id\":\"m1\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{s}]}}}}]}}", .{body.items});
        defer gpa.free(text);
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, text, .{});
        defer parsed.deinit();
        try a.transcript.apply(parsed.value);
        @import("app_artifact_viewer.zig").onTranscriptFrame(a, reset);
    }

    const Count = struct { all: usize = 0, shown: usize = 0 };

    /// The web views in the window, and how many of them are on show.
    fn webViews(window: objc.Object) Count {
        const content = objc.msg(objc.Object, window, "contentView", .{});
        const views = objc.msg(objc.Object, content, "subviews", .{});
        const web = objc.class("WKWebView");
        var out: Count = .{};
        var i: objc.NSUInteger = 0;
        while (i < objc.msg(objc.NSUInteger, views, "count", .{})) : (i += 1) {
            const v = objc.msg(objc.Object, views, "objectAtIndex:", .{i});
            if (!objc.msg(objc.BOOL, v, "isKindOfClass:", .{web})) continue;
            out.all += 1;
            if (!objc.msg(objc.BOOL, v, "isHidden", .{})) out.shown += 1;
        }
        return out;
    }

    fn hasText(surface: *nanoui.Surface, s: []const u8) bool {
        for (surface.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, s)) return true,
            else => {},
        };
        return false;
    }

    const Shot = struct {
        png: ?[]u8 = null,
        fn done(ctx: *anyopaque, bytes: []const u8) void {
            const s: *Shot = @ptrCast(@alignCast(ctx));
            s.png = testing.allocator.dupe(u8, bytes) catch null;
        }
    };

    extern "c" fn CFDataCreate(alloc: ?*anyopaque, bytes: [*]const u8, len: isize) ?*anyopaque;
    extern "c" fn CFRelease(ref: *anyopaque) void;
    extern "c" fn CGImageSourceCreateWithData(data: *anyopaque, options: ?*anyopaque) ?*anyopaque;
    extern "c" fn CGImageSourceCreateImageAtIndex(src: *anyopaque, index: usize, options: ?*anyopaque) ?*anyopaque;
    extern "c" fn CGImageRelease(image: *anyopaque) void;
    extern "c" const kCGColorSpaceSRGB: *anyopaque;
    extern "c" fn CGColorSpaceCreateWithName(name: *anyopaque) ?*anyopaque;
    extern "c" fn CGColorSpaceRelease(space: *anyopaque) void;
    extern "c" fn CGBitmapContextCreate(data: ?*anyopaque, w: usize, h: usize, bpc: usize, bpr: usize, space: ?*anyopaque, info: u32) ?*anyopaque;
    extern "c" fn CGContextDrawImage(ctx: *anyopaque, rect: objc.CGRect, image: *anyopaque) void;
    extern "c" fn CGContextRelease(ctx: *anyopaque) void;

    /// WebKit's own picture of the page, drawn over `body` in the frame.
    fn paste(native: *app_browser.Native, pixels: anytype, body: nanoui.ui.Rect, scale: f32) !void {
        var shot: Shot = .{};
        native.captureSnapshot(&shot, Shot.done);
        const deadline = std.Io.Clock.awake.now(testing.io).addDuration(.fromSeconds(5));
        while (shot.png == null and std.Io.Clock.awake.now(testing.io).compare(.lt, deadline)) {
            const pool = objc.Pool.push();
            defer pool.pop();
            nanoui.runFor(0.01);
        }
        const png = shot.png orelse return error.NoWebKitSnapshot;
        defer testing.allocator.free(png);
        const data = CFDataCreate(null, png.ptr, @intCast(png.len)) orelse return error.NoWebKitSnapshot;
        defer CFRelease(data);
        const src = CGImageSourceCreateWithData(data, null) orelse return error.NoWebKitSnapshot;
        defer CFRelease(src);
        const image = CGImageSourceCreateImageAtIndex(src, 0, null) orelse return error.NoWebKitSnapshot;
        defer CGImageRelease(image);
        const x: usize = @intFromFloat(@round(body.x * scale));
        const y: usize = @intFromFloat(@round(body.y * scale));
        const w = @min(@as(usize, @intFromFloat(@round(body.w * scale))), pixels.width - x);
        const h = @min(@as(usize, @intFromFloat(@round(body.h * scale))), pixels.height - y);
        const space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB) orelse return error.ColorSpace;
        defer CGColorSpaceRelease(space);
        // Premultiplied BGRA rows of the frame, from the body's corner.
        const ctx = CGBitmapContextCreate(@ptrCast(pixels.bytes.ptr + (y * pixels.width + x) * 4), w, h, 8, pixels.width * 4, space, 2 | (2 << 12)) orelse return error.BitmapContext;
        defer CGContextRelease(ctx);
        CGContextDrawImage(ctx, .{ .origin = .{ .x = 0, .y = 0 }, .size = .{ .width = @floatFromInt(w), .height = @floatFromInt(h) } }, image);
    }

    /// With `NANO_AV_SNAP_DIR` set: the window as the person sees it, the
    /// app drawn offscreen and the page WebKit drew in the pane's body.
    fn snap(a: *App, native: ?*app_browser.Native, body: ?nanoui.ui.Rect, name: []const u8) !void {
        const dir = std.c.getenv("NANO_AV_SNAP_DIR") orelse return;
        const gpa = testing.allocator;
        var t: nanoui.ui.Tester = undefined;
        try t.init(gpa, .init(a, @import("view.zig").view), .{ .width = 1400, .height = 900, .scale = 2, .theme = @import("theme.zig").ui(false) });
        defer t.deinit();
        t.settle(2);
        const pixels = try t.render(gpa);
        defer pixels.deinit(gpa);
        if (native) |n| if (body) |r| paste(n, pixels, r, 2) catch |e| std.debug.print("artifact viewer: {s} has no WebKit pixels ({s})\n", .{ name, @errorName(e) });
        var buf: [1024]u8 = undefined;
        const path = try std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name });
        try nanoui.ui.png.writePng(gpa, testing.io, path, pixels);
    }
};

test "artifact viewer: the hidden pane shows generated pages in real WebKit, follows live items and swaps web views" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const P = ArtifactPane;
    const fx = @import("app_artifact_viewer.zig");
    const pool = objc.Pool.push();
    defer pool.pop();
    prepareAppKit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, ".graff/views");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = ".graff/views/" ++ P.counter_id ++ ".html", .data = P.counter_html });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = ".graff/views/" ++ P.chart_id ++ ".html", .data = P.chart_html });
    const home = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(home);
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HOME", home);
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.env = &env;
    a.offscreen = true;
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"artifact-fixture","deviceId":"synthetic-local","title":"Synthetic artifacts","archived":false}]
    , .{});
    defer chats.deinit();
    try a.chats.replace(chats.value);
    a.device_id = try testing.allocator.dupe(u8, "synthetic-local");
    a.openChat(P.chat, null);

    // History holds one page: it is recorded, and nothing opens.
    const counter: P.Part = .{ .page = .{ .id = P.counter_id, .html = P.counter_html } };
    try P.push(&a, &.{counter}, true);
    try testing.expect(fx.tabIndex(&a, P.chat) == null);
    // The card's Open: the pane shows the page, not a browser tab.
    app_browser.openSaved(&a, P.chat, @import("saved_view.zig").View.init(.html, P.counter_id).?);
    app_browser.settleFrame(&a);
    try testing.expect(a.panels.pending_browser == null);
    const tab_ix = fx.tabIndex(&a, P.chat) orelse return error.NoArtifactsTab;
    try testing.expectEqual(tab_ix, a.panels.active);
    try testing.expect(a.panels.host_open);
    const first = a.panels.tabs.items[tab_ix].browser orelse return error.NoArtifactView;
    try testing.expect(first.native == null);

    // As the Browser test above: never ordered or made key, no delegate, no engine.
    const nsapp = objc.msg(objc.Object, objc.class("NSApplication"), "sharedApplication", .{});
    var runtime: nanoui.App = .{
        .gpa = testing.allocator,
        .io = testing.io,
        .options = .{ .quit_on_last_window_closed = false },
        .nsapp = nsapp,
        .delegate = nsapp,
        .flags = .{ .hidden = true },
    };
    const window = try runtime.newWindow(.{
        .width = 1400,
        .height = 900,
        .visible = false,
        .title_bar = .hidden,
        .theme = @import("theme.zig").ui(false),
        .content = .{ .view = .init(&a, @import("view.zig").view) },
    });
    defer {
        a.window = null;
        runtime.running = true;
        window.close();
        nanoui.runFor(0.1);
        runtime.windows.deinit(testing.allocator);
    }
    a.window = window;
    const surface = window.surface.?;
    try testing.expect(!objc.msg(objc.BOOL, window.nswindow, "isVisible", .{}));
    try testing.expect(!objc.msg(objc.BOOL, window.nswindow, "isKeyWindow", .{}));

    const body = try HiddenPreview.settleLayout(surface, first);
    const native = first.native orelse return error.NoNativePreview;
    try testing.expect(native.visible);
    try testing.expect(!native.allowsBackForwardGestures());
    const config = objc.msg(objc.Object, native.view, "configuration", .{});
    const store = objc.msg(objc.Object, config, "websiteDataStore", .{});
    try testing.expect(!objc.msg(objc.BOOL, store, "isPersistent", .{}));
    const controller = objc.msg(objc.Object, config, "userContentController", .{});
    const scripts = objc.msg(objc.Object, controller, "userScripts", .{});
    try testing.expectEqual(@as(objc.NSUInteger, 0), objc.msg(objc.NSUInteger, scripts, "count", .{}));
    try waitForTitle(native, "Synthetic counter ready");
    try testing.expectEqualStrings("graff-view://html/" ++ P.counter_id, native.url());
    try testing.expectEqual(P.Count{ .all = 1, .shown = 1 }, P.webViews(window.nswindow));
    objc.msg(void, try HiddenPreview.themeFrame(window.nswindow), "layoutSubtreeIfNeeded", .{});
    try HiddenPreview.expectChrome(window.nswindow, native, body);
    try HiddenPreview.click(surface, native, body, HiddenPreview.button);
    try waitForTitle(native, "count=1; text=");
    try HiddenPreview.click(surface, native, body, HiddenPreview.input);
    try waitForTitle(native, "Fixture input focused");
    try HiddenPreview.typeX(window.nswindow, native);
    try waitForTitle(native, "count=1; text=x");
    try P.snap(&a, native, body, "1-page-in-pane");

    // A page made while the pane follows the chat takes its place: the old
    // web view hides at once and goes with the frame.
    const chart: P.Part = .{ .page = .{ .id = P.chart_id, .html = P.chart_html } };
    try P.push(&a, &.{ counter, chart }, false);
    const second = a.panels.tabs.items[tab_ix].browser orelse return error.NoArtifactView;
    try testing.expect(second != first);
    try testing.expectEqualStrings(P.chart_id, fx.currentKey(&a) orelse return error.NoCurrentItem);
    try testing.expect(!native.visible);
    try testing.expect(objc.msg(objc.BOOL, native.view, "isHidden", .{}));
    try testing.expectEqual(@as(usize, 1), a.panels.retired.items.len);
    try testing.expectEqual(tab_ix, a.panels.active);
    const chart_body = try HiddenPreview.settleLayout(surface, second);
    try testing.expectEqual(@as(usize, 0), a.panels.retired.items.len);
    const chart_native = second.native orelse return error.NoNativePreview;
    try waitForTitle(chart_native, "Synthetic chart ready");
    try testing.expectEqualStrings("graff-view://html/" ++ P.chart_id, chart_native.url());
    try testing.expectEqual(P.Count{ .all = 1, .shown = 1 }, P.webViews(window.nswindow));
    try testing.expect(!fx.isUnseen(&a, P.chart_id));
    try P.snap(&a, chart_native, chart_body, "2-live-page-followed");

    // A hosted artifact made while following: the pane goes to it, with no
    // web view until the engine mints its address (there is no engine).
    const hosted: P.Part = .{ .hosted = .{ .id = P.art1, .title = "Synthetic hosted draft" } };
    try P.push(&a, &.{ counter, chart, hosted }, false);
    const third = a.panels.tabs.items[tab_ix].browser orelse return error.NoArtifactView;
    try testing.expect(third.artifact_id != null);
    try testing.expect(!chart_native.visible);
    surface.frame();
    surface.frame();
    try testing.expect(third.native == null);
    try testing.expect(third.frame_url == null);
    try testing.expectEqual(P.Count{}, P.webViews(window.nswindow));
    try testing.expect(P.hasText(surface, "This artifact isn't open yet."));
    try testing.expectEqualStrings("Engine not connected", @import("app_artifacts.zig").errorFor(&a, P.art1) orelse "");
    try P.snap(&a, null, null, "3-hosted-waiting");

    // The person picks the older page: a fresh web view that takes input,
    // and the pane stops following the chat.
    fx.showKey(&a, P.counter_id);
    try testing.expect(!fx.isFollowing(&a));
    const fourth = a.panels.tabs.items[tab_ix].browser orelse return error.NoArtifactView;
    try testing.expect(fourth.saved_view != null);
    const counter_body = try HiddenPreview.settleLayout(surface, fourth);
    const again = fourth.native orelse return error.NoNativePreview;
    try waitForTitle(again, "Synthetic counter ready");
    objc.msg(void, try HiddenPreview.themeFrame(window.nswindow), "layoutSubtreeIfNeeded", .{});
    try HiddenPreview.expectChrome(window.nswindow, again, counter_body);
    try HiddenPreview.click(surface, again, counter_body, HiddenPreview.button);
    try waitForTitle(again, "count=1; text=");
    try HiddenPreview.click(surface, again, counter_body, HiddenPreview.input);
    try waitForTitle(again, "Fixture input focused");
    try HiddenPreview.typeX(window.nswindow, again);
    try waitForTitle(again, "count=1; text=x");

    // Pinned: a newer artifact only leaves a mark, and the page keeps its view.
    try P.push(&a, &.{ counter, chart, hosted, .{ .hosted = .{ .id = P.art2, .title = "Synthetic newer draft" } } }, false);
    try testing.expectEqual(fourth, a.panels.tabs.items[tab_ix].browser.?);
    try testing.expect(fx.isUnseen(&a, P.art2));
    _ = try HiddenPreview.settleLayout(surface, fourth);
    try testing.expectEqual(again, fourth.native.?);
    try testing.expect(again.visible);
    try testing.expectEqualStrings("count=1; text=x", again.title());
    try testing.expectEqual(P.Count{ .all = 1, .shown = 1 }, P.webViews(window.nswindow));
    try P.snap(&a, again, counter_body, "4-picked-page-newer-unseen");

    // Another tab over the pane hides the view; back, the same one shows.
    app_browser.openBlank(&a);
    app_browser.settleFrame(&a);
    try testing.expect(a.panels.active != tab_ix);
    surface.frame();
    try testing.expect(!again.visible);
    try testing.expectEqual(P.Count{ .all = 1, .shown = 0 }, P.webViews(window.nswindow));
    @import("app_panels.zig").showTab(&a, tab_ix);
    const back_body = try HiddenPreview.settleLayout(surface, fourth);
    try testing.expectEqual(again, fourth.native.?);
    try testing.expect(again.visible);
    objc.msg(void, try HiddenPreview.themeFrame(window.nswindow), "layoutSubtreeIfNeeded", .{});
    try HiddenPreview.click(surface, again, back_body, HiddenPreview.button);
    try waitForTitle(again, "count=2; text=x");
    try testing.expect(!objc.msg(objc.BOOL, window.nswindow, "isVisible", .{}));
    try testing.expect(!objc.msg(objc.BOOL, window.nswindow, "isKeyWindow", .{}));
}

test "preview source: the native DOM inspector rejects saved views and captures a clicked element on loopback" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const dom_inspector = @import("dom_inspector.zig");
    const pool = objc.Pool.push();
    defer pool.pop();
    prepareAppKit();

    const Capture = struct {
        payload: [4096]u8 = undefined,
        len: usize = 0,
        count: usize = 0,
        fn onPick(ctx: *anyopaque, data: []const u8) void {
            const c: *@This() = @ptrCast(@alignCast(ctx));
            c.count += 1;
            const n = @min(data.len, c.payload.len);
            @memcpy(c.payload[0..n], data[0..n]);
            c.len = n;
        }
    };

    // Start a tiny loopback HTTP server serving one synthetic HTML page.
    const addr = std.Io.net.IpAddress.parseIp4("127.0.0.1", 0) catch unreachable;
    var server = try addr.listen(testing.io, .{ .reuse_address = true });
    defer server.deinit(testing.io);
    const port = server.socket.address.getPort();

    const html =
        "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n" ++
        "<!doctype html><title>Loopback Inspector Fixture</title>" ++
        "<style>#cta{display:inline-flex;padding:8px 16px;color:rgb(255,255,255);background:rgb(232,163,61);border-radius:8px;font:600 14px/20px sans-serif}</style>" ++
        "<button id=\"cta\" type=\"button\">Ship it</button>" ++
        "<script>document.getElementById('cta').__reactFiber$fixture = {type:'button'," ++
        "_debugSource:{fileName:'/synthetic/fieldnotes/src/Hero.tsx',lineNumber:3,columnNumber:5}," ++
        "return:{type:function Hero(){},_debugSource:{fileName:'src/App.tsx',lineNumber:21}}}</script>";

    const ServerCtx = struct {
        srv: *std.Io.net.Server,
        io: std.Io,
        body: []const u8,
        fn run(ctx: *@This()) void {
            var served: usize = 0;
            while (served < 2) : (served += 1) {
                var stream = ctx.srv.accept(ctx.io) catch return;
                defer stream.close(ctx.io);
                var rbuf: [1024]u8 = undefined;
                var reader = stream.reader(ctx.io, &rbuf);
                _ = reader.interface.peekGreedy(1) catch {};
                var wbuf: [1024]u8 = undefined;
                var writer = stream.writer(ctx.io, &wbuf);
                writer.interface.writeAll(ctx.body) catch {};
                writer.interface.flush() catch {};
            }
        }
    };
    var sctx: ServerCtx = .{ .srv = &server, .io = testing.io, .body = html };
    const thread = try std.Thread.spawn(.{}, ServerCtx.run, .{&sctx});
    defer {
        // Wake the accept loop cleanly if fewer than 2 connections arrived.
        const wake_addr = std.Io.net.IpAddress.parseIp4("127.0.0.1", port) catch unreachable;
        for (0..2) |_| {
            if (wake_addr.connect(testing.io, .{ .mode = .stream })) |c| c.close(testing.io) else |_| {}
        }
        thread.join();
    }

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const id = "0123456789abcdef0123456789abcdef";
    try tmp.dir.createDirPath(testing.io, ".graff/views");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = ".graff/views/" ++ id ++ ".html", .data = "<!doctype html><title>Saved page</title><p>Saved</p>" });
    const home = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(home);

    var probe: Probe = .{};
    const saved = try @import("browser_native.zig").Native.create(testing.allocator, testing.io, home, .{ .ctx = &probe, .changed = Probe.changed });
    defer saved.destroy();

    // 1. Saved view must reject DOM inspector activation and keep zero userScripts.
    saved.navigate("graff-view://html/" ++ id);
    try waitForTitle(saved, "Saved page");
    var cap: Capture = .{};
    try testing.expect(!saved.setInspectMode(true, &cap, Capture.onPick));
    try testing.expect(!saved.inspecting);
    try testing.expect(!saved.inspect_handler_registered);

    // 2. Loopback preview accepts one-shot inspection, captures click, and cleans up handler.
    const native = try @import("browser_native.zig").Native.createWithProfile(testing.allocator, testing.io, home, .{ .ctx = &probe, .changed = Probe.changed }, .preview);
    defer native.destroy();
    var url_buf: [64]u8 = undefined;
    const local_url = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/", .{port});
    objc.msg(void, native.view, "setFrame:", .{objc.CGRect{ .origin = .{ .x = 0, .y = 0 }, .size = .{ .width = 390, .height = 704 } }});
    native.navigate(local_url);
    try waitForTitle(native, "Loopback Inspector Fixture");

    const config = objc.msg(objc.Object, native.view, "configuration", .{});
    const store = objc.msg(objc.Object, config, "websiteDataStore", .{});
    try testing.expect(!objc.msg(objc.BOOL, store, "isPersistent", .{}));
    try testing.expect(objc.msg(?objc.Object, config, "urlSchemeHandlerForURLScheme:", .{objc.nsString("graff-view")}) == null);
    const controller = objc.msg(objc.Object, config, "userContentController", .{});
    const scripts = objc.msg(objc.Object, controller, "userScripts", .{});
    try testing.expectEqual(@as(objc.NSUInteger, 0), objc.msg(objc.NSUInteger, scripts, "count", .{}));

    try testing.expect(native.setInspectMode(true, &cap, Capture.onPick));
    try testing.expect(native.inspecting);
    try testing.expect(native.inspect_handler_registered);

    // Let enable_js install listeners, then dispatch a click on #cta.
    nanoui.runFor(0.15);
    // The inspector hit-tests the pointer. HTMLElement.click() reports (0, 0).
    const click_cta =
        \\const button = document.getElementById('cta');
        \\button.scrollIntoView({block: 'center'});
        \\const rect = button.getBoundingClientRect();
        \\button.dispatchEvent(new MouseEvent('click', {bubbles: true, cancelable: true,
        \\  clientX: rect.left + rect.width / 2, clientY: rect.top + rect.height / 2}));
    ;
    objc.msg(void, native.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(click_cta), @as(?*anyopaque, null) });

    const deadline = std.Io.Clock.awake.now(testing.io).addDuration(.fromSeconds(5));
    while (cap.count == 0) {
        if (std.Io.Clock.awake.now(testing.io).compare(.gte, deadline)) break;
        const inner = objc.Pool.push();
        defer inner.pop();
        nanoui.runFor(0.02);
    }

    try testing.expectEqual(@as(usize, 1), cap.count);
    try testing.expect(!native.inspecting);
    try testing.expect(!native.inspect_handler_registered);

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const parsed = dom_inspector.parsePayload(arena.allocator(), cap.payload[0..cap.len]) orelse return error.InvalidInspectPayload;
    try testing.expect(parsed == .element);
    try testing.expectEqualStrings("#cta", parsed.element.selector);
    try testing.expectEqualStrings("Ship it", parsed.element.text);
    try testing.expectEqualStrings("inline-flex", parsed.element.display);
    try testing.expectEqualStrings("Hero", parsed.element.component);
    const raw = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), cap.payload[0..cap.len], .{});
    const source = raw.object.get("source") orelse return error.MissingElementSource;
    try testing.expectEqualStrings("/synthetic/fieldnotes/src/Hero.tsx", source.object.get("file").?.string);
    try testing.expectEqual(@as(i64, 3), source.object.get("line").?.integer);
    try testing.expectEqual(@as(i64, 5), source.object.get("column").?.integer);

    // The one-shot handler is gone. The selected document can still update
    // its outlines without exposing note text or another message handler.
    native.paintSelections(&.{
        .{ .number = 1, .selector = "#cta", .highlighted = true },
        .{ .number = 2, .selector = "[data-label=\"Example's quotes\"]", .highlighted = false },
    });
    const check_mark =
        \\(() => {
        \\  const layer = document.getElementById('__cg-inspect-marks');
        \\  const [first, second] = layer.shadowRoot.children;
        \\  const target = document.getElementById('cta').getBoundingClientRect();
        \\  const actual = first.getBoundingClientRect();
        \\  if (first.textContent === '1' && second.hidden && first.style.outlineWidth === '3px'
        \\      && actual.left === target.left && actual.width === target.width) document.title = 'Outlined';
        \\})();
    ;
    objc.msg(void, native.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(check_mark), @as(?*anyopaque, null) });
    try waitForTitle(native, "Outlined");
    native.paintSelections(&.{});
    const check_removed = "if (!document.getElementById('__cg-inspect-marks')) document.title = 'Cleared';";
    objc.msg(void, native.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(check_removed), @as(?*anyopaque, null) });
    try waitForTitle(native, "Cleared");
}

test "native preview annotations keep marks when hidden, capture the marked viewport, and append them to the draft" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    prepareAppKit();
    const preview_feedback = @import("preview_feedback.zig");

    const addr = std.Io.net.IpAddress.parseIp4("127.0.0.1", 0) catch unreachable;
    var server = try addr.listen(testing.io, .{ .reuse_address = true });
    defer server.deinit(testing.io);
    const port = server.socket.address.getPort();
    const html =
        "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n" ++
        "<!doctype html><title>Loopback Annotation Fixture</title>" ++
        "<style>body{margin:16px}#cta{display:inline-flex;padding:8px 16px;color:rgb(255,255,255);background:rgb(232,163,61);border-radius:8px;font:600 14px/20px sans-serif}</style>" ++
        "<button id=\"cta\" type=\"button\" data-source-file=\"/synthetic/cedar/src/Hero.tsx\" data-source-line=\"6\">Ship it</button>";

    const ServerCtx = struct {
        srv: *std.Io.net.Server,
        io: std.Io,
        body: []const u8,
        fn run(ctx: *@This()) void {
            var served: usize = 0;
            while (served < 2) : (served += 1) {
                var stream = ctx.srv.accept(ctx.io) catch return;
                defer stream.close(ctx.io);
                var rbuf: [1024]u8 = undefined;
                var reader = stream.reader(ctx.io, &rbuf);
                _ = reader.interface.peekGreedy(1) catch {};
                var wbuf: [1024]u8 = undefined;
                var writer = stream.writer(ctx.io, &wbuf);
                writer.interface.writeAll(ctx.body) catch {};
                writer.interface.flush() catch {};
            }
        }
    };
    var sctx: ServerCtx = .{ .srv = &server, .io = testing.io, .body = html };
    const thread = try std.Thread.spawn(.{}, ServerCtx.run, .{&sctx});
    defer {
        const wake_addr = std.Io.net.IpAddress.parseIp4("127.0.0.1", port) catch unreachable;
        for (0..2) |_| {
            if (wake_addr.connect(testing.io, .{ .mode = .stream })) |c| c.close(testing.io) else |_| {}
        }
        thread.join();
    }

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(home);
    var probe: Probe = .{};
    const native = try @import("browser_native.zig").Native.createWithProfile(testing.allocator, testing.io, home, .{ .ctx = &probe, .changed = Probe.changed }, .preview);
    var owned = false;
    defer if (!owned) native.destroy();
    var url_buf: [64]u8 = undefined;
    const local_url = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/", .{port});
    objc.msg(void, native.view, "setFrame:", .{objc.CGRect{ .origin = .{ .x = 0, .y = 0 }, .size = .{ .width = 390, .height = 704 } }});
    native.navigate(local_url);
    try waitForTitle(native, "Loopback Annotation Fixture");

    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    const owners = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"owner","deviceId":"local","cwd":"/synthetic/cedar","archived":false}]
    , .{});
    defer owners.deinit();
    try a.chats.replace(owners.value);
    a.device_id = try testing.allocator.dupe(u8, "local");
    a.select("owner", null);
    const b = try Browser.create(&a, "owner");
    defer b.destroy();
    b.web_preview = true;
    b.url = try a.gpa.dupe(u8, local_url);
    b.native = native;
    owned = true;

    preview_feedback.setAnnotating(&a, b, true);
    try testing.expect(b.annotating and native.annotating);

    const annotate =
        \\const button = document.getElementById('cta');
        \\button.scrollIntoView({block: 'center'});
        \\const r = button.getBoundingClientRect();
        \\let clicks = 0;
        \\button.addEventListener('click', () => clicks++);
        \\const pressButton = () => {
        \\  for (const type of ['pointermove', 'pointerdown', 'pointerup', 'click']) {
        \\    button.dispatchEvent(new PointerEvent(type, {bubbles: true, cancelable: true, composed: true,
        \\      clientX: r.left + r.width / 2, clientY: r.top + r.height / 2, button: 0, pointerId: 1}));
        \\  }
        \\};
        \\pressButton();
        \\const host = document.getElementById('__cg-annotations');
        \\const note = host.shadowRoot.getElementById('note');
        \\const markEditor = host.shadowRoot.getElementById('editor');
        \\const card = markEditor?.getBoundingClientRect();
        \\const inline = card && !markEditor.hidden && markEditor.contains(note) && card.top > r.bottom &&
        \\  card.top < r.bottom + 50 && card.left >= 0 && card.right <= innerWidth && card.bottom <= innerHeight;
        \\note.value = 'Tighten padding';
        \\note.dispatchEvent(new Event('input'));
        \\const key = key => note.dispatchEvent(new KeyboardEvent('keydown', {key, bubbles:true, composed:true, cancelable:true}));
        \\key('Enter');
        \\const finished = markEditor?.hidden && window.__cgAnnotations.marks[0].note === 'Tighten padding';
        \\host.shadowRoot.querySelector('[data-tool="comment"]').click();
        \\pressButton();
        \\note.value = 'More contrast';
        \\note.dispatchEvent(new Event('input'));
        \\host.shadowRoot.getElementById('resolve').click();
        \\host.shadowRoot.querySelector('[data-tool="rectangle"]').click();
        \\document.dispatchEvent(new MouseEvent('pointerdown', {bubbles: true, cancelable: true, clientX: 12, clientY: 120, button: 0}));
        \\document.dispatchEvent(new MouseEvent('pointermove', {bubbles: true, cancelable: true, clientX: 130, clientY: 190, button: 0}));
        \\document.dispatchEvent(new MouseEvent('pointerup', {bubbles: true, cancelable: true, clientX: 130, clientY: 190, button: 0}));
        \\host.shadowRoot.querySelector('[data-tool="comment"]').click();
        \\document.title = `Annotating: ${clicks} clicks`;
    ;
    objc.msg(void, native.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(annotate), @as(?*anyopaque, null) });
    try waitForTitle(native, "Annotating: 0 clicks");
    const dismiss =
        \\const total = window.__cgAnnotations.marks.length;
        \\pressButton();
        \\key('Escape');
        \\const cancelled = markEditor?.hidden && window.__cgAnnotations.marks.length === total;
        \\host.shadowRoot.querySelector('[data-tool="comment"]').click();
        \\document.title = `Inline: ${!!inline}, saved: ${!!finished}, cancelled: ${!!cancelled}`;
    ;
    objc.msg(void, native.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(dismiss), @as(?*anyopaque, null) });
    try waitForTitle(native, "Inline: true, saved: true, cancelled: true");

    // Hiding and reopening the tools keeps the marks in the page.
    preview_feedback.setAnnotating(&a, b, false);
    try testing.expect(!b.annotating and !native.annotating);
    const hidden =
        \\const before = window.__cgAnnotations.marks.length;
        \\pressButton();
        \\const hover = host.shadowRoot.getElementById('hover').style.display;
        \\document.title = `Hidden: ${clicks} click, ${window.__cgAnnotations.marks.length - before} new marks, hover ${hover}`;
    ;
    objc.msg(void, native.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(hidden), @as(?*anyopaque, null) });
    try waitForTitle(native, "Hidden: 1 click, 0 new marks, hover none");
    preview_feedback.setAnnotating(&a, b, true);
    try testing.expect(b.annotating and native.annotating);
    nanoui.runFor(0.1);

    // Change the pinned target after reopening. Only a fresh computed style yields pixels.
    const restyle = "document.getElementById('cta').style.padding = '0.5em 1.5em'";
    objc.msg(void, native.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(restyle), @as(?*anyopaque, null) });
    preview_feedback.capture(&a, b);
    const deadline = std.Io.Clock.awake.now(testing.io).addDuration(.fromSeconds(5));
    while (a.attachments.items.items.len == 0 and std.Io.Clock.awake.now(testing.io).compare(.lt, deadline)) {
        const inner = objc.Pool.push();
        defer inner.pop();
        nanoui.runFor(0.02);
    }

    try testing.expectEqual(@as(usize, 1), a.attachments.items.items.len);
    try testing.expectEqual(@as(usize, 0), a.engine.sent.items.len);
    const draft = a.composer.text();
    try testing.expect(std.mem.indexOf(u8, draft, "Web preview annotations on `http://127.0.0.1:") != null);
    try testing.expect(std.mem.indexOf(u8, draft, "Tighten padding") != null);
    try testing.expect(std.mem.indexOf(u8, draft, "`src/Hero.tsx:6`") != null);
    try testing.expect(std.mem.indexOf(u8, draft, "/synthetic/cedar") == null);
    try testing.expect(std.mem.indexOf(u8, draft, "More contrast") == null);
    try testing.expect(std.mem.indexOf(u8, draft, "`#cta`") != null);
    try testing.expect(std.mem.indexOf(u8, draft, "Ship it") != null);
    try testing.expect(std.mem.indexOf(u8, draft, "padding: 7px 21px") != null);
    try testing.expect(std.mem.indexOf(u8, draft, "padding: 8px 16px") == null);
    try testing.expect(std.mem.indexOf(u8, draft, "rectangle") != null);
    const image = a.attachments.items.items[0];
    try testing.expect(image.active(&a));
    try testing.expect(image.bytes.len > 8 and std.mem.eql(u8, image.bytes[0..8], "\x89PNG\r\n\x1a\n"));
    if (std.c.getenv("NANO_ANNOTATION_SNAP")) |dir| {
        var name_buf: [1024]u8 = undefined;
        const path = try std.fmt.bufPrint(&name_buf, "{s}/preview-annotated-viewport.png", .{std.mem.span(dir)});
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = image.bytes });
    }
    try testing.expect(!b.preview_capture.active);
    const restored =
        \\const bar = host.shadowRoot.getElementById('bar');
        \\document.title = 'Tools restored: ' + getComputedStyle(bar).visibility;
    ;
    objc.msg(void, native.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(restored), @as(?*anyopaque, null) });
    try waitForTitle(native, "Tools restored: visible");
}

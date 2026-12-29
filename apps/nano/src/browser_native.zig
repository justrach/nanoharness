//! A WKWebView inside the native pane, deliberately WITHOUT nanoui's IPC
//! bridge. Ordinary websites never receive app/engine capabilities.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const objc = nanoui.objc;
const web = @import("browser_url.zig");
const saved = @import("saved_view.zig");
const ux = @import("ux_rules.zig").BrowseConnect;
const dom_inspector = @import("dom_inspector.zig");
const preview_annotations = @import("preview_annotations.zig");

pub const Events = struct {
    ctx: *anyopaque,
    changed: *const fn (*anyopaque) void,
};

pub const SnapshotFn = *const fn (ctx: *anyopaque, png: []const u8) void;
pub const InspectFn = *const fn (ctx: *anyopaque, payload: []const u8) void;
pub const EvalFn = *const fn (ctx: *anyopaque, result: ?[]const u8) void;

const EvalJob = struct {
    gpa: std.mem.Allocator,
    guard: *SnapshotGuard,
    ctx: *anyopaque,
    cb: EvalFn,
};

const SnapshotGuard = struct {
    active: bool = true,
    refs: usize = 1,

    fn release(g: *SnapshotGuard, gpa: std.mem.Allocator) void {
        g.refs -= 1;
        if (g.refs == 0) gpa.destroy(g);
    }
};

const SnapshotJob = struct {
    gpa: std.mem.Allocator,
    guard: *SnapshotGuard,
    ctx: *anyopaque,
    cb: SnapshotFn,
};

pub const Native = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    home: []u8,
    view: objc.Object,
    delegate: objc.Object,
    events: Events,
    snapshot_guard: *SnapshotGuard,
    saved_view: ?saved.View = null,
    profile: Profile = .standard,
    loading: bool = false,
    reveal: f32 = 1,
    visible: bool = false,
    attached: bool = false,
    allow_blank: bool = false,
    zoom: f64 = 1.0,
    error_text: [512]u8 = undefined,
    error_len: usize = 0,
    rect: ?nanoui.ui.Rect = null,
    inspecting: bool = false,
    inspect_handler_registered: bool = false,
    inspect_ctx: ?*anyopaque = null,
    inspect_cb: ?InspectFn = null,
    annotating: bool = false,
    annotation_handler_registered: bool = false,
    annotation_cb: ?EvalFn = null,
    annotation_ctx: ?*anyopaque = null,
    annotation_payload: ?[]u8 = null,

    pub const min_zoom: f64 = 0.25;
    pub const max_zoom: f64 = 4.0;
    pub const zoom_step: f64 = 1.1;

    pub const ZoomDir = enum { in, out, reset };

    pub fn nextZoom(current: f64, dir: ZoomDir) f64 {
        return switch (dir) {
            .in => @min(max_zoom, current * zoom_step),
            .out => @max(min_zoom, current / zoom_step),
            .reset => 1.0,
        };
    }

    pub fn create(gpa: std.mem.Allocator, io: std.Io, home: []const u8, events: Events) !*Native {
        return createWithOptions(gpa, io, home, events, false);
    }

    // A preview is private like an artifact, but navigates like a website.
    pub const Profile = enum { standard, artifact, preview };

    pub fn createWithOptions(gpa: std.mem.Allocator, io: std.Io, home: []const u8, events: Events, ephemeral: bool) !*Native {
        return createWithProfile(gpa, io, home, events, if (ephemeral) .artifact else .standard);
    }

    pub fn createWithProfile(gpa: std.mem.Allocator, io: std.Io, home: []const u8, events: Events, profile: Profile) !*Native {
        const pool = objc.Pool.push();
        defer pool.pop();
        const self = try gpa.create(Native);
        errdefer gpa.destroy(self);
        const owned_home = try gpa.dupe(u8, home);
        errdefer gpa.free(owned_home);
        const snapshot_guard = try gpa.create(SnapshotGuard);
        errdefer gpa.destroy(snapshot_guard);
        snapshot_guard.* = .{};
        const cls = objc.defineClass(.{ .name = "HarnessNanoBrowserDelegate", .protocols = &.{ "WKNavigationDelegate", "WKUIDelegate", "WKURLSchemeHandler", "WKScriptMessageHandler" }, .methods = &.{
            .{ .name = "webView:decidePolicyForNavigationAction:decisionHandler:", .imp = &decide, .types = "v@:@@@?" },
            .{ .name = "webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:", .imp = &createPopup, .types = "@@:@@@@" },
            .{ .name = "webView:didStartProvisionalNavigation:", .imp = &started, .types = "v@:@@" },
            .{ .name = "webView:didCommitNavigation:", .imp = &committed, .types = "v@:@@" },
            .{ .name = "webView:didFinishNavigation:", .imp = &finished, .types = "v@:@@" },
            .{ .name = "webView:didFailNavigation:withError:", .imp = &failed, .types = "v@:@@@" },
            .{ .name = "webView:didFailProvisionalNavigation:withError:", .imp = &failed, .types = "v@:@@@" },
            .{ .name = "webView:startURLSchemeTask:", .imp = &schemeStart, .types = "v@:@@" },
            .{ .name = "webView:stopURLSchemeTask:", .imp = &schemeStop, .types = "v@:@@" },
            .{ .name = "userContentController:didReceiveScriptMessage:", .imp = &didReceiveScriptMessage, .types = "v@:@@" },
        } });
        const delegate = objc.msg(objc.Object, cls, "new", .{});
        const config = objc.new("WKWebViewConfiguration");
        defer objc.release(config);
        if (profile != .standard or builtin.is_test) objc.msg(void, config, "setWebsiteDataStore:", .{objc.msg(objc.Object, objc.class("WKWebsiteDataStore"), "nonPersistentDataStore", .{})});
        if (profile == .standard) objc.msg(void, config, "setURLSchemeHandler:forURLScheme:", .{ delegate, objc.nsString("graff-view") });
        const view = objc.msg(objc.Object, objc.alloc("WKWebView"), "initWithFrame:configuration:", .{ objc.CGRect{}, config });
        self.* = .{ .gpa = gpa, .io = io, .home = owned_home, .view = view, .delegate = delegate, .events = events, .snapshot_guard = snapshot_guard, .profile = profile };
        objc.setZig(delegate, self);
        objc.msg(void, view, "setNavigationDelegate:", .{delegate});
        objc.msg(void, view, "setUIDelegate:", .{delegate});
        objc.msg(void, view, "setAllowsBackForwardNavigationGestures:", .{objc.YES});
        objc.msg(void, view, "setHidden:", .{objc.YES});
        return self;
    }

    pub fn destroy(s: *Native) void {
        // WebKit may still deliver a cancellation or snapshot completion after removeFromSuperview.
        s.clearInspectMode(false);
        s.clearAnnotateMode(false);
        s.snapshot_guard.active = false;
        s.snapshot_guard.release(s.gpa);
        objc.setZig(s.delegate, null);
        objc.msg(void, s.view, "setNavigationDelegate:", .{@as(?objc.Object, null)});
        objc.msg(void, s.view, "setUIDelegate:", .{@as(?objc.Object, null)});
        objc.msg(void, s.view, "stopLoading", .{});
        objc.msg(void, s.view, "removeFromSuperview", .{});
        objc.release(s.view);
        objc.release(s.delegate);
        s.gpa.free(s.home);
        s.gpa.destroy(s);
    }

    pub fn navigate(s: *Native, address: []const u8) void {
        const generated = saved.fromUrl(address);
        switch (s.profile) {
            .standard => if (generated == null and !web.allowedNavigation(address)) return,
            .preview => if (!web.allowedNavigation(address)) return,
            .artifact => if (!@import("artifact_url.zig").isSandboxFrameUrl(address)) return,
        }
        const pool = objc.Pool.push();
        defer pool.pop();
        s.clearInspectMode(false);
        s.saved_view = generated;
        objc.msg(void, s.view, "setAllowsBackForwardNavigationGestures:", .{if (generated == null and s.profile != .artifact) objc.YES else objc.NO});
        s.allow_blank = false;
        s.error_len = 0;
        const target_url = objc.msg(?objc.Object, objc.class("NSURL"), "URLWithString:", .{objc.nsString(address)}) orelse return;
        const request = objc.msg(objc.Object, objc.class("NSURLRequest"), "requestWithURL:", .{target_url});
        _ = objc.msg(?objc.Object, s.view, "loadRequest:", .{request});
    }

    pub fn mount(s: *Native, parent: objc.Object, rect: nanoui.ui.Rect) void {
        if (!s.attached) {
            objc.msg(void, parent, "addSubview:", .{s.view});
            s.attached = true;
        }
        if (s.rect == null or !std.meta.eql(s.rect.?, rect)) {
            const bounds = objc.msg(objc.CGRect, parent, "bounds", .{});
            const flipped = objc.msg(objc.BOOL, parent, "isFlipped", .{});
            objc.msg(void, s.view, "setFrame:", .{objc.CGRect{ .origin = .{ .x = rect.x, .y = if (flipped) rect.y else bounds.size.height - rect.y - rect.h }, .size = .{ .width = rect.w, .height = rect.h } }});
            s.rect = rect;
        }
        s.show(true);
    }

    /// Keep WebKit's layout viewport fixed across the opening transition.
    pub fn setReveal(s: *Native, progress: f32) void {
        if (s.reveal == progress) return;
        s.reveal = progress;
        objc.msg(void, s.view, "setAlphaValue:", .{@as(f64, progress)});
    }

    pub fn show(s: *Native, visible: bool) void {
        if (s.visible == visible) return;
        objc.msg(void, s.view, "setHidden:", .{if (visible) objc.NO else objc.YES});
        s.visible = visible;
    }

    pub fn url(s: *const Native) []const u8 {
        const u = objc.msg(?objc.Object, s.view, "URL", .{}) orelse return "";
        return objc.fromNSString(objc.msg(?objc.Object, u, "absoluteString", .{}));
    }

    pub fn title(s: *const Native) []const u8 {
        return objc.fromNSString(objc.msg(?objc.Object, s.view, "title", .{}));
    }

    pub fn canBack(s: *const Native) bool {
        return objc.msg(objc.BOOL, s.view, "canGoBack", .{});
    }

    pub fn canForward(s: *const Native) bool {
        return objc.msg(objc.BOOL, s.view, "canGoForward", .{});
    }

    pub fn back(s: *Native) void {
        _ = objc.msg(?objc.Object, s.view, "goBack", .{});
    }

    pub fn forward(s: *Native) void {
        _ = objc.msg(?objc.Object, s.view, "goForward", .{});
    }

    pub fn reload(s: *Native) void {
        _ = objc.msg(?objc.Object, s.view, "reload", .{});
    }

    pub fn allowsBackForwardGestures(s: *const Native) bool {
        return objc.msg(objc.BOOL, s.view, "allowsBackForwardNavigationGestures", .{});
    }

    pub fn setZoom(s: *Native, factor: f64) void {
        s.setFittedZoom(factor, 1);
    }

    /// The 25–400% limits apply to the user's zoom, not the fit needed to
    /// lay out a desktop page in a narrow split. WebKit scales both axes.
    pub fn setFittedZoom(s: *Native, factor: f64, fit: f64) void {
        if (fit <= 0) return;
        const scale = std.math.clamp(factor, min_zoom, max_zoom) * @min(1, fit);
        if (s.zoom == scale) return;
        s.zoom = scale;
        objc.msg(void, s.view, "setPageZoom:", .{@as(objc.CGFloat, scale)});
        if (s.annotating) s.syncAnnotationScale();
    }

    pub fn pageZoom(s: *const Native) f64 {
        return @floatCast(objc.msg(objc.CGFloat, s.view, "pageZoom", .{}));
    }

    /// Asynchronously snapshot the rendered WKWebView viewport as PNG bytes
    /// on the main thread and hand them to `cb`. Safe if `destroy()` runs first.
    pub fn captureSnapshot(s: *Native, ctx: *anyopaque, cb: SnapshotFn) void {
        const pool = objc.Pool.push();
        defer pool.pop();
        const job = s.gpa.create(SnapshotJob) catch return cb(ctx, "");
        s.snapshot_guard.refs += 1;
        job.* = .{ .gpa = s.gpa, .guard = s.snapshot_guard, .ctx = ctx, .cb = cb };
        var block = objc.Block(SnapshotJob, &.{ ?objc.Object, ?objc.Object }).init(job, onSnapshot);
        objc.msg(void, s.view, "takeSnapshotWithConfiguration:completionHandler:", .{ @as(?objc.Object, null), &block });
    }

    /// Enable or disable one-shot click-element DOM inspection. Only permitted on
    /// verified loopback local-preview pages; ordinary sites, `graff-view://`, and
    /// ephemeral artifacts never receive the message handler or script.
    pub fn setInspectMode(s: *Native, on: bool, ctx: ?*anyopaque, cb: ?InspectFn) bool {
        if (!on) {
            s.clearInspectMode(true);
            return false;
        }
        const pool = objc.Pool.push();
        defer pool.pop();
        if (s.profile == .artifact or s.saved_view != null) return false;
        if (ux.routeUrl(s.url()) != .local_preview) return false;
        if (!s.inspect_handler_registered) {
            const cfg = objc.msg(objc.Object, s.view, "configuration", .{});
            const ucc = objc.msg(objc.Object, cfg, "userContentController", .{});
            objc.msg(void, ucc, "addScriptMessageHandler:name:", .{ s.delegate, objc.nsString(dom_inspector.handler_name) });
            s.inspect_handler_registered = true;
        }
        s.inspecting = true;
        s.inspect_ctx = ctx;
        s.inspect_cb = cb;
        objc.msg(void, s.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(dom_inspector.enable_js), @as(?*anyopaque, null) });
        return true;
    }

    /// Only marker IDs, selectors and hover state go back to this document.
    /// The draft and its private notes stay in the app.
    pub fn paintSelections(s: *Native, marks: []const @import("workflow_preview.zig").Marker) void {
        const pool = objc.Pool.push();
        defer pool.pop();
        if (s.profile == .artifact or s.saved_view != null or ux.routeUrl(s.url()) != .local_preview) return;
        const json = std.json.Stringify.valueAlloc(s.gpa, marks, .{}) catch return;
        defer s.gpa.free(json);
        const script = std.fmt.allocPrint(s.gpa, "window.__cgInspectMarks?.paint({s});", .{json}) catch return;
        defer s.gpa.free(script);
        objc.msg(void, s.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(script), @as(?*anyopaque, null) });
    }

    pub fn clearInspectMode(s: *Native, run_disable_js: bool) void {
        const pool = objc.Pool.push();
        defer pool.pop();
        const was_inspecting = s.inspecting;
        s.inspecting = false;
        s.inspect_ctx = null;
        s.inspect_cb = null;
        if (run_disable_js and was_inspecting) {
            objc.msg(void, s.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(dom_inspector.disable_js), @as(?*anyopaque, null) });
        }
        if (s.inspect_handler_registered) {
            const cfg = objc.msg(objc.Object, s.view, "configuration", .{});
            const ucc = objc.msg(objc.Object, cfg, "userContentController", .{});
            objc.msg(void, ucc, "removeScriptMessageHandlerForName:", .{objc.nsString(dom_inspector.handler_name)});
            s.inspect_handler_registered = false;
        }
    }

    /// Show the in-page review tools on a verified local preview. Hiding keeps
    /// the marks in the page so reopening the tools restores them.
    pub fn setAnnotateMode(s: *Native, on: bool) bool {
        if (!on) {
            s.clearAnnotateMode(true);
            return false;
        }
        const pool = objc.Pool.push();
        defer pool.pop();
        if (s.profile == .artifact or s.saved_view != null) return false;
        if (ux.routeUrl(s.url()) != .local_preview) return false;
        s.annotating = true;
        objc.msg(void, s.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(preview_annotations.enable_js), @as(?*anyopaque, null) });
        s.syncAnnotationScale();
        return true;
    }

    fn syncAnnotationScale(s: *Native) void {
        if (ux.routeUrl(s.url()) != .local_preview) return;
        var buf: [96]u8 = undefined;
        const script = std.fmt.bufPrint(&buf, "window.__cgAnnotations?.setScale({d})", .{1.0 / s.zoom}) catch return;
        objc.msg(void, s.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(script), @as(?*anyopaque, null) });
    }

    pub fn clearAnnotateMode(s: *Native, run_hide_js: bool) void {
        const pool = objc.Pool.push();
        defer pool.pop();
        const was_annotating = s.annotating;
        s.annotating = false;
        if (run_hide_js and was_annotating) {
            objc.msg(void, s.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(preview_annotations.disable_js), @as(?*anyopaque, null) });
        }
    }

    pub fn restoreAnnotationTools(s: *Native) void {
        if (!s.annotating or ux.routeUrl(s.url()) != .local_preview) return;
        const pool = objc.Pool.push();
        defer pool.pop();
        objc.msg(void, s.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(preview_annotations.restore_js), @as(?*anyopaque, null) });
    }

    /// Ask the page for its current annotation JSON. The callback gets null if
    /// the page is gone or has no annotation layer.
    pub fn collectAnnotations(s: *Native, ctx: *anyopaque, cb: EvalFn) void {
        const pool = objc.Pool.push();
        defer pool.pop();
        if (s.profile == .artifact or s.saved_view != null) {
            cb(ctx, null);
            return;
        }
        const job = s.gpa.create(EvalJob) catch {
            cb(ctx, null);
            return;
        };
        s.snapshot_guard.refs += 1;
        job.* = .{ .gpa = s.gpa, .guard = s.snapshot_guard, .ctx = ctx, .cb = cb };
        var block = objc.Block(EvalJob, &.{ ?objc.Object, ?objc.Object }).init(job, onEval);
        objc.msg(void, s.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(preview_annotations.collect_js), &block });
    }

    fn notify(s: *Native) void {
        s.events.changed(s.events.ctx);
    }
};

const Decision = extern struct {
    isa: ?*anyopaque,
    flags: i32,
    reserved: i32,
    invoke: *const fn (*const Decision, isize) callconv(.c) void,
};

fn decide(delegate: objc.Object, _: objc.SEL, _: objc.Object, action: objc.Object, handler: *const Decision) callconv(.c) void {
    const s = objc.getZig(Native, delegate) orelse return handler.invoke(handler, 0);
    const request = objc.msg(objc.Object, action, "request", .{});
    const url = objc.msg(?objc.Object, request, "URL", .{}) orelse return handler.invoke(handler, 0);
    const address = objc.fromNSString(objc.msg(?objc.Object, url, "absoluteString", .{}));
    const frame = objc.msg(?objc.Object, action, "targetFrame", .{});
    const main = if (frame) |f| objc.msg(objc.BOOL, f, "isMainFrame", .{}) else true;
    const allowed = if (s.profile == .artifact)
        (if (main) @import("artifact_url.zig").isSandboxFrameUrl(address) else std.mem.startsWith(u8, address, "https://") or std.mem.eql(u8, address, "about:blank"))
    else if (s.saved_view) |view|
        saved.allowedNavigation(view, address, main)
    else
        web.allowedNavigation(address) or (s.allow_blank and std.mem.eql(u8, address, "about:blank"));
    if (allowed and frame == null) {
        _ = objc.msg(?objc.Object, s.view, "loadRequest:", .{request});
        handler.invoke(handler, 0);
    } else handler.invoke(handler, if (allowed) 1 else 0);
}

fn createPopup(delegate: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object, action: objc.Object, _: objc.Object) callconv(.c) ?objc.Object {
    const s = objc.getZig(Native, delegate) orelse return null;
    if (s.saved_view != null or s.profile == .artifact) return null;
    const request = objc.msg(objc.Object, action, "request", .{});
    const url = objc.msg(?objc.Object, request, "URL", .{}) orelse return null;
    const address = objc.fromNSString(objc.msg(?objc.Object, url, "absoluteString", .{}));
    const frame = objc.msg(?objc.Object, action, "targetFrame", .{});
    if (frame == null and web.allowedNavigation(address)) {
        _ = objc.msg(?objc.Object, s.view, "loadRequest:", .{request});
    }
    return null;
}

fn started(delegate: objc.Object, _: objc.SEL, _: objc.Object, _: ?objc.Object) callconv(.c) void {
    const s = objc.getZig(Native, delegate) orelse return;
    s.clearInspectMode(false);
    s.clearAnnotateMode(false);
    s.loading = true;
    s.error_len = 0;
    s.notify();
}

fn committed(delegate: objc.Object, _: objc.SEL, _: objc.Object, _: ?objc.Object) callconv(.c) void {
    const s = objc.getZig(Native, delegate) orelse return;
    s.notify();
}

fn finished(delegate: objc.Object, _: objc.SEL, _: objc.Object, _: ?objc.Object) callconv(.c) void {
    const s = objc.getZig(Native, delegate) orelse return;
    s.loading = false;
    s.notify();
}

fn failed(delegate: objc.Object, _: objc.SEL, _: objc.Object, _: ?objc.Object, err: objc.Object) callconv(.c) void {
    const s = objc.getZig(Native, delegate) orelse return;
    const text = objc.fromNSString(objc.msg(?objc.Object, err, "localizedDescription", .{}));
    s.error_len = @min(text.len, s.error_text.len);
    @memcpy(s.error_text[0..s.error_len], text[0..s.error_len]);
    s.loading = false;
    s.notify();
}

fn schemeStart(delegate: objc.Object, _: objc.SEL, _: objc.Object, task: objc.Object) callconv(.c) void {
    const s = objc.getZig(Native, delegate) orelse return schemeFail(task);
    const pool = objc.Pool.push();
    defer pool.pop();
    const request = objc.msg(objc.Object, task, "request", .{});
    const url = objc.msg(objc.Object, request, "URL", .{});
    const address = objc.fromNSString(objc.msg(?objc.Object, url, "absoluteString", .{}));
    const view = saved.fromUrl(address) orelse return schemeFail(task);
    const selected = s.saved_view orelse return schemeFail(task);
    if (!std.meta.eql(view, selected)) return schemeFail(task);
    const body = saved.read(s.gpa, s.io, s.home, view) catch return schemeFail(task);
    defer s.gpa.free(body);
    const keys = [_]objc.Object{ objc.nsString("Content-Type"), objc.nsString("Content-Security-Policy"), objc.nsString("Cache-Control") };
    const values = [_]objc.Object{ objc.nsString("text/html; charset=utf-8"), objc.nsString(view.csp()), objc.nsString("no-store") };
    const headers = objc.msg(objc.Object, objc.class("NSDictionary"), "dictionaryWithObjects:forKeys:count:", .{ &values, &keys, @as(objc.NSUInteger, keys.len) });
    const response = objc.msg(objc.Object, objc.alloc("NSHTTPURLResponse"), "initWithURL:statusCode:HTTPVersion:headerFields:", .{ url, @as(objc.NSInteger, 200), objc.nsString("HTTP/1.1"), headers });
    defer objc.release(response);
    objc.msg(void, task, "didReceiveResponse:", .{response});
    const data = objc.msg(objc.Object, objc.class("NSData"), "dataWithBytes:length:", .{ body.ptr, @as(objc.NSUInteger, body.len) });
    objc.msg(void, task, "didReceiveData:", .{data});
    objc.msg(void, task, "didFinish", .{});
}

fn schemeFail(task: objc.Object) void {
    const err = objc.msg(objc.Object, objc.class("NSError"), "errorWithDomain:code:userInfo:", .{ objc.nsString("HarnessNanoSavedView"), @as(objc.NSInteger, 1), @as(?objc.Object, null) });
    objc.msg(void, task, "didFailWithError:", .{err});
}

fn schemeStop(_: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object) callconv(.c) void {}

fn didReceiveScriptMessage(delegate: objc.Object, sel: objc.SEL, ucc: objc.Object, message: objc.Object) callconv(.c) void {
    didReceiveInspectMessage(delegate, sel, ucc, message);
}

fn didReceiveInspectMessage(delegate: objc.Object, _: objc.SEL, _: objc.Object, message: objc.Object) callconv(.c) void {
    const s = objc.getZig(Native, delegate) orelse return;
    if (!s.inspecting or s.profile == .artifact or s.saved_view != null) return;
    const pool = objc.Pool.push();
    defer pool.pop();

    const frame = objc.msg(?objc.Object, message, "frameInfo", .{}) orelse return;
    if (!objc.msg(objc.BOOL, frame, "isMainFrame", .{})) return;
    const req = objc.msg(?objc.Object, frame, "request", .{}) orelse return;
    const url_obj = objc.msg(?objc.Object, req, "URL", .{}) orelse return;
    const addr = objc.fromNSString(objc.msg(?objc.Object, url_obj, "absoluteString", .{}));
    if (ux.routeUrl(addr) != .local_preview) return;

    const body = objc.msg(?objc.Object, message, "body", .{}) orelse return;
    if (!objc.msg(objc.BOOL, body, "isKindOfClass:", .{objc.class("NSString")})) return;
    const text = objc.fromNSString(body);
    if (text.len == 0 or text.len > dom_inspector.max_payload_bytes) return;

    const copy = s.gpa.dupe(u8, text) catch return;
    defer s.gpa.free(copy);
    const cb = s.inspect_cb;
    const ctx = s.inspect_ctx;
    s.clearInspectMode(false);
    if (cb) |f| if (ctx) |c| f(c, copy);
}

fn onEval(job: *EvalJob, maybe_result: ?objc.Object, _: ?objc.Object) void {
    const gpa = job.gpa;
    const guard = job.guard;
    const ctx = job.ctx;
    const cb = job.cb;
    gpa.destroy(job);
    defer guard.release(gpa);
    if (!guard.active) return;
    const pool = objc.Pool.push();
    defer pool.pop();
    const result = maybe_result orelse {
        cb(ctx, null);
        return;
    };
    if (!objc.msg(objc.BOOL, result, "isKindOfClass:", .{objc.class("NSString")})) {
        cb(ctx, null);
        return;
    }
    cb(ctx, objc.fromNSString(result));
}

fn onSnapshot(job: *SnapshotJob, maybe_img: ?objc.Object, _: ?objc.Object) void {
    const gpa = job.gpa;
    const guard = job.guard;
    const ctx = job.ctx;
    const cb = job.cb;
    gpa.destroy(job);
    defer guard.release(gpa);
    if (!guard.active) return;
    // A failed snapshot must still release the in-page capture state.
    const png = snapshotPng(gpa, maybe_img) orelse return cb(ctx, "");
    defer gpa.free(png);
    cb(ctx, png);
}

fn snapshotPng(gpa: std.mem.Allocator, maybe_img: ?objc.Object) ?[]u8 {
    const img = maybe_img orelse return null;
    const pool = objc.Pool.push();
    defer pool.pop();
    const tiff = objc.msg(?objc.Object, img, "TIFFRepresentation", .{}) orelse return null;
    const rep = objc.msg(?objc.Object, objc.class("NSBitmapImageRep"), "imageRepWithData:", .{tiff}) orelse return null;
    const props = objc.msg(objc.Object, objc.class("NSDictionary"), "dictionary", .{});
    // NSBitmapImageFileTypePNG = 4
    const data = objc.msg(?objc.Object, rep, "representationUsingType:properties:", .{ @as(objc.NSUInteger, 4), props }) orelse return null;
    const len = objc.msg(objc.NSUInteger, data, "length", .{});
    if (len == 0) return null;
    const ptr = objc.msg(?[*]const u8, data, "bytes", .{}) orelse return null;
    return gpa.dupe(u8, ptr[0..len]) catch null;
}

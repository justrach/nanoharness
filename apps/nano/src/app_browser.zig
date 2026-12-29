//! Browser surfaces are conversation-owned, lazy native views. Merely
//! launching nano or opening an empty tab must not start WebKit processes.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const App = @import("app.zig").App;
const web = @import("browser_url.zig");
const saved = @import("saved_view.zig");
pub const Native = if (builtin.os.tag == .macos) @import("browser_native.zig").Native else void;

const Source = struct { tab: u64, pane: ?u64 = null, pane_index: ?usize = null, project: ?u64 = null };

/// Cached views can precede the first chat snapshot. A known archival or an
/// authoritative deletion revokes navigation immediately, before repaint.
fn source(a: *const App, parent: []const u8) ?Source {
    return sourceForPane(a, parent, false);
}

fn sourceForPane(a: *const App, parent: []const u8, in_preview: bool) ?Source {
    if (a.view.settings_open or a.view.write_open or a.bots.page != .none) return null;
    const chat = a.findChat(parent);
    if (chat) |ch| {
        if (ch.archived) return null;
    } else if (a.chats_synced) return null;
    if (a.tabs.active >= a.tabs.identities.items.len) return null;
    const identity = a.tabs.identities.items[a.tabs.active];
    var result: Source = .{ .tab = identity.workspace, .pane = identity.pane };
    if (chat) |ch| {
        var hash = std.hash.Wyhash.init(0x4252_4f57_5345_52);
        for ([_]?[]const u8{ ch.space_id, ch.device_id }) |value| {
            hash.update(&.{@intFromBool(value != null)});
            if (value) |text| {
                hash.update(std.mem.asBytes(&text.len));
                hash.update(text);
            }
        }
        result.project = hash.final();
    }
    if (a.tabs.layout()) |split| {
        if (split.focus >= split.panes.items.len) return null;
        // The focused slot is intentionally empty: Tabs owns its live chat.
        const focused = a.tabs.current();
        if (a.selected) |selected| {
            if (focused == null or !std.mem.eql(u8, selected, focused.?)) return null;
        } else if (focused != null) return null;
        for (split.panes.items, 0..) |pane, ix| {
            const id = (if (ix == split.focus) focused else pane) orelse continue;
            if (!std.mem.eql(u8, id, parent) or (split.zoomed and ix != split.focus)) continue;
            if (a.view.strip.expanded) |expanded| {
                if (!(in_preview and expanded == .host) and (expanded != .chat or expanded.chat != ix)) return null;
            }
            result.pane = split.identities[ix];
            result.pane_index = ix;
            return result;
        }
        return null;
    }
    if (a.view.strip.expanded) |expanded| if (expanded != .chat and !(in_preview and expanded == .host)) return null;
    const selected = a.selected orelse return null;
    const active = a.tabs.current() orelse return null;
    return if (std.mem.eql(u8, selected, parent) and std.mem.eql(u8, active, parent)) result else null;
}

/// The tag is the layout width in CSS pixels. A typed breakpoint and a
/// preset use exactly the same fit and never start a second navigation.
pub const Viewport = enum(u16) {
    fill = 0,
    desktop = 1440,
    tablet = 768,
    mobile = 390,
    _,

    pub fn parse(text: []const u8) ?Viewport {
        const digits = std.mem.trim(u8, text, " \t\r\n");
        for (digits) |ch| if (!std.ascii.isDigit(ch)) return null;
        const width = std.fmt.parseInt(u16, digits, 10) catch return null;
        if (width < 240 or width > 3840) return null;
        return @fromBackingInt(@intCast(width));
    }

    pub fn widthPx(v: Viewport) ?f32 {
        return if (v == .fill) null else @floatFromInt(@backingInt(v));
    }

    pub fn label(v: Viewport) []const u8 {
        return switch (v) {
            .fill => "Fill",
            .desktop => "1440",
            .tablet => "768",
            .mobile => "390",
            _ => "Custom",
        };
    }
};

/// Constrains `body` horizontally to the selected responsive viewport width, centered.
pub fn viewportRect(body: nanoui.ui.Rect, viewport: Viewport) nanoui.ui.Rect {
    const cap = viewport.widthPx() orelse return body;
    if (cap >= body.w) return body;
    return .{
        .x = body.x + (body.w - cap) * 0.5,
        .y = body.y,
        .w = cap,
        .h = body.h,
    };
}

pub const PreviewCapture = struct {
    active: bool = false,
    generation: u64 = 0,
    /// Zero when navigation or closing the tools invalidated this capture.
    valid: u64 = 0,
    payload: ?[]u8 = null,
};

pub const Browser = struct {
    app: *App,
    parent: []u8,
    pending_source: ?Source = null,
    url: []u8 = &.{},
    address: nanoui.ui.TextBuffer = .{},
    title: nanoui.ui.TextBuffer = .{},
    notice: nanoui.ui.TextBuffer = .{},
    saved_view: ?saved.View = null,
    design_path: ?[]u8 = null,
    /// Coalesce writes while a local HTML page is behind its editor,
    /// another tab, or a closed panel. Only showing the page consumes it.
    design_stale: bool = false,
    mcp_app: ?*@import("app_mcp_apps.zig").Session = null,
    artifact_id: ?[]u8 = null,
    frame_url: ?[]u8 = null,
    native: ?*Native = null,
    /// A user-opened, nonpersistent web preview, never a transcript link.
    web_preview: bool = false,
    choosing_site: bool = false,
    viewport: Viewport = .fill,
    width_input: nanoui.ui.TextBuffer = .{},
    width_invalid: bool = false,
    zoom: f64 = 1.0,
    body_node: u64 = 0,
    preview_opened: ?f64 = null,
    editing: bool = false,
    focus_address: bool = true,
    inspecting: bool = false,
    links: @import("workflow_preview.zig").Links = .{},
    suggestion: ?usize = null,
    inspect_origin: ?u64 = null,
    inspected_source: ?@import("preview_source.zig").Location = null,
    /// Local preview marks drawn over the page. Tools are off unless this is set.
    annotating: bool = false,
    preview_capture: PreviewCapture = .{},
    /// Page loads asked of this view: each reload, and each frame URL a hosted
    /// artifact is sent to (`loadFrame`). An update loads its page once; tests
    /// read this to hold it to that.
    loads: u32 = 0,

    pub fn create(a: *App, parent: []const u8) !*Browser {
        const b = try a.gpa.create(Browser);
        errdefer a.gpa.destroy(b);
        b.* = .{ .app = a, .parent = try a.gpa.dupe(u8, parent) };
        b.title.set("Browser");
        return b;
    }

    pub fn clearSource(b: *Browser) void {
        if (b.inspected_source) |loc| b.app.gpa.free(loc.path);
        b.inspected_source = null;
    }

    /// Invalidate picks immediately, before WebKit reports a provisional
    /// load. Reloading the same URL also replaces the inspected document.
    fn retireInspection(b: *Browser) void {
        b.inspecting = false;
        b.inspect_origin = null;
        b.clearSource();
        if (comptime builtin.os.tag == .macos) if (b.native) |n| {
            if (n.inspecting) n.clearInspectMode(@import("ux_rules.zig").BrowseConnect.routeUrl(n.url()) == .local_preview);
            if (b.links.painted) n.paintSelections(&.{});
        };
        b.links.deinit(b.app.gpa);
    }

    fn clearDesign(b: *Browser) void {
        if (b.design_path) |path| b.app.gpa.free(path);
        b.design_path = null;
        b.design_stale = false;
    }

    pub fn destroy(b: *Browser) void {
        b.clearSource();
        b.links.deinit(b.app.gpa);
        b.clearDesign();
        b.preview_capture.active = false;
        b.preview_capture.valid = 0;
        if (b.preview_capture.payload) |payload| b.app.gpa.free(payload);
        b.preview_capture.payload = null;
        @import("text_buffer.zig").deinit(&b.address);
        @import("text_buffer.zig").deinit(&b.width_input);
        @import("text_buffer.zig").deinit(&b.title);
        @import("text_buffer.zig").deinit(&b.notice);
        if (comptime builtin.os.tag == .macos) if (b.native) |n| n.destroy();
        // The app hears its teardown; its web view may wait for the answer.
        if (b.mcp_app) |s| s.close();
        const gpa = b.app.gpa;
        if (b.artifact_id) |aid| gpa.free(aid);
        if (b.frame_url) |furl| gpa.free(furl);
        gpa.free(b.parent);
        gpa.free(b.url);
        gpa.destroy(b);
    }

    pub fn usesEmbeddedWebView(b: *const Browser) bool {
        if (b.web_preview) return true;
        const route = @import("ux_rules.zig").BrowseConnect.routeUrl(b.url);
        return b.mcp_app != null or b.artifact_id != null or route == .local_saved_view or route == .local_preview;
    }

    pub fn isLocalPreview(b: *const Browser) bool {
        return b.saved_view == null and b.artifact_id == null and b.mcp_app == null and b.url.len > 0 and
            @import("ux_rules.zig").BrowseConnect.routeUrl(b.url) == .local_preview;
    }

    pub fn belongsTo(b: *const Browser, parent: ?[]const u8) bool {
        const p = parent orelse return false;
        if (std.mem.eql(u8, b.parent, p)) return true;
        if (b.web_preview) return false;
        if (b.app.selected) |sel| if (std.mem.eql(u8, sel, p)) {
            if (b.app.tabs.layout()) |s| for (s.panes.items) |pane| if (pane) |id| {
                if (std.mem.eql(u8, b.parent, id)) return true;
            };
        };
        return false;
    }

    pub fn navigate(b: *Browser, input: []const u8) void {
        b.navigateFor(input, b.web_preview and activeWebPreview(b.app) == b);
    }

    fn navigateFor(b: *Browser, input: []const u8, in_preview: bool) void {
        if (b.saved_view != null or b.artifact_id != null) return;
        if (b.web_preview and !b.belongsTo(b.app.selected)) return;
        if (sourceForPane(b.app, b.parent, in_preview) == null) return;
        const url = web.normalize(b.app.gpa, input) catch |err| {
            b.notice.set(web.message(err));
            b.app.redraw();
            return;
        };
        b.retireInspection();
        b.suggestion = null;
        @import("preview_feedback.zig").closeForNavigation(b);
        const was_local = b.isLocalPreview();
        if (!std.mem.eql(u8, b.url, url)) b.clearDesign();
        b.app.gpa.free(b.url);
        b.url = url;
        if (b.isLocalPreview()) {
            b.app.previews.cancelRequest();
            if (!was_local) b.preview_opened = null;
        }
        b.address.set(url);
        b.choosing_site = false;
        b.notice.clear();
        b.focus_address = false;
        if (b.usesEmbeddedWebView()) {
            if (comptime builtin.os.tag == .macos) if (b.native) |n| n.navigate(b.frame_url orelse b.url);
        } else {
            if (comptime builtin.os.tag == .macos) if (b.native) |n| n.show(false);
            if (b.app.window != null and !b.app.offscreen) {
                const bc = b.app.ensureBrowseClient();
                bc.setSession(b.parent);
                bc.spawnOp(.open_url, b.url, 0, 0);
            }
        }
        b.app.redraw();
    }

    pub fn ensureNative(b: *Browser) void {
        if (b.mcp_app) |s| {
            s.ensureNative();
            return;
        }
        if (comptime builtin.os.tag != .macos) return;
        if (b.native != null or b.url.len == 0 or b.app.window == null) return;
        if (!b.usesEmbeddedWebView()) return;
        // A hosted artifact loads only from the address the engine minted;
        // before it, the pane says it is opening rather than show a blank page.
        if (b.artifact_id != null and b.frame_url == null) return;
        const home = if (b.app.env) |env| env.get("HOME") orelse "" else "";
        const profile: Native.Profile = if (b.artifact_id != null) .artifact else if (b.web_preview) .preview else .standard;
        const n = Native.createWithProfile(b.app.gpa, b.app.io, home, .{ .ctx = b, .changed = nativeChanged }, profile) catch {
            b.notice.set("The integrated browser could not start.");
            return;
        };
        b.native = n;
        if (b.zoom != 1.0) n.setZoom(b.zoom);
        n.navigate(b.frame_url orelse b.url);
    }

    /// User zoom is relative to the fitted page. A 1440 px page in a
    /// 630 pt pane needs the same scale whether opened by link or Design.
    fn syncZoom(b: *const Browser, n: *Native, frame: ?nanoui.ui.Rect) void {
        const width = b.viewport.widthPx() orelse return n.setZoom(b.zoom);
        const rect = frame orelse return n.setZoom(b.zoom);
        if (!b.web_preview and !b.isLocalPreview()) return n.setZoom(b.zoom);
        n.setFittedZoom(b.zoom, @as(f64, rect.w) / width);
    }

    pub fn setViewport(b: *Browser, vp: Viewport) void {
        b.viewport = vp;
        b.width_invalid = false;
        b.zoom = 1;
        b.app.redraw();
    }

    pub fn applyZoom(b: *Browser, dir: enum { in, out, reset }) void {
        if (comptime builtin.os.tag == .macos) {
            const zdir: Native.ZoomDir = switch (dir) {
                .in => .in,
                .out => .out,
                .reset => .reset,
            };
            b.zoom = Native.nextZoom(b.zoom, zdir);
            if (b.mcp_app) |s| {
                s.setZoom(b.zoom);
            } else if (b.native) |n| b.syncZoom(n, n.rect);
        }
        b.app.redraw();
    }

    pub fn reload(b: *Browser) void {
        b.design_stale = false;
        b.retireInspection();
        b.loads += 1;
        if (b.mcp_app) |s| {
            s.reload();
        } else if (comptime builtin.os.tag == .macos) if (b.native) |n| n.reload();
        b.app.redraw();
    }

    /// A hosted artifact's view goes to a freshly minted frame URL: once, to
    /// that address (an unsigned public address is the same each time, so it
    /// reloads instead). The page already showing stays until the new one
    /// commits. A view that has no web view yet starts on it when it gets one.
    pub fn loadFrame(b: *Browser, frame_url: []const u8) void {
        if (b.artifact_id == null or !@import("artifact_url.zig").isSandboxFrameUrl(frame_url)) return;
        const same = if (b.frame_url) |old| std.mem.eql(u8, old, frame_url) else false;
        const owned = b.app.gpa.dupe(u8, frame_url) catch return;
        if (b.frame_url) |old| b.app.gpa.free(old);
        b.frame_url = owned;
        b.notice.clear();
        b.loads += 1;
        if (comptime builtin.os.tag == .macos) if (b.native) |n| {
            if (same) n.reload() else n.navigate(owned);
        };
        b.app.redraw();
    }

    fn nativeChanged(ctx: *anyopaque) void {
        const b: *Browser = @ptrCast(@alignCast(ctx));
        const n = b.native orelse return;
        const title = n.title();
        // The host tab strip can outlive the selected chat. Don't expose its page title there.
        if (title.len > 0 and b.artifact_id == null and !b.web_preview) b.title.set(title);
        const url = n.url();
        if (n.loading or (url.len > 0 and !std.mem.eql(u8, b.url, url))) b.retireInspection();
        if (b.saved_view == null and b.artifact_id == null and url.len > 0 and web.allowedNavigation(url) and !std.mem.eql(u8, b.url, url)) {
            if (b.app.gpa.dupe(u8, url)) |owned| {
                b.clearDesign();
                b.app.gpa.free(b.url);
                b.url = owned;
            } else |_| {}
        }
        if (!b.editing and !b.choosing_site and b.artifact_id == null and url.len > 0) b.address.set(url);
        if (!n.inspecting) b.inspecting = false;
        if (!n.annotating) b.annotating = false;
        if (n.error_len > 0) b.notice.set(n.error_text[0..n.error_len]) else b.notice.clear();
        b.app.redraw();
    }
};

pub const LinkOwner = Source;

/// Shared conversation/pane ownership for non-web artifact actions. It grants
/// no path access; local bytes must still pass the owning host's read jail.
pub fn sourceOwner(a: *const App, parent: []const u8) ?LinkOwner {
    return source(a, parent);
}

/// Ownership check for local preview targets, allowing an expanded host
/// preview pane so agent `open_preview` updates still land in the active tab.
pub fn previewSourceOwner(a: *const App, parent: []const u8) ?LinkOwner {
    return sourceForPane(a, parent, true);
}

pub fn linkOwner(a: *const App, parent: []const u8, url: []const u8) ?LinkOwner {
    if (!web.allowedNavigation(url)) return null;
    return source(a, parent);
}

/// Injectable OS boundary; tests record the destination without opening a browser.
pub var open_external_url: *const fn ([]const u8) bool = nanoui.shell.openUrl;

/// A one-click override. Explicit destinations (including the context menu)
/// bypass this choice and never change the saved preference.
pub const LinkClick = struct {
    shift: bool = false,
    browser: bool = false,

    pub fn from(c: *const nanoui.ui.Context) LinkClick {
        return .{ .shift = c.input.shift, .browser = c.input.cmd or c.input.ctrl };
    }

    pub fn inPanel(click: LinkClick, kind: @import("github_link.zig").Kind, preferred: bool) bool {
        if (kind != .pull) return preferred;
        return !click.browser and (preferred != click.shift);
    }

    /// macOS reports Control-click as a secondary press.
    pub fn controlPress(c: *const nanoui.ui.Context, action: nanoui.ui.Interaction) bool {
        return builtin.os.tag == .macos and c.input.ctrl and action.right_clicked;
    }
};

pub fn openOnGitHub(a: *App, url: []const u8) void {
    if (!web.allowedNavigation(url)) return a.setNotice("The GitHub link is invalid.");
    if (!open_external_url(url)) a.setNotice("Couldn’t open GitHub. Check your default browser.");
}

pub fn openInternalLink(a: *App, parent: []const u8, url: []const u8) void {
    if (linkOwner(a, parent, url) == null) return;
    open(a, parent, url, null);
}

pub fn openExternalLink(a: *App, parent: []const u8, url: []const u8) void {
    if (linkOwner(a, parent, url) == null) return;
    a.preview_consumers.hold(a.gpa, url);
    if (!open_external_url(url)) return;
    // #240: the OS browser takes the key window; coming back to this chat
    // gives its prompt the keys (`linkReturnFrame`).
    const selected = a.selected orelse return;
    if (std.mem.eql(u8, selected, parent)) a.view.link_return = .{ .chat = std.hash.Wyhash.hash(0, parent) };
}

/// An external transcript link left the window (#240). The prompt gets
/// the keys back when the window is key again, only if they are still
/// where the link left them.
pub const LinkReturn = struct {
    /// Wyhash of the chat the link came from.
    chat: u64,
    /// The focused box as the link left; null until the next frame.
    focus: ?u64 = null,
    /// The window has resigned key since.
    away: bool = false,

    pub const Step = enum { wait, restore, drop };

    /// One frame's decision. Focus dropping to nothing (a closed menu's
    /// row) is not a take; any other box taking it ends the wait.
    pub fn step(r: *LinkReturn, focus: u64, window_active: bool, same_chat: bool, blocked: bool) Step {
        if (!same_chat) return .drop;
        const held = r.focus orelse focus;
        if (focus != held and focus != 0) return .drop;
        r.focus = focus;
        if (!window_active) {
            r.away = true;
            return .wait;
        }
        if (!r.away) return .wait;
        return if (blocked) .drop else .restore;
    }
};

/// Runs before the tree is built, so the composer takes the keys this frame.
pub fn linkReturnFrame(c: *nanoui.ui.Context, a: *App) void {
    if (a.view.link_return == null) return;
    const r = &a.view.link_return.?;
    const same = if (a.selected) |s| std.hash.Wyhash.hash(0, s) == r.chat else false;
    const blocked = @import("view.zig").menuKeepsKeys(a) or @import("view_chat_menu.zig").anyDialog(a) or a.view.close_choice or
        @import("view_tab_strip.zig").active(a) == .host or (c.focus_is_text and c.focus != a.view.composer_id);
    switch (r.step(c.focus, c.input.window_active, same, blocked)) {
        .wait => {},
        .drop => a.view.link_return = null,
        .restore => {
            a.view.link_return = null;
            a.view.focus_composer = true;
        },
    }
}

/// codegraff #941: graff stops a still-listening preview only once this app
/// writes an explicit 0 for its port. Every frame, after tabs settle, the
/// writer is given the web tabs that exist now; it writes only on change.
/// A tab hidden behind another conversation still counts.
pub fn syncPreviewConsumers(a: *App) void {
    if (a.preview_consumers.dir == null) return;
    var urls: std.ArrayList([]const u8) = .empty;
    defer urls.deinit(a.gpa);
    for (a.panels.tabs.items) |t| if (t.browser) |b| {
        if (b.saved_view != null or b.mcp_app != null or b.artifact_id != null or b.url.len == 0) continue;
        urls.append(a.gpa, b.url) catch return;
    };
    a.preview_consumers.sync(a.gpa, a.io, urls.items);
}

/// Transcript links are explicit HTTP(S), not address-bar guesses. A bad
/// link never falls through to an OS opener or a privileged URL scheme.
pub fn openLink(a: *App, parent: []const u8, url: []const u8) void {
    openClickedLink(a, parent, url, .{});
}

pub fn openClickedLink(a: *App, parent: []const u8, url: []const u8, click: LinkClick) void {
    if (linkOwner(a, parent, url) == null) return;
    // Honor the GitHub preference before the test/offscreen browser fallback.
    // Explicit internal/external actions bypass this default dispatcher.
    if (@import("github_link.zig").parse(url)) |target| {
        if (click.inPanel(target.kind, a.settings.get(.open_github_links_in_harness))) return openInternalLink(a, parent, url);
        return openExternalLink(a, parent, url);
    }
    if (@import("ux_rules.zig").BrowseConnect.routeUrl(url) == .local_preview) {
        openInternalLink(a, parent, url);
        return;
    }
    if (!builtin.is_test and a.window != null and !a.offscreen) {
        openExternalLink(a, parent, url);
        return;
    }
    openInternalLink(a, parent, url);
}

/// Open or focus a local dev-server preview inside the embedded loopback WKWebView.
pub fn openPreview(a: *App, parent: []const u8, url: []const u8, title: []const u8) void {
    if (!web.allowedNavigation(url)) return;
    const in_preview = @import("ux_rules.zig").BrowseConnect.routeUrl(url) == .local_preview;
    const owner = sourceForPane(a, parent, in_preview) orelse return;
    const norm = web.normalize(a.gpa, url) catch return;
    defer a.gpa.free(norm);
    for (a.panels.tabs.items, 0..) |tab, idx| {
        const existing = tab.browser orelse continue;
        if (tab.kind != .browser or existing.web_preview or existing.saved_view != null or existing.artifact_id != null or existing.mcp_app != null) continue;
        if (!std.mem.eql(u8, existing.parent, parent)) continue;
        if (!std.mem.eql(u8, existing.url, norm)) continue;
        a.previews.cancelRequest();
        if (!a.panels.host_open or a.panels.active != idx) existing.preview_opened = null;
        if (title.len > 0) existing.title.set(title);
        existing.reload();
        a.panels.active = idx;
        a.panels.host_open = true;
        a.view.strip.focused = .host;
        a.redraw();
        return;
    }
    const b = Browser.create(a, parent) catch return;
    b.pending_source = owner;
    b.navigateFor(norm, in_preview);
    if (title.len > 0) b.title.set(title);
    if (a.panels.pending_browser) |old| old.destroy();
    a.panels.pending_browser = b;
    a.redraw();
}

pub fn activeWebPreview(a: *const App) ?*Browser {
    if (!a.panels.host_open) return null;
    const tab = a.panels.activeTab() orelse return null;
    const b = tab.browser orelse return null;
    return if (b.web_preview and b.belongsTo(a.selected)) b else null;
}

pub fn hideWebPreview(a: *App) void {
    if (activeWebPreview(a) != null) @import("app_panels.zig").toggleHost(a);
}

pub fn canPreview(a: *const App) bool {
    return builtin.os.tag == .macos and source(a, a.selected orelse return false) != null;
}

pub const WebPreviewTarget = union(enum) {
    retained: usize,
    site: @import("app_previews.zig").Service,
    chooser,
};

/// The launcher and the click must agree. A retained tab takes priority
/// over a newly discovered service, keeping its live scroll and form state.
pub fn webPreviewTarget(a: *const App) ?WebPreviewTarget {
    if (!canPreview(a)) return null;
    for (a.panels.tabs.items, 0..) |tab, i| {
        const b = tab.browser orelse continue;
        if (b.web_preview and b.belongsTo(a.selected)) return .{ .retained = i };
    }
    if (@import("app_previews.zig").singleSite(a)) |svc| return .{ .site = svc };
    return .chooser;
}

pub fn openWebPreview(a: *App) void {
    const target = webPreviewTarget(a) orelse return;
    const parent = a.selected.?;
    a.view.strip.expanded = null;
    if (target == .retained) {
        a.panels.host_open = true;
        a.view.strip.focused = .host;
        @import("app_panels.zig").showTab(a, target.retained);
        return;
    }
    const b = Browser.create(a, parent) catch return;
    b.web_preview = true;
    b.title.set("Web preview");
    b.pending_source = source(a, parent);
    if (target == .site) b.navigate(target.site.url);
    if (a.panels.pending_browser) |old| old.destroy();
    a.panels.pending_browser = b;
    a.redraw();
}

pub fn openBlank(a: *App) void {
    open(a, a.selected orelse return, null, null);
}

/// Why `parent`'s saved views can't be shown here, or null when they can: a
/// view is a file on the computer its chat runs on.
pub fn savedViewRefusal(a: *const App, parent: []const u8) ?[]const u8 {
    const chat = a.findChat(parent) orelse return "This view's host is not known yet.";
    const local = a.device_id orelse return "This view's host is not known yet.";
    const host = chat.device_id orelse return "This view's host is not known yet.";
    if (!std.mem.eql(u8, local, host)) return "This view is saved on another computer. Open it there.";
    return null;
}

/// A generated page of the open chat shows in its Artifacts tab; an MCP
/// app's saved result, and a page its chat's transcript doesn't list (or of
/// another pane's chat), keep a browser tab.
pub fn openSaved(a: *App, parent: []const u8, view: saved.View) void {
    if (savedViewRefusal(a, parent)) |why| return a.setNotice(why);
    const here = if (a.selected) |s| std.mem.eql(u8, s, parent) else false;
    const pane = @import("app_artifact_viewer.zig");
    if (view.kind == .html and here and pane.isItem(a, &view.id)) return pane.showKey(a, &view.id);
    open(a, parent, null, view);
}

fn open(a: *App, parent: []const u8, url: ?[]const u8, view: ?saved.View) void {
    const owner = source(a, parent) orelse return;
    const b = Browser.create(a, parent) catch return;
    b.pending_source = owner;
    if (view) |v| {
        b.url = v.url(a.gpa) catch return b.destroy();
        b.saved_view = v;
        b.address.set(b.url);
        b.title.set(if (v.kind == .html) "Generated page" else "MCP App");
        b.focus_address = false;
    } else if (url) |u| b.navigate(u);
    if (a.panels.pending_browser) |old| old.destroy();
    a.panels.pending_browser = b;
    a.redraw();
}

pub fn settleFrame(a: *App) void {
    for (a.panels.tabs.items) |tab| if (tab.browser) |b| @import("workflow_preview.zig").settle(b);
    // Settings covers the chat; only open the preview once its host is visible.
    if (a.view.preview_after_settings and !a.view.settings_open) {
        a.view.preview_after_settings = false;
        if (a.settings.uiMode() == .design and a.panels.pending_browser == null) openWebPreview(a);
    }
    // Keep archived references, but release deleted owners through the same
    // frame-safe surface cleanup as explicit closure. Never prune startup data.
    if (a.chats_synced) {
        var i: usize = 0;
        while (i < a.panels.tabs.items.len) {
            const tab = a.panels.tabs.items[i];
            if (tab.browser) |old| if (a.findChat(old.parent) == null) {
                const before = a.panels.tabs.items.len;
                @import("app_panels.zig").closeTab(a, i);
                if (a.panels.tabs.items.len < before) continue;
            };
            i += 1;
        }
    }
    const b = a.panels.pending_browser orelse return;
    a.panels.pending_browser = null;
    const original = b.pending_source orelse return b.destroy();
    const owner = sourceForPane(a, b.parent, b.web_preview or b.isLocalPreview()) orelse return b.destroy();
    if (owner.tab != original.tab or owner.pane != original.pane or
        (original.project != null and original.project != owner.project)) return b.destroy();
    // A peer link is delivered before deferred pointer promotion. Promote
    // through the ordinary path so canvas text/model/device choices park too.
    const selected = if (a.selected) |id| std.mem.eql(u8, id, b.parent) else false;
    if (b.web_preview and !selected) return b.destroy();
    if (!selected) {
        const pane_index = owner.pane_index orelse return b.destroy();
        a.focusPane(pane_index);
        if (a.selected == null or !std.mem.eql(u8, a.selected.?, b.parent)) return b.destroy();
        // Consume the matching deferred pane-promotion focus queued by the same
        // pointer release so strip.settle() does not overwrite .host below.
        if (a.view.strip.pending) |pending| switch (pending) {
            .focus => |panel| switch (panel) {
                .chat => |ix| if (ix == pane_index) {
                    a.view.strip.pending = null;
                },
                else => {},
            },
            else => {},
        };
    }
    b.pending_source = null;
    if (@import("github_link.zig").parse(b.url)) |target| {
        @import("app_github_repository.zig").openLinked(a, target);
        b.destroy();
        return;
    }
    const p = &a.panels;
    if (b.design_path != null and @import("design_preview.zig").attachToEditor(a, b)) return;
    p.tabs.append(p.gpa, .{ .kind = .browser, .browser = b, .shown = p.bumpShown() }) catch return b.destroy();
    p.active = p.tabs.items.len - 1;
    p.host_open = true;
    a.view.strip.focused = .host;
}

/// Synchronize native visibility after the app has built its overlays.
/// Unlike frame timers, navigation callbacks wake the UI only on change.
pub fn syncNative(a: *App, c: *nanoui.ui.Context) void {
    if (comptime builtin.os.tag != .macos) return;
    const window = a.window orelse return;
    const active = if (a.panels.activeTab()) |t| t.browser else null;
    const modal = a.view.whats_new_open or a.view.setup != null or a.view.project_setup.open or a.view.settings_open or a.picker != .none or a.view.palette.open or a.view.theme_import != null or
        a.view.strip.menu != null or a.view.account_menu or a.view.more_menu or a.view.filter_menu or a.view.space_menu or a.view.checkout_menu or a.view.ref_menu;
    for (a.panels.tabs.items) |t| if (t.browser) |b| {
        const visible = b.usesEmbeddedWebView() and !b.choosing_site and active == b and a.panels.host_open and b.belongsTo(a.selected) and !modal;
        if (visible) b.ensureNative();
        if (b.mcp_app) |s| {
            // Mounted only once its HTML is in: until then the panel draws
            // the loading text or the error, never an empty web view.
            if (visible and s.readyToShow()) {
                if (c.rects.get(b.body_node)) |body| {
                    // Inside the border the app asked for (A7).
                    const rect = if (@import("mcp_app_policy.zig").frameFor(s.prefers_border).border)
                        nanoui.ui.Rect{ .x = body.x + 1, .y = body.y + 1, .w = body.w - 2, .h = body.h - 2 }
                    else
                        body;
                    if (rect.w > 0 and rect.h > 0) {
                        // Covered: hidden (no input reaches it), with its
                        // still image drawn in its place (A4).
                        const covered = overlayCovers(c, rect);
                        if (covered != s.covered) c.changed = true;
                        s.setCovered(covered);
                        if (!covered) s.mount(nanoui.objc.msg(nanoui.objc.Object, window.nswindow, "contentView", .{}), rect);
                        continue;
                    }
                } else c.changed = true;
            }
            s.hide();
            continue;
        }
        const n = b.native orelse continue;
        if (visible) {
            if (c.rects.get(b.body_node)) |rect| {
                const mount_rect = if (b.web_preview or b.isLocalPreview()) viewportRect(rect, b.viewport) else rect;
                if (mount_rect.w > 0 and mount_rect.h > 0 and !overlayCovers(c, mount_rect)) {
                    b.syncZoom(n, mount_rect);
                    n.mount(nanoui.objc.msg(nanoui.objc.Object, window.nswindow, "contentView", .{}), mount_rect);
                    const start = if (b.isLocalPreview()) b.preview_opened else null;
                    const progress = if (start) |opened| @import("app_previews.zig").revealProgress(c.time - opened, c.reduced_motion) else 1;
                    n.setReveal(progress);
                    continue;
                }
            } else c.changed = true;
        }
        n.show(false);
    };
}

fn overlayCovers(c: *nanoui.ui.Context, body: nanoui.ui.Rect) bool {
    for (c.nodes.items) |node| {
        if (node.style.layer == 0) continue;
        const r = c.rects.get(node.id) orelse {
            c.changed = true;
            return true;
        };
        if (r.x < body.x + body.w and r.x + r.w > body.x and r.y < body.y + body.h and r.y + r.h > body.y) return true;
    }
    return false;
}

//! Desktop client subscription to the engine's `WatchPreviews` stream.
//! Tracks local dev servers (Vite, Next.js, Astro, etc.) discovered for the
//! active chat so the side-panel picker and command palette can open them
//! straight into NanoHarness's embedded loopback WKWebView.
const std = @import("std");
const Allocator = std.mem.Allocator;
const App = @import("app.zig").App;
const rpc = @import("rpc.zig");
const requests = @import("requests.zig");

pub const Service = struct {
    id: []const u8,
    name: []const u8,
    hostname: []const u8,
    port: u16,
    url: []const u8,
    project_name: []const u8,
    harness_owned: bool,
};

pub const State = struct {
    arena: ?std.heap.ArenaAllocator = null,
    services: []const Service = &.{},
    proxy_port: u16 = 7331,
    remote: bool = false,
    error_text: ?[]const u8 = null,
    watch_id: ?u64 = null,
    chat_id: ?[]u8 = null,

    pub fn deinit(s: *State, gpa: Allocator) void {
        if (s.arena) |*ar| ar.deinit();
        s.arena = null;
        s.services = &.{};
        s.error_text = null;
        if (s.chat_id) |cid| gpa.free(cid);
        s.chat_id = null;
        s.watch_id = null;
    }

    pub fn clearData(s: *State) void {
        if (s.arena) |*ar| ar.deinit();
        s.arena = null;
        s.services = &.{};
        s.error_text = null;
        s.remote = false;
    }

    /// Replace the active preview list from a streamed `PreviewSnapshot` JSON payload.
    pub fn applySnapshot(s: *State, gpa: Allocator, val: std.json.Value) void {
        if (val != .object) return;
        const o = val.object;
        var next_arena = std.heap.ArenaAllocator.init(gpa);
        errdefer next_arena.deinit();
        const ar = next_arena.allocator();

        const proxy_port: u16 = blk: {
            if (o.get("proxyPort")) |pv| if (pv == .integer and pv.integer > 0 and pv.integer <= 65535) break :blk @intCast(pv.integer);
            break :blk 7331;
        };
        const remote = if (o.get("remote")) |rv| rv == .bool and rv.bool else false;
        const err_text: ?[]const u8 = if (o.get("error")) |ev|
            (if (ev == .string and ev.string.len > 0) ar.dupe(u8, ev.string) catch null else null)
        else
            null;

        var list: std.ArrayList(Service) = .empty;
        if (o.get("services")) |sv| if (sv == .array) {
            for (sv.array.items) |item| {
                if (item != .object) continue;
                const so = item.object;
                const port_i = if (so.get("port")) |pv| (if (pv == .integer and pv.integer > 0 and pv.integer <= 65535) pv.integer else 0) else 0;
                if (port_i == 0) continue;
                const port: u16 = @intCast(port_i);
                const id = strField(ar, so, "id") orelse "";
                const name = strField(ar, so, "name") orelse "dev server";
                const hostname = strField(ar, so, "hostname") orelse "";
                const project_name = strField(ar, so, "projectName") orelse "";
                const harness_owned = if (so.get("harnessOwned")) |hv| hv == .bool and hv.bool else false;
                const url = if (hostname.len > 0)
                    std.fmt.allocPrint(ar, "http://{s}:{d}", .{ hostname, proxy_port }) catch continue
                else
                    std.fmt.allocPrint(ar, "http://localhost:{d}", .{port}) catch continue;
                list.append(ar, .{
                    .id = id,
                    .name = name,
                    .hostname = hostname,
                    .port = port,
                    .url = url,
                    .project_name = project_name,
                    .harness_owned = harness_owned,
                }) catch continue;
            }
        };

        std.mem.sort(Service, list.items, {}, serviceLess);
        const slice = list.toOwnedSlice(ar) catch &.{};

        if (s.arena) |*old| old.deinit();
        s.arena = next_arena;
        s.services = slice;
        s.proxy_port = proxy_port;
        s.remote = remote;
        s.error_text = err_text;
    }
};

fn strField(ar: Allocator, o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    if (v != .string or v.string.len == 0) return null;
    return ar.dupe(u8, v.string) catch null;
}

fn serviceLess(_: void, a: Service, b: Service) bool {
    if (a.port != b.port) return a.port < b.port;
    return std.mem.order(u8, a.name, b.name) == .lt;
}

pub fn disconnected(a: *App) void {
    a.previews.watch_id = null;
}

/// Only auto-subscribe when talking to a live engine socket, or a scene that
/// explicitly defines `WatchPreviews` so unrelated scene tests never see extra
/// RPC frames in `a.engine.sent`.
fn canSubscribe(a: *const App) bool {
    if (a.engine.state != .connected) return false;
    if (a.engine.client != null) return true;
    if (a.engine.scene) |sc| {
        if (sc.value == .object and sc.value.object.get("WatchPreviews") != null) return true;
    }
    return false;
}

/// Keep the active `WatchPreviews` subscription aligned with `a.selected`.
pub fn sync(a: *App) void {
    const p = &a.previews;
    const chat = a.selected orelse {
        cancel(a);
        p.clearData();
        if (p.chat_id) |old| {
            a.gpa.free(old);
            p.chat_id = null;
        }
        return;
    };
    const same_chat = if (p.chat_id) |cur| std.mem.eql(u8, cur, chat) else false;
    if (same_chat and p.watch_id != null) return;
    cancel(a);
    if (!same_chat) {
        p.clearData();
        if (p.chat_id) |old| a.gpa.free(old);
        p.chat_id = a.gpa.dupe(u8, chat) catch null;
    }
    if (!canSubscribe(a)) return;
    p.watch_id = a.send_(requests.watchPreviews(chat), .of(App, a, onPreviews));
}

fn cancel(a: *App) void {
    if (a.previews.watch_id) |id| {
        a.engine.cancel(id);
        a.previews.watch_id = null;
    }
}

fn onPreviews(a: *App, id: u64, r: rpc.Reply) void {
    if (a.previews.watch_id != id) return;
    switch (r) {
        .item => |v| {
            a.previews.applySnapshot(a.gpa, v);
            a.redraw();
        },
        .done, .err => a.previews.watch_id = null,
        .ok => {},
    }
}

/// A remote process without a proxy is not a site on this Mac. Never
/// substitute a similarly numbered local service or a previous chat's URL.
pub fn available(a: *const App, svc: Service) bool {
    const selected = a.selected orelse return false;
    if (a.previews.chat_id) |id| if (!std.mem.eql(u8, id, selected)) return false;
    if (a.previews.remote and !std.mem.endsWith(u8, svc.hostname, ".localhost")) return false;
    if (std.mem.indexOfAny(u8, svc.hostname, "/\\?#:@") != null) return false;
    return @import("browser_url.zig").loopbackPort(svc.url) != null and
        @import("ux_rules.zig").BrowseConnect.routeUrl(svc.url) == .local_preview;
}

pub fn singleSite(a: *const App) ?Service {
    var only: ?Service = null;
    for (a.previews.services) |svc| {
        if (!available(a, svc)) continue;
        if (only != null) return null;
        only = svc;
    }
    return only;
}

/// Open a discovered preview service in the embedded loopback WKWebView.
pub fn openService(a: *App, ix: usize) void {
    if (ix >= a.previews.services.len) return;
    const chat = a.selected orelse return;
    const svc = a.previews.services[ix];
    @import("app_browser.zig").openPreview(a, chat, svc.url, svc.name);
}

/// Open the first discovered preview service, if any.
pub fn openFirst(a: *App) bool {
    if (a.previews.services.len == 0) return false;
    openService(a, 0);
    return true;
}

/// Compact display label for side-panel picker rows and palette entries.
pub fn formatLabel(buf: []u8, svc: Service) []const u8 {
    return std.fmt.bufPrint(buf, "{s} · :{d}", .{ svc.name, svc.port }) catch svc.name;
}

/// Top-bar 1-click Live preview chip width & visibility (zero footprint when no server runs).
pub const topbar_width: f32 = 76;

pub fn topbarVisible(a: *const App) bool {
    return !a.view.settings_open and a.previews.services.len > 0;
}

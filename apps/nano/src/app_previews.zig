//! Desktop client subscription to the engine's `WatchPreviews` stream.
//! Tracks local dev servers (Vite, Next.js, Astro, etc.) discovered for the
//! active chat so the side-panel picker and command palette can open them
//! straight into NanoHarness's embedded loopback WKWebView.
const std = @import("std");
const Allocator = std.mem.Allocator;
const App = @import("app.zig").App;
const rpc = @import("rpc.zig");
const requests = @import("requests.zig");
const preview_url = @import("preview_url.zig");

pub const Service = struct {
    id: []const u8,
    name: []const u8,
    hostname: []const u8,
    port: u16,
    url: []const u8,
    project_name: []const u8,
    harness_owned: bool,
};

const Request = struct {
    submitted_at: f64,
    // Discovery may narrow the choices, but it cannot make the choice.
    choosing: bool = false,
};

pub const OpenRequest = struct {
    seq: u64,
    url: []const u8,
    title: ?[]const u8 = null,
};

pub const State = struct {
    arena: ?std.heap.ArenaAllocator = null,
    services: []const Service = &.{},
    local_sites: []const usize = &.{},
    proxy_port: u16 = 7331,
    remote: bool = false,
    error_text: ?[]const u8 = null,
    watch_id: ?u64 = null,
    chat_id: ?[]u8 = null,
    // A pending request lives only as long as this chat's subscription.
    request: ?Request = null,
    submitted: u64 = 0,
    accepted_sequence: u64 = 0,
    design: ?@import("design_preview.zig").Request = null,
    generation: u64 = 0,
    open_request: ?OpenRequest = null,
    consumed_open_seq: std.StringHashMapUnmanaged(u64) = .empty,

    pub fn cancelRequest(s: *State) void {
        s.request = null;
        s.design = null;
        s.generation +%= 1;
    }

    pub fn clearConsumedOpenSeq(s: *State, gpa: Allocator) void {
        var it = s.consumed_open_seq.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        s.consumed_open_seq.clearAndFree(gpa);
    }

    pub fn deinit(s: *State, gpa: Allocator) void {
        s.clearData();
        s.clearConsumedOpenSeq(gpa);
        if (s.chat_id) |cid| gpa.free(cid);
        s.chat_id = null;
        s.watch_id = null;
    }

    pub fn clearData(s: *State) void {
        s.cancelRequest();
        if (s.arena) |*ar| ar.deinit();
        s.arena = null;
        s.services = &.{};
        s.local_sites = &.{};
        s.error_text = null;
        s.remote = false;
        s.open_request = null;
    }

    /// Replace the active preview list from a streamed `PreviewSnapshot` JSON payload.
    pub fn applySnapshot(s: *State, gpa: Allocator, val: std.json.Value) void {
        if (val != .object) {
            s.error_text = "Invalid preview response";
            return;
        }
        const o = val.object;
        var next_arena = std.heap.ArenaAllocator.init(gpa);
        errdefer next_arena.deinit();
        const ar = next_arena.allocator();

        const proxy_port: u16 = blk: {
            if (o.get("proxyPort")) |pv| if (pv == .integer and pv.integer > 0 and pv.integer <= 65535) break :blk @intCast(pv.integer);
            break :blk 7331;
        };
        const remote = if (o.get("remote")) |rv| rv != .bool or rv.bool else false;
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
                const hostname = if (so.get("hostname")) |host| switch (host) {
                    .string => ar.dupe(u8, host.string) catch continue,
                    .null => "",
                    else => continue,
                } else "";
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
        // Bind choices to the same snapshot arena as their names and URLs.
        // Two discovery records for one endpoint give one button and one key.
        var sites: std.ArrayList(usize) = .empty;
        var seen: std.StringHashMapUnmanaged(void) = .{};
        if (!remote and err_text == null) for (slice, 0..) |svc, i| {
            if (!localEndpoint(svc)) continue;
            const entry = seen.getOrPut(ar, svc.url) catch continue;
            if (!entry.found_existing) sites.append(ar, i) catch continue;
        };

        const open_request: ?OpenRequest = blk: {
            const rv = o.get("openRequest") orelse break :blk null;
            if (rv == .null) break :blk null;
            if (rv != .object) break :blk null;
            const ro = rv.object;
            const seq_v = ro.get("seq") orelse break :blk null;
            const seq: u64 = switch (seq_v) {
                .integer => |n| if (n > 0) @intCast(n) else break :blk null,
                .number_string => |ns| sblk: {
                    if (ns.len == 0) break :blk null;
                    for (ns) |b| if (!std.ascii.isDigit(b)) break :blk null;
                    break :sblk std.fmt.parseInt(u64, ns, 10) catch break :blk null;
                },
                else => break :blk null,
            };
            if (seq == 0) break :blk null;
            const url_v = ro.get("url") orelse break :blk null;
            if (url_v != .string or url_v.string.len == 0) break :blk null;
            const title: ?[]const u8 = if (ro.get("title")) |tv| switch (tv) {
                .null => null,
                .string => tblk: {
                    const cleaned = preview_url.cleanTitle(tv.string) catch break :blk null;
                    if (cleaned) |t| break :tblk ar.dupe(u8, t) catch break :blk null;
                    break :tblk null;
                },
                else => break :blk null,
            } else null;
            const url = ar.dupe(u8, url_v.string) catch break :blk null;
            break :blk .{ .seq = seq, .url = url, .title = title };
        };

        if (s.arena) |*old| old.deinit();
        s.arena = next_arena;
        s.services = slice;
        s.local_sites = sites.items;
        s.proxy_port = proxy_port;
        s.remote = remote;
        s.error_text = err_text;
        s.open_request = open_request;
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
    if (a.previews.request != null) a.setCalmNotice("Preview discovery stopped. Reconnect to the engine and ask again.");
    a.previews.watch_id = null;
    a.previews.clearData();
    // An engine restart resets next_open_seq to 1, so drop stale per-chat seq
    // high-water marks when the engine connection drops.
    a.previews.clearConsumedOpenSeq(a.gpa);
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
        // A first send precedes select(). Bind it once so leaving and
        // returning before acknowledgment cannot revive its permission.
        for (a.pending_sends.items) |send| {
            if (send.preview_generation == null and std.mem.eql(u8, send.chat, chat))
                send.preview_generation = p.generation;
        }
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
            tryRequestedPreview(a);
            tryAgentOpenPreview(a);
            a.redraw();
        },
        .done => {
            a.previews.watch_id = null;
            if (a.previews.request != null) fail(a, "Preview discovery stopped. Ask again when the server is running.");
        },
        .err => {
            if (a.previews.request != null) fail(a, "The engine couldn’t list preview servers. Check the project and ask again.");
            disconnected(a);
        },
        .ok => {},
    }
}

/// A remote process without a proxy is not a site on this Mac. Never
/// substitute a similarly numbered local service or a previous chat's URL.
pub fn available(a: *const App, svc: Service) bool {
    const selected = a.selected orelse return false;
    if (a.previews.chat_id) |id| if (!std.mem.eql(u8, id, selected)) return false;
    if (a.previews.remote and !std.mem.endsWith(u8, svc.hostname, ".localhost")) return false;
    return localEndpoint(svc);
}

fn localEndpoint(svc: Service) bool {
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

/// Match a whole request in a locally submitted prompt. Never infer an
/// address from prose, tool output, a link in the transcript or a draft.
pub fn requestsPreview(prompt: []const u8) bool {
    const text = std.mem.trim(u8, prompt, " \t\r\n");
    if (text.len == 0 or text.len > 96) return false;
    var buf: [96]u8 = undefined;
    var words = std.mem.tokenizeAny(u8, std.mem.trimEnd(u8, std.ascii.lowerString(&buf, text), ".!?"), " \t");
    var verb = words.next() orelse return false;
    if (oneOf(verb, &.{ "can", "could", "would" })) {
        if (!oneOf(words.next() orelse return false, &.{ "you", "we" })) return false;
        verb = words.next() orelse return false;
    } else if (oneOf(verb, &.{ "let's", "let’s", "lets" })) {
        verb = words.next() orelse return false;
    }
    if (oneOf(verb, &.{ "please", "please," })) verb = words.next() orelse return false;
    if (!oneOf(verb, &.{ "open", "show", "preview" })) return false;
    var noun = words.next() orelse return false;
    if (std.mem.eql(u8, verb, "show") and std.mem.eql(u8, noun, "me")) noun = words.next() orelse return false;
    if (oneOf(noun, &.{ "the", "my", "our", "this" })) noun = words.next() orelse return false;
    if (!oneOf(noun, &.{ "app", "website", "site", "application" })) return false;
    const suffix = words.next() orelse return true;
    if (std.mem.eql(u8, suffix, "in")) {
        var target = words.next() orelse return false;
        if (std.mem.eql(u8, target, "the")) target = words.next() orelse return false;
        if (!oneOf(target, &.{ "webkit", "preview", "codegraff" })) return false;
    } else if (!std.mem.eql(u8, suffix, "please")) return false;
    return words.next() == null;
}

fn oneOf(word: []const u8, choices: []const []const u8) bool {
    for (choices) |choice| if (std.mem.eql(u8, word, choice)) return true;
    return false;
}

pub fn accepted(send: *const @import("app_send_feedback.zig").Pending) void {
    const a = send.app;
    const chat = send.chat;
    const p = &a.previews;
    if (send.preview_generation != p.generation) return;
    if (!std.mem.eql(u8, a.selected orelse return, chat) or
        !std.mem.eql(u8, p.chat_id orelse return, chat)) return;
    // Replies may arrive out of order, even for two sends in one frame.
    if (send.preview_sequence <= p.accepted_sequence) return;
    p.accepted_sequence = send.preview_sequence;
    p.request = null;
    if (!requestsPreview(send.part.text.items)) return @import("design_preview.zig").accepted(send);
    p.design = null;
    p.request = .{ .submitted_at = send.submitted_at };
    tryRequestedPreview(a);
}

fn fail(a: *App, message: []const u8) void {
    a.previews.request = null;
    a.setCalmNotice(message);
}

/// A deadline wakes an otherwise idle window, including with motion disabled.
/// Recheck ownership on snapshot delivery and activation as well as each tick.
pub fn tick(a: *App, now: f64) ?f64 {
    const p = &a.previews;
    const req = p.request orelse return null;
    const deadline = req.submitted_at + 90;
    if (a.selected == null or p.chat_id == null or !std.mem.eql(u8, a.selected.?, p.chat_id.?) or
        a.panels.pending_browser != null or now < req.submitted_at)
    {
        p.request = null;
    } else if (now >= deadline) {
        fail(a, if (req.choosing) "Preview selection expired. Ask again to choose a site." else "No local preview appeared in 90 seconds. Start the server and ask again.");
    } else if (a.engine.state != .connected or p.error_text != null) {
        fail(a, "The engine couldn’t list preview servers. Check the connection and ask again.");
    } else if (p.remote) {
        fail(a, "This project runs on another computer. Open the preview there.");
    } else if (p.watch_id == null and p.local_sites.len == 0) {
        fail(a, "Preview discovery stopped. Ask again when the server is running.");
    } else return deadline;
    return null;
}

fn tryRequestedPreview(a: *App) void {
    _ = tick(a, a.now) orelse return;
    const p = &a.previews;
    if (p.local_sites.len > 1) p.request.?.choosing = true;
    if (p.local_sites.len == 1 and !p.request.?.choosing) choose(a, p.local_sites[0]);
}

fn isAllowedAgentPreviewUrl(url: []const u8) bool {
    return preview_url.isAllowed(url);
}

fn tryAgentOpenPreview(a: *App) void {
    const chat = a.selected orelse return;
    const p = &a.previews;
    const preview_chat = p.chat_id orelse return;
    if (!std.mem.eql(u8, chat, preview_chat)) return;
    if (p.remote) return;
    const req = p.open_request orelse return;
    if (req.seq == 0) return;
    if (req.seq <= (p.consumed_open_seq.get(chat) orelse 0)) return;
    // Record before opening so closing the tab, switching chats, or a refused
    // URL/state never loops on replay of the same sequence.
    if (p.consumed_open_seq.getPtr(chat)) |slot| {
        slot.* = req.seq;
    } else {
        const key = a.gpa.dupe(u8, chat) catch return;
        p.consumed_open_seq.put(a.gpa, key, req.seq) catch {
            a.gpa.free(key);
            return;
        };
    }
    if (!isAllowedAgentPreviewUrl(req.url)) return;
    if (a.findChat(chat)) |ch| {
        if (ch.archived) return;
    } else if (a.chats_synced) return;
    const app_browser = @import("app_browser.zig");
    if (app_browser.previewSourceOwner(a, chat) == null) return;
    // Clear any pending manual preview wait without bumping generation so
    // unrelated in-flight sends keep their correlation.
    p.request = null;
    app_browser.openPreview(a, chat, req.url, req.title orelse "");
}

pub fn choose(a: *App, index: usize) void {
    _ = tick(a, a.now) orelse return;
    const p = &a.previews;
    if (index >= p.services.len or !available(a, p.services[index])) return;
    // Consume before opening. A late snapshot must never undo a close.
    p.request = null;
    openService(a, index);
}

pub fn revealProgress(elapsed: f64, reduced: bool) f32 {
    // The native page and toolbar fade together at the final pane width.
    const token = @import("motion_rules.zig").MotionToken.fade;
    return if (reduced) 1 else token.ease(@floatCast(elapsed / token.seconds()));
}

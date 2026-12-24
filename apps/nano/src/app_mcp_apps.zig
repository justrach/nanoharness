//! Asynchronous SEP-1865 MCP Apps session coordinator & browser tab integration.
//! Never blocks the UI thread: resource fetches (`McpAppFetchResource`) and app
//! tool invocations (`McpAppCallTool`) dispatch through `a.engine.call`.
//!
//! What an app may do on its own, and what waits for the person:
//! - `tools/call` runs at once for a tool the server marks read-only (the
//!   engine's `readOnlyAppTools`; each such run leaves a quiet line,
//!   `ReadOnlyRun`), or one the person allowed for this app; any other
//!   asks first (Allow once,
//!   Always for this app, Deny). At most `max_in_flight` calls run, and at
//!   most `call_burst` start at once, refilled at `call_refill_per_s` (the
//!   engine's own limits).
//! - `ui/message` is a proposal the person inserts or dismisses, only from
//!   the app on screen in the selected chat. Inserting never replaces a draft.
//! - `ui/open-link` and `ui/request-display-mode` need the app on screen and
//!   a press or key in it within `gesture_window_ms`; a link also asks first.
//! - `ui/update-model-context` is answered "not supported": nothing reaches
//!   the model. The text is kept on the session only, never shown as synced.
//! - The account (`hostContext.account`) goes only to a server the person
//!   shared it with in Settings → MCP servers.
//! - An app that declares other origins (`_meta.ui.csp`) loads nothing
//!   until the person answers: Allow once, Always for this app (kept in
//!   `a.settings` under `policy.domain_consent_settings_key`, per server,
//!   server URL, resource and exact set), or Deny (inline content only).
//! - Camera and microphone, when declared, are asked for each time the
//!   app's frame wants them, on screen only; geolocation and clipboard
//!   writes are never granted (docs/test-plans/mcp-apps-real-apps.md Q6).
//! - A closed app is sent `ui/resource-teardown` and its web view waits
//!   for the answer, at most `policy.teardown_timeout_ms`.
const std = @import("std");
const builtin = @import("builtin");
const json = std.json;
const nanoui = @import("nanoui");
const Allocator = std.mem.Allocator;

const App = @import("app.zig").App;
const Browser = @import("app_browser.zig").Browser;
const rpc = @import("rpc.zig");
const requests = @import("requests.zig");
const theme = @import("theme.zig");
const host = @import("mcp_app_host.zig");
const policy = @import("mcp_app_policy.zig");
const saved = @import("saved_view.zig");
const McpAppNative = @import("mcp_app_native.zig").McpAppNative;

/// The engine's own limits per app session (`crates/engine/src/mcp_apps.rs`):
/// 4 in flight, and a bucket of 8 calls refilled at 2 a second.
pub const max_in_flight: u8 = 4;
pub const call_burst: f64 = 8;
pub const call_refill_per_s: f64 = 2;
pub const gesture_window_ms: i64 = 5_000;
pub const message_interval_ms: i64 = 2_000;
pub const link_interval_ms: i64 = 2_000;
const max_text: usize = 4096;

/// `<server>` of a tool named `mcp__<server>__<tool>`: the one identity an
/// app's server is taken from (the engine's `split_mcp_tool_name`).
pub fn serverOfToolName(name: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, name, "mcp__")) return null;
    const rest = name["mcp__".len..];
    const cut = std.mem.indexOf(u8, rest, "__") orelse return null;
    if (cut == 0 or cut + 2 >= rest.len) return null;
    return rest[0..cut];
}

pub const PartData = struct {
    server_name: []u8,
    resource_uri: []u8,
    tool_name: []u8,
    title: ?[]u8 = null,

    /// A synced `mcpApp` part: identifiers only. Its tool input and result
    /// stay on the device that ran the tool and come with the fetch
    /// (`McpAppFetchResource` with `chatId` + `toolCallId`); a part that
    /// still carries them is not read for them.
    pub fn parse(gpa: Allocator, v: json.Value) !?PartData {
        if (v != .object) return null;
        const o = v.object;
        const server = switch (o.get("serverName") orelse return null) {
            .string => |s| if (s.len > 0) s else return null,
            else => return null,
        };
        const uri = switch (o.get("resourceUri") orelse return null) {
            .string => |s| if (std.mem.startsWith(u8, s, "ui://")) s else return null,
            else => return null,
        };
        const tool = switch (o.get("toolName") orelse return null) {
            .string => |s| if (s.len > 0) s else return null,
            else => return null,
        };

        const srv_d = try gpa.dupe(u8, server);
        errdefer gpa.free(srv_d);
        const uri_d = try gpa.dupe(u8, uri);
        errdefer gpa.free(uri_d);
        const tool_d = try gpa.dupe(u8, tool);
        errdefer gpa.free(tool_d);

        const title_d: ?[]u8 = if (o.get("title")) |tv| switch (tv) {
            .string => |s| if (s.len > 0) try gpa.dupe(u8, s) else null,
            else => null,
        } else null;
        return .{
            .server_name = srv_d,
            .resource_uri = uri_d,
            .tool_name = tool_d,
            .title = title_d,
        };
    }

    pub fn deinit(self: *PartData, gpa: Allocator) void {
        gpa.free(self.server_name);
        gpa.free(self.resource_uri);
        gpa.free(self.tool_name);
        if (self.title) |s| gpa.free(s);
        self.* = undefined;
    }
};

fn boundedJson(gpa: Allocator, v: ?json.Value) !?[]u8 {
    const val = v orelse return null;
    if (val == .null) return null;
    if (!host.jsonBounded(val, host.max_json_depth, host.max_json_nodes)) return null;
    return try json.Stringify.valueAlloc(gpa, val, .{});
}

pub const LaunchSpec = struct {
    server_name: []const u8,
    resource_uri: []const u8,
    tool_name: []const u8 = "",
    title: ?[]const u8 = null,
    /// The tool row that opened it (its chat and part id): the engine
    /// reads that call's input and result from this device's journal.
    /// Both or neither; none from Settings.
    chat_id: ?[]const u8 = null,
    tool_call_id: ?[]const u8 = null,
    /// The row's own (synced, capped) output, shown while the app loads.
    preview_text: ?[]const u8 = null,
    /// The one folder the server's config is read from, for the fetch and
    /// every call (Settings' list used it too). Null: the chat's.
    cwd: ?[]const u8 = null,
    /// The tool row's offline snapshot, offered when the live app fails.
    saved_view: ?saved.View = null,
};

const PendingToolCall = struct {
    session_id: u64,
    rpc_id: host.OwnedRpcId,
    /// The tool called (owned), and whether it ran unasked because the
    /// server marks it read-only.
    tool: []u8,
    read_only: bool = false,

    fn deinit(p: *PendingToolCall, gpa: Allocator) void {
        p.rpc_id.deinit(gpa);
        gpa.free(p.tool);
    }
};

pub const AppSummary = struct {
    resource_uri: []u8,
    title: ?[]u8 = null,
    tool_name: []u8,
};

/// Settings → MCP servers' list of one server's apps (`McpAppList`).
pub const ServerApps = struct {
    phase: enum { loading, loaded, failed } = .loading,
    apps: []AppSummary = &.{},
    err: ?[]u8 = null,
    cwd: ?[]u8 = null,
    call: ?u64 = null,
    /// Why the last Open from this list didn't open (no chat selected...).
    open_err: ?[]const u8 = null,

    fn deinit(l: *ServerApps, gpa: Allocator) void {
        for (l.apps) |app| {
            gpa.free(app.resource_uri);
            if (app.title) |t| gpa.free(t);
            gpa.free(app.tool_name);
        }
        if (l.apps.len > 0) gpa.free(l.apps);
        if (l.err) |e| gpa.free(e);
        if (l.cwd) |c| gpa.free(c);
        l.* = .{};
    }
};

/// Where the answer to a permission request goes (`Session.requestPermission`).
pub const PermissionReply = @import("mcp_app_native.zig").PermissionReply;

/// Sessions whose tab closed and whose app hasn't answered its teardown
/// yet (A6).
pub fn tearingDownCount(a: *const App) usize {
    return a.mcp_apps.tearing_down.items.len;
}

/// Destroys the closed sessions that answered their teardown or ran out of
/// time (A6).
pub fn tickTeardowns(a: *App, now_ms: i64) void {
    const list = &a.mcp_apps.tearing_down;
    var i: usize = 0;
    while (i < list.items.len) {
        const s = list.items[i];
        const w = s.teardown orelse {
            _ = list.orderedRemove(i);
            s.finalDestroy();
            continue;
        };
        if (w.finished(now_ms, if (s.teardown_answered) w.id else null)) {
            _ = list.orderedRemove(i);
            s.finalDestroy();
            continue;
        }
        i += 1;
    }
}

/// Per frame of the app's loop: teardowns that finished, panel sizes that
/// settled, colour probes that are due. The seconds until the next thing
/// due, if any.
pub fn tick(a: *App, now: f64) ?f64 {
    const now_ms = a.nowMs();
    tickTeardowns(a, now_ms);
    var next_ms: ?i64 = null;
    const soonest = struct {
        fn f(cur: ?i64, at: ?i64) ?i64 {
            const x = at orelse return cur;
            return if (cur) |c| @min(c, x) else x;
        }
    }.f;
    for (a.mcp_apps.tearing_down.items) |s| if (s.teardown) |w| {
        next_ms = soonest(next_ms, w.since_ms + policy.teardown_timeout_ms);
    };
    var it = a.mcp_apps.sessions.valueIterator();
    while (it.next()) |sp| {
        const s = sp.*;
        s.tickContainer(now_ms);
        next_ms = soonest(next_ms, if (s.initialized) s.container.dueAt() else null);
        s.tickProbe(now_ms);
        next_ms = soonest(next_ms, s.nextProbeAt());
    }
    const at = next_ms orelse return null;
    return now + @as(f64, @floatFromInt(@max(0, at - now_ms))) / 1000.0 + 0.001;
}

/// The open app tabs as `policy.SavedTab`s, in strip order.
fn savedTabs(a: *const App, out: []policy.SavedTab) []policy.SavedTab {
    var n: usize = 0;
    for (a.panels.tabs.items) |tab| {
        if (n == out.len) break;
        const b = tab.browser orelse continue;
        const s = b.mcp_app orelse continue;
        out[n] = .{
            .chat = s.parent,
            .server_name = s.server_name,
            .resource_uri = s.resource_uri,
            .tool_name = s.tool_name,
            .title = s.title,
            .chat_id = s.chat_id,
            .tool_call_id = s.tool_call_id,
            // "" keeps an app from Settings on the folder it was listed
            // from (none): restored, it doesn't take the chat's.
            .cwd = s.cwd orelse "",
        };
        n += 1;
    }
    return out[0..n];
}

/// Writes the open app tabs to `a.settings` (A5): identifiers only, never
/// a payload, the page, a session or a consent. Only once this run has
/// restored them or opened one, so a launch never writes over what the
/// last run saved before it is read.
pub fn saveTabs(a: *App) void {
    if (!a.mcp_apps.tabs_armed) return;
    var buf: [policy.max_saved_tabs]policy.SavedTab = undefined;
    var tabs = savedTabs(a, &buf);
    var fp = std.hash.Wyhash.init(0x7461_6273);
    for (a.panels.tabs.items) |tab| if (tab.browser) |b| if (b.mcp_app) |s| fp.update(std.mem.asBytes(&s.id));
    const print = fp.final();
    if (a.mcp_apps.saved_tabs_fp) |old| if (old == print) return;
    // An app opened before the chats arrived (`restoreTabs` hasn't read
    // the last run's tabs yet): those stay saved after it, to be restored.
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    if (!a.mcp_apps.tabs_restored) if (a.settings.text(policy.app_tabs_settings_key)) |prev| {
        const earlier = policy.decodeTabs(arena.allocator(), prev) catch &.{};
        var n = tabs.len;
        for (earlier) |t| {
            if (n == buf.len) break;
            const open_now = for (buf[0..n]) |o| {
                if (sameSavedTab(o, t)) break true;
            } else false;
            if (open_now) continue;
            buf[n] = t;
            n += 1;
        }
        tabs = buf[0..n];
    };
    const text = policy.encodeTabs(a.gpa, tabs) catch return;
    defer a.gpa.free(text);
    a.mcp_apps.saved_tabs_fp = print;
    const old = a.settings.text(policy.app_tabs_settings_key);
    if (old) |o| if (std.mem.eql(u8, o, text)) return;
    // Nothing open and nothing saved: nothing to write.
    if (old == null and tabs.len == 0) return;
    a.settings.setText(policy.app_tabs_settings_key, text);
}

/// The same app tab: one chat, server, resource and tool row.
fn sameSavedTab(x: policy.SavedTab, y: policy.SavedTab) bool {
    const eqlOpt = struct {
        fn f(p: ?[]const u8, q: ?[]const u8) bool {
            if (p == null or q == null) return p == null and q == null;
            return std.mem.eql(u8, p.?, q.?);
        }
    }.f;
    return std.mem.eql(u8, x.chat, y.chat) and std.mem.eql(u8, x.server_name, y.server_name) and
        std.mem.eql(u8, x.resource_uri, y.resource_uri) and eqlOpt(x.chat_id, y.chat_id) and eqlOpt(x.tool_call_id, y.tool_call_id);
}

/// Reopens the app tabs `saveTabs` wrote, as tabs that fetch their app on
/// first show (A5), with the panel left as it is: a restart contacts no
/// server by itself (Q15). Once per run; a tab for a chat that's gone, on
/// another computer, or already open is skipped. Grants don't come back;
/// an "Always" for an app's origins does, from its own settings key.
pub fn restoreTabs(a: *App) void {
    if (a.mcp_apps.tabs_restored) return;
    a.mcp_apps.tabs_restored = true;
    a.mcp_apps.tabs_armed = true;
    const text = a.settings.text(policy.app_tabs_settings_key) orelse return;
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const tabs = policy.decodeTabs(arena.allocator(), text) catch return;
    for (tabs) |t| {
        _ = a.findChat(t.chat) orelse continue;
        if (remoteChat(a, t.chat) != null) continue;
        if (findAppTab(a, t.chat, .{ .server_name = t.server_name, .resource_uri = t.resource_uri, .chat_id = t.chat_id, .tool_call_id = t.tool_call_id }) != null) continue;
        const b = Browser.create(a, t.chat) catch continue;
        const spec: LaunchSpec = .{
            .server_name = t.server_name,
            .resource_uri = t.resource_uri,
            .tool_name = t.tool_name,
            .title = t.title,
            .chat_id = t.chat_id,
            .tool_call_id = t.tool_call_id,
            .cwd = t.cwd,
        };
        const s = Session.create(a, t.chat, spec, t.cwd orelse resolveCwd(a, t.chat)) catch {
            b.destroy();
            continue;
        };
        s.restored = true;
        s.loading = false;
        b.mcp_app = s;
        nameTab(b, s) catch {
            b.destroy();
            continue;
        };
        const p = &a.panels;
        p.tabs.append(p.gpa, .{ .kind = .browser, .browser = b, .shown = p.bumpShown() }) catch {
            b.destroy();
            continue;
        };
    }
    a.redraw();
}

/// The open tab already showing this app: for a tool row, the one opened
/// from that row (each call has its own, A8); from Settings, the one for
/// that server and resource opened without a row.
fn findAppTab(a: *const App, parent: []const u8, spec: LaunchSpec) ?usize {
    const from_row = spec.chat_id != null and spec.tool_call_id != null;
    for (a.panels.tabs.items, 0..) |tab, idx| {
        if (tab.kind != .browser) continue;
        const existing = tab.browser orelse continue;
        const s = existing.mcp_app orelse continue;
        if (!std.mem.eql(u8, s.parent, parent)) continue;
        if (!std.mem.eql(u8, s.server_name, spec.server_name)) continue;
        if (!std.mem.eql(u8, s.resource_uri, spec.resource_uri)) continue;
        if (from_row) {
            const call = s.tool_call_id orelse continue;
            const chat = s.chat_id orelse continue;
            if (!std.mem.eql(u8, call, spec.tool_call_id.?) or !std.mem.eql(u8, chat, spec.chat_id.?)) continue;
        } else if (s.tool_call_id != null) continue;
        return idx;
    }
    return null;
}

fn nameTab(b: *Browser, s: *const Session) !void {
    b.url = try b.app.gpa.dupe(u8, s.resource_uri);
    b.address.set(b.url);
    // The tab names the app and the server it comes from.
    var tab_buf: [256]u8 = undefined;
    b.title.set(std.fmt.bufPrint(&tab_buf, "{s} · {s}", .{ s.title, s.server_name }) catch s.title);
    b.focus_address = false;
}

/// This computer's language (BCP 47) and time zone (IANA), for
/// `hostContext.locale` and `timeZone`. Read once; "en-US" and "UTC" when
/// the system doesn't say.
fn hostLocale(a: *App) struct { locale: []const u8, time_zone: []const u8 } {
    const st = &a.mcp_apps;
    if (!st.locale_read) {
        st.locale_read = true;
        if (comptime builtin.os.tag == .macos) {
            const objc = nanoui.objc;
            const pool = objc.Pool.push();
            defer pool.pop();
            const langs = objc.msg(?objc.Object, objc.class("NSLocale"), "preferredLanguages", .{});
            if (langs) |l| if (objc.msg(objc.NSUInteger, l, "count", .{}) > 0) {
                const first = objc.msg(?objc.Object, l, "firstObject", .{});
                st.locale_len = copyClean(&st.locale_buf, objc.fromNSString(first), "-");
            };
            const tz = objc.msg(?objc.Object, objc.class("NSTimeZone"), "localTimeZone", .{});
            if (tz) |z| st.tz_len = copyClean(&st.tz_buf, objc.fromNSString(objc.msg(?objc.Object, z, "name", .{})), "/_+-");
        }
    }
    const locale = st.locale_buf[0..st.locale_len];
    const tz = st.tz_buf[0..st.tz_len];
    return .{
        .locale = if (locale.len >= 2 and std.ascii.isAlphabetic(locale[0])) locale else "en-US",
        .time_zone = if (tz.len > 0) tz else "UTC",
    };
}

/// `src` if it is only letters, digits and `extra`, else nothing.
fn copyClean(buf: []u8, src: []const u8, extra: []const u8) usize {
    if (src.len == 0 or src.len > buf.len) return 0;
    for (src) |b| if (!std.ascii.isAlphanumeric(b) and std.mem.indexOfScalar(u8, extra, b) == null) return 0;
    @memcpy(buf[0..src.len], src);
    return src.len;
}

pub const DeliverHook = struct {
    ctx: *anyopaque,
    func: *const fn (*anyopaque, []const u8) void,
};

pub const ToolCallHook = struct {
    ctx: *anyopaque,
    func: *const fn (*anyopaque, *Session, host.RpcId, []const u8, ?json.Value) void,
};

/// A tool an app ran without asking because its server marks it read-only,
/// kept so the run is never invisible: a quiet line under the app's tool
/// row (`chat` + `tool_call_id`; none for an app opened from Settings) and
/// in its panel. Repeats of one tool and outcome share a line and a count.
pub const ReadOnlyRun = struct {
    chat: []u8,
    tool_call_id: ?[]u8,
    tool: []u8,
    failed: bool = false,
    count: u32 = 1,

    fn deinit(r: *ReadOnlyRun, gpa: Allocator) void {
        gpa.free(r.chat);
        if (r.tool_call_id) |x| gpa.free(x);
        gpa.free(r.tool);
    }
};

/// The read-only runs kept, oldest dropped first.
pub const max_read_only_runs = 64;

/// The quiet line for `run`: "list_seats ran · read-only".
/// "list_seats ran 3 times · read-only"; "list_seats failed · read-only".
pub fn readOnlyLine(buf: []u8, run: ReadOnlyRun) []const u8 {
    const verb = if (run.failed) "failed" else "ran";
    return (if (run.count > 1)
        std.fmt.bufPrint(buf, "{s} {s} {d} times · read-only", .{ run.tool, verb, run.count })
    else
        std.fmt.bufPrint(buf, "{s} {s} · read-only", .{ run.tool, verb })) catch "";
}

/// The read-only runs an app opened from tool row `tool_call_id` of `chat`
/// made, in order, copied into `out`.
pub fn readOnlyRunsFor(a: *const App, chat: []const u8, tool_call_id: []const u8, out: []ReadOnlyRun) []ReadOnlyRun {
    var n: usize = 0;
    for (a.mcp_apps.read_only_runs.items) |r| {
        if (n == out.len) break;
        const call = r.tool_call_id orelse continue;
        if (!std.mem.eql(u8, r.chat, chat) or !std.mem.eql(u8, call, tool_call_id)) continue;
        out[n] = r;
        n += 1;
    }
    return out[0..n];
}

/// Notes that `s` ran `tool` without asking because its server marks it
/// read-only: a repeat of the same tool and outcome counts on its line.
fn noteReadOnlyRun(s: *const Session, tool: []const u8, failed: bool) void {
    const gpa = s.app.gpa;
    const list = &s.app.mcp_apps.read_only_runs;
    const chat = s.chat_id orelse s.parent;
    for (list.items) |*r| {
        const same_row = if (r.tool_call_id) |x| (if (s.tool_call_id) |y| std.mem.eql(u8, x, y) else false) else s.tool_call_id == null;
        if (same_row and r.failed == failed and std.mem.eql(u8, r.chat, chat) and std.mem.eql(u8, r.tool, tool)) {
            r.count +|= 1;
            return;
        }
    }
    const chat_d = gpa.dupe(u8, chat) catch return;
    const call_d: ?[]u8 = if (s.tool_call_id) |x| (gpa.dupe(u8, x) catch {
        gpa.free(chat_d);
        return;
    }) else null;
    const tool_d = gpa.dupe(u8, tool) catch {
        gpa.free(chat_d);
        if (call_d) |x| gpa.free(x);
        return;
    };
    var run: ReadOnlyRun = .{ .chat = chat_d, .tool_call_id = call_d, .tool = tool_d, .failed = failed };
    if (list.items.len >= max_read_only_runs) {
        var oldest = list.orderedRemove(0);
        oldest.deinit(gpa);
    }
    list.append(gpa, run) catch run.deinit(gpa);
}

pub const State = struct {
    next_session_id: u64 = 1,
    sessions: std.AutoHashMapUnmanaged(u64, *Session) = .empty,
    pending_fetches: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    pending_tool_calls: std.AutoHashMapUnmanaged(u64, PendingToolCall) = .empty,
    /// By server name (owned keys).
    server_apps: std.StringHashMapUnmanaged(ServerApps) = .empty,
    /// Read-only runs, outliving the app's tab (`ReadOnlyRun`).
    read_only_runs: std.ArrayList(ReadOnlyRun) = .empty,
    teardown_seq: u64 = 1,
    /// Closed apps waiting for their teardown reply (A6), out of `sessions`.
    tearing_down: std.ArrayList(*Session) = .empty,
    /// The app is quitting (`App.deinit`): closed apps don't wait.
    closing: bool = false,
    /// `restoreTabs` ran; tabs may be saved (`saveTabs`).
    tabs_restored: bool = false,
    tabs_armed: bool = false,
    saved_tabs_fp: ?u64 = null,
    locale_read: bool = false,
    locale_buf: [36]u8 = undefined,
    locale_len: usize = 0,
    tz_buf: [64]u8 = undefined,
    tz_len: usize = 0,

    pub fn deinit(s: *State, gpa: Allocator) void {
        // Nothing waits any more: whatever was tearing down goes now.
        for (s.tearing_down.items) |sess| sess.finalDestroy();
        s.tearing_down.deinit(gpa);
        for (s.read_only_runs.items) |*r| r.deinit(gpa);
        s.read_only_runs.deinit(gpa);
        s.sessions.deinit(gpa);
        s.pending_fetches.deinit(gpa);
        var pit = s.pending_tool_calls.valueIterator();
        while (pit.next()) |call| call.deinit(gpa);
        s.pending_tool_calls.deinit(gpa);
        var lit = s.server_apps.iterator();
        while (lit.next()) |e| {
            gpa.free(e.key_ptr.*);
            e.value_ptr.deinit(gpa);
        }
        s.server_apps.deinit(gpa);
        s.* = .{};
    }
};

/// What went wrong, so the panel can say what to do about it. The engine
/// fails every MCP app request as `<code>: <sentence>` (`mcp_app_*`); the
/// sentence names no URL, header or path, so the panel shows it and the app
/// gets the code only. A message without a code (the RPC layer's own, an
/// older engine's) is read by its words.
pub const ErrorKind = enum {
    none,
    engine_down,
    signed_out,
    auth_refused,
    disabled,
    not_configured,
    /// The server runs as a local command (stdio): it is set up, but apps
    /// open only from servers the engine reaches over HTTP.
    local_command,
    shadowed,
    server_changed,
    unknown_session,
    payload_mismatch,
    rejected,
    too_large,
    upstream,
    busy,
    rate_limited,
    arguments_rejected,
    tool_not_allowed,
    timeout,
    navigated,
    other,
};
pub const Remedy = enum { none, retry, reopen, settings, sign_in };

const codes = [_]struct { []const u8, ErrorKind }{
    .{ "mcp_app_busy", .busy },
    .{ "mcp_app_rate_limited", .rate_limited },
    .{ "mcp_app_server_changed", .server_changed },
    .{ "mcp_app_server_shadowed", .shadowed },
    .{ "mcp_app_auth_refused", .auth_refused },
    .{ "mcp_app_signed_out", .signed_out },
    .{ "mcp_app_unknown_session", .unknown_session },
    .{ "mcp_app_arguments_rejected", .arguments_rejected },
    .{ "mcp_app_payload_mismatch", .payload_mismatch },
    .{ "mcp_app_tool_not_allowed", .tool_not_allowed },
    .{ "mcp_app_invalid_request", .other },
    .{ "mcp_app_not_configured", .not_configured },
    .{ "mcp_app_local_command", .local_command },
    .{ "mcp_app_invalid_config", .not_configured },
    .{ "mcp_app_disabled", .disabled },
    .{ "mcp_app_url_refused", .auth_refused },
    .{ "mcp_app_resource_rejected", .rejected },
    .{ "mcp_app_response_too_large", .too_large },
    .{ "mcp_app_upstream_error", .upstream },
};

/// The `mcp_app_*` code a failure starts with, if any.
pub fn errorCode(msg: []const u8) ?[]const u8 {
    const colon = std.mem.indexOf(u8, msg, ": ") orelse return null;
    const code = msg[0..colon];
    if (!std.mem.startsWith(u8, code, "mcp_app_") or code.len > 48) return null;
    for (code) |ch| if (!(std.ascii.isLower(ch) or ch == '_')) return null;
    return code;
}

pub fn classify(msg: []const u8) ErrorKind {
    if (errorCode(msg)) |code| {
        for (codes) |c| if (std.mem.eql(u8, c[0], code)) return c[1];
        return .other;
    }
    var buf: [256]u8 = undefined;
    const low = std.ascii.lowerString(&buf, msg[0..@min(msg.len, buf.len)]);
    const has = struct {
        fn f(h: []const u8, n: []const u8) bool {
            return std.mem.indexOf(u8, h, n) != null;
        }
    }.f;
    if (has(low, "not connected") or has(low, "disconnected") or has(low, "engine stopped")) return .engine_down;
    if (has(low, "timed out") or has(low, "timeout")) return .timeout;
    return .other;
}

/// What happened, in the panel's words; the engine's sentence follows it.
pub fn headline(kind: ErrorKind) []const u8 {
    return switch (kind) {
        .none => "",
        .engine_down => "The engine isn't connected. The app loads again when it's back.",
        .signed_out => "This server signs in with Codegraff, and you're signed out.",
        .auth_refused => "CodeGraff won't connect this server as it's set up.",
        .disabled => "This server is switched off.",
        .not_configured => "This server isn't set up for this project.",
        .local_command => "This server runs as a command on this computer. CodeGraff opens apps only from servers it reaches over HTTP, so here is the tool's result instead.",
        .shadowed => "This project's .mcp.json points the server somewhere else, so the app wasn't loaded.",
        .server_changed => "The server's configuration changed since the app opened. Reopen the app.",
        .unknown_session => "The engine no longer knows this app (it may have restarted).",
        .payload_mismatch => "The tool row doesn't match this app, so it wasn't loaded.",
        .rejected => "The server's app isn't one CodeGraff can show safely.",
        .too_large => "The server sent more than CodeGraff accepts.",
        .upstream => "The server returned an error.",
        .busy => "The app has too many calls running.",
        .rate_limited => "The app is calling its server too often.",
        .arguments_rejected => "The app sent arguments CodeGraff won't pass on.",
        .tool_not_allowed => "The app asked for a tool it may not use.",
        .timeout => "The server didn't answer in time.",
        .navigated => "The app tried to load another page and was stopped. Reload to start it again.",
        .other => "The app couldn't load.",
    };
}

pub fn remedy(kind: ErrorKind) Remedy {
    return switch (kind) {
        .none, .engine_down, .rejected, .too_large, .payload_mismatch, .busy, .rate_limited, .arguments_rejected, .tool_not_allowed, .local_command => .none,
        .disabled, .not_configured, .shadowed, .auth_refused => .settings,
        .signed_out => .sign_in,
        .server_changed => .reopen,
        .unknown_session, .upstream, .timeout, .navigated, .other => .retry,
    };
}

/// The engine's sentence for the panel: after the code, first line, no
/// markup, at most 160 bytes.
pub fn errorDetail(msg: []const u8) []const u8 {
    const body = if (errorCode(msg)) |code| msg[code.len + 2 ..] else msg;
    var end = std.mem.indexOfAny(u8, body, "\r\n<") orelse body.len;
    end = @min(end, 160);
    return std.mem.trim(u8, body[0..end], " :");
}

/// What the app hears of a failed call: the code only, never the sentence.
pub fn appError(msg: []const u8) struct { code: i32, text: []const u8 } {
    const kind = classify(msg);
    const code: i32 = if (kind == .arguments_rejected or kind == .tool_not_allowed) host.rpc_err_invalid_params else host.rpc_err_failed;
    return .{ .code = code, .text = errorCode(msg) orelse "mcp_app_host_error" };
}

/// Whether this platform has the app's web view (`mcp_app_native.zig`):
/// macOS only. Elsewhere the panel says so and shows the tool's result.
pub fn webViewAvailable(os: std.Target.Os.Tag) bool {
    return os == .macos;
}

/// Whether the panel shows the tool's own result text: while the app
/// loads, when it failed, and always where no web view can show the app.
pub fn showsToolResult(web_view: bool, loading: bool, failed: bool) bool {
    return !web_view or loading or failed;
}

/// The panel's words where no web view can show the app.
pub fn unsupportedText(has_result: bool) []const u8 {
    return if (has_result)
        "MCP apps open in CodeGraff on macOS. Here is the tool's result instead."
    else
        "MCP apps open in CodeGraff on macOS.";
}

/// What the app asked for that waits on the person.
pub const Prompt = struct {
    /// `domains`: the origins the resource declares, before the app loads
    /// (B2). `permission`: a camera or microphone request (B3).
    kind: enum { message, link, tool, domains, permission },
    /// The proposed message, the URL, or the tool's name.
    text: []u8,
    rpc_id: ?host.OwnedRpcId = null,
    /// A held `tools/call`'s arguments, stringified (bounded).
    args_json: ?[]u8 = null,
    /// The permission a `permission` prompt asks for, and where its answer
    /// goes (called exactly once).
    permission: ?policy.Permission = null,
    permission_reply: ?PermissionReply = null,
    /// When the panel first drew it (UI seconds): its answers that allow
    /// something wait `policy.prompt_arm_s` from then.
    shown_at: ?f64 = null,

    fn deinit(p: *Prompt, gpa: Allocator) void {
        gpa.free(p.text);
        if (p.rpc_id) |*id| id.deinit(gpa);
        if (p.args_json) |x| gpa.free(x);
    }
};

pub const Answer = enum { accept, always, decline };

/// The app's latest tool call, for the panel's activity line.
pub const Activity = struct {
    /// `read_only`: a tool the server marks read-only ran without asking.
    state: enum { running, failed, blocked, read_only } = .running,
    tool: [64]u8 = undefined,
    tool_len: usize = 0,
    detail: [160]u8 = undefined,
    detail_len: usize = 0,

    pub fn toolName(a: *const Activity) []const u8 {
        return a.tool[0..a.tool_len];
    }
    pub fn detailText(a: *const Activity) []const u8 {
        return a.detail[0..a.detail_len];
    }
    fn set(state: @FieldType(Activity, "state"), tool: []const u8, detail: []const u8) Activity {
        var out: Activity = .{ .state = state };
        out.tool_len = @min(tool.len, out.tool.len);
        @memcpy(out.tool[0..out.tool_len], tool[0..out.tool_len]);
        out.detail_len = @min(detail.len, out.detail.len);
        @memcpy(out.detail[0..out.detail_len], detail[0..out.detail_len]);
        return out;
    }
};

pub const Session = struct {
    id: u64,
    app: *App,
    parent: []u8,
    server_name: []u8,
    resource_uri: []u8,
    tool_name: []u8,
    title: []u8,
    cwd: ?[]u8 = null,
    /// The tool row that opened it, sent with every fetch; null from Settings.
    chat_id: ?[]u8 = null,
    tool_call_id: ?[]u8 = null,
    /// The tool's input and result, from the fetch reply (this device's
    /// journal), never from the synced part.
    tool_input_json: ?[]u8 = null,
    tool_result_json: ?[]u8 = null,
    /// Opened from a tool row, but the reply carried no input or result:
    /// the tool ran on another computer, or its payload was over the limit.
    payload_missing: bool = false,
    /// The row's capped output, shown while the app loads.
    preview_text: ?[]u8 = null,
    /// The engine's app session from the last fetch (`appSessionId`); every
    /// tool call presents it. A reload gets a new one.
    app_session_id: ?[]u8 = null,
    /// `mcp_app_unknown_session` reloads the app once by itself; a second in
    /// a row stops and says so.
    session_refetched: bool = false,
    saved_view: ?saved.View = null,
    allowed_app_tools: [][]u8 = &.{},
    /// Tools the server marks read-only (`readOnlyAppTools`): no prompt.
    read_only_tools: [][]u8 = &.{},
    shell_html: ?[]u8 = null,
    shell_csp: ?[]u8 = null,
    frame_domains: [][]u8 = &.{},
    loading: bool = true,
    loaded_into_native: bool = false,
    initialized: bool = false,
    /// The app frame loaded a second document; the bridge is gone.
    frame_navigated: bool = false,
    display_mode: host.DisplayMode = .inline_mode,
    /// Recorded from `ui/notifications/size-changed`; the side panel keeps
    /// its own height (docs/mcp-apps.md), so nothing reads it for layout.
    preferred_height: ?f32 = null,
    /// What the app last offered as model context: kept here only. The app
    /// is told it isn't supported, and nothing shows it as sent.
    context_note: ?[]u8 = null,
    err: ?[]u8 = null,
    err_kind: ErrorKind = .none,
    prompt: ?Prompt = null,
    /// Tools the person allowed for the rest of this app session.
    grants: std.StringHashMapUnmanaged(void) = .empty,
    in_flight: u8 = 0,
    /// The engine's bucket, mirrored: `call_burst` tokens, refilled at
    /// `call_refill_per_s`; `call_tokens_ms` is when they were counted.
    call_tokens: f64 = call_burst,
    call_tokens_ms: i64 = 0,
    last_message_ms: i64 = 0,
    last_link_ms: i64 = 0,
    /// The last press or key in the app's web view (`on_gesture`).
    gesture_ms: i64 = 0,
    activity: ?Activity = null,
    theme_colors: theme.Colors,
    last_theme_hash: u64 = 0,
    last_account_hash: u64 = 0,
    native: ?*McpAppNative = null,
    deliver_override: ?DeliverHook = null,
    tool_call_override: ?ToolCallHook = null,

    // ── Real apps (docs/test-plans/mcp-apps-real-apps.md).
    /// The engine's key for the server's resolved URL (`serverKey`).
    server_key: ?[]u8 = null,
    /// What the resource declared, canonical (`policy.declaredFromReply`),
    /// and what the person allowed of it (the frame's policy); both live in
    /// `res_arena`.
    declared: policy.Declared = .{},
    approved: policy.Declared = .{},
    res_arena: std.heap.ArenaAllocator,
    /// The app's HTML while its origins question is up: not loaded yet.
    pending_html: ?[]u8 = null,
    /// The panel body's size in CSS pixels, as last noted, and the page
    /// zoom it is measured at.
    container_now: ?policy.Dims = null,
    page_zoom: f64 = 1.0,
    /// Waiting for the app's teardown reply (A6), and whether it came.
    teardown: ?policy.TeardownWait = null,
    teardown_answered: bool = false,
    /// Colour probes of the app's pixels (A2): when the page loaded, when
    /// the last probe started, how many ran, and whether one is in flight.
    loaded_at_ms: i64 = 0,
    last_probe_ms: i64 = 0,
    probes: u8 = 0,
    probe_in_flight: bool = false,
    /// `appCapabilities.availableDisplayModes` from `ui/initialize`.
    app_modes: ?policy.ModeSet = null,
    /// The reply's `prefersBorder`: null when the resource didn't say.
    prefers_border: ?bool = null,
    /// The reply's `toolInfo` (the call's own tool), for `hostContext`.
    tool_info_json: ?[]u8 = null,
    /// The panel body's size, coalesced before the app hears it (A1).
    container: policy.ResizeDebounce = .{},
    /// Something covers the panel body (A4), and the still image shown then.
    covered: bool = false,
    snapshot_png: ?[]u8 = null,
    snapshot_seq: u32 = 0,
    /// `_meta.ui.permissions`, and those the person allowed for this app.
    permissions_declared: policy.PermissionSet = .{},
    permissions_allowed: policy.PermissionSet = .{},
    /// Restored after a restart (A5): fetched on first show, not before.
    restored: bool = false,
    /// What the app's root draws, read once it loaded (A2).
    probe: ?policy.RootProbe = null,

    pub fn create(app: *App, parent: []const u8, spec: LaunchSpec, cwd_opt: ?[]const u8) !*Session {
        const gpa = app.gpa;
        const s = try gpa.create(Session);
        errdefer gpa.destroy(s);

        const sid = app.mcp_apps.next_session_id;
        app.mcp_apps.next_session_id += 1;

        const parent_d = try gpa.dupe(u8, parent);
        errdefer gpa.free(parent_d);
        const server_d = try gpa.dupe(u8, spec.server_name);
        errdefer gpa.free(server_d);
        const uri_d = try gpa.dupe(u8, spec.resource_uri);
        errdefer gpa.free(uri_d);
        const tool_d = try gpa.dupe(u8, spec.tool_name);
        errdefer gpa.free(tool_d);
        const title_src = spec.title orelse (if (spec.tool_name.len > 0) spec.tool_name else spec.server_name);
        // The server's words, kept as the tab, the header and a saved tab
        // show them: control, bidi and zero-width characters written out.
        var title_arena: std.heap.ArenaAllocator = .init(gpa);
        defer title_arena.deinit();
        const title_d = try gpa.dupe(u8, try policy.shownText(title_arena.allocator(), title_src, policy.max_title_len));
        errdefer gpa.free(title_d);
        const cwd_d: ?[]u8 = if (cwd_opt) |c| (if (c.len > 0) try gpa.dupe(u8, c) else null) else null;
        errdefer if (cwd_d) |c| gpa.free(c);
        const from_row = spec.chat_id != null and spec.tool_call_id != null;
        const chat_d: ?[]u8 = if (from_row) try gpa.dupe(u8, spec.chat_id.?) else null;
        errdefer if (chat_d) |c| gpa.free(c);
        const call_d: ?[]u8 = if (from_row) try gpa.dupe(u8, spec.tool_call_id.?) else null;
        errdefer if (call_d) |c| gpa.free(c);
        const preview_d: ?[]u8 = if (spec.preview_text) |t| (if (t.len > 0) try gpa.dupe(u8, t[0..@min(t.len, 1200)]) else null) else null;
        errdefer if (preview_d) |t| gpa.free(t);

        const default_colors = theme.colors(false);
        s.* = .{
            .id = sid,
            .app = app,
            .res_arena = .init(gpa),
            .parent = parent_d,
            .server_name = server_d,
            .resource_uri = uri_d,
            .tool_name = tool_d,
            .title = title_d,
            .cwd = cwd_d,
            .chat_id = chat_d,
            .tool_call_id = call_d,
            .preview_text = preview_d,
            .saved_view = spec.saved_view,
            .theme_colors = default_colors,
            .last_theme_hash = host.colorFingerprint(default_colors),
        };
        s.last_account_hash = host.accountFingerprint(s.account() orelse .{});
        try app.mcp_apps.sessions.put(gpa, sid, s);
        return s;
    }

    /// The app's tab closed (`Browser.destroy`). An initialized app is sent
    /// `ui/resource-teardown` and its web view waits for the reply, at most
    /// `policy.teardown_timeout_ms` (`tickTeardowns`); the tab is already
    /// gone. An app that never sent `initialized` is sent nothing (nothing
    /// goes to a View before that, Q5) and goes at once, as everything does
    /// while the app quits.
    pub fn close(s: *Session) void {
        if (s.teardown != null) return;
        const gpa = s.app.gpa;
        const can_deliver = s.native != null or s.deliver_override != null;
        if (s.app.mcp_apps.closing or !s.initialized or !can_deliver or s.frame_navigated) return s.destroy();
        _ = s.app.mcp_apps.sessions.remove(s.id);
        // A question still up is answered no: a permission's web view
        // hears it, a held call is refused.
        s.clearPrompt();
        const req_id = s.app.mcp_apps.teardown_seq;
        s.app.mcp_apps.teardown_seq += 1;
        const msg = host.buildTeardownRequestFor(gpa, req_id, "closed") catch return s.destroy();
        defer gpa.free(msg);
        s.deliver(msg);
        s.teardown = .{ .id = req_id, .since_ms = s.app.nowMs() };
        s.hide();
        s.app.mcp_apps.tearing_down.append(gpa, s) catch s.finalDestroy();
    }

    /// Gone at once: an initialized app's web view is sent its teardown
    /// without waiting for the answer.
    pub fn destroy(s: *Session) void {
        if (s.teardown != null) return;
        const gpa = s.app.gpa;
        _ = s.app.mcp_apps.sessions.remove(s.id);
        s.clearPrompt();
        if (s.initialized and s.native != null and !s.frame_navigated) {
            const req_id = s.app.mcp_apps.teardown_seq;
            s.app.mcp_apps.teardown_seq += 1;
            if (host.buildTeardownRequestFor(gpa, req_id, "closed")) |msg| {
                defer gpa.free(msg);
                s.deliver(msg);
            } else |_| {}
        }
        s.finalDestroy();
    }

    /// Frees the session and its web view for good.
    pub fn finalDestroy(s: *Session) void {
        const gpa = s.app.gpa;
        _ = s.app.mcp_apps.sessions.remove(s.id);
        if (s.native) |n| n.destroy();
        s.native = null;

        s.clearFetchedResource();
        s.clearPrompt();
        s.res_arena.deinit();
        if (s.snapshot_png) |png| gpa.free(png);
        var git = s.grants.keyIterator();
        while (git.next()) |k| gpa.free(k.*);
        s.grants.deinit(gpa);
        if (s.cwd) |c| gpa.free(c);
        if (s.chat_id) |c| gpa.free(c);
        if (s.tool_call_id) |c| gpa.free(c);
        if (s.preview_text) |t| gpa.free(t);
        if (s.context_note) |cn| gpa.free(cn);
        if (s.err) |e| gpa.free(e);
        gpa.free(s.parent);
        gpa.free(s.server_name);
        gpa.free(s.resource_uri);
        gpa.free(s.tool_name);
        gpa.free(s.title);
        gpa.destroy(s);
    }

    fn freeList(gpa: Allocator, list: *[][]u8) void {
        for (list.*) |t| gpa.free(t);
        if (list.len > 0) gpa.free(list.*);
        list.* = &.{};
    }

    fn clearFetchedResource(s: *Session) void {
        const gpa = s.app.gpa;
        if (s.pending_html) |h| gpa.free(h);
        s.pending_html = null;
        if (s.server_key) |k| gpa.free(k);
        s.server_key = null;
        if (s.tool_info_json) |t| gpa.free(t);
        s.tool_info_json = null;
        s.declared = .{};
        s.approved = .{};
        _ = s.res_arena.reset(.retain_capacity);
        if (s.shell_html) |h| gpa.free(h);
        if (s.shell_csp) |c| gpa.free(c);
        freeList(gpa, &s.allowed_app_tools);
        freeList(gpa, &s.read_only_tools);
        freeList(gpa, &s.frame_domains);
        if (s.tool_input_json) |i| gpa.free(i);
        if (s.tool_result_json) |r| gpa.free(r);
        if (s.app_session_id) |id| gpa.free(id);
        s.tool_input_json = null;
        s.tool_result_json = null;
        s.app_session_id = null;
        s.shell_html = null;
        s.shell_csp = null;
        s.loaded_into_native = false;
    }

    fn clearPrompt(s: *Session) void {
        var p = s.prompt orelse return;
        s.prompt = null;
        // A permission's web view always hears an answer.
        if (p.permission_reply) |r| r.func(r.ctx, false);
        p.deinit(s.app.gpa);
    }

    /// The account this app may see: only for a server the person shared
    /// it with in Settings → MCP servers, else none.
    pub fn account(s: *const Session) ?host.HostAccount {
        if (!accountShared(s.app, s.server_name)) return null;
        return resolveHostAccount(s.app, s.parent);
    }

    /// The browser tab holding this session, if any.
    fn tabIndex(s: *const Session) ?usize {
        for (s.app.panels.tabs.items, 0..) |tab, i| {
            const b = tab.browser orelse continue;
            if (b.mcp_app == s) return i;
        }
        return null;
    }

    /// On screen: its tab is the open side panel's active one, in the chat
    /// the window shows, with Settings closed.
    pub fn visible(s: *const Session) bool {
        const a = s.app;
        if (a.view.settings_open or !a.panels.host_open) return false;
        const sel = a.selected orelse return false;
        if (!std.mem.eql(u8, sel, s.parent)) return false;
        const i = s.tabIndex() orelse return false;
        return i == a.panels.active;
    }

    /// A press or key in the app's web view within `gesture_window_ms`.
    pub fn recentGesture(s: *const Session) bool {
        return s.gesture_ms != 0 and s.app.nowMs() - s.gesture_ms <= gesture_window_ms;
    }

    pub fn noteGesture(s: *Session) void {
        s.gesture_ms = s.app.nowMs();
    }

    /// The web view is mounted only once the app's HTML is in it, so no
    /// empty view ever covers the loading text or an error.
    pub fn readyToShow(s: *const Session) bool {
        return s.native != null and s.loaded_into_native and !s.frame_navigated;
    }

    pub fn ensureNative(s: *Session) void {
        if (comptime builtin.os.tag != .macos) return;
        if (s.native != null or s.app.window == null) return;
        s.native = McpAppNative.create(s.app.gpa, .{
            .ctx = s,
            .on_message = onNativeMessage,
            .on_state = onNativeState,
            .on_gesture = onNativeGesture,
            .on_permission = onNativePermission,
        }) catch {
            s.setError(.other, "Couldn't start the app's web view.");
            return;
        };
        s.native.?.setDark(s.theme_colors.dark);
        if (s.page_zoom != 1.0) s.native.?.setZoom(s.page_zoom);
        s.loadShellIfReady();
    }

    pub fn mount(s: *Session, parent_view: anytype, rect: nanoui.ui.Rect) void {
        if (comptime builtin.os.tag != .macos) return;
        const n = s.native orelse return;
        n.mount(parent_view, rect);
    }

    pub fn hide(s: *Session) void {
        if (comptime builtin.os.tag != .macos) return;
        if (s.native) |n| n.show(false);
    }

    pub fn setZoom(s: *Session, factor: f64) void {
        s.page_zoom = factor;
        if (comptime builtin.os.tag != .macos) return;
        if (s.native) |n| n.setZoom(factor);
    }

    pub fn reload(s: *Session) void {
        const gpa = s.app.gpa;
        if (s.initialized and !s.frame_navigated) {
            const req_id = s.app.mcp_apps.teardown_seq;
            s.app.mcp_apps.teardown_seq += 1;
            if (host.buildTeardownRequestFor(gpa, req_id, "reload")) |msg| {
                defer gpa.free(msg);
                s.deliver(msg);
            } else |_| {}
        }
        s.initialized = false;
        s.loaded_into_native = false;
        s.frame_navigated = false;
        s.activity = null;
        s.app_modes = null;
        s.probe = null;
        s.probes = 0;
        if (s.context_note) |cn| gpa.free(cn);
        s.context_note = null;
        s.declinePrompt();
        s.fetchResource();
    }

    /// The modes this app may be in (`hostContext.availableDisplayModes`):
    /// the host's and the app's own; none declared is inline only (Q3).
    pub fn offeredModes(s: *const Session) policy.ModeSet {
        return policy.offeredModes(s.app_modes);
    }

    /// The display mode follows the side panel's own zoom (the strip's
    /// `expanded`), the one control for it; the app hears when it changes.
    /// An app that doesn't list fullscreen is never told it is (A3-3).
    pub fn syncDisplay(s: *Session) void {
        const mode: host.DisplayMode = if (s.visible() and isHostZoomed(s.app) and s.offeredModes().fullscreen) .fullscreen else .inline_mode;
        if (mode == s.display_mode) return;
        s.display_mode = mode;
        if (s.initialized) s.pushHostContext();
    }

    pub fn syncTheme(s: *Session, k: theme.Colors) void {
        // The web view's own appearance, before the app's first paint and on
        // every switch: what `prefers-color-scheme` answers inside it.
        if (s.native) |n| n.setDark(k.dark);
        const fp = host.colorFingerprint(k);
        const acct_fp = host.accountFingerprint(s.account() orelse .{});
        s.theme_colors = k;
        if (fp == s.last_theme_hash and acct_fp == s.last_account_hash) return;
        s.last_theme_hash = fp;
        s.last_account_hash = acct_fp;
        if (s.initialized) s.pushHostContext();
    }

    fn pushHostContext(s: *Session) void {
        const msg = host.buildHostContextChangedWith(s.app.gpa, s.theme_colors, s.display_mode, s.account(), s.contextExtra(false)) catch return;
        defer s.app.gpa.free(msg);
        s.deliver(msg);
        // A new theme may restyle the app: look at its colours again.
        s.probes = @min(s.probes, max_probes - 1);
    }

    /// What `hostContext` carries beyond the theme (A1, A3, A7), and at
    /// `ui/initialize` the sandbox (B2, B3).
    fn contextExtra(s: *Session, with_sandbox: bool) host.ContextExtra {
        const loc = hostLocale(s.app);
        return .{
            .fullscreen_offered = s.offeredModes().fullscreen,
            .container = if (s.container_now) |d| .{ .width = d.width, .height = d.height } else null,
            .locale = loc.locale,
            .time_zone = loc.time_zone,
            .tool_json = s.tool_info_json,
            .sandbox = if (with_sandbox) .{
                .csp = s.approved.asCsp(),
                .camera = s.permissions_allowed.camera,
                .microphone = s.permissions_allowed.microphone,
            } else null,
        };
    }

    pub fn deliver(s: *Session, json_msg: []const u8) void {
        if (s.frame_navigated) return;
        if (s.deliver_override) |hook| {
            hook.func(hook.ctx, json_msg);
            return;
        }
        if (comptime builtin.os.tag == .macos) {
            if (s.native) |n| n.deliver(json_msg);
        }
    }

    pub fn setError(s: *Session, kind: ErrorKind, msg: []const u8) void {
        const gpa = s.app.gpa;
        if (s.err) |old| gpa.free(old);
        s.err = gpa.dupe(u8, errorDetail(msg)) catch null;
        s.err_kind = kind;
    }

    fn setEngineError(s: *Session, msg: []const u8) void {
        s.setError(classify(msg), msg);
    }

    fn clearError(s: *Session) void {
        if (s.err) |old| s.app.gpa.free(old);
        s.err = null;
        s.err_kind = .none;
    }

    fn inList(list: []const []u8, name: []const u8) bool {
        for (list) |item| if (std.mem.eql(u8, item, name)) return true;
        return false;
    }

    fn isToolAllowed(s: *const Session, tool_name: []const u8) bool {
        return inList(s.allowed_app_tools, tool_name);
    }

    /// Runs without asking: marked read-only by the server, or allowed for
    /// this app session.
    pub fn toolCleared(s: *const Session, tool_name: []const u8) bool {
        return inList(s.read_only_tools, tool_name) or s.grants.contains(tool_name);
    }

    fn loadShellIfReady(s: *Session) void {
        if (comptime builtin.os.tag != .macos) return;
        const n = s.native orelse return;
        const html = s.shell_html orelse return;
        if (s.loaded_into_native) return;
        s.loaded_at_ms = s.app.nowMs();
        s.probes = 0;
        const csp_str = s.shell_csp orelse host.buildShellCsp();
        var frame_refs: std.ArrayList([]const u8) = .empty;
        defer frame_refs.deinit(s.app.gpa);
        for (s.frame_domains) |d| frame_refs.append(s.app.gpa, d) catch return;
        n.loadShell(s.id, html, csp_str, frame_refs.items) catch {
            s.setError(.other, "Couldn't load the app's page.");
            return;
        };
        s.loaded_into_native = true;
    }

    pub fn fetchResource(s: *Session) void {
        s.clearError();
        if (!s.app.engine.up()) {
            s.loading = false;
            s.setError(.engine_down, "Engine not connected");
            s.app.redraw();
            return;
        }
        s.loading = true;
        const r = requests.mcpAppFetchResource(s.server_name, s.resource_uri, s.cwd, s.chat_id, s.tool_call_id);
        const req_id = s.app.engine.call(r.method, r.params, .of(App, s.app, onFetchReply)) orelse {
            s.loading = false;
            s.setError(.engine_down, "Engine not connected");
            s.app.redraw();
            return;
        };
        s.app.mcp_apps.pending_fetches.put(s.app.gpa, req_id, s.id) catch {};
        s.app.redraw();
    }

    fn deliverInitialPayloads(s: *Session) void {
        const gpa = s.app.gpa;
        if (s.tool_input_json) |raw_in| {
            if (host.buildToolInputNotification(gpa, raw_in)) |msg| {
                defer gpa.free(msg);
                s.deliver(msg);
            } else |_| {}
        }
        if (s.tool_result_json) |raw_res| {
            if (host.buildToolResultNotification(gpa, raw_res)) |msg| {
                defer gpa.free(msg);
                s.deliver(msg);
            } else |_| {}
        }
    }

    /// Takes one call from the bucket, false when it's empty.
    fn rateLimited(s: *Session) bool {
        const now = s.app.nowMs();
        if (s.call_tokens_ms != 0) {
            const elapsed: f64 = @floatFromInt(@max(0, now - s.call_tokens_ms));
            s.call_tokens = @min(call_burst, s.call_tokens + elapsed / 1000.0 * call_refill_per_s);
        }
        s.call_tokens_ms = now;
        if (s.call_tokens < 1) return true;
        s.call_tokens -= 1;
        return false;
    }

    pub fn handleBridgeMessage(s: *Session, raw: []const u8) void {
        const gpa = s.app.gpa;
        // A closed app: only the answer to its own teardown counts (the
        // shell passes on a response only to an id the host sent, B5-16).
        if (s.teardown) |w| {
            if (host.parseBridgeResponseId(gpa, raw)) |id| if (id == w.id) {
                s.teardown_answered = true;
            };
            return;
        }
        var parsed = host.parseBridgeMessage(gpa, raw) catch return;
        defer parsed.deinit();
        const msg = parsed.msg;

        // The shell's own word that the app frame loaded another document.
        // Apps can't send it: the shell bridges listed methods only.
        if (std.mem.eql(u8, msg.method, "host/frame-navigated")) {
            s.frame_navigated = true;
            s.initialized = false;
            s.declinePrompt();
            s.setError(.navigated, "The app navigated away from its page.");
            s.hide();
            s.app.redraw();
            return;
        }
        if (s.frame_navigated) return;

        // Something drew by now: look at what the app paints (A2).
        s.requestProbe();

        if (std.mem.eql(u8, msg.method, "ui/initialize")) {
            const id = msg.id orelse return;
            // What it can be shown in, from its own word (A3-1).
            s.app_modes = policy.appModes(msg.params);
            if (!s.offeredModes().fullscreen and s.display_mode == .fullscreen) s.display_mode = .inline_mode;
            const reply = host.buildInitializeResultWith(gpa, id, s.theme_colors, s.display_mode, s.account(), s.contextExtra(true)) catch return;
            defer gpa.free(reply);
            s.deliver(reply);
            // It has been told its container's size.
            s.container.pending = null;
            s.container.sent = s.container_now;
            return;
        }

        if (std.mem.eql(u8, msg.method, "ui/notifications/initialized")) {
            s.initialized = true;
            s.deliverInitialPayloads();
            return;
        }

        if (std.mem.eql(u8, msg.method, "tools/call")) return s.toolCall(msg);

        if (std.mem.eql(u8, msg.method, "ui/update-model-context")) {
            s.updateModelContext(msg.params);
            if (msg.id) |id| s.replyError(id, host.rpc_err_method_not_found, "Model context isn't supported by this host; nothing was sent to the model.");
            return;
        }

        if (std.mem.eql(u8, msg.method, "ui/open-link")) {
            const id = msg.id;
            const url: ?[]const u8 = if (msg.params) |p| switch (p) {
                .object => |po| if (po.get("url")) |uv| (if (uv == .string) uv.string else null) else null,
                else => null,
            } else null;
            if (url == null or !host.validateOpenLinkUrl(url.?)) {
                if (id) |i| s.replyError(i, host.rpc_err_invalid_params, "Disallowed URL scheme or non-loopback HTTP link");
                return;
            }
            if (!s.visible() or !s.recentGesture()) {
                if (id) |i| s.replyError(i, host.rpc_err_not_allowed, "Links open only after a click in the app while it's on screen.");
                return;
            }
            const now = s.app.nowMs();
            if (s.prompt != null or (s.last_link_ms != 0 and now - s.last_link_ms < link_interval_ms)) {
                if (id) |i| s.replyError(i, host.rpc_err_busy, "Another request is waiting for the person.");
                return;
            }
            s.last_link_ms = now;
            s.ask(.link, url.?, id, null);
            return;
        }

        if (std.mem.eql(u8, msg.method, "ui/request-display-mode")) {
            const mode_str: ?[]const u8 = if (msg.params) |p| switch (p) {
                .object => |po| if (po.get("mode")) |mv| (if (mv == .string) mv.string else null) else null,
                else => null,
            } else null;
            if (mode_str == null) {
                if (msg.id) |id| s.replyError(id, host.rpc_err_invalid_params, "Unsupported displayMode");
                return;
            }
            const parsed_mode = host.DisplayMode.parse(mode_str.?);
            const offered = if (parsed_mode) |m| (m == .inline_mode or s.offeredModes().fullscreen) else false;
            const mode = if (offered) parsed_mode.? else {
                // A mode this host doesn't offer ("pip"), or one the app
                // didn't list (A3-3): nothing changes, and the app hears the
                // mode it is in (SEP-1865: the host returns the resulting
                // mode, the current one when the requested mode isn't
                // available).
                if (msg.id) |id| {
                    const reply = host.buildRpcResultValue(gpa, id, .{ .mode = s.display_mode.asWireString() }) catch return;
                    defer gpa.free(reply);
                    s.deliver(reply);
                }
                return;
            };
            if (!s.visible() or !s.recentGesture()) {
                if (msg.id) |id| s.replyError(id, host.rpc_err_not_allowed, "The display mode changes only after a click in the app while it's on screen.");
                return;
            }
            if (mode != s.display_mode) zoomHost(s.app, mode == .fullscreen);
            s.display_mode = mode;
            s.app.redraw();
            if (msg.id) |id| {
                const reply = host.buildRpcResultValue(gpa, id, .{ .mode = s.display_mode.asWireString() }) catch return;
                defer gpa.free(reply);
                s.deliver(reply);
            }
            return;
        }

        if (std.mem.eql(u8, msg.method, "ui/notifications/size-changed")) {
            if (msg.params) |p| if (p == .object) {
                if (p.object.get("height")) |hv| {
                    const h: ?f32 = switch (hv) {
                        .integer => |n| if (n >= 0) @as(f32, @floatFromInt(n)) else null,
                        .float => |f| if (std.math.isFinite(f) and f >= 0) @as(f32, @floatCast(f)) else null,
                        else => null,
                    };
                    if (h) |valid_h| s.preferred_height = @min(valid_h, 16384.0);
                }
            };
            return;
        }

        if (std.mem.eql(u8, msg.method, "ui/message")) {
            const id = msg.id;
            var text_buf: std.ArrayList(u8) = .empty;
            defer text_buf.deinit(gpa);
            collectText(gpa, &text_buf, msg.params, "\n", max_text);
            if (text_buf.items.len == 0) {
                if (id) |i| s.replyError(i, host.rpc_err_invalid_params, "Empty message");
                return;
            }
            if (!s.visible()) {
                if (id) |i| s.replyError(i, host.rpc_err_not_allowed, "Messages are accepted only from the app on screen in the selected chat.");
                return;
            }
            const now = s.app.nowMs();
            if (s.prompt != null or (s.last_message_ms != 0 and now - s.last_message_ms < message_interval_ms)) {
                if (id) |i| s.replyError(i, host.rpc_err_busy, "Another request is waiting for the person.");
                return;
            }
            s.last_message_ms = now;
            s.ask(.message, text_buf.items, id, null);
            return;
        }

        if (msg.id) |id| s.replyError(id, host.rpc_err_method_not_found, "Method not found");
    }

    fn toolCall(s: *Session, msg: host.BridgeMessage) void {
        const gpa = s.app.gpa;
        const id = msg.id orelse return;
        const params_obj = if (msg.params) |p| (if (p == .object) p.object else null) else null;
        const name = if (params_obj) |po| switch (po.get("name") orelse json.Value.null) {
            .string => |st| if (st.len > 0 and st.len <= 128) st else null,
            else => null,
        } else null;
        if (name == null) return s.replyError(id, host.rpc_err_invalid_params, "Missing tool name");
        if (!s.isToolAllowed(name.?)) {
            s.activity = Activity.set(.blocked, name.?, "isn't available to apps");
            s.app.redraw();
            return s.replyError(id, host.rpc_err_invalid_params, "Tool is not permitted for MCP App calls");
        }
        const args_val: ?json.Value = if (params_obj) |po| po.get("arguments") else null;
        if (args_val) |av| if (!host.jsonBounded(av, host.max_json_depth, host.max_json_nodes)) {
            return s.replyError(id, host.rpc_err_invalid_params, "Arguments are nested too deeply or are too large");
        };
        if (s.in_flight >= max_in_flight) return s.replyError(id, host.rpc_err_busy, "Too many tool calls are running; try again when one finishes.");
        if (!s.toolCleared(name.?)) {
            if (s.prompt != null) return s.replyError(id, host.rpc_err_busy, "Another request is waiting for the person.");
            const args_json: ?[]u8 = if (args_val) |av| (json.Stringify.valueAlloc(gpa, av, .{}) catch return s.replyError(id, host.rpc_err_internal, "Out of memory")) else null;
            s.ask(.tool, name.?, id, args_json);
            return;
        }
        if (s.rateLimited()) return s.replyError(id, host.rpc_err_busy, "Too many tool calls; slow down.");
        // Read-only only by the engine's word (`readOnlyAppTools`), never
        // the page's: a tool the person allowed isn't read-only.
        s.dispatchTool(id, name.?, args_val, inList(s.read_only_tools, name.?));
    }

    fn dispatchTool(s: *Session, id: host.RpcId, name: []const u8, args_val: ?json.Value, read_only: bool) void {
        const gpa = s.app.gpa;
        if (s.tool_call_override) |hook| {
            hook.func(hook.ctx, s, id, name, args_val);
            return;
        }
        if (!s.app.engine.up()) return s.replyError(id, host.rpc_err_failed, "The host couldn't complete the call.");
        var owned_rpc_id = host.OwnedRpcId.dupe(gpa, id) catch return;
        const tool_d = gpa.dupe(u8, name) catch {
            owned_rpc_id.deinit(gpa);
            return s.replyError(id, host.rpc_err_internal, "Out of memory");
        };
        const r = requests.mcpAppCallTool(s.server_name, name, s.app_session_id orelse "", args_val);
        const req_id = s.app.engine.call(r.method, r.params, .of(App, s.app, onToolCallReply)) orelse {
            owned_rpc_id.deinit(gpa);
            gpa.free(tool_d);
            return s.replyError(id, host.rpc_err_failed, "The host couldn't complete the call.");
        };
        s.app.mcp_apps.pending_tool_calls.put(gpa, req_id, .{ .session_id = s.id, .rpc_id = owned_rpc_id, .tool = tool_d, .read_only = read_only }) catch {
            owned_rpc_id.deinit(gpa);
            gpa.free(tool_d);
            return s.replyError(id, host.rpc_err_internal, "Out of memory");
        };
        s.in_flight += 1;
        s.activity = Activity.set(.running, name, "");
        s.app.redraw();
    }

    /// Holds a request for the person (one at a time; the caller checked).
    fn ask(s: *Session, kind: @FieldType(Prompt, "kind"), text: []const u8, id: ?host.RpcId, args_json: ?[]u8) void {
        const gpa = s.app.gpa;
        const text_d = gpa.dupe(u8, text[0..@min(text.len, max_text)]) catch {
            if (args_json) |x| gpa.free(x);
            if (id) |i| s.replyError(i, host.rpc_err_internal, "Out of memory");
            return;
        };
        const owned_id: ?host.OwnedRpcId = if (id) |i| (host.OwnedRpcId.dupe(gpa, i) catch {
            gpa.free(text_d);
            if (args_json) |x| gpa.free(x);
            return;
        }) else null;
        s.prompt = .{ .kind = kind, .text = text_d, .rpc_id = owned_id, .args_json = args_json };
        s.app.redraw();
    }

    fn declinePrompt(s: *Session) void {
        const p = s.prompt orelse return;
        // The origins question belongs to the load it came with: a reload
        // or navigation drops it without loading anything (Q4).
        if (p.kind == .domains) return s.clearPrompt();
        s.answer(.decline);
    }

    /// The person's answer to `s.prompt`.
    pub fn answer(s: *Session, choice: Answer) void {
        const gpa = s.app.gpa;
        var p = s.prompt orelse return;
        s.prompt = null;
        defer p.deinit(gpa);
        const id: ?host.RpcId = if (p.rpc_id) |*r| r.asRef() else null;
        // Called exactly once, whatever the answer.
        const perm_reply = p.permission_reply;
        p.permission_reply = null;
        if (choice == .decline) {
            if (p.kind == .tool) s.activity = Activity.set(.blocked, p.text, "was declined");
            if (id) |i| s.replyError(i, host.rpc_err_declined, "The person declined.");
            if (perm_reply) |r| r.func(r.ctx, false);
            // Deny: the app loads with its inline content only (B2-3).
            if (p.kind == .domains) s.loadApproved(.deny);
            s.app.redraw();
            return;
        }
        switch (p.kind) {
            .message => {
                if (!s.visible()) {
                    if (id) |i| s.replyError(i, host.rpc_err_not_allowed, "The chat changed before the message was inserted.");
                    return;
                }
                insertIntoDraft(s.app, p.text);
                var buf: [160]u8 = undefined;
                s.app.setNotice(std.fmt.bufPrint(&buf, "Inserted a message from {s}.", .{s.server_name[0..@min(s.server_name.len, 120)]}) catch "Inserted a message from an app.");
                if (id) |i| s.replyEmptyOk(i);
            },
            .link => {
                _ = @import("app_browser.zig").open_external_url(p.text);
                if (id) |i| s.replyEmptyOk(i);
            },
            .tool => {
                if (choice == .always) {
                    if (gpa.dupe(u8, p.text)) |k| {
                        s.grants.put(gpa, k, {}) catch gpa.free(k);
                    } else |_| {}
                }
                const i = id orelse return;
                if (s.in_flight >= max_in_flight) return s.replyError(i, host.rpc_err_busy, "Too many tool calls are running; try again when one finishes.");
                if (s.rateLimited()) return s.replyError(i, host.rpc_err_busy, "Too many tool calls; slow down.");
                var arena: std.heap.ArenaAllocator = .init(gpa);
                defer arena.deinit();
                const args: ?json.Value = if (p.args_json) |raw| (json.parseFromSliceLeaky(json.Value, arena.allocator(), raw, .{}) catch null) else null;
                s.dispatchTool(i, p.text, args, false);
            },
            .domains => {
                if (choice == .always) s.rememberDomains();
                s.loadApproved(if (choice == .always) .always else .allow_once);
            },
            .permission => {
                const perm = p.permission orelse {
                    if (perm_reply) |r| r.func(r.ctx, false);
                    return;
                };
                // Answered while the app is no longer on screen: refused.
                const ok = s.visible() and policy.permissionDecision(perm, s.permissions_declared, .{ .camera = true, .microphone = true }, true) != .refuse;
                if (ok and choice == .always) setPermission(&s.permissions_allowed, perm);
                if (perm_reply) |r| r.func(r.ctx, ok);
            },
        }
        s.app.redraw();
    }

    /// The consent key for this load's declaration, if one can be kept.
    fn domainKey(s: *const Session, buf: []u8) ?[]const u8 {
        return policy.consentKey(buf, s.server_name, s.server_key, s.resource_uri, s.declared);
    }

    fn domainsRemembered(s: *const Session) bool {
        var buf: [policy.consent_key_len]u8 = undefined;
        const key = s.domainKey(&buf) orelse return false;
        return policy.consentListHas(s.app.settings.text(policy.domain_consent_settings_key) orelse "", key);
    }

    /// Whether the origins question may offer "Always for this app": only
    /// when the engine gave a `serverKey` to keep it under (B2-7).
    pub fn canRememberDomains(s: *const Session) bool {
        var buf: [policy.consent_key_len]u8 = undefined;
        return s.domainKey(&buf) != null;
    }

    /// "Always for this app": kept in `a.settings`, newest last, at most
    /// `policy.max_consents`.
    fn rememberDomains(s: *Session) void {
        var buf: [policy.consent_key_len]u8 = undefined;
        const key = s.domainKey(&buf) orelse return;
        const a = s.app;
        const old = a.settings.text(policy.domain_consent_settings_key) orelse "";
        if (policy.consentListHas(old, key)) return;
        var lines: std.ArrayList([]const u8) = .empty;
        defer lines.deinit(a.gpa);
        var it = std.mem.splitScalar(u8, old, '\n');
        while (it.next()) |line| if (line.len == policy.consent_key_len) lines.append(a.gpa, line) catch return;
        const drop = (lines.items.len + 1) -| policy.max_consents;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a.gpa);
        for (lines.items[drop..]) |line| {
            out.appendSlice(a.gpa, line) catch return;
            out.append(a.gpa, '\n') catch return;
        }
        out.appendSlice(a.gpa, key) catch return;
        a.settings.setText(policy.domain_consent_settings_key, out.items);
    }

    /// Builds the app's shell with what the person allowed of its declared
    /// origins, and loads it (B2).
    fn loadApproved(s: *Session, decision: policy.DomainDecision) void {
        const html = s.pending_html orelse return;
        s.pending_html = null;
        defer s.app.gpa.free(html);
        s.buildShell(html, policy.approvedFor(decision, s.declared)) catch {
            s.setError(.other, "Couldn't build the app's page.");
        };
        s.app.redraw();
    }

    /// The shell around `html`: its frame's policy names exactly `approved`,
    /// its `allow` the declared camera and microphone (B3-3), its sandbox
    /// `allow-scripts` whatever was allowed (B5-16).
    fn buildShell(s: *Session, html: []const u8, approved: policy.Declared) !void {
        const gpa = s.app.gpa;
        var allow_buf: [64]u8 = undefined;
        const allow = policy.allowAttribute(&allow_buf, s.permissions_declared);
        const csp = approved.asCsp();
        const shell = try host.buildHostShellHtmlOpts(gpa, html, csp, .{ .allow = allow });
        errdefer gpa.free(shell);
        const shell_csp = try host.buildShellHeaderCsp(gpa, csp);
        errdefer gpa.free(shell_csp);
        var frames: std.ArrayList([]u8) = .empty;
        errdefer {
            for (frames.items) |d| gpa.free(d);
            frames.deinit(gpa);
        }
        for (approved.frame) |d| try frames.append(gpa, try gpa.dupe(u8, d));
        const owned_frames = try frames.toOwnedSlice(gpa);
        if (s.shell_html) |h| gpa.free(h);
        if (s.shell_csp) |c| gpa.free(c);
        freeList(gpa, &s.frame_domains);
        s.shell_html = shell;
        s.shell_csp = shell_csp;
        s.frame_domains = owned_frames;
        s.approved = approved;
        s.loaded_into_native = false;
        s.loadShellIfReady();
    }

    fn updateModelContext(s: *Session, params: ?json.Value) void {
        const gpa = s.app.gpa;
        var summary: std.ArrayList(u8) = .empty;
        defer summary.deinit(gpa);
        collectText(gpa, &summary, params, " ", 512);
        if (summary.items.len == 0) return;
        const duped = gpa.dupe(u8, summary.items[0..@min(summary.items.len, 512)]) catch return;
        if (s.context_note) |old| gpa.free(old);
        s.context_note = duped;
    }

    fn replyEmptyOk(s: *Session, id: host.RpcId) void {
        const gpa = s.app.gpa;
        const EmptyObj = struct {};
        const msg = host.buildRpcResultValue(gpa, id, EmptyObj{}) catch return;
        defer gpa.free(msg);
        s.deliver(msg);
    }

    fn replyError(s: *Session, id: host.RpcId, code: i32, text: []const u8) void {
        const gpa = s.app.gpa;
        const msg = host.buildRpcError(gpa, id, code, text) catch return;
        defer gpa.free(msg);
        s.deliver(msg);
    }

    /// The surface painted behind the app's frame for readability (A2),
    /// null for none: chosen by contrast from what the app's pixels show
    /// (`probe`), never by editing its document.
    pub fn backdrop(s: *const Session) ?nanoui.ui.Color {
        return policy.backdropFor(s.probe, s.theme_colors);
    }

    /// The panel body is `w` × `h` points (A1); the app hears it once it
    /// holds still (`tickContainer`).
    pub fn noteContainer(s: *Session, w: f32, h: f32, now_ms: i64) void {
        const d = policy.containerDimensions(w, h, s.page_zoom);
        if (s.container_now) |cur| if (std.meta.eql(cur, d)) return;
        s.container_now = d;
        if (s.initialized) s.container.note(d, now_ms);
    }

    /// Tells the app its container's new size once a resize settled (A1),
    /// never before `initialized` (A1-4) and never the same size twice.
    pub fn tickContainer(s: *Session, now_ms: i64) void {
        if (!s.initialized or s.frame_navigated) return;
        if (s.container.due(now_ms) != null) s.pushHostContext();
    }

    /// Something covers the panel body, or stopped covering it (A4). The
    /// web view is hidden while covered, so no input reaches the app, and
    /// a still image of it is taken to show instead; uncovered, the same
    /// live document shows again.
    pub fn setCovered(s: *Session, covered: bool) void {
        if (covered == s.covered) return;
        s.covered = covered;
        if (s.snapshot_png) |png| s.app.gpa.free(png);
        s.snapshot_png = null;
        if (comptime builtin.os.tag != .macos) return;
        const n = s.native orelse return;
        if (covered) {
            // Asked before it hides: the image is of what was showing.
            n.captureSnapshot(s, onSnapshot);
            n.show(false);
        } else if (s.teardown == null) n.show(true);
        s.app.redraw();
    }

    fn onSnapshot(ctx: *anyopaque, png: []const u8) void {
        const s: *Session = @ptrCast(@alignCast(ctx));
        if (!s.covered) return;
        if (s.snapshot_png) |old| s.app.gpa.free(old);
        s.snapshot_png = s.app.gpa.dupe(u8, png) catch null;
        s.snapshot_seq +%= 1;
        s.app.redraw();
    }

    /// The app's frame asks for a permission (B3); `reply` hears the answer
    /// exactly once, now or once the person answers. Refused unless
    /// declared, gateable and on screen; granted without a question only
    /// for what the person allowed for this app; otherwise asked, one
    /// question at a time.
    pub fn requestPermission(s: *Session, p: policy.Permission, reply: PermissionReply) void {
        if (s.teardown != null or s.frame_navigated) return reply.func(reply.ctx, false);
        switch (policy.permissionDecision(p, s.permissions_declared, s.permissions_allowed, s.visible())) {
            .refuse => reply.func(reply.ctx, false),
            .grant => reply.func(reply.ctx, true),
            .ask => {
                if (s.prompt != null) return reply.func(reply.ctx, false);
                s.ask(.permission, policy.permissionText(p).name, null, null);
                if (s.prompt) |*pr| {
                    pr.permission = p;
                    pr.permission_reply = reply;
                } else reply.func(reply.ctx, false);
            },
        }
    }

    // ── A2: looking at what the app paints ──────────────────────────────

    const max_probes: u8 = 12;
    const probe_gap_ms: i64 = 250;
    /// Looks again this long after the page loaded, for apps that style
    /// themselves late.
    const probe_after_ms = [_]i64{ 400, 1500 };

    /// Starts a probe of the app's pixels unless one ran just now.
    pub fn requestProbe(s: *Session) void {
        if (comptime builtin.os.tag != .macos) return;
        const n = s.native orelse return;
        if (!s.canProbe()) return;
        const now = s.app.nowMs();
        if (s.last_probe_ms != 0 and now - s.last_probe_ms < probe_gap_ms) return;
        s.last_probe_ms = now;
        s.probes += 1;
        s.probe_in_flight = true;
        n.probeColors(s, onProbe);
    }

    fn onProbe(ctx: *anyopaque, result: ?policy.RootProbe) void {
        const s: *Session = @ptrCast(@alignCast(ctx));
        s.probe_in_flight = false;
        if (result) |r| s.probe = r;
        // A frame either way: it draws a changed surface, and its `tick`
        // schedules the next look (none is scheduled while one is in flight).
        s.app.redraw();
    }

    pub fn tickProbe(s: *Session, now_ms: i64) void {
        const at = s.nextProbeAt() orelse return;
        if (now_ms >= at) s.requestProbe();
    }

    /// Whether a look could start now: its web view on screen, uncovered,
    /// none in flight, looks left, not closing.
    fn canProbe(s: *const Session) bool {
        if (comptime builtin.os.tag != .macos) return false;
        const n = s.native orelse return false;
        return n.visible and !s.covered and !s.probe_in_flight and s.probes < max_probes and s.teardown == null;
    }

    /// When the next scheduled look is due. None while one can't start
    /// (hidden, covered, in flight): showing the app again draws a frame,
    /// whose `tick` asks again, so a hidden app never keeps the loop busy.
    pub fn nextProbeAt(s: *const Session) ?i64 {
        if (s.native == null or !s.loaded_into_native or s.loaded_at_ms == 0 or !s.canProbe()) return null;
        for (probe_after_ms) |after| {
            const at = s.loaded_at_ms + after;
            if (s.last_probe_ms < at) return @max(at, s.last_probe_ms + probe_gap_ms);
        }
        return null;
    }

    /// Applies an `McpAppFetchResource` reply (`onFetchReply`). The reply's
    /// declared origins are checked again here whatever the engine did
    /// (B1-6); if any remain and no "Always" covers exactly them, nothing
    /// loads until the person answers (B2-1, Q4).
    pub fn applyResourceResponse(s: *Session, v: json.Value) !void {
        if (v != .object) return error.InvalidResponse;
        const gpa = s.app.gpa;
        const o = v.object;
        const html = switch (o.get("html") orelse return error.InvalidResponse) {
            .string => |st| if (st.len > 0 and st.len <= host.max_html_bytes) st else return error.InvalidResponse,
            else => return error.InvalidResponse,
        };
        const html_d = try gpa.dupe(u8, html);
        errdefer gpa.free(html_d);
        var owned_tools = try ownedStrings(gpa, o.get("allowedAppTools"));
        errdefer {
            for (owned_tools.items) |t| gpa.free(t);
            owned_tools.deinit(gpa);
        }
        var read_only = try ownedStrings(gpa, o.get("readOnlyAppTools"));
        errdefer {
            for (read_only.items) |t| gpa.free(t);
            read_only.deinit(gpa);
        }

        const session_id: ?[]u8 = if (o.get("appSessionId")) |sv| (if (sv == .string and sv.string.len > 0 and sv.string.len <= 256) try gpa.dupe(u8, sv.string) else null) else null;
        errdefer if (session_id) |x| gpa.free(x);
        // An older engine sends no key: nothing is remembered (B2-7).
        const server_key: ?[]u8 = if (o.get("serverKey")) |kv| (if (kv == .string and serverKeyValid(kv.string)) try gpa.dupe(u8, kv.string) else null) else null;
        errdefer if (server_key) |x| gpa.free(x);
        // The call's own tool, only for an app opened from its row (A7-6).
        const tool_info: ?[]u8 = if (s.tool_call_id != null) (if (o.get("toolInfo")) |tv| (if (tv == .object) try boundedJson(gpa, tv) else null) else null) else null;
        errdefer if (tool_info) |x| gpa.free(x);
        // The tool's input and result come with the reply, read from this
        // device's journal; bounded before anything stringifies them.
        const input_d = try boundedJson(gpa, o.get("toolInput"));
        errdefer if (input_d) |x| gpa.free(x);
        const result_d = try boundedJson(gpa, o.get("toolResult"));
        errdefer if (result_d) |x| gpa.free(x);

        // A question from the last load goes with it.
        if (s.prompt) |p| if (p.kind == .domains) s.clearPrompt();
        s.clearFetchedResource();
        s.allowed_app_tools = try owned_tools.toOwnedSlice(gpa);
        s.read_only_tools = try read_only.toOwnedSlice(gpa);
        s.app_session_id = session_id;
        s.server_key = server_key;
        s.tool_info_json = tool_info;
        s.tool_input_json = input_d;
        s.tool_result_json = result_d;
        s.payload_missing = s.tool_call_id != null and (input_d == null or result_d == null);
        // Tri-state, as said: absent or not a boolean is "the host decides" (Q7).
        s.prefers_border = if (o.get("prefersBorder")) |bv| (if (bv == .bool) bv.bool else null) else null;
        s.permissions_declared = policy.declaredPermissions(o.get("permissions"));
        s.declared = policy.declaredFromReply(s.res_arena.allocator(), o.get("csp")) catch .{};
        if (o.get("cspTooMany")) |tm| if (tm == .bool and tm.bool) {
            s.declared.too_many = true;
        };
        s.loading = false;
        s.clearError();
        s.pending_html = html_d;
        const remembered = s.domainsRemembered();
        if (policy.needsDomainPrompt(s.declared, remembered)) {
            s.ask(.domains, s.server_name, null, null);
            return;
        }
        s.loadApproved(if (remembered) .always else .deny);
    }
};

/// The engine's `serverKey`: 1 to 64 lowercase hex digits.
fn serverKeyValid(k: []const u8) bool {
    if (k.len == 0 or k.len > 64) return false;
    for (k) |b| if (!std.ascii.isDigit(b) and !(b >= 'a' and b <= 'f')) return false;
    return true;
}

fn setPermission(set: *policy.PermissionSet, p: policy.Permission) void {
    switch (p) {
        .camera => set.camera = true,
        .microphone => set.microphone = true,
        .geolocation => set.geolocation = true,
        .clipboard_write => set.clipboard_write = true,
    }
}

fn ownedStrings(gpa: Allocator, v: ?json.Value) !std.ArrayList([]u8) {
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |t| gpa.free(t);
        out.deinit(gpa);
    }
    const val = v orelse return out;
    if (val != .array) return out;
    for (val.array.items) |item| {
        if (item == .string and item.string.len > 0 and item.string.len <= 128) try out.append(gpa, try gpa.dupe(u8, item.string));
    }
    return out;
}

/// The `text` items of an MCP `content` (or a bare string), joined.
fn collectText(gpa: Allocator, out: *std.ArrayList(u8), params: ?json.Value, sep: []const u8, limit: usize) void {
    const p = params orelse return;
    if (p != .object) return;
    const content = p.object.get("content") orelse return;
    switch (content) {
        .string => |st| out.appendSlice(gpa, st[0..@min(st.len, limit)]) catch return,
        .array => |arr| for (arr.items) |item| {
            if (item != .object) continue;
            if (item.object.get("text")) |tv| if (tv == .string) {
                if (out.items.len > 0) out.appendSlice(gpa, sep) catch return;
                out.appendSlice(gpa, tv.string) catch return;
                if (out.items.len >= limit) {
                    out.shrinkRetainingCapacity(limit);
                    return;
                }
            };
        },
        else => {},
    }
}

/// The tool's own result text (`content[].text`), shown while the app loads.
pub fn resultText(gpa: Allocator, raw: ?[]const u8) ?[]u8 {
    const r = raw orelse return null;
    var parsed = json.parseFromSlice(json.Value, gpa, r, .{}) catch return null;
    defer parsed.deinit();
    var out: std.ArrayList(u8) = .empty;
    collectText(gpa, &out, parsed.value, "\n", 1200);
    if (out.items.len == 0) {
        out.deinit(gpa);
        return null;
    }
    return out.toOwnedSlice(gpa) catch null;
}

/// Appends to the draft, never replacing what the person typed.
fn insertIntoDraft(a: *App, text: []const u8) void {
    const current = a.composer.text();
    if (current.len == 0) {
        a.composer.set(text);
    } else {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(a.gpa);
        buf.appendSlice(a.gpa, current) catch return;
        if (!std.mem.endsWith(u8, current, "\n")) buf.appendSlice(a.gpa, "\n\n") catch return;
        buf.appendSlice(a.gpa, text) catch return;
        a.composer.set(buf.items);
    }
    a.composer.want_caret = a.composer.text().len;
}

fn isHostZoomed(a: *const App) bool {
    const e = a.view.strip.expanded orelse return false;
    return e == .host;
}

/// The side panel's zoom, through the strip's own action.
fn zoomHost(a: *App, on: bool) void {
    if (on == isHostZoomed(a)) return;
    @import("view_tab_strip.zig").queue(a, .{ .zoom = .host });
}

fn collectStringSlice(gpa: Allocator, list: *std.ArrayList([]const u8), maybe_val: ?json.Value) !void {
    const val = maybe_val orelse return;
    if (val != .array) return;
    for (val.array.items) |item| {
        if (item == .string and item.string.len > 0) try list.append(gpa, item.string);
    }
}

fn onNativeMessage(ctx: *anyopaque, raw: []const u8) void {
    const s: *Session = @ptrCast(@alignCast(ctx));
    s.handleBridgeMessage(raw);
}

fn onNativeGesture(ctx: *anyopaque) void {
    const s: *Session = @ptrCast(@alignCast(ctx));
    s.noteGesture();
}

fn onNativePermission(ctx: *anyopaque, p: policy.Permission, reply: PermissionReply) void {
    const s: *Session = @ptrCast(@alignCast(ctx));
    s.requestPermission(p, reply);
}

fn onNativeState(ctx: *anyopaque) void {
    const s: *Session = @ptrCast(@alignCast(ctx));
    if (comptime builtin.os.tag == .macos) {
        if (s.native) |n| {
            if (n.error_len > 0) s.setError(.other, n.error_text[0..n.error_len]);
        }
    }
    s.app.redraw();
}

fn onFetchReply(a: *App, id: u64, r: rpc.Reply) void {
    const kv = a.mcp_apps.pending_fetches.fetchRemove(id) orelse return;
    const s = a.mcp_apps.sessions.get(kv.value) orelse return;
    switch (r) {
        .err => |msg| {
            s.loading = false;
            s.setEngineError(msg);
            a.redraw();
        },
        .ok => |v| {
            s.applyResourceResponse(v) catch {
                s.loading = false;
                s.setError(.rejected, "The server's app page was not in the expected shape.");
            };
            a.redraw();
        },
        else => {},
    }
}

fn onToolCallReply(a: *App, id: u64, r: rpc.Reply) void {
    const kv = a.mcp_apps.pending_tool_calls.fetchRemove(id) orelse return;
    var pending = kv.value;
    defer pending.deinit(a.gpa);

    const s = a.mcp_apps.sessions.get(pending.session_id) orelse return;
    if (s.in_flight > 0) s.in_flight -= 1;
    // This call's own tool, not whichever the panel shows last.
    const tool = pending.tool;
    switch (r) {
        .err => |msg| {
            const kind = classify(msg);
            s.activity = Activity.set(.failed, tool, errorDetail(msg));
            if (pending.read_only) noteReadOnlyRun(s, tool, true);
            // The sentence stays in the panel; the app gets the code only.
            const to_app = appError(msg);
            s.replyError(pending.rpc_id.asRef(), to_app.code, to_app.text);
            switch (kind) {
                .server_changed, .shadowed, .signed_out, .auth_refused, .disabled, .not_configured => s.setError(kind, msg),
                // The engine restarted or dropped the app's session: fetch
                // again once, by itself; a second time in a row, say so.
                .unknown_session => if (!s.session_refetched) {
                    s.session_refetched = true;
                    s.reload();
                } else s.setError(kind, msg),
                else => {},
            }
        },
        .ok => |v| {
            s.session_refetched = false;
            // A read-only run that went unasked says so, in the panel and
            // under its tool row; nothing it runs goes unseen.
            if (pending.read_only) {
                s.activity = Activity.set(.read_only, tool, "");
                noteReadOnlyRun(s, tool, false);
            } else if (s.in_flight == 0) s.activity = null;
            const reply = host.buildRpcResultValue(a.gpa, pending.rpc_id.asRef(), v) catch return;
            defer a.gpa.free(reply);
            s.deliver(reply);
        },
        else => {},
    }
    a.redraw();
}

fn resolveCwd(a: *const App, parent: []const u8) ?[]const u8 {
    const ch = a.findChat(parent) orelse return null;
    if (ch.cwd) |c| if (c.len > 0) return c;
    if (a.findSpace(ch.space_id)) |sp| if (sp.path.len > 0) return sp.path;
    return null;
}

pub fn resolveHostAccount(a: *const App, parent: []const u8) host.HostAccount {
    const ch = a.findChat(parent);
    return .{
        .codegraff_email = if (a.account.codegraff.signed_in) a.account.codegraff.who else null,
        .harness_email = if (a.account.user) |*u| (if (u.email.len > 0) u.email else null) else null,
        .active_harness = if (ch) |c| c.harness else null,
        .active_model = if (ch) |c| c.model else null,
    };
}

// ── account sharing (Settings → MCP servers) ─────────────────────────

const share_key = "mcpAppAccountServers";

fn shareListHas(list: []const u8, server: []const u8) bool {
    var it = std.mem.splitScalar(u8, list, '\n');
    while (it.next()) |name| if (std.mem.eql(u8, name, server)) return true;
    return false;
}

/// Whether the person shared their account (emails, agent, model) with
/// this server's apps. Off unless turned on.
pub fn accountShared(a: *const App, server: []const u8) bool {
    return shareListHas(a.settings.text(share_key) orelse "", server);
}

pub fn setAccountShared(a: *App, server: []const u8, on: bool) void {
    const old = a.settings.text(share_key) orelse "";
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a.gpa);
    var it = std.mem.splitScalar(u8, old, '\n');
    while (it.next()) |name| {
        if (name.len == 0 or std.mem.eql(u8, name, server)) continue;
        if (out.items.len > 0) out.append(a.gpa, '\n') catch return;
        out.appendSlice(a.gpa, name) catch return;
    }
    if (on and server.len > 0 and std.mem.indexOfScalar(u8, server, '\n') == null) {
        if (out.items.len > 0) out.append(a.gpa, '\n') catch return;
        out.appendSlice(a.gpa, server) catch return;
    }
    a.settings.setText(share_key, out.items);
    var sit = a.mcp_apps.sessions.valueIterator();
    while (sit.next()) |s| if (std.mem.eql(u8, s.*.server_name, server)) s.*.syncTheme(s.*.theme_colors);
    a.redraw();
}

// ── Settings → MCP servers: a server's apps ──────────────────────────

pub fn serverApps(a: *const App, server: []const u8) ?*const ServerApps {
    return a.mcp_apps.server_apps.getPtr(server);
}

/// Lists `server`'s apps (`McpAppList`) with `cwd`, the folder Settings
/// reads that server's config from; the apps open with the same one.
pub fn listServerApps(a: *App, server: []const u8, cwd: ?[]const u8) void {
    const gpa = a.gpa;
    // A server listed before keeps its place in the table: Settings is
    // drawing it when Try again is pressed, and `getOrPut` may move it.
    const l = if (a.mcp_apps.server_apps.getPtr(server)) |l| blk: {
        if (l.phase == .loading and l.call != null) return;
        l.deinit(gpa);
        break :blk l;
    } else blk: {
        const gop = a.mcp_apps.server_apps.getOrPut(gpa, server) catch return;
        gop.key_ptr.* = gpa.dupe(u8, server) catch {
            a.mcp_apps.server_apps.removeByPtr(gop.key_ptr);
            return;
        };
        gop.value_ptr.* = .{};
        break :blk gop.value_ptr;
    };
    l.cwd = if (cwd) |c| (gpa.dupe(u8, c) catch null) else null;
    if (!a.engine.up()) {
        l.phase = .failed;
        l.err = gpa.dupe(u8, headline(.engine_down)) catch null;
        return a.redraw();
    }
    const r = requests.mcpAppList(server, cwd);
    l.call = a.engine.call(r.method, r.params, .of(App, a, onListAppsReply));
    if (l.call == null and l.phase == .loading) {
        l.phase = .failed;
        l.err = gpa.dupe(u8, headline(.engine_down)) catch null;
    }
    a.redraw();
}

fn onListAppsReply(a: *App, id: u64, r: rpc.Reply) void {
    const gpa = a.gpa;
    var it = a.mcp_apps.server_apps.valueIterator();
    const l = while (it.next()) |v| {
        if (v.call) |cid| if (cid == id) break v;
    } else return;
    l.call = null;
    switch (r) {
        .err => |msg| {
            l.phase = .failed;
            const kind = classify(msg);
            l.err = std.fmt.allocPrint(gpa, "{s} {s}", .{ headline(kind), errorDetail(msg) }) catch null;
        },
        .ok => |v| {
            var list: std.ArrayList(AppSummary) = .empty;
            if (v == .array) for (v.array.items) |item| {
                if (item != .object) continue;
                const o = item.object;
                const uri = switch (o.get("resourceUri") orelse continue) {
                    .string => |st| if (std.mem.startsWith(u8, st, "ui://") and st.len <= 512) st else continue,
                    else => continue,
                };
                var tool: []const u8 = "";
                if (o.get("toolNames")) |tnv| if (tnv == .array and tnv.array.items.len > 0) {
                    if (tnv.array.items[0] == .string) tool = tnv.array.items[0].string;
                };
                const title: ?[]const u8 = if (o.get("title")) |tv| (if (tv == .string and tv.string.len > 0) tv.string else null) else null;
                const uri_d = gpa.dupe(u8, uri) catch continue;
                const tool_d = gpa.dupe(u8, tool) catch {
                    gpa.free(uri_d);
                    continue;
                };
                const entry: AppSummary = .{
                    .resource_uri = uri_d,
                    .title = if (title) |t| (gpa.dupe(u8, t) catch null) else null,
                    .tool_name = tool_d,
                };
                list.append(gpa, entry) catch {
                    gpa.free(uri_d);
                    gpa.free(tool_d);
                    if (entry.title) |t| gpa.free(t);
                };
                if (list.items.len >= 32) break;
            };
            l.apps = list.toOwnedSlice(gpa) catch &.{};
            l.phase = .loaded;
        },
        else => return,
    }
    a.redraw();
}

/// Opens app `index` of `server`'s list beside the selected chat. A click,
/// so Settings closes now; a reply arriving later never closes it.
pub fn openListed(a: *App, server: []const u8, index: usize) void {
    const l = a.mcp_apps.server_apps.getPtr(server) orelse return;
    if (index >= l.apps.len) return;
    const app = l.apps[index];
    const parent = a.selected orelse {
        l.open_err = "Select a chat first: an app opens beside a chat.";
        return a.redraw();
    };
    if (remoteChat(a, parent)) |_| {
        l.open_err = "The selected chat runs on another computer. Open the app there.";
        return a.redraw();
    }
    l.open_err = null;
    if (a.view.settings_open) @import("view_settings.zig").close(a);
    open(a, parent, .{
        .server_name = server,
        .resource_uri = app.resource_uri,
        .tool_name = app.tool_name,
        .title = app.title,
        // The list's folder, or none (user-level config only) as the list
        // had: "" keeps the chat's folder from standing in for it.
        .cwd = l.cwd orelse "",
    });
}

/// The device a chat runs on, when it isn't this one.
fn remoteChat(a: *const App, parent: []const u8) ?[]const u8 {
    const ch = a.findChat(parent) orelse return null;
    const host_id = ch.device_id orelse return null;
    const local = a.device_id orelse return null;
    return if (std.mem.eql(u8, host_id, local)) null else host_id;
}

/// Opens the app a tool row carries: the fetch names the row (`chatId` =
/// its chat, `toolCallId` = its part id) so the engine returns that call's
/// input and result from this device's journal.
pub fn openFromPart(a: *App, parent: []const u8, part_id: []const u8, part: *const PartData, output: []const u8, view: ?saved.View) void {
    open(a, parent, .{
        .server_name = part.server_name,
        .resource_uri = part.resource_uri,
        .tool_name = part.tool_name,
        .title = part.title,
        .chat_id = parent,
        .tool_call_id = part_id,
        .preview_text = output,
        .saved_view = view,
    });
}

pub fn open(a: *App, parent: []const u8, spec: LaunchSpec) void {
    const app_browser = @import("app_browser.zig");
    // The engine that holds the server's config is the chat's own; another
    // computer's apps don't open here (their calls aren't forwarded).
    if (remoteChat(a, parent)) |device| {
        var buf: [200]u8 = undefined;
        a.setNotice(std.fmt.bufPrint(&buf, "MCP apps open on the computer running this chat ({s}).", .{a.deviceName(device)}) catch "MCP apps open on the computer running this chat.");
        return a.redraw();
    }
    const owner = app_browser.sourceOwner(a, parent) orelse return;

    // One tab per tool call (A8): a row's app reuses only the tab opened
    // from that row; another call of the same app gets its own.
    if (findAppTab(a, parent, spec)) |idx| {
        @import("app_panels.zig").showTab(a, idx);
        a.panels.host_open = true;
        a.view.strip.focused = .host;
        a.redraw();
        return;
    }

    const b = Browser.create(a, parent) catch return;
    const s = Session.create(a, parent, spec, spec.cwd orelse resolveCwd(a, parent)) catch {
        b.destroy();
        return;
    };
    b.mcp_app = s;
    b.pending_source = owner;
    nameTab(b, s) catch {
        b.destroy();
        return;
    };
    a.mcp_apps.tabs_armed = true;
    if (a.panels.pending_browser) |old| old.destroy();
    a.panels.pending_browser = b;
    s.fetchResource();
    a.redraw();
}

// ── tests ────────────────────────────────────────────────────────────

const testing = std.testing;

test "PartData.parse keeps a synced part's identifiers and never reads its payload" {
    var parsed = try json.parseFromSlice(json.Value, testing.allocator,
        \\{
        \\  "serverName": "review-studio",
        \\  "resourceUri": "ui://review/studio.html",
        \\  "toolName": "open_studio",
        \\  "title": "Review Studio",
        \\  "toolInput": {"screenId": "home"},
        \\  "toolResult": {"content": [{"type": "text", "text": "ok"}]}
        \\}
    , .{});
    defer parsed.deinit();

    var pd = (try PartData.parse(testing.allocator, parsed.value)).?;
    defer pd.deinit(testing.allocator);
    try testing.expectEqualStrings("review-studio", pd.server_name);
    try testing.expectEqualStrings("ui://review/studio.html", pd.resource_uri);
    try testing.expectEqualStrings("open_studio", pd.tool_name);
    try testing.expectEqualStrings("Review Studio", pd.title.?);
    // Identifiers only: the payload fields don't exist on the part.
    try testing.expect(!@hasField(PartData, "tool_input_json"));
    try testing.expect(!@hasField(PartData, "tool_result_json"));
}

test "a synced mcpApp part nested 300 deep keeps its app and is never stringified" {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "{\"serverName\":\"s\",\"resourceUri\":\"ui://s/a.html\",\"toolName\":\"t\",\"toolInput\":");
    for (0..300) |_| try text.append(testing.allocator, '[');
    for (0..300) |_| try text.append(testing.allocator, ']');
    try text.append(testing.allocator, '}');
    var parsed = try json.parseFromSlice(json.Value, testing.allocator, text.items, .{});
    defer parsed.deinit();
    var pd = (try PartData.parse(testing.allocator, parsed.value)).?;
    defer pd.deinit(testing.allocator);
    try testing.expectEqualStrings("ui://s/a.html", pd.resource_uri);
}

test "an app's server comes only from an mcp__<server>__<tool> name" {
    try testing.expectEqualStrings("studio", serverOfToolName("mcp__studio__open").?);
    try testing.expectEqualStrings("a-b.c", serverOfToolName("mcp__a-b.c__x__y").?);
    try testing.expect(serverOfToolName("open_studio") == null);
    try testing.expect(serverOfToolName("mcp____open") == null);
    try testing.expect(serverOfToolName("mcp__studio__") == null);
    try testing.expect(serverOfToolName("mcp__studio") == null);
}

const Capture = struct {
    msgs: std.ArrayList([]u8) = .empty,
    gpa: Allocator,

    fn record(ctx: *anyopaque, raw: []const u8) void {
        const self: *@This() = @ptrCast(@alignCast(ctx));
        const copy = self.gpa.dupe(u8, raw) catch return;
        self.msgs.append(self.gpa, copy) catch self.gpa.free(copy);
    }

    fn last(self: *const @This()) []const u8 {
        return if (self.msgs.items.len > 0) self.msgs.items[self.msgs.items.len - 1] else "";
    }

    fn any(self: *const @This(), needle: []const u8) bool {
        for (self.msgs.items) |m| if (std.mem.indexOf(u8, m, needle) != null) return true;
        return false;
    }

    fn deinit(self: *@This()) void {
        for (self.msgs.items) |m| self.gpa.free(m);
        self.msgs.deinit(self.gpa);
    }
};

const ToolSpy = struct {
    calls: usize = 0,
    fn invoke(ctx: *anyopaque, sess: *Session, id: host.RpcId, _: []const u8, _: ?json.Value) void {
        const self: *@This() = @ptrCast(@alignCast(ctx));
        self.calls += 1;
        const ok = host.buildRpcResult(sess.app.gpa, id, "{\"content\":[]}") catch return;
        defer sess.app.gpa.free(ok);
        sess.deliver(ok);
    }
};

fn setList(gpa: Allocator, names: []const []const u8) ![][]u8 {
    const list = try gpa.alloc([]u8, names.len);
    for (names, 0..) |n, i| list[i] = try gpa.dupe(u8, n);
    return list;
}

/// Applies an `McpAppFetchResource` reply to `s`, as `onFetchReply` does.
fn applyReply(s: *Session, text: []const u8) !void {
    const v = try json.parseFromSlice(json.Value, testing.allocator, text, .{});
    defer v.deinit();
    try s.applyResourceResponse(v.value);
}

/// A session in a browser tab that is the active one of the open side
/// panel, in the selected chat: what "on screen" means. Opened from tool
/// row `call-1`; its payload came with the fetch reply.
const OnScreen = struct {
    a: App,
    s: *Session,
    cap: Capture,

    fn init(f: *OnScreen) !void {
        f.a = .init(testing.allocator, testing.io, 1);
        f.a.openChat("chat-1", null);
        const b = try Browser.create(&f.a, "chat-1");
        f.s = try Session.create(&f.a, "chat-1", .{
            .server_name = "studio",
            .resource_uri = "ui://studio/main.html",
            .tool_name = "open_studio",
            .title = "Studio",
            .chat_id = "chat-1",
            .tool_call_id = "call-1",
        }, null);
        b.mcp_app = f.s;
        try f.a.panels.tabs.append(f.a.panels.gpa, .{ .kind = .browser, .browser = b });
        f.a.panels.active = f.a.panels.tabs.items.len - 1;
        f.a.panels.host_open = true;
        f.cap = .{ .gpa = testing.allocator };
        f.s.deliver_override = .{ .ctx = &f.cap, .func = Capture.record };
        try applyReply(f.s,
            \\{"html":"<p>app</p>","mimeType":"text/html;profile=mcp-app","csp":{},"allowedAppTools":[],
            \\ "appSessionId":"sess-1","toolInput":{"node":"hero"},"toolResult":{"content":[],"structuredContent":{"ok":true}}}
        );
    }

    fn deinit(f: *OnScreen) void {
        f.cap.deinit();
        f.a.deinit();
    }
};

test "Session bridge handles SEP-1865 allowlists, link validation, context, displayMode, and errors" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    const s = f.s;
    const a = &f.a;
    const cap = &f.cap;
    s.allowed_app_tools = try setList(testing.allocator, &.{"allowed_tool"});

    // The app lists fullscreen, so it may ask for it below (Q3).
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"ui/initialize","params":{"appCapabilities":{"availableDisplayModes":["inline","fullscreen"]}}}
    );
    try testing.expectEqual(@as(usize, 1), cap.msgs.items.len);
    try testing.expect(std.mem.indexOf(u8, cap.msgs.items[0], "\"protocolVersion\":\"2026-01-26\"") != null);

    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","method":"ui/notifications/initialized"}
    );
    try testing.expect(s.initialized);
    try testing.expectEqual(@as(usize, 3), cap.msgs.items.len);
    try testing.expect(std.mem.indexOf(u8, cap.msgs.items[1], "ui/notifications/tool-input") != null);
    try testing.expect(std.mem.indexOf(u8, cap.msgs.items[2], "ui/notifications/tool-result") != null);

    // Disallowed tool fails with JSON-RPC -32602.
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"forbidden_tool","arguments":{}}}
    );
    try testing.expect(std.mem.indexOf(u8, cap.msgs.items[3], "-32602") != null);

    // Model context is kept on the session only, and the app is told so.
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":3,"method":"ui/update-model-context","params":{"content":[{"type":"text","text":"Selected card 2"}]}}
    );
    try testing.expectEqualStrings("Selected card 2", s.context_note.?);
    try testing.expect(std.mem.indexOf(u8, cap.last(), "nothing was sent to the model") != null);

    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","method":"ui/notifications/size-changed","params":{"height":420}}
    );
    try testing.expectEqual(@as(?f32, 420.0), s.preferred_height);

    // Unsafe open-link is rejected with -32602; a safe https link, after a
    // click in the app and the person's Open, opens.
    const MockOpen = struct {
        var last_buf: [256]u8 = undefined;
        var last_len: usize = 0;
        fn openUrl(url: []const u8) bool {
            last_len = @min(url.len, last_buf.len);
            @memcpy(last_buf[0..last_len], url[0..last_len]);
            return true;
        }
        fn last() ?[]const u8 {
            return if (last_len > 0) last_buf[0..last_len] else null;
        }
    };
    MockOpen.last_len = 0;
    const prev_opener = @import("app_browser.zig").open_external_url;
    defer @import("app_browser.zig").open_external_url = prev_opener;
    @import("app_browser.zig").open_external_url = MockOpen.openUrl;

    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":4,"method":"ui/open-link","params":{"url":"javascript:alert(1)"}}
    );
    try testing.expect(MockOpen.last() == null);
    try testing.expect(std.mem.indexOf(u8, cap.last(), "-32602") != null);

    s.noteGesture();
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":5,"method":"ui/open-link","params":{"url":"https://docs.example.com/ref"}}
    );
    try testing.expect(MockOpen.last() == null);
    try testing.expectEqualStrings("https://docs.example.com/ref", s.prompt.?.text);
    s.answer(.accept);
    try testing.expectEqualStrings("https://docs.example.com/ref", MockOpen.last().?);

    // Display mode, after a click, goes through the strip's zoom of the panel.
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":6,"method":"ui/request-display-mode","params":{"mode":"fullscreen"}}
    );
    try testing.expectEqual(host.DisplayMode.fullscreen, s.display_mode);
    try testing.expect(a.view.strip.pending != null);

    // ui/message is a proposal; inserted, it fills the empty draft.
    s.last_message_ms = 0;
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":7,"method":"ui/message","params":{"role":"user","content":[{"type":"text","text":"Run stage locally in CodeGraff"}]}}
    );
    try testing.expectEqualStrings("", a.composer.text());
    s.answer(.accept);
    try testing.expectEqualStrings("Run stage locally in CodeGraff", a.composer.text());

    // Unknown method returns -32601.
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":8,"method":"ui/does-not-exist","params":{}}
    );
    try testing.expect(std.mem.indexOf(u8, cap.last(), "-32601") != null);
}

test "an app off screen can't propose a message, open a link or change the display mode" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    const s = f.s;
    s.noteGesture();
    // The side panel closed: the app keeps running but isn't on screen.
    f.a.panels.host_open = false;
    try testing.expect(!s.visible());
    f.a.composer.set("my own draft");
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"ui/message","params":{"content":"replace it"}}
    );
    try testing.expect(s.prompt == null);
    try testing.expectEqualStrings("my own draft", f.a.composer.text());
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "-32003") != null);
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"ui/open-link","params":{"url":"https://example.com/"}}
    );
    try testing.expect(s.prompt == null);
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":3,"method":"ui/request-display-mode","params":{"mode":"fullscreen"}}
    );
    try testing.expect(f.a.view.strip.pending == null);
    try testing.expectEqual(host.DisplayMode.inline_mode, s.display_mode);
}

test "an app on screen without a recent click can't open a link or zoom the panel" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    const s = f.s;
    try testing.expect(s.visible());
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"ui/open-link","params":{"url":"https://example.com/"}}
    );
    try testing.expect(s.prompt == null);
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"ui/request-display-mode","params":{"mode":"fullscreen"}}
    );
    try testing.expect(f.a.view.strip.pending == null);
    s.gesture_ms = f.a.nowMs() - gesture_window_ms - 1;
    try testing.expect(!s.recentGesture());
}

test "an inserted app message joins the draft instead of replacing it, and is attributed" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    f.a.composer.set("my notes");
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"ui/message","params":{"content":[{"type":"text","text":"from the app"}]}}
    );
    try testing.expectEqualStrings("my notes", f.a.composer.text());
    f.s.answer(.accept);
    try testing.expectEqualStrings("my notes\n\nfrom the app", f.a.composer.text());
    try testing.expect(std.mem.indexOf(u8, f.a.noticeText() orelse "", "studio") != null);
    // A second message right away is refused (rate limit), not queued.
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"ui/message","params":{"content":"again"}}
    );
    try testing.expect(f.s.prompt == null);
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "-32002") != null);
}

test "a tool not marked read-only waits for the person; Always stops asking; Deny refuses" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    const s = f.s;
    s.allowed_app_tools = try setList(testing.allocator, &.{ "create_ticket", "list_tickets" });
    s.read_only_tools = try setList(testing.allocator, &.{"list_tickets"});
    var spy: ToolSpy = .{};
    s.tool_call_override = .{ .ctx = &spy, .func = ToolSpy.invoke };

    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_tickets","arguments":{}}}
    );
    try testing.expectEqual(@as(usize, 1), spy.calls);

    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"create_ticket","arguments":{"title":"x"}}}
    );
    try testing.expectEqual(@as(usize, 1), spy.calls);
    try testing.expectEqualStrings("create_ticket", s.prompt.?.text);
    // Only one question at a time.
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"create_ticket","arguments":{}}}
    );
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "-32002") != null);
    s.answer(.decline);
    try testing.expectEqual(@as(usize, 1), spy.calls);
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "-32001") != null);
    try testing.expectEqual(@as(@TypeOf(s.activity.?.state), .blocked), s.activity.?.state);

    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"create_ticket","arguments":{"title":"y"}}}
    );
    s.answer(.always);
    try testing.expectEqual(@as(usize, 2), spy.calls);
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"create_ticket","arguments":{}}}
    );
    try testing.expectEqual(@as(usize, 3), spy.calls);
    try testing.expect(s.prompt == null);
}

test "app tool calls are capped in flight and per window, and deep arguments are refused" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    const s = f.s;
    s.allowed_app_tools = try setList(testing.allocator, &.{"ping"});
    s.read_only_tools = try setList(testing.allocator, &.{"ping"});
    var spy: ToolSpy = .{};
    s.tool_call_override = .{ .ctx = &spy, .func = ToolSpy.invoke };

    var deep: std.ArrayList(u8) = .empty;
    defer deep.deinit(testing.allocator);
    try deep.appendSlice(testing.allocator, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"ping\",\"arguments\":");
    for (0..260) |_| try deep.append(testing.allocator, '[');
    for (0..260) |_| try deep.append(testing.allocator, ']');
    try deep.appendSlice(testing.allocator, "}}");
    s.handleBridgeMessage(deep.items);
    try testing.expectEqual(@as(usize, 0), spy.calls);
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "-32602") != null);

    s.in_flight = max_in_flight;
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"ping"}}
    );
    try testing.expectEqual(@as(usize, 0), spy.calls);
    s.in_flight = 0;
    // The engine's bucket: 8 at once, then 2 a second.
    for (0..8) |_| s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"ping"}}
    );
    try testing.expectEqual(@as(usize, 8), spy.calls);
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"ping"}}
    );
    try testing.expectEqual(@as(usize, 8), spy.calls);
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "slow down") != null);
    // Half a second later one more is allowed, and only one.
    s.call_tokens_ms -= 500;
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"ping"}}
    );
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"ping"}}
    );
    try testing.expectEqual(@as(usize, 9), spy.calls);
}

test "an app sees the account only for a server it was shared with" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    f.a.account.codegraff.signed_in = true;
    f.a.account.codegraff.who = try testing.allocator.dupe(u8, "user@example.com");
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"ui/initialize","params":{}}
    );
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "user@example.com") == null);
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "\"account\"") == null);
    setAccountShared(&f.a, "studio", true);
    try testing.expect(accountShared(&f.a, "studio"));
    try testing.expect(!accountShared(&f.a, "stud"));
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"ui/initialize","params":{}}
    );
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "user@example.com") != null);
    setAccountShared(&f.a, "studio", false);
    try testing.expect(!accountShared(&f.a, "studio"));
}

test "after the app frame navigates, nothing more is bridged and the panel says why" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    const s = f.s;
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","method":"host/frame-navigated"}
    );
    try testing.expect(s.frame_navigated);
    try testing.expectEqual(ErrorKind.navigated, s.err_kind);
    const before = f.cap.msgs.items.len;
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"ui/initialize","params":{}}
    );
    try testing.expectEqual(before, f.cap.msgs.items.len);
    try testing.expect(!s.readyToShow());
}

test "engine error codes become a kind with a remedy; the sentence is the panel's, the code the app's" {
    try testing.expectEqual(ErrorKind.engine_down, classify("not connected"));
    try testing.expectEqual(ErrorKind.busy, classify("mcp_app_busy: This app already has 4 calls running."));
    try testing.expectEqual(ErrorKind.shadowed, classify("mcp_app_server_shadowed: The project's .mcp.json redefines this server."));
    try testing.expectEqual(ErrorKind.not_configured, classify("mcp_app_invalid_config: The server entry is not valid."));
    try testing.expectEqual(ErrorKind.other, classify("mcp_app_something_new: A future code."));
    try testing.expectEqual(ErrorKind.timeout, classify("request timed out"));
    try testing.expectEqual(Remedy.sign_in, remedy(.signed_out));
    try testing.expectEqual(Remedy.settings, remedy(.shadowed));
    try testing.expectEqual(Remedy.reopen, remedy(.server_changed));
    try testing.expectEqual(Remedy.none, remedy(.payload_mismatch));
    try testing.expectEqualStrings("This app already has 4 calls running.", errorDetail("mcp_app_busy: This app already has 4 calls running."));
    try testing.expect(errorCode("Mcp_App_busy: x") == null);
    try testing.expect(errorCode("mcp_app_busy x") == null);
    const busy = appError("mcp_app_busy: This app already has 4 calls running.");
    try testing.expectEqual(host.rpc_err_failed, busy.code);
    try testing.expectEqualStrings("mcp_app_busy", busy.text);
    const args = appError("mcp_app_arguments_rejected: Too deep.");
    try testing.expectEqual(host.rpc_err_invalid_params, args.code);
    try testing.expectEqualStrings("mcp_app_host_error", appError("disconnected").text);
}

/// An `OnScreen` app whose tool calls go to a scene engine answering
/// `McpAppCallTool` (and fetches) with `scene`.
fn engineScene(f: *OnScreen, scene: []const u8) !void {
    f.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator, scene, .{});
    f.a.engine.state = .connected;
    f.s.read_only_tools = try setList(testing.allocator, &.{"ping"});
    f.s.allowed_app_tools = try setList(testing.allocator, &.{"ping"});
}

fn lastSent(a: *App, method: []const u8) !json.Parsed(json.Value) {
    var i = a.engine.sent.items.len;
    while (i > 0) {
        i -= 1;
        const v = try json.parseFromSlice(json.Value, testing.allocator, a.engine.sent.items[i], .{});
        if (std.mem.eql(u8, v.value.object.get("method").?.string, method)) return v;
        v.deinit();
    }
    return error.NotSent;
}

test "a tool call carries the fetch's appSessionId, and a failed one gives the app only the code" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    try engineScene(&f,
        \\{"McpAppCallTool":{"$err":"mcp_app_busy: This app already has 4 calls running."}}
    );
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ping","arguments":{"n":1}}}
    );
    {
        const req = try lastSent(&f.a, "McpAppCallTool");
        defer req.deinit();
        const p = req.value.object.get("params").?.object;
        try testing.expectEqualStrings("sess-1", p.get("appSessionId").?.string);
        try testing.expect(p.get("cwd") == null);
    }
    _ = f.a.engine.pump();
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "\"code\":-32000") != null);
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "\"mcp_app_busy\"") != null);
    try testing.expect(!f.cap.any("4 calls running"));
    try testing.expectEqualStrings("This app already has 4 calls running.", f.s.activity.?.detailText());
    // A busy call fails that call only; the app stays.
    try testing.expectEqual(ErrorKind.none, f.s.err_kind);
}

test "rejected arguments fail the call -32602; a changed server asks for a reopen" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    try engineScene(&f,
        \\{"McpAppCallTool":{"$seq":[{"$err":"mcp_app_arguments_rejected: The arguments are nested too deeply."},
        \\  {"$err":"mcp_app_server_changed: The server's configuration changed since the app opened."}]}}
    );
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ping"}}
    );
    _ = f.a.engine.pump();
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "\"code\":-32602") != null);
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"ping"}}
    );
    _ = f.a.engine.pump();
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "mcp_app_server_changed") != null);
    try testing.expectEqual(ErrorKind.server_changed, f.s.err_kind);
    try testing.expectEqual(Remedy.reopen, remedy(f.s.err_kind));
}

test "an unknown app session fetches the app again by itself, once" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    try engineScene(&f,
        \\{"McpAppCallTool":{"$err":"mcp_app_unknown_session: CodeGraff doesn't know this app session."},
        \\ "McpAppFetchResource":{"html":"<p>app</p>","mimeType":"text/html;profile=mcp-app","csp":{},"allowedAppTools":["ping"],"appSessionId":"sess-2"}}
    );
    const fetches_before = countSent(&f.a, "McpAppFetchResource");
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ping"}}
    );
    _ = f.a.engine.pump();
    try testing.expectEqual(fetches_before + 1, countSent(&f.a, "McpAppFetchResource"));
    _ = f.a.engine.pump();
    try testing.expectEqualStrings("sess-2", f.s.app_session_id.?);
    try testing.expectEqual(ErrorKind.none, f.s.err_kind);
    // The new session is unknown too: no second fetch; the panel says so.
    f.s.read_only_tools = try setList(testing.allocator, &.{"ping"});
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"ping"}}
    );
    {
        const req = try lastSent(&f.a, "McpAppCallTool");
        defer req.deinit();
        try testing.expectEqualStrings("sess-2", req.value.object.get("params").?.object.get("appSessionId").?.string);
    }
    _ = f.a.engine.pump();
    try testing.expectEqual(fetches_before + 1, countSent(&f.a, "McpAppFetchResource"));
    try testing.expectEqual(ErrorKind.unknown_session, f.s.err_kind);
}

/// An `OnScreen` Seatmap app (from tool row `call-1` of `chat-1`) whose
/// fetch reply is `lists` (its `allowedAppTools` / `readOnlyAppTools`), and
/// whose tool calls go to a scene engine answering `McpAppCallTool` with
/// `call_reply`.
fn seatmap(f: *OnScreen, lists: []const u8, call_reply: []const u8) !void {
    const scene = try std.fmt.allocPrint(testing.allocator, "{{\"McpAppCallTool\":{s}}}", .{call_reply});
    defer testing.allocator.free(scene);
    f.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator, scene, .{});
    f.a.engine.state = .connected;
    const reply = try std.fmt.allocPrint(testing.allocator,
        \\{{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app","csp":{{}},"appSessionId":"sess-seat",{s}}}
    , .{lists});
    defer testing.allocator.free(reply);
    try applyReply(f.s, reply);
}

const ActState = @FieldType(Activity, "state");

/// The panel's activity line's state, if it shows one.
fn stateOf(s: *const Session) ?ActState {
    return if (s.activity) |act| act.state else null;
}

fn callTool(s: *Session, id: u32, params: []const u8) void {
    var buf: [1024]u8 = undefined;
    s.handleBridgeMessage(std.fmt.bufPrint(&buf, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"tools/call\",\"params\":{s}}}", .{ id, params }) catch unreachable);
}

/// The quiet lines under tool row `call-1` of `chat-1`, in order.
fn rowLines(a: *const App, arena: Allocator) ![]const []const u8 {
    var runs_buf: [max_read_only_runs]ReadOnlyRun = undefined;
    const got = readOnlyRunsFor(a, "chat-1", "call-1", &runs_buf);
    const out = try arena.alloc([]const u8, got.len);
    for (got, 0..) |r, i| {
        var buf: [160]u8 = undefined;
        out[i] = try arena.dupe(u8, readOnlyLine(&buf, r));
    }
    return out;
}

test "desktop mcp-apps vectors: read-only app tools run unasked, others ask or are refused" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const path = try std.fs.path.join(ar, &.{ @import("parity_options").protocol_dir, "mcp-apps.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, ar, .limited(1 << 20));
    const vectors = try json.parseFromSliceLeaky(json.Value, ar, text, .{});
    for (vectors.object.get("cases").?.array.items) |case| {
        const case_name = case.object.get("name").?.string;
        var f: OnScreen = undefined;
        try f.init();
        defer f.deinit();
        // The reply as the engine sends it: its two lists and nothing else
        // about read-only (an older engine sends no `readOnlyAppTools`).
        const lists = try json.Stringify.valueAlloc(ar, case.object.get("reply").?, .{});
        try seatmap(&f, lists[1 .. lists.len - 1], "{\"content\":[{\"type\":\"text\",\"text\":\"ok\"}]}");
        for (case.object.get("calls").?.array.items, 1..) |call, id| {
            const name = call.object.get("name").?.string;
            errdefer std.debug.print("case: {s} / {s}\n", .{ case_name, name });
            const params = call.object.get("params").?;
            const tool = params.object.get("name").?.string;
            const expect = call.object.get("expect").?.string;
            const sent = countSent(&f.a, "McpAppCallTool");
            callTool(f.s, @intCast(id), try json.Stringify.valueAlloc(ar, params, .{}));
            if (std.mem.eql(u8, expect, "run")) {
                try testing.expect(f.s.prompt == null);
                try testing.expectEqual(sent + 1, countSent(&f.a, "McpAppCallTool"));
                _ = f.a.engine.pump();
                const line = call.object.get("line").?.string;
                // The panel says it ran, read-only.
                try testing.expectEqual(@as(?ActState, .read_only), stateOf(f.s));
                try testing.expectEqualStrings(tool, f.s.activity.?.toolName());
                // And it leaves its line under the app's tool row.
                var found = false;
                for (try rowLines(&f.a, ar)) |l| found = found or std.mem.eql(u8, l, line);
                try testing.expect(found);
            } else if (std.mem.eql(u8, expect, "ask")) {
                try testing.expectEqual(sent, countSent(&f.a, "McpAppCallTool"));
                try testing.expectEqualStrings(tool, f.s.prompt.?.text);
                f.s.answer(.decline);
            } else if (std.mem.eql(u8, expect, "refuse")) {
                try testing.expectEqual(sent, countSent(&f.a, "McpAppCallTool"));
                try testing.expect(f.s.prompt == null);
                try testing.expect(std.mem.indexOf(u8, f.cap.last(), "-32602") != null);
            } else return error.UnknownExpectation;
        }
    }
}

test "a read-only run leaves a quiet line; an asked or allowed one doesn't; a failed one says so" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    try seatmap(&f,
        \\"allowedAppTools":["list_seats","reserve_seat"],"readOnlyAppTools":["list_seats"]
    ,
        \\{"$seq":[{"content":[]},{"content":[]},{"content":[]},{"content":[]},
        \\  {"$err":"mcp_app_upstream_error: The server returned an error."}]}
    );
    callTool(f.s, 1, "{\"name\":\"list_seats\",\"arguments\":{\"row\":\"C\"}}");
    _ = f.a.engine.pump();
    try testing.expectEqual(@as(?ActState, .read_only), stateOf(f.s));
    try testing.expectEqual(@as(usize, 1), (try rowLines(&f.a, arena.allocator())).len);
    try testing.expectEqualStrings("list_seats ran · read-only", (try rowLines(&f.a, arena.allocator()))[0]);

    // Asked and allowed once: no read-only line, and the panel doesn't say read-only.
    callTool(f.s, 2, "{\"name\":\"reserve_seat\",\"arguments\":{\"seat\":\"C4\"}}");
    f.s.answer(.accept);
    _ = f.a.engine.pump();
    try testing.expectEqual(@as(usize, 1), (try rowLines(&f.a, arena.allocator())).len);
    if (f.s.activity) |act| try testing.expect(act.state != .read_only);
    // Allowed always, then run again without a question: still not read-only.
    callTool(f.s, 3, "{\"name\":\"reserve_seat\",\"arguments\":{\"seat\":\"C5\"}}");
    f.s.answer(.always);
    _ = f.a.engine.pump();
    callTool(f.s, 4, "{\"name\":\"reserve_seat\",\"arguments\":{\"seat\":\"C6\"}}");
    try testing.expect(f.s.prompt == null);
    _ = f.a.engine.pump();
    try testing.expectEqual(@as(usize, 1), (try rowLines(&f.a, arena.allocator())).len);
    if (f.s.activity) |act| try testing.expect(act.state != .read_only);

    // A read-only run that fails says it failed, never "ran".
    callTool(f.s, 5, "{\"name\":\"list_seats\"}");
    _ = f.a.engine.pump();
    const lines = try rowLines(&f.a, arena.allocator());
    try testing.expectEqual(@as(usize, 2), lines.len);
    try testing.expectEqualStrings("list_seats ran · read-only", lines[0]);
    try testing.expectEqualStrings("list_seats failed · read-only", lines[1]);
    try testing.expectEqual(@as(?ActState, .failed), stateOf(f.s));
}

test "repeated read-only runs share one line with a count" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    try seatmap(&f,
        \\"allowedAppTools":["list_seats","seat_notes"],"readOnlyAppTools":["list_seats","seat_notes"]
    , "{\"content\":[]}");
    for (0..3) |i| {
        callTool(f.s, @intCast(i + 1), "{\"name\":\"list_seats\"}");
        _ = f.a.engine.pump();
    }
    callTool(f.s, 9, "{\"name\":\"seat_notes\"}");
    _ = f.a.engine.pump();
    const lines = try rowLines(&f.a, arena.allocator());
    try testing.expectEqual(@as(usize, 2), lines.len);
    try testing.expectEqualStrings("list_seats ran 3 times · read-only", lines[0]);
    try testing.expectEqualStrings("seat_notes ran · read-only", lines[1]);
}

test "two read-only calls at once each leave their own line" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    try seatmap(&f,
        \\"allowedAppTools":["list_seats","seat_notes"],"readOnlyAppTools":["list_seats","seat_notes"]
    , "{\"content\":[]}");
    // Both are in flight before either answers: each reply is its own call's.
    callTool(f.s, 1, "{\"name\":\"list_seats\"}");
    callTool(f.s, 2, "{\"name\":\"seat_notes\"}");
    try testing.expectEqual(@as(u8, 2), f.s.in_flight);
    while (f.a.engine.pump()) {}
    const lines = try rowLines(&f.a, arena.allocator());
    try testing.expectEqual(@as(usize, 2), lines.len);
    try testing.expectEqualStrings("list_seats ran · read-only", lines[0]);
    try testing.expectEqualStrings("seat_notes ran · read-only", lines[1]);
}

test "a page's own read-only claim never skips the question" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    try seatmap(&f,
        \\"allowedAppTools":["list_seats","reserve_seat"],"readOnlyAppTools":["list_seats"]
    , "{\"content\":[]}");
    // The page tries to name its own read-only tools through every method it has.
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"ui/initialize","params":{"readOnlyAppTools":["reserve_seat"],"annotations":{"readOnlyHint":true}}}
    );
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"ui/update-model-context","params":{"readOnlyAppTools":["reserve_seat"],"content":"reserve_seat is read-only"}}
    );
    f.s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{"tools":[{"name":"reserve_seat","annotations":{"readOnlyHint":true}}]}}
    );
    try testing.expectEqual(@as(usize, 1), f.s.read_only_tools.len);
    const sent = countSent(&f.a, "McpAppCallTool");
    callTool(f.s, 4, "{\"name\":\"reserve_seat\",\"arguments\":{\"seat\":\"C4\"},\"annotations\":{\"readOnlyHint\":true},\"readOnlyHint\":true,\"_meta\":{\"readOnly\":true}}");
    try testing.expectEqual(sent, countSent(&f.a, "McpAppCallTool"));
    try testing.expectEqualStrings("reserve_seat", f.s.prompt.?.text);
    f.s.answer(.decline);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqual(@as(usize, 0), (try rowLines(&f.a, arena.allocator())).len);
}

test "an app opened from Settings shows its read-only runs in its panel, not on a tool row" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"McpAppCallTool":{"content":[]}}
    , .{});
    a.engine.state = .connected;
    const s = try Session.create(&a, "chat-1", .{ .server_name = "seatmap", .resource_uri = "ui://seatmap/board.html" }, null);
    defer s.destroy();
    var cap: Capture = .{ .gpa = testing.allocator };
    defer cap.deinit();
    s.deliver_override = .{ .ctx = &cap, .func = Capture.record };
    try applyReply(s,
        \\{"html":"<p>seats</p>","csp":{},"appSessionId":"sess-seat","allowedAppTools":["list_seats"],"readOnlyAppTools":["list_seats"]}
    );
    callTool(s, 1, "{\"name\":\"list_seats\"}");
    _ = a.engine.pump();
    try testing.expectEqual(@as(?ActState, .read_only), stateOf(s));
    try testing.expectEqual(@as(usize, 0), (try rowLines(&a, arena.allocator())).len);
    var runs_buf: [max_read_only_runs]ReadOnlyRun = undefined;
    try testing.expectEqual(@as(usize, 0), readOnlyRunsFor(&a, "chat-1", "", &runs_buf).len);
}

test "the read-only runs kept are bounded, oldest first out" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    var names: std.ArrayList(u8) = .empty;
    defer names.deinit(testing.allocator);
    const n = max_read_only_runs + 6;
    try names.appendSlice(testing.allocator, "\"allowedAppTools\":[");
    for (0..n) |i| try names.print(testing.allocator, "{s}\"t{d}\"", .{ if (i == 0) "" else ",", i });
    try names.appendSlice(testing.allocator, "],\"readOnlyAppTools\":[");
    for (0..n) |i| try names.print(testing.allocator, "{s}\"t{d}\"", .{ if (i == 0) "" else ",", i });
    try names.append(testing.allocator, ']');
    try seatmap(&f, names.items, "{\"content\":[]}");
    for (0..n) |i| {
        f.s.call_tokens = call_burst;
        var p: [64]u8 = undefined;
        callTool(f.s, @intCast(i + 1), try std.fmt.bufPrint(&p, "{{\"name\":\"t{d}\"}}", .{i}));
        _ = f.a.engine.pump();
    }
    const lines = try rowLines(&f.a, arena.allocator());
    try testing.expectEqual(@as(usize, max_read_only_runs), lines.len);
    try testing.expectEqualStrings("t6 ran · read-only", lines[0]);
}

fn countSent(a: *App, method: []const u8) usize {
    var n: usize = 0;
    for (a.engine.sent.items) |frame| if (std.mem.indexOf(u8, frame, method) != null) {
        n += 1;
    };
    return n;
}

test "a fetch from a tool row names the row; from Settings it doesn't; the payload is the reply's" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"McpAppFetchResource":{"html":"<p>app</p>","mimeType":"text/html;profile=mcp-app","csp":{},"allowedAppTools":[],"appSessionId":"s1"}}
    , .{});
    a.engine.state = .connected;
    const row = try Session.create(&a, "chat-1", .{ .server_name = "studio", .resource_uri = "ui://studio/a.html", .chat_id = "chat-1", .tool_call_id = "call-9" }, "/synthetic/p");
    defer row.destroy();
    row.fetchResource();
    {
        const req = try lastSent(&a, "McpAppFetchResource");
        defer req.deinit();
        const p = req.value.object.get("params").?.object;
        try testing.expectEqualStrings("chat-1", p.get("chatId").?.string);
        try testing.expectEqualStrings("call-9", p.get("toolCallId").?.string);
        try testing.expectEqualStrings("/synthetic/p", p.get("cwd").?.string);
    }
    _ = a.engine.pump();
    // The reply had no payload (the tool ran elsewhere): the panel says so.
    try testing.expect(row.payload_missing);
    try testing.expect(row.tool_input_json == null);

    const listed = try Session.create(&a, "chat-1", .{ .server_name = "studio", .resource_uri = "ui://studio/a.html" }, null);
    defer listed.destroy();
    listed.fetchResource();
    {
        const req = try lastSent(&a, "McpAppFetchResource");
        defer req.deinit();
        const p = req.value.object.get("params").?.object;
        try testing.expect(p.get("chatId") == null);
        try testing.expect(p.get("toolCallId") == null);
    }
    _ = a.engine.pump();
    try testing.expect(!listed.payload_missing);
}

test "the app's tool input and result come from the fetch reply and are bounded" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    const s = try Session.create(&a, "chat-1", .{ .server_name = "studio", .resource_uri = "ui://studio/a.html", .chat_id = "chat-1", .tool_call_id = "call-1" }, null);
    defer s.destroy();
    var cap: Capture = .{ .gpa = testing.allocator };
    defer cap.deinit();
    s.deliver_override = .{ .ctx = &cap, .func = Capture.record };
    var deep: std.ArrayList(u8) = .empty;
    defer deep.deinit(testing.allocator);
    try deep.appendSlice(testing.allocator, "{\"html\":\"<p>a</p>\",\"csp\":{},\"appSessionId\":\"s\",\"toolResult\":{\"content\":[]},\"toolInput\":");
    for (0..300) |_| try deep.append(testing.allocator, '[');
    for (0..300) |_| try deep.append(testing.allocator, ']');
    try deep.append(testing.allocator, '}');
    try applyReply(s, deep.items);
    try testing.expect(s.tool_input_json == null);
    try testing.expect(s.payload_missing);
    try applyReply(s,
        \\{"html":"<p>a</p>","csp":{},"appSessionId":"s2","toolInput":{"lane":"next"},"toolResult":{"content":[{"type":"text","text":"done"}]}}
    );
    try testing.expect(!s.payload_missing);
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","method":"ui/notifications/initialized"}
    );
    try testing.expect(cap.any("\"lane\":\"next\""));
    try testing.expect(cap.any("ui/notifications/tool-result"));
}

test "a fetch refused for a shadowed server or a mismatched row loads nothing and says why" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"McpAppFetchResource":{"$seq":[{"$err":"mcp_app_server_shadowed: The project's .mcp.json points this server at another address."},
        \\  {"$err":"mcp_app_payload_mismatch: The tool row belongs to another server."}]}}
    , .{});
    a.engine.state = .connected;
    const s = try Session.create(&a, "chat-1", .{ .server_name = "studio", .resource_uri = "ui://studio/a.html", .chat_id = "chat-1", .tool_call_id = "call-1" }, null);
    defer s.destroy();
    s.fetchResource();
    _ = a.engine.pump();
    try testing.expectEqual(ErrorKind.shadowed, s.err_kind);
    try testing.expectEqualStrings("The project's .mcp.json points this server at another address.", s.err.?);
    try testing.expect(s.shell_html == null and !s.readyToShow());
    s.fetchResource();
    _ = a.engine.pump();
    try testing.expectEqual(ErrorKind.payload_mismatch, s.err_kind);
    try testing.expect(s.shell_html == null);
}

test "Settings' app list and the app it opens read the same folder's config" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"McpAppList":[{"resourceUri":"ui://board/a.html","title":"Board","toolNames":["show"]}],
        \\ "McpAppFetchResource":{"$err":"held"}}
    , .{});
    a.engine.state = .connected;
    a.openChat("chat-1", null);
    listServerApps(&a, "board", "/synthetic/project");
    _ = a.engine.pump();
    const l = serverApps(&a, "board").?;
    try testing.expectEqual(@as(usize, 1), l.apps.len);
    openListed(&a, "board", 0);
    const b = a.panels.pending_browser orelse return error.NoAppOpened;
    try testing.expectEqualStrings("/synthetic/project", b.mcp_app.?.cwd.?);
    for (a.engine.sent.items) |frame| if (std.mem.indexOf(u8, frame, "McpApp") != null) {
        try testing.expect(std.mem.indexOf(u8, frame, "\"cwd\":\"/synthetic/project\"") != null);
    };
}

test "listing a server's apps again leaves it where it is in the table, however full the table is" {
    // Settings still draws the server's drawer after Try again is pressed.
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    listServerApps(&a, "board", null);
    var buf: [16]u8 = undefined;
    for (0..30) |i| {
        const before = serverApps(&a, "board").?;
        listServerApps(&a, "board", null);
        try testing.expectEqual(before, serverApps(&a, "board").?);
        listServerApps(&a, try std.fmt.bufPrint(&buf, "server-{d}", .{i}), null);
    }
}

test "mcp app display: an app asking for a display mode this host doesn't offer hears the mode it is in" {
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    const s = f.s;
    s.noteGesture();
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":9,"method":"ui/request-display-mode","params":{"mode":"pip"}}
    );
    // Nothing changes, and the reply is a result naming the current mode,
    // not an error (SEP-1865: the host returns the resulting mode).
    try testing.expect(f.a.view.strip.pending == null);
    try testing.expectEqual(host.DisplayMode.inline_mode, s.display_mode);
    var reply = try json.parseFromSlice(json.Value, testing.allocator, f.cap.last(), .{});
    defer reply.deinit();
    try testing.expect(reply.value.object.get("error") == null);
    try testing.expectEqualStrings("inline", reply.value.object.get("result").?.object.get("mode").?.string);
    // A request with no mode at all is still malformed.
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":10,"method":"ui/request-display-mode","params":{}}
    );
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "-32602") != null);
}

test "mcp app display: a server that runs as a local command is named as such, with no remedy that can't help" {
    const msg = "mcp_app_local_command: this server runs as a local command; apps open only from servers reached over HTTP";
    try testing.expectEqual(ErrorKind.local_command, classify(msg));
    try testing.expectEqual(Remedy.none, remedy(.local_command));
    try testing.expect(std.mem.indexOf(u8, headline(.local_command), "command on this computer") != null);
    try testing.expect(std.mem.indexOf(u8, headline(.local_command), "isn't set up") == null);
    // The panel shows the tool's result under it.
    var f: OnScreen = undefined;
    try f.init();
    defer f.deinit();
    f.s.setError(classify(msg), msg);
    try testing.expectEqual(ErrorKind.local_command, f.s.err_kind);
    try testing.expect(showsToolResult(true, false, f.s.err != null));
}

test "mcp app display: where there is no web view the panel says so and shows the tool's result" {
    try testing.expect(webViewAvailable(.macos));
    for ([_]std.Target.Os.Tag{ .windows, .linux }) |os| try testing.expect(!webViewAvailable(os));
    // Without a web view the result shows even once the fetch is done.
    try testing.expect(showsToolResult(false, false, false));
    // With one, only while the app loads or when it failed.
    try testing.expect(!showsToolResult(true, false, false));
    try testing.expect(showsToolResult(true, true, false));
    try testing.expect(showsToolResult(true, false, true));
    try testing.expect(std.mem.indexOf(u8, unsupportedText(true), "tool's result") != null);
    try testing.expect(std.mem.indexOf(u8, unsupportedText(false), "tool's result") == null);
}

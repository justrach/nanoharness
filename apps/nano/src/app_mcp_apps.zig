//! Asynchronous SEP-1865 MCP Apps session coordinator & browser tab integration.
//! Never blocks the UI thread: resource fetches (`McpAppFetchResource`) and app
//! tool invocations (`McpAppCallTool`) dispatch through `a.engine.call`.
//!
//! What an app may do on its own, and what waits for the person:
//! - `tools/call` runs at once for a tool the server marks read-only, or one
//!   the person allowed for this app; any other asks first (Allow once,
//!   Always for this app, Deny). At most `max_in_flight` calls run, and at
//!   most `max_calls_per_window` start in `call_window_ms`.
//! - `ui/message` is a proposal the person inserts or dismisses, only from
//!   the app on screen in the selected chat. Inserting never replaces a draft.
//! - `ui/open-link` and `ui/request-display-mode` need the app on screen and
//!   a press or key in it within `gesture_window_ms`; a link also asks first.
//! - `ui/update-model-context` is answered "not supported": nothing reaches
//!   the model. The text is kept on the session only, never shown as synced.
//! - The account (`hostContext.account`) goes only to a server the person
//!   shared it with in Settings → MCP servers.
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
const saved = @import("saved_view.zig");
const McpAppNative = @import("mcp_app_native.zig").McpAppNative;

pub const max_in_flight: u8 = 4;
pub const max_calls_per_window: usize = 20;
pub const call_window_ms: i64 = 10_000;
pub const gesture_window_ms: i64 = 5_000;
pub const message_interval_ms: i64 = 2_000;
pub const link_interval_ms: i64 = 2_000;
const max_text: usize = 4096;

pub const PartData = struct {
    server_name: []u8,
    resource_uri: []u8,
    tool_name: []u8,
    title: ?[]u8 = null,
    tool_input_json: ?[]u8 = null,
    tool_result_json: ?[]u8 = null,

    /// A synced `mcpApp` part. A payload nested past `host.max_json_depth`
    /// (which `std.json.Stringify` can't write) is dropped, not the part.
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
        errdefer if (title_d) |t| gpa.free(t);

        const input_d = try boundedJson(gpa, o.get("toolInput"));
        errdefer if (input_d) |i| gpa.free(i);
        const result_d = try boundedJson(gpa, o.get("toolResult"));
        errdefer if (result_d) |r| gpa.free(r);

        return .{
            .server_name = srv_d,
            .resource_uri = uri_d,
            .tool_name = tool_d,
            .title = title_d,
            .tool_input_json = input_d,
            .tool_result_json = result_d,
        };
    }

    pub fn deinit(self: *PartData, gpa: Allocator) void {
        gpa.free(self.server_name);
        gpa.free(self.resource_uri);
        gpa.free(self.tool_name);
        if (self.title) |s| gpa.free(s);
        if (self.tool_input_json) |s| gpa.free(s);
        if (self.tool_result_json) |s| gpa.free(s);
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
    tool_input_json: ?[]const u8 = null,
    tool_result_json: ?[]const u8 = null,
    /// The one folder the server's config is read from, for the fetch and
    /// every call (Settings' list used it too). Null: the chat's.
    cwd: ?[]const u8 = null,
    /// The tool row's offline snapshot, offered when the live app fails.
    saved_view: ?saved.View = null,
};

const PendingToolCall = struct {
    session_id: u64,
    rpc_id: host.OwnedRpcId,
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

pub const DeliverHook = struct {
    ctx: *anyopaque,
    func: *const fn (*anyopaque, []const u8) void,
};

pub const ToolCallHook = struct {
    ctx: *anyopaque,
    func: *const fn (*anyopaque, *Session, host.RpcId, []const u8, ?json.Value) void,
};

pub const State = struct {
    next_session_id: u64 = 1,
    sessions: std.AutoHashMapUnmanaged(u64, *Session) = .empty,
    pending_fetches: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    pending_tool_calls: std.AutoHashMapUnmanaged(u64, PendingToolCall) = .empty,
    /// By server name (owned keys).
    server_apps: std.StringHashMapUnmanaged(ServerApps) = .empty,
    teardown_seq: u64 = 1,

    pub fn deinit(s: *State, gpa: Allocator) void {
        s.sessions.deinit(gpa);
        s.pending_fetches.deinit(gpa);
        var pit = s.pending_tool_calls.valueIterator();
        while (pit.next()) |call| {
            var id = call.rpc_id;
            id.deinit(gpa);
        }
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

/// What went wrong, so the panel can say what to do about it.
pub const ErrorKind = enum { none, engine_down, disabled, not_found, signed_out, timeout, network, policy, navigated, other };
pub const Remedy = enum { none, retry, settings, sign_in };

pub fn classify(msg: []const u8) ErrorKind {
    var buf: [256]u8 = undefined;
    const low = std.ascii.lowerString(&buf, msg[0..@min(msg.len, buf.len)]);
    const has = struct {
        fn f(h: []const u8, n: []const u8) bool {
            return std.mem.indexOf(u8, h, n) != null;
        }
    }.f;
    if (has(low, "not connected") or has(low, "disconnected") or has(low, "engine stopped")) return .engine_down;
    if (has(low, "sign in") or has(low, "signed out") or has(low, "not signed") or has(low, "401") or has(low, "unauthorized")) return .signed_out;
    if (has(low, "disabled") or has(low, "switched off")) return .disabled;
    if (has(low, "not found") or has(low, "no mcp server") or has(low, "unknown server") or has(low, "not configured")) return .not_found;
    if (has(low, "timed out") or has(low, "timeout")) return .timeout;
    if (has(low, "mime") or has(low, "too large") or has(low, "ui://") or has(low, "csp") or has(low, "loopback") or has(low, "not allowed") or has(low, "refused to")) return .policy;
    if (has(low, "http 5") or has(low, "connect") or has(low, "dns") or has(low, "network") or has(low, "unreachable")) return .network;
    return .other;
}

/// What happened and what to do, in the panel's words.
pub fn headline(kind: ErrorKind) []const u8 {
    return switch (kind) {
        .none => "",
        .engine_down => "The engine isn't connected. The app loads again when it's back.",
        .disabled => "This server is switched off. Turn it on in Settings → MCP servers.",
        .not_found => "This project's MCP settings don't list this server.",
        .signed_out => "This server signs in with Codegraff, and you're signed out.",
        .timeout => "The server didn't answer in time.",
        .network => "The server couldn't be reached.",
        .policy => "The server's app isn't one Harness can show safely.",
        .navigated => "The app tried to load another page and was stopped. Reload to start it again.",
        .other => "The app couldn't load.",
    };
}

pub fn remedy(kind: ErrorKind) Remedy {
    return switch (kind) {
        .none, .engine_down, .policy => .none,
        .disabled, .not_found => .settings,
        .signed_out => .sign_in,
        .timeout, .network, .navigated, .other => .retry,
    };
}

/// The engine's own words, short: first line, no markup, at most 140 bytes.
pub fn errorDetail(msg: []const u8) []const u8 {
    var end = std.mem.indexOfAny(u8, msg, "\r\n<") orelse msg.len;
    end = @min(end, 140);
    return std.mem.trim(u8, msg[0..end], " :");
}

/// What the app asked for that waits on the person.
pub const Prompt = struct {
    kind: enum { message, link, tool },
    /// The proposed message, the URL, or the tool's name.
    text: []u8,
    rpc_id: ?host.OwnedRpcId = null,
    /// A held `tools/call`'s arguments, stringified (bounded).
    args_json: ?[]u8 = null,

    fn deinit(p: *Prompt, gpa: Allocator) void {
        gpa.free(p.text);
        if (p.rpc_id) |*id| id.deinit(gpa);
        if (p.args_json) |x| gpa.free(x);
    }
};

pub const Answer = enum { accept, always, decline };

/// The app's latest tool call, for the panel's activity line.
pub const Activity = struct {
    state: enum { running, failed, blocked } = .running,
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
    tool_input_json: ?[]u8 = null,
    tool_result_json: ?[]u8 = null,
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
    call_log: [max_calls_per_window]i64 = @splat(0),
    call_next: usize = 0,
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
        const title_d = try gpa.dupe(u8, title_src);
        errdefer gpa.free(title_d);
        const cwd_d: ?[]u8 = if (cwd_opt) |c| (if (c.len > 0) try gpa.dupe(u8, c) else null) else null;
        errdefer if (cwd_d) |c| gpa.free(c);
        const input_d: ?[]u8 = if (spec.tool_input_json) |i| try gpa.dupe(u8, i) else null;
        errdefer if (input_d) |i| gpa.free(i);
        const result_d: ?[]u8 = if (spec.tool_result_json) |r| try gpa.dupe(u8, r) else null;
        errdefer if (result_d) |r| gpa.free(r);

        const default_colors = theme.colors(false);
        s.* = .{
            .id = sid,
            .app = app,
            .parent = parent_d,
            .server_name = server_d,
            .resource_uri = uri_d,
            .tool_name = tool_d,
            .title = title_d,
            .cwd = cwd_d,
            .tool_input_json = input_d,
            .tool_result_json = result_d,
            .saved_view = spec.saved_view,
            .theme_colors = default_colors,
            .last_theme_hash = host.colorFingerprint(default_colors),
        };
        s.last_account_hash = host.accountFingerprint(s.account() orelse .{});
        try app.mcp_apps.sessions.put(gpa, sid, s);
        return s;
    }

    pub fn destroy(s: *Session) void {
        const gpa = s.app.gpa;
        _ = s.app.mcp_apps.sessions.remove(s.id);
        if (s.initialized and s.native != null and !s.frame_navigated) {
            const req_id = s.app.mcp_apps.teardown_seq;
            s.app.mcp_apps.teardown_seq += 1;
            if (host.buildTeardownRequest(gpa, req_id)) |msg| {
                defer gpa.free(msg);
                s.deliver(msg);
            } else |_| {}
        }
        if (s.native) |n| n.destroy();
        s.native = null;

        s.clearFetchedResource();
        s.clearPrompt();
        var git = s.grants.keyIterator();
        while (git.next()) |k| gpa.free(k.*);
        s.grants.deinit(gpa);
        if (s.cwd) |c| gpa.free(c);
        if (s.tool_input_json) |i| gpa.free(i);
        if (s.tool_result_json) |r| gpa.free(r);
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
        if (s.shell_html) |h| gpa.free(h);
        if (s.shell_csp) |c| gpa.free(c);
        freeList(gpa, &s.allowed_app_tools);
        freeList(gpa, &s.read_only_tools);
        freeList(gpa, &s.frame_domains);
        s.shell_html = null;
        s.shell_csp = null;
        s.loaded_into_native = false;
    }

    fn clearPrompt(s: *Session) void {
        if (s.prompt) |*p| p.deinit(s.app.gpa);
        s.prompt = null;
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
        }) catch {
            s.setError(.other, "Couldn't start the app's web view.");
            return;
        };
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
        if (comptime builtin.os.tag != .macos) return;
        if (s.native) |n| n.setZoom(factor);
    }

    pub fn reload(s: *Session) void {
        const gpa = s.app.gpa;
        if (s.initialized and !s.frame_navigated) {
            const req_id = s.app.mcp_apps.teardown_seq;
            s.app.mcp_apps.teardown_seq += 1;
            if (host.buildTeardownRequest(gpa, req_id)) |msg| {
                defer gpa.free(msg);
                s.deliver(msg);
            } else |_| {}
        }
        s.initialized = false;
        s.loaded_into_native = false;
        s.frame_navigated = false;
        s.activity = null;
        if (s.context_note) |cn| gpa.free(cn);
        s.context_note = null;
        s.declinePrompt();
        s.fetchResource();
    }

    /// The display mode follows the side panel's own zoom (the strip's
    /// `expanded`), the one control for it; the app hears when it changes.
    pub fn syncDisplay(s: *Session) void {
        const mode: host.DisplayMode = if (s.visible() and isHostZoomed(s.app)) .fullscreen else .inline_mode;
        if (mode == s.display_mode) return;
        s.display_mode = mode;
        if (s.initialized) s.pushHostContext();
    }

    pub fn syncTheme(s: *Session, k: theme.Colors) void {
        const fp = host.colorFingerprint(k);
        const acct_fp = host.accountFingerprint(s.account() orelse .{});
        s.theme_colors = k;
        if (fp == s.last_theme_hash and acct_fp == s.last_account_hash) return;
        s.last_theme_hash = fp;
        s.last_account_hash = acct_fp;
        if (s.initialized) s.pushHostContext();
    }

    fn pushHostContext(s: *Session) void {
        const msg = host.buildHostContextChangedNotification(s.app.gpa, s.theme_colors, s.display_mode, s.account()) catch return;
        defer s.app.gpa.free(msg);
        s.deliver(msg);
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
        const r = requests.mcpAppFetchResource(s.server_name, s.resource_uri, s.cwd);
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

    fn rateLimited(s: *Session) bool {
        const now = s.app.nowMs();
        const oldest = s.call_log[s.call_next];
        if (oldest != 0 and now - oldest < call_window_ms) return true;
        s.call_log[s.call_next] = now;
        s.call_next = (s.call_next + 1) % max_calls_per_window;
        return false;
    }

    pub fn handleBridgeMessage(s: *Session, raw: []const u8) void {
        const gpa = s.app.gpa;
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

        if (std.mem.eql(u8, msg.method, "ui/initialize")) {
            const id = msg.id orelse return;
            const reply = host.buildInitializeResult(gpa, id, s.theme_colors, s.display_mode, s.account()) catch return;
            defer gpa.free(reply);
            s.deliver(reply);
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
            const mode = if (mode_str) |ms| host.DisplayMode.parse(ms) else null;
            if (mode == null) {
                if (msg.id) |id| s.replyError(id, host.rpc_err_invalid_params, "Unsupported displayMode");
                return;
            }
            if (!s.visible() or !s.recentGesture()) {
                if (msg.id) |id| s.replyError(id, host.rpc_err_not_allowed, "The display mode changes only after a click in the app while it's on screen.");
                return;
            }
            if (mode.? != s.display_mode) zoomHost(s.app, mode.? == .fullscreen);
            s.display_mode = mode.?;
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
        s.dispatchTool(id, name.?, args_val);
    }

    fn dispatchTool(s: *Session, id: host.RpcId, name: []const u8, args_val: ?json.Value) void {
        const gpa = s.app.gpa;
        if (s.tool_call_override) |hook| {
            hook.func(hook.ctx, s, id, name, args_val);
            return;
        }
        if (!s.app.engine.up()) return s.replyError(id, host.rpc_err_failed, "The host couldn't complete the call.");
        var owned_rpc_id = host.OwnedRpcId.dupe(gpa, id) catch return;
        const r = requests.mcpAppCallTool(s.server_name, name, args_val, s.cwd);
        const req_id = s.app.engine.call(r.method, r.params, .of(App, s.app, onToolCallReply)) orelse {
            owned_rpc_id.deinit(gpa);
            return s.replyError(id, host.rpc_err_failed, "The host couldn't complete the call.");
        };
        s.app.mcp_apps.pending_tool_calls.put(gpa, req_id, .{ .session_id = s.id, .rpc_id = owned_rpc_id }) catch {
            owned_rpc_id.deinit(gpa);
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
        if (s.prompt != null) s.answer(.decline);
    }

    /// The person's answer to `s.prompt`.
    pub fn answer(s: *Session, choice: Answer) void {
        const gpa = s.app.gpa;
        var p = s.prompt orelse return;
        s.prompt = null;
        defer p.deinit(gpa);
        const id: ?host.RpcId = if (p.rpc_id) |*r| r.asRef() else null;
        if (choice == .decline) {
            if (p.kind == .tool) s.activity = Activity.set(.blocked, p.text, "was declined");
            if (id) |i| s.replyError(i, host.rpc_err_declined, "The person declined.");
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
                s.dispatchTool(i, p.text, args);
            },
        }
        s.app.redraw();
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

    fn applyResourceResponse(s: *Session, v: json.Value) !void {
        if (v != .object) return error.InvalidResponse;
        const gpa = s.app.gpa;
        const o = v.object;
        const html = switch (o.get("html") orelse return error.InvalidResponse) {
            .string => |st| if (st.len > 0 and st.len <= host.max_html_bytes) st else return error.InvalidResponse,
            else => return error.InvalidResponse,
        };

        var res_domains: std.ArrayList([]const u8) = .empty;
        defer res_domains.deinit(gpa);
        var conn_domains: std.ArrayList([]const u8) = .empty;
        defer conn_domains.deinit(gpa);
        var frame_domains_in: std.ArrayList([]const u8) = .empty;
        defer frame_domains_in.deinit(gpa);

        if (o.get("csp")) |csp_val| if (csp_val == .object) {
            const co = csp_val.object;
            try collectStringSlice(gpa, &res_domains, co.get("resourceDomains"));
            try collectStringSlice(gpa, &conn_domains, co.get("connectDomains"));
            try collectStringSlice(gpa, &frame_domains_in, co.get("frameDomains"));
        };

        const csp: host.Csp = .{
            .resource_domains = res_domains.items,
            .connect_domains = conn_domains.items,
            .frame_domains = frame_domains_in.items,
        };

        const shell = try host.buildHostShellHtml(gpa, html, csp);
        errdefer gpa.free(shell);
        const shell_csp = try host.buildShellHeaderCsp(gpa, csp);
        errdefer gpa.free(shell_csp);

        var owned_frames: std.ArrayList([]u8) = .empty;
        errdefer {
            for (owned_frames.items) |d| gpa.free(d);
            owned_frames.deinit(gpa);
        }
        for (frame_domains_in.items) |d| {
            if (host.validateCspOrigin(d)) try owned_frames.append(gpa, try gpa.dupe(u8, d));
        }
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

        s.clearFetchedResource();
        s.shell_html = shell;
        s.shell_csp = shell_csp;
        s.frame_domains = try owned_frames.toOwnedSlice(gpa);
        s.allowed_app_tools = try owned_tools.toOwnedSlice(gpa);
        s.read_only_tools = try read_only.toOwnedSlice(gpa);
        s.loading = false;
        s.clearError();
        s.loadShellIfReady();
    }
};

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
                s.setError(.policy, "The server's app page was not in the expected shape.");
            };
            a.redraw();
        },
        else => {},
    }
}

fn onToolCallReply(a: *App, id: u64, r: rpc.Reply) void {
    const kv = a.mcp_apps.pending_tool_calls.fetchRemove(id) orelse return;
    var pending = kv.value;
    defer pending.rpc_id.deinit(a.gpa);

    const s = a.mcp_apps.sessions.get(pending.session_id) orelse return;
    if (s.in_flight > 0) s.in_flight -= 1;
    const tool = if (s.activity) |act| act.toolName() else "";
    switch (r) {
        .err => |msg| {
            s.activity = Activity.set(.failed, tool, errorDetail(msg));
            // The engine's words stay in the panel: they can carry URLs and paths.
            s.replyError(pending.rpc_id.asRef(), host.rpc_err_failed, "The host couldn't complete the call.");
        },
        .ok => |v| {
            if (s.in_flight == 0) s.activity = null;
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
    const gop = a.mcp_apps.server_apps.getOrPut(gpa, server) catch return;
    if (!gop.found_existing) {
        gop.key_ptr.* = gpa.dupe(u8, server) catch {
            a.mcp_apps.server_apps.removeByPtr(gop.key_ptr);
            return;
        };
        gop.value_ptr.* = .{};
    } else {
        if (gop.value_ptr.phase == .loading and gop.value_ptr.call != null) return;
        gop.value_ptr.deinit(gpa);
    }
    const l = gop.value_ptr;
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
            l.err = std.fmt.allocPrint(gpa, "{s} {s}", .{ headline(kind), if (kind == .other) errorDetail(msg) else "" }) catch null;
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

pub fn openFromPart(a: *App, parent: []const u8, part: *const PartData, view: ?saved.View) void {
    open(a, parent, .{
        .server_name = part.server_name,
        .resource_uri = part.resource_uri,
        .tool_name = part.tool_name,
        .title = part.title,
        .tool_input_json = part.tool_input_json,
        .tool_result_json = part.tool_result_json,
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

    for (a.panels.tabs.items, 0..) |tab, idx| {
        const existing = tab.browser orelse continue;
        if (tab.kind != .browser) continue;
        const s = existing.mcp_app orelse continue;
        if (!std.mem.eql(u8, s.parent, parent)) continue;
        if (!std.mem.eql(u8, s.server_name, spec.server_name)) continue;
        if (!std.mem.eql(u8, s.resource_uri, spec.resource_uri)) continue;
        a.panels.active = idx;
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
    b.url = a.gpa.dupe(u8, spec.resource_uri) catch {
        b.destroy();
        return;
    };
    b.address.set(b.url);
    // The tab names the app and the server it comes from.
    var tab_buf: [256]u8 = undefined;
    b.title.set(std.fmt.bufPrint(&tab_buf, "{s} · {s}", .{ s.title, s.server_name }) catch s.title);
    b.focus_address = false;
    if (a.panels.pending_browser) |old| old.destroy();
    a.panels.pending_browser = b;
    s.fetchResource();
    a.redraw();
}

// ── tests ────────────────────────────────────────────────────────────

const testing = std.testing;

test "PartData.parse decodes and frees camelCase SEP-1865 doc payloads cleanly" {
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
    try testing.expect(pd.tool_input_json != null);
    try testing.expect(pd.tool_result_json != null);
}

test "a synced mcpApp part nested 300 deep keeps its app and drops the payload" {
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
    try testing.expect(pd.tool_input_json == null);
    try testing.expectEqualStrings("ui://s/a.html", pd.resource_uri);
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

/// A session in a browser tab that is the active one of the open side
/// panel, in the selected chat: what "on screen" means.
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
            .tool_input_json = "{\"node\":\"hero\"}",
            .tool_result_json = "{\"content\":[],\"structuredContent\":{\"ok\":true}}",
        }, null);
        b.mcp_app = f.s;
        try f.a.panels.tabs.append(f.a.panels.gpa, .{ .kind = .browser, .browser = b });
        f.a.panels.active = f.a.panels.tabs.items.len - 1;
        f.a.panels.host_open = true;
        f.cap = .{ .gpa = testing.allocator };
        f.s.deliver_override = .{ .ctx = &f.cap, .func = Capture.record };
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

    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"ui/initialize","params":{}}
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
        \\{"jsonrpc":"2.0","id":7,"method":"ui/message","params":{"role":"user","content":[{"type":"text","text":"Run stage locally in NanoHarness"}]}}
    );
    try testing.expectEqualStrings("", a.composer.text());
    s.answer(.accept);
    try testing.expectEqualStrings("Run stage locally in NanoHarness", a.composer.text());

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
    for (0..max_calls_per_window) |_| s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"ping"}}
    );
    try testing.expectEqual(max_calls_per_window, spy.calls);
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"ping"}}
    );
    try testing.expectEqual(max_calls_per_window, spy.calls);
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "slow down") != null);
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

test "engine errors become a kind with a remedy, and the app gets none of the detail" {
    try testing.expectEqual(ErrorKind.engine_down, classify("disconnected"));
    try testing.expectEqual(ErrorKind.disabled, classify("MCP server 'x' is disabled"));
    try testing.expectEqual(ErrorKind.signed_out, classify("This server requires Sign in with CodeGraff (Settings > Accounts)."));
    try testing.expectEqual(ErrorKind.not_found, classify("MCP server 'x' not found in /synthetic/.mcp.json"));
    try testing.expectEqual(ErrorKind.network, classify("MCP 'resources/read' failed with HTTP 500: <html>"));
    try testing.expectEqual(ErrorKind.timeout, classify("request timed out"));
    try testing.expectEqual(Remedy.sign_in, remedy(.signed_out));
    try testing.expectEqual(Remedy.settings, remedy(.disabled));
    try testing.expectEqual(Remedy.none, remedy(.policy));
    try testing.expectEqualStrings("MCP 'resources/read' failed with HTTP 500", errorDetail("MCP 'resources/read' failed with HTTP 500: <html><body>"));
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

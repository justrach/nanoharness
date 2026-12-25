//! Settings › MCP servers: service cards with live URL logos,
//! tinted brand monogram fallbacks, status filter pills, soft-tinted state
//! chips, and an animated expandable tools drawer with click-to-copy.
const std = @import("std");
const builtin = @import("builtin");
const json = std.json;
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const rpc = @import("rpc.zig");
const workspace = @import("workspace.zig");
const mcp_logos = @import("mcp_logos.zig");
const mcp_apps = @import("app_mcp_apps.zig");
const mcp_add = @import("view_settings_mcp_add.zig");
const mcp_agents = @import("mcp_agents.zig");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

pub const Tool = struct { name: []const u8, description: []const u8 };

/// A server (`McpServerRow`).
pub const Server = struct {
    name: []const u8,
    source: []const u8 = "",
    transport: []const u8 = "",
    origin: []const u8 = "",
    enabled: bool = true,
    state: []const u8 = "",
    problem: ?[]const u8 = null,
    tool_count: usize = 0,
    tools: []Tool = &.{},
    /// The engine's word on whether the server serves MCP apps; null
    /// until an engine reports it (`hasApps`).
    has_apps: ?bool = null,
    /// What graff and the ACP agents get of it (`agents`, the engine's
    /// decisions; mcp_agents.zig words them). Empty from an older engine,
    /// which draws no agent lines.
    agents: []const mcp_agents.Decision = &.{},
};

pub const Filter = enum { all, connected, attention, off };

fn parseServer(a: Allocator, o: json.ObjectMap) ?Server {
    const str = workspace.str;
    var tools: std.ArrayList(Tool) = .empty;
    if (o.get("tools")) |t| if (t == .array) for (t.array.items) |v| if (v == .object) {
        tools.append(a, .{ .name = str(a, v.object, "name") orelse continue, .description = str(a, v.object, "description") orelse "" }) catch {};
    };
    var agents: std.ArrayList(mcp_agents.Decision) = .empty;
    if (o.get("agents")) |ds| if (ds == .array) for (ds.array.items) |v| if (v == .object) {
        agents.append(a, .{
            .agent = str(a, v.object, "agent") orelse continue,
            .decision = str(a, v.object, "decision") orelse continue,
            .reason = str(a, v.object, "reason"),
        }) catch {};
    };
    return .{
        .name = str(a, o, "name") orelse return null,
        .source = str(a, o, "source") orelse "",
        .transport = str(a, o, "transport") orelse "",
        .origin = str(a, o, "origin") orelse "",
        .enabled = if (o.get("enabled")) |v| !(v == .bool and !v.bool) else true,
        .state = str(a, o, "state") orelse "",
        // What went wrong: its detail, else its error.
        .problem = str(a, o, "detail") orelse str(a, o, "error"),
        .tool_count = if (o.get("toolCount")) |v| (if (v == .integer and v.integer > 0) @intCast(v.integer) else 0) else 0,
        .tools = tools.items,
        .has_apps = if (o.get("hasApps")) |v| (if (v == .bool) v.bool else null) else null,
        .agents = agents.items,
    };
}

pub const Servers = workspace.List(Server, parseServer);

/// The page's state, kept between visits as the GPUI app keeps its page.
pub const Mcp = struct {
    phase: enum { idle, loading, recovering, loaded, partial, failed } = .idle,
    servers: Servers,
    failure: std.ArrayList(u8) = .empty,
    /// An action's error, over the list; cleared by a click.
    notice: std.ArrayList(u8) = .empty,
    /// The server an action is running for; "" for Check all.
    busy: ?struct { name: []const u8, call: ?u64 = null } = null,
    open: std.StringHashMapUnmanaged(void) = .empty,
    filter: Filter = .all,
    logos: mcp_logos.Cache = .{},
    copy_feedback: kit.CopyFeedback = .{},
    /// The project (its space id) the last load was for (`McpTarget`);
    /// none for every project, as before the engine was up.
    target: std.ArrayList(u8) = .empty,
    /// Add server's panel, and a row's Remove question
    /// (view_settings_mcp_add.zig).
    add: mcp_add.Panel = .{},
    remove: mcp_add.Remove = .{},

    pub fn init(gpa: Allocator) Mcp {
        return .{ .servers = .init(gpa) };
    }

    pub fn deinit(m: *Mcp, gpa: Allocator) void {
        m.logos.deinit();
        m.servers.deinit();
        m.failure.deinit(gpa);
        m.notice.deinit(gpa);
        m.endAction(gpa);
        m.closeAll(gpa);
        m.open.deinit(gpa);
        m.target.deinit(gpa);
        mcp_add.deinitState(m, gpa);
    }

    fn loading(m: *const Mcp) bool {
        return m.phase == .loading or m.phase == .recovering;
    }

    fn endAction(m: *Mcp, gpa: Allocator) void {
        if (m.busy) |b| gpa.free(b.name);
        m.busy = null;
    }

    fn closeAll(m: *Mcp, gpa: Allocator) void {
        var it = m.open.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        m.open.clearRetainingCapacity();
    }
};

/// A state's words and its dot's colour (`McpServerState`).
pub fn stateLabel(s: []const u8) []const u8 {
    const names = .{
        .{ "ready", "Connected" },       .{ "on_demand", "Starts on first use" }, .{ "connecting", "Connecting" },
        .{ "failed", "Failed" },         .{ "needs_login", "Sign-in required" },  .{ "off", "Off" },
        .{ "opt_in", "Off (optional)" }, .{ "not_started", "Not started" },
    };
    inline for (names) |n| if (std.mem.eql(u8, s, n[0])) return n[1];
    return "Not checked yet";
}

fn stateColor(k: theme.Colors, s: []const u8) ui.Color {
    if (std.mem.eql(u8, s, "ready") or std.mem.eql(u8, s, "on_demand")) return k.success;
    if (std.mem.eql(u8, s, "failed")) return k.danger;
    if (std.mem.eql(u8, s, "off") or std.mem.eql(u8, s, "opt_in") or std.mem.eql(u8, s, "not_started")) return k.muted;
    return k.warning;
}

fn isConnectedState(s: Server) bool {
    return s.enabled and (std.mem.eql(u8, s.state, "ready") or std.mem.eql(u8, s.state, "on_demand"));
}

fn isAttentionState(s: Server) bool {
    return std.mem.eql(u8, s.state, "failed") or std.mem.eql(u8, s.state, "needs_login");
}

fn isOffState(s: Server) bool {
    return !s.enabled or std.mem.eql(u8, s.state, "off") or std.mem.eql(u8, s.state, "opt_in");
}

fn matchesFilter(s: Server, f: Filter) bool {
    return switch (f) {
        .all => true,
        .connected => isConnectedState(s),
        .attention => isAttentionState(s),
        .off => isOffState(s),
    };
}

/// The project the list is for: the one picked for new chats when it was
/// loaded (`McpTarget`, `selected_space_row`); none for every project.
pub fn project(a: *const App) ?workspace.Space {
    return a.findSpace(if (a.mcp.target.items.len > 0) a.mcp.target.items else null);
}

/// A different project lists different servers.
fn retargeted(a: *const App) bool {
    return !std.mem.eql(u8, a.mcp.target.items, a.space orelse "");
}

pub fn load(a: *App, recovering: bool) void {
    const m = &a.mcp;
    m.notice.clearRetainingCapacity();
    // Without the engine there's no list, and the target stays as it was.
    if (a.engine.up() and retargeted(a)) {
        // A pending action belongs to the previous project, even if it
        // completes after the new list has loaded.
        m.endAction(a.gpa);
        m.closeAll(a.gpa);
        mcp_add.retarget(a);
        const target = a.space orelse "";
        m.target.ensureTotalCapacity(a.gpa, target.len) catch {
            fail(a, "Could not load project MCP servers");
            return;
        };
        m.target.clearRetainingCapacity();
        m.target.appendSliceAssumeCapacity(target);
    }
    m.phase = if (recovering) .recovering else .loading;
    const handler: rpc.Handler = .of(App, a, onList);
    const call = if (project(a)) |p|
        a.engine.call("ListMcpServers", .{ .cwd = p.path }, handler)
    else
        a.engine.call("ListMcpServers", rpc.empty, handler);
    if (call == null and m.loading()) onList(a, 0, .{ .err = "Could not send MCP list request" });
}

fn onList(a: *App, _: u64, r: rpc.Reply) void {
    switch (r) {
        .ok => |v| if (a.mcp.servers.replace(v)) |_| {
            a.mcp.phase = .loaded;
            a.mcp.failure.clearRetainingCapacity();
        } else |_| fail(a, "Unexpected reply"),
        .err => |e| fail(a, if (std.mem.eql(u8, e, "not connected")) "Engine not connected" else e),
        else => {},
    }
    a.redraw();
}

fn fail(a: *App, why: []const u8) void {
    a.mcp.phase = if (a.mcp.phase == .recovering) .partial else .failed;
    a.mcp.failure.clearRetainingCapacity();
    a.mcp.failure.appendSlice(a.gpa, why) catch {};
}

fn act(a: *App, action: []const u8, name: ?[]const u8) void {
    const m = &a.mcp;
    if (m.busy != null or m.loading() or retargeted(a)) return;
    m.notice.clearRetainingCapacity();
    m.busy = .{ .name = a.gpa.dupe(u8, name orelse "") catch return };
    const call = if (project(a)) |p|
        a.engine.call("McpServerAction", .{ .action = action, .name = name, .cwd = p.path }, .of(App, a, onAction))
    else
        a.engine.call("McpServerAction", .{ .action = action, .name = name }, .of(App, a, onAction));
    // Failed sends can reply synchronously, clearing busy before call returns.
    if (m.busy) |*b| {
        if (call) |id| b.call = id else onAction(a, 0, .{ .err = "Could not send MCP action" });
    }
}

fn onAction(a: *App, id: u64, r: rpc.Reply) void {
    const m = &a.mcp;
    const busy = m.busy orelse return;
    if (busy.call) |call| if (call != id) return;
    const check_all = busy.name.len == 0;
    m.endAction(a.gpa);
    if (retargeted(a)) return a.redraw();
    switch (r) {
        .ok => |v| if (v != .array) {
            m.notice.appendSlice(a.gpa, "Unexpected reply") catch {};
        } else if (check_all and (m.phase == .failed or m.phase == .partial)) {
            // graff reconnect --all returns only enabled servers. Keep those
            // results, but reload the full list to include switched-off ones.
            m.servers.replace(v) catch {
                m.notice.appendSlice(a.gpa, "Unexpected reply") catch {};
                return a.redraw();
            };
            load(a, true);
        } else merge(a, v) catch {
            m.notice.appendSlice(a.gpa, "Unexpected reply") catch {};
        },
        .err => |e| m.notice.appendSlice(a.gpa, e) catch {},
        else => {},
    }
    a.redraw();
}

/// The servers an action touched, in place by name; new ones after.
pub fn merge(a: *App, reply: json.Value) !void {
    if (a.mcp.phase != .loaded and a.mcp.phase != .partial) return;
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const ar = arena.allocator();
    var rows: json.Array = .init(ar);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (reply.array.items) |v| if (v == .object) if (v.object.get("name")) |n| if (n == .string) seen.put(ar, n.string, {}) catch {};
    for (a.mcp.servers.items) |s| {
        if (seen.contains(s.name)) {
            for (reply.array.items) |v| if (v == .object) if (v.object.get("name")) |n| if (n == .string and std.mem.eql(u8, n.string, s.name)) try rows.append(v);
        } else try rows.append(try asJson(ar, s));
    }
    for (reply.array.items) |v| if (v == .object) if (v.object.get("name")) |n| if (n == .string) {
        var known = false;
        for (a.mcp.servers.items) |s| known = known or std.mem.eql(u8, s.name, n.string);
        if (!known) try rows.append(v);
    };
    try a.mcp.servers.replace(.{ .array = rows });
}

fn asJson(ar: Allocator, s: Server) !json.Value {
    var o: json.ObjectMap = .empty;
    try o.put(ar, "name", .{ .string = s.name });
    try o.put(ar, "source", .{ .string = s.source });
    try o.put(ar, "transport", .{ .string = s.transport });
    try o.put(ar, "origin", .{ .string = s.origin });
    try o.put(ar, "enabled", .{ .bool = s.enabled });
    try o.put(ar, "state", .{ .string = s.state });
    if (s.problem) |p| try o.put(ar, "detail", .{ .string = p });
    try o.put(ar, "toolCount", .{ .integer = @intCast(s.tool_count) });
    if (s.has_apps) |h| try o.put(ar, "hasApps", .{ .bool = h });
    var tools: json.Array = .init(ar);
    for (s.tools) |t| {
        var to: json.ObjectMap = .empty;
        try to.put(ar, "name", .{ .string = t.name });
        try to.put(ar, "description", .{ .string = t.description });
        try tools.append(.{ .object = to });
    }
    try o.put(ar, "tools", .{ .array = tools });
    if (s.agents.len > 0) {
        var agents: json.Array = .init(ar);
        for (s.agents) |d| {
            var ao: json.ObjectMap = .empty;
            try ao.put(ar, "agent", .{ .string = d.agent });
            try ao.put(ar, "decision", .{ .string = d.decision });
            if (d.reason) |r| try ao.put(ar, "reason", .{ .string = r });
            try agents.append(.{ .object = ao });
        }
        try o.put(ar, "agents", .{ .array = agents });
    }
    return .{ .object = o };
}

const phi: f32 = 1.618;

pub fn page(c: *ui.Context, a: *App, k: theme.Colors) void {
    a.mcp.logos.setDataDir(a.settings.dataDir());
    if (a.mcp.phase == .idle or (!a.mcp.loading() and a.engine.up() and retargeted(a))) load(a, false);
    const m = &a.mcp;
    {
        const h = ui.div(c).row().wFull().itemsCenter();
        defer h.end();
        set.header(c, k, "MCP servers", if (m.phase == .loaded and m.servers.items.len > 0) m.servers.items.len else null);
        ui.spacer(c);
        mcp_add.headerButton(c, a, k);
        const checking = if (m.busy) |b| b.name.len == 0 else false;
        const actionable = m.busy == null and !m.loading() and !retargeted(a);
        ui.key(c, "mcp-check-all");
        var b = kit.pressFeedback(ui.div(c).row().px(11).py(7).gap(6).itemsCenter().rounded(8).border(k.border).borderW(1).control());
        b = if (actionable) b.hover(k.ink(0.06)) else b.opacity(0.5);
        defer b.end();
        const hot = b.hovered();
        if (checking and !c.reduced_motion and !a.offscreen and !builtin.is_test) {
            const spin = ui.div(c).row().size(14, 14).center().rotate(@floatCast(@mod(c.time * 4.5, 2.0 * std.math.pi)));
            defer spin.end();
            icons.icon(c, .refresh, 14, k.accent, 0);
            c.frameIn(1.0 / 30.0);
        } else {
            icons.icon(c, .refresh, 14, if (hot and actionable) k.text else k.muted, 0);
        }
        ui.text(c, if (checking) "Checking…" else "Check all", .{ .size = 12, .line_height = 12 * phi, .color = if (hot and actionable) k.text else k.muted });
        if (b.clicked() and actionable) act(a, "reconnect", null);
    }
    pageLines(c, a, k);
    if (m.notice.items.len > 0) if (errorStrip(c, k, m.notice.items)) m.notice.clearRetainingCapacity();
    mcp_add.panel(c, a, k);
    switch (m.phase) {
        .idle, .loading => loadingSkeleton(c, a, k),
        .recovering => {
            set.subtitle(c, k, "Loading the full list…", false);
            if (!retargeted(a) and m.servers.items.len > 0) list(c, a, k);
        },
        .failed, .partial => {
            const partial = m.phase == .partial;
            const message = if (partial)
                c.print("Couldn't load the full list. Only Check all results are available: {s}", .{m.failure.items})
            else
                m.failure.items;
            _ = errorStrip(c, k, message);
            set.space(c, 8);
            {
                var r = kit.pressFeedback(ui.div(c).row().px(10).py(6).rounded(8).border(k.border).borderW(1).control());
                r = if (m.busy == null) r.hover(k.ink(0.06)) else r.opacity(0.5);
                defer r.end();
                ui.text(c, "Retry", .{ .size = 12, .line_height = 12 * phi, .color = k.muted });
                if (r.clicked() and m.busy == null) load(a, partial and !retargeted(a));
            }
            if (partial and m.servers.items.len > 0) list(c, a, k);
        },
        .loaded => if (m.servers.items.len == 0) empty(c, a, k) else list(c, a, k),
    }
}

/// The page's two lines under its title (mcp-agents A9, third visit B1):
/// what the list holds and that each row says which agents use it, then
/// who proposes servers and who gets none. Whole only when the engine says
/// what each agent gets; else (loading, an older engine, another project's
/// list) the first line without its claim, and the rest's room kept as a
/// blank, so the list never moves between loading and loaded (design
/// revision S8, third visit B6).
fn pageLines(c: *ui.Context, a: *const App, k: theme.Colors) void {
    const first_st: ui.TextStyle = .{ .size = 13, .line_height = 13 * phi, .wrap = true, .color = k.muted };
    const second_st: ui.TextStyle = set.st(c, 12, .{ .wrap = true, .color = k.muted });
    const name: ?[]const u8 = if (project(a)) |p| p.name else null;
    const loading = a.mcp.phase == .idle or a.mcp.phase == .loading;
    const reported = !loading and !retargeted(a) and for (a.mcp.servers.items) |s| {
        if (s.agents.len > 0) break true;
    } else false;
    const ar = c.alloc();
    const full = mcp_agents.pageFirst(ar, name, true) catch return;
    if (reported) {
        set.subtitle(c, k, full, false);
        set.space(c, 4);
        const w = ui.div(c).column().w(set.inner_w);
        defer w.end();
        ui.text(c, mcp_agents.page_lines[1], second_st);
        return;
    }
    const bare = mcp_agents.pageFirst(ar, name, false) catch return;
    set.subtitle(c, k, bare, false);
    const tall = struct {
        fn of(cx: *ui.Context, text: []const u8, st: ui.TextStyle) f32 {
            const lines: f32 = @floatFromInt(@max(cx.text.wrapAttributed(text, st, &.{}, set.inner_w).len, 1));
            return lines * st.line_height;
        }
    };
    const kept = tall.of(c, full, first_st) + 4 + tall.of(c, mcp_agents.page_lines[1], second_st) - tall.of(c, bare, first_st);
    if (kept > 0) set.space(c, kept);
}

/// `error_strip`: red-tinted, a warning triangle, the words. True when
/// clicked.
pub fn errorStrip(c: *ui.Context, k: theme.Colors, message: []const u8) bool {
    set.space(c, 16);
    const s = ui.div(c).row().wFull().px(17).py(13).gap(8).rounded(12).border(k.danger.alpha(0.2)).borderW(1).bg(k.danger.alpha(0.06));
    defer s.end();
    {
        const ic = ui.div(c).column().pt(2);
        defer ic.end();
        icons.icon(c, .@"danger-triangle", 16, k.danger_muted.alpha(0.9), 0);
    }
    // Wrapped text needs its width up front: the strip less its border,
    // insets, icon and gap (at zero it took a line a word).
    const w = ui.div(c).column().w(@max(set.inner_w - 2 - 2 * 17 - 16 - 8, 80));
    {
        defer w.end();
        ui.text(c, message, .{ .size = 12.5, .line_height = 12.5 * phi, .wrap = true, .color = k.danger_muted.alpha(0.9) });
    }
    return s.clicked();
}

fn loadingSkeleton(c: *ui.Context, a: *const App, k: theme.Colors) void {
    set.space(c, 16);
    const col = ui.div(c).column().wFull().gap(10);
    defer col.end();
    const pulse: f32 = if (c.reduced_motion or a.offscreen or builtin.is_test)
        0.55
    else blk: {
        c.frameIn(1.0 / 24.0);
        break :blk 0.4 + 0.35 * @as(f32, @floatCast(0.5 - 0.5 * @cos(c.time * 3.0)));
    };
    const fill = k.ink(if (k.dark) 0.038 else 0.025);
    const edge_col = if (k.dark) k.border else @import("view_panel_chrome.zig").zenEdge(k);
    for (0..3) |ix| {
        ui.key(c, c.print("mcp-skel-{d}", .{ix}));
        const cd = ui.div(c).row().wFull().px(18).py(14).gap(14).itemsCenter().rounded(12).border(edge_col).borderW(1).bg(fill).opacity(pulse);
        defer cd.end();
        _ = c.leaf(.{ .width = .{ .px = 36 }, .height = .{ .px = 36 }, .radius = 9, .background = k.ink(0.06) }, .none, null);
        const lines = ui.div(c).column().gap(6).grow();
        defer lines.end();
        _ = c.leaf(.{ .width = .{ .px = 140 - @as(f32, @floatFromInt(ix * 18)) }, .height = .{ .px = 12 }, .radius = 4, .background = k.ink(0.07) }, .none, null);
        _ = c.leaf(.{ .width = .{ .px = 220 - @as(f32, @floatFromInt(ix * 24)) }, .height = .{ .px = 10 }, .radius = 4, .background = k.ink(0.045) }, .none, null);
    }
}

fn empty(c: *ui.Context, a: *App, k: theme.Colors) void {
    // The panel open above is the way in; nothing else to offer.
    if (a.mcp.add.open) return;
    set.space(c, 28);
    const fill = k.ink(if (k.dark) 0.038 else 0.025);
    const edge_col = if (k.dark) k.border else @import("view_panel_chrome.zig").zenEdge(k);
    const e = ui.div(c).column().wFull().py(44).px(24).itemsCenter().rounded(12).border(edge_col).borderW(1).bg(fill);
    defer e.end();
    const disc = ui.div(c).row().size(44, 44).center().rounded(12).bg(k.ink(if (k.dark) 0.05 else 0.035)).border(k.border).borderW(1);
    {
        defer disc.end();
        icons.icon(c, .@"remote-server", 22, k.muted.alpha(0.55), 0);
    }
    set.space(c, 12);
    ui.text(c, "No MCP servers configured", .{ .size = 14, .line_height = 14 * phi, .weight = .medium, .color = k.text.alpha(0.85) });
    set.space(c, 4);
    ui.text(c, "Add one by pasting its URL, the command that starts it, or its JSON settings.", .{ .size = 12, .line_height = 12 * phi, .color = k.muted.alpha(0.7) });
    set.space(c, 14);
    mcp_add.emptyButton(c, a, k);
}

fn list(c: *ui.Context, a: *App, k: theme.Colors) void {
    const items = a.mcp.servers.items;
    var connected_n: usize = 0;
    var attention_n: usize = 0;
    var off_n: usize = 0;
    for (items) |s| {
        if (isConnectedState(s)) connected_n += 1;
        if (isAttentionState(s)) attention_n += 1;
        if (isOffState(s)) off_n += 1;
    }
    // Keep active filter valid if counts change after an action.
    if ((a.mcp.filter == .connected and connected_n == 0) or
        (a.mcp.filter == .attention and attention_n == 0) or
        (a.mcp.filter == .off and off_n == 0))
    {
        a.mcp.filter = .all;
    }
    // The tools of the rows shown (third visit, B7), and the one layout
    // every row shown takes at this width (B2).
    var total_tools: usize = 0;
    var compact = false;
    for (items) |s| if (matchesFilter(s, a.mcp.filter)) {
        total_tools += s.tool_count;
        compact = compact or needsCompact(c, a, s);
    };

    set.space(c, 14);
    {
        const bar = ui.div(c).row().wFull().itemsCenter().gap(6);
        defer bar.end();
        filterPill(c, a, k, .all, "All", items.len);
        if (connected_n > 0) filterPill(c, a, k, .connected, "Connected", connected_n);
        if (attention_n > 0) filterPill(c, a, k, .attention, "Needs attention", attention_n);
        if (off_n > 0) filterPill(c, a, k, .off, "Off", off_n);
        ui.spacer(c);
        if (total_tools > 0) {
            ui.text(c, c.print("{d} {s}", .{ total_tools, if (total_tools == 1) "tool" else "tools" }), .{ .size = 11.5, .line_height = 11.5 * phi, .tabular = true, .color = k.muted.alpha(0.65) });
        }
    }

    set.space(c, 12);
    const col = ui.div(c).column().wFull().gap(10);
    defer col.end();
    var shown_ix: usize = 0;
    for (items) |s| {
        if (!matchesFilter(s, a.mcp.filter)) continue;
        ui.key(c, s.name);
        server(c, a, k, s, shown_ix, compact);
        shown_ix += 1;
    }
}

fn filterPill(c: *ui.Context, a: *App, k: theme.Colors, target: Filter, label: []const u8, count: usize) void {
    const active = a.mcp.filter == target;
    ui.key(c, @tagName(target));
    var p = kit.pressFeedback(ui.div(c).row().px(10).py(5).gap(6).itemsCenter().roundedFull()
        .bg(if (active) k.selected else k.ink(if (k.dark) 0.03 else 0.02))
        .border(if (active) k.border_strong else k.border)
        .borderW(1)
        .hover(if (active) k.selected else k.hover)
        .control());
    defer p.end();
    const hot = p.hovered();
    ui.text(c, label, .{
        .size = 11.5,
        .line_height = 11.5 * phi,
        .weight = if (active) .medium else .regular,
        .color = if (active or hot) k.text else k.muted,
    });
    ui.text(c, c.print("{d}", .{count}), .{
        .size = 11,
        .line_height = 11 * phi,
        .tabular = true,
        .color = if (active) k.text.alpha(0.75) else k.muted.alpha(0.55),
    });
    if (p.clicked()) {
        a.mcp.filter = target;
        a.redraw();
    }
}

/// The width a row's words get beside its buttons: Reconnect whole, or
/// its icon alone (`compact`).
fn wordsWidth(c: *ui.Context, a: *const App, s: Server, compact: bool) f32 {
    const m = &a.mcp;
    const busy = if (m.busy) |b| (b.name.len == 0 and s.enabled) or std.mem.eql(u8, b.name, s.name) else false;
    // The switch, the disclosure (a 32 pt target) and their gaps.
    var trailing: f32 = 14 + 40 + 10 + 32;
    if (std.mem.eql(u8, s.state, "needs_login")) trailing += 14 + if (compact) icon_button_w else buttonW(c, if (busy) "Signing in…" else "Sign in");
    if (s.enabled) trailing += 14 + if (compact) icon_button_w else buttonW(c, if (busy) "Connecting…" else "Reconnect");
    return @max(set.inner_w - 2 - 2 * 18 - 36 - 14 - trailing, 80);
}

const icon_button_w: f32 = 32;
/// A host is never cut to fewer characters than this (third visit, B2).
const host_keep = 8;
/// Nor a name to less than this width, while a host still gives.
const name_keep: f32 = 120;

const name_style: ui.TextStyle = .{ .size = 13, .line_height = 13 * phi, .weight = .medium, .truncate = .ellipsis };

/// The host a row shows on its first line: the origin's, or "stdio".
fn rowHost(s: Server) ?[]const u8 {
    return mcp_logos.extractHost(s.origin) orelse if (std.mem.eql(u8, s.transport, "stdio")) "stdio" else null;
}

/// The least width of a host badge: its first `host_keep` characters and
/// "…", or the whole host if that is shorter.
fn hostMinW(c: *ui.Context, host: []const u8) f32 {
    if (host.len <= host_keep) return domainBadgeW(c, host);
    var end: usize = host_keep;
    while (end < host.len and !std.unicode.utf8ValidateSlice(host[0..end])) end += 1;
    return domainBadgeW(c, c.print("{s}…", .{host[0..end]}));
}

/// Whether, with its buttons whole, row `s` can't keep its name's first
/// `name_keep`, its scope pill and `host_keep` characters of its host on
/// its first line: then Reconnect and Sign in are their icons alone
/// (third visit, B2).
fn needsCompact(c: *ui.Context, a: *const App, s: Server) bool {
    if (!s.enabled) return false;
    const room = wordsWidth(c, a, s, false);
    const source_w: f32 = if (s.source.len > 0) 7 + badgeW(c, s.source) else 0;
    const host_w: f32 = if (rowHost(s)) |h| 7 + hostMinW(c, h) else 0;
    const name_full = @ceil(c.text.width(s.name, name_style));
    return @min(name_full, name_keep) + source_w + host_w > room;
}

fn server(c: *ui.Context, a: *App, k: theme.Colors, s: Server, ix: usize, compact: bool) void {
    const m = &a.mcp;
    const actionable = m.busy == null and !m.loading() and !retargeted(a);
    const busy = if (m.busy) |b| (b.name.len == 0 and s.enabled) or std.mem.eql(u8, b.name, s.name) else false;
    const open = m.open.contains(s.name);
    const fill = if (k.frosted) k.card else k.ink(if (k.dark) 0.038 else 0.025);
    const edge_col = if (k.dark) k.border else @import("view_panel_chrome.zig").zenEdge(k);

    const enter = ui.motion.springFrame(c, .fast, .{
        .initial = .{ .opacity = 0, .y = 6 },
        .target = .{ .opacity = 1, .y = 0 },
        .delay = ui.motion.stagger(@min(ix, 6), 0.02),
    });

    const box = ui.div(c).column().wFull().rounded(12).border(edge_col).borderW(1).bg(fill).clip().motion(enter);
    defer box.end();

    // The row: its main line (the tile, the words, the buttons), then the
    // "Used by" line, under the words and as wide as the row, so it reads
    // on one line beside buttons that leave the words little room.
    const r = ui.div(c).column().wFull().px(18).py(14).hover(k.hover);
    const top = ui.div(c).row().wFull().gap(14).itemsCenter();
    {
        defer top.end();
        logoTile(c, a, k, s);
        // Wrapped text needs its width up front: the row less its edge,
        // insets, tile, trailing buttons, toggle, disclosure, and gaps.
        const sign_in = std.mem.eql(u8, s.state, "needs_login");
        const words_w = wordsWidth(c, a, s, compact);
        const words = ui.div(c).column().w(words_w);
        {
            defer words.end();
            // One rule for every row (third visit, B2): the name, the scope
            // pill and the host (or "stdio") on the first line. A long host
            // is cut with "…" first, to no fewer than 8 characters; then the
            // name. The pill never gives; Reconnect shrinks to its icon
            // before either would (`needsCompact`).
            const name_st = set.st(c, 13, .{ .weight = .medium, .color = k.text, .truncate = .ellipsis });
            const real_host = mcp_logos.extractHost(s.origin);
            const host = rowHost(s);
            {
                const t = ui.div(c).row().wFull().gap(7).itemsCenter();
                defer t.end();
                const source_w: f32 = if (s.source.len > 0) 7 + badgeW(c, s.source) else 0;
                const room = words_w - source_w;
                const host_full: f32 = if (host) |h| 7 + domainBadgeW(c, h) else 0;
                const host_min: f32 = if (host) |h| 7 + hostMinW(c, h) else 0;
                const name_full = @ceil(c.text.width(s.name, name_st));
                var name_w = name_full;
                var host_w = host_full;
                if (name_full + host_full > room) {
                    // The host gives first, down to its least; then the name.
                    host_w = @min(@max(room - name_full, host_min), host_full);
                    name_w = @min(name_full, room - host_w);
                }
                {
                    const n = ui.div(c).row().w(@max(name_w, 24));
                    defer n.end();
                    ui.text(c, s.name, name_st);
                }
                if (s.source.len > 0) badge(c, k, s.source);
                if (host) |h| domainBadgeCut(c, k, h, host_w - 7);
            }
            set.space(c, 4);
            // The tool count and a command (or a host that left the
            // name's line) beside the state when they have the room, else
            // on a line of their own under it.
            const origin: ?[]const u8 = if (real_host != null) null else if (s.origin.len > 0) s.origin else null;
            const origin_st = set.st(c, 12, .{ .mono = true, .truncate = .ellipsis, .color = k.muted });
            const dot_st = set.st(c, 12, .{ .color = k.muted.alpha(0.3) });
            const count_st = set.st(c, 12, .{ .color = k.muted, .tabular = true });
            const tools_words = if (s.tool_count > 0) c.print("{d} {s}", .{ s.tool_count, if (s.tool_count == 1) "tool" else "tools" }) else "";
            const sep_w = 2 * 7 + c.text.width("·", dot_st);
            var beside = words_w - chipW(c, s.state);
            const tools_beside = tools_words.len == 0 or sep_w + c.text.width(tools_words, count_st) <= beside;
            if (tools_words.len > 0 and tools_beside) beside -= sep_w + c.text.width(tools_words, count_st);
            beside -= sep_w;
            const origin_beside = origin == null or (tools_beside and (beside >= 140 or c.text.width(origin.?, origin_st) <= beside));
            {
                const meta = ui.div(c).row().wFull().gap(7).itemsCenter();
                defer meta.end();
                statusChip(c, a, k, s.state, busy);
                if (tools_words.len > 0 and tools_beside) {
                    ui.text(c, "·", dot_st);
                    ui.text(c, tools_words, count_st);
                }
                if (origin) |o| if (origin_beside) {
                    ui.text(c, "·", dot_st);
                    ui.text(c, o, origin_st);
                };
            }
            if (!tools_beside or !origin_beside) {
                set.space(c, 2);
                const line = ui.div(c).row().wFull().gap(7).itemsCenter();
                defer line.end();
                if (!tools_beside) ui.text(c, tools_words, count_st);
                if (origin) |o| if (!origin_beside) {
                    if (!tools_beside) ui.text(c, "·", dot_st);
                    ui.text(c, o, origin_st);
                };
            }
            if (s.problem) |p| {
                set.space(c, 4);
                ui.text(c, p, .{ .size = 12, .line_height = 12 * phi, .wrap = true, .color = k.danger_muted.alpha(0.95) });
            }
        }
        // No Apps button (third visit, B9; DESIGN rule 3): the drawer lists
        // the server's apps as it opens, and "Look for apps" stays there.
        if (sign_in) {
            ui.key(c, "mcp-signin");
            const pressed = if (compact)
                accentIconButton(c, k, .@"key-minimalistic", c.print("Sign in to {s}", .{s.name}), !actionable)
            else
                accentButton(c, k, .@"key-minimalistic", if (busy) "Signing in…" else "Sign in", !actionable);
            if (pressed and actionable) act(a, "login", s.name);
        }
        if (s.enabled) {
            ui.key(c, "mcp-reconnect");
            const pressed = if (compact)
                iconButton(c, k, .restart, c.print("Reconnect {s}", .{s.name}), !actionable)
            else
                buttonTip(c, k, .restart, if (busy) "Connecting…" else "Reconnect", !actionable, mcp_agents.reconnect_tip);
            if (pressed and actionable) act(a, "reconnect", s.name);
        }
        if (set.toggle(c, k, s.enabled, actionable)) act(a, if (s.enabled) "disable" else "enable", s.name);

        // Rotating disclosure chevron: a control of its own (a 32 pt
        // target), so the drawer opens by keyboard too (third visit, B9).
        ui.key(c, "mcp-chevron");
        const disc = ui.div(c).row().size(32, 32).center().rounded(8).control();
        if (@import("control_behavior.zig").activate(c, disc, k, c.print("Show {s}'s details", .{s.name}), true, open)) openOrClose(a, s, actionable);
        {
            defer disc.end();
            const chev_rot = ui.motion.springNumber(c, "chev-rot", if (open) std.math.pi / 2.0 else 0.0, .spatial, .fast);
            const chev = ui.div(c).row().size(18, 18).center().rotate(chev_rot);
            defer chev.end();
            icons.icon(c, .@"alt-arrow-right", 13, if (r.hovered() or open) k.text.alpha(0.8) else k.muted.alpha(0.55), 0);
        }
    }
    // Which agents use it (none for an off server), 4 px under the main
    // line, from the words' edge, in the muted colour at full strength
    // (4.5:1 on the card in both themes).
    if (s.enabled) if (mcp_agents.usedByFor(c.alloc(), s.name, s.agents, s.state) catch null) |used| {
        set.space(c, 4);
        _ = c.leaf(.{ .width = .fill, .padding = .{ .left = 36 + 14 } }, .{ .text = .{ .str = used, .style = set.st(c, 12, .{ .wrap = true, .color = k.muted }), .color = k.muted } }, null);
    };
    r.end();
    if (r.clicked()) openOrClose(a, s, actionable);
    if (!open) return;

    // Hairline divider + recessed smoothly-entering tools drawer.
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border.alpha(0.65) }, .none, null);
    ui.key(c, "mcp-drawer");
    const drawer_enter = ui.motion.springFrame(c, .fast, .{
        .initial = .{ .opacity = 0, .y = -4 },
        .target = .{ .opacity = 1, .y = 0 },
    });
    // The drawer's buttons take the strong edge, so they stand out from
    // its darker fill as the row's do from the row (third visit, B3).
    var dk = k;
    dk.border = k.border_strong;
    const tools = ui.div(c).column().wFull().pl(68).pr(18).pt(10).pb(12).gap(4)
        // Darker than its row in both themes, so it recedes (third visit,
        // B3): Dark darkens rather than lightens.
        .bg(if (k.dark) ui.Color{ .a = 0.16 } else k.ink(0.016))
        .motion(drawer_enter);
    defer tools.end();
    // Last in the drawer, after whatever the tools part draws: where it's
    // saved, and Remove.
    defer mcp_add.removeRow(c, a, dk, s, actionable);
    // First, under the row's "Used by" line it explains: why each other
    // agent doesn't get it.
    if (otherAgents(c, a, k, s)) set.space(c, 4);
    if (mayHaveApps(s)) appsSection(c, a, dk, s, actionable);
    if (s.tools.len == 0) {
        // Reconnecting a server that failed fails the same way; its row says why.
        if (std.mem.eql(u8, s.state, "failed")) return;
        ui.text(c, "No tools known yet. Reconnect lists them.", .{ .size = 12, .line_height = 12 * phi, .color = k.muted.alpha(0.65) });
        return;
    }
    {
        const hdr = ui.div(c).row().wFull().pb(4).itemsCenter().gap(6);
        defer hdr.end();
        // The muted colour at full strength: 4.5:1 (third visit, B4).
        ui.text(c, "Available tools", .{ .size = 11, .line_height = 11 * phi, .weight = .medium, .color = k.muted });
        ui.text(c, c.print("({d})", .{s.tools.len}), .{ .size = 11, .line_height = 11 * phi, .tabular = true, .color = k.muted.alpha(0.5) });
    }
    for (s.tools, 0..) |t, t_ix| {
        ui.key(c, c.print("tool-{d}", .{t_ix}));
        const row = ui.div(c).row().wFull().px(8).py(5).gap(8).itemsCenter().rounded(7).hover(k.hover).control();
        defer row.end();
        const rid = row.id();
        const copied = a.mcp.copy_feedback.shown(c, rid);
        _ = c.leaf(.{ .width = .{ .px = 4 }, .height = .{ .px = 4 }, .radius = 2, .background = if (copied) k.success else k.accent.alpha(0.6) }, .none, null);
        ui.text(c, t.name, .{ .size = 12, .line_height = 12 * phi, .mono = true, .color = k.text });
        const d = ui.div(c).row().grow().w(0).clip();
        {
            defer d.end();
            ui.text(c, t.description, .{ .size = 12, .line_height = 12 * phi, .color = k.muted.alpha(0.75) });
        }
        if (copied or row.hovered()) {
            icons.icon(c, if (copied) .check else .copy, 12, if (copied) k.success else k.muted.alpha(0.65), 0);
        }
        if (row.clicked()) {
            c.clipboard.write(c.clipboard.ctx, t.name);
            a.mcp.copy_feedback.confirm(c, rid);
        }
    }
}

/// A drawer's "Other agents": why each agent that doesn't get the server
/// doesn't, under a heading drawn as "Available tools" is, the first line
/// 8 px under it; an agent's own sign-in command on a line of its own, in
/// the mono face, copied by a click (design revision S4, M3).
fn otherAgents(c: *ui.Context, a: *App, k: theme.Colors, s: Server) bool {
    const lines = mcp_agents.withheldLines(c.alloc(), s.name, s.agents) catch &.{};
    if (lines.len == 0) return false;
    {
        const hdr = ui.div(c).row().wFull().pb(4).itemsCenter();
        defer hdr.end();
        ui.text(c, mcp_agents.other_agents, .{ .size = 11, .line_height = 11 * phi, .weight = .medium, .color = k.muted });
    }
    for (lines, 0..) |line, i| {
        if (line.commands.len == 0) {
            ui.text(c, line.text, set.st(c, 12, .{ .wrap = true, .color = k.muted }));
            continue;
        }
        // The sentence and its commands read as one: 2 px apart, and the
        // next line 12 px below. The chips stand 4 px apart in a row; where
        // they don't fit, one under another, 8 px apart, so their 32 pt
        // targets don't overlap (third visit, B5).
        ui.key(c, c.print("mcp-command-{d}", .{i}));
        const pair = ui.div(c).column().wFull().gap(2).pb(if (i + 1 < lines.len) 8 else 0);
        defer pair.end();
        ui.text(c, line.text, set.st(c, 12, .{ .wrap = true, .color = k.muted }));
        var row_w: f32 = 0;
        for (line.commands, 0..) |cmd, j| row_w += commandChipW(c, cmd) + if (j > 0) @as(f32, 4) else 0;
        const across = row_w <= set.inner_w - 2 - 68 - 18;
        const chips = if (across) ui.div(c).row().gap(4) else ui.div(c).column().gap(8);
        defer chips.end();
        for (line.commands) |cmd| commandChip(c, a, k, cmd);
    }
    return true;
}

const chip_cmd_st: ui.TextStyle = .{ .size = 12, .line_height = 18, .mono = true };

fn commandChipW(c: *ui.Context, cmd: []const u8) f32 {
    return 2 * 8 + @ceil(c.text.width(cmd, chip_cmd_st)) + 8 + 12;
}

/// An agent's own command, to copy and run in a terminal: mono, on a quiet
/// 24 pt chip, copied whole by a click with the tool rows' feedback. Its
/// target is 32 pt tall: 4 pt more above and below the chip, taken back by
/// an equal offset, so the chip and its words sit where they did (third
/// visit, B5).
fn commandChip(c: *ui.Context, a: *App, k: theme.Colors, cmd: []const u8) void {
    const slot = ui.div(c).row().h(24);
    defer slot.end();
    const b = kit.pressFeedback(ui.div(c).row().h(32).py(4).offset(0, -4).control());
    const clicked = @import("control_behavior.zig").activate(c, b, k, c.print("Copy {s}", .{cmd}), true, false);
    defer b.end();
    const copied = a.mcp.copy_feedback.shown(c, b.id());
    const chip = ui.div(c).row().px(8).py(3).gap(8).itemsCenter().rounded(6)
        .bg(if (b.hovered()) k.ink(if (k.dark) 0.1 else 0.075) else k.ink(if (k.dark) 0.06 else 0.045));
    defer chip.end();
    ui.text(c, cmd, .{ .size = 12, .line_height = 18, .mono = true, .color = k.text });
    icons.icon(c, if (copied) .check else .copy, 12, if (copied) k.success else k.muted, 0);
    if (clicked) {
        c.clipboard.write(c.clipboard.ctx, cmd);
        a.mcp.copy_feedback.confirm(c, b.id());
    }
}

/// An HTTP server that is on and signed in may have apps: until the engine
/// reports `hasApps`, every such server offers to look; once it says, only
/// those with apps do. A listed server with none stops offering.
fn mayHaveApps(s: Server) bool {
    if (!s.enabled or !std.mem.eql(u8, s.transport, "http")) return false;
    if (std.mem.eql(u8, s.state, "needs_login") or std.mem.eql(u8, s.state, "failed")) return false;
    return s.has_apps orelse true;
}

/// Opens or closes row `s`'s drawer; opening it lists the server's apps
/// (once, or again after a failure) when it may have some, as the row's
/// Apps button did before the drawer took its place (third visit, B9).
fn openOrClose(a: *App, s: Server, actionable: bool) void {
    toggleOpen(a, s.name);
    if (a.mcp.open.contains(s.name) and actionable and mayHaveApps(s)) {
        const listed = mcp_apps.serverApps(a, s.name);
        if (listed == null or listed.?.phase == .failed) mcp_apps.listServerApps(a, s.name, if (project(a)) |p| p.path else null);
    }
    a.redraw();
}

/// The drawer's apps: listed with the folder this page reads the server's
/// config from, each opening beside the selected chat with that same one.
fn appsSection(c: *ui.Context, a: *App, k: theme.Colors, s: Server, actionable: bool) void {
    ui.key(c, "mcp-apps-section");
    const sec = ui.div(c).column().wFull().pb(10).gap(4);
    defer sec.end();
    {
        const hdr = ui.div(c).row().wFull().pb(2).itemsCenter().gap(6);
        defer hdr.end();
        ui.text(c, "Apps", .{ .size = 11, .line_height = 11 * phi, .weight = .medium, .color = k.muted.alpha(0.7) });
    }
    const words_w = @max(set.inner_w - 2 - 68 - 18 - 16, 120);
    const listed = mcp_apps.serverApps(a, s.name) orelse {
        if (button(c, k, .widget, "Look for apps", !actionable) and actionable) mcp_apps.listServerApps(a, s.name, if (project(a)) |p| p.path else null);
        return;
    };
    switch (listed.phase) {
        .loading => ui.text(c, "Looking for apps…", .{ .size = 12, .line_height = 12 * phi, .color = k.muted.alpha(0.75) }),
        .failed => {
            const w = ui.div(c).column().w(words_w);
            {
                defer w.end();
                ui.text(c, listed.err orelse "Couldn't list this server's apps.", .{ .size = 12, .line_height = 12 * phi, .wrap = true, .color = k.danger_muted.alpha(0.95) });
            }
            ui.key(c, "mcp-apps-retry");
            if (button(c, k, .restart, "Try again", !actionable) and actionable) mcp_apps.listServerApps(a, s.name, if (project(a)) |p| p.path else null);
        },
        .loaded => if (listed.apps.len == 0) {
            ui.text(c, "This server has no apps.", .{ .size = 12, .line_height = 12 * phi, .color = k.muted.alpha(0.75) });
        } else for (listed.apps, 0..) |app, i| {
            ui.key(c, c.print("mcp-app-{d}", .{i}));
            const row = ui.div(c).row().wFull().px(8).py(4).gap(10).itemsCenter().rounded(7).hover(k.hover);
            defer row.end();
            const names = ui.div(c).column().grow().w(0).gap(1).clip();
            {
                defer names.end();
                ui.text(c, app.title orelse app.resource_uri, .{ .size = 12, .line_height = 12 * phi, .weight = .medium, .color = k.text });
                if (app.title != null) ui.text(c, app.resource_uri, .{ .size = 11, .line_height = 11 * phi, .mono = true, .color = k.muted.alpha(0.7) });
            }
            const app_name = app.title orelse app.resource_uri;
            const tip = c.print("Open {s} beside the selected chat", .{app_name});
            if (buttonNamed(c, k, .widget, "Open", c.print("Open {s}", .{app_name}), false, tip)) mcp_apps.openListed(a, s.name, i);
        },
    }
    if (listed.open_err) |why| ui.text(c, why, .{ .size = 12, .line_height = 12 * phi, .color = k.danger_muted.alpha(0.95) });
    // What an app may see of the person: nothing unless shared here.
    ui.key(c, "mcp-apps-share");
    const share = ui.div(c).row().wFull().pt(6).gap(10).itemsCenter();
    defer share.end();
    const shared = mcp_apps.accountShared(a, s.name);
    const words = ui.div(c).column().w(@max(words_w - 50, 100)).gap(1);
    {
        defer words.end();
        ui.text(c, "Share your account with its apps", .{ .size = 12, .line_height = 12 * phi, .color = k.text });
        ui.text(c, "Apps then see your graff and CodeGraff emails and the chat's agent and model.", .{ .size = 11.5, .line_height = 11.5 * phi, .wrap = true, .color = k.muted.alpha(0.75) });
    }
    ui.spacer(c);
    if (set.toggle(c, k, shared, true)) mcp_apps.setAccountShared(a, s.name, !shared);
}

/// A server's logo (main's `mcp_logos` cache) or its tinted monogram,
/// `size` points square: the MCP app panel's header names its server so.
pub fn serverMark(c: *ui.Context, a: *App, k: theme.Colors, name: []const u8, size: f32) void {
    const live_net = logoNetwork(a.offscreen, builtin.is_test, a.env);
    for (a.mcp.servers.items) |s| if (std.mem.eql(u8, s.name, name) and s.origin.len > 0) {
        if (a.mcp.logos.get(a.io, s.origin, live_net)) |entry| if (entry.status.load(.acquire) == .ready) {
            const box = ui.div(c).row().size(size, size).center().rounded(size / 4).bg(k.ink(if (k.dark) 0.055 else 0.03));
            defer box.end();
            const inner = size * 0.7;
            const raw = entry.drawBytes();
            const drew = switch (entry.format) {
                .svg => ui.svg(c, .{ .key = c.print("mcp-mark-svg:{x}", .{entry.hash}), .bytes = raw, .size = inner }),
                .raster => ui.image(c, .{ .key = c.print("mcp-mark-img:{x}", .{entry.hash}), .source = .{ .encoded = raw }, .box = .{ .w = inner, .h = inner }, .radius = 2 }),
            };
            if (drew) return;
        };
        break;
    };
    const hue = mcp_logos.hueForName(name, k.dark);
    const box = ui.div(c).row().size(size, size).center().rounded(size / 4).bg(hue.alpha(if (k.dark) 0.16 else 0.12));
    defer box.end();
    const initial = firstUpper(c, name);
    if (initial.len > 0) ui.text(c, initial, .{ .size = size * 0.55, .weight = .semibold, .color = hue });
}

/// Whether a server's logo may be fetched. The candidates include the server's
/// own origin and a third-party favicon service, so DO_NOT_TRACK and
/// HARNESS_OFFLINE keep the monogram (and any logo already cached on disk).
pub fn logoNetwork(offscreen: bool, is_test: bool, env: ?*const std.process.Environ.Map) bool {
    return !offscreen and !is_test and @import("privacy.zig").backgroundNetworkAllowed(env);
}

fn logoTile(c: *ui.Context, a: *App, k: theme.Colors, s: Server) void {
    const live_net = logoNetwork(a.offscreen, builtin.is_test, a.env);
    if (s.origin.len > 0) {
        if (a.mcp.logos.get(a.io, s.origin, live_net)) |entry| {
            switch (entry.status.load(.acquire)) {
                .ready => {
                    const tile_bg = k.ink(if (k.dark) 0.055 else 0.03);
                    const box = ui.div(c).row().size(36, 36).center().rounded(9).bg(tile_bg).border(k.border).borderW(1);
                    defer box.end();
                    ui.key(c, "mcp-logo-fade");
                    const fade = ui.motion.springFrame(c, .fast, .{
                        .initial = .{ .opacity = 0, .scale = 0.9 },
                        .target = .{ .opacity = 1, .scale = 1.0 },
                    });
                    const wrap = ui.div(c).row().size(20, 20).center().motion(fade);
                    defer wrap.end();
                    const raw = entry.drawBytes();
                    const drew = switch (entry.format) {
                        .svg => ui.svg(c, .{
                            .key = c.print("mcp-logo-svg:{x}", .{entry.hash}),
                            .bytes = raw,
                            .size = 20,
                        }),
                        .raster => ui.image(c, .{
                            .key = c.print("mcp-logo-img:{x}", .{entry.hash}),
                            .source = .{ .encoded = raw },
                            .box = .{ .w = 20, .h = 20 },
                            .radius = 4,
                        }),
                    };
                    if (drew) return;
                },
                .queued, .loading => {
                    if (live_net) c.frameIn(0.08);
                    monogramTile(c, k, s, true);
                    return;
                },
                .failed => {},
            }
        }
    }
    monogramTile(c, k, s, false);
}

fn monogramTile(c: *ui.Context, k: theme.Colors, s: Server, loading: bool) void {
    const hue = mcp_logos.hueForName(s.name, k.dark);
    const bg_alpha: f32 = if (k.dark) 0.16 else 0.12;
    const border_alpha: f32 = if (k.dark) 0.28 else 0.22;
    var box = ui.div(c).row().size(36, 36).center().rounded(9).bg(hue.alpha(bg_alpha)).border(hue.alpha(border_alpha)).borderW(1);
    if (loading and !c.reduced_motion) {
        const pulse: f32 = @floatCast(0.65 + 0.35 * (0.5 + 0.5 * @cos(c.time * 4.0)));
        box = box.opacity(pulse);
    }
    defer box.end();
    const initial = firstUpper(c, s.name);
    if (initial.len > 0) {
        ui.text(c, initial, .{ .size = 14, .line_height = 14 * phi, .weight = .semibold, .color = hue });
    } else {
        icons.icon(c, if (std.mem.eql(u8, s.transport, "http")) .@"remote-server" else .terminal, 16, hue, 0);
    }
}

fn firstUpper(c: *ui.Context, name: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, name, " \t\r\n");
    if (trimmed.len == 0) return "";
    const ch = trimmed[0];
    if (ch < 128) return c.print("{c}", .{std.ascii.toUpper(ch)});
    return "";
}

fn statusChip(c: *ui.Context, a: *const App, k: theme.Colors, state: []const u8, busy: bool) void {
    const col = stateColor(k, state);
    const muted_off = std.mem.eql(u8, state, "off") or std.mem.eql(u8, state, "opt_in") or std.mem.eql(u8, state, "not_started");
    const chip_bg = if (muted_off)
        k.ink(if (k.dark) 0.06 else 0.04)
    else
        col.alpha(if (k.dark) 0.16 else 0.12);
    const text_col = if (muted_off)
        k.muted.alpha(0.75)
    else
        col.mix(if (k.dark) ui.Color.white else ui.Color.black, if (k.dark) 0.20 else 0.28);

    const chip = ui.div(c).row().px(7).py(2).gap(5).itemsCenter().roundedFull().bg(chip_bg);
    defer chip.end();

    const pulsing = (busy or std.mem.eql(u8, state, "connecting")) and !c.reduced_motion and !a.offscreen and !builtin.is_test;
    var dot_alpha: f32 = if (muted_off) 0.45 else 1.0;
    if (pulsing) {
        c.frameIn(1.0 / 30.0);
        dot_alpha = @floatCast(0.35 + 0.65 * (0.5 + 0.5 * @cos(c.time * 5.0)));
    }
    _ = c.leaf(.{ .width = .{ .px = 6 }, .height = .{ .px = 6 }, .radius = 3, .background = col.alpha(dot_alpha) }, .none, null);
    ui.text(c, stateLabel(state), .{ .size = 11, .line_height = 11 * phi, .weight = .medium, .color = text_col });
}

fn toggleOpen(a: *App, name: []const u8) void {
    if (a.mcp.open.fetchRemove(name)) |kv| return a.gpa.free(kv.key);
    const k = a.gpa.dupe(u8, name) catch return;
    a.mcp.open.put(a.gpa, k, {}) catch a.gpa.free(k);
}

/// `badge`: a quiet pill for server source (`global` / `project` / `imported`).
pub fn badge(c: *ui.Context, k: theme.Colors, label: []const u8) void {
    const b = ui.div(c).row().px(8).py(2).roundedFull().bg(k.ink(if (k.dark) 0.055 else 0.04));
    defer b.end();
    ui.text(c, label, .{ .size = 10.5, .line_height = 10.5 * phi, .color = k.muted.alpha(0.85) });
}

const domain_st: ui.TextStyle = .{ .size = 10.5, .line_height = 10.5 * phi, .mono = true };

fn domainBadgeW(c: *ui.Context, label: []const u8) f32 {
    return 2 * 7 + 2 + @ceil(c.text.width(label, domain_st));
}

fn badgeW(c: *ui.Context, label: []const u8) f32 {
    return 2 * 8 + @ceil(c.text.width(label, .{ .size = 10.5, .line_height = 10.5 * phi }));
}

/// `statusChip`'s width for `state`.
fn chipW(c: *ui.Context, state: []const u8) f32 {
    return 2 * 7 + 6 + 5 + @ceil(c.text.width(stateLabel(state), .{ .size = 11, .line_height = 11 * phi, .weight = .medium }));
}

/// `domainBadge` `w` wide at most, its words cut with "…" to fit.
fn domainBadgeCut(c: *ui.Context, k: theme.Colors, label: []const u8, w: f32) void {
    if (w >= domainBadgeW(c, label) - 0.5) return domainBadge(c, k, label);
    const b = ui.div(c).row().w(w).px(7).py(2).rounded(6).border(k.border.alpha(0.75)).borderW(1);
    defer b.end();
    var st = domain_st;
    st.truncate = .ellipsis;
    st.color = k.muted.alpha(0.7);
    ui.text(c, label, st);
}

fn domainBadge(c: *ui.Context, k: theme.Colors, label: []const u8) void {
    const b = ui.div(c).row().px(7).py(2).rounded(6).border(k.border.alpha(0.75)).borderW(1);
    defer b.end();
    ui.text(c, label, .{ .size = 10.5, .line_height = 10.5 * phi, .mono = true, .color = k.muted.alpha(0.7) });
}

/// `action_button`: a bordered ghost action with its icon.
fn buttonW(c: *ui.Context, label: []const u8) f32 {
    return 2 * 11 + 14 + 6 + c.text.width(label, .{ .size = 12 });
}

fn button(c: *ui.Context, k: theme.Colors, icon: icons.Name, label: []const u8, busy: bool) bool {
    return buttonTip(c, k, icon, label, busy, null);
}

/// `button` with a tooltip. Pointer, keyboard (focus, then Space or Return)
/// and assistive presses all activate it (`control_behavior.activate`).
fn buttonTip(c: *ui.Context, k: theme.Colors, icon: icons.Name, label: []const u8, busy: bool, tip: ?[]const u8) bool {
    return buttonNamed(c, k, icon, label, label, busy, tip);
}

/// `buttonTip` whose accessible name says more than its short label
/// (each app row's "Open" is "Open <app>").
fn buttonNamed(c: *ui.Context, k: theme.Colors, icon: icons.Name, label: []const u8, name: []const u8, busy: bool, tip: ?[]const u8) bool {
    var b = kit.pressFeedback(ui.div(c).row().px(11).py(7).gap(6).itemsCenter().rounded(8).border(k.border).borderW(1).hover(k.ink(0.06)).control());
    if (busy) b = b.opacity(0.5);
    if (tip) |t| b = @import("view_tooltip.zig").on(b, k, .{ .text = t });
    const clicked = @import("control_behavior.zig").activate(c, b, k, name, !busy, false);
    defer b.end();
    icons.icon(c, icon, 14, k.muted, 0);
    ui.text(c, label, .{ .size = 12, .line_height = 12 * phi, .color = if (b.hovered()) k.text else k.muted });
    return clicked;
}

/// `button` as its icon alone, a 32 pt square: `name` is its accessible
/// name and its tooltip.
fn iconButton(c: *ui.Context, k: theme.Colors, icon: icons.Name, name: []const u8, busy: bool) bool {
    var b = kit.pressFeedback(ui.div(c).row().size(icon_button_w, icon_button_w).center().rounded(8).border(k.border).borderW(1).hover(k.ink(0.06)).control());
    if (busy) b = b.opacity(0.5);
    b = @import("view_tooltip.zig").on(b, k, .{ .text = name });
    const clicked = @import("control_behavior.zig").activate(c, b, k, name, !busy, false);
    defer b.end();
    icons.icon(c, icon, 14, if (b.hovered()) k.text else k.muted, 0);
    return clicked;
}

/// `accentButton` as its icon alone, a 32 pt square named and tipped
/// `name`.
fn accentIconButton(c: *ui.Context, k: theme.Colors, icon: icons.Name, name: []const u8, busy: bool) bool {
    var b = kit.pressFeedback(ui.div(c).row().size(icon_button_w, icon_button_w).center().rounded(8)
        .bg(k.accent.alpha(if (k.dark) 0.16 else 0.12))
        .border(k.accent.alpha(0.28)).borderW(1)
        .hover(k.accent.alpha(if (k.dark) 0.24 else 0.18))
        .control());
    if (busy) b = b.opacity(0.5);
    b = @import("view_tooltip.zig").on(b, k, .{ .text = name });
    const clicked = @import("control_behavior.zig").activate(c, b, k, name, !busy, false);
    defer b.end();
    icons.icon(c, icon, 14, k.accent, 0);
    return clicked;
}

fn accentButton(c: *ui.Context, k: theme.Colors, icon: icons.Name, label: []const u8, busy: bool) bool {
    var b = kit.pressFeedback(ui.div(c).row().px(11).py(7).gap(6).itemsCenter().rounded(8)
        .bg(k.accent.alpha(if (k.dark) 0.16 else 0.12))
        .border(k.accent.alpha(0.28)).borderW(1)
        .hover(k.accent.alpha(if (k.dark) 0.24 else 0.18))
        .control());
    if (busy) b = b.opacity(0.5);
    const clicked = @import("control_behavior.zig").activate(c, b, k, label, !busy, false);
    defer b.end();
    icons.icon(c, icon, 14, k.accent, 0);
    ui.text(c, label, .{ .size = 12, .line_height = 12 * phi, .weight = .medium, .color = k.accent });
    return clicked;
}

const testing = std.testing;

test "settings audit MCP Check all recovers a failed list without losing switched-off servers or expansion" {
    const Harness = @import("tests_ui_tab_strip.zig").Harness;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"ListMcpServers":{"$seq":[{"$err":"Synthetic MCP list failure"},
        \\  [{"name":"demo-tools","state":"ready","toolCount":1,"tools":[{"name":"first-tool"}]},
        \\   {"name":"demo-off","state":"off","enabled":false}]]},
        \\ "McpServerAction":{"$seq":[[{"name":"demo-tools","state":"ready","toolCount":1,"tools":[{"name":"first-tool"}]}],
        \\   [{"name":"demo-tools","state":"ready","toolCount":1,"tools":[{"name":"updated-tool"}]}]]}}
    , .{});
    h.a.engine.state = .connected;
    h.a.settings.section = .mcp;
    set.open(&h.a);
    h.t.advance(0.2);
    try testing.expect(h.t.hasText("Synthetic MCP list failure"));

    try h.t.clickText("Check all");
    h.t.advance(0.2);
    try testing.expect(!h.t.hasText("Synthetic MCP list failure"));
    try testing.expect(h.t.hasText("demo-tools"));
    try testing.expect(h.t.hasText("demo-off"));
    try testing.expect(!h.t.hasText("Retry"));

    try h.t.clickText("demo-tools");
    h.t.advance(0.1);
    try testing.expect(h.t.hasText("first-tool"));
    try h.t.clickText("Check all");
    h.t.advance(0.2);
    try testing.expect(h.t.hasText("updated-tool"));
    try testing.expect(h.t.hasText("demo-off"));
}

test "settings audit MCP shows checked rows when the full-list recovery fails and Retry preserves expansion" {
    const Harness = @import("tests_ui_tab_strip.zig").Harness;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"ListMcpServers":{"$seq":[{"$err":"Synthetic initial failure"},{"$err":"Synthetic recovery failure"},
        \\  [{"name":"demo-tools","state":"on_demand","tools":[{"name":"demo-tool"}]},{"name":"demo-off","enabled":false}]]},
        \\ "McpServerAction":[{"name":"demo-tools","state":"ready","tools":[{"name":"demo-tool"}]}]}
    , .{});
    h.a.engine.state = .connected;
    h.a.settings.section = .mcp;
    set.open(&h.a);
    h.t.advance(0.2);
    try h.t.clickText("Check all");
    h.t.advance(0.2);
    try testing.expect(!h.t.hasText("Synthetic initial failure"));
    try testing.expect(h.t.containsText("Synthetic recovery failure"));
    try testing.expect(h.t.hasText("demo-tools"));
    try testing.expect(!h.t.hasText("No MCP servers configured"));

    try h.t.clickText("demo-tools");
    h.t.advance(0.1);
    try testing.expect(h.t.hasText("demo-tool"));
    try h.t.clickText("Retry");
    h.t.advance(0.2);
    try testing.expect(h.t.hasText("demo-tool"));
    try testing.expect(h.t.hasText("demo-off"));
    try testing.expect(!h.t.containsText("Synthetic recovery failure"));
}

test "settings audit MCP disabled switch does not toggle the server disclosure" {
    const Harness = @import("tests_ui_tab_strip.zig").Harness;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "McpServerAction":[{"name":"demo-tools","state":"ready"}]}
    , .{});
    h.a.engine.state = .connected;
    h.a.settings.section = .mcp;
    set.open(&h.a);
    h.t.advance(0.2);
    h.a.mcp.busy = .{ .name = try testing.allocator.dupe(u8, "demo-tools") };
    h.t.advance(0.2);
    const track = for (h.t.ctx.nodes.items) |node| {
        if (node.rect.w == 32 and node.rect.h == 18 and node.rect.x > h.t.size.w / 2) break node.rect;
    } else return error.MissingServerSwitch;
    const before = h.a.engine.sent.items.len;
    h.t.click(track.x + 16, track.y + 9);
    try testing.expect(!h.a.mcp.open.contains("demo-tools"));
    h.t.click(track.x + 16, track.y - 4);
    try testing.expectEqual(before, h.a.engine.sent.items.len);
    try testing.expect(!h.a.mcp.open.contains("demo-tools"));
    try h.t.clickText("demo-tools");
    try testing.expect(h.a.mcp.open.contains("demo-tools"));
}

test "settings audit MCP ignores Check all replies from the previous project" {
    const Harness = @import("tests_ui_tab_strip.zig").Harness;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.select(null, "local-project");
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"ListMcpServers":{"$seq":[[{"name":"local-tools"}],[{"name":"remote-tools"}]]},
        \\ "McpServerAction":[{"name":"local-action-result"}]}
    , .{});
    h.a.engine.state = .connected;
    h.a.settings.section = .mcp;
    set.open(&h.a);
    h.t.advance(0.2);
    try testing.expect(h.t.hasText("local-tools"));

    // Send the same action directly so we can hold the reply before the
    // tester renders another frame and pumps the scene.
    act(&h.a, "reconnect", null);
    const held = try h.a.engine.queued.toOwnedSlice(testing.allocator);
    defer {
        for (held) |frame| testing.allocator.free(frame);
        testing.allocator.free(held);
    }
    try testing.expectEqual(@as(usize, 1), held.len);
    const action = try json.parseFromSlice(json.Value, testing.allocator, h.a.engine.sent.items[h.a.engine.sent.items.len - 1], .{});
    defer action.deinit();
    try testing.expectEqualStrings("McpServerAction", action.value.object.get("method").?.string);
    try testing.expectEqualStrings("/synthetic/fieldnotes", action.value.object.get("params").?.object.get("cwd").?.string);

    h.a.select(null, "remote-project");
    h.t.advance(0.2);
    try testing.expect(h.t.hasText("remote-tools"));
    try h.a.engine.mux.dispatch(held[0]);
    h.t.advance(0.2);
    try testing.expect(h.t.hasText("remote-tools"));
    try testing.expect(!h.t.hasText("local-action-result"));
}

fn openAppScene(h: anytype, list_reply: []const u8) !void {
    const scene = try std.fmt.allocPrint(testing.allocator,
        \\{{"ListMcpServers":[{{"name":"demo-board","transport":"http","origin":"https://board.example.test","state":"ready"}},
        \\  {{"name":"demo-local","transport":"stdio","state":"ready"}},
        \\  {{"name":"demo-login","transport":"http","state":"needs_login"}}],
        \\ "McpAppList":{s}}}
    , .{list_reply});
    defer testing.allocator.free(scene);
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator, scene, .{});
    h.a.engine.state = .connected;
    h.a.settings.section = .mcp;
    set.open(&h.a);
    h.t.advance(0.2);
}

fn a11yItem(c: *ui.Context, label: []const u8) ?ui.A11yItem {
    for (c.a11y_items.items) |item| if (std.mem.eql(u8, item.label, label)) return item;
    return null;
}

// B9 (mcp-agents, third visit; DESIGN rule 3, one action, one control):
// a row has no Apps button, since its drawer's apps section does the same.
// Opening the drawer lists the server's apps, as the row button did, by
// pointer or by keyboard (the disclosure is a control of its own).
test "mcp agents ui: a row has no Apps button; opening its drawer lists its apps, by pointer or keyboard" {
    const Harness = @import("tests_ui_tab_strip.zig").Harness;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openAppScene(&h,
        \\[{"resourceUri":"ui://demo-board/board.html","title":"Demo board","toolNames":["show_board"]}]
    );
    try testing.expect(a11yItem(&h.t.ctx, "Apps") == null);
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| try testing.expect(!std.mem.eql(u8, tx.str, "Apps")),
        else => {},
    };
    // By pointer: the row opens and its apps are listed.
    const before = h.a.engine.sent.items.len;
    try h.t.clickText("demo-board");
    h.t.advance(0.2);
    try testing.expect(h.a.mcp.open.contains("demo-board"));
    var listed = false;
    for (h.a.engine.sent.items[before..]) |frame| if (std.mem.indexOf(u8, frame, "McpAppList") != null and std.mem.indexOf(u8, frame, "demo-board") != null) {
        listed = true;
    };
    try testing.expect(listed);
    try testing.expect(h.t.hasText("Demo board"));
    // Closed, then opened by keyboard.
    try h.t.clickText("demo-board");
    h.t.advance(0.2);
    try testing.expect(!h.a.mcp.open.contains("demo-board"));
    const disclosure = a11yItem(&h.t.ctx, "Show demo-board's details") orelse return error.MissingDisclosureControl;
    h.t.ctx.focus = disclosure.id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.advance(0.2);
    try testing.expect(h.a.mcp.open.contains("demo-board"));
    try testing.expect(h.t.hasText("Demo board"));
}

test "settings audit MCP Apps shows only on enabled, signed-in HTTP servers, in the drawer" {
    const Harness = @import("tests_ui_tab_strip.zig").Harness;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openAppScene(&h, "[]");
    // B9 (mcp-agents, third visit): no row has an Apps button; a server's
    // apps are its drawer's. demo-board (http, ready) has an apps section;
    // demo-local (stdio) and demo-login (needs sign-in) have none.
    try testing.expect(a11yItem(&h.t.ctx, "Apps") == null);
    for ([_]struct { []const u8, usize }{ .{ "demo-board", 1 }, .{ "demo-local", 0 }, .{ "demo-login", 0 } }) |case| {
        try h.t.clickText(case[0]);
        h.t.advance(0.2);
        var apps: usize = 0;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, "Apps")) {
                apps += 1;
            },
            else => {},
        };
        try testing.expectEqual(case[1], apps);
        try h.t.clickText(case[0]);
        h.t.advance(0.2);
    }
}

test "settings audit MCP a server's apps list in its drawer, with failures and Try again there" {
    const Harness = @import("tests_ui_tab_strip.zig").Harness;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openAppScene(&h, "{\"$seq\":[{\"$err\":\"Synthetic list failure\"},[]]}");
    try h.t.clickText("demo-board");
    h.t.advance(0.2);
    try testing.expect(h.a.view.settings_open);
    try testing.expect(h.a.mcp.open.contains("demo-board"));
    try testing.expect(h.t.containsText("Synthetic list failure"));
    try h.t.clickText("Try again");
    h.t.advance(0.2);
    try testing.expect(!h.t.containsText("Synthetic list failure"));
    try testing.expect(h.t.hasText("This server has no apps."));
    try testing.expect(h.t.hasText("Share your account with its apps"));
}

test "settings audit MCP an app opens from its drawer row by keyboard; a late reply never closes Settings" {
    const Harness = @import("tests_ui_tab_strip.zig").Harness;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.select("a", "local-project");
    try openAppScene(&h,
        \\[{"resourceUri":"ui://demo-board/board.html","title":"Demo board","toolNames":["show_board"]}]
    );
    const before = h.a.engine.sent.items.len;
    const apps = a11yItem(&h.t.ctx, "Show demo-board's details") orelse return error.MissingDisclosureControl;
    h.t.ctx.focus = apps.id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.advance(0.2);
    const req = try json.parseFromSlice(json.Value, testing.allocator, h.a.engine.sent.items[before], .{});
    defer req.deinit();
    try testing.expectEqualStrings("McpAppList", req.value.object.get("method").?.string);
    try testing.expectEqualStrings("demo-board", req.value.object.get("params").?.object.get("serverName").?.string);
    const cwd = req.value.object.get("params").?.object.get("cwd") orelse return error.ListSentNoFolder;
    try testing.expectEqualStrings("/synthetic/fieldnotes", cwd.string);
    // The list arrived; Settings stays open until the person opens one.
    try testing.expect(h.a.view.settings_open);
    try testing.expect(h.t.hasText("Demo board"));
    const open = a11yItem(&h.t.ctx, "Open Demo board") orelse return error.MissingOpenControl;
    h.t.ctx.focus = open.id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.advance(0.3);
    if (mcp_apps.serverApps(&h.a, "demo-board").?.open_err) |why| {
        std.debug.print("open refused: {s}\n", .{why});
        return error.OpenRefused;
    }
    try testing.expect(!h.a.view.settings_open);
    const opened = for (h.a.panels.tabs.items) |tab| {
        if (tab.browser) |b| if (b.mcp_app) |s| break s;
    } else return error.McpAppTabNotOpened;
    try testing.expectEqualStrings("Demo board", opened.title);
    try testing.expectEqualStrings("/synthetic/fieldnotes", opened.cwd orelse return error.AppHasNoFolder);
    // Opened from Settings, not a tool row: the fetch names no row.
    var fetched = false;
    for (h.a.engine.sent.items) |frame| if (std.mem.indexOf(u8, frame, "McpAppFetchResource") != null) {
        fetched = true;
        try testing.expect(std.mem.indexOf(u8, frame, "chatId") == null);
        try testing.expect(std.mem.indexOf(u8, frame, "toolCallId") == null);
    };
    try testing.expect(fetched);
}

test "settings audit MCP account sharing with a server's apps is off until switched on" {
    const Harness = @import("tests_ui_tab_strip.zig").Harness;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openAppScene(&h, "[]");
    try testing.expect(!mcp_apps.accountShared(&h.a, "demo-board"));
    try h.t.clickText("demo-board");
    h.t.advance(0.2);
    const label = h.t.findText("Share your account with its apps") orelse return error.MissingShareRow;
    const track = for (h.t.ctx.nodes.items) |node| {
        if (node.rect.w == 32 and node.rect.h == 18 and @abs((node.rect.y + 9) - (label.y + 8)) < 24) break node.rect;
    } else return error.MissingShareSwitch;
    h.t.click(track.x + 16, track.y + 9);
    h.t.advance(0.1);
    try testing.expect(mcp_apps.accountShared(&h.a, "demo-board"));
    try testing.expect(!mcp_apps.accountShared(&h.a, "demo-local"));
}

test "servers read as the engine sends them, and state names as the GPUI app's" {
    var l: Servers = .init(testing.allocator);
    defer l.deinit();
    const v = try json.parseFromSlice(json.Value, testing.allocator,
        \\[{"name":"codedb","source":"global","transport":"stdio","origin":"codedb","enabled":true,"state":"on_demand","toolCount":1,"tools":[{"name":"search","description":"Find code"}]},
        \\ {"name":"lic","state":"failed","error":"lic: not licensed","toolCount":0,"tools":[]},
        \\ {"name":"off","enabled":false,"state":"off"}]
    , .{});
    defer v.deinit();
    try l.replace(v.value);
    try testing.expectEqual(@as(usize, 3), l.items.len);
    try testing.expectEqualStrings("Starts on first use", stateLabel(l.items[0].state));
    try testing.expectEqualStrings("search", l.items[0].tools[0].name);
    try testing.expectEqualStrings("lic: not licensed", l.items[1].problem.?);
    try testing.expect(!l.items[2].enabled);
    try testing.expectEqualStrings("Not checked yet", stateLabel("whatever"));
}

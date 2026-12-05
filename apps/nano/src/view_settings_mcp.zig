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
    const copy = if (project(a)) |p|
        c.print("Servers graff starts for agents in {s}: this project's .mcp.json plus your user-level and imported servers. Reconnect runs a fresh handshake and refreshes the tools the next turn sees.", .{p.name})
    else
        "Servers graff starts for agents in every project: your user-level and imported servers. Pick a project to include its .mcp.json. Reconnect runs a fresh handshake and refreshes the tools the next turn sees.";
    set.subtitle(c, k, copy, false);
    agentLines(c, a, k);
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

/// Who proposes servers and who gets them, once for the page, under its
/// subtitle (mcp-agents A9): only when the engine says what each agent
/// gets (an older engine can't back the claim).
fn agentLines(c: *ui.Context, a: *const App, k: theme.Colors) void {
    const reported = for (a.mcp.servers.items) |s| {
        if (s.agents.len > 0) break true;
    } else false;
    if (!reported or retargeted(a)) return;
    for (mcp_agents.page_lines) |line| {
        set.space(c, 6);
        const w = ui.div(c).column().w(set.inner_w);
        defer w.end();
        ui.text(c, line, .{ .size = 12, .line_height = 12 * phi, .wrap = true, .color = k.muted.alpha(0.8) });
    }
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
    var total_tools: usize = 0;
    for (items) |s| {
        if (isConnectedState(s)) connected_n += 1;
        if (isAttentionState(s)) attention_n += 1;
        if (isOffState(s)) off_n += 1;
        total_tools += s.tool_count;
    }
    // Keep active filter valid if counts change after an action.
    if ((a.mcp.filter == .connected and connected_n == 0) or
        (a.mcp.filter == .attention and attention_n == 0) or
        (a.mcp.filter == .off and off_n == 0))
    {
        a.mcp.filter = .all;
    }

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
        server(c, a, k, s, shown_ix);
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

fn server(c: *ui.Context, a: *App, k: theme.Colors, s: Server, ix: usize) void {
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

    const r = ui.div(c).row().wFull().px(18).py(14).gap(14).itemsCenter().hover(k.hover);
    {
        defer r.end();
        logoTile(c, a, k, s);
        // Wrapped text needs its width up front: the row less its edge,
        // insets, tile, trailing buttons, toggle, chevron, and gaps.
        const sign_in = std.mem.eql(u8, s.state, "needs_login");
        const with_apps = mayHaveApps(s);
        const apps_label = "Apps";
        var trailing: f32 = 14 + 40 + 10 + 18;
        if (with_apps) trailing += 14 + buttonW(c, apps_label);
        if (sign_in) trailing += 14 + buttonW(c, if (busy) "Signing in…" else "Sign in");
        if (s.enabled) trailing += 14 + buttonW(c, if (busy) "Connecting…" else "Reconnect");
        const words_w = @max(set.inner_w - 2 - 2 * 18 - 36 - 14 - trailing, 80);
        const words = ui.div(c).column().w(words_w);
        {
            defer words.end();
            const t = ui.div(c).row().gap(7).itemsCenter();
            {
                defer t.end();
                ui.text(c, s.name, set.st(c, 13, .{ .weight = .medium, .color = k.text }));
                if (s.source.len > 0) badge(c, k, s.source);
                if (mcp_logos.extractHost(s.origin)) |host| {
                    domainBadge(c, k, host);
                } else if (std.mem.eql(u8, s.transport, "stdio")) {
                    domainBadge(c, k, "stdio");
                }
            }
            set.space(c, 3);
            const meta = ui.div(c).row().gap(7).itemsCenter();
            {
                defer meta.end();
                const st = set.st(c, 12, .{ .color = k.muted.alpha(0.7), .tabular = true });
                statusChip(c, a, k, s.state, busy);
                if (s.tool_count > 0) {
                    ui.text(c, "·", set.st(c, 12, .{ .color = k.muted.alpha(0.3) }));
                    ui.text(c, c.print("{d} {s}", .{ s.tool_count, if (s.tool_count == 1) "tool" else "tools" }), st);
                }
                if (s.origin.len > 0 and mcp_logos.extractHost(s.origin) == null) {
                    ui.text(c, "·", set.st(c, 12, .{ .color = k.muted.alpha(0.3) }));
                    ui.text(c, s.origin, st);
                }
            }
            if (s.problem) |p| {
                set.space(c, 4);
                ui.text(c, p, .{ .size = 12, .line_height = 12 * phi, .wrap = true, .color = k.danger_muted.alpha(0.95) });
            }
            // Which agents use it (none for an off server).
            if (s.enabled) if (mcp_agents.usedBy(c.alloc(), s.agents, s.state) catch null) |used| {
                set.space(c, 3);
                ui.text(c, used, .{ .size = 12, .line_height = 12 * phi, .wrap = true, .color = k.muted.alpha(0.7) });
            };
        }
        if (with_apps) {
            // The server's apps, listed in its drawer; each opens from there.
            ui.key(c, "mcp-apps");
            const tip = c.print("Show {s}'s apps", .{s.name});
            if (buttonTip(c, k, .widget, apps_label, !actionable, tip) and actionable) showApps(a, s.name);
        }
        if (sign_in) {
            ui.key(c, "mcp-signin");
            if (accentButton(c, k, .@"key-minimalistic", if (busy) "Signing in…" else "Sign in", !actionable) and actionable) act(a, "login", s.name);
        }
        if (s.enabled) {
            ui.key(c, "mcp-reconnect");
            if (button(c, k, .restart, if (busy) "Connecting…" else "Reconnect", !actionable) and actionable) act(a, "reconnect", s.name);
        }
        if (set.toggle(c, k, s.enabled, actionable)) act(a, if (s.enabled) "disable" else "enable", s.name);

        // Rotating disclosure chevron.
        ui.key(c, "mcp-chevron");
        const chev_rot = ui.motion.springNumber(c, "chev-rot", if (open) std.math.pi / 2.0 else 0.0, .spatial, .fast);
        const chev = ui.div(c).row().size(18, 18).center().rotate(chev_rot);
        defer chev.end();
        icons.icon(c, .@"alt-arrow-right", 13, if (r.hovered() or open) k.text.alpha(0.8) else k.muted.alpha(0.55), 0);
    }
    if (r.clicked()) toggleOpen(a, s.name);
    if (!open) return;

    // Hairline divider + recessed smoothly-entering tools drawer.
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border.alpha(0.65) }, .none, null);
    ui.key(c, "mcp-drawer");
    const drawer_enter = ui.motion.springFrame(c, .fast, .{
        .initial = .{ .opacity = 0, .y = -4 },
        .target = .{ .opacity = 1, .y = 0 },
    });
    const tools = ui.div(c).column().wFull().pl(68).pr(18).pt(10).pb(12).gap(4)
        .bg(k.ink(if (k.dark) 0.024 else 0.016))
        .motion(drawer_enter);
    defer tools.end();
    // Last in the drawer, after whatever the tools part draws.
    defer mcp_add.removeRow(c, a, k, s, actionable);
    // Why each agent that doesn't get it doesn't, first.
    const withheld = mcp_agents.withheldLines(c.alloc(), s.name, s.agents) catch &.{};
    for (withheld) |line| ui.text(c, line.text, .{ .size = 12, .line_height = 12 * phi, .wrap = true, .color = k.muted.alpha(0.8) });
    if (withheld.len > 0) set.space(c, 6);
    if (mayHaveApps(s)) appsSection(c, a, k, s, actionable);
    if (s.tools.len == 0) {
        ui.text(c, "No tools known yet. Reconnect lists them.", .{ .size = 12, .line_height = 12 * phi, .color = k.muted.alpha(0.65) });
        return;
    }
    {
        const hdr = ui.div(c).row().wFull().pb(4).itemsCenter().gap(6);
        defer hdr.end();
        ui.text(c, "Available tools", .{ .size = 11, .line_height = 11 * phi, .weight = .medium, .color = k.muted.alpha(0.7) });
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

/// An HTTP server that is on and signed in may have apps: until the engine
/// reports `hasApps`, every such server offers to look; once it says, only
/// those with apps do. A listed server with none stops offering.
fn mayHaveApps(s: Server) bool {
    if (!s.enabled or !std.mem.eql(u8, s.transport, "http")) return false;
    if (std.mem.eql(u8, s.state, "needs_login") or std.mem.eql(u8, s.state, "failed")) return false;
    return s.has_apps orelse true;
}

/// Opens the server's drawer at its apps and lists them, once.
fn showApps(a: *App, name: []const u8) void {
    if (!a.mcp.open.contains(name)) toggleOpen(a, name);
    const listed = mcp_apps.serverApps(a, name);
    if (listed == null or listed.?.phase == .failed) mcp_apps.listServerApps(a, name, if (project(a)) |p| p.path else null);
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
        ui.text(c, "Apps then see your Codegraff and Harness emails and the chat's agent and model.", .{ .size = 11.5, .line_height = 11.5 * phi, .wrap = true, .color = k.muted.alpha(0.75) });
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

test "settings audit MCP Apps shows only on enabled, signed-in HTTP servers, with a tooltip and a 32pt target" {
    const Harness = @import("tests_ui_tab_strip.zig").Harness;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openAppScene(&h, "[]");
    var apps: usize = 0;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "Apps")) {
            apps += 1;
        },
        else => {},
    };
    // demo-board (http, ready) has one; demo-local (stdio) and
    // demo-login (needs sign-in) have none.
    try testing.expectEqual(@as(usize, 1), apps);
    const item = a11yItem(&h.t.ctx, "Apps") orelse return error.MissingAppsControl;
    const rect = h.t.ctx.rects.get(item.id) orelse return error.MissingControlRect;
    try testing.expect(rect.h >= 32);
    if (@import("view_tooltip.zig").has) {
        h.t.moveTo(rect.x + rect.w / 2, rect.y + rect.h / 2);
        h.t.advance(0.75);
        const tip = h.t.tooltipText() orelse return error.MissingAppsTooltip;
        try testing.expectEqualStrings("Show demo-board's apps", tip);
    }
}

test "settings audit MCP a server's apps list in its drawer, with failures and Try again there" {
    const Harness = @import("tests_ui_tab_strip.zig").Harness;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openAppScene(&h, "{\"$seq\":[{\"$err\":\"Synthetic list failure\"},[]]}");
    try h.t.clickText("Apps");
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
    const apps = a11yItem(&h.t.ctx, "Apps") orelse return error.MissingAppsControl;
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
    try h.t.clickText("Apps");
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

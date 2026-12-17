//! Check the local Graff catalog on demand. Discovery precedes reconnect so
//! a custom or switched-off server is never started by the settings card.
const std = @import("std");
const rpc = @import("rpc.zig");
const App = @import("app.zig").App;

pub const State = struct {
    phase: Phase = .idle,
    request: ?u64 = null,
    until: f64 = 0,

    pub fn busy(s: State) bool {
        return s.phase == .discovering or s.phase == .connecting;
    }
};

pub const Phase = enum {
    idle,
    discovering,
    connecting,
    ready,
    missing,
    disabled,
    custom,
    failed,
    timed_out,
    offline,

    pub fn message(phase: Phase) ?[]const u8 {
        return switch (phase) {
            .idle => null,
            .discovering, .connecting => "Checking Graff’s tools without reading your apps…",
            .ready => "Graff can reach Computer Use.",
            .missing => "Graff couldn’t find Computer Use. Update Graff or reinstall Harness.",
            .disabled => "Computer Use is off in Graff. Enable nanocua in Settings › MCP servers.",
            .custom => "A different server uses the name nanocua. Review it in Settings › MCP servers.",
            .failed => "Graff couldn’t load the Computer Use tools. Check MCP servers and try again.",
            .timed_out => "Graff took too long to respond. Try again.",
            .offline => "The Harness engine is offline. Reconnect and try again.",
        };
    }
};

fn matches(row: std.json.ObjectMap, key: []const u8, expected: []const u8) bool {
    const v = row.get(key) orelse return false;
    return v == .string and std.mem.eql(u8, v.string, expected);
}

fn classify(rows: std.json.Value, discovery: bool) Phase {
    if (rows != .array) return .failed;
    var server: ?std.json.ObjectMap = null;
    for (rows.array.items) |row| {
        if (row != .object or !matches(row.object, "name", "nanocua")) continue;
        if (server != null) return .custom;
        server = row.object;
    }
    const s = server orelse return if (discovery) .missing else .failed;
    if (!matches(s, "source", "shipped") or !matches(s, "transport", "stdio") or !matches(s, "origin", "harness")) return .custom;
    const enabled = s.get("enabled") orelse return .failed;
    if (enabled != .bool) return .failed;
    if (!enabled.bool or matches(s, "state", "off") or matches(s, "state", "opt_in")) return .disabled;
    if (discovery) return .connecting;
    if (!matches(s, "state", "ready")) return .failed;
    const tools = s.get("tools") orelse return .failed;
    if (tools == .array) for (tools.array.items) |tool| {
        if (tool == .object and matches(tool.object, "name", "list_apps")) return .ready;
    };
    return .failed;
}

pub fn start(a: *App) void {
    if (a.cua.connection.busy() or a.cua.hub.policy.stopped or a.cua.listenError() != null) return;
    a.cua.connection = .{ .phase = .discovering, .until = a.cua.now() + 15 };
    send(a);
}

fn send(a: *App) void {
    const check = &a.cua.connection;
    const phase = check.phase;
    const handler: rpc.Handler = .of(App, a, receive);
    const request = if (phase == .discovering)
        a.engine.call("ListMcpServers", .{ .names = &[_][]const u8{"nanocua"} }, handler)
    else
        a.engine.call("McpServerAction", .{ .action = "reconnect", .name = "nanocua" }, handler);
    // An offline engine can invoke receive before call returns.
    if (check.phase != phase) return;
    check.request = request;
    if (request == null) finish(a, .offline);
}

fn finish(a: *App, phase: Phase) void {
    a.cua.connection = .{ .phase = phase, .until = a.cua.now() + 30 };
    a.redraw();
}

fn receive(a: *App, id: u64, reply: rpc.Reply) void {
    const check = &a.cua.connection;
    if (!check.busy() or (check.request != null and check.request.? != id)) return;
    if (a.cua.hub.policy.stopped or a.cua.listenError() != null) return finish(a, .idle);
    if (a.cua.now() >= check.until) return finish(a, .timed_out);
    const phase: Phase = switch (reply) {
        .ok => |rows| classify(rows, check.phase == .discovering),
        .err => |e| if (std.mem.eql(u8, e, "not connected")) .offline else .failed,
        else => .failed,
    };
    if (phase != .connecting) return finish(a, phase);
    check.phase = .connecting;
    check.request = null;
    send(a);
}

pub fn tick(a: *App, now: f64) ?f32 {
    const check = a.cua.connection;
    if (check.phase == .idle) return null;
    if (now < check.until) return @floatCast(check.until - now);
    finish(a, if (check.busy()) .timed_out else .idle);
    if (check.request) |id| a.engine.cancel(id);
    return null;
}

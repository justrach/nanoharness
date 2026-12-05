//! Settings › MCP servers' words for what each agent gets of a server
//! (docs/test-plans/mcp-agents.md, A9): the "Used by …" line under a row,
//! the "Not given to …" lines in its drawer, and the page's two lines about
//! which agents propose servers and which get them. The engine decides
//! (each `ListMcpServers` row's `agents`, by the rule in
//! `crates/proto/src/mcp_agents.rs`); this only words its decisions.
//! `protocol/desktop/mcp-agents.json` pins the words (`rows`, `page`,
//! `clauses`, `words`); `mcp_agents_tests.zig` runs it.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// One agent's decision on a row (`{"agent","decision","reason"?}`).
pub const Decision = struct {
    agent: []const u8,
    /// `give` | `reads_itself` | `withhold`
    decision: []const u8,
    reason: ?[]const u8 = null,
};

/// The two lines under the page's subtitle, drawn once each, and only when
/// the engine reports what each agent gets.
pub const page_lines = [2][]const u8{
    "graff, Grok, Devin, Hermes and Antigravity can propose a server in their chats. Only you can add it.",
    "Grok, Devin, Hermes and Antigravity get your user-level servers when they start, so a change reaches them at your next message in a chat. Exo gets no MCP servers from Harness. Claude Code, Codex, Cursor, OpenCode and Pi use only their own settings for now.",
};

const eql = std.mem.eql;

/// An agent's name as a person reads it (`HarnessId`'s wire name in).
pub fn agentName(id: []const u8) []const u8 {
    const names = [_][2][]const u8{
        .{ "graff", "graff" },             .{ "grok", "Grok" },               .{ "devin", "Devin" },
        .{ "hermes", "Hermes" },           .{ "antigravity", "Antigravity" }, .{ "exo", "Exo" },
        .{ "claude-code", "Claude Code" }, .{ "codex", "Codex" },             .{ "cursor", "Cursor" },
        .{ "opencode", "OpenCode" },       .{ "pi", "Pi" },                   .{ "mock", "Mock" },
    };
    for (names) |n| if (eql(u8, n[0], id)) return n[1];
    return id;
}

/// The agent's own command to sign in to a server, before its name.
fn login(id: []const u8) ?[]const u8 {
    if (eql(u8, id, "grok")) return "grok mcp login ";
    if (eql(u8, id, "devin")) return "devin mcp login ";
    return null;
}

fn uses(d: Decision) bool {
    return eql(u8, d.decision, "give") or eql(u8, d.decision, "reads_itself");
}

/// `a`, `a and b`, `a, b and c`.
fn join(a: Allocator, items: []const []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (items, 0..) |item, i| {
        if (i > 0) try out.appendSlice(a, if (i + 1 == items.len) " and " else ", ");
        try out.appendSlice(a, item);
    }
    return out.items;
}

/// "Used by graff, Grok and Devin", or none when no agent uses it.
/// `state` is the row's (`needs_login` words a server not signed in yet;
/// docs/test-plans/mcp-agents.md, "Design revision", S6). Stub: unread.
pub fn usedBy(a: Allocator, decisions: []const Decision, state: []const u8) !?[]const u8 {
    _ = state;
    var names: std.ArrayList([]const u8) = .empty;
    for (decisions) |d| if (uses(d)) try names.append(a, agentName(d.agent));
    if (names.items.len == 0) return null;
    return try std.fmt.allocPrint(a, "Used by {s}", .{try join(a, names.items)});
}

/// Whether `reason`'s clause names no agent, so agents sharing it share a
/// line.
fn agentFree(reason: []const u8) bool {
    for ([_][]const u8{ "off", "project_scope", "imported", "session", "unknown_source", "reserved_name" }) |r| {
        if (eql(u8, r, reason)) return true;
    }
    return false;
}

/// The clause after "Not given to <agent>: " (the vector's `clauses`),
/// without its full stop.
pub fn clause(a: Allocator, agent: []const u8, server: []const u8, reason: []const u8) ![]const u8 {
    const who = agentName(agent);
    if (eql(u8, reason, "no_mechanism")) return std.fmt.allocPrint(a, "Harness can't hand MCP servers to {s}", .{who});
    if (eql(u8, reason, "not_yet")) return std.fmt.allocPrint(a, "Harness doesn't hand {s} MCP servers yet", .{who});
    if (eql(u8, reason, "off")) return "it's switched off";
    if (eql(u8, reason, "project_scope")) return "it's saved in a project, and Harness gives agents other than graff only your user-level servers";
    if (eql(u8, reason, "imported")) return "graff brought it in from another agent's settings";
    if (eql(u8, reason, "session")) return "graff added it for one session only";
    if (eql(u8, reason, "reserved_name")) return std.fmt.allocPrint(a, "Harness already gives agents a server called {s}", .{server});
    if (eql(u8, reason, "sign_in")) {
        if (login(agent)) |cmd| return std.fmt.allocPrint(a, "it needs a sign-in, which {s} keeps itself; add it to {s} and sign in with {s}{s}", .{ who, who, cmd, server });
        return std.fmt.allocPrint(a, "it needs a sign-in, which {s} keeps itself; add it in {s}'s own settings and sign in there", .{ who, who });
    }
    if (eql(u8, reason, "no_http")) return std.fmt.allocPrint(a, "it's reached over HTTP, which {s} doesn't take", .{who});
    if (eql(u8, reason, "agent_has_own")) return std.fmt.allocPrint(a, "{s} has its own server called {s} and uses that one", .{ who, server });
    // `unknown_source`, and a reason this build doesn't know.
    return "Harness can't tell where it's saved";
}

/// One line of a row's drawer: the words, and the agent's own command to
/// run after them, drawn on a line of its own (design revision M3).
pub const Line = struct {
    text: []const u8,
    command: ?[]const u8 = null,
};

/// "Not given to <agents>: <clause>." for each agent Harness doesn't give
/// `server` (agents sharing a clause in one line), in the rows' order. A
/// server that is off says so on its row; it gets no line here.
pub fn withheldLines(a: Allocator, server: []const u8, decisions: []const Decision) ![]const Line {
    var lines: std.ArrayList(Line) = .empty;
    var done = try a.alloc(bool, decisions.len);
    @memset(done, false);
    for (decisions, 0..) |d, i| {
        if (done[i] or !eql(u8, d.decision, "withhold")) continue;
        const reason = d.reason orelse "unknown_source";
        if (eql(u8, reason, "off")) continue;
        var who: std.ArrayList([]const u8) = .empty;
        try who.append(a, agentName(d.agent));
        if (agentFree(reason)) {
            for (decisions[i + 1 ..], i + 1..) |other, j| {
                if (!eql(u8, other.decision, "withhold")) continue;
                if (!eql(u8, other.reason orelse "unknown_source", reason)) continue;
                try who.append(a, agentName(other.agent));
                done[j] = true;
            }
        }
        try lines.append(a, .{ .text = try std.fmt.allocPrint(a, "Not given to {s}: {s}.", .{ try join(a, who.items), try clause(a, d.agent, server, reason) }) });
    }
    return lines.items;
}

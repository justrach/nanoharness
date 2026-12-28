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

/// The page's two lines under its title (the vector's `page`, third visit
/// B1): what the list holds and that each row says which agents use it,
/// `{project}` the project's name; then who proposes servers and who gets
/// none. Drawn whole only when the engine reports what each agent gets.
pub const page_lines = [2][]const u8{
    "MCP servers set up for {project}: this project's .mcp.json plus your user-level and imported servers. Each row says which agents use it.",
    "graff, Grok, Devin, Hermes and Antigravity can propose a server in a chat; only you can add it. Exo, Claude Code, Codex, Cursor, OpenCode and Pi don't get these servers.",
};

/// The first line without a project (`pageEveryProject`).
pub const page_every_project = "MCP servers set up for every project: your user-level and imported servers. Pick a project to include its .mcp.json. Each row says which agents use it.";
/// The first line from an engine that doesn't say what agents get, with a
/// project (`{project}`), then without (`pageWithoutAgents`): no claim the
/// rows can't back.
pub const page_without_agents = [2][]const u8{
    "MCP servers set up for {project}: this project's .mcp.json plus your user-level and imported servers.",
    "MCP servers set up for every project: your user-level and imported servers. Pick a project to include its .mcp.json.",
};
/// What Reconnect does, in its tooltip (`reconnectTip`).
pub const reconnect_tip = "Reconnect refreshes the tools the next turn sees.";

/// The page's first line: for `project` (none: every project), with the
/// rows' claim only when the engine `reported` what agents get.
pub fn pageFirst(a: Allocator, project: ?[]const u8, reported: bool) ![]const u8 {
    const p = project orelse return if (reported) page_every_project else page_without_agents[1];
    return std.mem.replaceOwned(u8, a, if (reported) page_lines[0] else page_without_agents[0], "{project}", p);
}

/// The vector's `words`, as the desktop draws them.
pub const words = struct {
    pub const used_by = "Used by {s}";
    pub const used_by_only = "Used by {s} only: {s}";
    pub const used_by_not = "Used by {s} · not {s}";
    pub const used_by_none = "Used by no agent";
    pub const once_signed_in = "{s} once you sign in";
    pub const withheld = "Not given to {s}: {s}.";
    pub const withheld_command = "Not given to {s}: {s} keeps its own sign-in. Add it to {s}, then run:";
    pub const withheld_commands = "Not given to {s}: each keeps its own sign-in. Add {s} to each, then run:";
};

/// The heading over a drawer's withheld lines.
pub const other_agents = "Other agents";

const eql = std.mem.eql;

/// An agent's name as a person reads it (`HarnessId`'s wire name in).
pub fn agentName(id: []const u8) []const u8 {
    const names = [_][2][]const u8{
        .{ "graff", "graff" },             .{ "grok", "Grok" },                         .{ "devin", "Devin" },
        .{ "hermes", "Hermes" },           .{ "antigravity", "Antigravity" },           .{ "exo", "Exo" },
        .{ "claude-code", "Claude Code" }, .{ "codex", "Codex" },                       .{ "cursor", "Cursor" },
        .{ "opencode", "OpenCode" },       .{ "pi", "Pi" },                             .{ "mock", "Mock" },
        .{ "gemini", "Gemini CLI" },       .{ "github-copilot-cli", "GitHub Copilot" }, .{ "local-acp", "Local ACP" },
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

fn withholds(d: Decision) bool {
    return eql(u8, d.decision, "withhold");
}

/// A withhold's reason as the desktop words it: one this build doesn't
/// know, or none, is `unknown` ("Harness can't tell why"); a sign-in whose
/// command Harness doesn't know is `sign_in_no_login`.
fn reasonOf(d: Decision) []const u8 {
    const r = d.reason orelse return "unknown";
    if (eql(u8, r, "sign_in") and login(d.agent) == null) return "sign_in_no_login";
    for (known_reasons) |k| if (eql(u8, k, r)) return r;
    return "unknown";
}

const known_reasons = [_][]const u8{
    "no_mechanism",   "not_yet",       "off",     "project_scope", "imported",      "session",
    "unknown_source", "reserved_name", "sign_in", "no_http",       "agent_has_own", "unreadable",
};

/// `a`, `a and b`, `a, b and c`; with `or` in place of `and`: `a or b`.
fn joinWith(a: Allocator, items: []const []const u8, last: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (items, 0..) |item, i| {
        if (i > 0) try out.appendSlice(a, if (i + 1 == items.len) last else ", ");
        try out.appendSlice(a, item);
    }
    return out.items;
}

fn join(a: Allocator, items: []const []const u8) ![]const u8 {
    return joinWith(a, items, " and ");
}

/// What a row whose every withheld agent shares one reason says after
/// "only:" (the vector's `rowReasons`); none for a reason that names an
/// agent or a sign-in, or one that names the server when it isn't known.
fn rowReason(a: Allocator, reason: []const u8, server: ?[]const u8) !?[]const u8 {
    if (eql(u8, reason, "project_scope")) return "it's saved in this project";
    if (eql(u8, reason, "imported")) return "graff brought it in from another agent's settings";
    if (eql(u8, reason, "session")) return "graff added it for one session only";
    if (eql(u8, reason, "unknown_source")) return "CodeGraff can't tell where it's saved";
    if (eql(u8, reason, "reserved_name")) return if (server) |name| try std.fmt.allocPrint(a, "CodeGraff already gives agents a server called {s}", .{name}) else null;
    if (eql(u8, reason, "unreadable")) return "CodeGraff can't read how it's set up";
    if (eql(u8, reason, "unknown")) return "CodeGraff can't tell why";
    return null;
}

/// `usedByFor` without the server's name: a row left out of every other
/// agent for its reserved name then says who it isn't given to instead.
pub fn usedBy(a: Allocator, decisions: []const Decision, state: []const u8) !?[]const u8 {
    return usedByFor(a, null, decisions, state);
}

/// The line under row `server`: "Used by graff, Grok and Devin", "… · not
/// Hermes or Antigravity" when some are left out, "Used by graff only:
/// <why>" when every one left out is left out for one reason that names no
/// agent, "… once you sign in" while the server waits for a sign-in
/// (`state` `needs_login`), "Used by no agent"; none when the engine
/// reported no agents, or every one is left out because the server is off
/// (its row says so). An agent left out because it's off isn't named.
pub fn usedByFor(a: Allocator, server: ?[]const u8, decisions: []const Decision, state: []const u8) !?[]const u8 {
    if (decisions.len == 0) return null;
    var users: std.ArrayList([]const u8) = .empty;
    var left: std.ArrayList([]const u8) = .empty;
    var shared: ?[]const u8 = null;
    var one_reason = true;
    for (decisions) |d| {
        if (uses(d)) {
            try users.append(a, agentName(d.agent));
        } else if (withholds(d)) {
            const reason = reasonOf(d);
            if (eql(u8, reason, "off")) continue;
            try left.append(a, agentName(d.agent));
            if (shared) |r| {
                if (!eql(u8, r, reason)) one_reason = false;
            } else shared = reason;
        }
    }
    if (users.items.len == 0) return if (left.items.len == 0) null else words.used_by_none;
    var who = try join(a, users.items);
    if (eql(u8, state, "needs_login")) who = try std.fmt.allocPrint(a, words.once_signed_in, .{who});
    if (left.items.len == 0) return try std.fmt.allocPrint(a, words.used_by, .{who});
    if (one_reason) if (try rowReason(a, shared.?, server)) |why| return try std.fmt.allocPrint(a, words.used_by_only, .{ who, why });
    return try std.fmt.allocPrint(a, words.used_by_not, .{ who, try joinWith(a, left.items, " or ") });
}

/// The clause after "Not given to <agents>: " in a drawer (the vector's
/// `settingsClauses`), without its full stop: `many` for several agents
/// sharing it, whose words then say "they".
fn settingsClause(a: Allocator, reason: []const u8, agent: []const u8, server: []const u8, many: bool) ![]const u8 {
    const who = agentName(agent);
    if (eql(u8, reason, "off")) return "it's switched off";
    if (eql(u8, reason, "project_scope")) return "it's saved in a project, and CodeGraff gives agents other than graff only your user-level servers";
    if (eql(u8, reason, "imported")) return "graff brought it in from another agent's settings";
    if (eql(u8, reason, "session")) return "graff added it for one session only";
    if (eql(u8, reason, "unknown_source")) return "CodeGraff can't tell where it's saved";
    if (eql(u8, reason, "reserved_name")) return std.fmt.allocPrint(a, "CodeGraff already gives agents a server called {s}", .{server});
    if (eql(u8, reason, "unreadable")) return "CodeGraff can't read how it's set up, so it can't hand it on";
    if (eql(u8, reason, "no_mechanism")) return if (many) "CodeGraff can't hand them MCP servers" else std.fmt.allocPrint(a, "CodeGraff can't hand MCP servers to {s}", .{who});
    if (eql(u8, reason, "not_yet")) return if (many) "CodeGraff doesn't hand them MCP servers yet" else std.fmt.allocPrint(a, "CodeGraff doesn't hand {s} MCP servers yet", .{who});
    if (eql(u8, reason, "no_http")) return if (many) "they can only start local servers, and this one is reached over HTTP" else std.fmt.allocPrint(a, "{s} can only start local servers, and this one is reached over HTTP", .{who});
    if (eql(u8, reason, "sign_in_no_login")) return if (many) "they keep their own sign-in. Add it in their own settings and sign in there" else std.fmt.allocPrint(a, "{s} keeps its own sign-in. Add it in {s}'s own settings and sign in there", .{ who, who });
    if (eql(u8, reason, "agent_has_own")) return if (many) std.fmt.allocPrint(a, "they each have their own server called {s} and use that one", .{server}) else std.fmt.allocPrint(a, "{s} has its own server called {s} and uses that one", .{ who, server });
    // `unknown`: no reason, or one this build doesn't know.
    return "CodeGraff can't tell why";
}

/// One line of a row's drawer: the words, and the agents' own commands to
/// run after them, each a chip of its own under them (design revision M3,
/// third visit B5).
pub const Line = struct {
    text: []const u8,
    commands: []const []const u8 = &.{},
};

/// "Not given to <agents>: <clause>." for the agents Harness doesn't give
/// `server`, in the rows' order: agents left out for one reason share a
/// line, saying "they"; the agents whose sign-in command Harness knows
/// share one of their own ("Grok or Devin: each keeps …"), their commands
/// apart. A server that is off says so on its row; it gets no line here.
pub fn withheldLines(a: Allocator, server: []const u8, decisions: []const Decision) ![]const Line {
    var lines: std.ArrayList(Line) = .empty;
    const done = try a.alloc(bool, decisions.len);
    @memset(done, false);
    for (decisions, 0..) |d, i| {
        if (done[i] or !withholds(d)) continue;
        const reason = reasonOf(d);
        if (eql(u8, reason, "off")) continue;
        if (eql(u8, reason, "sign_in")) {
            var who: std.ArrayList([]const u8) = .empty;
            var commands: std.ArrayList([]const u8) = .empty;
            for (decisions[i..], i..) |other, j| {
                if (done[j] or !withholds(other) or !eql(u8, reasonOf(other), "sign_in")) continue;
                try who.append(a, agentName(other.agent));
                try commands.append(a, try std.fmt.allocPrint(a, "{s}{s}", .{ login(other.agent).?, server }));
                done[j] = true;
            }
            const text = if (who.items.len == 1)
                try std.fmt.allocPrint(a, words.withheld_command, .{ who.items[0], who.items[0], who.items[0] })
            else
                try std.fmt.allocPrint(a, words.withheld_commands, .{ try joinWith(a, who.items, " or "), server });
            try lines.append(a, .{ .text = text, .commands = commands.items });
            continue;
        }
        var who: std.ArrayList([]const u8) = .empty;
        try who.append(a, agentName(d.agent));
        for (decisions[i + 1 ..], i + 1..) |other, j| {
            if (done[j] or !withholds(other) or !eql(u8, reasonOf(other), reason)) continue;
            try who.append(a, agentName(other.agent));
            done[j] = true;
        }
        const words_of = try settingsClause(a, reason, d.agent, server, who.items.len > 1);
        try lines.append(a, .{ .text = try std.fmt.allocPrint(a, words.withheld, .{ try join(a, who.items), words_of }) });
    }
    return lines.items;
}

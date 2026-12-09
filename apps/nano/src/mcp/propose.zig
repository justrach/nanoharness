//! `propose_mcp_server` (docs/test-plans/mcp-propose-tool.md): an agent
//! proposes an MCP server and the person decides. Nothing is read or written
//! here: the tool sends the engine `ProposeMcpServer` for its own chat, which
//! reads the text with Settings' parser, asks the person in that chat and
//! waits; this words the engine's answer for the agent
//! (`protocol/desktop/mcp-propose.json` `replies`). The agent's `text` can
//! hold secrets, so no result ever repeats it.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const u = @import("util.zig");
const tools = @import("tools.zig");
const Value = json.Value;

pub const name = "propose_mcp_server";
pub const method = "ProposeMcpServer";

pub fn call(c: *tools.Ctx, args: Value) !Value {
    // Unknown fields (chat, chatId, cwd, previewId, waitMs, targetDeviceId)
    // are refused: the chat is this server's own, where it is saved is the
    // chat's, and the wait is the engine's.
    try tools.decode(c, args, "ProposeMcpServerArgs", &.{
        .{ .name = "text", .kind = .string, .required = true },
        .{ .name = "name", .kind = .opt_string },
        .{ .name = "scope", .kind = .opt_string },
        .{ .name = "reason", .kind = .opt_string },
    }, true);
    const chat_id = c.t.origin.chat_id orelse return c.failMsg("propose_mcp_server needs a chat context: this server is not running inside a chat");
    const scope = tools.argStr(args, "scope");
    if (scope) |sc| if (!std.mem.eql(u8, sc, "project") and !std.mem.eql(u8, sc, "user")) {
        return c.fail("invalid arguments: unknown variant `{s}`, expected `project` or `user`", .{sc});
    };
    var p = u.obj(c.a);
    try p.put("chatId", u.s(chat_id));
    // Minted per invocation: the link's one resend after a reconnect carries
    // the same id, so the engine joins it to the open proposal.
    try p.put("id", u.s(try tools.newId(c)));
    try p.put("text", u.s(tools.argStr(args, "text").?));
    if (tools.argStr(args, "name")) |n| try p.put("name", u.s(n));
    if (scope) |sc| try p.put("scope", u.s(sc));
    if (tools.argStr(args, "reason")) |r| try p.put("reason", u.s(r));
    const reply = try c.call(method, p.value());
    const worded = try toolText(c.a, reply);
    if (worded.is_error) return c.failMsg(worded.text);
    return u.s(worded.text);
}

/// What the agent reads for the engine's `McpProposalReply`.
pub const Worded = struct { text: []const u8, is_error: bool };

pub const declined_text = "The person chose not to add it, so nothing was added. Don't propose it again unless they ask for it.";
pub const timed_out_text = "The person didn't answer, so nothing was added and the question was closed. Don't propose it again unless they ask for it.";
pub const failed_lead = "The person said yes, but it wasn't saved: ";

/// A server's state as Settings words it (`stateWords`).
pub fn stateWords(state: []const u8) []const u8 {
    const table = [_][2][]const u8{
        .{ "ready", "Connected" },
        .{ "on_demand", "Starts on first use" },
        .{ "connecting", "Connecting" },
        .{ "failed", "Failed" },
        .{ "needs_login", "Sign-in required" },
        .{ "off", "Off" },
        .{ "opt_in", "Off (optional)" },
        .{ "not_started", "Not started" },
    };
    for (table) |row| if (std.mem.eql(u8, row[0], state)) return row[1];
    return "Not checked yet";
}

pub fn toolText(a: Allocator, reply: Value) !Worded {
    const outcome = u.str(reply, "outcome") orelse "";
    const eq = std.mem.eql;
    if (eq(u8, outcome, "added")) return .{ .text = try added(a, reply), .is_error = false };
    if (eq(u8, outcome, "declined")) return .{ .text = declined_text, .is_error = false };
    if (eq(u8, outcome, "timedOut")) return .{ .text = timed_out_text, .is_error = false };
    if (eq(u8, outcome, "withdrawn")) return .{ .text = u.str(reply, "message") orelse "Nothing was added.", .is_error = false };
    if (eq(u8, outcome, "failed")) return .{ .text = try std.mem.concat(a, u8, &.{ failed_lead, u.str(reply, "message") orelse "" }), .is_error = true };
    if (eq(u8, outcome, "refused")) {
        const problem = u.get(reply, "problem") orelse .null;
        return .{ .text = u.str(problem, "message") orelse "The engine refused the proposal.", .is_error = true };
    }
    return .{ .text = "ProposeMcpServer: unexpected reply", .is_error = true };
}

/// "The person added a, b and c. They are saved in <file>, for this project.
/// a: Connected. … Their tools reach you once they connect, from your next
/// step."
fn added(a: Allocator, reply: Value) ![]const u8 {
    const servers = u.array(reply, "servers") orelse &.{};
    var names: std.ArrayList([]const u8) = .empty;
    for (servers) |s| if (u.str(s, "name")) |n| try names.append(a, n);
    const one = names.items.len == 1;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "The person added ");
    for (names.items, 0..) |n, i| {
        if (i > 0) try out.appendSlice(a, if (i + 1 == names.items.len) " and " else ", ");
        try out.appendSlice(a, n);
    }
    const where = if (std.mem.eql(u8, u.str(reply, "scope") orelse "", "user")) "all projects" else "this project";
    try out.print(a, ". {s} saved in {s}, for {s}.", .{ if (one) "It is" else "They are", u.str(reply, "savedTo") orelse "", where });
    for (servers) |s| {
        const n = u.str(s, "name") orelse continue;
        try out.print(a, " {s}: {s}.", .{ n, stateWords(u.str(s, "state") orelse "") });
    }
    // An agent Harness restarts to hand servers (not graff): the engine's
    // words for when they reach it, or why one doesn't (mcp-agents A8).
    if (u.str(reply, "reach")) |reach| {
        try out.print(a, " {s}", .{reach});
        return out.items;
    }
    try out.appendSlice(a, if (one)
        " Its tools reach you once it connects, from your next step."
    else
        " Their tools reach you once they connect, from your next step.");
    return out.items;
}

//! Settings › MCP servers' words for what each agent gets of a server
//! (docs/test-plans/mcp-agents.md, A9): the "Used by …" line under a row,
//! the "Not given to …" lines in its drawer, and the page's two lines about
//! which agents propose servers and which get them. The engine decides
//! (each `ListMcpServers` row's `agents`, by the rule in
//! `crates/proto/src/mcp_agents.rs`); this only words its decisions.
//! `protocol/desktop/mcp-agents.json` pins the words (`rows`, `page`,
//! `clauses`, `words`); `mcp_agents_tests.zig` runs it.
//!
//! STUB (test author): the implementer writes these.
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
pub const page_lines = [2][]const u8{ "", "" };

/// "Used by graff, Grok and Devin", or none when no agent uses it.
pub fn usedBy(a: Allocator, decisions: []const Decision) !?[]const u8 {
    _ = a;
    _ = decisions;
    // STUB
    return null;
}

/// "Not given to <agents>: <clause>." for each agent Harness doesn't give
/// `server` (agents sharing a clause in one line), in the rows' order.
pub fn withheldLines(a: Allocator, server: []const u8, decisions: []const Decision) ![]const []const u8 {
    _ = a;
    _ = server;
    _ = decisions;
    // STUB
    return &.{};
}

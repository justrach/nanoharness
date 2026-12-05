//! What a `harness mcp` offers (docs/test-plans/mcp-agents.md, A6): every
//! tool (graff's, a terminal's), only `propose_mcp_server` (the agents
//! other than graff, `HARNESS_MCP_PROFILE=propose`), or nothing (a value
//! this build doesn't know: fail closed). The engine's allowlist for the
//! run's token says the same again.
const std = @import("std");

pub const env_name = "HARNESS_MCP_PROFILE";
/// The profile's one value (`harness_proto::mcp_agents::PROPOSE_PROFILE`).
pub const propose_value = "propose";
/// The one tool a `propose` server offers.
pub const propose_tool = "propose_mcp_server";

pub const Profile = enum { full, propose, none };

/// The profile `HARNESS_MCP_PROFILE` names: unset or blank is `full`,
/// `propose` is `propose`, anything else is `none`.
pub fn fromEnv(value: ?[]const u8) Profile {
    const v = std.mem.trim(u8, value orelse return .full, " \t\r\n");
    if (v.len == 0) return .full;
    if (std.mem.eql(u8, v, propose_value)) return .propose;
    return .none;
}

/// Whether `profile` offers the tool `name`.
pub fn allows(profile: Profile, name: []const u8) bool {
    return switch (profile) {
        .full => true,
        .propose => std.mem.eql(u8, name, propose_tool),
        .none => false,
    };
}

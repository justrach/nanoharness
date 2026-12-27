//! What a `harness mcp` offers (docs/test-plans/mcp-agents.md, A6, and
//! docs/test-plans/agent-open-preview.md): every tool (graff's, a terminal's),
//! the six chat-scoped tools (agents other than graff,
//! `HARNESS_MCP_PROFILE=propose`), or nothing (a value this build doesn't
//! know: fail closed). The engine's allowlist for the run's token says the
//! same again.
const std = @import("std");

pub const env_name = "HARNESS_MCP_PROFILE";
/// The profile's one value (`harness_proto::mcp_agents::PROPOSE_PROFILE`).
pub const propose_value = "propose";
pub const propose_tool = "propose_mcp_server";
/// The six chat-scoped tools a `propose` server offers.
pub const propose_tools = [_][]const u8{
    "propose_mcp_server",
    "open_preview",
    "show_image",
    "show_visual",
    "create_artifact",
    "update_artifact",
};
pub const propose_summary =
    "propose_mcp_server, open_preview, show_image, show_visual, create_artifact, and update_artifact";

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
        .propose => blk: {
            for (propose_tools) |allowed| {
                if (std.mem.eql(u8, name, allowed)) break :blk true;
            }
            break :blk false;
        },
        .none => false,
    };
}

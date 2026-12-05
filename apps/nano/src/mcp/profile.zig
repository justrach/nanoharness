//! What a `harness mcp` offers (docs/test-plans/mcp-agents.md, A6): every
//! tool (graff's, a terminal's), only `propose_mcp_server` (the agents
//! other than graff, `HARNESS_MCP_PROFILE=propose`), or nothing (a value
//! this build doesn't know: fail closed). The engine's allowlist for the
//! run's token says the same again.
//!
//! STUB (test author): the implementer writes `fromEnv` and `allows`.
const std = @import("std");

pub const env_name = "HARNESS_MCP_PROFILE";

pub const Profile = enum { full, propose, none };

/// The profile `HARNESS_MCP_PROFILE` names: unset or blank is `full`,
/// `propose` is `propose`, anything else is `none`.
pub fn fromEnv(value: ?[]const u8) Profile {
    _ = value;
    // STUB
    return .full;
}

/// Whether `profile` offers the tool `name`.
pub fn allows(profile: Profile, name: []const u8) bool {
    _ = profile;
    _ = name;
    // STUB
    return true;
}

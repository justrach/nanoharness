//! Fallback backend for platforms without native Computer Use support yet.
//! Zero `nanoui` dependency.
const mcp = @import("mcp.zig");
const tools = @import("tools.zig");

pub const None = struct {
    pub fn backend(n: *None) mcp.Backend {
        return .{ .ptr = n, .call = call };
    }

    fn call(_: *anyopaque, _: tools.Tool, _: tools.Args, reply: *mcp.Reply) void {
        reply.fail("Harness Computer Use controls macOS so far; Linux and Windows are not supported yet.");
    }
};

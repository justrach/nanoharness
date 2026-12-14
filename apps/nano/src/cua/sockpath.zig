//! Where Harness listens and `harness cua mcp` / `harness cua ctl` connect:
//! a Unix socket only this user can open, in Application Support on macOS,
//! XDG_RUNTIME_DIR on Linux; NANOCUA_SOCKET overrides it. Zero `nanoui`.
const std = @import("std");
const builtin = @import("builtin");

const posix = builtin.os.tag != .windows;

extern "c" fn mkdir(path: [*:0]const u8, mode: c_uint) c_int;
extern "c" fn getuid() c_uint;

/// The user's real home, not $HOME: Harness runs graff with HOME set per account,
/// and every program on one Mac has to find the one app.
pub fn realHome() ?[]const u8 {
    if (comptime builtin.os.tag != .macos) return null;
    const entry = std.c.getpwuid(getuid()) orelse return null;
    return std.mem.span(entry.dir orelse return null);
}

pub fn path(buf: []u8, env: *const std.process.Environ.Map, real_home: ?[]const u8) ![:0]const u8 {
    if (env.get("NANOCUA_SOCKET")) |p| return std.fmt.bufPrintSentinel(buf, "{s}", .{p}, 0);
    if (comptime builtin.os.tag == .macos) {
        const home = real_home orelse env.get("HOME") orelse return error.NoHome;
        return std.fmt.bufPrintSentinel(buf, "{s}/Library/Application Support/nanocua/mcp.sock", .{home}, 0);
    }
    if (env.get("XDG_RUNTIME_DIR")) |d| return std.fmt.bufPrintSentinel(buf, "{s}/nanocua.sock", .{d}, 0);
    if (comptime builtin.os.tag == .windows) return error.Unsupported;
    return std.fmt.bufPrintSentinel(buf, "/tmp/nanocua-{d}.sock", .{getuid()}, 0);
}

/// Recursively creates the socket's parent directories (`mkdir -p` semantics,
/// mode 0o700 so only this user can traverse/open the socket directory).
pub fn makeDir(p: []const u8) void {
    if (comptime !posix) return;
    const dir = std.fs.path.dirname(p) orelse return;
    if (dir.len == 0 or dir.len >= 4096) return;
    var buf: [4096]u8 = undefined;
    @memcpy(buf[0..dir.len], dir);
    buf[dir.len] = 0;

    var i: usize = 0;
    if (buf[0] == '/') i = 1;
    while (i < dir.len) : (i += 1) {
        if (buf[i] == '/') {
            buf[i] = 0;
            _ = mkdir(@ptrCast(&buf), 0o700);
            buf[i] = '/';
        }
    }
    _ = mkdir(@ptrCast(&buf), 0o700);
}

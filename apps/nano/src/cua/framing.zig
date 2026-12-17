//! NDJSON line framing and blocking fd writes shared between the CUA socket
//! server, stdio proxy, and `harness cua ctl` (zero `nanoui` dependency).
const std = @import("std");
const builtin = @import("builtin");

pub const posix_supported = builtin.os.tag == .macos or (builtin.os.tag == .linux and !builtin.abi.isAndroid());

/// Lines out of a stream of bytes; a line longer than `max` closes it.
pub const Lines = struct {
    pub const max = 32 << 20;
    buf: std.ArrayList(u8) = .empty,

    /// Calls `f(ctx, line)` for each whole line in what came; false if a
    /// line grew too long.
    pub fn feed(l: *Lines, gpa: std.mem.Allocator, bytes: []const u8, ctx: anytype, comptime f: fn (@TypeOf(ctx), []const u8) void) bool {
        l.buf.appendSlice(gpa, bytes) catch return false;
        var start: usize = 0;
        while (std.mem.indexOfScalarPos(u8, l.buf.items, start, '\n')) |nl| {
            f(ctx, std.mem.trimEnd(u8, l.buf.items[start..nl], "\r"));
            start = nl + 1;
        }
        const rest = l.buf.items.len - start;
        std.mem.copyForwards(u8, l.buf.items[0..rest], l.buf.items[start..]);
        l.buf.shrinkRetainingCapacity(rest);
        return rest <= max;
    }

    pub fn deinit(l: *Lines, gpa: std.mem.Allocator) void {
        l.buf.deinit(gpa);
    }
};

/// Writes all of `bytes`, waiting for a slow reader; false once it's gone.
pub fn writeAll(fd: c_int, bytes: []const u8) bool {
    if (comptime !posix_supported) return false;
    var rest = bytes;
    while (rest.len > 0) {
        const n = std.c.write(fd, rest.ptr, rest.len);
        if (n < 0 and std.c._errno().* == @backingInt(std.c.E.INTR)) continue;
        if (n <= 0) return false;
        rest = rest[@intCast(n)..];
    }
    return true;
}

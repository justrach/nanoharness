//! Finding an engine built by Cargo, shared by Nano and the CLI launcher.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const profiles = [_][]const u8{ "app-dev", "dist", "release", "debug", "headless" };

/// The documented development build runs Cargo from the checkout root, then
/// starts Nano from apps/nano. Only infer a checkout for this build layout.
fn checkoutRoot(dir: []const u8) ?[]const u8 {
    var path = dir;
    for ([_][]const u8{ "bin", "zig-out", "nano", "apps" }) |part| {
        if (!std.ascii.eqlIgnoreCase(std.fs.path.basename(path), part)) return null;
        path = std.fs.path.dirname(path) orelse return null;
    }
    return path;
}

/// Place configured builds after a packaged sibling but before PATH. Accept
/// relative paths from the checkout root or the current working directory.
pub fn appendConfigured(gpa: Allocator, out: *std.ArrayList([]u8), env: *const std.process.Environ.Map, dir: ?[]const u8, name: []const u8) !void {
    const target = env.get("CARGO_TARGET_DIR") orelse return;
    if (target.len == 0) return;
    if (!std.fs.path.isAbsolute(target)) {
        if (checkoutRoot(dir orelse "")) |root| {
            try appendProfiles(gpa, out, root, target, name);
        }
    }
    try appendProfiles(gpa, out, "", target, name);
}

fn appendProfiles(gpa: Allocator, out: *std.ArrayList([]u8), root: []const u8, target: []const u8, name: []const u8) !void {
    try out.ensureUnusedCapacity(gpa, profiles.len);
    for (profiles) |profile| {
        out.appendAssumeCapacity(try std.fs.path.join(gpa, &.{ root, target, profile, name }));
    }
}

pub fn executable(gpa: Allocator, path: []const u8) bool {
    if (comptime builtin.os.tag == .windows) {
        // A user's profile directory need not fit the system ANSI code page.
        const wide = std.unicode.utf8ToUtf16LeAllocZ(gpa, path) catch return false;
        defer gpa.free(wide);
        const w = struct {
            extern "c" fn _waccess(p: [*:0]const u16, mode: c_int) c_int;
        };
        return w._waccess(wide, 0) == 0;
    }
    const z = gpa.dupeSentinel(u8, path, 0) catch return false;
    defer gpa.free(z);
    return std.c.access(z, std.c.X_OK) == 0;
}

//! `harness://open/folder?path=…`: open a folder on this computer as a
//! project. The link comes from another process (the `codegraff` command,
//! or anything else that can open a URL), so it is untrusted input.
const std = @import("std");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

pub const prefix = "harness://open/folder?";

pub const Rejection = enum { not_folder_link, malformed, not_absolute, not_normalized, too_long, unsafe_character };
pub const Parsed = union(enum) { ok: []u8, rejected: Rejection };

pub fn isFolderLink(url: []const u8) bool {
    _ = url;
    return false;
}

pub fn parse(gpa: Allocator, url: []const u8) Parsed {
    _ = gpa;
    _ = url;
    return .{ .rejected = .not_folder_link };
}

pub const Kind = enum { directory, missing, not_directory, not_canonical };

pub fn check(io: std.Io, gpa: Allocator, path: []const u8) Kind {
    _ = io;
    _ = gpa;
    _ = path;
    return .missing;
}

pub const State = struct {
    pending: ?[]u8 = null,

    pub fn deinit(s: *State, gpa: Allocator) void {
        if (s.pending) |p| gpa.free(p);
        s.* = .{};
    }
};

pub fn request(a: *App, url: []const u8) void {
    _ = a;
    _ = url;
}

pub fn settle(a: *App) void {
    _ = a;
}

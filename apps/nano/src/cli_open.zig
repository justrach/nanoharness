//! `codegraff [FOLDER]`: the rules for turning the command line into what
//! the running (or launching) app is handed. Pure where it can be, so tests
//! call them directly; `cli_main.runHeaded` does the spawning.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// What a `codegraff [ARG]` command line asks for.
pub const Resolved = union(enum) {
    /// No argument: bring the app forward, open nothing.
    bring_forward,
    /// The `harness://` link to hand the app.
    route: []const u8,
    /// Nothing exists at the path given.
    missing,
    /// Something exists there, but it is not a folder.
    not_directory,
    /// The path could not be resolved for another reason.
    unreadable: anyerror,
};

pub fn resolve(io: Io, arena: Allocator, base: Io.Dir, arg: ?[]const u8) Resolved {
    _ = io;
    _ = arena;
    _ = base;
    _ = arg;
    return .{ .unreadable = error.Unimplemented };
}

pub fn folderRoute(arena: Allocator, abs: []const u8) ![]u8 {
    _ = arena;
    _ = abs;
    return error.Unimplemented;
}

pub fn macOpenArgv(arena: Allocator, bundle: []const u8, route: ?[]const u8) ![]const []const u8 {
    _ = arena;
    _ = bundle;
    _ = route;
    return error.Unimplemented;
}

pub fn failure(arena: Allocator, prog: []const u8, arg: []const u8, r: Resolved) ?[]const u8 {
    _ = arena;
    _ = prog;
    _ = arg;
    _ = r;
    return null;
}

pub const Waited = union(enum) { exited: u8, signaled, timed_out };

pub fn waitWithDeadline(io: Io, pid: std.process.Child.Id, timeout_ms: u32) Waited {
    _ = io;
    _ = pid;
    _ = timeout_ms;
    return .signaled;
}

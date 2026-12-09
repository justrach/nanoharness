//! `codegraff [FOLDER]`: the rules for turning the command line into what
//! the running (or launching) app is handed. Pure where it can be, so tests
//! call them directly; `cli_main.runHeaded` does the spawning.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// How long `open` may take to hand the link over (and launch the app on a
/// cold start) before the command gives up and says so.
pub const open_timeout_ms: u32 = 20_000;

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

/// `arg` relative to `base` (the shell's folder), resolved to the real path
/// of an existing folder: `.`, `..`, symlinks and `~`-free relative paths
/// all end as the one absolute path the app accepts.
pub fn resolve(io: Io, arena: Allocator, base: Io.Dir, arg: ?[]const u8) Resolved {
    const a = arg orelse return .bring_forward;
    if (std.mem.startsWith(u8, a, "harness://")) return .{ .route = a };
    // An empty argument must not quietly mean the shell's folder.
    if (a.len == 0) return .missing;
    const real = base.realPathFileAlloc(io, a, arena) catch |e| return switch (e) {
        error.FileNotFound, error.NotDir => .missing,
        else => .{ .unreadable = e },
    };
    const stat = Io.Dir.cwd().statFile(io, real, .{}) catch |e| return switch (e) {
        error.FileNotFound, error.NotDir => .missing,
        else => .{ .unreadable = e },
    };
    if (stat.kind != .directory) return .not_directory;
    return .{ .route = folderRoute(arena, real) catch |e| return .{ .unreadable = e } };
}

/// `harness://open/folder?path=…`, every byte but [A-Za-z0-9-_.~] escaped
/// (what `app_open_folder.parse` reads back).
pub fn folderRoute(arena: Allocator, abs: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "harness://open/folder?path=");
    for (abs) |b| {
        if (std.ascii.isAlphanumeric(b) or b == '-' or b == '_' or b == '.' or b == '~') {
            try out.append(arena, b);
        } else try out.print(arena, "%{X:0>2}", .{b});
    }
    return out.toOwnedSlice(arena);
}

/// LaunchServices delivers the link to a running app as an open-URL event
/// and launches the app first when it is not running. `--env` is never
/// passed: `open` refuses it for a running app and then hands over nothing.
pub fn macOpenArgv(arena: Allocator, bundle: []const u8, route: ?[]const u8) ![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{ "/usr/bin/open", "-a", bundle });
    if (route) |r| try argv.append(arena, r);
    return argv.toOwnedSlice(arena);
}

/// The terminal message for a command line that hands nothing over, or
/// null when there is something to hand over.
pub fn failure(arena: Allocator, prog: []const u8, arg: []const u8, r: Resolved) ?[]const u8 {
    return switch (r) {
        .bring_forward, .route => null,
        .missing => std.fmt.allocPrint(arena, "{s}: no such folder: {s}\nPass a folder that exists, for example `{s} .` for the current one.\n", .{ prog, arg, prog }) catch "error: no such folder\n",
        .not_directory => std.fmt.allocPrint(arena, "{s}: not a folder: {s}\nPass a folder that exists; for a file, pass the folder that holds it.\n", .{ prog, arg }) catch "error: not a folder\n",
        .unreadable => |e| std.fmt.allocPrint(arena, "{s}: could not open {s}: {t}\nPass a folder that exists and that you can read.\n", .{ prog, arg, e }) catch "error: could not open the folder\n",
    };
}

pub const Waited = union(enum) { exited: u8, signaled, timed_out };

/// Wait for `pid` at most `timeout_ms`; past it, kill and reap it so the
/// command never hangs on an app that does not answer.
pub fn waitWithDeadline(io: Io, pid: std.process.Child.Id, timeout_ms: u32) Waited {
    // Windows hands nothing to a running app; the launcher waits on its own child.
    if (comptime builtin.os.tag == .windows) return .signaled else return waitPosix(io, pid, timeout_ms);
}

fn waitPosix(io: Io, pid: std.posix.pid_t, timeout_ms: u32) Waited {
    const start = Io.Timestamp.now(io, .awake);
    var status: c_int = 0;
    while (true) {
        const rc = std.c.waitpid(pid, &status, std.c.W.NOHANG);
        if (rc == pid) return decode(status);
        if (rc == -1) {
            if (std.c._errno().* == @backingInt(std.c.E.INTR)) continue;
            return .signaled;
        }
        if (start.untilNow(io, .awake).toMilliseconds() >= timeout_ms) {
            _ = std.c.kill(pid, std.c.SIG.KILL);
            while (std.c.waitpid(pid, &status, 0) == -1) {
                if (std.c._errno().* != @backingInt(std.c.E.INTR)) break;
            }
            return .timed_out;
        }
        Io.sleep(io, .fromMilliseconds(20), .awake) catch {};
    }
}

fn decode(status: c_int) Waited {
    const s: u32 = @bitCast(status);
    if (std.c.W.IFEXITED(s)) return .{ .exited = std.c.W.EXITSTATUS(s) };
    return .signaled;
}

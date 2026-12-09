//! The rules behind `codegraff [FOLDER]`: what the command resolves and
//! hands over (`cli_open.zig`), and what the app accepts from the link
//! (`app_open_folder.zig`). Synthetic temporary folders only.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const cli = @import("cli_open.zig");
const folder = @import("app_open_folder.zig");

const Fixture = struct {
    tmp: testing.TmpDir,
    arena: std.heap.ArenaAllocator,
    root: []const u8,

    fn init(f: *Fixture) !void {
        f.tmp = testing.tmpDir(.{});
        f.arena = .init(testing.allocator);
        const io = testing.io;
        try f.tmp.dir.createDirPath(io, "Synthetic notebook/src");
        try f.tmp.dir.createDirPath(io, "Synthetic café 東京");
        try f.tmp.dir.writeFile(io, .{ .sub_path = "Synthetic notebook/readme.txt", .data = "synthetic" });
        f.root = try f.tmp.dir.realPathFileAlloc(io, ".", f.arena.allocator());
    }
    fn deinit(f: *Fixture) void {
        f.arena.deinit();
        f.tmp.cleanup();
    }
    fn path(f: *Fixture, sub: []const u8) ![]const u8 {
        return std.fs.path.join(f.arena.allocator(), &.{ f.root, sub });
    }
};

/// The path the app reads back out of what the command resolved.
fn handedPath(r: cli.Resolved) ![]u8 {
    const route = switch (r) {
        .route => |u| u,
        else => return error.NotARoute,
    };
    return switch (folder.parse(testing.allocator, route)) {
        .ok => |p| p,
        .rejected => error.Rejected,
    };
}

test "cli open resolves relative folders to the absolute real path the app accepts" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const io = testing.io;
    const arena = f.arena.allocator();
    const want = try f.path("Synthetic notebook");
    var base = try f.tmp.dir.openDir(io, "Synthetic notebook", .{});
    defer base.close(io);
    var src = try f.tmp.dir.openDir(io, "Synthetic notebook/src", .{});
    defer src.close(io);
    try f.tmp.dir.symLink(io, "Synthetic notebook", "notebook link", .{ .is_directory = true });
    const cases = [_]struct { base: std.Io.Dir, arg: []const u8 }{
        .{ .base = base, .arg = "." },
        .{ .base = base, .arg = "./" },
        .{ .base = src, .arg = ".." },
        .{ .base = src, .arg = "../src/.." },
        .{ .base = f.tmp.dir, .arg = "Synthetic notebook" },
        .{ .base = f.tmp.dir, .arg = "notebook link" },
        .{ .base = f.tmp.dir, .arg = want },
    };
    for (cases) |c| {
        const got = try handedPath(cli.resolve(io, arena, c.base, c.arg));
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(want, got);
        try testing.expectEqual(folder.Kind.directory, folder.check(io, testing.allocator, got));
    }
}

test "cli open encodes spaces and non-ASCII so the app decodes the same path" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const io = testing.io;
    const arena = f.arena.allocator();
    const want = try f.path("Synthetic café 東京");
    const r = cli.resolve(io, arena, f.tmp.dir, "Synthetic café 東京");
    const route = r.route;
    try testing.expect(std.mem.startsWith(u8, route, folder.prefix));
    for (route) |b| try testing.expect(b > ' ' and b < 0x7F);
    const got = try handedPath(r);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
    try testing.expectEqualStrings(route, try cli.folderRoute(arena, want));
}

test "cli open refuses a missing path or a file with a message that names it and the remedy" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const io = testing.io;
    const arena = f.arena.allocator();
    const missing = cli.resolve(io, arena, f.tmp.dir, "No such folder");
    try testing.expect(missing == .missing);
    const file = cli.resolve(io, arena, f.tmp.dir, "Synthetic notebook/readme.txt");
    try testing.expect(file == .not_directory);
    // An empty argument does not quietly mean the shell's folder; a path
    // through a file is missing, not a folder.
    try testing.expect(cli.resolve(io, arena, f.tmp.dir, "") == .missing);
    try testing.expect(cli.resolve(io, arena, f.tmp.dir, "Synthetic notebook/readme.txt/src") == .missing);
    for ([_]struct { arg: []const u8, r: cli.Resolved, says: []const u8 }{
        .{ .arg = "No such folder", .r = missing, .says = "no such folder" },
        .{ .arg = "Synthetic notebook/readme.txt", .r = file, .says = "not a folder" },
    }) |c| {
        const msg = cli.failure(arena, "codegraff", c.arg, c.r) orelse return error.NoMessage;
        try testing.expect(std.mem.startsWith(u8, msg, "codegraff: "));
        try testing.expect(std.mem.indexOf(u8, msg, c.arg) != null);
        try testing.expect(std.mem.indexOf(u8, msg, c.says) != null);
        try testing.expect(std.mem.indexOf(u8, msg, "folder that exists") != null);
        try testing.expect(std.mem.endsWith(u8, msg, "\n"));
    }
    // A request that will be handed over has nothing to report.
    try testing.expect(cli.failure(arena, "codegraff", "x", .bring_forward) == null);
    try testing.expect(cli.failure(arena, "codegraff", "x", .{ .route = "harness://open/folder?path=%2Fx" }) == null);
}

test "cli open with no argument only brings the app forward and passes links through" {
    const io = testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expect(cli.resolve(io, arena, std.Io.Dir.cwd(), null) == .bring_forward);
    const chat = "harness://open/chat/synthetic?workspace=0000000000000000";
    try testing.expectEqualStrings(chat, cli.resolve(io, arena, std.Io.Dir.cwd(), chat).route);
    const argv = try cli.macOpenArgv(arena, "/Applications/CodeGraff.app", null);
    try testing.expectEqual(@as(usize, 3), argv.len);
    try testing.expectEqualStrings("/usr/bin/open", argv[0]);
    try testing.expectEqualStrings("-a", argv[1]);
    try testing.expectEqualStrings("/Applications/CodeGraff.app", argv[2]);
}

// `open --env` can't set the environment of an app that is already running
// ("…was already running and so the additional environment variables could
// not be set"). The link alone reaches a running app and a cold start alike.
test "cli open hands the folder link to LaunchServices without --env" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const route = try cli.folderRoute(arena, "/synthetic/Synthetic notebook");
    try testing.expectEqualStrings("harness://open/folder?path=%2Fsynthetic%2FSynthetic%20notebook", route);
    const argv = try cli.macOpenArgv(arena, "/Applications/CodeGraff.app", route);
    try testing.expectEqual(@as(usize, 4), argv.len);
    try testing.expectEqualStrings("/usr/bin/open", argv[0]);
    try testing.expectEqualStrings("-a", argv[1]);
    try testing.expectEqualStrings("/Applications/CodeGraff.app", argv[2]);
    try testing.expectEqualStrings(route, argv[3]);
    for (argv) |arg| {
        try testing.expect(!std.mem.eql(u8, arg, "--env"));
        try testing.expect(!std.mem.startsWith(u8, arg, "HARNESS_"));
    }
}

test "cli open stops waiting for an app that does not answer" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const io = testing.io;
    const quick = try std.process.spawn(io, .{ .argv = &.{"/usr/bin/true"} });
    try testing.expectEqual(cli.Waited{ .exited = 0 }, cli.waitWithDeadline(io, quick.id.?, 10_000));
    const failing = try std.process.spawn(io, .{ .argv = &.{"/usr/bin/false"} });
    try testing.expectEqual(cli.Waited{ .exited = 1 }, cli.waitWithDeadline(io, failing.id.?, 10_000));
    const hung = try std.process.spawn(io, .{ .argv = &.{ "/bin/sleep", "30" } });
    const pid = hung.id.?;
    const start = std.Io.Timestamp.now(io, .awake);
    try testing.expectEqual(cli.Waited.timed_out, cli.waitWithDeadline(io, pid, 200));
    const took = start.untilNow(io, .awake).toMilliseconds();
    try testing.expect(took < 5_000);
    // Killed and reaped: nothing is left running.
    try testing.expectEqual(@as(c_int, -1), std.c.kill(pid, @fromBackingInt(@intCast(0))));
}

test "open folder link parse accepts only one absolute normalized path" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const accepts = [_]struct { url: []const u8, path: []const u8 }{
        .{ .url = "harness://open/folder?path=%2Fsynthetic%2Fnotes", .path = "/synthetic/notes" },
        .{ .url = "harness://open/folder?path=%2fsynthetic%2fnotes", .path = "/synthetic/notes" },
        .{ .url = "harness://open/folder?path=/synthetic/notes", .path = "/synthetic/notes" },
        .{ .url = "harness://open/folder?path=%2Fsynthetic%2FSynthetic%20caf%C3%A9", .path = "/synthetic/Synthetic café" },
        .{ .url = "harness://open/folder?path=%2Fsynthetic%2Fa+b", .path = "/synthetic/a+b" },
        .{ .url = "harness://open/folder?path=%2F", .path = "/" },
    };
    for (accepts) |c| {
        const got = switch (folder.parse(testing.allocator, c.url)) {
            .ok => |p| p,
            .rejected => |why| {
                std.debug.print("rejected {s}: {t}\n", .{ c.url, why });
                return error.Rejected;
            },
        };
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(c.path, got);
        try testing.expect(folder.isFolderLink(c.url));
    }
    const long_path: [5000]u8 = @splat('a');
    const long = "harness://open/folder?path=%2F" ++ long_path;
    const rejects = [_]struct { url: []const u8, why: folder.Rejection }{
        .{ .url = "harness://open/chat/a?workspace=0000000000000000", .why = .not_folder_link },
        .{ .url = "HARNESS://open/folder?path=%2Fsynthetic", .why = .not_folder_link },
        .{ .url = "https://example.invalid/open/folder?path=%2Fsynthetic", .why = .not_folder_link },
        .{ .url = "harness://open/folder?", .why = .malformed },
        .{ .url = "harness://open/folder?path=", .why = .malformed },
        .{ .url = "harness://open/folder?x=1", .why = .malformed },
        .{ .url = "harness://open/folder?path=%2Fa&path=%2Fb", .why = .malformed },
        .{ .url = "harness://open/folder?path=%2Fa&run=1", .why = .malformed },
        .{ .url = "harness://open/folder?path=%2Fa#frag", .why = .malformed },
        .{ .url = "harness://open/folder?path=%2Fa%GG", .why = .malformed },
        .{ .url = "harness://open/folder?path=%2Fa%4", .why = .malformed },
        .{ .url = "harness://open/folder?path=%2F%FF", .why = .malformed },
        .{ .url = "harness://open/folder?path=synthetic%2Fnotes", .why = .not_absolute },
        .{ .url = "harness://open/folder?path=~%2Fnotes", .why = .not_absolute },
        .{ .url = "harness://open/folder?path=%2Fa%2F..%2Fb", .why = .not_normalized },
        .{ .url = "harness://open/folder?path=%2Fa%2F.%2Fb", .why = .not_normalized },
        .{ .url = "harness://open/folder?path=%2Fa%2F%2Fb", .why = .not_normalized },
        .{ .url = "harness://open/folder?path=%2Fa%2F", .why = .not_normalized },
        .{ .url = "harness://open/folder?path=%2Fa%2F..", .why = .not_normalized },
        .{ .url = "harness://open/folder?path=%2Fa%00b", .why = .unsafe_character },
        .{ .url = "harness://open/folder?path=%2Fa%0Ab", .why = .unsafe_character },
        .{ .url = "harness://open/folder?path=%2Fa%7Fb", .why = .unsafe_character },
        .{ .url = "harness://open/folder?path=%2Fa%1Bb", .why = .unsafe_character },
        .{ .url = long, .why = .too_long },
    };
    for (rejects) |c| {
        switch (folder.parse(testing.allocator, c.url)) {
            .ok => |p| {
                defer testing.allocator.free(p);
                std.debug.print("accepted {s}\n", .{c.url});
                return error.Accepted;
            },
            .rejected => |why| testing.expectEqual(c.why, why) catch |e| {
                std.debug.print("{s}\n", .{c.url});
                return e;
            },
        }
    }
    try testing.expect(!folder.isFolderLink("harness://open/chat/a?workspace=0000000000000000"));
}

test "open folder check tells a folder from a missing path, a file and a symlink" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const io = testing.io;
    try f.tmp.dir.symLink(io, "Synthetic notebook", "notebook link", .{ .is_directory = true });
    try testing.expectEqual(folder.Kind.directory, folder.check(io, testing.allocator, try f.path("Synthetic notebook")));
    try testing.expectEqual(folder.Kind.directory, folder.check(io, testing.allocator, try f.path("Synthetic café 東京")));
    try testing.expectEqual(folder.Kind.missing, folder.check(io, testing.allocator, try f.path("No such folder")));
    try testing.expectEqual(folder.Kind.not_directory, folder.check(io, testing.allocator, try f.path("Synthetic notebook/readme.txt")));
    try testing.expectEqual(folder.Kind.not_canonical, folder.check(io, testing.allocator, try f.path("notebook link")));
}

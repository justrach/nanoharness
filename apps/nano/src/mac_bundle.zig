//! Resolve the app bundle and seed its packaged command-line tools.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub fn seed(gpa: Allocator, io: Io, env: *const std.process.Environ.Map) void {
    const home = env.get("HOME") orelse return;
    if (home.len == 0) return;
    const exe = std.process.executablePathAlloc(io, gpa) catch return;
    defer gpa.free(exe);
    const bundle = ancestor(exe) orelse return;
    const cli = std.fs.path.join(gpa, &.{ bundle, "Contents", "MacOS", "harness" }) catch return;
    defer gpa.free(cli);
    // Standalone developer bundles may contain only the GUI executable.
    _ = Io.Dir.cwd().statFile(io, cli, .{}) catch return;
    seedTools(gpa, io, bundle, cli, home, Background{});
}

pub fn ancestor(exe_path: []const u8) ?[]const u8 {
    var cur: ?[]const u8 = std.fs.path.dirname(exe_path);
    while (cur) |dir| {
        if (std.mem.endsWith(u8, dir, ".app")) return dir;
        cur = std.fs.path.dirname(dir);
    }
    return null;
}

fn seedTools(gpa: Allocator, io: Io, bundle: []const u8, cli: []const u8, home: []const u8, executor: anytype) void {
    // The packaged engine can resolve bundled Graff directly; only the
    // independent CLI shim needs to be ready when startup returns.
    executor.submit(bundle, home);

    const local_bin = std.fs.path.join(gpa, &.{ home, ".local", "bin" }) catch return;
    defer gpa.free(local_bin);
    if (Io.Dir.cwd().openDir(io, local_bin, .{})) |d| {
        var dir = d;
        dir.close(io);
        const shim = std.fs.path.join(gpa, &.{ local_bin, "harness" }) catch return;
        defer gpa.free(shim);
        repairShim(gpa, io, shim, cli);
        if (Io.Dir.cwd().statFile(io, shim, .{})) |_| {} else |_| {
            Io.Dir.cwd().symLink(io, cli, shim, .{}) catch {};
        }
    } else |_| {}
}

/// Point a `harness` link that this app made at `cli` when the bundle it
/// named moved: dangling after the Harness.app to CodeGraff.app rename, or
/// reaching this same app through the `Harness.app` link. Links to anything
/// else (another install, a dev build, a file) stay as they are.
pub fn repairShim(gpa: Allocator, io: Io, shim: []const u8, cli: []const u8) void {
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const n = Io.Dir.cwd().readLink(io, shim, &buf) catch return;
    const target = buf[0..n];
    if (std.mem.eql(u8, target, cli)) return;
    const suffix = "/Contents/MacOS/harness";
    if (!std.mem.endsWith(u8, target, suffix)) return;
    const named = std.fs.path.basename(target[0 .. target.len - suffix.len]);
    const ours = for (@import("brand.zig").bundle_folders) |folder| {
        if (std.mem.eql(u8, named, folder)) break true;
    } else false;
    if (!ours) return;
    const same = same: {
        const real_target = Io.Dir.cwd().realPathFileAlloc(io, target, gpa) catch break :same true; // dangling
        defer gpa.free(real_target);
        const real_cli = Io.Dir.cwd().realPathFileAlloc(io, cli, gpa) catch break :same false;
        defer gpa.free(real_cli);
        break :same std.mem.eql(u8, real_target, real_cli);
    };
    if (!same) return;
    Io.Dir.cwd().symLinkAtomic(io, cli, shim, .{}) catch {};
}

const GraffJob = struct {
    bundled: []const u8,
    managed: []const u8,

    const allocator = std.heap.page_allocator;

    fn init(bundle: []const u8, home: []const u8) !GraffJob {
        const bundled = try std.fs.path.join(allocator, &.{ bundle, "Contents", "Resources", "bin", "graff" });
        errdefer allocator.free(bundled);
        return .{
            .bundled = bundled,
            .managed = try std.fs.path.join(allocator, &.{ home, ".harness", "bin", "graff" }),
        };
    }

    fn deinit(job: GraffJob) void {
        allocator.free(job.managed);
        allocator.free(job.bundled);
    }

    // Takes ownership on both success and spawn failure.
    fn spawn(job: GraffJob) !std.Thread {
        errdefer job.deinit();
        return std.Thread.spawn(.{}, run, .{job});
    }

    fn run(job: GraffJob) void {
        defer job.deinit();
        var threaded = Io.Threaded.init(allocator, .{});
        defer threaded.deinit();
        stageGraff(allocator, threaded.io(), job.bundled, job.managed, noBeforePublish) catch {};
    }
};

const Background = struct {
    fn submit(_: Background, bundle: []const u8, home: []const u8) void {
        const job = GraffJob.init(bundle, home) catch return;
        const worker = job.spawn() catch return;
        worker.detach();
    }
};

fn noBeforePublish(_: Io, _: []const u8) !void {}

fn stageGraff(gpa: Allocator, io: Io, bundled: []const u8, managed: []const u8, beforePublish: anytype) !void {
    const cwd = Io.Dir.cwd();
    if (cwd.statFile(io, managed, .{ .follow_symlinks = false })) |_| return else |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    }
    const bytes = try cwd.readFileAlloc(io, bundled, gpa, .limited(256 << 20));
    defer gpa.free(bytes);
    // The stdlib stages in an exclusive temporary sibling on macOS. link()
    // closes it and publishes without replacing any existing directory entry.
    var staged = try cwd.createFileAtomic(io, managed, .{ .make_path = true, .permissions = .fromMode(0o755) });
    defer staged.deinit(io);
    try staged.file.writeStreamingAll(io, bytes);
    try beforePublish(io, managed);
    staged.link(io) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
}

test "mac bundle startup does not stage Graff before the first window" {
    if (comptime @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const bundle = "Fixture.app";
    const bundled = bundle ++ "/Contents/Resources/bin/graff";
    const managed = ".harness/bin/graff";
    try tmp.dir.createDirPath(io, bundle ++ "/Contents/Resources/bin");
    try tmp.dir.createDirPath(io, ".local/bin");
    const payload = "synthetic bundled Graff";
    try tmp.dir.writeFile(io, .{ .sub_path = bundled, .data = payload });
    const cli_rel = bundle ++ "/Contents/MacOS/harness";
    try tmp.dir.createDirPath(io, bundle ++ "/Contents/MacOS");
    try tmp.dir.writeFile(io, .{ .sub_path = cli_rel, .data = "synthetic CLI" });
    var root_buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const home = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const bundle_path = try std.fs.path.join(gpa, &.{ home, bundle });
    defer gpa.free(bundle_path);
    const cli = try std.fs.path.join(gpa, &.{ home, cli_rel });
    defer gpa.free(cli);

    const Deferred = struct {
        pending: ?GraffJob = null,

        fn submit(self: *@This(), bundle_path_arg: []const u8, home_arg: []const u8) void {
            self.pending = GraffJob.init(bundle_path_arg, home_arg) catch return;
        }
    };
    var executor: Deferred = .{};
    defer if (executor.pending) |job| job.deinit();
    seedTools(gpa, io, bundle_path, cli, home, &executor);

    // Synthetic first-window checkpoint: the executor has not drained.
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, managed, .{}));
    _ = try tmp.dir.statFile(io, ".local/bin/harness", .{});
    const job = executor.pending orelse return error.WorkNotQueued;
    executor.pending = null;
    const worker = try job.spawn();
    worker.join();
    const installed = try tmp.dir.readFileAlloc(io, managed, gpa, .limited(128));
    defer gpa.free(installed);
    try std.testing.expectEqualStrings(payload, installed);
}

test "mac bundle startup cleans up a failed Graff stage and keeps the CLI shim" {
    if (comptime @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "Fixture.app/Contents/Resources/bin");
    try tmp.dir.createDirPath(io, "Fixture.app/Contents/MacOS");
    try tmp.dir.createDirPath(io, ".local/bin");
    try tmp.dir.writeFile(io, .{ .sub_path = "Fixture.app/Contents/Resources/bin/graff", .data = "synthetic Graff" });
    try tmp.dir.writeFile(io, .{ .sub_path = "Fixture.app/Contents/MacOS/harness", .data = "synthetic CLI" });
    var root_buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const home = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const bundle = try std.fs.path.join(gpa, &.{ home, "Fixture.app" });
    defer gpa.free(bundle);
    const cli = try std.fs.path.join(gpa, &.{ bundle, "Contents", "MacOS", "harness" });
    defer gpa.free(cli);

    const Deferred = struct {
        pending: ?GraffJob = null,

        fn submit(self: *@This(), bundle_path: []const u8, home_path: []const u8) void {
            self.pending = GraffJob.init(bundle_path, home_path) catch return;
        }
    };
    var executor: Deferred = .{};
    defer if (executor.pending) |job| job.deinit();
    seedTools(gpa, io, bundle, cli, home, &executor);
    _ = try tmp.dir.statFile(io, ".local/bin/harness", .{});
    const job = executor.pending orelse return error.WorkNotQueued;

    const Inject = struct {
        fn fail(_: Io, _: []const u8) !void {
            return error.SyntheticFailure;
        }
    };
    try std.testing.expectError(error.SyntheticFailure, stageGraff(gpa, io, job.bundled, job.managed, Inject.fail));
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, ".harness/bin/graff", .{}));
    var bin = try tmp.dir.openDir(io, ".harness/bin", .{ .iterate = true });
    var entries = bin.iterate();
    try std.testing.expect((try entries.next(io)) == null);
    bin.close(io);

    // Exercise the real worker's error handling as well. A regular file where
    // the directory should be makes failure deterministic even when privileged.
    try tmp.dir.deleteDir(io, ".harness/bin");
    try tmp.dir.deleteDir(io, ".harness");
    const blocker = "synthetic blocker";
    try tmp.dir.writeFile(io, .{ .sub_path = ".harness", .data = blocker });
    executor.pending = null;
    const worker = try job.spawn();
    worker.join();
    const kept = try tmp.dir.readFileAlloc(io, ".harness", gpa, .limited(128));
    defer gpa.free(kept);
    try std.testing.expectEqualStrings(blocker, kept);
    _ = try tmp.dir.statFile(io, ".local/bin/harness", .{});
}

test "mac bundle: the harness link follows the app from Harness.app to CodeGraff.app" {
    if (comptime @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try tmp.dir.createDirPath(io, "Applications/CodeGraff.app/Contents/MacOS");
    try tmp.dir.writeFile(io, .{ .sub_path = "Applications/CodeGraff.app/Contents/MacOS/harness", .data = "cli" });
    try tmp.dir.createDirPath(io, "bin");
    const cli = try std.fs.path.join(gpa, &.{ root, "Applications/CodeGraff.app/Contents/MacOS/harness" });
    defer gpa.free(cli);
    const old_cli = try std.fs.path.join(gpa, &.{ root, "Applications/Harness.app/Contents/MacOS/harness" });
    defer gpa.free(old_cli);
    const shim = try std.fs.path.join(gpa, &.{ root, "bin/harness" });
    defer gpa.free(shim);
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;

    // Dangling after the rename: repointed.
    try Io.Dir.cwd().symLink(io, old_cli, shim, .{});
    repairShim(gpa, io, shim, cli);
    try std.testing.expectEqualStrings(cli, buf[0..try Io.Dir.cwd().readLink(io, shim, &buf)]);

    // Through the Harness.app link to this same app: repointed.
    try Io.Dir.cwd().deleteFile(io, shim);
    try tmp.dir.symLink(io, "CodeGraff.app", "Applications/Harness.app", .{ .is_directory = true });
    try Io.Dir.cwd().symLink(io, old_cli, shim, .{});
    repairShim(gpa, io, shim, cli);
    try std.testing.expectEqualStrings(cli, buf[0..try Io.Dir.cwd().readLink(io, shim, &buf)]);

    // Another real install, a dev build or a plain file: left alone.
    try tmp.dir.deleteFile(io, "Applications/Harness.app");
    try tmp.dir.createDirPath(io, "Applications/Harness.app/Contents/MacOS");
    try tmp.dir.writeFile(io, .{ .sub_path = "Applications/Harness.app/Contents/MacOS/harness", .data = "other" });
    try Io.Dir.cwd().deleteFile(io, shim);
    try Io.Dir.cwd().symLink(io, old_cli, shim, .{});
    repairShim(gpa, io, shim, cli);
    try std.testing.expectEqualStrings(old_cli, buf[0..try Io.Dir.cwd().readLink(io, shim, &buf)]);
    try Io.Dir.cwd().deleteFile(io, shim);
    try Io.Dir.cwd().symLink(io, "/nowhere/zig-out/bin/harness", shim, .{});
    repairShim(gpa, io, shim, cli);
    try std.testing.expectEqualStrings("/nowhere/zig-out/bin/harness", buf[0..try Io.Dir.cwd().readLink(io, shim, &buf)]);
    try Io.Dir.cwd().deleteFile(io, shim);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = shim, .data = "#!/bin/sh\n" });
    repairShim(gpa, io, shim, cli);
}

test "mac bundle startup preserves managed Graff installed during staging" {
    if (comptime @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const sentinel = "updated Graff";
    try tmp.dir.writeFile(io, .{ .sub_path = "bundled", .data = "synthetic bundled Graff" });
    try tmp.dir.writeFile(io, .{ .sub_path = "updated", .data = sentinel });
    var root_buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const bundled = try std.fs.path.join(gpa, &.{ root, "bundled" });
    defer gpa.free(bundled);
    const managed = try std.fs.path.join(gpa, &.{ root, ".harness", "bin", "graff" });
    defer gpa.free(managed);

    const Install = struct {
        fn file(worker_io: Io, path: []const u8) !void {
            try Io.Dir.cwd().writeFile(worker_io, .{ .sub_path = path, .data = sentinel });
        }

        fn symlink(worker_io: Io, path: []const u8) !void {
            try Io.Dir.cwd().symLink(worker_io, "../../updated", path, .{});
        }
    };
    inline for (.{ Install.file, Install.symlink }) |install| {
        try stageGraff(gpa, io, bundled, managed, install);
        // Existing installs skip staging without needing a readable source.
        try stageGraff(gpa, io, "", managed, noBeforePublish);
        const kept = try Io.Dir.cwd().readFileAlloc(io, managed, gpa, .limited(128));
        defer gpa.free(kept);
        try std.testing.expectEqualStrings(sentinel, kept);
        var bin = try tmp.dir.openDir(io, ".harness/bin", .{ .iterate = true });
        defer bin.close(io);
        var entries = bin.iterate();
        try std.testing.expectEqualStrings("graff", (try entries.next(io)).?.name);
        try std.testing.expect((try entries.next(io)) == null);
        try Io.Dir.cwd().deleteFile(io, managed);
    }
}

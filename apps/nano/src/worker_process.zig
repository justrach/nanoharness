//! Owned macOS subprocesses for cancellable desktop workers.
const std = @import("std");
const builtin = @import("builtin");
const Child = std.process.Child;

/// Threaded I/O's POSIX Child.wait clears the PID even on cancellation.
/// Poll without giving up the PID; the caller can still kill/reap a child
/// whose worker was cancelled. Only this worker owns the child.
pub fn wait(io: std.Io, child: *Child) !Child.Term {
    if (comptime builtin.os.tag != .macos) return child.wait(io);
    const pid = child.id.?;
    while (true) {
        try io.checkCancel();
        var status: c_int = undefined;
        const result = std.c.waitpid(pid, &status, std.c.W.NOHANG);
        if (result == pid) {
            child.id = null;
            if (child.stdin) |f| f.close(io);
            if (child.stdout) |f| f.close(io);
            if (child.stderr) |f| f.close(io);
            child.stdin = null;
            child.stdout = null;
            child.stderr = null;
            return std.Io.Threaded.statusToTerm(@bitCast(status));
        }
        if (result < 0) switch (std.posix.errno(result)) {
            .INTR => continue,
            else => return error.Unexpected,
        };
        try io.sleep(.fromMilliseconds(25), .awake);
    }
}

pub fn kill(io: std.Io, child: *Child) void {
    // SIGTERM alone may be ignored. The PID cannot be reused before reaping.
    if (comptime builtin.os.tag == .macos) {
        if (child.id) |pid| _ = std.c.kill(pid, .KILL);
    }
    child.kill(io);
}

/// Collect bounded output, keeping ownership through the final cancellable
/// wait even if a child closed stdout/stderr but has not exited yet.
pub fn capture(gpa: std.mem.Allocator, io: std.Io, argv: []const []const u8, stdout_cap: usize, stderr_cap: usize) !std.process.RunResult {
    var child = try std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .pipe, .stderr = .pipe });
    defer kill(io, &child);
    var buffer: std.Io.File.MultiReader.Buffer(2) = undefined;
    var reader: std.Io.File.MultiReader = undefined;
    reader.init(gpa, io, buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer reader.deinit();
    while (reader.fill(64, .none)) |_| {
        if (reader.reader(0).buffered().len > stdout_cap or reader.reader(1).buffered().len > stderr_cap)
            return error.StreamTooLong;
    } else |err| if (err != error.EndOfStream) return err;
    try reader.checkAnyError();
    const term = try wait(io, &child);
    const stdout = try reader.toOwnedSlice(0);
    errdefer gpa.free(stdout);
    return .{ .term = term, .stdout = stdout, .stderr = try reader.toOwnedSlice(1) };
}

test "worker lifecycle keeps ownership of a cancelled macOS child until reaped" {
    if (comptime builtin.os.tag != .macos) return error.SkipZigTest;
    const t = std.testing;
    const Job = struct {
        started: std.Io.Event = .unset,
        cancelled_with_pid: bool = false,
        reaped: bool = false,

        fn run(job: *@This(), io: std.Io) !void {
            var child = std.process.spawn(io, .{
                .argv = &.{ "/bin/sleep", "30" },
                .stdin = .ignore,
                .stdout = .ignore,
                .stderr = .ignore,
            }) catch {
                job.started.set(io);
                return;
            };
            job.started.set(io);
            _ = wait(io, &child) catch |err| {
                job.cancelled_with_pid = err == error.Canceled and child.id != null;
            };
            kill(io, &child);
            job.reaped = child.id == null;
        }
    };
    var job: Job = .{};
    var group: std.Io.Group = .init;
    defer group.cancel(t.io);
    try group.concurrent(t.io, Job.run, .{ &job, t.io });
    try job.started.wait(t.io);
    group.cancel(t.io);
    try t.expect(job.cancelled_with_pid);
    try t.expect(job.reaped);
    const captured = try capture(t.allocator, t.io, &.{ "/usr/bin/printf", "%s", "synthetic" }, 32, 32);
    defer t.allocator.free(captured.stdout);
    defer t.allocator.free(captured.stderr);
    try t.expect(captured.term.success());
    try t.expectEqualStrings("synthetic", captured.stdout);
}

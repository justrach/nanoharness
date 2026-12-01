//! POSIX process-spawn tests for `engine_start.zig`, isolated inside
//! `std.testing.tmpDir` so sandboxed runners never touch `/tmp`.
const std = @import("std");
const builtin = @import("builtin");
const App = @import("app.zig").App;
const engine_start = @import("engine_start.zig");
const Map = std.process.Environ.Map;
const testing = std.testing;

extern "c" fn getpgid(pid: std.c.pid_t) std.c.pid_t;

fn tmpBasePath(tmp: *std.testing.TmpDir) ![:0]u8 {
    const relative = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer testing.allocator.free(relative);
    return std.Io.Dir.cwd().realPathFileAlloc(testing.io, relative, testing.allocator);
}

fn writeExecutableScript(path: []const u8, data: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = data });
    const z = try testing.allocator.dupeSentinel(u8, path, 0);
    defer testing.allocator.free(z);
    try testing.expectEqual(@as(c_int, 0), std.c.chmod(z, 0o755));
}

/// Polls for `path` (up to 5 s) and returns its contents.
fn waitForFile(path: []const u8) ![]u8 {
    var tries: usize = 0;
    while (tries < 250) : (tries += 1) {
        if (std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(4096))) |bytes| {
            if (bytes.len > 0) return bytes;
            testing.allocator.free(bytes);
        } else |_| {}
        std.Io.sleep(testing.io, .fromMilliseconds(20), .awake) catch {};
    }
    return error.Timeout;
}

test "starts `harness headless` with this app's environment, and quitting leaves it running for everyone else" {
    if (comptime builtin.os.tag == .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmpBasePath(&tmp);
    defer testing.allocator.free(base);

    const script = try std.fs.path.join(testing.allocator, &.{ base, "nano-engine-start.sh" });
    defer testing.allocator.free(script);
    const args_path = try std.fmt.allocPrint(testing.allocator, "{s}.args", .{script});
    defer testing.allocator.free(args_path);
    const term_path = try std.fmt.allocPrint(testing.allocator, "{s}.term", .{script});
    defer testing.allocator.free(term_path);

    // A stand-in for `harness`: says how it was started, and whether SIGTERM
    // stopped it.
    try writeExecutableScript(script,
        \\#!/bin/sh
        \\echo "$1 $HARNESS_IPC_PORT" > "$0.args"
        \\trap 'echo stopped > "$0.term"; exit 0' TERM
        \\while :; do sleep 0.05; done
        \\
    );

    var env = Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HARNESS_NANO_ENGINE_BIN", script);
    try env.put("PATH", "/usr/bin:/bin");
    try env.put("HARNESS_IPC_PORT", "27991");
    var a: App = .init(testing.allocator, testing.io, 1);
    var app_alive = true;
    defer if (app_alive) a.deinit();
    a.env = &env;

    engine_start.tick(&a);
    try testing.expectEqual(engine_start.Status.starting, a.engine_start.status);
    try testing.expectEqualStrings("Starting the engine…", engine_start.waiting(&a));
    const pid = a.engine_start.pid orelse return error.NotStarted;
    var pid_reaped = false;
    defer if (!pid_reaped) {
        _ = std.c.kill(pid, .KILL);
        _ = std.c.waitpid(pid, null, 0);
    };
    const args = try waitForFile(args_path);
    defer testing.allocator.free(args);
    try testing.expectEqualStrings("headless 27991\n", args);
    // Still running: a second tick doesn't start another.
    engine_start.tick(&a);
    try testing.expectEqual(pid, a.engine_start.pid.?);

    // Out of this app's process group.
    try testing.expectEqual(pid, getpgid(pid));
    // The app quits: Harness.app and other chats may be on this engine now.
    a.deinit();
    app_alive = false;
    std.Io.sleep(testing.io, .fromMilliseconds(300), .awake) catch {};
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, term_path, .{}));
    try testing.expectEqual(@as(c_int, 0), std.c.waitpid(pid, null, std.c.W.NOHANG));
    // The test's own cleanup.
    _ = std.c.kill(pid, .KILL);
    _ = std.c.waitpid(pid, null, 0);
    pid_reaped = true;
}

test "a start that never answers counts as failed, and three in a row give up" {
    if (comptime builtin.os.tag == .windows) return error.SkipZigTest;
    var env = Map.init(testing.allocator);
    defer env.deinit();
    // `false` exits at once: an engine that stops before it answers.
    try env.put("HARNESS_NANO_ENGINE_BIN", "/usr/bin/false");
    try env.put("PATH", "");
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.env = &env;
    // Each tick: let the last one go (counted), then start again as if
    // `retry_ms` had passed, until it gives up.
    var ticks: usize = 0;
    while (a.engine_start.status != .failed and ticks < 500) : (ticks += 1) {
        a.engine_start.last_start = std.math.minInt(i64) / 2;
        engine_start.tick(&a);
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    }
    try testing.expectEqual(@as(u8, engine_start.max_failed), a.engine_start.failed);
    try testing.expect(a.engine_start.pid == null);
    try testing.expectEqual(engine_start.Status.failed, a.engine_start.status);
    try testing.expect(std.mem.startsWith(u8, engine_start.waiting(&a), "The engine didn't start"));
}

test "engine update without an identifiable owner keeps the session usable" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpBasePath(&tmp);
    defer testing.allocator.free(dir);
    var env = Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HARNESS_DATA_DIR", dir);
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.env = &env;
    a.engine.state = .connected;
    // No live socket or process. A version mismatch alone cannot authorize a restart.
    var info = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"version":"0.0.1","deviceId":"fixture-engine"}
    , .{});
    defer info.deinit();
    a.onEngineInfo(1, .{ .ok = info.value });
    try testing.expect(a.engine_start.replaced_once);
    try testing.expect(a.view.sidebar_notice_len > 0);
    try testing.expectEqualStrings("fixture-engine", a.device_id.?);
    try testing.expectEqual(.connected, a.engine.state);
    try testing.expect(a.engine_start.pid == null);
}

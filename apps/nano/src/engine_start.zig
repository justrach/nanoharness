//! An engine when none answers: `harness headless`, started as a person
//! would start it from a terminal, with this app's environment (so its
//! `HARNESS_IPC_PORT` and `HARNESS_DATA_DIR`), its output in Harness's logs
//! folder (`harness-nano-engine.log`).
//!
//! Quitting the UI never stops the engine it started: it is the machine's
//! engine from then on. Harness.app and every other chat
//! attach to whatever engine answers on the port, so stopping this one at
//! quit stopped all of their runs too, and Harness.app restarted. It runs
//! in its own process group, so a signal meant for this app's group
//! doesn't reach it either.
//!
//! `HARNESS_NANO_NO_ENGINE_START` keeps the old behaviour: wait for one.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const App = @import("app.zig").App;
const engine_cli = @import("engine_cli.zig");
const engine_binary = @import("engine_binary.zig");
const Allocator = std.mem.Allocator;
const Map = std.process.Environ.Map;

pub const Status = enum {
    /// Nothing started from here: connected, or not yet needed.
    idle,
    /// `harness headless` is running and hasn't answered yet.
    starting,
    /// No `harness` to start.
    missing,
    /// It stopped before answering, `max_failed` times in a row.
    failed,
};

pub const State = struct {
    status: Status = .idle,
    /// The engine started from here, while it runs.
    pid: ?std.c.pid_t = null,
    /// When it was last started (ms, the real clock), and whether an engine
    /// has answered since.
    last_start: i64 = std.math.minInt(i64) / 2,
    answered: bool = false,
    /// Starts in a row that ended before an engine answered.
    failed: u8 = 0,
    ticking: bool = false,
    /// Single-shot guard (`decideEngineVersionAction` in `view_updates.zig`):
    /// True once we've tried to replace an older engine. Don't start over
    /// on a new connection if the replacement binary is also older.
    replaced_once: bool = false,
    update_stop: ?UpdateStop = null,
    /// A retry belongs only to this connection and lock owner.
    update_retry_pid: ?u32 = null,
    connection_generation: u64 = 0,
    stale_engine: bool = false,
    stale_pid: ?u32 = null,
    stale_generation: u64 = 0,
    force_confirm_open: bool = false,
    force_pending: bool = false,
    force_acknowledged: bool = false,
    force_request: ?u64 = null,
    force_generation: u64 = 0,
    force_error: [160]u8 = undefined,
    force_error_len: usize = 0,
    /// Restart timeouts armed and not yet fired (`forceTimerFired`).
    force_timers: u32 = 0,
    /// What the composer says while it waits.
    message: [256]u8 = undefined,
    message_len: usize = 0,
};

/// Starts that end before an engine answers before it stops trying.
pub const max_failed = 3;
/// A start, then this long before the next.
pub const retry_ms = 10_000;
/// How often it looks while there's no engine, and while waiting for one we just spawned.
const tick_ms = 2_000;
const starting_tick_ms = 400;
/// Give active work time to finish and an acknowledged stop time to disconnect.
const update_retry_ms = 10_000;
/// How long a confirmed restart may wait for the engine to go and come back.
const force_timeout_ms = 20_000;
const UpdateStopMode = union(enum) { once, automatic, retry: u32 };
const UpdateStop = struct { pid: u32, automatic: bool };

/// What to do on a tick, from what's known (a pure rule, so a test can
/// drive it).
pub const Facts = struct {
    connected: bool,
    child_running: bool,
    found: bool,
    failed: u8,
    since_last_start_ms: i64,
};

pub const Step = enum { nothing, start, missing, give_up };

pub fn next(f: Facts) Step {
    if (f.connected or f.child_running) return .nothing;
    if (f.failed >= max_failed) return .give_up;
    if (f.since_last_start_ms < retry_ms) return .nothing;
    if (!f.found) return .missing;
    return .start;
}

/// Where `harness` may be, in order: `HARNESS_NANO_ENGINE_BIN`, the app's own
/// executable directory (the Windows portable layout), /Applications and
/// ~/Applications, then each directory on `PATH`.
pub fn candidates(gpa: Allocator, io: std.Io, env: *const Map) ![][]u8 {
    const self_exe = std.process.executablePathAlloc(io, gpa) catch null;
    defer if (self_exe) |path| gpa.free(path);
    return candidatesFor(gpa, env, self_exe, builtin.os.tag);
}

fn candidatesFor(gpa: Allocator, env: *const Map, self_exe: ?[]const u8, os: @TypeOf(builtin.os.tag)) ![][]u8 {
    const engine_name = if (os == .windows) "harness.exe" else "harness";
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |p| gpa.free(p);
        out.deinit(gpa);
    }
    if (env.get("HARNESS_NANO_ENGINE_BIN")) |p| if (p.len > 0) try out.append(gpa, try gpa.dupe(u8, p));
    // The Windows zip has harness.exe and harness-nano.exe side by side. Nano
    // must find its engine even when it, rather than the Rust launcher, opens.
    if (self_exe) |exe| if (std.fs.path.dirname(exe)) |dir| {
        try out.append(gpa, try std.fs.path.join(gpa, &.{ dir, engine_name }));
    };
    try appendInstalledApps(gpa, &out, env, "harness");
    if (env.get("PATH")) |path| {
        var dirs = std.mem.tokenizeScalar(u8, path, if (os == .windows) ';' else ':');
        while (dirs.next()) |dir| try out.append(gpa, try std.fs.path.join(gpa, &.{ dir, engine_name }));
    }
    return out.toOwnedSlice(gpa);
}

/// The installed app's copies of `exe`: CodeGraff.app before Harness.app
/// (the name before the first-launch rename), in /Applications, then
/// ~/Applications.
fn appendInstalledApps(gpa: Allocator, out: *std.ArrayList([]u8), env: *const Map, comptime exe: []const u8) !void {
    inline for (@import("brand.zig").bundle_folders) |folder| {
        try out.append(gpa, try gpa.dupe(u8, "/Applications/" ++ folder ++ "/Contents/MacOS/" ++ exe));
    }
    if (env.get("HOME")) |home| if (home.len > 0) {
        inline for (@import("brand.zig").bundle_folders) |folder| {
            try out.append(gpa, try std.fs.path.join(gpa, &.{ home, "Applications/" ++ folder ++ "/Contents/MacOS/" ++ exe }));
        }
    };
}

/// Direct `harness-engine` binary paths (skips the `harness` CLI wrapper exec hop).
fn directEngineCandidatesFor(gpa: Allocator, env: *const Map, self_exe: ?[]const u8, os: @TypeOf(builtin.os.tag)) ![][]u8 {
    const engine_name = if (os == .windows) "harness-engine.exe" else "harness-engine";
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |p| gpa.free(p);
        out.deinit(gpa);
    }
    if (env.get("HARNESS_ENGINE_BIN")) |p| if (p.len > 0) try out.append(gpa, try gpa.dupe(u8, p));
    const exe_dir = if (self_exe) |exe| std.fs.path.dirname(exe) else null;
    if (exe_dir) |dir| {
        try out.append(gpa, try std.fs.path.join(gpa, &.{ dir, engine_name }));
    }
    try engine_binary.appendConfigured(gpa, &out, env, exe_dir, engine_name);
    try appendInstalledApps(gpa, &out, env, "harness-engine");
    if (env.get("PATH")) |path| {
        var dirs = std.mem.tokenizeScalar(u8, path, if (os == .windows) ';' else ':');
        while (dirs.next()) |dir| try out.append(gpa, try std.fs.path.join(gpa, &.{ dir, engine_name }));
    }
    return out.toOwnedSlice(gpa);
}

fn findFirstExecutable(gpa: Allocator, list: [][]u8) ?[]u8 {
    defer gpa.free(list);
    var found: ?[]u8 = null;
    for (list) |p| {
        if (found == null and engine_binary.executable(gpa, p)) found = p else gpa.free(p);
    }
    return found;
}

/// The first candidate this user can run (owned), or null. Prefers the
/// direct `harness-engine` binary when `HARNESS_NANO_ENGINE_BIN` is unset.
pub fn find(gpa: Allocator, io: std.Io, env: *const Map) ?[]u8 {
    if (env.get("HARNESS_NANO_ENGINE_BIN") == null) {
        const self_exe = std.process.executablePathAlloc(io, gpa) catch null;
        defer if (self_exe) |path| gpa.free(path);
        if (directEngineCandidatesFor(gpa, env, self_exe, builtin.os.tag)) |direct| {
            if (findFirstExecutable(gpa, direct)) |p| return p;
        } else |_| {}
    }
    const list = candidates(gpa, io, env) catch return null;
    return findFirstExecutable(gpa, list);
}

/// After the connection drops (or never came up): look now, then every
/// couple of seconds until an engine answers.
pub fn connectionChanged(a: *App) void {
    const s = &a.engine_start;
    s.connection_generation +%= 1;
    s.force_confirm_open = false;
    s.force_request = null;
    s.force_acknowledged = false;
}

pub fn disconnected(a: *App) void {
    a.engine_start.update_retry_pid = null;
    if (!enabled(a)) return;
    tick(a);
    if (builtin.is_test or a.engine_start.ticking) return;
    a.engine_start.ticking = true;
    nanoui.App.after(if (a.engine_start.status == .starting) starting_tick_ms else tick_ms, a, onTick);
}

/// An engine answered: whichever one it is, nothing more to start.
pub fn connected(a: *App) void {
    const s = &a.engine_start;
    if (s.pid != null) s.answered = true;
    s.failed = 0;
    setStatus(a, .idle);
}

fn resolveDataDir(a: *const App) ?[]const u8 {
    if (a.settings.dataDir()) |dir| return dir;
    if (a.env) |env| if (env.get("HARNESS_DATA_DIR")) |dir| if (dir.len > 0) return dir;
    return null;
}

/// Lock contents are a hint for the connected engine to check against its own
/// identity, never authority to signal an OS process. A free lock has no owner.
fn updatePid(holder: engine_cli.Holder, self_pid: i64) ?u32 {
    const pid = switch (holder) {
        .none => return null,
        .pid => |p| p,
    };
    if (pid <= 1 or pid == self_pid) return null;
    if (comptime builtin.os.tag != .windows) {
        if (pid > std.math.maxInt(std.c.pid_t)) return null;
    }
    return std.math.cast(u32, pid);
}

fn requestUpdateStop(a: *App, mode: UpdateStopMode) void {
    const s = &a.engine_start;
    if (s.update_stop != null or s.force_pending or !a.engine.up()) return;
    const dir = resolveDataDir(a) orelse return;
    const pid = updatePid(engine_cli.lockHolder(a.gpa, a.io, dir), engine_cli.currentPid()) orelse return;
    if (mode == .retry and mode.retry != pid) return;
    // Only the engine reached over local IPC can agree to stop, and only if
    // idle. An older engine that does not implement this request stays up.
    s.update_stop = .{ .pid = pid, .automatic = mode != .once };
    if (a.engine.call("StopEngineForUpdate", .{ .pid = pid }, .of(App, a, onUpdateStop)) == null) s.update_stop = null;
}

fn scheduleUpdateRetry(a: *App, stop: UpdateStop) void {
    if (!stop.automatic or a.engine_start.update_retry_pid != null) return;
    a.engine_start.update_retry_pid = stop.pid;
    if (!builtin.is_test) nanoui.App.after(update_retry_ms, a, onUpdateRetry);
}

fn retryUpdateStop(a: *App) void {
    const pid = a.engine_start.update_retry_pid orelse return;
    a.engine_start.update_retry_pid = null;
    requestUpdateStop(a, .{ .retry = pid });
}

fn onUpdateRetry(ctx: ?*anyopaque) callconv(.c) void {
    const a: *App = @ptrCast(@alignCast(ctx.?));
    if (!enabled(a)) {
        a.engine_start.update_retry_pid = null;
        return;
    }
    retryUpdateStop(a);
}

fn onUpdateStop(a: *App, _: u64, reply: @import("rpc.zig").Reply) void {
    const s = &a.engine_start;
    const stop = s.update_stop orelse return;
    s.update_stop = null;
    // Older engines return this exact error without a machine-readable code.
    if (reply == .err and std.mem.eql(u8, reply.err, "The local engine is busy")) {
        scheduleUpdateRetry(a, stop);
        return;
    }
    if (reply != .ok or reply.ok != .object) return;
    const pid = reply.ok.object.get("pid") orelse return;
    if (pid != .integer or pid.integer != stop.pid) return;
    // The engine rechecks idleness after sending its acknowledgment. If it
    // stays connected, retry the guarded request rather than forcing a stop.
    scheduleUpdateRetry(a, stop);
    // An acknowledgment isn't an exit. Wait for the actual socket loss and
    // let tick/reap observe any child we own before starting another engine.
    s.failed = 0;
    s.last_start = std.math.minInt(i64) / 2;
    a.engine.expectReplacement();
}

/// Best-effort: relaunching the UI never requires forcibly stopping a process.
pub fn stopForUpdate(a: *App) void {
    if (a.offscreen or a.engine.scene != null) return;
    requestUpdateStop(a, .once);
}

/// Version observed for the current authenticated engine connection.
pub fn observeEngineVersion(a: *App, app_version: []const u8, engine_version: []const u8) bool {
    const s = &a.engine_start;
    // A version only describes the connection that supplied EngineInfo. A
    // matching reply ends a previously requested restart; mismatches remain
    // actionable only when this is a managed local endpoint.
    if (!@import("view_updates.zig").isOlderEngine(app_version, engine_version)) {
        s.stale_engine = false;
        s.stale_pid = null;
        s.force_pending = false;
        s.force_acknowledged = false;
        s.force_request = null;
        s.force_error_len = 0;
        s.force_confirm_open = false;
        return false;
    }
    if (s.force_pending and s.force_generation != s.connection_generation) {
        s.force_pending = false;
        s.force_acknowledged = false;
        s.force_request = null;
    }
    const dir = resolveDataDir(a) orelse return false;
    if (!forceRestartEnabled(a) or a.engine.explicit_token != null or !a.engine.up()) return false;
    if (builtin.is_test and a.engine.scene != null) {
        // Scene fixtures stand in for an authenticated local connection.
    } else if (a.engine.client == null or a.offscreen) return false;
    const pid = updatePid(engine_cli.lockHolder(a.gpa, a.io, dir), engine_cli.currentPid()) orelse return false;
    s.stale_engine = true;
    s.stale_pid = pid;
    s.stale_generation = s.connection_generation;
    return true;
}

/// Whether "Restart engine…" and "Stop and restart" can act now: the stale
/// version was reported on the connection that is still up, and no stop is
/// already under way. Otherwise those controls aren't drawn.
pub fn canConfirmForceRestart(a: *const App) bool {
    const s = &a.engine_start;
    return s.stale_engine and !s.force_pending and s.update_stop == null and
        a.engine.up() and s.stale_generation == s.connection_generation;
}

/// Opens the explicit destructive-action confirmation when it is safe.
pub fn openForceRestart(a: *App) bool {
    const s = &a.engine_start;
    if (!s.stale_engine or s.force_pending or s.force_request != null or s.update_stop != null) return false;
    if (!forceRestartEnabled(a) or !a.engine.up() or a.engine.explicit_token != null) return false;
    if (builtin.is_test and a.engine.scene != null) {} else if (a.offscreen or a.engine.client == null) return false;
    const dir = resolveDataDir(a) orelse return false;
    const pid = updatePid(engine_cli.lockHolder(a.gpa, a.io, dir), engine_cli.currentPid()) orelse return false;
    if (s.stale_pid != pid or s.stale_generation != s.connection_generation) return false;
    s.force_error_len = 0;
    s.force_confirm_open = true;
    a.redraw();
    return true;
}

pub fn cancelForceRestart(a: *App) void {
    a.engine_start.force_confirm_open = false;
    a.engine_start.force_error_len = 0;
    a.redraw();
}

/// Called only after the person confirms the warning.
pub fn confirmForceRestart(a: *App) void {
    const s = &a.engine_start;
    if (!s.force_confirm_open) return;
    s.force_confirm_open = false;
    s.force_error_len = 0;
    if (!s.stale_engine or s.update_stop != null or !forceRestartEnabled(a) or !a.engine.up() or a.engine.explicit_token != null) return;
    if (!(builtin.is_test and a.engine.scene != null) and (a.offscreen or a.engine.client == null)) return;
    const dir = resolveDataDir(a) orelse return;
    const pid = updatePid(engine_cli.lockHolder(a.gpa, a.io, dir), engine_cli.currentPid()) orelse return;
    if (pid != s.stale_pid or s.stale_generation != s.connection_generation) return;
    s.update_retry_pid = null;
    s.force_pending = true;
    s.force_acknowledged = false;
    s.force_generation = s.connection_generation;
    s.force_request = a.engine.call("StopEngine", .{}, .of(App, a, onForceStop));
    if (s.force_request != null) {
        s.force_timers +%= 1;
        if (!builtin.is_test) nanoui.App.after(force_timeout_ms, a, onForceTimeout);
    } else {
        forceFailure(a, "Couldn't request the restart: the engine is not responding.");
    }
    a.redraw();
}

fn onForceTimeout(ctx: ?*anyopaque) callconv(.c) void {
    const a: *App = @ptrCast(@alignCast(ctx.?));
    forceTimerFired(a);
}

/// Every attempt arms one timer of the same length, so they fire in order.
/// Only the newest attempt's timer may end the pending restart; an earlier
/// attempt's must not cut a later one short.
pub fn forceTimerFired(a: *App) void {
    const s = &a.engine_start;
    s.force_timers -|= 1;
    if (s.force_timers == 0) forceRestartTimedOut(a);
}

pub fn forceRestartTimedOut(a: *App) void {
    const s = &a.engine_start;
    if (!s.force_pending) return;
    if (s.force_generation != s.connection_generation) {
        // The old engine went away. A reconnect's EngineInfo settles the
        // restart (`observeEngineVersion`); without one in time, release the
        // dialog rather than hold every key behind it.
        forceFailure(a, if (a.engine.up())
            "The engine reconnected but hasn't reported its version yet."
        else
            "The engine stopped but hasn't reconnected yet. CodeGraff keeps trying to start it.");
        return;
    }
    if (s.force_request) |request| a.engine.cancel(request);
    if (s.force_acknowledged) {
        forceFailure(a, "The engine acknowledged shutdown but didn't disconnect in time. You can try again.");
    } else {
        forceFailure(a, "Couldn't confirm the restart: the engine did not respond in time. You can try again.");
    }
}

fn forceFailure(a: *App, text: []const u8) void {
    const s = &a.engine_start;
    s.force_pending = false;
    s.force_acknowledged = false;
    s.force_request = null;
    s.force_confirm_open = true;
    const n = @min(text.len, s.force_error.len);
    @memcpy(s.force_error[0..n], text[0..n]);
    s.force_error_len = n;
    a.redraw();
}

fn onForceStop(a: *App, id: u64, reply: @import("rpc.zig").Reply) void {
    const s = &a.engine_start;
    if (!s.force_pending or s.force_generation != s.connection_generation or s.force_request != id) return;
    s.force_request = null;
    if (reply == .err) {
        var message: [160]u8 = undefined;
        const text = std.fmt.bufPrint(&message, "Couldn't restart the engine: {s}", .{reply.err}) catch "Couldn't restart the engine: the request failed.";
        forceFailure(a, text);
        return;
    }
    if (reply != .ok or reply.ok != .object or reply.ok.object.get("ok") == null or reply.ok.object.get("ok").? != .bool or !reply.ok.object.get("ok").?.bool) {
        forceFailure(a, "Couldn't restart the engine: it returned an unexpected response.");
        return;
    }
    s.force_acknowledged = true;
    // An acknowledgment is not a restart. The banner remains until a newer
    // connection reports its current version.
    a.engine.expectReplacement();
    a.redraw();
}

/// Begin at most one automatic replacement per app session. A busy engine
/// keeps serving the current connection until it can safely shut down.
pub fn replaceOlderEngine(a: *App) void {
    if (a.engine_start.replaced_once or !enabled(a)) return;
    a.engine_start.replaced_once = true;
    requestUpdateStop(a, .automatic);
}

fn forceRestartEnabled(a: *const App) bool {
    if (a.offscreen or a.updates.windows_restart_pending) return false;
    const env = a.env orelse return false;
    return env.get("HARNESS_NANO_NO_ENGINE_START") == null;
}

fn enabled(a: *const App) bool {
    if (a.offscreen or a.engine.scene != null or a.updates.windows_restart_pending) return false;
    const env = a.env orelse return false;
    return env.get("HARNESS_NANO_NO_ENGINE_START") == null;
}

fn onTick(ctx: ?*anyopaque) callconv(.c) void {
    const a: *App = @ptrCast(@alignCast(ctx.?));
    if (!enabled(a) or a.engine.state == .connected) {
        a.engine_start.ticking = false;
        return;
    }
    tick(a);
    nanoui.App.after(if (a.engine_start.status == .starting) starting_tick_ms else tick_ms, a, onTick);
}

pub fn tick(a: *App) void {
    const s = &a.engine_start;
    reap(s);
    const now = nowMs(a.io);
    const env = a.env orelse return;
    const path = find(a.gpa, a.io, env);
    defer if (path) |p| a.gpa.free(p);
    switch (next(.{
        .connected = a.engine.state == .connected,
        .child_running = s.pid != null,
        .found = path != null,
        .failed = s.failed,
        .since_last_start_ms = now - s.last_start,
    })) {
        .nothing => {},
        .missing => setStatus(a, .missing),
        .give_up => setStatus(a, .failed),
        .start => {
            s.last_start = now;
            s.answered = false;
            s.pid = spawn(a, path.?) catch |e| {
                std.log.warn("harness-nano: couldn't start the engine: {t}", .{e});
                s.failed += 1;
                return;
            };
            a.engine.wakeAfterSpawn();
            setStatus(a, .starting);
        },
    }
}

/// The engine started from here, if it has stopped: let it go, and count
/// it when it stopped before answering.
fn reap(s: *State) void {
    const pid = s.pid orelse return;
    if (comptime builtin.os.tag == .windows) {
        const w = struct {
            extern "kernel32" fn WaitForSingleObject(hHandle: *anyopaque, dwMilliseconds: u32) callconv(.winapi) u32;
            extern "kernel32" fn CloseHandle(hObject: *anyopaque) callconv(.winapi) i32;
        };
        if (w.WaitForSingleObject(pid, 0) == 0x00000102) return;
        _ = w.CloseHandle(pid);
    } else {
        if (std.c.waitpid(pid, null, std.c.W.NOHANG) == 0) return;
    }
    s.pid = null;
    if (!s.answered) s.failed += 1;
}

fn spawn(a: *App, path: []const u8) !std.c.pid_t {
    var log: ?std.Io.File = null;
    if (a.settings.dataDir()) |dir| {
        const logs = try std.fs.path.join(a.gpa, &.{ dir, "logs" });
        defer a.gpa.free(logs);
        std.Io.Dir.cwd().createDirPath(a.io, logs) catch {};
        const name = try std.fs.path.join(a.gpa, &.{ logs, log_name });
        defer a.gpa.free(name);
        log = std.Io.Dir.cwd().createFile(a.io, name, .{ .truncate = true }) catch null;
    }
    defer if (log) |f| f.close(a.io);
    const out: std.process.SpawnOptions.StdIo = if (log) |f| .{ .file = f } else .ignore;
    const child = try std.process.spawn(a.io, .{
        .argv = &.{ path, "headless" },
        .create_no_window = true,
        .environ_map = a.env,
        .stdin = .ignore,
        .stdout = out,
        .stderr = out,
        // A group of its own: it outlives this app and its signals.
        .pgid = if (builtin.os.tag == .windows) null else 0,
    });
    return child.id orelse error.NoPid;
}

pub const log_name = "harness-nano-engine.log";

fn setStatus(a: *App, status: Status) void {
    const s = &a.engine_start;
    if (s.status == status and s.message_len > 0) return;
    s.status = status;
    const text = switch (status) {
        .idle => "",
        .starting => "Starting the engine…",
        .missing => "CodeGraff isn't installed: install it, or start an engine with `harness headless`",
        .failed => std.fmt.bufPrint(&s.message, "The engine didn't start: see {s} in {s}/logs", .{ log_name, a.settings.dataDir() orelse "the data folder" }) catch "The engine didn't start",
    };
    if (text.ptr != @as([*]const u8, &s.message)) @memcpy(s.message[0..text.len], text);
    s.message_len = text.len;
    a.redraw();
}

/// What the composer says while there's no engine.
pub fn waiting(a: *const App) []const u8 {
    const s = &a.engine_start;
    if (s.status == .idle or s.message_len == 0) return "Waiting for the engine…";
    return s.message[0..s.message_len];
}

fn nowMs(io: std.Io) i64 {
    return @intCast(std.Io.Clock.real.now(io).toMilliseconds());
}

const testing = std.testing;

test "start when nothing answers and nothing of ours runs; never twice at once" {
    const base: Facts = .{ .connected = false, .child_running = false, .found = true, .failed = 0, .since_last_start_ms = std.math.maxInt(i32) };
    try testing.expectEqual(Step.start, next(base));
    var f = base;
    f.connected = true;
    try testing.expectEqual(Step.nothing, next(f));
    f = base;
    f.child_running = true;
    try testing.expectEqual(Step.nothing, next(f));
    f = base;
    f.since_last_start_ms = retry_ms - 1;
    try testing.expectEqual(Step.nothing, next(f));
    f = base;
    f.found = false;
    try testing.expectEqual(Step.missing, next(f));
    f = base;
    f.failed = max_failed;
    try testing.expectEqual(Step.give_up, next(f));
    f.failed = max_failed - 1;
    try testing.expectEqual(Step.start, next(f));
}

test "harness is looked for in the override, the app, ~/Applications, then PATH" {
    var env = Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HOME", "/Users/synthetic");
    try env.put("PATH", "/opt/a::/usr/local/bin");
    try env.put("HARNESS_NANO_ENGINE_BIN", "/tmp/fake-harness");
    const got = try candidatesFor(testing.allocator, &env, null, .macos);
    defer {
        for (got) |p| testing.allocator.free(p);
        testing.allocator.free(got);
    }
    const want = [_][]const u8{
        "/tmp/fake-harness",
        "/Applications/CodeGraff.app/Contents/MacOS/harness",
        "/Applications/Harness.app/Contents/MacOS/harness",
        "/Users/synthetic" ++ std.fs.path.sep_str ++ "Applications/CodeGraff.app/Contents/MacOS/harness",
        "/Users/synthetic" ++ std.fs.path.sep_str ++ "Applications/Harness.app/Contents/MacOS/harness",
        "/opt/a" ++ std.fs.path.sep_str ++ "harness",
        "/usr/local/bin" ++ std.fs.path.sep_str ++ "harness",
    };
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
}

test "Windows portable Nano finds its sibling and PATH harness executables" {
    var env = Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HOME", "/synthetic-home");
    try env.put("PATH", "C:\\tools;D:\\Harness");
    const got = try candidatesFor(testing.allocator, &env, "/portable/harness-nano.exe", .windows);
    defer {
        for (got) |p| testing.allocator.free(p);
        testing.allocator.free(got);
    }
    const sibling = try std.fs.path.join(testing.allocator, &.{ "/portable", "harness.exe" });
    defer testing.allocator.free(sibling);
    const path_first = try std.fs.path.join(testing.allocator, &.{ "C:\\tools", "harness.exe" });
    defer testing.allocator.free(path_first);
    const path_second = try std.fs.path.join(testing.allocator, &.{ "D:\\Harness", "harness.exe" });
    defer testing.allocator.free(path_second);
    try testing.expectEqual(@as(usize, 7), got.len);
    try testing.expectEqualStrings(sibling, got[0]);
    try testing.expectEqualStrings(path_first, got[5]);
    try testing.expectEqualStrings(path_second, got[6]);
}

test "CARGO_TARGET_DIR in a Windows checkout follows the bundled engine and precedes PATH" {
    var storage = std.heap.ArenaAllocator.init(testing.allocator);
    defer storage.deinit();
    const arena = storage.allocator();
    var env = Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HARNESS_ENGINE_BIN", "override.exe");
    try env.put("CARGO_TARGET_DIR", "Cargo output");
    try env.put("PATH", "tools");
    const root = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, ".", arena);
    const dir = try std.fs.path.join(arena, &.{ root, "apps", "nano", "zig-out", "bin" });
    const exe = try std.fs.path.join(arena, &.{ dir, "harness-nano.exe" });
    const got = try directEngineCandidatesFor(arena, &env, exe, .windows);
    try testing.expectEqualStrings("override.exe", got[0]);
    try testing.expectEqualStrings(try std.fs.path.join(arena, &.{ dir, "harness-engine.exe" }), got[1]);
    try testing.expectEqualStrings(try std.fs.path.join(arena, &.{ "tools", "harness-engine.exe" }), got[got.len - 1]);
    for ([_][]const u8{ "app-dev", "dist", "release", "debug", "headless" }) |profile| {
        const want = try std.fs.path.join(arena, &.{ root, "Cargo output", profile, "harness-engine.exe" });
        for (got[2 .. got.len - 1]) |path| {
            if (std.mem.eql(u8, path, want)) break;
        } else return error.MissingConfiguredEngine;
    }
}

test "direct engine candidates prefer sibling harness-engine binary" {
    var env = Map.init(testing.allocator);
    defer env.deinit();
    try env.put("HOME", "/Users/synthetic");
    try env.put("PATH", "/usr/local/bin");
    const got = try directEngineCandidatesFor(testing.allocator, &env, "/Applications/Harness.app/Contents/MacOS/harness-nano", .macos);
    defer {
        for (got) |p| testing.allocator.free(p);
        testing.allocator.free(got);
    }
    try testing.expectEqualStrings("/Applications/Harness.app/Contents/MacOS" ++ std.fs.path.sep_str ++ "harness-engine", got[0]);
    try testing.expectEqualStrings("/usr/local/bin" ++ std.fs.path.sep_str ++ "harness-engine", got[got.len - 1]);
}

test "engine update ignores a stale stamp and only a matching engine reply arms reconnect" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer gpa.free(dir);
    var env = Map.init(gpa);
    defer env.deinit();
    try env.put("HARNESS_DATA_DIR", dir);
    var a: App = .init(gpa, io, 1);
    defer a.deinit();
    a.env = &env;
    a.engine.state = .connected;
    // No socket or child process. Stand in for the engine with local replies.
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, gpa,
        \\{"StopEngineForUpdate":{"$seq":[{"$err":"The local engine is busy"},{"$err":"unknown method"},{"pid":17},{"pid":2000000000}]}}
    , .{});
    const stamp = if (builtin.os.tag == .windows) engine_cli.windows_pid_name else engine_cli.lock_name;
    try tmp.dir.writeFile(io, .{ .sub_path = stamp, .data = "2000000000\n" });
    requestUpdateStop(&a, .once);
    try testing.expectEqual(@as(usize, 0), a.engine.sent.items.len);

    const lock = try tmp.dir.createFile(io, engine_cli.lock_name, .{ .read = true, .truncate = false, .lock = .exclusive, .lock_nonblocking = true });
    defer lock.close(io);
    for (0..4) |i| {
        requestUpdateStop(&a, .once);
        requestUpdateStop(&a, .once); // A second request cannot race the first.
        try testing.expectEqual(i + 1, a.engine.sent.items.len);
        var req = try std.json.parseFromSlice(std.json.Value, gpa, a.engine.sent.items[i], .{});
        defer req.deinit();
        try testing.expectEqualStrings("StopEngineForUpdate", req.value.object.get("method").?.string);
        try testing.expectEqual(@as(i64, 2_000_000_000), req.value.object.get("params").?.object.get("pid").?.integer);
        try testing.expect(a.engine.pump());
        try testing.expect(a.engine_start.update_stop == null);
        try testing.expect(a.engine_start.update_retry_pid == null);
        try testing.expectEqual(i == 3, a.engine.retry_hint.load(.acquire) == .replacing);
        try testing.expectEqual(.connected, a.engine.state);
        try testing.expect(a.engine_start.pid == null);
        try testing.expectEqual(i + 1, a.engine.sent.items.len);
    }
}

test "engine update retries a busy 0.2.262 engine after it goes idle" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer gpa.free(dir);
    var env = Map.init(gpa);
    defer env.deinit();
    try env.put("HARNESS_DATA_DIR", dir);
    var a: App = .init(gpa, io, 1);
    defer a.deinit();
    a.env = &env;
    a.engine.state = .connected;
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, gpa,
        \\{"StopEngineForUpdate":{"$seq":[{"$err":"The local engine is busy"},{"pid":2000000000},{"$err":"unknown method"}]}}
    , .{});
    const stamp = if (builtin.os.tag == .windows) engine_cli.windows_pid_name else engine_cli.lock_name;
    try tmp.dir.writeFile(io, .{ .sub_path = stamp, .data = "2000000000\n" });
    const lock = try tmp.dir.createFile(io, engine_cli.lock_name, .{ .read = true, .truncate = false, .lock = .exclusive, .lock_nonblocking = true });
    defer lock.close(io);

    // The initial mismatch has already triggered the automatic request. Drive
    // the retry clock manually, with the same connection and no window.
    a.engine_start.replaced_once = true;
    requestUpdateStop(&a, .automatic);
    try testing.expect(a.engine.pump());
    try testing.expectEqual(.connected, a.engine.state);
    retryUpdateStop(&a);
    try testing.expectEqual(@as(usize, 2), a.engine.sent.items.len);
    try testing.expect(a.engine.pump());
    try testing.expectEqual(.connected, a.engine.state);

    // The engine rechecks idleness after acknowledging, so an acknowledgment
    // without a disconnect is retryable too. An unsupported request isn't.
    retryUpdateStop(&a);
    try testing.expectEqual(@as(usize, 3), a.engine.sent.items.len);
    try testing.expect(a.engine.pump());
    retryUpdateStop(&a);
    try testing.expectEqual(@as(usize, 3), a.engine.sent.items.len);
}

test "engine update accepts only a representable non-self owner of a held lock" {
    try testing.expectEqual(@as(?u32, 73), updatePid(.{ .pid = 73 }, 99));
    try testing.expectEqual(@as(?u32, null), updatePid(.none, 99));
    for ([_]i64{ -1, 0, 1, 99, @as(i64, std.math.maxInt(u32)) + 1 }) |n| {
        try testing.expectEqual(@as(?u32, null), updatePid(.{ .pid = n }, 99));
    }
    if (comptime builtin.os.tag != .windows) {
        try testing.expectEqual(@as(?u32, null), updatePid(.{ .pid = @as(i64, std.math.maxInt(std.c.pid_t)) + 1 }, 99));
    }
}

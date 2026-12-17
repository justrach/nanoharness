//! `harness cua mcp [--turn-scoped]`: stdio-to-socket MCP proxy for agents.
//! Answers `initialize`, `notifications/initialized`, `ping`, `tools/list`,
//! and (when `--turn-scoped`) `nanocua/turnProtocol` locally without launching
//! Harness.app. On first `tools/call`, connects to `mcp.sock` (auto-launching
//! Harness.app in the background via `open -g -a <Harness.app>` on macOS when
//! permitted), negotiates `nanocua/turnScope` when `--turn-scoped`, and pumps
//! NDJSON until EOF. Zero `nanoui` dependency.
const std = @import("std");
const builtin = @import("builtin");
const framing = @import("framing.zig");
const sockpath = @import("sockpath.zig");
const mcp = @import("mcp.zig");
const tools = @import("tools.zig");
const turn_input = @import("turn_input.zig");

const posix = framing.posix_supported;

extern "c" fn socket(domain: c_int, kind: c_int, protocol: c_int) c_int;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn usleep(us: c_uint) c_int;
extern "c" fn _NSGetExecutablePath(buf: [*]u8, size: *u32) c_int;
extern "c" fn execv(path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;

pub const Launcher = struct {
    ptr: ?*anyopaque = null,
    launch: *const fn (ptr: ?*anyopaque) bool,
};

const not_running = "Harness isn't running and couldn't be opened. Ask the user to open Harness.app.";
const not_listening = "Harness Computer Use didn't start listening. Ask the user to open Harness.app and check Settings › Agents.";

pub const Session = struct {
    gpa: std.mem.Allocator,
    scoped: bool = false,
    socket_path: [:0]const u8,
    in_fd: c_int = 0,
    out_fd: c_int = 1,
    launcher: ?Launcher = null,
    launch_retries: usize = 100,

    pub fn pump(s: *Session) !void {
        if (comptime !posix) return error.Unsupported;
        var runner: Runner = .{
            .session = s,
            .hub = .{
                .gpa = s.gpa,
                .sink = .{ .ptr = undefined, .send = Runner.toOut },
                .backend = .{ .ptr = undefined, .call = unreachableCall },
                .clock = zero,
            },
        };
        runner.hub.sink.ptr = &runner;
        defer runner.deinit();
        runner.pump();
    }
};

const Runner = struct {
    session: *Session,
    hub: mcp.Hub,
    fd: ?c_int = null,
    lines: framing.Lines = .{},
    done: bool = false,

    fn deinit(r: *Runner) void {
        r.lines.deinit(r.session.gpa);
        r.hub.deinit();
        if (r.fd) |fd| _ = close(fd);
    }

    fn toOut(ptr: *anyopaque, _: u64, text: []const u8) void {
        const r: *Runner = @ptrCast(@alignCast(ptr));
        _ = framing.writeAll(r.session.out_fd, text);
        _ = framing.writeAll(r.session.out_fd, "\n");
    }

    fn pump(r: *Runner) void {
        var buf: [64 * 1024]u8 = undefined;
        while (!r.done) {
            var fds = [_]std.posix.pollfd{
                .{ .fd = r.session.in_fd, .events = std.posix.POLL.IN, .revents = 0 },
                .{ .fd = r.fd orelse -1, .events = std.posix.POLL.IN, .revents = 0 },
            };
            _ = std.posix.poll(&fds, -1) catch return;
            if (fds[1].revents != 0) {
                const n = std.c.read(fds[1].fd, &buf, buf.len);
                // The app quit. Exiting closes the agent's end so it can restart.
                if (n <= 0 or !framing.writeAll(r.session.out_fd, buf[0..@intCast(n)])) return;
            }
            if (fds[0].revents != 0) {
                const n = std.c.read(r.session.in_fd, &buf, buf.len);
                if (n <= 0 or !r.lines.feed(r.session.gpa, buf[0..@intCast(n)], r, line)) return;
            }
        }
    }

    fn line(r: *Runner, l: []const u8) void {
        if (r.session.scoped and r.protocolProbe(l)) return;
        if (!needsApp(r.session.gpa, l)) return r.hub.handle(0, l);
        const fd = r.fd orelse r.open(l) orelse return;
        if (!framing.writeAll(fd, l) or !framing.writeAll(fd, "\n")) r.done = true;
    }

    fn protocolProbe(r: *Runner, line_text: []const u8) bool {
        var arena: std.heap.ArenaAllocator = .init(r.session.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const msg = std.json.parseFromSliceLeaky(std.json.Value, a, line_text, .{}) catch return false;
        if (msg != .object) return false;
        const method = msg.object.get("method") orelse return false;
        if (method != .string or !std.mem.eql(u8, method.string, "nanocua/turnProtocol")) return false;
        const id = std.json.Stringify.valueAlloc(a, msg.object.get("id") orelse return false, .{}) catch return false;
        r.hub.sendResult(0, id, "{}");
        return true;
    }

    fn open(r: *Runner, l: []const u8) ?c_int {
        if (connect(r.session.socket_path)) |fd| return r.keep(fd, l);
        const launched = if (r.session.launcher) |launcher|
            launcher.launch(launcher.ptr)
        else
            launchApp();
        if (!launched) {
            r.answer(l, not_running);
            return null;
        }
        for (0..r.session.launch_retries) |_| {
            _ = usleep(100_000);
            if (connect(r.session.socket_path)) |fd| return r.keep(fd, l);
        }
        r.answer(l, not_listening);
        return null;
    }

    fn keep(r: *Runner, fd: c_int, l: []const u8) ?c_int {
        if (r.session.scoped and !confirmScope(fd)) {
            _ = close(fd);
            r.answer(l, "The open Harness app does not support turn-scoped input. Quit it and open the updated version.");
            return null;
        }
        r.fd = fd;
        return fd;
    }

    fn answer(r: *Runner, l: []const u8, why: []const u8) void {
        const reply = unreachableLine(r.session.gpa, l, why) catch return;
        defer r.session.gpa.free(reply);
        toOut(r, 0, reply);
    }
};

fn zero() f64 {
    return 0;
}

fn unreachableCall(_: *anyopaque, _: tools.Tool, _: tools.Args, reply: *mcp.Reply) void {
    reply.fail("harness cua mcp can't run tools itself");
}

fn confirmScope(fd: c_int) bool {
    if (!framing.writeAll(fd, turn_input.hello ++ "\n")) return false;
    var received: [turn_input.ack.len]u8 = undefined;
    var offset: usize = 0;
    while (offset < received.len) {
        var fds = [_]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
        if ((std.posix.poll(&fds, 250) catch return false) == 0) return false;
        const n = std.c.read(fd, received[offset..].ptr, received.len - offset);
        if (n <= 0) return false;
        offset += @intCast(n);
    }
    return std.mem.eql(u8, &received, turn_input.ack);
}

/// Runs the stdio-to-socket MCP proxy for `harness cua mcp [--turn-scoped]`.
pub fn run(gpa: std.mem.Allocator, env: *const std.process.Environ.Map, scoped: bool) !u8 {
    if (comptime !posix) return 1;
    var buf: [512]u8 = undefined;
    const sock = try sockpath.path(&buf, env, sockpath.realHome());
    var session: Session = .{
        .gpa = gpa,
        .scoped = scoped,
        .socket_path = sock,
    };
    try session.pump();
    return 0;
}

/// Whether a line needs the app: only a `tools/call` does.
pub fn needsApp(gpa: std.mem.Allocator, line: []const u8) bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const msg = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), line, .{}) catch return false;
    if (msg != .object) return false;
    const method = msg.object.get("method") orelse return false;
    return method == .string and std.mem.eql(u8, method.string, "tools/call");
}

/// The answer to a `tools/call` when the app can't be reached.
/// Caller owns the returned slice (`a.free`).
pub fn unreachableLine(a: std.mem.Allocator, line: []const u8, why: []const u8) ![]const u8 {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const tmp = arena.allocator();
    const msg = try std.json.parseFromSliceLeaky(std.json.Value, tmp, line, .{});
    const id_val: std.json.Value = if (msg == .object) (msg.object.get("id") orelse .null) else .null;
    const id = try std.json.Stringify.valueAlloc(tmp, id_val, .{});
    var aw: std.Io.Writer.Allocating = .init(a);
    errdefer aw.deinit();
    try mcp.writeResult(&aw.writer, id, &.{.{ .text = why }}, true);
    return try aw.toOwnedSlice();
}

/// The app's socket, opening Harness.app if it isn't running; null if it can't.
pub fn connectOrOpen(path: [:0]const u8) ?c_int {
    if (connect(path)) |fd| return fd;
    if (!launchApp()) return null;
    for (0..100) |_| {
        _ = usleep(100_000);
        if (connect(path)) |fd| return fd;
    }
    return null;
}

pub fn connect(path: [:0]const u8) ?c_int {
    if (comptime !posix) return null;
    var addr: std.c.sockaddr.un = .{ .path = @splat(0) };
    if (path.len >= addr.path.len) return null;
    @memcpy(addr.path[0..path.len], path);
    const fd = socket(1, 1, 0);
    if (fd < 0) return null;
    if (std.c.connect(fd, @ptrCast(&addr), @sizeOf(@TypeOf(addr))) != 0) {
        _ = close(fd);
        return null;
    }
    return fd;
}

fn launchDisabled() bool {
    const raw = std.c.getenv("HARNESS_CUA_NO_LAUNCH") orelse return false;
    const val = std.mem.span(raw);
    return val.len > 0 and !std.mem.eql(u8, val, "0");
}

fn bundleHasNano(bundle: []const u8) bool {
    var buf: [1024]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}/Contents/MacOS/harness-nano", .{bundle}, 0) catch return false;
    return std.c.access(z, std.c.X_OK) == 0;
}

fn resolveBundle(buf: *[1024]u8) ?[:0]const u8 {
    if (comptime builtin.os.tag != .macos) return null;
    var exe_buf: [1024]u8 = undefined;
    var size: u32 = exe_buf.len;
    if (_NSGetExecutablePath(&exe_buf, &size) == 0) {
        const exe = std.mem.sliceTo(&exe_buf, 0);
        if (std.mem.indexOf(u8, exe, ".app/Contents/MacOS/")) |end| {
            const bundle = exe[0 .. end + 4];
            if (bundleHasNano(bundle)) {
                return std.fmt.bufPrintSentinel(buf, "{s}", .{bundle}, 0) catch null;
            }
        }
    }
    if (findInApplications(buf, "", bundleHasNano)) |bundle| return bundle;
    return findInApplications(buf, sockpath.realHome() orelse return null, bundleHasNano);
}

fn findInApplications(buf: *[1024]u8, base: []const u8, comptime hasNano: fn ([]const u8) bool) ?[:0]const u8 {
    for (@import("../brand.zig").bundle_folders) |folder| {
        const candidate = std.fmt.bufPrintSentinel(buf, "{s}/Applications/{s}", .{ base, folder }, 0) catch continue;
        if (hasNano(candidate)) return candidate;
    }
    return null;
}

test "cua proxy: external CLI finds a fresh CodeGraff install and falls back to Harness" {
    const Installed = struct {
        fn fresh(path: []const u8) bool {
            return std.mem.eql(u8, path, "/Applications/CodeGraff.app");
        }
        fn legacy(path: []const u8) bool {
            return std.mem.eql(u8, path, "/Users/demo/Applications/Harness.app");
        }
        fn both(path: []const u8) bool {
            return std.mem.eql(u8, path, "/Users/demo/Applications/CodeGraff.app") or legacy(path);
        }
    };
    var buf: [1024]u8 = undefined;
    try std.testing.expectEqualStrings("/Applications/CodeGraff.app", findInApplications(&buf, "", Installed.fresh) orelse "");
    try std.testing.expectEqualStrings("/Users/demo/Applications/CodeGraff.app", findInApplications(&buf, "/Users/demo", Installed.both) orelse "");
    try std.testing.expectEqualStrings("/Users/demo/Applications/Harness.app", findInApplications(&buf, "/Users/demo", Installed.legacy) orelse "");
    try std.testing.expect(findInApplications(&buf, "", Installed.legacy) == null);
}

/// Launches `Harness.app` in the background (`open -g -a <Harness.app>`) on
/// macOS without linking `nanoui` / AppKit. Redirects stdio to `/dev/null`
/// so `open` never touches the MCP stdio stream.
pub fn launchApp() bool {
    if (comptime builtin.os.tag != .macos) return false;
    if (launchDisabled()) return false;
    var bundle_buf: [1024]u8 = undefined;
    const bundle = resolveBundle(&bundle_buf) orelse return false;

    const pid = std.c.fork();
    if (pid < 0) return false;
    if (pid == 0) {
        const devnull = std.c.open("/dev/null", .{ .ACCMODE = .RDWR });
        if (devnull >= 0) {
            _ = std.c.dup2(devnull, 0);
            _ = std.c.dup2(devnull, 1);
            _ = std.c.dup2(devnull, 2);
            if (devnull > 2) _ = close(devnull);
        }
        const argv = [_:null]?[*:0]const u8{
            "/usr/bin/open",
            "-g",
            "-a",
            bundle.ptr,
            null,
        };
        _ = execv("/usr/bin/open", &argv);
        std.c._exit(127);
    }
    var status: c_int = 0;
    while (std.c.waitpid(pid, &status, 0) < 0) {
        if (std.c._errno().* != @backingInt(std.c.E.INTR)) return false;
    }
    return (status & 0x7f) == 0 and ((status >> 8) & 0xff) == 0;
}

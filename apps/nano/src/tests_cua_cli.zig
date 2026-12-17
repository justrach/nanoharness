//! Embedded NanoCUA CLI argument parsing and stdio-to-socket MCP proxy tests.
//! All tests are deterministic (synthetic pipes/sockets, injected launcher, no sleeps).
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;

const tools = @import("cua/tools.zig");
const turn_input = @import("cua/turn_input.zig");
const mcp = @import("cua/mcp.zig");
const proxy = @import("cua/proxy.zig");

fn clock() f64 {
    return 100.0;
}

const Recorder = struct {
    calls: usize = 0,

    fn call(ptr: *anyopaque, tool: tools.Tool, _: tools.Args, reply: *mcp.Reply) void {
        const r: *Recorder = @ptrCast(@alignCast(ptr));
        r.calls += 1;
        if (tool == .click) reply.text("clicked") else reply.text("ok");
    }
};

fn writeAllFd(fd: c_int, bytes: []const u8) bool {
    var rest = bytes;
    while (rest.len > 0) {
        const n = std.c.write(fd, rest.ptr, rest.len);
        if (n <= 0) return false;
        rest = rest[@intCast(n)..];
    }
    return true;
}

// ---------------------------------------------------------------------------
// CLI parsing & stdio-to-socket proxy contract (CUA-C1 .. CUA-C4)
// ---------------------------------------------------------------------------

test "cua cli: released Graff uses the bundled alias only for computer use" {
    if (comptime builtin.os.tag != .macos) return;
    const cli = @import("cli_main.zig");
    const alias = "/Applications/Harness.app/Contents/Resources/bin/nanocua.app/Contents/MacOS/nanocua";
    const plain = cli.parseInvocation(alias, &.{"mcp"});
    try testing.expect(plain == .ok and plain.ok == .cua and plain.ok.cua == .mcp);
    try testing.expect(!plain.ok.cua.mcp.turn_scoped);
    const scoped = cli.parseInvocation(alias, &.{ "mcp", "--turn-scoped" });
    try testing.expect(scoped == .ok and scoped.ok.cua.mcp.turn_scoped);
    const status = cli.parseInvocation(alias, &.{ "ctl", "status", "--json" });
    try testing.expect(status == .ok and status.ok.cua.ctl.json and status.ok.cua.ctl.cmd == .status);
    try testing.expect(cli.parseInvocation(alias, &.{"login"}) != .ok);
    try testing.expect(cli.parseInvocation(alias, &.{ "mcp", "--unknown" }) != .ok);
    try testing.expect(cli.parseInvocation(alias, &.{}) != .ok);
    try testing.expect(cli.parseInvocation("/usr/local/bin/harness", &.{"mcp"}).ok == .mcp);
}

test "cua cli: parseArgs accepts valid cua mcp and cua ctl invocations" {
    if (comptime builtin.os.tag == .windows) return;
    const cli = @import("cli_main.zig");

    const mcp_plain = cli.parseArgs(&.{ "cua", "mcp" });
    try testing.expect(mcp_plain == .ok);
    try testing.expect(!mcp_plain.ok.cua.mcp.turn_scoped);

    const mcp_scoped = cli.parseArgs(&.{ "cua", "mcp", "--turn-scoped" });
    try testing.expect(mcp_scoped == .ok);
    try testing.expect(mcp_scoped.ok.cua.mcp.turn_scoped);

    const ctl_status = cli.parseArgs(&.{ "cua", "ctl", "status", "--json" });
    try testing.expect(ctl_status == .ok);
    try testing.expectEqual(cli.CuaCtlAction.status, ctl_status.ok.cua.ctl.cmd);
    try testing.expect(ctl_status.ok.cua.ctl.json);

    const ctl_stop = cli.parseArgs(&.{ "cua", "ctl", "stop" });
    try testing.expect(ctl_stop == .ok);
    try testing.expectEqual(cli.CuaCtlAction.stop, ctl_stop.ok.cua.ctl.cmd);

    const ctl_open = cli.parseArgs(&.{ "cua", "ctl", "open" });
    try testing.expect(ctl_open == .ok);
    try testing.expectEqual(cli.CuaCtlAction.open, ctl_open.ok.cua.ctl.cmd);

    const ctl_off = cli.parseArgs(&.{ "cua", "ctl", "off", "whole_screen" });
    try testing.expect(ctl_off == .ok);
    try testing.expectEqual(cli.CuaCtlAction{ .off = .whole_screen }, ctl_off.ok.cua.ctl.cmd);

    const ctl_allow = cli.parseArgs(&.{ "cua", "ctl", "allow", "input", "--from=graff", "--json" });
    try testing.expect(ctl_allow == .ok);
    try testing.expectEqual(cli.CuaCtlAction{ .allow = .input }, ctl_allow.ok.cua.ctl.cmd);
    try testing.expectEqualStrings("graff", ctl_allow.ok.cua.ctl.from);
    try testing.expect(ctl_allow.ok.cua.ctl.json);

    const ctl_resume = cli.parseArgs(&.{ "cua", "ctl", "allow", "resume" });
    try testing.expect(ctl_resume == .ok);
    try testing.expectEqual(cli.CuaCtlAction{ .allow = .@"resume" }, ctl_resume.ok.cua.ctl.cmd);

    const ctl_grant = cli.parseArgs(&.{ "cua", "ctl", "grant", "accessibility" });
    try testing.expect(ctl_grant == .ok);
    try testing.expectEqual(cli.CuaCtlAction{ .grant = .accessibility }, ctl_grant.ok.cua.ctl.cmd);

    const ctl_screen = cli.parseArgs(&.{ "cua", "ctl", "grant", "screen" });
    try testing.expect(ctl_screen == .ok);
    try testing.expectEqual(cli.CuaCtlAction{ .grant = .screen }, ctl_screen.ok.cua.ctl.cmd);
}

test "cua cli: parseArgs rejects invalid cua arguments" {
    if (comptime builtin.os.tag == .windows) return;
    const cli = @import("cli_main.zig");

    const missing_sub = cli.parseArgs(&.{"cua"});
    try testing.expectEqualStrings("cua", switch (missing_sub) {
        .missing_value => |v| v,
        else => return error.ExpectedMissingValue,
    });

    const bad_sub = cli.parseArgs(&.{ "cua", "bogus" });
    try testing.expectEqualStrings("bogus", switch (bad_sub) {
        .bad_arg => |v| v,
        else => return error.ExpectedBadArg,
    });

    const bad_mcp_flag = cli.parseArgs(&.{ "cua", "mcp", "--bogus" });
    try testing.expectEqualStrings("--bogus", switch (bad_mcp_flag) {
        .bad_arg => |v| v,
        else => return error.ExpectedBadArg,
    });

    const missing_ctl = cli.parseArgs(&.{ "cua", "ctl" });
    try testing.expectEqualStrings("ctl", switch (missing_ctl) {
        .missing_value => |v| v,
        else => return error.ExpectedMissingValue,
    });

    const bad_off_resume = cli.parseArgs(&.{ "cua", "ctl", "off", "resume" });
    try testing.expectEqualStrings("resume", switch (bad_off_resume) {
        .bad_arg => |v| v,
        else => return error.ExpectedBadArg,
    });

    const bad_grant = cli.parseArgs(&.{ "cua", "ctl", "grant", "camera" });
    try testing.expectEqualStrings("camera", switch (bad_grant) {
        .bad_arg => |v| v,
        else => return error.ExpectedBadArg,
    });

    const extra_status = cli.parseArgs(&.{ "cua", "ctl", "status", "extra" });
    try testing.expectEqualStrings("extra", switch (extra_status) {
        .bad_arg => |v| v,
        else => return error.ExpectedBadArg,
    });
}

test "cua proxy: handles local MCP handshake and turnProtocol without launching app" {
    if (comptime builtin.os.tag == .windows) return;
    const gpa = testing.allocator;

    try testing.expect(proxy.needsApp(gpa, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"click\"}}"));
    try testing.expect(!proxy.needsApp(gpa, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\"}"));
    try testing.expect(!proxy.needsApp(gpa, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}"));
    try testing.expect(!proxy.needsApp(gpa, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\"}"));
    try testing.expect(!proxy.needsApp(gpa, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"nanocua/turnProtocol\"}"));
    try testing.expect(!proxy.needsApp(gpa, "{not json"));

    const err_line = try proxy.unreachableLine(gpa, "{\"id\":\"req-1\",\"method\":\"tools/call\"}", "open Harness");
    defer gpa.free(err_line);
    try testing.expect(std.mem.indexOf(u8, err_line, "\"id\":\"req-1\"") != null);
    try testing.expect(std.mem.indexOf(u8, err_line, "\"isError\":true") != null);

    var in_fds: [2]c_int = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&in_fds));
    defer {
        _ = std.c.close(in_fds[0]);
        if (in_fds[1] >= 0) _ = std.c.close(in_fds[1]);
    }
    // pump writes synchronously. An output pipe can fill before this same
    // thread gets to read it. Capture the complete NDJSON stream on disk.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const sink = try tmp.dir.createFile(testing.io, "replies.ndjson", .{});
    defer sink.close(testing.io);

    // Keep the requests small, but exercise more than 64 KiB of replies.
    const list_count = 16;
    const requests =
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\"}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n";
    try testing.expect(writeAllFd(in_fds[1], requests));
    for (0..list_count) |i| {
        var buf: [96]u8 = undefined;
        const request = try std.fmt.bufPrint(&buf, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"tools/list\"}}\n", .{10 + i});
        try testing.expect(writeAllFd(in_fds[1], request));
    }
    try testing.expect(writeAllFd(in_fds[1], "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"nanocua/turnProtocol\"}\n"));
    _ = std.c.close(in_fds[1]);
    in_fds[1] = -1;

    const CountLauncher = struct {
        launches: usize = 0,
        fn launch(ptr: ?*anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(ptr.?));
            self.launches += 1;
            return false;
        }
    };
    var cl: CountLauncher = .{};
    var session: proxy.Session = .{
        .gpa = gpa,
        .scoped = true,
        .socket_path = "/tmp/nh-cua-nonexistent-handshake.sock",
        .in_fd = in_fds[0],
        .out_fd = sink.handle,
        .launcher = .{ .ptr = &cl, .launch = CountLauncher.launch },
        .launch_retries = 0,
    };
    try session.pump();
    try testing.expectEqual(@as(usize, 0), cl.launches);

    const out = try tmp.dir.readFileAlloc(testing.io, "replies.ndjson", gpa, .limited(1 << 20));
    defer gpa.free(out);
    try testing.expect(out.len > 64 * 1024);
    try testing.expectEqual(@as(usize, 3 + list_count), std.mem.count(u8, out, "\n"));
    try testing.expect(std.mem.indexOf(u8, out, "\"protocolVersion\"") != null);
    try testing.expect(std.mem.indexOf(u8, out, "\"id\":2,\"result\":{}") != null);
    try testing.expectEqual(@as(usize, list_count), std.mem.count(u8, out, "\"get_ui_tree\""));
    try testing.expect(std.mem.indexOf(u8, out, "\"id\":4,\"result\":{}") != null);
}

test "cua proxy: turn-scoped socket roundtrip claims input and revokes on EOF" {
    if (comptime builtin.os.tag == .windows) return;
    const gpa = testing.allocator;

    var path_buf: [96]u8 = undefined;
    const sock_path = try std.fmt.bufPrintSentinel(&path_buf, "/tmp/nh-cua-proxy-{d}.sock", .{std.c.getpid()}, 0);
    _ = std.c.unlink(sock_path);
    defer _ = std.c.unlink(sock_path);

    const listen_fd = std.c.socket(std.c.AF.UNIX, std.c.SOCK.STREAM, 0);
    try testing.expect(listen_fd >= 0);
    defer _ = std.c.close(listen_fd);
    var addr: std.c.sockaddr.un = .{ .path = @splat(0) };
    @memcpy(addr.path[0..sock_path.len], sock_path);
    try testing.expectEqual(@as(c_int, 0), std.c.bind(listen_fd, @ptrCast(&addr), @sizeOf(@TypeOf(addr))));
    try testing.expectEqual(@as(c_int, 0), std.c.listen(listen_fd, 4));

    var srv_stop: [2]c_int = undefined;
    var cli_stop: [2]c_int = undefined;
    var in_fds: [2]c_int = undefined;
    var out_fds: [2]c_int = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&srv_stop));
    defer {
        _ = std.c.close(srv_stop[0]);
        _ = std.c.close(srv_stop[1]);
    }
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&cli_stop));
    defer {
        _ = std.c.close(cli_stop[0]);
        _ = std.c.close(cli_stop[1]);
    }
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&in_fds));
    defer {
        _ = std.c.close(in_fds[0]);
        if (in_fds[1] >= 0) _ = std.c.close(in_fds[1]);
    }
    try testing.expectEqual(@as(c_int, 0), std.c.pipe(&out_fds));
    defer {
        _ = std.c.close(out_fds[0]);
        _ = std.c.close(out_fds[1]);
    }

    const ServerCtx = struct {
        gpa: std.mem.Allocator,
        listen_fd: c_int,
        stop_fd: c_int,
        rec: Recorder = .{},
        hub: mcp.Hub = undefined,
        client_fd: c_int = -1,
        saw_turn_scope: bool = false,
        claimed_during_call: bool = false,
        eof_closed: bool = false,

        fn sendLine(ptr: *anyopaque, _: u64, line: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            if (self.client_fd >= 0) {
                _ = writeAllFd(self.client_fd, line);
                _ = writeAllFd(self.client_fd, "\n");
            }
        }

        fn run(self: *@This()) void {
            var pfds = [_]std.posix.pollfd{
                .{ .fd = self.listen_fd, .events = std.posix.POLL.IN, .revents = 0 },
                .{ .fd = self.stop_fd, .events = std.posix.POLL.IN, .revents = 0 },
            };
            if ((std.posix.poll(&pfds, -1) catch 0) <= 0 or pfds[1].revents != 0) return;
            const cfd = std.c.accept(self.listen_fd, null, null);
            if (cfd < 0) return;
            self.client_fd = cfd;
            defer {
                self.hub.closed(1);
                self.eof_closed = true;
                _ = std.c.close(cfd);
                self.client_fd = -1;
            }
            var acc: std.ArrayList(u8) = .empty;
            defer acc.deinit(self.gpa);
            var buf: [4096]u8 = undefined;
            while (true) {
                var cfds = [_]std.posix.pollfd{
                    .{ .fd = cfd, .events = std.posix.POLL.IN, .revents = 0 },
                    .{ .fd = self.stop_fd, .events = std.posix.POLL.IN, .revents = 0 },
                };
                if ((std.posix.poll(&cfds, -1) catch 0) <= 0 or cfds[1].revents != 0) return;
                const n = std.c.read(cfd, &buf, buf.len);
                if (n <= 0) return;
                acc.appendSlice(self.gpa, buf[0..@intCast(n)]) catch return;
                while (std.mem.indexOfScalar(u8, acc.items, '\n')) |nl| {
                    const line = std.mem.trimEnd(u8, acc.items[0..nl], "\r");
                    if (std.mem.eql(u8, line, turn_input.hello)) {
                        self.saw_turn_scope = true;
                        _ = writeAllFd(cfd, turn_input.ack);
                    } else {
                        self.hub.handleScoped(1, line, self.saw_turn_scope);
                        if (self.hub.turn_input_grants.connections.contains(1)) self.claimed_during_call = true;
                    }
                    const rest = acc.items.len - (nl + 1);
                    std.mem.copyForwards(u8, acc.items[0..rest], acc.items[nl + 1 ..]);
                    acc.shrinkRetainingCapacity(rest);
                }
            }
        }
    };

    var srv: ServerCtx = .{ .gpa = gpa, .listen_fd = listen_fd, .stop_fd = srv_stop[0] };
    srv.hub = .{
        .gpa = gpa,
        .sink = .{ .ptr = &srv, .send = ServerCtx.sendLine },
        .backend = .{ .ptr = &srv.rec, .call = Recorder.call },
        .clock = clock,
    };
    defer srv.hub.deinit();
    srv.hub.turn_input_grants.armed = true;

    const ClientCtx = struct {
        gpa: std.mem.Allocator,
        in_wr: c_int,
        out_rd: c_int,
        stop_fd: c_int,
        out: std.ArrayList(u8) = .empty,

        fn run(self: *@This()) void {
            const payload =
                "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\"}}\n" ++
                "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"click\",\"arguments\":{\"ref\":1}}}\n";
            _ = writeAllFd(self.in_wr, payload);
            var buf: [4096]u8 = undefined;
            while (std.mem.count(u8, self.out.items, "\n") < 2) {
                var pfds = [_]std.posix.pollfd{
                    .{ .fd = self.out_rd, .events = std.posix.POLL.IN, .revents = 0 },
                    .{ .fd = self.stop_fd, .events = std.posix.POLL.IN, .revents = 0 },
                };
                if ((std.posix.poll(&pfds, -1) catch 0) <= 0 or pfds[1].revents != 0) return;
                const n = std.c.read(self.out_rd, &buf, buf.len);
                if (n <= 0) return;
                self.out.appendSlice(self.gpa, buf[0..@intCast(n)]) catch return;
            }
            _ = std.c.close(self.in_wr);
            self.in_wr = -1;
        }
    };
    var cli: ClientCtx = .{ .gpa = gpa, .in_wr = in_fds[1], .out_rd = out_fds[0], .stop_fd = cli_stop[0] };
    defer cli.out.deinit(gpa);

    const srv_thread = try std.Thread.spawn(.{}, ServerCtx.run, .{&srv});
    errdefer {
        _ = writeAllFd(srv_stop[1], "x");
        srv_thread.join();
    }
    const cli_thread = try std.Thread.spawn(.{}, ClientCtx.run, .{&cli});
    errdefer {
        _ = writeAllFd(cli_stop[1], "x");
        cli_thread.join();
    }

    var session: proxy.Session = .{
        .gpa = gpa,
        .scoped = true,
        .socket_path = sock_path,
        .in_fd = in_fds[0],
        .out_fd = out_fds[1],
        .launch_retries = 0,
    };
    try session.pump();

    cli_thread.join();
    srv_thread.join();
    in_fds[1] = -1;

    try testing.expect(srv.saw_turn_scope);
    try testing.expect(srv.claimed_during_call);
    try testing.expect(srv.eof_closed);
    try testing.expectEqual(@as(usize, 1), srv.rec.calls);
    try testing.expect(std.mem.indexOf(u8, cli.out.items, "clicked") != null);
    try testing.expectEqual(@as(usize, 0), srv.hub.turn_input_grants.connections.count());
    try testing.expect(!srv.hub.turn_input_grants.armed);
}

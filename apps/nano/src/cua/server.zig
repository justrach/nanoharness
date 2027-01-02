//! The app's end of the CUA Unix socket: accepts agents' connections on the
//! main thread via `nanoui.fdwatch` (a dispatch source on macOS, the GTK loop
//! on Linux; nothing polls), splits what they send into lines for the hub, and
//! writes answers back. Kept separate from CLI-imported files so `cli_exe`
//! remains `nanoui`-free.
const std = @import("std");
const nanoui = @import("nanoui");
const framing = @import("framing.zig");
const mcp = @import("mcp.zig");
const turn_input = @import("turn_input.zig");

pub const supported = framing.posix_supported;
pub const Lines = framing.Lines;

const fdwatch = nanoui.fdwatch;

extern "c" fn socket(domain: c_int, kind: c_int, protocol: c_int) c_int;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn chmod(path: [*:0]const u8, mode: c_uint) c_int;

const af_unix = 1;
const sock_stream = 1;

const Conn = struct {
    server: *Server,
    id: u64,
    fd: c_int,
    watch: ?fdwatch.Watch = null,
    lines: Lines = .{},
    write_watch: ?fdwatch.Watch = null,
    output: std.ArrayList(u8) = .empty,
    sent: usize = 0,
    /// It uses the control switches, so it isn't counted as an agent client.
    control: bool = false,
    turn_scoped: bool = false,
    reading: bool = false,
    close_pending: bool = false,

    fn readable(ctx: ?*anyopaque) callconv(.c) void {
        if (comptime !supported) return;
        const c: *Conn = @ptrCast(@alignCast(ctx));
        var buf: [64 * 1024]u8 = undefined;
        const n = std.c.read(c.fd, &buf, buf.len);
        if (n < 0 and retryable()) return;
        if (n <= 0) return c.server.drop(c.id);
        c.reading = true;
        const ok = c.lines.feed(c.server.gpa, buf[0..@intCast(n)], c, line);
        c.reading = false;
        if (!ok or c.close_pending) c.server.drop(c.id);
    }

    fn line(c: *Conn, l: []const u8) void {
        if (c.close_pending) return;
        if (std.mem.eql(u8, l, turn_input.hello)) {
            c.turn_scoped = true;
            if (!c.write(turn_input.ack)) c.close_pending = true;
        } else {
            c.server.hub.handleScoped(c.id, l, c.turn_scoped);
        }
    }

    fn retryable() bool {
        const err = std.c._errno().*;
        return err == @backingInt(std.c.E.AGAIN) or err == @backingInt(std.c.E.INTR);
    }

    /// One bounded write per callback, so another connection and the Stop
    /// controls get a turn even if the reader drains continuously.
    fn tryWrite(c: *Conn, bytes: []const u8) ?usize {
        const n = std.c.send(c.fd, bytes.ptr, @min(bytes.len, 256 << 10), std.c.MSG.NOSIGNAL);
        if (n < 0 and retryable()) return 0;
        return if (n > 0) @intCast(n) else null;
    }

    /// The hub owns bytes only until send returns. Copy just the unsent
    /// suffix and preserve wire order, including the turn handshake.
    fn write(c: *Conn, bytes: []const u8) bool {
        if (comptime !supported) return false;
        if (bytes.len == 0) return true;
        const n = if (c.write_watch == null) c.tryWrite(bytes) orelse return false else 0;
        if (n == bytes.len) return true;
        const rest = bytes[n..];
        const pending = c.output.items.len - c.sent;
        if (rest.len > Lines.max - pending) return false;
        // Reclaim a consumed prefix only when the tail no longer fits.
        if (rest.len > c.output.capacity - c.output.items.len) {
            if (c.sent != 0) {
                std.mem.copyForwards(u8, c.output.items[0..pending], c.output.items[c.sent..]);
                c.output.items.len = pending;
                c.sent = 0;
            }
            // Leave room for the newline that follows a JSON response.
            const capacity = @min(Lines.max, @max(pending + rest.len + 1, c.output.capacity * 2));
            c.output.ensureTotalCapacityPrecise(c.server.gpa, capacity) catch return false;
        }
        c.output.appendSliceAssumeCapacity(rest);
        if (c.write_watch == null) c.write_watch = fdwatch.writable(c.fd, c, writable) catch return false;
        return true;
    }

    fn writable(ctx: ?*anyopaque) callconv(.c) void {
        if (comptime !supported) return;
        const c: *Conn = @ptrCast(@alignCast(ctx));
        c.sent += c.tryWrite(c.output.items[c.sent..]) orelse return c.server.drop(c.id);
        if (c.sent < c.output.items.len) return;
        c.write_watch.?.cancel();
        c.write_watch = null;
        c.output.deinit(c.server.gpa);
        c.output = .empty;
        c.sent = 0;
    }
};

pub const Server = struct {
    gpa: std.mem.Allocator,
    hub: *mcp.Hub,
    fd: c_int = -1,
    watch: ?fdwatch.Watch = null,
    conns: std.AutoArrayHashMapUnmanaged(u64, *Conn) = .empty,
    next_id: u64 = 1,
    path: ?[:0]const u8 = null,

    pub fn sink(s: *Server) mcp.Sink {
        return .{ .ptr = s, .send = send };
    }

    /// Listens at `path`; returns `error.AlreadyRunning` if another instance answers there.
    pub fn listen(s: *Server, path: [:0]const u8) !void {
        if (comptime !supported) return error.Unsupported;
        var addr: std.c.sockaddr.un = .{ .path = @splat(0) };
        if (path.len >= addr.path.len) return error.NameTooLong;
        @memcpy(addr.path[0..path.len], path);
        const probe = socket(af_unix, sock_stream, 0);
        if (probe >= 0) {
            defer _ = close(probe);
            if (std.c.connect(probe, @ptrCast(&addr), @sizeOf(@TypeOf(addr))) == 0) return error.AlreadyRunning;
        }
        _ = std.c.unlink(path);
        const fd = socket(af_unix, sock_stream, 0);
        if (fd < 0) return error.Socket;
        errdefer _ = close(fd);
        if (std.c.bind(fd, @ptrCast(&addr), @sizeOf(@TypeOf(addr))) != 0) return error.Bind;
        _ = chmod(path, 0o600);
        if (std.c.listen(fd, 8) != 0) return error.Listen;
        s.watch = try fdwatch.readable(fd, s, accepted);
        s.fd = fd;
        s.path = try s.gpa.dupeSentinel(u8, path, 0);
    }

    fn accepted(ctx: ?*anyopaque) callconv(.c) void {
        if (comptime !supported) return;
        const s: *Server = @ptrCast(@alignCast(ctx));
        const fd = std.c.accept(s.fd, null, null);
        if (fd < 0) return;
        _ = s.adopt(fd) catch {
            _ = close(fd);
        };
    }

    /// Serves an open stream (an accepted socket; a socket pair in tests).
    pub fn adopt(s: *Server, fd: c_int) !u64 {
        if (comptime !supported) return error.Unsupported;
        // On macOS a large stream send with MSG_DONTWAIT alone can still
        // wait for space after the first partial write.
        const flags = std.c.fcntl(fd, std.c.F.GETFL);
        const nonblock = @as(c_int, 1 << @bitOffsetOf(std.c.O, "NONBLOCK"));
        if (flags < 0 or std.c.fcntl(fd, std.c.F.SETFL, flags | nonblock) < 0) return error.Nonblocking;
        const c = try s.gpa.create(Conn);
        errdefer s.gpa.destroy(c);
        c.* = .{ .server = s, .id = s.next_id, .fd = fd };
        try s.conns.put(s.gpa, c.id, c);
        errdefer _ = s.conns.swapRemove(c.id);
        c.watch = try fdwatch.readable(fd, c, Conn.readable);
        s.next_id += 1;
        s.changed();
        return c.id;
    }

    /// Agents connected (excluding control clients).
    pub fn clients(s: *const Server) usize {
        var n: usize = 0;
        for (s.conns.values()) |c| n += @intFromBool(!c.control);
        return n;
    }

    pub fn markControl(s: *Server, id: u64) void {
        if (s.conns.get(id)) |c| c.control = true;
    }

    fn changed(s: *Server) void {
        if (s.hub.changed) |c| c.func(c.ptr);
    }

    fn send(ptr: *anyopaque, id: u64, line: []const u8) void {
        const s: *Server = @ptrCast(@alignCast(ptr));
        const c = s.conns.get(id) orelse return;
        if (!c.write(line) or !c.write("\n")) {
            // Sending a synchronous response can happen inside Lines.feed.
            // Keep its connection and line buffer alive until feed unwinds.
            if (c.reading) c.close_pending = true else s.drop(id);
        }
    }

    fn drop(s: *Server, id: u64) void {
        const kv = s.conns.fetchSwapRemove(id) orelse return;
        const c = kv.value;
        s.hub.closed(id);
        if (c.watch) |w| w.cancel();
        if (c.write_watch) |w| w.cancel();
        if (comptime supported) _ = close(c.fd);
        c.output.deinit(s.gpa);
        c.lines.deinit(s.gpa);
        s.gpa.destroy(c);
        s.changed();
    }

    pub fn deinit(s: *Server) void {
        while (s.conns.count() > 0) s.drop(s.conns.keys()[0]);
        s.conns.deinit(s.gpa);
        if (s.watch) |w| w.cancel();
        if (comptime supported) {
            if (s.fd >= 0) _ = close(s.fd);
            if (s.path) |p| _ = std.c.unlink(p);
        }
        if (s.path) |p| s.gpa.free(p);
        s.path = null;
        s.fd = -1;
    }
};

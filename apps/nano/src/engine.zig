//! The connection to a Harness engine: the daemon (or `harness headless`)
//! on `ws://127.0.0.1:{HARNESS_IPC_PORT|27664}`.
//!
//! A thread of its own dials and reads; each message reaches the UI thread
//! through `nanoui.App.onMain` and goes to `rpc.Mux` there. Calls are written
//! from the UI thread. When the socket drops, every call ends with an error
//! and the thread dials again after a pause.
const std = @import("std");
const nanoui = @import("nanoui");
const ws = @import("ws.zig");
const rpc = @import("rpc.zig");
const Allocator = std.mem.Allocator;

pub const default_port: u16 = 27664;
pub const cold_retry_ms: u32 = 50;
pub const cold_retry_attempts: usize = 40;
pub const fast_retry_ms: u32 = 200;
pub const steady_retry_ms: u32 = 2000;

const RetryHint = enum(u8) { none, spawned, replacing };

/// Give a cold or intentionally restarted engine a bounded burst of retries.
/// A successful connection ends the burst; ordinary disconnects back off.
const Retry = struct {
    fast_attempts_left: usize = cold_retry_attempts,

    fn connected(r: *Retry) void {
        r.fast_attempts_left = 0;
    }

    fn delayMs(r: *Retry, hint: RetryHint) u32 {
        switch (hint) {
            .none => {},
            .spawned => r.fast_attempts_left = cold_retry_attempts,
            .replacing => {
                r.fast_attempts_left = cold_retry_attempts;
                return fast_retry_ms; // Give the retiring engine time to exit first.
            },
        }
        if (r.fast_attempts_left == 0) return steady_retry_ms;
        r.fast_attempts_left -= 1;
        return cold_retry_ms;
    }
};

pub const State = enum { connecting, connected, disconnected };

pub const Events = struct {
    ctx: ?*anyopaque = null,
    /// On the UI thread: connected (watches start here) or lost.
    state: ?*const fn (ctx: ?*anyopaque, State) void = null,
};

pub const Engine = struct {
    gpa: Allocator,
    io: std.Io,
    port: u16,
    data_dir: ?[]u8 = null,
    explicit_token: ?[]u8 = null,
    events: Events = .{},
    mux: rpc.Mux,
    state: State = .connecting,
    /// The client calls are written to, from the `connected` delivery on.
    client: ?*ws.Client = null,
    /// The client the reader thread holds, for `deinit` to wake it.
    live: std.atomic.Value(?*ws.Client) = .init(null),
    thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    retry_hint: std.atomic.Value(RetryHint) = .init(.none),
    wake_epoch: std.atomic.Value(u32) = .init(0),
    /// A headless scene's made-up replies, by method (snap.zig; the GPUI
    /// renderer's `replies`): calls are answered from them, a frame later.
    scene: ?std.json.Parsed(std.json.Value) = null,
    /// Those answers, waiting for `pump`.
    queued: std.ArrayList([]u8) = .empty,
    /// While set, a scene's answers wait in `held` instead, for a test to
    /// deliver late or out of order (`queued` is pumped within a frame).
    hold: bool = false,
    held: std.ArrayList([]u8) = .empty,
    /// The calls a scene answered, as sent, and how many of each method's
    /// `$seq` replies are used.
    sent: std.ArrayList([]u8) = .empty,
    seq_used: std.StringHashMapUnmanaged(usize) = .empty,

    pub fn init(gpa: Allocator, io: std.Io, port: u16) Engine {
        return .{ .gpa = gpa, .io = io, .port = port, .mux = .{ .gpa = gpa } };
    }

    /// The port in `HARNESS_IPC_PORT`, else the default.
    pub fn portFrom(env: *const std.process.Environ.Map) u16 {
        const v = env.get("HARNESS_IPC_PORT") orelse return default_port;
        return std.fmt.parseInt(u16, v, 10) catch default_port;
    }

    pub fn setAuth(e: *Engine, data_dir: ?[]const u8, explicit_token: ?[]const u8) !void {
        const next_dir = if (data_dir) |d| try e.gpa.dupe(u8, d) else null;
        errdefer if (next_dir) |d| e.gpa.free(d);
        const next_tok = if (explicit_token) |t| try e.gpa.dupe(u8, t) else null;
        if (e.data_dir) |d| e.gpa.free(d);
        if (e.explicit_token) |t| e.gpa.free(t);
        e.data_dir = next_dir;
        e.explicit_token = next_tok;
    }

    /// Starts dialing; `e` must stay where it is from now on.
    pub fn start(e: *Engine) !void {
        e.thread = try std.Thread.spawn(.{}, run, .{e});
    }

    pub fn deinit(e: *Engine) void {
        e.stopping.store(true, .release);
        if (e.live.load(.acquire)) |c| c.shutdown();
        if (e.thread) |t| t.join();
        if (e.live.load(.acquire)) |c| c.deinit(e.gpa);
        if (e.scene) |*sc| sc.deinit();
        if (e.data_dir) |d| e.gpa.free(d);
        if (e.explicit_token) |t| e.gpa.free(t);
        for (e.queued.items) |q| e.gpa.free(q);
        e.queued.deinit(e.gpa);
        for (e.held.items) |q| e.gpa.free(q);
        e.held.deinit(e.gpa);
        for (e.sent.items) |q| e.gpa.free(q);
        e.sent.deinit(e.gpa);
        e.seq_used.deinit(e.gpa);
        e.mux.deinit();
    }

    /// Calls `method`; `handler` hears the reply (or each stream item). The
    /// id cancels a stream. Without a connection it fails at once.
    /// Connected to an engine, or answering from a scene.
    pub fn up(e: *const Engine) bool {
        return e.state == .connected and (e.client != null or e.scene != null);
    }

    pub fn call(e: *Engine, method: []const u8, params: anytype, handler: rpc.Handler) ?u64 {
        if (e.scene != null) return e.sceneCall(method, params, handler);
        const c = if (e.state == .connected) e.client else null;
        if (c == null) {
            handler.func(handler.ctx, 0, .{ .err = "not connected" });
            return null;
        }
        const req = e.mux.call(method, params, handler) catch return null;
        defer e.gpa.free(req.frame);
        c.?.sendText(req.frame) catch {
            _ = e.mux.pending.remove(req.id);
            handler.func(handler.ctx, req.id, .{ .err = "send failed" });
            return null;
        };
        return req.id;
    }

    /// A call a scene answers: its reply (under `$items`, each item and the
    /// end; `$err`, that error; `$seq`, the next of several, the last kept)
    /// queued as the engine would send it; else "isn't in this scene".
    fn sceneCall(e: *Engine, method: []const u8, params: anytype, handler: rpc.Handler) ?u64 {
        const req = e.mux.call(method, params, handler) catch return null;
        e.sent.append(e.gpa, req.frame) catch e.gpa.free(req.frame);
        const replies = e.scene.?.value;
        const entry = if (replies == .object) replies.object.getEntry(method) else null;
        var reply = if (entry) |en| en.value_ptr.* else null;
        if (reply) |r| if (r == .object) if (r.object.get("$seq")) |list| if (list == .array and list.array.items.len > 0) {
            // Keyed by the scene's own name for it, which outlives the call.
            const used = e.seq_used.getOrPut(e.gpa, entry.?.key_ptr.*) catch null;
            const n = if (used) |u| (if (u.found_existing) u.value_ptr.* else 0) else 0;
            if (used) |u| u.value_ptr.* = n + 1;
            reply = list.array.items[@min(n, list.array.items.len - 1)];
        };
        const Frame = struct { id: u64, ok: ?std.json.Value = null, item: ?std.json.Value = null, err: ?[]const u8 = null, done: ?bool = null };
        var frames: std.ArrayList(Frame) = .empty;
        defer frames.deinit(e.gpa);
        if (reply) |r| {
            const items = if (r == .object) r.object.get("$items") else null;
            const failure = if (r == .object) r.object.get("$err") else null;
            if (failure) |why| {
                frames.append(e.gpa, .{ .id = req.id, .err = if (why == .string) why.string else "error" }) catch {};
            } else if (items) |list| {
                if (list == .array) for (list.array.items) |it| frames.append(e.gpa, .{ .id = req.id, .item = it }) catch {};
                frames.append(e.gpa, .{ .id = req.id, .done = true }) catch {};
            } else frames.append(e.gpa, .{ .id = req.id, .ok = r }) catch {};
        } else frames.append(e.gpa, .{ .id = req.id, .err = "isn't in this scene" }) catch {};
        for (frames.items) |f| {
            const text = std.json.Stringify.valueAlloc(e.gpa, f, .{ .emit_null_optional_fields = false }) catch continue;
            (if (e.hold) &e.held else &e.queued).append(e.gpa, text) catch e.gpa.free(text);
        }
        return req.id;
    }

    /// Delivers a scene's queued answers; true when there were any.
    pub fn pump(e: *Engine) bool {
        if (e.queued.items.len == 0) return false;
        const batch = e.queued.toOwnedSlice(e.gpa) catch return false;
        defer e.gpa.free(batch);
        for (batch) |q| {
            defer e.gpa.free(q);
            e.mux.dispatch(q) catch {};
        }
        return true;
    }

    /// A new child can be ready at any moment. Interrupt the backoff and
    /// resume cold retries while it starts.
    pub fn wakeAfterSpawn(e: *Engine) void {
        e.retry_hint.store(.spawned, .release);
        _ = e.wake_epoch.fetchAdd(1, .acq_rel);
    }

    /// The current peer agreed to stop for an update. Give it time to exit
    /// before probing for its replacement.
    pub fn expectReplacement(e: *Engine) void {
        e.retry_hint.store(.replacing, .release);
    }

    pub fn cancel(e: *Engine, id: u64) void {
        const frame = e.mux.cancel(id) catch return;
        defer e.gpa.free(frame);
        if (e.state == .connected) if (e.client) |c| c.sendText(frame) catch {};
    }

    fn run(e: *Engine) void {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(e.gpa);
        var retry: Retry = .{};
        while (!e.stopping.load(.acquire)) {
            const epoch = e.wake_epoch.load(.acquire);
            const tok = ws.resolveIpcToken(e.gpa, e.io, e.explicit_token, e.data_dir, e.port, false);
            defer if (tok) |t| e.gpa.free(t);
            const c = ws.Client.connectWithBearer(e.gpa, e.io, e.port, "/", tok) catch {
                const delay_ms = retry.delayMs(e.retry_hint.swap(.none, .acq_rel));
                e.post(.{ .state = .disconnected });
                e.pauseMs(delay_ms, epoch);
                continue;
            };
            retry.connected();
            _ = e.retry_hint.cmpxchgStrong(.spawned, .none, .acq_rel, .acquire);
            e.live.store(c, .release);
            e.post(.{ .state = .connected, .client = c });
            while (true) {
                _ = c.readMessage(e.gpa, &buf) catch break;
                const bytes = e.gpa.dupe(u8, buf.items) catch continue;
                e.post(.{ .message = bytes });
            }
            if (e.stopping.load(.acquire)) return;
            e.live.store(null, .release);
            e.post(.{ .state = .disconnected, .client = c });
            e.pauseMs(retry.delayMs(e.retry_hint.swap(.none, .acq_rel)), epoch);
        }
    }

    fn pauseMs(e: *Engine, total_ms: u32, epoch: u32) void {
        var remaining: u32 = total_ms;
        while (remaining > 0 and !e.stopping.load(.acquire)) {
            if (e.wake_epoch.load(.acquire) != epoch) break;
            const step = @min(remaining, cold_retry_ms);
            std.Io.sleep(e.io, .fromMilliseconds(step), .awake) catch return;
            remaining -= step;
        }
    }

    const Delivery = struct {
        e: *Engine = undefined,
        message: ?[]u8 = null,
        state: ?State = null,
        /// The client the state is about: taken on connect, freed on loss.
        client: ?*ws.Client = null,

        fn run(ctx: ?*anyopaque) callconv(.c) void {
            const d: *Delivery = @ptrCast(@alignCast(ctx.?));
            const e = d.e;
            defer e.gpa.destroy(d);
            if (d.message) |m| {
                defer e.gpa.free(m);
                e.mux.dispatch(m) catch |err| std.log.warn("harness-nano: bad frame: {t}", .{err});
                return;
            }
            const s = d.state orelse return;
            switch (s) {
                .connected => e.client = d.client,
                .disconnected => if (d.client) |c| {
                    if (e.client == c) e.client = null;
                    e.mux.failAll("disconnected");
                    c.deinit(e.gpa);
                },
                .connecting => {},
            }
            if (e.state == s) return;
            e.state = s;
            if (e.events.state) |f| f(e.events.ctx, s);
        }
    };

    var post_to_main: *const fn (?*anyopaque, *const fn (?*anyopaque) callconv(.c) void) bool = nanoui.App.onMain;

    fn post(e: *Engine, d: Delivery) void {
        const p = e.gpa.create(Delivery) catch {
            if (d.message) |m| e.gpa.free(m);
            return;
        };
        p.* = d;
        p.e = e;
        // Windows timers belong to the calling thread. The socket reader
        // has no message loop: post to the UI queue instead.
        if (!post_to_main(p, Delivery.run)) {
            if (p.message) |m| e.gpa.free(m);
            e.gpa.destroy(p);
        }
    }
};

test "worker engine deliveries use the UI dispatcher and release rejected frames" {
    const Fixture = struct {
        var ctx: ?*anyopaque = null;
        var callback: ?*const fn (?*anyopaque) callconv(.c) void = null;
        fn queue(context: ?*anyopaque, func: *const fn (?*anyopaque) callconv(.c) void) bool {
            @This().ctx = context;
            @This().callback = func;
            return true;
        }
        fn reject(_: ?*anyopaque, _: *const fn (?*anyopaque) callconv(.c) void) bool {
            return false;
        }
        fn worker(e: *Engine) void {
            e.post(.{ .state = .disconnected });
        }
    };
    var e = Engine.init(std.testing.allocator, std.testing.io, 1);
    defer e.deinit();
    const original = Engine.post_to_main;
    defer Engine.post_to_main = original;
    Engine.post_to_main = Fixture.queue;
    const thread = try std.Thread.spawn(.{}, Fixture.worker, .{&e});
    thread.join();
    try std.testing.expect(Fixture.callback != null);
    try std.testing.expectEqual(State.connecting, e.state);
    Fixture.callback.?(Fixture.ctx);
    try std.testing.expectEqual(State.disconnected, e.state);
    Engine.post_to_main = Fixture.reject;
    e.post(.{ .message = try std.testing.allocator.dupe(u8, "discarded") });
}

test "engine cold startup connects promptly after the listener is ready" {
    const testing = std.testing;
    const net = std.Io.net;

    const addr0 = try net.IpAddress.parseIp4("127.0.0.1", 0);
    var probe = try addr0.listen(testing.io, .{ .reuse_address = true });
    const port = probe.socket.address.getPort();
    probe.deinit(testing.io);

    const Tracker = struct {
        disconnected: std.Io.Event = .unset,
        connected: std.Io.Event = .unset,

        fn syncDispatch(ctx: ?*anyopaque, func: *const fn (?*anyopaque) callconv(.c) void) bool {
            func(ctx);
            return true;
        }

        fn onState(ctx: ?*anyopaque, s: State) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            switch (s) {
                .disconnected => self.disconnected.set(testing.io),
                .connected => self.connected.set(testing.io),
                .connecting => {},
            }
        }
    };

    const WsServer = struct {
        server: net.Server,
        release: std.Io.Event = .unset,
        thread: ?std.Thread = null,

        fn acceptOne(self: *@This()) void {
            var stream = self.server.accept(testing.io) catch return;
            defer stream.close(testing.io);
            var rbuf: [4096]u8 = undefined;
            var rd = net.Stream.Reader.init(stream, testing.io, &rbuf);
            while (true) {
                const line = rd.interface.takeDelimiterInclusive('\n') catch return;
                if (std.mem.trim(u8, line, "\r\n").len == 0) break;
            }
            var wbuf: [256]u8 = undefined;
            var wr = net.Stream.Writer.init(stream, testing.io, &wbuf);
            wr.interface.writeAll(
                "HTTP/1.1 101 Switching Protocols\r\n" ++
                    "Upgrade: websocket\r\n" ++
                    "Connection: Upgrade\r\n" ++
                    "Sec-WebSocket-Accept: synthetic\r\n\r\n",
            ) catch return;
            wr.interface.flush() catch return;
            self.release.waitTimeout(testing.io, .{ .duration = .{ .raw = .fromSeconds(10), .clock = .awake } }) catch {};
        }

        fn stop(self: *@This()) void {
            self.release.set(testing.io);
            if (self.thread) |t| t.join();
            self.server.deinit(testing.io);
        }
    };

    var srv_holder: ?WsServer = null;
    defer if (srv_holder) |*s| s.stop();

    var tracker: Tracker = .{};
    const original = Engine.post_to_main;
    Engine.post_to_main = Tracker.syncDispatch;
    defer Engine.post_to_main = original;

    var e = Engine.init(testing.allocator, testing.io, port);
    e.events = .{ .ctx = &tracker, .state = Tracker.onState };
    defer e.deinit();
    try e.start();

    try tracker.disconnected.waitTimeout(testing.io, .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } });

    const listen_addr = try net.IpAddress.parseIp4("127.0.0.1", port);
    srv_holder = .{ .server = try listen_addr.listen(testing.io, .{ .reuse_address = true }) };
    srv_holder.?.thread = try std.Thread.spawn(.{}, WsServer.acceptOne, .{&srv_holder.?});
    const listener_ready = std.Io.Clock.awake.now(testing.io);

    try tracker.connected.waitTimeout(testing.io, .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } });
    const elapsed_ms = listener_ready.durationTo(std.Io.Clock.awake.now(testing.io)).toMilliseconds();
    try testing.expect(elapsed_ms < 1_000);
}

test "engine delivers signed-in AuthStatus promptly after a rejected restart reconnect" {
    const testing = std.testing;
    const Io = std.Io;
    const net = Io.net;
    const gpa = testing.allocator;
    const io = testing.io;
    const watchdog_ms = 6_000;

    const Fixture = struct {
        const Self = @This();
        const Task = struct {
            ctx: ?*anyopaque,
            run: *const fn (?*anyopaque) callconv(.c) void,
        };
        var active: *Self = undefined;

        engine: *Engine,
        server: net.Server,
        token_path: []const u8,
        restarted: Io.Event = .unset,
        release: Io.Event = .unset,
        b_ready_ms: std.atomic.Value(i64) = .init(-1),
        peer_failed: std.atomic.Value(bool) = .init(false),
        peer_error: anyerror = error.UnexpectedPeerExit,
        lock: Io.Mutex = .init,
        queue: std.ArrayList(Task) = .empty,
        connections: usize = 0,
        auth_id: ?u64 = null,
        signed_in_ms: ?i64 = null,

        fn post(ctx: ?*anyopaque, run: *const fn (?*anyopaque) callconv(.c) void) bool {
            const self = active;
            self.lock.lockUncancelable(io);
            defer self.lock.unlock(io);
            self.queue.append(gpa, .{ .ctx = ctx, .run = run }) catch @panic("could not queue engine test delivery");
            return true;
        }

        fn drain(self: *Self) void {
            while (true) {
                self.lock.lockUncancelable(io);
                const task = if (self.queue.items.len != 0) self.queue.orderedRemove(0) else null;
                self.lock.unlock(io);
                if (task) |t| t.run(t.ctx) else break;
            }
        }

        fn onState(ctx: ?*anyopaque, state: State) void {
            const self: *Self = @ptrCast(@alignCast(ctx.?));
            if (state != .connected) return;
            self.connections += 1;
            if (self.connections == 2) {
                // The replacement won't answer other startup calls.
                _ = self.engine.call("EngineReady", rpc.empty, rpc.Handler.of(Self, self, ignoreReply));
                self.auth_id = self.engine.call("AuthStatus", rpc.empty, rpc.Handler.of(Self, self, onAuth));
            }
        }

        fn ignoreReply(_: *Self, _: u64, _: rpc.Reply) void {}

        fn onAuth(self: *Self, id: u64, reply: rpc.Reply) void {
            if (self.auth_id != id or self.signed_in_ms != null or reply != .item or reply.item != .object) return;
            const state = reply.item.object.get("state") orelse return;
            const user = reply.item.object.get("user") orelse return;
            if (state != .string or !std.mem.eql(u8, state.string, "signedIn") or user != .object) return;
            const user_id = user.object.get("id") orelse return;
            if (user_id != .string or !std.mem.eql(u8, user_id.string, "synthetic")) return;
            self.signed_in_ms = Io.Clock.awake.now(io).toMilliseconds();
        }

        fn requireBearer(r: *Io.Reader, expected: []const u8) !void {
            var found = false;
            while (true) {
                const line = try r.takeDelimiterInclusive('\n');
                if (std.mem.eql(u8, line, "\r\n")) break;
                const prefix = "Authorization: Bearer ";
                if (std.mem.startsWith(u8, line, prefix)) {
                    const bearer = std.mem.trimEnd(u8, line[prefix.len..], "\r\n");
                    if (found or !std.mem.eql(u8, bearer, expected)) return error.UnexpectedBearer;
                    found = true;
                }
            }
            if (!found) return error.MissingBearer;
        }

        fn upgrade(w: *Io.Writer) !void {
            try w.writeAll("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: synthetic\r\n\r\n");
            try w.flush();
        }

        fn ignorePing(_: void, _: []const u8) void {}

        fn answerAuth(r: *Io.Reader, w: *Io.Writer) !void {
            var message: std.ArrayList(u8) = .empty;
            defer message.deinit(gpa);
            while (true) {
                if (try ws.readMessageFrom(gpa, r, &message, {}, ignorePing) != .text) continue;
                const request = try std.json.parseFromSlice(std.json.Value, gpa, message.items, .{});
                defer request.deinit();
                if (request.value != .object) return error.InvalidRequest;
                const method = request.value.object.get("method") orelse continue;
                if (method != .string or !std.mem.eql(u8, method.string, "AuthStatus")) continue;
                const id = request.value.object.get("id") orelse return error.InvalidRequest;
                if (id != .integer) return error.InvalidRequest;
                var buf: [128]u8 = undefined;
                const reply = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"item\":{{\"state\":\"signedIn\",\"user\":{{\"id\":\"synthetic\"}}}}}}", .{id.integer});
                try w.writeAll(&.{ 0x81, @intCast(reply.len) });
                try w.writeAll(reply);
                try w.flush();
                return;
            }
        }

        fn serve(self: *Self) anyerror!void {
            for (0..3) |attempt| {
                const stream = try self.server.accept(io);
                defer stream.close(io);
                var rbuf: [4096]u8 = undefined;
                var wbuf: [256]u8 = undefined;
                var rd = net.Stream.Reader.init(stream, io, &rbuf);
                var wr = net.Stream.Writer.init(stream, io, &wbuf);
                try requireBearer(&rd.interface, if (attempt == 2) "fixture-b" else "fixture-a");
                switch (attempt) {
                    0 => {
                        try upgrade(&wr.interface);
                        try self.restarted.wait(io);
                    },
                    1 => {
                        try Io.Dir.cwd().writeFile(io, .{ .sub_path = self.token_path, .data = "fixture-b\n" });
                        try wr.interface.writeAll("HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n");
                        self.b_ready_ms.store(Io.Clock.awake.now(io).toMilliseconds(), .release);
                        try wr.interface.flush();
                    },
                    2 => {
                        try upgrade(&wr.interface);
                        try answerAuth(&rd.interface, &wr.interface);
                        try self.release.wait(io);
                    },
                    else => unreachable,
                }
            }
        }

        fn runPeer(self: *Self) void {
            self.runPeerWithDeadline() catch |err| {
                self.peer_error = err;
                self.peer_failed.store(true, .release);
            };
        }

        fn runPeerWithDeadline(self: *Self) !void {
            const deadline = @import("io_deadline.zig");
            switch (try deadline.run(io, watchdog_ms, null, serve, .{self})) {
                .finished => |result| try result,
                .timed_out => return error.RestartPeerTimedOut,
                .canceled => return error.Canceled,
            }
        }

        fn checkWatchdog(self: *Self, deadline_ms: i64) !void {
            if (self.peer_failed.load(.acquire)) return self.peer_error;
            if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return error.AuthDeliveryTimedOut;
            try Io.sleep(io, .fromMilliseconds(1), .awake);
        }
    };

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const addr = try net.IpAddress.parseIp4("127.0.0.1", 0);
    var server = try addr.listen(io, .{});
    var server_open = true;
    defer if (server_open) server.deinit(io);
    const port = server.socket.address.getPort();
    const dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer gpa.free(dir);
    const token_path = try std.fmt.allocPrint(gpa, "{s}/ipc-token-{d}", .{ dir, port });
    defer gpa.free(token_path);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = token_path, .data = "fixture-a\n" });

    var e = Engine.init(gpa, io, port);
    var fixture: Fixture = .{ .engine = &e, .server = server, .token_path = token_path };
    Fixture.active = &fixture;
    const original = Engine.post_to_main;
    Engine.post_to_main = Fixture.post;
    defer {
        e.deinit();
        Engine.post_to_main = original;
        Fixture.active = undefined;
        fixture.queue.deinit(gpa);
    }
    e.events = .{ .ctx = &fixture, .state = Fixture.onState };
    try e.setAuth(dir, null);
    var peer = try Io.concurrent(io, Fixture.runPeer, .{&fixture});
    defer {
        e.events = .{};
        e.stopping.store(true, .release);
        // Close accepted sockets and then the listener to wake even a dial
        // that has not yet published a live client.
        peer.cancel(io);
        server.deinit(io);
        server_open = false;
        if (e.thread) |thread| thread.join();
        e.thread = null;
        // Loss deliveries own retired clients; deinit owns the live one.
        fixture.drain();
    }
    try e.start();

    const deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + watchdog_ms;
    while (fixture.connections == 0) {
        fixture.drain();
        if (fixture.connections == 0) try fixture.checkWatchdog(deadline_ms);
    }
    // Like an acknowledged update stop: arm the retry window, then let the
    // retiring peer close its socket. The client no longer forces it closed.
    e.expectReplacement();
    fixture.restarted.set(io);
    while (fixture.signed_in_ms == null) {
        fixture.drain();
        if (fixture.signed_in_ms == null) try fixture.checkWatchdog(deadline_ms);
    }

    const b_ready_ms = fixture.b_ready_ms.load(.acquire);
    try testing.expect(b_ready_ms >= 0);
    const elapsed_ms = fixture.signed_in_ms.? - b_ready_ms;
    if (elapsed_ms >= 1_000) std.debug.print("\nSigned-in AuthStatus took {d} ms after bearer B was ready\n", .{elapsed_ms});
    try testing.expect(elapsed_ms >= 0 and elapsed_ms < 1_000);
}

test "engine startup retry after a fresh spawn stays at the cold cadence" {
    var engine = Engine.init(std.testing.allocator, std.testing.io, default_port);
    var retry: Retry = .{};
    retry.connected();
    engine.wakeAfterSpawn();
    const delay_ms = retry.delayMs(engine.retry_hint.swap(.none, .acq_rel));
    try std.testing.expect(delay_ms * 4 <= fast_retry_ms);
    try std.testing.expectEqual(cold_retry_ms, delay_ms);
    try std.testing.expectEqual(cold_retry_ms, retry.delayMs(.none));
}

test "engine retry bursts end on connection or exhaustion" {
    const expectEqual = std.testing.expectEqual;
    var retry: Retry = .{};
    for (0..cold_retry_attempts) |_| try expectEqual(cold_retry_ms, retry.delayMs(.none));
    try expectEqual(steady_retry_ms, retry.delayMs(.none));

    retry = .{};
    retry.connected();
    try expectEqual(steady_retry_ms, retry.delayMs(.none)); // Ordinary disconnect.
    try expectEqual(fast_retry_ms, retry.delayMs(.replacing));
    for (0..cold_retry_attempts) |_| try expectEqual(cold_retry_ms, retry.delayMs(.none));
    try expectEqual(steady_retry_ms, retry.delayMs(.none));

    try expectEqual(fast_retry_ms, retry.delayMs(.replacing));
    try expectEqual(cold_retry_ms, retry.delayMs(.none));
    retry.connected();
    try expectEqual(steady_retry_ms, retry.delayMs(.none));
}

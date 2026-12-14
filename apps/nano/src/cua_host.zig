//! In-process CUA host state owned by `App` (`harness-nano` / `Harness.app`).
//! Works both in live `harness-nano` (real macOS backend on background GCD
//! queue `nanocua.tools`, Unix socket server on `nanoui.fdwatch`, global
//! `⌃⌥⌘.` stop hotkey, hardware-click monitor) and in deterministic `ui.Tester`
//! / unit tests (injected clock, synthetic permissions/backend, real-pointer hook).
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const mcp = @import("cua/mcp.zig");
const control = @import("cua/control.zig");
const tools = @import("cua/tools.zig");
const server_mod = @import("cua/server.zig");
const sockpath = @import("cua/sockpath.zig");

const mac = builtin.os.tag == .macos;
const backend_mod = if (mac) @import("cua/mac/backend.zig") else @import("cua/backend_none.zig");
const HotKey = if (mac) @import("cua/mac/hotkey.zig").HotKey else void;
const mac_pointer = if (mac) @import("cua/mac/pointer.zig") else struct {};

pub const Perms = struct {
    accessibility: bool = false,
    screen: bool = false,
};

pub const Ask = enum { accessibility, screen };

fn noopSend(_: *anyopaque, _: u64, _: []const u8) void {}
fn noopCall(_: *anyopaque, _: tools.Tool, _: tools.Args, reply: *mcp.Reply) void {
    reply.fail("CUA backend unimplemented");
}

var noop_sentinel: u8 = 0;

const LiveState = struct {
    plat: if (mac) backend_mod.Mac else backend_mod.None,
    server: server_mod.Server,
    hotkey: ?HotKey = null,
    stop_flag: ?*std.atomic.Value(bool) = null,
    whole_flag: ?*std.atomic.Value(bool) = null,
    raise: ?*const fn (window: *nanoui.Window, on: bool) void = null,
    hidden: bool = false,
    listen_error: ?[]const u8 = null,
    display_name: [128]u8 = undefined,
    socket_buf: [512]u8 = undefined,
    socket_path: []const u8 = "",
    redraw_cb: mcp.Callback,
    window_ctx: *anyopaque,
    get_window: *const fn (*anyopaque) ?*nanoui.Window,
};

pub const Host = struct {
    gpa: std.mem.Allocator,
    hub: mcp.Hub,
    gate: control.Gate = .{},
    connection: @import("cua_connection.zig").State = .{},
    perms: Perms = .{},
    permission_app: []const u8 = "Harness",
    accessibility_pane: []const u8 = "Accessibility",
    read_perms: ?*const fn () Perms = null,
    ask_perm: ?*const fn (which: Ask) void = null,
    reveal_app: ?*const fn () void = null,
    /// Returns whether the current click came from real hardware.
    /// Null in tests defaults to real hardware; set in live mode and refusal tests.
    real_pointer: ?*const fn () bool = null,
    clock: ?*const fn () f64 = null,
    asked_accessibility: bool = false,
    asked_screen: bool = false,
    ignored_until: f64 = 0,
    last_perm_poll: f64 = -10,
    perm_poll_count: u32 = 0,
    connected_agents: usize = 0,
    stop_key_registered: bool = false,
    grant_after: f64 = 0,
    live: ?*LiveState = null,

    pub fn init(gpa: std.mem.Allocator) Host {
        const p: *anyopaque = @ptrCast(&noop_sentinel);
        return .{
            .gpa = gpa,
            .hub = .{
                .gpa = gpa,
                .sink = .{ .ptr = p, .send = noopSend },
                .backend = .{ .ptr = p, .call = noopCall },
                .clock = nanoui.ui.clock.now,
            },
        };
    }

    pub fn deinit(h: *Host) void {
        if (h.live) |l| {
            if (comptime mac) {
                if (l.hotkey) |*hk| hk.deinit();
            }
            l.server.deinit();
            if (comptime mac) {
                l.plat.deinit();
            }
            h.gpa.destroy(l);
            h.live = null;
        }
        h.hub.deinit();
    }

    /// Starts the in-process CUA server, platform backend, global stop hotkey,
    /// and hardware-pointer monitor for a live GUI session.
    pub fn startLive(
        h: *Host,
        env: *const std.process.Environ.Map,
        hidden: bool,
        redraw_cb: mcp.Callback,
        window_ctx: *anyopaque,
        get_window: *const fn (*anyopaque) ?*nanoui.Window,
    ) void {
        if (h.live != null) return;
        const l = h.gpa.create(LiveState) catch return;
        l.* = .{
            .plat = if (comptime mac) backend_mod.Mac.init(h.gpa) else .{},
            .server = .{ .gpa = h.gpa, .hub = &h.hub },
            .hidden = hidden,
            .redraw_cb = redraw_cb,
            .window_ctx = window_ctx,
            .get_window = get_window,
        };
        h.live = l;
        h.hub.backend = l.plat.backend();
        h.hub.sink = l.server.sink();
        h.hub.changed = redraw_cb;
        h.hub.control = .{ .ptr = h, .func = onControlHook };

        if (comptime mac) {
            l.stop_flag = &l.plat.stopped;
            l.whole_flag = &l.plat.whole_screen;
            h.hub.actor_flag = &l.plat.actor;
            h.permission_app = backend_mod.permissionAppName(&l.display_name);
            h.accessibility_pane = backend_mod.accessibilityPane();
            h.read_perms = readMacPerms;
            h.ask_perm = askMacPerm;
            h.reveal_app = backend_mod.revealApp;
            h.real_pointer = mac_pointer.real;
            l.raise = backend_mod.raise;
            mac_pointer.watch();
            l.hotkey = .{ .ctx = h, .func = stopHotkeyPressed };
            if (l.hotkey.?.register()) {
                h.stop_key_registered = true;
            } else {
                l.hotkey = null;
                h.stop_key_registered = false;
            }
        }

        if (sockpath.path(&l.socket_buf, env, sockpath.realHome())) |p| {
            l.socket_path = p;
            if (!server_mod.supported) {
                l.listen_error = "Agents can't connect on this system yet.";
            } else {
                sockpath.makeDir(p);
                l.server.listen(p) catch |e| {
                    l.listen_error = switch (e) {
                        error.AlreadyRunning => "Another Harness or NanoCUA instance is already serving Computer Use.",
                        else => "Couldn't open the Computer Use socket.",
                    };
                };
            }
        } else |_| {
            l.listen_error = "No folder for the Computer Use socket (HOME is unset).";
        }
        h.refreshPerms();
    }

    pub fn connectedAgents(h: *const Host) usize {
        if (h.live) |l| return l.server.clients();
        return h.connected_agents;
    }

    pub fn listenError(h: *const Host) ?[]const u8 {
        if (h.live) |l| return l.listen_error;
        return null;
    }

    pub fn now(h: *const Host) f64 {
        return if (h.clock) |f| f() else h.hub.clock();
    }

    pub fn refreshPerms(h: *Host) void {
        if (h.read_perms) |f| {
            h.perms = f();
            if (h.perms.accessibility) h.asked_accessibility = false;
            if (h.perms.screen) h.asked_screen = false;
            h.perm_poll_count += 1;
            h.last_perm_poll = h.now();
        }
    }

    /// Polls macOS permissions once per second while either Accessibility or
    /// Screen Recording is off. Returns the delay until the next poll (for
    /// `c.frameIn`), or `null` once both permissions are granted.
    pub fn pollPermsIfNeeded(h: *Host, t: f64) ?f32 {
        if (h.read_perms == null) return null;
        if (h.perms.accessibility and h.perms.screen) return null;
        const elapsed = t - h.last_perm_poll;
        if (elapsed >= 1.0) {
            h.refreshPerms();
            if (h.perms.accessibility and h.perms.screen) return null;
            return 1.0;
        }
        return @floatCast(@max(0.05, 1.0 - elapsed));
    }

    pub fn requestPerm(h: *Host, which: Ask) void {
        switch (which) {
            .accessibility => h.asked_accessibility = true,
            .screen => h.asked_screen = true,
        }
        if (h.ask_perm) |f| f(which);
        h.notifyRedraw();
    }

    pub fn setStopped(h: *Host, stopped: bool) void {
        h.hub.policy.stopped = stopped;
        if (stopped) {
            h.connection = .{};
            h.hub.turn_input_grants.revoke(h.gpa);
        }
        if (h.live) |l| if (l.stop_flag) |f| f.store(stopped, .release);
        h.notifyRedraw();
    }

    pub fn setInput(h: *Host, on: bool) void {
        h.hub.setInput(on);
        h.notifyRedraw();
    }

    pub fn setTurnInput(h: *Host, on: bool) void {
        if (on) {
            if (!h.clickIsReal() or h.hub.policy.stopped) return;
            h.hub.turn_input_grants.armed = true;
        } else {
            h.hub.turn_input_grants.revoke(h.gpa);
        }
        h.notifyRedraw();
    }

    pub fn setWholeScreen(h: *Host, on: bool) void {
        h.hub.policy.allow_whole_screen = on;
        if (h.live) |l| if (l.whole_flag) |f| f.store(on, .release);
        h.notifyRedraw();
    }

    /// Turning something on from the panel requires a real hardware click.
    /// Turning something off always works. Turning whole screen on routes
    /// through the inline approval overlay for a deliberate second click.
    pub fn fromPanel(h: *Host, want: control.Want, on: bool) void {
        if (on and !h.clickIsReal()) return;
        if (on and want == .whole_screen) return h.askHere(want);
        switch (want) {
            .input => h.setInput(on),
            .whole_screen => h.setWholeScreen(on),
            .@"resume" => h.setStopped(!on),
        }
    }

    fn askHere(h: *Host, want: control.Want) void {
        h.settleGate();
        h.gate.quiet_until = 0;
        _ = h.gate.ask(want, "this window", 0, "", h.now());
        h.notifyRedraw();
    }

    fn clickIsReal(h: *Host) bool {
        const real = if (h.real_pointer) |f| f() else true;
        if (!real) {
            h.ignored_until = h.now() + 5.0;
            h.notifyRedraw();
        }
        return real;
    }

    fn isOn(h: *const Host, want: control.Want) bool {
        const p = h.hub.policy;
        return switch (want) {
            .input => h.hub.turn_input_grants.armed,
            .whole_screen => p.allow_whole_screen,
            .@"resume" => !p.stopped,
        };
    }

    fn replyControl(h: *Host, conn: u64, id: []const u8, outcome: ?[]const u8) void {
        const line = control.statusJson(h.gpa, h.status(outcome)) catch return;
        defer h.gpa.free(line);
        h.hub.sendResult(conn, id, line);
    }

    fn onControlHook(ptr: *anyopaque, conn: u64, id: []const u8, method: []const u8, params: ?std.json.Value) void {
        const h: *Host = @ptrCast(@alignCast(ptr));
        h.handleControl(conn, id, method, params);
    }

    pub fn handleControl(h: *Host, conn: u64, id: []const u8, method: []const u8, params: ?std.json.Value) void {
        if (h.live) |l| l.server.markControl(conn);
        if (!std.mem.startsWith(u8, method, "nanocua/")) {
            return h.hub.sendError(conn, id, -32601, "Method not found");
        }
        const args = tools.Args.of(params);
        const eql = std.mem.eql;
        const name = method["nanocua/".len..];
        if (eql(u8, name, "status")) {
            h.settleGate();
            return h.replyControl(conn, id, null);
        }
        if (eql(u8, name, "stop")) {
            h.setStopped(true);
            return h.replyControl(conn, id, null);
        }
        if (eql(u8, name, "off")) {
            const what = control.Want.parse(args.string("what") orelse "") orelse .@"resume";
            switch (what) {
                .input => {
                    h.setInput(false);
                    h.setTurnInput(false);
                },
                .whole_screen => h.setWholeScreen(false),
                .@"resume" => return h.hub.sendError(conn, id, -32602, "Say input or whole_screen"),
            }
            return h.replyControl(conn, id, null);
        }
        if (eql(u8, name, "ask")) return h.onAsk(conn, id, args);
        if (eql(u8, name, "grant")) return h.onGrant(conn, id, args);
        if (eql(u8, name, "open")) {
            h.bringForward(false);
            return h.replyControl(conn, id, null);
        }
        h.hub.sendError(conn, id, -32601, "Method not found");
    }

    fn onAsk(h: *Host, conn: u64, id: []const u8, args: tools.Args) void {
        const want = control.Want.parse(args.string("what") orelse "") orelse
            return h.hub.sendError(conn, id, -32602, "Say input, whole_screen or resume");
        if (want == .input and h.hub.policy.stopped) return h.replyControl(conn, id, "stopped");
        if (h.isOn(want)) return h.replyControl(conn, id, "already_on");
        h.settleGate();
        switch (h.gate.ask(want, args.string("from") orelse "", conn, id, h.now())) {
            .busy => h.replyControl(conn, id, "busy"),
            .quiet => h.replyControl(conn, id, "quiet"),
            .waiting => {
                h.bringForward(true);
                h.notifyRedraw();
            },
        }
    }

    fn onGrant(h: *Host, conn: u64, id: []const u8, args: tools.Args) void {
        const which = args.string("which") orelse "";
        const ask_for: Ask = if (std.mem.eql(u8, which, "accessibility"))
            .accessibility
        else if (std.mem.eql(u8, which, "screen"))
            .screen
        else
            return h.hub.sendError(conn, id, -32602, "Say accessibility or screen");
        h.refreshPerms();
        const has = if (ask_for == .accessibility) h.perms.accessibility else h.perms.screen;
        if (has) return h.replyControl(conn, id, "already_allowed");
        const t = h.now();
        if (t < h.grant_after) return h.replyControl(conn, id, "quiet");
        h.grant_after = t + 5.0;
        h.requestPerm(ask_for);
        h.bringForward(false);
        h.replyControl(conn, id, "opened");
    }

    fn bringForward(h: *Host, stay_above: bool) void {
        const l = h.live orelse return;
        if (l.hidden) return;
        const w = l.get_window(l.window_ctx) orelse return;
        if (l.raise) |f| f(w, true);
        w.focus();
        if (!stay_above) if (l.raise) |f| f(w, false);
    }

    /// Answers the pending approval request. Allow requires both the 0.7s
    /// arming delay and a real hardware click. Deny works immediately.
    pub fn answer(h: *Host, allow: bool) void {
        const t = h.now();
        if (allow) {
            if (!h.gate.armed(t) or !h.clickIsReal()) return;
            const r = h.gate.take() orelse return;
            switch (r.want) {
                .input => {
                    if (h.hub.policy.stopped) return h.finishRequest(r, "stopped");
                    h.hub.turn_input_grants.armed = true;
                },
                .whole_screen => h.setWholeScreen(true),
                .@"resume" => h.setStopped(false),
            }
            h.finishRequest(r, "allowed");
        } else {
            const r = h.gate.deny(t) orelse return;
            h.finishRequest(r, "denied");
        }
    }

    pub fn settleGate(h: *Host) void {
        if (!h.gate.expired(h.now())) return;
        const r = h.gate.take() orelse return;
        h.finishRequest(r, "expired");
    }

    fn finishRequest(h: *Host, r: control.Request, outcome: []const u8) void {
        if (h.live) |l| {
            if (!l.hidden) if (l.get_window(l.window_ctx)) |w| if (l.raise) |f| f(w, false);
        }
        if (r.conn != 0) h.replyControl(r.conn, r.id(), outcome);
        h.notifyRedraw();
    }

    pub fn status(h: *Host, outcome: ?[]const u8) control.Status {
        h.refreshPerms();
        const p = h.hub.policy;
        return .{
            .stopped = p.stopped,
            .input = p.allow_input or h.hub.turn_input_grants.armed or h.hub.turn_input_grants.connections.count() > 0,
            .inputHeld = p.actor() != 0,
            .inputArmed = h.hub.turn_input_grants.armed,
            .inputTurns = h.hub.turn_input_grants.connections.count(),
            .persistentInput = p.allow_input,
            .wholeScreen = p.allow_whole_screen,
            .accessibility = h.perms.accessibility,
            .screenRecording = h.perms.screen,
            .agents = h.connectedAgents(),
            .calls = h.hub.log.calls,
            .stopKey = h.stop_key_registered,
            .pending = if (h.gate.request) |r| @tagName(r.want) else null,
            .outcome = outcome,
        };
    }

    pub fn isChipVisible(h: *const Host) bool {
        const p = h.hub.policy;
        return p.stopped or
            p.allow_input or
            p.allow_whole_screen or
            h.hub.turn_input_grants.armed or
            h.hub.turn_input_grants.connections.count() > 0 or
            h.hub.pending > 0;
    }

    fn notifyRedraw(h: *Host) void {
        if (h.live) |l| l.redraw_cb.func(l.redraw_cb.ptr);
    }

    fn stopHotkeyPressed(ctx: *anyopaque) void {
        const h: *Host = @ptrCast(@alignCast(ctx));
        h.setStopped(true);
    }

    fn readMacPerms() Perms {
        if (comptime !mac) return .{};
        return .{
            .accessibility = backend_mod.accessibility(),
            .screen = backend_mod.screenRecording(),
        };
    }

    fn askMacPerm(which: Ask) void {
        if (comptime !mac) return;
        backend_mod.request(switch (which) {
            .accessibility => .accessibility,
            .screen => .screen,
        });
    }
};

//! Embedded NanoCUA pure rules and access-control refusal tests.
//! All tests are deterministic (injected clocks, synthetic data, no sleeps, no
//! network, no real mouse/keyboard/screen capture).
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;

const tools = @import("cua/tools.zig");
const policy = @import("cua/policy.zig");
const turn_input = @import("cua/turn_input.zig");
const control = @import("cua/control.zig");
const tree = @import("cua/tree.zig");
const sockpath = @import("cua/sockpath.zig");
const pointer = @import("cua/pointer.zig");
const rules = @import("cua/rules.zig");
const mcp = @import("cua/mcp.zig");
const cua_host = @import("cua_host.zig");

const Wire = struct {
    gpa: std.mem.Allocator,
    sent: std.ArrayList(u8) = .empty,

    var now: f64 = 100.0;

    fn clock() f64 {
        return now;
    }

    fn send(ptr: *anyopaque, conn: u64, line: []const u8) void {
        const w: *Wire = @ptrCast(@alignCast(ptr));
        w.sent.print(w.gpa, "{d}:{s}\n", .{ conn, line }) catch {};
    }

    fn saw(w: *const Wire, needle: []const u8) bool {
        return std.mem.indexOf(u8, w.sent.items, needle) != null;
    }

    fn deinit(w: *Wire) void {
        w.sent.deinit(w.gpa);
    }
};

const Recorder = struct {
    calls: usize = 0,
    last_tool: ?tools.Tool = null,

    fn call(ptr: *anyopaque, tool: tools.Tool, _: tools.Args, reply: *mcp.Reply) void {
        const r: *Recorder = @ptrCast(@alignCast(ptr));
        r.calls += 1;
        r.last_tool = tool;
        switch (tool) {
            .get_ui_tree => reply.text("app \"Notes\" pid 42\n[1] Window \"Notes\""),
            .click => reply.text("clicked"),
            else => reply.text("ok"),
        }
    }
};

// ---------------------------------------------------------------------------
// Rules (CUA-R1 .. CUA-R11)
// ---------------------------------------------------------------------------

test "cua: policy enforces read, act, whole_screen, single holder, and stop" {
    var p: policy.Policy = .{};
    // Default: reads allowed, acts refused until allow_input is on.
    try testing.expect(p.denial(.list_apps, false, 1) == null);
    try testing.expect(p.denial(.get_ui_tree, false, 1) == null);
    try testing.expect(p.denial(.screenshot, false, 1) == null);
    try testing.expectEqualStrings(policy.input_off, p.denial(.click, false, 1) orelse return error.ExpectedDenial);
    try testing.expectEqualStrings(policy.input_off, p.denial(.open_app, false, 1) orelse return error.ExpectedDenial);

    // Turning input on allows first acting conn to claim sole holder status.
    p.setInput(true);
    try testing.expect(p.allow_input);
    try testing.expectEqual(@as(u64, 0), p.actor());
    try testing.expect(p.denial(.click, false, 1) == null);
    p.admit(.get_ui_tree, 1); // observe never claims holder
    try testing.expectEqual(@as(u64, 0), p.actor());
    p.admit(.click, 1);
    try testing.expectEqual(@as(u64, 1), p.actor());
    try testing.expect(p.denial(.type_text, false, 1) == null);
    try testing.expectEqualStrings(policy.input_held, p.denial(.click, false, 2) orelse return error.ExpectedDenial);
    try testing.expect(p.denial(.get_ui_tree, false, 2) == null);

    // Whole screen is refused for screenshots & acts until allow_whole_screen is on.
    try testing.expect(p.denial(.screenshot, true, 1) != null);
    try testing.expect(p.denial(.click, true, 1) != null);
    try testing.expect(p.denial(.get_ui_tree, true, 1) == null);
    p.allow_whole_screen = true;
    try testing.expect(p.denial(.screenshot, true, 1) == null);
    try testing.expect(p.denial(.click, true, 1) == null);

    // Stop refuses everything, including reads.
    p.stopped = true;
    try testing.expect(p.denial(.list_apps, false, 1) != null);
    try testing.expect(p.denial(.get_ui_tree, false, 1) != null);
    try testing.expect(p.denial(.screenshot, false, 1) != null);
    try testing.expect(p.denial(.click, false, 1) != null);
}

test "cua: policy closing holder revokes input while bystander leaves it intact" {
    var p: policy.Policy = .{};
    p.setInput(true);
    p.admit(.click, 10);
    try testing.expectEqual(@as(u64, 10), p.actor());

    // Closing a bystander connection leaves input and holder intact.
    try testing.expect(!p.closed(99));
    try testing.expect(p.allow_input);
    try testing.expectEqual(@as(u64, 10), p.actor());

    // Closing the holder turns input off completely.
    try testing.expect(p.closed(10));
    try testing.expect(!p.allow_input);
    try testing.expectEqual(@as(u64, 0), p.actor());
}

test "cua: turn_input arms, claims, isolates concurrent turns, expires on EOF, and revokes on stop" {
    const gpa = testing.allocator;
    var g: turn_input.Grants = .{};
    defer {
        g.revoke(gpa);
        g.deinit(gpa);
    }

    // Unarmed claim is refused.
    try testing.expect(g.claim(gpa, 1) == null);

    // One arm grants exactly one connection and clears `armed`.
    g.armed = true;
    const t1 = g.claim(gpa, 1) orelse return error.ExpectedToken;
    defer t1.release(gpa);
    try testing.expect(!g.armed);
    try testing.expect(t1.live.load(.acquire));

    // Same connection reuses its token; another connection cannot steal it.
    const t1_again = g.claim(gpa, 1) orelse return error.ExpectedToken;
    defer t1_again.release(gpa);
    try testing.expectEqual(t1, t1_again);
    try testing.expect(g.claim(gpa, 2) == null);

    // Second arm supports a concurrent second turn on connection 2.
    g.armed = true;
    const t2 = g.claim(gpa, 2) orelse return error.ExpectedToken;
    defer t2.release(gpa);
    try testing.expect(!g.armed);
    try testing.expectEqual(@as(usize, 2), g.connections.count());

    // EOF on conn 1 revokes only conn 1's token; conn 2 remains live.
    g.close(gpa, 1);
    try testing.expect(!t1.live.load(.acquire));
    try testing.expect(t2.live.load(.acquire));
    try testing.expectEqual(@as(usize, 1), g.connections.count());

    // Stop revokes every active token and clears any armed grant.
    g.armed = true;
    g.revoke(gpa);
    try testing.expect(!g.armed);
    try testing.expect(!t2.live.load(.acquire));
    try testing.expectEqual(@as(usize, 0), g.connections.count());
}

test "cua: control gate arming, expiry, deny cooldown, sanitization, status json, and release dev-flag refusal" {
    var g: control.Gate = .{};
    try testing.expect(!g.armed(10.0));
    try testing.expectEqual(control.Gate.Asked.waiting, g.ask(.input, "graff", 7, "\"a\"", 10.0));
    try testing.expectEqualStrings("graff", g.request.?.from());
    try testing.expectEqualStrings("\"a\"", g.request.?.id());
    try testing.expectEqual(@as(u64, 7), g.request.?.conn);

    // 0.7s arming delay.
    try testing.expect(!g.armed(10.69));
    try testing.expect(g.armed(10.70));

    // Busy while a request is already open.
    try testing.expectEqual(control.Gate.Asked.busy, g.ask(.whole_screen, "other", 8, "1", 10.8));
    try testing.expectEqual(control.Want.input, g.request.?.want);

    // 60s expiry.
    try testing.expect(!g.expired(69.99));
    try testing.expect(g.expired(70.0));
    try testing.expectEqual(control.Want.input, g.take().?.want);
    try testing.expect(g.take() == null);

    // Deny enforces 15s cooldown.
    try testing.expectEqual(control.Gate.Asked.waiting, g.ask(.@"resume", "Harness", 2, "2", 100.0));
    try testing.expect(g.deny(101.0) != null);
    try testing.expectEqual(control.Gate.Asked.quiet, g.ask(.@"resume", "Harness", 2, "3", 115.9));
    try testing.expectEqual(control.Gate.Asked.waiting, g.ask(.@"resume", "Harness", 2, "4", 116.0));
    _ = g.take();

    // Requester sanitization: printable ASCII only, max 32 chars, fallback "A program".
    try testing.expectEqual(control.Gate.Asked.waiting, g.ask(.input, "gr\x1baff\xc3\xa9", 1, "5", 200.0));
    try testing.expectEqualStrings("graff", g.request.?.from());
    _ = g.take();
    try testing.expectEqual(control.Gate.Asked.waiting, g.ask(.input, "\x01\x02", 1, "6", 200.0));
    try testing.expectEqualStrings("A program", g.request.?.from());
    _ = g.take();
    const long: [80]u8 = @splat('x');
    try testing.expectEqual(control.Gate.Asked.waiting, g.ask(.input, &long, 1, "7", 200.0));
    try testing.expectEqual(@as(usize, 32), g.request.?.from().len);
    _ = g.take();

    // Wire JSON encoding preserves field names.
    const out = try control.statusJson(testing.allocator, .{
        .input = true,
        .inputHeld = true,
        .inputArmed = false,
        .wholeScreen = false,
        .pending = "resume",
    });
    defer testing.allocator.free(out);
    const parsed = try std.json.parseFromSlice(control.Status, testing.allocator, out, .{});
    defer parsed.deinit();
    try testing.expect(parsed.value.input and parsed.value.inputHeld and !parsed.value.wholeScreen);
    try testing.expectEqualStrings("resume", parsed.value.pending.?);
    try testing.expect(std.mem.indexOf(u8, out, "\"wholeScreen\":false") != null);

    // Release builds refuse `--nanoui-*` automation flags; debug allows them.
    try testing.expect(!control.devFlagRefused(.debug, "--nanoui-play=click:Stop"));
    try testing.expect(control.devFlagRefused(.fast, "--nanoui-play=click:Stop"));
    try testing.expect(control.devFlagRefused(.safe, "--nanoui-script=x"));
    try testing.expect(control.devFlagRefused(.small, "--nanoui-hidden"));
    try testing.expect(!control.devFlagRefused(.fast, "cua"));
}

test "cua: pointer consumeReal resets hardware click state after consumption" {
    try testing.expect(pointer.Tracker.isHardware(0, 1));
    try testing.expect(!pointer.Tracker.isHardware(4242, 1));
    try testing.expect(!pointer.Tracker.isHardware(0, 0));
    try testing.expect(!pointer.Tracker.isHardware(4242, 0));

    var tr: pointer.Tracker = .{};
    try testing.expect(!tr.peekReal());
    try testing.expect(!tr.consumeReal());

    // Real hardware press + release succeeds ONCE, then resets both flags.
    tr.noteDown(0, 1);
    try testing.expect(!tr.peekReal());
    tr.noteUp(0, 1);
    try testing.expect(tr.peekReal());
    try testing.expect(tr.consumeReal());
    try testing.expect(!tr.down_real);
    try testing.expect(!tr.up_real);
    try testing.expect(!tr.peekReal());
    try testing.expect(!tr.consumeReal());

    // Hardware down + synthetic up is refused and resets state.
    tr.noteDown(0, 1);
    tr.noteUp(4242, 1);
    try testing.expect(!tr.consumeReal());
    try testing.expect(!tr.down_real and !tr.up_real);

    // Synthetic down + hardware up is refused and resets state.
    tr.noteDown(4242, 1);
    tr.noteUp(0, 1);
    try testing.expect(!tr.consumeReal());
    try testing.expect(!tr.down_real and !tr.up_real);
}

test "cua: tree options parses menus boolean and clamps limits" {
    const defaults = tree.Options.fromArgs(.{ .obj = null });
    try testing.expectEqual(@as(usize, 400), defaults.max_nodes);
    try testing.expect(!defaults.menus);
    try testing.expect(!defaults.interactive_only);
    try testing.expect(!defaults.include_frames);

    const parsed_on = try std.json.parseFromSlice(
        std.json.Value,
        testing.allocator,
        "{\"max_nodes\":0,\"menus\":true,\"interactive_only\":true,\"include_frames\":true}",
        .{},
    );
    defer parsed_on.deinit();
    const opts_on = tree.Options.fromArgs(tools.Args.of(parsed_on.value));
    try testing.expectEqual(@as(usize, 1), opts_on.max_nodes);
    try testing.expect(opts_on.menus);
    try testing.expect(opts_on.interactive_only);
    try testing.expect(opts_on.include_frames);

    const parsed_bad = try std.json.parseFromSlice(
        std.json.Value,
        testing.allocator,
        "{\"max_nodes\":9999,\"menus\":\"true\",\"interactive_only\":1,\"include_frames\":false}",
        .{},
    );
    defer parsed_bad.deinit();
    const opts_bad = tree.Options.fromArgs(tools.Args.of(parsed_bad.value));
    try testing.expectEqual(@as(usize, 2000), opts_bad.max_nodes);
    try testing.expect(!opts_bad.menus);
    try testing.expect(!opts_bad.interactive_only);
    try testing.expect(!opts_bad.include_frames);
}

test "cua: sockpath overrides, ignores alternate HOME on macOS, and creates parent dirs recursively" {
    var env: std.process.Environ.Map = .init(testing.allocator);
    defer env.deinit();
    var buf: [256]u8 = undefined;

    try env.put("HOME", "/Users/ada/.accounts/alt");
    try env.put("XDG_RUNTIME_DIR", "/run/user/501");
    const default_path = try sockpath.path(&buf, &env, "/Users/ada");
    if (builtin.os.tag == .macos) {
        try testing.expectEqualStrings("/Users/ada/Library/Application Support/nanocua/mcp.sock", default_path);
        try testing.expect(sockpath.realHome() != null);
    } else if (builtin.os.tag == .windows) {
        // Windows has no default Unix socket but still accepts an explicit override.
        try testing.expect(env.swapRemove("XDG_RUNTIME_DIR"));
        try testing.expectError(error.Unsupported, sockpath.path(&buf, &env, null));
    } else {
        try testing.expectEqualStrings("/run/user/501/nanocua.sock", default_path);
    }

    try env.put("NANOCUA_SOCKET", "/tmp/custom-cua.sock");
    try testing.expectEqualStrings("/tmp/custom-cua.sock", try sockpath.path(&buf, &env, "/Users/ada"));

    // Recursive parent directory creation across multiple missing levels.
    if (comptime builtin.os.tag == .windows) return;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const rel = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer testing.allocator.free(rel);
    const base = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, rel, testing.allocator);
    defer testing.allocator.free(base);
    const nested_sock = try std.fs.path.join(testing.allocator, &.{ base, "deep", "nested", "nanocua", "mcp.sock" });
    defer testing.allocator.free(nested_sock);
    const nested_dir = std.fs.path.dirname(nested_sock).?;

    sockpath.makeDir(nested_sock);
    const stat = try std.Io.Dir.cwd().statFile(testing.io, nested_dir, .{});
    try testing.expectEqual(std.Io.File.Kind.directory, stat.kind);
}

test "cua: #1610 mergeDiscoverableApps includes standalone GUI window owners and deduplicates" {
    const regular = [_]rules.ListedApp{
        .{ .pid = 100, .name = "Notes", .bundle = "com.apple.Notes", .active = true, .regular = true },
        .{ .pid = 200, .name = "Safari", .bundle = "com.apple.Safari", .active = false, .regular = true },
    };
    const owners = [_]rules.WindowOwner{
        // Already in regular apps -> must not duplicate.
        .{ .pid = 100, .name = "Notes", .width = 800, .height = 600, .layer = 0 },
        // Standalone JavaFX / Swing / CLI window -> must be included once.
        .{ .pid = 8123, .name = "java", .width = 1024, .height = 768, .layer = 0 },
        .{ .pid = 8123, .name = "java", .width = 400, .height = 300, .layer = 0 },
        // Tiny menu strip / non-layer-0 / invalid pid / empty name -> filtered out.
        .{ .pid = 8124, .name = "StatusStrip", .width = 1200, .height = 24, .layer = 0 },
        .{ .pid = 8125, .name = "Overlay", .width = 500, .height = 500, .layer = 25 },
        .{ .pid = 0, .name = "ZeroPid", .width = 500, .height = 500, .layer = 0 },
        .{ .pid = -4, .name = "NegPid", .width = 500, .height = 500, .layer = 0 },
        .{ .pid = 8126, .name = "", .width = 500, .height = 500, .layer = 0 },
    };

    const merged = try rules.mergeDiscoverableApps(testing.allocator, &regular, &owners);
    defer testing.allocator.free(merged);

    try testing.expectEqual(@as(usize, 3), merged.len);
    try testing.expectEqual(@as(i32, 100), merged[0].pid);
    try testing.expect(merged[0].regular and merged[0].active);
    try testing.expectEqual(@as(i32, 200), merged[1].pid);
    try testing.expectEqual(@as(i32, 8123), merged[2].pid);
    try testing.expectEqualStrings("java", merged[2].name);
    try testing.expect(!merged[2].regular);
}

test "cua: #1610 validatePid rejects non-positive pids and appBundleCandidates includes ~/Applications" {
    try testing.expectEqual(@as(?i32, null), rules.validatePid(0));
    try testing.expectEqual(@as(?i32, null), rules.validatePid(-1));
    try testing.expectEqual(@as(?i32, null), rules.validatePid(-4242));
    try testing.expectEqual(@as(?i32, null), rules.validatePid(@as(i64, std.math.maxInt(i32)) + 1));
    try testing.expectEqual(@as(?i32, 1), rules.validatePid(1));
    try testing.expectEqual(@as(?i32, 4242), rules.validatePid(4242));

    const cands = try rules.appBundleCandidates(testing.allocator, "DemoApp", "/Users/ada");
    defer {
        for (cands) |s| testing.allocator.free(s);
        testing.allocator.free(cands);
    }
    var saw_user_apps = false;
    var saw_sys_apps = false;
    for (cands) |s| {
        if (std.mem.eql(u8, s, "/Users/ada/Applications/DemoApp.app")) saw_user_apps = true;
        if (std.mem.eql(u8, s, "/Applications/DemoApp.app")) saw_sys_apps = true;
    }
    try testing.expect(saw_user_apps);
    try testing.expect(saw_sys_apps);

    // Unsafe or empty names yield zero candidates.
    for ([_][]const u8{ "", "../Evil", "Sub/App" }) |bad| {
        const empty = try rules.appBundleCandidates(testing.allocator, bad, "/Users/ada");
        defer {
            for (empty) |s| testing.allocator.free(s);
            testing.allocator.free(empty);
        }
        try testing.expectEqual(@as(usize, 0), empty.len);
    }
}

test "cua: open_app does not require Accessibility permission" {
    try testing.expect(!rules.requiresAccessibility(.open_app));
    try testing.expect(!rules.requiresAccessibility(.list_apps));
    try testing.expect(!rules.requiresAccessibility(.screenshot));

    try testing.expect(rules.requiresAccessibility(.get_ui_tree));
    try testing.expect(rules.requiresAccessibility(.click));
    try testing.expect(rules.requiresAccessibility(.type_text));
    try testing.expect(rules.requiresAccessibility(.press_key));
    try testing.expect(rules.requiresAccessibility(.scroll));
    try testing.expect(rules.requiresAccessibility(.move_mouse));
    try testing.expect(rules.requiresAccessibility(.set_value));
}

test "cua: type_text ref aborts immediately on aim failure instead of typing" {
    try testing.expectEqual(rules.TypeTextRefOutcome.type_directly, rules.decideTypeTextRef(true, true, false));
    try testing.expectEqual(rules.TypeTextRefOutcome.click_then_type, rules.decideTypeTextRef(false, true, true));
    // Core regression fix: if ax.focus fails and aim fails, abort immediately instead of falling through to typeText.
    try testing.expectEqual(rules.TypeTextRefOutcome.abort_error, rules.decideTypeTextRef(false, true, false));
    try testing.expectEqual(rules.TypeTextRefOutcome.type_directly, rules.decideTypeTextRef(false, false, false));
}

// ---------------------------------------------------------------------------
// Refusals (CUA-X1 .. CUA-X4)
// ---------------------------------------------------------------------------

test "cua refusal: unarmed or expired turn token is refused" {
    const gpa = testing.allocator;
    var wire: Wire = .{ .gpa = gpa };
    defer wire.deinit();
    var rec: Recorder = .{};
    var hub: mcp.Hub = .{
        .gpa = gpa,
        .sink = .{ .ptr = &wire, .send = Wire.send },
        .backend = .{ .ptr = &rec, .call = Recorder.call },
        .clock = Wire.clock,
    };
    defer hub.deinit();

    const click_req = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"click\",\"arguments\":{\"ref\":1}}}";
    // Turn-scoped act while unarmed is refused.
    hub.handleScoped(1, click_req, true);
    try testing.expectEqual(@as(usize, 0), rec.calls);
    try testing.expect(wire.saw("\"isError\":true"));

    // Arm, claim via first act, then expire via closed(1) (EOF); subsequent act must be refused.
    hub.turn_input_grants.armed = true;
    wire.sent.clearRetainingCapacity();
    hub.handleScoped(1, click_req, true);
    try testing.expectEqual(@as(usize, 1), rec.calls);
    try testing.expect(wire.saw("clicked"));

    hub.closed(1);
    wire.sent.clearRetainingCapacity();
    hub.handleScoped(1, click_req, true);
    try testing.expectEqual(@as(usize, 1), rec.calls);
    try testing.expect(wire.saw("\"isError\":true"));
}

test "cua refusal: stopped state refuses reads, acts, and input ask" {
    const gpa = testing.allocator;
    var wire: Wire = .{ .gpa = gpa };
    defer wire.deinit();
    var rec: Recorder = .{};
    var host: cua_host.Host = .init(gpa);
    defer host.deinit();
    host.clock = Wire.clock;
    host.hub.clock = Wire.clock;
    host.hub.sink = .{ .ptr = &wire, .send = Wire.send };
    host.hub.backend = .{ .ptr = &rec, .call = Recorder.call };

    host.setInput(true);
    host.setStopped(true);
    try testing.expect(host.hub.policy.stopped);

    const calls = [_][]const u8{
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"get_ui_tree\",\"arguments\":{}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"screenshot\",\"arguments\":{}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"click\",\"arguments\":{\"ref\":1}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"open_app\",\"arguments\":{\"name\":\"Notes\"}}}",
    };
    for (calls) |line| host.hub.handle(1, line);
    try testing.expectEqual(@as(usize, 0), rec.calls);
    try testing.expect(wire.saw("\"isError\":true"));

    // Asking for input while stopped returns outcome:"stopped" and opens no gate.
    wire.sent.clearRetainingCapacity();
    const ask_params = try std.json.parseFromSlice(std.json.Value, gpa, "{\"what\":\"input\",\"from\":\"graff\"}", .{});
    defer ask_params.deinit();
    host.handleControl(9, "5", "nanocua/ask", ask_params.value);
    try testing.expect(host.gate.request == null);
    try testing.expect(wire.saw("\"outcome\":\"stopped\""));
}

test "cua refusal: second external client receives policy.input_held on act" {
    const gpa = testing.allocator;
    var wire: Wire = .{ .gpa = gpa };
    defer wire.deinit();
    var rec: Recorder = .{};
    var hub: mcp.Hub = .{
        .gpa = gpa,
        .sink = .{ .ptr = &wire, .send = Wire.send },
        .backend = .{ .ptr = &rec, .call = Recorder.call },
        .clock = Wire.clock,
    };
    defer hub.deinit();

    hub.setInput(true);
    const click_req = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"click\",\"arguments\":{\"ref\":1}}}";
    const tree_req = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"get_ui_tree\",\"arguments\":{}}}";

    // Client 1 claims external input.
    hub.handle(1, click_req);
    try testing.expectEqual(@as(usize, 1), rec.calls);

    // Client 2 cannot act (gets exact policy.input_held), but can still read.
    wire.sent.clearRetainingCapacity();
    hub.handle(2, click_req);
    try testing.expectEqual(@as(usize, 1), rec.calls);
    try testing.expect(wire.saw("another agent's work"));

    wire.sent.clearRetainingCapacity();
    hub.handle(2, tree_req);
    try testing.expectEqual(@as(usize, 2), rec.calls);
    try testing.expect(wire.saw("Window"));
}

test "cua refusal: agent MCP connection without control hook cannot reach nanocua/*" {
    const gpa = testing.allocator;
    var wire: Wire = .{ .gpa = gpa };
    defer wire.deinit();
    var rec: Recorder = .{};
    var hub: mcp.Hub = .{
        .gpa = gpa,
        .sink = .{ .ptr = &wire, .send = Wire.send },
        .backend = .{ .ptr = &rec, .call = Recorder.call },
        .clock = Wire.clock,
        .control = null,
    };
    defer hub.deinit();

    hub.handle(1, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"nanocua/ask\",\"params\":{\"what\":\"input\"}}");
    try testing.expect(wire.saw("-32601"));
}

/// A worker queue paused between admission and execution. Keep one real
/// reply alive so Stop can arrive before the worker starts or delivers it.
const Deferred = struct {
    pending: ?*mcp.Reply = null,

    fn call(ptr: *anyopaque, _: tools.Tool, _: tools.Args, reply: *mcp.Reply) void {
        const q: *Deferred = @ptrCast(@alignCast(ptr));
        std.debug.assert(q.pending == null);
        q.pending = reply;
    }

    fn admit(q: *Deferred, host: *cua_host.Host, comptime name: []const u8) !*mcp.Reply {
        host.hub.backend = .{ .ptr = q, .call = call };
        host.hub.handle(1, "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"tools/call\",\"params\":{\"name\":\"" ++ name ++ "\"}}");
        const reply = q.pending orelse return error.ExpectedQueuedCall;
        q.pending = null;
        return reply;
    }
};

test "cua queue Stop cancels admitted tools even across Resume" {
    var host: cua_host.Host = .init(testing.allocator);
    defer host.deinit();
    host.hub.clock = Wire.clock;
    var q: Deferred = .{};
    inline for (.{ "list_apps", "get_ui_tree", "screenshot", "click" }) |name| {
        host.setInput(true);
        const queued = try q.admit(&host, name);
        defer queued.fail("cancelled");
        try testing.expect(!queued.cancelledByStop());
        host.setStopped(true);
        try testing.expect(queued.cancelledByStop());
        host.setStopped(false);
        try testing.expect(queued.cancelledByStop());
        host.setInput(true);
        const fresh = try q.admit(&host, name);
        defer fresh.text("fresh");
        try testing.expect(!fresh.cancelledByStop());
    }
    try testing.expectEqual(@as(usize, 0), host.hub.pending);
}

test "cua queue Stop withholds in-flight read results after Resume" {
    var host: cua_host.Host = .init(testing.allocator);
    defer host.deinit();
    var wire: Wire = .{ .gpa = testing.allocator };
    defer wire.deinit();
    host.hub.clock = Wire.clock;
    host.hub.sink = .{ .ptr = &wire, .send = Wire.send };
    var q: Deferred = .{};
    const captured = try q.admit(&host, "screenshot");
    host.setStopped(true);
    host.setStopped(false);
    captured.finish(&.{
        .{ .image = .{ .data = "U3ludGhldGlj", .mime = "image/jpeg" } },
        .{ .text = "synthetic capture detail" },
    }, false, .ok);
    try testing.expectEqual(@as(usize, 0), host.hub.pending);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, wire.sent.items, "\n"));
    try testing.expect(wire.saw("\"id\":17"));
    try testing.expect(wire.saw("\"isError\":true"));
    try testing.expect(!wire.saw("U3ludGhldGlj") and !wire.saw("synthetic capture detail"));
    const logged = host.hub.log.newest(0) orelse return error.MissingActivity;
    try testing.expect(logged.status == .denied or logged.status == .failed);
    try testing.expect(std.mem.indexOf(u8, logged.detail(), "synthetic capture detail") == null);
}

test "cua queue Resume cannot revive old input from the same actor" {
    if (comptime builtin.os.tag != .macos) return error.SkipZigTest;
    const Gate = @import("cua/mac/input.zig").Gate;
    var host: cua_host.Host = .init(testing.allocator);
    defer host.deinit();
    host.hub.clock = Wire.clock;
    var q: Deferred = .{};
    var actor = std.atomic.Value(u64).init(0);
    host.hub.actor_flag = &actor;
    host.setInput(true);
    const queued = try q.admit(&host, "click");
    defer queued.fail("cancelled");
    const old: Gate = .{ .reply = queued, .actor = &actor, .conn = queued.conn };
    try testing.expect(old.allowed());
    host.setStopped(true);
    host.setStopped(false);
    host.setInput(true);
    const fresh = try q.admit(&host, "click");
    defer fresh.text("fresh");
    const current: Gate = .{ .reply = fresh, .actor = &actor, .conn = fresh.conn };
    try testing.expect(current.allowed());
    try testing.expect(!old.allowed());
}

const server_mod = @import("cua/server.zig");
const Peer = struct {
    id: u64,
    fd: c_int,

    fn connect(server: *server_mod.Server) !Peer {
        var pair: [2]c_int = undefined;
        try testing.expectEqual(0, std.c.socketpair(std.c.AF.UNIX, std.c.SOCK.STREAM, 0, &pair));
        errdefer for (pair) |fd| {
            _ = std.c.close(fd);
        };
        const small: c_int = 8192;
        try testing.expectEqual(0, std.c.setsockopt(pair[0], std.c.SOL.SOCKET, std.c.SO.SNDBUF, &small, @sizeOf(c_int)));
        // Only a blocking regression reaches the timeout. No peer can
        // drain a byte until send returns to the test on this thread.
        const cutoff: std.c.timeval = .{ .sec = 0, .usec = 150_000 };
        try testing.expectEqual(0, std.c.setsockopt(pair[0], std.c.SOL.SOCKET, std.c.SO.SNDTIMEO, &cutoff, @sizeOf(std.c.timeval)));
        return .{ .id = try server.adopt(pair[0]), .fd = pair[1] };
    }

    fn checkResponsive(p: Peer, sink: mcp.Sink) !void {
        sink.send(sink.ptr, p.id, "ping");
        var buf: [16]u8 = undefined;
        const n = std.c.recv(p.fd, &buf, buf.len, std.c.MSG.DONTWAIT);
        try testing.expectEqual(5, n);
        try testing.expectEqualStrings("ping\n", buf[0..5]);
    }

    fn expectReply(p: Peer, expected: []const u8) !void {
        const received = try testing.allocator.alloc(u8, expected.len + 1);
        defer testing.allocator.free(received);
        var used: usize = 0;
        for (0..1000) |_| {
            const n = std.c.recv(p.fd, received[used..].ptr, received.len - used, std.c.MSG.DONTWAIT);
            if (n > 0) used += @intCast(n);
            if (used >= expected.len or n == 0) break;
            @import("nanoui").runFor(0.001);
        }
        try testing.expectEqual(expected.len, used);
        try testing.expectEqualSlices(u8, expected, received[0..used]);
    }
};

test "cua queue adopted socket is nonblocking before the first partial write" {
    if (comptime builtin.os.tag != .macos) return error.SkipZigTest;
    var host: cua_host.Host = .init(testing.allocator);
    defer host.deinit();
    var server: server_mod.Server = .{ .gpa = testing.allocator, .hub = &host.hub };
    defer server.deinit();
    const peer = try Peer.connect(&server);
    defer _ = std.c.close(peer.fd);
    // A per-send DONTWAIT flag alone can still leave a partial macOS
    // write waiting for the entire send timeout. Check the descriptor
    // itself without depending on timing or scheduling load.
    const connection = server.conns.get(peer.id) orelse return error.MissingConnection;
    const flags = std.c.fcntl(connection.fd, std.c.F.GETFL);
    try testing.expect(flags >= 0);
    const options: std.c.O = @bitCast(flags);
    try testing.expect(options.NONBLOCK);
}

test "cua queue a stalled reader cannot block another client or lose partial replies" {
    if (comptime builtin.os.tag != .macos) return error.SkipZigTest;
    var host: cua_host.Host = .init(testing.allocator);
    defer host.deinit();
    var server: server_mod.Server = .{ .gpa = testing.allocator, .hub = &host.hub };
    defer server.deinit();
    const first = try Peer.connect(&server);
    defer _ = std.c.close(first.fd);
    const second = try Peer.connect(&server);
    defer _ = std.c.close(second.fd);
    const line = try testing.allocator.alloc(u8, 128 << 10);
    defer testing.allocator.free(line);
    for (line, 0..) |*b, i| b.* = @intCast('A' + i % 23);
    const expected = try std.mem.concat(testing.allocator, u8, &.{ line, "\nnext\n" });
    defer testing.allocator.free(expected);
    const sink = server.sink();
    sink.send(sink.ptr, first.id, line);
    @memset(line, 'x'); // The caller owns and may reuse the reply buffer.
    sink.send(sink.ptr, first.id, "next");
    try testing.expectEqual(2, server.clients());
    try second.checkResponsive(sink);

    try first.expectReply(expected);
    try testing.expectEqual(2, server.clients());
}

test "cua queue turn handshake stays between earlier and later replies" {
    if (comptime builtin.os.tag != .macos) return error.SkipZigTest;
    var host: cua_host.Host = .init(testing.allocator);
    defer host.deinit();
    var server: server_mod.Server = .{ .gpa = testing.allocator, .hub = &host.hub };
    defer server.deinit();
    const peer = try Peer.connect(&server);
    defer _ = std.c.close(peer.fd);
    const line = try testing.allocator.alloc(u8, 64 << 10);
    defer testing.allocator.free(line);
    @memset(line, 'a');
    const sink = server.sink();
    sink.send(sink.ptr, peer.id, line);
    const hello = turn_input.hello ++ "\n";
    try testing.expectEqual(@as(isize, hello.len), std.c.send(peer.fd, hello.ptr, hello.len, std.c.MSG.NOSIGNAL));
    for (0..1000) |_| {
        @import("nanoui").runFor(0.001);
        const conn = server.conns.get(peer.id) orelse return error.DroppedHandshake;
        if (conn.turn_scoped) break;
    } else return error.TurnScopeTimeout;
    sink.send(sink.ptr, peer.id, "");
    sink.send(sink.ptr, peer.id, "مرحبا");
    const expected = try std.mem.concat(testing.allocator, u8, &.{ line, "\n", turn_input.ack, "\nمرحبا\n" });
    defer testing.allocator.free(expected);
    try peer.expectReply(expected);
    try peer.checkResponsive(sink);
}

test "cua queue overflow disconnects only the stalled client" {
    if (comptime builtin.os.tag != .macos) return error.SkipZigTest;
    var host: cua_host.Host = .init(testing.allocator);
    defer host.deinit();
    var server: server_mod.Server = .{ .gpa = testing.allocator, .hub = &host.hub };
    defer server.deinit();
    const first = try Peer.connect(&server);
    defer _ = std.c.close(first.fd);
    const second = try Peer.connect(&server);
    defer _ = std.c.close(second.fd);
    host.setInput(true);
    host.hub.policy.admit(.click, first.id);
    const line = try testing.allocator.alloc(u8, 1 << 20);
    defer testing.allocator.free(line);
    @memset(line, 'A');
    const sink = server.sink();
    sink.send(sink.ptr, first.id, line);
    try testing.expectEqual(2, server.clients());
    for (0..32) |_| {
        sink.send(sink.ptr, first.id, line);
        if (server.clients() == 1) break;
    }
    try testing.expectEqual(1, server.clients());
    try testing.expectEqual(0, host.hub.policy.actor());
    try testing.expect(!host.hub.policy.allow_input);
    try second.checkResponsive(sink);
}

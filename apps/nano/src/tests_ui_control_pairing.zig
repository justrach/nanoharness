//! Devices settings against the engine's headless scene RPC transport.
const std = @import("std");
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const settings = @import("view_settings.zig");

fn open(h: *Harness, scene: []const u8) !void {
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, scene, .{});
    h.a.engine.state = .connected;
    h.a.settings.setSection(.devices);
    settings.open(&h.a);
    // Tall enough for every card under the device list.
    h.t.resize(1200, 1400);
    h.t.settle(0.2);
}

fn same(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn callCount(h: *const Harness, method: []const u8) !usize {
    var n: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const p = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer p.deinit();
        if (same(p.value.object.get("method").?.string, method)) n += 1;
    }
    return n;
}

fn expectCall(h: *const Harness, method: []const u8, params: []const u8) !void {
    for (h.a.engine.sent.items) |frame| {
        const p = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer p.deinit();
        if (!same(p.value.object.get("method").?.string, method)) continue;
        const serialized = try std.json.Stringify.valueAlloc(testing.allocator, p.value.object.get("params").?, .{});
        defer testing.allocator.free(serialized);
        if (same(params, serialized)) return;
    }
    return error.MissingLocalPairingCall;
}

fn deliverLast(h: *Harness, method: []const u8) !void {
    var index = h.a.engine.sent.items.len;
    const id = while (index > 0) {
        index -= 1;
        const p = try std.json.parseFromSlice(std.json.Value, testing.allocator, h.a.engine.sent.items[index], .{});
        defer p.deinit();
        if (same(p.value.object.get("method").?.string, method)) break p.value.object.get("id").?.integer;
    } else return error.MissingLocalPairingCall;
    for (h.a.engine.held.items, 0..) |frame, i| {
        const p = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer p.deinit();
        if (p.value.object.get("id").?.integer != id) continue;
        const owned = h.a.engine.held.orderedRemove(i);
        defer testing.allocator.free(owned);
        try h.a.engine.mux.dispatch(owned);
        return;
    }
    return error.MissingHeldPairingReply;
}

fn capture(h: *Harness, phase: []const u8) !void {
    const dir = std.c.getenv("NANO_SETTINGS_PAIRING_SNAP_DIR") orelse return;
    for ([_]bool{ false, true }) |full| {
        h.a.view.full_screen = full;
        h.t.moveTo(3, h.t.size.h - 3);
        h.t.settle(0.1);
        var buf: [1024]u8 = undefined;
        try h.t.screenshot(try std.fmt.bufPrint(&buf, "{s}/devices-{s}-{s}-{s}.png", .{
            std.mem.span(dir), phase, if (h.a.dark orelse false) "dark" else "light", if (full) "fullscreen" else "windowed",
        }));
    }
    h.a.view.full_screen = false;
    h.t.settle(0.1);
}

const idle =
    \\{"pairingId":null,"candidate":null,"pairedDevices":[]}
;
const waiting =
    \\{"pairingId":"invite-a","candidate":null,"pairedDevices":[]}
;
const key = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=";
const compare =
    \\{"pairingId":"invite-a","candidate":{"deviceId":"phone-synthetic","publicKey":"
++ key ++
    \\","code":"348f-12ac-490a"},"pairedDevices":[]}
;
const paired =
    \\{"pairingId":null,"candidate":null,"pairedDevices":[{"deviceId":"phone-synthetic","publicKey":"
++ key ++
    \\"}]}
;
const replacement =
    \\{"pairingId":"invite-a","candidate":{"deviceId":"phone-synthetic","publicKey":"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=","code":"565a-0b4a-fcbb"},"pairedDevices":[]}
;
const control =
    \\"GetRemoteControl":{"enabled":true},"GetRemoteApprovals":{"items":[]},
;

// Stop on the first comparison. Waiting a fixed 1.2s can consume the
// *next* scripted reply (replacement, expiry, error) before the test acts.
fn awaitComparison(h: *Harness) void {
    const deadline = h.t.time + 1.2;
    while (h.t.time < deadline and !h.t.hasText("Confirm matching code")) h.t.frame();
}

test "direct control pairing hides controls on older local engines (offscreen before)" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        try open(&h, "{" ++ control ++
            \\"GetControlPairing":{"$err":"unknown method: GetControlPairing"}}
        );
        try testing.expect(h.t.hasText("Allow remote control"));
        try testing.expect(!h.t.hasText("Pair a device"));
        try capture(&h, "before");
    }
}

test "direct control pairing compares and confirms the exact displayed key without granting permission" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        try open(&h, "{" ++ control ++
            \\"GetControlPairing":{"$seq":[
        ++ idle ++ "," ++ compare ++ "," ++ paired ++ "," ++ idle ++ "]}," ++
            \\"BeginControlPairing":
        ++ waiting ++
            \\,"ConfirmControlPairing":{"ok":true},"RevokeControlPairing":{"ok":true}}
        );
        try testing.expect(h.t.hasText("Pair a device"));
        try capture(&h, "entry");
        h.t.advance(2);
        try testing.expectEqual(@as(usize, 1), try callCount(&h, "GetControlPairing"));
        try h.t.clickText("Pair a device");
        h.t.settle(0.1);
        try expectCall(&h, "BeginControlPairing", "{}");
        try testing.expect(h.t.hasText("Waiting for your device…"));
        try testing.expect(!h.t.hasText("Confirm matching code"));
        awaitComparison(&h);
        try testing.expect(h.t.hasText("348f-12ac-490a"));
        try testing.expect(h.t.containsText("same code"));
        try testing.expect(!h.t.hasText("Approve remote action"));
        try capture(&h, "after");
        try h.t.clickText("Confirm matching code");
        h.t.settle(0.2);
        try expectCall(&h, "ConfirmControlPairing",
            \\{"pairingId":"invite-a","deviceId":"phone-synthetic","publicKey":"
        ++ key ++
            \\","code":"348f-12ac-490a"}
        );
        try testing.expect(h.t.hasText("Paired keys"));
        try testing.expect(!h.t.hasText("Approve remote action"));
        try testing.expectEqual(@as(usize, 0), try callCount(&h, "ApproveRemoteAction"));
        try testing.expectEqual(@as(usize, 0), try callCount(&h, "SetRemoteControl"));
        try testing.expect(!h.t.hasText("348f-12ac-490a"));
        try h.t.clickText("Remove pairing");
        try testing.expectEqual(@as(usize, 0), try callCount(&h, "RevokeControlPairing"));
        try h.t.clickText("Remove paired key");
        h.t.settle(0.2);
        try expectCall(&h, "RevokeControlPairing",
            \\{"deviceId":"phone-synthetic","publicKey":"
        ++ key ++
            \\"}
        );
        try testing.expect(!h.t.hasText("Paired keys"));
    }
}

test "direct control pairing refuses approvals from legacy caller labels but preserves chat2 consent" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h,
        \\{"GetControlPairing":{"$err":"unknown method: GetControlPairing"},"GetRemoteControl":{"enabled":true},
        \\ "GetRemoteApprovals":{"items":[{"id":"legacy","kind":"rpc","deviceId":"phone-synthetic","summary":"Legacy labeled action"},
        \\ {"id":"command","kind":"command","deviceId":"phone-synthetic","summary":"Chat2 command"}]}}
    );
    try testing.expect(!h.t.hasText("Legacy labeled action"));
    try testing.expect(h.t.hasText("Chat2 command"));
    try testing.expect(h.t.hasText("Allow once"));
    try testing.expect(h.t.hasText("Always allow"));
}

test "direct control pairing does not confirm a replacement during the old code's press" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h, "{" ++ control ++
        \\"GetControlPairing":{"$seq":[
    ++ idle ++ "," ++ compare ++ "," ++ replacement ++ "]}," ++
        \\"BeginControlPairing":
    ++ waiting ++ "}");
    try h.t.clickText("Pair a device");
    awaitComparison(&h);
    try testing.expect(h.t.hasText("348f-12ac-490a"));
    const button = h.t.findText("Confirm matching code") orelse return error.MissingCompareButton;
    h.t.down(button.x + button.w / 2, button.y + button.h / 2);
    h.a.engine.hold = true;
    h.t.advance(1.1);
    try deliverLast(&h, "GetControlPairing");
    h.t.frame();
    h.t.up();
    try testing.expect(h.t.hasText("565a-0b4a-fcbb"));
    try testing.expectEqual(@as(usize, 0), try callCount(&h, "ConfirmControlPairing"));
    try h.t.clickText("Confirm matching code");
    try expectCall(&h, "ConfirmControlPairing",
        \\{"pairingId":"invite-a","deviceId":"phone-synthetic","publicKey":"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=","code":"565a-0b4a-fcbb"}
    );
}

test "direct control pairing ignores a late candidate after Cancel and stops polling" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h, "{" ++ control ++
        \\"GetControlPairing":{"$seq":[
    ++ idle ++ "," ++ compare ++ "," ++ idle ++ "]}," ++
        \\"BeginControlPairing":
    ++ waiting ++
        \\,"CancelControlPairing":{"ok":true}}
    );
    try h.t.clickText("Pair a device");
    h.t.advance(0.05);
    try testing.expect(h.t.hasText("Waiting for your device…"));
    h.a.engine.hold = true;
    h.t.advance(1.1); // The poll found a candidate; its reply hasn't been delivered.
    try h.t.clickText("Cancel pairing");
    try expectCall(&h, "CancelControlPairing", "{\"pairingId\":\"invite-a\"}");
    try deliverLast(&h, "CancelControlPairing");
    try deliverLast(&h, "GetControlPairing");
    h.a.engine.hold = false;
    h.t.advance(2);
    try testing.expectEqual(@as(usize, 3), try callCount(&h, "GetControlPairing"));
    try testing.expect(h.t.hasText("Pair a device"));
    try testing.expect(!h.t.hasText("348f-12ac-490a"));
    try testing.expect(!h.t.hasText("Confirm matching code"));
}

test "direct control pairing retains refusal and expiry and never retries a mutation" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h, "{" ++ control ++
        \\"GetControlPairing":{"$seq":[
    ++ idle ++ "," ++ compare ++ "," ++ idle ++ "]}," ++
        \\"BeginControlPairing":
    ++ waiting ++
        \\,"ConfirmControlPairing":{"$err":"Synthetic invitation expired."}}
    );
    try h.t.clickText("Pair a device");
    awaitComparison(&h);
    try h.t.clickText("Confirm matching code");
    h.t.advance(2);
    try testing.expect(h.t.containsText("Couldn't confirm pairing: Synthetic invitation expired."));
    try testing.expect(h.t.containsText("pairing invitation expired or ended"));
    try testing.expect(h.t.hasText("Pair a device"));
    try testing.expect(!h.t.hasText("Confirm matching code"));
    try testing.expect(!h.t.hasText("Paired keys"));
    try testing.expect(!h.t.hasText("Approve remote action"));
    try testing.expectEqual(@as(usize, 1), try callCount(&h, "ConfirmControlPairing"));
    try testing.expectEqual(@as(usize, 3), try callCount(&h, "GetControlPairing"));
}

test "direct control pairing hides a stale code on status failure and recovers on retry" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h, "{" ++ control ++
        \\"GetControlPairing":{"$seq":[
    ++ idle ++ "," ++ compare ++
        \\,{"$err":"Synthetic status temporarily unavailable"},
    ++ compare ++ "]}," ++
        \\"BeginControlPairing":
    ++ waiting ++ "}");
    try h.t.clickText("Pair a device");
    awaitComparison(&h);
    try testing.expect(h.t.hasText("Confirm matching code"));
    h.t.advance(1.1);
    try testing.expect(h.t.containsText("Synthetic status temporarily unavailable"));
    try testing.expect(!h.t.hasText("348f-12ac-490a"));
    try testing.expect(!h.t.hasText("Confirm matching code"));
    try testing.expect(h.t.hasText("Cancel pairing"));
    try h.t.clickText("Retry pairing status");
    h.t.advance(0.2);
    try testing.expect(h.t.hasText("348f-12ac-490a"));
    try testing.expect(h.t.hasText("Confirm matching code"));
    try testing.expect(!h.t.hasText("Retry pairing status"));
    try testing.expectEqual(@as(usize, 1), try callCount(&h, "BeginControlPairing"));
    try testing.expectEqual(@as(usize, 0), try callCount(&h, "ConfirmControlPairing"));
}

test "direct control pairing sends a peer offer from local IPC and confirms only on the selected host" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const devices = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"local","name":"Studio","platform":"macos"},{"id":"remote","name":"Build box","platform":"macos"}]
    , .{});
    defer devices.deinit();
    try h.a.devices.replace(devices.value);
    // An offer goes to a computer that's online.
    h.a.devices.items[1].last_seen_ms = h.a.nowMs();
    try open(&h, "{" ++ control ++
        \\"GetControlPairing":
    ++ idle ++
        \\,"OfferControlPairingToPeer":{"code":"c1a3-005b-97ef"}}
    );
    h.t.scroll(920, 640, -500);
    h.t.advance(0.2);
    try h.t.clickText("Send pairing offer");
    h.t.advance(0.2);
    try expectCall(&h, "OfferControlPairingToPeer", "{\"targetDeviceId\":\"remote\"}");
    try testing.expect(h.t.hasText("Compare on Build box"));
    try testing.expect(h.t.hasText("c1a3-005b-97ef"));
    try testing.expect(!h.t.hasText("Confirm matching code"));
    try testing.expect(!h.t.hasText("Paired keys"));
    try testing.expectEqual(@as(usize, 0), try callCount(&h, "BeginControlPairing"));
    try testing.expectEqual(@as(usize, 0), try callCount(&h, "ConfirmControlPairing"));
    h.t.scroll(920, 640, -500);
    h.t.advance(0.2);
    try h.t.clickText("Close pairing offer");
    h.t.advance(0.1);
    try testing.expect(!h.t.hasText("c1a3-005b-97ef"));
}

test "direct control pairing links match the phone's shared vectors" {
    const link = @import("view_settings_control_pairing.zig").pairingLink;
    const dir = @import("parity_options").vectors_dir;
    const Valid = struct { host: []const u8, invite: []const u8, url: []const u8 };
    const Cases = struct { links: []const Valid, invalidIds: []const []const u8 };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try std.fs.path.join(a, &.{ dir, "pairing-links.json" });
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(1 << 20));
    const cases = try std.json.parseFromSliceLeaky(Cases, a, bytes, .{ .ignore_unknown_fields = true });
    var buf: [160]u8 = undefined;
    for (cases.links) |v| {
        try testing.expectEqualStrings(v.url, link(&buf, v.host, v.invite) orelse return error.MissingPairingLink);
        try testing.expect(link(buf[0 .. v.url.len - 1], v.host, v.invite) == null);
    }
    for (cases.invalidIds) |id| {
        try testing.expect(link(&buf, id, "one") == null);
        try testing.expect(link(&buf, "fixture", id) == null);
    }
}

test "direct control pairing copies only a live invitation (light)" {
    try checkInvitation(false);
}

test "direct control pairing copies only a live invitation (dark)" {
    try checkInvitation(true);
}

fn checkInvitation(dark: bool) !void {
    var h: Harness = undefined;
    try h.init(dark);
    defer h.deinit();
    try open(&h, "{" ++ control ++
        \\"GetControlPairing":{"$seq":[
    ++ idle ++ "," ++ waiting ++ "]}," ++
        \\"BeginControlPairing":
    ++ waiting ++ "}");
    try testing.expect(!h.t.hasText("Copy pairing link"));
    try h.t.clickText("Pair a device");
    h.t.advance(0.1);
    try capture(&h, "invitation");
    try testing.expect(h.t.containsText("Pair a device"));
    try testing.expect(h.t.containsText("Scan"));
    try h.t.clickText("Copy pairing link");
    try testing.expectEqualStrings("harness://pair?host=local&invite=invite-a", h.t.clipboard.items);
    try testing.expectEqual(@as(usize, 1), try callCount(&h, "BeginControlPairing"));
    try testing.expectEqual(@as(usize, 0), try callCount(&h, "ConfirmControlPairing"));
    try testing.expectEqual(@as(usize, 0), try callCount(&h, "SetRemoteControl"));
}

test "direct control pairing detects offers at least five times faster than the comparison refresh" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try open(&h, "{" ++ control ++
        \\"GetControlPairing":{"$seq":[
    ++ idle ++ "," ++ compare ++ "," ++ idle ++ "]}," ++
        \\"BeginControlPairing":
    ++ waiting ++ "}");
    try h.t.clickText("Pair a device");
    h.t.frame();
    try testing.expect(h.t.hasText("Waiting for your device…"));
    const start = h.t.time;
    awaitComparison(&h);
    const displayed = h.t.time;
    try testing.expect(h.t.hasText("348f-12ac-490a"));
    try testing.expect(!h.t.hasText("Copy pairing link"));
    while (h.t.time < displayed + 1.2 and h.t.hasText("348f-12ac-490a")) h.t.frame();
    const refresh = h.t.time - displayed;
    try testing.expect(refresh >= 0.98 and refresh < 1.1);
    try testing.expect(h.t.hasText("Pair a device"));
    try testing.expect(!h.t.hasText("Copy pairing link"));
    try testing.expectEqual(@as(usize, 3), try callCount(&h, "GetControlPairing"));
    const wait = displayed - start;
    if (wait * 5 > refresh) std.debug.print("offer {d:.0} ms, comparison {d:.0} ms\n", .{ wait * 1000, refresh * 1000 });
    try testing.expect(wait * 5 <= refresh);
}

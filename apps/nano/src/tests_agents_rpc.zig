//! Synthetic replies through the real settings handlers and RPC mux.
const std = @import("std");
const testing = std.testing;
const App = @import("app.zig").App;
const page = @import("view_settings_agents.zig");
const Client = @import("ws.zig").Client;

fn scene(a: *App, replies: []const u8) !void {
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, a.gpa, replies, .{});
}

fn deliver(a: *App, index: usize) !void {
    const frame = a.engine.queued.orderedRemove(index);
    defer a.gpa.free(frame);
    try a.engine.mux.dispatch(frame);
}

test "agents rpc late remote toggle preserves the local settings and composer catalogs" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a,
        \\{"SetHarnessEnabled":{"$seq":[[{"id":"codex","name":"Remote"}],[{"id":"graff","name":"Local"}]]}}
    );
    page.setTarget(&a, "synthetic-remote");
    page.setEnabled(&a, .codex, true);
    page.setTarget(&a, null);
    page.setEnabled(&a, .graff, true);
    try deliver(&a, 1);
    try deliver(&a, 0);
    try testing.expectEqual(@as(usize, 1), a.harnesses.items.len);
    try testing.expectEqualStrings("Local", a.harnesses.items[0].name);
    try testing.expectEqual(@as(usize, 1), a.view.agents.descriptors().len);
    try testing.expectEqualStrings("Local", a.view.agents.descriptors()[0].name);
}

test "agents rpc late toggle error cannot follow a device switch even after switching back" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a,
        \\{"SetHarnessEnabled":{"$seq":[{"$err":"Earlier failure"},{"$err":"Current failure"}]}}
    );
    page.setEnabled(&a, .codex, true);
    page.setTarget(&a, "synthetic-remote");
    page.setTarget(&a, null);
    try deliver(&a, 0);
    try testing.expectEqualStrings("", a.view.agents.err.items);
    page.setEnabled(&a, .codex, true);
    try deliver(&a, 0);
    try testing.expectEqualStrings("Current failure", a.view.agents.err.items);
}

test "agents rpc late cancellation cannot report an error on another install" {
    for ([_]bool{ false, true }) |switch_device| {
        var a: App = .init(testing.allocator, testing.io, 1);
        defer a.deinit();
        try scene(&a,
            \\{"InstallHarness":[],"CancelInstall":{"$seq":[{"$err":"Earlier failure"},{"$err":"Current failure"}]}}
        );
        page.install(&a, .codex, false);
        page.cancelInstall(&a);
        if (switch_device) page.setTarget(&a, "synthetic-remote");
        try deliver(&a, 0);
        page.install(&a, .codex, false);
        try deliver(&a, 0);
        try testing.expectEqualStrings("", a.view.agents.err.items);
        try testing.expect(a.view.agents.installing == .codex);
        page.cancelInstall(&a);
        try deliver(&a, 1);
        try testing.expectEqualStrings("Cancellation failed — Current failure", a.view.agents.err.items);
    }
}

fn expectCatalog(a: *const App, name: []const u8) !void {
    try testing.expectEqual(@as(usize, 1), a.harnesses.items.len);
    try testing.expectEqualStrings(name, a.harnesses.items[0].name);
    try testing.expectEqual(@as(usize, 1), a.view.agents.descriptors().len);
    try testing.expectEqualStrings(name, a.view.agents.descriptors()[0].name);
}

test "agents rpc a rejected toggle preserves another accepted toggle in either order" {
    for ([_]usize{ 0, 1 }) |first| {
        var a: App = .init(testing.allocator, testing.io, 1);
        defer a.deinit();
        try scene(&a,
            \\{"SetHarnessEnabled":{"$seq":[[{"id":"codex","name":"محرر"}],{"$err":"Graff unavailable"}]}}
        );
        page.setEnabled(&a, .codex, true);
        page.setEnabled(&a, .graff, true);
        try deliver(&a, first);
        try deliver(&a, 0);
        try expectCatalog(&a, "محرر");
        try testing.expectEqualStrings("Graff unavailable", a.view.agents.err.items);
    }
}

test "agents rpc two accepted toggles keep the newest catalog in either order" {
    for ([_]usize{ 0, 1 }) |first| {
        var a: App = .init(testing.allocator, testing.io, 1);
        defer a.deinit();
        try scene(&a,
            \\{"SetHarnessEnabled":{"$seq":[[{"id":"codex","name":"Earlier"}],[{"id":"graff","name":"Latest"}]]}}
        );
        page.setEnabled(&a, .codex, true);
        page.setEnabled(&a, .graff, true);
        try deliver(&a, first);
        try deliver(&a, 0);
        try expectCatalog(&a, "Latest");
        try testing.expectEqualStrings("", a.view.agents.err.items);
    }
}

test "agents rpc previous device catalog is ignored even without a new toggle" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a,
        \\{"SetHarnessEnabled":[{"id":"codex","name":"Remote"}]}
    );
    page.setTarget(&a, "synthetic-remote");
    page.setEnabled(&a, .codex, true);
    page.setTarget(&a, null);
    try deliver(&a, 0);
    try testing.expectEqual(@as(usize, 0), a.harnesses.items.len);
    try testing.expectEqual(@as(usize, 0), a.view.agents.descriptors().len);
    try testing.expect(a.view.agents.phase == .idle);
}

/// An empty fixed writer fails on the first WebSocket frame. The mux has
/// already assigned a nonzero id when Engine.call reports the write failure.
fn failWrites(a: *App, c: *Client) void {
    c.* = .{ .io = testing.io, .stream = undefined, .rd = undefined, .wr = undefined };
    c.wr.interface = .fixed(&.{});
    a.engine.state = .connected;
    a.engine.client = c;
}

test "agents rpc synchronous write failure ends loading and reports why" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    var c: Client = undefined;
    failWrites(&a, &c);
    page.load(&a);
    const p = &a.view.agents;
    try testing.expect(a.engine.mux.next_id > 1);
    try testing.expectEqual(@as(usize, 0), a.engine.mux.pending.count());
    try testing.expect(p.phase == .failed);
    try testing.expect(p.list_call == null);
    try testing.expect(std.mem.indexOf(u8, p.failure.items, "send failed") != null);
    try testing.expect(p.titles == .failed and p.draft == .failed and p.compact == .failed and p.autonomy == .failed);
}

test "agents rpc synchronous write failure releases saving without replacing the confirmed value" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    var c: Client = undefined;
    failWrites(&a, &c);
    page.setCompact(&a, 70);
    page.loadCompact(&a, .{ .save = 80 });
    const p = &a.view.agents;
    try testing.expect(!p.compact_saving and p.compact_call == null);
    try testing.expect(p.compact == .ready and p.compact_pct == 70);
    try testing.expect(std.mem.indexOf(u8, p.err.items, "send failed") != null);
    // A disconnected retry takes the id-zero path.
    a.engine.client = null;
    page.loadCompact(&a, .{ .save = 80 });
    try testing.expect(!p.compact_saving and p.compact_call == null);
    try testing.expectEqualStrings("Engine not connected", p.err.items);
}

test "agents rpc failure before mux registration releases the install and permits retry" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a,
        \\{"InstallHarness":[{"id":"codex"}]}
    );
    var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    a.engine.mux.gpa = failing.allocator();
    page.install(&a, .codex, false);
    a.engine.mux.gpa = a.gpa;
    const p = &a.view.agents;
    try testing.expect(failing.has_induced_failure);
    try testing.expect(p.installing == null and p.install_call == null);
    try testing.expect(std.mem.startsWith(u8, p.err.items, "Installation failed"));
    page.install(&a, .codex, false);
    try testing.expect(p.installing == .codex);
    try deliver(&a, 0);
    try testing.expect(p.installing == null and p.err.items.len == 0);
    try testing.expect(p.phase == .ready);
}

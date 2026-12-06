//! Settings pages opened before the engine connects load once it does,
//! instead of keeping "Engine not connected". Synthetic replies only.
const std = @import("std");
const testing = std.testing;
const App = @import("app.zig").App;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const settings_view = @import("view_settings.zig");

/// Opens `section` with no engine, then connects one that answers `replies`.
fn openOfflineThenConnect(h: *Harness, section: @import("settings.zig").Section, replies: []const u8) !void {
    if (h.a.engine.scene) |*old| old.deinit();
    h.a.engine.scene = null;
    h.a.engine.state = .connecting;
    h.a.settings.section = section;
    settings_view.open(&h.a);
    h.t.advance(0.2);
    try testing.expect(h.t.containsText("Engine not connected"));
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, replies, .{});
    h.a.engine.state = .connected;
    App.stateChanged(&h.a, .connected);
    h.t.advance(0.3);
}

test "perceived speed: only a failed page starts over when the engine connects" {
    const usage = @import("view_settings_usage.zig");
    try testing.expectEqual(usage.Phase.idle, usage.phaseOnConnect(.failed));
    try testing.expectEqual(usage.Phase.ready, usage.phaseOnConnect(.ready));
    try testing.expectEqual(usage.Phase.loading, usage.phaseOnConnect(.loading));
    try testing.expectEqual(usage.Phase.idle, usage.phaseOnConnect(.idle));
}

test "perceived speed: Usage opened offline loads once the engine connects" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try openOfflineThenConnect(&h, .usage,
        \\{"LocalTokenUsage":{"periodStart":"2026-11-01","asOf":"2026-11-23","partial":false,"rows":[
        \\ {"runtime":"Harness","model":"sample-reconnect-model","inputTokens":1200,"outputTokens":300}]}}
    );
    try testing.expect(h.a.view.usage.phase == .ready);
    try testing.expect(h.t.containsText("sample-reconnect-model (CodeGraff)"));
    try testing.expect(!h.t.containsText("Engine not connected"));
}

test "perceived speed: Accounts opened offline loads once the engine connects" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try openOfflineThenConnect(&h, .agents,
        \\{"ListAgentAccounts":{"accounts":[{"id":"synthetic-account","harness":"codex","email":"person@example.invalid","active":true}]},
        \\ "CodegraffUsage":null,"CodegraffJobs":null,"ListGraffLogins":[]}
    );
    try testing.expect(h.a.view.accounts.snapshot.phase == .ready);
    try testing.expect(h.t.containsText("person@example.invalid"));
}

test "perceived speed: MCP servers opened offline load once the engine connects" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try openOfflineThenConnect(&h, .mcp,
        \\{"ListMcpServers":[{"name":"synthetic-reconnect-tools","state":"ready","toolCount":0,"tools":[]}]}
    );
    try testing.expect(h.t.containsText("synthetic-reconnect-tools"));
    try testing.expect(!h.t.containsText("Engine not connected"));
}

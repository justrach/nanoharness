//! Local Usage Settings: synthetic data only; no host records, provider calls
//! or screenshots of personal activity.
const std = @import("std");
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const view = @import("view_settings.zig");
const Section = @import("settings.zig").Section;
const catalog = @import("settings_catalog.zig");

fn fixture(h: *Harness) !void {
    try scene(&h.a);
}

fn scene(a: *@import("app.zig").App) !void {
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"LocalTokenUsage":{"periodStart":"2026-11-01","asOf":"2026-11-23T01:02:03.456789+08:00","partial":false,"rows":[
        \\ {"runtime":"Harness","model":"sample-model-a","inputTokens":1200000,"outputTokens":320000},
        \\ {"runtime":"Harness","model":"sample-model-b","inputTokens":620000,"outputTokens":80000},
        \\ {"runtime":"Harness","model":"sample-model-c","inputTokens":450000,"outputTokens":50000},
        \\ {"runtime":"Harness","model":"sample-model-d","inputTokens":260000,"outputTokens":40000},
        \\ {"runtime":"AGY","model":"sample-model-e","inputTokens":180000,"outputTokens":20000},
        \\ {"runtime":"Harness","model":"sample-model-f","inputTokens":120000,"outputTokens":30000},
        \\ {"runtime":"Codex","model":"sample-model-a","inputTokens":50000,"outputTokens":20000},
        \\ {"runtime":"Codex","model":"sample-model-g","inputTokens":34,"outputTokens":1},
        \\ {"runtime":"AGY","model":"sample-model-h","inputTokens":50000,"outputTokens":10000}]}}
    , .{});
    a.engine.state = .connected;
}

fn screenshot(h: *Harness, filename: []const u8) !void {
    const dir = std.c.getenv("NANO_SETTINGS_SNAP_DIR") orelse return;
    var path: [1024]u8 = undefined;
    try h.t.screenshot(try std.fmt.bufPrint(&path, "{s}/{s}.png", .{ std.mem.span(dir), filename }));
}

test "settings usage discovers and renders local tokens by runtime in both themes" {
    for ([_]bool{ true, false }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        try fixture(&h);
        view.open(&h.a);
        h.a.settings.setSection(.appearance);
        h.t.settle(0.2);
        h.t.typeText("token counts");
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("Usage"));
        try h.t.clickText("Usage");
        h.t.settle(0.2);
        try testing.expectEqual(Section.usage, h.a.settings.section);
        var row_visible = false;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.indexOf(u8, tx.str, "sample-model-a (CodeGraff)") != null) {
                row_visible = node.rect.x >= 0 and node.rect.y >= 0 and
                    node.rect.x + node.rect.w <= 1200 and node.rect.y + node.rect.h <= 780 and node.rect.w > 0;
            },
            else => {},
        };
        try testing.expect(row_visible);
        try testing.expect(h.t.containsText("sample-model-a (CodeGraff)"));
        try testing.expect(h.t.containsText("sample-model-a (Codex)"));
        try testing.expect(h.t.containsText("sample-model-b (CodeGraff)"));
        try testing.expect(h.t.containsText("sample-model-e (AGY)"));
        try testing.expect(h.t.hasText("Nov 1, 2026 – Nov 23, 2026"));
        try testing.expect(!h.t.containsText("T01:02:03"));
        try testing.expect(h.t.containsText("Other models · 150.0K"));
        try testing.expect(h.t.containsText("Other Codex models · 35 · <0.1%"));
        try testing.expect(h.t.containsText("Other AGY models · 60.0K"));
        try testing.expect(!h.t.containsText("Input 1.2M"));
        try testing.expect(h.t.containsText("This device · Recorded input + output · Not billing."));
        try testing.expect(!h.a.view.usage.partial);
        if (dark) try screenshot(&h, "usage-after-dark") else try screenshot(&h, "usage-after-light");
        try h.t.clickText("Show input and output by model");
        h.t.settle(0.1);
        try testing.expect(h.t.containsText("Input 1.2M"));
        try testing.expect(h.t.containsText("Output 320.0K"));
        try testing.expect(h.t.containsText("sample-model-g (Codex)"));
        try h.t.clickText("Hide input and output by model");
        h.t.settle(0.1);
        try testing.expect(!h.t.containsText("sample-model-g (Codex)"));
        try h.t.clickText("Refresh");
        h.t.settle(0.2);
        try testing.expect(h.t.containsText("sample-model-a (Codex)"));
        h.t.resize(760, 660);
        h.t.settle(0.1);
        try testing.expect(h.t.containsText("sample-model-a (Codex)"));
    }
}

test "settings usage labels partial sources and keeps empty-month copy explicit" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"LocalTokenUsage":{"periodStart":"Nov 1, 2026","asOf":"Nov 22, 2026","partial":true,"rows":[]}}
    , .{});
    h.a.engine.state = .connected;
    h.a.settings.setSection(.usage);
    view.open(&h.a);
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("No recorded model usage for this month yet."));
    try testing.expect(h.t.hasText("Some local sources were unavailable or had unsupported records; totals may be partial."));
}

test "perceived speed: refreshing usage keeps the last chart on screen" {
    const App = @import("app.zig").App;
    const ui = @import("nanoui").ui;
    const usage = @import("view_settings_usage.zig");
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    try scene(&a);
    // The page alone, so replies land only when the test pumps them.
    const Page = struct {
        fn view(app: *App, c: *ui.Context) void {
            usage.pageView(c, app, @import("theme.zig").colors(true));
        }
    };
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, Page.view), .{ .width = 900, .height = 900, .dark = true });
    defer t.deinit();
    t.frame();
    try testing.expect(t.containsText("Reading this device"));
    _ = a.engine.pump();
    t.frame();
    try testing.expect(t.containsText("Recorded tokens by model"));
    // Refresh: until the new reply lands, the last chart stays.
    usage.load(&a, true);
    t.frame();
    try testing.expect(t.containsText("Recorded tokens by model"));
    try testing.expect(t.containsText("sample-model-a (CodeGraff)"));
    try testing.expect(!t.containsText("Reading this device"));
    try testing.expect(t.containsText("Refreshing"));
    _ = a.engine.pump();
    t.frame();
    try testing.expect(t.containsText("Recorded tokens by model"));
    try testing.expect(!t.containsText("Refreshing"));
    // The rule: only a first load shows the loading line.
    try testing.expectEqual(usage.Phase.ready, usage.shownPhase(.loading, true));
    try testing.expectEqual(usage.Phase.loading, usage.shownPhase(.loading, false));
    try testing.expectEqual(usage.Phase.failed, usage.shownPhase(.failed, true));
}

test "settings usage search matches local runtime and token-count terms" {
    try testing.expect(catalog.matches(.usage, "local usage"));
    try testing.expect(catalog.matches(.usage, "Codex token counts"));
    try testing.expect(!catalog.matches(.appearance, "Codex token counts"));
}

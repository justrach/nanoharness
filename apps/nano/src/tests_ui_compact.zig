//! Compact transcript mode and the final answer's divider, on a synthetic
//! turn: no engine, account or saved chats.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, compact: bool) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = true;
        h.a.settings.set(.transcript_compact_mode, compact);
        h.a.openChat("synthetic-compact", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 900, .dark = true });
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, turn, .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
        h.t.settle(1);
    }

    fn apply(h: *Harness, text: []const u8) !void {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
        h.t.settle(1);
        h.t.advance(0.5);
    }

    fn liveLabel(h: *Harness, buf: []u8) []const u8 {
        // Its command has no result yet, so it is running.
        return @import("tools.zig").desktopLabel(buf, h.a.transcript.entries.items[1].parts.items, true);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn snap(h: *Harness, name: []const u8) void {
        const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
        var buf: [1024]u8 = undefined;
        const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
        h.t.screenshot(path) catch {};
    }
};

const turn =
    \\{"reset":[
    \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic fixtures"}]},
    \\ {"id":"a","role":"assistant","status":"complete","durationMs":125400,"parts":[
    \\  {"id":"n","kind":"text","text":"Looking at the synthetic fixtures first."},
    \\  {"id":"r","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"fixtures/synthetic.json"}},
    \\  {"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build test"}},
    \\  {"id":"t","kind":"text","text":"The synthetic fixtures are tidy now."}]}]}
;

test "compact mode folds the turn's work under one Worked-for line and keeps the answer" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.snap("compact-closed");
    try testing.expect(h.t.hasText("Worked for 2m 5s"));
    try testing.expect(h.t.containsText("The synthetic fixtures are tidy now."));
    // The narration and the calls are inside the closed line.
    try testing.expect(!h.t.containsText("Looking at the synthetic fixtures first."));
    try testing.expect(!h.t.containsText("zig build test"));
    // The work line says how long it worked; the divider doesn't repeat it.
    var count: usize = 0;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "Worked for 2m 5s")) {
            count += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), count);
    try testing.expect(!h.t.hasText("Final answer"));

    try h.t.clickText("Worked for 2m 5s");
    h.t.settle(1);
    h.snap("compact-open");
    try testing.expect(h.t.containsText("Looking at the synthetic fixtures first."));
    try testing.expect(h.t.containsText("The synthetic fixtures are tidy now."));
}

test "without compact mode the answer starts under a Worked-for divider" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.snap("detailed");
    try testing.expect(h.t.containsText("Looking at the synthetic fixtures first."));
    try testing.expect(h.t.hasText("Worked for 2m 5s"));
    const label = h.t.findText("Worked for 2m 5s").?;
    const answer = for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.indexOf(u8, tx.str, "tidy now") != null) break n.rect,
        else => {},
    } else return error.MissingAnswer;
    // GPUI: the label, 12 under it the divider, 12 under that the answer.
    try testing.expect(answer.y > label.y + label.h + 20);
}

const live_turn =
    \\{"reset":[
    \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic fixtures"}]},
    \\ {"id":"a","role":"assistant","status":"streaming","parts":[
    \\  {"id":"n","kind":"text","text":"Looking at the synthetic fixtures first."},
    \\  {"id":"r","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"fixtures/synthetic.json"}},
    \\  {"id":"x","kind":"tool","resolved":false,"call":{"kind":"exec","command":"zig build test"}}]}]}
;

test "Nanoui request: live progress stays visible and finished work folds without hiding the reply" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try h.apply(live_turn);
    try testing.expect(h.t.containsText("Looking at the synthetic fixtures first."));
    try testing.expect(!h.t.containsText("The synthetic fixtures are tidy now."));
    h.snap("work-live");
    try h.apply(turn);
    try testing.expect(!h.t.containsText("Looking at the synthetic fixtures first."));
    try testing.expect(h.t.containsText("The synthetic fixtures are tidy now."));
    try testing.expect(h.t.hasText("Worked for 2m 5s"));
    h.snap("work-finished");
    try h.t.clickText("Worked for 2m 5s");
    h.t.advance(0.5);
    try testing.expect(h.t.containsText("Looking at the synthetic fixtures first."));
    try testing.expect(h.t.containsText("The synthetic fixtures are tidy now."));
}

test "Nanoui request: resumed work folds on completion even after a manual reopen" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try h.t.clickText("Worked for 2m 5s");
    h.t.advance(0.5);
    try testing.expect(h.t.containsText("Looking at the synthetic fixtures first."));
    try h.apply(live_turn);
    var buf: [160]u8 = undefined;
    const label = h.liveLabel(&buf);
    try h.t.clickText(label);
    h.t.advance(0.5);
    try testing.expect(!h.t.containsText("Looking at the synthetic fixtures first."));
    try h.t.clickText(label);
    h.t.advance(0.5);
    try testing.expect(h.t.containsText("Looking at the synthetic fixtures first."));
    try h.apply(turn);
    try testing.expect(!h.t.containsText("Looking at the synthetic fixtures first."));
    try testing.expect(h.t.containsText("The synthetic fixtures are tidy now."));
}

const work_only_turn =
    \\{"reset":[
    \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Audit the synthetic module"}]},
    \\ {"id":"a","role":"assistant","status":"complete","durationMs":238000,"parts":[
    \\  {"id":"r","kind":"reasoning","text":"Checking synthetic module outputs"},
    \\  {"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build test"}}]}]}
;

test "compact mode keeps a completed work-only turn open instead of hiding it behind Worked for" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try h.apply(work_only_turn);
    try testing.expect(h.t.hasText("Worked for 3m 58s"));
    try testing.expect(h.t.containsText("Ran 1 command"));
    // Clicking the header still lets the user collapse it manually.
    try h.t.clickText("Worked for 3m 58s");
    h.t.advance(0.5);
    try testing.expect(!h.t.containsText("Ran 1 command"));
}

const interrupted =
    \\{"reset":[{"id":"a","role":"assistant","status":"aborted","parts":[
    \\ {"id":"t","kind":"text","text":"I checked the first two fixtures."}]}]}
;

const interrupted_with_error =
    \\{"reset":[{"id":"a","role":"assistant","status":"aborted","parts":[
    \\ {"id":"e","kind":"error","message":"The test connection closed."}]}]}
;

fn buttons(t: *ui.Tester, label: []const u8) usize {
    var count: usize = 0;
    for (t.ctx.a11y_items.items) |item| count += @intFromBool(std.mem.eql(u8, label, item.label));
    return count;
}

test "journey: an interrupted reply keeps partial text and explains an empty response without duplicating errors" {
    for ([_]bool{ true, false }) |compact| {
        var h: Harness = undefined;
        try h.init(compact);
        defer h.deinit();
        try h.apply(interrupted);
        try testing.expect(h.t.containsText("I checked the first two fixtures."));
        try testing.expect(h.t.hasText("Response interrupted"));
        try testing.expect(!h.t.hasText("Final answer"));
        try testing.expectEqual(0, buttons(&h.t, "Copy answer"));
        try h.apply(
            \\{"reset":[{"id":"a","role":"assistant","status":"aborted","parts":[]}]}
        );
        try testing.expect(h.t.hasText("Response interrupted"));
        try h.apply(interrupted_with_error);
        try testing.expect(h.t.containsText("The test connection closed."));
        try testing.expect(!h.t.hasText("Response interrupted"));
        try h.apply(turn);
        try testing.expect(!h.t.hasText("Response interrupted"));
    }
}

test "journey: hovering a tool or error never offers to copy an empty response" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try h.apply(work_only_turn);
    try h.t.hoverText("Worked for 3m 58s");
    h.t.settle(0.1);
    try testing.expectEqual(0, buttons(&h.t, "Copy"));
    try testing.expectEqual(0, buttons(&h.t, "Copy answer"));
    try h.apply(interrupted_with_error);
    try h.t.hoverText("Error");
    h.t.settle(0.1);
    // The error chip still has its own action for the diagnostic.
    try testing.expectEqual(1, buttons(&h.t, "Copy"));
    try testing.expectEqual(0, buttons(&h.t, "Copy answer"));
}

test "journey: Copy answer is reachable without hovering and excludes pre-tool narration" {
    for ([_]bool{ true, false }) |compact| {
        var h: Harness = undefined;
        try h.init(compact);
        defer h.deinit();
        h.t.moveTo(0, 0);
        h.t.settle(0.1);
        try testing.expectEqual(1, buttons(&h.t, "Copy answer"));
        const rect = for (h.t.ctx.a11y_items.items) |item| {
            if (std.mem.eql(u8, "Copy answer", item.label)) break h.t.ctx.nodes.items[item.node_index].rect;
        } else return error.MissingCopyAnswer;
        try testing.expect(rect.w > 0 and rect.h > 0 and rect.x >= 0 and rect.y >= 0);
        try testing.expect(rect.x + rect.w <= h.t.size.w and rect.y + rect.h <= h.t.size.h);
        h.t.click(rect.x + rect.w / 2, rect.y + rect.h / 2);
        try testing.expectEqualStrings("The synthetic fixtures are tidy now.", h.t.clipboard.items);
        try h.apply(live_turn);
        try testing.expectEqual(0, buttons(&h.t, "Copy answer"));
    }
}

test "journey: invite a follow-up only for a connected chat with a completed answer" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const hint = "Ask a follow-up…";
    try testing.expect(h.t.hasText("Waiting for the engine…"));
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{}", .{});
    h.a.engine.state = .connected;
    h.t.settle(0.2);
    try testing.expect(h.t.hasText(hint));
    for ([_][]const u8{ live_turn, interrupted, interrupted_with_error, work_only_turn }) |frame| {
        try h.apply(frame);
        try testing.expect(!h.t.hasText(hint));
    }
    try h.apply(
        \\{"reset":[]}
    );
    try testing.expect(h.t.hasText("Do anything…"));
    try h.apply(turn);
    try testing.expect(h.t.hasText(hint));
    h.a.queue_edit = .{ .row = &.{}, .lease = &.{}, .base_hash = &.{}, .renew_at = 1e6 };
    defer h.a.queue_edit = null;
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Edit queued message…"));
    try testing.expect(!h.t.hasText(hint));
}

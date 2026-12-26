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

test "answer copy: an earlier answer copies the same text on hover after a follow-up" {
    const follow =
        \\{"upsert":[{"after":"a","entry":{"id":"u2","role":"user","parts":[{"id":"p","kind":"text","text":"What should I try next?"}]}},
        \\{"after":"u2","entry":{"id":"a2","role":"assistant","status":"complete","parts":[{"id":"t","kind":"text","text":"Try a second fixture."}]}}],"count":4}
    ;
    for ([_]bool{ true, false }) |compact| {
        var h: Harness = undefined;
        try h.init(compact);
        defer h.deinit();
        try h.t.clickText("Copy answer");
        const expected = "The synthetic fixtures are tidy now.";
        try testing.expectEqualStrings(expected, h.t.clipboard.items);
        h.t.clipboard.clearRetainingCapacity();
        h.t.moveTo(0, 0);
        try h.apply(follow);
        try testing.expectEqual(1, buttons(&h.t, "Copy answer"));
        try h.t.hoverText("Worked for 2m 5s");
        h.t.settle(0.12);
        if (compact) try testing.expect(!h.t.containsText("Looking at the synthetic fixtures first."));
        const next = h.t.findText("What should I try next?") orelse return error.MissingPrompt;
        const previous = for (h.t.ctx.a11y_items.items) |item| {
            if (!item.enabled or (!std.mem.eql(u8, "Copy message", item.label) and !std.mem.eql(u8, "Copy answer", item.label))) continue;
            const r = h.t.ctx.node(item.node_index).rect;
            if (r.y < next.y) break r;
        } else return error.MissingPreviousCopy;
        h.t.click(previous.x + previous.w / 2, previous.y + previous.h / 2);
        try testing.expectEqualStrings(expected, h.t.clipboard.items);
        try testing.expectEqual(2, buttons(&h.t, "Copy answer"));
    }
}

test "answer copy: prompts and interrupted replies still offer Copy message on hover" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    for ([_][]const u8{ "Tidy the synthetic fixtures", "I checked the first two fixtures." }, 0..) |text, i| {
        if (i == 1) try h.apply(interrupted);
        try h.t.hoverText(text);
        h.t.settle(0.12);
        const rect = for (h.t.ctx.a11y_items.items) |item| {
            if (item.enabled and std.mem.eql(u8, "Copy message", item.label)) break h.t.ctx.node(item.node_index).rect;
        } else return error.MissingMessageCopy;
        h.t.click(rect.x + rect.w / 2, rect.y + rect.h / 2);
        try testing.expectEqualStrings(text, h.t.clipboard.items);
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

test "work details show one command from history and leave its result folded" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try h.apply(
        \\{"reset":[
        \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Check the example project."}]},
        \\ {"id":"a","role":"assistant","status":"complete","durationMs":27000,"parts":[
        \\  {"id":"r","kind":"reasoning","text":"Hidden synthetic notes."},
        \\  {"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"git status"},"output":"Distinct synthetic result."},
        \\  {"id":"t","kind":"text","text":"The answer stays visible."}]}]}
    );
    try testing.expect(!h.t.containsText("git status"));
    try testing.expect(!h.t.containsText("Distinct synthetic result."));
    try h.t.clickText("Worked for 27s");
    h.t.settle(1);
    try testing.expect(h.t.hasText("git status"));
    try testing.expect(!h.t.containsText("Hidden synthetic notes."));
    try testing.expect(!h.t.hasText("Ran 1 command"));
    try testing.expect(!h.t.containsText("Distinct synthetic result."));
    try h.t.clickText("Ran");
    h.t.settle(1);
    try testing.expect(h.t.containsText("Distinct synthetic result."));
    try h.t.clickText("Worked for 27s");
    h.t.settle(1);
    try testing.expect(!h.t.containsText("git status"));
    try testing.expect(!h.t.containsText("Distinct synthetic result."));
    try testing.expect(h.t.containsText("The answer stays visible."));
}

test "work details reopen the live rows after completion with reduced motion" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.t.ctx.reduced_motion = true;
    try h.apply(live_turn);
    try testing.expect(h.t.containsText("synthetic.json"));
    try testing.expect(h.t.containsText("zig build test"));
    try h.apply(turn);
    try testing.expect(!h.t.containsText("synthetic.json"));
    try testing.expect(!h.t.containsText("zig build test"));
    try testing.expect(h.t.containsText("The synthetic fixtures are tidy now."));
    try h.t.clickText("Worked for 2m 5s");
    h.t.settle(1);
    try testing.expect(h.t.containsText("synthetic.json"));
    try testing.expect(h.t.containsText("zig build test"));
    try testing.expect(!h.t.hasText("Ran 1 command · read 1 file"));
    try testing.expect(h.t.containsText("The synthetic fixtures are tidy now."));
    try h.t.clickText("Worked for 2m 5s");
    h.t.settle(1);
    try testing.expect(!h.t.containsText("synthetic.json"));
    try testing.expect(!h.t.containsText("zig build test"));
    try testing.expect(h.t.containsText("The synthetic fixtures are tidy now."));
}

test "work details show up to five files and keep six grouped" {
    const files = [_][]const u8{ "one.md", "two.md", "three.md", "four.md", "five.md", "six.md" };
    for ([_]usize{ 6, 5, 4, 3, 2, 1 }) |count| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        var doc: std.ArrayList(u8) = .empty;
        defer doc.deinit(testing.allocator);
        try doc.appendSlice(testing.allocator,
            \\{"reset":[
            \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Read the example notes."}]},
            \\ {"id":"a","role":"assistant","status":"complete","durationMs":27000,"parts":[
        );
        for (files[0..count]) |file| {
            try doc.print(testing.allocator,
                \\{{"id":"{s}","kind":"tool","resolved":true,"call":{{"kind":"readFile","path":"{s}"}}}},
            , .{ file, file });
        }
        try doc.appendSlice(testing.allocator,
            \\{"id":"t","kind":"text","text":"The notes are ready."}]}]}
        );
        try h.apply(doc.items);
        try testing.expect(!h.t.containsText(files[0]));
        try h.t.clickText("Worked for 27s");
        h.t.settle(1);
        if (count == 6) {
            try testing.expect(h.t.hasText("Read 6 files"));
            try testing.expect(!h.t.containsText(files[0]));
            try h.t.clickText("Read 6 files");
            h.t.settle(1);
        } else {
            var label: [32]u8 = undefined;
            const summary = try std.fmt.bufPrint(&label, "Read {d} file{s}", .{ count, if (count == 1) "" else "s" });
            try testing.expect(!h.t.hasText(summary));
        }
        for (files[0..count]) |file| try testing.expect(h.t.hasText(file));
        try testing.expect(h.t.containsText("The notes are ready."));
    }
}

fn workButton(h: *Harness, selected: bool) !u64 {
    for (h.t.ctx.a11y_items.items) |item| {
        if (item.role != .button or !std.mem.eql(u8, item.label, "Worked for 2m 5s")) continue;
        try testing.expect(item.enabled);
        try testing.expectEqual(selected, item.selected);
        return h.t.ctx.node(item.node_index).id;
    }
    return error.MissingWorkDisclosure;
}

test "work details open by keyboard and close by accessibility only in compact mode" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try testing.expect(h.t.hasText("Ran 1 command · read 1 file"));
    try testing.expect(!h.t.containsText("zig build test"));
    try testing.expectEqual(@as(usize, 0), buttons(&h.t, "Worked for 2m 5s"));

    h.a.settings.set(.transcript_compact_mode, true);
    h.t.settle(1);
    const id = try workButton(&h, false);
    try testing.expect(std.mem.indexOfScalar(u64, h.t.ctx.last_focusable_ids.items, id) != null);
    h.t.ctx.focus = id;
    h.t.ctx.keyboard_modality = true;
    h.t.frame();
    h.t.key(.enter);
    h.t.settle(1);
    try testing.expect(h.t.containsText("synthetic.json"));
    try testing.expect(h.t.containsText("zig build test"));
    h.t.ctx.a11yPress(try workButton(&h, true));
    h.t.frame();
    h.t.settle(1);
    _ = try workButton(&h, false);
    try testing.expect(!h.t.containsText("synthetic.json"));
    try testing.expect(!h.t.containsText("zig build test"));
    try testing.expect(h.t.containsText("The synthetic fixtures are tidy now."));
}

test "work details preserve one Tool access link after steps split by narration" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.t.resize(740, 880);
    try h.apply(
        \\{"reset":[
        \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Review the sample."}]},
        \\ {"id":"a","role":"assistant","status":"complete","durationMs":27000,"parts":[
        \\  {"id":"r","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"café.md"}},
        \\  {"id":"n","kind":"text","text":"Checking the next step."},
        \\  {"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"git status"},"output":"Synthetic output."},
        \\  {"id":"t","kind":"text","text":"Review complete."}]}]}
    );
    try testing.expect(!h.t.hasText("Tool access"));
    try h.t.clickText("Worked for 27s");
    h.t.settle(1);
    const read = h.t.findText("café.md") orelse return error.MissingRead;
    const note = h.t.findText("Checking the next step.") orelse return error.MissingNarration;
    const command = h.t.findText("git status") orelse return error.MissingCommand;
    const access = h.t.findText("Tool access") orelse return error.MissingAccess;
    try testing.expect(read.y < note.y and note.y < command.y and command.y < access.y);
    try testing.expect(!h.t.containsText("Synthetic output."));
    var links: usize = 0;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| links += @intFromBool(std.mem.eql(u8, tx.str, "Tool access")),
        else => {},
    };
    try testing.expectEqual(1, links);
    h.t.resize(1200, 900);
    h.t.settle(1);
    try h.t.clickText("Tool access");
    h.t.settle(1);
    try testing.expect(h.a.panels.host_open);
    const tab = h.a.panels.activeTab() orelse return error.MissingAccessTab;
    try testing.expect(tab.kind == .tool_access);
    try testing.expectEqualStrings("synthetic-compact", tab.path);
}

test "work details leave work-only groups unchanged on repeated reopening" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try h.apply(work_only_turn);
    for (0..2) |_| {
        try h.t.clickText("Worked for 3m 58s");
        h.t.settle(1);
        try testing.expect(!h.t.hasText("Ran 1 command"));
        try h.t.clickText("Worked for 3m 58s");
        h.t.settle(1);
        try testing.expect(h.t.hasText("Ran 1 command"));
        try testing.expect(!h.t.containsText("zig build test"));
        try testing.expect(!h.t.containsText("Checking synthetic module outputs"));
    }
}

test "work timings stay inside expanded work and retain the right tool result" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try std.fs.path.join(a, &.{ @import("parity_options").protocol_dir, "work-timings.json" });
    const data = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(65536));
    const vector = try std.json.parseFromSliceLeaky(std.json.Value, a, data, .{});
    const frame = try std.json.Stringify.valueAlloc(a, vector.object.get("frame").?, .{});
    try h.apply(frame);
    try testing.expect(h.t.containsText("The guide is ready."));
    try testing.expect(!h.t.containsText("First text"));
    try testing.expect(!h.t.containsText("620 ms"));
    try h.t.clickText("Worked for 4s");
    h.t.advance(0.5);
    try testing.expect(h.t.containsText("First text"));
    try testing.expect(h.t.containsText("320 ms"));
    try testing.expect(h.t.containsText("620 ms"));
    try testing.expect(h.t.containsText("125 ms"));
    try testing.expect(h.t.containsText("20 B"));
    try testing.expect(h.t.containsText("15 B"));
    try testing.expect(h.t.hasText("Failed"));
    try h.t.clickText("Worked for 4s");
    h.t.advance(0.5);
    try testing.expect(!h.t.containsText("First text"));
    try testing.expect(!h.t.containsText("620 ms"));
    try testing.expect(h.t.containsText("The guide is ready."));
}

test "work timings skip invalid values and never leak to an older entry on reset" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try h.apply(
        \\{"reset":[{"id":"a","role":"assistant","status":"complete","durationMs":3000,
        \\ "workTimings":{"firstTextMs":-123,"toolMs":{"r":456,"x":"999","missing":700}},
        \\ "parts":[
        \\ {"id":"r","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"example.md"}},
        \\ {"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"check"}},
        \\ {"id":"t","kind":"text","text":"All done."}]}]}
    );
    try h.t.clickText("Worked for 3s");
    h.t.advance(0.5);
    try testing.expect(h.t.containsText("456 ms"));
    try testing.expect(!h.t.containsText("First text"));
    try testing.expect(!h.t.containsText("999 ms"));
    try testing.expect(!h.t.containsText("700 ms"));
    try h.apply(turn);
    try testing.expect(!h.t.containsText("456 ms"));
    try testing.expect(!h.t.containsText("First text"));
    try testing.expect(h.t.containsText("The synthetic fixtures are tidy now."));
}

test "work timings survive repeat opens and keep failure visible in a narrow chat" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try h.apply(
        \\{"reset":[{"id":"a","role":"assistant","status":"complete","durationMs":6000,
        \\ "workTimings":{"firstTextMs":0,"toolMs":{"🔎-فحص":999,"missing":42}},
        \\ "parts":[
        \\ {"id":"🔎-فحص","kind":"tool","resolved":true,"isError":true,"outputBytes":9223372036854775807,
        \\  "call":{"kind":"exec","command":"check ملفات/دليل.md"}},
        \\ {"id":"t","kind":"text","text":"Could not finish the check."}]}]}
    );
    for (0..2) |_| {
        try h.t.clickText("Worked for 6s");
        h.t.advance(0.5);
        try testing.expect(h.t.containsText("First text 0 ms"));
        try testing.expect(h.t.containsText("999 ms"));
        try testing.expect(h.t.hasText("Failed"));
        try testing.expect(!h.t.containsText("42 ms"));
        h.t.resize(530, 720);
        h.t.settle(1);
        try testing.expect(h.t.hasText("Failed"));
        h.t.resize(1200, 900);
        h.t.settle(1);
        try h.t.clickText("Worked for 6s");
        h.t.advance(0.5);
        try testing.expect(!h.t.containsText("999 ms"));
        try testing.expect(!h.t.containsText("First text"));
    }
    // Reopening an incomplete transcript with the same IDs must never
    // show completion metadata supplied by a stale or mixed-version frame.
    try h.apply(
        \\{"reset":[{"id":"a","role":"assistant","status":"streaming",
        \\ "workTimings":{"firstTextMs":0,"toolMs":{"🔎-فحص":999}},
        \\ "parts":[
        \\ {"id":"🔎-فحص","kind":"tool","resolved":true,"call":{"kind":"exec","command":"check"}},
        \\ {"id":"t","kind":"text","text":""}]}]}
    );
    const pending = h.a.transcript.entries.items[0];
    try testing.expectEqual(null, pending.first_text_ms);
    try testing.expectEqual(null, pending.parts.items[0].tool_ms);
    try testing.expect(!h.t.containsText("999 ms"));
}

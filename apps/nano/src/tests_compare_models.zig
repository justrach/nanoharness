//! A real picker and composer, synthetic Git project and captured RPC frames.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;
const prompt = "Design a café poster with an enormous 07.";

const models =
    \\[{"id":"openai/cedar","label":"Cedar","maker":"openai","billing":"credits"},
    \\ {"id":"openai/maple","label":"Maple","maker":"openai","billing":"credits"}]
;
const fixture =
    \\{"Mutate":{},"QueueCommand":{"commandId":"synthetic"},"ListModels":
++ models ++ "}";

fn replace(dst: anytype, data: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, data, .{});
    defer parsed.deinit();
    try dst.replace(parsed.value);
}

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.view.sidebar_open = false;
        h.a.device_id = try h.a.gpa.dupe(u8, "studio");
        h.a.space = try h.a.gpa.dupe(u8, "posters");
        h.a.new_ref = try h.a.gpa.dupe(u8, "summer");
        h.a.new_harness = try h.a.gpa.dupe(u8, "graff");
        h.a.models_for = try h.a.gpa.dupe(u8, "graff");
        try replace(&h.a.devices,
            \\[{"id":"studio","name":"Studio"}]
        );
        try replace(&h.a.spaces,
            \\[{"id":"posters","deviceId":"studio","path":"/synthetic/posters","gitDetected":true}]
        );
        try replace(&h.a.harnesses,
            \\[{"id":"graff","name":"Graff","installed":true,"enabled":true},
            \\ {"id":"codex","name":"Codex","installed":true,"enabled":true}]
        );
        try replace(&h.a.models, models);
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, fixture, .{});
        h.a.engine.state = .connected;
        h.a.composer.set(prompt);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1100, .height = 760 });
        h.t.settle(1);
        h.a.togglePicker();
        h.draw();
    }

    fn draw(h: *Harness) void {
        for (0..2) |_| {
            _ = h.a.engine.pump();
            h.t.ctx.changed = true;
            h.t.settle(1);
        }
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn shiftClick(h: *Harness, label: []const u8) !void {
        // The chip below the list can have the very same label.
        const chip = h.a.view.chip_anchor orelse return error.NoModelChip;
        const row = for (h.t.ctx.nodes.items) |node| {
            if (node.content == .text and std.mem.eql(u8, node.content.text.str, label) and
                node.rect.y + node.rect.h < chip.y and node.rect.y > @import("panel_chrome.zig").header_height) break node.rect;
        } else return error.NoModelRow;
        h.t.setMods(.{ .shift = true });
        h.t.click(row.x + 4, row.y + row.h / 2);
        h.t.setMods(.{});
        h.draw();
        try testing.expect(h.t.containsText("Search models"));
        try testing.expect(h.a.view.model_picker.stage == null);
    }

    fn accept(h: *Harness) !void {
        try h.t.clickText("Compare 2 models");
        h.draw();
        try testing.expect(h.a.picker == .none);
        try testing.expect(h.t.containsText("2 models"));
        try testing.expect(h.t.containsText("billed separately"));
        try testing.expectEqualStrings(prompt, h.a.composer.text());
        try h.expectNoSend();
    }

    fn expectNoSend(h: *Harness) !void {
        for (h.a.engine.sent.items) |frame| {
            try testing.expect(std.mem.indexOf(u8, frame, "\"createChat\"") == null);
            try testing.expect(std.mem.indexOf(u8, frame, "\"QueueCommand\"") == null);
        }
    }

    // The host uses each chat id to create its own checkout. Match sends by
    // (agent, model), allowing creates and commands to interleave in any order.
    fn expectPair(h: *Harness, other_agent: []const u8, other_model: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var created = [_][]const u8{ "", "" };
        var messages = [_][]const u8{ "", "" };
        for (h.a.engine.sent.items) |frame| {
            const req = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), frame, .{});
            const params = req.object.get("params") orelse continue;
            if (params != .object) continue;
            const op = params.object.get("op");
            const create = op != null and op.? == .string and std.mem.eql(u8, op.?.string, "createChat");
            if (!create and !std.mem.eql(u8, try field(req, "method"), "QueueCommand")) continue;
            const id = try field(params, "chatId");
            const payload = if (create) params else params.object.get("command") orelse return error.MissingRun;
            const config = payload.object.get(if (create) "config" else "request") orelse return error.MissingConfig;
            const model = try field(config, "model");
            const agent = try field(config, "harness");
            const index: usize = if (std.mem.eql(u8, model, "openai/cedar") and std.mem.eql(u8, agent, "graff")) 0 else 1;
            if (index == 1) {
                try testing.expectEqualStrings(other_model, model);
                try testing.expectEqualStrings(other_agent, agent);
            }
            if (create) {
                try testing.expectEqualStrings("posters", try field(params, "spaceId"));
                try testing.expect(created[index].len == 0 and id.len > 0);
                created[index] = id;
            } else {
                try testing.expectEqualStrings(created[index], id);
                try testing.expectEqualStrings("run", try field(payload, "kind"));
                try testing.expectEqualStrings(prompt, try field(config, "prompt"));
                try testing.expect(messages[index].len == 0);
                messages[index] = try field(payload, "messageId");
                const worktree = config.object.get("worktree") orelse return error.MissingWorktree;
                try testing.expectEqualStrings("/synthetic/posters", try field(worktree, "repoPath"));
                try testing.expectEqualStrings("summer", try field(worktree, "base"));
                try testing.expectEqualStrings("posters", try field(worktree, "spaceId"));
            }
        }
        for ([_][2][]const u8{ created, messages }) |pair| {
            try testing.expect(pair[0].len > 0 and pair[1].len > 0);
            try testing.expect(!std.mem.eql(u8, pair[0], pair[1]));
        }
        try testing.expectEqualStrings("", h.a.composer.text());
    }
};

fn field(value: std.json.Value, key: []const u8) ![]const u8 {
    if (value != .object) return error.ExpectedObject;
    const v = value.object.get(key) orelse return error.MissingField;
    return if (v == .string) v.string else error.ExpectedString;
}

test "compare models: two explicit picks cost two runs, each with a fresh worktree" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.shiftClick("Cedar");
    try h.shiftClick("Maple");
    try h.accept();
    h.a.send();
    h.a.send(); // Repeated send with a cleared composer cannot bill twice.
    h.draw();
    try h.expectPair("graff", "openai/maple");
}

test "compare models: a partial chat creation failure keeps the draft and queues no runs" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.shiftClick("Cedar");
    try h.shiftClick("Maple");
    try h.accept();
    const scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"Mutate":{"$seq":[{},{"$err":"Synthetic create failure"}]},"QueueCommand":{}}
    , .{});
    h.a.engine.scene.?.deinit();
    h.a.engine.scene = scene;
    h.a.send();
    h.a.send(); // A second Return before the replies arrive must not start another pair.
    h.draw();
    var creates: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"createChat\"") != null) creates += 1;
        try testing.expect(std.mem.indexOf(u8, frame, "\"QueueCommand\"") == null);
    }
    try testing.expectEqual(@as(usize, 2), creates);
    try testing.expectEqualStrings(prompt, h.a.composer.text());
    try testing.expect(h.a.selected == null);
    try testing.expect(h.a.notice_len > 0);
    try testing.expect(h.t.containsText("2 models"));
    try testing.expect(h.t.containsText("billed separately"));
}

test "compare models: the same model id from two agents is two independent choices" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.shiftClick("Cedar");
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab, .ctrl = true });
    h.draw();
    try h.shiftClick("Cedar");
    try h.accept();
    h.a.send();
    h.draw();
    try h.expectPair("codex", "openai/cedar");
}

test "compare models: a late success cannot clear or send an edited draft" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.shiftClick("Cedar");
    try h.shiftClick("Maple");
    try h.accept();
    h.a.engine.hold = true;
    h.a.send();
    const updated = "Use the winter palette 雪";
    h.a.composer.set(updated);
    h.a.engine.hold = false;
    try testing.expect(h.a.engine.held.items.len >= 2);
    for (h.a.engine.held.items) |reply| try h.a.engine.mux.dispatch(reply);
    h.draw();
    try testing.expectEqualStrings(updated, h.a.composer.text());
    try testing.expect(h.a.selected == null);
    for (h.a.engine.sent.items) |frame| try testing.expect(std.mem.indexOf(u8, frame, "\"QueueCommand\"") == null);
}

test "compare models: native shifted Return in search toggles picks and plain Return confirms" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try testing.expect(h.t.containsText("Search models"));
    // AppKit can deliver Return as a text operation to the focused search field.
    h.t.setMods(.{ .shift = true });
    h.t.textOps(&.{.{ .command = .insert_newline }});
    h.t.setMods(.{});
    h.draw();
    try testing.expect(h.a.view.model_picker.stage == null);
    try testing.expect(h.t.containsText("Search models"));
    _ = h.t.shortcut(.{ .key = ui.Shortcut.down });
    h.t.setMods(.{ .shift = true });
    h.t.textOps(&.{.{ .command = .insert_line_break }});
    h.t.setMods(.{});
    h.draw();
    try testing.expect(h.t.hasText("Compare 2 models"));
    h.t.textOps(&.{.{ .command = .insert_newline }});
    h.draw();
    try testing.expect(h.a.picker == .none);
    try testing.expect(h.t.containsText("billed separately"));
    try testing.expectEqualStrings(prompt, h.a.composer.text());
    try h.expectNoSend();
    h.a.send();
    h.draw();
    try h.expectPair("graff", "openai/maple");
}

test "compare models: toggling a row off and back on preserves a single pair after reconnect" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.shiftClick("Cedar");
    try h.shiftClick("Maple");
    try testing.expect(h.t.hasText("Compare 2 models"));
    try h.shiftClick("Maple");
    try testing.expect(!h.t.hasText("Compare 2 models"));
    try h.shiftClick("Maple");
    try h.accept();
    h.a.engine.state = .connecting;
    h.a.send();
    try h.expectNoSend();
    try testing.expect(h.a.notice_len > 0);
    try testing.expectEqualStrings(prompt, h.a.composer.text());
    h.a.engine.state = .connected;
    h.a.send();
    h.draw();
    try h.expectPair("graff", "openai/maple");
}

test "compare models: Shift Return toggles a choice, Escape cancels, plain selection still runs once" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    _ = h.t.shortcut(.{ .key = ui.Shortcut.enter, .shift = true });
    _ = h.t.shortcut(.{ .key = ui.Shortcut.down });
    _ = h.t.shortcut(.{ .key = ui.Shortcut.enter, .shift = true });
    h.draw();
    try testing.expect(h.t.hasText("Compare 2 models"));
    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.draw();
    try h.expectNoSend();
    try testing.expect(!h.t.containsText("billed separately"));
    h.a.togglePicker();
    h.draw();
    try h.t.clickText("Maple");
    h.draw();
    try h.t.clickText("Use model");
    h.draw();
    h.a.send();
    h.draw();
    var runs: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"QueueCommand\"") == null) continue;
        try testing.expect(std.mem.indexOf(u8, frame, "\"model\":\"openai/maple\"") != null);
        runs += 1;
    }
    try testing.expectEqual(@as(usize, 1), runs);
}

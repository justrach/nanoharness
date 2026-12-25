//! What the message box, its queue and the footer under it tell a person:
//! what Return does while a turn runs, what a queue on hold offers, and that
//! a worktree's actions and the account's limits can be seen. Under nanoui's
//! Tester with a scene for an engine. Made-up projects, chats and people only.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

const spaces =
    \\[{"id":"g","deviceId":"d","path":"/work/fieldnotes","gitDetected":true}]
;

/// `far` is on another computer; `fixed` runs an agent that takes nothing
/// mid-turn.
const chats =
    \\[{"id":"near","deviceId":"d","title":"Near","archived":false,"spaceId":"g","cwd":"/work/fieldnotes-wt/footer","branch":"feat/footer","config":{"harness":"graff","model":"sample-model"}},
    \\ {"id":"steers","deviceId":"d","title":"Steers","archived":false,"spaceId":"g","cwd":"/work/fieldnotes","config":{"harness":"graff","model":"gpt-6.1-sol"}},
    \\ {"id":"far","deviceId":"e","title":"Far","archived":false,"cwd":"/work/elsewhere","config":{"harness":"graff","model":"gpt-6.1-sol"}},
    \\ {"id":"fixed","deviceId":"d","title":"Fixed","archived":false,"spaceId":"g","cwd":"/work/fieldnotes","config":{"harness":"sample-agent","model":"gpt-6.1-sol"}},
    \\ {"id":"copy","deviceId":"d","title":"Copy","archived":false,"spaceId":"g","cwd":"/work/fieldnotes/.graff/worktrees/3f9c2a7be01d84c6","branch":"graff/3f9c2a7be01d84c6","config":{"harness":"graff","model":"sample-model-with-a-long-name"}},
    \\ {"id":"plan","deviceId":"d","title":"Plan","archived":false,"spaceId":"g","cwd":"/work/fieldnotes","config":{"harness":"claude-code"}},
    \\ {"id":"plan-far","deviceId":"e","title":"Plan far","archived":false,"cwd":"/work/elsewhere","config":{"harness":"claude-code"}}]
;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, chat: []const u8) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = true;
        h.a.offscreen = true;
        const s = try std.json.parseFromSlice(std.json.Value, testing.allocator, spaces, .{});
        defer s.deinit();
        try h.a.spaces.replace(s.value);
        const list = try std.json.parseFromSlice(std.json.Value, testing.allocator, chats, .{});
        defer list.deinit();
        try h.a.chats.replace(list.value);
        h.a.openChat(chat, null);
        h.a.device_id = try testing.allocator.dupe(u8, "d");
        h.a.caps.queue = true;
        h.a.caps.actions = true;
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = true });
        h.wait(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn wait(h: *Harness, seconds: f32) void {
        h.t.ctx.changed = true;
        h.t.advance(seconds);
    }

    fn connect(h: *Harness, replies: []const u8) !void {
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, replies, .{});
        h.a.engine.state = .connected;
    }

    fn status(h: *Harness, now: []const u8) !void {
        const text = try std.fmt.allocPrint(testing.allocator, "[{{\"chatId\":\"{s}\",\"status\":\"{s}\",\"updatedAt\":1000}}]", .{ h.a.selected.?, now });
        defer testing.allocator.free(text);
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
        defer parsed.deinit();
        try h.a.sessions.replace(parsed.value);
    }

    fn queue(h: *Harness, rows: []const u8) !void {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, rows, .{});
        defer parsed.deinit();
        try h.a.queue.replace(parsed.value);
    }

    fn sent(h: *Harness, method: []const u8, contains: []const u8) usize {
        var n: usize = 0;
        for (h.a.engine.sent.items) |frame| {
            if (std.mem.indexOf(u8, frame, method) != null and std.mem.indexOf(u8, frame, contains) != null) n += 1;
        }
        return n;
    }

    /// The control named `name` under the message box: by its name for
    /// assistive input, else by its words.
    fn below(h: *Harness, name: []const u8) !ui.Rect {
        const pill = h.a.view.composer_anchor orelse return error.MissingComposer;
        for (h.t.ctx.a11y_items.items) |item| {
            const r = h.t.ctx.node(item.node_index).rect;
            if (std.mem.eql(u8, item.label, name) and r.y >= pill.y + pill.h) return r;
        }
        const r = h.t.findText(name) orelse return error.MissingControl;
        return if (r.y >= pill.y + pill.h) r else error.MissingControl;
    }

    fn tooltipAt(h: *Harness, r: ui.Rect) []const u8 {
        // From elsewhere: a press puts a tooltip away until the pointer leaves.
        h.t.moveTo(5, 5);
        h.t.advance(0.3);
        h.t.moveTo(r.x + r.w / 2, r.y + r.h / 2);
        h.t.advance(1);
        return h.t.tooltipText() orelse "";
    }

    /// Return, or Command Return: offered to the app first, then to the
    /// message box, as a window does.
    fn pressReturn(h: *Harness, cmd: bool) void {
        const taken = h.t.shortcut(.{ .key = ui.Shortcut.enter, .cmd = cmd });
        if (!taken and !cmd) h.t.key(.enter);
        h.wait(0.5);
    }

    /// The answers the engine holds back (`Engine.hold`) arrive. What they
    /// lead the app to ask is held again.
    fn release(h: *Harness) !void {
        const e = &h.a.engine;
        try e.queued.appendSlice(e.gpa, e.held.items);
        e.held.clearRetainingCapacity();
        h.wait(0.5);
    }

    /// "Send" on the row of the waiting message `text`: the arrow's name, or
    /// the button's word.
    fn sendOf(h: *Harness, text: []const u8) !ui.Rect {
        const row = h.t.findText(text) orelse return error.MissingMessage;
        const middle = row.y + row.h / 2;
        for (h.t.ctx.a11y_items.items) |item| {
            const r = h.t.ctx.node(item.node_index).rect;
            if (std.mem.eql(u8, item.label, "Send") and r.y <= middle and middle <= r.y + r.h) return r;
        }
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, "Send") and n.rect.y <= middle and middle <= n.rect.y + n.rect.h) return n.rect,
            else => {},
        };
        return error.MissingSend;
    }
};

const one_waits = "[{\"id\":\"q0\",\"text\":\"Then update the notes\"}]";
const two_wait =
    \\[{"id":"q0","text":"Then update the notes"},{"id":"q1","text":"Then tidy the drafts"}]
;

test "ux composer: while a turn runs, the empty box says what Return will do" {
    for ([_][2][]const u8{ .{ "near", "Add to the queue…" }, .{ "steers", "Steer this turn…" } }) |case| {
        var h: Harness = undefined;
        try h.init(case[0]);
        defer h.deinit();
        try h.connect("{}");
        h.wait(0.5);
        try testing.expect(!h.t.hasText(case[1]));
        try h.status("working");
        h.wait(0.5);
        try testing.expect(h.t.hasText(case[1]));
        try testing.expect(!h.t.hasText("Do anything…"));
    }
}

test "ux composer: the Queue and Steer chip says a click changes it for every chat" {
    var h: Harness = undefined;
    try h.init("steers");
    defer h.deinit();
    try h.status("working");
    h.wait(0.5);
    const before = h.tooltipAt(h.t.findText("Steer") orelse return error.MissingChip);
    try testing.expect(std.mem.indexOf(u8, before, "in every chat") != null);
    try h.t.clickText("Steer");
    h.wait(0.5);
    const after = h.tooltipAt(h.t.findText("Queue") orelse return error.MissingChip);
    try testing.expect(std.mem.indexOf(u8, after, "in every chat") != null);
}

test "ux composer: Return queues where the turn can't be steered, instead of refusing" {
    // Another computer, and an agent that takes nothing mid-turn, each with
    // a model that steers by default, then with Steer chosen.
    for ([_][]const u8{ "far", "fixed" }) |chat| for ([_]bool{ false, true }) |chosen| {
        var h: Harness = undefined;
        try h.init(chat);
        defer h.deinit();
        try h.connect(
            \\{"QueueMessage":{"id":"queued-1"}}
        );
        if (chosen) h.a.settings.setText("followUpBehavior", "steer");
        try h.status("working");
        h.wait(0.5);
        try testing.expect(h.t.hasText("Add to the queue…"));
        try testing.expect(h.t.hasText("Queue") and !h.t.hasText("Steer"));
        h.a.composer.set("Then update the notes");
        h.a.send();
        try testing.expectEqual(@as(usize, 1), h.sent("\"QueueMessage\"", "Then update the notes"));
        try testing.expect(h.a.noticeText() == null);
        try testing.expectEqualStrings("", h.a.composer.text());
    };
}

test "ux composer: Command Return queues where the agent can't be steered" {
    // Whichever of the two is chosen, the other key must not try to steer.
    for ([_][]const u8{ "far", "fixed" }) |chat| for ([_][]const u8{ "steer", "queue" }) |chosen| {
        var h: Harness = undefined;
        try h.init(chat);
        defer h.deinit();
        try h.connect(
            \\{"QueueMessage":{"id":"queued-1"}}
        );
        h.a.settings.setText("followUpBehavior", chosen);
        try h.status("working");
        h.wait(0.5);
        for ([_][]const u8{ "Then update the notes", "Then tidy the drafts" }, 1..) |text, n| {
            h.t.typeText(text);
            try testing.expectEqualStrings(text, h.a.composer.text());
            h.pressReturn(n == 2);
            try testing.expectEqual(n, h.sent("\"QueueMessage\"", ""));
            try testing.expectEqual(@as(usize, 1), h.sent("\"QueueMessage\"", text));
            try testing.expectEqual(@as(usize, 0), h.sent("\"SteerQueuedMessageNow\"", ""));
            try testing.expect(h.a.noticeText() == null);
            try testing.expectEqualStrings("", h.a.composer.text());
        }
    };
}

const attachments = @import("app_attachments.zig");
const notes_path = "/synthetic/uploads/notes.txt";
const chart_path = "/synthetic/uploads/chart.csv";
const follow_up_scene =
    \\{"QueueMessage":{"$seq":[{"id":"file-row"},{"id":"text-row"}]},"SteerQueuedMessageNow":{"sent":true}}
;

const SendKey = enum { enter, cmd_enter, alt_cmd_enter };

fn sendWith(h: *Harness, key: SendKey) void {
    switch (key) {
        .enter, .cmd_enter => h.pressReturn(key == .cmd_enter),
        .alt_cmd_enter => {
            _ = h.t.shortcut(.{ .key = ui.Shortcut.enter, .cmd = true, .alt = true });
            h.wait(0.5);
        },
    }
    // Steer also queues first. Let the host return the row id before checking
    // that the app didn't promote it.
    h.wait(0.5);
}

fn sendFilesThenText(key: SendKey) !void {
    var h: Harness = undefined;
    try h.init("steers");
    defer h.deinit();
    try h.connect(follow_up_scene);
    const preference: []const u8 = if (key == .enter) "steer" else "queue";
    h.a.settings.setText("followUpBehavior", preference);
    try h.status("working");
    h.wait(0.5);
    try attachments.attachExisting(&h.a, notes_path);
    if (key == .enter) {
        try attachments.attachExisting(&h.a, chart_path);
        h.t.typeText("Compare these");
    }
    h.wait(0.5);
    sendWith(&h, key);
    try testing.expectEqual(@as(usize, 1), h.sent("\"QueueMessage\"", ""));
    for (h.a.engine.sent.items) |frame| {
        const sent = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer sent.deinit();
        if (!std.mem.eql(u8, sent.value.object.get("method").?.string, "QueueMessage")) continue;
        const params = sent.value.object.get("params").?.object;
        try testing.expectEqualStrings("steers", params.get("chatId").?.string);
        try testing.expect(params.get("holdForTurnEnd").?.bool);
        const files = "\n\nAttached files (local files — open them to view):\n- " ++ notes_path;
        try testing.expectEqualStrings(if (key == .enter) "Compare these" ++ files ++ "\n- " ++ chart_path else "See the attached file(s)." ++ files, params.get("text").?.string);
    }
    try testing.expectEqual(@as(usize, 0), h.sent("\"SteerQueuedMessageNow\"", ""));
    try testing.expectEqual(@as(usize, 0), h.sent("\"SendQueuedMessageNow\"", ""));
    try testing.expectEqualStrings("", h.a.composer.text());
    try testing.expectEqual(@as(usize, 0), attachments.count(&h.a));
    try testing.expect(h.a.noticeText() == null);
    try testing.expectEqualStrings(preference, h.a.settings.text("followUpBehavior").?);

    h.t.typeText("Check the totals");
    sendWith(&h, key);
    try testing.expectEqual(@as(usize, 2), h.sent("\"QueueMessage\"", ""));
    try testing.expectEqual(@as(usize, 1), h.sent("\"QueueMessage\"", "Check the totals"));
    try testing.expectEqual(@as(usize, 1), h.sent("\"QueueMessage\"", notes_path));
    try testing.expectEqual(@as(usize, 1), h.sent("\"SteerQueuedMessageNow\"", ""));
    try testing.expectEqual(@as(usize, 1), h.sent("\"SteerQueuedMessageNow\"", "text-row"));
    try testing.expectEqualStrings(preference, h.a.settings.text("followUpBehavior").?);
}

test "ux next: Return queues files once and the next text still steers" {
    try sendFilesThenText(.enter);
}

test "ux next: alternate send queues a file without a caption" {
    try sendFilesThenText(.cmd_enter);
    try sendFilesThenText(.alt_cmd_enter);
}

fn hasButton(h: *Harness, name: []const u8) bool {
    for (h.t.ctx.a11y_items.items) |item| {
        if (item.role == .button and std.mem.eql(u8, item.label, name)) return true;
    }
    return false;
}

test "ux next: the composer says Queue only while the file is attached" {
    var h: Harness = undefined;
    try h.init("steers");
    defer h.deinit();
    try h.connect(follow_up_scene);
    h.a.settings.setText("followUpBehavior", "steer");
    try h.status("working");
    h.wait(0.5);
    try testing.expect(h.t.hasText("Steer this turn…"));
    try attachments.attachExisting(&h.a, notes_path);
    h.wait(0.5);
    try testing.expect(h.t.hasText("Queue") and !h.t.hasText("Steer"));
    try testing.expect(h.t.hasText("Add to the queue…"));
    try testing.expect(hasButton(&h, "Queue message") and !hasButton(&h, "Steer turn"));
    try testing.expectEqualStrings("steer", h.a.settings.text("followUpBehavior").?);
    h.t.typeText("Read this");
    try testing.expect(hasButton(&h, "Queue message"));
    h.a.attachments.items.items[0].remove();
    h.wait(0.5);
    try testing.expect(h.t.hasText("Steer") and !h.t.hasText("Queue"));
    try testing.expect(hasButton(&h, "Steer turn") and !hasButton(&h, "Queue message"));
    try testing.expectEqualStrings("Read this", h.a.composer.text());
}

test "ux composer: messages left when nothing runs are on hold, and nothing offers to steer or interrupt" {
    var h: Harness = undefined;
    try h.init("steers");
    defer h.deinit();
    try h.status("working");
    try h.queue(one_waits);
    h.wait(0.5);
    try testing.expect(!h.t.hasText("On hold"));
    try testing.expect(h.t.hasText("Send now"));

    // The turn ends. For a moment the next may be on its way.
    try h.status("idle");
    h.wait(0.5);
    try testing.expect(!h.t.hasText("On hold"));
    try testing.expect(h.t.hasText("Send now"));
    h.wait(1);
    try testing.expect(h.t.hasText("On hold"));
    try testing.expect(h.t.hasText("Send"));
    try testing.expect(!h.t.hasText("Send now"));
    try testing.expect(h.t.hasText("Then update the notes"));
    const pill = h.a.view.composer_anchor orelse return error.MissingComposer;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "Steer")) try testing.expect(n.rect.y >= pill.y),
        else => {},
    };

    // A turn starts again.
    try h.status("working");
    h.wait(0.5);
    try testing.expect(!h.t.hasText("On hold"));
    try testing.expect(h.t.hasText("Send now"));
}

test "ux composer: pressing Send on a held message sends it" {
    // A word on a wide row, an arrow on a narrow one.
    for ([_]f32{ 1200, 500 }) |width| {
        var h: Harness = undefined;
        try h.init("steers");
        defer h.deinit();
        if (width < 1000) h.a.view.sidebar_open = false;
        h.t.resize(width, 780);
        try h.connect(
            \\{"SendQueuedMessageNow":{"sent":true}}
        );
        try h.status("working");
        try h.queue(two_wait);
        h.wait(0.5);
        try h.status("idle");
        h.wait(1.5);
        try testing.expect(h.t.hasText("On hold"));
        try testing.expectEqual(width > 1000, h.t.hasText("Send"));
        const send = try h.sendOf("Then tidy the drafts");
        h.t.click(send.x + send.w / 2, send.y + send.h / 2);
        h.wait(0.5);
        try testing.expectEqual(@as(usize, 1), h.sent("\"SendQueuedMessageNow\"", ""));
        try testing.expectEqual(@as(usize, 1), h.sent("\"SendQueuedMessageNow\"", "\"params\":{\"chatId\":\"steers\",\"id\":\"q1\"}"));
        try testing.expect(h.a.noticeText() == null);
    }
}

test "ux composer: Queue and Steer show only while a turn runs, and nothing else moves" {
    var h: Harness = undefined;
    try h.init("near");
    defer h.deinit();
    try testing.expect(!h.t.hasText("Queue"));
    const model = h.a.view.chip_anchor orelse return error.MissingModelChip;
    const branch = h.t.findText("feat/footer") orelse return error.MissingBranch;
    try h.status("working");
    h.wait(1);
    try testing.expect(h.t.hasText("Queue"));
    try testing.expectApproxEqAbs(model.x, h.a.view.chip_anchor.?.x, 0.1);
    try testing.expectApproxEqAbs(model.w, h.a.view.chip_anchor.?.w, 0.1);
    const now = h.t.findText("feat/footer") orelse return error.MissingBranch;
    try testing.expectApproxEqAbs(branch.x, now.x, 0.1);
    try testing.expectApproxEqAbs(branch.w, now.w, 0.1);
    // A turn has just ended and the next may follow: it stays that long.
    try h.status("idle");
    try h.queue(one_waits);
    h.wait(0.5);
    try testing.expect(h.t.hasText("Queue") and !h.t.hasText("On hold"));
    // On hold Return sends the new message at once, so neither is true.
    h.wait(1.5);
    try testing.expect(h.t.hasText("On hold"));
    try testing.expect(!h.t.hasText("Queue") and !h.t.hasText("Steer"));
    try testing.expectApproxEqAbs(model.x, h.a.view.chip_anchor.?.x, 0.1);
}

test "ux composer: Merge back, Archive and Remove can all be seen beside a copy with a long name" {
    for ([_]f32{ 1200, 520 }) |width| {
        var h: Harness = undefined;
        try h.init("copy");
        defer h.deinit();
        h.a.transcript.tokens = 46_000;
        h.a.transcript.window = 200_000;
        if (width < 1000) h.a.view.sidebar_open = false;
        h.t.resize(width, 780);
        h.wait(1);
        const pill = h.a.view.composer_anchor orelse return error.MissingComposer;
        const ring = h.t.findText("23%") orelse return error.MissingRing;
        var left = pill.x;
        for ([_][]const u8{ "Merge back", "Archive", "Remove" }) |name| {
            const r = try h.below(name);
            try testing.expect(r.w >= 20 and r.x >= left);
            // Whole, and clear of the rings after them.
            try testing.expect(r.x + r.w <= ring.x);
            left = r.x + r.w;
        }
        // Its own name, letters and digits, isn't in the footer.
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (n.rect.y >= pill.y + pill.h) try testing.expect(std.mem.indexOf(u8, tx.str, "3f9c2a7b") == null),
            else => {},
        };
    }
}

test "ux composer: Archive, Remove and Discard anyway each send their own command, as words and as icons" {
    for ([_]f32{ 1200, 520 }) |width| {
        const wide = width > 1000;
        var h: Harness = undefined;
        try h.init("copy");
        defer h.deinit();
        if (!wide) h.a.view.sidebar_open = false;
        h.t.resize(width, 780);
        // Only the answer to Remove says the work is nowhere else.
        try h.connect(
            \\{"GraffWorktreeAction":{"$seq":[
            \\ {"outcome":"failed","message":"✗ your working tree has uncommitted changes"},
            \\ {"outcome":"kept","message":"kept /work/fieldnotes/.graff/worktrees/3f9c2a7be01d84c6 — has changes"},
            \\ {"outcome":"kept","message":"kept /work/fieldnotes/.graff/worktrees/3f9c2a7be01d84c6 — 2 commits ONLY on this branch"},
            \\ {"outcome":"done","message":"✓ removed /work/fieldnotes/.graff/worktrees/3f9c2a7be01d84c6"}]}}
        );
        h.wait(1);
        if (wide) {
            try testing.expect(h.t.hasText("Merge back"));
        } else try testing.expect(!h.t.hasText("Archive") and !h.t.hasText("Remove"));
        for ([_][2][]const u8{
            .{ "Merge back", "merge" },
            .{ "Archive", "archive" },
            .{ "Remove", "remove" },
            .{ "Discard anyway", "discard" },
        }, 1..) |x, presses| {
            if (presses < 4) {
                try testing.expectError(error.MissingControl, h.below("Discard anyway"));
            } else try testing.expectEqual(wide, h.t.hasText("Discard anyway"));
            const r = try h.below(x[0]);
            h.t.click(r.x + r.w / 2, r.y + r.h / 2);
            // Away, so no tooltip shows a name an icon doesn't.
            h.t.moveTo(5, 5);
            // The answer comes, and the actions work again.
            h.wait(1);
            var buf: [96]u8 = undefined;
            const params = try std.fmt.bufPrint(&buf, "\"params\":{{\"chatId\":\"copy\",\"action\":\"{s}\"}}", .{x[1]});
            try testing.expectEqual(presses, h.sent("\"GraffWorktreeAction\"", ""));
            try testing.expectEqual(@as(usize, 1), h.sent("\"GraffWorktreeAction\"", params));
        }
    }
}

test "ux composer: a worktree's answer is a full sentence above the message box" {
    const graff = @import("app_graff_worktree.zig");
    var h: Harness = undefined;
    try h.init("copy");
    defer h.deinit();
    const Case = struct { outcome: graff.Outcome, says: []const u8, shown: []const u8 };
    for ([_]Case{
        .{ .outcome = .failed, .says = "✗ your working tree has uncommitted changes — commit or stash them first, then `graff worktree merge 3f9c2a7be01d84c6`", .shown = "Your project has uncommitted changes. Commit or stash them, then merge back." },
        .{ .outcome = .done, .says = "✓ landed 3f9c2a7be01d84c6 → current branch as one commit, removed the worktree", .shown = "Merged into your project's current branch as one commit. This copy was removed." },
    }) |case| {
        h.a.graff_worktree.busy = try testing.allocator.dupe(u8, "copy");
        h.a.graff_worktree.busy_tree = try testing.allocator.dupe(u8, "/work/fieldnotes/.graff/worktrees/3f9c2a7be01d84c6");
        graff.apply(&h.a, "copy", case.outcome, case.says);
        h.wait(1);
        try testing.expectEqualStrings(case.shown, h.a.noticeText() orelse return error.MissingNotice);
        try testing.expectEqual(case.outcome == .done, h.a.notice_calm);
        const at = h.t.findText(case.shown) orelse return error.MissingNotice;
        const pill = h.a.view.composer_anchor orelse return error.MissingComposer;
        try testing.expect(at.y < pill.y + pill.h and at.x + at.w <= h.t.size.w);
    }
}

test "ux composer: the account ring loads without opening Settings, for the chat's own computer" {
    for ([_][]const u8{ "plan", "plan-far" }) |chat| {
        var h: Harness = undefined;
        try h.init(chat);
        defer h.deinit();
        h.a.transcript.tokens = 86_000;
        h.a.transcript.window = 200_000;
        try h.connect(
            \\{"ListAgentAccounts":{"accounts":[{"id":"one","harness":"claude-code","email":"ada@example.test","active":true,"switchable":true,
            \\ "usageWindows":[{"label":"5h","usedFraction":0.38,"resetsAt":"2099-01-01T00:00:00Z"}]}],"warnings":[]}}
        );
        h.wait(0.3);
        _ = h.a.engine.pump();
        h.wait(1);
        const far = std.mem.eql(u8, chat, "plan-far");
        try testing.expect(h.sent("\"ListAgentAccounts\"", if (far) "\"targetDeviceId\":\"e\"" else "") > 0);
        const account = h.t.findText("38%") orelse return error.MissingAccountRing;
        // Two rings: each says which it is.
        try testing.expect(std.mem.indexOf(u8, h.tooltipAt(account), "account limit") != null);
        var context = false;
        for (h.t.ctx.a11y_items.items) |item| {
            if (std.mem.eql(u8, item.label, "Context, 43% full")) context = true;
        }
        try testing.expect(context);
    }
}

test "ux composer: one computer's account limits must not show for a chat on another" {
    var h: Harness = undefined;
    try h.init("plan");
    defer h.deinit();
    h.a.engine.hold = true;
    try h.connect(
        \\{"ListAgentAccounts":{"$seq":[
        \\ {"accounts":[{"id":"one","harness":"claude-code","email":"ada@example.test","active":true,"switchable":true,
        \\  "usageWindows":[{"label":"5h","usedFraction":0.38,"resetsAt":"2099-01-01T00:00:00Z"}]}],"warnings":[]},
        \\ {"accounts":[{"id":"two","harness":"claude-code","email":"grace@example.test","active":true,"switchable":true,
        \\  "usageWindows":[{"label":"5h","usedFraction":0.71,"resetsAt":"2099-01-01T00:00:00Z"}]}],"warnings":[]}]}}
    );
    h.wait(0.3);
    try testing.expectEqual(@as(usize, 1), h.sent("\"ListAgentAccounts\"", ""));
    // To the chat on the other computer, by its row, before the answer.
    const row = for (h.t.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, "Plan far")) break h.t.ctx.node(item.node_index).rect;
    } else return error.MissingRow;
    h.t.click(row.x + row.w / 2, row.y + row.h / 2);
    h.wait(0.3);
    try testing.expectEqualStrings("plan-far", h.a.selected orelse return error.NoChatOpen);
    // The first computer answers, too late.
    try h.release();
    try testing.expect(!h.t.hasText("38%"));
    try testing.expectEqual(@as(usize, 2), h.sent("\"ListAgentAccounts\"", ""));
    try testing.expectEqual(@as(usize, 1), h.sent("\"ListAgentAccounts\"", "\"targetDeviceId\":\"e\""));
    // Then the chat's own.
    try h.release();
    try testing.expect(h.t.hasText("71%"));
    try testing.expect(!h.t.hasText("38%"));
}

test "ux composer: the context card counts once, and says what happens when it fills up" {
    for ([_]bool{ false, true }) |nearly_full| {
        var h: Harness = undefined;
        try h.init("near");
        defer h.deinit();
        h.a.transcript.tokens = if (nearly_full) 160_000 else 46_000;
        h.a.transcript.window = 200_000;
        h.wait(1);
        const ring = h.t.findText(if (nearly_full) "80%" else "23%") orelse return error.MissingRing;
        h.t.moveTo(ring.x + 2, ring.y + 4);
        h.wait(1);
        try testing.expect(h.t.hasText("Context") and h.t.hasText("of 200k"));
        try testing.expect(!h.t.containsText("free of 200k"));
        try testing.expect(!h.t.containsText("tokens remaining"));
        // The agent never reported one.
        try testing.expect(!h.t.containsText("Prompt cache"));
        try testing.expectEqual(nearly_full, h.t.containsText("When this fills up"));
        const card = h.a.view.context.card orelse return error.MissingCard;
        try testing.expect(card.y >= 0 and card.y + card.h <= ring.y);
    }
}

// Look only along the notice's line above the composer. Other clocks and
// warnings (for example, a failed chat in the sidebar) don't belong to it.
fn noticeIcon(h: *Harness, row: ui.Rect, comptime name: []const u8) bool {
    const pill = h.a.view.composer_anchor orelse return false;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .image => |image| {
            const r = node.rect;
            const cy = r.y + r.h / 2;
            if (cy < row.y or cy > row.y + row.h or r.x < pill.x or r.x > pill.x + pill.w) continue;
            if (image.source == .encoded and std.mem.eql(u8, image.source.encoded, @import("icons_svg").get(name))) return true;
        },
        else => {},
    };
    return false;
}

test "ux next: only failed notices have a warning and progress has no clock" {
    var h: Harness = undefined;
    try h.init("near");
    defer h.deinit();
    for ([_][]const u8{ "The notes are up to date.", "Waiting for the host to reply…" }) |text| {
        h.a.setCalmNotice(text);
        h.wait(0.5);
        const row = h.t.findText(text) orelse return error.MissingNotice;
        try testing.expect(!noticeIcon(&h, row, "clock-circle"));
        try testing.expect(!noticeIcon(&h, row, "danger-triangle"));
    }
    const failure = "Could not save the notes: the host is offline.";
    h.a.setNotice(failure);
    h.wait(0.5);
    const row = h.t.findText(failure) orelse return error.MissingNotice;
    try testing.expect(noticeIcon(&h, row, "danger-triangle"));
    try testing.expect(!noticeIcon(&h, row, "clock-circle"));
}

test "ux composer: the terminal shortcut with nothing to show isn't an error, and names the bar to turn on" {
    var h: Harness = undefined;
    try h.init("near");
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    @import("app_actions.zig").toggleDock(&h.a);
    try testing.expect(h.a.notice_calm);
    try testing.expect(std.mem.indexOf(u8, h.a.noticeText().?, "Actions bar") != null);
    // The bar is on: its actions are in sight.
    h.a.settings.applyUiMode(.developer);
    @import("app_actions.zig").toggleDock(&h.a);
    try testing.expect(h.a.notice_calm);
    try testing.expect(std.mem.indexOf(u8, h.a.noticeText().?, "Actions bar") == null);
}

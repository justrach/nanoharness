//! The breakers' tests for docs/test-plans/changes-review-notes.md: what a
//! person ticks and writes while reviewing changes, at the edges. Made-up
//! chats and diffs only.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const panels = @import("app_panels.zig");
const optimistic = @import("app_optimistic.zig");
const view_diffs = @import("view_diffs.zig");
const testing = std.testing;

/// Two hunks: a line of each is L11 and L41.
const file_one =
    \\diff --git a/src/one.zig b/src/one.zig
    \\--- a/src/one.zig
    \\+++ b/src/one.zig
    \\@@ -10,3 +10,4 @@ fn one() void {
    \\ const keep_one = 1;
    \\-const old_one = 2;
    \\+const new_one = 2;
    \\+const more_one = 3;
    \\ return_one();
    \\@@ -40,2 +41,2 @@ fn oneLater() void {
    \\-old_tail_one();
    \\+new_tail_one();
    \\ end_one();
    \\
;

/// The same file with one more edit: its last added line reads 4, not 3.
const file_one_changed =
    \\diff --git a/src/one.zig b/src/one.zig
    \\--- a/src/one.zig
    \\+++ b/src/one.zig
    \\@@ -10,3 +10,4 @@ fn one() void {
    \\ const keep_one = 1;
    \\-const old_one = 2;
    \\+const new_one = 2;
    \\+const more_one = 4;
    \\ return_one();
    \\@@ -40,2 +41,2 @@ fn oneLater() void {
    \\-old_tail_one();
    \\+new_tail_one();
    \\ end_one();
    \\
;

const file_two =
    \\diff --git a/src/two.zig b/src/two.zig
    \\--- a/src/two.zig
    \\+++ b/src/two.zig
    \\@@ -5,2 +5,2 @@ fn two() void {
    \\-old_two();
    \\+new_two();
    \\ end_two();
    \\
;

const two_files = file_one ++ file_two;

/// file_one with a last line wider than the panel, so it scrolls sideways.
const file_one_wide = file_one ++
    \\@@ -90,1 +91,2 @@
    \\ far_down();
    \\+a_made_up_line_that_goes_on_and_on_well_past_the_right_edge_of_the_panel_so_that_this_file_has_to_scroll_sideways_to_be_read_in_full_by_anyone_who_looks();
    \\
;

const file_first =
    \\diff --git a/src/a_first.zig b/src/a_first.zig
    \\--- a/src/a_first.zig
    \\+++ b/src/a_first.zig
    \\@@ -1,1 +1,2 @@
    \\ here_first();
    \\+and_new();
    \\
;

/// Blocks that read the same, with the same lines either side: the "}" of
/// `first` and of `second` is the line one past the hunk's first number.
fn twinBlocks(comptime first: u32, comptime second: ?u32) []const u8 {
    return std.fmt.comptimePrint(
        \\diff --git a/src/twin.zig b/src/twin.zig
        \\--- a/src/twin.zig
        \\+++ b/src/twin.zig
        \\@@ -{0d},2 +{0d},3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
    , .{first}) ++ if (second) |no| std.fmt.comptimePrint(
        \\@@ -{0d},2 +{0d},3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
    , .{no}) else "";
}

const Harness = struct {
    a: App,
    t: ui.Tester,
    truncated: bool = false,
    buf: [300]u8 = undefined,

    fn initApp(h: *Harness) void {
        @import("theme.zig").registerFonts();
        h.truncated = false;
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = true;
    }

    fn init(h: *Harness, width: f32, patch: []const u8) !void {
        h.initApp();
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"a","deviceId":"made-up","cwd":"/synthetic/project","title":"First notes","archived":false,"createdAt":"2026-10-05T00:00:00Z"},
            \\ {"id":"b","deviceId":"made-up","cwd":"/synthetic/project","title":"Second notes","archived":false,"createdAt":"2026-10-04T00:00:00Z"},
            \\ {"id":"c","deviceId":"made-up","cwd":"/synthetic/project","title":"Third notes","archived":false,"createdAt":"2026-10-03T00:00:00Z"}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.a.openChat("a", null);
        try h.serve(patch);
        h.a.engine.state = .connected;
        try h.showChanges(width);
    }

    /// Only the data directory survives a restart. Deliver the first WatchChats
    /// snapshot through the app, including its normal tab restoration.
    fn launch(h: *Harness, tmp: *testing.TmpDir, host_a: []const u8) !void {
        const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(dir);
        var env = std.process.Environ.Map.init(testing.allocator);
        defer env.deinit();
        try env.put("HARNESS_DATA_DIR", dir);
        h.initApp();
        errdefer h.a.deinit();
        h.a.settings = .open(testing.allocator, testing.io, &env);
        h.a.account.scope = .synced;
        try h.serve(two_files);
        h.a.engine.state = .connected;
        h.a.engine.hold = true;
        App.stateChanged(&h.a, .connected);
        h.a.engine.hold = false;
        try h.chatSnapshot(host_a, "/synthetic/project");
        if (h.a.selected == null) h.a.openChat("a", null);
        try h.showChanges(1440);
    }

    fn chatSnapshot(h: *Harness, host_a: []const u8, cwd_b: []const u8) !void {
        const watch = h.a.w_chats.id orelse return error.MissingChatWatch;
        var buf: [512]u8 = undefined;
        try h.a.engine.mux.dispatch(try std.fmt.bufPrint(&buf,
            \\{{"id":{d},"item":[
            \\ {{"id":"a","deviceId":"{s}","cwd":"/synthetic/project","title":"First notes"}},
            \\ {{"id":"b","deviceId":"made-up","cwd":"{s}","title":"Second notes"}}
            \\]}}
        , .{ watch, host_a, cwd_b }));
    }

    fn showChanges(h: *Harness, width: f32) !void {
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = width, .height = 900, .dark = true });
        errdefer h.t.deinit();
        h.rest();
        panels.addDiffsTab(&h.a);
        h.rest();
        try testing.expect(h.a.panels.diff != null);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn serve(h: *Harness, patch: []const u8) !void {
        try h.serveWith(patch, null);
    }

    /// What the engine answers from now on. `refusal` is why it refuses to
    /// change a chat, if it does.
    fn serveWith(h: *Harness, patch: []const u8, refusal: ?[]const u8) !void {
        const gpa = testing.allocator;
        var sum: [32]u8 = undefined;
        const got = .{
            .checkoutId = "checkout",
            .checksum = try std.fmt.bufPrint(&sum, "{x}", .{std.hash.Wyhash.hash(0, patch)}),
            .patch = patch,
            .truncated = h.truncated,
            .additions = 4,
            .deletions = 3,
        };
        const text = if (refusal) |why|
            try std.json.Stringify.valueAlloc(gpa, .{ .GetCheckoutDiff = got, .FocusChat = .{ .ok = true }, .Mutate = .{ .@"$err" = why }, .DiscardWorkingTree = .{ .@"$err" = why } }, .{})
        else
            try std.json.Stringify.valueAlloc(gpa, .{ .GetCheckoutDiff = got, .FocusChat = .{ .ok = true }, .Mutate = .{ .ok = true }, .DiscardWorkingTree = .{ .ok = true } }, .{});
        defer gpa.free(text);
        const next = try std.json.parseFromSlice(std.json.Value, gpa, text, .{ .allocate = .alloc_always });
        if (h.a.engine.scene) |*old| old.deinit();
        h.a.engine.scene = next;
    }

    fn rest(h: *Harness) void {
        h.t.settle(0.4);
        h.t.frame();
        h.t.frame();
        h.t.settle(0.4);
    }

    /// Delivers the held answer that has `words` in it, and no other.
    fn release(h: *Harness, words: []const u8) !void {
        const e = &h.a.engine;
        const at = for (e.held.items, 0..) |text, i| {
            if (std.mem.indexOf(u8, text, words) != null) break i;
        } else return error.NoSuchAnswer;
        try e.queued.ensureUnusedCapacity(e.gpa, 1);
        e.queued.appendAssumeCapacity(e.held.orderedRemove(at));
        h.rest();
    }

    fn goTo(h: *Harness, chat: []const u8) !void {
        h.a.openChat(chat, null);
        h.rest();
        try testing.expectEqualStrings(chat, h.a.selected.?);
    }

    /// The diff changes while its chat is open, as the watch would say.
    fn changeDiff(h: *Harness, patch: []const u8) !void {
        try h.serve(patch);
        panels.fetchDiff(&h.a);
        h.rest();
    }

    fn inPanel(h: *Harness, words: []const u8) ?ui.Rect {
        const chrome = h.a.view.chrome;
        const left = chrome.x + chrome.width - chrome.host_width - 1;
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (n.rect.x >= left and std.mem.indexOf(u8, tx.str, words) != null) return n.rect,
            else => {},
        };
        return null;
    }

    fn clickRect(h: *Harness, r: ui.Rect) void {
        h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        h.rest();
    }

    /// Presses what assistive technology calls `label`, the `nth` drawn.
    fn press(h: *Harness, label: []const u8, nth: usize) !void {
        h.clickRect((h.labelled(label, nth)) orelse return error.ControlMissing);
    }

    fn labelled(h: *Harness, label: []const u8, nth: usize) ?ui.Rect {
        var left = nth;
        for (h.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, label)) {
            if (left == 0) return h.t.ctx.nodes.items[item.node_index].rect;
            left -= 1;
        };
        return null;
    }

    /// The colour the side panel draws `words` in.
    fn colour(h: *Harness, words: []const u8) ?ui.Color {
        const chrome = h.a.view.chrome;
        const left = chrome.x + chrome.width - chrome.host_width - 1;
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (n.rect.x >= left and std.mem.eql(u8, tx.str, words)) return tx.color,
            else => {},
        };
        return null;
    }

    fn ticked(h: *Harness, path: []const u8) !bool {
        const d = h.a.panels.diff orelse return error.DiffMissing;
        for (d.files) |f| if (std.mem.eql(u8, f.path, path)) return panels.isReviewed(&h.a.panels, f);
        return error.FileMissing;
    }

    /// Presses the "+" beside the `nth` line drawn that reads `code`.
    fn startCommentAt(h: *Harness, code: []const u8, nth: usize) !void {
        const chrome = h.a.view.chrome;
        const edge = chrome.x + chrome.width - chrome.host_width - 1;
        var left = nth;
        const r = for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (n.rect.x >= edge and std.mem.eql(u8, tx.str, code)) {
                if (left == 0) break n.rect;
                left -= 1;
            },
            else => {},
        } else return error.LineMissing;
        h.t.click(r.x - 12 - 14, r.y + r.h / 2);
        h.rest();
    }

    fn startComment(h: *Harness, code: []const u8) !void {
        try h.startCommentAt(code, 0);
    }

    fn write(h: *Harness, words: []const u8) void {
        h.t.typeText(words);
        h.rest();
    }

    fn save(h: *Harness) !void {
        try h.t.clickText("Save");
        h.rest();
    }

    fn comment(h: *Harness, code: []const u8, words: []const u8) !void {
        try h.startComment(code);
        h.write(words);
        try h.save();
    }

    fn expectBetween(h: *Harness, words: []const u8, above: []const u8, below: []const u8) !void {
        const top = h.inPanel(above) orelse return error.LineAboveMissing;
        const bottom = h.inPanel(below) orelse return error.LineBelowMissing;
        const at = h.inPanel(words) orelse return error.WordsMissing;
        try testing.expect(at.y >= top.y + top.h);
        try testing.expect(at.y + at.h <= bottom.y);
    }

    fn addToChat(h: *Harness) !void {
        const count = h.a.panels.diff_comments.items.len;
        var buf: [64]u8 = undefined;
        try h.press(try std.fmt.bufPrint(&buf, "Add {d} comment{s} to chat", .{ count, if (count == 1) "" else "s" }), 0);
    }

    fn expectMessage(h: *Harness, words: []const u8) !void {
        if (std.mem.indexOf(u8, h.a.composer.text(), words) != null) return;
        std.debug.print("message box: \"{s}\", looking for \"{s}\"\n", .{ h.a.composer.text(), words });
        return error.NotInTheMessage;
    }

    /// The box where the message is written has the keyboard.
    fn expectMessageBoxHasKeys(h: *Harness) !void {
        try testing.expect(h.a.view.composer_id != 0);
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    }

    fn strike(h: *Harness, words: []const u8) void {
        for (words, 0..) |ch, i| {
            const key: ui.Shortcut = .{ .key = std.ascii.toLower(ch), .shift = std.ascii.isUpper(ch) };
            const field = h.t.ctx.focused_text != null;
            if (!field and h.t.shortcut(key)) {
                h.rest();
                continue;
            }
            h.t.typeText(words[i .. i + 1]);
            h.rest();
        }
    }

    fn strikeReturn(h: *Harness) void {
        if (!h.t.shortcut(.{ .key = ui.Shortcut.enter })) h.t.key(.enter);
        h.rest();
    }

    /// The chat list as the engine sends it: an archived chat's id is
    /// followed by "!".
    fn list(h: *Harness, ids: []const []const u8) !void {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        for (ids, 0..) |id, i| try text.print(testing.allocator, "{s}{{\"id\":\"{s}\",\"deviceId\":\"made-up\",\"cwd\":\"/synthetic/project\",\"title\":\"Notes {s}\",\"archived\":{},\"createdAt\":\"2026-10-04T00:00:00Z\"}}", .{
            if (i == 0) "[" else ",", id[0..1], id[0..1], std.mem.endsWith(u8, id, "!"),
        });
        try text.appendSlice(testing.allocator, if (ids.len == 0) "[]" else "]");
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator, text.items, .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        optimistic.reconcileChats(&h.a);
        panels.chatsArrived(&h.a);
        h.rest();
    }

    /// The sessions as the engine sends them.
    fn sessions(h: *Harness, text: []const u8) !void {
        const got = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
        defer got.deinit();
        try h.a.sessions.replace(got.value);
        panels.turnSeen(&h.a);
        h.rest();
    }

    /// The engine's word on the folder, as its watch sends it.
    fn word(h: *Harness, checkout: []const u8, folder: []const u8, sum: []const u8) !void {
        const watch = h.a.panels.w_diffs orelse return error.NotWatched;
        var buf: [300]u8 = undefined;
        try h.a.engine.mux.dispatch(try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"item\":[{{\"checkoutId\":\"{s}\",\"cwd\":\"{s}\",\"checksum\":\"{s}\"}}]}}", .{ watch, checkout, folder, sum }));
        h.rest();
    }

    /// The checksum `serve` gives a patch.
    fn sumOf(h: *Harness, patch: []const u8) ![]const u8 {
        return try std.fmt.bufPrint(&h.buf, "{x}", .{std.hash.Wyhash.hash(0, patch)});
    }

    /// The engine can't give a diff from now on, and says `why`.
    fn refuseDiff(h: *Harness, why: []const u8) !void {
        const text = try std.json.Stringify.valueAlloc(testing.allocator, .{ .GetCheckoutDiff = .{ .@"$err" = why }, .FocusChat = .{ .ok = true } }, .{});
        defer testing.allocator.free(text);
        const next = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{ .allocate = .alloc_always });
        if (h.a.engine.scene) |*old| old.deinit();
        h.a.engine.scene = next;
    }

    /// `file_one` read in `scope`, and the engine's first word on its folder.
    /// The watch stays open, as it does in the app.
    fn readIn(h: *Harness, scope: panels.Scope) !void {
        h.a.engine.hold = true;
        h.a.panels.scope = scope;
        panels.showTab(&h.a, h.a.panels.active);
        try h.release("src/one.zig");
        try h.word("checkout", "/synthetic/project", try h.sumOf(file_one));
        h.a.engine.hold = false;
        // Only the working tree's own diff has the folder's checksum.
        if (scope != .workingTree) try h.release("src/one.zig");
        try testing.expect(h.inPanel("src/one.zig") != null);
    }

    fn asked(h: *Harness) usize {
        var n: usize = 0;
        for (h.a.engine.sent.items) |frame| n += @intFromBool(std.mem.indexOf(u8, frame, "\"GetCheckoutDiff\"") != null);
        return n;
    }

    /// How often a folder was listened to, on the chat's own computer each
    /// time.
    fn watches(h: *Harness) !usize {
        var n: usize = 0;
        for (h.a.engine.sent.items) |frame| if (std.mem.indexOf(u8, frame, "\"WatchCheckoutDiffs\"") != null) {
            n += 1;
            if (std.mem.indexOf(u8, frame, "\"targetDeviceId\":\"made-up\"") == null) return error.AnotherComputer;
        };
        return n;
    }

    /// The connection is gone: a call fails at once from here on.
    fn offline(h: *Harness) void {
        h.a.engine.mux.failAll("disconnected");
        for (h.a.engine.queued.items) |q| h.a.engine.gpa.free(q);
        h.a.engine.queued.clearRetainingCapacity();
        if (h.a.engine.scene) |*old| old.deinit();
        h.a.engine.scene = null;
        h.a.engine.state = .connecting;
        App.stateChanged(&h.a, .connecting);
        h.rest();
    }

    /// Deletes a chat as the dialog does, once its question is answered.
    fn delete(h: *Harness, id: []const u8) void {
        optimistic.deleteChat(&h.a, id);
        h.a.tabs.forget(id);
        if (h.a.selected) |now| if (std.mem.eql(u8, now, id)) h.a.select("b", null);
        h.rest();
    }

    /// A tick and a comment in the open chat.
    fn review(h: *Harness) !void {
        try h.press("Mark reviewed src/one.zig", 0);
        try h.comment("new_tail_one();", "Say why it moved");
        try testing.expect(h.t.hasText("1/2 reviewed"));
    }

    fn expectReview(h: *Harness, there: bool) !void {
        try testing.expect(h.t.hasText(if (there) "1/2 reviewed" else "0/2 reviewed"));
        try testing.expectEqual(there, h.inPanel("Say why it moved") != null);
    }
};

// ---- Restart recovery (docs/test-plans/review-recovery.md) ----

const WorkInProgress = struct {
    path: []const u8,
    note: []const u8,
    draft: []const u8,

    fn write(comptime work: WorkInProgress, h: *Harness) !void {
        try h.press("Mark reviewed " ++ work.path, 0);
        try h.comment("new_tail_one();", work.note);
        try h.startComment("const new_one = 2;");
        h.write(work.draft);
        try work.expectBack(h);
    }

    fn expectBack(work: WorkInProgress, h: *Harness) !void {
        try testing.expect(h.t.hasText("1/2 reviewed"));
        try testing.expect(try h.ticked(work.path));
        try testing.expectEqual(@as(usize, 1), h.a.panels.diff_comments.items.len);
        try h.expectBetween(work.note, "new_tail_one();", "end_one();");
        const draft = &(h.a.panels.comment_draft orelse return error.MissingDraft);
        try testing.expectEqualStrings(work.draft, draft.text.text());
        try h.expectBetween(work.draft, "const new_one = 2;", "const more_one = 3;");
        try testing.expectEqualStrings("", h.a.composer.text());
    }
};

const first_review: WorkInProgress = .{ .path = "src/one.zig", .note = "Check the tail", .draft = "First thought" };
const second_review: WorkInProgress = .{ .path = "src/two.zig", .note = "Explain the call", .draft = "Second thought" };

fn expectEmptyReview(h: *Harness) !void {
    try testing.expect(h.t.hasText("0/2 reviewed"));
    try testing.expectEqual(@as(usize, 0), h.a.panels.diff_comments.items.len);
    try testing.expect(h.a.panels.comment_draft == null);
    try testing.expectEqualStrings("", h.a.composer.text());
}

fn leaveTwoReviews(tmp: *testing.TmpDir) !void {
    var h: Harness = undefined;
    try h.launch(tmp, "made-up");
    defer h.deinit();
    try first_review.write(&h);
    try h.goTo("b");
    try expectEmptyReview(&h);
    try second_review.write(&h);
    for (h.a.engine.sent.items) |frame| {
        for ([_]WorkInProgress{ first_review, second_review }) |work| {
            try testing.expect(std.mem.indexOf(u8, frame, work.note) == null);
            try testing.expect(std.mem.indexOf(u8, frame, work.draft) == null);
        }
    }
}

test "ux next: Changes restores local reviews by chat and host" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try leaveTwoReviews(&tmp);
    {
        var h: Harness = undefined;
        try h.launch(&tmp, "made-up");
        defer h.deinit();
        try testing.expectEqualStrings("b", h.a.selected.?);
        try second_review.expectBack(&h);
        try h.goTo("a");
        try first_review.expectBack(&h);
        try h.changeDiff(file_one_changed ++ file_two);
        try testing.expect(!try h.ticked("src/one.zig"));
    }
    var other: Harness = undefined;
    try other.launch(&tmp, "another-host");
    defer other.deinit();
    try other.goTo("a");
    try expectEmptyReview(&other);
    try other.goTo("b");
    try second_review.expectBack(&other);
}

test "ux next: Changes never relabels open or parked reviews when chats move" {
    for ([_]bool{ false, true }) |open_a| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        {
            var h: Harness = undefined;
            try h.launch(&tmp, "made-up");
            defer h.deinit();
            try h.chatSnapshot("made-up", "/synthetic/other");
            h.rest();
            try first_review.write(&h);
            try h.goTo("b");
            try second_review.write(&h);
            if (open_a) try h.goTo("a");

            // Same IDs and identical diffs. Only a's device and b's folder change.
            try h.chatSnapshot("another-host", "/synthetic/project");
            h.rest();
            try expectEmptyReview(&h);
            // Leave the parked review unopened until after shutdown.
        }
        var back: Harness = undefined;
        try back.launch(&tmp, "another-host");
        defer back.deinit();
        try testing.expectEqualStrings(if (open_a) "a" else "b", back.a.selected.?);
        try expectEmptyReview(&back);
        try back.goTo(if (open_a) "b" else "a");
        try expectEmptyReview(&back);
    }
}

test "ux next: Changes never revives a cleared or deleted review" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try leaveTwoReviews(&tmp);
    {
        var h: Harness = undefined;
        try h.launch(&tmp, "made-up");
        defer h.deinit();
        try second_review.expectBack(&h);
        try h.goTo("a");
        try first_review.expectBack(&h);
        try h.press("Cancel", 0);
        try h.press("Delete comment", 0);
        try h.press("Reviewed src/one.zig", 0);
        try expectEmptyReview(&h);
        h.delete("b");
        try testing.expect(h.a.findChat("b") == null);
    }
    // Even a fresh chat list containing the deleted id must start clean.
    var back: Harness = undefined;
    try back.launch(&tmp, "made-up");
    defer back.deinit();
    try back.goTo("a");
    try expectEmptyReview(&back);
    try back.goTo("b");
    try expectEmptyReview(&back);
}

// ---- Surviving mutants ----

test "ux review: a comment box left empty is not kept with its chat" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.startComment("const new_one = 2;");
    h.write("  ");
    try h.goTo("b");
    try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
    try h.goTo("a");
    try testing.expect(h.inPanel("Comment on L") == null);
}

test "ux review: coming back to a half-written comment leaves the keyboard with the message box" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.startComment("const new_one = 2;");
    h.write("Half a thought");
    h.a.view.focus_composer = true;
    h.rest();
    try h.goTo("b");
    try h.goTo("a");
    try h.expectBetween("Half a thought", "const new_one = 2;", "const more_one = 3;");
    h.write("look here");
    try testing.expectEqualStrings("look here", h.a.composer.text());
    try testing.expectEqualStrings("Half a thought", h.a.panels.comment_draft.?.text.text());
}

test "ux review: a comment on a hunk is still on the hunk after a visit, and says which" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Add hunk comment", 0);
    h.write("Split this up");
    try h.save();
    try h.goTo("b");
    try h.goTo("a");
    try h.expectBetween("Split this up", "@@ -10,3 +10,4 @@", "const keep_one = 1;");
    try h.addToChat();
    try h.expectMessage("- `src/one.zig` (@@ -10,3 +10,4 @@ fn one() void {) — Split this up");
}

test "ux review: a comment on a hunk stays with the line that hunk changed" {
    var h: Harness = undefined;
    try h.init(1440,
        \\diff --git a/src/hunk.zig b/src/hunk.zig
        \\--- a/src/hunk.zig
        \\+++ b/src/hunk.zig
        \\@@ -30,2 +30,3 @@
        \\ common();
        \\+wanted();
        \\ last();
        \\
    );
    defer h.deinit();
    try h.press("Add hunk comment", 0);
    h.write("Split this up");
    try h.save();
    try h.goTo("b");
    // The unchanged line the hunk began with is in another hunk now.
    try h.serve(
        \\diff --git a/src/hunk.zig b/src/hunk.zig
        \\--- a/src/hunk.zig
        \\+++ b/src/hunk.zig
        \\@@ -30,2 +30,3 @@
        \\ common();
        \\+other();
        \\ between();
        \\@@ -40,2 +41,3 @@
        \\ things();
        \\+wanted();
        \\ last();
        \\
    );
    try h.goTo("a");
    try h.expectBetween("Split this up", "@@ -40,2 +41,3 @@", "last();");
}

test "ux review: adding comments keeps the message begun and the comment being written" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    h.a.composer.set("Please look at these:\n\n");
    try h.comment("const new_one = 2;", "  First thought ");
    try h.comment("new_two();", "Second thought");
    try h.startComment("new_tail_one();");
    h.write("Half a thought");
    try h.addToChat();
    try testing.expectEqualStrings(
        "Please look at these:\n- `src/one.zig:L11` — First thought\n- `src/two.zig:L5` — Second thought",
        h.a.composer.text(),
    );
    try h.expectBetween("Half a thought", "new_tail_one();", "end_one();");
}

test "ux review: the cross on a comment deletes that comment and no other" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.comment("const new_one = 2;", "First thought");
    try h.comment("new_two();", "Second thought");
    try h.press("Delete comment", 1);
    try testing.expect(h.inPanel("Second thought") == null);
    try testing.expect(h.inPanel("First thought") != null);
}

test "ux review: a file that changed after its tick is ticked again with one press" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Mark reviewed src/one.zig", 0);
    try h.changeDiff(file_one_changed ++ file_two);
    try testing.expect(!try h.ticked("src/one.zig"));
    try h.press("Mark reviewed src/one.zig", 0);
    try testing.expect(try h.ticked("src/one.zig"));
    try testing.expect(h.t.hasText("1/2 reviewed"));
}

test "ux review: Next unreviewed and n open a folded file they go to" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    panels.toggleFold(&h.a, "src/two.zig");
    h.rest();
    try testing.expect(!h.t.hasText("new_two();"));
    try h.t.clickText("Next unreviewed");
    h.rest();
    try testing.expect(h.t.hasText("Hunk 3/3"));
    try testing.expect(h.t.hasText("new_two();"));
    panels.toggleFold(&h.a, "src/one.zig");
    h.rest();
    try testing.expect(!h.t.hasText("new_tail_one();"));
    h.strike("n");
    try testing.expect(h.t.hasText("Hunk 1/3"));
    try testing.expect(h.t.hasText("new_tail_one();"));
}

test "ux review: Escape in the comment box throws away that comment" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.startComment("const new_one = 2;");
    h.write("Half a thought");
    try testing.expect(h.t.shortcut(.{ .key = ui.Shortcut.escape }));
    h.rest();
    try testing.expect(h.inPanel("Half a thought") == null);
    try testing.expect(h.a.panels.comment_draft == null);
    try testing.expectEqual(@as(usize, 0), h.a.panels.diff_comments.items.len);
}

test "ux review: Return after Save goes to the message box" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.comment("const new_one = 2;", "First thought");
    h.strikeReturn();
    try h.expectMessageBoxHasKeys();
    try testing.expectEqual(@as(usize, 1), h.a.panels.diff_comments.items.len);
}

test "ux review: Tab and Escape after a press in Changes do not go to the message box" {
    for ([_]u21{ ui.Shortcut.tab, ui.Shortcut.escape }) |key| {
        var h: Harness = undefined;
        try h.init(1440, two_files);
        defer h.deinit();
        try h.press("Mark reviewed src/one.zig", 0);
        try testing.expect(h.a.panels.keys_held);
        _ = h.t.shortcut(.{ .key = key });
        try testing.expect(h.t.ctx.focus != h.a.view.composer_id);
    }
}

test "ux review: a press outside Changes gives the message box the keyboard at once" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Mark reviewed src/one.zig", 0);
    try testing.expect(h.t.ctx.focus != h.a.view.composer_id);
    // The empty middle of the conversation.
    const chrome = h.a.view.chrome;
    h.t.click(chrome.x + (chrome.width - chrome.host_width) / 2, 300);
    h.rest();
    try h.expectMessageBoxHasKeys();
    h.strike("nr");
    try testing.expectEqualStrings("nr", h.a.composer.text());
    try testing.expect(h.t.hasText("Hunk 1/3"));
}

test "ux review: a letter pressed with a menu open does nothing to the review behind it" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    const menus = [_]*bool{ &h.a.panels.scope_menu, &h.a.view.updates_popover, &h.a.view.star_menu };
    for (menus) |menu| {
        h.t.ctx.focus = 0;
        menu.* = true;
        _ = h.t.shortcut(.{ .key = 'n' });
        menu.* = false;
        h.rest();
        try testing.expect(h.t.hasText("Hunk 1/3"));
    }
}

fn coverChanges(h: *Harness) !void {
    const browser = @import("app_browser.zig");
    browser.openBlank(&h.a);
    browser.settleFrame(&h.a);
    try testing.expectEqual(panels.TabKind.browser, h.a.panels.activeTab().?.kind);
}

test "ux review: with another tab over Changes its keys do nothing" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Mark reviewed src/one.zig", 0);
    try coverChanges(&h);
    h.rest();
    h.t.ctx.focus = 0;
    h.t.frame();
    _ = h.t.shortcut(.{ .key = 'r' });
    _ = h.t.shortcut(.{ .key = 'n' });
    try testing.expect(try h.ticked("src/one.zig"));
    try testing.expectEqual(@as(usize, 0), h.a.panels.selected_diff_hunk);
}

test "ux review: with Option or Control held the review's letters are not its own" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    for ([_]ui.Shortcut{ .{ .key = 'r', .alt = true }, .{ .key = 'r', .ctrl = true } }) |key| {
        h.t.ctx.focus = 0;
        _ = h.t.shortcut(key);
        try testing.expect(!try h.ticked("src/one.zig"));
    }
}

test "ux review: with nothing to review its letters go to the message" {
    var h: Harness = undefined;
    try h.init(1440, "");
    defer h.deinit();
    try testing.expect(h.t.hasText("No uncommitted changes"));
    // A press on the panel's empty middle.
    h.clickRect(h.inPanel("No uncommitted changes") orelse return error.TextMissing);
    h.strike("nice");
    try testing.expectEqualStrings("nice", h.a.composer.text());
}

test "ux review: characters past the function keys still type" {
    // An Arabic presentation form, a full-width letter, an emoji.
    for ([_]u21{ 0xFB50, 0xFF41, 0x1F642 }) |key| {
        try testing.expectEqual(view_diffs.KeyOwner.message_box, view_diffs.keyOwner(.{ .key = key }));
    }
}

test "ux review: r after ticking the second file unticks the second" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Mark reviewed src/two.zig", 0);
    try testing.expect(h.t.hasText("1/2 reviewed"));
    h.strike("r");
    try testing.expect(h.t.hasText("0/2 reviewed"));
    h.strike("p");
    try testing.expect(h.t.hasText("Hunk 2/3"));
}

test "ux review: a comment follows its line through one move after another" {
    var h: Harness = undefined;
    try h.init(1440, comptime twinBlocks(10, 20));
    defer h.deinit();
    try h.startCommentAt("shut();", 1);
    h.write("The second one");
    try h.save();
    try testing.expect(h.inPanel("L21") != null);
    try h.changeDiff(comptime twinBlocks(14, 24));
    try testing.expect(h.inPanel("L25") != null);
    try h.changeDiff(comptime twinBlocks(18, 28));
    try testing.expect(h.inPanel("L29") != null);
    try h.addToChat();
    try h.expectMessage("`src/twin.zig:L29` — The second one");
}

test "ux review: Next unreviewed finds the file under a long list of comments" {
    var patch: std.ArrayList(u8) = .empty;
    defer patch.deinit(testing.allocator);
    for (0..3) |file| {
        try patch.print(testing.allocator, "diff --git a/src/tall_{0d}.zig b/src/tall_{0d}.zig\n--- a/src/tall_{0d}.zig\n+++ b/src/tall_{0d}.zig\n@@ -1,45 +1,45 @@\n", .{file});
        for (0..45) |row| try patch.print(testing.allocator, " row_{d}_{d};\n", .{ file, row });
    }
    var h: Harness = undefined;
    try h.init(1440, patch.items);
    defer h.deinit();
    for (0..30) |i| {
        panels.openCommentDraft(&h.a, "src/tall_0.zig", 0, i, @intCast(i + 1));
        h.a.panels.comment_draft.?.text.set("A thought");
        panels.saveCommentDraft(&h.a);
    }
    h.rest();
    try h.t.clickText("Next unreviewed");
    h.rest();
    const button = h.t.findText("Next unreviewed") orelse return error.ButtonMissing;
    const row = h.t.findText("row_1_0;") orelse return error.NextFileNotInView;
    try testing.expect(row.y > button.y + button.h);
    try testing.expect(row.y + row.h < h.t.size.h - 60);
}

test "ux review: the chat list coming again keeps the reviews of chats still in it" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Mark reviewed src/one.zig", 0);
    try h.goTo("b");
    panels.chatsArrived(&h.a);
    try testing.expectEqual(@as(usize, 1), panels.keptReviews(&h.a.panels));
    // Nor does bringing back one that was never archived.
    h.a.setArchived("a", false);
    h.rest();
    try h.goTo("a");
    try testing.expect(h.t.hasText("1/2 reviewed"));
}

test "ux review: an answer to the last chat is not kept for a chat with Changes closed" {
    var h: Harness = undefined;
    try h.init(1440, file_one);
    defer h.deinit();
    h.a.engine.hold = true;
    panels.fetchDiff(&h.a);
    panels.toggleHost(&h.a);
    h.rest();
    try testing.expect(!h.a.panels.host_open);
    try h.goTo("b");
    try h.release("src/one.zig");
    try testing.expect(h.a.panels.diff == null);
}

test "ux review: a new tab opened while a diff loads is not left preparing one" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    h.a.engine.hold = true;
    panels.fetchDiff(&h.a);
    h.a.newTab();
    h.rest();
    try testing.expect(h.a.panels.host_open);
    try testing.expect(h.inPanel("Preparing diff…") == null);
}

test "ux review: a comment whose line has gone goes to the first of two hunks as near" {
    var h: Harness = undefined;
    try h.init(1440,
        \\diff --git a/src/near.zig b/src/near.zig
        \\--- a/src/near.zig
        \\+++ b/src/near.zig
        \\@@ -34,2 +34,3 @@
        \\ above();
        \\+gone();
        \\ below();
        \\
    );
    defer h.deinit();
    try h.comment("gone();", "Keep this");
    try h.changeDiff(
        \\diff --git a/src/near.zig b/src/near.zig
        \\--- a/src/near.zig
        \\+++ b/src/near.zig
        \\@@ -32,1 +32,2 @@
        \\ early();
        \\+earlier();
        \\@@ -36,1 +37,2 @@
        \\ late();
        \\+later();
        \\
    );
    try h.expectBetween("Keep this", "@@ -32,1 +32,2 @@", "early();");
}

test "ux review: a comment between two equal lines as near goes to the first" {
    var h: Harness = undefined;
    try h.init(1440, comptime twinBlocks(20, null));
    defer h.deinit();
    try h.comment("shut();", "The only one");
    try h.changeDiff(comptime twinBlocks(17, 23));
    try h.addToChat();
    try h.expectMessage("`src/twin.zig:L18` — The only one");
}

test "ux review: the same place in another file is another line" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    // Both are the third line of their file's first hunk.
    try h.startComment("const new_one = 2;");
    h.write("First thought");
    try h.startComment("end_two();");
    try testing.expect(h.inPanel("Comment on L6…") != null);
    try h.expectBetween("First thought", "const new_one = 2;", "const more_one = 3;");
    try testing.expectEqual(@as(usize, 1), h.a.panels.diff_comments.items.len);
}

test "ux review: a key pressed as Settings opens is not the review's" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    h.t.ctx.focus = 0;
    h.t.frame();
    const settings = @import("view_settings.zig");
    settings.open(&h.a);
    _ = h.t.shortcut(.{ .key = 'r' });
    settings.close(&h.a);
    h.rest();
    try testing.expect(h.t.hasText("0/2 reviewed"));
}

test "ux review: Return presses the button Tab went to after a tick" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Mark reviewed src/one.zig", 0);
    h.t.ctx.focus = for (h.t.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, "Next hunk")) break h.t.ctx.nodes.items[item.node_index].id;
    } else return error.ControlMissing;
    h.strikeReturn();
    try testing.expect(h.t.hasText("Hunk 2/3"));
}

test "ux review: ] and [ go one file on and one back" {
    var h: Harness = undefined;
    try h.init(1440, file_first ++ two_files);
    defer h.deinit();
    h.t.ctx.focus = 0;
    h.t.frame();
    h.strike("]");
    try testing.expect(h.t.hasText("Hunk 2/4"));
    h.strike("]");
    try testing.expect(h.t.hasText("Hunk 4/4"));
    h.strike("[");
    try testing.expect(h.t.hasText("Hunk 2/4"));
}

test "ux review: Return saves the comment and the next Return is the message box's" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.startComment("const new_one = 2;");
    h.write("First thought");
    h.t.key(.enter);
    h.rest();
    try testing.expectEqual(@as(usize, 1), h.a.panels.diff_comments.items.len);
    try testing.expect(h.a.panels.comment_draft == null);
    h.strikeReturn();
    try h.expectMessageBoxHasKeys();
}

test "ux review: words picked out in the conversation after a tick can be copied" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    const doc = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[
        \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the made-up module"}]},
        \\ {"id":"r","role":"assistant","status":"complete","parts":[{"id":"t","kind":"text","text":"The made-up module is tidy."}]}]}
    , .{});
    defer doc.deinit();
    try h.a.transcript.apply(doc.value);
    h.rest();
    try h.press("Mark reviewed src/one.zig", 0);
    try testing.expect(h.a.panels.keys_held);
    const line = h.t.findText("The made-up module is tidy.") orelse return error.TextMissing;
    h.t.drag(line.x + 2, line.y + line.h / 2, line.x + line.w - 4, line.y + line.h / 2);
    h.rest();
    try testing.expect(h.t.ctx.focus != h.a.view.composer_id);
    _ = h.t.shortcut(.{ .key = 'c', .cmd = true });
    try testing.expect(h.t.ctx.focus != h.a.view.composer_id);
}

// ---- Attacks that held ----

test "ux review: huge, right-to-left and combined text goes into the message whole" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    const rtl = "שלום — مرحبا بالعالم 👩‍👩‍👧 é";
    const huge = try testing.allocator.alloc(u8, 40_000);
    defer testing.allocator.free(huge);
    @memset(huge, 'x');
    try h.comment("const new_one = 2;", rtl);
    try h.comment("new_two();", huge);
    try h.goTo("b");
    try h.goTo("a");
    try h.addToChat();
    try h.expectMessage("`src/one.zig:L11` — " ++ rtl);
    try h.expectMessage(huge);
}

test "ux review: going back and forth before any answer comes keeps the review" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Mark reviewed src/one.zig", 0);
    try h.comment("new_tail_one();", "Say why it moved");
    h.a.engine.hold = true;
    for (0..3) |_| {
        try h.goTo("b");
        try h.goTo("a");
    }
    // Only the last visit's answer is this one's.
    while (h.a.engine.held.items.len > 0) {
        try h.a.engine.queued.append(h.a.engine.gpa, h.a.engine.held.orderedRemove(0));
        h.rest();
    }
    h.a.engine.hold = false;
    try testing.expect(h.t.hasText("1/2 reviewed"));
    try h.expectBetween("Say why it moved", "new_tail_one();", "end_one();");
    try testing.expectEqual(@as(usize, 1), h.a.panels.diff_comments.items.len);
}

test "ux review: a review outlives a diff that fails, and closing Changes and its tab" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Mark reviewed src/one.zig", 0);
    try h.startComment("new_tail_one();");
    h.write("Half a thought");
    // The next answer is an error.
    const failed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"GetCheckoutDiff":{"$err":"the made-up disk is gone"},"FocusChat":{"ok":true}}
    , .{ .allocate = .alloc_always });
    h.a.engine.scene.?.deinit();
    h.a.engine.scene = failed;
    panels.fetchDiff(&h.a);
    h.rest();
    try testing.expect(h.inPanel("the made-up disk is gone") != null);
    try h.goTo("b");
    try h.goTo("a");
    panels.closeTab(&h.a, h.a.panels.active);
    h.rest();
    try h.serve(two_files);
    panels.addDiffsTab(&h.a);
    h.rest();
    try testing.expect(h.t.hasText("1/2 reviewed"));
    try h.expectBetween("Half a thought", "new_tail_one();", "end_one();");
}

test "ux review: pressing Add twice adds the comments once" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.comment("const new_one = 2;", "First thought");
    const r = h.labelled("Add 1 comment to chat", 0) orelse return error.ControlMissing;
    h.t.doubleClick(r.x + r.w / 2, r.y + r.h / 2);
    h.rest();
    try testing.expectEqualStrings("- `src/one.zig:L11` — First thought", h.a.composer.text());
}

test "ux review: discarding that the engine refuses keeps the changes and the review" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Mark reviewed src/one.zig", 0);
    try h.comment("const new_one = 2;", "First thought");
    try h.serveWith(two_files, "the made-up checkout moved");
    try h.t.clickText("Discard all changes");
    h.rest();
    try h.t.clickText("Discard changes");
    h.rest();
    try testing.expect(h.t.hasText("the made-up checkout moved"));
    try testing.expect(h.t.hasText("1/2 reviewed"));
    try testing.expect(h.inPanel("First thought") != null);
}

// These failed when they were written.

test "ux review: a review comes back when the engine refuses to archive or delete its chat" {
    for ([_]bool{ true, false }) |archive| {
        var h: Harness = undefined;
        try h.init(1440, two_files);
        defer h.deinit();
        try h.press("Mark reviewed src/one.zig", 0);
        try h.comment("new_tail_one();", "Say why it moved");
        try h.goTo("b");
        try h.serveWith(two_files, "the made-up engine is busy");
        if (archive) h.a.setArchived("a", true) else @import("app_optimistic.zig").deleteChat(&h.a, "a");
        h.rest();
        // Refused: the chat is there as it was, so its review should be too.
        const chat = h.a.findChat("a") orelse return error.ChatNotPutBack;
        try testing.expect(!chat.archived);
        try h.goTo("a");
        try testing.expect(h.t.hasText("1/2 reviewed"));
        try h.expectBetween("Say why it moved", "new_tail_one();", "end_one();");
    }
}

test "ux review: a changed line keeps its comment though another line reads as it did" {
    var h: Harness = undefined;
    try h.init(1440,
        \\diff --git a/src/exits.zig b/src/exits.zig
        \\--- a/src/exits.zig
        \\+++ b/src/exits.zig
        \\@@ -10,2 +10,3 @@
        \\ first_way();
        \\+leave();
        \\ after_first();
        \\@@ -200,2 +201,3 @@
        \\ second_way();
        \\+leave();
        \\ after_second();
        \\
    );
    defer h.deinit();
    try h.startCommentAt("leave();", 1);
    h.write("Say goodbye first");
    try h.save();
    try h.expectBetween("Say goodbye first", "second_way();", "after_second();");
    // The agent changes that very line; the one 190 lines up is as it was.
    try h.changeDiff(
        \\diff --git a/src/exits.zig b/src/exits.zig
        \\--- a/src/exits.zig
        \\+++ b/src/exits.zig
        \\@@ -10,2 +10,3 @@
        \\ first_way();
        \\+leave();
        \\ after_first();
        \\@@ -200,2 +201,3 @@
        \\ second_way();
        \\+leave(goodbye);
        \\ after_second();
        \\
    );
    try h.expectBetween("Say goodbye first", "second_way();", "after_second();");
    try h.addToChat();
    try h.expectMessage("`src/exits.zig:L202` — Say goodbye first");
}

test "ux review: a look at a smaller diff and back leaves a comment on its line" {
    var h: Harness = undefined;
    try h.init(1440, comptime twinBlocks(10, 200));
    defer h.deinit();
    try h.startCommentAt("shut();", 1);
    h.write("The second one");
    try h.save();
    try testing.expect(h.inPanel("L201") != null);
    // "Latest turn" has only the first of the two blocks.
    try h.serve(comptime twinBlocks(10, null));
    panels.setScope(&h.a, .turn);
    h.rest();
    try h.serve(comptime twinBlocks(10, 200));
    panels.setScope(&h.a, .workingTree);
    h.rest();
    try h.addToChat();
    try h.expectMessage("`src/twin.zig:L201` — The second one");
}

test "ux review: saved comments can still go to the chat once the changes are committed" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.comment("const new_one = 2;", "Name it better");
    // The agent commits: the working tree is clean.
    try h.changeDiff("");
    try testing.expect(h.t.hasText("No uncommitted changes"));
    try testing.expectEqual(@as(usize, 1), h.a.panels.diff_comments.items.len);
    try h.addToChat();
    try h.expectMessage("`src/one.zig:L11` — Name it better");
}

test "ux review: a diff asked for by the last scope never shows in this one" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    h.a.engine.hold = true;
    try h.serve(file_one);
    panels.fetchDiff(&h.a);
    try h.serve(file_two);
    panels.setScope(&h.a, .branch);
    h.rest();
    // The branch's answer comes first, then the working tree's.
    try h.release("src/two.zig");
    try h.release("src/one.zig");
    try testing.expect(h.t.hasText("Branch changes"));
    try testing.expect(h.inPanel("src/two.zig") != null);
    try testing.expect(h.inPanel("src/one.zig") == null);
}

test "ux review: Return after pressing a hunk arrow or a comment's cross goes to the message box" {
    for ([_][]const u8{ "Next hunk", "Delete comment" }) |label| {
        var h: Harness = undefined;
        try h.init(1440, two_files);
        defer h.deinit();
        try h.comment("new_two();", "Second thought");
        panels.goToDiffFile(&h.a, 0);
        h.rest();
        try h.press(label, 0);
        const at = h.a.panels.selected_diff_hunk;
        h.strikeReturn();
        try testing.expectEqual(at, h.a.panels.selected_diff_hunk);
        try h.expectMessageBoxHasKeys();
    }
}

test "ux review: Comment on a file with a very long path still names it in the message" {
    const path = comptime path: {
        var long: []const u8 = "leaf.zig";
        for (0..110) |_| long = "deep/" ++ long;
        break :path long;
    };
    var h: Harness = undefined;
    try h.init(1440, "diff --git a/" ++ path ++ " b/" ++ path ++ "\n--- a/" ++ path ++ "\n+++ b/" ++ path ++
        \\
        \\@@ -1,1 +1,2 @@
        \\ one();
        \\+two();
        \\
    );
    defer h.deinit();
    h.clickRect(h.inPanel("Comment") orelse return error.ControlMissing);
    try h.expectMessage(path);
}

// These passed when they were written.

test "ux review: a comment being typed goes on while the agent adds a file above it" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.startComment("new_tail_one();");
    h.strike("half ");
    try h.changeDiff(file_first ++ two_files);
    try testing.expect(h.t.hasText("and_new();"));
    h.strike("a note");
    try testing.expectEqualStrings("half a note", h.a.panels.comment_draft.?.text.text());
    try testing.expectEqualStrings("", h.a.composer.text());
    try h.expectBetween("half a note", "new_tail_one();", "end_one();");
}

test "ux review: a comment being typed goes on when the agent writes a line wider than the panel" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.startComment("new_tail_one();");
    h.strike("half ");
    try h.changeDiff(file_one_wide ++ file_two);
    try testing.expect(h.t.hasText("far_down();"));
    h.strike("a note");
    try testing.expectEqualStrings("half a note", h.a.panels.comment_draft.?.text.text());
    try testing.expectEqualStrings("", h.a.composer.text());
    try h.expectBetween("half a note", "new_tail_one();", "end_one();");
}

test "ux review: a comment's words are there again when its file leaves the diff and comes back" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.comment("const new_one = 2;", "First thought");
    try h.startComment("new_tail_one();");
    h.write("Half a thought");
    try h.changeDiff(file_two);
    try testing.expect(h.inPanel("Half a thought") == null);
    try h.changeDiff(two_files);
    try h.expectBetween("Half a thought", "new_tail_one();", "end_one();");
    try h.expectBetween("First thought", "const new_one = 2;", "const more_one = 3;");
}

test "ux review: the open chat deleted on another device with a comment half written leaves nothing behind" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.comment("const new_one = 2;", "First thought");
    try h.startComment("new_tail_one();");
    h.write("Half a thought");
    const left = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"b","deviceId":"made-up","cwd":"/synthetic/project","title":"Second notes","archived":false,"createdAt":"2026-10-04T00:00:00Z"}]
    , .{});
    defer left.deinit();
    try h.a.chats.replace(left.value);
    panels.chatsArrived(&h.a);
    h.rest();
    try h.goTo("b");
    try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
    try testing.expect(h.t.hasText("0/2 reviewed"));
    try testing.expect(h.inPanel("thought") == null);
}

// ---- What a second look found ----

test "ux review: a line the agent changes keeps its comment though its twin beside the same words is as it was" {
    const Case = struct { what: []const u8, was: []const u8, line: []const u8, now: []const u8, below: []const u8, above: []const u8, no: []const u8 };
    const cases = [_]Case{
        .{ .what = "the same words on both sides", .line = "    return err", .was =
        \\@@ -10,3 +10,4 @@ func first() error {
        \\     if err != nil {
        \\+    return err
        \\     }
        \\@@ -200,3 +201,4 @@ func second() error {
        \\     if err != nil {
        \\+    return err
        \\     }
        \\     return save()
        \\
        , .now =
        \\@@ -10,3 +10,4 @@ func first() error {
        \\     if err != nil {
        \\+    return err
        \\     }
        \\@@ -200,3 +201,4 @@ func second() error {
        \\     if err != nil {
        \\+    return wrap(err)
        \\     }
        \\     return save()
        \\
        , .above = "return wrap(err)", .below = "return save()", .no = "L202" },
        .{ .what = "the same words on one side", .line = "leave();", .was =
        \\@@ -10,2 +10,3 @@
        \\ first_way();
        \\+leave();
        \\ }
        \\@@ -200,2 +201,4 @@
        \\ second_way();
        \\+leave();
        \\ }
        \\+after_second();
        \\
        , .now =
        \\@@ -10,2 +10,3 @@
        \\ first_way();
        \\+leave();
        \\ }
        \\@@ -200,2 +201,4 @@
        \\ second_way();
        \\+leave(goodbye);
        \\ }
        \\+after_second();
        \\
        , .above = "leave(goodbye);", .below = "after_second();", .no = "L202" },
        .{ .what = "a line that wasn't part of the change", .line = "leave();", .was =
        \\@@ -10,3 +10,4 @@
        \\+first_way();
        \\ leave();
        \\ after_first();
        \\@@ -200,2 +201,3 @@
        \\+second_way();
        \\ leave();
        \\ after_second();
        \\
        , .now =
        \\@@ -10,3 +10,4 @@
        \\+first_way();
        \\ leave();
        \\ after_first();
        \\@@ -200,2 +201,3 @@
        \\+second_way();
        \\-leave();
        \\+leave(goodbye);
        \\ after_second();
        \\
        , .above = "leave(goodbye);", .below = "after_second();", .no = "L202" },
    };
    const head = "diff --git a/src/exits.go b/src/exits.go\n--- a/src/exits.go\n+++ b/src/exits.go\n";
    var wrong: usize = 0;
    inline for (cases) |case| {
        var h: Harness = undefined;
        try h.init(1440, head ++ case.was);
        defer h.deinit();
        try h.startCommentAt(case.line, 1);
        h.write("Say goodbye first");
        try h.save();
        try testing.expect(h.inPanel(case.no) != null);
        try h.changeDiff(head ++ case.now);
        h.expectBetween("Say goodbye first", case.above, case.below) catch |err| {
            std.debug.print("{s}: {t}, the comment is on L{?d}\n", .{ case.what, err, h.a.panels.diff_comments.items[0].line_no });
            wrong += 1;
        };
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "ux review: a line changed as others are added above it keeps its comment" {
    const head = "diff --git a/src/moved.zig b/src/moved.zig\n--- a/src/moved.zig\n+++ b/src/moved.zig\n";
    var h: Harness = undefined;
    try h.init(1440, head ++
        \\@@ -10,3 +10,4 @@
        \\ open();
        \\+const wait = 3;
        \\ start(wait);
        \\ finish();
        \\
    );
    defer h.deinit();
    try h.comment("const wait = 3;", "Five, please");
    try h.changeDiff(head ++
        \\@@ -10,3 +10,6 @@
        \\+// Waits a little,
        \\+// then starts.
        \\ open();
        \\+const wait = 5;
        \\ start(wait);
        \\ finish();
        \\
    );
    try h.expectBetween("Five, please", "const wait = 5;", "start(wait);");
}

test "ux review: once the engine is back Changes follows the folder again" {
    var deaf: usize = 0;
    for ([_]panels.Scope{ .workingTree, .turn }) |scope| {
        var h: Harness = undefined;
        try h.init(1440, file_one);
        defer h.deinit();
        // The watch stays open, as it does in the app.
        h.a.engine.hold = true;
        h.a.panels.scope = scope;
        panels.showTab(&h.a, h.a.panels.active);
        try h.release("src/one.zig");
        try testing.expect(h.a.panels.w_diffs != null);
        h.offline();
        try testing.expect(h.a.panels.w_diffs == null);
        // Back, with the same chats.
        try h.serve(file_one);
        h.a.engine.state = .connected;
        App.stateChanged(&h.a, .connected);
        try h.list(&.{ "a", "b" });
        try testing.expect(h.inPanel("src/one.zig") != null);
        if (h.a.panels.w_diffs == null) {
            std.debug.print("{s}: nothing listens for changes to the folder any more\n", .{scope.label()});
            deaf += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), deaf);
}

test "ux review: a review survives removing its open chat while the engine is away" {
    var gone: usize = 0;
    for ([_]bool{ true, false }) |archive| {
        var h: Harness = undefined;
        try h.init(1440, two_files);
        defer h.deinit();
        try h.review();
        h.offline();
        if (archive) {
            h.a.setArchived("a", true);
            h.rest();
            optimistic.State.clearUndo(&h.a.optimistic, h.a.gpa);
            h.a.openChat("b", null);
            h.rest();
        } else h.delete("a");
        // The engine never heard of it, so the chat is there when it's back.
        try h.serve(two_files);
        h.a.engine.state = .connected;
        try h.list(&.{ "a", "b" });
        try testing.expect(!h.a.findChat("a").?.archived);
        try h.goTo("a");
        h.expectReview(true) catch |err| {
            std.debug.print("{s}: {t}, the review is gone\n", .{ if (archive) "archived" else "deleted", err });
            gone += 1;
        };
    }
    try testing.expectEqual(@as(usize, 0), gone);
}

test "ux review: Undo with the chat open again brings its review back there and then" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.review();
    try h.goTo("b");
    h.a.setArchived("a", true);
    h.rest();
    // Back to it, then Undo.
    try h.goTo("a");
    optimistic.undoArchive(&h.a);
    h.rest();
    // What is done next must not throw the first review away either.
    try h.press("Mark reviewed src/two.zig", 0);
    try h.goTo("b");
    try h.goTo("a");
    try testing.expect(h.inPanel("Say why it moved") != null);
    try testing.expect(try h.ticked("src/one.zig"));
}

test "ux review: Reopen closed tab brings back the review its close archived" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.review();
    // Close archives sessions, as Settings can have it: by mistake here.
    h.a.closeArchiving(true);
    h.rest();
    try testing.expect(h.a.findChat("a").?.archived);
    h.a.reopenClosedTab();
    h.rest();
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expect(!h.a.findChat("a").?.archived);
    if (h.a.panels.diff == null) panels.addDiffsTab(&h.a);
    h.rest();
    try h.expectReview(true);
}

test "ux review: a chat taken out of the archive later starts with no review, however that is done" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.review();
    try h.goTo("b");
    h.a.setArchived("a", true);
    h.rest();
    // The engine agrees and sends the list while Undo is still on screen.
    try h.list(&.{ "a!", "b" });
    try testing.expect(h.a.optimistic.undo != null);
    h.t.advance(@floatCast(optimistic.undo_ttl_s + 1));
    try testing.expect(h.a.optimistic.undo == null);
    // Unarchived in Settings, or on another device: only the list says so.
    try h.list(&.{ "a", "b" });
    try h.goTo("a");
    try h.expectReview(false);
}

test "ux review: Review under a turn never shows the working tree as that turn" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    h.a.engine.hold = true;
    try h.serve(file_one);
    panels.fetchDiff(&h.a);
    try h.serve(file_two);
    @import("view_turn_work.zig").review(&h.a, "a", true);
    h.rest();
    // The working tree's answer comes first, as it was asked for first.
    try h.release("src/one.zig");
    try testing.expect(h.t.hasText("Latest turn"));
    if (h.a.panels.diff) |d| if (d.files.len == 1) try testing.expect(!std.mem.eql(u8, d.files[0].path, "src/one.zig"));
    try h.release("src/two.zig");
    try testing.expect(h.inPanel("src/two.zig") != null);
}

test "ux review: a comment looked at in another scope finds its line back in its own though it moved" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.comment("const new_one = 2;", "Name it better");
    panels.setScope(&h.a, .branch);
    h.rest();
    try h.expectBetween("Name it better", "const new_one = 2;", "const more_one = 3;");
    // The agent writes two lines above it, and only then back.
    try h.serve(file_one_moved);
    panels.setScope(&h.a, .workingTree);
    h.rest();
    try h.expectBetween("Name it better", "const new_one = 2;", "const more_one = 3;");
    try h.addToChat();
    try h.expectMessage("`src/one.zig:L13` — Name it better");
}

const file_one_moved =
    \\diff --git a/src/one.zig b/src/one.zig
    \\--- a/src/one.zig
    \\+++ b/src/one.zig
    \\@@ -10,3 +10,6 @@ fn one() void {
    \\+const above_a = 0;
    \\+const above_b = 0;
    \\ const keep_one = 1;
    \\-const old_one = 2;
    \\+const new_one = 2;
    \\+const more_one = 3;
    \\ return_one();
    \\
;

// ---- Surviving mutants ----

test "ux review: Undo of an archive brings the review back, from another chat or its own" {
    for ([_]bool{ false, true }) |open| {
        for ([_]bool{ false, true }) |answered| {
            var h: Harness = undefined;
            try h.init(1440, two_files);
            defer h.deinit();
            try h.review();
            if (!open) try h.goTo("b");
            h.a.engine.hold = !answered;
            h.a.setArchived("a", true);
            h.rest();
            if (open) {
                h.a.openChat("b", null);
                h.rest();
            }
            try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
            if (answered) try h.list(&.{ "a!", "b" });
            optimistic.undoArchive(&h.a);
            h.rest();
            while (h.a.engine.held.items.len > 0) try h.release("");
            h.a.engine.hold = false;
            try testing.expectEqual(@as(usize, 1), panels.keptReviews(&h.a.panels));
            try h.goTo("a");
            try h.expectReview(true);
        }
    }
}

test "ux review: a late refusal brings the review back though Undo is gone and the list came again" {
    for ([_]bool{ true, false }) |archive| {
        for ([_]bool{ false, true }) |open| {
            var h: Harness = undefined;
            try h.init(1440, two_files);
            defer h.deinit();
            try h.review();
            if (!open) try h.goTo("b");
            try h.serveWith(two_files, "the made-up engine is busy");
            h.a.engine.hold = true;
            if (archive) {
                h.a.setArchived("a", true);
                h.rest();
                optimistic.State.clearUndo(&h.a.optimistic, h.a.gpa);
                h.a.openChat("b", null);
                h.rest();
            } else h.delete("a");
            try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
            // Another chat's news doesn't settle this one's.
            try h.list(&.{ "a", "b" });
            try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
            h.a.engine.hold = false;
            while (h.a.engine.held.items.len > 0) try h.release("");
            try testing.expect(!(h.a.findChat("a") orelse return error.ChatNotPutBack).archived);
            try h.goTo("a");
            try h.expectReview(true);
        }
    }
}

test "ux review: an archived chat opened from the archive shows no review" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.review();
    try h.goTo("b");
    h.a.setArchived("a", true);
    h.rest();
    optimistic.State.clearUndo(&h.a.optimistic, h.a.gpa);
    try h.goTo("a");
    try h.expectReview(false);
}

test "ux review: a chat archived here and brought back on another device starts with no review" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.review();
    try h.goTo("b");
    h.a.engine.hold = true;
    h.a.setArchived("a", true);
    optimistic.State.clearUndo(&h.a.optimistic, h.a.gpa);
    h.a.engine.hold = false;
    try h.release("");
    try h.list(&.{ "a", "b" });
    try h.goTo("a");
    try h.expectReview(false);
}

test "ux review: two chats gone at once leave no review, whatever else is on its way" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    for ([_][]const u8{ "a", "c", "b" }) |chat| {
        try h.goTo(chat);
        try h.press("Mark reviewed src/one.zig", 0);
    }
    try testing.expectEqual(@as(usize, 2), panels.keptReviews(&h.a.panels));
    // A new name for one and an archive of the open chat wait for an answer.
    h.a.engine.hold = true;
    optimistic.renameChat(&h.a, "a", "Renamed notes");
    h.a.setArchived("b", true);
    try h.list(&.{"b"});
    try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
    try testing.expectEqual(@as(u32, 0), h.a.panels.kept.count());
}

test "ux review: an older answer never replaces a newer one" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    h.a.engine.hold = true;
    try h.serve(file_one);
    panels.fetchDiff(&h.a);
    try h.serve(file_two);
    panels.fetchDiff(&h.a);
    try h.release("src/two.zig");
    try h.release("src/one.zig");
    try testing.expect(h.inPanel("src/two.zig") != null);
    try testing.expect(h.inPanel("src/one.zig") == null);
}

test "ux review: the last scope's answer coming first is not shown in this one" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    h.a.engine.hold = true;
    try h.serve(file_one);
    panels.fetchDiff(&h.a);
    try h.serve(file_two);
    panels.setScope(&h.a, .branch);
    try h.release("src/one.zig");
    // What was there stays until the branch's own answer is.
    try testing.expectEqual(@as(usize, 2), h.a.panels.diff.?.files.len);
    try h.release("src/two.zig");
    try testing.expectEqual(@as(usize, 1), h.a.panels.diff.?.files.len);
    try testing.expect(h.inPanel("src/two.zig") != null);
}

test "ux review: a turn's end asks for a diff only for the open chat's Latest turn on screen" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    h.a.engine.hold = true;
    h.a.panels.scope = .turn;
    panels.fetchDiff(&h.a);
    var n = h.asked();
    // Another chat's turn runs and ends.
    try h.sessions("[{\"chatId\":\"b\",\"status\":\"working\"},{\"chatId\":\"a\",\"status\":\"idle\"}]");
    try h.sessions("[{\"chatId\":\"b\",\"status\":\"idle\"},{\"chatId\":\"a\",\"status\":\"idle\"}]");
    try testing.expectEqual(n, h.asked());
    const runs = "[{\"chatId\":\"b\",\"status\":\"idle\"},{\"chatId\":\"a\",\"status\":\"working\"}]";
    const ended = "[{\"chatId\":\"b\",\"status\":\"idle\"},{\"chatId\":\"a\",\"status\":\"idle\"}]";
    try h.sessions(runs);
    try h.sessions(ended);
    n += 1;
    try testing.expectEqual(n, h.asked());
    // The working tree's isn't about a turn.
    h.a.panels.scope = .workingTree;
    try h.sessions(runs);
    try h.sessions(ended);
    try testing.expectEqual(n, h.asked());
    // With the panel closed, or another tab over Changes, nobody looks.
    h.a.panels.scope = .turn;
    try h.sessions(runs);
    panels.toggleHost(&h.a);
    try h.sessions(ended);
    try testing.expectEqual(n, h.asked());
    panels.toggleHost(&h.a);
    n += 1;
    try testing.expectEqual(n, h.asked());
    try h.sessions(runs);
    try coverChanges(&h);
    try h.sessions(ended);
    try testing.expectEqual(n, h.asked());
}

test "ux review: Branch changes is asked for once for each change of its own folder" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    h.a.engine.hold = true;
    // The scene ended the first watch: another stays open.
    panels.showTab(&h.a, h.a.panels.active);
    panels.setScope(&h.a, .branch);
    try h.word("checkout", "/synthetic/project", "one");
    var n = h.asked();
    try h.word("checkout", "/synthetic/project", "one");
    try testing.expectEqual(n, h.asked());
    // The folder by another name is the same checkout, and the same name
    // with another id is not.
    try h.word("checkout", "/private/synthetic/project", "two");
    n += 1;
    try testing.expectEqual(n, h.asked());
    try h.word("another", "/synthetic/project", "three");
    try testing.expectEqual(n, h.asked());
}

test "ux review: a changed line stays put though only a removed line read the same" {
    const head = "diff --git a/src/mix.zig b/src/mix.zig\n--- a/src/mix.zig\n+++ b/src/mix.zig\n";
    const rest =
        \\@@ -40,3 +41,2 @@
        \\ early();
        \\-shut();
        \\ late();
        \\@@ -80,2 +80,3 @@
        \\ open();
        \\+other();
        \\ next();
        \\
    ;
    var h: Harness = undefined;
    try h.init(1440, head ++
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
    ++ rest);
    defer h.deinit();
    try h.comment("shut();", "Keep it open");
    try h.changeDiff(head ++
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+closed();
        \\+changed();
        \\
    ++ rest);
    try h.expectBetween("Keep it open", "closed();", "changed();");
}

test "ux review: a moved line is followed past a new one in its old place" {
    const head = "diff --git a/src/spot.zig b/src/spot.zig\n--- a/src/spot.zig\n+++ b/src/spot.zig\n";
    const twin =
        \\@@ -100,2 +110,3 @@
        \\ far();
        \\+shut();
        \\ away();
        \\
    ;
    const cases = [_]struct { was: []const u8, now: []const u8 }{
        // One neighbour is as it was beside the new line.
        .{ .was = head ++
            \\@@ -10,2 +10,3 @@
            \\ open();
            \\+shut();
            \\ next();
            \\
        ++ twin, .now = head ++
            \\@@ -10,2 +10,8 @@
            \\ open();
            \\+brace();
            \\+other();
            \\+one();
            \\+shut();
            \\+two();
            \\ last();
            \\
        ++ twin },
        // The file's first line has nothing before it.
        .{ .was = head ++
            \\@@ -1,1 +1,2 @@
            \\+shut();
            \\ next();
            \\
        ++ twin, .now = head ++
            \\@@ -1,1 +1,6 @@
            \\+brace();
            \\ next();
            \\+one();
            \\+shut();
            \\+two();
            \\
        ++ twin },
    };
    for (cases) |case| {
        var h: Harness = undefined;
        try h.init(1440, case.was);
        defer h.deinit();
        try h.comment("shut();", "Keep it open");
        try h.changeDiff(case.now);
        try h.expectBetween("Keep it open", "one();", "two();");
    }
}

test "ux review: a comment on the new last line stays off the old one in another scope" {
    var h: Harness = undefined;
    try h.init(1440,
        \\diff --git a/src/end.zig b/src/end.zig
        \\--- a/src/end.zig
        \\+++ b/src/end.zig
        \\@@ -8,2 +8,2 @@
        \\ before();
        \\-last();
        \\\ No newline at end of file
        \\+last();
        \\
    );
    defer h.deinit();
    try h.startCommentAt("last();", 1);
    h.write("Thank you");
    try h.save();
    try testing.expectEqual(@as(?usize, 3), h.a.panels.diff_comments.items[0].line_ix);
    panels.setScope(&h.a, .branch);
    h.rest();
    try testing.expectEqual(@as(?usize, 3), h.a.panels.diff_comments.items[0].line_ix);
}

test "ux review: a scope without a comment's line shows it on the nearest hunk, the first of two as near" {
    const head = "diff --git a/src/near.zig b/src/near.zig\n--- a/src/near.zig\n+++ b/src/near.zig\n";
    var h: Harness = undefined;
    try h.init(1440, head ++
        \\@@ -5,1 +5,2 @@
        \\ top();
        \\+topper();
        \\@@ -34,2 +35,3 @@
        \\ above();
        \\+here();
        \\ below();
        \\
    );
    defer h.deinit();
    try h.comment("here();", "Keep this");
    try h.serve(head ++
        \\@@ -5,1 +5,1 @@
        \\ far_off();
        \\@@ -33,1 +33,2 @@
        \\ early();
        \\+earlier();
        \\@@ -37,1 +38,2 @@
        \\ late();
        \\+later();
        \\
    );
    panels.setScope(&h.a, .turn);
    h.rest();
    try h.expectBetween("Keep this", "@@ -33,1 +33,2 @@", "early();");
}

test "ux review: a comment follows its line in the scope it is looked at or made in" {
    for ([_]bool{ true, false }) |made_there| {
        var h: Harness = undefined;
        try h.init(1440, two_files);
        defer h.deinit();
        if (!made_there) try h.comment("const new_one = 2;", "Name it better");
        panels.setScope(&h.a, .branch);
        h.rest();
        if (made_there) try h.comment("const new_one = 2;", "Name it better");
        try h.changeDiff(file_one_moved);
        try h.expectBetween("Name it better", "const new_one = 2;", "const more_one = 3;");
        try testing.expect(h.inPanel("L13") != null);
    }
}

test "ux review: with nothing changed any more there is a button for the comments and no hunk to step to" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.comment("const new_one = 2;", "Name it better");
    try h.changeDiff("");
    try testing.expect(h.inPanel("Add 1 comment to chat") != null);
    try testing.expect(h.inPanel("Hunk") == null);
    try testing.expect(h.labelled("Next hunk", 0) == null);
}

test "ux review: Previous hunk goes round to the last, and Return after it is the message box's" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Previous hunk", 0);
    try testing.expect(h.t.hasText("Hunk 3/3"));
    h.strikeReturn();
    try testing.expect(h.t.hasText("Hunk 3/3"));
    try h.expectMessageBoxHasKeys();
}

test "ux review: a letter goes on with a message that is only a quote or a file so far" {
    for ([_]bool{ true, false }) |quote| {
        var h: Harness = undefined;
        try h.init(1440, two_files);
        defer h.deinit();
        if (quote)
            try @import("app_quotes.zig").add(&h.a, "A made-up passage", .{ .entry = "r", .part = "t" })
        else
            try @import("app_attachments.zig").stage(&h.a, "made-up.txt", "a few made-up words");
        h.rest();
        h.clickRect(h.inPanel("const new_one = 2;") orelse return error.LineMissing);
        h.strike("rename it");
        try testing.expectEqualStrings("rename it", h.a.composer.text());
        try testing.expect(h.t.hasText("0/2 reviewed"));
    }
}

test "ux review: while a comment is being written its Save is the one filled button" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.comment("const new_one = 2;", "First thought");
    const alone = h.colour("Add 1 comment to chat") orelse return error.TextMissing;
    try h.startComment("new_two();");
    h.write("Second thought");
    const save_words = h.colour("Save") orelse return error.TextMissing;
    const beside = h.colour("Add 1 comment to chat") orelse return error.TextMissing;
    try testing.expectEqual(save_words, alone);
    try testing.expect(!std.meta.eql(save_words, beside));
}

test "ux review: nothing over the diff overlaps or leaves the panel at any width" {
    try expectRowWhole(.{});
    try expectRowWhole(.{ .partial = true });
}

test "ux review: nothing over the diff overlaps or leaves the panel in fullscreen" {
    try expectRowWhole(.{ .full = true });
    try expectRowWhole(.{ .full = true, .partial = true });
}

test "ux review: nothing over the diff overlaps or leaves the panel beside two panes" {
    try expectRowWhole(.{ .split = true });
}

test "ux review: nothing over a partial diff leaves the panel beside two panes" {
    try expectRowWhole(.{ .split = true, .partial = true });
}

fn expectRowWhole(o: struct { split: bool = false, full: bool = false, partial: bool = false }) !void {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    if (o.split) h.a.splitOpening(.horizontal, "b");
    h.a.view.full_screen = o.full;
    h.truncated = o.partial;
    try h.changeDiff(two_files);
    // The window is never narrower than 760 (window_lifecycle.zig).
    var wrong: usize = 0;
    var width: f32 = 1440;
    while (width >= 760) : (width -= 20) {
        h.t.resize(width, 900);
        h.rest();
        const next = h.inPanel("Next unreviewed") orelse return error.ButtonMissing;
        const chrome = h.a.view.chrome;
        const left = chrome.x + chrome.width - chrome.host_width;
        const right = chrome.x + chrome.width;
        var row: [16]ui.Rect = undefined;
        var n: usize = 0;
        var counts = false;
        var said = false;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (node.rect.x >= left - 1 and @abs(node.rect.y + node.rect.h / 2 - next.y - next.h / 2) < 12 and node.rect.w > 0) {
                row[n] = node.rect;
                n += 1;
                if (std.mem.startsWith(u8, tx.str, "+")) counts = true;
                if (std.mem.endsWith(u8, tx.str, " reviewed")) said = true;
            },
            else => {},
        };
        // The counts go before what is reviewed does.
        if (counts) try testing.expect(said);
        std.mem.sort(ui.Rect, row[0..n], {}, struct {
            fn before(_: void, x: ui.Rect, y: ui.Rect) bool {
                return x.x < y.x;
            }
        }.before);
        for (row[0..n], 0..) |r, i| {
            const end = if (i + 1 < n) @min(right, row[i + 1].x) else right;
            if (r.x + r.w <= end + 0.5) continue;
            wrong += 1;
            std.debug.print("at {d}, text {d} of {d} from {d} to {d}, room to {d}; the panel from {d} to {d}, partial {}\n", .{ width, i, n, r.x, r.x + r.w, end, left, right, o.partial });
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "ux review: a press in one chat's Changes leaves no key to the next chat" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Mark reviewed src/one.zig", 0);
    try testing.expect(h.a.panels.keys_held);
    // Opened from a notification: no key, and no press in the window.
    try h.goTo("b");
    // The view gives up the keyboard, as `resignFirstResponder` has it.
    h.t.ctx.focus = 0;
    _ = h.t.shortcut(.{ .key = ui.Shortcut.down });
    try testing.expectEqual(@as(u64, 0), h.t.ctx.focus);
}

test "ux review: a number answers the question at once, with Changes open and the keyboard with no one" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    h.a.view.strip.focused = .{ .chat = 0 };
    h.a.view.focus_composer = true;
    h.rest();
    try h.expectMessageBoxHasKeys();
    // Escape in the message box, and then the agent asks.
    h.t.key(.escape);
    h.rest();
    try testing.expectEqual(@as(u64, 0), h.t.ctx.focus);
    const asks = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"ask","role":"assistant","parts":[{"kind":"input","requestId":"made-up","resolved":false,"questions":[
        \\{"id":"choice","header":"Plan","question":"Which way?","options":["Keep it","Change it"],"multiSelect":true}]}]}]}
    , .{});
    defer asks.deinit();
    try h.a.transcript.apply(asks.value);
    @import("app_question.zig").syncWizard(&h.a);
    h.rest();
    try testing.expect(h.t.hasText("Keep it"));
    try testing.expectEqual(@as(u64, 0), h.t.ctx.focus);
    h.strike("1");
    try testing.expect(h.a.wizard.?.picked(0));
    try testing.expectEqualStrings("", h.a.composer.text());
}

// ---- Attacks that held ----

test "ux review: archive and Undo again and again, answered late, keep the review" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.review();
    try h.goTo("b");
    h.a.engine.hold = true;
    for (0..5) |_| {
        h.a.setArchived("a", true);
        h.rest();
        optimistic.undoArchive(&h.a);
        h.rest();
    }
    // The answers come newest first.
    while (h.a.engine.held.items.len > 0) {
        try h.a.engine.queued.append(h.a.engine.gpa, h.a.engine.held.pop().?);
        h.rest();
    }
    h.a.engine.hold = false;
    try h.goTo("a");
    try h.expectReview(true);
}

test "ux review: two chats archived and both refused have their own reviews again" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.comment("const new_one = 2;", "From the first chat");
    try h.goTo("b");
    try h.comment("new_two();", "From the second chat");
    try h.goTo("c");
    try h.serveWith(two_files, "the made-up engine is busy");
    h.a.engine.hold = true;
    h.a.setArchived("a", true);
    h.delete("b");
    h.a.engine.hold = false;
    while (h.a.engine.held.items.len > 0) {
        try h.a.engine.queued.append(h.a.engine.gpa, h.a.engine.held.pop().?);
        h.rest();
    }
    try h.goTo("a");
    try testing.expect(h.inPanel("From the first chat") != null and h.inPanel("From the second chat") == null);
    try h.goTo("b");
    try testing.expect(h.inPanel("From the second chat") != null and h.inPanel("From the first chat") == null);
}

test "ux review: long, right-to-left and combined file names hold at any width and over the whole window" {
    const name = comptime name: {
        var long: []const u8 = "";
        for (0..60) |_| long = long ++ "ملف👩‍👩‍👧é";
        break :name long ++ ".zig";
    };
    var h: Harness = undefined;
    try h.init(1440, "diff --git a/שלום/" ++ name ++ " b/שלום/" ++ name ++ "\n--- a/שלום/" ++ name ++ "\n+++ b/שלום/" ++ name ++
        \\
        \\@@ -1,1 +1,2 @@ دالة()
        \\ سطر();
        \\+שורה();
        \\
    );
    defer h.deinit();
    try h.startComment("שורה();");
    h.write("مرحبا 👩‍👩‍👧");
    try h.save();
    for ([_]f32{ 1440, 900, 620, 400, 1900 }) |width| {
        h.t.resize(width, 700);
        h.rest();
    }
    @import("view_tab_strip.zig").queue(&h.a, .{ .zoom = .host });
    h.rest();
    try testing.expect(h.a.view.strip.expanded != null);
    try testing.expect(h.inPanel("Next unreviewed") != null);
    try h.addToChat();
    try h.expectMessage(name ++ ":L2` — مرحبا 👩‍👩‍👧");
}

test "ux review: a key held down in Changes only ever acts on the review" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    h.t.ctx.focus = 0;
    h.t.frame();
    for (0..31) |_| _ = h.t.shortcut(.{ .key = 'n' });
    h.rest();
    try testing.expect(h.t.hasText("Hunk 2/3"));
    for (0..31) |_| _ = h.t.shortcut(.{ .key = 'r' });
    h.rest();
    try testing.expect(h.t.hasText("1/2 reviewed"));
    try testing.expectEqualStrings("", h.a.composer.text());
}

test "ux review: in a split, archiving the other side while its diff is on its way keeps this side's review" {
    var h: Harness = undefined;
    try h.init(1700, two_files);
    defer h.deinit();
    try h.review();
    h.a.splitOpening(.horizontal, "b");
    h.rest();
    try testing.expectEqualStrings("b", h.a.selected.?);
    h.a.engine.hold = true;
    panels.fetchDiff(&h.a);
    h.a.setArchived("b", true);
    h.a.focusPane(0);
    h.rest();
    while (h.a.engine.held.items.len > 0) try h.release("");
    h.a.engine.hold = false;
    try testing.expectEqualStrings("a", h.a.selected.?);
    try h.expectReview(true);
}

// ---- At the edges of the fixes ----

test "ux review: a comment goes where its own line went, never to another that reads the same" {
    const Case = struct { what: []const u8, was: []const u8, line: []const u8, nth: usize = 0, now: []const u8, above: []const u8, below: []const u8 };
    const cases = [_]Case{
        .{ .what = "changed below its twin, with lines added above both", .line = "shut();", .nth = 1, .was =
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\@@ -200,3 +201,4 @@
        \\ open();
        \\+shut();
        \\ next();
        \\ second_end();
        \\
        , .now =
        \\@@ -1,1 +1,3 @@
        \\+one();
        \\+two();
        \\ top();
        \\@@ -10,2 +12,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\@@ -200,3 +203,4 @@
        \\ open();
        \\+shut(now);
        \\ next();
        \\ second_end();
        \\
        , .above = "shut(now);", .below = "second_end();" },
        .{ .what = "changed above its twin, with lines added above both", .line = "shut();", .was =
        \\@@ -10,3 +10,4 @@
        \\ open();
        \\+shut();
        \\ next();
        \\ first_end();
        \\@@ -200,2 +201,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
        , .now =
        \\@@ -1,1 +1,3 @@
        \\+one();
        \\+two();
        \\ top();
        \\@@ -10,3 +12,4 @@
        \\ open();
        \\+shut(now);
        \\ next();
        \\ first_end();
        \\@@ -200,2 +203,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
        , .above = "shut(now);", .below = "first_end();" },
        .{ .what = "taken out below its twin", .line = "shut();", .nth = 1, .was =
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\@@ -200,2 +201,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
        , .now =
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
        , .above = "@@ -10,2 +10,3 @@", .below = "open();" },
        .{ .what = "a line that wasn't part of the change, taken out above its twin", .line = "leave();", .was =
        \\@@ -10,2 +10,3 @@
        \\+first_way();
        \\ leave();
        \\ after_first();
        \\@@ -200,2 +201,3 @@
        \\+second_way();
        \\ leave();
        \\ after_second();
        \\
        , .now =
        \\@@ -10,2 +10,2 @@
        \\+first_way();
        \\-leave();
        \\ after_first();
        \\@@ -200,2 +200,3 @@
        \\+second_way();
        \\ leave();
        \\ after_second();
        \\
        , .above = "@@ -10,2 +10,2 @@", .below = "first_way();" },
        .{ .what = "changed, with a note written above it", .line = "const wait = 3;", .was =
        \\@@ -10,3 +10,4 @@
        \\ open();
        \\+const wait = 3;
        \\ start(wait);
        \\ finish();
        \\
        , .now =
        \\@@ -10,3 +10,6 @@
        \\ open();
        \\+// Waits a little,
        \\+// then starts.
        \\+const wait = 5;
        \\ start(wait);
        \\ finish();
        \\
        , .above = "const wait = 5;", .below = "start(wait);" },
        .{ .what = "changed, as the old words are written somewhere else", .line = "shut();", .was =
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
        , .now =
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+closed();
        \\ next();
        \\@@ -50,2 +51,5 @@
        \\ more();
        \\+open();
        \\+shut();
        \\+next();
        \\ less();
        \\
        , .above = "closed();", .below = "next();" },
        .{ .what = "changed in a new file, where nothing has an old number", .line = "leave();", .nth = 1, .was =
        \\@@ -0,0 +1,9 @@
        \\+first {
        \\+leave();
        \\+}
        \\+second {
        \\+leave();
        \\+}
        \\+third {
        \\+leave();
        \\+}
        \\
        , .now =
        \\@@ -0,0 +1,11 @@
        \\+one();
        \\+two();
        \\+first {
        \\+leave();
        \\+}
        \\+second {
        \\+leave(goodbye);
        \\+}
        \\+third {
        \\+leave();
        \\+}
        \\
        , .above = "leave(goodbye);", .below = "third {" },
        .{ .what = "taken out of a new file", .line = "leave();", .nth = 1, .was =
        \\@@ -0,0 +1,9 @@
        \\+first {
        \\+leave();
        \\+}
        \\+second {
        \\+leave();
        \\+}
        \\+third {
        \\+leave();
        \\+}
        \\
        , .now =
        \\@@ -0,0 +1,8 @@
        \\+first {
        \\+leave();
        \\+}
        \\+second {
        \\+}
        \\+third {
        \\+leave();
        \\+}
        \\
        , .above = "@@ -0,0 +1,8 @@", .below = "first {" },
        .{ .what = "committed, and the same words in other work since", .line = "leave();", .was =
        \\@@ -50,6 +50,7 @@
        \\ read_it();
        \\ check_it();
        \\ if (failed) {
        \\+leave();
        \\ }
        \\ keep_it();
        \\ close_it();
        \\
        , .now =
        \\@@ -120,6 +120,7 @@
        \\ read_that();
        \\ check_that();
        \\ if (failed) {
        \\+leave();
        \\ }
        \\ keep_that();
        \\ close_that();
        \\
        , .above = "@@ -120,6 +120,7 @@", .below = "read_that();" },
        .{ .what = "committed, and more is changed right below it", .line = "leave();", .was =
        \\@@ -50,5 +50,6 @@
        \\ read_it();
        \\ if (failed) {
        \\+leave();
        \\ }
        \\ keep_it();
        \\ close_it();
        \\
        , .now =
        \\@@ -52,4 +52,5 @@
        \\ leave();
        \\ }
        \\ keep_it();
        \\-close_it();
        \\+log_it();
        \\+after_it();
        \\
        , .above = "leave();", .below = "keep_it();" },
        .{ .what = "the first line of a new file, changed", .line = "first();", .was =
        \\@@ -0,0 +1,3 @@
        \\+first();
        \\+second();
        \\+third();
        \\
        , .now =
        \\@@ -0,0 +1,3 @@
        \\+first(now);
        \\+second();
        \\+third();
        \\
        , .above = "first(now);", .below = "second();" },
        .{ .what = "changed in a new file with most of the rest", .line = "three();", .was =
        \\@@ -0,0 +1,5 @@
        \\+one();
        \\+two();
        \\+three();
        \\+four();
        \\+five();
        \\
        , .now =
        \\@@ -0,0 +1,5 @@
        \\+first();
        \\+two();
        \\+three(now);
        \\+four();
        \\+last();
        \\
        , .above = "three(now);", .below = "four();" },
        .{ .what = "taken back, as a line is added over the next change", .line = "shut();", .was =
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\@@ -50,2 +51,3 @@
        \\ more();
        \\+other();
        \\ less();
        \\
        , .now =
        \\@@ -50,2 +50,4 @@
        \\+fresh();
        \\ more();
        \\+other();
        \\ less();
        \\
        , .above = "@@ -50,2 +50,4 @@", .below = "fresh();" },
        .{ .what = "taken out with what was below it, as the next change starts with a new line", .line = "shut();", .was =
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
        , .now =
        \\@@ -10,2 +10,1 @@
        \\ open();
        \\-next();
        \\@@ -50,1 +49,2 @@
        \\+fresh();
        \\ more();
        \\
        , .above = "@@ -10,2 +10,1 @@", .below = "open();" },
        .{ .what = "taken out, as an old line that reads the same comes into view", .line = "shut();", .was =
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\@@ -50,1 +51,2 @@
        \\ more();
        \\+other();
        \\
        , .now =
        \\@@ -50,1 +50,2 @@
        \\ more();
        \\+other();
        \\@@ -90,2 +91,3 @@
        \\ shut();
        \\+extra();
        \\ done();
        \\
        , .above = "@@ -50,1 +50,2 @@", .below = "more();" },
        .{ .what = "taken out, with many lines added above", .line = "shut();", .was =
        \\@@ -10,2 +10,4 @@
        \\+first();
        \\ open();
        \\+shut();
        \\ next();
        \\
        , .now =
        \\@@ -1,1 +1,9 @@
        \\+a();
        \\+b();
        \\+c();
        \\+d();
        \\+e();
        \\+f();
        \\+g();
        \\+h();
        \\ top();
        \\@@ -10,2 +18,3 @@
        \\+first();
        \\ open();
        \\ next();
        \\
        , .above = "@@ -10,2 +18,3 @@", .below = "first();" },
        .{ .what = "moved, with more of the same written further off", .line = "shut();", .was =
        \\@@ -100,2 +100,4 @@
        \\+first();
        \\ open();
        \\+shut();
        \\ next();
        \\
        , .now =
        \\@@ -10,1 +10,2 @@
        \\ far_up();
        \\+shut();
        \\@@ -90,1 +91,2 @@
        \\ near_by();
        \\+shut();
        \\@@ -100,2 +102,3 @@
        \\+first();
        \\ open();
        \\ next();
        \\@@ -300,1 +303,2 @@
        \\ far_down();
        \\+shut();
        \\
        , .above = "near_by();", .below = "@@ -100,2 +102,3 @@" },
    };
    const head = "diff --git a/src/exits.zig b/src/exits.zig\n--- a/src/exits.zig\n+++ b/src/exits.zig\n";
    var wrong: usize = 0;
    inline for (cases) |case| {
        var h: Harness = undefined;
        try h.init(1440, head ++ case.was);
        defer h.deinit();
        try h.startCommentAt(case.line, case.nth);
        h.write("Say goodbye first");
        try h.save();
        try h.changeDiff(head ++ case.now);
        h.expectBetween("Say goodbye first", case.above, case.below) catch |err| {
            std.debug.print("{s}: {t}, the comment is on L{?d}\n", .{ case.what, err, h.a.panels.diff_comments.items[0].line_no });
            wrong += 1;
        };
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "ux review: a comment on a removed line follows it back into the file and out again" {
    const head = "diff --git a/src/back.zig b/src/back.zig\n--- a/src/back.zig\n+++ b/src/back.zig\n";
    const removed = head ++
        \\@@ -5,3 +5,3 @@
        \\ above();
        \\-old_way();
        \\+new_way();
        \\ below();
        \\
    ;
    var h: Harness = undefined;
    try h.init(1440, removed);
    defer h.deinit();
    try h.comment("old_way();", "Why not this one?");
    try h.changeDiff(head ++
        \\@@ -5,3 +5,4 @@
        \\ above();
        \\ old_way();
        \\+extra();
        \\ below();
        \\
    );
    try h.expectBetween("Why not this one?", "old_way();", "extra();");
    try h.changeDiff(removed);
    try h.expectBetween("Why not this one?", "old_way();", "new_way();");
}

test "ux review: a comment on the second of two equal lines is on the second again after a look at another scope" {
    const head = "diff --git a/src/twin.zig b/src/twin.zig\n--- a/src/twin.zig\n+++ b/src/twin.zig\n";
    var h: Harness = undefined;
    try h.init(1440, head ++
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\@@ -200,2 +201,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
    );
    defer h.deinit();
    try h.startCommentAt("shut();", 1);
    h.write("The second one");
    try h.save();
    // "Latest turn" has only the first.
    try h.serve(comptime twinBlocks(10, null));
    panels.setScope(&h.a, .turn);
    h.rest();
    // The agent writes two lines above both, and only then back.
    try h.serve(head ++
        \\@@ -1,1 +1,3 @@
        \\+one();
        \\+two();
        \\ top();
        \\@@ -10,2 +12,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\@@ -200,2 +203,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
    );
    panels.setScope(&h.a, .workingTree);
    h.rest();
    try h.addToChat();
    try h.expectMessage("`src/twin.zig:L204` — The second one");
}

test "ux review: a comment made in Branch changes is on its own line in Working tree" {
    const head = "diff --git a/src/both.zig b/src/both.zig\n--- a/src/both.zig\n+++ b/src/both.zig\n";
    const own =
        \\@@ -10,2 +10,3 @@
        \\ open();
        \\+shut();
        \\ next();
        \\
    ;
    var h: Harness = undefined;
    try h.init(1440, head ++ own);
    defer h.deinit();
    panels.setScope(&h.a, .branch);
    h.rest();
    try h.comment("shut();", "Is this needed?");
    // Working tree shows another change first.
    try h.serve(head ++
        \\@@ -3,1 +3,1 @@
        \\-top();
        \\+topper();
        \\
    ++ own);
    panels.setScope(&h.a, .workingTree);
    h.rest();
    try h.expectBetween("Is this needed?", "shut();", "next();");
}

test "ux review: a comment in a long file keeps its line though over a thousand others came" {
    var h: Harness = undefined;
    try h.init(1440, file_one);
    defer h.deinit();
    const path = "src/long.zig";
    var patches: [2]std.ArrayList(u8) = @splat(.empty);
    defer for (&patches) |*patch| patch.deinit(testing.allocator);
    for (&patches, [_]usize{ 0, 3 }, [_]usize{ 0, 1200 }) |*patch, above, below| {
        try patch.print(testing.allocator, "diff --git a/src/long.zig b/src/long.zig\n--- a/src/long.zig\n+++ b/src/long.zig\n@@ -0,0 +1,{d} @@\n", .{2100 + above + below});
        for (0..above) |i| try patch.print(testing.allocator, "+first_{d}();\n", .{i});
        for (0..700) |i| {
            if (i == 690) for (0..below) |n| try patch.print(testing.allocator, "+later_{d}();\n", .{n});
            try patch.print(testing.allocator, "+block_{d} {{\n+work();\n+}}\n", .{i});
        }
    }
    panels.toggleFold(&h.a, path);
    try h.changeDiff(patches[0].items);
    // The end of block 350, one "}" among 700.
    panels.openCommentDraft(&h.a, path, 0, 1052, 1053);
    panels.toggleFold(&h.a, path);
    try h.changeDiff(patches[1].items);
    const draft = &(h.a.panels.comment_draft orelse return error.CommentMissing);
    try testing.expectEqual(@as(?u32, 1056), draft.line_no);
    try testing.expectEqual(@as(?usize, 1055), draft.line_ix);
}

test "ux review: a very long file written anew takes little to find a comment's place in" {
    var counted: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var h: Harness = undefined;
    try h.init(1440, file_one);
    defer h.deinit();
    const path = "src/long.zig";
    var patches: [2]std.ArrayList(u8) = @splat(.empty);
    defer for (&patches) |*patch| patch.deinit(testing.allocator);
    for (&patches, [_][]const u8{ "was", "is" }) |*patch, word| {
        try patch.appendSlice(testing.allocator, "diff --git a/src/long.zig b/src/long.zig\n--- a/src/long.zig\n+++ b/src/long.zig\n@@ -0,0 +1,8000 @@\n");
        for (0..8000) |i| try patch.print(testing.allocator, "+{s}_{d}();\n", .{ word, i });
    }
    // Folded, so that what is measured isn't the drawing.
    panels.toggleFold(&h.a, path);
    try h.changeDiff(patches[0].items);
    panels.openCommentDraft(&h.a, path, 0, 4000, 4001);
    panels.toggleFold(&h.a, path);
    h.a.panels.gpa = counted.allocator();
    try h.changeDiff(patches[1].items);
    h.a.panels.gpa = testing.allocator;
    const draft = &(h.a.panels.comment_draft orelse return error.CommentMissing);
    try testing.expectEqual(@as(?usize, null), draft.line_ix);
    try testing.expectEqual(@as(?u32, 4001), draft.line_no);
    // Comparing every line with every other would take 500 MB, and seconds.
    try testing.expect(counted.allocated_bytes < 64 << 20);
}

test "ux review: Reopen closed tab brings the review back though Undo is gone by then" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.review();
    h.a.closeArchiving(true);
    h.rest();
    h.t.advance(@floatCast(optimistic.undo_ttl_s + 1));
    try testing.expect(h.a.optimistic.undo == null);
    try h.list(&.{ "a!", "b" });
    try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
    h.a.reopenClosedTab();
    h.rest();
    try testing.expectEqualStrings("a", h.a.selected.?);
    if (h.a.panels.diff == null) panels.addDiffsTab(&h.a);
    h.rest();
    try h.expectReview(true);
}

test "ux review: a chat deleted after closing its tab archived it leaves no review behind" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.review();
    h.a.closeArchiving(true);
    h.rest();
    h.t.advance(@floatCast(optimistic.undo_ttl_s + 1));
    try h.list(&.{ "a!", "b" });
    // Held for "Reopen closed tab", which can't bring back a deleted chat.
    try testing.expectEqual(@as(u32, 1), h.a.panels.kept.count());
    try h.list(&.{"b"});
    try testing.expectEqual(@as(u32, 0), h.a.panels.kept.count());
}

test "ux review: a chat opened again while its archive can be undone has its review, and keeps what is added to it" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.review();
    try h.goTo("b");
    h.a.setArchived("a", true);
    h.rest();
    try h.goTo("a");
    try h.expectReview(true);
    try h.press("Mark reviewed src/two.zig", 0);
    // Undone from another chat, and it has both.
    try h.goTo("b");
    optimistic.undoArchive(&h.a);
    h.rest();
    try h.goTo("a");
    try testing.expect(h.t.hasText("2/2 reviewed"));
    try testing.expect(h.inPanel("Say why it moved") != null);
}

test "ux review: a late refusal with the chat open again leaves its review on screen" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.review();
    try h.goTo("b");
    try h.serveWith(two_files, "the made-up engine is busy");
    h.a.engine.hold = true;
    h.a.setArchived("a", true);
    h.rest();
    optimistic.State.clearUndo(&h.a.optimistic, h.a.gpa);
    try h.goTo("a");
    h.a.engine.hold = false;
    while (h.a.engine.held.items.len > 0) try h.release("");
    try testing.expect(!h.a.findChat("a").?.archived);
    try h.expectReview(true);
    try h.goTo("b");
    try testing.expectEqual(@as(usize, 1), panels.keptReviews(&h.a.panels));
    try h.goTo("a");
    try h.expectReview(true);
}

test "ux review: a chat removed while the engine is away leaves no review once the list says it is gone" {
    for ([_]bool{ true, false }) |archive| {
        for ([_]bool{ true, false }) |open| {
            var h: Harness = undefined;
            try h.init(1440, two_files);
            defer h.deinit();
            try h.review();
            if (!open) try h.goTo("b");
            h.offline();
            if (archive) {
                h.a.setArchived("a", true);
                h.rest();
                optimistic.State.clearUndo(&h.a.optimistic, h.a.gpa);
                h.a.openChat("b", null);
                h.rest();
            } else h.delete("a");
            try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
            // Somebody removed it from another device meanwhile.
            try h.serve(two_files);
            h.a.engine.state = .connected;
            const left: []const []const u8 = if (archive) &.{ "a!", "b" } else &.{"b"};
            try h.list(left);
            try testing.expectEqual(@as(u32, 0), h.a.panels.kept.count());
        }
    }
}

test "ux review: Branch changes follows the folder again after a lost connection, and a chat list asks for nothing while it does" {
    var h: Harness = undefined;
    try h.init(1440, file_one);
    defer h.deinit();
    h.a.engine.hold = true;
    h.a.panels.scope = .branch;
    panels.showTab(&h.a, h.a.panels.active);
    try h.release("src/one.zig");
    try testing.expect(h.a.panels.w_diffs != null);
    const n = h.asked();
    try h.list(&.{ "a", "b" });
    try testing.expectEqual(n, h.asked());
    h.offline();
    try h.serve(file_two);
    h.a.engine.state = .connected;
    App.stateChanged(&h.a, .connected);
    try h.list(&.{ "a", "b" });
    try testing.expect(h.a.panels.w_diffs != null);
    // What changed while nobody listened is there too: the engine says first
    // how the folder is.
    try h.word("checkout", "/synthetic/project", "moved");
    try h.release("src/two.zig");
    try testing.expect(h.inPanel("src/two.zig") != null);
}

test "ux review: a diff on screen stays while its computer is off, and what changed shows once it is back" {
    for ([_]panels.Scope{ .workingTree, .branch, .turn }) |scope| {
        errdefer std.debug.print("in {s}\n", .{scope.label()});
        var h: Harness = undefined;
        try h.init(1440, file_one);
        defer h.deinit();
        try h.readIn(scope);
        // Off: the watch ends, and any call to that computer fails.
        try h.refuseDiff("the device can't be reached");
        try h.a.engine.mux.dispatch(try std.fmt.bufPrint(&h.buf, "{{\"id\":{d},\"err\":\"the device can't be reached\"}}", .{h.a.panels.w_diffs.?}));
        h.rest();
        for (0..2) |_| {
            try h.list(&.{ "a", "b" });
            try testing.expect(h.a.panels.w_diffs == null);
            try testing.expect(h.inPanel("src/one.zig") != null);
        }
        // Back, with another file changed.
        h.a.engine.hold = true;
        try h.serve(file_two);
        try h.list(&.{ "a", "b" });
        try h.word("checkout", "/synthetic/project", "moved");
        try h.release("src/two.zig");
        try testing.expect(h.inPanel("src/two.zig") != null);
    }
}

test "ux review: a diff on screen stays when a restarted engine has forgotten its turn, until the folder moves" {
    for ([_]panels.Scope{ .workingTree, .branch, .turn }) |scope| {
        errdefer std.debug.print("in {s}\n", .{scope.label()});
        var h: Harness = undefined;
        try h.init(1440, file_one);
        defer h.deinit();
        try h.readIn(scope);
        const n = h.asked();
        h.offline();
        h.a.engine.hold = true;
        try h.refuseDiff("no turn recorded");
        h.a.engine.state = .connected;
        App.stateChanged(&h.a, .connected);
        try h.list(&.{ "a", "b" });
        // The folder is as it was read.
        try h.word("checkout", "/synthetic/project", try h.sumOf(file_one));
        try testing.expectEqual(n, h.asked());
        try testing.expect(h.inPanel("src/one.zig") != null);
        try h.word("checkout", "/synthetic/project", "moved");
        try testing.expectEqual(n + 1, h.asked());
    }
}

test "ux review: a diff that couldn't be read is asked for again once its computer is back" {
    var h: Harness = undefined;
    try h.init(1440, file_one);
    defer h.deinit();
    try h.refuseDiff("the device can't be reached");
    panels.setScope(&h.a, .branch);
    h.rest();
    try testing.expect(h.inPanel("the device can't be reached") != null);
    try h.serve(file_two);
    try h.list(&.{ "a", "b" });
    try testing.expect(h.inPanel("the device can't be reached") == null);
    try testing.expect(h.inPanel("src/two.zig") != null);
}

test "ux review: while the folder is listened to, a chat list asks for no diff again, neither one on its way nor one that couldn't be read" {
    var h: Harness = undefined;
    try h.init(1440, file_one);
    defer h.deinit();
    try h.readIn(.branch);
    const watch = h.a.panels.w_diffs.?;
    const watches = try h.watches();
    try h.refuseDiff("no branch to compare with");
    panels.setScope(&h.a, .branch);
    h.rest();
    try testing.expect(h.inPanel("no branch to compare with") != null);
    var n = h.asked();
    for (0..3) |_| try h.list(&.{ "a", "b" });
    try testing.expectEqual(n, h.asked());
    try testing.expect(h.inPanel("no branch to compare with") != null);
    try testing.expectEqual(watch, h.a.panels.w_diffs.?);
    try testing.expectEqual(watches, try h.watches());
    // Another chat, whose diff takes its time.
    h.a.engine.hold = true;
    try h.serve(file_two);
    try h.goTo("b");
    try testing.expect(h.a.panels.diff == null and h.a.panels.diff_loading);
    n = h.asked();
    for (0..3) |_| try h.list(&.{ "a", "b" });
    try testing.expectEqual(n, h.asked());
    try h.release("src/two.zig");
    try testing.expect(h.inPanel("src/two.zig") != null);
}

test "ux review: a chat list doesn't retry a refused first diff while the folder watch is live" {
    var h: Harness = undefined;
    try h.init(1440, file_one);
    defer h.deinit();
    h.a.engine.hold = true;
    h.a.panels.scope = .branch;
    try h.refuseDiff("no branch to compare with");
    try h.goTo("b");
    try h.release("no branch to compare with");
    try testing.expect(h.a.panels.diff == null);
    try testing.expect(h.inPanel("no branch to compare with") != null);
    const watch = h.a.panels.w_diffs.?;
    const n = h.asked();
    for (0..3) |_| try h.list(&.{ "a", "b" });
    try testing.expectEqual(n, h.asked());
    try testing.expectEqual(watch, h.a.panels.w_diffs.?);
    try testing.expect(h.inPanel("no branch to compare with") != null);
}

test "ux review: a chat list listens to no folder while Changes isn't in front, and it listens again once it is" {
    for ([_]bool{ true, false }) |closed| {
        errdefer std.debug.print("{s}\n", .{if (closed) "the panel closed" else "another tab in front"});
        var h: Harness = undefined;
        try h.init(1440, file_one);
        defer h.deinit();
        try h.readIn(.workingTree);
        const changes = h.a.panels.active;
        if (closed) panels.toggleHost(&h.a) else try coverChanges(&h);
        h.rest();
        h.offline();
        h.a.engine.hold = true;
        try h.serve(file_two);
        h.a.engine.state = .connected;
        App.stateChanged(&h.a, .connected);
        const n = h.asked();
        const watches = try h.watches();
        for (0..3) |_| try h.list(&.{ "a", "b" });
        try testing.expect(h.a.panels.w_diffs == null);
        try testing.expectEqual(watches, try h.watches());
        try testing.expectEqual(n, h.asked());
        if (closed) panels.toggleHost(&h.a) else panels.showTab(&h.a, changes);
        h.rest();
        try testing.expect(h.a.panels.w_diffs != null);
        try testing.expectEqual(watches + 1, try h.watches());
        try h.release("src/two.zig");
        try testing.expect(h.inPanel("src/two.zig") != null);
    }
}

test "ux review: Review shows nothing of the last scope while its own diff is on its way" {
    for ([_]bool{ true, false }) |latest| {
        var h: Harness = undefined;
        try h.init(1440, two_files);
        defer h.deinit();
        if (!latest) {
            panels.setScope(&h.a, .turn);
            h.rest();
        }
        h.a.engine.hold = true;
        try h.serve(file_first);
        const n = h.asked();
        @import("view_turn_work.zig").review(&h.a, "a", latest);
        h.rest();
        try testing.expect(h.t.hasText(if (latest) "Latest turn" else "Working tree"));
        try testing.expect(h.inPanel("src/one.zig") == null);
        try testing.expect(h.inPanel("Preparing diff") != null);
        try testing.expectEqual(n + 1, h.asked());
        try h.release("a_first.zig");
        try testing.expect(h.inPanel("a_first.zig") != null);
        // The same line pressed again leaves what is there.
        @import("view_turn_work.zig").review(&h.a, "a", latest);
        h.rest();
        try testing.expect(h.inPanel("a_first.zig") != null);
    }
}

test "ux review: a partial diff says so beside two chats or three, with nothing over it past the panel's edge" {
    for ([_]usize{ 2, 3 }) |chats| {
        var h: Harness = undefined;
        try h.init(1900, two_files);
        defer h.deinit();
        h.a.splitOpening(.horizontal, "b");
        h.rest();
        if (chats == 3) h.a.splitOpening(.horizontal, "c");
        h.truncated = true;
        try h.changeDiff(two_files);
        try testing.expectEqual(chats, h.a.tabs.layout().?.panes.items.len);
        var wrong: usize = 0;
        var width: f32 = 1900;
        while (width >= 760) : (width -= 20) {
            h.t.resize(width, 900);
            h.rest();
            const said = h.inPanel("Partial") orelse return error.WarningMissing;
            const chrome = h.a.view.chrome;
            const right = chrome.x + chrome.width;
            for (h.t.ctx.nodes.items) |node| switch (node.content) {
                .text => |tx| if (node.rect.x >= right - chrome.host_width - 1 and node.rect.w > 0 and @abs(node.rect.y + node.rect.h / 2 - said.y - said.h / 2) < 12) {
                    // The warning's own colour goes 6 past its words.
                    const end = node.rect.x + node.rect.w + @as(f32, if (std.mem.startsWith(u8, tx.str, "Partial")) 6 else 0);
                    if (end <= right + 0.5) continue;
                    wrong += 1;
                    std.debug.print("{d} chats at {d}: \"{s}\" ends at {d}, the panel at {d}\n", .{ chats, width, tx.str, end, right });
                },
                else => {},
            };
        }
        try testing.expectEqual(@as(usize, 0), wrong);
        // Cut to one word, it says the rest when pointed at.
        try testing.expect(h.inPanel("Partial snapshot") == null);
        const said = h.inPanel("Partial").?;
        h.t.moveTo(said.x + said.w / 2, said.y + said.h / 2);
        h.t.advance(1);
        try testing.expectEqualStrings("Partial snapshot", h.t.tooltipText() orelse return error.TooltipMissing);
    }
}

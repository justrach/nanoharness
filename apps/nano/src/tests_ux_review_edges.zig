//! The breaker's tests for docs/test-plans/changes-review-notes.md: what a
//! person ticks and writes while reviewing changes, at the edges. Made-up
//! chats and diffs only.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const panels = @import("app_panels.zig");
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

    fn init(h: *Harness, width: f32, patch: []const u8) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = true;
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"a","deviceId":"made-up","cwd":"/synthetic/project","title":"First notes","archived":false,"createdAt":"2026-10-05T00:00:00Z"},
            \\ {"id":"b","deviceId":"made-up","cwd":"/synthetic/project","title":"Second notes","archived":false,"createdAt":"2026-10-04T00:00:00Z"}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.a.openChat("a", null);
        try h.serve(patch);
        h.a.engine.state = .connected;
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = width, .height = 900, .dark = true });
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
};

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

test "ux review: with another tab over Changes its keys do nothing" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.press("Mark reviewed src/one.zig", 0);
    panels.openDesignCanvas(&h.a);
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

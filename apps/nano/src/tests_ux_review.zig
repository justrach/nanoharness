//! What a person wrote or ticked while reviewing changes is still there when
//! they come back, on the right line, and never on another chat
//! (docs/test-plans/changes-review-notes.md). Synthetic chats and diffs only.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const ws = @import("ws.zig");
const panels = @import("app_panels.zig");
const view_diffs = @import("view_diffs.zig");
const strip = @import("view_tab_strip.zig");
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

/// The same file with an edit above the other two: every line below keeps
/// its number and its words, but sits one hunk further down.
const file_one_with_edit_above =
    \\diff --git a/src/one.zig b/src/one.zig
    \\--- a/src/one.zig
    \\+++ b/src/one.zig
    \\@@ -1,2 +1,2 @@
    \\-old_head_one();
    \\+new_head_one();
    \\ rest_one();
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

const long_path =
    \\diff --git a/packages/uploader/src/tests_upload_resume.zig b/packages/uploader/src/tests_upload_resume.zig
    \\--- a/packages/uploader/src/tests_upload_resume.zig
    \\+++ b/packages/uploader/src/tests_upload_resume.zig
    \\@@ -5,2 +5,2 @@ fn resumed() void {
    \\-old_resume();
    \\+new_resume();
    \\ end_resume();
    \\
;

const long_name =
    \\diff --git a/tests_upload_resume_after_restart.zig b/tests_upload_resume_after_restart.zig
    \\--- a/tests_upload_resume_after_restart.zig
    \\+++ b/tests_upload_resume_after_restart.zig
    \\@@ -5,2 +5,2 @@ fn resumed() void {
    \\-old_resume();
    \\+new_resume();
    \\ end_resume();
    \\
;

const long_picture =
    \\diff --git a/packages/uploader/pictures/upload_resume_steps.dat b/packages/uploader/pictures/upload_resume_steps.dat
    \\index 1111111..2222222 100644
    \\Binary files a/packages/uploader/pictures/upload_resume_steps.dat and b/packages/uploader/pictures/upload_resume_steps.dat differ
    \\
;

/// Two added lines that read the same: L11 and L13.
const twin_lines =
    \\diff --git a/src/twin.zig b/src/twin.zig
    \\--- a/src/twin.zig
    \\+++ b/src/twin.zig
    \\@@ -10,3 +10,5 @@
    \\ open_first();
    \\+}
    \\ open_second();
    \\+}
    \\ end_second();
    \\
;

/// The same file with two lines added above: the first of the two is L13
/// now, where the second was, and the second is L15.
const twin_lines_moved =
    \\diff --git a/src/twin.zig b/src/twin.zig
    \\--- a/src/twin.zig
    \\+++ b/src/twin.zig
    \\@@ -10,3 +10,7 @@
    \\+head_one();
    \\+head_two();
    \\ open_first();
    \\+}
    \\ open_second();
    \\+}
    \\ end_second();
    \\
;

/// Two files, each with a line wider than the panel, so each scrolls
/// sideways. The same row of both is a different line: L2 and L32.
const two_wide_files =
    \\diff --git a/docs/alpha.md b/docs/alpha.md
    \\--- a/docs/alpha.md
    \\+++ b/docs/alpha.md
    \\@@ -1,2 +1,3 @@
    \\+alpha one is a made-up line that goes on and on, well past the right edge of the panel, so that this file has to scroll sideways to be read in full by anyone
    \\ alpha two
    \\ alpha three
    \\diff --git a/docs/beta.md b/docs/beta.md
    \\--- a/docs/beta.md
    \\+++ b/docs/beta.md
    \\@@ -31,2 +31,3 @@
    \\+beta one is a made-up line that goes on and on, well past the right edge of the panel, so that this file has to scroll sideways to be read in full by anyone
    \\ beta two
    \\ beta three
    \\
;

/// A finished turn that changed a file: its reply ends in a "Review" line.
const finished_turn =
    \\{"reset":[
    \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the made-up module"}]},
    \\ {"id":"r","role":"assistant","status":"complete","parts":[
    \\  {"id":"e","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"src/one.zig"},"diffStats":[{"path":"src/one.zig","additions":3,"deletions":2}]},
    \\  {"id":"t","kind":"text","text":"The made-up module is tidy."}]}]}
;

test {
    _ = @import("tests_turn_review.zig");
}

pub const Harness = struct {
    a: App,
    t: ui.Tester,

    /// Chat "a" is open, chat "b" is beside it in the list, and every diff
    /// asked for is `patch` until `serve` says otherwise.
    pub fn init(h: *Harness, width: f32, patch: []const u8) !void {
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
    }

    pub fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    /// What the engine answers a request for a diff with, from now on.
    fn serve(h: *Harness, patch: []const u8) !void {
        try h.serveAt("checkout", patch);
    }

    fn serveAt(h: *Harness, checkout: []const u8, patch: []const u8) !void {
        var sum: [32]u8 = undefined;
        const scene = try std.json.Stringify.valueAlloc(testing.allocator, .{
            .GetCheckoutDiff = .{
                .checkoutId = checkout,
                .checksum = try std.fmt.bufPrint(&sum, "{x}", .{std.hash.Wyhash.hash(0, patch)}),
                .patch = patch,
                .additions = 4,
                .deletions = 3,
            },
            .FocusChat = .{ .ok = true },
            .Mutate = .{ .ok = true },
            .DiscardWorkingTree = .{ .ok = true },
        }, .{});
        defer testing.allocator.free(scene);
        const next = try std.json.parseFromSlice(std.json.Value, testing.allocator, scene, .{ .allocate = .alloc_always });
        if (h.a.engine.scene) |*old| old.deinit();
        h.a.engine.scene = next;
    }

    /// Lets replies arrive (a frame after they are asked for) and motion end.
    pub fn rest(h: *Harness) void {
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

    fn openChanges(h: *Harness) !void {
        panels.addDiffsTab(&h.a);
        h.rest();
        try testing.expect(h.a.panels.diff != null);
    }

    pub fn goTo(h: *Harness, chat: []const u8) !void {
        h.a.openChat(chat, null);
        h.rest();
        try testing.expectEqualStrings(chat, h.a.selected.?);
    }

    /// Where the side panel draws a text containing `words`.
    pub fn inPanel(h: *Harness, words: []const u8) ?ui.Rect {
        const chrome = h.a.view.chrome;
        const left = chrome.x + chrome.width - chrome.host_width - 1;
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (n.rect.x >= left and std.mem.indexOf(u8, tx.str, words) != null) return n.rect,
            else => {},
        };
        return null;
    }

    fn countInPanel(h: *Harness, words: []const u8) usize {
        const chrome = h.a.view.chrome;
        const left = chrome.x + chrome.width - chrome.host_width - 1;
        var n: usize = 0;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (node.rect.x >= left and std.mem.indexOf(u8, tx.str, words) != null) {
                n += 1;
            },
            else => {},
        };
        return n;
    }

    /// The text `words` in the header of `path`.
    fn inHeader(h: *Harness, path: []const u8, words: []const u8) ?ui.Rect {
        const name = h.inPanel(path) orelse return null;
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (n.rect.x > name.x and std.mem.eql(u8, tx.str, words) and
                @abs((n.rect.y + n.rect.h / 2) - (name.y + name.h / 2)) < 16) return n.rect,
            else => {},
        };
        return null;
    }

    fn clickRect(h: *Harness, r: ui.Rect) void {
        h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        h.rest();
    }

    /// Presses the tick of a file nobody has reviewed. Its words are RV-13's
    /// to pin, so both the old and the new ones are found here.
    fn tick(h: *Harness, path: []const u8) !void {
        const r = h.inHeader(path, "Mark reviewed") orelse h.inHeader(path, "Reviewed") orelse return error.TickMissing;
        h.clickRect(r);
    }

    fn ticked(h: *Harness, path: []const u8) !bool {
        const d = h.a.panels.diff orelse return error.DiffMissing;
        for (d.files) |f| if (std.mem.eql(u8, f.path, path)) return panels.isReviewed(&h.a.panels, f);
        return error.FileMissing;
    }

    /// Presses the "+" beside a line of code: the marker sits in the 28
    /// points left of the code, which starts 12 into its own box.
    fn startComment(h: *Harness, code: []const u8) !void {
        const r = h.t.findText(code) orelse return error.LineMissing;
        h.t.click(r.x - 12 - 14, r.y + r.h / 2);
        h.rest();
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

    /// `words` are drawn below the line `above` and over the line `below`.
    fn expectBetween(h: *Harness, words: []const u8, above: []const u8, below: []const u8) !void {
        const top = h.inPanel(above) orelse return error.LineAboveMissing;
        const bottom = h.inPanel(below) orelse return error.LineBelowMissing;
        const at = h.inPanel(words) orelse return error.WordsMissing;
        try testing.expect(at.y >= top.y + top.h);
        try testing.expect(at.y + at.h <= bottom.y);
    }

    /// The button that puts the saved comments into the message box. Its
    /// words are RV-13's to pin, so both the old and the new are found here.
    fn addButton(h: *Harness) ?ui.Rect {
        for (h.t.ctx.a11y_items.items) |item| {
            const old = std.mem.startsWith(u8, item.label, "Send ") and std.mem.indexOf(u8, item.label, " comment") != null;
            const new = std.mem.startsWith(u8, item.label, "Add ") and std.mem.endsWith(u8, item.label, " to chat");
            if (old or new) return h.t.ctx.nodes.items[item.node_index].rect;
        }
        return null;
    }

    fn addToChat(h: *Harness) !void {
        h.clickRect(h.addButton() orelse return error.AddButtonMissing);
    }

    fn expectMessage(h: *Harness, words: []const u8, there: bool) !void {
        const found = std.mem.indexOf(u8, h.a.composer.text(), words) != null;
        testing.expectEqual(there, found) catch |err| {
            std.debug.print("message box: \"{s}\", looking for \"{s}\"\n", .{ h.a.composer.text(), words });
            return err;
        };
    }

    /// Presses each key of `words` as a keyboard sends it: with no text field
    /// focused it is offered as a shortcut first, and types what is left.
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

    /// The finished turn's "Review", pressed.
    fn clickReview(h: *Harness) !void {
        const doc = try std.json.parseFromSlice(std.json.Value, testing.allocator, finished_turn, .{});
        defer doc.deinit();
        try h.a.transcript.apply(doc.value);
        h.rest();
        try h.t.clickText("Review");
        h.rest();
        try testing.expect(h.a.panels.host_open);
    }

    fn pressReview(h: *Harness) !void {
        try h.clickReview();
        try testing.expect(h.t.hasText("Hunk 1/3"));
        try testing.expect(h.t.hasText("0/2 reviewed"));
    }

    pub fn requestsWith(h: *Harness, words: []const u8) usize {
        var n: usize = 0;
        for (h.a.engine.sent.items) |frame| {
            if (std.mem.indexOf(u8, frame, words) != null) n += 1;
        }
        return n;
    }
};

// ---- Coming back to a chat ----

test "ux review: ticks and saved comments are there after a visit to another chat" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.tick("src/one.zig");
    try h.comment("new_tail_one();", "Say why it moved");
    try testing.expect(h.t.hasText("1/2 reviewed"));
    // Twice: the second visit must keep what the first one put back.
    for (0..2) |_| {
        try h.goTo("b");
        try h.goTo("a");
        try testing.expect(h.t.hasText("1/2 reviewed"));
        try testing.expect(try h.ticked("src/one.zig"));
        try testing.expect(!try h.ticked("src/two.zig"));
        try h.expectBetween("Say why it moved", "new_tail_one();", "end_one();");
        try testing.expect(h.inPanel("L41") != null);
        try testing.expect(h.addButton() != null);
    }
}

test "ux review: ticks and comments are there after a new tab and back" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.tick("src/two.zig");
    try h.comment("const new_one = 2;", "Name it better");
    h.a.newTab();
    h.rest();
    try testing.expect(h.a.selected == null);
    try testing.expect(h.inPanel("Name it better") == null);
    try h.goTo("a");
    try testing.expect(h.t.hasText("1/2 reviewed"));
    try testing.expect(try h.ticked("src/two.zig"));
    try h.expectBetween("Name it better", "const new_one = 2;", "const more_one = 3;");
}

test "ux review: in a split, a press in the other chat and one back keeps the review" {
    var h: Harness = undefined;
    try h.init(1600, two_files);
    defer h.deinit();
    h.a.splitOpening(.horizontal, "b");
    h.rest();
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    h.a.focusPane(0);
    h.rest();
    try testing.expectEqualStrings("a", h.a.selected.?);
    try h.openChanges();
    try h.tick("src/one.zig");
    try h.comment("const new_one = 2;", "Name it better");
    h.a.focusPane(1);
    h.rest();
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expect(h.t.hasText("0/2 reviewed"));
    try testing.expect(h.inPanel("Name it better") == null);
    h.a.focusPane(0);
    h.rest();
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expect(h.t.hasText("1/2 reviewed"));
    try testing.expect(h.inPanel("Name it better") != null);
}

test "ux review: a comment being written is still being written after a visit to another chat" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.startComment("new_tail_one();");
    h.write("Half a thought");
    try h.expectBetween("Half a thought", "new_tail_one();", "end_one();");
    try h.goTo("b");
    try testing.expect(h.inPanel("Half a thought") == null);
    try h.goTo("a");
    try h.expectBetween("Half a thought", "new_tail_one();", "end_one();");
    // Still a box, not a saved comment: it can be saved now, on its line.
    try testing.expect(h.addButton() == null);
    try h.save();
    try h.expectBetween("Half a thought", "new_tail_one();", "end_one();");
    try h.addToChat();
    try h.expectMessage("`src/one.zig:L41` — Half a thought", true);
}

test "ux review: comments stay on their lines when an edit above moved them" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.comment("new_tail_one();", "Say why it moved");
    try h.startComment("const new_one = 2;");
    h.write("Half a thought");
    try h.goTo("b");
    try h.serve(file_one_with_edit_above ++ file_two);
    try h.goTo("a");
    try testing.expect(h.t.hasText("new_head_one();"));
    try h.expectBetween("Say why it moved", "new_tail_one();", "end_one();");
    try h.expectBetween("Half a thought", "const new_one = 2;", "const more_one = 3;");
}

test "ux review: a comment on one of two identical lines stays on that one when an edit above moved both" {
    var h: Harness = undefined;
    try h.init(1440, twin_lines);
    defer h.deinit();
    try h.openChanges();
    // The "+" of the second "}": the row under this one, 21 points down.
    const above = h.t.findText("open_second();") orelse return error.LineMissing;
    h.t.click(above.x - 12 - 14, above.y + above.h / 2 + 21);
    h.rest();
    h.write("Close it later");
    try h.save();
    try h.expectBetween("Close it later", "open_second();", "end_second();");
    try testing.expect(h.inPanel("L13") != null);
    try h.goTo("b");
    try h.serve(twin_lines_moved);
    try h.goTo("a");
    try testing.expect(h.t.hasText("head_one();"));
    try h.expectBetween("Close it later", "open_second();", "end_second();");
    try h.addToChat();
    try h.expectMessage("`src/twin.zig:L15` — Close it later", true);
}

test "ux review: a tick lapses when that file changed while away, and the others stay" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.tick("src/one.zig");
    try h.tick("src/two.zig");
    try testing.expect(h.t.hasText("2/2 reviewed"));
    try h.goTo("b");
    try h.serve(file_one_changed ++ file_two);
    try h.goTo("a");
    try testing.expect(h.t.hasText("const more_one = 4;"));
    try testing.expect(h.t.hasText("1/2 reviewed"));
    try testing.expect(!try h.ticked("src/one.zig"));
    try testing.expect(try h.ticked("src/two.zig"));
}

test "ux review: coming back starts at the first file and hunk" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    panels.stepDiffFile(&h.a, 1);
    h.rest();
    try testing.expect(h.t.hasText("Hunk 3/3"));
    try h.goTo("b");
    try testing.expect(h.t.hasText("Hunk 1/3"));
    panels.stepDiffHunk(&h.a, 1);
    h.rest();
    try h.goTo("a");
    try testing.expect(h.t.hasText("Hunk 1/3"));
}

// ---- Never on another chat ----

test "ux review: another chat with the same changes shows none of the first chat's review" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.tick("src/one.zig");
    try h.comment("new_tail_one();", "Say why it moved");
    try h.startComment("const new_one = 2;");
    h.write("Half a thought");
    try h.goTo("b");
    try testing.expect(h.t.hasText("new_tail_one();"));
    try testing.expect(h.t.hasText("0/2 reviewed"));
    try testing.expect(!try h.ticked("src/one.zig"));
    try testing.expect(h.inPanel("Say why it moved") == null);
    try testing.expect(h.inPanel("Half a thought") == null);
    try testing.expect(h.inPanel("Comment on L") == null);
    try testing.expect(h.addButton() == null);
}

test "ux review: a diff asked for by the last chat never shows in this one" {
    for ([_]bool{ false, true }) |late_one_is_last| {
        var h: Harness = undefined;
        try h.init(1440, file_one);
        defer h.deinit();
        h.a.engine.hold = true;
        panels.addDiffsTab(&h.a);
        h.rest();
        try testing.expect(h.inPanel("Preparing diff…") != null);
        try h.serve(file_two);
        try h.goTo("b");
        if (late_one_is_last) {
            try h.release("src/two.zig");
        } else {
            // The first chat's comes first: this one is still waiting.
            try h.release("src/one.zig");
            try testing.expect(h.inPanel("src/one.zig") == null);
            try testing.expect(h.inPanel("Discard all changes") == null);
            try testing.expect(h.inPanel("Preparing diff…") != null);
        }
        try h.release(if (late_one_is_last) "src/one.zig" else "src/two.zig");
        try testing.expect(h.inPanel("src/two.zig") != null);
        try testing.expect(h.inPanel("new_two();") != null);
        try testing.expect(h.inPanel("src/one.zig") == null);
        try testing.expect(h.t.hasText("0/1 reviewed"));
    }
}

test "ux review: a diff that can't be asked for says so instead of Preparing diff" {
    // A socket that fails when it is written to.
    const dead = try testing.allocator.create(ws.Client);
    defer testing.allocator.destroy(dead);
    dead.* = .{ .io = testing.io, .stream = undefined, .rd = undefined, .wr = undefined };
    dead.wr.interface = .failing;
    const Case = struct { client: ?*ws.Client, says: []const u8 };
    for ([_]Case{ .{ .client = null, .says = "not connected" }, .{ .client = dead, .says = "send failed" } }) |case| {
        var h: Harness = undefined;
        try h.init(1440, two_files);
        defer h.deinit();
        // Only while Changes opens; the scene answers everything after it.
        const scene = h.a.engine.scene;
        h.a.engine.scene = null;
        h.a.engine.client = case.client;
        panels.addDiffsTab(&h.a);
        h.a.engine.client = null;
        h.a.engine.scene = scene;
        h.rest();
        try testing.expect(h.inPanel("Preparing diff…") == null);
        try testing.expect(h.inPanel(case.says) != null);
    }
}

test "ux review: each chat's comments go into its own message and clear only there" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.tick("src/two.zig");
    try h.comment("const new_one = 2;", "From the first chat");
    try h.goTo("b");
    try h.comment("new_two();", "From the second chat");
    try h.addToChat();
    try h.expectMessage("`src/two.zig:L5` — From the second chat", true);
    try h.expectMessage("From the first chat", false);
    try testing.expect(h.inPanel("From the second chat") == null);

    // The first chat's is untouched by that.
    try h.goTo("a");
    try h.expectMessage("From the second chat", false);
    try h.expectBetween("From the first chat", "const new_one = 2;", "const more_one = 3;");
    try testing.expect(h.inPanel("From the second chat") == null);
    try h.addToChat();
    try h.expectMessage("`src/one.zig:L11` — From the first chat", true);
    try h.expectMessage("From the second chat", false);
    try testing.expect(h.inPanel("From the first chat") == null);
    // Its tick isn't a comment: it stays.
    try testing.expect(h.t.hasText("1/2 reviewed"));

    // Put into the message, a comment doesn't come back with the chat.
    try h.goTo("b");
    try h.goTo("a");
    try testing.expect(h.inPanel("From the first chat") == null);
    try testing.expect(h.addButton() == null);
    try testing.expect(h.t.hasText("1/2 reviewed"));
}

// ---- What is kept, and for how long ----

test "ux review: archiving a chat drops the review kept for it" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.tick("src/one.zig");
    try h.comment("new_tail_one();", "Say why it moved");
    try h.startComment("const new_one = 2;");
    h.write("Half a thought");
    try h.goTo("b");
    try testing.expectEqual(@as(usize, 1), panels.keptReviews(&h.a.panels));
    h.a.setArchived("a", true);
    h.rest();
    try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
    // Brought back later, it starts clean.
    h.a.setArchived("a", false);
    h.rest();
    try h.goTo("a");
    try testing.expect(h.t.hasText("0/2 reviewed"));
    try testing.expect(h.inPanel("Say why it moved") == null);
    try testing.expect(h.inPanel("Half a thought") == null);

    // Archived while it is on screen: leaving it keeps nothing either.
    try h.tick("src/one.zig");
    h.a.setArchived("a", true);
    h.rest();
    try h.goTo("b");
    try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
}

test "ux review: deleting a chat, here or on another device, drops the review kept for it" {
    for ([_]bool{ true, false }) |here| {
        var h: Harness = undefined;
        try h.init(1440, two_files);
        defer h.deinit();
        try h.openChanges();
        try h.tick("src/one.zig");
        try h.comment("new_tail_one();", "Say why it moved");
        try h.goTo("b");
        try testing.expectEqual(@as(usize, 1), panels.keptReviews(&h.a.panels));
        if (here) @import("app_optimistic.zig").deleteChat(&h.a, "a") else {
            // The chat list arrives without it.
            const left = try std.json.parseFromSlice(std.json.Value, testing.allocator,
                \\[{"id":"b","deviceId":"made-up","cwd":"/synthetic/project","title":"Second notes","archived":false,"createdAt":"2026-10-04T00:00:00Z"}]
            , .{});
            defer left.deinit();
            try h.a.chats.replace(left.value);
            panels.chatsArrived(&h.a);
        }
        h.rest();
        try testing.expect(h.a.findChat("a") == null);
        try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
    }
}

test "ux review: closing the app with a review kept for another chat leaks nothing" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    // Everything a review can hold, kept for one chat and open in another,
    // when the app goes: the test's allocator reports what isn't freed.
    defer h.deinit();
    try h.openChanges();
    for ([_][]const u8{ "a", "b" }) |chat| {
        try h.goTo(chat);
        try h.tick("src/one.zig");
        try h.tick("src/two.zig");
        try h.comment("new_tail_one();", "Say why it moved");
        try h.startComment("const new_one = 2;");
        h.write("Half a thought");
    }
    try testing.expectEqual(@as(usize, 1), panels.keptReviews(&h.a.panels));
}

test "ux review: a chat left with nothing ticked or written keeps nothing" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.goTo("b");
    try h.goTo("a");
    try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
    // Ticked and unticked again is nothing too.
    try h.tick("src/one.zig");
    h.clickRect(h.inHeader("src/one.zig", "✓ Reviewed") orelse return error.TickMissing);
    try testing.expect(h.t.hasText("0/2 reviewed"));
    try h.goTo("b");
    try testing.expectEqual(@as(usize, 0), panels.keptReviews(&h.a.panels));
}

// ---- The right file and line ----

test "ux review: with two wide files, a comment on the first is on that file and line" {
    var h: Harness = undefined;
    try h.init(1440, two_wide_files);
    defer h.deinit();
    try h.openChanges();
    // Both really do scroll sideways, or this shows nothing.
    const chrome = h.a.view.chrome;
    const files_top = (h.inPanel("docs/alpha.md") orelse return error.FileMissing).y;
    var sideways: usize = 0;
    for (h.t.ctx.nodes.items) |n| {
        if (n.style.scroll_x and n.rect.y > files_top and n.rect.x > chrome.x + chrome.width - chrome.host_width - 2) sideways += 1;
    }
    try testing.expectEqual(@as(usize, 2), sideways);

    try h.startComment("alpha two");
    try h.expectBetween("Comment on L2…", "alpha two", "alpha three");
    try testing.expectEqual(@as(usize, 1), h.countInPanel("Comment on L"));
    h.write("Shorter, please");
    try h.save();
    try h.expectBetween("Shorter, please", "alpha two", "alpha three");
    // The second file's rows answer for themselves too.
    try h.comment("beta two", "And this one");
    try h.expectBetween("And this one", "beta two", "beta three");
    try h.addToChat();
    try h.expectMessage("`docs/alpha.md:L2` — Shorter, please", true);
    try h.expectMessage("`docs/beta.md:L32` — And this one", true);
}

test "ux review: a comment on another line saves the one being written" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.startComment("const new_one = 2;");
    h.write("First thought");
    try h.startComment("new_two();");
    // Saved on its own line, as if "Save" had been pressed.
    try h.expectBetween("First thought", "const new_one = 2;", "const more_one = 3;");
    try testing.expect(h.inPanel("L11") != null);
    try testing.expect(h.addButton() != null);
    // The new box is empty and on the line just pressed.
    try h.expectBetween("Comment on L5…", "new_two();", "end_two();");
    try testing.expectEqual(@as(usize, 1), h.countInPanel("First thought"));
    h.write("Second thought");
    try h.save();
    try h.addToChat();
    try h.expectMessage("`src/one.zig:L11` — First thought", true);
    try h.expectMessage("`src/two.zig:L5` — Second thought", true);
}

test "ux review: a comment on another hunk saves the one being written" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.t.clickText("+ Comment");
    h.rest();
    h.write("About the first hunk");
    const later = h.inPanel("@@ -40,2 +41,2 @@") orelse return error.HunkMissing;
    h.t.click(later.x + 10, later.y + later.h / 2);
    h.rest();
    try testing.expect(h.t.hasText("Hunk 2/3"));
    try h.t.clickText("+ Comment");
    h.rest();
    try h.expectBetween("About the first hunk", "@@ -10,3 +10,4 @@", "const keep_one = 1;");
    try h.expectBetween("Comment on this hunk…", "@@ -40,2 +41,2 @@", "old_tail_one();");
    try testing.expect(h.addButton() != null);
}

test "ux review: pressing the same line again keeps what is written there" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.startComment("const new_one = 2;");
    h.write("First thought");
    try h.startComment("const new_one = 2;");
    try testing.expectEqual(@as(usize, 1), h.countInPanel("First thought"));
    try h.expectBetween("First thought", "const new_one = 2;", "const more_one = 3;");
}

test "ux review: an empty comment box just moves to the next line pressed" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.startComment("const new_one = 2;");
    try h.startComment("new_two();");
    try testing.expectEqual(@as(usize, 1), h.countInPanel("Comment on L"));
    try h.expectBetween("Comment on L5…", "new_two();", "end_two();");
    try testing.expect(h.addButton() == null);
    // Spaces alone are nothing written.
    h.write("   ");
    try h.startComment("new_tail_one();");
    try testing.expectEqual(@as(usize, 1), h.countInPanel("Comment on L"));
    try h.expectBetween("Comment on L41…", "new_tail_one();", "end_one();");
    try testing.expect(h.addButton() == null);
}

// ---- Moving through the files ----

/// Three files of two hunks each, every file taller than the panel.
fn tallPatch(gpa: std.mem.Allocator) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (0..3) |file| {
        try out.print(gpa, "diff --git a/src/tall_{d}.zig b/src/tall_{d}.zig\n--- a/src/tall_{d}.zig\n+++ b/src/tall_{d}.zig\n", .{ file, file, file, file });
        for (0..2) |hunk| {
            try out.print(gpa, "@@ -{d},45 +{d},45 @@\n", .{ hunk * 100 + 1, hunk * 100 + 1 });
            for (0..45) |row| try out.print(gpa, " row_{d}_{d}_{d};\n", .{ file, hunk, row });
        }
    }
    return out.toOwnedSlice(gpa);
}

test "ux review: Next unreviewed brings the next file into view, at its first hunk" {
    const patch = try tallPatch(testing.allocator);
    defer testing.allocator.free(patch);
    var h: Harness = undefined;
    try h.init(1440, patch);
    defer h.deinit();
    try h.openChanges();
    panels.stepDiffHunk(&h.a, 1);
    h.rest();
    try testing.expect(h.t.hasText("Hunk 2/6"));
    const steps = [_]struct { row: []const u8, count: []const u8 }{
        .{ .row = "row_1_0_0;", .count = "Hunk 3/6" },
        .{ .row = "row_2_0_0;", .count = "Hunk 5/6" },
        .{ .row = "row_0_0_0;", .count = "Hunk 1/6" },
    };
    for (steps) |step| {
        try h.t.clickText("Next unreviewed");
        h.rest();
        const button = h.t.findText("Next unreviewed") orelse return error.ButtonMissing;
        const row = h.t.findText(step.row) orelse return error.NextFileNotInView;
        try testing.expect(row.y > button.y + button.h);
        try testing.expect(row.y + row.h < h.t.size.h - 60);
        try testing.expect(h.t.hasText(step.count));
    }
}

test "ux review: Next unreviewed is whole in a narrow window" {
    for ([_]panels.Scope{ .workingTree, .turn }) |scope| {
        for ([_]f32{ 1440, 1000, 820, 700 }) |width| {
            var h: Harness = undefined;
            try h.init(width, two_files);
            defer h.deinit();
            h.a.panels.scope = scope;
            try h.openChanges();
            const words = h.inPanel("Next unreviewed") orelse return error.ButtonMissing;
            const edge = h.a.view.chrome.x + h.a.view.chrome.width;
            testing.expect(words.x + words.w <= edge) catch |err| {
                std.debug.print("{s} at {d}: the words end at {d}, the panel at {d}\n", .{ scope.label(), width, words.x + words.w, edge });
                return err;
            };
            // What it has to give up goes from the least needed on.
            if (h.inPanel("−3") != null) try testing.expect(h.inPanel("0/2 reviewed") != null);
            if (width == 1440) try testing.expect(h.inPanel("−3") != null);
        }
    }
}

/// How often `method` has been called.
fn calls(h: *Harness, method: []const u8) usize {
    var n: usize = 0;
    for (h.a.engine.sent.items) |frame| n += @intFromBool(std.mem.indexOf(u8, frame, method) != null);
    return n;
}

test "ux review: Latest turn is asked for again when a file changes and when a turn ends" {
    var h: Harness = undefined;
    try h.init(1440, file_one);
    defer h.deinit();
    // The engine's word on the folder stays open, as it does in the app.
    h.a.engine.hold = true;
    @import("view_turn_work.zig").review(&h.a, "a", true);
    h.rest();
    h.a.engine.hold = false;
    try h.release("checkout");
    try testing.expect(h.inPanel("src/one.zig") != null);
    try testing.expect(h.inPanel("src/two.zig") == null);
    const watch = h.a.panels.w_diffs orelse return error.NotWatched;
    // The next turn changes a second file: it shows by itself, once.
    try h.serve(two_files);
    var buf: [200]u8 = undefined;
    const word = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"item\":[{{\"checkoutId\":\"checkout\",\"cwd\":\"/synthetic/project\",\"checksum\":\"after\"}}]}}", .{watch});
    const asked = calls(&h, "GetCheckoutDiff");
    for (0..2) |_| {
        try h.a.engine.mux.dispatch(word);
        h.rest();
        try testing.expect(h.inPanel("src/two.zig") != null);
        try testing.expectEqual(asked + 1, calls(&h, "GetCheckoutDiff"));
    }
    // One that changes nothing: there is no word on the folder then.
    try h.serve("");
    for ([_][]const u8{ "working", "awaitingInput", "working", "idle", "idle" }) |status| {
        const text = try std.fmt.bufPrint(&buf, "[{{\"chatId\":\"a\",\"status\":\"{s}\"}}]", .{status});
        const list = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
        defer list.deinit();
        try h.a.sessions.replace(list.value);
        panels.turnSeen(&h.a);
        h.rest();
    }
    try testing.expectEqual(asked + 2, calls(&h, "GetCheckoutDiff"));
    try testing.expect(h.t.hasText("No changes this turn"));
}

// ---- The open chat changes checkout (docs/test-plans/checkout-review.md) ----

/// Keep both watches live and the project's patch in flight.
fn pendingReview(h: *Harness) !void {
    h.a.engine.hold = true;
    h.a.w_chats = .{ .retry_at = h.a.now };
    try h.clickReview();
    try testing.expect(h.inPanel("Latest turn") != null);
    try testing.expect(h.inPanel("Preparing diff…") != null);
}

/// A WatchChats item, not a new selection. The other chat is still in the
/// project. Even a scene would answer a misdirected call, so check the wire.
fn moveOpenChat(h: *Harness, comptime folder: []const u8, comptime device: []const u8) !void {
    const watch = h.a.w_chats.id orelse return error.MissingChatWatch;
    const Row = struct { id: []const u8, deviceId: []const u8, cwd: []const u8, title: []const u8 };
    const update = try std.json.Stringify.valueAlloc(testing.allocator, .{ .id = watch, .item = [_]Row{
        .{ .id = "b", .deviceId = "made-up", .cwd = "/synthetic/project", .title = "Second notes" },
        .{ .id = "a", .deviceId = device, .cwd = folder, .title = "First notes" },
    } }, .{});
    defer testing.allocator.free(update);
    const start = h.a.engine.sent.items.len;
    try h.a.engine.mux.dispatch(update);
    h.rest();
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expect(h.inPanel("Latest turn") != null);
    try testing.expect(h.inPanel("src/one.zig") == null);
    try testing.expect(h.inPanel("Preparing diff…") != null);
    var fetched = false;
    for (h.a.engine.sent.items[start..]) |frame| {
        const get = std.mem.indexOf(u8, frame, "\"GetCheckoutDiff\"") != null;
        if (!get and std.mem.indexOf(u8, frame, "\"WatchCheckoutDiffs\"") == null) continue;
        try testing.expect(std.mem.indexOf(u8, frame, "\"targetDeviceId\":\"" ++ device ++ "\"") != null);
        if (!get) continue;
        try testing.expect(std.mem.indexOf(u8, frame, "\"cwd\":\"" ++ folder ++ "\"") != null);
        try testing.expect(std.mem.indexOf(u8, frame, "\"chatId\":\"a\"") != null);
        try testing.expect(std.mem.indexOf(u8, frame, "\"mode\":\"turn\"") != null);
        fetched = true;
    }
    try testing.expect(fetched);
}

test "ux next: Latest turn follows the open chat into its separate copy" {
    for ([_]enum { visible, arrives_first, arrives_last }{ .visible, .arrives_first, .arrives_last }) |project| {
        var h: Harness = undefined;
        try h.init(1440, file_one);
        defer h.deinit();
        try pendingReview(&h);
        if (project == .visible) {
            try h.release("src/one.zig");
            try testing.expect(h.inPanel("src/one.zig") != null);
        }
        try h.serveAt("copy", file_two);
        try moveOpenChat(&h, "/synthetic/project/.graff/worktrees/harness-ab12", "made-up");
        if (project == .arrives_first) {
            try h.release("src/one.zig");
            try testing.expect(h.inPanel("src/one.zig") == null);
            try testing.expect(h.inPanel("Preparing diff…") != null);
        }
        try h.release("src/two.zig");
        try testing.expect(h.inPanel("new_two();") != null);
        if (project == .arrives_last) try h.release("src/one.zig");
        try testing.expect(h.inPanel("src/two.zig") != null);
        try testing.expect(h.inPanel("src/one.zig") == null);
    }
}

test "ux next: Latest turn follows the chat to another computer at the same path" {
    var h: Harness = undefined;
    try h.init(1440, file_one);
    defer h.deinit();
    try pendingReview(&h);
    try h.release("src/one.zig");
    const old = h.a.panels.w_diffs orelse return error.NotWatched;
    // Even the checkout id is the same. Only the computer changed.
    try h.serve(file_two);
    try moveOpenChat(&h, "/synthetic/project", "new-host");
    const current = h.a.panels.w_diffs orelse return error.NotWatched;
    try testing.expect(old != current);
    try h.release("src/two.zig");
    try testing.expect(h.inPanel("new_two();") != null);

    h.a.engine.hold = false;
    try h.serve("");
    const asked = calls(&h, "GetCheckoutDiff");
    for ([_]u64{ old, current }) |watch| {
        var buf: [200]u8 = undefined;
        const item = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"item\":[{{\"checkoutId\":\"checkout\",\"cwd\":\"/synthetic/project\",\"checksum\":\"after\"}}]}}", .{watch});
        try h.a.engine.mux.dispatch(item);
        h.rest();
        if (watch == old) {
            try testing.expectEqual(asked, calls(&h, "GetCheckoutDiff"));
            try testing.expect(h.inPanel("new_two();") != null);
        }
    }
    try testing.expectEqual(asked + 1, calls(&h, "GetCheckoutDiff"));
    try testing.expect(h.inPanel("No changes this turn") != null);
}

// ---- Keys ----

test "ux review: n, ] and r work after pressing Review" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.pressReview();
    h.strike("n");
    try testing.expect(h.t.hasText("Hunk 2/3"));
    h.strike("]");
    try testing.expect(h.t.hasText("Hunk 3/3"));
    h.strike("r");
    try testing.expect(h.t.hasText("1/2 reviewed"));
    try testing.expect(try h.ticked("src/two.zig"));
    try testing.expectEqualStrings("", h.a.composer.text());
}

test "ux review: n, ] and r work after pressing a file's chevron" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    // The chevron, then the file's icon, then its name, 8 points apart.
    const name = h.inPanel("src/two.zig") orelse return error.FileMissing;
    h.t.click(name.x - 36, name.y + name.h / 2);
    h.rest();
    try testing.expect(!h.t.hasText("new_two();"));
    try testing.expect(h.t.hasText("Hunk 3/3"));
    h.strike("n");
    try testing.expect(h.t.hasText("Hunk 1/3"));
    h.strike("]");
    try testing.expect(h.t.hasText("Hunk 3/3"));
    h.strike("r");
    try testing.expect(h.t.hasText("1/2 reviewed"));
    try testing.expect(try h.ticked("src/two.zig"));
    try testing.expectEqualStrings("", h.a.composer.text());
}

test "ux review: n, ] and r work after pressing a tick" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.tick("src/one.zig");
    try testing.expect(h.t.hasText("1/2 reviewed"));
    h.strike("n");
    try testing.expect(h.t.hasText("Hunk 2/3"));
    h.strike("]");
    try testing.expect(h.t.hasText("Hunk 3/3"));
    h.strike("r");
    try testing.expect(h.t.hasText("2/2 reviewed"));
    try testing.expectEqualStrings("", h.a.composer.text());
}

test "ux review: the review keys are only letters while a text field has the keyboard" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    h.a.view.focus_composer = true;
    h.rest();
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    for ([_]u21{ 'n', 'p', 'r', '[', ']' }) |key| try testing.expect(!h.t.shortcut(.{ .key = key }));
    h.strike("n]r[p");
    try testing.expectEqualStrings("n]r[p", h.a.composer.text());
    try testing.expect(h.t.hasText("Hunk 1/3"));
    try testing.expect(h.t.hasText("0/2 reviewed"));
    // The comment box is a text field too.
    try h.startComment("new_tail_one();");
    const at = if (h.t.hasText("Hunk 2/3")) "Hunk 2/3" else return error.CommentSelectsItsHunk;
    h.strike("n]r[p");
    try testing.expect(h.t.hasText(at));
    try testing.expect(h.t.hasText("0/2 reviewed"));
    try h.expectBetween("n]r[p", "new_tail_one();", "end_one();");
}

test "ux review: after Review, other letters go to the message box without a click" {
    for ([_][]const u8{ "look here", "Nice work" }) |words| {
        var h: Harness = undefined;
        try h.init(1440, two_files);
        defer h.deinit();
        try h.pressReview();
        // The first letter is there too, and once the message box has the
        // keyboard an n or an r in the words is only a letter.
        h.strike(words);
        try testing.expectEqualStrings(words, h.a.composer.text());
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
        try testing.expect(h.t.hasText("Hunk 1/3"));
        try testing.expect(h.t.hasText("0/2 reviewed"));
        try testing.expect(h.a.panels.host_open);
    }
}

test "ux review: a letter typed after a press in Changes goes on with a message already started" {
    for ([_][]const u8{ "n", "p", "r", "[", "]" }) |letter| {
        var h: Harness = undefined;
        try h.init(1440, two_files);
        defer h.deinit();
        try h.openChanges();
        h.a.view.focus_composer = true;
        h.rest();
        h.write("Looks good, ");
        // A look at a line in the middle of the message.
        h.clickRect(h.inPanel("const new_one = 2;") orelse return error.LineMissing);
        try testing.expect(h.t.ctx.focus != h.a.view.composer_id);
        h.strike(letter);
        h.strike("un the tests");
        var whole: [64]u8 = undefined;
        try testing.expectEqualStrings(try std.fmt.bufPrint(&whole, "Looks good, {s}un the tests", .{letter}), h.a.composer.text());
        try testing.expect(h.t.hasText("0/2 reviewed"));
        try testing.expect(h.t.hasText("Hunk 1/3"));
    }
}

test "ux review: after a tick, other letters still go to the message box" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.tick("src/one.zig");
    h.strike("look here");
    try testing.expectEqualStrings("look here", h.a.composer.text());
    try testing.expect(h.t.hasText("1/2 reviewed"));
    try testing.expect(h.t.hasText("Hunk 1/3"));
}

test "ux review: Return after pressing a tick is the message box's, not another press" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.tick("src/one.zig");
    try testing.expect(h.t.hasText("1/2 reviewed"));
    _ = h.t.shortcut(.{ .key = ui.Shortcut.enter });
    h.t.key(.enter);
    h.rest();
    try testing.expect(h.t.hasText("1/2 reviewed"));
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
}

test "ux review: Escape in the message box leaves the comment being written" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.startComment("const new_one = 2;");
    h.write("Half a thought");
    h.a.view.focus_composer = true;
    h.rest();
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.rest();
    try h.expectBetween("Half a thought", "const new_one = 2;", "const more_one = 3;");
}

test "ux review: undo in a new comment box never brings back another comment's words" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.startComment("const new_one = 2;");
    h.write("First thought");
    try h.startComment("const more_one = 3;");
    h.t.ctx.undo_op = .undo;
    h.rest();
    try testing.expectEqual(@as(usize, 1), h.countInPanel("First thought"));
    try testing.expectEqualStrings("", h.a.panels.comment_draft.?.text.text());
}

test "ux review: a letter pressed in Settings does nothing to the review behind it" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    const settings = @import("view_settings.zig");
    settings.open(&h.a);
    h.rest();
    h.t.ctx.focus = 0;
    h.t.frame();
    _ = h.t.shortcut(.{ .key = 'r' });
    _ = h.t.shortcut(.{ .key = 'n' });
    settings.close(&h.a);
    h.rest();
    try testing.expect(h.t.hasText("0/2 reviewed"));
    try testing.expect(h.t.hasText("Hunk 1/3"));
}

test "ux review: the rule for who gets a key" {
    const Press = view_diffs.KeyPress;
    const Owner = view_diffs.KeyOwner;
    const S = ui.Shortcut;
    const cases = [_]struct { press: Press, owner: Owner }{
        // The review's own keys, with nothing or a button focused.
        .{ .press = .{ .key = 'n' }, .owner = .review },
        .{ .press = .{ .key = 'p' }, .owner = .review },
        .{ .press = .{ .key = 'r' }, .owner = .review },
        .{ .press = .{ .key = ']' }, .owner = .review },
        .{ .press = .{ .key = '[' }, .owner = .review },
        .{ .press = .{ .key = 'n', .control = true }, .owner = .review },
        // A message has been started: they are its next letters.
        .{ .press = .{ .key = 'n', .message_started = true }, .owner = .message_box },
        .{ .press = .{ .key = 'p', .message_started = true }, .owner = .message_box },
        .{ .press = .{ .key = 'r', .message_started = true }, .owner = .message_box },
        .{ .press = .{ .key = '[', .message_started = true, .control = true }, .owner = .message_box },
        .{ .press = .{ .key = ']', .message_started = true }, .owner = .message_box },
        // With Changes over the whole window it can't be gone on with.
        .{ .press = .{ .key = 'n', .message_started = true, .message_box_shown = false }, .owner = .review },
        // Everything else that types is a message.
        .{ .press = .{ .key = 'l' }, .owner = .message_box },
        .{ .press = .{ .key = 'l', .control = true }, .owner = .message_box },
        .{ .press = .{ .key = 'n', .shift = true }, .owner = .message_box },
        .{ .press = .{ .key = 'r', .shift = true }, .owner = .message_box },
        .{ .press = .{ .key = '7' }, .owner = .message_box },
        .{ .press = .{ .key = 'é' }, .owner = .message_box },
        .{ .press = .{ .key = ' ' }, .owner = .message_box },
        // Space and Return press the button that has the keyboard.
        .{ .press = .{ .key = ' ', .control = true }, .owner = .as_before },
        .{ .press = .{ .key = S.enter, .control = true }, .owner = .as_before },
        // Keys that type nothing.
        .{ .press = .{ .key = S.enter }, .owner = .as_before },
        .{ .press = .{ .key = S.escape }, .owner = .as_before },
        .{ .press = .{ .key = S.tab }, .owner = .as_before },
        .{ .press = .{ .key = S.backspace }, .owner = .as_before },
        .{ .press = .{ .key = S.up }, .owner = .as_before },
        .{ .press = .{ .key = S.f(5) }, .owner = .as_before },
        // With Command, Control or Option held it is some other shortcut.
        .{ .press = .{ .key = 'n', .command = true }, .owner = .as_before },
        .{ .press = .{ .key = 'r', .command = true }, .owner = .as_before },
        .{ .press = .{ .key = 'l', .command = true }, .owner = .as_before },
        // A text field keeps every key it is given.
        .{ .press = .{ .key = 'n', .text_field = true }, .owner = .as_before },
        .{ .press = .{ .key = 'l', .text_field = true }, .owner = .as_before },
        // Changes isn't on screen, or something covers it.
        .{ .press = .{ .key = 'r', .changes_shown = false }, .owner = .as_before },
        .{ .press = .{ .key = 'l', .changes_shown = false }, .owner = .as_before },
        // Changes fills the window: there is no message box to type in.
        .{ .press = .{ .key = 'n', .message_box_shown = false }, .owner = .review },
        .{ .press = .{ .key = 'l', .message_box_shown = false }, .owner = .as_before },
    };
    for (cases) |case| {
        testing.expectEqual(case.owner, view_diffs.keyOwner(case.press)) catch |err| {
            std.debug.print("key {x}: {any}\n", .{ case.press.key, case.press });
            return err;
        };
    }
}

test "ux review: a narrow file header cuts the folders and keeps the file's own name" {
    var h: Harness = undefined;
    try h.init(960, long_path);
    defer h.deinit();
    try h.openChanges();
    const name = h.inPanel("/tests_upload_resume.zig") orelse return error.NameCut;
    try testing.expect(h.inPanel("packages/uploader/src/tests_upload_resume.zig") == null);
    // It has all the room there is: no more than a letter is left over.
    const revert = h.inHeader("tests_upload_resume.zig", "Revert") orelse return error.RevertMissing;
    const gap = revert.x - name.x - name.w;
    try testing.expect(gap >= 8 and gap < 24);
    h.t.moveTo(name.x + 20, name.y + name.h / 2);
    h.t.advance(1.5);
    try testing.expectEqualStrings("packages/uploader/src/tests_upload_resume.zig", h.t.tooltipText() orelse return error.PathMissing);
}

test "ux review: a file's counts give way to its own name" {
    // The two never share a header the name doesn't fit in, however wide the
    // system's letters are, and a wide one has both.
    for ([_]struct { diff: []const u8, own: []const u8, end: []const u8, count: []const u8 }{
        .{ .diff = long_path, .own = "/tests_upload_resume.zig", .end = "_resume.zig", .count = "+1" },
        .{ .diff = long_name, .own = "tests_upload_resume_after_restart.zig", .end = "_restart.zig", .count = "+1" },
        .{ .diff = long_picture, .own = "/upload_resume_steps.dat", .end = "_steps.dat", .count = "+0" },
    }) |file| {
        var h: Harness = undefined;
        try h.init(1600, file.diff);
        defer h.deinit();
        try h.openChanges();
        var alone: usize = 0;
        var width: f32 = 1600;
        var step: f32 = 20;
        while (width >= 860) : (width -= step) {
            h.t.resize(width, 900);
            h.rest();
            const whole = h.inHeader(file.own, "Mark reviewed") != null;
            const counts = h.inHeader(file.end, file.count) != null;
            if (!counts and step == 20 and alone == 0) {
                // They went somewhere on the way here: a point at a time.
                width += 20;
                step = 1;
                continue;
            }
            if (counts and !whole) {
                std.debug.print("{s} at {d}: counts beside a cut name\n", .{ file.own, width });
                return error.NameCut;
            }
            if (width == 1600) try testing.expect(counts and whole);
            if (whole and !counts) alone += 1;
            if (!counts) step = 20;
            // What it shows doesn't change by itself.
            for (0..3) |_| {
                h.t.frame();
                try testing.expectEqual(counts, h.inHeader(file.end, file.count) != null);
            }
            if (h.inPanel("BIN")) |r| {
                const cell = h.inHeader(file.end, "Mark reviewed").?;
                try testing.expect(r.x + r.w < cell.x);
            } else try testing.expect(file.diff.ptr != long_picture.ptr);
        }
        try testing.expect(alone > 0);
    }
}

// ---- Words ----

test "ux review: a file says Mark reviewed until it is" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    for ([_][]const u8{ "src/one.zig", "src/two.zig" }) |path| {
        try testing.expect(h.inHeader(path, "Mark reviewed") != null);
        try testing.expect(h.inHeader(path, "Reviewed") == null);
        try testing.expect(h.inHeader(path, "✓ Reviewed") == null);
    }
    h.clickRect(h.inHeader("src/one.zig", "Mark reviewed").?);
    try testing.expect(h.inHeader("src/one.zig", "✓ Reviewed") != null);
    try testing.expect(h.inHeader("src/one.zig", "Mark reviewed") == null);
    try testing.expect(h.inHeader("src/two.zig", "Mark reviewed") != null);
    h.clickRect(h.inHeader("src/one.zig", "✓ Reviewed").?);
    try testing.expect(h.inHeader("src/one.zig", "Mark reviewed") != null);
}

test "ux review: the button says the comments go to the chat, and nothing is sent" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try h.comment("const new_one = 2;", "First thought");
    try testing.expect(h.t.hasText("Add 1 comment to chat"));
    try h.comment("new_two();", "Second thought");
    try testing.expect(h.t.hasText("Add 2 comments to chat"));
    try testing.expect(h.inPanel("Send") == null);
    try h.t.clickText("Add 2 comments to chat");
    h.rest();
    try h.expectMessage("First thought", true);
    try h.expectMessage("Second thought", true);
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    try testing.expectEqual(@as(usize, 0), h.requestsWith("First thought"));
}

test "ux review: adding comments from a zoomed panel brings the message box back" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    strip.queue(&h.a, .{ .zoom = .host });
    h.rest();
    try testing.expect(h.a.view.strip.expanded != null);
    try h.comment("const new_one = 2;", "First thought");
    h.t.advance(0.2);
    try testing.expect(h.a.view.composer_frame + 2 < h.t.ctx.frame);
    try h.addToChat();
    try testing.expect(h.a.view.strip.expanded == null);
    try testing.expect(h.a.panels.host_open);
    try testing.expect(h.a.view.composer_frame + 2 >= h.t.ctx.frame);
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    try h.expectMessage("`src/one.zig:L11` — First thought", true);
}

test "ux review: the footer only discards, and calls it that all the way" {
    var h: Harness = undefined;
    try h.init(1440, two_files);
    defer h.deinit();
    try h.openChanges();
    try testing.expect(!h.t.hasText("Keep changes"));
    try testing.expect(h.inPanel("Undo") == null);
    for (h.t.ctx.a11y_items.items) |item| try testing.expect(std.mem.indexOf(u8, item.label, "Undo all") == null);
    try h.t.clickText("Discard all changes");
    h.rest();
    try testing.expect(h.t.hasText("Discard working tree changes?"));
    try testing.expectEqual(@as(usize, 0), h.requestsWith("\"method\":\"DiscardWorkingTree\""));
    try h.t.clickText("Discard changes");
    h.rest();
    try testing.expectEqual(@as(usize, 1), h.requestsWith("\"method\":\"DiscardWorkingTree\""));
    try testing.expect(h.a.panels.host_open);
}

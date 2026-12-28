//! Synthetic references are already committed on the test host. No real files are opened.
const std = @import("std");
const testing = std.testing;
const surface = @import("tests_question_surface.zig");
const attachments = @import("app_attachments.zig");
const question = @import("app_question.zig");

const ink = "/synthetic/uploads/ink.txt";
const grid = "/synthetic/uploads/grid.txt";
const draft = "/synthetic/uploads/draft.txt";

fn first(h: *surface.Harness) !void {
    h.a.composer.set("Use navy");
    try attachments.attachExisting(&h.a, ink);
    h.draw();
}

fn next(h: *surface.Harness) !void {
    try h.t.clickText("Next");
    h.draw();
    try testing.expectEqual(@as(usize, 1), h.a.wizard.?.page);
}

fn both(h: *surface.Harness) !void {
    try first(h);
    try next(h);
    h.a.composer.set("Two columns");
    try attachments.attachExisting(&h.a, grid);
    h.draw();
}

fn only(h: *surface.Harness, path: []const u8) !void {
    try testing.expectEqual(@as(usize, 1), attachments.count(&h.a));
    const ref = (try attachments.prompt(&h.a, "")) orelse return error.NoAnswerFile;
    defer h.a.gpa.free(ref);
    try testing.expect(std.mem.indexOf(u8, ref, path) != null);
}

test "answer files follow Back and Next in the question panel" {
    var h: surface.Harness = undefined;
    try h.init(960, 720, 0);
    defer h.deinit();
    try first(&h);
    try h.snap("answer-files-first");
    try next(&h);
    try h.snap("answer-files-second-empty");
    try testing.expectEqual(@as(usize, 0), attachments.count(&h.a));
    try testing.expect(!h.t.containsText("ink.txt"));
    h.a.composer.set("Two columns");
    try attachments.attachExisting(&h.a, grid);
    h.draw();
    try h.t.clickText("Back");
    h.draw();
    try h.snap("answer-files-returned");
    try only(&h, ink);
    try testing.expect(h.t.containsText("ink.txt") and !h.t.containsText("grid.txt"));
    try next(&h);
    try only(&h, grid);
    try testing.expect(h.t.containsText("grid.txt") and !h.t.containsText("ink.txt"));
}

fn checkAnswer(answer: std.json.Value, id: []const u8, text: []const u8, required: []const u8, forbidden: []const u8) !void {
    try testing.expectEqualStrings(id, answer.object.get("questionId").?.string);
    const labels = answer.object.get("labels").?.array.items;
    try testing.expect(labels.len > 0);
    try testing.expectEqualStrings(text, labels[0].string);
    var hits: usize = 0;
    for (labels) |label| {
        hits += std.mem.count(u8, label.string, required);
        try testing.expect(std.mem.indexOf(u8, label.string, forbidden) == null);
        try testing.expect(std.mem.indexOf(u8, label.string, draft) == null);
    }
    try testing.expectEqual(@as(usize, 1), hits);
}

test "answer files travel once with their own question ID" {
    var h: surface.Harness = undefined;
    try h.init(960, 720, 0);
    defer h.deinit();
    try both(&h);
    try h.t.clickText("Submit");
    h.draw();
    var sent = try surface.command(&h, "respondInput");
    defer sent.deinit();
    const cmd = sent.value.object.get("params").?.object.get("command").?.object;
    const answers = cmd.get("answers").?.array.items;
    try testing.expectEqual(@as(usize, 2), answers.len);
    try checkAnswer(answers[0], "choice", "Use navy", ink, grid);
    try checkAnswer(answers[1], "text", "Two columns", grid, ink);
    try testing.expectEqual(@as(usize, 0), attachments.count(&h.a));
    try testing.expectEqualStrings("Unsent synthetic prompt", h.a.composer.text());
}

test "answer files return to their original pages after host rejection" {
    var h: surface.Harness = undefined;
    try h.init(960, 720, 0);
    defer h.deinit();
    try both(&h);
    h.a.engine.scene.?.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"QueueCommand":{"$err":"Synthetic rejection"}}
    , .{});
    question.advance(&h.a);
    _ = h.a.engine.pump();
    question.syncWizard(&h.a);
    try testing.expect(h.a.wizard != null);
    try testing.expectEqualStrings("Two columns", h.a.composer.text());
    try only(&h, grid);
    question.back(&h.a);
    try testing.expectEqualStrings("Use navy", h.a.composer.text());
    try only(&h, ink);
}

test "answer files an unfinished earlier upload blocks submission and reopens its question" {
    var h: surface.Harness = undefined;
    try h.init(960, 720, 0);
    defer h.deinit();
    try both(&h);
    const item = h.a.attachments.items.items[0];
    item.status = .uploading;
    question.advance(&h.a);
    try testing.expect(h.a.wizard != null);
    try testing.expectEqual(@as(usize, 0), h.a.wizard.?.page);
    try testing.expectEqualStrings("Use navy", h.a.composer.text());
    for (h.a.engine.sent.items) |frame| try testing.expect(std.mem.indexOf(u8, frame, "\"respondInput\"") == null);
    item.status = .ready;
    try only(&h, ink);
    h.draw();
    try next(&h);
    try only(&h, grid);
    try testing.expectEqualStrings("Two columns", h.a.composer.text());
}

test "answer files stay separate from the original unsent draft" {
    var h: surface.Harness = undefined;
    try h.init(960, 720, 0);
    defer h.deinit();
    question.suspendQuestion(&h.a);
    try attachments.attachExisting(&h.a, draft);
    question.syncWizard(&h.a);
    try both(&h);
    question.advance(&h.a);
    var sent = try surface.command(&h, "respondInput");
    defer sent.deinit();
    const answers = sent.value.object.get("params").?.object.get("command").?.object.get("answers").?.array.items;
    for (answers) |answer| for (answer.object.get("labels").?.array.items) |label| {
        try testing.expect(std.mem.indexOf(u8, label.string, draft) == null);
    };
    try only(&h, draft);
}

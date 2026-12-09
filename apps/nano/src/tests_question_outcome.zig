//! What happens to a submitted answer is the host's outcome, not a timer
//! (#241). Made-up chats, questions, command ids and host replies only; the
//! clock is the `now` each test passes, so nothing waits on real time.
const std = @import("std");
const testing = std.testing;
const App = @import("app.zig").App;
const question = @import("app_question.zig");

/// The host's acknowledgement, then one `WatchQueue` frame per selection of
/// chat "a" (each `select` starts a fresh watch). A frame can arrive before
/// the acknowledgement it reports on; the scene delivers it first.
fn scene(a: *App, frames: []const []const u8) !void {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator,
        \\{"FocusChat":{},"QueueCommand":{"commandId":"synthetic-command"},"WatchQueue":{"$seq":[
    );
    for (frames, 0..) |item, i| {
        if (i > 0) try text.append(testing.allocator, ',');
        try text.appendSlice(testing.allocator, "{\"$items\":[");
        try text.appendSlice(testing.allocator, item);
        try text.appendSlice(testing.allocator, "]}");
    }
    try text.appendSlice(testing.allocator, "]}}");
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, text.items, .{});
}

/// A queue frame whose ledger lists `command` with `status`.
fn frame(comptime kind: []const u8, comptime status: []const u8, comptime resolution: ?[]const u8) []const u8 {
    const reason = if (resolution) |r| ",\"resolution\":\"" ++ r ++ "\"" else "";
    return "{\"items\":[],\"pendingPrompts\":[],\"commands\":[" ++
        "{\"id\":\"synthetic-older\",\"kind\":\"respondInput\",\"requestId\":\"older\",\"status\":\"rejected\",\"resolution\":\"Unrelated synthetic reason\"}," ++
        "{\"id\":\"synthetic-command\",\"kind\":\"" ++ kind ++ "\",\"requestId\":\"question\",\"status\":\"" ++ status ++ "\"" ++ reason ++ "}]}";
}

const no_commands = "{\"items\":[],\"pendingPrompts\":[]}";

fn transcript(a: *App, text: []const u8) !void {
    const p = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer p.deinit();
    try a.transcript.apply(p.value);
}

const open_question =
    \\{"reset":[{"id":"assistant","role":"assistant","parts":[{"kind":"input","requestId":"question","resolved":false,"questions":[{"id":"q","question":"Synthetic question","options":[]}]}]}]}
;
const resolved_question =
    \\{"reset":[{"id":"assistant","role":"assistant","parts":[{"kind":"input","requestId":"question","resolved":true,"questions":[{"id":"q","question":"Synthetic question","options":[]}]}]}]}
;

fn ask(a: *App, chat: []const u8) !void {
    a.select(chat, null);
    try transcript(a, open_question);
    question.syncWizard(a);
    a.composer.set("Synthetic answer");
}

/// Submit the answer (or Cancel question) at time 0 and deliver what the
/// scene queued: the first queue frame, then the acknowledgement.
fn submit(a: *App, dismiss: bool) void {
    a.now = 0;
    if (dismiss) question.dismiss(a) else question.advance(a);
    _ = a.engine.pump();
}

fn at(a: *App, now: f64) void {
    a.now = now;
    _ = question.tick(a, now);
    question.syncWizard(a);
}

fn notice(a: *const App) []const u8 {
    return a.noticeText() orelse "";
}

fn contains(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

/// Nothing may suggest the answer failed or invite a second submission.
fn expectStillWaiting(a: *const App) !void {
    try testing.expect(a.wizard == null);
    try testing.expect(a.question_drafts.find("a", "question").?.phase != .draft);
    try testing.expect(!contains(notice(a), "retry"));
    try testing.expect(!contains(notice(a), "send again"));
    try testing.expect(!contains(notice(a), "not resolved"));
}

test "question outcome an accepted answer the host still holds never reopens on a timer" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a, &.{frame("respondInput", "pending", null)});
    try ask(&a, "a");
    submit(&a, false);
    for ([_]f64{ 2.5, 6, 29, 61, 600 }) |t| {
        at(&a, t);
        try expectStillWaiting(&a);
    }
}

test "question outcome an applied answer stays closed until the transcript resolves it" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a, &.{frame("respondInput", "applied", null)});
    try ask(&a, "a");
    submit(&a, false);
    for ([_]f64{ 2.5, 6, 31, 120 }) |t| {
        at(&a, t);
        try expectStillWaiting(&a);
    }
    // Applied is not "done" until the transcript says so, and says nothing
    // about failure while it catches up.
    try testing.expect(contains(notice(&a), "applied"));
    try transcript(&a, resolved_question);
    at(&a, 121);
    try testing.expect(a.wizard == null);
    try testing.expect(a.question_drafts.find("a", "question") == null);
}

test "question outcome a rejected answer returns to draft with the host's reason" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a, &.{frame("respondInput", "rejected", "synthetic checkout could not be created")});
    try ask(&a, "a");
    submit(&a, false);
    at(&a, 0.5);
    try testing.expect(a.wizard != null);
    try testing.expectEqualStrings("Synthetic answer", a.composer.text());
    try testing.expect(contains(notice(&a), "synthetic checkout could not be created"));
    try testing.expect(!contains(notice(&a), "Unrelated synthetic reason"));
    try testing.expect(!a.notice_calm);
}

test "question outcome an expired answer returns to draft and says it expired" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a, &.{frame("respondInput", "expired", null)});
    try ask(&a, "a");
    submit(&a, false);
    at(&a, 0.5);
    try testing.expect(a.wizard != null);
    try testing.expectEqualStrings("Synthetic answer", a.composer.text());
    try testing.expect(contains(notice(&a), "expired"));
}

test "question outcome a superseded answer returns to draft and says another answer came first" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a, &.{frame("respondInput", "superseded", null)});
    try ask(&a, "a");
    submit(&a, false);
    at(&a, 0.5);
    try testing.expect(a.wizard != null);
    try testing.expectEqualStrings("Synthetic answer", a.composer.text());
    try testing.expect(contains(notice(&a), "Another answer"));
}

test "question outcome a slow host shows a waiting notice without reopening Submit" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a, &.{frame("respondInput", "pending", null)});
    try ask(&a, "a");
    submit(&a, false);
    at(&a, 9);
    try expectStillWaiting(&a);
    at(&a, 11);
    try expectStillWaiting(&a);
    try testing.expect(contains(notice(&a), "hasn't taken it yet"));
    // Waiting is not a failure: never drawn as an error.
    try testing.expect(a.notice_calm);
}

test "question outcome a lost acknowledgement says the answer may not have arrived" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a, &.{frame("respondInput", "pending", null)});
    try ask(&a, "a");
    a.now = 0;
    question.advance(&a); // the reply is never delivered
    at(&a, 29);
    try testing.expect(a.wizard == null);
    at(&a, 31);
    try testing.expect(a.wizard != null);
    try testing.expectEqualStrings("Synthetic answer", a.composer.text());
    try testing.expect(contains(notice(&a), "may not have arrived"));
}

test "question outcome a resolution in the same frame as the reply deadline wins" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a, &.{frame("respondInput", "pending", null)});
    try ask(&a, "a");
    a.now = 0;
    question.advance(&a); // no reply yet
    // One UI turn: the transcript resolves and the 30 s deadline passes.
    try transcript(&a, resolved_question);
    a.now = 31;
    _ = question.tick(&a, 31);
    try testing.expect(a.question_drafts.find("a", "question") == null);
    try testing.expect(!contains(notice(&a), "retry"));
    try testing.expect(!contains(notice(&a), "not resolved"));
    try testing.expect(!contains(notice(&a), "may not have arrived"));
    question.syncWizard(&a);
    try testing.expect(a.wizard == null);
}

test "question outcome a late outcome belongs to its own chat and composer" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    // Chat a's first watch: still pending. Chat b's watch lists nothing.
    // Chat a's next watch: the host rejected it while a was in the background.
    try scene(&a, &.{
        frame("respondInput", "pending", null),
        no_commands,
        frame("respondInput", "rejected", "synthetic late rejection"),
    });
    try ask(&a, "a");
    submit(&a, false);
    try ask(&a, "b");
    a.composer.set("Answer for another chat");
    _ = a.engine.pump();
    at(&a, 40);
    try testing.expectEqualStrings("Answer for another chat", a.composer.text());
    try testing.expect(!contains(notice(&a), "synthetic late rejection"));
    try testing.expect(a.question_drafts.find("a", "question").?.phase != .draft);
    a.select("a", null);
    try transcript(&a, open_question);
    _ = a.engine.pump();
    at(&a, 41);
    try testing.expect(a.wizard != null);
    try testing.expectEqualStrings("Synthetic answer", a.composer.text());
    try testing.expect(contains(notice(&a), "synthetic late rejection"));
}

test "question outcome Cancel question follows the host's outcome too" {
    {
        var a: App = .init(testing.allocator, testing.io, 1);
        defer a.deinit();
        try scene(&a, &.{frame("dismissInput", "pending", null)});
        try ask(&a, "a");
        submit(&a, true);
        for ([_]f64{ 5.5, 31, 300 }) |t| {
            at(&a, t);
            try expectStillWaiting(&a);
        }
    }
    {
        var a: App = .init(testing.allocator, testing.io, 1);
        defer a.deinit();
        try scene(&a, &.{frame("dismissInput", "rejected", "synthetic dismissal refused")});
        try ask(&a, "a");
        submit(&a, true);
        at(&a, 0.5);
        try testing.expect(a.wizard != null);
        try testing.expect(contains(notice(&a), "synthetic dismissal refused"));
    }
}

test "question outcome an engine that reports no outcomes recovers the answer after the reply window" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a, &.{no_commands});
    try ask(&a, "a");
    submit(&a, false);
    at(&a, 6);
    try expectStillWaiting(&a);
    at(&a, 31);
    try testing.expect(a.wizard != null);
    try testing.expectEqualStrings("Synthetic answer", a.composer.text());
    try testing.expect(contains(notice(&a), "doesn't report"));
}

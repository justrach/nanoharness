//! The turn's "files changed" line under a finished reply
//! (docs/test-plans/turn-changes-line.md). Synthetic chats and edits only;
//! no engine, account or saved chats.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const panels = @import("app_panels.zig");
const testing = std.testing;
const Node = std.meta.Elem(@FieldType(@FieldType(ui.Context, "nodes"), "items"));

/// One turn whose edits sit in two tool groups, split by narration.
const edited =
    \\{"reset":[
    \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic notes"}]},
    \\ {"id":"a","role":"assistant","status":"complete","durationMs":4000,"parts":[
    \\  {"id":"r","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"notes/synthetic.md"},"output":"# Notes"},
    \\  {"id":"e1","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"notes/synthetic.md"},"diffStats":[{"path":"notes/synthetic.md","additions":12,"deletions":3}]},
    \\  {"id":"n","kind":"text","text":"Now the synthetic tokenizer."},
    \\  {"id":"e2","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"src/tokenizer.zig"},"diffStats":[{"path":"src/tokenizer.zig","additions":4,"deletions":1}]},
    \\  {"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build test"},"output":"3 passed"},
    \\  {"id":"t","kind":"text","text":"The synthetic notes are tidy now."}]}]}
;
const edited_label = "2 files changed +16 −4 · Review";

/// The same turn with nothing changed: it read and ran, but edited nothing.
const read_only =
    \\{"reset":[
    \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic notes"}]},
    \\ {"id":"a","role":"assistant","status":"complete","durationMs":4000,"parts":[
    \\  {"id":"r","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"notes/synthetic.md"},"output":"# Notes"},
    \\  {"id":"e1","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"notes/other.md"},"output":"# Other"},
    \\  {"id":"n","kind":"text","text":"Now the synthetic tokenizer."},
    \\  {"id":"e2","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"src/tokenizer.zig"},"output":"fn next() void {}"},
    \\  {"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build test"},"output":"3 passed"},
    \\  {"id":"t","kind":"text","text":"The synthetic notes are tidy now."}]}]}
;

/// The edits are done but the reply still streams.
const running =
    \\{"reset":[
    \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic notes"}]},
    \\ {"id":"a","role":"assistant","status":"streaming","parts":[
    \\  {"id":"e1","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"notes/synthetic.md"},"diffStats":[{"path":"notes/synthetic.md","additions":12,"deletions":3}]},
    \\  {"id":"t","kind":"text","text":"Still tidying the synthetic notes."}]}]}
;

/// Two turns that each changed a file; the older one's line is unscoped.
const two_turns =
    \\{"reset":[
    \\ {"id":"u1","role":"user","parts":[{"id":"p","kind":"text","text":"Start the synthetic notes"}]},
    \\ {"id":"a1","role":"assistant","status":"complete","parts":[
    \\  {"id":"w","kind":"tool","resolved":true,"call":{"kind":"writeFile","path":"notes/first.md"},"diffStats":[{"path":"notes/first.md","additions":5,"deletions":0}]},
    \\  {"id":"t","kind":"text","text":"Started the synthetic notes."}]},
    \\ {"id":"u2","role":"user","parts":[{"id":"p","kind":"text","text":"Add a second synthetic page"}]},
    \\ {"id":"a2","role":"assistant","status":"complete","parts":[
    \\  {"id":"w","kind":"tool","resolved":true,"call":{"kind":"writeFile","path":"notes/second.md"},"diffStats":[{"path":"notes/second.md","additions":7,"deletions":0}]},
    \\  {"id":"t","kind":"text","text":"Added the second synthetic page."}]}]}
;

/// One turn answered in two assistant entries, each with an edit.
const split_reply =
    \\{"reset":[
    \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic notes"}]},
    \\ {"id":"a1","role":"assistant","status":"complete","parts":[
    \\  {"id":"e1","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"notes/synthetic.md"},"diffStats":[{"path":"notes/synthetic.md","additions":2,"deletions":1}]},
    \\  {"id":"t","kind":"text","text":"First synthetic half."}]},
    \\ {"id":"a2","role":"assistant","status":"complete","parts":[
    \\  {"id":"e2","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"src/tokenizer.zig"},"diffStats":[{"path":"src/tokenizer.zig","additions":1,"deletions":0}]},
    \\  {"id":"e3","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"notes/synthetic.md"},"diffStats":[{"path":"notes/synthetic.md","additions":1,"deletions":1}]},
    \\  {"id":"t","kind":"text","text":"Second synthetic half."}]}]}
;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, compact: bool, doc: []const u8) !void {
        theme.registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = true;
        h.a.offscreen = true;
        h.a.settings.set(.transcript_compact_mode, compact);
        var chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic","deviceId":"synthetic-device","title":"Synthetic notes","cwd":"/synthetic","archived":false,"config":{"harness":"graff","model":"synthetic-model"}}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.a.openChat("synthetic", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 900, .dark = true });
        try h.apply(doc);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn apply(h: *Harness, doc: []const u8) !void {
        try load(&h.a.transcript, doc);
        h.t.settle(1);
    }

    fn load(t: *@import("transcript.zig").Transcript, doc: []const u8) !void {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, doc, .{});
        defer parsed.deinit();
        try t.apply(parsed.value);
    }

    fn snap(h: *Harness, name: []const u8) void {
        const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
        var buf: [1024]u8 = undefined;
        const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
        h.t.screenshot(path) catch {};
    }

    /// The lines drawn: controls named "… · Review".
    fn lines(h: *Harness) usize {
        var n: usize = 0;
        for (h.t.ctx.a11y_items.items) |item| {
            if (std.mem.endsWith(u8, item.label, "· Review")) n += 1;
        }
        return n;
    }

    /// The line's control node, by its accessible name.
    fn line(h: *Harness, label: []const u8) !u32 {
        for (h.t.ctx.a11y_items.items) |item| {
            if (std.mem.eql(u8, item.label, label)) return item.node_index;
        }
        return error.LineMissing;
    }

    fn text(h: *Harness, s: []const u8) !Node {
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, s)) return n,
            else => {},
        };
        return error.TextMissing;
    }

    fn textCount(h: *Harness, s: []const u8) usize {
        var n: usize = 0;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, s)) {
                n += 1;
            },
            else => {},
        };
        return n;
    }

    fn noLine(h: *Harness) !void {
        try testing.expectEqual(@as(usize, 0), h.lines());
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| {
                try testing.expect(std.mem.indexOf(u8, tx.str, "file changed") == null);
                try testing.expect(std.mem.indexOf(u8, tx.str, "files changed") == null);
            },
            else => {},
        };
    }
};

fn expectLineStyle(h: *Harness) !void {
    const k = theme.colors(true);
    const title = try h.text("2 files changed");
    try testing.expectEqual(kit.type_caption, title.content.text.style.size);
    try testing.expect(title.content.text.style.tabular);
    const plus = try h.text("+16");
    try testing.expect(plus.content.text.style.tabular);
    try testing.expectEqual(kit.type_caption, plus.content.text.style.size);
    try testing.expectEqualDeep(k.diff_add, plus.content.text.style.color);
    const minus = try h.text("−4");
    try testing.expect(minus.content.text.style.tabular);
    try testing.expectEqualDeep(k.diff_del, minus.content.text.style.color);
    const review = try h.text("Review");
    try testing.expectEqual(kit.type_caption, review.content.text.style.size);
    // Under the reply's text, starting at its edge.
    const answer = h.t.findText("The synthetic notes are tidy now.") orelse return error.AnswerMissing;
    try testing.expect(title.rect.y >= answer.y + answer.h);
    try testing.expect(title.rect.y < answer.y + answer.h + 40);
    try testing.expectApproxEqAbs(answer.x, title.rect.x, 0.5);
    // No card: neither the control nor anything around it is bordered or filled.
    const control = h.t.ctx.node(try h.line(edited_label));
    try testing.expect(control.style.border == null);
    try testing.expect(control.style.background == null);
}

test "turn changes line shows under a finished turn in compact mode" {
    var h: Harness = undefined;
    try h.init(true, edited);
    defer h.deinit();
    h.snap("turn-changes-compact");
    // The work is folded behind its Worked-for line, yet the fact shows.
    try testing.expect(!h.t.containsText("zig build test"));
    try testing.expectEqual(@as(usize, 1), h.lines());
    _ = try h.line(edited_label);
    try expectLineStyle(&h);
}

test "turn changes line shows in expanded mode without a second footer summary" {
    var h: Harness = undefined;
    try h.init(false, edited);
    defer h.deinit();
    try testing.expectEqual(@as(usize, 1), h.lines());
    _ = try h.line(edited_label);
    try expectLineStyle(&h);
    // Open both groups: their footers must not repeat the turn's summary
    // (the footer's names are 11 px mono; the rows' badges are 12 px).
    try h.t.clickText("Edited 1 file · read 1 file");
    h.t.settle(1);
    try h.t.clickText("Ran 1 command · edited 1 file");
    h.t.settle(1);
    h.snap("turn-changes-expanded-open");
    try testing.expect(h.t.hasText("Tool access"));
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "synthetic.md") or std.mem.eql(u8, tx.str, "tokenizer.zig")) {
            try testing.expect(!(tx.style.mono and tx.style.size == 11));
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), h.lines());
    try testing.expectEqual(@as(usize, 1), h.textCount("+16"));
}

test "turn changes line is absent for a turn with no edits" {
    inline for (.{ true, false }) |compact| {
        var h: Harness = undefined;
        try h.init(compact, read_only);
        defer h.deinit();
        try testing.expect(h.t.containsText("The synthetic notes are tidy now."));
        try h.noLine();
    }
}

test "turn changes line waits while the turn runs" {
    var h: Harness = undefined;
    try h.init(true, running);
    defer h.deinit();
    try testing.expect(h.t.containsText("Still tidying the synthetic notes."));
    try h.noLine();
    // The reply is complete but the chat still works: no line yet.
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"synthetic","status":"working","updatedAt":"2099-01-01T00:00:00Z"}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    h.a.sessions.items[0].updated_ms = h.a.nowMs();
    try h.apply(edited);
    try h.noLine();
    // Done: the line arrives.
    h.a.sessions.items[0].status = .idle;
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), h.lines());
}

test "turn changes line shows once for a turn with several tool groups" {
    inline for (.{ true, false }) |compact| {
        var h: Harness = undefined;
        try h.init(compact, edited);
        defer h.deinit();
        try testing.expectEqual(@as(usize, 1), h.lines());
        try testing.expectEqual(@as(usize, 1), h.textCount("2 files changed"));
    }
    inline for (.{ true, false }) |compact| {
        var h: Harness = undefined;
        try h.init(compact, split_reply);
        defer h.deinit();
        try testing.expectEqual(@as(usize, 1), h.lines());
        _ = try h.line("2 files changed +4 −2 · Review");
        // Under the turn's last reply, not the first.
        const title = h.t.findText("2 files changed") orelse return error.LineMissing;
        const second = h.t.findText("Second synthetic half.") orelse return error.AnswerMissing;
        try testing.expect(title.y > second.y);
    }
}

test "turn changes line opens Changes on Enter" {
    var h: Harness = undefined;
    try h.init(true, edited);
    defer h.deinit();
    try testing.expect(!h.a.panels.host_open);
    const index = try h.line(edited_label);
    const id = h.t.ctx.node(index).id;
    try testing.expect(std.mem.indexOfScalar(u64, h.t.ctx.last_focusable_ids.items, id) != null);
    h.t.ctx.focus = id;
    h.t.ctx.keyboard_modality = true;
    h.t.frame();
    const ring = h.t.ctx.node(try h.line(edited_label));
    try testing.expect(ring.style.border != null);
    try testing.expect(ring.style.border_width > 0);
    h.snap("turn-changes-focused");
    h.t.key(.enter);
    h.t.settle(1);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(panels.TabKind.diffs, h.a.panels.activeTab().?.kind);
    try testing.expectEqual(panels.Scope.turn, h.a.panels.scope);
    // Again: it reuses the open Changes tab rather than adding another.
    h.t.ctx.focus = h.t.ctx.node(try h.line(edited_label)).id;
    h.t.key(.enter);
    h.t.settle(1);
    var diffs: usize = 0;
    for (h.a.panels.tabs.items) |tab| {
        if (tab.kind == .diffs) diffs += 1;
    }
    try testing.expectEqual(@as(usize, 1), diffs);
}

test "turn changes line of an older turn opens Changes unscoped" {
    var h: Harness = undefined;
    try h.init(true, two_turns);
    defer h.deinit();
    try testing.expectEqual(@as(usize, 2), h.lines());
    h.a.panels.scope = .turn;
    const older = h.t.ctx.node(try h.line("1 file changed +5 · Review")).rect;
    h.t.click(older.x + older.w / 2, older.y + older.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(panels.TabKind.diffs, h.a.panels.activeTab().?.kind);
    try testing.expectEqual(panels.Scope.workingTree, h.a.panels.scope);
    // The latest turn's line scopes it to that turn.
    const latest = h.t.ctx.node(try h.line("1 file changed +7 · Review")).rect;
    h.t.click(latest.x + latest.w / 2, latest.y + latest.h / 2);
    h.t.settle(1);
    try testing.expectEqual(panels.Scope.turn, h.a.panels.scope);
}

test "turn changes line has a 32 px target without moving its neighbours" {
    var with: Harness = undefined;
    try with.init(true, edited);
    defer with.deinit();
    const hit = with.t.ctx.node(try with.line(edited_label)).rect;
    try testing.expect(hit.h >= 32);
    const title = with.t.findText("2 files changed") orelse return error.LineMissing;
    try testing.expect(title.y >= hit.y and title.y + title.h <= hit.y + hit.h);
    // Optically centred: the words sit in the middle of the target.
    try testing.expectApproxEqAbs(hit.y + hit.h / 2, title.y + title.h / 2, 1);
    // The transcript ends at the composer, so what the line adds shows as
    // the prompt moving up. It moves by the line's row, less than the
    // target: the target's extra height doesn't push the lane or the reply.
    var without: Harness = undefined;
    try without.init(true, read_only);
    defer without.deinit();
    const moved = (without.t.findText("Tidy the synthetic notes") orelse return error.PromptMissing).y -
        (with.t.findText("Tidy the synthetic notes") orelse return error.PromptMissing).y;
    try testing.expect(moved > 0);
    try testing.expect(moved < hit.h);
}

test "turn changes line in an unfocused pane focuses it first" {
    var h: Harness = undefined;
    try h.init(true, edited);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.t.settle(1);
    if (h.a.peer("synthetic").?.transcript.entries.items.len == 0) try Harness.load(&h.a.peer("synthetic").?.transcript, edited);
    h.t.settle(1);
    try testing.expect(h.a.tabs.layout().?.focus != 0);
    h.snap("turn-changes-unfocused-pane");
    try testing.expectEqual(@as(usize, 1), h.lines());
    const r = h.t.ctx.node(try h.line(edited_label)).rect;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.layout().?.focus);
    try testing.expectEqualStrings("synthetic", h.a.selected.?);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(panels.TabKind.diffs, h.a.panels.activeTab().?.kind);
    try testing.expectEqual(panels.Scope.turn, h.a.panels.scope);
}

test "turn changes line in an unfocused pane focuses it on Enter too" {
    // No pointer press reaches the pane here, so the pane's own focus on
    // click doesn't help: the line must focus its pane before opening
    // Changes, or the panel would show the other pane's chat.
    var h: Harness = undefined;
    try h.init(true, edited);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.t.settle(1);
    if (h.a.peer("synthetic").?.transcript.entries.items.len == 0) try Harness.load(&h.a.peer("synthetic").?.transcript, edited);
    h.t.settle(1);
    try testing.expect(h.a.tabs.layout().?.focus != 0);
    h.t.ctx.focus = h.t.ctx.node(try h.line(edited_label)).id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.layout().?.focus);
    try testing.expectEqualStrings("synthetic", h.a.selected.?);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(panels.TabKind.diffs, h.a.panels.activeTab().?.kind);
}

test "ux run: an older turn's changes line in an unfocused pane that still works focuses it" {
    // The press moves the pane's transcript to the open chat's place while
    // the rest of the pane is still being drawn, its working line included.
    var h: Harness = undefined;
    try h.init(true, two_turns);
    defer h.deinit();
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"synthetic","status":"working","startedAt":"2026-01-01T00:00:00Z","updatedAt":"2099-01-01T00:00:00Z"}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    h.a.splitPane(.horizontal);
    h.t.settle(1);
    if (h.a.peer("synthetic").?.transcript.entries.items.len == 0) try Harness.load(&h.a.peer("synthetic").?.transcript, two_turns);
    h.t.settle(1);
    try testing.expect(h.a.tabs.layout().?.focus != 0);
    const r = h.t.ctx.node(try h.line("1 file changed +5 · Review")).rect;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.layout().?.focus);
    try testing.expectEqualStrings("synthetic", h.a.selected.?);
    try testing.expect(h.a.panels.host_open);
}

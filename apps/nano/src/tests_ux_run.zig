//! What a person sees while an agent runs and right after: the words they
//! read stay where they are, the rows say what is true, and the keyboard
//! reaches the chat. Under nanoui's Tester on made-up chats, with no engine,
//! account or saved data.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

const first_step = "Looking at the synthetic notes first.";
const first_words = "The first paragraph of the synthetic answer.";
const reading = "Paragraph 12 of the synthetic answer.";

const Harness = struct {
    a: App,
    t: ui.Tester,
    arena: std.heap.ArenaAllocator,

    const Options = struct { compact: bool = true, sidebar: bool = false, width: f32 = 1100, height: f32 = 800 };

    fn init(h: *Harness, o: Options) !void {
        @import("theme.zig").registerFonts();
        h.arena = .init(testing.allocator);
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = true;
        h.a.offscreen = true;
        h.a.view.sidebar_open = o.sidebar;
        h.a.settings.set(.transcript_compact_mode, o.compact);
        try h.list(&h.a.spaces,
            \\[{"id":"g","deviceId":"d","path":"/work/fieldnotes","gitDetected":true}]
        );
        try h.list(&h.a.chats,
            \\[{"id":"chat","deviceId":"d","title":"Tidy the notes","archived":false,"spaceId":"g","cwd":"/work/fieldnotes"},
            \\ {"id":"copy","deviceId":"d","title":"Tidy a copy","archived":false,"spaceId":"g","cwd":"/work/fieldnotes/.graff/worktrees/harness-ab12"},
            \\ {"id":"other","deviceId":"d","title":"Tidy another copy","archived":false,"spaceId":"g","cwd":"/work/fieldnotes-copy"}]
        );
        h.a.openChat("chat", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = o.width, .height = o.height, .dark = true });
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
        h.arena.deinit();
    }

    fn list(h: *Harness, to: anytype, text: []const u8) !void {
        _ = h;
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
        defer parsed.deinit();
        try to.replace(parsed.value);
    }

    fn apply(h: *Harness, text: []const u8) !void {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
    }

    /// The open chat's status, as the engine reports it now.
    fn status(h: *Harness, chat: []const u8, now: []const u8) !void {
        const text = try std.fmt.allocPrint(h.arena.allocator(),
            \\[{{"chatId":"{s}","status":"{s}","startedAt":"2026-10-03T00:00:00Z","updatedAt":"2026-10-03T00:00:00Z"}}]
        , .{ chat, now });
        try h.list(&h.a.sessions, text);
        for (h.a.sessions.items) |*s| {
            s.updated_ms = h.a.nowMs();
            s.started_ms = h.a.nowMs();
        }
    }

    const Turn = struct { status: []const u8 = "streaming", history: usize = 0, paragraphs: usize = 0, next: []const u8 = "", tail: []const u8 = "" };

    /// A turn of narration and six reads, then an answer of `paragraphs`
    /// more paragraphs, after `history` earlier replies.
    fn turn(h: *Harness, o: Turn) !void {
        const ar = h.arena.allocator();
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(ar, "{\"reset\":[");
        for (0..o.history) |i| try out.print(ar, "{{\"id\":\"old-{d}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"An earlier synthetic reply.\"}}]}},", .{i});
        try out.print(ar, "{{\"id\":\"u\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Tidy the synthetic notes\"}}]}},{{\"id\":\"a\",\"role\":\"assistant\",\"status\":\"{s}\",\"durationMs\":65000,\"parts\":[{{\"id\":\"n\",\"kind\":\"text\",\"text\":\"{s}\"}}", .{ o.status, first_step });
        for (0..6) |i| try out.print(ar, ",{{\"id\":\"r{d}\",\"kind\":\"tool\",\"resolved\":true,\"call\":{{\"kind\":\"readFile\",\"path\":\"notes/synthetic-{d}.md\"}}}}", .{ i, i });
        try out.print(ar, ",{{\"id\":\"t\",\"kind\":\"text\",\"text\":\"{s}", .{first_words});
        for (1..o.paragraphs + 1) |i| try out.print(ar, "\\n\\nParagraph {d} of the synthetic answer.", .{i});
        try out.print(ar, "\"}}{s}]}}{s}]}}", .{ o.tail, o.next });
        try h.apply(out.items);
    }

    /// Where `text` starts on screen.
    fn y(h: *Harness, text: []const u8) !f32 {
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (std.mem.indexOf(u8, tx.str, text) != null) return n.rect.y,
            else => {},
        };
        std.debug.print("no \"{s}\" on screen\n", .{text});
        return error.TextMissing;
    }

    /// `text` stays where it is for the next half second.
    fn expectStill(h: *Harness, text: []const u8, at: f32) !void {
        for (0..60) |_| {
            h.t.frame();
            try testing.expectApproxEqAbs(at, try h.y(text), 1);
        }
    }

    fn button(h: *Harness, label: []const u8) ?ui.Rect {
        for (h.t.ctx.a11y_items.items) |item| {
            if (item.role == .button and item.enabled and std.mem.eql(u8, item.label, label)) return h.t.ctx.node(item.node_index).rect;
        }
        return null;
    }

    fn offset(h: *Harness) f32 {
        return h.t.ctx.scroll.get(h.a.view.jump_box) orelse 0;
    }

    fn sent(h: *Harness, method: []const u8) usize {
        var n: usize = 0;
        for (h.a.engine.sent.items) |frame| n += @intFromBool(std.mem.indexOf(u8, frame, method) != null);
        return n;
    }
};

test "ux run: a turn that ends folds its steps and leaves the paragraph being read where it is" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.turn(.{ .history = 24, .paragraphs = 60 });
    h.t.settle(1);
    h.t.scroll(550, 400, -520);
    h.t.settle(0.5);
    const at = try h.y(reading);
    try testing.expect(at > 60 and at < 640);
    try h.turn(.{ .status = "complete", .history = 24, .paragraphs = 60 });
    try h.expectStill(reading, at);
    try testing.expect(h.t.hasText("Worked for 1m 5s"));
    try testing.expect(!h.t.containsText(first_step));
}

test "ux run: a chat's first turn keeps its steps open until the next message" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.turn(.{ .paragraphs = 2 });
    h.t.settle(1);
    const at = try h.y(first_words);
    try h.turn(.{ .status = "complete", .paragraphs = 2 });
    // There is nothing to scroll back by: folding would move the answer up.
    try h.expectStill(first_words, at);
    try testing.expect(h.t.hasText("Worked for 1m 5s"));
    try testing.expect(h.t.containsText(first_step));
    try h.turn(.{ .status = "complete", .paragraphs = 2, .next =
        \\,{"id":"u2","role":"user","parts":[{"id":"p","kind":"text","text":"And the synthetic index"}]}
    });
    h.t.settle(1);
    try testing.expect(!h.t.containsText(first_step));
    try testing.expect(h.t.containsText(first_words));
}

test "ux run: the heading that comes over a detailed answer does not push it down" {
    var h: Harness = undefined;
    try h.init(.{ .compact = false });
    defer h.deinit();
    try h.turn(.{ .paragraphs = 2 });
    h.t.settle(1);
    const at = try h.y(first_words);
    try h.turn(.{ .status = "complete", .paragraphs = 2 });
    try h.expectStill(first_words, at);
    try testing.expect(h.t.hasText("Worked for 1m 5s"));
}

const question =
    \\,{"id":"q","kind":"input","requestId":"r1","resolved":false,"questions":[{"id":"q0","header":"Layout","question":"Which synthetic layout should it use?","options":["One column","Two columns","Three columns","Cards"]}]}
;
const answered =
    \\,{"id":"q","kind":"input","requestId":"r1","resolved":true,"questions":[{"id":"q0","header":"Layout","question":"Which synthetic layout should it use?","options":["One column","Two columns","Three columns","Cards"]}]}
;

test "ux run: answering a question neither moves the text nor offers Scroll to bottom" {
    for ([_]usize{ 0, 24 }) |history| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.turn(.{ .history = history });
        h.t.settle(1);
        const at = try h.y(first_words);
        try h.turn(.{ .history = history, .tail = question });
        try h.expectStill(first_words, at);
        try testing.expect(h.t.containsText("Which synthetic layout should it use?"));
        try h.turn(.{ .history = history, .tail = answered });
        try h.expectStill(first_words, at);
        try testing.expect(h.button("Scroll to bottom") == null);
    }
}

test "ux run: Settings and back leaves a short turn where it was, with nothing below to scroll to" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.turn(.{ .history = 24 });
    h.t.settle(1);
    const at = try h.y(first_words);
    h.a.view.settings_open = true;
    h.t.settle(1);
    h.a.view.settings_open = false;
    h.t.settle(1);
    try testing.expectApproxEqAbs(at, try h.y(first_words), 1);
    try testing.expect(h.button("Scroll to bottom") == null);
}

test "ux run: a window made shorter and taller again leaves no more blank space than it had" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.turn(.{ .history = 24 });
    h.t.settle(1);
    const at = try h.y(first_words);
    const most = h.t.ctx.scroll_max.get(h.a.view.jump_box).?;
    h.t.resize(1100, 600);
    h.t.settle(1);
    try testing.expectApproxEqAbs(at, try h.y(first_words), 1);
    try testing.expect(h.button("Scroll to bottom") == null);
    h.t.resize(1100, 800);
    h.t.settle(1);
    try testing.expectApproxEqAbs(at, try h.y(first_words), 1);
    try testing.expectApproxEqAbs(most, h.t.ctx.scroll_max.get(h.a.view.jump_box).?, 1);
}

const edited =
    \\{"reset":[
    \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic notes"}]},
    \\ {"id":"a","role":"assistant","status":"complete","durationMs":4000,"parts":[
    \\  {"id":"e","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"notes/synthetic.md"},"diffStats":[{"path":"notes/synthetic.md","additions":12,"deletions":3}]},
    \\  {"id":"t","kind":"text","text":"The synthetic notes are tidy now."}]}]}
;

test "ux run: a turn that changed a separate copy says so under it, and Merge back is one press away" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    // The project's own folder: nothing to say.
    try h.apply(edited);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("In a separate copy"));
    // A copy graff made. Without the footer's own card there is one button.
    h.a.openChat("copy", null);
    try h.apply(edited);
    h.t.settle(1);
    try testing.expect(h.t.hasText("In a separate copy"));
    const said = h.t.findText("In a separate copy").?;
    var found: ?ui.Rect = null;
    for (h.t.ctx.a11y_items.items) |item| {
        const r = h.t.ctx.node(item.node_index).rect;
        if (item.role == .button and std.mem.eql(u8, item.label, "Merge back") and @abs(r.y + r.h / 2 - said.y - said.h / 2) < 4) found = r;
    }
    const merge = found orelse return error.MergeBackMissing;
    try testing.expect(merge.h >= 32 and merge.x >= said.x + said.w + 8);
    const words: usize = blk: {
        var n: usize = 0;
        for (h.t.ctx.nodes.items) |x| switch (x.content) {
            // Only "Review" keeps its mark.
            .text => |tx| n += @intFromBool(std.mem.eql(u8, tx.str, "·") and @abs(x.rect.y - said.y) < 6),
            else => {},
        };
        break :blk n;
    };
    try testing.expectEqual(@as(usize, 1), words);
    // No engine: it fails at once, and the control is there to press again.
    h.t.click(merge.x + merge.w / 2, merge.y + merge.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.graff_worktree.statusFor("copy") != null);
    try testing.expect(h.t.hasText("In a separate copy"));
    // Another agent's copy has nothing to press.
    h.a.openChat("other", null);
    try h.apply(edited);
    h.t.settle(1);
    try testing.expect(h.t.hasText("In a separate copy"));
    try testing.expect(h.button("Merge back") == null);
}

/// The Merge back on the line under the turn, not the one under the message box.
fn mergeBack(h: *Harness) ?ui.Rect {
    const said = h.t.findText("In a separate copy") orelse return null;
    for (h.t.ctx.a11y_items.items) |item| {
        const r = h.t.ctx.node(item.node_index).rect;
        if (item.role == .button and item.enabled and std.mem.eql(u8, item.label, "Merge back") and @abs(r.y + r.h / 2 - said.y - said.h / 2) < 4) return r;
    }
    return null;
}

/// Opens the chat that works in graff's copy and presses its Merge back. The
/// engine's answers wait until `release`.
fn pressMergeBack(h: *Harness) !void {
    h.a.openChat("copy", null);
    try h.apply(edited);
    h.t.settle(1);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"GraffWorktreeAction":{"outcome":"done","message":"✓ landed harness-ab12 → current branch as one commit, removed the worktree"},
        \\ "WatchSessions":{"$items":[
        \\  [{"chatId":"copy","status":"working","startedAt":"2026-01-01T00:00:00Z","updatedAt":"2099-01-01T00:00:00Z"}],
        \\  [{"chatId":"copy","status":"idle","startedAt":"2026-01-01T00:00:00Z","updatedAt":"2099-01-01T00:00:00Z"}]]}}
    , .{});
    h.a.engine.hold = true;
    const r = mergeBack(h) orelse return error.MergeBackMissing;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(0.3);
    try testing.expectEqual(@as(usize, 1), h.sent("GraffWorktreeAction"));
}

/// The engine's held answers arrive.
fn release(h: *Harness) !void {
    const engine = &h.a.engine;
    engine.hold = false;
    try engine.queued.appendSlice(engine.gpa, engine.held.items);
    engine.held.clearRetainingCapacity();
    h.t.advance(0.3);
}

/// `edited`, then another turn that changed a file and is `now`.
fn editedAgain(comptime now: []const u8) []const u8 {
    return "{\"reset\":[" ++
        "{\"id\":\"u\",\"role\":\"user\",\"parts\":[{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Tidy the synthetic notes\"}]}," ++
        "{\"id\":\"a\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{\"id\":\"t\",\"kind\":\"text\",\"text\":\"The synthetic notes are tidy now.\"}]}," ++
        "{\"id\":\"u2\",\"role\":\"user\",\"parts\":[{\"id\":\"p\",\"kind\":\"text\",\"text\":\"And the synthetic index\"}]}," ++
        "{\"id\":\"a2\",\"role\":\"assistant\",\"status\":\"" ++ now ++ "\",\"parts\":[" ++
        "{\"id\":\"e\",\"kind\":\"tool\",\"resolved\":true,\"call\":{\"kind\":\"editFile\",\"path\":\"notes/index.md\"},\"diffStats\":[{\"path\":\"notes/index.md\",\"additions\":2,\"deletions\":1}]}," ++
        "{\"id\":\"t\",\"kind\":\"text\",\"text\":\"The synthetic index is tidy too.\"}]}]}";
}

test "ux run: a merge answer that arrives while another chat is open names its own chat" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try pressMergeBack(&h);
    try testing.expect(drawn(&h, "Merging back…") > 0);
    try testing.expect(mergeBack(&h) == null);
    h.a.openChat("chat", null);
    try h.apply(edited);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), drawn(&h, "Merging back…"));
    try release(&h);
    try testing.expect(h.t.containsText("Tidy a copy: Merged into your project's current branch as one commit."));
    // Back in its own chat, the line under the turn says so.
    h.a.openChat("copy", null);
    try h.apply(edited);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Merged back"));
    try testing.expect(mergeBack(&h) == null);
    // Another turn changes the copy again: that work isn't merged.
    try h.status("copy", "working");
    try h.apply(editedAgain("streaming"));
    h.t.settle(0.5);
    try h.status("copy", "idle");
    try h.apply(editedAgain("complete"));
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Merged back"));
    try testing.expect(mergeBack(&h) != null);
}

test "ux run: a turn that ran behind another chat has its own work to merge back" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try pressMergeBack(&h);
    try release(&h);
    try testing.expect(h.t.hasText("Merged back"));
    h.a.openChat("chat", null);
    try h.apply(edited);
    h.t.settle(1);
    // The engine says the first chat works, then that it is done.
    h.a.w_sessions = .{ .retry_at = h.a.now };
    h.t.advance(0.3);
    try testing.expectEqual(@as(usize, 1), h.sent("WatchSessions"));
    h.a.openChat("copy", null);
    try h.apply(editedAgain("complete"));
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Merged back"));
    try testing.expect(mergeBack(&h) != null);
}

/// How many times `text` is drawn on its own.
fn drawn(h: *Harness, text: []const u8) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| n += @intFromBool(std.mem.eql(u8, tx.str, text)),
        else => {},
    };
    return n;
}

/// Presses the message box's Stop, whose request the engine takes.
fn pressStop(h: *Harness) !void {
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"QueueCommand\":{\"ok\":true}}", .{});
    const stop = h.button("Stop turn") orelse return error.MissingStop;
    h.t.click(stop.x + stop.w / 2, stop.y + stop.h / 2);
    h.t.settle(0.2);
    var sent: usize = 0;
    for (h.a.engine.sent.items) |req| sent += @intFromBool(std.mem.indexOf(u8, req, "\"interrupt\"") != null);
    try testing.expectEqual(@as(usize, 1), sent);
}

test "ux run: after Stop the line under the turn says Stopping, with no loader word" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.apply(
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic notes"}]}]}
    );
    try h.status("chat", "working");
    h.t.settle(0.2);
    const word = @import("view_working.zig").word("chat", 0);
    try testing.expect(h.t.containsText(word));
    try pressStop(&h);
    try testing.expect(!h.t.containsText(word));
    try testing.expect(!h.t.containsText("Working out the next step"));
    try testing.expect(drawn(&h, "Stopping…") > 0);
    // Until the turn is over.
    try h.status("chat", "idle");
    @import("app_optimistic.zig").reconcileSessions(&h.a);
    h.t.settle(0.2);
    try testing.expectEqual(@as(usize, 0), drawn(&h, "Stopping…"));
}

test "ux run: Stop while the agent waits for an answer says Stopping until the turn ends" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.apply(
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic notes"}]},
        \\ {"id":"a","role":"assistant","status":"streaming","parts":[{"id":"q","kind":"input","requestId":"req-1","resolved":false,"questions":[{"id":"q0","header":"Approve tool","question":"The agent wants to run: make check. Allow it?","options":["Yes","No"]}]}]}]}
    );
    try h.status("chat", "awaitingInput");
    h.t.settle(0.2);
    try pressStop(&h);
    // The stop was taken; the turn still waits until it lands.
    try h.status("chat", "awaitingInput");
    @import("app_optimistic.zig").reconcileSessions(&h.a);
    h.t.settle(0.2);
    try testing.expect(h.a.optimistic.isStopping("chat"));
    try testing.expect(drawn(&h, "Stopping…") > 0);
    try h.status("chat", "idle");
    @import("app_optimistic.zig").reconcileSessions(&h.a);
    try testing.expect(!h.a.optimistic.isStopping("chat"));
}

test "ux run: a failed command that left no output has nothing to open and no Show failure" {
    var h: Harness = undefined;
    try h.init(.{ .compact = false });
    defer h.deinit();
    try h.apply(
        \\{"reset":[{"id":"a","role":"assistant","status":"complete","parts":[{"id":"x","kind":"tool","call":{"kind":"exec","command":"make check"},"resolved":true,"isError":true}]}]}
    );
    h.t.settle(1);
    try testing.expect(h.button("Show first failed command") == null);
    try h.t.clickText("Ran 1 command · 1 failed");
    h.t.settle(1);
    try testing.expect(h.t.hasText("make check"));
    for (h.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, "Ran make check")) return error.RowOpensOntoNothing;
}

test "ux run: a page the agent made is named in its row and opens from it" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.device_id = try testing.allocator.dupe(u8, "d");
    try h.apply(
        \\{"reset":[{"id":"a","role":"assistant","status":"complete","parts":[{"id":"page","kind":"tool","resolved":true,"call":{"kind":"unknown","name":"render_html","input":{"html":"<title>Synthetic plan</title>"}},"view":{"kind":"html","id":"0123456789abcdef0123456789abcdef"}}]}]}
    );
    h.t.settle(1);
    try testing.expect(h.t.hasText("Made a page"));
    try testing.expect(h.t.hasText("Synthetic plan"));
    try testing.expect(!h.t.containsText("render_html"));
    if (@import("builtin").os.tag != .macos) return;
    try h.t.clickText("Synthetic plan");
    h.t.settle(0.3);
    try testing.expect(h.a.panels.tabs.items.len > 0);
}

test "ux run: Page Up and Page Down read the chat, and the ends are one key away while the box is empty" {
    const S = ui.Shortcut;
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.turn(.{ .status = "complete", .history = 24, .paragraphs = 60 });
    h.t.settle(1);
    const box = h.a.view.jump_box;
    const view = h.t.ctx.rects.get(box).?;
    const end = h.offset();
    try testing.expect(end > 2 * view.h);
    _ = h.t.shortcut(.{ .key = S.page_up });
    h.t.settle(0.5);
    const up = end - h.offset();
    // Less than what shows, so a line or two of it stays.
    try testing.expect(up > view.h * 0.5 and up < view.h - 60);
    _ = h.t.shortcut(.{ .key = S.page_down });
    h.t.settle(0.5);
    try testing.expectApproxEqAbs(end, h.offset(), 1);
    _ = h.t.shortcut(.{ .key = S.up, .cmd = true });
    h.t.settle(0.5);
    try testing.expectApproxEqAbs(@as(f32, 0), h.offset(), 1);
    _ = h.t.shortcut(.{ .key = S.down, .cmd = true });
    h.t.settle(0.5);
    try testing.expectApproxEqAbs(end, h.offset(), 1);
    // With words in the box ⌘↑ is the caret's.
    h.a.composer.set("A synthetic draft");
    h.t.settle(0.2);
    _ = h.t.shortcut(.{ .key = S.up, .cmd = true });
    h.t.settle(0.5);
    try testing.expectApproxEqAbs(end, h.offset(), 1);
    // Settings keeps every key for itself.
    h.a.view.settings_open = true;
    h.t.settle(0.5);
    _ = h.t.shortcut(.{ .key = S.page_up });
    h.a.view.settings_open = false;
    h.t.settle(1);
    try testing.expectApproxEqAbs(end, h.offset(), 1);
}

test "ux run: a message for a computer that is off names it, and its time counts from when it was sent" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.device_id = try testing.allocator.dupe(u8, "here");
    try h.list(&h.a.devices,
        \\[{"id":"d","name":"Synthetic Studio","platform":"macos"}]
    );
    try h.apply(edited);
    const text = try std.fmt.allocPrint(h.arena.allocator(),
        \\{{"items":[],"pendingPrompts":[{{"messageId":"m","text":"A synthetic follow-up","issuedAt":{d}}}]}}
    , .{h.a.nowMs() - 125_000});
    const queue = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer queue.deinit();
    @import("app_send_feedback.zig").syncRemote(&h.a, "chat", queue.value);
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Synthetic Studio is offline. This sends if it is back within a day."));
    try testing.expect(!h.t.hasText("Waiting for host"));
    try testing.expect(h.t.hasText("2m 5s") or h.t.hasText("2m 6s"));
    // Files are only kept a quarter of an hour (crates/engine/src/doc_host.rs).
    const files = try std.fmt.allocPrint(h.arena.allocator(),
        \\{{"items":[],"pendingPrompts":[{{"messageId":"m","text":"A synthetic follow-up","issuedAt":{d},"waitingForAttachments":true}}]}}
    , .{h.a.nowMs() - 125_000});
    const with_files = try std.json.parseFromSlice(std.json.Value, testing.allocator, files, .{});
    defer with_files.deinit();
    @import("app_send_feedback.zig").syncRemote(&h.a, "chat", with_files.value);
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Synthetic Studio is offline. This sends if it is back within 15 minutes."));
    @import("app_send_feedback.zig").syncRemote(&h.a, "chat", queue.value);
    // Heard from again: the wait is the ordinary one.
    h.a.devices.items[0].last_seen_ms = h.a.nowMs();
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Waiting for host"));
}

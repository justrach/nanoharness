//! Split panes with real transcript rows, not just clickable blank space.
//! All data is synthetic; no engine or account is opened.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;
const testing = std.testing;

const frame =
    \\{"reset":[
    \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic question"}]},
    \\ {"id":"a","role":"assistant","status":"complete","parts":[{"id":"p","kind":"text","text":"Synthetic reply in the other pane."}]}
    \\]}
;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        return h.initAtScale(2);
    }

    fn initAtScale(h: *Harness, scale: f32) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = true;
        var chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"a","deviceId":"d","title":"Synthetic chat","archived":false},
            \\ {"id":"b","deviceId":"d","title":"Second chat","archived":false}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.a.openChat("a", null);
        try load(&h.a.transcript);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = true, .scale = scale });
        h.t.settle(1);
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

    fn load(t: *@import("transcript.zig").Transcript) !void {
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        try t.apply(parsed.value);
    }
};

test "splitting and focusing keep the loaded transcript without another engine replay" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const entries = h.a.transcript.entries.items.ptr;
    h.a.splitPane(.horizontal);
    h.t.settle(1);
    const p = h.a.peer("a").?;
    try testing.expectEqual(@as(usize, 2), p.transcript.entries.items.len);
    try testing.expectEqual(entries, p.transcript.entries.items.ptr);
    try testing.expect(p.transcript.complete);
    const reply = h.t.findText("Synthetic reply in the other pane.") orelse return error.ReplyMissing;
    try testing.expect(reply.y > 40 and reply.y + reply.h < 780);
    h.a.focusPane(0);
    h.t.settle(1);
    try testing.expectEqual(entries, h.a.transcript.entries.items.ptr);
    try testing.expectEqual(@as(usize, 2), h.a.transcript.entries.items.len);
    try testing.expect(h.a.transcript.complete);
    const composer = h.a.view.composer_anchor orelse return error.ComposerMissing;
    const chrome = @import("panel_chrome.zig");
    const first = chrome.paneSpan(h.a.view.chrome.chat_width, 0.5, 2, true);
    try testing.expect(composer.x >= h.a.view.chrome.x + 1 and composer.x + composer.w < h.a.view.chrome.x + first);
    try testing.expect(composer.y > 40 and composer.y + composer.h < 780);
    _ = h.t.shortcut(.{ .key = ']', .cmd = true });
    h.t.settle(1);
    try testing.expectEqual(entries, h.a.peer("a").?.transcript.entries.items.ptr);
}

test "split divider paints one centered hairline and keeps the full drag target" {
    for ([_]f32{ 1, 2 }) |scale| for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.initAtScale(scale);
        defer h.deinit();
        h.a.dark = dark;
        h.a.settings.setText("surface", "opaque");
        h.a.splitOpening(.horizontal, "b");
        try Harness.load(&h.a.transcript);
        for ([_]enum { docked, collapsed, fullscreen }{ .docked, .collapsed, .fullscreen }) |layout| {
            h.a.setFullScreen(layout == .fullscreen);
            h.a.view.sidebar_open = layout == .docked;
            h.t.settle(1);
            // body_rect is read from the preceding layout. On the final
            // frame of the sidebar slide its center can be a pixel behind.
            h.t.frame();
            const left = h.a.view.strip.panes[0].body_rect orelse return error.MissingPane;
            const right = h.a.view.strip.panes[1].body_rect orelse return error.MissingPane;
            const gap = right.x - (left.x + left.w);
            try testing.expectEqual(@as(f32, 6), gap);
            const center = right.x - gap / 2;
            try testing.expectEqual(h.a.view.chrome.x + h.a.view.chrome.chat_width / 2, center);
            const y = left.y + left.h / 2;
            const image = try h.t.render(testing.allocator);
            defer image.deinit(testing.allocator);
            const mid: usize = @intFromFloat(center * h.t.scale);
            const row: usize = @intFromFloat(y * h.t.scale);
            const pixels = std.mem.bytesAsSlice([4]u8, image.bytes)[row * image.width ..][0..image.width];
            const px: usize = @intFromFloat(scale);
            if (layout == .fullscreen) {
                for (pixels[mid - 3 * px .. mid + 3 * px]) |pixel| try testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pixel);
                continue;
            }
            // At 1x the half-point edges snap toward zero. At 2x they
            // land exactly on the pixels either side of the center.
            const page = pixels[mid - 6 * px];
            for (mid - 4 * px..mid + 4 * px) |x| {
                if (x >= mid - 1 and x < mid - 1 + px) {
                    try testing.expect(!std.meta.eql(page, pixels[x]));
                } else try testing.expectEqual(page, pixels[x]);
            }
            for ([_]f32{ -2.5, 2.5 }) |offset| {
                h.t.down(center + offset, y);
                try testing.expect(h.a.pane_drag != null);
                h.t.up();
                try testing.expect(h.a.pane_drag == null);
            }
            h.t.moveTo(0, 0);
        }
    };
}

test "split transcript: short chats start together across focus changes and fullscreen" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const single = try textParent(&h, "Synthetic question");
    try testing.expect(single.y > h.t.size.h / 2);
    h.a.splitOpening(.horizontal, "b");
    try applyFrame(&h.a.transcript,
        \\{"reset":[
        \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Second question"}]},
        \\ {"id":"a","role":"assistant","status":"complete","parts":[{"id":"p","kind":"text","text":"A longer answer.\n\nAnother paragraph."}]}
        \\]}
    );
    for ([_]bool{ false, true }) |fullscreen| {
        h.a.setFullScreen(fullscreen);
        for ([_]usize{ 1, 0 }) |focus| {
            h.a.focusPane(focus);
            h.t.settle(1);
            const left = try textParent(&h, "Synthetic question");
            const right = try textParent(&h, "Second question");
            const viewport = h.t.ctx.rects.get(h.a.view.jump_box) orelse return error.MissingViewport;
            try testing.expectApproxEqAbs(left.y, right.y, 1);
            try testing.expectApproxEqAbs(viewport.y + 16, left.y, 1);
        }
    }
    h.a.setFullScreen(false);
    h.a.tabs.layout().?.zoomed = true;
    h.t.settle(1);
    try testing.expectApproxEqAbs(single.y, (try textParent(&h, "Synthetic question")).y, 1);
}

test "split transcript: a long chat opens at the end and keeps a reader's scroll position" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.splitOpening(.horizontal, "b");
    var history: std.ArrayList(u8) = .empty;
    defer history.deinit(testing.allocator);
    try history.appendSlice(testing.allocator,
        \\{"reset":[{"id":"a","role":"assistant","status":"complete","parts":[{"id":"p","kind":"text","text":"
    );
    for (0..60) |_| try history.appendSlice(testing.allocator, "Synthetic history.\\n\\n");
    try history.appendSlice(testing.allocator,
        \\Last paragraph."}]}]}
    );
    try applyFrame(&h.a.transcript, history.items);
    h.t.settle(1);
    const box = h.a.view.jump_box;
    const viewport = h.t.ctx.rects.get(box) orelse return error.MissingViewport;
    const max = h.t.ctx.scroll_max.get(box).?;
    try testing.expect(max > 300);
    try testing.expectEqual(max, h.t.ctx.scroll.get(box).?);
    try testing.expect(h.t.ctx.scroll_follow.get(box).?);
    h.t.scroll(viewport.x + 100, viewport.y + 100, 300);
    h.t.settle(1);
    const away = h.t.ctx.scroll.get(box).?;
    try testing.expect(away < max and !h.t.ctx.scroll_follow.get(box).?);
    h.a.focusPane(0);
    h.t.settle(1);
    h.a.focusPane(1);
    h.t.settle(1);
    try testing.expectApproxEqAbs(away, h.t.ctx.scroll.get(box).?, 1);
    try testing.expect(!h.t.ctx.scroll_follow.get(box).?);
}

test "clicking a peer message focuses its pane and accepts typing" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.t.settle(1);
    // Supply the peer's asynchronous reply explicitly: this test isolates
    // hit routing even on a build that still discards the outgoing rows.
    if (h.a.peer("a").?.transcript.entries.items.len == 0) try Harness.load(&h.a.peer("a").?.transcript);
    h.t.settle(1);
    try h.t.clickText("Synthetic reply in the other pane.");
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.layout().?.focus);
    try testing.expectEqualStrings("a", h.a.selected.?);
    h.t.typeText("Synthetic draft");
    h.t.settle(1);
    try testing.expectEqualStrings("Synthetic draft", h.a.composer.text());
}

test "a live transcript subscription keeps delivering through promotion and demotion" {
    // A subscription can have started in either outlet. Focus must move
    // its data and route subsequent deltas without cancel/re-subscribe.
    for ([_]bool{ false, true }) |started_as_peer| {
        var a: App = .init(testing.allocator, testing.io, 1);
        defer a.deinit();
        if (!started_as_peer) a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{}", .{});
        a.engine.state = .connected;
        a.openChat("a", null);
        try Harness.load(&a.transcript);
        a.splitPane(.horizontal);
        if (started_as_peer) a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{}", .{});
        a.syncPeers();
        const id = a.peer("a").?.watch orelse return error.SubscriptionMissing;
        var len = "Synthetic reply in the other pane.".len;
        for ([_][]const u8{ " More.", " Again.", " Last." }, 0..) |text, phase| {
            if (phase == 1) a.focusPane(0);
            if (phase == 2) a.focusPane(1);
            len += text.len;
            const update = try std.json.Stringify.valueAlloc(testing.allocator, .{
                .id = id,
                .item = .{ .append = &.{.{ .entry = "a", .part = "p", .text = text, .len = len }}, .count = 2 },
            }, .{});
            defer testing.allocator.free(update);
            try a.engine.mux.dispatch(update);
            const t = if (phase == 1) &a.transcript else &a.peer("a").?.transcript;
            try testing.expectEqual(len, t.entries.items[1].parts.items[0].text.items.len);
            try testing.expect(t.complete);
        }
        var subscriptions: usize = 0;
        for (a.engine.sent.items) |request| {
            if (std.mem.indexOf(u8, request, "WatchDocMessages") != null) subscriptions += 1;
        }
        try testing.expectEqual(@as(usize, 1), subscriptions);
    }
}

test "a link in a split is not squeezed to an equal share" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(1500, 780);
    h.a.splitPane(.horizontal);
    h.a.splitPane(.horizontal);
    h.a.focusPane(0);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 3), h.a.tabs.layout().?.panes.items.len);
    @import("app_browser.zig").openLink(&h.a, "a", "http://localhost:31997/split");
    h.t.settle(1);
    const chrome = @import("panel_chrome.zig");
    const each_chat = chrome.paneSpan(h.a.view.chrome.chat_width, 1.0 / 3.0, 3, true);
    try testing.expect(h.a.view.chrome.host_width > each_chat);
    try testing.expectApproxEqAbs(@as(f32, 520), h.a.view.chrome.host_width, 0.5);
}

test "closing a split page leaves no empty panel to close again" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.a.focusPane(0);
    h.t.settle(1);
    const before_chat_width = h.a.view.chrome.chat_width;
    @import("app_browser.zig").openLink(&h.a, "a", "http://localhost:31997/split");
    h.t.settle(1);
    try testing.expect(h.a.panels.host_open);
    @import("app_panels.zig").closeTab(&h.a, 0);
    h.t.settle(1);
    try testing.expect(!h.a.panels.host_open);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expectEqual(before_chat_width, h.a.view.chrome.chat_width);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
}

fn applyFrame(t: *@import("transcript.zig").Transcript, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try t.apply(parsed.value);
}

fn textTop(h: *Harness, text: []const u8) !f32 {
    return (h.t.findText(text) orelse {
        std.debug.print("missing text: {s}\n", .{text});
        return error.TextMissing;
    }).y;
}

test "a message sent while the turn works sits where it arrived, with later work under it" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try applyFrame(&h.a.transcript,
        \\{"reset":[
        \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic question"}]},
        \\ {"id":"a","role":"assistant","status":"streaming","parts":[{"id":"p0","kind":"text","text":"Synthetic work before the message."}]}
        \\]}
    );
    h.t.settle(1);
    // The engine writes the message at the document's end at once...
    try applyFrame(&h.a.transcript,
        \\{"upsert":[{"after":"a","entry":{"id":"s","role":"user","status":"complete","parts":[{"id":"t0","kind":"text","text":"Synthetic steer"}]}}],"count":3}
    );
    h.t.settle(1);
    // ...and keeps streaming the running reply into the entry before it.
    try applyFrame(&h.a.transcript,
        \\{"upsert":[{"after":"u","entry":{"id":"a","role":"assistant","status":"streaming","parts":[
        \\ {"id":"p0","kind":"text","text":"Synthetic work before the message."},
        \\ {"id":"p1","kind":"text","text":"Synthetic work after the message."}]}}],"count":3}
    );
    h.t.settle(1);
    {
        const before = try textTop(&h, "Synthetic work before the message.");
        const message = try textTop(&h, "Synthetic steer");
        const after = try textTop(&h, "Synthetic work after the message.");
        try testing.expect(before < message);
        try testing.expect(message < after);
        h.snap("steer-mid-turn");
    }
    // The agent takes the message: the reply ends and the next one starts
    // after it. Each piece keeps its place; a split pane draws the same.
    try applyFrame(&h.a.transcript,
        \\{"upsert":[
        \\ {"after":"u","entry":{"id":"a","role":"assistant","status":"complete","durationMs":4000,"parts":[
        \\  {"id":"p0","kind":"text","text":"Synthetic work before the message."},
        \\  {"id":"p1","kind":"text","text":"Synthetic work after the message."}]}},
        \\ {"after":"s","entry":{"id":"b","role":"assistant","status":"streaming","parts":[{"id":"p0","kind":"text","text":"Synthetic reply to the steer."}]}}
        \\],"count":4}
    );
    for ([_]bool{ false, true }) |split| {
        if (split) h.a.splitPane(.horizontal);
        h.t.settle(1);
        const before = try textTop(&h, "Synthetic work before the message.");
        const message = try textTop(&h, "Synthetic steer");
        const after = try textTop(&h, "Synthetic work after the message.");
        const reply = try textTop(&h, "Synthetic reply to the steer.");
        try testing.expect(before < message);
        try testing.expect(message < after);
        try testing.expect(after < reply);
        if (!split) h.snap("steer-taken");
    }
}

fn textParent(h: *Harness, label: []const u8) !ui.Rect {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |text| if (std.mem.eql(u8, text.str, label)) return h.t.ctx.node(node.parent).rect,
        else => {},
    };
    std.debug.print("missing text: {s}\n", .{label});
    return error.TextMissing;
}

const question_options = [_][]const u8{ "Stop here: keep everything else", "Also remove the merged local leftovers", "Remove the merged remote branches too" };

test "an agent's long question keeps its options and buttons inside a split pane" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    // Twelve paragraphs: taller than the window on their own.
    try applyFrame(&h.a.transcript,
        \\{"reset":[
        \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic request"}]},
        \\ {"id":"ask","role":"assistant","status":"complete","parts":[{"kind":"input","id":"r1","requestId":"r1","resolved":false,
        \\  "questions":[{"id":"q1","header":"Cleanup","question":"Synthetic opening line.\n\nThis synthetic paragraph says what was already removed and why each of those removals was safe to make without asking anyone first.\n\nThis synthetic paragraph lists what is left that looks old but needs a decision, because removing it means deleting something that cannot be brought back.\n\nThis synthetic paragraph names the branches that differ from their remote copies and the worktrees that still hold files nobody has committed.\n\nThis synthetic paragraph explains which of them are kept regardless, and how many uncommitted files each one of those still has in it.\n\nThis synthetic paragraph repeats the trade-off between a tidy list of branches and the risk of losing work that only exists in one place.\n\nThis synthetic paragraph describes what the remote would look like after each of the choices offered under this question.\n\nThis synthetic paragraph notes that nothing has been pushed, deleted remotely or rewritten so far, whatever is chosen next.\n\nThis synthetic paragraph says how long each choice would take and what would be reported once it had finished.\n\nThis synthetic paragraph covers the worktrees outside the repository, which were only inspected and never changed.\n\nThis synthetic paragraph is the last piece of background before the question itself is asked.\n\nSynthetic closing line.",
        \\   "options":["Stop here: keep everything else","Also remove the merged local leftovers","Remove the merged remote branches too"]}]}]}
        \\]}
    );
    h.a.splitPane(.horizontal);
    h.a.focusPane(0);
    h.t.settle(1);
    try testing.expect(h.a.wizard != null);
    for ([_]f32{ 780, 560 }) |window_h| {
        h.t.resize(1200, window_h);
        h.t.settle(1);
        if (window_h == 780) h.snap("question-split-pane");
        // The answer's controls are all in the window, under the title bar.
        const submit = try textParent(&h, "Submit");
        const cancel = try textParent(&h, "Stop turn");
        try testing.expect(submit.y + submit.h <= window_h - 16);
        try testing.expect(cancel.y + cancel.h <= window_h - 16);
        var above = submit.y;
        var i = question_options.len;
        while (i > 0) {
            i -= 1;
            const row = try textParent(&h, question_options[i]);
            try testing.expect(row.y >= 40);
            try testing.expect(row.y + row.h <= above);
            above = row.y;
        }
        // The question gives way instead: it starts in view and scrolls to
        // its end, above the options.
        const opening = h.t.findText("Synthetic opening line.") orelse return error.TextMissing;
        try testing.expect(opening.y >= 40 and opening.y + opening.h <= above);
        const before = h.t.findText("Synthetic closing line.") orelse return error.TextMissing;
        try testing.expect(before.y >= above);
        h.t.scroll(opening.x + 8, opening.y + 4, -4000);
        h.t.settle(1);
        const closing = h.t.findText("Synthetic closing line.") orelse return error.TextMissing;
        try testing.expect(closing.y >= 40 and closing.y + closing.h <= above + 0.5);
        h.t.scroll(opening.x + 8, opening.y + 4, 4000);
        h.t.settle(1);
    }
}

test "a question's transcript chip ends inside a narrow pane" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try applyFrame(&h.a.transcript,
        \\{"reset":[
        \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic request"}]},
        \\ {"id":"ask","role":"assistant","status":"complete","parts":[{"kind":"input","id":"r1","requestId":"r1","resolved":false,
        \\  "questions":[{"id":"q1","header":"Cleanup","question":"This synthetic question is long enough to run past the right edge of a narrow split pane if nothing shortens it","options":["Yes","No"]}]}]}
        \\]}
    );
    h.a.splitPane(.horizontal);
    h.a.focusPane(0);
    for ([_]f32{ 1200, 900 }) |window_w| {
        h.t.resize(window_w, 780);
        h.t.settle(1);
        // The bubble is right-aligned in the column the chip is in.
        const bubble = try textParent(&h, "Synthetic request");
        const column_right = bubble.x + bubble.w;
        const chip = try textParent(&h, "Question");
        try testing.expect(chip.x + chip.w <= column_right + 0.5);
        // What it says after the question is whole, or left out.
        if (h.t.findText("Waiting for you")) |waiting| try testing.expect(waiting.x + waiting.w <= chip.x + chip.w - 8 + 0.5);
        if (window_w == 1200) h.snap("question-chip-narrow-pane");
    }
}

test "resolved question leaves the transcript without removing a live question" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try applyFrame(&h.a.transcript,
        \\{"reset":[{"id":"ask","role":"assistant","status":"streaming","parts":[
        \\ {"kind":"input","id":"r1","resolved":true,"questions":[{"id":"q1","question":"Synthetic answered question","options":["Yes","No"]}]},
        \\ {"kind":"input","id":"r2","resolved":false,"questions":[{"id":"q2","question":"Synthetic live question","options":["Yes","No"]}]}]}]}
    );
    h.t.settle(1);
    try testing.expect(!h.t.containsText("Synthetic answered question"));
    try testing.expect(h.t.containsText("Synthetic live question"));
}

const reading_line = "The last market opens on Sunday.";
const reading_draft = "First line\nSecond line\nThird line\nFourth line";
const reading_prefix = blk: {
    var start: []const u8 = "";
    for (0..40) |_| start = start ++ "An earlier stop on the route.\n\n";
    break :blk start ++ reading_line ++
        "\n\nBring a basket.\n\nTake the coastal road.\n\nLook for the blue awning.";
};

fn readingReply(h: *Harness, streaming: bool, text: []const u8) !void {
    const json = try std.json.Stringify.valueAlloc(testing.allocator, .{
        .reset = .{.{
            .id = "answer",
            .role = "assistant",
            .status = if (streaming) @as([]const u8, "streaming") else "complete",
            .parts = .{.{ .id = "p", .kind = "text", .text = text }},
        }},
    }, .{});
    defer testing.allocator.free(json);
    try applyFrame(&h.a.transcript, json);
}

fn readingJump(t: *ui.Tester) !?ui.Rect {
    var found: ?ui.Rect = null;
    for (t.ctx.a11y_items.items) |item| {
        if (item.role != .button or !item.enabled or !std.mem.eql(u8, item.label, "Scroll to bottom")) continue;
        if (found != null) return error.DuplicateJump;
        found = t.ctx.node(item.node_index).rect;
    }
    return found;
}

fn readingPull(h: *Harness, box: u64, y: f32) !void {
    const t = &h.t;
    const viewport = t.ctx.rects.get(box) orelse return error.MissingViewport;
    const x = viewport.x + viewport.w / 2;
    const mid = viewport.y + viewport.h / 2;
    for (0..10) |_| {
        for ([_]ui.ScrollPhase{ .began, .changed, .ended, .momentum, .none }, [_]f32{ -11, -83, 0, -36, -120 }) |phase, dy| {
            t.ctx.input.precise = phase != .none;
            t.ctx.input.scroll_phase = phase;
            t.ctx.scroll_holding = phase == .began or phase == .changed;
            if (dy == 0) t.frame() else t.scroll(x, mid, dy);
            try testing.expectApproxEqAbs(y, try textTop(h, reading_line), 0.1);
            try testing.expectEqual(@as(f32, 0), t.ctx.overscroll.get(box) orelse 0);
            try testing.expect(t.ctx.scroll_follow.get(box) orelse false);
            try testing.expect((try readingJump(t)) == null);
        }
    }
}

test "reading flow growing a draft holds the reading line until a pull or jump in live and completed panes" {
    for ([_]bool{ false, true }) |streaming| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.a.offscreen = false;
        h.a.settings.set(.transcript_compact_mode, false);
        if (!streaming) h.a.splitOpening(.horizontal, "b");
        try readingReply(&h, streaming, reading_prefix);
        h.t.settle(1);
        const box = h.a.view.jump_box;
        const viewport = h.t.ctx.rects.get(box) orelse return error.MissingViewport;
        const x = viewport.x + viewport.w / 2;
        const mid = viewport.y + viewport.h / 2;
        h.t.scroll(x, mid, -10000);
        h.t.advance(1);
        const y = try textTop(&h, reading_line);
        const end = h.t.ctx.scroll_max.get(box).?;
        try testing.expect(end > 500 and h.t.ctx.scroll_follow.get(box).?);
        try testing.expect(y > viewport.y and y < viewport.y + viewport.h);
        const peer_y = if (!streaming) try textTop(&h, "Synthetic question") else 0;
        h.a.composer.set(reading_draft);
        for (0..24) |_| {
            h.t.frame();
            try testing.expectApproxEqAbs(y, try textTop(&h, reading_line), 0.1);
            if (!streaming) try testing.expectApproxEqAbs(peer_y, try textTop(&h, "Synthetic question"), 0.1);
        }
        const grown = h.t.ctx.scroll_max.get(box).?;
        try testing.expect(grown > end + 30);
        const jump = (try readingJump(&h.t)) orelse return error.MissingJump;
        const pill = h.a.view.composer_anchor orelse return error.MissingComposer;
        try testing.expectApproxEqAbs(pill.x + pill.w / 2, jump.x + jump.w / 2, 0.5);
        try testing.expect(jump.y + jump.h <= pill.y - 4);
        if (streaming) {
            h.t.click(jump.x + jump.w / 2, jump.y + jump.h / 2);
        } else h.t.scroll(x, mid, -10000);
        h.t.advance(1);
        const at_end = try textTop(&h, reading_line);
        try testing.expectApproxEqAbs(y - (grown - end), at_end, 0.5);
        try readingPull(&h, box, at_end);
        if (streaming) {
            const addition = "\n\nThe entrance is on the left.";
            const update = try std.json.Stringify.valueAlloc(testing.allocator, .{
                .append = .{.{ .entry = "answer", .part = "p", .text = addition, .len = reading_prefix.len + addition.len }},
            }, .{});
            defer testing.allocator.free(update);
            try applyFrame(&h.a.transcript, update);
            h.t.advance(1);
            const next = try textTop(&h, reading_line);
            try testing.expect(next < at_end - 10);
            try readingPull(&h, box, next);
            try readingReply(&h, false, reading_prefix ++ addition);
            h.t.advance(3);
            try readingPull(&h, box, try textTop(&h, reading_line));
        }
        try testing.expectEqualStrings(reading_draft, h.a.composer.text());
    }
}

test "reading flow clearing a draft follows new lines only for a reader who stayed at the end" {
    for ([_]f32{ 1, 2 }) |scale| {
        var h: Harness = undefined;
        try h.initAtScale(scale);
        defer h.deinit();
        h.a.offscreen = false;
        h.a.settings.set(.transcript_compact_mode, false);
        try readingReply(&h, true, reading_prefix);
        h.t.settle(1);
        const box = h.a.view.jump_box;
        const view = h.t.ctx.rects.get(box).?;
        const x = view.x + view.w / 2;
        const y = view.y + view.h / 2;
        h.t.scroll(x, y, -10000);
        h.t.advance(1);
        const start = try textTop(&h, reading_line);

        for ([_]bool{ false, true }) |read_back| {
            if (read_back) {
                h.t.scroll(x, y, 64);
                h.t.advance(0.3);
            }
            const top = try textTop(&h, reading_line);
            try testing.expectApproxEqAbs(start + @as(f32, if (read_back) 64 else 0), top, 0.5);
            for (0..2) |_| {
                h.a.composer.set("الأحد\nSunday\n日曜日\n🌷");
                h.t.advance(0.3);
                try testing.expectApproxEqAbs(top, try textTop(&h, reading_line), 0.1);
                try testing.expect((try readingJump(&h.t)) != null);
                h.a.composer.clear();
                h.t.advance(0.3);
                try testing.expectApproxEqAbs(top, try textTop(&h, reading_line), 0.1);
                try testing.expectEqual(!read_back, h.t.ctx.scroll_follow.get(box).?);
                try testing.expectEqual(read_back, (try readingJump(&h.t)) != null);
            }
        }
        const addition = "\n\nTake the first bus.";
        const update = try std.json.Stringify.valueAlloc(testing.allocator, .{
            .append = .{.{ .entry = "answer", .part = "p", .text = addition, .len = reading_prefix.len + addition.len }},
        }, .{});
        defer testing.allocator.free(update);
        try applyFrame(&h.a.transcript, update);
        h.t.advance(1);
        try testing.expectApproxEqAbs(start + 64, try textTop(&h, reading_line), 0.5);
        try testing.expect(!h.t.ctx.scroll_follow.get(box).?);
    }
}

test "reading flow rapid numbered replies keep the same trajectory under repeated end pulls" {
    // A model may print many lines between display updates. Compare the same
    // synthetic burst with and without input, including the first and last
    // frames of each glide and a fresh pull after the answer settles.
    var reference: [240]f32 = undefined;
    for ([_]bool{ false, true }) |pull| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.a.offscreen = false;
        const t = &h.t;
        t.dt = 1.0 / 120.0;
        try readingReply(&h, true, reading_prefix);
        t.settle(1);
        const c = &t.ctx;
        const box = h.a.view.jump_box;
        const view = c.rects.get(box).?;
        const x = view.x + view.w / 2;
        const y = view.y + view.h / 2;
        t.scroll(x, y, -10000);
        t.advance(1);
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(testing.allocator);
        try list.appendSlice(testing.allocator, reading_prefix);
        const start = c.scroll.get(box).?;
        var pos = start;
        for (&reference, 0..) |*expected, tick| {
            if (tick < 180 and tick % 9 == 0) {
                const old = list.items.len;
                for (1..4) |j| {
                    try list.print(testing.allocator, "\n\n{d}. Pass the blue tent and look for the last stall selling winter flowers.", .{tick / 3 + j});
                }
                const update = try std.json.Stringify.valueAlloc(testing.allocator, .{
                    .append = .{.{ .entry = "answer", .part = "p", .text = list.items[old..], .len = list.items.len }},
                }, .{});
                defer testing.allocator.free(update);
                try applyFrame(&h.a.transcript, update);
            }
            if (pull and tick % 2 == 0) {
                const phase = ([_]ui.ScrollPhase{ .began, .changed, .changed, .momentum, .none })[(tick / 2) % 5];
                c.input.precise = phase != .none;
                c.input.scroll_phase = phase;
                c.scroll_holding = phase == .began or phase == .changed;
                t.scroll(x, y, -96);
            } else t.frame();
            const next = c.scroll.get(box).?;
            errdefer std.debug.print("burst tick {d} pulling={} at {d} from {d}\n", .{ tick, pull, next, pos });
            try testing.expect(next >= pos - 0.1);
            try testing.expect(c.scroll_follow.get(box).?);
            try testing.expectEqual(@as(f32, 0), c.overscroll.get(box) orelse 0);
            if (pull) try testing.expectApproxEqAbs(expected.*, next, 0.1) else expected.* = next;
            pos = next;
        }
        try testing.expect(pos > start + view.h);
        try testing.expectApproxEqAbs(c.scroll_max.get(box).?, pos, 0.5);
        try readingReply(&h, false, list.items);
        t.advance(3);
        const bottom = c.scroll.get(box).?;
        for (0..10) |_| {
            t.scroll(x, y, -160);
            try testing.expectEqual(bottom, c.scroll.get(box).?);
            try testing.expect((try readingJump(t)) == null);
        }
    }
}

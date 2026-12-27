//! A live turn's content must be on screen, not merely present in the
//! retained node tree. Synthetic replies grow, fold, and replace parts.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

fn apply(a: *App, text: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try a.transcript.apply(parsed.value);
}

fn jumpButton(t: *ui.Tester) ?ui.Rect {
    for (t.ctx.a11y_items.items) |item| {
        if (item.role == .button and item.enabled and std.mem.eql(u8, item.label, "Scroll to bottom"))
            return t.ctx.node(item.node_index).rect;
    }
    return null;
}

fn visible(t: *ui.Tester, text: []const u8) !void {
    const rect = t.findText(text) orelse return error.MissingLiveText;
    if (!(rect.h > 0 and rect.y >= 38 and rect.y + rect.h < t.size.h - 80)) {
        std.debug.print("live text outside transcript: y={d} height={d} window={d}\n", .{ rect.y, rect.h, t.size.h });
        return error.LiveTextOutsideViewport;
    }
}

const Harness = @import("tests_ui_tab_strip.zig").Harness;
const prompt =
    \\{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Hello!"}]}
;
const answer =
    \\{"id":"a","role":"assistant","status":"complete","parts":[{"id":"p","kind":"text","text":"Hey there!"}]}
;
const prompt_reset = "{\"reset\":[" ++ prompt ++ "]}";
const answer_reset = "{\"reset\":[" ++ prompt ++ "," ++ answer ++ "]}";
const answer_delta = "{\"upsert\":[{\"after\":\"u\",\"entry\":" ++ answer ++ "}],\"count\":2}";

fn liveFrame(h: *Harness, text: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try h.a.transcript.applyLive(parsed.value, h.t.time);
    h.t.frame();
}

// A text node can inherit its fade from any enclosing box.
fn textOpacity(t: *ui.Tester, label: []const u8) !f32 {
    const nodes = t.ctx.nodes.items;
    for (nodes, 0..) |node, i| {
        if (node.content != .text or !std.mem.eql(u8, node.content.text.str, label)) continue;
        var alpha: f32 = 1;
        var at: usize = i;
        while (at != std.math.maxInt(u32)) : (at = nodes[at].parent) alpha *= nodes[at].style.opacity;
        return alpha;
    }
    return error.MissingLiveText;
}

// The column and the word can both fade. What reaches the reader is their
// product, including any span that overrides the normal text colour.
fn inkOpacity(t: *ui.Tester, label: []const u8, byte: usize) !f32 {
    const opacity = try textOpacity(t, label);
    for (t.ctx.nodes.items) |node| {
        if (node.content != .text or !std.mem.eql(u8, node.content.text.str, label)) continue;
        const tx = node.content.text;
        const base = tx.style.color orelse t.ctx.theme.text;
        for (tx.spans) |span| {
            if (span.start <= byte and byte < span.end) return opacity * (span.color orelse base).a;
        }
        return opacity * base.a;
    }
    return error.MissingLiveText;
}

test "short reply motion keeps streamed and complete words readable from the first frame" {
    const stream_delta =
        \\{"upsert":[{"after":"u","entry":{"id":"a","role":"assistant","status":"streaming","parts":[{"id":"p","kind":"text","text":"Hey there!"}]}}],"count":2}
    ;
    for ([_]bool{ false, true }) |streaming| for ([_]bool{ false, true }) |reduced| {
        var h: Harness = undefined;
        try h.init(streaming);
        defer h.deinit();
        h.a.offscreen = false;
        h.t.ctx.reduced_motion = reduced;
        try liveFrame(&h, prompt_reset);
        const start = h.t.time;
        try liveFrame(&h, if (streaming) stream_delta else answer_delta);
        try visible(&h.t, "Hey there!");
        var previous = [_]f32{ 0, 0 };
        for ([_]f64{ 0, 24, 48, 72, 96, 120 }) |ms| {
            if (ms != 0) {
                h.t.time = start + ms / 1000;
                h.t.frame();
            }
            for ([_]usize{ 0, "Hey ".len }, 0..) |byte, i| {
                const ink = try inkOpacity(&h.t, "Hey there!", byte);
                if (ms == 0 and !reduced) {
                    if (ink < 0.65) std.debug.print("streaming={} first frame ink={d:.3}\n", .{ streaming, ink });
                    try testing.expect(ink >= 0.65 and ink < 1);
                }
                try testing.expect(ink >= previous[i]);
                if (reduced or ms == 120) try testing.expectEqual(@as(f32, 1), ink);
                previous[i] = ink;
            }
            if (!reduced and ms == 24) try testing.expect(previous[0] > previous[1]);
        }
        // The final upsert of a stream must not start a second fade.
        try liveFrame(&h, answer_delta);
        try testing.expectEqual(@as(f32, 1), try inkOpacity(&h.t, "Hey there!", 0));
        try testing.expectEqual(@as(f32, 1), try inkOpacity(&h.t, "Hey there!", "Hey ".len));
    };
}

test "short reply motion reveals a complete answer once without reflow" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try liveFrame(&h, prompt_reset);
    const started = h.t.time;
    try liveFrame(&h, answer_delta);
    try visible(&h.t, "Hey there!");
    const rect = h.t.findText("Hey there!").?;
    const first = try inkOpacity(&h.t, "Hey there!", 0);
    try testing.expect(first >= 0.65 and first < 1);
    try testing.expect(!h.t.hasText("Copy answer"));
    try testing.expectEqual(@as(f32, 1), try textOpacity(&h.t, "Hello!"));
    try testing.expect(h.t.ctx.animating or (h.t.ctx.frame_in orelse 1) <= h.t.dt);

    try liveFrame(&h, "{\"count\":2}");
    h.t.frame();
    const next = try inkOpacity(&h.t, "Hey there!", 0);
    try testing.expect(next > first and next < 1);
    const veil = @import("veil.zig");
    try testing.expect(veil.actions_start_ms > 0 and veil.actions_fade_ms > 0 and veil.arrival_ms <= 150);
    h.t.time = started + (@as(f64, veil.actions_start_ms) + @as(f64, veil.actions_fade_ms) / 2) / 1000;
    h.t.frame();
    try testing.expectApproxEqAbs(@as(f32, 0.875), try textOpacity(&h.t, "Copy answer"), 0.0001);
    h.t.time = started + 0.15;
    h.t.frame();
    try testing.expect(h.a.transcript.arrival == null);
    try testing.expectEqual(@as(f32, 1), try textOpacity(&h.t, "Copy answer"));
    try testing.expectEqual(rect, h.t.findText("Hey there!").?);
    h.t.time = started + 0.4;
    h.t.frame();
    try testing.expectEqual(@as(f32, 1), try inkOpacity(&h.t, "Hey there!", 0));
    try testing.expectEqual(rect, h.t.findText("Hey there!").?);
    try liveFrame(&h, "{\"count\":2}");
    try testing.expectEqual(@as(f32, 1), try inkOpacity(&h.t, "Hey there!", 0));
}

test "answer copy: short reply motion keeps invisible actions out of the tab order" {
    for ([_]bool{ false, true }) |reduced| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        h.t.ctx.reduced_motion = reduced;
        try liveFrame(&h, prompt_reset);
        const start = h.t.time;
        try liveFrame(&h, answer_delta);
        const rect = h.t.findText("Hey there!") orelse return error.MissingLiveText;
        for ([_]f64{ 0, 0.15, 0.4 }) |elapsed| {
            h.t.time = start + elapsed;
            h.t.frame();
            const alpha = textOpacity(&h.t, "Copy answer") catch 0;
            const shown = reduced or elapsed > 0;
            try testing.expectEqual(shown, alpha > 0);
            const focusable = for (h.t.ctx.a11y_items.items) |item| {
                if (!item.enabled or !std.mem.eql(u8, "Copy answer", item.label)) continue;
                const id = h.t.ctx.node(item.node_index).id;
                break std.mem.indexOfScalar(u64, h.t.ctx.last_focusable_ids.items, id) != null;
            } else false;
            try testing.expectEqual(shown, focusable);
            try testing.expectEqual(rect, h.t.findText("Hey there!").?);
        }
    }
}

test "short reply motion skips history and stops on reset" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try liveFrame(&h, answer_reset);
    try testing.expectEqual(@as(f32, 1), try inkOpacity(&h.t, "Hey there!", 0));
    try testing.expectError(error.Desync, liveFrame(&h,
        \\{"append":[{"entry":"a","part":"p","text":"?","len":99}],"count":2}
    ));
    h.t.frame();
    try testing.expectEqual(@as(f32, 1), try inkOpacity(&h.t, "Hey there!", 0));
    try liveFrame(&h, prompt_reset);
    try liveFrame(&h, answer_delta);
    try testing.expect(try inkOpacity(&h.t, "Hey there!", 0) < 1);
    try liveFrame(&h, answer_reset);
    try testing.expectEqual(@as(f32, 1), try inkOpacity(&h.t, "Hey there!", 0));
}

test "short reply motion reveals the first text in an empty row once" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try liveFrame(&h, prompt_reset);
    try liveFrame(&h,
        \\{"upsert":[{"after":"u","entry":{"id":"a","role":"assistant","status":"streaming","parts":[{"id":"p","kind":"text","text":""}]}}],"count":2}
    );
    try testing.expect(h.a.transcript.arrival == null);
    h.t.time += 1;
    const done =
        \\{"upsert":[{"after":"u","entry":{"id":"a","role":"assistant","status":"complete","parts":[{"id":"p","kind":"text","text":"مرحبا 👋"}]}}],"count":2}
    ;
    try liveFrame(&h, done);
    const first = try inkOpacity(&h.t, "مرحبا 👋", 0);
    try testing.expect(first >= 0.65 and first < 1);
    h.t.time += 0.4;
    try liveFrame(&h, done);
    try testing.expectEqual(@as(f32, 1), try inkOpacity(&h.t, "مرحبا 👋", 0));
    try liveFrame(&h,
        \\{"upsert":[{"after":"a","entry":{"id":"next","role":"user","parts":[{"id":"p","kind":"text","text":"Again?"}]}}],"count":3}
    );
    try liveFrame(&h,
        \\{"remove":["next"],"count":2}
    );
    try testing.expectEqual(@as(f32, 1), try inkOpacity(&h.t, "مرحبا 👋", 0));
}

test "short reply motion respects reduced motion on arrival" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    for ([_]bool{ true, false }) |reduced| {
        h.t.ctx.reduced_motion = reduced;
        try liveFrame(&h, prompt_reset);
        try liveFrame(&h, answer_delta);
        const alpha = try inkOpacity(&h.t, "Hey there!", 0);
        if (reduced) try testing.expectEqual(@as(f32, 1), alpha) else try testing.expect(alpha < 1);
    }
}

test "a short live turn stays visible when its expanded reasoning shrinks to tool rows" {
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.settings.set(.transcript_compact_mode, false);
    a.offscreen = true;
    a.dark = false;
    a.view.sidebar_open = false;
    a.openChat("synthetic", null);
    try apply(&a,
        \\{"reset":[
        \\ {"id":"u1","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic first prompt"}]},
        \\ {"id":"a1","role":"assistant","status":"complete","parts":[{"id":"p","kind":"text","text":"Synthetic first answer"}]},
        \\ {"id":"u2","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic second prompt"}]},
        \\ {"id":"a2","role":"assistant","status":"streaming","parts":[{"id":"thought","kind":"reasoning","text":"Synthetic live thought"},{"id":"answer","kind":"text","text":""}]}]}
    );
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 900, .height = 750, .dark = false });
    defer t.deinit();
    t.settle(1);
    try visible(&t, "Synthetic second prompt");
    if (@import("builtin").os.tag == .macos) {
        try t.clickText("Thought process");
        t.settle(1);
    }
    try visible(&t, "Synthetic live thought");

    // A long live thought moves the viewport to its end. Replacing that
    // entry with short tool rows must clamp the old scroll offset.
    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(testing.allocator);
    try frame.appendSlice(testing.allocator,
        \\{"upsert":[{"after":"u2","entry":{"id":"a2","role":"assistant","status":"streaming","parts":[{"id":"thought","kind":"reasoning","text":"
    );
    for (0..80) |_| try frame.appendSlice(testing.allocator, "A synthetic paragraph of live reasoning.\\n\\n");
    try frame.appendSlice(testing.allocator,
        \\Last synthetic live paragraph"},{"id":"answer","kind":"text","text":""}]}}],"count":4}
    );
    try apply(&a, frame.items);
    t.settle(1);
    try testing.expect(t.containsText("Last synthetic live paragraph"));

    try apply(&a,
        \\{"upsert":[{"after":"u2","entry":{"id":"a2","role":"assistant","status":"streaming","parts":[
        \\ {"id":"read1","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"synthetic-one.zig"}},
        \\ {"id":"read2","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"synthetic-two.zig"}},
        \\ {"id":"read3","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"synthetic-three.zig"}},
        \\ {"id":"answer","kind":"text","text":""}]}}],"count":4}
    );
    t.settle(1);
    try visible(&t, "Synthetic second prompt");
    try visible(&t, "Read 3 files");
    t.advance(2);
    try visible(&t, "Read 3 files");

    try apply(&a,
        \\{"append":[{"entry":"a2","part":"answer","text":"Synthetic final reply","len":21}],"count":4}
    );
    t.settle(1);
    try visible(&t, "Synthetic final reply");
}

test "an unfocused window slows loader redraws and an off-screen spinner schedules none" {
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.dark = true;
    a.view.sidebar_open = false;
    a.openChat("synthetic", null);
    const agents = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"graff","name":"graff","enabled":true}]
    , .{});
    defer agents.deinit();
    try a.harnesses.replace(agents.value);
    const models = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic","label":"Synthetic","maker":"openai"}]
    , .{});
    defer models.deinit();
    try a.models.replace(models.value);
    a.new_harness = try testing.allocator.dupe(u8, "graff");
    a.new_model = try testing.allocator.dupe(u8, "synthetic");
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"synthetic","status":"working","startedAt":"2026-10-03T00:00:00Z","updatedAt":"2026-10-03T00:00:00Z"}]
    , .{});
    defer sessions.deinit();
    try a.sessions.replace(sessions.value);
    var history: std.ArrayList(u8) = .empty;
    defer history.deinit(testing.allocator);
    try history.appendSlice(testing.allocator, "{\"reset\":[");
    for (0..40) |i| {
        if (i > 0) try history.appendSlice(testing.allocator, ",");
        try history.print(testing.allocator, "{{\"id\":\"u{d}\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Synthetic prompt {d}\"}}]}}", .{ i, i });
    }
    try history.appendSlice(testing.allocator, ",{\"id\":\"live\",\"role\":\"assistant\",\"status\":\"streaming\",\"parts\":[]}]}");
    try apply(&a, history.items);
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 900, .height = 420, .dark = true });
    defer t.deinit();
    // Measure the loader, not a focused composer caret or the initial
    // anchor's delayed overlay-scrollbar fade. `settle` does not advance
    // through an idle delayed timer, so explicitly let that hold expire.
    t.ctx.focus = 0;
    t.advance(2);
    t.frame();
    const focused = t.ctx.frame_in orelse return error.LoaderNotScheduled;
    try testing.expectApproxEqAbs(@as(f32, 0.5), focused, 0.001);

    t.ctx.input.window_active = false;
    t.frame();
    const unfocused = t.ctx.frame_in orelse return error.BackgroundLoaderNotScheduled;
    try testing.expectApproxEqAbs(focused * @import("view_kit.zig").background_tick_divisor, unfocused, 0.001);

    // Leave the working trailer below the window. GPUI never mounts that
    // row; Nano must not keep redrawing a spinner the reader cannot see.
    const box = for (t.ctx.nodes.items) |n| {
        if (n.style.scroll and n.rect.h > 200) break n.id;
    } else return error.NoTranscriptScroll;
    try t.ctx.scroll.put(t.ctx.gpa, box, 0);
    try t.ctx.scroll_follow.put(t.ctx.gpa, box, false);
    // The frame that applies the scroll still sees the previous on-screen
    // rect. The next one must not paint or schedule the hidden loader.
    t.frame();
    t.frame();
    if (t.containsText("Working out the next step")) {
        var on_screen = false;
        for (t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (std.mem.indexOf(u8, tx.str, "Working out the next step") != null and n.rect.y + n.rect.h > 0 and n.rect.y < t.size.h) {
                on_screen = true;
            },
            else => {},
        };
        if (on_screen) return error.TrailerStillVisible;
    }
    // The overlay scrollbar lingers after the jump. Once that fade is gone,
    // an off-screen working trailer must not keep a loader tick alive.
    t.advance(1.7);
    try testing.expect(t.ctx.frame_in == null);
}

test "a short chat has no rail dash, and scrolling away offers jump to bottom" {
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.dark = true;
    a.view.sidebar_open = false;
    a.openChat("synthetic", null);
    try apply(&a,
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic short prompt"}]}]}
    );
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1100, .height = 800, .dark = true });
    defer t.deinit();
    t.frame();
    try testing.expect(jumpButton(&t) == null);
    // The rail's tick is a 12-point dash. A chat that fits must not draw one
    // in the empty band above the prompt.
    for (t.ctx.nodes.items) |n| if (n.content == .none and n.rect.h <= 2 and n.rect.w >= 12 and n.rect.w <= 20 and n.rect.x < 80) {
        return error.RailDashInShortChat;
    };

    var history: std.ArrayList(u8) = .empty;
    defer history.deinit(testing.allocator);
    try history.appendSlice(testing.allocator, "{\"reset\":[");
    for (0..30) |i| {
        if (i > 0) try history.appendSlice(testing.allocator, ",");
        try history.print(testing.allocator, "{{\"id\":\"u{d}\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Synthetic prompt {d}\"}}]}}", .{ i, i });
    }
    try history.appendSlice(testing.allocator, "]}");
    try apply(&a, history.items);
    t.frame();
    const box = for (t.ctx.nodes.items) |n| {
        if (n.style.scroll and n.rect.h > 200) break n.id;
    } else return error.NoTranscriptScroll;
    const end = t.ctx.scroll_max.get(box) orelse return error.NoTranscriptScroll;
    try testing.expect(end > 40);
    // A small scroll away from the end should be enough to show the action.
    try t.ctx.scroll.put(t.ctx.gpa, box, end - 40);
    try t.ctx.scroll_follow.put(t.ctx.gpa, box, false);
    t.frame();
    t.frame();
    const pill = jumpButton(&t) orelse return error.NoJumpPill;
    t.click(pill.x + pill.w / 2, pill.y + pill.h / 2);
    t.frame();
    try testing.expect(jumpButton(&t) == null);
    try testing.expect(t.ctx.scroll_follow.get(box) orelse false);
}

test "transcript scrollbar thumb drags to either end without selecting chat text" {
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.view.sidebar_open = false;
    a.openChat("synthetic", null);
    var history: std.ArrayList(u8) = .empty;
    defer history.deinit(testing.allocator);
    try history.appendSlice(testing.allocator, "{\"reset\":[");
    for (0..40) |i| {
        if (i > 0) try history.appendSlice(testing.allocator, ",");
        try history.print(testing.allocator, "{{\"id\":\"a{d}\",\"role\":\"assistant\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Synthetic reply {d}\"}}]}}", .{ i, i });
    }
    try history.appendSlice(testing.allocator, "]}");
    try apply(&a, history.items);

    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 900, .height = 500 });
    defer t.deinit();
    t.settle(0.5);
    const box = a.view.jump_box;
    const view = t.ctx.rects.get(box) orelse return error.NoTranscriptScroll;
    const end = t.ctx.scroll_max.get(box) orelse return error.NoTranscriptScroll;
    try testing.expect(end > 300);
    const center_x = view.x + view.w / 2;
    t.scroll(center_x, view.y + view.h / 2, 150);
    const thumb = (t.ctx.scrollbars.get(box) orelse return error.NoTranscriptThumb).thumb_hit orelse return error.NoTranscriptThumb;
    t.down(thumb.x + thumb.w / 2, thumb.y + thumb.h / 2);
    t.move(center_x, view.y + 1);
    try testing.expectApproxEqAbs(@as(f32, 0), t.ctx.scroll.get(box).?, 0.01);
    try testing.expect(!(t.ctx.scroll_follow.get(box) orelse true));
    t.move(center_x, view.y + view.h - 1);
    t.up();
    try testing.expectApproxEqAbs(t.ctx.scroll_max.get(box).?, t.ctx.scroll.get(box).?, 0.01);
    try testing.expect(t.ctx.scroll_follow.get(box) orelse false);
    try testing.expect(!t.ctx.selection.dragging and t.ctx.selection.text.items.len == 0);
}

test "live streaming reply dissolves incoming words with a 120Hz veil and balances unclosed markdown" {
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    // Live window (`offscreen = false`) activates the 120Hz streaming veil and inline balancer.
    a.offscreen = false;
    a.dark = true;
    a.view.sidebar_open = false;
    a.openChat("synthetic-live", null);
    try apply(&a,
        \\{"reset":[
        \\ {"id":"u1","role":"user","parts":[{"id":"p","kind":"text","text":"Explain the architecture"}]},
        \\ {"id":"a1","role":"assistant","status":"streaming","parts":[{"id":"ans","kind":"text","text":"1. **Initial MVP"}]}]}
    );
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 900, .height = 600, .dark = true });
    defer t.deinit();
    t.frame();

    // Unclosed `**Initial MVP` is auto-balanced on the active streaming line so
    // "Initial MVP" renders without literal `**` markers.
    try testing.expect(t.containsText("Initial MVP"));
    try testing.expect(!t.containsText("**Initial MVP"));
    const part_id = @import("tool_ui_state.zig").key("synthetic-live", "a1", "ans");
    try testing.expect(a.view.tool_ui.veils.isFading(part_id));
    const wake = t.ctx.frame_in orelse return error.VeilFrameNotScheduled;
    try testing.expect(wake <= 1.0 / 120.0 + 0.001);

    // Advance past the fade duration: the veil settles and stops requesting 120Hz frames.
    t.advance(0.6);
    t.frame();
    try testing.expect(!a.view.tool_ui.veils.isFading(part_id));
}

test "live streaming reply matches short-answer timing without resetting visible words" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var veil: @import("veil.zig").ElemVeil = .{};
    defer veil.deinit(testing.allocator);
    const a = arena.allocator();
    const gpa = testing.allocator;
    const first = veil.advance(gpa, a, "Hello ", 0)[0].alpha;
    try testing.expect(first >= 0.65 and first < 1);
    const midpoint = @as(f64, @import("veil.zig").word_fade_ms) / 2;
    const half = veil.advance(gpa, a, "Hello ", midpoint);
    try testing.expectApproxEqAbs(first + (1 - first) * 0.875, half[0].alpha, 0.001);
    const text = "Hello there, this longer burst should not flash the first word.";
    const burst = veil.advance(gpa, a, text, midpoint);
    try testing.expectApproxEqAbs(half[0].alpha, burst[0].alpha, 0.001);
    try testing.expectEqual(@as(usize, 0), veil.advance(gpa, a, text, midpoint + 120).len);
}

test "live streaming reply never dims a word as earlier words finish fading" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var veil: @import("veil.zig").ElemVeil = .{};
    defer veil.deinit(testing.allocator);

    // Follow the same word at 120 Hz, including the frame on which the
    // first word settles and the number of active fades drops.
    const burst = "one two three";
    var previous: f32 = 0;
    for (0..61) |frame| {
        const ms = @as(f64, @floatFromInt(frame)) * 1000 / 120;
        const spans = veil.advance(testing.allocator, arena.allocator(), burst, ms);
        const alpha: f32 = for (spans) |span| {
            if (span.end == burst.len) break span.alpha;
        } else 1;
        if (frame == 0) try testing.expect(alpha >= 0.65 and alpha < 1);
        if (alpha < previous) std.debug.print("word opacity at {d:.2} ms fell from {d:.4} to {d:.4}\n", .{ ms, previous, alpha });
        try testing.expect(alpha >= previous);
        previous = alpha;
    }
    try testing.expectEqual(@as(f32, 1), previous);
    try testing.expect(!veil.isFading());
}

test "current reply stays near the top instead of following growing work to the bottom" {
    @import("theme.zig").registerFonts();
    for ([_]usize{ 0, 24 }) |history_count| {
        var a: App = .init(testing.allocator, testing.io, 1);
        defer a.deinit();
        a.offscreen = true;
        a.dark = false;
        a.view.sidebar_open = false;
        a.settings.set(.transcript_compact_mode, false);
        a.openChat("synthetic-top", null);
        var frame: std.ArrayList(u8) = .empty;
        defer frame.deinit(testing.allocator);
        try frame.appendSlice(testing.allocator, "{\"reset\":[");
        for (0..history_count) |i| try frame.print(testing.allocator, "{{\"id\":\"old-{d}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"An earlier completed reply.\"}}]}},", .{i});
        try frame.appendSlice(testing.allocator,
            \\{"id":"prompt","role":"user","parts":[{"id":"p","kind":"text","text":"Inspect this synthetic turn"}]},
            \\{"id":"reply","role":"assistant","status":"streaming","parts":[{"id":"p","kind":"text","text":"Current reply begins here"}]}]}
        );
        try apply(&a, frame.items);
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 900, .height = 750, .dark = false });
        defer t.deinit();
        t.settle(1);
        if (std.c.getenv("NANO_TURN_SNAP_DIR")) |dir| {
            var path: [1024]u8 = undefined;
            try t.screenshot(try std.fmt.bufPrint(&path, "{s}/reply-start-{d}.png", .{ std.mem.span(dir), history_count }));
        }
        const start = t.findText("Current reply begins here") orelse return error.MissingReplyStart;
        try testing.expect(start.y >= 38 and start.y < 200);
        const box = a.view.jump_box;
        try testing.expect(!(t.ctx.scroll_follow.get(box) orelse true));
        frame.clearRetainingCapacity();
        try frame.appendSlice(testing.allocator,
            \\{"append":[{"entry":"reply","part":"p","text":"
        );
        for (0..50) |_| try frame.appendSlice(testing.allocator, "\\n\\nMore synthetic work arriving below the current reply.");
        const grown_len = "Current reply begins here".len + 50 * "\n\nMore synthetic work arriving below the current reply.".len;
        try frame.print(testing.allocator, "\",\"len\":{d}}}]}}", .{grown_len});
        try apply(&a, frame.items);
        t.settle(1);
        try testing.expectApproxEqAbs(start.y, t.findText("Current reply begins here").?.y, 1);
        try testing.expect(!(t.ctx.scroll_follow.get(box) orelse true));
        if (std.c.getenv("NANO_TURN_SNAP_DIR")) |dir| {
            var path: [1024]u8 = undefined;
            try t.screenshot(try std.fmt.bufPrint(&path, "{s}/reply-top-{d}.png", .{ std.mem.span(dir), history_count }));
        }
        // The reader can still explicitly request bottom-follow.
        t.frame();
        const pill = jumpButton(&t) orelse return error.MissingBottomChoice;
        t.click(pill.x + pill.w / 2, pill.y + pill.h / 2);
        t.settle(1);
        try testing.expect(t.ctx.scroll_follow.get(box) orelse false);
        t.scroll(450, 300, 100);
        t.settle(0.2);
        const manual = t.ctx.scroll.get(box).?;
        try testing.expect(!(t.ctx.scroll_follow.get(box) orelse true));
        frame.clearRetainingCapacity();
        try frame.print(
            testing.allocator,
            "{{\"append\":[{{\"entry\":\"reply\",\"part\":\"p\",\"text\":\"\\n\\nOne more update must not reclaim the reader's scroll.\",\"len\":{d}}}]}}",
            .{grown_len + "\n\nOne more update must not reclaim the reader's scroll.".len},
        );
        try apply(&a, frame.items);
        t.settle(0.2);
        try testing.expectApproxEqAbs(manual, t.ctx.scroll.get(box).?, 0.1);
    }
}

/// Appends `lines` synthetic paragraphs to the live reply's text part,
/// whose text is `len.*` bytes long before and after.
fn grow(a: *App, len: *usize, lines: usize) !void {
    const line = "\\n\\nAnother synthetic line of the streaming reply.";
    const line_len = "\n\nAnother synthetic line of the streaming reply.".len;
    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(testing.allocator);
    try frame.appendSlice(testing.allocator,
        \\{"append":[{"entry":"reply","part":"p","text":"
    );
    for (0..lines) |_| try frame.appendSlice(testing.allocator, line);
    len.* += lines * line_len;
    try frame.print(testing.allocator, "\",\"len\":{d}}}]}}", .{len.*});
    try apply(a, frame.items);
}

test "following a streaming reply never offers Scroll to bottom; scrolling away does" {
    // `NANO_SCROLL_PILL_SNAP_DIR=dir` saves what each case looks like.
    const dir: ?[]const u8 = if (std.c.getenv("NANO_SCROLL_PILL_SNAP_DIR")) |d| std.mem.span(d) else null;
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |full_screen| try followStream(dark, full_screen, dir);
}

/// Saves the frame as `<dir>/<name>-<light|dark>-<window|fullscreen>.png`.
fn snapCase(t: *ui.Tester, dir: ?[]const u8, name: []const u8, dark: bool, full_screen: bool) !void {
    const d = dir orelse return;
    var path: [1024]u8 = undefined;
    try t.screenshot(try std.fmt.bufPrint(&path, "{s}/{s}-{s}-{s}.png", .{ d, name, if (dark) "dark" else "light", if (full_screen) "fullscreen" else "window" }));
}

fn followStream(dark: bool, full_screen: bool, dir: ?[]const u8) !void {
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    // A live window: the followed end glides to new content (`glide_salt`).
    a.offscreen = false;
    a.dark = dark;
    a.view.sidebar_open = false;
    a.settings.set(.transcript_compact_mode, false);
    a.openChat("synthetic-follow", null);
    try apply(&a,
        \\{"reset":[
        \\ {"id":"prompt","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic prompt to follow"}]},
        \\ {"id":"reply","role":"assistant","status":"streaming","parts":[{"id":"p","kind":"text","text":"Synthetic reply begins"}]}]}
    );
    var len: usize = "Synthetic reply begins".len;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 900, .height = 750, .dark = dark });
    defer t.deinit();
    if (full_screen) a.applyFullScreenState(true);
    t.settle(1);
    try grow(&a, &len, 40);
    t.settle(1);
    const box = a.view.jump_box;

    // The reader asks to follow the end.
    const offer = jumpButton(&t) orelse return error.MissingBottomChoice;
    t.click(offer.x + offer.w / 2, offer.y + offer.h / 2);
    t.settle(1);
    try testing.expect(t.ctx.scroll_follow.get(box) orelse false);
    try testing.expectApproxEqAbs(t.ctx.scroll_max.get(box).?, t.ctx.scroll.get(box).?, 0.1);

    // Following: each chunk lands below the end before the view glides to
    // it. That is not scrolled away, so the chip never shows.
    for (0..24) |chunk| {
        try grow(&a, &len, 1 + chunk % 3);
        for (0..3) |f| {
            t.frame();
            // The frame after a chunk lays out is the first to draw its
            // distance from the end.
            if (chunk == 0 and f == 1) try snapCase(&t, dir, "following", dark, full_screen);
            try testing.expect(t.ctx.scroll_follow.get(box) orelse false);
            if (jumpButton(&t) != null) {
                std.debug.print("chip shown while following: chunk {d} frame {d}, {d} from the end\n", .{ chunk, f, a.view.jump_distance });
                return error.ChipWhileFollowing;
            }
        }
    }

    // Scrolled away from the newest content: the chip shows and stays as
    // the reply keeps growing below.
    t.scroll(450, 300, 300);
    t.frame();
    try testing.expect(!(t.ctx.scroll_follow.get(box) orelse true));
    try testing.expect(jumpButton(&t) != null);
    for (0..6) |_| {
        try grow(&a, &len, 1);
        t.frame();
        try testing.expect(jumpButton(&t) != null);
    }
    try snapCase(&t, dir, "away", dark, full_screen);

    // Back at the bottom by hand: following again, and the chip goes.
    t.scroll(450, 300, -100_000);
    t.frame();
    try testing.expect(t.ctx.scroll_follow.get(box) orelse false);
    for (0..12) |_| {
        try grow(&a, &len, 2);
        for (0..2) |_| {
            t.frame();
            try testing.expect(jumpButton(&t) == null);
        }
    }
}

test "build.zig keeps src/main.zig as the single root module so std and nanoui never split across optimize modes" {
    const build_src = try std.Io.Dir.cwd().readFileAlloc(testing.io, "build.zig", testing.allocator, .limited(1 << 16));
    defer testing.allocator.free(build_src);
    try testing.expect(std.mem.indexOf(u8, build_src, ".root_source_file = b.path(\"src/main.zig\")") != null);
    try testing.expect(std.mem.indexOf(u8, build_src, "entry.zig") == null);
    _ = @import("main.zig");
}

test "short reply motion shares streamed word readability with iOS" {
    const Sample = struct { elapsedMs: f64, minimumAlpha: f32 };
    const Arrival = struct { word: []const u8, samples: []const Sample };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const path = try std.fs.path.join(alloc, &.{ @import("parity_options").vectors_dir, "chat-arrival.json" });
    const data = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, alloc, .limited(1 << 20));
    const arrival = try std.json.parseFromSliceLeaky(Arrival, alloc, data, .{});
    var veil: @import("veil.zig").ElemVeil = .{};
    defer veil.deinit(testing.allocator);
    var previous: f32 = 0;
    for (arrival.samples) |sample| {
        const spans = veil.advance(testing.allocator, alloc, arrival.word, sample.elapsedMs);
        // Settled text has no paint override, so it uses the full foreground color.
        var alpha: f32 = 1;
        if (spans.len != 0) {
            try testing.expectEqual(@as(usize, 1), spans.len);
            try testing.expectEqual(@as(usize, 0), spans[0].start);
            try testing.expectEqual(arrival.word.len, spans[0].end);
            alpha = spans[0].alpha;
        }
        try testing.expect(alpha >= @max(previous, sample.minimumAlpha) and alpha <= 1);
        if (sample.elapsedMs == 0) try testing.expect(alpha < 1);
        if (sample.minimumAlpha == 1) try testing.expect(!veil.isFading());
        previous = alpha;
    }
}

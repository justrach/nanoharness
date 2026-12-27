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

    const Turn = struct { status: []const u8 = "streaming", history: usize = 0, earlier: ?[]const u8 = null, user: []const u8 = "u", paragraphs: usize = 0, early_plan: bool = false, tail: []const u8 = "" };

    /// A turn of narration and six reads, then an answer of `paragraphs`
    /// more paragraphs, after `history` earlier replies. `earlier`: and
    /// after another turn of that status, `user` being this one's message.
    fn turn(h: *Harness, o: Turn) !void {
        const ar = h.arena.allocator();
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(ar, "{\"reset\":[");
        for (0..o.history) |i| try out.print(ar, "{{\"id\":\"old-{d}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"An earlier synthetic reply.\"}}]}},", .{i});
        if (o.earlier) |now| try out.print(ar, "{{\"id\":\"u0\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Tidy the synthetic notes\"}}]}},{{\"id\":\"a0\",\"role\":\"assistant\",\"status\":\"{s}\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"An earlier synthetic answer.\"}}]}},", .{now});
        try out.print(ar, "{{\"id\":\"{s}\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Tidy the synthetic notes\"}}]}},{{\"id\":\"a\",\"role\":\"assistant\",\"status\":\"{s}\",\"durationMs\":65000,\"parts\":[{{\"id\":\"n\",\"kind\":\"text\",\"text\":\"{s}\"}}", .{ o.user, o.status, first_step });
        if (o.early_plan) try out.appendSlice(ar,
            \\,{"id":"initial-plan","kind":"tool","resolved":true,"call":{"kind":"todo","items":[{"text":"Read the notes","done":false}]}}
        );
        for (0..6) |i| try out.print(ar, ",{{\"id\":\"r{d}\",\"kind\":\"tool\",\"resolved\":true,\"call\":{{\"kind\":\"readFile\",\"path\":\"notes/synthetic-{d}.md\"}}}}", .{ i, i });
        try out.print(ar, ",{{\"id\":\"t\",\"kind\":\"text\",\"text\":\"{s}", .{first_words});
        for (1..o.paragraphs + 1) |i| try out.print(ar, "\\n\\nParagraph {d} of the synthetic answer.", .{i});
        try out.print(ar, "\"}}{s}]}}]}}", .{o.tail});
        try h.apply(out.items);
    }

    const Steered = struct { status: []const u8 = "streaming", history: usize = 0, before: usize = 4, paragraphs: usize = 0, rest: usize = 0, plan: bool = false, thinks: bool = false };

    /// A turn of narration and `before` reads that a message arrived in;
    /// with `rest`, that many reads after it, a checklist (`plan`) and the
    /// answer. `thinks`: it began with a thought rather than words.
    fn steered(h: *Harness, o: Steered) !void {
        const ar = h.arena.allocator();
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(ar, "{\"reset\":[");
        for (0..o.history) |i| try out.print(ar, "{{\"id\":\"old-{d}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"An earlier synthetic reply.\"}}]}},", .{i});
        try out.print(ar, "{{\"id\":\"u\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Tidy the synthetic notes\"}}]}},{{\"id\":\"a\",\"role\":\"assistant\",\"status\":\"{s}\",\"durationMs\":65000,\"parts\":[{{\"id\":\"n\",\"kind\":\"{s}\",\"text\":\"{s}\"}}", .{ o.status, if (o.thinks) "reasoning" else "text", first_step });
        for (0..o.before + o.rest) |i| try out.print(ar, ",{{\"id\":\"r{d}\",\"kind\":\"tool\",\"resolved\":true,\"call\":{{\"kind\":\"readFile\",\"path\":\"notes/synthetic-{d}.md\"}}}}", .{ i, i });
        if (o.plan) try out.appendSlice(ar, ",{\"id\":\"plan\",\"kind\":\"tool\",\"resolved\":true,\"call\":{\"kind\":\"todo\",\"items\":[{\"text\":\"Read the synthetic notes\",\"done\":true}]}}");
        if (o.rest > 0) {
            try out.print(ar, ",{{\"id\":\"t\",\"kind\":\"text\",\"text\":\"{s}", .{first_words});
            for (1..o.paragraphs + 1) |i| try out.print(ar, "\\n\\nParagraph {d} of the synthetic answer.", .{i});
            try out.appendSlice(ar, "\"}");
        }
        try out.appendSlice(ar, "]},{\"id\":\"q\",\"role\":\"user\",\"parts\":[{\"id\":\"p\",\"kind\":\"text\",\"text\":\"And the synthetic index\"}]}]}");
        try h.apply(out.items);
    }

    /// The whole of a chat of 24 questions, then the message `id`, and its
    /// answer when that has a status.
    fn long(h: *Harness, id: ?[]const u8, answer: []const u8) !void {
        const ar = h.arena.allocator();
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(ar, "{\"reset\":[");
        for (0..24) |i| try out.print(ar, "{s}{{\"id\":\"asked-{d}\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Old question {d}\"}}]}},{{\"id\":\"old-{d}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"An earlier synthetic reply.\"}}]}}", .{ if (i > 0) "," else "", i, i, i });
        if (id) |x| try out.print(ar, ",{{\"id\":\"{s}\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"An early synthetic note\"}}]}}", .{x});
        if (answer.len > 0) try out.print(ar, ",{{\"id\":\"next\",\"role\":\"assistant\",\"status\":\"{s}\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"The first words of the next answer.\"}}]}}", .{answer});
        try out.appendSlice(ar, "]}");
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

    /// How many texts on screen have `text` in them.
    fn times(h: *Harness, text: []const u8) usize {
        var n: usize = 0;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| n += @intFromBool(std.mem.indexOf(u8, tx.str, text) != null),
            else => {},
        };
        return n;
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

    /// The arrow that folds a turn's steps, in the line just over `text`.
    fn arrowOver(h: *Harness, text: []const u8) !bool {
        const under = try h.y(text);
        for (h.t.ctx.nodes.items) |n| if (n.content == .image and n.rect.w == 14 and n.rect.y < under and n.rect.y > under - 60) return true;
        return false;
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

fn liveSplitWork(h: *Harness, t: *@import("transcript.zig").Transcript, name: []const u8, commands: usize) !void {
    const ar = h.arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(ar, "{\"reset\":[");
    for (0..12) |i| try out.print(ar, "{{\"id\":\"prev-{d}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"A synthetic reply.\"}}]}},", .{i});
    try out.appendSlice(ar,
        \\{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Check these notes"}]},
        \\{"id":"a","role":"assistant","status":"streaming","parts":[{"id":"n","kind":"text","text":"I’ll compare the notes to the local index."}
    );
    for (0..commands) |i| try out.print(ar, ",{{\"id\":\"r{d}\",\"kind\":\"tool\",\"resolved\":true,\"call\":{{\"kind\":\"exec\",\"command\":\"inspect-{s}-{d} --with-files notes/spring/notes.md notes/summer/notes.md\"}}}}", .{ i, name, i });
    try out.appendSlice(ar, "]}]}");
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, out.items, .{});
    defer parsed.deinit();
    try t.apply(parsed.value);
}

test "ux run: narrow split tool rows follow one line at a time under repeated downward gestures" {
    var h: Harness = undefined;
    try h.init(.{ .width = 904, .height = 680 });
    defer h.deinit();
    h.a.offscreen = false;
    try connect(&h);
    try h.list(&h.a.sessions,
        \\[{"chatId":"chat","status":"working"},{"chatId":"copy","status":"working"}]
    );
    for (h.a.sessions.items) |*s| {
        s.updated_ms = h.a.nowMs();
        s.started_ms = h.a.nowMs();
    }
    try liveSplitWork(&h, &h.a.transcript, "left", 7);
    h.t.settle(1);
    h.a.splitOpening(.horizontal, "copy");
    try liveSplitWork(&h, &h.a.transcript, "right", 7);
    h.t.settle(1);
    // The composer takes room back from a pane that was briefly taller.
    // The blank padding that holds a turn in place isn't more work to read.
    h.a.focusPane(0);
    h.t.settle(1);
    h.t.dt = 1.0 / 120.0;
    h.t.scroll(680, 300, -9000);
    h.t.scroll(220, 300, -9000);
    h.t.advance(1);
    const box = h.a.view.jump_box;
    const c = &h.t.ctx;
    var left = try h.y("inspect-left-5");
    var right = try h.y("inspect-right-5");
    const last_row = try h.y("inspect-left-6");
    const peer_start = right;
    var peak: f32 = 0;
    var peer_peak: f32 = 0;
    var reverse: f32 = 0;
    var followed = c.scroll_follow.get(box).?;
    var still: f32 = 0;
    // Repeated short pulls, initially at rest, then while both agents
    // append a command. Keep tracing after the last fling has stopped.
    for (0..160) |i| {
        if (i == 40 or i == 84 or i == 120) {
            const count: usize = if (i == 40) 8 else if (i == 84) 9 else 10;
            try liveSplitWork(&h, &h.a.transcript, "left", count);
            try liveSplitWork(&h, &h.a.peer("copy").?.transcript, "right", count);
        }
        const frame = c.frame;
        if (i % 3 == 0 and i < 144) {
            c.input.precise = true;
            c.input.scroll_phase = switch (i % 24) {
                0 => .began,
                15 => .ended,
                18, 21 => .momentum,
                else => .changed,
            };
            c.scroll_holding = i % 24 < 15;
            h.t.scroll(220, 300, -8);
        }
        if (c.frame == frame) h.t.frame();
        const y = try h.y("inspect-left-5");
        const z = try h.y("inspect-right-5");
        followed = followed and c.scroll_follow.get(box).?;
        if (i < 40) still = @max(still, @abs((try h.y("inspect-left-6")) - last_row));
        peak = @max(peak, @abs(y - left));
        peer_peak = @max(peer_peak, @abs(z - right));
        reverse += @max(0, y - left);
        left = y;
        right = z;
    }
    errdefer std.debug.print("split follow={any}, drift={d}, reverse={d}, peak={d}, peer peak={d}\n", .{ followed, still, reverse, peak, peer_peak });
    try testing.expect(followed);
    try testing.expect(still <= 1 and reverse <= 1);
    // A 39-point row should glide over several frames in either pane.
    try testing.expect(peak <= 10 and peer_peak <= 10);
    try testing.expectApproxEqAbs(last_row, try h.y("inspect-left-9"), 1);
    try testing.expect(peer_start - right > 30);
}

test "ux run: narrow draft wraps and clears without scrolling into space below the finished answer" {
    _ = try simulateDraft(.{ .height = 680 }, .reading, null);
    const natural = try simulateDraft(.{}, .natural, null);
    _ = try simulateDraft(.{}, .pulling, &natural);
}

const DraftScenario = struct {
    width: f32 = 330,
    height: f32 = 800,
    hz: f32 = 120,
    chunk: usize = 1,
    missed_frames: bool = false,
};
const DraftMotion = enum { reading, natural, pulling, light, wheel, fling, after_idle };
const DraftTrace = struct {
    y: [320]f32 = undefined,
    gap: f32 = 0,
    peak: f32 = 0,
    reverse: f32 = 0,
    deviation: f32 = 0,
};

test "ux run: narrow draft stays on the same trajectory across input and display rates" {
    // Changing the frame interval and chunk boundaries exercises coincidences
    // between tool folds, text wrapping, the composer and the user's wheel.
    for ([_]DraftScenario{
        .{ .hz = 60, .height = 680 },
        .{ .hz = 90, .width = 380, .chunk = 3 },
        .{ .hz = 120, .width = 447, .height = 680, .chunk = 5 },
        .{ .hz = 120, .missed_frames = true },
    }) |scenario| {
        const natural = try simulateDraft(scenario, .natural, null);
        for ([_]DraftMotion{ .light, .wheel, .fling }) |mode| {
            _ = try simulateDraft(scenario, mode, &natural);
        }
    }
}

/// Replay the same data with and without input. Track a particular line
/// in screen coordinates. Offsets alone hide jumps when rows above fold.
fn simulateDraft(scenario: DraftScenario, mode: DraftMotion, reference: ?*const DraftTrace) !DraftTrace {
    var trace: DraftTrace = .{};
    errdefer std.debug.print("draft {any} {s} peak={d} reverse={d} gap={d} deviation={d}\n", .{ scenario, @tagName(mode), trace.peak, trace.reverse, trace.gap, trace.deviation });
    var h: Harness = undefined;
    try h.init(.{ .width = scenario.width * 2 + 10, .height = scenario.height });
    defer h.deinit();
    h.a.offscreen = false;
    try connect(&h);
    try h.status("chat", "working");
    const prefix =
        \\,{"id":"r7","kind":"tool","resolved":true,"call":{"kind":"exec","command":"check --dry-run notes/spring/notes.md notes/summer/notes.md notes/autumn/notes.md"}}
        \\,{"id":"r8","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"notes/index.md"}}
        \\,{"id":"next","kind":"text","text":"Checking `spring-index` with `season_override=autumn` and `season_override=winter` in the local catalog. Every file has an identifier like `spring-notes-archive-a4435235166481d108565eb1c` to match. Waiting for the synthetic result to arrive.
    ;
    const suffix = "\"}";
    const extra = " Here are the results for `spring-notes-archive-a4435235166481d108565eb1c-continued` in spring.";
    try h.turn(.{ .history = 8, .paragraphs = 16, .tail = prefix ++ suffix });
    h.t.settle(1);
    h.a.splitOpening(.horizontal, "copy");
    try liveSplitWork(&h, &h.a.transcript, "right", 7);
    h.t.settle(1);
    h.a.focusPane(0);
    h.a.view.focus_composer = true;
    h.t.settle(1);
    h.t.dt = 1.0 / scenario.hz;
    h.t.scroll(160, 300, -9000);
    h.t.advance(1);
    if (mode == .reading) {
        h.t.scroll(160, 300, 190);
        h.t.advance(1);
    }
    const box = h.a.view.jump_box;
    const c = &h.t.ctx;
    const label = "Checking";
    var last = try h.y(label);
    const start = last;
    const initial_h = c.rects.get(box).?.h;
    try testing.expectApproxEqAbs(scenario.width, c.rects.get(box).?.w, 1);
    const draft = "Check the totals for each season. Include a short list of notes in the final report.";
    var min_h = initial_h;
    // Stream through an inline code span as the draft grows to three
    // lines then clears. Keep pulling through the fold and let it settle.
    const finish = 202;
    for (0..trace.y.len) |i| {
        h.t.dt = (if (scenario.missed_frames and i % 13 == 0) @as(f32, 3) else 1) / scenario.hz;
        const n = if (i < 110) @min(i, draft.len) else draft.len -| (i - 110);
        h.a.composer.set(draft[0..n]);
        if (i % (2 * scenario.chunk) == 0 and i / 2 < extra.len) {
            const entries = h.a.transcript.entries.items;
            const parts = entries[entries.len - 1].parts.items;
            const part = &parts[parts.len - 1];
            const delta = extra[i / 2 .. @min(i / 2 + scenario.chunk, extra.len)];
            try h.apply(try std.json.Stringify.valueAlloc(h.arena.allocator(), .{ .append = .{.{
                .entry = "a",
                .part = "next",
                .text = delta,
                .len = part.text.items.len + delta.len,
            }} }, .{}));
        }
        if (i == finish) {
            try h.status("chat", "idle");
            try h.turn(.{ .history = 8, .paragraphs = 16, .status = "complete", .tail = prefix ++ extra ++ suffix });
        }
        const frame = c.frame;
        if (mode != .reading and mode != .natural and mode != .after_idle and i % 3 == 0 and i < 264) {
            c.input.precise = mode != .wheel;
            c.input.scroll_phase = if (mode == .wheel) .none else switch (i % 24) {
                0 => .began,
                15 => .ended,
                18, 21 => .momentum,
                else => .changed,
            };
            c.scroll_holding = c.input.precise and i % 24 < 15;
            h.t.scroll(160, 300, switch (mode) {
                .light => -8,
                .fling => -90,
                else => -32,
            });
        }
        if (c.frame == frame) h.t.frame();
        const y = try h.y(label);
        const viewport = c.rects.get(box).?;
        min_h = @min(min_h, viewport.h);
        if (i < finish) try testing.expectEqual(mode != .reading, c.scroll_follow.get(box).?);
        if (mode == .reading) try testing.expectApproxEqAbs(start, y, 1);
        trace.y[i] = start - y;
        if (reference) |ref| trace.deviation = @max(trace.deviation, @abs(trace.y[i] - ref.y[i]));
        trace.peak = @max(trace.peak, @abs(y - last));
        trace.reverse += @max(0, y - last);
        last = y;
    }
    if (scenario.width == 330) try testing.expect(initial_h - min_h >= 24);
    if (mode == .reading) return trace;
    const view = c.rects.get(box).?;
    const copy = h.button("Copy answer") orelse return error.NoCopyAnswer;
    trace.gap = view.y + view.h - copy.y - copy.h;
    if (mode == .after_idle) {
        h.t.advance(3);
        const text_y = try h.y(label);
        const copy_y = (h.button("Copy answer") orelse return error.NoCopyAnswer).y;
        const field_y = c.rects.get(h.a.view.composer_id).?.y;
        for (0..120) |i| {
            try coalescedPull(&h.t, i);
            const point = [_]f32{ try h.y(label), (h.button("Copy answer") orelse return error.NoCopyAnswer).y, c.rects.get(h.a.view.composer_id).?.y };
            errdefer std.debug.print("After idle frame {d} text {d} to {d}, gap {d}\n", .{ i, text_y, point[0], trace.gap });
            try testing.expectEqual(text_y, point[0]);
            try testing.expectEqual(copy_y, point[1]);
            try testing.expectEqual(field_y, point[2]);
        }
        try testing.expect(c.scroll_follow.get(box).?);
    }
    if (scenario.width == 330 and scenario.height == 800) {
        try testing.expect(start - last >= 48);
        try testing.expect(trace.gap >= 0 and trace.gap <= 64);
    }
    try testing.expect(trace.reverse <= 1);
    if (reference) |ref| {
        try testing.expect(trace.peak <= 3 * ref.peak);
        try testing.expect(trace.gap <= ref.gap + 1);
        try testing.expectEqual(@as(f32, 0), trace.deviation);
        try testing.expect(c.scroll_follow.get(box).?);
    }
    return trace;
}

test "ux run: scrolling down again after an idle completed answer and a cleared draft" {
    _ = try simulateDraft(.{}, .after_idle, null);
}

// macOS probes each event, then applies the accumulated delta once on the
// display beat. In particular, Ended and momentum can share a refresh.
fn coalescedPull(t: *ui.Tester, i: usize) !void {
    const c = &t.ctx;
    c.input.mouse = .{ .x = 150, .y = 320 };
    c.input.precise = true;
    const phases = [_]ui.ScrollPhase{ .began, .changed, .changed, .changed, .ended, .momentum, .momentum, .momentum };
    const deltas = [_]f32{ -0.5, -8, -32, -90, 0, -12, -4, -1 };
    var total: f32 = 0;
    for (0..2) |j| {
        const which = (i * 2 + j) % phases.len;
        const phase = phases[which];
        if (c.input.scroll_phase == .none or c.input.scroll_phase == .changed or phase == .began or phase == .ended)
            c.input.scroll_phase = phase;
        c.scroll_holding = phase == .began or phase == .changed;
        if (deltas[which] != 0) try testing.expect(c.applyScroll(0));
        total += deltas[which];
    }
    try testing.expect(c.applyScroll(total));
    t.frame();
    c.updateHot();
    try testing.expect(!c.stats.retained);
}

// Scroll only after the completed reply, tool fold and scrollbar are at
// rest. The full app view snaps text to pixels just as the desktop does.
test "ux run: scrolling down again at the bottom of a finished split chat moves no pixels" {
    for ([_]bool{ true, false }) |finish_here| {
        for ([_]f32{ 1, 2 }) |scale| try finishedPulls(finish_here, scale);
    }
}

fn finishedMarkers(h: *Harness) ![3]f32 {
    const copy = h.button("Copy answer") orelse return error.NoCopyAnswer;
    const field = h.t.ctx.rects.get(h.a.view.composer_id) orelse return error.MissingComposerField;
    return .{ try h.y("Spring totals"), copy.y, field.y };
}

fn finishedPulls(finish_here: bool, scale: f32) !void {
    var h: Harness = undefined;
    try h.init(.{ .width = if (scale == 1) 673 else 670, .height = if (scale == 1) 799 else 800 });
    defer h.deinit();
    h.t.scale = scale;
    h.a.offscreen = false;
    try connect(&h);
    const tail =
        \\,{"id":"edit","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"orchard.md"},"diffStats":[{"path":"orchard.md","additions":12,"deletions":3}]}
        \\,{"id":"result","kind":"text","text":"```bash\norchard report --months 12 --json > totals.json\norchard compare --months 12 --before totals.json\n```\n\nThe updated report groups the harvest by month and keeps the comparison against the previous season.\n\n**Checks** passed for all twelve samples, including the two without any harvest.\n\nSpring totals are ready to review. The report can also be rebuilt locally using the same commands."}
    ;
    if (finish_here) try h.status("chat", "working");
    try h.turn(.{ .history = 18, .paragraphs = 10, .status = if (finish_here) "streaming" else "complete", .tail = tail });
    h.t.settle(1);
    h.a.splitOpening(.horizontal, "other");
    h.t.settle(1);
    h.a.focusPane(0);
    h.a.view.focus_composer = true;
    h.t.settle(1);
    h.t.scroll(150, 320, -20000);
    h.t.advance(1);
    if (finish_here) {
        try h.status("chat", "idle");
        try h.turn(.{ .history = 18, .paragraphs = 10, .status = "complete", .tail = tail });
    }
    h.t.advance(3);
    const c = &h.t.ctx;
    const box = h.a.view.jump_box;
    const markers = try finishedMarkers(&h);
    const edge = c.scroll.get(box).?;
    errdefer std.debug.print("finished here={} scale={d} at {d}/{d} markers={any}\n", .{ finish_here, scale, edge, c.scroll_max.get(box).?, markers });
    try testing.expect(edge > 100);
    for (0..3) |round| {
        if (round > 0) {
            h.t.scroll(150, 320, 127);
            h.t.advance(0.25);
            try testing.expectApproxEqAbs(edge - 127, c.scroll.get(box).?, 1);
            h.t.scroll(150, 320, -2000);
            h.t.advance(0.5);
        }
        const landed = c.scroll.get(box).?;
        for (0..120) |i| {
            const phase: ui.ScrollPhase = if (round == 1) .none else switch (i % 12) {
                0 => .began,
                1...4 => .changed,
                5 => .ended,
                else => .momentum,
            };
            h.t.dt = switch (round) {
                0 => 1.0 / 120.0,
                1 => 1.0 / 60.0,
                else => if (i % 6 == 0) 1.0 / 30.0 else 1.0 / 120.0,
            };
            c.input.precise = phase != .none;
            c.input.scroll_phase = phase;
            c.scroll_holding = phase == .began or phase == .changed;
            const dy = [_]f32{ -0.5, -32, -120, -8, -2, 0 };
            if (dy[i % 6] == 0) h.t.frame() else h.t.scroll(150, 320, dy[i % 6]);
            const now = try finishedMarkers(&h);
            errdefer std.debug.print("pull {d} frame {d} now={any} at {d}/{d}\n", .{ round, i, now, c.scroll.get(box).?, c.scroll_max.get(box).? });
            try testing.expectEqualSlices(f32, &markers, &now);
            try testing.expectEqual(@as(f32, 0), c.overscroll.get(box) orelse 0);
            try testing.expectEqual(landed, c.scroll.get(box).?);
        }
        h.t.advance(1);
        try testing.expectEqualSlices(f32, &markers, &(try finishedMarkers(&h)));
    }
}

const grouped_plan =
    \\,{"id":"more","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"index.md"}},
    \\{"id":"command","kind":"tool","resolved":true,"call":{"kind":"exec","command":"check --dry-run notes/spring/notes.md notes/summer/notes.md notes/autumn/notes.md notes/winter/notes.md notes/shared/index.md"}},
    \\{"id":"plan","kind":"tool","resolved":true,"call":{"kind":"todo","items":[
    \\{"text":"Check the notes against the seasonal index","done":false},
    \\{"text":"Update the missing notes","done":false},
    \\{"text":"Verify the result","done":false}]}}
;

test "ux run: live work keeps the first run stable when a second starts" {
    try keepFirstRun(false);
    try keepFirstRun(true);
}

fn keepFirstRun(early_plan: bool) !void {
    var h: Harness = undefined;
    try h.init(.{ .width = 1000, .height = 700 });
    defer h.deinit();
    h.a.offscreen = false;
    try connect(&h);
    try h.status("chat", "working");
    try h.turn(.{ .history = 8, .paragraphs = 20, .early_plan = early_plan });
    h.t.settle(1);
    h.t.scroll(500, 350, -9000);
    h.t.advance(1);
    h.t.scroll(500, 350, 290);
    h.t.advance(1);
    const at = try h.y(reading);
    try testing.expect(at > 0 and at < 600);
    try h.turn(.{ .history = 8, .paragraphs = 20, .early_plan = early_plan, .tail = grouped_plan });
    try h.expectStill(reading, at);
}

test "ux run: live work keeps a plan still across grouped command starts and finishes" {
    for ([_]f32{ 1000, 480 }) |width| {
        var h: Harness = undefined;
        try h.init(.{ .width = width, .height = 700 });
        defer h.deinit();
        h.a.offscreen = false;
        try connect(&h);
        try h.status("chat", "working");
        try h.turn(.{ .history = 8, .paragraphs = 20, .tail = grouped_plan });
        h.t.settle(1);
        h.t.scroll(width / 2, 350, -9000);
        h.t.advance(1);
        const text = "Update the missing notes";
        h.t.dt = 1.0 / 120.0;
        if (width == 1000) {
            const rect = h.t.findText(text) orelse return error.MissingStep;
            h.t.drag(rect.x + 2, rect.y + 8, rect.x + 88, rect.y + 8);
            h.t.advance(0.2);
            try testing.expect(h.t.ctx.selection.anchor != null);
        }
        const at = try h.y(text);
        try testing.expect(at > 0 and at < 650);
        const entries = h.a.transcript.entries.items;
        const parts = entries[entries.len - 1].parts.items;
        const command = &parts[parts.len - 2];
        try testing.expectEqualStrings("command", command.id);
        const anchor = h.t.ctx.selection.anchor;
        // First hands off, then precise downward pulls at the clamped edge.
        for (0..96) |i| {
            command.resolved = i % 32 >= 16;
            const frame = h.t.ctx.frame;
            if (i >= 32 and i % 3 == 0) {
                h.t.ctx.input.precise = true;
                h.t.ctx.input.scroll_phase = if (i == 33) .began else if (i == 93) .ended else .changed;
                h.t.ctx.scroll_holding = i < 93;
                h.t.scroll(width / 2, 350, -8);
            }
            if (h.t.ctx.frame == frame) h.t.frame();
            errdefer std.debug.print("live plan at width {d}, frame {d}\n", .{ width, i });
            try testing.expectApproxEqAbs(at, try h.y(text), 1);
            try testing.expectEqual(anchor, h.t.ctx.selection.anchor);
            if (width == 1000 and i == 12) try testing.expect(h.t.containsText("Run · check --dry-run"));
        }
        // A failed result exposes a shortcut in the existing group header.
        // It must not add more height, either.
        command.output = try testing.allocator.dupe(u8, "[exit code 2]");
        command.is_error = true;
        try h.expectStill(text, at);
        try testing.expect(h.button("Show first failed command") != null);
    }
}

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

test "ux run: a turn's end drawn late moves the words being read no more than one in time" {
    // A computer busy with the agent's own builds can leave half a second
    // between two frames: while the steps fold, when they would have, and
    // with the next message there by then.
    for ([_]f64{ 0.05, 0.3, 2 }) |late| for ([_]usize{ 1, 4 }) |frames| for ([_]bool{ false, true }) |landed| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.turn(.{ .history = 24, .paragraphs = 60 });
        h.t.settle(1);
        h.t.scroll(550, 400, -520);
        h.t.settle(0.5);
        const at = try h.y(reading);
        try h.turn(.{ .status = "complete", .history = 24, .paragraphs = 60 });
        for (0..frames) |_| h.t.frame();
        h.t.time += late;
        if (landed) try follow(&h, "a", "landed", "A waiting synthetic note");
        h.expectStill(reading, at) catch |err| {
            std.debug.print("{d} s late after {d} frames, the next message there: {}\n", .{ late, frames, landed });
            return err;
        };
        try testing.expect(!h.t.containsText(first_step));
    };
}

test "ux run: a reader at the end sees what is added to it as the turn ends" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.turn(.{ .history = 24, .paragraphs = 60 });
    h.t.settle(1);
    h.t.scroll(550, 400, -9000);
    h.t.settle(1);
    try h.turn(.{ .status = "complete", .history = 24, .paragraphs = 60 });
    for (0..3) |_| h.t.frame();
    try h.turn(.{ .status = "complete", .history = 24, .paragraphs = 64 });
    h.t.settle(1);
    const end = try h.y("Paragraph 64 of the synthetic answer.");
    try testing.expect(end > 400 and end < 700);
    try follow(&h, "a", "landed", "A waiting synthetic note");
    h.t.settle(1);
    try testing.expect(try h.y("A waiting synthetic note") < 200);
}

test "ux run: finished work folds above a visible answer and reopens on request" {
    for ([_]usize{ 2, 60, 60 }, [_]f32{ 0, 0, 60 }) |paragraphs, scroll| for ([_]bool{ false, true }) |reduced| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        h.t.ctx.reduced_motion = reduced;
        try h.turn(.{ .paragraphs = paragraphs });
        h.t.settle(1);
        if (scroll > 0) {
            // The prompt has scrolled away, but the work and answer still start in view.
            h.t.scroll(550, 400, -scroll);
            h.t.settle(0.5);
            try testing.expect(h.button("Scroll to bottom") != null);
        }
        try testing.expect(try h.y(first_step) > 60);
        const live = try h.y(first_words);
        try testing.expect(live > 100 and live < 700);

        try h.turn(.{ .status = "complete", .paragraphs = paragraphs });
        if (scroll > 0) try h.expectStill(first_words, live) else h.t.settle(0.5);
        const label = "Worked for 1m 5s";
        try testing.expect(h.t.hasText(label));
        try testing.expect(!h.t.containsText(first_step));
        const folded = try h.y(first_words);
        try testing.expect(folded > try h.y(label));
        if (scroll == 0) try testing.expect(folded < live);
        try testing.expect(try h.y("Paragraph 2 of the synthetic answer.") < 700);

        try h.t.clickText(label);
        h.t.settle(0.5);
        try testing.expect(h.t.containsText(first_step));
        try testing.expect(h.t.containsText(first_words));
        try h.t.clickText(label);
        h.t.settle(0.5);
        try testing.expect(!h.t.containsText(first_step));
        try testing.expectApproxEqAbs(folded, try h.y(first_words), 1);
        if (scroll > 0) {
            // Keep scrolling past the fold, then come back to the prompt.
            // Each scroll moves the text once and no space is left above.
            h.t.scroll(550, 400, -40);
            h.t.settle(0.5);
            try testing.expectApproxEqAbs(folded - 40, try h.y(first_words), 1);
            h.t.scroll(550, 400, -420);
            h.t.settle(0.5);
            h.t.scroll(550, 400, 9000);
            h.t.settle(0.5);
            try testing.expect(try h.y("Tidy the synthetic notes") < 160);
        }
    };
}

test "ux run: finished work holds a scrolled answer through an incoming turn until the reader sends" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.offscreen = false;
    try connect(&h);
    try h.turn(.{ .paragraphs = 60 });
    h.t.settle(1);
    const prompt = "Tidy the synthetic notes";
    const top = try h.y(prompt);
    h.t.scroll(550, 400, -60);
    h.t.settle(0.5);
    const at = try h.y(first_words);
    try h.turn(.{ .status = "complete", .paragraphs = 60 });
    try h.expectStill(first_words, at);
    try testing.expect(!h.t.containsText(first_step));
    try follow(&h, "a", "landed", "A synthetic note from another computer");
    try h.expectStill(first_words, at);
    try h.status("chat", "idle");
    h.a.composer.set("And the synthetic index");
    h.a.send();
    h.t.settle(1);
    const own = try h.y("And the synthetic index");
    try testing.expect(own > 40 and own < 160);
    h.t.scroll(550, 400, 9000);
    h.t.settle(1);
    try testing.expectApproxEqAbs(top, try h.y(prompt), 1);
}

test "ux run: a first answer moves up with the fold and stays visible after the next send" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try connect(&h);
    try h.turn(.{ .paragraphs = 2 });
    h.t.settle(1);
    const at = try h.y(first_words);
    try h.turn(.{ .status = "complete", .paragraphs = 2 });
    h.t.frame();
    try testing.expectApproxEqAbs(at, try h.y(first_words), 1);
    h.t.advance(0.04);
    const during = try h.y(first_words);
    h.t.settle(0.5);
    const folded = try h.y(first_words);
    try testing.expect(folded < during and during < at);
    try h.expectStill(first_words, folded);
    try testing.expect(h.t.hasText("Worked for 1m 5s"));
    try testing.expect(!h.t.containsText(first_step));
    h.a.composer.set("And the synthetic index");
    h.a.send();
    h.t.settle(1);
    try testing.expect(!h.t.containsText(first_step));
    try testing.expect(h.t.containsText(first_words));
}

test "ux run: a reply that is only words so far has no arrow over it, and its first step moves nothing" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.status("chat", "working");
    const start =
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic notes"}]},{"id":"a","role":"assistant","status":"streaming","parts":[{"id":"n","kind":"text","text":"
    ++ first_step ++ "\"}";
    try h.apply(start ++ "]}]}");
    h.t.settle(1);
    const at = try h.y(first_step);
    // Nothing to fold: an arrow there would only blank the words.
    try testing.expect(!try h.arrowOver(first_step));
    try h.apply(start ++
        \\,{"id":"r","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"notes/synthetic.md"}}]}]}
    );
    h.t.settle(1);
    try testing.expect(try h.arrowOver(first_step));
    try testing.expect(h.t.containsText("Read 1 file"));
    try testing.expectApproxEqAbs(at, try h.y(first_step), 1);
}

/// The open chat takes messages, on this computer, from an engine that says
/// yes to them.
fn connect(h: *Harness) !void {
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"QueueCommand":{},"QueueMessage":{"id":"q"},"SendQueuedMessageNow":{"sent":true},"SteerQueuedMessageNow":{"sent":true}}
    , .{});
    h.a.engine.state = .connected;
    h.a.device_id = try testing.allocator.dupe(u8, "d");
    h.a.caps.queue = true;
    h.a.caps.actions = true;
}

/// A chat's first answer, finished with its steps still open over it, and
/// where its fourth paragraph is read.
fn keptOpen(h: *Harness) !f32 {
    try h.init(.{});
    errdefer h.deinit();
    try connect(h);
    try h.status("chat", "working");
    try h.turn(.{ .paragraphs = 60 });
    h.t.settle(1);
    // Read partway through the work, with its first row above the viewport.
    h.t.scroll(550, 400, -230);
    h.t.settle(1);
    try testing.expect(try h.y(first_step) < 60);
    try h.turn(.{ .status = "complete", .paragraphs = 60 });
    try h.status("chat", "idle");
    h.t.settle(1);
    try testing.expect(h.t.containsText(first_step));
    return h.y("Paragraph 4 of the synthetic answer.");
}

/// The message `text` with id `id` after the reply `after`, and the first
/// words of what answers it.
fn follow(h: *Harness, after: []const u8, id: []const u8, text: []const u8) !void {
    try h.apply(try std.fmt.allocPrint(h.arena.allocator(),
        \\{{"upsert":[{{"after":"{s}","entry":{{"id":"{s}","role":"user","parts":[{{"id":"p","kind":"text","text":"{s}"}}]}}}},
        \\ {{"after":"{s}","entry":{{"id":"next","role":"assistant","status":"streaming","parts":[{{"id":"p","kind":"text","text":"The first words of the next answer."}}]}}}}]}}
    , .{ after, id, text, id }));
}

test "ux run: a follow-up goes to the top of the page at once, and its answer is written in view" {
    const text = "And the second synthetic note";
    // After a short answer, and after one longer than the page: read from
    // its start, and read to its end.
    for ([_]struct { usize, f32 }{ .{ 1, 0 }, .{ 60, 0 }, .{ 60, -9000 } }) |case| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        try h.status("chat", "working");
        try h.turn(.{ .history = 4, .paragraphs = case[0] });
        h.t.settle(1);
        try h.status("chat", "idle");
        try h.turn(.{ .status = "complete", .history = 4, .paragraphs = case[0] });
        h.t.settle(1);
        if (case[1] != 0) h.t.scroll(550, 400, case[1]);
        h.t.settle(1);
        h.a.composer.set(text);
        h.a.send();
        h.t.frame();
        const at = try h.y(text);
        try testing.expect(at > 40 and at < 160);
        try h.expectStill(text, at);
        // Its row arrives from the engine, and the answer under it.
        const id = try h.arena.allocator().dupe(u8, h.a.pending_sends.items[0].message);
        try h.status("chat", "working");
        try follow(&h, "a", id, text);
        try h.expectStill(text, at);
        const words = try h.y("The first words of the next answer.");
        try testing.expect(words > at and words < 400);
        try testing.expect(!h.t.hasText("Scroll to bottom"));
        // Scrolling is the reader's: nothing pulls the page back.
        h.t.scroll(550, 400, 200);
        h.t.settle(1);
        const back = try h.y(text);
        try testing.expect(back > at + 100);
        try h.expectStill(text, back);
    }
}

fn growNextAnswer(h: *Harness, count: usize) !void {
    const ar = h.arena.allocator();
    const line = "\n\nAnother line of the synthetic answer.";
    const delta = try ar.alloc(u8, count * line.len);
    for (0..count) |i| @memcpy(delta[i * line.len ..][0..line.len], line);
    const entries = h.a.transcript.entries.items;
    const len = entries[entries.len - 1].parts.items[0].text.items.len + delta.len;
    try h.apply(try std.json.Stringify.valueAlloc(ar, .{ .append = .{.{
        .entry = "next",
        .part = "p",
        .text = delta,
        .len = len,
    }} }, .{}));
    h.t.settle(0.35);
}

test "ux run: bottom pin follows an overflowing local follow-up without another wheel event" {
    for ([_]bool{ false, true }) |reduced| for ([_]usize{ 3, 0 }) |frames| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        try h.turn(.{ .status = "complete", .history = 8, .paragraphs = 24 });
        h.t.settle(1);
        h.t.scroll(550, 400, -9000);
        h.t.settle(1);
        const box = h.a.view.jump_box;
        try testing.expectApproxEqAbs(h.t.ctx.scroll_max.get(box).?, h.offset(), 1);
        const text = "Repeat the synthetic exercise";
        h.a.offscreen = reduced;
        h.t.ctx.reduced_motion = reduced;
        h.t.ctx.reduce_motion = reduced;
        h.a.composer.set(text);
        h.a.send();
        const id = try h.arena.allocator().dupe(u8, h.a.pending_sends.items[0].message);
        for (0..frames) |_| h.t.frame();
        try h.status("chat", "working");
        try follow(&h, "a", id, text);
        h.t.settle(0.5);
        const start = h.offset();
        try growNextAnswer(&h, 32);
        try testing.expect(h.t.ctx.scroll_max.get(box).? > start + 100);
        try testing.expectApproxEqAbs(h.t.ctx.scroll_max.get(box).?, h.offset(), 1);
        try testing.expect(!h.t.hasText("Scroll to bottom"));
        h.t.scroll(550, 400, 160);
        h.t.settle(0.4);
        const reading_at = h.offset();
        try growNextAnswer(&h, 3);
        try testing.expectApproxEqAbs(reading_at, h.offset(), 1);
        h.t.scroll(550, 400, -9000);
        h.t.settle(0.4);
        try growNextAnswer(&h, 3);
        try testing.expectApproxEqAbs(h.t.ctx.scroll_max.get(box).?, h.offset(), 1);
    };
}

test "ux run: the page can be scrolled while a sent message waits for the engine" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try connect(&h);
    try h.turn(.{ .status = "complete", .history = 12, .paragraphs = 20 });
    h.t.settle(1);
    h.a.composer.set("And the second synthetic note");
    h.a.send();
    h.t.settle(0.2);
    const at = try h.y("And the second synthetic note");
    h.t.scroll(550, 400, 200);
    h.t.settle(1);
    const back = try h.y("And the second synthetic note");
    try testing.expect(back > at + 100);
    try h.expectStill("And the second synthetic note", back);
    // An echo must not recapture a reader who left while it was pending.
    const id = try h.arena.allocator().dupe(u8, h.a.pending_sends.items[0].message);
    try h.status("chat", "working");
    try follow(&h, "a", id, "And the second synthetic note");
    try growNextAnswer(&h, 32);
    try h.expectStill("And the second synthetic note", back);
}

test "ux run: a chat's first message is at the top from the start" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try connect(&h);
    h.a.composer.set("The first synthetic note");
    h.a.send();
    h.t.frame();
    const at = try h.y("The first synthetic note");
    try testing.expect(at > 40 and at < 160);
    const id = try h.arena.allocator().dupe(u8, h.a.pending_sends.items[0].message);
    try h.status("chat", "working");
    try h.apply(try std.fmt.allocPrint(h.arena.allocator(),
        \\{{"reset":[{{"id":"{s}","role":"user","parts":[{{"id":"p","kind":"text","text":"The first synthetic note"}}]}}]}}
    , .{id}));
    try h.expectStill("The first synthetic note", at);
}

test "ux run: a waiting message that is sent on goes to the top when it lands, and the page stays until then" {
    // Send on one that was held, Steer on one that waits, and a steer.
    for ([_]enum { send, steer_row, steer }{ .send, .steer_row, .steer }) |how| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        try h.status("chat", if (how == .send) "idle" else "working");
        try h.turn(.{ .history = 4, .paragraphs = 60 });
        h.t.settle(1);
        if (how == .send) try h.turn(.{ .status = "complete", .history = 4, .paragraphs = 60 });
        h.t.settle(1);
        h.t.scroll(550, 400, -520);
        h.t.settle(1);
        try h.list(&h.a.queue,
            \\[{"id":"q","text":"A waiting synthetic note"}]
        );
        h.t.settle(0.5);
        const queue = @import("app_queue.zig");
        switch (how) {
            .send => queue.sendNow(&h.a, "q"),
            .steer_row => queue.steerRowNow(&h.a, "q"),
            .steer => queue.steer(&h.a, "A waiting synthetic note", &.{}),
        }
        try h.expectStill(reading, try h.y(reading));
        try h.list(&h.a.queue, "[]");
        try follow(&h, "a", "landed", "A waiting synthetic note");
        h.t.settle(1);
        const landed = try h.y("A waiting synthetic note");
        try testing.expect(landed > 40 and landed < 160);
        try testing.expect(try h.y("The first words of the next answer.") < 400);
    }
}

test "ux run: a message sent just as a turn ends goes to the top, and stays there" {
    // Sent with the turn's end, while its steps fold and once they have;
    // read from the start of its answer and at the end; with steps that stay
    // open and steps that fold. The engine takes it at once or a few frames
    // later. It is sent from the message box, or is a waiting one sent on.
    const text = "And the second synthetic note";
    for ([_]bool{ false, true }) |waiting| for ([_]usize{ 0, 24 }) |history| for ([_]f32{ 0, -9000 }) |wheel| for ([_]usize{ 0, 6, 20 }) |later| for ([_]usize{ 0, 1, 5 }) |lands| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        try h.status("chat", "working");
        try h.turn(.{ .history = history, .paragraphs = 60 });
        h.t.settle(1);
        if (wheel != 0) h.t.scroll(550, 400, wheel);
        h.t.settle(1);
        if (waiting) try h.list(&h.a.queue,
            \\[{"id":"q","text":"And the second synthetic note"}]
        );
        h.t.settle(0.5);
        try h.turn(.{ .status = "complete", .history = history, .paragraphs = 60 });
        try h.status("chat", "idle");
        for (0..later) |_| h.t.frame();
        if (waiting) @import("app_queue.zig").sendNow(&h.a, "q") else {
            h.a.composer.set(text);
            h.a.send();
        }
        const id = if (waiting) "landed" else try h.arena.allocator().dupe(u8, h.a.pending_sends.items[0].message);
        var at: ?f32 = null;
        for (0..24) |i| {
            if (i == lands) {
                if (waiting) try h.list(&h.a.queue, "[]");
                try h.status("chat", "working");
                try follow(&h, "a", id, text);
            }
            h.t.frame();
            // One from the message box is there at once. The page goes to
            // any other in the frame after it lands.
            if ((waiting or lands == 0) and i <= lands) continue;
            const now = h.y(text) catch -1;
            if (now > 40 and now < 160 and @abs(now - (at orelse now)) <= 1) {
                at = now;
                continue;
            }
            std.debug.print("waiting {}, {d} replies above, wheel {d}, sent {d} frames after the end, taken {d} later: at {d} in frame {d}, was {?d}\n", .{ waiting, history, wheel, later, lands, now, i, at });
            return error.MessageMoved;
        }
    };
}

test "ux run: a waiting message that lands as it is sent on moves the page once, and the next from elsewhere doesn't" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try connect(&h);
    try h.status("chat", "working");
    try h.turn(.{ .history = 4, .paragraphs = 60 });
    h.t.settle(1);
    try h.list(&h.a.queue,
        \\[{"id":"q","text":"A waiting synthetic note"}]
    );
    h.t.settle(0.5);
    try h.turn(.{ .status = "complete", .history = 4, .paragraphs = 60 });
    try h.status("chat", "idle");
    h.t.settle(1);
    @import("app_queue.zig").sendNow(&h.a, "q");
    try h.list(&h.a.queue, "[]");
    try h.status("chat", "working");
    try follow(&h, "a", "landed", "A waiting synthetic note");
    h.t.settle(1);
    const top = try h.y("A waiting synthetic note");
    try testing.expect(top > 40 and top < 160);
    // It is answered, and its reader goes back to the answer before it.
    try h.apply(
        \\{"upsert":[{"after":"landed","entry":{"id":"next","role":"assistant","status":"complete","parts":[{"id":"p","kind":"text","text":"The first words of the next answer."}]}}]}
    );
    try h.status("chat", "idle");
    h.t.settle(1);
    h.t.scroll(550, 400, 300);
    h.t.settle(1);
    const at = try h.y("A waiting synthetic note");
    try testing.expect(at > top + 200);
    try h.status("chat", "working");
    try h.apply(
        \\{"upsert":[{"after":"next","entry":{"id":"far","role":"user","parts":[{"id":"p","kind":"text","text":"A synthetic note from another computer"}]}},
        \\ {"after":"far","entry":{"id":"last","role":"assistant","status":"streaming","parts":[{"id":"p","kind":"text","text":"The first words of the last answer."}]}}]}
    );
    try h.expectStill("A waiting synthetic note", at);
}

test "ux run: a turn nobody here sent leaves the reader's place alone" {
    var h: Harness = undefined;
    _ = try keptOpen(&h);
    defer h.deinit();
    h.t.scroll(550, 400, -290);
    h.t.settle(1);
    // Its steps are still open: there was no room to fold them.
    try testing.expect(h.t.containsText(first_step));
    const at = try h.y(reading);
    try follow(&h, "a", "landed", "A synthetic note from another computer");
    try h.expectStill(reading, at);
    try testing.expect(h.t.containsText(first_step));
    // The reader's own message moves the page, so nobody sees them close.
    try h.status("chat", "idle");
    h.a.composer.set("And the synthetic index");
    h.a.send();
    h.t.settle(1);
    const own = try h.y("And the synthetic index");
    try testing.expect(own > 40 and own < 160);
    try testing.expect(!h.t.containsText(first_step));
}

test "ux run: a waiting message the engine sends as the turn ends does not move the page" {
    // With the end of the turn, in the frame after, and while its steps fold;
    // read from the top of a turn with little or much above it, and further
    // on; or a short one, whose end is in view the whole time.
    for ([_]f32{ 0, 0.016, 0.1 }) |later| for ([_]usize{ 4, 24 }) |history| for ([_]usize{ 60, 60, 1 }, [_]f32{ 0, -520, 0 }) |paragraphs, wheel| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        try h.status("chat", "idle");
        try h.turn(.{ .status = "complete", .history = history });
        h.t.settle(1);
        h.a.composer.set("And the synthetic index");
        h.a.send();
        const id = try h.arena.allocator().dupe(u8, h.a.pending_sends.items[0].message);
        try h.status("chat", "working");
        var next: Harness.Turn = .{ .history = history, .earlier = "complete", .user = id, .paragraphs = paragraphs };
        try h.turn(next);
        h.t.settle(1);
        if (wheel != 0) h.t.scroll(550, 400, wheel);
        h.t.settle(1);
        const words = if (wheel == 0) first_words else reading;
        const at = try h.y(words);
        next.status = "complete";
        try h.turn(next);
        if (later > 0) h.t.advance(later);
        try follow(&h, "a", "landed", "A waiting synthetic note");
        h.expectStill(words, at) catch |err| {
            std.debug.print("{d} s after the end, {d} replies above, {d} paragraphs, wheel {d}\n", .{ later, history, paragraphs, wheel });
            return err;
        };
    };
}

test "ux run: a turn that ends with the next one already finished leaves the words being read in place" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.turn(.{ .history = 24, .paragraphs = 60 });
    h.t.settle(1);
    h.t.scroll(550, 400, -520);
    h.t.settle(0.5);
    const at = try h.y(reading);
    // Both in one update, as after this computer slept.
    try h.turn(.{ .status = "complete", .history = 24, .paragraphs = 60, .tail =
        \\]},{"id":"u2","role":"user","parts":[{"id":"p","kind":"text","text":"And the synthetic index"}]},
        \\{"id":"a2","role":"assistant","status":"complete","parts":[{"id":"p","kind":"text","text":"The whole next synthetic answer."}
    });
    try h.expectStill(reading, at);
    try testing.expect(!h.t.containsText(first_step));
}

/// A whole turn from elsewhere, after the reply `after`.
fn whole(h: *Harness, after: []const u8, paragraphs: usize) !void {
    const ar = h.arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    try out.print(ar,
        \\{{"upsert":[{{"after":"{s}","entry":{{"id":"u2","role":"user","parts":[{{"id":"p","kind":"text","text":"A synthetic note from another computer"}}]}}}},
        \\ {{"after":"u2","entry":{{"id":"a2","role":"assistant","status":"complete","parts":[{{"id":"p","kind":"text","text":"The whole next synthetic answer.
    , .{after});
    for (1..paragraphs + 1) |i| try out.print(ar, "\\n\\nPart {d} of the next answer.", .{i});
    try out.appendSlice(ar, "\"}]}}]}");
    try h.apply(out.items);
}

test "ux run: a whole turn from elsewhere leaves a short chat where it is" {
    for ([_]usize{ 0, 4 }) |history| {
        var settled: f32 = undefined;
        for ([_]bool{ false, true }) |at_once| {
            var h: Harness = undefined;
            try h.init(.{});
            defer h.deinit();
            try h.turn(.{ .history = history, .paragraphs = 2 });
            h.t.settle(1);
            // After this turn has ended, or in the update that ends it.
            try h.turn(.{ .status = "complete", .history = history, .paragraphs = 2 });
            if (!at_once) {
                h.t.settle(0.5);
                settled = try h.y(first_words);
            }
            try whole(&h, "a", 1);
            if (at_once) h.t.settle(0.5);
            try testing.expect(!h.t.containsText(first_step));
            h.expectStill(first_words, settled) catch |err| {
                std.debug.print("{d} replies above, at once {}\n", .{ history, at_once });
                return err;
            };
        }
    }
}

test "ux run: a reader at the end goes on to a whole turn from elsewhere" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.turn(.{ .paragraphs = 60 });
    h.t.settle(1);
    h.t.scroll(550, 400, -9000);
    h.t.settle(1);
    try h.turn(.{ .status = "complete", .paragraphs = 60 });
    h.t.settle(1);
    try whole(&h, "a", 30);
    h.t.settle(1);
    const at = try h.y("A synthetic note from another computer");
    try testing.expect(at > 40 and at < 160);
}

test "ux run: a chat opened again shows the end of a whole turn it got meanwhile" {
    // Back from another chat, and back from Settings; and after a message
    // sent from here.
    for ([_]bool{ false, true }) |settings| for ([_]bool{ false, true }) |own| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        try h.turn(.{ .paragraphs = 60 });
        h.t.settle(1);
        h.t.scroll(550, 400, -9000);
        h.t.settle(1);
        const text = "A synthetic note of my own";
        var id: []const u8 = "";
        if (own) {
            try h.turn(.{ .status = "complete", .paragraphs = 60 });
            h.a.composer.set(text);
            h.a.send();
            h.t.settle(0.5);
            id = try h.arena.allocator().dupe(u8, h.a.pending_sends.items[0].message);
            try follow(&h, "a", id, text);
            h.t.settle(1);
            try testing.expect(try h.y(text) < 160);
        }
        if (settings) h.a.view.settings_open = true else h.a.replaceCurrent("copy");
        h.t.settle(0.5);
        if (!settings) {
            h.a.replaceCurrent("chat");
            h.t.settle(0.5);
        }
        try h.turn(.{ .status = "complete", .paragraphs = 60 });
        if (own) try follow(&h, "a", id, text);
        try whole(&h, if (own) "next" else "a", 30);
        h.t.settle(1);
        h.a.view.settings_open = false;
        h.t.settle(1);
        // Back from Settings, someone who was reading at their own message
        // is still there. Anyone else sees the end.
        const stays = settings and own;
        const at = h.y(if (stays) text else "Part 30 of the next answer.") catch -1;
        if (if (stays) at < 40 or at > 160 else at < 400 or at > 700) {
            std.debug.print("back from Settings: {}, a message sent from here: {}, at {d}\n", .{ settings, own, at });
            return error.WrongPlace;
        }
    };
}

test "ux run: a reader who left the end is not taken to the message that lands next" {
    // Of a long answer while its steps fold, and of a short one later on,
    // whose end is still in view.
    for ([_]usize{ 60, 1 }, [_]f32{ 0.05, 1 }, [_]f32{ 300, 100 }, [_][]const u8{ "Paragraph 50 of the synthetic answer.", first_words }) |paragraphs, later, wheel, words| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.status("chat", "working");
        try h.turn(.{ .history = 24, .paragraphs = paragraphs });
        h.t.settle(1);
        h.t.scroll(550, 400, -9000);
        h.t.settle(1);
        try h.turn(.{ .status = "complete", .history = 24, .paragraphs = paragraphs });
        h.t.advance(later);
        const at = try h.y(words) + wheel;
        h.t.scroll(550, 400, wheel);
        h.t.frame();
        h.t.frame();
        try testing.expectApproxEqAbs(at, try h.y(words), 1);
        try follow(&h, "a", "landed", "A waiting synthetic note");
        h.expectStill(words, at) catch |err| {
            std.debug.print("{d} paragraphs\n", .{paragraphs});
            return err;
        };
    }
}

test "ux run: scrolled up a little from a short answer, the next message leaves the page alone" {
    // The answer's end is still in view, with blank space under it.
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.long(null, "");
    h.t.settle(1);
    try h.status("chat", "working");
    try h.long("asked", "streaming");
    h.t.settle(1);
    try testing.expect(try h.y("An early synthetic note") < 160);
    // At the very end as it ends.
    h.t.scroll(550, 400, -9000);
    h.t.settle(1);
    try h.long("asked", "complete");
    h.t.settle(1);
    const words = "The first words of the next answer.";
    h.t.scroll(550, 400, 100);
    h.t.settle(0.5);
    const at = try h.y(words);
    try testing.expect(at < 500);
    try h.apply(
        \\{"upsert":[{"after":"next","entry":{"id":"landed","role":"user","parts":[{"id":"p","kind":"text","text":"A note from another computer"}]}}]}
    );
    try h.expectStill(words, at);
}

test "ux run: a reader at the end who goes on pushing down as the turn ends still follows it" {
    // A trackpad goes on scrolling for a while after the fingers left it.
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.status("chat", "working");
    try h.turn(.{ .history = 24, .paragraphs = 60 });
    h.t.settle(1);
    h.t.scroll(550, 400, -9000);
    h.t.settle(1);
    try h.turn(.{ .status = "complete", .history = 24, .paragraphs = 60 });
    for (0..6) |_| {
        h.t.scroll(550, 400, -30);
        h.t.frame();
    }
    h.t.settle(1);
    try follow(&h, "a", "landed", "A waiting synthetic note");
    h.t.settle(1);
    try testing.expect(try h.y("A waiting synthetic note") < 200);
}

test "ux run: a reply left running before this one doesn't keep this one's end from being seen" {
    // As when the engine went away in the middle of a turn.
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.apply(
        \\{"reset":[{"id":"u0","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic notes"}]},{"id":"a0","role":"assistant","status":"streaming","parts":[{"id":"p","kind":"text","text":"An earlier synthetic answer."}]}]}
    );
    h.t.settle(1);
    try h.turn(.{ .earlier = "streaming", .paragraphs = 60 });
    h.t.settle(1);
    h.t.scroll(550, 400, -520);
    h.t.settle(1);
    const at = try h.y(reading);
    try h.turn(.{ .earlier = "streaming", .status = "complete", .paragraphs = 60 });
    try h.expectStill(reading, at);
    try testing.expect(!h.t.containsText(first_step));
}

test "ux run: finished work taller than the window folds unless the reader scrolled back into it" {
    for ([_]usize{ 0, 24 }) |history| for ([_]bool{ false, true }) |reading_steps| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        const ar = h.arena.allocator();
        for ([_][]const u8{ "streaming", "complete" }) |now| {
            var out: std.ArrayList(u8) = .empty;
            try out.appendSlice(ar, "{\"reset\":[");
            for (0..history) |i| try out.print(ar, "{{\"id\":\"old-{d}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"An earlier synthetic reply.\"}}]}},", .{i});
            try out.print(ar, "{{\"id\":\"u\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Tidy the synthetic notes\"}}]}},{{\"id\":\"a\",\"role\":\"assistant\",\"status\":\"{s}\",\"durationMs\":65000,\"parts\":[", .{now});
            for (0..40) |i| try out.print(ar, "{{\"id\":\"n{d}\",\"kind\":\"text\",\"text\":\"Synthetic step {d} of forty.\"}},{{\"id\":\"r{d}\",\"kind\":\"tool\",\"resolved\":true,\"call\":{{\"kind\":\"readFile\",\"path\":\"notes/synthetic-{d}.md\"}}}},", .{ i, i, i, i });
            try out.print(ar, "{{\"id\":\"t\",\"kind\":\"text\",\"text\":\"{s}\"}}]}}]}}", .{first_words});
            try h.apply(out.items);
            if (std.mem.eql(u8, now, "complete")) break;
            h.t.settle(1);
            if (reading_steps) {
                // Read further down the steps, then back up to the first.
                h.t.scroll(550, 400, -600);
                h.t.settle(1);
                for (0..40) |_| {
                    if (try h.y("Synthetic step 0 of forty.") > 100) break;
                    h.t.scroll(550, 400, 40);
                    h.t.frame();
                }
                h.t.settle(1);
            }
            try testing.expect(try h.y(first_words) > 900);
        }
        if (reading_steps) {
            const at = try h.y("Synthetic step 3 of forty.");
            try testing.expect(at > 100 and at < 700);
            try h.expectStill("Synthetic step 3 of forty.", at);
        } else {
            h.t.settle(0.5);
            try testing.expect(!h.t.containsText("Synthetic step 3 of forty."));
            const at = try h.y(first_words);
            try testing.expect(at > 60 and at < 700);
        }
    };
}

test "ux run: a reader at the end goes on to the waiting message the engine sends as the turn ends" {
    // With the end of the turn, while its steps fold, and after.
    for ([_]f32{ 0, 0.016, 0.1, 0.5 }) |later| for ([_]usize{ 0, 24 }) |history| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        try h.status("chat", "working");
        try h.turn(.{ .history = history, .paragraphs = 60 });
        h.t.settle(1);
        h.t.scroll(550, 400, -9000);
        h.t.settle(1);
        _ = try h.y("Paragraph 60 of the synthetic answer.");
        try h.turn(.{ .status = "complete", .history = history, .paragraphs = 60 });
        if (later > 0) h.t.advance(later);
        try follow(&h, "a", "landed", "A waiting synthetic note");
        h.t.frame();
        // At the top from the next frame on, and it stays there.
        var at: ?f32 = null;
        for (0..40) |_| {
            h.t.frame();
            const landed = h.y("A waiting synthetic note") catch -1;
            if (landed < 40 or landed > 160 or @abs(landed - (at orelse landed)) > 1) {
                std.debug.print("{d} s after the end, {d} replies above: the message is at {d}, was {?d}\n", .{ later, history, landed, at });
                return error.PageStayed;
            }
            at = landed;
        }
    };
}

test "ux run: a turn steered on its way ends without moving the words being read" {
    // Read from the start of its answer and further on, with little or much
    // above it to scroll back over; begun with words or with a thought.
    for ([_]bool{ false, true }) |thinks| for ([_]usize{ 0, 24 }) |history| for ([_]f32{ 0, -520 }) |wheel| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        try h.status("chat", "working");
        try h.steered(.{ .history = history, .thinks = thinks });
        h.t.settle(1);
        // The rest of the turn is written under the message.
        try h.steered(.{ .history = history, .paragraphs = 60, .rest = 4, .thinks = thinks });
        h.t.settle(1);
        h.t.scroll(550, 400, -9000);
        h.t.settle(1);
        // From the end back to its first words.
        for (0..200) |_| {
            if ((h.y(first_words) catch -1) > 200) break;
            h.t.scroll(550, 400, 40);
            h.t.settle(0.2);
        }
        if (wheel != 0) h.t.scroll(550, 400, wheel);
        h.t.settle(1);
        const words = if (wheel == 0) first_words else reading;
        const at = try h.y(words);
        try h.steered(.{ .status = "complete", .history = history, .paragraphs = 60, .rest = 4, .thinks = thinks });
        h.expectStill(words, at) catch |err| {
            std.debug.print("a thought first {}, {d} replies above, wheel {d}\n", .{ thinks, history, wheel });
            return err;
        };
        // With room to scroll back over them, its steps are two closed
        // lines, one on each side of the message.
        if (history > 0) {
            try testing.expect(!h.t.containsText("synthetic-0.md") and !h.t.containsText("synthetic-7.md"));
            try testing.expectEqual(@as(usize, 2), h.times("ead 4 files") + h.times("Worked for"));
        }
    };
}

/// The reply `a` in place, `thinks` or not first, with `reads` steps and an
/// answer of `paragraphs`.
fn grown(h: *Harness, now: []const u8, thinks: bool, reads: usize, paragraphs: usize) !void {
    const ar = h.arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    try out.print(ar, "{{\"upsert\":[{{\"after\":\"u\",\"entry\":{{\"id\":\"a\",\"role\":\"assistant\",\"status\":\"{s}\",\"durationMs\":65000,\"parts\":[{{\"id\":\"n\",\"kind\":\"{s}\",\"text\":\"{s}\"}}", .{ now, if (thinks) "reasoning" else "text", first_step });
    for (0..reads) |i| try out.print(ar, ",{{\"id\":\"r{d}\",\"kind\":\"tool\",\"resolved\":true,\"call\":{{\"kind\":\"readFile\",\"path\":\"notes/synthetic-{d}.md\"}}}}", .{ i, i });
    if (paragraphs > 0) {
        try out.print(ar, ",{{\"id\":\"t\",\"kind\":\"text\",\"text\":\"{s}", .{first_words});
        for (1..paragraphs) |i| try out.print(ar, "\\n\\nParagraph {d} of the synthetic answer.", .{i});
        try out.appendSlice(ar, "\"}");
    }
    try out.appendSlice(ar, "]}}]}");
    try h.apply(out.items);
}

test "ux run: a message steered into a turn gets a reply of its own without moving the words being read" {
    // As an engine sends them: the message under the running reply, the
    // rest of that reply, its end, and a moment later another reply.
    for ([_]bool{ true, false }) |thinks| for ([_]bool{ true, false }) |offscreen| for ([_]usize{ 0, 24 }) |history| for ([_]f64{ 0, 0.3 }) |late| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        h.a.offscreen = offscreen;
        try connect(&h);
        try h.status("chat", "working");
        try h.turn(.{ .history = history });
        try grown(&h, "streaming", thinks, 8, 0);
        h.t.settle(1);
        @import("app_queue.zig").steer(&h.a, "And the synthetic index", &.{});
        h.t.advance(0.05);
        try h.apply(
            \\{"upsert":[{"after":"a","entry":{"id":"q","role":"user","parts":[{"id":"p","kind":"text","text":"And the synthetic index"}]}}]}
        );
        h.t.settle(1);
        const sent = try h.y("And the synthetic index");
        try testing.expect(sent > 40 and sent < 160);
        try grown(&h, "streaming", thinks, 10, 0);
        h.t.settle(0.5);
        for (1..13) |n| {
            try grown(&h, "streaming", thinks, 10, n * 3);
            h.t.advance(0.1);
        }
        h.t.settle(1);
        const words = "Paragraph 5 of the synthetic answer.";
        const at = try h.y(words);
        try grown(&h, "complete", thinks, 10, 36);
        for (0..60) |i| {
            if (i == 2) h.t.time += late;
            if (i == 8) try h.apply(
                \\{"upsert":[{"after":"q","entry":{"id":"next","role":"assistant","status":"streaming","parts":[{"id":"p","kind":"text","text":"The first words of the next answer."}]}}]}
            );
            if (i == 40) {
                try h.apply(
                    \\{"upsert":[{"after":"q","entry":{"id":"next","role":"assistant","status":"complete","parts":[{"id":"p","kind":"text","text":"The first words of the next answer. And its last."}]}}]}
                );
                try h.status("chat", "idle");
            }
            h.t.frame();
            testing.expectApproxEqAbs(at, try h.y(words), 1) catch |err| {
                std.debug.print("a thought first {}, offscreen {}, {d} replies above, {d} s late, frame {d}\n", .{ thinks, offscreen, history, late, i });
                return err;
            };
        }
    };
}

test "ux run: steps kept open far below close at once when a waiting message is sent from further up" {
    // Out of sight they are only stood in for. They would fold once the page
    // had gone to the message, and take it along.
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.offscreen = false;
    try connect(&h);
    try h.status("chat", "working");
    try h.steered(.{ .before = 40 });
    h.t.settle(1);
    try h.steered(.{ .before = 40, .rest = 6, .paragraphs = 8 });
    h.t.settle(1);
    // Near the end, but not at it.
    h.t.scroll(550, 400, -9000);
    h.t.settle(1);
    h.t.scroll(550, 400, 60);
    h.t.settle(1);
    const at = try h.y(first_words);
    try h.steered(.{ .status = "complete", .before = 40, .rest = 6, .paragraphs = 8 });
    try h.status("chat", "idle");
    try h.expectStill(first_words, at);
    try testing.expect(h.t.containsText("synthetic-45.md"));
    h.t.scroll(550, 400, 9000);
    h.t.settle(1);
    try testing.expect(!h.t.containsText("synthetic-45.md"));
    try h.list(&h.a.queue,
        \\[{"id":"w","text":"A waiting synthetic note"}]
    );
    h.t.settle(0.5);
    @import("app_queue.zig").sendNow(&h.a, "w");
    h.t.settle(0.5);
    try h.list(&h.a.queue, "[]");
    try follow(&h, "q", "landed", "A waiting synthetic note");
    h.t.frame();
    h.t.frame();
    const landed = try h.y("A waiting synthetic note");
    try testing.expect(landed > 40 and landed < 160);
    try h.expectStill("A waiting synthetic note", landed);
}

test "ux run: a steered turn's steps stay open when only some of them could fold" {
    // Scrolled by less than its two groups of steps are tall, and by more
    // than the one its answer is written under.
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try connect(&h);
    try h.status("chat", "working");
    try h.steered(.{});
    h.t.settle(1);
    try h.steered(.{ .paragraphs = 60, .rest = 4 });
    h.t.settle(1);
    h.t.scroll(550, 400, 9000);
    h.t.settle(1);
    const tall = try h.y(first_words) - try h.y(first_step);
    const under = try h.y(first_words) - try h.y("And the synthetic index");
    try testing.expect(under > 80 and tall > under + 80);
    h.t.scroll(550, 400, -(under + 20));
    h.t.settle(1);
    const at = try h.y("Paragraph 4 of the synthetic answer.");
    try h.steered(.{ .status = "complete", .paragraphs = 60, .rest = 4 });
    try h.expectStill("Paragraph 4 of the synthetic answer.", at);
    try testing.expect(h.t.containsText(first_step));
}

test "ux run: steps fold from the height they have, before and after a message sent into the turn" {
    // The steered one begun with words, and with a thought.
    for ([_]bool{ false, true, true }, [_]bool{ false, false, true }) |steers, thinks| {
        var h: Harness = undefined;
        try h.init(.{ .height = 1100 });
        defer h.deinit();
        try connect(&h);
        try h.status("chat", "working");
        if (steers) {
            try h.steered(.{ .history = 24, .thinks = thinks });
            h.t.settle(1);
            try h.steered(.{ .history = 24, .paragraphs = 60, .rest = 7, .thinks = thinks });
        } else try h.turn(.{ .history = 24, .paragraphs = 60 });
        h.t.settle(1);
        for (0..200) |_| {
            if (try h.y(if (thinks) "synthetic-0.md" else first_step) > 60) break;
            h.t.scroll(550, 400, 40);
            h.t.settle(0.2);
        }
        // The message the turn answers, what its steps begin with, the
        // message sent into it, and the answer.
        const rows = [_][]const u8{ "Tidy the synthetic notes", if (steers) "And the synthetic index" else first_step, first_words };
        var was: [3]f32 = undefined;
        for (rows, &was) |text, *y| y.* = try h.y(text);
        try testing.expect(was[1] > 60 and was[2] < 880);
        if (steers) try h.steered(.{ .status = "complete", .history = 24, .paragraphs = 60, .rest = 7, .thinks = thinks }) else try h.turn(.{ .status = "complete", .history = 24, .paragraphs = 60 });
        // The frame it ends in: nothing has folded yet, so nothing over the
        // answer jumps, but for a line whose place changes with the heading.
        h.t.frame();
        for (rows, was, [_]f32{ 48, 24, 1 }) |text, y, by| try testing.expectApproxEqAbs(y, try h.y(text), by);
        try h.expectStill(first_words, was[2]);
        try testing.expect(!h.t.containsText("synthetic-3.md"));
    }
}

test "ux run: a steered turn keeps the steps being read until its reader sends a message" {
    // Also with a checklist, and with a whole turn from elsewhere after it,
    // which puts its steps far above the page the message goes to.
    for ([_]bool{ true, false, true, false }, [_]bool{ false, false, true, false }, [_]bool{ false, false, false, true }) |offscreen, plan, far| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        h.a.offscreen = offscreen;
        try connect(&h);
        try h.status("chat", "working");
        try h.steered(.{});
        h.t.settle(1);
        try h.steered(.{ .paragraphs = 8, .rest = 4, .plan = plan });
        h.t.settle(1);
        h.t.scroll(550, 400, -230);
        h.t.settle(1);
        try testing.expect(try h.y(first_step) < 60);
        const at = try h.y(first_words);
        const card = if (plan) try h.y("Read the synthetic notes") else 0;
        try h.steered(.{ .status = "complete", .paragraphs = 8, .rest = 4, .plan = plan });
        try h.status("chat", "idle");
        try h.expectStill(first_words, at);
        if (plan) try testing.expectApproxEqAbs(card, try h.y("Read the synthetic notes"), 1);
        if (far) try whole(&h, "q", 30);
        try h.expectStill(first_words, at);
        // Those before the message and those after it.
        for ([_][]const u8{ "synthetic-0.md", "synthetic-7.md" }) |step| try testing.expect(h.t.containsText(step));
        h.a.composer.set("Another synthetic note");
        h.a.send();
        h.t.frame();
        h.t.frame();
        const sent = try h.y("Another synthetic note");
        try testing.expect(sent > 40 and sent < 160);
        try h.expectStill("Another synthetic note", sent);
        for ([_][]const u8{ "synthetic-0.md", "synthetic-7.md" }) |step| try testing.expect(!h.t.containsText(step));
        // Nor is there a gap where they were: going back over them moves
        // the page by what is scrolled and nothing more.
        var gone: f32 = 0;
        while (gone < @as(f32, if (far) 2000 else 400)) {
            const before = h.offset();
            h.t.scroll(550, 400, 40);
            h.t.settle(0.3);
            const by = before - h.offset();
            if (by < 1) break;
            gone += by;
            try testing.expectApproxEqAbs(sent + gone, try h.y("Another synthetic note"), 2);
        }
        try testing.expect(gone > 100);
    }
}

test "ux run: each answer folds its steps in a tall window without moving earlier answers" {
    var h: Harness = undefined;
    try h.init(.{ .height = 2700 });
    defer h.deinit();
    try connect(&h);
    const ar = h.arena.allocator();
    try h.status("chat", "working");
    try h.turn(.{ .paragraphs = 1 });
    h.t.settle(1);
    try h.turn(.{ .status = "complete", .paragraphs = 1 });
    h.t.settle(1);
    const at = try h.y(first_words);
    var after: []const u8 = "a";
    for (0..6) |i| {
        const asked = try std.fmt.allocPrint(ar, "asked-{d}", .{i});
        const answer = try std.fmt.allocPrint(ar, "answer-{d}", .{i});
        try h.apply(try std.fmt.allocPrint(ar,
            \\{{"upsert":[{{"after":"{s}","entry":{{"id":"{s}","role":"user","parts":[{{"id":"p","kind":"text","text":"Waiting synthetic note {d}"}}]}}}}]}}
        , .{ after, asked, i }));
        for ([_][]const u8{ "streaming", "complete" }) |now| {
            try h.apply(try std.fmt.allocPrint(ar,
                \\{{"upsert":[{{"after":"{s}","entry":{{"id":"{s}","role":"assistant","status":"{s}","durationMs":65000,"parts":[{{"id":"n","kind":"text","text":"A step of note {d}."}},{{"id":"r","kind":"tool","resolved":true,"call":{{"kind":"readFile","path":"notes/synthetic.md"}}}},{{"id":"t","kind":"text","text":"The answer to note {d}."}}]}}}}]}}
            , .{ asked, answer, now, i, i }));
            h.t.settle(0.5);
        }
        after = answer;
        try testing.expectApproxEqAbs(at, try h.y(first_words), 1);
    }
    try testing.expect(try h.y("The answer to note 5.") < 2550);
    try testing.expect(!h.t.containsText(first_step));
    try testing.expect(!h.t.containsText("A step of note "));
}

test "ux run: an answer being read keeps its steps while the queue runs on below it" {
    var h: Harness = undefined;
    const at = try keptOpen(&h);
    defer h.deinit();
    const ar = h.arena.allocator();
    var after: []const u8 = "a";
    for (0..18) |i| {
        const asked = try std.fmt.allocPrint(ar, "asked-{d}", .{i});
        const answer = try std.fmt.allocPrint(ar, "answer-{d}", .{i});
        try h.status("chat", "working");
        try h.apply(try std.fmt.allocPrint(ar,
            \\{{"upsert":[{{"after":"{s}","entry":{{"id":"{s}","role":"user","parts":[{{"id":"p","kind":"text","text":"Waiting synthetic note {d}"}}]}}}}]}}
        , .{ after, asked, i }));
        for ([_][]const u8{ "streaming", "complete" }) |now| {
            try h.apply(try std.fmt.allocPrint(ar,
                \\{{"upsert":[{{"after":"{s}","entry":{{"id":"{s}","role":"assistant","status":"{s}","durationMs":65000,"parts":[{{"id":"n","kind":"text","text":"A step of note {d}."}},{{"id":"r","kind":"tool","resolved":true,"call":{{"kind":"readFile","path":"notes/synthetic.md"}}}},{{"id":"t","kind":"text","text":"The answer to note {d}."}}]}}}}]}}
            , .{ asked, answer, now, i, i }));
            h.t.settle(0.5);
        }
        try h.status("chat", "idle");
        after = answer;
        h.t.settle(0.5);
        try testing.expectApproxEqAbs(at, try h.y("Paragraph 4 of the synthetic answer."), 1);
    }
    try testing.expect(h.t.containsText(first_step));
    // Theirs ran out of sight, so they folded: only what is read stays open.
    try testing.expect(!h.t.containsText("A step of note 3."));
}

test "ux run: a message on its way from another computer leaves the words being read alone" {
    var h: Harness = undefined;
    const at = try keptOpen(&h);
    defer h.deinit();
    const waiting = try std.json.parseFromSlice(std.json.Value, h.arena.allocator(),
        \\{"items":[],"pendingPrompts":[{"messageId":"far","text":"A synthetic note from a phone","issuedAt":1790985600000}]}
    , .{});
    @import("app_send_feedback.zig").syncRemote(&h.a, "chat", waiting.value);
    try h.expectStill("Paragraph 4 of the synthetic answer.", at);
    try h.status("chat", "working");
    try follow(&h, "a", "far", "A synthetic note from a phone");
    try h.expectStill("Paragraph 4 of the synthetic answer.", at);
    try testing.expect(h.t.containsText(first_step));
}

test "ux run: a message sent before the chat's history is here stays in view when the two arrive together" {
    const text = "An early synthetic note";
    // Sent in a chat that still loads, and in one left and come back to
    // before the engine had the message; without its answer yet, with it
    // being written, and finished.
    for ([_]bool{ false, true }) |away| for ([_][]const u8{ "", "streaming", "complete" }) |answer| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        if (away) try h.long(null, "");
        h.t.settle(1);
        h.a.composer.set(text);
        h.a.send();
        h.t.settle(0.3);
        const id = try h.arena.allocator().dupe(u8, h.a.pending_sends.items[0].message);
        if (away) {
            h.a.replaceCurrent("copy");
            h.t.settle(0.5);
            h.a.replaceCurrent("chat");
            h.t.settle(0.3);
        }
        const alone = try h.y(text);
        try testing.expect(alone > 40 and alone < 160);
        try h.status("chat", if (std.mem.eql(u8, answer, "complete")) "idle" else "working");
        try h.long(id, answer);
        h.t.frame();
        const at = try h.y(text);
        // With the gap that separates it from what is over it now.
        if (@abs(at - alone) > 17) {
            std.debug.print("away {}, answer \"{s}\": at {d}, was at {d}\n", .{ away, answer, at, alone });
            return error.OutOfView;
        }
        try h.expectStill(text, at);
    };
}

test "ux run: a Retry the engine refuses moves nothing, and neither does the next message from elsewhere" {
    // Refused in an answer, or at once with nobody there to answer.
    for ([_]bool{ true, false }) |asked| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        try h.list(&h.a.chats,
            \\[{"id":"chat","deviceId":"d","title":"Tidy the notes","archived":false,"spaceId":"g","cwd":"/work/fieldnotes",
            \\  "config":{"harness":"graff","model":"synthetic/model","reasoning":null,"modelOptions":{},"sandbox":"workspace-write"}}]
        );
        h.a.engine.scene.?.deinit();
        h.a.engine.scene = null;
        if (asked) h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"QueueCommand":{"$err":"synthetic refusal"}}
        , .{});
        try h.turn(.{ .history = 4, .paragraphs = 60 });
        h.t.settle(1);
        h.t.scroll(550, 400, -520);
        h.t.settle(1);
        try h.turn(.{ .status = "complete", .history = 4, .paragraphs = 60 });
        h.t.settle(1);
        const at = try h.y(reading);
        @import("app_run_retry.zig").retry(&h.a, "chat", "a#e", .stall_retry_rejected);
        if (asked) try testing.expectEqual(@as(usize, 1), h.sent("QueueCommand"));
        try h.expectStill(reading, at);
        try h.status("chat", "working");
        try follow(&h, "a", "far", "A synthetic note from another computer");
        try h.expectStill(reading, at);
    }
}

test "ux run: a chat a message was sent into is opened again before its history is here" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try connect(&h);
    try h.status("chat", "working");
    try h.steered(.{});
    h.t.settle(0.5);
    // What the message was sent into is remembered for the chat, and there
    // is nothing of it yet: first empty, then its message alone.
    try h.apply("{\"reset\":[]}");
    h.t.settle(0.5);
    try h.apply(
        \\{"reset":[{"id":"q","role":"user","parts":[{"id":"p","kind":"text","text":"And the synthetic index"}]}]}
    );
    h.t.settle(0.5);
    try testing.expect(h.t.containsText("And the synthetic index"));
    try h.steered(.{ .status = "complete", .rest = 4, .paragraphs = 2 });
    h.t.settle(0.5);
    try testing.expect(h.t.containsText(first_words));
}

test "ux run: a message sent before the chat's history is here is at the top when the history comes first" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try connect(&h);
    h.t.settle(0.5);
    h.a.composer.set("An early synthetic note");
    h.a.send();
    h.t.settle(0.3);
    const id = try h.arena.allocator().dupe(u8, h.a.pending_sends.items[0].message);
    try h.long(null, "");
    h.t.settle(0.5);
    const at = try h.y("An early synthetic note");
    try testing.expect(at > 40 and at < 160);
    try h.long(id, "streaming");
    try h.expectStill("An early synthetic note", at);
}

test "ux run: a message the engine refuses leaves a short chat where it was" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try connect(&h);
    try h.status("chat", "working");
    try h.turn(.{ .paragraphs = 2 });
    h.t.settle(1);
    try h.turn(.{ .status = "complete", .paragraphs = 2 });
    try h.status("chat", "idle");
    h.t.settle(1);
    const at = try h.y("Tidy the synthetic notes");
    h.a.engine.scene.?.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"QueueCommand":{"$err":"synthetic refusal"}}
    , .{});
    h.a.composer.set("A refused synthetic note");
    h.a.send();
    h.t.settle(1);
    try testing.expectApproxEqAbs(at, try h.y("Tidy the synthetic notes"), 1);
    try testing.expectEqualStrings("A refused synthetic note", h.a.composer.text());
}

test "ux run: two chats side by side each keep their sent message at the top" {
    var h: Harness = undefined;
    try h.init(.{ .width = 1500 });
    defer h.deinit();
    try connect(&h);
    try h.turn(.{ .status = "complete", .history = 12, .paragraphs = 20 });
    h.t.settle(1);
    h.a.engine.hold = true;
    h.a.composer.set("A note for the first");
    h.a.send();
    h.t.settle(1);
    h.a.splitOpening(.horizontal, "copy");
    h.t.settle(1);
    h.a.composer.set("A note for the copy");
    h.a.send();
    h.t.settle(1);
    for ([_]?usize{ null, 0, 1 }) |pane| {
        if (pane) |i| h.a.focusPane(i);
        h.t.settle(1);
        for ([_][]const u8{ "A note for the first", "A note for the copy" }) |text| {
            const at = try h.y(text);
            try testing.expect(at > 40 and at < 200);
        }
    }
    // At rest it asks for no more frames.
    try testing.expect(!h.t.ctx.animating);
}

test "ux run: a chat that runs keeps its place when the rest of its history arrives" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try connect(&h);
    try h.status("chat", "working");
    // The engine sends a long chat's last messages first.
    try h.turn(.{ .history = 4, .paragraphs = 3 });
    h.t.settle(1);
    var at = try h.y(first_words);
    try h.turn(.{ .history = 40, .paragraphs = 3 });
    try h.expectStill(first_words, at);
    // Gone back over what is above it, so that the turn is out of view.
    h.t.scroll(550, 400, 900);
    h.t.settle(1);
    at = try h.y(first_words);
    try testing.expect(at > 900);
    try h.turn(.{ .history = 80, .paragraphs = 3 });
    try h.expectStill(first_words, at);
}

test "ux run: a reader at the end of a running turn stays there when the rest of its history arrives" {
    // Drawn as a scene is, and with the glide words are followed with, which
    // would fly through all that arrived.
    for ([_]bool{ true, false }) |offscreen| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        h.a.offscreen = offscreen;
        try h.status("chat", "working");
        try h.turn(.{ .history = 4, .paragraphs = 60 });
        h.t.settle(1);
        h.t.scroll(550, 400, -9000);
        h.t.settle(1);
        const at = try h.y("Paragraph 60 of the synthetic answer.");
        try h.turn(.{ .history = 40, .paragraphs = 60 });
        try h.expectStill("Paragraph 60 of the synthetic answer.", at);
        // And with more words at the same time.
        try h.turn(.{ .history = 80, .paragraphs = 63 });
        h.t.settle(1);
        try testing.expectApproxEqAbs(at, try h.y("Paragraph 63 of the synthetic answer."), 2);
    }
}

test "ux run: a waiting message sent on after a restart goes to the top" {
    for ([_]enum { send, steer }{ .send, .steer }) |how| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        // As the saved window is read back (`app_tab_layout`).
        h.a.seedTranscriptPosition("chat", null, 0, 0, true, true);
        h.a.view.stick_end = false;
        try h.status("chat", if (how == .send) "idle" else "working");
        try h.turn(.{ .status = if (how == .send) "complete" else "streaming", .history = 4, .paragraphs = 60 });
        h.a.transcript.complete = true;
        h.t.settle(1);
        h.t.scroll(550, 400, 300);
        h.t.settle(1);
        try h.list(&h.a.queue,
            \\[{"id":"q","text":"A waiting synthetic note"}]
        );
        h.t.settle(0.5);
        const queue = @import("app_queue.zig");
        if (how == .send) queue.sendNow(&h.a, "q") else queue.steerRowNow(&h.a, "q");
        h.t.settle(0.5);
        try h.list(&h.a.queue, "[]");
        try h.status("chat", "working");
        try follow(&h, "a", "landed", "A waiting synthetic note");
        h.t.settle(1);
        const landed = try h.y("A waiting synthetic note");
        if (landed < 40 or landed > 160) {
            std.debug.print("{t}: landed at {d}\n", .{ how, landed });
            return error.NotAtTheTop;
        }
    }
}

test "ux run: a waiting message the engine doesn't take moves nothing, and neither does the next from elsewhere" {
    const queue = @import("app_queue.zig");
    // Refused, and answered with an error; the last with nobody to ask.
    const replies = [_]?[]const u8{
        \\{"QueueCommand":{},"QueueMessage":{"id":"q"},"SendQueuedMessageNow":{"sent":false},"SteerQueuedMessageNow":{"sent":false}}
        ,
        \\{"QueueCommand":{"$err":"synthetic refusal"},"QueueMessage":{"$err":"synthetic refusal"},"SendQueuedMessageNow":{"$err":"synthetic refusal"},"SteerQueuedMessageNow":{"$err":"synthetic refusal"}}
        ,
        \\{"QueueCommand":{},"QueueMessage":{},"SendQueuedMessageNow":{},"SteerQueuedMessageNow":{}}
        ,
        null,
    };
    for (replies) |reply| for ([_]enum { send, steer_row, steer }{ .send, .steer_row, .steer }) |how| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try connect(&h);
        h.a.engine.scene.?.deinit();
        h.a.engine.scene = null;
        if (reply) |x| h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, x, .{});
        try h.status("chat", "working");
        try h.turn(.{ .history = 4, .paragraphs = 60 });
        h.t.settle(1);
        try h.list(&h.a.queue,
            \\[{"id":"q","text":"A waiting synthetic note"}]
        );
        h.t.settle(0.5);
        switch (how) {
            .send => queue.sendNow(&h.a, "q"),
            .steer_row => queue.steerRowNow(&h.a, "q"),
            .steer => queue.steer(&h.a, "Another synthetic note", &.{}),
        }
        h.t.settle(0.5);
        h.t.scroll(550, 400, -520);
        h.t.settle(1);
        const at = try h.y(reading);
        try h.list(&h.a.queue, "[]");
        try follow(&h, "a", "far", "A synthetic note from another computer");
        h.expectStill(reading, at) catch |err| {
            std.debug.print("{t}, answered {s}\n", .{ how, reply orelse "by nobody" });
            return err;
        };
    };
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
    // The answer still fits: there is nothing below to scroll to.
    h.t.resize(1100, 700);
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
    h.a.settings.applyUiMode(.zen);
    // The project's own folder: nothing to say.
    try h.apply(edited);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("In a separate copy"));
    // A copy graff made. Zen has no git card: the button is on the line.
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

/// Opens the chat that works in graff's copy in Zen and presses its Merge
/// back. The engine's answers wait until `release`.
fn pressMergeBack(h: *Harness) !void {
    h.a.settings.applyUiMode(.zen);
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

/// `edited`, then a question whose answer changes no file and is `now`.
fn askedSince(comptime now: []const u8) []const u8 {
    return edited[0 .. edited.len - 2] ++
        ",{\"id\":\"u2\",\"role\":\"user\",\"parts\":[{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Why two headings?\"}]}," ++
        "{\"id\":\"a2\",\"role\":\"assistant\",\"status\":\"" ++ now ++ "\",\"parts\":[{\"id\":\"t\",\"kind\":\"text\",\"text\":\"The synthetic notes cover two walks.\"}]}]}";
}

/// How many controls are called Merge back, wherever they are.
fn mergeBacks(h: *Harness) usize {
    var n: usize = 0;
    for (h.t.ctx.a11y_items.items) |item| n += @intFromBool(item.role == .button and std.mem.eql(u8, item.label, "Merge back"));
    return n;
}

// A branch name a person chose, not the name of the folder Graff made.
const named_copy =
    \\[ {"id":"copy","deviceId":"d","title":"Tidy a copy","archived":false,"spaceId":"g",
    \\   "cwd":"/work/fieldnotes/.graff/worktrees/harness-ab12","branch":"fix/photo-retry",
    \\   "sourceContext":{"checkoutId":"copy","repoRoot":"/work/fieldnotes/.graff/worktrees/harness-ab12",
    \\                    "cwd":"/work/fieldnotes/.graff/worktrees/harness-ab12","branch":"fix/photo-retry"}} ]
;

/// A label elsewhere, such as in the composer, doesn't name the turn's copy.
fn branchBeside(h: *Harness, line: ui.Rect) !?ui.Rect {
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (node.content != .text or @abs(r.y + r.h / 2 - line.y - line.h / 2) >= 4) continue;
        const tx = node.content.text;
        if (std.mem.indexOf(u8, tx.str, "fix/photo-retry") == null) continue;
        try testing.expect(r.w + 1 >= h.t.ctx.text.width(tx.str, tx.style));
        try testing.expect(r.x >= 0 and r.x + r.w <= h.t.size.w and r.y >= 0 and r.y + r.h <= h.t.size.h);
        return r;
    }
    return null;
}

test "ux next: Zen names the branch on the last turn that changed the copy" {
    var h: Harness = undefined;
    try h.init(.{ .width = 1440 });
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try h.list(&h.a.chats, named_copy);
    h.a.openChat("copy", null);
    for ([_][]const u8{ edited, askedSince("complete") }, 0..) |turn, i| {
        try h.apply(turn);
        h.t.settle(1);
        try testing.expectEqual(@as(usize, 1), drawn(&h, "In a separate copy"));
        const place = h.t.findText("In a separate copy").?;
        const name = (try branchBeside(&h, place)) orelse return error.BranchMissingFromTurn;
        const review = h.button("1 file changed +12 −3 · Review") orelse return error.ReviewMissing;
        const merge = mergeBack(&h) orelse return error.MergeBackMissing;
        try testing.expectEqual(@as(usize, 1), mergeBacks(&h));
        try testing.expectApproxEqAbs(place.y + place.h / 2, review.y + review.h / 2, 4);
        try testing.expect(name.x >= review.x + review.w and name.x + name.w <= merge.x);
        try testing.expect(name.x >= place.x + place.w or name.x + name.w <= place.x);
        if (i == 1) try testing.expect(name.y + name.h < try h.y("Why two headings?"));
        var buttons: usize = 0;
        for (h.t.ctx.a11y_items.items) |item| {
            const r = h.t.ctx.node(item.node_index).rect;
            if (item.role == .button and @abs(r.y + r.h / 2 - place.y - place.h / 2) < 4) buttons += 1;
        }
        try testing.expectEqual(@as(usize, 2), buttons);
    }
}

test "ux next: Zen stops naming the copy's branch as soon as it is merged" {
    var h: Harness = undefined;
    try h.init(.{ .width = 1440 });
    defer h.deinit();
    try h.list(&h.a.chats, named_copy);
    try pressMergeBack(&h);
    try release(&h);
    for ([_]bool{ false, true }) |list_caught_up| {
        if (list_caught_up) {
            try h.list(&h.a.chats,
                \\[{"id":"copy","deviceId":"d","title":"Tidy a copy","spaceId":"g","cwd":"/work/fieldnotes","branch":"main"}]
            );
            h.t.settle(0.3);
        }
        const merged = h.t.findText("Merged back") orelse return error.MergedLineMissing;
        try testing.expect(try branchBeside(&h, merged) == null);
        try testing.expect(!h.t.containsText("In a separate copy"));
        try testing.expectEqual(@as(usize, 0), mergeBacks(&h));
    }
}

test "ux run: a question asked after the work leaves Merge back under the turn that did it" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.a.openChat("copy", null);
    // The copy isn't merged from under an agent that works in it.
    try h.status("copy", "working");
    try h.apply(askedSince("streaming"));
    h.t.settle(0.5);
    try testing.expect(!h.t.hasText("In a separate copy") and mergeBacks(&h) == 0);
    try h.status("copy", "idle");
    try h.apply(askedSince("complete"));
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), mergeBacks(&h));
    const merge = mergeBack(&h) orelse return error.MergeBackMissing;
    try testing.expect(merge.y < try h.y("Why two headings?"));
    h.t.click(merge.x + merge.w / 2, merge.y + merge.h / 2);
    h.t.settle(0.3);
    try testing.expect(h.a.graff_worktree.statusFor("copy") != null);
}

test "ux run: Merge back is one control, on git's card where that is shown and has room" {
    for ([_]struct { @import("motion_rules.zig").UiMode, f32, bool }{
        .{ .zen, 1100, true },
        .{ .design, 1100, true },
        .{ .developer, 1100, false },
        .{ .developer, 640, false },
        .{ .developer, 420, false },
    }) |x| {
        var h: Harness = undefined;
        try h.init(.{ .width = x[1] });
        defer h.deinit();
        h.a.settings.applyUiMode(x[0]);
        h.a.openChat("copy", null);
        try h.apply(edited);
        h.t.settle(1);
        h.t.advance(0.1);
        errdefer std.debug.print("{t} at {d}\n", .{ x[0], x[1] });
        try testing.expectEqual(@as(usize, 1), mergeBacks(&h));
        if (x[1] == 1100) try testing.expect(h.t.hasText("In a separate copy"));
        if (x[1] == 1100) try testing.expectEqual(x[2], mergeBack(&h) != null);
    }
}

test "ux run: Merged back stays when the engine moves the chat to the project's folder, until the next turn" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try pressMergeBack(&h);
    try release(&h);
    try testing.expect(h.t.hasText("Merged back"));
    try h.list(&h.a.chats,
        \\[{"id":"copy","deviceId":"d","title":"Tidy a copy","archived":false,"spaceId":"g","cwd":"/work/fieldnotes"}]
    );
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Merged back"));
    try testing.expectEqual(@as(usize, 0), mergeBacks(&h));
    // What the next turn changes is in the project's own folder.
    try h.status("copy", "working");
    try h.apply(editedAgain("streaming"));
    h.t.settle(0.5);
    try h.status("copy", "idle");
    try h.apply(editedAgain("complete"));
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Merged back") and !h.t.hasText("In a separate copy"));
    try testing.expectEqual(@as(usize, 0), mergeBacks(&h));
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

const newest = "What does the short cut add?";
const sentence = "The trail list reads its lengths from one table, so a distance is the same on the map, in the search results and on the page of each hike. ";
const prose = sentence ++ sentence ++ sentence;

/// Eight old questions with long answers, which break into other lines at
/// every width, then the newest question and its answer of `points`.
fn longAnswers(h: *Harness, now: []const u8, points: usize) !void {
    const ar = h.arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(ar, "{\"reset\":[");
    for (0..8) |i| {
        try out.print(ar, "{{\"id\":\"asked-{d}\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Old question {d}\"}}]}},{{\"id\":\"old-{d}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"", .{ i, i, i });
        for (0..6) |p| try out.print(ar, "Reply {d}.{d}: " ++ prose ++ "\\n\\n", .{ i, p });
        try out.appendSlice(ar, "\"}]},");
    }
    try out.print(ar, "{{\"id\":\"ask\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"{s}\"}}]}},{{\"id\":\"say\",\"role\":\"assistant\",\"status\":\"{s}\",\"durationMs\":4000,\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"", .{ newest, now });
    for (0..points) |p| try out.print(ar, "Point {d}: " ++ prose ++ "\\n\\n", .{p});
    try out.appendSlice(ar, "\"}]}]}");
    try h.apply(out.items);
}

/// Where a reader is on the page, and what has to stay there: the newest
/// question at the top, a point in the middle of its long answer, a
/// paragraph of an older one, or the end of the page.
const Reader = struct {
    h: *Harness,
    text: []const u8,
    end: bool = false,
    at: f32 = 0,

    /// From the top of the page, or from its end.
    fn place(r: *const Reader) ?f32 {
        const page = r.h.t.ctx.rects.get(r.h.a.view.jump_box) orelse return null;
        for (r.h.t.ctx.nodes.items) |n| switch (n.content) {
            // One measured out of sight is not on the page.
            .text => |tx| if (std.mem.startsWith(u8, tx.str, r.text) and n.rect.y > -1000) {
                return if (r.end) page.y + page.h - n.rect.y - n.rect.h else n.rect.y - page.y;
            },
            else => {},
        };
        return null;
    }

    /// Scrolls there, a part of the page at a time: what is far off is not
    /// drawn.
    fn go(r: *Reader, earlier: bool) !void {
        for (0..80) |_| {
            if (r.end) {
                r.h.t.scroll(500, 400, -9000);
            } else {
                // Start at the newest question. A culled older reply is
                // above it, whereas a point in the current answer is below.
                const by: f32 = if (r.place()) |at| 8 - at else if (earlier) 400 else -400;
                if (@abs(by) < 1) break;
                r.h.t.scroll(500, 400, std.math.clamp(by, -400, 400));
            }
            r.h.t.settle(0.2);
        }
        r.h.t.advance(0.3);
        r.at = r.place() orelse return error.NotOnThePage;
    }

    /// It is there now, and in every frame of the next half second.
    fn stays(r: *Reader, what: []const u8) !void {
        for (0..60) |f| {
            const now = r.place();
            if (now == null or @abs(now.? - r.at) > 1) {
                std.debug.print("{s}: \"{s}\" was at {d}, and at {?d} {d} frames later\n", .{ what, r.text, r.at, now, f });
                return error.PageMoved;
            }
            r.h.t.frame();
        }
        r.at = r.place().?;
    }
};

test "ux run: what a reader is at stays there while a panel, the window or the sidebar changes how wide the chat is" {
    const Case = struct { text: []const u8, points: usize = 14, end: bool = false, live: bool = false, earlier: bool = false };
    for ([_]Case{
        // The newest question at the top of the page, its answer under it.
        .{ .text = newest, .points = 1 },
        .{ .text = newest, .points = 1, .live = true },
        .{ .text = newest },
        // The middle of a long answer, an older one, and the page's end.
        .{ .text = "Point 5:" },
        .{ .text = "Point 5:", .live = true },
        .{ .text = "Reply 5.2:", .earlier = true },
        .{ .text = "Point 13:", .end = true },
        .{ .text = "Point 13:", .end = true, .live = true },
    }) |case| {
        var h: Harness = undefined;
        try h.init(.{ .width = 1000 });
        defer h.deinit();
        // Rows out of sight are stood in for, as in a window.
        h.a.offscreen = false;
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"ListCommands":[],"ListSkills":[]}
        , .{});
        h.a.engine.state = .connected;
        try h.status("chat", "working");
        try longAnswers(&h, "streaming", case.points);
        h.t.advance(0.5);
        if (!case.live) {
            try longAnswers(&h, "complete", case.points);
            try h.status("chat", "idle");
            h.t.advance(1);
        }
        var r: Reader = .{ .h = &h, .text = case.text, .end = case.end };
        errdefer std.debug.print("{s}, {d} points, {s}\n", .{ case.text, case.points, if (case.live) "while it runs" else "finished" });
        if (!std.mem.eql(u8, case.text, newest)) try r.go(case.earlier) else r.at = r.place() orelse return error.NotOnThePage;
        try testing.expect(r.at > -1 and r.at < 100);
        const wide = h.t.ctx.rects.get(h.a.view.jump_box).?.w;

        // Changes, opened from the message box: the key is read after the
        // page was built, so that frame builds it again.
        h.a.view.focus_composer = true;
        h.t.settle(0.2);
        h.t.typeText("/diff");
        _ = h.a.engine.pump();
        h.t.settle(0.2);
        try r.stays("typing /diff");
        _ = h.t.shortcut(.{ .key = ui.Shortcut.enter });
        try testing.expect(h.a.panels.host_open);
        try r.stays("Changes opened");
        try testing.expect(h.t.ctx.rects.get(h.a.view.jump_box).?.w < wide - 200);
        @import("app_panels.zig").toggleHost(&h.a);
        h.t.frame();
        try testing.expect(!h.a.panels.host_open);
        try r.stays("Changes closed");
        // The window's edge, dragged in and out again.
        for ([_]f32{ -20, 20 }) |step| {
            for (0..14) |_| {
                h.t.resize(h.t.size.w + step, h.t.size.h);
                const now = r.place();
                if (now == null or @abs(now.? - r.at) > 1) {
                    std.debug.print("a window {d} wide: \"{s}\" was at {d}, now {?d}\n", .{ h.t.size.w, r.text, r.at, now });
                    return error.PageMoved;
                }
            }
            try r.stays(if (step < 0) "a narrower window" else "a wider window");
        }
        for ([_][]const u8{ "the sidebar opened", "the sidebar closed" }) |what| {
            _ = h.t.shortcut(.{ .key = 'b', .cmd = true });
            try r.stays(what);
        }
    }
}

//! Cmd+B while a reply streams: the production shell, frame by frame at
//! 120 Hz, as the sidebar slides and synthetic chunks arrive. Where the
//! chat column is narrower than the conversation width the toggle breaks
//! the text into lines again, at the press (opening) or the slide's end
//! (closing); the reader's place must not move with it.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

const Opts = struct {
    width: f32 = 900,
    height: f32 = 700,
    full_screen: bool = false,
    /// The sidebar starts closed: the first Cmd+B opens it.
    closed: bool = true,
    /// Sentences in the answer just over the live prompt.
    previous: usize = 6,
    /// Sentences the live reply has before the first Cmd+B.
    streamed: usize = 4,
    /// Scrolled to the end, following the reply as it grows.
    following: bool = false,
};

const Shell = struct {
    a: App,
    t: ui.Tester,
    box: u64,
    sent: usize,
    arena: std.heap.ArenaAllocator,

    fn init(h: *Shell, o: Opts) !void {
        @import("theme.zig").registerFonts();
        h.arena = .init(testing.allocator);
        h.sent = 0;
        const alloc = h.arena.allocator();
        h.a = .init(testing.allocator, testing.io, 1);
        // The live path: the reply's glide and veil run as in a window.
        h.a.offscreen = false;
        h.a.dark = true;
        h.a.settings.setText("surface", "opaque");
        h.a.settings.set(.transcript_compact_mode, false);
        try h.a.chats.replace(try std.json.parseFromSliceLeaky(std.json.Value, alloc,
            \\[{"id":"synthetic","deviceId":"d","title":"Synthetic streaming chat","archived":false},
            \\ {"id":"other","deviceId":"d","title":"Other synthetic chat","archived":false}]
        , .{}));
        try h.a.sessions.replace(try std.json.parseFromSliceLeaky(std.json.Value, alloc,
            \\[{"chatId":"synthetic","status":"working","startedAt":"2026-10-03T00:00:00Z","updatedAt":"2026-10-03T00:00:00Z"}]
        , .{}));
        h.a.openChat("synthetic", null);
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(alloc, "{\"reset\":[");
        for (0..6) |i| {
            try out.print(alloc, "{{\"id\":\"u{d}\",\"role\":\"user\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"Synthetic earlier prompt {d}\"}}]}},", .{ i, i });
            try out.print(alloc, "{{\"id\":\"a{d}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"", .{i});
            for (0..(if (i == 5) o.previous else 6)) |_| try out.appendSlice(alloc, "An earlier synthetic answer sentence that wraps over the column a few times. ");
            try out.appendSlice(alloc, "\"}]},");
        }
        try out.appendSlice(alloc,
            \\{"id":"ulive","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic live prompt"}]},
            \\{"id":"alive","role":"assistant","status":"streaming","parts":[{"id":"answer","kind":"text","text":""}]}]}
        );
        try h.a.transcript.apply(try std.json.parseFromSliceLeaky(std.json.Value, alloc, out.items, .{}));
        errdefer h.a.deinit();
        errdefer h.arena.deinit();
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = o.width, .height = o.height, .dark = true });
        errdefer h.t.deinit();
        h.t.dt = 1.0 / 120.0;
        h.box = std.hash.Wyhash.hash(0x5452_414e_5343_5250, "synthetic");
        if (o.full_screen) h.a.setFullScreen(true);
        if (o.closed) h.a.view.sidebar_open = false;
        h.t.settle(1);
        for (0..o.streamed) |_| {
            try h.sentence();
            h.t.frame();
            h.t.frame();
        }
        h.t.settle(1);
        if (o.following) {
            const v = h.viewport() orelse return error.MissingTranscript;
            for (0..12) |_| h.t.scroll(v.x + v.w / 2, v.y + v.h / 2, -300);
            h.t.settle(1);
            if (!(h.t.ctx.scroll_follow.get(h.box) orelse true)) {
                std.debug.print("not following: scroll {d} of {d}\n", .{ h.t.ctx.scroll.get(h.box) orelse -1, h.t.ctx.scroll_max.get(h.box) orelse -1 });
                return error.NotFollowing;
            }
        }
    }

    fn deinit(h: *Shell) void {
        h.t.deinit();
        h.a.deinit();
        h.arena.deinit();
    }

    /// The next chunk of the live reply, as the engine appends it.
    fn sentence(h: *Shell) !void {
        const alloc = h.arena.allocator();
        const live_entry = h.a.transcript.entries.items[h.a.transcript.entries.items.len - 1];
        const text = try std.fmt.allocPrint(alloc, "Streamed sentence {d} about a synthetic layout that wraps across the column. ", .{h.sent});
        h.sent += 1;
        const len = live_entry.parts.items[0].text.items.len + text.len;
        const msg = try std.fmt.allocPrint(alloc, "{{\"append\":[{{\"entry\":\"alive\",\"part\":\"answer\",\"text\":\"{s}\",\"len\":{d}}}]}}", .{ text, len });
        try h.a.transcript.apply(try std.json.parseFromSliceLeaky(std.json.Value, alloc, msg, .{}));
    }

    fn toggle(h: *Shell) void {
        _ = h.t.shortcut(.{ .key = 'b', .cmd = true });
    }

    fn viewport(h: *Shell) ?ui.Rect {
        return h.t.ctx.rects.get(h.box);
    }

    /// The live reply's paragraph as drawn.
    fn live(h: *Shell) ?ui.Rect {
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (std.mem.startsWith(u8, tx.str, "Streamed sentence")) return n.rect,
            else => {},
        };
        return null;
    }

    fn prompt(h: *Shell) ?ui.Rect {
        return h.t.findText("Synthetic live prompt");
    }

    /// One Cmd+B and `frames` frames of the slide and after it, a chunk
    /// every 6th (20 a second), with `check` after each.
    fn slide(h: *Shell, frames: usize, check: anytype) !void {
        h.toggle();
        try check.at(h, 0);
        for (1..frames) |f| {
            if (f % 6 == 0) try h.sentence();
            h.t.frame();
            try check.at(h, f);
        }
        try testing.expect(h.a.view.sidebar_tween == null);
    }
};

const Following = struct {
    label: []const u8,
    fn at(self: Following, h: *Shell, f: usize) !void {
        const v = h.viewport() orelse return error.MissingTranscript;
        const r = h.live() orelse return error.MissingLiveText;
        // The glide trails the newest line by a chunk or two, never more:
        // what the reader follows doesn't drop under the fold.
        if (r.y + r.h > v.y + v.h + 0.5) {
            std.debug.print("{s}, frame {d}: the live reply ends at {d}, past the viewport's end at {d}\n", .{ self.label, f, r.y + r.h, v.y + v.h });
            return error.LiveReplyUnderTheFold;
        }
    }
};

test "Cmd+B while streaming: a reader following the reply keeps its newest line on screen" {
    const cases = [_]struct { o: Opts, label: []const u8 }{
        .{ .o = .{ .following = true, .streamed = 30 }, .label = "window, column re-broken" },
        .{ .o = .{ .following = true, .streamed = 30, .width = 1000, .height = 720, .full_screen = true }, .label = "fullscreen, column re-broken" },
        .{ .o = .{ .following = true, .streamed = 30, .width = 1400, .height = 800 }, .label = "window, column at the cap" },
    };
    for (cases) |case| {
        var h: Shell = undefined;
        try h.init(case.o);
        defer h.deinit();
        const check: Following = .{ .label = case.label };
        // Opening narrows the column at the press; closing widens it at
        // the slide's end.
        try h.slide(60, check);
        try testing.expect(h.a.view.sidebar_width > 0);
        try h.slide(60, check);
        try testing.expectEqual(@as(f32, 0), h.a.view.sidebar_width);
    }
}

const Anchored = struct {
    label: []const u8,
    y: f32,
    fn at(self: Anchored, h: *Shell, f: usize) !void {
        const p = h.prompt() orelse return error.MissingLivePrompt;
        if (@abs(p.y - self.y) > 0.5) {
            std.debug.print("{s}, frame {d}: the live prompt moved from {d} to {d}\n", .{ self.label, f, self.y, p.y });
            return error.LiveTurnMoved;
        }
    }
};

test "Cmd+B while streaming: the live turn stays where the reader sees it" {
    const cases = [_]struct { o: Opts, label: []const u8 }{
        // A long answer over the prompt: re-broken, it is some 300 points
        // taller or shorter, all of it over the live turn.
        .{ .o = .{ .previous = 60 }, .label = "window, short reply" },
        .{ .o = .{ .previous = 60, .streamed = 30 }, .label = "window, long reply" },
        .{ .o = .{ .previous = 60, .streamed = 30, .width = 1000, .height = 720, .full_screen = true }, .label = "fullscreen, long reply" },
        .{ .o = .{ .previous = 60, .streamed = 30, .width = 1400, .height = 800 }, .label = "window, column at the cap" },
    };
    for (cases) |case| {
        var h: Shell = undefined;
        try h.init(case.o);
        defer h.deinit();
        try testing.expect(!(h.t.ctx.scroll_follow.get(h.box) orelse true));
        const check: Anchored = .{ .label = case.label, .y = (h.prompt() orelse return error.MissingLivePrompt).y };
        try h.slide(60, check);
        try h.slide(60, check);
        try testing.expectEqual(@as(f32, 0), h.a.view.sidebar_width);
    }
}

test "Cmd+B while streaming: a reader scrolled up into history keeps their offset" {
    var h: Shell = undefined;
    try h.init(.{ .previous = 60, .streamed = 30 });
    defer h.deinit();
    const v = h.viewport() orelse return error.MissingTranscript;
    for (0..4) |_| h.t.scroll(v.x + v.w / 2, v.y + v.h / 2, 300);
    h.t.settle(1);
    const p = h.prompt() orelse return error.MissingLivePrompt;
    // The live turn is out of sight below: the offset is the reader's.
    try testing.expect(p.y > v.y + v.h);
    const before = h.t.ctx.scroll.get(h.box) orelse return error.MissingTranscript;
    h.toggle();
    try testing.expectEqual(before, h.t.ctx.scroll.get(h.box) orelse return error.MissingTranscript);
}

// `NANO_CMDB_STREAM_FRAMES=dir`: the scripted sequence the before and
// after videos are made of, a PNG a frame: at 60 fps, then each Cmd+B
// again at a quarter speed (frames 1/240 s apart), first with the live
// turn placed at the top, then following the end.
test "Cmd+B while streaming: frames for a video" {
    const dir = std.mem.span(std.c.getenv("NANO_CMDB_STREAM_FRAMES") orelse return error.SkipZigTest);
    var h: Shell = undefined;
    try h.init(.{ .previous = 60, .streamed = 4, .width = 960, .height = 640 });
    defer h.deinit();
    var rec: Rec = .{ .h = &h, .dir = dir, .chunk_at = h.t.time };
    for (0..2) |phase| {
        if (phase == 1) {
            const v = h.viewport() orelse return error.MissingTranscript;
            for (0..8) |_| h.t.scroll(v.x + v.w / 2, v.y + v.h / 2, -300);
        }
        for (0..2) |slow| {
            const dt: f32 = if (slow == 0) 1.0 / 60.0 else 1.0 / 240.0;
            const s: f64 = if (slow == 0) 1 else 0.4;
            try rec.frames(0.5 * s, dt);
            h.toggle();
            try rec.frames(1.0 * s, dt);
            h.toggle();
            try rec.frames(1.0 * s, dt);
        }
    }
    std.debug.print("\n{d} frames in {s}\n", .{ rec.n, dir });
}

const Rec = struct {
    h: *Shell,
    dir: []const u8,
    chunk_at: f64,
    n: usize = 0,

    fn frames(r: *Rec, seconds: f64, dt: f32) !void {
        r.h.t.dt = dt;
        const end = r.h.t.time + seconds;
        while (r.h.t.time < end) {
            // 20 chunks a second by the clock, at either speed.
            if (r.h.t.time >= r.chunk_at) {
                try r.h.sentence();
                r.chunk_at = r.h.t.time + 0.05;
            }
            r.h.t.frame();
            try r.h.t.screenshot(try std.fmt.allocPrint(r.h.arena.allocator(), "{s}/f{d:0>5}.png", .{ r.dir, r.n }));
            r.n += 1;
        }
    }
};

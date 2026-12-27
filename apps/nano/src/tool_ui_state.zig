//! Bounded, per-window tool motion and access-map selection. No global
//! state, wall-clock timers, transcript copies or personal data.
const std = @import("std");
const rows = @import("tool_rows.zig");
const Allocator = std.mem.Allocator;

pub const max_rows = 1024;
pub const max_folds = 256;

pub fn key(chat: ?[]const u8, entry: []const u8, part: []const u8) u64 {
    var h = std.hash.Wyhash.init(0);
    for ([_][]const u8{ chat orelse "", entry, part }) |s| {
        h.update(std.mem.asBytes(&s.len));
        h.update(s);
    }
    return h.final();
}

pub const Row = struct {
    /// Only a tool observed live gets an honest timer/reveal. History
    /// already resolved on first observation remains static on remount.
    started: ?f64 = null,
    reveal: ?f64 = null,
    resolved: bool = false,
    touched: f64 = 0,

    pub fn elapsed(r: Row, now: f64) ?u64 {
        const start = r.started orelse return null;
        return @intFromFloat(@max(now - start, 0) * 1000);
    }
};

pub const Fold = struct {
    /// The run already drawn as individual rows in this compact work fold.
    /// A second run below it mustn't collapse the first under the reader.
    live_rows: ?u64 = null,
    open: bool = false,
    initialized: bool = false,
    from: f32 = 0,
    target: f32 = 0,
    started: f64 = 0,
    /// Measured natural content height, independent of the clipping box.
    natural: f32 = 0,
    touched: f64 = 0,

    pub fn height(f: *const Fold, now: f64, reduced: bool) f32 {
        if (reduced or now - f.started >= 0.140) return f.target;
        const t = rows.easeOutQuint(@floatCast((now - f.started) / 0.140));
        return f.from + (f.target - f.from) * t;
    }

    pub fn update(f: *Fold, open: bool, natural: f32, now: f64, reduced: bool) void {
        f.touched = now;
        if (natural > 0) f.natural = natural;
        const target: f32 = if (open) f.natural else 0;
        if (!f.initialized) {
            f.* = .{ .open = open, .initialized = true, .from = target, .target = target, .natural = f.natural, .started = now - 1, .touched = now };
        } else if (open != f.open or @abs(target - f.target) > 0.5) {
            f.from = f.height(now, reduced);
            f.target = target;
            f.open = open;
            f.started = now;
        }
    }

    pub fn animating(f: *const Fold, now: f64, reduced: bool) bool {
        return !reduced and now - f.started < 0.140 and @abs(f.target - f.from) > 0.5;
    }
};

/// A chat's last reply around the end of its turn: what keeps the words
/// being read where they are while the steps above them fold.
pub const Settle = struct {
    /// How long the words are held: the fold's 140 ms and the frame after.
    pub const hold: f64 = 0.2;

    /// The reply (`replyKey`), 0 when the last message isn't one.
    reply: u64 = 0,
    /// Its turn still ran in the last frame drawn.
    live: bool = false,
    /// The first block of the reply in view: its part, its place in it, and
    /// its box in the last layout.
    part: u64 = 0,
    block: usize = 0,
    box: u64 = 0,
    /// The reply's first part, and the boxes it and the steps start at:
    /// the first steps, and those it is written under.
    first: u64 = 0,
    words: u64 = 0,
    top: u64 = 0,
    steps: u64 = 0,
    /// The reader scrolled while this reply was streaming.
    scrolled: bool = false,
    /// Steps being read stay open until the page moves to a later message.
    kept: bool = false,
    /// Replies before the last whose steps stay open for the same reason:
    /// the message after them came from elsewhere, and the page stayed.
    earlier: [16]u64 = @splat(0),
    /// This frame closes those, without motion.
    closing: bool = false,
    closed_in: u64 = 0,
    /// Until when the box is held `y` below the transcript's top.
    until: f64 = 0,
    /// The first frame after that is held too (`tick`).
    late: bool = false,
    y: f32 = 0,
    /// The reader was at the end: the end is held rather than a block.
    at_end: bool = false,
    /// It followed the end, and does again after.
    follow: bool = false,
    /// The frame `y` last took the wheel in.
    frame: u64 = 0,
    /// The frame the steps start to fold in, and their own height then.
    folds_in: u64 = 0,
    steps_h: f32 = 0,
    /// Extra room above a reader's first turn. Its steps folded by more
    /// than the scroll box could scroll back, so the answer needed this
    /// much space to stay in place.
    inset: f32 = 0,

    /// Scrolling down consumes the inset before advancing through the
    /// document. Never leave empty space to scroll back to.
    pub fn consumeInset(s: *Settle, offset: f32) f32 {
        if (s.until != 0) return 0;
        const used = std.math.clamp(offset, 0, s.inset);
        s.inset -= used;
        return used;
    }

    pub fn replyKey(entry: []const u8) u64 {
        return std.hash.Wyhash.hash(0x5345_5454, entry) | 1;
    }

    /// Before each frame's rows. The steps reach their last height in the
    /// first frame after the hold, which can come long after the one before
    /// it on a busy computer: the words are held in that one too.
    pub fn tick(s: *Settle, now: f64) void {
        if (s.until == 0 or now < s.until or s.late) return;
        s.late = true;
        s.until = now + 0.001;
    }

    /// Goes on to `reply`. `moves`: the page goes to a message, so nobody
    /// reads what is above it. Steps left open there close, and so do those
    /// that still fold or would now: they would take the message along.
    pub fn next(s: *Settle, reply: u64, moves: bool, frame: u64) void {
        if (s.closed_in != frame) {
            if (s.closing) s.earlier = @splat(0);
            s.closing = false;
        }
        if (if (moves) s.kept or s.until != 0 or (s.live and s.reply != reply) else s.kept and s.reply != reply) {
            s.kept = false;
            s.until = 0;
            std.mem.copyBackwards(u64, s.earlier[1..], s.earlier[0 .. s.earlier.len - 1]);
            s.earlier[0] = s.reply;
        }
        if (moves and !std.mem.allEqual(u64, &s.earlier, 0)) {
            s.closing = true;
            s.closed_in = frame;
        }
        if (moves) s.inset = 0;
        if (s.reply != reply) s.* = .{ .reply = reply, .earlier = s.earlier, .closing = s.closing, .closed_in = s.closed_in, .inset = s.inset };
    }

    /// Whether `entry`'s steps stay open under its finished turn.
    pub fn keeps(s: *const Settle, entry: []const u8) bool {
        const reply = replyKey(entry);
        return (s.kept and s.reply == reply) or (!s.closing and std.mem.indexOfScalar(u64, &s.earlier, reply) != null);
    }

    /// Whether they close in this frame.
    pub fn closes(s: *const Settle, entry: []const u8) bool {
        return s.closing and std.mem.indexOfScalar(u64, &s.earlier, replyKey(entry)) != null;
    }

    /// Whether `entry`'s steps look as they did while it ran.
    pub fn asLive(s: *const Settle, entry: []const u8, now: f64) bool {
        return s.keeps(entry) or (s.reply == replyKey(entry) and now < s.until);
    }
};

/// Fold when the steps and the answer start in view, even on a first
/// turn with no scroll space. Further into the work, protect the reader's
/// place if the page can't scroll back enough to hold the answer still.
pub fn keepStepsAboveAnswer(steps_top: f32, scrolled: f32, steps_h: f32) bool {
    return steps_top < 0 and scrolled < steps_h;
}

test "steps kept open stay so until the page moves on to a later message" {
    const of = Settle.replyKey;
    var s: Settle = .{ .reply = of("one"), .kept = true };
    // A message from elsewhere and its answer: the page stays.
    s.next(0, false, 1);
    s.next(of("two"), false, 2);
    try std.testing.expect(s.keeps("one") and !s.keeps("two") and !s.closes("one"));
    try std.testing.expect(s.asLive("one", 0));
    s.kept = true;
    s.next(0, false, 3);
    try std.testing.expect(s.keeps("one") and s.keeps("two"));
    // One that moves it: both close, for all of one frame.
    for (0..2) |_| {
        s.next(0, true, 4);
        try std.testing.expect(s.closes("one") and s.closes("two"));
        try std.testing.expect(!s.keeps("one") and !s.keeps("two"));
    }
    s.next(of("three"), true, 5);
    try std.testing.expect(!s.closes("one") and !s.keeps("one"));
    // Sent under a reply that is still the last one.
    s.kept = true;
    s.next(of("three"), true, 6);
    try std.testing.expect(s.closes("three") and !s.keeps("three"));
}

test "steps still folding close at once when the page moves on, and nothing is held" {
    const of = Settle.replyKey;
    var s: Settle = .{ .reply = of("one"), .until = 10.2 };
    s.next(of("one"), false, 1);
    try std.testing.expect(s.asLive("one", 10.1) and !s.closes("one"));
    s.next(of("one"), true, 2);
    try std.testing.expect(s.closes("one") and !s.asLive("one", 10.1) and s.until == 0);
    // The turn ended with the message that moves the page, and its answer.
    s = .{ .reply = of("one"), .live = true };
    s.next(of("two"), true, 3);
    try std.testing.expect(s.closes("one") and !s.closes("two"));
}

test "words are held through the first frame after the hold, however late" {
    var s: Settle = .{ .until = 10.2 };
    s.tick(10.1);
    try std.testing.expect(!s.late and s.until == 10.2);
    s.tick(13);
    try std.testing.expect(13 < s.until);
    // The one after that lets them go.
    s.tick(13.008);
    try std.testing.expect(13.008 >= s.until);
}

test "visible work folds above the answer unless the reader is partway through it with no room to scroll back" {
    try std.testing.expect(!keepStepsAboveAnswer(80, 0, 240));
    try std.testing.expect(!keepStepsAboveAnswer(0, 60, 240));
    try std.testing.expect(!keepStepsAboveAnswer(-20, 300, 240));
    try std.testing.expect(!keepStepsAboveAnswer(-20, 240, 240));
    try std.testing.expect(keepStepsAboveAnswer(-20, 239, 240));
}

pub const State = struct {
    rows: std.AutoHashMapUnmanaged(u64, Row) = .empty,
    folds: std.AutoHashMapUnmanaged(u64, Fold) = .empty,
    /// By transcript (its scroll box), one each.
    settles: std.AutoHashMapUnmanaged(u64, Settle) = .empty,
    veils: @import("veil.zig").Store = .{},
    access_chat: ?[]u8 = null,
    selected_agent: usize = 0,
    selected_tool: ?@import("tool_access.zig").Family = null,
    selected_call: ?u64 = null,
    map_scroll: f32 = 0,
    agent_scroll: f32 = 0,
    maps: std.AutoHashMapUnmanaged(u64, @import("tool_access_cache.zig").Cache) = .empty,

    pub fn deinit(s: *State, a: Allocator) void {
        s.rows.deinit(a);
        s.folds.deinit(a);
        s.settles.deinit(a);
        s.veils.deinit(a);
        var maps = s.maps.valueIterator();
        while (maps.next()) |map| map.deinit();
        s.maps.deinit(a);
        if (s.access_chat) |id| a.free(id);
    }

    pub fn accessMap(s: *State, a: Allocator, chat: []const u8, now: f64) ?*@import("tool_access_cache.zig").Cache {
        const id = key(chat, "tool-access", "snapshot");
        if (s.maps.getPtr(id)) |map| {
            map.touched = now;
            return map;
        }
        if (s.maps.count() == 8) {
            var oldest: ?u64 = null;
            var touched = std.math.inf(f64);
            var it = s.maps.iterator();
            while (it.next()) |item| if (item.value_ptr.touched < touched) {
                oldest = item.key_ptr.*;
                touched = item.value_ptr.touched;
            };
            if (oldest) |old| if (s.maps.fetchRemove(old)) |removed| {
                var cache = removed.value;
                cache.deinit();
            };
        }
        s.maps.put(a, id, .{ .touched = now }) catch return null;
        return s.maps.getPtr(id);
    }

    pub fn observe(s: *State, a: Allocator, id: u64, resolved: bool, live: bool, now: f64, delay: f64) Row {
        if (s.rows.getPtr(id)) |r| {
            r.resolved = resolved;
            r.touched = now;
            return r.*;
        }
        // Settled history does not need a clock slot. Under capacity
        // pressure never evict a row touched this frame: that would replay
        // arrivals forever in a large transcript.
        if (resolved or !evict(Row, &s.rows, max_rows, now)) return .{ .resolved = resolved, .touched = now };
        const r: Row = .{ .started = if (live and !resolved) now else null, .reveal = if (live) now + delay else null, .resolved = resolved, .touched = now };
        s.rows.put(a, id, r) catch {};
        return r;
    }

    pub fn fold(s: *State, a: Allocator, id: u64, open: bool, natural: f32, now: f64, reduced: bool) Fold {
        if (s.folds.getPtr(id)) |f| {
            f.update(open, natural, now, reduced);
            return f.*;
        }
        var f: Fold = .{ .initialized = true, .started = now - 1 };
        f.update(open, natural, now, reduced);
        if (!open or !evict(Fold, &s.folds, max_folds, now)) return f;
        s.folds.put(a, id, f) catch {};
        return f;
    }

    pub fn openAccess(s: *State, a: Allocator, chat: []const u8) void {
        if (s.access_chat) |old| {
            if (std.mem.eql(u8, old, chat)) return;
        }
        const owned = a.dupe(u8, chat) catch return;
        if (s.access_chat) |old| a.free(old);
        s.access_chat = owned;
        s.selected_agent = 0;
        s.selected_tool = null;
        s.selected_call = null;
        s.map_scroll = 0;
        s.agent_scroll = 0;
    }
};

fn evict(comptime T: type, map: *std.AutoHashMapUnmanaged(u64, T), cap: usize, now: f64) bool {
    if (map.count() < cap) return true;
    var oldest: ?u64 = null;
    var at: f64 = std.math.inf(f64);
    var it = map.iterator();
    while (it.next()) |e| if (e.value_ptr.touched < at) {
        at = e.value_ptr.touched;
        oldest = e.key_ptr.*;
    };
    if (at >= now - 1) return false;
    if (oldest) |id| return map.remove(id);
    return false;
}

test "history is static, live timers survive remount and motion state is bounded" {
    const t = std.testing;
    var s: State = .{};
    defer s.deinit(t.allocator);
    const history = s.observe(t.allocator, 1, true, false, 1, 0);
    try t.expectEqual(@as(?f64, null), history.started);
    try t.expectEqual(@as(?f64, null), history.reveal);
    _ = s.observe(t.allocator, 2, false, true, 2, 0);
    const remount = s.observe(t.allocator, 2, false, true, 5, 0);
    try t.expectEqual(@as(?u64, 3000), remount.elapsed(5));
    _ = s.observe(t.allocator, 2, true, false, 6, 0);
    for (3..max_rows + 20) |i| _ = s.observe(t.allocator, @intCast(i), false, true, 10, 0);
    const retained = s.rows.get(3).?.reveal;
    for (3..max_rows + 20) |i| _ = s.observe(t.allocator, @intCast(i), false, true, 10.1, 0);
    try t.expectEqual(retained, s.rows.get(3).?.reveal);
    try t.expect(s.rows.count() <= max_rows);
    try t.expect(s.rows.get(1) == null);
}

test "fold keeps content mounted through closing and snaps for reduced motion" {
    var f: Fold = .{};
    f.update(true, 120, 0, false);
    f.update(false, 120, 1, false);
    try std.testing.expect(f.animating(1.05, false));
    try std.testing.expect(f.height(1.05, false) > 0);
    try std.testing.expectEqual(@as(f32, 0), f.height(1.05, true));
    try std.testing.expectEqual(@as(f32, 0), f.height(1.2, false));
    try std.testing.expect(!f.animating(2, false));
}

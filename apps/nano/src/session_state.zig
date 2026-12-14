//! What a session's row, tab and pane caption say about its run, as one
//! rule (DESIGN.md "Status is honest"). `workspace.markOf` is the rule the
//! Rust crates share (`display_status`, protocol/desktop/rules.json); this
//! one is stricter about success: a settled run reads as finished only
//! when this client saw a new successful-turn marker (`lastCompletedTurn`)
//! arrive since the chat was last seen, the same evidence the completion
//! notification needs (session_alert.zig). A stop, cancel or expiry moves
//! the run to idle without a new marker, so its unseen partial reply reads
//! as unread, never as done.
const std = @import("std");
const Allocator = std.mem.Allocator;
const workspace = @import("workspace.zig");

pub const State = enum {
    /// A question waits on the person.
    needs_you,
    /// The run failed, and the chat hasn't been seen since.
    failed,
    working,
    /// The person asked a working run to stop (app_optimistic.zig
    /// `interruptChat`) and it hasn't settled yet: still running, on its
    /// way out, neither working on nor finished.
    stopping,
    /// The run was working when the app last heard from it, longer ago than
    /// its heartbeat allows (`quiet_ms`): its outcome is unknown.
    stale,
    /// A successful turn finished since the chat was last seen.
    finished,
    /// Something new to read whose outcome isn't known to be a success.
    unread,
    idle,
};

/// What a state looks like wherever it is drawn: the sidebar's rows, the
/// tab strip and the fullscreen pane captions all read this one table.
pub const Glyph = enum { none, spinner, square, dot, question, warning, ring, check };
pub const Role = enum { none, accent, danger, success, muted };
pub const Look = struct { glyph: Glyph, role: Role, label: ?[]const u8 };

pub fn look(s: State) Look {
    return switch (s) {
        .needs_you => .{ .glyph = .question, .role = .accent, .label = "Needs you" },
        .failed => .{ .glyph = .warning, .role = .danger, .label = "Failed" },
        .working => .{ .glyph = .spinner, .role = .muted, .label = "Working" },
        // The composer's Stopping badge draws the same small square.
        .stopping => .{ .glyph = .square, .role = .muted, .label = "Stopping" },
        .stale => .{ .glyph = .dot, .role = .muted, .label = "No update" },
        .finished => .{ .glyph = .check, .role = .success, .label = "Done" },
        .unread => .{ .glyph = .ring, .role = .accent, .label = "Unread" },
        .idle => .{ .glyph = .none, .role = .none, .label = null },
    };
}

/// How loudly a state asks to be looked at: a surface that stands for
/// several sessions (a workspace tab, a pane's tab group) shows its loudest.
/// Needs you outranks everything.
pub fn rank(s: State) u8 {
    return switch (s) {
        .needs_you => 7,
        .failed => 6,
        .working => 5,
        .stopping => 4,
        .stale => 3,
        .finished => 2,
        .unread => 1,
        .idle => 0,
    };
}

pub fn louder(a: State, b: State) State {
    return if (rank(b) > rank(a)) b else a;
}

/// A question or a failure: what "Needs you" collects and ⇧⌘J visits.
pub fn wantsYou(s: State) bool {
    return s == .needs_you or s == .failed;
}

/// ⇧⌘J: the next session after `current` in the sidebar's order, wrapping
/// at the end, that wants the person (a question or a failure). Null when
/// no other one does; `current` is null when the open chat isn't listed.
pub fn nextNeedingYou(states: []const State, current: ?usize) ?usize {
    const n = states.len;
    if (n == 0) return null;
    const start = if (current) |at| at + 1 else 0;
    // Every other session once, the current one last of all and not at all.
    const span = if (current != null) n - 1 else n;
    for (0..span) |offset| {
        const i = (start + offset) % n;
        if (wantsYou(states[i])) return i;
    }
    return null;
}

/// How a session row's "N queued" chip shares its line with the title.
/// The title comes first: it keeps `queue_title_min_w` (all of it when it
/// is shorter) and the chip steps down to fit what is left, "2 queued",
/// then "2", then nothing. Whenever the chip isn't showing its words, the
/// row's tooltip says them.
pub const QueueChip = enum { full, count, hidden };
pub const QueueFit = struct { chip: QueueChip, title_w: f32 };

/// About a dozen characters of a 13-point title.
pub const queue_title_min_w: f32 = 80;

/// `room`: the width the title and the chip share. `title_w`: the whole
/// title's width. `full_w` and `count_w`: each chip form's width, its gap
/// included. The title's width out is all of `room` the chip leaves.
pub fn queueFit(room: f32, title_w: f32, full_w: f32, count_w: f32) QueueFit {
    const r = @max(0, room);
    const keep = @min(@max(0, title_w), queue_title_min_w);
    if (r - full_w >= keep) return .{ .chip = .full, .title_w = r - full_w };
    if (r - count_w >= keep) return .{ .chip = .count, .title_w = r - count_w };
    return .{ .chip = .hidden, .title_w = r };
}

/// How the last settle of a run ended, as far as this client saw it.
pub const Outcome = enum { unknown, succeeded, stopped };

pub const Evidence = struct {
    outcome: Outcome = .unknown,
    /// The session row's `updatedAt` when the outcome was seen.
    at_ms: i64 = 0,
};

/// A session row as the tracker remembers it.
pub const Seen = struct {
    status: workspace.Status,
    marker: ?[]const u8 = null,
};

/// One step of the tracker: what `current` says about the last settle,
/// given the row seen before it. A first sighting proves nothing (a boot
/// or a replay); a new marker is a successful turn; an active run that
/// settles without one was stopped, cancelled, expired or failed.
pub fn advance(previous: ?Seen, evidence: Evidence, current: Seen, updated_ms: i64) Evidence {
    const before = previous orelse return .{};
    if (current.marker) |turn| {
        if (before.marker == null or !std.mem.eql(u8, turn, before.marker.?)) return .{ .outcome = .succeeded, .at_ms = updated_ms };
    }
    const was_active = before.status == .working or before.status == .awaiting_input;
    const settled = current.status == .idle or current.status == .errored;
    if (was_active and settled) return .{ .outcome = .stopped, .at_ms = updated_ms };
    return evidence;
}

/// A settled, unseen run reads as finished only on evidence of a success
/// that came after the chat was last seen.
pub fn succeededUnseen(chat: workspace.Chat, evidence: Evidence) bool {
    return evidence.outcome == .succeeded and evidence.at_ms > chat.last_seen_ms;
}

/// How long a working run may go unheard before it reads as stale. The
/// engine restamps a live run's row every 15 s whatever the run is doing
/// (`touch_session` on the liveness heartbeat, crates/engine/src/sessions.rs),
/// so this is three missed beats: the engine or the link to it is gone.
pub const quiet_ms = workspace.stale_ms;

/// The state of one session. `question` is a question the transcript still
/// holds open (app_question.zig `needsInput`); `stopping` is a stop this
/// client asked for and hasn't seen land (app_optimistic.zig `isStopping`).
pub fn of(chat: workspace.Chat, session: ?workspace.Session, evidence: Evidence, question: bool, stopping: bool, now_ms: i64) State {
    if (question) return .needs_you;
    const row = session orelse return .idle;
    return switch (row.status) {
        // A question waits on the person however long that takes.
        .awaiting_input => .needs_you,
        // A quiet run's outcome is unknown, stop asked for or not.
        .working => if (now_ms - row.updated_ms > quiet_ms) .stale else if (stopping) .stopping else .working,
        .errored => if (workspace.unseen(chat)) .failed else .idle,
        .idle => if (!workspace.unseen(chat)) .idle else if (succeededUnseen(chat, evidence)) .finished else .unread,
    };
}

/// Every session row's last sighting and evidence, owned apart from the
/// session list's arena (which each update replaces).
pub const Tracker = struct {
    rows: std.StringHashMapUnmanaged(Entry) = .empty,

    const Entry = struct {
        status: workspace.Status,
        marker: ?[]u8,
        evidence: Evidence,
    };

    pub fn deinit(t: *Tracker, gpa: Allocator) void {
        var it = t.rows.iterator();
        while (it.next()) |e| {
            gpa.free(e.key_ptr.*);
            if (e.value_ptr.marker) |m| gpa.free(m);
        }
        t.rows.deinit(gpa);
    }

    pub fn evidence(t: *const Tracker, chat_id: []const u8) Evidence {
        return if (t.rows.get(chat_id)) |e| e.evidence else .{};
    }

    /// Take in one snapshot of the session list.
    pub fn observe(t: *Tracker, gpa: Allocator, sessions: []const workspace.Session) void {
        for (sessions) |s| t.observeOne(gpa, s) catch {};
    }

    fn observeOne(t: *Tracker, gpa: Allocator, s: workspace.Session) !void {
        const current: Seen = .{ .status = s.status, .marker = s.last_completed_turn };
        if (t.rows.getPtr(s.chat_id)) |e| {
            const next = advance(.{ .status = e.status, .marker = e.marker }, e.evidence, current, s.updated_ms);
            const changed = if (current.marker) |m| e.marker == null or !std.mem.eql(u8, m, e.marker.?) else e.marker != null;
            if (changed) {
                const owned: ?[]u8 = if (current.marker) |m| try gpa.dupe(u8, m) else null;
                if (e.marker) |old| gpa.free(old);
                e.marker = owned;
            }
            e.status = s.status;
            e.evidence = next;
            return;
        }
        const key = try gpa.dupe(u8, s.chat_id);
        errdefer gpa.free(key);
        const marker: ?[]u8 = if (current.marker) |m| try gpa.dupe(u8, m) else null;
        errdefer if (marker) |m| gpa.free(m);
        try t.rows.put(gpa, key, .{ .status = s.status, .marker = marker, .evidence = advance(null, .{}, current, s.updated_ms) });
    }
};

const testing = std.testing;

const now: i64 = 1_800_000_000_000;

fn chatAt(last_message_ms: i64, last_seen_ms: i64) workspace.Chat {
    return .{ .id = "synthetic", .title = null, .space_id = null, .archived = false, .preview = null, .harness = null, .model = null, .cwd = null, .last_message_ms = last_message_ms, .last_seen_ms = last_seen_ms };
}

fn sessionRow(status: workspace.Status, updated_ms: i64, marker: ?[]const u8) workspace.Session {
    return .{ .chat_id = "synthetic", .status = status, .updated_ms = updated_ms, .last_completed_turn = marker };
}

/// Feed the tracker a run of snapshots of one synthetic session.
fn track(steps: []const workspace.Session) !Evidence {
    var t: Tracker = .{};
    defer t.deinit(testing.allocator);
    for (steps) |s| t.observe(testing.allocator, &.{s});
    return t.evidence("synthetic");
}

test "queued chip fit: the title keeps its minimum and the chip steps down full, count, hidden" {
    // A long title (150) beside "2 queued" (56) or "2" (20), gaps included.
    try testing.expectEqual(QueueFit{ .chip = .full, .title_w = 244 }, queueFit(300, 150, 56, 20));
    try testing.expectEqual(QueueFit{ .chip = .full, .title_w = 80 }, queueFit(136, 150, 56, 20));
    try testing.expectEqual(QueueFit{ .chip = .count, .title_w = 89 }, queueFit(109, 150, 56, 20));
    try testing.expectEqual(QueueFit{ .chip = .count, .title_w = 80 }, queueFit(100, 150, 56, 20));
    try testing.expectEqual(QueueFit{ .chip = .hidden, .title_w = 90 }, queueFit(90, 150, 56, 20));
    try testing.expectEqual(QueueFit{ .chip = .hidden, .title_w = 0 }, queueFit(-12, 150, 56, 20));
    // A short title needs only its own width: the whole chip still fits.
    try testing.expectEqual(QueueFit{ .chip = .full, .title_w = 53 }, queueFit(109, 40, 56, 20));
    // Every width: a shown chip never leaves the title under its minimum or
    // spills past the room, and a wider row never shows a smaller form.
    var last: QueueChip = .hidden;
    var room: f32 = 0;
    while (room <= 400) : (room += 0.5) {
        const fit = queueFit(room, 150, 56, 20);
        const chip_w: f32 = switch (fit.chip) {
            .full => 56,
            .count => 20,
            .hidden => 0,
        };
        if (fit.chip != .hidden) try testing.expect(fit.title_w >= queue_title_min_w);
        try testing.expectApproxEqAbs(room, fit.title_w + chip_w, 0.001);
        try testing.expect(@backingInt(fit.chip) <= @backingInt(last));
        last = fit.chip;
    }
    try testing.expectEqual(QueueChip.full, last);
}

test "session state: a successful turn finished unseen reads as finished" {
    const ev = try track(&.{ sessionRow(.working, now - 9_000, "turn-1"), sessionRow(.idle, now - 1_000, "turn-2") });
    try testing.expectEqual(Outcome.succeeded, ev.outcome);
    try testing.expectEqual(State.finished, of(chatAt(now - 1_500, now - 60_000), sessionRow(.idle, now - 1_000, "turn-2"), ev, false, false, now));
}

test "session state: a stopped run with an unseen partial reply is unread, not finished" {
    // Working on a later turn, then settled with the earlier marker: a stop.
    const ev = try track(&.{ sessionRow(.idle, now - 90_000, "turn-1"), sessionRow(.working, now - 9_000, "turn-1"), sessionRow(.idle, now - 1_000, "turn-1") });
    try testing.expectEqual(Outcome.stopped, ev.outcome);
    try testing.expectEqual(State.unread, of(chatAt(now - 1_500, now - 60_000), sessionRow(.idle, now - 1_000, "turn-1"), ev, false, false, now));
}

test "session state: a settled run first seen at boot proves nothing" {
    const ev = try track(&.{sessionRow(.idle, now - 1_000, "turn-1")});
    try testing.expectEqual(Outcome.unknown, ev.outcome);
    try testing.expectEqual(State.unread, of(chatAt(now - 1_500, now - 60_000), sessionRow(.idle, now - 1_000, "turn-1"), ev, false, false, now));
}

test "session state: a success from before the chat was last seen does not mark a later message" {
    const ev: Evidence = .{ .outcome = .succeeded, .at_ms = now - 50_000 };
    // Seen after the success; a message arrived after that without a run.
    try testing.expectEqual(State.unread, of(chatAt(now - 1_000, now - 40_000), sessionRow(.idle, now - 50_000, "turn-1"), ev, false, false, now));
    try testing.expect(!succeededUnseen(chatAt(now - 1_000, now - 40_000), ev));
    try testing.expect(succeededUnseen(chatAt(now - 1_000, now - 60_000), ev));
}

test "session state: only a known success after the last look reads as finished" {
    const chat = chatAt(now - 1_000, now - 50_000);
    const settled = sessionRow(.idle, now - 1_000, "turn-1");
    // A success at the very moment the chat was last seen was seen.
    try testing.expectEqual(State.unread, of(chat, settled, .{ .outcome = .succeeded, .at_ms = now - 50_000 }, false, false, now));
    try testing.expectEqual(State.finished, of(chat, settled, .{ .outcome = .succeeded, .at_ms = now - 49_999 }, false, false, now));
    try testing.expectEqual(State.unread, of(chat, settled, .{ .outcome = .unknown, .at_ms = now - 1_000 }, false, false, now));
    try testing.expectEqual(State.unread, of(chat, settled, .{ .outcome = .stopped, .at_ms = now - 1_000 }, false, false, now));
}

test "session state: a failed run is failed until seen, then idle" {
    const ev = try track(&.{ sessionRow(.working, now - 9_000, null), sessionRow(.errored, now - 1_000, null) });
    try testing.expectEqual(Outcome.stopped, ev.outcome);
    try testing.expectEqual(State.failed, of(chatAt(now - 1_500, now - 60_000), sessionRow(.errored, now - 1_000, null), ev, false, false, now));
    try testing.expectEqual(State.idle, of(chatAt(now - 1_500, now - 500), sessionRow(.errored, now - 1_000, null), ev, false, false, now));
}

test "session state: a seen chat is idle whatever the evidence" {
    const ev: Evidence = .{ .outcome = .succeeded, .at_ms = now - 1_000 };
    try testing.expectEqual(State.idle, of(chatAt(now - 1_500, now - 500), sessionRow(.idle, now - 1_000, "turn-2"), ev, false, false, now));
    try testing.expectEqual(State.idle, of(chatAt(0, 0), null, .{}, false, false, now));
}

test "session state: heartbeats and the idle reaper keep the evidence" {
    // A parked run's heartbeats restamp the idle row; the reaper ends it as
    // idle again. Neither is a new settle.
    const ev = try track(&.{ sessionRow(.working, now - 90_000, null), sessionRow(.idle, now - 60_000, "turn-1"), sessionRow(.idle, now - 45_000, "turn-1"), sessionRow(.idle, now - 1_000, "turn-1") });
    try testing.expectEqual(Outcome.succeeded, ev.outcome);
    try testing.expectEqual(now - 60_000, ev.at_ms);
}

test "session state: a queued follow-up that is stopped undoes the earlier success" {
    // Turn 2 succeeded, the queued follow-up started at once (seen working
    // with marker 2), then it was stopped.
    const ev = try track(&.{ sessionRow(.working, now - 90_000, "turn-1"), sessionRow(.working, now - 30_000, "turn-2"), sessionRow(.idle, now - 1_000, "turn-2") });
    try testing.expectEqual(Outcome.stopped, ev.outcome);
}

test "session state: one table maps each state to its glyph, colour and words" {
    const want = [_]struct { State, Glyph, Role, ?[]const u8 }{
        .{ .needs_you, .question, .accent, "Needs you" },
        .{ .failed, .warning, .danger, "Failed" },
        .{ .working, .spinner, .muted, "Working" },
        .{ .stopping, .square, .muted, "Stopping" },
        .{ .stale, .dot, .muted, "No update" },
        .{ .finished, .check, .success, "Done" },
        .{ .unread, .ring, .accent, "Unread" },
        .{ .idle, .none, .none, null },
    };
    try testing.expectEqual(std.enums.values(State).len, want.len);
    for (want) |w| {
        const l = look(w[0]);
        try testing.expectEqual(w[1], l.glyph);
        try testing.expectEqual(w[2], l.role);
        if (w[3]) |label| try testing.expectEqualStrings(label, l.label.?) else try testing.expect(l.label == null);
    }
    // Success colour and the check belong to a known success alone.
    for (std.enums.values(State)) |s| {
        try testing.expectEqual(s == .finished, look(s).role == .success);
        try testing.expectEqual(s == .finished, look(s).glyph == .check);
    }
}

test "session state: needs you outranks every other state" {
    for (std.enums.values(State)) |s| {
        try testing.expectEqual(State.needs_you, louder(s, .needs_you));
        try testing.expectEqual(State.needs_you, louder(.needs_you, s));
        if (s != .needs_you) try testing.expect(rank(.needs_you) > rank(s));
        if (s != .idle) try testing.expect(rank(s) > rank(.idle));
    }
    try testing.expectEqual(State.failed, louder(.working, .failed));
    try testing.expectEqual(State.working, louder(.working, .finished));
    try testing.expectEqual(State.finished, louder(.unread, .finished));
    try testing.expect(wantsYou(.needs_you) and wantsYou(.failed));
    for ([_]State{ .working, .stopping, .stale, .finished, .unread, .idle }) |s| try testing.expect(!wantsYou(s));
}

test "session state: the next session that needs you follows the list and wraps" {
    const S = State;
    const list = [_]State{ S.idle, S.needs_you, S.working, S.failed, S.finished, S.needs_you };
    try testing.expectEqual(@as(?usize, 1), nextNeedingYou(&list, 0));
    try testing.expectEqual(@as(?usize, 3), nextNeedingYou(&list, 1));
    try testing.expectEqual(@as(?usize, 5), nextNeedingYou(&list, 3));
    // Past the end it wraps to the top.
    try testing.expectEqual(@as(?usize, 1), nextNeedingYou(&list, 5));
    // Not listed: the first one from the top.
    try testing.expectEqual(@as(?usize, 1), nextNeedingYou(&list, null));
    // The only one is the current one: nowhere to go.
    const one = [_]State{ S.working, S.needs_you, S.unread };
    try testing.expectEqual(@as(?usize, null), nextNeedingYou(&one, 1));
    try testing.expectEqual(@as(?usize, 1), nextNeedingYou(&one, 2));
    const none = [_]State{ S.working, S.stale, S.finished, S.unread, S.idle };
    try testing.expectEqual(@as(?usize, null), nextNeedingYou(&none, 0));
    try testing.expectEqual(@as(?usize, null), nextNeedingYou(&none, null));
    try testing.expectEqual(@as(?usize, null), nextNeedingYou(&.{}, null));
}

test "session state: a question waits however long it takes" {
    try testing.expectEqual(State.needs_you, of(chatAt(0, 0), sessionRow(.awaiting_input, now - 1_000, null), .{}, false, false, now));
    try testing.expectEqual(State.needs_you, of(chatAt(0, 0), sessionRow(.awaiting_input, now - quiet_ms - 1, null), .{}, false, false, now));
    try testing.expectEqual(State.needs_you, of(chatAt(now - 9_000, 0), sessionRow(.awaiting_input, now - 3 * std.time.ms_per_hour, null), .{}, false, false, now));
}

test "session state: a working run the app has not heard from is stale, never idle or done" {
    const quiet = sessionRow(.working, now - quiet_ms - 1, "turn-1");
    const ev: Evidence = .{ .outcome = .succeeded, .at_ms = now - 120_000 };
    // An unseen reply and an earlier success change nothing.
    try testing.expectEqual(State.stale, of(chatAt(now - 50_000, now - 200_000), quiet, ev, false, false, now));
    try testing.expectEqual(State.stale, of(chatAt(0, 0), quiet, .{}, false, false, now));
    try testing.expectEqual(State.working, of(chatAt(0, 0), sessionRow(.working, now - quiet_ms, null), .{}, false, false, now));
    // The engine's heartbeat is 15 s; three missed beats is quiet.
    try testing.expect(quiet_ms >= 3 * 15_000);
}

test "session state: the session list feeds the tracker on each update" {
    var sessions: workspace.Sessions = .init(testing.allocator);
    defer sessions.deinit();
    const steps = [_][]const u8{
        \\[{"chatId":"synthetic","status":"working","updatedAt":"2026-12-01T00:00:00Z"}]
        ,
        \\[{"chatId":"synthetic","status":"idle","lastCompletedTurn":"turn-1","updatedAt":"2026-12-01T00:00:09Z"}]
        ,
    };
    for (steps) |text| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
        defer parsed.deinit();
        try sessions.replace(parsed.value);
    }
    const ev = sessions.outcomes.evidence("synthetic");
    try testing.expectEqual(Outcome.succeeded, ev.outcome);
    try testing.expectEqual(sessions.items[0].updated_ms, ev.at_ms);
}

test "session state: a stop asked for reads as stopping until the run settles" {
    const running = sessionRow(.working, now - 1_000, "turn-1");
    try testing.expectEqual(State.stopping, of(chatAt(0, 0), running, .{}, false, true, now));
    try testing.expectEqual(State.working, of(chatAt(0, 0), running, .{}, false, false, now));
    // Settled: the stop landed, whatever is still pending locally.
    try testing.expectEqual(State.idle, of(chatAt(0, 0), sessionRow(.idle, now - 1_000, "turn-1"), .{}, false, true, now));
    // A question still waits on the person; a quiet run is still unknown.
    try testing.expectEqual(State.needs_you, of(chatAt(0, 0), running, .{}, true, true, now));
    try testing.expectEqual(State.needs_you, of(chatAt(0, 0), sessionRow(.awaiting_input, now - 1_000, null), .{}, false, true, now));
    try testing.expectEqual(State.stale, of(chatAt(0, 0), sessionRow(.working, now - quiet_ms - 1, null), .{}, false, true, now));
    // Quieter than a run at work, louder than an unknown outcome, and
    // never mistaken for a success or something that needs the person.
    try testing.expect(rank(.stopping) < rank(.working) and rank(.stopping) > rank(.stale));
    try testing.expect(!wantsYou(.stopping));
    try testing.expect(look(.stopping).role != .success and look(.stopping).glyph != .spinner);
}

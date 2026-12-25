//! What happens to a submitted answer or Stop turn (#241). The
//! `QueueCommand` reply only says the command was queued; the host's outcome
//! for it arrives later in the `WatchQueue` frame's `commands`
//! (protocol/desktop/question-outcomes.json). A timer alone never decides
//! that an answer failed.
const std = @import("std");
const json = std.json;

pub const Status = enum { pending, applied, rejected, expired, superseded, cancelled };

pub fn parseStatus(name: []const u8) ?Status {
    return std.meta.stringToEnum(Status, name);
}

/// Answer or Stop turn: the same rules, different words.
pub const Kind = enum { answer, dismiss };

/// No reply to `QueueCommand` in this long: the command may not have arrived.
pub const reply_timeout_s: f64 = 30;
/// Queued but not yet taken this long after the reply: say so, keep waiting.
pub const slow_s: f64 = 10;

pub const Notice = enum {
    /// The host holds the command and hasn't taken it yet.
    waiting,
    /// The host applied it; the transcript hasn't caught up yet.
    applied_slow,
    rejected,
    expired,
    superseded,
    cancelled,
    /// No reply to `QueueCommand`: the outcome is unknown.
    no_reply,
    /// The reply had no command id, or the engine's frames carry no
    /// outcomes (an older engine): the outcome can't be learned.
    unreported,
};

/// Progress, not a failure: drawn quietly, never as an error.
pub fn calm(notice: Notice) bool {
    return notice == .waiting or notice == .applied_slow;
}

pub const Phase = enum { in_flight, answered };

pub const Input = struct {
    phase: Phase,
    /// When the command was sent (`in_flight`) or acknowledged (`answered`).
    since: f64,
    now: f64,
    /// The reply carried a command id to match outcomes against.
    has_command: bool = true,
    /// Whether this chat's last queue frame carried `commands`; null before
    /// any frame arrived.
    reports: ?bool = null,
    /// The host's status for this command, once a frame has listed it.
    outcome: ?Status = null,
    /// The notice already shown for this command, so it is said once.
    said: ?Notice = null,
};

pub const Step = struct {
    /// Return the same answer to the composer.
    reopen: bool = false,
    say: ?Notice = null,
    /// When to look again without new input; null when only a reply or a
    /// queue frame can change anything.
    next: ?f64 = null,
};

/// Given what the host has said about a submitted command and the time,
/// what happens to the draft. A resolved transcript retires the draft
/// before this runs (`question_drafts.State.reconcile`).
pub fn decide(in: Input) Step {
    if (in.phase == .in_flight) {
        const at = in.since + reply_timeout_s;
        return if (in.now >= at) .{ .reopen = true, .say = .no_reply } else .{ .next = at };
    }
    if (in.outcome) |status| return switch (status) {
        .applied => once(in, .applied_slow),
        .pending => once(in, .waiting),
        .rejected => .{ .reopen = true, .say = .rejected },
        .expired => .{ .reopen = true, .say = .expired },
        .superseded => .{ .reopen = true, .say = .superseded },
        .cancelled => .{ .reopen = true, .say = .cancelled },
    };
    if (!in.has_command or in.reports == false) {
        const at = in.since + reply_timeout_s;
        return if (in.now >= at) .{ .reopen = true, .say = .unreported } else .{ .next = at };
    }
    // Acknowledged and not listed yet: the host holds it.
    return once(in, .waiting);
}

/// Keep waiting; past `slow_s`, say `notice` once.
fn once(in: Input, notice: Notice) Step {
    if (in.said == notice) return .{};
    const at = in.since + slow_s;
    return if (in.now >= at) .{ .say = notice } else .{ .next = at };
}

/// The words for `notice`. `reason` is the host's, for a rejection.
pub fn text(buf: []u8, notice: Notice, kind: Kind, reason: ?[]const u8) []const u8 {
    const answer = kind == .answer;
    const fixed: []const u8 = switch (notice) {
        .waiting => if (answer) "Your answer is queued; the agent hasn't taken it yet" else "Stop turn is queued; the agent hasn't taken it yet",
        .applied_slow => if (answer) "Your answer was applied; waiting for the conversation to show it" else "The turn was stopped; waiting for the chat to show it",
        .expired => if (answer) "Your answer expired before the agent took it; it is still here to send again" else "Stop turn expired before the agent took it; the question is still open",
        .superseded => if (answer) "Another answer reached the agent first; yours is still here if the question is still open" else "Another reply reached the agent first; the question is still here if it is still open",
        .cancelled => if (answer) "Your answer was withdrawn before the agent took it; it is still here to send again" else "Stop turn was withdrawn before the agent took it; the question is still open",
        .no_reply => if (answer) "No reply from the engine in 30 seconds, so your answer may not have arrived; it is still here to send again" else "No reply from the engine in 30 seconds, so Stop turn may not have arrived; the question is still open",
        .unreported => if (answer) "This engine doesn't report whether answers arrive; your answer is still here to send again if the question is still open" else "This engine doesn't report whether Stop turn arrives; the question is still here if it is still open",
        .rejected => {
            const head = if (answer) "The agent didn't take your answer" else "The turn wasn't stopped";
            const tail = if (answer) ". Your answer is still here to send again" else ". The question is still open";
            const why = std.mem.trim(u8, reason orelse "", " \t\r\n.");
            if (why.len == 0) return std.fmt.bufPrint(buf, "{s}{s}", .{ head, tail }) catch head;
            // Keep the remedy: shorten the host's reason, never the advice.
            const room = buf.len -| (head.len + 2 + tail.len);
            var end = @min(why.len, room);
            // Never split a UTF-8 sequence.
            while (end > 0 and end < why.len and (why[end] & 0xC0) == 0x80) end -= 1;
            const cut = why[0..end];
            return std.fmt.bufPrint(buf, "{s}: {s}{s}", .{ head, cut, tail }) catch head;
        },
    };
    return fixed;
}

/// Why an approval is open again, for its card, whose buttons are the
/// remedy. `reason` is the host's, for a rejection.
pub fn approvalText(buf: []u8, notice: Notice, reason: ?[]const u8) []const u8 {
    return switch (notice) {
        .expired => "Your answer expired before the agent took it",
        .superseded => "Another answer reached the agent first",
        .cancelled => "Your answer was withdrawn before the agent took it",
        .no_reply => "No reply from the engine in 30 seconds, so your answer may not have arrived",
        .unreported => "This engine doesn't report whether answers arrive, so yours may not have",
        // Only a refusal carries the host's own reason; the two that keep
        // waiting never open the card again.
        .rejected, .waiting, .applied_slow => {
            const head = "The agent didn't take your answer";
            const why = std.mem.trim(u8, reason orelse "", " \t\r\n.");
            if (why.len == 0) return head;
            var end = @min(why.len, buf.len -| (head.len + 2));
            // Never split a UTF-8 sequence.
            while (end > 0 and end < why.len and (why[end] & 0xC0) == 0x80) end -= 1;
            return std.fmt.bufPrint(buf, "{s}: {s}", .{ head, why[0..end] }) catch head;
        },
    };
}

/// One command the host reported, borrowed from the frame.
pub const Reported = struct { id: []const u8, status: Status, resolution: ?[]const u8 };

/// Whether a `WatchQueue` frame carries outcomes at all: older engines send
/// only `items` and `pendingPrompts`.
pub fn reports(frame: json.Value) bool {
    if (frame != .object) return false;
    const list = frame.object.get("commands") orelse return false;
    return list == .array;
}

/// The frame's entry for command `id`, if it lists one with a known status.
pub fn find(frame: json.Value, id: []const u8) ?Reported {
    if (!reports(frame)) return null;
    for (frame.object.get("commands").?.array.items) |item| {
        const r = parse(item) orelse continue;
        if (std.mem.eql(u8, r.id, id)) return r;
    }
    return null;
}

pub fn parse(item: json.Value) ?Reported {
    if (item != .object) return null;
    const id = item.object.get("id") orelse return null;
    const status = item.object.get("status") orelse return null;
    if (id != .string or status != .string) return null;
    const known = parseStatus(status.string) orelse return null;
    const resolution: ?[]const u8 = if (item.object.get("resolution")) |r| (if (r == .string) r.string else null) else null;
    return .{ .id = id.string, .status = known, .resolution = resolution };
}

const testing = std.testing;

test "question outcome decide waits on the host and never reopens an accepted answer on a timer" {
    for ([_]f64{ 0, 2, 5, 9.9 }) |now| {
        const step = decide(.{ .phase = .answered, .since = 0, .now = now, .reports = true, .outcome = .pending });
        try testing.expect(!step.reopen);
        try testing.expectEqual(@as(?Notice, null), step.say);
        try testing.expectEqual(@as(?f64, slow_s), step.next);
    }
    const slow = decide(.{ .phase = .answered, .since = 0, .now = 10, .reports = true, .outcome = .pending });
    try testing.expect(!slow.reopen);
    try testing.expectEqual(@as(?Notice, .waiting), slow.say);
    // Said once; afterwards only a frame changes anything.
    const later = decide(.{ .phase = .answered, .since = 0, .now = 600, .reports = true, .outcome = .pending, .said = .waiting });
    try testing.expectEqual(Step{}, later);
    // Not listed yet behaves as pending.
    try testing.expect(!decide(.{ .phase = .answered, .since = 0, .now = 600, .reports = true }).reopen);
    try testing.expect(!decide(.{ .phase = .answered, .since = 0, .now = 600 }).reopen);
}

test "question outcome decide keeps an applied answer closed" {
    for ([_]f64{ 0, 3, 31, 3600 }) |now| {
        const step = decide(.{ .phase = .answered, .since = 0, .now = now, .reports = true, .outcome = .applied, .said = .waiting });
        try testing.expect(!step.reopen);
    }
    try testing.expectEqual(@as(?Notice, .applied_slow), decide(.{ .phase = .answered, .since = 0, .now = 10, .outcome = .applied, .said = .waiting }).say);
}

test "question outcome decide reopens each terminal failure at once with its own words" {
    const cases = .{ .{ Status.rejected, Notice.rejected }, .{ Status.expired, Notice.expired }, .{ Status.superseded, Notice.superseded }, .{ Status.cancelled, Notice.cancelled } };
    inline for (cases) |c| {
        const step = decide(.{ .phase = .answered, .since = 0, .now = 0, .reports = true, .outcome = c[0] });
        try testing.expect(step.reopen);
        try testing.expectEqual(@as(?Notice, c[1]), step.say);
    }
}

test "question outcome decide tells a lost reply from an unreported outcome" {
    try testing.expectEqual(Step{ .next = 30 }, decide(.{ .phase = .in_flight, .since = 0, .now = 29.9 }));
    try testing.expectEqual(Step{ .reopen = true, .say = .no_reply }, decide(.{ .phase = .in_flight, .since = 0, .now = 30 }));
    try testing.expectEqual(Step{ .next = 31 }, decide(.{ .phase = .answered, .since = 1, .now = 6, .has_command = false }));
    try testing.expectEqual(Step{ .reopen = true, .say = .unreported }, decide(.{ .phase = .answered, .since = 1, .now = 31, .has_command = false }));
    try testing.expectEqual(Step{ .reopen = true, .say = .unreported }, decide(.{ .phase = .answered, .since = 0, .now = 30, .reports = false }));
    // A listed outcome wins over a missing frame field.
    try testing.expectEqual(Step{ .reopen = true, .say = .rejected }, decide(.{ .phase = .answered, .since = 0, .now = 0, .reports = false, .outcome = .rejected }));
}

test "question outcome words name the reason and keep the remedy" {
    var buf: [200]u8 = undefined;
    const said = text(&buf, .rejected, .answer, "synthetic checkout could not be created.");
    try testing.expectEqualStrings("The agent didn't take your answer: synthetic checkout could not be created. Your answer is still here to send again", said);
    var long: [400]u8 = undefined;
    @memset(&long, 'x');
    const cut = text(&buf, .rejected, .dismiss, &long);
    try testing.expect(std.mem.endsWith(u8, cut, ". The question is still open"));
    try testing.expect(cut.len <= buf.len);
    try testing.expectEqualStrings("The agent didn't take your answer. Your answer is still here to send again", text(&buf, .rejected, .answer, null));
    for (std.enums.values(Notice)) |notice| for ([_]Kind{ .answer, .dismiss }) |kind| {
        const words = text(&buf, notice, kind, "synthetic");
        try testing.expect(words.len > 0 and words.len <= 200);
        // Only progress is drawn quietly; every reopen reads as what failed.
        try testing.expectEqual(notice == .waiting or notice == .applied_slow, calm(notice));
        // While the host holds or has applied it, nothing invites a resend.
        if (notice == .waiting or notice == .applied_slow) {
            try testing.expect(std.mem.indexOf(u8, words, "again") == null);
        }
    };
}

test "question outcome desktop vectors pin the frame and what the desktop does" {
    const opts = @import("parity_options");
    const path = try std.fs.path.join(testing.allocator, &.{ opts.protocol_dir, "question-outcomes.json" });
    defer testing.allocator.free(path);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(bytes);
    const parsed = try json.parseFromSlice(json.Value, testing.allocator, bytes, .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    try testing.expectEqualStrings("commands", root.get("field").?.string);
    // Every status the engine can send is one the desktop knows.
    var statuses = root.get("statuses").?.object.iterator();
    var n: usize = 0;
    while (statuses.next()) |entry| : (n += 1) try testing.expect(parseStatus(entry.key_ptr.*) != null);
    try testing.expectEqual(std.enums.values(Status).len, n);
    for (root.get("cases").?.array.items) |case| {
        const frame_entry = case.object.get("frame").?;
        if (frame_entry == .null) continue;
        const r = parse(frame_entry) orelse return error.UnparsedVector;
        // As the engine sends it: inside a queue frame's `commands`.
        const entry_text = try json.Stringify.valueAlloc(testing.allocator, frame_entry, .{});
        defer testing.allocator.free(entry_text);
        const frame_text = try std.fmt.allocPrint(testing.allocator, "{{\"items\":[],\"pendingPrompts\":[],\"commands\":[{s}]}}", .{entry_text});
        defer testing.allocator.free(frame_text);
        const frame = try json.parseFromSlice(json.Value, testing.allocator, frame_text, .{});
        defer frame.deinit();
        const listed = find(frame.value, r.id) orelse return error.UnmatchedVector;
        try testing.expectEqual(r.status, listed.status);
        const want = case.object.get("desktop").?.string;
        const step = decide(.{ .phase = .answered, .since = 0, .now = 0, .reports = true, .outcome = r.status });
        const got: []const u8 = if (step.reopen) "reopen" else if (r.status == .applied) "applied" else "wait";
        testing.expectEqualStrings(want, got) catch |err| {
            std.debug.print("vector \"{s}\"\n", .{case.object.get("name").?.string});
            return err;
        };
        try testing.expectEqualStrings(want, root.get("statuses").?.object.get(@tagName(r.status)).?.string);
        if (case.object.get("ledger").?.object.get("resolution")) |reason| try testing.expectEqualStrings(reason.string, r.resolution.?);
    }
}

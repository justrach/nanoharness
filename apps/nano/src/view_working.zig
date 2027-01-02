//! The GPUI transcript's session-driven working trailer. No reasoning or
//! tool part has to arrive before the running turn is visible.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const tr = @import("transcript.zig");
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const workspace = @import("workspace.zig");

// `FLAVOUR_WORDS`, `flavour_seed`, `flavour_word`, `format_elapsed` in
// crates/ui/src/transcript.rs. Keep the order: the seed indexes it.
pub const words = [_][]const u8{
    "Harnessing",    "Thinking",    "Pondering",  "Scheming",  "Brewing",
    "Weaving",       "Tinkering",   "Musing",     "Composing", "Sifting",
    "Untangling",    "Distilling",  "Sketching",  "Plotting",  "Riffing",
    "Combobulating", "Percolating", "Marinating", "Noodling",  "Puzzling",
    "Conjuring",
};

pub fn word(chat_id: []const u8, elapsed: i64) []const u8 {
    var seed: u64 = 0xcbf29ce484222325;
    for (chat_id) |b| seed = (seed ^ b) *% 0x100000001b3;
    const step: u64 = @intCast(@divTrunc(@max(elapsed, 0), 7));
    return words[(seed +% step) % words.len];
}

/// What the live turn says beyond its flavour word: the plan item it is on,
/// the tool it is running, and its latest thought when neither says enough.
pub const Activity = struct {
    now: ?*const tr.Part = null,
    plan: ?[]const u8 = null,
    thought: ?[]const u8 = null,
    /// The reply itself is being written: nothing is being worked out.
    writing: bool = false,
};

/// Whether the transcript still has an unanswered turn. A session row can
/// stop updating while the model is thinking; that is not evidence the turn
/// ended. A trailing user entry or a streaming reply keeps the trailer
/// truthful, while a stale row after a completed reply stays hidden.
fn turnOpen(t: *const tr.Transcript) bool {
    const last = if (t.entries.items.len > 0) t.entries.items[t.entries.items.len - 1] else return false;
    return last.role == .user or last.status == .streaming;
}

pub fn activity(t: *const tr.Transcript) Activity {
    var out: Activity = .{};
    var i = t.entries.items.len;
    while (i > 0) {
        i -= 1;
        const e = &t.entries.items[i];
        if (e.role != .assistant or e.status != .streaming) continue;
        var j = e.parts.items.len;
        var after = false;
        while (j > 0) {
            j -= 1;
            const p = &e.parts.items[j];
            const said = p.kind != .text or std.mem.trim(u8, p.text.items, " \t\r\n").len > 0;
            if (p.kind == .text and said and !after) out.writing = true;
            after = after or said;
            if (p.kind == .tool and p.tool == .todo and out.plan == null and p.todo_step.len > 0) out.plan = p.todo_step;
            if (p.kind == .tool and !p.resolved and p.tool != .todo and out.now == null) out.now = p;
            if (p.kind == .reasoning and out.thought == null and std.mem.trim(u8, p.text.items, " \t\r\n").len > 0) out.thought = p.text.items;
            // Every frame asks for this while a turn streams. The newest
            // three facts are all it shows; stop before walking old parts.
            if (out.now != null and out.plan != null and out.thought != null) break;
        }
        break;
    }
    return out;
}

/// One line of a command or thought, capped without cutting UTF-8.
pub fn preview(buf: []u8, text: []const u8, max: usize) []const u8 {
    const line = std.mem.trim(u8, text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len], " \t\r");
    const cap = @min(@min(line.len, max), buf.len);
    var n = cap;
    while (n > 0 and !std.unicode.utf8ValidateSlice(line[0..n])) n -= 1;
    @memcpy(buf[0..n], line[0..n]);
    if (n < line.len and buf.len > n + 3) {
        @memcpy(buf[n .. n + 3], "…");
        n += 3;
    }
    return buf[0..n];
}

pub fn elapsedLabel(buf: []u8, seconds: i64) []const u8 {
    const s = @max(seconds, 0);
    return if (s < 60)
        std.fmt.bufPrint(buf, "{d}s", .{s}) catch ""
    else if (s < 3600)
        std.fmt.bufPrint(buf, "{d}m {d}s", .{ @divTrunc(s, 60), @mod(s, 60) }) catch ""
    else if (s < 86400)
        std.fmt.bufPrint(buf, "{d}h {d}m", .{ @divTrunc(s, 3600), @divTrunc(@mod(s, 3600), 60) }) catch ""
    else
        std.fmt.bufPrint(buf, "{d}d {d}h", .{ @divTrunc(s, 86400), @divTrunc(@mod(s, 86400), 3600) }) catch "";
}

/// The headline while a `harness:build-wait` marker is live and nothing names
/// the command (an older engine or wrapper) (#266). It names a queued local
/// command rather than the turn, and never borrows the latest tool row, which
/// may be unrelated.
pub const build_wait_label = "A local build command is queued";

/// The headline while a build waits for the slot (#266). With the engine's
/// `harness:build-wait-command` record it names the command the wrapper
/// queued, from the wrapper itself, and how many more of the run's commands
/// wait; otherwise `build_wait_label`.
pub fn buildWaitLabel(buf: []u8, wait: ?@import("app_tool_progress.zig").BuildWaitCommand) []const u8 {
    const w = wait orelse return build_wait_label;
    var command_buf: [96]u8 = undefined;
    const command = preview(&command_buf, w.command, 80);
    if (command.len == 0) return build_wait_label;
    return if (w.queued <= 1)
        std.fmt.bufPrint(buf, "Queued for a build slot: {s}", .{command}) catch build_wait_label
    else
        std.fmt.bufPrint(buf, "Queued for a build slot: {s} and {d} more", .{ command, w.queued - 1 }) catch build_wait_label;
}

/// What a message on its way to the computer that runs its chat waits for.
/// One that is off is named, with how long the engine keeps the message for
/// it: a day (`COMMAND_DEFAULT_TTL_MS`, crates/doc/src/constants.rs), and a
/// quarter of an hour with files (`ATTACHMENT_WAIT_MAX`,
/// crates/engine/src/doc_host.rs).
fn hostWait(c: *ui.Context, a: *const App, chat_id: []const u8, attachments: bool) []const u8 {
    if (a.findChat(chat_id)) |chat| if (!@import("view_sidebar_menus.zig").online(a, chat.device_id, a.nowMs())) {
        for (a.devices.items) |d| if (std.mem.eql(u8, d.id, chat.device_id.?))
            return c.print("{s} is offline. This sends if it is back within {s}.", .{ if (d.name.len > 0) d.name else "Its computer", if (attachments) "15 minutes" else "a day" });
    };
    return if (attachments) "Waiting for attachments" else "Waiting for host";
}

/// The writing indicator and the completed answer's actions share one row.
pub const action_height: f32 = 32;

pub fn trailer(c: *ui.Context, a: *App, k: theme.Colors, chat_id: ?[]const u8, t: *const tr.Transcript, width: f32) void {
    const id = chat_id orelse return;
    const pending = @import("app_send_feedback.zig").active(a, id, t);
    const session = workspace.sessionOf(a.sessions.items, id);
    const build_wait = @import("app_progress.zig").waitingSince(a, id);
    for (@import("app_progress.zig").forChat(a, id).items) |item| {
        if (!std.mem.startsWith(u8, item.tool_id, "harness:acp-preview:")) continue;
        const state = item.state orelse continue;
        const label = if (std.mem.eql(u8, state, "waiting")) "Recovering agent connection" else if (std.mem.eql(u8, state, "child-permission")) "Subagent requested permission" else if (std.mem.eql(u8, state, "child-elicitation")) "Subagent requested input" else continue;
        const row = ui.div(c).row().wFull().pt(14).gap(8).itemsCenter().control();
        defer row.end();
        kit.snake(c, k);
        ui.text(c, label, kit.style(c, 12, 18, .{ .color = k.muted }));
        return;
    }
    const now = a.nowMs();
    const stopping = a.optimistic.isStopping(id);
    // Session and transcript notifications can land in either order. An
    // idle session needs a placeholder until the actions arrive. Conversely
    // a final answer already has its actions, even if "working" lingers.
    if (pending == null and build_wait == null and !stopping and session != null and t.entries.items.len > 0 and @import("app_progress.zig").forChat(a, id).waiting == null) {
        const last = &t.entries.items[t.entries.items.len - 1];
        if (session.?.status == .idle and last.role == .assistant and last.status == .streaming) {
            _ = c.leaf(.{ .height = .{ .px = action_height } }, .none, null);
            return;
        }
        if (session.?.status == .working and @import("compact.zig").finalAnswerPart(last) != null) return;
    }
    const stale = if (pending != null or build_wait != null or stopping) false else if (session) |s|
        now - s.updated_ms > workspace.stale_ms
    else
        false;
    if (pending == null and build_wait == null and (session == null or session.?.status != .working or (stale and !turnOpen(t)))) {
        if (@import("app_progress.zig").forChat(a, id).waiting) |w| parkedWaitingBanner(c, k, w);
        return;
    }
    // A pending question owns the surface, just as GPUI's QuestionPanel.
    for (t.entries.items) |e| for (e.parts.items) |p| {
        if (p.kind == .input and !p.resolved) return;
    };
    var build_wait_buf: [160]u8 = undefined;
    const wait_label: ?[]const u8 = if (stopping) "Stopping…" else if (build_wait != null) c.print("{s}", .{buildWaitLabel(&build_wait_buf, @import("app_progress.zig").waitingCommand(a, id))}) else if (pending) |p| (if (p.delivery_pending) hostWait(c, a, id, p.waiting_for_attachments) else null) else null;
    const started: ?i64 = if (build_wait) |since| (std.math.mul(i64, since, 1000) catch now) else if (pending) |p| p.started_ms else session.?.started_ms;
    const elapsed = if (started) |start| @divTrunc(@max(now - start, 0), 1000) else 0;
    ui.key(c, "working-trailer");
    // Volatile status shares the completed reply's 32 pt action slot.
    // A wrapping line per command moves every line above it at the end
    // of a followed chat, then moves them all back on resolution.
    const box = ui.div(c).column().wFull().pt(action_height - 18).gap(5).control();
    defer box.end();
    const live = activity(t);
    const model = if (wait_label == null and live.now == null) @import("app_progress.zig").modelProgress(a, id) else null;
    const quiet = stale and model == null;
    var buf_time: [48]u8 = undefined;
    const timer = c.print("{s}", .{elapsedLabel(&buf_time, elapsed)});
    const label_style = kit.style(c, 12, 18, .{ .color = k.muted, .tabular = model != null });
    const time_style = kit.style(c, 11, 18, .{ .tabular = true, .color = k.faint });
    // Five points for the spinner and eight between each pair of items.
    const label_budget = width - 5 - 2 * 8 - @ceil(c.text.width(timer, time_style));
    const waiting = "Waiting for the model";
    const tight = quiet and @ceil(c.text.width(waiting, label_style)) > label_budget;
    const label = if (model) |sample| blk: {
        const full = sample.label(c, .full);
        if (@ceil(c.text.width(full, label_style)) <= label_budget) break :blk full;
        const short = sample.label(c, .short);
        break :blk if (@ceil(c.text.width(short, label_style)) <= label_budget) short else sample.label(c, .minimal);
    } else if (quiet)
        (if (tight) "Waiting…" else waiting)
    else
        wait_label orelse c.print("{s}…", .{word(id, elapsed)});
    const note = if (quiet) blk: {
        var updated_buf: [48]u8 = undefined;
        const silent = @divTrunc(@max(now - session.?.updated_ms, 0), 1000);
        break :blk c.print("{s}no update for {s}", .{ if (tight) waiting ++ " · " else "", elapsedLabel(&updated_buf, silent) });
    } else if (model == null and wait_label == null and !live.writing and live.now == null and live.plan == null and live.thought == null)
        "Working out the next step"
    else
        "";
    const note_style = kit.style(c, 11, 18, .{ .tabular = quiet, .color = if (quiet) k.muted else k.faint, .wrap = true });
    const inline_note = if (note.len > 0) c.print("· {s}", .{note}) else "";
    const room = label_budget - @ceil(c.text.width(label, label_style)) - 8;
    const fits = note.len != 0 and @ceil(c.text.width(inline_note, note_style)) <= room;
    {
        const row = ui.div(c).row().wFull().h(18).gap(8).itemsCenter();
        defer row.end();
        kit.snake(c, k);
        kit.ellipsisText(c, label, label_style, label_budget);
        ui.text(c, timer, time_style);
        if (fits) {
            ui.text(c, inline_note, note_style);
        } else if (!quiet and wait_label == null and room > 0) {
            // The checklist already names the current step. The full
            // command stays available in its tool row.
            if (live.now) |p| {
                var buf: [192]u8 = undefined;
                const detail = preview(&buf, p.text.items, 160);
                const current = if (detail.len == 0 or std.mem.eql(u8, p.chip, detail)) p.chip else c.print("{s} · {s}", .{ p.chip, detail });
                kit.ellipsisText(c, current, label_style, room);
            } else if (note.len > 0) {
                kit.ellipsisText(c, inline_note, kit.style(c, 11, 18, .{ .color = k.faint }), room);
            }
        }
    }
    // A stalled connection must still explain how long it has been quiet.
    if (quiet and !fits) ui.text(c, note, note_style);
    // Once per second is enough for elapsed text; the spinner schedules its
    // own animation, and a settled/expired session schedules no frames.
    // An off-screen trailer is not mounted, so it does not keep the window
    // redrawing a clock nobody can see.
    if (kit.loaderOnScreen(c)) c.frameIn(if (c.input.window_active) 1 else kit.background_tick_divisor);
}

fn parkedWaitingBanner(c: *ui.Context, k: theme.Colors, w: @import("app_tool_progress.zig").Waiting) void {
    ui.key(c, "parked-waiting-trailer");
    const box = ui.div(c).row().wFull().pt(14).gap(8).itemsCenter().control();
    defer box.end();
    @import("view_agent_work.zig").paintSpinner(c, 12, 1.4, k.accent, k.accent.alpha(0.2));
    const summary = if (w.text.len > 0)
        w.text
    else if (w.agents.len > 0 and w.jobs.len > 0)
        c.print("Waiting on {d} subagent{s} and {d} job{s}", .{ w.agents.len, if (w.agents.len == 1) "" else "s", w.jobs.len, if (w.jobs.len == 1) "" else "s" })
    else if (w.agents.len > 0)
        c.print("Waiting on {d} background subagent{s}", .{ w.agents.len, if (w.agents.len == 1) "" else "s" })
    else
        c.print("Waiting on {d} background job{s}", .{ w.jobs.len, if (w.jobs.len == 1) "" else "s" });
    ui.text(c, summary, kit.style(c, 12, 18, .{ .color = k.muted }));
    if (w.wakes) {
        ui.text(c, "· wakes when done", kit.style(c, 11, 18, .{ .color = k.faint }));
    }
    if (!c.reduced_motion) kit.loaderFrame(c, 1.0 / 30.0);
}

test "a quiet but unanswered turn keeps its working activity" {
    const testing = std.testing;
    const applyJson = struct {
        fn run(t: *tr.Transcript, text: []const u8) !void {
            var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
            defer parsed.deinit();
            try t.apply(parsed.value);
        }
    }.run;
    var t: tr.Transcript = .{ .gpa = testing.allocator };
    defer t.deinit();
    try applyJson(&t, "{\"reset\":[{\"id\":\"u\",\"role\":\"user\",\"parts\":[{\"id\":\"p\",\"kind\":\"text\",\"text\":\"inspect this\"}]}]}");
    try testing.expect(turnOpen(&t));

    var done: tr.Transcript = .{ .gpa = testing.allocator };
    defer done.deinit();
    try applyJson(&done, "{\"reset\":[{\"id\":\"a\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{\"id\":\"p\",\"kind\":\"text\",\"text\":\"finished\"}]}]}");
    try testing.expect(!turnOpen(&done));
}

test "working activity names the current plan step and action" {
    const testing = std.testing;
    var t: tr.Transcript = .{ .gpa = testing.allocator };
    defer t.deinit();
    var frame = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"a","role":"assistant","status":"streaming","parts":[
        \\ {"id":"plan","kind":"tool","resolved":true,"call":{"kind":"todo","items":[
        \\   {"text":"Inspect the saved choice","done":true},
        \\   {"text":"Verify the project grouping","done":false}]}},
        \\ {"id":"thought","kind":"reasoning","text":"Checking the stale writer\nsecond line"},
        \\ {"id":"run","kind":"tool","resolved":false,"call":{"kind":"exec","command":"zig build test"}}]}]}
    , .{});
    defer frame.deinit();
    try t.apply(frame.value);
    const live = activity(&t);
    try testing.expectEqualStrings("Verify the project grouping", live.plan.?);
    try testing.expectEqualStrings("zig build test", live.now.?.text.items);
    try testing.expectEqualStrings("Checking the stale writer\nsecond line", live.thought.?);
    var buf: [192]u8 = undefined;
    try testing.expectEqualStrings("Checking the stale writer", preview(&buf, live.thought.?, 160));
    var short: [8]u8 = undefined;
    const clipped = preview(&short, "aébcde", 2);
    try testing.expectEqualStrings("a…", clipped);
    try testing.expect(std.unicode.utf8ValidateSlice(clipped));
}

test "ux run: a reply being written is not working out its next step" {
    const testing = std.testing;
    var t: tr.Transcript = .{ .gpa = testing.allocator };
    defer t.deinit();
    for ([_]struct { []const u8, bool }{
        .{ "{\"id\":\"t\",\"kind\":\"text\",\"text\":\"Synthetic words\"}", true },
        .{ "{\"id\":\"t\",\"kind\":\"text\",\"text\":\"Synthetic words\"},{\"id\":\"b\",\"kind\":\"text\",\"text\":\" \"}", true },
        .{ "{\"id\":\"t\",\"kind\":\"text\",\"text\":\"Synthetic words\"},{\"id\":\"r\",\"kind\":\"tool\",\"resolved\":true,\"call\":{\"kind\":\"exec\",\"command\":\"true\"}}", false },
        .{ "{\"id\":\"b\",\"kind\":\"text\",\"text\":\"\"}", false },
    }) |case| {
        const text = try std.fmt.allocPrint(testing.allocator, "{{\"reset\":[{{\"id\":\"a\",\"role\":\"assistant\",\"status\":\"streaming\",\"parts\":[{s}]}}]}}", .{case[0]});
        defer testing.allocator.free(text);
        var frame = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
        defer frame.deinit();
        try t.apply(frame.value);
        try testing.expectEqual(case[1], activity(&t).writing);
    }
}

test "working trailer uses GPUI's elapsed formatting and seven-second vocabulary rotation" {
    const testing = std.testing;
    var buf: [48]u8 = undefined;
    try testing.expectEqualStrings("0s", elapsedLabel(&buf, -1));
    try testing.expectEqualStrings("1m 5s", elapsedLabel(&buf, 65));
    try testing.expectEqualStrings("1h 1m", elapsedLabel(&buf, 3665));
    try testing.expectEqualStrings("2d 1h", elapsedLabel(&buf, 176400));
    try testing.expectEqualStrings(word("synthetic", 0), word("synthetic", 6));
    try testing.expect(!std.mem.eql(u8, word("synthetic", 0), word("synthetic", 7)));
    try testing.expectEqualStrings(word("synthetic", 0), word("synthetic", 21 * 7));
}

test "build wait headline names the queued command, or says one is queued (#266)" {
    const testing = std.testing;
    var buf: [160]u8 = undefined;
    try testing.expectEqualStrings("A local build command is queued", buildWaitLabel(&buf, null));
    try testing.expectEqualStrings("Queued for a build slot: zig build test", buildWaitLabel(&buf, .{ .command = "zig build test" }));
    try testing.expectEqualStrings("Queued for a build slot: cargo test -p synthetic and 2 more", buildWaitLabel(&buf, .{ .command = "cargo test -p synthetic", .queued = 3 }));
    // One line, cut without splitting UTF-8, and nothing left is no name.
    try testing.expectEqualStrings("Queued for a build slot: make check", buildWaitLabel(&buf, .{ .command = "make check\nsecond line" }));
    var long: [120]u8 = undefined;
    for (0..60) |i| @memcpy(long[i * 2 ..][0..2], "é");
    const cut = buildWaitLabel(&buf, .{ .command = &long });
    try testing.expect(std.unicode.utf8ValidateSlice(cut));
    try testing.expect(std.mem.endsWith(u8, cut, "…"));
    try testing.expectEqualStrings("A local build command is queued", buildWaitLabel(&buf, .{ .command = "\nonly a second line" }));
}

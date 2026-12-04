//! Issue #243: a follow-up sent from another device is drawn from the chat's
//! `WatchQueue` pending prompts until the pane's transcript holds the same
//! message id. These drive both engine streams in every order the issue
//! names, on the selected pane and on a visible split pane, and check that
//! "Waiting for host" never outlives the completed reply. Synthetic ids and
//! text only.
const std = @import("std");
const testing = std.testing;
const App = @import("app.zig").App;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const feedback = @import("app_send_feedback.zig");

const chat = "a";
const prompt = "SYNTHETIC_FOLLOW_UP_243";
const reply = "SYNTHETIC_REPLY_243";

const earlier =
    \\{"id":"u0","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic earlier question"}],"createdAt":1},
;
const answered =
    \\{"id":"a0","role":"assistant","status":"complete","parts":[{"id":"t","kind":"text","text":"Synthetic earlier answer"}]}
;
const live_answer =
    \\{"id":"a0","role":"assistant","status":"streaming","parts":[{"id":"t","kind":"text","text":"Synthetic earlier answer"}]}
;
const follow_up =
    \\{"id":"m-ios","role":"user","parts":[{"id":"p","kind":"text","text":"SYNTHETIC_FOLLOW_UP_243"}],"createdAt":2}
;
const compacting =
    \\{"id":"r1","role":"assistant","status":"streaming","parts":[{"id":"c","kind":"tool","resolved":false,"call":{"kind":"unknown","name":"Compact context"}}]}
;
const done =
    \\{"id":"r1","role":"assistant","status":"complete","parts":[{"id":"c","kind":"tool","resolved":true,"call":{"kind":"unknown","name":"Compact context"}},{"id":"t","kind":"text","text":"SYNTHETIC_REPLY_243"}]}
;

const tail = "{\"reset\":[" ++ earlier ++ answered ++ "],\"historyPending\":true}";
const tail_live = "{\"reset\":[" ++ earlier ++ live_answer ++ "],\"historyPending\":true}";
const full = "{\"reset\":[" ++ earlier ++ answered ++ "]}";
const full_compacting = "{\"reset\":[" ++ earlier ++ answered ++ "," ++ follow_up ++ "," ++ compacting ++ "]}";
const full_done = "{\"reset\":[" ++ earlier ++ answered ++ "," ++ follow_up ++ "," ++ done ++ "]}";
const tail_done = "{\"reset\":[" ++ earlier ++ answered ++ "," ++ follow_up ++ "," ++ done ++ "],\"historyPending\":true}";
const interrupted = "{\"upsert\":[{\"after\":\"u0\",\"entry\":" ++
    \\{"id":"a0","role":"assistant","status":"aborted","parts":[{"id":"t","kind":"text","text":"Synthetic earlier answer"}]}
++ "}],\"count\":2}";
const add_prompt = "{\"upsert\":[{\"after\":\"a0\",\"entry\":" ++ follow_up ++ "}],\"count\":3}";
const add_compacting = "{\"upsert\":[{\"after\":\"m-ios\",\"entry\":" ++ compacting ++ "}],\"count\":4}";
const add_done = "{\"upsert\":[{\"after\":\"m-ios\",\"entry\":" ++ done ++ "}],\"count\":4}";
/// The same prompt under an id the queue never named.
const add_other_prompt = "{\"upsert\":[{\"after\":\"a0\",\"entry\":" ++
    \\{"id":"m-other","role":"user","parts":[{"id":"p","kind":"text","text":"SYNTHETIC_FOLLOW_UP_243"}],"createdAt":2}
++ "}],\"count\":3}";
const add_other_done = "{\"upsert\":[{\"after\":\"m-other\",\"entry\":" ++ done ++ "}],\"count\":4}";
/// An append to an entry the pane doesn't hold: the client must resubscribe.
const out_of_step = "{\"append\":[{\"entry\":\"missing\",\"part\":\"t\",\"text\":\"x\",\"len\":1}]}";

const queued = "{\"items\":[],\"pendingPrompts\":[{\"messageId\":\"m-ios\",\"text\":\"" ++ prompt ++ "\",\"issuedAt\":1,\"issuedBy\":\"synthetic-phone\"}]}";
const queued_attachments = "{\"items\":[],\"pendingPrompts\":[{\"messageId\":\"m-ios\",\"text\":\"" ++ prompt ++ "\",\"issuedAt\":1,\"issuedBy\":\"synthetic-phone\",\"waitingForAttachments\":true}]}";
const withdrawn = "{\"items\":[],\"pendingPrompts\":[]}";

const Step = union(enum) {
    /// A `WatchDocMessages` item on the pane's live transcript stream.
    doc: []const u8,
    /// A `WatchQueue` item on the chat's live queue stream.
    queue: []const u8,
    /// The transcript stream ends; the client reopens it after its retry.
    end_doc,
    /// The queue stream ends; the client reopens it after its retry.
    end_queue,
    /// This window sends the prompt itself, before any snapshot lists it.
    local_send,
    /// That send call returns ok.
    local_ack,
    /// Time passes without frames.
    wait: f32,
    /// What the pane shows at this point.
    expect: Shown,
};

const Shown = enum {
    waiting,
    attachments,
    /// Neither waiting label.
    settled,
    /// Settled, and the placeholder prompt is gone from the pane.
    gone,
    /// Settled, and the prompt drawn exactly once.
    once,
};

const Ordering = struct {
    name: []const u8,
    steps: []const Step,
    /// The completed reply and the prompt drawn exactly once at the end.
    completes: bool = true,
};

const orderings = [_]Ordering{
    .{ .name = "queue snapshot before the opening tail, completion by delta", .steps = &.{
        .{ .queue = queued },    .{ .doc = tail },           .{ .expect = .waiting },
        .{ .doc = full },        .{ .expect = .waiting },    .{ .doc = add_prompt },
        .{ .expect = .settled }, .{ .doc = add_compacting }, .{ .expect = .settled },
        .{ .doc = add_done },    .{ .queue = withdrawn },    .{ .expect = .settled },
    } },
    .{ .name = "opening tail before the queue snapshot, snapshot withdrawn before completion", .steps = &.{
        .{ .doc = tail },           .{ .queue = queued },    .{ .expect = .waiting },
        .{ .doc = full },           .{ .doc = add_prompt },  .{ .expect = .settled },
        .{ .doc = add_compacting }, .{ .queue = withdrawn }, .{ .expect = .settled },
        .{ .doc = add_done },       .{ .expect = .settled },
    } },
    .{ .name = "catch-up delayed until compaction is under way, completion by delta", .steps = &.{
        .{ .doc = tail },            .{ .queue = queued },    .{ .wait = 5 },       .{ .expect = .waiting },
        .{ .doc = full_compacting }, .{ .expect = .settled }, .{ .doc = add_done }, .{ .queue = withdrawn },
        .{ .expect = .settled },
    } },
    .{
        .name = "full reset with the reply before the snapshot is withdrawn",
        .steps = &.{
            .{ .doc = tail },        .{ .queue = queued },    .{ .expect = .waiting },
            .{ .doc = full_done },   .{ .expect = .settled },
            // The command is still Pending while the host executes it.
            .{ .queue = queued },
            .{ .expect = .settled }, .{ .queue = withdrawn }, .{ .expect = .settled },
        },
    },
    .{ .name = "snapshot withdrawn before the transcript catches up", .steps = &.{
        .{ .doc = tail },        .{ .queue = queued },       .{ .expect = .waiting },
        .{ .queue = withdrawn }, .{ .expect = .gone },       .{ .doc = full },
        .{ .doc = add_prompt },  .{ .doc = add_compacting }, .{ .doc = add_done },
        .{ .expect = .settled },
    } },
    .{ .name = "interrupted turn, then a new session starts with compaction", .steps = &.{
        .{ .doc = tail_live },                                        .{ .queue = queued },    .{ .expect = .waiting },
        .{ .doc = "{\"reset\":[" ++ earlier ++ live_answer ++ "]}" }, .{ .doc = interrupted }, .{ .expect = .waiting },
        .{ .doc = add_prompt },                                       .{ .expect = .settled }, .{ .doc = add_compacting },
        .{ .doc = add_done },                                         .{ .queue = withdrawn }, .{ .expect = .settled },
    } },
    .{
        .name = "transcript stream reconnects mid-turn, completion by full reset only",
        .steps = &.{
            .{ .doc = tail },        .{ .queue = queued }, .{ .doc = full },      .{ .expect = .waiting },
            .end_doc,                .{ .wait = 3 },
            // A peer's reopened watch asks for a tail first; a complete pane
            // ignores it and waits for the authoritative reset.
                  .{ .doc = tail_done }, .{ .doc = full_done },
            .{ .expect = .settled },
        },
    },
    .{ .name = "queue stream reconnects while the host is executing", .steps = &.{
        .{ .doc = tail },        .{ .queue = queued },    .{ .doc = full },     .{ .expect = .waiting },
        .end_queue,              .{ .wait = 3 },          .{ .queue = queued }, .{ .expect = .waiting },
        .{ .doc = add_prompt },  .{ .expect = .settled }, .end_queue,           .{ .wait = 3 },
        .{ .queue = queued },    .{ .expect = .settled }, .{ .doc = add_done }, .{ .queue = withdrawn },
        .{ .expect = .settled },
    } },
    .{ .name = "queue withdrawal never arrives, completion by transcript only", .steps = &.{
        .{ .doc = tail },        .{ .queue = queued },       .{ .doc = full },     .{ .expect = .waiting },
        .{ .doc = add_prompt },  .{ .doc = add_compacting }, .{ .doc = add_done }, .{ .wait = 5 },
        .{ .expect = .settled },
    } },
    .{ .name = "transcript out of step mid-turn, resubscribed for a fresh reset", .steps = &.{
        .{ .doc = tail },        .{ .queue = queued }, .{ .doc = full },      .{ .expect = .waiting },
        .{ .doc = out_of_step }, .{ .wait = 3 },       .{ .doc = tail_done }, .{ .doc = full_done },
        .{ .expect = .settled },
    } },
    // Not producible by the engine: the host writes the user row under the
    // Run command's own message id (doc_host.rs `execute`, sessions.rs
    // `dispatch_inner`). Kept to pin that the placeholder is then cleared
    // only by the queue's withdrawal.
    .{ .name = "transcript row under another id, cleared only by the withdrawal", .completes = false, .steps = &.{
        .{ .doc = tail },             .{ .queue = queued },       .{ .doc = full },
        .{ .doc = add_other_prompt }, .{ .doc = add_other_done }, .{ .expect = .waiting },
        .{ .queue = withdrawn },      .{ .expect = .once },
    } },
    // A send this window made is working, not waiting, until the host's
    // snapshot lists it as undelivered.
    .{ .name = "own send in flight, then listed, then echoed", .steps = &.{
        .{ .doc = tail },        .{ .doc = full },           .local_send,            .{ .expect = .settled },
        .{ .queue = queued },    .{ .expect = .waiting },    .{ .doc = add_prompt }, .{ .expect = .settled },
        .local_ack,              .{ .doc = add_compacting }, .{ .doc = add_done },   .{ .queue = withdrawn },
        .{ .expect = .settled },
    } },
    // Legitimate waiting stays.
    .{ .name = "a send the host has not adopted keeps waiting", .completes = false, .steps = &.{
        .{ .doc = tail }, .{ .queue = queued }, .{ .doc = full }, .{ .wait = 10 }, .{ .expect = .waiting },
    } },
    .{ .name = "a send waiting for attachment bytes says so", .completes = false, .steps = &.{
        .{ .doc = tail }, .{ .queue = queued_attachments }, .{ .doc = full }, .{ .wait = 10 }, .{ .expect = .attachments },
    } },
};

const Pane = enum { selected, split };

fn isStream(method: []const u8) bool {
    return std.mem.eql(u8, method, "WatchDocMessages") or
        std.mem.eql(u8, method, "WatchQueue") or
        std.mem.eql(u8, method, "WatchToolProgress");
}

fn methodOf(a: *const App, id: i64) !?[]const u8 {
    for (a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"method\":\"WatchDocMessages\"") == null and
            std.mem.indexOf(u8, frame, "\"method\":\"WatchQueue\"") == null and
            std.mem.indexOf(u8, frame, "\"method\":\"WatchToolProgress\"") == null) continue;
        const p = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer p.deinit();
        if (p.value.object.get("id").?.integer == id) return if (isStream(p.value.object.get("method").?.string)) "stream" else null;
    }
    return null;
}

/// The scene answers nothing for the streams these tests drive: drop its
/// "isn't in this scene" errors so each stream stays open like a live one.
fn keepStreamsOpen(a: *App) !void {
    var i: usize = 0;
    while (i < a.engine.queued.items.len) {
        const frame = a.engine.queued.items[i];
        const p = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer p.deinit();
        if ((try methodOf(a, p.value.object.get("id").?.integer)) != null) {
            testing.allocator.free(frame);
            _ = a.engine.queued.orderedRemove(i);
        } else i += 1;
    }
}

/// One frame can build the view up to four times (nanoui `frame.run`
/// relayout passes), and every build ticks the app, which delivers the
/// scene's queued replies. A stream the first build opens would then hear
/// the scene's "isn't in this scene" before the next frame boundary, and
/// whether a frame relays out depends on the platform's text measurement
/// (it does on the Windows runner). So open every stream the frame would
/// open before it starts, at the frame's own time, and drop the scene's
/// replies to them.
fn openStreams(h: *Harness) !void {
    try keepStreamsOpen(&h.a);
    _ = h.a.tick(h.t.time);
    h.a.syncPeers();
    try keepStreamsOpen(&h.a);
}

fn frames(h: *Harness, seconds: f32) !void {
    var elapsed: f32 = 0;
    while (true) {
        try openStreams(h);
        h.t.frame();
        elapsed += h.t.dt;
        if (elapsed >= seconds) break;
    }
    try keepStreamsOpen(&h.a);
}

/// The newest still-open call of `method` for the chat.
fn liveCall(a: *const App, method: []const u8) !u64 {
    var found: ?u64 = null;
    for (a.engine.sent.items) |frame| {
        const p = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer p.deinit();
        if (!std.mem.eql(u8, p.value.object.get("method").?.string, method)) continue;
        const params = p.value.object.get("params") orelse continue;
        if (params != .object) continue;
        const id = params.object.get("chatId") orelse continue;
        if (id != .string or !std.mem.eql(u8, id.string, chat)) continue;
        const call: u64 = @intCast(p.value.object.get("id").?.integer);
        if (a.engine.mux.pending.contains(call)) found = call;
    }
    if (found) |call| return call;
    // Say why, so a CI-only failure can be read from its log.
    std.debug.print("no open {s} for chat {s}; engine={s} selected={?s} peers={d}\n", .{ method, chat, @tagName(a.engine.state), a.selected, a.peers.items.len });
    for (a.peers.items) |p| std.debug.print("  peer {s} watch={?d} retry_at={?}\n", .{ p.id, p.watch, p.retry_at });
    if (a.tabs.layout()) |split| std.debug.print("  split panes={d} focus={d} zoomed={}\n", .{ split.panes.items.len, split.focus, split.zoomed }) else std.debug.print("  no split\n", .{});
    for (a.engine.sent.items) |frame| if (std.mem.indexOf(u8, frame, method) != null) std.debug.print("  sent {s}\n", .{frame});
    for (a.live_progress.feeds.items) |f| std.debug.print("  feed {s} queue watch={?d} retry_at={d}\n", .{ f.chat, f.pending_watch, f.pending_retry_at });
    return error.StreamNotOpen;
}

fn deliver(h: *Harness, method: []const u8, item: []const u8) !void {
    const id = try liveCall(&h.a, method);
    const text = try std.fmt.allocPrint(testing.allocator, "{{\"id\":{d},\"item\":{s}}}", .{ id, item });
    defer testing.allocator.free(text);
    try h.a.engine.mux.dispatch(text);
    try frames(h, 0.05);
}

fn end(h: *Harness, method: []const u8) !void {
    const id = try liveCall(&h.a, method);
    const text = try std.fmt.allocPrint(testing.allocator, "{{\"id\":{d},\"done\":true}}", .{id});
    defer testing.allocator.free(text);
    try h.a.engine.mux.dispatch(text);
    try frames(h, 0.05);
}

/// Text nodes drawn that contain `s`.
fn drawn(h: *Harness, s: []const u8) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.indexOf(u8, tx.str, s) != null) {
            n += 1;
        },
        else => {},
    };
    return n;
}

fn open(h: *Harness, pane: Pane) !void {
    try h.init(false);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{}", .{});
    h.a.engine.state = .connected;
    App.stateChanged(&h.a, .connected);
    if (pane == .split) {
        // Chat `a` stays visible in the other pane while `b` has focus.
        h.a.splitPane(.horizontal);
        h.a.openChat("b", null);
        try testing.expectEqualStrings("b", h.a.selected.?);
    }
    try frames(h, 0.1);
    if (pane == .split) {
        try testing.expect(h.a.peer(chat) != null);
        try testing.expect(h.a.peer(chat).?.watch != null);
    }
}

fn check(h: *Harness, shown: Shown, name: []const u8, pane: Pane, at: usize) !void {
    const waiting = h.t.hasText("Waiting for host");
    const attachments = h.t.hasText("Waiting for attachments");
    const ok = switch (shown) {
        .waiting => waiting and !attachments,
        .attachments => attachments and !waiting,
        .settled => !waiting and !attachments,
        .gone => !waiting and !attachments and drawn(h, prompt) == 0,
        .once => !waiting and !attachments and drawn(h, prompt) == 1,
    };
    if (!ok) {
        std.debug.print("send feedback ordering \"{s}\" on the {s} pane, step {d}: expected {s}, drew waiting={} attachments={}\n", .{ name, @tagName(pane), at, @tagName(shown), waiting, attachments });
        return error.TestUnexpectedResult;
    }
}

fn localSend(h: *Harness) !void {
    _ = try feedback.begin(&h.a, chat, "m-ios", prompt, &.{});
    try frames(h, 0.05);
}

/// This window's own send call returns ok.
fn localAck(h: *Harness) !void {
    for (h.a.pending_sends.items) |p| if (!p.remote and std.mem.eql(u8, p.chat, chat)) {
        p.finished = true;
    };
    try frames(h, 0.05);
}

fn steps(h: *Harness, ordering: Ordering, pane: Pane) !void {
    for (ordering.steps, 0..) |step, at| switch (step) {
        .doc => |item| try deliver(h, "WatchDocMessages", item),
        .queue => |item| try deliver(h, "WatchQueue", item),
        .end_doc => try end(h, "WatchDocMessages"),
        .end_queue => try end(h, "WatchQueue"),
        .local_send => try localSend(h),
        .local_ack => try localAck(h),
        .wait => |s| try frames(h, s),
        .expect => |shown| try check(h, shown, ordering.name, pane, at),
    };
    if (!ordering.completes) return;
    // The reply is drawn, and the prompt once: never a placeholder beside its row.
    if (drawn(h, reply) == 0 or drawn(h, prompt) != 1) {
        std.debug.print("send feedback ordering \"{s}\" on the {s} pane: reply drawn {d}x, prompt drawn {d}x\n", .{ ordering.name, @tagName(pane), drawn(h, reply), drawn(h, prompt) });
        return error.TestUnexpectedResult;
    }
    // The frame boundary lets go of every placeholder once the turn is done.
    for (h.a.pending_sends.items) |p| if (std.mem.eql(u8, p.chat, chat)) {
        std.debug.print("send feedback ordering \"{s}\" on the {s} pane: a placeholder outlived the reply (remote={}, withdrawn={})\n", .{ ordering.name, @tagName(pane), p.remote, p.withdrawn });
        return error.TestUnexpectedResult;
    };
}

/// Every ordering runs, so a failure names each one it breaks.
fn runAll(pane: Pane) !void {
    var failed: usize = 0;
    for (orderings) |ordering| {
        var h: Harness = undefined;
        try open(&h, pane);
        defer h.deinit();
        steps(&h, ordering, pane) catch |err| {
            std.debug.print("send feedback ordering \"{s}\" on the {s} pane failed: {s}\n", .{ ordering.name, @tagName(pane), @errorName(err) });
            failed += 1;
        };
    }
    try testing.expectEqual(@as(usize, 0), failed);
}

// #243: "Waiting for host" reported after the host had completed the reply.
test "send feedback orderings: each settles with the reply on the selected pane" {
    try runAll(.selected);
}

test "send feedback orderings: each settles with the reply on a visible split pane" {
    try runAll(.split);
}

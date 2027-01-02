//! Live-only progress belongs to the visible chat, never to transcript content.
const std = @import("std");
const App = @import("app.zig").App;
const rpc = @import("rpc.zig");
const requests = @import("requests.zig");
const tabs = @import("tabs.zig");
const glimmer = @import("glimmer_progress.zig");
const retry_s: f64 = 2;

pub const State = struct {
    feeds: std.ArrayList(*Feed) = .empty,
};

const Feed = struct {
    app: *App,
    chat: []u8,
    watch: ?u64 = null,
    pending_watch: ?u64 = null,
    retry_at: f64 = 0,
    pending_retry_at: f64 = 0,
    since: ?i64 = null,
    /// How many follow-ups wait in this chat's queue, once its watch says.
    queued: ?usize = null,
    tails: @import("app_tool_progress.zig").State,
    model_progress: glimmer.State = .{},

    fn onModelProgress(f: *Feed, id: u64, reply: rpc.Reply) void {
        f.model_progress.reply(id, reply);
        f.app.redraw();
    }

    fn progress(f: *Feed, id: u64, reply: rpc.Reply) void {
        if (f.watch != id) return;
        switch (reply) {
            .item => |value| {
                const changed = f.tails.replaceChanged(f.app, value) catch return;
                if (!changed) return;
                f.since = buildWaitSince(value);
            },
            .done, .err => {
                f.watch = null;
                f.since = null;
                f.tails.clear(f.app);
                f.retry_at = f.app.now + retry_s;
            },
            .ok => {},
        }
        f.app.redraw();
    }

    fn pending(f: *Feed, id: u64, reply: rpc.Reply) void {
        if (f.pending_watch != id) return;
        switch (reply) {
            .item => |value| {
                const rows = @import("queue.zig").items(value);
                f.queued = if (rows == .array) rows.array.items.len else null;
                @import("app_send_feedback.zig").syncRemote(f.app, f.chat, value);
                // This pane's approval may have been answered: how that went.
                @import("app_question.zig").onQueueFrame(f.app, f.chat, value);
            },
            .done, .err => {
                f.queued = null;
                f.pending_watch = null;
                f.pending_retry_at = f.app.now + retry_s;
            },
            .ok => {},
        }
        f.app.redraw();
    }

    fn cancel(f: *Feed) void {
        f.model_progress.clear(f.app);
        if (f.watch) |id| {
            f.app.engine.cancel(id);
            f.tails.clear(f.app);
        }
        if (f.pending_watch) |id| f.app.engine.cancel(id);
        f.watch = null;
        f.pending_watch = null;
        f.queued = null;
        f.since = null;
    }
};

fn string(value: std.json.Value, key: []const u8) ?[]const u8 {
    if (value != .object) return null;
    const v = value.object.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

/// The reserved record is the protocol's explicit signal, not a quiet-model heuristic.
pub fn buildWaitSince(value: std.json.Value) ?i64 {
    if (value != .object) return null;
    const list = value.object.get("items") orelse return null;
    if (list != .array) return null;
    var earliest: ?i64 = null;
    for (list.array.items) |item| {
        if (!std.mem.eql(u8, string(item, "toolId") orelse continue, "harness:build-wait")) continue;
        if (!std.mem.eql(u8, string(item, "state") orelse continue, "waiting")) continue;
        const raw = string(item, "output") orelse continue;
        if (raw.len == 0) continue;
        const digits = if (raw[0] == '+') raw[1..] else raw;
        if (digits.len == 0) continue;
        var valid = true;
        for (digits) |ch| if (!std.ascii.isDigit(ch)) {
            valid = false;
            break;
        };
        if (!valid) continue;
        const since = std.fmt.parseInt(i64, digits, 10) catch continue;
        if (since > 0) earliest = if (earliest) |old| @min(old, since) else since;
    }
    return earliest;
}

pub fn waitingSince(a: *const App, chat: []const u8) ?i64 {
    for (a.live_progress.feeds.items) |f| if (std.mem.eql(u8, f.chat, chat)) return f.since;
    return null;
}

pub fn modelProgress(a: *const App, chat: []const u8) ?glimmer.Sample {
    for (a.live_progress.feeds.items) |f| if (std.mem.eql(u8, f.chat, chat)) return f.model_progress.sample;
    return null;
}

/// The command a live build wait names (#266), only while the wait is live.
pub fn waitingCommand(a: *const App, chat: []const u8) ?@import("app_tool_progress.zig").BuildWaitCommand {
    if (waitingSince(a, chat) == null) return null;
    return forChat(a, chat).build_wait_command;
}

fn wantedChats(a: *const App, out: *[tabs.max_panes]?[]const u8) usize {
    var n: usize = 0;
    if (a.view.settings_open) return 0;
    if (a.selected) |id| {
        out[n] = id;
        n += 1;
    }
    if (a.tabs.layout()) |split| if (!split.zoomed) {
        for (split.panes.items) |pane| if (pane) |id| {
            var duplicate = false;
            for (out[0..n]) |old| if (std.mem.eql(u8, old.?, id)) {
                duplicate = true;
                break;
            };
            if (!duplicate and n < out.len) {
                out[n] = id;
                n += 1;
            }
        };
    };
    return n;
}

pub fn tick(a: *App, now: f64) ?f64 {
    var ids: [tabs.max_panes]?[]const u8 = @splat(null);
    const count = wantedChats(a, &ids);
    var i: usize = 0;
    while (i < a.live_progress.feeds.items.len) {
        const f = a.live_progress.feeds.items[i];
        const keep = for (ids[0..count]) |id| {
            if (std.mem.eql(u8, f.chat, id.?)) break true;
        } else false;
        if (!keep) {
            f.cancel();
            @import("app_send_feedback.zig").clearRemote(a, f.chat);
            f.tails.deinit();
            a.gpa.free(f.chat);
            a.gpa.destroy(f);
            _ = a.live_progress.feeds.swapRemove(i);
        } else i += 1;
    }
    for (ids[0..count]) |id| {
        const found = for (a.live_progress.feeds.items) |f| {
            if (std.mem.eql(u8, f.chat, id.?)) break true;
        } else false;
        if (found) continue;
        const f = a.gpa.create(Feed) catch continue;
        const chat = a.gpa.dupe(u8, id.?) catch {
            a.gpa.destroy(f);
            continue;
        };
        f.* = .{ .app = a, .chat = chat, .tails = .init(a.gpa) };
        a.live_progress.feeds.append(a.gpa, f) catch {
            f.tails.deinit();
            a.gpa.free(chat);
            a.gpa.destroy(f);
        };
    }
    var next: ?f64 = null;
    for (a.live_progress.feeds.items) |f| {
        if (!a.engine.up()) {
            f.cancel();
            f.retry_at = 0;
            f.pending_retry_at = 0;
            continue;
        }
        if (f.watch == null) {
            if (now >= f.retry_at) {
                f.watch = a.send_(requests.watchToolProgress(f.chat), .of(Feed, f, Feed.progress));
                f.retry_at = now + retry_s;
            }
            if (f.watch == null) next = if (next) |old| @min(old, f.retry_at) else f.retry_at;
        }
        const selected = if (a.selected) |id| std.mem.eql(u8, id, f.chat) else false;
        if (selected and f.since == null and f.tails.waiting == null) {
            if (f.model_progress.tick(a, f.chat, now, .of(Feed, f, Feed.onModelProgress))) |t|
                next = if (next) |old| @min(old, t) else t;
        } else f.model_progress.clear(a);
        if (selected) {
            // The open chat's own queue watch counts it now.
            f.queued = null;
            if (f.pending_watch) |id| a.engine.cancel(id);
            f.pending_watch = null;
        } else if (f.pending_watch == null) {
            if (now >= f.pending_retry_at) {
                f.pending_watch = a.send_(requests.watchQueue(f.chat), .of(Feed, f, Feed.pending));
                f.pending_retry_at = now + retry_s;
            }
            if (f.pending_watch == null) next = if (next) |old| @min(old, f.pending_retry_at) else f.pending_retry_at;
        }
    }
    return next;
}

pub fn deinit(a: *App) void {
    for (a.live_progress.feeds.items) |f| {
        f.cancel();
        f.tails.deinit();
        a.gpa.free(f.chat);
        a.gpa.destroy(f);
    }
    a.live_progress.feeds.deinit(a.gpa);
}

test "restore waiting protocol uses the same data vectors as the Rust host (#606)" {
    const testing = std.testing;
    const path = try std.fs.path.join(testing.allocator, &.{ @import("parity_options").protocol_dir, "build-wait.json" });
    defer testing.allocator.free(path);
    const body = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(body);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, body, .{});
    defer parsed.deinit();
    for (parsed.value.object.get("cases").?.array.items) |case| {
        const expected = case.object.get("expected").?;
        const since: ?i64 = if (expected == .integer) expected.integer else null;
        testing.expectEqual(since, buildWaitSince(case)) catch |err| {
            std.debug.print("build-wait vector: {s}\n", .{case.object.get("name").?.string});
            return err;
        };
        var state: @import("app_tool_progress.zig").State = .init(testing.allocator);
        defer state.deinit();
        try state.replace(null, case);
        const got = state.build_wait_command;
        if (case.object.get("command")) |want| {
            errdefer std.debug.print("build-wait command vector: {s}\n", .{case.object.get("name").?.string});
            try testing.expect(got != null);
            try testing.expectEqualStrings(want.object.get("command").?.string, got.?.command);
            try testing.expectEqual(want.object.get("queued").?.integer, @as(i64, got.?.queued));
        } else {
            errdefer std.debug.print("build-wait command vector: {s}\n", .{case.object.get("name").?.string});
            try testing.expect(got == null);
        }
    }
}

const empty: @import("app_tool_progress.zig").State = .init(std.heap.page_allocator);

/// Same feed as build-slot waits, keyed by parent chat (including visible peers).
/// The queue count a visible, unselected pane's watch last gave.
pub fn queuedFor(a: *const App, chat: []const u8) ?usize {
    for (a.live_progress.feeds.items) |f| if (std.mem.eql(u8, f.chat, chat)) return f.queued;
    return null;
}

pub fn forChat(a: *const App, chat: ?[]const u8) *const @import("app_tool_progress.zig").State {
    const id = chat orelse return &empty;
    for (a.live_progress.feeds.items) |f| if (std.mem.eql(u8, f.chat, id)) return &f.tails;
    return &empty;
}

/// Apply a synthetic or wire snapshot without installing a second subscription.
pub fn apply(a: *App, chat: []const u8, value: std.json.Value) !void {
    for (a.live_progress.feeds.items) |f| if (std.mem.eql(u8, f.chat, chat)) {
        f.since = buildWaitSince(value);
        return f.tails.replace(a, value);
    };
    const f = try a.gpa.create(Feed);
    errdefer a.gpa.destroy(f);
    const owned = try a.gpa.dupe(u8, chat);
    errdefer a.gpa.free(owned);
    f.* = .{ .app = a, .chat = owned, .since = buildWaitSince(value), .tails = .init(a.gpa) };
    errdefer f.tails.deinit();
    try f.tails.replace(a, value);
    try a.live_progress.feeds.append(a.gpa, f);
}

test "809 one existing progress watch per visible chat keeps snapshots isolated and clears on disconnect" {
    const testing = std.testing;
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.openChat("synthetic-parent", null);
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"WatchToolProgress\":{}}", .{});
    a.engine.state = .connected;
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"items":[{"toolId":"agent","output":"Synthetic tail","state":"running"}]}
    , .{});
    defer parsed.deinit();
    try apply(&a, "synthetic-parent", parsed.value);
    try apply(&a, "other-parent", parsed.value);
    try testing.expect(forChat(&a, "missing").find("agent") == null);
    _ = tick(&a, 0);
    _ = tick(&a, 0.5);
    try testing.expectEqual(@as(usize, 1), a.engine.sent.items.len);
    try testing.expectEqual(@as(usize, 1), a.live_progress.feeds.items.len);
    try testing.expectEqualStrings("Synthetic tail", forChat(&a, "synthetic-parent").find("agent").?.output);
    try testing.expect(forChat(&a, "other-parent").find("agent") == null);
    a.engine.state = .disconnected;
    _ = tick(&a, 1);
    try testing.expect(forChat(&a, "synthetic-parent").find("agent") == null);
}

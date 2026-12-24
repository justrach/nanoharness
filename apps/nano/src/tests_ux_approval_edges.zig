//! What the approval card's own tests left open (docs/test-plans/approval-card.md):
//! a test for each change to the code that nothing noticed, then what broke
//! under attack. Under nanoui's Tester with a fake engine and the app's own
//! clock. Made-up chats, commands and paths only.
const std = @import("std");
const json = std.json;
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const tr = @import("transcript.zig");
const question = @import("app_question.zig");
const outcome = @import("question_outcome.zig");
const testing = std.testing;

const owner = "chat-owner";
const neighbor = "chat-neighbor";

const Found = struct { id: u64, node: u32, label: []const u8, enabled: bool, rect: ui.Rect };

const Fixture = struct {
    a: App,
    t: ui.Tester,
    arena: std.heap.ArenaAllocator,
    /// The heading the next request comes under.
    header: []const u8 = "Approve command",

    const Options = struct { width: f32 = 1200, height: f32 = 780, reply: []const u8 = "{\"commandId\":\"command-1\"}" };

    fn init(h: *Fixture, o: Options) !void {
        @import("theme.zig").registerFonts();
        h.header = "Approve command";
        h.arena = .init(testing.allocator);
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = true;
        h.a.offscreen = true;
        h.a.view.sidebar_open = false;
        h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator, try std.fmt.allocPrint(h.arena.allocator(),
            \\{{"QueueCommand":{s},"FocusChat":{{}},"Mutate":{{}},"QueueMessage":{{"id":"queued-1"}}}}
        , .{o.reply}), .{});
        h.a.engine.state = .connected;
        const chats = try json.parseFromSlice(json.Value, testing.allocator,
            \\[{"id":"chat-owner","deviceId":"d","title":"Tidy the project","archived":false,"config":{"harness":"graff"}},
            \\ {"id":"chat-neighbor","deviceId":"d","title":"Write the notes","archived":false,"config":{"harness":"graff"}}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.a.settings.setText("followUpBehavior", "queue");
        h.a.caps.queue = true;
        h.a.openChat(owner, null);
        try h.status("working");
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = o.width, .height = o.height, .dark = true });
        h.t.ctx.reduced_motion = true;
        h.draw();
    }

    fn deinit(h: *Fixture) void {
        h.t.deinit();
        h.a.deinit();
        h.arena.deinit();
    }

    fn draw(h: *Fixture) void {
        h.t.ctx.changed = true;
        for (0..6) |_| h.t.frame();
    }

    fn wait(h: *Fixture, seconds: f32) void {
        h.t.ctx.changed = true;
        h.t.advance(seconds);
    }

    fn status(h: *Fixture, now: []const u8) !void {
        const text = try std.fmt.allocPrint(h.arena.allocator(),
            \\[{{"chatId":"{s}","status":"{s}"}},{{"chatId":"{s}","status":"{s}"}}]
        , .{ owner, now, neighbor, now });
        const parsed = try json.parseFromSlice(json.Value, testing.allocator, text, .{});
        defer parsed.deinit();
        try h.a.sessions.replace(parsed.value);
        for (h.a.sessions.items) |*s| s.updated_ms = h.a.nowMs();
    }

    /// `t` becomes a turn that asks `text` under `request`.
    fn put(h: *Fixture, t: *tr.Transcript, request: []const u8, text: []const u8, resolved: bool) !void {
        const doc = try json.Stringify.valueAlloc(h.arena.allocator(), .{ .reset = .{
            .{ .id = "u1", .role = "user", .parts = .{.{ .id = "p0", .kind = "text", .text = "Tidy the project" }} },
            .{ .id = "a1", .role = "assistant", .status = "streaming", .parts = .{
                .{ .id = "p1", .kind = "text", .text = "Looking at the project now." },
                .{ .id = "p2", .kind = "input", .requestId = request, .resolved = resolved, .questions = .{
                    .{ .id = "q0", .header = h.header, .question = text, .options = .{ "Yes", "No" } },
                } },
            } },
        } }, .{});
        const parsed = try json.parseFromSlice(json.Value, testing.allocator, doc, .{});
        defer parsed.deinit();
        try t.apply(parsed.value);
    }

    /// Asks to run `command` in the open chat, without a frame.
    fn ask(h: *Fixture, request: []const u8, command: []const u8) !void {
        try h.put(&h.a.transcript, request, try h.asking(command), false);
        try h.status("awaitingInput");
    }

    fn arrive(h: *Fixture, request: []const u8, command: []const u8) !void {
        try h.ask(request, command);
        h.draw();
    }

    fn asking(h: *Fixture, command: []const u8) ![]const u8 {
        return std.fmt.allocPrint(h.arena.allocator(), "The agent wants to run `{s}`. Allow it?", .{command});
    }

    fn box(h: *Fixture) !void {
        h.a.view.focus_composer = true;
        h.draw();
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    }

    fn enter(h: *Fixture) void {
        if (!h.t.shortcut(.{ .key = ui.Shortcut.enter })) h.t.key(.enter);
    }

    fn tabTo(h: *Fixture, id: u64) !void {
        for (0..64) |_| {
            if (h.t.ctx.focus == id) return;
            h.t.key(.tab);
        }
        return error.TabNeverGotThere;
    }

    fn find(h: *Fixture, verb: []const u8, about: []const u8) ?Found {
        for (h.t.ctx.a11y_items.items) |item| {
            if (item.role != .button or !std.mem.startsWith(u8, item.label, verb)) continue;
            if (std.mem.indexOf(u8, item.label, about) == null) continue;
            const name = h.arena.allocator().dupe(u8, item.label) catch return null;
            return .{ .id = item.id, .node = item.node_index, .label = name, .enabled = item.enabled, .rect = h.t.ctx.node(item.node_index).rect };
        }
        return null;
    }

    fn button(h: *Fixture, verb: []const u8, about: []const u8) !Found {
        return h.find(verb, about) orelse error.NoSuchButton;
    }

    fn click(h: *Fixture, r: ui.Rect) void {
        h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        h.draw();
    }

    fn calls(h: *Fixture, method: []const u8) ![]const json.Value {
        const ar = h.arena.allocator();
        var out: std.ArrayList(json.Value) = .empty;
        for (h.a.engine.sent.items) |text| {
            const v = try json.parseFromSliceLeaky(json.Value, ar, text, .{ .allocate = .alloc_always });
            const sent = v.object.get("method") orelse continue;
            if (std.mem.eql(u8, sent.string, method)) try out.append(ar, v.object.get("params").?);
        }
        return out.items;
    }

    /// "chat request label" for each answer sent so far.
    fn answers(h: *Fixture) ![]const []const u8 {
        const ar = h.arena.allocator();
        var out: std.ArrayList([]const u8) = .empty;
        for (try h.calls("QueueCommand")) |p| {
            const command = p.object.get("command").?.object;
            if (!std.mem.eql(u8, command.get("kind").?.string, "respondInput")) continue;
            const label = command.get("answers").?.array.items[0].object.get("labels").?.array.items[0].string;
            try out.append(ar, try std.fmt.allocPrint(ar, "{s} {s} {s}", .{ p.object.get("chatId").?.string, command.get("requestId").?.string, label }));
        }
        return out.items;
    }

    fn expectAnswers(h: *Fixture, want: []const []const u8) !void {
        const got = try h.answers();
        try testing.expectEqual(want.len, got.len);
        for (want, got) |w, g| try testing.expectEqualStrings(w, g);
    }

    /// The engine's replies held so far reach the app.
    fn release(h: *Fixture) !void {
        const e = &h.a.engine;
        e.hold = false;
        try e.queued.appendSlice(e.gpa, e.held.items);
        e.held.clearRetainingCapacity();
        h.draw();
    }

    /// The host's word on the answer sent as "command-1" in `chat`.
    fn report(h: *Fixture, chat: []const u8, now: []const u8, reason: []const u8) !void {
        const text = try json.Stringify.valueAlloc(h.arena.allocator(), .{ .items = .{}, .pendingPrompts = .{}, .commands = .{
            .{ .id = "command-1", .kind = "respondInput", .requestId = "req-1", .status = now, .resolution = reason },
        } }, .{});
        const ledger = try json.parseFromSlice(json.Value, testing.allocator, text, .{});
        defer ledger.deinit();
        question.onQueueFrame(&h.a, chat, ledger.value);
        h.draw();
    }

    fn within(h: *Fixture, node: u32, ancestor: u32) bool {
        var at = node;
        while (true) {
            if (at == ancestor) return true;
            if (at == 0 or at >= h.t.ctx.nodes.items.len) return false;
            at = h.t.ctx.node(at).parent;
        }
    }

    /// The card's own box: the nearest one around its Allow button that has
    /// a background and rounded corners.
    fn card(h: *Fixture, about: []const u8) !u32 {
        const allow = try h.button("Allow", about);
        var at = h.t.ctx.node(allow.node).parent;
        while (at != 0) : (at = h.t.ctx.node(at).parent) {
            const st = h.t.ctx.node(at).style;
            if (st.background != null and st.border != null) return at;
        }
        return error.NoCard;
    }

    fn cardText(h: *Fixture, about: []const u8) ![]const u8 {
        const ar = h.arena.allocator();
        const on = try h.card(about);
        var out: std.ArrayList(u8) = .empty;
        for (h.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
            .text => |tx| if (h.within(@intCast(i), on)) {
                try out.appendSlice(ar, tx.str);
                try out.append(ar, '\n');
            },
            else => {},
        };
        return out.items;
    }

    /// The text holding `part` on the card about `about`, and the box it
    /// scrolls in.
    const Command = struct { text: u32, scroll: u32 };

    fn commandOn(h: *Fixture, about: []const u8, part: []const u8) !Command {
        const on = try h.card(about);
        for (h.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
            .text => |tx| if (has(tx.str, part) and h.within(@intCast(i), on)) {
                var up = n.parent;
                while (up != 0) : (up = h.t.ctx.node(up).parent) {
                    if (h.t.ctx.node(up).style.scroll) return .{ .text = @intCast(i), .scroll = up };
                }
            },
            else => {},
        };
        return error.NoCommand;
    }

    /// Two chats side by side, the owner's first and the neighbour's in
    /// front, each asking.
    fn split(h: *Fixture) !void {
        h.a.splitOpening(.horizontal, neighbor);
        h.draw();
        const other = h.a.peer(owner) orelse return error.NoOwnerPane;
        try h.put(&other.transcript, "req-1", try h.asking("make owner"), false);
        try h.put(&h.a.transcript, "req-2", try h.asking("make neighbor"), false);
        try h.status("awaitingInput");
        h.wait(armed);
    }

    /// The ids of the open `method` streams about `chat`, as the engine has them.
    fn streams(h: *Fixture, method: []const u8, chat: ?[]const u8) ![]const u64 {
        const ar = h.arena.allocator();
        var out: std.ArrayList(u64) = .empty;
        for (h.a.engine.sent.items) |text| {
            const v = try json.parseFromSliceLeaky(json.Value, ar, text, .{ .allocate = .alloc_always });
            const sent = v.object.get("method") orelse continue;
            if (!std.mem.eql(u8, sent.string, method)) continue;
            if (chat) |id| if (!std.mem.eql(u8, v.object.get("params").?.object.get("chatId").?.string, id)) continue;
            const id: u64 = @intCast(v.object.get("id").?.integer);
            if (h.a.engine.mux.pending.contains(id)) try out.append(ar, id);
        }
        return out.items;
    }

    fn deliver(h: *Fixture, frame: anytype) !void {
        const text = try json.Stringify.valueAlloc(h.arena.allocator(), frame, .{ .emit_null_optional_fields = false });
        try h.a.engine.mux.dispatch(text);
    }

    fn deleteOpen(h: *Fixture) !void {
        h.a.chats_synced = true;
        @import("view_chat_menu.zig").deleteChat(&h.a, h.a.selected.?);
        h.draw();
        try h.t.clickText("Delete");
        h.draw();
    }
};

fn has(text: []const u8, part: []const u8) bool {
    return std.mem.indexOf(u8, text, part) != null;
}

fn times(ar: std.mem.Allocator, part: []const u8, n: usize) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (0..n) |_| try out.appendSlice(ar, part);
    return out.items;
}

/// Long enough for the buttons to work.
const armed: f32 = 0.7;
const json_prefix = "Allow this OpenCode request once? ";

// ── changes nothing noticed ──────────────────────────────────────────

test "ux approval: coming back from Settings starts the half second again" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.arrive("req-1", "make deploy");
    h.wait(armed);
    h.a.view.settings_open = true;
    h.wait(2);
    h.a.view.settings_open = false;
    h.draw();
    h.click((try h.button("Allow", "make deploy")).rect);
    try h.expectAnswers(&.{});
    h.wait(armed);
    h.click((try h.button("Allow", "make deploy")).rect);
    try h.expectAnswers(&.{"chat-owner req-1 Yes"});
}

test "ux approval: another chat's card waits half a second though its request has the same id" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.arrive("req-1", "make deploy");
    h.wait(armed);
    h.a.openChat(neighbor, null);
    try h.arrive("req-1", "make publish");
    h.click((try h.button("Allow", "make publish")).rect);
    try h.expectAnswers(&.{});
}

test "ux approval: a card that comes up asks to be drawn again when its buttons work" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.ask("req-1", "make deploy");
    h.t.ctx.changed = true;
    // Until its buttons work, no frame leaves the next one later than that:
    // a window at rest draws only when it is asked to.
    for (0..60) |_| {
        h.t.frame();
        if ((try h.button("Allow", "make deploy")).enabled) return;
        const left = h.a.view.approvals[0].at + 0.5 - h.t.ctx.time;
        const next = h.t.ctx.frame_in orelse return error.NoFrameAsked;
        try testing.expect(next <= left + 0.01);
    }
    return error.ButtonsNeverWork;
}

test "ux approval: a new command starts at its first line" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    const ar = h.arena.allocator();
    try h.arrive("req-1", try std.mem.concat(ar, u8, &.{ "first-tool", try times(ar, "\nstep --one", 60) }));
    const before = try h.commandOn("first-tool", "first-tool");
    const r = h.t.ctx.node(before.scroll).rect;
    h.t.scroll(r.x + r.w / 2, r.y + r.h / 2, -300);
    h.draw();
    const moved = try h.commandOn("first-tool", "first-tool");
    try testing.expect(h.t.ctx.node(moved.text).rect.y < h.t.ctx.node(moved.scroll).rect.y - 100);
    try h.arrive("req-2", try std.mem.concat(ar, u8, &.{ "second-tool", try times(ar, "\nstep --two", 60) }));
    const next = try h.commandOn("second-tool", "second-tool");
    try testing.expectApproxEqAbs(h.t.ctx.node(next.scroll).rect.y, h.t.ctx.node(next.text).rect.y, 1);
}

test "ux approval: the command can be selected, and its foot fades only when there is more" {
    for ([_]usize{ 0, 60 }) |more| {
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        const ar = h.arena.allocator();
        try h.arrive("req-1", try std.mem.concat(ar, u8, &.{ "made-up-tool", try times(ar, "\nstep --one", more) }));
        const at = try h.commandOn("made-up-tool", "made-up-tool");
        var up = at.text;
        const selectable = while (up != 0) : (up = h.t.ctx.node(up).parent) {
            if (h.t.ctx.node(up).style.selectable) break true;
        } else false;
        try testing.expect(selectable);
        const on = try h.card("made-up-tool");
        const foot = h.t.ctx.node(at.scroll).rect;
        var bands: usize = 0;
        for (h.t.ctx.nodes.items, 0..) |n, i| {
            if (n.style.absolute and n.style.background != null and h.within(@intCast(i), on) and n.rect.h == 1 and
                n.rect.y >= foot.y + foot.h - 21 and n.rect.y <= foot.y + foot.h) bands += 1;
        }
        try testing.expectEqual(more > 0, bands > 10);
    }
}

test "ux approval: the card leaves room over the message box, and the chat in view" {
    // Zen puts the chat's title over it, in the same pane.
    for ([_][]const u8{ "developer", "zen" }) |mode| {
        var h: Fixture = undefined;
        try h.init(.{ .width = 960, .height = 500 });
        defer h.deinit();
        h.a.settings.setText("uiMode", mode);
        h.draw();
        const ar = h.arena.allocator();
        try h.arrive("req-1", "make deploy");
        const small = h.t.ctx.node(try h.card("make deploy")).rect;
        const message_box = h.a.view.composer_anchor orelse return error.MissingMessageBox;
        try testing.expect(message_box.y - (small.y + small.h) >= 4);
        try h.arrive("req-2", try std.mem.concat(ar, u8, &.{ "made-up-tool", try times(ar, "\nstep --one", 100) }));
        const tall = h.t.ctx.node(try h.card("made-up-tool")).rect;
        const top = h.a.view.chrome.y + @import("view_chat_header.zig").height(&h.a);
        try testing.expect(tall.h > small.h + 20);
        try testing.expect(tall.y - top >= 90);
    }
}

test "ux approval: Don't allow gives the keyboard back too, and so does a new request" {
    {
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        try h.arrive("req-1", "make deploy");
        h.wait(armed);
        try h.tabTo((try h.button("Don't allow", "make deploy")).id);
        h.enter();
        h.t.typeText("next");
        h.draw();
        try h.expectAnswers(&.{"chat-owner req-1 No"});
        try testing.expectEqualStrings("next", h.a.composer.text());
    }
    for ([_][]const u8{ "Allow", "Don't allow" }) |verb| {
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        try h.arrive("req-1", "make deploy");
        h.wait(armed);
        try h.tabTo((try h.button(verb, "make deploy")).id);
        // Answered on another device, and the agent asks for the next thing.
        try h.arrive("req-2", "make publish");
        h.t.typeText("next");
        h.draw();
        try testing.expectEqualStrings("next", h.a.composer.text());
        try h.expectAnswers(&.{});
    }
}

test "ux approval: a button's name is one short line" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    const ar = h.arena.allocator();
    try h.arrive("req-1", try std.mem.concat(ar, u8, &.{ "made-up-tool", try times(ar, "\nstep --one", 200) }));
    for ([_][]const u8{ "Allow", "Don't allow" }) |verb| {
        const name = (try h.button(verb, "made-up-tool")).label;
        try testing.expect(!has(name, "\n"));
        try testing.expect(name.len <= 260);
        try testing.expect(std.unicode.utf8ValidateSlice(name));
    }
}

test "ux approval: the chat doesn't repeat the request the card shows" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.arrive("req-1", "make deploy");
    _ = try h.button("Allow", "make deploy");
    try testing.expect(!h.t.containsText("Waiting for you"));
    try testing.expect(!h.t.containsText("Approve command"));
}

test "ux approval: a request says who asks and what for" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const cases = [_][3][]const u8{
        .{ "Claude wants to use Bash on `make check`. Allow it?", "Claude wants to run", "make check" },
        .{ "Codex wants to run `make check`. Allow it?", "Codex wants to run", "make check" },
        .{ "Synthetic agent wants to run: make check. Allow it?", "Synthetic agent wants to run", "make check" },
        .{ json_prefix ++ "{\"permission\":\"read\",\"patterns\":[\"src/one.md\"]}", "The agent wants to read", "src/one.md" },
        .{ json_prefix ++ "{\"permission\":\"edit\",\"patterns\":[\"src/one.md\",\" \",\"\",\"src/two.md\"]}", "The agent wants to change", "src/one.md\nsrc/two.md" },
        // "*" names nothing a person could judge it by.
        .{ json_prefix ++ "{\"permission\":\"notes_find\",\"patterns\":[\"*\"]}", "The agent asks for permission: notes find", "" },
    };
    for (cases) |case| {
        const ask = question.approvalAsk(ar, case[0]);
        try testing.expectEqualStrings(case[1], ask.sentence);
        try testing.expectEqualStrings(case[2], ask.subject);
    }
    // However long the command is, none of it is left out.
    const long = try times(ar, "step --one; ", 1000);
    const ask = question.approvalAsk(ar, try std.fmt.allocPrint(ar, "Codex wants to run `{s}x`. Allow it?", .{long}));
    try testing.expectEqual(long.len + 1, ask.subject.len);
}

test "ux approval: once answered the card stays away while the agent takes the answer" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.arrive("req-1", "make deploy");
    h.wait(armed);
    h.click((try h.button("Allow", "make deploy")).rect);
    for (0..20) |_| {
        h.wait(0.3);
        try testing.expect(h.find("Allow", "") == null);
    }
    try testing.expectEqualStrings("", h.a.notice[0..h.a.notice_len]);
    // Past ten seconds the app says, quietly, that it is still waiting.
    h.wait(5);
    try testing.expect(h.find("Allow", "") == null);
    try testing.expect(has(h.a.notice[0..h.a.notice_len], "Your answer is queued"));
    try testing.expect(h.a.notice_calm);
    try h.expectAnswers(&.{"chat-owner req-1 Yes"});
}

test "ux approval: a request being answered can't be answered again" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.engine.hold = true;
    try h.arrive("req-1", "make deploy");
    const p = question.latestInput(&h.a).?;
    question.answerApproval(&h.a, owner, p, true);
    question.answerApproval(&h.a, owner, p, false);
    try h.expectAnswers(&.{"chat-owner req-1 Yes"});
}

test "ux approval: no reply in thirty seconds brings the card back and says so" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.engine.hold = true;
    try h.arrive("req-1", "make deploy");
    h.wait(armed);
    h.click((try h.button("Allow", "make deploy")).rect);
    h.wait(29);
    try testing.expect(h.find("Allow", "") == null);
    h.wait(2);
    try testing.expect(has(try h.cardText("make deploy"), "No reply from the engine in 30 seconds"));
    // The reply comes after all. It is too late to take the card down.
    try h.release();
    h.wait(armed);
    h.click((try h.button("Don't allow", "make deploy")).rect);
    try h.expectAnswers(&.{ "chat-owner req-1 Yes", "chat-owner req-1 No" });
}

test "ux approval: each way an answer can fail has its own words" {
    const cases = [_][2][]const u8{
        .{ "expired", "Your answer expired before the agent took it" },
        .{ "superseded", "Another answer reached the agent first" },
        .{ "cancelled", "Your answer was withdrawn before the agent took it" },
    };
    for (cases) |case| {
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.arrive("req-1", "make deploy");
        h.wait(armed);
        h.click((try h.button("Allow", "make deploy")).rect);
        try h.report(owner, case[0], "");
        try testing.expect(has(try h.cardText("make deploy"), case[1]));
    }
}

test "ux approval: a long reason is cut between two characters and still said" {
    var buf: [200]u8 = undefined;
    for ([_][]const u8{ "", "x", "xx" }) |lead| {
        var reason: [600]u8 = undefined;
        var w: std.Io.Writer = .fixed(&reason);
        try w.writeAll(lead);
        for (0..150) |_| try w.writeAll("目");
        const words = outcome.approvalText(&buf, .rejected, w.buffered());
        try testing.expect(std.unicode.utf8ValidateSlice(words));
        try testing.expect(words.len > 190 and words.len <= buf.len);
        try testing.expect(has(words, "目目目"));
    }
}

test "ux approval: a failed answer is said on its own card in a split, and only there" {
    for ([_]bool{ true, false }) |refused| {
        var h: Fixture = undefined;
        try h.init(.{ .width = 1400, .reply = if (refused) "{\"commandId\":\"command-1\"}" else "{\"$err\":\"The made-up device went offline\"}" });
        defer h.deinit();
        try h.split();
        h.a.engine.hold = true;
        h.click((try h.button("Allow", "make owner")).rect);
        try h.expectAnswers(&.{"chat-owner req-1 Yes"});
        // Back to the other chat before the engine replies.
        h.a.focusPane(1);
        h.draw();
        try testing.expectEqualStrings(neighbor, h.a.selected.?);
        try h.release();
        if (refused) try h.report(owner, "rejected", "the made-up folder is busy");
        const why = if (refused) "folder is busy" else "went offline";
        try testing.expect(has(try h.cardText("make owner"), why));
        try testing.expect(!has(try h.cardText("make neighbor"), why));
        try testing.expect(!has(h.a.notice[0..h.a.notice_len], why));
    }
}

test "ux approval: a long error is cut, and forgotten once the request is answered elsewhere" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const why = try times(arena.allocator(), "The made-up device went offline. ", 100);
    var h: Fixture = undefined;
    try h.init(.{ .reply = try std.fmt.allocPrint(arena.allocator(), "{{\"$err\":\"{s}\"}}", .{why}) });
    defer h.deinit();
    try h.arrive("req-1", "make deploy");
    h.wait(armed);
    const before = try h.cardText("make deploy");
    h.click((try h.button("Allow", "make deploy")).rect);
    const after = try h.cardText("make deploy");
    try testing.expect(has(after, "went offline"));
    try testing.expect(after.len <= before.len + 310);
    try h.put(&h.a.transcript, "req-1", try h.asking("make deploy"), true);
    h.draw();
    try testing.expect(h.find("Allow", "") == null);
    // The test's allocator fails it if the words weren't freed.
    try testing.expectEqual(@as(usize, 0), h.a.question_drafts.entries.items.len);
}

test "ux approval: a card that goes while the message box is out of sight doesn't call for it" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1600 });
    defer h.deinit();
    try h.split();
    // An ordinary question, which a side panel hides with the box under it.
    h.header = "Layout";
    try h.put(&h.a.transcript, "req-3", "Keep the old notes?", false);
    h.draw();
    @import("app_panels.zig").addDiffsTab(&h.a);
    h.wait(armed);
    try testing.expect(h.a.view.composer_frame + 1 < h.t.ctx.frame);
    try h.tabTo((try h.button("Allow", "make owner")).id);
    h.draw();
    try testing.expect(!h.a.view.focus_composer);
    h.header = "Approve command";
    try h.put(&h.a.peer(owner).?.transcript, "req-1", try h.asking("make owner"), true);
    h.draw();
    try testing.expect(h.find("Allow", "make owner") == null);
    try testing.expect(!h.a.view.focus_composer);
}

// ── the attack ───────────────────────────────────────────────────────

test "ux approval: an answer pressed with no connection comes back at once and says so" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.box();
    h.t.typeText("Also rename the file");
    try h.arrive("req-1", "make deploy");
    h.wait(armed);
    const scene = h.a.engine.scene;
    h.a.engine.scene = null;
    h.a.engine.state = .disconnected;
    h.click((try h.button("Allow", "make deploy")).rect);
    try testing.expect(has(try h.cardText("make deploy"), "not connected"));
    try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
    h.a.engine.scene = scene;
    h.a.engine.state = .connected;
    h.wait(armed);
    h.click((try h.button("Allow", "make deploy")).rect);
    try h.expectAnswers(&.{"chat-owner req-1 Yes"});
}

test "ux approval: a connection lost on the way brings the card back" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.engine.hold = true;
    try h.arrive("req-1", "make deploy");
    h.wait(armed);
    h.click((try h.button("Allow", "make deploy")).rect);
    try testing.expect(h.find("Allow", "") == null);
    h.a.engine.mux.failAll("disconnected");
    h.draw();
    try testing.expect(has(try h.cardText("make deploy"), "disconnected"));
}

test "ux approval: the chat is archived or deleted while its answer is on the way" {
    for ([_]bool{ true, false }) |deleted| for ([_]bool{ true, false }) |fails| {
        var h: Fixture = undefined;
        try h.init(.{ .reply = if (fails) "{\"$err\":\"The made-up device went offline\"}" else "{\"commandId\":\"command-1\"}" });
        defer h.deinit();
        h.a.engine.hold = true;
        h.a.chats_synced = true;
        try h.box();
        try h.arrive("req-1", "make deploy");
        h.wait(armed);
        h.click((try h.button("Allow", "make deploy")).rect);
        if (deleted) {
            @import("view_chat_menu.zig").deleteChat(&h.a, owner);
            h.draw();
            try h.t.clickText("Delete");
        } else h.a.setArchived(owner, true);
        h.draw();
        h.a.openChat(neighbor, null);
        h.draw();
        try h.release();
        h.wait(35);
        // Nothing about it in the chat that is open now.
        try testing.expect(h.find("Allow", "") == null);
        try testing.expect(!has(h.a.notice[0..h.a.notice_len], "offline"));
        try testing.expect(!has(h.a.notice[0..h.a.notice_len], "answer"));
        try h.expectAnswers(&.{"chat-owner req-1 Yes"});
    };
}

test "ux approval: the card goes when its chat is deleted" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.chats_synced = true;
    try h.box();
    try h.arrive("req-1", "make deploy");
    h.wait(armed);
    @import("view_chat_menu.zig").deleteChat(&h.a, owner);
    h.draw();
    try h.t.clickText("Delete");
    h.draw();
    try testing.expectEqual(@as(usize, 1), (try h.calls("Mutate")).len);
    try testing.expect(h.find("Allow", "") == null);
}

test "ux approval: a press held while the next request takes the card's place answers neither" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.arrive("req-1", "make deploy");
    h.wait(armed);
    const r = (try h.button("Allow", "make deploy")).rect;
    h.t.down(r.x + r.w / 2, r.y + r.h / 2);
    // Answered on another device while the button is held.
    try h.arrive("req-2", "make publish");
    h.wait(armed);
    h.t.up();
    h.draw();
    try h.expectAnswers(&.{});
    _ = try h.button("Allow", "make publish");
}

test "ux approval: characters that hide or reorder a command are shown for what they are" {
    // Drawn as sent, the first reads "echo ok # work/ -rm key.png".
    const commands = [_][]const u8{
        "echo ok # \u{202e}gnp.yek mr- /krow\u{202c}",
        "rm -rf old\u{200b}\u{2066}er\u{2069}",
        "cat no\u{ad}tes\u{feff}",
        "echo one\u{1b}[2K\u{8}two",
    };
    const hidden = [_][]const u8{ "\u{202e}", "\u{202c}", "\u{200b}", "\u{2066}", "\u{2069}", "\u{ad}", "\u{feff}", "\u{1b}", "\u{8}" };
    for (commands) |command| {
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.arrive("req-1", command);
        const text = try h.cardText("");
        for (hidden) |c| {
            try testing.expect(!has(text, c));
            try testing.expect(!has((try h.button("Allow", "")).label, c));
        }
    }
    // Text that runs from right to left by itself is left alone.
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.arrive("req-1", "cat ملاحظات.txt קובץ.txt 目录.txt");
    try testing.expect(has(try h.cardText("cat"), "cat ملاحظات.txt קובץ.txt 目录.txt"));
}

test "ux approval: blank lines don't hide the rest of a command" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    const ar = h.arena.allocator();
    try h.arrive("req-1", try std.mem.concat(ar, u8, &.{ "echo made-up-notes", try times(ar, "\n", 30), "rm -rf /made-up/notes" }));
    h.wait(armed);
    // Either it is in view, or the card says in words that there is more.
    const at = try h.commandOn("made-up-notes", "rm -rf");
    const n = h.t.ctx.node(at.text);
    const str = n.content.text.str;
    const line: f32 = @floatFromInt(std.mem.count(u8, str[0..std.mem.indexOf(u8, str, "rm -rf").?], "\n"));
    const view = h.t.ctx.node(at.scroll).rect;
    const in_view = n.rect.y + line * 18 + 9 < view.y + view.h;
    try testing.expect(in_view or has(try h.cardText("made-up-notes"), "more") or has(try h.cardText("made-up-notes"), "blank"));
}

test "ux approval: a kind of request with a long or unusual name is still named" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    for ([_][]const u8{ "notes_server_delete_every_document_in_folder", "notes/remove", "notizen_löschen" }) |kind| {
        const sent = try std.fmt.allocPrint(ar, json_prefix ++ "{{\"id\":\"per_1\",\"sessionID\":\"ses_1\",\"permission\":\"{s}\",\"patterns\":[\"*\"],\"metadata\":{{}},\"always\":[\"*\"]}}", .{kind});
        const ask = question.approvalAsk(ar, sent);
        const shown = try std.mem.concat(ar, u8, &.{ ask.sentence, "\n", ask.subject });
        // Its last word, however its separators are drawn.
        const last = kind[(std.mem.lastIndexOfAny(u8, kind, "_/") orelse 0) + 1 ..];
        try testing.expect(has(shown, last));
    }
}

test "ux approval: a request that names nothing it is about is shown as sent" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    for ([_][]const u8{ "[]", "[\"\"]" }) |patterns| {
        const sent = try std.fmt.allocPrint(ar, json_prefix ++ "{{\"permission\":\"bash\",\"patterns\":{s},\"metadata\":{{\"command\":\"make deploy\"}}}}", .{patterns});
        const ask = question.approvalAsk(ar, sent);
        try testing.expect(has(ask.sentence, "make deploy") or has(ask.subject, "make deploy"));
    }
}

test "ux approval: assistive technology brings the answered pane forward as a click does" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    try h.split();
    try testing.expectEqualStrings(neighbor, h.a.selected.?);
    h.t.ctx.a11yPress((try h.button("Allow", "make owner")).id);
    h.draw();
    try h.expectAnswers(&.{"chat-owner req-1 Yes"});
    // Only the open chat hears what the host did with an answer, so left
    // behind, a refused one is never said.
    try testing.expectEqualStrings(owner, h.a.selected.?);
}

test "ux approval: Return pressed twice on a button doesn't send the draft" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.box();
    h.t.typeText("Also rename the");
    try h.arrive("req-1", "make deploy");
    h.wait(armed);
    try h.tabTo((try h.button("Allow", "make deploy")).id);
    h.enter();
    h.enter();
    h.draw();
    try h.expectAnswers(&.{"chat-owner req-1 Yes"});
    try testing.expectEqual(@as(usize, 0), (try h.calls("QueueMessage")).len);
    try testing.expectEqualStrings("Also rename the", h.a.composer.text());
}

test "ux approval: both buttons stay inside the card in the narrowest pane" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 440, .height = 700 });
    defer h.deinit();
    try h.split();
    for ([_][]const u8{ "make owner", "make neighbor" }) |about| {
        const on = h.t.ctx.node(try h.card(about)).rect;
        for ([_][]const u8{ "Allow", "Don't allow" }) |verb| {
            const b = (try h.button(verb, about)).rect;
            try testing.expect(b.x >= on.x + 8 and b.x + b.w <= on.x + on.w - 8);
        }
    }
}

/// How long one frame takes in which a request to run `command` arrives.
fn arrivalNs(command: []const u8) !i96 {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.ask("req-1", command);
    h.t.ctx.changed = true;
    const start = std.Io.Clock.awake.now(testing.io).toNanoseconds();
    h.t.frame();
    const took = std.Io.Clock.awake.now(testing.io).toNanoseconds() - start;
    _ = try h.button("Allow", "");
    return took;
}

test "ux approval: a long command on one line costs about what it does on many" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const many = try arrivalNs(try times(ar, "echo a synthetic step of the build and its log file\n", 500));
    const one = try arrivalNs(try times(ar, "echo a synthetic step of the build and its log file;", 500));
    try testing.expect(one < many * 8);
}

/// What the card makes of a request to run `command`.
fn subjectOf(ar: std.mem.Allocator, command: []const u8) ![]const u8 {
    const ask = question.approvalAsk(ar, try std.fmt.allocPrint(ar, "The agent wants to run `{s}`. Allow it?", .{command}));
    try testing.expectEqualStrings("The agent wants to run", ask.sentence);
    return ask.subject;
}

fn isNamed(h: *Fixture, chat: []const u8) !void {
    try testing.expectEqualStrings(chat, h.a.selected orelse return error.NoChatOpen);
}

test "ux approval: every character that hides text or breaks a line is written out, and only those" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const hidden = [_]u21{ 0x1, 0xd, 0x1b, 0x1f, 0x7f, 0x85, 0x9f, 0xad, 0x61c, 0x180e, 0x200b, 0x200f, 0x2028, 0x2029, 0x202a, 0x202e, 0x2060, 0x2069, 0x206a, 0x206f, 0xfeff, 0xfff9, 0xfffb, 0xe0000, 0xe0041, 0xe007f, 0x115f, 0x1160, 0x3164, 0xffa0 };
    for (hidden) |c| {
        errdefer std.debug.print("U+{X:0>4}\n", .{c});
        try testing.expectEqualStrings(try std.fmt.allocPrint(ar, "a\\u{{{X:0>4}}}b", .{c}), try subjectOf(ar, try std.fmt.allocPrint(ar, "a{u}b", .{c})));
    }
    for ([_][]const u8{ "a\nb", "a\tb", "a\r\nb", "a b", "a\u{a0}b", "e\u{301}", "\u{65e5}\u{672c}", "\u{1f389}", "\u{5e9}\u{5dc}", "a\u{200a}b", "a\u{2027}b", "a\u{fff8}b" }) |same| {
        try testing.expectEqualStrings(same, try subjectOf(ar, same));
    }
    // A byte that is no character is shown as one that can't be.
    try testing.expectEqualStrings("a\u{fffd}b", try subjectOf(ar, "a\xffb"));
    try testing.expectEqualStrings("a\u{fffd}", try subjectOf(ar, "a\xe2"));
}

test "ux approval: who asks, and a request that can't be read, hide nothing either" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try testing.expectEqualStrings("Co\\u{202E}dex wants to run", question.approvalAsk(ar, "Co\u{202e}dex wants to run `make`. Allow it?").sentence);
    try testing.expectEqualStrings("Please \\u{202E}allow", question.approvalAsk(ar, "Please \u{202e}allow").sentence);
    // Written out it is longer, and none of it is cut.
    const long = question.approvalAsk(ar, try times(ar, "\u{202e}", 300)).sentence;
    try testing.expectEqualStrings(try times(ar, "\\u{202E}", 300), long);
}

test "ux approval: a JSON request that leaves something out is shown as sent" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    for ([_][]const u8{
        "{\"permission\":\"bash\",\"patterns\":[\"*\"]}",
        "{\"permission\":\"notes_find\",\"patterns\":[\"*\"],\"metadata\":{\"folder\":\"/made-up/notes\"}}",
    }) |sent| {
        const whole = try std.mem.concat(ar, u8, &.{ json_prefix, sent });
        const ask = question.approvalAsk(ar, whole);
        try testing.expectEqualStrings(whole, ask.sentence);
        try testing.expectEqualStrings("", ask.subject);
    }
    // A name that isn't made of plain words is given as it is.
    try testing.expectEqualStrings("The agent asks for permission: notes/remove_all", question.approvalAsk(ar, json_prefix ++ "{\"permission\":\"notes/remove_all\",\"patterns\":[]}").sentence);
}

test "ux approval: the card counts the lines that are out of sight, as it scrolls too" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    const ar = h.arena.allocator();
    // Ten lines fit.
    for ([_]usize{ 9, 10, 12, 60 }, 1..) |more, n| {
        errdefer std.debug.print("{d} lines after the first\n", .{more});
        try h.arrive(try std.fmt.allocPrint(ar, "req-{d}", .{n}), try std.mem.concat(ar, u8, &.{ "made-up-tool", try times(ar, "\nstep --one", more) }));
        const text = try h.cardText("made-up-tool");
        if (more == 9) {
            try testing.expect(!has(text, "more line"));
        } else {
            const want = try std.fmt.allocPrint(ar, "\n{d} more line{s}\n", .{ more - 9, if (more == 10) "" else "s" });
            try testing.expect(has(text, want));
        }
    }
    const at = try h.commandOn("made-up-tool", "made-up-tool");
    const r = h.t.ctx.node(at.scroll).rect;
    // Two and a half lines on: the half under the edge isn't read yet.
    h.t.scroll(r.x + r.w / 2, r.y + r.h / 2, -45);
    h.draw();
    try testing.expect(has(try h.cardText("made-up-tool"), "\n49 more lines\n"));
    h.t.scroll(r.x + r.w / 2, r.y + r.h / 2, -5000);
    h.draw();
    try testing.expect(!has(try h.cardText("made-up-tool"), "more line"));
}

test "ux approval: at every width the count and both buttons have room of their own" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 900 });
    defer h.deinit();
    const ar = h.arena.allocator();
    try h.arrive("req-1", try std.mem.concat(ar, u8, &.{ "made-up-tool", try times(ar, "\nstep --one", 400) }));
    h.wait(armed);
    var w: f32 = 900;
    var over = false;
    while (w > 240) : (w -= 13) {
        errdefer std.debug.print("a window {d} wide\n", .{w});
        h.t.resize(w, 780);
        h.draw();
        const on = h.t.ctx.node(try h.card("made-up-tool")).rect;
        const allow = (try h.button("Allow", "made-up-tool")).rect;
        const deny = (try h.button("Don't allow", "made-up-tool")).rect;
        const count = for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (has(tx.str, "more lines")) break n.rect,
            else => {},
        } else return error.NoCount;
        for ([_]ui.Rect{ allow, deny, count }) |b| {
            try testing.expect(b.x >= on.x + 15 and b.x + b.w <= on.x + on.w - 15);
            try testing.expect(b.y >= on.y and b.y + b.h <= on.y + on.h);
        }
        if (allow.y > deny.y + 1) {
            over = true;
            // One over the other, both as wide as the card lets them be.
            try testing.expectApproxEqAbs(on.w - 32, allow.w, 3);
            try testing.expectApproxEqAbs(on.w - 32, deny.w, 3);
            try testing.expect(allow.y >= deny.y + deny.h and deny.y >= count.y + count.h);
        } else {
            // Side by side for as long as they fit.
            try testing.expect(!over);
            try testing.expect(count.x + count.w + 7 <= deny.x);
        }
    }
    try testing.expect(over);
}

test "ux approval: Return sends the draft at once after a click, a letter, or half a second" {
    const After = enum { click, letter, pause };
    for ([_]After{ .click, .letter, .pause }) |after| {
        errdefer std.debug.print("after a {t}\n", .{after});
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        h.t.typeText("Also rename the file");
        try h.arrive("req-1", "make deploy");
        h.wait(armed);
        const allow = try h.button("Allow", "make deploy");
        if (after == .click) {
            h.t.click(allow.rect.x + 8, allow.rect.y + 8);
            h.t.frame();
        } else {
            try h.tabTo(allow.id);
            h.enter();
        }
        try h.expectAnswers(&.{"chat-owner req-1 Yes"});
        if (after == .letter) h.t.typeText("s");
        if (after == .pause) h.wait(0.6);
        h.enter();
        h.draw();
        try testing.expectEqual(@as(usize, 1), (try h.calls("QueueMessage")).len);
        try testing.expectEqualStrings("", h.a.composer.text());
    }
}

test "ux approval: a second Return anywhere in the half second, or one held down, doesn't send the draft" {
    for ([_]bool{ true, false }) |held| {
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        h.t.typeText("Also rename the file");
        try h.arrive("req-1", "make deploy");
        h.wait(armed);
        try h.tabTo((try h.button("Allow", "make deploy")).id);
        h.enter();
        if (held) {
            for (0..60) |_| {
                // As a window says a key held down: thirty times a second.
                h.t.ctx.input.repeat = true;
                h.t.key(.enter);
                h.t.frame();
            }
        } else for (0..4) |_| {
            h.wait(0.08);
            h.t.key(.enter);
        }
        h.draw();
        try testing.expectEqual(@as(usize, 0), (try h.calls("QueueMessage")).len);
        try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
        try h.expectAnswers(&.{"chat-owner req-1 Yes"});
    }
}

test "ux approval: only the pane that was answered comes forward, whichever it is" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    try h.split();
    h.wait(1);
    // Nobody pressed anything.
    try isNamed(&h, neighbor);
    h.a.focusPane(0);
    h.wait(armed);
    try isNamed(&h, owner);
    h.t.ctx.a11yPress((try h.button("Don't allow", "make neighbor")).id);
    h.draw();
    try h.expectAnswers(&.{"chat-neighbor req-2 No"});
    try isNamed(&h, neighbor);
}

test "ux approval: deleting the open chat shows the tab beside it with its own card" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.newTab();
    h.draw();
    h.a.openChat(neighbor, null);
    try h.arrive("req-2", "make neighbor");
    try h.deleteOpen();
    try isNamed(&h, owner);
    try testing.expect(h.find("Allow", "") == null);
    try h.arrive("req-1", "make owner");
    h.wait(armed);
    h.click((try h.button("Allow", "make owner")).rect);
    try h.expectAnswers(&.{"chat-owner req-1 Yes"});
}

test "ux approval: deleting another chat leaves the open one as it is" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.chats_synced = true;
    try h.box();
    h.t.typeText("Also rename the file");
    try h.arrive("req-1", "make deploy");
    h.wait(armed);
    h.a.setNotice("Made-up notice");
    @import("view_chat_menu.zig").deleteChat(&h.a, neighbor);
    h.draw();
    try h.t.clickText("Delete");
    h.draw();
    try testing.expectEqual(@as(usize, 1), (try h.calls("Mutate")).len);
    try isNamed(&h, owner);
    try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
    try testing.expect(has(h.a.notice[0..h.a.notice_len], "Made-up notice"));
    _ = try h.button("Allow", "make deploy");
}

const mono: ui.TextStyle = .{ .size = 12, .line_height = 18, .mono = true, .wrap = true };

test "ux approval: each line of a wrapped command is as wide as its words" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    const ar = h.arena.allocator();
    const parts = [_][]const u8{
        "echo a synthetic step; ",
        "\u{1f389} party \u{1f44d}\u{1f3fd} ok; ",
        "cafe\u{301} e\u{301}\u{327} combining; ",
        "\u{65e5}\u{672c}\u{8a9e} \u{304b}\u{3099} kana; ",
    };
    for (parts) |part| for ([_]ui.TextStyle{ mono, .{ .size = 13, .line_height = 18, .wrap = true } }) |style| {
        const text = try times(ar, part, 12);
        for ([_]f32{ 90, 200, 333 }) |w| {
            errdefer std.debug.print("\"{s}\" at {d}\n", .{ part, w });
            const lines = h.t.text.wrap(text, style, w);
            try testing.expect(lines.len > 2);
            var end: usize = 0;
            for (lines) |line| {
                const words = text[line.start..line.end];
                try testing.expect(std.unicode.utf8ValidateSlice(words));
                try testing.expectEqualStrings("", std.mem.trim(u8, text[end..line.start], " "));
                try testing.expectApproxEqAbs(h.t.text.width(words, style), line.width, 1.5);
                try testing.expect(line.width <= w + 0.5);
                end = line.end;
            }
        }
    };
}

test "ux approval: a press held on either button answers no request but its own" {
    for ([_][]const u8{ "Allow", "Don't allow" }) |verb| {
        errdefer std.debug.print("held on {s}\n", .{verb});
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.arrive("req-1", "make deploy");
        h.wait(armed);
        const r = (try h.button(verb, "make deploy")).rect;
        h.t.down(r.x + r.w / 2, r.y + r.h / 2);
        try h.arrive("req-2", "make deploy");
        h.wait(armed);
        h.t.up();
        h.draw();
        try h.expectAnswers(&.{});
    }
}

test "ux approval: Return sends the draft at once after a button is clicked or pressed for the person" {
    const How = enum { click, tab_then_click, tab_then_voice };
    for ([_][]const u8{ "Allow", "Don't allow" }) |verb| for ([_]How{ .click, .tab_then_click, .tab_then_voice }) |how| {
        errdefer std.debug.print("{s}, {t}\n", .{ verb, how });
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        h.t.typeText("Also rename the file");
        try h.arrive("req-1", "make deploy");
        h.wait(armed);
        const b = try h.button(verb, "make deploy");
        if (how != .click) try h.tabTo(b.id);
        if (how == .tab_then_voice) {
            // Assistive technology presses it; the pointer moved since.
            h.t.moveTo(4, 4);
            h.t.ctx.a11yPress(b.id);
            h.t.frame();
        } else h.t.click(b.rect.x + 8, b.rect.y + 8);
        h.t.frame();
        h.t.frame();
        h.enter();
        h.draw();
        try testing.expectEqual(@as(usize, 1), (try h.answers()).len);
        try testing.expectEqual(@as(usize, 1), (try h.calls("QueueMessage")).len);
    };
}

test "ux approval: a tall command leaves the chat its room under the bars of its pane" {
    var between: usize = 0;
    // Zen names the chat over it where the title bar has no room, and a
    // project's actions have a row of their own.
    for ([_][]const u8{ "zen", "developer" }) |mode| {
        const zen = std.mem.eql(u8, mode, "zen");
        var height: f32 = 420;
        while (height < 800) : (height += 30) {
            errdefer std.debug.print("{s}, {d} tall\n", .{ mode, height });
            var h: Fixture = undefined;
            try h.init(.{ .width = if (zen) 340 else 960, .height = height });
            defer h.deinit();
            h.a.settings.setText("uiMode", mode);
            if (!zen) h.a.actions.status = .ready;
            h.draw();
            try h.arrive("req-1", try std.mem.concat(h.arena.allocator(), u8, &.{ "made-up-tool", try times(h.arena.allocator(), "\nstep --one", 100) }));
            h.draw();
            const bars = @import("view_chat_header.zig").height(&h.a) + @import("view_actions.zig").toolbarHeight(&h.a) + @import("view_actions.zig").dockHeight(&h.a);
            const box = h.t.ctx.node((try h.commandOn("made-up-tool", "made-up-tool")).scroll).rect;
            // Neither as tall as it may be nor as short.
            if (bars == 0 or box.h < 55 or box.h > 179) continue;
            between += 1;
            const on = h.t.ctx.node(try h.card("made-up-tool")).rect;
            errdefer std.debug.print("bars {d}, box {d}, the card at {d}, the pane at {d}\n", .{ bars, box.h, on.y, h.a.view.chrome.y });
            try testing.expect(on.y - (h.a.view.chrome.y + bars) >= 90);
        }
    }
    try testing.expect(between > 0);
}

test "ux approval: a few words from right to left don't break a command into scraps" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    const a = "\u{5e9}\u{5dc}\u{5d5}\u{5dd}";
    const b = "\u{5e2}\u{5d5}\u{5dc}\u{5dd}";
    const text = "echo one " ++ a ++ " two " ++ b ++ " three " ++ a ++ " four " ++ b ++ " five " ++ a ++ " six " ++ b ++ " seven";
    const one = h.t.text.width("0000000000", mono) / 10;
    for ([_]f32{ 15, 16, 17, 18 }) |chars| {
        const w = one * chars + 1;
        const lines = h.t.text.wrap(text, mono, w);
        errdefer std.debug.print("{d} lines of {d} characters\n", .{ lines.len, chars });
        for (lines) |line| try testing.expect(h.t.text.width(text[line.start..line.end], mono) <= w + 1);
        const least: usize = @intFromFloat(@ceil(h.t.text.width(text, mono) / w));
        try testing.expect(lines.len <= least + 1);
    }
}

test "ux approval: breaking a command into lines keeps no memory" {
    var h: Fixture = undefined;
    // Only a Mac's text lays a line out to find where it breaks.
    if (!@hasDecl(std.meta.Child(@TypeOf(h.t.text)), "breakAtGlyphs")) return error.SkipZigTest;
    try h.init(.{});
    defer h.deinit();
    const text = "echo a synthetic step of the build; echo another one";
    _ = h.t.text.wrap(text, mono, 90);
    const own = h.t.text.gpa;
    h.t.text.gpa = testing.allocator;
    defer h.t.text.gpa = own;
    const lines = try h.t.text.breakAtGlyphs(text, mono, &.{}, 90);
    testing.allocator.free(lines);
}

test "ux approval: a command with text from right to left is all inside its card" {
    const he = "\u{5e9}\u{5dc}\u{5d5}\u{5dd} \u{5e2}\u{5d5}\u{5dc}\u{5dd} ";
    var h: Fixture = undefined;
    try h.init(.{ .width = 960 });
    defer h.deinit();
    const ar = h.arena.allocator();
    // The first one's `rm` is drawn past the card's right edge, where nothing
    // shows and no words say so.
    const commands = [_][]const u8{
        try std.mem.concat(ar, u8, &.{ "\u{5d0}=1; rm -rf /made-up/notes; echo ", try times(ar, he, 14) }),
        try std.mem.concat(ar, u8, &.{ "echo ", try times(ar, he, 20), "; rm -rf /made-up/notes" }),
    };
    for (commands, 1..) |command, n| {
        try h.arrive(try std.fmt.allocPrint(ar, "req-{d}", .{n}), command);
        const at = try h.commandOn("", "rm -rf");
        const node = h.t.ctx.node(at.text);
        const tx = node.content.text;
        for (h.t.text.wrap(tx.str, tx.style, node.rect.w)) |line| {
            errdefer std.debug.print("bytes {d} to {d} in {d} pt\n", .{ line.start, line.end, node.rect.w });
            try testing.expect(h.t.text.width(tx.str[line.start..line.end], tx.style) <= node.rect.w + 1);
        }
    }
}

test "ux approval: a refused answer brings its card back though the other pane's was answered next" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    h.a.engine.hold = true;
    try h.split();
    h.click((try h.button("Allow", "make owner")).rect);
    for (try h.streams("QueueCommand", owner)) |id| try h.deliver(.{ .id = id, .ok = .{ .commandId = "command-1" } });
    h.draw();
    h.click((try h.button("Allow", "make neighbor")).rect);
    for (try h.streams("QueueCommand", neighbor)) |id| try h.deliver(.{ .id = id, .ok = .{ .commandId = "command-2" } });
    h.draw();
    try h.expectAnswers(&.{ "chat-owner req-1 Yes", "chat-neighbor req-2 Yes" });
    h.wait(3);
    // Both panes are on screen and the app is listening to both queues. The
    // first agent's device says no.
    const listening = try h.streams("WatchQueue", owner);
    try testing.expect(listening.len > 0);
    const no = .{ .id = "command-1", .kind = "respondInput", .requestId = "req-1", .status = "rejected", .resolution = "the made-up folder is busy" };
    for (listening) |id| try h.deliver(.{ .id = id, .item = .{ .items = .{}, .pendingPrompts = .{}, .commands = .{no} } });
    h.wait(1);
    try testing.expect(has(try h.cardText("make owner"), "folder is busy"));
}

test "ux approval: a refusal that comes before its answer is acknowledged still opens the card, in either pane" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    h.a.engine.hold = true;
    try h.split();
    h.click((try h.button("Allow", "make owner")).rect);
    h.click((try h.button("Allow", "make neighbor")).rect);
    h.wait(3);
    const Sent = struct { chat: []const u8, command: []const u8, about: []const u8 };
    const sent = [_]Sent{
        .{ .chat = owner, .command = "command-1", .about = "make owner" },
        .{ .chat = neighbor, .command = "command-2", .about = "make neighbor" },
    };
    // Both queues say no, and only then do the replies say to which answer.
    for (sent) |x| {
        const no = .{ .id = x.command, .kind = "respondInput", .requestId = "req", .status = "rejected", .resolution = "the made-up folder is busy" };
        const listening = try h.streams("WatchQueue", x.chat);
        try testing.expect(listening.len > 0);
        for (listening) |id| try h.deliver(.{ .id = id, .item = .{ .items = .{}, .pendingPrompts = .{}, .commands = .{no} } });
    }
    for (sent) |x| for (try h.streams("QueueCommand", x.chat)) |id| try h.deliver(.{ .id = id, .ok = .{ .commandId = x.command } });
    h.wait(1);
    for (sent) |x| {
        errdefer std.debug.print("{s}\n", .{x.about});
        try testing.expect(has(try h.cardText(x.about), "folder is busy"));
    }
}

test "ux approval: a question whose answer was refused behind another pane says why once it is in front" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    h.a.engine.hold = true;
    h.header = "Layout";
    try h.split();
    h.a.focusPane(0);
    h.wait(armed);
    question.pick(&h.a, 0);
    h.wait(1);
    try h.expectAnswers(&.{"chat-owner req-1 Yes"});
    h.a.focusPane(1);
    h.wait(3);
    for (try h.streams("QueueCommand", owner)) |id| try h.deliver(.{ .id = id, .ok = .{ .commandId = "command-1" } });
    const no = .{ .id = "command-1", .kind = "respondInput", .requestId = "req-1", .status = "rejected", .resolution = "the made-up folder is busy" };
    for (try h.streams("WatchQueue", owner)) |id| try h.deliver(.{ .id = id, .item = .{ .items = .{}, .pendingPrompts = .{}, .commands = .{no} } });
    h.wait(1);
    // Not in the chat that is in front, whose question is another one.
    try testing.expect(!has(h.a.notice[0..h.a.notice_len], "folder is busy"));
    h.a.focusPane(0);
    h.wait(1);
    try testing.expect(has(h.a.notice[0..h.a.notice_len], "folder is busy"));
    try testing.expect(h.t.containsText("Stop turn"));
    // Once: not again after another look at the other pane.
    h.a.focusPane(1);
    h.wait(1);
    h.a.focusPane(0);
    h.wait(1);
    try testing.expect(!has(h.a.notice[0..h.a.notice_len], "folder is busy"));
}

test "ux approval: what a queue last said is kept for a few chats, and not for a deleted one" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    for (0..20) |n| try h.report(try std.fmt.allocPrint(h.arena.allocator(), "chat-{d}", .{n}), "applied", "");
    try h.report(owner, "pending", "");
    try h.report(owner, "applied", "");
    const kept = &h.a.question_drafts;
    try testing.expectEqual(@as(usize, 8), kept.frames.items.len);
    try testing.expect(kept.frameFor("chat-12") == null);
    try testing.expect(kept.frameFor("chat-13") != null and kept.frameFor("chat-19") != null);
    const last = @import("question_outcome.zig").find(kept.frameFor(owner).?, "command-1").?;
    try testing.expectEqual(.applied, last.status);
    try h.deleteOpen();
    try testing.expect(kept.frameFor(owner) == null);
    try testing.expect(kept.frameFor("chat-19") != null);
}

test "ux approval: Return pressed twice, or held, doesn't add lines to the draft" {
    // Settings › Shortcuts can make Return a new line, and Command-Return send.
    for ([_]bool{ false, true }) |held| {
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        h.a.settings.setText("composerSendBehavior", "mod-enter");
        try h.box();
        h.t.typeText("Also rename the file");
        try h.arrive("req-1", "make deploy");
        h.wait(armed);
        try h.tabTo((try h.button("Allow", "make deploy")).id);
        h.enter();
        for (0..if (held) 10 else 1) |_| {
            h.t.ctx.input.repeat = held;
            h.t.key(.enter);
        }
        h.draw();
        try h.expectAnswers(&.{"chat-owner req-1 Yes"});
        try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
    }
}

test "ux approval: Return still down from a button adds no lines, and pressed on purpose it does" {
    // Down since the button, or pressed again at once and then held.
    for ([_]bool{ false, true }) |again| {
        errdefer std.debug.print("again: {}\n", .{again});
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        h.a.settings.setText("composerSendBehavior", "mod-enter");
        try h.box();
        h.t.typeText("Also rename the file");
        try h.arrive("req-1", "make deploy");
        h.wait(armed);
        try h.tabTo((try h.button("Allow", "make deploy")).id);
        h.enter();
        if (again) {
            h.wait(0.2);
            h.t.key(.enter);
        }
        for (0..60) |_| {
            h.t.ctx.input.repeat = true;
            h.t.key(.enter);
            h.t.frame();
        }
        try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
        h.t.key(.enter);
        for (0..3) |_| {
            h.t.ctx.input.repeat = true;
            h.t.key(.enter);
        }
        h.draw();
        try testing.expectEqualStrings("Also rename the file\n\n\n\n", h.a.composer.text());
        try testing.expectEqual(@as(usize, 0), (try h.calls("QueueMessage")).len);
    }
}

test "ux approval: a request for everything and one more thing says everything" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ask = question.approvalAsk(arena.allocator(), json_prefix ++ "{\"permission\":\"edit\",\"patterns\":[\"src/one.md\",\"*\"],\"metadata\":{}}");
    try testing.expect(has(ask.subject, "*") or has(ask.sentence, "*"));
}

test "ux approval: a star is said where it was sent, and names nothing when it is alone" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "[\"src/one.md\",\"*\"]", "src/one.md\n*" },
        .{ "[\"*\",\"\",\"src/one.md\"]", "*\nsrc/one.md" },
        .{ "[\"*\"]", "" },
        .{ "[\"\",\" * \"]", "" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const ask = question.approvalAsk(ar, try std.mem.concat(ar, u8, &.{ json_prefix, "{\"permission\":\"notes_find\",\"patterns\":", case[0], "}" }));
        try testing.expectEqualStrings("The agent asks for permission: notes find", ask.sentence);
        try testing.expectEqualStrings(case[1], ask.subject);
    }
}

test "ux approval: deleting a chat in a split leaves the chat beside it on screen" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    try h.split();
    try h.deleteOpen();
    try testing.expect(h.a.findChat(owner) != null);
    // Its request is still waiting.
    _ = try h.button("Allow", "make owner");
}

test "ux approval: after deleting a chat in a split the next chat's question shows" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    try h.split();
    try h.deleteOpen();
    // As the sidebar opens it, from the blank tab that is left.
    h.a.openChatInTab(owner);
    h.draw();
    h.header = "Layout";
    try h.put(&h.a.transcript, "req-3", "Keep the old notes?", false);
    h.wait(armed);
    errdefer std.debug.print("in the split: {}, the active pane as kept: {}, the message box on screen: {}\n", .{ h.a.tabs.layout() != null, h.a.view.strip.focused, h.a.view.composer_frame + 1 >= h.t.ctx.frame });
    try testing.expect(h.t.containsText("Stop turn"));
}

test "ux approval: deleting the chat in the middle of three panes keeps the other two and their words" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1800 });
    defer h.deinit();
    try h.box();
    h.t.typeText("Also rename the file");
    h.draw();
    h.a.splitOpening(.horizontal, neighbor);
    h.draw();
    h.a.splitPane(.horizontal);
    try h.box();
    h.t.typeText("Plan the made-up garden");
    h.draw();
    h.a.focusPane(1);
    h.draw();
    try isNamed(&h, neighbor);
    try h.put(&(h.a.peer(owner) orelse return error.NoOwnerPane).transcript, "req-1", try h.asking("make owner"), false);
    try h.status("awaitingInput");
    h.wait(armed);
    try h.deleteOpen();
    // The pane before it comes forward, as when a pane is closed.
    try testing.expectEqual(@as(usize, 2), (h.a.tabs.layout() orelse return error.NoSplit).panes.items.len);
    try isNamed(&h, owner);
    try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
    h.t.typeText("s");
    try testing.expectEqual("Also rename the files".len, h.a.composer.text().len);
    h.wait(armed);
    h.click((try h.button("Allow", "make owner")).rect);
    try h.expectAnswers(&.{"chat-owner req-1 Yes"});
    h.a.focusPane(1);
    h.draw();
    try testing.expect(h.a.selected == null);
    try testing.expectEqualStrings("Plan the made-up garden", h.a.composer.text());
}

test "ux approval: deleting a chat in a tab behind this one leaves the chat beside it there" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    try h.split();
    for ([_][]const u8{ "Plan the made-up garden", "Sort the drawings" }) |words| {
        h.a.newTab();
        try h.box();
        h.t.typeText(words);
        h.draw();
    }
    h.a.chats_synced = true;
    @import("view_chat_menu.zig").deleteChat(&h.a, neighbor);
    h.draw();
    try h.t.clickText("Delete");
    h.draw();
    // Nothing moves in the tab on screen, and closing it still goes back to
    // the one seen before it.
    try testing.expect(h.a.selected == null);
    try testing.expectEqualStrings("Sort the drawings", h.a.composer.text());
    try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);
    h.a.closeTab(2);
    h.draw();
    try testing.expect(h.a.selected == null);
    try testing.expectEqualStrings("Plan the made-up garden", h.a.composer.text());
    h.a.showTab(0);
    h.draw();
    try isNamed(&h, owner);
    try testing.expect(h.a.tabs.layout() == null);
    h.wait(armed);
    h.click((try h.button("Allow", "make owner")).rect);
    try h.expectAnswers(&.{"chat-owner req-1 Yes"});
}

test "ux approval: a chat open in two places leaves both when it is deleted" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    try h.split();
    h.a.newTab();
    h.a.replaceCurrent(neighbor);
    h.draw();
    try h.deleteOpen();
    try testing.expect(h.a.tabs.find(neighbor) == null);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.items.items.len);
    try isNamed(&h, owner);
    h.wait(armed);
    _ = try h.button("Allow", "make owner");
    // And it can't be opened again as the tab closed last.
    h.a.reopenClosedTab();
    h.draw();
    try isNamed(&h, owner);
}

test "ux approval: deleting the chat in front of a pane's own tabs shows the tab beside it" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    const chats = try json.parseFromSlice(json.Value, testing.allocator,
        \\[{"id":"chat-owner","deviceId":"d","title":"Tidy the project","archived":false,"config":{"harness":"graff"}},
        \\ {"id":"chat-neighbor","deviceId":"d","title":"Write the notes","archived":false,"config":{"harness":"graff"}},
        \\ {"id":"chat-third","deviceId":"d","title":"Sort the drawings","archived":false,"config":{"harness":"graff"}}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.a.splitOpening(.horizontal, neighbor);
    h.a.addChatTab(true);
    h.a.openChat("chat-third", null);
    h.draw();
    try isNamed(&h, "chat-third");
    try h.deleteOpen();
    try isNamed(&h, neighbor);
    const s = h.a.tabs.layout() orelse return error.NoSplit;
    try testing.expectEqual(@as(usize, 2), s.panes.items.len);
    try testing.expectEqualStrings(owner, s.panes.items[0] orelse return error.NoOwnerPane);
}

test "ux approval: deleting the chat in front of a lone pane's own tabs shows the tab beside it" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    h.a.splitOpening(.horizontal, neighbor);
    h.a.addChatTab(true);
    try h.box();
    h.t.typeText("Plan the made-up garden");
    h.draw();
    // The other pane goes: one pane is left, with two tabs of its own.
    h.a.focusPane(0);
    h.a.closePanel();
    h.draw();
    const s = h.a.tabs.layout() orelse return error.NoPanelTabs;
    try testing.expectEqual(@as(usize, 1), s.panes.items.len);
    try testing.expectEqual(@as(usize, 2), s.groups[0].count());
    h.a.openChat(neighbor, null);
    h.draw();
    try isNamed(&h, neighbor);
    try h.deleteOpen();
    try testing.expect(h.a.selected == null);
    try testing.expectEqualStrings("Plan the made-up garden", h.a.composer.text());
}

test "ux approval: deleting a chat keeps the pane beside it, whether a chat is there or only words" {
    for ([_]bool{ false, true }) |chat| {
        errdefer std.debug.print("a chat beside it: {}\n", .{chat});
        var h: Fixture = undefined;
        try h.init(.{ .width = 1400 });
        defer h.deinit();
        if (!chat) {
            h.a.closeTab(0);
            try h.box();
            h.t.typeText("Plan the made-up garden");
            h.draw();
        }
        h.a.splitOpening(.horizontal, neighbor);
        h.draw();
        // As a restart leaves it: the chat has no words parked beside it.
        if (chat) if (h.a.tabs.unpark(0, 0)) |parked| {
            var words = parked;
            words.deinit(h.a.gpa);
        };
        // Another tab is there to go to.
        h.a.newTab();
        try h.box();
        h.t.typeText("Sort the drawings");
        h.draw();
        h.a.showTab(0);
        h.draw();
        try isNamed(&h, neighbor);
        try h.deleteOpen();
        try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
        try testing.expectEqual(@as(usize, 0), h.a.tabs.active);
        if (chat) try isNamed(&h, owner) else {
            try testing.expect(h.a.selected == null);
            try testing.expectEqualStrings("Plan the made-up garden", h.a.composer.text());
        }
    }
}

test "ux approval: Return still down from opening a chat doesn't send the words waiting in it" {
    var h: Fixture = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.box();
    h.t.typeText("Also rename the file");
    h.draw();
    h.a.newTab();
    h.draw();
    _ = h.t.shortcut(.{ .key = 'k', .cmd = true });
    h.draw();
    h.t.typeText("Tidy");
    h.wait(0.3);
    h.enter();
    h.draw();
    try isNamed(&h, owner);
    try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
    h.a.view.focus_composer = true;
    h.draw();
    for (0..20) |_| {
        h.t.ctx.input.repeat = true;
        h.t.key(.enter);
        h.t.frame();
    }
    h.draw();
    try testing.expectEqual(@as(usize, 0), (try h.calls("QueueMessage")).len);
    try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
    // Let go and pressed again, it sends them.
    h.enter();
    h.draw();
    try testing.expectEqualStrings("", h.a.composer.text());
}

test "ux approval: after deleting the chat beside a blank pane the next chat's question shows" {
    var h: Fixture = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    h.a.closeTab(0);
    h.a.splitOpening(.horizontal, neighbor);
    h.draw();
    try isNamed(&h, neighbor);
    try h.deleteOpen();
    try testing.expect(h.a.selected == null and h.a.tabs.layout() == null);
    h.a.openChatInTab(owner);
    h.draw();
    h.header = "Layout";
    try h.put(&h.a.transcript, "req-3", "Keep the old notes?", false);
    h.wait(armed);
    try testing.expect(h.t.containsText("Stop turn"));
}

test "ux approval: words typed in a new chat come back when the chat beside or over them is deleted" {
    for ([_]bool{ false, true }) |beside| {
        errdefer std.debug.print("beside: {}\n", .{beside});
        var h: Fixture = undefined;
        try h.init(.{ .width = 1400 });
        defer h.deinit();
        h.a.closeTab(0);
        try h.box();
        h.t.typeText("Plan the made-up garden");
        h.draw();
        if (beside) h.a.splitOpening(.horizontal, neighbor) else h.a.replaceCurrent(neighbor);
        h.draw();
        try isNamed(&h, neighbor);
        try testing.expectEqualStrings("", h.a.composer.text());
        try h.deleteOpen();
        try testing.expect(h.a.selected == null);
        try testing.expectEqualStrings("Plan the made-up garden", h.a.composer.text());
    }
}

test "ux approval: a new chat's prompt is still there after the chat beside it is deleted" {
    for ([_]bool{ false, true }) |delete| {
        errdefer std.debug.print("deleted: {}\n", .{delete});
        var h: Fixture = undefined;
        try h.init(.{});
        defer h.deinit();
        h.a.newTab();
        try h.box();
        h.t.typeText("Plan the made-up garden");
        h.draw();
        h.a.newTab();
        try h.box();
        h.t.typeText("Paint the made-up shed");
        h.draw();
        h.a.showTab(0);
        h.draw();
        if (delete) try h.deleteOpen() else h.a.closeTab(0);
        h.draw();
        try testing.expect(h.a.selected == null);
        const ar = h.arena.allocator();
        const now = try ar.dupe(u8, h.a.composer.text());
        h.a.showTab(0);
        h.draw();
        const first = try ar.dupe(u8, h.a.composer.text());
        h.a.showTab(1);
        h.draw();
        errdefer std.debug.print("at once \"{s}\", the first tab \"{s}\", back again \"{s}\"\n", .{ now, first, h.a.composer.text() });
        try testing.expectEqualStrings("Paint the made-up shed", h.a.composer.text());
        try testing.expectEqualStrings("Paint the made-up shed", now);
        try testing.expectEqualStrings("Plan the made-up garden", first);
    }
}

test "ux approval: no order of presses, chats and replies answers what nobody pressed" {
    for (0..12) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var h: Fixture = undefined;
        try h.init(.{ .width = 1300 });
        defer h.deinit();
        h.a.chats_synced = true;
        var prng: std.Random.DefaultPrng = .init(seed);
        const rng = prng.random();
        const ar = h.arena.allocator();
        var pressed: usize = 0;
        var n: usize = 0;
        for (0..50) |_| {
            const verb: []const u8 = if (rng.boolean()) "Allow" else "Don't allow";
            switch (rng.uintLessThan(u8, 18)) {
                0, 1 => if (h.find(verb, "")) |b| {
                    pressed += 1;
                    h.click(b.rect);
                },
                2 => if (h.find(verb, "")) |b| if (b.enabled) {
                    pressed += 1;
                    h.t.ctx.a11yPress(b.id);
                    h.t.frame();
                },
                3 => h.t.key(.tab),
                4 => {
                    pressed += 1;
                    h.enter();
                },
                5, 6 => {
                    n += 1;
                    const shape = rng.uintLessThan(u8, 3);
                    const command = if (shape == 0) try times(ar, "step --one\n", 40) else if (shape == 1) "" else "make deploy";
                    if (h.a.selected != null) try h.ask(try std.fmt.allocPrint(ar, "req-{d}", .{n}), command);
                },
                7 => if (h.a.selected != null) try h.put(&h.a.transcript, try std.fmt.allocPrint(ar, "req-{d}", .{n}), try h.asking("make"), true),
                8 => h.a.openChat(if (rng.boolean()) owner else neighbor, null),
                9 => h.a.splitOpening(.horizontal, if (rng.boolean()) owner else neighbor),
                10 => h.a.focusPane(rng.uintLessThan(usize, 2)),
                11 => h.a.engine.hold = !h.a.engine.hold,
                12 => try h.release(),
                13 => h.t.resize(@floatFromInt(rng.intRangeAtMost(u16, 200, 1500)), @floatFromInt(rng.intRangeAtMost(u16, 160, 900))),
                14 => h.a.view.settings_open = !h.a.view.settings_open,
                15 => h.wait(rng.float(f32) * 0.8),
                16 => if (h.a.selected != null and !h.a.view.settings_open and rng.uintLessThan(u8, 3) == 0) {
                    h.t.resize(1300, 780);
                    try h.deleteOpen();
                },
                else => if (h.a.selected != null and rng.uintLessThan(u8, 3) == 0) {
                    if (rng.boolean()) h.a.setArchived(h.a.selected.?, true) else @import("app_optimistic.zig").undoArchive(&h.a);
                },
            }
            h.t.ctx.changed = true;
            h.t.frame();
        }
        h.wait(1);
        try testing.expect((try h.answers()).len <= pressed);
    }
}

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

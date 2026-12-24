//! An agent asking for permission must not take the keyboard from the person
//! who is typing (docs/test-plans/approval-card.md). Such a request is a card
//! above the message box with "Allow" and "Don't allow"; every other question
//! keeps the panel that borrows the box. Under nanoui's Tester with a fake
//! engine and the app's own clock. Made-up chats, commands and paths only.
const std = @import("std");
const json = std.json;
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const tr = @import("transcript.zig");
const question = @import("app_question.zig");
const panels = @import("app_panels.zig");
const testing = std.testing;

const owner = "chat-owner";
const neighbor = "chat-neighbor";

/// One request, as an agent sends it.
const Shape = struct {
    header: []const u8,
    text: []const u8,
    /// What it is about: on the card and in both buttons' names.
    about: []const u8,
    options: []const []const u8 = &.{ "Yes", "No" },
};

const run_tool: Shape = .{ .header = "Approve tool", .text = "The agent wants to run: npm run build. Allow it?", .about = "npm run build" };
const use_tool: Shape = .{ .header = "Approve tool", .text = "The agent wants to use Bash on `rm -r out/old`. Allow it?", .about = "rm -r out/old" };
const run_command: Shape = .{ .header = "Approve command", .text = "The agent wants to run `make deploy`. Allow it?", .about = "make deploy" };
const change_file: Shape = .{ .header = "Approve file change", .text = "The agent wants to modify src/notes.md. Allow it?", .about = "src/notes.md" };
/// The words the adapter in crates/harness/src/opencode puts before its JSON.
const json_prefix = "Allow this OpenCode request once? ";
const json_folder: Shape = .{
    .header = "Permission",
    .text = json_prefix ++
        \\{"id":"per_1","sessionID":"ses_1","action":"external_directory","resources":["/made-up/shared/*"]}
    ,
    .about = "/made-up/shared/*",
    .options = &.{ "No", "Yes" },
};
const json_command: Shape = .{
    .header = "Permission",
    .text = json_prefix ++
        \\{"id":"per_1","sessionID":"ses_1","permission":"bash","patterns":["npm test"],"metadata":{},"always":["npm *"]}
    ,
    .about = "npm test",
    .options = &.{ "No", "Yes" },
};
const shapes = [_]Shape{ run_tool, use_tool, run_command, change_file, json_folder, json_command };

/// A question that isn't an approval.
const plain: Shape = .{ .header = "Layout", .text = "Which layout should it use?", .about = "", .options = &.{ "Alpha", "Beta" } };

const Found = struct { id: u64, node: u32, label: []const u8, enabled: bool, rect: ui.Rect };

/// A key as a window offers it: first as a shortcut, then as text or a key.
const Press = enum { one, two, y, n, space, enter, escape, up, down, left, right };

const Harness = struct {
    a: App,
    t: ui.Tester,
    arena: std.heap.ArenaAllocator,

    const Options = struct { width: f32 = 1200, height: f32 = 780, reply: []const u8 = "{\"commandId\":\"command-1\"}" };

    fn init(h: *Harness, o: Options) !void {
        @import("theme.zig").registerFonts();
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

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
        h.arena.deinit();
    }

    /// A few frames, a tenth of a second. Not `settle`: a running turn
    /// animates for as long as it runs.
    fn draw(h: *Harness) void {
        h.t.ctx.changed = true;
        for (0..6) |_| h.t.frame();
    }

    fn wait(h: *Harness, seconds: f32) void {
        h.t.ctx.changed = true;
        h.t.advance(seconds);
    }

    /// Both chats' status, as the engine reports it.
    fn status(h: *Harness, now: []const u8) !void {
        const text = try std.fmt.allocPrint(h.arena.allocator(),
            \\[{{"chatId":"{s}","status":"{s}"}},{{"chatId":"{s}","status":"{s}"}}]
        , .{ owner, now, neighbor, now });
        const parsed = try json.parseFromSlice(json.Value, testing.allocator, text, .{});
        defer parsed.deinit();
        try h.a.sessions.replace(parsed.value);
        for (h.a.sessions.items) |*s| s.updated_ms = h.a.nowMs();
    }

    const Turn = struct { resolved: bool = false, entry: []const u8 = "streaming" };

    /// `t` becomes a turn that says a few words and asks `s`.
    fn put(h: *Harness, t: *tr.Transcript, request: []const u8, s: Shape, turn: Turn) !void {
        const text = try json.Stringify.valueAlloc(h.arena.allocator(), .{ .reset = .{
            .{ .id = "u1", .role = "user", .parts = .{.{ .id = "p0", .kind = "text", .text = "Tidy the project" }} },
            .{ .id = "a1", .role = "assistant", .status = turn.entry, .parts = .{
                .{ .id = "p1", .kind = "text", .text = "Looking at the project now." },
                .{ .id = "p2", .kind = "input", .requestId = request, .resolved = turn.resolved, .questions = .{
                    .{ .id = "q0", .header = s.header, .question = s.text, .options = s.options },
                } },
            } },
        } }, .{});
        const parsed = try json.parseFromSlice(json.Value, testing.allocator, text, .{});
        defer parsed.deinit();
        try t.apply(parsed.value);
    }

    /// The request reaches the open chat.
    fn arrive(h: *Harness, request: []const u8, s: Shape) !void {
        try h.put(&h.a.transcript, request, s, .{});
        try h.status("awaitingInput");
        h.draw();
    }

    /// Puts the keyboard in the message box.
    fn box(h: *Harness) !void {
        h.a.view.focus_composer = true;
        h.draw();
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    }

    fn caret(h: *Harness) !usize {
        return (h.t.ctx.focused_text orelse return error.NoTextFocused).caret;
    }

    fn press(h: *Harness, k: Press) void {
        const code: u21 = switch (k) {
            .one => '1',
            .two => '2',
            .y => 'y',
            .n => 'n',
            .space => ' ',
            .enter => ui.Shortcut.enter,
            .escape => ui.Shortcut.escape,
            .up => ui.Shortcut.up,
            .down => ui.Shortcut.down,
            .left => ui.Shortcut.left,
            .right => ui.Shortcut.right,
        };
        if (!h.t.shortcut(.{ .key = code })) switch (k) {
            .one => h.t.typeText("1"),
            .two => h.t.typeText("2"),
            .y => h.t.typeText("y"),
            .n => h.t.typeText("n"),
            .space => h.t.typeText(" "),
            .enter => h.t.key(.enter),
            .escape => h.t.key(.escape),
            .up => h.t.key(.up),
            .down => h.t.key(.down),
            .left => h.t.key(.left),
            .right => h.t.key(.right),
        };
        h.draw();
    }

    /// The button named "`verb` … `about` …" to assistive technology.
    fn find(h: *Harness, verb: []const u8, about: []const u8) ?Found {
        for (h.t.ctx.a11y_items.items) |item| {
            if (item.role != .button or !std.mem.startsWith(u8, item.label, verb)) continue;
            if (std.mem.indexOf(u8, item.label, about) == null) continue;
            const name = h.arena.allocator().dupe(u8, item.label) catch return null;
            return .{ .id = item.id, .node = item.node_index, .label = name, .enabled = item.enabled, .rect = h.t.ctx.node(item.node_index).rect };
        }
        return null;
    }

    fn button(h: *Harness, verb: []const u8, about: []const u8) !Found {
        return h.find(verb, about) orelse error.NoSuchButton;
    }

    /// No approval can be answered here.
    fn expectNoCard(h: *Harness) !void {
        try testing.expect(h.find("Allow", "") == null);
        try testing.expect(h.find("Don't allow", "") == null);
    }

    fn click(h: *Harness, r: ui.Rect) void {
        h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        h.draw();
    }

    fn clickButton(h: *Harness, verb: []const u8, about: []const u8) !void {
        h.click((try h.button(verb, about)).rect);
    }

    /// The parameters of every call of `method` so far.
    fn calls(h: *Harness, method: []const u8) ![]const json.Value {
        const ar = h.arena.allocator();
        var out: std.ArrayList(json.Value) = .empty;
        for (h.a.engine.sent.items) |text| {
            const v = try json.parseFromSliceLeaky(json.Value, ar, text, .{ .allocate = .alloc_always });
            if (std.mem.eql(u8, v.object.get("method").?.string, method)) try out.append(ar, v.object.get("params").?);
        }
        return out.items;
    }

    /// Those of every command of `kind` sent to a chat.
    fn commands(h: *Harness, kind: []const u8) ![]const json.Value {
        const ar = h.arena.allocator();
        var out: std.ArrayList(json.Value) = .empty;
        for (try h.calls("QueueCommand")) |p| {
            if (std.mem.eql(u8, p.object.get("command").?.object.get("kind").?.string, kind)) try out.append(ar, p);
        }
        return out.items;
    }

    fn expectUnanswered(h: *Harness) !void {
        try testing.expectEqual(@as(usize, 0), (try h.commands("respondInput")).len);
        try testing.expectEqual(@as(usize, 0), (try h.commands("dismissInput")).len);
    }

    /// Exactly one answer has gone out: `label`, to `request` in `chat`.
    fn expectAnswer(h: *Harness, chat: []const u8, request: []const u8, label: []const u8) !void {
        try testing.expectEqual(@as(usize, 0), (try h.commands("dismissInput")).len);
        const sent = try h.commands("respondInput");
        try testing.expectEqual(@as(usize, 1), sent.len);
        try expectReply(sent[0], chat, request, label);
    }

    fn within(h: *Harness, node: u32, ancestor: u32) bool {
        var at = node;
        while (true) {
            if (at == ancestor) return true;
            if (at == 0 or at >= h.t.ctx.nodes.items.len) return false;
            at = h.t.ctx.node(at).parent;
        }
    }

    /// The card asking about `about`: the largest box around its Allow
    /// button that doesn't hold the message box too.
    fn card(h: *Harness, about: []const u8) !u32 {
        const allow = try h.button("Allow", about);
        const field: u32 = for (h.t.ctx.nodes.items, 0..) |n, i| {
            if (n.id == h.a.view.composer_id) break @as(u32, @intCast(i));
        } else return error.NoMessageBox;
        var at = allow.node;
        while (at != 0) {
            const up = h.t.ctx.node(at).parent;
            if (up >= h.t.ctx.nodes.items.len or h.within(field, up)) return at;
            at = up;
        }
        return error.NoCard;
    }

    /// Everything written on it, a line for each piece of text.
    fn cardText(h: *Harness, about: []const u8) ![]const u8 {
        const ar = h.arena.allocator();
        const box_node = try h.card(about);
        var out: std.ArrayList(u8) = .empty;
        for (h.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
            .text => |tx| if (h.within(@intCast(i), box_node)) {
                try out.appendSlice(ar, tx.str);
                try out.append(ar, '\n');
            },
            else => {},
        };
        return out.items;
    }
};

fn expectReply(params: json.Value, chat: []const u8, request: []const u8, label: []const u8) !void {
    try testing.expectEqualStrings(chat, params.object.get("chatId").?.string);
    const command = params.object.get("command").?.object;
    try testing.expectEqualStrings(request, command.get("requestId").?.string);
    const answers = command.get("answers").?.array.items;
    try testing.expectEqual(@as(usize, 1), answers.len);
    try testing.expectEqualStrings("q0", answers[0].object.get("questionId").?.string);
    const labels = answers[0].object.get("labels").?.array.items;
    try testing.expectEqual(@as(usize, 1), labels.len);
    try testing.expectEqualStrings(label, labels[0].string);
}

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

// ── the rules ────────────────────────────────────────────────────────

fn asks(header: []const u8, options: []const []const u8) tr.Question {
    return .{ .id = "q0", .header = header, .question = "Allow it?", .options = options };
}

test "ux approval: only a lone Yes or No under one of four headers is an approval" {
    const yes_no: []const []const u8 = &.{ "Yes", "No" };
    const no_yes: []const []const u8 = &.{ "No", "Yes" };
    const headers = [_][]const u8{ "Approve tool", "Approve command", "Approve file change", "Permission" };
    for (headers) |header| {
        try testing.expect(question.isApproval(&.{asks(header, yes_no)}));
        try testing.expect(question.isApproval(&.{asks(header, no_yes)}));
    }
    // Everything else keeps the ordinary panel.
    try testing.expect(!question.isApproval(&.{}));
    try testing.expect(!question.isApproval(&.{ asks("Permission", yes_no), asks("Permission", yes_no) }));
    for ([_][]const u8{ "", "Question", "Plan", "Checkout", "Approve", "Approve tools", "Permissions" }) |header|
        try testing.expect(!question.isApproval(&.{asks(header, yes_no)}));
    const others = [_][]const []const u8{
        &.{},                  &.{"Yes"},         &.{"No"},                    &.{ "Yes", "Yes" },      &.{ "No", "No" },
        &.{ "Allow", "Deny" }, &.{ "yes", "no" }, &.{ "Yes", "No", "Always" }, &.{ "Yes, once", "No" },
    };
    for (others) |options| try testing.expect(!question.isApproval(&.{asks("Permission", options)}));
    var proposal = asks("Permission", yes_no);
    proposal.mcp_proposal = "{}";
    try testing.expect(!question.isApproval(&.{proposal}));
}

test "ux approval: a request sent as JSON reads as a sentence and what it is about" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Case = struct { sent: []const u8, about: []const []const u8 };
    const cases = [_]Case{
        .{ .sent = json_folder.text, .about = &.{json_folder.about} },
        .{ .sent = json_command.text, .about = &.{json_command.about} },
        .{ .sent = json_prefix ++
            \\{"id":"per_1","sessionID":"ses_1","action":"edit","resources":["src/one.md","src/two.md"]}
        , .about = &.{ "src/one.md", "src/two.md" } },
        .{ .sent = json_prefix ++
            \\{"id":"per_1","sessionID":"ses_1","permission":"external_directory","patterns":["/made-up/a/*","/made-up/b/*"],"metadata":{},"always":[]}
        , .about = &.{ "/made-up/a/*", "/made-up/b/*" } },
        // A kind it has never heard of still says what it is about.
        .{ .sent = json_prefix ++
            \\{"id":"per_1","sessionID":"ses_1","action":"made_up_kind","resources":["docs/plan.md"]}
        , .about = &.{"docs/plan.md"} },
    };
    for (cases) |case| {
        const ask = question.approvalAsk(arena.allocator(), case.sent);
        try testing.expect(ask.sentence.len > 0);
        for ([_][]const u8{ "{", "}", "\"", "_", "per_1", "ses_1", "sessionID" }) |raw| try testing.expect(!has(ask.sentence, raw));
        for (case.about) |part| try testing.expect(has(ask.subject, part));
        for ([_][]const u8{ "{", "per_1", "ses_1", "npm *" }) |raw| try testing.expect(!has(ask.subject, raw));
    }
}

test "ux approval: a request it can't read is shown as sent, cut to a sensible length" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const unreadable = [_][]const u8{
        json_prefix ++ "{\"id\":\"per_1\",\"action\":\"ba",
        json_prefix ++ "[1,2,3]",
        json_prefix ++ "{\"something\":\"else\"}",
        json_prefix ++ "{\"action\":7,\"resources\":[8]}",
        json_prefix ++ "not json",
    };
    for (unreadable) |sent| {
        const ask = question.approvalAsk(arena.allocator(), sent);
        try testing.expectEqualStrings(sent, ask.sentence);
        try testing.expectEqualStrings("", ask.subject);
    }
    // Two-byte letters, starting at an odd and at an even byte.
    for ([_][]const u8{ "", "x" }) |lead| {
        const long = try std.mem.concat(arena.allocator(), u8, &.{ json_prefix, "{\"", lead, try times(arena.allocator(), "é", 4000) });
        const ask = question.approvalAsk(arena.allocator(), long);
        try testing.expect(ask.sentence.len >= 80 and ask.sentence.len <= question.ask_max);
        try testing.expect(std.unicode.utf8ValidateSlice(ask.sentence));
        const kept = if (std.mem.endsWith(u8, ask.sentence, "…")) ask.sentence[0 .. ask.sentence.len - "…".len] else ask.sentence;
        try testing.expect(std.mem.startsWith(u8, long, kept));
    }
}

test "ux approval: every adapter's sentence splits into who wants what and the whole command" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cases = [_][3][]const u8{
        .{ run_tool.text, "The agent wants to run", "npm run build" },
        .{ use_tool.text, "The agent wants to run", "rm -r out/old" },
        .{ run_command.text, "The agent wants to run", "make deploy" },
        .{ change_file.text, "The agent wants to change", "src/notes.md" },
        .{ "The agent wants to use Edit on `src/notes.md`. Allow it?", "The agent wants to change", "src/notes.md" },
        .{ "The agent wants to use Look on `src/notes.md`. Allow it?", "The agent wants to use Look on", "src/notes.md" },
        // What the command itself holds is never mistaken for the sentence.
        .{ "The agent wants to run: echo `date`. Allow it?", "The agent wants to run", "echo `date`" },
        // One Markdown code span is the command in it; two are not.
        .{ "The agent wants to run: `make check`. Allow it?", "The agent wants to run", "make check" },
        .{ "The agent wants to run: `echo \\`date\\``. Allow it?", "The agent wants to run", "echo `date`" },
        .{ "The agent wants to run: `date` && `whoami`. Allow it?", "The agent wants to run", "`date` && `whoami`" },
        .{ "The agent wants to run: ``. Allow it?", "The agent wants to run", "``" },
        .{ "The agent wants to run `echo \"a on `b`\"; ls`. Allow it?", "The agent wants to run", "echo \"a on `b`\"; ls" },
        .{ "The agent wants to run `echo x wants to run: y`. Allow it?", "The agent wants to run", "echo x wants to run: y" },
        // graff puts its own words for the tool in the same place.
        .{ "The agent wants to run: run: make check. Allow it?", "The agent wants to run", "make check" },
        .{ "The agent wants to run: DESTRUCTIVE git — run: git reset --hard. Allow it?", "The agent wants to run a git command that can lose work", "git reset --hard" },
        .{ "The agent wants to run: run python: import made_up. Allow it?", "The agent wants to run Python that starts with", "import made_up" },
        .{ "The agent wants to run: run python REPL. Allow it?", "The agent wants to run Python", "" },
        .{ "The agent wants to run: edit_file src/notes.md. Allow it?", "The agent wants to change", "src/notes.md" },
        .{ "The agent wants to run: write_file src/new.md. Allow it?", "The agent wants to change", "src/new.md" },
        .{ "The agent wants to run: call MCP tool mcp__notes__find. Allow it?", "The agent wants to use", "mcp__notes__find" },
        // Nothing to set apart: the words as they were sent.
        .{ "The agent wants to use a tool. Allow it?", "The agent wants to use a tool. Allow it?", "" },
        .{ "The agent wants to run a command. Allow it?", "The agent wants to run a command. Allow it?", "" },
        .{ "The agent wants to modify files. Allow it?", "The agent wants to modify files. Allow it?", "" },
        .{ "The agent wants to run: . Allow it?", "The agent wants to run: . Allow it?", "" },
        .{ "", "", "" },
    };
    for (cases) |case| {
        const ask = question.approvalAsk(arena.allocator(), case[0]);
        try testing.expectEqualStrings(case[1], ask.sentence);
        try testing.expectEqualStrings(case[2], ask.subject);
    }
}

test "ux approval: no message about ending the turn uses the button's old name" {
    const outcome = @import("question_outcome.zig");
    for (std.enums.values(outcome.Notice)) |notice| {
        var buf: [200]u8 = undefined;
        const words = outcome.text(&buf, notice, .dismiss, null);
        try testing.expect(words.len > 0);
        try testing.expect(!has(words, "Cancel question"));
    }
}

// ── typing goes on ───────────────────────────────────────────────────

test "ux approval: typing goes on when an approval arrives" {
    for (shapes) |s| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        h.t.typeText("Also rename the file");
        try h.arrive("req-1", s);
        try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
        try testing.expectEqual(@as(usize, 20), try h.caret());
        h.t.typeText(" today");
        h.draw();
        try testing.expectEqualStrings("Also rename the file today", h.a.composer.text());
        try h.expectUnanswered();
    }
}

test "ux approval: the caret stays in the middle of the text" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.box();
    h.t.typeText("Also rename the file");
    h.t.textOps(&.{.{ .select = .{ .anchor = 4, .caret = 4 } }});
    h.draw();
    try h.arrive("req-1", run_command);
    try testing.expectEqual(@as(usize, 4), try h.caret());
    h.t.typeText(" please");
    h.draw();
    try testing.expectEqualStrings("Also please rename the file", h.a.composer.text());
}

test "ux approval: no key in the message box answers it" {
    // Yes first, and No first.
    for ([_]Shape{ run_command, json_command }) |s| for ([_][]const u8{ "", "Also rename the file" }) |draft| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        try h.arrive("req-1", s);
        h.wait(armed);
        // Return last: with something typed it sends the message.
        for ([_]Press{ .one, .two, .y, .n, .space, .up, .down, .left, .right, .escape, .enter }) |k| {
            h.a.composer.set(draft);
            try h.box();
            h.press(k);
            h.wait(0.3);
            try h.expectUnanswered();
            // It is still there to answer.
            _ = try h.button("Allow", s.about);
            switch (k) {
                .one => try testing.expectEqual(draft.len + 1, h.a.composer.text().len),
                .two, .y, .n => try testing.expect(h.a.composer.text().len > draft.len),
                else => {},
            }
        }
    };
}

test "ux approval: Return queues the message once and leaves the card" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.box();
    h.t.typeText("Also rename the ");
    try h.arrive("req-1", run_command);
    h.t.typeText("file");
    h.wait(armed);
    h.press(.enter);
    h.wait(0.3);
    const queued = try h.calls("QueueMessage");
    try testing.expectEqual(@as(usize, 1), queued.len);
    try testing.expectEqualStrings(owner, queued[0].object.get("chatId").?.string);
    try testing.expectEqualStrings("Also rename the file", queued[0].object.get("text").?.string);
    try testing.expectEqualStrings("", h.a.composer.text());
    try h.expectUnanswered();
    _ = try h.button("Allow", run_command.about);
}

// ── the card ─────────────────────────────────────────────────────────

test "ux approval: Allow answers Yes once and Don't allow answers No once" {
    for (shapes) |s| for ([_]bool{ true, false }) |allow| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        h.t.typeText("Also rename the file");
        try h.arrive("req-1", s);
        h.wait(armed);
        try h.clickButton(if (allow) "Allow" else "Don't allow", s.about);
        h.wait(armed);
        try h.expectAnswer(owner, "req-1", if (allow) "Yes" else "No");
        try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
    };
}

test "ux approval: the card sits above the queue and the message box and has no answer box" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.box();
    try h.arrive("req-1", run_command);
    const rows = try json.parseFromSlice(json.Value, testing.allocator,
        \\[{"id":"row-1","text":"Then update the notes"}]
    , .{});
    defer rows.deinit();
    try h.a.queue.replace(rows.value);
    h.draw();
    const box_node = try h.card(run_command.about);
    try testing.expect(has(try h.cardText(run_command.about), run_command.about));
    for ([_][]const u8{ "Allow", "Don't allow" }) |words| {
        const label = h.t.findText(words) orelse return error.MissingWords;
        const row = h.t.findText("Then update the notes") orelse return error.MissingQueueRow;
        const message_box = h.a.view.composer_anchor orelse return error.MissingMessageBox;
        try testing.expect(label.y + label.h <= row.y);
        try testing.expect(row.y + row.h <= message_box.y);
    }
    for (h.t.ctx.a11y_items.items) |item| if (item.role == .text_field) {
        try testing.expect(!h.within(item.node_index, box_node));
    };
    for ([_][]const u8{ "Submit", "Next", "Cancel question", "Type your answer", "Type your own answer, or pick an option above" }) |words|
        try testing.expect(!h.t.hasText(words));
}

test "ux approval: the buttons wait half a second before they work" {
    for ([_]bool{ true, false }) |pointer| for ([_][]const u8{ "Allow", "Don't allow" }) |verb| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        const from = h.t.time;
        try h.arrive("req-1", run_command);
        for ([_]f64{ 0.1, 0.3 }) |at| {
            while (h.t.time - from < at) h.t.frame();
            const early = try h.button(verb, run_command.about);
            if (pointer) h.click(early.rect) else {
                h.t.ctx.a11yPress(early.id);
                h.draw();
            }
            try h.expectUnanswered();
        }
        while (h.t.time - from < armed) h.t.frame();
        const late = try h.button(verb, run_command.about);
        try testing.expect(late.enabled);
        if (pointer) h.click(late.rect) else {
            h.t.ctx.a11yPress(late.id);
            h.draw();
        }
        try h.expectAnswer(owner, "req-1", if (verb[0] == 'A') "Yes" else "No");
    };
}

test "ux approval: a second approval waits half a second of its own" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.arrive("req-1", run_command);
    h.wait(3);
    // The first was answered elsewhere and the next one takes its place.
    try h.arrive("req-2", change_file);
    try h.clickButton("Allow", change_file.about);
    try h.expectUnanswered();
    h.wait(armed);
    try h.clickButton("Allow", change_file.about);
    try h.expectAnswer(owner, "req-2", "Yes");
}

test "ux approval: two quick clicks send one answer" {
    for ([_]bool{ true, false }) |same| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        // The engine hasn't replied by the second click.
        h.a.engine.hold = true;
        try h.arrive("req-1", run_command);
        h.wait(armed);
        const first = (try h.button("Allow", run_command.about)).rect;
        const second = (try h.button("Don't allow", run_command.about)).rect;
        if (same) {
            h.t.doubleClick(first.x + first.w / 2, first.y + first.h / 2);
        } else {
            h.t.click(first.x + first.w / 2, first.y + first.h / 2);
            h.t.click(second.x + second.w / 2, second.y + second.h / 2);
        }
        h.wait(armed);
        try h.expectAnswer(owner, "req-1", "Yes");
    }
}

test "ux approval: a press that began before the buttons work doesn't answer" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.arrive("req-1", run_command);
    const r = (try h.button("Allow", run_command.about)).rect;
    h.t.moveTo(r.x + r.w / 2, r.y + r.h / 2);
    h.t.ctx.input.click_count = 1;
    h.t.ctx.pointerDown();
    h.t.frame();
    h.wait(armed);
    h.t.ctx.pointerUp();
    h.t.frame();
    h.draw();
    try h.expectUnanswered();
}

test "ux approval: after an answer the next letters land in the message box" {
    for ([_]bool{ true, false }) |pointer| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        h.t.typeText("Also rename the file");
        try h.arrive("req-1", run_command);
        h.wait(armed);
        const allow = try h.button("Allow", run_command.about);
        if (pointer) h.click(allow.rect) else {
            for (0..64) |_| {
                if (h.t.ctx.focus == allow.id) break;
                h.t.key(.tab);
            }
            h.press(.enter);
        }
        try h.expectAnswer(owner, "req-1", "Yes");
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
        h.t.typeText(" today");
        h.draw();
        try testing.expectEqualStrings("Also rename the file today", h.a.composer.text());
    }
}

test "ux approval: Tab reaches both buttons, and Return or Space presses one" {
    for (shapes) |s| for ([_][]const u8{ "Allow", "Don't allow" }) |verb| for ([_]Press{ .enter, .space }) |k| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        h.t.typeText("Also rename the file");
        try h.arrive("req-1", s);
        h.wait(armed);
        // Its name says what is asked; its target is large enough to hit.
        const target = try h.button(verb, s.about);
        try testing.expect(target.rect.h >= 32 and target.rect.w >= 32);
        for (0..64) |_| {
            if (h.t.ctx.focus == target.id) break;
            h.t.key(.tab);
        }
        try testing.expectEqual(target.id, h.t.ctx.focus);
        try h.expectUnanswered();
        h.press(k);
        try h.expectAnswer(owner, "req-1", if (verb[0] == 'A') "Yes" else "No");
        try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
        try testing.expectEqual(@as(usize, 0), (try h.calls("QueueMessage")).len);
    };
}

test "ux approval: the card works while a side panel has the keyboard" {
    var h: Harness = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    try h.box();
    h.t.typeText("Also rename the file");
    panels.addDiffsTab(&h.a);
    h.draw();
    try testing.expect(h.a.view.strip.focused == .host);
    try h.arrive("req-1", run_command);
    h.wait(armed);
    try testing.expect(h.a.view.strip.focused == .host);
    try testing.expect(has(try h.cardText(run_command.about), run_command.about));
    try h.clickButton("Allow", run_command.about);
    try h.expectAnswer(owner, "req-1", "Yes");
    try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
}

test "ux approval: the card is back after Settings closes" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.box();
    h.t.typeText("Also rename the file");
    try h.arrive("req-1", run_command);
    h.a.view.settings_open = true;
    h.draw();
    h.a.view.settings_open = false;
    h.wait(armed);
    try testing.expect(has(try h.cardText(run_command.about), run_command.about));
    try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
    try h.clickButton("Don't allow", run_command.about);
    try h.expectAnswer(owner, "req-1", "No");
}

test "ux approval: another chat doesn't show the card and coming back does" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.arrive("req-1", run_command);
    _ = try h.button("Allow", run_command.about);
    h.a.openChat(neighbor, null);
    h.wait(armed);
    try h.expectNoCard();
    h.a.openChat(owner, null);
    try h.arrive("req-1", run_command);
    h.wait(armed);
    try h.expectUnanswered();
    try h.clickButton("Allow", run_command.about);
    try h.expectAnswer(owner, "req-1", "Yes");
}

test "ux approval: in a split each pane shows its own card and answers its own chat" {
    var h: Harness = undefined;
    try h.init(.{ .width = 1400 });
    defer h.deinit();
    h.a.splitOpening(.horizontal, neighbor);
    h.draw();
    const other = h.a.peer(owner) orelse return error.NoOwnerPane;
    try h.put(&other.transcript, "req-owner", run_tool, .{});
    try h.put(&h.a.transcript, "req-neighbor", run_command, .{});
    try h.status("awaitingInput");
    h.wait(armed);
    const mine = try h.button("Allow", run_tool.about);
    const theirs = try h.button("Allow", run_command.about);
    for ([_]Found{ mine, theirs }, 0..) |b, ix| {
        const pane = h.a.view.strip.panes[ix].body_rect orelse return error.MissingPane;
        try testing.expect(b.rect.x >= pane.x and b.rect.x + b.rect.w <= pane.x + pane.w);
        try testing.expect(b.rect.y >= pane.y and b.rect.y + b.rect.h <= pane.y + pane.h);
    }
    // One press answers, in the pane that hasn't the keyboard, for its own
    // chat. The same press brings that pane forward.
    try testing.expectEqualStrings(neighbor, h.a.selected.?);
    h.click(mine.rect);
    try h.expectAnswer(owner, "req-owner", "Yes");
    try testing.expectEqualStrings(owner, h.a.selected.?);
    // So now the card in the second pane is the one without it.
    h.wait(armed);
    try h.clickButton("Don't allow", run_command.about);
    const sent = try h.commands("respondInput");
    try testing.expectEqual(@as(usize, 2), sent.len);
    try expectReply(sent[1], neighbor, "req-neighbor", "No");
}

test "ux approval: Stop still ends the turn while the card is up" {
    for ([_][]const u8{ "awaitingInput", "working" }) |now| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        try h.arrive("req-1", run_command);
        try h.status(now);
        h.wait(armed);
        _ = try h.button("Allow", run_command.about);
        const stop = try h.button("Stop turn", "");
        try testing.expect(stop.enabled);
        h.click(stop.rect);
        try testing.expectEqual(@as(usize, 1), (try h.commands("interrupt")).len);
        try h.expectUnanswered();
    }
}

test "ux approval: the card goes away when the request or the turn ends" {
    const Ending = struct { entry: []const u8, status: []const u8 };
    const endings = [_]Ending{
        // Withdrawn, or answered on another device, and the turn goes on.
        .{ .entry = "streaming", .status = "working" },
        .{ .entry = "complete", .status = "idle" },
        .{ .entry = "aborted", .status = "idle" },
    };
    for (endings) |end| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        h.t.typeText("Also rename the file");
        try h.arrive("req-1", run_command);
        _ = try h.button("Allow", run_command.about);
        try h.put(&h.a.transcript, "req-1", run_command, .{ .resolved = true, .entry = end.entry });
        try h.status(end.status);
        h.draw();
        try h.expectNoCard();
        try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
        try h.expectUnanswered();
    }
}

/// The card is still there, says the answer didn't get through, and can be
/// pressed again.
fn expectSaysSo(h: *Harness, before: []const u8, why: []const u8) !void {
    const after = try h.cardText(run_command.about);
    try testing.expect(has(after, run_command.about));
    try testing.expect(!std.mem.eql(u8, before, after));
    const said = for ([_][]const u8{ why, "Couldn't", "couldn't", "didn't", "wasn't", "again" }) |words| {
        if (has(after, words)) break true;
    } else false;
    try testing.expect(said);
    try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
    h.wait(armed);
    try h.clickButton("Allow", run_command.about);
    const sent = try h.commands("respondInput");
    try testing.expectEqual(@as(usize, 2), sent.len);
    try expectReply(sent[1], owner, "req-1", "Yes");
}

test "ux approval: an answer that can't be sent leaves the card and says so" {
    var h: Harness = undefined;
    try h.init(.{ .reply = "{\"$err\":\"The made-up device went offline\"}" });
    defer h.deinit();
    try h.box();
    h.t.typeText("Also rename the file");
    try h.arrive("req-1", run_command);
    h.wait(armed);
    const before = try h.cardText(run_command.about);
    try h.clickButton("Allow", run_command.about);
    h.draw();
    try h.expectAnswer(owner, "req-1", "Yes");
    try expectSaysSo(&h, before, "went offline");
}

test "ux approval: an answer the agent refuses leaves the card and says so" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.box();
    h.t.typeText("Also rename the file");
    try h.arrive("req-1", run_command);
    h.wait(armed);
    const before = try h.cardText(run_command.about);
    try h.clickButton("Allow", run_command.about);
    h.draw();
    const ledger = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"items":[],"pendingPrompts":[],"commands":[{"id":"command-1","kind":"respondInput","requestId":"req-1","status":"rejected","resolution":"the made-up folder is busy"}]}
    , .{});
    defer ledger.deinit();
    question.onQueueFrame(&h.a, owner, ledger.value);
    h.draw();
    try expectSaysSo(&h, before, "folder is busy");
}

test "ux approval: the card shows a sentence and the path, never JSON" {
    for ([_]Shape{ json_folder, json_command }) |s| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.arrive("req-1", s);
        const text = try h.cardText(s.about);
        try testing.expect(has(text, s.about));
        for ([_][]const u8{ "{", "}", "sessionID", "ses_1", "per_1" }) |raw| {
            try testing.expect(!has(text, raw));
            try testing.expect(!h.t.containsText(raw));
            try testing.expect(!has((try h.button("Allow", s.about)).label, raw));
        }
    }
}

/// How much of the card's text holding `part` is in view, top to bottom.
fn shownHeight(h: *Harness, part: []const u8) !f32 {
    const on = try h.card("made-up-tool");
    var total: f32 = 0;
    for (h.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
        .text => |tx| if (has(tx.str, part) and h.within(@intCast(i), on)) {
            var top = @max(n.rect.y, 0);
            var bottom = @min(n.rect.y + n.rect.h, h.t.size.h);
            var up = n.parent;
            while (up < h.t.ctx.nodes.items.len) : (up = h.t.ctx.node(up).parent) {
                const box = h.t.ctx.node(up);
                if (box.style.clip or box.style.scroll) {
                    top = @max(top, box.rect.y);
                    bottom = @min(bottom, box.rect.y + box.rect.h);
                }
                if (up == 0) break;
            }
            total += @max(0, bottom - top);
        },
        else => {},
    };
    return total;
}

test "ux approval: a long command stays readable and the message box stays on screen" {
    // One long line, and many short ones.
    for ([_][]const u8{ " --option=some-value", "\nstep --option=some-value" }) |part| for ([_]usize{ 0, 8 }) |queued| {
        var h: Harness = undefined;
        try h.init(.{ .width = 960, .height = 680 });
        defer h.deinit();
        try h.box();
        h.t.typeText("Also rename the file");
        const ar = h.arena.allocator();
        const text = try std.mem.concat(ar, u8, &.{ "The agent wants to run `made-up-tool", try times(ar, part, 100), "`. Allow it?" });
        try h.arrive("req-1", .{ .header = "Approve command", .text = text, .about = "made-up-tool" });
        var rows: std.ArrayList(u8) = .empty;
        try rows.append(ar, '[');
        for (0..queued) |i| try rows.print(ar, "{s}{{\"id\":\"row-{d}\",\"text\":\"Later step {d}\"}}", .{ if (i > 0) "," else "", i, i });
        try rows.append(ar, ']');
        const parsed = try json.parseFromSlice(json.Value, testing.allocator, rows.items, .{});
        defer parsed.deinit();
        try h.a.queue.replace(parsed.value);
        h.wait(armed);
        const message_box = h.a.view.composer_anchor orelse return error.MissingMessageBox;
        try testing.expect(message_box.y >= 0 and message_box.y + message_box.h <= 680);
        const box_rect = h.t.ctx.node(try h.card("made-up-tool")).rect;
        try testing.expect(box_rect.y >= 0);
        for ([_][]const u8{ "Allow", "Don't allow" }) |verb| {
            const b = try h.button(verb, "made-up-tool");
            try testing.expect(b.rect.x >= 0 and b.rect.x + b.rect.w <= 960);
            try testing.expect(b.rect.y >= 0 and b.rect.y + b.rect.h <= message_box.y);
        }
        // Three lines of small text, at the least.
        try testing.expect(try shownHeight(&h, "--option=some-value") >= 45);
        try h.clickButton("Allow", "made-up-tool");
        try h.expectAnswer(owner, "req-1", "Yes");
    };
}

// ── ordinary questions ───────────────────────────────────────────────

fn expectOrdinary(h: *Harness, shown: bool) !void {
    try testing.expectEqual(shown, h.t.hasText("Submit"));
    try testing.expectEqual(shown, h.t.hasText("Alpha"));
}

test "ux approval: pressing the chat brings back a question a side panel hid" {
    const Where = enum { blank, words, row };
    for ([_]Where{ .blank, .words, .row }) |where| {
        var h: Harness = undefined;
        try h.init(.{ .width = 1400 });
        defer h.deinit();
        try h.arrive("req-1", plain);
        try expectOrdinary(&h, true);
        panels.addDiffsTab(&h.a);
        h.draw();
        try expectOrdinary(&h, false);
        switch (where) {
            .blank => h.t.click(h.a.view.chrome.x + h.a.view.chrome.chat_width / 2, 560),
            .words => try h.t.clickText("Looking at the project now."),
            .row => try h.t.clickText("Waiting for you"),
        }
        h.draw();
        try expectOrdinary(&h, true);
        try testing.expect(h.a.view.strip.focused != .host);
    }
}

test "ux approval: pressing the chat in a split brings back a question a side panel hid" {
    var h: Harness = undefined;
    try h.init(.{ .width = 1600 });
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.a.focusPane(0);
    try h.arrive("req-1", plain);
    try expectOrdinary(&h, true);
    panels.addDiffsTab(&h.a);
    h.draw();
    try expectOrdinary(&h, false);
    const pane = h.a.view.strip.panes[0].body_rect orelse return error.MissingPane;
    h.t.click(pane.x + pane.w / 2, pane.y + pane.h * 0.7);
    h.draw();
    try expectOrdinary(&h, true);
}

test "ux approval: closing the side panel brings back the question it hid" {
    const Close = enum { toggle, close_tab, files };
    for ([_]Close{ .toggle, .close_tab, .files }) |how| {
        var h: Harness = undefined;
        try h.init(.{ .width = 1400 });
        defer h.deinit();
        try h.arrive("req-1", plain);
        try expectOrdinary(&h, true);
        if (how == .files) {
            @import("app_files.zig").toggle(&h.a);
            h.a.view.strip.focused = .files;
        } else {
            panels.addDiffsTab(&h.a);
            var d: panels.Diff = .{ .arena = .init(testing.allocator), .additions = 1, .deletions = 1 };
            d.files = try @import("diff.zig").parse(d.arena.allocator(),
                \\diff --git a/src/notes.md b/src/notes.md
                \\--- a/src/notes.md
                \\+++ b/src/notes.md
                \\@@ -1,2 +1,2 @@
                \\ Notes
                \\-old
                \\+new
                \\
            );
            if (h.a.panels.diff) |*old| old.arena.deinit();
            h.a.panels.diff = d;
            h.a.panels.diff_loading = false;
        }
        h.draw();
        try expectOrdinary(&h, false);
        switch (how) {
            .toggle => panels.toggleHost(&h.a),
            .close_tab => panels.closeTab(&h.a, h.a.panels.active),
            .files => @import("app_files.zig").toggle(&h.a),
        }
        h.draw();
        try testing.expect(!h.a.panels.host_open and !h.a.panels.files_open);
        try expectOrdinary(&h, true);
    }
}

test "ux approval: the button that ends the turn says Stop turn" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.box();
    h.t.typeText("Also rename the file");
    try h.arrive("req-1", plain);
    try testing.expect(!h.t.hasText("Cancel question"));
    try h.t.clickText("Stop turn");
    h.draw();
    try testing.expectEqual(@as(usize, 1), (try h.commands("dismissInput")).len);
    try testing.expectEqual(@as(usize, 0), (try h.commands("respondInput")).len);
    try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
}

test "ux approval: Escape on a question nobody has touched does nothing" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try h.box();
    try h.arrive("req-1", plain);
    h.press(.escape);
    try h.expectUnanswered();
    try expectOrdinary(&h, true);
    // A pick is cleared first, and then there is nothing left to clear.
    h.press(.one);
    try testing.expect(h.a.wizard.?.picked(0));
    h.press(.escape);
    try testing.expect(!h.a.wizard.?.picked(0));
    h.press(.escape);
    h.wait(0.5);
    try h.expectUnanswered();
    try testing.expectEqual(@as(usize, 0), (try h.commands("interrupt")).len);
    try expectOrdinary(&h, true);
}

test "ux approval: an ordinary Yes or No question still answers from the keyboard" {
    for ([_]bool{ true, false }) |digit| {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        try h.box();
        h.t.typeText("Also rename the file");
        try h.arrive("req-1", .{ .header = "Question", .text = "Keep the old notes?", .about = "" });
        try h.expectNoCard();
        try testing.expect(h.t.hasText("Submit"));
        if (digit) {
            h.press(.one);
        } else {
            h.t.typeText("Only the newest");
            h.press(.enter);
        }
        h.wait(0.5);
        try h.expectAnswer(owner, "req-1", if (digit) "Yes" else "Only the newest");
        try testing.expectEqualStrings("Also rename the file", h.a.composer.text());
    }
}

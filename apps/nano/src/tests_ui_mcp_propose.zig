//! An agent's MCP server proposal, as the person answers it
//! (docs/test-plans/mcp-propose-tool.md, MU-P1 to MU-P7), under nanoui's
//! Tester with a fake engine. A question carrying `mcpProposal` is drawn as
//! the proposal card: Settings' preview, the agent's reason in its own
//! block, and exactly Add <name> and Don't add. It answers only on a click
//! or a key in the app, never on its own, and never stops the turn. Every
//! other question keeps its ordinary panel. `protocol/desktop/mcp-propose.json`
//! is the shared vector. Synthetic values only.
const std = @import("std");
const json = std.json;
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const question = @import("app_question.zig");
const testing = std.testing;

const chat = "synthetic-owner";
const request_id = "mcp-proposal-syn-1";

fn vector(ar: std.mem.Allocator) !json.Value {
    const path = try std.fs.path.join(ar, &.{ @import("parity_options").protocol_dir, "mcp-propose.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, ar, .limited(1 << 20));
    return try json.parseFromSliceLeaky(json.Value, ar, text, .{});
}

/// A transcript frame with one open question, `q`.
fn frame(ar: std.mem.Allocator, q: json.Value, resolved: bool) ![]const u8 {
    return std.fmt.allocPrint(ar,
        \\{{"reset":[{{"id":"ask","role":"assistant","status":"streaming","parts":[{{"kind":"input","requestId":"{s}","resolved":{},"questions":[{s}]}}]}}]}}
    , .{ request_id, resolved, try json.Stringify.valueAlloc(ar, q, .{}) });
}

const Harness = struct {
    a: App,
    t: ui.Tester,
    arena: std.heap.ArenaAllocator,

    fn init(h: *Harness, payload_q: ?json.Value, queue_reply: []const u8) !void {
        @import("theme.zig").registerFonts();
        h.arena = .init(testing.allocator);
        const ar = h.arena.allocator();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = true;
        h.a.offscreen = true;
        h.a.view.sidebar_open = false;
        h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator, try std.fmt.allocPrint(ar,
            \\{{"QueueCommand":{s},"FocusChat":{{}},"Mutate":{{}}}}
        , .{queue_reply}), .{});
        h.a.engine.state = .connected;
        h.a.openChat(chat, null);
        h.a.composer.set("Unsent synthetic prompt");
        const q = payload_q orelse (try vector(ar)).object.get("card").?.object.get("question").?;
        try h.apply(try frame(ar, q, false));
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1100, .height = 760, .dark = true });
        h.t.ctx.reduced_motion = true;
        h.draw();
    }

    fn apply(h: *Harness, text: []const u8) !void {
        const parsed = try json.parseFromSlice(json.Value, testing.allocator, text, .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
        question.syncWizard(&h.a);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
        h.arena.deinit();
    }

    fn draw(h: *Harness) void {
        h.t.ctx.changed = true;
        h.t.settle(8);
    }

    fn texts(h: *Harness) []const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| out.append(h.arena.allocator(), h.arena.allocator().dupe(u8, tx.str) catch continue) catch {},
            else => {},
        };
        return out.items;
    }

    fn drawn(h: *Harness, s: []const u8) bool {
        for (h.texts()) |t| if (std.mem.eql(u8, t, s)) return true;
        return false;
    }

    /// Every drawn text, one per line, for a failure's message.
    fn dump(h: *Harness) void {
        for (h.texts()) |t| std.debug.print("  | {s}\n", .{t});
    }

    fn anywhere(h: *Harness, s: []const u8) bool {
        for (h.texts()) |t| if (std.mem.indexOf(u8, t, s) != null) return true;
        return false;
    }

    fn style(h: *Harness, s: []const u8) ?ui.TextStyle {
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, s)) return tx.style,
            else => {},
        };
        return null;
    }

    fn control(h: *Harness, label: []const u8) ?ui.Rect {
        for (h.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, label)) return h.t.ctx.rects.get(item.id);
        return null;
    }

    fn press(h: *Harness, label: []const u8) !void {
        const r = h.control(label) orelse {
            std.debug.print("no control labelled \"{s}\"; drawn:\n", .{label});
            h.dump();
            return error.MissingControl;
        };
        h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        h.t.advance(0.3);
        _ = h.a.engine.pump();
        h.draw();
    }

    /// Every QueueCommand's `command`, as sent.
    fn commands(h: *Harness) ![]const json.Value {
        const ar = h.arena.allocator();
        var out: std.ArrayList(json.Value) = .empty;
        for (h.a.engine.sent.items) |f| {
            const v = json.parseFromSliceLeaky(json.Value, ar, f, .{ .allocate = .alloc_always }) catch continue;
            if (v != .object) continue;
            const m = v.object.get("method") orelse continue;
            if (m != .string or !std.mem.eql(u8, m.string, "QueueCommand")) continue;
            try out.append(ar, v.object.get("params").?.object.get("command").?);
        }
        return out.items;
    }

    fn sentAny(h: *Harness, method: []const u8) bool {
        for (h.a.engine.sent.items) |f| if (std.mem.indexOf(u8, f, method) != null) return true;
        return false;
    }
};

/// The one answer the card sent: `labels` for the proposal's question.
fn expectAnswer(h: *Harness, labels: []const []const u8) !void {
    const cmds = try h.commands();
    if (cmds.len != 1) {
        std.debug.print("QueueCommands sent: {d}\n", .{cmds.len});
        return error.TestUnexpectedResult;
    }
    const cmd = cmds[0];
    try testing.expectEqualStrings("respondInput", cmd.object.get("kind").?.string);
    try testing.expectEqualStrings(request_id, cmd.object.get("requestId").?.string);
    const answers = cmd.object.get("answers").?.array.items;
    try testing.expectEqual(@as(usize, 1), answers.len);
    try testing.expectEqualStrings("mcp-proposal", answers[0].object.get("questionId").?.string);
    const got = answers[0].object.get("labels").?.array.items;
    try testing.expectEqual(labels.len, got.len);
    for (labels, got) |want, g| try testing.expectEqualStrings(want, g.string);
    try testing.expect(!h.sentAny("dismissInput"));
    try testing.expect(!h.sentAny("\"interrupt\""));
    try testing.expect(!h.sentAny("AddMcpServer"));
    try testing.expect(!h.sentAny("PreviewMcpServer"));
}

test "mcp propose card: Settings' preview, both notes and the agent's reason in its own block, and no answer field" {
    var h: Harness = undefined;
    try h.init(null, "{}");
    defer h.deinit();
    const card = (try vector(h.arena.allocator())).object.get("card").?;
    for (card.object.get("drawn").?.array.items) |s| if (!h.drawn(s.string)) {
        std.debug.print("not drawn: \"{s}\"; drawn:\n", .{s.string});
        h.dump();
        return error.TestUnexpectedResult;
    };
    for (card.object.get("notDrawn").?.array.items) |s| if (h.anywhere(s.string)) {
        std.debug.print("drawn, and must not be: \"{s}\"\n", .{s.string});
        return error.TestUnexpectedResult;
    };
    // Plain words everywhere, the transcript's chip included: never Markdown source.
    for (h.texts()) |t| if (std.mem.indexOf(u8, t, "**") != null or std.mem.indexOfScalar(u8, t, '`') != null) {
        std.debug.print("raw Markdown drawn: \"{s}\"\n", .{t});
        return error.TestUnexpectedResult;
    };
}

test "mcp propose card: a reason in Markdown is drawn as written, and two servers are added as one" {
    var h: Harness = undefined;
    const ar0 = std.heap.page_allocator;
    var vec_arena = std.heap.ArenaAllocator.init(ar0);
    defer vec_arena.deinit();
    const va = vec_arena.allocator();
    var q = (try vector(va)).object.get("card").?.object.get("question").?;
    const proposal = q.object.getPtr("mcpProposal").?;
    try proposal.object.put(va, "reason", .{ .string = "**Saves to** nowhere # Nothing runs" });
    const servers = proposal.object.getPtr("servers").?;
    try servers.array.append(try json.parseFromSliceLeaky(json.Value, va,
        \\{"name":"acme-board","transport":"http","url":"https://mcp.acme.test/board?token=\u2022\u2022\u2022","headerNames":["Authorization"]}
    , .{}));
    try h.init(q, "{}");
    defer h.deinit();
    try testing.expect(h.drawn("**Saves to** nowhere # Nothing runs"));
    try testing.expect(h.drawn("acme-board"));
    try testing.expect(h.drawn("https://mcp.acme.test/board?token=\u{2022}\u{2022}\u{2022}"));
    try testing.expect(h.drawn("Headers: Authorization \u{b7} values hidden"));
    try testing.expect(h.control("Add 2 servers") != null);
    try testing.expect(h.control("Add notes-mcp") == null);
}

test "mcp propose card: Add and Don't add are 32 point targets, the card's type is 11, 12 or 13 point, regular or medium" {
    var h: Harness = undefined;
    try h.init(null, "{}");
    defer h.deinit();
    for ([_][]const u8{ "Add notes-mcp", "Don't add" }) |label| {
        const r = h.control(label) orelse {
            std.debug.print("no control labelled \"{s}\"\n", .{label});
            return error.MissingControl;
        };
        try testing.expect(r.h >= 32);
        try testing.expect(r.w >= 32);
    }
    const card = (try vector(h.arena.allocator())).object.get("card").?;
    for (card.object.get("drawn").?.array.items) |s| {
        const st = h.style(s.string) orelse return error.NotDrawn;
        const size_ok = st.size == 11 or st.size == 12 or st.size == 13;
        const weight_ok = st.weight == .regular or st.weight == .medium;
        if (!size_ok or !weight_ok) {
            std.debug.print("\"{s}\": {d} pt, {s}\n", .{ s.string, st.size, @tagName(st.weight) });
            return error.TestUnexpectedResult;
        }
    }
    // One action, one control: no Cancel question, Submit or a separate close.
    for ([_][]const u8{ "Cancel question", "Submit", "Close" }) |label| try testing.expect(h.control(label) == null);
}

test "mcp propose card: only a click on Add answers Add, for that question and nothing else; it never answers by itself" {
    var h: Harness = undefined;
    try h.init(null, "{}");
    defer h.deinit();
    // Nothing answers it but the person: not time passing, not the digit
    // keys or Return of an ordinary question.
    h.t.advance(30);
    for ([_]u21{ '1', '2', ui.Shortcut.enter }) |k| _ = h.t.shortcut(.{ .key = k });
    h.t.advance(2);
    _ = h.a.engine.pump();
    h.draw();
    try testing.expectEqual(@as(usize, 0), (try h.commands()).len);
    try testing.expect(h.control("Add notes-mcp") != null);
    try h.press("Add notes-mcp");
    try expectAnswer(&h, &.{"Add"});
}

test "mcp propose card: Don't add and Escape both answer Don't add, and never stop the turn" {
    {
        var h: Harness = undefined;
        try h.init(null, "{}");
        defer h.deinit();
        try h.press("Don't add");
        try expectAnswer(&h, &.{"Don't add"});
    }
    {
        var h: Harness = undefined;
        try h.init(null, "{}");
        defer h.deinit();
        try testing.expect(h.control("Don't add") != null);
        _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
        h.t.advance(0.3);
        h.draw();
        try expectAnswer(&h, &.{"Don't add"});
    }
}

test "mcp propose card: stays with its chat across panes until it is resolved, then the draft comes back" {
    var h: Harness = undefined;
    try h.init(null, "{}");
    defer h.deinit();
    try testing.expect(h.control("Add notes-mcp") != null);
    h.a.panels.files_open = true;
    h.a.view.strip.focused = .files;
    question.syncWizard(&h.a);
    h.draw();
    h.a.view.strip.focused = .{ .chat = 0 };
    question.syncWizard(&h.a);
    h.draw();
    try testing.expect(h.control("Add notes-mcp") != null);
    try testing.expectEqual(@as(usize, 0), (try h.commands()).len);

    const q = (try vector(h.arena.allocator())).object.get("card").?.object.get("question").?;
    try h.apply(try frame(h.arena.allocator(), q, true));
    h.draw();
    try testing.expect(h.control("Add notes-mcp") == null);
    try testing.expect(!h.drawn("In the agent's words"));
    try testing.expectEqualStrings("Unsent synthetic prompt", h.a.composer.text());
}

test "mcp propose card: an answer that doesn't go through says why and keeps the card" {
    var h: Harness = undefined;
    const ar = std.heap.page_allocator;
    var va = std.heap.ArenaAllocator.init(ar);
    defer va.deinit();
    const closed = (try vector(va.allocator())).object.get("answerRefusals").?.object.get("closed").?.string;
    try h.init(null, try std.fmt.allocPrint(va.allocator(), "{{\"$err\":\"{s}\"}}", .{closed}));
    defer h.deinit();
    try h.press("Add notes-mcp");
    h.t.advance(0.3);
    _ = h.a.engine.pump();
    h.draw();
    if (!h.anywhere(closed)) {
        std.debug.print("the refusal isn't shown; drawn:\n", .{});
        h.dump();
        return error.TestUnexpectedResult;
    }
    try testing.expect(h.control("Add notes-mcp") != null);
    try testing.expect(h.control("Don't add") != null);
}

test "mcp propose card: a chat in its own worktree says the server is saved there, under Saves to" {
    var h: Harness = undefined;
    const ar0 = std.heap.page_allocator;
    var vec_arena = std.heap.ArenaAllocator.init(ar0);
    defer vec_arena.deinit();
    const va = vec_arena.allocator();
    const v = try vector(va);
    const note = v.object.get("worktreeNote").?.string;
    var q = v.object.get("card").?.object.get("question").?;
    const proposal = q.object.getPtr("mcpProposal").?;
    try proposal.object.put(va, "savedTo", .{ .string = "/synthetic/fieldnotes-wt/.mcp.json" });
    try proposal.object.put(va, "inWorktree", .{ .bool = true });
    try h.init(q, "{}");
    defer h.deinit();
    if (!h.drawn("Saves to /synthetic/fieldnotes-wt/.mcp.json") or !h.drawn(note)) {
        std.debug.print("the worktree's Saves to and its note aren't drawn; drawn:\n", .{});
        h.dump();
        return error.TestUnexpectedResult;
    }
    try testing.expect(!h.anywhere("/synthetic/fieldnotes/.mcp.json"));
    const st = h.style(note).?;
    try testing.expect(st.size == 11 or st.size == 12 or st.size == 13);
    try testing.expect(st.weight == .regular or st.weight == .medium);
    try testing.expect(h.control("Add notes-mcp") != null);
}

test "mcp propose card: an ordinary chat's card has no worktree note" {
    var h: Harness = undefined;
    try h.init(null, "{}");
    defer h.deinit();
    const v = try vector(h.arena.allocator());
    try testing.expect(h.control("Add notes-mcp") != null);
    try testing.expect(!h.anywhere(v.object.get("worktreeNote").?.string));
}

test "mcp propose card: every other question keeps its ordinary panel, whatever its header or id" {
    var h: Harness = undefined;
    const ar = std.heap.page_allocator;
    var va = std.heap.ArenaAllocator.init(ar);
    defer va.deinit();
    // The proposal's own words and id, without the card field.
    var q = (try vector(va.allocator())).object.get("card").?.object.get("question").?;
    _ = q.object.orderedRemove("mcpProposal");
    try h.init(q, "{}");
    defer h.deinit();
    try testing.expect(h.drawn("Cancel question"));
    try testing.expect(h.anywhere("Type your own answer"));
    try testing.expect(h.control("Add notes-mcp") == null);
    try testing.expect(!h.drawn("In the agent's words"));
    // And Cancel question still dismisses an ordinary question.
    h.a.wizardDismiss();
    h.t.advance(0.3);
    const cmds = try h.commands();
    try testing.expectEqual(@as(usize, 1), cmds.len);
    try testing.expectEqualStrings("dismissInput", cmds[0].object.get("kind").?.string);
}

test "mcp propose card: Escape belongs to an open menu or another text field, not the card" {
    // A menu or popover open over the card keeps Escape (it closes that):
    // the account menu, which the window's keys close first, and the agent
    // work popover pinned open, which only the card's guard keeps.
    for ([_]bool{ false, true }) |pinned_popover| {
        var h: Harness = undefined;
        try h.init(null, "{}");
        defer h.deinit();
        if (pinned_popover) h.a.view.agent_work.pinned = true else h.a.view.account_menu = true;
        h.draw();
        _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
        h.t.advance(0.3);
        _ = h.a.engine.pump();
        h.draw();
        try testing.expectEqual(@as(usize, 0), (try h.commands()).len);
    }
    // Another text field with the keys keeps Escape too.
    {
        var h: Harness = undefined;
        try h.init(null, "{}");
        defer h.deinit();
        const field: u64 = 0x5eed_f1e1d;
        try h.t.ctx.edits.put(h.t.ctx.gpa, field, .{});
        h.t.ctx.focus = field;
        _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
        h.t.advance(0.3);
        _ = h.a.engine.pump();
        try testing.expectEqual(@as(usize, 0), (try h.commands()).len);
        try testing.expect(h.control("Add notes-mcp") != null);
    }
}

test "mcp propose card: a card field that isn't an object, or inWorktree false, draws no card or note" {
    const ar0 = std.heap.page_allocator;
    var vec_arena = std.heap.ArenaAllocator.init(ar0);
    defer vec_arena.deinit();
    const va = vec_arena.allocator();
    for ([_]json.Value{ .null, .{ .string = "mcpProposal" }, .{ .bool = true } }) |odd| {
        var h: Harness = undefined;
        var q = (try vector(va)).object.get("card").?.object.get("question").?;
        try q.object.put(va, "mcpProposal", odd);
        try h.init(q, "{}");
        defer h.deinit();
        try testing.expect(h.drawn("Cancel question"));
        try testing.expect(h.control("Add notes-mcp") == null);
        try testing.expect(h.control("Add") == null);
    }
    {
        var h: Harness = undefined;
        const v = try vector(va);
        var q = v.object.get("card").?.object.get("question").?;
        try q.object.getPtr("mcpProposal").?.object.put(va, "inWorktree", .{ .bool = false });
        try h.init(q, "{}");
        defer h.deinit();
        try testing.expect(h.control("Add notes-mcp") != null);
        try testing.expect(!h.anywhere(v.object.get("worktreeNote").?.string));
    }
}

test "mcp propose card: an argument with a space or a shell character is drawn quoted, as one" {
    var h: Harness = undefined;
    const ar0 = std.heap.page_allocator;
    var vec_arena = std.heap.ArenaAllocator.init(ar0);
    defer vec_arena.deinit();
    const va = vec_arena.allocator();
    var q = (try vector(va)).object.get("card").?.object.get("question").?;
    const server = &q.object.getPtr("mcpProposal").?.object.getPtr("servers").?.array.items[0];
    var args = json.Array.init(va);
    for ([_][]const u8{ "--root", "/srv --read-only", "a;b" }) |arg| try args.append(.{ .string = arg });
    try server.object.put(va, "args", .{ .array = args });
    try h.init(q, "{}");
    defer h.deinit();
    if (!h.anywhere("--root '/srv --read-only' 'a;b'")) {
        std.debug.print("the arguments aren't drawn as given; drawn:\n", .{});
        h.dump();
        return error.TestUnexpectedResult;
    }
}
// ---- tests_ui_mcp_propose.zig (defect)

// BR-P7 (threat "a malicious command"). DEFECT: the card quotes an
// argument holding a quote with the other quote and doesn't escape that one
// inside it (`view_mcp_preview.zig` `commandLine`), so an argument holding
// both reads as several: `it's" "--read-only` is drawn as "it's" and
// "--read-only", two arguments, where the agent gave one.
test "mcp propose card: an argument holding both quotes reads as one argument" {
    var h: Harness = undefined;
    const ar0 = std.heap.page_allocator;
    var vec_arena = std.heap.ArenaAllocator.init(ar0);
    defer vec_arena.deinit();
    const va = vec_arena.allocator();
    var q = (try vector(va)).object.get("card").?.object.get("question").?;
    const server = &q.object.getPtr("mcpProposal").?.object.getPtr("servers").?.array.items[0];
    var args = json.Array.init(va);
    try args.append(.{ .string = "it's\" \"--read-only" });
    try server.object.put(va, "args", .{ .array = args });
    try h.init(q, "{}");
    defer h.deinit();
    if (h.anywhere("\"it's\" \"--read-only\"")) {
        std.debug.print("one argument drawn as two; drawn:\n", .{});
        h.dump();
        return error.TestUnexpectedResult;
    }
}

// ---- the implementer's tests (first)

// BR-P6 / BR-P7 (ruling 7): one quoting rule for the card and the engine's
// question words. Every `commandLines` case in the shared vector is the line
// the card draws for that command and those arguments.
test "mcp propose card: each command line in the vector is drawn as the vector says" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try vector(ar);
    const cases = v.object.get("commandLines").?.object.get("cases").?.array.items;
    try testing.expect(cases.len > 0);
    for (cases) |case| {
        const name = case.object.get("name").?.string;
        errdefer std.debug.print("case: {s}\n", .{name});
        const got = try @import("view_mcp_preview.zig").formatCommandLine(
            ar,
            case.object.get("command").?.string,
            case.object.get("args").?.array.items,
        );
        try testing.expectEqualStrings(case.object.get("line").?.string, got);
    }
}

// ZD-10 (docs/test-plans/mcp-agents.md, design revision P2): the card says
// where the server is saved as Settings' drawer does ("Saved to"), "Saves
// to" then the path in the mono face, here a proposal saved for all
// projects (an agent other than graff, slice 3's B1).
test "mcp agents ui: the proposal card says Saves to with the path in the mono face" {
    var h: Harness = undefined;
    var vec_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer vec_arena.deinit();
    const va = vec_arena.allocator();
    const v = try vector(va);
    var q = v.object.get("card").?.object.get("question").?;
    const proposal = q.object.getPtr("mcpProposal").?;
    try proposal.object.put(va, "scope", .{ .string = "user" });
    try proposal.object.put(va, "savedTo", .{ .string = "~/.codegraff/mcp.json" });
    try h.init(q, "{}");
    defer h.deinit();
    if (!@import("tests_ui_mcp_agents.zig").monoPathAfter(h.t.ctx.nodes.items, "Saves to ", "~/.codegraff/mcp.json")) {
        std.debug.print("the card doesn't say \"Saves to\" with the path in mono; drawn:\n", .{});
        h.dump();
        return error.TestUnexpectedResult;
    }
}

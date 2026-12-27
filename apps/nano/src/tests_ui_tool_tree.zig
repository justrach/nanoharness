//! Focused current-desktop task-tree/tool-access regressions. Synthetic
//! wire data only. Orchestrator imports this module from tests.zig.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

test {
    _ = @import("tool_rows.zig");
    _ = @import("tool_ui_state.zig");
    _ = @import("tool_access.zig");
    _ = @import("tool_access_cache.zig");
}

pub const fixture =
    \\{"reset":[{"id":"prompt","role":"user","parts":[{"id":"text","kind":"text","text":"Check the synthetic parser"}]},
    \\{"id":"reply","role":"assistant","status":"complete","durationMs":2000,"parts":[
    \\ {"id":"tests","kind":"tool","call":{"kind":"exec","command":"zig build test"},"resolved":true,"output":"48 passed; 0 failed"},
    \\ {"id":"probe","kind":"tool","call":{"kind":"exec","command":"zig build check"},"resolved":true,"isError":true,"output":"1 failed"},
    \\ {"id":"search","kind":"tool","call":{"kind":"search","pattern":"parse","path":"src"},"resolved":true,"output":"src/parser.zig:3:parse\nsrc/lexer.zig:8:parse"},
    \\ {"id":"glob","kind":"tool","call":{"kind":"glob","pattern":"src/*.zig"},"resolved":true,"output":"src/parser.zig\nsrc/lexer.zig"},
    \\ {"id":"read","kind":"tool","call":{"kind":"readFile","path":"src/parser.zig"},"resolved":true,"output":"fn parse() void {}"},
    \\ {"id":"edit","kind":"tool","call":{"kind":"editFile","path":"src/parser.zig"},"resolved":true,"diffStats":[{"path":"src/parser.zig","additions":8,"deletions":3}]},
    \\ {"id":"answer","kind":"text","text":"The synthetic parser is ready."}]}]}
;

const summary = "Ran 2 commands · edited 1 file · read 1 file · searched 2 times · 1 failed";

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        try h.initWith(fixture, 1440, 1000, @import("view.zig").view);
    }

    // Draw the real panel alone so the transcript can't satisfy an assertion.
    fn panel(h: *Harness, doc: []const u8, width: f32, height: f32) !void {
        try h.initWith(doc, width, height, drawPanel);
        @import("view_tool_access.zig").open(&h.a, "synthetic");
        h.t.settle(1);
    }

    fn drawPanel(a: *App, c: *ui.Context) void {
        const theme = @import("theme.zig");
        c.theme = theme.ui(true);
        const root = ui.div(c).column().sizeFull();
        defer root.end();
        @import("view_tool_access.zig").draw(c, a, theme.colors(true));
    }

    fn initWith(h: *Harness, doc: []const u8, width: f32, height: f32, comptime draw: fn (*App, *ui.Context) void) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.settings.set(.transcript_compact_mode, false);
        var chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic","deviceId":"synthetic-device","title":"Synthetic parser","cwd":"/synthetic","archived":false,"config":{"harness":"graff","model":"synthetic-model"}}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.a.openChat("synthetic", null);
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, doc, .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
        try h.t.init(testing.allocator, .init(&h.a, draw), .{ .width = width, .height = height, .dark = true });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn click(h: *Harness, text: []const u8) !void {
        try h.t.clickText(text);
        h.t.settle(1);
    }
};

fn snap(h: *Harness, name: []const u8) void {
    const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
    var buf: [1024]u8 = undefined;
    const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
    h.t.screenshot(path) catch {};
}

test "retention 309 header-only invocation has no duplicate expandable body" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const doc = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[{"id":"brief","kind":"tool","call":{"kind":"exec","command":"echo synthetic"},"resolved":true}]}]}
    , .{});
    defer doc.deinit();
    try h.a.transcript.apply(doc.value);
    h.t.settle(1);
    try h.click("Ran 1 command");
    try testing.expect(h.t.hasText("echo synthetic"));
    try h.click("Ran");
    snap(&h, "retention-309-header-only");
    try testing.expect(!h.t.containsText("\"command\""));
    try testing.expect(!h.a.view.groupOpen("detail/synthetic/reply/brief", false));
    // A successful command remains available inline with its original invocation.
    try h.click("Tool access");
    try testing.expect(h.t.hasText("No changes, failures or blocked actions."));
    try testing.expect(h.t.containsText("echo synthetic"));
    const preserved = h.a.transcript.entries.items[0].parts.items[0].invocation;
    try testing.expect(std.mem.indexOf(u8, preserved, "\"command\"") != null);
    try testing.expect(std.mem.indexOf(u8, preserved, "echo synthetic") != null);
    snap(&h, "retention-309-tool-access-empty");
}

test "retention 309 a clipped header retains its invocation until the pane has room" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const doc = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[{"id":"brief","kind":"tool","call":{"kind":"exec","command":"echo synthetic"},"resolved":true}]}]}
    , .{});
    defer doc.deinit();
    try h.a.transcript.apply(doc.value);
    h.t.settle(1);
    try h.click("Ran 1 command");
    h.t.resize(360, 1000);
    h.t.settle(1);
    try h.click("Ran");
    // Opened, the whole command stands under the header that cut it, as it
    // was run and not as the call's JSON.
    try testing.expect(h.t.hasText("echo synthetic"));
    try testing.expect(!h.t.containsText("\"command\""));
    h.t.resize(1440, 1000);
    h.t.settle(1);
    try testing.expect(!h.t.containsText("\"command\""));
}

test "retention 309 useful bodies preserve long and multiline arguments sidecars and literal output" {
    const docs = [_][]const u8{
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[{"id":"body","kind":"tool","call":{"kind":"exec","command":"echo synthetic\nsecond line"},"resolved":true}]}]}
        ,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[{"id":"body","kind":"tool","call":{"kind":"exec","command":"echo synthetic arguments with enough detail to overflow a short command header while remaining useful in its original invocation body for inspection"},"resolved":true}]}]}
        ,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[{"id":"body","kind":"tool","call":{"kind":"exec","command":"echo synthetic"},"resolved":true,"output":"<script>synthetic()</script> https://example.invalid/synthetic"}]}]}
        ,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[{"id":"body","kind":"tool","call":{"kind":"exec","command":"echo synthetic"},"resolved":true,"outputRef":"synthetic-sidecar"}]}]}
        ,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[{"id":"body","kind":"tool","call":{"kind":"exec","command":"echo https://example.invalid/synthetic"},"resolved":true}]}]}
        ,
    };
    for (docs, 0..) |doc, i| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, doc, .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
        h.t.settle(1);
        try h.click("Ran 1 command");
        try h.click("Ran");
        try testing.expect(!h.t.containsText("\"command\""));
        if (i == 0) try testing.expect(h.t.hasText("echo synthetic\nsecond line"));
        if (i == 1) try testing.expect(h.t.containsText("in its original invocation body for inspection"));
        try testing.expect(h.a.view.groupOpen("detail/synthetic/reply/body", false));
        if (i == 2) {
            // Text stays native, including HTML-looking text. URL spans retain
            // their existing browser routing rather than executing any markup.
            try testing.expect(h.t.containsText("<script>synthetic()</script>"));
            var linked = false;
            for (h.t.ctx.nodes.items) |node| switch (node.content) {
                .text => |text| if (std.mem.indexOf(u8, text.str, "https://example.invalid/synthetic") != null and text.spans.len > 0) {
                    for (text.spans) |span| if (span.underline) {
                        linked = true;
                    };
                },
                else => {},
            };
            try testing.expect(linked);
        }
        if (i == 3) try testing.expect(h.t.hasText("Show full output"));
    }
}

fn textRect(t: *ui.Tester, text: []const u8) !ui.Rect {
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |value| if (std.mem.eql(u8, value.str, text)) return n.rect,
        else => {},
    };
    return error.TextMissing;
}

test "expanded tree is newest first and appending preserves detail identity and controls" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const initial = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[
        \\ {"id":"older","kind":"tool","call":{"kind":"exec","command":"echo older"},"resolved":true,"output":"older detail"},
        \\ {"id":"thought","kind":"reasoning","text":"Synthetic reasoning"},
        \\ {"id":"recent","kind":"tool","call":{"kind":"exec","command":"echo recent"},"resolved":true,"output":"recent detail"}]}]}
    , .{});
    defer initial.deinit();
    try h.a.transcript.apply(initial.value);
    h.t.settle(1);
    try h.click("Thought process · ran 2 commands");
    const recent = try textRect(&h.t, "echo recent");
    const thought = try textRect(&h.t, "Thought process");
    const older = try textRect(&h.t, "echo older");
    try testing.expect(recent.y < thought.y and thought.y < older.y);
    h.t.click(recent.x + 4, recent.y + recent.h / 2);
    h.t.settle(1);
    try testing.expect(h.t.hasText("recent detail"));
    try testing.expect(!h.t.hasText("older detail"));
    var recent_id: ?u64 = null;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |text| if (std.mem.eql(u8, text.str, "echo recent")) {
            recent_id = node.id;
        },
        else => {},
    };
    try testing.expect(recent_id != null);

    const appended = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"upsert":[{"after":null,"entry":{"id":"reply","role":"assistant","status":"streaming","parts":[
        \\ {"id":"older","kind":"tool","call":{"kind":"exec","command":"echo older"},"resolved":true,"output":"older detail"},
        \\ {"id":"thought","kind":"reasoning","text":"Synthetic reasoning"},
        \\ {"id":"recent","kind":"tool","call":{"kind":"exec","command":"echo recent"},"resolved":true,"output":"recent detail"},
        \\ {"id":"newest","kind":"tool","call":{"kind":"exec","command":"echo newest\nsecond line"}}]}}]}
    , .{});
    defer appended.deinit();
    try h.a.transcript.apply(appended.value);
    h.t.frame();
    // A new top row uses the first displayed reveal slot, not its old
    // chronological index. Existing part-keyed controls retain their state.
    const motion = h.a.view.tool_ui.rows.get(@import("tool_ui_state.zig").key("synthetic", "reply", "newest")).?;
    try testing.expectApproxEqAbs(@as(f64, 0.090), motion.reveal.? - motion.started.?, 0.0001);
    h.t.settle(1);
    const newest = try textRect(&h.t, "echo newest second line");
    const shifted = try textRect(&h.t, "echo recent");
    try testing.expect(newest.y < shifted.y);
    try testing.expect(shifted.y < (try textRect(&h.t, "Thought process")).y);
    try testing.expect((try textRect(&h.t, "Thought process")).y < (try textRect(&h.t, "echo older")).y);
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |text| if (std.mem.eql(u8, text.str, "echo recent")) {
            try testing.expectEqual(recent_id.?, node.id);
        },
        else => {},
    };
    try testing.expect(h.a.view.groupOpen("detail/synthetic/reply/recent", false));
    try testing.expect(!h.a.view.groupOpen("detail/synthetic/reply/newest", false));
    try testing.expect(h.t.hasText("recent detail"));
    h.t.click(shifted.x + 4, shifted.y + shifted.h / 2);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("recent detail"));
    try h.click("echo newest second line");
    try testing.expect(h.a.view.groupOpen("detail/synthetic/reply/newest", false));
    try testing.expect(h.t.containsText("second line"));
    try testing.expect(h.t.hasText("Tool access"));
    const parts = h.a.transcript.entries.items[0].parts.items;
    for ([_][]const u8{ "older", "thought", "recent", "newest" }, parts) |id, part| {
        try testing.expectEqualStrings(id, part.id);
    }
}

test "expanded tree results live beside the command, not in a duplicate list" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.click(summary);
    try testing.expect(h.t.hasText("48 passed"));
    try testing.expect(!h.t.hasText("1 failed"));
    try testing.expect(h.t.hasText("2 matches"));
    try testing.expect(h.t.hasText("2 files"));
    try testing.expect(h.t.hasText("+8"));
    try testing.expect(h.t.hasText("−3"));
    try testing.expect(h.t.hasText("Tool access"));
    // The turn's changes are one line in the transcript, under the answer,
    // never a card floating over the composer (the retired cue).
    const review = h.t.findText("Review") orelse return error.TurnChangesLineMissing;
    const answer = h.t.findText("The synthetic parser is ready.") orelse return error.AnswerMissing;
    const composer = h.a.view.composer_anchor orelse return error.ComposerMissing;
    try testing.expect(review.y > answer.y + answer.h);
    try testing.expect(review.y + review.h < composer.y);
    try testing.expect(h.t.hasText("1 file changed"));
    var reviews: usize = 0;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |text| if (std.mem.eql(u8, text.str, "Review")) {
            reviews += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), reviews);
    const command = try textRect(&h.t, "zig build test");
    const result = try textRect(&h.t, "48 passed");
    try testing.expect(@abs((command.y + command.h / 2) - (result.y + result.h / 2)) < 5);
    try testing.expect(result.x > command.x + command.w);
    h.t.click(command.x + 4, command.y + command.h / 2);
    h.t.settle(1);
    try testing.expect(h.t.containsText("48 passed; 0 failed"));
    try h.click(summary);
    try testing.expect(!h.t.hasText("48 passed"));
    try testing.expect(!h.t.hasText("Tool access"));
}

test "the passed result is a soft success tint behind same-hue words, not a solid fill" {
    const theme = @import("theme.zig");
    const kit = @import("view_kit.zig");
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    // Codegraff Dark, the appearance whose solid pill shouted.
    h.a.dark = true;
    try h.click(summary);
    const k = theme.colors(true);
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |value| if (std.mem.eql(u8, value.str, "48 passed")) {
            const ink = value.style.color orelse return error.MissingTextColor;
            const fill = h.t.ctx.nodes.items[node.parent].style.background orelse return error.MissingPillFill;
            // DESIGN.md "Status and tag chips": never a solid saturated fill.
            try testing.expect(fill.a < 1);
            try testing.expectEqual(kit.chipColors(k, .success).fill, fill);
            try testing.expectEqual(kit.chipColors(k, .success).ink, ink);
            break;
        },
        else => {},
    } else return error.TextMissing;
    // Legible on the chip as the row lays it over the content plane, in
    // both Codegraff appearances.
    for ([_]bool{ false, true }) |dark| {
        const kk = theme.colors(dark);
        const tone = kit.chipColors(kk, .success);
        for ([_]ui.Color{ kk.background, kk.raised }) |ground| {
            const chip = @import("themes.zig").over(ground, tone.fill);
            try testing.expect(theme.contrast(tone.ink, chip) >= 4.5);
        }
    }
}

test "tool access summary opens from the footer and leaves the call history inline" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.click(summary);
    try h.click("Tool access");
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(@import("app_panels.zig").TabKind.tool_access, h.a.panels.activeTab().?.kind);
    try testing.expectEqualStrings("synthetic", h.a.panels.activeTab().?.path);
    try testing.expect(h.t.hasText("Files changed"));
    try testing.expect(h.t.hasText("Failed calls"));
    try testing.expect(!h.t.hasText("Blocked actions"));
    try testing.expect(!h.t.containsText("/5 tools"));
    try testing.expect(!h.t.hasText("Not used yet"));
    try testing.expect(h.t.hasText("zig build test"));
    try testing.expect(h.t.hasText("48 passed"));
    snap(&h, "tool-access-summary");
}

const outcomes =
    \\{"reset":[{"id":"earlier","role":"assistant","status":"complete","parts":[
    \\ {"id":"read","kind":"tool","call":{"kind":"readFile","path":"src/unchanged.zig"},"resolved":true},
    \\ {"id":"edit","kind":"tool","call":{"kind":"editFile","path":"src/parser.zig"},"resolved":true,"diffStats":[{"path":"src/parser.zig","additions":8,"deletions":3}]},
    \\ {"id":"fail","kind":"tool","call":{"kind":"exec","command":"zig build check"},"resolved":true,"isError":true,"output":"Missing fixture token"}]},
    \\{"id":"later","role":"assistant","status":"streaming","parts":[
    \\ {"id":"ok","kind":"tool","call":{"kind":"exec","command":"zig build test"},"resolved":true,"output":"48 passed"},
    \\ {"id":"patch","kind":"tool","call":{"kind":"applyPatch","path":"src/parser.zig"},"resolved":true,"diffStats":[{"path":"src/parser.zig","additions":4,"deletions":0},{"path":"src/lexer.zig","additions":2,"deletions":1}]},
    \\ {"id":"test","kind":"tool","call":{"kind":"editFile","path":"tests/parser.zig"},"resolved":true,"diffStats":[{"path":"tests/parser.zig","additions":1,"deletions":1}]},
    \\ {"id":"missing","kind":"tool","call":{"kind":"exec","command":"cat missing.txt"},"resolved":true,"isError":true,"output":"Missing input file"},
    \\ {"id":"empty","kind":"tool","call":{"kind":"exec","command":"grep needle sample.txt"},"resolved":true,"isError":true,"output":"[exit code 1]"},
    \\ {"id":"deny","kind":"tool","call":{"kind":"exec","command":"touch draft"},"resolved":true,"isError":true,"output":"user declined this tool call. Do not retry it."},
    \\ {"id":"pending","kind":"tool","call":{"kind":"editFile","path":"src/pending.zig"},"resolved":false}]}]}
;

fn oneRow(t: *ui.Tester, needle: []const u8) !ui.Rect {
    var found: ?ui.Rect = null;
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.indexOf(u8, tx.str, needle) != null) {
            if (found != null) return error.DuplicateRow;
            found = n.rect;
        },
        else => {},
    };
    return found orelse error.MissingRow;
}

fn clickRow(t: *ui.Tester, needle: []const u8) !void {
    const row = try oneRow(t, needle);
    t.click(row.x + row.w / 2, row.y + row.h / 2);
    t.settle(1);
}

test "tool access summary groups unique paths, failed calls and denials across turns" {
    var h: Harness = undefined;
    try h.panel(outcomes, 500, 760);
    defer h.deinit();
    const t = &h.t;
    const files = try textRect(t, "Files changed");
    const failures = try textRect(t, "Failed calls");
    const blocked = try textRect(t, "Blocked actions");
    // Two edits to src/parser.zig and a different tests/parser.zig.
    var parsers: usize = 0;
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.indexOf(u8, tx.str, "parser.zig") != null) {
            try testing.expect(n.rect.y > files.y and n.rect.y < failures.y);
            parsers += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 2), parsers);
    const lexer = try oneRow(t, "lexer.zig");
    try testing.expect(lexer.y > files.y and lexer.y < failures.y);
    for ([_][]const u8{ "zig build check", "cat missing.txt" }) |command| {
        const row = try oneRow(t, command);
        try testing.expect(row.y > failures.y and row.y < blocked.y);
    }
    try testing.expect((try oneRow(t, "touch draft")).y > blocked.y);
    for ([_][]const u8{ "unchanged.zig", "pending.zig", "zig build test", "grep needle", "Not used yet" }) |noise|
        try testing.expect(!t.containsText(noise));
    try clickRow(t, "lexer.zig");
    try testing.expect(t.containsText("src/lexer.zig"));
}

test "tool access summary expands the selected diagnostic in place and collapses again" {
    var h: Harness = undefined;
    try h.panel(outcomes, 500, 760);
    defer h.deinit();
    const t = &h.t;
    try testing.expect(!t.containsText("Missing fixture token"));
    try clickRow(t, "zig build check");
    try testing.expect(t.containsText("Missing fixture token"));
    try testing.expect(!t.containsText("Missing input file"));
    try testing.expect(t.hasText("Files changed") and t.hasText("Blocked actions"));
    try testing.expect(!t.hasText("Replay") and !t.hasText("Edit input"));
    try clickRow(t, "zig build check");
    try testing.expect(!t.containsText("Missing fixture token"));
    try clickRow(t, "touch draft");
    try testing.expect(t.containsText("user declined this tool call"));
}

test "tool access summary tabs through changed files, failures and denials with Enter and Space" {
    var h: Harness = undefined;
    try h.panel(
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[
        \\ {"id":"write","kind":"tool","call":{"kind":"writeFile","path":"src/記録.zig"},"resolved":true},
        \\ {"id":"fail","kind":"tool","call":{"kind":"exec","command":"make check"},"resolved":true,"isError":true,"output":"Fixture missing"},
        \\ {"id":"deny","kind":"tool","call":{"kind":"editFile","path":"src/ملف.zig"},"resolved":true,"isError":true,"output":"user declined this tool call"}]}]}
    , 300, 600);
    defer h.deinit();
    for ([_][]const u8{ "src/記録.zig", "Fixture missing", "user declined this tool call" }) |detail| {
        try testing.expect(!h.t.hasText(detail));
        h.t.key(.tab);
        try testing.expect(h.t.ctx.focus != 0);
        h.t.key(.enter);
        h.t.settle(1);
        try testing.expect(h.t.hasText(detail));
        h.t.typeText(" ");
        h.t.settle(1);
        try testing.expect(!h.t.hasText(detail));
    }
}

test "tool access summary separates repeated calls and bounds long Unicode diagnostics" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tr = @import("transcript.zig");
    var first: tr.Entry = .{ .id = @constCast("before"), .role = .assistant, .status = .complete };
    var next: tr.Entry = .{ .id = @constCast("after"), .role = .assistant, .status = .streaming };
    // A four-byte character straddles the diagnostic excerpt boundary.
    const prefix: [4095]u8 = @splat('x');
    const message = prefix ++ "🧪" ++ @as([16000]u8, @splat('y'));
    var part: tr.Part = .{ .id = @constCast("repeat"), .kind = .tool, .tool = .exec, .is_error = true, .resolved = true, .output = @constCast(message) };
    try part.text.appendSlice(a, "cat ملف.txt");
    try first.parts.append(a, part);
    part.output = @constCast(" \t\n");
    try next.parts.append(a, part);
    try next.parts.append(a, .{ .id = @constCast("pending"), .kind = .tool, .tool = .writeFile, .path = @constCast("later.zig") });
    const result = try @import("tool_access.zig").snapshot(a, "synthetic", "graff", &.{ first, next });
    try testing.expectEqual(0, result.files.len);
    const rows = result.failures.rows.items;
    try testing.expectEqual(2, rows.len);
    try testing.expect(rows[0].id != rows[1].id);
    try testing.expectEqualStrings("cat ملف.txt", rows[0].label);
    try testing.expectEqualStrings("No diagnostic was recorded.", rows[0].output);
    try testing.expectEqualStrings(prefix ++ "…", rows[1].output);
}

test "tool access summary scrolls vertically in a narrow panel" {
    var h: Harness = undefined;
    try h.panel(outcomes, 300, 190);
    defer h.deinit();
    const t = &h.t;
    const first = try textRect(t, "Files changed");
    try testing.expect(first.y >= 0 and first.y + first.h <= 190);
    if (t.findText("touch draft")) |last| try testing.expect(last.y + last.h > 190);
    t.scroll(150, 144, -1000);
    t.settle(1);
    const last = try oneRow(t, "touch draft");
    try testing.expect(last.y >= 0 and last.y + last.h <= 190);
    try testing.expect(last.x >= 0 and last.x + last.w <= 300);
    try clickRow(t, "touch draft");
    try testing.expect(t.containsText("user declined this tool call"));
    t.settle(4);
    const diagnostic = try oneRow(t, "user declined this tool call");
    try testing.expect(diagnostic.y >= 0 and diagnostic.y + diagnostic.h <= 190);
    // After revealing the result once, wheel input belongs to the reader.
    t.scroll(150, 144, 1000);
    t.settle(4);
    try testing.expect((try textRect(t, "Files changed")).y >= 0);
}

test "tool access summary has a quiet empty state when there is nothing to review" {
    var h: Harness = undefined;
    try h.panel(
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[
        \\ {"id":"ok","kind":"tool","call":{"kind":"exec","command":"echo ready"},"resolved":true,"output":"ready"},
        \\ {"id":"grep","kind":"tool","call":{"kind":"exec","command":"rg missing"},"resolved":true,"isError":true,"output":"[exit code 1]"}]}]}
    , 500, 760);
    defer h.deinit();
    try testing.expect(h.t.hasText("No changes, failures or blocked actions."));
    for ([_][]const u8{ "Files changed", "Failed calls", "Blocked actions", "echo ready", "rg missing", "Not used yet", "/5 tools" }) |noise|
        try testing.expect(!h.t.containsText(noise));
}

test "a subagent tab shows its own boundary instead of borrowing the chat summary" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.a.transcript.entries.items[1].parts.append(h.a.gpa, .{
        .id = try h.a.gpa.dupe(u8, "synthetic-child"),
        .kind = .tool,
        .agent = true,
        .chip = "Agent",
        .subagent_title = try h.a.gpa.dupe(u8, "Synthetic worker"),
        .subagent_status = .running,
        .invocation = try h.a.gpa.dupe(u8, "{\"kind\":\"unknown\",\"name\":\"Agent: Synthetic worker\",\"input\":{\"model\":\"synthetic-child-model\"}}"),
    });
    h.t.settle(1);
    try h.click(summary);
    try h.click("Tool access");
    var tab: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |text| if (std.mem.eql(u8, text.str, "Synthetic worker") and (tab == null or node.rect.y < tab.?.y)) {
            tab = node.rect;
        },
        else => {},
    };
    const target = tab orelse return error.SubagentTabMissing;
    h.t.click(target.x + target.w / 2, target.y + target.h / 2);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), h.a.view.tool_ui.selected_agent);
    try testing.expect(h.t.containsText("Its tool calls are in its own transcript. Open it from the chat."));
    try testing.expect(h.t.hasText("synthetic-child-model"));
    try testing.expect(!h.t.hasText("Files changed") and !h.t.hasText("Failed calls"));
}

test "opening an edit preserves its structured result and actual arguments" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.click(summary);
    try h.click("Edited");
    try testing.expect(h.t.hasText("src/parser.zig"));
    // The inline row shows its path and counts without raw JSON.
    try testing.expect(!h.t.containsText("editFile"));
    try testing.expect(h.t.hasText("+8"));
}

test "show failure opens and focuses the first failed command in reading order" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const doc = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[
        \\ {"id":"old","kind":"tool","call":{"kind":"exec","command":"cat older.txt"},"resolved":true,"isError":true,"output":"older failure"},
        \\ {"id":"cat","kind":"tool","call":{"kind":"exec","command":"cat missing.txt"},"resolved":true,"isError":true,"output":"cat: missing.txt: No such file or directory\n[exit code 1]"},
        \\ {"id":"grep","kind":"tool","call":{"kind":"exec","command":"grep beta sample.txt"},"resolved":true,"isError":true,"output":"[exit code 1]"},
        \\ {"id":"blocked","kind":"tool","call":{"kind":"exec","command":"touch file"},"resolved":true,"isError":true,"output":"user declined this tool call. Do not retry it."}]}]}
    , .{});
    defer doc.deinit();
    try h.a.transcript.apply(doc.value);
    h.t.settle(1);
    const label = "Ran 4 commands · 2 failed · 1 blocked · 1 no match";
    const output = "cat: missing.txt: No such file or directory";
    try testing.expect(h.t.hasText(label));
    try testing.expect(!h.t.hasText(output));
    snap(&h, "jump-summary");
    try h.click("Show failure");
    try testing.expect(h.t.hasText(output));
    try testing.expect(!h.t.hasText("older failure"));
    try testing.expect(h.t.hasText("Blocked") and h.t.hasText("No match"));
    try testing.expect(!h.a.view.groupOpen("detail/synthetic/reply/grep", false));
    try testing.expect(!h.a.view.groupOpen("detail/synthetic/reply/blocked", false));
    try testing.expect((try textRect(&h.t, "cat missing.txt")).y < (try textRect(&h.t, "cat older.txt")).y);
    snap(&h, "jump-output");

    // Collapse without losing the detail. Tab from the ordinary disclosure
    // to the shortcut. Reopening must not toggle the already-open row shut.
    try h.click(label);
    h.a.dark = false;
    h.t.resize(430, 760);
    h.t.settle(1);
    try testing.expect(h.t.containsText("2 failed"));
    snap(&h, "jump-narrow");
    const button = for (h.t.ctx.a11y_items.items) |a11y| {
        if (std.mem.eql(u8, a11y.label, "Show first failed command")) break h.t.ctx.node(a11y.node_index).*;
    } else return error.MissingFailureShortcut;
    try testing.expect(button.rect.w >= 32 and button.rect.x + button.rect.w <= 430);
    h.t.key(.tab);
    try testing.expectEqual(button.id, h.t.ctx.focus);
    h.t.key(.enter);
    h.t.settle(1);
    try testing.expect(h.t.hasText(output));
    h.t.key(.enter);
    h.t.settle(1);
    try testing.expect(!h.a.view.groupOpen("detail/synthetic/reply/cat", false));
    try testing.expect(h.t.hasText("Ran"));
}

test "show failure scrolls a tall card to the command and its output" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const parts = &h.a.transcript.entries.items[1].parts;
    for (0..24) |i| try parts.insert(h.a.gpa, 0, .{
        .id = try std.fmt.allocPrint(h.a.gpa, "earlier-{d}", .{i}),
        .kind = .tool,
        .tool = .exec,
        .resolved = true,
    });
    h.a.dark = true;
    h.t.resize(1100, 640);
    h.t.settle(1);
    try h.click("Show failure");
    const command = try textRect(&h.t, "zig build check");
    const output = try textRect(&h.t, "1 failed");
    const composer = h.a.view.composer_anchor orelse return error.ComposerMissing;
    try testing.expect(command.y > 48 and output.y > command.y and output.y + output.h < composer.y);
    snap(&h, "jump-scrolled");
}

test "show failure leaves blocked and no-match groups alone" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const doc = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[
        \\ {"id":"grep","kind":"tool","call":{"kind":"exec","command":"rg beta"},"resolved":true,"isError":true,"output":"[exit code 1]"},
        \\ {"id":"blocked","kind":"tool","call":{"kind":"exec","command":"touch file"},"resolved":true,"isError":true,"output":"user declined this tool call. Do not retry it."}]}]}
    , .{});
    defer doc.deinit();
    try h.a.transcript.apply(doc.value);
    h.t.settle(1);
    for (h.t.ctx.a11y_items.items) |a11y| try testing.expect(!std.mem.eql(u8, a11y.label, "Show first failed command"));
    try h.click("Ran 2 commands · 1 blocked · 1 no match");
    try testing.expect(h.t.hasText("Blocked") and h.t.hasText("No match"));
}

test "desktop issues failed tool says Failed in the danger colour and keeps expandable error details" {
    // Amended for the activity card (docs/test-plans/activity-card.md):
    // colour only where it carries status, so the verb stays muted and the
    // row's status word, "Failed", is the danger colour. The appearance is
    // pinned (second round): it used to follow the system's.
    for ([_]bool{ true, false }) |dark| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.a.dark = dark;
        h.t.settle(1);
        try h.click(summary);
        try testing.expect(!h.t.hasText("1 failed"));
        const command = try textRect(&h.t, "zig build check");
        const k = @import("theme.zig").colors(dark);
        var muted_verb = false;
        var red_word = false;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |text| if (@abs(node.rect.y - command.y) < 5) {
                if (std.mem.eql(u8, text.str, "Ran")) muted_verb = std.meta.eql(text.style.color, k.muted);
                if (std.mem.eql(u8, text.str, "Failed") and node.rect.x > command.x) red_word = std.meta.eql(text.style.color, k.danger);
            },
            else => {},
        };
        try testing.expect(muted_verb);
        try testing.expect(red_word);
        h.t.click(command.x + 4, command.y + command.h / 2);
        h.t.settle(1);
        try testing.expect(h.t.containsText("1 failed"));
        try testing.expect(h.a.transcript.entries.items[1].parts.items[1].is_error);
    }
}

test "agent rows use task labels and leave room for descenders in narrow panes" {
    const Fixture = struct {
        a: App,
        dark: bool = true,
        fn view(f: *@This(), c: *ui.Context) void {
            const k = @import("theme.zig").colors(f.dark);
            const box = ui.div(c).column().sizeFull().bg(k.background).p(8);
            defer box.end();
            const entry = &f.a.transcript.entries.items[0];
            for (entry.parts.items, 0..) |*part, i| {
                @import("view_tool_tree.zig").row(c, &f.a, k, entry, part, i + 1 == entry.parts.items.len, "synthetic-parent");
            }
        }
    };
    @import("theme.zig").registerFonts();
    var f: Fixture = .{ .a = .init(testing.allocator, testing.io, 1) };
    defer f.a.deinit();
    f.a.offscreen = true;
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[
        \\ {"id":"spawn","kind":"tool","resolved":true,"subagentRef":"synthetic-child","subagentStatus":"running","call":{"kind":"unknown","name":"Agent: ## Context\nSynthetic background","input":{"description":"Check glyphs"}}},
        \\ {"id":"wait","kind":"tool","resolved":true,"isError":true,"call":{"kind":"unknown","name":"Wait for agent 7: ## Context","input":{"description":"Check glyphs"}}}]}]}
    , .{});
    defer parsed.deinit();
    try f.a.transcript.apply(parsed.value);
    for ([_]bool{ true, false }) |dark| {
        f.dark = dark;
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&f, Fixture.view), .{ .width = 300, .height = 110, .dark = dark });
        defer t.deinit();
        t.settle(0.2);
        if (dark) if (std.c.getenv("NANO_AGENT_ROWS_SNAPSHOT")) |path| try t.screenshot(std.mem.span(path));
        try testing.expect(!t.containsText("## Context"));
        try testing.expect(t.hasText("Check glyphs"));
        for (t.ctx.nodes.items) |node| switch (node.content) {
            .text => |text| {
                // Room for descenders: a line box of at least 1.3 em, never
                // clipped (amended from a fixed 20 pt for the card's 13 pt verbs).
                if (std.mem.eql(u8, text.str, "Agent") or std.mem.eql(u8, text.str, "Waiting on") or
                    std.mem.eql(u8, text.str, "Ran subagent") or std.mem.eql(u8, text.str, "Running subagent"))
                {
                    try testing.expect(text.style.line_height >= text.style.size * 1.3);
                    try testing.expect(node.rect.h >= text.style.line_height - 0.5);
                }
            },
            else => {},
        };
        t.resize(240, 110);
        t.settle(0.2);
        try testing.expect(!t.containsText("## Context"));
        try testing.expect(t.hasText("Waiting on"));
        var elided = false;
        for (t.ctx.nodes.items) |node| switch (node.content) {
            .text => |text| if (std.mem.endsWith(u8, text.str, "…")) {
                elided = true;
            },
            else => {},
        };
        try testing.expect(elided);
    }
}

test "a newly mounted agent title settles to its actual available width" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"wide-answer","role":"assistant","status":"complete","parts":[
        \\ {"id":"wide-worker","kind":"tool","resolved":true,"subagentRef":"synthetic-wide-child","subagentStatus":"done","call":{"kind":"mcp","server":"synthetic","tool":"Agent","input":{"description":"Review synthetic glyph clipping"}}}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Review synthetic glyph clipping"));
}

test "narrow split tool tree shows target filenames and commands instead of anonymous verbs" {
    const Fixture = struct {
        a: App,
        fn view(f: *@This(), c: *ui.Context) void {
            f.a.view.chrome.width = c.size.w;
            f.a.view.chrome.chat_width = c.size.w;
            const k = @import("theme.zig").colors(true);
            const box = ui.div(c).column().sizeFull().bg(k.background).px(16).py(10);
            defer box.end();
            const entry = &f.a.transcript.entries.items[0];
            @import("view_tool_tree.zig").group(c, &f.a, k, entry, entry.parts.items, false, "synthetic-parent");
        }
    };
    @import("theme.zig").registerFonts();
    var f: Fixture = .{ .a = .init(testing.allocator, testing.io, 1) };
    defer f.a.deinit();
    f.a.offscreen = true;
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[
        \\ {"id":"r1","kind":"tool","call":{"kind":"readFile","path":"src/view_diffs.zig"},"resolved":true,"output":"fn diff() void {}"},
        \\ {"id":"r2","kind":"tool","call":{"kind":"readFile","path":"src/view_composer.zig"},"resolved":true,"output":"fn pill() void {}"},
        \\ {"id":"e1","kind":"tool","call":{"kind":"exec","command":"zig build test"},"resolved":true,"output":"12 passed"},
        \\ {"id":"e2","kind":"tool","call":{"kind":"exec","command":"git status --short"},"resolved":true,"output":"M src/view_diffs.zig"},
        \\ {"id":"ed","kind":"tool","call":{"kind":"editFile","path":"src/view_tool_tree.zig"},"resolved":true,"diffStats":[{"path":"src/view_tool_tree.zig","additions":8,"deletions":3}]}]}]}
    , .{});
    defer parsed.deinit();
    try f.a.transcript.apply(parsed.value);
    f.a.view.toggleGroup(f.a.gpa, "synthetic-parent/reply/r1", false);

    for ([_]f32{ 160, 190, 240, 320 }) |w| {
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&f, Fixture.view), .{ .width = w, .height = 340, .scale = 2, .dark = true });
        defer t.deinit();
        t.settle(1.2);
        if (w == 160) if (std.c.getenv("NANO_NARROW_SNAP_DIR")) |dir| {
            var buf: [1024]u8 = undefined;
            const path = try std.fmt.bufPrint(&buf, "{s}/narrow-tool-tree.png", .{std.mem.span(dir)});
            try t.screenshot(path);
        };
        if (w == 240) {
            const file = try textRect(&t, "view_diffs.zig");
            for (t.ctx.nodes.items) |node| switch (node.content) {
                .text => |tx| if (std.mem.eql(u8, tx.str, "view_diffs.zig")) {
                    const badge = t.ctx.node(node.parent).rect;
                    try testing.expect(file.x + file.w <= badge.x + badge.w + 0.5);
                },
                else => {},
            };
            try testing.expect(t.hasText("5 tool calls"));
        }
        // Amended for the activity card's one-line rows: every row keeps
        // the start of its object at any width (a cut, never a wrap); at
        // 320 pt the first seven characters show.
        const targets = [_][]const u8{ "view_diffs.zig", "view_composer.zig", "zig build test", "git status --short", "view_tool_tree.zig" };
        for (targets) |target| {
            const head = target[0..if (w >= 320) 7 else 3];
            var need: usize = 0;
            for (targets) |other| need += @intFromBool(std.mem.startsWith(u8, other, head));
            var shown: usize = 0;
            for (t.ctx.nodes.items) |node| switch (node.content) {
                .text => |tx| if (std.mem.startsWith(u8, tx.str, head) and node.rect.w >= 20) {
                    shown += 1;
                },
                else => {},
            };
            if (shown < need) return error.MissingNarrowToolTarget;
        }
    }
}

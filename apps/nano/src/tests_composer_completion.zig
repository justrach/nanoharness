//! Synthetic production composer/editor + real JSON mux boundary. Never a provider run.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        try h.initTheme(true);
    }
    fn initTheme(h: *Harness, dark: bool) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = dark;
        h.a.offscreen = true;
        var chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[ {"id":"completion-chat","deviceId":"local","title":"Synthetic completion","config":{"harness":"mock"},"cwd":"/synthetic/completion","archived":false} ]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.a.device_id = try testing.allocator.dupe(u8, "local");
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"ListCommands":[{"name":"goal","description":"Synthetic goal command"},{"name":"compact","description":"Compact the synthetic context"}],"ListSkills":[{"name":"review","path":"/synthetic/skills/review.md","description":"Synthetic review skill","enabled":true}],"QueueCommand":{"commandId":"synthetic-command"},"FocusChat":{},"Mutate":{}}
        , .{});
        h.a.engine.state = .connected;
        h.a.openChat("completion-chat", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = dark });
        h.t.settle(2);
    }
    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }
    fn draw(h: *Harness) void {
        _ = h.a.engine.pump();
        // The fixture has no NSWindow for App.redraw; request the same rebuild
        // the native window would receive after a catalog callback.
        h.t.ctx.changed = true;
        h.t.settle(2);
        _ = h.a.engine.pump();
        h.t.ctx.changed = true;
        h.t.settle(2);
    }
    fn draft(h: *Harness, text: []const u8, caret: usize) void {
        h.a.composer.set(text);
        h.a.composer.want_caret = caret;
        h.a.view.focus_composer = true;
        h.draw();
    }
};

test "completion slash menu inactive rows retain the theme surface in both schemes" {
    var valid = true;
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.initTheme(dark);
        defer h.deinit();
        h.draft("/", 1);
        const menu = h.t.ctx.rects.get(h.a.completion.menu_id) orelse return error.MissingCompletionMenu;
        const colors = @import("theme.zig").colors(dark);
        var rows: usize = 0;
        var selected: usize = 0;
        for (h.t.ctx.nodes.items) |node| {
            const r = node.rect;
            if (node.style.radius != 7 or r.h != 46 or r.y < menu.y or r.y + r.h > menu.y + menu.h) continue;
            rows += 1;
            const active = std.meta.eql(node.style.background, colors.selected);
            selected += @intFromBool(active);
            valid = valid and (active or std.meta.eql(node.style.background, ui.Color.transparent));
        }
        try testing.expect(rows > 1);
        try testing.expectEqual(@as(usize, 1), selected);
        if (std.c.getenv("NANO_COMPLETION_UX_SNAP_DIR")) |path| {
            var buf: [1024]u8 = undefined;
            try h.t.screenshot(try std.fmt.bufPrint(&buf, "{s}/slash-{s}.png", .{ std.mem.span(path), if (dark) "dark" else "light" }));
        }
        _ = h.t.shortcut(.{ .key = ui.Shortcut.down });
        h.draw();
        try testing.expectEqual(@as(usize, 1), h.a.completion.active);
        _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
        h.draw();
        try testing.expect(!std.mem.eql(u8, "/", h.a.composer.text()));
    }
    try testing.expect(valid);
}

test "completion paints only explicitly accepted command chips across undo and redo" {
    const completion = @import("composer_completion.zig");
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.initTheme(dark);
        defer h.deinit();
        h.t.resize(490, 540);
        h.draft("Synthetic prompt\n/goal", "Synthetic prompt\n/goal".len);
        const plain = try completion.prompt(&h.a);
        if (plain) |value| testing.allocator.free(value);
        try testing.expect(plain == null);
        try expectCommandChip(&h, dark, false);
        try testing.expect(h.t.hasText("Synthetic goal command"));
        _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
        h.draw();
        try testing.expect(std.mem.startsWith(u8, h.a.composer.text(), "Synthetic prompt\n/goal"));
        const invocation = (try completion.prompt(&h.a)) orelse return error.MissingSelectedCommand;
        defer testing.allocator.free(invocation);
        try testing.expect(std.mem.indexOf(u8, invocation, "harness-invoke:") != null);
        if (std.c.getenv("NANO_COMPLETION_CHIP_SNAP_DIR")) |path| {
            var buf: [1024]u8 = undefined;
            try h.t.screenshot(try std.fmt.bufPrint(&buf, "{s}/accepted-{s}.png", .{ std.mem.span(path), if (dark) "dark" else "light" }));
        }
        try expectCommandChip(&h, dark, true);

        _ = h.t.shortcut(.{ .key = 'z', .cmd = true });
        h.draw();
        try expectCommandChip(&h, dark, false);
        _ = h.t.shortcut(.{ .key = 'z', .cmd = true, .shift = true });
        h.draw();
        try expectCommandChip(&h, dark, true);

        const command_start = "Synthetic prompt\n".len;
        const command_end = h.a.composer.text().len;
        h.t.textOps(&.{
            .{ .select = .{ .anchor = command_start, .caret = command_end } },
            .{ .insert = "/goal " },
        });
        h.draw();
        const pasted = try completion.prompt(&h.a);
        if (pasted) |value| testing.allocator.free(value);
        try testing.expect(pasted == null);
        try expectCommandChip(&h, dark, false);
    }
}

fn expectCommandChip(h: *Harness, dark: bool, expected: bool) !void {
    const field = h.t.ctx.rects.get(h.a.view.composer_id) orelse return error.MissingComposerField;
    const accent_wash = @import("theme.zig").colors(dark).accent_wash;
    var chips: usize = 0;
    var chip: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (node.style.radius != 6 or !std.meta.eql(node.style.background, accent_wash)) continue;
        if (r.x < field.x or r.x + r.w > field.x + field.w or r.y < field.y or r.y + r.h > field.y + field.h) continue;
        chips += 1;
        chip = r;
    }
    try testing.expectEqual(@as(usize, @intFromBool(expected)), chips);
    if (chip) |r| {
        try testing.expect(r.y >= field.y + 20);
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text or !std.mem.eql(u8, node.content.text.str, "/goal")) continue;
            if (node.rect.y < field.y or node.rect.y >= field.y + field.h) continue;
            const width = h.t.ctx.text.width("/goal", node.content.text.style);
            // The wash must surround the label, especially at a line start.
            try testing.expect(node.rect.x - r.x >= 5.5);
            try testing.expect(r.x + r.w - (node.rect.x + width) >= 5.5);
            try testing.expect(r.h >= 21 and r.h <= 22.75);
            return;
        }
        return error.MissingCommandLabel;
    }
}

test "completion restores original issue575 Tab path without deleting adjacent prompt" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.draft("/goalprompt text remains", 5);
    try testing.expect(h.t.hasText("Synthetic goal command"));
    if (std.c.getenv("NANO_COMPLETION_SNAP")) |path| try h.t.screenshot(std.mem.span(path));
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    try testing.expectEqualStrings("/goal prompt text remains", h.a.composer.text());
    _ = h.t.shortcut(.{ .key = 'z', .cmd = true });
    h.draw();
    try testing.expectEqualStrings("/goalprompt text remains", h.a.composer.text());
    _ = h.t.shortcut(.{ .key = 'z', .cmd = true, .shift = true });
    h.draw();
    try testing.expectEqualStrings("/goal prompt text remains", h.a.composer.text());
    const restored = (try @import("composer_completion.zig").prompt(&h.a)) orelse return error.LostRedoSelection;
    defer testing.allocator.free(restored);
    try testing.expect(std.mem.indexOf(u8, restored, "harness-invoke:") != null);
}

fn lastPrompt(h: *Harness) !?[]u8 {
    var result: ?[]u8 = null;
    for (h.a.engine.sent.items) |frame| {
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        const v = parsed.value;
        if (!std.mem.eql(u8, v.object.get("method").?.string, "QueueCommand")) continue;
        const cmd = v.object.get("params").?.object.get("command").?;
        const request = cmd.object.get("request") orelse continue;
        const prompt = request.object.get("prompt") orelse continue;
        if (result) |old| testing.allocator.free(old);
        result = try testing.allocator.dupe(u8, prompt.string);
    }
    return result;
}

test "completion acceptance remains one lossless undo for drafts beyond toolkit snapshot capacity" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var suffix: [2400]u8 = undefined;
    @memset(&suffix, 'x');
    const before = try std.fmt.allocPrint(testing.allocator, "/goal{s}", .{suffix[0..]});
    defer testing.allocator.free(before);
    const after = try std.fmt.allocPrint(testing.allocator, "/goal {s}", .{suffix[0..]});
    defer testing.allocator.free(after);
    h.draft(before, 5);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    try testing.expectEqualStrings(after, h.a.composer.text());
    _ = h.t.shortcut(.{ .key = 'z', .cmd = true });
    h.draw();
    try testing.expectEqualStrings(before, h.a.composer.text());
    _ = h.t.shortcut(.{ .key = 'z', .cmd = true, .shift = true });
    h.draw();
    try testing.expectEqualStrings(after, h.a.composer.text());
    const encoded = (try @import("composer_completion.zig").prompt(&h.a)) orelse return error.LostLongRedoSelection;
    defer testing.allocator.free(encoded);
    try testing.expect(std.mem.indexOf(u8, encoded, "harness-invoke:") != null);
}

test "completion selected command reaches actual QueueCommand wire but pasted slash stays literal" {
    for ([_]bool{ false, true }) |accepted| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.draft("/goalprompt text remains", 5);
        if (accepted) {
            // Native AppKit command path, not only Tester shortcuts.
            h.t.textOps(&.{.{ .command = .insert_tab }});
            h.draw();
            try testing.expectEqualStrings("/goal prompt text remains", h.a.composer.text());
        }
        h.a.send();
        const wire = (try lastPrompt(&h)) orelse return error.NoQueueCommand;
        defer testing.allocator.free(wire);
        if (accepted) {
            try testing.expect(std.mem.indexOf(u8, wire, "harness-invoke:") != null);
            try testing.expect(std.mem.endsWith(u8, wire, " prompt text remains"));
        } else try testing.expectEqualStrings("/goalprompt text remains", wire);
    }
}

test "completion skill acceptance preserves suffix and exact catalog identity on wire" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.draft("$reviewprompt remains", 7);
    try testing.expect(h.t.hasText("Synthetic review skill"));
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    try testing.expectEqualStrings("$review prompt remains", h.a.composer.text());
    h.a.send();
    const wire = (try lastPrompt(&h)) orelse return error.NoQueueCommand;
    defer testing.allocator.free(wire);
    const expected = try @import("composer_completion.zig").canonical(testing.allocator, .{ .name = "review", .description = "", .path = "/synthetic/skills/review.md" });
    defer testing.allocator.free(expected);
    try testing.expect(std.mem.startsWith(u8, wire, expected));
    try testing.expect(std.mem.endsWith(u8, wire, " prompt remains"));
}

test "completion local model action removes only its trigger and never sends the remaining draft" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.draft("/modelprompt remains", 6);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    try testing.expectEqualStrings("prompt remains", h.a.composer.text());
    try testing.expect(h.a.picker != .none);
    try testing.expect(try lastPrompt(&h) == null);
}

test "completion mouse accepts while the text field blurs on press" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.draft("/goalprompt remains", 5);
    try h.t.clickText("Synthetic goal command");
    h.draw();
    try testing.expectEqualStrings("/goal prompt remains", h.a.composer.text());
}

test "completion identical plain paste replaces selected provenance without gaining intent" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.draft("/goalprompt remains", 5);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    const text = "/goal prompt remains";
    h.t.textOps(&.{ .{ .select = .{ .anchor = 0, .caret = text.len } }, .{ .insert = text } });
    h.draw();
    try testing.expectEqualStrings(text, h.a.composer.text());
    const encoded = try @import("composer_completion.zig").prompt(&h.a);
    defer if (encoded) |p| testing.allocator.free(p);
    try testing.expect(encoded == null);
}

test "completion accepted draft survives ordinary chat parking and restores only explicit sidecar" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.draft("/goalprompt remains", 5);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    h.a.select("other-synthetic-chat", null);
    h.draw();
    h.a.select("completion-chat", null);
    h.draw();
    try testing.expectEqualStrings("/goal prompt remains", h.a.composer.text());
    const encoded = (try @import("composer_completion.zig").prompt(&h.a)) orelse return error.LostParkedSelection;
    defer testing.allocator.free(encoded);
    try testing.expect(std.mem.indexOf(u8, encoded, "harness-invoke:") != null);
}

test "completion new canvas tab parking and first run retain accepted identity before selecting new chat" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.replaceCurrent(null);
    @import("app_agent.zig").setHarness(&h.a, "mock");
    h.draft("$reviewprompt remains", 7);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    h.a.newTab();
    h.draw();
    try testing.expectEqualStrings("", h.a.composer.text());
    h.a.showTab(0);
    h.draw();
    try testing.expectEqualStrings("$review prompt remains", h.a.composer.text());
    h.a.send();
    const wire = (try lastPrompt(&h)) orelse return error.NoQueueCommand;
    defer testing.allocator.free(wire);
    try testing.expect(std.mem.indexOf(u8, wire, "harness-invoke:") != null);
    try testing.expect(std.mem.endsWith(u8, wire, " prompt remains"));
    try testing.expectEqualStrings("", h.a.composer.text());
}

/// Moves the live caret without rewriting the draft, as arrow keys or a click do.
fn moveCaret(h: *Harness, caret: usize) void {
    h.t.textOps(&.{.{ .select = .{ .anchor = caret, .caret = caret } }});
    h.draw();
}

/// Leaves the accepted token, returns to its end and accepts it again.
fn acceptAgain(h: *Harness, caret: usize) void {
    moveCaret(h, h.a.composer.text().len);
    moveCaret(h, caret);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
}

/// The count comes before `prompt`, so a duplicate fails here, not in a slice.
fn expectOnePrompt(h: *Harness, start: usize, end: usize, expected: []const u8) !void {
    const refs = h.a.completion.selected.items;
    try testing.expectEqual(@as(usize, 1), refs.len);
    try testing.expectEqual(start, refs[0].start);
    try testing.expectEqual(end, refs[0].end);
    const encoded = (try @import("composer_completion.zig").prompt(&h.a)) orelse return error.MissingSelectedCommand;
    defer testing.allocator.free(encoded);
    try testing.expectEqualStrings(expected, encoded);
}

fn goalPrompt(suffix: []const u8) ![]u8 {
    const link = try @import("composer_completion.zig").canonical(testing.allocator, .{ .name = "goal", .description = "" });
    defer testing.allocator.free(link);
    return std.fmt.allocPrint(testing.allocator, "{s}{s}", .{ link, suffix });
}

test "completion issue178 repeated accept keeps one reference and sends one command" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.draft("/goal write tests", 5);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    acceptAgain(&h, 5);
    try testing.expectEqualStrings("/goal write tests", h.a.composer.text());
    const expected = try goalPrompt(" write tests");
    defer testing.allocator.free(expected);
    if (std.c.getenv("NANO_SNAP_DIR")) |dir| {
        var buf: [1024]u8 = undefined;
        try h.t.screenshot(try std.fmt.bufPrint(&buf, "{s}/issue178-accepted.png", .{std.mem.span(dir)}));
    }
    try expectOnePrompt(&h, 0, 5, expected);
    h.a.send();
    const wire = (try lastPrompt(&h)) orelse return error.NoQueueCommand;
    defer testing.allocator.free(wire);
    try testing.expectEqualStrings(expected, wire);
}

test "completion issue178 repeated accept that only restores the trailing space keeps one reference" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.draft("/goal", 5);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    try testing.expectEqualStrings("/goal ", h.a.composer.text());
    // Deleting the space leaves the accepted name and its reference in place.
    h.t.textOps(&.{.{ .command = .delete_backward }});
    h.draw();
    try testing.expectEqualStrings("/goal", h.a.composer.text());
    try testing.expectEqual(@as(usize, 1), h.a.completion.selected.items.len);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    try testing.expectEqualStrings("/goal ", h.a.composer.text());
    const expected = try goalPrompt(" ");
    defer testing.allocator.free(expected);
    try expectOnePrompt(&h, 0, 5, expected);
}

test "completion issue178 newest accept replaces the link and leaves other references alone" {
    const completion = @import("composer_completion.zig");
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const text = "$review notes then /goal write tests";
    const goal_start = std.mem.indexOf(u8, text, "/goal").?;
    h.draft(text, goal_start + 5);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    moveCaret(&h, 7);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    try testing.expectEqual(@as(usize, 2), h.a.completion.selected.items.len);
    // The same visible name now resolves to a different synthetic skill.
    try replies(&h,
        \\{"ListCommands":[{"name":"goal","description":"Synthetic goal command"}],"ListSkills":[{"name":"review","path":"/synthetic/skills/review-next.md","description":"Synthetic review skill","enabled":true}],"QueueCommand":{"commandId":"synthetic-command"},"FocusChat":{},"Mutate":{}}
    );
    h.draw();
    acceptAgain(&h, 7);
    try testing.expectEqualStrings(text, h.a.composer.text());
    const refs = h.a.completion.selected.items;
    try testing.expectEqual(@as(usize, 2), refs.len);
    try testing.expectEqual(@as(usize, 0), refs[0].start);
    try testing.expectEqual(goal_start, refs[1].start);
    const review = try completion.canonical(testing.allocator, .{ .name = "review", .description = "", .path = "/synthetic/skills/review-next.md" });
    defer testing.allocator.free(review);
    const goal = try goalPrompt(" write tests");
    defer testing.allocator.free(goal);
    const expected = try std.fmt.allocPrint(testing.allocator, "{s} notes then {s}", .{ review, goal });
    defer testing.allocator.free(expected);
    const encoded = (try completion.prompt(&h.a)) orelse return error.MissingSelectedCommand;
    defer testing.allocator.free(encoded);
    try testing.expectEqualStrings(expected, encoded);
}

test "completion issue178 repeated accept after undo, redo, parking or paste keeps one reference" {
    const expected = try goalPrompt(" prompt remains");
    defer testing.allocator.free(expected);
    for ([_]enum { redo, parked, pasted }{ .redo, .parked, .pasted }) |writer| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.draft("/goalprompt remains", 5);
        _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
        h.draw();
        const text = "/goal prompt remains";
        try testing.expectEqualStrings(text, h.a.composer.text());
        switch (writer) {
            .redo => {
                _ = h.t.shortcut(.{ .key = 'z', .cmd = true });
                h.draw();
                try testing.expectEqual(@as(usize, 0), h.a.completion.selected.items.len);
                _ = h.t.shortcut(.{ .key = 'z', .cmd = true, .shift = true });
                h.draw();
                try testing.expectEqual(@as(usize, 1), h.a.completion.selected.items.len);
            },
            .parked => {
                h.a.select("other-synthetic-chat", null);
                h.draw();
                h.a.select("completion-chat", null);
                h.a.view.focus_composer = true;
                h.draw();
                try testing.expectEqual(@as(usize, 1), h.a.completion.selected.items.len);
            },
            .pasted => {
                h.t.textOps(&.{ .{ .select = .{ .anchor = 0, .caret = text.len } }, .{ .insert = text } });
                h.draw();
                try testing.expectEqual(@as(usize, 0), h.a.completion.selected.items.len);
                acceptAgain(&h, 5);
                try testing.expectEqual(@as(usize, 1), h.a.completion.selected.items.len);
            },
        }
        acceptAgain(&h, 5);
        try testing.expectEqualStrings(text, h.a.composer.text());
        try expectOnePrompt(&h, 0, 5, expected);
        if (writer != .redo) continue;
        // The repeated accept changed no text, so undo still steps over the
        // one completion edit and redo brings back exactly one reference.
        _ = h.t.shortcut(.{ .key = 'z', .cmd = true });
        h.draw();
        try testing.expectEqualStrings("/goalprompt remains", h.a.composer.text());
        try testing.expectEqual(@as(usize, 0), h.a.completion.selected.items.len);
        _ = h.t.shortcut(.{ .key = 'z', .cmd = true, .shift = true });
        h.draw();
        try testing.expectEqualStrings(text, h.a.composer.text());
        try expectOnePrompt(&h, 0, 5, expected);
    }
}

test "completion issue178 invalid references fail the send and keep the draft" {
    const completion = @import("composer_completion.zig");
    const Span = struct { start: usize, end: usize };
    const text = "/goal write tests";
    // The inverted span comes first: unlike the rest it does not slice out of
    // order, so an unchecked serializer fails the assertion instead of aborting.
    const cases = [_][]const Span{
        &.{.{ .start = 5, .end = 0 }},
        &.{ .{ .start = 0, .end = 5 }, .{ .start = 0, .end = 5 } },
        &.{ .{ .start = 0, .end = 5 }, .{ .start = 3, .end = 8 } },
        &.{ .{ .start = 6, .end = 11 }, .{ .start = 0, .end = 5 } },
        &.{.{ .start = 0, .end = text.len + 1 }},
    };
    for (cases) |spans| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.draft(text, 5);
        for (spans) |span| {
            const display = try testing.allocator.dupe(u8, "/goal");
            const link = try testing.allocator.dupe(u8, "[/goal](harness-invoke:00)");
            try h.a.completion.selected.append(testing.allocator, .{ .start = span.start, .end = span.end, .display = display, .link = link });
        }
        try testing.expectError(error.InvalidReferences, completion.prompt(&h.a));
        h.a.send();
        try testing.expectEqualStrings(text, h.a.composer.text());
        try testing.expectEqual(spans.len, h.a.completion.selected.items.len);
        try testing.expectEqualStrings("Could not prepare selected command or skill. Your draft is preserved.", h.a.noticeText() orelse return error.MissingNotice);
        try testing.expect(try lastPrompt(&h) == null);
    }
}

fn replies(h: *Harness, text: []const u8) !void {
    if (h.a.engine.scene) |*old| old.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    @import("composer_completion.zig").retry(&h.a);
}

test "completion exact compact wins before compact-at and actual UI acceptance keeps its provenance" {
    for ([_]bool{ false, true }) |native_tab| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        try replies(&h,
            \\{"ListCommands":[{"name":"compact-at","description":"Compact at a synthetic turn"},{"name":"compact","description":"Compact the synthetic context"},{"name":"compact-after","description":"Compact after a synthetic turn"}],"ListSkills":[]}
        );
        h.draft("/compact", 8);
        const completion = @import("composer_completion.zig");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const rows = try completion.entries(&h.a, arena.allocator(), @import("completion_rules.zig").token("/compact", 8).?);
        try testing.expectEqual(@as(usize, 3), rows.len);
        try testing.expectEqualStrings("compact", rows[h.a.completion.active].name);
        try testing.expectEqualStrings("compact-at", rows[1].name);
        try testing.expectEqualStrings("compact-after", rows[2].name);
        // Merely typing an exact name must not mint invocation provenance.
        try testing.expect(try completion.prompt(&h.a) == null);
        if (!native_tab) if (std.c.getenv("NANO_COMPLETION_EXACT_SNAP")) |path| try h.t.screenshot(std.mem.span(path));
        if (native_tab) h.t.textOps(&.{.{ .command = .insert_tab }}) else _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
        h.draw();
        try testing.expectEqualStrings("/compact ", h.a.composer.text());
        h.a.send();
        const wire = (try lastPrompt(&h)) orelse return error.NoQueueCommand;
        defer testing.allocator.free(wire);
        const expected = try completion.canonical(testing.allocator, .{ .name = "compact", .description = "" });
        defer testing.allocator.free(expected);
        try testing.expectEqualStrings(expected, std.mem.trim(u8, wire, " "));
    }
}

test "completion exact skill wins in slash and dollar menus while partial queries preserve catalog order" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h,
        \\{"ListCommands":[],"ListSkills":[{"name":"review-extra","path":"/synthetic/skills/review-extra.md","enabled":true},{"name":"review","path":"/synthetic/skills/review.md","enabled":true}]}
    );
    const completion = @import("composer_completion.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "/rev", "$rev", "/review", "$review" }) |text| {
        h.draft(text, text.len);
        const rows = try completion.entries(&h.a, arena.allocator(), @import("completion_rules.zig").token(text, text.len).?);
        try testing.expectEqual(@as(usize, 2), rows.len);
        try testing.expectEqualStrings(if (text.len == 4) "review-extra" else "review", rows[0].name);
        try testing.expect(rows[0].path != null);
    }
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    try testing.expectEqualStrings("$review ", h.a.composer.text());
    const encoded = (try completion.prompt(&h.a)) orelse return error.MissingSkillSelection;
    defer testing.allocator.free(encoded);
    const expected = try completion.canonical(testing.allocator, .{ .name = "review", .description = "", .path = "/synthetic/skills/review.md" });
    defer testing.allocator.free(expected);
    try testing.expect(std.mem.startsWith(u8, encoded, expected));
}

/// An agent with a `/model` of its own.
const own_model_scene =
    \\{"ListCommands":[{"name":"model","description":"Synthetic agent model command"},{"name":"compact","description":"Compact the synthetic context"}],"ListSkills":[],"QueueCommand":{"commandId":"synthetic-command"},"FocusChat":{},"Mutate":{}}
;

test "completion provider collisions keep native command identity and list one /model, the agent's" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h, own_model_scene);
    h.draft("/", 1);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const rows = try @import("composer_completion.zig").entries(&h.a, arena.allocator(), @import("completion_rules.zig").token("/", 1).?);
    var models: usize = 0;
    for (rows) |e| {
        try testing.expect(!std.mem.eql(u8, e.name, "harness:model"));
        if (std.mem.eql(u8, e.name, "model")) {
            models += 1;
            try testing.expect(e.action == null);
        }
    }
    try testing.expectEqual(@as(usize, 1), models);
    // The other natives are listed as before.
    try testing.expect(for (rows) |e| {
        if (e.action == .new) break true;
    } else false);
    h.draft("/model", 6);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    try testing.expectEqualStrings("/model ", h.a.composer.text());
    try testing.expectEqual(.none, h.a.picker);
    const encoded = (try @import("composer_completion.zig").prompt(&h.a)) orelse return error.MissingProviderSelection;
    defer testing.allocator.free(encoded);
    h.draft("/harness:mod", 12);
    try testing.expect(!h.t.hasText("/harness:model"));
}

test "completion /harness:model typed in full and sent opens the picker beside an agent's /model" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h, own_model_scene);
    h.draft("/harness:model", 14);
    h.a.send();
    try expectNothingSent(&h);
    try testing.expectEqualStrings("", h.a.composer.text());
    try testing.expect(h.a.picker != .none);
}

test "completion /harness:model sent while the catalog loads opens the picker at once" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h, own_model_scene);
    h.a.composer.set("/harness:model");
    h.a.send();
    try testing.expect(h.a.picker != .none);
    try testing.expect(h.a.noticeText() == null);
    answer(&h);
    try expectNothingSent(&h);
}

test "completion the loading /harness:model row gives way to the agent's /model in place, still lit" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    // Asked for, not yet answered: the menu shows the app's row by its
    // namespaced name, and the pointer rests on it.
    try replies(&h, own_model_scene);
    // The answers are queued; a drawn frame would deliver them, so they wait
    // aside until the pointer is on the row.
    const engine = &h.a.engine;
    const answers = try engine.queued.toOwnedSlice(engine.gpa);
    defer engine.gpa.free(answers);
    var delivered = false;
    defer if (!delivered) for (answers) |q| engine.gpa.free(q);
    h.a.composer.set("/mo");
    h.a.composer.want_caret = 3;
    h.a.view.focus_composer = true;
    h.t.ctx.changed = true;
    h.t.settle(2);
    try testing.expect(!h.a.completion.commands_done);
    const before = h.t.findText("/harness:model") orelse return error.MissingLoadingRow;
    const menu_before = h.t.ctx.rects.get(h.a.completion.menu_id) orelse return error.MissingCompletionMenu;
    h.t.moveTo(before.x + 4, before.y + before.h / 2);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), h.a.completion.active);
    // The catalog answers with the agent's own `/model`: one row, where the
    // other was, in a menu that neither grows nor moves.
    try engine.queued.appendSlice(engine.gpa, answers);
    delivered = true;
    h.draw();
    try testing.expect(h.a.completion.commands_done);
    try testing.expect(!h.t.hasText("/harness:model"));
    const after = h.t.findText("/model") orelse return error.MissingAgentRow;
    try testing.expectEqual(before.x, after.x);
    try testing.expectEqual(before.y, after.y);
    const menu_after = h.t.ctx.rects.get(h.a.completion.menu_id) orelse return error.MissingCompletionMenu;
    try testing.expectEqualDeep(menu_before, menu_after);
    try testing.expectEqual(@as(usize, 0), h.a.completion.active);
    try testing.expect(h.t.hasText("Synthetic agent model command"));
}

test "completion failed discovery offers actual RPC retry and recovers without sending" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h,
        \\{"ListCommands":{"$seq":[{"$err":"synthetic unavailable"},[{"name":"goal","description":"Recovered goal command"}]]},"ListSkills":[]}
    );
    h.draft("/goal", 5);
    try testing.expect(h.t.hasText("Retry command discovery"));
    try h.t.clickText("Retry command discovery");
    h.draw();
    try testing.expect(h.t.hasText("Recovered goal command"));
    try testing.expect(try lastPrompt(&h) == null);
}

test "completion catalog requests use existing scoped camelCase RPC and exclude unrelated host discovery" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.draft("/goal", 5);
    var commands = false;
    var skills = false;
    for (h.a.engine.sent.items) |frame| {
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        const v = parsed.value;
        const method = v.object.get("method").?.string;
        if (!std.mem.eql(u8, method, "ListCommands") and !std.mem.eql(u8, method, "ListSkills")) continue;
        const params = v.object.get("params").?.object;
        try testing.expectEqualStrings("mock", params.get("harness").?.string);
        try testing.expectEqualStrings("completion-chat", params.get("chatId").?.string);
        try testing.expect(params.get("targetDeviceId") == null);
        if (std.mem.eql(u8, method, "ListCommands")) commands = true else skills = true;
    }
    try testing.expect(commands and skills);
}

/// A catalog with a provider `/compact`, and a provider `resume` that must not
/// take the workspace's own `/resume`.
const bare_scene =
    \\{"ListCommands":[{"name":"goal","description":"Synthetic goal"},{"name":"compact","description":"Compact the synthetic context"},{"name":"resume","description":"Synthetic provider resume"}],"ListSkills":[],"QueueCommand":{"commandId":"synthetic-command"},"FocusChat":{},"Mutate":{}}
;

/// The scene's catalog answers once pumped: the first pump delivers both
/// catalog replies, the second whatever they set off.
fn answer(h: *Harness) void {
    _ = h.a.engine.pump();
    _ = h.a.engine.pump();
}

fn expectNothingSent(h: *Harness) !void {
    if (try lastPrompt(h)) |wire| {
        defer testing.allocator.free(wire);
        std.debug.print("\nunexpected prompt on the wire: {s}\n", .{wire});
        return error.UnexpectedPrompt;
    }
}

fn expectCommandOnWire(h: *Harness, name: []const u8) !void {
    const wire = (try lastPrompt(h)) orelse return error.NoQueueCommand;
    defer testing.allocator.free(wire);
    const expected = try @import("composer_completion.zig").canonical(testing.allocator, .{ .name = name, .description = "" });
    defer testing.allocator.free(expected);
    try testing.expectEqualStrings(expected, std.mem.trim(u8, wire, " "));
}

fn expectTextOnWire(h: *Harness, text: []const u8) !void {
    const wire = (try lastPrompt(h)) orelse return error.NoQueueCommand;
    defer testing.allocator.free(wire);
    try testing.expectEqualStrings(text, wire);
}

test "completion bare command sent while its catalog loads waits, then goes out as the command" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    // Requested, not yet answered: Return before the menu has its rows.
    try replies(&h, bare_scene);
    h.a.composer.set("/compact");
    h.a.send();
    try expectNothingSent(&h);
    try testing.expectEqualStrings("/compact", h.a.composer.text());
    answer(&h);
    try expectCommandOnWire(&h, "compact");
    try testing.expectEqualStrings("", h.a.composer.text());
}

test "completion bare command sent without the menu goes out as the command" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h, bare_scene);
    // Loaded catalog, sent with Cmd+Return or the Send button rather than
    // the menu's Return.
    h.draft("/compact", 8);
    h.a.send();
    try expectCommandOnWire(&h, "compact");
}

test "completion bare text that is no command still goes out as text" {
    {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        try replies(&h, bare_scene);
        h.draft("/shrug", 6);
        h.a.send();
        try expectTextOnWire(&h, "/shrug");
    }
    {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        try replies(&h, bare_scene);
        h.a.composer.set("/shrug");
        h.a.send();
        try expectNothingSent(&h);
        answer(&h);
        try expectTextOnWire(&h, "/shrug");
    }
}

test "completion bare command with arguments stays literal unless accepted" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h, bare_scene);
    const text = "/goal explain a synthetic parser";
    h.draft(text, text.len);
    h.a.send();
    try expectTextOnWire(&h, text);
}

test "completion bare command says it is waiting while the catalog loads" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h, bare_scene);
    h.a.composer.set("/compact");
    h.a.send();
    try expectNothingSent(&h);
    // A held send is visible: the draft stays, and nothing else says why.
    const notice = h.a.noticeText() orelse return error.MissingNotice;
    try testing.expect(std.mem.indexOf(u8, notice, "/compact") != null);
    answer(&h);
    try expectCommandOnWire(&h, "compact");
    try testing.expect(h.a.noticeText() == null);

    // Withdrawn by an edit: the wait is over, so is the notice.
    var g: Harness = undefined;
    try g.init();
    defer g.deinit();
    try replies(&g, bare_scene);
    g.a.composer.set("/compact");
    g.a.send();
    try testing.expect(g.a.noticeText() != null);
    g.a.composer.set("/compact now");
    answer(&g);
    try expectNothingSent(&g);
    try testing.expect(g.a.noticeText() == null);
}

test "completion bare command held while loading is withdrawn when the draft changes" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h, bare_scene);
    h.a.composer.set("/compact");
    h.a.send();
    h.a.composer.set("/compact now");
    answer(&h);
    try expectNothingSent(&h);
    try testing.expectEqualStrings("/compact now", h.a.composer.text());
}

test "completion bare command is not sent when discovery failed, and sending again sends it as text" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h,
        \\{"ListCommands":{"$err":"synthetic unavailable"},"ListSkills":[],"QueueCommand":{"commandId":"synthetic-command"},"FocusChat":{},"Mutate":{}}
    );
    h.draw();
    try testing.expect(h.a.completion.failed);
    h.a.composer.set("/compact");
    h.a.send();
    try expectNothingSent(&h);
    try testing.expectEqualStrings("/compact", h.a.composer.text());
    const notice = h.a.noticeText() orelse return error.MissingNotice;
    try testing.expect(std.mem.indexOf(u8, notice, "Send again") != null);
    h.a.send();
    try expectTextOnWire(&h, "/compact");
}

test "completion bare workspace commands stay the workspace's" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h, bare_scene);
    h.draft("/resume", 7);
    h.a.send();
    try expectNothingSent(&h);
    try testing.expect(h.a.view.palette.open);
    try testing.expectEqualStrings("", h.a.composer.text());
}

test "completion /terminal toggles the terminal dock like the palette and Cmd J, not the side panel" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.a.actions.runs.append(testing.allocator, .{
        .name = try testing.allocator.dupe(u8, "Synthetic build"),
        .log = .{ .gpa = testing.allocator, .palette = h.a.ansi },
    });
    const host_before = h.a.panels.host_open;
    h.draft("/terminal", 9);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
    h.draw();
    try testing.expect(h.a.actions.dock_open);
    try testing.expectEqual(host_before, h.a.panels.host_open);
    @import("composer_completion.zig").activate(&h.a, .terminal);
    try testing.expect(!h.a.actions.dock_open);
    try testing.expectEqual(host_before, h.a.panels.host_open);
}

fn expectNoSwarmAction(h: *Harness) !void {
    try expectNothingSent(h);
    for (h.a.engine.sent.items) |frame| {
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        try testing.expect(!std.mem.eql(u8, "SwarmAction", parsed.value.object.get("method").?.string));
    }
}

fn expectSwarmSetup(h: *Harness) !void {
    try expectNoSwarmAction(h);
    try testing.expect(h.t.hasText("Start swarm"));
    for ([_][]const u8{ "Antigravity", "Codex", "Graff" }) |agent| try testing.expect(h.t.containsText(agent));
}

test "completion swarm menu opens setup without dispatch in both themes" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.initTheme(dark);
        defer h.deinit();
        h.draft("/swa", 4);
        try testing.expect(h.t.hasText("/swarm"));
        _ = h.t.shortcut(.{ .key = ui.Shortcut.tab });
        h.draw();
        try expectSwarmSetup(&h);
    }
}

test "completion swarm with a goal asks before starting workers" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const text = "/swarm Compare synthetic colors";
    h.draft(text, text.len);
    h.a.send();
    h.draw();
    try expectSwarmSetup(&h);
    try testing.expect(h.t.containsText("Compare synthetic colors"));
}

test "completion swarm preserves the explicit native agent count and unrelated text" {
    for ([_][]const u8{ "/swarm -n 3 Compare synthetic colors", "/swarming synthetic colors", "Discuss /swarm in a guide" }) |text| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.draft(text, text.len);
        h.a.send();
        h.draw();
        try expectTextOnWire(&h, text);
        try testing.expect(!h.t.hasText("Start swarm"));
    }
}

test "completion swarm a bulleted goal still requires confirmation" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const text = "/swarm - Compare colors\n- Check contrast";
    h.draft(text, text.len);
    h.a.send();
    h.draw();
    try expectSwarmSetup(&h);
}

test "completion swarm keeps polling a retried worker despite another failure" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const swarm = @import("swarm.zig");
    const Review = @TypeOf(h.a.swarm.current.?.value);
    h.a.swarm.current = try std.json.parseFromSlice(Review, testing.allocator,
        \\{"id":"review","cwd":"/synthetic","goal":"Compare","paused":false,"tasks":[
        \\{"agent":"antigravity","chatId":"a","phase":"failed","attempt":1},
        \\{"agent":"codex","chatId":"b","phase":"queued","attempt":2},
        \\{"agent":"graff","chatId":"c","phase":"queued","attempt":1}]}
    , .{});
    // Exercise the live refresh condition with the synthetic RPC sink. The
    // sheet is closed, so no native window or drawing pass is required.
    h.a.offscreen = false;
    defer h.a.offscreen = true;
    swarm.overlay(&h.t.ctx, &h.a, @import("theme.zig").colors(true));
    try testing.expect(h.a.swarm.poll_id != null);
}

test "completion swarm refreshes once when a tracked worker goes idle before the poll deadline" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const swarm = @import("swarm.zig");
    const Review = @TypeOf(h.a.swarm.current.?.value);
    h.a.swarm.current = try std.json.parseFromSlice(Review, testing.allocator,
        \\{"id":"review","cwd":"/synthetic","goal":"Compare","paused":false,"tasks":[
        \\{"agent":"antigravity","chatId":"a","phase":"running","attempt":1},
        \\{"agent":"codex","chatId":"b","phase":"complete","attempt":1},
        \\{"agent":"graff","chatId":"c","phase":"queued","attempt":1}]}
    , .{});
    var unrelated = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"unrelated","status":"idle","updatedAt":"2026-12-01T00:00:00Z"},
        \\ {"chatId":"a","status":"working","updatedAt":"2026-12-01T00:00:00Z"}]
    , .{});
    defer unrelated.deinit();
    var completed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"a","status":"idle","updatedAt":"2026-12-01T00:00:01Z"}]
    , .{});
    defer completed.deinit();
    const k = @import("theme.zig").colors(true);
    h.a.offscreen = false;
    defer h.a.offscreen = true;
    try h.a.sessions.replace(unrelated.value);
    h.a.swarm.asked = h.a.nowMs();
    swarm.overlay(&h.t.ctx, &h.a, k);
    try testing.expect(h.a.swarm.poll_id == null);

    try h.a.sessions.replace(completed.value);
    h.a.swarm.asked = h.a.nowMs();
    swarm.overlay(&h.t.ctx, &h.a, k);
    const refresh = h.a.swarm.poll_id orelse return error.MissingImmediateSwarmRefresh;
    swarm.overlay(&h.t.ctx, &h.a, k);
    try testing.expectEqual(refresh, h.a.swarm.poll_id.?);
    var polls: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"method\":\"SwarmState\"") != null) polls += 1;
    }
    try testing.expectEqual(@as(usize, 1), polls);
}

test "completion swarm picker offers three modes and an explicit model for repeated reviewers" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.initTheme(dark);
        defer h.deinit();
        const text = "/swarm Compare synthetic colors";
        h.draft(text, text.len);
        h.a.send();
        h.draw();
        try expectSwarmSetup(&h);
        for ([_][]const u8{ "Auto", "Same model", "Custom" }) |mode| try testing.expect(h.t.hasText(mode));
        try h.t.clickText("Review");
        h.draw();
        try h.t.clickText("Same model");
        h.draw();
        for ([_][]const u8{ "Reviewers", "Run limit", "Choose model" }) |label| try testing.expect(h.t.hasText(label));
        try expectNothingSent(&h);
    }
}

fn openSwarmRoutePicker(h: *Harness) !void {
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"sample","deviceId":"local","path":"/synthetic/completion"}]
    , .{});
    defer spaces.deinit();
    try h.a.spaces.replace(spaces.value);
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"completion-chat","deviceId":"local","spaceId":"sample","title":"Sample","config":{"harness":"mock"},"cwd":"/synthetic/completion","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    try replies(h,
        \\{"ListCommands":[],"ListSkills":[],"ListModels":[
        \\ {"id":"openrouter/atlas","label":"Synthetic Atlas"},
        \\ {"id":"chatgpt-new/atlas","label":"Synthetic Atlas"}],
        \\ "FocusChat":{},"Mutate":{},"SwarmAction":null}
    );
    h.a.view.model_picker.loaded_favorites = true;
    h.a.view.model_picker.toggleFavorite(testing.allocator, "graff", "chatgpt-new/atlas");
    const goal = "/swarm Check synthetic colors";
    h.draft(goal, goal.len);
    h.a.send();
    h.draw();
    try h.t.clickText("Choose model");
    h.draw();
    try testing.expect(h.t.hasText("Synthetic Atlas"));
}

test "completion swarm Build is the default and only Review omits the planning run" {
    for ([_]bool{ false, true }) |review| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        try openSwarmRoutePicker(&h);
        try h.t.clickText("ChatGPT plan");
        h.a.swarm.draft.extra = 0;
        h.draw();
        try testing.expect(h.t.hasText("Build"));
        try testing.expect(h.t.hasText("Review"));
        try testing.expect(h.t.hasText("4 runs"));
        if (review) {
            try h.t.clickText("Review");
            h.draw();
            try testing.expect(h.t.hasText("3 runs"));
            try testing.expect(h.t.containsText("read-only"));
        }
        try expectNoSwarmAction(&h);
        try h.t.clickText("Start swarm");
        h.draw();
        var calls: usize = 0;
        for (h.a.engine.sent.items) |frame| {
            const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
            defer parsed.deinit();
            if (!std.mem.eql(u8, parsed.value.object.get("method").?.string, "SwarmAction")) continue;
            calls += 1;
            const params = parsed.value.object.get("params").?.object;
            try testing.expectEqualStrings("launch", params.get("op").?.string);
            const mode = if (params.get("mode")) |m| m.string else "review";
            try testing.expectEqualStrings(if (review) "review" else "build", mode);
            try testing.expectEqual(@as(usize, 2), params.get("reviewers").?.array.items.len);
            try testing.expectEqual(@as(i64, if (review) 3 else 4), params.get("maxRuns").?.integer);
            try testing.expectEqualStrings("chatgpt-new/atlas", params.get("verifier").?.object.get("model").?.string);
        }
        try testing.expectEqual(@as(usize, 1), calls);
    }
}

test "completion swarm Build shows assigned tasks and requires preview before applying" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replies(&h,
        \\{"ListCommands":[],"ListSkills":[],"SwarmAction":null}
    );
    const Run = @TypeOf(h.a.swarm.current.?.value);
    h.a.swarm.current = try std.json.parseFromSlice(Run, testing.allocator,
        \\{"id":"build-a","mode":"build","cwd":"/synthetic","goal":"Update palette","paused":false,"tasks":[
        \\{"agent":"graff","chatId":"swarm-plan","phase":"complete","attempt":1},
        \\{"agent":"graff","chatId":"swarm-a","phase":"complete","attempt":1,"assignment":"Change the accent","edit":true},
        \\{"agent":"graff","chatId":"swarm-b","phase":"complete","attempt":1,"assignment":"Check contrast","edit":false},
        \\{"agent":"graff","chatId":"swarm-end","phase":"complete","attempt":1}],
        \\"patch":"diff --git a/palette.txt b/palette.txt\n--- a/palette.txt\n+++ b/palette.txt\n@@ -1 +1 @@\n-red\n+orchid\n","applied":false}
    , .{ .ignore_unknown_fields = true });
    h.a.swarm.open = true;
    h.draw();
    try testing.expect(h.t.containsText("Change the accent"));
    try testing.expect(h.t.containsText("Check contrast"));
    try testing.expect(!h.t.hasText("Apply changes"));
    try h.t.clickText("Review changes");
    h.draw();
    try testing.expect(h.t.containsText("palette.txt"));
    try testing.expect(h.t.containsText("orchid"));
    try expectNoSwarmAction(&h);
    try h.t.clickText("Apply changes");
    h.draw();
    var calls: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (!std.mem.eql(u8, parsed.value.object.get("method").?.string, "SwarmAction")) continue;
        calls += 1;
        const params = parsed.value.object.get("params").?.object;
        try testing.expectEqualStrings("apply", params.get("op").?.string);
        try testing.expectEqualStrings("build-a", params.get("id").?.string);
    }
    try testing.expectEqual(@as(usize, 1), calls);
}

fn openBuildProposal(h: *Harness) !void {
    const Run = @TypeOf(h.a.swarm.current.?.value);
    h.a.swarm.current = try std.json.parseFromSlice(Run, testing.allocator,
        \\{"id":"proposed","mode":"build","cwd":"/synthetic","goal":"Update color","paused":false,"tasks":[
        \\{"agent":"graff","chatId":"plan","phase":"complete","attempt":1},
        \\{"agent":"graff","chatId":"edit","phase":"complete","attempt":1,"assignment":"Edit the file","edit":true},
        \\{"agent":"graff","chatId":"read","phase":"complete","attempt":1,"assignment":"Check spelling"},
        \\{"agent":"graff","chatId":"verify","phase":"complete","attempt":1}],
        \\"patch":"--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-red\n+סגול 🟣\n"}
    , .{});
    h.a.swarm.open = true;
}

test "completion swarm a completed patch cannot be re-applied or approved before verification" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try openBuildProposal(&h);
    const run = &h.a.swarm.current.?.value;
    run.applied = true;
    h.a.swarm.preview = true;
    h.draw();
    try testing.expect(h.t.hasText("Changes applied to your project."));
    try testing.expect(!h.t.hasText("Apply changes"));
    try testing.expect(!h.t.hasText("Review changes"));
    run.applied = false;
    var tasks = run.tasks[0..4].*;
    run.tasks = &tasks;
    tasks[3].phase = .failed;
    h.draw();
    try testing.expect(!h.t.hasText("Apply changes"));
    try testing.expect(!h.t.hasText("Review changes"));
    try expectNoSwarmAction(&h);
}

test "completion swarm a narrow patch preview keeps approval visible and refuses offline clicks" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try openBuildProposal(&h);
    h.t.resize(370, 510);
    h.a.swarm.preview = true;
    h.a.engine.state = .disconnected;
    h.draw();
    try testing.expect(h.t.containsText("סגול 🟣"));
    try testing.expect(h.t.containsText("Engine offline"));
    const button = h.t.findText("Apply changes") orelse return error.MissingApplyButton;
    try testing.expect(button.x >= 0 and button.x + button.w <= 370 and button.y >= 0 and button.y + button.h <= 510);
    try h.t.clickText("Apply changes");
    h.draw();
    try expectNoSwarmAction(&h);
}

test "completion swarm shows a starred route first even with identical model labels" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try openSwarmRoutePicker(&h);
    const plan = h.t.findText("ChatGPT plan") orelse return error.MissingPlan;
    const router = h.t.findText("OpenRouter") orelse return error.MissingRouter;
    try testing.expect(plan.y < router.y);
}

test "completion swarm searches a friendly provider name and launches the same exact pin for all roles" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try openSwarmRoutePicker(&h);
    h.a.swarm.search.set("chatgpt PLAN");
    h.draw();
    try testing.expect(h.t.hasText("ChatGPT plan"));
    try testing.expect(!h.t.hasText("OpenRouter"));
    try h.t.clickText("Synthetic Atlas");
    h.draw();
    try testing.expectEqualStrings("chatgpt-new/atlas", h.a.swarm.draft.shared.pin().model);
    try h.t.clickText("Start swarm");
    h.draw();
    var calls: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (!std.mem.eql(u8, parsed.value.object.get("method").?.string, "SwarmAction")) continue;
        calls += 1;
        const params = parsed.value.object.get("params").?.object;
        try testing.expectEqualStrings("launch", params.get("op").?.string);
        const reviewers = params.get("reviewers").?.array.items;
        try testing.expect(reviewers.len >= 2);
        for (reviewers) |r| {
            try testing.expectEqualStrings("graff", r.object.get("agent").?.string);
            try testing.expectEqualStrings("chatgpt-new/atlas", r.object.get("model").?.string);
        }
        const verifier = params.get("verifier").?.object;
        try testing.expectEqualStrings("graff", verifier.get("agent").?.string);
        try testing.expectEqualStrings("chatgpt-new/atlas", verifier.get("model").?.string);
    }
    try testing.expectEqual(@as(usize, 1), calls);
}

test "completion swarm six custom reviewers keep the start action in a short window" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try openSwarmRoutePicker(&h);
    try h.t.clickText("ChatGPT plan");
    h.draw();
    try h.t.clickText("Custom");
    h.a.swarm.draft.count = 6;
    h.t.resize(420, 540);
    h.draw();
    const start = h.t.findText("Start swarm") orelse return error.MissingStart;
    try testing.expect(start.y > 0 and start.y + start.h <= 540);
    try expectNothingSent(&h);
}

test "completion swarm effort maximizes a fresh pick and keeps explicit lower effort through launch" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try openSwarmRoutePicker(&h);
    const cat = h.a.view.model_picker.catalogs.get("graff") orelse return error.MissingCatalog;
    const rows = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"chatgpt-new/atlas","label":"Synthetic Atlas","reasoningLevels":["xhigh","low","high"]}]
    , .{});
    defer rows.deinit();
    try cat.models.replace(rows.value);
    h.draw();
    try h.t.clickText("ChatGPT plan");
    h.draw();
    const draft = &h.a.swarm.draft;
    try testing.expectEqualStrings("xhigh", draft.shared.pin().reasoning orelse return error.MissingMaxEffort);
    try h.t.clickText("Custom");
    h.draw();
    try testing.expectEqualStrings("xhigh", draft.slot(@import("swarm_team.zig").final).pin().reasoning.?);
    // An intentional override belongs to this reviewer. Repainting or
    // picking the same model again must not reset that choice.
    draft.slot(0).setEffort("low");
    h.draw();
    try h.t.clickText("Synthetic Atlas");
    h.draw();
    try h.t.clickText("ChatGPT plan");
    h.draw();
    try testing.expectEqualStrings("low", draft.slot(0).pin().reasoning orelse return error.LostOverride);
    try h.t.clickText("Start swarm");
    h.draw();
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (!std.mem.eql(u8, parsed.value.object.get("method").?.string, "SwarmAction")) continue;
        const params = parsed.value.object.get("params").?.object;
        const reviewers = params.get("reviewers").?.array.items;
        try testing.expectEqualStrings("low", reviewers[0].object.get("reasoning").?.string);
        try testing.expectEqualStrings("xhigh", reviewers[1].object.get("reasoning").?.string);
        try testing.expectEqualStrings("xhigh", params.get("verifier").?.object.get("reasoning").?.string);
        return;
    }
    return error.MissingLaunch;
}

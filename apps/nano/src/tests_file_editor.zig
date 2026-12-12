//! Actual editor owners, synthetic engine requests/acks, and mounted input.
const std = @import("std");
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const files = @import("app_files.zig");
const editors = @import("app_file_editor.zig");
const Editor = editors.Editor;
const writable =
    \\{"ReadWorkspaceFile":{"checkoutId":"checkout-original","path":"notes.txt","text":"original","contentHash":"hash-original","size":8,"encoding":"utf8","lineEnding":"lf","truncated":false},"WriteWorkspaceFile":{"status":"written","file":{"path":"notes.txt","contentHash":"hash-after-save","size":10}}}
;
fn connect(h: *Harness, source: []const u8) !void {
    if (h.a.engine.scene) |*old| old.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, source, .{});
    h.a.engine.state = .connected;
}
fn open(h: *Harness) !*Editor {
    files.openFile(&h.a, "notes.txt");
    _ = h.a.engine.pump();
    const e = h.a.panels.tabs.items[h.a.panels.active].editor orelse return error.NoEditor;
    try testing.expect(!e.loading and e.editable);
    return e;
}
fn edit(e: *Editor, text: []const u8) void {
    e.buffer.set(text);
    e.changed();
}
fn count(h: *Harness, method: []const u8) !usize {
    var n: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (std.mem.eql(u8, parsed.value.object.get("method").?.string, method)) n += 1;
    }
    return n;
}
test "file settings apply Show all to root expanded folders and active search" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h,
        \\{"ListWorkspaceDirectory":{"entries":[]},"SearchWorkspaceFiles":[]}
    );
    h.a.settings.set(.files_show_all, true);
    files.toggle(&h.a);
    files.toggleDir(&h.a, "synthetic-folder");
    h.a.panels.search.set("synthetic");
    files.search(&h.a);
    try expectVisibilityRequests(&h, 0, true);
    const before = h.a.engine.sent.items.len;
    h.a.settings.set(.files_show_all, false);
    _ = h.a.tick(h.a.now);
    try expectVisibilityRequests(&h, before, false);
}

fn expectVisibilityRequests(h: *Harness, start: usize, include_ignored: bool) !void {
    var root: usize = 0;
    var expanded: usize = 0;
    var search: usize = 0;
    for (h.a.engine.sent.items[start..]) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        const method = parsed.value.object.get("method").?.string;
        if (std.mem.eql(u8, method, "ListWorkspaceDirectory")) {
            const params = parsed.value.object.get("params").?.object;
            try testing.expectEqual(include_ignored, params.get("includeIgnored").?.bool);
            const dir = params.get("directory").?.string;
            if (dir.len == 0) root += 1;
            if (std.mem.eql(u8, dir, "synthetic-folder")) expanded += 1;
        } else if (std.mem.eql(u8, method, "SearchWorkspaceFiles")) {
            const params = parsed.value.object.get("params").?.object;
            try testing.expectEqual(include_ignored, params.get("includeIgnored").?.bool);
            try testing.expectEqualStrings("synthetic", params.get("query").?.string);
            search += 1;
        }
    }
    try testing.expectEqual(@as(usize, 1), root);
    try testing.expectEqual(@as(usize, 1), expanded);
    try testing.expectEqual(@as(usize, 1), search);
}

test "perceived speed: file search keeps its results while typing and sends one request per pause" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h,
        \\{"ListWorkspaceDirectory":{"entries":[]},"SearchWorkspaceFiles":[{"path":"src/synthetic.zig","name":"synthetic.zig","kind":"file"}]}
    );
    files.toggle(&h.a);
    h.a.panels.search.set("syn");
    files.search(&h.a);
    _ = h.a.engine.pump();
    try testing.expectEqual(@as(usize, 1), h.a.panels.results.len);
    const sent = try count(&h, "SearchWorkspaceFiles");
    const t0 = h.a.now;
    // Four quick keystrokes, 30 ms apart.
    for ([_][]const u8{ "synt", "synth", "synthe", "synthet" }, 0..) |q, i| {
        h.a.panels.search.set(q);
        h.a.now = t0 + @as(f64, @floatFromInt(i)) * 0.03;
        files.searchTyped(&h.a);
        // The last answer stays on screen until the next one arrives.
        try testing.expectEqual(@as(usize, 1), h.a.panels.results.len);
    }
    try testing.expectEqual(sent, try count(&h, "SearchWorkspaceFiles"));
    // A pause sends the last query, once.
    _ = h.a.tick(t0 + 0.09 + 0.2);
    _ = h.a.tick(t0 + 0.09 + 0.3);
    try testing.expectEqual(sent + 1, try count(&h, "SearchWorkspaceFiles"));
    try testing.expectEqual(@as(usize, 1), h.a.panels.results.len);
    _ = h.a.engine.pump();
    try testing.expect(!h.a.panels.searching);
    try testing.expectEqual(@as(usize, 1), h.a.panels.results.len);
    // Clearing the box clears the results at once.
    h.a.panels.search.set("");
    files.searchTyped(&h.a);
    try testing.expectEqual(@as(usize, 0), h.a.panels.results.len);
    try testing.expectEqual(sent + 1, try count(&h, "SearchWorkspaceFiles"));
}

test "file settings Word wrap changes a mounted editor without changing its text" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    const e = try open(&h);
    const long = "synthetic text for wrapping " ++ "with enough words to extend beyond the editor's viewport when the text should stay on a single physical line. " ++ "More synthetic words make the line reliably wider than the pane even if the pane is expanded by the window layout. " ++ "A further phrase provides room to test horizontal scrolling.";
    edit(e, long ++ "\nsecond physical line");
    h.t.settle(0.2);
    const unwrapped = h.t.ctx.rects.get(e.field) orelse return error.MissingEditorGeometry;
    const before_scroll = h.t.findText(long) orelse return error.MissingUnwrappedLine;
    h.t.moveTo(unwrapped.x + unwrapped.w / 2, unwrapped.y + 8);
    h.t.ctx.input.scroll = .{ .x = -200 };
    h.t.frame();
    const after_scroll = h.t.findText(long) orelse return error.MissingUnwrappedLine;
    try testing.expect(after_scroll.x < before_scroll.x);
    h.t.click(unwrapped.x + 12, unwrapped.y + 8);
    const caret = h.t.ctx.focused_text orelse return error.MissingEditorFocus;
    try testing.expect(caret.caret > 10 and caret.caret < long.len);
    h.a.settings.set(.files_word_wrap, true);
    h.t.settle(0.2);
    const wrapped = h.t.ctx.rects.get(e.field) orelse return error.MissingEditorGeometry;
    try testing.expect(wrapped.h > unwrapped.h);
    try testing.expect(!h.t.hasText(long));
    h.a.settings.set(.files_word_wrap, false);
    h.t.settle(0.2);
    const restored = h.t.ctx.rects.get(e.field) orelse return error.MissingEditorGeometry;
    try testing.expectEqual(unwrapped.h, restored.h);
    try testing.expectEqualStrings(long ++ "\nsecond physical line", e.buffer.text());
}

test "file settings Autosave debounces latest text and keeps its remote owner" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    h.a.openChatInTab("b");
    const e = try open(&h);
    const start = h.a.now;
    edit(e, "still manual by default");
    _ = h.a.tick(start + 5);
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
    h.a.settings.set(.files_autosave_enabled, true);
    edit(e, "intermediate edit");
    _ = h.a.tick(start + 5.5);
    edit(e, "latest remote edit");
    h.a.openChatInTab("a");
    _ = h.a.tick(start + 5.9); // Past the first edit's deadline, before the second's.
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
    _ = h.a.tick(start + 7);
    try testing.expectEqual(@as(usize, 1), try count(&h, "WriteWorkspaceFile"));
    try testing.expect(e.dirty());
    const write_id = e.save_id orelse return error.MissingAutosave;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (parsed.value.object.get("id").?.integer != write_id) continue;
        const params = parsed.value.object.get("params").?.object;
        try testing.expectEqualStrings("b", params.get("chatId").?.string);
        try testing.expectEqualStrings("remote", params.get("targetDeviceId").?.string);
        try testing.expectEqualStrings("checkout-original", params.get("expectedCheckoutId").?.string);
        try testing.expectEqualStrings("hash-original", params.get("expectedContentHash").?.string);
        try testing.expectEqualStrings("latest remote edit", params.get("text").?.string);
    }
    _ = h.a.tick(start + 7.1);
    try testing.expect(!e.dirty());
    try testing.expectEqualStrings("hash-after-save", e.hash);
    try testing.expectEqual(@as(usize, 1), try count(&h, "WriteWorkspaceFile"));
}

test "file settings Autosave stops on disable and disk conflict without losing text" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h,
        \\{"ReadWorkspaceFile":{"checkoutId":"checkout-original","path":"notes.txt","text":"original","contentHash":"hash-original","size":8,"encoding":"utf8","lineEnding":"lf","truncated":false},"WriteWorkspaceFile":{"status":"conflict","reason":"changed","currentContentHash":"external-hash"}}
    );
    const e = try open(&h);
    const start = h.a.now;
    h.a.settings.set(.files_autosave_enabled, true);
    edit(e, "dirty before disable");
    h.a.settings.set(.files_autosave_enabled, false);
    _ = h.a.tick(start + 1);
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
    try testing.expectEqualStrings("dirty before disable", e.buffer.text());
    h.a.settings.set(.files_autosave_enabled, true);
    edit(e, "retain on conflict");
    _ = h.a.tick(start + 2); // Send.
    _ = h.a.tick(start + 3); // Receive conflict.
    _ = h.a.tick(start + 10);
    try testing.expectEqual(@as(usize, 1), try count(&h, "WriteWorkspaceFile"));
    try testing.expect(e.conflict and e.dirty() and e.error_text != null);
    try testing.expectEqualStrings("retain on conflict", e.buffer.text());
    try testing.expectEqualStrings("hash-original", e.hash);
    editors.requestReload(&h.a, e);
    editors.decide(&h.a, .cancel);
    try testing.expectEqualStrings("retain on conflict", e.buffer.text());
    editors.requestReload(&h.a, e);
    editors.decide(&h.a, .discard);
    _ = h.a.tick(start + 11);
    try testing.expect(!e.dirty() and !e.conflict);
    try testing.expectEqualStrings("original", e.buffer.text());
}

test "file settings Autosave waits for an in-flight acknowledgement before saving newer text" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    const e = try open(&h);
    const start = h.a.now;
    h.a.settings.set(.files_autosave_enabled, true);
    edit(e, "manual snapshot");
    try testing.expect(e.save());
    try testing.expectEqual(@as(usize, 1), try count(&h, "WriteWorkspaceFile"));
    edit(e, "newer unsaved snapshot");
    _ = editors.tick(&h.a, start + 2); // Still awaiting the manual save reply.
    try testing.expectEqual(@as(usize, 1), try count(&h, "WriteWorkspaceFile"));
    _ = h.a.tick(start + 2); // Receive first acknowledgement, then autosave.
    try testing.expectEqual(@as(usize, 2), try count(&h, "WriteWorkspaceFile"));
    const write_id = e.save_id orelse return error.MissingFollowupAutosave;
    var found = false;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (parsed.value.object.get("id").?.integer != write_id) continue;
        const params = parsed.value.object.get("params").?.object;
        try testing.expectEqualStrings("hash-after-save", params.get("expectedContentHash").?.string);
        try testing.expectEqualStrings("newer unsaved snapshot", params.get("text").?.string);
        found = true;
    }
    try testing.expect(found);
    _ = h.a.tick(start + 3);
    try testing.expect(!e.dirty());
}

test "file settings Autosave does not write marked composition or bypass a close decision" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    const e = try open(&h);
    h.t.settle(0.2);
    try testing.expect(e.focused);
    h.a.settings.set(.files_autosave_enabled, true);
    h.t.textOps(&.{.{ .set_marked = .{ .text = "日本", .sel_start = 6, .sel_len = 0 } }});
    try testing.expect(e.composing and e.dirty());
    // The shortcut and close dialog also use Editor.save directly.
    try testing.expect(!e.save());
    h.t.time += 2;
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
    h.t.textOps(&.{.unmark});
    try testing.expect(!e.composing and e.autosave_at != null);
    try testing.expect(h.t.ctx.frame_in != null);
    @import("app_panels.zig").closeTab(&h.a, h.a.panels.active);
    try testing.expectEqual(editors.Intent.tab, h.a.panels.file_close.intent.?);
    h.t.time += 2;
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
    try testing.expectEqualStrings("original日本", e.buffer.text());
    editors.decide(&h.a, .cancel);
    h.t.frame();
    h.t.frame();
    try testing.expectEqual(@as(usize, 1), try count(&h, "WriteWorkspaceFile"));
    try testing.expect(!e.dirty());
}

test "file settings Autosave restores the selection replaced by pointer-canceled composition" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    const e = try open(&h);
    h.t.settle(0.2);
    try testing.expect(e.focused);
    h.a.settings.set(.files_autosave_enabled, true);
    h.t.textOps(&.{ .{ .select = .{ .anchor = 6, .caret = 2 } }, .{ .set_marked = .{ .text = "日本", .sel_start = 6, .sel_len = 0 } } });
    try testing.expectEqualStrings("or日本al", e.buffer.text());
    try testing.expect(e.composing);
    const rect = h.t.ctx.rects.get(e.field) orelse return error.MissingEditorGeometry;
    h.t.click(rect.x + 1, rect.y + 8);
    try testing.expect(e.focused);
    h.t.time += 2;
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
    h.t.typeText("!");
    h.t.time += 2;
    h.t.frame();
    try expectSingleFileWrite(&h, "!original");
    try testing.expectEqualStrings("!original", e.buffer.text());
}

test "file settings Autosave preserves explicit IME insert and unmark of a replacement" {
    for ([_]bool{ false, true }) |commit_by_unmark| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        try connect(&h, writable);
        const e = try open(&h);
        h.t.settle(0.2);
        try testing.expect(e.focused);
        h.a.settings.set(.files_autosave_enabled, true);
        h.t.textOps(&.{ .{ .select = .{ .anchor = 6, .caret = 2 } }, .{ .set_marked = .{ .text = "に", .sel_start = 3, .sel_len = 0 } } });
        h.t.textOps(&.{.{ .set_marked = .{ .text = "日本", .sel_start = 6, .sel_len = 0 } }});
        h.t.time += 2;
        h.t.frame();
        try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
        h.t.textOps(&.{if (commit_by_unmark) .unmark else .{ .insert = "日報" }});
        const rect = h.t.ctx.rects.get(e.field) orelse return error.MissingEditorGeometry;
        h.t.click(rect.x + 1, rect.y + 8);
        h.t.time += 2;
        h.t.frame();
        const expected = if (commit_by_unmark) "or日本al" else "or日報al";
        try expectSingleFileWrite(&h, expected);
        try testing.expectEqualStrings(expected, e.buffer.text());
    }
}

test "file settings Autosave retains an IME commit when a new mark in the same event is canceled" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    const e = try open(&h);
    h.t.settle(0.2);
    try testing.expect(e.focused);
    h.a.settings.set(.files_autosave_enabled, true);
    h.t.textOps(&.{.{ .set_marked = .{ .text = "ni", .sel_start = 2, .sel_len = 0 } }});
    h.t.textOps(&.{ .{ .insert = "你" }, .{ .set_marked = .{ .text = "hao", .sel_start = 3, .sel_len = 0 } } });
    h.t.time += 2;
    h.t.frame();
    try testing.expect(e.composing);
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
    const rect = h.t.ctx.rects.get(e.field) orelse return error.MissingEditorGeometry;
    h.t.click(rect.x + 1, rect.y + 8);
    h.t.textOps(&.{.unmark}); // Unmark with no live mark cannot revive the canceled bytes.
    h.t.time += 2;
    h.t.frame();
    try expectSingleFileWrite(&h, "original你");
    try testing.expectEqualStrings("original你", e.buffer.text());
}

fn expectSingleFileWrite(h: *Harness, expected: []const u8) !void {
    var writes: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (!std.mem.eql(u8, parsed.value.object.get("method").?.string, "WriteWorkspaceFile")) continue;
        writes += 1;
        const params = parsed.value.object.get("params").?.object;
        try testing.expectEqualStrings(expected, params.get("text").?.string);
    }
    try testing.expectEqual(@as(usize, 1), writes);
}

const Completion = struct {
    calls: usize = 0,
    fn done(ctx: *anyopaque) void {
        const self: *@This() = @ptrCast(@alignCast(ctx));
        self.calls += 1;
    }
    fn callback(self: *@This()) editors.Completion {
        return .{ .ctx = self, .func = done };
    }
};

test "file editor open focuses its buffer without stealing a later composer choice" {
    for ([_]bool{ false, true }) |chose_composer| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        try connect(&h, writable);
        h.a.composer.set("preserved composer draft");
        files.openFile(&h.a, "notes.txt");
        const e = h.a.panels.tabs.items[h.a.panels.active].editor.?;
        if (chose_composer) {
            h.a.view.strip.focused = .{ .chat = 0 };
            h.a.view.focus_composer = true;
        }
        _ = h.a.engine.pump();
        h.t.settle(0.2);
        h.press(.{ .key = 'a', .cmd = true });
        h.t.typeText("explicit keyboard edit");
        h.t.settle(0.1);
        if (chose_composer) {
            try testing.expectEqualStrings("original", e.buffer.text());
            try testing.expectEqualStrings("explicit keyboard edit", h.a.composer.text());
        } else {
            try testing.expectEqualStrings("explicit keyboard edit", e.buffer.text());
            try testing.expectEqualStrings("preserved composer draft", h.a.composer.text());
        }
    }
}

test "file editor delayed save ack remains owner revision and target scoped" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    h.a.openChatInTab("b");
    const remote = try open(&h);
    edit(remote, "saved snapshot");
    try testing.expect(remote.save());
    const write_id = remote.save_id.?;
    edit(remote, "later unsaved revision");
    h.a.openChatInTab("a");
    const local = try open(&h); // Also pumps the pending remote ack.
    try testing.expect(remote != local);
    try testing.expect(remote.dirty());
    try testing.expectEqualStrings("later unsaved revision", remote.buffer.text());
    try testing.expectEqualStrings("saved snapshot", remote.baseline);
    try testing.expectEqualStrings("hash-after-save", remote.hash);
    try testing.expect(!local.dirty());
    try testing.expectEqualStrings("original", local.buffer.text());
    var found = false;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (parsed.value.object.get("id").?.integer != write_id) continue;
        const params = parsed.value.object.get("params").?.object;
        try testing.expectEqualStrings("b", params.get("chatId").?.string);
        try testing.expectEqualStrings("remote", params.get("targetDeviceId").?.string);
        try testing.expectEqualStrings("checkout-original", params.get("expectedCheckoutId").?.string);
        try testing.expectEqualStrings("hash-original", params.get("expectedContentHash").?.string);
        try testing.expectEqualStrings("saved snapshot", params.get("text").?.string);
        found = true;
    }
    try testing.expect(found);
    // Replayed/obsolete acknowledgements cannot clean the newer revision.
    const stale = try std.json.Stringify.valueAlloc(testing.allocator, .{ .id = write_id, .ok = .{ .status = "written", .file = .{ .path = "notes.txt", .contentHash = "stale-hash", .size = 1 } } }, .{});
    defer testing.allocator.free(stale);
    try h.a.engine.mux.dispatch(stale);
    try testing.expect(remote.dirty());
    try testing.expectEqualStrings("hash-after-save", remote.hash);
    try testing.expectEqualStrings("a", h.a.selected.?);
}

test "file editor errors conflict and mismatched acknowledgements retain dirty text and content fence" {
    for ([_][]const u8{
        \\{"ReadWorkspaceFile":{"checkoutId":"checkout-original","path":"notes.txt","text":"original","contentHash":"hash-original","size":8,"encoding":"utf8","lineEnding":"lf","truncated":false},"WriteWorkspaceFile":{"$err":"Synthetic disk error"}}
        ,
        \\{"ReadWorkspaceFile":{"checkoutId":"checkout-original","path":"notes.txt","text":"original","contentHash":"hash-original","size":8,"encoding":"utf8","lineEnding":"lf","truncated":false},"WriteWorkspaceFile":{"status":"conflict","reason":"changed","currentContentHash":"external-hash"}}
        ,
        \\{"ReadWorkspaceFile":{"checkoutId":"checkout-original","path":"notes.txt","text":"original","contentHash":"hash-original","size":8,"encoding":"utf8","lineEnding":"lf","truncated":false},"WriteWorkspaceFile":{"status":"written","file":{"path":"different.txt","contentHash":"bad-ack","size":1}}}
    }) |source| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        try connect(&h, source);
        const e = try open(&h);
        edit(e, "retain these edits");
        try testing.expect(e.save());
        _ = h.a.engine.pump();
        try testing.expect(e.dirty());
        try testing.expect(e.pending == null);
        try testing.expect(e.error_text != null);
        try testing.expectEqualStrings("retain these edits", e.buffer.text());
        try testing.expectEqualStrings("hash-original", e.hash);
        if (e.conflict) {
            try testing.expect(!e.save()); // No implicit force-save/rebase.
            editors.requestReload(&h.a, e);
            editors.decide(&h.a, .cancel);
            try testing.expectEqualStrings("retain these edits", e.buffer.text());
        }
    }
}

test "file editor dirty close cancel discard and save wait for actual acknowledgement" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    const e = try open(&h);
    edit(e, "first dirty version");
    var completion: Completion = .{};
    try testing.expect(!editors.requestExit(&h.a, .window, completion.callback()));
    editors.decide(&h.a, .cancel);
    try testing.expect(e.dirty());
    try testing.expectEqual(@as(usize, 0), completion.calls);
    try testing.expect(h.a.panels.file_close.intent == null);
    try testing.expect(!editors.requestExit(&h.a, .quit, completion.callback()));
    editors.decide(&h.a, .save);
    try testing.expect(e.pending != null);
    try testing.expectEqual(@as(usize, 0), completion.calls);
    edit(e, "typed while saving");
    _ = h.a.engine.pump();
    try testing.expectEqual(@as(usize, 0), completion.calls);
    try testing.expect(h.a.panels.file_close.intent == .quit);
    editors.decide(&h.a, .save);
    _ = h.a.engine.pump();
    try testing.expectEqual(@as(usize, 1), completion.calls);
    try testing.expect(!e.dirty());
    try testing.expect(h.a.panels.file_close.intent == null);
    edit(e, "discarded version");
    @import("app_panels.zig").closeTab(&h.a, h.a.panels.active);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    editors.decide(&h.a, .cancel);
    try testing.expectEqualStrings("discarded version", e.buffer.text());
    @import("app_panels.zig").closeTab(&h.a, h.a.panels.active);
    const writes = try count(&h, "WriteWorkspaceFile");
    editors.decide(&h.a, .discard);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expectEqual(writes, try count(&h, "WriteWorkspaceFile"));
}

test "file editor cancel while save is pending never resumes the canceled exit" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    const e = try open(&h);
    edit(e, "saved but exit canceled");
    var completion: Completion = .{};
    try testing.expect(!editors.requestExit(&h.a, .window, completion.callback()));
    editors.decide(&h.a, .save);
    editors.decide(&h.a, .cancel);
    _ = h.a.engine.pump();
    try testing.expectEqual(@as(usize, 0), completion.calls);
    try testing.expect(h.a.panels.file_close.intent == null);
    try testing.expect(!e.dirty());
}

test "file editor exit reveals each actual dirty owner using preserving navigation" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    const first = try open(&h);
    edit(first, "Alpha dirty file");
    h.a.openChatInTab("b");
    const second = try open(&h);
    edit(second, "Beta dirty file");
    h.a.composer.set("Beta parked composer");
    var completion: Completion = .{};
    try testing.expect(!editors.requestExit(&h.a, .quit, completion.callback()));
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expect(h.a.tabs.find("b") != null);
    try testing.expect(h.a.panels.activeTab().?.editor == first);
    editors.decide(&h.a, .discard);
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expect(h.a.panels.activeTab().?.editor == second);
    try testing.expectEqualStrings("Beta parked composer", h.a.composer.text());
    editors.decide(&h.a, .cancel);
    try testing.expect(second.dirty());
    try testing.expectEqual(@as(usize, 0), completion.calls);
    try testing.expect(h.a.tabs.find("a") != null);
    h.a.openChatInTab("a");
    try testing.expect(h.a.panels.activeTab().?.editor == first);
    @import("app_panels.zig").showTab(&h.a, 1);
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expect(h.a.panels.activeTab().?.editor == second);
    try testing.expect(h.a.tabs.find("a") != null);
}

test "file editor blank canvas uses explicit space checkout target and returns to its original pane" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    h.a.newTab();
    h.a.select(null, "local-project");
    const e = try open(&h);
    try testing.expect(e.target.chatId == null);
    try testing.expectEqualStrings("local-project", e.target.spaceId.?);
    try testing.expectEqualStrings("/synthetic/fieldnotes", e.target.checkoutPath.?);
    edit(e, "draft file edits");
    h.a.openChatInTab("b");
    const count_before = h.a.tabs.items.items.len;
    var completion: Completion = .{};
    try testing.expect(!editors.requestExit(&h.a, .window, completion.callback()));
    try testing.expect(h.a.selected == null);
    try testing.expectEqual(count_before, h.a.tabs.items.items.len);
    try testing.expect(h.a.tabs.find("b") != null);
    editors.decide(&h.a, .save);
    _ = h.a.engine.pump();
    try testing.expectEqual(@as(usize, 1), completion.calls);
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (!std.mem.eql(u8, parsed.value.object.get("method").?.string, "WriteWorkspaceFile")) continue;
        const params = parsed.value.object.get("params").?.object;
        try testing.expect(params.get("chatId") == null);
        try testing.expectEqualStrings("local-project", params.get("spaceId").?.string);
        try testing.expectEqualStrings("/synthetic/fieldnotes", params.get("checkoutPath").?.string);
    }
}

test "session parity followup dirty file in another pane does not occupy this blank pane" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    h.a.newTab();
    h.a.select(null, "local-project");
    const e = try open(&h);
    edit(e, "Keep these draft file edits");
    h.a.splitPane(.horizontal);
    const workspace = h.a.tabs.active;
    h.a.openChatInTab("b");
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expectEqual(workspace, h.a.tabs.active);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.focus);
    h.a.focusPane(0);
    try testing.expect(h.a.selected == null);
    try testing.expect(e.dirty());
    try testing.expect(e.matchesCurrent(&h.a));
}

test "file editor closed blank canvas recovers an owner without replacing surviving chat work" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    h.a.newTab();
    h.a.select(null, "local-project");
    const e = try open(&h);
    edit(e, "orphaned draft file edits");
    h.a.closeTab(h.a.tabs.active);
    h.a.openChatInTab("b");
    h.a.composer.set("surviving Beta draft");
    var completion: Completion = .{};
    try testing.expect(!editors.requestExit(&h.a, .window, completion.callback()));
    try testing.expect(h.a.selected == null);
    try testing.expect(h.a.panels.activeTab().?.editor == e);
    try testing.expectEqualStrings("local-project", e.target.spaceId.?);
    try testing.expect(h.a.tabs.find("b") != null);
    editors.decide(&h.a, .cancel);
    h.a.openChatInTab("b");
    try testing.expectEqualStrings("surviving Beta draft", h.a.composer.text());
    try testing.expectEqualStrings("orphaned draft file edits", e.buffer.text());
}

test "file editor failed save keeps a queued exit blocked until explicit discard" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h,
        \\{"ReadWorkspaceFile":{"checkoutId":"checkout-original","path":"notes.txt","text":"original","contentHash":"hash-original","size":8,"encoding":"utf8","lineEnding":"lf","truncated":false},"WriteWorkspaceFile":{"$err":"Synthetic save failure"}}
    );
    const e = try open(&h);
    edit(e, "must not vanish on failed quit save");
    var completion: Completion = .{};
    try testing.expect(!editors.requestExit(&h.a, .quit, completion.callback()));
    editors.decide(&h.a, .save);
    _ = h.a.engine.pump();
    try testing.expectEqual(@as(usize, 0), completion.calls);
    try testing.expect(e.dirty());
    try testing.expect(h.a.panels.file_close.intent == .quit);
    try testing.expectEqualStrings("must not vanish on failed quit save", e.buffer.text());
    editors.decide(&h.a, .discard);
    try testing.expectEqual(@as(usize, 1), completion.calls);
}

test "file editor late reads stay on their captured owner and never overwrite another active file" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h,
        \\{"ReadWorkspaceFile":{"$seq":[{"checkoutId":"checkout-a","path":"notes.txt","text":"Alpha disk snapshot","contentHash":"hash-a","size":19,"encoding":"utf8","lineEnding":"lf","truncated":false},{"checkoutId":"checkout-b","path":"notes.txt","text":"Beta disk snapshot","contentHash":"hash-b","size":18,"encoding":"utf8","lineEnding":"lf","truncated":false}]}}
    );
    files.openFile(&h.a, "notes.txt");
    const first = h.a.panels.tabs.items[h.a.panels.active].editor.?;
    h.a.openChatInTab("b");
    files.openFile(&h.a, "notes.txt");
    const second = h.a.panels.tabs.items[h.a.panels.active].editor.?;
    try testing.expect(first != second);
    _ = h.a.engine.pump();
    try testing.expectEqualStrings("Alpha disk snapshot", first.buffer.text());
    try testing.expectEqualStrings("Beta disk snapshot", second.buffer.text());
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expect(h.a.panels.activeTab().?.editor == second);
}

test "file editor size truncation metadata and encoded line endings remain fenced" {
    for (0..5) |case| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        const source = try std.json.Stringify.valueAlloc(testing.allocator, .{ .ReadWorkspaceFile = .{
            .checkoutId = if (case == 0) "" else "checkout-original",
            .path = "notes.txt",
            .text = "original",
            .contentHash = if (case == 1) "" else "hash-original",
            .size = if (case == 2) editors.limit + 1 else @as(usize, 8),
            .encoding = "utf8",
            .lineEnding = if (case == 3) "mixed" else "lf",
            .truncated = case == 4,
        } }, .{});
        defer testing.allocator.free(source);
        try connect(&h, source);
        files.openFile(&h.a, "notes.txt");
        _ = h.a.engine.pump();
        const e = h.a.panels.tabs.items[h.a.panels.active].editor.?;
        try testing.expect(!e.editable);
        edit(e, "cannot grant authority by typing");
        try testing.expect(!e.save());
        try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
    }
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h,
        \\{"ReadWorkspaceFile":{"checkoutId":"checkout-original","path":"notes.txt","text":"a\nb\n","contentHash":"hash-original","size":9,"encoding":"utf8Bom","lineEnding":"crlf","truncated":false},"WriteWorkspaceFile":{"status":"written","file":{"path":"notes.txt","contentHash":"new-bom-crlf-hash","size":8}}}
    );
    const e = try open(&h);
    edit(e, "new\n");
    try testing.expect(e.save());
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (!std.mem.eql(u8, parsed.value.object.get("method").?.string, "WriteWorkspaceFile")) continue;
        const params = parsed.value.object.get("params").?.object;
        try testing.expectEqualStrings("utf8Bom", params.get("encoding").?.string);
        try testing.expectEqualStrings("crlf", params.get("lineEnding").?.string);
        try testing.expectEqualStrings("new\n", params.get("text").?.string);
    }
    _ = h.a.engine.pump();
    edit(e, "contains\runsupported newline");
    try testing.expect(!e.save());
    const large = try testing.allocator.alloc(u8, editors.limit);
    defer testing.allocator.free(large);
    @memset(large, 'x');
    edit(e, large); // BOM would take it over the authoritative encoded limit.
    try testing.expect(!e.save());
    try testing.expectEqual(@as(usize, 1), try count(&h, "WriteWorkspaceFile"));
}

test "file editor close modal consumes underlying composer input without submitting or changing drafts" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    const e = try open(&h);
    edit(e, "dirty file remains");
    h.a.composer.set("unsent composer remains");
    var completion: Completion = .{};
    try testing.expect(!editors.requestExit(&h.a, .window, completion.callback()));
    h.t.ctx.focus = h.a.view.composer_id;
    h.t.ctx.input.shortcut = .{ .key = @import("nanoui").ui.Shortcut.enter, .cmd = true };
    h.t.ctx.input.key = .enter;
    h.t.ctx.input.chars = "not a hidden edit";
    try testing.expect(editors.keys(&h.t.ctx, &h.a));
    h.t.frame();
    try testing.expectEqualStrings("unsent composer remains", h.a.composer.text());
    try testing.expectEqualStrings("dirty file remains", e.buffer.text());
    try testing.expectEqual(@as(usize, 0), try count(&h, "QueueCommand"));
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
    editors.decide(&h.a, .cancel);
}

test "file editor native window close Cancel Discard Save uses real dirty owners and waits for ack" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    const nanoui = @import("nanoui");
    const objc = nanoui.objc;
    const ui = nanoui.ui;
    const pool = objc.Pool.push();
    defer pool.pop();
    const Native = struct {
        app: *@import("app.zig").App,
        runtime: nanoui.App,
        window: ?*nanoui.Window = null,
        completed: usize = 0,
        fn draw(a: *@import("app.zig").App, c: *ui.Context) void {
            editors.dialog(c, a, @import("theme.zig").colors(true));
        }
        fn finish(ctx: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.completed += 1;
            if (self.window) |window| window.close();
        }
        fn ask(ctx: *anyopaque, _: *nanoui.Window) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            return editors.requestExit(self.app, .window, .{ .ctx = self, .func = finish });
        }
        fn closed(ctx: *anyopaque, _: *nanoui.Window) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.window = null;
        }
        fn init(self: *@This(), a: *@import("app.zig").App) !void {
            const nsapp = objc.msg(objc.Object, objc.class("NSApplication"), "sharedApplication", .{});
            self.* = .{ .app = a, .runtime = .{ .gpa = testing.allocator, .io = testing.io, .options = .{ .quit_on_last_window_closed = false }, .nsapp = nsapp, .delegate = nsapp, .flags = .{ .hidden = true } } };
            self.runtime.running = true;
            self.window = try self.runtime.newWindow(.{
                .visible = false,
                .width = 600,
                .height = 400,
                .should_close = .{ .ctx = self, .func = ask },
                .on_close = .{ .ctx = self, .func = closed },
                .content = .{ .view = .init(a, draw) },
            });
        }
        fn deinit(self: *@This()) void {
            if (self.window) |window| window.close();
            nanoui.runFor(0.1);
            self.runtime.running = false;
            self.runtime.windows.deinit(testing.allocator);
        }
    };
    for ([_]editors.Decision{ .cancel, .discard, .save }) |decision| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        try connect(&h, writable);
        const e = try open(&h);
        edit(e, "native dirty owner");
        var native: Native = undefined;
        try native.init(&h.a);
        defer native.deinit();
        try testing.expectEqual(objc.NO, objc.msg(objc.BOOL, native.window.?.nswindow, "isVisible", .{}));
        objc.msg(void, native.window.?.nswindow, "performClose:", .{@as(?objc.Object, null)});
        try testing.expect(native.window != null);
        try testing.expect(!native.runtime.stopping);
        var modal: ui.Tester = undefined;
        try modal.init(testing.allocator, .init(&h.a, Native.draw), .{ .width = 600, .height = 400, .dark = true });
        defer modal.deinit();
        modal.settle(0.2);
        try modal.clickText(switch (decision) {
            .cancel => "Cancel",
            .discard => "Discard changes",
            .save => "Save changes",
        });
        if (decision == .save) {
            try testing.expect(native.window != null);
            try testing.expect(e.pending != null);
            _ = h.a.engine.pump();
        }
        if (decision == .cancel) {
            try testing.expect(native.window != null);
            try testing.expect(e.dirty());
            try testing.expectEqual(@as(usize, 0), native.completed);
        } else {
            try testing.expect(native.window == null);
            try testing.expectEqual(@as(usize, 1), native.completed);
        }
        try testing.expect(!native.runtime.stopping);
    }
}

test "file editor read-only snapshots and invalid paths never gain write authority" {
    for ([_][]const u8{ "binary", "unsupportedEncoding", "mixedLineEndings", "symlink", "tooLarge", "permissionDenied", "notRegularFile" }) |reason| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        const source = try std.json.Stringify.valueAlloc(testing.allocator, .{ .ReadWorkspaceFile = .{
            .checkoutId = "checkout-original",
            .path = "notes.txt",
            .text = "preview only",
            .contentHash = "hash-original",
            .size = 12,
            .encoding = "utf8",
            .lineEnding = "lf",
            .truncated = false,
            .readOnlyReason = reason,
        } }, .{});
        defer testing.allocator.free(source);
        try connect(&h, source);
        files.openFile(&h.a, "notes.txt");
        _ = h.a.engine.pump();
        const e = h.a.panels.tabs.items[h.a.panels.active].editor.?;
        try testing.expect(!e.editable);
        edit(e, "not authorized");
        try testing.expect(!e.save());
        try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
    }
    for ([_][]const u8{ "", "/absolute", "../escape", "a/../escape", "C:/outside", "a\\..\\outside", "a//b", ".git/config", "a/.GIT/config" }) |path| try testing.expect(!editors.validPath(path));
}

const mode_settings = @import("view_settings.zig");

fn openWorkspaceModePicker(h: *Harness) !void {
    mode_settings.open(&h.a);
    h.t.settle(0.2);
    try h.t.clickText("Appearance");
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Mode preset"));
    // The theme gallery is above this card. clickText uses actual coordinates
    // and does not scroll an offscreen option into view.
    const preset = h.t.findText("Mode preset").?;
    h.t.scroll(780, 500, 250 - preset.y);
    h.t.settle(0.3);
    const visible = h.t.findText("Mode preset").?;
    try testing.expect(visible.y > 40 and visible.y + visible.h < h.t.size.h);
}

test "editor mode is a fourth Appearance choice and opens the Files explorer" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h,
        \\{"ListWorkspaceDirectory":{"entries":[{"path":"survey.txt","name":"survey.txt","kind":"file"}]}}
    );
    try testing.expect(!h.t.hasText("Search files"));
    try openWorkspaceModePicker(&h);
    for ([_][]const u8{ "Zen", "Developer", "Design" }) |label| try testing.expect(h.t.hasText(label));
    try testing.expect(!h.t.hasText("Chat"));
    if (!h.t.hasText("Editor")) return error.MissingEditorModeChoice;
    try h.t.clickText("Editor");
    h.t.settle(0.2);
    try testing.expectEqualStrings("editor", h.a.settings.uiMode().key());
    try h.t.clickText("Back");
    _ = h.a.engine.pump();
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Search files"));
    try testing.expect(h.t.hasText("survey.txt"));
}

test "editor mode gives a text file most of the window" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    // Opening a regular text file never opts a user into the new mode.
    const before = h.a.settings.uiMode();
    const e = try open(&h);
    h.t.settle(0.2);
    try testing.expectEqual(before, h.a.settings.uiMode());
    const standard = h.t.ctx.rects.get(e.field) orelse return error.MissingStandardEditorField;

    h.a.settings.apply("{\"uiMode\":\"editor\"}");
    h.t.settle(0.2);
    const wide = h.t.ctx.rects.get(e.field) orelse return error.MissingWideEditorField;
    try testing.expect(wide.w > h.t.size.w / 2);
    try testing.expect(wide.w > standard.w);

    // The preset supplies a default, not a replacement for an explicit size.
    h.a.settings.setNumber("rightPaneWidth", 600);
    h.t.settle(0.2);
    try testing.expectApproxEqAbs(@as(f32, 600), h.a.view.chrome.host_width, 0.1);
}

test "editor mode status follows caret movement and typing" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.apply("{\"uiMode\":\"editor\"}");
    try connect(&h, writable);
    const e = try open(&h);
    h.t.settle(0.2);
    // Single-line input, so Home is deterministic regardless of the entry caret.
    h.t.key(.home);
    h.t.settle(0.1);
    const at_start = h.t.hasText("Ln 1, Col 1");
    h.t.key(.enter);
    h.t.typeText("abc");
    h.t.settle(0.1);
    try testing.expectEqualStrings("\nabcoriginal", e.buffer.text());
    const after_typing = h.t.hasText("Ln 2, Col 4");
    h.t.key(.left);
    h.t.settle(0.1);
    try testing.expect(at_start);
    try testing.expect(after_typing);
    try testing.expect(h.t.hasText("Ln 2, Col 3"));
    try testing.expect(!h.t.hasText("Ln 2, Col 4"));
}

test "editor mode is restored from the persisted workspace preset" {
    const Store = @import("settings.zig").Store;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/ui-settings.json", .{tmp.sub_path});
    defer testing.allocator.free(path);
    {
        var original: Store = .{ .gpa = testing.allocator, .io = testing.io, .path = try testing.allocator.dupe(u8, path) };
        defer original.deinit();
        original.setText("uiMode", "editor");
    }
    var restored: Store = .{ .gpa = testing.allocator, .io = testing.io, .path = try testing.allocator.dupe(u8, path) };
    defer restored.deinit();
    restored.load();
    try testing.expectEqualStrings("editor", restored.text("uiMode") orelse return error.ModeWasNotPersisted);
    try testing.expectEqualStrings("editor", restored.uiMode().key());
}

test "editor mode opens Markdown source first without changing the existing presets" {
    for ([_][]const u8{ "zen", "developer", "design", "editor" }) |preset| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        h.a.settings.setText("uiMode", preset);
        try connect(&h,
            \\{"ReadWorkspaceFile":{"checkoutId":"checkout-original","path":"notes.md","text":"# Synthetic Markdown","contentHash":"hash-original","size":20,"encoding":"utf8","lineEnding":"lf","truncated":false}}
        );
        files.openFile(&h.a, "notes.md");
        _ = h.a.engine.pump();
        h.t.settle(0.2);
        if (std.mem.eql(u8, preset, "editor")) {
            try testing.expect(h.t.hasText("# Synthetic Markdown"));
            try testing.expect(h.t.hasText("Preview"));
            try h.t.clickText("Preview");
            h.t.settle(0.2);
        }
        try testing.expect(h.t.hasText("Synthetic Markdown"));
        try testing.expect(h.t.hasText("Source"));
        try testing.expect(!h.t.containsText("Ln "));
    }
}

test "editor mode preserves dirty file text when switching away and back" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h, writable);
    h.a.settings.setText("uiMode", "editor");
    const e = try open(&h);
    h.t.settle(0.2);
    h.press(.{ .key = 'a', .cmd = true });
    h.t.typeText("synthetic unsaved text");
    h.t.settle(0.2);
    try testing.expect(e.dirty());

    try openWorkspaceModePicker(&h);
    try h.t.clickText("Developer");
    h.t.settle(0.2);
    try testing.expectEqualStrings("developer", h.a.settings.uiMode().key());
    try h.t.clickText("Back");
    h.t.settle(0.2);
    try testing.expect(!h.t.containsText("Ln "));

    try openWorkspaceModePicker(&h);
    if (!h.t.hasText("Editor")) return error.MissingEditorModeChoice;
    try h.t.clickText("Editor");
    h.t.settle(0.2);
    try h.t.clickText("Back");
    const reopened = try open(&h);
    h.t.settle(0.2);
    try testing.expectEqualStrings("synthetic unsaved text", reopened.buffer.text());
    try testing.expect(reopened.dirty());
    try testing.expect(h.t.hasText("synthetic unsaved text"));
    try testing.expectEqual(@as(usize, 1), try count(&h, "ReadWorkspaceFile"));
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
}

const source_ui = @import("nanoui").ui;

test "editor tools Vim normal visual and insert work without changing the composer" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.editor);
    const e = try openZigSource(&h, "one\ntwo");
    try h.t.clickText("Vim");
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("NORMAL"));
    h.t.typeText("/");
    h.t.typeText("two");
    try testing.expect(h.t.hasText("NORMAL"));
    h.press(.{ .key = source_ui.Shortcut.escape });
    h.t.typeText("ggj0v");
    try testing.expect(h.t.hasText("VISUAL"));
    h.press(.{ .key = source_ui.Shortcut.escape });
    h.t.typeText("0i");
    h.t.typeText("new ");
    try testing.expectEqualStrings("one\nnew two", e.buffer.text());
    try testing.expect(h.t.hasText("INSERT"));
    h.press(.{ .key = source_ui.Shortcut.escape });
    try testing.expect(h.t.hasText("NORMAL"));
}

test "editor tools Vim replace edits whole UTF-8 characters and supports undo beyond 1 KiB" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.editor);
    const tail = "\n" ++ @as([1200]u8, @splat('a'));
    const e = try openZigSource(&h, "猫猫" ++ tail);
    try h.t.clickText("Vim");
    h.t.settle(0.1);
    h.t.typeText("gg2rx");
    try testing.expectEqualStrings("xx" ++ tail, e.buffer.text());
    h.t.typeText("u");
    try testing.expectEqualStrings("猫猫" ++ tail, e.buffer.text());
    h.t.typeText("99999h");
    try testing.expectEqualStrings("猫猫" ++ tail, e.buffer.text());
}

test "editor tools find replace and line jump edit only the open buffer" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.editor);
    const e = try openZigSource(&h, "foo\nfoo");
    h.press(.{ .key = 'f', .cmd = true });
    h.t.typeText("foo");
    try h.t.clickText("Replace");
    h.t.settle(0.1);
    h.t.typeText("bar");
    try h.t.clickText("Replace all");
    try testing.expectEqualStrings("bar\nbar", e.buffer.text());
    try testing.expect(e.dirty());
    h.press(.{ .key = source_ui.Shortcut.escape });
    h.press(.{ .key = 'g', .ctrl = true });
    h.t.typeText("2");
    h.t.textOps(&.{.{ .command = .insert_newline }});
    h.t.settle(0.1);
    try testing.expectEqualStrings("bar\nbar", e.buffer.text());
    try testing.expectEqual(@as(usize, 4), h.t.ctx.focused_text.?.caret);
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
}

test "editor tools live clangd reports an error and clears after edits" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    std.Io.Dir.accessAbsolute(testing.io, "/usr/bin/clangd", .{ .execute = true }) catch return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.editor);
    const e = try openSource(&h, "test.c", "int f(void) { return missing; }\n");
    try h.t.clickText("Live checks");
    h.t.settle(1.2);
    try h.a.workers.group.await(testing.io);
    h.a.workers.drain();
    h.t.settle(0.1);
    try testing.expect(h.t.containsText("missing"));
    try testing.expect(h.t.hasText("1 issue"));
    try testing.expect(std.mem.find(u8, e.analysis.message(), "missing") != null);
    edit(e, "int f(void) { return 1; }\n");
    h.t.advance(0.3);
    try testing.expect(h.a.definition_job == null);
    // Observe the scheduling frame itself: the next tick can already
    // drain a warm server's answer and clear definition_job.
    h.t.time += 0.5;
    h.t.frame();
    try testing.expect(h.a.definition_job != null);
    try h.a.workers.group.await(testing.io);
    h.a.workers.drain();
    h.t.settle(0.1);
    try testing.expect(!h.t.hasText("1 issue"));
    try testing.expect(e.definition_note == null);
    try testing.expect(e.dirty());
}

test "editor tools live clangd reuses one opt-in process until idle" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    std.Io.Dir.accessAbsolute(testing.io, "/usr/bin/clangd", .{ .execute = true }) catch return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.editor);
    const e = try openSource(&h, "session.c", "int f(void) { return missing; }\n");
    h.t.advance(0.8);
    try testing.expect(h.a.definition_job == null);
    try testing.expect(h.a.editor_server.pid() == null);

    try h.t.clickText("Live checks");
    h.t.settle(1.2);
    try h.a.workers.group.await(testing.io);
    h.a.workers.drain();
    h.t.settle(0.1);
    try testing.expect(std.mem.find(u8, e.analysis.message(), "missing") != null);
    const pid = h.a.editor_server.pid() orelse return error.MissingEditorServer;
    try testing.expect(pid > 0);
    try testing.expect(std.c.kill(pid, @fromBackingInt(@intCast(0))) == 0);

    edit(e, "int f(void) { return unresolved; }\n");
    h.t.advance(0.3);
    try testing.expect(h.a.definition_job == null);
    // Observe the scheduling frame itself: the next tick can already
    // drain a warm server's answer and clear definition_job.
    h.t.time += 0.5;
    h.t.frame();
    try testing.expect(h.a.definition_job != null);
    try h.a.workers.group.await(testing.io);
    h.a.workers.drain();
    h.t.settle(0.1);
    try testing.expect(std.mem.find(u8, e.analysis.message(), "unresolved") != null);
    try testing.expect(std.mem.find(u8, e.analysis.message(), "missing") == null);
    try testing.expectEqual(pid, h.a.editor_server.pid() orelse return error.MissingEditorServer);
    try testing.expect(std.c.kill(pid, @fromBackingInt(@intCast(0))) == 0);
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));

    _ = editors.tick(&h.a, h.a.now + 31);
    try testing.expect(h.a.editor_server.pid() == null);
    try testing.expect(std.posix.errno(std.c.kill(pid, @fromBackingInt(@intCast(0)))) == .SRCH);
}

test "editor tools Vim K and gd inspect then jump without inserting commands" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    std.Io.Dir.accessAbsolute(testing.io, "/usr/bin/clangd", .{ .execute = true }) catch return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.editor);
    const before = "int answer(void) { return 42; }\nint main(void) { return ";
    const e = try openSource(&h, "route.c", before ++ "answer(); }\n");
    e.buffer.want_caret = before.len;
    try h.t.clickText("Vim");
    h.t.settle(0.1);
    h.t.textOps(&.{.{ .insert = "K" }});
    try h.a.workers.group.await(testing.io);
    h.a.workers.drain();
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("Dismiss"));
    try testing.expect(std.mem.find(u8, e.analysis.hover(), "answer") != null);
    h.t.typeText("g");
    h.t.typeText("d");
    try h.a.workers.group.await(testing.io);
    h.a.workers.drain();
    h.t.settle(0.1);
    try testing.expectEqual(@as(usize, 4), h.t.ctx.focused_text.?.caret);
    try testing.expect(!e.dirty());
}

test "editor LSP F12 jumps within an unsaved buffer without saving" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    std.Io.Dir.accessAbsolute(testing.io, "/usr/bin/clangd", .{ .execute = true }) catch return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.editor);
    const e = try openSource(&h, "sample.c", "int main(void) {}\n");
    const prefix = "static int ";
    const before = prefix ++ "answer(void) { return 42; }\nint main(void) { return ";
    const text = before ++ "answer(); }\n";
    edit(e, text);
    e.buffer.want_caret = before.len;
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("F12 Definition"));
    try testing.expect(h.a.editor_server.pid() == null);
    h.t.key(.f12);
    try h.a.workers.group.await(testing.io);
    h.a.workers.drain();
    h.t.settle(0.1);
    try testing.expectEqual(@as(usize, prefix.len), h.t.ctx.focused_text.?.caret);
    try testing.expect(h.a.editor_server.pid() == null);
    try testing.expectEqualStrings(text, e.buffer.text());
    try testing.expect(e.dirty());
    try testing.expectEqual(@as(usize, 0), try count(&h, "WriteWorkspaceFile"));
}

test "editor LSP ignores a stale C++ jump after the caret moves" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    std.Io.Dir.accessAbsolute(testing.io, "/usr/bin/clangd", .{ .execute = true }) catch return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.editor);
    const before = "int answer() { return 42; }\nint main() { return ";
    const e = try openSource(&h, "sample.cpp", before ++ "answer(); }\n");
    e.buffer.want_caret = before.len;
    h.t.settle(0.1);
    try testing.expect(h.a.definition_job == null);
    try testing.expect(h.t.shortcut(.{ .key = source_ui.Shortcut.f(12) }));
    try testing.expect(h.a.definition_job != null);
    h.t.textOps(&.{.{ .command = .move_right }});
    try h.a.workers.group.await(testing.io);
    h.a.workers.drain();
    h.t.settle(0.1);
    try testing.expectEqual(@as(usize, before.len + 1), h.t.ctx.focused_text.?.caret);
    try testing.expect(!e.dirty());
}

test "editor LSP is unavailable outside Editor mode or on a remote checkout" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    _ = try openSource(&h, "sample.cpp", "int i;");
    try testing.expect(!h.t.hasText("F12 Definition"));
    h.a.openChat("b", null);
    h.a.settings.applyUiMode(.editor);
    _ = try openSource(&h, "remote.cpp", "int i;");
    try testing.expect(!h.t.hasText("F12 Definition"));
}

fn openZigSource(h: *Harness, text: []const u8) !*Editor {
    return openSource(h, "survey.zig", text);
}

fn openSource(h: *Harness, path: []const u8, text: []const u8) !*Editor {
    const reply = try std.json.Stringify.valueAlloc(testing.allocator, .{ .ReadWorkspaceFile = .{
        .checkoutId = "checkout-original",
        .path = path,
        .text = text,
        .contentHash = "synthetic-source-hash",
        .size = text.len,
        .encoding = "utf8",
        .lineEnding = "lf",
        .truncated = false,
    } }, .{});
    defer testing.allocator.free(reply);
    try connect(h, reply);
    files.openFile(&h.a, path);
    _ = h.a.engine.pump();
    const e = h.a.panels.tabs.items[h.a.panels.active].editor orelse return error.NoEditor;
    try testing.expect(!e.loading and e.editable);
    h.t.settle(0.2);
    return e;
}

const SourceRow = struct {
    text: []const u8,
    rect: source_ui.Rect,
    color: source_ui.Color,
    spans: []const source_ui.Span,
};

fn editorSourceRow(h: *Harness, e: *Editor, line: []const u8) !SourceRow {
    const nodes = h.t.ctx.nodes.items;
    for (nodes) |node| {
        if (node.content != .text or !std.mem.eql(u8, line, node.content.text.str)) continue;
        var parent = node.parent;
        while (parent != std.math.maxInt(u32)) : (parent = nodes[parent].parent) {
            if (nodes[parent].id == e.field) return .{
                .text = node.content.text.str,
                .rect = node.rect,
                .color = node.content.text.color,
                .spans = node.content.text.spans,
            };
        }
    }
    return error.MissingEditableSourceRow;
}

fn sourceTokenIsColored(row: SourceRow, token: []const u8) bool {
    const start = std.mem.indexOf(u8, row.text, token) orelse return false;
    for (row.spans) |span| {
        if (span.start <= start and span.end >= start + token.len) {
            if (span.color) |color| if (!std.meta.eql(color, row.color)) return true;
        }
    }
    return false;
}

test "editor source colors Zig tokens live while Developer stays plain" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.editor);
    const prefix = "const synthetic_route = ";
    const initial = prefix ++ "true;";
    const replacement = "\"River path\"";
    const updated = prefix ++ replacement ++ ";";
    const e = try openZigSource(&h, initial);
    const first = try editorSourceRow(&h, e, initial);
    const colored_initial = sourceTokenIsColored(first, "const") and sourceTokenIsColored(first, "true") and
        !sourceTokenIsColored(first, "synthetic_route");

    // Replace the literal through the same edit ops a native input method sends.
    h.t.textOps(&.{
        .{ .select = .{ .anchor = prefix.len, .caret = initial.len - 1 } },
        .{ .insert = replacement },
        .{ .command = .move_left },
    });
    h.t.settle(0.2);
    try testing.expectEqualStrings(updated, e.buffer.text());
    try testing.expect(e.dirty());
    const focused = h.t.ctx.focused_text orelse return error.MissingEditorFocus;
    try testing.expectEqual(e.field, focused.id);
    try testing.expectEqualStrings(updated, focused.text);
    try testing.expectEqual(@as(usize, prefix.len + replacement.len - 1), focused.caret);
    try testing.expectEqual(focused.caret, focused.anchor);
    const edited = try editorSourceRow(&h, e, updated);
    const colored_edit = sourceTokenIsColored(edited, replacement) and !sourceTokenIsColored(edited, "synthetic_route");

    h.a.settings.applyUiMode(.developer);
    h.t.settle(0.2);
    try testing.expectEqualStrings("developer", h.a.settings.uiMode().key());
    try testing.expectEqualStrings(updated, e.buffer.text());
    const developer = try editorSourceRow(&h, e, updated);
    for (developer.spans) |span| try testing.expect(span.color == null);
    try testing.expect(!h.t.hasText("1"));

    if (!colored_initial) return error.EditorSourceInitialTokensArePlain;
    if (!colored_edit) return error.EditorSourceEditDidNotRecolor;
}

fn expectGutterAt(number: source_ui.Rect, source_row: source_ui.Rect) !void {
    // The label belongs to this row and sits to the left of its text. Neither
    // the gutter width nor the font metrics need to match a fixed value.
    const center = number.y + number.h / 2;
    try testing.expect(number.x + number.w <= source_row.x);
    try testing.expect(center >= source_row.y and center < source_row.y + source_row.h);
}

test "editor source numbers logical lines, not soft wraps" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.editor);
    h.a.settings.set(.files_word_wrap, false);
    const comment = "// Synthetic boardwalk survey: Follow the river past the reeds, then turn north at the stone bridge. " ++
        "Stay on the marked boardwalk across the marsh until the trail returns to the river. " ++
        "Record the water level at the gauge without stepping off the path, then return to the ranger station. " ++
        "Leave any equipment at the station for the next field team.";
    const last = "const synthetic_bank = true;";
    const source = comment ++ "\n\n" ++ last;
    const e = try openZigSource(&h, source);
    const unwrapped = try editorSourceRow(&h, e, last);
    try testing.expect(h.t.hasText(comment));

    h.a.settings.set(.files_word_wrap, true);
    h.t.settle(0.2);
    const wrapped = try editorSourceRow(&h, e, last);
    try testing.expect(!h.t.hasText(comment));
    try testing.expect(wrapped.rect.y > unwrapped.rect.y);
    // The caret gives the source row of the empty line, which has no text node.
    const blank_at = comment.len + 1;
    h.t.textOps(&.{.{ .select = .{ .anchor = blank_at, .caret = blank_at } }});
    h.t.settle(0.2);
    const blank = h.t.ctx.focused_text orelse return error.MissingEditorFocus;
    try testing.expectEqual(blank_at, blank.caret);
    const one = h.t.findText("1") orelse return error.MissingFirstLogicalGutterNumber;
    const two = h.t.findText("2") orelse return error.MissingBlankLineGutterNumber;
    const three = h.t.findText("3") orelse return error.MissingThirdLogicalGutterNumber;
    try testing.expect(one.y < two.y and two.y < three.y);
    try expectGutterAt(two, blank.caret_rect);
    try expectGutterAt(three, wrapped.rect);
    try testing.expect(!h.t.hasText("4"));

    // Insert a real newline before the last line; only a logical edit adds a
    // gutter label. The original wrapped comment still occupies several rows.
    const last_at = source.len - last.len;
    h.t.textOps(&.{
        .{ .select = .{ .anchor = last_at, .caret = last_at } },
        .{ .command = .insert_line_break },
    });
    h.t.settle(0.2);
    try testing.expectEqualStrings(comment ++ "\n\n\n" ++ last, e.buffer.text());
    try testing.expect(h.t.hasText("Ln 4, Col 1"));
    const after = try editorSourceRow(&h, e, last);
    const four = h.t.findText("4") orelse return error.MissingInsertedLogicalGutterNumber;
    try expectGutterAt(four, after.rect);
    try testing.expect(!h.t.hasText("5"));
}

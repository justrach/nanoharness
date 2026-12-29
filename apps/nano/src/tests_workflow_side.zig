//! Side conversations using synthetic projects and the real selection popover.
const std = @import("std");
const testing = std.testing;
const side = @import("workflow_side.zig");
const Harness = @import("tests_ui_tab_strip.zig").Harness;

const passage = "Reuse the index.";
const draft = "Keep the release notes short.";
const answer = "Rebuild it after edits.";
const ask = "Ask in side chat";
const bring_back = "Add to parent draft";

test "workflow side seeds only quoted context with room to type" {
    const text = try side.seed(testing.allocator, "Café\n/zen\nמצוין");
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("> Café\n> /zen\n> מצוין\n\n", text);
}

test "workflow side appends a quoted answer without changing existing bytes" {
    const previous = "  Keep this.  \n";
    const merged = try side.appendAnswer(testing.allocator, previous, "One\nDeux");
    defer testing.allocator.free(merged);
    try testing.expectEqualStrings(previous ++ "\n\n> One\n> Deux", merged);
    const fresh = try side.appendAnswer(testing.allocator, "", "/resume");
    defer testing.allocator.free(fresh);
    try testing.expectEqualStrings("> /resume", fresh);
}

test "workflow side rejects an empty passage or answer" {
    for ([_][]const u8{ "", " \t\r\n" }) |empty| {
        try testing.expectError(error.EmptyPassage, side.seed(testing.allocator, empty));
        try testing.expectError(error.EmptyPassage, side.appendAnswer(testing.allocator, draft, empty));
    }
}

fn apply(h: *Harness, raw: []const u8) !void {
    const frame = try std.json.parseFromSlice(std.json.Value, testing.allocator, raw, .{});
    defer frame.deinit();
    try h.a.transcript.apply(frame.value);
    h.t.settle(1);
}

/// A document reset acknowledges the sent question by its actual message ID.
/// Without that echo the optimistically rendered prompt follows the reply.
fn echoAndAnswer(h: *Harness, reply: []const u8) !void {
    try testing.expectEqual(@as(usize, 1), h.a.pending_sends.items.len);
    const pending = h.a.pending_sends.items[0];
    const raw = try std.json.Stringify.valueAlloc(testing.allocator, .{ .reset = .{
        .{ .id = pending.message, .role = "user", .parts = .{.{ .id = "p", .kind = "text", .text = pending.part.text.items }} },
        .{ .id = "r2", .role = "assistant", .status = "complete", .parts = .{.{ .id = "t", .kind = "text", .text = reply }} },
    } }, .{});
    defer testing.allocator.free(raw);
    try apply(h, raw);
}

fn selectText(h: *Harness, text: []const u8) !void {
    for (h.t.ctx.nodes.items) |node| {
        if (node.content != .text or !std.mem.eql(u8, node.content.text.str, text)) continue;
        const style = node.content.text.style;
        const y = node.rect.y + h.t.ctx.text.lineHeight(style) / 2;
        h.t.drag(node.rect.x, y, node.rect.x + h.t.ctx.text.width(text, style), y);
        h.t.settle(0.2);
        return;
    }
    return error.MissingPassage;
}

fn start(h: *Harness) !void {
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"Mutate":{},"QueueCommand":{},"ListCommands":[],"ListSkills":[]}
    , .{});
    h.a.engine.state = .connected;
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"b","status":"working"}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    // b is the second project, on a different device from the default.
    h.a.openChat("b", null);
    h.a.composer.set(draft);
    try apply(h,
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"t","kind":"text","text":"Review the import."}]},
        \\{"id":"r","role":"assistant","status":"streaming","parts":[{"id":"t","kind":"text","text":"Reuse the index.\n\nUnselected context."}]}]}
    );
    try selectText(h, passage);
    try testing.expect(h.t.hasText("Add to chat"));
    try testing.expect(!h.t.hasText(bring_back));
    try h.t.clickText(ask);
    h.t.settle(1);
}

fn expectNoSend(frames: []const []u8) !void {
    for (frames) |frame| {
        try testing.expect(std.mem.indexOf(u8, frame, "\"Queue") == null);
        try testing.expect(std.mem.indexOf(u8, frame, "\"createChat\"") == null);
    }
}

test "workflow side opens beside a running parent and keeps both drafts" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try start(&h);
    const split = h.a.tabs.layout() orelse return error.NoSidePane;
    try testing.expectEqual(@as(usize, 2), split.panes.items.len);
    try testing.expectEqual(@as(usize, 1), split.focus);
    try testing.expectEqualStrings("b", split.panes.items[0] orelse return error.MissingParent);
    try testing.expect(h.a.selected == null);
    try testing.expectEqualStrings("remote-project", (h.a.newChatSpace() orelse return error.NoProject).id);
    try testing.expectEqualStrings("remote", h.a.draftDevice() orelse return error.NoDevice);
    try testing.expectEqualStrings("> " ++ passage ++ "\n\n", h.a.composer.text());
    h.t.typeText("When does it expire?");
    h.t.settle(0.2);
    h.a.focusPane(0);
    try testing.expectEqualStrings("b", h.a.selected orelse return error.MissingParent);
    try testing.expect(h.a.selectedStatus() == .working);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    h.a.focusPane(1);
    try testing.expectEqualStrings("> " ++ passage ++ "\n\nWhen does it expire?", h.a.composer.text());
    try testing.expectEqual(@as(usize, 0), h.a.pending_sends.items.len);
    try expectNoSend(h.a.engine.sent.items);
}

test "workflow side brings an answer back only by request and keeps later edits" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try start(&h);
    h.t.typeText("When does it expire?");
    h.a.send();
    try testing.expect(h.a.selected != null);
    const sent = h.a.engine.sent.items.len;
    const newer = draft ++ " Include dates.";
    h.a.focusPane(0);
    h.a.composer.set(newer);
    h.a.focusPane(1);
    try echoAndAnswer(&h, answer ++ "\n\nUnrelated notes.");
    h.a.composer.set("Keep this side follow-up.");
    try selectText(&h, answer);
    try testing.expectEqualStrings(newer, h.a.drafts.get("b") orelse return error.LostDraft);
    try testing.expectEqualStrings("b", side.parent(&h.a) orelse return error.MissingParentLink);
    try h.t.clickText(bring_back);
    h.t.settle(1);
    h.a.focusPane(0);
    try testing.expectEqualStrings("b", h.a.selected orelse return error.MissingParent);
    try testing.expectEqualStrings(newer ++ "\n\n> " ++ answer, h.a.composer.text());
    h.a.focusPane(1);
    try testing.expectEqualStrings("Keep this side follow-up.", h.a.composer.text());
    try expectNoSend(h.a.engine.sent.items[sent..]);
}

test "workflow side keeps a sent side chat while its creation syncs" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try start(&h);
    // Initial sync is complete, but the create has not reached WatchChats.
    h.a.chats_synced = true;
    h.t.typeText("When does it expire?");
    h.a.send();
    const id = try testing.allocator.dupe(u8, h.a.selected orelse return error.MissingSide);
    defer testing.allocator.free(id);
    try testing.expect(h.a.findChat(id) == null);
    const sent = h.a.engine.sent.items.len;
    h.a.composer.set("Keep this side follow-up.");
    h.a.focusPane(0);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    h.a.focusPane(1);
    try testing.expectEqualStrings(id, h.a.selected orelse return error.LostPendingSideChat);
    try testing.expectEqualStrings("Keep this side follow-up.", h.a.composer.text());
    try echoAndAnswer(&h, answer);
    try selectText(&h, answer);
    try testing.expect(h.t.hasText(bring_back));
    try expectNoSend(h.a.engine.sent.items[sent..]);
}

test "workflow side keeps a follow-up after the reply beats chat list sync" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try start(&h);
    h.a.chats_synced = true;
    h.t.typeText("When does it expire?");
    h.a.send();
    const id = try testing.allocator.dupe(u8, h.a.selected orelse return error.MissingSide);
    defer testing.allocator.free(id);
    try echoAndAnswer(&h, answer);
    // The optimistic row has retired. WatchChats still has only the parent.
    try testing.expectEqual(@as(usize, 0), h.a.pending_sends.items.len);
    try testing.expect(h.a.findChat(id) == null);
    h.a.composer.set("Keep this follow-up.");
    h.a.focusPane(0);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    h.a.focusPane(1);
    try testing.expectEqualStrings(id, h.a.selected orelse return error.LostAcknowledgedSideChat);
    try testing.expectEqualStrings("Keep this follow-up.", h.a.composer.text());
    try testing.expectEqualStrings("b", side.parent(&h.a) orelse return error.MissingParentLink);
}

test "workflow side ignores a queued action if the user has switched chats" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.composer.set("Draft for Alpha");
    try side.queue(&h.a, .ask, passage);
    h.a.openChat("b", null);
    h.a.composer.set(draft);
    side.settle(&h.a);
    try testing.expectEqualStrings("b", h.a.selected orelse return error.WrongChat);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    try testing.expectEqualStrings("Draft for Alpha", h.a.drafts.get("a") orelse return error.LostDraft);
    try testing.expect(h.a.tabs.layout() == null);
    try expectNoSend(h.a.engine.sent.items);
}

test "workflow side restores the parent of a sent chat without storing prompts" {
    const layout = @import("app_tab_layout.zig");
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try start(&h);
    h.t.typeText("When does it expire?");
    h.a.send();
    const id = h.a.selected orelse return error.MissingSide;
    _ = layout.rememberInMemory(&h.a);
    const saved = h.a.settings.tabLayout() orelse return error.NoLayout;
    try testing.expect(std.mem.indexOf(u8, saved, draft) == null);
    try testing.expect(std.mem.indexOf(u8, saved, passage) == null);

    var restored: @import("app.zig").App = .init(testing.allocator, testing.io, 1);
    defer restored.deinit();
    const raw = try std.fmt.allocPrint(testing.allocator,
        \\[{{"id":"b","title":"Beta"}},{{"id":"{s}","title":"The index"}}]
    , .{id});
    defer testing.allocator.free(raw);
    const list = try std.json.parseFromSlice(std.json.Value, testing.allocator, raw, .{});
    defer list.deinit();
    try restored.chats.replace(list.value);
    _ = restored.settings.updateTabLayout(saved);
    try testing.expect(layout.restore(&restored, false));
    try testing.expectEqualStrings(id, restored.selected orelse return error.MissingSide);
    try testing.expectEqualStrings("b", side.parent(&restored) orelse return error.MissingLink);
}

test "workflow side does not revive a deleted chat while the first send is pending" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try start(&h);
    h.a.tabs_ready = true;
    h.a.chats_synced = true;
    h.a.engine.hold = true;
    h.a.w_chats = .{ .retry_at = h.a.now };
    h.t.settle(1);
    const watch = h.a.w_chats.id orelse return error.MissingChatWatch;
    h.t.typeText("When does it expire?");
    h.a.send();
    const id = try testing.allocator.dupe(u8, h.a.selected orelse return error.MissingSide);
    defer testing.allocator.free(id);
    h.a.focusPane(0);
    const listed = try std.json.Stringify.valueAlloc(testing.allocator, .{ .id = watch, .item = .{
        .{ .id = "b", .title = "Beta" }, .{ .id = id, .title = "The index" },
    } }, .{});
    defer testing.allocator.free(listed);
    try h.a.engine.mux.dispatch(listed);
    try testing.expect(h.a.findChat(id) != null);
    const removed = try std.json.Stringify.valueAlloc(testing.allocator, .{ .id = watch, .item = .{.{ .id = "b", .title = "Beta" }} }, .{});
    defer testing.allocator.free(removed);
    try h.a.engine.mux.dispatch(removed);
    try testing.expect(h.a.findChat(id) == null);
    try testing.expectEqual(@as(usize, 1), h.a.pending_sends.items.len);
    h.a.focusPane(1);
    try testing.expect(h.a.selected == null);
    try testing.expect(side.parent(&h.a) == null);
}

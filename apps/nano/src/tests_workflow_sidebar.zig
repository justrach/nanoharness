//! Synthetic fixtures only. No engine, user settings or timed waits.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const Store = @import("settings.zig").Store;
const wf = @import("workflow_sidebar.zig");
const menu = @import("view_chat_menu.zig");
const theme = @import("theme.zig");
const future = 4_102_444_800_000;

test "workflow sidebar snooze wakes exactly on time" {
    const wake = 10 * std.time.ms_per_hour;
    try testing.expectEqual(wf.Decision.active, wf.decision(null, wake - 1, .idle));
    try testing.expectEqual(wf.Decision.snoozed, wf.decision(wake, wake - 1, .idle));
    try testing.expectEqual(wf.Decision.wake, wf.decision(wake, wake, .idle));
    try testing.expectEqual(wf.Decision.wake, wf.decision(wake, wake + 1, .working));
}

test "workflow sidebar approval question and failure interrupt snooze but progress does not" {
    // Both approval cards and questions are needs_you in session_state.
    for (std.enums.values(@import("session_state.zig").State)) |mark| {
        const expected: wf.Decision = switch (mark) {
            .needs_you, .failed => .wake,
            else => .snoozed,
        };
        try testing.expectEqual(expected, wf.decision(200, 100, mark));
        try testing.expectEqual(wf.Decision.active, wf.decision(null, 100, mark));
    }
}

test "workflow sidebar restart retains group members collapse snooze and project styles" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/settings.json", .{tmp.sub_path});
    defer testing.allocator.free(path);
    {
        var s: Store = .{ .gpa = testing.allocator, .io = testing.io, .path = try testing.allocator.dupe(u8, path) };
        defer s.deinit();
        s.setText("otherSetting", "unchanged");
        try wf.setGroup(&s, "guide", "  航海  ");
        try wf.setGroup(&s, "map", "航海");
        try wf.setCollapsed(&s, "航海", true);
        try wf.setSnooze(&s, "guide", future);
        try wf.setProject(&s, "p1", .{ .icon = .star, .color = .purple });
        try wf.setProject(&s, "p2", .{ .icon = .terminal, .color = .blue });
    }
    var s: Store = .{ .gpa = testing.allocator, .io = testing.io, .path = try testing.allocator.dupe(u8, path) };
    defer s.deinit();
    s.load();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const state = wf.read(arena.allocator(), &s);
    try testing.expectEqualStrings("unchanged", s.text("otherSetting") orelse return error.LostSetting);
    for ([_][]const u8{ "guide", "map" }) |id| {
        try testing.expectEqualStrings("航海", state.groups.map.get(id) orelse return error.MissingGroup);
    }
    try testing.expect(state.collapsed.map.get("航海") orelse false);
    try testing.expectEqual(@as(?i64, future), state.snoozed.map.get("guide"));
    try testing.expectEqual(wf.Project{ .icon = .star, .color = .purple }, state.projects.map.get("p1") orelse return error.MissingProject);
    try testing.expectEqual(wf.Project{ .icon = .terminal, .color = .blue }, state.projects.map.get("p2") orelse return error.MissingProject);
}

test "workflow sidebar invalid group names leave the original group intact" {
    var s: Store = .{ .gpa = testing.allocator, .io = testing.io };
    defer s.deinit();
    s.setText(wf.key, "{\"groups\":{\"map\":\"Launch\"}}");
    for ([_][]const u8{ "", " \t  ", "New\nline" }) |name| {
        try testing.expectError(error.InvalidGroupName, wf.setGroup(&s, "map", name));
    }
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const state = wf.read(arena.allocator(), &s);
    try testing.expectEqualStrings("Launch", state.groups.map.get("map") orelse return error.LostGroup);
}

test "workflow sidebar move ungroup reset and wake now are independent" {
    var s: Store = .{ .gpa = testing.allocator, .io = testing.io };
    defer s.deinit();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "one", "two" }) |id| {
        try wf.setGroup(&s, id, "Rollout");
        try wf.setSnooze(&s, id, future);
        try wf.setProject(&s, id, .{ .icon = .star, .color = .green });
    }
    try wf.setGroup(&s, "one", "Design");
    const moved = wf.read(arena.allocator(), &s);
    try testing.expectEqualStrings("Design", moved.groups.map.get("one") orelse return error.LostGroup);
    try testing.expectEqual(@as(usize, 2), moved.groups.map.count());
    try wf.setSnooze(&s, "one", null);
    try wf.setProject(&s, "one", null);
    try wf.setGroup(&s, "one", null);
    const state = wf.read(arena.allocator(), &s);
    try testing.expect(!state.groups.map.contains("one") and !state.snoozed.map.contains("one") and !state.projects.map.contains("one"));
    try testing.expectEqualStrings("Rollout", state.groups.map.get("two") orelse return error.LostGroup);
    try testing.expectEqual(@as(?i64, future), state.snoozed.map.get("two"));
    try testing.expectEqual(wf.Project{ .icon = .star, .color = .green }, state.projects.map.get("two") orelse return error.MissingProject);
}

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, saved: []const u8) !void {
        theme.registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        errdefer h.a.deinit();
        h.a.offscreen = true;
        h.a.account.scope = .local;
        h.a.settings.applyUiMode(.developer);
        h.a.settings.setText(wf.key, saved);
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        try h.a.spaces.replace(try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(),
            \\[{"id":"p1","deviceId":"studio","path":"/synthetic/Atlas"},{"id":"p2","deviceId":"mobile","path":"/synthetic/Maps"}]
        , .{}));
        try h.a.chats.replace(try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(),
            \\[{"id":"guide","title":"Field guide","spaceId":"p1","deviceId":"studio","archived":false},
            \\ {"id":"map","title":"Route map","spaceId":"p2","deviceId":"mobile","archived":false},
            \\ {"id":"draft","title":"Notes","spaceId":"p1","deviceId":"studio","archived":false}]
        , .{}));
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1180, .height = 800, .theme = theme.ui(false) });
        h.t.settle(0.3);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }
};

test "workflow sidebar chat menu exposes snooze and task group" {
    var h: Harness = undefined;
    try h.init("{}");
    defer h.deinit();
    menu.open(&h.a, "map", .{ .x = 160, .y = 100 });
    h.t.settle(0.3);
    try testing.expect(h.t.containsText("Snooze"));
    try testing.expect(h.t.containsText("Task group"));
}

test "workflow sidebar project menu exposes appearance" {
    var h: Harness = undefined;
    try h.init("{}");
    defer h.deinit();
    @import("view_sidebar_menus.zig").openProjects(&h.a);
    try h.a.view.menus.ctx_id.appendSlice(h.a.gpa, "p1");
    h.a.view.menus.ctx_at = .{ .x = 160, .y = 100 };
    h.t.settle(0.3);
    try testing.expect(h.t.containsText("Project appearance"));
}

test "workflow sidebar wake now restores a hidden chat without stealing focus" {
    var h: Harness = undefined;
    try h.init("{\"snoozed\":{\"map\":4102444800000}}");
    defer h.deinit();
    h.a.openChat("draft", null);
    h.t.settle(0.3);
    try testing.expect(h.t.containsText("Snoozed"));
    try testing.expect(!h.t.hasText("Route map"));
    menu.open(&h.a, "map", .{ .x = 160, .y = 100 });
    h.t.settle(0.3);
    try h.t.clickText("Wake now");
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Route map"));
    try testing.expectEqualStrings("draft", h.a.selected orelse return error.LostFocus);
}

test "workflow sidebar question wakes permanently without selecting its chat" {
    var h: Harness = undefined;
    try h.init("{\"snoozed\":{\"map\":4102444800000}}");
    defer h.deinit();
    h.a.openChat("draft", null);
    h.t.settle(0.3);
    try testing.expect(!h.t.hasText("Route map"));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try h.a.sessions.replace(try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), "[{\"chatId\":\"map\",\"status\":\"awaitingInput\"}]", .{}));
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Route map"));
    try testing.expectEqualStrings("draft", h.a.selected orelse return error.LostFocus);
    try h.a.sessions.replace(try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), "[]", .{}));
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Route map"));
    try testing.expect(!wf.read(arena.allocator(), &h.a.settings).snoozed.map.contains("map"));
}

test "workflow sidebar collapsed cross device task retains urgency and expands both members" {
    var h: Harness = undefined;
    try h.init("{\"groups\":{\"map\":\"Launch\",\"guide\":\"Launch\"},\"collapsed\":{\"Launch\":true}}");
    defer h.deinit();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try h.a.sessions.replace(try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), "[{\"chatId\":\"map\",\"status\":\"awaitingInput\"}]", .{}));
    h.t.settle(0.3);
    try testing.expect(h.t.containsText("Launch"));
    try testing.expect(h.t.containsText("Needs you"));
    try testing.expect(!h.t.hasText("Route map") and !h.t.hasText("Field guide"));
    try testing.expect(h.t.hasText("Notes"));
    for (h.t.ctx.nodes.items) |node| {
        if (node.content == .text and std.mem.startsWith(u8, node.content.text.str, "Launch")) {
            h.t.click(node.rect.x + 5, node.rect.y + node.rect.h / 2);
            break;
        }
    } else return error.MissingGroup;
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Route map") and h.t.hasText("Field guide"));
    try testing.expect(!(wf.read(arena.allocator(), &h.a.settings).collapsed.map.get("Launch") orelse false));
}

test "workflow sidebar edit and reset appearance from the project picker" {
    const S = ui.Shortcut;
    var h: Harness = undefined;
    try h.init(
        \\{"projects":{"p2":{"icon":"terminal","color":"blue"}}}
    );
    defer h.deinit();
    @import("view_sidebar_menus.zig").openProjects(&h.a);
    h.t.settle(0.3);
    try testing.expect(h.t.shortcut(.{ .key = S.down }));
    try testing.expect(h.t.shortcut(.{ .key = S.f(10), .shift = true }));
    h.t.settle(0.3);
    try h.t.clickText("Project appearance");
    h.t.settle(0.3);
    // Move from Folder to Star, then to the second color, Green.
    for ([_]u21{ S.right, S.enter, S.down, S.enter }) |key| {
        try testing.expect(h.t.shortcut(.{ .key = key }));
        h.t.settle(0.1);
    }
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const saved = wf.read(arena.allocator(), &h.a.settings);
    try testing.expectEqual(wf.Project{ .icon = .star, .color = .green }, saved.projects.map.get("p1") orelse return error.MissingProject);
    try h.t.clickText("Reset appearance");
    h.t.settle(0.3);
    const reset = wf.read(arena.allocator(), &h.a.settings);
    try testing.expect(!reset.projects.map.contains("p1"));
    try testing.expectEqual(wf.Project{ .icon = .terminal, .color = .blue }, reset.projects.map.get("p2") orelse return error.MissingProject);
    try testing.expectEqual(null, h.a.view.filter);
}

test "workflow sidebar menu snoozes for one hour and shows the chat in Snoozed" {
    var h: Harness = undefined;
    try h.init("{}");
    defer h.deinit();
    menu.open(&h.a, "map", .{ .x = 160, .y = 100 });
    h.t.settle(0.3);
    try h.t.clickText("Snooze");
    h.t.settle(0.3);
    const start = h.a.nowMs();
    try h.t.clickText("1 hour");
    h.t.settle(0.3);
    const until = h.a.settings.sidebar_workflow.snoozed.map.get("map") orelse return error.NotSnoozed;
    try testing.expect(until >= start + std.time.ms_per_hour and until <= h.a.nowMs() + std.time.ms_per_hour);
    try testing.expect(!h.t.hasText("Route map"));
    try h.t.clickText("Snoozed (1)");
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Route map"));
    try wf.setSnooze(&h.a.settings, "map", 1);
    h.t.settle(0.3);
    try testing.expect(!h.t.containsText("Snoozed"));
    try testing.expect(h.t.hasText("Route map"));
    try testing.expect(!h.a.settings.sidebar_workflow.snoozed.map.contains("map"));
}

test "workflow sidebar create join and leave a task via the chat menu" {
    var h: Harness = undefined;
    try h.init("{}");
    defer h.deinit();
    for ([_][]const u8{ "map", "guide", "map" }, 0..) |id, step| {
        menu.open(&h.a, id, .{ .x = 370, .y = 100 });
        h.t.settle(0.3);
        try h.t.clickText("Task group");
        h.t.settle(0.3);
        switch (step) {
            0 => {
                try h.t.clickText("New task group…");
                h.t.settle(0.3);
                h.t.typeText("Launch");
                h.t.settle(0.3);
                try h.t.clickText("Add to group");
            },
            1 => {
                // Both the sidebar and the chooser contain Launch.
                for (h.t.ctx.nodes.items) |node| {
                    if (node.rect.x > 300 and node.content == .text and std.mem.eql(u8, node.content.text.str, "Launch")) {
                        h.t.click(node.rect.x + 5, node.rect.y + node.rect.h / 2);
                        break;
                    }
                } else return error.MissingChoice;
            },
            else => try h.t.clickText("Remove from group"),
        }
        h.t.settle(0.3);
        try testing.expectEqual(if (step == 1) @as(usize, 2) else 1, h.a.settings.sidebar_workflow.groups.map.count());
    }
    try testing.expectEqualStrings("Launch", h.a.settings.sidebar_workflow.groups.map.get("guide") orelse return error.LostGroup);
}

test "workflow sidebar failed write keeps the old group" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var s: Store = .{ .gpa = testing.allocator, .io = testing.io, .path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/absent/settings.json", .{tmp.sub_path}) };
    defer s.deinit();
    s.setText(wf.key, "{\"groups\":{\"map\":\"Launch\"}}");
    try testing.expectError(error.FileNotFound, wf.setGroup(&s, "map", "Planning"));
    try testing.expectEqualStrings("Launch", s.sidebar_workflow.groups.map.get("map") orelse return error.LostGroup);
}

test "workflow sidebar another window changing a group preserves the latest project style" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/settings.json", .{tmp.sub_path});
    defer testing.allocator.free(path);
    var first: Store = .{ .gpa = testing.allocator, .io = testing.io, .path = try testing.allocator.dupe(u8, path) };
    defer first.deinit();
    try wf.setGroup(&first, "map", "Launch");
    var second: Store = .{ .gpa = testing.allocator, .io = testing.io, .path = try testing.allocator.dupe(u8, path) };
    defer second.deinit();
    second.load();
    const style: wf.Project = .{ .icon = .star, .color = .purple };
    try wf.setProject(&first, "atlas", style);
    try wf.setGroup(&second, "map", "Planning");
    var reopened: Store = .{ .gpa = testing.allocator, .io = testing.io, .path = try testing.allocator.dupe(u8, path) };
    defer reopened.deinit();
    reopened.load();
    try testing.expectEqualStrings("Planning", reopened.sidebar_workflow.groups.map.get("map") orelse return error.LostGroup);
    try testing.expectEqual(style, reopened.sidebar_workflow.projects.map.get("atlas") orelse return error.LostProjectStyle);
}

fn openTaskDialog(h: *Harness) !void {
    menu.open(&h.a, "map", .{ .x = 370, .y = 100 });
    h.t.settle(0.3);
    try h.t.clickText("Task group");
    h.t.settle(0.3);
    try h.t.clickText("New task group…");
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("New task group"));
}

fn dialogPanel(t: *ui.Tester, title: []const u8) !ui.Rect {
    for (t.ctx.nodes.items) |node| {
        if (node.content != .text or !std.mem.eql(u8, node.content.text.str, title)) continue;
        var parent = node.parent;
        while (parent != std.math.maxInt(u32)) {
            const box = t.ctx.node(parent);
            if (box.style.radius > 0 and box.style.border != null) return box.rect;
            parent = box.parent;
        }
    }
    return error.MissingPanel;
}

fn dialogControl(t: *ui.Tester, label: []const u8) !ui.Rect {
    for (t.ctx.a11y_items.items) |item| {
        if (item.hidden or !item.enabled or item.role != .button or !std.mem.eql(u8, item.label, label)) continue;
        const r = t.ctx.node(item.node_index).rect;
        try testing.expect(r.w >= 32 and r.h >= 32);
        return r;
    }
    return error.MissingButton;
}

fn expectNameFocus(t: *ui.Tester) !void {
    for (t.ctx.a11y_items.items) |item| {
        if (item.hidden or item.role != .text_field or item.id != t.ctx.focus) continue;
        try testing.expect(item.enabled and item.label.len != 0);
        const field = t.ctx.node(item.node_index);
        try testing.expect(field.rect.w > 0 and field.rect.h > 0);
        const edge = field.style.border orelse t.ctx.node(field.parent).style.border orelse return error.MissingFocusEdge;
        try testing.expect(edge.a > 0);
        return;
    }
    return error.UnfocusedNameField;
}

test "desktop dialog task group fits a narrow window and both actions remain reachable" {
    var h: Harness = undefined;
    try h.init("{}");
    defer h.deinit();
    try openTaskDialog(&h);
    h.t.typeText("Orchard");
    h.t.resize(320, 520);
    h.t.settle(0.6);
    const panel = try dialogPanel(&h.t, "New task group");
    try testing.expect(panel.x >= 12 and panel.x + panel.w <= 308);
    const cancel = try dialogControl(&h.t, "Cancel");
    const add = try dialogControl(&h.t, "Add to group");
    try testing.expect(cancel.x >= panel.x and cancel.x + cancel.w <= add.x and add.x + add.w <= panel.x + panel.w);
    try testing.expect(cancel.y >= panel.y and cancel.y + cancel.h <= panel.y + panel.h);
    try testing.expect(add.y >= panel.y and add.y + add.h <= panel.y + panel.h);
    try h.t.clickText("Cancel");
    h.t.settle(0.3);
    try testing.expect(h.a.view.dialogs.rename == null and h.a.settings.sidebar_workflow.groups.map.count() == 0);
}

test "desktop dialog task error wraps above the actions and Return saves the corrected name" {
    var h: Harness = undefined;
    try h.init("{}");
    defer h.deinit();
    try openTaskDialog(&h);
    const note = "The group could not be saved. Choose a different name and try again.";
    h.a.view.dialogs.task_error = note;
    h.t.resize(320, 520);
    h.t.settle(0.6);
    const warning = h.t.findText(note) orelse return error.MissingErrorMessage;
    const button = try dialogControl(&h.t, "Cancel");
    try testing.expect(warning.x >= 12 and warning.x + warning.w <= 308);
    try testing.expect(warning.h > 20 and warning.y + warning.h <= button.y);
    try expectNameFocus(&h.t);
    h.t.typeText("Orchard");
    h.t.textOps(&.{.{ .command = .insert_newline }});
    h.t.settle(0.3);
    try testing.expectEqualStrings("Orchard", h.a.settings.sidebar_workflow.groups.map.get("map") orelse return error.GroupNotSaved);
    try testing.expect(h.a.view.dialogs.rename == null);
}

test "desktop dialog project rename gives the focused field a name and Escape cancels" {
    var h: Harness = undefined;
    try h.init("{}");
    defer h.deinit();
    menu.renameSpace(&h.a, h.a.findSpace("p1") orelse return error.ProjectMissing);
    h.t.settle(0.6);
    try testing.expect(h.t.hasText("Rename project"));
    try expectNameFocus(&h.t);
    _ = try dialogControl(&h.t, "Rename");
    try testing.expect(h.t.shortcut(.{ .key = ui.Shortcut.escape }));
    h.t.settle(0.3);
    try testing.expect(h.a.view.dialogs.rename == null);
}

fn focusDialogAction(t: *ui.Tester, label: []const u8) !u64 {
    for (t.ctx.a11y_items.items) |item| {
        if (item.hidden or !item.enabled or item.role != .button or !std.mem.eql(u8, item.label, label)) continue;
        const id = item.id;
        t.ctx.focus = id;
        t.ctx.keyboard_modality = true;
        t.settle(0.2);
        try testing.expectEqual(id, t.ctx.focus);
        return id;
    }
    return error.MissingButton;
}

test "desktop dialog a focused primary action has a contrasting keyboard edge" {
    var h: Harness = undefined;
    try h.init("{}");
    defer h.deinit();
    try openTaskDialog(&h);
    const id = try focusDialogAction(&h.t, "Add to group");
    for (h.t.ctx.nodes.items) |n| {
        if (n.id != id) continue;
        const edge = n.style.border orelse return error.MissingEdge;
        const fill = n.style.background orelse return error.MissingFill;
        try testing.expect(theme.contrast(edge, fill) >= 3);
        return;
    }
    return error.MissingButton;
}

test "desktop dialog Return respects the focused close choice" {
    var h: Harness = undefined;
    try h.init("{}");
    defer h.deinit();
    h.a.view.close_choice = true;
    h.t.settle(0.3);
    _ = try focusDialogAction(&h.t, "Archive it");
    try testing.expect(h.t.shortcut(.{ .key = ui.Shortcut.enter }));
    h.t.settle(0.2);
    try testing.expect(!h.a.view.close_choice);
    try testing.expect(h.a.settings.get(.archive_sessions_on_close));
}

test "desktop dialog editing a rejected group name clears validation without saving" {
    var h: Harness = undefined;
    try h.init("{}");
    defer h.deinit();
    try openTaskDialog(&h);
    try h.t.clickText("Add to group");
    h.t.settle(0.3);
    try testing.expect(h.a.view.dialogs.task_error != null);
    h.t.typeText("Orchard");
    h.t.settle(0.3);
    try testing.expect(h.a.view.dialogs.task_error == null);
    try testing.expect(h.a.view.dialogs.rename != null and !h.a.settings.sidebar_workflow.groups.map.contains("map"));
}

test "desktop dialog a short project picker reveals Reset for keyboard navigation" {
    const S = ui.Shortcut;
    var h: Harness = undefined;
    try h.init(
        \\{"projects":{"p1":{"icon":"star","color":"blue"}}}
    );
    defer h.deinit();
    @import("view_sidebar_menus.zig").openProjects(&h.a);
    h.t.settle(0.3);
    try testing.expect(h.t.shortcut(.{ .key = S.down }));
    try testing.expect(h.t.shortcut(.{ .key = S.f(10), .shift = true }));
    h.t.settle(0.3);
    try h.t.clickText("Project appearance");
    h.t.settle(0.3);
    h.t.resize(420, 190);
    h.t.settle(0.3);
    for (0..2) |_| {
        try testing.expect(h.t.shortcut(.{ .key = S.down }));
        h.t.settle(0.3);
    }
    const r = try dialogControl(&h.t, "Reset appearance");
    try testing.expect(r.y >= 8 and r.y + r.h <= 182);
}

//! Synthetic desktop composer workflows, with isolated storage and scene RPCs.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const App = @import("app.zig").App;
const files = @import("app_attachments.zig");
const workflow = @import("workflow_composer.zig");

const accepted =
    \\{"QueueCommand":{},"Mutate":{},"FocusChat":{}}
;
const rejected =
    \\{"QueueCommand":{"$err":"Synthetic send rejected"},"FocusChat":{}}
;
const visible = &[_][]const u8{ "oak", "elm" };

fn setup(a: *App, replies: []const u8) !void {
    a.* = .init(testing.allocator, testing.io, 1);
    errdefer a.deinit();
    a.offscreen = true;
    a.account.scope = .local;
    a.new_harness = try a.gpa.dupe(u8, "mock");
    a.device_id = try a.gpa.dupe(u8, "fixture");
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, a.gpa, replies, .{});
    a.engine.state = .connected;
    const spaces = try std.json.parseFromSlice(std.json.Value, a.gpa,
        \\[{"id":"park","deviceId":"fixture","path":"/synthetic/park","gitDetected":true},
        \\ {"id":"grove","deviceId":"fixture","path":"/synthetic/grove","gitDetected":true}]
    , .{});
    defer spaces.deinit();
    try a.spaces.replace(spaces.value);
    const chats = try std.json.parseFromSlice(std.json.Value, a.gpa,
        \\[{"id":"oak","spaceId":"park","deviceId":"fixture","title":"Oak survey","config":{"harness":"mock"}},
        \\ {"id":"hidden","archived":true,"spaceId":"park","deviceId":"fixture","title":"Archived survey"},
        \\ {"id":"elm","spaceId":"park","deviceId":"fixture","title":"Elm survey","config":{"harness":"mock"}}]
    , .{});
    defer chats.deinit();
    try a.chats.replace(chats.value);
}

fn settle(a: *App) !void {
    for (0..20) |_| {
        if (!a.engine.pump()) {
            @import("app_send_feedback.zig").reap(a);
            return;
        }
    }
    return error.SceneDidNotSettle;
}

fn runs(a: *const App) usize {
    var n: usize = 0;
    for (a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "QueueCommand") != null) n += 1;
    }
    return n;
}

test "workflow composer stash and writer lock use platform file permissions" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.settings.path = try std.fmt.allocPrint(a.gpa, ".zig-cache/tmp/{s}/settings.json", .{tmp.sub_path});
    a.settings.load();
    a.select("oak", "park");
    a.composer.set("Check the trail");
    try testing.expect(workflow.stash(&a));
    for ([_][]const u8{ "settings.json.drafts", "settings.json.drafts.lock" }) |name| {
        const file = try tmp.dir.openFile(testing.io, name, .{ .mode = .read_write });
        defer file.close(testing.io);
        if (@import("builtin").os.tag != .windows) {
            const st = try file.stat(testing.io);
            try testing.expectEqual(0o600, st.permissions.toMode() & 0o777);
        }
    }
}

test "workflow composer stash restores the selected draft and its attachment after restart" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/settings.json", .{tmp.sub_path});
    defer testing.allocator.free(path);
    const first = "  Check the trail\nمرحبا  ";
    const ref = "/synthetic/uploads/trail.png";
    {
        var a: App = undefined;
        try setup(&a, accepted);
        defer a.deinit();
        a.settings.path = try a.gpa.dupe(u8, path);
        a.settings.load();
        a.select("oak", "park");
        a.composer.set(first);
        try files.attachExisting(&a, ref);
        try testing.expect(workflow.stash(&a));
        try testing.expectEqualStrings("", a.composer.text());
        try testing.expectEqual(0, files.count(&a));
        a.composer.set("Review the map");
        try testing.expect(workflow.stash(&a));
        try testing.expectEqual(2, workflow.count(&a));
        try testing.expectEqual(0, runs(&a));
    }
    var b: App = undefined;
    try setup(&b, accepted);
    defer b.deinit();
    b.settings.path = try b.gpa.dupe(u8, path);
    b.settings.load();
    b.select("elm", "park");
    try testing.expectEqual(0, workflow.count(&b));
    b.select("oak", "park");
    try testing.expectEqual(2, workflow.count(&b));
    try testing.expectEqualStrings("", b.composer.text());
    try testing.expect(workflow.restore(&b, 1));
    try testing.expectEqualStrings(first, b.composer.text());
    try testing.expectEqual(1, files.count(&b));
    try testing.expectEqualStrings(ref, b.attachments.items.items[0].path.?);
    try testing.expectEqual(1, workflow.count(&b));
    files.clear(&b);
    b.composer.clear();
    try testing.expect(workflow.restore(&b, 0));
    try testing.expectEqualStrings("Review the map", b.composer.text());
    try testing.expectEqual(0, files.count(&b));
    try testing.expectEqual(0, workflow.count(&b));
    try testing.expectEqual(0, runs(&b));
}

test "workflow composer attachment-only stash follows the project across tabs" {
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.select(null, "park");
    try files.attachExisting(&a, "/synthetic/uploads/notes.txt");
    try testing.expect(workflow.stash(&a));
    a.addChatTab(true);
    a.select(null, "grove");
    try testing.expectEqual(0, workflow.count(&a));
    try testing.expect(!workflow.restore(&a, 0));
    a.showTab(0);
    try testing.expectEqualStrings("park", a.space.?);
    try testing.expect(workflow.restore(&a, 0));
    try testing.expectEqualStrings("", a.composer.text());
    try testing.expectEqual(1, files.count(&a));
    try testing.expectEqual(0, runs(&a));
}

test "workflow composer restore protects live text and attachment-only edits" {
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.select("oak", "park");
    a.composer.set("Saved prompt");
    try testing.expect(workflow.stash(&a));
    a.composer.set("Still editing");
    try testing.expect(!workflow.restore(&a, 0));
    try testing.expectEqualStrings("Still editing", a.composer.text());
    try testing.expect(a.noticeText() != null);
    a.composer.clear();
    try files.attachExisting(&a, "/synthetic/uploads/current.txt");
    try testing.expect(!workflow.restore(&a, 0));
    try testing.expectEqual(1, files.count(&a));
    try testing.expectEqual(1, workflow.count(&a));
    try testing.expectEqual(0, runs(&a));
}

test "workflow composer incomplete upload cannot be silently dropped by stash" {
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.select("oak", "park");
    a.composer.set("Keep my photo");
    try files.stage(&a, "trail.png", "fixture bytes");
    a.clearNotice();
    try testing.expect(!workflow.stash(&a));
    try testing.expect(a.noticeText() != null);
    try testing.expectEqualStrings("Keep my photo", a.composer.text());
    try testing.expectEqual(1, files.count(&a));
    try testing.expectEqual(0, workflow.count(&a));
}

test "workflow composer failed stash write preserves the only copy" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "blocked", .data = "ordinary file" });
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.settings.path = try std.fmt.allocPrint(a.gpa, ".zig-cache/tmp/{s}/blocked/settings.json", .{tmp.sub_path});
    a.composer.set("Keep this draft");
    a.clearNotice();
    try testing.expect(!workflow.stash(&a));
    try testing.expect(a.noticeText() != null);
    try testing.expectEqualStrings("Keep this draft", a.composer.text());
    try testing.expectEqual(0, workflow.count(&a));
}

test "workflow composer advance requires acceptance and an idle source" {
    try testing.expectEqual(workflow.Destination.draft, workflow.destination(true, true, true));
    try testing.expectEqual(workflow.Destination.next, workflow.destination(false, true, true));
    try testing.expectEqual(workflow.Destination.stay, workflow.destination(false, false, true));
    try testing.expectEqual(workflow.Destination.stay, workflow.destination(false, true, false));
    try testing.expectEqual(workflow.Destination.stay, workflow.destination(true, true, false));
}

test "workflow composer send and advance starts another draft on the same project and base" {
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.select(null, "grove");
    a.new_ref = try a.gpa.dupe(u8, "seasonal");
    a.composer.set("Check the seedlings");
    workflow.sendAndAdvance(&a, visible);
    try settle(&a);
    try testing.expectEqual(1, runs(&a));
    try testing.expect(a.selected == null);
    try testing.expectEqualStrings("grove", a.space.?);
    try testing.expectEqualStrings("seasonal", a.new_ref.?);
    try testing.expectEqualStrings("", a.composer.text());
    try testing.expectEqual(1, a.pending_sends.items.len);
    try testing.expectEqualStrings("Check the seedlings", a.pending_sends.items[0].part.text.items);
}

test "workflow composer send and advance uses the next visible chat only after acceptance" {
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.select("elm", "park");
    a.composer.set("Keep elm draft");
    a.select("oak", "park");
    a.composer.set("Run oak survey");
    workflow.sendAndAdvance(&a, visible);
    try testing.expectEqualStrings("oak", a.selected.?);
    try settle(&a);
    try testing.expectEqual(1, runs(&a));
    try testing.expectEqualStrings("elm", a.selected.?);
    try testing.expectEqualStrings("Keep elm draft", a.composer.text());
    try testing.expectEqualStrings("oak", a.pending_sends.items[0].chat);
}

test "workflow composer send and advance stays on rejection or offline submission" {
    var a: App = undefined;
    try setup(&a, rejected);
    defer a.deinit();
    a.select("oak", "park");
    a.composer.set("Try again");
    workflow.sendAndAdvance(&a, visible);
    try settle(&a);
    try testing.expectEqual(1, runs(&a));
    try testing.expectEqualStrings("oak", a.selected.?);
    try testing.expectEqualStrings("Try again", a.composer.text());
    a.engine.state = .disconnected;
    a.clearNotice();
    workflow.sendAndAdvance(&a, visible);
    try testing.expect(a.noticeText() != null);
    try testing.expectEqual(1, runs(&a));
    try testing.expectEqualStrings("oak", a.selected.?);
    try testing.expectEqualStrings("Try again", a.composer.text());
}

test "workflow composer menu stashes and restores explicitly without submitting" {
    theme.registerFonts();
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.openChat("oak", "park");
    a.composer.set("Count the acorns");
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{
        .width = 1300,
        .height = 840,
        .dark = false,
        .theme = theme.ui(false),
    });
    defer t.deinit();
    t.settle(1);
    try t.clickText("Drafts");
    t.settle(0.3);
    try testing.expect(t.hasText("Send and advance"));
    try t.clickText("Stash prompt");
    t.settle(0.3);
    try testing.expectEqualStrings("", a.composer.text());
    try t.clickText("Drafts");
    t.settle(0.3);
    try t.clickText("Count the acorns");
    t.settle(0.3);
    try testing.expectEqualStrings("Count the acorns", a.composer.text());
    try testing.expectEqual(0, runs(&a));
}

test "workflow composer last visible chat opens a fresh draft in its project" {
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.openChat("elm", "park");
    a.composer.set("Review the canopy");
    workflow.sendAndAdvance(&a, visible);
    try testing.expectEqualStrings("elm", a.selected.?);
    try settle(&a);
    try testing.expectEqual(1, runs(&a));
    try testing.expect(a.selected == null);
    try testing.expectEqualStrings("park", a.space.?);
    try testing.expectEqualStrings("", a.composer.text());
}

test "workflow composer late acceptance leaves new edits in place" {
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.openChat("oak", "park");
    a.composer.set("Review the canopy");
    workflow.sendAndAdvance(&a, visible);
    a.composer.set("Still typing");
    try settle(&a);
    try testing.expectEqualStrings("oak", a.selected.?);
    try testing.expectEqualStrings("Still typing", a.composer.text());
}

test "workflow composer rejected project send restores the exact text and file" {
    var a: App = undefined;
    try setup(&a, rejected);
    defer a.deinit();
    a.select(null, "grove");
    a.composer.set("  Check the seedlings\n");
    try files.attachExisting(&a, "/synthetic/uploads/seedlings.png");
    workflow.sendAndAdvance(&a, visible);
    try settle(&a);
    try testing.expectEqual(1, runs(&a));
    try testing.expect(a.selected == null);
    try testing.expectEqualStrings("grove", a.space.?);
    try testing.expectEqualStrings("  Check the seedlings\n", a.composer.text());
    try testing.expectEqual(1, files.count(&a));
    try testing.expectEqual(0, workflow.count(&a));
}

test "workflow composer stash cancels held sends and comparison consent" {
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.select(null, "grove");
    a.composer.set("/synthetic");
    a.completion.held_send = .{ .text = try a.gpa.dupe(u8, a.composer.text()), .explicit = null };
    a.view.model_picker.comparison.space_id = try a.gpa.dupe(u8, "grove");
    try testing.expect(workflow.stash(&a));
    try testing.expect(a.completion.held_send == null);
    try testing.expect(!a.view.model_picker.comparison.confirmed());
    try testing.expect(workflow.restore(&a, 0));
    try settle(&a);
    try testing.expectEqual(0, runs(&a));
    try testing.expectEqualStrings("/synthetic", a.composer.text());
}

test "workflow composer late rejection survives switching chats when storage is blocked" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "blocked", .data = "ordinary file" });
    var a: App = undefined;
    try setup(&a, rejected);
    defer a.deinit();
    a.select("oak", "park");
    const original = "  Update the trail map\nمرحبا  ";
    a.composer.set(original);
    workflow.sendAndAdvance(&a, visible);
    try testing.expectEqual(1, runs(&a));
    a.select("elm", "park");
    a.composer.set("Leave the elm survey alone");
    a.settings.path = try std.fmt.allocPrint(a.gpa, ".zig-cache/tmp/{s}/blocked/settings.json", .{tmp.sub_path});
    try settle(&a);
    try testing.expectEqualStrings("elm", a.selected orelse return error.LostFocus);
    try testing.expectEqualStrings("Leave the elm survey alone", a.composer.text());
    a.select("oak", "park");
    if (workflow.empty(&a)) try testing.expect(workflow.restore(&a, 0));
    try testing.expectEqualStrings(original, a.composer.text());
    try testing.expectEqual(1, runs(&a));
}

test "workflow composer late acceptance skips a newly snoozed destination" {
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.openChat("oak", "park");
    a.composer.set("Inspect the oaks");
    workflow.sendAndAdvance(&a, visible);
    try @import("workflow_sidebar.zig").setSnooze(&a.settings, "elm", 4_102_444_800_000);
    try settle(&a);
    try testing.expectEqual(1, runs(&a));
    try testing.expectEqualStrings("oak", a.selected orelse return error.LostFocus);
    try testing.expect(a.settings.sidebar_workflow.snoozed.map.contains("elm"));
}

test "workflow composer send and advance survives delayed command discovery" {
    var a: App = undefined;
    try setup(&a,
        \\{"ListCommands":[{"name":"compact","description":"Compact the survey"}],"ListSkills":[],"QueueCommand":{},"FocusChat":{}}
    );
    defer a.deinit();
    a.openChat("oak", "park");
    a.composer.set("/compact");
    workflow.sendAndAdvance(&a, visible);
    try testing.expectEqual(0, runs(&a));
    try testing.expectEqualStrings("oak", a.selected orelse return error.LostFocus);
    try settle(&a);
    try testing.expectEqual(1, runs(&a));
    try testing.expectEqualStrings("oak", a.pending_sends.items[0].chat);
    try testing.expectEqualStrings("elm", a.selected orelse return error.LostFocus);
}

test "workflow composer late acceptance leaves Settings open" {
    var a: App = undefined;
    try setup(&a, accepted);
    defer a.deinit();
    a.openChat("oak", "park");
    a.composer.set("Inspect the oaks");
    workflow.sendAndAdvance(&a, visible);
    @import("view_settings.zig").open(&a);
    try settle(&a);
    try testing.expectEqual(1, runs(&a));
    try testing.expect(a.view.settings_open);
    try testing.expectEqualStrings("oak", a.selected orelse return error.LostFocus);
}

test "workflow composer Drafts popup clears the entire writing surface" {
    theme.registerFonts();
    for ([_]f32{ 1300, 390 }) |width| {
        for ([_][]const u8{ "", "One line\nTwo lines\nThree lines" }) |draft| {
            var a: App = undefined;
            try setup(&a, accepted);
            defer a.deinit();
            a.openChat("oak", "park");
            a.view.sidebar_open = false;
            a.composer.set("Saved prompt");
            try testing.expect(workflow.stash(&a));
            a.composer.set(draft);
            var t: ui.Tester = undefined;
            try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{
                .width = width,
                .height = 684,
                .dark = false,
                .theme = theme.ui(false),
            });
            defer t.deinit();
            t.settle(1);
            const pill = a.view.composer_anchor orelse return error.NoComposer;
            if (draft.len > 0) try testing.expect(pill.h > 49);
            for (t.ctx.a11y_items.items) |item| {
                if (item.role != .button or !std.mem.eql(u8, item.label, "Drafts")) continue;
                const b = t.ctx.node(item.node_index).rect;
                t.click(b.x + b.w / 2, b.y + b.h / 2);
                break;
            } else return error.NoDraftsButton;
            t.settle(0.3);
            try testing.expect(t.hasText("Saved prompt"));
            for (t.ctx.a11y_items.items) |item| {
                if (!std.mem.eql(u8, item.label, "Stash prompt")) continue;
                var i = item.node_index;
                while (i != 0 and !t.ctx.node(i).style.fixed) i = t.ctx.node(i).parent;
                try testing.expect(i != 0);
                const box = t.ctx.node(i).rect;
                try testing.expect(box.x >= 8 and box.x + box.w <= width - 8);
                try testing.expect(box.y >= 8 and box.y + box.h <= pill.y - 4);
                break;
            } else return error.NoDraftsMenu;
            try testing.expectEqualStrings(draft, a.composer.text());
        }
    }
}

test "workflow composer compact footer keeps Drafts reachable without shortening the writing area" {
    theme.registerFonts();
    for ([_]bool{ false, true }) |existing| {
        var a: App = undefined;
        try setup(&a, accepted);
        defer a.deinit();
        if (existing) a.openChat("oak", "park") else a.select(null, "park");
        a.view.sidebar_open = false;
        a.dictation.probed.store(1, .release);
        a.composer.set("Count the acorns");
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{
            .width = 390,
            .height = 684,
            .dark = false,
            .theme = theme.ui(false),
        });
        defer t.deinit();
        t.settle(1);
        const pill = a.view.composer_anchor orelse return error.NoComposer;
        try testing.expectApproxEqAbs(@as(f32, 49), pill.h, 0.01);
        var button: ?ui.Rect = null;
        for (t.ctx.a11y_items.items) |item| {
            if (item.role != .button or !std.mem.eql(u8, item.label, "Drafts")) continue;
            try testing.expect(button == null and item.enabled and !item.hidden);
            button = t.ctx.node(item.node_index).rect;
        }
        const r = button orelse return error.NoDraftsButton;
        try testing.expect(r.y >= pill.y + pill.h and r.x + r.w <= pill.x + pill.w + 0.01);
        t.click(r.x + r.w / 2, r.y + r.h / 2);
        t.settle(0.3);
        try t.clickText("Stash prompt");
        t.settle(0.3);
        try testing.expect(workflow.empty(&a));
        try testing.expectEqual(1, workflow.count(&a));
        try testing.expectEqual(0, runs(&a));
    }
}

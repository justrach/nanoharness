//! Keyboard paths through Settings › Agents, with synthetic devices and held replies.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const page = @import("view_settings_agents.zig");

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        errdefer h.a.deinit();
        h.a.offscreen = true;
        h.a.view.settings_open = true;
        h.a.settings.setSection(.harnesses);
        const devices = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"a","name":"Studio","platform":"macos"},{"id":"b","name":"Bench","platform":"linux"}]
        , .{});
        defer devices.deinit();
        try h.a.devices.replace(devices.value);
        h.a.device_id = try testing.allocator.dupe(u8, "a");
        const agents = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"graff","name":"Graff","enabled":true}]
        , .{});
        defer agents.deinit();
        page.setList(&h.a, agents.value);
        page.setCompact(&h.a, 65);
        page.setAutonomy(&h.a, .{ .autonomy = .workspace, .chosen = true });
        page.setTitles(&h.a, .null);
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{}", .{});
        h.a.engine.state = .connected;
        h.a.engine.hold = true;
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1120, .height = 920 });
        h.t.settle(0.1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn sent(h: *Harness, fragment: []const u8) usize {
        var n: usize = 0;
        for (h.a.engine.sent.items) |frame| {
            if (std.mem.indexOf(u8, frame, fragment) != null) n += 1;
        }
        return n;
    }

    fn tabs(h: *Harness, id: u64) usize {
        return std.mem.count(u64, h.t.ctx.last_focusable_ids.items, &.{id});
    }

    fn trigger(h: *Harness, name: []const u8, enabled: bool) !void {
        for (h.t.ctx.a11y_items.items) |item| {
            if (item.role != .button and item.role != .menu_button) continue;
            if (!std.mem.startsWith(u8, item.label, name)) continue;
            if (item.label.len > name.len and std.ascii.isAlphabetic(item.label[name.len])) continue;
            try testing.expectEqual(enabled, item.enabled);
            try testing.expectEqual(@as(usize, @intFromBool(enabled)), h.tabs(item.id));
            if (enabled) {
                h.t.ctx.focus = item.id;
                h.t.ctx.keyboard_modality = true;
            }
            return;
        }
        std.debug.print("Missing trigger for {s}\n", .{name});
        return error.MissingTrigger;
    }

    fn radio(h: *Harness, label: []const u8) !ui.A11yItem {
        for (h.t.ctx.a11y_items.items) |item| {
            if (item.role == .radio_button and std.mem.eql(u8, item.label, label)) return item;
        }
        std.debug.print("Missing radio for {s}\n", .{label});
        return error.MissingRadio;
    }

    /// Enter the group at its single Tab stop. A custom percentage has no matching preset.
    fn focusGroup(h: *Harness, labels: []const []const u8, selected: ?[]const u8) !void {
        var stops: usize = 0;
        for (labels) |label| {
            const item = try h.radio(label);
            const chosen = if (selected) |s| std.mem.eql(u8, label, s) else false;
            try testing.expectEqual(chosen, item.selected);
            const n = h.tabs(item.id);
            if (chosen) try testing.expectEqual(@as(usize, 1), n);
            if (n > 0) {
                try testing.expect(item.enabled);
                h.t.ctx.focus = item.id;
                h.t.ctx.keyboard_modality = true;
            }
            stops += n;
        }
        try testing.expectEqual(@as(usize, 1), stops);
    }

    fn shortcut(h: *Harness, key: u21) void {
        _ = h.t.shortcut(.{ .key = key });
        h.t.settle(0.1);
    }
};

test "Agents keyboard: device opens, cancels, then switches with Down and Return" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = &h.a.view.agents;
    try h.trigger("Device", true);
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expect(p.device_menu and h.t.hasText("Bench"));
    h.shortcut(ui.Shortcut.escape);
    try testing.expect(h.a.view.settings_open and !p.device_menu and p.target == null);
    h.shortcut(' ');
    try testing.expect(p.device_menu);
    h.shortcut(ui.Shortcut.down);
    try testing.expect(p.target == null);
    h.shortcut(ui.Shortcut.enter);
    try testing.expect(!p.device_menu);
    try testing.expectEqualStrings("b", p.target orelse return error.NoDevice);
}

test "Agents keyboard: title harness picker handles Escape before Settings and saves once" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = &h.a.view.agents;
    try h.trigger("Title model", false);
    try h.trigger("Title harness", true);
    h.shortcut(' ');
    try testing.expectEqual(@as(?bool, false), p.title_menu);
    h.shortcut(ui.Shortcut.escape);
    try testing.expect(h.a.view.settings_open and p.title_menu == null);
    h.t.key(.enter);
    h.t.settle(0.1);
    h.shortcut(ui.Shortcut.down);
    try testing.expectEqual(@as(usize, 0), h.sent("SetTitleSettings"));
    h.shortcut(ui.Shortcut.enter);
    try testing.expect(p.title_menu == null and p.title_saving);
    try testing.expectEqual(@as(usize, 1), h.sent("SetTitleSettings"));
    try testing.expectEqual(@as(usize, 1), h.sent("\"harness\":\"graff\""));
    try h.trigger("Title harness", false);
}

test "Agents keyboard: title model picker chooses the model for its harness" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = &h.a.view.agents;
    p.title_harness = .graff;
    p.title_models = .init(testing.allocator);
    const models = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"demo-small","label":"Demo Small"}]
    , .{});
    defer models.deinit();
    try p.title_models.?.replace(models.value);
    p.models = .ready;
    h.t.settle(0.1);
    try h.trigger("Title model", true);
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expectEqual(@as(?bool, true), p.title_menu);
    h.shortcut(ui.Shortcut.down);
    h.shortcut(ui.Shortcut.enter);
    try testing.expect(p.title_menu == null);
    try testing.expectEqual(@as(usize, 1), h.sent("SetTitleSettings"));
    try testing.expectEqual(@as(usize, 1), h.sent("\"harness\":\"graff\""));
    try testing.expectEqual(@as(usize, 1), h.sent("\"model\":\"demo-small\""));
}

test "Agents keyboard: autonomy moves focus before committing once with Space" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.focusGroup(&.{ "Read only", "Workspace", "Full access" }, "Workspace");
    h.t.key(.left);
    try testing.expectEqual((try h.radio("Read only")).id, h.t.ctx.focus);
    try testing.expect((try h.radio("Workspace")).selected);
    try testing.expectEqual(@as(usize, 0), h.sent("SetAutonomy"));
    h.shortcut(' ');
    try testing.expectEqual(@as(usize, 1), h.sent("SetAutonomy"));
    try testing.expectEqual(@as(usize, 1), h.sent("\"autonomy\":\"read-only\""));
    try testing.expect(!(try h.radio("Read only")).enabled);
    try testing.expectEqual(@as(usize, 0), h.tabs((try h.radio("Workspace")).id));
}

test "Agents keyboard: compact context preserves custom choice until Enter" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.focusGroup(&.{ "Default (80%)", "50%", "60%", "70%", "75%", "85%", "90%" }, null);
    h.t.key(.end);
    try testing.expectEqual((try h.radio("90%")).id, h.t.ctx.focus);
    h.t.key(.home);
    h.t.key(.right);
    try testing.expectEqual((try h.radio("50%")).id, h.t.ctx.focus);
    try testing.expect(h.t.hasText("Currently 65%, set on this device."));
    try testing.expectEqual(@as(usize, 0), h.sent("SetGraffCompactAt"));
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expectEqual(@as(usize, 1), h.sent("SetGraffCompactAt"));
    try testing.expectEqual(@as(usize, 1), h.sent("\"pct\":50"));
    try testing.expect(!(try h.radio("50%")).enabled);
}

test "Agents keyboard: NanoAttention context skips unavailable RAM and locks when running" {
    if (comptime @import("builtin").os.tag != .macos) return;
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = &h.a.view.agents;
    const status = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"platformSupported":true,"ramSupported":true,"totalRamGb":32,"context":8192,"maxContext":16384,"state":"stopped"}
    , .{});
    defer status.deinit();
    page.setFlintStatus(&h.a, status.value);
    h.t.settle(0.1);
    const labels = [_][]const u8{ "8K", "16K", "32K", "64K", "128K" };
    try h.focusGroup(&labels, "8K");
    for (labels[2..]) |label| try testing.expect(!(try h.radio(label)).enabled);
    h.t.key(.end);
    try testing.expectEqual((try h.radio("16K")).id, h.t.ctx.focus);
    try testing.expectEqual(@as(?u32, 8192), p.flint_context);
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expectEqual(@as(?u32, 16384), p.flint_context);
    p.flint_status.state = .running;
    h.t.settle(0.1);
    for (labels) |label| {
        const item = try h.radio(label);
        try testing.expect(!item.enabled);
        try testing.expectEqual(@as(usize, 0), h.tabs(item.id));
    }
}

test "Agents keyboard: a short window reveals the title trigger and its open choices" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(1120, 540);
    h.t.settle(0.2);
    try h.trigger("Title harness", true);
    const id = h.t.ctx.focus;
    const before = h.t.ctx.rects.get(id) orelse return error.MissingTitleTrigger;
    try testing.expect(before.y + before.h > h.t.size.h);
    h.t.settle(0.2);
    const focused = h.t.ctx.rects.get(id) orelse return error.MissingTitleTrigger;
    try testing.expect(focused.y >= 0 and focused.y + focused.h <= h.t.size.h);
    h.t.key(.enter);
    h.t.settle(0.2);
    try testing.expectEqual(@as(?bool, false), h.a.view.agents.title_menu);
    const trigger = h.t.ctx.rects.get(id) orelse return error.MissingTitleTrigger;
    // The catalog above this trigger also contains a row called Graff.
    var bottom = trigger.y + trigger.h;
    for ([_][]const u8{ "Automatic", "Graff" }) |label| {
        for (h.t.ctx.nodes.items) |node| {
            if (node.rect.y < bottom or node.content != .text or !std.mem.eql(u8, node.content.text.str, label)) continue;
            bottom = node.rect.y + node.rect.h;
            try testing.expect(node.rect.y >= 0 and bottom <= h.t.size.h);
            break;
        } else return error.MissingTitleChoice;
    }
}

test "Agents keyboard: Tab leaves the device menu without redirecting the next action" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = &h.a.view.agents;
    try h.trigger("Device", true);
    const trigger = h.t.ctx.focus;
    h.shortcut(ui.Shortcut.enter);
    try testing.expect(p.device_menu);
    h.shortcut(ui.Shortcut.down);
    h.t.key(.tab);
    h.t.settle(0.1);
    try testing.expect(h.t.ctx.focus != 0 and h.t.ctx.focus != trigger);
    try testing.expect(!p.device_menu);
    try testing.expect(p.target == null and h.a.view.settings_open);
    try testing.expectEqual(@as(usize, 0), h.sent("ListHarnesses"));
}

test "Agents keyboard: Tab dismisses the title menu without saving the highlighted choice" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = &h.a.view.agents;
    try h.trigger("Title harness", true);
    const trigger = h.t.ctx.focus;
    h.shortcut(ui.Shortcut.enter);
    try testing.expectEqual(@as(?bool, false), p.title_menu);
    h.shortcut(ui.Shortcut.down);
    h.t.key(.tab);
    h.t.settle(0.1);
    try testing.expect(h.t.ctx.focus != 0 and h.t.ctx.focus != trigger);
    try testing.expect(p.title_menu == null and h.a.view.settings_open);
    try testing.expectEqual(@as(usize, 0), h.sent("SetTitleSettings"));
}

test "Agents keyboard: raw Escape backs out of each chooser without leaving Settings" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = &h.a.view.agents;
    for ([_][]const u8{ "Title harness", "Device" }) |label| {
        try h.trigger(label, true);
        const trigger = h.t.ctx.focus;
        h.t.key(.enter);
        h.t.settle(0.1);
        try testing.expect(p.device_menu or p.title_menu != null);
        h.t.key(.escape);
        h.t.settle(0.1);
        try testing.expect(h.a.view.settings_open and !p.device_menu and p.title_menu == null);
        try testing.expectEqual(trigger, h.t.ctx.focus);
    }
    try testing.expectEqual(@as(usize, 0), h.sent("SetTitleSettings"));
    try testing.expectEqual(@as(usize, 0), h.sent("ListHarnesses"));
}

test "Agents keyboard: raw Return chooses a device after a Down shortcut" {
    // Windows and GTK offer plain Down as a shortcut but send Return as a raw key.
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.trigger("Device", true);
    h.t.key(.enter);
    h.t.settle(0.1);
    h.shortcut(ui.Shortcut.down);
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expect(!h.a.view.agents.device_menu);
    try testing.expectEqualStrings("b", h.a.view.agents.target orelse return error.NoDevice);
}

test "Agents keyboard: typed Space chooses the highlighted title harness" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.trigger("Title harness", true);
    h.t.typeText(" ");
    h.t.settle(0.1);
    try testing.expectEqual(@as(?bool, false), h.a.view.agents.title_menu);
    h.shortcut(ui.Shortcut.down);
    h.t.typeText(" ");
    h.t.settle(0.1);
    try testing.expect(h.a.view.agents.title_menu == null);
    try testing.expectEqual(@as(usize, 1), h.sent("SetTitleSettings"));
    try testing.expectEqual(@as(usize, 1), h.sent("\"harness\":\"graff\""));
}

test "Agents keyboard: a short window reveals the explanation below Access" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(1120, 540);
    h.t.settle(0.2);
    // Access is near the top. Start at the bottom so the keyboard must
    // bring the active option and its explanation back into view.
    h.t.scroll(800, 420, -5000);
    h.t.settle(0.3);
    const before = h.t.ctx.rects.get((try h.radio("Workspace")).id) orelse return error.MissingAutonomy;
    try testing.expect(before.y + before.h < 0);
    try h.focusGroup(&.{ "Read only", "Workspace", "Full access" }, "Workspace");
    h.t.settle(0.2);
    h.t.key(.left);
    h.t.settle(0.2);
    try testing.expectEqual((try h.radio("Read only")).id, h.t.ctx.focus);
    const radio = h.t.ctx.rects.get(h.t.ctx.focus) orelse return error.MissingAutonomy;
    try testing.expect(radio.y >= 0 and radio.y + radio.h <= h.t.size.h);
    const note = h.a.view.agents.autonomy_level.blurb();
    for (h.t.ctx.nodes.items) |node| {
        if (node.content != .text or !std.mem.eql(u8, node.content.text.str, note)) continue;
        try testing.expect(node.rect.y >= radio.y + radio.h and node.rect.y + node.rect.h <= h.t.size.h);
        break;
    } else return error.MissingAutonomyNote;
    try testing.expectEqual(@as(usize, 0), h.sent("SetAutonomy"));
}

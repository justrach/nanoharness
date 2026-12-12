//! Menus as the best desktop tools have them, driven headlessly on made-up
//! projects, chats, devices and models: one lit row, which is the row
//! Return picks, whether the pointer or the keys put it there; a list that
//! holds still under the pointer; and every menu answers the keyboard.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const S = ui.Shortcut;
const testing = std.testing;

const spaces =
    \\[{"id":"sp-quokka","deviceId":"dev-1","path":"/work/quokka","gitDetected":true,"name":"Quokka Lab"},
    \\ {"id":"sp-wombat","deviceId":"dev-1","path":"/work/wombat","gitDetected":false,"name":"Wombat Den"}]
;

const chats =
    \\[{"id":"a","deviceId":"dev-1","title":"Alpha","archived":false,"lastMessageAt":"2026-10-03T00:00:00Z","createdAt":"2026-10-01T00:00:00Z"},
    \\ {"id":"b","deviceId":"dev-1","title":"Beta","archived":false,"lastMessageAt":"2026-10-02T00:00:00Z","createdAt":"2026-10-02T00:00:00Z"}]
;

const devices =
    \\[{"id":"dev-1","name":"Studio","platform":"macos","lastSeenAt":null},
    \\ {"id":"dev-2","name":"Laptop","platform":"macos","lastSeenAt":null}]
;

const Harness = struct {
    a: App,
    t: ui.Tester,

    const Options = struct { width: f32 = 1200, height: f32 = 780, sidebar: bool = true };

    fn init(h: *Harness, o: Options) !void {
        theme.registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = true;
        h.a.account.scope = .local;
        h.a.view.sidebar_open = o.sidebar;
        const sp = try std.json.parseFromSlice(std.json.Value, testing.allocator, spaces, .{});
        defer sp.deinit();
        try h.a.spaces.replace(sp.value);
        const ch = try std.json.parseFromSlice(std.json.Value, testing.allocator, chats, .{});
        defer ch.deinit();
        try h.a.chats.replace(ch.value);
        const dv = try std.json.parseFromSlice(std.json.Value, testing.allocator, devices, .{});
        defer dv.deinit();
        try h.a.devices.replace(dv.value);
        h.a.device_id = try testing.allocator.dupe(u8, "dev-1");
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = o.width, .height = o.height, .dark = true, .theme = theme.ui(true) });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn press(h: *Harness, key: u21) void {
        _ = h.t.shortcut(.{ .key = key });
        h.t.settle(0.3);
    }

    /// Moves the pointer onto the last place `s` is drawn (over everything
    /// else, a menu's row), as a person would.
    fn hover(h: *Harness, s: []const u8) !void {
        const r = lastText(&h.t, s) orelse return error.TextNotFound;
        h.t.moveTo(r.x + @min(r.w / 2, 12), r.y + r.h / 2);
        h.t.settle(0.3);
    }
};

/// The last place `s` is drawn: a menu's, over the page.
fn lastText(t: *ui.Tester, s: []const u8) ?ui.Rect {
    var at: ?ui.Rect = null;
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, s)) {
            at = n.rect;
        },
        else => {},
    };
    return at;
}

fn same(x: ui.Color, y: ui.Color) bool {
    return @abs(x.r - y.r) < 0.01 and @abs(x.g - y.g) < 0.01 and @abs(x.b - y.b) < 0.01 and @abs(x.a - y.a) < 0.01;
}

/// Boxes (`h` tall, when given) filled with `fill` inside `area`.
fn litRows(t: *ui.Tester, area: ui.Rect, h: ?f32, fill: ui.Color) usize {
    var n: usize = 0;
    for (t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (h) |want| if (@abs(r.h - want) > 0.5) continue;
        if (r.x < area.x or r.x + r.w > area.x + area.w + 0.5 or r.y < area.y or r.y + r.h > area.y + area.h + 0.5) continue;
        if (node.style.background) |bg| if (same(bg, fill)) {
            n += 1;
        };
    }
    return n;
}

// Item 1: one lit row, the one Return picks.

test "menu craft: the project filter's Return picks the project under the pointer" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    const menus = @import("view_sidebar_menus.zig");
    menus.openProjects(&h.a);
    h.t.settle(0.3);
    try testing.expect(h.a.view.filter_menu);
    try h.hover("Wombat Den");
    h.press(S.enter);
    try testing.expect(!h.a.view.filter_menu);
    try testing.expectEqualStrings("sp-wombat", h.a.view.filter orelse return error.NoFilter);
}

test "menu craft: a view submenu's Return picks the row under the pointer, the current one only checked" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    const menus = @import("view_sidebar_menus.zig");
    const settings = @import("settings.zig");
    try testing.expectEqual(settings.Sort.last_updated, h.a.settings.sort());
    menus.openView(&h.a);
    h.t.settle(0.3);
    try h.hover("Sort");
    try testing.expect(h.a.view.menus.open != null);
    try h.hover("Created");
    // One lit row in the submenu: Created under the pointer, not Last called too.
    const sub = h.a.view.menus.sub_rect orelse return error.NoSubmenu;
    try testing.expectEqual(@as(usize, 1), litRows(&h.t, sub, null, theme.colors(true).selected));
    h.press(S.enter);
    try testing.expectEqual(settings.Sort.created, h.a.settings.sort());
}

test "menu craft: the view menu's Workspace switches take the pointer's row and Return" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    const menus = @import("view_sidebar_menus.zig");
    const was = h.a.settings.hierarchyProfile().partEnabled(.prompt_rail);
    menus.openView(&h.a);
    h.t.settle(0.3);
    try h.hover("Prompt rail");
    h.press(S.enter);
    try testing.expectEqual(!was, h.a.settings.hierarchyProfile().partEnabled(.prompt_rail));
}

test "menu craft: the slash menu's Return accepts the command under the pointer" {
    // The fixture of tests_composer_completion.zig: a scene engine with two
    // made-up commands and a skill.
    theme.registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.dark = true;
    a.offscreen = true;
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[ {"id":"completion-chat","deviceId":"local","title":"Synthetic completion","config":{"harness":"mock"},"cwd":"/synthetic/completion","archived":false} ]
    , .{});
    defer parsed.deinit();
    try a.chats.replace(parsed.value);
    a.device_id = try testing.allocator.dupe(u8, "local");
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"ListCommands":[{"name":"goal","description":"Synthetic goal command"},{"name":"compact","description":"Compact the synthetic context"}],"ListSkills":[{"name":"review","path":"/synthetic/skills/review.md","description":"Synthetic review skill","enabled":true}],"FocusChat":{},"Mutate":{}}
    , .{});
    a.engine.state = .connected;
    a.openChat("completion-chat", null);
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = true });
    defer t.deinit();
    t.settle(2);
    a.composer.set("/");
    a.composer.want_caret = 1;
    a.view.focus_composer = true;
    for (0..2) |_| {
        _ = a.engine.pump();
        t.ctx.changed = true;
        t.settle(2);
    }
    // Rows: /goal, /compact, then the rest. The pointer rests on the second.
    const r = lastText(&t, "Compact the synthetic context") orelse return error.TextNotFound;
    t.moveTo(r.x + 8, r.y + r.h / 2);
    t.settle(0.3);
    try testing.expectEqual(@as(usize, 1), a.completion.active);
    const before = (lastText(&t, "Compact the synthetic context") orelse return error.TextNotFound).y;
    try testing.expectEqual(r.y, before);
    _ = t.shortcut(.{ .key = S.enter });
    t.settle(0.3);
    try testing.expect(std.mem.startsWith(u8, a.composer.text(), "/compact"));
}

test "menu craft: the palette's narrow list and chat history open the row under the pointer" {
    const palette = @import("view_palette.zig");
    for ([_]palette.Navigation{ .preserve_tabs, .chat_history }) |nav| {
        var h: Harness = undefined;
        try h.init(.{ .width = 600, .sidebar = false });
        defer h.deinit();
        h.a.openChat("a", null);
        h.t.settle(0.3);
        palette.toggle(&h.a, nav);
        h.t.settle(0.3);
        try testing.expect(h.a.view.palette.open);
        try h.hover("Beta");
        h.press(S.enter);
        try testing.expect(!h.a.view.palette.open);
        try testing.expectEqualStrings("b", h.a.selected orelse return error.NothingSelected);
    }
}

test "menu craft: the model picker lights one row, the pointer's, and shows the current model's check" {
    const catalog =
        \\[{"id":"openai/synthetic-fast","label":"Synthetic Fast","description":"128k context","maker":"openai","billing":"credits","reasoningLevels":["low","high"]},
        \\ {"id":"openai/synthetic-max","label":"Synthetic Max","description":"256k context","maker":"openai","billing":"credits","reasoningLevels":["high","max"]},
        \\ {"id":"openai/synthetic-mini","label":"Synthetic Mini","description":"64k context","maker":"openai","billing":"credits","reasoningLevels":["low","high"]}]
    ;
    var h: Harness = undefined;
    try h.init(.{ .width = 900, .height = 750, .sidebar = false });
    defer h.deinit();
    try pickerFixture(&h, catalog);
    // The current model is the first; the pointer rests on the second.
    try h.hover("Synthetic Max");
    const list = h.t.ctx.rects.get(h.a.view.model_picker.scroll_id) orelse return error.NoList;
    try testing.expectEqual(@as(usize, 1), litRows(&h.t, list, 34, theme.colors(true).selected));
    h.press(S.enter);
    try testing.expectEqualStrings("openai/synthetic-max", (h.a.view.model_picker.stage orelse return error.NotStaged).model);
}

fn pickerFixture(h: *Harness, catalog: []const u8) !void {
    h.a.new_harness = try testing.allocator.dupe(u8, "graff");
    h.a.models_for = try testing.allocator.dupe(u8, "graff");
    const agents = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"graff","name":"graff","enabled":true}, {"id":"codex","name":"Codex","enabled":true}]
    , .{});
    defer agents.deinit();
    try h.a.harnesses.replace(agents.value);
    const models = try std.json.parseFromSlice(std.json.Value, testing.allocator, catalog, .{});
    defer models.deinit();
    try h.a.models.replace(models.value);
    h.t.settle(0.3);
    h.a.togglePicker();
    h.t.settle(1);
    try testing.expect(h.a.picker != .none);
}

// Item 3: the Starred list holds still while the picker is open.

test "menu craft: unstarring a Starred row leaves it in place, hollow, until the picker opens again" {
    const catalog =
        \\[{"id":"openai/synthetic-fast","label":"Synthetic Fast","description":"128k context","maker":"openai","billing":"credits"},
        \\ {"id":"openai/synthetic-max","label":"Synthetic Max","description":"256k context","maker":"openai","billing":"credits"}]
    ;
    var h: Harness = undefined;
    try h.init(.{ .width = 900, .height = 750, .sidebar = false });
    defer h.deinit();
    try pickerFixture(&h, catalog);
    const p = &h.a.view.model_picker;
    p.toggleFavorite(testing.allocator, "graff", "openai/synthetic-fast");
    p.toggleFavorite(testing.allocator, "graff", "openai/synthetic-max");
    try h.t.clickText("Starred");
    h.t.settle(0.5);
    try testing.expect(p.starred);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const models = @import("model_picker.zig");
    const before = try models.rows(&h.a, arena.allocator());
    try testing.expectEqual(@as(usize, 2), before.len);
    try testing.expectEqualStrings("openai/synthetic-fast", before[0].model.id);
    // Unstar the first: the next row must not slide under the pointer.
    p.toggleFavorite(testing.allocator, "graff", "openai/synthetic-fast");
    h.t.settle(0.3);
    const after = try models.rows(&h.a, arena.allocator());
    try testing.expectEqual(@as(usize, 2), after.len);
    try testing.expectEqualStrings("openai/synthetic-fast", after[0].model.id);
    try testing.expect(!p.favorite("graff", "openai/synthetic-fast"));
    // Starred again from where it sits, it keeps its place.
    p.toggleFavorite(testing.allocator, "graff", "openai/synthetic-fast");
    const again = try models.rows(&h.a, arena.allocator());
    try testing.expectEqualStrings("openai/synthetic-fast", again[0].model.id);
    // Unstarred and reopened, the list regroups.
    p.toggleFavorite(testing.allocator, "graff", "openai/synthetic-fast");
    h.a.togglePicker();
    h.t.settle(1);
    h.a.togglePicker();
    h.t.settle(1);
    p.starred = true;
    const reopened = try models.rows(&h.a, arena.allocator());
    try testing.expectEqual(@as(usize, 1), reopened.len);
    try testing.expectEqualStrings("openai/synthetic-max", reopened[0].model.id);
}

// Item 4: the row's "…" closes the menu it opened.

test "menu craft: a second click on a session row's menu button closes its menu" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    const row = lastText(&h.t, "Beta") orelse return error.TextNotFound;
    h.t.moveTo(row.x + 4, row.y + row.h / 2);
    h.t.settle(0.3);
    // The menu button: the rightmost 18-point box across the hovered row.
    var button: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |n| {
        const r = n.rect;
        if (@abs(r.w - 18) > 0.5 or @abs(r.h - 18) > 0.5) continue;
        if (r.y > row.y + row.h + 4 or r.y + r.h < row.y - 4 or r.x > 400) continue;
        if (button == null or r.x > button.?.x) button = r;
    }
    const b = button orelse return error.NoMenuButton;
    h.t.click(b.x + b.w / 2, b.y + b.h / 2);
    h.t.settle(0.3);
    try testing.expect(h.a.view.chat_menu.open);
    h.t.click(b.x + b.w / 2, b.y + b.h / 2);
    h.t.settle(0.3);
    try testing.expect(!h.a.view.chat_menu.open);
}

// Item 2: every menu answers Up, Down, Return and Escape.

test "menu craft: the view menu's keys reach the mode control first" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    const menus = @import("view_sidebar_menus.zig");
    h.a.settings.applyUiMode(.developer);
    h.t.settle(0.3);
    menus.openView(&h.a);
    h.t.settle(0.3);
    h.press(S.down);
    h.press(S.enter);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.zen, h.a.settings.uiMode());
}

test "menu craft: the view menu's stops run top to bottom as drawn" {
    const menus = @import("view_sidebar_menus.zig");
    for ([_]bool{ false, true }) |zen| for ([_]bool{ false, true }) |compact| {
        const n = menus.viewKeyCount(zen, compact);
        try testing.expectEqual(@import("motion_rules.zig").UiMode.zen, menus.viewStop(zen, compact, 0).?.mode);
        try testing.expectEqual(@import("motion_rules.zig").UiMode.editor, menus.viewStop(zen, compact, 3).?.mode);
        try testing.expectEqual(@import("motion_rules.zig").MovingPart.open_workspaces_tree, menus.viewStop(zen, compact, 4).?.part);
        try testing.expectEqual(@as(usize, 0), menus.viewStop(zen, compact, 8).?.group);
        try testing.expect(menus.viewStop(zen, compact, n - 1).? == .appearance);
        try testing.expect(menus.viewStop(zen, compact, n) == null);
        if (!zen) try testing.expect(menus.viewStop(zen, compact, 11).? == .compact);
        try testing.expectEqual(menus.Choice.archived, menus.viewStop(zen, compact, n - 2).?.display);
    };
}

test "menu craft: a project's own menu answers Down and Return, and Escape closes it alone" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    const menus = @import("view_sidebar_menus.zig");
    menus.openProjects(&h.a);
    h.t.settle(0.3);
    const r = lastText(&h.t, "Wombat Den") orelse return error.TextNotFound;
    h.t.secondaryClick(r.x + 4, r.y + r.h / 2);
    h.t.settle(0.3);
    try testing.expect(h.a.view.menus.ctx_at != null);
    h.press(S.escape);
    try testing.expect(h.a.view.menus.ctx_at == null);
    try testing.expect(h.a.view.filter_menu);
    const again = lastText(&h.t, "Wombat Den") orelse return error.TextNotFound;
    h.t.secondaryClick(again.x + 4, again.y + again.h / 2);
    h.t.settle(0.3);
    try testing.expect(h.a.view.menus.ctx_at != null);
    h.press(S.down);
    h.press(S.enter);
    try testing.expect(h.a.view.dialogs.rename != null);
    try testing.expect(h.a.view.dialogs.space);
}

test "menu craft: the theme menu answers the pointer and the keys with one lit row" {
    const themes = @import("themes.zig");
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.settings.setSection(.appearance);
    @import("view_settings.zig").open(&h.a);
    h.t.settle(0.5);
    const was = try testing.allocator.dupe(u8, h.a.settings.themeId(false));
    defer testing.allocator.free(was);
    h.a.view.theme_menu = false;
    h.a.view.theme_anchor = .{ .x = 600, .y = 120, .w = 200, .h = 28 };
    h.t.settle(0.3);
    // Down from the theme in use, Return: the next one.
    h.press(S.down);
    h.press(S.enter);
    try testing.expect(h.a.view.theme_menu == null);
    try testing.expect(!std.mem.eql(u8, was, h.a.settings.themeId(false)));
    // The pointer's row is the one Return picks.
    h.a.view.theme_menu = false;
    h.t.settle(0.3);
    var target: ?*const themes.Variant = null;
    for (themes.all()) |*v| if (!v.dark and !std.mem.eql(u8, v.id, h.a.settings.themeId(false))) {
        target = v;
        break;
    };
    const v = target orelse return error.NoOtherTheme;
    try h.hover(v.name);
    h.press(S.enter);
    try testing.expectEqualStrings(v.id, h.a.settings.themeId(false));
}

test "menu craft: the Agents and Accounts pages' device menus answer Down and Return" {
    {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        h.a.settings.setSection(.harnesses);
        @import("view_settings.zig").open(&h.a);
        h.t.settle(0.5);
        h.a.view.agents.device_menu = true;
        h.a.view.agents.device_anchor = .{ .x = 600, .y = 120, .w = 200, .h = 28 };
        h.t.settle(0.3);
        try testing.expect(h.t.hasText("Laptop"));
        // From this device, the one in use, down to the other.
        h.press(S.down);
        h.press(S.enter);
        try testing.expect(!h.a.view.agents.device_menu);
        try testing.expectEqualStrings("dev-2", h.a.view.agents.target orelse return error.NoTarget);
    }
    {
        var h: Harness = undefined;
        try h.init(.{});
        defer h.deinit();
        h.a.settings.setSection(.agents);
        @import("view_settings.zig").open(&h.a);
        h.t.settle(0.5);
        h.a.view.accounts.menu = true;
        h.a.view.accounts.menu_anchor = .{ .x = 600, .y = 120, .w = 200, .h = 28 };
        h.t.settle(0.3);
        try testing.expect(h.t.hasText("Laptop"));
        h.press(S.down);
        h.press(S.enter);
        try testing.expect(!h.a.view.accounts.menu);
        try testing.expectEqualStrings("dev-2", h.a.view.accounts.target orelse return error.NoTarget);
    }
}

test "menu craft: the diff scope menu answers Down and Return, and closes on Escape" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    const panels = @import("app_panels.zig");
    h.a.panels.scope_menu = true;
    h.a.panels.scope_anchor = .{ .x = 700, .y = 120, .w = 120, .h = 24 };
    h.t.settle(0.3);
    h.press(S.escape);
    try testing.expect(!h.a.panels.scope_menu);
    h.a.panels.scope_menu = true;
    h.t.settle(0.3);
    try testing.expectEqual(panels.Scope.workingTree, h.a.panels.scope);
    h.press(S.down);
    h.press(S.enter);
    try testing.expect(!h.a.panels.scope_menu);
    try testing.expectEqual(panels.Scope.branch, h.a.panels.scope);
}

test "menu craft: the project actions menu answers Down and Return" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    h.a.actions.menu = true;
    h.a.actions.anchor = .{ .x = 700, .y = 120, .w = 120, .h = 24 };
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Add action"));
    h.press(S.down);
    h.press(S.enter);
    try testing.expect(h.a.actions.editor != null);
}

// Item 5: a menu row shows the shortcut its action has, as bound.

test "menu craft: a row's shortcut badge follows the user's binding and the platform" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    const mk = @import("view_menu_kit.zig");
    const shortcuts = @import("shortcuts.zig");
    var buf: [64]u8 = undefined;
    var want: [64]u8 = undefined;
    try testing.expectEqualStrings(shortcuts.platformBadge(&want, "mod-t"), mk.bindingBadge(&buf, &h.a.settings, "newSession"));
    for (shortcuts.all) |sc| if (sc.slot == null and std.mem.eql(u8, sc.key, "newSession")) h.a.settings.setCombo(sc, "mod-shift-y");
    try testing.expectEqualStrings(shortcuts.platformBadge(&want, "mod-shift-y"), mk.bindingBadge(&buf, &h.a.settings, "newSession"));
    // Unbound by default: no badge.
    try testing.expectEqualStrings("", mk.bindingBadge(&buf, &h.a.settings, "splitTerminalDown"));
    try testing.expectEqualStrings("", mk.bindingBadge(&buf, &h.a.settings, "noSuchShortcut"));

    // The panel menu's New tab shows it at the row's right end.
    const strip = @import("view_tab_strip.zig");
    strip.open(&h.a, .panel, .{ .chat = 0 }, .{ .x = 800, .y = 10, .w = 40, .h = 28 });
    h.t.settle(0.3);
    const row = lastText(&h.t, "New tab") orelse return error.TextNotFound;
    const badge = shortcuts.platformBadge(&want, "mod-shift-y");
    // Key glyphs are drawn in the system font as their own run: look for the
    // badge's last ASCII run beside the label.
    var tail_at: usize = badge.len;
    while (tail_at > 0 and badge[tail_at - 1] < 0x80) tail_at -= 1;
    const tail = badge[tail_at..];
    var found = false;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, tail) and n.rect.x > row.x + row.w and @abs((n.rect.y + n.rect.h / 2) - (row.y + row.h / 2)) < 4) {
            found = true;
        },
        else => {},
    };
    try testing.expect(found);
}

test "menu craft: a shortcut badge leaves its row's label whole" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    @import("view_sidebar_menus.zig").openProjects(&h.a);
    h.t.settle(0.3);
    // The label's clipping box must hold all of it: the badge takes the
    // row's spare room, not half the label's.
    var label: ?usize = null;
    for (h.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "New project")) {
            label = i;
        },
        else => {},
    };
    const at = label orelse return error.TextNotFound;
    const text = h.t.ctx.nodes.items[at];
    const box = h.t.ctx.nodes.items[text.parent];
    try testing.expect(box.rect.w + 0.5 >= text.rect.w);
}

// Item 6: the branch menu filters, and scrolls to the keys' row.

test "menu craft: the branch menu's filter ranks matches and drops Default branch" {
    const menus = @import("view_menus.zig");
    const refs = [_][]const u8{ "main", "release/v2", "feature/remain", "develop" };
    const all = try menus.branchRows(testing.allocator, &refs, "");
    defer testing.allocator.free(all);
    try testing.expectEqual(@as(usize, 5), all.len);
    try testing.expect(all[0] == null);
    const rel = try menus.branchRows(testing.allocator, &refs, "rel");
    defer testing.allocator.free(rel);
    try testing.expectEqual(@as(usize, 1), rel.len);
    try testing.expectEqual(@as(?usize, 1), rel[0]);
    const main = try menus.branchRows(testing.allocator, &refs, "main");
    defer testing.allocator.free(main);
    try testing.expectEqual(@as(?usize, 0), main[0]);
}

fn branchFixture(h: *Harness, n: usize) !void {
    for (0..n) |i| {
        var buf: [48]u8 = undefined;
        try h.a.view.refs.append(h.a.gpa, try h.a.gpa.dupe(u8, try std.fmt.bufPrint(&buf, "feature/branch-{d:0>4}", .{i})));
    }
    try h.a.view.refs.append(h.a.gpa, try h.a.gpa.dupe(u8, "release/synthetic"));
    h.a.view.ref_anchor = .{ .x = 300, .y = 700, .w = 120, .h = 24 };
    h.a.view.ref_menu = true;
    h.t.settle(0.3);
}

test "menu craft: typing in the branch menu filters it, and Return picks the first match" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try branchFixture(&h, 1200);
    try testing.expect(h.t.hasText("Default branch"));
    h.t.typeText("release");
    h.t.settle(0.3);
    try testing.expect(!h.t.hasText("Default branch"));
    try testing.expect(h.t.hasText("release/synthetic"));
    try testing.expectEqual(@as(usize, 0), h.a.view.header_menu_cursor);
    h.press(S.enter);
    try testing.expect(!h.a.view.ref_menu);
    try testing.expectEqualStrings("release/synthetic", h.a.new_ref orelse return error.NoRef);
}

test "menu craft: the branch menu's search holds still while typing filters it" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try branchFixture(&h, 8);
    const before = lastText(&h.t, "Search branches…") orelse return error.TextNotFound;
    h.t.typeText("release");
    h.t.settle(0.3);
    // The field the keys are in doesn't move under the caret as the list
    // shrinks; the rows that are left keep the room below it.
    const after = lastText(&h.t, "release") orelse return error.TextNotFound;
    try testing.expectApproxEqAbs(before.y, after.y, 1);
}

test "menu craft: the keys' row in a long branch list scrolls into view" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    try branchFixture(&h, 1200);
    // Up from the first row wraps to the last, far below the window.
    h.press(S.up);
    try testing.expect(h.t.hasText("release/synthetic"));
}

// Item 8: an account that can't be switched says why.

test "menu craft: an account that can't be switched says so" {
    const usage = @import("view_account_usage.zig");
    try testing.expect(usage.lockedReason(.{ .id = "x", .harness = "cursor", .switchable = false }) != null);
    try testing.expect(usage.lockedReason(.{ .id = "x", .harness = "cursor", .switchable = false, .active = true }) == null);
    try testing.expect(usage.lockedReason(.{ .id = "x", .harness = "codex", .switchable = true }) == null);
}

test "menu craft: the usage menu's caption keeps the card to its rows' height" {
    var h: Harness = undefined;
    try h.init(.{});
    defer h.deinit();
    const ch = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"u","deviceId":"dev-1","title":"Usage chat","archived":false,"config":{"harness":"claude-code","model":"anthropic/synthetic"}}]
    , .{});
    defer ch.deinit();
    try h.a.chats.replace(ch.value);
    h.a.openChatInTab("u");
    const accts = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"accounts":[
        \\  {"id":"a1","harness":"claude-code","email":"ada@example.com","planLabel":"Max","active":true,"switchable":true},
        \\  {"id":"a2","harness":"claude-code","email":"bea@example.com","planLabel":"Pro","active":false,"switchable":true},
        \\  {"id":"a3","harness":"claude-code","email":null,"displayName":"Kit","active":false,"switchable":false}]}
    , .{});
    defer accts.deinit();
    @import("view_settings_accounts.zig").setSnapshot(&h.a, accts.value);
    h.a.view.account_usage.open = true;
    h.t.settle(1);
    try testing.expect(h.t.hasText("CodeGraff can't switch to this account."));
    // Three rows and a heading: well under 260 points, not the window's height.
    const card = h.a.view.account_usage.card orelse return error.NoCard;
    try testing.expect(card.h < 260);
}

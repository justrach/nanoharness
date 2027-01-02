//! Real settings search with an offscreen workspace and synthetic preferences.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const Section = @import("settings.zig").Section;
const view = @import("view_settings.zig");
const agents = @import("view_settings_agents.zig");

fn open(h: *Harness) !void {
    try h.init(false);
    h.a.settings.setSection(.files);
    view.open(&h.a);
    h.t.resize(900, 540);
    h.t.settle(0.3);
}

fn typeQuery(h: *Harness, text: []const u8) void {
    h.t.typeText(text);
    h.t.settle(0.1);
}

fn press(h: *Harness, key: u21) void {
    _ = h.t.shortcut(.{ .key = key });
    h.t.settle(0.3);
}

/// The renderer keeps offscreen text in the tree. Check the actual page
/// viewport, excluding the result in the rail and any clipped heading.
fn visibleHeading(h: *Harness, section: Section, label: []const u8) !void {
    try testing.expect(h.a.view.settings_open);
    try testing.expectEqual(section, h.a.settings.section);
    try testing.expectEqualStrings("", h.a.view.settings_search.text());
    const nodes = h.t.ctx.nodes.items;
    for (nodes) |node| {
        if (node.content != .text or !std.mem.eql(u8, node.content.text.str, label)) continue;
        const r = node.rect;
        if (r.x < h.a.view.sidebar_width) continue;
        try testing.expect(r.h > 0 and r.y >= 0 and r.y + r.h <= h.t.ctx.size.h);
        var parent = node.parent;
        while (parent != std.math.maxInt(u32)) : (parent = nodes[parent].parent) {
            const ancestor = nodes[parent];
            if (!ancestor.style.scroll) continue;
            try testing.expect(r.y >= ancestor.rect.y and r.y + r.h <= ancestor.rect.y + ancestor.rect.h);
            return;
        }
    }
    std.debug.print("Missing page heading {s}\n", .{label});
    return error.MissingPageHeading;
}

test "settings discovery: profile and provider labels keep saved sections and preferences" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    try testing.expect(h.t.hasText("Profile & sync"));
    try testing.expect(h.t.hasText("Provider accounts"));
    try testing.expect(h.t.hasText("Agents & tools"));
    for ([_]Section{ .account, .agents }, [_][]const u8{ "account", "agents" }) |section, key| {
        try testing.expectEqualStrings(key, section.key());
        try testing.expectEqual(@as(?Section, section), Section.fromKey(key));
        var buf: [96]u8 = undefined;
        h.a.settings.apply(try std.fmt.bufPrint(&buf,
            \\{{"settingsSection":"{s}","filesWordWrap":true}}
        , .{key}));
        h.t.settle(0.3);
        try visibleHeading(&h, section, if (section == .account) "Profile & sync" else "Provider accounts");
        try testing.expect(h.a.settings.get(.files_word_wrap));
    }
}

test "settings discovery: Down opens provider accounts and Command F then Down Up opens the profile" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    typeQuery(&h, "account");
    const field = h.t.ctx.focus;
    try testing.expect(field != 0);
    press(&h, ui.Shortcut.down);
    try testing.expectEqual(field, h.t.ctx.focus);
    try testing.expectEqual(Section.files, h.a.settings.section);
    press(&h, ui.Shortcut.enter);
    try visibleHeading(&h, .agents, "Provider accounts");
    h.t.ctx.focus = 0;
    h.press(.{ .key = 'f', .cmd = true });
    typeQuery(&h, "account");
    try testing.expectEqualStrings("account", h.a.view.settings_search.text());
    press(&h, ui.Shortcut.down);
    press(&h, ui.Shortcut.up);
    press(&h, ui.Shortcut.enter);
    try visibleHeading(&h, .account, "Profile & sync");
}

test "settings discovery: editing the query resets selection even when both results still match" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    typeQuery(&h, "acc");
    try testing.expect(h.t.hasText("Profile & sync") and h.t.hasText("Provider accounts"));
    press(&h, ui.Shortcut.down);
    typeQuery(&h, "ount");
    try testing.expectEqualStrings("account", h.a.view.settings_search.text());
    press(&h, ui.Shortcut.enter);
    try visibleHeading(&h, .account, "Profile & sync");
}

test "settings discovery: Return on no matches stays put and Escape clears before closing" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    typeQuery(&h, "zzznomatches");
    try testing.expect(h.t.hasText("No matching settings"));
    press(&h, ui.Shortcut.down);
    press(&h, ui.Shortcut.enter);
    try testing.expectEqual(Section.files, h.a.settings.section);
    try testing.expectEqualStrings("zzznomatches", h.a.view.settings_search.text());
    press(&h, ui.Shortcut.escape);
    try testing.expect(h.a.view.settings_open);
    try testing.expectEqualStrings("", h.a.view.settings_search.text());
    typeQuery(&h, "account");
    try testing.expectEqualStrings("account", h.a.view.settings_search.text());
    press(&h, ui.Shortcut.escape);
    try testing.expect(h.a.view.settings_open);
    press(&h, ui.Shortcut.escape);
    try testing.expect(!h.a.view.settings_open);
}

fn seedAgents(h: *Harness) !void {
    agents.setAutonomy(&h.a, .{ .autonomy = .workspace, .chosen = true });
    const titles = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"harness":"graff","model":"synthetic-title"}
    , .{});
    defer titles.deinit();
    agents.setTitles(&h.a, titles.value);
}

fn unchangedAgents(h: *Harness) !void {
    const p = &h.a.view.agents;
    try testing.expect(p.autonomy_level == .workspace and p.autonomy_chosen and !p.autonomy_saving);
    try testing.expect(p.title_harness == .graff and !p.title_saving and p.title_menu == null);
    try testing.expectEqualStrings("synthetic-title", p.title_model.?);
    try testing.expectEqualStrings("", p.err.items);
}

test "settings discovery: searching autonomy and clicking Access reveals its card in a short window without changing access" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    try seedAgents(&h);
    typeQuery(&h, "autonomy");
    try h.t.clickText("Access");
    h.t.settle(0.5);
    try visibleHeading(&h, .harnesses, "Access");
    try unchangedAgents(&h);
}

test "settings discovery: Return on session titles reveals the title card without changing the model" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    try seedAgents(&h);
    typeQuery(&h, "session titles");
    press(&h, ui.Shortcut.enter);
    try visibleHeading(&h, .harnesses, "Session titles");
    try unchangedAgents(&h);
}

test "settings discovery: Return on theme reveals the Theme heading and keeps the current palette" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    typeQuery(&h, "theme");
    press(&h, ui.Shortcut.enter);
    try visibleHeading(&h, .appearance, "Theme");
    try testing.expectEqualStrings("codegraff-light", h.a.settings.themeId(false));
    try testing.expectEqualStrings("codegraff-dark", h.a.settings.themeId(true));
    try testing.expect(h.a.view.theme_menu == null);
}

test "settings discovery: Command F takes the keys from the theme menu without changing the palette" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    typeQuery(&h, "theme");
    press(&h, ui.Shortcut.enter);
    try visibleHeading(&h, .appearance, "Theme");
    try h.t.clickText("Codegraff Light");
    h.t.settle(0.3);
    try testing.expectEqual(@as(?bool, false), h.a.view.theme_menu);

    h.press(.{ .key = 'f', .cmd = true });
    typeQuery(&h, "account");
    try testing.expectEqualStrings("account", h.a.view.settings_search.text());
    press(&h, ui.Shortcut.down);
    press(&h, ui.Shortcut.enter);
    try testing.expectEqualStrings("codegraff-light", h.a.settings.themeId(false));
    try testing.expectEqualStrings("codegraff-dark", h.a.settings.themeId(true));
    try testing.expect(h.a.view.theme_menu == null);
    try visibleHeading(&h, .agents, "Provider accounts");
}

test "settings discovery: Return on screen recording keeps the direct Computer Use route" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    typeQuery(&h, "screen recording");
    try testing.expect(h.t.hasText("Computer Use"));
    press(&h, ui.Shortcut.enter);
    try visibleHeading(&h, .harnesses, "Computer Use");
    try testing.expect(h.a.view.agents.computer_use == .first);
    try testing.expect(!h.a.cua.hub.policy.allow_input and !h.a.cua.hub.policy.allow_whole_screen);
}

test "settings discovery: exact Conversation heading and Conversation width row open separately" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    typeQuery(&h, "  CoNvErSaTiOn  ");
    press(&h, ui.Shortcut.enter);
    try visibleHeading(&h, .appearance, "Conversation");
    h.press(.{ .key = 'f', .cmd = true });
    typeQuery(&h, "conversation width");
    press(&h, ui.Shortcut.enter);
    try visibleHeading(&h, .appearance, "Conversation width");
}

test "settings discovery: raw arrows and Return select a second result after an empty search" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    typeQuery(&h, "لا يوجد");
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("No matching settings"));
    try testing.expectEqualStrings("لا يوجد", h.a.view.settings_search.text());
    h.t.key(.escape);
    h.t.settle(0.1);
    try testing.expect(h.a.view.settings_open);
    typeQuery(&h, "account");
    h.t.key(.down);
    h.t.key(.enter);
    h.t.settle(0.3);
    try visibleHeading(&h, .agents, "Provider accounts");
}

test "settings discovery: clearing by pointer resets the cursor and hands typing back to search" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    typeQuery(&h, "account");
    press(&h, ui.Shortcut.down);
    try h.t.clickText("Clear");
    h.t.settle(0.1);
    try testing.expect(h.a.view.settings_open);
    try testing.expectEqualStrings("", h.a.view.settings_search.text());
    typeQuery(&h, "account");
    try testing.expectEqualStrings("account", h.a.view.settings_search.text());
    press(&h, ui.Shortcut.enter);
    try visibleHeading(&h, .account, "Profile & sync");
}

test "settings discovery: the Usage page outranks usage inside a section description" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    typeQuery(&h, "USAGE");
    press(&h, ui.Shortcut.enter);
    try testing.expectEqual(Section.usage, h.a.settings.section);
}

test "settings discovery: returning from search reveals the selected section in a short rail" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    typeQuery(&h, "archived");
    press(&h, ui.Shortcut.enter);
    try testing.expectEqual(Section.archived, h.a.settings.section);
    for (h.t.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, Section.archived.label())) continue;
        const r = h.t.ctx.rects.get(item.id) orelse return error.MissingNavRow;
        if (r.x >= h.a.view.sidebar_width) continue;
        try testing.expect(r.y >= 0 and r.y + r.h <= h.t.ctx.size.h);
        return;
    }
    return error.MissingNavRow;
}

test "settings discovery: the provider device switcher stays inside the page at 640 points" {
    var h: Harness = undefined;
    try open(&h);
    defer h.deinit();
    h.a.settings.setSection(.agents);
    h.t.resize(640, 600);
    for ([_]bool{ false, true }) |full| {
        h.a.view.full_screen = full;
        h.t.settle(0.3);
        const at = h.a.view.accounts.menu_anchor orelse return error.MissingSwitcher;
        try testing.expect(at.x >= h.a.view.sidebar_width and at.x + at.w <= h.t.ctx.size.w - 24);
    }
}

test "settings discovery: task words resolve to available controls only" {
    const catalog = @import("settings_catalog.zig");
    var buf: [catalog.max_found]catalog.Found = undefined;
    const cases = [_]struct { query: []const u8, section: Section, title: ?[]const u8 = null }{
        .{ .query = "autonomy", .section = .harnesses, .title = "Access" },
        .{ .query = "full access", .section = .harnesses, .title = "Access" },
        .{ .query = "custom themes", .section = .appearance, .title = "Theme library" },
        .{ .query = "reduce motion", .section = .appearance, .title = "Reduce motion" },
        .{ .query = "text size", .section = .appearance, .title = "Text size" },
        .{ .query = "subagents", .section = .harnesses, .title = "Experimental Graff ACP child agents" },
        .{ .query = "hourly updates", .section = .about },
        .{ .query = "remote control", .section = .devices, .title = "Allow remote control" },
    };
    for (cases) |case| {
        const hits = catalog.search(case.query, &buf);
        try testing.expect(hits.len > 0);
        try testing.expectEqual(case.section, hits[0].section);
        if (case.title) |title| try testing.expectEqualStrings(title, hits[0].title orelse return error.FoundOnlyThePage);
    }
    try testing.expectEqual(0, catalog.searchForDevice("dictation", false, &buf).len);
    const local = catalog.searchForDevice("dictation", true, &buf);
    if (@import("dictation_local.zig").supported) {
        try testing.expect(local.len > 0);
        try testing.expectEqual(Section.harnesses, local[0].section);
        try testing.expectEqualStrings("Transcription", local[0].title orelse return error.FoundOnlyThePage);
    } else {
        try testing.expectEqual(0, local.len);
    }
}

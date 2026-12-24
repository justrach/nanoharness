//! Settings as a person uses it: found by its own words, opened at the row,
//! told on the row itself what went wrong. Made-up chats, folders and
//! servers only.
const std = @import("std");
const ui = @import("nanoui").ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const view = @import("view_settings.zig");
const shortcuts = @import("shortcuts.zig");
const mcp_add = @import("view_settings_mcp_add.zig");
const Section = @import("settings.zig").Section;
const testing = std.testing;
const none = std.math.maxInt(u32);
const mac = @import("builtin").os.tag == .macos;

test {
    // Their own checks, beside the rules they check.
    _ = @import("settings_catalog.zig");
    _ = mcp_add;
}

fn openOn(h: *Harness, section: Section, height: f32) void {
    h.a.settings.setSection(section);
    view.open(&h.a);
    h.t.resize(1200, height);
    h.t.settle(0.5);
}

/// The drawn text `s` (its node), or the first that contains it.
fn textNode(h: *Harness, s: []const u8, whole: bool) !u32 {
    for (h.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
        .text => |tx| if (if (whole) std.mem.eql(u8, tx.str, s) else std.mem.indexOf(u8, tx.str, s) != null) return @intCast(i),
        else => {},
    };
    std.debug.print("\"{s}\" is not drawn\n", .{s});
    return error.MissingText;
}

/// The row a setting's title stands in: its words' column's parent.
fn rowOf(h: *Harness, title: []const u8) !ui.Rect {
    const nodes = h.t.ctx.nodes.items;
    return nodes[nodes[nodes[try textNode(h, title, true)].parent].parent].rect;
}

fn within(inner: ui.Rect, outer: ui.Rect) bool {
    return inner.x >= outer.x - 0.5 and inner.y >= outer.y - 0.5 and
        inner.x + inner.w <= outer.x + outer.w + 0.5 and inner.y + inner.h <= outer.y + outer.h + 0.5;
}

fn control(h: *Harness, label: []const u8) ?ui.Rect {
    for (h.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, label)) return h.t.ctx.rects.get(item.id);
    return null;
}

test "ux settings: Archived sessions has the switch the first ⌘W question promises" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    openOn(&h, .archived, 780);
    try testing.expect(!h.a.settings.get(.archive_sessions_on_close));
    try h.t.clickText("Archive chats when you close them");
    h.t.settle(0.2);
    try testing.expect(h.a.settings.get(.archive_sessions_on_close));
    // Set here, the question has its answer.
    view.close(&h.a);
    h.t.settle(0.2);
    h.a.closeByShortcut();
    try testing.expect(!h.a.view.close_choice);
}

test "ux settings: the ⌘W question's close button is inside its card" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.view.close_choice = true;
    h.t.settle(0.5);
    const nodes = h.t.ctx.nodes.items;
    const card = nodes[nodes[try textNode(&h, "when you close a chat?", false)].parent].rect;
    h.t.click(card.x + card.w - 20, card.y + 20);
    h.t.settle(0.2);
    try testing.expect(!h.a.view.close_choice);
}

test "ux settings: while a key is recorded, and when it is refused, its own row says so and nothing moves" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    openOn(&h, .shortcuts, 5200);
    const last = shortcuts.fixed[shortcuts.fixed.len - 1].title;
    const end = h.t.ctx.nodes.items[try textNode(&h, last, true)].rect.y;
    const before = try rowOf(&h, "Save file");

    h.a.view.recording = 0;
    h.t.settle(0.2);
    try testing.expectEqualStrings("Save file", shortcuts.all[0].title);
    try testing.expect(within(h.t.ctx.nodes.items[try textNode(&h, "Press Escape to cancel.", true)].rect, try rowOf(&h, "Save file")));
    try testing.expect(!h.t.hasText(shortcuts.all[0].description));

    // ⇧⌘M is the window's own.
    _ = h.t.shortcut(.{ .key = 'm', .cmd = true, .shift = true });
    h.t.settle(0.2);
    try testing.expect(within(h.t.ctx.nodes.items[try textNode(&h, "is a fixed window shortcut.", false)].rect, try rowOf(&h, "Save file")));
    try testing.expectApproxEqAbs(before.h, (try rowOf(&h, "Save file")).h, 0.5);
    try testing.expectApproxEqAbs(end, h.t.ctx.nodes.items[try textNode(&h, last, true)].rect.y, 0.5);
}

test "ux settings: keys are written one way, an unset one says None, and no line leads nowhere" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    openOn(&h, .shortcuts, 5200);
    try testing.expect(h.t.hasText("None"));
    try testing.expect(h.t.hasText(if (mac) "⌘S" else "Ctrl+S"));
    try testing.expect(!h.t.containsText("Cmd"));
    if (mac) try testing.expect(!h.t.containsText("Ctrl"));
    try testing.expect(!h.t.hasText("Composer completion"));
    try testing.expect(!h.t.hasText("Shortcuts must be unique."));
}

/// The fill of the card `title` stands in.
fn cardFill(h: *Harness, title: []const u8) !ui.Color {
    const nodes = h.t.ctx.nodes.items;
    var at = nodes[try textNode(h, title, true)].parent;
    while (at != none) : (at = nodes[at].parent) {
        const s = nodes[at].style;
        if (s.radius == 12 and s.border != null) return s.background orelse error.CardHasNoFill;
    }
    return error.NotInACard;
}

test "ux settings: neighbouring cards on Shortcuts have the same fill" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        openOn(&h, .shortcuts, 5200);
        const first = try cardFill(&h, "Send messages with");
        for ([_][]const u8{ "Messages while the agent is working", "Save file", shortcuts.fixed[0].title, "Stop active agent with Escape" }) |title| {
            try testing.expectEqual(first, try cardFill(&h, title));
        }
    }
}

fn searchFor(h: *Harness, words: []const u8) void {
    h.a.view.settings_search.clear();
    h.a.view.settings_search_focus = true;
    h.t.settle(0.1);
    h.t.typeText(words);
    h.t.settle(0.1);
}

test "ux settings: Return opens the first result at its row, and scrolling away stays away" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    openOn(&h, .files, 780);
    searchFor(&h, "compact");
    h.t.textOps(&.{.{ .command = .insert_newline }});
    h.t.settle(1);
    try testing.expectEqual(Section.appearance, h.a.settings.section);
    try testing.expectEqual(@as(usize, 0), h.a.view.settings_search.text().len);
    const at = try rowOf(&h, "Compact mode");
    try testing.expect(at.y >= 0 and at.y + at.h <= 780);

    // Beside the column, where only the page itself scrolls.
    h.t.scroll(1190, 400, 300);
    h.t.settle(1);
    const moved = (try rowOf(&h, "Compact mode")).y;
    try testing.expect(@abs(moved - at.y) > 50);
    h.t.settle(1);
    try testing.expectApproxEqAbs(moved, (try rowOf(&h, "Compact mode")).y, 1);
}

test "ux settings: every setting on a page is found by its own title" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    for ([_]Section{ .appearance, .notifications, .files, .browsing }) |section| {
        openOn(&h, section, 5200);
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const ar = arena.allocator();
        // `set.words`: a 13 pt title 1 point above its 12 pt line.
        var titles: std.ArrayList([]const u8) = .empty;
        const nodes = h.t.ctx.nodes.items;
        for (nodes) |n| {
            if (n.style.gap != 1 or n.child_count != 2) continue;
            const first = nodes[n.first_child];
            const second = nodes[first.next];
            if (first.content != .text or second.content != .text) continue;
            if (first.content.text.style.size != 13 or second.content.text.style.size != 12) continue;
            try titles.append(ar, try ar.dupe(u8, first.content.text.str));
        }
        try testing.expect(titles.items.len > 0);
        for (titles.items) |title| {
            searchFor(&h, title);
            if (control(&h, try std.fmt.allocPrint(ar, "{s}, {s}", .{ title, section.label() })) == null) {
                std.debug.print("searching \"{s}\" doesn't find it: add it to settings_catalog.zig's rows\n", .{title});
                return error.SettingNotFound;
            }
        }
        h.a.view.settings_search.clear();
    }
}

test "ux settings: a tool server that failed offers its file, not another reconnect" {
    if (comptime !@hasDecl(mcp_add, "open_saved_file")) return error.TheSavedPathOpensNothing;
    const opened = struct {
        var path: [128]u8 = undefined;
        var len: usize = 0;
        fn open(file: []const u8) bool {
            len = @min(file.len, path.len);
            @memcpy(path[0..len], file[0..len]);
            return true;
        }
    };
    opened.len = 0;
    const real = @field(mcp_add, "open_saved_file");
    @field(mcp_add, "open_saved_file") = opened.open;
    defer @field(mcp_add, "open_saved_file") = real;

    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.select("a", "local-project");
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"ListMcpServers":[{"name":"acme-docs","source":"project","transport":"stdio","origin":"npx","enabled":true,"state":"failed","error":"command not found","toolCount":0,"tools":[]}]}
    , .{});
    h.a.engine.state = .connected;
    openOn(&h, .mcp, 780);
    h.t.advance(0.3);
    try h.t.clickText("acme-docs");
    h.t.advance(0.5);
    try testing.expect(h.t.containsText("Saved to "));
    try testing.expect(!h.t.containsText("Reconnect lists them"));
    const link = control(&h, "Open /synthetic/fieldnotes/.mcp.json") orelse return error.PathIsNotAControl;
    try testing.expect(link.h >= 32);
    h.t.click(link.x + 20, link.y + link.h / 2);
    try testing.expectEqualStrings("/synthetic/fieldnotes/.mcp.json", opened.path[0..opened.len]);
}

//! The Design Canvas held to the rules it reports on: what it says it
//! measured is measured, its controls are full targets, its type is the
//! compact scale, and its toolbar lights one thing. Driven headlessly on the
//! shared tab-strip fixture's made-up chats.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const none = std.math.maxInt(u32);

fn open(h: *Harness) void {
    h.a.settings.applyUiMode(.design);
    @import("app_panels.zig").openDesignCanvas(&h.a);
    h.t.settle(1);
}

/// Pin mode on, with two noted pins, as a person leaves it mid-critique.
fn pin(h: *Harness) void {
    const s = &h.a.view.design;
    s.pin_mode = true;
    if (s.addPinNorm(0.28, 0.24)) |i| s.pins[i].note.set("Tighten card spacing");
    if (s.addPinNorm(0.64, 0.56)) |i| s.pins[i].note.set("Check the muted badge");
    s.focus_pin = null;
    h.a.redraw();
    h.t.settle(1);
}

fn button(h: *Harness, prefix: []const u8) ?ui.A11yItem {
    for (h.t.ctx.a11y_items.items) |item| if (std.mem.startsWith(u8, item.label, prefix)) return item;
    return null;
}

fn textNode(h: *Harness, s: []const u8) ?u32 {
    for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |t| if (std.mem.eql(u8, t.str, s)) return @intCast(i),
        else => {},
    };
    return null;
}

fn inside(h: *Harness, root: u32, index: u32) bool {
    var at = index;
    while (at != none) : (at = h.t.ctx.nodes.items[at].parent) if (at == root) return true;
    return false;
}

/// The canvas's own box: the nearest box holding both its toolbar (Zoom out)
/// and its inspector (the Tokens source), so the walks below stay inside it.
fn canvasRoot(h: *Harness) !u32 {
    const zoom = button(h, "Zoom out") orelse return error.MissingZoomOut;
    const tokens = textNode(h, "Tokens") orelse return error.MissingSourceChoice;
    var at = zoom.node_index;
    while (at != none) : (at = h.t.ctx.nodes.items[at].parent) if (inside(h, at, tokens)) return at;
    return error.MissingCanvasRoot;
}

/// The first words drawn inside a box, to name it in a failure.
fn wordsIn(h: *Harness, index: u32) []const u8 {
    for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |t| if (inside(h, index, @intCast(i))) return t.str,
        else => {},
    };
    return "(no words)";
}

fn iconsUnder(h: *Harness, root: u32, comptime name: []const u8) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .image => |im| if (im.source == .encoded and
            std.mem.eql(u8, im.source.encoded, @import("icons_svg").get(name)) and
            inside(h, root, @intCast(i)))
        {
            n += 1;
        },
        else => {},
    };
    return n;
}

test "design canvas: every control is a 32 px target" {
    for ([_]bool{ true, false }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        open(&h);
        pin(&h);
        const root = try canvasRoot(&h);
        var small: usize = 0;
        var controls: usize = 0;
        for (h.t.ctx.nodes.items, 0..) |node, i| {
            if (!node.style.control or !inside(&h, root, @intCast(i))) continue;
            controls += 1;
            if (node.rect.w >= 32 and node.rect.h >= 32) continue;
            small += 1;
            std.debug.print("under 32 px: {d:.1}x{d:.1} \"{s}\"\n", .{ node.rect.w, node.rect.h, wordsIn(&h, @intCast(i)) });
        }
        // Presets, zoom, pin, inspector, exit, source, studio, clear, two
        // pins with a remove each, send: the walk found the canvas's controls.
        try testing.expect(controls >= 14);
        try testing.expectEqual(@as(usize, 0), small);
    }
}

test "design canvas: its words are 11, 12 or 13 px, regular or medium" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    open(&h);
    pin(&h);
    const root = try canvasRoot(&h);
    var off: usize = 0;
    var words: usize = 0;
    for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |t| {
            if (!inside(&h, root, @intCast(i))) continue;
            words += 1;
            const size_ok = t.style.size == 11 or t.style.size == 12 or t.style.size == 13;
            const weight_ok = t.style.weight == .regular or t.style.weight == .medium;
            if (size_ok and weight_ok) continue;
            off += 1;
            std.debug.print("off the compact scale: {d} px {s} \"{s}\"\n", .{ t.style.size, @tagName(t.style.weight), t.str });
        },
        else => {},
    };
    try testing.expect(words >= 12);
    try testing.expectEqual(@as(usize, 0), off);
}

test "design canvas: it reports measured contrast and no rule score" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    open(&h);
    // The score counted three rows that compared constants with themselves.
    try testing.expect(!h.t.containsText("/4"));
    for ([_][]const u8{ "Hit target floor", "Concentric radii", "Type & quint motion" }) |row|
        try testing.expect(!h.t.hasText(row));
    // What is left is read from the theme being drawn.
    for ([_][]const u8{ "Text", "Muted text", "Faint text", "Text on accent", "Text on composer" }) |row|
        try testing.expect(h.t.hasText(row));
}

test "design canvas: pin mode lights one toolbar control and is said once" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    open(&h);
    pin(&h);
    const root = try canvasRoot(&h);
    // Grid was a second lit pill for a backdrop nobody needs to switch off,
    // and the accent glyph before the presets did nothing.
    try testing.expect(!h.t.hasText("Grid"));
    try testing.expectEqual(@as(usize, 0), iconsUnder(&h, root, "palette-search"));
    // The mode is the Pin control's own state, not also a caption.
    try testing.expect(!h.t.hasText("· Click to pin"));
    const toggle = button(&h, "Pin") orelse return error.MissingPinToggle;
    try testing.expect(toggle.selected);
    var lit: usize = 0;
    for (h.t.ctx.a11y_items.items) |item| {
        if (item.role != .button or !item.selected or !inside(&h, root, item.node_index)) continue;
        lit += 1;
    }
    try testing.expectEqual(@as(usize, 1), lit);
}

test "design canvas: a long pin note wraps inside its field instead of clipping" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    open(&h);
    pin(&h);
    const long = "Check WCAG contrast on the muted badge in both themes";
    h.a.view.design.pins[1].note.set(long);
    h.a.redraw();
    h.t.settle(2);
    const field = for (h.t.ctx.a11y_items.items) |item| {
        if (item.role == .text_field and std.mem.eql(u8, item.value, long)) break item;
    } else return error.MissingNoteField;
    const r = h.t.ctx.nodes.items[field.node_index].rect;
    // Every word of the note is drawn, and none past the field's right edge.
    var drawn: usize = 0;
    var lines: usize = 0;
    for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |t| {
            if (!inside(&h, field.node_index, @intCast(i))) continue;
            lines += 1;
            drawn += std.mem.trim(u8, t.str, " ").len;
            if (node.rect.x + node.rect.w > r.x + r.w + 0.5) {
                std.debug.print("past the field ({d:.1} > {d:.1}): \"{s}\"\n", .{ node.rect.x + node.rect.w, r.x + r.w, t.str });
                return error.NoteClipped;
            }
        },
        else => {},
    };
    // Wider than the field on one line, so it has to have wrapped.
    try testing.expect(lines >= 2);
    try testing.expect(r.h >= 2 * 16);
    // Each break drops at most the one space it replaced.
    try testing.expect(drawn + (lines - 1) >= long.len);
}

test "design canvas: the inspector toggle says what a click does and does it" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    open(&h);
    const hide = button(&h, "Hide inspector") orelse return error.MissingInspectorToggle;
    try testing.expect(h.t.hasText("Contrast"));
    const r = h.t.ctx.nodes.items[hide.node_index].rect;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Contrast"));
    _ = button(&h, "Show inspector") orelse return error.MissingInspectorToggle;
    try testing.expect(button(&h, "Hide inspector") == null);
}

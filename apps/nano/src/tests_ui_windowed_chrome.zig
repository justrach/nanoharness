//! A window and fullscreen are one design (DESIGN.md, "What every control
//! and surface owes the user", rule 9): each pane names itself in one
//! header, and each control is drawn once. What remained of PR #249's
//! windowed-chrome work after the top-bar density change (#313), whose row
//! of pane headers is the windowed split's pane header. The rule is
//! `cardHeader` in top_bar_rules.zig (WC-1). Synthetic chats only.
const std = @import("std");
const chrome = @import("panel_chrome.zig");
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const testing = std.testing;

/// Zen, two chats on different computers and projects, split side by side
/// (or stacked) with Beta focused.
fn initSplit(h: *Harness, axis: @import("tabs.zig").Axis) !void {
    try h.init(true);
    h.a.settings.applyUiMode(.zen);
    @import("top_bar_motion.zig").reset();
    h.a.splitOpening(axis, "b");
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
}

/// How often `text` is drawn over the panes: right of the sidebar and below
/// the window's top row (the title bar's tabs in a window; nothing in
/// fullscreen, whose top row only shows in its peek).
fn paneTexts(h: *Harness, text: []const u8) usize {
    const top: f32 = if (h.a.view.full_screen) 0 else chrome.header_height;
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, text) and node.rect.y >= top and
            node.rect.x >= h.a.view.sidebar_width and node.rect.w > 0)
        {
            n += 1;
        },
        else => {},
    };
    return n;
}

const Names = struct { alpha: usize, beta: usize, alpha_project: usize, beta_project: usize };

fn names(h: *Harness) Names {
    return .{
        .alpha = paneTexts(h, "Alpha"),
        .beta = paneTexts(h, "Beta"),
        .alpha_project = paneTexts(h, "fieldnotes"),
        .beta_project = paneTexts(h, "remote-project"),
    };
}

test "windowed chrome WC-2: a Zen split names each pane once, in its pane header, as fullscreen does" {
    try splitNamesOnce();
}

test "windowed chrome WC-2w: with Windows caption buttons too, a Zen split names each pane once" {
    const caption = @import("window_chrome.zig");
    caption.useMetricsOf(.windows);
    defer caption.useMetricsOf(@import("builtin").os.tag);
    try splitNamesOnce();
}

fn splitNamesOnce() !void {
    var h: Harness = undefined;
    try initSplit(&h, .horizontal);
    defer h.deinit();
    const window = names(&h);
    // Each pane's title once, in the pane row: not again inside its card.
    try testing.expectEqual(@as(usize, 1), window.alpha);
    try testing.expectEqual(@as(usize, 1), window.beta);
    // Only the focused pane names its project (TBD-15, TBD-29): the
    // unfocused card doesn't name it either.
    try testing.expectEqual(@as(usize, 0), window.alpha_project);

    h.a.setFullScreen(true);
    h.t.settle(1);
    const full = names(&h);
    try testing.expectEqual(@as(usize, 1), full.alpha);
    try testing.expectEqual(@as(usize, 1), full.beta);
    // The same information, as often, in both.
    try testing.expectEqual(full, window);
}

test "windowed chrome WC-3: a stacked split, with no pane row, keeps each card's own header" {
    var h: Harness = undefined;
    try initSplit(&h, .vertical);
    defer h.deinit();
    // Nothing above the stacked cards names them: each card's header does,
    // once.
    try testing.expectEqual(@as(usize, 1), paneTexts(&h, "Alpha"));
    try testing.expectEqual(@as(usize, 1), paneTexts(&h, "Beta"));
}

/// Exit-full-screen glyphs drawn in the top 42 points.
fn topExits(h: *Harness) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .image => |im| if (node.rect.y < chrome.header_height and im.source == .encoded and
            std.mem.eql(u8, im.source.encoded, @import("icons_svg").get("collapse-arrows")))
        {
            n += 1;
        },
        else => {},
    };
    return n;
}

test "windowed chrome WC-5: the fullscreen top peek offers Exit full screen once" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.setFullScreen(true);
    h.t.settle(1);
    // With the peek closed the pane header's icon is the way out.
    try testing.expectEqual(@as(usize, 1), topExits(&h));
    h.a.view.fs_top_peek = true;
    h.t.settle(1);
    // The peek's button, by name; the header under it leaves its own icon
    // out while the peek covers it (rule 3: one action, one control).
    var named: usize = 0;
    for (h.t.ctx.a11y_items.items) |item| named += @intFromBool(std.mem.eql(u8, item.label, "Exit full screen"));
    try testing.expectEqual(@as(usize, 1), named);
    try testing.expectEqual(@as(usize, 1), topExits(&h));
    h.a.view.fs_top_peek = false;
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), topExits(&h));
}

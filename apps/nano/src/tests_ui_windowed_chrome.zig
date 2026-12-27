//! A window and fullscreen are one design (DESIGN.md, "What every control
//! and surface owes the user", rule 9): each pane names itself in one
//! header, and each control is drawn once. What remained of PR #249's
//! windowed-chrome work after the top-bar density change (#313), whose row
//! of pane headers is the windowed split's pane header. The rule is
//! `cardHeader` in top_bar_rules.zig (WC-1). Synthetic chats only.
const std = @import("std");
const chrome = @import("panel_chrome.zig");
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const ui = @import("nanoui").ui;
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

/// Count pane titles including those sharing the title bar. Stacked
/// chats still have a separate workspace tab above their own captions.
fn paneTexts(h: *Harness, text: []const u8) usize {
    const top: f32 = if (h.a.view.full_screen or @import("view_tab_strip_render.zig").paneRowShown(&h.a)) 0 else chrome.header_height;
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

// The focused project's name also appears in the Zen composer footer.
// Only project names inside the header count toward its layout contract.
fn projectLabels(h: *Harness, text: []const u8) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        if (node.content != .text or !std.mem.eql(u8, node.content.text.str, text)) continue;
        if (node.rect.x >= h.a.view.sidebar_width and node.rect.y < h.a.view.chrome.y and node.rect.w > 0) n += 1;
    }
    return n;
}

fn names(h: *Harness) Names {
    return .{
        .alpha = paneTexts(h, "Alpha"),
        .beta = paneTexts(h, "Beta"),
        .alpha_project = projectLabels(h, "fieldnotes"),
        .beta_project = projectLabels(h, "remote-project"),
    };
}

test "windowed chrome WC-2: a Zen split names each pane once, in its pane header, as fullscreen does" {
    try splitNamesOnce();
}

test "windowed chrome: a wide split aligns its title and pickers on one line" {
    const caption = @import("window_chrome.zig");
    defer caption.useMetricsOf(@import("builtin").os.tag);
    for ([_]std.Target.Os.Tag{ .macos, .windows, .linux }) |platform| {
        caption.useMetricsOf(platform);
        try wideSplitPickers();
    }
}

fn wideSplitPickers() !void {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.t.resize(1440, 860);
        h.a.splitOpening(.horizontal, "b");
        h.t.settle(1);
        const pane = h.a.view.strip.panes[1].slot_rect orelse return error.MissingPaneHeader;
        var count: usize = 0;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| {
                const r = node.rect;
                if (r.x < pane.x or r.x >= pane.x + pane.w or r.y < pane.y or r.y >= pane.y + pane.h) continue;
                if (!std.mem.eql(u8, tx.str, "Beta") and !std.mem.eql(u8, tx.str, "Build box") and
                    !std.mem.eql(u8, tx.str, "remote-project")) continue;
                try testing.expectApproxEqAbs(pane.y + pane.h / 2, r.y + r.h / 2, 1.0);
                count += 1;
            },
            else => {},
        };
        try testing.expectEqual(@as(usize, 3), count);
    }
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
    // Compare both layouts with room for full titles and project names.
    h.t.resize(1600, 840);
    h.t.settle(1);
    const window = names(&h);
    // Each pane's title once, in the pane row: not again inside its card.
    try testing.expectEqual(@as(usize, 1), window.alpha);
    try testing.expectEqual(@as(usize, 1), window.beta);
    // Only the focused pane names its project (TBD-15, TBD-29): the
    // unfocused card doesn't name it either.
    try testing.expectEqual(@as(usize, 0), window.alpha_project);
    try testing.expectEqual(@as(usize, 1), window.beta_project);

    h.a.setFullScreen(true);
    h.t.settle(1);
    const full = names(&h);
    try testing.expectEqual(@as(usize, 1), full.alpha);
    try testing.expectEqual(@as(usize, 1), full.beta);
    // Fullscreen hides the sidebar. Each pane must identify its project
    // exactly once, including the pane without keyboard focus.
    try testing.expectEqual(@as(usize, 1), full.alpha_project);
    try testing.expectEqual(@as(usize, 1), full.beta_project);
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

fn buttonNamed(h: *Harness, label: []const u8) ?ui.Rect {
    for (h.t.ctx.a11y_items.items) |item| {
        if (item.role == .button and item.enabled and !item.hidden and std.mem.eql(u8, item.label, label)) {
            return h.t.ctx.node(item.node_index).rect;
        }
    }
    return null;
}

fn clickRect(h: *Harness, rect: ui.Rect) void {
    h.t.click(rect.x + rect.w / 2, rect.y + rect.h / 2);
    h.t.settle(1);
}

test "windowed workspace peek WWP-1: the side-by-side split starts with one row and a named handle" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.settings.applyUiMode(.zen);
        h.a.view.sidebar_open = false;
        h.a.splitOpening(.horizontal, "b");
        h.t.settle(1);

        try testing.expect(h.a.view.strip.active_tab_anchor == null);
        try testing.expect(h.t.hasText("Alpha"));
        try testing.expect(h.t.hasText("Beta"));
        try testing.expect(buttonNamed(&h, "Show workspace tabs") != null);
        try testing.expect(buttonNamed(&h, "Show sidebar") != null);
        // Closing the sidebar must not expose a strip of shell between
        // the two titles. Sample beside the first one, then at the seam.
        if (h.a.view.chrome.y == chrome.header_height) {
            const left = h.a.view.strip.panes[0].slot_rect orelse return error.MissingFirstTitle;
            const image = try h.t.render(testing.allocator);
            defer image.deinit(testing.allocator);
            const row: usize = @intFromFloat(chrome.header_height / 2 * h.t.scale);
            const pixels = std.mem.bytesAsSlice([4]u8, image.bytes)[row * image.width ..][0..image.width];
            const edge = left.x + left.w;
            try testing.expectEqual(pixels[@intFromFloat((edge - 3) * h.t.scale)], pixels[@intFromFloat((edge + 3) * h.t.scale)]);
        }
    }
}

test "windowed split fits both titles and workspace switcher in the title bar" {
    const caption = @import("window_chrome.zig");
    defer caption.useMetricsOf(@import("builtin").os.tag);
    for ([_]std.Target.Os.Tag{ .macos, .windows, .linux, .windows }, [_]f32{ 960, 1360, 960, 1200 }) |platform, width| {
        caption.useMetricsOf(platform);
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        h.a.settings.applyUiMode(.developer);
        h.t.resize(width, 836);
        h.a.splitOpening(.horizontal, "b");
        h.t.settle(1);
        try testing.expectEqual(chrome.header_height, h.a.view.chrome.y);
        const left = h.a.view.strip.panes[0].slot_rect orelse return error.MissingFirstTitle;
        const right = h.a.view.strip.panes[1].slot_rect orelse return error.MissingSecondTitle;
        const tabs = buttonNamed(&h, "Show workspace tabs") orelse return error.NoWorkspaceHandle;
        for ([_]ui.Rect{ left, right, tabs }) |r| {
            try testing.expectApproxEqAbs(chrome.header_height / 2, r.y + r.h / 2, 0.5);
        }
        try testing.expect(left.x >= h.a.view.sidebar_width and left.x + left.w <= right.x);
        try testing.expect(right.x + right.w + 8 <= tabs.x);
        try testing.expect(tabs.x + tabs.w <= h.t.ctx.size.w - caption.trailing - @import("view_tab_strip_render.zig").utilityWidth(&h.a));
        clickRect(&h, tabs);
        const hide = buttonNamed(&h, "Hide workspace tabs") orelse return error.NoWorkspaceHandle;
        try testing.expectEqual(tabs, hide);
        try testing.expect(h.a.view.strip.active_tab_anchor != null);
        clickRect(&h, hide);
        try testing.expect(h.a.view.strip.active_tab_anchor == null);
        if (width == 1200) {
            // Once the gap can't shrink further, move both titles as a pair.
            h.t.resize(1180, 836);
            h.t.settle(1);
            try testing.expectEqual(chrome.header_height + chrome.tab_height + 1, h.a.view.chrome.y);
            for (h.a.view.strip.panes[0..2]) |pane| {
                try testing.expectEqual(chrome.header_height, (pane.slot_rect orelse return error.MissingTitle).y);
            }
        }
    }
}

test "windowed workspace peek WWP-2: click to reveal real tabs and click the pane to resume an intact draft" {
    var h: Harness = undefined;
    try initSplit(&h, .horizontal);
    defer h.deinit();
    h.a.composer.set("Keep this synthetic draft");
    h.t.settle(1);
    const pane_before = h.a.view.chrome;
    const composer_before = h.t.ctx.rects.get(h.a.view.composer_id) orelse return error.NoComposer;
    const handle = buttonNamed(&h, "Show workspace tabs") orelse return error.NoWorkspaceHandle;
    clickRect(&h, handle);

    try testing.expect(h.a.view.strip.active_tab_anchor != null);
    try testing.expectEqual(pane_before, h.a.view.chrome);
    const composer_peeking = h.t.ctx.rects.get(h.a.view.composer_id) orelse return error.NoComposer;
    try testing.expectEqual(composer_before, composer_peeking);
    clickRect(&h, composer_peeking);
    try testing.expect(h.a.view.strip.active_tab_anchor == null);
    try testing.expectEqual(pane_before, h.a.view.chrome);
    try testing.expectEqualStrings("Keep this synthetic draft", h.a.composer.text());
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
}

test "windowed workspace peek WWP-3: Escape tucks edge-revealed tabs away until the pointer returns" {
    var h: Harness = undefined;
    try initSplit(&h, .horizontal);
    defer h.deinit();
    const x = (h.t.ctx.size.w + h.a.view.sidebar_width) / 2;
    h.t.moveTo(x, 1);
    h.t.settle(1);
    try testing.expect(h.a.view.strip.active_tab_anchor != null);

    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(h.a.view.strip.active_tab_anchor == null);
    h.t.advance(0.5);
    try testing.expect(h.a.view.strip.active_tab_anchor == null);

    h.t.moveTo(x, 90);
    h.t.moveTo(x, 1);
    h.t.settle(1);
    try testing.expect(h.a.view.strip.active_tab_anchor != null);
}

test "windowed workspace peek: fullscreen Escape stays dismissed until the pointer returns" {
    var h: Harness = undefined;
    try initSplit(&h, .horizontal);
    defer h.deinit();
    h.a.setFullScreen(true);
    h.t.settle(1);
    const x = h.t.ctx.size.w / 2;
    h.t.moveTo(x, 1);
    h.t.settle(1);
    try testing.expect(h.a.view.fs_top_peek);
    h.press(.{ .key = ui.Shortcut.escape });
    h.t.advance(0.5);
    try testing.expect(!h.a.view.fs_top_peek);
    h.t.moveTo(x, 90);
    h.t.moveTo(x, 1);
    h.t.settle(1);
    try testing.expect(h.a.view.fs_top_peek);
}

test "windowed workspace peek: an assistive press works with the pointer resting in a pane" {
    var h: Harness = undefined;
    try initSplit(&h, .horizontal);
    defer h.deinit();
    h.t.moveTo(620, 210);
    const handle = for (h.t.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, "Show workspace tabs")) break item.id;
    } else return error.MissingWorkspaceHandle;
    h.t.ctx.a11yPress(handle);
    h.t.settle(1);
    try testing.expect(h.a.view.strip.active_tab_anchor != null);
    h.t.advance(0.8);
    try testing.expect(h.a.view.strip.active_tab_anchor != null);
    const anchor = h.a.view.strip.active_tab_anchor.?;
    h.t.moveTo(anchor.x + anchor.w / 2, anchor.y + anchor.h / 2);
    h.t.moveTo(620, 210);
    h.t.advance(0.8);
    try testing.expect(h.a.view.strip.active_tab_anchor == null);
}

test "windowed workspace peek WWP-4: only a windowed side-by-side split uses the workspace handle" {
    for ([_]@import("tabs.zig").Axis{ .horizontal, .vertical }) |axis| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        h.a.settings.applyUiMode(.developer);
        h.t.settle(1);
        try testing.expect(buttonNamed(&h, "Show workspace tabs") == null);
        try testing.expect(h.a.view.strip.active_tab_anchor != null);

        h.a.splitOpening(axis, "b");
        h.t.settle(1);
        try testing.expectEqual(axis == .horizontal, buttonNamed(&h, "Show workspace tabs") != null);
        try testing.expectEqual(axis == .vertical, h.a.view.strip.active_tab_anchor != null);
        h.a.setFullScreen(true);
        h.t.settle(1);
        try testing.expect(buttonNamed(&h, "Show workspace tabs") == null);
        try testing.expect(h.a.view.strip.active_tab_anchor == null);
        h.t.click(h.t.ctx.size.w / 2, 5);
        h.t.settle(1);
        try testing.expect(h.a.view.fs_top_peek);
        h.press(.{ .key = ui.Shortcut.escape });
        try testing.expect(!h.a.view.fs_top_peek);
    }
}

const WorkspaceDrawer = struct { y: f32, alpha: f32 };

fn workspaceDrawer(h: *Harness) ?WorkspaceDrawer {
    const frame = h.a.view.chrome;
    const nodes = h.t.ctx.nodes.items;
    for (nodes) |node| {
        const rect = node.rect;
        if (!node.style.control or rect.x < frame.x or rect.w < frame.width / 2 or rect.h != chrome.tab_height) continue;
        if (node.parent == std.math.maxInt(u32)) continue;
        const clip = nodes[node.parent];
        if (!clip.style.fixed or !clip.style.clip or clip.style.layer != 3 or rect.w != clip.rect.w or rect.x != clip.rect.x) continue;
        const fill = node.style.background orelse continue;
        return .{ .y = rect.y, .alpha = fill.a };
    }
    return null;
}

test "windowed workspace peek WWP-6: the opaque strip slides into the pane heading band" {
    var h: Harness = undefined;
    try initSplit(&h, .horizontal);
    defer h.deinit();
    h.a.settings.setText("surface", "frosted");
    h.t.settle(1);
    try testing.expect(workspaceDrawer(&h) == null);

    const x = (h.t.ctx.size.w + h.a.view.sidebar_width) / 2;
    h.t.moveTo(x, 1);
    h.t.advance(0.032);
    const entering = workspaceDrawer(&h) orelse return error.MissingSlidingWorkspaceStrip;
    try testing.expect(entering.y < chrome.tab_top);
    try testing.expect(entering.y > chrome.tab_top - chrome.tab_height);
    try testing.expectEqual(@as(f32, 1), entering.alpha);

    h.t.settle(1);
    const open = workspaceDrawer(&h) orelse return error.MissingOpenWorkspaceStrip;
    try testing.expectApproxEqAbs(@as(f32, chrome.tab_top), open.y, 0.05);
    try testing.expectEqual(@as(f32, 1), open.alpha);
}

test "windowed workspace peek: tab labels and selection travel with the drawer in both directions" {
    const caption = @import("window_chrome.zig");
    defer caption.useMetricsOf(@import("builtin").os.tag);
    for ([_]std.Target.Os.Tag{ .macos, .windows, .linux }) |platform| {
        caption.useMetricsOf(platform);
        try expectWorkspaceDrawerMotion();
    }
}

fn expectWorkspaceDrawerMotion() !void {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.newTab();
    h.a.splitOpening(.horizontal, "b");
    h.t.settle(1);
    const x = (h.t.ctx.size.w + h.a.view.sidebar_width) / 2;
    for ([_]f32{ 1, 220 }) |y| {
        h.t.moveTo(x, y);
        var samples: usize = 0;
        for (0..40) |_| {
            h.t.frame();
            const drawer = workspaceDrawer(&h) orelse continue;
            if (drawer.y >= chrome.tab_top - 0.5) continue;
            var tabs_seen: usize = 0;
            for (h.t.ctx.nodes.items) |node| {
                if (!node.style.control or node.rect.h != 28 or node.rect.w < 100) continue;
                if (@abs(node.rect.y + 14 - (drawer.y + chrome.tab_height / 2)) > 0.5) continue;
                // Layout motion is applied after clipping, at paint time.
                // An extra vertical glide can put a tab outside its track.
                if (h.t.ctx.motion_store.layouts.get(node.style.layout_motion)) |move| {
                    try testing.expectApproxEqAbs(@as(f64, 0), move.ch[1].value, 0.5);
                }
                tabs_seen += 1;
            }
            try testing.expectEqual(@as(usize, 2), tabs_seen);
            samples += 1;
        }
        try testing.expect(samples >= 2);
    }
}

test "windowed workspace peek WWP-7: typing after an edge reveal dismisses it and keeps the text" {
    var h: Harness = undefined;
    try initSplit(&h, .horizontal);
    defer h.deinit();
    const composer = h.t.ctx.rects.get(h.a.view.composer_id) orelse return error.NoComposer;
    clickRect(&h, composer);
    h.t.typeText("Draft ");
    h.t.settle(1);

    const x = (h.t.ctx.size.w + h.a.view.sidebar_width) / 2;
    h.t.moveTo(x, 1);
    h.t.settle(1);
    try testing.expect(h.a.view.strip.active_tab_anchor != null);
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);

    h.t.typeText("日本語");
    h.t.settle(1);
    try testing.expect(h.a.view.strip.active_tab_anchor == null);
    try testing.expectEqualStrings("Draft 日本語", h.a.composer.text());
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
}

test "windowed chrome WC-8: available updates do not add a second control next to Back" {
    const updates = @import("view_updates.zig");
    const strip = @import("view_tab_strip.zig");
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    const next = "99.99.99";
    @memcpy(h.a.release.latest[0..next.len], next);
    h.a.release.latest_len = next.len;
    h.a.release.succeeded = true;
    for ([_]bool{ true, false }) |open| {
        h.a.view.sidebar_open = open;
        h.t.settle(1);
        try testing.expect(updates.topbarUpdatesWidth(&h.a) > 0);
        // A duplicate left-hand control collides with sidebar history
        // when open and wastes room before the first tab when collapsed.
        const baseline = strip.leftInset(&h.a);
        h.a.release.succeeded = false;
        h.a.release.latest_len = 0;
        h.t.settle(1);
        try testing.expectEqual(strip.leftInset(&h.a), baseline);
        h.a.release.latest_len = next.len;
        h.a.release.succeeded = true;
    }
}

test "windowed workspace peek: the first pixel opens tabs but an uninitialized pointer does not" {
    for ([_]bool{ false, true }) |fs| {
        var h: Harness = undefined;
        try initSplit(&h, .horizontal);
        defer h.deinit();
        h.a.settings.applyUiMode(.developer);
        h.a.view.sidebar_open = false;
        h.a.setFullScreen(fs);
        h.t.moveTo(0, 0);
        h.t.settle(1);
        try testing.expect(!h.a.view.fs_top_peek and h.a.view.strip.workspace_peek == null);
        const x = h.t.ctx.size.w / 2;
        h.t.moveTo(x, 0);
        h.t.settle(1);
        try testing.expect(if (fs) h.a.view.fs_top_peek else h.a.view.strip.workspace_peek != null);
        try testing.expect(h.t.ctx.wants_moves);
        h.t.moveTo(x, 210);
        h.t.advance(0.4);
        h.t.settle(1);
        try testing.expect(!h.a.view.fs_top_peek and h.a.view.strip.workspace_peek == null);
    }
}

test "windowed workspace peek WWP-8: moving away tucks tabs without shifting a split, returning cancels it" {
    for ([_]bool{ false, true }) |fs| {
        var h: Harness = undefined;
        try initSplit(&h, .horizontal);
        defer h.deinit();
        h.a.settings.applyUiMode(.developer);
        h.a.view.sidebar_open = false;
        h.a.setFullScreen(fs);
        h.t.settle(1);
        const frame = h.a.view.chrome;
        const x = h.t.ctx.size.w / 2;
        h.t.moveTo(x, 1);
        h.t.settle(1);
        try testing.expect(if (fs) h.a.view.fs_top_peek else h.a.view.strip.workspace_peek != null);
        h.t.moveTo(x, 210);
        h.t.advance(0.08);
        h.t.moveTo(x, 15);
        h.t.settle(1);
        try testing.expect(if (fs) h.a.view.fs_top_peek else h.a.view.strip.workspace_peek != null);
        h.t.moveTo(x, 210);
        // A delayed frame is scheduled for the end of the grace period.
        // settle() alone only drives immediate animation frames.
        h.t.advance(0.4);
        h.t.settle(1);
        try testing.expect(!h.a.view.fs_top_peek and h.a.view.strip.workspace_peek == null);
        try testing.expectEqual(frame, h.a.view.chrome);
    }
}

fn denseSplit(h: *Harness, dark: bool) !void {
    try h.init(dark);
    @import("top_bar_motion.zig").reset();
    h.a.settings.setText("surface", "opaque");
    h.a.settings.applyUiMode(.developer);
    h.a.view.sidebar_open = false;
    h.t.resize(1320, 740);
    h.t.settle(1);
    h.a.splitOpening(.horizontal, "b");
    for (0..4) |_| h.a.splitPane(.horizontal);
    h.a.focusPane(1);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 6), h.a.tabs.layout().?.panes.items.len);
    try testing.expectEqual(chrome.header_height + chrome.tab_height + 1, h.a.view.chrome.y);
}

test "dense windowed split: closing the sidebar leaves one continuous title surface with aligned separators" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try denseSplit(&h, dark);
        defer h.deinit();
        const image = try h.t.render(testing.allocator);
        defer image.deinit(testing.allocator);
        const scale = h.t.scale;
        const top: usize = @intFromFloat((chrome.header_height + 3) * scale);
        const pixels = std.mem.bytesAsSlice([4]u8, image.bytes)[top * image.width ..][0..image.width];
        for (h.a.view.strip.panes[0..5], h.a.view.strip.panes[1..6]) |left, right| {
            const a = left.slot_rect orelse return error.MissingLeft;
            const b = right.slot_rect orelse return error.MissingRight;
            const mid = (a.x + a.w + b.x) / 2;
            const page = pixels[@intFromFloat((a.x + 16) * scale)];
            // No strip of the window shell above the divider.
            try testing.expectEqual(page, pixels[@intFromFloat(mid * scale)]);
            var lines: usize = 0;
            for (h.t.ctx.nodes.items) |node| {
                const r = node.rect;
                if (node.style.background == null or r.w != 1 or r.y < a.y or r.y + r.h > a.y + a.h or r.h < 12) continue;
                if (@abs(r.x + 0.5 - mid) < 0.6) lines += 1;
            }
            try testing.expectEqual(@as(usize, 1), lines);
        }
    }
}

test "dense windowed split: the labeled switcher opens and closes without moving any chat" {
    var h: Harness = undefined;
    try denseSplit(&h, false);
    defer h.deinit();
    const bounds = h.a.view.strip.panes[1].body_rect orelse return error.MissingPane;
    const button = buttonNamed(&h, "Show workspace tabs") orelse return error.MissingSwitch;
    try testing.expect(h.t.hasText("Workspace tabs"));
    try testing.expect(button.x + button.w < h.t.ctx.size.w / 2);
    clickRect(&h, button);
    const hide = buttonNamed(&h, "Hide workspace tabs") orelse return error.MissingSwitch;
    try testing.expectEqual(button, hide);
    clickRect(&h, hide);
    try testing.expectEqual(bounds, h.a.view.strip.panes[1].body_rect.?);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.focus);
}

test "dense windowed split: quiet titles use the unused trailing space and leave room for controls on hover" {
    var h: Harness = undefined;
    try denseSplit(&h, false);
    defer h.deinit();
    const first = &h.a.view.strip.panes[0];
    const slot = first.slot_rect orelse return error.MissingPane;
    const x = first.title_x;
    try testing.expect(!first.controls);
    try testing.expect(first.title_x + first.title_w >= slot.x + slot.w - 14);
    h.t.moveTo(x + 3, slot.y + slot.h / 2);
    h.t.settle(1);
    try testing.expect(first.controls);
    try testing.expectEqual(x, first.title_x);
    try testing.expect(first.title_x + first.title_w <= slot.x + slot.w - 46);
}

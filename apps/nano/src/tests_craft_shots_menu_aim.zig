//! Before/after pictures and film frames of a pointer travelling diagonally
//! from a menu row into the submenu it opened (the safe triangle), from
//! synthetic data only. Skipped unless `NANO_CRAFT_SHOTS_DIR` is set; then
//! each test saves `<prefix>-<name>-<light|dark>[-fullscreen].png` stills
//! and `<prefix>-film-<name>-NNN.png` frames, one per 60 fps frame, and
//! appends `file,crop x,y,w,h,pointer x,y` (points) to `<prefix>-shots.csv`
//! (prefix from `NANO_CRAFT_SHOTS_PREFIX`, default "after"). It uses only
//! APIs a build without the safe triangle also has, so the same file renders
//! the "before" set on main.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const testing = std.testing;

const W: f32 = 1200;
const H: f32 = 780;

fn outDir() ?[]const u8 {
    return if (std.c.getenv("NANO_CRAFT_SHOTS_DIR")) |d| std.mem.span(d) else null;
}

fn prefix() []const u8 {
    return if (std.c.getenv("NANO_CRAFT_SHOTS_PREFIX")) |p| std.mem.span(p) else "after";
}

fn skipUnlessShooting() !void {
    if (outDir() == null) return error.SkipZigTest;
}

fn save(t: *ui.Tester, file: []const u8, crop: ui.Rect) !void {
    const dir = outDir() orelse return;
    var path_buf: [1024]u8 = undefined;
    try t.screenshot(try std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ dir, file }));
    const m = t.ctx.input.mouse;
    var line_buf: [768]u8 = undefined;
    const line = try std.fmt.bufPrint(&line_buf, "{s},{d:.0},{d:.0},{d:.0},{d:.0},{d:.1},{d:.1}\n", .{ file, crop.x, crop.y, crop.w, crop.h, m.x, m.y });
    var csv_buf: [1024]u8 = undefined;
    const csv = try std.fmt.bufPrint(&csv_buf, "{s}/{s}-shots.csv", .{ dir, prefix() });
    const old = std.Io.Dir.cwd().readFileAlloc(testing.io, csv, testing.allocator, .limited(4 << 20)) catch &.{};
    defer if (old.len > 0) testing.allocator.free(old);
    const all = try std.mem.concat(testing.allocator, u8, &.{ old, line });
    defer testing.allocator.free(all);
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = csv, .data = all });
}

fn still(t: *ui.Tester, name: []const u8, dark: bool, fullscreen: bool, crop: ui.Rect) !void {
    var buf: [256]u8 = undefined;
    try save(t, try std.fmt.bufPrint(&buf, "{s}-{s}-{s}{s}.png", .{ prefix(), name, if (dark) "dark" else "light", if (fullscreen) "-fullscreen" else "" }), crop);
}

fn frame(t: *ui.Tester, name: []const u8, n: usize, crop: ui.Rect) !void {
    var buf: [256]u8 = undefined;
    try save(t, try std.fmt.bufPrint(&buf, "{s}-film-{s}-{d:0>3}.png", .{ prefix(), name, n }), crop);
}

fn replace(list: anytype, text: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, dark: bool, fullscreen: bool) !void {
        theme.registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = dark;
        h.a.account.scope = .local;
        h.a.device_id = try testing.allocator.dupe(u8, "local");
        h.a.new_harness = try testing.allocator.dupe(u8, "graff");
        h.a.models_for = try testing.allocator.dupe(u8, "graff");
        try replace(&h.a.spaces,
            \\[{"id":"p","deviceId":"local","path":"/synthetic/fieldnotes","name":"fieldnotes"}]
        );
        try replace(&h.a.chats,
            \\[{"id":"a","deviceId":"local","title":"Tune the cache warmer","spaceId":"p","archived":false,"lastMessageAt":"2026-11-30T09:00:00Z"},
            \\ {"id":"b","deviceId":"local","title":"Sketch the onboarding copy","spaceId":"p","archived":false,"lastMessageAt":"2026-11-29T09:00:00Z"}]
        );
        try replace(&h.a.models,
            \\[{"id":"openai/synthetic-fast","label":"Synthetic Fast","description":"128k context","maker":"openai","billing":"credits","reasoningLevels":["low","high"]},
            \\ {"id":"openai/synthetic-max","label":"Synthetic Max","description":"256k context","maker":"openai","billing":"credits","reasoningLevels":["high","max"]},
            \\ {"id":"openai/synthetic-mini","label":"Synthetic Mini","description":"64k context","maker":"openai","billing":"credits","reasoningLevels":["low"]},
            \\ {"id":"anthropic/synthetic-thought","label":"Synthetic Thought","description":"200k context","maker":"anthropic","billing":"credits","reasoningLevels":["low","high"]}]
        );
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = W, .height = H, .dark = dark, .theme = theme.ui(dark) });
        if (fullscreen) h.a.setFullScreen(true);
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }
};

const Leg = struct { x0: f32, y0: f32, x1: f32, y1: f32 };

/// Frames for a straight move at `speed` points per 60 fps frame.
fn frames(l: Leg, speed: f32) usize {
    const d = @sqrt((l.x1 - l.x0) * (l.x1 - l.x0) + (l.y1 - l.y0) * (l.y1 - l.y0));
    return @max(1, @as(usize, @intFromFloat(@ceil(d / speed))));
}

fn at(l: Leg, f: f32) [2]f32 {
    return .{ l.x0 + (l.x1 - l.x0) * f, l.y0 + (l.y1 - l.y0) * f };
}

// The sidebar's View options: Organize open, the pointer heading for its
// submenu's last row across Sort and Last activity, at 420 points a second.

const view_speed: f32 = 7;

fn openOrganize(h: *Harness) !struct { leg: Leg, crop: ui.Rect } {
    @import("view_sidebar_menus.zig").openView(&h.a);
    h.t.settle(0.3);
    const organize = h.t.findText("Organize") orelse return error.NoOrganize;
    h.t.moveTo(organize.x + 12, organize.y + organize.h / 2);
    h.t.settle(0.3);
    h.t.frame();
    if (h.a.view.menus.open != @as(?usize, 0)) return error.OrganizeNotOpen;
    const sub = h.a.view.menus.sub_rect orelse return error.NoSubmenu;
    const leg: Leg = .{ .x0 = organize.x + 12, .y0 = organize.y + organize.h / 2, .x1 = sub.x + 18, .y1 = sub.y + sub.h - 24 };
    const top = organize.y - 150;
    const crop: ui.Rect = .{ .x = organize.x - 48, .y = top, .w = sub.x + sub.w + 20 - (organize.x - 48), .h = @max(sub.y + sub.h, organize.y + 140) + 24 - top };
    return .{ .leg = leg, .crop = crop };
}

test "craft shot: View options while the pointer crosses Sort and Last activity toward Organize's submenu" {
    try skipUnlessShooting();
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |fullscreen| {
        var h: Harness = undefined;
        try h.init(dark, fullscreen);
        defer h.deinit();
        const got = try openOrganize(&h);
        const n = frames(got.leg, view_speed);
        // Stop over Last activity, 70% of the way, still moving.
        const stop = (n * 7) / 10;
        for (1..stop + 1) |i| {
            const p = at(got.leg, @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)));
            h.t.moveTo(p[0], p[1]);
        }
        try still(&h.t, "view-menu-aim", dark, fullscreen, got.crop);
    };
}

test "craft shot film: View options, a diagonal from Organize into its submenu" {
    try skipUnlessShooting();
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark, false);
        defer h.deinit();
        const got = try openOrganize(&h);
        const name = if (dark) "view-dark" else "view-light";
        var k: usize = 0;
        // A beat on Organize, the move, then a beat inside the submenu.
        for (0..18) |_| {
            h.t.frame();
            try frame(&h.t, name, k, got.crop);
            k += 1;
        }
        const n = frames(got.leg, view_speed);
        for (1..n + 1) |i| {
            const p = at(got.leg, @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)));
            h.t.moveTo(p[0], p[1]);
            try frame(&h.t, name, k, got.crop);
            k += 1;
        }
        for (0..36) |_| {
            h.t.frame();
            try frame(&h.t, name, k, got.crop);
            k += 1;
        }
    }
}

// The model picker: Synthetic Fast's detail card showing, the pointer
// heading for the card across Synthetic Max, at 360 points a second.

const picker_speed: f32 = 6;

fn rowText(h: *Harness, label: []const u8) ?ui.Rect {
    const chip = h.a.view.chip_anchor orelse return null;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |t| if (std.mem.eql(u8, t.str, label) and n.rect.y + n.rect.h < chip.y) return n.rect,
        else => {},
    };
    return null;
}

fn openFastCard(h: *Harness) !struct { leg: Leg, crop: ui.Rect } {
    h.a.togglePicker();
    h.t.settle(1);
    const fast = rowText(h, "Synthetic Fast") orelse return error.NoFast;
    h.t.moveTo(fast.x + 8, fast.y + fast.h / 2);
    h.t.advance(0.3);
    const card = h.a.view.model_picker.detail_rect orelse return error.NoCard;
    const leg: Leg = .{ .x0 = fast.x + 8, .y0 = fast.y + fast.h / 2, .x1 = card.x + 18, .y1 = card.y + card.h * 0.75 };
    const top = @min(card.y, fast.y) - 90;
    const left = fast.x - 48;
    const crop: ui.Rect = .{ .x = left, .y = top, .w = card.x + card.w + 20 - left, .h = @max(card.y + card.h, fast.y + 120) + 24 - top };
    return .{ .leg = leg, .crop = crop };
}

test "craft shot: the model picker's detail card while the pointer crosses another row toward it" {
    try skipUnlessShooting();
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |fullscreen| {
        var h: Harness = undefined;
        try h.init(dark, fullscreen);
        defer h.deinit();
        const got = try openFastCard(&h);
        const n = frames(got.leg, picker_speed);
        // Over Synthetic Max, still moving.
        const max = rowText(&h, "Synthetic Max") orelse return error.NoMax;
        var i: usize = 1;
        while (i <= n) : (i += 1) {
            const p = at(got.leg, @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)));
            h.t.moveTo(p[0], p[1]);
            if (p[1] > max.y + max.h + 4) break;
        }
        try still(&h.t, "picker-menu-aim", dark, fullscreen, got.crop);
    };
}

test "craft shot film: the model picker, a diagonal from a row into its detail card" {
    try skipUnlessShooting();
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark, false);
        defer h.deinit();
        const got = try openFastCard(&h);
        const name = if (dark) "picker-dark" else "picker-light";
        var k: usize = 0;
        for (0..18) |_| {
            h.t.frame();
            try frame(&h.t, name, k, got.crop);
            k += 1;
        }
        const n = frames(got.leg, picker_speed);
        for (1..n + 1) |i| {
            const p = at(got.leg, @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)));
            h.t.moveTo(p[0], p[1]);
            try frame(&h.t, name, k, got.crop);
            k += 1;
        }
        for (0..36) |_| {
            h.t.frame();
            try frame(&h.t, name, k, got.crop);
            k += 1;
        }
    }
}

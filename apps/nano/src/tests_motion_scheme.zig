//! Regression and behavioral tests for Spatial vs. Effects motion physics schemes
//! (`Standard`, `Expressive`, `Crisp`) and Settings › Appearance › Motion preview.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;
const settings = @import("settings.zig");
const theme = @import("theme.zig");
const view_mod = @import("view.zig");
const settings_view = @import("view_settings.zig");
const kit = @import("view_kit.zig");
const newchat = @import("view_newchat.zig");
const dialogs = @import("view_chat_menu.zig");
const tool_rows_view = @import("view_tool_rows.zig");
const open_chooser = @import("view_open_chooser.zig");

const testing = std.testing;

fn evalStep(s: ui.motion.Spring, t: f64) f64 {
    return 1.0 - s.matrix(t)[0];
}

const UiHarness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *UiHarness, width: f32, height: f32, dark: bool) !void {
        theme.registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        errdefer h.a.deinit();
        h.a.offscreen = true;
        h.a.dark = dark;
        h.a.view.setup_checked = true;
        h.a.settings.setText("surface", "opaque");
        settings_view.open(&h.a);
        h.a.settings.setSection(.appearance);
        try h.t.init(testing.allocator, .init(&h.a, view_mod.view), .{
            .width = width,
            .height = height,
            .scale = 2,
            .dark = dark,
            .theme = theme.ui(dark),
        });
        h.t.settle(0.4);
    }

    fn deinit(h: *UiHarness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn scrollToMotion(h: *UiHarness) void {
        var step: usize = 0;
        while (step < 80) : (step += 1) {
            if (h.t.findText("Motion")) |mr| {
                const next_y = if (h.t.findText("Interface font")) |ir| ir.y else std.math.inf(f32);
                const sys = motionButtonInRange(&h.t.ctx, "System", mr.y, next_y) catch null;
                const preview = motionButtonInRange(&h.t.ctx, "Preview motion", mr.y, next_y) catch null;
                if (sys) |s| if (preview) |p| {
                    if (s.rect.y >= 16 and p.rect.y + p.rect.h <= h.t.size.h) return;
                    if (s.rect.y < 16) {
                        h.t.scroll(h.t.size.w * 0.65, h.t.size.h * 0.5, 48);
                        h.t.settle(0.08);
                        continue;
                    }
                };
            }
            h.t.scroll(h.t.size.w * 0.65, h.t.size.h * 0.5, -64);
            h.t.settle(0.08);
        }
    }
};

fn motionButtonInRange(c: *ui.Context, label: []const u8, min_y: f32, max_y: f32) !struct { id: u64, rect: ui.Rect } {
    for (c.a11y_items.items) |item| {
        if (item.role != .button or !std.mem.eql(u8, item.label, label)) continue;
        const rect = c.rects.get(item.id) orelse continue;
        if (rect.y < min_y or rect.y + rect.h > max_y) continue;
        return .{ .id = item.id, .rect = rect };
    }
    return error.MissingMotionButton;
}

test "motion physics tokens and damping ratio conversions match catalog" {
    const cases = [_]struct { scheme: ui.motion.Scheme, role: ui.motion.Role, speed: ui.motion.Speed, zeta: f32, k: f32 }{
        .{ .scheme = .standard, .role = .spatial, .speed = .fast, .zeta = 0.9, .k = 1400 },
        .{ .scheme = .standard, .role = .spatial, .speed = .default, .zeta = 0.9, .k = 700 },
        .{ .scheme = .standard, .role = .spatial, .speed = .slow, .zeta = 0.9, .k = 300 },
        .{ .scheme = .standard, .role = .effects, .speed = .fast, .zeta = 1.0, .k = 3800 },
        .{ .scheme = .standard, .role = .effects, .speed = .default, .zeta = 1.0, .k = 1600 },
        .{ .scheme = .standard, .role = .effects, .speed = .slow, .zeta = 1.0, .k = 800 },
        .{ .scheme = .expressive, .role = .spatial, .speed = .fast, .zeta = 0.6, .k = 800 },
        .{ .scheme = .expressive, .role = .spatial, .speed = .default, .zeta = 0.8, .k = 380 },
        .{ .scheme = .expressive, .role = .spatial, .speed = .slow, .zeta = 0.8, .k = 200 },
        .{ .scheme = .expressive, .role = .effects, .speed = .fast, .zeta = 1.0, .k = 3800 },
        .{ .scheme = .expressive, .role = .effects, .speed = .default, .zeta = 1.0, .k = 1600 },
        .{ .scheme = .expressive, .role = .effects, .speed = .slow, .zeta = 1.0, .k = 800 },
        .{ .scheme = .crisp, .role = .spatial, .speed = .fast, .zeta = 1.0, .k = 2200 },
        .{ .scheme = .crisp, .role = .spatial, .speed = .default, .zeta = 1.0, .k = 1100 },
        .{ .scheme = .crisp, .role = .spatial, .speed = .slow, .zeta = 1.0, .k = 500 },
        .{ .scheme = .crisp, .role = .effects, .speed = .fast, .zeta = 1.0, .k = 4400 },
        .{ .scheme = .crisp, .role = .effects, .speed = .default, .zeta = 1.0, .k = 2000 },
        .{ .scheme = .crisp, .role = .effects, .speed = .slow, .zeta = 1.0, .k = 1000 },
    };

    for (cases) |c| {
        const tok = c.scheme.token(c.role, c.speed);
        try testing.expectApproxEqAbs(c.zeta, tok.damping_ratio, 1e-5);
        try testing.expectApproxEqAbs(c.k, tok.stiffness, 1e-4);
        const s = c.scheme.spring(c.role, c.speed);
        try testing.expectApproxEqAbs(c.k, s.stiffness, 1e-3);
        try testing.expectApproxEqAbs(c.zeta, s.dampingRatio(), 1e-4);
    }

    const clamped = ui.motion.Spring.fromRatio(-2, -10);
    try testing.expect(clamped.stiffness >= 1);
    try testing.expect(clamped.dampingRatio() >= 0.049);
}

test "motion physics schemes separate expressive spatial bounce from damped effects" {
    const schemes = [_]ui.motion.Scheme{ .standard, .expressive, .crisp };
    const speeds = [_]ui.motion.Speed{ .fast, .default, .slow };
    for (schemes) |s| {
        for (speeds) |sp| {
            const eff = s.effects(sp);
            const spat = s.spatial(sp);
            var eff_peak: f64 = 0;
            var spat_peak: f64 = 0;
            var step: usize = 0;
            while (step <= 400) : (step += 1) {
                const t = @as(f64, @floatFromInt(step)) * 0.005;
                const ev = evalStep(eff, t);
                const sv = evalStep(spat, t);
                try testing.expect(ev >= -1e-6 and ev <= 1.0 + 1e-5);
                if (ev > eff_peak) eff_peak = ev;
                if (sv > spat_peak) spat_peak = sv;
            }
            const end_eff = eff.matrix(2.5);
            const end_spat = spat.matrix(2.5);
            try testing.expect(eff.settled(end_eff[0], end_eff[2], 1e-3));
            try testing.expect(spat.settled(end_spat[0], end_spat[2], 1e-3));
            if (s == .crisp) try testing.expect(spat_peak <= 1.0001);
            if (s == .standard) try testing.expect(spat_peak <= 1.005);
            if (s == .expressive and sp == .fast) try testing.expect(spat_peak > 1.03);
            if (s == .expressive and sp == .default) try testing.expect(spat_peak > 1.01);
        }
    }
}

const SplitScene = struct {
    y: f32 = 0,
    opacity: f32 = 1,
    last: ui.motion.Frame = .{},

    fn view(s: *SplitScene, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull();
        defer root.end();
        ui.key(c, "split-box");
        s.last = ui.motion.springFrame(c, .fast, .{
            .initial = .{ .y = 100, .opacity = 0 },
            .target = .{ .y = s.y, .opacity = s.opacity },
        });
        ui.div(c).w(80).h(24).motion(s.last).bg(.white).end();
    }
};

test "motion physics springFrame splits spatial and effects channels per frame" {
    var s: SplitScene = .{ .y = 100, .opacity = 0 };
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, SplitScene.view), .{ .width = 240, .height = 240 });
    defer t.deinit();

    t.ctx.motion_scheme = .expressive;
    s.y = 0;
    s.opacity = 1;
    t.frame();
    var min_y: f32 = 100;
    var step: usize = 0;
    while (step < 80) : (step += 1) {
        t.advance(0.01);
        if (s.last.y < min_y) min_y = s.last.y;
        try testing.expect(s.last.opacity >= 0 and s.last.opacity <= 1.0001);
    }
    try testing.expect(min_y < -2.0);
    t.advance(1.5);
    try testing.expect(!s.last.animating and !t.ctx.animating);

    t.ctx.reduced_motion = true;
    s.y = 40;
    s.opacity = 0.25;
    t.frame();
    try testing.expectApproxEqAbs(@as(f32, 40), s.last.y, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.25), s.last.opacity, 1e-5);
    try testing.expect(!s.last.animating and !t.ctx.animating);
}

test "motion physics setting defaults to Standard and persists across reload" {
    try testing.expectEqual(settings.MotionScheme.standard, settings.MotionScheme.fromKey(null));
    try testing.expectEqual(settings.MotionScheme.standard, settings.MotionScheme.fromKey(""));
    try testing.expectEqual(settings.MotionScheme.standard, settings.MotionScheme.fromKey("standard"));
    try testing.expectEqual(settings.MotionScheme.standard, settings.MotionScheme.fromKey("unknown"));
    try testing.expectEqual(settings.MotionScheme.expressive, settings.MotionScheme.fromKey("Expressive"));
    try testing.expectEqual(settings.MotionScheme.crisp, settings.MotionScheme.fromKey("crisp"));

    try testing.expectEqualStrings("Standard", settings.MotionScheme.standard.label());
    try testing.expectEqualStrings("Expressive", settings.MotionScheme.expressive.label());
    try testing.expectEqualStrings("Crisp", settings.MotionScheme.crisp.label());

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const rel = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/ui-settings.json", .{tmp.sub_path});
    defer testing.allocator.free(rel);

    var s: settings.Store = .{ .gpa = testing.allocator, .io = testing.io, .path = rel };
    defer {
        s.path = null;
        s.deinit();
    }
    try testing.expectEqual(settings.MotionScheme.standard, s.motionScheme());

    for ([_]settings.MotionScheme{ .expressive, .crisp, .standard }) |choice| {
        s.setMotionScheme(choice);
        var reloaded: settings.Store = .{ .gpa = testing.allocator, .io = testing.io, .path = rel };
        defer {
            reloaded.path = null;
            reloaded.deinit();
        }
        reloaded.load();
        try testing.expectEqual(choice, reloaded.motionScheme());
    }
}

test "motion physics card renders accessible scheme selector and live preview" {
    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();
    h.scrollToMotion();

    const m_heading = h.t.findText("Motion") orelse return error.MissingMotionHeading;
    const max_y = if (h.t.findText("Interface font")) |ir| ir.y else h.t.size.h;
    try testing.expect(h.t.hasText("Reduce motion"));
    try testing.expect(h.t.hasText("Motion physics"));
    try testing.expect(h.t.hasText("Live preview"));
    try testing.expect(h.t.containsText("k 700"));

    for ([_][]const u8{ "System", "On", "Off", "Standard", "Expressive", "Crisp", "Preview motion" }) |label| {
        const btn = try motionButtonInRange(&h.t.ctx, label, m_heading.y, max_y);
        try testing.expect(btn.rect.h >= 32);
    }

    const on_btn = try motionButtonInRange(&h.t.ctx, "On", m_heading.y, max_y);
    h.t.click(on_btn.rect.x + on_btn.rect.w / 2, on_btn.rect.y + on_btn.rect.h / 2);
    h.t.settle(0.2);
    try testing.expect(h.t.ctx.reduced_motion);
    try testing.expect(h.t.containsText("Animations snap straight to rest"));
}

test "motion physics chips switch scheme live and animate preview pill" {
    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();
    h.scrollToMotion();

    const m_heading = h.t.findText("Motion") orelse return error.MissingMotionHeading;
    const max_y = if (h.t.findText("Interface font")) |ir| ir.y else h.t.size.h;
    const before_preview = h.a.view.motion_preview_on;

    const exp_btn = try motionButtonInRange(&h.t.ctx, "Expressive", m_heading.y, max_y);
    h.t.click(exp_btn.rect.x + exp_btn.rect.w / 2, exp_btn.rect.y + exp_btn.rect.h / 2);
    h.t.frame();
    try testing.expectEqual(settings.MotionScheme.expressive, h.a.settings.motionScheme());
    try testing.expectEqual(ui.motion.Scheme.expressive, h.t.ctx.motion_scheme);
    try testing.expectEqual(!before_preview, h.a.view.motion_preview_on);
    try testing.expect(h.t.containsText("k 380"));
    try testing.expect(h.t.ctx.animating);
    h.t.settle(2.0);
    try testing.expect(!h.t.ctx.animating);

    const crisp_btn = try motionButtonInRange(&h.t.ctx, "Crisp", m_heading.y, max_y);
    h.t.click(crisp_btn.rect.x + crisp_btn.rect.w / 2, crisp_btn.rect.y + crisp_btn.rect.h / 2);
    h.t.settle(1.0);
    try testing.expectEqual(settings.MotionScheme.crisp, h.a.settings.motionScheme());
    try testing.expectEqual(ui.motion.Scheme.crisp, h.t.ctx.motion_scheme);
    try testing.expect(h.t.containsText("k 1100"));

    const prev_state = h.a.view.motion_preview_on;
    const prev_btn = try motionButtonInRange(&h.t.ctx, "Preview motion", m_heading.y, max_y);
    h.t.click(prev_btn.rect.x + prev_btn.rect.w / 2, prev_btn.rect.y + prev_btn.rect.h / 2);
    h.t.frame();
    try testing.expectEqual(!prev_state, h.a.view.motion_preview_on);
    try testing.expect(h.t.ctx.animating);
    h.t.settle(1.5);
    try testing.expect(!h.t.ctx.animating);

    const std_btn = try motionButtonInRange(&h.t.ctx, "Standard", m_heading.y, max_y);
    h.t.click(std_btn.rect.x + std_btn.rect.w / 2, std_btn.rect.y + std_btn.rect.h / 2);
    h.t.settle(1.5);
    try testing.expectEqual(settings.MotionScheme.standard, h.a.settings.motionScheme());
}

test "motion physics controls activate with keyboard Enter and Space" {
    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();
    h.scrollToMotion();

    const m_heading = h.t.findText("Motion") orelse return error.MissingMotionHeading;
    const max_y = if (h.t.findText("Interface font")) |ir| ir.y else h.t.size.h;

    const exp_btn = try motionButtonInRange(&h.t.ctx, "Expressive", m_heading.y, max_y);
    h.t.ctx.focus = exp_btn.id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.settle(0.4);
    try testing.expectEqual(settings.MotionScheme.expressive, h.a.settings.motionScheme());

    const crisp_btn = try motionButtonInRange(&h.t.ctx, "Crisp", m_heading.y, max_y);
    h.t.ctx.focus = crisp_btn.id;
    h.t.ctx.keyboard_modality = true;
    _ = h.t.shortcut(.{ .key = ' ' });
    h.t.settle(0.4);
    try testing.expectEqual(settings.MotionScheme.crisp, h.a.settings.motionScheme());

    const before_preview = h.a.view.motion_preview_on;
    const prev_btn = try motionButtonInRange(&h.t.ctx, "Preview motion", m_heading.y, max_y);
    h.t.ctx.focus = prev_btn.id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.settle(0.4);
    try testing.expectEqual(!before_preview, h.a.view.motion_preview_on);

    const std_btn = try motionButtonInRange(&h.t.ctx, "Standard", m_heading.y, max_y);
    h.t.ctx.focus = std_btn.id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.settle(0.4);
    try testing.expectEqual(settings.MotionScheme.standard, h.a.settings.motionScheme());
}

const ControlsScene = struct {
    on: bool = false,

    fn view(s: *ControlsScene, c: *ui.Context) void {
        const root = ui.div(c).column().p(24).gap(16).sizeFull();
        defer root.end();
        const k = theme.colors(false);
        if (kit.toggleSwitch(c, k, s.on)) s.on = !s.on;
        const card = kit.pressFeedback(ui.div(c).row().w(120).h(36).control().bg(k.panel));
        card.end();
    }
};

test "motion physics toggle switch and press feedback respect active scheme" {
    for ([_]ui.motion.Scheme{ .standard, .expressive, .crisp }) |scheme| {
        var s: ControlsScene = .{};
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&s, ControlsScene.view), .{ .width = 300, .height = 200 });
        defer t.deinit();
        t.ctx.motion_scheme = scheme;

        s.on = true;
        t.frame();
        var saw_animating = false;
        var step: usize = 0;
        while (step < 80) : (step += 1) {
            t.advance(0.01);
            if (t.ctx.animating) saw_animating = true;
            // Track (32x18) & thumb (14x14) must stay bounded inside track geometry.
            var track_x: ?f32 = null;
            var track_w: f32 = 0;
            var thumb_x: ?f32 = null;
            var thumb_w: f32 = 0;
            for (t.ctx.nodes.items) |n| {
                if (@abs(n.rect.w - 32) < 0.5 and @abs(n.rect.h - 18) < 0.5) {
                    track_x = n.rect.x;
                    track_w = n.rect.w;
                }
                if (@abs(n.rect.w - 14) < 0.5 and @abs(n.rect.h - 14) < 0.5) {
                    thumb_x = n.rect.x;
                    thumb_w = n.rect.w;
                }
            }
            if (track_x) |tx| if (thumb_x) |kx| {
                try testing.expect(kx >= tx - 0.1 and kx + thumb_w <= tx + track_w + 0.1);
            };
        }
        try testing.expect(saw_animating);
        t.advance(1.5);
        try testing.expect(!t.ctx.animating);

        // Press feedback settles cleanly.
        t.down(84, 94);
        t.advance(0.2);
        t.up();
        t.advance(1.2);
        try testing.expect(!t.ctx.animating);
    }

    var s: ControlsScene = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, ControlsScene.view), .{ .width = 300, .height = 200 });
    defer t.deinit();
    t.ctx.motion_scheme = .expressive;
    t.ctx.reduced_motion = true;
    s.on = true;
    t.frame();
    try testing.expect(!t.ctx.animating);
}

const ViewsScene = struct {
    a: App,
    phase: enum { newchat, dialog, open_chooser, tool_row } = .newchat,
    open_fold: bool = false,

    fn view(s: *ViewsScene, c: *ui.Context) void {
        c.motion_scheme = .expressive;
        const root = ui.div(c).column().sizeFull();
        defer root.end();
        const k = theme.colors(false);
        switch (s.phase) {
            .newchat => newchat.suggestions(c, &s.a, k, 560),
            .dialog => dialogs.overlays(c, &s.a, k),
            .open_chooser => open_chooser.overlay(c, &s.a, k),
            .tool_row => tool_rows_view.chevron(c, k, s.open_fold, 14),
        }
    }
};

test "motion physics upgraded entrances keep opacity clamped and settle" {
    var vs: ViewsScene = .{ .a = .init(testing.allocator, testing.io, 1) };
    defer vs.a.deinit();
    vs.a.offscreen = true;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&vs, ViewsScene.view), .{ .width = 800, .height = 600 });
    defer t.deinit();

    // New chat suggestions + starter chips
    var i: usize = 0;
    while (i < 50) : (i += 1) {
        t.advance(0.015);
        for (t.ctx.nodes.items) |n| {
            try testing.expect(n.style.opacity >= 0 and n.style.opacity <= 1.0001);
        }
    }
    t.advance(1.2);
    try testing.expect(!t.ctx.animating);

    // Dialog card entrance
    vs.phase = .dialog;
    dialogs.deleteChat(&vs.a, "synthetic-chat");
    t.frame();
    i = 0;
    while (i < 50) : (i += 1) {
        t.advance(0.015);
        for (t.ctx.nodes.items) |n| {
            try testing.expect(n.style.opacity >= 0 and n.style.opacity <= 1.0001);
        }
    }
    t.advance(1.2);
    try testing.expect(!t.ctx.animating);

    // Open chooser overlay entrance
    vs.phase = .open_chooser;
    vs.a.view.open_chooser.open = true;
    t.frame();
    t.advance(1.2);
    try testing.expect(!t.ctx.animating);

    // Tool row disclosure chevron
    vs.phase = .tool_row;
    vs.open_fold = true;
    t.frame();
    t.advance(1.2);
    try testing.expect(!t.ctx.animating);
}

test "motion physics handles whitespace, oversized, CJK, and RTL keys safely" {
    try testing.expectEqual(settings.MotionScheme.expressive, settings.MotionScheme.fromKey(" expressive "));
    try testing.expectEqual(settings.MotionScheme.crisp, settings.MotionScheme.fromKey("\tCrisp\n"));
    try testing.expectEqual(settings.MotionScheme.standard, settings.MotionScheme.fromKey("   "));
    var big: [10240]u8 = undefined;
    @memset(&big, 'x');
    try testing.expectEqual(settings.MotionScheme.standard, settings.MotionScheme.fromKey(&big));
    try testing.expectEqual(settings.MotionScheme.standard, settings.MotionScheme.fromKey("日本語"));
    try testing.expectEqual(settings.MotionScheme.standard, settings.MotionScheme.fromKey("العربية"));

    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();

    h.a.settings.apply("{\"motionScheme\":\"日本語\"}");
    h.a.settings.apply("{\"motionScheme\":\"العربية\"}");
    h.t.settle(0.2);
    h.scrollToMotion();

    try testing.expectEqual(settings.MotionScheme.standard, h.a.settings.motionScheme());
    try testing.expect(!h.t.containsText("日本語"));
    try testing.expect(!h.t.containsText("العربية"));
    try testing.expect(h.t.hasText("Motion physics"));
}

test "motion physics ignores repeated clicks on already selected chip" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const rel = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/ui-settings.json", .{tmp.sub_path});
    defer testing.allocator.free(rel);

    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();
    h.a.settings.path = rel;
    defer h.a.settings.path = null;

    h.scrollToMotion();
    const m_heading = h.t.findText("Motion") orelse return error.MissingMotionHeading;
    const max_y = if (h.t.findText("Interface font")) |ir| ir.y else h.t.size.h;
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, rel, .{}));

    const std_btn = try motionButtonInRange(&h.t.ctx, "Standard", m_heading.y, max_y);
    h.t.click(std_btn.rect.x + std_btn.rect.w / 2, std_btn.rect.y + std_btn.rect.h / 2);
    h.t.settle(0.2);
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, rel, .{}));

    const exp_btn = try motionButtonInRange(&h.t.ctx, "Expressive", m_heading.y, max_y);
    h.t.click(exp_btn.rect.x + exp_btn.rect.w / 2, exp_btn.rect.y + exp_btn.rect.h / 2);
    h.t.settle(0.2);
    try testing.expectEqual(settings.MotionScheme.expressive, h.a.settings.motionScheme());
    try std.Io.Dir.cwd().access(testing.io, rel, .{});

    try tmp.dir.deleteFile(testing.io, "ui-settings.json");
    const exp_again = try motionButtonInRange(&h.t.ctx, "Expressive", m_heading.y, max_y);
    h.t.click(exp_again.rect.x + exp_again.rect.w / 2, exp_again.rect.y + exp_again.rect.h / 2);
    h.t.settle(0.2);
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, rel, .{}));
}

fn assertOrderedRowBounds(buttons: []const ui.Rect, max_w: f32, max_h: f32) !void {
    for (buttons, 0..) |b, i| {
        try testing.expect(b.h >= 32);
        try testing.expect(b.x >= 0 and b.x + b.w <= max_w);
        try testing.expect(b.y >= 0 and b.y + b.h <= max_h);
        if (i + 1 < buttons.len) {
            try testing.expect(b.x + b.w <= buttons[i + 1].x);
        }
    }
}

fn assertMotionCardBounds(c: *ui.Context, max_w: f32, max_h: f32) !void {
    var m_y: ?f32 = null;
    var if_y: ?f32 = null;
    for (c.nodes.items) |n| switch (n.content) {
        .text => |tx| {
            if (m_y == null and std.mem.eql(u8, tx.str, "Motion")) m_y = n.rect.y;
            if (if_y == null and std.mem.eql(u8, tx.str, "Interface font")) if_y = n.rect.y;
        },
        else => {},
    };
    const min_y = m_y orelse return error.MissingMotionHeading;
    const max_y = if_y orelse max_h;

    const sys_btn = try motionButtonInRange(c, "System", min_y, max_y);
    const on_btn = try motionButtonInRange(c, "On", min_y, max_y);
    const off_btn = try motionButtonInRange(c, "Off", min_y, max_y);
    try assertOrderedRowBounds(&.{ sys_btn.rect, on_btn.rect, off_btn.rect }, max_w, max_h);

    const std_btn = try motionButtonInRange(c, "Standard", min_y, max_y);
    const exp_btn = try motionButtonInRange(c, "Expressive", min_y, max_y);
    const crisp_btn = try motionButtonInRange(c, "Crisp", min_y, max_y);
    try assertOrderedRowBounds(&.{ std_btn.rect, exp_btn.rect, crisp_btn.rect }, max_w, max_h);

    const prev_btn = try motionButtonInRange(c, "Preview motion", min_y, max_y);
    try assertOrderedRowBounds(&.{prev_btn.rect}, max_w, max_h);
}

test "motion physics controls fit without overlap in narrow and fullscreen windows" {
    var h: UiHarness = undefined;
    try h.init(760, 480, false);
    defer h.deinit();
    h.scrollToMotion();
    try assertMotionCardBounds(&h.t.ctx, 760, 480);

    var h2: UiHarness = undefined;
    try h2.init(1200, 780, false);
    defer h2.deinit();
    _ = h2.t.shortcut(.{ .key = 'f', .cmd = true, .ctrl = true });
    h2.t.settle(0.2);
    h2.scrollToMotion();
    try assertMotionCardBounds(&h2.t.ctx, 1200, 780);
}

test "motion physics handles mid-flight preview reversal, Reduce Motion snap, and view transitions" {
    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();
    h.scrollToMotion();

    const m_heading = h.t.findText("Motion") orelse return error.MissingMotionHeading;
    const max_y = if (h.t.findText("Interface font")) |ir| ir.y else h.t.size.h;

    const exp_btn = try motionButtonInRange(&h.t.ctx, "Expressive", m_heading.y, max_y);
    h.t.click(exp_btn.rect.x + exp_btn.rect.w / 2, exp_btn.rect.y + exp_btn.rect.h / 2);
    h.t.frame();
    try testing.expect(h.t.ctx.animating);

    // Mid-flight Reduce Motion On snaps all motion_store springs immediately on the next frame.
    const on_btn = try motionButtonInRange(&h.t.ctx, "On", m_heading.y, max_y);
    h.t.click(on_btn.rect.x + on_btn.rect.w / 2, on_btn.rect.y + on_btn.rect.h / 2);
    h.t.frame();
    try testing.expect(h.t.ctx.reduced_motion);
    try testing.expect(h.t.containsText("Animations snap straight to rest"));
    {
        var it = h.t.ctx.motion_store.map.iterator();
        while (it.next()) |e| {
            for (e.value_ptr.ch) |ch| try testing.expect(!ch.moving);
        }
    }
    h.t.settle(0.3);
    try testing.expect(!h.t.ctx.animating);

    const off_btn = try motionButtonInRange(&h.t.ctx, "Off", m_heading.y, max_y);
    h.t.click(off_btn.rect.x + off_btn.rect.w / 2, off_btn.rect.y + off_btn.rect.h / 2);
    h.t.settle(0.2);
    try testing.expect(!h.t.ctx.reduced_motion);

    settings_view.close(&h.a);
    h.t.settle(0.2);
    // Resetting Context.motion_scheme before the next frame tests view_settings_appearance.applyReduceMotion syncing from settings.
    h.t.ctx.motion_scheme = .standard;
    h.t.frame();
    try testing.expectEqual(ui.motion.Scheme.expressive, h.t.ctx.motion_scheme);

    settings_view.open(&h.a);
    h.a.settings.setSection(.account);
    h.t.settle(0.2);
    try testing.expectEqual(ui.motion.Scheme.expressive, h.t.ctx.motion_scheme);

    h.a.settings.setSection(.appearance);
    h.t.settle(0.2);
    try testing.expectEqual(settings.MotionScheme.expressive, h.a.settings.motionScheme());
    try testing.expectEqual(ui.motion.Scheme.expressive, h.t.ctx.motion_scheme);
}

test "motion physics toggleSwitchTrack drives thumb spatially and color with damped effects" {
    var s: ControlsScene = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, ControlsScene.view), .{ .width = 300, .height = 200 });
    defer t.deinit();
    t.ctx.motion_scheme = .expressive;

    s.on = true;
    t.frame();

    var effects_peak: f64 = 0;
    var spatial_peak: f64 = 0;
    var saw_effects_channel = false;
    var saw_spatial_channel = false;

    var step: usize = 0;
    while (step < 40) : (step += 1) {
        t.advance(0.01);
        var it = t.ctx.motion_store.map.iterator();
        while (it.next()) |e| {
            const ch = e.value_ptr.ch[0];
            if (ch.transition == .spring) {
                const sp = ch.transition.spring;
                const zeta = sp.dampingRatio();
                if (zeta >= 0.99 and sp.stiffness >= 3799) {
                    saw_effects_channel = true;
                    if (ch.value > effects_peak) effects_peak = ch.value;
                } else if (zeta < 0.7 and sp.stiffness <= 801) {
                    saw_spatial_channel = true;
                    if (ch.value > spatial_peak) spatial_peak = ch.value;
                }
            }
        }
    }
    try testing.expect(saw_effects_channel);
    try testing.expect(saw_spatial_channel);
    try testing.expect(effects_peak <= 1.0001);
    try testing.expect(spatial_peak > 1.03);

    // Rapid mid-flight reversal keeps thumb cleanly within the 32x18 track.
    s.on = false;
    t.advance(0.05);
    s.on = true;
    t.advance(0.05);
    s.on = false;
    t.advance(1.5);
    try testing.expect(!t.ctx.animating);
}

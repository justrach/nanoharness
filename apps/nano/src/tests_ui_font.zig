//! Regression and behavioral tests for Nanosans default interface font and
//! Settings › Appearance font family selection.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;
const settings = @import("settings.zig");
const theme = @import("theme.zig");
const view_mod = @import("view.zig");
const settings_view = @import("view_settings.zig");
const lifecycle_mod = @import("window_lifecycle.zig");

const testing = std.testing;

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
        h.t.settle(0.2);
    }

    fn deinit(h: *UiHarness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn scrollToFonts(h: *UiHarness) void {
        // Scroll the main Settings pane down until Interface font and its option chips sit on screen.
        var step: usize = 0;
        while (step < 24) : (step += 1) {
            if (h.t.findText("Interface font")) |r| {
                const sys = fontButton(&h.t.ctx, "System", r.y - 24) catch null;
                if (sys) |s| {
                    if (r.y >= 60 and s.rect.y + s.rect.h <= h.t.size.h) return;
                }
            }
            h.t.scroll(h.t.size.w * 0.65, h.t.size.h * 0.5, -240);
            h.t.settle(0.1);
        }
    }
};

fn fontButton(c: *ui.Context, label: []const u8, min_y: f32) !struct { id: u64, rect: ui.Rect } {
    for (c.a11y_items.items) |item| {
        // One choice of a segmented group (`control_group.pick`).
        if (item.role != .radio_button or !std.mem.eql(u8, item.label, label)) continue;
        const rect = c.rects.get(item.id) orelse continue;
        if (rect.y + rect.h < min_y) continue;
        return .{ .id = item.id, .rect = rect };
    }
    return error.MissingFontButton;
}

test "interface font setting defaults to Nanosans and maps Geist and System keys" {
    try testing.expectEqual(settings.UiFontFamily.nanosans, settings.UiFontFamily.fromKey(null));
    try testing.expectEqual(settings.UiFontFamily.nanosans, settings.UiFontFamily.fromKey(""));
    try testing.expectEqual(settings.UiFontFamily.nanosans, settings.UiFontFamily.fromKey("nanosans"));
    try testing.expectEqual(settings.UiFontFamily.nanosans, settings.UiFontFamily.fromKey("Nanosans"));
    try testing.expectEqual(settings.UiFontFamily.nanosans, settings.UiFontFamily.fromKey("NANOSANS"));
    try testing.expectEqual(settings.UiFontFamily.nanosans, settings.UiFontFamily.fromKey("installed:Fixture UI"));
    try testing.expectEqual(settings.UiFontFamily.nanosans, settings.UiFontFamily.fromKey("unknown-family"));

    try testing.expectEqual(settings.UiFontFamily.geist, settings.UiFontFamily.fromKey("geist"));
    try testing.expectEqual(settings.UiFontFamily.geist, settings.UiFontFamily.fromKey("Geist"));
    try testing.expectEqual(settings.UiFontFamily.system, settings.UiFontFamily.fromKey("system"));
    try testing.expectEqual(settings.UiFontFamily.system, settings.UiFontFamily.fromKey("System"));

    try testing.expectEqualStrings("Nanosans", settings.UiFontFamily.nanosans.label());
    try testing.expectEqualStrings("Nanosans", settings.UiFontFamily.nanosans.family().?);
    try testing.expectEqualStrings("Geist", settings.UiFontFamily.geist.label());
    try testing.expectEqualStrings("Geist", settings.UiFontFamily.geist.family().?);
    try testing.expectEqualStrings("System", settings.UiFontFamily.system.label());
    try testing.expect(settings.UiFontFamily.system.family() == null);

    var s: settings.Store = .{ .gpa = testing.allocator, .io = testing.io };
    defer s.deinit();
    try testing.expectEqual(settings.UiFontFamily.nanosans, s.uiFontFamily());
}

test "interface font theme default uses Nanosans on all platforms" {
    const light = theme.ui(false);
    const dark = theme.ui(true);
    try testing.expectEqualStrings("Nanosans", light.font orelse "");
    try testing.expectEqualStrings("Nanosans", dark.font orelse "");
}

test "font: Nanosans Mono is the default face for code and terminal text" {
    const light = theme.ui(false);
    const dark = theme.ui(true);
    try testing.expectEqualStrings("Nanosans Mono", light.mono_font orelse "");
    try testing.expectEqualStrings("Nanosans Mono", dark.mono_font orelse "");
}

test "font: one role table decides interface, code, numeric and math faces" {
    const interface = theme.face(.interface);
    try testing.expectEqualStrings("Nanosans", interface.family);
    try testing.expect(!interface.mono and !interface.tabular);

    const code = theme.face(.code);
    try testing.expectEqualStrings("Nanosans Mono", code.family);
    try testing.expect(code.mono and !code.tabular);

    // Changing numbers keep the interface face, with tabular figures, never mono.
    const numeric = theme.face(.numeric);
    try testing.expectEqualStrings(interface.family, numeric.family);
    try testing.expect(numeric.tabular and !numeric.mono);

    try testing.expectEqualStrings("STIX Two Math", theme.face(.math).family);

    // The theme reads its two families from the table.
    try testing.expectEqualStrings(interface.family, theme.ui(true).font orelse "");
    try testing.expectEqualStrings(code.family, theme.ui(true).mono_font orelse "");

    // A style set in a role takes the role's switches and keeps the rest.
    const st = theme.roleStyle(.numeric, .{ .size = 11, .mono = true, .weight = .medium });
    try testing.expect(st.tabular and !st.mono);
    try testing.expectEqual(@as(f32, 11), st.size);
    try testing.expectEqual(ui.Weight.medium, st.weight);
    const cst = theme.roleStyle(.code, .{ .size = 12 });
    try testing.expect(cst.mono and !cst.tabular);
}

/// The name table's record `id` (Windows platform, UTF-16BE), ASCII only, in `buf`.
fn nameRecord(ttf: []const u8, id: u16, buf: []u8) ?[]const u8 {
    const be = std.mem.readInt;
    if (ttf.len < 12) return null;
    const tables = be(u16, ttf[4..6], .big);
    for (0..tables) |i| {
        const rec = 12 + i * 16;
        if (rec + 16 > ttf.len) return null;
        if (!std.mem.eql(u8, ttf[rec..][0..4], "name")) continue;
        const tbl = ttf[be(u32, ttf[rec + 8 ..][0..4], .big)..];
        const count = be(u16, tbl[2..4], .big);
        const strings = be(u16, tbl[4..6], .big);
        for (0..count) |j| {
            const r = tbl[6 + j * 12 ..][0..12];
            if (be(u16, r[0..2], .big) != 3 or be(u16, r[6..8], .big) != id) continue;
            const s = tbl[strings + be(u16, r[10..12], .big) ..][0..be(u16, r[8..10], .big)];
            var n: usize = 0;
            while (n * 2 + 1 < s.len and n < buf.len) : (n += 1) buf[n] = s[n * 2 + 1];
            return buf[0..n];
        }
    }
    return null;
}

/// The bundled face whose PostScript name is `ps`.
fn bundled(ps: []const u8) ?[]const u8 {
    for (@import("fonts").all) |f| {
        var buf: [64]u8 = undefined;
        if (std.mem.eql(u8, nameRecord(f, 6, &buf) orelse continue, ps)) return f;
    }
    return null;
}

const styles = [_][]const u8{ "Regular", "Italic", "Medium", "MediumItalic", "SemiBold", "SemiBoldItalic", "Bold", "BoldItalic" };

test "font: bundled Nanosans is 0.0.4, Mono stays 0.0.3 and Geist Mono is gone" {
    for ([_][]const u8{ "Nanosans", "NanosansMono" }) |fam| for (styles) |s| {
        var ps: [64]u8 = undefined;
        const name = try std.fmt.bufPrint(&ps, "{s}-{s}", .{ fam, s });
        const f = bundled(name) orelse {
            std.debug.print("not bundled: {s}\n", .{name});
            return error.MissingFace;
        };
        var buf: [64]u8 = undefined;
        const version = if (std.mem.eql(u8, fam, "Nanosans")) "Version 0.0.4" else "Version 0.0.3";
        try testing.expectEqualStrings(version, nameRecord(f, 5, &buf) orelse "");
    };
    // Nothing selects Geist Mono any more; Geist stays for the interface choice.
    for (@import("fonts").all) |f| {
        var buf: [64]u8 = undefined;
        try testing.expect(!std.mem.startsWith(u8, nameRecord(f, 6, &buf) orelse "", "GeistMono"));
    }
    try testing.expect(bundled("Geist-Regular") != null);
}

test "font: Nanosans Mono resolves every weight and italic, 0.6 em to a character" {
    theme.registerFonts();
    const Blank = struct {
        fn view(_: *@This(), _: *ui.Context) void {}
    };
    var b: Blank = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&b, Blank.view), .{ .width = 320, .height = 120, .theme = theme.ui(false) });
    defer t.deinit();
    const th = theme.ui(false);
    t.text.setFamilies(th.font, th.mono_font);
    for ([_]ui.Weight{ .regular, .medium, .semibold, .bold }) |w| for ([_]bool{ false, true }) |it| {
        var buf: [64]u8 = undefined;
        try testing.expectEqualStrings("Nanosans Mono", t.text.familyName(.{ .size = 12, .mono = true, .weight = w, .italic = it }, &buf));
    };
    // Terminal and tool output, diffs and code line up in columns: every
    // character is 0.6 em, so 80 columns at 12 px are 576 px whatever they hold.
    const st: ui.TextStyle = .{ .size = 12, .mono = true };
    const row = "il|1 MW@_il|1 MW@_il|1 MW@_il|1 MW@_il|1 MW@_il|1 MW@_il|1 MW@_il|1 MW@_iiiiiiii";
    try testing.expectEqual(@as(usize, 80), row.len);
    try testing.expectApproxEqAbs(@as(f32, 576), t.text.width(row, st), 0.5);
    try testing.expectApproxEqAbs(t.text.width("iiiiiiiiii", st), t.text.width("MMMMMMMMMM", st), 0.01);
}

test "font: interface numbers that change use Nanosans tabular figures" {
    theme.registerFonts();
    const Blank = struct {
        fn view(_: *@This(), _: *ui.Context) void {}
    };
    var b: Blank = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&b, Blank.view), .{ .width = 320, .height = 120, .theme = theme.ui(false) });
    defer t.deinit();
    const th = theme.ui(false);
    t.text.setFamilies(th.font, th.mono_font);
    // Proportional by default: a 1 is narrower than a 0.
    const prop: ui.TextStyle = .{ .size = 13 };
    try testing.expect(t.text.width("1111", prop) + 1 < t.text.width("0000", prop));
    // `tnum` applied: every digit as wide, in Nanosans (not a mono face).
    const tab: ui.TextStyle = .{ .size = 13, .tabular = true };
    try testing.expectApproxEqAbs(t.text.width("1111", tab), t.text.width("0000", tab), 0.01);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("Nanosans", t.text.familyName(tab, &buf));
}

test "interface font registers and resolves all Nanosans and Geist weights" {
    theme.registerFonts();
    try testing.expectEqual(@as(usize, 24), @import("fonts").all.len);

    const Blank = struct {
        fn view(_: *@This(), _: *ui.Context) void {}
    };
    var b: Blank = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&b, Blank.view), .{ .width = 320, .height = 120, .theme = theme.ui(false) });
    defer t.deinit();

    const weights = [_]ui.Weight{ .regular, .medium, .semibold, .bold };
    const italics = [_]bool{ false, true };
    for ([_][]const u8{ "Nanosans", "Geist" }) |fam| {
        t.text.setFamilies(fam, theme.ui(false).mono_font);
        for (weights) |w| {
            for (italics) |it| {
                var buf: [64]u8 = undefined;
                const got = t.text.familyName(.{ .size = 16, .weight = w, .italic = it }, &buf);
                try testing.expectEqualStrings(fam, got);
            }
        }
    }
}

test "interface font picker renders accessible Nanosans, Geist, and System choices" {
    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();
    h.scrollToFonts();

    const header = h.t.findText("Interface font") orelse return error.MissingInterfaceFontHeading;
    try testing.expect(h.t.hasText("Menus, sidebars, and conversation text."));
    try testing.expect(h.t.hasText("Interface scale"));
    try testing.expect(h.t.hasText("100%"));
    try testing.expect(h.t.hasText("Message preview · 15 px"));
    try testing.expect(h.t.hasText("Code and terminal use Nanosans Mono."));
    try testing.expect(!h.t.containsText("can't be changed"));

    const nano = try fontButton(&h.t.ctx, "Nanosans", header.y - 24);
    const geist = try fontButton(&h.t.ctx, "Geist", header.y - 24);
    const sys = try fontButton(&h.t.ctx, "System", header.y - 24);
    try testing.expect(nano.rect.h >= 32);
    try testing.expect(geist.rect.h >= 32);
    try testing.expect(sys.rect.h >= 32);
    try testing.expect(nano.rect.x + nano.rect.w <= geist.rect.x);
    try testing.expect(geist.rect.x + geist.rect.w <= sys.rect.x);
}

test "interface font switches live without cache thrashing across frames" {
    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();
    h.scrollToFonts();

    const header = h.t.findText("Interface font") orelse return error.MissingInterfaceFontHeading;
    try testing.expectEqualStrings("Nanosans", h.t.ctx.theme.font orelse "");
    try testing.expectEqualStrings("Nanosans", h.t.text.family orelse "");

    const geist_btn = try fontButton(&h.t.ctx, "Geist", header.y - 24);
    h.t.click(geist_btn.rect.x + geist_btn.rect.w / 2, geist_btn.rect.y + geist_btn.rect.h / 2);
    h.t.settle(0.2);
    try testing.expectEqual(settings.UiFontFamily.geist, h.a.settings.uiFontFamily());
    try testing.expectEqualStrings("Geist", h.t.ctx.theme.font orelse "");
    try testing.expectEqualStrings("Geist", h.t.text.family orelse "");

    const drops_geist = h.t.text.cache_drops;
    for (0..5) |_| h.t.frame();
    try testing.expectEqualStrings("Geist", h.t.ctx.theme.font orelse "");
    try testing.expectEqualStrings("Geist", h.t.text.family orelse "");
    try testing.expectEqual(drops_geist, h.t.text.cache_drops);

    const sys_btn = try fontButton(&h.t.ctx, "System", header.y - 24);
    h.t.click(sys_btn.rect.x + sys_btn.rect.w / 2, sys_btn.rect.y + sys_btn.rect.h / 2);
    h.t.settle(0.2);
    try testing.expectEqual(settings.UiFontFamily.system, h.a.settings.uiFontFamily());
    try testing.expect(h.t.ctx.theme.font == null);
    try testing.expect(h.t.text.family == null);

    const drops_system = h.t.text.cache_drops;
    for (0..5) |_| h.t.frame();
    try testing.expect(h.t.ctx.theme.font == null);
    try testing.expect(h.t.text.family == null);
    try testing.expectEqual(drops_system, h.t.text.cache_drops);

    const nano_btn = try fontButton(&h.t.ctx, "Nanosans", header.y - 24);
    h.t.click(nano_btn.rect.x + nano_btn.rect.w / 2, nano_btn.rect.y + nano_btn.rect.h / 2);
    h.t.settle(0.2);
    try testing.expectEqual(settings.UiFontFamily.nanosans, h.a.settings.uiFontFamily());
    try testing.expectEqualStrings("Nanosans", h.t.ctx.theme.font orelse "");
    try testing.expectEqualStrings("Nanosans", h.t.text.family orelse "");
}

test "interface font persists across settings reload and initial window options" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const rel = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/ui-settings.json", .{tmp.sub_path});
    defer testing.allocator.free(rel);

    var s: settings.Store = .{ .gpa = testing.allocator, .io = testing.io, .path = rel };
    defer {
        s.path = null;
        s.deinit();
    }

    for ([_]settings.UiFontFamily{ .geist, .system, .nanosans }) |choice| {
        s.setUiFontFamily(choice);
        var reloaded: settings.Store = .{ .gpa = testing.allocator, .io = testing.io, .path = rel };
        defer {
            reloaded.path = null;
            reloaded.deinit();
        }
        reloaded.load();
        try testing.expectEqual(choice, reloaded.uiFontFamily());
    }

    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    var lc: lifecycle_mod.Lifecycle = .{ .state = &a };

    a.settings.setUiFontFamily(.geist);
    try testing.expectEqualStrings("Geist", lc.windowOptions().theme.?.font orelse "");

    a.settings.setUiFontFamily(.system);
    try testing.expect(lc.windowOptions().theme.?.font == null);

    a.settings.setUiFontFamily(.nanosans);
    try testing.expectEqualStrings("Nanosans", lc.windowOptions().theme.?.font orelse "");
}

test "interface font chips activate with keyboard Enter and Space" {
    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();
    h.scrollToFonts();

    const header = h.t.findText("Interface font") orelse return error.MissingInterfaceFontHeading;
    const geist_btn = try fontButton(&h.t.ctx, "Geist", header.y - 24);
    h.t.ctx.focus = geist_btn.id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.settle(0.2);
    try testing.expectEqual(settings.UiFontFamily.geist, h.a.settings.uiFontFamily());

    const nano_btn = try fontButton(&h.t.ctx, "Nanosans", header.y - 24);
    h.t.ctx.focus = nano_btn.id;
    h.t.ctx.keyboard_modality = true;
    _ = h.t.shortcut(.{ .key = ' ' });
    h.t.settle(0.2);
    try testing.expectEqual(settings.UiFontFamily.nanosans, h.a.settings.uiFontFamily());
}

test "interface font handles whitespace, oversized, CJK, and RTL keys safely" {
    try testing.expectEqual(settings.UiFontFamily.geist, settings.UiFontFamily.fromKey(" geist "));
    try testing.expectEqual(settings.UiFontFamily.system, settings.UiFontFamily.fromKey("\tSystem\n"));
    try testing.expectEqual(settings.UiFontFamily.nanosans, settings.UiFontFamily.fromKey("   "));
    var big: [10240]u8 = undefined;
    @memset(&big, 'x');
    try testing.expectEqual(settings.UiFontFamily.nanosans, settings.UiFontFamily.fromKey(&big));
    try testing.expectEqual(settings.UiFontFamily.nanosans, settings.UiFontFamily.fromKey("日本語"));
    try testing.expectEqual(settings.UiFontFamily.nanosans, settings.UiFontFamily.fromKey("العربية"));

    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();

    h.a.settings.apply("{\"uiFontFamily\":\"日本語\"}");
    h.a.settings.apply("{\"uiFontFamily\":\"العربية\"}");
    h.t.settle(0.2);
    h.scrollToFonts();

    try testing.expectEqual(settings.UiFontFamily.nanosans, h.a.settings.uiFontFamily());
    try testing.expect(!h.t.containsText("日本語"));
    try testing.expect(!h.t.containsText("العربية"));
    try testing.expect(h.t.hasText("Interface font"));
}

test "interface font ignores repeated clicks on already selected chip" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const rel = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/ui-settings.json", .{tmp.sub_path});
    defer testing.allocator.free(rel);

    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();
    h.a.settings.path = rel;
    defer h.a.settings.path = null;

    h.scrollToFonts();
    const header = h.t.findText("Interface font") orelse return error.MissingInterfaceFontHeading;
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, rel, .{}));

    const drops_before = h.t.text.cache_drops;
    const nano_btn = try fontButton(&h.t.ctx, "Nanosans", header.y - 24);
    h.t.click(nano_btn.rect.x + nano_btn.rect.w / 2, nano_btn.rect.y + nano_btn.rect.h / 2);
    h.t.settle(0.2);
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, rel, .{}));
    try testing.expectEqual(drops_before, h.t.text.cache_drops);

    const geist_btn = try fontButton(&h.t.ctx, "Geist", header.y - 24);
    h.t.click(geist_btn.rect.x + geist_btn.rect.w / 2, geist_btn.rect.y + geist_btn.rect.h / 2);
    h.t.settle(0.2);
    try testing.expectEqual(settings.UiFontFamily.geist, h.a.settings.uiFontFamily());
    try std.Io.Dir.cwd().access(testing.io, rel, .{});

    try tmp.dir.deleteFile(testing.io, "ui-settings.json");
    const geist_again = try fontButton(&h.t.ctx, "Geist", header.y - 24);
    h.t.click(geist_again.rect.x + geist_again.rect.w / 2, geist_again.rect.y + geist_again.rect.h / 2);
    h.t.settle(0.2);
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, rel, .{}));
}

fn assertFontRowBounds(c: *ui.Context, max_w: f32, max_h: f32) !void {
    const header = c.rects;
    _ = header;
    var heading_y: ?f32 = null;
    for (c.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "Interface font")) {
            heading_y = n.rect.y;
            break;
        },
        else => {},
    };
    const hy = heading_y orelse return error.MissingInterfaceFontHeading;
    const nano = try fontButton(c, "Nanosans", hy - 24);
    const geist = try fontButton(c, "Geist", hy - 24);
    const sys = try fontButton(c, "System", hy - 24);

    try testing.expect(nano.rect.h >= 32);
    try testing.expect(geist.rect.h >= 32);
    try testing.expect(sys.rect.h >= 32);
    try testing.expect(nano.rect.x >= 0);
    try testing.expect(nano.rect.x + nano.rect.w <= geist.rect.x);
    try testing.expect(geist.rect.x + geist.rect.w <= sys.rect.x);
    try testing.expect(sys.rect.x + sys.rect.w <= max_w);
    try testing.expect(sys.rect.y + sys.rect.h <= max_h);
}

test "interface font controls fit without overlap in narrow and fullscreen windows" {
    var h: UiHarness = undefined;
    try h.init(760, 480, false);
    defer h.deinit();
    h.scrollToFonts();
    try assertFontRowBounds(&h.t.ctx, 760, 480);

    var h2: UiHarness = undefined;
    try h2.init(1200, 780, false);
    defer h2.deinit();
    _ = h2.t.shortcut(.{ .key = 'f', .cmd = true, .ctrl = true });
    h2.t.settle(0.2);
    h2.scrollToFonts();
    try assertFontRowBounds(&h2.t.ctx, 1200, 780);
}

test "interface font choice stays active after closing settings and switching views" {
    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();
    h.scrollToFonts();

    const header = h.t.findText("Interface font") orelse return error.MissingInterfaceFontHeading;
    const geist_btn = try fontButton(&h.t.ctx, "Geist", header.y - 24);
    h.t.click(geist_btn.rect.x + geist_btn.rect.w / 2, geist_btn.rect.y + geist_btn.rect.h / 2);
    h.t.settle(0.2);
    try testing.expectEqual(settings.UiFontFamily.geist, h.a.settings.uiFontFamily());

    settings_view.close(&h.a);
    h.t.settle(0.2);
    try testing.expect(h.t.findText("Interface font") == null);
    try testing.expectEqualStrings("Geist", h.t.ctx.theme.font orelse "");
    try testing.expectEqualStrings("Geist", h.t.text.family orelse "");

    settings_view.open(&h.a);
    h.a.settings.setSection(.account);
    h.t.settle(0.2);
    try testing.expectEqualStrings("Geist", h.t.ctx.theme.font orelse "");
    try testing.expectEqualStrings("Geist", h.t.text.family orelse "");

    h.a.settings.setSection(.appearance);
    h.t.settle(0.2);
    try testing.expectEqual(settings.UiFontFamily.geist, h.a.settings.uiFontFamily());
    try testing.expectEqualStrings("Geist", h.t.ctx.theme.font orelse "");
    try testing.expectEqualStrings("Geist", h.t.text.family orelse "");
}

test "interface font setFontFamilies updates TextSystem synchronously in same frame" {
    var h: UiHarness = undefined;
    try h.init(1200, 780, false);
    defer h.deinit();

    h.t.ctx.setFontFamilies("Geist", "Geist Mono");
    try testing.expectEqualStrings("Geist", h.t.text.family orelse "");
    try testing.expectEqualStrings("Geist Mono", h.t.text.mono_family orelse "");
    try testing.expectEqualStrings("Geist", h.t.ctx.theme.font orelse "");
    try testing.expect(!h.t.ctx.retain.scroll_scene_ok);

    h.t.frame();
    h.t.ctx.setFontFamilies(null, "Geist Mono");
    try testing.expect(h.t.text.family == null);
    try testing.expect(h.t.ctx.theme.font == null);
    try testing.expect(!h.t.ctx.retain.scroll_scene_ok);
}

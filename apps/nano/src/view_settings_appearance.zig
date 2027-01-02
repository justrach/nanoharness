//! Settings › Appearance, as the GPUI app's (settings/appearance.rs): System,
//! Light or Dark from previews; the themes, the accent and the theme
//! library; frosted glass; compact mode;
//! motion; and first, the type: the interface font, text size and the
//! conversation's width. What it sets is the GPUI
//! app's own `ui-settings.json`; the appearance, accent and width apply here
//! too.
const std = @import("std");
const nanoui = @import("nanoui");
const haptic = @import("haptic_drags.zig");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const themes = @import("themes.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const groups = @import("control_group.zig");
const import_view = @import("view_settings_theme_import.zig");
const App = @import("app.zig").App;
const Color = ui.Color;

pub const Mode = enum { system, light, dark };

pub fn mode(a: *const App) Mode {
    return std.meta.stringToEnum(Mode, a.settings.text("appearance") orelse "system") orelse .system;
}

/// The accent presets in the picker's order, dark and light
/// (`AccentPreset`, theme/src/lib.rs).
pub const Preset = struct { name: []const u8, label: []const u8, dark: u24, light: u24 };
pub const presets = [_]Preset{
    .{ .name = "harness", .label = "CodeGraff", .dark = 0x8b7cf6, .light = 0x5b43e8 },
    .{ .name = "orange", .label = "Orange", .dark = 0xfb923c, .light = 0xc2410c },
    .{ .name = "amber", .label = "Amber", .dark = 0xfbbf24, .light = 0xa16207 },
    .{ .name = "green", .label = "Green", .dark = 0x4ade80, .light = 0x15803d },
    .{ .name = "cyan", .label = "Cyan", .dark = 0x22d3ee, .light = 0x0e7490 },
    .{ .name = "blue", .label = "Blue", .dark = 0x60a5fa, .light = 0x2563eb },
    .{ .name = "pink", .label = "Pink", .dark = 0xf472b6, .light = 0xbe185d },
};

pub fn presetNamed(name: []const u8) ?Preset {
    for (presets) |p| if (std.mem.eql(u8, p.name, name)) return p;
    return null;
}

/// The page's colours with the chosen accent in place of the theme's.
pub fn withAccent(k: theme.Colors, a: *const App) theme.Colors {
    const p = presetNamed(a.settings.accent() orelse return k) orelse return k;
    var out = k;
    out.accent = Color.hex(if (k.dark) p.dark else p.light);
    out.accent_strong = out.accent;
    out.on_accent = out.onAccent();
    out.accent_wash = out.accent.alpha(if (k.dark) 0.22 else 0.12);
    out.chip = out.accent;
    out.chip_wash = if (k.dark) themes.over(k.raised, out.accent.alpha(themes.chip_tint_alpha)) else out.accent_wash;
    out.selection = out.accent.alpha(0.28);
    out.selected = out.selection;
    out.caret = out.accent;
    return out;
}

/// Keep long replies easy to follow without overriding a saved width.
pub const default_transcript_width: f32 = 656;
const transcript_width_step: f32 = 16;

/// The conversation's column, 560 to 1200 by 16 (`transcriptWidth`).
pub fn transcriptWidth(a: *const App) f32 {
    const w = a.settings.number("transcriptWidth") orelse default_transcript_width;
    return normalizeWidth(@floatCast(w));
}

pub fn normalizeWidth(w: f32) f32 {
    const clamped = std.math.clamp(w, 560, 1200);
    return 560 + @round((clamped - 560) / transcript_width_step) * transcript_width_step;
}

const phi: f32 = 1.618;

pub fn page(c: *ui.Context, a: *App, k: theme.Colors) void {
    set.header(c, k, "Appearance", null);
    set.subtitle(c, k, "Choose how CodeGraff looks. These settings stay on this device.", true);
    caption(c, k, "Typography");
    typographyCard(c, a, k);
    caption(c, k, "Appearance");
    options(c, a, k);
    caption(c, k, "Theme");
    themeCard(c, a, k);
    caption(c, k, "Custom themes & animated backdrops");
    customThemeCard(c, a, k);
    caption(c, k, "Window and background");
    windowCard(c, a, k);
    caption(c, k, "Workspace mode");
    workspaceModeCard(c, a, k);
    caption(c, k, "Conversation");
    {
        const cd = card(c, k);
        defer cd.end();
        {
            ui.key(c, "settings-appearance-compact-mode");
            const r = set.row(c, k, true, false);
            defer r.end();
            set.tile(c, k, .@"eye-closed");
            words(c, k, "Compact mode", "Fold a turn's thinking, tool calls, and narration into one collapsed row, so only the reply shows.", 32);
            if (switch_(c, k, a.settings.get(.transcript_compact_mode), 0)) a.settings.toggle(.transcript_compact_mode);
        }
        {
            ui.key(c, "settings-appearance-before-after");
            const r = set.row(c, k, false, false).control();
            defer r.end();
            _ = kit.focusRing(c, r, k.accent, 2);
            set.tile(c, k, .@"file-image");
            words(c, k, "Design before & after", "Show interactive before and after visual comparisons inline in chat when an agent changes UI or styling.", 32);
            const switched = switch_(c, k, a.settings.get(.design_before_after_enabled), 0);
            if (switched or r.clicked()) {
                a.settings.toggle(.design_before_after_enabled);
                a.redraw();
            }
        }
    }
    caption(c, k, "Motion");
    motionCard(c, a, k);
    import_view.warning(c, a, k);
}

fn customThemeCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const cd = card(c, k);
    defer cd.end();
    {
        const r = set.row(c, k, true, false);
        defer r.end();
        set.tile(c, k, .@"magic-stick-3");
        // The studio is right below; no second copy of it in a dialog.
        words(c, k, "Backdrop studio", "Synthesize a custom palette + animated canvas from a prompt, or pick from 20 curated scenes.", 0);
    }
    ui.div(c).wFull().h(1).bg(k.border.alpha(0.55)).end();
    {
        const body = ui.div(c).column().wFull().px(18).pt(14).pb(16);
        defer body.end();
        @import("view_custom_theme_studio.zig").studioBody(c, a, k, @max(220, set.inner_w - 38), false);
    }
}

fn workspaceModeCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const motion = @import("motion_rules.zig");
    const ui_mode = a.settings.uiMode();
    const dev = ui_mode == .developer;
    const profile = a.settings.hierarchyProfile();
    const base_profile = motion.HierarchyProfile.ofMode(ui_mode);
    const customized = !std.meta.eql(profile, base_profile);

    const cd = card(c, k);
    defer cd.end();
    {
        // A card row like every other: its words get their width up front.
        // A `grow().w(0)` column was measured at zero width, a character a
        // line, and kept that height, so the row stood ~1,000 points tall.
        ui.key(c, "settings-mode-preset");
        const desc = if (customized)
            c.print("Customized {s} layout · individual parts overridden", .{ui_mode.label()})
        else switch (ui_mode) {
            .zen => "Zen mode · calm single flat session list without hierarchy clutter",
            .developer => "Developer mode · full workspaces tree, project groups, git footer & rail",
            .design => "Design mode · Web preview and a flat session list",
        };
        const shortcuts = @import("shortcuts.zig");
        var shortcut_buf: [64]u8 = undefined;
        const chord = c.print("{s}", .{shortcuts.chordBadge(&shortcut_buf, shortcuts.cycle_ui_mode)});
        const opts = [_]groups.Option{
            .{ .label = "Zen", .icon = .@"magic-stick-3" },
            .{ .label = "Developer", .icon = .terminal },
            .{ .label = "Design", .icon = .@"palette-search" },
        };
        const trailing = (if (customized) compactActionWidth(c, "Reset") + 8 else 0) + kbdHintWidth(c, chord) + 8 + groups.width(c, &opts);
        const r = choiceRow(c, k, true, if (dev) .terminal else .@"magic-stick-3", "Mode preset", desc, trailing);
        defer r.end();
        const right = rowEnd(c, r).gap(8);
        defer right.end();
        if (customized) {
            if (compactAction(c, k, "Reset", true)) {
                a.settings.applyUiMode(ui_mode);
                a.redraw();
            }
        }
        kit.kbdHint(c, k, chord);
        const modes = [_]motion.UiMode{ .zen, .developer, .design };
        const current: usize = switch (ui_mode) {
            .zen => 0,
            .developer => 1,
            .design => 2,
        };
        if (groups.pickFit(c, k, "Workspace mode", &opts, current, true, .radio_button, .settings, availableWidth())) |i| {
            a.applyUiMode(modes[i]);
        }
    }

    const items = [_]struct { part: motion.MovingPart, icon: icons.Name, title: []const u8, desc: []const u8 }{
        .{ .part = .open_workspaces_tree, .icon = .@"split-columns", .title = "Open workspaces", .desc = "Show open tabs and split panes above chat history. Developer mode hides tabs already visible in the title bar by default." },
        .{ .part = .git_checkout_chrome, .icon = .@"git-branch", .title = "Git & branch controls", .desc = "Show local/worktree checkout pickers, branch selectors, and pull request footer chips." },
        .{ .part = .prompt_rail, .icon = .list, .title = "Prompt rail", .desc = "Show the right-margin jump rail for navigating long conversations by prompt." },
        .{ .part = .action_toolbar, .icon = .@"action-play", .title = "Actions toolbar", .desc = "Show project build, test, and run buttons in the session header." },
        .{ .part = .grouped_sections, .icon = .@"folder-with-files", .title = "Grouped sidebar sections", .desc = "Group sessions under workspace folders instead of a single flat Zen list." },
        .{ .part = .row_tech_badges, .icon = .@"file-code", .title = "Row branch & agent badges", .desc = "Show git branch names and agent badges inside sidebar session rows." },
        .{ .part = .multi_axis_filters, .icon = .tuning, .title = "Project & activity filters", .desc = "Show workspace, status, and sort filter menus above the session list." },
    };
    for (items) |it| {
        ui.key(c, @tagName(it.part));
        const r = set.row(c, k, true, false);
        defer r.end();
        set.tile(c, k, it.icon);
        words(c, k, it.title, it.desc, 32);
        if (switch_(c, k, profile.partEnabled(it.part), 0)) a.settings.toggleMovingPart(it.part);
    }
}

fn words(c: *ui.Context, k: theme.Colors, title: []const u8, meta: []const u8, trailing: f32) void {
    set.words(c, k, title, meta, trailing);
}

/// A row's trailing control, pinned to the row's end: it takes the room the
/// words leave, so the control ends on the card's content edge however the
/// words' width was worked out (a spacer would add a gap of its own).
fn rowEnd(c: *ui.Context, row: ui.Div) ui.Div {
    const end = ui.div(c).row().justifyEnd().itemsCenter();
    return if (c.node(row.index).style.direction == .column) end.wFull().wrapRows(8) else end.grow();
}

/// Leave the card border, row padding and fullscreen window gutters free.
fn availableWidth() f32 {
    return @max(0, set.inner_w - 2 - 2 * 20 - 2 * 6);
}

/// If the tile, gaps and control leave less than a readable line for the
/// caption, give the control its own line inside the same padded row.
fn choiceRow(c: *ui.Context, k: theme.Colors, first: bool, icon: icons.Name, title: []const u8, meta: []const u8, trailing: f32) ui.Div {
    const row = set.row(c, k, first, false);
    const stacked = availableWidth() < 36 + 2 * 14 + 136 + trailing;
    if (stacked) {
        _ = row.column().itemsEnd().gap(10);
        _ = ui.div(c).row().wFull().gap(14).itemsCenter();
    }
    set.tile(c, k, icon);
    words(c, k, title, meta, if (stacked) 0 else trailing);
    if (stacked) ui.end(c);
    return row;
}

/// A group's caption, 32 below what's above, 12 above its content.
/// This page's switches: the bare 32 by 18 switch, `ml` points after the
/// words, pinned to the row's end.
fn switch_(c: *ui.Context, k: theme.Colors, on: bool, ml: f32) bool {
    const box = ui.div(c).row().pl(ml);
    defer box.end();
    return kit.toggleSwitch(c, k, on);
}

fn caption(c: *ui.Context, k: theme.Colors, label: []const u8) void {
    set.space(c, 32);
    set.fieldLabel(c, k, label);
    set.space(c, 12);
}

/// `section_card` with its top margin taken off.
fn card(c: *ui.Context, k: theme.Colors) ui.Div {
    return ui.div(c).column().wFull().p(1).rounded(12).border(k.border).borderW(1).bg(if (k.frosted) k.card else k.shell);
}

// System, Light, Dark.

fn options(c: *ui.Context, a: *App, k: theme.Colors) void {
    const r = ui.div(c).row().wFull().gap(16);
    defer r.end();
    const current = mode(a);
    const w = (set.inner_w - 32) / 3;
    inline for (.{ .{ Mode.system, "System" }, .{ Mode.light, "Light" }, .{ Mode.dark, "Dark" } }) |o| {
        const selected = current == o[0];
        const col = ui.div(c).column().w(w).gap(8).itemsCenter();
        defer col.end();
        {
            const frame = ui.div(c).row().wFull().h(148).p(1).rounded(6).border(if (selected) k.accent else k.border).borderW(1).clip();
            defer frame.end();
            const inner_w = w - 2;
            switch (o[0]) {
                .light => miniature(c, theme.colors(false), inner_w, .all),
                .dark => miniature(c, theme.colors(true), inner_w, .all),
                .system => {
                    miniature(c, theme.colors(false), inner_w / 2, .left);
                    miniature(c, theme.colors(true), inner_w / 2, .right);
                },
            }
            if (frame.clicked()) setMode(a, o[0]);
        }
        const cap = ui.div(c).row().gap(6).itemsCenter();
        defer cap.end();
        // GPUI's caption icon is given no colour and draws nothing; its
        // room stays.
        _ = c.leaf(.{ .width = .{ .px = 16 }, .height = .{ .px = 16 } }, .none, null);
        ui.text(c, o[1], .{ .size = 13, .line_height = 13 * phi, .weight = if (selected) .medium else .regular, .color = if (selected) k.accent else k.muted });
        if (cap.clicked()) setMode(a, o[0]);
    }
}

pub const default_light_id = "codegraff-light";
pub const default_dark_id = "codegraff-dark";

pub fn isSystemDefault(a: *const App) bool {
    const scene = a.settings.backdropScene();
    const clean_scene = scene.len == 0 or std.mem.eql(u8, scene, "auto") or std.mem.eql(u8, scene, "off") or std.mem.eql(u8, scene, "none");
    return mode(a) == .system and
        std.mem.eql(u8, a.settings.themeId(false), default_light_id) and
        std.mem.eql(u8, a.settings.themeId(true), default_dark_id) and
        clean_scene;
}

pub fn applySystemDefault(a: *App) void {
    setMode(a, .system);
    a.settings.setTheme(false, default_light_id);
    a.settings.setTheme(true, default_dark_id);
    a.settings.setBackdropScene("auto");
    a.redraw();
}

pub fn toggleLightDark(a: *App) void {
    const currently_dark = a.dark orelse nanoui.isDark();
    setMode(a, if (currently_dark) .light else .dark);
    a.redraw();
}

pub fn setMode(a: *App, m: Mode) void {
    a.settings.setText("appearance", @tagName(m));
    a.dark = switch (m) {
        .system => null,
        .light => false,
        .dark => true,
    };
}

pub const Corners = enum { all, left, right };

/// A window in little: a sidebar of four bars and a pane of four lines.
pub fn miniature(c: *ui.Context, t: theme.Colors, w: f32, corners: Corners) void {
    _ = corners;
    const line = t.text.alpha(0.22);
    const strong = t.text.alpha(0.34);
    const root = ui.div(c).row().w(w).hFull().bg(t.shell);
    defer root.end();
    {
        const side = ui.div(c).column().w(44).hFull().gap(7).px(8).pt(14);
        defer side.end();
        for ([_]f32{ 0.7, 1, 0.85, 1 }, 0..) |f, i| bar(c, 28 * f, if (i == 0) strong else line);
    }
    const pane = ui.div(c).column().grow().w(0).hFull().py(8).pr(8);
    defer pane.end();
    const box = ui.div(c).column().wFull().grow().h(0).rounded(6).border(t.border).borderW(1).bg(t.background).p(11).gap(7);
    defer box.end();
    const inner = w - 44 - 8 - 22 - 2;
    for ([_]f32{ 0.62, 0.88, 0.76, 0.52 }, 0..) |f, i| bar(c, inner * f, if (i == 0) strong else line);
}

fn bar(c: *ui.Context, w: f32, color: Color) void {
    _ = c.leaf(.{ .width = .{ .px = w }, .height = .{ .px = 5 }, .radius = 3, .background = color }, .none, null);
}

// The theme card.

fn themeCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const cd = card(c, k);
    defer cd.end();
    {
        const r = set.row(c, k, true, false);
        defer r.end();
        set.tile(c, k, .monitor);
        words(c, k, "Default system theme", "Follow your system’s light or dark appearance with CodeGraff’s built-in colors.", 124);
        ui.spacer(c);
        ui.key(c, "settings-default-system-theme");
        if (isSystemDefault(a)) {
            const pill = ui.div(c).row().h(28).px(10).gap(5).itemsCenter().rounded(7).border(k.accent.alpha(0.45)).borderW(1).bg(k.accent_wash);
            defer pill.end();
            icons.icon(c, .check, 12, k.accent, 0);
            ui.text(c, "Active", .{ .size = 11.5, .line_height = 11.5 * phi, .weight = .medium, .color = k.accent });
        } else {
            if (compactAction(c, k, "Use default", true)) applySystemDefault(a);
        }
    }
    inline for (.{ .{ .sun, "Light theme", false }, .{ .moon, "Dark theme", true } }) |t| {
        const r = choiceRow(c, k, false, t[0], t[1], "Used whenever this appearance is active.", 218);
        defer r.end();
        const id = a.settings.themeId(t[2]);
        const v = themes.find(id);
        const open = a.view.theme_menu != null and a.view.theme_menu.? == t[2];
        const rect = picker(c, k, if (v) |x| x.colors else theme.builtin(t[2]), if (v) |x| x.name else id, open);
        if (rect.clicked) {
            a.view.theme_menu = if (open) null else t[2];
            // A theme the GPUI app added since shows in the menu.
            if (!open) a.view.theme_reload = true;
            a.view.theme_anchor = rect.at;
            c.changed = true;
        }
        if (open) a.view.theme_anchor = rect.at;
    }
    {
        const chosen = if (a.settings.accent()) |n| presetNamed(n) else null;
        const meta = if (chosen) |p| c.print("{s} · Controls, glyphs, selections, code, and activity.", .{p.label}) else "Theme default · Uses the palette's intended color.";
        const r = choiceRow(c, k, false, .tuning, "Accent color", meta, 10 + 8 * 30 + 7 * 6);
        defer r.end();
        const sw = rowEnd(c, r).gap(6);
        defer sw.end();
        if (swatch(c, k, null, chosen == null)) a.settings.setAccent(null);
        for (presets) |p| if (swatch(c, k, p, chosen != null and std.mem.eql(u8, chosen.?.name, p.name))) a.settings.setAccent(p.name);
    }
    {
        const r = set.row(c, k, false, false);
        defer r.end();
        set.tile(c, k, .@"folder-with-files");
        words(c, k, "Theme library", "Import or link custom themes.", 92);
        const b = ui.div(c).row().px(12).py(6).rounded(8).bg(k.solid);
        defer b.end();
        ui.text(c, "Add theme", .{ .size = 13, .line_height = 13 * phi, .weight = .medium, .color = k.on_solid });
        if (b.clicked()) import_view.open(a);
    }
    import_view.libraryRows(c, a, k);
}

/// The theme picker's trigger: the variant's swatch, its name, and the
/// up-down arrow (`render_theme_selector`).
fn picker(c: *ui.Context, k: theme.Colors, t: theme.Colors, name: []const u8, open: bool) struct { clicked: bool, at: ?ui.Rect } {
    var p = ui.div(c).row().w(218).h(34).px(11).gap(8).itemsCenter().rounded(8).border(if (open) k.border_strong else k.border).borderW(1).bg(if (open and k.is_harp) k.active else k.raised.alpha(if (open) 0.75 else 0.42));
    if (!open) p = p.hover(k.raised);
    defer p.end();
    preview(c, k, t);
    const n = ui.div(c).row().grow().w(0).clip();
    {
        defer n.end();
        ui.text(c, name, .{ .size = 12.5, .line_height = 12.5 * phi, .weight = .medium, .color = k.text });
    }
    icons.icon(c, .@"sort-vertical", 14, k.muted.alpha(if (open) 0.9 else 0.45), 0);
    return .{ .clicked = p.clicked(), .at = c.rects.get(c.node(p.index).id) };
}

/// `palette_preview`: the variant's shell, background and accent in a
/// bordered 30 by 18 chip.
pub fn preview(c: *ui.Context, k: theme.Colors, t: theme.Colors) void {
    _ = k;
    const sw = ui.div(c).row().size(30, 18).p(1).rounded(5).border(t.border).borderW(1).clip();
    defer sw.end();
    for ([_]Color{ t.shell, t.background, t.accent }) |col| _ = c.leaf(.{ .width = .{ .px = 28.0 / 3.0 }, .height = .fill, .background = col }, .none, null);
}

/// The open theme menu under its trigger: "Light themes" or "Dark themes",
/// then every variant of that appearance; picking one applies it.
pub fn themeMenu(c: *ui.Context, a: *App, k: theme.Colors) void {
    const dark = a.view.theme_menu orelse return;
    const at = a.view.theme_anchor orelse return;
    if (kit.pressedOutside(c, at)) {
        a.view.theme_menu = null;
        return;
    }
    const w: f32 = 260;
    // Know the menu's height before showing it: using last frame's height
    // moves its rows between mouse-down and mouse-up on the first pick.
    var count: usize = 0;
    for (themes.all()) |v| if (v.dark == dark) {
        count += 1;
    };
    const custom_themes = @import("custom_themes.zig");
    for (custom_themes.userPresets()) |p| if (p.variant.dark == dark) {
        count += 1;
    };
    for (custom_themes.curated()) |p| if (p.variant.dark == dark) {
        count += 1;
    };
    const heading_h = c.text.lineHeight(set.st(c, 10, .{ .weight = .medium })) + 10;
    const row_h = @max(18, c.text.lineHeight(set.st(c, 13, .{}))) + 10;
    const rows_h = @as(f32, @floatFromInt(count)) * (row_h + 1) - 1;
    const rows_max = @min(360, @max(0, c.size.h - 16 - 10 - heading_h - 2));
    const h = 10 + heading_h + 2 + @min(rows_h, rows_max);
    const rules = @import("rules.zig");
    // Hung from the trigger's padding box, as GPUI's anchored menus are.
    const x = rules.snapToWindow(at.x + 1, w, c.size.w, 8);
    const y = rules.snapToWindow(at.y + at.h + 4.5, h, c.size.h, 8);
    ui.key(c, "appearance-theme-menu");
    const m = @import("view_sidebar_menus.zig").held(kit.shadowLg(ui.div(c).fixed().offset(x, y).w(w).layer(5).column().p(4 + 1).gap(2)
        .bg(k.composer).border(k.border).borderW(1).rounded(12)));
    defer m.end();
    {
        const hd = ui.div(c).row().wFull().px(8).pt(6).pb(4);
        defer hd.end();
        ui.text(c, if (dark) "D\u{200A}A\u{200A}R\u{200A}K\u{200A} \u{200A}T\u{200A}H\u{200A}E\u{200A}M\u{200A}E\u{200A}S" else "L\u{200A}I\u{200A}G\u{200A}H\u{200A}T\u{200A} \u{200A}T\u{200A}H\u{200A}E\u{200A}M\u{200A}E\u{200A}S", set.st(c, 10, .{ .weight = .medium, .color = k.muted }));
    }
    const scroll_at = c.nodes.items.len;
    ui.scroll(c, .{ .width = .fill, .max_height = rows_max, .direction = .column, .gap = 1, .scrollbar = .{ .overlay = k.faint.alpha(0.5) } });
    defer ui.end(c);
    // One lit row for the pointer and the keys (Up, Down, Return).
    const cur = &a.view.popup;
    cur.begin(if (dark) .theme_dark else .theme);
    defer cur.end();
    cur.scroll = c.node(@intCast(scroll_at)).id;
    const picked = a.settings.themeId(dark);
    for (themes.all()) |*v| if (v.dark == dark) {
        themeMenuRow(c, a, k, picked, dark, v, false);
    };
    for (custom_themes.userPresets()) |*p| if (p.variant.dark == dark) {
        themeMenuRow(c, a, k, picked, dark, &p.variant, true);
    };
    for (custom_themes.curated()) |*p| if (p.variant.dark == dark) {
        themeMenuRow(c, a, k, picked, dark, &p.variant, true);
    };
}

fn themeMenuRow(c: *ui.Context, a: *App, k: theme.Colors, picked: []const u8, dark: bool, v: *const themes.Variant, has_backdrop: bool) void {
    ui.key(c, c.print("theme-{s}", .{v.id}));
    const active = std.mem.eql(u8, v.id, picked);
    const is_default = std.mem.eql(u8, v.id, default_light_id) or std.mem.eql(u8, v.id, default_dark_id);
    const row = ui.div(c).row().wFull().px(8).py(5).gap(10).itemsCenter().rounded(7);
    defer row.end();
    // The theme in use shows its check; only the cursor's row is filled.
    const r = a.view.popup.row(row, if (k.is_harp) k.active else k.selected, active);
    const hot = r.lit;
    preview(c, k, v.colors);
    {
        const n = ui.div(c).row().grow().w(0).clip();
        defer n.end();
        ui.text(c, v.name, set.st(c, 13, .{ .color = if (active or hot) k.text else k.text.alpha(0.9) }));
    }
    if (is_default) ui.text(c, "Default", set.st(c, 11, .{ .color = k.muted.alpha(0.75) }));
    if (active) icons.icon(c, .check, 14, k.accent, 0);
    if (r.picked) {
        a.settings.setTheme(dark, v.id);
        if (has_backdrop) {
            a.settings.setBackdropScene("auto");
        } else {
            const cur_scene = a.settings.backdropScene();
            if (!std.mem.eql(u8, cur_scene, "off") and !std.mem.eql(u8, cur_scene, "none")) {
                a.settings.setBackdropScene("auto");
            }
        }
        a.view.theme_menu = null;
        c.changed = true;
        a.redraw();
    }
}

/// One accent: a 30-point chip over a 2-point underline in its colour when
/// chosen. The theme's own shows the glyph's three bars on its wash.
fn swatch(c: *ui.Context, k: theme.Colors, p: ?Preset, selected: bool) bool {
    const col = ui.div(c).column().w(30).gap(2);
    defer col.end();
    const accent = if (p) |pre| Color.hex(if (k.dark) pre.dark else pre.light) else k.accent;
    const chip = ui.div(c).row().size(30, 30).p(3).rounded(8).border(if (selected) k.border_strong else k.border).borderW(1).bg(k.raised.alpha(0.42));
    {
        defer chip.end();
        if (p != null) {
            _ = c.leaf(.{ .width = .{ .px = 24 }, .height = .{ .px = 24 }, .radius = 6, .background = accent }, .none, null);
        } else {
            const wash = ui.div(c).row().size(24, 24).rounded(6).bg(k.accent_wash).gap(2).center();
            defer wash.end();
            for ([_]f32{ 13, 16, 11 }, [_]Color{ k.glyph[0], k.glyph[1], k.glyph[2] }) |h, g| _ = c.leaf(.{ .width = .{ .px = 4 }, .height = .{ .px = h }, .radius = 2, .background = g }, .none, null);
        }
    }
    _ = c.leaf(.{ .width = .{ .px = 30 }, .height = .{ .px = 2 }, .background = if (selected) accent else Color{ .a = 0 } }, .none, null);
    return chip.clicked();
}

// Window and background.

fn windowCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const cd = card(c, k);
    defer cd.end();
    {
        const r = set.row(c, k, true, false);
        defer r.end();
        const frosted = @import("surface_palette.zig").requested(a.settings.text("surface"), k.recommended_frosted);
        set.tile(c, k, .widget);
        words(c, k, "Frosted glass", if (frosted) "Blurs and tints what sits behind the window, where supported." else "Solid surfaces in every theme.", 42);
        if (switch_(c, k, frosted, 10)) {
            a.settings.setText("surface", if (frosted) "opaque" else "frosted");
            c.changed = true;
        }
    }
}

/// `compact_action`: a small bordered button.
fn compactAction(c: *ui.Context, k: theme.Colors, label: []const u8, enabled: bool) bool {
    // Padding plus the border, which GPUI insets by too.
    const b = ui.div(c).row().h(28).px(10).itemsCenter().rounded(7).border(k.border).borderW(1).bg(k.raised.alpha(0.34)).control();
    defer b.end();
    if (!enabled) _ = b.opacity(0.55);
    ui.text(c, label, .{ .size = 11.5, .line_height = 11.5 * phi, .color = if (enabled and b.hovered()) k.text else k.muted });
    return @import("control_behavior.zig").activate(c, b, k, label, enabled, false);
}

// Motion.

/// First thing each frame: "Reduce motion" On or Off in place of what the
/// system asks for; System leaves the system's choice. The platform applies
/// the override before the next frame too (`reduce_motion_override`).
pub fn applyReduceMotion(c: *ui.Context, a: *App) void {
    const forced = a.settings.reduceMotion().override();
    c.reduce_motion_override = forced;
    if (forced) |on| {
        c.reduce_motion = on;
        c.reduced_motion = on;
        a.view.motion_forced = true;
    } else if (a.view.motion_forced) {
        c.reduce_motion = c.system_reduce_motion;
        c.reduced_motion = c.system_reduce_motion;
        a.view.motion_forced = false;
    }
    c.motion_scheme = a.settings.motionScheme().uiScheme();
}

/// The line under "Reduce motion": what the choice does, and with System,
/// what the system asks for right now.
pub fn reduceMotionCaption(pref: @import("settings.zig").ReduceMotion, system_reduces: bool) []const u8 {
    return switch (pref) {
        .on => "Animations skip straight to their final state.",
        .off => "Animations play even if the system asks for less motion.",
        .system => if (system_reduces)
            "Following the system, which currently asks for less motion."
        else
            "Following the system, which currently allows motion.",
    };
}

pub fn motionSchemeCaption(scheme: @import("settings.zig").MotionScheme, reduced: bool) []const u8 {
    if (reduced) return "Paused while Reduce motion is on; animations snap straight to rest.";
    return switch (scheme) {
        .standard => "Calm, low-overshoot spatial springs paired with damped fades.",
        .expressive => "Bouncier spatial springs for movement alongside critically damped fades.",
        .crisp => "Zero-overshoot critically damped springs that settle straight to rest.",
    };
}

/// The line under "Live preview", in words: what Test shows, or why it
/// jumps when Reduce motion is on.
pub fn motionPreviewCaption(scheme: @import("settings.zig").MotionScheme, reduced: bool) []const u8 {
    if (reduced) return "Reduce motion is on, so the dot jumps straight to its end.";
    return switch (scheme) {
        .standard => "Test moves the dot with the Standard springs.",
        .expressive => "Test moves the dot with the Expressive springs.",
        .crisp => "Test moves the dot with the Crisp springs.",
    };
}

fn motionCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const settings_mod = @import("settings.zig");
    const cd = card(c, k);
    defer cd.end();
    {
        ui.key(c, "settings-reduce-motion");
        const pref = a.settings.reduceMotion();
        const copy = reduceMotionCaption(pref, c.system_reduce_motion);
        const prefs = [_]settings_mod.ReduceMotion{ .system, .on, .off };
        const opts = [_]groups.Option{ .{ .label = "System" }, .{ .label = "On" }, .{ .label = "Off" } };
        const r = choiceRow(c, k, true, .@"magic-stick-3", "Reduce motion", copy, groups.width(c, &opts));
        defer r.end();
        const end = rowEnd(c, r);
        defer end.end();
        const at = std.mem.indexOfScalar(settings_mod.ReduceMotion, &prefs, pref) orelse 0;
        if (groups.pickFit(c, k, "Reduce motion", &opts, at, true, .radio_button, .settings, availableWidth())) |i| if (prefs[i] != pref) {
            a.settings.setText("reduceMotion", @tagName(prefs[i]));
            applyReduceMotion(c, a);
            c.changed = true;
            a.redraw();
        };
    }
    {
        ui.key(c, "settings-motion-scheme");
        const scheme = a.settings.motionScheme();
        const copy = motionSchemeCaption(scheme, c.reduced_motion);
        const schemes = [_]settings_mod.MotionScheme{ .standard, .expressive, .crisp };
        var opts: [3]groups.Option = undefined;
        for (schemes, 0..) |s, i| opts[i] = .{ .label = s.label() };
        const r = choiceRow(c, k, false, .tuning, "Motion physics", copy, groups.width(c, &opts));
        defer r.end();
        const end = rowEnd(c, r);
        defer end.end();
        const at = std.mem.indexOfScalar(settings_mod.MotionScheme, &schemes, scheme) orelse 0;
        if (groups.pickFit(c, k, "Motion physics", &opts, at, true, .radio_button, .settings, availableWidth())) |i| if (schemes[i] != scheme) {
            a.settings.setMotionScheme(schemes[i]);
            c.motion_scheme = schemes[i].uiScheme();
            a.view.motion_preview_on = !a.view.motion_preview_on;
            c.changed = true;
            a.redraw();
        };
    }
    {
        // Full strength: Test works whatever the setting, and with Reduce
        // motion on the words say so rather than a dimmed row.
        ui.key(c, "settings-motion-preview-row");
        const scheme = a.settings.motionScheme();
        const track_w: f32 = 92;
        const preview_w: f32 = 20 + track_w + 8 + @ceil(c.text.width("Test", .{ .size = 11.5, .weight = .medium }));
        const r = choiceRow(c, k, false, .@"action-play", "Live preview", motionPreviewCaption(scheme, c.reduced_motion), preview_w);
        defer r.end();
        const trailing = rowEnd(c, r);
        defer trailing.end();
        ui.key(c, "settings-motion-preview");
        const btn = ui.div(c).row().h(32).px(10).gap(8).itemsCenter().rounded(8).borderW(1).control();
        const hot = btn.hovered();
        _ = btn.border(if (hot) k.border_strong else k.border).bg(if (hot) k.raised else k.raised.alpha(0.32));
        defer btn.end();
        const target: f32 = if (a.view.motion_preview_on) 1 else 0;
        const eff = std.math.clamp(ui.motion.springNumber(c, "motion-preview-effect", target, .effects, .default), 0, 1);
        const spat = ui.motion.springNumber(c, "motion-preview-spatial", target, .spatial, .default);
        const orb_x = std.math.clamp(10 + 60 * spat, 2, 78);
        {
            const track_bg = k.ink(if (k.dark) 0.14 else 0.08).mix(k.accent_wash, eff);
            const track_border = k.border.mix(k.accent, eff);
            const track = ui.div(c).row().w(track_w).h(18).roundedFull().border(track_border).borderW(1).bg(track_bg);
            defer track.end();
            _ = c.leaf(.{
                .absolute = true,
                .offset = .{ .x = orb_x, .y = 3 },
                .width = .{ .px = 12 },
                .height = .{ .px = 12 },
                .radius = 6,
                .background = k.muted.mix(k.accent, eff),
            }, .none, null);
        }
        ui.text(c, "Test", .{
            .size = 11.5,
            .line_height = 11.5 * phi,
            .weight = .medium,
            .color = if (hot) k.text else k.muted,
        });
        if (@import("control_behavior.zig").activate(c, btn, k, "Preview motion", true, a.view.motion_preview_on)) {
            a.view.motion_preview_on = !a.view.motion_preview_on;
            c.changed = true;
            a.redraw();
        }
    }
    // Where something can play it: the Mac's Force Touch trackpad.
    if (comptime haptic.offered) {
        ui.key(c, "settings-haptic-feedback");
        const r = set.row(c, k, false, false).control();
        defer r.end();
        _ = kit.focusRing(c, r, k.accent, 2);
        set.tile(c, k, .laptop);
        words(c, k, "Haptic feedback", haptic_caption, 32);
        const switched = switch_(c, k, a.settings.get(.haptics_enabled), 0);
        if (switched or r.clicked()) {
            a.settings.toggle(.haptics_enabled);
            nanoui.haptics.setEnabled(a.settings.get(.haptics_enabled));
            a.redraw();
        }
    }
    // No "Pause animations in background" switch: nothing read it, and the
    // ambient backdrop and sandbox sprite already stop ticking, and loaders
    // slow to a third, whenever the window isn't focused (view_backdrop.zig,
    // view_sandbox_strip.zig, view_kit.zig `background_tick_divisor`).
}

/// The line under "Haptic feedback".
pub const haptic_caption = "A click on the trackpad when a dragged divider, session or slider snaps into place. Force Click and haptic feedback must be on in System Settings \u{203a} Trackpad.";

// Fonts and the conversation's width.

pub fn applyUiFont(c: *ui.Context, a: *const App) void {
    c.setFontFamilies(a.settings.uiFontFamily().family(), c.theme.mono_font);
}

/// The interface faces as the picker offers them, each named in itself.
const font_families = [_]@import("settings.zig").UiFontFamily{ .nanosans, .geist, .system };

fn fontOptions() [font_families.len]groups.Option {
    var out: [font_families.len]groups.Option = undefined;
    for (font_families, 0..) |f, i| out[i] = .{ .label = f.label(), .family = f.family() orelse "system-ui" };
    return out;
}

/// The page's first card: the interface font, its size, and how wide a
/// conversation runs. Code and terminal keep Nanosans Mono, said once under it.
fn typographyCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const settings_mod = @import("settings.zig");
    const shown_width = blk: {
        const cd = card(c, k);
        defer cd.end();
        {
            ui.key(c, "settings-ui-font");
            const opts = fontOptions();
            const r = choiceRow(c, k, true, .pen, "Interface font", "Menus, sidebars, and conversation text.", groups.width(c, &opts));
            defer r.end();
            const end = rowEnd(c, r);
            defer end.end();
            const current = a.settings.uiFontFamily();
            const at = std.mem.indexOfScalar(settings_mod.UiFontFamily, &font_families, current) orelse 0;
            if (groups.pickFit(c, k, "Interface font", &opts, at, true, .radio_button, .settings, availableWidth())) |i| if (font_families[i] != current) {
                a.settings.setUiFontFamily(font_families[i]);
                applyUiFont(c, a);
                c.changed = true;
                a.redraw();
            };
        }
        textSizeRow(c, a, k);
        break :blk widthRow(c, a, k);
    };
    set.space(c, 8);
    readingPreview(c, a, k, shown_width);
}

/// Keep the real reply type and line spacing, fitting the slider's full
/// range into the settings column so even a wide draft changes the preview.
fn readingPreview(c: *ui.Context, a: *App, k: theme.Colors, width: f32) void {
    const panel = ui.div(c).column().wFull().gap(6).itemsCenter();
    defer panel.end();
    {
        const note = ui.div(c).row().wFull().gap(8).wrapRows(2).justifyBetween();
        defer note.end();
        // Match view_markdown.markdown's 15-point prose, including system zoom.
        const px = @round(15 * c.text.zoom * 10) / 10;
        ui.text(c, c.print("Message preview · {d} px", .{px}), set.st(c, 12, .{ .weight = .medium, .color = k.text }));
        ui.text(c, c.print("Code and terminal use {s}.", .{theme.face(.code).family}), set.st(c, 12, .{ .color = k.muted }));
    }
    const sample = ui.div(c).column().w(set.inner_w * width / 1200).px(12).py(8).rounded(8).bg(k.ink(0.04));
    defer sample.end();
    @import("view_markdown.zig").markdown(c, k, "I updated the release notes in `README.md` and checked the links.", &a.view.copy_feedback);
}

const stepper_button: f32 = 32;

fn scaleLabel(c: *ui.Context, size: f32) []const u8 {
    const percent = 100 * size / @import("settings.zig").ui_font_size_default;
    return c.print("{d}%", .{percent});
}

/// The stepper's readout: room for the widest size, so stepping never moves
/// the buttons.
fn sizeReadoutWidth(c: *ui.Context) f32 {
    const sizes = @import("settings.zig").ui_font_sizes;
    var widest: f32 = 0;
    for (sizes) |s| widest = @max(widest, c.text.width(scaleLabel(c, s), kit.tabular(.{ .size = 12, .weight = .medium })));
    return @ceil(widest) + 12;
}

/// The saved size is a zoom reference, not the pixel size of a reply.
fn textSizeRow(c: *ui.Context, a: *App, k: theme.Colors) void {
    const settings_mod = @import("settings.zig");
    ui.key(c, "settings-ui-font-size");
    // Spelled out: a combo's keys are joined by "-", so `chordBadge` can't
    // name the minus key.
    const mod = if (@import("builtin").os.tag == .macos) "⌘" else "Ctrl+";
    const readout_w = sizeReadoutWidth(c);
    const r = choiceRow(c, k, false, .@"expand-arrows", "Text size", c.print("Scale text across the app with {s}= or {s}-.", .{ mod, mod }), 2 * 2 + 2 * 2 + 2 * stepper_button + readout_w);
    defer r.end();
    const end = rowEnd(c, r);
    defer end.end();
    const size = a.settings.uiFontSize();
    const sizes = settings_mod.ui_font_sizes;
    const value = scaleLabel(c, size);
    const well = ui.div(c).row().p(2).gap(2).itemsCenter().rounded(8).bg(k.ink(if (k.dark) 0.08 else 0.055));
    defer well.end();
    c.adjustable(well.index, .{ .label = "Text size", .value = value });
    var step: i32 = well.interaction().a11y_step;
    if (stepButton(c, k, "settings-ui-font-smaller", .minus, "Smaller text", size > sizes[0])) step = -1;
    {
        const v = ui.div(c).row().w(readout_w).h(stepper_button).center();
        defer v.end();
        ui.text(c, value, kit.tabular(.{ .size = 12, .weight = .medium, .color = k.text }));
    }
    if (stepButton(c, k, "settings-ui-font-larger", .plus, "Larger text", size < sizes[sizes.len - 1])) step = 1;
    if (step != 0) {
        const next = settings_mod.stepUiFontSize(size, step);
        if (next != size) {
            a.settings.setUiFontSize(next);
            a.view.resize_until = a.now + 0.16;
            c.changed = true;
            a.redraw();
        }
    }
}

/// A 32-point glyph button in a stepper's well; at the end of its range it
/// stays in place, faint, and does nothing.
fn stepButton(c: *ui.Context, k: theme.Colors, key: []const u8, glyph: icons.Name, label: []const u8, enabled: bool) bool {
    ui.key(c, key);
    var b = ui.div(c).row().size(stepper_button, stepper_button).center().rounded(6).control();
    if (enabled) b = b.hover(k.ink(if (k.dark) 0.05 else 0.045));
    defer b.end();
    icons.icon(c, glyph, 14, if (enabled) k.text else k.faint, 0);
    return @import("control_behavior.zig").activate(c, b, k, label, enabled, false);
}

const slider_knob: f32 = 14;

/// Held while a drag is under way: the width shown, written on release.
const WidthDrag = struct { dragging: bool = false, draft: f32 = 0 };

/// "Conversation width": a slider from 560 to 1,200 points by 16, its value
/// beside it, and a reset to the default. A drag shows each step and writes
/// the setting once, when it ends; VoiceOver's steps write each.
fn widthRow(c: *ui.Context, a: *App, k: theme.Colors) f32 {
    ui.key(c, "settings-transcript-width");
    const value_w = @ceil(c.text.width("1200 px", kit.tabular(.{ .size = 12, .weight = .medium }))) + 4;
    const reset_w = compactActionWidth(c, "Reset to default");
    const extra = 12 + value_w + 12 + reset_w;
    const slider_w = std.math.clamp(availableWidth() - extra, 80, 168);
    const r = choiceRow(c, k, false, .@"wrap-text", "Conversation width", "Maximum width for messages and the composer.", slider_w + extra);
    defer r.end();
    const ctl = rowEnd(c, r).gap(12);
    defer ctl.end();
    const width = transcriptWidth(a);
    const drag = c.state(WidthDrag, "transcript-width-drag");
    var shown = if (drag.dragging) drag.draft else width;
    {
        const slider = ui.div(c).row().w(slider_w).h(32).control();
        const it = slider.interaction();
        defer slider.end();
        const run = slider_w - slider_knob;
        if (it.pressed) if (it.rect) |rect| {
            if (!drag.dragging) haptic.beginWidth(&a.haptic);
            const f = std.math.clamp((c.input.mouse.x - rect.x - slider_knob / 2) / run, 0, 1);
            const next = normalizeWidth(560 + f * 640);
            // Its ends click; its 16-point steps don't (`haptic_drags.zig`).
            if (haptic.width(&a.haptic, next, .drag)) |p| haptic.fire(a, p);
            if (!drag.dragging or next != drag.draft) c.changed = true;
            drag.* = .{ .dragging = true, .draft = next };
            shown = next;
        };
        if (!it.pressed and drag.dragging) {
            drag.dragging = false;
            if (drag.draft != width) a.settings.setNumber("transcriptWidth", drag.draft);
            shown = drag.draft;
            c.changed = true;
        }
        if (it.a11y_step != 0) {
            shown = normalizeWidth(width + @as(f32, @floatFromInt(it.a11y_step)) * transcript_width_step);
            if (shown != width) a.settings.setNumber("transcriptWidth", shown);
            c.changed = true;
        }
        c.adjustable(slider.index, .{ .label = "Conversation width", .value = c.print("{d:.0} px", .{shown}) });
        const frac = (shown - 560) / 640;
        const track = ui.div(c).absolute().offset(slider_knob / 2, 14).w(run).h(4).roundedFull().bg(k.border);
        {
            defer track.end();
            _ = c.leaf(.{ .width = .{ .px = run * frac }, .height = .fill, .radius = 2, .background = k.accent }, .none, null);
        }
        _ = c.leaf(.{ .absolute = true, .offset = .{ .x = run * frac, .y = 16 - slider_knob / 2 }, .width = .{ .px = slider_knob }, .height = .{ .px = slider_knob }, .radius = slider_knob / 2, .background = k.accent }, .none, null);
    }
    {
        const v = ui.div(c).row().w(value_w).justifyEnd();
        defer v.end();
        ui.text(c, c.print("{d:.0} px", .{shown}), kit.tabular(set.st(c, 12, .{ .weight = .medium, .color = k.text })));
    }
    if (compactAction(c, k, "Reset to default", shown != default_transcript_width)) {
        shown = default_transcript_width;
        a.settings.setNumber("transcriptWidth", shown);
        c.changed = true;
    }
    return shown;
}

/// `kbdHint`'s width for `label`.
fn kbdHintWidth(c: *ui.Context, label: []const u8) f32 {
    return 10 + @floor(c.text.width(label, .{ .size = 10, .mono = true }) + 1);
}

/// `compactAction`'s width for `label`.
fn compactActionWidth(c: *ui.Context, label: []const u8) f32 {
    return 20 + @ceil(c.text.width(label, .{ .size = 11.5, .line_height = 11.5 * phi }));
}

const testing = std.testing;

test "appearance values as the GPUI app keeps them" {
    try testing.expectEqual(@as(f32, 736), normalizeWidth(736));
    try testing.expectEqual(@as(f32, 560), normalizeWidth(100));
    try testing.expectEqual(@as(f32, 1200), normalizeWidth(5000));
    try testing.expectEqual(@as(f32, 752), normalizeWidth(750));
    // Halfway rounds away from 560, as Rust's `round` does.
    try testing.expectEqual(@as(f32, 1008), normalizeWidth(1000));
    try testing.expectEqual(@as(u24, 0xfb923c), presetNamed("orange").?.dark);
    try testing.expect(presetNamed("teal") == null);
}

// Render the actual Appearance rows without starting an engine or loading a profile.
const AppearanceFixture = struct {
    a: App,
    t: ui.Tester,

    fn init(f: *AppearanceFixture) !void {
        f.a = .init(testing.allocator, testing.io, 1);
        errdefer f.a.deinit();
        f.a.offscreen = true;
        try f.t.init(testing.allocator, .init(&f.a, view), .{ .width = 760, .height = 1700 });
        f.t.settle(0.2);
    }

    fn deinit(f: *AppearanceFixture) void {
        f.t.deinit();
        f.a.deinit();
    }

    fn view(a: *App, c: *ui.Context) void {
        c.setZoom(a.settings.uiFontSize() / 16);
        applyUiFont(c, a);
        applyReduceMotion(c, a);
        const prev_w = set.inner_w;
        defer set.inner_w = prev_w;
        set.inner_w = 720;
        const root = ui.div(c).column().w(set.inner_w).gap(12);
        defer root.end();
        const k = theme.colors(false);
        typographyCard(c, a, k);
        windowCard(c, a, k);
        workspaceModeCard(c, a, k);
        motionCard(c, a, k);
    }
};

/// The whole app with Settings › Appearance open, at a window size.
const PageFixture = struct {
    a: App,
    t: ui.Tester,

    fn init(f: *PageFixture, w: f32, h: f32, dark: bool, full_screen: bool) !void {
        theme.registerFonts();
        f.a = .init(testing.allocator, testing.io, 1);
        errdefer f.a.deinit();
        f.a.offscreen = true;
        f.a.dark = dark;
        f.a.view.setup_checked = true;
        f.a.settings.setText("surface", "opaque");
        set.open(&f.a);
        f.a.settings.setSection(.appearance);
        try f.t.init(testing.allocator, .init(&f.a, @import("view.zig").view), .{ .width = w, .height = h, .scale = 2, .dark = dark, .theme = theme.ui(dark) });
        if (full_screen) _ = f.t.shortcut(.{ .key = 'f', .cmd = true, .ctrl = true });
        f.t.settle(0.4);
    }

    fn deinit(f: *PageFixture) void {
        f.t.deinit();
        f.a.deinit();
    }
};

fn textIndex(c: *ui.Context, s: []const u8) ?u32 {
    for (c.nodes.items, 0..) |n, i| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, s)) return @intCast(i),
        else => {},
    };
    return null;
}

/// The nearest row box around node `i`: a settings row around its words.
fn rowAround(c: *ui.Context, i: u32) ?u32 {
    var at = c.node(i).parent;
    while (at != std.math.maxInt(u32)) : (at = c.node(at).parent) {
        if (c.node(at).style.direction == .row) return at;
    }
    return null;
}

const window_sizes = [_]struct { w: f32, h: f32 }{
    .{ .w = 1280, .h = 800 },
    .{ .w = 1728, .h = 1117 },
    .{ .w = 1200, .h = 1900 },
};

test "appearance: narrow controls stay inside each card in light and dark" {
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |full_screen| {
        var f: PageFixture = undefined;
        try f.init(640, 600, dark, full_screen);
        defer f.deinit();
        const c = &f.t.ctx;
        for ([_]f32{ 640, 900, 1280 }) |width| {
            f.t.resize(width, 600);
            f.t.settle(0.2);
            const preview_title = f.t.findText("Message preview · 15 px") orelse return error.MissingMessagePreview;
            const note = f.t.findText("Code and terminal use Nanosans Mono.") orelse return error.MissingPreviewCaption;
            try testing.expect(note.y >= preview_title.y + preview_title.h or note.x >= preview_title.x + preview_title.w + 8);
            for ([_][]const u8{ "Light theme", "Dark theme", "Accent color", "Interface font", "Text size", "Conversation width", "Mode preset", "Motion physics" }) |label| {
                const title = textIndex(c, label) orelse return error.MissingAppearanceLabel;
                var row = title;
                while (true) {
                    const parent = c.node(row).parent;
                    if (parent == std.math.maxInt(u32)) return error.MissingAppearanceCard;
                    if (c.node(parent).style.radius == 12 and c.node(parent).style.border != null) break;
                    row = parent;
                }
                const bounds = c.node(row).rect;
                var last = c.node(row).first_child;
                while (c.node(last).next != std.math.maxInt(u32)) last = c.node(last).next;
                const control = c.node(last).rect;
                if (control.x + control.w > bounds.x + bounds.w)
                    std.debug.print("{s} control right {d}, row right {d}\n", .{ label, control.x + control.w, bounds.x + bounds.w });
                try testing.expect(control.w > 0 and control.h > 0);
                try testing.expect(control.x >= bounds.x and control.x + control.w <= bounds.x + bounds.w);
                try testing.expect(control.y >= bounds.y and control.y + control.h <= bounds.y + bounds.h);
                if (std.mem.eql(u8, label, "Accent color")) try testing.expect(control.h < 40);
                if (width == 1280) try testing.expect(c.node(row).style.direction == .row);
            }
        }
    };
}

test "appearance: the Workspace mode row is one row tall at every window size" {
    // Its words were in a `grow().w(0)` column: measured at zero width, a
    // character a line, it kept that height and stood ~1,000 points tall,
    // its tile and control centred far below the words.
    for (window_sizes) |size| for ([_]bool{ false, true }) |full_screen| {
        var f: PageFixture = undefined;
        try f.init(size.w, size.h, false, full_screen);
        defer f.deinit();
        const c = &f.t.ctx;
        const title = textIndex(c, "Mode preset") orelse return error.MissingModePreset;
        const r = c.node(rowAround(c, title) orelse return error.MissingRow).rect;
        // 14 above and below the tallest of tile (36), control (36) and two
        // lines of words.
        try testing.expect(r.h <= 28 + 64);
        const t = c.node(title).rect;
        try testing.expect(t.y >= r.y + 14 - 0.5 and t.y + t.h <= r.y + r.h);
        // Tile, words and control share the row's centre line.
        var child = c.node(rowAround(c, title).?).first_child;
        while (child != std.math.maxInt(u32)) : (child = c.node(child).next) {
            const ch = c.node(child).rect;
            if (ch.h < 1) continue; // the spacer
            try testing.expectApproxEqAbs(r.y + r.h / 2, ch.y + ch.h / 2, 0.75);
        }
    };
}

test "appearance: no card draws a divider across its rounded top edge" {
    // A row asked for its divider as its card's first child (Conversation's
    // "Compact mode", the backdrop studio): a hairline over the corners.
    for ([_]bool{ false, true }) |dark| {
        var f: PageFixture = undefined;
        try f.init(1200, 1900, dark, false);
        defer f.deinit();
        const c = &f.t.ctx;
        var cards: usize = 0;
        for (c.nodes.items) |n| {
            if (n.style.radius != 12 or n.style.border == null or n.content != .none) continue;
            if (n.first_child == std.math.maxInt(u32)) continue;
            cards += 1;
            const first = c.node(n.first_child);
            const divider = first.content == .none and first.first_child == std.math.maxInt(u32) and first.rect.h <= 1 and first.style.background != null;
            try testing.expect(!divider);
            // Nothing in it starts above its rounded top edge either.
            try testing.expect(first.rect.y >= n.rect.y);
        }
        try testing.expect(cards >= 6);
    }
}

test "appearance: Typography is the page's first section and holds the font, size and width" {
    var f: PageFixture = undefined;
    try f.init(1280, 800, false, false);
    defer f.deinit();
    const typo = f.t.findText("Typography") orelse return error.MissingTypography;
    const look = f.t.findText("Theme") orelse return error.MissingTheme;
    try testing.expect(typo.y < look.y);
    for ([_][]const u8{ "Custom themes & animated backdrops", "Window and background", "Workspace mode", "Conversation", "Motion" }) |section| {
        const r = f.t.findText(section) orelse return error.MissingSection;
        try testing.expect(typo.y < r.y);
    }
    // One card: the three rows share the card that starts under the caption.
    const c = &f.t.ctx;
    const font_row = rowAround(c, textIndex(c, "Interface font").?).?;
    const size_row = rowAround(c, textIndex(c, "Text size").?).?;
    const width_row = rowAround(c, textIndex(c, "Conversation width").?).?;
    try testing.expectEqual(c.node(font_row).parent, c.node(size_row).parent);
    try testing.expectEqual(c.node(font_row).parent, c.node(width_row).parent);
    try testing.expect(f.t.hasText("Code and terminal use Nanosans Mono."));
}

test "appearance: a row that only says a setting can't change is gone" {
    // Terminal font and Code & diff font only said "can't be changed": a
    // row with nothing to do breaks "every visible control does something"
    // (DESIGN.md). One caption under Typography says what those faces are.
    var f: AppearanceFixture = undefined;
    try f.init();
    defer f.deinit();
    f.a.settings.apply(
        \\{"uiFontFamily":"installed:Fixture UI","terminalFontFamily":"installed:Fixture Terminal","codeFontFamily":"installed:Fixture Code","terminalFontSize":13,"codeFontSize":12.5}
    );
    f.t.settle(0.2);
    for ([_][]const u8{ "New thread composer background", "Terminal font", "Code & diff font", "Choose image", "Fixture UI", "Fixture Terminal", "Fixture Code", "13 px", "12.5 px", "Cycle size · 16 px" }) |label| {
        try testing.expect(!f.t.hasText(label));
    }
    try testing.expect(!f.t.containsText("NanoHarness"));
    try testing.expect(!f.t.containsText("Harness Nano"));
    try testing.expect(!f.t.containsText("can't be changed"));
}

fn a11yRect(f: anytype, role: ui.A11yRole, label: []const u8) !ui.Rect {
    for (f.t.ctx.a11y_items.items) |item| {
        if (item.role == role and std.mem.eql(u8, item.label, label)) return f.t.ctx.rects.get(item.id) orelse error.MissingRect;
    }
    return error.MissingA11yItem;
}

test "appearance: text size steps through the app's sizes and shows the real one" {
    var f: AppearanceFixture = undefined;
    try f.init();
    defer f.deinit();
    const sizes = @import("settings.zig").ui_font_sizes;
    try testing.expect(f.t.hasText("100%"));
    const larger = try a11yRect(&f, .button, "Larger text");
    const smaller = try a11yRect(&f, .button, "Smaller text");
    try testing.expect(larger.h >= 32 and smaller.h >= 32);
    f.t.click(larger.x + larger.w / 2, larger.y + larger.h / 2);
    f.t.settle(0.2);
    try testing.expectEqual(@as(f32, 18), f.a.settings.uiFontSize());
    try testing.expect(f.t.hasText("112.5%"));
    try testing.expect(f.t.hasText("Message preview · 16.9 px"));
    // ⌘- (what the stepper and the menu share) and the readout agree.
    f.a.stepZoom(-1);
    f.t.settle(0.2);
    try testing.expect(f.t.hasText("100%"));
    // Down to the smallest; − then does nothing.
    for (0..sizes.len) |_| {
        const s = try a11yRect(&f, .button, "Smaller text");
        f.t.click(s.x + s.w / 2, s.y + s.h / 2);
        f.t.settle(0.1);
    }
    try testing.expectEqual(sizes[0], f.a.settings.uiFontSize());
    try testing.expect(f.t.hasText("75%"));
}

test "appearance conversation width reads back click and drag and resets to 656 px" {
    var f: AppearanceFixture = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(f.t.hasText("656 px"));
    const slider_rect = try a11yRect(&f, .slider, "Conversation width");
    try testing.expect(slider_rect.h >= 32);
    const y = slider_rect.y + slider_rect.h / 2;
    const clicked_x = slider_rect.x + 7 + 0.775 * (slider_rect.w - 14);
    f.t.click(clicked_x, y);
    f.t.moveTo(750, 0);
    try testing.expectEqual(@as(?f64, 1056), f.a.settings.number("transcriptWidth"));
    try testing.expect(f.t.hasText("1056 px"));
    f.t.drag(clicked_x, y, slider_rect.x + slider_rect.w / 2, y);
    try testing.expectEqual(@as(?f64, 880), f.a.settings.number("transcriptWidth"));
    try testing.expect(f.t.hasText("880 px"));
    try f.t.clickText("Reset to default");
    f.t.settle(0.2);
    try testing.expectEqual(@as(?f64, 656), f.a.settings.number("transcriptWidth"));
    try testing.expect(f.t.hasText("656 px"));
}

test "appearance: a width drag shows each step and writes the setting once, on release" {
    var f: AppearanceFixture = undefined;
    try f.init();
    defer f.deinit();
    const slider_rect = try a11yRect(&f, .slider, "Conversation width");
    const y = slider_rect.y + slider_rect.h / 2;
    const sample = "I updated the release notes in README.md and checked the links.";
    f.t.down(slider_rect.x + 7, y);
    const narrow = f.t.findText(sample) orelse return error.MissingPreview;
    f.t.move(slider_rect.x + slider_rect.w / 2, y);
    f.t.move(slider_rect.x + slider_rect.w - 7, y);
    // Mid-drag: the sample reflows and the readout follows without a save.
    const wide = f.t.findText(sample) orelse return error.MissingPreview;
    try testing.expect(wide.h < narrow.h);
    try testing.expect(f.t.hasText("1200 px"));
    try testing.expect(f.a.settings.number("transcriptWidth") == null);
    f.t.up();
    f.t.settle(0.1);
    try testing.expectEqual(@as(?f64, 1200), f.a.settings.number("transcriptWidth"));
}

test "appearance: every pick-one control is the same segmented group, right-aligned" {
    var f: AppearanceFixture = undefined;
    try f.init();
    defer f.deinit();
    // Each choice is a radio button in a group, at least 32 tall.
    const groups_on_page = [_]struct { name: []const u8, labels: []const []const u8 }{
        .{ .name = "Interface font", .labels = &.{ "Nanosans", "Geist", "System" } },
        .{ .name = "Workspace mode", .labels = &.{ "Zen", "Developer", "Design" } },
        .{ .name = "Reduce motion", .labels = &.{ "System", "On", "Off" } },
        .{ .name = "Motion physics", .labels = &.{ "Standard", "Expressive", "Crisp" } },
    };
    var right: ?f32 = null;
    for (groups_on_page) |g| {
        const group = try a11yRect(&f, .group, g.name);
        try testing.expect(group.h >= 36);
        if (right) |x| try testing.expectApproxEqAbs(x, group.x + group.w, 0.5) else right = group.x + group.w;
        for (g.labels) |label| {
            var found = false;
            for (f.t.ctx.a11y_items.items) |item| {
                if (item.role != .radio_button or !std.mem.eql(u8, item.label, label)) continue;
                const r = f.t.ctx.rects.get(item.id) orelse continue;
                if (r.x < group.x or r.x + r.w > group.x + group.w + 0.5) continue;
                try testing.expect(r.h >= 32);
                found = true;
            }
            try testing.expect(found);
        }
    }
    // That edge is the row's content edge (20 in from the row), where the
    // switches end too.
    const c = &f.t.ctx;
    const row = c.node(rowAround(c, textIndex(c, "Reduce motion").?).?).rect;
    try testing.expectApproxEqAbs(row.x + row.w - 20, right.?, 0.5);
    const frosted_row = c.node(rowAround(c, textIndex(c, "Frosted glass").?).?).rect;
    const switch_rect = for (c.a11y_items.items) |item| {
        if (item.role != .button or !std.mem.eql(u8, item.label, "Toggle switch")) continue;
        const r = c.rects.get(item.id) orelse continue;
        if (r.y >= frosted_row.y and r.y < frosted_row.y + frosted_row.h) break r;
    } else return error.MissingFrostedSwitch;
    try testing.expectApproxEqAbs(right.?, switch_rect.x + switch_rect.w, 0.5);
    // The other controls end on the same edge: the stepper, Reset to
    // default and Test.
    // The stepper's last button sits 2 inside its well, as segments do.
    const larger = try a11yRect(&f, .button, "Larger text");
    try testing.expectApproxEqAbs(right.?, larger.x + larger.w + 2, 0.5);
    const reset = try a11yRect(&f, .button, "Reset to default");
    try testing.expectApproxEqAbs(right.?, reset.x + reset.w, 0.5);
    const test_btn = try a11yRect(&f, .button, "Preview motion");
    try testing.expectApproxEqAbs(right.?, test_btn.x + test_btn.w, 0.5);
}

test "appearance: arrow keys move through a segmented group and Enter picks" {
    var f: AppearanceFixture = undefined;
    try f.init();
    defer f.deinit();
    const geist = for (f.t.ctx.a11y_items.items) |item| {
        if (item.role == .radio_button and std.mem.eql(u8, item.label, "Nanosans")) break item.id;
    } else return error.MissingNanosans;
    f.t.ctx.focus = geist;
    f.t.ctx.keyboard_modality = true;
    f.t.frame();
    f.t.key(.right);
    f.t.settle(0.1);
    // Focus moved; nothing chosen yet.
    try testing.expectEqual(@import("settings.zig").UiFontFamily.nanosans, f.a.settings.uiFontFamily());
    f.t.key(.enter);
    f.t.settle(0.2);
    try testing.expectEqual(@import("settings.zig").UiFontFamily.geist, f.a.settings.uiFontFamily());
}

test "appearance: Live preview is at full strength and speaks plainly" {
    var f: AppearanceFixture = undefined;
    try f.init();
    defer f.deinit();
    const c = &f.t.ctx;
    const title = textIndex(c, "Live preview") orelse return error.MissingLivePreview;
    var at = c.node(title).parent;
    while (at != std.math.maxInt(u32)) : (at = c.node(at).parent) try testing.expectEqual(@as(f32, 1), c.node(at).style.opacity);
    try testing.expect(!f.t.containsText("ζ"));
    try testing.expect(f.t.hasText(motionPreviewCaption(f.a.settings.motionScheme(), false)));
    try testing.expectEqualStrings("Reduce motion is on, so the dot jumps straight to its end.", motionPreviewCaption(.standard, true));
}

test "appearance names the Design preset in default and customized layouts" {
    var f: AppearanceFixture = undefined;
    try f.init();
    defer f.deinit();
    try f.t.clickText("Design");
    f.t.settle(0.2);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.design, f.a.settings.uiMode());
    try testing.expect(f.t.hasText("Design mode · Web preview and a flat session list"));
    try testing.expect(!f.t.containsText("Zen mode ·"));
    // A preset still works without a selected chat, but has no page to open.
    try testing.expect(f.a.selected == null);
    try testing.expect(f.a.panels.pending_browser == null);
    try testing.expect(!f.a.panels.host_open);
    f.a.settings.toggleMovingPart(.prompt_rail);
    f.t.settle(0.2);
    try testing.expect(f.t.hasText("Customized Design layout · individual parts overridden"));
    try testing.expect(!f.t.containsText("Customized Zen layout"));
}

test "haptic setting: Motion offers Haptic feedback on the Mac, on by default; a click turns it off and on" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    var f: AppearanceFixture = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(f.a.settings.get(.haptics_enabled));
    try testing.expect(f.t.hasText("Haptic feedback"));
    try f.t.clickText("Haptic feedback");
    f.t.settle(0.1);
    try testing.expect(!f.a.settings.get(.haptics_enabled));
    try f.t.clickText("Haptic feedback");
    f.t.settle(0.1);
    try testing.expect(f.a.settings.get(.haptics_enabled));
}

test "haptic setting: no Haptic feedback row where nothing could play it" {
    if (@import("builtin").os.tag == .macos) return error.SkipZigTest;
    var f: AppearanceFixture = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(!f.t.hasText("Haptic feedback"));
}

test "haptic width: dragging the conversation width to its end clicks once; the steps on the way don't" {
    var f: AppearanceFixture = undefined;
    try f.init();
    defer f.deinit();
    const slider_rect = try a11yRect(&f, .slider, "Conversation width");
    const y = slider_rect.y + slider_rect.h / 2;
    f.a.haptic.log.clear();
    f.t.down(slider_rect.x + slider_rect.w / 2, y);
    var x = slider_rect.x + slider_rect.w / 2;
    while (x < slider_rect.x + slider_rect.w - 20) : (x += 4) f.t.move(x, y);
    try testing.expectEqual(@as(usize, 0), f.a.haptic.log.slice().len);
    f.t.move(slider_rect.x + slider_rect.w - 7, y);
    f.t.move(slider_rect.x + slider_rect.w + 40, y);
    f.t.move(slider_rect.x + slider_rect.w + 80, y);
    try testing.expect(f.t.hasText("1200 px"));
    const Pattern = @import("haptic_drags.zig").Pattern;
    try testing.expectEqualSlices(Pattern, &.{.generic}, f.a.haptic.log.slice());
    f.t.up();
    f.t.settle(0.1);
    // A click on the end is a press, not a landing.
    f.a.haptic.log.clear();
    f.t.click(slider_rect.x + 7, y);
    f.t.settle(0.1);
    try testing.expectEqual(@as(usize, 0), f.a.haptic.log.slice().len);
}

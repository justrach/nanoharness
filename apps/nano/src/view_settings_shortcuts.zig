//! Settings › Shortcuts, as the GPUI app's (settings/shortcuts.rs): how
//! Enter sends, every rebindable shortcut by group (click its chip, press
//! the keys), the window's fixed keys, and Escape stopping the agent.
//! Rebinding writes the GPUI app's own `keymap`.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const set = @import("view_settings.zig");
const shortcuts = @import("shortcuts.zig");
const App = @import("app.zig").App;

/// While a chip waits for keys: the next combination is the shortcut's
/// (Escape cancels). The window's own keys stand aside meanwhile.
pub fn recording(a: *const App) bool {
    return a.view.settings_open and a.view.recording != null;
}

/// From the window's keys, first thing each frame: a combination pressed
/// while a chip records.
pub fn capture(c: *ui.Context, a: *App) void {
    const ix = a.view.recording orelse return;
    const s = c.input.shortcut orelse return;
    if (s.key == ui.Shortcut.escape and !s.cmd and !s.ctrl and !s.alt) {
        _ = c.shortcut(s);
        a.view.recording = null;
        return;
    }
    var buf: [64]u8 = undefined;
    const combo = shortcuts.fromShortcut(&buf, s) orelse {
        _ = c.shortcut(s);
        return refuse(a, if (@import("builtin").os.tag == .macos) "Use ⌃, ⌥ or ⌘ with a letter, number or arrow key." else "Use Ctrl or Alt with a letter, number or arrow key.");
    };
    _ = c.shortcut(s);
    var shown: [64]u8 = undefined;
    if (shortcuts.reserved(combo)) return refuse(a, c.print("{s} is reserved for the composer.", .{shortcuts.platformBadge(&shown, combo)}));
    const kp = @import("ux_rules.zig").KeymapPartition;
    const cand: kp.Chord = .{
        .code = s.key,
        .cmd = s.cmd,
        .ctrl = s.ctrl,
        .alt = s.alt,
        .shift = s.shift,
    };
    if (kp.memChord(cand, &kp.fixed_window_chords) or shortcuts.isWorkspaceModeBinding(combo)) {
        return refuse(a, c.print("{s} is a fixed window shortcut.", .{shortcuts.platformBadge(&shown, combo)}));
    }
    for (shortcuts.all, 0..) |other, j| if (j != ix and std.mem.eql(u8, a.settings.combo(other), combo)) {
        return refuse(a, c.print("{s} is already assigned to {s}.", .{ shortcuts.platformBadge(&shown, combo), other.title }));
    };
    a.settings.setCombo(shortcuts.all[ix], combo);
    a.view.recording = null;
    a.view.shortcut_notice.clearRetainingCapacity();
}

/// Why the keys were refused, kept with the row that asked for them.
fn refuse(a: *App, why: []const u8) void {
    a.view.shortcut_notice_row = a.view.recording;
    a.view.recording = null;
    a.view.shortcut_notice.clearRetainingCapacity();
    a.view.shortcut_notice.appendSlice(a.gpa, why) catch {};
}

pub fn page(c: *ui.Context, a: *App, k: theme.Colors) void {
    header(c, a, k);
    sendCard(c, a, k);
    followUpCard(c, a, k);
    set.space(c, 28);
    {
        const groups = ui.div(c).column().wFull().gap(28);
        defer groups.end();
        inline for (comptime std.enums.values(shortcuts.Group)) |g| group(c, a, k, g);
        fixedGroup(c, k);
    }
    escapeCard(c, a, k);
}

fn header(c: *ui.Context, a: *App, k: theme.Colors) void {
    const r = ui.div(c).row().wFull().gap(24);
    defer r.end();
    {
        const left = ui.div(c).column().wFull();
        defer left.end();
        set.header(c, k, "Keyboard shortcuts", null);
        set.subtitle(c, k, "Click a binding, then press the key combination you want to use. Changes apply immediately and stay on this device.", true);
    }
    const changed = a.settings.keymapChanged() or a.settings.get(.escape_stops_active_agent) or !sendsOnEnter(a) or queue_mod.followUpBehavior(a) != queue_mod.defaultFollowUp(a);
    const live = changed and a.view.recording == null;
    var b = ui.div(c).row().px(10).py(6).gap(6).itemsCenter().rounded(8);
    if (live) b = b.hover(k.ink(0.04)) else b = b.opacity(0.35);
    defer b.end();
    const hot = live and b.hovered();
    icons.icon(c, .restart, 14, if (hot) k.text else k.muted, 0);
    ui.text(c, "Restore defaults", set.st(c, 12, .{ .color = if (hot) k.text else k.muted }));
    if (live and b.clicked()) {
        a.settings.resetKeymap();
        a.settings.set(.escape_stops_active_agent, false);
        a.settings.setText("composerSendBehavior", "enter");
        a.settings.clearText("followUpBehavior");
        a.view.shortcut_notice.clearRetainingCapacity();
    }
}

pub fn sendsOnEnter(a: *const App) bool {
    const v = a.settings.text("composerSendBehavior") orelse return true;
    return !std.mem.eql(u8, v, "mod-enter");
}

/// A card holding one tall row: a title, a quiet line, and a control.
fn tallRow(c: *ui.Context, k: theme.Colors, title: []const u8, copy: []const u8, trailing: f32) MinRow {
    // `card_row` (14 above and below) with `min_h(84)` on its box.
    const r = minRow(c, 84 - 28, 20, 14, 14);
    {
        const w = ui.div(c).column().w(@max(set.inner_w - 2 - 40 - 14 - trailing, 80));
        defer w.end();
        ui.text(c, title, set.st(c, 13, .{ .weight = .medium, .color = k.text }));
        set.space(c, 4);
        const d = ui.div(c).column().w(@min(430, set.inner_w - 2 - 40 - 14 - trailing));
        defer d.end();
        ui.text(c, copy, .{ .size = 11.5, .line_height = 17, .wrap = true, .color = k.muted.alpha(0.65) });
    }
    return r;
}

fn sendCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    set.space(c, 32 - 24);
    const cd = set.card(c, k);
    defer cd.end();
    var mod_buf: [64]u8 = undefined;
    var shift_buf: [64]u8 = undefined;
    const mod_enter = c.print("{s}", .{shortcuts.platformBadge(&mod_buf, "mod-enter")});
    const copy = c.print("Choose whether Enter sends immediately or starts a new paragraph. {s} always submits; with an empty composer it sends the most recently queued message. {s} always inserts a line break.", .{ mod_enter, shortcuts.platformBadge(&shift_buf, "shift-enter") });
    const r = tallRow(c, k, "Send messages with", copy, 170);
    defer r.end();
    ui.spacer(c);
    const on_enter = sendsOnEnter(a);
    const ctl = ui.div(c).row().gap(10).itemsCenter();
    defer ctl.end();
    if (!on_enter) {
        const reset = @import("view_tooltip.zig").on(ui.div(c).row().size(26, 26).center().rounded(7).hover(k.ink(0.04)), k, .{ .text = "Restore default" });
        defer reset.end();
        icons.icon(c, .restart, 13, k.muted, 0);
        if (reset.clicked()) a.settings.setText("composerSendBehavior", "enter");
    }
    const track = ui.div(c).row().p(2).rounded(9).bg(k.ink(0.04));
    defer track.end();
    const choices = [_]struct { label: []const u8, value: []const u8, on_enter: bool }{
        .{ .label = "Enter", .value = "enter", .on_enter = true },
        .{ .label = mod_enter, .value = "mod-enter", .on_enter = false },
    };
    for (choices) |opt| {
        const selected = on_enter == opt.on_enter;
        var seg = ui.div(c).row().minW(72).px(12).py(6).rounded(7).justifyCenter();
        // The selected one's border is outside, as GPUI's: a point larger.
        seg = if (selected) seg.bg(k.background).border(k.border.alpha(0.8)).borderW(1).p(1).px(13).py(7) else seg;
        defer seg.end();
        const hot = seg.hovered();
        ui.text(c, opt.label, .{ .size = 12, .line_height = 12 * 1.618, .mono = true, .color = if (selected or hot) k.text else k.muted });
        if (!selected and seg.clicked()) a.settings.setText("composerSendBehavior", opt.value);
    }
}

const queue_mod = @import("app_queue.zig");

/// "Messages while the agent is working": Queue | Steer, 12 under the send
/// card (`follow_up_behavior_row`).
fn followUpCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    // `mt(12)` in place of the section card's own 24.
    set.space(c, 12);
    const cd = set.cardBox(c, k);
    defer cd.end();
    const copy = c.print("Queue waits until the current turn finishes. Steer adds your message to the current turn (default for Codex and GPT-6.0+ models). {s}", .{queue_mod.followUpHint(sendsOnEnter(a), @import("builtin").os.tag == .macos)});
    const r = tallRow(c, k, "Messages while the agent is working", copy, 170);
    defer r.end();
    ui.spacer(c);
    const now = queue_mod.followUpBehavior(a);
    const track = ui.div(c).row().p(2).rounded(9).bg(k.ink(0.04));
    defer track.end();
    inline for (.{ .{ "Queue", queue_mod.FollowUp.queue }, .{ "Steer", queue_mod.FollowUp.steer } }) |opt| {
        const selected = now == opt[1];
        var seg = ui.div(c).row().minW(72).px(12).py(6).rounded(7).justifyCenter();
        seg = if (selected) seg.bg(k.background).border(k.border.alpha(0.8)).borderW(1).p(1).px(13).py(7) else seg;
        defer seg.end();
        const hot = seg.hovered();
        ui.text(c, opt[0], .{ .size = 12, .line_height = 12 * 1.618, .mono = true, .color = if (selected or hot) k.text else k.muted });
        if (!selected and seg.clicked()) a.settings.setText("followUpBehavior", @tagName(opt[1]));
    }
}

fn group(c: *ui.Context, a: *App, k: theme.Colors, comptime g: shortcuts.Group) void {
    const box = ui.div(c).column().wFull().gap(8);
    defer box.end();
    set.fieldLabel(c, k, g.label());
    const cd = set.cardBox(c, k).clip();
    defer cd.end();
    var first_row = true;
    for (shortcuts.all, 0..) |sc, ix| if (sc.group == g) {
        ui.key(c, c.print("sc-{d}", .{ix}));
        if (!first_row) _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
        row(c, a, k, sc, ix, first_row);
        first_row = false;
    };
}

fn row(c: *ui.Context, a: *App, k: theme.Colors, sc: shortcuts.Shortcut, ix: usize, first: bool) void {
    // GPUI's separator is the row's top border, inside its 72.
    const r = minRow(c, if (first) 72 else 71, 20, 0, 20);
    defer r.end();
    const combo = a.settings.combo(sc);
    const recording_this = a.view.recording == ix;
    const refused = a.view.recording == null and a.view.shortcut_notice_row == ix and a.view.shortcut_notice.items.len > 0;
    {
        const words_w = @max(set.inner_w - 2 - 40 - 20 - 96 - 70, 80);
        const w = ui.div(c).column().w(words_w);
        defer w.end();
        ui.text(c, sc.title, set.st(c, 13, .{ .weight = .medium, .color = k.text }));
        set.space(c, 2);
        // How to back out, or why the keys were refused, stands where the
        // description was and keeps its height, so no row moves.
        const line = set.st(c, 12, .{ .wrap = true, .color = if (refused) k.danger_muted else k.muted });
        const box = ui.div(c).column().wFull();
        defer box.end();
        if (recording_this or refused) {
            const lines: f32 = @floatFromInt(c.text.wrap(sc.description, line, words_w).len);
            c.node(box.index).style.min_height = lines * line.line_height;
        }
        ui.text(c, if (recording_this) "Press Escape to cancel." else if (refused) a.view.shortcut_notice.items else sc.description, line);
    }
    ui.spacer(c);
    if (!recording_this and !std.mem.eql(u8, combo, sc.default)) {
        const reset = ui.div(c).row().itemsCenter();
        defer reset.end();
        strut(c, 24);
        const hot = reset.hovered();
        ui.text(c, "Reset", set.st(c, 11, .{ .color = if (hot) k.text else k.muted.alpha(0.7) }));
        if (reset.clicked()) {
            a.settings.setCombo(sc, null);
            a.view.shortcut_notice.clearRetainingCapacity();
        }
    }
    var chip = ui.div(c).row().minW(96).px(13).py(7).rounded(8).justifyCenter().borderW(1);
    chip = if (recording_this) chip.bg(k.text).border(k.text.alpha(0.3)) else chip.bg(k.background).border(k.border).hover(k.ink(0.03));
    defer chip.end();
    var buf: [64]u8 = undefined;
    const unset = combo.len == 0;
    const label = if (recording_this) "Press keys…" else if (unset) "None" else c.print("{s}", .{shortcuts.platformBadge(&buf, combo)});
    ui.text(c, label, .{ .size = 12, .line_height = 12 * 1.618, .mono = true, .color = if (recording_this) k.on_solid else if (unset) k.muted else k.text });
    c.addA11y(chip.index, .button, c.print("Keys for {s}", .{sc.title}), label, recording_this, true);
    if (chip.clicked()) {
        a.view.recording = if (recording_this) null else ix;
        a.view.shortcut_notice.clearRetainingCapacity();
    }
}

fn fixedGroup(c: *ui.Context, k: theme.Colors) void {
    const box = ui.div(c).column().wFull().gap(8);
    defer box.end();
    set.fieldLabel(c, k, shortcuts.fixed_label);
    const cd = set.cardBox(c, k).clip();
    defer cd.end();
    for (shortcuts.fixed, 0..) |f, i| {
        if (i > 0) _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
        const r = minRow(c, if (i == 0) 48 else 47, 20, 0, 20);
        defer r.end();
        ui.text(c, f.title, set.st(c, 13, .{ .color = k.text }));
        ui.spacer(c);
        var buf: [64]u8 = undefined;
        const keys = c.print("{s}", .{if (f.chord) |chord| shortcuts.chordBadge(&buf, chord) else shortcuts.platformBadge(&buf, f.combo)});
        ui.text(c, keys, .{ .size = 12, .line_height = 12 * 1.618, .mono = true, .color = k.muted });
    }
}

fn escapeCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const cd = set.card(c, k);
    defer cd.end();
    const r = tallRow(c, k, "Stop active agent with Escape", "When no dialog, menu, picker, or terminal handles Escape, stop the agent in the active session.", 40);
    defer r.end();
    ui.spacer(c);
    if (set.toggle(c, k, a.settings.get(.escape_stops_active_agent), true)) a.settings.toggle(.escape_stops_active_agent);
}

/// A strut with no width: its row is at least `h` tall. Only in rows
/// without a gap, or the gap would push what follows along.
fn strut(c: *ui.Context, h: f32) void {
    _ = c.leaf(.{ .width = .{ .px = 0 }, .height = .{ .px = h } }, .none, null);
}

/// A row at least `h` tall (`min_h`), its children `gap` apart: a strut
/// beside an inner row that takes the rest.
const MinRow = struct {
    outer: ui.Div,
    inner: ui.Div,
    fn end(m: MinRow) void {
        m.inner.end();
        m.outer.end();
    }
};

fn minRow(c: *ui.Context, h: f32, px: f32, py: f32, gap: f32) MinRow {
    const outer = ui.div(c).row().wFull().px(px).py(py).itemsCenter();
    strut(c, h);
    return .{ .outer = outer, .inner = ui.div(c).row().grow().w(0).gap(gap).itemsCenter() };
}

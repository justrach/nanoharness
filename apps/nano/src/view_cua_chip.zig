//! Computer Use in the focused composer dock. Share the permission summary
//! with Settings. Holding input does not mean an agent is performing a call.
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const behavior = @import("control_behavior.zig");
const Host = @import("cua_host.zig").Host;
const App = @import("app.zig").App;
const std = @import("std");

pub const turn_description = "The next turn that uses input can take multiple actions across apps. It can start in any Graff chat.";

/// The starter and its example must refer to the same Mac as the controls.
pub fn localGraffDraft(a: *const App) bool {
    if (@import("builtin").os.tag != .macos or a.selected != null or a.new_chat_mode) return false;
    if (!std.mem.eql(u8, a.new_harness, "graff")) return false;
    const local = a.device_id orelse return false;
    return std.mem.eql(u8, a.draftDevice() orelse return false, local);
}

/// The model picker can already be targeting a different chat or computer.
/// Use the selected session for both the sidebar and the composer.
pub fn localGraffSession(a: *const App) bool {
    if (@import("builtin").os.tag != .macos) return false;
    const chat = a.findChat(a.selected orelse return false) orelse return false;
    if (chat.chat_mode or !std.mem.eql(u8, chat.harness orelse return false, "graff")) return false;
    return std.mem.eql(u8, chat.device_id orelse return false, a.device_id orelse return false);
}

/// When the sidebar is tucked away, keep one route to Settings in the
/// conversation. The live status and Stop control always take precedence.
fn needsCanvasShortcut(a: *const App) bool {
    return !a.cua.isChipVisible() and a.view.sidebar_width <= 0 and
        !@import("view_fullscreen_chrome.zig").leftPeekCovers(a);
}

pub fn showDraftStarter(a: *const App) bool {
    return needsCanvasShortcut(a) and localGraffDraft(a);
}

/// The draft starter disappears after the first send.
pub fn sessionShortcut(a: *const App, width: f32) ?Shortcut {
    if (!needsCanvasShortcut(a) or !localGraffSession(a)) return null;
    // Leave room for the model, follow-up mode and context in a split pane.
    if (width < 256) return null;
    return .{ .labeled = width >= 520 };
}

pub const Shortcut = struct {
    labeled: bool,
    const label = "Computer Use";

    pub fn width(self: Shortcut, c: *ui.Context) f32 {
        if (!self.labeled) return 32;
        return 2 * 8 + 14 + 6 + @ceil(c.text.width(label, .{ .size = 12 }));
    }

    pub fn draw(self: Shortcut, c: *ui.Context, a: *App, k: theme.Colors) void {
        ui.key(c, "cua-session-settings");
        const target = kit.pressFeedback(@import("view_tooltip.zig").on(
            ui.div(c).row().size(self.width(c), 32).gap(6).center().rounded(6).hover(k.hover).control(),
            k,
            .{ .text = "Computer Use · Review permissions for clicking and typing" },
        ));
        defer target.end();
        const ink = if (target.hovered()) k.text else k.muted;
        @import("icons.zig").icon(c, .monitor, 14, ink, 0);
        if (self.labeled) ui.text(c, label, kit.style(c, 12, 18, .{ .color = ink }));
        if (behavior.activate(c, target, k, label, true, false)) @import("view_settings.zig").openComputerUse(a);
    }
};

pub const Status = enum {
    stopped,
    busy,
    input,
    armed,
    viewing,

    pub fn label(s: Status) []const u8 {
        return switch (s) {
            .stopped => "Stopped",
            .busy => "In use",
            .input => "Input on",
            .armed => "Input armed",
            .viewing => "Looking only",
        };
    }

    pub fn color(s: Status, k: theme.Colors) ui.Color {
        return switch (s) {
            .stopped => k.danger,
            .busy, .input => k.success_muted,
            .armed => k.accent,
            .viewing => k.muted,
        };
    }
};

pub fn status(h: *const Host) Status {
    const p = h.hub.policy;
    const grants = &h.hub.turn_input_grants;
    if (p.stopped) return .stopped;
    if (h.hub.pending > 0) return .busy;
    if (p.allow_input or grants.connections.count() > 0) return .input;
    return if (grants.armed) .armed else .viewing;
}

pub fn resumeDescription(h: *const Host) []const u8 {
    const p = h.hub.policy;
    return if (p.allow_input and p.allow_whole_screen)
        "Resume restores input for other MCP clients and whole-screen access."
    else if (p.allow_input)
        "Resume restores input for other MCP clients."
    else if (p.allow_whole_screen)
        "Resume lets agents view the whole screen. Input stays off."
    else
        "Resume lets agents view apps again. Input stays off.";
}

const stop_width = 48;
const label_pad = 8;
const dot_space = 12;

pub const Chip = struct {
    label: []const u8,
    full_label: []const u8,
    color: ui.Color,
    stopped: bool,
    width: f32,

    pub fn draw(chip: Chip, c: *ui.Context, a: *App, k: theme.Colors) void {
        ui.key(c, "cua-workspace-chip");
        const row = ui.div(c).row().w(chip.width).h(32).itemsCenter();
        defer row.end();
        const label_w = chip.width - @as(f32, if (chip.stopped) 0 else stop_width);
        if (label_w >= 32) {
            ui.key(c, "cua-chip-status");
            const hint = c.print("{s} · Open settings", .{chip.full_label});
            const target = @import("view_tooltip.zig").on(ui.div(c).row().size(label_w, 32).center().rounded(6).hover(k.hover).control(), k, .{ .text = hint });
            defer target.end();
            const badge = ui.div(c).row().size(label_w, 22).px(label_pad).gap(6).itemsCenter().rounded(6).bg(chip.color.alpha(0.10));
            defer badge.end();
            kit.dot(c, 6, chip.color);
            kit.ellipsisText(c, chip.label, style(c, k), label_w - 2 * label_pad - dot_space);
            if (behavior.activate(c, target, k, hint, true, false)) {
                @import("view_settings.zig").openComputerUse(a);
            }
        }
        if (chip.stopped) return;
        ui.key(c, "cua-chip-stop");
        const stop = kit.pressFeedback(ui.div(c).row().size(stop_width, 32).center().rounded(6).hover(k.danger.alpha(0.12)).control());
        defer stop.end();
        const button = ui.div(c).row().size(42, 22).center().rounded(6).bg(k.danger.alpha(0.12));
        defer button.end();
        ui.text(c, "Stop", kit.style(c, 11, 16, .{ .weight = .medium, .color = k.danger_muted }));
        if (behavior.activate(c, stop, k, "Stop Computer Use", true, false)) {
            a.cua.setStopped(true);
            a.redraw();
        }
    }
};

fn style(c: *ui.Context, k: theme.Colors) ui.TextStyle {
    return kit.style(c, 11, 16, .{ .weight = .medium, .color = k.text });
}

pub fn measure(c: *ui.Context, a: *const App, k: theme.Colors, w: f32) ?Chip {
    if (!a.cua.isChipVisible()) return null;
    const s = status(&a.cua);
    const whole = a.cua.hub.policy.allow_whole_screen and s != .stopped;
    const summary = if (whole) c.print("{s} · Whole screen", .{s.label()}) else s.label();
    const full = c.print("Computer Use · {s}", .{summary});
    const chrome = 2 * label_pad + dot_space + @as(f32, if (s == .stopped) 0 else stop_width);
    const st = style(c, k);
    // Drop the prefix before cutting off an access warning in a split pane.
    const label = if (c.text.width(full, st) <= w - chrome) full else if (whole and c.text.width(summary, st) > w - chrome) "Whole screen" else summary;
    const needed = @ceil(c.text.width(label, st)) + chrome;
    return .{
        .label = label,
        .full_label = full,
        .color = if (whole) k.warning else s.color(k),
        .stopped = s == .stopped,
        .width = @min(w, needed),
    };
}

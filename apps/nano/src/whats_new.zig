//! Offline, opt-in desktop guide. The marker belongs to the guide, not the
//! installed build, so a patch release doesn't resurface the same invitation.
const std = @import("std");
const ui = @import("nanoui").ui;
const Colors = @import("theme.zig").Colors;
const App = @import("app.zig").App;
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");

const release = "0.2.308";
const marker = "whatsNewSeen";

pub fn shouldShow(seen: ?[]const u8, onboarding: bool) bool {
    return !onboarding and !std.mem.eql(u8, seen orelse "", release);
}

fn retire(a: *App) void {
    if (shouldShow(a.settings.text(marker), false)) a.settings.setText(marker, release);
    a.redraw();
}

pub fn open(c: *ui.Context, a: *App) void {
    @import("view.zig").closeTransientPopovers(a);
    a.view.whats_new_open = true;
    a.view.focus_composer = false;
    c.focus = 0;
    retire(a);
}

fn close(a: *App) void {
    a.view.whats_new_open = false;
    a.view.whats_new_focus = .{};
    a.view.focus_composer = true;
    a.redraw();
}

pub fn keys(c: *ui.Context, a: *App) bool {
    if (!a.view.whats_new_open) return false;
    a.view.focus_composer = false;
    a.view.whats_new_focus.keys(c);
    if (c.shortcut(.{ .key = ui.Shortcut.escape })) close(a);
    return true;
}

pub fn invite(c: *ui.Context, a: *App, k: Colors) void {
    if (!shouldShow(a.settings.text(marker), a.view.setup != null)) return;
    // Leave the account button and its menu anchor in place while the menu
    // presents the same action.
    if (a.view.account_menu) {
        ui.div(c).h(36).end();
        return;
    }
    ui.key(c, "guide-invitation");
    const row = ui.div(c).row().itemsCenter().wFull().h(36).px(8);
    defer row.end();
    {
        const button = ui.div(c).row().itemsCenter().h(32).grow().w(0).px(8).gap(9).rounded(7).hover(k.hover).control();
        defer button.end();
        icons.icon(c, .@"split-columns", 15, k.accent, 0);
        ui.text(c, "What's New", .{ .size = 13, .weight = .medium, .color = k.text });
        if (@import("control_behavior.zig").activate(c, button, k, "What's New", true, false)) open(c, a);
    }
    if (kit.iconButton(c, k, .close, .{ .size = 32, .icon = 12, .label = "Dismiss What's New" })) retire(a);
}

pub fn overlay(c: *ui.Context, a: *App, k: Colors) void {
    if (!a.view.whats_new_open) return;
    ui.key(c, "whats-new");
    const scrim = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(8).bg(.{ .a = if (k.dark) 0.4 else 0.28 }).center();
    defer scrim.end();
    const reveal = ui.motion.springFrame(c, .fast, .{
        .initial = .{ .opacity = 0, .y = 5 },
        .target = .{ .opacity = 1, .y = 0 },
    });
    const w = @min(536, @max(0, c.size.w - 32));
    const sheet = kit.shadowLg(ui.div(c).column().w(w).rounded(16).bg(k.overlay).border(k.border).borderW(1)).motion(reveal);
    defer sheet.end();
    _ = sheet.interaction();
    if (scrim.clicked() and !sheet.hovered()) return close(a);
    {
        const header = ui.div(c).row().wFull().h(56).pl(24).pr(12).gap(10).itemsCenter();
        defer header.end();
        ui.text(c, "What's New", .{ .size = 15, .weight = .semibold, .color = k.text });
        ui.text(c, release, .{ .size = 12, .color = k.muted });
        ui.spacer(c);
        const focus = &a.view.whats_new_focus;
        focus.begin(c);
        const button = @import("view_tooltip.zig").on(ui.div(c).size(32, 32).center().rounded(6).hover(k.hover), k, .{ .text = "Close What's New" }).control();
        defer button.end();
        focus.adopt(c, c.node(button.index).id);
        icons.icon(c, .close, 15, k.muted, 0);
        if (@import("control_behavior.zig").activate(c, button, k, "Close What's New", true, false)) close(a);
    }
    const scroll = ui.div(c).column().wFull().maxH(@max(0, c.size.h - 96)).scrollY();
    defer scroll.end();
    const body = ui.div(c).column().wFull().px(if (w < 400) 16 else 24).pb(24).gap(16);
    defer body.end();
    if (w >= 390) {
        const examples = ui.div(c).row().wFull().gap(8);
        defer examples.end();
        poster(c, false);
        poster(c, true);
    }
    {
        const intro = ui.div(c).column().wFull().gap(9);
        defer intro.end();
        ui.text(c, "Compare models side by side", .{ .size = 21, .line_height = 27, .weight = .semibold, .color = k.text, .wrap = true });
        step(c, k, "1", "Start a chat in a Git project and choose New worktree.");
        step(c, k, "2", "Click the model name to open the full picker. Shift-click two to four models or press Shift-Return on each.");
        step(c, k, "3", "Choose Compare, check the run count, then send your prompt once.");
        ui.text(c, "Each model gets its own chat and worktree. Runs are billed separately.", .{ .size = 12, .line_height = 18, .color = k.muted, .wrap = true });
    }
    kit.hairline(c, k);
    feature(c, k, .@"git-branch", "Continue with another agent", "Right-click a local chat and choose Continue with… to edit the context before sending it.");
    feature(c, k, .tag, "Trace a Graff request", "Expand a row in Usage → Requests. Look under the time for the app version and agent that started Graff on tagged calls.");
    feature(c, k, .@"pull-request", "Watch a pull request", "Choose Watch PR in the linked chat. If you confirm, failed checks, reviews or conflicts can trigger a follow-up that uses credits.");
}

// One brief, two treatments. Keep the example distinct from the live controls.
fn poster(c: *ui.Context, alternate: bool) void {
    const ink = ui.Color.hex(if (alternate) 0xffecab else 0xac361d);
    const paper = ui.Color.hex(if (alternate) 0x20483d else 0xffe4bf);
    const sample = ui.div(c).row().grow().w(0).h(100).px(14).gap(10).itemsCenter().rounded(9).clip().bg(paper);
    defer sample.end();
    if (alternate) ui.spacer(c);
    if (!alternate) ui.text(c, "07", .{ .size = 62, .weight = .bold, .color = ink });
    {
        const title = ui.div(c).column().gap(2);
        defer title.end();
        ui.text(c, if (alternate) "Sunday" else "SUNDAY", .{ .size = if (alternate) 21 else 12, .weight = .bold, .color = ink });
        ui.text(c, if (alternate) "Market" else "MARKET", .{ .size = if (alternate) 21 else 12, .weight = .bold, .color = ink });
    }
    if (alternate) {
        const date = ui.div(c).size(56, 56).roundedFull().bg(ink).center();
        defer date.end();
        ui.text(c, "07", .{ .size = 24, .weight = .bold, .color = paper });
    }
}

fn step(c: *ui.Context, k: Colors, n: []const u8, description: []const u8) void {
    const row = ui.div(c).row().wFull().gap(10);
    defer row.end();
    ui.text(c, n, .{ .size = 13, .weight = .semibold, .line_height = 20, .color = k.accent });
    const label = ui.div(c).column().w(0).grow();
    defer label.end();
    ui.text(c, description, .{ .size = 14, .line_height = 20, .color = k.text, .wrap = true });
}

fn feature(c: *ui.Context, k: Colors, icon: icons.Name, title: []const u8, description: []const u8) void {
    const row = ui.div(c).row().wFull().gap(12);
    defer row.end();
    icons.icon(c, icon, 17, k.muted, 0);
    const label = ui.div(c).column().w(0).grow().gap(3);
    defer label.end();
    ui.text(c, title, .{ .size = 14, .line_height = 19, .weight = .semibold, .color = k.text, .wrap = true });
    ui.text(c, description, .{ .size = 13, .line_height = 19, .color = k.muted, .wrap = true });
}

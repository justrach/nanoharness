//! Settings › Agents › Computer Use card (`DESIGN.md` semantic `theme.Colors`,
//! 12px card radius, 6px small controls, hairline borders, matching
//! `view_settings_agents_cards.zig`'s exact rhythm).
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const page = @import("view_settings_agents.zig");
const policy = @import("cua/policy.zig");
const chip = @import("view_cua_chip.zig");
const connection = @import("cua_connection.zig");
const cua_host = @import("cua_host.zig");
const App = @import("app.zig").App;

const ignored_click_msg = "That click came from a program, so it was ignored. Only your own mouse or trackpad turns things on.";
const turn_label = @import("settings_catalog.zig").computer_use_turn_label;
const turn_hint = "Turn on “" ++ turn_label ++ "” below for one Graff turn.";
// Graff can resolve this qualified name before the server's schemas load.
const example = "Is Calculator running on my Mac? Check once with Computer Use (mcp__nanocua__list_apps). If it’s unavailable, tell me. Don’t open or change anything.";

pub fn card(c: *ui.Context, a: *App, k: theme.Colors) void {
    const h = &a.cua;
    const now = h.now();
    if (h.pollPermsIfNeeded(now)) |delay| c.frameIn(delay);

    const p = h.hub.policy;
    const grants = &h.hub.turn_input_grants;
    const active_turns = grants.connections.count();

    const cd = page.card(c, k, if (a.view.agents.computer_use == .normal) 20 else 0);
    defer cd.end();
    const in = ui.div(c).column().wFull().p(16);
    defer in.end();
    // The window gutters are outside the settings column. Use the actual
    // inset width when measuring wrapped labels and adjacent actions.
    c.node(in.index).layout_dependent = true;
    const w = if (c.rects.get(c.node(in.index).id)) |r| @max(0, r.w - 32) else page.cardInner();
    const state = chip.status(h);
    const show_whole = p.allow_whole_screen and !p.stopped;
    const compact = w < (if (show_whole) @as(f32, 380) else 288);

    const can_test = builtin.os.tag == .macos and !p.stopped and h.listenError() == null;
    const inline_test = w >= (if (show_whole) @as(f32, 522) else 432);
    if (connection.tick(a, now)) |delay| c.frameIn(delay);

    // Keep Stop in the same place even when the check wraps below the title.
    {
        const hdr = ui.div(c).row().wFull().gap(10).itemsCenter();
        defer hdr.end();
        {
            const top = ui.div(c).row().gap(8).itemsCenter();
            defer top.end();
            ui.text(c, "Computer Use", set.st(c, 13, .{ .weight = .semibold, .color = k.text }));
            if (!compact) statusPills(c, k, state, show_whole);
        }
        ui.spacer(c);
        if (can_test and inline_test) testButton(c, a, k);
        if (p.stopped) {
            ui.key(c, "cua-header-resume");
            const resume_button = primaryButton(c, k, "Resume");
            defer resume_button.end();
            if (resume_button.clicked()) {
                h.fromPanel(.@"resume", true);
                a.redraw();
            }
        } else {
            ui.key(c, "cua-header-stop");
            if (dangerButton(c, k, "Stop")) {
                h.setStopped(true);
                a.redraw();
            }
        }
    }
    if (compact) {
        const badges = ui.div(c).row().gap(8).pt(4).itemsCenter();
        defer badges.end();
        statusPills(c, k, state, show_whole);
    }
    if (can_test) {
        if (!inline_test) {
            set.space(c, 6);
            testButton(c, a, k);
        }
        if (h.connection.phase.message()) |msg| {
            set.space(c, 6);
            const text = ui.div(c).column().w(w);
            defer text.end();
            const color = switch (h.connection.phase) {
                .ready => k.success_muted,
                .discovering, .connecting => k.muted,
                else => k.danger_muted,
            };
            ui.text(c, msg, set.st(c, 12, .{ .wrap = true, .color = color }));
            if (h.connection.phase == .ready) {
                const next = if (!h.perms.accessibility)
                    "Turn on Accessibility below to read controls, click or type."
                else if (!grants.armed and active_turns == 0)
                    turn_hint
                else
                    "Input is enabled. You can stop it at any time.";
                ui.text(c, next, set.st(c, 12, .{ .wrap = true, .color = k.text }));
            }
        }
    }
    if (p.stopped) {
        page.subtitleIn(c, k, chip.resumeDescription(h), w);
    } else if (chip.localGraffDraft(a) and !h.isChipVisible() and h.listenError() == null and
        a.composer.text().len == 0 and @import("app_attachments.zig").count(a) == 0)
    {
        exampleRow(c, a, k, w);
    } else {
        page.subtitleIn(c, k, "Choose what agents can see and do on this Mac.", w);
    }

    // Non-hardware click warning banner.
    if (now < h.ignored_until) {
        c.frameIn(@floatCast(h.ignored_until - now));
        set.space(c, 10);
        const warn = ui.div(c).row().wFull().px(12).py(8).rounded(8)
            .bg(k.danger.alpha(0.08)).border(k.danger.alpha(0.25)).borderW(1);
        defer warn.end();
        ui.text(c, ignored_click_msg, set.st(c, 12, .{ .wrap = true, .color = k.danger_muted }));
    }

    // Keep Accessibility and the one-turn Graff action together. Screenshot
    // permission is optional and belongs below these two setup steps.
    const mac_permissions = builtin.os.tag == .macos or h.read_perms != null;
    if (mac_permissions) {
        set.space(c, 12);
        const box = ui.div(c).column().wFull().p(12).gap(10).rounded(10)
            .bg(k.ink(0.03)).border(k.border).borderW(1);
        defer box.end();
        const inner_w = @max(w - 26, 120);
        const needs_turn = !p.stopped and !grants.armed and active_turns == 0;
        const accessibility_desc = if (h.perms.accessibility and needs_turn and !(can_test and h.connection.phase == .ready))
            turn_hint
        else if (h.perms.accessibility)
            "Read controls and text that apps share."
        else if (h.asked_accessibility)
            "Read controls and text that apps share. Clicking and typing also need input access."
        else if (@import("std").mem.eql(u8, h.accessibility_pane, "Accessibility"))
            c.print("Turn on {s} in System Settings to read controls and text that apps share.", .{h.permission_app})
        else
            c.print("Turn on {s} under {s} to read controls and text that apps share.", .{ h.permission_app, h.accessibility_pane });
        permissionRow(c, a, k, inner_w, "Accessibility", accessibility_desc, h.perms.accessibility, .accessibility);
        if (h.asked_accessibility and !h.perms.accessibility) {
            const stacked = inner_w < 370;
            const guide = if (stacked) ui.div(c).column().itemsStart() else ui.div(c).row().itemsCenter();
            _ = guide.wFull().gap(8);
            defer guide.end();
            const label = "Show in Finder";
            const width = if (stacked or h.reveal_app == null) inner_w else inner_w - @ceil(page.actionW(c, label)) - 16;
            permissionHint(c, k, width, c.print("Turn on {s} under {s}. If it’s missing, drag this app from Finder into the list.", .{ h.permission_app, h.accessibility_pane }));
            if (h.reveal_app) |reveal| {
                if (!stacked) ui.spacer(c);
                ui.key(c, "cua-reveal-harness");
                const b = kit.pressFeedback(ui.div(c).row().px(10).h(32).rounded(6)
                    .border(k.border).borderW(1).hover(k.hover).itemsCenter().control());
                defer b.end();
                ui.text(c, label, set.st(c, 12, .{ .weight = .medium, .color = k.text }));
                if (@import("control_behavior.zig").activate(c, b, k, label, true, false)) reveal();
            }
        }
    }

    set.space(c, 12);
    {
        const controls = ui.div(c).column().wFull().gap(8);
        defer controls.end();

        if (active_turns > 0) {
            const count = c.print("Input allowed for {d} Graff turn{s}{s}", .{
                active_turns, if (active_turns == 1) "" else "s", if (grants.armed) " and the next turn" else "",
            });
            const revoke = "Revoke Graff input";
            const another = "Allow input for another turn";
            var title = set.st(c, 13, .{ .weight = .medium, .tabular = true, .color = k.text });
            const buttons_w = @ceil(page.actionW(c, revoke)) + (if (grants.armed) 0 else 8 + @ceil(page.actionW(c, another)));
            const inline_actions = @ceil(c.text.width(count, title)) + 16 + buttons_w <= w;
            title.wrap = !inline_actions;
            const row = if (inline_actions) ui.div(c).row().itemsCenter() else ui.div(c).column();
            _ = row.wFull().gap(8).py(4);
            defer row.end();
            ui.text(c, count, title);
            if (inline_actions) ui.spacer(c);
            const actions = if (buttons_w <= w) ui.div(c).row().gap(8) else ui.div(c).column().gap(8).itemsStart();
            defer actions.end();
            ui.key(c, "cua-revoke-graff-input");
            if (subtleButton(c, k, revoke)) {
                h.setTurnInput(false);
                a.redraw();
            }
            if (!grants.armed) {
                ui.key(c, "cua-arm-another-turn");
                if (subtleButton(c, k, another)) {
                    h.setTurnInput(true);
                    a.redraw();
                }
            }
        } else {
            ui.key(c, "cua-switch-turn-input");
            if (switchRow(
                c,
                k,
                w,
                turn_label,
                if (p.stopped) "Graff input is off. Resume won’t restore it." else chip.turn_description,
                grants.armed,
                !p.stopped,
            )) {
                h.setTurnInput(!grants.armed);
                a.redraw();
            }
        }

        _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);

        ui.text(c, "Optional access", set.st(c, 12, .{ .weight = .semibold, .color = k.muted }));
        if (mac_permissions) {
            permissionRow(c, a, k, w, "Screen Recording", "Only needed for screenshots.", h.perms.screen, .screen);
            if (h.asked_screen and !h.perms.screen) permissionHint(c, k, w, c.print("Turn on {s} under Screen Recording in System Settings, then quit and reopen {s}.", .{ h.permission_app, h.permission_app }));
            _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
        }

        ui.key(c, "cua-switch-other-input");
        const other_desc = if (p.stopped)
            "This setting takes effect when you resume Computer Use."
        else if (p.allow_input and p.actor() != 0)
            "One client has input until it disconnects. Other clients can only view apps."
        else if (p.allow_input)
            "The first external MCP client to act gets input until its connection ends."
        else
            "Let one external client control apps until it disconnects.";
        if (switchRow(c, k, w, "Allow input for other MCP clients", other_desc, p.allow_input, true)) {
            h.fromPanel(.input, !p.allow_input);
            a.redraw();
        }

        _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);

        ui.key(c, "cua-switch-whole-screen");
        if (switchRow(
            c,
            k,
            w,
            "Allow whole screen",
            "Allow screenshots of the entire display. Agents with input can also use your pointer and keyboard.",
            p.allow_whole_screen,
            true,
        )) {
            h.fromPanel(.whole_screen, !p.allow_whole_screen);
            a.redraw();
        }
    }

    // Connection status & global stop shortcut.
    set.space(c, 10);
    {
        const meta = if (compact or h.listenError() != null) ui.div(c).column().wFull().gap(4) else ui.div(c).row().wFull().gap(8).itemsCenter();
        defer meta.end();
        if (h.listenError()) |err| {
            ui.text(c, err, set.st(c, 11.5, .{ .wrap = true, .color = k.danger_muted }));
        } else {
            const n = h.connectedAgents();
            const label = if (n == 0)
                if (p.stopped) "New requests blocked" else "Agents connect when they use a tool."
            else
                c.print("{d} agent{s} connected{s}", .{ n, if (n == 1) "" else "s", if (p.stopped) " · New requests blocked" else "" });
            ui.text(c, label, set.st(c, 12, .{ .wrap = true, .tabular = true, .color = k.muted }));
        }
        if (comptime builtin.os.tag == .macos) {
            if (h.stop_key_registered and !p.stopped) {
                if (!compact and h.listenError() == null) ui.spacer(c);
                ui.text(c, "Stop anytime  ⌃⌥⌘.", set.st(c, 12, .{ .color = k.muted }));
            }
        }
    }

    // Activity log.
    set.space(c, 12);
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
    set.space(c, 12);
    activitySection(c, a, k, w);
}

fn statusPills(c: *ui.Context, k: theme.Colors, state: chip.Status, whole: bool) void {
    const color = state.color(k);
    tintedPill(c, k, state.label(), color, color.alpha(0.12), state != .viewing);
    if (whole) tintedPill(c, k, "Whole screen", k.warning, k.warning.alpha(0.14), false);
}

fn tintedPill(c: *ui.Context, k: theme.Colors, label: []const u8, fg: ui.Color, bg: ui.Color, dot: bool) void {
    const b = ui.div(c).row().px(8).py(2).roundedFull().bg(bg).gap(5).itemsCenter();
    defer b.end();
    if (dot) kit.dot(c, 5, fg);
    ui.text(c, label, set.st(c, 11, .{ .weight = .medium, .color = k.text }));
}

fn exampleRow(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    set.space(c, 10);
    const stack = w < 360;
    const row = if (stack) ui.div(c).column().itemsStart() else ui.div(c).row().itemsCenter();
    _ = row.wFull().gap(if (stack) 8 else 0);
    defer row.end();
    {
        const col = ui.div(c).column().w(if (stack) w else w - @ceil(page.actionW(c, "Use example")) - 16).gap(2);
        defer col.end();
        ui.text(c, "Is Calculator running?", set.st(c, 13, .{ .weight = .medium, .wrap = true, .color = k.text }));
        ui.text(c, "You can edit the question before sending. This check shares your list of open apps with Graff and needs no macOS permissions.", set.st(c, 12, .{ .wrap = true, .color = k.muted }));
    }
    if (!stack) ui.spacer(c);
    ui.key(c, "cua-use-example");
    const button = primaryButton(c, k, "Use example");
    defer button.end();
    if (@import("control_behavior.zig").activate(c, button, k, "Use example", true, false)) {
        a.composer.set(example);
        set.close(a);
    }
}

fn permissionHint(c: *ui.Context, k: theme.Colors, w: f32, text: []const u8) void {
    const note = ui.div(c).column().w(w);
    defer note.end();
    ui.text(c, text, set.st(c, 12, .{ .wrap = true, .color = k.text }));
}

fn permissionRow(
    c: *ui.Context,
    a: *App,
    k: theme.Colors,
    w: f32,
    name: []const u8,
    desc: []const u8,
    granted: bool,
    which: cua_host.Ask,
) void {
    const asked = if (which == .accessibility) a.cua.asked_accessibility else a.cua.asked_screen;
    const label = if (asked) "Open Settings" else "Allow…";
    const reserved = @ceil(page.badgeW(c, "Off") + page.actionW(c, label)) + 28;
    const stack = w < reserved + 128;
    const row = if (stack) ui.div(c).column().wFull().gap(6) else ui.div(c).row().wFull().gap(10).itemsCenter();
    defer row.end();
    {
        const col = ui.div(c).column().w(if (stack) w else w - reserved).gap(1);
        defer col.end();
        ui.text(c, name, set.st(c, 13, .{ .weight = .medium, .color = k.text }));
        ui.text(c, desc, set.st(c, 12, .{ .color = k.muted, .wrap = true }));
    }
    if (!stack) ui.spacer(c);
    const actions = ui.div(c).row().gap(8).itemsCenter();
    defer actions.end();
    if (granted) {
        tintedPill(c, k, "Allowed", k.success_muted, k.success.alpha(0.12), false);
    } else {
        page.badge(c, k, "Off").end();
        ui.key(c, if (which == .accessibility) "cua-perm-allow-accessibility" else "cua-perm-allow-screen");
        if (subtleButton(c, k, label)) {
            a.cua.requestPerm(which);
            a.redraw();
        }
    }
}

fn switchRow(c: *ui.Context, k: theme.Colors, w: f32, label: []const u8, desc: []const u8, on: bool, enabled: bool) bool {
    var row = ui.div(c).row().wFull().py(4).gap(12).itemsCenter().rounded(6);
    if (enabled) row = row.hover(k.ink(0.04)).control();
    defer row.end();
    {
        const col = ui.div(c).column().w(@max(w - 44, 80)).gap(1);
        defer col.end();
        ui.text(c, label, set.st(c, 13, .{ .wrap = true, .weight = .medium, .color = if (enabled) k.text else k.muted }));
        ui.text(c, desc, set.st(c, 12, .{ .wrap = true, .color = k.muted }));
    }
    const track = kit.toggleSwitchTrack(c, k, on);
    if (!enabled) _ = track.opacity(0.45);
    return enabled and row.clicked();
}

fn activitySection(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    const log = &a.cua.hub.log;
    {
        const hdr = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer hdr.end();
        ui.text(c, "Activity", set.st(c, 13, .{ .weight = .medium, .color = k.text }));
        if (log.calls > 0) {
            ui.text(
                c,
                c.print("{d} call{s}, {d} refused", .{ log.calls, if (log.calls == 1) "" else "s", log.denied }),
                set.st(c, 12, .{ .tabular = true, .color = k.muted }),
            );
        }
        ui.spacer(c);
        if (log.len > 0) {
            ui.key(c, "cua-activity-clear");
            if (ghostButton(c, k, "Clear")) {
                log.clear();
                a.redraw();
            }
        }
    }
    set.space(c, 6);
    if (log.len == 0) {
        ui.text(c, "Nothing yet. Every call an agent makes shows here.", set.st(c, 12, .{ .wrap = true, .color = k.muted }));
        return;
    }
    const list = ui.div(c).column().wFull().maxH(220).gap(4).scrollY();
    defer list.end();
    var i: usize = 0;
    while (log.newest(i)) |e| : (i += 1) {
        ui.key(c, c.print("cua-act-{d}", .{e.seq}));
        activityRow(c, k, e, w);
    }
}

fn activityRow(c: *ui.Context, k: theme.Colors, e: *const policy.Entry, w: f32) void {
    const col = ui.div(c).column().wFull().py(4).px(6).gap(2).rounded(6).bg(k.ink(0.025));
    defer col.end();
    {
        const r = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer r.end();
        ui.text(c, @tagName(e.tool), set.st(c, 12, .{ .weight = .medium, .mono = true, .color = k.text }));
        if (e.summary().len > 0) {
            kit.ellipsisText(c, e.summary(), set.st(c, 11.5, .{ .mono = true, .color = k.muted }), @max(w - 220, 80));
        }
        ui.spacer(c);
        if (e.status != .running) {
            ui.text(c, c.print("{d:.0} ms", .{e.ms}), set.st(c, 11, .{ .tabular = true, .color = k.muted }));
        }
        switch (e.status) {
            .running => tintedPill(c, k, "running", k.accent, k.accent.alpha(0.14), false),
            .ok => tintedPill(c, k, "done", k.success_muted, k.success.alpha(0.12), false),
            .failed => tintedPill(c, k, "failed", k.danger_muted, k.danger.alpha(0.12), false),
            .denied => tintedPill(c, k, "refused", k.warning, k.warning.alpha(0.14), false),
        }
    }
    if (e.detail().len > 0 and e.status != .ok) {
        kit.ellipsisText(c, e.detail(), set.st(c, 11, .{ .color = k.muted }), @max(w - 16, 120));
    }
}

fn testButton(c: *ui.Context, a: *App, k: theme.Colors) void {
    const busy = a.cua.connection.busy();
    const label = if (busy) "Testing…" else "Test connection";
    ui.key(c, "cua-test-connection");
    const b = kit.pressFeedback(ui.div(c).row().px(10).h(32).rounded(6)
        .border(k.border).borderW(1).hover(if (busy) k.hover.alpha(0) else k.hover).itemsCenter().control());
    defer b.end();
    ui.text(c, label, set.st(c, 12, .{ .weight = .medium, .color = if (busy) k.muted else k.text }));
    if (@import("control_behavior.zig").activate(c, b, k, label, !busy, false)) connection.start(a);
}

fn primaryButton(c: *ui.Context, k: theme.Colors, label: []const u8) ui.Div {
    const b = kit.pressFeedback(ui.div(c).row().px(10).h(32).rounded(6).bg(k.solid).hover(k.solid.alpha(0.88)).itemsCenter().control());
    ui.text(c, label, set.st(c, 12, .{ .weight = .medium, .color = k.on_solid }));
    return b;
}

fn dangerButton(c: *ui.Context, k: theme.Colors, label: []const u8) bool {
    const b = kit.pressFeedback(ui.div(c).row().px(10).h(32).rounded(6)
        .bg(k.danger.alpha(0.12)).border(k.danger.alpha(0.3)).borderW(1)
        .hover(k.danger.alpha(0.20)).itemsCenter().control());
    defer b.end();
    ui.text(c, label, set.st(c, 12, .{ .weight = .medium, .color = k.danger }));
    return b.clicked();
}

fn subtleButton(c: *ui.Context, k: theme.Colors, label: []const u8) bool {
    const b = kit.pressFeedback(ui.div(c).row().px(10).h(32).rounded(6)
        .border(k.border).borderW(1).hover(k.hover).itemsCenter().control());
    defer b.end();
    ui.text(c, label, set.st(c, 12, .{ .weight = .medium, .color = k.text }));
    return b.clicked();
}

fn ghostButton(c: *ui.Context, k: theme.Colors, label: []const u8) bool {
    const b = kit.pressFeedback(ui.div(c).row().px(8).h(32).rounded(6).hover(k.hover).itemsCenter().control());
    defer b.end();
    ui.text(c, label, set.st(c, 12, .{ .color = if (b.hovered()) k.text else k.muted }));
    return b.clicked();
}

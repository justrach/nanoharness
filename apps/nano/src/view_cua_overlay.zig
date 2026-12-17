//! Inline floating Allow/Deny approval overlay for CUA requests.
//! Enforces the 0.7s arming delay before Allow is active, 60s expiry,
//! 15s deny cooldown, and hardware-click verification.
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const icons = @import("icons.zig");
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const control = @import("cua/control.zig");
const App = @import("app.zig").App;

const ignored_click_msg = "That click came from a program, so it was ignored. Only your own mouse or trackpad turns things on.";

pub fn overlay(c: *ui.Context, a: *App, k: theme.Colors) void {
    const h = &a.cua;
    h.settleGate();
    const r = h.gate.request orelse return;

    const now = h.now();
    const armed = h.gate.armed(now);
    // Wake on the next displayed second, and separately when Allow becomes
    // active. Use the host's deadline so a sleeping window never extends it.
    const remaining = @max(0, r.at + control.lifetime - now);
    const seconds = @ceil(remaining);
    c.frameIn(@floatCast(remaining - seconds + 1));
    if (!armed) c.frameIn(@floatCast(r.at + control.armed_after - now));
    if (now < h.ignored_until) c.frameIn(@floatCast(h.ignored_until - now));

    const card_w: f32 = @min(360, @max(0, c.size.w - 32));
    ui.key(c, "cua-approval-overlay");
    const card_id = c.peekId(null);
    const measured_h: ?f32 = if (c.rects.get(card_id)) |rect| (if (rect.h > 0 and rect.h < 500) rect.h else null) else null;
    if (measured_h == null) c.frameIn(0);
    const card_h: f32 = measured_h orelse 200;
    // Keep both Send and the emergency Stop reachable on every request.
    // The composer anchor is retained when the user moves into Settings.
    const setup = a.view.setup != null;
    const dock = if (setup or a.view.settings_open) null else a.view.composer_anchor;
    const right = if (dock) |d| @min(c.size.w - 16, d.x + d.w) else c.size.w - 16;
    const bottom = if (dock) |d| @min(c.size.h - 16, d.y - 48) else c.size.h - 16;
    const x: f32 = @max(16, right - card_w);
    const y: f32 = @max(16, bottom - card_h);

    const card = @import("view_sidebar_menus.zig").held(kit.shadowLg(
        ui.div(c).fixed().offset(x, y).layer(if (setup) 10 else 6).column().w(card_w).p(16).gap(8)
            .rounded(12).border(k.border).borderW(1).bg(k.composer.alpha(1)),
    ));
    defer card.end();

    const inner_w = card_w - 32;
    {
        const header = ui.div(c).row().wFull().gap(6).itemsCenter();
        defer header.end();
        icons.icon(c, .monitor, 14, k.accent, 0);
        ui.text(c, "Computer Use", kit.style(c, 11, 16, .{ .color = k.muted, .weight = .medium }));
        ui.spacer(c);
        const countdown = c.print("{d}s left", .{@as(u32, @intFromFloat(seconds))});
        ui.text(c, countdown, kit.style(c, 11, 16, .{ .tabular = true, .color = k.muted }));
    }
    {
        const body = ui.div(c).column().w(inner_w).gap(4);
        defer body.end();
        ui.text(c, r.want.question(), set.st(c, 13, .{ .weight = .medium, .wrap = true, .color = k.text }));
        const scope = switch (r.want) {
            .input => @import("view_cua_chip.zig").turn_description,
            .whole_screen => "Agents can capture your entire display. Agents with input access can also use your pointer and keyboard.",
            .@"resume" => @import("view_cua_chip.zig").resumeDescription(h),
        };
        ui.text(c, scope, set.st(c, 12, .{ .wrap = true, .color = k.muted }));
    }
    {
        // A client chooses its own display name, including "this window".
        const sender = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer sender.end();
        const caption = set.st(c, 11, .{ .color = k.muted });
        const external = r.conn != 0;
        const name = c.print("A request from {s}", .{r.from()});
        const room = inner_w - (if (external) @ceil(c.text.width("Unverified", caption)) + 20 else 0);
        if (c.text.width(name, caption) > room) _ = @import("view_tooltip.zig").on(sender, k, .{ .text = name });
        kit.ellipsisText(c, name, caption, room);
        if (external) {
            const badge = ui.div(c).row().px(6).py(1).rounded(6).bg(k.warning.alpha(0.14));
            defer badge.end();
            ui.text(c, "Unverified", set.st(c, 11, .{ .color = k.text }));
        }
    }
    if (now < h.ignored_until) {
        const warn = ui.div(c).column().w(inner_w).px(10).py(7).rounded(6)
            .bg(k.danger.alpha(0.08)).border(k.danger.alpha(0.25)).borderW(1);
        defer warn.end();
        ui.text(c, ignored_click_msg, set.st(c, 11.5, .{ .wrap = true, .color = k.danger_muted }));
    }
    {
        const row = ui.div(c).row().wFull().gap(8).itemsCenter().justifyEnd().pt(4);
        defer row.end();
        ui.key(c, "cua-overlay-deny");
        const deny_btn = kit.pressFeedback(ui.div(c).row().px(14).h(32).rounded(6)
            .border(k.border).borderW(1).hover(k.hover).itemsCenter().control());
        {
            defer deny_btn.end();
            ui.text(c, "Deny", set.st(c, 12, .{ .weight = .medium, .color = k.text }));
        }
        if (@import("control_behavior.zig").activate(c, deny_btn, k, "Deny", true, false)) {
            h.answer(false);
            a.redraw();
        }

        ui.key(c, "cua-overlay-allow");
        var allow_btn = ui.div(c).row().px(14).h(32).rounded(6).bg(k.solid).itemsCenter();
        if (armed) {
            allow_btn = kit.pressFeedback(allow_btn.hover(k.solid.alpha(0.88)).control());
        } else {
            allow_btn = allow_btn.opacity(0.45);
        }
        {
            defer allow_btn.end();
            ui.text(c, "Allow", set.st(c, 12, .{ .weight = .medium, .color = k.on_solid }));
        }
        c.addA11y(allow_btn.index, .button, "Allow", "", false, armed);
        if (armed and allow_btn.clicked()) {
            h.answer(true);
            a.redraw();
        }
    }
}

//! Keep the failure, recovery instructions and actions in a single notice.
//! reauth_recovery.zig supplies the step. Every action belongs to this
//! chat and this specific error row.
const std = @import("std");
const kit = @import("view_kit.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const rows = @import("view_settings_accounts_rows.zig");
const rr = @import("reauth_recovery.zig");
const driver = @import("app_reauth.zig");
const App = @import("app.zig").App;

const Notice = @import("view_notice.zig");

/// One reconnect row.
pub const Row = struct {
    /// The transcript's chat; none for a chat not yet known.
    chat_id: ?[]const u8,
    /// `<entry>#<part>`, as the GPUI row's id.
    row_id: []const u8,
    message: []const u8,
    provider: rr.Provider,
    /// The chat has a message after this error.
    later_activity: bool,
    /// The transcript column's width.
    col: f32,
};

/// `render_reauth`.
pub fn card(c: *ui.Context, a: *App, k: theme.Colors, r: Row) void {
    const outer = ui.div(c).column().wFull().py(4);
    defer outer.end();
    const box = Notice.begin(c, k, r.col, .sign_in);
    defer box.end();
    const chat_id = r.chat_id orelse return historical(c, a, k, r.message);
    const chat = a.findChat(chat_id);
    const host = if (chat) |ch| ch.device_id orelse "" else "";
    const host_name: []const u8 = if (a.device_id != null and std.mem.eql(u8, a.device_id.?, host))
        "this computer"
    else for (a.devices.items) |d| {
        if (std.mem.eql(u8, d.id, host)) break d.name;
    } else "the chat's computer";
    const step = rr.cardStep(&a.reauth.rec, .{ .host = host, .provider = r.provider }, .{ .chat_id = chat_id, .row_id = r.row_id }, r.later_activity, if (chat) |ch| driver.running(a, ch) else false, if (chat) |ch| driver.hasConfig(ch) else false);
    if (step == .earlier) return historical(c, a, k, r.message);

    // One heading follows the sign-in step. Preserve provider details and
    // always copy the original, even when the default prompt is redundant.
    const w = box.width;
    const show_detail = step != .reconnected and !std.mem.eql(u8, r.message, "ChatGPT needs you to sign in again.");
    if (step != .reconnected) {
        const label = switch (step) {
            .offer, .starting => "Reconnect ChatGPT",
            .waiting => "Waiting for approval",
            .failed => "Couldn't reconnect ChatGPT",
            .reconnected, .earlier => unreachable,
        };
        Notice.heading(c, k, &a.view.copy_feedback, label, r.message);
        if (show_detail) Notice.diagnostic(c, k, r.message);
    }
    const body = ui.div(c).column().wFull().pt(if (show_detail) 8 else 0).gap(10);
    defer body.end();
    const act = struct {
        fn go(a_: *App, r_: Row, id: []const u8, x: rr.Action) void {
            driver.action(a_, id, r_.row_id, r_.provider, x);
        }
    }.go;
    const chatgpt = r.provider == .chatgpt_new;
    switch (step) {
        .earlier => unreachable,
        .offer => {
            line(c, k, c.print("Sign in again on {s} to keep going in this chat. Your draft and history stay here. Nothing is sent automatically.", .{host_name}), w);
            if (primary(c, k, if (chatgpt) "Continue with ChatGPT" else "Reconnect ChatGPT")) act(a, r, chat_id, .reconnect);
            note(c, k, w);
        },
        .starting => {
            waitingLine(c, k, c.print("Starting sign-in on {s}\u{2026}", .{host_name}), w);
            if (ghost(c, k, "Cancel")) act(a, r, chat_id, .cancel);
        },
        .waiting => |wt| {
            line(c, k, if (wt.code != null)
                c.print("Open the ChatGPT sign-in page and enter this code. You can approve on any device; the renewed sign-in is saved on {s}.", .{host_name})
            else
                c.print("Finish signing in in the browser on {s}. ChatGPT's sign-in has to complete on that computer.", .{host_name}), w);
            if (wt.code) |code| {
                const b = ui.div(c).row().px(12).py(8).rounded(6).border(k.border).borderW(1).bg(k.background);
                defer b.end();
                ui.text(c, code, kit.style(c, 13, 20, .{ .mono = true, .tabular = true, .weight = .medium, .color = k.text }));
            }
            waitingLine(c, k, wt.message orelse c.print("Waiting for approval on {s}\u{2026}", .{host_name}), w);
            {
                const open_label = "Open the sign-in page";
                const together = buttonWidth(c, open_label) + 8 + buttonWidth(c, "Cancel") <= w;
                const bs = if (together) ui.div(c).row().gap(8) else ui.div(c).column().gap(8);
                defer bs.end();
                if (wt.url.len > 0) if (primary(c, k, open_label)) {
                    _ = nanoui.shell.openUrl(wt.url);
                };
                if (ghost(c, k, "Cancel")) act(a, r, chat_id, .cancel);
            }
            note(c, k, w);
        },
        .failed => |e| {
            wrapped(c, e, kit.style(c, 12, 18, .{ .wrap = true, .color = k.danger_muted }), w);
            if (primary(c, k, if (chatgpt) "Continue with ChatGPT" else "Retry")) act(a, r, chat_id, .retry);
            note(c, k, w);
        },
        .reconnected => |rs| {
            reconnected(c, k, w);
            line(c, k, switch (rs) {
                .ready => c.print("Signed in again on {s}. Nothing was resent: resume when you're ready.", .{host_name}),
                .busy => "A turn is running in this chat. Resume once it finishes.",
                .unavailable => "Send a message to continue: this chat has no saved agent and model to resume with.",
                .sent => c.print("Signed in again on {s}.", .{host_name}),
            }, w);
            if (rs == .ready) if (primary(c, k, "Resume conversation")) act(a, r, chat_id, .@"resume");
        },
    }
}

fn historical(c: *ui.Context, a: *App, k: theme.Colors, message: []const u8) void {
    Notice.heading(c, k, &a.view.copy_feedback, "ChatGPT sign-in required", message);
    Notice.diagnostic(c, k, message);
}

fn reconnected(c: *ui.Context, k: theme.Colors, w: f32) void {
    const h = ui.div(c).row().wFull().gap(8).itemsCenter();
    defer h.end();
    icons.icon(c, .@"openai-mark", 16, k.muted, 0);
    wrapped(c, "ChatGPT reconnected", kit.style(c, 13, 20, .{ .weight = .medium, .wrap = true, .color = k.text }), w - 32 - rows.badgeActiveW(c, "Active"));
    rows.badgeActive(c, k, "Active");
}

fn wrapped(c: *ui.Context, text: []const u8, style: ui.TextStyle, w: f32) void {
    const b = ui.div(c).column().w(@max(0, w));
    defer b.end();
    ui.text(c, text, style);
}

fn line(c: *ui.Context, k: theme.Colors, text: []const u8, w: f32) void {
    wrapped(c, text, kit.style(c, 12, 18, .{ .wrap = true, .color = k.text }), w);
}

fn note(c: *ui.Context, k: theme.Colors, w: f32) void {
    wrapped(c, rr.account_security_note, kit.style(c, 11, 16, .{ .wrap = true, .color = k.muted }), w);
}

fn waitingLine(c: *ui.Context, k: theme.Colors, text: []const u8, w: f32) void {
    const r = ui.div(c).row().gap(8).itemsCenter();
    defer r.end();
    kit.gradientSpinner(c);
    line(c, k, text, w - kit.spinner_w - 8);
}

fn buttonWidth(c: *ui.Context, label: []const u8) f32 {
    return @ceil(c.text.width(label, .{ .size = 12, .weight = .medium })) + 24;
}

pub fn primary(c: *ui.Context, k: theme.Colors, label: []const u8) bool {
    return button(c, k, label, true);
}

fn ghost(c: *ui.Context, k: theme.Colors, label: []const u8) bool {
    return button(c, k, label, false);
}

fn button(c: *ui.Context, k: theme.Colors, label: []const u8, solid: bool) bool {
    // The single-line target is 32 pt tall. Let longer labels wrap in a split.
    var b = ui.div(c).column().px(12).py(7).itemsCenter().rounded(6).control();
    b = kit.pressFeedback(if (solid) b.bg(k.solid).hover(k.solid.mix(k.on_solid, 0.1)) else b.hover(k.hover));
    defer b.end();
    ui.text(c, label, kit.style(c, 12, 18, .{ .wrap = true, .weight = .medium, .color = if (solid) k.on_solid else k.text }));
    return @import("control_behavior.zig").activate(c, b, k, label, true, false);
}

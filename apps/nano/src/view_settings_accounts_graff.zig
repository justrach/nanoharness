//! Settings › Accounts' graff group (accounts-by-agent): every sign-in graff
//! uses, under graff, because no other agent uses them. ChatGPT (with its
//! one-time plan note under it), Claude Agent, the Anthropic Console, xAI,
//! Kimi, Z.AI, then any other provider in the listing's order. graff's
//! `codex` provider is only an alias of the ChatGPT sign-in, so it has no
//! row. Each row says what is true (`accounts.statusLine`) and offers what
//! can work in its state (`accounts.controls`), in words.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const set = @import("view_settings.zig");
const accounts = @import("accounts.zig");
const rows = @import("view_settings_accounts_rows.zig");
const login = @import("view_settings_accounts_login.zig");
const page = @import("view_settings_accounts.zig");
const App = @import("app.zig").App;

const st = rows.st;

const manage_usage_url = "https://chatgpt.com/settings/usage";
const api_keys_url = "https://platform.openai.com/api-keys";

fn graffProviderIcon(provider: []const u8) ?icons.Name {
    if (std.mem.eql(u8, provider, "claude-agent") or std.mem.eql(u8, provider, "anthropic")) return .@"claude-mark";
    if (std.mem.eql(u8, provider, "chatgpt-new")) return .@"openai-mark";
    if (std.mem.eql(u8, provider, "xai")) return .@"grok-mark";
    if (std.mem.eql(u8, provider, "kimi")) return .@"maker-kimi";
    if (std.mem.eql(u8, provider, "zai")) return .@"maker-zai";
    return null;
}

/// One graff sign-in: its mark, name, status line and (signed in) usage
/// meters; the plan chip; then its controls in words.
fn graffRow(
    c: *ui.Context,
    a: *App,
    k: theme.Colors,
    first: bool,
    g: accounts.GraffLogin,
    state: accounts.SignInState,
    status: []const u8,
    ctl: accounts.Controls,
    now_ms: i64,
) rows.Pressed {
    const p = &a.view.accounts;
    const busy = page.eqOpt(p.busy_graff, g.id);
    // One sign out at a time: while any is in flight, every row's Sign out
    // (Turn off) is dimmed and says so to assistive technology, rather than
    // taking a press that would do nothing.
    const blocked = p.busy_graff != null;
    const live = state == .signed_in or state == .couldnt_check;
    const has_meters = live and g.usage_windows.len > 0;
    // The plan is the only chip a graff row carries.
    const plan: ?[]const u8 = if (state == .not_signed_in) null else g.plan_label;
    if (!first) rows.line(c, k);
    var r = ui.div(c).row().wFull().px(20).py(14).gap(12);
    r = if (has_meters) r.itemsStretch() else r.itemsCenter();
    defer r.end();
    {
        const av = ui.div(c).column().justifyCenter();
        defer av.end();
        if (graffProviderIcon(g.id)) |mark| {
            const b = ui.div(c).row().size(32, 32).center().roundedFull().border(k.border).borderW(1).bg(k.ink(0.03));
            defer b.end();
            icons.icon(c, mark, 18, k.muted, 0);
        } else rows.avatar(c, k, g.name);
    }
    const badges_w: f32 = if (plan) |pl| rows.badgeW(c, pl) else 0;
    const actions_w = rows.wordsW(c, ctl);
    const right_w: f32 = if (has_meters)
        @max(badges_w, actions_w)
    else
        badges_w + (if (badges_w > 0 and actions_w > 0) @as(f32, 8) else 0) + actions_w;
    const w = rows.rowInner() - 32 - 12 - 12 - right_w;
    {
        const col = ui.div(c).column().grow().w(0);
        defer col.end();
        rows.title(c, k, g.name, w);
        set.space(c, 4);
        rows.middleText(c, status, st(c, 11.5, .{ .color = if (state == .expired) k.warning.mix(k.text, 0.35) else k.muted.alpha(0.6) }), w);
        if (has_meters) {
            set.space(c, 8);
            const ms = ui.div(c).column().gap(7);
            defer ms.end();
            for (g.usage_windows, 0..) |win, i| {
                ui.key(c, c.print("graff-meter-{d}", .{i}));
                rows.meter(c, a, k, win, w, now_ms, g.name, g.account orelse g.id);
            }
        }
    }
    var out: rows.Pressed = .none;
    if (has_meters) {
        const right = ui.div(c).column().itemsEnd().justifyBetween().gap(8);
        defer right.end();
        if (plan) |pl| rows.badge(c, k, pl);
        out = rows.words(c, k, ctl, g.name, busy, blocked);
    } else {
        const right = ui.div(c).row().gap(8).itemsCenter();
        defer right.end();
        if (plan) |pl| rows.badge(c, k, pl);
        out = rows.words(c, k, ctl, g.name, busy, blocked);
    }
    return out;
}

/// What a press on row `g` does. `repeat` is the second click of a double
/// click, which never answers the question the first one asked.
fn act(a: *App, g: accounts.GraffLogin, ctl: accounts.Controls, pressed: rows.Pressed, repeat: bool) void {
    const p = &a.view.accounts;
    if (pressed == .none) return;
    const asked = page.eqOpt(p.confirm_sign_out, g.id);
    // Any press puts a question still waiting away, this row's included,
    // unless the press answers it.
    page.replace(a.gpa, &p.confirm_sign_out, null);
    switch (pressed) {
        .none => {},
        // Sign in, Sign in again, Continue with ChatGPT, Turn on, and Sign
        // in to Claude Code: graff's own sign-in for this provider (Claude
        // Agent's signs Claude Code in first, then turns it on).
        .primary => login.begin(a, .graff, g.id),
        .quiet => |label| {
            if (std.mem.eql(u8, label, "Manage usage")) {
                _ = nanoui.shell.openUrl(manage_usage_url);
            } else if (std.mem.eql(u8, label, "Use an API key")) {
                _ = nanoui.shell.openUrl(api_keys_url);
            } else if (ctl.asks_first and (!asked or repeat)) {
                // Asked first: the line under the row says what else it
                // does, until a separate press answers it.
                page.replace(a.gpa, &p.confirm_sign_out, g.id);
            } else {
                page.signOutGraff(a, g.id);
            }
        },
    }
}

/// graff's group: its heading and caption, then its sign-ins, or one line
/// saying why they couldn't be checked.
pub fn group(c: *ui.Context, a: *App, k: theme.Colors, now_ms: i64) void {
    const p = &a.view.accounts;
    const listing = p.graff.get();
    const snap = p.snapshot.get();
    // A listing that failed can't say there's no sign-in here: the group
    // shows its reason rather than hiding one that may be live.
    const unknown = p.graff.phase == .failed;
    if (!unknown and !accounts.groupShown(.graff, page.agentEnabled(a, .graff), accounts.hasLogin(.graff, snap, listing))) return;
    ui.key(c, "accounts-group-graff");
    set.space(c, 24);
    {
        const h = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer h.end();
        rows.sectionHead(c, k, .@"graff-mark", null, "graff");
    }
    rows.caption(c, k, accounts.caption(.graff, false).?);
    const cd = rows.card(c, k, 8);
    defer cd.end();
    switch (p.graff.phase) {
        .idle, .loading => rows.skeleton(c, k, true, false),
        // Nothing to act on: no rows and no controls (no engine, say).
        .failed => page.quietBody(c, k, c.print("Couldn't check: {s}", .{p.graff.why.items}), 12),
        .ready => {
            const cc_in = accounts.claudeCodeSignedIn(snap);
            const device = page.deviceName(a);
            var first = true;
            var failed_shown = false;
            for (accounts.graffOrder(c.alloc(), p.graff.value)) |g| {
                ui.key(c, c.print("graff-login-{s}", .{g.id}));
                const state = accounts.signInState(g, cc_in);
                const who: ?[]const u8 = if (std.mem.eql(u8, g.id, "claude-agent")) accounts.claudeAgentWho(g.account, snap) else null;
                var buf: [512]u8 = undefined;
                const status = c.print("{s}", .{accounts.statusLine(&buf, g, state, .{ .claude_code_who = who, .device = device })});
                const ctl = accounts.controls(g.id, state);
                const pressed = graffRow(c, a, k, first, g, state, status, ctl, now_ms);
                act(a, g, ctl, pressed, c.input.released and c.input.click_count >= 2);
                first = false;
                failed_shown = notes(c, a, k, g, state) or failed_shown;
                if (std.mem.eql(u8, g.id, "chatgpt-new")) planNote(c, a, k, hasManageUsage(ctl));
            }
            // A sign out that failed for a row the listing no longer has
            // still says so, at the end, rather than not at all.
            if (!failed_shown and p.sign_out_failed != null) rows.rowNote(c, k, p.sign_out_error.items, .danger);
        },
    }
}

fn hasManageUsage(ctl: accounts.Controls) bool {
    for (ctl.quiet) |q| if (std.mem.eql(u8, q, "Manage usage")) return true;
    return false;
}

/// Under row `g`: the Console's sign out asking first, or why its sign out
/// failed (while the row is still signed in: a listing that has it signed
/// out since makes that line untrue). True when the failure was drawn.
fn notes(c: *ui.Context, a: *App, k: theme.Colors, g: accounts.GraffLogin, state: accounts.SignInState) bool {
    const p = &a.view.accounts;
    if (page.eqOpt(p.confirm_sign_out, g.id)) {
        var buf: [160]u8 = undefined;
        if (accounts.signOutWarning(&buf, g.id, page.deviceName(a))) |text| {
            const r = ui.div(c).row().wFull().itemsCenter().pr(20 - 8);
            defer r.end();
            {
                const n = ui.div(c).column().grow().w(0);
                defer n.end();
                rows.rowNote(c, k, c.print("{s}", .{text}), .warning);
            }
            var nb: [192]u8 = undefined;
            const name = std.fmt.bufPrint(&nb, "Keep {s} signed in", .{g.name}) catch "Keep signed in";
            const keep = ui.div(c).row().pb(12);
            defer keep.end();
            if (rows.word(c, k, "Cancel", name, false, false)) page.replace(a.gpa, &p.confirm_sign_out, null);
        }
    }
    if (!page.eqOpt(p.sign_out_failed, g.id)) return false;
    if (state == .not_signed_in) return true;
    rows.rowNote(c, k, p.sign_out_error.items, .danger);
    return true;
}

/// "You're using your ChatGPT plan", once, under ChatGPT until Got it. Its
/// Manage usage shows only when the ChatGPT row above it has none: one
/// action, one control.
fn planNote(c: *ui.Context, a: *App, k: theme.Colors, row_manages: bool) void {
    const p = &a.view.accounts;
    const text = p.confirmation orelse return;
    rows.line(c, k);
    const r = ui.div(c).row().wFull().px(20).py(12).gap(12).itemsCenter();
    defer r.end();
    const links_w = (if (row_manages) 0 else rows.wordW(c, "Manage usage", false) + 4) + rows.wordW(c, "Got it", false);
    const w = rows.rowInner() - 12 - links_w;
    {
        const col = ui.div(c).column().grow().w(0);
        defer col.end();
        rows.title(c, k, text, w);
        set.space(c, 4);
        const t = ui.div(c).column().w(w);
        defer t.end();
        ui.text(c, "graff's ChatGPT models now run on your plan and count toward its usage limits.", st(c, 11.5, .{ .wrap = true, .color = k.muted }));
    }
    const acts = ui.div(c).row().gap(4).itemsCenter();
    defer acts.end();
    if (!row_manages and rows.word(c, k, "Manage usage", "Manage ChatGPT usage", false, false)) _ = nanoui.shell.openUrl(manage_usage_url);
    if (rows.word(c, k, "Got it", "Dismiss the ChatGPT plan note", false, false)) page.replace(a.gpa, &p.confirmation, null);
}

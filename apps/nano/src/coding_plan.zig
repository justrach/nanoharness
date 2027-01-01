//! Coding Plan UI: one $25/month CodeGraff pool, four models, remaining %
//! and token counters. Off unless `view.coding_plan.ui`, a scene, or
//! `HARNESS_CODING_PLAN` turns it on. Live state is `GET /v1/coding-plan`
//! (zigrepper PR 645). Waitlist is `POST /v1/coding-plan/waitlist` — that
//! route is not on the gateway yet; a 404 is not treated as a join.
const std = @import("std");
const json = std.json;
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const tip = @import("view_tooltip.zig");
const accounts = @import("accounts.zig");
const rows = @import("view_settings_accounts_rows.zig");
const set = @import("view_settings.zig");
const rpc = @import("rpc.zig");
const rules = @import("rules.zig");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

const title: f32 = 13;
const body: f32 = 12;
const caption: f32 = 11;
const popover_w: f32 = 260;
const rate_col_w: f32 = 36;

pub const plan_name = "Coding Plan";
pub const plan_price = "$25/mo";
const plan_tip = "Always on · no data kept · higher concurrency";
pub const waitlist_join = "Coding Plan · Join waitlist";
pub const waitlist_joined = "You're on the waitlist";

/// Catalog rates vs DeepSeek V4.1 Flash (1×) and context windows from the
/// CodeGraff gateway (zigrepper PR 645): qwen4-coding 1M, inkling-2-mini
/// 512K, Flash and Kimi 1M.
pub const Spec = struct {
    id: []const u8,
    short: []const u8,
    label: []const u8,
    rate: []const u8,
    billing: []const u8,
    rate_n: f32,
    context: u64,
    opt_in: bool,
};

pub const catalog = [_]Spec{
    .{
        .id = "codegraff/qwen4-coding",
        .short = "qwen4-coding",
        .label = "qwen4-coding",
        .rate = "0.1×",
        .billing = "Coding Plan · 0.1×",
        .rate_n = 0.1,
        .context = 1_048_576,
        .opt_in = false,
    },
    .{
        .id = "codegraff/inkling-2-mini",
        .short = "inkling-2-mini",
        .label = "inkling-2-mini",
        .rate = "0.08×",
        .billing = "Coding Plan · 0.08×",
        .rate_n = 0.08,
        .context = 524_288,
        .opt_in = false,
    },
    .{
        .id = "codegraff/deepseek-v4.1-flash",
        .short = "V4.1 Flash",
        .label = "DeepSeek V4.1 Flash",
        .rate = "1×",
        .billing = "Coding Plan · 1×",
        .rate_n = 1,
        .context = 1_048_576,
        .opt_in = false,
    },
    .{
        .id = "codegraff/kimi-k3.2-flash",
        .short = "K3.2 Flash",
        .label = "Kimi K3.2 Flash",
        .rate = "6.7×",
        .billing = "Coding Plan · 6.7×",
        .rate_n = 6.7,
        .context = 1_048_576,
        .opt_in = true,
    },
};

pub const Summary = struct {
    active: bool = false,
    remaining_percent: ?u32 = null,
    period_end: []const u8 = "",
    /// From the gateway if it starts sending it, or after a successful join.
    waitlist: bool = false,
    remaining_by_model: [catalog.len]?u64 = @splat(null),
};

pub const State = struct {
    /// Scene/test pin. Combined with `HARNESS_CODING_PLAN` in `flagOn`.
    ui: bool = false,
    loaded: bool = false,
    loading: bool = false,
    call: ?u64 = null,
    waitlist_call: ?u64 = null,
    waitlist_pending: bool = false,
    waitlist_err: std.ArrayList(u8) = .empty,
    hover: ?u8 = null,
    hover_pinned: bool = false,
    /// Scene clock so "resets in N days" is stable in snaps.
    now_ms: ?i64 = null,
    arena: ?std.heap.ArenaAllocator = null,
    summary: Summary = .{},

    pub fn deinit(s: *State, gpa: Allocator) void {
        s.waitlist_err.deinit(gpa);
        if (s.arena) |*ar| ar.deinit();
    }
};

pub fn flagOn(a: *const App) bool {
    if (a.view.coding_plan.ui) return true;
    if (a.env) |env| {
        if (env.get("HARNESS_CODING_PLAN")) |v| return envOn(v);
    }
    return false;
}

pub fn signedIn(a: *const App) bool {
    return a.account.codegraff.signed_in;
}

pub fn planActive(a: *const App) bool {
    return flagOn(a) and a.view.coding_plan.summary.active;
}

pub fn waitlistShown(a: *const App) bool {
    return flagOn(a) and signedIn(a) and !a.view.coding_plan.summary.active;
}

pub fn onWaitlist(a: *const App) bool {
    return waitlistShown(a) and a.view.coding_plan.summary.waitlist;
}

fn tail(id: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, id, '/')) |i| id[i + 1 ..] else id;
}

pub fn of(id: []const u8) ?*const Spec {
    const t = tail(id);
    for (&catalog) |*m| {
        if (std.mem.eql(u8, m.id, id) or std.mem.eql(u8, tail(m.id), t)) return m;
    }
    if (std.mem.startsWith(u8, t, "deepseek-v4.1-flash")) return &catalog[2];
    return null;
}

pub fn indexOf(id: []const u8) ?usize {
    const spec = of(id) orelse return null;
    for (catalog, 0..) |m, i| {
        if (std.mem.eql(u8, m.id, spec.id)) return i;
    }
    return null;
}

pub fn rateLabel(id: []const u8) ?[]const u8 {
    return if (of(id)) |m| m.rate else null;
}

pub fn billingLine(id: []const u8) ?[]const u8 {
    return if (of(id)) |m| m.billing else null;
}

pub fn contextTokens(id: []const u8) ?u64 {
    return if (of(id)) |m| m.context else null;
}

pub fn remainingPct(a: *const App) ?u32 {
    return a.view.coding_plan.summary.remaining_percent;
}

pub fn remainingFrac(a: *const App) f32 {
    const pct = remainingPct(a) orelse return 0;
    return std.math.clamp(@as(f32, @floatFromInt(pct)) / 100.0, 0, 1);
}

pub fn remainingLevel(a: *const App) accounts.Level {
    const left = remainingFrac(a);
    if (left < 0.05) return .critical;
    if (left < 0.20) return .warn;
    return .normal;
}

pub fn daysLeft(period_end: []const u8, now_ms: i64) ?u32 {
    const end = rules.parseTime(period_end) orelse return null;
    if (end <= now_ms) return 0;
    return @intCast(@divTrunc(end - now_ms, std.time.ms_per_day));
}

pub fn daysLeftOf(a: *const App) ?u32 {
    const end = a.view.coding_plan.summary.period_end;
    if (end.len == 0) return null;
    const now = a.view.coding_plan.now_ms orelse a.nowMs();
    return daysLeft(end, now);
}

pub fn quotaHint(c: *ui.Context, a: *const App, id: []const u8) ?[]const u8 {
    if (!planActive(a)) return null;
    const spec = of(id) orelse return null;
    const pct = remainingPct(a) orelse return null;
    if (remainingTokens(a, spec.id)) |n| {
        var nbuf: [24]u8 = undefined;
        return c.print("{d}% · ~{s} left", .{ pct, compact(&nbuf, n) });
    }
    return c.print("{d}% left", .{pct});
}

pub fn remainingTokens(a: *const App, id: []const u8) ?u64 {
    const i = indexOf(id) orelse return null;
    return a.view.coding_plan.summary.remaining_by_model[i];
}

pub fn rateColumnW() f32 {
    return rate_col_w;
}

pub fn placeholderModel() @import("workspace.zig").Model {
    return .{ .id = catalog[0].id, .label = catalog[0].label, .billing = "plan", .context = catalog[0].context };
}

/// Env/scene flag only. Never a Settings row: that would change the default UI.
pub fn envOn(v: []const u8) bool {
    const t = std.mem.trim(u8, v, " \t");
    if (t.len == 0) return false;
    if (std.mem.eql(u8, t, "0") or std.ascii.eqlIgnoreCase(t, "false") or std.ascii.eqlIgnoreCase(t, "off")) return false;
    return true;
}

pub fn apply(a: *App, v: json.Value) void {
    const s = &a.view.coding_plan;
    var ar: std.heap.ArenaAllocator = .init(a.gpa);
    const got = parseSummary(ar.allocator(), v) catch {
        ar.deinit();
        return;
    };
    if (s.arena) |*old| old.deinit();
    s.arena = ar;
    // A successful waitlist join survives a later inactive summary that
    // doesn't mention waitlist (today's gateway has no waitlist field).
    const keep_waitlist = s.summary.waitlist and !got.waitlist;
    s.summary = got;
    if (keep_waitlist and !got.active) s.summary.waitlist = true;
    s.loaded = true;
    s.loading = false;
}

pub fn parseSummary(ar: Allocator, v: json.Value) !Summary {
    if (v == .null) return .{};
    if (v != .object) return error.Unexpected;
    const o = v.object;
    var out: Summary = .{};
    out.active = boolOf(o, "active");
    out.waitlist = boolOf(o, "waitlist") or boolOf(o, "joined");
    if (o.get("plan")) |plan_v| if (plan_v == .object) {
        const p = plan_v.object;
        out.remaining_percent = percentOf(p, "remaining_percent");
        out.period_end = (try strDup(ar, p, "period_end")) orelse "";
        if (!out.active) out.active = true;
    };
    if (o.get("estimated_tokens_remaining")) |est| if (est == .object) {
        if (est.object.get("by_model")) |by| if (by == .object) {
            for (catalog, 0..) |spec, i| {
                const alias = tail(spec.id);
                if (u64Of(by.object, alias)) |n| out.remaining_by_model[i] = n;
            }
        };
    };
    return out;
}

fn boolOf(o: json.ObjectMap, key: []const u8) bool {
    const v = o.get(key) orelse return false;
    return v == .bool and v.bool;
}

fn percentOf(o: json.ObjectMap, key: []const u8) ?u32 {
    const v = o.get(key) orelse return null;
    const n: f64 = switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch return null,
        else => return null,
    };
    if (!std.math.isFinite(n) or n < 0) return 0;
    return @intFromFloat(@min(100, @round(n)));
}

fn u64Of(o: json.ObjectMap, key: []const u8) ?u64 {
    const v = o.get(key) orelse return null;
    return switch (v) {
        .integer => |i| if (i < 0) 0 else @intCast(i),
        .float => |f| if (!std.math.isFinite(f) or f < 0) 0 else @intFromFloat(@round(f)),
        .number_string => |s| std.fmt.parseInt(u64, s, 10) catch null,
        else => null,
    };
}

fn strDup(ar: Allocator, o: json.ObjectMap, key: []const u8) !?[]const u8 {
    const v = o.get(key) orelse return null;
    if (v != .string or v.string.len == 0) return null;
    return try ar.dupe(u8, v.string);
}

pub fn ensure(a: *App) void {
    if (a.view.coding_plan.loaded or a.view.coding_plan.loading) return;
    refresh(a);
}

pub fn refresh(a: *App) void {
    if (!flagOn(a)) return;
    const s = &a.view.coding_plan;
    if (!@import("view_settings_accounts.zig").engineUp(a)) return;
    if (s.loading) return;
    s.loading = true;
    s.call = a.engine.call("CodegraffCodingPlan", .{ .targetDeviceId = @import("view_settings_accounts.zig").target(a) }, .of(App, a, onPlan));
}

fn onPlan(a: *App, id: u64, r: rpc.Reply) void {
    const s = &a.view.coding_plan;
    if (s.call != id and id != 0) return;
    s.call = null;
    s.loading = false;
    switch (r) {
        .ok => |v| apply(a, v),
        .err => {
            s.loaded = true;
        },
        else => {},
    }
    a.redraw();
}

pub fn joinWaitlist(a: *App) void {
    if (!waitlistShown(a) or onWaitlist(a)) return;
    const s = &a.view.coding_plan;
    if (s.waitlist_pending) return;
    if (!@import("view_settings_accounts.zig").engineUp(a)) {
        s.waitlist_err.clearRetainingCapacity();
        s.waitlist_err.appendSlice(a.gpa, "Engine not connected") catch {};
        return;
    }
    s.waitlist_pending = true;
    s.waitlist_err.clearRetainingCapacity();
    s.waitlist_call = a.engine.call("CodegraffCodingPlanWaitlist", .{ .targetDeviceId = @import("view_settings_accounts.zig").target(a) }, .of(App, a, onWaitlistReply));
}

fn onWaitlistReply(a: *App, id: u64, r: rpc.Reply) void {
    const s = &a.view.coding_plan;
    if (s.waitlist_call != id and id != 0) return;
    s.waitlist_call = null;
    s.waitlist_pending = false;
    switch (r) {
        .ok => {
            s.summary.waitlist = true;
            s.waitlist_err.clearRetainingCapacity();
        },
        .err => |e| {
            // A 404 or other failure is not a join. Keep the Join waitlist
            // copy and name the reason.
            s.summary.waitlist = false;
            s.waitlist_err.clearRetainingCapacity();
            s.waitlist_err.appendSlice(a.gpa, e) catch {};
        },
        else => {},
    }
    a.redraw();
}

fn fillColor(a: *const App, k: theme.Colors) ui.Color {
    return switch (remainingLevel(a)) {
        .normal => k.accent,
        .warn => k.warning,
        .critical => k.danger,
    };
}

pub fn headerMeter(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (waitlistShown(a)) {
        waitlistControl(c, a, k);
        return;
    }
    const pct = remainingPct(a) orelse return;
    const days = daysLeftOf(a);
    var hit = ui.div(c).row().gap(6).itemsCenter();
    const tip_text = if (days) |d| c.print("resets in {d} days", .{d}) else plan_tip;
    hit = tip.on(hit, k, .{ .text = tip_text });
    defer hit.end();
    remainingTrack(c, a, k, 26, 4);
    ui.text(c, c.print("{d}% left", .{pct}), .{ .size = 11, .line_height = 13, .tabular = true, .color = k.muted });
}

pub fn waitlistControl(c: *ui.Context, a: *App, k: theme.Colors) void {
    const joined = onWaitlist(a);
    const pending = a.view.coding_plan.waitlist_pending;
    const label = if (joined) waitlist_joined else if (pending) "Coding Plan · Joining…" else waitlist_join;
    ui.key(c, "coding-plan-waitlist");
    var hit = if (joined)
        ui.div(c).row().h(32).itemsCenter()
    else
        kit.hitBox(c, 32, 32).rounded(4).hover(k.hover);
    defer hit.end();
    ui.text(c, label, .{ .size = 11, .line_height = 13, .color = k.muted });
    if (!joined and !pending and hit.clicked()) joinWaitlist(a);
}

fn remainingTrack(c: *ui.Context, a: *const App, k: theme.Colors, width: f32, height: f32) void {
    const track = ui.div(c).row().w(width).h(height).rounded(height / 2).bg(k.faint.alpha(0.22)).clip();
    defer track.end();
    const fill_w = @max(height, width * remainingFrac(a));
    _ = c.leaf(.{
        .width = .{ .px = fill_w },
        .height = .{ .px = height },
        .background = fillColor(a, k),
    }, .none, null);
}

/// Composer footer: the same 16-point ring as context, % only on hover.
pub fn indicator(c: *ui.Context, a: *App, k: theme.Colors) void {
    const s = &a.view.account_usage;
    const fill = fillColor(a, k);
    const pct = remainingPct(a) orelse 0;
    ui.key(c, "account-usage");
    const hit = ui.div(c).row().minW(32).hFull().center();
    defer hit.end();
    const near = if (s.anchor) |r|
        c.input.mouse.x >= r.x - 2 and c.input.mouse.x < r.x + r.w + 2 and c.input.mouse.y >= r.y and c.input.mouse.y < r.y + r.h
    else
        false;
    const hovered = hit.hovered() or near;
    s.hovered_last_frame = hovered;
    var pill = ui.div(c).row().h(24).px(4).itemsCenter().rounded(6);
    if (hovered or s.open) pill = pill.bg(k.ink(0.05));
    const days = daysLeftOf(a);
    const hover_text = if (days) |d| c.print("{d}% remaining · {d} days", .{ pct, d }) else c.print("{d}% remaining", .{pct});
    const name = c.print("{s}, {d}% remaining", .{ plan_name, pct });
    pill = tip.on(pill, k, .{ .text = if (s.open) "" else hover_text });
    c.addA11y(pill.index, .button, name, "", s.open, true);
    defer pill.end();
    if (c.rects.get(c.node(pill.index).id)) |r| s.anchor = r;
    if (pill.clicked() or hit.clicked()) {
        s.open = !s.open;
        if (s.open) {
            a.view.context.open = false;
            a.view.context.pinned = false;
            a.picker = .none;
            a.view.model_picker.account_submenu = false;
            s.err.clearRetainingCapacity();
        }
        c.changed = true;
    }
    @import("view_context.zig").drawRing(c, remainingFrac(a), fill, k.faint.alpha(0.25));
}

/// Composer popover: remaining meter, per-model rates, details on hover.
pub fn overlay(c: *ui.Context, a: *App, k: theme.Colors) void {
    const s = &a.view.account_usage;
    if (!s.open or a.selected == null or a.picker != .none) {
        if (a.selected == null) s.open = false;
        if (!s.open) s.card = null;
        return;
    }
    if (c.shortcut(.{ .key = ui.Shortcut.escape })) {
        s.open = false;
        s.card = null;
        c.changed = true;
        return;
    }
    {
        const back = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(5);
        defer back.end();
        if (back.clicked()) {
            s.open = false;
            s.card = null;
            c.changed = true;
            return;
        }
    }
    const anchor = s.anchor orelse ui.Rect{ .x = c.size.w - 140, .y = c.size.h - 40, .w = 56, .h = 24 };
    const est_h: f32 = if (s.card) |r| r.h else 148;
    const px = rules.snapToWindow(anchor.x + anchor.w - popover_w, popover_w, c.size.w, 8);
    const py = @import("view_menus.zig").upwardOrBelow(anchor, est_h, c.size.h);
    ui.key(c, "account-usage-menu");
    const card = @import("view_sidebar_menus.zig").held(kit.shadowLg(
        ui.div(c).fixed().offset(px, py).w(popover_w).layer(6).column().p(12).gap(8)
            .bg(k.composer).border(k.border).borderW(1).rounded(12),
    ));
    defer card.end();
    s.card_id = c.node(card.index).id;
    if (c.rects.get(s.card_id)) |r| {
        if (@abs(r.h - est_h) > 0.5) c.changed = true;
        s.card = r;
    }
    const inner = popover_w - 24;
    remainingBlock(c, a, k, inner, false);
    modelSplit(c, a, k, inner);
}

/// Settings › Accounts: email, remaining, per-model rates. Plan name lives on hover.
pub fn accountsRow(c: *ui.Context, a: *App, k: theme.Colors, u: accounts.Usage) void {
    if (waitlistShown(a)) {
        accountsWaitlist(c, a, k, u);
        return;
    }
    const name = u.organization_name orelse u.email;
    const r = ui.div(c).row().wFull().px(20).py(10).gap(12).itemsStart();
    defer r.end();
    {
        const av = ui.div(c).column().pt(2);
        defer av.end();
        rows.avatar(c, k, name);
    }
    const right_w = rows.badgeActiveW(c, "In use");
    const w = rows.rowInner() - 32 - 12 - 12 - right_w;
    {
        const col = ui.div(c).column().grow().w(0).gap(6);
        defer col.end();
        rows.title(c, k, name, w);
        remainingBlock(c, a, k, w, false);
        modelSplit(c, a, k, w);
    }
    const b = ui.div(c).row().itemsStart();
    defer b.end();
    rows.badgeActive(c, k, "In use");
}

fn accountsWaitlist(c: *ui.Context, a: *App, k: theme.Colors, u: accounts.Usage) void {
    const name = u.organization_name orelse u.email;
    const r = ui.div(c).row().wFull().px(20).py(10).gap(12).itemsStart();
    defer r.end();
    {
        const av = ui.div(c).column().pt(2);
        defer av.end();
        rows.avatar(c, k, name);
    }
    const w = rows.rowInner() - 32 - 12;
    {
        const col = ui.div(c).column().grow().w(0).gap(6);
        defer col.end();
        rows.title(c, k, name, w);
        waitlistControl(c, a, k);
        waitlistErr(c, a, k);
    }
}

/// Settings › Usage: remaining, days, per-model rates — or the waitlist line.
pub fn usageCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const cd = set.card(c, k);
    defer cd.end();
    const box = ui.div(c).column().wFull().px(20).py(14).gap(8);
    defer box.end();
    if (waitlistShown(a)) {
        waitlistControl(c, a, k);
        waitlistErr(c, a, k);
        return;
    }
    remainingBlock(c, a, k, set.inner_w - 42, true);
    modelSplit(c, a, k, set.inner_w - 42);
}

fn waitlistErr(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (a.view.coding_plan.waitlist_err.items.len == 0) return;
    ui.text(c, a.view.coding_plan.waitlist_err.items, .{ .size = caption, .line_height = 16, .wrap = true, .color = k.danger });
}

fn remainingBlock(c: *ui.Context, a: *App, k: theme.Colors, width: f32, page: bool) void {
    const pct = remainingPct(a) orelse return;
    const pct_size: f32 = if (page) 16 else title;
    const col = ui.div(c).column().w(width).gap(6);
    defer col.end();
    {
        const head = ui.div(c).row().w(width).h(16).itemsCenter();
        defer head.end();
        ui.text(c, plan_name, .{ .size = caption, .line_height = 16, .weight = .semibold, .color = k.muted });
    }
    {
        const row = ui.div(c).row().w(width).itemsEnd();
        defer row.end();
        ui.text(c, "Monthly", .{ .size = body, .line_height = pct_size * 1.2, .color = k.text });
        ui.spacer(c);
        {
            var num = ui.div(c).row().gap(4).itemsEnd();
            num = tip.on(num, k, .{ .text = c.print("{s} · {s} · {s}", .{ plan_name, plan_price, plan_tip }) });
            defer num.end();
            ui.text(c, c.print("{d}%", .{pct}), kit.tabular(.{
                .size = pct_size,
                .line_height = pct_size * 1.2,
                .weight = .medium,
                .color = k.text,
            }));
            ui.text(c, "left", .{ .size = body, .line_height = pct_size * 1.2, .color = k.muted });
        }
    }
    remainingTrack(c, a, k, width, if (page) 8 else 6);
    if (daysLeftOf(a)) |d| {
        var days = ui.div(c).row();
        days = tip.on(days, k, .{ .text = a.view.coding_plan.summary.period_end });
        defer days.end();
        ui.text(c, c.print("resets in {d} days", .{d}), kit.tabular(.{
            .size = caption,
            .line_height = 16,
            .color = k.muted,
        }));
    }
}

/// Per-model split: catalog rates and remaining estimates. The gateway
/// (PR 645) does not send used-by-model amounts, so this is a list, not a
/// fake used-share bar.
/// TODO(coding-plan): draw a used-share bar when the gateway adds per-model used tokens.
pub fn modelSplit(c: *ui.Context, a: *App, k: theme.Colors, width: f32) void {
    const s = &a.view.coding_plan;
    const pinned = s.hover_pinned;
    var hover: ?u8 = if (pinned) s.hover else null;
    {
        const col = ui.div(c).column().w(width).gap(2);
        defer col.end();
        for (catalog, 0..) |m, i| {
            ui.key(c, c.print("coding-plan-model-{d}", .{i}));
            var hit = ui.div(c).row().w(width).h(18).itemsCenter();
            const hovered = hit.hovered() or (if (s.hover) |h| h == i else false);
            if (hit.hovered() and !pinned) hover = @intCast(i);
            var detail = c.print("{s} · {s}", .{ m.short, m.rate });
            if (remainingTokens(a, m.id)) |n| {
                var nbuf: [24]u8 = undefined;
                detail = c.print("{s} · {s} · ~{s} left", .{ m.short, m.rate, compact(&nbuf, n) });
            }
            hit = tip.on(hit, k, .{ .text = detail });
            defer hit.end();
            ui.text(c, m.short, .{ .size = caption, .line_height = 16, .color = if (hovered) k.text else k.muted });
            ui.spacer(c);
            ui.text(c, m.rate, kit.tabular(.{ .size = caption, .line_height = 16, .color = k.muted }));
        }
    }
    if (!pinned and hover != s.hover) {
        s.hover = hover;
        c.changed = true;
    }
}

pub fn compact(buf: []u8, n: u64) []const u8 {
    return @import("context_window.zig").compactCount(buf, n);
}

test "coding plan flag is off unless env or view pin says so" {
    try std.testing.expect(!envOn(""));
    try std.testing.expect(!envOn("0"));
    try std.testing.expect(!envOn("false"));
    try std.testing.expect(!envOn("off"));
    try std.testing.expect(envOn("1"));
    try std.testing.expect(envOn("on"));
    try std.testing.expect(envOn("true"));
}

test "coding plan catalog context and rates match the gateway, never a wholesale cost" {
    try std.testing.expectEqual(@as(usize, 4), catalog.len);
    try std.testing.expectEqualStrings("0.1×", catalog[0].rate);
    try std.testing.expectEqualStrings("0.08×", catalog[1].rate);
    try std.testing.expectEqualStrings("1×", catalog[2].rate);
    try std.testing.expectEqualStrings("6.7×", catalog[3].rate);
    try std.testing.expect(catalog[3].opt_in);
    try std.testing.expect(std.mem.indexOf(u8, plan_price, "400") == null);
    try std.testing.expect(std.mem.indexOf(u8, plan_tip, "list price") == null);
    try std.testing.expectEqualStrings("Coding Plan · 0.1×", billingLine(catalog[0].id).?);
    try std.testing.expectEqualStrings("Coding Plan · 6.7×", billingLine("codegraff/kimi-k3.2-flash").?);
    try std.testing.expect(of("openai/gpt-4") == null);
    try std.testing.expectEqualStrings("1×", of("codegraff/deepseek-v4.1-flash-1214").?.rate);
    try std.testing.expectEqual(@as(u64, 1_048_576), catalog[0].context);
    try std.testing.expectEqual(@as(u64, 524_288), catalog[1].context);
    try std.testing.expectEqual(@as(u64, 1_048_576), catalog[2].context);
    try std.testing.expectEqual(@as(u64, 1_048_576), catalog[3].context);
    try std.testing.expectEqual(@as(u64, 1_048_576), contextTokens("codegraff/deepseek-v4.1-flash-1214").?);
    try std.testing.expectEqual(@as(u64, 524_288), contextTokens("codegraff/inkling-2-mini").?);
    try std.testing.expect(contextTokens("openai/gpt-4") == null);
    try std.testing.expectEqualStrings(waitlist_join, "Coding Plan · Join waitlist");
    try std.testing.expectEqualStrings(waitlist_joined, "You're on the waitlist");
}

test "coding plan parse gateway remaining_percent and period_end" {
    const gpa = std.testing.allocator;
    const active =
        \\{"active":true,"plan":{"id":"coding_v7","name":"Coding Plan","remaining_percent":73,"period_end":"2027-01-25T00:00:00.000Z"},"estimated_tokens_remaining":{"by_model":{"qwen4-coding":900000000,"inkling-2-mini":1100000000,"deepseek-v4.1-flash":90000000,"kimi-k3.2-flash":13000000}}}
    ;
    var parsed = try json.parseFromSlice(json.Value, gpa, active, .{});
    defer parsed.deinit();
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const got = try parseSummary(ar.allocator(), parsed.value);
    try std.testing.expect(got.active);
    try std.testing.expectEqual(@as(u32, 73), got.remaining_percent.?);
    try std.testing.expectEqualStrings("2027-01-25T00:00:00.000Z", got.period_end);
    try std.testing.expectEqual(@as(u64, 90_000_000), got.remaining_by_model[2].?);
    const now = rules.parseTime("2027-01-01T00:00:00Z").?;
    try std.testing.expectEqual(@as(u32, 24), daysLeft(got.period_end, now).?);
    try std.testing.expect(!got.waitlist);
}

test "coding plan inactive gateway is not a fake remaining percent" {
    const gpa = std.testing.allocator;
    var parsed = try json.parseFromSlice(json.Value, gpa,
        \\{"active":false,"plan":null}
    , .{});
    defer parsed.deinit();
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const got = try parseSummary(ar.allocator(), parsed.value);
    try std.testing.expect(!got.active);
    try std.testing.expect(got.remaining_percent == null);
    try std.testing.expectEqual(@as(usize, 0), got.period_end.len);
}

test "coding plan waitlist field on the gateway is optional" {
    const gpa = std.testing.allocator;
    var parsed = try json.parseFromSlice(json.Value, gpa,
        \\{"active":false,"plan":null,"waitlist":true}
    , .{});
    defer parsed.deinit();
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const got = try parseSummary(ar.allocator(), parsed.value);
    try std.testing.expect(got.waitlist);
    try std.testing.expect(!got.active);
}

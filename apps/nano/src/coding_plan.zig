//! Coding Plan UI. Off unless `view.coding_plan.ui`, a scene, or
//! `HARNESS_CODING_PLAN` turns it on. Live state is `GET /v1/coding-plan`
//! (zigrepper PR 645): plan name, display price, remaining %, reset,
//! per-model id/label/rate/context/note, estimated tokens remaining, and
//! waitlist status. The app does not keep a catalog, rates, or a price.
//! A missing field is not drawn. Waitlist is `POST /v1/coding-plan/waitlist`;
//! a 404 is not treated as a join.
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

/// Join/joined copy for the waitlist control. Not catalog or pricing.
pub const waitlist_join = "Coding Plan · Join waitlist";
pub const waitlist_joined = "You're on the waitlist";

/// One model from the gateway's `models` array. Every field is optional:
/// a missing one is left empty and the UI skips it.
pub const Offer = struct {
    id: []const u8 = "",
    label: []const u8 = "",
    rate: []const u8 = "",
    rate_n: ?f32 = null,
    context: ?u64 = null,
    note: []const u8 = "",
    billing: []const u8 = "",
    remaining: ?u64 = null,
};

pub const Summary = struct {
    active: bool = false,
    name: []const u8 = "",
    price: []const u8 = "",
    remaining_percent: ?u32 = null,
    remaining_days: ?u32 = null,
    period_end: []const u8 = "",
    waitlist: bool = false,
    /// True when the gateway sent a waitlist field. A later summary that
    /// omits it keeps a successful join.
    waitlist_known: bool = false,
    models: []Offer = &.{},
};

pub const State = struct {
    /// Scene/test pin. Combined with `HARNESS_CODING_PLAN` in `flagOn`.
    ui: bool = false,
    loaded: bool = false,
    /// True after a successful `GET /v1/coding-plan` body. A transport
    /// error must not look like “no plan”: that would invent waitlist copy.
    received: bool = false,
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
    const s = a.view.coding_plan;
    return flagOn(a) and signedIn(a) and s.received and !s.summary.active;
}

pub fn onWaitlist(a: *const App) bool {
    return waitlistShown(a) and a.view.coding_plan.summary.waitlist;
}

pub fn planName(a: *const App) ?[]const u8 {
    const n = a.view.coding_plan.summary.name;
    return if (n.len == 0) null else n;
}

pub fn planPrice(a: *const App) ?[]const u8 {
    const p = a.view.coding_plan.summary.price;
    return if (p.len == 0) null else p;
}

pub fn offers(a: *const App) []const Offer {
    return a.view.coding_plan.summary.models;
}

fn tail(id: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, id, '/')) |i| id[i + 1 ..] else id;
}

pub fn idsMatch(a: []const u8, b: []const u8) bool {
    if (a.len == 0 or b.len == 0) return false;
    if (std.mem.eql(u8, a, b)) return true;
    const ta = tail(a);
    const tb = tail(b);
    if (std.mem.eql(u8, ta, tb)) return true;
    return std.mem.startsWith(u8, ta, tb) or std.mem.startsWith(u8, tb, ta);
}

pub fn of(a: *const App, id: []const u8) ?*const Offer {
    for (a.view.coding_plan.summary.models) |*m| {
        if (idsMatch(m.id, id)) return m;
    }
    return null;
}

pub fn rateLabel(a: *const App, id: []const u8) ?[]const u8 {
    const m = of(a, id) orelse return null;
    return if (m.rate.len == 0) null else m.rate;
}

pub fn billingLine(a: *const App, id: []const u8) ?[]const u8 {
    const m = of(a, id) orelse return null;
    return if (m.billing.len == 0) null else m.billing;
}

pub fn contextTokens(a: *const App, id: []const u8) ?u64 {
    const m = of(a, id) orelse return null;
    return m.context;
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
    if (a.view.coding_plan.summary.remaining_days) |d| return d;
    const end = a.view.coding_plan.summary.period_end;
    if (end.len == 0) return null;
    const now = a.view.coding_plan.now_ms orelse a.nowMs();
    return daysLeft(end, now);
}

pub fn quotaHint(c: *ui.Context, a: *const App, id: []const u8) ?[]const u8 {
    if (!planActive(a)) return null;
    const pct = remainingPct(a) orelse return null;
    if (remainingTokens(a, id)) |n| {
        var nbuf: [24]u8 = undefined;
        return c.print("{d}% · ~{s} left", .{ pct, compact(&nbuf, n) });
    }
    return c.print("{d}% left", .{pct});
}

pub fn remainingTokens(a: *const App, id: []const u8) ?u64 {
    const m = of(a, id) orelse return null;
    return m.remaining;
}

pub fn rateColumnW() f32 {
    return rate_col_w;
}

pub fn placeholderModel() @import("workspace.zig").Model {
    return .{ .id = "", .label = "" };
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
    // doesn't mention waitlist.
    const keep_waitlist = s.summary.waitlist and !got.waitlist_known and !got.active;
    s.summary = got;
    if (keep_waitlist) s.summary.waitlist = true;
    s.loaded = true;
    s.received = true;
    s.loading = false;
}

pub fn parseSummary(ar: Allocator, v: json.Value) !Summary {
    if (v == .null) return .{};
    if (v != .object) return error.Unexpected;
    const o = v.object;
    var out: Summary = .{};
    out.active = boolOf(o, "active");
    if (o.get("waitlist")) |w| {
        if (waitlistOf(w)) |b| {
            out.waitlist = b;
            out.waitlist_known = true;
        }
    } else if (o.get("joined")) |j| {
        if (waitlistOf(j)) |b| {
            out.waitlist = b;
            out.waitlist_known = true;
        }
    }
    out.name = (try strDup(ar, o, "name")) orelse "";
    out.price = (try strDup(ar, o, "price_display")) orelse (try strDup(ar, o, "display_price")) orelse "";
    out.remaining_percent = percentOf(o, "remaining_percent");
    out.remaining_days = u32Of(o, "remaining_days");
    out.period_end = (try strDup(ar, o, "resets_at")) orelse (try strDup(ar, o, "reset")) orelse "";

    var plan_models: ?json.Value = null;
    if (o.get("plan")) |plan_v| if (plan_v == .object) {
        const p = plan_v.object;
        if (out.name.len == 0) out.name = (try strDup(ar, p, "name")) orelse "";
        if (out.price.len == 0) out.price = (try strDup(ar, p, "price_display")) orelse (try strDup(ar, p, "display_price")) orelse "";
        if (out.remaining_percent == null) out.remaining_percent = percentOf(p, "remaining_percent");
        if (out.remaining_days == null) out.remaining_days = u32Of(p, "remaining_days");
        if (out.period_end.len == 0) out.period_end = (try strDup(ar, p, "period_end")) orelse (try strDup(ar, p, "resets_at")) orelse "";
        plan_models = p.get("models");
    };

    var list: std.ArrayList(Offer) = .empty;
    if (o.get("models")) |mv| try parseModels(ar, mv, &list);
    if (list.items.len == 0) if (plan_models) |mv| try parseModels(ar, mv, &list);
    if (o.get("estimated_tokens_remaining")) |est| if (est == .object) {
        if (est.object.get("by_model")) |by| if (by == .object) {
            for (list.items) |*m| {
                if (m.remaining != null) continue;
                if (by.object.get(m.id)) |n| {
                    m.remaining = remainingOf(n);
                } else if (by.object.get(tail(m.id))) |n| {
                    m.remaining = remainingOf(n);
                }
            }
        };
    };
    if (out.name.len > 0) {
        for (list.items) |*m| {
            if (m.rate.len == 0) continue;
            m.billing = try std.fmt.allocPrint(ar, "{s} · {s}", .{ out.name, m.rate });
        }
    } else {
        for (list.items) |*m| {
            if (m.rate.len == 0) continue;
            m.billing = m.rate;
        }
    }
    out.models = try list.toOwnedSlice(ar);
    return out;
}

fn parseModels(ar: Allocator, v: json.Value, list: *std.ArrayList(Offer)) !void {
    if (v != .array) return;
    for (v.array.items) |item| {
        const m = (try parseOffer(ar, item)) orelse continue;
        try list.append(ar, m);
    }
}

fn parseOffer(ar: Allocator, v: json.Value) !?Offer {
    if (v != .object) return null;
    const o = v.object;
    var m: Offer = .{};
    m.id = (try strDup(ar, o, "id")) orelse "";
    if (m.id.len == 0) return null;
    m.label = (try strDup(ar, o, "label")) orelse "";
    m.rate = (try strDup(ar, o, "rate_vs_flash_display")) orelse (try strDup(ar, o, "rate_display")) orelse (try strDup(ar, o, "rate")) orelse "";
    m.rate_n = f32Of(o, "rate_vs_flash") orelse f32Of(o, "rate");
    m.context = u64Of(o, "context_window") orelse u64Of(o, "context");
    m.note = (try strDup(ar, o, "access_note")) orelse (try strDup(ar, o, "note")) orelse "";
    if (o.get("estimated_tokens_remaining")) |est| m.remaining = remainingOf(est);
    if (m.remaining == null) {
        if (o.get("remaining")) |n| m.remaining = remainingOf(n);
    }
    return m;
}

fn waitlistOf(v: json.Value) ?bool {
    return switch (v) {
        .bool => |b| b,
        .string => |s| if (std.mem.eql(u8, s, "joined") or std.mem.eql(u8, s, "true"))
            true
        else if (std.mem.eql(u8, s, "not_joined") or std.mem.eql(u8, s, "false"))
            false
        else
            null,
        .object => |o| {
            if (o.get("joined")) |j| return waitlistOf(j);
            if (o.get("waitlist")) |w| return waitlistOf(w);
            if (o.get("status")) |s| return waitlistOf(s);
            return null;
        },
        else => null,
    };
}

fn remainingOf(v: json.Value) ?u64 {
    if (intish(v)) |n| return n;
    if (v != .object) return null;
    const o = v.object;
    if (o.get("blended_coding")) |b| if (b == .object) {
        if (u64Of(b.object, "total_tokens")) |n| return n;
    };
    if (u64Of(o, "total_tokens")) |n| return n;
    if (u64Of(o, "output_tokens")) |n| return n;
    return null;
}

fn intish(v: json.Value) ?u64 {
    return switch (v) {
        .integer => |i| if (i < 0) 0 else @intCast(i),
        .float => |f| if (!std.math.isFinite(f) or f < 0) 0 else @intFromFloat(@round(f)),
        .number_string => |s| std.fmt.parseInt(u64, s, 10) catch null,
        else => null,
    };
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

fn u32Of(o: json.ObjectMap, key: []const u8) ?u32 {
    const v = o.get(key) orelse return null;
    return switch (v) {
        .integer => |i| if (i < 0) 0 else @intCast(@min(i, std.math.maxInt(u32))),
        .float => |f| if (!std.math.isFinite(f) or f < 0) 0 else @intFromFloat(@round(f)),
        .number_string => |s| std.fmt.parseInt(u32, s, 10) catch null,
        else => null,
    };
}

fn f32Of(o: json.ObjectMap, key: []const u8) ?f32 {
    const v = o.get(key) orelse return null;
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| if (std.math.isFinite(f)) @floatCast(f) else null,
        .number_string => |s| std.fmt.parseFloat(f32, s) catch null,
        else => null,
    };
}

fn u64Of(o: json.ObjectMap, key: []const u8) ?u64 {
    const v = o.get(key) orelse return null;
    return intish(v);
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
            // Keep a previous successful summary. With none, do not invent
            // waitlist or remaining from the error.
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
        .ok => |v| {
            s.summary.waitlist = true;
            s.summary.waitlist_known = true;
            s.waitlist_err.clearRetainingCapacity();
            if (v == .object) {
                if (waitlistOf(v)) |b| s.summary.waitlist = b;
            }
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

fn hoverBits(c: *ui.Context, a: *const App) ?[]const u8 {
    const name = planName(a);
    const price = planPrice(a);
    if (name != null and price != null) return c.print("{s} · {s}", .{ name.?, price.? });
    if (name) |n| return n;
    if (price) |p| return p;
    return null;
}

pub fn headerMeter(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (waitlistShown(a)) {
        waitlistControl(c, a, k);
        return;
    }
    const pct = remainingPct(a) orelse return;
    const days = daysLeftOf(a);
    var hit = ui.div(c).row().gap(6).itemsCenter();
    const tip_text: ?[]const u8 = if (days) |d| c.print("resets in {d} days", .{d}) else hoverBits(c, a);
    if (tip_text) |t| hit = tip.on(hit, k, .{ .text = t });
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
    const pct = remainingPct(a);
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
    const hover_text: []const u8 = if (pct) |p|
        if (days) |d| c.print("{d}% remaining · {d} days", .{ p, d }) else c.print("{d}% remaining", .{p})
    else if (days) |d|
        c.print("{d} days", .{d})
    else
        hoverBits(c, a) orelse "";
    const a11y: []const u8 = if (pct) |p|
        if (planName(a)) |n| c.print("{s}, {d}% remaining", .{ n, p }) else c.print("{d}% remaining", .{p})
    else
        planName(a) orelse "Usage";
    if (hover_text.len > 0) pill = tip.on(pill, k, .{ .text = if (s.open) "" else hover_text });
    c.addA11y(pill.index, .button, a11y, "", s.open, true);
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
    if (planName(a)) |n| {
        const head = ui.div(c).row().w(width).h(16).itemsCenter();
        defer head.end();
        ui.text(c, n, .{ .size = caption, .line_height = 16, .weight = .semibold, .color = k.muted });
    }
    {
        const row = ui.div(c).row().w(width).itemsEnd();
        defer row.end();
        ui.text(c, "Monthly", .{ .size = body, .line_height = pct_size * 1.2, .color = k.text });
        ui.spacer(c);
        {
            var num = ui.div(c).row().gap(4).itemsEnd();
            if (hoverBits(c, a)) |bits| num = tip.on(num, k, .{ .text = bits });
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
        const end = a.view.coding_plan.summary.period_end;
        if (end.len > 0) days = tip.on(days, k, .{ .text = end });
        defer days.end();
        ui.text(c, c.print("resets in {d} days", .{d}), kit.tabular(.{
            .size = caption,
            .line_height = 16,
            .color = k.muted,
        }));
    }
}

/// Per-model split from the gateway `models` array. A missing rate, remaining
/// estimate, or note is skipped. The gateway does not send used-by-model
/// amounts, so this is a list, not a fake used-share bar.
/// TODO(coding-plan): draw a used-share bar when the gateway adds per-model used tokens.
pub fn modelSplit(c: *ui.Context, a: *App, k: theme.Colors, width: f32) void {
    const models = offers(a);
    if (models.len == 0) return;
    const s = &a.view.coding_plan;
    const pinned = s.hover_pinned;
    var hover: ?u8 = if (pinned) s.hover else null;
    {
        const col = ui.div(c).column().w(width).gap(2);
        defer col.end();
        for (models, 0..) |m, i| {
            const shown = if (m.label.len > 0) m.label else tail(m.id);
            if (shown.len == 0) continue;
            ui.key(c, c.print("coding-plan-model-{d}", .{i}));
            var hit = ui.div(c).row().w(width).h(18).itemsCenter();
            const hovered = hit.hovered() or (if (s.hover) |h| h == i else false);
            if (hit.hovered() and !pinned) hover = @intCast(i);
            var detail = shown;
            if (m.rate.len > 0) detail = c.print("{s} · {s}", .{ shown, m.rate });
            if (m.remaining) |n| {
                var nbuf: [24]u8 = undefined;
                detail = c.print("{s} · ~{s} left", .{ detail, compact(&nbuf, n) });
            }
            if (m.note.len > 0) detail = c.print("{s} · {s}", .{ detail, m.note });
            hit = tip.on(hit, k, .{ .text = detail });
            defer hit.end();
            ui.text(c, shown, .{ .size = caption, .line_height = 16, .color = if (hovered) k.text else k.muted });
            ui.spacer(c);
            if (m.rate.len > 0) {
                ui.text(c, m.rate, kit.tabular(.{ .size = caption, .line_height = 16, .color = k.muted }));
            }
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

test "coding plan parse gateway models rates and context, never a wholesale cost" {
    const gpa = std.testing.allocator;
    const active =
        \\{"active":true,"name":"Coding Plan","price_display":"$25/mo","remaining_percent":73,"remaining_days":24,"resets_at":"2027-01-25T00:00:00.000Z","waitlist":"not_joined","plan":{"id":"coding_v7","name":"Coding Plan","remaining_percent":73,"period_end":"2027-01-25T00:00:00.000Z"},"models":[{"id":"qwen4-coding","label":"qwen4-coding","rate_vs_flash":0.1,"rate_vs_flash_display":"0.1×","context_window":1048576,"access_note":"Plan only","estimated_tokens_remaining":{"blended_coding":{"total_tokens":900000000}}},{"id":"inkling-2-mini","label":"inkling-2-mini","rate_vs_flash":0.08,"rate_vs_flash_display":"0.08×","context_window":524288},{"id":"deepseek-v4.1-flash","label":"DeepSeek V4.1 Flash","rate_vs_flash":1,"rate_vs_flash_display":"1×","context_window":1048576},{"id":"kimi-k3.2-flash","label":"Kimi K3.2 Flash","rate_vs_flash":6.7,"rate_vs_flash_display":"6.7×","context_window":1048576,"access_note":"Opt-in with credits"}],"estimated_tokens_remaining":{"by_model":{"qwen4-coding":900000000,"inkling-2-mini":1100000000,"deepseek-v4.1-flash":90000000,"kimi-k3.2-flash":13000000}}}
    ;
    var parsed = try json.parseFromSlice(json.Value, gpa, active, .{});
    defer parsed.deinit();
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const got = try parseSummary(ar.allocator(), parsed.value);
    try std.testing.expect(got.active);
    try std.testing.expectEqualStrings("Coding Plan", got.name);
    try std.testing.expectEqualStrings("$25/mo", got.price);
    try std.testing.expectEqual(@as(u32, 73), got.remaining_percent.?);
    try std.testing.expectEqual(@as(u32, 24), got.remaining_days.?);
    try std.testing.expectEqualStrings("2027-01-25T00:00:00.000Z", got.period_end);
    try std.testing.expectEqual(@as(usize, 4), got.models.len);
    try std.testing.expectEqualStrings("0.1×", got.models[0].rate);
    try std.testing.expectEqualStrings("0.08×", got.models[1].rate);
    try std.testing.expectEqualStrings("1×", got.models[2].rate);
    try std.testing.expectEqualStrings("6.7×", got.models[3].rate);
    try std.testing.expectEqual(@as(u64, 1_048_576), got.models[0].context.?);
    try std.testing.expectEqual(@as(u64, 524_288), got.models[1].context.?);
    try std.testing.expectEqual(@as(u64, 1_048_576), got.models[2].context.?);
    try std.testing.expectEqual(@as(u64, 1_048_576), got.models[3].context.?);
    try std.testing.expectEqual(@as(u64, 900_000_000), got.models[0].remaining.?);
    try std.testing.expectEqual(@as(u64, 90_000_000), got.models[2].remaining.?);
    try std.testing.expectEqualStrings("Coding Plan · 0.1×", got.models[0].billing);
    const now = rules.parseTime("2027-01-01T00:00:00Z").?;
    try std.testing.expectEqual(@as(u32, 24), daysLeft(got.period_end, now).?);
    try std.testing.expect(std.mem.indexOf(u8, got.price, "400") == null);
    try std.testing.expect(!got.waitlist);
    try std.testing.expect(got.waitlist_known);
    try std.testing.expectEqualStrings(waitlist_join, "Coding Plan · Join waitlist");
    try std.testing.expectEqualStrings(waitlist_joined, "You're on the waitlist");
}

test "coding plan missing fields are not invented" {
    const gpa = std.testing.allocator;
    var parsed = try json.parseFromSlice(json.Value, gpa,
        \\{"active":true}
    , .{});
    defer parsed.deinit();
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const got = try parseSummary(ar.allocator(), parsed.value);
    try std.testing.expect(got.active);
    try std.testing.expectEqual(@as(usize, 0), got.name.len);
    try std.testing.expectEqual(@as(usize, 0), got.price.len);
    try std.testing.expect(got.remaining_percent == null);
    try std.testing.expect(got.remaining_days == null);
    try std.testing.expectEqual(@as(usize, 0), got.period_end.len);
    try std.testing.expectEqual(@as(usize, 0), got.models.len);
    try std.testing.expect(!got.waitlist_known);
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
    try std.testing.expectEqual(@as(usize, 0), got.models.len);
}

test "coding plan waitlist field on the gateway is optional" {
    const gpa = std.testing.allocator;
    var parsed = try json.parseFromSlice(json.Value, gpa,
        \\{"active":false,"plan":null,"waitlist":"joined"}
    , .{});
    defer parsed.deinit();
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const got = try parseSummary(ar.allocator(), parsed.value);
    try std.testing.expect(got.waitlist);
    try std.testing.expect(got.waitlist_known);
    try std.testing.expect(!got.active);
}

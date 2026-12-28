//! Settings › Accounts' rules, as pure functions (crates/ui/src/settings/
//! accounts.rs, crates/ui/src/codegraff_jobs.rs): the engine's replies read
//! into plain structs, the usage meters' thresholds, the reset moment, the
//! ChatGPT row's states, the sign-in dialog's titles, and the copy each
//! state shows.
const std = @import("std");
const json = std.json;
const rules = @import("rules.zig");
const Allocator = std.mem.Allocator;

/// `USAGE_WARN_FRACTION`, `USAGE_CRITICAL_FRACTION`.
pub const warn_fraction: f32 = 0.80;
pub const critical_fraction: f32 = 0.95;

/// `UsageLevel`: indigo (the accent), amber, red.
pub const Level = enum { normal, warn, critical };

pub fn usageLevel(fraction: f32) Level {
    return if (fraction >= critical_fraction) .critical else if (fraction >= warn_fraction) .warn else .normal;
}

/// Why a `ListAgentAccounts` load happens (`LoadTrigger`).
pub const Trigger = enum { mount, retry, refresh, post_login, post_action };

/// Whether a load asks the engine to probe usage (`force_usage_for`): all but
/// the re-list after Switch/Forget, which rides the warm cache.
pub fn forceUsage(t: Trigger) bool {
    return t != .post_action;
}

/// The agents with their own sign-ins here, as the engine names them.
pub const Harness = enum {
    claude_code,
    codex,
    cursor,
    graff,

    pub fn wire(h: Harness) []const u8 {
        return switch (h) {
            .claude_code => "claude-code",
            .codex => "codex",
            .cursor => "cursor",
            .graff => "graff",
        };
    }
};

/// The provider cards in order: harness, name, CLI command (`PROVIDERS`).
pub const Provider = struct { harness: Harness, name: []const u8, cli: []const u8 };
pub const providers = [_]Provider{
    .{ .harness = .claude_code, .name = "Claude Code", .cli = "claude" },
    .{ .harness = .codex, .name = "Codex", .cli = "codex" },
    .{ .harness = .cursor, .name = "Cursor", .cli = "cursor-agent" },
};

/// One CLI plan rate-limit window (`AgentUsageWindow`).
pub const Window = struct {
    label: []const u8,
    used_fraction: f32,
    resets_ms: ?i64 = null,
};

/// `AgentAccount`.
pub const Account = struct {
    id: []const u8,
    harness: []const u8,
    email: ?[]const u8 = null,
    display_name: ?[]const u8 = null,
    plan_label: ?[]const u8 = null,
    active: bool = false,
    switchable: bool = false,
    usage: []const Window = &.{},
    usage_error: ?[]const u8 = null,

    /// The row's title (`email`, else the display name).
    pub fn title(a: Account) []const u8 {
        return a.email orelse a.display_name orelse "Unknown account";
    }
};

pub const Warning = struct { harness: []const u8, message: []const u8 };

/// `AgentAccountsSnapshot`.
pub const Snapshot = struct {
    accounts: []const Account = &.{},
    warnings: []const Warning = &.{},
};

/// One `ListGraffLogins` row (`GraffLoginProvider`).
pub const GraffLogin = struct {
    id: []const u8,
    name: []const u8,
    signed_in: bool = false,
    account: ?[]const u8 = null,
    plan_usage: ?bool = null,
    display_name: ?[]const u8 = null,
    organization: ?[]const u8 = null,
    plan_label: ?[]const u8 = null,
    usage_windows: []const Window = &.{},
    prepaid_cents: ?i64 = null,
    reset_credits: ?f64 = null,
    /// `needsSignIn`: the provider refused this sign-in the last time the
    /// engine checked it (accounts-by-agent).
    needs_sign_in: bool = false,
    /// `checkError`: why the engine's last check said nothing.
    check_error: ?[]const u8 = null,
};

/// `CodegraffUsage`'s reply when signed in.
pub const Usage = struct {
    email: []const u8,
    tier: []const u8,
    organization_name: ?[]const u8 = null,
    credits_micro_usd: i64 = 0,
    spend_30d_micro_usd: i64 = 0,
    requests_30d: i64 = 0,
    key_budget_monthly_micro_usd: ?i64 = null,
    key_spend_monthly_micro_usd: i64 = 0,
    key_budget_resets_at: []const u8 = "",
};

/// A CodeGraff PR-agent run (`CodegraffJob`). `pr` as the place shows it.
pub const Job = struct {
    id: []const u8 = "",
    kind: []const u8 = "",
    status: []const u8 = "",
    cancellable: bool = false,
    step: ?[]const u8 = null,
    repo: ?[]const u8 = null,
    pr: ?[]const u8 = null,
    title: ?[]const u8 = null,
    result_url: ?[]const u8 = null,
    @"error": ?[]const u8 = null,
};

/// `AgentLoginMode`.
pub const Mode = enum { paste_code, browser, host_browser, device_code, relay_browser };

/// `StartAgentLogin`'s reply.
pub const Start = struct {
    login_id: []const u8,
    url: []const u8,
    mode: Mode,
    code: ?[]const u8 = null,
};

pub const PollStatus = enum { pending, done, @"error" };
pub const Poll = struct { status: PollStatus, message: ?[]const u8 = null };

// Reading the replies. Strings are copied into `ar`.

fn str(ar: Allocator, o: json.ObjectMap, key: []const u8) !?[]const u8 {
    const v = o.get(key) orelse return null;
    return if (v == .string) try ar.dupe(u8, v.string) else null;
}

/// `key`'s string as text to draw and read aloud: `plainText`, at most
/// `max` bytes. Names, addresses and reasons come from the engine (and,
/// through it, from a provider), so none may carry a line break, a control
/// or bidi character, or run on without end.
fn shownStr(ar: Allocator, o: json.ObjectMap, key: []const u8, max: usize) !?[]const u8 {
    const v = o.get(key) orelse return null;
    return if (v == .string) try plainText(ar, v.string, max) else null;
}

/// The most an engine-given name, address or plan is drawn with, in bytes.
pub const shown_max = 256;
/// The most a "Couldn't check" reason is drawn with, in bytes.
pub const reason_max = 160;

/// `s` made safe to draw on one line and to read aloud: C0 and C1
/// controls and line or paragraph separators become a space; bidi
/// embeddings, overrides, isolates and marks, and invisible format
/// characters (zero-width space, word joiner, byte order mark) are dropped
/// (a joiner inside an emoji or a word stays); a byte that isn't UTF-8
/// becomes U+FFFD; spaces at either end go; and past `max` bytes it ends,
/// on a character boundary, in "…".
pub fn plainText(ar: Allocator, s: []const u8, max: usize) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const n: usize = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
        const cp: ?u21 = if (n == 0 or i + n > s.len) null else std.unicode.utf8Decode(s[i .. i + n]) catch null;
        const c = cp orelse {
            try out.appendSlice(ar, "\u{FFFD}");
            i += 1;
            continue;
        };
        const piece = s[i .. i + n];
        i += n;
        if (c < 0x20 or (c >= 0x7f and c < 0xa0) or c == 0x2028 or c == 0x2029) {
            try out.append(ar, ' ');
        } else if (c == 0x061c or c == 0x200b or c == 0x200e or c == 0x200f or (c >= 0x202a and c <= 0x202e) or (c >= 0x2060 and c <= 0x2064) or (c >= 0x2066 and c <= 0x2069) or c == 0xfeff) {
            continue;
        } else try out.appendSlice(ar, piece);
    }
    // No space at either end where a control or a line break was.
    const trimmed = std.mem.trim(u8, out.items, " ");
    if (trimmed.ptr != out.items.ptr or trimmed.len != out.items.len) {
        std.mem.copyForwards(u8, out.items[0..trimmed.len], trimmed);
        out.shrinkRetainingCapacity(trimmed.len);
    }
    if (out.items.len <= max) return out.items;
    const ellipsis = "\u{2026}";
    var end = max -| ellipsis.len;
    while (end > 0 and (out.items[end] & 0xc0) == 0x80) end -= 1;
    out.shrinkRetainingCapacity(end);
    try out.appendSlice(ar, ellipsis);
    return out.items;
}

fn flag(o: json.ObjectMap, key: []const u8) bool {
    const v = o.get(key) orelse return false;
    return v == .bool and v.bool;
}

fn number(o: json.ObjectMap, key: []const u8) ?f64 {
    const v = o.get(key) orelse return null;
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

fn int(o: json.ObjectMap, key: []const u8) ?i64 {
    const v = o.get(key) orelse return null;
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => null,
    };
}

fn array(v: ?json.Value) []const json.Value {
    const x = v orelse return &.{};
    return if (x == .array) x.array.items else &.{};
}

fn parseWindows(ar: Allocator, v: ?json.Value) ![]const Window {
    var windows: std.ArrayList(Window) = .empty;
    for (array(v)) |w| {
        if (w != .object) continue;
        const resets = try str(ar, w.object, "resetsAt");
        try windows.append(ar, .{
            .label = (try str(ar, w.object, "label")) orelse "",
            .used_fraction = @floatCast(number(w.object, "usedFraction") orelse 0),
            .resets_ms = if (resets) |r| rules.parseTime(r) else null,
        });
    }
    return windows.items;
}

pub fn parseSnapshot(ar: Allocator, v: json.Value) !Snapshot {
    if (v != .object) return error.Unexpected;
    var accounts: std.ArrayList(Account) = .empty;
    for (array(v.object.get("accounts"))) |item| {
        if (item != .object) continue;
        const o = item.object;
        try accounts.append(ar, .{
            .id = (try str(ar, o, "id")) orelse continue,
            .harness = (try str(ar, o, "harness")) orelse "",
            .email = try shownStr(ar, o, "email", shown_max),
            .display_name = try shownStr(ar, o, "displayName", shown_max),
            .plan_label = try shownStr(ar, o, "planLabel", shown_max),
            .active = flag(o, "active"),
            .switchable = flag(o, "switchable"),
            .usage = try parseWindows(ar, o.get("usageWindows")),
            .usage_error = try str(ar, o, "usageError"),
        });
    }
    var warnings: std.ArrayList(Warning) = .empty;
    for (array(v.object.get("warnings"))) |item| {
        if (item != .object) continue;
        try warnings.append(ar, .{
            .harness = (try str(ar, item.object, "harness")) orelse "",
            .message = (try str(ar, item.object, "message")) orelse "",
        });
    }
    return .{ .accounts = accounts.items, .warnings = warnings.items };
}

pub fn parseGraffLogins(ar: Allocator, v: json.Value) ![]const GraffLogin {
    if (v != .array) return error.Unexpected;
    var out: std.ArrayList(GraffLogin) = .empty;
    for (v.array.items) |item| {
        if (item != .object) continue;
        const o = item.object;
        const plan = o.get("planUsage");
        try out.append(ar, .{
            .id = (try str(ar, o, "id")) orelse continue,
            .name = (try shownStr(ar, o, "name", shown_max)) orelse "",
            .signed_in = flag(o, "signedIn"),
            .account = try shownStr(ar, o, "account", shown_max),
            .plan_usage = if (plan) |p| (if (p == .bool) p.bool else null) else null,
            .display_name = try shownStr(ar, o, "displayName", shown_max),
            .organization = try shownStr(ar, o, "organization", shown_max),
            .plan_label = try shownStr(ar, o, "planLabel", shown_max),
            .usage_windows = try parseWindows(ar, o.get("usageWindows")),
            .prepaid_cents = int(o, "prepaidCents"),
            .reset_credits = number(o, "resetCredits"),
            .needs_sign_in = flag(o, "needsSignIn"),
            .check_error = try shownStr(ar, o, "checkError", reason_max),
        });
    }
    return out.items;
}

/// `Option<CodegraffUsage>`: null when signed out.
pub fn parseUsage(ar: Allocator, v: json.Value) !?Usage {
    if (v == .null) return null;
    if (v != .object) return error.Unexpected;
    const o = v.object;
    return .{
        .email = (try str(ar, o, "email")) orelse "",
        .tier = (try str(ar, o, "tier")) orelse "",
        .organization_name = nonBlank(try shownStr(ar, o, "organization_name", shown_max)),
        .credits_micro_usd = int(o, "credits_micro_usd") orelse 0,
        .spend_30d_micro_usd = int(o, "spend_30d_micro_usd") orelse 0,
        .requests_30d = int(o, "requests_30d") orelse 0,
        .key_budget_monthly_micro_usd = int(o, "key_budget_monthly_micro_usd"),
        .key_spend_monthly_micro_usd = int(o, "key_spend_monthly_micro_usd") orelse 0,
        .key_budget_resets_at = (try str(ar, o, "key_budget_resets_at")) orelse "",
    };
}

/// `Option<CodegraffJobs>`: null when signed out.
pub fn parseJobs(ar: Allocator, v: json.Value) !?[]const Job {
    if (v == .null) return null;
    if (v != .object) return error.Unexpected;
    var out: std.ArrayList(Job) = .empty;
    for (array(v.object.get("jobs"))) |item| {
        if (item != .object) continue;
        const o = item.object;
        const pr: ?[]const u8 = if (o.get("pr")) |p| switch (p) {
            .integer => |n| try std.fmt.allocPrint(ar, "#{d}", .{n}),
            .string => |s| if (s.len == 0) null else if (s[0] == '#') try ar.dupe(u8, s) else try std.fmt.allocPrint(ar, "#{s}", .{s}),
            else => null,
        } else null;
        try out.append(ar, .{
            .id = (try str(ar, o, "id")) orelse "",
            .kind = (try str(ar, o, "kind")) orelse "",
            .status = (try str(ar, o, "status")) orelse "",
            .cancellable = flag(o, "cancellable"),
            .step = try str(ar, o, "step"),
            .repo = try str(ar, o, "repo"),
            .pr = pr,
            .title = try str(ar, o, "title"),
            .result_url = try str(ar, o, "result_url"),
            .@"error" = try str(ar, o, "error"),
        });
    }
    return out.items;
}

pub fn parseStart(ar: Allocator, v: json.Value) !Start {
    if (v != .object) return error.Unexpected;
    const o = v.object;
    const mode_s = (try str(ar, o, "mode")) orelse return error.Unexpected;
    const modes = .{ .{ "paste-code", Mode.paste_code }, .{ "browser", Mode.browser }, .{ "host-browser", Mode.host_browser }, .{ "device-code", Mode.device_code }, .{ "relay-browser", Mode.relay_browser } };
    const mode: Mode = inline for (modes) |m| {
        if (std.mem.eql(u8, mode_s, m[0])) break m[1];
    } else return error.Unexpected;
    return .{
        .login_id = (try str(ar, o, "loginId")) orelse return error.Unexpected,
        .url = (try str(ar, o, "url")) orelse "",
        .mode = mode,
        .code = try str(ar, o, "code"),
    };
}

pub fn parsePoll(ar: Allocator, v: json.Value) !Poll {
    if (v != .object) return error.Unexpected;
    const s = (try str(ar, v.object, "status")) orelse return error.Unexpected;
    const status = std.meta.stringToEnum(PollStatus, s) orelse return error.Unexpected;
    return .{ .status = status, .message = try str(ar, v.object, "message") };
}

// The page's rules.

/// Whether `a` is `h`'s (`provider_accounts` filters by it, in the engine's
/// order: switching must not move a row).
pub fn isOf(a: Account, h: Harness) bool {
    return std.mem.eql(u8, a.harness, h.wire());
}

/// Maps a chat/account wire harness string to its usage-reporting provider.
pub fn providerHarness(harness_wire: []const u8) ?Harness {
    if (std.mem.eql(u8, harness_wire, "claude") or std.mem.eql(u8, harness_wire, "claude-code")) return .claude_code;
    if (std.mem.eql(u8, harness_wire, "codex")) return .codex;
    if (std.mem.eql(u8, harness_wire, "cursor")) return .cursor;
    return null;
}

/// Human-readable provider title for account usage headers.
pub fn providerName(h: Harness) []const u8 {
    return switch (h) {
        .claude_code => "Claude Code",
        .codex => "Codex",
        .cursor => "Cursor",
        .graff => "graff",
    };
}

/// Whether `harness_wire` reports rate-limit usage windows.
pub fn reportsUsage(harness_wire: []const u8) bool {
    return providerHarness(harness_wire) != null;
}

fn matchesProvider(acc: Account, h: Harness) bool {
    return providerHarness(acc.harness) == h;
}

/// Maximum clamped usage fraction across `acc.usage`, or null when empty.
pub fn usedFraction(acc: Account) ?f32 {
    if (acc.usage.len == 0) return null;
    var best: f32 = 0;
    for (acc.usage) |w| {
        best = @max(best, std.math.clamp(w.used_fraction, 0, 1));
    }
    return best;
}

/// Whether a Cursor model draws from the first-party Cursor pool rather than Other.
pub fn cursorModelIsFirstParty(model: []const u8) bool {
    const m = std.mem.trim(u8, model, " \t\n\r");
    const prefixes = [_][]const u8{ "default", "auto", "composer", "vega", "grok", "cursor-grok" };
    for (prefixes) |prefix| {
        if (std.mem.startsWith(u8, m, prefix) and (m.len == prefix.len or m[prefix.len] == '-' or m[prefix.len] == '.')) {
            return true;
        }
    }
    return false;
}

/// Fraction shown on the footer ring for `(harness_wire, model)`.
/// Cursor prefers the pool matching `model` ("Cursor" vs "Other") before falling back to `usedFraction`.
pub fn ringFraction(acc: Account, harness_wire: []const u8, model: ?[]const u8) ?f32 {
    if (providerHarness(harness_wire) == .cursor) {
        if (model) |raw| {
            const m = std.mem.trim(u8, raw, " \t\n\r");
            if (m.len > 0) {
                const want = if (cursorModelIsFirstParty(m)) "Cursor" else "Other";
                for (acc.usage) |w| {
                    if (std.mem.eql(u8, w.label, want)) return std.math.clamp(w.used_fraction, 0, 1);
                }
            }
        }
    }
    return usedFraction(acc);
}

/// graff's provider id `codex` is only an alias of `chatgpt-new`, the
/// ChatGPT sign-in (graff_models.rs `canonical_provider`). Only a provider
/// id is mapped, never a model name such as `gpt-5-codex`.
pub fn canonicalGraffProvider(provider: []const u8) []const u8 {
    return if (std.mem.eql(u8, provider, "codex")) "chatgpt-new" else provider;
}

/// The model of a graff id saved on the `codex` alias (`codex/<m>` or
/// `codex:<m>`), else null.
fn codexAliasModel(id: []const u8) ?[]const u8 {
    if (id.len <= "codex/".len or !std.mem.startsWith(u8, id, "codex")) return null;
    if (id[5] != '/' and id[5] != ':') return null;
    return id[6..];
}

/// A saved graff model id on its canonical route: `codex/<m>` and
/// `codex:<m>` read as `chatgpt-new/<m>`; every other id comes back as is.
/// Only for graff's ids: another agent's `codex/…` is its own.
pub fn canonicalGraffModelId(alloc: Allocator, id: []const u8) Allocator.Error![]const u8 {
    const model = codexAliasModel(id) orelse return id;
    return std.fmt.allocPrint(alloc, "chatgpt-new/{s}", .{model});
}

/// Whether two graff model ids name the same model, either one possibly
/// saved on the `codex` alias.
pub fn sameGraffModel(a: []const u8, b: []const u8) bool {
    if (std.mem.eql(u8, a, b)) return true;
    const plan = "chatgpt-new/";
    if (codexAliasModel(a)) |m| {
        if (codexAliasModel(b)) |n| return std.mem.eql(u8, m, n);
        return std.mem.startsWith(u8, b, plan) and std.mem.eql(u8, b[plan.len..], m);
    }
    const n = codexAliasModel(b) orelse return false;
    return std.mem.startsWith(u8, a, plan) and std.mem.eql(u8, a[plan.len..], n);
}

/// The graff route a model id is served through, before `'/'` or `':'`, on
/// its canonical id (`codex/…` and `chatgpt-new/…` are both `"chatgpt-new"`).
pub fn graffRoute(model: ?[]const u8) ?[]const u8 {
    const raw = model orelse return null;
    const sep = std.mem.indexOfAny(u8, raw, "/:") orelse return null;
    if (sep == 0) return null;
    return canonicalGraffProvider(raw[0..sep]);
}

pub fn graffLoginToAccount(alloc: Allocator, g: GraffLogin, active: bool) Account {
    const plan_label: ?[]const u8 = if (g.account != null) blk: {
        break :blk if (g.plan_label) |pl|
            (std.fmt.allocPrint(alloc, "{s} \u{00b7} {s}", .{ g.name, pl }) catch pl)
        else
            g.name;
    } else g.plan_label;
    return .{
        .id = g.id,
        .harness = "graff",
        .email = g.account,
        .display_name = g.display_name orelse g.name,
        .plan_label = plan_label,
        .active = active,
        .switchable = false,
        .usage = g.usage_windows,
    };
}

fn findSignedInGraffWithUsage(logins: ?[]const GraffLogin, id: []const u8) ?GraffLogin {
    const rows = logins orelse return null;
    for (rows) |g| {
        if (g.signed_in and g.usage_windows.len > 0 and std.mem.eql(u8, g.id, id)) return g;
    }
    return null;
}

fn activeCliAccountWithUsage(snap: ?Snapshot, h: Harness) ?Account {
    const s = snap orelse return null;
    for (s.accounts) |acc| {
        if (matchesProvider(acc, h) and acc.active and acc.usage.len > 0) return acc;
    }
    return null;
}

pub fn graffActiveAccount(alloc: Allocator, snap: ?Snapshot, logins: ?[]const GraffLogin, model: ?[]const u8) ?Account {
    if (graffRoute(model)) |route| {
        // The ChatGPT plan (and its `codex` alias) is graff's own sign-in;
        // graff never reads the Codex CLI's login for it.
        if (std.mem.eql(u8, route, "chatgpt-new")) {
            if (findSignedInGraffWithUsage(logins, "chatgpt-new")) |g| return graffLoginToAccount(alloc, g, true);
            return null;
        }
        if (std.mem.eql(u8, route, "claude-agent")) {
            if (findSignedInGraffWithUsage(logins, "claude-agent")) |g| return graffLoginToAccount(alloc, g, true);
            if (activeCliAccountWithUsage(snap, .claude_code)) |acc| return acc;
            return null;
        }
        if (std.mem.eql(u8, route, "anthropic")) {
            if (findSignedInGraffWithUsage(logins, "anthropic")) |g| return graffLoginToAccount(alloc, g, true);
            return null;
        }
        if (std.mem.eql(u8, route, "xai") or std.mem.eql(u8, route, "grok")) {
            if (findSignedInGraffWithUsage(logins, "xai")) |g| return graffLoginToAccount(alloc, g, true);
            return null;
        }
        if (findSignedInGraffWithUsage(logins, route)) |g| return graffLoginToAccount(alloc, g, true);
        return null;
    }
    if (logins) |rows| {
        for (rows) |g| {
            if (g.signed_in and g.usage_windows.len > 0) return graffLoginToAccount(alloc, g, true);
        }
    }
    return null;
}

pub fn graffMatchingAccounts(alloc: Allocator, snap: ?Snapshot, logins: ?[]const GraffLogin, model: ?[]const u8) []Account {
    const chosen = graffActiveAccount(alloc, snap, logins, model);
    var out: std.ArrayList(Account) = .empty;
    if (logins) |rows| {
        for (rows) |g| {
            if (!g.signed_in or g.usage_windows.len == 0) continue;
            const is_active = if (chosen) |ch| std.mem.eql(u8, ch.harness, "graff") and std.mem.eql(u8, ch.id, g.id) else false;
            out.append(alloc, graffLoginToAccount(alloc, g, is_active)) catch {};
        }
    }
    if (snap) |s| if (graffRoute(model)) |route| {
        const cli_harness: ?Harness = if (std.mem.eql(u8, route, "claude-agent")) .claude_code else null;
        if (cli_harness) |h| {
            for (s.accounts) |acc| {
                if (!matchesProvider(acc, h)) continue;
                var item = acc;
                if (chosen) |ch| {
                    item.active = std.mem.eql(u8, ch.harness, acc.harness) and std.mem.eql(u8, ch.id, acc.id);
                }
                out.append(alloc, item) catch {};
            }
        }
    };
    return out.toOwnedSlice(alloc) catch &.{};
}

/// First active account belonging to `harness_wire`'s provider.
pub fn activeAccountForHarness(snap: Snapshot, harness_wire: []const u8) ?Account {
    const h = providerHarness(harness_wire) orelse return null;
    for (snap.accounts) |acc| {
        if (matchesProvider(acc, h) and acc.active) return acc;
    }
    return null;
}

/// Optimistically flips `active` inside `harness_wire` without reordering rows.
pub fn markSwitched(items: []Account, id: []const u8, harness_wire: []const u8) void {
    const h = providerHarness(harness_wire) orelse return;
    var found = false;
    for (items) |acc| {
        if (matchesProvider(acc, h) and std.mem.eql(u8, acc.id, id)) {
            found = true;
            break;
        }
    }
    if (!found) return;
    for (items) |*acc| {
        if (matchesProvider(acc.*, h)) acc.active = std.mem.eql(u8, acc.id, id);
    }
}

/// Joins each window's label and formatted reset time with ` · ` for tooltips.
pub fn usageResets(ar: Allocator, windows: []const Window, now_ms: i64, fixed_offset_s: ?i64) []const u8 {
    if (windows.len == 0) return "";
    var out: std.ArrayList(u8) = .empty;
    for (windows, 0..) |w, i| {
        if (i > 0) out.appendSlice(ar, " \u{00b7} ") catch return out.items;
        if (w.resets_ms) |at| {
            const off = fixed_offset_s orelse localOffset(at);
            var buf: [48]u8 = undefined;
            if (formatReset(&buf, at, now_ms, off)) |reset_str| {
                const part = std.fmt.allocPrint(ar, "{s}: {s}", .{ w.label, reset_str }) catch continue;
                out.appendSlice(ar, part) catch {};
            } else {
                out.appendSlice(ar, w.label) catch {};
            }
        } else {
            out.appendSlice(ar, w.label) catch {};
        }
    }
    return out.toOwnedSlice(ar) catch out.items;
}

pub fn countOf(s: Snapshot, h: Harness) usize {
    var n: usize = 0;
    for (s.accounts) |a| if (isOf(a, h)) {
        n += 1;
    };
    return n;
}

/// `GRAFF_LOGIN_PROVIDERS`' names.
const graff_names = [_][2][]const u8{
    .{ "xai", "xAI" },
    .{ "kimi", "Kimi" },
    .{ "zai", "Z.AI" },
    .{ "chatgpt-new", "ChatGPT" },
    .{ "anthropic", "Anthropic Console" },
    .{ "claude-agent", "Claude Agent" },
};

/// A graff provider's name for the sign-in dialog (`graff_provider_name`).
pub fn graffProviderName(id: ?[]const u8) []const u8 {
    const want = id orelse return "graff";
    for (graff_names) |n| if (std.mem.eql(u8, n[0], want)) return n[1];
    return "graff";
}

/// The dialog's title (`LoginFlow::title`).
pub fn loginTitle(buf: []u8, h: Harness, provider: ?[]const u8, reauthenticate: bool) []const u8 {
    return switch (h) {
        .codex => if (reauthenticate) "Sign in to ChatGPT (Codex)" else "Add Codex account",
        .cursor => "Connect Cursor",
        .graff => std.fmt.bufPrint(buf, "Sign in to {s}", .{graffProviderName(provider)}) catch "Sign in",
        .claude_code => "Add Claude account",
    };
}

/// graff's ChatGPT (plan) sign-in as its row shows it (`ChatgptPlanRow`).
pub const Chatgpt = union(enum) {
    /// The listing hasn't loaded, or failed.
    unknown,
    signed_out,
    ready: ?[]const u8,
    plan_off: ?[]const u8,

    pub fn rowFromListing(rows: ?[]const GraffLogin) ?GraffLogin {
        const list = rows orelse return null;
        for (list) |r| if (std.mem.eql(u8, r.id, "chatgpt-new")) return r;
        return null;
    }

    pub fn fromListing(rows: ?[]const GraffLogin) Chatgpt {
        const r = rowFromListing(rows) orelse return if (rows == null) .unknown else .signed_out;
        if (r.signed_in) return .{ .ready = r.account };
        if (r.plan_usage) |p| if (!p) return .{ .plan_off = r.account };
        return .signed_out;
    }
};

/// A graff provider row's line on this device (`statusLine` names
/// another).
pub fn graffStatus(buf: []u8, p: GraffLogin) []const u8 {
    if (!p.signed_in) return "Not signed in";
    return signedInLine(buf, p, null);
}

/// What an empty provider card says. Claude Code's and Codex's have a Sign
/// in button instead (`signInRow`).
pub fn emptyCopy(buf: []u8, p: Provider) []const u8 {
    return std.fmt.bufPrint(buf, "{s} isn't connected on this device. Connect it to run Cursor sessions.", .{p.name}) catch "";
}

/// An avatar's letter: the first character, upper case, or "?".
pub fn initial(buf: *[4]u8, s: []const u8) []const u8 {
    if (s.len == 0) return "?";
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return "?";
    if (n == 1) {
        buf[0] = std.ascii.toUpper(s[0]);
        return buf[0..1];
    }
    if (n > s.len) return "?";
    @memcpy(buf[0..n], s[0..n]);
    return buf[0..n];
}

/// "$12.34", with more places for small amounts (`format_micro_usd`).
pub fn formatMicroUsd(buf: []u8, amount: i64) []const u8 {
    const dollars: f64 = @as(f64, @floatFromInt(amount)) / 1_000_000.0;
    const a = @abs(dollars);
    return (if (a < 0.01)
        std.fmt.bufPrint(buf, "${d:.6}", .{dollars})
    else if (a < 1.0)
        std.fmt.bufPrint(buf, "${d:.4}", .{dollars})
    else
        std.fmt.bufPrint(buf, "${d:.2}", .{dollars})) catch "";
}

/// The key budget's meter, when there's a budget.
pub fn budgetWindow(u: Usage) ?Window {
    const limit = u.key_budget_monthly_micro_usd orelse return null;
    const fraction: f32 = if (limit <= 0) 1 else @floatCast(std.math.clamp(@as(f64, @floatFromInt(u.key_spend_monthly_micro_usd)) / @as(f64, @floatFromInt(limit)), 0, 1));
    return .{ .label = "Key budget", .used_fraction = fraction, .resets_ms = rules.parseTime(u.key_budget_resets_at) };
}

/// "NN% used".
pub fn percentUsed(buf: []u8, fraction: f32) []const u8 {
    const f = std.math.clamp(fraction, 0, 1);
    return std.fmt.bufPrint(buf, "{d}% used", .{@as(u32, @intFromFloat(@round(f * 100)))}) catch "";
}

const day_ms: i64 = 86_400_000;

/// The reset moment, absolute (`format_reset`): a clock time within ~22
/// hours, a weekday within a week, else month and day. `offset_s` is the
/// local zone's offset from UTC at that moment.
pub fn formatReset(buf: []u8, resets_ms: ?i64, now_ms: i64, offset_s: i64) ?[]const u8 {
    const at = resets_ms orelse return null;
    // chrono's `num_hours` truncates toward zero.
    const hours = @divTrunc(at - now_ms, 3_600_000);
    const local = at + offset_s * 1000;
    const days = @divFloor(local, day_ms);
    const in_day = @mod(local, day_ms);
    if (hours < 22) {
        const h = @divFloor(in_day, 3_600_000);
        const m = @divFloor(@mod(in_day, 3_600_000), 60_000);
        const h12 = if (@mod(h, 12) == 0) 12 else @mod(h, 12);
        return std.fmt.bufPrint(buf, "resets {d}:{d:0>2} {s}", .{ @as(u64, @intCast(h12)), @as(u64, @intCast(m)), if (h < 12) "AM" else "PM" }) catch null;
    }
    if (hours < 24 * 7) {
        const names = [_][]const u8{ "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" };
        return std.fmt.bufPrint(buf, "resets {s}", .{names[@intCast(@mod(days, 7))]}) catch null;
    }
    const md = monthDay(days);
    return std.fmt.bufPrint(buf, "resets {s} {d}", .{ month_names[md.month - 1], md.day }) catch null;
}

pub const month_names = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

/// The civil month and day of a day count from 1970-01-01 (Hinnant).
pub fn monthDay(days: i64) struct { month: u8, day: u8 } {
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m = if (mp < 10) mp + 3 else mp - 9;
    return .{ .month = @intCast(m), .day = @intCast(d) };
}

const Tm = extern struct {
    sec: c_int,
    min: c_int,
    hour: c_int,
    mday: c_int,
    mon: c_int,
    year: c_int,
    wday: c_int,
    yday: c_int,
    isdst: c_int,
    gmtoff: c_long,
    zone: ?[*:0]const u8,
};
extern "c" fn localtime_r(t: *const c_long, out: *Tm) ?*Tm;

/// The local zone's offset from UTC, in seconds, at `at_ms`.
pub fn localOffset(at_ms: i64) i64 {
    if (comptime @import("builtin").os.tag == .windows) return 0;
    const t: c_long = @intCast(@divFloor(at_ms, 1000));
    var tm: Tm = undefined;
    _ = localtime_r(&t, &tm) orelse return 0;
    return tm.gmtoff;
}

/// Still queued or running (`job_active`).
pub fn jobActive(j: Job) bool {
    const s = j.status;
    return std.mem.eql(u8, s, "queued") or std.mem.eql(u8, s, "pending") or std.mem.eql(u8, s, "running");
}

fn jobKind(j: Job) []const u8 {
    if (std.mem.eql(u8, j.kind, "pr_review")) return "PR review";
    if (std.mem.eql(u8, j.kind, "pr_describe")) return "PR description";
    return "PR agent job";
}

fn nonBlank(s: ?[]const u8) ?[]const u8 {
    const x = s orelse return null;
    return if (std.mem.trim(u8, x, " \t\n").len == 0) null else x;
}

/// A job row's title and "repo #pr · status" line (`job_summary`).
pub fn jobSummary(ar: Allocator, j: Job) !struct { title: []const u8, detail: []const u8 } {
    const kind = jobKind(j);
    const s = j.status;
    const eq = std.mem.eql;
    const status: []const u8 = if (eq(u8, s, "queued") or eq(u8, s, "pending"))
        "Queued"
    else if (eq(u8, s, "running")) blk: {
        const step = j.step orelse "";
        break :blk if (eq(u8, step, "reviewing")) "Reviewing…" else if (eq(u8, step, "describing")) "Describing…" else if (eq(u8, step, "posting")) "Posting…" else if (eq(u8, step, "working")) "Working…" else "Starting…";
    } else if (eq(u8, s, "completed"))
        "Done"
    else if (eq(u8, s, "cancelled"))
        "Cancelled"
    else if (eq(u8, s, "error"))
        (if (nonBlank(j.@"error")) |e| try std.fmt.allocPrint(ar, "Failed: {s}", .{e}) else "Failed")
    else
        s;
    const place: []const u8 = if (j.repo != null and j.pr != null)
        try std.fmt.allocPrint(ar, "{s} {s}", .{ j.repo.?, j.pr.? })
    else
        j.repo orelse j.pr orelse "";
    return .{
        .title = nonBlank(j.title) orelse kind,
        .detail = try std.fmt.allocPrint(ar, "{s} · {s}", .{ if (place.len == 0) kind else place, status }),
    };
}

// Settings › Accounts by agent (docs/test-plans/accounts-by-agent.md): each
// sign-in under the agent that uses it, and every row saying what is true.

/// The page's groups, in the order they show. A later agent with sign-ins
/// of its own adds its group here, before nothing else moves.
pub const Group = enum { codegraff, graff, claude_code, codex, cursor };

/// Where a row comes from: graff's listing (`ListGraffLogins`) or an
/// agent's own logins (`ListAgentAccounts`).
pub const Origin = enum { graff_listing, agent_account };

/// The group a sign-in sits under: every graff listing row (ChatGPT, Claude
/// Agent, Anthropic Console, xAI, Kimi, Z.AI, the `codex` alias and any id
/// the table doesn't know) is graff's, because only graff uses them; an
/// agent account is its agent's (`claude` and `claude-code` are Claude
/// Code's); an agent account of an agent without a group is null.
pub fn groupOf(origin: Origin, id: []const u8) ?Group {
    if (origin == .graff_listing) return .graff;
    const agents_groups = [_]struct { []const u8, Group }{
        .{ "claude-code", .claude_code },
        .{ "claude", .claude_code },
        .{ "codex", .codex },
        .{ "cursor", .cursor },
        .{ "graff", .graff },
    };
    for (agents_groups) |m| if (std.mem.eql(u8, id, m[0])) return m[1];
    return null;
}

/// The Accounts page's question to `ListHarnesses`: whether each agent
/// with a group is enabled on the selected device.
pub const AgentOn = struct { group: Group, enabled: bool };

/// `ListHarnesses`' reply, kept for the groups (`descriptorEnabled`: an
/// engine predating `enabled` answers by install and default).
pub fn parseAgents(ar: Allocator, v: json.Value) ![]const AgentOn {
    if (v != .array) return error.Unexpected;
    const agents = @import("agents.zig");
    var out: std.ArrayList(AgentOn) = .empty;
    for (v.array.items) |item| {
        if (item != .object) continue;
        const d = agents.parseDescriptor(ar, item.object) orelse continue;
        const g = groupOf(.agent_account, d.id.wire()) orelse continue;
        try out.append(ar, .{ .group = g, .enabled = agents.descriptorEnabled(d) });
    }
    return out.items;
}

/// Whether `group`'s agent is enabled in `list`; null while the list isn't
/// known (not loaded, or it failed). An agent the list leaves out is off.
pub fn agentEnabled(list: ?[]const AgentOn, group: Group) ?bool {
    const l = list orelse return null;
    for (l) |x| if (x.group == group) return x.enabled;
    return false;
}

/// graff's rows in the order the page shows them: ChatGPT, Claude Agent,
/// the Anthropic Console, xAI, Kimi, Z.AI, then any other in the listing's
/// order. graff's `codex` is only an alias of ChatGPT's sign-in: no row.
pub fn graffOrder(ar: Allocator, listing: []const GraffLogin) []const GraffLogin {
    const known = [_][]const u8{ "chatgpt-new", "claude-agent", "anthropic", "xai", "kimi", "zai" };
    var out: std.ArrayList(GraffLogin) = .empty;
    for (known) |id| for (listing) |g| if (std.mem.eql(u8, g.id, id)) {
        out.append(ar, g) catch return listing;
        break;
    };
    for (listing) |g| {
        if (std.mem.eql(u8, g.id, "codex")) continue;
        const is_known = for (known) |id| {
            if (std.mem.eql(u8, g.id, id)) break true;
        } else false;
        if (!is_known) out.append(ar, g) catch return listing;
    }
    return out.items;
}

/// A graff row's state. `plan_off` is ChatGPT's alone (its listing is the
/// only one with `planUsage`); `claude_code_signed_out` is Claude Agent's.
pub const SignInState = enum {
    not_signed_in,
    signed_in,
    /// The provider refused the sign-in (`needsSignIn`): "Sign-in expired".
    expired,
    plan_off,
    /// The last check said nothing (`checkError`): "Couldn't check: <why>".
    couldnt_check,
    /// Claude Agent on while Claude Code has no login in use.
    claude_code_signed_out,
};

fn isClaudeAgent(id: []const u8) bool {
    return std.mem.eql(u8, id, "claude-agent");
}

fn isChatgpt(id: []const u8) bool {
    return std.mem.eql(u8, canonicalGraffProvider(id), "chatgpt-new");
}

/// `g`'s state. `claude_code_signed_in` is `claudeCodeSignedIn` of the
/// selected device's snapshot. Order: expired, then plan off, then not
/// signed in, then Claude Code signed out (Claude Agent only), then
/// couldn't check, else signed in.
pub fn signInState(g: GraffLogin, claude_code_signed_in: bool) SignInState {
    if (g.needs_sign_in) return .expired;
    if (!g.signed_in) {
        // A ChatGPT sign-in without plan usage: graff's record holds a
        // token, but not one the plan can be used with.
        if (g.plan_usage) |on| if (!on) return .plan_off;
        return .not_signed_in;
    }
    if (isClaudeAgent(g.id) and !claude_code_signed_in) return .claude_code_signed_out;
    if (g.check_error != null) return .couldnt_check;
    return .signed_in;
}

/// What a row offers: at most one primary button, then quiet controls in
/// words, in order. No trash icon anywhere.
pub const Controls = struct {
    primary: ?[]const u8 = null,
    quiet: []const []const u8 = &.{},
    /// Its "Sign out" asks first, with `signOutWarning`'s line, before
    /// anything is sent.
    asks_first: bool = false,
};

/// The controls for graff row `provider` in `state`: Sign in (ChatGPT:
/// Continue with ChatGPT; Claude Agent: Turn on) while signed out; no
/// primary and a quiet Sign out (Claude Agent: Turn off; ChatGPT also
/// Manage usage) while signed in; Sign in again (ChatGPT: Continue with
/// ChatGPT) and Sign out when expired; Continue with ChatGPT, Use an API
/// key and Sign out with plan usage off; only Sign out (Turn off) when the
/// check said nothing; Sign in to Claude Code and Turn off when Claude Code
/// is signed out. The Anthropic Console's Sign out asks first.
pub fn controls(provider: []const u8, state: SignInState) Controls {
    const chatgpt = isChatgpt(provider);
    const agent = isClaudeAgent(provider);
    // The Console's sign out also signs the Anthropic CLI out (`signOutWarning`).
    const asks = std.mem.eql(u8, provider, "anthropic");
    const out: []const []const u8 = if (agent) &.{"Turn off"} else &.{"Sign out"};
    return switch (state) {
        .not_signed_in => .{ .primary = if (chatgpt) "Continue with ChatGPT" else if (agent) "Turn on" else "Sign in" },
        .signed_in => .{
            .quiet = if (chatgpt) &.{ "Manage usage", "Sign out" } else out,
            .asks_first = asks,
        },
        .expired => .{
            .primary = if (chatgpt) "Continue with ChatGPT" else if (agent) "Sign in to Claude Code" else "Sign in again",
            .quiet = out,
            .asks_first = asks,
        },
        .plan_off => .{ .primary = "Continue with ChatGPT", .quiet = &.{ "Use an API key", "Sign out" }, .asks_first = asks },
        .couldnt_check => .{ .quiet = out, .asks_first = asks },
        .claude_code_signed_out => .{ .primary = "Sign in to Claude Code", .quiet = &.{"Turn off"} },
    };
}

/// A tool row's controls (Claude Code, Codex, Cursor accounts): none while
/// in use; else Switch (when it can be switched to) and a quiet Forget in
/// words, where the trash icon was. Forget removes CodeGraff's saved copy;
/// it doesn't sign the CLI out, so it isn't called Sign out.
pub fn accountControls(acc: Account) Controls {
    if (acc.active) return .{};
    return .{ .primary = if (acc.switchable) "Switch" else null, .quiet = &.{"Forget"} };
}

/// A control's accessible name: the words on it, with what it acts on
/// ("Sign out of xAI", "Sign in to Kimi", "Turn off Claude Agent",
/// "Forget bea@example.test", "Switch to bea@example.test"). Words that
/// already name their subject ("Continue with ChatGPT", "Sign in to Claude
/// Code") are their own name.
pub fn controlName(buf: []u8, label: []const u8, subject: []const u8) []const u8 {
    const eql = std.mem.eql;
    const name = if (eql(u8, label, "Sign out"))
        std.fmt.bufPrint(buf, "Sign out of {s}", .{subject})
    else if (eql(u8, label, "Sign in") or eql(u8, label, "Sign in again") or eql(u8, label, "Switch"))
        std.fmt.bufPrint(buf, "{s} to {s}", .{ label, subject })
    else if (eql(u8, label, "Turn on") or eql(u8, label, "Turn off") or eql(u8, label, "Forget"))
        std.fmt.bufPrint(buf, "{s} {s}", .{ label, subject })
    else if (eql(u8, label, "Manage usage"))
        std.fmt.bufPrint(buf, "Manage {s} usage", .{subject})
    else if (eql(u8, label, "Use an API key"))
        // ChatGPT's key is OpenAI's.
        (if (isChatgpt(subject) or eql(u8, subject, "ChatGPT")) std.fmt.bufPrint(buf, "Use an OpenAI API key", .{}) else std.fmt.bufPrint(buf, "Use an API key for {s}", .{subject}))
    else
        return label;
    return name catch label;
}

/// What the row's status line needs besides the listing row.
pub const StatusContext = struct {
    /// Claude Agent: `claudeAgentWho`.
    claude_code_who: ?[]const u8 = null,
    /// The selected device's name when it isn't this one.
    device: ?[]const u8 = null,
};

/// "Signed in as <who>" (with the organization and prepaid balance), or
/// "Signed in on this device" ("on <device>").
fn signedInLine(buf: []u8, p: GraffLogin, device: ?[]const u8) []const u8 {
    const head = if (p.account) |who|
        std.fmt.bufPrint(buf, "Signed in as {s}", .{who}) catch return "Signed in"
    else
        std.fmt.bufPrint(buf, "Signed in on {s}", .{device orelse "this device"}) catch return "Signed in";
    var len = head.len;
    if (p.organization) |org| {
        if (std.fmt.bufPrint(buf[len..], " \u{00b7} {s}", .{org})) |tail| {
            len += tail.len;
        } else |_| {}
    }
    if (p.prepaid_cents) |cents| if (cents > 0) {
        const dollars = @divTrunc(cents, 100);
        const rem_cents: u64 = @intCast(@rem(cents, 100));
        if (std.fmt.bufPrint(buf[len..], " \u{00b7} ${d}.{d:0>2} prepaid", .{ dollars, rem_cents })) |tail| {
            len += tail.len;
        } else |_| {}
    };
    return buf[0..len];
}

/// A graff row's status line in `state`: "Not signed in"; "Signed in as
/// <who>" (with the organization and prepaid balance, as `graffStatus`) or
/// "Signed in on this device" ("on <device>" for another); "Sign-in
/// expired"; "Signed in as <who> · plan usage is off"; "Couldn't check:
/// <why>"; for Claude Agent "Uses your Claude Code sign-in (<who>)", "Off ·
/// lets graff run Claude on your Claude Code plan" and "Claude Code isn't
/// signed in".
pub fn statusLine(buf: []u8, g: GraffLogin, state: SignInState, ctx: StatusContext) []const u8 {
    const agent = isClaudeAgent(g.id);
    return switch (state) {
        .not_signed_in => if (agent) "Off \u{00b7} lets graff run Claude on your Claude Code plan" else "Not signed in",
        .expired => "Sign-in expired",
        .couldnt_check => std.fmt.bufPrint(buf, "Couldn't check: {s}", .{g.check_error orelse "no answer"}) catch "Couldn't check",
        .claude_code_signed_out => "Claude Code isn't signed in",
        .plan_off => {
            const head = signedInLine(buf, .{ .id = g.id, .name = g.name, .account = g.account }, ctx.device);
            const tail = std.fmt.bufPrint(buf[head.len..], " \u{00b7} plan usage is off", .{}) catch return head;
            return buf[0 .. head.len + tail.len];
        },
        .signed_in => if (agent)
            (if (ctx.claude_code_who) |who| std.fmt.bufPrint(buf, "Uses your Claude Code sign-in ({s})", .{who}) catch "Uses your Claude Code sign-in" else "Uses your Claude Code sign-in")
        else
            signedInLine(buf, g, ctx.device),
    };
}

fn isClaudeCode(acc: Account) bool {
    return groupOf(.agent_account, acc.harness) == .claude_code;
}

/// Whether Claude Code has a login in use on the selected device: an
/// active Claude Code account. Unknown (no snapshot) counts as signed in,
/// so the page never claims a sign-out it hasn't seen.
pub fn claudeCodeSignedIn(snap: ?Snapshot) bool {
    const s = snap orelse return true;
    for (s.accounts) |acc| if (acc.active and isClaudeCode(acc)) return true;
    return false;
}

/// The Claude Code account Claude Agent uses: the one in use in Claude
/// Code's group (its email, else its name), else what graff's listing
/// names.
pub fn claudeAgentWho(listing_account: ?[]const u8, snap: ?Snapshot) ?[]const u8 {
    if (snap) |s| for (s.accounts) |acc| if (acc.active and isClaudeCode(acc)) {
        if (acc.email orelse acc.display_name) |who| return who;
    };
    return listing_account;
}

/// A group's caption under its heading, or null (CodeGraff has none).
/// Claude Code's second clause shows only while Claude Agent is on.
pub fn caption(group: Group, claude_agent_on: bool) ?[]const u8 {
    return switch (group) {
        .codegraff => null,
        .graff => "graff runs models on these. No other agent uses them.",
        .claude_code => if (claude_agent_on) "Used by Claude Code, and by graff's Claude Agent." else "Used by Claude Code.",
        .codex => "Used by Codex. Separate from graff's ChatGPT sign-in.",
        .cursor => "Used by Cursor.",
    };
}

/// Whether `group` has a login on the selected device: graff, any listing
/// row signed in, expired or with plan usage off; an agent, any of its
/// accounts.
pub fn hasLogin(group: Group, snap: ?Snapshot, listing: ?[]const GraffLogin) bool {
    if (group == .graff) if (listing) |l| for (l) |g| {
        if (g.signed_in or g.needs_sign_in) return true;
        if (g.plan_usage) |on| if (!on) return true;
    };
    if (snap) |s| for (s.accounts) |acc| if (groupOf(.agent_account, acc.harness) == group) return true;
    return false;
}

/// Whether `group` shows: CodeGraff always; another when its agent is
/// enabled on the selected device or has a login there. `enabled` null is
/// not known yet (the agent list hasn't answered): shown.
pub fn groupShown(group: Group, enabled: ?bool, has_login: bool) bool {
    if (group == .codegraff) return true;
    const on = enabled orelse return true;
    return on or has_login;
}

/// A failed sign out, on its row: "Couldn't sign out of <name>: <why>". The
/// engine's own "Could not sign out of <id>: " is dropped from `why`, so the
/// provider is named once, by its name.
pub fn signOutFailure(buf: []u8, name: []const u8, why: []const u8) []const u8 {
    var reason = why;
    const lead = "Could not sign out of ";
    if (std.mem.startsWith(u8, reason, lead)) if (std.mem.indexOf(u8, reason, ": ")) |at| {
        reason = reason[at + 2 ..];
    };
    return std.fmt.bufPrint(buf, "Couldn't sign out of {s}: {s}", .{ name, reason }) catch "Couldn't sign out";
}

/// What a sign out says before it acts, when it does more than its words:
/// the Anthropic Console's also signs the Anthropic CLI out. `device` is
/// another device's name; null is this one.
pub fn signOutWarning(buf: []u8, provider: []const u8, device: ?[]const u8) ?[]const u8 {
    if (!std.mem.eql(u8, provider, "anthropic")) return null;
    return std.fmt.bufPrint(buf, "Also signs the Anthropic CLI out on {s}.", .{device orelse "this device"}) catch "Also signs the Anthropic CLI out.";
}

const testing = std.testing;

fn parsed(text: []const u8) !json.Parsed(json.Value) {
    return json.parseFromSlice(json.Value, testing.allocator, text, .{});
}

test "the ChatGPT row is ready only with plan usage" {
    try testing.expect(Chatgpt.fromListing(null) == .unknown);
    try testing.expect(Chatgpt.fromListing(&.{}) == .signed_out);
    try testing.expect(Chatgpt.fromListing(&.{.{ .id = "chatgpt-new", .name = "ChatGPT" }}) == .signed_out);
    const ready = Chatgpt.fromListing(&.{.{ .id = "chatgpt-new", .name = "ChatGPT", .signed_in = true, .plan_usage = true, .account = "a@b.c" }});
    try testing.expect(ready == .ready);
    const off = Chatgpt.fromListing(&.{.{ .id = "chatgpt-new", .name = "ChatGPT", .plan_usage = false, .account = "a@b.c" }});
    try testing.expect(off == .plan_off);
}

test "job rows name the PR and where the run is" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const p = try parsed(
        \\{"jobs": [
        \\ {"id": "j1", "kind": "pr_review", "status": "running", "step": "posting", "cancellable": false, "repo": "acme/api", "pr": 42, "title": "Fix login", "unknown_field": true},
        \\ {"id": "j2", "kind": "pr_describe", "status": "error", "error": "no access"},
        \\ {"id": "j3", "status": "pending", "pr": "#7"}]}
    );
    defer p.deinit();
    const jobs = (try parseJobs(ar, p.value)).?;
    try testing.expect(jobActive(jobs[0]));
    const running = try jobSummary(ar, jobs[0]);
    try testing.expectEqualStrings("Fix login", running.title);
    try testing.expectEqualStrings("acme/api #42 · Posting…", running.detail);
    // No title falls back to the kind; a failure carries its reason.
    try testing.expect(!jobActive(jobs[1]));
    const failed = try jobSummary(ar, jobs[1]);
    try testing.expectEqualStrings("PR description", failed.title);
    try testing.expectEqualStrings("PR description · Failed: no access", failed.detail);
    try testing.expect(jobActive(jobs[2]));
    try testing.expectEqualStrings("#7 · Queued", (try jobSummary(ar, jobs[2])).detail);
    try testing.expect((try parseJobs(ar, .null)) == null);
}

test "the visit's first load forces the usage probe; Switch and Forget don't" {
    try testing.expect(forceUsage(.mount));
    try testing.expect(forceUsage(.retry));
    try testing.expect(forceUsage(.refresh));
    try testing.expect(forceUsage(.post_login));
    try testing.expect(!forceUsage(.post_action));
}

test "usage thresholds match Harness" {
    try testing.expectEqual(Level.normal, usageLevel(0));
    try testing.expectEqual(Level.normal, usageLevel(0.79));
    try testing.expectEqual(Level.warn, usageLevel(0.80));
    try testing.expectEqual(Level.warn, usageLevel(0.94));
    try testing.expectEqual(Level.critical, usageLevel(0.95));
    try testing.expectEqual(Level.critical, usageLevel(1));
    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("42% used", percentUsed(&buf, 0.4249));
    try testing.expectEqualStrings("100% used", percentUsed(&buf, 1.3));
}

test "the reset moment is absolute: a clock time, a weekday, then month and day" {
    var buf: [32]u8 = undefined;
    // Thursday 2026-10-01 10:00 UTC.
    const now: i64 = rules.parseTime("2026-10-01T10:00:00Z").?;
    try testing.expect(formatReset(&buf, null, now, 0) == null);
    try testing.expectEqualStrings("resets 12:05 PM", formatReset(&buf, now + 125 * 60_000, now, 0).?);
    try testing.expectEqualStrings("resets 3:05 AM", formatReset(&buf, now + 125 * 60_000, now, -9 * 3600).?);
    try testing.expectEqualStrings("resets Sun", formatReset(&buf, now + 3 * day_ms, now, 0).?);
    try testing.expectEqualStrings("resets Oct 27", formatReset(&buf, now + 26 * day_ms, now, 0).?);
}

test "accounts keep the engine's order per provider" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const p = try parsed(
        \\{"accounts": [
        \\ {"id": "c1", "harness": "claude-code", "email": null, "planLabel": null, "active": false, "switchable": true},
        \\ {"id": "x1", "harness": "codex", "email": "a@x.test", "planLabel": "Plus", "active": false},
        \\ {"id": "c2", "harness": "claude-code", "email": "c@x.test", "planLabel": "Max", "active": true,
        \\  "usageWindows": [{"label": "5h", "usedFraction": 0.5, "resetsAt": "2026-10-01T12:00:00Z"}]}],
        \\ "warnings": [{"harness": "codex", "message": "Keychain said no"}]}
    );
    defer p.deinit();
    const s = try parseSnapshot(arena.allocator(), p.value);
    try testing.expectEqualStrings("c1", s.accounts[0].id);
    try testing.expectEqualStrings("c2", s.accounts[2].id);
    try testing.expectEqual(@as(usize, 2), countOf(s, .claude_code));
    try testing.expectEqual(@as(usize, 1), countOf(s, .codex));
    try testing.expectEqual(@as(usize, 0), countOf(s, .cursor));
    try testing.expectEqualStrings("Unknown account", s.accounts[0].title());
    try testing.expectEqual(@as(f32, 0.5), s.accounts[2].usage[0].used_fraction);
    try testing.expectEqual(rules.parseTime("2026-10-01T12:00:00Z"), s.accounts[2].usage[0].resets_ms);
    try testing.expectEqualStrings("Keychain said no", s.warnings[0].message);
}

test "sign-in dialog titles name the graff provider" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("Sign in to xAI", loginTitle(&buf, .graff, "xai", false));
    try testing.expectEqualStrings("Sign in to Kimi", loginTitle(&buf, .graff, "kimi", false));
    try testing.expectEqualStrings("Sign in to Z.AI", loginTitle(&buf, .graff, "zai", false));
    try testing.expectEqualStrings("Sign in to ChatGPT", loginTitle(&buf, .graff, "chatgpt-new", false));
    try testing.expectEqualStrings("Sign in to graff", loginTitle(&buf, .graff, null, false));
    try testing.expectEqualStrings("Sign in to graff", loginTitle(&buf, .graff, "nope", false));
    try testing.expectEqualStrings("Add Codex account", loginTitle(&buf, .codex, null, false));
    try testing.expectEqualStrings("Sign in to ChatGPT (Codex)", loginTitle(&buf, .codex, null, true));
    try testing.expectEqualStrings("Connect Cursor", loginTitle(&buf, .cursor, null, false));
    try testing.expectEqualStrings("Add Claude account", loginTitle(&buf, .claude_code, null, false));
}

test "organization billing: ignore invisible names and keep long right-to-left names legible" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blank = try parsed(
        \\{"organization_name":"\u200b \t\u202e\n"}
    );
    defer blank.deinit();
    try testing.expect((try parseUsage(arena.allocator(), blank.value)).?.organization_name == null);

    const long = comptime repeated("نور", 200);
    const reply = try parsed("{\"organization_name\":\"\\u202e" ++ long ++ "\"}");
    defer reply.deinit();
    const name = (try parseUsage(arena.allocator(), reply.value)).?.organization_name.?;
    try testing.expect(std.mem.startsWith(u8, name, "نور"));
    try testing.expect(std.mem.endsWith(u8, name, "…"));
    try testing.expect(name.len <= shown_max);
    try testing.expect(std.unicode.utf8ValidateSlice(name));
}

test "CodeGraff usage, money, the key budget, avatars and empty copy" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const p = try parsed(
        \\{"email": "ada@example.com", "tier": "Pro", "credits_micro_usd": 12340000, "spend_30d_micro_usd": 5000,
        \\ "requests_30d": 31, "key_budget_monthly_micro_usd": 20000000, "key_spend_monthly_micro_usd": 5000000,
        \\ "key_budget_resets_at": "2026-11-01T00:00:00Z"}
    );
    defer p.deinit();
    const u = (try parseUsage(arena.allocator(), p.value)).?;
    try testing.expectEqualStrings("Pro", u.tier);
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("$12.34", formatMicroUsd(&buf, u.credits_micro_usd));
    try testing.expectEqualStrings("$0.005000", formatMicroUsd(&buf, u.spend_30d_micro_usd));
    try testing.expectEqualStrings("$0.5000", formatMicroUsd(&buf, 500_000));
    try testing.expectEqual(@as(f32, 0.25), budgetWindow(u).?.used_fraction);
    try testing.expect((try parseUsage(arena.allocator(), .null)) == null);
    var ib: [4]u8 = undefined;
    try testing.expectEqualStrings("A", initial(&ib, "ada@example.com"));
    try testing.expectEqualStrings("?", initial(&ib, ""));
    // accounts-by-agent AB-C2: plain copy, no em dashes.
    try testing.expectEqualStrings("Cursor isn't connected on this device. Connect it to run Cursor sessions.", emptyCopy(&buf, providers[2]));
}

test "a login's start and poll replies" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const s = try parsed(
        \\{"loginId": "l1", "url": "https://example.com/oauth", "mode": "paste-code"}
    );
    defer s.deinit();
    const start = try parseStart(arena.allocator(), s.value);
    try testing.expectEqual(Mode.paste_code, start.mode);
    try testing.expectEqualStrings("l1", start.login_id);
    const q = try parsed(
        \\{"status": "pending", "message": "Still waiting"}
    );
    defer q.deinit();
    const poll = try parsePoll(arena.allocator(), q.value);
    try testing.expectEqual(PollStatus.pending, poll.status);
    try testing.expectEqualStrings("Still waiting", poll.message.?);
}

test "account usage rules: error parsing, ring fractions, Cursor pools, optimistic switch, and reset tooltip" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const p = try parsed(
        \\{"accounts": [
        \\ {"id": "c1", "harness": "claude-code", "email": "first@example.com", "active": true, "switchable": true,
        \\  "usageWindows": [{"label": "5h", "usedFraction": 0.24, "resetsAt": "2026-10-01T12:05:00Z"},
        \\                   {"label": "7d", "usedFraction": 1.30, "resetsAt": "2026-10-04T10:00:00Z"}]},
        \\ {"id": "c2", "harness": "claude-code", "email": "second@example.com", "active": false, "switchable": true,
        \\  "usageError": "Rate limit probe timed out"},
        \\ {"id": "cu1", "harness": "cursor", "email": "dev@example.com", "active": true, "switchable": false,
        \\  "usageWindows": [{"label": "Cursor", "usedFraction": 0.18}, {"label": "Other", "usedFraction": 0.72}]},
        \\ {"id": "cu2", "harness": "cursor", "email": "month@example.com", "active": false, "switchable": false,
        \\  "usageWindows": [{"label": "Month", "usedFraction": -0.2}]}
        \\]}
    );
    defer p.deinit();
    const s = try parseSnapshot(ar, p.value);

    try testing.expect(reportsUsage("claude"));
    try testing.expect(reportsUsage("claude-code"));
    try testing.expect(reportsUsage("codex"));
    try testing.expect(reportsUsage("cursor"));
    try testing.expect(!reportsUsage("graff"));
    try testing.expectEqualStrings("Claude Code", providerName(providerHarness("claude").?));
    try testing.expectEqualStrings("Rate limit probe timed out", s.accounts[1].usage_error.?);

    try testing.expectEqual(@as(?f32, 1.0), usedFraction(s.accounts[0]));
    try testing.expectEqual(@as(?f32, null), usedFraction(s.accounts[1]));
    try testing.expectEqual(@as(?f32, 0.0), usedFraction(s.accounts[3]));

    try testing.expect(cursorModelIsFirstParty("composer-2.5"));
    try testing.expect(cursorModelIsFirstParty("grok-4.7"));
    try testing.expect(cursorModelIsFirstParty("default"));
    try testing.expect(!cursorModelIsFirstParty("grokker-1"));
    try testing.expect(!cursorModelIsFirstParty("claude-opus-5-5"));
    try testing.expect(!cursorModelIsFirstParty("gpt-5.5"));

    try testing.expectEqual(@as(?f32, 0.18), ringFraction(s.accounts[2], "cursor", "composer-2.5"));
    try testing.expectEqual(@as(?f32, 0.72), ringFraction(s.accounts[2], "cursor", "claude-opus-5-5"));
    try testing.expectEqual(@as(?f32, 0.0), ringFraction(s.accounts[3], "cursor", "claude-opus-5-5"));

    try testing.expectEqualStrings("c1", activeAccountForHarness(s, "claude").?.id);
    markSwitched(@constCast(s.accounts), "c2", "claude-code");
    try testing.expect(!s.accounts[0].active);
    try testing.expect(s.accounts[1].active);
    try testing.expect(s.accounts[2].active); // unrelated harness untouched
    try testing.expectEqualStrings("c2", activeAccountForHarness(s, "claude-code").?.id);
    // Switching to an unknown id leaves active accounts untouched.
    markSwitched(@constCast(s.accounts), "missing", "claude-code");
    try testing.expect(s.accounts[1].active);

    const now_ms = rules.parseTime("2026-10-01T10:00:00Z").?;
    const tip = usageResets(ar, s.accounts[0].usage, now_ms, 0);
    try testing.expectEqualStrings("5h: resets 12:05 PM \u{00b7} 7d: resets Sun", tip);
    try testing.expectEqualStrings("Cursor \u{00b7} Other", usageResets(ar, s.accounts[2].usage, now_ms, 0));
    try testing.expectEqualStrings("", usageResets(ar, &.{}, now_ms, 0));
}

test "graff login metadata parsing, organization/prepaid status, and provider name" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const p = try parsed(
        \\[
        \\ {"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test","planLabel":"SuperGrok Heavy","prepaidCents":1250,"resetCredits":50.0,
        \\  "usageWindows":[{"label":"Credits","usedFraction":0.35,"resetsAt":"2027-02-01T00:00:00Z"}]},
        \\ {"id":"anthropic","name":"Anthropic Console","signedIn":true,"account":"ops@acme.test","organization":"Acme Labs","planLabel":"Max",
        \\  "usageWindows":[{"label":"Session","usedFraction":0.18},{"label":"Fable","usedFraction":0.85}]},
        \\ {"id":"claude-agent","name":"Claude Agent","signedIn":true,"account":"dev@studio.test","organization":"Studio Team","planLabel":"Claude Max 20x"}
        \\]
    );
    defer p.deinit();
    const rows = try parseGraffLogins(ar, p.value);
    try testing.expectEqual(@as(usize, 3), rows.len);
    try testing.expectEqualStrings("SuperGrok Heavy", rows[0].plan_label.?);
    try testing.expectEqual(@as(?i64, 1250), rows[0].prepaid_cents);
    try testing.expectEqual(@as(?f64, 50.0), rows[0].reset_credits);
    try testing.expectEqual(@as(usize, 1), rows[0].usage_windows.len);
    try testing.expectEqualStrings("Fable", rows[1].usage_windows[1].label);

    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("Signed in as ada@example.test \u{00b7} $12.50 prepaid", graffStatus(&buf, rows[0]));
    try testing.expectEqualStrings("Signed in as ops@acme.test \u{00b7} Acme Labs", graffStatus(&buf, rows[1]));
    try testing.expectEqualStrings("Claude Agent", graffProviderName("claude-agent"));
}

test "graff route selection and matching accounts preserve reportsUsage false" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();

    try testing.expect(!reportsUsage("graff"));
    try testing.expectEqualStrings("chatgpt-new", graffRoute("chatgpt-new/gpt-6-astra").?);
    try testing.expectEqualStrings("claude-agent", graffRoute("claude-agent:opus").?);
    try testing.expect(graffRoute("bare-model") == null);

    const logins_json = try parsed(
        \\[
        \\ {"id":"chatgpt-new","name":"ChatGPT","signedIn":true,"account":"dev@acme.test","planLabel":"Pro",
        \\  "usageWindows":[{"label":"Session","usedFraction":0.38},{"label":"Week","usedFraction":0.24}]},
        \\ {"id":"claude-agent","name":"Claude Agent","signedIn":true,"account":"cl@acme.test","planLabel":"Max",
        \\  "usageWindows":[{"label":"5h","usedFraction":0.42}]}
        \\]
    );
    defer logins_json.deinit();
    const logins = try parseGraffLogins(ar, logins_json.value);

    const snap_json = try parsed(
        \\{"accounts":[
        \\ {"id":"cx-1","harness":"codex","email":"cli@codex.test","planLabel":"Plus","active":true,"switchable":true,
        \\  "usageWindows":[{"label":"Session","usedFraction":0.61}]}
        \\]}
    );
    defer snap_json.deinit();
    const snap = try parseSnapshot(ar, snap_json.value);

    // The ChatGPT plan route uses graff's ChatGPT sign-in, even when a
    // Codex CLI login with usage exists.
    const chatgpt = graffActiveAccount(ar, snap, logins, "chatgpt-new/gpt-6-sol").?;
    try testing.expectEqualStrings("chatgpt-new", chatgpt.id);
    try testing.expectEqualStrings("ChatGPT \u{00b7} Pro", chatgpt.plan_label.?);
    // Without that sign-in there is no ring: never the Codex CLI's usage.
    try testing.expect(graffActiveAccount(ar, snap, &.{}, "chatgpt-new/gpt-6-sol") == null);

    // Non-plan API route shows no usage ring.
    try testing.expect(graffActiveAccount(ar, snap, logins, "deepseek/deepseek-v3.2") == null);

    // graff's sign-ins only; no Codex CLI account is listed for a plan chat.
    const matching = graffMatchingAccounts(ar, snap, logins, "chatgpt-new/gpt-6-astra");
    try testing.expectEqual(@as(usize, 2), matching.len);
    for (matching) |acc| try testing.expectEqualStrings("graff", acc.harness);
    try testing.expect(matching[0].active and !matching[1].active);
}

test "graff's codex alias reads as the ChatGPT plan route, and only graff's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();

    try testing.expectEqualStrings("chatgpt-new", graffRoute("codex/gpt-6-astra").?);
    try testing.expectEqualStrings("chatgpt-new", graffRoute("codex:gpt-6-astra").?);
    try testing.expectEqualStrings("chatgpt-new", canonicalGraffProvider("codex"));
    try testing.expectEqualStrings("openai", canonicalGraffProvider("openai"));
    try testing.expectEqualStrings("chatgpt-new/gpt-6-sol", try canonicalGraffModelId(ar, "codex/gpt-6-sol"));
    try testing.expectEqualStrings("chatgpt-new/gpt-6-sol", try canonicalGraffModelId(ar, "codex:gpt-6-sol"));
    try testing.expect(sameGraffModel("codex/gpt-6-sol", "chatgpt-new/gpt-6-sol"));
    try testing.expect(sameGraffModel("chatgpt-new/gpt-6-sol", "codex:gpt-6-sol"));
    try testing.expect(sameGraffModel("codex:gpt-6-sol", "codex/gpt-6-sol"));
    try testing.expect(!sameGraffModel("codex/gpt-6-sol", "chatgpt-new/gpt-6-astra"));
    try testing.expect(!sameGraffModel("codex/gpt-6-sol", "openai/gpt-6-sol"));
    // Model names that merely contain "codex", and other routes, stay.
    for ([_][]const u8{ "gpt-5-codex", "codex", "codex/", "codex:", "openai/gpt-5-codex", "chatgpt-new/gpt-5-codex", "openai-codex/gpt-6-sol", "codexish/gpt-6-sol" }) |kept| {
        try testing.expectEqualStrings(kept, try canonicalGraffModelId(ar, kept));
    }
    try testing.expect(!sameGraffModel("gpt-5-codex", "chatgpt-new/gpt-5-codex"));
    try testing.expectEqualStrings("openai", graffRoute("openai/gpt-5-codex").?);

    // A chat saved on the alias shows graff's ChatGPT sign-in, never the
    // Codex CLI's account.
    const logins_json = try parsed(
        \\[{"id":"chatgpt-new","name":"ChatGPT","signedIn":true,"account":"dev@acme.test","planLabel":"Pro",
        \\  "usageWindows":[{"label":"Session","usedFraction":0.38}]}]
    );
    defer logins_json.deinit();
    const logins = try parseGraffLogins(ar, logins_json.value);
    const snap: Snapshot = .{ .accounts = &.{.{ .id = "cx-1", .harness = "codex", .email = "cli@codex.test", .active = true, .usage = &.{.{ .label = "Session", .used_fraction = 0.61 }} }} };
    for ([_][]const u8{ "codex/gpt-6-astra", "codex:gpt-6-astra" }) |saved| {
        try testing.expectEqualStrings("chatgpt-new", graffActiveAccount(ar, snap, logins, saved).?.id);
        try testing.expect(graffActiveAccount(ar, snap, null, saved) == null);
        const matching = graffMatchingAccounts(ar, snap, logins, saved);
        try testing.expectEqual(@as(usize, 1), matching.len);
        try testing.expectEqualStrings("chatgpt-new", matching[0].id);
    }
}

// accounts-by-agent: the rules as tables (docs/test-plans/accounts-by-agent.md).
// Synthetic people only (`@example.test`).

const by_agent_ids = [_][]const u8{ "chatgpt-new", "codex", "claude-agent", "anthropic", "xai", "kimi", "zai", "synthetic-cloud", "" };

test "accounts by agent: groupOf puts every graff sign-in under graff and each tool's under its agent" {
    // AB-R1: ChatGPT, Claude Agent and the Console are graff's, not Codex's
    // or Claude Code's; an id the table doesn't know is graff's too (AB-X1).
    for (by_agent_ids) |id| {
        const got = groupOf(.graff_listing, id);
        if (!std.meta.eql(got, @as(?Group, .graff))) std.debug.print("graff listing {s}\n", .{id});
        try testing.expectEqual(@as(?Group, .graff), got);
    }
    const tools = [_]struct { []const u8, ?Group }{
        .{ "claude-code", .claude_code },
        .{ "claude", .claude_code },
        .{ "codex", .codex },
        .{ "cursor", .cursor },
        .{ "graff", .graff },
        // No group for an agent without sign-ins here (room for a later one).
        .{ "devin", null },
        .{ "", null },
    };
    for (tools) |t| {
        const got = groupOf(.agent_account, t[0]);
        if (!std.meta.eql(got, t[1])) std.debug.print("agent account {s}\n", .{t[0]});
        try testing.expectEqual(t[1], got);
    }
    // The page's order.
    const order = std.enums.values(Group);
    try testing.expectEqualSlices(Group, &.{ .codegraff, .graff, .claude_code, .codex, .cursor }, order);
}

test "accounts by agent: signInState over every listing state" {
    const S = SignInState;
    const cases = [_]struct { GraffLogin, bool, S }{
        // Not signed in, signed in, plan usage off (ChatGPT's record).
        .{ .{ .id = "xai", .name = "xAI" }, true, .not_signed_in },
        .{ .{ .id = "xai", .name = "xAI", .signed_in = true, .account = "ada@example.test" }, true, .signed_in },
        .{ .{ .id = "chatgpt-new", .name = "ChatGPT", .signed_in = true, .plan_usage = true }, true, .signed_in },
        .{ .{ .id = "chatgpt-new", .name = "ChatGPT", .plan_usage = false, .account = "ada@example.test" }, true, .plan_off },
        .{ .{ .id = "chatgpt-new", .name = "ChatGPT" }, true, .not_signed_in },
        // Expired outranks everything, plan usage off included.
        .{ .{ .id = "xai", .name = "xAI", .signed_in = true, .needs_sign_in = true }, true, .expired },
        .{ .{ .id = "xai", .name = "xAI", .signed_in = true, .needs_sign_in = true, .check_error = "no answer in time" }, true, .expired },
        .{ .{ .id = "chatgpt-new", .name = "ChatGPT", .plan_usage = false, .needs_sign_in = true }, true, .expired },
        .{ .{ .id = "anthropic", .name = "Anthropic Console", .signed_in = true, .needs_sign_in = true }, true, .expired },
        // Couldn't check: signed in, the check said nothing.
        .{ .{ .id = "xai", .name = "xAI", .signed_in = true, .check_error = "no answer in time" }, true, .couldnt_check },
        .{ .{ .id = "synthetic-cloud", .name = "Synthetic Cloud", .signed_in = true, .check_error = "the provider answered 503" }, true, .couldnt_check },
        // A check error on a row that isn't signed in is still not signed in.
        .{ .{ .id = "kimi", .name = "Kimi", .check_error = "no answer in time" }, true, .not_signed_in },
        // Claude Agent: on, off, on with Claude Code signed out.
        .{ .{ .id = "claude-agent", .name = "Claude Agent", .signed_in = true }, true, .signed_in },
        .{ .{ .id = "claude-agent", .name = "Claude Agent" }, true, .not_signed_in },
        .{ .{ .id = "claude-agent", .name = "Claude Agent" }, false, .not_signed_in },
        .{ .{ .id = "claude-agent", .name = "Claude Agent", .signed_in = true }, false, .claude_code_signed_out },
        // Only Claude Agent depends on Claude Code.
        .{ .{ .id = "anthropic", .name = "Anthropic Console", .signed_in = true }, false, .signed_in },
    };
    for (cases, 0..) |cs, i| {
        const got = signInState(cs[0], cs[1]);
        if (got != cs[2]) std.debug.print("case {d} ({s}): want {s}, got {s}\n", .{ i, cs[0].id, @tagName(cs[2]), @tagName(got) });
        try testing.expectEqual(cs[2], got);
    }
}

fn expectControls(want: Controls, got: Controls, what: []const u8) !void {
    errdefer std.debug.print("controls for {s}: primary {?s}, {d} quiet, asks_first {}\n", .{ what, got.primary, got.quiet.len, got.asks_first });
    if (want.primary) |p| try testing.expectEqualStrings(p, got.primary orelse "(none)") else try testing.expect(got.primary == null);
    try testing.expectEqual(want.quiet.len, got.quiet.len);
    for (want.quiet, got.quiet) |w, g| try testing.expectEqualStrings(w, g);
    try testing.expectEqual(want.asks_first, got.asks_first);
}

test "accounts by agent: controls for every provider and state" {
    const S = SignInState;
    const generic = [_][]const u8{ "xai", "kimi", "zai", "synthetic-cloud" };
    // AB-R3: the same everywhere, and no primary button while signed in.
    for (generic) |id| {
        try expectControls(.{ .primary = "Sign in" }, controls(id, S.not_signed_in), id);
        try expectControls(.{ .quiet = &.{"Sign out"} }, controls(id, S.signed_in), id);
        try expectControls(.{ .primary = "Sign in again", .quiet = &.{"Sign out"} }, controls(id, S.expired), id);
        // Couldn't check: nothing that can't work, only the local sign out.
        try expectControls(.{ .quiet = &.{"Sign out"} }, controls(id, S.couldnt_check), id);
    }
    // ChatGPT.
    try expectControls(.{ .primary = "Continue with ChatGPT" }, controls("chatgpt-new", S.not_signed_in), "chatgpt");
    try expectControls(.{ .quiet = &.{ "Manage usage", "Sign out" } }, controls("chatgpt-new", S.signed_in), "chatgpt");
    try expectControls(.{ .primary = "Continue with ChatGPT", .quiet = &.{"Sign out"} }, controls("chatgpt-new", S.expired), "chatgpt");
    try expectControls(.{ .primary = "Continue with ChatGPT", .quiet = &.{ "Use an API key", "Sign out" } }, controls("chatgpt-new", S.plan_off), "chatgpt");
    try expectControls(.{ .quiet = &.{"Sign out"} }, controls("chatgpt-new", S.couldnt_check), "chatgpt");
    // Claude Agent: a switch graff keeps, not a sign-in of its own (AB-R5).
    try expectControls(.{ .primary = "Turn on" }, controls("claude-agent", S.not_signed_in), "claude-agent");
    try expectControls(.{ .quiet = &.{"Turn off"} }, controls("claude-agent", S.signed_in), "claude-agent");
    try expectControls(.{ .primary = "Sign in to Claude Code", .quiet = &.{"Turn off"} }, controls("claude-agent", S.claude_code_signed_out), "claude-agent");
    try expectControls(.{ .quiet = &.{"Turn off"} }, controls("claude-agent", S.couldnt_check), "claude-agent");
    // The Anthropic Console: its sign out asks first (AB-R6).
    try expectControls(.{ .primary = "Sign in" }, controls("anthropic", S.not_signed_in), "anthropic");
    try expectControls(.{ .quiet = &.{"Sign out"}, .asks_first = true }, controls("anthropic", S.signed_in), "anthropic");
    try expectControls(.{ .primary = "Sign in again", .quiet = &.{"Sign out"}, .asks_first = true }, controls("anthropic", S.expired), "anthropic");
    try expectControls(.{ .quiet = &.{"Sign out"}, .asks_first = true }, controls("anthropic", S.couldnt_check), "anthropic");
    // AB-X10: every state that had the trash icon keeps a way out in words.
    for ([_][]const u8{ "chatgpt-new", "claude-agent", "anthropic", "xai", "kimi", "zai", "synthetic-cloud" }) |id| {
        for ([_]S{ .signed_in, .expired, .couldnt_check }) |state| {
            const quiet = controls(id, state).quiet;
            const out = if (std.mem.eql(u8, id, "claude-agent")) "Turn off" else "Sign out";
            var found = false;
            for (quiet) |q| found = found or std.mem.eql(u8, q, out);
            if (!found) std.debug.print("{s} {s}: no {s}\n", .{ id, @tagName(state), out });
            try testing.expect(found);
        }
    }
}

test "accounts by agent: a tool account offers Switch and Forget in words, nothing while in use" {
    try expectControls(.{}, accountControls(.{ .id = "c1", .harness = "claude-code", .email = "ada@example.test", .active = true, .switchable = true }), "in use");
    try expectControls(.{ .primary = "Switch", .quiet = &.{"Forget"} }, accountControls(.{ .id = "c2", .harness = "claude-code", .email = "bea@example.test", .switchable = true }), "switchable");
    try expectControls(.{ .quiet = &.{"Forget"} }, accountControls(.{ .id = "x1", .harness = "codex", .email = "kit@example.test" }), "saved only");
}

test "accounts by agent: each control's accessible name says what it acts on" {
    var buf: [128]u8 = undefined;
    const cases = [_][3][]const u8{
        .{ "Sign out", "xAI", "Sign out of xAI" },
        .{ "Sign in", "Kimi", "Sign in to Kimi" },
        .{ "Sign in again", "xAI", "Sign in again to xAI" },
        .{ "Turn off", "Claude Agent", "Turn off Claude Agent" },
        .{ "Turn on", "Claude Agent", "Turn on Claude Agent" },
        .{ "Continue with ChatGPT", "ChatGPT", "Continue with ChatGPT" },
        .{ "Sign in to Claude Code", "Claude Agent", "Sign in to Claude Code" },
        .{ "Manage usage", "ChatGPT", "Manage ChatGPT usage" },
        .{ "Use an API key", "ChatGPT", "Use an OpenAI API key" },
        .{ "Forget", "bea@example.test", "Forget bea@example.test" },
        .{ "Switch", "bea@example.test", "Switch to bea@example.test" },
    };
    for (cases) |cs| try testing.expectEqualStrings(cs[2], controlName(&buf, cs[0], cs[1]));
}

test "accounts by agent: every row's status line says what is true" {
    var buf: [256]u8 = undefined;
    const S = SignInState;
    const xai: GraffLogin = .{ .id = "xai", .name = "xAI", .signed_in = true, .account = "ada@example.test" };
    try testing.expectEqualStrings("Not signed in", statusLine(&buf, .{ .id = "kimi", .name = "Kimi" }, S.not_signed_in, .{}));
    try testing.expectEqualStrings("Signed in as ada@example.test", statusLine(&buf, xai, S.signed_in, .{}));
    // The organization and prepaid balance stay, as today.
    try testing.expectEqualStrings("Signed in as ops@example.test \u{00b7} Synthetic Labs \u{00b7} $12.50 prepaid", statusLine(&buf, .{ .id = "anthropic", .name = "Anthropic Console", .signed_in = true, .account = "ops@example.test", .organization = "Synthetic Labs", .prepaid_cents = 1250 }, S.signed_in, .{}));
    // No account: where it is signed in (AB-X7: another device by name).
    try testing.expectEqualStrings("Signed in on this device", statusLine(&buf, .{ .id = "zai", .name = "Z.AI", .signed_in = true }, S.signed_in, .{}));
    try testing.expectEqualStrings("Signed in on Build box", statusLine(&buf, .{ .id = "zai", .name = "Z.AI", .signed_in = true }, S.signed_in, .{ .device = "Build box" }));
    // ChatGPT ready: no "using your ChatGPT plan" tail; the plan chip says it.
    try testing.expectEqualStrings("Signed in as ada@example.test", statusLine(&buf, .{ .id = "chatgpt-new", .name = "ChatGPT", .signed_in = true, .plan_usage = true, .account = "ada@example.test" }, S.signed_in, .{}));
    try testing.expectEqualStrings("Sign-in expired", statusLine(&buf, .{ .id = "xai", .name = "xAI", .signed_in = true, .needs_sign_in = true, .account = "ada@example.test" }, S.expired, .{}));
    try testing.expectEqualStrings("Signed in as ada@example.test \u{00b7} plan usage is off", statusLine(&buf, .{ .id = "chatgpt-new", .name = "ChatGPT", .plan_usage = false, .account = "ada@example.test" }, S.plan_off, .{}));
    try testing.expectEqualStrings("Signed in on this device \u{00b7} plan usage is off", statusLine(&buf, .{ .id = "chatgpt-new", .name = "ChatGPT", .plan_usage = false }, S.plan_off, .{}));
    try testing.expectEqualStrings("Couldn't check: no answer in time", statusLine(&buf, .{ .id = "xai", .name = "xAI", .signed_in = true, .check_error = "no answer in time" }, S.couldnt_check, .{}));
    // Claude Agent names the Claude Code sign-in it uses.
    const agent: GraffLogin = .{ .id = "claude-agent", .name = "Claude Agent", .signed_in = true, .account = "old@example.test" };
    try testing.expectEqualStrings("Uses your Claude Code sign-in (bea@example.test)", statusLine(&buf, agent, S.signed_in, .{ .claude_code_who = "bea@example.test" }));
    try testing.expectEqualStrings("Uses your Claude Code sign-in", statusLine(&buf, .{ .id = "claude-agent", .name = "Claude Agent", .signed_in = true }, S.signed_in, .{}));
    try testing.expectEqualStrings("Off \u{00b7} lets graff run Claude on your Claude Code plan", statusLine(&buf, .{ .id = "claude-agent", .name = "Claude Agent" }, S.not_signed_in, .{}));
    try testing.expectEqualStrings("Claude Code isn't signed in", statusLine(&buf, agent, S.claude_code_signed_out, .{}));
}

test "accounts by agent: Claude Agent names the Claude Code account in use" {
    const two: Snapshot = .{ .accounts = &.{
        .{ .id = "c1", .harness = "claude-code", .email = "ada@example.test", .switchable = true },
        .{ .id = "c2", .harness = "claude-code", .email = "bea@example.test", .active = true, .switchable = true },
        .{ .id = "x1", .harness = "codex", .email = "kit@example.test", .active = true },
    } };
    // AB-X3: the one in use, not the first, and not graff's older note.
    try testing.expectEqualStrings("bea@example.test", claudeAgentWho("old@example.test", two) orelse "(none)");
    // A name when there is no email.
    const named: Snapshot = .{ .accounts = &.{.{ .id = "c3", .harness = "claude", .display_name = "Kit", .active = true }} };
    try testing.expectEqualStrings("Kit", claudeAgentWho(null, named) orelse "(none)");
    // None in use: what graff's listing names, else nothing.
    const idle: Snapshot = .{ .accounts = &.{.{ .id = "c1", .harness = "claude-code", .email = "ada@example.test" }} };
    try testing.expectEqualStrings("old@example.test", claudeAgentWho("old@example.test", idle) orelse "(none)");
    try testing.expect(claudeAgentWho(null, idle) == null);
    try testing.expectEqualStrings("old@example.test", claudeAgentWho("old@example.test", null) orelse "(none)");

    try testing.expect(claudeCodeSignedIn(two));
    try testing.expect(claudeCodeSignedIn(named));
    try testing.expect(!claudeCodeSignedIn(idle));
    try testing.expect(!claudeCodeSignedIn(.{}));
    // Only Claude Code's accounts count.
    try testing.expect(!claudeCodeSignedIn(.{ .accounts = &.{.{ .id = "x1", .harness = "codex", .active = true }} }));
    // Not loaded yet: never claim it's signed out.
    try testing.expect(claudeCodeSignedIn(null));
}

test "accounts by agent: each group's caption" {
    for ([_]bool{ false, true }) |on| {
        try testing.expect(caption(.codegraff, on) == null);
        try testing.expectEqualStrings("graff runs models on these. No other agent uses them.", caption(.graff, on) orelse "(none)");
        try testing.expectEqualStrings("Used by Codex. Separate from graff's ChatGPT sign-in.", caption(.codex, on) orelse "(none)");
        try testing.expectEqualStrings("Used by Cursor.", caption(.cursor, on) orelse "(none)");
    }
    try testing.expectEqualStrings("Used by Claude Code, and by graff's Claude Agent.", caption(.claude_code, true) orelse "(none)");
    try testing.expectEqualStrings("Used by Claude Code.", caption(.claude_code, false) orelse "(none)");
    // Plain copy: no em dashes in any caption.
    for (std.enums.values(Group)) |g| for ([_]bool{ false, true }) |on| {
        if (caption(g, on)) |text| try testing.expect(std.mem.indexOf(u8, text, "\u{2014}") == null);
    };
}

test "accounts by agent: a group shows when its agent is enabled or has a login there" {
    // AB-R2 and AB-X2.
    const Case = struct { Group, ?bool, bool, bool };
    const cases = [_]Case{
        .{ .codegraff, false, false, true },
        .{ .codegraff, null, false, true },
        .{ .graff, true, false, true },
        .{ .graff, false, false, false },
        .{ .graff, false, true, true },
        .{ .claude_code, true, false, true },
        .{ .claude_code, false, false, false },
        .{ .claude_code, false, true, true },
        .{ .codex, false, false, false },
        .{ .codex, false, true, true },
        .{ .cursor, false, false, false },
        .{ .cursor, true, false, true },
        // The agent list not known yet: shown (AB-Q4).
        .{ .cursor, null, false, true },
        .{ .graff, null, false, true },
    };
    for (cases, 0..) |cs, i| {
        const got = groupShown(cs[0], cs[1], cs[2]);
        if (got != cs[3]) std.debug.print("case {d}: {s} enabled {any} login {any}\n", .{ i, @tagName(cs[0]), cs[1], cs[2] });
        try testing.expectEqual(cs[3], got);
    }
}

test "accounts by agent: what counts as a login for a group" {
    const snap: Snapshot = .{ .accounts = &.{
        .{ .id = "x1", .harness = "codex", .email = "kit@example.test" },
        .{ .id = "c1", .harness = "claude", .email = "ada@example.test" },
    } };
    try testing.expect(hasLogin(.codex, snap, null));
    try testing.expect(hasLogin(.claude_code, snap, null));
    try testing.expect(!hasLogin(.cursor, snap, null));
    try testing.expect(!hasLogin(.cursor, null, null));
    const signed_out = [_]GraffLogin{ .{ .id = "xai", .name = "xAI" }, .{ .id = "chatgpt-new", .name = "ChatGPT" } };
    try testing.expect(!hasLogin(.graff, snap, &signed_out));
    try testing.expect(!hasLogin(.graff, snap, null));
    try testing.expect(hasLogin(.graff, null, &.{.{ .id = "kimi", .name = "Kimi", .signed_in = true }}));
    // Plan usage off is still a sign-in; so is an expired one.
    try testing.expect(hasLogin(.graff, null, &.{.{ .id = "chatgpt-new", .name = "ChatGPT", .plan_usage = false }}));
    try testing.expect(hasLogin(.graff, null, &.{.{ .id = "xai", .name = "xAI", .needs_sign_in = true }}));
    // graff's listing is not Codex's or Claude Code's.
    try testing.expect(!hasLogin(.codex, .{}, &.{.{ .id = "chatgpt-new", .name = "ChatGPT", .signed_in = true }}));
    try testing.expect(!hasLogin(.claude_code, .{}, &.{.{ .id = "claude-agent", .name = "Claude Agent", .signed_in = true }}));
}

test "accounts by agent: the Console's sign out says it also signs the Anthropic CLI out" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("Also signs the Anthropic CLI out on this device.", signOutWarning(&buf, "anthropic", null) orelse "(none)");
    // AB-X7: another device by its name.
    try testing.expectEqualStrings("Also signs the Anthropic CLI out on Build box.", signOutWarning(&buf, "anthropic", "Build box") orelse "(none)");
    for ([_][]const u8{ "chatgpt-new", "claude-agent", "xai", "kimi", "zai", "synthetic-cloud" }) |id| {
        try testing.expect(signOutWarning(&buf, id, null) == null);
    }
}

test "accounts by agent: the listing reads needsSignIn and checkError" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const p = try parsed(
        \\[{"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test","needsSignIn":true},
        \\ {"id":"kimi","name":"Kimi","signedIn":true,"checkError":"no answer in time"},
        \\ {"id":"zai","name":"Z.AI","signedIn":true}]
    );
    defer p.deinit();
    const rows = try parseGraffLogins(arena.allocator(), p.value);
    try testing.expect(rows[0].needs_sign_in);
    try testing.expect(rows[0].check_error == null);
    try testing.expect(!rows[1].needs_sign_in);
    try testing.expectEqualStrings("no answer in time", rows[1].check_error orelse "(none)");
    try testing.expect(!rows[2].needs_sign_in and rows[2].check_error == null);
}

// accounts-by-agent: the implementer's rule tests (rows AB-R12 to AB-R14).

test "accounts by agent: graff's rows in the pinned order, the codex alias left out" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const listing = [_]GraffLogin{
        .{ .id = "xai", .name = "xAI" },
        .{ .id = "synthetic-plan", .name = "Synthetic Plan" },
        .{ .id = "kimi", .name = "Kimi" },
        .{ .id = "codex", .name = "old Codex" },
        .{ .id = "zai", .name = "Z.AI" },
        .{ .id = "chatgpt-new", .name = "ChatGPT" },
        .{ .id = "synthetic-cloud", .name = "Synthetic Cloud" },
        .{ .id = "anthropic", .name = "Anthropic Console" },
        .{ .id = "claude-agent", .name = "Claude Agent" },
    };
    const got = graffOrder(arena.allocator(), &listing);
    const want = [_][]const u8{ "chatgpt-new", "claude-agent", "anthropic", "xai", "kimi", "zai", "synthetic-plan", "synthetic-cloud" };
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(w, g.id);
    // A listing without some of them: the rest keep their places.
    const some = graffOrder(arena.allocator(), &.{ .{ .id = "zai", .name = "Z.AI" }, .{ .id = "chatgpt-new", .name = "ChatGPT" } });
    try testing.expectEqualStrings("chatgpt-new", some[0].id);
    try testing.expectEqualStrings("zai", some[1].id);
    try testing.expectEqual(@as(usize, 0), graffOrder(arena.allocator(), &.{}).len);
}

test "accounts by agent: a failed sign out names the provider once, and why" {
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("Couldn't sign out of xAI: permission denied", signOutFailure(&buf, "xAI", "permission denied"));
    // The engine's own lead-in is not said twice.
    try testing.expectEqualStrings("Couldn't sign out of xAI: Permission denied (os error 13)", signOutFailure(&buf, "xAI", "Could not sign out of xai: Permission denied (os error 13)"));
    try testing.expectEqualStrings("Couldn't sign out of ChatGPT: graff did not finish signing out.", signOutFailure(&buf, "ChatGPT", "graff did not finish signing out."));
}

test "accounts by agent: the agent list says which groups' agents are on" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const p = try parsed(
        \\[{"id":"graff","name":"graff","enabled":false},
        \\ {"id":"claude-code","name":"Claude Code","installed":true},
        \\ {"id":"codex","name":"Codex","installed":false},
        \\ {"id":"devin","name":"Devin","enabled":true},
        \\ {"id":"cursor","name":"Cursor","enabled":true}]
    );
    defer p.deinit();
    const list = try parseAgents(arena.allocator(), p.value);
    try testing.expectEqual(@as(?bool, false), agentEnabled(list, .graff));
    // No `enabled` (an older engine): installed and on by default.
    try testing.expectEqual(@as(?bool, true), agentEnabled(list, .claude_code));
    try testing.expectEqual(@as(?bool, false), agentEnabled(list, .codex));
    try testing.expectEqual(@as(?bool, true), agentEnabled(list, .cursor));
    // Not known yet: null, so every group shows.
    try testing.expectEqual(@as(?bool, null), agentEnabled(null, .cursor));
    // An agent the list leaves out is off.
    try testing.expectEqual(@as(?bool, false), agentEnabled(&.{}, .codex));
    try testing.expectError(error.Unexpected, parseAgents(arena.allocator(), .null));
}

test "accounts by agent: engine text is made plain to draw and read aloud" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "ada@example.test", "ada@example.test" },
        // Line breaks, tabs and other controls: a space each.
        .{ "ada\n@example.test", "ada @example.test" },
        .{ "a\x00b\tc\x1b[31m\x7f\u{0085}d", "a b c [31m  d" },
        .{ "Synthetic\u{2028}Labs", "Synthetic Labs" },
        // Bidi overrides, isolates and marks, and invisible characters, gone.
        .{ "x\u{202E}IA", "xIA" },
        .{ "\u{2066}ada\u{2069}\u{200F}@\u{200B}example.test\u{FEFF}\u{2060}\u{061C}", "ada@example.test" },
        // A joiner inside an emoji or a word stays.
        .{ "Kit \u{1F469}\u{200D}\u{1F4BB}", "Kit \u{1F469}\u{200D}\u{1F4BB}" },
        .{ "\u{0645}\u{200C}\u{0627}", "\u{0645}\u{200C}\u{0627}" },
        // Not UTF-8: a replacement character, and the rest kept.
        .{ "ada\xff\xfe@example.test", "ada\u{FFFD}\u{FFFD}@example.test" },
        .{ "end\xe2\x80", "end\u{FFFD}\u{FFFD}" },
        .{ "", "" },
    };
    for (cases) |cs| try testing.expectEqualStrings(cs[1], try plainText(ar, cs[0], shown_max));
    // Past the limit: cut on a character boundary, ending in "…".
    const long = comptime repeated("\u{00e9}", 200);
    const cut = try plainText(ar, long, 21);
    try testing.expect(cut.len <= 21);
    try testing.expect(std.unicode.utf8ValidateSlice(cut));
    try testing.expect(std.mem.endsWith(u8, cut, "\u{2026}"));
    try testing.expectEqualStrings("abc", try plainText(ar, "abc", 3));
    try testing.expectEqualStrings("abcd", try plainText(ar, "abcd", 4));
    try testing.expectEqualStrings("ab\u{2026}", try plainText(ar, "abcdefgh", 5));
    // No space left at either end.
    try testing.expectEqualStrings("ada@example.test", try plainText(ar, "\nada@example.test\x07", shown_max));
    // What the listing and the accounts give is read through it.
    const p = try parsed(
        \\[{"id":"xai","name":"x\u202eAI","signedIn":true,"account":"ada\n@example.test","checkError":"no\u0000answer"}]
    );
    defer p.deinit();
    const rows = try parseGraffLogins(ar, p.value);
    try testing.expectEqualStrings("xAI", rows[0].name);
    try testing.expectEqualStrings("ada @example.test", rows[0].account.?);
    try testing.expectEqualStrings("no answer", rows[0].check_error.?);
    const q = try parsed(
        \\{"accounts":[{"id":"c1","harness":"claude-code","email":"bea\u2066@example.test","displayName":"Bea\r\nX"}],"warnings":[]}
    );
    defer q.deinit();
    const snap = try parseSnapshot(ar, q.value);
    try testing.expectEqualStrings("bea@example.test", snap.accounts[0].email.?);
    try testing.expectEqualStrings("Bea  X", snap.accounts[0].display_name.?);
    // The id is never rewritten: it names the account to act on.
    try testing.expectEqualStrings("c1", snap.accounts[0].id);
}

/// `s`, `n` times over, at compile time.
fn repeated(comptime s: []const u8, comptime n: usize) *const [s.len * n]u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var out: [s.len * n]u8 = undefined;
        for (0..n) |i| @memcpy(out[i * s.len ..][0..s.len], s);
        const final = out;
        return &final;
    }
}

test "accounts by agent: Claude Agent's own states come before a check's" {
    // On, with Claude Code signed out: that is what the row says, even if
    // a check said nothing (the remedy is signing Claude Code in).
    const agent: GraffLogin = .{ .id = "claude-agent", .name = "Claude Agent", .signed_in = true, .check_error = "no answer in time" };
    try testing.expectEqual(SignInState.claude_code_signed_out, signInState(agent, false));
    try testing.expectEqual(SignInState.couldnt_check, signInState(agent, true));
    // Refused: Claude Agent's way back is Claude Code's sign-in, and Turn off stays.
    try expectControls(.{ .primary = "Sign in to Claude Code", .quiet = &.{"Turn off"} }, controls("claude-agent", .expired), "claude-agent expired");
    // The listing's signedIn is the truth: plan usage off reads off only
    // while ChatGPT isn't counted signed in.
    try testing.expectEqual(SignInState.signed_in, signInState(.{ .id = "chatgpt-new", .name = "ChatGPT", .signed_in = true, .plan_usage = false }, true));
}

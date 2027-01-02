//! Settings › Accounts, as the GPUI app's (settings/accounts.rs, its
//! `SettingsSection::Agents`), with each sign-in under the agent that uses
//! it (docs/test-plans/accounts-by-agent.md): CodeGraff's usage and PR-agent
//! jobs; graff's sign-ins (view_settings_accounts_graff.zig); then the
//! Claude Code, Codex and Cursor logins with their usage meters, Switch and
//! Forget, and Add account (view_settings_accounts_login.zig). A group
//! shows when its agent is enabled on the selected device or has a login
//! there (`ListHarnesses`). The device switcher in the header points every
//! call at another device (`targetDeviceId`).
//!
//! The cloud computer, cloud sandboxes and browse cards come after the
//! groups. The cloud sandboxes card reads the list the app keeps
//! (app_sandboxes.zig, the GPUI app's `AppState::cloud_sandboxes`). A
//! failed run's "Log in" lands here through `signIn`.
const std = @import("std");
const rules = @import("rules.zig");
const json = std.json;
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const rpc = @import("rpc.zig");
const accounts = @import("accounts.zig");
const rows = @import("view_settings_accounts_rows.zig");
const login = @import("view_settings_accounts_login.zig");
const graff = @import("view_settings_accounts_graff.zig");
const cloud = @import("view_settings_accounts_sandboxes.zig");
const browse = @import("view_settings_accounts_browse.zig");
const sandboxes = @import("sandboxes.zig");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

const st = @import("view_settings_accounts_rows.zig").st;

/// While a PR-agent job works, its list is read again this often.
const jobs_poll_s: f64 = 20;
/// How many recent jobs the card shows (`JOBS_SHOWN`).
const jobs_shown: u32 = 8;

pub const Phase = enum { idle, loading, ready, failed };

/// One reply the page shows (`Loadable`), in an arena of its own.
pub fn Slot(comptime T: type) type {
    return struct {
        const Self = @This();
        phase: Phase = .idle,
        arena: ?std.heap.ArenaAllocator = null,
        value: T = undefined,
        why: std.ArrayList(u8) = .empty,
        /// The call whose reply this waits for.
        call: ?u64 = null,

        pub fn deinit(s: *Self, gpa: Allocator) void {
            if (s.arena) |*ar| ar.deinit();
            s.why.deinit(gpa);
        }

        /// The value to show: the ready one, which a reload keeps on screen
        /// until its reply replaces it.
        pub fn get(s: *const Self) ?T {
            return if (s.phase == .ready or s.refreshing()) s.value else null;
        }

        /// Reloading over a value already shown: drawn dimmed, not as skeletons.
        pub fn refreshing(s: *const Self) bool {
            return s.phase == .loading and s.arena != null;
        }

        /// The phase to draw: a reload over a value draws the value.
        pub fn shown(s: *const Self) Phase {
            return if (s.refreshing()) .ready else s.phase;
        }

        pub fn take(s: *Self, ar: std.heap.ArenaAllocator, v: T) void {
            if (s.arena) |*old| old.deinit();
            s.arena = ar;
            s.value = v;
            s.phase = .ready;
        }

        pub fn clear(s: *Self) void {
            if (s.arena) |*old| old.deinit();
            s.arena = null;
            s.phase = .idle;
            s.call = null;
        }

        fn fail(s: *Self, gpa: Allocator, text: []const u8) void {
            s.phase = .failed;
            s.why.clearRetainingCapacity();
            s.why.appendSlice(gpa, text) catch {};
        }

        /// A reply to `id` is this slot's: the one it waits for, or one
        /// given at once (no engine).
        fn fresh(s: *Self, id: u64) bool {
            if (id != 0 and s.call != id) return false;
            s.call = null;
            return true;
        }
    };
}

/// The page's state, kept between visits.
pub const Page = struct {
    started: bool = false,
    reminders: std.ArrayList(@import("workflow_jobs.zig").Alarm) = .empty,
    /// Another device's logins (owned); null for this one.
    target: ?[]u8 = null,
    menu: bool = false,
    menu_anchor: ?ui.Rect = null,
    snapshot: Slot(accounts.Snapshot) = .{},
    usage: Slot(?accounts.Usage) = .{},
    jobs: Slot(?[]const accounts.Job) = .{},
    graff: Slot([]const accounts.GraffLogin) = .{},
    /// The selected device's agents (`ListHarnesses`), for which groups show.
    agents: Slot([]const accounts.AgentOn) = .{},
    jobs_poll_at: ?f64 = null,
    /// An action's error over the page; a click dismisses it.
    notice: std.ArrayList(u8) = .empty,
    /// A failed run's "Update key" (`key_notice`): where graff's rejected API
    /// key is replaced, until a click dismisses it.
    key_notice: bool = false,
    busy_account: ?[]u8 = null,
    busy_graff: ?[]u8 = null,
    /// The graff provider whose Sign out asked first (the Anthropic
    /// Console's), waiting for the second press.
    confirm_sign_out: ?[]u8 = null,
    /// The graff provider whose sign out failed, and why, on its row.
    sign_out_failed: ?[]u8 = null,
    /// The sign out in flight: only its reply is this page's (not one sent
    /// to the device shown before).
    sign_out_call: ?u64 = null,
    sign_out_error: std.ArrayList(u8) = .empty,
    cancelling_job: ?[]u8 = null,
    signing_out: bool = false,
    /// "You're using your ChatGPT plan", once, until Got it.
    confirmation: ?[]u8 = null,
    login: login.State = .{},
    /// The cloud sandboxes card's own state (the list is the app's).
    cloud: cloud.Cloud = .{},
    browse: browse.State = .{},

    pub fn deinit(p: *Page, gpa: Allocator) void {
        p.reminders.deinit(gpa);
        p.cloud.deinit(gpa);
        p.browse.deinit(gpa);
        p.snapshot.deinit(gpa);
        p.usage.deinit(gpa);
        p.jobs.deinit(gpa);
        p.graff.deinit(gpa);
        p.agents.deinit(gpa);
        p.sign_out_error.deinit(gpa);
        p.notice.deinit(gpa);
        p.login.deinit(gpa);
        inline for (.{ "target", "busy_account", "busy_graff", "confirm_sign_out", "sign_out_failed", "cancelling_job", "confirmation" }) |f| if (@field(p, f)) |x| gpa.free(x);
    }
};

pub fn replace(gpa: Allocator, slot: *?[]u8, text: ?[]const u8) void {
    if (slot.*) |old| gpa.free(old);
    slot.* = if (text) |t| gpa.dupe(u8, t) catch null else null;
}

pub fn eqOpt(x: ?[]const u8, y: []const u8) bool {
    return if (x) |v| std.mem.eql(u8, v, y) else false;
}

pub fn setNotice(a: *App, text: []const u8) void {
    const p = &a.view.accounts;
    p.notice.clearRetainingCapacity();
    p.notice.appendSlice(a.gpa, text) catch {};
}

/// The engine's word for "no engine", as the page says it.
pub fn why(e: []const u8) []const u8 {
    return if (std.mem.eql(u8, e, "not connected")) "Engine not connected" else e;
}

/// An engine to ask (the GPUI app's `engine()`): connected, with a client.
pub fn engineUp(a: *App) bool {
    return a.engine.up();
}

pub fn target(a: *App) ?[]const u8 {
    return a.view.accounts.target;
}

/// The engine connected: a page whose logins failed to load (opened
/// offline, say) loads again when next drawn, as Agents does.
pub fn reconnected(a: *App) void {
    const p = &a.view.accounts;
    if (p.started and p.snapshot.phase == .failed) p.started = false;
}

// Loading.

/// `load`: with no engine the accounts fail and nothing else is asked.
pub fn load(a: *App, t: accounts.Trigger) void {
    const p = &a.view.accounts;
    p.started = true;
    if (scene_accounts) |text| return loadScene(a, text);
    if (!engineUp(a)) {
        // graff's group says why it couldn't check, and offers nothing.
        p.graff.fail(a.gpa, "Engine not connected");
        return p.snapshot.fail(a.gpa, "Engine not connected");
    }
    p.snapshot.phase = .loading;
    loadUsage(a);
    loadJobs(a);
    loadGraffFor(a, accounts.forceUsage(t));
    loadAgents(a);
    cloud.refresh(a);
    @import("app_computer.zig").refresh(a);
    p.snapshot.call = a.engine.call("ListAgentAccounts", .{ .forceUsage = accounts.forceUsage(t), .targetDeviceId = target(a) }, .of(App, a, handler("snapshot", accounts.parseSnapshot)));
}

fn loadUsage(a: *App) void {
    const p = &a.view.accounts;
    if (!engineUp(a)) return p.usage.fail(a.gpa, "Engine not connected");
    p.usage.phase = .loading;
    p.usage.call = a.engine.call("CodegraffUsage", .{ .targetDeviceId = target(a) }, .of(App, a, handler("usage", accounts.parseUsage)));
}

/// A CodeGraff sign-in finished in the browser: a page already open shows it.
pub fn codegraffSignedIn(a: *App) void {
    if (!a.view.accounts.started or target(a) != null) return;
    loadUsage(a);
    loadJobs(a);
}

pub fn loadJobs(a: *App) void {
    const p = &a.view.accounts;
    if (!engineUp(a)) return;
    if (p.jobs.phase == .idle) p.jobs.phase = .loading;
    p.jobs.call = a.engine.call("CodegraffJobs", .{ .limit = jobs_shown, .targetDeviceId = target(a) }, .of(App, a, handler("jobs", accounts.parseJobs)));
}

/// graff's sign-ins: rows on screen stay through a reload.
pub fn loadGraff(a: *App) void {
    loadGraffFor(a, true);
}

fn loadGraffFor(a: *App, force: bool) void {
    const p = &a.view.accounts;
    if (!engineUp(a)) return p.graff.fail(a.gpa, "Engine not connected");
    if (p.graff.phase != .ready) p.graff.phase = .loading;
    p.graff.call = a.engine.call("ListGraffLogins", .{ .forceUsage = force, .targetDeviceId = target(a) }, .of(App, a, handler("graff", accounts.parseGraffLogins)));
}

/// The selected device's agents, for which groups show. Until they answer
/// (or if they fail) every group shows.
fn loadAgents(a: *App) void {
    const p = &a.view.accounts;
    if (!engineUp(a)) return;
    if (p.agents.phase != .ready) p.agents.phase = .loading;
    p.agents.call = a.engine.call("ListHarnesses", .{ .targetDeviceId = target(a) }, .of(App, a, handler("agents", accounts.parseAgents)));
}

/// Whether `group`'s agent is enabled on the selected device; null while
/// that isn't known.
pub fn agentEnabled(a: *App, group: accounts.Group) ?bool {
    return accounts.agentEnabled(a.view.accounts.agents.get(), group);
}

/// The selected device's name when it isn't this one (null: this one).
pub fn deviceName(a: *App) ?[]const u8 {
    const t = a.view.accounts.target orelse return null;
    for (a.devices.items) |d| if (std.mem.eql(u8, d.id, t)) return d.name;
    return t;
}

/// The reply handler for slot `field`, read with `parse`.
fn handler(comptime field: []const u8, comptime parse: anytype) fn (*App, u64, rpc.Reply) void {
    return struct {
        fn on(a: *App, id: u64, r: rpc.Reply) void {
            const s = &@field(a.view.accounts, field);
            if (!s.fresh(id)) return;
            switch (r) {
                .ok => |v| feed(a, field, parse, v),
                .err => |e| s.fail(a.gpa, why(e)),
                else => {},
            }
            a.redraw();
        }
    }.on;
}

fn feed(a: *App, comptime field: []const u8, comptime parse: anytype, v: json.Value) void {
    const s = &@field(a.view.accounts, field);
    var ar: std.heap.ArenaAllocator = .init(a.gpa);
    const got = parse(ar.allocator(), v) catch {
        ar.deinit();
        return s.fail(a.gpa, "Unexpected reply");
    };
    s.take(ar, got);
    if (comptime std.mem.eql(u8, field, "jobs")) {
        // While one works, read them again (`JOBS_POLL`).
        const working = if (got) |jobs| for (jobs) |j| {
            if (accounts.jobActive(j)) break true;
        } else false else false;
        a.view.accounts.jobs_poll_at = if (working) a.now + jobs_poll_s else null;
    }
}

/// The cloud sandboxes' answer, kept on the app
/// (`apply_cloud_sandboxes_value`).
pub fn feedSandboxes(a: *App, v: json.Value) void {
    @import("app_sandboxes.zig").apply(a, v);
}

/// A headless scene's replies in place of the engine's (snap.zig; the GPUI
/// renderer's `SCENE_ACCOUNTS`): `snapshot`, `codegraffUsage`,
/// `codegraffJobs`, `graffLogins` and `codegraffSandboxes`, as JSON text.
pub var scene_accounts: ?[]const u8 = null;

/// Each of the scene's replies read as its call's would be (`load_scene`).
fn loadScene(a: *App, text: []const u8) void {
    var parsed = json.parseFromSlice(json.Value, a.gpa, text, .{}) catch return a.view.accounts.snapshot.fail(a.gpa, "Unexpected scene");
    defer parsed.deinit();
    const o = if (parsed.value == .object) parsed.value.object else return;
    feed(a, "snapshot", accounts.parseSnapshot, o.get("snapshot") orelse .null);
    feed(a, "usage", accounts.parseUsage, o.get("codegraffUsage") orelse .null);
    feed(a, "jobs", accounts.parseJobs, o.get("codegraffJobs") orelse .null);
    if (o.get("codegraffSandboxes")) |v| feedSandboxes(a, v);
    feed(a, "graff", accounts.parseGraffLogins, o.get("graffLogins") orelse .null);
    a.redraw();
}

/// Show replies as if the engine gave them (tests and fixtures).
pub fn setSnapshot(a: *App, v: json.Value) void {
    a.view.accounts.started = true;
    feed(a, "snapshot", accounts.parseSnapshot, v);
}
pub fn setUsage(a: *App, v: json.Value) void {
    feed(a, "usage", accounts.parseUsage, v);
}
pub fn setJobs(a: *App, v: json.Value) void {
    feed(a, "jobs", accounts.parseJobs, v);
}
pub fn setGraffLogins(a: *App, v: json.Value) void {
    feed(a, "graff", accounts.parseGraffLogins, v);
}
/// The selected device's agents as `ListHarnesses` answers (each one's
/// `enabled`), for which groups show (accounts-by-agent).
pub fn setAgents(a: *App, v: json.Value) void {
    feed(a, "agents", accounts.parseAgents, v);
}

// Actions.

/// Show another device's logins (null: this one's), and read them afresh.
fn setTarget(a: *App, to: ?[]const u8) void {
    const p = &a.view.accounts;
    p.menu = false;
    const same = if (p.target) |t| (if (to) |x| std.mem.eql(u8, t, x) else false) else to == null;
    if (same) return;
    // Cancelled against the old device, before retargeting.
    login.cancel(a);
    replace(a.gpa, &p.target, to);
    replace(a.gpa, &p.busy_account, null);
    replace(a.gpa, &p.busy_graff, null);
    replace(a.gpa, &p.confirm_sign_out, null);
    replace(a.gpa, &p.sign_out_failed, null);
    p.sign_out_call = null;
    if (p.graff.arena) |*ar| ar.deinit();
    p.graff = .{ .why = p.graff.why };
    p.agents.clear();
    // Another device's logins and usage are not this one's, even dimmed.
    p.snapshot.clear();
    p.usage.clear();
    p.notice.clearRetainingCapacity();
    // The notice was about the last device's key.
    p.key_notice = false;
    load(a, .mount);
}

/// A failed run's "Log in" (`sign_in`): `target_device`'s logins (null:
/// this one's) and, for an agent with a sign-in here (Claude Code, Codex,
/// Cursor), Add account started. Other agents (graff's provider sign-ins
/// among them) just land on the page: the chat says which agent, not which
/// of its providers.
pub fn signIn(a: *App, target_device: ?[]const u8, harness: ?accounts.Harness) void {
    setTarget(a, target_device);
    a.view.accounts.key_notice = false;
    if (harness) |h| for (accounts.providers) |pv| if (pv.harness == h) {
        login.begin(a, h, null);
        break;
    };
    a.redraw();
}

/// A failed run's "Update key" (`update_key`): `target_device`'s logins,
/// with where to replace or remove the rejected API key. Never starts a
/// sign-in: signing in again doesn't fix a bad key.
pub fn updateKey(a: *App, target_device: ?[]const u8) void {
    setTarget(a, target_device);
    a.view.accounts.key_notice = true;
    a.redraw();
}

/// `KEY_REJECTED_NOTICE`.
pub const key_rejected_notice = "graff's API key for this provider was rejected. Your sign-in is not affected. Replace the key on this computer with `graff key set <provider> <key>`, or remove it (or its <PROVIDER>_API_KEY variable) so graff uses the sign-in; or, if it came from the Console sign-in, run `graff login console` again. The error says which key it used.";

/// Switch (`ActivateAgentAccount`) or Forget (`ForgetAgentAccount`).
fn accountAction(a: *App, method: []const u8, acc: accounts.Account) void {
    const p = &a.view.accounts;
    if (!engineUp(a)) return;
    replace(a.gpa, &p.busy_account, acc.id);
    p.notice.clearRetainingCapacity();
    a.call(method, .{ .id = acc.id, .accountId = acc.id, .harness = acc.harness, .targetDeviceId = target(a) }, .of(App, a, onAccountAction));
}

pub fn providerForHarness(harness_id: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, harness_id, "claude") or std.mem.eql(u8, harness_id, "claude-code")) return "claude-code";
    if (std.mem.eql(u8, harness_id, "codex")) return "codex";
    if (std.mem.eql(u8, harness_id, "cursor")) return "cursor";
    if (std.mem.eql(u8, harness_id, "graff")) return "graff";
    return null;
}

pub fn accountsForHarness(a: *const App, harness_id: []const u8, alloc: Allocator) []accounts.Account {
    const snap = a.view.accounts.snapshot.get() orelse return &.{};
    const mapped = providerForHarness(harness_id);
    var out: std.ArrayList(accounts.Account) = .empty;
    for (snap.accounts) |acc| {
        const match_raw = std.mem.eql(u8, acc.harness, harness_id);
        const match_mapped = if (mapped) |m| std.mem.eql(u8, acc.harness, m) else false;
        if (match_raw or match_mapped) out.append(alloc, acc) catch {};
    }
    return out.toOwnedSlice(alloc) catch &.{};
}

pub fn activateAccount(a: *App, acc: accounts.Account) void {
    accountAction(a, "ActivateAgentAccount", acc);
}

pub fn openAddAccount(a: *App, harness_id: []const u8) void {
    a.picker = .none;
    a.view.model_picker.account_submenu = false;
    a.settings.setSection(.agents);
    @import("view_settings.zig").open(a);
    const mapped = providerForHarness(harness_id) orelse harness_id;
    for (accounts.providers) |pv| {
        if (std.mem.eql(u8, pv.harness.wire(), mapped)) {
            login.begin(a, pv.harness, null);
            break;
        }
    }
    a.redraw();
}

fn onAccountAction(a: *App, _: u64, r: rpc.Reply) void {
    replace(a.gpa, &a.view.accounts.busy_account, null);
    switch (r) {
        .ok => load(a, .post_action),
        .err => |e| setNotice(a, why(e)),
        else => {},
    }
    a.redraw();
}

fn signOutCodegraff(a: *App) void {
    if (!engineUp(a)) return;
    a.view.accounts.signing_out = true;
    a.view.accounts.notice.clearRetainingCapacity();
    a.call("CodegraffSignOut", rpc.empty, .of(App, a, onSignOut));
}

fn onSignOut(a: *App, _: u64, r: rpc.Reply) void {
    a.view.accounts.signing_out = false;
    if (r == .err) {
        var buf: [256]u8 = undefined;
        setNotice(a, std.fmt.bufPrint(&buf, "Sign out of Codegraff failed: {s}", .{why(r.err)}) catch "Sign out of Codegraff failed");
    }
    loadUsage(a);
    loadJobs(a);
    cloud.refresh(a);
    a.redraw();
}

fn cancelJob(a: *App, id: []const u8) void {
    const p = &a.view.accounts;
    if (!engineUp(a)) return;
    replace(a.gpa, &p.cancelling_job, id);
    p.notice.clearRetainingCapacity();
    a.call("CodegraffCancelJob", .{ .id = id, .targetDeviceId = target(a) }, .of(App, a, onCancelJob));
}

fn onCancelJob(a: *App, _: u64, r: rpc.Reply) void {
    replace(a.gpa, &a.view.accounts.cancelling_job, null);
    if (r == .err) setNotice(a, why(r.err));
    loadJobs(a);
    a.redraw();
}

/// Sign out of one graff provider; the reply is the list again. One at a
/// time: a second press while one is in flight sends nothing.
pub fn signOutGraff(a: *App, provider: []const u8) void {
    const p = &a.view.accounts;
    if (!engineUp(a)) return;
    if (p.busy_graff != null) return;
    replace(a.gpa, &p.busy_graff, provider);
    replace(a.gpa, &p.sign_out_failed, null);
    p.notice.clearRetainingCapacity();
    p.sign_out_call = null;
    const id = a.engine.call("SignOutGraffLogin", .{ .provider = provider, .targetDeviceId = target(a) }, .of(App, a, onSignOutGraff));
    // A reply given at once (a failed send) has already cleared busy.
    if (p.busy_graff != null) p.sign_out_call = id;
}

/// A failed sign out, said on its own row: "Couldn't sign out of <name>:
/// <why>". The row stays as it was.
fn signOutFailed(a: *App, provider: []const u8, reason: []const u8) void {
    const p = &a.view.accounts;
    var name: []const u8 = accounts.graffProviderName(provider);
    if (p.graff.get()) |listing| for (listing) |g| if (std.mem.eql(u8, g.id, provider)) {
        name = g.name;
    };
    p.sign_out_error.clearRetainingCapacity();
    var buf: [512]u8 = undefined;
    p.sign_out_error.appendSlice(a.gpa, accounts.signOutFailure(&buf, name, reason)) catch {};
    replace(a.gpa, &p.sign_out_failed, provider);
}

fn onSignOutGraff(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.accounts;
    // Another device's (shown before this one), or one already answered.
    if (p.busy_graff == null) return;
    if (p.sign_out_call) |want| if (want != id) return;
    p.sign_out_call = null;
    const provider = p.busy_graff;
    p.busy_graff = null;
    defer if (provider) |x| a.gpa.free(x);
    switch (r) {
        .ok => |v| {
            var ar: std.heap.ArenaAllocator = .init(a.gpa);
            if (accounts.parseGraffLogins(ar.allocator(), v)) |got| {
                // A listing asked for before this sign out would show the
                // row signed in again when it lands: this reply is newer.
                p.graff.call = null;
                p.graff.take(ar, got);
            } else |_| {
                ar.deinit();
                if (provider) |x| signOutFailed(a, x, "unexpected reply");
            }
        },
        .err => |e| if (provider) |x| signOutFailed(a, x, why(e)),
        else => {},
    }
    a.redraw();
}

/// The page is no longer shown (another Settings page, or Settings
/// closed): a sign out still asking is put away, so coming back never
/// finds one press from signing out.
pub fn leave(a: *App) void {
    replace(a.gpa, &a.view.accounts.confirm_sign_out, null);
}

/// Escape closes the sign-in dialog (cancelling it), else the device list.
pub fn escape(c: *ui.Context, a: *App) bool {
    const p = &a.view.accounts;
    if (!login.open(a) and !p.menu) return false;
    if (!c.shortcut(.{ .key = ui.Shortcut.escape })) return false;
    if (login.open(a)) login.cancel(a) else p.menu = false;
    return true;
}

// Rendering.

pub fn page(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.accounts;
    if (!p.started) load(a, .mount);
    if (p.jobs_poll_at) |t| {
        if (c.time >= t) {
            p.jobs_poll_at = null;
            loadJobs(a);
        } else c.frameIn(@floatCast(t - c.time));
    }
    login.tick(c, a);
    const now = a.nowMs();
    header(c, a, k);
    @import("view_account_notice.zig").strip(c, a, k);
    set.subtitle(c, k, "Each sign-in is listed under the agent that uses it.", false);
    if (p.notice.items.len > 0) if (rows.errorStrip(c, k, p.notice.items, false)) p.notice.clearRetainingCapacity();
    if (p.key_notice) if (rows.warningStrip(c, k, key_rejected_notice)) {
        p.key_notice = false;
    };
    for (p.reminders.items) |*alarm| alarm.shown = false;
    codegraff(c, a, k, now);
    graff.group(c, a, k, now);
    providerSections(c, a, k, now);
    rows.otherReminders(c, a, k, now);
    {
        set.space(c, 24);
        const f = ui.div(c).column().w(set.inner_w);
        defer f.end();
        ui.text(c, "Switching rewrites the CLI\u{2019}s stored login, so new agent sessions use the selected account immediately. On macOS, an already-\u{2060}running Claude Code can hold the previous login for up to ~30 seconds (Keychain cache).", .{ .size = 12, .line_height = 19, .wrap = true, .color = k.muted.alpha(0.6) });
    }
    // After the sign-ins, which are what the page is opened for.
    @import("view_settings_accounts_computer.zig").card(c, a, k);
    cloud.card(c, a, k);
    if (browse.shown(a)) browse.card(c, a, k);
}

pub fn overlays(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.accounts;
    if (p.menu) deviceMenu(c, a, k);
    login.dialog(c, a, k);
}

/// Keep Refresh and the device switcher together below a narrow heading.
fn header(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.accounts;
    const narrow = set.inner_w < 480;
    const h = if (narrow) ui.div(c).column().wFull().gap(4) else ui.div(c).row().wFull().gap(10).itemsCenter();
    defer h.end();
    var count: ?usize = null;
    if (p.snapshot.get()) |s| {
        const n = s.accounts.len + @intFromBool(if (p.usage.get()) |u| u != null else false);
        if (n > 0) count = n;
    }
    set.header(c, k, @import("settings.zig").Section.agents.label(), count);
    if (!narrow) ui.spacer(c);
    const actions = ui.div(c).row().gap(10).itemsCenter();
    defer actions.end();
    const refresh = rows.Ghost{ .label = "Refresh", .icon = .refresh, .size = 12.5, .dim = p.snapshot.phase == .loading };
    if (rows.ghost(c, k, refresh)) load(a, .refresh);
    // Switcher padding, three gaps, the two icons and the presence dot.
    const available = set.inner_w - rows.ghostW(c, refresh) - 10 - 70;
    switcher(c, a, k, @min(200, available - if (narrow) @as(f32, 0) else 220));
}

/// The devices in a stable order: when added, then id.
fn sortedDevices(c: *ui.Context, a: *App) []@import("workspace.zig").Device {
    const workspace = @import("workspace.zig");
    var kept: std.ArrayList(workspace.Device) = .empty;
    for (a.devices.items) |d| if (workspace.canHost(d)) kept.append(c.alloc(), d) catch {};
    const list = kept.items;
    std.sort.insertion(workspace.Device, list, {}, struct {
        fn lt(_: void, x: workspace.Device, y: workspace.Device) bool {
            if (x.created_ms != y.created_ms) return x.created_ms < y.created_ms;
            return std.mem.order(u8, x.id, y.id) == .lt;
        }
    }.lt);
    return list;
}

fn platformIcon(platform: []const u8) icons.Name {
    if (std.mem.eql(u8, platform, "macos") or std.mem.eql(u8, platform, "darwin")) return .laptop;
    if (std.mem.eql(u8, platform, "ios") or std.mem.eql(u8, platform, "android")) return .smartphone;
    return .monitor;
}

/// The device whose logins show: the one picked, else this one.
fn effective(a: *App) ?[]const u8 {
    return a.view.accounts.target orelse a.device_id;
}

/// The switcher (`render_device_switcher`): platform, name, presence dot,
/// the sort glyph; a press opens the device list.
fn switcher(c: *ui.Context, a: *App, k: theme.Colors, label_width: f32) void {
    const p = &a.view.accounts;
    const eff = effective(a);
    var selected: ?@import("workspace.zig").Device = null;
    if (eff) |id| for (a.devices.items) |d| if (std.mem.eql(u8, d.id, id)) {
        selected = d;
    };
    var t = ui.div(c).row().h(28).px(8).gap(6).itemsCenter().rounded(6);
    t = if (p.menu) t.bg(k.ink(0.06)) else t.hover(k.ink(0.04));
    defer t.end();
    p.menu_anchor = c.rects.get(c.node(t.index).id);
    icons.icon(c, platformIcon(if (selected) |d| d.platform else "macos"), 16, k.muted, 0);
    kit.ellipsisText(c, if (selected) |d| d.name else "This device", st(c, 12.5, .{ .weight = .medium, .color = k.text }), label_width);
    const local = if (eff) |e| eqOpt(a.device_id, e) else a.device_id == null;
    kit.dot(c, 6, if (local) k.success else k.ink(0.2));
    icons.icon(c, .@"sort-vertical", 14, k.muted.alpha(if (p.menu) 0.9 else 0.4), 0);
    if (t.clicked()) p.menu = !p.menu;
}

/// The device list (`popover_card` 220 wide): "Devices", then each, this
/// one marked You.
fn deviceMenu(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.accounts;
    const at = p.menu_anchor orelse return;
    {
        const back = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(4);
        defer back.end();
        if (back.clicked()) {
            p.menu = false;
            return;
        }
    }
    const w: f32 = 220;
    const x = rules.snapToWindow(at.x, w, c.size.w, 8);
    const m = @import("view_sidebar_menus.zig").held(kit.shadowLg(ui.div(c).fixed().offset(x, at.y + 6).w(w).layer(5).column().p(4 + 1).gap(2)
        .bg(k.composer).border(k.border).borderW(1).rounded(12)));
    defer m.end();
    {
        const hd = ui.div(c).row().wFull().px(8).pt(6).pb(4);
        defer hd.end();
        ui.text(c, "D\u{200A}E\u{200A}V\u{200A}I\u{200A}C\u{200A}E\u{200A}S", st(c, 10, .{ .weight = .medium, .color = k.muted }));
    }
    const eff = effective(a);
    const cur = &a.view.popup;
    cur.begin(.accounts_device);
    defer cur.end();
    for (sortedDevices(c, a)) |d| {
        ui.key(c, c.print("accounts-device-{s}", .{d.id}));
        const active = eqOpt(eff, d.id);
        const local = eqOpt(a.device_id, d.id);
        const r = ui.div(c).row().wFull().px(8).py(5).gap(10).itemsCenter().rounded(7);
        defer r.end();
        // One lit row, the keys' and the pointer's; the device shown is checked.
        const it = cur.row(r, if (k.is_harp) k.active else k.selected, active);
        icons.icon(c, platformIcon(d.platform), 16, k.muted, 0);
        const you_w: f32 = if (local) 10 + c.text.width("You", .{ .size = 10.5 }) else 0;
        {
            const n = ui.div(c).row().grow().w(0);
            defer n.end();
            kit.ellipsisText(c, d.name, st(c, 13, .{ .color = if (active or it.lit) k.text else k.text.alpha(0.9) }), w - 10 - 16 - 10 - 10 - 6 - you_w - (if (active) @as(f32, 22) else 0));
        }
        if (local) ui.text(c, "You", st(c, 10.5, .{ .color = k.muted.alpha(0.35) }));
        kit.dot(c, 6, if (local) k.success else k.ink(0.2));
        if (active) icons.icon(c, .check, 12, k.muted, 0);
        // This device: no passthrough, the calls stay direct.
        if (it.picked) return setTarget(a, if (local) null else d.id);
    }
}

/// A card's quiet line (`px(20) py(24)`), wrapped at its width.
pub fn quietBody(c: *ui.Context, k: theme.Colors, text: []const u8, size: f32) void {
    const b = ui.div(c).column().wFull().px(20).py(24);
    defer b.end();
    const w = ui.div(c).column().w(rows.rowInner());
    defer w.end();
    ui.text(c, text, st(c, size, .{ .wrap = true, .color = k.muted }));
}

fn codegraff(c: *ui.Context, a: *App, k: theme.Colors, now: i64) void {
    const p = &a.view.accounts;
    const usage = p.usage.get() orelse null;
    set.space(c, 24);
    {
        const h = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer h.end();
        rows.sectionHead(c, k, .@"graff-mark", null, "CodeGraff");
        ui.spacer(c);
        // Signing out of Codegraff lives here, beside what it pays for.
        if (usage != null and deviceName(a) == null) if (rows.ghost(c, k, .{ .label = if (p.signing_out) "Signing out…" else "Sign out of CodeGraff", .dim = p.signing_out }) and !p.signing_out) signOutCodegraff(a);
        if (usage != null and usage.?.organization_name != null) {
            const label = "Organization dashboard";
            if (rows.word(c, k, label, label, false, false)) {
                const failure = "Couldn’t open the organization dashboard. Check your default browser.";
                if (!@import("app_browser.zig").open_external_url("https://codegraff.com/dashboard/org")) {
                    setNotice(a, failure);
                } else if (std.mem.eql(u8, p.notice.items, failure)) {
                    p.notice.clearRetainingCapacity();
                }
            }
        } else {
            if (rows.ghost(c, k, .{ .label = "Add credits" })) _ = nanoui.shell.openUrl("https://codegraff.com/dashboard/billing");
            if (rows.ghost(c, k, .{ .label = "View usage" })) _ = nanoui.shell.openUrl("https://codegraff.com/dashboard/usage");
        }
    }
    {
        var cd = rows.card(c, k, 8);
        if (p.usage.refreshing()) cd = cd.opacity(set.refreshing_opacity);
        defer cd.end();
        switch (p.usage.shown()) {
            .idle, .loading => rows.skeleton(c, k, true, false),
            .failed => quietBody(c, k, c.print("CodeGraff usage unavailable: {s}", .{p.usage.why.items}), 12),
            .ready => if (p.usage.value) |u| usageRow(c, a, k, u, now) else if (deviceName(a)) |name|
                // Signing in works for this computer only: say where to.
                quietBody(c, k, c.print("To see its usage, sign in from CodeGraff on {s}.", .{name}), 13)
            else
                codegraffSignedOut(c, a, k, "Sign in to see your usage"),
        }
    }
    jobsCard(c, a, k);
}

/// Signed out of CodeGraff: what signing in is for, and the button that does
/// it. Settings › GitHub CI draws it too.
pub fn codegraffSignedOut(c: *ui.Context, a: *App, k: theme.Colors, purpose: []const u8) void {
    const waiting = a.account.codegraff.pending;
    const r = ui.div(c).row().wFull().px(20).py(14).gap(12).itemsCenter();
    defer r.end();
    {
        const words = ui.div(c).column().grow().w(0).gap(1);
        defer words.end();
        ui.text(c, if (waiting) "Waiting for your browser" else purpose, st(c, 13, .{ .weight = .medium, .color = k.text }));
        ui.text(c, "In your browser, choose Personal or an organization if available.", st(c, 12, .{ .wrap = true, .color = k.muted }));
    }
    ui.key(c, "codegraff-sign-in");
    const label = if (waiting) "Reopen browser" else "Sign in";
    if (rows.word(c, k, label, if (waiting) "Reopen browser to sign in to CodeGraff" else "Sign in to CodeGraff", true, false)) {
        a.view.accounts.notice.clearRetainingCapacity();
        @import("app_account.zig").signIn(a);
    }
}

/// The signed-in CodeGraff account: credits, 30 days' spend, the key budget.
fn usageRow(c: *ui.Context, a: *App, k: theme.Colors, u: accounts.Usage, now: i64) void {
    const name = u.organization_name orelse u.email;
    const badge = if (u.organization_name != null) "Organization" else u.tier;
    const r = ui.div(c).row().wFull().px(20).py(14).gap(12).itemsStretch();
    defer r.end();
    {
        const av = ui.div(c).column().justifyCenter();
        defer av.end();
        rows.avatar(c, k, name);
    }
    const right_w = rows.badgeActiveW(c, "In use") + 6 + rows.badgeW(c, badge);
    const w = rows.rowInner() - 32 - 12 - 12 - right_w;
    {
        const col = ui.div(c).column().grow().w(0);
        defer col.end();
        rows.title(c, k, name, w);
        set.space(c, 6);
        const lines = ui.div(c).column().gap(4);
        defer lines.end();
        const style = st(c, 11.5, .{ .color = k.muted });
        var b1: [32]u8 = undefined;
        var b2: [32]u8 = undefined;
        ui.text(c, if (u.organization_name != null) "Billed to your organization" else "Graff CLI account on this device", style);
        ui.text(c, c.print("{s} credits available", .{accounts.formatMicroUsd(&b1, u.credits_micro_usd)}), style);
        ui.text(c, c.print("{s} spent · {d} requests in 30 days", .{ accounts.formatMicroUsd(&b2, u.spend_30d_micro_usd), u.requests_30d }), style);
        if (accounts.budgetWindow(u)) |m| rows.meter(c, a, k, m, w, now, "CodeGraff", name);
    }
    const b = ui.div(c).row().gap(6).itemsStart();
    defer b.end();
    rows.badgeActive(c, k, "In use");
    rows.badge(c, k, badge);
}

/// Recent PR-agent runs (`render_codegraff_jobs`): nothing while signed
/// out or with none.
fn jobsCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.accounts;
    const jobs = (p.jobs.get() orelse return) orelse return;
    if (jobs.len == 0) return;
    set.space(c, 16);
    ui.text(c, "PR agent jobs", st(c, 12, .{ .weight = .medium, .color = k.muted }));
    const cd = rows.card(c, k, 8);
    defer cd.end();
    for (jobs, 0..) |j, ix| {
        ui.key(c, c.print("codegraff-job-{d}", .{ix}));
        const sum = accounts.jobSummary(c.alloc(), j) catch continue;
        const cancelling = eqOpt(p.cancelling_job, j.id);
        const cancel: ?rows.Ghost = if (j.cancellable and accounts.jobActive(j)) .{ .label = if (cancelling) "Cancelling…" else "Cancel", .dim = cancelling } else null;
        const url: ?[]const u8 = if (j.result_url) |u| (if (std.mem.startsWith(u8, u, "https://")) u else null) else null;
        const open: rows.Ghost = .{ .label = "Open" };
        if (ix > 0) rows.line(c, k);
        const r = ui.div(c).row().wFull().px(20).py(10).gap(12).itemsCenter();
        defer r.end();
        const w = rows.rowInner() - (if (cancel) |g| 12 + rows.ghostW(c, g) else 0) - (if (url != null) 12 + rows.ghostW(c, open) else 0);
        {
            const col = ui.div(c).column().grow().w(0);
            defer col.end();
            rows.title(c, k, sum.title, w);
            set.space(c, 2);
            kit.ellipsisText(c, sum.detail, st(c, 11.5, .{ .color = k.muted }), w);
        }
        if (cancel) |g| if (rows.ghost(c, k, g) and !cancelling) cancelJob(a, j.id);
        if (url) |u| if (rows.ghost(c, k, open)) {
            _ = nanoui.shell.openUrl(u);
        };
    }
}

/// Whether tool group `pv` shows: its agent enabled on the selected
/// device, or a login of its there; every group while that isn't known.
fn toolShown(a: *App, pv: accounts.Provider) bool {
    const group = accounts.groupOf(.agent_account, pv.harness.wire()) orelse return true;
    const p = &a.view.accounts;
    return accounts.groupShown(group, agentEnabled(a, group), accounts.hasLogin(group, p.snapshot.get(), p.graff.get()));
}

/// Whether graff's Claude Agent is on (it uses Claude Code's sign-in).
fn claudeAgentOn(a: *App) bool {
    const listing = a.view.accounts.graff.get() orelse return false;
    for (listing) |g| if (std.mem.eql(u8, g.id, "claude-agent")) return g.signed_in;
    return false;
}

/// A tool group's heading (with Add account once loaded) and its caption.
fn toolHead(c: *ui.Context, a: *App, k: theme.Colors, pv: accounts.Provider, add: bool) bool {
    const clicked = rows.providerHead(c, k, pv, add);
    if (accounts.groupOf(.agent_account, pv.harness.wire())) |group| {
        if (accounts.caption(group, claudeAgentOn(a))) |text| rows.caption(c, k, text);
    }
    return clicked;
}

/// Claude Code, Codex and Cursor, each under its own heading and caption:
/// ghosts while loading, the failure with Click to retry, or each group's
/// rows. A group shows by `toolShown`.
fn providerSections(c: *ui.Context, a: *App, k: theme.Colors, now: i64) void {
    const p = &a.view.accounts;
    // A reload keeps the rows, a little dimmed, until its reply lands.
    const body = ui.div(c).column().wFull().opacity(if (p.snapshot.refreshing()) set.refreshing_opacity else 1);
    defer body.end();
    switch (p.snapshot.shown()) {
        .idle, .loading => for (accounts.providers) |pv| {
            if (!toolShown(a, pv)) continue;
            ui.key(c, c.print("accounts-skeleton-{s}", .{pv.harness.wire()}));
            _ = toolHead(c, a, k, pv, false);
            const cd = rows.card(c, k, 8);
            defer cd.end();
            rows.skeleton(c, k, true, false);
            rows.skeleton(c, k, false, true);
        },
        .failed => if (rows.errorStrip(c, k, p.snapshot.why.items, true)) load(a, .retry),
        .ready => for (accounts.providers) |pv| {
            if (!toolShown(a, pv)) continue;
            const s = p.snapshot.value;
            ui.key(c, c.print("accounts-provider-{s}", .{pv.harness.wire()}));
            // With no login yet, the group's one button is its row's Sign in.
            const sign_in = accounts.countOf(s, pv.harness) == 0 and pv.harness != .cursor;
            if (toolHead(c, a, k, pv, !sign_in)) login.begin(a, pv.harness, null);
            for (s.warnings) |w| if (std.mem.eql(u8, w.harness, pv.harness.wire())) {
                _ = rows.warningStrip(c, k, w.message);
            };
            const cd = rows.card(c, k, 8);
            defer cd.end();
            if (sign_in) {
                if (rows.signInRow(c, k, pv)) login.begin(a, pv.harness, null);
                continue;
            }
            if (accounts.countOf(s, pv.harness) == 0) {
                var buf: [256]u8 = undefined;
                rows.emptyLine(c, k, c.print("{s}", .{accounts.emptyCopy(&buf, pv)}));
                continue;
            }
            var first = true;
            for (s.accounts) |acc| if (accounts.isOf(acc, pv.harness)) {
                ui.key(c, c.print("account-{s}", .{acc.id}));
                switch (rows.accountRow(c, a, k, pv.name, acc, first, eqOpt(p.busy_account, acc.id), now)) {
                    .switch_to => {
                        replace(a.gpa, &p.confirm_sign_out, null);
                        accountAction(a, "ActivateAgentAccount", acc);
                    },
                    .forget => {
                        replace(a.gpa, &p.confirm_sign_out, null);
                        accountAction(a, "ForgetAgentAccount", acc);
                    },
                    .none => {},
                }
                first = false;
            };
        },
    }
}

test "perceived speed: a slot that reloads keeps showing its last ready value" {
    const gpa = std.testing.allocator;
    var s: Slot(u32) = .{};
    defer s.deinit(gpa);
    s.take(.init(gpa), 7);
    // What `load` does on Refresh and after a login.
    s.phase = .loading;
    try std.testing.expectEqual(@as(?u32, 7), s.get());
    try std.testing.expect(s.refreshing());
    try std.testing.expectEqual(Phase.ready, s.shown());
    // With nothing loaded yet there is nothing to show.
    var empty: Slot(u32) = .{};
    defer empty.deinit(gpa);
    empty.phase = .loading;
    try std.testing.expectEqual(@as(?u32, null), empty.get());
    try std.testing.expect(!empty.refreshing());
    try std.testing.expectEqual(Phase.loading, empty.shown());
    // Clearing (another device) drops the value: skeletons again.
    s.clear();
    s.phase = .loading;
    try std.testing.expectEqual(@as(?u32, null), s.get());
}

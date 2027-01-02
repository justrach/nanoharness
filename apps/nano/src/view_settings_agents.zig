//! Settings › Agents, as the GPUI app's (settings/harnesses.rs): install
//! and switch on agents, one card row per agent, for the device the
//! header's switcher picks (`targetDeviceId` on every call, left out for
//! this one). Above the list, macOS's Screen Recording grant that agents'
//! screenshots use; below it, graff's child agents and the session-title
//! agent and model. The rules are agents.zig's; the rows are
//! view_settings_agents_rows.zig's, the switcher and the other cards
//! view_settings_agents_cards.zig's.
const std = @import("std");
const json = std.json;
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const shots = @import("view_settings_appshots.zig");
const rpc = @import("rpc.zig");
const workspace = @import("workspace.zig");
const agents = @import("agents.zig");
const rows = @import("view_settings_agents_rows.zig");
const cards = @import("view_settings_agents_cards.zig");
const keep_awake = @import("view_settings_keep_awake.zig");
const setup = @import("view_setup.zig");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

pub const Phase = enum { idle, loading, ready, failed };

/// As in app_reauth: an immediate send failure can call back before call()
/// returns. Only the request currently being sent may accept that reply.
const in_call: u64 = std.math.maxInt(u64);
const SignInStart = struct { attempt: u64, call: u64 = in_call };

/// A sign-in that switches its agent on once done (`SignIn`).
pub const SignIn = struct {
    harness: agents.Id,
    attempt: u64 = 0,
    /// Known once the engine took the start.
    login_id: ?[]u8 = null,
    message: ?[]const u8 = null,
    phase: agents.SignInPhase = .starting,
    call: ?u64 = null,
    next_poll: ?f64 = null,
    opened: bool = false,
    /// True when the engine expects the user to paste an OAuth code via `CompleteAgentLogin`.
    paste_code: bool = false,
    submitting: bool = false,
    submit_call: ?u64 = null,
    submit_err: ?[]u8 = null,

    fn deinit(s: *SignIn, gpa: Allocator) void {
        if (s.login_id) |l| gpa.free(l);
        if (s.message) |m| gpa.free(m);
        if (s.submit_err) |e| gpa.free(e);
    }
};

pub const SignInFailure = struct { harness: agents.Id, message: []u8, phase: agents.SignInPhase };

/// The page's state, kept between visits as the GPUI app keeps its page.
pub const DictationTab = enum { models, system, translate, history };

pub const Page = struct {
    /// Pin the local card above the asynchronously loaded list for this visit.
    computer_use: enum { normal, reveal, first } = .normal,
    list: ?agents.Descriptors = null,
    phase: Phase = .idle,
    failure: std.ArrayList(u8) = .empty,
    /// The last refused or failed action, in the error strip.
    err: std.ArrayList(u8) = .empty,
    install_notice: std.ArrayList(u8) = .empty,
    /// The device shown (owned); null is this one.
    target: ?[]u8 = null,
    device_menu: bool = false,
    device_anchor: ?ui.Rect = null,
    list_call: ?u64 = null,
    enable_call: ?u64 = null,
    /// First toggle whose catalog can still apply on this visit to the device.
    enable_from: u64 = 1,
    awake: keep_awake.State = .{},
    /// graff's child agents (`GetGraffDraftSubagents`).
    draft: Phase = .idle,
    draft_on: bool = false,
    draft_saving: bool = false,
    draft_call: ?u64 = null,
    /// graff's compaction point; null is graff's default.
    compact: Phase = .idle,
    compact_pct: ?u8 = null,
    compact_saving: bool = false,
    compact_call: ?u64 = null,
    /// The device's autonomy (`GetAutonomy`): what its agents may do
    /// without asking, and whether someone chose it.
    autonomy: Phase = .idle,
    autonomy_level: setup.Autonomy = .full_access,
    autonomy_chosen: bool = false,
    autonomy_saving: bool = false,
    autonomy_call: ?u64 = null,
    /// The session-title agent and model (`TitleSettings`).
    titles: Phase = .idle,
    title_harness: ?agents.Id = null,
    title_model: ?[]const u8 = null,
    titles_failure: std.ArrayList(u8) = .empty,
    title_saving: bool = false,
    /// Which list is open: false the agents, true the models.
    title_menu: ?bool = null,
    titles_call: ?u64 = null,
    models: Phase = .idle,
    title_models: ?workspace.Models = null,
    models_failure: std.ArrayList(u8) = .empty,
    models_call: ?u64 = null,
    installing: ?agents.Id = null,
    installing_beta: bool = false,
    install_call: ?u64 = null,
    cancel_install_call: ?u64 = null,
    sign_in: ?SignIn = null,
    /// Code input for `paste-code` agent sign-ins (e.g., Antigravity).
    sign_in_code: ui.TextBuffer = .{},
    focus_sign_in_code: bool = false,
    /// Active tab inside Settings › Agents › Transcription card.
    dictation_tab: DictationTab = .models,
    /// System-wide dictation replacement rules (`heard => written`) and history filter.
    dictation_replacements: ui.TextBuffer = .{},
    dictation_replacements_synced: bool = false,
    dictation_history_search: ui.TextBuffer = .{},
    /// Keep cancelled starts until their reply: it owns the engine login
    /// which must be cancelled even though the visible flow has gone away.
    sign_in_starts: std.ArrayList(SignInStart) = .empty,
    sign_in_attempt: u64 = 0,
    sign_in_failure: ?SignInFailure = null,
    /// Screen Recording's Allow was used: System Settings and the restart
    /// instead (macOS asks once).
    screen_requested: bool = false,
    /// NanoAttention managed local server (Flint INT4 & Inkling 2 Mini, macOS Apple Silicon only).
    flint: Phase = .idle,
    flint_status: @import("native_flint.zig").Status = .{},
    flint_model: ?@import("native_flint.zig").ModelKind = null,
    flint_context: ?u32 = null,
    flint_custom_dir: std.ArrayList(u8) = .empty,
    flint_busy: bool = false,
    flint_call: ?u64 = null,
    flint_err: std.ArrayList(u8) = .empty,
    /// The download page last opened from the card (`openDownloadPage`).
    flint_opened_url: std.ArrayList(u8) = .empty,
    /// An in-app weights download request in flight (start, pause, cancel).
    flint_dl_call: ?u64 = null,
    /// When the card next asks the engine how a download is going (`tick`).
    flint_poll_at: f64 = 0,

    pub fn deinit(p: *Page, gpa: Allocator) void {
        p.awake.reset(gpa);
        if (p.list) |*l| l.deinit();
        if (p.title_models) |*m| m.deinit();
        for ([_]*std.ArrayList(u8){ &p.failure, &p.err, &p.install_notice, &p.titles_failure, &p.models_failure, &p.flint_custom_dir, &p.flint_err, &p.flint_opened_url }) |l| l.deinit(gpa);
        p.flint_status.deinit(gpa);
        if (p.target) |t| gpa.free(t);
        if (p.title_model) |m| gpa.free(m);
        if (p.sign_in) |*s| s.deinit(gpa);
        @import("text_buffer.zig").deinit(&p.sign_in_code);
        @import("text_buffer.zig").deinit(&p.dictation_replacements);
        @import("text_buffer.zig").deinit(&p.dictation_history_search);
        p.sign_in_starts.deinit(gpa);
        if (p.sign_in_failure) |f| gpa.free(f.message);
    }

    pub fn descriptors(p: *const Page) []const agents.Descriptor {
        return if (p.list) |l| l.items else &.{};
    }
};

pub fn setText(gpa: Allocator, l: *std.ArrayList(u8), text: []const u8) void {
    l.clearRetainingCapacity();
    l.appendSlice(gpa, text) catch {};
}

fn friendly(e: []const u8) []const u8 {
    return if (std.mem.eql(u8, e, "not connected")) "Engine not connected" else e;
}

/// A synchronous failure can have id zero (offline) or an assigned id
/// (write failed). Once call returns, only the recorded id may complete.
fn current(slot: *?u64, id: u64) bool {
    if (slot.* != in_call and slot.* != id) return false;
    slot.* = null;
    return true;
}

/// An engine to ask: connected, with a socket (the GPUI app's `engine()`;
/// the parity renderer is "connected" with none).
fn live(a: *const App) bool {
    return a.engine.up();
}

/// Sends `method`, remembering its id in `slot`.
fn send(a: *App, slot: *?u64, method: []const u8, params: anytype, h: rpc.Handler) void {
    slot.* = in_call;
    const call = a.engine.call(method, params, h);
    if (slot.* != in_call) return; // The handler already ran.
    // Failing to allocate the RPC frame returns null without a callback.
    slot.* = call orelse return h.func(h.ctx, 0, .{ .err = "The request could not be sent." });
}

/// `ListHarnesses` and the settings below it, against the shown device.
/// No engine: the page waits, as the GPUI app's does.
pub fn load(a: *App) void {
    const p = &a.view.agents;
    if (!live(a)) return;
    loadTitles(a, null);
    loadDraft(a, null);
    loadCompact(a, .read);
    loadAutonomy(a, null);
    if (comptime @import("builtin").os.tag == .macos) loadFlint(a);
    p.phase = .loading;
    send(a, &p.list_call, "ListHarnesses", .{ .targetDeviceId = p.target }, .of(App, a, onList));
}

fn onList(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.list_call, id)) return;
    switch (r) {
        .ok => |v| setList(a, v),
        .err => |e| {
            p.phase = .failed;
            setText(a.gpa, &p.failure, friendly(e));
        },
        else => {},
    }
    a.redraw();
}

/// Show a catalog as if the engine sent it (tests and fixtures).
pub fn setList(a: *App, v: json.Value) void {
    const p = &a.view.agents;
    if (p.list == null) p.list = .init(a.gpa);
    p.list.?.replace(v) catch {
        p.phase = .failed;
        return setText(a.gpa, &p.failure, "Unexpected reply");
    };
    p.phase = .ready;
}

/// The composer's catalog follows this device's changes
/// (`bump_harness_catalog`).
fn bump(a: *App, v: ?json.Value) void {
    if (a.view.agents.target != null) return;
    if (v) |list| return a.harnesses.replace(list) catch {};
    _ = a.engine.call("ListHarnesses", .{}, .of(App, a, onAppHarnesses));
}

fn onAppHarnesses(a: *App, _: u64, r: rpc.Reply) void {
    if (r == .ok) a.harnesses.replace(r.ok) catch {};
    a.redraw();
}

/// Flip one agent; the reply is the device's fresh catalog.
pub fn setEnabled(a: *App, id: agents.Id, on: bool) void {
    const p = &a.view.agents;
    p.err.clearRetainingCapacity();
    send(a, &p.enable_call, "SetHarnessEnabled", .{ .harness = id.wire(), .enabled = on, .targetDeviceId = p.target }, .of(App, a, onEnabled));
}

fn onEnabled(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    const latest = current(&p.enable_call, id);
    switch (r) {
        .ok => |v| {
            // Toggles can overlap. A later failure has no catalog, so keep
            // the newest successful snapshot even if it arrives afterward.
            if (id < p.enable_from) return;
            p.enable_from = id + 1;
            setList(a, v);
            bump(a, v);
        },
        .err => |e| if (latest) setText(a.gpa, &p.err, friendly(e)),
        else => {},
    }
    a.redraw();
}

pub fn install(a: *App, id: agents.Id, beta: bool) void {
    const p = &a.view.agents;
    if (p.installing != null) return;
    p.installing = id;
    p.installing_beta = beta;
    p.err.clearRetainingCapacity();
    p.install_notice.clearRetainingCapacity();
    send(a, &p.install_call, "InstallHarness", .{ .harness = id.wire(), .targetDeviceId = p.target, .beta = beta }, .of(App, a, onInstall));
}

fn onInstall(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.install_call, id) or p.installing == null) return;
    const which = p.installing.?;
    const beta = p.installing_beta;
    p.cancel_install_call = null;
    p.installing = null;
    p.installing_beta = false;
    switch (r) {
        .ok => |v| {
            setList(a, v);
            if (which == .graff) setText(a.gpa, &p.install_notice, agents.graffInstallNotice(beta));
            bump(a, v);
        },
        .err => |e| {
            p.err.clearRetainingCapacity();
            p.err.print(a.gpa, "Installation failed — {s}", .{friendly(e)}) catch {};
        },
        else => {},
    }
    a.redraw();
}

pub fn cancelInstall(a: *App) void {
    const p = &a.view.agents;
    const id = p.installing orelse return;
    send(a, &p.cancel_install_call, "CancelInstall", .{ .harness = id.wire(), .targetDeviceId = p.target, .beta = false }, .of(App, a, onCancelInstall));
}

fn onCancelInstall(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.cancel_install_call, id) or r != .err or p.installing == null) return;
    p.err.clearRetainingCapacity();
    p.err.print(a.gpa, "Cancellation failed — {s}", .{friendly(r.err)}) catch {};
    a.redraw();
}

/// StartAgentLogin, then PollAgentLogin each second until the engine says
/// how it went, opening the sign-in page the first time a poll names it.
pub fn startSignIn(a: *App, id: agents.Id) void {
    const p = &a.view.agents;
    if (p.target != null) {
        // The redirect lands on a loopback port of the agent's device.
        return setText(a.gpa, &p.err, "Sign in to this agent from its own device.");
    }
    p.err.clearRetainingCapacity();
    clearFailure(a);
    cancelSignIn(a);
    p.sign_in_attempt += 1;
    const attempt = p.sign_in_attempt;
    p.sign_in = .{ .harness = id, .attempt = attempt };
    p.sign_in_starts.append(a.gpa, .{ .attempt = attempt }) catch return failSignIn(a, "Sign-in failed to start: Out of memory");
    p.sign_in.?.call = in_call;
    const call = a.engine.call("StartAgentLogin", .{ .harness = id.wire() }, .of(App, a, onSignInStart));
    // Reacquire after call(): a synchronous failure may have removed both
    // the request and the flow. Never write through their former pointers.
    for (p.sign_in_starts.items, 0..) |*pending, i| if (pending.attempt == attempt) {
        if (call) |request_id| {
            pending.call = request_id;
            if (p.sign_in) |*s| if (s.attempt == attempt) {
                s.call = request_id;
            };
        } else {
            _ = p.sign_in_starts.orderedRemove(i);
            failSignIn(a, "Sign-in failed to start: Couldn't send request");
        }
        break;
    };
}

fn clearFailure(a: *App) void {
    const p = &a.view.agents;
    if (p.sign_in_failure) |f| a.gpa.free(f.message);
    p.sign_in_failure = null;
}

fn failSignIn(a: *App, message: []const u8) void {
    const p = &a.view.agents;
    var s = p.sign_in orelse return;
    p.sign_in = null;
    defer s.deinit(a.gpa);
    clearFailure(a);
    const owned = a.gpa.dupe(u8, message) catch return;
    p.sign_in_failure = .{ .harness = s.harness, .message = owned, .phase = s.phase };
}

fn onSignInStart(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    const attempt = for (p.sign_in_starts.items, 0..) |pending, i| {
        if (pending.call == id or pending.call == in_call) {
            _ = p.sign_in_starts.orderedRemove(i);
            break pending.attempt;
        }
    } else return;
    const login = if (r == .ok and r.ok == .object) r.ok.object.get("loginId") else null;
    const wanted = if (p.sign_in) |s| s.attempt == attempt else false;
    if (!wanted) {
        // A cancelled or replaced start still created an engine task.
        // Its reply belongs to that attempt, never the current retry.
        if (login) |l| if (l == .string) cancelLogin(a, l.string);
        return;
    }
    const s = &p.sign_in.?;
    s.call = null;
    switch (r) {
        .ok => {
            if (login == null or login.? != .string) return failSignIn(a, "Sign-in failed to start: Unexpected reply");
            s.login_id = a.gpa.dupe(u8, login.?.string) catch {
                cancelLogin(a, login.?.string);
                return failSignIn(a, "Sign-in failed to start: Out of memory");
            };
            if (r.ok.object.get("mode")) |m| if (m == .string and std.mem.eql(u8, m.string, "paste-code")) {
                s.paste_code = true;
                p.sign_in_code.clear();
                p.focus_sign_in_code = true;
            };
            s.phase = .starting;
            s.next_poll = a.now + 1;
        },
        .err => |e| {
            var buf: [256]u8 = undefined;
            failSignIn(a, std.fmt.bufPrint(&buf, "Sign-in failed to start: {s}", .{friendly(e)}) catch "Sign-in failed to start");
        },
        else => {},
    }
    a.redraw();
}

fn poll(a: *App) void {
    const s = if (a.view.agents.sign_in) |*x| x else return;
    s.next_poll = null;
    const login = s.login_id orelse return;
    const attempt = s.attempt;
    s.call = in_call;
    const call = a.engine.call("PollAgentLogin", .{ .loginId = login }, .of(App, a, onPoll));
    if (a.view.agents.sign_in) |*active| if (active.attempt == attempt and active.call == in_call) {
        active.call = call;
        if (call == null) failSignIn(a, "Couldn't check the sign-in: Couldn't send request");
    };
}

fn onPoll(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    const s = if (p.sign_in) |*x| x else return;
    // An immediate failure belongs only to the poll being sent, not to
    // any newer flow which happens to occupy the page.
    if (s.call != id and s.call != in_call) return;
    s.call = null;
    defer a.redraw();
    const v = switch (r) {
        .ok => |v| v,
        .err => |e| return failSignIn(a, friendly(e)),
        else => return,
    };
    if (v != .object) return failSignIn(a, "Unexpected reply");
    const o = v.object;
    const status = workspace.str(a.gpa, o, "status") orelse return failSignIn(a, "Unexpected reply");
    defer a.gpa.free(status);
    const message = workspace.str(a.gpa, o, "message");
    if (std.mem.eql(u8, status, "pending")) {
        if (o.get("url")) |u| if (u == .string) {
            if (!s.opened) {
                s.opened = true;
                _ = nanoui.shell.openUrl(u.string);
                if (s.paste_code) p.focus_sign_in_code = true;
            }
            s.phase = .authenticating;
        };
        if (s.message) |m| a.gpa.free(m);
        s.message = message;
        s.next_poll = a.now + 1;
    } else if (std.mem.eql(u8, status, "done")) {
        if (message) |m| a.gpa.free(m);
        clearFailure(a);
        p.sign_in_code.clear();
        p.focus_sign_in_code = false;
        s.deinit(a.gpa);
        p.sign_in = null;
        bump(a, null);
    } else {
        defer if (message) |m| a.gpa.free(m);
        p.sign_in_code.clear();
        p.focus_sign_in_code = false;
        failSignIn(a, message orelse "Unknown error");
    }
}

fn setSignInSubmitError(gpa: Allocator, s: *SignIn, text: []const u8) void {
    if (s.submit_err) |old| gpa.free(old);
    s.submit_err = gpa.dupe(u8, text) catch null;
}

/// Send a pasted OAuth authorization code for a `paste-code` agent sign-in (e.g., Antigravity).
pub fn submitSignInCode(a: *App) void {
    const p = &a.view.agents;
    const s = if (p.sign_in) |*x| x else return;
    if (!s.paste_code or s.submitting) return;
    const login = s.login_id orelse return;
    const code = std.mem.trim(u8, p.sign_in_code.text(), " \t\r\n");
    if (code.len == 0) {
        setSignInSubmitError(a.gpa, s, "Paste the authorization code from your browser.");
        a.redraw();
        return;
    }
    if (s.submit_err) |old| {
        a.gpa.free(old);
        s.submit_err = null;
    }
    const attempt = s.attempt;
    s.submitting = true;
    s.submit_call = in_call;
    const call = a.engine.call("CompleteAgentLogin", .{ .loginId = login, .code = code }, .of(App, a, onSignInComplete));
    if (a.view.agents.sign_in) |*active| if (active.attempt == attempt and active.submit_call == in_call) {
        active.submit_call = call;
        if (call == null) {
            active.submitting = false;
            setSignInSubmitError(a.gpa, active, "Couldn't submit code: Engine not connected");
        }
    };
    a.redraw();
}

fn onSignInComplete(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    const s = if (p.sign_in) |*x| x else return;
    if (s.submit_call != id and s.submit_call != in_call) return;
    s.submit_call = null;
    s.submitting = false;
    defer a.redraw();
    switch (r) {
        .ok => {
            clearFailure(a);
            p.sign_in_code.clear();
            p.focus_sign_in_code = false;
            s.deinit(a.gpa);
            p.sign_in = null;
            bump(a, null);
        },
        .err => |e| setSignInSubmitError(a.gpa, s, friendly(e)),
        else => {},
    }
}

pub fn cancelSignIn(a: *App) void {
    const p = &a.view.agents;
    var s = p.sign_in orelse return;
    p.sign_in = null;
    p.sign_in_code.clear();
    p.focus_sign_in_code = false;
    defer s.deinit(a.gpa);
    if (s.login_id) |login| cancelLogin(a, login);
    a.redraw();
}

fn cancelLogin(a: *App, login: []const u8) void {
    _ = a.engine.call("CancelAgentLogin", .{ .loginId = login }, .of(App, a, onIgnored));
}

fn onIgnored(_: *App, _: u64, _: rpc.Reply) void {}

/// `save` writes it; null only reads.
pub fn loadDraft(a: *App, save: ?bool) void {
    const p = &a.view.agents;
    if (save == null and !live(a)) return;
    p.draft_saving = save != null;
    if (save) |on| {
        send(a, &p.draft_call, "SetGraffDraftSubagents", .{ .enabled = on, .targetDeviceId = p.target }, .of(App, a, onDraft));
    } else {
        p.draft = .loading;
        send(a, &p.draft_call, "GetGraffDraftSubagents", .{ .targetDeviceId = p.target }, .of(App, a, onDraft));
    }
}

fn onDraft(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.draft_call, id)) return;
    const saving = p.draft_saving;
    p.draft_saving = false;
    switch (r) {
        .ok => |v| if (v == .bool) {
            p.draft = .ready;
            p.draft_on = v.bool;
            p.err.clearRetainingCapacity();
        } else problem(a, saving, &p.draft, "Unexpected reply"),
        .err => |e| problem(a, saving, &p.draft, friendly(e)),
        else => {},
    }
    a.redraw();
}

/// A failed write goes to the error strip; a failed read leaves its part
/// unready.
fn problem(a: *App, saving: bool, phase: *Phase, why: []const u8) void {
    if (saving) setText(a.gpa, &a.view.agents.err, why) else phase.* = .failed;
}

pub const CompactLoad = union(enum) { read, save: ?u8 };

/// `.save` writes a point (null restores graff's default); `.read` reads.
pub fn loadCompact(a: *App, what: CompactLoad) void {
    const p = &a.view.agents;
    if (what == .read and !live(a)) return;
    p.compact_saving = what == .save;
    switch (what) {
        .save => |pct| send(a, &p.compact_call, "SetGraffCompactAt", .{ .pct = pct, .targetDeviceId = p.target }, .of(App, a, onCompact)),
        .read => {
            p.compact = .loading;
            send(a, &p.compact_call, "GetGraffCompactAt", .{ .targetDeviceId = p.target }, .of(App, a, onCompact));
        },
    }
}

fn onCompact(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.compact_call, id)) return;
    const saving = p.compact_saving;
    p.compact_saving = false;
    switch (r) {
        .ok => |v| switch (v) {
            .null => setCompact(a, null),
            .integer => |n| setCompact(a, std.math.cast(u8, n)),
            else => problem(a, saving, &p.compact, "Unexpected reply"),
        },
        .err => |e| problem(a, saving, &p.compact, friendly(e)),
        else => {},
    }
    a.redraw();
}

/// Show graff's point as if the engine said it (tests and fixtures).
pub fn setCompact(a: *App, pct: ?u8) void {
    const p = &a.view.agents;
    p.compact = .ready;
    p.compact_pct = pct;
    p.err.clearRetainingCapacity();
}

/// Inspect Native Flint status & host unified memory on the target device.
pub fn loadFlint(a: *App) void {
    const p = &a.view.agents;
    if (!live(a)) return;
    p.flint = .loading;
    send(a, &p.flint_call, "GetNativeFlintStatus", .{ .targetDeviceId = p.target }, .of(App, a, onFlint));
}

pub fn startFlint(a: *App) void {
    const flint = @import("native_flint.zig");
    const p = &a.view.agents;
    if (!live(a) or p.flint_busy) return;
    p.flint_busy = true;
    p.flint_err.clearRetainingCapacity();
    const model = flint.effectiveModel(&p.flint_status, p.flint_model);
    const ctx = flint.effectiveContextFor(&p.flint_status, model, p.flint_context);
    const preset_dir = flint.checkpointDirFor(&p.flint_status, model);
    const dir: ?[]const u8 = if (p.flint_custom_dir.items.len > 0)
        p.flint_custom_dir.items
    else if (preset_dir.len > 0)
        preset_dir
    else
        null;
    send(a, &p.flint_call, "StartNativeFlint", .{
        .checkpointDir = dir,
        .context = ctx,
        .modelKind = model.wire(),
        .targetDeviceId = p.target,
    }, .of(App, a, onFlintToggle));
    a.redraw();
}

pub fn stopFlint(a: *App) void {
    const p = &a.view.agents;
    if (!live(a) or p.flint_busy) return;
    p.flint_busy = true;
    p.flint_err.clearRetainingCapacity();
    send(a, &p.flint_call, "StopNativeFlint", .{ .targetDeviceId = p.target }, .of(App, a, onFlintToggle));
    a.redraw();
}

pub fn pickFlintFolder(a: *App) void {
    const flint = @import("native_flint.zig");
    const p = &a.view.agents;
    if (p.flint_busy or p.flint_status.state == .running) return;
    const model = flint.effectiveModel(&p.flint_status, p.flint_model);
    const paths = (nanoui.dialog.open(a.gpa, .{
        .title = model.dialogTitle(),
        .button = "Choose",
        .files = false,
        .directories = true,
    }) catch return) orelse return;
    defer nanoui.dialog.freePaths(a.gpa, paths);
    if (paths.len == 0) return;
    setText(a.gpa, &p.flint_custom_dir, paths[0]);
    p.flint_err.clearRetainingCapacity();
    a.redraw();
}

pub const DownloadAction = enum {
    /// Also resume and retry: the engine continues from what is on disk.
    start,
    pause,
    cancel,

    /// What the card says when the engine can't be asked.
    fn offlineText(x: DownloadAction) []const u8 {
        return switch (x) {
            .start => "CodeGraff is not connected. Reconnect to start the download.",
            .pause => "Couldn’t pause while offline. The download may still be running. Reconnect to check.",
            .cancel => "Couldn’t cancel while offline. Reconnect to check the download and try again.",
        };
    }

    fn method(x: DownloadAction) []const u8 {
        return switch (x) {
            .start => "StartNativeModelDownload",
            .pause => "PauseNativeModelDownload",
            .cancel => "CancelNativeModelDownload",
        };
    }
};

/// Starts, pauses or cancels the shown model's in-app weights download.
/// The engine answers with its status, which the card then shows.
pub fn downloadWeights(a: *App, action: DownloadAction) void {
    const flint = @import("native_flint.zig");
    const p = &a.view.agents;
    if (p.flint_dl_call != null) return;
    if (!live(a)) {
        // Nothing can be sent; say so rather than ignore the click.
        setText(a.gpa, &p.flint_err, action.offlineText());
        a.redraw();
        return;
    }
    p.flint_err.clearRetainingCapacity();
    const model = flint.effectiveModel(&p.flint_status, p.flint_model);
    send(a, &p.flint_dl_call, action.method(), .{ .modelKind = model.wire(), .targetDeviceId = p.target }, .of(App, a, onFlintDownload));
    a.redraw();
}

fn onFlintDownload(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.flint_dl_call, id)) return;
    switch (r) {
        .ok => |v| {
            setFlintStatus(a, v);
            // This answer is the engine's latest word; ask again in a while.
            p.flint_poll_at = a.now + download_poll_seconds;
        },
        // Why the engine refused, on the card; what it showed stays.
        .err => |e| setText(a.gpa, &p.flint_err, friendly(e)),
        else => {},
    }
    a.redraw();
}

/// How often the card asks the engine about a download that is under way.
const download_poll_seconds = 2.0;

/// While the Agents page shows a download that is fetching or verifying,
/// asks the engine for its status again; stops once the download ends. The
/// time it next wants to be called at, if any.
pub fn tick(a: *App, now: f64) ?f64 {
    if (comptime @import("builtin").os.tag != .macos) return null;
    const flint = @import("native_flint.zig");
    const p = &a.view.agents;
    if (!a.view.settings_open or a.settings.section != .harnesses) return null;
    if (p.flint != .ready or !live(a)) return null;
    const active = for (flint.ModelKind.all) |kind| {
        if (flint.downloadFor(&p.flint_status, kind)) |d| if (d.active()) break true;
    } else false;
    if (!active) return null;
    if (now < p.flint_poll_at) return p.flint_poll_at;
    p.flint_poll_at = now + download_poll_seconds;
    // One question at a time, and never across a request of the card's own.
    if (!p.flint_busy and p.flint_call == null and p.flint_dl_call == null) {
        send(a, &p.flint_call, "GetNativeFlintStatus", .{ .targetDeviceId = p.target }, .of(App, a, onFlintPoll));
    }
    return p.flint_poll_at;
}

/// A poll's answer. A failed poll leaves the card as it is: the next one
/// asks again.
fn onFlintPoll(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.flint_call, id)) return;
    switch (r) {
        // Progress moves on; why a request of the card's own was refused
        // stays on screen until the next request.
        .ok => |v| applyFlintStatus(a, v, true),
        else => {},
    }
    a.redraw();
}

/// Opens a model's download page in the browser. A test only records the
/// URL (`flint_opened_url`): a test run must never open a browser.
pub fn openDownloadPage(a: *App, url: []const u8) void {
    setText(a.gpa, &a.view.agents.flint_opened_url, url);
    if (!@import("builtin").is_test) _ = nanoui.shell.openUrl(url);
}

/// Inject a Native Flint / Inkling status snapshot (tests and visual fixtures).
pub fn setFlintStatus(a: *App, v: json.Value) void {
    applyFlintStatus(a, v, false);
}

fn applyFlintStatus(a: *App, v: json.Value, keep_err: bool) void {
    const p = &a.view.agents;
    p.flint_status.replaceFromJson(a.gpa, v) catch {
        p.flint = .failed;
        setText(a.gpa, &p.flint_err, "Unexpected Native Flint status reply");
        return;
    };
    p.flint = .ready;
    if (p.flint_model == null or p.flint_status.state == .running) p.flint_model = p.flint_status.model_kind;
    if (p.flint_context == null and p.flint_status.context > 0) p.flint_context = p.flint_status.context;
    if (!keep_err) p.flint_err.clearRetainingCapacity();
}

fn onFlint(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.flint_call, id)) return;
    p.flint_busy = false;
    switch (r) {
        .ok => |v| setFlintStatus(a, v),
        .err => |e| {
            p.flint = .failed;
            setText(a.gpa, &p.flint_err, friendly(e));
        },
        else => {},
    }
    a.redraw();
}

fn onFlintToggle(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.flint_call, id)) return;
    p.flint_busy = false;
    switch (r) {
        .ok => |v| {
            setFlintStatus(a, v);
            p.flint_custom_dir.clearRetainingCapacity();
            if (p.target == null) _ = @import("model_picker.zig").refreshCatalog(a, "graff");
        },
        .err => |e| setText(a.gpa, &p.flint_err, friendly(e)),
        else => {},
    }
    a.redraw();
}

/// `save` writes a level; null reads the device's.
pub fn loadAutonomy(a: *App, save: ?setup.Autonomy) void {
    const p = &a.view.agents;
    if (save == null and !live(a)) return;
    p.autonomy_saving = save != null;
    if (save) |x| {
        send(a, &p.autonomy_call, "SetAutonomy", .{ .autonomy = x.wire(), .targetDeviceId = p.target }, .of(App, a, onAutonomy));
    } else {
        p.autonomy = .loading;
        send(a, &p.autonomy_call, "GetAutonomy", .{ .targetDeviceId = p.target }, .of(App, a, onAutonomy));
    }
}

fn onAutonomy(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.autonomy_call, id)) return;
    const saving = p.autonomy_saving;
    p.autonomy_saving = false;
    switch (r) {
        .ok => |v| if (setup.readAutonomy(v)) |x| setAutonomy(a, x) else problem(a, saving, &p.autonomy, "Unexpected reply"),
        .err => |e| problem(a, saving, &p.autonomy, friendly(e)),
        else => {},
    }
    a.redraw();
}

/// Show the device's autonomy as if the engine said it (setup's answer,
/// tests and fixtures).
pub fn setAutonomy(a: *App, x: setup.Read) void {
    const p = &a.view.agents;
    p.autonomy = .ready;
    p.autonomy_level = x.autonomy;
    p.autonomy_chosen = x.chosen;
}

pub const TitleChoice = struct { harness: ?agents.Id, model: ?[]const u8 };

pub fn loadTitles(a: *App, save: ?TitleChoice) void {
    const p = &a.view.agents;
    if (save == null and !live(a)) return;
    p.title_menu = null;
    p.title_saving = save != null;
    if (save) |s| {
        send(a, &p.titles_call, "SetTitleSettings", .{ .harness = if (s.harness) |h| h.wire() else null, .model = s.model, .targetDeviceId = p.target }, .of(App, a, onTitles));
    } else send(a, &p.titles_call, "GetTitleSettings", .{ .targetDeviceId = p.target }, .of(App, a, onTitles));
}

fn onTitles(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.titles_call, id)) return;
    const saving = p.title_saving;
    p.title_saving = false;
    defer a.redraw();
    const v = switch (r) {
        .ok => |v| v,
        .err => |e| return if (saving) setText(a.gpa, &p.err, friendly(e)) else {
            p.titles = .failed;
            setText(a.gpa, &p.titles_failure, friendly(e));
        },
        else => return,
    };
    setTitles(a, v);
    p.err.clearRetainingCapacity();
    if (p.title_harness) |h| {
        p.models = .loading;
        send(a, &p.models_call, "ListModels", .{ .harness = h.wire(), .targetDeviceId = p.target }, .of(App, a, onModels));
    } else p.models = .idle;
}

/// Show title settings as if the engine sent them (tests and fixtures).
pub fn setTitles(a: *App, v: json.Value) void {
    const p = &a.view.agents;
    const o = if (v == .object) v.object else json.ObjectMap.empty;
    // An agent from a newer build reads as automatic.
    p.title_harness = if (o.get("harness")) |h| (if (h == .string) agents.Id.parse(h.string) else null) else null;
    if (p.title_model) |m| a.gpa.free(m);
    p.title_model = workspace.str(a.gpa, o, "model");
    p.titles = .ready;
}

fn onModels(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.agents;
    if (!current(&p.models_call, id)) return;
    switch (r) {
        .ok => |v| {
            if (p.title_models == null) p.title_models = .init(a.gpa);
            if (p.title_models.?.replace(v)) {
                p.models = .ready;
            } else |_| {
                p.models = .failed;
                setText(a.gpa, &p.models_failure, "Unexpected reply");
            }
        },
        .err => |e| {
            p.models = .failed;
            setText(a.gpa, &p.models_failure, friendly(e));
        },
        else => {},
    }
    a.redraw();
}

/// Another device: another set of installs and switches, so everything
/// is read again through it.
pub fn setTarget(a: *App, target: ?[]const u8) void {
    const p = &a.view.agents;
    p.device_menu = false;
    const same = if (p.target) |t| (if (target) |x| std.mem.eql(u8, t, x) else false) else target == null;
    if (same) return a.redraw();
    cancelSignIn(a);
    clearFailure(a);
    p.awake.reset(a.gpa);
    p.enable_from = a.engine.mux.next_id;
    inline for (.{ "list_call", "enable_call", "draft_call", "compact_call", "autonomy_call", "titles_call", "models_call", "install_call", "cancel_install_call" }) |f| @field(p, f) = null;
    p.autonomy = .idle;
    p.autonomy_saving = false;
    p.draft = .idle;
    p.draft_saving = false;
    p.compact = .idle;
    p.compact_saving = false;
    p.flint = .idle;
    p.flint_busy = false;
    p.flint_call = null;
    p.flint_dl_call = null;
    p.flint_poll_at = 0;
    p.flint_model = null;
    p.flint_context = null;
    p.flint_custom_dir.clearRetainingCapacity();
    p.flint_err.clearRetainingCapacity();
    p.titles = .idle;
    p.models = .idle;
    p.title_menu = null;
    p.title_saving = false;
    p.installing = null;
    p.installing_beta = false;
    p.install_notice.clearRetainingCapacity();
    p.err.clearRetainingCapacity();
    if (p.target) |t| a.gpa.free(t);
    p.target = if (target) |t| a.gpa.dupe(u8, t) catch null else null;
    p.phase = .idle;
    load(a);
    a.redraw();
}

// Rendering.

pub fn page(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.agents;
    const cua = @import("view_settings_agents_cua.zig");
    // Only a native backend or an injected permission probe can service this card.
    const show_cua = @import("builtin").os.tag == .macos or a.cua.read_perms != null;
    if (p.phase == .idle and live(a)) load(a);
    if (p.sign_in) |s| if (s.next_poll) |t| {
        if (c.time >= t) poll(a) else c.frameIn(@floatCast(t - c.time));
    };
    if (show_cua and p.computer_use != .normal) {
        cua.card(c, a, k);
        set.space(c, 24);
    }
    {
        const h = ui.div(c).row().wFull().h(28).itemsCenter();
        defer h.end();
        set.header(c, k, "Agents", null);
        ui.spacer(c);
        cards.switcher(c, a, k);
    }
    set.subtitle(c, k, "Install agents and choose which ones CodeGraff can use.", true);
    if (p.err.items.len > 0) _ = errorStrip(c, k, p.err.items, set.inner_w);
    if (p.install_notice.items.len > 0) set.subtitle(c, k, p.install_notice.items, false);
    if (@import("view_setup.zig").enabled) cards.accessCard(c, a, k);
    keep_awake.card(c, a, k);
    switch (p.phase) {
        .idle, .loading => {
            const cd = set.card(c, k);
            defer cd.end();
            const in = ui.div(c).column().wFull().p(16);
            defer in.end();
            skeleton(c, k, 4);
        },
        .failed => {
            _ = errorStrip(c, k, p.failure.items, set.inner_w);
            set.space(c, 8);
            const r = ui.div(c).row();
            defer r.end();
            if (shots.action(c, k, "Retry")) load(a);
        },
        .ready => {
            const cd = set.card(c, k);
            defer cd.end();
            rows.list(c, a, k);
        },
    }
    cards.nativeFlintCard(c, a, k);
    @import("view_settings_dictation.zig").dictationCard(c, a, k);
    if (show_cua and p.computer_use == .normal) cua.card(c, a, k);
    cards.draftCard(c, a, k);
    cards.botsCard(c, a, k);
    cards.titlesCard(c, a, k);
    if (@import("view_setup.zig").enabled) cards.setupCard(c, a, k);
}

pub fn overlays(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.agents;
    if (p.device_menu) if (p.device_anchor) |at| cards.deviceMenu(c, a, k, at);
}

/// `section_card` `mt` below what's above.
pub fn card(c: *ui.Context, k: theme.Colors, mt: f32) ui.Div {
    set.space(c, mt);
    return ui.div(c).column().wFull().p(1).rounded(12).border(k.border).borderW(1).bg(if (k.frosted) k.card else k.shell);
}

/// The inside of a card padded 16 (`section_card().p(16)`).
pub fn cardInner() f32 {
    return set.inner_w - 2 - 2 * 16;
}

/// `error_strip`: red-tinted, a warning triangle, the words wrapped in
/// `w`. True when clicked.
pub fn errorStrip(c: *ui.Context, k: theme.Colors, message: []const u8, w: f32) bool {
    set.space(c, 16);
    const s = ui.div(c).row().w(w).px(17).py(13).gap(8).rounded(12).border(k.danger.alpha(0.2)).borderW(1).bg(k.danger.alpha(0.06));
    defer s.end();
    {
        const ic = ui.div(c).column().pt(2);
        defer ic.end();
        icons.icon(c, .@"danger-triangle", 16, k.danger_muted.alpha(0.9), 0);
    }
    const t = ui.div(c).column().w(@max(w - 2 * 17 - 16 - 8, 80));
    {
        defer t.end();
        ui.text(c, message, set.st(c, 12.5, .{ .wrap = true, .color = k.danger_muted.alpha(0.9) }));
    }
    return s.clicked();
}

/// `skeleton_rows`: bars whose washes breathe one after another.
pub fn skeleton(c: *ui.Context, k: theme.Colors, count: usize) void {
    // Reduced motion: still bars, and no frames for them.
    const delta: f32 = if (c.reduced_motion) 0 else @floatCast(@mod(c.time / 2.4, 1.0));
    if (!c.reduced_motion) kit.loaderFrame(c, 1.0 / 30.0);
    const col = ui.div(c).column().wFull().gap(6).py(4);
    defer col.end();
    for (0..count) |i| {
        const phase = @mod(delta - @as(f32, @floatFromInt(i)) * 0.08, 1.0);
        const wave = 0.5 - 0.5 * @cos(phase * std.math.tau);
        const bar = ui.div(c).row().wFull().h(28).rounded(6).bg(k.ink(0.04)).opacity(0.35 + 0.4 * wave);
        bar.end();
    }
}

/// The bare `toggle_switch`, dimmed to 0.35 when it can't be used. True
/// when clicked and usable.
pub fn toggle(c: *ui.Context, k: theme.Colors, on: bool, usable: bool) bool {
    var box = ui.div(c).row();
    if (!usable) box = box.opacity(0.35);
    defer box.end();
    const hit = kit.toggleSwitch(c, k, on);
    return usable and hit;
}

/// `row_title`, cut with an ellipsis at `w`.
pub fn title(c: *ui.Context, k: theme.Colors, text: []const u8, w: f32) void {
    kit.ellipsisText(c, text, set.st(c, 13, .{ .weight = .medium, .color = k.text }), @max(w, 40));
}

/// `page_subtitle` in a box `w` wide.
pub fn subtitleIn(c: *ui.Context, k: theme.Colors, text: []const u8, w: f32) void {
    set.space(c, 4);
    const s = ui.div(c).column().w(w);
    defer s.end();
    ui.text(c, text, set.st(c, 13, .{ .wrap = true, .color = k.muted }));
}

/// `badge`: a hairline pill (its edge inside its size, as GPUI's).
pub fn badge(c: *ui.Context, k: theme.Colors, label: []const u8) ui.Div {
    const b = ui.div(c).row().px(9).py(3).roundedFull().border(k.border).borderW(1);
    ui.text(c, label, set.st(c, 10.5, .{ .color = k.muted }));
    return b;
}

pub fn badgeW(c: *ui.Context, label: []const u8) f32 {
    return 2 * 9 + c.text.width(label, .{ .size = 10.5 });
}

pub fn actionW(c: *ui.Context, label: []const u8) f32 {
    return 2 * 10 + c.text.width(label, .{ .size = 12 });
}

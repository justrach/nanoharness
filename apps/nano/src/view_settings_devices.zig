//! Settings › Devices, as the GPUI app's (settings/devices.rs): this build's
//! version, then a card of the workspace's devices, each with its platform
//! on a tile that carries its presence, a quiet line of whether it's online,
//! its platform, version and id; this one marked. Then pairing, updates and
//! remote control.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const set = @import("view_settings.zig");
const kit = @import("view_kit.zig");
const account = @import("app_account.zig");
const workspace = @import("workspace.zig");
const rpc = @import("rpc.zig");
const dialogs = @import("view_chat_menu.zig");
const updates_panel = @import("view_settings_devices_updates.zig");
const pairing_panel = @import("view_settings_control_pairing.zig");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

const phi: f32 = 1.618;

/// What the page keeps between frames.
pub const Page = struct {
    /// The device being renamed, and its name as typed.
    rename: std.ArrayList(u8) = .empty,
    renaming: bool = false,
    name: ui.TextBuffer = .{},
    focus_name: bool = false,
    /// The device whose id chip says "Copied", until `copied_until`.
    copied: std.ArrayList(u8) = .empty,
    copied_until: f64 = 0,
    /// The device whose Remove asks for a second click.
    confirm_remove: std.ArrayList(u8) = .empty,
    /// The strip under the version; a click clears it.
    failure: std.ArrayList(u8) = .empty,
    /// Settings → Devices → Allow remote control (`GetRemoteControl`).
    remote_on: bool = false,
    remote_known: bool = false,
    remote_saving: bool = false,
    remote_call: ?u64 = null,
    pairing: pairing_panel.State = .{},
    /// Parked remote actions (`GetRemoteApprovals`).
    pending: std.ArrayList(Pending) = .empty,
    pending_call: ?u64 = null,
    pending_known: bool = false,
    /// The expanded host's update controls.
    updates: updates_panel.State = .{},

    pub fn review(p: *Page) void {
        p.pairing.review();
        p.pending_known = false;
    }

    pub fn deinit(p: *Page, gpa: Allocator) void {
        @import("text_buffer.zig").deinit(&p.name);
        p.updates.deinit(gpa);
        p.pairing.deinit(gpa);
        p.rename.deinit(gpa);
        p.copied.deinit(gpa);
        p.confirm_remove.deinit(gpa);
        p.failure.deinit(gpa);
        clearPending(p, gpa);
        p.pending.deinit(gpa);
    }
};

pub const Pending = struct {
    id: []u8,
    device_id: []u8,
    summary: []u8,
    /// The engine's `allowOnce`: false where one approval can't cover the
    /// action (a terminal's every keystroke is its own request), so the row
    /// offers only Always allow and Deny.
    allow_once: bool = true,
    direct: bool = false,
};

fn setTo(gpa: Allocator, list: *std.ArrayList(u8), s: []const u8) void {
    list.clearRetainingCapacity();
    list.appendSlice(gpa, s) catch {};
}

fn openRename(a: *App, d: workspace.Device) void {
    const p = &a.view.devices;
    setTo(a.gpa, &p.rename, d.id);
    p.renaming = true;
    p.name.set(d.name);
    p.focus_name = true;
}

fn submitRename(a: *App) void {
    const p = &a.view.devices;
    p.renaming = false;
    const name = std.mem.trim(u8, p.name.text(), " \t\r\n");
    if (name.len == 0) return;
    a.call("Mutate", .{ .op = "renameDevice", .deviceId = p.rename.items, .name = name }, .of(App, a, onRenamed));
}

fn onRenamed(a: *App, _: u64, r: rpc.Reply) void {
    if (r == .err) fail(a, "Rename failed: {s}", .{r.err});
    a.redraw();
}

/// An offline device off the list (a finished cloud sandbox, a computer
/// that's gone); it comes back if that device starts Harness again.
fn forget(a: *App, id: []const u8) void {
    a.call("Mutate", .{ .op = "forgetDevice", .deviceId = id }, .of(App, a, onForgotten));
    a.view.devices.confirm_remove.clearRetainingCapacity();
}

fn onForgotten(a: *App, _: u64, r: rpc.Reply) void {
    if (r == .err) fail(a, "Couldn't remove the device: {s}", .{r.err});
    a.redraw();
}

fn fail(a: *App, comptime fmt: []const u8, args: anytype) void {
    const p = &a.view.devices;
    p.failure.clearRetainingCapacity();
    p.failure.print(a.gpa, fmt, args) catch {};
}

/// Escape closes the Rename dialog; false when it wasn't open.
pub fn escape(c: *ui.Context, a: *App) bool {
    const p = &a.view.devices;
    if (!p.renaming or !c.shortcut(.{ .key = ui.Shortcut.escape })) return false;
    p.renaming = false;
    return true;
}

/// Seen this recently, a device is online (`DEVICE_ONLINE_WINDOW_SECS`).
const online_window_ms: i64 = 70 * 1000;

pub fn online(last_seen_ms: i64, now_ms: i64) bool {
    return last_seen_ms > 0 and now_ms - last_seen_ms <= online_window_ms;
}

/// "just now", "5m ago", "3h ago", "2d ago", or "never seen"
/// (`format_last_seen`).
pub fn lastSeen(buf: []u8, then_ms: i64, now_ms: i64) []const u8 {
    if (then_ms == 0) return "never seen";
    const s = @divFloor(@max(now_ms - then_ms, 0), 1000);
    return (if (s < 60)
        std.fmt.bufPrint(buf, "just now", .{})
    else if (s < 3600)
        std.fmt.bufPrint(buf, "{d}m ago", .{@divFloor(s, 60)})
    else if (s < 86_400)
        std.fmt.bufPrint(buf, "{d}h ago", .{@divFloor(s, 3600)})
    else
        std.fmt.bufPrint(buf, "{d}d ago", .{@divFloor(s, 86_400)})) catch "";
}

/// What the page says the list is (`devices_subtitle`).
pub fn subtitle(scope: ?account.Scope) []const u8 {
    return switch (scope orelse .development) {
        .local => "Manage device details stored in this local workspace.",
        .synced => "Manage device names and inspect synced device metadata.",
        .development => "Manage device names for this workspace.",
    };
}

pub fn platformLabel(p: []const u8) []const u8 {
    const names = .{ .{ "macos", "macOS" }, .{ "darwin", "macOS" }, .{ "linux", "Linux" }, .{ "windows", "Windows" }, .{ "web", "Web" }, .{ "ios", "iOS" }, .{ "android", "Android" } };
    inline for (names) |n| if (std.mem.eql(u8, p, n[0])) return n[1];
    return p;
}

fn platformIcon(p: []const u8) icons.Name {
    if (std.mem.eql(u8, p, "macos") or std.mem.eql(u8, p, "darwin")) return .laptop;
    if (std.mem.eql(u8, p, "web")) return .global;
    if (std.mem.eql(u8, p, "ios") or std.mem.eql(u8, p, "android")) return .smartphone;
    return .monitor;
}

/// The id chip's text: `abcd1234…wxyz` for a long id (`short_id`).
pub fn shortId(buf: []u8, id: []const u8) []const u8 {
    if (id.len <= 12) return id;
    return std.fmt.bufPrint(buf, "{s}…{s}", .{ id[0..8], id[id.len - 4 ..] }) catch id;
}

fn clearPending(p: *Page, gpa: Allocator) void {
    for (p.pending.items) |row| {
        gpa.free(row.id);
        gpa.free(row.device_id);
        gpa.free(row.summary);
    }
    p.pending.clearRetainingCapacity();
}

pub fn addPending(p: *Page, gpa: Allocator, id: []const u8, device_id: []const u8, summary: []const u8, allow_once: bool) void {
    appendPending(p, gpa, id, device_id, summary, allow_once, false) catch {};
}

fn appendPending(p: *Page, gpa: Allocator, id: []const u8, device_id: []const u8, summary: []const u8, allow_once: bool, direct: bool) !void {
    const i = try gpa.dupe(u8, id);
    errdefer gpa.free(i);
    const d = try gpa.dupe(u8, device_id);
    errdefer gpa.free(d);
    const s = try gpa.dupe(u8, summary);
    errdefer gpa.free(s);
    try p.pending.append(gpa, .{ .id = i, .device_id = d, .summary = s, .allow_once = allow_once, .direct = direct });
}

/// A `GetRemoteApprovals` item's `allowOnce`; an engine that predates the
/// field leaves it out, and its rows keep the button they always had.
pub fn allowOnceOf(item: std.json.ObjectMap) bool {
    const v = item.get("allowOnce") orelse return true;
    return v != .bool or v.bool;
}

fn loadApprovals(a: *App) void {
    const p = &a.view.devices;
    if (!a.engine.up() or p.pending_call != null) return;
    if (a.engine.call("GetRemoteApprovals", rpc.empty, .of(App, a, onApprovals))) |id| p.pending_call = id;
}

fn onApprovals(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.devices;
    if (p.pending_call != id) return;
    p.pending_call = null;
    p.pending_known = true;
    switch (r) {
        .ok => |v| {
            clearPending(p, a.gpa);
            const items = if (v == .object) v.object.get("items") else null;
            if (items) |arr| if (arr == .array) {
                for (arr.array.items) |item| {
                    if (item != .object) continue;
                    const pid = if (item.object.get("id")) |x| (if (x == .string) x.string else "") else "";
                    const device = if (item.object.get("deviceId")) |x| (if (x == .string) x.string else "") else "";
                    const summary = if (item.object.get("summary")) |x| (if (x == .string) x.string else "") else "";
                    const kind = item.object.get("kind") orelse continue;
                    if (kind != .string or pid.len == 0) continue;
                    const direct = std.mem.eql(u8, kind.string, "rpc");
                    if (!direct and !std.mem.eql(u8, kind.string, "command")) continue;
                    appendPending(p, a.gpa, pid, device, summary, allowOnceOf(item.object), direct) catch {};
                }
            };
        },
        else => {},
    }
    a.redraw();
}

fn resolvePending(a: *App, id: []const u8, allow: bool, always: bool) void {
    const p = &a.view.devices;
    if (a.engine.up()) {
        if (p.pending_call != null) return;
        p.pending_known = false;
        p.pending_call = if (allow)
            a.engine.call("ApproveRemoteAction", .{ .id = id, .always = always }, .of(App, a, onApprovals))
        else
            a.engine.call("DenyRemoteAction", .{ .id = id }, .of(App, a, onApprovals));
        return;
    }
    var i: usize = 0;
    while (i < p.pending.items.len) {
        if (std.mem.eql(u8, p.pending.items[i].id, id)) {
            const row = p.pending.orderedRemove(i);
            a.gpa.free(row.id);
            a.gpa.free(row.device_id);
            a.gpa.free(row.summary);
        } else i += 1;
    }
    a.redraw();
}

fn loadRemote(a: *App) void {
    const p = &a.view.devices;
    if (!a.engine.up() or p.remote_call != null) return;
    if (a.engine.call("GetRemoteControl", rpc.empty, .of(App, a, onRemote))) |id| p.remote_call = id;
}

fn setRemote(a: *App, on: bool) void {
    const p = &a.view.devices;
    if (!a.engine.up() or p.remote_saving) return;
    p.remote_saving = true;
    p.failure.clearRetainingCapacity();
    if (a.engine.call("SetRemoteControl", .{ .enabled = on }, .of(App, a, onRemote))) |id| p.remote_call = id;
}

fn onRemote(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.view.devices;
    if (p.remote_call != null and p.remote_call != id) return;
    p.remote_call = null;
    p.remote_saving = false;
    switch (r) {
        .ok => |v| {
            const was_on = p.remote_on;
            p.remote_known = true;
            p.remote_on = if (v == .object) (if (v.object.get("enabled")) |e| e == .bool and e.bool else false) else false;
            if (!was_on and p.remote_on) p.pending_known = false;
        },
        .err => |e| {
            p.remote_known = true;
            fail(a, "{s}", .{e});
        },
        else => {},
    }
    a.redraw();
}

pub fn page(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.devices;
    if (pairing_panel.syncScope(a)) {
        clearPending(p, a.gpa);
        p.pending_known = false;
        p.pending_call = null;
    }
    if (!p.remote_known) loadRemote(a);
    if (!p.pending_known) loadApprovals(a);
    const devices = a.devices.items;
    set.header(c, k, "Devices", if (devices.len > 0) devices.len else null);
    set.subtitle(c, k, subtitle(a.account.scope), false);
    if (p.failure.items.len > 0) {
        if (@import("view_settings_accounts_rows.zig").errorStrip(c, k, p.failure.items, false)) p.failure.clearRetainingCapacity();
    }
    if (p.copied.items.len > 0) {
        if (c.time >= p.copied_until) p.copied.clearRetainingCapacity() else c.frameIn(@floatCast(t_rem: {
            break :t_rem p.copied_until - c.time;
        }));
    }
    const now = a.nowMs();
    deviceList(c, a, k, now);
    // Keep the time-limited code and its controls above the update details.
    pairing_panel.panel(c, a, k);
    approvals(c, a, k);
    const upd = @import("view_updates.zig");
    var summary_buf: [200]u8 = undefined;
    const summary = upd.updateSummary(&summary_buf, a, now);
    if (a.updates.desktop_update) {
        const ucard = set.card(c, k);
        defer ucard.end();
        {
            const r = set.row(c, k, true, false);
            defer r.end();
            set.tile(c, k, .refresh);
            const reserve: f32 = switch (summary.action) {
                .none => 0,
                .check, .view_release, .downloading => 148,
                .update, .restart, .retry => 156,
            };
            set.words(c, k, c.print("CodeGraff v{s}", .{@import("build_info").version}), c.print("{s}", .{summary.line}), reserve);
            switch (summary.action) {
                .none => {},
                .check => if (updateButton(c, k, "check-for-updates", "Check for updates", false, false)) upd.checkForUpdates(a),
                .view_release => |ver| if (updateButton(c, k, "view-app-release", "View release", false, false)) upd.triggerAppUpdate(a, ver),
                .downloading => _ = updateButton(c, k, "app-update-downloading", "Downloading…", false, true),
                .update => |ver| if (updateButton(c, k, "start-app-update", c.print("Update to v{s}", .{ver}), true, false)) upd.triggerAppUpdate(a, ver),
                .restart => |ver| if (updateButton(c, k, "restart-app-update", "Restart to update", true, false)) upd.triggerAppUpdate(a, ver),
                .retry => |ver| if (updateButton(c, k, "retry-app-update", "Try again", true, false)) upd.triggerAppUpdate(a, ver),
            }
        }
        {
            ui.key(c, "automatically_install_updates");
            const enabled = a.updates.app_can_install;
            const r = set.row(c, k, false, !enabled);
            defer r.end();
            if (enabled) {
                _ = r.control();
                _ = kit.focusRing(c, r, k.accent, 2);
            }
            set.tile(c, k, .refresh);
            const windows = a.updates.windowsUI();
            set.words(c, k, if (windows) "Download updates automatically" else "Install updates automatically", if (enabled)
                (if (windows)
                    "CodeGraff checks for updates every hour and downloads them in the background. Choose Restart to update when no chat is running."
                else
                    "CodeGraff checks for updates every hour and installs them in the background. Restart when you're ready; your running chats won't be interrupted. Turning this off doesn't cancel an installation already underway.")
            else
                "This installation still checks hourly; install updates manually.", 40);
            if (set.toggle(c, k, a.settings.get(.automatically_install_updates), enabled) or (enabled and r.clicked())) {
                a.settings.toggle(.automatically_install_updates);
                if (a.settings.get(.automatically_install_updates)) upd.checkForUpdates(a);
                a.redraw();
            }
        }
    } else {
        const r = set.row(c, k, true, false);
        defer r.end();
        set.tile(c, k, .refresh);
        set.words(c, k, c.print("CodeGraff v{s}", .{@import("build_info").version}), c.print("{s}", .{summary.line}), 0);
    }
    {
        ui.key(c, "allow-remote-control");
        const live = a.engine.up();
        const rcard = set.card(c, k);
        defer rcard.end();
        const r = set.row(c, k, true, !live);
        defer r.end();
        if (live) {
            _ = r.control();
            _ = kit.focusRing(c, r, k.accent, 2);
        }
        set.tile(c, k, .@"remote-server");
        set.words(
            c,
            k,
            "Allow remote control",
            "Let your other signed-in devices run commands, terminals and file writes on this computer through the sync relay. Off by default, so a compromised sync server cannot drive this machine unless you turn it on.",
            40,
        );
        if (set.toggle(c, k, p.remote_on, live) or (live and r.clicked())) setRemote(a, !p.remote_on);
    }
}

/// The workspace's devices, one row each.
fn deviceList(c: *ui.Context, a: *App, k: theme.Colors, now: i64) void {
    const p = &a.view.devices;
    const devices = a.devices.items;
    const card = set.card(c, k);
    defer card.end();
    if (devices.len == 0) {
        const e = ui.div(c).row().wFull().px(20).py(40).justifyCenter();
        defer e.end();
        ui.text(c, "No devices registered", set.st(c, 14, .{ .color = k.muted.alpha(0.6) }));
        return;
    }
    for (devices, 0..) |d, ix| {
        ui.key(c, d.id);
        const local = if (a.device_id) |me| std.mem.eql(u8, me, d.id) else false;
        // This one is running the page, so it's online, as the sidebar has it.
        const on = local or online(d.last_seen_ms, now);
        defer updates_panel.panel(c, a, k, d, local, on);
        defer pairing_panel.offerPanel(c, a, k, d);
        const r = set.row(c, k, ix == 0, false);
        defer r.end();
        presenceTile(c, k, platformIcon(d.platform), on);
        const removable = !on and !local;
        const confirming = removable and std.mem.eql(u8, p.confirm_remove.items, d.id);
        const remove: []const u8 = if (confirming) "Remove?" else "Remove";
        const mark: []const u8 = if (a.account.scope == .local) "Local only" else "This device";
        const mark_st: ui.TextStyle = .{ .size = 10.5, .line_height = 10.5 * 1.618, .color = k.muted };
        {
            // The words get what the row's controls leave, and are cut there.
            var trailing = actionW(c, true, "Rename");
            if (local) trailing += 14 + c.text.width(mark, mark_st);
            if (pairing_panel.offers(a, d, on)) trailing += 14 + pairing_panel.offerW(c);
            if (removable) trailing += 14 + actionW(c, false, remove);
            const room = set.wordsWidth(trailing);
            const w = ui.div(c).column().grow().w(0).gap(1);
            defer w.end();
            kit.ellipsisText(c, d.name, set.st(c, 13, .{ .weight = .medium, .color = k.text }), room);
            meta(c, a, k, d, on, now, room);
        }
        if (local) ui.text(c, mark, mark_st);
        pairing_panel.offerButton(c, a, k, d, on);
        if (action(c, k, .pen, "Rename", false)) openRename(a, d);
        // Only offline devices, never this one: the engine refuses an online
        // one, which would vanish until it restarted. A second click removes.
        if (removable) {
            if (action(c, k, null, remove, confirming)) {
                if (confirming) forget(a, d.id) else setTo(a.gpa, &p.confirm_remove, d.id);
            }
        }
    }
}

fn approvals(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.devices;
    // Older engines parked direct requests on a caller-supplied label. A
    // successful local pairing status identifies the enforcing protocol;
    // only that engine's admission gate can produce a direct approval. The
    // separate chat2 command approvals keep their existing controls.
    const direct = p.pairing.supported();
    for (p.pending.items) |item| {
        if (!item.direct or direct) break;
    } else return;
    ui.key(c, "remote-approvals");
    const acard = set.card(c, k);
    defer acard.end();
    var first = true;
    for (p.pending.items) |item| {
        if (item.direct and !direct) continue;
        ui.key(c, item.id);
        const r = set.row(c, k, first, false);
        defer r.end();
        first = false;
        set.tile(c, k, .@"remote-server");
        set.words(c, k, "Approve remote action", item.summary, 168);
        if (item.allow_once and action(c, k, null, "Allow once", false)) resolvePending(a, item.id, true, false);
        if (action(c, k, null, "Always allow", false)) resolvePending(a, item.id, true, true);
        if (action(c, k, null, "Deny", false)) resolvePending(a, item.id, false, false);
    }
}

/// The platform's tile with presence on its corner: a dot ringed in the
/// card's tone, green and glowing online, faint offline.
fn presenceTile(c: *ui.Context, k: theme.Colors, icon: icons.Name, on: bool) void {
    const t = ui.div(c).row().size(36, 36).center().rounded(10).border(k.border).borderW(1).bg(k.ink(0.03));
    defer t.end();
    icons.icon(c, icon, 16, k.muted, 0);
    // GPUI's bottom and right -3 count from inside the tile's border.
    var dot = ui.div(c).absolute().offset(36 - 1 - 9 + 3, 36 - 1 - 9 + 3).size(9, 9).roundedFull().border(k.shell).borderW(2);
    dot = if (on) dot.bg(k.success).shadow(.{ .color = k.success.alpha(0.55), .blur = 6 }) else dot.bg(k.ink(0.22));
    dot.end();
}

/// Whether it's online, or when it last was; its platform, version and id.
/// Quiet, and cut where `room` ends: the id goes first.
fn meta(c: *ui.Context, a: *App, k: theme.Colors, d: workspace.Device, on: bool, now: i64, room: f32) void {
    const gap: f32 = 12;
    const line = ui.div(c).row().gap(gap).itemsCenter();
    defer line.end();
    const st = set.st(c, 12, .{ .color = k.muted.alpha(0.65) });
    var buf: [32]u8 = undefined;
    const parts = [_][]const u8{
        if (on) "Online" else if (d.last_seen_ms == 0) "Never seen" else c.print("Last seen {s}", .{lastSeen(&buf, d.last_seen_ms, now)}),
        platformLabel(d.platform),
        if (d.version) |v| (if (v.len > 0) c.print("v{s}", .{v}) else "") else "",
    };
    var left = room;
    for (parts) |part| {
        if (part.len == 0) continue;
        kit.ellipsisText(c, part, st, left);
        left -= c.text.width(part, st) + gap;
        if (left <= 0) return;
    }
    var idb: [64]u8 = undefined;
    const id = c.print("{s}", .{shortId(&idb, d.id)});
    const id_st: ui.TextStyle = .{ .size = 10.5, .line_height = 12 * 1.618, .mono = true };
    if (c.text.width(id, id_st) > left) return;
    // The id chip: a click copies the whole id, and it says so a moment.
    const p = &a.view.devices;
    const copied = std.mem.eql(u8, p.copied.items, d.id);
    const chip = ui.div(c).row();
    defer chip.end();
    const color = if (copied) k.success_muted.alpha(0.9) else if (chip.hovered()) k.muted else k.muted.alpha(0.5);
    ui.text(c, if (copied) "Copied" else id, .{ .size = 10.5, .line_height = 12 * 1.618, .mono = true, .color = color });
    if (chip.clicked()) {
        c.clipboard.write(c.clipboard.ctx, d.id);
        setTo(a.gpa, &p.copied, d.id);
        p.copied_until = c.time + 1.5;
        c.frameIn(1.5);
    }
}

/// "Rename device": the name in a field, Cancel and Rename.
pub fn dialog(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.devices;
    if (!p.renaming) return;
    const back = dialogs.scrim(c, k);
    defer back.end();
    const card = dialogs.dialog(c, k);
    defer card.end();
    ui.text(c, "Rename device", .{ .size = 15, .line_height = kit.measured(15 * phi), .weight = .semibold, .color = k.text });
    _ = c.leaf(.{ .height = .{ .px = 12 } }, .none, null);
    var submit = false;
    {
        const f = ui.div(c).row().wFull().px(13).py(9).rounded(8).border(k.ink(0.08)).borderW(1).bg(k.ink(0.04));
        defer f.end();
        const at = c.nodes.items.len;
        const r = ui.textField(c, &p.name, .{ .placeholder = "Device name", .width = .fill, .bare = true, .size = 14 });
        if (p.focus_name) {
            c.focus = c.node(@intCast(at)).id;
            c.changed = true;
            p.focus_name = false;
        }
        submit = r.submitted;
    }
    switch (dialogs.buttons(c, k, "Rename", false)) {
        .none => if (submit) submitRename(a),
        .cancel => p.renaming = false,
        .confirm => submitRename(a),
    }
}

/// Primary or ghost button on the top version row (`popover::btn_primary` /
/// `popover::btn_ghost` in `crates/ui/src/settings/devices.rs`).
fn updateButton(c: *ui.Context, k: theme.Colors, key: []const u8, label: []const u8, primary: bool, disabled: bool) bool {
    ui.key(c, key);
    var b = ui.div(c).row().px(12).py(6).itemsCenter().rounded(8);
    b = if (primary)
        b.bg(k.solid).border(k.solid).borderW(1)
    else
        b.border(k.border).borderW(1).bg(k.ink(0.03));
    if (disabled) {
        b = b.opacity(0.6);
    } else if (primary) {
        if (b.hovered()) b = b.opacity(0.9);
    } else {
        b = b.hover(k.hover);
    }
    defer b.end();
    ui.text(c, label, set.st(c, 12, .{
        .weight = .medium,
        .color = if (primary) k.on_solid else k.text,
    }));
    return !disabled and b.clicked();
}

/// `ghost_action` at 70%, full under the pointer; red and full when it
/// asks to be sure.
fn action(c: *ui.Context, k: theme.Colors, icon: ?icons.Name, label: []const u8, asking: bool) bool {
    var b = ui.div(c).row().px(10).py(6).gap(6).itemsCenter().rounded(8).hover(k.ink(0.06));
    const hot = b.hovered();
    b = b.opacity(if (hot or asking) 1 else 0.7);
    defer b.end();
    if (icon) |i| icons.icon(c, i, 14, k.muted, 0);
    ui.text(c, label, set.st(c, 12, .{ .color = if (hot) k.text else if (asking) k.danger else k.muted }));
    return b.clicked();
}

/// What `action` takes across.
fn actionW(c: *ui.Context, icon: bool, label: []const u8) f32 {
    return 20 + (if (icon) @as(f32, 14 + 6) else 0) + c.text.width(label, set.st(c, 12, .{}));
}

const testing = std.testing;

test {
    _ = @import("tests_ui_control_pairing.zig");
}

test "native updater settings describe hourly checks without an inert restart toggle" {
    theme.registerFonts();
    var a: App = .init(std.testing.allocator, std.testing.io, 1);
    defer a.deinit();
    a.settings.set(.restart_to_install_updates, true);
    a.settings.setSection(.devices);
    set.open(&a);
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 780 });
    defer t.deinit();
    t.settle(1);
    const label = if (@import("builtin").os.tag == .windows) "Download updates automatically" else "Install updates automatically";
    try std.testing.expect(!t.hasText("Automatic update checks"));
    try std.testing.expect(t.containsText("checks hourly"));
    try std.testing.expect(t.hasText(label));
    try std.testing.expect(a.settings.get(.automatically_install_updates));
    try std.testing.expect(!t.hasText("Restart automatically to install updates"));
    try std.testing.expect(a.settings.get(.restart_to_install_updates));
    try t.clickText(label);
    t.settle(0.1);
    try std.testing.expect(a.settings.get(.automatically_install_updates)); // Unsupported builds cannot change the default.
    a.updates.app_install_checked = true;
    a.updates.app_can_install = true;
    t.settle(0.1);
    try t.clickText(label);
    t.settle(0.1);
    try std.testing.expect(!a.settings.get(.automatically_install_updates));
    try t.clickText(label);
    t.settle(0.1);
    try std.testing.expect(a.settings.get(.automatically_install_updates));
    try std.testing.expect(!a.updates.app_downloading);
}

test "a parked remote action offers Allow once only where the engine says one approval covers it" {
    theme.registerFonts();
    var a: App = .init(std.testing.allocator, std.testing.io, 1);
    defer a.deinit();
    a.settings.setSection(.devices);
    set.open(&a);
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 780 });
    defer t.deinit();
    // A terminal keystroke from a made-up phone: each keystroke is its own
    // request, so Allow once would cover a single one.
    addPending(&a.view.devices, a.gpa, "pending-terminal", "phone-synthetic", "WriteTerminal from Synthetic Phone", false);
    t.settle(0.1);
    try testing.expect(t.hasText("Approve remote action"));
    try testing.expect(t.hasText("Always allow"));
    try testing.expect(t.hasText("Deny"));
    try testing.expect(!t.hasText("Allow once"));
    addPending(&a.view.devices, a.gpa, "pending-git", "phone-synthetic", "ApplyCheckoutGitAction from Synthetic Phone", true);
    t.settle(0.1);
    try testing.expect(t.hasText("Allow once"));

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"a","allowOnce":false},{"id":"b","allowOnce":true},{"id":"c"}]
    , .{});
    defer parsed.deinit();
    const items = parsed.value.array.items;
    try testing.expect(!allowOnceOf(items[0].object));
    try testing.expect(allowOnceOf(items[1].object));
    try testing.expect(allowOnceOf(items[2].object));
}

test "Windows updater settings offer restart only after staging" {
    theme.registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.settings.setSection(.devices);
    set.open(&a);
    a.updates.test_windows_ui = true;
    a.updates.app_install_checked = true;
    const version = "99.0.1";
    @memcpy(a.release.latest[0..version.len], version);
    a.release.latest_len = version.len;
    a.release.succeeded = true;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 780 });
    defer t.deinit();
    t.settle(1);
    try testing.expect(t.hasText("CodeGraff v99.0.1 is available. Download it from GitHub to update this copy."));
    try testing.expect(!t.hasText("Restart to update"));
    try snapshotPortableSettings(&a, &t);
    try testing.expect(t.hasText("View release"));
    try testing.expect(!t.hasText("Check for updates"));
    try t.clickText("View release");
    t.settle(0.1);
    try testing.expect(a.updates.test_viewed_release);
    try testing.expect(!a.updates.app_downloading);
    try snapshotUpdaterSettings(&t, "windows-update-before.png");

    a.updates.app_can_install = true;
    t.settle(0.1);
    try testing.expect(t.hasText("Update to v99.0.1"));
    try testing.expect(!t.hasText("View release"));
    try testing.expect(!t.hasText("Restart to update"));
    a.updates.setAppInstalled(version);
    t.settle(0.1);
    try testing.expect(t.hasText("CodeGraff v99.0.1 is ready. Restart to update."));
    try testing.expect(t.hasText("Restart to update"));
    try snapshotUpdaterSettings(&t, "windows-update-after.png");
}

fn snapshotPortableSettings(a: *App, t: *ui.Tester) !void {
    if (std.c.getenv("NANO_SNAP_DIR") == null) return;
    const old_dark = a.dark;
    defer a.dark = old_dark;
    for ([_]bool{ false, true }) |dark| {
        a.dark = dark;
        for ([_]bool{ false, true }) |full| {
            a.view.full_screen = full;
            t.settle(0.2);
            var buf: [80]u8 = undefined;
            try snapshotUpdaterSettings(t, try std.fmt.bufPrint(&buf, "portable-settings-{s}-{s}.png", .{ if (dark) "dark" else "light", if (full) "fullscreen" else "window" }));
        }
    }
    a.view.full_screen = false;
    t.settle(0.2);
}

fn snapshotUpdaterSettings(t: *ui.Tester, name: []const u8) !void {
    const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
    var buf: [1024]u8 = undefined;
    try t.screenshot(try std.fmt.bufPrint(&buf, "{s}/{s}", .{ std.mem.span(dir), name }));
}

test "presence, last seen, the subtitle and the id chip as the GPUI app's" {
    try testing.expect(online(1_000_000, 1_000_000 + 70_000));
    try testing.expect(!online(1_000_000, 1_000_000 + 71_000));
    try testing.expect(!online(0, 5));
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("never seen", lastSeen(&buf, 0, 1));
    try testing.expectEqualStrings("just now", lastSeen(&buf, 1000, 30_000));
    try testing.expectEqualStrings("5m ago", lastSeen(&buf, 0 + 1, 5 * 60_000 + 1));
    try testing.expectEqualStrings("2d ago", lastSeen(&buf, 1, 2 * 86_400_000 + 1));
    try testing.expectEqualStrings("Manage device details stored in this local workspace.", subtitle(.local));
    try testing.expectEqualStrings("macOS", platformLabel("darwin"));
    try testing.expectEqualStrings("plan9", platformLabel("plan9"));
    try testing.expectEqualStrings("abcdefgh…wxyz", shortId(&buf, "abcdefgh12345678wxyz"));
    try testing.expectEqualStrings("short", shortId(&buf, "short"));
}

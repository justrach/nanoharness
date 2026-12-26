//! Settings → Devices: enrollment on the local host, not remote action consent.
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const set = @import("view_settings.zig");
const rows = @import("view_settings_accounts_rows.zig");
const rpc = @import("rpc.zig");
const App = @import("app.zig").App;
const Device = @import("workspace.zig").Device;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const same = std.mem.eql;

const Key = struct { device_id: []const u8, public_key: []const u8 };
const Candidate = struct { key: Key, code: []const u8 };
const waiting_poll_s = 0.15;
const comparison_poll_s = 1.0;

const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    pairing_id: ?[]const u8,
    candidate: ?Candidate,
    paired: []const Key,

    fn parse(gpa: Allocator, value: Value) !Snapshot {
        var arena = std.heap.ArenaAllocator.init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        if (value != .object) return error.BadSnapshot;
        const id = value.object.get("pairingId") orelse return error.BadSnapshot;
        const pairing_id = switch (id) {
            .null => null,
            .string => if (id.string.len > 0) try a.dupe(u8, id.string) else return error.BadSnapshot,
            else => return error.BadSnapshot,
        };
        const raw = value.object.get("candidate") orelse return error.BadSnapshot;
        const candidate: ?Candidate = switch (raw) {
            .null => null,
            .object => blk: {
                if (pairing_id == null) return error.BadSnapshot;
                break :blk .{ .key = try readKey(a, raw), .code = try a.dupe(u8, try readCode(raw)) };
            },
            else => return error.BadSnapshot,
        };
        const list = value.object.get("pairedDevices") orelse return error.BadSnapshot;
        if (list != .array) return error.BadSnapshot;
        const paired = try a.alloc(Key, list.array.items.len);
        for (paired, list.array.items) |*dest, item| dest.* = try readKey(a, item);
        return .{ .arena = arena, .pairing_id = pairing_id, .candidate = candidate, .paired = paired };
    }
};

fn text(value: Value, field: []const u8) ![]const u8 {
    const v = if (value == .object) value.object.get(field) orelse return error.BadSnapshot else return error.BadSnapshot;
    if (v != .string or v.string.len == 0) return error.BadSnapshot;
    return v.string;
}

fn readKey(a: Allocator, value: Value) !Key {
    return .{ .device_id = try a.dupe(u8, try text(value, "deviceId")), .public_key = try a.dupe(u8, try text(value, "publicKey")) };
}

fn readCode(value: Value) ![]const u8 {
    const code = try text(value, "code");
    if (code.len != 14) return error.BadSnapshot;
    for (code, 0..) |b, i| {
        if (i == 4 or i == 9) {
            if (b != '-') return error.BadSnapshot;
        } else if (!(b >= '0' and b <= '9' or b >= 'a' and b <= 'f')) return error.BadSnapshot;
    }
    return code;
}

const Op = enum {
    status,
    begin,
    confirm,
    cancel,
    revoke,
    offer,

    fn method(op: Op) []const u8 {
        return switch (op) {
            .status => "GetControlPairing",
            .begin => "BeginControlPairing",
            .confirm => "ConfirmControlPairing",
            .cancel => "CancelControlPairing",
            .revoke => "RevokeControlPairing",
            .offer => "OfferControlPairingToPeer",
        };
    }

    fn progress(op: Op) []const u8 {
        return switch (op) {
            .status => "Checking pairing status…",
            .begin => "Starting pairing…",
            .confirm => "Confirming pairing…",
            .cancel => "Cancelling pairing…",
            .revoke => "Removing paired key…",
            .offer => "Sending pairing offer…",
        };
    }

    fn failure(op: Op) []const u8 {
        return switch (op) {
            .status => "Couldn't check pairing status",
            .begin => "Couldn't start pairing",
            .confirm => "Couldn't confirm pairing",
            .cancel => "Couldn't cancel pairing",
            .revoke => "Couldn't remove paired key",
            .offer => "Couldn't send pairing offer",
        };
    }
};

const Request = struct { op: Op, id: ?u64 = null, deadline: f64 };

pub const State = struct {
    generation: ?u64 = null,
    account_id: []const u8 = &.{},
    support: enum { unknown, supported, unsupported } = .unknown,
    snapshot: ?Snapshot = null,
    request: ?Request = null,
    needs_status: bool = true,
    fresh: bool = false,
    poll_at: f64 = 0,
    qr: @import("pairing_qr.zig").Symbol = .{},
    ended: bool = false,
    /// An index into this exact snapshot; never carried to a replacement.
    confirming_revoke: ?usize = null,
    status_error: std.ArrayList(u8) = .empty,
    action_error: std.ArrayList(u8) = .empty,
    offer_supported: bool = true,
    offer_target: ?[]const u8 = null,
    offer_code: ?[]const u8 = null,
    offer_error: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: Allocator) void {
        s.clearOffer(gpa);
        if (s.snapshot) |*old| old.arena.deinit();
        s.status_error.deinit(gpa);
        s.action_error.deinit(gpa);
        s.offer_error.deinit(gpa);
        gpa.free(s.account_id);
    }

    fn clearOffer(s: *State, gpa: Allocator) void {
        if (s.offer_target) |target| gpa.free(target);
        if (s.offer_code) |code| gpa.free(code);
        s.offer_target = null;
        s.offer_code = null;
        s.offer_error.clearRetainingCapacity();
    }

    pub fn review(s: *State) void {
        if (s.support == .unsupported) return;
        s.needs_status = true;
        s.fresh = false;
        s.confirming_revoke = null;
    }

    pub fn supported(s: *const State) bool {
        return s.support == .supported;
    }

    fn pairingId(s: *const State) ?[]const u8 {
        return if (s.snapshot) |snapshot| snapshot.pairing_id else null;
    }

    fn mutation(s: *const State) ?Op {
        const r = s.request orelse return null;
        return if (r.op != .status) r.op else null;
    }
};

fn state(a: *App) *State {
    return &a.view.devices.pairing;
}

/// An IPC reconnect or account change invalidates what the view can act on,
/// even if Devices was closed at the time. The engine still checks scope.
pub fn syncScope(a: *App) bool {
    const s = state(a);
    const generation = if (a.engine.up()) a.engine_start.connection_generation else null;
    const account_id = if (a.account.user) |u| u.id else "";
    if (s.generation == generation and same(u8, s.account_id, account_id)) return false;
    const interrupted = s.pairingId() != null or s.mutation() != null or s.offer_target != null;
    const account_changed = !same(u8, s.account_id, account_id);
    const id = a.gpa.dupe(u8, account_id) catch &.{};
    s.deinit(a.gpa);
    s.* = .{ .generation = generation, .account_id = id };
    if (interrupted and !account_changed) s.action_error.appendSlice(a.gpa, "Connection changed. Check the pairing status before continuing.") catch {};
    return true;
}

fn send(a: *App, op: Op, params: anytype) void {
    const s = state(a);
    if (!a.engine.up() or s.mutation() != null or (op == .status and s.request != null)) return;
    if (op != .status and op != .offer) {
        s.action_error.clearRetainingCapacity();
        s.fresh = false;
        s.confirming_revoke = null;
    }
    // A mutation supersedes a Get already in flight. Its late reply must not
    // bring back a cancelled invitation or present an old candidate as new.
    s.request = .{ .op = op, .deadline = a.now + (if (op == .offer) @as(f64, 20) else 8) };
    const call = a.engine.call(op.method(), params, .of(App, a, onReply));
    if (s.request) |*pending| {
        // The IPC client can report a send failure inline.
        if (call) |id| pending.id = id else onReply(a, 0, .{ .err = "Could not send to the local engine." });
    }
    a.redraw();
}

fn onReply(a: *App, id: u64, reply: rpc.Reply) void {
    const s = state(a);
    const req = s.request orelse return;
    if (req.id) |expected| if (id != expected) return;
    if (reply == .item) return;
    s.request = null;
    if (reply == .err) {
        failed(a, req.op, reply.err);
    } else if (reply != .ok) {
        failed(a, req.op, "Unexpected reply from the local engine.");
    } else switch (req.op) {
        .status, .begin => acceptSnapshot(a, req.op, reply.ok) catch failed(a, req.op, "Unexpected pairing status from the local engine."),
        .offer => {
            const code = readCode(reply.ok) catch {
                failed(a, .offer, "Unexpected code from the local engine.");
                return;
            };
            s.offer_code = a.gpa.dupe(u8, code) catch {
                failed(a, .offer, "Could not display the pairing code.");
                return;
            };
        },
        .confirm, .cancel, .revoke => {
            // These replies are acknowledgments; only Get states which keys
            // were paired. Do not report pairing or any permission on ack.
            if (req.op != .revoke) if (s.snapshot) |*snapshot| {
                snapshot.pairing_id = null;
                snapshot.candidate = null;
            };
            s.review();
            if (req.op != .cancel) a.view.devices.pending_known = false;
        },
    }
    a.redraw();
}

fn acceptSnapshot(a: *App, op: Op, value: Value) !void {
    const s = state(a);
    var next = try Snapshot.parse(a.gpa, value);
    errdefer next.arena.deinit();
    if (op == .begin and next.pairing_id == null) return error.BadSnapshot;
    if (next.pairing_id != null) {
        s.ended = false;
    } else if (s.pairingId() != null) {
        s.ended = true;
    }
    if (s.snapshot) |*old| old.arena.deinit();
    s.snapshot = next;
    s.support = .supported;
    s.confirming_revoke = null;
    s.status_error.clearRetainingCapacity();
    s.fresh = !s.needs_status;
    // Only a visible invitation waiting for a phone needs a quick local
    // refresh. Keep the normal expiry check while comparing, and idle at rest.
    const waiting = next.pairing_id != null and next.candidate == null;
    if (!waiting) s.qr = .{};
    s.poll_at = a.now + (if (waiting) @as(f64, waiting_poll_s) else comparison_poll_s);
}

fn failed(a: *App, op: Op, why: []const u8) void {
    const s = state(a);
    const unknown = "unknown method: ";
    const missing = std.mem.startsWith(u8, why, unknown) and same(u8, why[unknown.len..], op.method());
    const message = switch (op) {
        .status => blk: {
            s.fresh = false;
            if (missing) {
                s.support = .unsupported;
                a.redraw();
                return;
            }
            break :blk &s.status_error;
        },
        .offer => blk: {
            if (missing) s.offer_supported = false;
            break :blk &s.offer_error;
        },
        else => blk: {
            // Even if an acknowledgment was lost, only refresh; never
            // repeat the mutation automatically or leave its old code live.
            s.review();
            break :blk &s.action_error;
        },
    };
    message.clearRetainingCapacity();
    message.print(a.gpa, "{s}: {s}", .{ op.failure(), why }) catch {};
    a.redraw();
}

fn tick(c: *ui.Context, a: *App) void {
    const s = state(a);
    if (!a.engine.up() or s.support == .unsupported) return;
    if (s.request) |pending| {
        if (a.now < pending.deadline) {
            c.frameIn(@floatCast(pending.deadline - a.now));
            return;
        }
        onReply(a, pending.id orelse 0, .{ .err = "The local engine did not reply in time." });
    }
    if (s.needs_status) {
        s.needs_status = false;
        send(a, .status, rpc.empty);
    } else if (s.fresh and s.pairingId() != null) {
        if (a.now >= s.poll_at) send(a, .status, rpc.empty) else c.frameIn(@floatCast(s.poll_at - a.now));
    }
    if (s.request) |pending| c.frameIn(@floatCast(pending.deadline - a.now));
}

fn word(c: *ui.Context, k: theme.Colors, label: []const u8, solid: bool, dim: bool) bool {
    ui.key(c, label);
    return rows.word(c, k, label, label, solid, dim);
}

fn note(c: *ui.Context, k: theme.Colors, message: []const u8) void {
    detail(c, k.muted, message);
}

fn detail(c: *ui.Context, color: ui.Color, message: []const u8) void {
    const w = ui.div(c).column().w(@max(80, rows.rowInner()));
    defer w.end();
    ui.text(c, message, set.st(c, 12, .{ .wrap = true, .color = color }));
}

fn codeText(c: *ui.Context, k: theme.Colors, code: []const u8) void {
    ui.text(c, c.print("{s}", .{code}), set.st(c, 25, .{ .mono = true, .weight = .semibold, .color = k.text }));
}

/// Key the press by the same tuple the host will check. An input event on a
/// previous frame's button cannot confirm a newly polled candidate.
fn comparisonKey(c: *ui.Context, pairing_id: []const u8, candidate: Candidate) []const u8 {
    const k = candidate.key;
    return c.print("confirm-{d}:{s}{d}:{s}{d}:{s}{s}", .{
        pairing_id.len, pairing_id, k.device_id.len, k.device_id, k.public_key.len, k.public_key, candidate.code,
    });
}

pub fn panel(c: *ui.Context, a: *App, k: theme.Colors) void {
    const s = state(a);
    tick(c, a);
    if (s.support == .unsupported or (!s.supported() and s.status_error.items.len == 0 and s.action_error.items.len == 0)) return;
    const pairing_id = s.pairingId();
    const op = s.mutation();
    const candidate = if (s.fresh and op == null and s.snapshot != null) s.snapshot.?.candidate else null;
    ui.key(c, "direct-control-pairing");
    const card = set.card(c, k);
    defer card.end();
    {
        const row = set.row(c, k, true, false);
        defer row.end();
        set.tile(c, k, .smartphone);
        const can_pair = a.account.scope != .local;
        const begin = pairing_id == null and s.supported() and op != .begin and can_pair;
        set.words(c, k, "Device pairing", if (can_pair)
            "Pairing verifies which device can ask for remote-control permission. It doesn't grant permission."
        else
            "Sign in to your workspace to pair devices.", if (begin) rows.wordW(c, "Pair a device", true) else 0);
        if (begin and word(c, k, "Pair a device", true, !s.fresh or op != null)) send(a, .begin, rpc.empty);
    }
    if (pairing_id != null or op != null and op != .offer or s.ended or s.status_error.items.len != 0 or s.action_error.items.len != 0) {
        rows.line(c, k);
        const body = ui.div(c).column().wFull().px(20).py(12).gap(5);
        defer body.end();
        if (op) |pending| {
            if (pending != .offer) set.fieldLabel(c, k, pending.progress());
        } else if (!s.fresh and s.request != null) {
            set.fieldLabel(c, k, Op.status.progress());
        } else if (s.fresh) {
            if (candidate) |offer| {
                set.fieldLabel(c, k, "Compare the pairing code");
                codeText(c, k, offer.code);
                note(c, k, c.print("Device ID: {s}", .{offer.key.device_id}));
                note(c, k, "Confirm only if your phone or other device shows the same code. If it doesn't match, cancel pairing.");
            } else if (pairing_id) |id| {
                invitation(c, a, k, id);
            } else if (s.ended) {
                note(c, k, "The pairing invitation expired or ended. Choose Pair a device to start again.");
            }
        }
        if (s.action_error.items.len > 0) detail(c, k.danger_muted, c.print("{s}", .{s.action_error.items}));
        if (s.status_error.items.len > 0) detail(c, k.danger_muted, c.print("{s}", .{s.status_error.items}));
        if (op == null) {
            const actions = ui.div(c).row().gap(8).itemsCenter();
            defer actions.end();
            if (s.status_error.items.len > 0 and word(c, k, "Retry pairing status", false, s.request != null)) s.review();
            if (pairing_id) |id| {
                ui.key(c, c.print("cancel-invite-{s}", .{id}));
                if (rows.word(c, k, "Cancel pairing", "Cancel pairing", false, false)) send(a, .cancel, .{ .pairingId = id });
                if (candidate) |offer| {
                    ui.key(c, comparisonKey(c, id, offer));
                    if (rows.word(c, k, "Confirm matching code", "Confirm matching code", true, false)) send(a, .confirm, .{
                        .pairingId = id,
                        .deviceId = offer.key.device_id,
                        .publicKey = offer.key.public_key,
                        .code = offer.code,
                    });
                }
            }
        }
    }
    if (s.snapshot) |snapshot| if (snapshot.paired.len != 0) pairedKeys(c, a, k, snapshot.paired);
}

fn pairedKeys(c: *ui.Context, a: *App, k: theme.Colors, paired: []const Key) void {
    const s = state(a);
    rows.line(c, k);
    const body = ui.div(c).column().wFull().px(20).py(12).gap(8);
    defer body.end();
    set.fieldLabel(c, k, "Paired keys");
    for (paired, 0..) |key, i| {
        ui.key(c, c.print("paired-key-{d}:{s}{s}", .{ key.device_id.len, key.device_id, key.public_key }));
        const p = ui.div(c).column().wFull().gap(2);
        defer p.end();
        note(c, k, c.print("Device ID: {s}", .{key.device_id}));
        note(c, k, c.print("Public key: {s}", .{key.public_key}));
        const dim = !s.fresh or s.mutation() != null or s.pairingId() != null;
        if (s.confirming_revoke == i and !dim) {
            note(c, k, "Remove this key and any direct-control permission it has on this computer?");
            const buttons = ui.div(c).row().gap(8).itemsCenter();
            defer buttons.end();
            if (word(c, k, "Keep pairing", false, false)) s.confirming_revoke = null;
            if (word(c, k, "Remove paired key", true, false)) send(a, .revoke, .{ .deviceId = key.device_id, .publicKey = key.public_key });
        } else {
            if (word(c, k, "Remove pairing", false, dim)) s.confirming_revoke = i;
        }
    }
}

const offer_label = "Send pairing offer";

/// Whether `d`'s row has "Send pairing offer": another computer, and online,
/// since an offer can't reach one that isn't.
pub fn offers(a: *App, d: Device, on: bool) bool {
    const s = state(a);
    const local = a.device_id orelse return false;
    if (!on or same(u8, d.id, local) or a.account.scope == .local or !s.supported() or !s.offer_supported) return false;
    const desktop = same(u8, d.platform, "darwin") or same(u8, d.platform, "macos") or same(u8, d.platform, "windows") or same(u8, d.platform, "linux");
    if (!desktop) return false;
    if (s.offer_target) |target| if (same(u8, d.id, target)) return false;
    return true;
}

/// What `offerButton` takes across.
pub fn offerW(c: *ui.Context) f32 {
    return rows.wordW(c, offer_label, false);
}

/// The opposite direction: offer this computer's key to the selected host.
/// The destination owns confirmation; this view only presents its code.
pub fn offerButton(c: *ui.Context, a: *App, k: theme.Colors, d: Device, on: bool) void {
    if (!offers(a, d, on)) return;
    const s = state(a);
    ui.key(c, "send-device-pairing-offer");
    if (rows.word(c, k, offer_label, c.print("Send pairing offer to {s}", .{d.name}), false, !s.fresh or s.mutation() != null)) {
        const target = a.gpa.dupe(u8, d.id) catch return;
        s.clearOffer(a.gpa);
        s.offer_target = target;
        send(a, .offer, .{ .targetDeviceId = target });
    }
}

pub fn offerPanel(c: *ui.Context, a: *App, k: theme.Colors, d: Device) void {
    const s = state(a);
    if (!same(u8, d.id, s.offer_target orelse return)) return;
    const body = ui.div(c).column().wFull().px(20).pb(14).gap(5);
    defer body.end();
    if (s.mutation() == .offer) {
        set.fieldLabel(c, k, Op.offer.progress());
    } else if (s.offer_code) |code| {
        set.fieldLabel(c, k, c.print("Compare on {s}", .{d.name}));
        codeText(c, k, code);
        note(c, k, "Confirm on the other computer only if its open pairing invitation shows the same code.");
    } else if (s.offer_error.items.len != 0) {
        detail(c, k.danger_muted, c.print("{s}", .{s.offer_error.items}));
        if (s.offer_supported) note(c, k, "To try again, check that the other computer is online and its pairing invitation is open.");
    }
    if (s.mutation() != .offer and word(c, k, "Close pairing offer", false, false)) s.clearOffer(a.gpa);
}

/// The phone resolves the host in its own workspace and verifies the
/// invitation against a fresh challenge. No credentials or addresses here.
pub fn pairingLink(buf: []u8, host: []const u8, invite: []const u8) ?[]const u8 {
    for ([_][]const u8{ host, invite }) |id| {
        if (id.len == 0 or id.len > 64) return null;
        for (id) |b| if (!std.ascii.isAlphanumeric(b) and b != '-' and b != '_') return null;
    }
    return std.fmt.bufPrint(buf, "harness://pair?host={s}&invite={s}", .{ host, invite }) catch null;
}

fn invitation(c: *ui.Context, a: *App, k: theme.Colors, id: []const u8) void {
    const qr = &state(a).qr;
    var buf: [160]u8 = undefined;
    const link = pairingLink(&buf, a.device_id orelse "", id);
    const width = rows.rowInner();
    const stacked = width < 440;
    const layout = if (stacked) ui.div(c).column().gap(12) else ui.div(c).row().itemsCenter().gap(18);
    defer layout.end();
    const show = a.account.scope != .local and link != null and qr.prepare(link.?);
    const size = if (show) qr.draw(c) else 0;
    const copy = ui.div(c).column().gap(6).w(@max(80, width - (if (show and !stacked) size + 18 else 0)));
    defer copy.end();
    const hint = set.st(c, 12, .{ .wrap = true, .color = k.muted });
    set.fieldLabel(c, k, "Waiting for your device…");
    if (show) {
        ui.text(c, "Scan with your iPhone camera, then tap Send pairing offer. Compare the codes on both devices.", hint);
        ui.key(c, c.print("copy-{s}", .{link.?}));
        const copied = qr.copied_until > a.now;
        if (rows.word(c, k, if (copied) "Copied" else "Copy pairing link", "Copy pairing link", true, false)) {
            c.clipboard.write(c.clipboard.ctx, link.?);
            qr.copied_until = a.now + 2;
        }
        ui.text(c, "Or open Settings → Devices → Pair a device on your phone and paste the link or select this computer.", hint);
    } else {
        ui.text(c, "On your phone, open Settings → Devices → Pair a device, select this computer and tap Send pairing offer.", hint);
    }
    ui.text(c, "On another computer, choose Send pairing offer in Settings → Devices.", hint);
}

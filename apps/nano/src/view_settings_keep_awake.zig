//! The selected engine owns both the preference and the Mac's idle sleep
//! assertion. Another client can change it between visits to Settings.
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const rpc = @import("rpc.zig");
const App = @import("app.zig").App;

const label = @import("settings_catalog.zig").keep_awake_label;
const caption = "Works on battery power, even with the display off. Closing the lid can still put the Mac to sleep.";
const sending = std.math.maxInt(u64);

pub const State = struct {
    generation: ?u64 = null,
    call: ?u64 = null,
    enabled: ?bool = null,
    failure: std.ArrayList(u8) = .empty,

    pub fn reset(s: *State, gpa: std.mem.Allocator) void {
        s.failure.deinit(gpa);
        s.* = .{};
    }
};

/// Unknown values must never be presented as a switch that's off.
fn setting(v: std.json.Value) !?bool {
    if (v != .object) return error.InvalidReply;
    const supported = v.object.get("supported") orelse return error.InvalidReply;
    const enabled = v.object.get("enabled") orelse return error.InvalidReply;
    if (supported != .bool or enabled != .bool) return error.InvalidReply;
    return if (supported.bool) enabled.bool else null;
}

fn request(a: *App, save: ?bool) void {
    const p = &a.view.agents;
    const s = &p.awake;
    if (s.call != null) return;
    s.failure.clearRetainingCapacity();
    s.generation = a.engine_start.connection_generation;
    if (save == null) s.enabled = null;
    // A failed send can call back synchronously, before call returns its id.
    s.call = sending;
    const handler = rpc.Handler.of(App, a, onReply);
    const id = if (save) |on|
        a.engine.call("SetKeepAwake", .{ .targetDeviceId = p.target, .enabled = on }, handler)
    else
        a.engine.call("GetKeepAwake", .{ .targetDeviceId = p.target }, handler);
    if (s.call == sending) {
        s.call = id;
        if (id == null) failed(a, "The request could not be sent.");
    }
}

fn onReply(a: *App, id: u64, r: rpc.Reply) void {
    const s = &a.view.agents.awake;
    if (s.call != id and s.call != sending) return;
    s.call = null;
    defer a.redraw();
    switch (r) {
        .ok => |v| s.enabled = setting(v) catch return failed(a, "Unexpected reply from the computer."),
        .err => |why| {
            // Older engines don't expose this setting.
            if (s.enabled == null and std.mem.startsWith(u8, why, "unknown method")) return;
            failed(a, why);
        },
        else => failed(a, "Unexpected reply from the computer."),
    }
}

fn failed(a: *App, why: []const u8) void {
    const s = &a.view.agents.awake;
    const verb = if (s.enabled == null) "load" else "save";
    s.failure.print(a.gpa, "Couldn’t {s} the keep-awake setting. {s}", .{ verb, why }) catch {};
}

pub fn card(c: *ui.Context, a: *App, k: theme.Colors) void {
    const s = &a.view.agents.awake;
    const live = a.engine.up();
    if (live and s.generation != a.engine_start.connection_generation) request(a, null);
    // Search can name this row before we know which settings the host supports.
    if (s.enabled == null and s.failure.items.len == 0) {
        if (s.call != null or !std.mem.eql(u8, a.view.settings_reveal orelse "", label)) return;
        const cd = set.card(c, k);
        defer cd.end();
        const note = ui.div(c).column().wFull().px(20).py(12).gap(1);
        defer note.end();
        ui.text(c, label, set.st(c, 13, .{ .wrap = true, .weight = .medium, .color = k.text }));
        const why = if (live) "Keep awake is unavailable on this computer. Select a supported Mac." else "Connect to this computer to check the setting.";
        ui.text(c, why, set.st(c, 12, .{ .wrap = true, .color = k.muted }));
        return;
    }

    const cd = set.card(c, k);
    defer cd.end();
    if (s.enabled) |on| {
        const usable = live and s.call == null;
        ui.key(c, "keep-awake");
        var row = set.row(c, k, true, !usable);
        if (usable) row = row.control();
        defer row.end();
        const activate = @import("control_behavior.zig").activate(c, row, k, label, usable, on);
        // Leave both lines room to wrap next to the 40-point switch. Drop
        // the decorative tile when the pane gets narrower than the sidebar.
        const tile = set.inner_w >= 280;
        if (tile) set.tile(c, k, .moon);
        {
            const tile_w: f32 = if (tile) 36 + 14 else 0;
            const width = set.inner_w - 2 - 2 * 20 - tile_w - 14 - 40;
            const text = ui.div(c).column().w(@max(80, width)).gap(1);
            defer text.end();
            ui.text(c, label, set.st(c, 13, .{ .wrap = true, .weight = .medium, .color = k.text }));
            ui.text(c, caption, set.st(c, 12, .{ .wrap = true, .color = k.metadata(0.65) }));
        }
        if (set.toggle(c, k, on, usable) or activate) request(a, !on);
    }
    if (s.failure.items.len > 0) {
        const note = ui.div(c).column().wFull().px(20).py(12).gap(6);
        defer note.end();
        ui.text(c, s.failure.items, set.st(c, 12, .{ .wrap = true, .color = k.danger_muted }));
        if (live and s.enabled == null and kit.actionButton(c, k, "Retry loading", .{
            .name = "Retry loading keep awake",
            .key = "keep-awake-retry",
        })) request(a, null);
    }
}

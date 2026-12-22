//! A one-shot turn on an existing remote chat. The draft itself is the
//! review state: switching tabs cannot carry an approval to another chat.
const std = @import("std");
const App = @import("app.zig").App;
const trimLeadingSpace = @import("completion_rules.zig").trimLeadingSpace;

pub fn task(text: []const u8) ?[]const u8 {
    const raw = trimLeadingSpace(text);
    for ([_][]const u8{ "/overnight", "/harness:overnight" }) |command| {
        if (!std.mem.startsWith(u8, raw, command)) continue;
        const tail = raw[command.len..];
        const body = trimLeadingSpace(tail);
        return if (tail.len == 0 or body.len < tail.len) body else null;
    }
    return null;
}

pub const Review = union(enum) {
    blocked: []const u8,
    ready: struct { chat: []const u8, device: []const u8, name: []const u8 },
};

/// Use the chat's host, never the current project, draft fallback or first
/// online computer. Check again at submission, not only when drawing.
pub fn review(a: *const App, body: []const u8) Review {
    if (body.len == 0) return .{ .blocked = "Enter a task after /overnight." };
    const id = a.selected orelse return .{ .blocked = "Open an existing chat on a remote computer first." };
    const unavailable: Review = .{ .blocked = "This chat’s computer is not connected. Check Devices and try again." };
    const chat = a.findChat(id) orelse return unavailable;
    const local = a.device_id orelse return unavailable;
    const host = chat.device_id orelse return unavailable;
    if (local.len == 0 or host.len == 0 or chat.archived) return unavailable;
    if (std.mem.eql(u8, host, local)) return .{ .blocked = "Open a chat on a remote computer to work overnight." };
    if (a.engine.state != .connected) return .{ .blocked = "The engine is not connected. Wait for it to reconnect." };
    const status = a.selectedStatus();
    if (a.queue_edit != null or a.wizard != null or status == .working or status == .awaiting_input or a.queue.items.len != 0 or a.optimistic.isStopping(id))
        return .{ .blocked = "This chat is busy. Wait for it to finish before starting overnight." };
    if (@import("app_agent.zig").chatSendBlocked(a)) return .{ .blocked = "Choose an available model before starting overnight." };
    if (!@import("app_attachments.zig").ready(a)) return .{ .blocked = "Finish or remove pending attachments first." };
    for (a.devices.items) |d| {
        if (!std.mem.eql(u8, d.id, host)) continue;
        if (d.name.len == 0 or std.ascii.eqlIgnoreCase(d.platform, "ios")) return unavailable;
        if (!@import("view_settings_devices.zig").online(d.last_seen_ms, a.nowMs()))
            return .{ .blocked = "The remote computer is offline. Reconnect it and try again." };
        return .{ .ready = .{ .chat = id, .device = host, .name = d.name } };
    }
    return unavailable;
}

pub fn prompt(allocator: std.mem.Allocator, body: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator,
        \\Work on this task now, within the current permissions:
        \\{s}
        \\
        \\When finished or blocked, leave a morning summary in this chat: what changed, checks run, and anything that needs my attention. Do not bypass approvals.
    , .{body});
}

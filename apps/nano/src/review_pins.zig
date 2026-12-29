//! Session shortcuts outlive a panel tab. Only the destination is retained:
//! every visit uses the original chat's current checkout and native GitHub view.
const std = @import("std");
const App = @import("app.zig").App;
const flow = @import("app_github_repository.zig");
const links = @import("github_link.zig");

pub const Pin = struct {
    chat: []const u8,
    owner: []const u8,
    repo: []const u8,
    number: u64,
    section: links.Section,
    // A single copy for a saved pin. The current panel lends its strings.
    storage: []u8 = &.{},

    fn same(x: Pin, y: Pin) bool {
        return x.number == y.number and std.mem.eql(u8, x.chat, y.chat) and
            std.ascii.eqlIgnoreCase(x.owner, y.owner) and std.ascii.eqlIgnoreCase(x.repo, y.repo);
    }
};

pub fn list(a: *const App) []const Pin {
    return a.panels.review_pins.items;
}

pub fn current(a: *const App) ?Pin {
    const s = &a.panels.github_repository;
    if (!s.open or s.selected_kind != .pull or s.kind == .pulls or s.kind == .issues) return null;
    const chat = s.owner orelse return null;
    const number = s.number orelse return null;
    const repo = s.repository() orelse return null;
    if (number == 0 or number > std.math.maxInt(i64) or a.findChat(chat) == null) return null;
    return .{
        .chat = chat,
        .owner = repo.owner,
        .repo = repo.name,
        .number = number,
        .section = switch (s.kind) {
            .files => .code,
            .activity => .activity,
            else => .summary,
        },
    };
}

pub fn active(a: *const App, pin: Pin) bool {
    return a.panels.host_open and flow.surface(a) and pin.same(current(a) orelse return false);
}

fn index(a: *const App, pin: Pin) ?usize {
    for (list(a), 0..) |existing, i| if (existing.same(pin)) return i;
    return null;
}

pub fn pinned(a: *const App, pin: Pin) bool {
    return index(a, pin) != null;
}

pub fn toggle(a: *App, pin: Pin) void {
    const pins = &a.panels.review_pins;
    if (index(a, pin)) |i| {
        // The sidebar may still be using the title during this paint.
        a.retireSlice(pins.orderedRemove(i).storage);
    } else {
        pins.ensureUnusedCapacity(a.gpa, 1) catch return a.setNotice("Not enough memory to pin this review.");
        const data = std.mem.concat(a.gpa, u8, &.{ pin.chat, pin.owner, pin.repo }) catch return a.setNotice("Not enough memory to pin this review.");
        const split = pin.chat.len + pin.owner.len;
        pins.appendAssumeCapacity(.{
            .chat = data[0..pin.chat.len],
            .owner = data[pin.chat.len..split],
            .repo = data[split..],
            .number = pin.number,
            .section = pin.section,
            .storage = data,
        });
    }
    a.redraw();
}

pub fn open(a: *App, pin: Pin) void {
    if (a.findChat(pin.chat) == null) return;
    a.openChatInTab(pin.chat);
    if (!std.mem.eql(u8, a.selected orelse return, pin.chat)) return;
    a.change_requests.disarm();
    flow.openLinked(a, .{ .kind = .pull, .owner = pin.owner, .name = pin.repo, .number = pin.number, .section = pin.section });
}

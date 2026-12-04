//! Computer use on this Mac, as the desktop shows it: Settings › MCP servers'
//! switch (`GetComputerUse` / `SetComputerUse`) and, while an agent acts in
//! an app, the indication over the composer with its Stop
//! (`WatchComputerUse`, `ComputerUseStop`). The engine decides; this shows.
const std = @import("std");
const json = std.json;
const rpc = @import("rpc.zig");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

pub const Active = struct {
    chat_id: []u8,
    app: ?[]u8 = null,
    tool: []u8,
};

pub const State = struct {
    /// A reply has arrived.
    known: bool = false,
    supported: bool = false,
    enabled: bool = false,
    saving: bool = false,
    call: ?u64 = null,
    active: std.ArrayList(Active) = .empty,
    failure: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: Allocator) void {
        clearActive(s, gpa);
        s.active.deinit(gpa);
        s.failure.deinit(gpa);
    }
};

fn clearActive(s: *State, gpa: Allocator) void {
    for (s.active.items) |x| free(gpa, x);
    s.active.clearRetainingCapacity();
}

fn free(gpa: Allocator, x: Active) void {
    gpa.free(x.chat_id);
    if (x.app) |p| gpa.free(p);
    gpa.free(x.tool);
}

/// The switch exists on macOS only: nanocua is a Mac app.
pub fn cardShown(os: std.Target.Os.Tag) bool {
    return os == .macos;
}

pub const on_caption = "Agents can see and use apps on this Mac through nanocua. Each action asks you first in the chat, unless you allowed that app there. nanocua needs Accessibility and Screen Recording, which you grant in System Settings › Privacy & Security.";
pub const off_caption = "Off: agents aren't offered computer use, and any call is refused.";

fn str(o: json.ObjectMap, k: []const u8) ?[]const u8 {
    const v = o.get(k) orelse return null;
    return if (v == .string and v.string.len > 0) v.string else null;
}

/// A `GetComputerUse` / `WatchComputerUse` / `SetComputerUse` reply.
pub fn apply(a: *App, v: json.Value) void {
    const s = &a.computer_use;
    if (v != .object) return;
    const o = v.object;
    s.known = true;
    if (o.get("supported")) |x| if (x == .bool) {
        s.supported = x.bool;
    };
    if (o.get("enabled")) |x| if (x == .bool) {
        s.enabled = x.bool;
    };
    clearActive(s, a.gpa);
    if (o.get("active")) |list| if (list == .array) for (list.array.items) |item| {
        if (item != .object) continue;
        const chat = str(item.object, "chatId") orelse continue;
        const chat_id = a.gpa.dupe(u8, chat) catch continue;
        const tool = a.gpa.dupe(u8, str(item.object, "tool") orelse "") catch {
            a.gpa.free(chat_id);
            continue;
        };
        const app = if (str(item.object, "app")) |p| a.gpa.dupe(u8, p) catch null else null;
        s.active.append(a.gpa, .{ .chat_id = chat_id, .app = app, .tool = tool }) catch free(a.gpa, .{ .chat_id = chat_id, .app = app, .tool = tool });
    };
    a.redraw();
}

/// The longest prefix of `text` that fits `max` bytes on a character boundary.
fn fit(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var end = max;
    while (end > 0 and (text[end] & 0xc0) == 0x80) end -= 1;
    return text[0..end];
}

/// The words over the composer: "<chat> is using <app>".
pub fn indicatorText(buf: []u8, chat_title: []const u8, app_name: ?[]const u8) []const u8 {
    const who = if (chat_title.len > 0) chat_title else "A chat";
    const what = app_name orelse "an app";
    if (std.fmt.bufPrint(buf, "{s} is using {s}", .{ who, what })) |out| return out else |_| {}
    const ellipsis = "…";
    const tail_len = " is using ".len + what.len;
    if (tail_len + ellipsis.len >= buf.len) {
        // Not even the app fits: what fits of the words, whole characters only.
        const all = std.fmt.bufPrint(buf, "{s}", .{fit(who, buf.len)}) catch return "";
        return all;
    }
    const head = fit(who, buf.len - tail_len - ellipsis.len);
    return std.fmt.bufPrint(buf, "{s}{s} is using {s}", .{ head, ellipsis, what }) catch "";
}

pub fn load(a: *App) void {
    const s = &a.computer_use;
    if (!a.engine.up() or s.call != null) return;
    s.call = a.engine.call("GetComputerUse", rpc.empty, .of(App, a, onReply));
}

pub fn setEnabled(a: *App, on: bool) void {
    const s = &a.computer_use;
    if (!a.engine.up() or s.saving) return;
    s.saving = true;
    s.failure.clearRetainingCapacity();
    s.call = a.engine.call("SetComputerUse", .{ .enabled = on }, .of(App, a, onReply));
    a.redraw();
}

fn onReply(a: *App, id: u64, r: rpc.Reply) void {
    const s = &a.computer_use;
    if (s.call != null and s.call != id) return;
    s.call = null;
    s.saving = false;
    switch (r) {
        .ok => |v| apply(a, v),
        .err => |e| {
            s.known = true;
            s.failure.clearRetainingCapacity();
            s.failure.appendSlice(a.gpa, e) catch {};
        },
        else => {},
    }
    a.redraw();
}

/// `WatchComputerUse` items, as the engine sends them.
pub fn onWatch(a: *App, _: u64, r: rpc.Reply) void {
    switch (r) {
        .ok, .item => |v| apply(a, v),
        else => {},
    }
}

/// The indication's Stop: forget what the chat was allowed, and stop its turn.
pub fn stop(a: *App, chat_id: []const u8) void {
    const s = &a.computer_use;
    // Hidden at once; the engine's next word confirms it.
    var i: usize = 0;
    while (i < s.active.items.len) {
        if (std.mem.eql(u8, s.active.items[i].chat_id, chat_id)) {
            free(a.gpa, s.active.orderedRemove(i));
        } else i += 1;
    }
    if (a.engine.up()) _ = a.engine.call("ComputerUseStop", .{ .chatId = chat_id }, .of(App, a, onStopped));
    @import("app_optimistic.zig").interruptChat(a, chat_id);
    a.redraw();
}

fn onStopped(a: *App, _: u64, r: rpc.Reply) void {
    switch (r) {
        .ok => |v| apply(a, v),
        .err => |e| a.setNotice(e),
        else => {},
    }
}

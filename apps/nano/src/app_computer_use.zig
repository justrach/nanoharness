//! Computer use on this Mac, as the desktop shows it: Settings › MCP servers'
//! switch (`GetComputerUse` / `SetComputerUse`) and, while an agent acts in
//! an app, the indication over the composer with its Stop
//! (`WatchComputerUse`, `ComputerUseStop`). The engine decides; this shows.
const std = @import("std");
const json = std.json;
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
    for (s.active.items) |x| {
        gpa.free(x.chat_id);
        if (x.app) |p| gpa.free(p);
        gpa.free(x.tool);
    }
    s.active.clearRetainingCapacity();
}

/// The switch exists on macOS only: nanocua is a Mac app.
pub fn cardShown(os: std.Target.Os.Tag) bool {
    _ = os;
    return true;
}

pub const on_caption = "Agents can see and use apps on this Mac through nanocua. Each action asks you first in the chat, unless you allowed that app there. nanocua needs Accessibility and Screen Recording, which you grant in System Settings › Privacy & Security.";
pub const off_caption = "Off: agents aren't offered computer use, and any call is refused.";

/// A `GetComputerUse` / `WatchComputerUse` / `SetComputerUse` reply.
pub fn apply(a: *App, v: json.Value) void {
    _ = a;
    _ = v;
}

/// The words over the composer: "<chat> is using <app>".
pub fn indicatorText(buf: []u8, chat_title: []const u8, app_name: ?[]const u8) []const u8 {
    _ = buf;
    _ = chat_title;
    _ = app_name;
    return "";
}

pub fn load(a: *App) void {
    _ = a;
}

pub fn setEnabled(a: *App, on: bool) void {
    _ = a;
    _ = on;
}

/// The indication's Stop: forget what the chat was allowed, and stop its turn.
pub fn stop(a: *App, chat_id: []const u8) void {
    _ = a;
    _ = chat_id;
}

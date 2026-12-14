//! Where a call goes. By default into one app: the one it names, else the
//! one the agent last read, and never Harness itself. The whole screen (the
//! real pointer and keyboard) only when the call asks and the user allows.
//! Zero `nanoui` dependency.
const std = @import("std");

pub const Ask = struct {
    /// The call passed whole_screen.
    whole_screen: bool = false,
    /// The user's switch, as it is when the call runs.
    allowed: bool = false,
    /// The app the call names, by pid or name, or the one its ref is in.
    pid: ?i32 = null,
    /// The app the agent last read or opened.
    last: ?i32 = null,
    self: i32,
};

pub const Route = union(enum) {
    whole_screen,
    app: i32,
    refused: []const u8,
};

pub fn route(a: Ask) Route {
    if (a.whole_screen) {
        if (!a.allowed) return .{ .refused = "The whole screen is off in Harness Computer Use: work inside one app (leave out whole_screen), or ask the user to turn it on." };
        return .whole_screen;
    }
    const pid = a.pid orelse a.last orelse return .{ .refused = "Which app? Pass app or pid, or read one first with get_ui_tree (see list_apps)." };
    if (pid == a.self) return .{ .refused = "That is Harness itself: agents can't act on it." };
    return .{ .app = pid };
}

/// Where in `el` (x, y, width, height) to send an event so that it lands inside
/// `window`: the middle of what they share. An element can be far larger than its
/// window (a long document's text), and its own middle out of sight.
pub fn visiblePoint(el: [4]f64, window: [4]f64) ?[2]f64 {
    const left = @max(el[0], window[0]);
    const top = @max(el[1], window[1]);
    const right = @min(el[0] + el[2], window[0] + window[2]);
    const bottom = @min(el[1] + el[3], window[1] + window[3]);
    if (right <= left or bottom <= top) return null;
    return .{ (left + right) / 2, (top + bottom) / 2 };
}

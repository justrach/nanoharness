//! Entry points for the desktop composer workflow tests.
const App = @import("app.zig").App;

pub fn stash(_: *App) bool {
    return false;
}

pub fn count(_: *App) usize {
    return 0;
}

pub fn restore(_: *App, _: usize) bool {
    return false;
}

pub const Destination = enum { stay, draft, next };

pub fn destination(_: bool, _: bool, _: bool) Destination {
    return .stay;
}

pub fn sendAndAdvance(_: *App, _: []const []const u8) void {}

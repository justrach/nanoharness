//! The Artifacts pane: a header with the item switcher and its actions, and
//! the web view's body (`app_browser.syncNative` mounts the page there).
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const App = @import("app.zig").App;

pub fn draw(c: *ui.Context, a: *App, k: theme.Colors) void {
    _ = .{ c, a, k };
}

/// The switcher's popup, over the window.
pub fn overlays(c: *ui.Context, a: *App, k: theme.Colors) void {
    _ = .{ c, a, k };
}

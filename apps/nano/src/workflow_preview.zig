//! Local Web preview composer links and service suggestions.
const Browser = @import("app_browser.zig").Browser;
const Service = @import("app_previews.zig").Service;

pub const Marker = struct {
    selector: []const u8,
    highlighted: bool,
};

/// The marker that should be painted on the current document.
pub fn marker(_: *const Browser, _: usize) ?Marker {
    return null;
}

pub fn matchesService(_: Service, _: []const u8) bool {
    return false;
}

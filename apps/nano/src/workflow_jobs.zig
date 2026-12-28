//! Interfaces for the desktop process and reset reminder tests.
const Run = @import("app_actions.zig").Run;
const Log = @import("termlog.zig").Log;

pub fn canStop(_: *const Run, _: ?[]const u8, _: bool) bool {
    return false;
}

pub fn outputTail(_: *const Log, _: usize) []const u8 {
    return "";
}

pub const Reminder = struct {
    pub fn arm(_: *Reminder, _: ?i64, _: i64) bool {
        return false;
    }

    pub fn cancel(_: *Reminder) void {}

    pub fn takeDue(_: *Reminder, _: i64) bool {
        return false;
    }
};

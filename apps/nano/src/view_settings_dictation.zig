//! Settings › Agents › On-device dictation: one switch (turning it on
//! downloads the speech model), what the download is doing, and the model's
//! remedies. Apple Silicon Macs only.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const dl = @import("dictation_download.zig");
const App = @import("app.zig").App;

pub const Action = enum { cancel, resume_download, remove, remove_model, download_again, choose_folder };

pub const Input = struct {
    enabled: bool,
    installed: bool,
    phase: dl.Phase,
    part_bytes: u64,
    total_bytes: u64,
    /// A refused start's words ("" for none).
    refusal: []const u8 = "",
    /// A failed conversion's error name.
    detail: []const u8 = "",
};

pub const Card = struct {
    switch_on: bool = false,
    pill: ?[]const u8 = null,
    note: []const u8 = "",
    failure: ?[]const u8 = null,
    actions: [4]Action = undefined,
    action_count: usize = 0,

    pub fn has(c: *const Card, action: Action) bool {
        return std.mem.indexOfScalar(Action, c.actions[0..c.action_count], action) != null;
    }
};

/// What the card says and offers for this state.
pub fn describe(buf: []u8, in: Input) Card {
    _ = buf;
    _ = in;
    return .{};
}

/// The card, directly under the local-model card.
pub fn dictationCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    _ = c;
    _ = a;
    _ = k;
}

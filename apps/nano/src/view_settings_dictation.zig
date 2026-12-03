//! Settings › Agents › Transcription: choose between Parakeet (On-device)
//! and Codex voice, download/verify the model, and view status pills and
//! remedies. Apple Silicon Macs only; the card is compiled out elsewhere.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const dl = @import("dictation_download.zig");
const models = @import("dictation_models.zig");
const local = @import("dictation_local.zig");
const App = @import("app.zig").App;

pub const title = "Transcription";
pub const body = "Recognize speech in the composer. Parakeet runs on this Mac and the audio never leaves it (English only); Codex voice uses your Codex account.";
pub const licence = "Speech model: NVIDIA Parakeet Unified English 0.6B, licensed by NVIDIA Corporation under the NVIDIA Open Model License.";

pub const Action = enum {
    cancel,
    resume_download,
    remove,
    remove_model,
    download,
    download_again,
    choose_folder,

    pub fn label(x: Action) []const u8 {
        return switch (x) {
            .cancel => "Cancel",
            .resume_download => "Resume",
            .remove => "Remove",
            .remove_model => "Remove model",
            .download => "Download (731 MB)",
            .download_again => "Download again",
            .choose_folder => "Choose folder…",
        };
    }

    /// Where it leads, before it is pressed.
    pub fn tip(x: Action) []const u8 {
        return switch (x) {
            .cancel => "Stop the download. What has come is kept for Resume.",
            .resume_download => "Download the rest of the speech model",
            .remove => "Delete the partial download",
            .remove_model => "Delete the speech model from this Mac",
            .download, .download_again => "Download the speech model",
            .choose_folder => "Use a copy you already have: a folder with parakeet-unified-en-0.6b-Q8_0.gguf, or a converted copy of it",
        };
    }
};

pub const Input = struct {
    provider: local.Provider = .parakeet,
    installed: bool = false,
    phase: dl.Phase = .idle,
    part_bytes: u64 = 0,
    total_bytes: u64 = models.parakeet.bytes,
    /// A refused start's words ("" for none).
    refusal: []const u8 = "",
    /// A failed conversion's error name.
    detail: []const u8 = "",
};

pub const Card = struct {
    provider: local.Provider = .parakeet,
    pill: ?[]const u8 = null,
    note: []const u8 = "",
    failure: ?[]const u8 = null,
    actions: [4]Action = undefined,
    action_count: usize = 0,

    pub fn has(c: *const Card, action: Action) bool {
        return std.mem.indexOfScalar(Action, c.actions[0..c.action_count], action) != null;
    }

    pub fn offer(c: *Card, action: Action) void {
        if (c.action_count == c.actions.len or c.has(action)) return;
        c.actions[c.action_count] = action;
        c.action_count += 1;
    }
};

/// What the card says and offers for this state.
/// Stub: returns an empty `.codex` card until implemented.
pub fn describe(buf: []u8, in: Input) Card {
    _ = buf;
    _ = in;
    return .{ .provider = .codex };
}

/// Settings › Agents › Transcription picker card.
/// Stub: renders nothing until implemented.
pub fn dictationCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    _ = c;
    _ = a;
    _ = k;
}

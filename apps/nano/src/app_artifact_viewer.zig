//! The Artifacts pane's effects: which item a chat's tab shows, whether the
//! person has seen what arrived, and what a live transcript frame does to the
//! pane (`artifact_viewer.zig` holds the rules). The tab is
//! `Tab{ .kind = .artifacts, .path = <chat id>, .browser = <the shown item's
//! web view> }`, so the browser surface mounts, hides and tears it down.
const std = @import("std");
const nanoui = @import("nanoui");
const App = @import("app.zig").App;
const viewer = @import("artifact_viewer.zig");
const Allocator = std.mem.Allocator;

/// What the pane remembers about one chat, for as long as the app runs.
pub const ChatState = struct {
    /// The pane tracks the newest activity: a new item, or one updated.
    following: bool = true,
    /// The key of the item the tab shows (owned).
    current: ?[]u8 = null,
    /// Keys the person hasn't seen shown (owned).
    unseen: std.StringHashMapUnmanaged(void) = .empty,
    /// The signature each item had when a frame last named it (owned keys).
    sigs: std.StringHashMapUnmanaged(u64) = .empty,
    /// The shown item changed while its tab was behind another.
    stale: bool = false,
    /// The shown hosted item waits for the next frame URL the engine mints.
    awaiting_frame: bool = false,

    pub fn deinit(s: *ChatState, gpa: Allocator) void {
        if (s.current) |c| gpa.free(c);
        var u = s.unseen.keyIterator();
        while (u.next()) |k| gpa.free(k.*);
        s.unseen.deinit(gpa);
        var g = s.sigs.keyIterator();
        while (g.next()) |k| gpa.free(k.*);
        s.sigs.deinit(gpa);
        s.* = .{};
    }
};

pub const State = struct {
    chats: std.StringHashMapUnmanaged(ChatState) = .empty,
    titles: viewer.TitleCache = .{},
    /// The switcher's popup in the header, and where its button was.
    switcher_open: bool = false,
    switcher_anchor: ?nanoui.ui.Rect = null,

    pub fn deinit(s: *State, gpa: Allocator) void {
        var it = s.chats.iterator();
        while (it.next()) |kv| {
            gpa.free(kv.key_ptr.*);
            kv.value_ptr.deinit(gpa);
        }
        s.chats.deinit(gpa);
        s.titles.deinit(gpa);
        s.* = .{};
    }
};

/// The selected chat's remembered state, if it has any.
pub fn chatState(a: *const App, chat: []const u8) ?*ChatState {
    return a.artifact_viewer.chats.getPtr(chat);
}

/// The index in `panels.tabs` of `chat`'s Artifacts tab.
pub fn tabIndex(a: *const App, chat: []const u8) ?usize {
    _ = .{ a, chat };
    return null;
}

/// The tab drew the item: it has been seen, and a stale page loads again.
pub fn markSeen(a: *App) void {
    _ = a;
}

/// After a transcript frame for the selected chat was applied.
pub fn onTranscriptFrame(a: *App, was_reset: bool) void {
    _ = .{ a, was_reset };
}

/// An explicit open of one of the selected chat's items.
pub fn showKey(a: *App, key: []const u8) void {
    _ = .{ a, key };
}

/// The pill, the shortcut and the picker's row: the newest item.
pub fn showLatest(a: *App) void {
    _ = a;
}

/// Load the shown hosted item again, in place.
pub fn refreshInPlace(a: *App) void {
    _ = a;
}

/// The engine minted a frame URL for `artifact_id` (`app_artifacts`).
pub fn frameMinted(a: *App, artifact_id: []const u8) void {
    _ = .{ a, artifact_id };
}

/// The Artifacts tab at `tab_index` came to the front.
pub fn onShown(a: *App, tab_index: usize) void {
    _ = .{ a, tab_index };
}

/// The selected chat's items, in the transcript's order.
pub fn items(a: *App, arena: Allocator) []viewer.Item {
    _ = .{ a, arena };
    return &.{};
}

pub fn isUnseen(a: *const App, key: []const u8) bool {
    _ = .{ a, key };
    return false;
}

pub fn anyUnseen(a: *const App) bool {
    _ = a;
    return false;
}

pub fn isFollowing(a: *const App) bool {
    _ = a;
    return false;
}

pub fn currentKey(a: *const App) ?[]const u8 {
    _ = a;
    return null;
}

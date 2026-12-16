//! Rules for the Artifacts pane beside a chat: which parts of a transcript
//! are its items, what a generated page is called, what a live frame does to
//! the pane, and what the composer's pill says. Pure: no App, no engine, so
//! tests call every rule directly (`tests_artifact_viewer.zig`).
const std = @import("std");
const tr = @import("transcript.zig");
const Allocator = std.mem.Allocator;

pub const Kind = enum { hosted, page };

/// One thing the pane can show. Slices are borrowed from the transcript (or
/// the arena `collect` was given) and last until either changes.
pub const Item = struct {
    kind: Kind,
    /// The artifact id (hosted) or the 32-hex view id (page).
    key: []const u8,
    title: []const u8,
    /// "HTML", "SVG", "Markdown" (hosted) or "Page".
    format_label: []const u8,
    /// "private" or "public" as the transcript said; empty for a page.
    visibility: []const u8,
    /// Changes when the title, format, visibility or link changes, and when
    /// an `update_artifact` call for it finishes (`collect`'s `with_updates`).
    sig: u64,
};

pub const max_title_scan: usize = 64 * 1024;
pub const max_title_chars: usize = 200;
pub const untitled_hosted = "Interactive Artifact";

/// Page titles read once per view id and kept: a view's page never changes.
pub const TitleCache = struct {
    map: std.StringHashMapUnmanaged([]u8) = .empty,

    pub fn deinit(c: *TitleCache, gpa: Allocator) void {
        var it = c.map.iterator();
        while (it.next()) |kv| {
            gpa.free(kv.key_ptr.*);
            gpa.free(kv.value_ptr.*);
        }
        c.map.deinit(gpa);
        c.* = .{};
    }

    /// The title the page `id` was drawn with, from its call JSON; null when
    /// the page has none. Reads `call` the first time `id` is asked for.
    pub fn get(c: *TitleCache, gpa: Allocator, id: []const u8, call: []const u8) ?[]const u8 {
        _ = .{ c, gpa, id, call };
        return null;
    }
};

pub fn formatLabel(fmt: []const u8) []const u8 {
    _ = fmt;
    return "";
}

pub fn hostedSig(title: []const u8, format: []const u8, visibility: []const u8, url: []const u8, updates: u32) u64 {
    _ = .{ title, format, visibility, url, updates };
    return 0;
}

pub fn pageSig(view_id: []const u8) u64 {
    _ = view_id;
    return 0;
}

/// The artifact a finished `update_artifact` call changed: a resolved,
/// successful MCP tool part whose chip reads "<server> · update_artifact",
/// with the id from its input. Null for any other part.
pub fn updateTarget(p: *const tr.Part) ?[]const u8 {
    _ = p;
    return null;
}

/// The chat's items in transcript order: hosted artifacts (deduplicated by
/// id, at the first position with the latest metadata) and generated HTML
/// pages. An MCP app's saved result is not an item. `with_updates` folds the
/// finished `update_artifact` calls into each hosted item's `sig`; the
/// composer's per-frame reading leaves them out.
pub fn collect(arena: Allocator, gpa: Allocator, cache: *TitleCache, entries: []const tr.Entry, with_updates: bool) Allocator.Error![]Item {
    _ = .{ arena, gpa, cache, entries, with_updates };
    return &.{};
}

/// The title in a page's call JSON: its `<title>`, else its first `<h1>`,
/// tags stripped, entities decoded, spaces collapsed, at most
/// `max_title_chars` characters. Reads at most `max_title_scan` bytes of the
/// page. Null when there is none.
pub fn extractTitle(arena: Allocator, call: []const u8) Allocator.Error!?[]const u8 {
    _ = .{ arena, call };
    return null;
}

/// "Generated page N" for the page that has no title of its own.
pub fn fallbackTitle(buf: []u8, ordinal: usize) []const u8 {
    _ = .{ buf, ordinal };
    return "";
}

/// What a live frame found for an item the pane already knew or not.
pub const Event = enum { created, updated_shown, updated_other };

/// Where the right pane stands for this chat.
pub const Pane = enum {
    /// The pane is closed.
    closed,
    /// Open, but none of this chat's tabs is active.
    empty,
    /// This chat's Artifacts tab is the active tab, and on screen.
    viewer,
    /// Open on another tab (the person's pick), or covered by Settings.
    other,
};

pub const Action = enum {
    /// Nothing to do.
    none,
    /// Remember that the person hasn't seen it.
    mark_unseen,
    /// Keep an Artifacts tab behind the active one, on the item, unseen.
    background_unseen,
    /// Open the pane on the Artifacts tab, showing the item.
    open_and_show,
    /// The active Artifacts tab switches to the item.
    show,
    /// The shown item changed: load it again, in place.
    refresh,
};

/// An item the frame has seen before is an update when its signature moved,
/// and nothing when it didn't; one it has not seen is new.
pub fn classify(prev: ?u64, sig: u64, shown: bool) ?Event {
    _ = .{ prev, sig, shown };
    return .created;
}

/// The behaviour table: what a live frame's event does to the pane.
pub fn decide(ev: Event, pane: Pane, following: bool) Action {
    _ = .{ ev, pane, following };
    return .none;
}

pub const pill_min_footer_w: f32 = 260;

/// The pill's words: the item's title for one item, a count for several.
pub fn pillLabel(buf: []u8, count: usize, latest_title: []const u8) []const u8 {
    _ = .{ buf, count, latest_title };
    return "";
}

/// The pill shows with an item to open and room beside the model chip.
pub fn pillShown(count: usize, footer_w: f32) bool {
    _ = .{ count, footer_w };
    return true;
}

/// Under the header's switcher: "HTML · Private", "Generated page · On this
/// computer".
pub fn caption(buf: []u8, item: Item, public: bool) []const u8 {
    _ = .{ buf, item, public };
    return "";
}

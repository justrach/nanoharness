//! The activity card's rules (DESIGN.md "The quiet list: one container, one
//! line per item"): what a turn's tool row says, how its object is cut,
//! whether it may show a thumbnail and from which bytes, and what each item
//! of a checklist card shows. Pure: no ui, no App, so a test, a scene or
//! another client can call them.
//!
//! TEST-AUTHOR STUBS. The geometry below is the specification; every
//! function returns a deliberately wrong value until the implementer writes
//! it (tests_activity_card.zig, tests_ui_activity_card.zig and
//! docs/test-plans/activity-card.md say what each must do).
const std = @import("std");
const tr = @import("transcript.zig");
const aw = @import("agent_work.zig");

// --- Geometry: the numbers DESIGN.md's quiet-list section gives. ---

/// The card's corner radius (the settings cards' 12 px).
pub const radius: f32 = 12;
/// Every activity row, one line, whatever its object or metadata.
pub const row_height: f32 = 38;
/// The smallest pointer target a row's control may have (DESIGN.md rule 1).
pub const hit_target: f32 = 32;
/// Inset from the card's edge to a row's verb and to its last metadata.
pub const pad_x: f32 = 12;
/// Between the verb and its object.
pub const verb_gap: f32 = 6;
/// Between the object and the metadata, and between metadata parts.
pub const meta_gap: f32 = 8;
/// The hairline between rows, in the theme's `border` role.
pub const hairline: f32 = 1;
/// An image row's thumbnail at its right edge.
pub const thumb_w: f32 = 44;
pub const thumb_h: f32 = 28;
pub const thumb_radius: f32 = 4;
/// A checklist card's item line (no hairlines between items).
pub const checklist_row_height: f32 = 28;
/// A checklist item's glyph box.
pub const glyph_size: f32 = 14;
/// Type sizes: verbs and prose objects at `kit.type_body`, code objects
/// (paths, commands, URLs) in the mono face one point smaller, metadata at
/// `kit.type_caption` with tabular figures.
pub const verb_size: f32 = 13;
pub const code_size: f32 = 12;
pub const meta_size: f32 = 11;
/// Originals up to this size may be drawn as a thumbnail directly (the
/// attachment tile's own threshold, `Image.shrink` in
/// app_attachment_images.zig); larger ones wait for the worker's preview.
pub const thumb_inline_max: usize = 256 * 1024;

// --- Rows ---

/// What a row's object is, which decides its face and how it is cut.
pub const ObjectKind = enum { none, path, url, command, prose };

/// How an object too long for its row is cut: never wrapped.
pub const Truncate = enum { end, middle };

/// One activity row's words: a muted verb, then the object in the primary
/// text colour. Strings borrow from the part or `arena`.
pub const Row = struct {
    verb: []const u8,
    object: []const u8 = "",
    kind: ObjectKind = .none,
};

/// The row for tool or reasoning part `p`. `live` is whether its turn is
/// still running: an unresolved call in a live turn reads in the present
/// tense ("Running", "Reading"), any other in the past ("Ran", "Read").
pub fn row(arena: std.mem.Allocator, p: *const tr.Part, live: bool) Row {
    _ = arena;
    _ = p;
    _ = live;
    return .{ .verb = "" };
}

/// Paths and URLs keep both ends ("synthetic-onb…diagram.png"); commands
/// and prose keep their start.
pub fn truncation(kind: ObjectKind) Truncate {
    _ = kind;
    return .end;
}

/// The word, if any, in a row's status slot at its right edge.
pub const Status = enum { none, running, failed, stopped, ended };

/// `p`'s status. `live`: its turn is running. `agent`: the subagent's
/// resolved state (`agent_work.resolveAgentState`), for agent rows only.
pub fn status(p: *const tr.Part, live: bool, agent: ?aw.AgentState) Status {
    _ = p;
    _ = live;
    _ = agent;
    return .none;
}

/// The status slot's words: "Running", "Failed", "Stopped", "Ended", or
/// nothing.
pub fn statusWord(s: Status) []const u8 {
    _ = s;
    return "";
}

/// Colour carries status meaning only: a failure is in the danger role,
/// every other status word in the muted one.
pub const Tone = enum { muted, danger };
pub fn statusTone(s: Status) Tone {
    _ = s;
    return .muted;
}

// --- Thumbnails ---

/// The path a row's thumbnail is read from, or null when it has none: only
/// a finished, successful file call (read, write, edit, patch) on a raster
/// image the transcript itself may load (`view_reply_images.resolve`, the
/// same rule as reply pictures: the chat's folder and its uploads, jailed
/// by the engine). Never wider than that rule.
pub fn thumbnailPath(arena: std.mem.Allocator, cwd: ?[]const u8, p: *const tr.Part) ?[]const u8 {
    _ = arena;
    _ = cwd;
    _ = p;
    return null;
}

/// Which bytes a thumbnail draws, never decoding a large original on the UI
/// thread: the worker-made preview when there is one, the original only
/// when it is small, else nothing (yet).
pub const ThumbSource = enum { none, preview, original };
pub const ImageStatus = enum { loading, ready, failed };
pub fn thumbSource(st: ImageStatus, original_len: usize, preview_len: usize) ThumbSource {
    _ = st;
    _ = original_len;
    _ = preview_len;
    return .none;
}

// --- Inline image preview ---
//
// A row with a thumbnail (`thumbnailPath`) also expands to show the picture
// inside the card, directly under the row. When fix/file-pane-image-preview
// merges, `previewFit` and `previewCaption` should call that branch's
// `file_preview.fitRect` and `file_preview.caption` instead of copying them.

/// The tallest the inline picture is drawn.
pub const preview_max_h: f32 = 320;
/// The picture's corners (a small control's 6 px) and its hairline edge.
pub const preview_radius: f32 = 6;
/// Under the row: picture, then caption, at the row's text inset.
pub const preview_gap: f32 = 8;

pub const Size = struct { w: f32, h: f32 };

/// Whether `p`'s row expands to an inline picture: exactly the rows that may
/// show a thumbnail, never more.
pub fn hasInlinePreview(arena: std.mem.Allocator, cwd: ?[]const u8, p: *const tr.Part) bool {
    _ = arena;
    _ = cwd;
    _ = p;
    return false;
}

/// The preview's stage height in a card whose content is `content_w` wide:
/// fixed before the picture arrives, so its arrival moves nothing. A 16:9
/// box of the content width, floored, at most `preview_max_h`.
pub fn previewStageHeight(content_w: f32) f32 {
    _ = content_w;
    return 0;
}

/// The picture's size on the stage: as large as fits `content_w` by
/// `previewStageHeight(content_w)` with its proportions kept, never past one
/// point a pixel, on whole points (`file_preview.fitRect`'s rule). No area
/// in, no area out.
pub fn previewFit(natural: Size, content_w: f32) Size {
    _ = content_w;
    return natural;
}

/// The muted caption under the picture: "1920 × 1080 · 284 KB", bytes as
/// Finder says them ("1 byte", "503 bytes", "284 KB", "1.2 MB")
/// (`file_preview.caption`).
pub fn previewCaption(buf: []u8, width: u32, height: u32, bytes: u64) []const u8 {
    _ = buf;
    _ = width;
    _ = height;
    _ = bytes;
    return "";
}

/// The one plain line an unloadable picture shows, with the engine's reason
/// when it gave one: "Couldn't load this image: <reason>".
pub fn previewFailure(buf: []u8, reason: ?[]const u8) []const u8 {
    _ = buf;
    _ = reason;
    return "";
}

// --- Checklist card ---

/// A checklist item: done, the first unfinished one (in progress), or a
/// later unfinished one (not started). The same whether or not the turn
/// is still running.
pub const ItemState = enum { done, in_progress, pending };

/// Each of `items`' states, in `out` (room for `items.len`).
pub fn itemStates(out: []ItemState, items: []const tr.TodoItem) []ItemState {
    for (out[0..items.len]) |*s| s.* = .pending;
    return out[0..items.len];
}

pub const Shape = enum { filled_check, ring, dashed_circle };
pub const Ink = enum { text, muted };
/// What an item draws: its glyph's shape, whether that turns, and its text's ink.
pub const Glyph = struct { shape: Shape, animated: bool, ink: Ink };

/// An in-progress ring turns only while its turn runs and motion is allowed.
pub fn glyph(state: ItemState, turn_live: bool, reduced_motion: bool) Glyph {
    _ = state;
    _ = turn_live;
    _ = reduced_motion;
    return .{ .shape = .ring, .animated = true, .ink = .text };
}

/// The glyph's accessible name: "Done", "In progress" or "Not started".
pub fn itemLabel(state: ItemState) []const u8 {
    _ = state;
    return "";
}

/// The index in `parts` of the turn's latest todo call that has items: the
/// one drawn as the live checklist card. Earlier todo calls stay rows in
/// their group.
pub fn liveTodo(parts: []const tr.Part) ?usize {
    _ = parts;
    return null;
}

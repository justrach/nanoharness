//! The activity card's rules (DESIGN.md "The quiet list: one container, one
//! line per item"): what a turn's tool row says, how its object is cut,
//! whether it may show a thumbnail and from which bytes, and what each item
//! of a checklist card shows. Pure functions of their arguments (no App
//! state, nothing drawn), so a test, a scene or another client can call them.
const std = @import("std");
const tr = @import("transcript.zig");
const aw = @import("agent_work.zig");
const tools = @import("tools.zig");
const reply_images = @import("view_reply_images.zig");
const file_preview = @import("file_preview.zig");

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
/// ...and only when its header says it is at most this many pixels on its
/// longer side: a small file can still name a huge picture (an 8 KB PNG of
/// 8192 × 8192 is a 256 MB decode).
pub const direct_max_side: u32 = 4096;

/// An original picture as its bytes and header describe it: its length,
/// and its longer side in pixels (`file_preview.pixelSize`; null when the
/// header can't be read without decoding).
pub const Original = struct { len: usize, longest: ?u32 };

/// The original described by `bytes`' own header, read without decoding.
pub fn original(bytes: []const u8) Original {
    const size = file_preview.pixelSize(bytes) orelse return .{ .len = bytes.len, .longest = null };
    return .{ .len = bytes.len, .longest = @max(size.w, size.h) };
}

/// Whether an original may be decoded on the UI thread as it is: small in
/// bytes and in pixels. Anything else is drawn only from the worker's copy.
pub fn drawsDirectly(o: Original) bool {
    const side = o.longest orelse return false;
    return o.len > 0 and o.len <= thumb_inline_max and side <= direct_max_side;
}

/// Whether the off-thread worker should make copies of a picture: one it
/// may not draw directly. Bytes that aren't a picture get none.
pub fn needsCopy(bytes: []const u8) bool {
    if (file_preview.sniff(bytes) == null) return false;
    return !drawsDirectly(original(bytes));
}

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

/// Whether the call made a page to look at, or is making one: its saved view
/// comes with its result.
fn isPage(p: *const tr.Part) bool {
    if (p.saved_view) |v| return v.kind == .html;
    return !p.resolved and std.mem.endsWith(u8, p.text.items, "render_html");
}

test "ux run: a generated page's row says it made a page, and which" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var p: tr.Part = .{ .id = @constCast("synthetic"), .kind = .tool, .tool = .unknown, .chip = @constCast("Tool"), .invocation = @constCast("{\"kind\":\"unknown\",\"name\":\"render_html\",\"input\":{\"html\":\"<title>Synthetic plan</title>\"}}") };
    p.text.items = @constCast("render_html");
    try std.testing.expectEqualStrings("Making a page", row(arena.allocator(), &p, true).verb);
    p.resolved = true;
    p.saved_view = .{ .kind = .html, .id = @splat('a') };
    const made = row(arena.allocator(), &p, false);
    try std.testing.expectEqualStrings("Made a page", made.verb);
    try std.testing.expectEqualStrings("Synthetic plan", made.object);
    // One that failed made none.
    p.saved_view = null;
    try std.testing.expectEqualStrings("Called", row(arena.allocator(), &p, false).verb);
}

/// The row for tool or reasoning part `p`. `live` is whether its turn is
/// still running: an unresolved call in a live turn reads in the present
/// tense ("Running", "Reading"), any other in the past ("Ran", "Read").
pub fn row(arena: std.mem.Allocator, p: *const tr.Part, live: bool) Row {
    if (p.kind == .reasoning) return .{ .verb = "Thought process" };
    const text = p.text.items;
    if (p.agent) {
        const task: []const u8 = if (p.subagent_title.len > 0) p.subagent_title else "subagent";
        // Waiting on a subagent is not spawning one: it keeps its chip.
        if (!std.mem.eql(u8, p.chip, "Agent")) return .{ .verb = p.chip, .object = task, .kind = .prose };
        const state = aw.resolveAgentState(null, p.subagent_status, p.resolved, p.is_error, live);
        return .{ .verb = if (state == .running) "Running subagent" else "Ran subagent", .object = task, .kind = .prose };
    }
    if (p.agent_communication) return .{ .verb = p.chip, .object = text, .kind = .prose };
    const now = live and !p.resolved;
    const S = struct {
        fn tense(present: bool, a: []const u8, b: []const u8) []const u8 {
            return if (present) a else b;
        }
    };
    if (isPage(p)) return .{
        .verb = S.tense(now, "Making a page", "Made a page"),
        .object = if (now) "" else (@import("artifact_viewer.zig").extractTitle(arena, p.invocation) catch null) orelse "",
        .kind = .prose,
    };
    const file: []const u8 = if (p.path.len > 0) @import("file_icons.zig").basename(p.path) else text;
    return switch (p.tool) {
        .exec => .{ .verb = S.tense(now, "Running", "Ran"), .object = text, .kind = .command },
        .readFile => .{ .verb = S.tense(now, "Reading", "Read"), .object = file, .kind = .path },
        .writeFile => .{ .verb = S.tense(now, "Writing", "Wrote"), .object = file, .kind = .path },
        .editFile => .{ .verb = S.tense(now, "Editing", "Edited"), .object = file, .kind = .path },
        .applyPatch => if (p.path.len > 0)
            .{ .verb = S.tense(now, "Patching", "Patched"), .object = file, .kind = .path }
        else
            .{ .verb = S.tense(now, "Patching", "Patched"), .object = text, .kind = .prose },
        .search, .glob => .{ .verb = S.tense(now, "Searching", "Searched"), .object = text, .kind = .command },
        .webFetch => .{ .verb = S.tense(now, "Fetching", "Fetched"), .object = text, .kind = .url },
        .webSearch => .{ .verb = S.tense(now, "Searching", "Searched"), .object = text, .kind = .prose },
        .todo => .{ .verb = S.tense(now, "Updating todos", "Updated todos"), .object = text, .kind = .prose },
        .mcp, .unknown => blk: {
            // The agent's own controls ("Waiting on", "Compact") keep their
            // chip as the verb; any other call is a tool it called.
            if (p.tool == .unknown and !std.mem.eql(u8, p.chip, "Tool") and !std.mem.eql(u8, p.chip, "MCP")) break :blk .{ .verb = p.chip, .object = text, .kind = .prose };
            break :blk .{ .verb = S.tense(now, "Calling", "Called"), .object = description(arena, p.invocation) orelse text, .kind = .prose };
        },
    };
}

/// A call's own `input.description`, on one line; null when it has none or
/// it is blank.
fn description(arena: std.mem.Allocator, invocation: []const u8) ?[]const u8 {
    if (invocation.len == 0 or std.mem.indexOf(u8, invocation, "\"description\"") == null) return null;
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, invocation, .{}) catch return null;
    if (parsed != .object) return null;
    const input = parsed.object.get("input") orelse return null;
    if (input != .object) return null;
    const d = input.object.get("description") orelse return null;
    if (d != .string) return null;
    const line = tools.singleLine(arena, d.string);
    return if (line.len > 0) line else null;
}

/// Paths and URLs keep both ends ("synthetic-onb…diagram.png"); commands
/// and prose keep their start.
pub fn truncation(kind: ObjectKind) Truncate {
    return switch (kind) {
        .path, .url => .middle,
        .command, .prose, .none => .end,
    };
}

/// The word, if any, in a row's status slot at its right edge.
pub const Status = enum { none, running, failed, blocked, no_match, stopped, ended };

/// `p`'s status. `live`: its turn is running. `agent`: the subagent's
/// resolved state (`agent_work.resolveAgentState`), for agent rows only.
pub fn status(p: *const tr.Part, live: bool, agent: ?aw.AgentState) Status {
    if (p.agent) {
        const state = agent orelse aw.resolveAgentState(null, p.subagent_status, p.resolved, p.is_error, live);
        return switch (state) {
            .running => .running,
            .failed => .failed,
            .cancelled => .stopped,
            .ended => .ended,
            .completed => .none,
        };
    }
    // A refused call and an empty search aren't failures (#380).
    switch (@import("tool_outcome.zig").of(p)) {
        .ok => {},
        .blocked => return .blocked,
        .no_match => return .no_match,
        .failed => return .failed,
    }
    if (live and !p.resolved and p.kind == .tool) return .running;
    return .none;
}

/// The status slot's words: "Running", "Failed", "Blocked", "No match",
/// "Stopped", "Ended", or nothing.
pub fn statusWord(s: Status) []const u8 {
    return switch (s) {
        .none => "",
        .running => "Running",
        .failed => "Failed",
        .blocked => "Blocked",
        .no_match => "No match",
        .stopped => "Stopped",
        .ended => "Ended",
    };
}

/// Colour carries status meaning only: a failure is in the danger role,
/// every other status word in the muted one.
pub const Tone = enum { muted, danger };
pub fn statusTone(s: Status) Tone {
    return if (s == .failed) .danger else .muted;
}

// --- Thumbnails ---

/// The path a row's thumbnail is read from, or null when it has none: only
/// a finished, successful file call (read, write, edit, patch) on a raster
/// image the transcript itself may load (`view_reply_images.resolve`, the
/// same rule as reply pictures: the chat's folder and its uploads, jailed
/// by the engine). Never wider than that rule.
pub fn thumbnailPath(arena: std.mem.Allocator, cwd: ?[]const u8, p: *const tr.Part) ?[]const u8 {
    if (p.kind != .tool or p.agent or !p.resolved or p.is_error or p.path.len == 0) return null;
    switch (p.tool) {
        .readFile, .writeFile, .editFile, .applyPatch => {},
        else => return null,
    }
    return reply_images.resolve(arena, cwd, p.path);
}

/// Which bytes a thumbnail draws, never decoding a large original on the UI
/// thread: the worker-made preview when there is one, the original only
/// when it is small (`drawsDirectly`), else nothing (yet).
pub const ThumbSource = enum { none, preview, original };
pub const ImageStatus = enum { loading, ready, failed };
pub fn thumbSourceFor(st: ImageStatus, o: Original, preview_len: usize) ThumbSource {
    if (st != .ready) return .none;
    if (preview_len > 0) return .preview;
    if (drawsDirectly(o)) return .original;
    return .none;
}

/// `thumbSourceFor` for an original whose pixel size is within
/// `direct_max_side`: the rule by bytes alone.
pub fn thumbSource(st: ImageStatus, original_len: usize, preview_len: usize) ThumbSource {
    return thumbSourceFor(st, .{ .len = original_len, .longest = 1 }, preview_len);
}

// --- Inline image preview ---
//
// A row with a thumbnail (`thumbnailPath`) also expands to show the picture
// inside the card, directly under the row. `previewFit` and
// `previewCaption` are the file pane's own rules (`file_preview.fitRect`,
// `file_preview.caption`), so the two pictures agree.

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
    return thumbnailPath(arena, cwd, p) != null;
}

/// Which bytes the inline picture draws, never decoding a large original on
/// the UI thread: a small original as it is, a large one only through the
/// worker's larger copy (`app_attachment_images.Image.large`), else nothing
/// yet (the stage's placeholder).
pub const PreviewSource = enum { none, original, large };
pub fn previewSourceFor(st: ImageStatus, o: Original, large_len: usize) PreviewSource {
    if (st != .ready or o.len == 0) return .none;
    if (drawsDirectly(o)) return .original;
    return if (large_len > 0) .large else .none;
}

/// `previewSourceFor` for an original within `direct_max_side`.
pub fn previewSource(st: ImageStatus, original_len: usize, large_len: usize) PreviewSource {
    return previewSourceFor(st, .{ .len = original_len, .longest = 1 }, large_len);
}

/// The placeholder's height in a card whose content is `content_w` wide,
/// while the picture's size isn't known yet (`previewStage`): a 16:9 box of
/// the content width, floored, at most `preview_max_h`. Also the most any
/// inline picture is drawn tall.
pub fn previewStageHeight(content_w: f32) f32 {
    if (!(content_w > 0)) return 0;
    return @min(preview_max_h, @floor(content_w * 9 / 16));
}

/// The picture's size on the stage: as large as fits `content_w` by
/// `previewStageHeight(content_w)` with its proportions kept, never past one
/// point a pixel, on whole points (`file_preview.fitRect`'s rule). No area
/// in, no area out.
pub fn previewFit(natural: Size, content_w: f32) Size {
    const stage = previewStageHeight(content_w);
    const r = file_preview.fitRect(.{ .w = natural.w, .h = natural.h }, .{ .x = 0, .y = 0, .w = @max(0, content_w), .h = stage });
    return .{ .w = r.w, .h = r.h };
}

/// The muted caption under the picture: "1920 × 1080 · 284 KB", bytes as
/// Finder says them ("1 byte", "503 bytes", "284 KB", "1.2 MB")
/// (`file_preview.caption`).
pub fn previewCaption(buf: []u8, width: u32, height: u32, bytes: u64) []const u8 {
    return file_preview.caption(buf, width, height, bytes);
}

/// The one plain line an unloadable picture shows, with the engine's reason
/// when it gave one: "Couldn't load this image: <reason>".
pub fn previewFailure(buf: []u8, reason: ?[]const u8) []const u8 {
    const lead = "Couldn't load this image";
    const why = std.mem.trim(u8, reason orelse "", " \t\r\n");
    if (why.len == 0) return lead;
    // One line: the reason's own line breaks become spaces.
    var w: std.Io.Writer = .fixed(buf);
    w.print("{s}: ", .{lead}) catch return lead;
    var it = std.mem.tokenizeAny(u8, why, " \t\r\n");
    var first = true;
    while (it.next()) |word| {
        if (!first) w.writeByte(' ') catch break;
        first = false;
        w.writeAll(word) catch break;
    }
    // A full buffer can stop inside a character: keep only whole ones.
    const out = w.buffered();
    var end = out.len;
    while (end > lead.len and !std.unicode.utf8ValidateSlice(out[0..end])) end -= 1;
    return out[0..end];
}

/// The height the open preview's picture box takes: when the picture's pixel
/// size is known, exactly its fitted height (`previewFit(natural,
/// content_w).h`), so no empty band sits under a small picture; while it
/// isn't, the placeholder's `previewStageHeight(content_w)`, which settles
/// to the fitted height over the 140 ms fold once the picture comes.
pub fn previewStage(natural: ?Size, content_w: f32) f32 {
    const n = natural orelse return previewStageHeight(content_w);
    return previewFit(n, content_w).h;
}

/// The one plain line a picture shows when no off-thread copy can be made
/// for it (no worker on this platform, or the worker gave up) and its
/// original is too large to draw here.
pub const cant_preview = "Can't preview this image here";

/// Whether the preview says `cant_preview` rather than waiting: a ready,
/// large original with no larger copy and none still being made.
pub fn previewUnavailableFor(st: ImageStatus, o: Original, large_len: usize, copy_pending: bool) bool {
    return st == .ready and o.len > 0 and !drawsDirectly(o) and large_len == 0 and !copy_pending;
}

/// `previewUnavailableFor` for an original within `direct_max_side`.
pub fn previewUnavailable(st: ImageStatus, original_len: usize, large_len: usize, copy_pending: bool) bool {
    return previewUnavailableFor(st, .{ .len = original_len, .longest = 1 }, large_len, copy_pending);
}

// --- Checklist card ---

/// A checklist item: done, the first unfinished one (in progress), or a
/// later unfinished one (not started). The same whether or not the turn
/// is still running.
pub const ItemState = enum { done, in_progress, pending };

/// Each of `items`' states, in `out` (room for `items.len`).
pub fn itemStates(out: []ItemState, items: []const tr.TodoItem) []ItemState {
    var seen = false;
    for (out[0..items.len], items) |*s, it| {
        s.* = if (it.done) .done else if (!seen) .in_progress else .pending;
        if (!it.done) seen = true;
    }
    return out[0..items.len];
}

pub const Shape = enum { filled_check, ring, dashed_circle };
pub const Ink = enum { text, muted };
/// What an item draws: its glyph's shape, whether that turns, and its text's ink.
pub const Glyph = struct { shape: Shape, animated: bool, ink: Ink };

/// An in-progress ring turns only while its turn runs and motion is allowed.
pub fn glyph(state: ItemState, turn_live: bool, reduced_motion: bool) Glyph {
    return switch (state) {
        .done => .{ .shape = .filled_check, .animated = false, .ink = .muted },
        .in_progress => .{ .shape = .ring, .animated = turn_live and !reduced_motion, .ink = .text },
        .pending => .{ .shape = .dashed_circle, .animated = false, .ink = .muted },
    };
}

/// The glyph's accessible name: "Done", "In progress" or "Not started".
pub fn itemLabel(state: ItemState) []const u8 {
    return switch (state) {
        .done => "Done",
        .in_progress => "In progress",
        .pending => "Not started",
    };
}

/// The index in `parts` of the turn's latest todo call that has items: the
/// one drawn as the live checklist card. Earlier todo calls stay rows in
/// their group.
pub fn liveTodo(parts: []const tr.Part) ?usize {
    var i = parts.len;
    while (i > 0) {
        i -= 1;
        const p = &parts[i];
        if (p.kind == .tool and p.tool == .todo and p.todo_items.len > 0) return i;
    }
    return null;
}

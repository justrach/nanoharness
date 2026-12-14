//! The app's one image viewer: a picture enlarged in place, over the window
//! (DESIGN.md "Enlarged pictures"). A press on a picture in the transcript
//! (an activity row's thumbnail or inline picture, a reply picture, a
//! gallery's stage, a before/after pair, a sent attachment) grows it out of
//! the rect it sits in, over a dimmed scrim, to the largest size that fits
//! the window with a margin; every way out shrinks it back into that rect,
//! or fades it where it is when the rect has gone. The picture is the
//! surface. A close control, gallery arrows when there are neighbours,
//! and one bar of icon controls sit in the margins. Rules: `image_zoom.zig`.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const icons = @import("icons.zig");
const zoom = @import("image_zoom.zig");
const images = @import("app_attachment_images.zig");
const card = @import("activity_card.zig");
const annotate = @import("image_annotate.zig");
const tooltip = @import("view_tooltip.zig");
const activate = @import("control_behavior.zig").activate;
const github = @import("github_images.zig");

/// Where a pressed picture sits: its node this frame, its corners, and the
/// card whose pictures Left and Right step through (0: none).
pub const Origin = struct {
    /// The picture's own box: what it grows from and shrinks back into.
    node: u32,
    /// The control a press reached, when it isn't the box itself (a
    /// thumbnail's 32 px target): focus returns there, and its painted,
    /// clipped rect says how much of the picture is on screen.
    control: ?u32 = null,
    radius: f32 = 0,
    group: u64 = 0,
};

/// What the viewer drew this frame (tests read it; the close reads `image`).
pub const Drawn = struct {
    image: ?ui.Rect = null,
    part: [4]f32 = .{ 0, 0, 1, 1 },
    scrim: ?ui.Rect = null,
    close: ?ui.Rect = null,
    bar: ?ui.Rect = null,
};

/// A picture Left and Right can step to, as drawn this frame.
const Sibling = struct { id: u64, anchor: u64, radius: f32, image: *images.Image };
pub const max_siblings = 48;

const Drag = struct { last: ui.Point, moved: f32 };

/// Which cache holds the picture: the chat's own (pinned as
/// `attachments.images.preview`), or the GitHub pane's (its `preview_entry`).
pub const Kind = enum { attachment, github };

pub const State = struct {
    kind: Kind = .attachment,
    /// A GitHub picture's name (its alt text), for the bar.
    name_buf: [160]u8 = undefined,
    name_len: usize = 0,
    motion: zoom.State = .{},
    /// The pressed picture's node id: where it grows from and goes back to.
    source: u64 = 0,
    /// The control that opened it: focus goes back there.
    anchor: u64 = 0,
    source_radius: f32 = 0,
    /// Its rect when last seen on screen, for a close that loses it.
    last_source: ?ui.Rect = null,
    group: u64 = 0,
    /// Screen pixels per picture pixel; 0 follows the fit (and the window).
    scale: f32 = 0,
    center: ui.Point = .{ .x = 0.5, .y = 0.5 },
    drag: ?Drag = null,
    focus: @import("preview_focus.zig").State = .{},
    step_request: ?zoom.Direction = null,
    drawn: Drawn = .{},
    siblings: [max_siblings]Sibling = undefined,
    sibling_count: usize = 0,
    sibling_frame: u64 = std.math.maxInt(u64),

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        _ = gpa;
        s.* = .{};
    }
};

/// The colours the viewer paints with, from the theme's roles. The scrim
/// dims (ink in Light, black in Dark) and lets the chat show faintly; the
/// close disc and the bar are opaque, so their words and glyphs read the
/// same over any picture.
pub const Palette = struct {
    scrim: ui.Color,
    close_fill: ui.Color,
    close_edge: ui.Color,
    close_glyph: ui.Color,
    bar_fill: ui.Color,
    bar_edge: ui.Color,
    bar_text: ui.Color,
    bar_muted: ui.Color,
};

pub fn palette(k: theme.Colors) Palette {
    const fill = solid(if (k.dark) k.raised else k.background);
    return .{
        .scrim = ui.Color.hex(0x000000).alpha(0.90),
        .close_fill = fill,
        // Dark's disc is near the scrim's black: a muted ring draws its edge.
        // Light's paper disc stands off the dimmed ground by itself.
        .close_edge = if (k.dark) solid(k.muted) else fill,
        .close_glyph = solid(k.text),
        .bar_fill = fill,
        .bar_edge = if (k.dark) solid(k.border_strong) else solid(k.border),
        .bar_text = solid(k.text),
        .bar_muted = solid(k.muted),
    };
}

fn solid(c: ui.Color) ui.Color {
    var out = c;
    out.a = 1;
    return out;
}

const bar_h: f32 = 40;
const bar_inset: f32 = 12;
const button: f32 = 32;
const pin_list_h: f32 = 92;
const pin_footer_h: f32 = 28;
const panel_pad: f32 = 10;
const panel_h: f32 = pin_list_h + pin_footer_h + 6 + 2 * panel_pad;
const panel_gap: f32 = 8;

/// Up from the press, through the first frame it closes: it owns the
/// pointer and the keyboard while interactive.
pub fn visible(a: *const App) bool {
    return a.view.image_zoom.motion.phase != .closed;
}

fn reduced(c: *const ui.Context) bool {
    return c.reduced_motion or c.reduce_motion;
}

/// The bytes the viewer draws: the original when it is small in bytes and
/// pixels, else the worker's larger copy, else (while that is on its way)
/// the thumbnail's; never a large original on the UI thread.
fn drawable(image: *images.Image) ?struct { bytes: []const u8, tag: []const u8 } {
    if (image.status != .ready or image.bytes.items.len == 0) return null;
    const orig = card.original(image.bytes.items);
    return switch (card.previewSourceFor(.ready, orig, image.large.items.len)) {
        .original => .{ .bytes = image.bytes.items, .tag = "original" },
        .large => .{ .bytes = image.large.items, .tag = "large" },
        .none => if (image.preview.items.len > 0) .{ .bytes = image.preview.items, .tag = "preview" } else null,
    };
}

fn natural(c: *ui.Context, image: *images.Image) ?zoom.Size {
    const s = ui.imageSize(c, c.print("zoom-size:{s}:{s}:{x}", .{ image.device, image.path, image.content_hash }), image.bytes.items) orelse return null;
    return .{ .w = s.w, .h = s.h };
}

/// Whether `image` can be enlarged now (`image_zoom.pressAction`'s "has a
/// picture"): loaded, with bytes the UI thread may draw.
pub fn canOpen(c: *ui.Context, image: ?*images.Image) bool {
    const im = image orelse return false;
    return drawable(im) != null and natural(c, im) != null;
}

/// Records a picture drawn this frame that Left and Right can step to.
pub fn observe(c: *ui.Context, a: *App, chat_id: ?[]const u8, image: *images.Image, origin: Origin) void {
    const s = &a.view.image_zoom;
    // Unrelated cards must never consume the active group's slots.
    if (!s.motion.interactive() or origin.group == 0 or origin.group != s.group) return;
    const chat = chat_id orelse return;
    if (!std.mem.eql(u8, chat, a.attachments.images.preview_chat orelse return)) return;
    if (s.sibling_frame != c.frame) {
        s.sibling_frame = c.frame;
        s.sibling_count = 0;
    }
    if (s.sibling_count >= max_siblings or !canOpen(c, image)) return;
    const id = c.node(origin.node).id;
    for (s.siblings[0..s.sibling_count]) |sib| if (sib.id == id) return;
    s.siblings[s.sibling_count] = .{ .id = id, .anchor = c.node(origin.control orelse origin.node).id, .radius = origin.radius, .image = image };
    s.sibling_count += 1;
}

/// Pins `image` for the viewer: the cache keeps it while it is up.
fn pin(a: *App, chat: []const u8, image: *images.Image) bool {
    const cache = &a.attachments.images;
    if (cache.preview == image and cache.preview_chat != null and std.mem.eql(u8, cache.preview_chat.?, chat)) return true;
    const owner = a.gpa.dupe(u8, chat) catch return false;
    if (cache.preview_chat) |old| a.gpa.free(old);
    cache.preview = image;
    cache.preview_chat = owner;
    return true;
}

fn unpin(a: *App) void {
    a.panels.github_repository.images.preview_entry = null;
    const cache = &a.attachments.images;
    cache.preview = null;
    if (cache.preview_chat) |chat| a.gpa.free(chat);
    cache.preview_chat = null;
    cache.annotate.reset();
    cache.copy_status = .none;
    cache.copy_until = 0;
}

fn resetView(s: *State) void {
    s.step_request = null;
    s.scale = 0;
    s.center = .{ .x = 0.5, .y = 0.5 };
    s.drag = null;
}

/// Enlarges `image` out of the picture drawn at `origin.node`. A picture
/// that can't be shown (gone, refused, no copy the UI thread may draw)
/// opens nothing.
pub fn open(c: *ui.Context, a: *App, chat_id: ?[]const u8, image: *images.Image, origin: Origin) void {
    const chat = chat_id orelse return;
    if (zoom.pressAction(.picture, canOpen(c, image)) != .enlarge) return;
    const s = &a.view.image_zoom;
    const id = c.node(origin.node).id;
    const anchor = c.node(origin.control orelse origin.node).id;
    const cache = &a.attachments.images;
    const again = s.motion.phase != .closed and cache.preview == image and s.source == id;
    if (!again or s.kind != .attachment) {
        a.panels.github_repository.images.preview_entry = null;
        s.kind = .attachment;
        if (!pin(a, chat, image)) return;
        cache.annotate.reset();
        cache.copy_status = .none;
        cache.copy_until = 0;
        resetView(s);
        s.focus = .{};
        s.motion = .{};
        s.last_source = null;
    }
    // The pressed picture is where focus comes back to.
    if (std.mem.indexOfScalar(u64, c.focusable_ids.items, anchor) != null or std.mem.indexOfScalar(u64, c.last_focusable_ids.items, anchor) != null) c.focus = anchor;
    s.source = id;
    s.anchor = anchor;
    s.source_radius = origin.radius;
    s.group = origin.group;
    s.motion.open(c.time, c.motion_scheme, reduced(c));
    @import("view.zig").closeTransientPopovers(a);
    c.changed = true;
    c.animationFrame();
    a.redraw();
}

/// Opens `image` at its size with no picture to grow from (it fades in).
pub fn openStill(a: *App, chat_id: ?[]const u8, image: *images.Image) void {
    const chat = chat_id orelse return;
    if (image.status != .ready or image.bytes.items.len == 0) return;
    if (!pin(a, chat, image)) return;
    const s = &a.view.image_zoom;
    s.kind = .attachment;
    resetView(s);
    s.focus = .{};
    s.source = 0;
    s.anchor = 0;
    s.last_source = null;
    s.group = 0;
    s.motion = .{ .phase = .open, .from = 1, .to = 1 };
    a.attachments.images.annotate.reset();
    a.redraw();
}

/// Enlarges a GitHub pane's picture (a description's or a comment's) out of
/// the picture drawn at `origin.node`.
pub fn openGithub(c: *ui.Context, a: *App, entry: *github.Entry, alt: []const u8, origin: Origin) void {
    if (entry.retired or entry.status.load(.acquire) != .ready or entry.bytes.len == 0) return;
    const s = &a.view.image_zoom;
    const gh = &a.panels.github_repository.images;
    const id = c.node(origin.node).id;
    const anchor = c.node(origin.control orelse origin.node).id;
    const again = s.motion.phase != .closed and s.kind == .github and gh.preview_entry == entry and s.source == id;
    if (!again) {
        unpin(a);
        gh.preview_entry = entry;
        s.kind = .github;
        const name = if (alt.len > 0) alt else @import("file_icons.zig").basename(entry.url);
        s.name_len = @min(name.len, s.name_buf.len);
        @memcpy(s.name_buf[0..s.name_len], name[0..s.name_len]);
        resetView(s);
        s.focus = .{};
        s.motion = .{};
        s.last_source = null;
    }
    if (std.mem.indexOfScalar(u64, c.focusable_ids.items, anchor) != null or std.mem.indexOfScalar(u64, c.last_focusable_ids.items, anchor) != null) c.focus = anchor;
    s.source = id;
    s.anchor = anchor;
    s.source_radius = origin.radius;
    s.group = 0;
    s.motion.open(c.time, c.motion_scheme, reduced(c));
    @import("view.zig").closeTransientPopovers(a);
    c.changed = true;
    c.animationFrame();
    a.redraw();
}

/// The picture the viewer shows this frame: what to draw, under which
/// key, its own size and name, and the chat picture behind it if it is one.
const Shown = struct {
    bytes: []const u8,
    key: []const u8,
    original: []const u8,
    natural: zoom.Size,
    name: []const u8,
    attachment: ?*images.Image = null,
    chat: []const u8 = "",
};

fn shown(c: *ui.Context, a: *App) ?Shown {
    const s = &a.view.image_zoom;
    switch (s.kind) {
        .attachment => {
            const cache = &a.attachments.images;
            const image = cache.preview orelse return null;
            const chat = cache.preview_chat orelse return null;
            // Keep it fresh in the cache (it is pinned besides).
            _ = images.getDevice(a, image.device, image.path);
            const pic = drawable(image) orelse return null;
            return .{
                .bytes = pic.bytes,
                .key = c.print("tool-preview:{s}:{s}:{x}:{s}", .{ image.device, image.path, image.content_hash, pic.tag }),
                .original = image.bytes.items,
                .natural = natural(c, image) orelse return null,
                .name = @import("file_icons.zig").basename(image.path),
                .attachment = image,
                .chat = chat,
            };
        },
        .github => {
            const e = a.panels.github_repository.images.preview_entry orelse return null;
            if (e.retired or e.status.load(.acquire) != .ready) return null;
            // The pane's own key for it: the texture it already drew.
            const key = c.print("github-image:{x}:{x}", .{ std.hash.Wyhash.hash(0, e.url), e.hash });
            const size = ui.imageSize(c, key, e.bytes) orelse return null;
            return .{ .bytes = e.bytes, .key = key, .original = e.bytes, .natural = .{ .w = size.w, .h = size.h }, .name = s.name_buf[0..s.name_len] };
        },
    }
}

/// Gone at once, no animation: the app is quitting, or the picture is.
pub fn closeNow(a: *App) void {
    const s = &a.view.image_zoom;
    s.step_request = null;
    s.motion = .{};
    s.drawn = .{};
    s.focus = .{};
    s.drag = null;
    unpin(a);
    a.redraw();
}

/// Starts the close: back into the source if at least half of it is on
/// screen, else a fade where it is. Focus goes back to the source.
fn startClose(c: *ui.Context, a: *App) void {
    const s = &a.view.image_zoom;
    if (!s.motion.interactive()) return;
    s.step_request = null;
    const to = zoom.closeTo(fullRect(c, s.source), visibleRect(c, s.source, s.anchor));
    s.focus.restore(c);
    s.drag = null;
    s.motion.close(c.time, c.motion_scheme, reduced(c), to);
    if (s.motion.phase == .closed) {
        s.drawn = .{};
        unpin(a);
    }
    c.changed = true;
    c.animationFrame();
    a.redraw();
}

fn fullRect(c: *ui.Context, id: u64) ?ui.Rect {
    if (id == 0) return null;
    return c.rects.get(id);
}

/// The source's on-screen part, as its control was last painted (clipped
/// by its scroll box); null when it wasn't painted (culled, folded away,
/// another chat).
fn visibleRect(c: *ui.Context, id: u64, anchor: u64) ?ui.Rect {
    const full = fullRect(c, id) orelse return null;
    const painted = for (c.hits.items) |h| {
        if (h.id == anchor and !h.scroll and !h.wheel) break h.rect;
    } else return null;
    const x0 = @max(full.x, painted.x);
    const y0 = @max(full.y, painted.y);
    const x1 = @min(full.x + full.w, painted.x + painted.w);
    const y1 = @min(full.y + full.h, painted.y + painted.h);
    if (x1 <= x0 or y1 <= y0) return null;
    return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
}

fn keyOf(c: *ui.Context) zoom.Key {
    if (c.input.key) |key| return switch (key) {
        .escape => .escape,
        .left => .left,
        .right => .right,
        .enter => .enter,
        .tab => .tab,
        else => .other,
    };
    return .other;
}

/// First, before the workspace's shortcuts: while the picture is up the
/// keyboard is its own. Esc leaves a note, then annotate mode, then the
/// viewer; Left and Right step through the card's pictures; Tab stays in
/// its controls; nothing reaches the composer or the transcript.
pub fn keys(c: *ui.Context, a: *App) bool {
    const s = &a.view.image_zoom;
    if (!s.motion.interactive()) return false;
    const cache = &a.attachments.images;
    const editing = cache.annotate.hasFocus(c.focus);
    if (!editing) s.focus.keys(c);
    if (c.shortcut(.{ .key = ui.Shortcut.escape }) or c.input.key == .escape) {
        c.input.key = null;
        if (editing) {
            c.focus = 0;
            c.changed = true;
        } else if (cache.annotate.active) {
            cache.annotate.active = false;
        } else startClose(c, a);
        a.redraw();
        return true;
    }
    if (editing) return true;
    const left = c.shortcut(.{ .key = ui.Shortcut.left });
    const right = c.shortcut(.{ .key = ui.Shortcut.right });
    const action: zoom.KeyAction = if (left) .previous else if (right) .next else zoom.keyAction(s.motion.phase, keyOf(c));
    switch (action) {
        .previous, .next => {
            c.input.key = null;
            s.step_request = if (action == .previous) .previous else .next;
            a.redraw();
        },
        // The focused control's own activation, and the scope's Tab.
        .activate, .cycle, .pass => {},
        .close => startClose(c, a),
        .swallow => {
            if (c.input.key != null and c.input.key.? != .escape) c.input.key = null;
            if (c.input.shortcut) |sc| if (sc.key != ' ' and sc.key != ui.Shortcut.enter and sc.key != ui.Shortcut.tab) {
                c.shortcut_taken = true;
                c.input.shortcut = null;
            };
        },
    }
    return true;
}

/// The keyboard and the side buttons see the same order, limits and
/// availability. Never follow a thumbnail pointer from a previous frame.
fn neighbour(c: *const ui.Context, s: *const State, dir: zoom.Direction) ?Sibling {
    if (s.kind != .attachment or s.group == 0 or s.sibling_frame != c.frame) return null;
    const group = s.siblings[0..s.sibling_count];
    for (group, 0..) |sib, at| {
        if (sib.id == s.source) return group[zoom.step(group.len, at, dir) orelse return null];
    }
    return null;
}

fn stepTo(c: *ui.Context, a: *App, dir: zoom.Direction) void {
    const s = &a.view.image_zoom;
    const next = neighbour(c, s, dir) orelse return;
    const cache = &a.attachments.images;
    // observe accepts only this pinned chat. A button press can rebuild
    // the frame and reset its arena, so never borrow a row's chat slice.
    if (cache.preview_chat == null) return;
    cache.preview = next.image;
    cache.annotate.reset();
    cache.copy_status = .none;
    resetView(s);
    s.source = next.id;
    s.anchor = next.anchor;
    s.source_radius = next.radius;
    s.last_source = null;
    // The origin moves with it, so focus returns to the picture showing.
    s.focus.origin = next.anchor;
}

pub fn draw(c: *ui.Context, a: *App, k: theme.Colors) void {
    const s = &a.view.image_zoom;
    // NanoUI can rebuild the tree several times with one frame number.
    // Consume only the pictures actually present in each build pass.
    defer s.sibling_frame = std.math.maxInt(u64);
    if (s.motion.phase == .closed) {
        s.drawn = .{};
        return;
    }
    if (s.step_request) |dir| {
        s.step_request = null;
        stepTo(c, a, dir);
    }
    const cache = &a.attachments.images;
    const pic = shown(c, a) orelse return closeNow(a);
    const nat = pic.natural;
    const pal = palette(k);
    const window: ui.Rect = .{ .x = 0, .y = 0, .w = c.size.w, .h = c.size.h };
    const annotating = cache.annotate.active;
    var bounds = window;
    if (annotating) bounds.h = @max(0, bounds.h - panel_h - panel_gap);
    const fit = zoom.fitScale(nat, bounds);
    const scale = if (s.scale == 0) fit else zoom.clampScale(s.scale, fit);
    const v = zoom.view(nat, bounds, scale, s.center);
    s.center = v.center;

    const p = s.motion.tick(c.time);
    if (s.motion.phase == .closed) {
        s.drawn = .{};
        unpin(a);
        return;
    }
    if (s.motion.animating()) c.animationFrame();
    // Where it grows from or goes back to: the source as it is now, while
    // at least half of it shows.
    const full = fullRect(c, s.source);
    const seen = switch (zoom.closeTo(full, visibleRect(c, s.source, s.anchor))) {
        .shrink => |r| r,
        .fade => null,
    };
    if (seen) |r| s.last_source = r;
    const source: ?ui.Rect = if (s.motion.phase == .closing) (seen orelse s.last_source) else seen;
    const ps = zoom.pose(source, s.source_radius, v.rect, window, p, s.motion.fade);
    const r = ps.rect;
    const part = if (source != null and !s.motion.fade and p < 1) blk: {
        const q = std.math.clamp(p, 0, 1);
        if (@abs(scale - fit) < 1e-4) break :blk zoom.coverPart(nat, .{ .w = r.w, .h = r.h });
        const from = zoom.coverPart(nat, .{ .w = source.?.w, .h = source.?.h });
        var out: [4]f32 = undefined;
        for (&out, from, v.part) |*o, f, t| o.* = f + (t - f) * q;
        break :blk out;
    } else v.part;
    const live = s.motion.interactive();
    if (live) s.focus.begin(c);

    // The scrim: the chat dims behind it and takes no input.
    ui.key(c, "image-zoom-scrim");
    var scrim = ui.div(c).fixed().offset(0, 0).size(window.w, window.h).bg(pal.scrim.alpha(pal.scrim.a * ps.scrim)).layer(8);
    if (live) scrim = scrim.control().wheel();
    const scrim_clicked = live and scrim.clicked();
    scrim.end();

    // The picture: the surface itself.
    ui.key(c, "image-zoom-picture");
    var stage = ui.div(c).fixed().offset(r.x, r.y).size(@max(1, r.w), @max(1, r.h)).rounded(ps.radius).clip().layer(8);
    if (ps.image_alpha < 1) stage = stage.opacity(ps.image_alpha);
    if (live) stage = stage.control().wheel();
    c.addA11y(stage.index, .image, pic.name, "", false, true);
    _ = ui.image(c, .{
        .key = pic.key,
        .source = .{ .encoded = pic.bytes },
        .box = .{ .w = @max(1, r.w), .h = @max(1, r.h) },
        .part = part,
        .radius = ps.radius,
    });
    var stage_release = false;
    if (live) {
        const it = stage.interaction();
        if (it.hovered) {
            c.wants_wheel = true;
            const factor = @exp(std.math.clamp(c.input.scroll.y * 0.006, -2, 2)) * c.input.zoom;
            if (std.math.isFinite(factor) and factor > 0 and factor != 1) {
                const to = zoom.clampScale(scale * factor, fit);
                s.center = zoom.zoomAt(nat, bounds, scale, v.center, to, c.input.mouse);
                s.scale = to;
                c.changed = true;
                a.redraw();
            }
            if (c.input.pressed) s.drag = .{ .last = c.input.mouse, .moved = 0 };
        }
        if (s.drag) |*d| {
            const dx = c.input.mouse.x - d.last.x;
            const dy = c.input.mouse.y - d.last.y;
            if (dx != 0 or dy != 0) {
                d.moved += @abs(dx) + @abs(dy);
                if (scale > fit + 1e-4 and !annotating) s.center = zoom.pan(nat, bounds, scale, s.center, dx, dy);
                d.last = c.input.mouse;
                c.changed = true;
            }
        }
        stage_release = it.clicked;
        if (annotating) pins(c, a, k, r, part);
    }
    stage.end();
    if (live and stage_release) {
        const moved = if (s.drag) |d| d.moved else 0;
        switch (zoom.imageRelease(annotating, moved)) {
            .close => startClose(c, a),
            .pin => dropPin(c, a, r, part),
            .nothing => {},
        }
    }
    if (!c.input.down) s.drag = null;

    s.drawn = .{ .image = r, .part = part, .scrim = window };
    if (live) {
        // The chrome comes in with the scrim, never ahead of it.
        const chrome = std.math.clamp(ps.scrim, 0, 1);
        closeControl(c, a, k, pal, window, chrome);
        galleryControls(c, a, k, pal, bounds, chrome);
        bar(c, a, k, pal, window, pic, scale, fit, v, chrome);
        if (annotating) if (pic.attachment) |image| annotatePanel(c, a, k, pal, window, image);
    }
    if (scrim_clicked and s.motion.interactive()) startClose(c, a);
}

/// Place the arrows entirely in the 64 pt viewing margins, even while
/// zoomed or annotating. Changing pictures never moves the pointer target.
fn galleryControls(c: *ui.Context, a: *App, k: theme.Colors, pal: Palette, bounds: ui.Rect, alpha: f32) void {
    const s = &a.view.image_zoom;
    const side: f32 = 40;
    const inset = (zoom.margin - side) / 2;
    const y = bounds.y + (bounds.h - side) / 2;
    if (bounds.w < 2 * zoom.margin or y < bounds.y + bar_h) return;
    for ([_]zoom.Direction{ .previous, .next }) |dir| {
        if (neighbour(c, s, dir) == null) continue;
        const back = dir == .previous;
        const x = bounds.x + if (back) inset else bounds.w - side - inset;
        const close = closeRect(a, bounds);
        if (!back and y < close.y + close.h + 4) continue;
        const label = if (back) "Previous image" else "Next image";
        ui.key(c, label);
        var b = ui.div(c).fixed().offset(x, y).size(side, side).center().roundedFull()
            .bg(pal.close_fill).border(pal.close_edge).borderW(1).layer(8);
        if (alpha < 0.999) b = b.opacity(alpha);
        b = b.hover(pal.close_fill.mix(pal.close_glyph, 0.1));
        b = tooltip.on(b, k, .{ .text = if (back) "Previous image (←)" else "Next image (→)", .delay = tooltip.frequent });
        b = kit.pressFeedback(b.control());
        const clicked = activate(c, b, k, label, true, false);
        s.focus.adopt(c, c.node(b.index).id);
        icons.icon(c, if (back) .@"arrow-left" else .@"arrow-right", 19, pal.close_glyph, 0);
        b.end();
        if (clicked) {
            s.step_request = dir;
            a.redraw();
        }
    }
}

/// The close control: a 32 px disc in the window's top right corner, on
/// its own opaque fill, named "Close", its tooltip naming Esc.
fn closeControl(c: *ui.Context, a: *App, k: theme.Colors, pal: Palette, window: ui.Rect, alpha: f32) void {
    const s = &a.view.image_zoom;
    const rect = closeRect(a, window);
    ui.key(c, "image-zoom-close");
    var b = ui.div(c).fixed().offset(rect.x, rect.y).size(rect.w, rect.h).center().roundedFull().bg(pal.close_fill).border(pal.close_edge).borderW(1).layer(8);
    if (alpha < 0.999) b = b.opacity(alpha);
    b = b.hover(pal.close_fill.mix(pal.close_glyph, 0.1));
    b = tooltip.on(b, k, .{ .text = zoom.close_tip, .delay = tooltip.frequent });
    b = kit.pressFeedback(b.control());
    const clicked = activate(c, b, k, "Close", true, false);
    s.focus.adopt(c, c.node(b.index).id);
    icons.icon(c, .close, 14, pal.close_glyph, 0);
    b.end();
    s.drawn.close = rect;
    if (clicked) startClose(c, a);
}

/// Where Close goes in this window: below the platform's own caption
/// buttons when it draws them (Windows, out of fullscreen).
pub fn closeRect(a: *const App, window: ui.Rect) ui.Rect {
    const chrome = @import("window_chrome.zig");
    const caption: f32 = if (chrome.trailing > 0 and !a.view.full_screen) caption_band else 0;
    return zoom.closeRect(window, caption);
}

/// The height of Windows' caption buttons (`window_chrome.buttons`).
const caption_band: f32 = 38;

/// One icon control in the bar: 32 px, its name and tooltip the same.
fn barButton(c: *ui.Context, a: *App, k: theme.Colors, pal: Palette, name: icons.Name, label: []const u8, enabled: bool, on: bool) bool {
    const s = &a.view.image_zoom;
    ui.key(c, label);
    var b = ui.div(c).row().size(button, button).center().roundedFull();
    if (name == .plus or name == .minus) b = b.bg(k.ink(if (k.dark) 0.09 else 0.055));
    if (on) b = b.bg(k.hover) else if (enabled) b = b.hover(pal.bar_fill.mix(pal.bar_text, 0.13));
    b = tooltip.on(b, k, .{ .text = label });
    if (enabled) b = kit.pressFeedback(b.control());
    const clicked = activate(c, b, k, label, enabled, on);
    if (enabled) s.focus.adopt(c, c.node(b.index).id);
    icons.icon(c, name, 16, if (enabled) pal.bar_text else pal.bar_muted.alpha(0.5), 0);
    b.end();
    return clicked;
}

fn divider(c: *ui.Context, pal: Palette) void {
    _ = c.leaf(.{ .width = .{ .px = 1 }, .height = .{ .px = 18 }, .background = pal.bar_edge }, .none, null);
}

/// The bar under the picture: its name and size, then the controls.
fn bar(c: *ui.Context, a: *App, k: theme.Colors, pal: Palette, window: ui.Rect, pic: Shown, scale: f32, fit: f32, v: zoom.View, alpha: f32) void {
    const nat = pic.natural;
    const s = &a.view.image_zoom;
    const cache = &a.attachments.images;
    const row_y = window.h - bar_inset - bar_h;
    // Reserve the controls first. Compact windows give up the size and
    // then the name before they clip a button, including while copying.
    const name_st = kit.style(c, kit.type_body, 16, .{ .color = pal.bar_text });
    const cap_st = kit.tabular(kit.style(c, kit.type_caption, 16, .{ .color = pal.bar_muted }));
    var buf: [96]u8 = undefined;
    const caption = c.print("{s}", .{card.previewCaption(&buf, @intFromFloat(nat.w), @intFromFloat(nat.h), pic.original.len)});
    const caption_width = c.text.width(caption, cap_st) + 20;
    const spare = window.w - 280 - @as(f32, if (cache.copy_status == .none) 0 else 96);
    const show_size = spare >= caption_width + 120;
    const show_name = spare >= 60;
    ui.key(c, "image-zoom-bar-row");
    var row = ui.div(c).fixed().offset(0, row_y).size(window.w, bar_h).row().center().layer(8);
    if (alpha < 0.999) row = row.opacity(alpha);
    defer row.end();
    ui.key(c, "image-zoom-bar");
    const pill = ui.div(c).row().h(bar_h).pl(if (show_name) 16 else 0).pr(4).gap(2).itemsCenter().roundedFull().bg(pal.bar_fill).border(pal.bar_edge).borderW(1).control();
    defer pill.end();
    // It takes the pointer between its controls: a click there is no
    // click on the scrim.
    _ = pill.interaction();
    if (c.rects.get(c.node(pill.index).id)) |r| s.drawn.bar = r else s.drawn.bar = .{ .x = 0, .y = row_y, .w = window.w, .h = bar_h };
    if (show_name) {
        const width = @min(260, spare - if (show_size) caption_width else 0);
        const name = @import("view_tool_rows.zig").middleEllipsized(c, pic.name, name_st, width);
        ui.text(c, name, name_st);
    }
    if (show_size) {
        const gap = ui.div(c).row().pl(8).pr(10).itemsCenter();
        defer gap.end();
        ui.text(c, caption, cap_st);
    }
    if (show_name) divider(c, pal);
    const room = ui.div(c).row().pl(4).gap(2).itemsCenter();
    defer room.end();
    const center_pt: ui.Point = .{ .x = v.rect.x + v.rect.w / 2, .y = v.rect.y + v.rect.h / 2 };
    const ceiling = @max(fit, zoom.max_scale);
    if (barButton(c, a, k, pal, .minus, "Zoom out", scale > fit + 1e-4, false)) {
        const to = zoom.clampScale(scale / zoom.zoom_step, fit);
        s.center = zoom.zoomAt(nat, v.rect, scale, v.center, to, center_pt);
        s.scale = if (@abs(to - fit) < 1e-4) 0 else to;
    }
    {
        // The percentage is the picture's own pixels; it toggles fit and
        // actual size, and says which it will do.
        const label = zoom.toggleLabel(scale, fit);
        const enabled = @abs(zoom.toggleScale(scale, fit) - scale) > 1e-4;
        ui.key(c, "image-zoom-percent");
        var b = ui.div(c).row().minW(52).h(button).px(6).center().roundedFull();
        if (enabled) b = kit.pressFeedback(b.hover(k.hover).control());
        b = tooltip.on(b, k, .{ .text = label });
        const clicked = activate(c, b, k, label, enabled, false);
        if (enabled) s.focus.adopt(c, c.node(b.index).id);
        ui.text(c, c.print("{d}%", .{zoom.percent(scale)}), kit.tabular(kit.style(c, kit.type_caption, 16, .{ .color = pal.bar_text })));
        b.end();
        if (clicked) {
            const to = zoom.toggleScale(scale, fit);
            s.scale = if (@abs(to - fit) < 1e-4) 0 else to;
            s.center = .{ .x = 0.5, .y = 0.5 };
        }
    }
    if (barButton(c, a, k, pal, .plus, "Zoom in", scale < ceiling - 1e-4, false)) {
        const to = zoom.clampScale(scale * zoom.zoom_step, fit);
        s.center = zoom.zoomAt(nat, v.rect, scale, v.center, to, center_pt);
        s.scale = to;
    }
    divider(c, pal);
    if (barButton(c, a, k, pal, .copy, "Copy image", true, false)) {
        if (c.clipboard.write_image(c.clipboard.ctx, pic.original)) {
            cache.copy_status = .copied;
            cache.copy_until = c.time + 2.0;
            c.frameIn(2.0);
        } else {
            cache.copy_status = .failed;
            cache.copy_until = c.time + 3.0;
            c.frameIn(3.0);
        }
    }
    // Annotating attaches the picture to the chat's draft, and the side
    // panel opens the chat's own files: both are for the chat's pictures.
    if (pic.attachment != null and barButton(c, a, k, pal, .pen, "Annotate", true, cache.annotate.active)) {
        cache.annotate.active = !cache.annotate.active;
        s.drag = null;
    }
    if (if (pic.attachment) |image| sidePanelPath(c, a, pic.chat, image) else null) |rel| {
        if (barButton(c, a, k, pal, .@"sidebar-minimalistic", "Open in side panel", true, false)) {
            const path = c.alloc().dupe(u8, rel) catch return;
            startClose(c, a);
            @import("app_files.zig").openFile(a, path);
        }
    }
    if (cache.copy_status != .none) {
        if (c.time >= cache.copy_until) {
            cache.copy_status = .none;
        } else {
            const msg = if (cache.copy_status == .copied) "Copied" else "Copy failed";
            const color = if (cache.copy_status == .copied) pal.bar_muted else k.danger;
            const slot = ui.div(c).row().px(8).itemsCenter();
            defer slot.end();
            ui.text(c, msg, kit.style(c, kit.type_caption, 16, .{ .color = color }));
        }
    }
}

/// The picture's path inside the open chat's checkout, which the side
/// panel can open; null for one elsewhere (an upload) or another chat's.
fn sidePanelPath(c: *ui.Context, a: *App, chat: []const u8, image: *images.Image) ?[]const u8 {
    const selected = a.selected orelse return null;
    if (!std.mem.eql(u8, selected, chat)) return null;
    const ch = a.findChat(chat) orelse return null;
    const cwd = ch.cwd orelse return null;
    return @import("tool_rows.zig").workspacePath(c.alloc(), cwd, image.path);
}

/// Annotate mode's numbered pins on the picture.
fn pins(c: *ui.Context, a: *App, k: theme.Colors, r: ui.Rect, part: [4]f32) void {
    const state = &a.attachments.images.annotate;
    const on_accent = k.onAccent();
    for (state.pins[0..state.count], 0..) |p, idx| {
        const pos = annotate.imageToScreen(.{ .x = p.x, .y = p.y }, r, part) orelse continue;
        ui.key(c, c.print("pin-marker-{d}", .{idx}));
        const badge = ui.div(c).absolute()
            .offset(std.math.clamp(pos.x - 11, 0, @max(0, r.w - 22)), std.math.clamp(pos.y - 11, 0, @max(0, r.h - 22)))
            .size(22, 22).center().roundedFull().bg(k.accent).border(k.background).borderW(1.5);
        ui.text(c, c.print("{d}", .{idx + 1}), .{ .size = 10.5, .weight = .semibold, .color = on_accent });
        badge.end();
    }
}

/// A click on the picture in annotate mode: focus an existing pin's note,
/// or drop a new pin.
fn dropPin(c: *ui.Context, a: *App, r: ui.Rect, part: [4]f32) void {
    const state = &a.attachments.images.annotate;
    for (state.pins[0..state.count], 0..) |p, idx| {
        const pos = annotate.imageToScreen(.{ .x = p.x, .y = p.y }, r, part) orelse continue;
        const dx = (c.input.mouse.x - r.x) - pos.x;
        const dy = (c.input.mouse.y - r.y) - pos.y;
        if (dx * dx + dy * dy <= 14 * 14) {
            state.focus_pin = idx;
            a.redraw();
            return;
        }
    }
    if (annotate.screenToImage(c.input.mouse, r, part)) |pt| {
        _ = state.addPin(pt.x, pt.y);
        a.redraw();
    }
}

/// Annotate mode's notes and their actions, on one floating card above
/// the bar. Its height holds from the first pin to the eighth.
fn annotatePanel(c: *ui.Context, a: *App, k: theme.Colors, pal: Palette, window: ui.Rect, image: *images.Image) void {
    const state = &a.attachments.images.annotate;
    const w = @min(520, @max(240, window.w - 2 * zoom.margin));
    const y = window.h - bar_inset - bar_h - panel_gap - panel_h;
    ui.key(c, "image-zoom-annotate");
    const panel = ui.div(c).fixed().offset((window.w - w) / 2, y).size(w, panel_h).column().p(panel_pad).gap(6).rounded(12).bg(pal.bar_fill).border(pal.bar_edge).borderW(1).control().layer(8);
    defer panel.end();
    _ = panel.interaction();
    if (state.count > 0) {
        drawPinNotes(c, a, k, state);
    } else {
        const empty = ui.div(c).row().wFull().h(pin_list_h).center();
        ui.text(c, "Click the picture to drop a numbered pin.", kit.style(c, kit.type_body, 16, .{ .color = pal.bar_muted }));
        empty.end();
    }
    const footer = ui.div(c).row().wFull().h(pin_footer_h).gap(6).itemsCenter();
    defer footer.end();
    const count_label = if (state.count == 0)
        "No pins yet"
    else
        c.print("{d} {s}", .{ state.count, if (state.count == 1) "pin" else "pins" });
    ui.text(c, count_label, kit.tabular(kit.style(c, kit.type_caption, 16, .{ .color = pal.bar_muted })));
    ui.spacer(c);
    if (state.count > 0) {
        if (textButton(c, a, k, "Undo", false)) {
            state.undo();
            a.redraw();
        }
        if (textButton(c, a, k, "Clear", false)) {
            state.clearPins();
            a.redraw();
        }
        if (textButton(c, a, k, c.print("Send feedback ({d})", .{state.count}), true)) sendFeedback(c, a, image);
    }
}

fn textButton(c: *ui.Context, a: *App, k: theme.Colors, label: []const u8, accent: bool) bool {
    ui.key(c, label);
    var b = ui.div(c).row().h(26).px(8).itemsCenter().rounded(6).control();
    b = if (accent) b.bg(k.accent) else b.hover(k.hover);
    defer b.end();
    const clicked = activate(c, b, k, label, true, false);
    a.view.image_zoom.focus.adopt(c, c.node(b.index).id);
    ui.text(c, label, kit.style(c, kit.type_caption, 16, .{ .weight = if (accent) .medium else .regular, .color = if (accent) k.onAccent() else k.text }));
    return clicked;
}

fn drawPinNotes(c: *ui.Context, a: *App, k: theme.Colors, state: *annotate.State) void {
    const list = ui.div(c).column().wFull().h(pin_list_h).gap(6).scrollY();
    defer list.end();
    const on_accent = k.onAccent();
    var remove_idx: ?usize = null;
    for (state.pins[0..state.count], 0..) |*p, idx| {
        ui.key(c, c.print("pin-row-{d}", .{idx}));
        const row = ui.div(c).row().wFull().h(28).gap(6).itemsCenter();
        defer row.end();
        const num = ui.div(c).row().size(20, 20).center().roundedFull().bg(k.accent);
        ui.text(c, c.print("{d}", .{idx + 1}), .{ .size = 10, .weight = .semibold, .color = on_accent });
        num.end();
        const px: u32 = @intFromFloat(@round(p.x * 100));
        const py: u32 = @intFromFloat(@round(p.y * 100));
        ui.text(c, c.print("({d}%, {d}%)", .{ px, py }), kit.tabular(kit.style(c, kit.type_caption, 16, .{ .color = k.muted })));
        const field_box = ui.div(c).row().grow().w(0).h(26).px(8).itemsCenter().rounded(6)
            .bg(k.ink(if (k.dark) 0.06 else 0.045)).border(k.border).borderW(1);
        ui.key(c, c.print("pin-note-{d}", .{idx}));
        const fid = c.peekId(null);
        p.field_id = fid;
        if (state.focus_pin) |fp| if (fp == idx) {
            c.focus = fid;
            c.changed = true;
            state.focus_pin = null;
        };
        _ = ui.textField(c, &p.note, .{
            .placeholder = "Note for this pin",
            .placeholder_color = k.faint,
            .width = .fill,
            .bare = true,
            .size = 12,
            .line_height = 18,
        });
        field_box.end();
        ui.key(c, c.print("pin-del-{d}", .{idx}));
        var del = ui.div(c).row().size(26, 26).center().rounded(6).hover(k.hover).control();
        del = tooltip.on(del, k, .{ .text = "Remove pin" });
        const removed = activate(c, del, k, "Remove pin", true, false);
        icons.icon(c, .close, 12, k.muted, 0);
        if (removed) remove_idx = idx;
        del.end();
    }
    if (remove_idx) |idx| {
        state.removePin(idx);
        a.redraw();
    }
}

fn sendFeedback(c: *ui.Context, a: *App, image: *images.Image) void {
    const cache = &a.attachments.images;
    const formatted = annotate.formatFeedback(a.gpa, image.path, cache.annotate.pins[0..cache.annotate.count]) catch return;
    defer a.gpa.free(formatted);
    @import("app_attachments.zig").attachExisting(a, image.path) catch {};
    const current = std.mem.trim(u8, a.composer.text(), " \t\r\n");
    if (current.len == 0) {
        a.composer.set(formatted);
    } else {
        const joined = std.fmt.allocPrint(a.gpa, "{s}\n\n{s}", .{ current, formatted }) catch return;
        defer a.gpa.free(joined);
        a.composer.set(joined);
    }
    cache.annotate.active = false;
    startClose(c, a);
    a.view.focus_composer = true;
}

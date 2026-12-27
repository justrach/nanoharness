//! An agent's Markdown, drawn: paragraphs with bold, italics, inline code
//! and links in place; headings; lists with hanging markers and task
//! boxes; quotes with a bar; tables in a grid; code in a panel with its
//! language, syntax colors and a copy button. After nanoterm's
//! view_markdown.zig (markdown.zig, markdown_html.zig and highlight.zig
//! are nanoterm's, unchanged). Reply pictures use the containing chat's
//! host-jailed attachment loader; unavailable sources retain their alt text.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const hl = @import("highlight.zig");
const md = @import("markdown.zig");
const cache_mod = @import("markdown_cache.zig");
var active_cache: ?*cache_mod.Cache = null;
/// The live part being drawn, whose parse lasts while its text is unchanged.
var active_stream: ?*cache_mod.Stream.Slot = null;
const kit = @import("view_kit.zig");
const icons = @import("icons.zig");
const veil_mod = @import("veil.zig");

/// Share the prose line box with the transcript's cold-row estimates.
pub const prose_line: f32 = 24;
var body: ui.TextStyle = .{ .size = 15, .line_height = prose_line, .wrap = true };

/// The colors of the Markdown being drawn (the UI thread draws one at a time).
var k: theme.Colors = theme.fallback(true);
const LinkOwner = struct { app: *@import("app.zig").App, parent: []const u8 };
var link_owner: ?LinkOwner = null;
var active_veil: ?*veil_mod.RowVeil = null;
var active_streaming: bool = false;
var transcript_commands: bool = false;
var veil_now_ms: f64 = 0;
var current_elem_ix: usize = 0;
var provider_mode: bool = false;
var github_images_app: ?*@import("app.zig").App = null;
var mermaid_source_ids: [32]u64 = @splat(0);
var mermaid_source_len: usize = 0;

fn mermaidShowsSource(id: u64) bool {
    for (mermaid_source_ids[0..mermaid_source_len]) |k_id| if (k_id == id) return true;
    return false;
}

fn toggleMermaidSource(id: u64) void {
    for (mermaid_source_ids[0..mermaid_source_len], 0..) |k_id, i| {
        if (k_id == id) {
            mermaid_source_ids[i] = mermaid_source_ids[mermaid_source_len - 1];
            mermaid_source_len -= 1;
            return;
        }
    }
    if (mermaid_source_len < mermaid_source_ids.len) {
        mermaid_source_ids[mermaid_source_len] = id;
        mermaid_source_len += 1;
    } else {
        mermaid_source_ids[0] = id;
    }
}

/// A transcript or workspace preview keeps links in its containing chat,
/// including when a subagent is drawn beside it.
pub fn withLinks(c: *ui.Context, colors: theme.Colors, src: []const u8, a: *@import("app.zig").App, parent: ?[]const u8) void {
    withLinksVeil(c, colors, src, a, parent, null, false);
}

/// Only a finished agent reply can offer to run a code fence.
pub fn withCommandBlocks(
    c: *ui.Context,
    colors: theme.Colors,
    src: []const u8,
    a: *@import("app.zig").App,
    parent: ?[]const u8,
    row_veil: ?*veil_mod.RowVeil,
) void {
    const previous = transcript_commands;
    transcript_commands = true;
    defer transcript_commands = previous;
    withLinksVeil(c, colors, src, a, parent, row_veil, false);
}

/// Draws Markdown `src` with optional streaming fade-in veil and live
/// inline-mark balancing. A streaming part is told apart from others by its
/// chat and its text buffer; `withStreamKey` names it exactly.
pub fn withLinksVeil(
    c: *ui.Context,
    colors: theme.Colors,
    src: []const u8,
    a: *@import("app.zig").App,
    parent: ?[]const u8,
    row_veil: ?*veil_mod.RowVeil,
    streaming: bool,
) void {
    var h = std.hash.Wyhash.init(0x5354_5245_414d);
    h.update(parent orelse "");
    h.update(std.mem.asBytes(&@intFromPtr(src.ptr)));
    withStreamKey(c, colors, src, a, parent, row_veil, streaming, h.final());
}

/// `withLinksVeil` for the live part `stream_key` (`tool_ui_state.key`).
pub fn withStreamKey(
    c: *ui.Context,
    colors: theme.Colors,
    src: []const u8,
    a: *@import("app.zig").App,
    parent: ?[]const u8,
    row_veil: ?*veil_mod.RowVeil,
    streaming: bool,
    stream_key: u64,
) void {
    const old_cache = active_cache;
    const old_stream = active_stream;
    // Prefixes (including code fences) never enter the settled cache: a live
    // part keeps its own last parse while its text is unchanged.
    active_stream = if (streaming) a.markdown_stream.slot(a.gpa, stream_key, src) else null;
    active_cache = if (active_stream) |s| &s.cache else if (streaming) null else &a.markdown_cache;
    defer active_cache = old_cache;
    defer active_stream = old_stream;
    const old_owner = link_owner;
    const old_veil = active_veil;
    const old_streaming = active_streaming;
    const old_now = veil_now_ms;
    const old_elem = current_elem_ix;
    defer {
        link_owner = old_owner;
        active_veil = old_veil;
        active_streaming = old_streaming;
        veil_now_ms = old_now;
        current_elem_ix = old_elem;
    }
    link_owner = if (parent) |p| .{ .app = a, .parent = p } else null;
    active_veil = row_veil;
    active_streaming = streaming and !a.offscreen;
    veil_now_ms = c.time * 1000.0;
    current_elem_ix = 0;
    // A live part's text can grow before this frame is painted: parse a copy
    // (a stream slot copies it only when it changed).
    const frame_src = if (streaming and active_stream == null) c.alloc().dupe(u8, src) catch return else src;
    markdown(c, colors, frame_src, &a.view.copy_feedback);
}

/// A live part's blocks: the slot's while its text is unchanged, else parsed
/// once from a copy of this frame's text and kept for the next frames.
fn streamBlocks(c: *ui.Context, s: *cache_mod.Stream.Slot, src: []const u8, palette: md.Palette) []const md.Block {
    if (s.blocks) |b| if (std.meta.eql(s.palette, palette)) return b;
    const owned = c.alloc().dupe(u8, src) catch return &.{};
    const src_in = if (active_streaming) veil_mod.balanceStreamingMarkdown(c.alloc(), owned) else owned;
    const blocks = s.cache.parse(c.gpa, c.alloc(), src_in, palette);
    if (s.cache.holds(blocks)) {
        s.blocks = blocks;
        s.palette = palette;
    }
    return blocks;
}

/// Native provider prose, without transcript or navigation capabilities.
/// Cached parses remain immutable: only the rendered inline views lose their
/// image/link metadata, retaining selectable labels, alt text and formatting.
/// Opening the canonical provider page belongs to the caller's explicit action.
pub fn providerMarkdown(c: *ui.Context, colors: theme.Colors, src: []const u8, a: *@import("app.zig").App) void {
    const old_cache = active_cache;
    const old_stream = active_stream;
    defer active_stream = old_stream;
    active_stream = null;
    const old_owner = link_owner;
    const old_veil = active_veil;
    const old_streaming = active_streaming;
    const old_now = veil_now_ms;
    const old_elem = current_elem_ix;
    const old_mode = provider_mode;
    const old_colors = k;
    const old_body = body;
    defer {
        active_cache = old_cache;
        link_owner = old_owner;
        active_veil = old_veil;
        active_streaming = old_streaming;
        veil_now_ms = old_now;
        current_elem_ix = old_elem;
        provider_mode = old_mode;
        k = old_colors;
        body = old_body;
    }
    active_cache = &a.markdown_cache;
    link_owner = null;
    active_veil = null;
    active_streaming = false;
    veil_now_ms = 0;
    current_elem_ix = 0;
    provider_mode = true;
    markdown(c, colors, src, &a.view.copy_feedback);
}

/// GitHub descriptions/reviews may show bounded raster previews, but never
/// inherit transcript filesystem, RPC attachment or executable link authority.
pub fn githubMarkdown(c: *ui.Context, colors: theme.Colors, src: []const u8, a: *@import("app.zig").App) void {
    const old = github_images_app;
    github_images_app = a;
    defer github_images_app = old;
    providerMarkdown(c, colors, src, a);
}

/// Deterministic hierarchical veil element id so block/table mutations never
/// shift sibling ids and replay fades on previously finished blocks.
fn veilElemId(block_ix: usize, kind: u8, row_ix: usize, col_ix: usize) usize {
    var h = std.hash.Wyhash.init(0x5645_494c_4944);
    h.update(std.mem.asBytes(&block_ix));
    h.update(&.{kind});
    h.update(std.mem.asBytes(&row_ix));
    h.update(std.mem.asBytes(&col_ix));
    return @truncate(h.final());
}

/// Draws the Markdown `src`.
pub fn markdown(c: *ui.Context, colors: theme.Colors, src: []const u8, feedback: *kit.CopyFeedback) void {
    k = colors;
    body = kit.style(c, 15, prose_line, .{ .wrap = true });
    const palette = inlinePalette(k);
    const blocks = if (active_stream) |s| streamBlocks(c, s, src, palette) else blk: {
        const src_in = if (active_streaming) veil_mod.balanceStreamingMarkdown(c.alloc(), src) else src;
        break :blk if (active_cache) |cache| cache.parse(c.gpa, c.alloc(), src_in, palette) else md.parse(c.alloc(), src_in, palette);
    };
    const col = ui.div(c).column().wFull();
    c.node(col.index).style.selectable = true;
    if (active_veil) |v| if (v.elapsed_ms) |ms| {
        c.node(col.index).style.opacity = 0.35 + 0.65 * veil_mod.arrivalOpacity(ms / veil_mod.word_fade_ms);
    };
    defer col.end();
    // The widest marker at each depth (the parser caps it at 6) of the run
    // of list items being drawn, code in its items included: a run hangs
    // its text on one edge per depth, clear of its widest marker.
    // `text_x`: that edge, for the code in an item.
    var run_widest: [md.max_list_depth + 1]f32 = @splat(0);
    var text_x: [md.max_list_depth + 1]f32 = @splat(0);
    for (blocks, 0..) |b, i| {
        if (i > 0) _ = c.leaf(.{ .height = .{ .px = blockGap(blocks[i - 1], b) } }, .none, null);
        if (b == .item and (i == 0 or !inList(blocks[i - 1]))) {
            run_widest = @splat(0);
            text_x = @splat(0);
            for (blocks[i..]) |next| {
                if (!inList(next)) break;
                if (next != .item) continue;
                const d = @min(next.item.depth, run_widest.len - 1);
                run_widest[d] = @max(run_widest[d], markerColumnWidth(c, next.item));
            }
        }
        current_elem_ix = veilElemId(i, 0, 0, 0);
        ui.key(c, c.print("md-{d}", .{i}));
        const widest = if (b == .item) run_widest[@min(b.item.depth, run_widest.len - 1)] else 0;
        if (b == .item) {
            const d = @min(b.item.depth, text_x.len - 1);
            text_x[d] = listItemGeometry(b.item.depth, markerWidth(c, b.item), widest).text_x;
        }
        const indent = blockIndent(b, &text_x);
        if (indent > 0) {
            const hang = ui.div(c).column().wFull().pl(indent);
            defer hang.end();
            block(c, b, i == 0, i, feedback, widest);
        } else block(c, b, i == 0, i, feedback, widest);
    }
    if (active_veil) |v| {
        v.finishSeeding();
        if (v.isFading()) {
            c.animationFrame();
            c.frameIn(1.0 / 120.0);
        }
    }
}

/// The colours inline marks take in a reply. Inline code is set apart by
/// its face: chip text on the chip wash (Light's amber chips; Codegraff
/// Dark the same idea in peach over a dark warm wash). Links read as body text.
pub fn inlinePalette(colors: theme.Colors) md.Palette {
    const code = if (colors.chip.a > 0) colors.chip else colors.accent;
    const code_bg = if (colors.chip_wash.a > 0) colors.chip_wash else colors.accent_wash;
    return .{ .code = code, .code_bg = code_bg, .link = colors.text, .muted = colors.muted };
}

/// Whether a block is part of a list's run: an item, or code in one.
fn inList(b: md.Block) bool {
    return b == .item or (b == .code and b.code.list_depth != null);
}

/// How far in from the paragraph's edge a block starts: code in a list
/// item on that item's text edge (`listItemGeometry`'s `text_x`, as last
/// drawn at its depth: `item_text_x`), everything else at the edge (an
/// item lays out its own marker and hang).
pub fn blockIndent(b: md.Block, item_text_x: []const f32) f32 {
    if (b != .code) return 0;
    const depth = b.code.list_depth orelse return 0;
    const d = @min(depth, item_text_x.len - 1);
    // An item at that depth always comes first; if not, its hang.
    return if (item_text_x[d] > 0) item_text_x[d] else @as(f32, @floatFromInt(@as(usize, depth) + 1)) * list_hang;
}

fn rich(c: *ui.Context, in: md.Inline, style: ui.TextStyle) void {
    if (provider_mode and (in.links.len > 0 or (in.images.len > 0 and github_images_app == null))) {
        var prose = in;
        if (github_images_app == null) prose.images = &.{};
        prose.links = &.{};
        return rich(c, prose, style);
    }
    if (in.images.len > 0) {
        // Preserve the exact selectable text, styled runs, links and native
        // equations. Pictures follow that prose instead of replacing ranges
        // (which would invalidate all three sets of byte offsets).
        var prose = in;
        prose.images = &.{};
        rich(c, prose, style);
        const before_after = @import("view_before_after.zig");
        const image_gallery = @import("view_image_gallery.zig");
        const reply_images = @import("view_reply_images.zig");
        var skip: usize = 0;
        for (in.images, 0..) |image, i| {
            if (skip > 0) {
                skip -= 1;
                continue;
            }
            const alt = in.text[image.start..image.end];
            if (github_images_app == null) {
                if (link_owner) |owner| {
                    const ba_on = owner.app.settings.get(.design_before_after_enabled);
                    if (ba_on and i + 1 < in.images.len) {
                        const next = in.images[i + 1];
                        const next_alt = in.text[next.start..next.end];
                        if (before_after.matchPair(alt, next_alt)) |caption| {
                            ui.key(c, c.print("md-before-after-{d}", .{i}));
                            const id = before_after.cardId(owner.parent, image.src, next.src, caption);
                            before_after.drawPair(c, owner.app, k, owner.parent, id, image.src, alt, next.src, next_alt, caption, 580);
                            skip = 1;
                            continue;
                        }
                    }
                    const chat = owner.app.findChat(owner.parent);
                    const cwd = if (chat) |ch| ch.cwd else null;
                    if (reply_images.resolve(c.alloc(), cwd, image.src) != null) {
                        var items_buf: [image_gallery.max_items]image_gallery.Item = undefined;
                        var n: usize = 0;
                        var j = i;
                        while (j < in.images.len and n < image_gallery.max_items) : (j += 1) {
                            const cand = in.images[j];
                            if (reply_images.resolve(c.alloc(), cwd, cand.src) == null) break;
                            const cand_alt = in.text[cand.start..cand.end];
                            if (j > i and ba_on and j + 1 < in.images.len) {
                                const next_img = in.images[j + 1];
                                const next_alt = in.text[next_img.start..next_img.end];
                                if (before_after.matchPair(cand_alt, next_alt) != null) break;
                            }
                            items_buf[n] = .{ .path = cand.src, .caption = cand_alt };
                            n += 1;
                        }
                        if (n >= 2) {
                            ui.key(c, c.print("md-gallery-{d}", .{i}));
                            const id = image_gallery.cardId(owner.parent, image.src, alt, n);
                            image_gallery.draw(c, owner.app, k, owner.parent, id, items_buf[0..n], 580);
                            skip = n - 1;
                            continue;
                        }
                    }
                }
            }
            ui.key(c, c.print("md-picture-{d}", .{i}));
            if (github_images_app) |app| {
                @import("github_images.zig").draw(c, app, k, image.src, alt, image.width);
            } else if (link_owner) |owner| {
                reply_images.draw(c, owner.app, k, owner.parent, image.src, alt, image.width);
            } else {
                ui.text(c, c.print("Image unavailable{s}{s}", .{ if (alt.len > 0) ": " else "", alt }), .{ .size = 12, .color = k.muted, .wrap = true });
            }
        }
        return;
    }
    var st = style;
    st.prose_selection = true;
    if (st.color == null) st.color = k.text;
    // Inline code at the text's own size, as `render.rs` sets it (nanoui's
    // `mono_scale`, justrach/nanoui mono-scale; 90% before).
    if (comptime @hasField(ui.TextStyle, "mono_scale")) st.mono_scale = 1;
    // Its wash 2 points past its glyphs, 2 in from the line's box, 4.5
    // round (`INLINE_CODE_PAD_X`, `INLINE_CODE_INSET_Y`,
    // `INLINE_CODE_RADIUS`; nanoui's `span_box`).
    if (comptime @hasField(ui.TextStyle, "span_box")) {
        st.span_box = .{ .pad_x = 2, .inset_y = 2, .radius = 4.5 };
    }
    if (in.maths.len > 0) return @import("native_math_flow.zig").draw(c, in, st, k.text, rich);
    const spans: []const ui.Span = if (active_veil) |v| blk: {
        const v_spans = v.advance(c.gpa, c.alloc(), current_elem_ix, in.text, veil_now_ms);
        current_elem_ix += 1;
        break :blk veil_mod.applyVeil(c.alloc(), in.text.len, in.spans, v_spans, st.color orelse k.text);
    } else in.spans;
    if (in.links.len == 0) return ui.richText(c, in.text, spans, st);
    const area = ui.div(c).column().wFull();
    defer area.end();
    const at = c.nodes.items.len;
    ui.richText(c, in.text, spans, st);
    const rect = c.rects.get(c.node(@intCast(at)).id) orelse {
        if (link_owner) |owner| {
            if (owner.app.window == null or owner.app.offscreen) c.changed = true else c.frameIn(0);
        } else {
            c.changed = true;
        }
        return;
    };
    const origin = c.rects.get(c.node(area.index).id) orelse return;
    const lines = c.text.wrapAttributed(in.text, st, in.spans, rect.w);
    const line_h = c.text.lineHeight(st);
    for (in.links, 0..) |link, li| {
        const local_artifact = link_owner != null and @import("artifact_links.zig").isLocal(link.url);
        if (!local_artifact and !@import("browser_url.zig").allowedNavigation(link.url)) continue;
        for (lines, 0..) |line, row| {
            const start = @max(@as(usize, link.start), line.start);
            const end = @min(@as(usize, link.end), line.end);
            if (start >= end) continue;
            const x = richWidth(c, in, st, line.start, start);
            const right = richWidth(c, in, st, line.start, end);
            ui.key(c, c.print("link-{d}-{d}", .{ li, row }));
            const hit = @import("view_tooltip.zig").on(ui.div(c).absolute().offset(rect.x - origin.x + x, rect.y - origin.y + @as(f32, @floatFromInt(row)) * line_h).size(@max(right - x, 1), line_h), k, .{ .text = link.url });
            defer hit.end();
            if (!local_artifact) fitLinkTooltip(c, hit, origin);
            const action = c.interact(hit.index, .{ .focusable = true });
            @import("control_behavior.zig").indicate(c, hit, k, action.focused);
            c.addA11y(hit.index, .link, in.text[link.start..link.end], link.url, false, true);
            if (link_owner) |owner| @import("view_link_menu.zig").track(c, owner.app, owner.parent, link.url, hit.index, action.right_clicked or action.secondary_clicked);
            const activate = action.clicked or (action.focused and (c.shortcut(.{ .key = ui.Shortcut.enter }) or c.shortcut(.{ .key = ' ' })));
            if (activate) {
                if (link_owner) |owner| {
                    if (local_artifact) {
                        @import("artifact_links.zig").openReference(owner.app, owner.parent, link.url);
                    } else @import("app_browser.zig").openLink(owner.app, owner.parent, link.url);
                } else {
                    _ = nanoui.shell.openUrl(link.url);
                }
                c.changed = true;
            }
        }
    }
}

/// Only measure the link whose hover delay has elapsed. Keep the bubble
/// below its line, clamped to the prose column even near a split divider.
fn fitLinkTooltip(c: *ui.Context, hit: ui.Div, column: ui.Rect) void {
    const req = if (c.tooltip.request) |*r| r else return;
    const anchor = if (req.anchor) |*r| r else return;
    if (!std.meta.eql(anchor.*, c.rects.get(hit.id()) orelse return)) return;
    const opts = &req.opts;
    const pad = opts.padding.horizontal() + 2 * opts.border_width;
    // A tiny table cell can be narrower than a readable host. Let the
    // minimum width borrow space equally from the two sides of the cell.
    const room = @max(80, @floor(column.w - pad));
    const preview = linkPreview(c, req.text, opts.text, room);
    req.text = preview.text;
    opts.max_width = preview.width + pad;
    const left = anchor.x + (anchor.w - opts.max_width) / 2;
    const spare = column.w - opts.max_width;
    anchor.x = if (spare < 0) column.x + spare / 2 else std.math.clamp(left, column.x, column.x + spare);
    anchor.w = opts.max_width;
}

/// The URL has passed allowedNavigation. Keep the actual authority (port
/// included) intact, even if a very long host has to wrap. Slashes inside
/// a query or fragment never supply the file name.
fn linkPreview(c: *ui.Context, url: []const u8, st: ui.TextStyle, room: f32) struct { text: []const u8, width: f32 } {
    const natural = @ceil(c.text.width(url, st));
    if (natural <= room) return .{ .text = url, .width = natural };
    const start = (std.mem.indexOf(u8, url, "://") orelse return .{ .text = url, .width = room }) + 3;
    const end = std.mem.indexOfAnyPos(u8, url, start, "/?#") orelse url.len;
    var origin = url[0..end];
    if (c.text.width(origin, st) > room) {
        origin = if (std.ascii.eqlIgnoreCase(url[0..start], "https://"))
            url[start..end]
        else
            c.print("{s}\n{s}", .{ url[0..start], url[start..end] });
    }
    var detail = url[end..];
    if (c.text.width(detail, st) > room) {
        const fragment = std.mem.indexOfScalar(u8, detail, '#') orelse detail.len;
        const query = std.mem.indexOfScalar(u8, detail[0..fragment], '?') orelse fragment;
        const path = std.mem.trimEnd(u8, detail[0..query], "/");
        const last = std.mem.lastIndexOfScalar(u8, path, '/') orelse 0;
        const prefix = if (last > 0) "/…" else "";
        if (query < fragment and c.text.width(detail[last..], st) > room - c.text.width(prefix, st)) {
            detail = c.print("{s}{s}?…{s}", .{ prefix, detail[last..query], detail[fragment..] });
        } else if (last > 0) {
            detail = c.print("{s}{s}", .{ prefix, detail[last..] });
        }
        // Shorten a long source range before sacrificing the file extension.
        if (std.mem.indexOfScalar(u8, detail, '#')) |hash| {
            const head = detail[0 .. hash + 1];
            const remaining = @max(1, room - c.text.width(head, st));
            const tail = kit.ellipsized(c, detail[hash + 1 ..], st, remaining);
            detail = c.print("{s}{s}", .{ head, tail });
        }
        detail = @import("view_tool_rows.zig").middleEllipsized(c, detail, st, room);
    }
    const compact = c.print("{s}{s}", .{ origin, detail });
    const width = @ceil(c.text.width(compact, st));
    if (width <= room or detail.len == 0) return .{ .text = compact, .width = @min(width, room) };
    return .{
        .text = c.print("{s}\n{s}", .{ origin, detail }),
        .width = @min(room, @ceil(@max(c.text.width(origin, st), c.text.width(detail, st)))),
    };
}

/// The same styled runs used by richText, including bold labels and code.
fn richWidth(c: *ui.Context, in: md.Inline, style: ui.TextStyle, start: usize, end: usize) f32 {
    var at = start;
    var width: f32 = 0;
    for (in.spans) |span| {
        if (span.end <= at or span.start >= end) continue;
        const before = @min(@as(usize, span.start), end);
        if (before > at) {
            width += c.text.width(in.text[at..before], style);
            at = before;
        }
        const stop = @min(@as(usize, span.end), end);
        var st = style;
        st.weight = span.weight orelse st.weight;
        st.italic = span.italic;
        st.mono = span.mono;
        width += c.text.width(in.text[at..stop], st);
        at = stop;
    }
    if (at < end) width += c.text.width(in.text[at..end], style);
    return width;
}

fn block(c: *ui.Context, b: md.Block, first: bool, block_ix: usize, feedback: *kit.CopyFeedback, widest_marker: f32) void {
    switch (b) {
        .paragraph => |in| rich(c, in, body),
        .heading => |h| {
            if (!first) _ = c.leaf(.{ .height = .{ .px = if (h.level <= 2) 6 else 2 } }, .none, null);
            const size: f32, const line: f32 = switch (h.level) {
                1 => .{ 19, 27 },
                2 => .{ 16, 24 },
                3 => .{ 15, 22 },
                else => .{ 14, 22 },
            };
            rich(c, h.text, kit.style(c, size, line, .{ .wrap = true, .weight = .semibold }));
            if (h.level == 1) _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
        },
        .item => |it| item(c, it, widest_marker),
        .quote => |in| {
            const r = ui.div(c).row().wFull().bg(k.accent.alpha(0.05)).rounded(6);
            defer r.end();
            _ = c.leaf(.{ .width = .{ .px = 2 }, .height = .fill, .background = k.accent.alpha(0.6) }, .none, null);
            var st = body;
            st.color = k.muted;
            const box = ui.div(c).column().grow().pl(12).pr(10).py(6);
            defer box.end();
            rich(c, in, st);
        },
        .rule => _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null),
        .math => |in| {
            const box = ui.div(c).row().wFull().px(14).py(10).rounded(8).bg(k.ink(0.03)).justifyCenter();
            defer box.end();
            rich(c, in, kit.style(c, 16, 24, .{ .wrap = true }));
        },
        .code => |code| {
            current_elem_ix = veilElemId(block_ix, 1, 0, 0);
            codeBlock(c, code.lang, code.text, feedback);
        },
        .table => |t| table(c, block_ix, t.header, t.rows),
    }
}

/// Space above block `next`, after `prev`, on the 4 / 8 / 12 px steps
/// (DESIGN.md): 12 between blocks (`MD_BLOCK_GAP`); 8 between the items of a
/// list, which is more than the 7.5 points of leading between the lines of
/// one wrapped item, so an item's lines read as one; and 8 from a paragraph
/// to the list it leads into, so the list stays with its lead-in.
pub fn blockGap(prev: md.Block, next: md.Block) f32 {
    if (next == .item and (prev == .item or prev == .paragraph)) return list_item_gap;
    return block_gap;
}
pub const block_gap: f32 = 12;
pub const list_item_gap: f32 = 8;

/// A list item's text starts `list_hang` past its nesting indent (an em and
/// a third of the 15-point body), and each depth indents by the same step,
/// so a nested marker sits under its parent's text. The marker ends
/// `list_marker_gap` (about half an em) before the text, so every line of
/// the item, wrapped or not, starts on the same edge.
pub const list_hang: f32 = 20;
pub const list_marker_gap: f32 = 8;
/// The bullet's dot.
pub const list_dot: f32 = 5;
/// A task's box (and the check that replaces it when done).
pub const task_box: f32 = 13;

/// What a list item's marker is drawn in: bullets and numbers in the
/// accent; an open task's empty box in the muted text colour; a done
/// task's check in the success colour.
pub const ListPaint = struct { marker: ui.Color, task_open: ui.Color, task_done: ui.Color };
pub fn listPaint(colors: theme.Colors) ListPaint {
    return .{ .marker = colors.accent, .task_open = colors.muted, .task_done = colors.success };
}

/// A task item's mark: an empty box until it is done, then the check.
pub const TaskMark = enum { empty_box, check };
pub fn taskMark(done: bool) TaskMark {
    return if (done) .check else .empty_box;
}

pub const ListItemGeometry = struct {
    /// The nesting indent, from the paragraph's edge.
    indent: f32,
    /// The marker's left edge and the text's, from the paragraph's edge.
    marker_x: f32,
    text_x: f32,
};

/// Where an item's marker and text sit: `marker_w` is its own marker's
/// width, `widest_w` the widest marker at its depth in its run of items, so
/// all of its items start at the same text edge.
pub fn listItemGeometry(depth: u8, marker_w: f32, widest_w: f32) ListItemGeometry {
    const indent = @as(f32, @floatFromInt(depth)) * list_hang;
    const text_x = indent + @max(list_hang, @ceil(@max(marker_w, widest_w) + list_marker_gap));
    return .{ .indent = indent, .marker_x = text_x - list_marker_gap - marker_w, .text_x = text_x };
}

fn numberStyle() ui.TextStyle {
    var st = kit.tabular(body);
    st.wrap = false;
    return st;
}

fn markerWidth(c: *ui.Context, it: @FieldType(md.Block, "item")) f32 {
    if (it.task != null) return task_box;
    if (std.mem.eql(u8, it.marker, "•")) return list_dot;
    return c.text.width(it.marker, numberStyle());
}

fn markerColumnWidth(c: *ui.Context, it: @FieldType(md.Block, "item")) f32 {
    const width = markerWidth(c, it);
    if (it.task != null or std.mem.eql(u8, it.marker, "•")) return width;
    // Reserve three digits from the first item through completion. Widening
    // at 10 or 100 would rewrap earlier lines and move the live reply.
    const sample = if (std.mem.endsWith(u8, it.marker, ")")) "888)" else "888.";
    return @max(width, c.text.width(sample, numberStyle()));
}

fn item(c: *ui.Context, it: @FieldType(md.Block, "item"), widest_marker: f32) void {
    const geo = listItemGeometry(it.depth, markerWidth(c, it), widest_marker);
    const r = ui.div(c).row().wFull().pl(geo.indent);
    defer r.end();
    {
        // The marker's column: the marker at its end, `list_marker_gap`
        // before the text, so wrapped lines hang under the first line's text.
        const m = ui.div(c).row().w(geo.text_x - geo.indent).pr(list_marker_gap).h(c.text.lineHeight(body)).itemsCenter().justifyEnd().control();
        defer m.end();
        const paint = listPaint(k);
        if (it.task) |done| switch (taskMark(done)) {
            .check => icons.icon(c, .check, task_box, paint.task_done, 0),
            // A box the size of the check, on the letters (DESIGN.md rule 4).
            .empty_box => _ = c.leaf(.{
                .width = .{ .px = task_box - 1 },
                .height = .{ .px = task_box - 1 },
                .radius = 3,
                .border = paint.task_open,
                .border_width = 1.5,
                .offset = .{ .y = kit.capNudge(body.size) },
            }, .none, null),
        } else if (std.mem.eql(u8, it.marker, "•")) {
            // Centred on the x-height, not the line box (DESIGN.md rule 4).
            _ = c.leaf(.{ .width = .{ .px = list_dot }, .height = .{ .px = list_dot }, .radius = list_dot / 2, .background = paint.marker, .offset = .{ .y = kit.capNudge(body.size) } }, .none, null);
        } else {
            var st = numberStyle();
            st.color = paint.marker;
            ui.text(c, it.marker, st);
        }
    }
    const box = ui.div(c).column().wFull();
    defer box.end();
    var st = body;
    if (it.task == true) st.color = k.muted;
    rich(c, it.text, st);
}

fn codeBlock(c: *ui.Context, lang: []const u8, src: []const u8, feedback: *kit.CopyFeedback) void {
    const is_mermaid = std.ascii.eqlIgnoreCase(lang, "mermaid");
    const parsed_mermaid = if (is_mermaid) @import("mermaid.zig").parse(c.alloc(), src) else @import("mermaid.zig").Diagram{ .other = "" };
    const can_draw_mermaid = is_mermaid and parsed_mermaid.drawable();
    const block_id = c.peekId("code-block");
    const show_source = !can_draw_mermaid or mermaidShowsSource(block_id);
    // GPUI's `border_1` is inside the box: header and code a point in.
    var box = ui.div(c).column().wFull().bg(k.code_bg).rounded(10).border(k.border).borderW(1).p(1).clip();
    defer box.end();
    {
        // `CODE_HEADER_HEIGHT` 28 with its `border_b_1`, the hairline under it.
        const h = ui.div(c).row().wFull().h(28 - 1).pl(12).pr(5).gap(2).itemsCenter().bg(k.code_header).control();
        defer h.end();
        ui.text(c, if (lang.len > 0) lang else "code", .{ .size = 11, .color = k.muted });
        ui.spacer(c);
        if (can_draw_mermaid) {
            ui.key(c, "mermaid-source-toggle");
            if (kit.iconButton(c, k, if (show_source) .eye else .@"file-code", .{ .size = 22, .radius = 6, .icon = 13, .tip = .{ .text = if (show_source) "Show diagram" else "Show source" } })) {
                toggleMermaidSource(block_id);
                c.changed = true;
            }
        }
        if (transcript_commands) if (link_owner) |owner| {
            const actions = @import("app_actions.zig");
            if (actions.commandShell(lang, src)) |shell| {
                const running = actions.commandRun(owner.app, owner.parent, block_id) != null;
                if (running or actions.commandCwd(owner.app, owner.parent) != null) {
                    ui.key(c, "code-terminal");
                    if (kit.iconButton(c, k, if (running) .terminal else .@"action-play", .{
                        .size = 22,
                        .radius = 5,
                        .icon = 13,
                        .tip = .{ .text = if (running) "Open command terminal" else "Review command to run" },
                    })) actions.openCommand(owner.app, owner.parent, block_id, shell, src);
                }
            }
        };
        ui.key(c, "code-copy");
        if (kit.copyButton(c, k, feedback, .{ .size = 22, .radius = 5, .icon = 12, .label = "Copy code" })) c.clipboard.write(c.clipboard.ctx, src);
    }
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
    if (can_draw_mermaid and !show_source) {
        ui.key(c, "mermaid-diagram");
        const d = ui.div(c).column().wFull().p(12);
        defer d.end();
        const fallback_room = if (link_owner) |o| @max(220, @min(@import("view_transcript.zig").paneWidth(c, o.app) - 32, @import("view_transcript.zig").column_w) - 26) else @max(220, c.size.w - 200);
        const room = if (c.rects.get(c.node(d.index).id)) |r| (if (r.w > 40) r.w - 24 else fallback_room) else fallback_room;
        if (@import("view_mermaid.zig").draw(c, parsed_mermaid, room, k)) return;
    }
    const pal = k.syntax;
    const lines = ui.div(c).column().wFull().px(12).py(10).gap(0);
    defer lines.end();
    const st = kit.style(c, 12.5, 18, .{ .mono = true, .wrap = true, .color = k.text });
    const trimmed_src = std.mem.trimEnd(u8, src, "\n");
    const code_veils: []const veil_mod.VeilSpan = if (active_veil) |v| blk: {
        const vs = v.advance(c.gpa, c.alloc(), current_elem_ix, trimmed_src, veil_now_ms);
        current_elem_ix += 1;
        break :blk vs;
    } else &.{};
    var line_offset: usize = 0;
    const highlighted = if (active_cache) |cache| cache.highlight(c.gpa, c.alloc(), trimmed_src, lang, pal) else cache_mod.highlightLines(c.alloc(), trimmed_src, lang, pal);
    for (highlighted) |line| {
        const l = line.text;
        const raw_spans = line.spans;
        const spans: []const ui.Span = if (code_veils.len > 0 and l.len > 0) blk: {
            const local = veil_mod.sliceSpans(c.alloc(), code_veils, line_offset, line_offset + l.len);
            break :blk veil_mod.applyVeil(c.alloc(), l.len, raw_spans, local, st.color orelse k.text);
        } else raw_spans;
        if (hl.language(lang) == .diff) if (diffLineWash(k, l)) |bg| {
            const row = ui.div(c).wFull().bg(bg).rounded(3);
            defer row.end();
            ui.richText(c, if (l.len == 0) " " else l, spans, st);
            line_offset += l.len + 1;
            continue;
        };
        ui.richText(c, if (l.len == 0) " " else l, spans, st);
        line_offset += l.len + 1;
    }
}

/// Sage/rose wash behind a unified-diff added or removed line. File headers
/// (`+++`/`---`) stay unwashed. Pulled out so a test can name the tint.
pub fn diffLineWash(colors: theme.Colors, line: []const u8) ?ui.Color {
    if (line.len == 0) return null;
    const add = colors.diff_add.alpha(if (colors.dark) 0.18 else 0.12);
    const del = colors.diff_del.alpha(if (colors.dark) 0.18 else 0.12);
    if (line[0] == '+' and !std.mem.startsWith(u8, line, "+++")) return add;
    if (line[0] == '-' and !std.mem.startsWith(u8, line, "---")) return del;
    return null;
}

fn table(c: *ui.Context, block_ix: usize, header: []const md.Inline, rows: []const []const md.Inline) void {
    const cols = tableCols(header, rows);
    if (cols == 0) return;
    // GPUI sizes a cell by its content (`table_columns`), not an equal
    // share of the row. Equal fill made a narrow pane wrap one word a line,
    // so the rest of the cell — the text on the right — never appeared.
    var content: [16]f32 = @splat(0);
    var min_words: [16]f32 = @splat(0);
    const n = @min(cols, content.len);
    measureTable(c, header, &content, &min_words, n, true);
    for (rows) |r| measureTable(c, r, &content, &min_words, n, false);
    const box = ui.div(c).column().wFull().p(1).rounded(8).border(k.border).clip();
    const fallback_room = if (link_owner) |o| @max(80, @min(@import("view_transcript.zig").paneWidth(c, o.app) - 32, @import("view_transcript.zig").column_w) - 2) else 0;
    const room = if (c.rects.get(c.node(box.index).id)) |r| @max(0, r.w - 2) else fallback_room;
    var widths: [16]f32 = @splat(0);
    columnWidthsWithWords(content[0..n], min_words[0..n], room, widths[0..n]);
    var total_w: f32 = 0;
    for (widths[0..n]) |w| total_w += w;
    const overflows = room >= 1 and total_w > room + 0.5;
    defer box.end();
    if (overflows) {
        // Keep readable columns in a horizontal scroll viewport instead of
        // crushing narrow split-pane tables into one-character vertical towers.
        _ = c.open(.{
            .direction = .column,
            .width = .fill,
            .scroll_x = true,
            .padding = .{ .bottom = 8 },
        }, "table-scroll");
        defer c.end();
        tableRow(c, block_ix, 0, header, widths[0..n], total_w, true, false);
        for (rows, 0..) |r, i| tableRow(c, block_ix, i + 1, r, widths[0..n], total_w, false, i % 2 == 1);
    } else {
        tableRow(c, block_ix, 0, header, widths[0..n], 0, true, false);
        for (rows, 0..) |r, i| tableRow(c, block_ix, i + 1, r, widths[0..n], 0, false, i % 2 == 1);
    }
}

fn tableCols(header: []const md.Inline, rows: []const []const md.Inline) usize {
    var n = header.len;
    for (rows) |r| n = @max(n, r.len);
    return n;
}

fn measureTable(c: *ui.Context, cells: []const md.Inline, content: []f32, min_words: []f32, n: usize, head: bool) void {
    var st = body;
    st.size = 13;
    st.leading = 1.35;
    st.wrap = false;
    if (head) st.weight = .semibold;
    st = kit.style(c, 13, 20, st);
    for (cells, 0..) |cell, i| {
        if (i >= n) break;
        content[i] = @max(content[i], richWidth(c, cell, st, 0, cell.text.len));
        min_words[i] = @max(min_words[i], longestWordWidth(c, cell, st));
    }
}

/// Width of the widest whitespace-delimited word token in `cell` (capped at
/// 136pt so a long path/URL does not force a wide column floor, while ordinary
/// words like "Comprehensive" or "conversations" never wrap mid-word).
fn longestWordWidth(c: *ui.Context, cell: md.Inline, st: ui.TextStyle) f32 {
    var best: f32 = 0;
    var i: usize = 0;
    const s = cell.text;
    while (i < s.len) {
        while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\n' or s[i] == '\r')) : (i += 1) {}
        const start = i;
        while (i < s.len and s[i] != ' ' and s[i] != '\t' and s[i] != '\n' and s[i] != '\r') : (i += 1) {}
        if (i > start) {
            const w = @ceil(richWidth(c, cell, st, start, i));
            best = @max(best, @min(w, 136));
        }
    }
    return best;
}

/// Content-proportional column widths (`table_columns` / `flex_grow(natural)`),
/// with Taffy-style per-column minimum floors (`TABLE_MIN_COLUMN_WIDTH = 96`
/// plus longest-word protection) and demand capped at `room` so multi-sentence
/// prose columns cannot crush a label column into mid-word character wrapping.
fn columnWidths(content: []const f32, room: f32, out: []f32) void {
    var zero_words: [16]f32 = @splat(0);
    columnWidthsWithWords(content, zero_words[0..content.len], room, out);
}

fn columnWidthsWithWords(content: []const f32, min_words: []const f32, room: f32, out: []f32) void {
    const n = content.len;
    if (n == 0) return;
    var sum: f32 = 0;
    for (content) |w| sum += @max(w, 48);
    if (sum < 1 or room < 1) {
        for (content, 0..) |w, i| out[i] = @max(w, 48) + 20;
        return;
    }

    // Per-column natural width, demand weight (capped at `room` because no
    // column in a table of width `room` can render wider than `room` on one
    // line), and unbreakable readable floor (longest word + 22pt cell padding,
    // or at least 96pt / 136pt for multi-word prose, bounded by the column's
    // padded single-line natural width). When the sum of readable floors
    // exceeds `room` (e.g. a narrow split pane), keep those floors so the
    // table scrolls horizontally instead of crushing text into 1-char stacks.
    var weights: [16]f32 = @splat(0);
    var floors: [16]f32 = @splat(0);
    var floor_sum: f32 = 0;
    for (content, 0..) |w, i| {
        const nat = @max(w, 48);
        const nat_padded = @max(w + 22, 48);
        weights[i] = @min(nat, room);
        const word_pad = if (i < min_words.len and min_words[i] > 0) min_words[i] + 22 else 0;
        const prose_floor: f32 = if (w > 160) 136 else 96;
        floors[i] = @min(nat_padded, @max(prose_floor, @min(word_pad, 158)));
        floor_sum += floors[i];
    }
    if (floor_sum > room) {
        for (0..n) |i| out[i] = floors[i];
        return;
    }

    var locked: [16]bool = @splat(false);
    var remaining_room = room;
    var pass: usize = 0;
    while (pass < n) : (pass += 1) {
        var weight_sum: f32 = 0;
        for (0..n) |i| if (!locked[i]) {
            weight_sum += weights[i];
        };
        if (weight_sum <= 0) break;
        const pass_room = remaining_room;
        var any_locked = false;
        for (0..n) |i| if (!locked[i]) {
            const share = pass_room * (weights[i] / weight_sum);
            if (share < floors[i]) {
                out[i] = floors[i];
                locked[i] = true;
                remaining_room = @max(0, remaining_room - floors[i]);
                any_locked = true;
            } else {
                out[i] = share;
            }
        };
        if (!any_locked) break;
    }
}

fn tableRow(c: *ui.Context, block_ix: usize, row_ix: usize, cells: []const md.Inline, widths: []const f32, row_w: f32, head: bool, zebra: bool) void {
    var r = if (row_w > 0) ui.div(c).row().w(row_w) else ui.div(c).row().wFull();
    if (head) r = r.bg(k.code_header) else if (zebra) r = r.bg(k.ink(0.02));
    defer r.end();
    for (widths, 0..) |width, i| {
        const cell = if (i < cells.len) cells[i] else md.Inline{ .text = "", .spans = &.{}, .links = &.{} };
        const d = ui.div(c).column().w(width).px(10).py(6).clip();
        defer d.end();
        var st = body;
        st.size = 13;
        st.leading = 1.35;
        if (head) st.weight = .semibold;
        st = kit.style(c, 13, 20, st);
        current_elem_ix = veilElemId(block_ix, if (head) 2 else 3, row_ix, i);
        rich(c, cell, st);
    }
}

test "remote markdown scopes inherited transcript state and restores it exactly" {
    const testing = std.testing;
    const Fixture = struct {
        app: @import("app.zig").App,
        cache: cache_mod.Cache = .{},
        veil: veil_mod.RowVeil = .{ .seeding = true },
        restored: bool = false,

        fn view(f: *@This(), c: *ui.Context) void {
            const previous = .{ active_cache, link_owner, active_veil, active_streaming, veil_now_ms, current_elem_ix, provider_mode, k, body };
            defer {
                active_cache = previous[0];
                link_owner = previous[1];
                active_veil = previous[2];
                active_streaming = previous[3];
                veil_now_ms = previous[4];
                current_elem_ix = previous[5];
                provider_mode = previous[6];
                k = previous[7];
                body = previous[8];
            }
            const old_colors = theme.fallback(false);
            const old_body: ui.TextStyle = .{ .size = 17, .leading = 1.25 };
            active_cache = &f.cache;
            link_owner = .{ .app = &f.app, .parent = "synthetic-owner" };
            active_veil = &f.veil;
            active_streaming = true;
            veil_now_ms = 123;
            current_elem_ix = 19;
            provider_mode = false;
            k = old_colors;
            body = old_body;
            providerMarkdown(c, theme.fallback(true), "*Provider tail\n\n![Retained alt](picture.png) [Label](https://example.invalid)", &f.app);
            f.restored = active_cache == &f.cache and active_veil == &f.veil and
                active_streaming and veil_now_ms == 123 and current_elem_ix == 19 and
                !provider_mode and std.meta.eql(k, old_colors) and std.meta.eql(body, old_body);
            if (link_owner) |owner| {
                f.restored = f.restored and owner.app == &f.app and std.mem.eql(u8, owner.parent, "synthetic-owner");
            } else f.restored = false;
        }
    };
    theme.registerFonts();
    var f: Fixture = .{ .app = .init(testing.allocator, testing.io, 1) };
    defer f.app.deinit();
    defer f.cache.deinit();
    defer f.veil.deinit(testing.allocator);
    f.app.offscreen = true;
    var tester: ui.Tester = undefined;
    try tester.init(testing.allocator, .init(&f, Fixture.view), .{ .width = 620, .height = 500 });
    defer tester.deinit();
    tester.settle(3);
    try testing.expect(f.restored);
    try testing.expect(f.cache.entries.items.len == 0);
    try testing.expect(f.app.markdown_cache.entries.items.len != 0);
    try testing.expect(f.veil.seeding);
    try testing.expectEqual(@as(usize, 0), f.veil.elems.count());
    try testing.expect(tester.hasText("*Provider tail"));
    try testing.expect(tester.containsText("Retained alt"));
    try testing.expectEqual(@as(usize, 0), tester.ctx.hits.items.len);
    try testing.expectEqual(@as(usize, 0), f.app.attachments.images.items.items.len);
}

test "a wide table cell keeps its share instead of an equal slice" {
    const content = [_]f32{ 400, 40, 40 };
    var widths: [3]f32 = undefined;
    columnWidths(&content, 520, &widths);
    try std.testing.expect(widths[0] > widths[1] * 4);
    try std.testing.expectApproxEqAbs(@as(f32, 520), widths[0] + widths[1] + widths[2], 0.5);
    columnWidths(&content, 0, &widths);
    try std.testing.expect(widths[0] >= 400);
}

test "a label column beside multi-sentence prose columns keeps its word floor in a split pane" {
    const content = [_]f32{ 230, 1100, 950 };
    const min_words = [_]f32{ 104, 88, 92 };
    var widths: [3]f32 = undefined;
    columnWidthsWithWords(&content, &min_words, 460, &widths);
    try std.testing.expect(widths[0] >= 126);
    try std.testing.expect(widths[1] >= 150);
    try std.testing.expect(widths[2] >= 150);
    try std.testing.expectApproxEqAbs(@as(f32, 460), widths[0] + widths[1] + widths[2], 0.5);
}

test "markdown link tooltip keeps the host and file together inside a narrow split pane" {
    const testing = std.testing;
    const url = "https://github.com/example/project/blob/main/apps/nano/src/window.zig#L2";
    const Fixture = struct {
        feedback: kit.CopyFeedback = .{},
        width: f32 = 164,
        fn view(f: *@This(), c: *ui.Context) void {
            const pane = ui.div(c).absolute().offset(200, 30).column().w(f.width);
            defer pane.end();
            markdown(c, theme.fallback(true), "[Source](" ++ url ++ ")", &f.feedback);
        }
    };
    theme.registerFonts();
    var f: Fixture = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&f, Fixture.view), .{ .width = 900, .height = 180 });
    defer t.deinit();
    t.settle(1);
    const label = t.findText("Source") orelse return error.MissingLink;
    t.moveTo(label.x + 4, label.y + label.h / 2);
    t.advance(0.7);
    const rect = t.tooltipRect() orelse return error.MissingLinkTooltip;
    try testing.expectEqualStrings("https://github.com\n/…/window.zig#L2", t.tooltipText().?);
    try testing.expect(rect.x >= 200 and rect.x + rect.w <= 364);
    try testing.expectEqual(@as(f32, 2 * 18 + 12), rect.h);
    for (t.ctx.a11y_items.items) |entry| {
        if (entry.role == .link) {
            try testing.expectEqualStrings(url, entry.value);
            break;
        }
    } else return error.MissingAccessibleLink;

    const st = @import("view_tooltip.zig").options(theme.fallback(true), .text, 0).text;
    const redirect = "http://docs.test:8080/path/to/map.zig?from=https://other.test/file#L2";
    try testing.expectEqualStrings("http://docs.test:8080\n/…/map.zig?…#L2", linkPreview(&t.ctx, redirect, st, 164).text);
    const anchor = "https://example.test/trails/offline/maps/guide#one/two";
    try testing.expectEqualStrings("https://example.test\n/…/guide#one/two", linkPreview(&t.ctx, anchor, st, 150).text);
    const source = "https://example.test/fieldnotes/library/blob/main/handbook/guides/offline-maps.md#L13-L20";
    const room = @ceil(t.ctx.text.width("/…/offline-maps.md#L13…", st));
    const clipped = linkPreview(&t.ctx, source, st, room);
    try testing.expect(std.mem.startsWith(u8, clipped.text, "https://example.test\n/…/offline-maps.md#"));
    try testing.expect(std.mem.endsWith(u8, clipped.text, "…"));
    try testing.expect(clipped.width <= room);
    f.width = 640;
    t.advance(0.2);
    try testing.expectEqualStrings(url, t.tooltipText() orelse return error.MissingLinkTooltip);
    try testing.expectEqual(@as(f32, 18 + 12), t.tooltipRect().?.h);
}

test "narrow pane markdown table preserves readable column widths and scrolls horizontally" {
    const testing = std.testing;
    // Rendered UI check: inside a 210pt narrow split pane, the table renders
    // inside a horizontal scroll viewport (`scroll_x`), keeps prose cells from
    // exploding into 1-letter vertical towers, and scrolls sideways via hscroll.
    const Fixture = struct {
        feedback: kit.CopyFeedback = .{},
        fn view(f: *@This(), c: *ui.Context) void {
            const colors = theme.fallback(true);
            const root = ui.div(c).column().sizeFull().bg(colors.background).p(12).gap(10);
            defer root.end();
            markdown(c, colors,
                \\| PR | Area | Summary | Status |
                \\| --- | --- | --- | --- |
                \\| #14 | Schema | (bootstrap) + DB migrations `0041` & `0042` | Ready |
                \\| #18 | Sync | Snapshot catch-up replay and cursor check | Review |
                \\
                \\**Next steps**
                \\
                \\1. Land the low-risk schema updates first.
            , &f.feedback);
        }
    };
    theme.registerFonts();
    var f: Fixture = .{};
    var tester: ui.Tester = undefined;
    try tester.init(testing.allocator, .init(&f, Fixture.view), .{ .width = 210, .height = 460 });
    defer tester.deinit();
    tester.settle(3);
    if (std.c.getenv("NANO_SNAP_DIR")) |dir| {
        var buf: [1024]u8 = undefined;
        if (std.fmt.bufPrint(&buf, "{s}/narrow-table.png", .{std.mem.span(dir)})) |path| {
            tester.screenshot(path) catch {};
        } else |_| {}
    }

    // Pure layout contract: a 4-column table in a 180pt narrow split pane must
    // keep each column wide enough for its words instead of crushing columns
    // into ~1-character vertical stacks.
    const content = [_]f32{ 28, 72, 260, 56 };
    const min_words = [_]f32{ 28, 62, 74, 48 };
    var widths: [4]f32 = undefined;
    columnWidthsWithWords(&content, &min_words, 180, &widths);
    var sum: f32 = 0;
    for (widths) |w| sum += w;
    try testing.expect(widths[1] >= 84);
    try testing.expect(widths[2] >= 96);
    try testing.expect(widths[3] >= 70);
    try testing.expect(sum > 180);

    // Find the horizontal scroll viewport for the table and verify prose cell height stays compact.
    var scroll_node: ?ui.Rect = null;
    var scroll_id: u64 = 0;
    var summary_h: f32 = 0;
    for (tester.ctx.nodes.items) |node| {
        if (node.style.scroll_x) {
            scroll_node = node.rect;
            scroll_id = node.id;
        }
        if (node.content == .text and std.mem.indexOf(u8, node.content.text.str, "migrations") != null) {
            summary_h = node.rect.h;
        }
    }
    try testing.expect(summary_h > 0 and summary_h < 120);
    const vp = scroll_node orelse return error.MissingTableHorizontalScroll;
    try testing.expect(vp.w <= 210);

    // Swiping left scrolls the table horizontally to reveal trailing columns.
    tester.hscroll(vp.x + vp.w / 2, vp.y + vp.h / 2, -160);
    tester.settle(1);
    try testing.expect((tester.ctx.scroll_x.get(scroll_id) orelse 0) > 40);
}

test "a markdown list hangs its text about an em in, on one edge, and sits with its lead-in" {
    const testing = std.testing;
    const Fixture = struct {
        feedback: kit.CopyFeedback = .{},
        fn view(f: *@This(), c: *ui.Context) void {
            const colors = theme.fallback(false);
            const root = ui.div(c).column().sizeFull().bg(colors.background).p(12);
            defer root.end();
            markdown(c, colors,
                \\Lead paragraph for the synthetic list.
                \\
                \\I left three notes open:
                \\
                \\- **#11 Alpha** wraps onto a second line here because this synthetic item is long enough to wrap
                \\- **#12 Beta** stays short
                \\- **#13 Gamma** also wraps onto a second line because its synthetic description runs long
                \\
                \\Closing paragraph after the list.
                \\
                \\1. First numbered step
                \\2. Second numbered step
                \\10. Tenth numbered step
            , &f.feedback);
        }
    };
    theme.registerFonts();
    var f: Fixture = .{};
    var tester: ui.Tester = undefined;
    try tester.init(testing.allocator, .init(&f, Fixture.view), .{ .width = 420, .height = 900 });
    defer tester.deinit();
    tester.settle(3);

    const Find = struct {
        fn text(t: *ui.Tester, needle: []const u8) !ui.Rect {
            for (t.ctx.nodes.items) |node| {
                if (node.content == .text and std.mem.startsWith(u8, node.content.text.str, needle)) return node.rect;
            }
            return error.MissingText;
        }
    };
    const em: f32 = 15;
    const line_h: f32 = 24;
    const lead = try Find.text(&tester, "I left three");
    const first = try Find.text(&tester, "#11 Alpha");
    const second = try Find.text(&tester, "#12 Beta");
    const third = try Find.text(&tester, "#13 Gamma");
    const after = try Find.text(&tester, "Closing paragraph");
    // The synthetic items really wrap.
    try testing.expect(first.h > line_h * 1.5 and third.h > line_h * 1.5);

    // The text hangs 1.2 to 1.5 em in from the paragraph's edge, every item on
    // the same edge, so a wrapped line starts under the first line's text.
    const hang = first.x - lead.x;
    try testing.expect(hang >= 1.2 * em and hang <= 1.5 * em);
    try testing.expectEqual(first.x, second.x);
    try testing.expectEqual(first.x, third.x);

    // The dot: a small indent, then about half an em to the text, centred on
    // the x-height (the line's middle, nudged down as `kit.capNudge` says).
    var dots: [3]ui.Rect = undefined;
    var n: usize = 0;
    for (tester.ctx.nodes.items) |node| {
        if (node.style.radius == 2.5 and node.style.background != null and node.rect.w == 5 and node.rect.h == 5) {
            if (n < dots.len) dots[n] = node.rect;
            n += 1;
        }
    }
    try testing.expectEqual(@as(usize, 3), n);
    const items = [_]ui.Rect{ first, second, third };
    for (dots, items) |dot, it| {
        try testing.expect(dot.x - lead.x > 0 and dot.x - lead.x <= 8);
        const gap = it.x - (dot.x + dot.w);
        try testing.expect(gap >= 0.4 * em and gap <= 0.6 * em);
        try testing.expectApproxEqAbs(it.y + line_h / 2 + kit.capNudge(em), dot.y + dot.h / 2, 0.01);
    }

    // Items sit a step apart; the list sits as close to its lead-in as its
    // items to each other, and further from the paragraph after it.
    const item_gap = second.y - (first.y + first.h);
    try testing.expectApproxEqAbs(item_gap, third.y - (second.y + second.h), 0.01);
    try testing.expectApproxEqAbs(item_gap, first.y - (lead.y + lead.h), 0.01);
    try testing.expect(after.y - (third.y + third.h) > item_gap);
    // Wider than the gap between two lines of one item (the line's leading).
    try testing.expect(item_gap >= 8);

    // An ordered list's text shares one edge however wide its numbers.
    const one = try Find.text(&tester, "First numbered");
    const ten = try Find.text(&tester, "Tenth numbered");
    try testing.expectEqual(one.x, ten.x);
}

test "list item geometry hangs text past the widest marker of its depth" {
    const testing = std.testing;
    // A bullet: a 7-point indent, the dot, 8 points, then the text at 20.
    const dot = listItemGeometry(0, list_dot, list_dot);
    try testing.expectEqual(@as(f32, 7), dot.marker_x);
    try testing.expectEqual(@as(f32, 20), dot.text_x);
    try testing.expectEqual(list_marker_gap, dot.text_x - (dot.marker_x + list_dot));
    // Nested one deeper: indented by the same step, its dot under the
    // parent's text.
    const nested = listItemGeometry(1, list_dot, list_dot);
    try testing.expectEqual(@as(f32, 20), nested.indent);
    try testing.expectEqual(@as(f32, 40), nested.text_x);
    try testing.expect(nested.marker_x > dot.text_x);
    // "1." beside "10.": one text edge, the narrow number right-aligned to
    // the wide one, and never left of the paragraph's edge.
    const one = listItemGeometry(0, 12, 20);
    const ten = listItemGeometry(0, 20, 20);
    try testing.expectEqual(one.text_x, ten.text_x);
    try testing.expectEqual(one.marker_x + 12, ten.marker_x + 20);
    try testing.expect(ten.marker_x >= 0);
    // A task's 13-point check keeps the full gap.
    const task = listItemGeometry(0, 13, 13);
    try testing.expectEqual(list_marker_gap, task.text_x - (task.marker_x + 13));
    try testing.expect(task.marker_x >= 0);
}

test "list items sit 8 apart and 8 below their lead-in; other blocks 12" {
    const testing = std.testing;
    const p: md.Block = .{ .paragraph = .{ .text = "", .spans = &.{} } };
    const li: md.Block = .{ .item = .{ .depth = 0, .marker = "•", .text = .{ .text = "", .spans = &.{} } } };
    const code: md.Block = .{ .code = .{ .lang = "", .text = "" } };
    try testing.expectEqual(@as(f32, 8), blockGap(li, li));
    try testing.expectEqual(@as(f32, 8), blockGap(p, li));
    try testing.expectEqual(@as(f32, 12), blockGap(li, p));
    try testing.expectEqual(@as(f32, 12), blockGap(p, p));
    try testing.expectEqual(@as(f32, 12), blockGap(li, code));
    try testing.expectEqual(@as(f32, 12), blockGap(code, li));
}

test "inline code keeps contrast on the accent wash and list markers are accent; task boxes muted and success" {
    const testing = std.testing;
    const colors = theme.builtin(false);
    const pal = inlinePalette(colors);
    try testing.expect(theme.contrast(pal.code, @import("themes.zig").over(colors.raised, pal.code_bg)) >= 4.5);
    try testing.expect(std.meta.eql(pal.code_bg, colors.accent_wash));
    try testing.expect(std.meta.eql(pal.link, colors.text));
    const paint = listPaint(colors);
    try testing.expect(std.meta.eql(paint.marker, colors.accent));
    try testing.expect(std.meta.eql(paint.task_open, colors.muted));
    try testing.expect(std.meta.eql(paint.task_done, colors.success));
    try testing.expectEqual(TaskMark.empty_box, taskMark(false));
    try testing.expectEqual(TaskMark.check, taskMark(true));
}

test "Codegraff Dark inline code is warm chip text on a warm wash over raised, not body text" {
    const testing = std.testing;
    const dark = @import("themes.zig").find("codegraff-dark") orelse return error.Missing;
    const colors = dark.colors;
    const pal = inlinePalette(colors);
    try testing.expect(!colors.inline_on_raised);
    try testing.expect(std.meta.eql(pal.code, colors.chip));
    try testing.expect(std.meta.eql(pal.code_bg, colors.chip_wash));
    try testing.expect(!std.meta.eql(pal.code, colors.text));
    try testing.expect(!std.meta.eql(pal.code, colors.accent));
    try testing.expect(!std.meta.eql(pal.code_bg, colors.raised));
    try testing.expect(!std.meta.eql(pal.code_bg, colors.accent_wash));
    try testing.expect(theme.contrast(pal.code, pal.code_bg) >= 9);
    const paint = listPaint(colors);
    try testing.expect(std.meta.eql(paint.marker, colors.accent));
    const aliased = @import("themes.zig").find("graff-moon") orelse return error.Missing;
    try testing.expect(std.meta.eql(inlinePalette(aliased.colors).code, pal.code));
    try testing.expect(std.meta.eql(inlinePalette(aliased.colors).code_bg, pal.code_bg));
}

test "code in a list item starts on that item's text edge; other blocks on the paragraph's" {
    const testing = std.testing;
    const text_x = [_]f32{ 27, 47, 0, 0, 0, 0, 0 };
    const in_item: md.Block = .{ .code = .{ .lang = "", .text = "", .list_depth = 0 } };
    const in_nested: md.Block = .{ .code = .{ .lang = "", .text = "", .list_depth = 1 } };
    const in_unseen: md.Block = .{ .code = .{ .lang = "", .text = "", .list_depth = 2 } };
    const top: md.Block = .{ .code = .{ .lang = "", .text = "" } };
    const p: md.Block = .{ .paragraph = .{ .text = "", .spans = &.{} } };
    try testing.expectEqual(@as(f32, 27), blockIndent(in_item, &text_x));
    try testing.expectEqual(@as(f32, 47), blockIndent(in_nested, &text_x));
    try testing.expectEqual(3 * list_hang, blockIndent(in_unseen, &text_x));
    try testing.expectEqual(@as(f32, 0), blockIndent(top, &text_x));
    try testing.expectEqual(@as(f32, 0), blockIndent(p, &text_x));
    // The edge it hangs on is the item's own text edge.
    try testing.expectEqual(listItemGeometry(0, 12, 20).text_x, blockIndent(.{ .code = .{ .lang = "", .text = "", .list_depth = 0 } }, &.{listItemGeometry(0, 12, 20).text_x}));
}

test "streaming veil deterministic block and cell ids prevent replaying finished blocks" {
    const testing = std.testing;
    // Block 0 paragraph and table cells keep identical ids as new table rows stream in.
    try testing.expectEqual(veilElemId(0, 0, 0, 0), veilElemId(0, 0, 0, 0));
    try testing.expect(veilElemId(0, 0, 0, 0) != veilElemId(1, 0, 0, 0));
    try testing.expect(veilElemId(1, 2, 0, 0) != veilElemId(1, 3, 1, 0));
    try testing.expect(veilElemId(1, 3, 1, 0) != veilElemId(1, 3, 1, 1));
}

test "render cache keeps a growing transcript and its code in frame storage until settled" {
    const testing = std.testing;
    const Transcript = @import("transcript.zig");
    const Fixture = struct {
        app: @import("app.zig").App,
        serial: usize = 0,
        status: Transcript.EntryStatus = .streaming,

        fn view(f: *@This(), c: *ui.Context) void {
            f.app.markdown_cache.beginFrame();
            var buf: [512]u8 = undefined;
            const prefix = "Synthetic prefix";
            @memcpy(buf[0..prefix.len], prefix);
            @memset(buf[prefix.len..][0..f.serial], 'x');
            const tail = std.fmt.bufPrint(buf[prefix.len + f.serial ..], "\n\n```zig\nconst step = {d};\n```", .{f.serial}) catch unreachable;
            const source = buf[0 .. prefix.len + f.serial + tail.len];
            // Give the transcript path caller-owned bytes; no borrowed source
            // may survive into layout after these bytes are overwritten.
            const entry: Transcript.Entry = .{ .id = @constCast("reply"), .role = .assistant, .status = f.status };
            var part: Transcript.Part = .{ .id = @constCast("part"), .kind = .text };
            part.text.items = source;
            @import("view_transcript.zig").streamMarkdown(c, &f.app, theme.fallback(true), &entry, &part, null);
            @memset(source, '?');
        }
    };
    theme.registerFonts();
    var f: Fixture = .{ .app = .init(testing.allocator, testing.io, 1) };
    defer f.app.deinit();
    f.app.offscreen = true;
    var tester: ui.Tester = undefined;
    try tester.init(testing.allocator, .init(&f, Fixture.view), .{ .width = 620, .height = 500 });
    defer tester.deinit();
    for (1..97) |i| {
        f.serial = i;
        // Exercise both transcript modes in this offscreen Tester: native
        // balancing/veil enabled, then the deterministic scene path.
        f.app.offscreen = i > 48;
        tester.frame();
        try testing.expectEqual(@as(usize, 0), f.app.markdown_cache.entries.items.len);
        if (i == 48) try testing.expect(tester.hasText("const step = 48;"));
    }
    try testing.expect(tester.containsText("Synthetic prefix"));
    try testing.expect(tester.hasText("const step = 96;"));
    f.status = .complete;
    tester.frame();
    try testing.expectEqual(@as(usize, 2), f.app.markdown_cache.entries.items.len);
    try testing.expect(tester.containsText("Synthetic prefix"));
    try testing.expect(tester.hasText("const step = 96;"));
    tester.frame();
    try testing.expectEqual(@as(usize, 2), f.app.markdown_cache.entries.items.len);
}

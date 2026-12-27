//! A turn's tool calls as the activity card (DESIGN.md "The quiet list:
//! one container, one line per item"): one quiet summary line, and opened,
//! one bordered card of one-line rows separated by hairlines, each row's
//! detail folding open inside the card under it. A turn's latest todo is its
//! own checklist card. The words are `activity_card`'s rules.
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const tr = @import("transcript.zig");
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const tools = @import("tools.zig");
const rules = @import("tool_rows.zig");
const chrome = @import("view_tool_rows.zig");
const state = @import("tool_ui_state.zig");
const transcript_view = @import("view_transcript.zig");
const file_icons = @import("file_icons.zig");
const card = @import("activity_card.zig");
const images = @import("app_attachment_images.zig");
const activateRow = @import("control_behavior.zig").activateIndex;
const zoom_view = @import("view_image_zoom.zig");

const Arrival = struct {
    row: state.Row = .{},
    progress: f32 = 1,
    jump: bool = false,
    folding: bool = false,
};

pub fn group(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, parts: []const tr.Part, tail: bool, parent: ?[]const u8) void {
    // Keyed by its first call that isn't a plan: the turn's live plan is held
    // out of its group (`activity_card.liveTodo`) and goes back in when a
    // later plan takes its place, which would otherwise make the group the
    // person opened a new, closed one. Keys from before still open it.
    const key = c.print("{s}/{s}/{s}", .{ parent orelse "", e.id, groupAnchor(parts) });
    const first = c.print("{s}/{s}/{s}", .{ parent orelse "", e.id, parts[0].id });
    const legacy = c.print("{s}/{s}", .{ e.id, parts[0].id });
    // Current GPUI on macOS keeps work behind its summary even at the
    // streaming tail; other desktop platforms retain tail auto-open.
    const auto = tail and builtin.os.tag != .macos;
    var open = a.view.groups.get(key) orelse a.view.groups.get(first) orelse a.view.groups.get(legacy) orelse auto;
    const box = ui.div(c).column().wFull();
    defer box.end();
    const arrivals = c.alloc().alloc(Arrival, parts.len) catch return;
    var failure: ?usize = null;
    // Keep transcript storage and group/detail keys chronological. Only the
    // displayed rows run newest-first; the arrival stagger follows that order.
    for (arrivals, 0..) |*arrival, i| {
        const p = &parts[parts.len - 1 - i];
        // First in reading order. A blocked command or an empty grep may
        // carry the same wire error bit, but neither is a failure.
        // One that left no output has nothing to show.
        if (failure == null and p.tool == .exec and rules.hasResult(p) and @import("tool_outcome.zig").of(p) == .failed) failure = i;
        const id = state.key(parent, e.id, p.id);
        const r = a.view.tool_ui.observe(a.gpa, id, e.status != .streaming or (p.kind != .reasoning and p.resolved), e.status == .streaming, c.time, 0.090 + @as(f64, @floatFromInt(@min(i, 12))) * 0.065);
        arrival.* = .{ .row = r, .progress = rules.rowProgress(r.reveal, c.time, c.reduced_motion) };
    }
    {
        // The failure shortcut can arrive after the group is on screen.
        // Keep the same hit target through both resolution and turn finish.
        const height = card.hit_target;
        const line = ui.div(c).row().wFull().h(height).itemsCenter().clip();
        defer line.end();
        const label = tools.desktopLabel(c.alloc().alloc(u8, 320) catch return, parts, e.status == .streaming);
        const width = if (c.rects.get(c.node(line.index).id)) |r| r.w else @import("view_composer.zig").dockedWidth(transcript_view.paneWidth(c, a), transcript_view.column_w);
        const action_st = kit.style(c, 12, 18, .{ .color = k.muted, .weight = .medium });
        const action = "Show failure";
        const action_w = if (!open and failure != null) c.text.width(action, action_st) + 16 else 0;
        const title_w = @import("motion_rules.zig").toolGroupTitleCap(width, 28, 8);
        const words = action_w > 0 and title_w - action_w >= c.text.width(label, kit.style(c, kit.type_body, 18, .{}));
        const reserve: f32 = if (action_w == 0 or words) action_w else card.hit_target;
        {
            const h = kit.pressFeedback(ui.div(c).row().grow().w(0).h(height).gap(6).pr(4).itemsCenter().rounded(4).clip().control().hover(k.wash(0.04)));
            defer h.end();
            const hot = h.hovered();
            if (activateRow(c, h.index, k, label, true, open)) a.view.toggleGroup(a.gpa, key, open);
            const slot = ui.div(c).row().size(22, 18).center();
            chrome.chevron(c, k, open, 14);
            slot.end();
            const active = e.status == .streaming and for (parts) |p| {
                if (p.kind == .reasoning or (p.kind == .tool and !p.resolved)) break true;
            } else false;
            const title_slot = ui.div(c).row().grow().w(0).clip();
            defer title_slot.end();
            chrome.title(c, k, label, parts, active, hot, @max(0, title_w - reserve));
        }
        if (failure) |i| if (!open) {
            const hint = "Show first failed command";
            const button = @import("view_tooltip.zig").on(kit.pressFeedback(ui.div(c).row().size(reserve, height).center().rounded(4).control().hover(k.wash(0.06))), k, .{ .text = hint });
            defer button.end();
            if (activateRow(c, button.index, k, hint, true, false)) {
                a.view.toggleGroup(a.gpa, key, false);
                open = true;
                arrivals[i].jump = true;
            }
            if (words) ui.text(c, action, action_st) else icons.icon(c, .@"danger-triangle", 15, k.danger, 0);
        };
    }
    const fold_id = state.key(parent, key, "group-fold");
    const initial_height = 6 + 2 + @as(f32, @floatFromInt(parts.len)) * (card.row_height + card.hairline) + rules.footer_gap + rules.footer_height;
    const fold = a.view.tool_ui.fold(a.gpa, fold_id, open, if (a.view.tool_ui.folds.contains(fold_id)) 0 else initial_height, c.time, c.reduced_motion);
    const is_animating = fold.animating(c.time, c.reduced_motion);
    if (!open and !is_animating) return;
    var viewport = ui.div(c).column().wFull().clip();
    if (is_animating and fold.natural > 0) viewport = viewport.h(fold.height(c.time, c.reduced_motion));
    defer viewport.end();
    const children = ui.div(c).column().wFull().pt(6);
    defer children.end();
    rememberHeight(c, a, fold_id, children.index);
    if (is_animating) c.animationFrame();
    {
        const box_card = cardBox(c, k);
        defer box_card.end();
        for (arrivals, 0..) |*arrival, i| {
            const p = &parts[parts.len - 1 - i];
            if (i > 0) hairline(c, k);
            ui.key(c, c.print("tool-{s}", .{p.id}));
            arrival.folding = is_animating;
            rowImpl(c, a, k, e, p, parent, arrival.*);
            if (arrival.progress < 1 and !c.reduced_motion) c.animationFrame();
        }
    }
    groupFooter(c, a, k, e, parts, parent);
}

/// Outside the card, keep the access map available even when compact
/// mode skips the group summary. Only live turns need a diff summary.
pub fn groupFooter(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, parts: []const tr.Part, parent: ?[]const u8) void {
    const footer = ui.div(c).row().wFull().h(rules.footer_height + rules.footer_gap).pt(rules.footer_gap).gap(12).itemsCenter();
    defer footer.end();
    {
        const summary = ui.div(c).row().grow().w(0).clip();
        defer summary.end();
        // Finished groups summarise their files while the turn runs; once
        // it is done the turn's line under the reply says it, once
        // (view_turn_work.zig), so the footer doesn't repeat it.
        if (e.status == .streaming and !rules.live(parts)) chrome.summary(c, k, rules.diffs(c.alloc(), parts));
    }
    if (parent) |chat| {
        const access = kit.pressFeedback(ui.div(c).row().h(rules.footer_height).px(6).gap(5).itemsCenter().rounded(6).control().hover(k.ink(0.06)));
        defer access.end();
        icons.icon(c, .widget, 12, k.faint, 0);
        ui.text(c, "Tool access", kit.style(c, 11, 18, .{ .color = if (access.hovered()) k.text else k.faint }));
        if (access.clicked()) @import("view_tool_access.zig").open(a, chat);
    }
}

/// The part a group is keyed by: its first that isn't a plan (a todo call),
/// else its first. Plans are the only parts that move in and out of a group.
pub fn groupAnchor(parts: []const tr.Part) []const u8 {
    for (parts) |p| if (!(p.kind == .tool and p.tool == .todo)) return p.id;
    return parts[0].id;
}

/// The activity and checklist cards' container: 12 px corners, a 1 px edge
/// in `border`, no fill and no shadow. It clips to its corners, so a row's
/// hover tint never pokes past them.
fn cardBox(c: *ui.Context, k: theme.Colors) ui.Div {
    return ui.div(c).column().wFull().p(card.hairline).rounded(card.radius).border(k.border).borderW(card.hairline).clip();
}

/// The hairline between two rows, across the card's whole inside.
fn hairline(c: *ui.Context, k: theme.Colors) void {
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = card.hairline }, .background = k.border }, .none, null);
}

/// Calls that aren't folded behind a summary (a subagent, an app call, a
/// live step in compact mode) in one card of their own.
pub fn rows(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, parts: []const tr.Part, parent: ?[]const u8) void {
    if (parts.len == 0) return;
    const box = cardBox(c, k);
    defer box.end();
    for (parts, 0..) |*p, i| {
        if (i > 0) hairline(c, k);
        ui.key(c, c.print("tool-{s}", .{p.id}));
        rowImpl(c, a, k, e, p, parent, observed(c, a, e, p, parent));
    }
}

/// One call on its own, in a card of one row.
pub fn row(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, p: *const tr.Part, last: bool, parent: ?[]const u8) void {
    _ = last;
    const box = cardBox(c, k);
    defer box.end();
    rowImpl(c, a, k, e, p, parent, observed(c, a, e, p, parent));
}

/// A live call's clock, so its row can show how long it has run.
fn observed(c: *ui.Context, a: *App, e: *const tr.Entry, p: *const tr.Part, parent: ?[]const u8) Arrival {
    if (e.status != .streaming or p.kind != .tool or p.resolved) return .{};
    const r = a.view.tool_ui.observe(a.gpa, state.key(parent, e.id, p.id), false, true, c.time, 0);
    return .{ .row = r, .progress = 1 };
}

/// A tool row's launcher for the MCP app its result carries: its own
/// control, so the row keeps its result and output. Named for what it opens.
/// Its target is at least 32 pt (DESIGN.md rule 1) around the 22 pt pill.
fn openAppButton(c: *ui.Context, a: *App, k: theme.Colors, p: *const tr.Part, parent: ?[]const u8, h: f32) void {
    const owner = parent orelse return;
    const m = if (p.mcp_app) |*m| m else return;
    const name = if (m.title) |t| (if (t.len > 0) t else m.server_name) else m.server_name;
    ui.key(c, c.print("open-app/{s}", .{p.id}));
    var hit = kit.pressFeedback(ui.div(c).row().minW(32).h(@max(h, 32)).px(2).itemsCenter().control());
    hit = @import("view_tooltip.zig").on(hit, k, .{ .text = c.print("Open {s} from {s}", .{ name, m.server_name }) });
    const clicked = activateRow(c, hit.index, k, c.print("Open {s}", .{name}), true, false);
    defer hit.end();
    const pill = ui.div(c).row().h(@min(h, 22)).px(8).gap(5).itemsCenter().rounded(6).border(if (hit.hovered()) k.border_strong else k.border).borderW(1).bg(if (hit.hovered()) k.hover else ui.Color.transparent);
    defer pill.end();
    icons.icon(c, .widget, 12, if (hit.hovered()) k.text else k.muted, 0);
    ui.text(c, "Open app", kit.style(c, 12, 16, .{ .color = if (hit.hovered()) k.text else k.muted }));
    if (clicked) @import("app_mcp_apps.zig").openFromPart(a, owner, p.id, m, p.output, p.saved_view);
}

/// What the row's app ran without asking, because its server marks those
/// tools read-only: one quiet line each, at the caption size in the muted
/// color, under the row's own text ("list_seats ran · read-only").
fn readOnlyRuns(c: *ui.Context, a: *App, k: theme.Colors, chat: []const u8, part_id: []const u8) void {
    const apps = @import("app_mcp_apps.zig");
    var buf: [apps.max_read_only_runs]apps.ReadOnlyRun = undefined;
    const runs = apps.readOnlyRunsFor(a, chat, part_id, &buf);
    if (runs.len == 0) return;
    ui.key(c, c.print("read-only-runs/{s}", .{part_id}));
    const box = ui.div(c).column().wFull().px(card.pad_x).pb(8).gap(2);
    defer box.end();
    for (runs) |r| {
        const line = c.alloc().alloc(u8, 200) catch return;
        ui.text(c, apps.readOnlyLine(line, r), kit.tabular(kit.style(c, 11, 16, .{ .color = if (r.failed) k.danger_muted else k.muted })));
    }
}

/// One piece of a row's right-aligned metadata.
const Meta = struct {
    text: []const u8,
    color: ui.Color,
    tabular: bool = true,
    /// The soft success chip behind a passed result (`kit.chipColors`).
    chip: bool = false,
    /// Sits closer to the piece before it (a diff's "−3" after its "+8").
    tight: bool = false,
};

const meta_st_line: f32 = 16;
const chip_pad: f32 = 6;
const chevron_slot: f32 = 16;
const tight_gap: f32 = 4;

fn metaWidth(c: *ui.Context, metas: []const Meta) f32 {
    var w: f32 = 0;
    for (metas, 0..) |m, i| {
        if (i > 0) w += if (m.tight) tight_gap else card.meta_gap;
        w += c.text.width(m.text, metaStyle(c, m)) + if (m.chip) 2 * chip_pad else 0;
    }
    return w;
}

fn metaStyle(c: *ui.Context, m: Meta) ui.TextStyle {
    return kit.style(c, card.meta_size, meta_st_line, .{ .tabular = m.tabular, .color = m.color, .weight = if (m.chip) .medium else .regular });
}

/// A thumbnail ready to draw: which bytes, under which key, at what size.
const Thumb = struct { bytes: []const u8, key: []const u8, natural: ui.Size };

fn thumbFor(c: *ui.Context, image: ?*images.Image) ?Thumb {
    const im = image orelse return null;
    const st: card.ImageStatus = switch (im.status) {
        .loading => .loading,
        .ready => .ready,
        .failed => .failed,
    };
    const source = card.thumbSourceFor(st, card.original(im.bytes.items), im.preview.items.len);
    const bytes = switch (source) {
        .none => return null,
        .preview => im.preview.items,
        .original => im.bytes.items,
    };
    const key = c.print("tool-thumb:{s}:{s}:{x}:{s}", .{ im.device, im.path, im.content_hash, @tagName(source) });
    // A picture its header can't describe is no picture: no broken glyph.
    const natural = ui.imageSize(c, key, bytes) orelse return null;
    return .{ .bytes = bytes, .key = key, .natural = natural };
}

/// The thumbnail: filled to its 44 × 28 box with the picture cropped, never
/// letterboxed, 4 px corners and a hairline edge drawn over the picture's own.
/// Returns its box's node, which an enlarged picture grows out of.
fn drawThumb(c: *ui.Context, k: theme.Colors, t: Thumb) u32 {
    const box: ui.Size = .{ .w = card.thumb_w, .h = card.thumb_h };
    const holder = ui.div(c).row().size(box.w, box.h).rounded(card.thumb_radius).border(k.border).borderW(card.hairline).clip();
    defer holder.end();
    _ = ui.image(c, .{ .key = t.key, .source = .{ .encoded = t.bytes }, .box = box, .radius = card.thumb_radius, .part = @import("image_zoom.zig").coverPart(.{ .w = t.natural.w, .h = t.natural.h }, .{ .w = box.w, .h = box.h }) });
    // The edge on top of the pixels, so a picture's own border colours
    // can't hide it.
    const edge = ui.div(c).absolute().offset(0, 0).size(box.w, box.h).rounded(card.thumb_radius).border(k.border).borderW(card.hairline);
    edge.end();
    return holder.index;
}

fn rowImpl(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, p: *const tr.Part, parent: ?[]const u8, arrival: Arrival) void {
    const aw = @import("agent_work.zig");
    const live = e.status == .streaming;
    const is_todo_list = p.tool == .todo and p.todo_items.len > 0;
    const live_prog = @import("app_progress.zig").forChat(a, parent).find(p.id);
    const ag_state = if (p.agent) aw.resolveAgentState(if (live_prog) |lp| lp.state else null, p.subagent_status, p.resolved, p.is_error, live) else .completed;
    const agent_linked = (p.agent or p.agent_communication) and p.subagent_ref.len > 0 and p.subagent_title.len > 0 and parent != null;
    // A live MCP app keeps its row ordinary (result, expandable output)
    // and opens from its own "Open app" control (`openAppButton`).
    const view_linked = p.saved_view != null and p.mcp_app == null and parent != null;
    const linked = agent_linked or view_linked;
    const ordinary = p.kind == .tool and !p.agent and !view_linked;
    const detail_key = c.print("detail/{s}/{s}/{s}", .{ parent orelse "", e.id, p.id });
    // Older snapshots can omit resolved, but a finished turn cannot still
    // be running. Keep any real result without inventing a start time.
    var effective = p.*;
    if (!live or p.output.len > 0 or p.output_ref.len > 0 or p.is_error) effective.resolved = true;
    const result = if (ordinary) rules.result(c.alloc(), &effective, if (live) arrival.row.elapsed(c.time) else null) else rules.Result.settled;
    const words = card.row(c.alloc(), &effective, live);
    const status = card.status(&effective, live, if (p.agent) ag_state else null);

    // The chat's own pictures: the same rule, cache and jail as reply pictures.
    const chat = if (parent) |id| a.findChat(id) else null;
    const cwd = if (chat) |ch| ch.cwd else null;
    const picture_path = card.thumbnailPath(c.alloc(), cwd, &effective);
    const image = if (picture_path) |path| images.get(a, parent, path) else null;
    // The turn's pictures, which Left and Right step through when enlarged.
    const picture_group = std.hash.Wyhash.hash(0x1a6e, c.print("{s}/{s}", .{ parent orelse "", e.id }));
    // A path inside the chat's checkout opens in the side pane.
    const relative: ?[]const u8 = if (words.kind == .path and p.path.len > 0 and parent != null and a.selected != null and std.mem.eql(u8, a.selected.?, parent.?) and cwd != null)
        rules.workspacePath(c.alloc(), cwd.?, p.path)
    else
        null;

    var item = ui.div(c).column().wFull();
    if (arrival.progress < 1) item = item.h(card.row_height * arrival.progress).clip().motion(.{ .opacity = arrival.progress });
    defer item.end();
    var head = ui.div(c).row().wFull().h(card.row_height).px(card.pad_x).itemsCenter();
    const head_rect = c.rects.get(c.node(head.index).id);
    if (head_rect == null) c.animationFrame();
    const col_est = @import("view_composer.zig").dockedWidth(transcript_view.paneWidth(c, a), transcript_view.column_w);
    const head_w = if (head_rect) |r| r.w else @max(0, col_est - 2 * card.hairline);
    const inner = @max(0, head_w - 2 * card.pad_x);

    const verb_st = kit.style(c, card.verb_size, 18, .{ .color = k.muted });
    const code = words.kind == .path or words.kind == .url or words.kind == .command;
    const obj_st = if (code)
        kit.style(c, card.code_size, 18, .{ .mono = true, .color = k.text })
    else
        kit.style(c, card.verb_size, 18, .{ .color = k.text });

    // Metadata: what the call came to, then its status word.
    var metas: std.ArrayList(Meta) = .empty;
    if (ordinary) switch (result) {
        .running => |ms| if (ms) |elapsed| {
            const buf = c.alloc().alloc(u8, 32) catch return;
            metas.append(c.alloc(), .{ .text = rules.timer(buf, elapsed), .color = k.muted }) catch {};
        },
        .summary => |text| metas.append(c.alloc(), .{ .text = text, .color = k.muted }) catch {},
        .diff => |d| {
            if (d.additions > 0) metas.append(c.alloc(), .{ .text = c.print("+{d}", .{d.additions}), .color = k.diff_add }) catch {};
            if (d.deletions > 0) metas.append(c.alloc(), .{ .text = c.print("−{d}", .{d.deletions}), .color = k.diff_del, .tight = d.additions > 0 }) catch {};
        },
        .passed => |text| {
            const tone = kit.chipColors(k, .success);
            metas.append(c.alloc(), .{ .text = text, .color = tone.ink, .tabular = false, .chip = true }) catch {};
        },
        .failed, .settled => {},
    };
    // A running call's status slot is its timer; a running subagent's verb
    // already says so, and its slot shows the latest line of its progress.
    if (p.agent and status == .running) {
        if (if (live_prog) |lp| aw.lastProgressLine(lp.output) else aw.lastProgressLine(p.subagent_tail)) |line| {
            const st = kit.style(c, card.meta_size, meta_st_line, .{ .color = k.muted });
            metas.append(c.alloc(), .{ .text = kit.ellipsized(c, line, st, 180), .color = k.muted, .tabular = false }) catch {};
        }
    }
    const timing_start = metas.items.len;
    if (!live) if (p.tool_ms) |ms| {
        var buf: [32]u8 = undefined;
        metas.append(c.alloc(), .{ .text = c.print("{s}", .{rules.workTime(&buf, ms)}), .color = k.muted }) catch {};
        if (p.output_bytes) |bytes| {
            const size = if (bytes < 1000) c.print("{d} B", .{bytes}) else c.print("{s}", .{@import("file_preview.zig").sizeLabel(&buf, bytes)});
            metas.append(c.alloc(), .{ .text = size, .color = k.muted }) catch {};
        }
    };
    var timing_end = metas.items.len;
    if (status != .none and status != .running) {
        metas.append(c.alloc(), .{ .text = card.statusWord(status), .color = if (card.statusTone(status) == .danger) k.danger else k.muted, .tabular = false }) catch {};
    }

    const open_preview_key = picture_path != null;
    const preview_open = open_preview_key and a.view.groupOpen(detail_key, false);
    const thumb = if (preview_open) null else thumbFor(c, image);
    const has_app = p.mcp_app != null and parent != null;
    const app_w: f32 = if (has_app) 32 + 80 else 0;

    const verb_w = c.text.width(words.verb, verb_st);
    const obj_w = c.text.width(words.object, obj_st);
    var meta_w = metaWidth(c, metas.items);
    const thumb_room: f32 = if (thumb != null) card.thumb_w + card.meta_gap else 0;
    // The room the object has with a chevron at the end: a conservative
    // measure of whether its header says everything.
    const chevron_room = chevron_slot + card.meta_gap;
    const fixed = verb_w + (if (words.object.len > 0) card.verb_gap else 0) + thumb_room + app_w;
    // Metadata gives way before the object does: the object keeps at least
    // its first few characters.
    const keep = @min(obj_w, c.text.width(firstChars(words.object, 4), obj_st) + c.text.width("…", obj_st));
    // Give up size, then timing, before sacrificing a failure or result.
    while (timing_end > timing_start and inner - fixed - chevron_room - meta_w - card.meta_gap < keep) {
        timing_end -= 1;
        _ = metas.orderedRemove(timing_end);
        meta_w = metaWidth(c, metas.items);
    }
    const with_meta = inner - fixed - chevron_room - (if (meta_w > 0) meta_w + card.meta_gap else 0);
    const show_meta = meta_w > 0 and with_meta >= keep;
    const header_fits = obj_w <= (if (show_meta) with_meta else inner - fixed - chevron_room);

    const has_preview = picture_path != null;
    const has_detail = !linked and (has_preview or is_todo_list or rules.hasVisibleBody(c.alloc(), p, header_fits));
    if (arrival.jump and has_detail and !a.view.groupOpen(detail_key, false)) a.view.toggleGroup(a.gpa, detail_key, false);
    const open = has_detail and a.view.groupOpen(detail_key, p.kind == .reasoning);
    const has_chevron = linked or has_detail;
    const room = @max(0, inner - fixed - (if (has_chevron) chevron_room else 0) - (if (show_meta) meta_w + card.meta_gap else 0));
    // A file row keeps its file type's own badge beside the name: it says
    // which kind of file, which the words don't. It never costs the name
    // its whole text, nor its first few characters.
    const badge_room = badge_size + badge_gap;
    const badge = words.kind == .path and p.path.len > 0 and
        (room - badge_room >= obj_w or (obj_w > room and room - badge_room >= keep));
    const obj_room = if (badge) room - badge_room else room;

    if (has_detail or linked) {
        head = kit.pressFeedback(head.control().hover(k.ink(0.04)));
        const label = if (words.object.len > 0) c.print("{s} {s}", .{ words.verb, words.object }) else words.verb;
        if (activateRow(c, head.index, k, label, true, open)) {
            if (agent_linked) {
                @import("app_subagents.zig").open(a, parent.?, p);
            } else if (view_linked) {
                @import("app_browser.zig").openSaved(a, parent.?, p.saved_view.?);
            } else a.view.toggleGroup(a.gpa, detail_key, p.kind == .reasoning);
        }
    }
    {
        defer head.end();
        ui.text(c, words.verb, verb_st);
        // As tall as a pointer target, so the file name's own link is one.
        const slot = ui.div(c).row().grow().w(0).h(card.hit_target).pl(if (words.object.len > 0) card.verb_gap else 0).itemsCenter().clip();
        c.node(slot.index).layout_dependent = true;
        {
            defer slot.end();
            if (words.object.len > 0) {
                const cut = if (card.truncation(words.kind) == .middle) chrome.middleEllipsized(c, words.object, obj_st, obj_room) else kit.ellipsized(c, words.object, obj_st, obj_room);
                if (relative) |file| {
                    // The file name is a link of its own: it opens the file.
                    var link = ui.div(c).row().h(card.hit_target).itemsCenter().control();
                    link = @import("view_tooltip.zig").on(link, k, .{ .text = c.print("Open {s}", .{p.path}) });
                    defer link.end();
                    if (activateRow(c, link.index, k, c.print("Open {s}", .{words.object}), true, false)) @import("app_files.zig").openFile(a, file);
                    if (badge) fileBadge(c, k, p.path);
                    ui.text(c, cut, obj_st);
                } else {
                    if (badge) fileBadge(c, k, p.path);
                    ui.text(c, cut, obj_st);
                }
            }
        }
        if (show_meta) {
            const strip = ui.div(c).row().pl(card.meta_gap).itemsCenter();
            defer strip.end();
            for (metas.items, 0..) |m, i| {
                const gap = ui.div(c).row().pl(if (i == 0) 0 else if (m.tight) tight_gap else card.meta_gap).itemsCenter();
                defer gap.end();
                if (m.chip) {
                    const tone = kit.chipColors(k, .success);
                    const pill = ui.div(c).row().h(18).px(chip_pad).itemsCenter().rounded(5).bg(tone.fill);
                    defer pill.end();
                    ui.text(c, m.text, metaStyle(c, m));
                } else ui.text(c, m.text, metaStyle(c, m));
            }
        }
        if (ordinary and result == .running and !c.reduced_motion) kit.loaderFrame(c, 0.1) else if (ordinary and result == .running) c.frameIn(1);
        if (has_app) {
            const slot_app = ui.div(c).row().pl(card.meta_gap).itemsCenter();
            defer slot_app.end();
            openAppButton(c, a, k, p, parent, card.row_height - 4);
        }
        if (thumb) |t| {
            const slot_thumb = ui.div(c).row().pl(card.meta_gap).itemsCenter();
            defer slot_thumb.end();
            // Its own control, a 32 px target around the 44 × 28 picture:
            // a press enlarges the picture out of it (the row folds only
            // from the rest of the row).
            const label = c.print("Enlarge {s}", .{file_icons.basename(p.path)});
            ui.key(c, "thumb");
            var hit = ui.div(c).row().w(card.thumb_w).h(card.hit_target).itemsCenter().control();
            hit = @import("view_tooltip.zig").on(hit, k, .{ .text = label });
            const pressed = activateRow(c, hit.index, k, label, true, false);
            const box = drawThumb(c, k, t);
            hit.end();
            if (image) |im| {
                const origin: zoom_view.Origin = .{ .node = box, .control = hit.index, .radius = card.thumb_radius, .group = picture_group };
                zoom_view.observe(c, a, parent, im, origin);
                if (pressed) switch (@import("image_zoom.zig").pressAction(.thumbnail, zoom_view.canOpen(c, im))) {
                    .enlarge => zoom_view.open(c, a, parent, im, origin),
                    .toggle_row => a.view.toggleGroup(a.gpa, detail_key, p.kind == .reasoning),
                    else => {},
                };
            }
        }
        if (has_chevron) {
            const outer = ui.div(c).row().pl(card.meta_gap).itemsCenter();
            defer outer.end();
            const slot_chev = ui.div(c).row().size(chevron_slot, chevron_slot).center();
            defer slot_chev.end();
            // A page opens beside the chat: the arrow would say "on the web".
            const page = view_linked and p.saved_view.?.kind == .html;
            if (linked and !page) icons.icon(c, .@"arrow-up-right", 11, k.muted.alpha(0.8), 0) else chrome.chevron(c, k, open, 12);
        }
    }
    if (p.mcp_app != null) if (parent) |chat_id| readOnlyRuns(c, a, k, chat_id, p.id);
    if (!has_detail) return;
    // The whole command, path or query, when the header shows less of it.
    const call: ?[]const u8 = if (p.kind != .tool or p.agent or is_todo_list or has_preview) null else blk: {
        const full = rules.fullCall(c.alloc(), p) orelse break :blk if (header_fits) null else words.object;
        const shown = if (p.path.len > 0) file_icons.basename(p.path) else p.text.items;
        break :blk if (header_fits and rules.hasResult(p) and std.mem.eql(u8, full, shown)) null else full;
    };
    const fold_id = state.key(parent, detail_key, "detail-fold");
    const plan = if (has_preview) previewPlan(c, image, inner) else null;
    const initial_height = if (plan) |pl| pl.height + detail_pad_bottom else if (is_todo_list) 8 + @as(f32, @floatFromInt(p.todo_items.len)) * card.checklist_row_height else 8 + @as(f32, @floatFromInt(@as(usize, if (call != null) 1 else 0) + @min(24, std.mem.count(u8, p.output, "\n") + @intFromBool(p.output.len > 0)) + p.stats.len)) * 18;
    const fold = a.view.tool_ui.fold(a.gpa, fold_id, open, if (a.view.tool_ui.folds.contains(fold_id)) 0 else initial_height, c.time, c.reduced_motion);
    const is_animating = fold.animating(c.time, c.reduced_motion);
    if (!open and !is_animating) return;
    if (arrival.jump) c.focus = c.node(head.index).id;
    if (open and c.focus == c.node(head.index).id) revealFailure(c, item.index, arrival.jump, arrival.folding or is_animating);
    var clip = ui.div(c).column().wFull().clip();
    // A picture's stage holds its height until the fold has measured the
    // new one, then settles to it over the fold's 140 ms: one move, in one
    // direction (DESIGN.md quiet list, rule 6). Reduced motion snaps.
    const hold = plan != null and open and !c.reduced_motion;
    if ((is_animating or hold) and fold.natural > 0) clip = clip.h(fold.height(c.time, c.reduced_motion));
    defer clip.end();
    const body = ui.div(c).column().wFull().px(card.pad_x).gap(4).pb(detail_pad_bottom);
    defer body.end();
    if (plan != null) settleHeight(c, a, fold_id, body.index) else rememberHeight(c, a, fold_id, body.index);
    if (is_animating) c.animationFrame();
    if (p.kind == .reasoning) return transcript_view.streamMarkdown(c, a, k, e, p, parent);
    if (plan) |pl| return inlinePreview(c, a, k, parent, p, image, picture_group, inner, pl);
    if (is_todo_list) return checklistItems(c, k, p.todo_items, false);
    if (p.agent) return agentInlineDetail(c, a, parent, k, p, live_prog);
    if (call) |text| callText(c, a, parent, k, text);
    if (p.diff_new) |new| return transcript_view.editDiff(c, k, p, new);
    if (p.stats.len > 0) return transcript_view.statRows(c, k, p.stats);
    const blob = a.tool_blobs.get(p.output_ref);
    const text = if (blob) |b| (if (b.status == .ready) b.text else p.output) else p.output;
    // The output stays as the tool wrote it; only a real failure is in danger (#380).
    const failed = @import("tool_outcome.zig").of(p) == .failed;
    if (text.len > 0) textDetailLinked(c, a, parent, k, text, failed, if (blob != null and blob.?.status == .ready) 400 else 24);
    if (p.output_ref.len > 0 and (blob == null or blob.?.status != .ready)) {
        const loading = blob != null and blob.?.status == .loading;
        const action = ui.div(c).row().py(4).control();
        defer action.end();
        ui.text(c, if (loading) "Loading full output…" else if (blob != null and blob.?.status == .failed) "Retry full output" else "Show full output", .{ .size = 12, .color = k.muted });
        if (!loading and action.clicked()) a.fetchToolBlob(p.output_ref);
    }
}

/// What a call was made with, whole: it wraps where the header cut it. An
/// address keeps its link.
fn callText(c: *ui.Context, a: *App, parent: ?[]const u8, k: theme.Colors, text: []const u8) void {
    if (@import("browser_url.zig").findBareUrl(text, 0) != null) return textDetailLinked(c, a, parent, k, text, false, 24);
    const box = ui.div(c).column().wFull().py(4);
    c.node(box.index).style.selectable = true;
    defer box.end();
    ui.text(c, text, kit.style(c, 12, 18, .{ .mono = true, .wrap = true, .color = k.muted }));
}

/// Only the explicit jump scrolls. Wait for both folds to lay out, then
/// show the row and its output without moving a reader who can see both.
fn revealFailure(c: *ui.Context, item: u32, jump: bool, folding: bool) void {
    const pending = c.state(struct { frame: ?u64 = null }, "reveal-failure");
    if (!jump and pending.frame != c.frame) return;
    if (jump or folding) {
        pending.frame = c.frame + 1;
        c.animationFrame();
        return;
    }
    pending.frame = null;
    const r = c.rects.get(c.node(item).id) orelse return;
    var i = c.node(item).parent;
    while (i != std.math.maxInt(u32)) : (i = c.node(i).parent) {
        const n = c.node(i);
        if (!n.style.scroll) continue;
        const view = c.rects.get(n.id) orelse return;
        if (r.y >= view.y + 24 and r.y + r.h <= view.y + view.h) return;
        n.style.scroll_anchor = .{ .id = c.node(item).id, .y = 32 };
        c.scroll_follow.put(c.gpa, n.id, false) catch {};
        return;
    }
}

const badge_size: f32 = 14;
const badge_gap: f32 = 6;

/// A file's own type badge (`file_icons`, its authored colours, from the
/// shared SVG cache), just before its name.
fn fileBadge(c: *ui.Context, k: theme.Colors, path: []const u8) void {
    const slot = ui.div(c).row().pr(badge_gap).itemsCenter();
    defer slot.end();
    file_icons.icon(c, path, false, k.dark, badge_size);
}

/// The first `n` characters of `s`.
fn firstChars(s: []const u8, n: usize) []const u8 {
    var it = std.unicode.Utf8View.initUnchecked(s).iterator();
    var at: usize = 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const cp = it.nextCodepointSlice() orelse break;
        at += cp.len;
    }
    return s[0..at];
}

const detail_pad_bottom: f32 = 8;
const caption_h: f32 = 16;
const preview_line_h: f32 = 18;

/// What an opened image row shows, decided before it is drawn so the fold
/// knows its height.
const PreviewPlan = struct {
    mode: enum {
        /// The engine refused the read, or the bytes aren't a picture.
        failed,
        /// A large original with no copy coming (`previewUnavailable`).
        cant,
        /// Size unknown yet: the placeholder's height.
        placeholder,
        /// Size known, the bytes to draw not yet (the worker's copy is on
        /// its way): the picture's own box, held empty.
        held,
        picture,
    },
    natural: ?ui.Size = null,
    bytes: []const u8 = "",
    source: card.PreviewSource = .none,
    /// The picture box's height, without its edge (`activity_card.previewStage`).
    stage: f32 = 0,
    /// Everything the detail draws, without its bottom inset.
    height: f32,
};

fn previewPlan(c: *ui.Context, image: ?*images.Image, content_w: f32) PreviewPlan {
    const im = image orelse return .{ .mode = .failed, .height = preview_line_h };
    const st: card.ImageStatus = switch (im.status) {
        .loading => .loading,
        .ready => .ready,
        .failed => .failed,
    };
    if (st == .failed) return .{ .mode = .failed, .height = preview_line_h };
    const box_extra = 2 * card.hairline + card.preview_gap + caption_h;
    if (st == .loading) {
        const stage = card.previewStage(null, content_w);
        return .{ .mode = .placeholder, .stage = stage, .height = stage + box_extra };
    }
    // The original's own size, from its header (no decode).
    const size_key = c.print("tool-preview-size:{s}:{s}:{x}", .{ im.device, im.path, im.content_hash });
    const natural = ui.imageSize(c, size_key, im.bytes.items) orelse return .{ .mode = .failed, .height = preview_line_h };
    const orig = card.original(im.bytes.items);
    if (card.previewUnavailableFor(st, orig, im.large.items.len, images.copyPending(im))) return .{ .mode = .cant, .natural = natural, .height = preview_line_h };
    const stage = card.previewStage(.{ .w = natural.w, .h = natural.h }, content_w - 2 * card.hairline);
    const source = card.previewSourceFor(st, orig, im.large.items.len);
    const bytes = switch (source) {
        .none => return .{ .mode = .held, .natural = natural, .stage = stage, .height = stage + box_extra },
        .original => im.bytes.items,
        .large => im.large.items,
    };
    return .{ .mode = .picture, .natural = natural, .bytes = bytes, .source = source, .stage = stage, .height = stage + box_extra };
}

/// An image row opened: the picture inside the card under its row, scaled
/// down to fit and never past 1:1, its box exactly the picture's height when
/// its size is known (the placeholder's until then), with its pixel and byte
/// size under it. A large original waits for the worker's copy, or says it
/// can't be previewed here when none is coming; one that can't be loaded
/// says so on one line, with the engine's reason.
fn inlinePreview(c: *ui.Context, a: *App, k: theme.Colors, parent: ?[]const u8, p: *const tr.Part, image: ?*images.Image, picture_group: u64, content_w: f32, plan: PreviewPlan) void {
    ui.key(c, c.print("tool-preview-{s}", .{p.id}));
    const line_st = kit.style(c, 12, preview_line_h, .{ .color = k.muted });
    switch (plan.mode) {
        .failed => {
            var buf: [256]u8 = undefined;
            const reason = if (image) |im| images.failureReason(im) else null;
            return kit.ellipsisText(c, c.print("{s}", .{card.previewFailure(&buf, reason)}), line_st, content_w);
        },
        .cant => return kit.ellipsisText(c, card.cant_preview, line_st, content_w),
        else => {},
    }
    const im = image.?;
    const box = ui.div(c).column().wFull().h(plan.height).gap(card.preview_gap);
    defer box.end();
    if (plan.mode == .placeholder) {
        // The quiet placeholder: the stage keeps its height.
        ui.text(c, "Loading…", kit.style(c, card.meta_size, caption_h, .{ .color = k.faint }));
        return;
    }
    const nat = plan.natural.?;
    const fit = card.previewFit(.{ .w = nat.w, .h = nat.h }, content_w - 2 * card.hairline);
    if (fit.w >= 1 and fit.h >= 1) {
        const name = file_icons.basename(p.path);
        var holder = ui.div(c).row().size(fit.w + 2 * card.hairline, fit.h + 2 * card.hairline).p(card.hairline).rounded(card.preview_radius).border(k.border).borderW(card.hairline).clip();
        if (plan.mode == .picture) holder = @import("view_tooltip.zig").on(holder.control(), k, .{ .text = c.print("Enlarge {s}", .{name}) });
        defer holder.end();
        if (plan.mode == .picture) {
            const opened = activateRow(c, holder.index, k, c.print("Enlarge {s}", .{name}), true, false);
            _ = ui.image(c, .{
                .key = c.print("tool-preview:{s}:{s}:{x}:{s}", .{ im.device, im.path, im.content_hash, @tagName(plan.source) }),
                .source = .{ .encoded = plan.bytes },
                .box = .{ .w = fit.w, .h = fit.h },
                .radius = kit.nestedRadius(card.preview_radius, card.hairline),
            });
            // A press enlarges it in place; the side panel is the file
            // name's, and the enlarged view's "Open in side panel".
            const origin: zoom_view.Origin = .{ .node = holder.index, .radius = card.preview_radius, .group = picture_group };
            zoom_view.observe(c, a, parent, im, origin);
            if (opened) zoom_view.open(c, a, parent, im, origin);
        }
    }
    var buf: [96]u8 = undefined;
    const caption = card.previewCaption(&buf, @intFromFloat(nat.w), @intFromFloat(nat.h), im.bytes.items.len);
    ui.text(c, c.print("{s}", .{caption}), kit.tabular(kit.style(c, card.meta_size, caption_h, .{ .color = k.muted })));
}

/// A turn's latest todo drawn as its live checklist card: one bordered
/// card, one line per item (`activity_card.itemStates`, `glyph`), outside
/// the group of calls.
pub fn checklistCard(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, p: *const tr.Part, parent: ?[]const u8) void {
    _ = a;
    _ = parent;
    if (p.todo_items.len == 0) return;
    ui.key(c, c.print("checklist-{s}", .{p.id}));
    const box = cardBox(c, k);
    defer box.end();
    const inner = ui.div(c).column().wFull().px(card.pad_x).py(5);
    defer inner.end();
    checklistItems(c, k, p.todo_items, e.status == .streaming);
}

/// A checklist's items, one 28 px line each and no hairlines: a 14 px glyph
/// that names its state, then the item cut at its end.
fn checklistItems(c: *ui.Context, k: theme.Colors, items: []const tr.TodoItem, turn_live: bool) void {
    const states = c.alloc().alloc(card.ItemState, items.len) catch return;
    _ = card.itemStates(states, items);
    for (items, states, 0..) |it, st, i| {
        ui.key(c, c.print("todo-item-{d}", .{i}));
        const line = ui.div(c).row().wFull().h(card.checklist_row_height).gap(8).itemsCenter();
        defer line.end();
        const g = card.glyph(st, turn_live, c.reduced_motion);
        itemGlyph(c, k, g, card.itemLabel(st));
        const slot = ui.div(c).row().grow().w(0).h(18).itemsCenter().clip();
        c.node(slot.index).layout_dependent = true;
        defer slot.end();
        const room = if (c.rects.get(c.node(slot.index).id)) |r| r.w else 480;
        kit.ellipsisText(c, it.text, kit.style(c, card.verb_size, 18, .{ .color = if (g.ink == .text) k.text else k.muted }), room);
    }
}

/// A checklist item's 14 px glyph, named for assistive technology: a filled
/// check, a ring (turning only when `g.animated`), or a dashed circle.
fn itemGlyph(c: *ui.Context, k: theme.Colors, g: card.Glyph, label: []const u8) void {
    const size = card.glyph_size;
    var box = ui.div(c).row().size(size, size).center().motion(.{ .y = kit.capNudge(card.verb_size) });
    if (g.shape == .dashed_circle) box = box.rounded(size / 2).border(k.muted).borderW(1).dashed();
    c.addA11y(box.index, .image, label, "", false, true);
    defer box.end();
    const mid: ui.Point = .{ .x = size / 2, .y = size / 2 };
    switch (g.shape) {
        .dashed_circle => {},
        .filled_check => {
            const cv = ui.canvas(c, .{ .width = .{ .px = size }, .height = .{ .px = size } });
            cv.circle(mid, size / 2 - 0.5, k.muted);
            const r = size * 0.2;
            const check = c.alloc().dupe(ui.Point, &.{
                .{ .x = mid.x - r * 0.95, .y = mid.y + r * 0.05 },
                .{ .x = mid.x - r * 0.20, .y = mid.y + r * 0.80 },
                .{ .x = mid.x + r * 1.05, .y = mid.y - r * 0.75 },
            }) catch return;
            cv.polyline(check, .{ .width = 1.5, .color = k.background });
        },
        .ring => {
            const cv = ui.canvas(c, .{ .width = .{ .px = size }, .height = .{ .px = size } });
            const radius = size / 2 - 1;
            cv.ring(mid, radius, 1.5, k.text.alpha(0.22));
            // A quarter arc: still when the turn is done or motion is
            // reduced, turning with the loader clock while the turn runs.
            const phase: f32 = if (g.animated) kit.spinnerPhase(c) else 0;
            const start = -std.math.pi / 2.0 + phase * std.math.tau;
            const segs: usize = 10;
            const pts = c.alloc().alloc(ui.Point, segs + 1) catch return;
            for (pts, 0..) |*pt, i| {
                const ang = start + (std.math.pi / 2.0) * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segs));
                pt.* = .{ .x = mid.x + radius * @cos(ang), .y = mid.y + radius * @sin(ang) };
            }
            cv.polyline(pts, .{ .width = 1.5, .color = k.text });
            if (g.animated) kit.loaderFrame(c, 0.080);
        },
    }
}

fn agentInlineDetail(
    c: *ui.Context,
    a: *App,
    parent: ?[]const u8,
    k: theme.Colors,
    p: *const tr.Part,
    live_prog: ?@import("app_tool_progress.zig").Item,
) void {
    const aw = @import("agent_work.zig");
    const box = ui.div(c).column().wFull().py(4).gap(6);
    defer box.end();

    const model = aw.invocationModel(c.alloc(), p.invocation);
    if (model.len > 0) {
        const meta = ui.div(c).row().gap(6).itemsCenter();
        ui.text(c, "Model", kit.style(c, 11, 16, .{ .weight = .medium, .color = k.faint }));
        ui.text(c, model, kit.style(c, 11.5, 16, .{ .mono = true, .color = k.muted }));
        meta.end();
    }

    const stream_out = if (live_prog) |lp| lp.output else p.subagent_tail;
    if (stream_out.len > 0) {
        textDetailLinked(c, a, parent, k, stream_out, false, 16);
    }

    const blob = a.tool_blobs.get(p.output_ref);
    const text = if (blob) |b| (if (b.status == .ready) b.text else p.output) else p.output;
    if (text.len > 0) textDetailLinked(c, a, parent, k, text, p.is_error, if (blob != null and blob.?.status == .ready) 400 else 24);
}

pub fn rememberHeight(c: *ui.Context, a: *App, id: u64, index: u32) void {
    const f = a.view.tool_ui.folds.getPtr(id) orelse return;
    const is_animating = f.animating(c.time, c.reduced_motion);
    if (c.rects.get(c.node(index).id)) |rect| {
        if (@abs(rect.h - f.natural) > 0.5) {
            f.natural = rect.h;
            if (is_animating) {
                c.changed = true;
            } else if (f.open) {
                // Already open and settled: track reflowed height (resize,
                // narrow stacked rows, inner detail) without triggering a
                // spurious fold animation on the next pointer event.
                f.from = rect.h;
                f.target = rect.h;
            }
        }
    } else if (is_animating) {
        c.changed = true;
    }
}

/// `rememberHeight` for a fold whose content can change size while it is
/// open (an inline picture's stage): a new measured height starts the fold's
/// 140 ms motion from where it stands, so what is below moves once and
/// smoothly; reduced motion snaps to it.
fn settleHeight(c: *ui.Context, a: *App, id: u64, index: u32) void {
    const f = a.view.tool_ui.folds.getPtr(id) orelse return;
    const rect = c.rects.get(c.node(index).id) orelse {
        if (f.animating(c.time, c.reduced_motion)) c.changed = true;
        return;
    };
    if (@abs(rect.h - f.natural) <= 0.5) return;
    f.natural = rect.h;
    if (!f.open) return;
    if (c.reduced_motion) {
        f.from = rect.h;
        f.target = rect.h;
        return;
    }
    f.from = f.height(c.time, false);
    f.target = rect.h;
    f.started = c.time;
    c.animationFrame();
}

pub fn textDetail(c: *ui.Context, k: theme.Colors, text: []const u8, failed: bool) void {
    textDetailLimit(c, k, text, failed, 24);
}

pub fn textDetailLimit(c: *ui.Context, k: theme.Colors, text: []const u8, failed: bool, limit: usize) void {
    textDetailLinked(c, null, null, k, text, failed, limit);
}

pub fn textDetailLinked(c: *ui.Context, a: ?*App, parent: ?[]const u8, k: theme.Colors, text: []const u8, failed: bool, limit: usize) void {
    if (text.len == 0) return;
    const box = ui.div(c).column().wFull().py(4).clip();
    c.node(box.index).style.selectable = true;
    defer box.end();
    // Desktop's 24-line preview / 400-line expanded sidecar, with an
    // honest counted tail. Diffs have their separate 600-line ceiling.
    const trimmed = std.mem.trimEnd(u8, text, "\n");
    const total = std.mem.count(u8, trimmed, "\n") + 1;
    var lines = std.mem.splitScalar(u8, trimmed, '\n');
    var n: usize = 0;
    const st = kit.style(c, 12, 18, .{ .mono = true, .color = if (failed) k.danger else k.muted });
    while (lines.next()) |line| {
        if (n == limit) {
            ui.text(c, c.print("… {d} more lines", .{total - n}), .{ .size = 12, .color = k.faint });
            break;
        }
        const row_ix = n;
        n += 1;
        textLineWithLinks(c, a, parent, k, line, st, row_ix);
    }
}

fn textLineWithLinks(c: *ui.Context, a: ?*App, parent: ?[]const u8, k: theme.Colors, line: []const u8, st: ui.TextStyle, row_ix: usize) void {
    const web = @import("browser_url.zig");
    const first_url = web.findBareUrl(line, 0) orelse {
        ui.text(c, if (line.len == 0) " " else line, st);
        return;
    };
    var spans: std.ArrayList(ui.Span) = .empty;
    var urls: std.ArrayList(web.Range) = .empty;
    var cur: ?web.Range = first_url;
    while (cur) |r| {
        spans.append(c.alloc(), .{
            .start = @intCast(r.start),
            .end = @intCast(r.end),
            .mono = true,
            .color = st.color,
            .underline = true,
        }) catch break;
        urls.append(c.alloc(), r) catch break;
        cur = web.findBareUrl(line, r.end);
    }
    const area = ui.div(c).column().wFull();
    defer area.end();
    const at = c.nodes.items.len;
    ui.richText(c, line, spans.items, st);
    const rect = c.rects.get(c.node(@intCast(at)).id) orelse {
        if (a) |app| {
            if (app.window == null or app.offscreen) c.changed = true else c.frameIn(0);
        } else {
            c.changed = true;
        }
        return;
    };
    const origin = c.rects.get(c.node(area.index).id) orelse return;
    const line_h = c.text.lineHeight(st);
    for (urls.items, 0..) |r, li| {
        const url = line[r.start..r.end];
        const x = c.text.width(line[0..r.start], st);
        const right = c.text.width(line[0..r.end], st);
        ui.key(c, c.print("tool-link-{d}-{d}", .{ row_ix, li }));
        const hit = @import("view_tooltip.zig").on(
            ui.div(c).absolute().offset(rect.x - origin.x + x, rect.y - origin.y).size(@max(right - x, 1), line_h),
            k,
            .{ .text = url },
        );
        defer hit.end();
        const action = c.interact(hit.index, .{ .focusable = true });
        if (a) |app| @import("view_link_menu.zig").track(c, app, parent, url, hit.index, action.right_clicked or action.secondary_clicked);
        const activate = action.clicked or (action.focused and (c.shortcut(.{ .key = ui.Shortcut.enter }) or c.shortcut(.{ .key = ' ' })));
        if (activate) {
            if (a) |app| {
                if (parent) |pid| {
                    @import("app_browser.zig").openLink(app, pid, url);
                } else {
                    _ = @import("nanoui").shell.openUrl(url);
                }
            } else {
                _ = @import("nanoui").shell.openUrl(url);
            }
            c.changed = true;
        }
    }
}

fn firstLine(text: []const u8) []const u8 {
    return text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len];
}

pub fn toolIcon(p: *const tr.Part) icons.Name {
    if (p.kind == .reasoning) return .@"chat-round-line";
    if (p.agent or std.mem.eql(u8, p.chip, "Agent") or std.mem.eql(u8, p.chip, "Waiting on")) return .bot;
    return switch (p.tool) {
        .exec => .terminal,
        .readFile, .applyPatch => .document,
        .writeFile => .@"document-add",
        .editFile => .pen,
        .search => .magnifer,
        .glob => .@"folder-with-files",
        .webFetch, .webSearch => .global,
        .todo => .checklist,
        .mcp, .unknown => icons.namedTool(p.text.items),
    };
}

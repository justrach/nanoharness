//! The composer, as the GPUI composer draws it (crates/ui/src/composer.rs,
//! pickers.rs): one rounded pill with attach and dictate on the left, the
//! input ("Do anything…") and a round accent send button that becomes Stop
//! while a run goes with nothing typed. It expands with a line break, and
//! for multiline drafts. New chats share the dock. The model chip (the agent's mark, the model, the
//! reasoning level) leads the footer under the pill.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const rules = @import("rules.zig");
const attachments = @import("app_attachments.zig");
const attachmentStrip = @import("view_composer_attachments.zig").strip;
const quotes = @import("app_quotes.zig");
const transcript_view = @import("view_transcript.zig");
const draft_menu = @import("view_workflow_composer.zig");
const footer_view = @import("view_session_footer.zig");
const App = @import("app.zig").App;

fn completionWashes(ctx: ?*anyopaque, allocator: std.mem.Allocator, text: []const u8, changed: bool, undo_restored: bool) []const ui.TextFieldRangeWash {
    const a: *App = @ptrCast(@alignCast(ctx orelse return &.{}));
    const completion = @import("composer_completion.zig");
    completion.afterEdit(a, changed, undo_restored);
    return completion.rangeWashes(a, allocator, text);
}

test {
    _ = @import("tests_composer_completion.zig");
}

/// Docked under a chat's transcript: as wide as the conversation column
/// setting, less its 16-point gutters only once the pane is narrower
/// (shell.rs `composer_target_width`, less the composer's `px(SPACE_LG)`).
pub fn docked(c: *ui.Context, a: *App, k: theme.Colors) void {
    dockedForTranscript(c, a, k, null);
}

pub fn dockedForTranscript(c: *ui.Context, a: *App, k: theme.Colors, scroll: ?u32) void {
    // A selected chat can be visible while host/files own the keys. Do not
    // mount its answer field or replace it with a second prompt editor.
    const question = @import("app_question.zig");
    // An approval takes no keys, so its card and the box stay in view.
    if ((a.wizard != null or question.pendingInput(a) != null) and question.approval(a) == null and !question.ownsActivePane(a)) return;
    // A question that cannot fit this pane has one window-bounded outlet,
    // rendered after the split tree, never a second squeezed copy here.
    if (@import("view_question.zig").expanded(c, a)) return;
    const w = dockedWidth(transcript_view.paneWidth(c, a), transcript_view.column_w);
    const queue_view = @import("view_queue.zig");
    const queued = a.queue.items.len > 0;
    // Queue and input are separate flow surfaces. Never lift the input over
    // the queue's scroll viewport or use decorative padding as scroll content.
    const outer = ui.div(c).column().wFull().px(16).pb(if (a.selected == null and @import("view_newchat.zig").needsTargetRow(c, a, w)) @as(f32, 64) else 40).gap(if (queued) queue_view.gap else 0).itemsCenter();
    defer outer.end();
    if (a.selected != null and a.wizard == null) footer_view.jumpButton(c, a, k);
    // Keyed: the tray coming and going must not change the input's id
    // (which would take its focus).
    dictationStatus(c, a, k, w);
    if (a.selected) |chat| {
        const actions = @import("view_actions.zig");
        ui.key(c, "approval");
        _ = @import("view_approval.zig").card(c, a, k, .{
            .chat = chat,
            .transcript = &a.transcript,
            .pane = if (a.tabs.layout()) |s| s.focus else 0,
            .width = w,
            .dock = outer.index,
            .bars = @import("view_chat_header.zig").height(a) + actions.toolbarHeight(a) + actions.dockHeight(a),
            .gap = if (queued) 0 else queue_view.gap,
        });
    }
    ui.key(c, "queue-tray");
    _ = queue_view.tray(c, a, k, w);
    ui.key(c, "composer-stopping");
    stoppingBanner(c, a, k, w);
    ui.key(c, "composer-notice");
    noticeBanner(c, a, k, w, queued);
    if (a.selected == null and a.view.model_picker.comparison.confirmed()) {
        ui.key(c, "composer-comparison");
        const picks = &a.view.model_picker.comparison;
        const row = ui.div(c).row().w(w).pl(6).gap(6).itemsCenter();
        defer row.end();
        {
            const copy = ui.div(c).column().grow().w(0);
            defer copy.end();
            const status = if (picks.preparing != null)
                c.print("Preparing {d} chats…", .{picks.count})
            else if (w >= 310)
                c.print("{d} models · {d} worktrees", .{ picks.count, picks.count })
            else
                c.print("{d} models", .{picks.count});
            ui.text(c, c.print("{s} · billed separately", .{status}), .{ .size = 12, .line_height = 17, .weight = .medium, .color = k.muted, .wrap = true });
        }
        if (kit.iconButton(c, k, .close, .{ .size = 32, .icon = 14, .label = "Cancel comparison" })) {
            picks.clear(a.gpa);
            a.view.focus_composer = true;
            c.changed = true;
        }
    }
    if (a.wizard == null and a.queue_edit == null)
        @import("view_inline_preview.zig").draw(c, a, k, w, queued);
    // The session footer clips to its own budget. Reserve the full Stop
    // target outside it, and keep the draft's project pickers intact.
    const computer = @import("view_cua_chip.zig").measure(c, a, k, w);
    // Budget 320 points each for the regular footer and the longest status.
    // Choosing a row from the live label would move Stop as a call begins.
    const stacked = a.selected == null or a.wizard != null or w < 640;
    if (computer != null and stacked) {
        ui.key(c, "cua-dock-row");
        const row = ui.div(c).row().w(w).justifyEnd();
        defer row.end();
        computer.?.draw(c, a, k);
    }
    ui.key(c, "composer");
    if (a.wizard != null) {
        const q = ui.div(c).column();
        defer q.end();
        // The question may be taller than its pane (a split, a short
        // window): it is told the room the dock has, the pane as last laid
        // out less the bars the conversation shares it with.
        const actions = @import("view_actions.zig");
        const pane = c.node(outer.index).parent;
        c.node(pane).layout_dependent = true;
        const pane_h = if (c.rects.get(c.node(pane).id)) |r| r.h else c.size.h;
        return @import("view_question.zig").panel(c, a, k, w, .{
            .height = pane_h - @import("view_chat_header.zig").height(a) - actions.toolbarHeight(a) - actions.dockHeight(a),
            .dock = outer.index,
        });
    }
    const expanded = attachments.count(a) > 0 or quotes.count(a) > 0 or composerFlip(
        a.view.composer_expanded,
        c.text.width(a.composer.text(), .{ .size = text_size, .line_height = line_height }),
        compactCapacity(w, dictate.shown(a)) - draft_menu.width(a, w),
        std.mem.indexOfScalar(u8, a.composer.text(), '\n') != null,
    );
    a.view.composer_expanded = expanded;
    const p = ui.div(c).column();
    defer p.end();
    // Associate only the writing plane with the focused transcript. Queue,
    // approval and question rows can change independently of this draft.
    if (scroll) |index| c.node(index).style.scroll_editor = p.index;
    pill(c, a, k, w, if (expanded) .expanded else .compact, radius);
    // The session footer, in the slot the 40 points under the pill keep
    // for it (`SESSION_FOOTER_HEIGHT`, 8 under the pill).
    {
        // This zero-height flow anchor follows THIS frame's pill bottom.
        // Offsetting from composer_anchor used its previous height, making
        // the footer jump into the text for one frame on every line change.
        const anchor = ui.div(c).column().w(w).h(0);
        defer anchor.end();
        const f = ui.div(c).row().absolute().offset(0, footer_view.gap);
        defer f.end();
        if (a.selected == null) {
            @import("view_newchat.zig").footer(c, a, k, w);
        } else if (draft_menu.inFooter(a, w)) {
            _ = f.w(w).h(footer_view.height).itemsCenter();
            const room = w - draft_menu.footer_size;
            const shortcut = @import("view_cua_chip.zig").sessionShortcut(a, room);
            footer_view.footer(c, a, k, if (shortcut) |s| room - s.width(c) else room);
            if (shortcut) |s| s.draw(c, a, k);
            draft_menu.footerButton(c, a, k);
        } else if (computer != null and !stacked) {
            _ = f.h(footer_view.height).itemsCenter();
            footer_view.footer(c, a, k, w - computer.?.width);
            computer.?.draw(c, a, k);
        } else if (@import("view_cua_chip.zig").sessionShortcut(a, w)) |shortcut| {
            _ = f.h(footer_view.height).itemsCenter();
            footer_view.footer(c, a, k, w - shortcut.width(c));
            shortcut.draw(c, a, k);
        } else {
            footer_view.footer(c, a, k, w);
        }
    }
}

/// `composer_target_width` less the composer's own 16-point sides: the
/// conversation width `column` while the pane has room, else the pane
/// less 32.
pub fn dockedWidth(pane_w: f32, column: f32) f32 {
    return @max(@min(column + 32, pane_w) - 32, 0);
}

test "the docked composer is the conversation's width until the pane is narrower (composer_width_shares_the_maximum_only_in_established_threads)" {
    for ([_][2]f32{ .{ 560, 560 }, .{ 736, 736 }, .{ 1200, 1200 } }) |case| {
        try std.testing.expectEqual(case[1], dockedWidth(1600, case[0]));
        try std.testing.expectEqual(@as(f32, 468), dockedWidth(500, case[0]));
        try std.testing.expectEqual(@as(f32, 0), dockedWidth(0, case[0]));
    }
}

/// The GPUI composer's `composer_flip`: decide against the compact width,
/// never the wider post-flip field, so resizing/typing cannot oscillate.
pub fn composerFlip(expanded: bool, text_width: f32, capacity: f32, newline: bool) bool {
    if (newline or capacity < 200) return true;
    return if (expanded) text_width >= capacity - 32 else text_width > capacity;
}

/// The compact input's width less 8 (`compact_capacity`): the pill less
/// its edges (2), side insets (16), attach (28), input insets (16),
/// Send's gap (8) and button (28), then the 8-point expansion reserve.
/// The mic adds its 28-point button and 2-point utility gap.
fn compactCapacity(w: f32, dictation: bool) f32 {
    return @max(0, w - 106 - (if (dictation) @as(f32, 30) else 0));
}

test "composer expansion uses GPUI's width threshold and collapse hysteresis" {
    try std.testing.expectEqual(@as(f32, 204), compactCapacity(340, true));
    try std.testing.expectEqual(@as(f32, 198), compactCapacity(334, true));
    try std.testing.expectEqual(@as(f32, 234), compactCapacity(340, false));
    try std.testing.expectEqual(@as(f32, 0), compactCapacity(0, true));
    try std.testing.expect(!composerFlip(false, 300, 300, false));
    try std.testing.expect(composerFlip(false, 301, 300, false));
    try std.testing.expect(composerFlip(true, 280, 300, false));
    try std.testing.expect(!composerFlip(true, 267, 300, false));
    try std.testing.expect(composerFlip(false, 0, 199, false));
    try std.testing.expect(composerFlip(false, 0, 400, true));
}

pub const Shape = enum { compact, expanded };

/// The pill's corners, docked or on a new chat (`COMPOSER_RADIUS`, 16
/// since 0fe89ff0a).
pub const radius: f32 = 16;

/// `TEXTAREA_MIN`, and the expanded pill it gives (`COMPOSER_MIN_HEIGHT`).
pub const textarea_min: f32 = 60;
pub const expanded_min: f32 = textarea_min + 42 + 2;

/// The compact pill's height (`COMPACT_TOTAL_HEIGHT`): its 1-point edges
/// round a 47-point row of 28-point controls.
pub const compact_h: f32 = 49;
/// The prompt's type: 14-point text on 22.75-point lines.
pub const text_size: f32 = 14;
pub const line_height: f32 = 22.75;
/// The round controls in the pill: attach, the mic, Send/Stop.
pub const control_size: f32 = 28;

/// The writing plane's fill. 0.2.172 keeps it opaque over a glass shell:
/// the selected theme's, before the shell's translucent material.
pub fn planeFill(k: theme.Colors) ui.Color {
    return if (k.frosted) theme.colors(k.dark).pill() else k.pill();
}

/// The plane's hairline, the accent at 0.55 while its field has the keys
/// (`pill_border`).
pub fn planeEdge(k: theme.Colors, focused: bool) ui.Color {
    if (!focused) return k.border;
    const caret = k.caretColor();
    // Codegraff Dark (and a snap overlay that asks) uses an opaque 2px caret ring.
    if (@import("themes.zig").composerFocusOpaque(k)) return caret;
    return caret.alpha(0.55);
}

/// The composer's writing plane, the one box every prompt field draws:
/// the opaque fill, the hairline (accent while focused), the large soft
/// shadow and `corner` radius. The caller sizes it and lays it out.
pub fn plane(c: *ui.Context, k: theme.Colors, focused: bool, corner: f32) ui.Div {
    const fill = planeFill(k);
    const ring_w: f32 = @import("themes.zig").composerFocusRingPx(k);
    const box = ui.div(c).bg(fill).border(planeEdge(k, focused)).borderW(ring_w).rounded(corner).p(1);
    return kit.shadowLg(box).bg(fill).clip();
}

/// A one-line prompt in the compact composer's plane, for a field that
/// sends somewhere other than the chat (a subagent's steer field): the
/// same plane, height, type, placeholder colour, caret and round Send
/// button, with an optional mark where the composer has Attach.
pub const CompactField = struct {
    /// The field's key, so its focus and caret survive the frames.
    key: []const u8,
    placeholder: []const u8,
    /// Drawn at the leading edge in the attach button's 28-point slot.
    mark: ?Mark = null,
    send: SendButton,
    /// Send's tooltip: what a click does, or why it can't now.
    send_tip: []const u8 = "Send",

    pub const Mark = struct {
        name: icons.Name,
        color: ui.Color,
        /// Its tooltip and accessible name.
        label: []const u8,
    };
};

pub const CompactFieldResult = struct {
    /// Return was pressed or Send clicked while Send acts.
    submitted: bool = false,
    focused: bool = false,
};

pub fn compactField(c: *ui.Context, k: theme.Colors, buffer: *ui.TextBuffer, o: CompactField) CompactFieldResult {
    const box = plane(c, k, false, radius).wFull().column().h(compact_h);
    defer box.end();
    const area = ui.div(c).row().wFull().h(compact_h - 2).px(8).itemsCenter();
    defer area.end();
    if (o.mark) |m| {
        const slot = @import("view_tooltip.zig").on(ui.div(c).row().size(control_size, control_size).center(), k, .{ .text = m.label });
        c.addA11y(slot.index, .image, m.label, "", false, true);
        icons.icon(c, m.name, 16, m.color, 0);
        slot.end();
    }
    var result: CompactFieldResult = .{};
    {
        const inner = ui.div(c).row().grow().w(0).px(8).pt(1).itemsCenter();
        defer inner.end();
        const id = c.peekId(o.key);
        // The whole plane focuses its field, padding included.
        if (box.clicked()) c.focus = id;
        ui.key(c, o.key);
        const r = ui.textField(c, buffer, .{
            .placeholder = o.placeholder,
            .width = .fill,
            .bare = true,
            .size = text_size,
            .line_height = line_height,
            .placeholder_color = k.muted,
            .caret = message_caret,
            .caret_color = k.caretColor(),
        });
        result.focused = r.focused;
        if (r.submitted and o.send.acts) result.submitted = true;
    }
    if (result.focused) c.node(box.index).style.border = planeEdge(k, true);
    const pad = ui.div(c).row().pl(8);
    defer pad.end();
    if (sendCircle(c, k, o.send, o.send_tip, "Send")) result.submitted = true;
    return result;
}

pub const ExpandedActionsLayout = struct {
    px: f32,
    send_pl: f32,
    show_mic: bool,
    show_write: bool,
};

/// Keep the primary Attach and Send/Stop controls strictly inside the composer
/// pill in narrow split panes by tightening padding before dropping optional
/// secondary controls (expand-editor, then dictation).
pub fn expandedActionsLayout(w: f32, has_mic: bool) ExpandedActionsLayout {
    const inner = @max(0, w - 2);
    const mic_w: f32 = if (has_mic) 30 else 0;
    // Normal: px(12)*2 + attach(28) + mic(30?) + write(30) + send(pl 8 + 28).
    if (inner >= 24 + 28 + mic_w + 30 + 36) return .{ .px = 12, .send_pl = 8, .show_mic = has_mic, .show_write = true };
    // Tight padding keeps every control down to ~134pt composer width.
    if (inner >= 12 + 28 + mic_w + 30 + 32) return .{ .px = 6, .send_pl = 4, .show_mic = has_mic, .show_write = true };
    // Drop expand-editor (still reachable via ⌘⇧E / Ctrl+Alt+E) before mic.
    if (inner >= 12 + 28 + mic_w + 32) return .{ .px = 6, .send_pl = 4, .show_mic = has_mic, .show_write = false };
    return .{ .px = 6, .send_pl = 4, .show_mic = false, .show_write = false };
}

test "expandedActionsLayout keeps primary controls inside narrow split composers" {
    const wide = expandedActionsLayout(300, true);
    try std.testing.expectEqual(@as(f32, 12), wide.px);
    try std.testing.expect(wide.show_mic and wide.show_write);
    const tight = expandedActionsLayout(140, true);
    try std.testing.expectEqual(@as(f32, 6), tight.px);
    try std.testing.expect(tight.show_mic and tight.show_write);
    const narrow = expandedActionsLayout(128, true);
    try std.testing.expectEqual(@as(f32, 6), narrow.px);
    try std.testing.expect(narrow.show_mic and !narrow.show_write);
    const minimal = expandedActionsLayout(96, true);
    try std.testing.expect(!minimal.show_mic and !minimal.show_write);
}

pub fn pill(c: *ui.Context, a: *App, k: theme.Colors, w: f32, shape: Shape, corner: f32) void {
    @import("view_composer_completion.zig").menu(c, a, k, w);
    // `border_1` takes its point from inside the box in GPUI: the pill is
    // 49 tall compact (`COMPACT_TOTAL_HEIGHT`), 60 + 42 + 2 = 104 expanded
    // (`COMPOSER_MIN_HEIGHT`), its controls a point in from each edge.
    // The accent at 0.55 while the field has the keys (`pill_border`); the
    // field's id is last frame's, which `keepFocus` keeps current.
    if (a.view.focus_composer and a.view.composer_id != 0) c.focus = a.view.composer_id;
    const focused = a.view.composer_id != 0 and c.focus == a.view.composer_id;
    ui.key(c, "composer-surface");
    const p = plane(c, k, focused, corner).w(w);
    const box = if (shape == .compact) p.column().h(compact_h) else p.column();
    defer box.end();
    // The whole writing plane focuses the input, including its padding.
    // Picker controls keep their own focus when they open.
    if (box.clicked() and a.picker == .none and !a.view.write_open) {
        a.view.focus_composer = true;
        c.selection.clear();
    }
    if (c.rects.get(c.node(box.index).id)) |r| a.view.composer_anchor = r else if (a.window == null) c.animationFrame();
    if (shape == .expanded) {
        attachmentStrip(c, a, k, w);
        @import("view_quotes.zig").strip(c, a, k, w);
        @import("workflow_preview.zig").strip(c, a, k, w);
    }
    {
        // Keep the field's keyed ancestry in both shapes. Only styles and
        // neighboring controls change: focus, selection, undo and caret do
        // not need to be recreated when the first newline expands the pill.
        ui.key(c, "composer-text-area");
        const area = if (shape == .compact)
            ui.div(c).row().wFull().h(compact_h - 2).px(8).itemsCenter()
        else
            ui.div(c).row().wFull();
        if (shape == .expanded) c.node(area.index).style.min_height = textarea_min;
        defer area.end();
        const compact_mic = shape == .compact and dictate.shown(a);
        if (shape == .compact) attachButtons(c, a, k, compact_mic);
        {
            ui.key(c, "composer-text-inner");
            const base = ui.div(c).column().grow().w(0);
            // Preserve GPUI's expanded baseline and bare-field padding.
            const text_gutter: f32 = if (w < 160) 10 else 16;
            const inner = if (shape == .compact) base else base.px(text_gutter - ui.TextFieldRangeWash.side_padding).pt(16 - 1.5).pb(4 + 1.5 - 4);
            defer inner.end();
            // Compact capacity excludes an 8pt expansion reserve. Expanded
            // gutters already include the field's range-wash side padding.
            const text_w = if (shape == .compact) compactCapacity(w, compact_mic) + 8 - draft_menu.width(a, w) else w - 2 - 2 * text_gutter;
            input(c, a, k, shape, text_w);
        }
        if (shape == .compact) {
            draft_menu.button(c, a, k, w);
            send(c, a, k, 8);
        }
    }
    if (shape == .compact) return;
    // Expanded: attach (and the mic) at the start, Send at the end.
    const act = expandedActionsLayout(w - draft_menu.width(a, w), dictate.shown(a));
    const actions = ui.div(c).row().wFull().h(42).px(act.px).pt(2).pb(8).itemsCenter();
    defer actions.end();
    attachButtons(c, a, k, act.show_mic);
    // Keep the expand button mounted whenever the composer is wide enough
    // (`fixed_write_button_survives_focus_blur` in `Nano/FrameSchedule.lean`),
    // so `ui.textField` blurring `c.focus` on `mouseDown` never unmounts
    // `composer-write` before `mouseUp` completes `clicked()`.
    if (act.show_write) {
        _ = c.leaf(.{ .width = .{ .px = 2 } }, .none, null);
        @import("view_write.zig").button(c, a, k);
    }
    if (a.view.write_open) a.view.focus_composer = false;
    ui.spacer(c);
    draft_menu.button(c, a, k, w);
    send(c, a, k, act.send_pl);
}

const dictate = @import("app_dictation.zig");

pub fn attachButtons(c: *ui.Context, a: *App, k: theme.Colors, show_mic: bool) void {
    if (kit.iconButton(c, k, .paperclip, .{ .size = 28, .radius = 14, .icon = 18, .tip = .{ .text = "Attach files" } }))
        attachments.pick(a);
    if (!show_mic) return;
    _ = c.leaf(.{ .width = .{ .px = 2 } }, .none, null);
    if (micButton(c, a, k)) dictate.toggle(a);
}

/// `render_dictation_button`: listening, a red wash as loud as the mic
/// and a red mic; starting or finishing, a faint one.
fn micButton(c: *ui.Context, a: *App, k: theme.Colors) bool {
    const s = &a.dictation;
    // On-device dictation's take: listening while the mic is open (the
    // model may still be loading), busy while it transcribes.
    const listening = (s.running != null and s.listening and !s.finishing) or s.local.session == .listening;
    const busy = (s.running != null and !listening) or s.local.session == .transcribing;
    const level = std.math.clamp(s.level, 0, 1);
    ui.key(c, "composer-dictate");
    const label: []const u8 = if (listening) "Stop dictation" else if (busy) "Cancel dictation" else switch (dictate.routeFor(a)) {
        .setup => "Set up dictation",
        .downloading => dictate.caption(a) orelse "Preparing dictation…",
        else => "Dictate",
    };
    const base = @import("view_tooltip.zig").on(ui.div(c).row().size(28, 28).center().roundedFull().circular(), k, .{ .text = label });
    const b = if (listening) base.bg(k.danger.alpha(0.10 + 0.30 * level)) else kit.listenerHover(&a.view.hovers, base, k.ink(0.10)).div;
    defer b.end();
    icons.icon(c, .microphone, 17, if (listening) k.danger else if (busy) k.faint else k.muted, 0);
    return @import("control_behavior.zig").activate(c, b.control(), k, label, !s.global.isBusy(), false);
}

/// `render_dictation_status`: one quiet caption over the composer while
/// dictating, as the queue's notice.
pub fn dictationStatus(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    const s = &a.dictation;
    if (dictate.caption(a)) |cap| {
        // On this Mac: loading, listening, transcribing, downloading, or nothing heard.
        const hot = s.local.session == .listening and s.local.model_state != .loading;
        var dl_buf: [160]u8 = undefined;
        const text = if (s.local.session == .off and s.local.nothing_until == null and s.local.phase == .downloading)
            @import("dictation_download.zig").downloadingText(&dl_buf, s.local.part_bytes, s.local.model.bytes)
        else
            cap;
        const row = ui.div(c).row().w(w).px(8).pt(6).gap(6).itemsCenter();
        defer row.end();
        _ = c.leaf(.{ .width = .{ .px = 5 }, .height = .{ .px = 5 }, .radius = 2.5, .background = if (hot) k.danger else k.faint }, .none, null);
        kit.ellipsisText(c, text, .{ .size = 11, .line_height = 14, .color = k.faint }, w - 16 - 11);
        return;
    }
    if (s.running == null) return;
    const dot = if (s.finishing or !s.listening) k.faint else k.danger;
    const text = if (s.finishing)
        "Finishing dictation…"
    else if (!s.listening)
        "Starting dictation…"
    else if (s.partial.items.len == 0)
        "Listening — click the mic to stop"
    else
        c.print("Listening — {s}", .{s.partial.items});
    const row = ui.div(c).row().w(w).px(8).pt(6).gap(6).itemsCenter();
    defer row.end();
    _ = c.leaf(.{ .width = .{ .px = 5 }, .height = .{ .px = 5 }, .radius = 2.5, .background = dot }, .none, null);
    kit.ellipsisText(c, text, .{ .size = 11, .line_height = 14, .color = k.faint }, w - 16 - 11);
}

/// A stop asked for and not yet landed (app_optimistic.zig): the same small
/// square the session's row, tab and caption show for Stopping.
fn stoppingBanner(c: *ui.Context, a: *const App, k: theme.Colors, w: f32) void {
    if (!a.optimistic.isStopping(a.selected)) return;
    const wrap = ui.div(c).row().w(w).pb(6).justifyEnd();
    defer wrap.end();
    const badge = ui.div(c).row().px(10).py(4).gap(6).itemsCenter().rounded(8)
        .bg(k.ink(if (k.dark) 0.08 else 0.05)).border(k.border).borderW(1);
    defer badge.end();
    _ = c.leaf(.{ .width = .{ .px = 8 }, .height = .{ .px = 8 }, .radius = 2, .background = k.muted }, .none, null);
    ui.text(c, "Stopping…", .{ .size = 12, .color = k.muted });
}

/// The mic opens this offer above its own composer. Keep it in the dock's
/// layout so neither the draft nor the last line of chat sits behind it.
fn voiceSetup(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    const width = @min(w, 324);
    const inset: f32 = if (width < 220) 8 else 16;
    ui.key(c, "composer-voice-setup");
    const enter = ui.motion.springFrame(c, .fast, .{
        .initial = .{ .opacity = 0.4, .y = 3 },
        .target = .{ .opacity = 1, .y = 0 },
    });
    const card = kit.shadowLg(ui.div(c).column().w(width).pt(6).pb(16).rounded(12)
        .bg(k.composer).border(k.border).borderW(1).motion(enter));
    defer card.end();
    {
        const row = ui.div(c).row().wFull().pl(inset).pr(4).itemsCenter();
        defer row.end();
        ui.text(c, "Use your voice", .{ .size = kit.type_title, .line_height = 20, .weight = .medium, .color = k.text });
        ui.spacer(c);
        ui.key(c, "composer-notice-dismiss");
        if (kit.iconButton(c, k, .close, .{ .size = kit.hit_target, .icon = 15, .color = k.muted, .label = "Dismiss voice setup" })) {
            return dismissNotice(c, a);
        }
    }
    const body = ui.div(c).column().wFull().px(inset).gap(12).itemsStart();
    defer body.end();
    ui.text(c, dictate.setupText(a), .{ .size = kit.type_body, .line_height = 19, .color = k.muted, .wrap = true });
    if (kit.actionButton(c, k, dictate.downloadButtonLabel(a), .{ .key = "composer-notice-action", .icon = if (width >= 208) .@"download-minimalistic" else null, .tabular = true })) {
        dictate.startDownloadFromComposer(a);
    }
}

fn dismissNotice(c: *ui.Context, a: *App) void {
    a.clearNotice();
    a.view.focus_composer = true;
    c.changed = true;
    a.redraw();
}

/// Separate, width-bounded composer status region (#44). Lives above the keyed
/// composer surface so long notices wrap cleanly without taking horizontal
/// space from the editable field or resetting caret, focus, selection, or undo.
fn noticeBanner(c: *ui.Context, a: *App, k: theme.Colors, w: f32, has_gap: bool) void {
    const text = a.noticeText() orelse return;
    const wrap = ui.div(c).row().w(w).pb(if (has_gap) 0 else 6);
    defer wrap.end();
    if (a.noticeAction()) |action| switch (action) {
        .download_dictation => return voiceSetup(c, a, k, w),
    };
    const pad_x: f32 = 10;
    const icon_w: f32 = 14;
    const close_w: f32 = 18;
    const gap: f32 = 8;
    const border_w: f32 = 2;
    // A progress notice needs no warning or clock. Give its text the room.
    const calm = a.notice_calm;
    const show_icon = w >= 160 and !calm;
    const chrome_w = border_w + pad_x * 2 + (if (show_icon) icon_w + gap else 0) + gap + close_w;
    const text_w = @max(1, w - chrome_w);
    const tone = if (calm) k.muted else k.danger;
    const card_bg = if (calm) k.ink(if (k.dark) 0.08 else 0.05) else k.danger.alpha(if (k.dark) 0.14 else 0.08);
    const card_border = if (calm) k.border else k.danger.alpha(if (k.dark) 0.30 else 0.22);
    const card = ui.div(c).row().wFull().px(pad_x).py(6).gap(gap).itemsStart().rounded(10)
        .bg(card_bg)
        .border(card_border).borderW(1);
    defer card.end();
    if (show_icon) {
        const ic = ui.div(c).row().pt(1.5);
        defer ic.end();
        icons.icon(c, .@"danger-triangle", icon_w, tone, 0);
    }
    {
        const body = ui.div(c).column().w(text_w).maxH(120).scrollY();
        defer body.end();
        ui.text(c, text, .{ .size = 12, .line_height = 17, .color = tone, .wrap = true });
        // Its one remedy, when that is a place to go (System Settings).
        if (a.noticeLink()) |link| {
            ui.key(c, "composer-notice-link");
            const b = ui.div(c).row().pt(2).control();
            defer b.end();
            ui.text(c, link.label, .{ .size = 12, .line_height = 17, .weight = .medium, .color = if (b.hovered()) k.text else k.danger });
            if (@import("control_behavior.zig").activate(c, b, k, link.label, true, false)) {
                a.openExternalUrl(link.url);
                a.redraw();
            }
        }
    }
    ui.key(c, "composer-notice-dismiss");
    if (kit.iconButton(c, k, .close, .{
        .size = close_w,
        .radius = 4,
        .icon = 11,
        .color = tone.alpha(0.78),
        .label = "Dismiss notice",
    })) dismissNotice(c, a);
}

// nanoui draws even a multiline field's placeholder as one unwrapped line.
// Use the current pane's writing width, not the window or last frame's rect.
fn promptHint(c: *ui.Context, a: *const App, full: []const u8, width: f32) []const u8 {
    const style: ui.TextStyle = .{ .size = text_size, .line_height = line_height };
    if (c.text.width(full, style) <= width) return full;
    const shorter: [2][]const u8 = if (a.engine.state != .connected) switch (a.engine_start.status) {
        .idle => .{ "Connecting…", "Wait…" },
        .starting => .{ "Starting engine…", "Starting…" },
        .missing => .{ "Install CodeGraff", "Not installed" },
        .failed => .{ "Engine failed", "Failed" },
    } else if (a.queue_edit != null) .{ "Edit message…", "Edit…" } else if (a.queues())
        (if (@import("app_queue.zig").followUpHere(a) == .steer) .{ "Steer turn…", "Steer…" } else .{ "Add to queue…", "Queue…" })
    else
        .{ "Message…", "Ask…" };
    for (shorter) |hint| if (c.text.width(hint, style) <= width) return hint;
    return "";
}

fn input(c: *ui.Context, a: *App, k: theme.Colors, shape: Shape, text_w: f32) void {
    // Compact, GPUI's line sits half a point lower than nano's centred one.
    const box = if (shape == .compact) ui.div(c).row().wFull().px(8 - ui.TextFieldRangeWash.side_padding).pt(1).itemsCenter() else ui.div(c).column().wFull();
    defer box.end();
    const full_hint = if (a.engine.state != .connected)
        @import("engine_start.zig").waiting(a)
    else if (a.queue_edit != null)
        "Edit queued message…"
    else if (a.queues())
        // What Return does while a turn runs.
        (if (@import("app_queue.zig").followUpHere(a) == .steer) "Steer this turn…" else "Add to the queue…")
    else if (transcript_view.canFollowUp(a))
        "Ask a follow-up…"
    else
        "Do anything…";
    const placeholder = promptHint(c, a, full_hint, text_w);
    // Keep installation instructions and the log path available when elided.
    if (placeholder.len != full_hint.len and a.composer.text().len == 0 and a.engine.state != .connected and
        (a.engine_start.status == .missing or a.engine_start.status == .failed))
        _ = @import("view_tooltip.zig").on(box, k, .{ .text = full_hint });
    attachments.paste(c, a);
    const field_id = c.peekId(null);
    keepFocus(c, a, field_id);
    // Native popup keys precede the field's Tab traversal and Return submit.
    _ = @import("view_composer_completion.zig").keys(c, a);
    @import("composer_completion.zig").beforeEdit(a, c);
    const prev_edit = c.edits.get(field_id);
    const prev_caret: ?usize = if (prev_edit) |e| e.caret else null;
    const prev_anchor: ?usize = if (prev_edit) |e| e.anchor else null;
    const viewport = transcript_view.paneHeight(c, a) orelse c.size.h;
    const max_lines: u16 = @intFromFloat(@max(1, @min(11, @floor(viewport * 0.35 / line_height))));
    const field_index: u32 = @intCast(c.nodes.items.len);
    const r = ui.textField(c, &a.composer, .{
        .placeholder = placeholder,
        .width = .fill,
        .bare = true,
        .size = text_size,
        // GPUI's composer: 22.75-point lines; with mentions on, its
        // placeholder is muted, not faint (`ComposerInput::render`).
        .line_height = line_height,
        .placeholder_color = k.muted,
        .multiline = true,
        .selection_mode = .prompt,
        .max_lines = if (shape == .compact) 1 else max_lines,
        .caret = message_caret,
        .caret_color = k.caretColor(),
        .range_wash_context = a,
        .range_wash_provider = completionWashes,
    });
    c.node(field_index).style.scroll_bar = false;
    _ = c.scrollbars.remove(field_id);
    _ = c.anims.remove(field_id);
    if (c.edits.get(field_id)) |e| {
        const clicked_field = c.input.pressed and c.input.button == .left and !c.input.secondary and !c.right_press and c.hot == field_id;
        const moved_selection = prev_caret != null and (e.caret != prev_caret.? or e.anchor != prev_anchor.?);
        if (clicked_field or r.changed or moved_selection) c.selection.clear();
    }
    if (r.focused and c.shortcut(.{ .key = 'a', .cmd = true })) {
        if (c.edits.getPtr(field_id)) |e| {
            e.anchor = 0;
            e.caret = a.composer.text().len;
            c.selection.clear();
            c.changed = true;
        }
    }
    // "Send messages with" (Settings › Shortcuts): Enter sends, or starts a
    // new line and ⌘↩ sends (`composerSendBehavior`).
    a.view.composer_caret = r.caret;
    const on_enter = @import("view_settings_shortcuts.zig").sendsOnEnter(a);
    if (a.view.return_waits) |until| {
        const afresh = r.submitted and !c.input.repeat and c.time >= until;
        if (r.changed or afresh) a.view.return_waits = null;
    }
    // A native input method can commit text and request submission in
    // one event. Keep the edit, but never send through the pinned card.
    if (a.view.context.pinned) return;
    if (r.submitted and a.view.return_waits == null) {
        // Shift-Return is always a newline. The field owns this translation,
        // but keep the app boundary safe if a native submit arrives with the
        // modifier still set: it must never send the draft.
        if (on_enter and !c.input.shift) {
            // One held down since it pressed something else is not a send.
            if (!c.input.repeat) a.send();
        } else {
            _ = a.composer.insert(r.caret, "\n");
            a.composer.want_caret = r.caret + 1;
        }
    }
    // ⌘↩ with something typed sends; with Enter sending, during a run it
    // takes the other follow-up, as ⌘⌥↩ always does (`on_modified_submit`,
    // `on_follow_up_shortcut`).
    const queue_mod = @import("app_queue.zig");
    const has_content = std.mem.trim(u8, a.composer.text(), " \n\t").len > 0 or attachments.count(a) > 0 or quotes.count(a) > 0;
    // Where a turn can't be steered there is no other: both queue.
    const other: queue_mod.FollowUp = if (queue_mod.canSteerDraft(a)) queue_mod.opposite(queue_mod.followUpBehavior(a)) else .queue;
    if (has_content and c.shortcut(.{ .key = ui.Shortcut.enter, .cmd = true })) {
        if (on_enter and a.queues() and a.queue_edit == null) a.sendFollowUp(other) else a.send();
    }
    if (has_content and a.queues() and a.queue_edit == null and c.shortcut(.{ .key = ui.Shortcut.enter, .cmd = true, .alt = true })) {
        a.sendFollowUp(other);
    }
    recall(c, a, field_id);
    // ⌘↩ with nothing typed sends the newest queued message now.
    if (!has_content and c.shortcut(.{ .key = ui.Shortcut.enter, .cmd = true })) {
        if (a.queue.items.len > 0) a.queueSendNow(a.queue.items[a.queue.items.len - 1].id);
    }
    if (a.queue_edit != null and c.shortcut(.{ .key = ui.Shortcut.escape })) a.queueFinishEdit(.cancel);
}

/// Keep the accent caret thin so it doesn't cover adjacent punctuation.
pub const message_caret: ui.TextFieldCaret = .{ .width = 1.5, .inset = 1, .radius = 0.75 };

/// ↑ at the text's start or ↓ at its end steps through the chat's earlier
/// prompts (`history_step`, `navigate_prompt_history`), unless a question,
/// a queued edit or the model picker has the composer. The key comes as a
/// shortcut before the field sees it, so the caret hasn't moved yet.
fn recall(c: *ui.Context, a: *App, id: u64) void {
    if (a.wizard != null or a.queue_edit != null or a.picker != .none) return;
    const s = c.input.shortcut orelse return;
    if (s.cmd or s.ctrl or s.alt or s.shift) return;
    const delta: i8 = if (s.key == ui.Shortcut.up) -1 else if (s.key == ui.Shortcut.down) 1 else return;
    const f = c.focused_text orelse return;
    if (f.id != id) return;
    const history = @import("prompt_history.zig");
    const text = a.composer.text();
    if (!history.wantsStep(&a.prompt_nav, text, delta, f.caret, f.anchor, f.marked != null)) return;
    _ = c.shortcut(s);
    const next = a.prompt_nav.step(a.gpa, a.transcript.entries.items, text, delta) catch return;
    if (next) |t| {
        a.composer.set(t);
        c.selection.clear();
    }
}

/// The composer has the keys after the window moves to another chat, pane
/// or tab (`focus_composer`), and keeps them when its field moves in the
/// layout (into a split's pane, or taller with a second line), which
/// gives the field another id.
fn keepFocus(c: *ui.Context, a: *App, id: u64) void {
    const moved = a.view.composer_id != 0 and id != a.view.composer_id and c.focus == a.view.composer_id;
    a.view.composer_frame = c.frame;
    if (a.view.focus_composer or moved) {
        const pill_unfocused = a.view.composer_id == 0 or c.focus != a.view.composer_id;
        c.focus = id;
        if (pill_unfocused) c.changed = true;
        a.view.focus_composer = false;
    }
    a.view.composer_id = id;
}

/// The model chip: what the next message runs on, 24 tall at the footer's
/// leading edge (`PickerKind::HarnessModel`'s trigger). Returns the width
/// it takes this frame, for the footer to share out the rest.
const chip_measure_style: ui.TextStyle = .{ .size = 12, .line_height = 12 * 1.618, .weight = theme.ui_medium_weight };

const ChipMeasure = struct {
    t: @import("app_agent.zig").Target,
    chat_harness: bool,
    max_chip_w: f32,
    unresolved: bool,
    label_loading: bool,
    failed: bool,
    label_text: []const u8,
    suffix_text: ?[]const u8,
    rate_text: ?[]const u8,
    mode_text: ?[]const u8,
    icon_only: bool,
    wanted_w: f32,
    target_w: f32,
    glyph_w: f32,
    idle_drawn_w: f32,
};

fn comparisonLabel(c: *ui.Context, a: *const App) []const u8 {
    const picks = a.view.model_picker.comparison.items();
    const agent = @import("app_agent.zig");
    const mixed = for (picks) |pick| {
        if (!std.mem.eql(u8, pick.harness, picks[0].harness)) break true;
    } else false;
    var text: []const u8 = "";
    for (picks, 0..) |pick, i| {
        const model = if (agent.modelOfFor(a, pick.harness, pick.model)) |m| m.label else pick.model;
        const name = if (mixed) c.print("{s} · {s}", .{ agent.harnessName(a, pick.harness), model }) else model;
        text = c.print("{s}{s}{s}", .{ text, if (i > 0) " + " else "", name });
    }
    return text;
}

fn modeLabel(value: ?[]const u8) ?[]const u8 {
    const id = value orelse return null;
    if (id.len == 0 or id.len > 256 or std.mem.indexOfAny(u8, id, "\r\n\t") != null) return null;
    for ([_][]const u8{ "Plan", "Build", "Ask", "Code", "Edit", "Agent", "Default", "Auto" }) |label| {
        if (std.ascii.eqlIgnoreCase(id, label)) return label;
    }
    return id;
}

fn measureChip(c: *ui.Context, a: *const App, max_w_override: ?f32) ChipMeasure {
    const t = a.target();
    const room = @max(28, transcript_view.paneWidth(c, a) - 32 - 100);
    const max_chip_w = if (max_w_override) |m| @max(28, @min(248, m)) else @min(248, room);
    const selected_chat = if (a.selected) |id| a.findChat(id) else null;
    const chat_harness = if (selected_chat) |ch| ch.harness != null else false;
    const mode_text = if (selected_chat) |ch| modeLabel(ch.acp_mode) else null;
    const unresolved = a.harnesses.items.len == 0 and !chat_harness and a.harnesses_failed;
    const label_loading = !unresolved and a.models.items.len == 0 and t.model == null;
    const failed = if (label_loading) (if (a.view.model_picker.catalogs.get(t.harness)) |cat| cat.failed else false) else false;
    const comparing = a.selected == null and a.view.model_picker.comparison.confirmed();
    const label_text = if (comparing) comparisonLabel(c, a) else if (!unresolved and !label_loading) a.modelLabel(t.model) else "";
    const suffix_text: ?[]const u8 = if (!comparing and !unresolved and !label_loading) (if (t.reasoning) |level| rules.reasoningLabel(level) else null) else null;
    const rate_text: ?[]const u8 = if (!comparing and !unresolved and !label_loading and @import("coding_plan.zig").planActive(a)) @import("coding_plan.zig").rateLabel(a, t.model orelse "") else null;
    const icon_only = max_chip_w < 52;
    var wanted_w: f32 = 12 + 16;
    if (!unresolved and !icon_only) {
        if (label_loading) {
            if (!failed) wanted_w += 6 + 56;
        } else {
            wanted_w += 6 + @ceil(c.text.width(label_text, chip_measure_style));
            if (suffix_text) |sfx| wanted_w += 6 + @ceil(c.text.width(sfx, chip_measure_style));
            if (rate_text) |rate| wanted_w += 6 + @ceil(c.text.width(rate, chip_measure_style));
            if (mode_text) |mode| wanted_w += 6 + @ceil(c.text.width(mode, chip_measure_style));
        }
    }
    const glyph_w: f32 = if (!unresolved and a.harnesses.items.len == 0 and !chat_harness) 5 else 16;
    return .{
        .t = t,
        .chat_harness = chat_harness,
        .max_chip_w = max_chip_w,
        .unresolved = unresolved,
        .label_loading = label_loading,
        .failed = failed,
        .label_text = label_text,
        .suffix_text = suffix_text,
        .rate_text = rate_text,
        .mode_text = mode_text,
        .icon_only = icon_only,
        .wanted_w = wanted_w,
        .target_w = @min(wanted_w, max_chip_w),
        .glyph_w = glyph_w,
        .idle_drawn_w = @min(@max(wanted_w - 16, 12 + (if (icon_only) @as(f32, 0) else 6)) + glyph_w, max_chip_w),
    };
}

/// Non-mutating chip width estimate for layout probes before the footer draws.
pub fn chipWidth(c: *ui.Context, a: *const App) f32 {
    return measureChip(c, a, null).idle_drawn_w;
}

pub fn chip(c: *ui.Context, a: *App, k: theme.Colors) f32 {
    return chipWithMax(c, a, k, null);
}

pub fn chipWithMax(c: *ui.Context, a: *App, k: theme.Colors, max_w_override: ?f32) f32 {
    const mp = @import("model_picker.zig");
    const m = measureChip(c, a, max_w_override);
    const width_sample = mp.ScalarTransition.sample(&a.view.model_picker.chip_width, m.target_w, c.time, c.reduced_motion);
    if (width_sample.moving) c.frameIn(1.0 / 120.0);

    var base = ui.div(c).row().h(24).maxW(m.max_chip_w).px(6).gap(if (m.icon_only) 0 else 6).itemsCenter().rounded(8).clip();
    if (width_sample.moving) base = base.w(width_sample.value);
    if (!m.unresolved and !m.label_loading and (m.icon_only or m.wanted_w > m.max_chip_w or m.mode_text != null)) {
        var hint = if (m.suffix_text) |sfx| c.print("{s} · {s}", .{ m.label_text, sfx }) else m.label_text;
        if (m.mode_text) |mode| hint = c.print("{s} · {s} mode", .{ hint, mode });
        base = @import("view_tooltip.zig").on(base, k, .{ .text = hint });
    }
    // At rest it is its content: the glyph (the 5-point loader until an
    // agent is known) in its insets, the label's gap (kept even for no
    // label), and the words.
    const drawn_w = if (width_sample.moving) @min(width_sample.value, m.max_chip_w) else m.idle_drawn_w;
    // GPUI's trigger uses on_hover: closing by keyboard doesn't move the
    // pointer and must not clear the wash until the pointer actually moves.
    const b = kit.listenerHover(&a.view.hovers, if (a.picker != .none) base.bg(k.hover) else base, k.hover).div;
    defer b.end();
    // The picker's one on-screen control, so the keyboard reaches it too:
    // Tab focuses it (with the accent ring), Return or Space opens it.
    // The `openModelPicker` shortcut, the palette's Switch model and
    // `/model` run the same action: the same picker, anchored to this chip.
    if (@import("control_behavior.zig").activate(c, b, k, "Choose model", true, a.picker != .none)) a.togglePickerCompact();
    if (c.rects.get(c.node(b.index).id)) |r| a.view.chip_anchor = r;
    if (a.selected == null and a.view.model_picker.comparison.confirmed()) {
        icons.icon(c, .@"split-columns", 16, k.muted, 0);
        if (!m.icon_only) kit.ellipsisText(c, m.label_text, .{ .size = 12, .weight = theme.ui_medium_weight, .line_height = 12 * 1.618, .color = k.text }, m.max_chip_w - 34);
        return drawn_w;
    }
    // Before the engine lists them: the glyph spinner for an agent not yet
    // known (an open chat's is: its own), a pulsing bar for its model
    // (`trigger_chip` loading, `chip_icon_loading`).
    // The list failed and nothing names an agent: GPUI's `effective_harness`
    // is none, so a muted terminal and no label, not a loader.
    // Its label is always a child, empty or not, so its gap stays.
    if (m.unresolved) {
        icons.icon(c, .terminal, 16, k.muted, 0);
        if (!m.icon_only) _ = c.leaf(.{ .width = .{ .px = 0 } }, .none, null);
        return drawn_w;
    }
    if (a.harnesses.items.len == 0 and !m.chat_harness) {
        kit.snake(c, k);
    } else if (chipMaker(a)) |maker| {
        // With the two-step picker, the model's maker names it, untinted
        // (muted); the agent's mark only when no maker is known (pickers.rs
        // `model_maker`/`maker_icon` over `model_chip_icon`).
        icons.icon(c, maker, 16, k.muted, 0);
    } else {
        const mark = icons.harnessMark(m.t.harness);
        icons.icon(c, mark.name, 16, mark.brand orelse k.muted, 0);
    }
    if (m.icon_only) return drawn_w;
    if (m.label_loading) {
        // A failed catalog has nothing to name: no label, no ghost bar.
        if (m.failed) _ = c.leaf(.{ .width = .{ .px = 0 } }, .none, null) else skeleton(c);
        return drawn_w;
    }
    // `hover_blend`: the label brightens under the pointer, rolling Scritto-style when changed.
    // Re-read after `togglePickerCompact` in case opening the picker synced `a.models`.
    const live_t = a.target();
    const live_label = if (!m.unresolved and !m.label_loading) a.modelLabel(live_t.model) else m.label_text;
    const live_suffix: ?[]const u8 = if (!m.unresolved and !m.label_loading) (if (live_t.reasoning) |level| rules.reasoningLabel(level) else null) else m.suffix_text;
    const live_rate: ?[]const u8 = if (!m.unresolved and !m.label_loading and @import("coding_plan.zig").planActive(a)) @import("coding_plan.zig").rateLabel(a, live_t.model orelse "") else m.rate_text;
    const label_st: ui.TextStyle = .{ .size = 12, .line_height = 12 * 1.618, .weight = theme.ui_medium_weight, .color = if (b.hovered()) k.text else k.text.alpha(0.9) };
    const suffix_st: ui.TextStyle = .{ .size = 12, .line_height = 12 * 1.618, .weight = theme.ui_medium_weight, .color = k.metadata(0.7) };
    const rate_st: ui.TextStyle = .{ .size = 12, .line_height = 12 * 1.618, .tabular = true, .color = k.muted };
    const text_room = @max(0, m.max_chip_w - (12 + m.glyph_w + 6));
    const live_label_w = @ceil(c.text.width(live_label, chip_measure_style));
    const live_suffix_w: f32 = if (live_suffix) |sfx| 6 + @ceil(c.text.width(sfx, chip_measure_style)) else 0;
    const live_rate_w: f32 = if (live_rate) |rate| 6 + @ceil(c.text.width(rate, chip_measure_style)) else 0;
    const mode_w: f32 = if (m.mode_text) |mode| 6 + @ceil(c.text.width(mode, chip_measure_style)) else 0;
    const show_mode = m.mode_text != null and mode_w + 36 <= text_room;
    const label_room = if (show_mode) text_room - mode_w else text_room;
    if (live_label_w + live_suffix_w + live_rate_w <= label_room) {
        // Only a pick rolls the label; a chat or tab switch changes it at once.
        const roll = a.view.roll_model_label;
        var changed = kit.rollTextWhen(c, "composer-model-label", live_label, label_st, roll);
        if (live_suffix) |sfx| changed = kit.rollTextWhen(c, "composer-effort-suffix", sfx, suffix_st, roll) or changed;
        if (live_rate) |rate| changed = kit.rollTextWhen(c, "composer-plan-rate", rate, rate_st, roll) or changed;
        if (changed) a.view.roll_model_label = false;
    } else {
        kit.ellipsisText(c, live_label, label_st, @max(40, label_room - live_rate_w));
        if (live_rate) |rate| _ = kit.rollTextWhen(c, "composer-plan-rate", rate, rate_st, false);
    }
    if (show_mode) _ = kit.rollTextWhen(c, "composer-agent-mode", m.mode_text.?, suffix_st, false);
    return drawn_w;
}

/// Whether the footer says what a message sent now does: only while a turn
/// runs, when it does something other than start one.
pub fn followUpShown(a: *const App) bool {
    return @import("app_queue.zig").followUpMatters(a);
}

/// "Steer" or "Queue", as the follow-up switch says it.
pub fn followUpLabel(a: *const App) []const u8 {
    return if (@import("app_queue.zig").followUpHere(a) == .steer) "Steer" else "Queue";
}

/// Follow-up mode switch in the composer footer: shows whether a message
/// sent during a live turn will Steer or Queue, and toggles on click. In a
/// chat that can't be steered it is a plain label.
/// `glyph_only` leaves its word to the tooltip where the footer is narrow.
pub fn followUpChip(c: *ui.Context, a: *App, k: theme.Colors, glyph_only: bool) void {
    const queue_mod = @import("app_queue.zig");
    if (!followUpShown(a)) return;
    const is_steer = queue_mod.followUpHere(a) == .steer;
    const switches = queue_mod.canSteerDraft(a);
    const hint = if (attachments.count(a) > 0)
        "Messages with attachments wait until the turn finishes. Your follow-up setting stays the same."
    else if (!switches)
        (if (queue_mod.onAnotherComputer(a)) "Messages sent during a turn wait until it finishes. A chat on another computer can't be steered" else "Messages sent during a turn wait until it finishes. This agent can't be steered")
    else if (is_steer)
        "Messages sent during a turn reach the agent at its next step. Click to queue them instead, in every chat"
    else
        "Messages sent during a turn wait until it finishes. Click to steer instead, in every chat";
    ui.key(c, "composer-follow-up-chip");
    var b = ui.div(c).row().h(20).px(if (glyph_only) 4 else 8).gap(if (glyph_only) 0 else 5).itemsCenter().rounded(6);
    if (switches) b = b.hover(k.hover).control();
    b = @import("view_tooltip.zig").on(b, k, .{ .text = hint });
    defer b.end();
    const hot = switches and b.hovered();
    const color = if (hot) k.text else if (is_steer) k.text.alpha(0.78) else k.metadata(0.7);
    icons.icon(c, if (is_steer) .@"fast-tier" else .@"queue-drag-handle", 12, color, 0);
    if (!glyph_only) ui.text(c, followUpLabel(a), .{
        .size = 12,
        .line_height = 12 * 1.618,
        .weight = theme.ui_medium_weight,
        .color = color,
    });
    if (!switches) return;
    if (@import("control_behavior.zig").activate(c, b, k, if (is_steer) "Steer, messages reach the running turn" else "Queue, messages wait for the turn to finish", true, false)) {
        queue_mod.toggleFollowUp(a);
        // A press must not leave the message box without the keys.
        if (!c.keyboard_modality) a.view.focus_composer = true;
    }
}

/// The selected model's maker mark, or the catalog's first model's when
/// none is picked, as the label resolves it.
fn chipMaker(a: *App) ?icons.Name {
    const mp = @import("model_picker.zig");
    const t = a.target();
    const list = mp.modelsFor(a, t.harness);
    const id = t.model orelse (if (list.len > 0) list[0].id else return null);
    for (list) |m| if (std.mem.eql(u8, m.id, id)) return mp.makerIcon(m);
    return null;
}

/// A label still loading: a 56 by 11 bar whose opacity breathes between
/// 0.35 and 0.75 every 2.4 s (popover.rs `skeleton_bar`).
pub fn skeleton(c: *ui.Context) void {
    // Reduced motion: a still bar, and no frames for it.
    const phase: f32 = if (c.reduced_motion) 0.5 else @sin(@as(f32, @floatCast(c.time)) * std.math.tau / 2.4) * 0.5 + 0.5;
    if (!c.reduced_motion) kit.loaderFrame(c, 1.0 / 30.0);
    _ = c.leaf(.{ .width = .{ .px = 56 }, .height = .{ .px = 11 }, .radius = 5.5, .background = c.theme.text.alpha(0.08 * (0.35 + 0.4 * phase)) }, .none, null);
}

pub const SendFacts = struct {
    empty: bool,
    running: bool,
    stopping: bool = false,
    chat_blocked: bool = false,
    uploads_ready: bool = true,
    connected: bool = true,
};

pub const SendButton = struct {
    stop: bool,
    stopping: bool = false,
    /// Drawn faint: a click would not send now.
    dimmed: bool,
    /// A click does something: sends, stops, or says why it can't send.
    acts: bool,
};

/// The Send/Stop button's state. It is dimmed whenever a click can't send
/// (nothing typed, the engine down, a plain chat with no Auto tier,
/// uploads still going). With the engine down a click still reaches
/// `App.send`, which says so instead of failing silently.
pub fn sendButton(f: SendFacts) SendButton {
    const stop = f.running and f.empty;
    if (stop and f.stopping) return .{ .stop = true, .stopping = true, .dimmed = true, .acts = false };
    if (stop) return .{ .stop = true, .stopping = false, .dimmed = false, .acts = true };
    const sendable = !f.empty and !f.chat_blocked and f.uploads_ready;
    return .{ .stop = false, .stopping = false, .dimmed = !sendable or !f.connected, .acts = sendable };
}

test "send button dims when it can't send and still explains a disconnected send" {
    const t = std.testing;
    try t.expectEqual(SendButton{ .stop = false, .dimmed = true, .acts = false }, sendButton(.{ .empty = true, .running = false }));
    try t.expectEqual(SendButton{ .stop = false, .dimmed = false, .acts = true }, sendButton(.{ .empty = false, .running = false }));
    try t.expectEqual(SendButton{ .stop = false, .dimmed = true, .acts = true }, sendButton(.{ .empty = false, .running = false, .connected = false }));
    try t.expectEqual(SendButton{ .stop = false, .dimmed = true, .acts = false }, sendButton(.{ .empty = false, .running = false, .uploads_ready = false }));
    try t.expectEqual(SendButton{ .stop = true, .dimmed = false, .acts = true }, sendButton(.{ .empty = true, .running = true }));
}

/// What the round button does: the palette's words for stopping.
pub fn sendTip(stop: bool) []const u8 {
    return if (stop) "Stop running session" else "Send";
}

test "the send button says Send, or Stop running session mid-run" {
    try std.testing.expectEqualStrings("Send", sendTip(false));
    try std.testing.expectEqualStrings("Stop running session", sendTip(true));
}

/// Send (or queue, while a run goes); Stop with nothing typed mid-run.
fn send(c: *ui.Context, a: *App, k: theme.Colors, pad_left: f32) void {
    const empty = std.mem.trim(u8, a.composer.text(), " \n\t").len == 0 and attachments.count(a) == 0 and quotes.count(a) == 0;
    const facts: SendFacts = .{
        .empty = empty,
        // A turn waiting for an answer is still running, and Stop ends it.
        .running = switch (a.selectedStatus()) {
            .working, .awaiting_input => true,
            else => false,
        },
        .stopping = a.optimistic.isStopping(a.selected),
        .chat_blocked = @import("app_agent.zig").chatSendBlocked(a),
        .uploads_ready = attachments.ready(a),
        .connected = a.engine.state == .connected,
    };
    var state = sendButton(facts);
    const stop = state.stop;
    const preparing = a.view.model_picker.comparison.preparing != null;
    const saving = !stop and a.queue_edit != null and a.queue_edit.?.saving;
    if (saving or preparing) {
        state.dimmed = true;
        state.acts = false;
    }
    const label: []const u8 = if (state.stopping)
        "Stopping…"
    else if (stop)
        "Stop turn"
    else if (a.queue_edit != null)
        "Save changes"
    else if (a.view.model_picker.comparison.confirmed())
        c.print("Send to {d} models, billed separately", .{a.view.model_picker.comparison.count})
    else if (!a.queues())
        "Send message"
    else if (@import("app_queue.zig").followUpHere(a) == .steer)
        "Steer turn"
    else
        "Queue message";
    const hint = if (stop)
        label
    else if (preparing)
        "Preparing comparison chats…"
    else if (saving)
        "Saving changes…"
    else if (!facts.connected)
        "Waiting for the engine to reconnect"
    else if (facts.chat_blocked)
        @import("app_agent.zig").chatNote(a) orelse "Waiting for an Auto model"
    else if (!facts.uploads_ready)
        "Finish or remove the pending attachments"
    else
        label;
    const pad = ui.div(c).row().pl(pad_left);
    defer pad.end();
    // A release meant for Send must never activate a newly appeared Stop.
    ui.key(c, label);
    if (sendCircle(c, k, state, hint, label)) {
        if (stop) a.interrupt() else a.send();
    }
}

/// The round Send/Stop button: filled with the primary accent, its glyph
/// contrast-checked on it (`render_send_button`, `on_primary_accent`),
/// faint while a click would not send. `.circular()` renders a true
/// analytical Euclidean circle rather than a squircle polygon. True when
/// a click (or the keyboard) pressed it while it acts.
pub fn sendCircle(c: *ui.Context, k: theme.Colors, state: SendButton, tip: []const u8, label: []const u8) bool {
    var b = ui.div(c).row().size(control_size, control_size).center().roundedFull().circular().bg(k.accent);
    b = @import("view_tooltip.zig").on(b, k, .{ .text = tip });
    b = b.opacity(if (state.dimmed) 0.35 else if (b.hovered()) 0.85 else 1);
    defer b.end();
    const pressed = @import("control_behavior.zig").activate(c, b.control(), k, label, state.acts, false);
    if (state.stop) {
        _ = c.leaf(.{ .width = .{ .px = 11 }, .height = .{ .px = 11 }, .radius = 3, .background = k.onAccent() }, .none, null);
    } else {
        icons.icon(c, .@"arrow-up", 14, k.onAccent(), 0);
    }
    return pressed;
}

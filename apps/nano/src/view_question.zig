//! The agent's question, in the composer's place (crates/ui/src/composer.rs
//! `render_wizard`): its header and "1/2", the question, numbered options
//! (1–9 pick them while the answer box is empty), the answer box, and
//! "Stop turn", "Back", "Next" or "Submit". A question carrying an
//! agent's MCP server proposal (`mcpProposal`) is drawn as its own card
//! instead (`proposal`).
//!
//! The panel is never taller than its pane gives the composer dock: the
//! question and the options scroll in what the header, the answer box and
//! the buttons leave (`Nano/QuestionPanel.lean`).
const std = @import("std");
const json = std.json;
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const attachments = @import("app_attachments.zig");
const rules = @import("motion_rules.zig");
const App = @import("app.zig").App;

/// A question's ordinary inline surface needs room for a readable option
/// and its fixed controls. Tiny split panes instead use the focused chat's
/// single window-bounded outlet. No separate wizard or draft state is made.
pub fn expanded(c: *ui.Context, a: *const App) bool {
    if (a.wizard == null or !@import("app_question.zig").ownsActivePane(a)) return false;
    const width = @import("view_composer.zig").dockedWidth(@import("view_transcript.zig").paneWidth(c, a), @import("view_transcript.zig").column_w);
    var height = a.view.chrome.height;
    if (a.tabs.layout()) |s| {
        if (!s.zoomed and s.axis == .vertical and @import("view_tab_strip.zig").layoutExpanded(a) == null) height = @import("panel_chrome.zig").paneSpan(height, s.shares.items[s.focus], s.panes.items.len, false);
    }
    const actions = @import("view_actions.zig");
    return width < 360 or height - actions.toolbarHeight(a) - actions.dockHeight(a) < 320;
}

/// Outside pane clipping, but below menus/dialogs. Only App's selected-chat
/// wizard can render here; read-only neighbors never mount an answer field.
pub fn overlay(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (!expanded(c, a)) return;
    ui.key(c, c.print("focused-question-{s}-{s}", .{ a.selected.?, a.wizard.?.request_id }));
    // Nonmodal: the card gets room outside its tiny split, not ownership
    // of the whole window. Sidebar, tabs and neighboring panes stay usable.
    // Clicking another pane hides this outlet without discarding its draft.
    const outlet = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(3).center();
    defer outlet.end();
    const dock = ui.div(c).column().w(@min(640, @max(0, c.size.w - 32))).maxH(@max(0, c.size.h - 32));
    defer dock.end();
    panel(c, a, k, @min(640, @max(0, c.size.w - 32)), .{ .height = c.size.h - 20, .dock = dock.index });
}

/// Where the panel may grow to (view_composer.zig `docked`).
pub const Room = struct {
    /// The dock's share of its pane's height.
    height: f32,
    /// The dock's box, which also holds its foot padding, the queue tray
    /// and dictation status.
    dock: u32,
};

/// A box's height as last laid out (`fallback` before it has been). Layout
/// runs again when this frame changes it.
pub fn laidHeight(c: *ui.Context, index: u32, fallback: f32) f32 {
    c.node(index).layout_dependent = true;
    return if (c.rects.get(c.node(index).id)) |r| r.h else fallback;
}

/// A box that is its content's height up to a limit set once the panel is
/// built, and scrolls past it under an overlay bar (the content keeps its
/// width, so its height doesn't depend on the limit).
pub fn scrolls(c: *ui.Context, k: theme.Colors) ui.Div {
    return ui.div(c).column().wFull().maxH(0).scrollY().scrollbar(.{ .overlay = k.faint.alpha(0.5) });
}

/// Over the foot of a box that scrolls on (`view`, its content
/// `content_h` tall): its last 20 points fade into the panel while more is
/// below, the transcript's `TRANSCRIPT_FADE_BAND` upside down. Drawn after
/// the box, in the frame that holds it. The panel is its own opaque
/// surface on glass too, so the tint is its colour.
pub fn fadeFoot(c: *ui.Context, k: theme.Colors, view: u32, content_h: f32) void {
    if (!std.math.isFinite(content_h)) return;
    const id = c.node(view).id;
    const r = c.rects.get(id) orelse return;
    if (content_h - r.h - (c.scroll.get(id) orelse 0) <= 0.5) return;
    const band: f32 = @min(20, r.h);
    var y: f32 = 0;
    while (y < band) : (y += 1) {
        _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.composer.alpha((y + 0.5) / band), .absolute = true, .offset = .{ .x = 0, .y = r.h - band + y } }, .none, null);
    }
}

pub fn panel(c: *ui.Context, a: *App, k: theme.Colors, w: f32, room: Room) void {
    if (!@import("app_question.zig").ownsActivePane(a)) return;
    const initial_wz = if (a.wizard) |*x| x else return;
    // An agent's MCP server proposal has its own card; the field alone
    // chooses it, never the header or the request id.
    if (initial_wz.question().mcp_proposal) |text| return proposal(c, a, k, w, room, text);
    const typed_empty = std.mem.trim(u8, a.composer.text(), " \n\t").len == 0;
    const key_act = keys(c, a, initial_wz.question().options.len, typed_empty);
    const wz = if (a.wizard) |*x| x else return;
    const q = wz.question();
    // Submit, Back, and Cancel close or mutate the wizard `wz` and `q` point into,
    // so actions wait until the panel is drawn.
    var act: PanelAction = key_act;
    defer switch (act) {
        .none => {},
        .advance => a.wizardAdvance(),
        .back => a.wizardBack(),
        .dismiss => a.wizardDismiss(),
    };
    const box = kit.shadowLg(ui.div(c).column().w(w).bg(k.composer).border(k.border).borderW(1).rounded(@import("view_composer.zig").radius));
    defer box.end();
    // Only the card consumes hits; its transparent window-sized outlet
    // deliberately does not block navigation to a different pane.
    _ = box.interaction();
    // What the dock holds besides this panel, as both were last laid out
    // (its 40-point foot before the panel has been).
    const dock_h = laidHeight(c, room.dock, 0);
    const self_h = laidHeight(c, box.index, 0);
    const around = if (dock_h > 0 and self_h > 0) @max(0, dock_h - self_h) else 40;
    const max_h = rules.questionPanelMax(room.height, around);
    c.node(box.index).style.max_height = max_h;
    // The parts that stay put: the body's insets, the header, the hint, the
    // answer box and the buttons. The question and the options, each in a
    // box that scrolls, share the rest.
    var pinned: f32 = 16 + 12;
    const unknown = std.math.inf(f32);
    var question_box: u32 = undefined;
    var question_h: f32 = unknown;
    var options_box: ?u32 = null;
    var options_h: f32 = 0;
    {
        const body = ui.div(c).column().wFull().px(16).pt(16).pb(12);
        defer body.end();
        {
            const title = if (q.header.len > 0) q.header else "Question";
            const label = tracked(c, title);
            const style: ui.TextStyle = .{ .size = 10.5, .weight = .medium, .color = k.muted.alpha(0.6) };
            const count_style: ui.TextStyle = .{ .tabular = true, .size = 10, .weight = .medium, .color = k.muted.alpha(0.6) };
            const count = if (wz.questions.len > 1) c.print("{d}/{d}", .{ wz.page + 1, wz.questions.len }) else "";
            // Leave the counter, its padding and the gap outside the header budget.
            const count_w = if (count.len > 0) @ceil(c.text.width(count, count_style)) + 12 + 10 else 0;
            const label_w = @max(0, w - 2 * 16 - count_w);
            var head = ui.div(c).row().gap(10).itemsCenter().control();
            if (c.text.width(label, style) > label_w) head = @import("view_tooltip.zig").on(head, k, .{ .text = title });
            defer head.end();
            pinned += laidHeight(c, head.index, 14);
            kit.ellipsisText(c, label, style, label_w);
            if (count.len > 0) {
                const counter = ui.div(c).row().h(20).px(6).rounded(6).itemsCenter().bg(k.ink(0.06));
                defer counter.end();
                ui.text(c, count, count_style);
            }
        }
        {
            const frame = ui.div(c).column().wFull();
            defer frame.end();
            defer fadeFoot(c, k, question_box, question_h);
            // Keyed by its page: the next question starts at its top.
            ui.key(c, c.print("wizard-question-{s}-{d}", .{ wz.request_id, wz.page }));
            const view = scrolls(c, k);
            defer view.end();
            question_box = view.index;
            const q_hash = std.hash.Wyhash.hash(0, q.question);
            ui.key(c, c.print("wizard-q-{s}-{d}-{x}", .{ wz.request_id, wz.page, q_hash }));
            const qt = ui.div(c).column().wFull().pt(6);
            c.node(qt.index).style.selectable = true;
            defer qt.end();
            question_h = laidHeight(c, qt.index, unknown);
            // Agents write questions in Markdown (bold, code spans, lists),
            // as their replies (composer.rs `question_markdown`).
            @import("view_markdown.zig").markdown(c, k, q.question, &a.view.copy_feedback);
        }
        if (q.multi_select) {
            const hint = ui.div(c).row().pt(4).control();
            defer hint.end();
            pinned += laidHeight(c, hint.index, 20);
            ui.text(c, "Select one or more options.", .{ .size = 12, .color = k.muted.alpha(0.65) });
        }
        if (q.options.len > 0) {
            const frame = ui.div(c).column().wFull();
            defer frame.end();
            defer fadeFoot(c, k, options_box.?, options_h);
            ui.key(c, c.print("wizard-options-{s}-{d}", .{ wz.request_id, wz.page }));
            const view = scrolls(c, k);
            defer view.end();
            options_box = view.index;
            const list = ui.div(c).column().wFull().pt(12).gap(4).control();
            defer list.end();
            options_h = laidHeight(c, list.index, unknown);
            for (q.options, 0..) |opt, i| {
                ui.key(c, c.print("opt-{d}-{d}", .{ wz.page, i }));
                const on = wz.picked(i) and typed_empty;
                var r = ui.div(c).row().wFull().px(14).py(10).gap(12).itemsCenter().rounded(12).control();
                r = if (on) r.bg(k.ink(0.09)).border(k.ink(0.16)).borderW(1) else r.bg(k.ink(0.025)).hover(k.ink(0.06));
                defer r.end();
                if (r.clicked()) a.wizardPick(i);
                if (i < 9) {
                    const n = ui.div(c).row().size(22, 22).center().rounded(6).bg(k.ink(if (on) 0.16 else 0.05));
                    defer n.end();
                    ui.text(c, c.print("{d}", .{i + 1}), .{ .tabular = true, .size = 11, .color = if (on) k.text else k.muted.alpha(0.6) });
                }
                ui.text(c, opt, kit.style(c, 13.5, 19, .{ .wrap = true, .weight = .medium, .color = if (on) k.text else k.text.alpha(0.9) }));
            }
        }
    }
    {
        const editor = ui.div(c).column().wFull().itemsCenter();
        defer editor.end();
        pinned += laidHeight(c, editor.index, 40);
        _ = c.leaf(.{ .width = .{ .px = @max(0, w - 32) }, .height = .{ .px = 1 }, .background = k.wash(0.06) }, .none, null);
        @import("view_composer_attachments.zig").strip(c, a, k, w);
        // Keep the field's identity when a file appears or is removed,
        // and keep each page's selection and undo history independent.
        ui.key(c, c.print("answer-{s}-{d}", .{ wz.request_id, wz.page }));
        const line = ui.div(c).row().wFull().pt(8).pb(4).px(16).itemsCenter();
        defer line.end();
        @import("view_composer.zig").attachButtons(c, a, k, false);
        const field = ui.div(c).column().grow().w(0).px(4);
        defer field.end();
        const any_pick = wz.picks[wz.page].items.len > 0;
        attachments.paste(c, a);
        const field_id = c.peekId(null);
        const prev_edit = c.edits.get(field_id);
        const prev_caret: ?usize = if (prev_edit) |e| e.caret else null;
        const prev_anchor: ?usize = if (prev_edit) |e| e.anchor else null;
        const field_index: u32 = @intCast(c.nodes.items.len);
        const moved = a.view.composer_id != 0 and a.view.composer_id != field_id and c.focus == a.view.composer_id;
        if ((a.view.focus_composer or moved) and !@import("view.zig").menuKeepsKeys(a)) {
            c.focus = field_id;
            a.view.focus_composer = false;
        }
        a.view.composer_id = field_id;
        a.view.composer_frame = c.frame;
        const strip_budget: f32 = if (attachments.count(a) > 0) 148 else 0;
        const r = ui.textField(c, &a.composer, .{
            .placeholder = if (q.options.len == 0)
                "Type your answer"
            else if (any_pick)
                "Type your own answer, or leave this blank to use the selected option"
            else
                "Type your own answer, or pick an option above",
            .width = .fill,
            .bare = true,
            .size = 14,
            .multiline = true,
            .max_lines = @intFromFloat(std.math.clamp(@floor((max_h - 170 - strip_budget) / 23), 1, 8)),
        });
        c.node(field_index).style.scroll_bar = false;
        _ = c.scrollbars.remove(field_id);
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
        if (r.submitted) act = .advance;
    }
    {
        const foot = ui.div(c).row().wFull().px(16).pb(16).pt(4).itemsCenter().control();
        defer foot.end();
        pinned += laidHeight(c, foot.index, 50);
        if (button(c, k, "Stop turn", false, true)) act = .dismiss;
        ui.spacer(c);
        if (wz.page > 0 and button(c, k, "Back", false, true)) act = .back;
        if (button(c, k, if (wz.last()) "Submit" else "Next", true, wz.canAdvance() or !typed_empty)) act = .advance;
    }
    const share = rules.questionPanelSplit(max_h - pinned, question_h, options_h);
    c.node(question_box).style.max_height = share.question;
    if (options_box) |index| c.node(index).style.max_height = share.options;
}

const PanelAction = enum { none, advance, back, dismiss };

/// The proposal card's two answers (protocol/desktop/mcp-propose.json
/// `answers`).
pub const add_answer = "Add";
pub const decline_answer = "Don't add";
/// Under "Saves to" when the chat's agent works in its own worktree
/// (mcp-propose.json `worktreeNote`).
pub const worktree_note = "This chat works in its own worktree; the server is saved there, not in the project's main folder.";

/// An agent's MCP server proposal (`mcpProposal`, docs/test-plans/
/// mcp-propose-tool.md "The card"): Settings' own preview of what would be
/// added, the agent's reason in its own block as plain text, and exactly
/// two actions, Add <name> (Add N servers) and Don't add. No answer field,
/// no Stop turn: Escape is Don't add, digits and Return do nothing,
/// and nothing answers by itself.
fn proposal(c: *ui.Context, a: *App, k: theme.Colors, w: f32, room: Room, text: []const u8) void {
    const preview = @import("view_mcp_preview.zig");
    const wz = if (a.wizard) |*x| x else return;
    const q = wz.question();
    // Answering hands the wizard to its draft entry, so it waits until the
    // card is drawn.
    var answer: ?[]const u8 = if (proposalEscape(c, a)) decline_answer else null;
    defer if (answer) |label| @import("app_question.zig").answerProposal(a, label);
    const pv = json.parseFromSliceLeaky(json.Value, c.alloc(), text, .{ .allocate = .alloc_always }) catch json.Value.null;
    const box = kit.shadowLg(ui.div(c).column().w(w).bg(k.composer).border(k.border).borderW(1).rounded(@import("view_composer.zig").radius));
    defer box.end();
    _ = box.interaction();
    const dock_h = laidHeight(c, room.dock, 0);
    const self_h = laidHeight(c, box.index, 0);
    const around = if (dock_h > 0 and self_h > 0) @max(0, dock_h - self_h) else 40;
    const max_h = rules.questionPanelMax(room.height, around);
    c.node(box.index).style.max_height = max_h;
    // The header and the actions stay put; what would be added scrolls.
    var pinned: f32 = 0;
    {
        const head = ui.div(c).row().wFull().px(16).pt(16).pb(10).itemsCenter().control();
        defer head.end();
        pinned += laidHeight(c, head.index, 42);
        ui.text(c, tracked(c, if (q.header.len > 0) q.header else "Add an MCP server?"), .{ .size = 11, .line_height = 16, .weight = .medium, .color = k.muted.alpha(0.6) });
    }
    // The box's edge and the body's insets.
    const text_w = @max(w - 2 - 2 * 16, 120);
    var body_box: u32 = undefined;
    var body_h: f32 = std.math.inf(f32);
    {
        const frame = ui.div(c).column().wFull();
        defer frame.end();
        defer fadeFoot(c, k, body_box, body_h);
        ui.key(c, c.print("mcp-proposal-{s}", .{wz.request_id}));
        const view = scrolls(c, k);
        defer view.end();
        body_box = view.index;
        const body = ui.div(c).column().wFull().px(16).pb(4).gap(12);
        c.node(body.index).style.selectable = true;
        defer body.end();
        body_h = laidHeight(c, body.index, std.math.inf(f32));
        const in_worktree = if (preview.field(pv, "inWorktree")) |v| v == .bool and v.bool else false;
        preview.draw(c, k, pv, text_w, .{ .worktree_note = if (in_worktree) worktree_note else null });
        const reason = preview.str(pv, "reason");
        if (reason.len > 0) {
            // The agent's words, apart from Harness's own: plain text, so
            // Markdown in them stays as written.
            const quote = ui.div(c).column().w(text_w).px(12).py(10).gap(2).rounded(8).bg(k.ink(0.035)).border(k.wash(0.06)).borderW(1);
            defer quote.end();
            ui.text(c, "In the agent's words", .{ .size = 11, .line_height = 16, .weight = .medium, .color = k.muted });
            const col = ui.div(c).column().w(@max(text_w - 2 - 2 * 12, 80));
            defer col.end();
            ui.text(c, reason, .{ .size = 12, .line_height = 18, .wrap = true, .color = k.text });
        }
    }
    {
        const foot = ui.div(c).row().wFull().px(16).pt(14).pb(16).gap(8).itemsCenter().control();
        defer foot.end();
        pinned += laidHeight(c, foot.index, 62);
        ui.spacer(c);
        if (kit.actionButton(c, k, decline_answer, .{ .key = "mcp-proposal-decline" })) answer = decline_answer;
        const add = preview.addLabel(c, preview.list(pv, "servers"));
        if (kit.actionButton(c, k, add, .{ .kind = .primary, .key = "mcp-proposal-add" })) answer = add_answer;
    }
    c.node(body_box).style.max_height = @max(0, max_h - pinned);
}

/// Escape on the card is Don't add, unless a menu or another text field
/// has the keys.
fn proposalEscape(c: *ui.Context, a: *App) bool {
    if (!@import("app_question.zig").ownsActivePane(a)) return false;
    if (@import("view.zig").menuKeepsKeys(a) or a.view.account_menu or a.view.close_choice) return false;
    if (c.focus != 0 and c.focus != a.view.composer_id and c.edits.contains(c.focus)) return false;
    return c.shortcut(.{ .key = ui.Shortcut.escape });
}

/// 1–9 pick while the answer box is empty; Escape cancels pending auto-advance,
/// steps back or clears picks, and never ends the turn.
fn keys(c: *ui.Context, a: *App, options: usize, typed_empty: bool) PanelAction {
    if (!@import("app_question.zig").ownsActivePane(a) or c.focus == 0 or c.focus != a.view.composer_id) return .none;
    if (@import("view.zig").menuKeepsKeys(a) or a.view.account_menu or a.view.close_choice) return .none;
    if (typed_empty) {
        var i: usize = 0;
        while (i < @min(options, 9)) : (i += 1) {
            if (c.shortcut(.{ .key = @as(u21, '1') + @as(u21, @intCast(i)) })) a.wizardPick(i);
        }
    }
    if (c.shortcut(.{ .key = ui.Shortcut.escape })) {
        if (a.wizard) |*w| {
            if (w.advance_at != null) {
                w.advance_at = null;
                w.picks[w.page].clearRetainingCapacity();
                a.redraw();
                return .none;
            }
            if (typed_empty) {
                if (w.page > 0) return .back;
                if (w.picks[0].items.len > 0) {
                    w.picks[0].clearRetainingCapacity();
                    a.redraw();
                    return .none;
                }
                // Nothing left to clear: only Stop turn ends the turn.
                return .none;
            }
        }
    }
    return .none;
}

/// A header as the desktop sets it: upper case, hair spaces between letters.
fn tracked(c: *ui.Context, s: []const u8) []const u8 {
    // Byte-wise tracking is safe only for ASCII. Keep other scripts and
    // composed characters together for the platform text shaper.
    for (s) |ch| if (ch >= 0x80) return s;
    var out: std.ArrayList(u8) = .empty;
    for (s, 0..) |ch, i| {
        if (i > 0) out.appendSlice(c.alloc(), "\u{200A}") catch {};
        out.append(c.alloc(), std.ascii.toUpper(ch)) catch {};
    }
    return out.items;
}

/// A dialog button: the primary one solid, the others ghosts.
pub fn button(c: *ui.Context, k: theme.Colors, label: []const u8, primary: bool, enabled: bool) bool {
    var b = ui.div(c).row().px(if (primary) 16 else 12).py(6).rounded(8).itemsCenter().control();
    b = if (primary) b.bg(k.solid) else b.hover(k.ink(0.06));
    if (!enabled) b = b.opacity(0.4);
    defer b.end();
    const hot = b.hovered();
    const color = if (primary) k.on_solid else if (hot) k.text else k.muted;
    ui.text(c, label, .{ .size = 13, .weight = if (primary) .medium else .regular, .color = color });
    return b.clicked() and enabled;
}

/// The question as the transcript keeps it: a chip, "Waiting for you"
/// until it is answered. It ends inside its column, `col` wide: the
/// question fades to fit, and in a column too narrow for both the status
/// is left to the panel under the transcript.
pub fn chip(c: *ui.Context, k: theme.Colors, question: []const u8, resolved: bool, col: f32) void {
    const outer = ui.div(c).column().py(4).control();
    defer outer.end();
    const word_st: ui.TextStyle = .{ .size = 12, .weight = .medium, .color = k.muted };
    const question_st: ui.TextStyle = .{ .size = 12, .color = k.text.alpha(0.9) };
    const status_st: ui.TextStyle = .{ .size = 12, .color = k.muted };
    const status = "Waiting for you";
    // Two 8-point insets, the tile, "Question" and the gaps after each.
    const lead = 8 + 20 + 8 + @ceil(c.text.width("Question", word_st)) + 8 + 8;
    const fit = rules.questionChipFit(
        col,
        lead,
        @ceil(c.text.width(question, question_st)),
        if (resolved) 0 else 8 + @ceil(c.text.width(status, status_st)),
    );
    const r = ui.div(c).row().h(34).maxW(col).px(8).gap(8).itemsCenter().rounded(10).border(k.wash(0.08)).borderW(1).bg(k.ink(0.045)).clip();
    defer r.end();
    const tile = ui.div(c).row().size(20, 20).center().rounded(6).bg(k.ink(0.09));
    icons.icon(c, .@"chat-round-line", 12, k.muted, 0);
    tile.end();
    ui.text(c, "Question", word_st);
    kit.fadeText(c, question, question_st, fit.label);
    if (fit.waiting) ui.text(c, status, status_st);
}

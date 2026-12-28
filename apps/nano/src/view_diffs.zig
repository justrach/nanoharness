//! A checkout's diff, as the changes pane draws it (crates/ui/src/changes.rs):
//! the scope (working tree, branch, latest turn), discard and fold-all, a
//! summary ("3 Uncommitted changes  +12 −4"), then per file a header that
//! folds it, its notices, hunk headers, and lines with both numbers, a
//! marker and the code, tinted where added or removed.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const file_icons = @import("file_icons.zig");
const kit = @import("view_kit.zig");
const control_behavior = @import("control_behavior.zig");
const panels = @import("app_panels.zig");
const diff = @import("diff.zig");
const turn_review = @import("turn_review.zig");
const highlight = @import("highlight.zig");
const host_view = @import("view_host.zig");
const tip = @import("view_tooltip.zig");
const menu_surface = @import("menu_surface.zig");
const App = @import("app.zig").App;

const comment_card_h: f32 = 48;
const comment_draft_h: f32 = 84;

pub fn diffs(c: *ui.Context, a: *App, k: theme.Colors) void {
    toolbar(c, a, k);
    const p = &a.panels;
    p.diffs_frame = c.frame;
    if (p.saved_turn) |*saved| return earlierTurn(c, a, k, saved);
    if (p.diff_error) |e| return centered(c, k, panels.friendlyDiffError(e));
    const d = p.diff orelse {
        if (p.diff_loading) return centered(c, k, "Preparing diff…");
        if (a.selected) |sel| if (a.findChat(sel)) |ch| if (ch.source_unavailable) {
            return centered(c, k, panels.not_git_notice);
        };
        return centered(c, k, "No diff yet");
    };
    const panel_w = if (a.view.chrome.host_width > 0) a.view.chrome.host_width else host_view.width;
    summary(c, a, k, d, panel_w);
    if (panels.totalDiffHunks(a) > 0 or p.diff_comments.items.len > 0) reviewBar(c, a, k);
    if (d.files.len == 0) return centered(c, k, switch (p.scope) {
        .workingTree => "No uncommitted changes",
        .branch => c.print("No changes vs {s}", .{p.base_ref}),
        .turn => "No changes this turn",
    });
    {
        const viewport = ui.div(c).column().wFull().grow().h(0).clip();
        defer viewport.end();
        const scroll_at = c.nodes.items.len;
        ui.key(c, "diffs-scroll");
        ui.scroll(c, .{ .grow = 1, .width = .fill });
        const scroll_id = c.node(@intCast(scroll_at)).id;
        var scroll_y = c.scroll.get(scroll_id) orelse 0;
        const view_h: f32 = if (c.rects.get(scroll_id)) |sr| (if (sr.h > 0) sr.h else c.size.h) else c.size.h;
        if (p.diff_scroll_to_selected) {
            p.diff_scroll_to_selected = false;
            if (selectedHunkOffset(p, d, panel_w, c)) |target_y| {
                if (target_y < scroll_y + 38 or target_y + 28 > scroll_y + view_h) {
                    scroll_y = @max(0, target_y - 44);
                    c.scroll.put(c.gpa, scroll_id, scroll_y) catch {};
                }
            }
        }
        const win_top = scroll_y - 300;
        const win_bot = scroll_y + view_h + 300;
        var sticky_file: ?*const diff.File = null;
        var sticky_ix: usize = 0;
        var block_top: f32 = 0;
        var offscreen_h: f32 = 0;
        for (d.files, 0..) |*f, i| {
            const sep_h: f32 = if (i > 0) 1 else 0;
            const folded = a.panels.folded.contains(f.path);
            const est_h = fileBlockHeight(p, f, folded, panel_w, c);
            const block_bot = block_top + sep_h + est_h;
            if (!folded and scroll_y > block_top + sep_h + 2 and scroll_y < block_bot - 38) {
                sticky_file = f;
                sticky_ix = i;
            }
            const in_view = block_bot >= win_top and block_top <= win_bot;
            block_top = block_bot;
            if (!in_view) {
                offscreen_h += sep_h + est_h;
                continue;
            }
            if (offscreen_h > 0) {
                _ = c.leaf(.{ .width = .fill, .height = .{ .px = offscreen_h } }, .none, null);
                offscreen_h = 0;
            }
            ui.key(c, c.print("df-{s}", .{f.path}));
            fileBlock(c, a, k, f, i, i == 0, panel_w);
        }
        if (offscreen_h > 0) {
            _ = c.leaf(.{ .width = .fill, .height = .{ .px = offscreen_h } }, .none, null);
        }
        ui.end(c);
        if (sticky_file) |sf| {
            ui.key(c, "diffs-sticky-header");
            const pin = ui.div(c).absolute().offset(0, 0).wFull().layer(1).column();
            defer pin.end();
            fileHeader(c, a, k, sf, sticky_ix, false, panel_w, true);
        }
    }
    if (p.scope == .workingTree and !d.truncated) reviewFooter(c, a, k);
}

/// A key pressed while Changes is open, for `keyOwner`.
pub const KeyPress = struct {
    /// As `ui.Shortcut` has it: a letter in lower case.
    key: u21,
    shift: bool = false,
    /// Command, Control or Option is held.
    command: bool = false,
    /// A text field has the keyboard.
    text_field: bool = false,
    /// A button or another control that isn't text has it.
    control: bool = false,
    /// Changes is on screen with no page, menu or dialog over it.
    changes_shown: bool = true,
    message_box_shown: bool = true,
    /// The message box already holds words, a file or a quote.
    message_started: bool = false,
};

/// Who a key belongs to; `as_before` is whoever had it without this rule.
pub const KeyOwner = enum { review, message_box, as_before };

/// The rule written down in docs/test-plans/changes-review-notes.md
/// ("Who gets a key"): the review's own letters are its until a message has
/// been started, and anything else that types starts or goes on with one.
pub fn keyOwner(press: KeyPress) KeyOwner {
    if (!press.changes_shown or press.text_field or press.command) return .as_before;
    const goes_on = press.message_started and press.message_box_shown;
    if (!press.shift and !goes_on) switch (press.key) {
        'n', 'p', 'r', '[', ']' => return .review,
        else => {},
    };
    // Return, Tab, Escape and Backspace, then the arrows and function keys.
    const types = press.key >= ' ' and press.key != ui.Shortcut.backspace and (press.key < 0xF700 or press.key > 0xF8FF);
    if (!types or !press.message_box_shown) return .as_before;
    // Space presses the button that has the keyboard.
    if (press.key == ' ' and press.control) return .as_before;
    return .message_box;
}

/// Changes is on screen with no page, menu or dialog over it.
fn onScreen(c: *const ui.Context, a: *const App) bool {
    const view = @import("view.zig");
    if (a.panels.diffs_frame + 1 < c.frame or a.view.settings_open or a.view.close_choice or a.view.menus.open != null) return false;
    return !view.menuKeepsKeys(a) and !view.popupOpen(a);
}

/// The message box holds something a letter could go on with.
fn messageStarted(a: *const App) bool {
    return a.composer.text().len > 0 or @import("app_attachments.zig").count(a) > 0 or @import("app_quotes.zig").count(a) > 0;
}

/// A press in Changes that left the keyboard with no one: it stays so, for
/// `keys` to share out, rather than going back to the message box at once.
pub fn holdsKeys(c: *const ui.Context, a: *const App) bool {
    return a.panels.pressed and onScreen(c, a);
}

pub fn keys(c: *ui.Context, a: *App) bool {
    const p = &a.panels;
    if (!p.host_open) return false;
    if (p.revert_target != null or p.discard_confirm) {
        if (!c.shortcut(.{ .key = ui.Shortcut.escape })) return false;
        panels.cancelRevert(a);
        c.focus = 0;
        p.keys_held = true;
        c.changed = true;
        return true;
    }
    const pressed = c.input.shortcut orelse return false;
    const shown = onScreen(c, a);
    const typing = c.focus != 0 and (c.focus_is_text or c.focus == a.actions.typing_in);
    // Escape in the message box is that box's: it doesn't throw away the
    // comment being written beside it.
    if (shown and p.saved_turn == null) if (p.comment_draft) |*draft| if (!typing or c.focus == draft.text.last_id) {
        if (c.shortcut(.{ .key = ui.Shortcut.escape })) {
            panels.cancelCommentDraft(a);
            c.focus = 0;
            p.keys_held = true;
            c.changed = true;
            return true;
        }
    };
    if (c.focus != 0) p.keys_held = false;
    const box_shown = a.view.composer_id != 0 and a.view.composer_frame + 1 >= c.frame and !a.view.write_open;
    var owner = keyOwner(.{
        .key = pressed.key,
        .shift = pressed.shift,
        .command = pressed.cmd or pressed.ctrl or pressed.alt,
        .text_field = typing,
        .control = c.focus != 0 and !typing,
        .changes_shown = shown,
        .message_box_shown = box_shown,
        .message_started = messageStarted(a),
    });
    const files: []const diff.File = if (p.diff_error != null) &.{} else if (p.diff) |d| d.files else &.{};
    // With nothing to review, its letters are only letters.
    if (owner == .review and files.len == 0) owner = if (box_shown) .message_box else .as_before;
    // The press took the keyboard from the message box, so what isn't the
    // review's (Return, Paste) is still the box's.
    const window_key = pressed.key == ui.Shortcut.tab or pressed.key == ui.Shortcut.escape;
    if (owner == .as_before and p.keys_held and shown and box_shown and !window_key) owner = .message_box;
    switch (owner) {
        .as_before => return false,
        .message_box => {
            // Not taken: the box gets this very key once it has the keyboard.
            p.keys_held = false;
            a.view.focus_composer = true;
            c.focus = a.view.composer_id;
            return false;
        },
        .review => {},
    }
    _ = c.shortcut(pressed);
    switch (pressed.key) {
        ']' => panels.stepDiffFile(a, 1),
        '[' => panels.stepDiffFile(a, -1),
        'n' => panels.stepDiffHunk(a, 1),
        'p' => panels.stepDiffHunk(a, -1),
        else => panels.toggleReviewed(a, files[@min(p.selected_diff_file, files.len - 1)]),
    }
    return true;
}

/// A button of Changes. Clicked, it leaves the keyboard for `keys` to share
/// out: Return is the message box's, not another press of the button.
fn pressButton(c: *ui.Context, d: ui.Div, k: theme.Colors, label: []const u8, selected: bool) bool {
    const hit = control_behavior.activate(c, d, k, label, true, selected);
    if (hit and c.input.released) c.focus = 0;
    return hit;
}

/// Throwing every uncommitted change away, by the one name it has.
const discard_all = "Discard all changes";

/// Under a working-tree diff. It asks first, as the toolbar's bin does.
/// Nothing here claims to keep the changes: they are on disk already.
fn reviewFooter(c: *ui.Context, a: *App, k: theme.Colors) void {
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
    ui.key(c, "changes-review");
    const bar = ui.div(c).row().wFull().px(8).py(4).itemsCenter().justifyEnd();
    defer bar.end();
    const discard = ui.div(c).row().h(32).px(12).itemsCenter().rounded(8).hover(k.ink(0.06)).control();
    defer discard.end();
    if (pressButton(c, discard, k, discard_all, false)) panels.requestRevertAll(a);
    ui.text(c, discard_all, .{ .size = 13, .color = if (discard.hovered()) k.text else k.muted });
}

fn toolbar(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.panels;
    const bar = ui.div(c).row().wFull().h(38).px(8).gap(4).itemsCenter().bg(k.ink(0.015));
    defer bar.end();
    {
        const dd = ui.div(c).row().h(32).itemsCenter().rounded(6).control();
        defer dd.end();
        const scope = if (p.saved_turn != null) "Earlier turn" else p.scope.label();
        if (pressButton(c, dd, k, scope, p.scope_menu)) p.scope_menu = !p.scope_menu;
        if (c.rects.get(c.node(dd.index).id)) |r| p.scope_anchor = r;
        const face = ui.div(c).row().h(24).px(8).gap(6).itemsCenter().rounded(6).bg(k.wash(if (p.scope_menu or dd.hovered()) 0.14 else 0.05));
        defer face.end();
        ui.text(c, scope, .{ .size = 12, .color = k.text });
        icons.icon(c, .@"alt-arrow-down", 12, k.muted, 0);
    }
    if (p.saved_turn != null) {
        if (a.view.chrome.host_width >= 250) ui.text(c, "Read only", .{ .size = 11.5, .color = k.muted });
    } else if (p.scope == .branch) {
        ui.text(c, "HEAD", .{ .size = 11.5, .mono = true, .color = k.muted });
        icons.icon(c, .@"arrow-right", 12, k.faint, 0);
        ui.text(c, p.base_ref, .{ .size = 11.5, .mono = true, .color = k.text });
    }
    ui.spacer(c);
    const clean = if (p.diff) |d| d.files.len == 0 or d.truncated else true;
    // The footer's button, as an icon: the same name.
    if (p.saved_turn == null and p.scope == .workingTree and kit.iconButton(c, k, .@"trash-bin-minimalistic", .{ .icon = 14, .disabled = clean, .tip = .{ .text = discard_all } }))
        panels.requestRevertAll(a);
    if (kit.iconButton(c, k, .@"fold-vertical", .{ .icon = 14, .tip = .{ .text = if (anyOpen(a)) "Collapse all files" else "Expand all files" } })) foldAll(a);
}

/// Whether any file of the diff is unfolded: the fold button collapses
/// them all, else expands them all.
fn anyOpen(a: *const App) bool {
    if (a.panels.saved_turn) |saved| {
        for (saved.edits) |edit| if (!edit.folded) return true;
        return false;
    }
    const d = a.panels.diff orelse return false;
    for (d.files) |f| if (!a.panels.folded.contains(f.path)) return true;
    return false;
}

fn foldAll(a: *App) void {
    if (a.panels.saved_turn) |saved| {
        const fold = anyOpen(a);
        for (saved.edits) |*edit| edit.folded = fold;
        return a.redraw();
    }
    const d = a.panels.diff orelse return;
    const any_open = anyOpen(a);
    for (d.files) |f| {
        if (a.panels.folded.contains(f.path) != any_open) panels.toggleFold(a, f.path);
    }
}

/// A saved edit has no checkout operations, comment anchors or review
/// marks. Reuse the transcript's read-only diff with the panel's gutters.
fn earlierTurn(c: *ui.Context, a: *App, k: theme.Colors, saved: *turn_review.Snapshot) void {
    if (!saved.belongsTo(a.selected) or saved.edits.len == 0) return centered(c, k, "Diff unavailable");
    const panel_w = if (a.view.chrome.host_width > 0) a.view.chrome.host_width else host_view.width;
    if (saved.prompt.len > 0) {
        const prompt = ui.div(c).row().wFull().h(34).px(12).itemsCenter().clip();
        defer prompt.end();
        kit.ellipsisText(c, saved.prompt, .{ .size = 12, .weight = .medium, .color = k.text }, panel_w - 24);
    }
    ui.key(c, c.print("turn-edits-{s}-{s}", .{ saved.chat_id orelse "", saved.entry_id }));
    ui.scroll(c, .{ .grow = 1, .width = .fill });
    defer ui.end(c);
    var pending: usize = 0;
    for (saved.edits, 0..) |*edit, i| {
        ui.key(c, c.print("edit-{d}", .{i}));
        const block = ui.div(c).column().wFull();
        defer block.end();
        const f = &edit.file;
        {
            const row = ui.div(c).row().wFull().h(38).px(12).gap(8).itemsCenter().bg(k.ink(0.025)).hover(k.ink(0.05)).control();
            defer row.end();
            const action = if (edit.folded) "Expand" else "Collapse";
            if (pressButton(c, row, k, c.print("{s} {s}", .{ action, f.path }), !edit.folded)) edit.folded = !edit.folded;
            icons.icon(c, if (edit.folded) .@"alt-arrow-right" else .@"alt-arrow-down", 13, k.muted, 0);
            file_icons.icon(c, f.path, false, k.dark, 14);
            const added = c.print("+{d}", .{edit.additions});
            const removed = c.print("−{d}", .{edit.deletions});
            const counts = countsFit(c, f, panel_w, laidOut(c, added, countStyle(k.diff_add)) + 8 + laidOut(c, removed, countStyle(k.diff_del)));
            if (fileName(c, k, f, panel_w)) |whole| _ = tip.on(row, k, .{ .text = whole });
            if (counts and (edit.additions > 0 or edit.deletions > 0)) {
                ui.key(c, counts_key);
                const pair = ui.div(c).row().gap(8).itemsCenter();
                defer pair.end();
                ui.text(c, added, countStyle(k.diff_add));
                ui.text(c, removed, countStyle(k.diff_del));
            }
        }
        if (edit.folded) continue;
        // Bound concurrent sidecar reads even if many files were edited.
        if (edit.state != .queued or pending < 4) edit.resolve(a, saved.arena.allocator());
        if (edit.state == .pending) pending += 1;
        switch (edit.state) {
            .summary => editNotice(c, k, "Diff unavailable. This turn kept only the file summary."),
            .invalid => editNotice(c, k, "Diff unavailable. The saved edit couldn’t be verified for this file."),
            .queued, .pending => editNotice(c, k, "Loading saved edit…"),
            .failed => {
                editNotice(c, k, "Diff unavailable. Couldn’t load the saved edit.");
                const retry = ui.div(c).row().h(32).px(12).itemsCenter().rounded(6).hover(k.ink(0.05)).control();
                defer retry.end();
                if (pressButton(c, retry, k, c.print("Retry loading {s}", .{f.path}), false)) edit.state = .queued;
                ui.text(c, "Retry", .{ .size = 12, .color = k.accent });
            },
            .ready => {},
        }
        if (edit.state != .ready) continue;
        if (f.added) notice(c, k, "New file");
        if (f.hunks.len == 0) notice(c, k, "No line changes");
        scrollBody(c, null, k, f, i, panel_w);
        if (edit.truncated) editNotice(c, k, c.print("Showing the first {d} lines of this edit.", .{@import("tool_diff.zig").max_lines}));
    }
}

fn editNotice(c: *ui.Context, k: theme.Colors, text: []const u8) void {
    const box = ui.div(c).column().wFull().px(12).py(8);
    defer box.end();
    ui.text(c, text, kit.style(c, 12, 17, .{ .color = k.muted, .wrap = true }));
}

/// What changed and how much of it is reviewed. In a narrow panel the line
/// counts go first, which each file says on its own header, then the reviewed
/// count, then the title's end. In a split, with no room left for the title,
/// the warning's second word goes, and last the button.
fn summary(c: *ui.Context, a: *App, k: theme.Colors, d: panels.Diff, panel_w: f32) void {
    const p = &a.panels;
    const gap: f32 = 8;
    const strip = ui.div(c).row().wFull().h(38).px(16).gap(gap).itemsCenter();
    defer strip.end();
    const n = d.files.len;
    const s = if (n == 1) "" else "s";
    const title = switch (p.scope) {
        .workingTree => c.print("{d} Uncommitted change{s}", .{ n, s }),
        .branch => c.print("{d} Changed file{s} vs {s}", .{ n, s, p.base_ref }),
        .turn => c.print("{d} Changed file{s} this turn", .{ n, s }),
    };
    const title_st: ui.TextStyle = .{ .size = 12, .color = k.muted };
    const added = c.print("+{d}", .{d.additions});
    const removed = c.print("−{d}", .{d.deletions});
    const added_st = theme.roleStyle(.numeric, .{ .size = 11, .color = k.diff_add });
    const removed_st = theme.roleStyle(.numeric, .{ .size = 11, .color = k.diff_del });
    const rev = panels.reviewedCount(p, d.files);
    const reviewed = if (n > 0) c.print("{d}/{d} reviewed", .{ rev, n }) else "";
    const reviewed_st: ui.TextStyle = .{ .size = 11, .tabular = true, .color = if (rev == n) k.success else k.muted };
    var next = if (n > 0) panels.nextUnreviewedFile(p, d.files) else null;
    const next_st: ui.TextStyle = .{ .size = 11, .weight = .medium, .color = k.text.alpha(0.9) };
    const partial_st: ui.TextStyle = .{ .size = 10, .color = k.warning.alpha(0.75) };

    // The title's, past the padding, the gap before the spacer, the button
    // and the warning.
    var room = panel_w - 32 - gap;
    const next_w = gap + c.text.width("Next unreviewed", next_st) + 16;
    if (next != null) room -= next_w;
    var partial: []const u8 = "Partial snapshot";
    if (d.truncated) {
        if (room < gap + c.text.width(partial, partial_st) + 12) partial = "Partial";
        room -= gap + c.text.width(partial, partial_st) + 12;
    }
    // Without a title there are two gaps fewer, and the end's padding to use.
    if (next != null and room < -2 * gap - 16) {
        next = null;
        room += next_w;
    }
    const title_w = c.text.width(title, title_st);
    const reviewed_w = if (reviewed.len > 0) gap + c.text.width(reviewed, reviewed_st) else 0;
    const counts_w = 2 * gap + c.text.width(added, added_st) + c.text.width(removed, removed_st);
    const show_reviewed = reviewed.len > 0 and title_w + reviewed_w <= room;
    const show_counts = title_w + reviewed_w + counts_w <= room;
    kit.fadeText(c, title, title_st, if (title_w <= room) title_w else @max(0, room));
    if (show_counts) {
        ui.text(c, added, added_st);
        ui.text(c, removed, removed_st);
    }
    if (show_reviewed) ui.text(c, reviewed, reviewed_st);
    if (room > 0) ui.spacer(c);
    if (next) |next_ix| {
        ui.key(c, "diff-next-unreviewed");
        const next_btn = ui.div(c).row().h(32).itemsCenter().rounded(6).control();
        defer next_btn.end();
        if (pressButton(c, next_btn, k, "Next unreviewed", false)) panels.goToDiffFile(a, next_ix);
        const pill = ui.div(c).row().px(8).py(3).rounded(6).bg(if (next_btn.hovered()) k.selected else k.ink(if (k.dark) 0.08 else 0.05));
        defer pill.end();
        ui.text(c, "Next unreviewed", next_st);
    }
    if (d.truncated) {
        const chip = ui.div(c).row().px(6).py(2).rounded(4).bg(k.warning.alpha(0.08));
        defer chip.end();
        if (partial.len < "Partial snapshot".len) _ = tip.on(chip, k, .{ .text = "Partial snapshot" });
        ui.text(c, partial, partial_st);
    }
}

fn reviewBar(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.panels;
    const total = panels.totalDiffHunks(a);
    const cur = panels.hunkGlobalIndex(a);
    const bar = ui.div(c).row().wFull().h(32).px(16).gap(6).itemsCenter().bg(k.ink(0.015));
    defer bar.end();
    if (total > 0) {
        ui.key(c, "diff-prev-hunk");
        const prev = ui.div(c).row().w(22).h(22).center().rounded(5).bg(k.ink(if (k.dark) 0.08 else 0.05)).hover(k.selected).control();
        if (pressButton(c, prev, k, "Previous hunk", false)) panels.stepDiffHunk(a, -1);
        ui.text(c, "‹", .{ .size = 12, .color = k.muted });
        prev.end();

        ui.text(c, c.print("Hunk {d}/{d}", .{ cur, total }), .{ .size = 11, .tabular = true, .color = k.muted });

        ui.key(c, "diff-next-hunk");
        const next = ui.div(c).row().w(22).h(22).center().rounded(5).bg(k.ink(if (k.dark) 0.08 else 0.05)).hover(k.selected).control();
        if (pressButton(c, next, k, "Next hunk", false)) panels.stepDiffHunk(a, 1);
        ui.text(c, "›", .{ .size = 12, .color = k.muted });
        next.end();
    }
    ui.spacer(c);
    const count = p.diff_comments.items.len;
    if (count > 0) {
        const s = if (count == 1) "" else "s";
        // They go into the message box: nothing is sent until the message is.
        const label = c.print("Add {d} comment{s} to chat", .{ count, s });
        // While a comment is being written, its Save is the filled button.
        const filled = p.comment_draft == null;
        ui.key(c, "diff-add-comments");
        const add = ui.div(c).row().h(32).itemsCenter().rounded(6).control();
        defer add.end();
        if (control_behavior.activate(c, add, k, label, true, false)) panels.sendInlineCommentsToComposer(a);
        const hot = add.hovered();
        const fill = if (filled) (if (hot) k.accent.mix(k.text, 0.14) else k.accent) else if (hot) k.selected else k.ink(if (k.dark) 0.08 else 0.05);
        const pill = ui.div(c).row().h(22).px(9).itemsCenter().rounded(6).bg(fill);
        defer pill.end();
        ui.text(c, label, .{ .size = 11, .weight = .medium, .color = if (filled) k.onColor(k.accent) else k.text.alpha(0.9) });
    }
}

fn fileHeader(c: *ui.Context, a: *App, k: theme.Colors, f: *const diff.File, file_ix: usize, folded: bool, panel_w: f32, sticky: bool) void {
    const p = &a.panels;
    const file_count = if (p.diff) |d| d.files.len else 0;
    const truncated = if (p.diff) |d| d.truncated else false;
    const can_revert = !sticky and p.scope == .workingTree and !truncated;
    const is_selected = !sticky and file_count > 0 and file_ix == @min(p.selected_diff_file, file_count - 1);
    const surface = if (sticky) k.composer else if (is_selected) k.selected else k.ink(0.025);
    // Keyed: files above it come and go as they scroll.
    ui.key(c, c.print("file-header-{s}", .{f.path}));
    const wrap = ui.div(c).column().wFull();
    defer wrap.end();
    {
        var h = ui.div(c).row().wFull().h(38).px(12).gap(8).itemsCenter().bg(surface).hover(k.ink(0.05)).control();
        if (sticky) h = h.rounded(6);
        defer h.end();
        if (is_selected) {
            _ = c.leaf(.{ .width = .{ .px = 2 }, .height = .{ .px = 20 }, .radius = 1, .background = k.accent }, .none, null);
        }
        icons.icon(c, if (folded) .@"alt-arrow-right" else .@"alt-arrow-down", 13, k.muted.alpha(0.7), 0);
        file_icons.icon(c, f.path, false, k.dark, 14);
        const added = c.print("+{d}", .{f.additions});
        const removed = c.print("−{d}", .{f.deletions});
        const counts = countsFit(c, f, panel_w, laidOut(c, added, countStyle(k.diff_add)) + 8 + laidOut(c, removed, countStyle(k.diff_del)));
        if (fileName(c, k, f, panel_w)) |whole| _ = tip.on(h, k, .{ .text = whole });
        var pill_clicked = false;
        if (can_revert) {
            ui.key(c, "diff-revert-file");
            const rv_file = ui.div(c).row().px(6).py(2).rounded(5).bg(k.ink(if (k.dark) 0.07 else 0.045)).hover(k.danger.alpha(0.16)).control();
            defer rv_file.end();
            ui.text(c, "Revert", .{ .size = 10.5, .color = if (rv_file.hovered()) k.danger else k.muted });
            if (control_behavior.activate(c, rv_file, k, c.print("Revert {s}", .{f.path}), true, false)) {
                pill_clicked = true;
                p.selected_diff_file = file_ix;
                panels.requestRevertFile(a, f.path);
            }
        }
        {
            ui.key(c, "diff-comment-file");
            const cm = ui.div(c).row().px(6).py(2).rounded(5).bg(k.ink(if (k.dark) 0.07 else 0.045)).hover(k.selected).control();
            defer cm.end();
            ui.text(c, "Comment", .{ .size = 10.5, .color = k.muted });
            if (cm.clicked()) {
                pill_clicked = true;
                p.selected_diff_file = file_ix;
                panels.commentOnDiffFile(a, f.*);
            }
        }
        {
            const reviewed = panels.isReviewed(p, f.*);
            ui.key(c, "diff-reviewed-file");
            const rv = ui.div(c).row().h(32).itemsCenter().rounded(5).control();
            defer rv.end();
            const ticked = pressButton(c, rv, k, c.print("{s} {s}", .{ if (reviewed) "Reviewed" else "Mark reviewed", f.path }), reviewed);
            {
                const words: ui.TextStyle = .{ .size = 10.5, .color = if (reviewed) k.success else k.muted };
                // As wide as the longer of its two names: a tick moves nothing.
                const w = @ceil(@max(c.text.width("Mark reviewed", words), c.text.width("✓ Reviewed", words))) + 14;
                const rest = if (reviewed) k.success.alpha(0.18) else k.ink(if (k.dark) 0.07 else 0.045);
                const pill = ui.div(c).row().w(w).py(2).center().rounded(5).bg(if (rv.hovered()) k.selected else rest);
                defer pill.end();
                ui.text(c, if (reviewed) "✓ Reviewed" else "Mark reviewed", words);
            }
            if (ticked) {
                pill_clicked = true;
                p.selected_diff_file = file_ix;
                panels.toggleReviewed(a, f.*);
            }
        }
        if (counts) {
            ui.key(c, counts_key);
            const pair = ui.div(c).row().gap(8).itemsCenter();
            defer pair.end();
            ui.text(c, added, countStyle(k.diff_add));
            ui.text(c, removed, countStyle(k.diff_del));
        }
        if (!pill_clicked and h.clicked()) {
            p.selected_diff_file = file_ix;
            panels.toggleFold(a, f.path);
        }
    }
    if (sticky) _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
}

const name_key = "diff-file-name";
const counts_key = "diff-file-counts";

fn countStyle(color: ui.Color) ui.TextStyle {
    return theme.roleStyle(.numeric, .{ .size = 11, .color = color });
}

/// How wide a layout makes `text` at the most: it rounds up.
fn laidOut(c: *ui.Context, text: []const u8, st: ui.TextStyle) f32 {
    return @ceil(c.text.width(text, st));
}

/// Whether a file's counts, `w` wide, leave its own name whole: they give
/// way to it. By the room the two had between them in the last layout.
fn countsFit(c: *ui.Context, f: *const diff.File, panel_w: f32, w: f32) bool {
    const name = c.rects.get(c.peekId(name_key));
    const counts = c.rects.get(c.peekId(counts_key));
    const room = if (name) |r| r.w + (if (counts) |x| x.w + 8 else 0) - w - 8 else panel_w - 330;
    const own = if (std.mem.lastIndexOfScalar(u8, f.path, '/')) |i| c.print("…{s}", .{f.path[i..]}) else f.path;
    const bin = if (f.binary) laidOut(c, "BIN", .{ .size = 10 }) + 8 else 0;
    return c.text.width(own, .{ .size = 12, .mono = true }) + bin <= room;
}

/// A file's name in all the room its buttons leave. One too long loses its
/// folders before its own name; the whole path is returned, for a tooltip.
fn fileName(c: *ui.Context, k: theme.Colors, f: *const diff.File, panel_w: f32) ?[]const u8 {
    ui.key(c, name_key);
    const cell = ui.div(c).row().grow().w(0).gap(8).itemsCenter().clip();
    defer cell.end();
    const st: ui.TextStyle = .{ .size = 12, .mono = true, .color = k.text.alpha(0.85) };
    const bin: ui.TextStyle = .{ .size = 10, .color = k.faint };
    const last = c.rects.get(cell.id());
    if (last == null) c.animationFrame();
    const room = (if (last) |r| r.w else @max(48, panel_w - 330)) - if (f.binary) laidOut(c, "BIN", bin) + 8 else 0;
    const buf = c.alloc().alloc(u8, f.path.len + 3) catch return null;
    const shown = @import("github_display.zig").middleTruncate(buf, f.path, room, @import("view_git_workflow.zig").Measure{ .c = c, .st = st });
    ui.text(c, shown, st);
    if (f.binary) ui.text(c, "BIN", bin);
    return if (shown.ptr == f.path.ptr) null else f.path;
}

fn fileContentWidth(c: *ui.Context, f: *const diff.File, panel_w: f32) f32 {
    var widest: u32 = 1;
    var code_width: f32 = 0;
    var header_width: f32 = 0;
    for (f.hunks) |h| {
        header_width = @max(header_width, c.text.width(h.header, .{ .size = 11, .mono = true }) + 24);
        for (h.lines) |l| {
            widest = @max(widest, l.old orelse 0, l.new orelse 0);
            code_width = @max(code_width, c.text.width(l.text, .{ .size = 12, .mono = true }));
        }
    }
    const digits: f32 = @floatFromInt(std.fmt.count("{d}", .{widest}));
    const gutter = @max(36, digits * 6.6 + 14);
    return @max(panel_w, @max(header_width, code_width + 2 * gutter + 3 + 28 + 12 + 16));
}

fn commentExtraHeightForHunk(p: *const panels.Panels, f: *const diff.File, hunk_ix: usize) f32 {
    if (hunk_ix >= f.hunks.len) return 0;
    const line_len = f.hunks[hunk_ix].lines.len;
    var extra: f32 = 0;
    for (p.diff_comments.items) |cm| {
        if (!std.mem.eql(u8, cm.path, f.path) or cm.hunk_ix != hunk_ix) continue;
        if (cm.line_ix) |lx| if (lx >= line_len) continue;
        extra += comment_card_h;
    }
    if (p.comment_draft) |draft| {
        if (std.mem.eql(u8, draft.path, f.path) and draft.hunk_ix == hunk_ix) {
            if (draft.line_ix == null or draft.line_ix.? < line_len) {
                extra += comment_draft_h;
            }
        }
    }
    return extra;
}

fn fileNoticeHeight(f: *const diff.File) f32 {
    var h: f32 = 0;
    if (f.added) h += 24;
    if (f.deleted) h += 24;
    if (f.old_path != null) h += 24;
    if (f.mode != null) h += 24;
    if (f.binary) h += 24;
    return h;
}

fn fileBlockHeight(p: *const panels.Panels, f: *const diff.File, folded: bool, panel_w: f32, c: *ui.Context) f32 {
    var h: f32 = 38;
    if (folded) return h;
    h += fileNoticeHeight(f);
    h += @import("view_diff_image.zig").estimatedHeight(f);
    for (f.hunks, 0..) |hunk, hi| {
        h += 28 + @as(f32, @floatFromInt(hunk.lines.len)) * 21 + commentExtraHeightForHunk(p, f, hi);
    }
    if (fileContentWidth(c, f, panel_w) > panel_w + 0.5) h += 8;
    return h;
}

fn selectedHunkOffset(p: *const panels.Panels, d: panels.Diff, panel_w: f32, c: *ui.Context) ?f32 {
    if (d.files.len == 0) return null;
    const sel_f = @min(p.selected_diff_file, d.files.len - 1);
    var y: f32 = 0;
    for (d.files[0..sel_f], 0..) |*f, i| {
        const sep_h: f32 = if (i > 0) 1 else 0;
        const folded = p.folded.contains(f.path);
        y += sep_h + fileBlockHeight(p, f, folded, panel_w, c);
    }
    if (sel_f > 0) y += 1;
    const tf = &d.files[sel_f];
    y += 38;
    if (p.folded.contains(tf.path) or tf.hunks.len == 0) return y;
    y += fileNoticeHeight(tf);
    const sel_h = @min(p.selected_diff_hunk, tf.hunks.len - 1);
    for (tf.hunks[0..sel_h], 0..) |hunk, hi| {
        y += 28 + @as(f32, @floatFromInt(hunk.lines.len)) * 21 + commentExtraHeightForHunk(p, tf, hi);
    }
    return y;
}

fn fileBlock(c: *ui.Context, a: *App, k: theme.Colors, f: *const diff.File, file_ix: usize, first: bool, panel_w: f32) void {
    const folded = a.panels.folded.contains(f.path);
    if (!first) _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.wash(0.04) }, .none, null);
    fileHeader(c, a, k, f, file_ix, folded, panel_w, false);
    if (folded) return;
    if (f.added) notice(c, k, "New file");
    if (f.deleted) notice(c, k, "Deleted file");
    if (f.old_path) |old| notice(c, k, c.print("Renamed from {s}", .{old}));
    if (f.mode) |m| notice(c, k, c.print("Mode changed to {s}", .{m}));
    const drew_img = @import("view_diff_image.zig").draw(c, a, k, f, panel_w);
    if (f.binary and !drew_img) notice(c, k, "Binary file — contents not shown");
    scrollBody(c, a, k, f, file_ix, panel_w);
}

fn scrollBody(c: *ui.Context, a: ?*App, k: theme.Colors, f: *const diff.File, file_ix: usize, panel_w: f32) void {
    const content_w = fileContentWidth(c, f, panel_w);
    if (content_w > panel_w + 0.5) {
        // Its own key: files sharing one share their presses too.
        _ = c.open(.{ .direction = .column, .width = .fill, .scroll_x = true, .padding = .{ .bottom = 8 } }, c.print("diff-scroll-x-{s}", .{f.path}));
        defer c.end();
        const inner = ui.div(c).column().w(content_w);
        defer inner.end();
        bodyWithPane(c, a, k, f, file_ix, panel_w);
    } else {
        bodyWithPane(c, a, k, f, file_ix, panel_w);
    }
}

/// A file's hunks: each header, then its lines with both numbers, the
/// marker and the code (`render_file_body`). An opened edit in the
/// transcript draws its diff with this too.
pub fn body(c: *ui.Context, k: theme.Colors, f: *const diff.File) void {
    bodyWithPane(c, null, k, f, 0, 0);
}

fn bodyWithPane(c: *ui.Context, a_opt: ?*App, k: theme.Colors, f: *const diff.File, file_ix: usize, panel_w: f32) void {
    const lang = host_view.langOf(f.path);
    var widest: u32 = 1;
    for (f.hunks) |h| for (h.lines) |l| {
        widest = @max(widest, l.old orelse 0, l.new orelse 0);
    };
    const digits: f32 = @floatFromInt(std.fmt.count("{d}", .{widest}));
    const gutter = @max(36, digits * 6.6 + 14);
    for (f.hunks, 0..) |h, hunk_ix| {
        const is_selected = if (a_opt) |a| blk: {
            const p = &a.panels;
            const d = p.diff orelse break :blk false;
            if (d.files.len == 0) break :blk false;
            const sel_f = @min(p.selected_diff_file, d.files.len - 1);
            const hlen = d.files[sel_f].hunks.len;
            const sel_h = if (hlen == 0) 0 else @min(p.selected_diff_hunk, hlen - 1);
            break :blk file_ix == sel_f and hunk_ix == sel_h;
        } else false;

        ui.key(c, c.print("hunk-{d}-{d}", .{ file_ix, hunk_ix }));
        const hr_w_box = if (panel_w > 0) ui.div(c).row().w(panel_w) else ui.div(c).row().wFull();
        {
            defer hr_w_box.end();
            const bg = if (is_selected) k.accent.alpha(if (k.dark) 0.14 else 0.11) else k.accent.alpha(if (k.dark) 0.08 else 0.07);
            var hr = ui.div(c).row().wFull().h(28).px(12).gap(6).itemsCenter().bg(bg);
            if (a_opt != null) hr = hr.hover(k.ink(0.05)).control();
            defer hr.end();
            if (is_selected) {
                _ = c.leaf(.{ .width = .{ .px = 2 }, .height = .{ .px = 16 }, .radius = 1, .background = k.accent }, .none, null);
            }
            {
                const hdr = ui.div(c).row().grow().w(0).clip().itemsCenter();
                defer hdr.end();
                ui.text(c, h.header, .{ .size = 11, .mono = true, .color = if (is_selected) k.text.alpha(0.85) else k.faint });
            }
            var hunk_pill_clicked = false;
            if (a_opt) |a| {
                const p = &a.panels;
                if (is_selected or hr.hovered()) {
                    ui.key(c, "diff-hunk-comment");
                    const cm = ui.div(c).row().px(6).py(2).rounded(5).bg(k.ink(if (k.dark) 0.09 else 0.055)).hover(k.selected).control();
                    if (control_behavior.activate(c, cm, k, "Add hunk comment", true, false)) {
                        hunk_pill_clicked = true;
                        panels.openCommentDraft(a, f.path, hunk_ix, null, null);
                    }
                    ui.text(c, "+ Comment", .{ .size = 10.5, .color = if (cm.hovered()) k.text else k.muted });
                    cm.end();

                    const truncated = if (p.diff) |d| d.truncated else false;
                    if (p.scope == .workingTree and !truncated and !f.binary and !f.added and !f.deleted) {
                        ui.key(c, "diff-hunk-revert");
                        const rv = ui.div(c).row().px(6).py(2).rounded(5).bg(k.ink(if (k.dark) 0.09 else 0.055)).hover(k.danger.alpha(0.16)).control();
                        if (control_behavior.activate(c, rv, k, "Revert hunk", true, false)) {
                            hunk_pill_clicked = true;
                            p.selected_diff_file = file_ix;
                            p.selected_diff_hunk = hunk_ix;
                            panels.requestRevertHunk(a, f.*, hunk_ix);
                        }
                        ui.text(c, "Revert hunk", .{ .size = 10.5, .color = if (rv.hovered()) k.danger else k.muted });
                        rv.end();
                    }
                }
                if (!hunk_pill_clicked and hr.clicked()) {
                    p.selected_diff_file = file_ix;
                    p.selected_diff_hunk = hunk_ix;
                    a.redraw();
                }
            }
        }
        if (a_opt) |a| {
            renderAnchoredComments(c, a, k, f.path, hunk_ix, null, panel_w);
            renderAnchoredDraft(c, a, k, f.path, hunk_ix, null, panel_w);
        }
        var in_block: highlight.State = .{};
        for (h.lines, 0..) |l, line_ix| {
            lineWithAction(c, a_opt, k, f.path, hunk_ix, line_ix, l, gutter, lang, &in_block);
            if (a_opt) |a| {
                renderAnchoredComments(c, a, k, f.path, hunk_ix, line_ix, panel_w);
                renderAnchoredDraft(c, a, k, f.path, hunk_ix, line_ix, panel_w);
            }
        }
    }
}

fn lineWithAction(c: *ui.Context, a_opt: ?*App, k: theme.Colors, path: []const u8, hunk_ix: usize, line_ix: usize, l: diff.Line, gutter: f32, lang: []const u8, in_block: *highlight.State) void {
    const tint: ?ui.Color = switch (l.kind) {
        .add => k.diff_add,
        .del => k.diff_del,
        else => null,
    };
    var r = ui.div(c).row().wFull().h(21).itemsCenter();
    if (tint) |t| r = r.bg(t.alpha(0.055));
    defer r.end();
    _ = c.leaf(.{ .width = .{ .px = 3 }, .height = .{ .px = 21 }, .background = if (tint) |t| t.alpha(0.55) else null }, .none, null);
    const num = struct {
        fn n(cx: *ui.Context, w: f32, v: ?u32, color: ui.Color) void {
            const g = ui.div(cx).row().w(w).h(21).pr(8).justifyEnd().itemsCenter();
            defer g.end();
            if (v) |x| ui.text(cx, cx.print("{d}", .{x}), .{ .size = 11, .mono = true, .color = color });
        }
    }.n;
    const faint = k.faint.alpha(0.8);
    num(c, gutter, l.old, if (l.kind == .del) k.diff_del.alpha(0.9) else faint);
    num(c, gutter, l.new, if (l.kind == .add) k.diff_add.alpha(0.9) else faint);
    {
        var m = ui.div(c).row().w(28).h(21).center();
        if (a_opt != null and l.kind != .meta) m = m.control();
        defer m.end();
        if (a_opt) |a| if (l.kind != .meta and m.clicked()) {
            panels.openCommentDraft(a, path, hunk_ix, line_ix, l.new orelse l.old);
        };
        const show_add = a_opt != null and l.kind != .meta and r.hovered();
        if (show_add) {
            ui.text(c, "+", .{ .size = 12, .weight = .medium, .color = k.accent });
        } else {
            const mark, const mc = switch (l.kind) {
                .add => .{ "+", k.diff_add },
                .del => .{ "−", k.diff_del },
                .context => .{ "·", k.faint.alpha(0.5) },
                .meta => .{ "", k.faint },
            };
            ui.text(c, mark, .{ .size = 12, .mono = true, .color = mc });
        }
    }
    // One line each, cut at the pane's edge (wrapping is off by default).
    const code = ui.div(c).row().grow().w(0).h(21).pl(12).itemsCenter().clip();
    defer code.end();
    if (l.kind == .meta) return ui.text(c, l.text, .{ .size = 10.5, .italic = true, .color = k.faint });
    const pal = k.syntax;
    ui.richText(c, if (l.text.len == 0) " " else l.text, highlight.line(c.alloc(), l.text, lang, pal, in_block), kit.style(c, 12, 21, .{ .mono = true, .color = k.text }));
}

fn renderAnchoredComments(c: *ui.Context, a: *App, k: theme.Colors, path: []const u8, hunk_ix: usize, line_ix: ?usize, panel_w: f32) void {
    const p = &a.panels;
    var delete_id: ?u64 = null;
    for (p.diff_comments.items) |cm| {
        if (!std.mem.eql(u8, cm.path, path) or cm.hunk_ix != hunk_ix) continue;
        if ((cm.line_ix == null) != (line_ix == null)) continue;
        if (cm.line_ix) |cx| if (cx != line_ix.?) continue;

        ui.key(c, c.print("diff-cm-{d}", .{cm.id}));
        const wrap = if (panel_w > 0) ui.div(c).row().w(panel_w).h(comment_card_h).px(12).py(4) else ui.div(c).row().wFull().h(comment_card_h).px(12).py(4);
        defer wrap.end();
        const card = ui.div(c).row().wFull().h(comment_card_h - 8).px(10).gap(8).itemsCenter().bg(k.composer).border(k.border).borderW(1).rounded(8);
        defer card.end();
        if (cm.line_no) |ln| {
            const badge = ui.div(c).row().px(5).py(2).rounded(4).bg(k.accent.alpha(0.14));
            defer badge.end();
            ui.text(c, c.print("L{d}", .{ln}), .{ .size = 10.5, .mono = true, .color = k.accent });
        }
        {
            const msg = ui.div(c).row().grow().w(0).clip().itemsCenter();
            defer msg.end();
            kit.ellipsisText(c, cm.body, .{ .size = 12, .color = k.text }, @max(80, (if (panel_w > 0) panel_w else 360) - 110));
        }
        ui.key(c, "diff-cm-del");
        const rm = ui.div(c).row().w(22).h(22).center().rounded(5).hover(k.ink(0.08)).control();
        if (pressButton(c, rm, k, "Delete comment", false)) delete_id = cm.id;
        ui.text(c, "×", .{ .size = 12, .color = k.muted });
        rm.end();
    }
    if (delete_id) |id| panels.deleteDiffComment(a, id);
}

fn renderAnchoredDraft(c: *ui.Context, a: *App, k: theme.Colors, path: []const u8, hunk_ix: usize, line_ix: ?usize, panel_w: f32) void {
    const p = &a.panels;
    const draft = &(p.comment_draft orelse return);
    if (!std.mem.eql(u8, draft.path, path) or draft.hunk_ix != hunk_ix) return;
    if ((draft.line_ix == null) != (line_ix == null)) return;
    if (draft.line_ix) |dx| if (dx != line_ix.?) return;

    var action: enum { none, save, cancel } = .none;
    {
        ui.key(c, c.print("diff-comment-draft-{d}", .{draft.id}));
        const wrap = if (panel_w > 0) ui.div(c).row().w(panel_w).h(comment_draft_h).px(12).py(4) else ui.div(c).row().wFull().h(comment_draft_h).px(12).py(4);
        defer wrap.end();
        const card = ui.div(c).column().wFull().h(comment_draft_h - 8).p(8).gap(6).bg(k.composer).border(k.accent.alpha(0.35)).borderW(1).rounded(8);
        defer card.end();
        {
            const field_box = ui.div(c).row().wFull().h(30).px(8).itemsCenter().rounded(6).border(k.border).borderW(1).bg(k.ink(0.04));
            defer field_box.end();
            const at = c.nodes.items.len;
            const ph = if (draft.line_no) |ln| c.print("Comment on L{d}…", .{ln}) else "Comment on this hunk…";
            const r = ui.textField(c, &draft.text, .{ .placeholder = ph, .placeholder_color = k.faint, .width = .fill, .bare = true, .size = 12 });
            if (draft.needs_focus) {
                c.focus = c.node(@intCast(at)).id;
                c.changed = true;
                draft.needs_focus = false;
            }
            if (r.submitted) action = .save;
        }
        {
            const bar = ui.div(c).row().wFull().h(24).gap(6).itemsCenter();
            defer bar.end();
            if (draft.line_no) |ln| {
                ui.text(c, c.print("L{d}", .{ln}), .{ .size = 10.5, .mono = true, .color = k.muted });
            }
            ui.spacer(c);
            {
                ui.key(c, "diff-draft-cancel");
                const cancel_btn = ui.div(c).row().h(22).px(8).itemsCenter().rounded(5).hover(k.ink(0.06)).control();
                if (control_behavior.activate(c, cancel_btn, k, "Cancel", true, false)) action = .cancel;
                ui.text(c, "Cancel", .{ .size = 11.5, .color = k.muted });
                cancel_btn.end();
            }
            {
                ui.key(c, "diff-draft-save");
                const save_btn = ui.div(c).row().h(22).px(10).itemsCenter().rounded(5).bg(k.accent).hover(k.accent.mix(k.text, 0.14)).control();
                if (control_behavior.activate(c, save_btn, k, "Save", true, false)) action = .save;
                ui.text(c, "Save", .{ .size = 11.5, .weight = .medium, .color = k.onColor(k.accent) });
                save_btn.end();
            }
        }
    }
    switch (action) {
        .none => {},
        .save => {
            c.focus = 0;
            p.keys_held = true;
            c.changed = true;
            panels.saveCommentDraft(a);
        },
        .cancel => {
            c.focus = 0;
            p.keys_held = true;
            c.changed = true;
            panels.cancelCommentDraft(a);
        },
    }
}

fn notice(c: *ui.Context, k: theme.Colors, text: []const u8) void {
    const r = ui.div(c).row().wFull().h(24).px(16).itemsCenter();
    defer r.end();
    ui.text(c, text, .{ .size = 11, .color = k.faint });
}

fn centered(c: *ui.Context, k: theme.Colors, text: []const u8) void {
    const box = ui.div(c).column().wFull().grow().center();
    defer box.end();
    ui.text(c, text, .{ .size = 12, .color = k.muted });
}

/// The scope's menu and the discard question, over the window.
pub fn overlays(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.panels;
    if (p.scope_menu) if (p.scope_anchor) |r| {
        {
            const back = menu_surface.backdrop(c, 0, 4);
            defer back.end();
            if (back.clicked()) p.scope_menu = false;
        }
        const m = menu_surface.panel(c, k, .{ .x = r.x, .y = r.y + r.h + 4, .w = 180, .gap = 1 });
        defer m.end();
        a.view.popup.begin(.diff_scope);
        defer a.view.popup.end();
        for (std.enums.values(panels.Scope)) |s| {
            ui.key(c, @tagName(s));
            const row = ui.div(c).row().wFull().h(30).px(8).itemsCenter().rounded(menu_surface.inner_radius);
            defer row.end();
            const current = p.saved_turn == null and s == p.scope;
            if (a.view.popup.row(row, k.selected, current).picked) panels.setScope(a, s);
            ui.text(c, s.label(), .{ .size = 13, .color = k.text });
            if (current) @import("view_menu_kit.zig").check(c, k);
        }
    };
    const target: ?panels.RevertTarget = p.revert_target orelse if (p.discard_confirm) .all else null;
    if (target) |rt| {
        var action: enum { none, cancel, confirm } = .none;
        {
            const scrim = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(6).bg(.{ .a = 0.35 });
            defer scrim.end();
            if (scrim.clicked()) action = .cancel;
        }
        const w: f32 = 360;
        const title, const desc, const confirm_label = switch (rt) {
            .all => .{
                "Discard working tree changes?",
                "Discard all uncommitted changes in this working tree? This can’t be undone.",
                "Discard changes",
            },
            .file => |path| .{
                c.print("Revert {s}?", .{path}),
                "Discard all uncommitted changes to this file? This can’t be undone.",
                "Discard file",
            },
            .hunk => |h| .{
                c.print("Revert hunk in {s}?", .{h.path}),
                c.print("Revert {s} back to HEAD? This can’t be undone.", .{h.header}),
                "Discard hunk",
            },
        };
        {
            const d = kit.shadowLg(ui.div(c).fixed().offset((c.size.w - w) / 2, c.size.h * 0.32).w(w).layer(7).column().p(20).gap(8)
                .bg(k.composer).border(k.wash(0.10)).borderW(1).rounded(16));
            defer d.end();
            ui.text(c, title, .{ .size = 15, .weight = .semibold, .color = k.text });
            ui.text(c, desc, kit.style(c, 13, 19, .{ .wrap = true, .color = k.muted }));
            const foot = ui.div(c).row().wFull().pt(8).gap(8).justifyEnd();
            defer foot.end();
            ui.key(c, "diff-revert-cancel");
            const cancel_btn = ui.div(c).row().px(12).py(6).rounded(8).hover(k.ink(0.06)).control();
            if (control_behavior.activate(c, cancel_btn, k, "Cancel", true, false)) action = .cancel;
            ui.text(c, "Cancel", .{ .size = 13, .color = k.muted });
            cancel_btn.end();

            ui.key(c, "diff-revert-confirm");
            const danger = ui.div(c).row().px(12).py(6).rounded(8).bg(k.danger).hover(k.danger.mix(k.text, 0.14)).control();
            if (control_behavior.activate(c, danger, k, confirm_label, true, false)) action = .confirm;
            ui.text(c, confirm_label, .{ .size = 13, .weight = .medium, .color = k.onColor(k.danger) });
            danger.end();
        }
        switch (action) {
            .none => {},
            .cancel => panels.cancelRevert(a),
            .confirm => panels.confirmRevert(a),
        }
    }
}

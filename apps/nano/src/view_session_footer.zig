//! The footer under an open chat's composer (composer.rs `composer-footer`):
//! the model chip at its leading edge, then (pickers.rs `render_footer`)
//! for a project with git, read-only labels,
//! where the chat runs ("Graff worktree", "Worktree" or "Local checkout")
//! and its branch (else "No ref"); a Graff worktree adds its actions
//! (`render_graff_worktree_actions`). At the right, the branch's pull
//! request: its merge controls, then its badge (view_change_requests.zig).
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const workspace = @import("workspace.zig");
const graff_worktree = @import("graff_worktree.zig");
const actions = @import("app_graff_worktree.zig");
const prs = @import("view_change_requests.zig");
const viewer = @import("artifact_viewer.zig");
const App = @import("app.zig").App;

/// The slot the composer keeps for it (`SESSION_FOOTER_HEIGHT`), 8 points
/// under the pill.
pub const height: f32 = 24;
pub const gap: f32 = 8;
const jump_size: f32 = 20;
const jump_label = "Scroll to bottom";

/// `FOOTER_LABEL_MIN_WIDTH`: two 8-point insets, a 12-point glyph and the
/// 6-point gap; only the words give way.
const label_min_w: f32 = 34;
const label_max_w: f32 = 160;
const phi: f32 = 1.618;

/// Where a chat runs, as the footer names it.
pub const Checkout = enum {
    local,
    worktree,
    graff,

    pub fn label(x: Checkout) []const u8 {
        return switch (x) {
            .local => "Local checkout",
            .worktree => "Worktree",
            .graff => "Graff worktree",
        };
    }

    pub fn icon(x: Checkout) icons.Name {
        return if (x == .local) .folder else .@"folder-with-files";
    }
};

/// A Graff worktree, else another folder than the project's, else the
/// project's own checkout (`render_footer`).
pub fn checkoutOf(chat: workspace.Chat, space: workspace.Space) Checkout {
    const cwd = chat.cwd orelse return .local;
    if (graff_worktree.GraffWorktree.fromPath(cwd) != null) return .graff;
    return if (std.mem.eql(u8, cwd, space.path)) .local else .worktree;
}

/// The footer's row, `w` wide: `px(10)` (or `px(2)` when narrow), the model
/// chip, the open chat's workspace labels when its project has git, and at the
/// right end the context ring (`composer-footer`).
pub fn footer(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    const composer_view = @import("view_composer.zig");
    const acct_view = @import("view_account_usage.zig");
    const ctx_view = @import("view_context.zig");
    const narrow = w < 180;
    const pad_x: f32 = if (narrow) 2 else 10;
    const item_gap: f32 = if (narrow) 2 else 4;
    const has_ctx = ctx_view.hasWindow(a);
    const compact_ctx = has_ctx and w < 220;
    const in_tree = treeShown(a);
    const follow_glyph_only = w < 240 or (in_tree and w < 400);
    // Its place is kept while nothing runs, so the rest of the footer
    // doesn't move as a turn starts and ends.
    const keep_follow = w >= 120;
    const has_jump_slot = w >= 96;
    const show_jump = jumpShown(a) and has_jump_slot;
    // Asked for here: the ring can't, since it isn't drawn until it is known.
    if (w >= 200) acct_view.maybeProbe(c, a);
    const show_acct = acct_view.hasRing(a) and w >= 200;
    const show_agent_work = w >= 200;
    const av = @import("app_artifact_viewer.zig");
    const art_items = av.items(a, c.alloc());
    const show_pill = viewer.pillShown(art_items.len, w);
    // Under 420 points the pill is its glyph alone, so the model chip keeps its room.
    const pill_labeled = show_pill and w >= 420;
    const pill_style = kit.style(c, 12, 16, .{ .weight = .medium, .color = k.text });
    var pill_buf: [48]u8 = undefined;
    const pill_text = if (pill_labeled) viewer.pillLabel(&pill_buf, art_items.len, art_items[art_items.len - 1].title) else "";
    const pill_text_w = if (pill_labeled) @min(@ceil(c.text.width(pill_text, pill_style)), pill_text_max) else 0;
    const pill_w: f32 = if (!show_pill) 0 else if (pill_labeled) pill_pad + 13 + 4 + pill_text_w + pill_pad else pill_glyph_w;

    const ctx_w: f32 = if (!has_ctx) 0 else if (compact_ctx) 24 else 60;
    const follow_w: f32 = if (!keep_follow) 0 else if (follow_glyph_only) 20 else 68;
    const acct_w: f32 = if (show_acct) 64 else 0;
    const follow_space: f32 = if (keep_follow) follow_w + item_gap else 0;
    const trailing_base: f32 = ctx_w + acct_w + (if (show_acct and has_ctx) item_gap else 0);
    const pill_space: f32 = if (show_pill) pill_w + (if (trailing_base > 0) item_gap else 0) else 0;
    const trailing_total: f32 = trailing_base + pill_space;
    const mid_gap: f32 = if (trailing_total > 0) item_gap else 0;
    const leading_budget = w - pad_x * 2 - follow_space - trailing_total - mid_gap;
    const jump_style = kit.style(c, 12, 16, .{ .weight = .medium, .color = k.text });
    const labeled_jump_w = @ceil(c.text.width(jump_label, jump_style)) + 13 + 4 + 12;
    // Reserve the slot even at the end of the chat. Giving its space back to
    // the animated model chip makes the neighboring follow-up action move
    // under the pointer when the jump hides. Beside a worktree's actions it
    // is its glyph, so they keep their words when it shows.
    const jump_w: f32 = if (!in_tree and leading_budget >= labeled_jump_w + item_gap + 88) labeled_jump_w else jump_size;
    const jump_space: f32 = if (has_jump_slot) jump_w + item_gap else 0;
    const visible_jump_space: f32 = if (show_jump) jump_w + item_gap else 0;
    // A worktree's actions come before a long model name, where there is
    // room for them at all.
    const agent_w: f32 = if (show_agent_work) (if (a.view.agent_work.anchor) |ar| ar.w + 6 else 26) else 0;
    const tree_min: f32 = if (in_tree) 20 + treeMinWidth(a) + agent_w else 0;
    const tree_space: f32 = if (leading_budget - jump_space - 28 >= tree_min) tree_min else 0;
    const chip_budget: f32 = @max(28, @min(248, leading_budget - jump_space - tree_space));

    const row = ui.div(c).row().w(w).h(height).px(pad_x).itemsCenter().clip();
    defer row.end();
    var model_w: f32 = 0;
    {
        const leading = ui.div(c).row().hFull().gap(item_gap).itemsCenter();
        defer leading.end();
        model_w = composer_view.chipWithMax(c, a, k, chip_budget);
    }
    {
        const rings_w: f32 = (if (show_acct) @as(f32, 128) else if (has_ctx) ctx_w else 0) + agent_w + pill_space;
        const slot = ui.div(c).row().grow().w(0).hFull().itemsCenter().clip();
        defer slot.end();
        const slot_w = if (c.rects.get(c.node(slot.index).id)) |sr| sr.w else @max(0, w - pad_x * 2 - model_w - visible_jump_space - rings_w);
        session(c, a, k, if (w >= 220) slot_w else 0, .{
            .on = keep_follow and composer_view.followUpShown(a),
            .glyph_only = follow_glyph_only,
            .space = follow_space,
            .gap = item_gap,
        });
    }
    // Mount the jump target only while `show_jump` is active so hidden jump
    // capacity never pushes trailing PR badges left (`tests_ui_change_requests`).
    if (show_jump or show_acct or show_pill or show_agent_work or has_ctx) {
        const trailing = ui.div(c).row().hFull().gap(item_gap).itemsCenter();
        defer trailing.end();
        if (show_jump) jumpButton(c, a, k, jump_w, jump_style);
        if (show_acct) acct_view.indicator(c, a, k);
        if (show_pill) artifactPill(c, a, k, pill_text, pill_w, pill_style);
        if (show_agent_work) @import("view_agent_work.zig").indicator(c, a, k);
        if (has_ctx) ctx_view.indicatorCompact(c, a, k, compact_ctx);
    }
}

const pill_pad: f32 = 8;
const pill_glyph_w: f32 = 32;
const pill_text_max: f32 = 112;

/// The chat's artifacts, as one quiet chip in the trailing group: the only
/// item's title or a count, a dot while something is unseen. One click
/// opens the newest in the side panel (`view_artifact_viewer.zig`).
fn artifactPill(c: *ui.Context, a: *App, k: theme.Colors, text: []const u8, w: f32, style: ui.TextStyle) void {
    ui.key(c, "artifact-pill");
    const labeled = text.len > 0;
    var chip = ui.div(c).row().size(w, jump_size).center().gap(4).rounded(6).bg(k.ink(0.08)).hover(k.hover).control();
    chip = @import("view_tooltip.zig").on(chip, k, .{ .text = @import("view_tooltip.zig").withKey(c, &a.settings, "Show artifacts", "showArtifacts") });
    chip = kit.pressFeedback(chip);
    defer chip.end();
    const clicked = @import("control_behavior.zig").activate(c, chip, k, "Show artifacts", true, false);
    icons.icon(c, .@"file-code", 13, if (labeled) k.text else k.muted, 0);
    if (labeled) kit.ellipsisText(c, text, style, w - pill_pad * 2 - 13 - 4);
    if (@import("app_artifact_viewer.zig").anyUnseen(a)) {
        // A badge on the chip's corner, so the chip's width never moves.
        const dot = ui.div(c).absolute().offset(w - 8, 2).size(6, 6).roundedFull().bg(k.accent);
        dot.end();
    }
    if (clicked) @import("app_artifact_viewer.zig").showLatest(a);
}

/// Keep the jump available when reading older messages without overlaying them.
fn jumpShown(a: *App) bool {
    a.view.jump_shown = a.view.jump_box != 0 and jumpVisible(a.view.jump_distance, a.view.jump_following, a.view.jump_shown);
    return a.view.jump_shown;
}

/// Whether "Scroll to bottom" shows for a transcript `from_end` points from
/// its end: only when the reader has scrolled away from the newest content.
/// A followed transcript is at its end even while a streamed chunk has
/// landed below it and the view is still gliding there.
pub fn jumpVisible(from_end: f32, following: bool, showing: bool) bool {
    if (following) return false;
    // Only ignore normal end-of-scroll rounding and bounce, not a whole
    // screenful of history in a short pane. Once up, it stays until the
    // reader is nearly back at the end.
    const threshold: f32 = if (showing) 4 else 16;
    return from_end > threshold;
}

fn jumpButton(c: *ui.Context, a: *App, k: theme.Colors, w: f32, style: ui.TextStyle) void {
    ui.key(c, "jump-to-bottom");
    const labeled = w > jump_size;
    var chip = ui.div(c).row().size(w, jump_size).center().gap(4).rounded(6).bg(k.ink(0.08)).hover(k.hover).control();
    if (!labeled) chip = @import("view_tooltip.zig").on(chip, k, .{ .text = jump_label });
    chip = kit.pressFeedback(chip);
    defer chip.end();
    const clicked = @import("control_behavior.zig").activate(c, chip, k, jump_label, true, false);
    icons.icon(c, .@"alt-arrow-down", 13, k.text, 0);
    if (labeled) ui.text(c, jump_label, style);
    if (!clicked) return;
    const box = a.view.jump_box;
    c.scroll.put(c.gpa, box, std.math.floatMax(f32)) catch {};
    c.scroll_follow.put(c.gpa, box, true) catch {};
    a.view.jump_shown = false;
    a.view.jump_distance = 0;
    c.changed = true;
}

/// The Queue/Steer chip and the room kept for it. It stands after the
/// slot's labels, so they stay where they are as it comes and goes.
const Follow = struct {
    on: bool,
    glyph_only: bool,
    space: f32,
    gap: f32,

    fn draw(f: Follow, c: *ui.Context, a: *App, k: theme.Colors) void {
        if (f.on) @import("view_composer.zig").followUpChip(c, a, k, f.glyph_only);
    }
};

fn session(c: *ui.Context, a: *App, k: theme.Colors, slot_w: f32, follow: Follow) void {
    const room = @max(0, slot_w - follow.space);
    const labelled = if (a.settings.hierarchyProfile().shows_git_checkout_chrome)
        checkoutLocation(c, a, k, room, follow)
    else
        zenSessionLocation(c, a, k, room, follow);
    if (labelled or !follow.on) return;
    const row = ui.div(c).row().pl(follow.gap).hFull().itemsCenter();
    defer row.end();
    follow.draw(c, a, k);
}

/// Whether the chat's checkout had room to be named.
fn checkoutLocation(c: *ui.Context, a: *App, k: theme.Colors, slot_w: f32, follow: Follow) bool {
    const id = a.selected orelse return false;
    const chat = a.findChat(id) orelse return false;
    const space = a.findSpace(chat.space_id) orelse return false;
    if (!space.git) return false;
    const fl = @import("motion_rules.zig").sessionFooterLayout(slot_w);
    if (!fl.show_checkout and !fl.show_branch) return false;
    const kind = checkoutOf(chat, space);
    const pr = if (slot_w >= @as(f32, if (kind == .graff) 260 else 240)) @import("app_change_requests.zig").forChat(a, chat) else null;
    // The slot's `workspace_footer_row().px(10)`.
    const row = ui.div(c).row().grow().w(0).hFull().px(10).gap(4).itemsCenter().clip();
    defer row.end();
    if (kind == .graff) {
        // Its branch is the copy's own name, letters and digits that say
        // nothing "Graff worktree" doesn't.
        const pr_w: f32 = if (pr) |p| (if (p[0].state == .open) 110 else 60) else 0;
        tree(c, a, k, chat.id, slot_w - 20 - pr_w);
    } else {
        if (fl.show_checkout) label(c, k, kind.icon(), kind.label(), fl.checkout_words, fl.label_cap);
        if (fl.show_branch) label(c, k, .@"git-branch", chat.row_branch orelse "No ref", fl.branch_words, fl.label_cap);
    }
    follow.draw(c, a, k);
    // PR and merge are the trailing group, whatever the branch's length.
    const spring = ui.div(c).grow().w(0);
    spring.end();
    if (pr) |p| {
        prs.mergeControls(c, a, k, chat, p[0]);
        prs.composerBadge(c, a, k, chat.id, p[0], p[1]);
    }
    return true;
}

/// Whether the project's name had room.
fn zenSessionLocation(c: *ui.Context, a: *App, k: theme.Colors, slot_w: f32, follow: Follow) bool {
    if (slot_w < 56) return false;
    const id = a.selected orelse return false;
    const chat = a.findChat(id) orelse return false;
    const space = a.findSpace(chat.space_id);

    var proj_icon: icons.Name = .folder;
    var proj_name: ?[]const u8 = null;
    if (space) |sp| {
        if (sp.git and checkoutOf(chat, sp) != .local) proj_icon = .@"folder-with-files";
        proj_name = sp.name;
    } else if (chat.cwd) |cwd| {
        if (cwd.len > 0) proj_name = @import("rules.zig").projectLabel(cwd);
    }

    const branch: ?[]const u8 = if (space) |sp| (if (sp.git) (chat.row_branch orelse chat.branch) else null) else null;
    if (proj_name == null and branch == null) return false;

    const show_branch = branch != null and slot_w >= 170;
    const usable = @max(0, slot_w - 20);
    const proj_cap: f32 = if (show_branch) @min(132, usable * 0.48) else @min(160, usable);
    const branch_cap: f32 = if (show_branch) @min(132, @max(0, usable - proj_cap - 38)) else 0;

    const row = ui.div(c).row().grow().w(0).hFull().px(10).gap(4).itemsCenter().clip();
    defer row.end();
    if (proj_name) |pn| label(c, k, proj_icon, pn, slot_w >= 72, proj_cap);
    if (show_branch) if (branch) |br| {
        label(c, k, .@"git-branch", br, branch_cap >= 24, branch_cap);
    };
    follow.draw(c, a, k);
    const spring = ui.div(c).grow().w(0);
    spring.end();
    if (space != null and space.?.git and slot_w >= 260) {
        if (@import("app_change_requests.zig").forChat(a, chat)) |pr| {
            prs.composerBadge(c, a, k, chat.id, pr[0], pr[1]);
        }
    }
    return true;
}

/// `footer_label`: a 12-point glyph and words (or 28px icon-only when tight), quiet, 20 tall.
fn label(c: *ui.Context, k: theme.Colors, icon: icons.Name, text: []const u8, show_words: bool, word_cap: f32) void {
    const color = k.metadata(0.6);
    if (!show_words or word_cap < 18) {
        const b = @import("view_tooltip.zig").on(ui.div(c).row().size(28, 20).center(), k, .{ .text = text });
        defer b.end();
        icons.icon(c, icon, 12, color, 0);
        return;
    }
    const b = ui.div(c).row().h(20).px(8).gap(6).itemsCenter().minW(label_min_w);
    defer b.end();
    icons.icon(c, icon, 12, color, 0);
    kit.ellipsisText(c, text, .{ .size = 12, .line_height = 12 * phi, .weight = theme.ui_medium_weight, .color = color }, @min(label_max_w - label_min_w, word_cap));
}

const TreeAction = struct { name: []const u8, action: []const u8, icon: icons.Name };
const tree_actions = [_]TreeAction{
    .{ .name = "Merge back", .action = "merge", .icon = .@"git-branch" },
    .{ .name = "Archive", .action = "archive", .icon = .@"archive-minimalistic" },
    .{ .name = "Remove", .action = "remove", .icon = .@"trash-bin-minimalistic" },
    .{ .name = "Discard anyway", .action = "discard", .icon = .@"trash-bin-minimalistic" },
};
const tree_glyph_w: f32 = 32;
const tree_gap: f32 = 2;
/// `ml(4)`, the hairline and `pl(6)` before the first action.
const tree_lead: f32 = 11;

/// Whether the footer names the open chat's Graff worktree.
fn treeShown(a: *const App) bool {
    if (!a.settings.hierarchyProfile().shows_git_checkout_chrome) return false;
    const chat = a.findChat(a.selected orelse return false) orelse return false;
    const space = a.findSpace(chat.space_id) orelse return false;
    return space.git and checkoutOf(chat, space) == .graff;
}

/// "Discard anyway" joins once Graff said the tree's work is nowhere else.
fn treeActions(a: *const App, chat_id: []const u8) []const TreeAction {
    const discard = if (a.graff_worktree.statusFor(chat_id)) |s| s.can_discard else false;
    return if (discard) &tree_actions else tree_actions[0..3];
}

/// The actions as glyphs alone, the least they need.
fn treeMinWidth(a: *const App) f32 {
    const n: f32 = @floatFromInt(treeActions(a, a.selected orelse "").len);
    return tree_lead + n * tree_glyph_w + (n - 1) * tree_gap;
}

/// The chat whose Merge back the footer's card last drew, and when
/// (`View.tree_merge`).
pub const MergeBack = struct { chat: u64 = 0, frame: u64 = 0 };

/// Whether the card under the message box has Merge back for `chat_id`, so
/// the line under the reply (view_turn_work.zig) leaves it to that one.
pub fn holdsMergeBack(c: *const ui.Context, a: *const App, chat_id: []const u8) bool {
    const last = a.view.tree_merge;
    return last.chat == std.hash.Wyhash.hash(0, chat_id) and last.frame + 1 >= c.frame;
}

/// What of a Graff worktree's label and actions is in words.
pub const TreeFit = struct {
    label: Label,
    /// How many of the actions, from the first, have words. "Discard
    /// anyway" keeps its own as long as any does.
    words: usize,

    pub const Label = enum { words, glyph, none };

    /// Whether action `i` is in words.
    pub fn worded(f: TreeFit, i: usize) bool {
        return i < f.words or (i == 3 and f.words > 0);
    }
};

/// The most words that fit in `room`. The last action's go first, then the
/// label's, so what stands before them stays where it is.
pub fn treeFit(room: f32, label_w: f32, action_w: []const f32) TreeFit {
    var fit: TreeFit = .{ .label = .words, .words = action_w.len };
    while (true) {
        var w: f32 = tree_lead + switch (fit.label) {
            .words => label_w + 4,
            .glyph => 28 + 4,
            .none => 0,
        };
        for (action_w, 0..) |aw, i| w += (if (fit.worded(i)) aw else tree_glyph_w) + (if (i > 0) tree_gap else 0);
        if (w <= room) return fit;
        if (fit.words > 1) {
            fit.words -= 1;
        } else if (fit.label == .words) {
            fit.label = .glyph;
        } else if (fit.label == .glyph) {
            fit.label = .none;
        } else if (fit.words > 0) {
            fit.words = 0;
        } else return fit;
    }
}

test "a worktree's actions lose their words from the last, never one of the three" {
    const words = [_]f32{ 76, 57, 58 };
    try testing.expectEqual(TreeFit{ .label = .words, .words = 3 }, treeFit(360, 114, &words));
    try testing.expectEqual(TreeFit{ .label = .words, .words = 2 }, treeFit(310, 114, &words));
    try testing.expectEqual(TreeFit{ .label = .words, .words = 1 }, treeFit(280, 114, &words));
    try testing.expectEqual(TreeFit{ .label = .glyph, .words = 1 }, treeFit(200, 114, &words));
    try testing.expectEqual(TreeFit{ .label = .none, .words = 1 }, treeFit(160, 114, &words));
    try testing.expectEqual(TreeFit{ .label = .none, .words = 0 }, treeFit(111, 114, &words));
    // The one that deletes work for good says so for as long as any does.
    const four = words ++ [_]f32{102};
    const f = treeFit(300, 114, &four);
    try testing.expect(f.words > 0 and f.worded(3) and !f.worded(2));
}

/// `render_graff_worktree_actions`: the label and, after a hairline, Merge
/// back, Archive and Remove, in words or as glyphs, whole and in `room`.
/// Graff's answer is a notice over the message box (app_graff_worktree.zig).
fn tree(c: *ui.Context, a: *App, k: theme.Colors, chat_id: []const u8, room: f32) void {
    const s = &a.graff_worktree;
    const busy = if (s.busy) |b| std.mem.eql(u8, b, chat_id) else false;
    const shown = treeActions(a, chat_id);
    const st: ui.TextStyle = .{ .size = 12, .line_height = 12 * phi, .weight = theme.ui_medium_weight };
    var widths: [tree_actions.len]f32 = undefined;
    for (shown, 0..) |x, i| widths[i] = 14 + @ceil(c.text.width(x.name, st));
    const kind: Checkout = .graff;
    const fit = treeFit(room, label_min_w + @ceil(c.text.width(kind.label(), st)), widths[0..shown.len]);
    if (fit.label != .none) label(c, k, kind.icon(), kind.label(), fit.label == .words, label_max_w - label_min_w);
    const outer = ui.div(c).row().pl(4).itemsCenter();
    defer outer.end();
    _ = c.leaf(.{ .width = .{ .px = 1 }, .height = .{ .px = 20 }, .background = k.border.alpha(0.6) }, .none, null);
    const box = ui.div(c).row().pl(6).gap(tree_gap).itemsCenter();
    defer box.end();
    var used: f32 = tree_lead;
    for (shown, 0..) |x, i| {
        const words = fit.worded(i);
        used += (if (words) widths[i] else tree_glyph_w) + (if (i > 0) tree_gap else 0);
        // Never one that is cut off.
        if (used > room) break;
        if (i == 0) {
            if (!holdsMergeBack(c, a, chat_id)) c.frameIn(0);
            a.view.tree_merge = .{ .chat = std.hash.Wyhash.hash(0, chat_id), .frame = c.frame };
        }
        if (treeButton(c, a, k, x, st, words, busy)) actions.run(a, chat_id, x.action);
    }
}

/// A worktree action: quiet until hovered, its name in a tooltip where it
/// is a glyph.
fn treeButton(c: *ui.Context, a: *App, k: theme.Colors, x: TreeAction, base: ui.TextStyle, words: bool, busy: bool) bool {
    ui.key(c, c.print("worktree-{s}", .{x.action}));
    var b = ui.div(c).row().h(height).itemsCenter().rounded(6).control();
    b = if (words) b.px(7) else @import("view_tooltip.zig").on(b.w(tree_glyph_w).justifyCenter(), k, .{ .text = x.name });
    if (busy) b = b.opacity(0.45) else b = b.hover(k.hover);
    defer b.end();
    const hot = !busy and b.hovered();
    const danger = std.mem.eql(u8, x.action, "discard");
    var st = base;
    st.color = if (danger)
        (if (hot) k.danger else k.danger.alpha(0.7))
    else if (hot) k.text.alpha(0.85) else k.muted.alpha(0.7);
    const clicked = @import("control_behavior.zig").activate(c, b, k, x.name, !busy, false);
    if (words) ui.text(c, x.name, st) else icons.icon(c, x.icon, 13, st.color.?, 0);
    // A press must not leave the message box without the keys.
    if (clicked and !c.keyboard_modality) a.view.focus_composer = true;
    return clicked;
}

const testing = std.testing;

test "where a chat runs: a Graff worktree, another folder, or the project's checkout" {
    const space: workspace.Space = .{ .id = "s", .path = "/work/app", .name = "app", .git = true };
    var chat: workspace.Chat = .{ .id = "a", .title = null, .space_id = "s", .archived = false, .preview = null, .harness = null, .model = null, .cwd = "/work/app" };
    try testing.expectEqual(Checkout.local, checkoutOf(chat, space));
    chat.cwd = null;
    try testing.expectEqual(Checkout.local, checkoutOf(chat, space));
    chat.cwd = "/work/app-wt/feature";
    try testing.expectEqual(Checkout.worktree, checkoutOf(chat, space));
    chat.cwd = "/work/app/.graff/worktrees/harness-ab12";
    try testing.expectEqual(Checkout.graff, checkoutOf(chat, space));
}

test "Scroll to bottom shows only when scrolled away, never while following a stream" {
    // Following a streaming reply: each chunk lands below the end before the
    // view glides to it, however far that is, and whatever showed before.
    for ([_]f32{ 0, 4, 16, 17, 34.5, 400, 5000 }) |from_end| {
        try testing.expect(!jumpVisible(from_end, true, false));
        try testing.expect(!jumpVisible(from_end, true, true));
    }
    // Scrolled away: past 16 points it appears, rounding and bounce don't.
    try testing.expect(!jumpVisible(0, false, false));
    try testing.expect(!jumpVisible(16, false, false));
    try testing.expect(jumpVisible(17, false, false));
    try testing.expect(jumpVisible(5000, false, false));
    // Once up it stays down to 4 points, so it doesn't flicker at the edge.
    try testing.expect(jumpVisible(10, false, true));
    try testing.expect(jumpVisible(4.5, false, true));
    // Returning to the bottom: within 4 points, or following again, it goes.
    try testing.expect(!jumpVisible(4, false, true));
    try testing.expect(!jumpVisible(0, false, true));
    try testing.expect(!jumpVisible(300, true, true));
}

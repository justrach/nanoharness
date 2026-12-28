//! Under a finished reply whose turn changed files: one quiet line,
//! "3 files changed  +12 −4 · Review", that opens the Changes panel.
//!
//! It replaces the floating "N files changed" card over the composer,
//! which the desktop retired because it sat over the end of the
//! conversation after every turn that edited a file. This line is part of
//! the transcript's flow (it covers nothing), has no card, border or fill,
//! and is the one place a finished turn states what it changed: the tool
//! tree's footer keeps its file summary only while the turn runs.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const tr = @import("transcript.zig");
const turn_work = @import("turn_work.zig");
const panels = @import("app_panels.zig");
const App = @import("app.zig").App;

/// The space over the line, and its words' line box: what the line adds
/// to the transcript when its turn finishes.
pub const gap: f32 = 8;
pub const text_h: f32 = 18;
/// The target's padding above and below the words, cancelled by an equal
/// negative offset so the 32 px target moves nothing (DESIGN.md rule 1).
const reach: f32 = (32 - text_h) / 2;

/// The line under `entries[index]`, when it closes a finished turn that
/// changed files. `chat_id` is the chat whose transcript this is.
pub fn line(c: *ui.Context, a: *App, k: theme.Colors, entries: []const tr.Entry, index: usize, chat_id: ?[]const u8) void {
    const l = turn_work.turnChangesLine(turn_work.turnChanges(c.alloc(), entries, index)) orelse return;
    const latest = turn_work.isLatestTurn(entries, index);
    // The latest turn may have finished its reply but not its work.
    const works = if (chat_id) |id| working(a, id) else false;
    if (latest and works) return;
    const own = chatTranscript(a, entries);
    // A question asked since the work changes nothing about where it stands.
    const stands = own and !works and !turn_work.changedSince(entries, index);

    ui.key(c, c.print("turn-changes-{s}", .{entries[index].id}));
    const slot = ui.div(c).row().wFull().h(gap + text_h).pt(gap);
    defer slot.end();
    const words = kit.tabular(kit.style(c, kit.type_caption, text_h, .{ .color = k.muted }));
    if (changes(c, k, &l, words)) {
        if (latest and own) {
            review(a, chat_id, true);
        } else {
            // Copy the selected edits before focusing a different pane. Moving
            // focus can replace the very transcript that supplied the button.
            const saved = @import("turn_review.zig").capture(a.gpa, chat_id orelse a.selected, entries, index) catch
                return a.setNotice("Couldn’t open this turn’s edits. There isn’t enough memory.");
            panels.showEarlierTurn(a, saved);
        }
    }
    // Which of its words fit is known from its own width.
    c.node(slot.index).layout_dependent = true;
    if (stands) if (chat_id) |id| place(c, a, k, words, id, if (c.rects.get(c.node(slot.index).id)) |r| r.w else 0);
}

fn changes(c: *ui.Context, k: theme.Colors, l: *const turn_work.Line, base: ui.TextStyle) bool {
    const box = ui.div(c).row().h(32).py(reach).offset(0, -reach).gap(6).itemsCenter().rounded(4).control();
    defer box.end();
    const hot = box.hovered();
    const focused = c.focus == c.node(box.index).id;
    const label = l.label(c.alloc().alloc(u8, 96) catch return false);
    const pressed = @import("control_behavior.zig").activate(c, box, k, label, true, false);
    const lit = hot or focused;
    var words = base;
    if (lit) words.color = k.text;
    ui.text(c, l.title(), words);
    if (l.added().len > 0 or l.removed().len > 0) {
        const counts = ui.div(c).row().gap(4).itemsCenter();
        defer counts.end();
        var st = words;
        st.color = k.diff_add;
        if (l.added().len > 0) ui.text(c, l.added(), st);
        st.color = k.diff_del;
        if (l.removed().len > 0) ui.text(c, l.removed(), st);
    }
    var dot = words;
    dot.color = k.faint;
    ui.text(c, "·", dot);
    var action = words;
    action.color = if (lit) k.accent else k.muted;
    ui.text(c, turn_work.Line.action, action);
    return pressed;
}

/// Where the chat's work is, when that isn't the project's own folder, and
/// the one thing to do about it. Every mode says it: a person who opens the
/// project and finds nothing changed has no other way to know. Graff's whole
/// answer is the notice over the message box; this line only says where the
/// work stands. `width` is the line's, 0 until it is known.
fn place(c: *ui.Context, a: *App, k: theme.Colors, words: ui.TextStyle, chat_id: []const u8, width: f32) void {
    const chat = a.findChat(chat_id) orelse return;
    const space = a.findSpace(chat.space_id) orelse return;
    if (!space.git) return;
    const footer = @import("view_session_footer.zig");
    const work = &a.graff_worktree;
    const busy = if (work.busy) |b| std.mem.eql(u8, b, chat_id) else false;
    const kind = footer.checkoutOf(chat, space);
    const at = placeOf(kind, busy, work.merging, work.statusFor(chat_id));
    // The card under the message box has its own: one action, one control.
    const merge = at.can_merge and !footer.holdsMergeBack(c, a, chat_id);
    if (at.text.len == 0 and !merge) return;
    ui.spacer(c);
    const row = ui.div(c).row().h(text_h).gap(12).itemsCenter();
    defer row.end();
    // Beside the counts a narrow line has room for the control alone.
    if (at.text.len > 0 and (!merge or width == 0 or width >= place_w)) ui.text(c, at.text, words);
    // `branch` is the run's current source, unlike the row's potentially
    // stale launch branch. Never let a long ref displace Review or Merge.
    if (at.can_merge or kind == .worktree) if (chat.branch) |branch| {
        if (width >= place_w + 30 + c.text.width(branch, words)) {
            const ref = ui.div(c).row().gap(4).itemsCenter();
            defer ref.end();
            @import("icons.zig").icon(c, .@"git-branch", 12, k.muted, 0);
            ui.text(c, branch, words);
        }
    };
    if (!merge) return;
    // A 32 pt target centred on the line: it reaches past it evenly.
    const b = ui.div(c).row().h(32).itemsCenter().rounded(4).control();
    defer b.end();
    const lit = b.hovered() or c.focus == c.node(b.index).id;
    if (@import("control_behavior.zig").activate(c, b, k, "Merge back", true, false)) @import("app_graff_worktree.zig").run(a, chat_id, "merge");
    var act = words;
    act.color = if (lit) k.accent else k.text;
    ui.text(c, "Merge back", act);
}

/// The narrowest line with room for the counts, the sentence and the control.
const place_w: f32 = 440;

const Place = struct { text: []const u8, can_merge: bool };
const Checkout = @import("view_session_footer.zig").Checkout;

fn placeOf(kind: Checkout, busy: bool, merging: bool, status: ?@import("app_graff_worktree.zig").Status) Place {
    if (busy) return .{ .text = if (merging) "Merging back…" else "", .can_merge = false };
    if (status) |s| if (s.outcome == .done)
        // The engine moves the chat to the project's folder by then. An
        // archived or removed copy is nowhere any more.
        return .{ .text = if (std.mem.startsWith(u8, s.message, "Merged")) "Merged back" else "", .can_merge = false };
    if (kind == .local) return .{ .text = "", .can_merge = false };
    return .{ .text = "In a separate copy", .can_merge = kind == .graff };
}

test "ux run: the line under a turn says where its work stands, and offers Merge back until it is merged" {
    const Status = @import("app_graff_worktree.zig").Status;
    const status = struct {
        fn of(outcome: @FieldType(Status, "outcome"), message: []const u8) Status {
            return .{ .chat_id = &.{}, .outcome = outcome, .can_discard = false, .message = @constCast(message) };
        }
    }.of;
    for ([_]struct { Place, []const u8, bool }{
        .{ placeOf(.graff, false, false, null), "In a separate copy", true },
        .{ placeOf(.graff, true, true, null), "Merging back…", false },
        .{ placeOf(.graff, true, false, null), "", false },
        .{ placeOf(.graff, false, true, status(.done, "Merged into your project's current branch.")), "Merged back", false },
        .{ placeOf(.graff, false, false, status(.done, "Removed this copy and its branch.")), "", false },
        .{ placeOf(.graff, false, true, status(.kept, "Your project has uncommitted changes.")), "In a separate copy", true },
        .{ placeOf(.graff, false, true, status(.failed, "not connected")), "In a separate copy", true },
        // The engine moves a merged or removed copy's chat to the project.
        .{ placeOf(.local, false, true, status(.done, "Merged into your project's current branch.")), "Merged back", false },
        .{ placeOf(.local, false, false, status(.done, "Removed this copy and its branch.")), "", false },
        .{ placeOf(.local, false, false, null), "", false },
        // Another agent's copy has nothing to press.
        .{ placeOf(.worktree, false, false, null), "In a separate copy", false },
    }) |x| {
        try std.testing.expectEqualStrings(x[1], x[0].text);
        try std.testing.expectEqual(x[2], x[0].can_merge);
    }
}

/// Whether the chat's session still reports work.
fn working(a: *App, chat_id: []const u8) bool {
    if (a.selected) |id| if (std.mem.eql(u8, id, chat_id)) return a.selectedStatus() == .working;
    return @import("workspace.zig").statusOf(a.sessions.items, chat_id) == .working;
}

/// Whether `entries` is a chat's own transcript (the open one or a pane's),
/// not a subagent's, whose turns the Changes panel cannot scope to.
fn chatTranscript(a: *App, entries: []const tr.Entry) bool {
    if (entries.ptr == a.transcript.entries.items.ptr) return true;
    for (a.peers.items) |*p| if (entries.ptr == p.transcript.entries.items.ptr) return true;
    return false;
}

/// Open a live checkout scope. Historical Review links have their own
/// read-only route and never fall back to this chat’s current checkout.
pub fn review(a: *App, chat_id: ?[]const u8, this_turn: bool) void {
    if (chat_id) |id| {
        const open = if (a.selected) |s| std.mem.eql(u8, s, id) else false;
        if (!open) a.openChat(id, null);
    }
    const p = &a.panels;
    const scope: panels.Scope = if (this_turn) .turn else if (p.scope == .turn) .workingTree else p.scope;
    if (scope != p.scope) {
        p.scope = scope;
        // The other scope's diff isn't this one's, nor is an answer still on
        // its way. Showing the tab asks for the one that is.
        if (p.diff) |d| a.retireArena(d.arena);
        p.diff = null;
        p.diff_first = null;
    }
    panels.addDiffsTab(a);
}

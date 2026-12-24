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
    if (latest) if (chat_id) |id| if (working(a, id)) return;
    const this_turn = latest and chatTranscript(a, entries);

    ui.key(c, c.print("turn-changes-{s}", .{entries[index].id}));
    const slot = ui.div(c).row().wFull().h(gap + text_h).pt(gap);
    defer slot.end();
    const words = kit.tabular(kit.style(c, kit.type_caption, text_h, .{ .color = k.muted }));
    changes(c, a, k, &l, words, chat_id, this_turn);
    // Which of its words fit is known from its own width.
    c.node(slot.index).layout_dependent = true;
    if (this_turn) if (chat_id) |id| place(c, a, k, words, id, if (c.rects.get(c.node(slot.index).id)) |r| r.w else 0);
}

fn changes(c: *ui.Context, a: *App, k: theme.Colors, l: *const turn_work.Line, base: ui.TextStyle, chat_id: ?[]const u8, this_turn: bool) void {
    const box = ui.div(c).row().h(32).py(reach).offset(0, -reach).gap(6).itemsCenter().rounded(4).control();
    defer box.end();
    const hot = box.hovered();
    const focused = c.focus == c.node(box.index).id;
    const label = l.label(c.alloc().alloc(u8, 96) catch return);
    if (@import("control_behavior.zig").activate(c, box, k, label, true, false)) review(a, chat_id, this_turn);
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
}

/// Where the latest turn's work is, when that isn't the project's own
/// folder, and the one thing to do about it. Every mode says it: a person
/// who opens the project and finds nothing changed has no other way to know.
/// Graff's whole answer is the notice over the message box; this line only
/// says where the work stands. `width` is the line's, 0 until it is known.
fn place(c: *ui.Context, a: *App, k: theme.Colors, words: ui.TextStyle, chat_id: []const u8, width: f32) void {
    const chat = a.findChat(chat_id) orelse return;
    const space = a.findSpace(chat.space_id) orelse return;
    if (!space.git) return;
    const kind = @import("view_session_footer.zig").checkoutOf(chat, space);
    if (kind == .local) return;
    const work = &a.graff_worktree;
    const busy = if (work.busy) |b| std.mem.eql(u8, b, chat_id) else false;
    const at = placeOf(busy, work.merging, work.statusFor(chat_id));
    ui.spacer(c);
    const row = ui.div(c).row().h(text_h).gap(12).itemsCenter();
    defer row.end();
    const merge = kind == .graff and at.can_merge;
    // Beside the counts a narrow line has room for the control alone.
    if (at.text.len > 0 and (!merge or width == 0 or width >= place_w)) ui.text(c, at.text, words);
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

fn placeOf(busy: bool, merging: bool, status: ?@import("app_graff_worktree.zig").Status) Place {
    if (busy) return .{ .text = if (merging) "Merging back…" else "", .can_merge = false };
    if (status) |s| if (s.outcome == .done)
        // An archived or removed copy is nowhere any more.
        return .{ .text = if (std.mem.startsWith(u8, s.message, "Merged")) "Merged back" else "", .can_merge = false };
    return .{ .text = "In a separate copy", .can_merge = true };
}

test "ux run: the line under a turn says where its work stands, and offers Merge back until it is merged" {
    const Status = @import("app_graff_worktree.zig").Status;
    const status = struct {
        fn of(outcome: @FieldType(Status, "outcome"), message: []const u8) Status {
            return .{ .chat_id = &.{}, .outcome = outcome, .can_discard = false, .message = @constCast(message) };
        }
    }.of;
    for ([_]struct { Place, []const u8, bool }{
        .{ placeOf(false, false, null), "In a separate copy", true },
        .{ placeOf(true, true, null), "Merging back…", false },
        .{ placeOf(true, false, null), "", false },
        .{ placeOf(false, true, status(.done, "Merged into your project's current branch.")), "Merged back", false },
        .{ placeOf(false, false, status(.done, "Removed this copy and its branch.")), "", false },
        .{ placeOf(false, true, status(.kept, "Your project has uncommitted changes.")), "In a separate copy", true },
        .{ placeOf(false, true, status(.failed, "not connected")), "In a separate copy", true },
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

/// Open the Changes panel, reusing an open Changes tab, as the palette's
/// "Open diffs" does. A line in an unfocused pane focuses that pane first,
/// so the panel shows its chat. The latest turn's line scopes the panel to
/// that turn (`Scope.turn`); the panel can't show an older turn alone, so
/// an older line opens it on the working tree rather than on the latest.
pub fn review(a: *App, chat_id: ?[]const u8, this_turn: bool) void {
    if (chat_id) |id| {
        const open = if (a.selected) |s| std.mem.eql(u8, s, id) else false;
        if (!open) a.openChat(id, null);
    }
    const p = &a.panels;
    if (this_turn) p.scope = .turn else if (p.scope == .turn) p.scope = .workingTree;
    for (p.tabs.items, 0..) |t, i| if (t.kind == .diffs) {
        p.host_open = true;
        a.view.strip.focused = .host;
        return panels.showTab(a, i);
    };
    panels.addDiffsTab(a);
}

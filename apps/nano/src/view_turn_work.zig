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
    const box = ui.div(c).row().h(32).py(reach).offset(0, -reach).gap(6).itemsCenter().rounded(4).control();
    defer box.end();
    const hot = box.hovered();
    const focused = c.focus == c.node(box.index).id;
    const label = l.label(c.alloc().alloc(u8, 96) catch return);
    if (@import("control_behavior.zig").activate(c, box, k, label, true, false)) review(a, chat_id, this_turn);
    const lit = hot or focused;
    const words = kit.tabular(kit.style(c, kit.type_caption, text_h, .{ .color = if (lit) k.text else k.muted }));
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

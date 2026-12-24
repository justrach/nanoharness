//! An agent asking for permission, above the message box of its own chat:
//! what it wants, the command or path, and "Allow" and "Don't allow". It
//! never borrows the box: the draft, the caret and the keyboard stay where
//! they are, and only its buttons answer (docs/test-plans/approval-card.md).
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const policy = @import("mcp_app_policy.zig");
const question = @import("app_question.zig");
const panel = @import("view_question.zig");
const tr = @import("transcript.zig");
const App = @import("app.zig").App;

/// A pane's approval as last drawn (`View.approvals`).
pub const Seen = struct {
    /// Its chat and request.
    id: u64 = 0,
    /// When it came into view: its buttons wait from then, so a click meant
    /// for what was there before can't answer it.
    at: f64 = 0,
    /// The frame it was last drawn in.
    frame: u64 = 0,
    /// One of its buttons had the keyboard.
    focused: bool = false,
};

/// Where a card goes.
pub const Spot = struct {
    chat: []const u8,
    transcript: *const tr.Transcript,
    /// Its pane, for `View.approvals`.
    pane: usize,
    width: f32,
    /// The box it shares with the message box, or has to itself beside one,
    /// and the height of the bars that share the pane with that box.
    dock: u32,
    bars: f32,
    /// Room under it, where the dock leaves none between its parts.
    gap: f32,
};

const line_h: f32 = 18;

/// How tall the command may be in a pane with `room` left for it: ten lines
/// at most, less where that keeps some of the conversation in view, and
/// never under three unless the pane hasn't even that.
pub fn commandMax(room: f32) f32 {
    return std.math.clamp(room - 96, @min(3 * line_h, @max(line_h, room)), 10 * line_h);
}

test "ux approval: the command keeps three lines, or what the pane has" {
    const eq = std.testing.expectEqual;
    try eq(@as(f32, 180), commandMax(900));
    try eq(@as(f32, 104), commandMax(200));
    try eq(@as(f32, 54), commandMax(100));
    try eq(@as(f32, 40), commandMax(40));
    try eq(@as(f32, 18), commandMax(-50));
}

pub fn card(c: *ui.Context, a: *App, k: theme.Colors, spot: Spot) void {
    if (spot.pane >= a.view.approvals.len) return;
    const seen = &a.view.approvals[spot.pane];
    // Off screen for a frame or more, it is new to whoever comes back to it.
    const recent = seen.frame + 1 >= c.frame;
    const p = question.approvalIn(a, spot.chat, spot.transcript) orelse {
        if (recent) returnKeys(c, a, seen);
        seen.* = .{};
        return;
    };
    var hash: std.hash.Wyhash = .init(0);
    hash.update(spot.chat);
    hash.update(&.{0});
    hash.update(p.request_id);
    const id = hash.final();
    if (seen.id != id or !recent) {
        if (recent) returnKeys(c, a, seen);
        seen.* = .{ .id = id, .at = c.time };
    }
    seen.frame = c.frame;
    const armed = policy.promptArmed(seen.at, c.time);
    if (!armed) c.frameIn(@floatCast(@max(0.001, seen.at + policy.prompt_arm_s - c.time)));

    const ask = question.approvalAsk(c.alloc(), p.questions[0].question);
    const name = spokenName(c, ask);
    // Answering changes what this is drawn from, so it waits for the end.
    var answer: ?bool = null;
    defer if (answer) |allow| question.answerApproval(a, spot.chat, p, allow);

    const wrap = ui.div(c).column().w(spot.width).pb(spot.gap);
    defer wrap.end();
    const box = ui.div(c).column().wFull().px(16).pt(14).pb(12).gap(8).bg(k.composer).border(k.border).borderW(1).rounded(@import("view_composer.zig").radius);
    defer box.end();
    c.addA11y(box.index, .group, name, "", false, true);
    const words: ui.TextStyle = .{ .size = kit.type_body, .line_height = line_h, .weight = .medium, .wrap = true, .color = k.text };
    if (ask.subject.len > 0) ui.text(c, ask.sentence, words);
    {
        const frame = ui.div(c).column().wFull();
        defer frame.end();
        // Keyed by its request: the next one starts at its top.
        ui.key(c, c.print("approval-command-{x}", .{id}));
        var text_h: f32 = std.math.inf(f32);
        const view = panel.scrolls(c, k);
        defer panel.fadeFoot(c, k, view.index, text_h);
        defer view.end();
        // What the pane has left once everything else in it has its height.
        const pane = panel.laidHeight(c, c.node(spot.dock).parent, c.size.h);
        const others = panel.laidHeight(c, spot.dock, 0) - panel.laidHeight(c, view.index, 0);
        c.node(view.index).style.max_height = commandMax(pane - spot.bars - others);
        const col = ui.div(c).column().wFull();
        defer col.end();
        c.node(col.index).style.selectable = true;
        text_h = panel.laidHeight(c, col.index, text_h);
        // The whole command, as it will run; or a request in its own words.
        if (ask.subject.len > 0) {
            ui.text(c, ask.subject, .{ .size = 12, .line_height = line_h, .mono = true, .wrap = true, .color = k.text });
        } else {
            ui.text(c, ask.sentence, words);
        }
    }
    if (question.approvalNote(a, spot.chat, p.request_id)) |note| {
        ui.key(c, "approval-note");
        ui.text(c, question.cutText(c.alloc(), note, 300), .{ .size = 12, .line_height = line_h, .wrap = true, .color = k.danger });
    }
    ui.key(c, "approval-foot");
    const foot = ui.div(c).row().wFull().gap(8).itemsCenter().control();
    defer foot.end();
    ui.spacer(c);
    const deny_id = c.peekId("approval-deny");
    if (kit.actionButton(c, k, "Don't allow", .{ .key = "approval-deny", .enabled = armed, .name = c.print("Don't allow: {s}", .{name}) })) answer = false;
    const allow_id = c.peekId("approval-allow");
    if (kit.actionButton(c, k, "Allow", .{ .kind = .primary, .key = "approval-allow", .enabled = armed, .name = c.print("Allow: {s}", .{name}) })) answer = true;
    seen.focused = c.focus != 0 and (c.focus == deny_id or c.focus == allow_id);
}

/// The card is going, or its buttons are waiting again, while one of them
/// has the keyboard: the message box takes it back, so the next key is
/// never lost.
fn returnKeys(c: *ui.Context, a: *App, seen: *Seen) void {
    if (!seen.focused) return;
    seen.focused = false;
    if (a.view.composer_id == 0 or a.view.composer_frame + 1 < c.frame) return;
    c.focus = a.view.composer_id;
    a.view.focus_composer = true;
    c.frameIn(0);
}

/// What is asked, on one line, for assistive technology.
fn spokenName(c: *ui.Context, ask: question.Ask) []const u8 {
    const whole = if (ask.subject.len > 0) c.print("{s} {s}", .{ ask.sentence, question.cutText(c.alloc(), ask.subject, 200) }) else question.cutText(c.alloc(), ask.sentence, 200);
    const line = c.alloc().dupe(u8, whole) catch return whole;
    std.mem.replaceScalar(u8, line, '\n', ' ');
    return line;
}

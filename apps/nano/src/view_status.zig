//! Draws a session's state (session_state.zig) the one way every surface
//! shows it: the sidebar's rows, the tab strip's tabs and the fullscreen
//! pane captions. `session_state.look` decides the glyph, colour role and
//! words; this paints them.
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const icons = @import("icons.zig");
const workspace = @import("workspace.zig");
const session_state = @import("session_state.zig");
const App = @import("app.zig").App;

pub const State = session_state.State;

/// A chat's state, with what only the app knows: a question its transcript
/// still holds and the outcome the session tracker saw.
pub fn of(a: *const App, ch: workspace.Chat) State {
    return session_state.of(ch, workspace.sessionOf(a.sessions.items, ch.id), a.sessions.outcomes.evidence(ch.id), @import("app_question.zig").needsInput(a, ch.id), a.optimistic.isStopping(ch.id), a.nowMs());
}

pub fn ofId(a: *const App, id: ?[]const u8) State {
    const chat = a.findChat(id orelse return .idle) orelse return .idle;
    return of(a, chat);
}

/// The loudest state among several chats (a workspace tab, a pane's tab
/// group), and the chat it belongs to.
pub const Loudest = struct {
    state: State = .idle,
    chat: ?[]const u8 = null,

    pub fn take(l: *Loudest, a: *const App, id: ?[]const u8) void {
        const s = ofId(a, id);
        if (session_state.rank(s) > session_state.rank(l.state)) l.* = .{ .state = s, .chat = id };
    }

    pub fn one(a: *const App, id: ?[]const u8) Loudest {
        var l: Loudest = .{};
        l.take(a, id);
        return l;
    }
};

pub fn color(k: theme.Colors, role: session_state.Role) ui.Color {
    return switch (role) {
        .none, .muted => k.muted,
        .accent => k.accent,
        .danger => k.danger,
        .success => k.success.alpha(0.9),
    };
}

/// Where a glyph is drawn, for the tests that compare surfaces.
pub const Surface = enum { sidebar, tab, caption };

pub const Options = struct {
    /// The square the glyph is centred in.
    box: f32,
    /// A dot's or ring's diameter.
    dot: f32 = 6,
    surface: Surface,
    chat: ?[]const u8 = null,
    /// What the glyph is drawn on, opaque. Given, every colour the glyph
    /// uses reads at `ground_contrast` or better there (a tab's status box).
    ground: ?ui.Color = null,
};

/// A status glyph's colour against the ground it sits on (WCAG 1.4.11).
pub const ground_contrast: f32 = 3;

pub const Drawn = struct {
    surface: Surface,
    state: State,
    chat_buf: [64]u8 = undefined,
    chat_len: usize = 0,

    pub fn chat(d: *const Drawn) []const u8 {
        return d.chat_buf[0..d.chat_len];
    }
};

/// Tests collect what was drawn here; nothing sets it outside them.
pub var test_drawn: ?*std.ArrayList(Drawn) = null;

/// The glyph for `s`; false, with nothing drawn, for idle, whose slot each
/// surface fills its own way (the agent's mark, a tab's icon).
pub fn glyph(c: *ui.Context, k: theme.Colors, s: State, o: Options) bool {
    const l = session_state.look(s);
    if (l.glyph == .none) return false;
    if (builtin.is_test) if (test_drawn) |list| {
        var d: Drawn = .{ .surface = o.surface, .state = s };
        if (o.chat) |id| {
            d.chat_len = @min(id.len, d.chat_buf.len);
            @memcpy(d.chat_buf[0..d.chat_len], id[0..d.chat_len]);
        }
        list.append(std.testing.allocator, d) catch {};
    };
    const slot = ui.div(c).row().size(o.box, o.box).center();
    defer slot.end();
    const col = if (o.ground) |g| theme.ensureContrast(color(k, l.role), g, ground_contrast) else color(k, l.role);
    switch (l.glyph) {
        .none => {},
        .spinner => if (o.ground) |g| kit.snakeOn(c, k, g, ground_contrast) else kit.snake(c, k),
        // The composer's Stopping badge's square, at the dot's size.
        .square => ui.div(c).size(o.dot, o.dot).rounded(1.5).bg(col).end(),
        .dot => kit.dot(c, o.dot, if (s == .stale) col.alpha(0.6) else col),
        // The 7 px tab slot fits a dot. In the sidebar a full-size glyph
        // distinguishes a pending question from an error without colour.
        .question, .warning => if (o.box < 12)
            kit.dot(c, o.dot, col)
        else
            icons.icon(c, if (l.glyph == .question) .@"chat-round-line" else .@"danger-triangle", @min(13, o.box), col, 0),
        .ring => ui.div(c).size(o.dot, o.dot).rounded(o.dot / 2).border(col).borderW(1.5).end(),
        .check => icons.icon(c, .check, @min(11, o.box), col, 0),
    }
    return true;
}

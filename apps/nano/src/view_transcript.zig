//! The open chat's transcript, as the GPUI transcript draws it
//! (crates/ui/src/transcript.rs): a centred reading column, the
//! user's messages as bubbles on the right, the agent's Markdown, its tool
//! calls and reasoning folded into groups ("Ran 2 commands"), errors as
//! chips, and a copy button under the latest answer or a hovered message.
//! An error signing in fixes says so and offers "Log in" (run_errors.zig);
//! a typed ChatGPT sign-in error carries its reconnect card
//! (view_reauth.zig).
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const file_icons = @import("file_icons.zig");
const kit = @import("view_kit.zig");
const tools = @import("tools.zig");
const compact = @import("compact.zig");
const state = @import("tool_ui_state.zig");
const veil = @import("veil.zig");
const tr = @import("transcript.zig");
const steer_order = @import("steer_order.zig");
const attachment_refs = @import("attachment_refs.zig");
const attachment_images = @import("app_attachment_images.zig");
const before_after = @import("view_before_after.zig");
const image_gallery = @import("view_image_gallery.zig");
const reply_images = @import("view_reply_images.zig");
const sidebar = @import("view_sidebar.zig");
const quote_view = @import("view_quotes.zig");
const App = @import("app.zig").App;
const run_errors = @import("run_errors.zig");
const rows_st = @import("view_settings_accounts_rows.zig").st;
const Notice = @import("view_notice.zig");

/// The column's width: Settings › Appearance's conversation width
/// (`transcriptWidth`), as of this frame.
pub var column_w: f32 = @import("view_settings_appearance.zig").default_transcript_width;

/// The chat area's width at the narrower end of the sidebar's slide, as of
/// this frame; null while nothing slides.
pub var slide_chat_width: ?f32 = null;

/// The column of a pane `w` wide, now `raw`, while the sidebar slides: the
/// one it has at the slide's narrower end. Panes side by side share what
/// the gaps between them leave.
fn slideColumn(a: *const App, w: f32) ?f32 {
    if (a.view.split_reveal != null) return null;
    const narrow = slide_chat_width orelse return null;
    const gaps = if (a.tabs.layout()) |s|
        (if (!s.zoomed and s.axis == .horizontal) @import("panel_chrome.zig").zen_gutter * @as(f32, @floatFromInt(s.panes.items.len -| 1)) else 0)
    else
        0;
    const total = a.view.chrome.chat_width - gaps;
    if (total <= 1) return null;
    const pane = (w + a.view.seam_inset) * @max(0, narrow - gaps) / total - a.view.seam_inset;
    // Allow minor underdamped spring overshoot past the settled sidebar width
    // to borrow from decorative outer margin without triggering a second
    // line-wrap, while still clamping inside the 12pt minimum gutter (24pt total).
    return @import("motion_rules.zig").slideColumnWidth(@max(0, w - 24), columnWidth(@max(0, pane)));
}

/// The column's width in a main area `w` wide, with its gutters.
pub fn columnWidth(w: f32) f32 {
    const gutter = std.math.clamp(w * 0.06, 12, 48);
    return @max(0, @min(column_w, w - 2 * gutter));
}

/// The shared shell frame owns the actual chat allocation, including the
/// dynamic host/explorer widths; never subtract their old fixed widths.
pub fn mainWidth(c: *ui.Context, a: *const App) f32 {
    _ = c;
    return a.view.chrome.chat_width;
}

/// What lays out inside the column: GPUI's card takes the rounded seam's
/// hairline as its left border (`border_l_1`), a point of layout, while
/// its width sums and the rail's gate use the column whole.
pub fn contentWidth(c: *ui.Context, a: *const App) f32 {
    return mainWidth(c, a) - a.view.seam_inset;
}

/// The focused pane's width: the chat column's, less the other panes of a
/// split across it.
pub fn paneWidth(c: *ui.Context, a: *const App) f32 {
    const w = contentWidth(c, a);
    if (@import("view_tab_strip.zig").layoutExpanded(a) != null) return w;
    const s = a.tabs.layout() orelse return w;
    if (s.zoomed or s.axis != .horizontal or s.panes.items.len <= 1) return w;
    const total = a.view.chrome.chat_width;
    const chrome = @import("panel_chrome.zig");
    const ws_gutter = chrome.zen_gutter;
    const target = chrome.paneSpanIn(total, s.shares.items[s.focus], s.panes.items.len, true, ws_gutter);
    const span = if (a.view.split_reveal) |r| blk: {
        if (r.tab != a.tabs.active or r.new_index >= s.panes.items.len) break :blk target;
        const start = r.started orelse c.time;
        const raw: f32 = if (c.reduced_motion) 1 else @floatCast(std.math.clamp((c.time - start) / 0.24, 0, 1));
        const inv = 1 - raw;
        const t: f32 = if (c.reduced_motion) 1 else 1 - inv * inv * inv * inv * inv;
        break :blk @import("view.zig").revealSpan(total, true, r, s.focus, target, t);
    } else target;
    return @max(0, span - a.view.seam_inset);
}

/// The focused pane's height under the title bar, in a split down the
/// window; null when it has the column's full height.
pub fn paneHeight(c: *ui.Context, a: *const App) ?f32 {
    const s = a.tabs.layout() orelse return null;
    if (s.zoomed or s.axis != .vertical or @import("view_tab_strip.zig").layoutExpanded(a) != null) return null;
    _ = c;
    return @max(0, @import("panel_chrome.zig").paneSpan(a.view.chrome.height, s.shares.items[s.focus], s.panes.items.len, false) - a.view.seam_inset);
}

/// The open chat's transcript, and over its left edge the prompt rail
/// (`render_rail`, view_rail.zig): the column it is in is the rail's.
/// Returns the quiet scroll box that can hold its place for draft edits.
pub fn transcript(c: *ui.Context, a: *App, k: theme.Colors) ?u32 {
    const rail = @import("view_rail.zig");
    rail.step(c, &a.view.rail);
    const just_stuck = a.view.stick_end;
    const pane_w = paneWidth(c, a);
    const header_view = @import("view_chat_header.zig");
    const top_pad: f32 = if (header_view.height(a) > 0) 16 else 64 - @import("view_sidebar.zig").titlebar_h;
    const drawn = entries(c, a, k, &a.transcript, pane_w, a.w_doc.id != null, top_pad);
    if (a.settings.hierarchyProfile().shows_prompt_rail)
        rail.rail(c, k, &a.view.rail, &a.transcript, drawn.ticks, drawn.box, pane_w + a.view.seam_inset);
    if (!just_stuck and !drawn.turn_anchored) recoverBlank(c, a, drawn);
    a.view.jump_box = drawn.box;
    a.view.jump_distance = drawn.from_end;
    a.view.jump_following = drawn.following;
    return drawn.scroll_node;
}

/// A scroll offset left over from a taller transcript can park the reader
/// in padding, with no row in the window. That is not a place to stay.
fn recoverBlank(c: *ui.Context, a: *App, drawn: Drawn) void {
    if (drawn.box == 0 or drawn.ticks.len == 0) return;
    const view = c.rects.get(drawn.box) orelse return;
    var any = false;
    var near = false;
    for (drawn.ticks) |tick| if (tick.top) |top| {
        any = true;
        if (top + 200 >= view.y - 80 and top <= view.y + view.h + 80) near = true;
    };
    if (c.scroll_max.get(drawn.box)) |max| {
        const at = c.scroll.get(drawn.box) orelse 0;
        if (at <= max + 1) near = true;
    }
    if (!any or near) return;
    // One correction. Repeating it rebuilds the window forever and the
    // beachball follows.
    if (a.view.blank_recovered == drawn.box) return;
    a.view.blank_recovered = drawn.box;
    c.scroll.put(c.gpa, drawn.box, std.math.floatMax(f32)) catch {};
    c.scroll_follow.put(c.gpa, drawn.box, true) catch {};
    a.view.jump_distance = 0;
    a.view.jump_shown = false;
    c.changed = true;
}

/// What a transcript drew: its scroll box, and its prompts' rows as last
/// laid out.
pub const Drawn = struct {
    scroll_node: ?u32 = null,
    box: u64 = 0,
    /// The current turn owns positioning; historical blank recovery must
    /// not replace its deliberate top anchor with bottom-follow.
    turn_anchored: bool = false,
    ticks: []const @import("view_rail.zig").Tick = &.{},
    /// How far the reader is from the end. The jump pill shows past GPUI's
    /// `SCROLL_BUTTON_THRESHOLD_PX`.
    from_end: f32 = 0,
    /// Whether the box follows its end. A followed reply's new content
    /// lands below the end before the view glides to it, so `from_end` is
    /// briefly past the threshold without the reader having moved.
    following: bool = false,
};

/// A transcript `w` wide: the open chat's, or a split pane's neighbor's.
/// Live turns keep a top reading anchor. Completed history follows its
/// end, with short side-by-side conversations starting at a shared inset.
pub fn entries(c: *ui.Context, a: *App, k: theme.Colors, t: *const tr.Transcript, w: f32, loading: bool, top: f32) Drawn {
    const frame = ui.div(c).column().grow().wFull().h(0);
    defer frame.end();
    const drawn = rows(c, a, k, t, w, loading, top);
    topFade(c, a, k, drawn.box);
    return drawn;
}

/// `TRANSCRIPT_FADE_BAND`: rows scrolled up fade out over the 24 points
/// under the title bar, gone by its edge (shell.rs `edge_faded`, its
/// `inset_top(TITLEBAR_HEIGHT)`), here as the column's colour laid over
/// them a point at a time.
fn topFade(c: *ui.Context, a: *const App, k: theme.Colors, scroll_box: u64) void {
    _ = a;
    // Leave unscrolled conversations completely clean at the top and gently
    // fade scrolled rows into the inset card plane.
    if ((c.scroll.get(scroll_box) orelse 0) <= 1.0) return;
    const fade_bg = @import("view_panel_chrome.zig").zenPageBg(k);
    const band: f32 = 18;
    var y: f32 = 0;
    while (y < band) : (y += 1) {
        _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = fade_bg.alpha(1 - (y + 0.5) / band), .absolute = true, .offset = .{ .x = 0, .y = y } }, .none, null);
    }
}

const bottom_pad: f32 = 24 + 24 + 8;
/// Between a reply's parts, and what a compact answer's own divider adds
/// above its words (`answerHeading` without a label).
const part_gap: f32 = 12;
const answer_rule: f32 = 12 + 1;
/// A detailed answer's heading (`answerHeading` with its label).
const answer_heading: f32 = 8 + 18 + 12 + answer_rule;

/// The live reply's glide to its end, under the scroll box's id: the
/// `scroll_cap` a following box may scroll to this frame.
const glide_salt: u32 = 0x7363_6361;
const finish_salt: u32 = 0x6669_6e69;
const glide_seconds: f32 = 0.1;

/// One per scroll box. A split peer also renders live answers, including
/// when the composer changes panes in the middle of a glide.
pub const TranscriptLayout = struct {
    wrap: @import("motion_rules.zig").WrapCol = .{},
    stream_sig: u64 = 0,
    /// Don't interrupt a live follow glide when a draft wraps mid-token.
    last_append: f64 = 0,
    /// Start the next glide from the end pinned by a rewrap.
    repin: bool = false,
    gliding: bool = false,
    last_late_frame: u64 = 0,

    fn glideStep(self: *TranscriptLayout, frame: u64, dt: f32) f32 {
        // A single missed paint should not spend a whole glide at once.
        // On consecutive slow frames use real time to avoid falling behind.
        const limit = glide_seconds / 3;
        if (dt <= limit) return dt;
        const consecutive = self.last_late_frame +% 1 == frame;
        self.last_late_frame = frame;
        return if (consecutive) dt else limit;
    }
};

/// Place a sent prompt at the top. A reader at the end follows it once the
/// reply fills the viewport, unless they scrolled away during placement.
pub const TurnAnchor = struct {
    turn: u64,
    pending: bool = true,
    resume_follow: bool = false,
    /// Folding the work brought the prompt back into view above the answer.
    /// Its former top alignment is no longer a reachable scroll target.
    folded_back: f32 = 0,
    /// A message sent from here that the document doesn't hold yet: its turn
    /// is kept at the top until it does, or until the person scrolls.
    held: bool = false,
    /// The person sent a waiting message on, or steered this turn: the turn
    /// that starts with it goes to the top as a sent message's does.
    next: bool = false,
    /// The tallest viewport at this window height. Used to detect growth
    /// that pulled a short turn down, never to size the turn itself.
    tallest: f32 = 0,
    window_h: f32 = 0,
    /// Which of the transcript's entries the turn starts at, and the frame
    /// more of them came in over it.
    index: usize = 0,
    pushed_in: u64 = std.math.maxInt(u64),
    /// How far past the turn's own place its reader scrolled to read its
    /// end. The blank space covers that too, for the same reason.
    past: f32 = 0,
    /// How much of `past` stands though the turn's end needs less of it: a
    /// card went and the box grew, or a heading came over the answer.
    keep: f32 = 0,
    box_h: f32 = 0,
    /// The scroll offset, the one that puts the turn at the top, and the
    /// frame they were last measured in.
    at: f32 = 0,
    start: ?f32 = null,
    frame: u64 = 0,
    /// How far that frame's `measure` moved the offset back.
    back: f32 = 0,
    /// The frame that put the turn at the top.
    placed_in: u64 = std.math.maxInt(u64),

    pub const Layout = struct {
        window_h: f32,
        /// The box's height in the last layout; null when it had none.
        box_h: ?f32,
        at: f32,
        /// The offset that puts the turn at the top, and the one that puts
        /// its last row at the bottom.
        start: ?f32,
        end: ?f32,
        /// The person scrolled since that layout.
        scrolled: bool = false,
    };

    /// Takes in the last layout, once a frame. Returns the offset to go back
    /// to when that layout, sized while a card was open, pulled the text down.
    pub fn measure(x: *TurnAnchor, l: Layout) ?f32 {
        // Rows over the turn that broke into other lines took the offset
        // along with it: the text is where it was.
        const along = if (l.start) |now| (if (x.start) |was| now - was else 0) else 0;
        if (l.start != null) x.start = l.start;
        x.back = 0;
        if (x.window_h > 0 and x.window_h != l.window_h) {
            // `box_h` is still the old window's.
            x.tallest = @max(0, x.tallest + l.window_h - x.window_h);
            x.window_h = l.window_h;
            x.at = l.at;
            return null;
        }
        x.window_h = l.window_h;
        const before = x.tallest;
        if (l.box_h) |h| x.tallest = @max(h, before);
        const grew = if (before > 0) x.tallest - before else 0;
        const pulled = if (l.scrolled) 0 else x.at + along - l.at;
        x.at = if (grew > 0.5 and pulled > 0.5) l.at + @min(grew, pulled) else l.at;
        if (l.box_h) |h| {
            if (x.box_h > 0 and h > x.box_h + 0.5) x.keep = x.past;
            x.box_h = h;
        }
        if (l.start) |start| if (l.end) |end| {
            // Its end stays in the upper part of the box at least: text that
            // goes away leaves no blank box behind.
            const most = @max(0, end - start, @min(x.keep, end - start + 0.75 * x.box_h));
            x.past = std.math.clamp(x.at - start, 0, most);
            x.keep = @min(x.keep, x.past);
        };
        x.back = x.at - l.at;
        return if (x.back != 0) x.at else null;
    }

    /// The offset a transcript that follows its end goes to: where its last
    /// row shows, short of the blank space under it.
    pub fn followEnd(x: *const TurnAnchor, l: Layout) ?f32 {
        const start = l.start orelse return null;
        return @max(0, start + x.past, l.end orelse start);
    }
};

test "a card that opens and closes leaves a short turn's text where it is" {
    const eq = std.testing.expectEqual;
    var x: TurnAnchor = .{ .turn = 1 };
    // A turn 300 pt down the page, ending above the bottom of the box.
    try eq(@as(?f32, null), x.measure(.{ .window_h = 900, .box_h = 700, .at = 300, .start = 300, .end = 100 }));
    try eq(@as(f32, 700), x.tallest);
    // The card opens: the box is shorter and the turn's end is under it.
    const open: TurnAnchor.Layout = .{ .window_h = 900, .box_h = 450, .at = 380, .start = 300, .end = 350, .scrolled = true };
    try eq(@as(?f32, null), x.measure(open));
    try eq(@as(f32, 700), x.tallest);
    // Only as far as the end is reading; the rest is blank space.
    try eq(@as(f32, 50), x.past);
    try eq(@as(?f32, 350), x.followEnd(open));
    // It closes: what was scrolled past stays covered until scrolled back.
    try eq(@as(?f32, null), x.measure(.{ .window_h = 900, .box_h = 700, .at = 350, .start = 300, .end = 100 }));
    try eq(@as(f32, 50), x.past);
    try eq(@as(?f32, null), x.measure(.{ .window_h = 900, .box_h = 700, .at = 290, .start = 300, .end = 100, .scrolled = true }));
    try eq(@as(f32, 0), x.past);
    // Read to the end of a long reply that then shrinks: no blank box.
    _ = x.measure(.{ .window_h = 900, .box_h = 700, .at = 2300, .start = 300, .end = 2300 });
    try eq(@as(f32, 2000), x.past);
    _ = x.measure(.{ .window_h = 900, .box_h = 700, .at = 2300, .start = 300, .end = 100 });
    try eq(@as(f32, 0), x.past);
}

test "a chat opened with its card up gets its text back when the card goes, and a window resize keeps its own height" {
    const eq = std.testing.expectEqual;
    var x: TurnAnchor = .{ .turn = 1 };
    _ = x.measure(.{ .window_h = 900, .box_h = 450, .at = 300, .start = 300, .end = 100 });
    // The box grew by 250 and the layout pulled the text down by as much.
    try eq(@as(?f32, 300), x.measure(.{ .window_h = 900, .box_h = 700, .at = 50, .start = 300, .end = 100 }));
    // 200 pt less window is 200 pt less box, though the last layout was the old window's.
    _ = x.measure(.{ .window_h = 700, .box_h = 700, .at = 300, .start = 300, .end = 100 });
    try eq(@as(f32, 500), x.tallest);
    // Settings hides the chat for a while: nothing was laid out, and the height stands.
    _ = x.measure(.{ .window_h = 700, .box_h = null, .at = 300, .start = null, .end = null });
    try eq(@as(f32, 500), x.tallest);
}

test "rows over a turn that got shorter as its box grew pull nothing down" {
    const eq = std.testing.expectEqual;
    var x: TurnAnchor = .{ .turn = 1 };
    _ = x.measure(.{ .window_h = 900, .box_h = 660, .at = 1300, .start = 1300, .end = 1000 });
    // A panel beside the chat closed: the message box takes one line again,
    // and the rows over the turn 800 pt less.
    try eq(@as(?f32, null), x.measure(.{ .window_h = 900, .box_h = 700, .at = 500, .start = 500, .end = 160 }));
    try eq(@as(f32, 0), x.back);
    // The same, sized for the shorter box: the text came down by the 40.
    x = .{ .turn = 1 };
    _ = x.measure(.{ .window_h = 900, .box_h = 660, .at = 1300, .start = 1300, .end = 1000 });
    try eq(@as(?f32, 500), x.measure(.{ .window_h = 900, .box_h = 700, .at = 460, .start = 500, .end = 160 }));
    try eq(@as(f32, 40), x.back);
}

/// The last row of a live turn, in `c.rects`: where what is written ends
/// and the blank space under it starts.
const turn_end_salt: u64 = 0x7475_726e_5f65_6e64;

/// How far below the box what is written goes on. `below` is the scroll
/// left under it, blank space included; `end` is where the last row ended.
pub fn unreadBelow(below: f32, end: ?f32, box_bottom: f32) f32 {
    const y = end orelse return @max(0, below);
    return std.math.clamp(y - box_bottom, 0, @max(0, below));
}

test "blank space under a short turn is not something left to read" {
    const eq = std.testing.expectEqual;
    try eq(@as(f32, 0), unreadBelow(124, 430, 700));
    try eq(@as(f32, 40), unreadBelow(124, 740, 700));
    try eq(@as(f32, 124), unreadBelow(124, 2000, 700));
    try eq(@as(f32, 300), unreadBelow(300, null, 700));
    try eq(@as(f32, 0), unreadBelow(-3, null, 700));
}

fn rows(c: *ui.Context, a: *App, k: theme.Colors, t: *const tr.Transcript, w: f32, loading: bool, top: f32) Drawn {
    const tweening = a.view.sidebar_tween != null or a.view.split_reveal != null;
    const resizing = c.time < a.view.resize_until;
    const raw_col = columnWidth(w);
    const subagent = for (a.panels.tabs.items) |tab| {
        if (tab.agent) |s| if (&s.transcript == t) break s;
    } else null;
    // A child's tab is in the host panel, which doesn't share the slide.
    const sliding = if (subagent == null) slideColumn(a, w) else null;
    const col = sliding orelse @import("motion_rules.zig").tweenColumnWidth(tweening, raw_col, column_w);
    // The last row clears the status strip over the composer and the fade
    // band above it (`bottom_clearance + TRANSCRIPT_FADE_BAND + 8`); the
    // composer itself is under the scroll, not over it. Its bar shows
    // while it scrolls, as GPUI's overlay rail.
    var st: ui.Style = .{ .grow = 1, .width = .fill, .padding = .{ .top = top, .bottom = bottom_pad }, .align_items = .center, .justify = .end, .follow_end = true };
    if (@hasField(ui.Style, "scrollbar")) st.scrollbar = .{ .overlay = k.faint.alpha(0.5) };
    if (subagent != null) st.justify = .start;
    st.scroll = true;
    st.selectable = true;
    st.direction = .column;
    // The chat these are, for routing a sign-in: the open one's or a pane's.
    const chat_id: ?[]const u8 = if (subagent) |s| s.parent else if (t == &a.transcript) a.selected else for (a.peers.items) |*p| {
        if (&p.transcript == t) break p.id;
    } else null;
    if (subagent == null) if (chat_id) |id| ui.key(c, c.print("scroll-{s}", .{id}));
    const scroll = c.open(st, null);
    // A cached peer is promoted into the focused outlet after its release.
    // Its native text/edit/control IDs must follow the transcript, not the
    // old parent's node position, or the just-created selection vanishes.
    if (subagent) |agent| {
        // A child tab is a revocable surface, not just a slot or document
        // name. A press retained from a closed child must not match the
        // link/control IDs of a replacement (even the same doc reopened).
        // Duplicate opens reuse the live Agent, so its feed and native IDs
        // stay stable until that actual surface is retired.
        const lifetime = @intFromPtr(agent);
        var identity = std.hash.Wyhash.init(0x4348_494c_445f_5549);
        identity.update(agent.parent);
        identity.update(agent.doc);
        identity.update(std.mem.asBytes(&lifetime));
        c.node(scroll).id = identity.final();
    } else if (chat_id) |id| {
        c.node(scroll).id = std.hash.Wyhash.hash(0x5452_414e_5343_5250, id);
    }
    defer ui.end(c);
    var drawn: Drawn = .{ .box = c.node(scroll).id };
    // An arriving line opens a fresh gap between the displayed offset and
    // the bottom. A single trackpad fling can therefore hit the bottom
    // repeatedly. Keep real scroll travel, but discard lower-edge stretch
    // before layout can move the text or start another return spring.
    const pulled_past_end = (c.overscroll.get(drawn.box) orelse 0) > 0;
    if (pulled_past_end) c.overscroll.getPtr(drawn.box).?.* = 0;
    const viewport_chat = if (subagent == null) chat_id else null;
    const restored_position = if (viewport_chat) |id| a.transcriptPosition(id) else null;
    const just_stuck = subagent == null and t == &a.transcript and a.view.stick_end;
    const sent_here = just_stuck and a.view.local_send;
    if (just_stuck) a.view.local_send = false;
    const sent_on = subagent == null and t == &a.transcript and a.view.next_turn;
    if (just_stuck or sent_on) if (restored_position) |position| {
        // An explicit new send wins over the startup viewport restoration.
        position.pending = false;
        position.restored = false;
    };
    const restored_viewport = if (restored_position) |position| position.restored else false;
    const entries_ = t.entries.items;
    const complete = t.complete;
    const streaming = entries_.len > 0 and entries_[entries_.len - 1].status == .streaming;
    if (subagent == null) if (a.view.tool_ui.settles.getPtr(drawn.box)) |s| {
        s.tick(c.time);
        // The fold reserves enough room to keep the answer still as the
        // heading appears. This isn't extra content to scroll through. Stop
        // wheel travel before either the turn or the paragraph can save it,
        // even if a shrinking draft left the end above the bottom padding.
        if (!streaming and !just_stuck and (s.live or s.until > 0)) {
            const following = if (s.live) c.scroll_follow.get(drawn.box) orelse true else s.follow;
            const seen = c.scroll_seen.get(drawn.box) orelse 0;
            const at = c.scroll.get(drawn.box) orelse seen;
            if (at < seen) s.follow = false;
            if (following and at > seen and at <= (c.scroll_max.get(drawn.box) orelse 0) and c.input.key != .page_down) {
                c.scroll.put(c.gpa, drawn.box, seen) catch {};
            }
        }
    };
    // Keep the prompt and current reply near the top, with enough runway
    // below a short turn to position it there. Completed history retains its
    // normal end position until a live turn has established an anchor.
    // A message just sent starts a turn of its own before its row arrives:
    // it is at the top from its first frame on, and nothing moves then.
    const own = if (subagent == null) (if (chat_id) |id| @import("app_send_feedback.zig").own(a, id, t) else null) else null;
    const turn_start: ?usize = blk: {
        if (own != null) break :blk entries_.len;
        if (subagent != null or entries_.len == 0) break :blk null;
        var i = entries_.len;
        while (i > 0) {
            i -= 1;
            if (entries_[i].isHumanPrompt()) break :blk i;
        }
        break :blk entries_.len - 1;
    };
    var anchor: ?*TurnAnchor = null;
    if (turn_start) |i| {
        const turn = turnId(drawn.box, if (own) |p| p.message else entries_[i].id);
        const previous = a.view.reply_anchors.get(drawn.box);
        const session = if (chat_id) |id| @import("workspace.zig").sessionOf(a.sessions.items, id) else null;
        const pending = if (chat_id) |id| @import("app_send_feedback.zig").active(a, id, t) != null else false;
        const live = own != null or streaming or (entries_[entries_.len - 1].role == .user and (sent_here or pending or (session != null and session.?.status == .working)));
        // A later turn can also come whole, from another computer or after a
        // sleep: the page someone has in front of them is held for it too.
        const held = if (previous) |x| x.turn == turn or c.rects.contains(x.turn) else false;
        // The message sent on can be here in the frame that notices it was.
        const landed = sent_on and !c.rects.contains(turn);
        if (!restored_viewport and (live or held)) {
            const slot = a.view.reply_anchors.getOrPut(a.gpa, drawn.box) catch null;
            if (slot) |s| {
                if (!s.found_existing or s.value_ptr.turn != turn) s.value_ptr.* = .{
                    .turn = turn,
                    .index = i,
                    .pending = own == null and (!c.scroll.contains(drawn.box) or followsEnd(c, a, drawn.box) or landed or (s.found_existing and s.value_ptr.next)),
                    .held = own != null,
                    .tallest = if (s.found_existing) s.value_ptr.tallest else 0,
                    .window_h = if (s.found_existing) s.value_ptr.window_h else 0,
                };
                anchor = s.value_ptr;
                if (i > anchor.?.index) anchor.?.pushed_in = c.frame;
                anchor.?.index = i;
                c.node(scroll).style.justify = .start;
            }
        }
    }
    // Only the focused pane has a composer. Put spare height below both
    // histories so their first rows stay level when focus changes. Long
    // histories still follow the end and live turns keep their own anchor.
    if (anchor == null and subagent == null and @import("view_tab_strip_render.zig").paneRowShown(a)) {
        c.node(scroll).style.justify = .start;
        c.node(scroll).style.padding.top = 16;
    }
    // Just sent: past the end, which layout clamps to it, and moving the
    // offset there makes the box follow its end again (`follow_end`).
    if (sent_on) a.view.next_turn = false;
    // Unless it is here already.
    if (sent_on) if (anchor) |x| if (!x.pending) {
        x.next = true;
    };
    if (just_stuck and anchor != null) {
        a.view.stick_end = false;
        const at = c.scroll.get(drawn.box) orelse 0;
        const max = c.scroll_max.get(drawn.box) orelse 0;
        anchor.?.resume_follow = sent_here and (at >= max - 1 or followsEnd(c, a, drawn.box));
        if (own == null) anchor.?.pending = true else anchor.?.held = true;
    } else if (just_stuck or (sent_on and anchor == null)) {
        a.view.stick_end = false;
        const sync = @import("motion_rules.zig").stickEndScroll(c.scroll_max.get(drawn.box));
        c.scroll_follow.put(c.gpa, drawn.box, sync.follow) catch {};
        c.scroll.put(c.gpa, drawn.box, sync.scroll) catch {};
        c.scroll_seen.put(c.gpa, drawn.box, sync.seen) catch {};
    }
    drawn.turn_anchored = anchor != null;
    const turn_end = turnEnd(drawn.box);
    // Where a followed live turn's end is, when the blank space under the
    // turn makes the box scroll further than that.
    var follow_to: ?f32 = null;
    if (anchor) |x| {
        // A card over the message box changes the box's height: the frame
        // after lays the blank space out for it.
        c.node(scroll).layout_dependent = true;
        const seen = c.scroll_seen.get(drawn.box) orelse 0;
        const at = c.scroll.get(drawn.box) orelse seen;
        const view = c.rects.get(drawn.box);
        var l: TurnAnchor.Layout = .{ .window_h = c.size.h, .box_h = null, .at = at, .start = null, .end = null, .scrolled = at != seen };
        if (view) |v| {
            l.box_h = v.h;
            // The transcript body is the scroll box's first child. Measure
            // within it so the previous layout's rubber-band displacement
            // cancels out instead of moving the next frame's follow target.
            const origin = if (c.rects.get(c.peekId(null))) |body| body.y else v.y + top - seen;
            if (c.rects.get(x.turn)) |r| l.start = @max(0, r.y - origin);
            if (c.rects.get(turn_end)) |r| l.end = r.y - origin + top + st.padding.bottom - v.h;
        }
        if (x.frame != c.frame) {
            x.frame = c.frame;
            if (x.measure(l)) |back| if (!x.pending) {
                c.scroll.put(c.gpa, drawn.box, back) catch {};
                c.scroll_seen.put(c.gpa, drawn.box, back) catch {};
            };
        }
        if (x.followEnd(l)) |to| {
            const max = c.scroll_max.get(drawn.box) orelse 0;
            if (to < max - 0.5 or (l.end orelse to) < to - 0.5) follow_to = to;
        }
    }
    if (anchor) |x| if (x.held) {
        const at = c.scroll.get(drawn.box) orelse 0;
        const scrolled = !just_stuck and at != (c.scroll_seen.get(drawn.box) orelse at);
        if (own == null or scrolled) x.held = false else c.scroll_follow.put(c.gpa, drawn.box, false) catch {};
    };
    if (anchor) |target| if (target.pending) {
        const offset = c.scroll.get(drawn.box) orelse 0;
        c.scroll.put(c.gpa, drawn.box, offset) catch {};
        c.scroll_seen.put(c.gpa, drawn.box, offset) catch {};
        c.scroll_follow.put(c.gpa, drawn.box, false) catch {};
    };
    // A new column re-breaks the rows, and the rest of a chat's history can
    // arrive over the turn: what the reader looked at stays.
    var fallback: TranscriptLayout = .{};
    const layout = if (a.view.transcript_layouts.getOrPutValue(a.gpa, drawn.box, .{})) |slot| slot.value_ptr else |_| &fallback;
    const hold = blk: {
        const rules = @import("motion_rules.zig");
        const was = layout.wrap.was(c.frame, col, if (resizing) .resizing else if (tweening) .sliding else .still);
        const viewport = c.rects.get(drawn.box);
        const turn_rect = if (anchor) |x| (if (x.pending) null else c.rects.get(x.turn)) else null;
        const placed = if (anchor) |x| x.placed_in == c.frame else false;
        // Its first line: further down a long answer, what is read there is
        // held instead.
        const in_view = if (viewport) |v| (if (turn_rect) |r| placed or (r.y >= v.y - 1 and r.y < v.y + v.h) else false) else false;
        const following = c.scroll_follow.get(drawn.box) orelse true;
        const pushed = if (anchor) |x| x.pushed_in == c.frame and viewport != null and turn_rect != null else false;
        // Even with a fixed column during a slide, the viewport changes
        // height as the composer moves. Follow the end of this layout.
        const h: rules.RewrapHold = if (following and (pushed or tweening or resizing)) .end else if (pushed) .turn else rules.rewrapHold(was, col, following, in_view);
        // Where the last layout showed it, with what moved the page since.
        const moved = (c.scroll.get(drawn.box) orelse 0) - (c.scroll_seen.get(drawn.box) orelse 0) + (if (anchor) |x| x.back else 0);
        const v = viewport orelse break :blk h;
        c.node(scroll).style.scroll_anchor = switch (h) {
            .none, .end => null,
            .turn => .{ .id = anchor.?.turn, .y = if (placed) top else turn_rect.?.y - v.y - moved },
            // Not a page on its way to a turn, or back to where it was read.
            .place => if ((anchor != null and anchor.?.pending) or (restored_position != null and restored_position.?.pending)) null else .{ .y = -moved },
        };
        break :blk h;
    };
    if (hold == .end) if (anchor) |x| {
        // The previous column's spare height and cap would leave blank
        // space below a shorter answer. Let layout follow its actual end;
        // scroll_tail still brings a short turn to the top.
        x.tallest = 0;
        x.past = 0;
        x.keep = 0;
        follow_to = null;
    };
    const rail_gliding = if (a.view.rail.glide) |g| g.box == drawn.box else false;
    if (subagent == null) {
        const sig = if (streaming) blk: {
            const last_e = &entries_[entries_.len - 1];
            var value: u64 = @as(u64, last_e.parts.items.len) << 32;
            for (last_e.parts.items) |*p| value +%= @as(u64, p.text.items.len) *% 0x9e3779b97f4a7c15;
            break :blk value;
        } else 0;
        const appended = streaming and sig != layout.stream_sig;
        if (appended) layout.last_append = c.time;
        drawn.scroll_node = if (t == &a.transcript and !just_stuck and !tweening and !resizing and
            !rail_gliding and !layout.gliding and (!streaming or c.time - layout.last_append >= glide_seconds))
            scroll
        else
            null;
        if (anchor) |x| if (x.resume_follow) {
            const at = c.scroll.get(drawn.box) orelse 0;
            const end = c.scroll_max.get(drawn.box) orelse at;
            if (!just_stuck and at < (c.scroll_seen.get(drawn.box) orelse at)) {
                x.resume_follow = false;
            } else if (!x.held and !x.pending and appended and layout.stream_sig != 0) {
                // Resume on growth of the placed reply. Opening a complete
                // page of history or a different turn cannot opt us in.
                x.resume_follow = false;
                if (at >= end - 1) c.scroll_follow.put(c.gpa, drawn.box, true) catch {};
            }
        };
        const follow = c.scroll_follow.get(drawn.box) orelse true;
        // A short reply's cap comes from the last layout. Even with reduced
        // motion, measure once more when the reply grows past that cap.
        if (appended and follow) c.animationFrame();
        layout.stream_sig = sig;
        const gliding = layout.gliding;
        layout.gliding = false;
        if (streaming and !a.offscreen and !c.reduced_motion and !just_stuck and !rail_gliding) {
            if (follow and hold == .end) {
                // Uncapped, this layout pins the re-broken end; the glide
                // starts from there in the next.
                _ = c.scroll_cap.remove(drawn.box);
                layout.repin = true;
                c.animationFrame();
            } else if (follow) {
                const max_s = follow_to orelse c.scroll_max.get(drawn.box) orelse 0;
                const seen = c.scroll_seen.get(drawn.box) orelse 0;
                const at = c.scroll.get(drawn.box) orelse seen;
                const landed = !gliding and c.input.scroll_phase == .began and !pulled_past_end and at == max_s;
                if (at > seen and at <= max_s and !landed and c.input.key != .page_down) {
                    // Already following. Wheel and momentum events must not
                    // spend the remaining glide in a single frame. Leave
                    // upward movement, exact edge landings and jumps alone.
                    c.scroll.put(c.gpa, drawn.box, seen) catch {};
                } else if (at > seen) {
                    ui.jump(c, drawn.box, glide_salt, @min(at, max_s));
                    if (at < max_s) c.scroll_seen.put(c.gpa, drawn.box, at) catch {};
                } else if (layout.repin or max_s <= seen) {
                    // When a live thought gives way to a shorter tool row, layout
                    // clamps immediately. The old tween can still be hundreds of
                    // points past the visible edge when the next line arrives.
                    ui.jump(c, drawn.box, glide_salt, max_s);
                }
                layout.repin = false;
                // A separate spring kick on every arriving line makes the
                // whole page pulse. Spread the distance over 100 ms, starting
                // each new target at the current displayed position.
                const step = layout.glideStep(c.frame, c.dt);
                const cap = ui.tweenWithStep(c, drawn.box, glide_salt, max_s, glide_seconds, .linear, step);
                layout.gliding = cap < max_s;
                c.scroll_cap.put(c.gpa, drawn.box, @max(0, cap)) catch {};
            } else {
                // Layout can re-enable follow on this very frame. If new
                // text arrived too, start the glide at the wheel's landing
                // point so we never show the new end and then go backwards.
                const at = c.scroll.get(drawn.box) orelse 0;
                ui.jump(c, drawn.box, glide_salt, at);
                c.scroll_cap.put(c.gpa, drawn.box, at) catch {};
            }
        } else {
            ui.jump(c, drawn.box, glide_salt, follow_to orelse c.scroll_max.get(drawn.box) orelse 0);
            if (follow_to) |to| c.scroll_cap.put(c.gpa, drawn.box, to) catch {} else _ = c.scroll_cap.remove(drawn.box);
        }
    } else if (follow_to) |to| {
        c.scroll_cap.put(c.gpa, drawn.box, to) catch {};
    } else _ = c.scroll_cap.remove(drawn.box);
    if (c.scroll_max.get(drawn.box)) |max| {
        const at = c.scroll.get(drawn.box) orelse 0;
        const end = if (anchor != null) c.rects.get(turn_end) else null;
        // Back from Settings the turn has no layout yet: nothing is known to
        // be below it.
        drawn.from_end = if (c.rects.get(drawn.box)) |v| unreadBelow(max - at, if (end) |r| r.y else null, v.y + v.h) else if (anchor != null) 0 else @max(0, max - at);
    }
    drawn.following = c.scroll_follow.get(drawn.box) orelse true;
    var ticks: std.ArrayList(@import("view_rail.zig").Tick) = .empty;
    const body = ui.div(c).column().w(col).clip();
    defer body.end();
    // Loading does not itself imply work; the session row does, even when
    // no assistant part has arrived yet.
    const scroll_rect = c.rects.get(drawn.box);
    const sel_owner_mod = @import("selection_owner.zig");
    const sel_surface = sel_owner_mod.state(c).surface;
    const saved_pin = sel_owner_mod.pin(c).*;
    const anchor_id: u64 = if (c.selection.anchor) |p| p.id else 0;
    const focus_id: u64 = if (c.selection.focus) |p| p.id else anchor_id;
    const selection_elsewhere = sel_surface != 0 and sel_surface != drawn.box;
    const pin_same_surface = saved_pin.surface == drawn.box;
    const pin_usable = anchor_id != 0 and !selection_elsewhere and pin_same_surface and saved_pin.anchor == anchor_id;
    const need_full_for_selection = !selection_elsewhere and anchor_id != 0 and pin_same_surface and saved_pin.needs_scan;
    // The column's required clip prevents NanoUI's retained-scroll fast
    // path. Keep measured offscreen rows as spacers during wheel scroll,
    // mouse-down, active drag, and completed selection: only the active
    // selection's own row span is pinned while unselected history stays
    // culled. A one-shot scan runs only when an endpoint is offscreen and
    // not yet pinned.
    const cull_offscreen = !need_full_for_selection and (!a.offscreen or tweening or resizing) and !rail_gliding;
    // The clipped column above already precludes shifting a retained scene.
    // Tell paint before it prepares offscreen text for that path.
    if (cull_offscreen) c.retain.virtual_list = true;
    var sel_pin: SelectionPin = .{
        .active = pin_usable and saved_pin.lo_row != 0,
        .lo_row = if (pin_usable) saved_pin.lo_row else 0,
        .hi_row = if (pin_usable) saved_pin.hi_row else 0,
        .scanning = anchor_id != 0 and !selection_elsewhere,
        .anchor_id = anchor_id,
        .focus_id = focus_id,
    };
    // Jump to bottom requests floatMax until layout. Project rows by the
    // actual available travel so the destination is drawn on that frame.
    const requested = c.scroll.get(drawn.box) orelse 0;
    const offset = @min(requested, c.scroll_max.get(drawn.box) orelse requested);
    const previous_offset = c.scroll_seen.get(drawn.box) orelse offset;
    const cull: Cull = .{ .on = cull_offscreen, .loose = tweening or resizing, .sliding = sliding != null, .pad = if (tweening or resizing) 220 else 380, .view = scroll_rect, .col = col, .offset_delta = offset - previous_offset };
    // One pane at a time, so the panes of a split share a frame.
    const turn: [2]u64 = if (a.tabs.layout()) |s| (if (s.zoomed) .{ 0, 1 } else for (s.panes.items, 0..) |pane, ix| {
        const id = pane orelse a.selected orelse continue;
        if (chat_id != null and std.mem.eql(u8, id, chat_id.?)) break .{ ix, s.panes.items.len };
    } else .{ 0, 1 }) else .{ 0, 1 };
    var remeasure: Remeasure = .{ .left = if (c.frame % turn[1] == turn[0]) remeasure_bytes else 0 };
    // A message sent while its turn works is drawn where it arrived, and
    // what the reply gains after it under it (steer_order.zig).
    const steer = &a.view.steer;
    const steer_chat: ?u64 = if (subagent == null) (if (chat_id) |id| steer_order.hash(id) else null) else null;
    if (steer_chat) |chat| steer.observe(chat, entries_);
    const steered = if (steer_chat) |chat| steer.any(chat) else false;
    // Cold-open bottom-anchor estimation (#1496): when opening a long chat at
    // its end before rows have been measured, estimate heights from the bottom
    // up so far-offscreen historical replies stand in as spacers on frame 1.
    var cold_cutoff: usize = 0;
    if (cull.on and anchor == null and (c.scroll_follow.get(drawn.box) orelse true)) {
        if (scroll_rect) |view| {
            const budget = view.h + cull.pad * 2;
            var acc: f32 = 0;
            var idx = entries_.len;
            while (idx > 0) {
                idx -= 1;
                const ent = &entries_[idx];
                const h_est = if (ent.cached_h > 0) ent.cached_h else estimateEntryHeight(ent, col);
                acc += h_est + (if (idx > 0) @as(f32, 16) else 0);
                if (acc > budget) {
                    cold_cutoff = idx;
                    break;
                }
            }
        }
    }
    // What of the open chat's replies can be quoted into its draft.
    var quotable: quote_view.Rows = .{};
    const quote_rows: ?*quote_view.Rows = if (subagent == null and t == &a.transcript) &quotable else null;
    if (streaming) if (chat_id) |id| a.graff_worktree.turnRuns(a.gpa, id);
    const settle = if (subagent == null) settleTurn(c, a, drawn.box, entries_, own != null, turn_end, anchor) else null;
    if (settle) |s| if (s.inset > 0) {
        // Treat used-up space just like a row above the viewport that
        // measured shorter. The scroll and the text move only once.
        const used = s.consumeInset(offset);
        remeasure.above -= used;
        remeasure.total -= used;
        c.node(body.index).style.padding.top = s.inset;
    };
    var place: ?Place = if (settle) |x| (if (replyIn(entries_, x.reply)) |e| .{ .settle = x, .entry = e, .view = scroll_rect } else null) else null;
    var restore_entry_exists = false;
    var restore_entry_rect: ?ui.Rect = null;
    var captured_visible = false;
    const capture_ready = viewport_chat != null and !loading and (if (restored_position) |position| !position.pending else true);
    var turn_node: ?u32 = null;
    defer if (turn_node) |index| {
        if (anchor) |x| {
            c.node(scroll).style.scroll_tail = .{ .index = index, .past = x.past - x.folded_back };
        }
        c.end();
    };
    for (entries_, 0..) |*e, i| {
        if (turn_start != null and i == turn_start.?) {
            turn_node = openTurn(c, drawn.box, e.id);
            if (anchor != null and anchor.?.pending) {
                if (scroll_rect) |viewport| if (c.rects.get(anchor.?.turn)) |r| {
                    const anchored_offset = @max(0, (c.scroll.get(drawn.box) orelse 0) + r.y - viewport.y - top);
                    c.scroll.put(c.gpa, drawn.box, anchored_offset) catch {};
                    c.scroll_seen.put(c.gpa, drawn.box, anchored_offset) catch {};
                    c.scroll_follow.put(c.gpa, drawn.box, false) catch {};
                    anchor.?.pending = false;
                    anchor.?.placed_in = c.frame;
                    c.changed = true;
                };
                if (anchor.?.pending) c.frameIn(0);
            }
        }
        const tail = if (steered and e.role == .user) steer_order.tailAfter(steer, steer_chat.?, entries_, i) else null;
        // After its message, whether that was drawn or is off screen.
        defer if (tail) |x| steerTail(c, a, k, x, entries_, i, chat_id, cull, &remeasure, just_stuck, &sel_pin, quote_rows, settle, if (place) |*p| p else null);
        const parts_len = e.parts.items.len;
        const head_end = if (steered and e.role == .assistant) steer_order.headEnd(steer, steer_chat.?, entries_, i) else parts_len;
        // Everything it has came after the message: nothing in its place.
        if (head_end == 0 and parts_len > 0) continue;
        // `top_gap_for`: every entry's first row opens a turn (`SPACE_LG`).
        if (i > 0) _ = c.leaf(.{ .height = .{ .px = 16 } }, .none, null);
        ui.key(c, c.print("entry-{s}-{s}", .{ chat_id orelse "", e.id }));
        const row_id = c.peekId(null);
        const restore_target = if (restored_position) |position|
            position.pending and position.entry != null and std.mem.eql(u8, position.entry.?, e.id)
        else
            false;
        if (restore_target) {
            restore_entry_exists = true;
            restore_entry_rect = c.rects.get(row_id);
        }
        const row_pinned = sel_pin.isPinned(row_id);
        const quoted = quote_rows != null and quote_view.wants(a, e.id);
        // Steps that close with this message are drawn once more, so the
        // reply's kept height is the one without them.
        const closing = if (settle) |x| x.closes(e.id) else false;
        const can_cull = !row_pinned and !quoted and !restore_target and !closing and (!just_stuck or i + 1 < entries_.len) and !(anchor != null and i == turn_start.?) and e.status != .streaming;
        if (can_cull and i < cold_cutoff and e.cached_h == 0 and c.rects.get(row_id) == null) {
            const est = estimateEntryHeight(e, col);
            _ = c.leaf(.{ .width = .fill, .height = .{ .px = est } }, .none, null);
            sel_pin.noteCulled();
            continue;
        }
        const stand = spacer(c, cull, &remeasure, can_cull, e, &e.cached_h, &e.cached_w, &e.measured_w);
        if (restore_target and restore_entry_rect == null) restore_entry_rect = if (stand) |st_| st_.rect else c.rects.get(row_id);
        if (!captured_visible and capture_ready) {
            const rect = if (stand) |st_| st_.rect else c.rects.get(row_id);
            if (rect) |r| if (scroll_rect) |viewport| {
                if (r.y + r.h > viewport.y and r.y < viewport.y + viewport.h) {
                    const visible_offset = c.scroll.get(drawn.box) orelse 0;
                    const max_offset = c.scroll_max.get(drawn.box) orelse visible_offset;
                    const follow = c.scroll_follow.get(drawn.box) orelse true;
                    a.captureTranscriptPosition(viewport_chat.?, e.id, r.y - viewport.y, visible_offset, max_offset, follow);
                    captured_visible = true;
                }
            };
        }
        if (stand) |st_| {
            sel_pin.noteCulled();
            if (e.isHumanPrompt()) {
                ticks.append(c.alloc(), .{ .entry = i, .top = st_.rect.y - (if (i > 0) @as(f32, 16) else 0) }) catch {};
            }
            if (!st_.probe) continue;
        }
        const probing = stand != null;
        const focusable = if (probing) openProbe(c, row_id, col) else 0;
        defer if (probing) closeProbe(c, focusable);
        const row_start = c.nodes.items.len;
        const keeps_open = if (settle) |x| x.keeps(e.id) else false;
        var at: At = .{ .chat_id = chat_id, .entries = entries_, .index = i, .col = col, .scroll = scroll_rect, .quotes = if (probing) null else quote_rows, .settle = if (probing and !keeps_open) null else settle, .place = if (place) |*x| (if (!probing and x.entry == e) x else null) else null };
        switch (e.role) {
            .user => {
                // Its row starts where the turn's gap does (`top_gap_for`).
                const r = user(c, a, k, e, col, chat_id, subagent == null and !probing);
                if (e.isHumanPrompt() and !probing) ticks.append(c.alloc(), .{ .entry = i, .top = if (r) |x| x.y - (if (i > 0) @as(f32, 16) else 0) else null }) catch {};
            },
            .assistant => if (head_end == parts_len) assistant(c, a, k, e, at) else {
                // Under the reply's own id: its rows keep what they
                // remembered when the message split it.
                at.closes = false;
                assistant(c, a, k, steerPiece(c, e, e.id, 0, head_end) orelse e, at);
            },
            .system => system(c, a, k, e, at),
        }
        if (!probing) sel_pin.observe(c, row_id, row_start);
    }
    // A frame can rebuild the tree more than once before layout. Its rects
    // must be combined with the offset from that layout, not a correction
    // made earlier in the same frame.
    if (restored_position) |position| if (position.pending and !loading and complete and position.alignment_frame != c.frame) {
        if (c.scroll_max.get(drawn.box)) |max_offset| {
            var next_offset: ?f32 = null;
            var follow_end = false;
            var confirm_alignment = false;
            const current = c.scroll.get(drawn.box) orelse 0;
            if (position.at_end) {
                const sync = @import("motion_rules.zig").stickEndScroll(max_offset);
                next_offset = sync.scroll;
                follow_end = sync.follow;
            } else if (!restore_entry_exists) {
                // The saved message disappeared from a complete snapshot;
                // only now use its bounded offset fallback.
                next_offset = @min(position.fallback, max_offset);
            } else if (restore_entry_rect) |rect| {
                if (scroll_rect) |viewport| {
                    next_offset = @max(0, @min(max_offset, current + rect.y - viewport.y - position.inset));
                    confirm_alignment = true;
                }
            }
            if (next_offset) |restored_offset| {
                position.alignment_frame = c.frame;
                c.scroll.put(c.gpa, drawn.box, restored_offset) catch {};
                c.scroll_seen.put(c.gpa, drawn.box, restored_offset) catch {};
                c.scroll_follow.put(c.gpa, drawn.box, follow_end) catch {};
                _ = c.scroll_cap.remove(drawn.box);
                layout.stream_sig = 0;
                // An initial jump can replace estimated spacers with measured
                // rows. Confirm against the resulting layout before handing
                // control back, with a bounded number of frame corrections.
                position.alignment_frames += 1;
                position.aligned_frames = if (@abs(current - restored_offset) <= 1) position.aligned_frames + 1 else 0;
                position.pending = confirm_alignment and position.aligned_frames < 2 and position.alignment_frames < 8;
                c.changed = true;
                if (position.pending) c.frameIn(0);
            } else {
                c.frameIn(0);
            }
        } else {
            c.frameIn(0);
        }
    };
    remeasure.apply(c, drawn.box);
    if (anchor != null and anchor.?.held) {
        c.node(scroll).style.scroll_anchor = .{ .id = anchor.?.turn, .y = top };
    } else if (settle) |x| if (c.time < x.until and !just_stuck and !rail_gliding and !(anchor != null and anchor.?.pending)) {
        const reading: ?u64 = if (if (place) |l| l.found else null) |ix| c.node(ix).id else null;
        if (reading) |id| x.box = id;
        if (if (x.at_end) turn_end else reading) |id| {
            const y = if (x.at_end) ui.tween(c, drawn.box, finish_salt, x.y, glide_seconds, .linear) else x.y;
            c.node(scroll).style.scroll_anchor = .{ .id = id, .y = y };
            c.scroll_follow.put(c.gpa, drawn.box, false) catch {};
        }
        c.animationFrame();
    };
    const trailer_start = c.nodes.items.len;
    // A press above may have brought this pane forward: its transcript is
    // the open chat's from then on, and `t` holds it no more.
    const here = holds(a, t, chat_id);
    if (subagent == null) {
        var pending_count: usize = 0;
        if (chat_id) |id| if (here) for (a.pending_sends.items) |pending| {
            if (!@import("app_send_feedback.zig").visible(pending, id, t)) continue;
            if (pending == own) turn_node = openTurn(c, drawn.box, pending.message);
            if (entries_.len > 0 or pending_count > 0) _ = c.leaf(.{ .height = .{ .px = 16 } }, .none, null);
            ui.key(c, c.print("pending-{s}-{s}", .{ pending.chat, pending.message }));
            const entry = pending.entry();
            _ = user(c, a, k, &entry, col, chat_id, !pending.remote);
            pending_count += 1;
        };
        if (here) @import("view_working.zig").trailer(c, a, k, chat_id, t, col);
        if (anchor != null) {
            const end = c.leaf(.{ .width = .fill, .height = .{ .px = 0 } }, .none, null);
            c.node(end).id = turn_end;
        }
    }
    if (sel_pin.scanning) {
        var trailer_hit = false;
        for (c.nodes.items[trailer_start..]) |n| {
            if (n.id == anchor_id or n.id == focus_id) {
                trailer_hit = true;
                break;
            }
        }
        if (sel_pin.saw_anchor and sel_pin.saw_focus) {
            sel_owner_mod.pin(c).* = .{
                .surface = drawn.box,
                .anchor = anchor_id,
                .focus = focus_id,
                .lo_row = sel_pin.first_row,
                .hi_row = sel_pin.last_row,
                .needs_scan = false,
                .scanned = true,
            };
            if (sel_pin.culled_between) c.changed = true;
        } else if ((sel_pin.saw_anchor or sel_pin.saw_focus) and trailer_hit) {
            sel_owner_mod.pin(c).* = .{
                .surface = drawn.box,
                .anchor = anchor_id,
                .focus = focus_id,
                .lo_row = sel_pin.first_row,
                .hi_row = 0,
                .needs_scan = false,
                .scanned = true,
            };
            if (sel_pin.saw_culled_after_first) c.changed = true;
        } else if (!sel_pin.saw_anchor and !sel_pin.saw_focus and trailer_hit) {
            sel_owner_mod.pin(c).* = .{
                .surface = drawn.box,
                .anchor = anchor_id,
                .focus = focus_id,
                .lo_row = 0,
                .hi_row = 0,
                .needs_scan = false,
                .scanned = true,
            };
        } else if (cull_offscreen) {
            const already_scanned = pin_same_surface and saved_pin.anchor == anchor_id and saved_pin.focus == focus_id and saved_pin.scanned;
            if (!already_scanned) {
                sel_owner_mod.pin(c).* = .{
                    .surface = drawn.box,
                    .anchor = anchor_id,
                    .focus = focus_id,
                    .lo_row = saved_pin.lo_row,
                    .hi_row = saved_pin.hi_row,
                    .needs_scan = true,
                    .scanned = false,
                };
                c.changed = true;
            }
        } else {
            sel_owner_mod.pin(c).* = .{
                .surface = drawn.box,
                .anchor = anchor_id,
                .focus = focus_id,
                .lo_row = 0,
                .hi_row = 0,
                .needs_scan = false,
                .scanned = true,
            };
        }
    }
    if (quote_rows) |q| quote_view.settle(c, a, k, q, t, drawn.box);
    drawn.ticks = ticks.items;
    return drawn;
}

/// The last turn's box, by the message that starts it: the same before and
/// after that message's row arrives.
fn turnId(box: u64, message: []const u8) u64 {
    return std.hash.Wyhash.hash(box, message);
}

/// scroll_tail supplies the room to put a short turn at the top using
/// this layout's viewport. A minimum height from the formerly taller pane
/// would let the wheel scroll into empty space when the composer returns.
/// Keep the node after completion so tool and detail IDs remain stable.
fn openTurn(c: *ui.Context, box: u64, message: []const u8) u32 {
    const node = c.open(.{ .direction = .column, .width = .fill }, null);
    c.node(node).id = turnId(box, message);
    return node;
}

/// Where a reply's words are, noted while it is drawn: which block of it is
/// the first in view while it is written, and that block's box after.
const Place = struct {
    settle: *state.Settle,
    entry: *const tr.Entry,
    view: ?ui.Rect = null,
    found: ?u32 = null,
    picked: bool = false,
    /// Its first steps were met: a message sent meanwhile splits them.
    topped: bool = false,

    /// Steps of it are drawn in the box `id`: its answer is written under
    /// the last of them.
    fn steps(l: *Place, id: u64) void {
        if (!l.topped) l.settle.top = id;
        l.topped = true;
        l.settle.steps = id;
    }

    /// `p`'s words are the nodes from `start` on, their first the column of
    /// its blocks.
    fn note(l: *Place, c: *ui.Context, p: *const tr.Part, start: usize) void {
        if (start >= c.nodes.items.len) return;
        const writing = l.entry.status == .streaming;
        const s = l.settle;
        const part_key = std.hash.Wyhash.hash(0, p.id);
        if (writing) {
            const parts = l.entry.parts.items;
            const first = compact.replyStart(parts, false) orelse return;
            const at = for (parts[first..], first..) |*q, i| {
                if (std.mem.eql(u8, q.id, p.id)) break i;
            } else return;
            if (at == first) {
                s.words = c.nodes.items[start].id;
                s.first = part_key;
            }
        } else if (part_key != s.part) return;
        var child = c.nodes.items[start].first_child;
        var ix: usize = 0;
        while (child != std.math.maxInt(u32)) : (child = c.node(child).next) {
            defer ix += 1;
            if (!writing) {
                if (ix != s.block) continue;
                l.found = child;
                return;
            }
            if (l.picked) return;
            const id = c.node(child).id;
            const rect = c.rects.get(id) orelse continue;
            const view = l.view orelse return;
            if (rect.h <= 0 or rect.y + rect.h <= view.y + 1) continue;
            l.picked = true;
            s.part = part_key;
            s.block = ix;
            s.box = id;
        }
    }
};

/// Whether `t` is still the transcript of `chat`, a split pane's or the open
/// chat's.
fn holds(a: *const App, t: *const tr.Transcript, chat: ?[]const u8) bool {
    for (a.peers.items) |*p| if (&p.transcript == t) return chat != null and std.mem.eql(u8, p.id, chat.?);
    return t == &a.transcript;
}

/// The reply `Settle` calls `reply`, looked for from the end.
fn replyIn(entries_: []const tr.Entry, reply: u64) ?*const tr.Entry {
    if (reply == 0) return null;
    var i = entries_.len;
    while (i > 0) {
        i -= 1;
        if (entries_[i].role == .assistant and state.Settle.replyKey(entries_[i].id) == reply) return &entries_[i];
    }
    return null;
}

fn newestReply(entries_: []const tr.Entry) ?*const tr.Entry {
    var i = entries_.len;
    while (i > 0) {
        i -= 1;
        if (entries_[i].role == .assistant) return &entries_[i];
    }
    return null;
}

/// Whether the box follows its end. For a moment after a turn ends that end
/// is held in place instead (`state.Settle`), which is following it too.
fn followsEnd(c: *ui.Context, a: *const App, box: u64) bool {
    if (c.scroll_follow.get(box) orelse true) return true;
    const s = a.view.tool_ui.settles.getPtr(box) orelse return false;
    if (!s.follow or c.time >= s.until) return false;
    // Not by `scroll_max`, which is a layout behind while the steps fold.
    const view = c.rects.get(box) orelse return false;
    const end = c.rects.get(turnEnd(box)) orelse return false;
    return end.y + bottom_pad <= view.y + view.h + 2;
}

/// The box that ends an anchored turn.
fn turnEnd(box: u64) u64 {
    return std.hash.Wyhash.hash(turn_end_salt, std.mem.asBytes(&box));
}

/// Follows the newest reply across the end of its turn (`state.Settle`): in
/// the frame it ends, whether its steps fold or stay open, and which words
/// keep their place while they do. `sent`: this window just sent a message,
/// which the page goes to.
fn settleTurn(c: *ui.Context, a: *App, box: u64, entries_: []const tr.Entry, sent: bool, turn_end: u64, anchor: ?*TurnAnchor) ?*state.Settle {
    const map = &a.view.tool_ui.settles;
    const last = newestReply(entries_);
    const newest: u64 = if (last) |e| state.Settle.replyKey(e.id) else 0;
    const s = map.getPtr(box) orelse blk: {
        if (last == null or last.?.status != .streaming) return null;
        map.put(a.gpa, box, .{ .reply = newest }) catch return null;
        break :blk map.getPtr(box).?;
    };
    const moves = sent or (anchor != null and anchor.?.pending);
    // A waiting message can go out as the turn ends, or while its steps
    // fold. If the page stays, that turn is seen to its end first.
    const ending = if (!moves and s.reply != newest and (s.live or c.time < s.until)) replyIn(entries_, s.reply) else null;
    const now = if (ending != null and ending.?.status != .streaming) ending else last;
    s.next(if (now) |e| state.Settle.replyKey(e.id) else 0, moves, c.frame);
    const e = now orelse return s;
    const at = c.scroll.get(box) orelse 0;
    const moved = at - (c.scroll_seen.get(box) orelse at);
    // A long list of steps can fill the window without a scroll. Only pin
    // it for someone who actually moved through the turn while it ran.
    if (!s.live or moves) s.scrolled = false else if (moved != 0) s.scrolled = true;
    if (e.status == .streaming) {
        s.live = true;
        s.kept = false;
        s.until = 0;
        return s;
    }
    if (s.live) {
        s.live = false;
        s.frame = c.frame;
        if (moves) {
            // Its reader goes to a message as it ends.
            s.kept = true;
            s.next(s.reply, true, c.frame);
            return s;
        }
        const view = c.rects.get(box) orelse return s;
        // Drawn while it ran, in the layout before this frame: someone may
        // be reading it.
        if (s.box == 0) return s;
        const reading: ?ui.Rect = if (c.rects.get(s.box)) |r| (if (r.y < view.y + view.h and r.y + r.h > view.y) r else null) else null;
        s.follow = c.scroll_follow.get(box) orelse true;
        const compact_mode = a.settings.get(.transcript_compact_mode);
        if (compact_mode and !compact.defaultWorkOpen(e.parts.items, false)) {
            // What was read is not the reply but text before more steps: it
            // folds away with them.
            const parts = e.parts.items;
            const start = compact.replyStart(parts, false) orelse return s;
            if (std.hash.Wyhash.hash(0, parts[start].id) != s.first) return s;
            if (c.rects.get(s.top)) |steps| if (c.rects.get(s.words)) |first| {
                s.kept = if (reading != null)
                    state.keepStepsAboveAnswer(steps.y - view.y, at, first.y - steps.y)
                else
                    s.scrolled and steps.y < view.y + view.h;
                s.folds_in = c.frame;
                const before_heading = first.y - part_gap - answer_rule;
                s.steps_h = if (c.rects.get(s.steps)) |own| @max(0, before_heading - own.y) else 0;
                // Hold the paragraph after a deliberate scroll, even in a
                // first turn. The anchor can now scroll back the full fold.
                if (s.scrolled and !s.follow and at > 0 and !s.kept and reading != null) {
                    s.inset += @max(0, before_heading - steps.y - at);
                }
            };
        }
        const end = c.rects.get(turn_end);
        // At the very end the end stays, as it does for any chat that
        // follows it; without an end to hold, following it is enough.
        s.at_end = s.follow and (if (end) |r| r.y + bottom_pad >= view.y + view.h - 2 else true);
        // Completion can land while the last block is still below the
        // viewport. Its end is a valid anchor even before that block appears.
        if (if (s.at_end) end == null else reading == null) return s;
        // Room to scroll by the heading that can come over the answer.
        if (anchor) |x| {
            x.past += answer_heading;
            x.keep = x.past;
        }
        s.y = (if (s.at_end) end.?.y else reading.?.y) - view.y - moved;
        if (s.at_end and moved >= 0) {
            // The heading may change height when work folds. Finish in
            // viewport coordinates so the last line keeps its trajectory.
            const target = @min(s.y, view.h - bottom_pad);
            ui.jump(c, box, finish_salt, if (c.reduced_motion) target else s.y);
            s.y = target;
        } else if (s.at_end) ui.jump(c, box, finish_salt, s.y);
        s.until = c.time + state.Settle.hold;
        s.late = false;
        return s;
    }
    if (s.until == 0) return s;
    if (c.time >= s.until) {
        s.until = 0;
        if (s.follow and s.folds_in != 0) if (anchor) |x| {
            if (at < (x.start orelse 0) - 1) {
                x.folded_back = x.start.? - at;
                c.scroll_follow.put(c.gpa, box, true) catch {};
            }
        };
        // Still at the end: it follows it again.
        if (s.follow and at >= (c.scroll_max.get(box) orelse 0) - 1) c.scroll_follow.put(c.gpa, box, true) catch {};
    } else if (s.frame != c.frame) {
        s.frame = c.frame;
        // Scrolled: from here the words are held, not the end, since a
        // message that lands now has an end of its own.
        if (s.at_end and moved != 0) if (c.rects.get(box)) |view| if (c.rects.get(s.box)) |r| {
            s.at_end = false;
            s.y = r.y - view.y;
        };
        s.y -= moved;
    }
    return s;
}

const SelectionPin = struct {
    active: bool = false,
    lo_row: u64 = 0,
    hi_row: u64 = 0,
    in_span: bool = false,
    scanning: bool = false,
    anchor_id: u64 = 0,
    focus_id: u64 = 0,
    first_row: u64 = 0,
    last_row: u64 = 0,
    saw_anchor: bool = false,
    saw_focus: bool = false,
    saw_culled_after_first: bool = false,
    culled_between: bool = false,

    fn isPinned(self: *SelectionPin, row_id: u64) bool {
        if (!self.active or self.lo_row == 0) return false;
        if (row_id == self.lo_row) self.in_span = true;
        const pinned = self.in_span;
        if (self.hi_row != 0 and row_id == self.hi_row) self.in_span = false;
        return pinned;
    }

    fn noteCulled(self: *SelectionPin) void {
        if (self.scanning and self.first_row != 0) self.saw_culled_after_first = true;
    }

    fn observe(self: *SelectionPin, c: *const ui.Context, row_id: u64, start_ix: usize) void {
        if (!self.scanning) return;
        var hit = false;
        for (c.nodes.items[start_ix..]) |n| {
            if (n.id == self.anchor_id) {
                self.saw_anchor = true;
                hit = true;
            }
            if (n.id == self.focus_id) {
                self.saw_focus = true;
                hit = true;
            }
        }
        if (hit) {
            if (self.first_row == 0) {
                self.first_row = row_id;
            } else if (self.saw_culled_after_first) {
                self.culled_between = true;
            }
            self.last_row = row_id;
        }
    }
};

/// What decides whether a row off screen is drawn or stood in for.
const Cull = struct {
    on: bool,
    /// The column is changing width: a remembered height still stands in.
    loose: bool,
    /// It is the sidebar's slide that changes it.
    sliding: bool,
    pad: f32,
    view: ?ui.Rect,
    col: f32,
    /// Rects belong to the preceding layout. Project them through this
    /// wheel delta so a large jump mounts its destination immediately.
    offset_delta: f32 = 0,
};

/// How much of the history one frame measures again after a slide, in
/// bytes of text: a fraction of a 120 Hz frame even when none of it is in
/// the text caches. Always at least a row, however long.
const remeasure_bytes: usize = 1536;

/// Rows the slide stood in for still have the height of another width.
/// Mounting them all in the frame it ends in costs the whole history at
/// once (seconds, in a split of long chats), so they are measured a few a
/// frame, out of sight, and each spacer then takes its exact height.
const Remeasure = struct {
    left: usize,
    started: bool = false,
    /// A pane may measure one row beside the viewport whoever's turn it is.
    near: bool = true,
    /// Rows still to measure: another frame follows.
    pending: bool = false,
    /// What this frame's new heights add over the viewport, and in all.
    above: f32 = 0,
    total: f32 = 0,

    /// The reader's place: what grew over the viewport moves the offset by
    /// as much, before the layout that has the new heights. A box at its
    /// end follows it there by itself.
    fn apply(self: *const Remeasure, c: *ui.Context, box: u64) void {
        if (self.pending) c.animationFrame();
        if (self.total == 0 and self.above == 0) return;
        if (c.scroll_max.getPtr(box)) |max| max.* = @max(0, max.* + self.total);
        if (c.scroll_follow.get(box) orelse true) {
            // Rows measured again are not text arrived: a live reply's
            // glide moves by as much at once, so the end stays in view.
            if (c.scroll_cap.getPtr(box)) |cap| {
                cap.* = @max(0, cap.* + self.total);
                ui.jump(c, box, glide_salt, cap.*);
            }
            return;
        }
        if (c.scroll.getPtr(box)) |at| at.* = @max(0, at.* + self.above);
        if (c.scroll_seen.getPtr(box)) |seen| seen.* = @max(0, seen.* + self.above);
    }
};

/// What stands in for a row: where it is, and whether the row itself is
/// to be drawn out of sight (`openProbe`) for its height.
const Stand = struct { rect: ui.Rect, probe: bool = false };

fn probeKey(c: *ui.Context, row_id: u64) []const u8 {
    return c.print("measure-{x}", .{row_id});
}

/// Where a row is laid out for its height alone: the column's width, no
/// place among the rows, and nothing in the viewport. `control`: its text
/// is nobody's to select, and VoiceOver reads the rows alone. The Tab order
/// is as it was before it (`closeProbe`, with what this returns).
fn openProbe(c: *ui.Context, row_id: u64, col: f32) usize {
    ui.key(c, probeKey(c, row_id));
    _ = c.open(.{ .direction = .column, .width = .{ .px = col }, .absolute = true, .offset = .{ .x = 0, .y = -1e6 }, .clip = true, .control = true }, null);
    return c.focusable_ids.items.len;
}

fn closeProbe(c: *ui.Context, focusable: usize) void {
    c.end();
    c.focusable_ids.shrinkRetainingCapacity(focusable);
}

/// For the row keyed just before: its last rect when it is off screen and
/// a spacer of its remembered height stands in for it, else null with the
/// row still to draw. `h`, `w` and `m` are what the row remembers (an
/// entry's `cached_h`, `cached_w` and `measured_w`): its last height, the
/// column that height is for, and the column it was last drawn in (0 under
/// a spacer, -1 under one a slide drew, whose height may be old after it).
fn spacer(c: *ui.Context, cull: Cull, remeasure: *Remeasure, settled: bool, e: *const tr.Entry, h: *f32, w: *f32, m: *f32) ?Stand {
    const row_id = c.peekId(null);
    const prev = c.rects.get(row_id);
    if (prev) |r| if (r.h > 0 and m.* > 0) {
        h.* = r.h;
        w.* = m.*;
    };
    const width_ok = @abs(w.* - cull.col) <= 1.0;
    const old = !width_ok and !cull.loose and m.* < 0;
    if (cull.on and settled and h.* > 0 and (width_ok or cull.loose or old)) {
        if (cull.view) |view| if (prev) |r| {
            const skip = @import("motion_rules.zig").skipOffscreenRow;
            const top = r.y - cull.offset_delta;
            const end = view.y + view.h;
            if (skip(true, top, top + r.h, view.y, end, if (old) 0 else cull.pad)) {
                // At the row's place in the tree either way: `peekId` of the
                // probe is the id `openProbe` gives it.
                const probe = old and probeRow(c, cull, remeasure, row_id, e, h, w, m, top < view.y, !skip(true, top, top + r.h, view.y, end, cull.pad));
                if (!old) m.* = if (cull.sliding) -1 else 0;
                _ = c.leaf(.{ .width = .fill, .height = .{ .px = h.* } }, .none, null);
                return .{ .rect = r, .probe = probe };
            }
        };
    }
    m.* = cull.col;
    return null;
}

/// Whether the row is to be drawn out of sight this frame. Once two frames
/// agree on its height (some content settles in its second) the row takes
/// it instead. One `near` the viewport doesn't wait for the pane's turn.
fn probeRow(c: *ui.Context, cull: Cull, remeasure: *Remeasure, row_id: u64, e: *const tr.Entry, h: *f32, w: *f32, m: *f32, above: bool, near: bool) bool {
    const id = c.peekId(probeKey(c, row_id));
    const started = c.rects.get(id);
    if (started) |now| if (c.prev_rects.get(id)) |before| {
        if (now.h > 0 and now.h == before.h and @abs(now.w - cull.col) <= 1.0) {
            remeasure.total += now.h - h.*;
            if (above) remeasure.above += now.h - h.*;
            h.* = now.h;
            w.* = cull.col;
            m.* = 0;
            return false;
        }
    };
    remeasure.pending = true;
    if (started != null) return true;
    if (near and remeasure.near) {
        remeasure.near = false;
        return true;
    }
    if (remeasure.left == 0) return false;
    var bytes: usize = 64;
    for (e.parts.items) |*p| bytes += p.text.items.len;
    if (bytes > remeasure.left and remeasure.started) {
        // Nothing after it jumps ahead this frame.
        remeasure.left = 0;
        return false;
    }
    remeasure.started = true;
    remeasure.left -|= bytes;
    return true;
}

/// A reply's parts `[start, end)` as an entry of this frame's to draw.
fn steerPiece(c: *ui.Context, e: *const tr.Entry, id: []const u8, start: usize, end: usize) ?*const tr.Entry {
    const p = c.alloc().create(tr.Entry) catch return null;
    p.* = steer_order.piece(e, id, start, end);
    return p;
}

/// Under a message sent while its turn worked: what the reply gained
/// after it, a row of its own with the gap of one.
fn steerTail(c: *ui.Context, a: *App, k: theme.Colors, t: steer_order.Tail, entries_: []tr.Entry, user_ix: usize, chat_id: ?[]const u8, cull: Cull, remeasure: *Remeasure, just_stuck: bool, sel_pin: *SelectionPin, quote_rows: ?*quote_view.Rows, settle: ?*state.Settle, place: ?*Place) void {
    if (t.start >= t.end) return;
    const owner = &entries_[t.owner];
    const message = entries_[user_ix].id;
    _ = c.leaf(.{ .height = .{ .px = 16 } }, .none, null);
    ui.key(c, c.print("entry-{s}-{s}-after-{s}", .{ chat_id orelse "", owner.id, message }));
    const row_id = c.peekId(null);
    const row_pinned = sel_pin.isPinned(row_id);
    const at_end = user_ix + 1 == entries_.len;
    const quoted = quote_rows != null and quote_view.wants(a, owner.id);
    const closing = if (settle) |x| x.closes(owner.id) else false;
    const stand = spacer(c, cull, remeasure, !row_pinned and !quoted and !closing and (!just_stuck or !at_end) and owner.status != .streaming, owner, &t.cut.cached_h, &t.cut.cached_w, &t.cut.measured_w);
    if (stand) |st| {
        sel_pin.noteCulled();
        if (!st.probe) return;
    }
    const probing = stand != null;
    const focusable = if (probing) openProbe(c, row_id, cull.col) else 0;
    defer if (probing) closeProbe(c, focusable);
    const row_start = c.nodes.items.len;
    const piece = steerPiece(c, owner, c.print("{s}~{s}", .{ owner.id, message }), t.start, t.end) orelse return;
    const closes = t.end == owner.parts.items.len;
    const keeps_open = if (settle) |x| x.keeps(owner.id) else false;
    assistant(c, a, k, piece, .{ .chat_id = chat_id, .entries = entries_, .index = t.owner, .col = cull.col, .scroll = cull.view, .closes = closes, .last = closes and at_end, .quotes = if (probing) null else quote_rows, .settle = if (probing and !keeps_open) null else settle, .place = if (place) |x| (if (!probing and x.entry == owner) x else null) else null });
    if (!probing) sel_pin.observe(c, row_id, row_start);
}

/// A prompt's bubble; where it was last laid out.
fn user(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, col: f32, chat_id: ?[]const u8, allow_motion: bool) ?ui.Rect {
    if (e.peer()) |message| return peerMessage(c, a, k, e, message);
    const wrap = ui.div(c).column().wFull().itemsEnd();
    defer wrap.end();
    const hovered = wrap.hovered();
    if (c.hot == c.node(wrap.index).id) c.cursor_hand = false;
    {
        const bubble = ui.div(c).column().maxW(col * 0.8).bg(k.user_bubble).rounded(16).px(16).py(10).gap(6);
        defer bubble.end();
        if (allow_motion) if (a.send_motion) |*m| {
            if (c.reduced_motion or c.reduce_motion) {
                a.send_motion = null;
            } else if (chat_id != null and std.mem.eql(u8, e.id, &m.message) and std.hash.Wyhash.hash(0, chat_id.?) == m.chat) {
                const left = m.remaining(c.time);
                c.node(bubble.index).style.transform = .{ .e = -12 * left, .f = 14 * left };
                c.animationFrame();
            }
        };
        const st = kit.style(c, 14, 22, .{ .wrap = true, .color = k.text });
        var sent_quotes_drawn = false;
        for (e.parts.items) |*p| switch (p.kind) {
            .text => {
                const parsed = attachment_refs.parse(c.alloc(), p.text.items) catch attachment_refs.Parsed{ .text = p.text.items };
                var shown_text = parsed.text;
                var projected: ?[]u8 = null;
                if (!sent_quotes_drawn and e.prompt_quotes.len > 0) {
                    projected = (@import("app_quotes.zig").displayText(c.alloc(), parsed.text, e.prompt_quotes) catch null) orelse null;
                    if (projected) |value| {
                        shown_text = value;
                        sent_quotes_drawn = true;
                        sentQuoteChips(c, a, k, e.prompt_quotes, chat_id);
                    }
                }
                if (shown_text.len > 0) {
                    ui.key(c, c.print("user-text-{s}-{s}-{x}", .{ chat_id orelse "", p.id, std.hash.Wyhash.hash(0, shown_text) }));
                    ui.text(c, shown_text, st);
                }
                for (parsed.paths, parsed.kinds, 0..) |path, kind, index| {
                    ui.key(c, c.print("user-attachment-{s}-{d}", .{ p.id, index }));
                    switch (kind) {
                        .image => sentAttachment(c, a, k, chat_id, c.node(wrap.index).id, path),
                        .file => sentFile(c, k, path),
                    }
                }
            },
            .image => attachment(c, k, .document, p.text.items),
            else => {},
        };
    }
    lane(c, a, k, e, hovered, .{ .right = true });
    return c.rects.get(c.node(wrap.index).id);
}

fn peerMessage(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, message: @import("peer_message.zig").Message) ?ui.Rect {
    const box = ui.div(c).column().wFull().gap(6);
    defer box.end();
    const header = ui.div(c).row().control();
    ui.text(c, c.print("Agent message · {s}", .{message.sender}), .{ .size = 11, .weight = .medium, .color = k.muted });
    header.end();
    // Coordination is not a right-aligned human prompt. Keep its body
    // selectable, while the sender label is not part of cross-message Copy.
    @import("view_markdown.zig").markdown(c, k, message.body, &a.view.copy_feedback);
    lane(c, a, k, e, box.hovered(), .{});
    return c.rects.get(c.node(box.index).id);
}

fn sentQuoteChips(c: *ui.Context, a: *App, k: theme.Colors, refs: []const @import("requests.zig").PromptQuote, chat_id: ?[]const u8) void {
    const chat = chat_id orelse return;
    const st = kit.style(c, 12, 16, .{ .color = k.muted });
    const row = ui.div(c).column().wFull().gap(4).itemsStart();
    defer row.end();
    for (refs, 0..) |ref, i| {
        ui.key(c, c.print("sent-quote-{s}-{d}", .{ ref.entry, i }));
        // One line, as the draft's chip shows it (view_quotes.strip).
        const text = @import("view_rail.zig").truncatePreview(c.alloc(), ref.text, 240);
        const label = c.print("Show quoted passage: {s}", .{text});
        const chip = ui.div(c).row().h(28).maxW(280).pr(8).gap(6).itemsCenter().rounded(8).border(k.border).borderW(1).bg(k.hover).control();
        defer chip.end();
        const body = @import("view_tooltip.zig").on(ui.div(c).row().h(26).pl(8).gap(6).itemsCenter().rounded(7), k, .{ .text = "Go to the quoted passage" });
        defer body.end();
        if (@import("control_behavior.zig").activate(c, body, k, label, true, false)) {
            @import("view_quotes.zig").showSource(c, a, chat, .{ .entry = ref.entry, .part = ref.part, .nth = ref.nth }, ref.text, false, 0);
        }
        icons.icon(c, .@"chat-round-line", 12, k.muted, 0);
        kit.ellipsisText(c, text, if (c.hot == c.node(body.index).id) kit.style(c, 12, 16, .{ .color = k.text }) else st, 240);
    }
}

fn sentAttachment(c: *ui.Context, a: *App, k: theme.Colors, chat_id: ?[]const u8, picture_group: u64, path: []const u8) void {
    const viewer = @import("view_image_zoom.zig");
    const tiles = @import("view_composer_attachments.zig");
    const name = @import("app_attachments.zig").displayName(path);
    const image = attachment_images.get(a, chat_id, path);
    const bytes: []const u8 = if (image) |loaded| attachment_images.tileBytes(loaded) else "";
    const tile = ui.div(c).column().w(56).gap(2).control();
    defer tile.end();
    {
        const thumb = ui.div(c).row().size(56, 56).center().rounded(8).border(k.border).bg(k.hover).clip();
        defer thumb.end();
        tiles.picture(c, k, c.print("{s}:{s}", .{ chat_id orelse "", path }), name, bytes);
        if (image) |loaded| if (loaded.status == .ready) {
            const leaf = c.nodes.items.len - 1;
            if (c.nodes.items[leaf].content == .image) {
                const picture = @import("preview_focus.zig").action(c, @intCast(leaf), k, c.print("Enlarge {s}", .{name}));
                const origin: viewer.Origin = .{ .node = @intCast(leaf), .radius = 8, .group = picture_group };
                viewer.observe(c, a, chat_id, loaded, origin);
                if (picture or thumb.clicked()) viewer.open(c, a, chat_id, loaded, origin);
            }
        };
    }
    kit.ellipsisText(c, name, .{ .size = 10, .line_height = 12, .color = k.muted }, 56);
}

/// A file sent with a prompt (#436): its name on a quiet chip, never a
/// picture to decode. The file stays on the chat's host, so the chip only
/// names it; it is not a button.
fn sentFile(c: *ui.Context, k: theme.Colors, path: []const u8) void {
    const name = @import("app_attachments.zig").displayName(path);
    const chip = ui.div(c).row().h(28).maxW(280).px(8).gap(6).itemsCenter().rounded(8).border(k.border).borderW(1).bg(k.hover);
    defer chip.end();
    c.addA11y(chip.index, .static_text, c.print("Attached file {s}", .{name}), "", false, true);
    icons.icon(c, .document, 12, k.muted, 0);
    kit.ellipsisText(c, name, kit.style(c, 12, 16, .{ .color = k.text }), 248);
}

/// `format_timestamp`: "Jul 1, 3:45 PM", `offset_s` from UTC.
pub fn formatTimestamp(buf: []u8, ms: i64, offset_s: i64) []const u8 {
    const accounts = @import("accounts.zig");
    const at = ms + offset_s * 1000;
    const day = accounts.monthDay(@divFloor(at, 86_400_000));
    const in_day = @mod(at, 86_400_000);
    const h = @divFloor(in_day, 3_600_000);
    const m = @divFloor(@mod(in_day, 3_600_000), 60_000);
    const h12: u64 = @intCast(if (@mod(h, 12) == 0) 12 else @mod(h, 12));
    return std.fmt.bufPrint(buf, "{s} {d}, {d}:{d:0>2} {s}", .{ accounts.month_names[day.month - 1], day.day, h12, @as(u64, @intCast(m)), if (h < 12) "AM" else "PM" }) catch "";
}

test "a message's timestamp reads as the GPUI app's" {
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("Jan 1, 12:00 AM", formatTimestamp(&b, 0, 0));
    // 2026-07-01 15:45 UTC.
    try std.testing.expectEqualStrings("Jul 1, 3:45 PM", formatTimestamp(&b, 1782920700000, 0));
    try std.testing.expectEqualStrings("Jul 1, 11:45 PM", formatTimestamp(&b, 1782920700000, 8 * 3600));
    try std.testing.expectEqualStrings("Jul 2, 12:05 AM", formatTimestamp(&b, 1782920700000 + 20 * 60_000, 8 * 3600));
}

/// Whether the pointer is in the padding the last row carries under it: the
/// clearance that takes it down behind the composer, which nothing there
/// occludes (`bottom_pad`). A menu or the picker over it does.
fn underLastRow(c: *ui.Context, a: *const App, row: ?ui.Rect, scroll: ?ui.Rect) bool {
    const r = row orelse return false;
    const pane = scroll orelse return false;
    const m = c.input.mouse;
    if (@import("view.zig").menuKeepsKeys(a) or a.view.account_menu) return false;
    return m.x >= pane.x and m.x < pane.x + pane.w and m.y >= r.y + r.h and m.y < c.size.h;
}

/// The same trailing answer drives the divider, copy range and follow-up hint.
/// A failed turn can include text after its diagnostic.
fn completedAnswer(e: *const tr.Entry) ?usize {
    const start = compact.finalAnswerPart(e) orelse return null;
    for (e.parts.items[0..start]) |p| if (p.kind == .@"error") return null;
    return start;
}

pub fn canFollowUp(a: *App) bool {
    const chat = a.selected orelse return false;
    const items = a.transcript.entries.items;
    if (items.len == 0 or a.selectedStatus() != .idle) return false;
    const last = items.len - 1;
    // A message steering a run can precede the visible answer but follow
    // its owner in storage. Only count the part drawn after that message.
    if (items[last].role == .user) {
        const tail = steer_order.tailAfter(&a.view.steer, steer_order.hash(chat), items, last) orelse return false;
        if (tail.start >= tail.end) return false;
        const piece = steer_order.piece(&items[tail.owner], "", tail.start, tail.end);
        return completedAnswer(&piece) != null;
    }
    return completedAnswer(&items[last]) != null;
}

fn interrupted(e: *const tr.Entry) bool {
    if (e.status != .aborted) return false;
    for (e.parts.items) |p| {
        if (p.kind == .@"error" or (p.kind == .input and !p.resolved)) return false;
    }
    return true;
}

fn replyElapsed(c: *ui.Context, a: *App, e: *const tr.Entry) ?f32 {
    const arrival = a.transcript.arrival orelse return null;
    const rows_ = a.transcript.entries.items;
    if (rows_.len == 0 or e != &rows_[rows_.len - 1]) return null;
    c.animationFrame();
    c.frameIn(1.0 / 120.0);
    return @floatCast(@max(0, (c.time - arrival.started) * 1000));
}

const Lane = struct {
    right: bool = false,
    interrupted: bool = false,
    answer_start: ?usize = null,
    last: bool = false,
    width: f32 = 0,
};

/// Reserve the same 32 points even when hovering reveals a timestamp.
fn lane(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, hovered: bool, opts: Lane) void {
    var l = ui.div(c).row().wFull().h(@import("view_working.zig").action_height).pt(8).gap(8).itemsCenter().control();
    defer l.end();
    if (replyElapsed(c, a, e)) |ms| {
        const alpha = veil.arrivalOpacity((ms - veil.actions_start_ms) / veil.actions_fade_ms);
        // Reserve the row, but keep its controls out of the tab order until visible.
        if (alpha <= 0.01) return;
        l = l.opacity(alpha);
    }
    if (opts.right) l = l.justifyEnd();
    if (opts.interrupted) {
        const status = ui.div(c).row().gap(6).itemsCenter();
        defer status.end();
        const mark = ui.div(c).row().size(16, 16).center().roundedFull().bg(k.muted.alpha(0.12));
        icons.icon(c, .minus, 12, k.muted, 0);
        mark.end();
        ui.text(c, "Response interrupted", kit.style(c, 12, 18, .{ .color = k.muted }));
    }
    // A follow-up changes where the button appears, never what it copies.
    const answer = opts.answer_start != null;
    const latest = opts.last and answer;
    if (!hovered and !latest) return;
    if (e.created_ms != 0 and !opts.interrupted and (!latest or opts.width >= 260)) {
        const buf = c.alloc().alloc(u8, 32) catch return;
        ui.text(c, formatTimestamp(buf, e.created_ms, @import("accounts.zig").localOffset(e.created_ms)), .{ .size = 12, .line_height = 12 * 1.618, .color = k.metadata(0.55) });
    }
    const parts = e.parts.items[opts.answer_start orelse 0 ..];
    if (!answer) {
        for (parts) |*p| {
            if (p.kind == .text and std.mem.trim(u8, p.text.items, " \t\r\n").len > 0) break;
        } else return;
    }
    const clicked = if (latest and opts.width >= 120)
        copyAnswerButton(c, k, &a.view.copy_feedback)
    else
        kit.copyButton(c, k, &a.view.copy_feedback, .{ .icon = 14, .tip = .{ .text = if (answer) "Copy answer" else "Copy message" } });
    if (!clicked) return;
    var text: std.ArrayList(u8) = .empty;
    for (parts) |*p| if (p.kind == .text and p.text.items.len != 0) {
        if (text.items.len > 0) text.appendSlice(c.alloc(), "\n\n") catch return;
        text.appendSlice(c.alloc(), p.text.items) catch return;
    };
    c.clipboard.write(c.clipboard.ctx, text.items);
}

fn copyAnswerButton(c: *ui.Context, k: theme.Colors, feedback: *kit.CopyFeedback) bool {
    const label = "Copy answer";
    const b = kit.pressFeedback(ui.div(c).row().h(24).px(6).gap(5).itemsCenter().rounded(6).hover(k.hover).control());
    defer b.end();
    const clicked = @import("control_behavior.zig").activate(c, b, k, label, true, false);
    const id = c.node(b.index).id;
    if (clicked) feedback.confirm(c, id);
    const copied = feedback.shown(c, id);
    const color = if (copied) k.success_muted else k.muted;
    icons.icon(c, if (copied) .check else .copy, 14, color, 0);
    ui.text(c, label, kit.style(c, 12, 18, .{ .color = color }));
    return clicked;
}

/// Where an entry is: its chat, its place among the entries, the column.
const At = struct {
    chat_id: ?[]const u8,
    entries: []const tr.Entry,
    index: usize,
    col: f32,
    /// The scroll box as last laid out.
    scroll: ?ui.Rect = null,
    /// Whether the row ends its reply. One split by a message sent while
    /// it worked (steer_order.zig) ends in the piece under the last such
    /// message: only that piece has the answer's heading and the lane.
    closes: bool = true,
    /// The transcript's last row, though its entry isn't the last one.
    last: bool = false,
    /// Where its replies' text is noted, to be quoted from. Null for a row
    /// drawn out of sight for its height (`openProbe`): it is nowhere to go.
    quotes: ?*quote_view.Rows = null,
    /// The chat's last reply around the end of its turn, and where that
    /// reply's words are noted.
    settle: ?*state.Settle = null,
    place: ?*Place = null,

    /// The reply the row is of, or a piece of.
    fn reply(at: At) []const u8 {
        return at.entries[at.index].id;
    }
};

fn assistant(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, at: At) void {
    const last = at.last or at.index + 1 == at.entries.len;
    if (at.quotes) |q| q.next();
    const col = ui.div(c).column().wFull();
    defer col.end();
    const hovered = col.hovered() or (last and underLastRow(c, a, c.rects.get(c.node(col.index).id), at.scroll));
    if (c.hot == c.node(col.index).id) c.cursor_hand = false;
    // Its parts 12 apart; the lane right under the last (the row's
    // `strip`, with no gap of its own).
    const parts_box = ui.div(c).column().wFull().gap(part_gap);
    const start = if (at.closes) completedAnswer(e) else null;
    const answer: Answer = .{ .part = if (start) |i| &e.parts.items[i] else null };
    if (a.settings.get(.transcript_compact_mode))
        compactParts(c, a, k, e, at, answer)
    else
        partRows(c, a, k, e, e.parts.items, at, last, answer);
    if (e.status == .streaming and e.parts.items.len == 0) ui.text(c, "Working…", .{ .size = 12, .color = k.muted });
    parts_box.end();
    if (e.status != .streaming and at.closes) {
        // What the turn changed, once, under its last reply.
        @import("view_turn_work.zig").line(c, a, k, at.entries, at.index, at.chat_id);
        lane(c, a, k, e, hovered, .{
            .interrupted = interrupted(&at.entries[at.index]),
            .answer_start = start,
            .last = last,
            .width = at.col,
        });
    }
}

/// The part a finished reply's answer starts at, which a divider heads,
/// and whether the divider says how long the turn worked (compact mode's
/// work line already does).
const Answer = struct {
    part: ?*const tr.Part,
    label: bool = true,
};

/// Parts as rows: tool calls and reasoning folded into groups, the rest
/// one row each. `auto` lets a streaming reply's tail group open itself.
fn partRows(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, parts: []const tr.Part, at: At, auto: bool, answer: Answer) void {
    const buf = c.alloc().alloc(tools.Run, parts.len) catch {
        ui.text(c, "Unable to render reply: out of memory", .{ .size = 12, .color = k.danger });
        return;
    };
    const runs = tools.runs(buf, parts);
    const chat = if (at.chat_id) |cid| a.findChat(cid) else null;
    const cwd = if (chat) |ch| ch.cwd else null;
    const ba_on = a.settings.get(.design_before_after_enabled);
    // The turn's latest todo is its live checklist card, drawn under its
    // group rather than folded into it (as an app call is).
    const live_todo: ?[]const u8 = if (@import("activity_card.zig").liveTodo(e.parts.items)) |i| e.parts.items[i].id else null;
    const paired_runs = c.alloc().alloc(bool, runs.len) catch return;
    @memset(paired_runs, false);
    var skip: usize = 0;
    for (runs, 0..) |r, ri| {
        if (skip > 0) {
            skip -= 1;
            continue;
        }
        if (paired_runs[ri]) continue;
        const p = &parts[r.start];
        ui.key(c, c.print("run-{s}-{s}", .{ e.id, p.id }));
        if (r.group) {
            // ACP often creates its answer placeholder before its first
            // text chunk. An empty placeholder must not hide live work.
            const tail = e.status == .streaming and auto and for (parts[r.end..]) |next| {
                if (next.kind != .text or std.mem.trim(u8, next.text.items, " \t\r\n").len > 0) break false;
            } else true;
            // A call that ships an app stays its own row, with its "Open
            // app", directly below the group; the group holds the rest.
            const run = parts[r.start..r.end];
            const held = c.alloc().alloc(tr.Part, run.len) catch return;
            const apps = c.alloc().alloc(tr.Part, run.len) catch return;
            const split = tools.splitApps(held, apps, run);
            const todo = holdOut(split.held, live_todo);
            if (todo.rest.len > 0) group(c, a, k, e, todo.rest, tail, at.chat_id);
            for (split.apps) |*app| {
                ui.key(c, c.print("app-row-{s}-{s}", .{ e.id, app.id }));
                treeRow(c, a, k, e, app, true, at.chat_id);
            }
            if (todo.held) |plan| {
                ui.key(c, c.print("checklist-row-{s}-{s}", .{ e.id, plan.id }));
                @import("view_tool_tree.zig").checklistCard(c, a, k, e, &plan, at.chat_id);
            }
            continue;
        }
        if (p.kind == .image and ba_on) {
            var match_ri: ?usize = null;
            var match_caption: []const u8 = "";
            var look = ri + 1;
            while (look < runs.len) : (look += 1) {
                if (paired_runs[look]) continue;
                const nr = runs[look];
                if (nr.group) continue; // allow intervening tool groups between Before & After captures
                const np = &parts[nr.start];
                if (np.kind == .tool or np.kind == .reasoning) continue;
                if (np.kind == .image) {
                    if (before_after.matchPair(p.text.items, np.text.items)) |caption| {
                        match_ri = look;
                        match_caption = caption;
                    }
                }
                break;
            }
            if (match_ri) |mri| {
                const np = &parts[runs[mri].start];
                before_after.drawPair(c, a, k, at.chat_id, before_after.cardId(at.chat_id, e.id, p.id, np.id), p.path, p.text.items, np.path, np.text.items, match_caption, at.col);
                paired_runs[mri] = true;
                continue;
            }
        }
        if (p.kind == .image and reply_images.resolve(c.alloc(), cwd, p.path) != null) {
            var items_buf: [image_gallery.max_items]image_gallery.Item = undefined;
            var n: usize = 0;
            var j = ri;
            while (j < runs.len and n < image_gallery.max_items) : (j += 1) {
                if (runs[j].group) break;
                const cand = &parts[runs[j].start];
                if (cand.kind != .image) break;
                if (reply_images.resolve(c.alloc(), cwd, cand.path) == null) break;
                if (j > ri and ba_on and j + 1 < runs.len and !runs[j + 1].group) {
                    const next_cand = &parts[runs[j + 1].start];
                    if (next_cand.kind == .image and before_after.matchPair(cand.text.items, next_cand.text.items) != null) break;
                }
                items_buf[n] = .{ .path = cand.path, .caption = cand.text.items };
                n += 1;
            }
            if (n >= 2) {
                image_gallery.draw(c, a, k, at.chat_id, image_gallery.cardId(at.chat_id, e.id, p.id, n), items_buf[0..n], at.col);
                skip = n - 1;
                continue;
            }
        }
        part(c, a, k, e, p, at, answer);
    }
}

/// `parts` without the part whose id is `id` (the turn's live todo), and
/// that part; `parts` is a frame copy, reordered in place.
fn holdOut(parts: []tr.Part, id: ?[]const u8) struct { rest: []tr.Part, held: ?tr.Part } {
    const want = id orelse return .{ .rest = parts, .held = null };
    for (parts, 0..) |p, i| if (std.mem.eql(u8, p.id, want)) {
        const held = p;
        std.mem.copyForwards(tr.Part, parts[i .. parts.len - 1], parts[i + 1 ..]);
        return .{ .rest = parts[0 .. parts.len - 1], .held = held };
    };
    return .{ .rest = parts, .held = null };
}

pub fn streamMarkdown(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, p: *const tr.Part, chat_id: ?[]const u8) void {
    var text: []const u8 = p.text.items;
    if (e.role == .assistant and p.kind == .text) {
        if (@import("browser_caption.zig").leading(text)) |caption| {
            const row = ui.div(c).row().wFull().gap(6).itemsCenter();
            defer row.end();
            icons.icon(c, .globe, 13, k.muted, 0);
            ui.text(c, caption.label, .{ .size = 12, .color = k.muted, .wrap = true });
            text = caption.rest;
            if (text.len == 0) return;
        }
    }
    const part_id = state.key(chat_id, e.id, p.id);
    const live = e.status == .streaming;
    const use_veil = !a.offscreen and !c.reduced_motion and !c.reduce_motion and (live or a.view.tool_ui.veils.isFading(part_id));
    var instant: veil.RowVeil = .{};
    const elapsed = if (e.parts.items.len > 0 and p == &e.parts.items[e.parts.items.len - 1]) replyElapsed(c, a, e) else null;
    if (elapsed) |ms| {
        // A stream already drawn by the ordinary veil owns its fade
        // through completion. Never restart it on the final upsert.
        const arrival = &a.transcript.arrival.?;
        if (use_veil) arrival.streamed = true;
        if (!arrival.streamed) instant.elapsed_ms = ms;
    }
    const row_veil = if (use_veil)
        a.view.tool_ui.veils.getOrCreate(a.gpa, part_id, live and elapsed == null and p.text.items.len > 64, c.time * 1000.0)
    else if (instant.elapsed_ms != null)
        &instant
    else
        null;
    const markdown = @import("view_markdown.zig");
    if (e.role == .assistant and e.status == .complete and p.kind == .text) {
        markdown.withCommandBlocks(c, k, text, a, chat_id, row_veil);
    } else {
        markdown.withStreamKey(c, k, text, a, chat_id, row_veil, live, part_id);
    }
    if (!live and use_veil and row_veil != null) {
        a.view.tool_ui.veils.pruneSettled(a.gpa, part_id);
    }
}

fn part(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, p: *const tr.Part, at: At, answer: Answer) void {
    switch (p.kind) {
        .text => {
            const start = c.nodes.items.len;
            defer if (at.quotes) |q| q.note(c, at.entries[at.index].id, p.id, start);
            if (answer.part == p) {
                const box = ui.div(c).column().wFull();
                defer box.end();
                answerHeading(c, k, e, answer.label);
                words(c, a, k, e, p, at);
            } else words(c, a, k, e, p, at);
        },
        .tool => treeRow(c, a, k, e, p, true, at.chat_id),
        .@"error" => errorPart(c, a, k, e, p, at),
        .image => @import("view_reply_images.zig").draw(c, a, k, at.chat_id, p.path, p.text.items, null),
        .visual => @import("view_visual.zig").draw(c, a, k, e, p),
        .artifact => @import("view_artifact.zig").draw(c, a, k, e, p),
        .delegation => attachment(c, k, .widget, "Delegated to a subagent"),
        .input => {
            // The stored part still records the request for history and sync;
            // a resolved question is no longer an actionable transcript chip.
            if (p.resolved) return;
            // The card above the box already says it.
            if (@import("app_question.zig").isApproval(p.questions)) return;
            const q = if (p.questions.len > 0) p.questions[0] else null;
            const label = if (q) |x| x.label() else "Question";
            @import("view_question.zig").chip(c, k, label, p.resolved, at.col);
        },
        else => {},
    }
}

fn words(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, p: *const tr.Part, at: At) void {
    const start = c.nodes.items.len;
    streamMarkdown(c, a, k, e, p, at.chat_id);
    if (at.place) |place| place.note(c, p, start);
}

/// Above a finished reply's answer (GPUI's `final_answer` heading): a thin
/// divider, 12 points over the answer, under a muted "Worked for …" (or
/// "Final answer") unless compact mode's work line already says it.
fn answerHeading(c: *ui.Context, k: theme.Colors, e: *const tr.Entry, label: bool) void {
    // A single untimed text reply has no work to separate from its answer.
    // Keep the divider after a compact work line, even when its label is hidden.
    if (label and e.parts.items.len == 1 and compact.workedSecs(e) == null) return;
    const h = ui.div(c).column().wFull().pb(12).control();
    defer h.end();
    if (label) {
        const l = ui.div(c).row().wFull().pt(8).pb(12);
        defer l.end();
        var buf: [48]u8 = undefined;
        const text = if (compact.workedSecs(e)) |s| compact.workedFor(&buf, s) else "Final answer";
        ui.text(c, c.print("{s}", .{text}), kit.style(c, 13, 18, .{ .color = k.muted }));
    }
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
}

/// Compact mode (GPUI's `compact_shell`): the turn's thinking, tool calls
/// and the narration between them stay visible while the turn runs, then
/// fold behind one line. Finished work can be opened again. Saved views
/// stay rows after it; questions, errors and
/// the reply keep their places.
fn compactParts(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, at: At, answer_in: Answer) void {
    const items = e.parts.items;
    const reply = compact.replyStart(items, e.status == .streaming);
    var work: std.ArrayList(tr.Part) = .empty;
    var views: std.ArrayList(tr.Part) = .empty;
    var first: ?usize = null;
    // The turn's latest todo stays in sight as its checklist card, after
    // the work line, rather than folded behind it.
    const live_todo = @import("activity_card.zig").liveTodo(items);
    var plan: ?*const tr.Part = null;
    for (items, 0..) |*p, i| if (compact.isWork(i, p, reply)) {
        if (first == null) first = i;
        if (live_todo == i) {
            plan = p;
            continue;
        }
        // Read-only copies: the rows draw from them this frame only.
        (if (compact.isView(p)) &views else &work).append(c.alloc(), p.*) catch return;
    };
    var answer = answer_in;
    answer.label = work.items.len == 0;
    // Steps left open under a finished turn: all of it stays as it was.
    const kept = work.items.len > 0 and if (at.settle) |s| s.keeps(at.reply()) else false;
    if (kept) answer.part = null;
    const chat = if (at.chat_id) |cid| a.findChat(cid) else null;
    const cwd = if (chat) |ch| ch.cwd else null;
    const ba_on = a.settings.get(.design_before_after_enabled);
    const paired_items = c.alloc().alloc(bool, items.len) catch return;
    @memset(paired_items, false);
    var skip: usize = 0;
    for (items, 0..) |*p, i| {
        if (skip > 0) {
            skip -= 1;
            continue;
        }
        if (paired_items[i]) continue;
        if (compact.isWork(i, p, reply)) {
            if (i != first.?) continue;
            if (work.items.len > 0) {
                ui.key(c, c.print("work-{s}", .{e.id}));
                workLine(c, a, k, e, work.items, at);
            }
            if (!kept) afterWork(c, a, k, e, views.items, plan, at, answer);
            continue;
        }
        ui.key(c, c.print("part-{s}-{s}", .{ e.id, p.id }));
        if (p.kind == .image and ba_on) {
            var match_i: ?usize = null;
            var match_caption: []const u8 = "";
            var look = i + 1;
            while (look < items.len) : (look += 1) {
                if (paired_items[look]) continue;
                const np = &items[look];
                if (compact.isWork(look, np, reply)) continue;
                if (np.kind == .image) {
                    if (before_after.matchPair(p.text.items, np.text.items)) |caption| {
                        match_i = look;
                        match_caption = caption;
                    }
                }
                break;
            }
            if (match_i) |mi| {
                const np = &items[mi];
                before_after.drawPair(c, a, k, at.chat_id, before_after.cardId(at.chat_id, e.id, p.id, np.id), p.path, p.text.items, np.path, np.text.items, match_caption, at.col);
                paired_items[mi] = true;
                continue;
            }
        }
        if (p.kind == .image and reply_images.resolve(c.alloc(), cwd, p.path) != null) {
            var items_buf: [image_gallery.max_items]image_gallery.Item = undefined;
            var n: usize = 0;
            var j = i;
            while (j < items.len and n < image_gallery.max_items) : (j += 1) {
                const cand = &items[j];
                if (compact.isWork(j, cand, reply) or cand.kind != .image) break;
                if (reply_images.resolve(c.alloc(), cwd, cand.path) == null) break;
                if (j > i and ba_on and j + 1 < items.len and !compact.isWork(j + 1, &items[j + 1], reply)) {
                    const next_cand = &items[j + 1];
                    if (next_cand.kind == .image and before_after.matchPair(cand.text.items, next_cand.text.items) != null) break;
                }
                items_buf[n] = .{ .path = cand.path, .caption = cand.text.items };
                n += 1;
            }
            if (n >= 2) {
                image_gallery.draw(c, a, k, at.chat_id, image_gallery.cardId(at.chat_id, e.id, p.id, n), items_buf[0..n], at.col);
                skip = n - 1;
                continue;
            }
        }
        part(c, a, k, e, p, at, answer);
    }
    if (kept) afterWork(c, a, k, e, views.items, plan, at, answer);
}

/// What stays in sight under a turn's folded steps: its saved views and its
/// checklist.
fn afterWork(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, views: []const tr.Part, plan: ?*const tr.Part, at: At, answer: Answer) void {
    if (views.len > 0) partRows(c, a, k, e, views, at, false, answer);
    if (plan) |todo| {
        ui.key(c, c.print("checklist-row-{s}-{s}", .{ e.id, todo.id }));
        @import("view_tool_tree.zig").checklistCard(c, a, k, e, todo, at.chat_id);
    }
}

/// The compact work line: a group's header that says what's running while
/// the turn works, then "Worked for …" once it has.
fn workLine(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, work: []const tr.Part, at: At) void {
    const legacy = c.print("{s}#work", .{e.id});
    const key = c.print("{s}/{s}", .{ at.chat_id orelse "", legacy });
    const live = e.status == .streaming;
    const live_key = c.print("{s}/live", .{key});
    const settled_key = c.print("{s}/settled", .{key});
    // A resumed turn starts a fresh live phase. Choices made while running
    // must not pin the completed work open; reopening it afterwards is local
    // to the settled phase. Legacy keys still work for loaded history.
    if (live) {
        for ([_][]const u8{ key, legacy, settled_key }) |old_key| {
            if (a.view.groups.fetchRemove(old_key)) |kv| a.gpa.free(kv.key);
        }
    } else {
        if (a.view.groups.fetchRemove(live_key)) |kv| a.gpa.free(kv.key);
    }
    const override = if (live) live_key else settled_key;
    const settle: ?*const state.Settle = at.settle;
    const kept = if (settle) |s| s.keeps(at.reply()) else false;
    const default_open = kept or (compact.defaultWorkOpen(e.parts.items, live) and
        // Steps a message came after have their answer under it.
        (at.closes or compact.defaultWorkOpen(at.entries[at.index].parts.items, live)));
    const choice = a.view.groups.get(override);
    var open = choice orelse if (live) true else (a.view.groups.get(key) orelse a.view.groups.get(legacy) orelse default_open);
    if (!open and at.quotes != null and quote_view.opens(a, at.entries[at.index].id, work)) {
        a.view.toggleGroup(a.gpa, override, open);
        open = true;
    }
    const box = ui.div(c).column().wFull();
    defer box.end();
    const settled = if (live) null else compact.workedSecs(e);
    const lb = c.alloc().alloc(u8, 160) catch return;
    const label = if (settled) |s| compact.workedFor(lb, s) else workLabel(c, lb, work, live);
    // Only words so far: there is nothing to say of them and nothing to
    // fold, so the line and the divider under it keep their room, empty,
    // until the first step.
    const bare = live and label.len == 0;
    if (bare) {
        open = true;
        _ = c.leaf(.{ .height = .{ .px = 26 } }, .none, null);
    } else {
        const h = kit.pressFeedback(ui.div(c).row().wFull().h(26).gap(6).pr(4).itemsCenter().rounded(4).clip().control().hover(k.wash(0.04)));
        defer h.end();
        const hot = h.hovered();
        if (@import("control_behavior.zig").activate(c, h, k, label, true, open)) a.view.toggleGroup(a.gpa, override, open);
        const slot = ui.div(c).row().size(22, 18).center();
        @import("view_tool_rows.zig").chevron(c, k, open, 14);
        slot.end();
        const max_title_w = @import("motion_rules.zig").toolGroupTitleCap(at.col, 28, 8);
        const title_slot = ui.div(c).row().grow().w(0).clip();
        const ink = workedForInk(k, hot);
        const st = kit.style(c, ink.size, ink.line, .{ .color = ink.color });
        if (settled != null) {
            kit.fadeText(c, label, st, max_title_w);
        } else {
            // Thinking belongs to the piece the reply is still writing.
            const active = live and for (work) |p| {
                if ((p.kind == .reasoning and at.closes) or (p.kind == .tool and !p.resolved)) break true;
            } else false;
            @import("view_tool_rows.zig").title(c, k, label, work, active, hot, max_title_w);
        }
        title_slot.end();
        if (open and !live and !default_open) if (e.first_text_ms) |ms| {
            var buf: [32]u8 = undefined;
            const detail = c.print("First text {s}", .{@import("tool_rows.zig").workTime(&buf, ms)});
            const style = kit.style(c, kit.type_caption, 18, .{ .tabular = true, .color = k.muted });
            if (c.text.width(label, st) + 6 + c.text.width(detail, style) <= max_title_w) ui.text(c, detail, style);
        };
    }
    const fold_id = state.key(at.chat_id, key, "compact-fold");
    if (settle) |s| if (!open) {
        // A later message closes them at once: it is what moves the page.
        if (s.closes(at.reply())) _ = a.view.tool_ui.folds.remove(fold_id);
        // Close from the steps' own height: the reply that was written under
        // them is a row of its own now.
        if (at.closes and s.folds_in == c.frame and s.reply == state.Settle.replyKey(at.reply())) if (a.view.tool_ui.folds.getPtr(fold_id)) |f| if (f.open) {
            f.natural = s.steps_h;
            f.from = s.steps_h;
            f.target = s.steps_h;
            f.started = c.time - 1;
        };
    };
    const estimate = 12 + @as(f32, @floatFromInt(work.len)) * 32;
    const fold = a.view.tool_ui.fold(a.gpa, fold_id, open, if (a.view.tool_ui.folds.contains(fold_id)) 0 else estimate, c.time, c.reduced_motion);
    const is_animating = fold.animating(c.time, c.reduced_motion);
    if (!open and !is_animating) return;
    var viewport = ui.div(c).column().wFull().clip();
    if (is_animating and fold.natural > 0) viewport = viewport.h(fold.height(c.time, c.reduced_motion));
    defer viewport.end();
    const body = ui.div(c).column().wFull().pt(8).gap(12);
    defer body.end();
    if (live) if (at.place) |place| place.steps(c.node(body.index).id);
    @import("view_tool_tree.zig").rememberHeight(c, a, fold_id, body.index);
    if (is_animating) c.animationFrame();
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = if (bare) null else k.border }, .none, null);
    // Retain the rows throughout a manual close, including the frames
    // after the disclosure has switched to its closed state.
    const as_live = live or (if (settle) |s| s.asLive(at.reply(), c.time) else false);
    const mode: WorkRows = if (as_live) .live else if (!default_open and choice != null and compact.shortWork(e)) .details else .grouped;
    workRows(c, a, k, e, work, at, mode, fold_id);
}

/// The settled work line, "Worked for 17m 31s": it closes the work above a
/// reply, so it sits under the reply's 15-point words, at the 13 points the
/// detailed transcript's own "Worked for" label uses, in the muted colour
/// (the text colour while the pointer is on it, as a control's label).
pub const WorkedForInk = struct { size: f32, line: f32, color: ui.Color };
pub fn workedForInk(k: theme.Colors, hovered: bool) WorkedForInk {
    return .{ .size = kit.type_body, .line = 18, .color = if (hovered) k.text else k.muted };
}

test "the settled work line sits under the reply's size, muted until pointed at" {
    const k = theme.builtin(true);
    const rest = workedForInk(k, false);
    try std.testing.expect(rest.size < 15);
    try std.testing.expectEqual(@as(f32, 13), rest.size);
    try std.testing.expect(std.meta.eql(rest.color, k.muted));
    try std.testing.expect(std.meta.eql(workedForInk(k, true).color, k.text));
}

fn workLabel(c: *ui.Context, lb: []u8, work: []const tr.Part, live: bool) []const u8 {
    var has_tools = false;
    for (work) |p| if (p.kind == .tool) {
        has_tools = true;
        break;
    };
    if (!has_tools) return tools.desktopLabel(lb, work, live);
    var filtered = std.ArrayList(tr.Part).empty;
    for (work) |p| if (p.kind == .tool) {
        filtered.append(c.alloc(), p) catch return tools.desktopLabel(lb, work, live);
    };
    return tools.desktopLabel(lb, filtered.items, live);
}

const WorkRows = enum { live, grouped, details };

/// When the checklist changes, its previous snapshot moves back into
/// the work list. Don't insert that row above text already being read.
/// Compact the frame's copy only. History and disclosures keep every call.
fn liveToolRows(parts: []tr.Part) []const tr.Part {
    var n: usize = 0;
    for (parts, 0..) |*p, i| {
        if (p.tool == .todo and p.todo_items.len != 0 and p.resolved and !p.is_error) continue;
        if (i != n) parts[n] = p.*;
        n += 1;
    }
    return parts[0..n];
}

fn workRows(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, work: []const tr.Part, at: At, mode: WorkRows, fold_id: u64) void {
    const buf = c.alloc().alloc(tools.Run, work.len) catch {
        ui.text(c, "Unable to render reply: out of memory", .{ .size = 12, .color = k.danger });
        return;
    };
    const runs = tools.runs(buf, work);
    var tool_run_count: usize = 0;
    var has_non_reasoning = false;
    for (work) |p| {
        if (p.kind != .reasoning) has_non_reasoning = true;
    }
    for (runs) |r| {
        if (!r.group) continue;
        for (work[r.start..r.end]) |p| {
            if (p.kind == .tool) {
                tool_run_count += 1;
                break;
            }
        }
    }
    for (runs) |r| {
        const p = &work[r.start];
        ui.key(c, c.print("run-{s}-{s}", .{ e.id, p.id }));
        if (!r.group) {
            part(c, a, k, e, p, at, .{ .part = null });
            continue;
        }
        var tool_parts = std.ArrayList(tr.Part).empty;
        for (work[r.start..r.end]) |item| {
            if (item.kind == .tool) tool_parts.append(c.alloc(), item) catch return;
        }
        if (tool_parts.items.len == 0) {
            // The first answer byte joins the live work list. Removing the
            // leading reasoning here can drop several screens in one frame.
            // Keep it above the answer until the normal end-of-turn fold.
            const leading = mode == .live and r.start == 0;
            if (!has_non_reasoning or leading) {
                const thoughts = ui.div(c).column().wFull().pl(28).gap(6);
                defer thoughts.end();
                for (work[r.start..r.end]) |*tp| {
                    if (tp.kind == .reasoning and tp.text.items.len > 0) {
                        streamMarkdown(c, a, k, e, tp, at.chat_id);
                    }
                }
            }
            continue;
        }
        // Preserve only an already displayed run. A chat first opened with
        // multiple runs keeps its compact groups, as does settled history.
        const tree = @import("view_tool_tree.zig");
        const anchor = tree.groupAnchor(tool_parts.items);
        const individual = mode == .live and blk: {
            const id = state.key(at.chat_id, e.id, anchor);
            const fold = a.view.tool_ui.folds.getPtr(fold_id) orelse break :blk tool_run_count == 1;
            if (tool_run_count == 1) fold.live_rows = id;
            break :blk fold.live_rows == id;
        };
        if (mode == .details or individual) {
            // Show reopened steps in the same order as when they arrived.
            const visible = if (individual) liveToolRows(tool_parts.items) else tool_parts.items;
            if (visible.len == 0) continue;
            ui.key(c, c.print("work-tools-{s}-{s}", .{ e.id, anchor }));
            tree.rows(c, a, k, e, visible, at.chat_id);
        } else {
            group(c, a, k, e, tool_parts.items, false, at.chat_id);
        }
    }
    if (mode == .details) @import("view_tool_tree.zig").groupFooter(c, a, k, e, work, at.chat_id);
}

/// The current desktop renders expanded results in the task tree itself.
fn group(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, parts: []const tr.Part, tail: bool, parent: ?[]const u8) void {
    @import("view_tool_tree.zig").group(c, a, k, e, parts, tail, parent);
}

fn treeRow(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, p: *const tr.Part, last: bool, parent: ?[]const u8) void {
    @import("view_tool_tree.zig").row(c, a, k, e, p, last, parent);
}

/// An opened edit: its hunks as the Changes pane draws them, numbers,
/// markers and syntax colors (`ToolDetail::Diff`).
pub fn editDiff(c: *ui.Context, k: theme.Colors, p: *const tr.Part, new: []const u8) void {
    const f = @import("tool_diff.zig").file(c.alloc(), p.path, p.diff_old, new) catch return;
    if (f.hunks.len == 0) return;
    ui.key(c, c.print("edit-diff-{s}", .{p.id}));
    const box = ui.div(c).column().wFull().py(4).clip();
    defer box.end();
    @import("view_diffs.zig").body(c, k, &f);
}

/// A thinned edit's files, one row each: its icon, path and counts
/// (`ToolDetail::Stats`).
pub fn statRows(c: *ui.Context, k: theme.Colors, stats: []const tr.Stat) void {
    const box = ui.div(c).column().wFull().py(4);
    defer box.end();
    const mono: ui.TextStyle = .{ .size = 12, .mono = true, .color = k.faint };
    for (stats) |s| {
        const r = ui.div(c).row().wFull().h(18).gap(8).itemsCenter();
        defer r.end();
        file_icons.icon(c, s.path, false, k.dark, 14);
        {
            const path = ui.div(c).row().grow().w(0).clip();
            defer path.end();
            ui.text(c, s.path, mono);
        }
        var st = mono;
        st.color = k.success;
        ui.text(c, c.print("+{d}", .{s.additions}), st);
        st.color = k.danger;
        ui.text(c, c.print("−{d}", .{s.deletions}), st);
    }
}

fn toolIcon(p: *const tr.Part) icons.Name {
    return @import("view_tool_tree.zig").toolIcon(p);
}

test "tool rows use the GPUI transcript's original Harness SVGs" {
    const cases = .{
        .{ tr.ToolKind.exec, icons.Name.terminal },
        .{ tr.ToolKind.readFile, icons.Name.document },
        .{ tr.ToolKind.applyPatch, icons.Name.document },
        .{ tr.ToolKind.writeFile, icons.Name.@"document-add" },
        .{ tr.ToolKind.editFile, icons.Name.pen },
        .{ tr.ToolKind.search, icons.Name.magnifer },
        .{ tr.ToolKind.glob, icons.Name.@"folder-with-files" },
        .{ tr.ToolKind.webFetch, icons.Name.global },
        .{ tr.ToolKind.webSearch, icons.Name.global },
        .{ tr.ToolKind.todo, icons.Name.checklist },
        .{ tr.ToolKind.mcp, icons.Name.widget },
    };
    inline for (cases) |case| {
        const p: tr.Part = .{ .id = &.{}, .kind = .tool, .tool = case[0] };
        try std.testing.expectEqual(case[1], toolIcon(&p));
    }
    for ([_][]const u8{ "Agent", "Waiting on" }) |label| {
        for ([_]tr.ToolKind{ .unknown, .mcp }) |kind| {
            const p: tr.Part = .{ .id = &.{}, .kind = .tool, .tool = kind, .chip = label };
            try std.testing.expectEqual(icons.Name.bot, toolIcon(&p));
        }
    }
}

fn firstLine(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, '\n') orelse s.len];
}

fn limitLines(s: []const u8, n: usize) []const u8 {
    var count: usize = 0;
    for (s, 0..) |ch, i| if (ch == '\n') {
        count += 1;
        if (count == n) return s[0..i];
    };
    return s;
}

/// An error part: a typed sign-in error's reconnect card, else the chip.
fn errorPart(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, p: *const tr.Part, at: At) void {
    const row_id = c.print("{s}#{s}", .{ e.id, p.id });
    // Harness-generated; the chip is one line.
    const message = singleLine(c, p.text.items);
    // The chat moved on: a person's message after this error.
    const later = for (at.entries[at.index + 1 ..]) |x| {
        if (x.role == .user) break true;
    } else false;
    if (p.reauth == null) if (p.error_class) |class| return classCard(c, a, k, at.chat_id, row_id, class, message, later, at.col);
    const provider = p.reauth orelse return errorChip(c, a, k, at.chat_id, message, at.col);
    @import("view_reauth.zig").card(c, a, k, .{ .chat_id = at.chat_id, .row_id = row_id, .message = message, .provider = provider, .later_activity = later, .col = at.col });
}

/// `single_line`: every run of whitespace as one space, none at the ends.
fn singleLine(c: *ui.Context, s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeAny(u8, s, " \t\r\n\x0b\x0c");
    while (it.next()) |w| {
        if (out.items.len > 0) out.append(c.alloc(), ' ') catch return s;
        out.appendSlice(c.alloc(), w) catch return s;
    }
    return out.items;
}

pub fn noticeChip(c: *ui.Context, feedback: *kit.CopyFeedback, k: theme.Colors, label: []const u8, message: []const u8) Notice {
    const box = Notice.begin(c, k, 0, .warning);
    Notice.heading(c, k, feedback, label, message);
    Notice.diagnostic(c, k, message);
    return box;
}

/// `error_chip`: the message wraps; a refusal the provider account fixes says
/// so in the label, and with a chat to route it carries its button under the
/// message: "Log in" (`sign_in_for_chat`) or "Update key" (`update_key_for_chat`).
fn errorChip(c: *ui.Context, a: *App, k: theme.Colors, chat_id: ?[]const u8, message: []const u8, col: f32) void {
    // The ChatGPT plan's own limit has its plan-usage card in the GPUI app,
    // never "Log in".
    const notice = run_errors.restartNotice(message);
    const problem = if (notice != null or run_errors.isPlanUsageLimit(message)) null else run_errors.providerProblem(message);
    const outer = ui.div(c).column().wFull().py(4);
    defer outer.end();
    const closed = notice == null and problem == null and run_errors.connectionClosed(message);
    const label = if (notice) |n| n.label() else if (problem) |p| p.label() else if (closed) "Connection closed" else "Error";
    const kind: Notice.Kind = if (notice != null) .restart else if (problem) |p| switch (p) {
        .signed_out => .sign_in,
        .limit_reached => .limit,
        .key_rejected => .key,
    } else if (closed) .connection else .warning;
    const chip = Notice.begin(c, k, col, kind);
    defer chip.end();
    Notice.heading(c, k, &a.view.copy_feedback, label, message);
    Notice.diagnostic(c, k, message);
    const p = problem orelse return;
    const id = chat_id orelse return;
    const r = ui.div(c).row().wFull().pt(10).control();
    defer r.end();
    if (@import("view_reauth.zig").primary(c, k, p.actionLabel())) switch (p) {
        .key_rejected => @import("app_reauth.zig").updateKeyForChat(a, id),
        else => @import("app_reauth.zig").signInForChat(a, id),
    };
}

/// A run error the agent typed (`run_errors.RunErrorClass`): the class's
/// label and plain summary in the calm chip (the turn's finished work is
/// kept, and retrying can succeed, so it isn't drawn as a failure), then
/// Retry where it applies and the agent's own text folded behind Details.
/// Copy copies the summary and that text.
fn classCard(c: *ui.Context, a: *App, k: theme.Colors, chat_id: ?[]const u8, row_id: []const u8, class: @import("run_errors.zig").RunErrorClass, detail: []const u8, later: bool, col: f32) void {
    const retry = @import("app_run_retry.zig");
    const outer = ui.div(c).column().wFull().py(4);
    defer outer.end();
    const copy_text = c.print("{s}\n\n{s}", .{ class.summary(), detail });
    const chip = Notice.begin(c, k, col, .connection);
    defer chip.end();
    Notice.heading(c, k, &a.view.copy_feedback, class.label(), copy_text);
    Notice.diagnostic(c, k, class.summary());
    const key = c.print("{s}/{s}/run-error-details", .{ chat_id orelse "", row_id });
    const open = a.view.groupOpen(key, false);
    {
        const r = ui.div(c).row().pt(2).gap(8).itemsCenter();
        defer r.end();
        // Both are named buttons with the 32 px target (DESIGN.md, design
        // rule 1) that Tab reaches and Enter or Space works (rule 5).
        if (retry.offered(a, chat_id, row_id, later)) {
            if (kit.actionButton(c, k, class.actionLabel(), .{ .kind = .primary, .key = c.print("{s}/retry", .{key}) }))
                retry.retry(a, chat_id.?, row_id, class);
        }
        ui.key(c, c.print("{s}/toggle", .{key}));
        const d = ui.div(c).row().gap(4).px(6).h(kit.hit_target).rounded(kit.radius_control).itemsCenter().hover(k.ink(0.06));
        const toggled = @import("control_behavior.zig").activate(c, d, k, class.detailsLabel(), true, open);
        defer d.end();
        ui.text(c, class.detailsLabel(), rows_st(c, 12, .{ .color = if (d.hovered()) k.text else k.muted }));
        @import("view_tool_rows.zig").chevron(c, k, open, 12);
        if (toggled) a.view.toggleGroup(a.gpa, key, false);
    }
    if (open) ui.text(c, detail, rows_st(c, 11, .{ .wrap = true, .mono = true, .color = k.muted }));
}

fn attachment(c: *ui.Context, k: theme.Colors, icon: icons.Name, label: []const u8) void {
    const row = ui.div(c).row().gap(6).itemsCenter().control();
    defer row.end();
    icons.icon(c, icon, 14, k.muted, 0);
    ui.text(c, label, .{ .size = 12, .color = k.muted });
}

fn system(c: *ui.Context, a: *App, k: theme.Colors, e: *const tr.Entry, at: At) void {
    const col = ui.div(c).column().wFull();
    defer col.end();
    for (e.parts.items) |*p| switch (p.kind) {
        .text => ui.text(c, p.text.items, kit.style(c, 12, 18, .{ .wrap = true, .color = k.faint })),
        .@"error" => errorPart(c, a, k, e, p, at),
        else => {},
    };
}

/// Content-based height estimate for an unmeasured transcript row (mirroring
/// Zeron's `ROW_ESTIMATE` in #1496) so cold chat opens at the bottom don't
/// build and discard dozens of offscreen long replies on frame 1.
pub fn estimateEntryHeight(e: *const tr.Entry, col_w: f32) f32 {
    const eff_w = @max(180, @min(col_w, column_w));
    const chars_per_line = @max(20.0, eff_w / 7.8);
    switch (e.role) {
        .user => {
            var h: f32 = 44;
            const bubble_cpl = @max(18.0, @min(eff_w * 0.78, 520.0) / 7.8);
            for (e.parts.items) |*p| switch (p.kind) {
                .text => h += estimateMarkdownHeight(p.text.items, bubble_cpl, @import("view_markdown.zig").prose_line, false),
                .image => h += 96,
                else => {},
            };
            return @max(56, h);
        },
        .assistant => {
            var h: f32 = 36;
            var in_tools = false;
            for (e.parts.items) |*p| switch (p.kind) {
                .text => {
                    in_tools = false;
                    h += 12 + estimateMarkdownHeight(p.text.items, chars_per_line, @import("view_markdown.zig").prose_line, true);
                },
                .tool, .delegation => {
                    if (!in_tools) {
                        h += 38;
                        in_tools = true;
                    }
                },
                .reasoning => {
                    in_tools = false;
                    h += 34;
                },
                .image, .visual => {
                    in_tools = false;
                    h += 240;
                },
                .artifact => {
                    in_tools = false;
                    h += 88;
                },
                .input => {
                    in_tools = false;
                    if (!p.resolved) h += 42;
                },
                .@"error" => {
                    in_tools = false;
                    h += 48;
                },
                else => {},
            };
            return @max(48, h);
        },
        .system => return 40,
    }
}

fn estimateMarkdownHeight(text: []const u8, chars_per_line: f32, line_h: f32, rich_md: bool) f32 {
    if (text.len == 0) return line_h;
    var h: f32 = 0;
    var in_code = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (rich_md and std.mem.startsWith(u8, line, "```")) {
            in_code = !in_code;
            h += if (in_code) 40 else 12;
            continue;
        }
        if (in_code) {
            h += 18;
            continue;
        }
        if (line.len == 0) {
            h += 12;
            continue;
        }
        if (rich_md and line[0] == '|') {
            h += 34;
            continue;
        }
        if (rich_md and line[0] == '#') {
            h += 30;
            continue;
        }
        const wrapped = @max(1.0, @ceil(@as(f32, @floatFromInt(line.len)) / chars_per_line));
        h += wrapped * line_h;
    }
    return @max(line_h, h);
}

test "estimateEntryHeight scales with user text, markdown code/tables, and folded tool groups" {
    const testing = std.testing;
    var short_user: tr.Entry = .{ .id = @constCast("u1"), .role = .user, .status = .complete };
    var p1: tr.Part = .{ .id = @constCast("p1"), .kind = .text };
    try p1.text.appendSlice(testing.allocator, "Hi");
    defer p1.text.deinit(testing.allocator);
    try short_user.parts.append(testing.allocator, p1);
    defer short_user.parts.deinit(testing.allocator);

    var long_assistant: tr.Entry = .{ .id = @constCast("a1"), .role = .assistant, .status = .complete };
    var p2: tr.Part = .{ .id = @constCast("p2"), .kind = .text };
    try p2.text.appendSlice(testing.allocator,
        \\## Summary
        \\
        \\Here is a detailed reply with a fenced code block and a markdown table:
        \\
        \\```zig
        \\pub fn example() void {
        \\    const a = 1;
        \\    const b = 2;
        \\    _ = a + b;
        \\}
        \\```
        \\
        \\| Col A | Col B |
        \\| --- | --- |
        \\| Row 1 | Value 1 |
        \\| Row 2 | Value 2 |
    );
    defer p2.text.deinit(testing.allocator);
    try long_assistant.parts.append(testing.allocator, p2);
    for (0..4) |_| try long_assistant.parts.append(testing.allocator, .{ .id = @constCast("t"), .kind = .tool });
    defer long_assistant.parts.deinit(testing.allocator);

    const h_short = estimateEntryHeight(&short_user, 680);
    const h_long = estimateEntryHeight(&long_assistant, 680);
    try testing.expect(h_short >= 56 and h_short < 120);
    try testing.expect(h_long > 320);
}

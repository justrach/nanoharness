//! The panels beside a chat (crates/ui/src/shell.rs, changes.rs,
//! files/*): the surface pane's tabs (a checkout's diff, an open file) and
//! the file explorer, with the engine calls that fill them. A diff comes
//! from `GetCheckoutDiff`, and again each time `WatchCheckoutDiffs` says the
//! folder changed; the latest turn's also when a turn ends (`turnSeen`).
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const rpc = @import("rpc.zig");
const requests = @import("requests.zig");
const diff = @import("diff.zig");
const turn_review = @import("turn_review.zig");
const text_buffer = @import("text_buffer.zig");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

/// The line a comment is about (for one on a whole hunk, the hunk's first
/// changed line) among all the lines its file's diff showed, so that it is
/// found again when the diff changes (`spotOf`).
pub const Mark = struct {
    gpa: Allocator,
    text: []u8,
    /// The new file's lines, or the old file's when the line was removed.
    rows: []Row,
    at: usize,
    old: bool,

    fn deinit(m: Mark) void {
        m.gpa.free(m.text);
        m.gpa.free(m.rows);
    }
};

/// A line of the new or the old file, where a diff shows it.
const Row = struct {
    /// What it reads, hashed.
    words: u64,
    no: u32,
    /// Its number in the old file, 0 for an added line.
    old: u32,
    hunk: u32,
    line: u32,

    fn is(a: Row, b: Row, same_old: bool) bool {
        return a.words == b.words and (!same_old or a.old == b.old);
    }
};

/// Enough to find the same line after a restart, without storing its text
/// or the rest of the diff. The first matching diff rebuilds the full mark.
pub const Anchor = struct { no: u32, words: u64, old: bool };

/// Where a comment's line was last seen, for each scope that has shown it:
/// each compares with another old file, and may lack the line.
pub const Marks = struct {
    by_scope: std.EnumArray(Scope, ?Mark) = .initFill(null),
    last: Scope = .workingTree,
    recovered: ?Anchor = null,

    pub fn anchor(m: *const Marks) ?Anchor {
        const mark = m.by_scope.get(m.last) orelse return m.recovered;
        const row = mark.rows[mark.at];
        return .{ .no = row.no, .words = row.words, .old = mark.old };
    }

    fn put(m: *Marks, scope: Scope, mark: Mark) void {
        if (m.by_scope.get(scope)) |before| before.deinit();
        m.by_scope.set(scope, mark);
        m.last = scope;
    }

    fn deinit(m: *const Marks) void {
        for (m.by_scope.values) |mark| if (mark) |x| x.deinit();
    }
};

/// A review comment anchored to a diff hunk or line until batched to composer.
pub const DiffComment = struct {
    id: u64,
    path: []u8,
    hunk_ix: usize,
    line_ix: ?usize = null,
    line_no: ?u32 = null,
    marks: Marks = .{},
    body: []u8,
};

/// Active inline comment draft opened from a hunk header or diff line.
pub const CommentDraft = struct {
    /// The comment's once saved. It keys the box too, so that undo in one
    /// never brings back what was written in another.
    id: u64,
    path: []u8,
    hunk_ix: usize,
    line_ix: ?usize = null,
    line_no: ?u32 = null,
    marks: Marks = .{},
    text: ui.TextBuffer = .{},
    needs_focus: bool = true,
};

/// A chat's review while another chat is open: what it ticked and wrote.
pub const Review = struct {
    /// The checkout where this review was made, not the latest chat row.
    origin: ?u64 = null,
    reviewed: std.StringHashMapUnmanaged(u64) = .empty,
    comments: std.ArrayListUnmanaged(DiffComment) = .empty,
    draft: ?CommentDraft = null,
    /// Its chat was just archived or deleted: here only while that can be
    /// undone, or refused by the engine.
    leaving: bool = false,

    pub fn deinit(r: *Review, gpa: Allocator) void {
        var paths = r.reviewed.keyIterator();
        while (paths.next()) |path| gpa.free(path.*);
        r.reviewed.deinit(gpa);
        for (r.comments.items) |cm| freeComment(gpa, cm);
        r.comments.deinit(gpa);
        if (r.draft) |*draft| freeCommentDraft(gpa, draft);
    }
};

/// Confirmation target for discarding working-tree changes.
pub const RevertTarget = union(enum) {
    all,
    file: []u8,
    hunk: struct {
        path: []u8,
        hunk_ix: usize,
        header: []u8,
        patch: []u8,
    },
};

pub const Scope = enum {
    workingTree,
    branch,
    turn,

    pub fn label(s: Scope) []const u8 {
        return switch (s) {
            .workingTree => "Working tree",
            .branch => "Branch changes",
            .turn => "Latest turn",
        };
    }
};

pub const TabKind = enum { diffs, file, subagent, browser, tool_access, git, github, artifacts };

pub const Tab = struct {
    kind: TabKind,
    /// A file tab's path in the chat's checkout (owned).
    path: []u8 = &.{},
    agent: ?*@import("app_subagents.zig").Agent = null,
    browser: ?*@import("app_browser.zig").Browser = null,
    editor: ?*@import("app_file_editor.zig").Editor = null,
    /// When this tab was last on screen (`showTab`); 0 until shown.
    shown: u64 = 0,

    /// A local HTML tab owns both modes. Give input, native mounting,
    /// and tab labels only the mode currently on screen.
    pub fn surface(tab: Tab) Tab {
        var visible = tab;
        if (tab.kind == .file) visible.browser = null;
        if (tab.kind == .browser) visible.editor = null;
        return visible;
    }
};

/// A diff as last fetched: its files (into `arena`) and totals.
pub const Diff = struct {
    arena: std.heap.ArenaAllocator,
    scope: Scope = .workingTree,
    files: []diff.File = &.{},
    additions: u32 = 0,
    deletions: u32 = 0,
    truncated: bool = false,
    checkout_id: []const u8 = "",
    checksum: []const u8 = "",
};

/// An entry of a listed folder.
pub const Entry = struct { path: []const u8, name: []const u8, dir: bool, ignored: bool };

/// The accumulated pages of one folder's listing.
pub const Listing = struct {
    entries: std.ArrayList(Entry) = .empty,
    next_cursor: ?[]const u8 = null,
    loading: bool = false,
    truncated: bool = false,
    err: ?[]const u8 = null,
};

/// An open file's text, as `ReadWorkspaceFile` gave it.
pub const FileText = struct { text: ?[]const u8 = null, reason: ?[]const u8 = null, loading: bool = true };

pub const Panels = struct {
    gpa: Allocator,
    host_open: bool = false,
    files_open: bool = false,
    tabs: std.ArrayList(Tab) = .empty,
    /// Closed surfaces remain alive until the frame using their labels ends.
    retired: std.ArrayList(Tab) = .empty,
    pending_agent: ?*@import("app_subagents.zig").Agent = null,
    pending_browser: ?*@import("app_browser.zig").Browser = null,
    active: usize = 0,
    next_shown: u64 = 0,
    scope: Scope = .workingTree,
    scope_menu: bool = false,
    scope_anchor: ?@import("nanoui").ui.Rect = null,
    /// The explorer's search: its text, and what matched.
    search: @import("nanoui").ui.TextBuffer = .{},
    searching: bool = false,
    results: []Entry = &.{},
    search_id: ?u64 = null,
    /// When the search box's latest text goes out: after a pause in typing.
    search_due: ?f64 = null,
    base_ref: []const u8 = "main",
    /// Folded files in the diff, by path.
    folded: std.StringHashMapUnmanaged(void) = .empty,
    /// Reviewed file signatures (Wyhash of path + hunks), keyed by owned path.
    reviewed: std.StringHashMapUnmanaged(u64) = .empty,
    selected_diff_file: usize = 0,
    selected_diff_hunk: usize = 0,
    diff_scroll_to_selected: bool = false,
    diff_comments: std.ArrayListUnmanaged(DiffComment) = .empty,
    next_diff_comment_id: u64 = 1,
    comment_draft: ?CommentDraft = null,
    /// Reviews of chats other than the open one, by chat id.
    kept: std.StringHashMapUnmanaged(Review) = .empty,
    /// The frame Changes was last drawn in.
    diffs_frame: u64 = 0,
    /// The last press landed in the side panel.
    pressed: bool = false,
    /// A press in Changes left the keyboard with no one: the review has its
    /// letters, and the message box the rest (`view_diffs.keys`).
    keys_held: bool = false,
    revert_target: ?RevertTarget = null,
    /// Read-only evidence of a particular reply. Never a checkout scope.
    saved_turn: ?turn_review.Snapshot = null,
    diff: ?Diff = null,
    diff_loading: bool = false,
    /// The first request whose answer is still wanted: one before it was for
    /// another chat or scope, or is older than what is on screen.
    diff_first: ?u64 = null,
    /// Device and cwd of the current patch and watch. WatchChats replaces
    /// the strings they came from, even when the same chat stays open.
    diff_origin: ?u64 = null,
    diff_error: ?[]u8 = null,
    w_diffs: ?u64 = null,
    /// The folder's own checksum, hashed, when a diff that isn't the
    /// folder's (`Scope.branch`, `.turn`) was last asked for.
    folder_sum: u64 = 0,
    /// The open chat's turn ran when the sessions were last heard of.
    turn_ran: bool = false,
    /// The explorer: listings by folder ("" the root), the folders open,
    /// the row selected, whether ignored files show, and git colours.
    arena: std.heap.ArenaAllocator,
    /// Directory pages have a shorter lifetime than expanded paths and git colours.
    listing_arena: std.heap.ArenaAllocator,
    listings: std.StringHashMapUnmanaged(Listing) = .empty,
    expanded: std.StringHashMapUnmanaged(void) = .empty,
    selected: ?[]const u8 = null,
    /// Visibility used to populate the listing/search caches.
    listed_show_all: bool = false,
    git: std.StringHashMapUnmanaged(GitKind) = .empty,
    w_git: ?u64 = null,
    file: FileText = .{},
    file_close: @import("app_file_editor.zig").CloseState = .{},
    /// Folder listings asked for, by call id.
    pending_lists: std.AutoHashMapUnmanaged(u64, []const u8) = .empty,
    /// The chat these are for: a change clears them.
    chat: ?[]u8 = null,
    discard_confirm: bool = false,
    history: @import("app_git.zig").State = .{},
    git_workflow: @import("app_git_workflow.zig").State = .{},
    github_repository: @import("app_github_repository.zig").State = .{},
    review_pins: std.ArrayList(@import("review_pins.zig").Pin) = .empty,

    pub fn init(gpa: Allocator) Panels {
        return .{ .gpa = gpa, .arena = .init(gpa), .listing_arena = .init(gpa) };
    }

    pub fn deinit(p: *Panels) void {
        p.history.deinit(p.gpa);
        p.git_workflow.deinit(p.gpa);
        p.github_repository.deinit(p.gpa);
        for (p.review_pins.items) |pin| p.gpa.free(pin.storage);
        p.review_pins.deinit(p.gpa);
        @import("text_buffer.zig").deinit(&p.search);
        if (p.pending_agent) |s| s.destroy();
        if (p.pending_browser) |b| b.destroy();
        for (p.tabs.items) |t| destroyTab(p, t);
        for (p.retired.items) |t| destroyTab(p, t);
        p.tabs.deinit(p.gpa);
        p.retired.deinit(p.gpa);
        p.folded.deinit(p.gpa);
        clearReviewed(p);
        p.reviewed.deinit(p.gpa);
        clearDiffReview(p);
        p.diff_comments.deinit(p.gpa);
        var kept = p.kept.iterator();
        while (kept.next()) |entry| {
            p.gpa.free(entry.key_ptr.*);
            entry.value_ptr.deinit(p.gpa);
        }
        p.kept.deinit(p.gpa);
        if (p.saved_turn) |*saved| saved.arena.deinit();
        if (p.diff) |*d| d.arena.deinit();
        if (p.diff_error) |e| p.gpa.free(e);
        p.listings.deinit(p.gpa);
        p.pending_lists.deinit(p.gpa);
        p.expanded.deinit(p.gpa);
        p.git.deinit(p.gpa);
        p.listing_arena.deinit();
        p.arena.deinit();
        if (p.chat) |c| p.gpa.free(c);
    }

    pub fn bumpShown(p: *Panels) u64 {
        p.next_shown += 1;
        return p.next_shown;
    }

    pub fn diffTabTitle(p: *const Panels) []const u8 {
        return if (p.saved_turn != null) "Changes" else p.scope.label();
    }

    pub fn activeTab(p: *const Panels) ?Tab {
        const t = if (p.active < p.tabs.items.len) p.tabs.items[p.active] else return null;
        if (t.agent) |s| if (!s.belongsTo(p.chat)) return null;
        if (t.browser) |b| if (!b.belongsTo(p.chat)) return null;
        if (t.editor) |e| if (!e.belongsTo(p.chat)) return null;
        // An Artifacts tab is its chat's: its view says so, and its path does.
        if (t.kind == .artifacts and t.browser == null) {
            const chat = p.chat orelse return null;
            if (!std.mem.eql(u8, t.path, chat)) return null;
        }
        return t.surface();
    }

    pub fn clearReviewed(p: *Panels) void {
        var it = p.reviewed.keyIterator();
        while (it.next()) |key| p.gpa.free(key.*);
        p.reviewed.clearRetainingCapacity();
        p.selected_diff_file = 0;
        p.selected_diff_hunk = 0;
        p.diff_scroll_to_selected = false;
    }

    pub fn nextCommentId(p: *Panels) u64 {
        const id = p.next_diff_comment_id;
        p.next_diff_comment_id +%= 1;
        return id;
    }

    pub fn clearDiffComments(p: *Panels) void {
        for (p.diff_comments.items) |cm| freeComment(p.gpa, cm);
        p.diff_comments.clearRetainingCapacity();
    }

    pub fn clearDiffReview(p: *Panels) void {
        clearDiffComments(p);
        if (p.comment_draft) |*draft| freeCommentDraft(p.gpa, draft);
        p.comment_draft = null;
        if (p.revert_target) |*rt| freeRevertTarget(p.gpa, rt);
        p.revert_target = null;
        p.discard_confirm = false;
        p.selected_diff_hunk = 0;
        p.diff_scroll_to_selected = false;
    }
};

fn freeComment(gpa: Allocator, cm: DiffComment) void {
    gpa.free(cm.path);
    gpa.free(cm.body);
    cm.marks.deinit();
}

fn freeCommentDraft(gpa: Allocator, draft: *CommentDraft) void {
    gpa.free(draft.path);
    draft.marks.deinit();
    text_buffer.deinit(&draft.text);
}

fn freeRevertTarget(gpa: Allocator, rt: *RevertTarget) void {
    switch (rt.*) {
        .all => {},
        .file => |path| gpa.free(path),
        .hunk => |h| {
            gpa.free(h.path);
            gpa.free(h.header);
            gpa.free(h.patch);
        },
    }
}

pub fn destroyTab(p: *Panels, t: Tab) void {
    p.gpa.free(t.path);
    if (t.agent) |s| s.destroy();
    if (t.browser) |b| b.destroy();
    if (t.editor) |e| e.destroy();
}

pub const GitKind = enum { added, modified, renamed, deleted };

/// The chat's checkout folder, and its device when it isn't this one.
fn cwd(a: *const App) ?[]const u8 {
    const id = a.selected orelse return null;
    return (a.findChat(id) orelse return null).cwd;
}

fn host(a: *const App) ?[]const u8 {
    const id = a.selected orelse return null;
    const dev = (a.findChat(id) orelse return null).device_id orelse return null;
    if (a.device_id) |mine| if (std.mem.eql(u8, mine, dev)) return null;
    return dev;
}

/// How many chats, besides the one on screen, have a review kept for them:
/// ticks, saved comments or a comment being written.
pub fn keptReviews(p: *const Panels) usize {
    var n: usize = 0;
    var all = p.kept.valueIterator();
    while (all.next()) |review| n += @intFromBool(!review.leaving);
    return n;
}

/// Whether a review of `id` is worth keeping: an archived or deleted chat's isn't.
fn keepsReview(a: *const App, id: []const u8) bool {
    const chat = a.findChat(id) orelse return false;
    return !chat.archived;
}

/// Whether archiving or deleting `id` can still be undone or refused.
/// "Reopen closed tab" undoes what closing a tab archived.
fn mayComeBack(a: *const App, id: []const u8) bool {
    return a.optimistic.mayComeBack(id) or (a.findChat(id) != null and a.tabs.reopenUnarchives(id));
}

/// Puts the open chat's review away under its id as another chat opens.
/// What isn't put away stays where it is, for the caller to clear.
fn putReviewAway(a: *App) void {
    const p = &a.panels;
    const id = p.chat orelse return;
    const stays = keepsReview(a, id);
    if (!stays and !mayComeBack(a, id)) return;
    if (p.comment_draft) |*draft| if (blankDraft(draft)) {
        freeCommentDraft(p.gpa, draft);
        p.comment_draft = null;
    };
    if (p.reviewed.count() == 0 and p.diff_comments.items.len == 0 and p.comment_draft == null) return;
    dropReview(a, id);
    p.kept.ensureUnusedCapacity(p.gpa, 1) catch return;
    const key = p.gpa.dupe(u8, id) catch return;
    // Back again, the message box has the keyboard, as in any chat.
    if (p.comment_draft) |*draft| draft.needs_focus = false;
    p.kept.putAssumeCapacityNoClobber(key, .{ .origin = p.diff_origin, .reviewed = p.reviewed, .comments = p.diff_comments, .draft = p.comment_draft, .leaving = !stays });
    p.reviewed = .empty;
    p.diff_comments = .empty;
    p.comment_draft = null;
}

/// Brings back the review the open chat was left with, over a cleared one:
/// while its archiving can be undone too, so that Undo finds it here.
fn bringReviewBack(a: *App) void {
    const p = &a.panels;
    const id = a.selected orelse return;
    const review = p.kept.getPtr(id) orelse return;
    if (review.leaving and !a.optimistic.mayComeBack(id)) return;
    if (review.origin != null and review.origin != checkoutOrigin(a, id)) return;
    const back = p.kept.fetchRemove(id).?;
    p.gpa.free(back.key);
    takeReview(p, &back.value);
}

fn takeReview(p: *Panels, review: *const Review) void {
    p.reviewed.deinit(p.gpa);
    p.diff_comments.deinit(p.gpa);
    p.diff_origin = review.origin;
    p.reviewed = review.reviewed;
    p.diff_comments = review.comments;
    p.comment_draft = review.draft;
}

/// Most restored chats are still waiting for tab restore. An explicit launch
/// chat can already be open; never replace edits made while waiting for sync.
pub fn recoverReview(p: *Panels, id: []const u8, review: *Review) !void {
    if (p.kept.contains(id)) return;
    if (p.chat != null and std.mem.eql(u8, p.chat.?, id)) {
        if (p.reviewed.count() != 0 or p.diff_comments.items.len != 0 or p.comment_draft != null) return;
        takeReview(p, review);
        placeComments(p);
    } else {
        try p.kept.ensureUnusedCapacity(p.gpa, 1);
        p.kept.putAssumeCapacityNoClobber(try p.gpa.dupe(u8, id), review.*);
    }
    review.* = .{};
}

/// A chat is archived or deleted here: its review goes with it once that
/// can't be undone or refused any more (`dropStaleReviews`).
pub fn reviewLeaves(a: *App, chat_id: []const u8) void {
    if (a.panels.kept.getPtr(chat_id)) |review| review.leaving = true;
}

/// That was undone, or refused: the review stays with its chat.
pub fn reviewStays(a: *App, chat_id: []const u8) void {
    if (a.panels.kept.getPtr(chat_id)) |review| review.leaving = false;
}

/// A chat is taken out of the archive: it starts without one.
pub fn reviewStartsOver(a: *App, chat_id: []const u8) void {
    if (a.panels.kept.getPtr(chat_id)) |review| if (review.leaving) dropReview(a, chat_id);
}

fn dropReview(a: *App, chat_id: []const u8) void {
    const p = &a.panels;
    const gone = p.kept.fetchRemove(chat_id) orelse return;
    p.gpa.free(gone.key);
    var review = gone.value;
    review.deinit(p.gpa);
}

/// The chat list came, or the engine agreed to archive or delete one here:
/// forgets the review of each chat that is archived or gone for good. One
/// still leaving though its chat is back goes too: a chat taken out of the
/// archive starts without one.
pub fn dropStaleReviews(a: *App) void {
    const p = &a.panels;
    again: while (true) {
        var all = p.kept.iterator();
        while (all.next()) |entry| {
            const id = entry.key_ptr.*;
            if (keepsReview(a, id) and !entry.value_ptr.leaving) continue;
            if (mayComeBack(a, id)) continue;
            dropReview(a, id);
            continue :again;
        }
        return;
    }
}

pub fn checkoutOrigin(a: *const App, id: ?[]const u8) ?u64 {
    const chat = a.findChat(id orelse return null) orelse return null;
    return std.hash.Wyhash.hash(std.hash.Wyhash.hash(0, chat.device_id orelse ""), chat.cwd orelse return null);
}

fn resetDiff(a: *App) void {
    const p = &a.panels;
    if (p.w_diffs) |id| a.engine.cancel(id);
    p.w_diffs = null;
    p.diff_origin = null;
    p.diff_first = null;
    p.folder_sum = 0;
    if (p.diff) |d| a.retireArena(d.arena);
    p.diff = null;
    p.diff_loading = false;
    if (p.diff_error) |e| a.retireSlice(e);
    p.diff_error = null;
    if (p.revert_target != null or p.discard_confirm) cancelRevert(a);
    p.folded.clearRetainingCapacity();
    p.selected_diff_file = 0;
    p.selected_diff_hunk = 0;
    p.diff_scroll_to_selected = false;
}

/// A new chat was opened: what the panels showed was the last one's.
pub fn chatChanged(a: *App) void {
    @import("app_previews.zig").sync(a);
    const p = &a.panels;
    const same = if (p.chat) |c| (if (a.selected) |s| std.mem.eql(u8, c, s) else false) else a.selected == null;
    if (same) return;
    if (p.saved_turn) |saved| if (!saved.belongsTo(a.selected)) clearEarlierTurn(a);
    @import("app_git.zig").reset(a);
    @import("app_git_workflow.zig").reset(a);
    // GitHub is a child of its opener, not a mirror of split focus.
    @import("app_github_repository.zig").reconcile(a);
    putReviewAway(a);
    resetDiff(a);
    if (p.w_git) |id| a.engine.cancel(id);
    p.w_git = null;
    files.resetListings(a);
    p.listed_show_all = a.settings.get(.files_show_all);
    files.resetSearch(a);
    p.expanded.clearRetainingCapacity();
    p.git.clearRetainingCapacity();
    p.clearReviewed();
    p.clearDiffReview();
    bringReviewBack(a);
    p.keys_held = false;
    p.selected = null;
    a.retireArena(p.arena);
    p.arena = .init(p.gpa);
    p.file = .{};
    if (p.chat) |c| a.retireSlice(c);
    p.chat = if (a.selected) |s| p.gpa.dupe(u8, s) catch null else null;
    if (a.selected == null) return;
    @import("app_actions.zig").refresh(a);
    // Files retain their editor under their original conversation. Restore
    // that owner's last file instead of re-reading another owner's path.
    if (p.active < p.tabs.items.len) if (p.tabs.items[p.active].editor) |previous| {
        if (!previous.belongsTo(a.selected)) {
            var best: ?usize = null;
            for (p.tabs.items, 0..) |tab, ix| if (tab.editor) |e| {
                if (e.belongsTo(a.selected) and (best == null or tab.shown > p.tabs.items[best.?].shown)) best = ix;
            };
            if (best) |ix| p.active = ix;
        }
    };
    if (p.host_open) if (p.activeTab()) |tab| {
        // The opener owns GitHub's navigation and pending request. A focus
        // change is not a request to reopen or refresh that child's page.
        if (tab.kind != .github) showTab(a, p.active);
    };
    if (p.files_open) openFiles(a);
}

/// The chat list came: a panel opened before the chat's folder was known
/// can fetch now, and one whose watch ended with the connection listens again.
pub fn chatsArrived(a: *App) void {
    @import("app_git.zig").reconcile(a);
    @import("app_git_workflow.zig").reconcile(a);
    @import("app_github_repository.zig").reconcile(a);
    dropStaleReviews(a);
    const p = &a.panels;
    if (a.selected == null) return;
    // A run can move into its own worktree without changing chat id. Retire
    // the old patch (including pending replies) even if its tab is hidden.
    if (p.diff_origin != null and p.diff_origin != checkoutOrigin(a, a.selected)) {
        resetDiff(a);
        p.clearReviewed();
        p.clearDiffReview();
    }
    if (p.host_open and p.history.target == null) if (p.activeTab()) |tab| if (tab.kind == .git) @import("app_git.zig").load(a, 0);
    if (p.host_open and p.github_repository.open and p.github_repository.target == null) if (p.activeTab()) |tab| if (tab.kind == .github) @import("app_github_repository.zig").show(a);
    @import("app_actions.zig").refresh(a);
    if (p.host_open) if (p.activeTab()) |t| if (t.kind == .diffs) {
        // A failed first read has no diff either. While its watch is live,
        // wait for a folder change, not another copy of the chat list.
        const unread = p.diff == null and p.diff_error == null;
        const retry = p.diff_error != null and p.w_diffs == null;
        if (!p.diff_loading and (unread or retry)) openDiffs(a) else watchFolder(a);
    };
    if (p.files_open and p.w_git == null) openFiles(a);
}

// ── the surface pane ─────────────────────────────────────────────────

pub fn toggleHost(a: *App) void {
    const github = @import("app_github_repository.zig");
    const is_github = github.surface(a);
    const owner = a.panels.github_repository.owner;
    const reparent = is_github and a.selected != null and (owner == null or !std.mem.eql(u8, owner.?, a.selected.?));
    if (reparent) {
        // Cmd+R is an explicit open from this chat, unlike ordinary split
        // focus changes or restoring the host's existing tab.
        const repository_open = a.panels.github_repository.open;
        github.bind(a);
        a.panels.host_open = true;
        if (repository_open) github.show(a);
    } else a.panels.host_open = !a.panels.host_open;
    if (a.panels.host_open) {
        if (is_github) a.view.strip.focused = .host;
        showTab(a, a.panels.active);
    } else if (is_github) a.view.strip.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
    a.redraw();
}

fn clearEarlierTurn(a: *App) void {
    const p = &a.panels;
    const saved = p.saved_turn orelse return;
    a.retireArena(saved.arena);
    p.saved_turn = null;
    p.scope_menu = false;
}

pub fn showEarlierTurn(a: *App, saved: turn_review.Snapshot) void {
    const p = &a.panels;
    clearEarlierTurn(a);
    // Install the snapshot before focusing its chat so chatChanged cannot
    // request an unrelated checkout diff when Changes is already visible.
    p.saved_turn = saved;
    if (saved.chat_id) |id| if (!saved.belongsTo(a.selected)) a.openChat(id, null);
    if (p.saved_turn == null or !saved.belongsTo(a.selected)) {
        clearEarlierTurn(a);
        return a.setNotice("Couldn’t open the chat for this turn.");
    }
    p.scope_menu = false;
    if (p.revert_target != null or p.discard_confirm) cancelRevert(a);
    // Ignore outstanding reads. Leave checkout drafts and review marks in
    // their chat, ready for the next explicit request for a live scope.
    if (p.diff) |d| a.retireArena(d.arena);
    p.diff = null;
    p.diff_first = null;
    p.diff_loading = false;
    if (p.diff_error) |e| a.retireSlice(e);
    p.diff_error = null;
    if (p.scope == .turn) p.scope = .workingTree;
    showDiffsTab(a);
}

/// A tab showing the checkout's diff: the open one, else a new one.
pub fn addDiffsTab(a: *App) void {
    clearEarlierTurn(a);
    showDiffsTab(a);
}

fn showDiffsTab(a: *App) void {
    const p = &a.panels;
    for (p.tabs.items, 0..) |t, i| if (t.kind == .diffs) {
        p.host_open = true;
        a.view.strip.focused = .host;
        if (a.view.strip.expanded != null) a.view.strip.expanded = .host;
        return showTab(a, i);
    };
    p.tabs.append(p.gpa, .{ .kind = .diffs, .shown = p.bumpShown() }) catch return;
    p.active = p.tabs.items.len - 1;
    p.host_open = true;
    a.view.strip.focused = .host;
    if (a.view.strip.expanded != null) a.view.strip.expanded = .host;
    openDiffs(a);
    a.redraw();
}

pub fn closeTab(a: *App, i: usize) void {
    const p = &a.panels;
    if (i >= p.tabs.items.len) return;
    if (p.tabs.items[i].editor) |e| if (!@import("app_file_editor.zig").requestTabClose(a, e)) return;
    p.retired.ensureUnusedCapacity(p.gpa, 1) catch return;
    const was_active = p.active;
    const t = p.tabs.orderedRemove(i);
    if (t.kind == .diffs) clearEarlierTurn(a);
    if (t.kind == .git) {
        @import("app_git.zig").reset(a);
        @import("app_git_workflow.zig").reset(a);
    }
    if (t.kind == .github) @import("app_github_repository.zig").reset(a);
    if (t.agent) |s| s.stop();
    if (comptime @import("builtin").os.tag == .macos) if (t.browser) |b| {
        if (b.mcp_app) |s| s.hide();
        if (b.native) |n| n.show(false);
    };
    p.retired.appendAssumeCapacity(t);
    if (p.tabs.items.len == 0) {
        p.host_open = false;
        p.active = 0;
        const chat_panel: @import("view_tab_strip.zig").Panel = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
        if (a.view.strip.focused == .host) {
            a.view.strip.focused = chat_panel;
            // #240: the keys were in the page; they go back to the chat's
            // prompt, unless a menu or dialog holds them.
            if (!@import("view.zig").menuKeepsKeys(a) and !@import("view_chat_menu.zig").anyDialog(a) and !a.view.close_choice)
                a.view.focus_composer = true;
        }
        if (a.view.strip.expanded) |ex| if (ex == .host) {
            a.view.strip.expanded = null;
        };
        return a.redraw();
    }
    var stamps: [64]u64 = undefined;
    const n = @min(p.tabs.items.len, stamps.len);
    for (p.tabs.items[0..n], 0..) |tab, ix| stamps[ix] = tab.shown;
    p.active = @import("tabs.zig").activeAfterClose(stamps[0..n], was_active, i);
    showTab(a, p.active);
}

pub fn showTab(a: *App, i: usize) void {
    const p = &a.panels;
    if (i >= p.tabs.items.len) return a.redraw();
    p.active = i;
    p.tabs.items[i].shown = p.bumpShown();
    const t = p.tabs.items[i];
    switch (t.kind) {
        .diffs => openDiffs(a),
        .git => {
            if (p.history.snapshot == null) @import("app_git.zig").load(a, 0);
            if (p.git_workflow.open) @import("app_git_workflow.zig").load(a);
        },
        .github => {
            @import("app_change_requests.zig").reconcile(a);
            if (p.github_repository.open) @import("app_github_repository.zig").show(a);
        },
        .file => if (t.editor) |e| {
            e.focus = true;
            if (!e.belongsTo(a.selected)) @import("app_file_editor.zig").reveal(a, e) else readFile(a, t.path);
        } else readFile(a, t.path),
        .artifacts => @import("app_artifact_viewer.zig").onShown(a, i),
        .browser => if (t.browser) |b| {
            if (p.host_open and b.design_stale and @import("design_preview.zig").canViewSource(a, b)) b.reload();
        },
        .subagent, .tool_access => {},
    }
    a.redraw();
}

fn openDiffs(a: *App) void {
    watchFolder(a);
    fetchDiff(a);
}

/// Listens to the folder unless something does. The first word says how the
/// folder is now, so a diff on screen is asked for again only if it moved.
/// Asking at once would put an error in its place while the chat's computer
/// is off, or once a restarted engine has forgotten the turn.
fn watchFolder(a: *App) void {
    const p = &a.panels;
    if (p.w_diffs != null or p.saved_turn != null) return;
    p.diff_origin = checkoutOrigin(a, a.selected) orelse return;
    p.w_diffs = a.send_(requests.watchDiffs(host(a)), .of(App, a, onDiffs));
}

/// The sessions were heard of again. When the open chat's turn ends,
/// "Latest turn" is that one, and one that changed no file changes nothing
/// the watch would tell of.
pub fn turnSeen(a: *App) void {
    const p = &a.panels;
    const session = @import("workspace.zig").sessionOf(a.sessions.items, a.selected orelse return);
    const runs = if (session) |s| s.status == .working or s.status == .awaiting_input else false;
    defer p.turn_ran = runs;
    if (!p.turn_ran or runs or p.scope != .turn or !p.host_open) return;
    if (p.activeTab()) |t| if (t.kind == .diffs) fetchDiff(a);
}

pub fn setScope(a: *App, s: Scope) void {
    if (a.panels.saved_turn != null) {
        clearEarlierTurn(a);
        watchFolder(a);
    }
    a.panels.scope = s;
    a.panels.scope_menu = false;
    a.panels.diff_first = null;
    fetchDiff(a);
}

fn onDiffs(a: *App, id: u64, r: rpc.Reply) void {
    if (a.panels.w_diffs != id) return;
    switch (r) {
        // A change on the device: fetch this chat's diff again if it moved.
        .item => |v| if (changedFor(a, v)) fetchDiff(a),
        .done, .err => a.panels.w_diffs = null,
        .ok => {},
    }
}

fn changedFor(a: *App, v: std.json.Value) bool {
    const dir = cwd(a) orelse return false;
    const list = if (v == .array) v.array.items else &.{v};
    // By the checkout's id once one is known: a folder can be named two
    // ways (/tmp and /private/tmp on macOS).
    const known = if (a.panels.diff) |x| x.checkout_id else "";
    for (list) |d| if (d == .object) {
        const id = strOf(d.object, "checkoutId") orelse "";
        const c = strOf(d.object, "cwd") orelse "";
        const same = if (known.len > 0) std.mem.eql(u8, id, known) else std.mem.eql(u8, c, dir);
        if (!same) continue;
        const sum = strOf(d.object, "checksum") orelse return true;
        if (a.panels.scope == .workingTree) return !std.mem.eql(u8, sum, if (a.panels.diff) |x| x.checksum else "");
        const now = std.hash.Wyhash.hash(0, sum);
        defer a.panels.folder_sum = now;
        return a.panels.folder_sum != now;
    };
    return false;
}

pub const not_git_notice = "This folder is not a Git repository. Working-tree diffs require a Git checkout.";

pub fn friendlyDiffError(e: []const u8) []const u8 {
    const needle = "not a git repository";
    if (e.len >= needle.len) {
        for (0..e.len - needle.len + 1) |i| {
            if (std.ascii.eqlIgnoreCase(e[i .. i + needle.len], needle)) return not_git_notice;
        }
    }
    return e;
}

pub fn fetchDiff(a: *App) void {
    const p = &a.panels;
    if (p.saved_turn != null) return;
    const dir = cwd(a) orelse {
        p.diff_loading = false;
        return;
    };
    p.diff_origin = checkoutOrigin(a, a.selected);
    p.diff_loading = true;
    const id = a.send_(requests.getDiff(dir, @tagName(p.scope), if (p.scope == .branch) p.base_ref else null, if (p.scope == .turn) a.selected else null, host(a)), .of(App, a, onDiff)) orelse {
        // It never went out, so nothing else ends the wait. `onDiff` may
        // have heard so already, but not known it was for this chat.
        if (p.diff_loading) onDiff(a, 0, .{ .err = "send failed" });
        return;
    };
    if (p.diff_first == null) p.diff_first = id;
}

fn onDiff(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.panels;
    // 0 is a call that never went out.
    if (id != 0) {
        if (p.diff_first == null or id < p.diff_first.?) return;
        p.diff_first = id;
    }
    p.diff_loading = false;
    if (p.diff_error) |e| a.retireSlice(e);
    p.diff_error = null;
    switch (r) {
        .ok => |v| {
            if (v != .object) return;
            var next: Diff = .{ .arena = .init(p.gpa), .scope = p.scope };
            const ar = next.arena.allocator();
            const o = v.object;
            const patch = ar.dupe(u8, strOf(o, "patch") orelse "") catch return next.arena.deinit();
            next.files = diff.parse(ar, patch) catch &.{};
            next.additions = intOf(o, "additions");
            next.deletions = intOf(o, "deletions");
            next.truncated = if (o.get("truncated")) |t| t == .bool and t.bool else false;
            next.checkout_id = ar.dupe(u8, strOf(o, "checkoutId") orelse "") catch "";
            next.checksum = ar.dupe(u8, strOf(o, "checksum") orelse "") catch "";
            if (p.diff) |old| a.retireArena(old.arena);
            p.diff = next;
            placeComments(p);
            if (next.files.len == 0) {
                p.selected_diff_file = 0;
                p.selected_diff_hunk = 0;
            } else {
                p.selected_diff_file = @min(p.selected_diff_file, next.files.len - 1);
                const hlen = next.files[p.selected_diff_file].hunks.len;
                p.selected_diff_hunk = if (hlen == 0) 0 else @min(p.selected_diff_hunk, hlen - 1);
            }
        },
        .err => |e| p.diff_error = p.gpa.dupe(u8, friendlyDiffError(e)) catch null,
        else => {},
    }
    a.redraw();
}

/// "Discard working tree changes?" answered yes.
pub fn discard(a: *App) void {
    const p = &a.panels;
    if (p.revert_target) |*rt| {
        freeRevertTarget(p.gpa, rt);
        p.revert_target = null;
    }
    p.discard_confirm = false;
    const d = p.diff orelse return;
    const chat = a.selected orelse return;
    a.request(requests.discard(chat, d.checkout_id, d.checksum, host(a)), .of(App, a, onDiscarded));
}

pub fn requestRevertAll(a: *App) void {
    const p = &a.panels;
    if (p.revert_target) |*rt| freeRevertTarget(p.gpa, rt);
    p.revert_target = .all;
    p.discard_confirm = true;
    a.redraw();
}

pub fn requestRevertFile(a: *App, path: []const u8) void {
    const p = &a.panels;
    const dup = p.gpa.dupe(u8, path) catch return;
    if (p.revert_target) |*rt| freeRevertTarget(p.gpa, rt);
    p.revert_target = .{ .file = dup };
    p.discard_confirm = false;
    a.redraw();
}

pub fn requestRevertHunk(a: *App, file: diff.File, hunk_ix: usize) void {
    if (hunk_ix >= file.hunks.len) return;
    const p = &a.panels;
    const dup_path = p.gpa.dupe(u8, file.path) catch return;
    errdefer p.gpa.free(dup_path);
    const dup_header = p.gpa.dupe(u8, file.hunks[hunk_ix].header) catch return;
    errdefer p.gpa.free(dup_header);
    const patch = diff.buildSingleHunkPatch(p.gpa, file, hunk_ix) catch return;
    if (p.revert_target) |*rt| freeRevertTarget(p.gpa, rt);
    p.revert_target = .{ .hunk = .{
        .path = dup_path,
        .hunk_ix = hunk_ix,
        .header = dup_header,
        .patch = patch,
    } };
    p.discard_confirm = false;
    a.redraw();
}

pub fn cancelRevert(a: *App) void {
    const p = &a.panels;
    if (p.revert_target) |*rt| {
        freeRevertTarget(p.gpa, rt);
        p.revert_target = null;
    }
    p.discard_confirm = false;
    a.redraw();
}

pub fn confirmRevert(a: *App) void {
    const p = &a.panels;
    if (p.revert_target == null) {
        if (p.discard_confirm) discard(a);
        return;
    }
    var rt = p.revert_target.?;
    p.revert_target = null;
    p.discard_confirm = false;
    defer freeRevertTarget(p.gpa, &rt);

    switch (rt) {
        .all => {
            const d = p.diff orelse return;
            const chat = a.selected orelse return;
            a.request(requests.discard(chat, d.checkout_id, d.checksum, host(a)), .of(App, a, onDiscarded));
        },
        .file => |path| {
            const d = p.diff orelse return;
            const chat = a.selected orelse return;
            a.request(requests.discardFile(chat, d.checkout_id, d.checksum, path, null, host(a)), .of(App, a, onDiscarded));
        },
        .hunk => |h| {
            const d = p.diff orelse return;
            const chat = a.selected orelse return;
            a.request(requests.discardFile(chat, d.checkout_id, d.checksum, h.path, h.patch, host(a)), .of(App, a, onDiscarded));
        },
    }
    a.redraw();
}

fn onDiscarded(a: *App, _: u64, r: rpc.Reply) void {
    switch (r) {
        .err => |e| a.setNotice(e),
        else => fetchDiff(a),
    }
}

pub fn toggleFold(a: *App, path: []const u8) void {
    const p = &a.panels;
    if (p.folded.remove(path)) return a.redraw();
    const key = p.arena.allocator().dupe(u8, path) catch return;
    p.folded.put(p.gpa, key, {}) catch {};
    a.redraw();
}

/// Content hash of a diff file's metadata and hunks; re-edits auto-clear review state.
pub fn fileSignature(f: diff.File) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(f.path);
    h.update(std.mem.asBytes(&f.additions));
    h.update(std.mem.asBytes(&f.deletions));
    h.update(&.{ @intFromBool(f.added), @intFromBool(f.deleted), @intFromBool(f.binary) });
    for (f.hunks) |hk| {
        h.update(hk.header);
        for (hk.lines) |ln| {
            h.update(&.{@backingInt(ln.kind)});
            h.update(ln.text);
        }
    }
    return h.final();
}

pub fn isReviewed(p: *const Panels, f: diff.File) bool {
    const sig = p.reviewed.get(f.path) orelse return false;
    return sig == fileSignature(f);
}

pub fn toggleReviewed(a: *App, f: diff.File) void {
    const p = &a.panels;
    const sig = fileSignature(f);
    if (p.reviewed.getEntry(f.path)) |entry| {
        if (entry.value_ptr.* == sig) {
            const owned_key = entry.key_ptr.*;
            _ = p.reviewed.remove(f.path);
            p.gpa.free(owned_key);
            a.redraw();
            return;
        }
        entry.value_ptr.* = sig;
        a.redraw();
        return;
    }
    const owned = p.gpa.dupe(u8, f.path) catch return;
    p.reviewed.put(p.gpa, owned, sig) catch p.gpa.free(owned);
    a.redraw();
}

pub fn reviewedCount(p: *const Panels, diff_files: []const diff.File) usize {
    var count: usize = 0;
    for (diff_files) |f| if (isReviewed(p, f)) {
        count += 1;
    };
    return count;
}

pub fn nextUnreviewedFile(p: *const Panels, diff_files: []const diff.File) ?usize {
    if (diff_files.len == 0) return null;
    const start = (p.selected_diff_file + 1) % diff_files.len;
    var off: usize = 0;
    while (off < diff_files.len) : (off += 1) {
        const idx = (start + off) % diff_files.len;
        if (!isReviewed(p, diff_files[idx])) return idx;
    }
    return null;
}

pub fn stepDiffFile(a: *App, delta: i32) void {
    const d = a.panels.diff orelse return;
    if (d.files.len == 0) return;
    const len_i: isize = @intCast(d.files.len);
    const cur_i: isize = @intCast(@min(a.panels.selected_diff_file, d.files.len - 1));
    const next = @mod(cur_i + delta, len_i);
    goToDiffFile(a, @intCast(next));
}

/// Selects a file at its first hunk, unfolded and in view.
pub fn goToDiffFile(a: *App, ix: usize) void {
    const p = &a.panels;
    const d = p.diff orelse return;
    if (ix >= d.files.len) return;
    p.selected_diff_file = ix;
    p.selected_diff_hunk = 0;
    p.diff_scroll_to_selected = true;
    _ = p.folded.remove(d.files[ix].path);
    a.redraw();
}

pub fn totalDiffHunks(a: *const App) usize {
    const d = a.panels.diff orelse return 0;
    var total: usize = 0;
    for (d.files) |f| total += f.hunks.len;
    return total;
}

pub fn hunkGlobalIndex(a: *const App) usize {
    const d = a.panels.diff orelse return 0;
    if (d.files.len == 0) return 0;
    const sel_f = @min(a.panels.selected_diff_file, d.files.len - 1);
    var offset: usize = 0;
    for (d.files, 0..) |f, fi| {
        if (f.hunks.len == 0) continue;
        if (fi < sel_f) {
            offset += f.hunks.len;
        } else if (fi == sel_f) {
            return offset + @min(a.panels.selected_diff_hunk, f.hunks.len - 1) + 1;
        } else {
            return offset + 1;
        }
    }
    return 0;
}

pub fn stepDiffHunk(a: *App, delta: i32) void {
    const d = a.panels.diff orelse return;
    const total = totalDiffHunks(a);
    if (total == 0) return;
    const cur_one = hunkGlobalIndex(a);
    const cur_zero: isize = if (cur_one > 0) @intCast(cur_one - 1) else 0;
    const total_i: isize = @intCast(total);
    var rem: usize = @intCast(@mod(cur_zero + delta, total_i));
    for (d.files, 0..) |f, fi| {
        if (rem < f.hunks.len) {
            a.panels.selected_diff_file = fi;
            a.panels.selected_diff_hunk = rem;
            a.panels.diff_scroll_to_selected = true;
            _ = a.panels.folded.remove(f.path);
            a.redraw();
            return;
        }
        rem -= f.hunks.len;
    }
}

/// Opens the comment box on a line, or on a hunk. One being written
/// elsewhere is saved first, as its own "Save" would; one on this very
/// line stays as it is.
pub fn openCommentDraft(a: *App, path: []const u8, hunk_ix: usize, line_ix: ?usize, line_no: ?u32) void {
    const p = &a.panels;
    if (p.comment_draft) |*open| if (std.mem.eql(u8, open.path, path) and open.hunk_ix == hunk_ix and open.line_ix == line_ix) {
        open.needs_focus = true;
        return a.redraw();
    };
    const dup = p.gpa.dupe(u8, path) catch return;
    saveCommentDraft(a);
    // Out of memory, the one being written is still there.
    if (p.comment_draft != null) return p.gpa.free(dup);
    var marks: Marks = .{};
    if (p.diff) |d| if (markOf(p.gpa, d.files, path, hunk_ix, line_ix)) |mark| marks.put(d.scope, mark);
    p.comment_draft = .{
        .id = p.nextCommentId(),
        .path = dup,
        .hunk_ix = hunk_ix,
        .line_ix = line_ix,
        .line_no = line_no,
        .marks = marks,
        .text = .{},
        .needs_focus = true,
    };
    if (p.diff) |d| {
        for (d.files, 0..) |f, fi| {
            if (std.mem.eql(u8, f.path, path)) {
                p.selected_diff_file = fi;
                p.selected_diff_hunk = if (f.hunks.len > 0) @min(hunk_ix, f.hunks.len - 1) else 0;
                break;
            }
        }
    }
    _ = p.folded.remove(path);
    a.redraw();
}

pub fn cancelCommentDraft(a: *App) void {
    const p = &a.panels;
    if (p.comment_draft) |*draft| {
        freeCommentDraft(p.gpa, draft);
        p.comment_draft = null;
    }
    a.redraw();
}

pub fn blankDraft(draft: *const CommentDraft) bool {
    return std.mem.trim(u8, draft.text.text(), " \t\r\n").len == 0;
}

pub fn saveCommentDraft(a: *App) void {
    const p = &a.panels;
    const draft = if (p.comment_draft) |*open| open else return;
    if (blankDraft(draft)) return cancelCommentDraft(a);
    p.diff_comments.ensureUnusedCapacity(p.gpa, 1) catch return;
    const body = p.gpa.dupe(u8, std.mem.trim(u8, draft.text.text(), " \t\r\n")) catch return;
    p.diff_comments.appendAssumeCapacity(.{
        .id = draft.id,
        .path = draft.path,
        .hunk_ix = draft.hunk_ix,
        .line_ix = draft.line_ix,
        .line_no = draft.line_no,
        .marks = draft.marks,
        .body = body,
    });
    // Its path and marks are the comment's now.
    text_buffer.deinit(&draft.text);
    p.comment_draft = null;
    a.redraw();
}

/// The lines of the new file that its diff shows, or of the old one.
fn rowsOf(gpa: Allocator, f: diff.File, old: bool) ![]Row {
    var n: usize = 0;
    for (f.hunks) |h| n += h.lines.len;
    var rows: std.ArrayList(Row) = try .initCapacity(gpa, n);
    errdefer rows.deinit(gpa);
    for (f.hunks, 0..) |h, hunk| for (h.lines, 0..) |l, line| {
        const no = (if (old) l.old else l.new) orelse continue;
        rows.appendAssumeCapacity(.{ .words = std.hash.Wyhash.hash(0, l.text), .no = no, .old = l.old orelse 0, .hunk = @intCast(hunk), .line = @intCast(line) });
    };
    return rows.toOwnedSlice(gpa);
}

fn lineAt(f: diff.File, row: Row) diff.Line {
    return f.hunks[row.hunk].lines[row.line];
}

fn markOf(gpa: Allocator, list: []const diff.File, path: []const u8, hunk_ix: usize, line_ix: ?usize) ?Mark {
    for (list) |f| if (std.mem.eql(u8, f.path, path)) {
        if (hunk_ix >= f.hunks.len) return null;
        const lines = f.hunks[hunk_ix].lines;
        const ix = line_ix orelse first: {
            for (lines, 0..) |l, i| if (l.kind == .add or l.kind == .del) break :first i;
            break :first 0;
        };
        if (ix >= lines.len) return null;
        return markAt(gpa, f, hunk_ix, ix, lines[ix].kind == .del);
    };
    return null;
}

/// Null for "No newline at end of file", which is no line of either file.
fn markAt(gpa: Allocator, f: diff.File, hunk_ix: usize, line_ix: usize, old: bool) ?Mark {
    const rows = rowsOf(gpa, f, old) catch return null;
    for (rows, 0..) |row, at| if (row.hunk == hunk_ix and row.line == line_ix) {
        const text = gpa.dupe(u8, lineAt(f, row).text) catch break;
        return .{ .gpa = gpa, .text = text, .rows = rows, .at = at, .old = old };
    };
    gpa.free(rows);
    return null;
}

const Spot = struct {
    hunk: usize,
    /// Null when the line isn't in the diff any more: its nearest hunk has it.
    line: ?usize,
    no: u32,
    /// The line reads as it did.
    same_text: bool = false,
};

/// Where a marked line is in its file's diff now. The lines shown when it was
/// marked are lined up with the ones shown now, as a diff of the two would do
/// it: each that is still there has its own place, so a comment never goes to
/// another line that already read the same. When its own is gone, it goes to
/// 1. the new line most like it, between the two lines it stood between;
/// 2. or the nearest new line that reads as it did: it was moved;
/// 3. or the new line most like it, beside what is left of its hunk;
/// 4. or no line, only its hunk or the nearest one.
fn spotOf(mark: Mark, f: diff.File) ?Spot {
    if (f.hunks.len == 0) return null;
    var scratch: std.heap.ArenaAllocator = .init(mark.gpa);
    defer scratch.deinit();
    return findSpot(scratch.allocator(), mark, f) catch null;
}

fn findSpot(ar: Allocator, mark: Mark, f: diff.File) !Spot {
    const line = mark.rows[mark.at];
    const now = try rowsOf(ar, f, mark.old);
    const same_old = sameOld(mark.rows, now);
    const to = try lineUp(ar, mark.rows, now, same_old);
    const taken = try ar.alloc(bool, now.len);
    @memset(taken, false);
    // The nearest lines of its hunk that are still there, before it and after.
    var before: ?usize = null;
    var after: ?usize = null;
    var size: usize = 0;
    var left: usize = 0;
    for (mark.rows, to, 0..) |row, at, i| {
        if (at) |x| taken[x] = true;
        if (row.hunk != line.hunk) continue;
        size += 1;
        if (at == null) continue;
        left += 1;
        if (i < mark.at) before = i else if (i > mark.at and after == null) after = i;
    }
    // Once it was committed, or in the next turn, what lines up may be a few
    // everyday lines of another change.
    if (!same_old and left * 2 < size) return nearestHunk(now, line.no);
    if (to[mark.at]) |at| return spotAt(f, now[at], true);

    // The new lines where it stood: on from the one before it, or else back
    // from the one after.
    var changed: ?Row = null;
    var most: usize = 0;
    const beside = if (before orelse after) |i| to[i] else null;
    if (beside) |from| {
        var at = from;
        while (true) {
            if (before != null) at += 1 else if (at > 0) at -= 1 else break;
            if (at == now.len or taken[at] or now[at].hunk != now[from].hunk) break;
            const n = alike(lineAt(f, now[at]).text, mark.text);
            if (changed == null or n > most) {
                changed = now[at];
                most = n;
            }
        }
    }
    var moved: ?Row = null;
    for (now, taken) |row, known| {
        if (known or row.words != line.words or (same_old and row.old > 0)) continue;
        if (moved == null or apart(row.no, line.no) < apart(moved.?.no, line.no)) moved = row;
    }
    const between = before != null and before.? + 1 == mark.at and after != null and after.? == mark.at + 1;
    if (changed) |row| if (between or moved == null) return spotAt(f, row, false);
    if (moved) |row| return spotAt(f, row, true);
    if (beside) |at| return .{ .hunk = now[at].hunk, .line = null, .no = line.no };
    return nearestHunk(now, line.no);
}

/// The same in a scope that hasn't shown the line yet and may lack it: the
/// very line, or else no line and its nearest hunk.
fn spotInScope(gpa: Allocator, line: Anchor, f: diff.File) ?Spot {
    if (f.hunks.len == 0) return null;
    const now = rowsOf(gpa, f, line.old) catch return null;
    defer gpa.free(now);
    for (now) |row| if (row.no == line.no and row.words == line.words) return spotAt(f, row, true);
    return nearestHunk(now, line.no);
}

fn spotAt(f: diff.File, row: Row, same_text: bool) Spot {
    return .{ .hunk = row.hunk, .line = row.line, .no = lineAt(f, row).new orelse row.no, .same_text = same_text };
}

fn nearestHunk(now: []const Row, no: u32) Spot {
    var spot: Spot = .{ .hunk = 0, .line = null, .no = no };
    var gap: u32 = std.math.maxInt(u32);
    for (now) |row| if (apart(row.no, no) < gap) {
        gap = apart(row.no, no);
        spot.hunk = row.hunk;
    };
    return spot;
}

fn apart(a: u32, b: u32) u32 {
    return if (a > b) a - b else b - a;
}

/// How much of two lines is the same, from their two ends.
fn alike(a: []const u8, b: []const u8) usize {
    const x = std.mem.trim(u8, a, " \t");
    const y = std.mem.trim(u8, b, " \t");
    const short = @min(x.len, y.len);
    var start: usize = 0;
    while (start < short and x[start] == y[start]) start += 1;
    var end: usize = 0;
    while (start + end < short and x[x.len - 1 - end] == y[y.len - 1 - end]) end += 1;
    return start + end;
}

/// Whether two diffs compare with the same old file, as they do until a
/// commit or the next turn. Its lines are then known by their numbers.
fn sameOld(was: []const Row, now: []const Row) bool {
    var i: usize = 0;
    var olds: usize = 0;
    var met = false;
    for (now) |row| if (row.old > 0) {
        olds += 1;
        while (i < was.len and was[i].old < row.old) i += 1;
        if (i == was.len or was[i].old != row.old) continue;
        if (was[i].words != row.words) return false;
        met = true;
    };
    for (was) |row| olds += @intFromBool(row.old > 0);
    // A new file has none.
    return met or olds == 0;
}

/// For each line of `was`, which one of `now` it is, or null when it isn't
/// there any more: what a diff of the two leaves unmarked, with as few lines
/// taken out and put in as can be. After a thousand of those it stops, so a
/// file written anew costs little, and the lines past there have no place.
fn lineUp(ar: Allocator, was: []const Row, now: []const Row, same_old: bool) ![]?usize {
    const to = try ar.alloc(?usize, was.len);
    @memset(to, null);
    var top: usize = 0;
    while (top < @min(was.len, now.len) and was[top].is(now[top], same_old)) : (top += 1) to[top] = top;
    var was_end = was.len;
    var now_end = now.len;
    while (was_end > top and now_end > top and was[was_end - 1].is(now[now_end - 1], same_old)) {
        was_end -= 1;
        now_end -= 1;
        to[was_end] = now_end;
    }
    const a = was[top..was_end];
    const b = now[top..now_end];
    if (a.len == 0 or b.len == 0) return to;
    // reach[d][out] is how far into `a` one gets with `d` changes, `out` of
    // them lines taken out and the rest lines put in.
    var reach: std.ArrayList([]u32) = .empty;
    var d: usize = 0;
    var out: usize = 0;
    search: while (true) : (d += 1) {
        const far = try ar.alloc(u32, d + 1);
        try reach.append(ar, far);
        out = 0;
        while (out <= d) : (out += 1) {
            var x = reachedBefore(reach.items, d, out);
            while (x < a.len and x + d - 2 * out < b.len and a[x].is(b[x + d - 2 * out], same_old)) x += 1;
            far[out] = @intCast(x);
            if (x == a.len and x + d - 2 * out == b.len) break :search;
        }
        if (d < 1000) continue;
        // The way that has kept the most lines.
        out = 0;
        for (far, 0..) |x, taken_out| if (x - taken_out > far[out] - out) {
            out = taken_out;
        };
        break;
    }
    // Back the way it came, from one run of lines that stayed to the next.
    while (true) : (d -= 1) {
        const x = reachedBefore(reach.items, d, out);
        for (x..reach.items[d][out]) |i| to[top + i] = top + i + d - 2 * out;
        if (d == 0) return to;
        if (out == d or reach.items[d - 1][out] != x) out -= 1;
    }
}

/// How far one is with the last of `d` changes made and nothing after it.
fn reachedBefore(reach: []const []u32, d: usize, out: usize) usize {
    if (d == 0) return 0;
    const fewer = reach[d - 1];
    return @max(if (out < d) fewer[out] else 0, if (out > 0) fewer[out - 1] + 1 else 0);
}

test "ux review: a comment stays on its own line among identical, removed, changed and missing ones" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const head = "diff --git a/src/one.zig b/src/one.zig\n--- a/src/one.zig\n+++ b/src/one.zig\n";
    // `line` is the one commented on, in the first hunk of `was`.
    const Case = struct { what: []const u8, was: []const u8, line: usize, now: []const u8, spot: Spot };
    const cases = [_]Case{
        // Moved down three, the first "}" has the number the second had.
        .{ .what = "identical lines, told apart by the line before", .was =
        \\@@ -10,4 +10,6 @@
        \\ open_a();
        \\+}
        \\ rest();
        \\ open_b();
        \\+}
        \\ rest();
        , .line = 4, .now =
        \\@@ -10,4 +10,9 @@
        \\+one();
        \\+two();
        \\+three();
        \\ open_a();
        \\+}
        \\ rest();
        \\ open_b();
        \\+}
        \\ rest();
        , .spot = .{ .hunk = 0, .line = 7, .no = 17, .same_text = true } },
        .{ .what = "identical lines, told apart by the line after", .was =
        \\@@ -10,4 +10,6 @@
        \\ open();
        \\+}
        \\ end_a();
        \\ open();
        \\+}
        \\ end_b();
        , .line = 4, .now =
        \\@@ -10,4 +10,9 @@
        \\+one();
        \\+two();
        \\+three();
        \\ open();
        \\+}
        \\ end_a();
        \\ open();
        \\+}
        \\ end_b();
        , .spot = .{ .hunk = 0, .line = 7, .no = 17, .same_text = true } },
        // The added one has the number and the neighbours the removed one had.
        .{ .what = "a removed line that reads the same as an added one", .was =
        \\@@ -10,3 +10,2 @@
        \\ above();
        \\-moved();
        \\ below();
        , .line = 1, .now =
        \\@@ -10,2 +10,3 @@
        \\ above();
        \\+moved();
        \\ below();
        \\@@ -20,3 +21,2 @@
        \\ later();
        \\-moved();
        \\ last();
        , .spot = .{ .hunk = 1, .line = 1, .no = 21, .same_text = true } },
        .{ .what = "a line that reads differently now", .was =
        \\@@ -10,3 +10,3 @@
        \\ above();
        \\-const x = 1;
        \\+const x = 2;
        \\ below();
        , .line = 2, .now =
        \\@@ -10,3 +10,3 @@
        \\ above();
        \\-const x = 1;
        \\+const x = 3;
        \\ below();
        , .spot = .{ .hunk = 0, .line = 2, .no = 11 } },
        .{ .what = "a line that has gone", .was =
        \\@@ -34,2 +34,3 @@
        \\ above();
        \\+gone();
        \\ below();
        , .line = 1, .now =
        \\@@ -1,2 +1,3 @@
        \\ first();
        \\+second();
        \\ third();
        \\@@ -40,2 +41,3 @@
        \\ later();
        \\+more();
        \\ last();
        , .spot = .{ .hunk = 1, .line = null, .no = 35 } },
    };
    for (cases) |case| {
        const was = try diff.parse(ar, try std.mem.concat(ar, u8, &.{ head, case.was }));
        const now = try diff.parse(ar, try std.mem.concat(ar, u8, &.{ head, case.now }));
        const mark = markOf(ar, was, "src/one.zig", 0, case.line) orelse return error.NotMarked;
        const spot = spotOf(mark, now[0]) orelse return error.NoSpot;
        testing.expectEqual(case.spot, spot) catch |err| {
            std.debug.print("{s}\n", .{case.what});
            return err;
        };
    }
}

/// Another diff came: each comment, and the one being written, goes to
/// where its line is in it. One whose file isn't in it waits.
fn placeComments(p: *Panels) void {
    const d = p.diff orelse return;
    for (p.diff_comments.items) |*cm| placeComment(p.gpa, d, cm);
    if (p.comment_draft) |*draft| placeComment(p.gpa, d, draft);
}

/// `comment` is a `*DiffComment` or a `*CommentDraft`.
fn placeComment(gpa: Allocator, d: Diff, comment: anytype) void {
    const marks = &comment.marks;
    const known = marks.by_scope.get(d.scope);
    const anchor = marks.anchor() orelse return;
    for (d.files) |f| if (std.mem.eql(u8, f.path, comment.path)) {
        const spot = (if (known) |mark| spotOf(mark, f) else spotInScope(gpa, anchor, f)) orelse return;
        comment.hunk_ix = spot.hunk;
        // The next diff is compared with the last one that had the line.
        const old = if (known) |mark| mark.old else anchor.old;
        if (spot.line) |line| if (markAt(gpa, f, spot.hunk, line, old)) |new| marks.put(d.scope, new);
        // One on a whole hunk has no line of its own.
        if (comment.line_no == null) return;
        comment.line_ix = spot.line;
        comment.line_no = spot.no;
        return;
    };
}

pub fn deleteDiffComment(a: *App, id: u64) void {
    const p = &a.panels;
    for (p.diff_comments.items, 0..) |cm, ix| {
        if (cm.id == id) {
            freeComment(p.gpa, p.diff_comments.orderedRemove(ix));
            a.redraw();
            return;
        }
    }
}

fn diffHunkHeaderFor(p: *const Panels, path: []const u8, hunk_ix: usize) ?[]const u8 {
    const d = p.diff orelse return null;
    for (d.files) |f| {
        if (std.mem.eql(u8, f.path, path) and hunk_ix < f.hunks.len) {
            return f.hunks[hunk_ix].header;
        }
    }
    return null;
}

pub fn sendInlineCommentsToComposer(a: *App) void {
    const p = &a.panels;
    if (p.diff_comments.items.len == 0) return;

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a.gpa);

    const existing = std.mem.trimEnd(u8, a.composer.text(), " \t\r\n");
    if (existing.len > 0) {
        buf.appendSlice(a.gpa, existing) catch return;
        buf.append(a.gpa, '\n') catch return;
    }

    for (p.diff_comments.items, 0..) |cm, i| {
        if (i > 0) buf.append(a.gpa, '\n') catch return;
        const formatted = if (cm.line_no) |ln|
            std.fmt.allocPrint(a.gpa, "- `{s}:L{d}` — {s}", .{ cm.path, ln, cm.body })
        else if (diffHunkHeaderFor(p, cm.path, cm.hunk_ix)) |hdr|
            std.fmt.allocPrint(a.gpa, "- `{s}` ({s}) — {s}", .{ cm.path, hdr, cm.body })
        else
            std.fmt.allocPrint(a.gpa, "- `{s}` — {s}", .{ cm.path, cm.body });
        const line_str = formatted catch return;
        defer a.gpa.free(line_str);
        buf.appendSlice(a.gpa, line_str) catch return;
    }

    a.composer.set(buf.items);
    p.clearDiffComments();
    showMessageBox(a);
}

/// The message box, with the keyboard: a side panel that fills the window
/// gives the panes their place back.
fn showMessageBox(a: *App) void {
    if (a.view.strip.expanded) |panel| if (panel == .host) {
        a.view.strip.expanded = null;
        a.view.strip.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
    };
    a.view.focus_composer = true;
    a.redraw();
}

pub fn commentOnDiffFile(a: *App, f: diff.File) void {
    const prefix = std.fmt.allocPrint(a.gpa, "Regarding `{s}`: ", .{f.path}) catch return;
    defer a.gpa.free(prefix);
    const cur = a.composer.text();
    if (cur.len == 0) {
        a.composer.set(prefix);
    } else if (std.mem.indexOf(u8, cur, prefix) == null) {
        var joined: std.ArrayList(u8) = .empty;
        defer joined.deinit(a.gpa);
        joined.appendSlice(a.gpa, cur) catch return;
        if (cur[cur.len - 1] != '\n') joined.append(a.gpa, '\n') catch return;
        joined.appendSlice(a.gpa, prefix) catch return;
        a.composer.set(joined.items);
    }
    showMessageBox(a);
}

fn strOf(o: std.json.ObjectMap, k: []const u8) ?[]const u8 {
    const v = o.get(k) orelse return null;
    return if (v == .string) v.string else null;
}

fn intOf(o: std.json.ObjectMap, k: []const u8) u32 {
    const v = o.get(k) orelse return 0;
    return if (v == .integer) std.math.cast(u32, v.integer) orelse 0 else 0;
}

// ── the file explorer ────────────────────────────────────────────────

/// Apply live file preferences before the view builds. Returns the next
/// autosave deadline, if any, for the app's existing frame scheduler.
pub fn tickFiles(a: *App, now: f64) ?f64 {
    files.syncVisibility(a);
    const search_at = files.tickSearch(a, now);
    const editor_at = @import("app_file_editor.zig").tick(a, now);
    if (search_at) |t| return if (editor_at) |e| @min(t, e) else t;
    return editor_at;
}

pub const files = @import("app_files.zig");
pub const toggleFiles = files.toggle;
pub const openFiles = files.open;
pub const readFile = files.read;

//! The panels beside a chat (crates/ui/src/shell.rs, changes.rs,
//! files/*): the surface pane's tabs (a checkout's diff, an open file) and
//! the file explorer, with the engine calls that fill them. The diff of
//! the working tree comes from `WatchCheckoutDiffs` and is fetched again
//! with `GetCheckoutDiff` when its checksum moves; branch and turn scopes
//! are fetched on demand.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const rpc = @import("rpc.zig");
const requests = @import("requests.zig");
const diff = @import("diff.zig");
const text_buffer = @import("text_buffer.zig");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

/// A review comment anchored to a diff hunk or line until batched to composer.
pub const DiffComment = struct {
    id: u64,
    path: []u8,
    hunk_ix: usize,
    line_ix: ?usize = null,
    line_no: ?u32 = null,
    body: []u8,
};

/// Active inline comment draft opened from a hunk header or diff line.
pub const CommentDraft = struct {
    path: []u8,
    hunk_ix: usize,
    line_ix: ?usize = null,
    line_no: ?u32 = null,
    text: ui.TextBuffer = .{},
    needs_focus: bool = true,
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

pub const TabKind = enum { diffs, file, subagent, browser, design_canvas, tool_access, git, github, artifacts };

pub const Tab = struct {
    kind: TabKind,
    /// A file tab's path in the chat's checkout (owned).
    path: []u8 = &.{},
    agent: ?*@import("app_subagents.zig").Agent = null,
    browser: ?*@import("app_browser.zig").Browser = null,
    editor: ?*@import("app_file_editor.zig").Editor = null,
    /// When this tab was last on screen (`showTab`); 0 until shown.
    shown: u64 = 0,
};

/// A diff as last fetched: its files (into `arena`) and totals.
pub const Diff = struct {
    arena: std.heap.ArenaAllocator,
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
    revert_target: ?RevertTarget = null,
    diff: ?Diff = null,
    diff_loading: bool = false,
    diff_error: ?[]u8 = null,
    w_diffs: ?u64 = null,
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

    pub fn init(gpa: Allocator) Panels {
        return .{ .gpa = gpa, .arena = .init(gpa), .listing_arena = .init(gpa) };
    }

    pub fn deinit(p: *Panels) void {
        p.history.deinit(p.gpa);
        p.git_workflow.deinit(p.gpa);
        p.github_repository.deinit(p.gpa);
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
        return t;
    }

    pub fn clearReviewed(p: *Panels) void {
        var it = p.reviewed.keyIterator();
        while (it.next()) |key| p.gpa.free(key.*);
        p.reviewed.clearRetainingCapacity();
        p.selected_diff_file = 0;
        p.selected_diff_hunk = 0;
        p.diff_scroll_to_selected = false;
    }

    pub fn clearDiffComments(p: *Panels) void {
        for (p.diff_comments.items) |cm| {
            p.gpa.free(cm.path);
            p.gpa.free(cm.body);
        }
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

fn freeCommentDraft(gpa: Allocator, draft: *CommentDraft) void {
    gpa.free(draft.path);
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
/// ticks, saved comments or a comment being written. Not written yet
/// (docs/test-plans/changes-review-notes.md, RV-7).
pub fn keptReviews(p: *const Panels) usize {
    _ = p;
    return 0;
}

/// A new chat was opened: what the panels showed was the last one's.
pub fn chatChanged(a: *App) void {
    @import("app_previews.zig").sync(a);
    const p = &a.panels;
    const same = if (p.chat) |c| (if (a.selected) |s| std.mem.eql(u8, c, s) else false) else a.selected == null;
    if (same) return;
    @import("app_git.zig").reset(a);
    @import("app_git_workflow.zig").reset(a);
    // GitHub is a child of its opener, not a mirror of split focus.
    @import("app_github_repository.zig").reconcile(a);
    if (p.w_diffs) |id| a.engine.cancel(id);
    if (p.w_git) |id| a.engine.cancel(id);
    p.w_diffs = null;
    p.w_git = null;
    if (p.diff) |d| a.retireArena(d.arena);
    p.diff = null;
    p.diff_loading = false;
    if (p.diff_error) |e| a.retireSlice(e);
    p.diff_error = null;
    files.resetListings(a);
    p.listed_show_all = a.settings.get(.files_show_all);
    files.resetSearch(a);
    p.expanded.clearRetainingCapacity();
    p.git.clearRetainingCapacity();
    p.folded.clearRetainingCapacity();
    p.clearReviewed();
    p.clearDiffReview();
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
/// can fetch now.
pub fn chatsArrived(a: *App) void {
    @import("app_git.zig").reconcile(a);
    @import("app_git_workflow.zig").reconcile(a);
    @import("app_github_repository.zig").reconcile(a);
    const p = &a.panels;
    if (a.selected == null) return;
    if (p.host_open and p.history.target == null) if (p.activeTab()) |tab| if (tab.kind == .git) @import("app_git.zig").load(a, 0);
    if (p.host_open and p.github_repository.open and p.github_repository.target == null) if (p.activeTab()) |tab| if (tab.kind == .github) @import("app_github_repository.zig").show(a);
    @import("app_actions.zig").refresh(a);
    if (p.host_open and p.diff == null and !p.diff_loading) {
        if (p.activeTab()) |t| if (t.kind == .diffs) openDiffs(a);
    }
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

/// A tab showing the checkout's diff.
pub fn addDiffsTab(a: *App) void {
    const p = &a.panels;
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
        .subagent, .browser, .design_canvas, .tool_access => {},
    }
    a.redraw();
}

/// Opens or focuses the Paper-inspired Design Canvas tab in the right panel.
pub fn openDesignCanvas(a: *App) void {
    const p = &a.panels;
    for (p.tabs.items, 0..) |*t, i| if (t.kind == .design_canvas) {
        t.shown = p.bumpShown();
        p.active = i;
        p.host_open = true;
        a.view.strip.focused = .host;
        a.redraw();
        return;
    };
    p.tabs.append(p.gpa, .{ .kind = .design_canvas, .shown = p.bumpShown() }) catch return;
    p.active = p.tabs.items.len - 1;
    p.host_open = true;
    a.view.strip.focused = .host;
    if (a.view.strip.expanded != null) a.view.strip.expanded = .host;
    a.redraw();
}

/// Closes any open Design Canvas tab in the right panel.
pub fn closeDesignCanvas(a: *App) void {
    const p = &a.panels;
    var i = p.tabs.items.len;
    while (i > 0) {
        i -= 1;
        if (p.tabs.items[i].kind == .design_canvas) closeTab(a, i);
    }
}

fn openDiffs(a: *App) void {
    const p = &a.panels;
    if (p.scope == .workingTree and p.w_diffs == null) {
        p.w_diffs = a.send_(requests.watchDiffs(host(a)), .of(App, a, onDiffs));
    }
    fetchDiff(a);
}

pub fn setScope(a: *App, s: Scope) void {
    a.panels.scope = s;
    a.panels.scope_menu = false;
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

fn changedFor(a: *const App, v: std.json.Value) bool {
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
        const sum = d.object.get("checksum") orelse return true;
        const have = if (a.panels.diff) |x| x.checksum else "";
        return sum != .string or !std.mem.eql(u8, sum.string, have);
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
    const dir = cwd(a) orelse {
        p.diff_loading = false;
        return;
    };
    p.diff_loading = true;
    a.request(requests.getDiff(dir, @tagName(p.scope), if (p.scope == .branch) p.base_ref else null, if (p.scope == .turn) a.selected else null, host(a)), .of(App, a, onDiff));
}

fn onDiff(a: *App, _: u64, r: rpc.Reply) void {
    const p = &a.panels;
    p.diff_loading = false;
    if (p.diff_error) |e| a.retireSlice(e);
    p.diff_error = null;
    switch (r) {
        .ok => |v| {
            if (v != .object) return;
            var next: Diff = .{ .arena = .init(p.gpa) };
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
    a.panels.selected_diff_file = @intCast(next);
    a.panels.selected_diff_hunk = 0;
    a.panels.diff_scroll_to_selected = true;
    _ = a.panels.folded.remove(d.files[a.panels.selected_diff_file].path);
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

pub fn openCommentDraft(a: *App, path: []const u8, hunk_ix: usize, line_ix: ?usize, line_no: ?u32) void {
    const p = &a.panels;
    const dup = p.gpa.dupe(u8, path) catch return;
    if (p.comment_draft) |*old| freeCommentDraft(p.gpa, old);
    p.comment_draft = .{
        .path = dup,
        .hunk_ix = hunk_ix,
        .line_ix = line_ix,
        .line_no = line_no,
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

pub fn saveCommentDraft(a: *App) void {
    const p = &a.panels;
    var draft = p.comment_draft orelse return;
    p.comment_draft = null;
    defer freeCommentDraft(p.gpa, &draft);

    const trimmed = std.mem.trim(u8, draft.text.text(), " \t\r\n");
    if (trimmed.len == 0) {
        a.redraw();
        return;
    }
    const dup_path = p.gpa.dupe(u8, draft.path) catch return;
    errdefer p.gpa.free(dup_path);
    const dup_body = p.gpa.dupe(u8, trimmed) catch return;
    errdefer p.gpa.free(dup_body);

    const id = p.next_diff_comment_id;
    p.next_diff_comment_id +%= 1;
    p.diff_comments.append(p.gpa, .{
        .id = id,
        .path = dup_path,
        .hunk_ix = draft.hunk_ix,
        .line_ix = draft.line_ix,
        .line_no = draft.line_no,
        .body = dup_body,
    }) catch return;
    a.redraw();
}

pub fn deleteDiffComment(a: *App, id: u64) void {
    const p = &a.panels;
    for (p.diff_comments.items, 0..) |cm, ix| {
        if (cm.id == id) {
            const removed = p.diff_comments.orderedRemove(ix);
            p.gpa.free(removed.path);
            p.gpa.free(removed.body);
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
    a.view.focus_composer = true;
    a.redraw();
}

pub fn commentOnDiffFile(a: *App, f: diff.File) void {
    var buf: [512]u8 = undefined;
    const prefix = std.fmt.bufPrint(&buf, "Regarding `{s}`: ", .{f.path}) catch return;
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
    a.view.focus_composer = true;
    a.redraw();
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

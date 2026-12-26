//! The Artifacts pane's effects: which item a chat's tab shows, whether the
//! person has seen what arrived, and what a live transcript frame does to the
//! pane (`artifact_viewer.zig` holds the rules). The tab is
//! `Tab{ .kind = .artifacts, .path = <chat id>, .browser = <the shown item's
//! web view> }`, so the browser surface mounts, hides and tears it down.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const App = @import("app.zig").App;
const viewer = @import("artifact_viewer.zig");
const art = @import("artifact_url.zig");
const saved = @import("saved_view.zig");
const artifacts = @import("app_artifacts.zig");
const browser = @import("app_browser.zig");
const panels = @import("app_panels.zig");
const Allocator = std.mem.Allocator;

/// What the pane remembers about one chat, for as long as the app runs.
pub const ChatState = struct {
    /// The pane tracks the newest activity: a new item, or one updated.
    /// Picking an older item turns it off; the newest, the pill and the
    /// shortcut turn it on.
    following: bool = true,
    /// A transcript frame for this chat has been read: the first one only
    /// records, whether or not it is a reset (a transcript promoted from a
    /// split pane carries items nobody saw arrive).
    primed: bool = false,
    /// The shown item changed while its tab was out of sight.
    stale: bool = false,
    /// The key of the item the tab shows (owned).
    current: ?[]u8 = null,
    /// Keys the person hasn't seen shown (owned).
    unseen: std.StringHashMapUnmanaged(void) = .empty,
    /// The signature each item had when a frame last named it (owned keys).
    sigs: std.StringHashMapUnmanaged(u64) = .empty,

    pub fn deinit(s: *ChatState, gpa: Allocator) void {
        if (s.current) |c| gpa.free(c);
        var u = s.unseen.keyIterator();
        while (u.next()) |k| gpa.free(k.*);
        s.unseen.deinit(gpa);
        var g = s.sigs.keyIterator();
        while (g.next()) |k| gpa.free(k.*);
        s.sigs.deinit(gpa);
        s.* = .{};
    }
};

pub const State = struct {
    chats: std.StringHashMapUnmanaged(ChatState) = .empty,
    titles: viewer.TitleCache = .{},
    /// The switcher's popup in the header, and where its button was.
    switcher_open: bool = false,
    switcher_anchor: ?nanoui.ui.Rect = null,

    pub fn deinit(s: *State, gpa: Allocator) void {
        var it = s.chats.iterator();
        while (it.next()) |kv| {
            gpa.free(kv.key_ptr.*);
            kv.value_ptr.deinit(gpa);
        }
        s.chats.deinit(gpa);
        s.titles.deinit(gpa);
        s.* = .{};
    }
};

/// `chat`'s remembered state, if it has any.
pub fn chatState(a: *const App, chat: []const u8) ?*ChatState {
    return a.artifact_viewer.chats.getPtr(chat);
}

fn ensureChat(a: *App, chat: []const u8) ?*ChatState {
    const s = &a.artifact_viewer;
    if (s.chats.getPtr(chat)) |c| return c;
    const key = a.gpa.dupe(u8, chat) catch return null;
    s.chats.put(a.gpa, key, .{}) catch {
        a.gpa.free(key);
        return null;
    };
    return s.chats.getPtr(chat);
}

/// The index in `panels.tabs` of `chat`'s Artifacts tab.
pub fn tabIndex(a: *const App, chat: []const u8) ?usize {
    for (a.panels.tabs.items, 0..) |t, i| if (t.kind == .artifacts and std.mem.eql(u8, t.path, chat)) return i;
    return null;
}

/// The key of the item the selected chat's tab shows.
pub fn currentKey(a: *const App) ?[]const u8 {
    const chat = a.selected orelse return null;
    const st = chatState(a, chat) orelse return null;
    return st.current;
}

pub fn isFollowing(a: *const App) bool {
    const chat = a.selected orelse return true;
    const st = chatState(a, chat) orelse return true;
    return st.following;
}

pub fn isUnseen(a: *const App, key: []const u8) bool {
    const chat = a.selected orelse return false;
    const st = chatState(a, chat) orelse return false;
    return st.unseen.contains(key);
}

pub fn anyUnseen(a: *const App) bool {
    const chat = a.selected orelse return false;
    const st = chatState(a, chat) orelse return false;
    return st.unseen.count() > 0;
}

/// The selected chat's items, in the transcript's order, as the composer's
/// pill and the pane's switcher read them. They live in `arena`.
pub fn items(a: *App, arena: Allocator) []viewer.Item {
    if (a.selected == null) return &.{};
    return viewer.collect(arena, a.gpa, &a.artifact_viewer.titles, a.transcript.entries.items, false) catch &.{};
}

fn isCurrent(st: *const ChatState, key: []const u8) bool {
    return if (st.current) |c| std.mem.eql(u8, c, key) else false;
}

fn setCurrent(a: *App, st: *ChatState, key: []const u8) void {
    const owned = a.gpa.dupe(u8, key) catch return;
    if (st.current) |old| a.gpa.free(old);
    st.current = owned;
}

fn markUnseen(a: *App, st: *ChatState, key: []const u8) void {
    if (st.unseen.contains(key)) return;
    const owned = a.gpa.dupe(u8, key) catch return;
    st.unseen.put(a.gpa, owned, {}) catch {
        a.gpa.free(owned);
        return;
    };
    a.redraw();
}

fn clearUnseen(a: *App, st: *ChatState, key: []const u8) bool {
    const kv = st.unseen.fetchRemove(key) orelse return false;
    a.gpa.free(kv.key);
    a.redraw();
    return true;
}

fn recordSig(a: *App, st: *ChatState, key: []const u8, sig: u64) void {
    if (st.sigs.getPtr(key)) |slot| {
        slot.* = sig;
        return;
    }
    const owned = a.gpa.dupe(u8, key) catch return;
    st.sigs.put(a.gpa, owned, sig) catch a.gpa.free(owned);
}

/// Where the right pane stands for `chat`.
fn paneState(a: *const App, chat: []const u8) viewer.Pane {
    const p = &a.panels;
    if (!p.host_open) return .closed;
    // Settings, the Write page and a Bots page sit over the pane.
    if (a.view.settings_open or a.view.write_open or a.bots.page != .none) return .other;
    const t = p.activeTab() orelse return .empty;
    return if (t.kind == .artifacts and std.mem.eql(u8, t.path, chat)) .viewer else .other;
}

/// After a transcript frame for the selected chat was applied. A reset (a
/// history load, a chat switch, a reconnect) and the first frame for a chat
/// only record what is there. A live frame can open the pane, switch it,
/// load its page again, or leave a mark that something is new.
pub fn onTranscriptFrame(a: *App, was_reset: bool) void {
    const chat = a.selected orelse return;
    const st = ensureChat(a, chat) orelse return;
    if (!was_reset and st.primed and !st.stale and !a.transcript.artifacts_dirty) return;
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const list = viewer.collect(arena.allocator(), a.gpa, &a.artifact_viewer.titles, a.transcript.entries.items, true) catch return;
    a.transcript.artifacts_dirty = false;
    const record_only = was_reset or !st.primed;
    st.primed = true;
    for (list) |item| {
        const prev = st.sigs.get(item.key);
        const shown = isCurrent(st, item.key);
        if (record_only) {
            // A page changed behind the pane's back loads again when seen.
            if (shown) if (prev) |before| if (before != item.sig) {
                st.stale = true;
            };
            recordSig(a, st, item.key, item.sig);
            continue;
        }
        const ev = viewer.classify(prev, item.sig, shown) orelse continue;
        recordSig(a, st, item.key, item.sig);
        react(a, chat, st, item, ev);
    }
    if (st.stale and paneState(a, chat) == .viewer) refreshChat(a, chat);
}

/// What the behaviour table says to do for `ev` on `item`.
fn react(a: *App, chat: []const u8, st: *ChatState, item: viewer.Item, ev: viewer.Event) void {
    // A page is a file on the computer its chat runs on: from another one
    // it can only be said so by an explicit open.
    if (item.kind == .page and browser.savedViewRefusal(a, chat) != null) return;
    const action = viewer.decide(ev, paneState(a, chat), st.following);
    // The shown item changed where it cannot be looked at: load it when it is.
    if (ev == .updated_shown and action != .refresh) st.stale = true;
    switch (action) {
        .none => {},
        .mark_unseen => markUnseen(a, st, item.key),
        .background_unseen => {
            const had_tab = tabIndex(a, chat) != null;
            if (!had_tab) st.following = true;
            if (st.following) _ = showItem(a, chat, st, item, .{ .activate = false, .seen = false });
            markUnseen(a, st, item.key);
        },
        .open_and_show => {
            // A refused open (Settings is up, another pane has the chat)
            // loses nothing: the pill and the key still reach the item.
            if (browser.sourceOwner(a, chat) == null) return markUnseen(a, st, item.key);
            st.following = true;
            if (!showItem(a, chat, st, item, .{ .activate = true, .seen = true })) markUnseen(a, st, item.key);
        },
        .show => _ = showItem(a, chat, st, item, .{ .activate = false, .seen = true }),
        .refresh => refreshChat(a, chat),
    }
}

const ShowOpts = struct {
    /// Bring the pane up on the tab.
    activate: bool,
    /// The item is on screen, so it is seen.
    seen: bool,
    /// Give the pane the keys (an open the person asked for).
    focus: bool = false,
    /// Say in a notice when the engine can't be asked for the page.
    notify: bool = false,
};

/// Show `item` in `chat`'s Artifacts tab, making the tab when there is none.
fn showItem(a: *App, chat: []const u8, st: *ChatState, item: viewer.Item, o: ShowOpts) bool {
    const p = &a.panels;
    var ix = tabIndex(a, chat);
    if (ix != null and isCurrent(st, item.key) and p.tabs.items[ix.?].browser != null) {
        p.tabs.items[ix.?].browser.?.title.set(item.title);
    } else {
        p.retired.ensureUnusedCapacity(p.gpa, 1) catch return false;
        const b = makeBrowser(a, chat, item) orelse return false;
        if (ix) |i| {
            // A hosted page and a generated one can't share a web view, and
            // the old one may still be read this frame: it retires.
            const old = p.tabs.items[i].browser;
            p.tabs.items[i].browser = b;
            if (old) |previous| retire(a, previous);
        } else {
            const path = a.gpa.dupe(u8, chat) catch {
                b.destroy();
                return false;
            };
            p.tabs.append(p.gpa, .{ .kind = .artifacts, .path = path, .browser = b }) catch {
                a.gpa.free(path);
                b.destroy();
                return false;
            };
            ix = p.tabs.items.len - 1;
        }
        setCurrent(a, st, item.key);
    }
    const tab_ix = ix.?;
    const b = p.tabs.items[tab_ix].browser.?;
    if (item.kind == .hosted and b.frame_url == null) {
        if (artifacts.ensureFrame(a, item.key, o.notify)) |url| b.loadFrame(url);
    }
    if (o.seen) _ = clearUnseen(a, st, item.key);
    if (o.activate) {
        p.host_open = true;
        if (a.view.strip.expanded != null) a.view.strip.expanded = .host;
        panels.showTab(a, tab_ix);
        if (o.focus) a.view.strip.focused = .host;
    }
    a.redraw();
    return true;
}

fn makeBrowser(a: *App, chat: []const u8, item: viewer.Item) ?*browser.Browser {
    const b = browser.Browser.create(a, chat) catch return null;
    b.focus_address = false;
    b.title.set(item.title);
    switch (item.kind) {
        .hosted => {
            var canon: [64]u8 = undefined;
            const url = art.canonicalUrl(&canon, item.key) orelse return fail(b);
            b.artifact_id = a.gpa.dupe(u8, item.key) catch return fail(b);
            b.url = a.gpa.dupe(u8, url) catch return fail(b);
        },
        .page => {
            const view = saved.View.init(.html, item.key) orelse return fail(b);
            b.url = view.url(a.gpa) catch return fail(b);
            b.saved_view = view;
        },
    }
    b.address.set(b.url);
    return b;
}

fn fail(b: *browser.Browser) ?*browser.Browser {
    b.destroy();
    return null;
}

/// Hide the view at once and keep it alive until the frame that may still
/// read it is over (`app_subagents.settleFrame` frees the retired). The
/// caller reserved the room.
fn retire(a: *App, b: *browser.Browser) void {
    if (comptime builtin.os.tag == .macos) if (b.native) |n| n.show(false);
    a.panels.retired.appendAssumeCapacity(.{ .kind = .browser, .browser = b });
}

/// Whether `key` names one of the selected chat's items.
pub fn isItem(a: *App, key: []const u8) bool {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    for (items(a, arena.allocator())) |item| if (std.mem.eql(u8, item.key, key)) return true;
    return false;
}

/// A request from the person for one of the selected chat's items (the
/// card's Open, a tool row, the switcher): it opens the pane on it. The
/// newest item follows the chat again; an older one pins the pane.
pub fn showKey(a: *App, key: []const u8) void {
    const chat = a.selected orelse return;
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const list = items(a, arena.allocator());
    for (list, 0..) |item, i| if (std.mem.eql(u8, item.key, key)) {
        return openExplicit(a, chat, item, i + 1 == list.len);
    };
}

/// The pill, the shortcut and the empty pane's row: the newest item.
pub fn showLatest(a: *App) void {
    const chat = a.selected orelse return;
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const list = items(a, arena.allocator());
    if (list.len == 0) return a.setNotice("This chat has no artifacts yet.");
    openExplicit(a, chat, list[list.len - 1], true);
}

fn openExplicit(a: *App, chat: []const u8, item: viewer.Item, newest: bool) void {
    if (item.kind == .page) if (browser.savedViewRefusal(a, chat)) |why| return a.setNotice(why);
    if (browser.sourceOwner(a, chat) == null) return;
    const st = ensureChat(a, chat) orelse return;
    st.following = newest;
    _ = showItem(a, chat, st, item, .{ .activate = true, .seen = true, .focus = true, .notify = true });
}

/// Load the selected chat's shown item again, in place.
pub fn refreshInPlace(a: *App) void {
    refreshChat(a, a.selected orelse return);
}

fn refreshChat(a: *App, chat: []const u8) void {
    const st = chatState(a, chat) orelse return;
    const key = st.current orelse return;
    const ix = tabIndex(a, chat) orelse return;
    const b = a.panels.tabs.items[ix].browser orelse return;
    st.stale = false;
    // A generated page is a file that does not change: only reload it.
    if (b.artifact_id == null) return b.reload();
    if (a.selected) |sel| if (std.mem.eql(u8, sel, chat)) {
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        for (items(a, arena.allocator())) |item| if (std.mem.eql(u8, item.key, key)) b.title.set(item.title);
    };
    // The page stays up until the new address arrives (`frameMinted`).
    artifacts.refreshFrame(a, key);
}

/// The engine minted a frame URL for `artifact_id` (`app_artifacts`): every
/// pane showing that artifact goes to it, once.
pub fn frameMinted(a: *App, artifact_id: []const u8) void {
    const e = a.hosted_artifacts.entries.getPtr(artifact_id) orelse return;
    const url = e.frame_url orelse return;
    for (a.panels.tabs.items) |t| {
        if (t.kind != .artifacts) continue;
        const b = t.browser orelse continue;
        const id = b.artifact_id orelse continue;
        if (std.mem.eql(u8, id, artifact_id)) b.loadFrame(url);
    }
}

/// The Artifacts tab at `tab_index` came to the front.
pub fn onShown(a: *App, tab_index: usize) void {
    if (tab_index >= a.panels.tabs.items.len) return;
    const t = a.panels.tabs.items[tab_index];
    if (t.kind != .artifacts) return;
    const st = chatState(a, t.path) orelse return;
    if (st.current) |key| _ = clearUnseen(a, st, key);
    if (st.stale) refreshChat(a, t.path);
}

/// The pane drew the item: it has been seen, and a stale page loads again.
/// (The pane can come back from under Settings without a tab change.)
pub fn markSeen(a: *App) void {
    const chat = a.selected orelse return;
    const st = chatState(a, chat) orelse return;
    if (st.current) |key| _ = clearUnseen(a, st, key);
    if (st.stale) refreshChat(a, chat);
}

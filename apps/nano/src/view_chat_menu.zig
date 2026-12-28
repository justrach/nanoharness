//! A session row's menu, as the GPUI app's (shell.rs `ChatMenuPage`):
//! Rename…, Pin or Unpin, Archive, Copy (a page of what to copy), and
//! Delete…, with the rename and delete dialogs (`popover::dialog_card`).
const std = @import("std");
const rules = @import("rules.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const menu_surface = @import("menu_surface.zig");
const workspace = @import("workspace.zig");
const handoff = @import("continue_agent.zig");
const App = @import("app.zig").App;

pub const Page = enum { root, copy, agents };

/// The open menu: whose, where it opened, which page.
pub const Menu = struct {
    id: std.ArrayList(u8) = .empty,
    at: ui.Point = .{},
    page: Page = .root,
    workspace_id: ?[16]u8 = null,
    open: bool = false,
    /// The "…" button it opened from, which toggles it: a press there isn't
    /// a press outside.
    trigger: ?ui.Rect = null,
};

/// The dialogs a menu row leads to.
pub const Dialogs = struct {
    rename: ?std.ArrayList(u8) = null,
    name: ui.TextBuffer = .{},
    focus_name: bool = false,
    delete: ?std.ArrayList(u8) = null,
    /// They're a project's (the project menu's Rename… and Remove…), not
    /// a session's.
    space: bool = false,
    /// `delete` asks about signing out of sync; its id is empty.
    sign_out: bool = false,

    pub fn deinit(d: *Dialogs, gpa: std.mem.Allocator) void {
        @import("text_buffer.zig").deinit(&d.name);
        if (d.rename) |*r| r.deinit(gpa);
        if (d.delete) |*r| r.deinit(gpa);
    }
};

pub fn open(a: *App, chat_id: []const u8, at: ui.Point) void {
    @import("view.zig").closeTransientPopovers(a);
    const m = &a.view.chat_menu;
    m.id.clearRetainingCapacity();
    m.id.appendSlice(a.gpa, chat_id) catch return;
    m.at = at;
    m.page = .root;
    m.workspace_id = a.external_navigation.locator(a);
    m.open = true;
    a.view.chat_menu_cursor = 0;
    a.view.chat_menu_rows = 0;
    a.view.chat_menu_activate = false;
    m.trigger = null;
}

/// The row's "…" button: opens the chat's menu hung below it, clear of it,
/// or closes it when it's already open for that chat.
pub fn toggleFrom(a: *App, chat_id: []const u8, button: ui.Rect) void {
    const m = &a.view.chat_menu;
    if (m.open and std.mem.eql(u8, m.id.items, chat_id)) return close(a);
    open(a, chat_id, .{ .x = button.x, .y = button.y + button.h + 4 });
    m.trigger = button;
}

fn close(a: *App) void {
    a.view.chat_menu.open = false;
    a.view.chat_menu_activate = false;
}

fn copyRowIndex(a: *const App) usize {
    const ch = a.findChat(a.view.chat_menu.id.items) orelse return 3;
    return if (std.mem.eql(u8, ch.harness orelse "", "graff")) 4 else 3;
}

pub fn keys(c: *ui.Context, a: *App) bool {
    const m = &a.view.chat_menu;
    if (!m.open) return false;
    const S = ui.Shortcut;
    if (c.shortcut(.{ .key = S.escape }) or c.input.key == .escape) {
        close(a);
        c.input.key = null;
        a.redraw();
        return true;
    }
    const count = a.view.chat_menu_rows;
    if (count > 0) {
        if (c.shortcut(.{ .key = S.down })) {
            a.view.chat_menu_cursor = rules.menuStep(a.view.chat_menu_cursor, count, 1) orelse 0;
            a.redraw();
            return true;
        }
        if (c.shortcut(.{ .key = S.up })) {
            a.view.chat_menu_cursor = rules.menuStep(a.view.chat_menu_cursor, count, -1) orelse 0;
            a.redraw();
            return true;
        }
        if (m.page == .root and c.shortcut(.{ .key = S.right })) {
            const idx = copyRowIndex(a);
            if (a.view.chat_menu_cursor == idx) {
                m.page = .copy;
            } else if (a.view.chat_menu_cursor == idx + 1 and count > idx + 2) {
                m.page = .agents;
            } else return false;
            a.view.chat_menu_cursor = 0;
            a.redraw();
            return true;
        }
        if (m.page != .root and c.shortcut(.{ .key = S.left })) {
            a.view.chat_menu_cursor = copyRowIndex(a) + @as(usize, @intFromBool(m.page == .agents));
            m.page = .root;
            a.redraw();
            return true;
        }
        if (c.shortcut(.{ .key = S.enter }) or c.shortcut(.{ .key = ' ' })) {
            a.view.chat_menu_activate = true;
            a.redraw();
            return true;
        }
    }
    return false;
}

/// Whether a menu or dialog of these is up, for Escape.
pub fn anyOpen(a: *const App) bool {
    return a.view.chat_menu.open or anyDialog(a);
}

/// A dialog is up: it has the keys.
pub fn anyDialog(a: *const App) bool {
    return a.view.dialogs.rename != null or a.view.dialogs.delete != null;
}

/// Rename… on a project (`open_rename_space`): its name to edit.
pub fn renameSpace(a: *App, space: workspace.Space) void {
    var id: std.ArrayList(u8) = .empty;
    id.appendSlice(a.gpa, space.id) catch return;
    if (a.view.dialogs.rename) |*old| old.deinit(a.gpa);
    a.view.dialogs.rename = id;
    a.view.dialogs.space = true;
    a.view.dialogs.name.set(space.name);
    a.view.dialogs.focus_name = true;
}

/// Remove… on a project: asks first (`delete_space_confirm`).
pub fn removeSpace(a: *App, space_id: []const u8) void {
    var id: std.ArrayList(u8) = .empty;
    id.appendSlice(a.gpa, space_id) catch return;
    if (a.view.dialogs.delete) |*old| old.deinit(a.gpa);
    a.view.dialogs.delete = id;
    a.view.dialogs.space = true;
    a.view.dialogs.sign_out = false;
}

/// "Sign out of sync" while chats run on this computer: asks first.
pub fn askSignOut(a: *App) void {
    endDelete(a);
    a.view.dialogs.delete = .empty;
    a.view.dialogs.sign_out = true;
    a.redraw();
}

/// History and the row menu share the same confirmed deletion flow.
pub fn deleteChat(a: *App, chat_id: []const u8) void {
    var id: std.ArrayList(u8) = .empty;
    id.appendSlice(a.gpa, chat_id) catch return;
    if (a.view.dialogs.delete) |*old| old.deinit(a.gpa);
    a.view.dialogs.delete = id;
    a.view.dialogs.space = false;
    a.view.dialogs.sign_out = false;
}

/// Escape: the dialog, else the menu.
pub fn dismiss(a: *App) void {
    if (a.view.dialogs.rename != null) return endRename(a);
    if (a.view.dialogs.delete != null) return endDelete(a);
    close(a);
}

const phi: f32 = 1.618;

/// The menu and the dialogs, over everything.
pub fn overlays(c: *ui.Context, a: *App, k: theme.Colors) void {
    menu(c, a, k);
    renameDialog(c, a, k);
    deleteDialog(c, a, k);
}

fn menu(c: *ui.Context, a: *App, k: theme.Colors) void {
    const m = &a.view.chat_menu;
    if (!m.open) {
        a.view.chat_menu_rows = 0;
        a.view.chat_menu_activate = false;
        return;
    }
    const ch = a.findChat(m.id.items) orelse return close(a);
    a.view.chat_menu_rows = 0;
    var cursor_node: ?u32 = null;
    defer {
        a.view.chat_menu_activate = false;
        if (a.view.chat_menu_rows > 0 and a.view.chat_menu_cursor >= a.view.chat_menu_rows) {
            a.view.chat_menu_cursor = 0;
        }
    }
    {
        // A press anywhere else closes it (`on_mouse_down_out`).
        if (kit.pressedOutside(c, m.trigger)) return close(a);
    }
    if (m.page == .agents and !handoff.available(c.alloc(), a, ch)) return close(a);
    const w: f32 = if (m.page == .agents) 256 else 216;
    const h = a.view.chat_menu_h orelse 200;
    const x = rules.snapToWindow(m.at.x, w, c.size.w, 8);
    const y = rules.snapToWindow(m.at.y, h, c.size.h, 8);
    const card = menu_surface.panel(c, k, .{ .x = x, .y = y, .w = w, .max_h = c.size.h - 16, .scroll_y = m.page == .agents });
    defer card.end();
    kit.rememberHeight(c, card, &a.view.chat_menu_h);
    switch (m.page) {
        .root => {
            const pinned = isPinned(a, ch.id);
            if (row(c, a, k, &cursor_node, .pen, "Rename…", k.muted, k.text.alpha(0.9), false)) return startRename(a, ch);
            if (row(c, a, k, &cursor_node, .pin, if (pinned) "Unpin" else "Pin", k.muted, k.text.alpha(0.9), false)) {
                close(a);
                return setPinned(a, ch.id, !pinned);
            }
            var key_buf: [64]u8 = undefined;
            // The key archives the open chat, so only its menu prints it.
            const open_chat = if (a.selected) |id| std.mem.eql(u8, id, ch.id) else false;
            const archive_key = if (open_chat) @import("view_menu_kit.zig").bindingBadge(&key_buf, &a.settings, "archiveSession") else "";
            if (rowHint(c, a, k, &cursor_node, .@"archive-minimalistic", "Archive", k.muted, k.text.alpha(0.9), false, archive_key)) {
                close(a);
                return a.setArchived(ch.id, true);
            }
            if (std.mem.eql(u8, ch.harness orelse "", "graff")) {
                const label = if (ch.acp_v2_preview) "Use ACP v1" else "Try ACP v2 Preview";
                if (row(c, a, k, &cursor_node, .pen, label, k.muted, k.text.alpha(0.9), false)) {
                    close(a);
                    return @import("app_agent.zig").toggleChatAcpPreview(a, ch);
                }
            }
            if (row(c, a, k, &cursor_node, .copy, "Copy", k.muted, k.text.alpha(0.9), true)) {
                m.page = .copy;
                a.view.chat_menu_cursor = 0;
                a.view.chat_menu_activate = false;
                return;
            }
            if (open_chat and handoff.available(c.alloc(), a, ch) and
                row(c, a, k, &cursor_node, .@"git-branch", "Continue with…", k.muted, k.text.alpha(0.9), true))
            {
                m.page = .agents;
                a.view.chat_menu_cursor = 0;
                return;
            }
            separator(c, k, w);
            if (row(c, a, k, &cursor_node, .@"trash-bin-minimalistic", "Delete…", k.danger, k.danger, false)) {
                close(a);
                deleteChat(a, ch.id);
            }
        },
        .agents => {
            if (row(c, a, k, &cursor_node, .@"alt-arrow-left", "Back", k.muted, k.text.alpha(0.9), false)) {
                m.page = .root;
                a.view.chat_menu_cursor = copyRowIndex(a) + 1;
                return;
            }
            {
                const note = ui.div(c).column().wFull().px(8).py(4);
                defer note.end();
                ui.text(c, "Review the draft in a new tab. Sending may charge the selected agent’s account.", .{ .size = 12, .line_height = 17, .wrap = true, .color = k.muted });
            }
            separator(c, k, w);
            for (a.harnesses.items) |harness| {
                if (!handoff.destination(ch, harness)) continue;
                ui.key(c, c.print("continue-agent-{s}", .{harness.id}));
                const mark = icons.harnessMark(harness.id);
                if (row(c, a, k, &cursor_node, mark.name, harness.name, mark.brand orelse k.muted, k.text.alpha(0.9), false)) {
                    close(a);
                    return handoff.prepare(c.alloc(), a, ch, harness);
                }
            }
        },
        .copy => {
            if (row(c, a, k, &cursor_node, .@"alt-arrow-left", "Back", k.muted, k.text.alpha(0.9), false)) {
                m.page = .root;
                a.view.chat_menu_cursor = copyRowIndex(a);
                a.view.chat_menu_activate = false;
                return;
            }
            separator(c, k, w);
            if (copyPath(ch)) |path| if (row(c, a, k, &cursor_node, .copy, "Path", k.muted, k.text.alpha(0.9), false)) return copied(c, a, path, "Path copied");
            if (row(c, a, k, &cursor_node, .copy, "CodeGraff conversation link", k.muted, k.text.alpha(0.9), false)) {
                var buf: [512]u8 = undefined;
                const link = a.external_navigation.conversationLink(&buf, a, ch.id) orelse return close(a);
                return copied(c, a, link, "CodeGraff conversation link copied");
            }
            if (ch.harness_session_id) |sid| if (std.mem.trim(u8, sid, " ").len > 0) {
                if (ch.harness) |hn| if (std.mem.eql(u8, hn, "codex")) {
                    var buf: [512]u8 = undefined;
                    if (row(c, a, k, &cursor_node, .copy, "Codex conversation link", k.muted, k.text.alpha(0.9), false))
                        return copied(c, a, std.fmt.bufPrint(&buf, "codex://threads/{s}", .{encode(c, std.mem.trim(u8, sid, " "))}) catch return, "Codex conversation link copied");
                };
                if (row(c, a, k, &cursor_node, .copy, "CodeGraff session ID", k.muted, k.text.alpha(0.9), false)) return copied(c, a, std.mem.trim(u8, sid, " "), "CodeGraff session ID copied");
            };
        },
    }
}

fn copied(c: *ui.Context, a: *App, text: []const u8, note: []const u8) void {
    c.clipboard.write(c.clipboard.ctx, text);
    a.setNotice(note);
    close(a);
}

/// `menu_row`: a 16-point icon, 10 points, the label at 13; single active
/// cursor highlight shared between pointer hover and arrow-key stepping.
fn row(c: *ui.Context, a: *App, k: theme.Colors, cursor_node: *?u32, icon: icons.Name, label: []const u8, tint: ui.Color, color: ui.Color, onward: bool) bool {
    return rowHint(c, a, k, cursor_node, icon, label, tint, color, onward, "");
}

/// `row` with its shortcut's badge at the right end.
fn rowHint(c: *ui.Context, a: *App, k: theme.Colors, cursor_node: *?u32, icon: icons.Name, label: []const u8, tint: ui.Color, color: ui.Color, onward: bool, badge: []const u8) bool {
    const idx = a.view.chat_menu_rows;
    a.view.chat_menu_rows += 1;
    var r = ui.div(c).row().wFull().px(8).py(6).gap(10).itemsCenter().rounded(menu_surface.inner_radius);
    if (r.hovered() and a.view.chat_menu_cursor != idx) {
        if (cursor_node.*) |previous| c.node(previous).style.background = null;
        a.view.chat_menu_cursor = idx;
        c.changed = true;
    }
    const lit = a.view.chat_menu_cursor == idx;
    if (lit) {
        r = r.bg(k.selected);
        cursor_node.* = r.index;
    }
    defer r.end();
    const activated = @import("control_behavior.zig").activate(c, r.control(), k, label, true, lit);
    icons.icon(c, icon, 16, tint, 0);
    const t = ui.div(c).row().grow().w(0);
    {
        defer t.end();
        ui.text(c, label, .{ .size = 13, .line_height = 13 * phi, .color = if ((lit or r.hovered()) and color.r == k.text.r) k.text else color });
    }
    @import("view_menu_kit.zig").hintText(c, k, badge);
    if (onward) icons.icon(c, .@"alt-arrow-right", 14, k.muted, 0);
    return activated or (a.view.chat_menu_activate and lit);
}

fn separator(c: *ui.Context, k: theme.Colors, w: f32) void {
    menu_surface.separator(c, k, w);
}

pub fn isPinned(a: *const App, id: []const u8) bool {
    for (a.settings.pins.items) |p| if (std.mem.eql(u8, p, id)) return true;
    return false;
}

/// Pin after the last pin, or unpin (`set_chat_pinned`).
pub fn setPinned(a: *App, id: []const u8, on: bool) void {
    var next: std.ArrayList([]const u8) = .empty;
    defer next.deinit(a.gpa);
    for (a.settings.pins.items) |p| if (!std.mem.eql(u8, p, id)) next.append(a.gpa, p) catch return;
    if (on) next.append(a.gpa, id) catch return;
    a.settings.setPins(next.items);
    if (on) a.view.pinned_open = true;
}

/// The chat's folder, when it's an absolute path on its host (`chat_copy_path`).
pub fn copyPath(ch: workspace.Chat) ?[]const u8 {
    const p = std.mem.trim(u8, ch.cwd orelse return null, " \t\n");
    if (p.len == 0) return null;
    const drive = p.len >= 3 and std.ascii.isAlphabetic(p[0]) and p[1] == ':' and (p[2] == '/' or p[2] == '\\');
    return if (p[0] == '/' or drive or std.mem.startsWith(u8, p, "\\\\")) p else null;
}

/// `harness://open/chat/<id>?workspace=<locator>`, the locator the first 16
/// hex digits of SHA-256 of "Local\0device:<id>" for a local workspace
/// (links.rs `workspace_locator`, `harness_conversation_link`).
pub fn conversationLink(buf: []u8, chat_id: []const u8, device_id: []const u8) ?[]const u8 {
    if (device_id.len == 0) return null;
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update("Local\x00device:");
    h.update(device_id);
    var digest: [32]u8 = undefined;
    h.final(&digest);
    const hex = std.fmt.bytesToHex(digest, .lower);
    var w: std.Io.Writer = .fixed(buf);
    w.writeAll("harness://open/chat/") catch return null;
    encodeTo(&w, chat_id) catch return null;
    w.print("?workspace={s}", .{hex[0..16]}) catch return null;
    return w.buffered();
}

/// Percent-encoded but for letters, digits and `-_.~` (`encode_component`).
fn encodeTo(w: *std.Io.Writer, s: []const u8) !void {
    for (s) |b| {
        if (std.ascii.isAlphanumeric(b) or b == '-' or b == '_' or b == '.' or b == '~') try w.writeByte(b) else try w.print("%{X:0>2}", .{b});
    }
}

fn encode(c: *ui.Context, s: []const u8) []const u8 {
    var w: std.Io.Writer.Allocating = .init(c.alloc());
    encodeTo(&w.writer, s) catch return s;
    return w.written();
}

pub fn renameChat(a: *App, ch: workspace.Chat) void {
    startRename(a, ch);
}

fn startRename(a: *App, ch: workspace.Chat) void {
    close(a);
    var id: std.ArrayList(u8) = .empty;
    id.appendSlice(a.gpa, ch.id) catch return;
    if (a.view.dialogs.rename) |*old| old.deinit(a.gpa);
    a.view.dialogs.rename = id;
    a.view.dialogs.space = false;
    a.view.dialogs.name.set(ch.title orelse "");
    a.view.dialogs.focus_name = true;
}

/// The scrim a dialog sits on, centring it. Keyed: its field keeps the
/// focus when a menu drawn before it goes.
pub fn scrim(c: *ui.Context, k: theme.Colors) ui.Div {
    ui.key(c, "dialog-scrim");
    const d = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(6).bg(.{ .a = if (k.dark) 0.35 else 0.32 }).center();
    _ = d.interaction();
    return d;
}

/// The dialog card (`dialog_card`): 360 wide, 20 in (and its border),
/// rounded 16.
pub fn dialog(c: *ui.Context, k: theme.Colors) ui.Div {
    ui.key(c, "dialog-card");
    const reveal = ui.motion.springFrame(c, .default, .{
        .initial = .{ .opacity = 0, .scale = 0.97, .y = 6 },
        .target = .{ .opacity = 1, .scale = 1, .y = 0 },
    });
    var d = ui.div(c).w(360).p(21).column().rounded(16).motion(reveal)
        .bg(if (k.frosted) .transparent else k.composer)
        .border(if (k.dark) ui.Color{ .r = 1, .g = 1, .b = 1, .a = 0.10 } else ui.Color{ .a = 0.135 }).borderW(1);
    if (!k.frosted) d = kit.shadowLg(d);
    if (k.frosted) @import("view_palette.zig").frostedBackdropInset(c, k, d, 20);
    return d;
}

pub fn buttons(c: *ui.Context, k: theme.Colors, confirm: []const u8, danger: bool) enum { none, cancel, confirm } {
    _ = c.leaf(.{ .height = .{ .px = 16 } }, .none, null);
    const r = ui.div(c).row().wFull().gap(8).justifyEnd();
    defer r.end();
    const cb = @import("control_behavior.zig");
    var out: @TypeOf(buttons(c, k, confirm, danger)) = .none;
    {
        const b = ui.div(c).row().px(12).py(6).rounded(8).hover(k.ink(0.06));
        defer b.end();
        ui.text(c, "Cancel", .{ .size = 13, .line_height = kit.measured(13 * phi), .color = if (b.hovered()) k.text else k.muted });
        if (cb.activate(c, b.control(), k, "Cancel", true, false)) out = .cancel;
    }
    const fill = if (danger) k.danger else k.solid;
    const hover_fill = if (danger) k.danger.mix(k.text, 0.14) else k.solid.mix(k.muted, 0.14);
    const b = ui.div(c).row().px(12).py(6).rounded(8).bg(fill).hover(hover_fill);
    defer b.end();
    ui.text(c, confirm, .{ .size = 13, .line_height = kit.measured(13 * phi), .weight = .medium, .color = if (danger) k.onColor(fill) else k.on_solid });
    if (cb.activate(c, b.control(), k, confirm, true, true)) out = .confirm;
    return out;
}

fn renameDialog(c: *ui.Context, a: *App, k: theme.Colors) void {
    const id = (a.view.dialogs.rename orelse return).items;
    const back = scrim(c, k);
    defer back.end();
    const card = dialog(c, k);
    defer card.end();
    const space = a.view.dialogs.space;
    ui.text(c, if (space) "Rename project" else "Rename session", .{ .size = 15, .line_height = kit.measured(15 * phi), .weight = .semibold, .color = k.text });
    _ = c.leaf(.{ .height = .{ .px = 12 } }, .none, null);
    var submit = false;
    {
        const f = ui.div(c).row().wFull().px(13).py(9).rounded(8).border(k.ink(0.08)).borderW(1).bg(k.ink(0.04));
        defer f.end();
        const at = c.nodes.items.len;
        const r = ui.textField(c, &a.view.dialogs.name, .{ .width = .fill, .bare = true, .size = 14 });
        if (a.view.dialogs.focus_name) {
            c.focus = c.node(@intCast(at)).id;
            c.changed = true;
            a.view.dialogs.focus_name = false;
        }
        submit = r.submitted;
    }
    const pressed = buttons(c, k, "Rename", false);
    if (pressed == .cancel) return endRename(a);
    if (pressed == .confirm or submit) {
        const title = std.mem.trim(u8, a.view.dialogs.name.text(), " \t\n");
        if (title.len > 0) {
            if (space)
                a.call("Mutate", .{ .op = "renameSpace", .spaceId = id, .name = title }, .of(App, a, App.onNotice))
            else
                @import("app_optimistic.zig").renameChat(a, id, title);
        }
        endRename(a);
    }
}

fn endRename(a: *App) void {
    if (a.view.dialogs.rename) |*r| r.deinit(a.gpa);
    a.view.dialogs.rename = null;
}

fn deleteDialog(c: *ui.Context, a: *App, k: theme.Colors) void {
    const id = (a.view.dialogs.delete orelse return).items;
    if (a.view.dialogs.sign_out) return signOutDialog(c, a, k);
    if (a.view.dialogs.space) return removeSpaceDialog(c, a, k, id);
    const back = scrim(c, k);
    defer back.end();
    const card = dialog(c, k);
    defer card.end();
    const title = if (a.findChat(id)) |ch| (ch.title orelse "New session") else "New session";
    ui.text(c, "Delete session?", .{ .size = 15, .line_height = kit.measured(15 * phi), .weight = .semibold, .color = k.text });
    _ = c.leaf(.{ .height = .{ .px = 6 } }, .none, null);
    const gone = c.print("\u{201C}{s}\u{201D} will be permanently deleted. This can\u{2019}t be undone.", .{firstLine(title)});
    const own_copy = if (a.findChat(id)) |ch| workedInCopy(ch, a.findSpace(ch.space_id)) else false;
    const words = if (own_copy) c.print("{s} Its work is in its own copy of the project. Anything not merged back stays only there.", .{gone}) else gone;
    ui.text(c, words, .{ .size = 13, .line_height = 19, .wrap = true, .color = k.muted });
    const pressed = buttons(c, k, "Delete", true);
    if (pressed == .cancel) return endDelete(a);
    if (pressed == .confirm) {
        @import("app_optimistic.zig").deleteChat(a, id);
        a.forgetChat(id);
        endDelete(a);
    }
}

/// The chat worked in its own checkout: one Graff made, or a folder outside
/// its git project. A folder inside the project is still the project.
fn workedInCopy(ch: workspace.Chat, space: ?workspace.Space) bool {
    const cwd = ch.cwd orelse return false;
    if (@import("graff_worktree.zig").GraffWorktree.fromPath(cwd) != null) return true;
    const sp = space orelse return false;
    if (!sp.git or @import("view_session_footer.zig").checkoutOf(ch, sp) == .local) return false;
    const root = std.mem.trimEnd(u8, sp.path, "/");
    return !(std.mem.startsWith(u8, cwd, root) and (cwd.len == root.len or cwd[root.len] == '/'));
}

/// "Sign out of sync?": how many chats on this computer it stops.
fn signOutDialog(c: *ui.Context, a: *App, k: theme.Colors) void {
    const account = @import("app_account.zig");
    const back = scrim(c, k);
    defer back.end();
    const card = dialog(c, k);
    defer card.end();
    ui.text(c, "Sign out of sync?", .{ .size = 15, .line_height = kit.measured(15 * phi), .weight = .semibold, .color = k.text });
    _ = c.leaf(.{ .height = .{ .px = 6 } }, .none, null);
    // Counted as it's drawn: a chat may finish while this is open.
    const n = account.signOutStops(a);
    const words: []const u8 = switch (n) {
        0 => "No chats are running on this computer now.",
        1 => "1 chat running on this computer will stop.",
        else => c.print("{d} chats running on this computer will stop.", .{n}),
    };
    ui.text(c, words, .{ .size = 13, .line_height = 19, .wrap = true, .color = k.muted });
    switch (buttons(c, k, "Sign out", true)) {
        .none => {},
        .cancel => endDelete(a),
        .confirm => {
            endDelete(a);
            account.signOutNow(a);
        },
    }
}

/// "Remove project?" (`delete_space_confirm`): what goes with it, then
/// `deleteSpace`.
fn removeSpaceDialog(c: *ui.Context, a: *App, k: theme.Colors, id: []const u8) void {
    const back = scrim(c, k);
    defer back.end();
    const card = dialog(c, k);
    defer card.end();
    const space = a.findSpace(id);
    ui.text(c, "Remove project?", .{ .size = 15, .line_height = kit.measured(15 * phi), .weight = .semibold, .color = k.text });
    _ = c.leaf(.{ .height = .{ .px = 6 } }, .none, null);
    ui.text(c, removeCopy(c, a, id, space), .{ .size = 13, .line_height = 19, .wrap = true, .color = k.muted });
    const pressed = buttons(c, k, "Remove", true);
    if (pressed == .cancel) return endDelete(a);
    if (pressed == .confirm) {
        a.call("Mutate", .{ .op = "deleteSpace", .spaceId = id }, .of(App, a, App.onNotice));
        endDelete(a);
    }
}

/// How many sessions go with the project, and from which device.
fn removeCopy(c: *ui.Context, a: *const App, id: []const u8, space: ?workspace.Space) []const u8 {
    var count: usize = 0;
    for (a.chats.items) |ch| if (!ch.archived and ch.parent_chat_id == null and ch.space_id != null and std.mem.eql(u8, ch.space_id.?, id)) {
        count += 1;
    };
    const name = if (space) |s| s.name else "this project";
    const device = if (space) |s| known: {
        for (a.devices.items) |d| if (s.device_id != null and std.mem.eql(u8, d.id, s.device_id.?)) break :known d.name;
        break :known "its device";
    } else "its device";
    return if (count == 1)
        c.print("Removing \u{201C}{s}\u{201D} permanently deletes its 1 session on {s}. This can\u{2019}t be undone.", .{ name, device })
    else
        c.print("Removing \u{201C}{s}\u{201D} permanently deletes its {d} sessions on {s}. This can\u{2019}t be undone.", .{ name, count, device });
}

fn endDelete(a: *App) void {
    if (a.view.dialogs.delete) |*r| r.deinit(a.gpa);
    a.view.dialogs.delete = null;
    a.view.dialogs.sign_out = false;
}

fn firstLine(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, '\n') orelse s.len];
}

const testing = std.testing;

test "the conversation link and the copied path as the GPUI app's" {
    var buf: [512]u8 = undefined;
    const link = conversationLink(&buf, "chat 1", "dev").?;
    try testing.expect(std.mem.startsWith(u8, link, "harness://open/chat/chat%201?workspace="));
    try testing.expectEqual(@as(usize, "harness://open/chat/chat%201?workspace=".len + 16), link.len);
    try testing.expect(conversationLink(&buf, "x", "") == null);
    var ch: workspace.Chat = .{ .id = "c", .title = null, .space_id = null, .archived = false, .preview = null, .harness = null, .model = null, .cwd = " /work/fieldnotes " };
    try testing.expectEqualStrings("/work/fieldnotes", copyPath(ch).?);
    ch.cwd = "relative/path";
    try testing.expect(copyPath(ch) == null);
    ch.cwd = "C:\\work";
    try testing.expect(copyPath(ch) != null);
}

test "ux sidebar: only a checkout of its own counts as a copy of the project" {
    const project: workspace.Space = .{ .id = "p", .path = "/work/notes", .name = "notes", .git = true };
    var ch: workspace.Chat = .{ .id = "c", .title = null, .space_id = "p", .archived = false, .preview = null, .harness = null, .model = null, .cwd = null };
    try testing.expect(!workedInCopy(ch, project));
    for ([_][]const u8{ "/work/notes", "/work/notes/", "/work/notes/drafts" }) |cwd| {
        ch.cwd = cwd;
        try testing.expect(!workedInCopy(ch, project));
    }
    for ([_][]const u8{ "/work/notes/.graff/worktrees/amber-fern", "/work/notes-two", "/copies/amber-fern" }) |cwd| {
        ch.cwd = cwd;
        try testing.expect(workedInCopy(ch, project));
    }
    // Without git there are no copies, only another folder.
    var plain = project;
    plain.git = false;
    ch.cwd = "/copies/amber-fern";
    try testing.expect(!workedInCopy(ch, plain));
    try testing.expect(!workedInCopy(ch, null));
}

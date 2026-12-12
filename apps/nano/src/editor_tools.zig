//! Per-buffer tools. Never intercept composer keys or change the workspace preset.
const std = @import("std");
const ui = @import("nanoui").ui;
const Colors = @import("theme.zig").Colors;
const files = @import("app_file_editor.zig");
const Editor = files.Editor;
const find = @import("editor_find.zig");

pub const Search = struct {
    mode: enum { closed, find, replace, line } = .closed,
    query: ui.TextBuffer = .{},
    replacement: ui.TextBuffer = .{},
    line: ui.TextBuffer = .{},
    match: ?usize = null,
    note: ?[]const u8 = null,

    pub fn deinit(s: *Search) void {
        s.query.deinit();
        s.replacement.deinit();
        s.line.deinit();
    }
    fn close(s: *Search, e: *Editor) void {
        s.mode = .closed;
        e.buffer.focus();
        s.note = null;
    }
    fn next(s: *Search, e: *Editor, backwards: bool, initial: bool) void {
        const q = s.query.text();
        const from = if (!initial and s.match != null) s.match.? + (if (backwards) @as(usize, 0) else q.len) else e.caret_position.byte;
        s.match = find.find(e.buffer.text(), q, from, backwards);
        s.note = if (s.match == null and q.len > 0) "No matches" else null;
        if (s.match) |at| e.buffer.want_selection = .{ at, at + q.len };
    }
    fn replace(s: *Search, c: *ui.Context, e: *Editor) void {
        const prev = e.buffer.text();
        const q = s.query.text();
        if (q.len == 0) return;
        const first = std.mem.find(u8, prev, q) orelse {
            s.note = "No matches";
            return;
        };
        const output = find.replaceAll(e.app.gpa, prev, q, s.replacement.text(), files.limit) catch |err| {
            s.note = if (err == error.TooLarge) "Result exceeds 1 MiB" else "Cannot replace";
            return;
        };
        defer e.app.gpa.free(output);
        if (std.mem.eql(u8, output, prev)) return;
        if (c.edits.getPtr(e.field)) |edit| edit.undo.begin(prev, edit.caret);
        e.buffer.set(output);
        if (!std.mem.eql(u8, e.buffer.text(), output)) {
            s.note = "Cannot replace";
            return;
        }
        e.buffer.want_selection = null;
        e.buffer.want_caret = first;
        if (c.edits.getPtr(e.field)) |edit| edit.undo.commit(output, e.buffer.want_caret.?, true, false);
        e.changed();
        s.note = "Replaced";
        s.replacement.focus();
    }
};

pub fn shortcuts(c: *ui.Context, e: *Editor) bool {
    const a = e.app;
    if (!a.panels.host_open or a.settings.uiMode() != .editor or !e.editable or e.preview or e.composing or a.view.settings_open or a.view.palette.open or a.view.write_open or a.picker != .none) return false;
    const s = &e.search;
    if (c.focus == 0 or (c.focus != e.field and (s.mode == .closed or (c.focus != s.query.last_id and c.focus != s.line.last_id and c.focus != s.replacement.last_id)))) return false;
    if (c.shortcut(.{ .key = 'f', .cmd = true })) {
        s.mode = .find;
        s.query.focus();
        s.note = null;
        s.match = null;
        return true;
    }
    if (c.shortcut(.{ .key = 'g', .ctrl = true })) {
        s.mode = .line;
        s.line.clear();
        s.line.focus();
        s.note = null;
        return true;
    }
    if (s.mode != .closed or e.hover_at != null or e.vim) {
        const esc = c.input.key == .escape or (if (c.input.shortcut) |key| key.key == ui.Shortcut.escape else false);
        if (esc) {
            if (s.mode == .closed and e.hover_at == null) return true; // let the Vim field handle Escape
            _ = c.shortcut(.{ .key = ui.Shortcut.escape });
            c.input.key = null;
            c.input.shortcut = null;
            e.hover_at = null;
            s.close(e);
            return true;
        }
    }
    return false;
}

fn button(c: *ui.Context, k: Colors, label: []const u8, active: bool) bool {
    ui.key(c, label);
    const b = ui.div(c).row().px(6).py(3).rounded(4).hover(k.selected).control();
    defer b.end();
    ui.text(c, label, .{ .size = 11, .color = if (active) k.accent else k.text });
    return b.clicked();
}

pub fn commands(c: *ui.Context, e: *Editor) void {
    const edit = c.edits.getPtr(e.field) orelse return;
    const keys = &edit.keys;
    if (!keys.vim_normal or keys.vim_visual or keys.vim_op != 0) return;
    const typed = if (c.input.ops.len == 1 and c.input.ops[0] == .insert) c.input.ops[0].insert else c.input.chars;
    if (keys.vim_prefix == 0 and std.mem.eql(u8, typed, "/")) {
        e.search.mode = .find;
        e.search.query.focus();
        e.search.match = null;
        e.search.note = null;
    } else if ((keys.vim_prefix == 'g' and std.mem.eql(u8, typed, "d")) or (keys.vim_prefix == 0 and std.mem.eql(u8, typed, "gd"))) {
        e.define(edit.caret);
    } else if (keys.vim_prefix == 0 and std.mem.eql(u8, typed, "K")) {
        e.lookup(edit.caret, .hover);
    } else return;
    keys.vim_prefix = 0;
    keys.vim_count = 0;
    c.input.chars = "";
    c.input.ops = &.{};
    c.changed = true;
}

pub fn status(c: *ui.Context, e: *Editor, k: Colors) void {
    if (c.edits.getPtr(e.field)) |edit| {
        const mode: []const u8 = if (!e.vim) "Vim" else if (edit.keys.vim_visual) "VISUAL" else if (edit.keys.vim_normal) "NORMAL" else "INSERT";
        if (button(c, k, mode, e.vim)) {
            e.vim = !e.vim;
            edit.keys = .{};
            edit.keys.vim_normal = e.vim;
            edit.anchor = edit.caret;
            e.buffer.focus();
            c.changed = true;
        }
    }
    if (button(c, k, "Find", e.search.mode != .closed)) {
        e.search.mode = .find;
        e.search.query.focus();
        e.search.note = null;
        e.search.match = null;
        c.changed = true;
    }
    if (!e.canDefine()) return;
    if (button(c, k, "Inspect", e.hover_at != null)) {
        e.lookup(e.caret_position.byte, .hover);
        e.buffer.focus();
        c.changed = true;
    }
    if (button(c, k, "Live checks", e.live)) {
        e.cancelDefinition();
        e.live = !e.live;
        if (!e.live) e.releaseServer();
        e.analysis = .{};
        e.check_at = if (e.live) c.time else null;
        e.liveTick(c);
        e.buffer.focus();
        c.changed = true;
    }
}

pub fn feedback(c: *ui.Context, e: *Editor, k: Colors) void {
    if (!e.canDefine()) return;
    const hover = e.hover_at != null;
    if (!hover and (!e.live or e.analysis.count == 0)) return;
    const row = ui.div(c).row().wFull().px(10).py(5).gap(6).itemsCenter().clip();
    defer row.end();
    if (hover) {
        if (button(c, k, "Dismiss", false)) {
            e.hover_at = null;
            e.buffer.focus();
            c.changed = true;
        }
    } else if (button(c, k, if (e.analysis.count == 1) "1 issue" else c.print("{d} issues", .{e.analysis.count}), true)) {
        e.buffer.want_selection = null;
        e.buffer.want_caret = e.analysis.first;
        e.buffer.focus();
        c.changed = true;
    }
    ui.text(c, if (hover) e.analysis.hover() else e.analysis.message(), .{ .size = 12, .color = if (hover) k.text else k.danger, .wrap = true });
}

pub fn bar(c: *ui.Context, e: *Editor, k: Colors) void {
    const s = &e.search;
    if (s.mode == .closed) return;
    const line = s.mode == .line;
    const row = ui.div(c).row().wFull().h(36).px(10).gap(5).itemsCenter().clip();
    defer row.end();
    ui.key(c, c.print("editor-find-{d}-{s}", .{ e.id, @tagName(s.mode) }));
    const result = ui.textField(c, if (line) &s.line else &s.query, .{ .placeholder = if (line) "Go to line" else "Find in file", .size = 12, .width = .fill, .select_all_on_focus = true });
    if (line) {
        if (result.changed) s.note = null;
        if (button(c, k, "Go", false) or result.submitted) {
            const n = std.fmt.parseInt(usize, s.line.text(), 10) catch 0;
            if (find.lineOffset(e.buffer.text(), n)) |at| {
                e.buffer.want_selection = null;
                e.buffer.want_caret = at;
                // The source field draws next and regains focus in this frame.
                // Don't hand it the Return that submitted the line number.
                if (result.submitted) {
                    c.input.ops = &.{};
                    c.input.key = null;
                    c.input.chars = "";
                }
                s.close(e);
            } else s.note = "Invalid line";
        }
    } else {
        if (result.changed) s.next(e, false, true);
        if (button(c, k, "Prev", false)) s.next(e, true, false);
        if (button(c, k, "Next", false) or result.submitted) s.next(e, c.input.shift, false);
        if (s.mode == .replace) {
            ui.key(c, c.print("editor-replace-{d}", .{e.id}));
            const replacement = ui.textField(c, &s.replacement, .{ .placeholder = "Replace with", .width = .fill, .size = 12 });
            if (replacement.changed) s.note = null;
            if (button(c, k, "Replace all", false)) s.replace(c, e);
        } else if (button(c, k, "Replace", false)) {
            s.mode = .replace;
            s.replacement.focus();
        }
    }
    if (s.note) |note| ui.text(c, note, .{ .size = 11, .color = k.muted });
    if (button(c, k, "Close", false)) s.close(e);
}

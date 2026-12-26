//! Navigation inside the pinned context card. Paths and output sizes are
//! borrowed from the current frame, never retained across transcript edits.
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const menu = @import("view_menu_kit.zig");
const activity = @import("activity_card.zig");
const cw = @import("context_window.zig");
const tr = @import("transcript.zig");
const icons = @import("icons.zig");

pub const State = struct {
    page: enum { overview, list, detail } = .overview,
    cursor: usize = 0,
    selected: u64 = 0,
    nav: ?menu.Nav = null,

    pub fn back(s: *State) void {
        switch (s.page) {
            .overview, .list => s.* = .{},
            .detail => s.page = .list,
        }
    }

    /// Take navigation before the composer or a pane can use the key.
    /// Resolve the pending choice against this frame's evidence.
    pub fn keys(s: *State, c: *ui.Context) bool {
        const S = ui.Shortcut;
        const plain = !c.input.cmd and !c.input.alt and !c.input.ctrl;
        const key = if (plain) c.input.key else null;
        if (c.shortcut(.{ .key = S.left }) or key == .left) {
            s.back();
        } else if (c.shortcut(.{ .key = S.up }) or c.shortcut(.{ .key = S.tab, .shift = true }) or key == .up or (key == .tab and c.input.shift)) {
            s.nav = .up;
        } else if (c.shortcut(.{ .key = S.down }) or c.shortcut(.{ .key = S.tab }) or key == .down or key == .tab) {
            s.nav = .down;
        } else if (c.shortcut(.{ .key = S.enter }) or c.shortcut(.{ .key = ' ' }) or key == .enter or (plain and std.mem.eql(u8, c.input.chars, " "))) {
            s.nav = .enter;
            c.input.chars = "";
        } else return false;
        c.input.key = null;
        c.changed = true;
        return true;
    }

    fn select(s: *State, path: []const u8, i: usize) void {
        s.cursor = i;
        s.selected = std.hash.Wyhash.hash(0, path);
        s.page = .detail;
    }

    /// Nothing is allocated for the hover card or the pinned overview.
    pub fn resolve(s: *State, arena: std.mem.Allocator, entries: []const tr.Entry, budget: u64) ?Page {
        const nav = s.nav;
        const pick = s.page == .list and nav == .enter;
        s.nav = null;
        if (budget == 0) {
            s.* = .{};
            return null;
        }
        if (s.page == .overview) {
            if (nav != .enter) return null;
            s.page = .list;
        } else if (s.page == .detail and nav == .enter) {
            s.back();
        }
        const rows = cw.fileEstimates(arena, entries, budget) catch |err| return .{
            .problem = switch (err) {
                error.OutOfMemory => "There isn’t enough memory to list the files.",
                error.Overflow => "The file output is too large to count.",
            },
        };
        if (rows.len == 0) {
            s.* = .{};
            return null;
        }
        if (s.page == .detail) {
            for (rows, 0..) |row, i| {
                if (std.hash.Wyhash.hash(0, row.path) != s.selected) continue;
                s.cursor = i;
                return .{ .detail = row };
            }
            // An edit or compaction removed the selected file.
            s.page = .list;
        }
        s.cursor = @min(s.cursor, rows.len - 1);
        if (pick) {
            const file = rows[s.cursor];
            s.select(file.path, s.cursor);
            return .{ .detail = file };
        }
        if (nav) |n| if (n != .enter) {
            s.cursor = menu.step(s.cursor, rows.len, n).cursor.?;
        };
        return .{ .rows = rows, .reveal = nav == .up or nav == .down };
    }
};

const row_h = activity.row_height;
const pad: f32 = 6;
const inset: f32 = 13 - pad;
const header_h: f32 = 32;
const gap: f32 = 4;

fn pathName(path: []const u8) []const u8 {
    return if (path.len == 0) "Unattributed" else path;
}

fn pathStyle(k: theme.Colors, file: cw.FileEstimate) ui.TextStyle {
    return .{ .size = activity.code_size, .line_height = 18, .mono = file.path.len != 0, .color = k.text };
}

fn count(c: *ui.Context, n: u64) []const u8 {
    var digits: [32]u8 = undefined;
    return c.print("{s}", .{cw.withSeparators(&digits, n)});
}

pub const Page = struct {
    rows: []const cw.FileEstimate = &.{},
    detail: ?cw.FileEstimate = null,
    problem: ?[]const u8 = null,
    reveal: bool = false,

    pub fn height(p: Page, c: *ui.Context, k: theme.Colors, w: f32) f32 {
        const base = 2 * pad + header_h + 2 * gap + 1;
        if (p.problem != null) return base + row_h;
        if (p.detail) |file| {
            const lines = @max(1, c.text.wrap(pathName(file.path), pathStyle(k, file), w - 26).len);
            return base + 18 * @as(f32, @floatFromInt(lines)) + 2 * gap +
                (row_h + 1) * @as(f32, @floatFromInt(file.calls)) - 1;
        }
        return base + row_h * @as(f32, @floatFromInt(p.rows.len));
    }

    pub fn draw(p: Page, c: *ui.Context, k: theme.Colors, state: *State, entries: []const tr.Entry, budget: u64, card: ui.Div, w: f32) void {
        _ = card.p(pad).gap(0);
        {
            const head = ui.div(c).row().wFull().h(header_h).pr(inset).itemsCenter().gap(4);
            defer head.end();
            const label = if (p.detail != null) "Back to Files" else "Back to Context";
            const back = kit.pressFeedback(kit.hitBox(c, 32, 32).rounded(6).hover(k.hover).tooltip(label, .{}));
            c.addA11y(back.index, .button, label, "", false, true);
            icons.icon(c, .@"alt-arrow-left", 16, k.text, 0);
            back.end();
            if (back.clicked()) {
                state.back();
                return;
            }
            ui.text(c, if (p.detail != null) "Tool output" else "Files", .{ .size = kit.type_body, .weight = .medium, .color = k.text });
            ui.spacer(c);
            const tokens = if (p.detail) |file| file.tokens else budget;
            ui.text(c, c.print("{s} estimated token{s}", .{ count(c, tokens), if (tokens == 1) @as([]const u8, "") else "s" }), .{ .size = activity.code_size, .tabular = true, .color = k.muted });
        }
        const separator = ui.div(c).column().wFull().py(gap);
        _ = c.leaf(.{ .width = .{ .px = w - 2 }, .height = .{ .px = 1 }, .offset = .{ .x = 1 - pad }, .background = k.border }, .none, null);
        separator.end();
        if (p.problem) |problem| {
            const row = ui.div(c).row().wFull().px(inset).h(row_h).itemsCenter();
            defer row.end();
            ui.text(c, problem, .{ .size = kit.type_body, .color = k.muted, .wrap = true });
            return;
        }
        if (p.detail) |file| return evidence(c, k, entries, file);
        for (p.rows, 0..) |file, i| {
            ui.key(c, c.print("context-file-{s}", .{file.path}));
            const row = kit.pressFeedback(ui.div(c).row().wFull().px(inset).h(row_h).gap(activity.meta_gap).itemsCenter().rounded(kit.nestedRadius(12, pad)).control());
            defer row.end();
            const lit = menu.light(row, i, &state.cursor, k.selected);
            if (p.reveal and lit) menu.revealRow(c, c.node(card.index).id, row);
            const name = pathName(file.path);
            const estimate = count(c, file.tokens);
            c.addA11y(row.index, .button, name, c.print("{s} estimated tokens", .{estimate}), lit, true);
            if (row.clicked()) state.select(file.path, i);
            const meta = c.print("{d} {s}  ·  {s}", .{ file.calls, if (file.calls == 1) @as([]const u8, "call") else "calls", estimate });
            const small: ui.TextStyle = .{ .size = kit.type_caption, .tabular = true, .color = k.muted };
            const room = w - 26 - 14 - 2 * activity.meta_gap;
            const value = if (c.text.width(meta, small) <= room - 110) meta else estimate;
            const name_w = room - c.text.width(value, small);
            const object = ui.div(c).row().grow().w(0).itemsCenter().gap(activity.verb_gap).clip();
            const badge = file.path.len > 0 and name_w >= 90;
            if (badge) @import("file_icons.zig").icon(c, file.path, false, k.dark, 14);
            const st = pathStyle(k, file);
            ui.text(c, @import("view_tool_rows.zig").middleEllipsized(c, name, st, name_w - (if (badge) @as(f32, 14 + activity.verb_gap) else 0)), st);
            object.end();
            ui.text(c, value, small);
            icons.icon(c, .@"alt-arrow-right", 14, k.muted, 0);
        }
    }
};

fn evidence(c: *ui.Context, k: theme.Colors, entries: []const tr.Entry, file: cw.FileEstimate) void {
    const title = ui.div(c).column().wFull().px(inset).py(gap);
    var st = pathStyle(k, file);
    st.wrap = true;
    ui.text(c, pathName(file.path), st);
    title.end();
    var it = cw.FileCalls.init(entries);
    var first = true;
    while (it.next()) |call| {
        if (!std.mem.eql(u8, call.path, file.path)) continue;
        if (!first) @import("menu_surface.zig").separator(c, k, null);
        first = false;
        const row = ui.div(c).row().wFull().h(row_h).px(inset).itemsCenter();
        defer row.end();
        const label = switch (call.tool) {
            .readFile => "Read file",
            .editFile => "Edit file",
            .writeFile => "Write file",
            .applyPatch => "Apply patch",
            else => unreachable,
        };
        ui.text(c, label, .{ .size = kit.type_body, .color = k.text });
        ui.spacer(c);
        ui.text(c, c.print("{s} {s}", .{ count(c, call.bytes), if (call.bytes == 1) @as([]const u8, "byte") else "bytes" }), .{ .size = kit.type_caption, .color = k.muted, .tabular = true });
    }
}

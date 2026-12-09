//! An MCP server preview as the engine reads it (`McpServerPreview`,
//! protocol/desktop/mcp-add.json): masked, never a secret. One drawing for
//! both places a person decides on a server: Settings › MCP servers › Add
//! server (view_settings_mcp_add.zig) and an agent's proposal card
//! (view_question.zig, protocol/desktop/mcp-propose.json `card`).
const std = @import("std");
const json = std.json;
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");

pub const Options = struct {
    /// Drawn under "Saves to" when the chat's agent works in its own
    /// worktree, which is where a project-level server is saved.
    worktree_note: ?[]const u8 = null,
};

/// Each server's name, how it is reached, the names (never the values) of
/// its settings and what is left out; then where it is saved and what
/// adding it does. `w` is the width wrapped text gets.
pub fn draw(c: *ui.Context, k: theme.Colors, pv: json.Value, w: f32, o: Options) void {
    for (list(pv, "servers"), 0..) |s, i| {
        if (s != .object) continue;
        ui.key(c, c.print("mcp-add-server-{d}", .{i}));
        const col = ui.div(c).column().w(w).gap(3);
        defer col.end();
        {
            const t = ui.div(c).row().gap(7).itemsCenter();
            defer t.end();
            ui.text(c, str(s, "name"), .{ .size = 13, .line_height = 18, .weight = .medium, .color = k.text });
            const transport = str(s, "transport");
            if (transport.len > 0) kit.statusChip(c, k, transport, .{ .mono = true });
        }
        const mono: ui.TextStyle = .{ .size = 12, .line_height = 18, .mono = true, .wrap = true, .color = k.text.alpha(0.9) };
        const quiet: ui.TextStyle = .{ .size = 12, .line_height = 18, .wrap = true, .color = k.muted };
        const url = str(s, "url");
        if (url.len > 0) ui.text(c, url, mono);
        const command = str(s, "command");
        if (command.len > 0) ui.text(c, commandLine(c, command, list(s, "args")), mono);
        if (namesLine(c, "Env", list(s, "envNames"), "values hidden")) |line| ui.text(c, line, quiet);
        if (namesLine(c, "Headers", list(s, "headerNames"), "values hidden")) |line| ui.text(c, line, quiet);
        if (namesLine(c, "Left out", list(s, "ignored"), null)) |line| ui.text(c, line, .{ .size = 11, .line_height = 16, .wrap = true, .color = k.muted.alpha(0.8) });
    }
    {
        const col = ui.div(c).column().w(w).gap(2);
        defer col.end();
        // The path in the mono face, as the drawer's "Saved to" (one text,
        // so it wraps and selects as one line).
        ui.richText(c, c.print("Saves to {s}", .{str(pv, "savedTo")}), monoAfter(c, "Saves to ".len, str(pv, "savedTo").len), .{ .size = 12, .line_height = 18, .wrap = true, .color = k.muted });
        if (o.worktree_note) |note| ui.text(c, note, .{ .size = 12, .line_height = 18, .wrap = true, .color = k.text });
    }
    for (list(pv, "notes")) |n| {
        if (n != .string) continue;
        const note = noteOf(n.string) orelse continue;
        const row = ui.div(c).row().w(w).gap(8);
        defer row.end();
        {
            const ic = ui.div(c).column().pt(2);
            defer ic.end();
            icons.icon(c, note.icon, 14, if (note.warn) k.warning else k.muted, 0);
        }
        const col = ui.div(c).column().w(@max(w - 22, 80));
        defer col.end();
        ui.text(c, note.words, .{ .size = 12, .line_height = 18, .wrap = true, .color = if (note.warn) k.text else k.muted });
    }
}

/// One mono span over `len` bytes from `start`: a path after its words.
pub fn monoAfter(c: *ui.Context, start: usize, len: usize) []const ui.Span {
    const spans = c.alloc().alloc(ui.Span, 1) catch return &.{};
    spans[0] = .{ .start = @intCast(start), .end = @intCast(start + len), .mono = true };
    return spans;
}

pub fn field(pv: json.Value, key: []const u8) ?json.Value {
    return if (pv == .object) pv.object.get(key) else null;
}

pub fn str(pv: json.Value, key: []const u8) []const u8 {
    const v = field(pv, key) orelse return "";
    return if (v == .string) v.string else "";
}

pub fn list(pv: json.Value, key: []const u8) []const json.Value {
    const v = field(pv, key) orelse return &.{};
    return if (v == .array) v.array.items else &.{};
}

/// The one lit control's words: "Add <name>" for one server, "Add N
/// servers" for several (mcp-propose.json `addOne`/`addMany`).
pub fn addLabel(c: *ui.Context, servers: []const json.Value) []const u8 {
    return switch (servers.len) {
        0 => "Add",
        1 => c.print("Add {s}", .{str(servers[0], "name")}),
        else => c.print("Add {d} servers", .{servers.len}),
    };
}

/// A preview note's words (`protocol/desktop/mcp-add.json` `noteWords`),
/// its glyph, and whether it warns.
pub const Note = struct { words: []const u8, icon: icons.Name, warn: bool };

pub fn noteOf(code: []const u8) ?Note {
    if (std.mem.eql(u8, code, "runs_command")) return .{
        .words = "Adding it starts this command on this computer, with your permissions, to check that it works. Agents start it again in each chat.",
        .icon = .terminal,
        .warn = false,
    };
    if (std.mem.eql(u8, code, "secrets_in_project_file")) return .{
        .words = "Its secret values will be written into this project's .mcp.json, where anyone with the project can read them.",
        .icon = .@"danger-triangle",
        .warn = true,
    };
    return null;
}

/// `command args…` as one line (see `formatCommandLine`), for drawing.
pub fn commandLine(c: *ui.Context, command: []const u8, args: []const json.Value) []const u8 {
    return formatCommandLine(c.alloc(), command, args) catch command;
}

/// `command args…` as one line, each argument reading as one: the rule
/// `protocol/desktop/mcp-propose.json` `commandLines` pins, which the
/// engine's question words (`harness_proto::mcp_propose::command_line`)
/// follow too.
pub fn formatCommandLine(a: std.mem.Allocator, command: []const u8, args: []const json.Value) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try appendWord(a, &out, command);
    for (args) |arg| {
        if (arg != .string) continue;
        try out.append(a, ' ');
        try appendWord(a, &out, arg.string);
    }
    return out.toOwnedSlice(a);
}

/// A word as it is when plain, else in single quotes with each `'` inside
/// written `'\''`, as a POSIX shell reads it.
fn appendWord(a: std.mem.Allocator, out: *std.ArrayList(u8), word: []const u8) !void {
    if (plainWord(word)) return out.appendSlice(a, word);
    try out.append(a, '\'');
    for (word) |ch| {
        if (ch == '\'') try out.appendSlice(a, "'\\''") else try out.append(a, ch);
    }
    try out.append(a, '\'');
}

/// Non-empty, with no whitespace (any Unicode space), no control character,
/// no quote, backslash or backtick, and none of `;|&<>$()*?#~!{}[]`. Text
/// that isn't UTF-8 is never plain.
fn plainWord(word: []const u8) bool {
    if (word.len == 0) return false;
    const view = std.unicode.Utf8View.init(word) catch return false;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp < 0x20 or cp == 0x7f or (cp >= 0x80 and cp < 0xa0)) return false;
        switch (cp) {
            ' ', '\'', '"', '\\', ';', '|', '&', '<', '>', '`', '$', '(', ')', '*', '?', '#', '~', '!', '{', '}', '[', ']' => return false,
            // Unicode's other spaces (White_Space), as Rust's char::is_whitespace.
            0x85, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000 => return false,
            else => {},
        }
    }
    return true;
}

/// `label: a, b · tail`, or null for no names.
pub fn namesLine(c: *ui.Context, label: []const u8, names: []const json.Value, tail: ?[]const u8) ?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const ar = c.alloc();
    var n: usize = 0;
    for (names) |v| if (v == .string) {
        out.appendSlice(ar, if (n == 0) "" else ", ") catch return null;
        out.appendSlice(ar, v.string) catch return null;
        n += 1;
    };
    if (n == 0) return null;
    return if (tail) |t| c.print("{s}: {s} · {s}", .{ label, out.items, t }) else c.print("{s}: {s}", .{ label, out.items });
}

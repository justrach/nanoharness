//! Settings › MCP servers › Add server and each row's Remove
//! (docs/test-plans/mcp-add-server.md). The page never parses a paste: it
//! sends the text to the engine (`PreviewMcpServer`), shows the masked
//! preview or the problem the engine replies with, and writes only when the
//! person presses Add (`AddMcpServer`, the engine's `previewId` alone).
//! Remove asks first (`RemoveMcpServer`; the reply is the whole list).
//!
//! The paste can hold secrets, so once the engine has read it the field
//! folds away and only the preview's masked words are drawn; Edit paste
//! brings it back. Cancel, Add and a project switch drop it.
const std = @import("std");
const json = std.json;
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const control_group = @import("control_group.zig");
const requests = @import("requests.zig");
const rpc = @import("rpc.zig");
const page_mcp = @import("view_settings_mcp.zig");
const App = @import("app.zig").App;

/// The paste field's words, and its accessible name.
pub const field_label = "Paste a URL, a command, or JSON";
pub const name_label = "Server name";
/// Typing is read once it pauses this long; a paste, a name or a scope
/// change the same way, so each pause sends one read.
const settle_s: f64 = 0.25;
const user_file = "~/.codegraff/mcp.json";

/// Add server's panel.
pub const Panel = struct {
    open: bool = false,
    paste: ui.TextBuffer = .{},
    name: ui.TextBuffer = .{},
    /// The name field shows once the engine asks for a name or says it's
    /// taken, and stays while the panel is open.
    ask_name: bool = false,
    /// The paste field shows again after a preview (Edit paste).
    editing: bool = false,
    scope: requests.McpScope = .project,
    /// When the paste or the name last changed; read once it settles.
    edited_at: ?f64 = null,
    /// A read in flight (0 while its call is being sent).
    reading: ?u64 = null,
    /// What the engine read: masked, never a secret.
    preview: ?json.Parsed(json.Value) = null,
    /// The engine's words for why the paste can't be added, or its error.
    problem: std.ArrayList(u8) = .empty,
    /// An add in flight (0 while its call is being sent), and its failure.
    adding: ?u64 = null,
    failure: std.ArrayList(u8) = .empty,
};

/// A row's Remove and its question.
pub const Remove = struct {
    /// The server whose question is showing; owned.
    name: ?[]u8 = null,
    scope: requests.McpScope = .project,
    /// The remove in flight (0 while its call is being sent).
    call: ?u64 = null,
};

/// Frees the panel's and the question's state (the page's `deinit`).
pub fn deinitState(m: *page_mcp.Mcp, gpa: std.mem.Allocator) void {
    clearBuffer(&m.add.paste);
    clearBuffer(&m.add.name);
    if (m.add.preview) |*pv| pv.deinit();
    m.add.preview = null;
    m.add.problem.deinit(gpa);
    m.add.failure.deinit(gpa);
    if (m.remove.name) |n| gpa.free(n);
    m.remove = .{};
}

/// Closes the panel and forgets the paste, its name and what was read.
pub fn close(a: *App) void {
    const p = &a.mcp.add;
    p.open = false;
    clearBuffer(&p.paste);
    clearBuffer(&p.name);
    p.ask_name = false;
    p.editing = false;
    p.edited_at = null;
    p.reading = null;
    p.adding = null;
    dropPreview(a);
    p.problem.clearRetainingCapacity();
    p.failure.clearRetainingCapacity();
}

fn clearBuffer(b: *ui.TextBuffer) void {
    // Overwritten first: a paste may hold secrets.
    if (comptime @typeInfo(@TypeOf(b.buf)) != .array) @memset(b.buf.items, 0);
    @import("text_buffer.zig").deinit(b);
    b.* = .{};
}

fn dropPreview(a: *App) void {
    if (a.mcp.add.preview) |*pv| pv.deinit();
    a.mcp.add.preview = null;
}

fn endRemove(a: *App) void {
    if (a.mcp.remove.name) |n| a.gpa.free(n);
    a.mcp.remove = .{};
}

/// Another project lists other servers and saves to another file: what was
/// read for this one, and a question about one of its rows, go.
pub fn retarget(a: *App) void {
    close(a);
    endRemove(a);
}

fn open(a: *App) void {
    const p = &a.mcp.add;
    if (!p.open) {
        close(a);
        p.open = true;
        p.scope = if (page_mcp.project(a) != null) .project else .user;
    }
    p.paste.want_focus = true;
    a.redraw();
}

/// The header's Add server: drawn while the list has rows (the empty state
/// offers its own), lit while the panel is open.
pub fn headerButton(c: *ui.Context, a: *App, k: theme.Colors) void {
    const m = &a.mcp;
    if (m.phase == .loaded and m.servers.items.len == 0 and !m.add.open) return;
    if (kit.actionButton(c, k, "Add server", .{ .icon = .plus, .selected = m.add.open, .enabled = a.engine.up(), .key = "mcp-add-server" })) open(a);
    _ = c.leaf(.{ .width = .{ .px = 8 } }, .none, null);
}

/// The empty state's Add server.
pub fn emptyButton(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (kit.actionButton(c, k, "Add server", .{ .icon = .plus, .enabled = a.engine.up(), .key = "mcp-add-server" })) open(a);
}

// ------------------------------------------------------------------ reads

fn trimmed(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

/// Sends the paste to be read; an empty one just clears what was read.
fn read(a: *App) void {
    const p = &a.mcp.add;
    p.edited_at = null;
    dropPreview(a);
    p.problem.clearRetainingCapacity();
    p.failure.clearRetainingCapacity();
    p.reading = null;
    const text = p.paste.text();
    // Only an empty field is left unread: what blank text means is the
    // engine's to say, as for anything else pasted.
    if (text.len == 0) return a.redraw();
    const name = trimmed(p.name.text());
    const cwd = if (page_mcp.project(a)) |pr| pr.path else null;
    const r = requests.previewMcpServer(text, if (name.len > 0) name else null, p.scope, cwd);
    p.reading = 0;
    const id = a.engine.call(r.method, r.params, .of(App, a, onPreview));
    // A send that failed may already have answered.
    if (p.reading) |pending| if (pending == 0) {
        if (id) |i| p.reading = i else onPreview(a, 0, .{ .err = "Could not send the paste to the engine." });
    };
    a.redraw();
}

fn onPreview(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.mcp.add;
    const want = p.reading orelse return;
    if (want != 0 and want != id) return;
    p.reading = null;
    switch (r) {
        .ok => |v| blk: {
            if (v == .object) if (v.object.get("problem")) |pr| {
                const o = if (pr == .object) pr.object else break :blk setProblem(a, "Unexpected reply", null);
                const code = if (o.get("code")) |cv| (if (cv == .string) cv.string else null) else null;
                const message = if (o.get("message")) |mv| (if (mv == .string) mv.string else null) else null;
                break :blk setProblem(a, message orelse "Unexpected reply", code);
            };
            if (v != .object or v.object.get("previewId") == null) break :blk setProblem(a, "Unexpected reply", null);
            keepPreview(a, v) catch setProblem(a, "Unexpected reply", null);
        },
        .err => |e| setProblem(a, e, null),
        else => {},
    }
    a.redraw();
}

fn setProblem(a: *App, message: []const u8, code: ?[]const u8) void {
    const p = &a.mcp.add;
    dropPreview(a);
    p.problem.clearRetainingCapacity();
    p.problem.appendSlice(a.gpa, message) catch {};
    // The remedy is a name: offer the field for it.
    if (code) |cd| if (std.mem.eql(u8, cd, "needs_name") or std.mem.eql(u8, cd, "name_taken") or
        (std.mem.eql(u8, cd, "bad_name") and trimmed(p.name.text()).len > 0))
    {
        p.ask_name = true;
    };
}

/// Keeps a copy of the engine's preview (its reply is freed after this).
fn keepPreview(a: *App, v: json.Value) !void {
    const text = try json.Stringify.valueAlloc(a.gpa, v, .{});
    defer a.gpa.free(text);
    const copy = try json.parseFromSlice(json.Value, a.gpa, text, .{ .allocate = .alloc_always });
    dropPreview(a);
    a.mcp.add.preview = copy;
    a.mcp.add.problem.clearRetainingCapacity();
}

fn previewField(pv: json.Value, key: []const u8) ?json.Value {
    return if (pv == .object) pv.object.get(key) else null;
}

fn previewStr(pv: json.Value, key: []const u8) []const u8 {
    const v = previewField(pv, key) orelse return "";
    return if (v == .string) v.string else "";
}

fn previewList(pv: json.Value, key: []const u8) []const json.Value {
    const v = previewField(pv, key) orelse return &.{};
    return if (v == .array) v.array.items else &.{};
}

// ------------------------------------------------------------------- adds

fn confirm(a: *App) void {
    const p = &a.mcp.add;
    if (p.adding != null or p.reading != null) return;
    const pv = p.preview orelse return;
    const id_text = previewStr(pv.value, "previewId");
    if (id_text.len == 0) return;
    p.failure.clearRetainingCapacity();
    const r = requests.addMcpServer(id_text);
    p.adding = 0;
    const id = a.engine.call(r.method, r.params, .of(App, a, onAdded));
    if (p.adding) |pending| if (pending == 0) {
        if (id) |i| p.adding = i else onAdded(a, 0, .{ .err = "Could not send the add to the engine." });
    };
    a.redraw();
}

fn onAdded(a: *App, id: u64, r: rpc.Reply) void {
    const p = &a.mcp.add;
    const want = p.adding orelse return;
    if (want != 0 and want != id) return;
    p.adding = null;
    switch (r) {
        .ok => |v| if (v == .array) {
            // Saved: graff's rows say how each one is doing.
            if (a.mcp.phase == .loaded or a.mcp.phase == .partial) {
                page_mcp.merge(a, v) catch page_mcp.load(a, false);
            } else page_mcp.load(a, false);
            close(a);
        } else {
            p.failure.appendSlice(a.gpa, "Unexpected reply") catch {};
        },
        .err => |e| p.failure.appendSlice(a.gpa, e) catch {},
        else => {},
    }
    a.redraw();
}

// ------------------------------------------------------------------ panel

/// The panel, under the page's subtitle while open: the paste, what the
/// engine read from it, where it is saved, Cancel and Add.
pub fn panel(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.mcp.add;
    if (!p.open) return;
    if (p.edited_at) |t| {
        const left = settle_s - (c.time - t);
        if (left <= 0) read(a) else c.frameIn(@floatCast(left));
    }
    set.space(c, 16);
    const fill = if (k.frosted) k.card else k.ink(if (k.dark) 0.038 else 0.025);
    const edge_col = if (k.dark) k.border else @import("view_panel_chrome.zig").zenEdge(k);
    ui.key(c, "mcp-add-panel");
    const card = ui.div(c).column().wFull().px(18).py(16).gap(12).rounded(12).border(edge_col).borderW(1).bg(fill);
    defer card.end();
    // Wrapped text needs its width up front: the card less its edge and insets.
    const w = @max(set.inner_w - 2 - 2 * 18, 120);
    {
        const head = ui.div(c).column().w(w).gap(2);
        defer head.end();
        ui.text(c, "Add a server", .{ .size = 13, .line_height = 18, .weight = .medium, .color = k.text });
        ui.text(c, "Paste its URL, the command that starts it, or its JSON settings. Nothing is saved or started until you press Add.", .{ .size = 12, .line_height = 18, .wrap = true, .color = k.muted });
    }
    if (p.preview == null or p.editing) {
        ui.key(c, "mcp-add-paste");
        const res = ui.textField(c, &p.paste, .{ .placeholder = field_label, .placeholder_color = k.faint, .width = .fill, .size = 12, .line_height = 18, .mono = true, .multiline = true, .max_lines = 8 });
        if (res.changed) edited(a, c);
    }
    if (p.ask_name) {
        const row = ui.div(c).row().wFull().gap(10).itemsCenter();
        defer row.end();
        ui.text(c, "Name", .{ .size = 12, .line_height = 18, .color = k.muted });
        ui.key(c, "mcp-add-name");
        const res = ui.textField(c, &p.name, .{ .placeholder = name_label, .placeholder_color = k.faint, .width = .{ .px = 240 }, .size = 12, .line_height = 18, .mono = true });
        if (res.changed) edited(a, c);
    }
    if (p.problem.items.len > 0) {
        const col = ui.div(c).column().w(w);
        defer col.end();
        ui.text(c, p.problem.items, .{ .size = 12, .line_height = 18, .wrap = true, .color = k.danger_muted.alpha(0.95) });
    } else if (p.reading != null and p.preview == null) {
        ui.text(c, "Reading…", .{ .size = 12, .line_height = 18, .color = k.muted });
    }
    if (p.preview) |pv| previewBlock(c, a, k, pv.value, w);
    if (p.failure.items.len > 0) {
        const col = ui.div(c).column().w(w);
        defer col.end();
        ui.text(c, p.failure.items, .{ .size = 12, .line_height = 18, .wrap = true, .color = k.danger_muted.alpha(0.95) });
    }
    bar(c, a, k);
}

fn edited(a: *App, c: *ui.Context) void {
    const p = &a.mcp.add;
    // What was read is for the old text: nothing to confirm until it's read again.
    dropPreview(a);
    p.reading = null;
    p.failure.clearRetainingCapacity();
    p.edited_at = c.time;
    c.frameIn(@floatCast(settle_s));
}

/// What the engine read, masked: each server's name, how it is reached,
/// the names (never the values) of its settings, and what is left out;
/// then where it is saved and what adding it does.
fn previewBlock(c: *ui.Context, a: *App, k: theme.Colors, pv: json.Value, w: f32) void {
    const p = &a.mcp.add;
    {
        const head = ui.div(c).row().wFull().itemsCenter();
        defer head.end();
        ui.text(c, "What will be added", .{ .size = 11, .line_height = 16, .weight = .medium, .color = k.muted });
        ui.spacer(c);
        if (!p.editing) if (kit.actionButton(c, k, "Edit paste", .{ .kind = .quiet, .icon = .pen, .key = "mcp-add-edit" })) {
            p.editing = true;
            p.paste.want_focus = true;
            a.redraw();
        };
    }
    for (previewList(pv, "servers"), 0..) |s, i| {
        if (s != .object) continue;
        ui.key(c, c.print("mcp-add-server-{d}", .{i}));
        const col = ui.div(c).column().w(w).gap(3);
        defer col.end();
        {
            const t = ui.div(c).row().gap(7).itemsCenter();
            defer t.end();
            ui.text(c, previewStr(s, "name"), .{ .size = 13, .line_height = 18, .weight = .medium, .color = k.text });
            const transport = previewStr(s, "transport");
            if (transport.len > 0) kit.statusChip(c, k, transport, .{ .mono = true });
        }
        const mono: ui.TextStyle = .{ .size = 12, .line_height = 18, .mono = true, .wrap = true, .color = k.text.alpha(0.9) };
        const quiet: ui.TextStyle = .{ .size = 12, .line_height = 18, .wrap = true, .color = k.muted };
        const url = previewStr(s, "url");
        if (url.len > 0) ui.text(c, url, mono);
        const command = previewStr(s, "command");
        if (command.len > 0) ui.text(c, commandLine(c, command, previewList(s, "args")), mono);
        if (namesLine(c, "Env", previewList(s, "envNames"), "values hidden")) |line| ui.text(c, line, quiet);
        if (namesLine(c, "Headers", previewList(s, "headerNames"), "values hidden")) |line| ui.text(c, line, quiet);
        if (namesLine(c, "Left out", previewList(s, "ignored"), null)) |line| ui.text(c, line, .{ .size = 11, .line_height = 16, .wrap = true, .color = k.muted.alpha(0.8) });
    }
    {
        const col = ui.div(c).column().w(w);
        defer col.end();
        ui.text(c, c.print("Saves to {s}", .{previewStr(pv, "savedTo")}), .{ .size = 12, .line_height = 18, .wrap = true, .color = k.muted });
    }
    for (previewList(pv, "notes")) |n| {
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

/// A preview note's words (`protocol/desktop/mcp-add.json` `noteWords`),
/// its glyph, and whether it warns.
const Note = struct { words: []const u8, icon: icons.Name, warn: bool };

fn noteOf(code: []const u8) ?Note {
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

/// `command args…` as a person would type it, quoting an argument with a
/// space or a shell character in it.
fn commandLine(c: *ui.Context, command: []const u8, args: []const json.Value) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    const ar = c.alloc();
    out.appendSlice(ar, command) catch return command;
    for (args) |arg| {
        if (arg != .string) continue;
        out.append(ar, ' ') catch break;
        const plain = arg.string.len > 0 and std.mem.indexOfAny(u8, arg.string, " \t'\"\\;|&<>`$()*?#~") == null;
        if (plain) {
            out.appendSlice(ar, arg.string) catch break;
        } else {
            const q: u8 = if (std.mem.indexOfScalar(u8, arg.string, '\'') == null) '\'' else '"';
            out.append(ar, q) catch break;
            out.appendSlice(ar, arg.string) catch break;
            out.append(ar, q) catch break;
        }
    }
    return out.items;
}

/// `label: a, b · tail`, or null for no names.
fn namesLine(c: *ui.Context, label: []const u8, names: []const json.Value, tail: ?[]const u8) ?[]const u8 {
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

/// Where it is saved, Cancel, and the one lit control: Add.
fn bar(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.mcp.add;
    const row = ui.div(c).row().wFull().gap(8).itemsCenter();
    defer row.end();
    const has_project = page_mcp.project(a) != null;
    if (!has_project) p.scope = .user;
    const options = [_]control_group.Option{ .{ .label = "This project" }, .{ .label = "All projects" } };
    const at: usize = if (p.scope == .project) 0 else 1;
    if (control_group.pick(c, k, "mcp-add-scope", &options, at, has_project and p.adding == null, .radio_button, .settings)) |chosen| {
        const scope: requests.McpScope = if (chosen == 0) .project else .user;
        if (scope != p.scope) {
            p.scope = scope;
            // Where it goes changes the file and the notes: read it again.
            if (p.paste.text().len > 0) read(a);
        }
    }
    ui.spacer(c);
    if (kit.actionButton(c, k, "Cancel", .{ .key = "mcp-add-cancel", .enabled = p.adding == null })) {
        close(a);
        a.redraw();
        return;
    }
    const servers = if (p.preview) |pv| previewList(pv.value, "servers") else &.{};
    const label = if (p.adding != null)
        "Adding…"
    else switch (servers.len) {
        0 => "Add",
        1 => c.print("Add {s}", .{previewStr(servers[0], "name")}),
        else => c.print("Add {d} servers", .{servers.len}),
    };
    const ready = servers.len > 0 and p.adding == null and p.reading == null and p.edited_at == null;
    if (kit.actionButton(c, k, label, .{ .kind = .primary, .enabled = ready, .key = "mcp-add-confirm" }) and ready) confirm(a);
}

// ----------------------------------------------------------------- remove

/// The file a row's server is saved in, when it is one this page writes.
fn scopeOf(source: []const u8) ?requests.McpScope {
    if (std.mem.eql(u8, source, "project")) return .project;
    if (std.mem.eql(u8, source, "global")) return .user;
    return null;
}

fn buttonW(c: *ui.Context, label: []const u8, icon: bool) f32 {
    return 2 * 12 + (if (icon) @as(f32, 14 + 6) else 0) + @ceil(c.text.width(label, .{ .size = 12, .weight = .medium }));
}

/// A server's Remove, at the foot of its drawer: where it is saved, then
/// Remove, which asks before anything is sent.
pub fn removeRow(c: *ui.Context, a: *App, k: theme.Colors, s: page_mcp.Server, actionable: bool) void {
    const scope = scopeOf(s.source) orelse return;
    const m = &a.mcp;
    const asking = if (m.remove.name) |n| std.mem.eql(u8, n, s.name) else false;
    const removing = asking and m.remove.call != null;
    // The drawer's insets (68 and 18) and its edge.
    const room = @max(set.inner_w - 2 - 68 - 18, 160);
    ui.key(c, "mcp-remove");
    const row = ui.div(c).row().wFull().pt(10).gap(8).itemsCenter();
    defer row.end();
    if (!asking) {
        const where = if (scope == .project) "Saved in this project's .mcp.json." else "Saved for all your projects (" ++ user_file ++ ").";
        // The row's gaps: words, spacer, button.
        const words = ui.div(c).column().w(@max(room - buttonW(c, "Remove", true) - 2 * 8, 80));
        {
            defer words.end();
            ui.text(c, where, .{ .size = 12, .line_height = 18, .wrap = true, .color = k.muted.alpha(0.75) });
        }
        ui.spacer(c);
        const name = c.print("Remove {s}", .{s.name});
        if (kit.actionButton(c, k, "Remove", .{ .icon = .@"trash-bin-minimalistic", .name = name, .enabled = actionable and m.remove.call == null, .key = "mcp-remove-ask" })) ask(a, s.name, scope);
        return;
    }
    const keep = c.print("Keep {s}", .{s.name});
    const yes = if (removing) "Removing…" else c.print("Yes, remove {s}", .{s.name});
    const question = if (scope == .project)
        c.print("Remove {s} from this project's .mcp.json?", .{s.name})
    else
        c.print("Remove {s} from all your projects ({s})?", .{ s.name, user_file });
    // The row's gaps: words, spacer, Keep, Yes.
    const words = ui.div(c).column().w(@max(room - buttonW(c, keep, false) - buttonW(c, yes, false) - 3 * 8, 80));
    {
        defer words.end();
        ui.text(c, question, .{ .size = 12, .line_height = 18, .wrap = true, .color = k.text });
    }
    ui.spacer(c);
    if (kit.actionButton(c, k, keep, .{ .enabled = !removing, .key = "mcp-remove-keep" })) {
        endRemove(a);
        a.redraw();
    }
    if (kit.actionButton(c, k, yes, .{ .kind = .danger, .enabled = !removing and actionable, .key = "mcp-remove-yes" }) and !removing) removeNow(a);
}

fn ask(a: *App, name: []const u8, scope: requests.McpScope) void {
    endRemove(a);
    a.mcp.notice.clearRetainingCapacity();
    a.mcp.remove = .{ .name = a.gpa.dupe(u8, name) catch return, .scope = scope };
    a.redraw();
}

fn removeNow(a: *App) void {
    const rm = &a.mcp.remove;
    const name = rm.name orelse return;
    if (rm.call != null) return;
    const r = requests.removeMcpServer(name, rm.scope, if (page_mcp.project(a)) |pr| pr.path else null);
    rm.call = 0;
    const id = a.engine.call(r.method, r.params, .of(App, a, onRemoved));
    if (a.mcp.remove.call) |pending| if (pending == 0) {
        if (id) |i| a.mcp.remove.call = i else onRemoved(a, 0, .{ .err = "Could not send the remove to the engine." });
    };
    a.redraw();
}

fn onRemoved(a: *App, id: u64, r: rpc.Reply) void {
    const m = &a.mcp;
    const want = m.remove.call orelse return;
    if (want != 0 and want != id) return;
    endRemove(a);
    switch (r) {
        // The whole list after: it replaces the page's.
        .ok => |v| if (v == .array) {
            m.servers.replace(v) catch m.notice.appendSlice(a.gpa, "Unexpected reply") catch {};
        } else {
            m.notice.appendSlice(a.gpa, "Unexpected reply") catch {};
        },
        .err => |e| {
            m.notice.clearRetainingCapacity();
            m.notice.appendSlice(a.gpa, e) catch {};
        },
        else => {},
    }
    a.redraw();
}

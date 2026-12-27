//! Tool access summarizes the selected chat without replaying any calls.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const tr = @import("transcript.zig");
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const access = @import("tool_access.zig");
const panels = @import("app_panels.zig");
const chrome = @import("view_tool_rows.zig");
const files = @import("file_icons.zig");
const Cache = @import("tool_access_cache.zig").Cache;

pub fn open(a: *App, chat: []const u8) void {
    if (a.selected == null or !std.mem.eql(u8, a.selected.?, chat)) return;
    a.view.tool_ui.openAccess(a.gpa, chat);
    for (a.panels.tabs.items, 0..) |t, i| if (t.kind == .tool_access and std.mem.eql(u8, t.path, chat)) {
        a.panels.host_open = true;
        return panels.showTab(a, i);
    };
    const owned = a.gpa.dupe(u8, chat) catch return;
    a.panels.tabs.append(a.gpa, .{ .kind = .tool_access, .path = owned }) catch return a.gpa.free(owned);
    a.panels.host_open = true;
    panels.showTab(a, a.panels.tabs.items.len - 1);
}

pub fn draw(c: *ui.Context, a: *App, k: theme.Colors) void {
    const tab = a.panels.activeTab() orelse return;
    const chat_id = if (tab.path.len > 0) tab.path else a.selected orelse return;
    a.view.tool_ui.openAccess(a.gpa, chat_id);
    const chat = a.findChat(chat_id);
    const t: ?*tr.Transcript = if (a.selected != null and std.mem.eql(u8, a.selected.?, chat_id)) &a.transcript else if (a.peer(chat_id)) |p| &p.transcript else null;
    const harness = if (chat) |ch| ch.harness orelse "agent" else "agent";
    const root = ui.div(c).column().wFull().grow().h(0).bg(k.panel).clip();
    defer root.end();
    const cache = a.view.tool_ui.accessCache(a.gpa, chat_id, c.time) orelse return;
    const summary = cache.refresh(a.gpa, chat_id, harness, t) orelse {
        notice(c, k, "Open this chat to load its tool activity.");
        return;
    };
    const agent_index = &a.view.tool_ui.selected_agent;
    agent_index.* = @min(agent_index.*, summary.agents.len - 1);
    if (summary.agents.len > 1) agentTabs(c, a, k, summary);
    const agent = summary.agents[agent_index.*];
    ui.key(c, c.print("tool-summary-{s}-{s}", .{ chat_id, agent.id }));
    ui.scroll(c, .{ .width = .fill, .height = .{ .px = 0 }, .grow = 1, .padding = .{ .top = 8, .bottom = 18, .left = 10, .right = 10 } });
    defer ui.end(c);
    if (agent_index.* != 0) {
        if (agent.model.len > 0) notice(c, k, agent.model);
        notice(c, k, "Its tool calls are in its own transcript. Open it from the chat.");
        return;
    }
    if (t == null) notice(c, k, "Showing the last loaded activity for this chat.");
    if (summary.files.len + summary.failures.total + summary.blocked.total == 0) {
        notice(c, k, "No changes, failures or blocked actions.");
        return;
    }
    if (summary.files.len > 0) {
        heading(c, k, "Files changed", summary.files.len, summary.files.len);
        for (summary.files) |file| item(c, k, cache, .{ .file = file });
    }
    issues(c, k, cache, summary.failures, false);
    issues(c, k, cache, summary.blocked, true);
}

fn notice(c: *ui.Context, k: theme.Colors, text: []const u8) void {
    const box = ui.div(c).column().wFull().px(10).py(10);
    defer box.end();
    ui.text(c, text, kit.style(c, 12, 18, .{ .wrap = true, .color = k.muted }));
}

fn heading(c: *ui.Context, k: theme.Colors, text: []const u8, total: usize, shown: usize) void {
    const row = ui.div(c).row().wFull().h(38).pt(6).px(10).gap(7).itemsCenter();
    defer row.end();
    ui.text(c, text, kit.style(c, 13, 18, .{ .weight = .semibold, .color = k.text }));
    ui.text(c, if (shown == total) c.print("{d}", .{total}) else c.print("Latest {d} of {d}", .{ shown, total }), kit.style(c, 12, 18, .{ .tabular = true, .color = k.muted }));
}

fn issues(c: *ui.Context, k: theme.Colors, cache: *Cache, list: access.Issues, denied: bool) void {
    if (list.total == 0) return;
    heading(c, k, if (denied) "Blocked actions" else "Failed calls", list.total, list.rows.items.len);
    for (list.rows.items) |issue| item(c, k, cache, if (denied) .{ .blocked = issue } else .{ .failed = issue });
}

const Item = union(enum) { file: access.File, failed: access.Issue, blocked: access.Issue };

fn item(c: *ui.Context, k: theme.Colors, cache: *Cache, data: Item) void {
    const id = switch (data) {
        inline else => |v| v.id,
    };
    const expanded = cache.expanded == id;
    ui.key(c, c.print("tool-result-{x}", .{id}));
    const box = ui.div(c).column().wFull().rounded(7).bg(if (expanded) k.ink(0.045) else k.ink(0)).clip();
    defer box.end();
    const title = switch (data) {
        .file => |file| files.basename(file.path),
        .failed, .blocked => |call| call.label,
    };
    const title_style = kit.style(c, 12, 18, .{ .mono = data != .file, .color = k.text });
    var clipped = false;
    {
        const row = kit.pressFeedback(ui.div(c).row().wFull().h(32).px(10).gap(8).itemsCenter().control().hover(k.ink(0.045)));
        defer row.end();
        switch (data) {
            .file => |file| files.icon(c, file.path, false, k.dark, 15),
            .failed => icons.icon(c, .@"danger-triangle", 14, k.danger, 15),
            .blocked => icons.icon(c, .@"key-minimalistic", 14, k.muted, 15),
        }
        {
            const words = ui.div(c).row().grow().w(0).clip().gap(7).itemsCenter();
            defer words.end();
            const width = if (c.rects.get(c.node(words.index).id)) |rect| rect.w else 160;
            const line = std.mem.sliceTo(title, '\n');
            const shown = if (data == .file) chrome.middleEllipsized(c, line, title_style, width) else kit.ellipsized(c, line, title_style, width);
            clipped = !std.mem.eql(u8, title, shown);
            ui.text(c, shown, title_style);
            if (data == .file and !clipped and data.file.path.len > title.len + 1) {
                const dir = data.file.path[0 .. data.file.path.len - title.len - 1];
                const available = width - c.text.width(title, title_style) - 7;
                if (available > 24) {
                    const st = kit.style(c, 11, 18, .{ .color = k.muted });
                    ui.text(c, chrome.middleEllipsized(c, dir, st, available), st);
                }
            }
        }
        if (data == .file) chrome.counts(c, k, data.file.additions, data.file.deletions);
        chrome.chevron(c, k, expanded, 12);
        if (row.clicked()) cache.expanded = if (expanded) null else id;
    }
    if (expanded) {
        const detail = ui.div(c).column().wFull().pl(33).pr(12).pb(10).gap(4);
        defer detail.end();
        c.node(detail.index).style.selectable = true;
        const st = kit.style(c, 12, 18, .{ .mono = true, .wrap = true, .color = k.muted });
        switch (data) {
            .file => |f| {
                ui.text(c, f.path, st);
                ui.text(c, if (f.edits == 1) "1 edit" else c.print("{d} edits", .{f.edits}), kit.style(c, 11, 16, .{ .color = k.muted }));
            },
            .failed, .blocked => |call| {
                if (clipped) ui.text(c, title, st);
                ui.text(c, call.output, st);
            },
        }
    }
}

fn agentTabs(c: *ui.Context, a: *App, k: theme.Colors, map: access.Snapshot) void {
    var total: f32 = 32;
    const st: ui.TextStyle = .{ .size = 12, .color = k.text };
    for (map.agents, 0..) |agent, i| total += @min(220, c.text.width(agent.name, st) + 44) + (if (i > 0) @as(f32, 8) else 0);
    const viewport = ui.div(c).row().wFull().h(44).clip();
    defer viewport.end();
    horizontal(c, viewport, &a.view.tool_ui.agent_scroll, total);
    const tabs = ui.div(c).row().absolute().offset(16 - a.view.tool_ui.agent_scroll, 12).gap(8);
    defer tabs.end();
    for (map.agents, 0..) |agent, i| {
        ui.key(c, c.print("tool-access-agent-{s}", .{agent.id}));
        const on = i == a.view.tool_ui.selected_agent;
        const width = @min(220, c.text.width(agent.name, st) + 44);
        const tab = kit.pressFeedback(ui.div(c).row().size(width, 32).px(12).gap(6).itemsCenter().rounded(8).bg(if (on) k.raised else k.ink(0.04)).border(if (on) k.border else k.border.alpha(0)).borderW(1).control());
        defer tab.end();
        icons.icon(c, .bot, 12, if (on) k.text else k.muted, 0);
        kit.fadeText(c, agent.name, .{ .size = 12, .color = if (on) k.text else k.muted }, @max(width - 44, 0));
        if (tab.clicked()) {
            a.view.tool_ui.selected_agent = i;
        }
    }
}

/// Nano's pinned UI has vertical scroll boxes and a public sideways wheel
/// channel. Own that channel in this clipped viewport, without stealing a
/// vertical transcript scroll or introducing per-frame timers.
fn horizontal(c: *ui.Context, viewport: ui.Div, offset: *f32, content: f32) void {
    c.node(viewport.index).style.wheel = true;
    const rect = c.rects.get(c.node(viewport.index).id) orelse return;
    const delta = if (viewport.hovered()) c.input.scroll.x else 0;
    const next = std.math.clamp(offset.* - delta, 0, @max(content - rect.w, 0));
    if (delta != 0) c.input.scroll.x = 0;
    if (next != offset.*) c.changed = true;
    offset.* = next;
}

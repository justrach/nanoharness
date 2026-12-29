//! Local swarm setup and monitor. The engine owns every launch, including retries.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const icons = @import("icons.zig");
const rpc = @import("rpc.zig");
const eql = std.mem.eql;
const Agent = struct { id: []const u8, label: []const u8 };
const agents = [_]Agent{
    .{ .id = "antigravity", .label = "Antigravity" },
    .{ .id = "codex", .label = "Codex" },
    .{ .id = "graff", .label = "Graff" },
    .{ .id = "claude-code", .label = "Claude" },
};
const Phase = enum { queued, running, waiting, stopping, stopped, failed, complete };
const Task = struct {
    agent: []const u8,
    chatId: []const u8,
    phase: Phase,
    attempt: u8,
    message: ?[]const u8 = null,
    fn active(t: Task) bool {
        return t.phase == .running or t.phase == .waiting or t.phase == .stopping;
    }
};
const Review = struct {
    id: []const u8,
    cwd: []const u8,
    goal: []const u8,
    tasks: []const Task,
    paused: bool,
    fn live(r: Review) bool {
        for (r.tasks) |t| if (t.active()) return true;
        return false;
    }
    fn needsRefresh(r: Review) bool {
        if (r.live()) return true;
        if (r.paused) return false;
        // An unsuccessful peer blocks only the final synthesis. Another
        // reviewer may still be queued, including a freshly retried one.
        for (r.tasks, 0..) |t, i| {
            if (t.phase == .queued and (i + 1 < r.tasks.len or !blocked(r))) return true;
        }
        return false;
    }
    fn pending(r: Review) bool {
        for (r.tasks) |t| if (t.phase == .queued) return true;
        return false;
    }
};

pub const State = struct {
    open: bool = false,
    current: ?std.json.Parsed(Review) = null,
    goal: ui.TextBuffer = .{},
    failure: ui.TextBuffer = .{},
    included: [4]bool = .{ true, true, false, false },
    verifier: usize = 2,
    asked: i64 = 0,
    sessions_seen: u64 = 0,
    poll_id: ?u64 = null,
    busy: bool = false,
    starting: bool = false,
    generation: u64 = 0,
    pub fn deinit(s: *State) void {
        if (s.current) |r| r.deinit();
        s.goal.deinit();
        s.failure.deinit();
        s.* = .{};
    }
};

pub fn goalOf(text: []const u8) ?[]const u8 {
    for ([_][]const u8{ "/swarm", "/harness:swarm" }) |prefix| {
        if (!std.mem.startsWith(u8, text, prefix)) continue;
        if (text.len > prefix.len and !std.ascii.isWhitespace(text[prefix.len])) continue;
        const tail = std.mem.trim(u8, text[prefix.len..], " \t\r\n");
        // Explicit agent flags (e.g. Graff's -n) stay on the native route.
        const flag = tail[0 .. std.mem.indexOfAny(u8, tail, " \n\r\t") orelse tail.len];
        const count_flag = eql(u8, flag, "-n") or eql(u8, flag, "--agents") or
            std.mem.startsWith(u8, flag, "-n=") or std.mem.startsWith(u8, flag, "--agents=") or
            (std.mem.startsWith(u8, flag, "-n") and flag.len > 2 and std.ascii.isDigit(flag[2]));
        return if (count_flag and eql(u8, prefix, "/swarm")) null else tail;
    }
    return null;
}
pub fn show(a: *App, goal: []const u8) void {
    const s = &a.swarm;
    if (goal.len > 0) s.goal.set(goal);
    s.open = true;
    s.generation +%= 1;
    if (s.current == null) s.goal.focus();
    refresh(a);
    a.completion.dismissed = true;
    a.view.focus_composer = false;
    a.redraw();
}
fn close(a: *App) void {
    a.swarm.open = false;
    a.view.focus_composer = true;
    a.redraw();
}
pub fn keys(c: *ui.Context, a: *App) bool {
    if (!a.swarm.open) return false;
    if (c.shortcut(.{ .key = ui.Shortcut.escape })) close(a);
    return true;
}
fn update(a: *App, r: rpc.Reply) void {
    const s = &a.swarm;
    defer a.redraw();
    switch (r) {
        .ok => |v| {
            const next = if (v == .null) null else std.json.parseFromValue(Review, a.gpa, v, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch {
                s.failure.set("Couldn’t read the swarm status. Reopen the swarm to refresh.");
                return;
            };
            if (s.current) |old| old.deinit();
            s.current = next;
            if (s.busy or s.starting) s.failure.clear();
            if (s.starting and next != null) {
                const text = std.mem.trim(u8, a.composer.text(), " \n\t");
                if (goalOf(text)) |goal| if (eql(u8, goal, s.goal.text())) {
                    a.composer.clear();
                };
                s.goal.clear();
            }
        },
        .err => |why| s.failure.set(why),
        else => {},
    }
}
fn onState(a: *App, id: u64, r: rpc.Reply) void {
    if (a.swarm.poll_id != id) return;
    a.swarm.poll_id = null;
    if (!a.swarm.busy) update(a, r);
}
fn onAction(a: *App, _: u64, r: rpc.Reply) void {
    update(a, r);
    a.swarm.busy = false;
    a.swarm.starting = false;
    a.swarm.asked = 0;
}
fn refresh(a: *App) void {
    const s = &a.swarm;
    if (!a.engine.up() or s.poll_id != null or s.busy or a.offscreen) return;
    s.asked = a.nowMs();
    s.poll_id = a.engine.call("SwarmState", rpc.empty, .of(App, a, onState));
}
pub fn connected(a: *App) void {
    if (a.offscreen) return;
    if (a.swarm.current) |old| old.deinit();
    a.swarm.current = null;
    a.swarm.poll_id = null;
    a.swarm.busy = false;
    a.swarm.starting = false;
    refresh(a);
}
fn act(a: *App, params: anytype) void {
    if (a.swarm.busy) return;
    a.swarm.failure.clear();
    // A poll sent before this action must not overwrite its newer result.
    a.swarm.poll_id = null;
    a.swarm.busy = true;
    a.call("SwarmAction", params, .of(App, a, onAction));
}
pub fn indicator(c: *ui.Context, a: *App, k: theme.Colors) void {
    const r = (a.swarm.current orelse return).value;
    const b = @import("view_tooltip.zig").on(ui.div(c).size(28, 24).center().rounded(6).hover(k.hover), k, .{ .text = "Open swarm" }).control();
    defer b.end();
    icons.icon(c, .@"file-tree", 15, if (r.live()) k.accent else k.muted, 0);
    if (@import("control_behavior.zig").activate(c, b, k, "Open swarm", true, a.swarm.open)) show(a, "");
}

// WatchSessions can get here before the supervisor publishes its new phase.
// Ask for a fresh snapshot once per changed session list, never per paint.
fn transition(a: *App, review: Review) bool {
    if (a.swarm.sessions_seen == a.sessions.revision or a.swarm.poll_id != null or a.swarm.busy) return false;
    a.swarm.sessions_seen = a.sessions.revision;
    for (review.tasks) |task| {
        if (!task.active() and task.phase != .queued) continue;
        const row = @import("workspace.zig").sessionOf(a.sessions.items, task.chatId) orelse continue;
        const changed = switch (task.phase) {
            .queued => true,
            .running => row.status != .working,
            .waiting => row.status != .awaiting_input,
            .stopping => row.status == .idle or row.status == .errored,
            else => false,
        };
        if (changed) return true;
    }
    return false;
}

pub fn overlay(c: *ui.Context, a: *App, k: theme.Colors) void {
    const s = &a.swarm;
    if (s.current) |review| {
        const r = review.value;
        if (r.needsRefresh()) {
            if (transition(a, r) or a.nowMs() - s.asked >= 750) refresh(a);
            if (!a.offscreen) c.frameIn(0.75);
        }
    }
    if (!s.open) return;
    ui.key(c, "swarm-sheet");
    const scrim = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(8).bg(.{ .a = if (k.dark) 0.36 else 0.26 }).center();
    defer scrim.end();
    const width = @min(476, @max(0, c.size.w - 24));
    ui.key(c, c.print("swarm-{d}", .{s.generation}));
    const reveal = ui.motion.springFrame(c, .default, .{ .initial = .{ .opacity = 0, .scale = 0.985, .y = 5 }, .target = .{ .opacity = 1, .scale = 1, .y = 0 } });
    const card = kit.shadowLg(ui.div(c).w(width).maxH(@max(0, c.size.h - 24)).p(20).column().gap(12).rounded(16).bg(k.overlay).border(k.border).borderW(1)).motion(reveal);
    defer card.end();
    _ = card.interaction();
    if (scrim.clicked() and !card.hovered()) return close(a);
    {
        const head = ui.div(c).row().wFull().itemsCenter().gap(8);
        defer head.end();
        icons.icon(c, .@"file-tree", 17, k.muted, 0);
        ui.text(c, if (s.current != null) "Swarm" else "New swarm", .{ .size = 16, .weight = .semibold, .color = k.text });
        ui.spacer(c);
        if (kit.actionButton(c, k, "Close swarm", .{ .kind = .quiet, .icon = .close, .icon_only = true })) return close(a);
    }
    const body = ui.div(c).column().wFull().maxH(@max(80, c.size.h - 112)).scrollY().gap(12);
    defer body.end();
    if (s.current) |review| monitor(c, a, k, review.value, width) else setup(c, a, k, width);
    if (!a.engine.up()) {
        ui.text(c, "Engine offline. Reconnect to manage workers.", .{ .size = 13, .color = k.danger, .wrap = true });
    } else if (s.failure.text().len > 0) ui.text(c, s.failure.text(), .{ .size = 13, .color = k.danger, .wrap = true });
}
fn label(c: *ui.Context, k: theme.Colors, value: []const u8) void {
    ui.text(c, value, .{ .size = 12, .line_height = 17, .color = k.muted, .wrap = true });
}
fn blocked(r: Review) bool {
    for (r.tasks) |t| if (t.phase == .failed or t.phase == .stopped) return true;
    return false;
}

fn available(a: *App, id: []const u8) bool {
    for (a.harnesses.items) |h| if (eql(u8, h.id, id)) return h.offered;
    return a.harnesses.items.len == 0;
}

fn setup(c: *ui.Context, a: *App, k: theme.Colors, width: f32) void {
    const s = &a.swarm;
    const project = if (a.selected) |id| if (a.findChat(id)) |chat| a.findSpace(chat.space_id) else null else a.newChatSpace();
    if (project) |p| {
        const cwd = if (a.selected) |id| if (a.findChat(id)) |chat| chat.cwd orelse p.path else p.path else p.path;
        kit.ellipsisText(c, cwd, .{ .size = 12, .color = k.muted }, width - 42);
    } else label(c, k, "Open a local project to start a swarm.");
    {
        const field = ui.div(c).row().wFull().px(10).py(9).rounded(8).bg(k.ink(0.04)).border(k.border).borderW(1);
        defer field.end();
        ui.key(c, "swarm-goal");
        _ = ui.textField(c, &s.goal, .{ .placeholder = "What should the agents review?", .placeholder_color = k.faint, .size = 14, .width = .fill, .bare = true });
    }
    label(c, k, "Choose at least two reviewers. Up to two run at once.");
    var reviewers: [4][]const u8 = undefined;
    var count: usize = 0;
    var ready = true;
    for (agents, 0..) |agent, i| {
        ui.key(c, agent.id);
        const row = ui.div(c).row().wFull().itemsCenter().gap(10).h(34).px(6).rounded(7).hover(k.hover).control();
        defer row.end();
        if (@import("control_behavior.zig").activate(c, row, k, agent.label, !s.busy, s.included[i])) {
            s.included[i] = !s.included[i];
            c.changed = true;
        }
        const chosen = s.included[i];
        if (chosen) {
            ready = ready and available(a, agent.id);
            reviewers[count] = agent.id;
            count += 1;
        }
        {
            const check = ui.div(c).size(16, 16).rounded(5).borderW(1).border(if (chosen) k.accent else k.border).center();
            defer check.end();
            if (chosen) icons.icon(c, .check, 12, k.accent, 0);
        }
        ui.text(c, agent.label, .{ .size = 14, .weight = .medium, .color = k.text });
        ui.spacer(c);
        if (!available(a, agent.id)) label(c, k, "Not enabled") else if (width >= 350 and chosen) label(c, k, ([_][]const u8{ "Direct evidence", "Edge cases", "Missing details", "Independent review" })[count -| 1]);
    }
    {
        const row = ui.div(c).row().itemsCenter().wFull().gap(4);
        defer row.end();
        label(c, k, "Combine replies");
        ui.spacer(c);
        for ([_]usize{ 2, 1 }) |i| {
            if (kit.actionButton(c, k, agents[i].label, .{ .key = if (i == 2) "verify-graff" else "verify-codex", .kind = .quiet, .selected = s.verifier == i, .enabled = !s.busy })) {
                s.verifier = i;
                c.changed = true;
            }
        }
    }
    ready = ready and available(a, agents[s.verifier].id);
    if (!ready) label(c, k, "Enable the selected agents in Settings → Agents, or choose others.") else label(c, k, "Agents review this folder in separate chats with read-only access requested. The final agent receives their answers. Each run uses your account with that agent.");
    const foot = ui.div(c).row().itemsCenter().wFull();
    defer foot.end();
    ui.text(c, c.print("{d} runs", .{count + 1}), .{ .size = 12, .color = k.muted });
    ui.spacer(c);
    const goal = std.mem.trim(u8, s.goal.text(), " \r\n\t");
    if (kit.actionButton(c, k, if (s.starting) "Starting…" else "Start swarm", .{ .kind = .primary, .enabled = project != null and goal.len > 0 and ready and count >= 2 and a.engine.up() and !s.busy })) {
        s.starting = true;
        act(a, .{ .op = "start", .spaceId = project.?.id, .parent = a.selected, .goal = goal, .reviewers = reviewers[0..count], .verifier = agents[s.verifier].id });
    }
}

fn monitor(c: *ui.Context, a: *App, k: theme.Colors, r: Review, width: f32) void {
    const enabled = a.engine.up() and !a.swarm.busy;
    kit.ellipsisText(c, r.cwd, .{ .size = 12, .color = k.muted }, width - 42);
    kit.ellipsisText(c, r.goal, .{ .size = 14, .weight = .medium, .color = k.text }, width - 42);
    for (r.tasks, 0..) |task, i| {
        const last = i + 1 == r.tasks.len;
        const name = for (agents) |agent| {
            if (eql(u8, agent.id, task.agent)) break agent.label;
        } else task.agent;
        if (last) {
            kit.hairline(c, k);
            label(c, k, "Combined answer");
        }
        ui.key(c, task.chatId);
        const block = ui.div(c).column().wFull().gap(3);
        defer block.end();
        {
            const row = ui.div(c).row().wFull().itemsCenter().gap(5);
            defer row.end();
            const tint = switch (task.phase) {
                .failed, .stopped => k.danger,
                .complete => k.success,
                .running, .waiting => k.accent,
                else => k.muted,
            };
            const status: []const u8 = switch (task.phase) {
                .complete => "Complete",
                .queued => if (r.paused) "Paused" else if (last and blocked(r)) "Blocked" else if (last) "Waiting for replies" else "Queued",
                .running => "Running",
                .waiting => "Needs input",
                .failed => "Failed",
                .stopping => "Stopping",
                .stopped => "Stopped",
            };
            ui.text(c, name, .{ .size = 13, .weight = .medium, .color = k.text });
            if (task.attempt > 1 and width > 382) label(c, k, c.print("Try {d}", .{task.attempt}));
            ui.spacer(c);
            kit.ellipsisText(c, status, .{ .size = 12, .color = tint }, @max(36, width - 240));
            if (task.phase == .stopped or task.phase == .failed) {
                if (kit.actionButton(c, k, "Retry", .{ .kind = .quiet, .enabled = enabled })) act(a, .{ .op = "retry", .id = r.id, .chatId = task.chatId });
            } else if (task.active() and task.phase != .stopping) {
                if (kit.actionButton(c, k, "Stop", .{ .kind = .quiet, .enabled = enabled })) act(a, .{ .op = "stop", .id = r.id, .chatId = task.chatId });
            }
            if (!(last and task.phase == .complete) and kit.actionButton(c, k, "Open chat", .{ .icon = .@"arrow-up-right", .icon_only = true, .kind = .quiet, .enabled = a.findChat(task.chatId) != null, .name = c.print("Open {s} chat", .{name}) })) {
                close(a);
                a.openChatInTab(task.chatId);
                return;
            }
        }
        if (task.message) |message| label(c, k, message);
    }
    if (blocked(r) and r.pending()) label(c, k, "Retry the missing reviews to continue.");
    const foot = ui.div(c).row().itemsCenter().wFull();
    defer foot.end();
    if (r.pending()) {
        if (kit.actionButton(c, k, if (r.paused) "Resume queue" else "Pause queue", .{ .enabled = enabled })) act(a, .{ .op = "pause", .id = r.id, .paused = !r.paused });
    }
    if (!r.pending() and !r.live() and !blocked(r)) {
        if (kit.actionButton(c, k, "View answer", .{ .kind = .primary, .enabled = a.findChat(r.tasks[r.tasks.len - 1].chatId) != null })) {
            close(a);
            a.openChatInTab(r.tasks[r.tasks.len - 1].chatId);
            return;
        }
    }
    ui.spacer(c);
    if (!r.live() and kit.actionButton(c, k, if (r.pending()) "Discard queue" else "New swarm", .{ .kind = .secondary, .enabled = enabled, .tip = "Keep the chats and dismiss this swarm" })) act(a, .{ .op = "clear", .id = r.id });
}

//! Local swarm setup and monitor. The engine owns every launch, including retries.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const icons = @import("icons.zig");
const rpc = @import("rpc.zig");
const eql = std.mem.eql;
const team = @import("swarm_team.zig");
const agents = team.agents;
const activate = @import("control_behavior.zig").activate;
const mp = @import("model_picker.zig");
const Model = @import("workspace.zig").Model;
const Purpose = enum { build, review };
const Phase = enum { queued, running, waiting, stopping, stopped, failed, complete };
const Task = struct {
    agent: []const u8,
    model: ?[]const u8 = null,
    reasoning: ?[]const u8 = null,
    chatId: []const u8,
    phase: Phase,
    attempt: u8,
    message: ?[]const u8 = null,
    assignment: ?[]const u8 = null,
    edit: bool = false,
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
    // Older engines and already-running swarms only supported review.
    mode: Purpose = .review,
    patch: ?[]const u8 = null,
    applied: bool = false,
    maxRuns: ?usize = null,
    creditBudgetMicros: ?u64 = null,
    fn proposal(r: Review) ?[]const u8 {
        const patch = r.patch orelse return null;
        if (r.mode != .build or r.applied or patch.len == 0 or r.tasks.len < 4) return null;
        for (r.tasks) |t| if (t.phase != .complete) return null;
        return patch;
    }
    fn live(r: Review) bool {
        for (r.tasks) |t| if (t.active()) return true;
        return false;
    }
    fn needsRefresh(r: Review) bool {
        if (r.live()) return true;
        if (r.paused) return false;
        // A failed plan blocks the whole team. Once the lead has planned,
        // one unsuccessful peer blocks only the final synthesis.
        if (r.mode == .build and r.tasks.len > 0 and r.tasks[0].phase != .complete)
            return r.tasks[0].phase == .queued;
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
    draft: team.Draft = .{},
    purpose: Purpose = .build,
    preview: bool = false,
    confirming_discard: bool = false,
    search: ui.TextBuffer = .{},
    budget: ui.TextBuffer = .{},
    picking: ?usize = null,
    browsing: usize = 0,
    asked: i64 = 0,
    sessions_seen: u64 = 0,
    poll_id: ?u64 = null,
    busy: bool = false,
    starting: bool = false,
    generation: u64 = 0,
    pub fn deinit(s: *State) void {
        if (s.current) |r| r.deinit();
        s.goal.deinit();
        s.search.deinit();
        s.budget.deinit();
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
    a.swarm.picking = null;
    a.swarm.preview = false;
    a.swarm.confirming_discard = false;
    a.swarm.open = false;
    a.view.focus_composer = true;
    a.redraw();
}
pub fn keys(c: *ui.Context, a: *App) bool {
    if (!a.swarm.open) return false;
    if (c.shortcut(.{ .key = ui.Shortcut.escape })) {
        if (a.swarm.picking != null or a.swarm.preview or a.swarm.confirming_discard) {
            a.swarm.picking = null;
            a.swarm.preview = false;
            a.swarm.confirming_discard = false;
            a.redraw();
        } else close(a);
    }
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
            if (s.current) |old| {
                // A refresh must never carry approval to a different proposal.
                if (next == null or !eql(u8, old.value.id, next.?.value.id) or
                    !eql(u8, old.value.patch orelse "", next.?.value.patch orelse ""))
                {
                    s.preview = false;
                    s.confirming_discard = false;
                }
                if (next == null) s.purpose = .build;
                old.deinit();
            }
            s.current = next;
            if (next == null or next.?.value.proposal() == null) s.preview = false;
            if (next != null) s.picking = null;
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
    a.swarm.preview = false;
    a.swarm.confirming_discard = false;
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
    const width = @min(494, @max(0, c.size.w - 24));
    ui.key(c, c.print("swarm-{d}", .{s.generation}));
    const reveal = ui.motion.springFrame(c, .default, .{ .initial = .{ .opacity = 0, .scale = 0.985, .y = 5 }, .target = .{ .opacity = 1, .scale = 1, .y = 0 } });
    const card = kit.shadowLg(ui.div(c).w(width).maxH(@max(0, c.size.h - 24)).p(20).column().gap(12).rounded(16).bg(k.overlay).border(k.border).borderW(1)).motion(reveal);
    defer card.end();
    _ = card.interaction();
    if (scrim.clicked() and !card.hovered()) return close(a);
    const proposal = if (s.current) |review| review.value.proposal() else null;
    const preview = s.preview and proposal != null;
    {
        const head = ui.div(c).row().wFull().itemsCenter().gap(8);
        defer head.end();
        if (preview) {
            if (kit.actionButton(c, k, "Back to swarm", .{ .kind = .quiet, .icon = .@"arrow-left", .icon_only = true })) s.preview = false;
        } else if (s.picking != null) {
            if (kit.actionButton(c, k, "Back to team", .{ .kind = .quiet, .icon = .@"arrow-left", .icon_only = true })) s.picking = null;
        } else icons.icon(c, .@"file-tree", 17, k.muted, 0);
        const title = if (preview) "Proposed changes" else if (s.picking) |index| if (s.draft.mode == .same) "Choose model" else roleName(c, s.purpose, index) else if (s.current) |run| if (run.value.mode == .build) "Swarm build" else "Swarm review" else "New swarm";
        ui.text(c, title, .{ .size = 16, .weight = .semibold, .color = k.text });
        ui.spacer(c);
        if (preview) {
            if (kit.copyButton(c, k, &a.view.copy_feedback, .{ .size = 28, .icon = 14, .tip = .{ .text = "Copy patch" } })) c.clipboard.write(c.clipboard.ctx, proposal.?);
        } else if (s.current == null and s.picking == null and width >= 350) purposePicker(c, s, k);
        if (kit.actionButton(c, k, "Close swarm", .{ .kind = .quiet, .icon = .close, .icon_only = true })) return close(a);
    }
    if (preview) return previewChanges(c, a, k, s.current.?.value, proposal.?);
    if (s.current == null and s.picking == null) return setup(c, a, k, width);
    ui.key(c, if (s.picking != null) "model-list" else "monitor");
    const body = ui.div(c).column().wFull().maxH(@max(80, c.size.h - 112)).scrollY().gap(12);
    defer body.end();
    if (s.current) |review| monitor(c, a, k, review.value, width) else if (s.picking) |index| picker(c, a, k, width, index);
    showError(c, a, k);
}

fn showError(c: *ui.Context, a: *App, k: theme.Colors) void {
    const s = &a.swarm;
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

fn catalog(a: *App, index: usize) ?*mp.Catalog {
    const id = agents[index].id;
    if (!available(a, id)) return null;
    return a.view.model_picker.catalogs.get(id) orelse mp.ensureCatalog(a, id, false);
}

fn modelsFor(a: *App, index: usize) []const Model {
    const cat = catalog(a, index) orelse return &.{};
    if (cat.failed or cat.loading or !cat.loaded) return &.{};
    return cat.models.items;
}

fn purposePicker(c: *ui.Context, s: *State, k: theme.Colors) void {
    const groups = @import("control_group.zig");
    if (groups.choices(c, k, "Swarm task", &.{ "Build", "Review" }, @backingInt(s.purpose), !s.busy, .radio_button)) |choice| {
        s.purpose = @fromBackingInt(@intCast(choice));
        s.failure.clear();
    }
}

fn modes(c: *ui.Context, a: *App, k: theme.Colors) void {
    const s = &a.swarm;
    const row = ui.div(c).row().wFull().p(3).rounded(10).bg(k.ink(0.05)).gap(2);
    defer row.end();
    for ([_]team.Mode{ .same, .custom, .auto }, [_][]const u8{ "Same model", "Custom", "Auto" }) |mode, title| {
        const selected = s.draft.mode == mode;
        ui.key(c, title);
        var b = ui.div(c).grow().w(0).h(30).center().rounded(7).control();
        if (selected) b = b.bg(k.overlay).border(k.border).borderW(1) else b = b.hover(k.hover);
        defer b.end();
        ui.text(c, title, .{ .size = 13, .color = if (selected) k.text else k.muted, .weight = .medium });
        if (activate(c, b, k, title, !s.busy, selected) and !selected) {
            s.draft.switchTo(mode);
            s.failure.clear();
        }
    }
}

fn agentTabs(c: *ui.Context, a: *App, k: theme.Colors, active: usize, width: f32) ?usize {
    const marks = [_]icons.Name{ .@"graff-mark", .@"openai-mark", .@"antigravity-mark", .@"claude-mark" };
    const bar = ui.div(c).row().wFull().gap(2);
    defer bar.end();
    var change: ?usize = null;
    for (agents, 0..) |agent, i| {
        const enabled = available(a, agent.id);
        const selected = i == active;
        const color = if (!enabled) k.faint else if (selected) k.text else k.muted;
        ui.key(c, agent.id);
        var b = ui.div(c).row().h(30).px(if (width < 400) 4 else 9).gap(5).center().rounded(7);
        if (selected) b = b.bg(k.selected);
        if (enabled) b = b.hover(k.hover).control() else b = @import("view_tooltip.zig").on(b, k, .{ .text = "Enable in Settings → Agents" });
        defer b.end();
        if (width >= 430) icons.icon(c, marks[i], 15, color, 0);
        ui.text(c, agent.label, .{ .size = if (width < 360) 11 else 13, .weight = .medium, .color = color });
        if (activate(c, b, k, agent.label, enabled and !a.swarm.busy, selected) and !selected) change = i;
    }
    return change;
}

fn picker(c: *ui.Context, a: *App, k: theme.Colors, width: f32, index: usize) void {
    const s = &a.swarm;
    const choice = s.draft.slot(index);
    if (agentTabs(c, a, k, s.browsing, width)) |i| {
        s.browsing = i;
        s.search.clear();
        s.search.focus();
    }
    const agent = agents[s.browsing];
    var enter = false;
    {
        const field = ui.div(c).row().itemsCenter().gap(8).wFull().px(10).py(9).rounded(8).border(k.border).borderW(1);
        defer field.end();
        icons.icon(c, .magnifer, 15, k.muted, 0);
        ui.key(c, "swarm-search");
        const result = ui.textField(c, &s.search, .{ .placeholder = "Search by model or provider", .placeholder_color = k.faint, .size = 14, .width = .fill, .bare = true });
        enter = result.submitted;
    }
    const cat = catalog(a, s.browsing) orelse return label(c, k, "Enable this agent in Settings → Agents, or choose another.");
    if (cat.loading) {
        const placeholder = ui.div(c).column().wFull().h(@min(336, @max(90, c.size.h - 236))).center();
        defer placeholder.end();
        return label(c, k, "Loading models…");
    }
    if (cat.failed or cat.models.items.len == 0) {
        label(c, k, "No models available. Check the account in Settings → Agents.");
        if (kit.actionButton(c, k, "Retry", .{})) _ = mp.refreshCatalog(a, agent.id);
        return;
    }
    if (!a.offscreen) @import("view_picker.zig").loadFavorites(a);
    const query = std.mem.trim(u8, s.search.text(), " \r\n\t");
    ui.key(c, c.print("results-{s}-{s}", .{ agent.id, query }));
    const list = ui.div(c).column().wFull().h(@min(336, @max(90, c.size.h - 236))).scrollY().gap(2);
    defer list.end();
    var found = false;
    // One row per route. A starred exact route wins its own search tier.
    for (0..6) |rank| {
        for (cat.models.items) |m| {
            const route = if (s.browsing == 0) mp.providerInfo(mp.route(m)).name else agent.label;
            const match = mp.searchRank(query, m) orelse if (mp.contains(route, query)) @as(u8, 2) else continue;
            if (rank / 2 != match) continue;
            const starred = a.view.model_picker.favorite(agent.id, m.id);
            if (starred != (rank % 2 == 0)) continue;
            if (m.id.len == 0 or m.id.len > 256 or (s.browsing == 0 and mp.provider(m.id).len == 0)) continue;
            const chosen = s.browsing == choice.agent and eql(u8, choice.pin().model, m.id);
            ui.key(c, m.id);
            const row = @import("view_tooltip.zig").on(ui.div(c).row().wFull().h(46).px(9).gap(9).rounded(8).itemsCenter().hover(k.hover), k, .{ .text = m.id }).control();
            defer row.end();
            icons.icon(c, mp.modelIcon(m), 17, k.text, 0);
            {
                const col = ui.div(c).column().w(0).grow().gap(2);
                defer col.end();
                kit.ellipsisText(c, m.label, .{ .size = 13, .color = k.text, .weight = .medium }, width - 118);
                kit.ellipsisText(c, if (m.billing) |b| c.print("{s} · {s}", .{ route, mp.billingLabel(b) }) else route, .{ .size = 12, .color = k.muted }, width - 118);
            }
            if (starred) icons.icon(c, .@"star-bold", 14, k.muted, 0);
            if (chosen) icons.icon(c, .check, 15, k.accent, 0);
            if (activate(c, row, k, c.print("{s} · {s}", .{ m.label, m.id }), true, chosen) or (enter and !found)) {
                if (!chosen) {
                    var model = m;
                    model.levels = @import("app_agent.zig").levelsForModel(a, agent.id, m);
                    choice.* = .forModel(s.browsing, model);
                }
                s.picking = null;
                s.failure.clear();
                c.changed = true;
                return;
            }
            found = true;
        }
    }
    if (!found) label(c, k, "No matches. Try a shorter name or a different agent.");
}

fn stepper(c: *ui.Context, k: theme.Colors, title: []const u8, n: usize, min: usize, max: usize, enabled: bool) usize {
    ui.key(c, title);
    const row = ui.div(c).row().wFull().itemsCenter().gap(5);
    defer row.end();
    ui.text(c, title, .{ .size = 13, .weight = .medium, .color = k.text });
    ui.spacer(c);
    const step = ui.div(c).row().itemsCenter().w(104).rounded(8).bg(k.ink(0.04));
    defer step.end();
    const minus = kit.actionButton(c, k, c.print("Decrease {s}", .{title}), .{ .icon = .minus, .icon_only = true, .kind = .quiet, .enabled = enabled and n > min });
    ui.spacer(c);
    ui.text(c, c.print("{d}", .{n}), .{ .size = 14, .weight = .semibold, .color = k.text, .tabular = true });
    ui.spacer(c);
    const plus = kit.actionButton(c, k, c.print("Increase {s}", .{title}), .{ .icon = .plus, .icon_only = true, .kind = .quiet, .enabled = enabled and n < max });
    return if (plus) n + 1 else if (minus) n - 1 else n;
}

fn roleName(c: *ui.Context, purpose: Purpose, index: usize) []const u8 {
    if (purpose == .build) return if (index == team.final) "Lead" else c.print("Worker {d}", .{index + 1});
    return if (index == team.final) "Final answer" else c.print("Reviewer {d}", .{index + 1});
}

fn modelRow(c: *ui.Context, a: *App, k: theme.Colors, width: f32, index: usize) bool {
    const s = &a.swarm;
    const choice = s.draft.slot(index);
    const pick = choice.pin();
    const same = s.draft.mode == .same;
    const model = if (choice.len > 0) choice.find(modelsFor(a, choice.agent)) else null;
    const levels: []const []const u8 = if (model) |m| @import("app_agent.zig").levelsForModel(a, pick.agent, m) else &.{};
    const role = if (same) "All agents" else roleName(c, s.purpose, index);
    ui.key(c, role);
    const row = ui.div(c).row().wFull().itemsCenter().gap(4);
    defer row.end();
    if (!same) {
        const title = ui.div(c).w(if (width < 400) 42 else 88);
        defer title.end();
        const compact = if (index != team.final) c.print("#{d}", .{index + 1}) else if (s.purpose == .build) "Lead" else "Final";
        ui.text(c, if (width >= 400) role else compact, .{ .size = 12, .color = k.muted });
    }
    const title = if (model) |m| m.label else if (choice.len > 0) "Re-select model" else "Choose model";
    const has_effort = levels.len > 0;
    {
        var b = ui.div(c).row().w(0).grow().h(if (same) 44 else 40).rounded(8).px(9).itemsCenter().gap(7);
        b = b.hover(k.hover).control().border(k.border).borderW(1);
        if (model != null) b = @import("view_tooltip.zig").on(b, k, .{ .text = pick.model });
        defer b.end();
        if (width >= 410) icons.icon(c, if (model) |m| mp.modelIcon(m) else .magnifer, 16, k.muted, 0);
        {
            const text = ui.div(c).column().w(0).grow().gap(1);
            defer text.end();
            // Measure the live column. Compact roles and the hidden maker mark
            // give the model back enough space to distinguish Flash from Pro.
            const estimate = width - (if (same) @as(f32, 115) else @as(f32, 207)) - (if (has_effort) @as(f32, 96) else 0);
            const limit = if (c.rects.get(c.node(text.index).id)) |r| r.w else @max(64, estimate);
            kit.ellipsisText(c, title, .{ .size = 13, .weight = .medium, .color = if (model == null and choice.len > 0) k.danger else k.text }, limit);
            if (model) |m| {
                const route = if (choice.agent == 0) mp.providerInfo(mp.route(m)).name else agents[choice.agent].label;
                kit.ellipsisText(c, if (choice.agent == 0) c.print("Graff · {s}", .{route}) else route, .{ .size = 11, .color = k.muted }, limit);
            }
        }
        {
            icons.icon(c, .@"alt-arrow-down", 12, k.muted, 0);
            if (activate(c, b, k, c.print("{s} · {s}", .{ role, title }), !s.busy, false)) {
                s.browsing = choice.agent;
                s.picking = index;
                s.search.clear();
                s.search.focus();
            }
        }
    }
    if (has_effort) {
        var next: usize = 0;
        if (pick.reasoning) |effort| {
            for (levels, 0..) |level, i| {
                if (eql(u8, level, effort)) {
                    next = i + 1;
                    break;
                }
            } else {
                choice.setEffort("");
                c.changed = true;
                return false;
            }
        }
        const current = if (pick.reasoning) |level| mp.levelLabel(level, mp.binary(levels)) else "Default";
        if (kit.actionButton(c, k, current, .{ .key = "effort", .icon = if (width >= 430) .tuning else null, .min_w = if (width >= 430) 96 else 0, .name = c.print("{s} effort · {s}", .{ role, current }), .kind = .quiet, .tip = "Change reasoning effort", .enabled = !s.busy })) {
            choice.setEffort(if (next < levels.len) levels[next] else "");
        }
    }
    if (model != null and !has_effort and pick.reasoning != null) {
        choice.setEffort("");
        c.changed = true;
        return false;
    }
    return model != null;
}

fn setup(c: *ui.Context, a: *App, k: theme.Colors, width: f32) void {
    const s = &a.swarm;
    const draft = &s.draft;
    if (width < 350) purposePicker(c, s, k);
    const build = s.purpose == .build;
    // Scroll the assignments, keeping the run count and Start in reach.
    ui.key(c, "team");
    const body = ui.div(c).column().wFull().maxH(@max(80, c.size.h - (if (width < 350) @as(f32, 198) else 158))).scrollY().pr(8).gap(12);
    const project = if (a.selected) |id| if (a.findChat(id)) |chat| a.findSpace(chat.space_id) else null else a.newChatSpace();
    if (project) |p| {
        const cwd = if (a.selected) |id| if (a.findChat(id)) |chat| chat.cwd orelse p.path else p.path else p.path;
        kit.ellipsisText(c, cwd, .{ .size = 12, .color = k.muted }, width - 50);
    } else label(c, k, "Open a local project to start a swarm.");
    {
        const field = ui.div(c).row().wFull().px(10).py(10).rounded(8).border(k.border).borderW(1);
        defer field.end();
        ui.key(c, "swarm-goal");
        _ = ui.textField(c, &s.goal, .{ .placeholder = if (build) "What should the team build?" else "What should the agents review?", .placeholder_color = k.faint, .size = 14, .width = .fill, .bare = true });
    }
    modes(c, a, k);
    const goal = std.mem.trim(u8, s.goal.text(), " \r\n\t");
    const auto = draft.mode == .auto;
    var count = if (auto) draft.suggest(modelsFor(a, 0), goal) else draft.count;
    if (draft.mode == .same) {
        if (agentTabs(c, a, k, draft.shared.agent, width)) |i| draft.shared = .{ .agent = i };
    }
    var ready = true;
    if (draft.mode == .same) {
        ready = modelRow(c, a, k, width, 0);
        if (!available(a, draft.shared.pin().agent)) label(c, k, "Choose an enabled agent or sign in under Settings → Agents.");
    }
    {
        const group = ui.div(c).column().wFull().gap(3);
        defer group.end();
        const revised = stepper(c, k, if (build) "Workers" else "Reviewers", count, 2, 6, !s.busy);
        if (count != revised) {
            count = revised;
            if (auto) draft.auto_count = count else draft.count = count;
        }
        if (draft.mode == .custom) {
            for (0..count) |i| ready = modelRow(c, a, k, width, i) and ready;
            ready = modelRow(c, a, k, width, team.final) and ready;
        }
        if (auto) {
            const models = modelsFor(a, 0);
            if (draft.slot(0).find(models)) |first| {
                const last = draft.slot(team.final).find(models) orelse first;
                label(c, k, "Auto uses CodeGraff credits and each model’s highest available reasoning effort. Switch to Custom to adjust it.");
                kit.ellipsisText(c, c.print("{d} × {s}  →  {s}", .{ count, first.label, last.label }), .{ .size = 13, .weight = .medium, .color = k.text }, width - 42);
            } else {
                ready = false;
                const cat = catalog(a, 0);
                if (cat != null and cat.?.loading) label(c, k, "Checking available models…") else {
                    label(c, k, "Auto needs DeepSeek Flash on CodeGraff. Choose another model in Same model, or refresh.");
                    if (kit.actionButton(c, k, "Refresh models", .{ .enabled = available(a, "graff") })) _ = mp.refreshCatalog(a, "graff");
                }
            }
        }
    }
    kit.hairline(c, k);
    var picks: [7]team.Pick = undefined;
    var credits = ready;
    for (0..count + 1) |i| {
        picks[i] = draft.slot(if (i == count) team.final else i).pin();
        credits = credits and team.creditRoute(picks[i]);
    }
    const total = count + 1 + @as(usize, @intFromBool(build));
    const limit = stepper(c, k, "Run limit", @min(total + draft.extra, team.max_runs), total, team.max_runs, !s.busy);
    draft.extra = limit - total;
    const amount = std.mem.trim(u8, s.budget.text(), " \t");
    if (credits or amount.len > 0) {
        const row = ui.div(c).row().wFull().itemsCenter().gap(6);
        defer row.end();
        label(c, k, "Credit budget (USD)");
        ui.spacer(c);
        if (credits) {
            const field = ui.div(c).row().w(104).px(9).py(6).border(k.border).borderW(1).rounded(7);
            defer field.end();
            ui.key(c, "credit-budget");
            _ = ui.textField(c, &s.budget, .{ .placeholder = "Optional", .size = 13, .placeholder_color = k.faint, .width = .fill, .bare = true });
        } else if (kit.actionButton(c, k, "Clear budget", .{})) s.budget.clear();
    }
    // Re-read after the field handles edits. A buffer can be reallocated.
    const value = std.mem.trim(u8, s.budget.text(), " \t");
    const budget = team.micros(value);
    if (value.len > 0) {
        if (!credits or budget == null) {
            ready = false;
            ui.text(c, if (!credits) "Use only CodeGraff models with Graff, or clear the budget." else "Enter a positive amount with up to two decimals.", .{ .size = 12, .color = k.danger, .wrap = true });
        } else label(c, k, c.print("Split across {d} runs including retries. Graff stops new requests at the estimate. In-flight requests can cost more.", .{limit}));
    }
    if (build) {
        label(c, k, "The lead assigns tasks and checks the result. Up to two workers run at once. Edits stay in separate copies of a clean Git project until you apply them.");
    } else {
        label(c, k, "Up to two agents review at once with read-only access. One final answer brings the findings together.");
    }
    showError(c, a, k);
    body.end();
    const foot = ui.div(c).row().itemsCenter().wFull();
    defer foot.end();
    ui.text(c, c.print("{d} runs", .{total}), .{ .size = 13, .weight = .medium, .color = k.text });
    if (width >= 350) label(c, k, c.print(" · {d} {s} available", .{ draft.extra, if (draft.extra == 1) @as([]const u8, "retry") else "retries" }));
    ui.spacer(c);
    if (kit.actionButton(c, k, if (s.starting) "Starting…" else "Start swarm", .{ .kind = .primary, .enabled = project != null and goal.len > 0 and ready and a.engine.up() and !s.busy })) {
        s.starting = true;
        act(a, .{ .op = "launch", .mode = @tagName(s.purpose), .spaceId = project.?.id, .parent = a.selected, .goal = goal, .reviewers = picks[0..count], .verifier = picks[count], .maxRuns = limit, .creditBudgetMicros = budget });
    }
}

fn monitor(c: *ui.Context, a: *App, k: theme.Colors, r: Review, width: f32) void {
    const enabled = a.engine.up() and !a.swarm.busy;
    const build = r.mode == .build;
    if (r.tasks.len == 0) return label(c, k, "No tasks found. Reopen the swarm to refresh.");
    kit.ellipsisText(c, r.cwd, .{ .size = 12, .color = k.muted }, width - 42);
    kit.ellipsisText(c, r.goal, .{ .size = 14, .weight = .medium, .color = k.text }, width - 42);
    var reserved: usize = 0;
    for (r.tasks) |task| reserved += task.attempt;
    const can_retry = if (r.maxRuns) |limit| reserved < limit else true;
    if (r.maxRuns) |limit| {
        const cost = if (r.creditBudgetMicros) |b| c.print(" · ${d}.{d:0>2} budget", .{ b / 1000000, (b % 1000000) / 10000 }) else "";
        label(c, k, c.print("{d} of {d} runs reserved{s}", .{ reserved, limit, cost }));
    }
    for (r.tasks, 0..) |task, i| {
        const last = i + 1 == r.tasks.len;
        const planning = build and i == 0;
        const agent_name = for (agents) |agent| {
            if (eql(u8, agent.id, task.agent)) break agent.label;
        } else task.agent;
        const name = if (!build)
            (if (last) agent_name else c.print("{s} {d}", .{ agent_name, i + 1 }))
        else if (planning) "Plan" else if (last) "Verify" else if (task.assignment == null) c.print("Worker {d}", .{i}) else c.print("{d} · {s}", .{ i, if (task.edit) @as([]const u8, "Edit") else "Read-only" });
        if (last or (build and i == 1)) kit.hairline(c, k);
        if (last and !build) label(c, k, "Combined answer");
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
                .queued => if (r.paused) "Paused" else if (last and blocked(r)) "Blocked" else if (build and !planning and r.tasks[0].phase != .complete) (if (blocked(r)) "Blocked" else "Awaiting plan") else if (last) "Waiting for replies" else "Queued",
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
                if (can_retry and kit.actionButton(c, k, "Retry", .{ .kind = .quiet, .enabled = enabled })) act(a, .{ .op = "retry", .id = r.id, .chatId = task.chatId });
            } else if (task.active() and task.phase != .stopping) {
                if (kit.actionButton(c, k, "Stop", .{ .kind = .quiet, .enabled = enabled })) act(a, .{ .op = "stop", .id = r.id, .chatId = task.chatId });
            }
            if (!(last and task.phase == .complete) and kit.actionButton(c, k, "Open chat", .{ .icon = .@"arrow-up-right", .icon_only = true, .kind = .quiet, .enabled = a.findChat(task.chatId) != null, .name = c.print("Open {s} chat", .{name}) })) {
                close(a);
                a.openChatInTab(task.chatId);
                return;
            }
        }
        if (task.assignment) |assignment| ui.text(c, assignment, .{ .size = 13, .line_height = 18, .color = k.text, .wrap = true });
        if (task.model) |m| {
            const model = if (task.reasoning) |level| c.print("{s} · {s}", .{ m, mp.levelLabel(level, false) }) else m;
            kit.ellipsisText(c, if (build) c.print("{s} · {s}", .{ agent_name, model }) else model, .{ .size = 12, .color = k.muted }, width - 42);
        }
        if (task.message) |message| label(c, k, message);
    }
    if (blocked(r) and !can_retry) label(c, k, "Run limit reached. Start a new swarm to try again.") else if (blocked(r) and r.pending()) label(c, k, "Retry the missing tasks to continue.");
    if (r.applied) label(c, k, "Changes applied to your project.");
    const proposed = r.proposal() != null;
    if (proposed and a.swarm.confirming_discard) {
        label(c, k, "Discard the proposed changes? Your project will stay untouched.");
        const row = ui.div(c).row().wFull().itemsCenter();
        defer row.end();
        if (kit.actionButton(c, k, "Cancel", .{ .kind = .quiet })) a.swarm.confirming_discard = false;
        ui.spacer(c);
        if (kit.actionButton(c, k, "Discard changes", .{ .kind = .danger, .enabled = enabled })) act(a, .{ .op = "clear", .id = r.id });
        return;
    }
    const foot = ui.div(c).row().itemsCenter().wFull();
    defer foot.end();
    if (r.pending()) {
        if (kit.actionButton(c, k, if (r.paused) "Resume queue" else "Pause queue", .{ .enabled = enabled })) act(a, .{ .op = "pause", .id = r.id, .paused = !r.paused });
    }
    if (proposed) {
        if (kit.actionButton(c, k, "Discard changes…", .{ .kind = .quiet, .icon = .@"trash-bin-minimalistic", .icon_only = true, .enabled = enabled })) a.swarm.confirming_discard = true;
        ui.spacer(c);
    }
    if (!r.pending() and !r.live() and !blocked(r)) {
        if (kit.actionButton(c, k, "View answer", .{ .kind = if (proposed) .quiet else .primary, .icon = if (proposed and width < 340) .@"arrow-up-right" else null, .icon_only = proposed and width < 340, .enabled = a.findChat(r.tasks[r.tasks.len - 1].chatId) != null })) {
            close(a);
            a.openChatInTab(r.tasks[r.tasks.len - 1].chatId);
            return;
        }
    }
    if (proposed) {
        if (kit.actionButton(c, k, "Review changes", .{ .kind = .primary })) a.swarm.preview = true;
    } else {
        ui.spacer(c);
        if (!r.live() and kit.actionButton(c, k, if (r.pending()) "Discard queue" else "New swarm", .{ .kind = .secondary, .enabled = enabled, .tip = "Dismiss this swarm" })) act(a, .{ .op = "clear", .id = r.id });
    }
}

/// Keep the entire proposal reachable while bounding layout cost for patches
/// with many short lines. The engine owns the patch and applies it by run ID.
fn previewChanges(c: *ui.Context, a: *App, k: theme.Colors, r: Review, patch: []const u8) void {
    const s = &a.swarm;
    ui.key(c, r.id);
    const panel = ui.div(c).column().wFull().gap(12);
    defer panel.end();
    label(c, k, r.cwd);
    const lines_per_page = 160;
    const text = std.mem.trimEnd(u8, patch, "\n");
    const pages = std.mem.countScalar(u8, text, '\n') / lines_per_page + 1;
    const page = &c.state(struct { index: usize = 0 }, "patch-page").index;
    page.* = @min(page.*, pages - 1);
    if (pages > 1) {
        const nav = ui.div(c).row().wFull().itemsCenter();
        defer nav.end();
        if (kit.actionButton(c, k, "Previous page", .{ .kind = .quiet, .icon = .@"arrow-left", .icon_only = true, .enabled = page.* > 0 })) page.* -= 1;
        ui.spacer(c);
        label(c, k, c.print("Page {d} of {d}", .{ page.* + 1, pages }));
        ui.spacer(c);
        if (kit.actionButton(c, k, "Next page", .{ .kind = .quiet, .icon = .@"arrow-right", .icon_only = true, .enabled = page.* + 1 < pages })) page.* += 1;
    }
    {
        ui.key(c, c.print("patch-{d}", .{page.*}));
        const body = ui.div(c).column().wFull().maxH(@max(80, c.size.h - 280)).scrollY().p(8).rounded(8).border(k.border).borderW(1);
        defer body.end();
        c.node(body.index).style.selectable = true;
        var lines = std.mem.splitScalar(u8, text, '\n');
        for (0..page.* * lines_per_page) |_| _ = lines.next();
        for (0..lines_per_page) |_| {
            const line = lines.next() orelse break;
            const wash = @import("view_markdown.zig").diffLineWash(k, line);
            const row = ui.div(c).wFull().px(4).bg(wash orelse .transparent);
            defer row.end();
            ui.text(c, if (line.len == 0) " " else line, .{ .size = 12, .line_height = 18, .mono = true, .color = k.text, .wrap = true });
        }
    }
    showError(c, a, k);
    const foot = ui.div(c).row().itemsCenter().wFull();
    defer foot.end();
    ui.spacer(c);
    if (kit.actionButton(c, k, if (s.busy) "Applying…" else "Apply changes", .{ .kind = .primary, .enabled = a.engine.up() and !s.busy })) act(a, .{ .op = "apply", .id = r.id });
}

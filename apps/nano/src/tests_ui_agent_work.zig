//! Offscreen UI regressions for subagent & task management:
//! composer-footer Agent Work pill + popover card, structured `.todo` checklist,
//! live `Agent` rows with `WatchToolProgress` tails, parked `graff/waiting`
//! banner, and `.subagent` surface header + steer bar. Synthetic data only.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

test {
    _ = @import("agent_work.zig");
    _ = @import("app_tool_progress.zig");
    _ = @import("tests_stream_work.zig");
    _ = @import("view_agent_work.zig");
    _ = @import("view_host.zig");
}

const synthetic_chats =
    \\[{"id":"chat-syn","deviceId":"dev-syn","title":"Subagent task verification","cwd":"/work/synthetic","archived":false,"config":{"harness":"graff","model":"gpt-6.1-sol"}}]
;

const live_fixture =
    \\{"reset":[
    \\  {"id":"u1","role":"user","parts":[{"id":"up","kind":"text","text":"Verify the subagent and task UI"}]},
    \\  {"id":"a1","role":"assistant","status":"streaming","createdAt":10000,"parts":[
    \\    {"id":"todo-1","kind":"tool","resolved":true,"call":{"kind":"todo","items":[
    \\      {"text":"Map adapter events","done":true},
    \\      {"text":"Prove state machine bounds","done":false},
    \\      {"text":"Render showcase snapshots","done":false}]}},
    \\    {"id":"ag-1","kind":"tool","resolved":false,"subagentRef":"doc-lean-1","call":{
    \\      "kind":"unknown","name":"Agent: Lean verifier","input":{"model":"claude-opus-4-6"}}},
    \\    {"id":"ag-2","kind":"tool","resolved":false,"subagentRef":"doc-ui-2","call":{
    \\      "kind":"unknown","name":"Agent: Layout auditor","input":{"model":"gpt-6.1-sol"}}},
    \\    {"id":"edit-1","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"src/agent_work.zig"},"diffStats":[{"path":"src/agent_work.zig","additions":24,"deletions":2}]},
    \\    {"id":"exec-1","kind":"tool","resolved":false,"call":{"kind":"exec","command":"zig build test"}}
    \\  ]}
    \\],"contextUsage":{"tokens":42000,"window":200000}}
;

const live_progress =
    \\[
    \\  {"toolId":"ag-1","output":"▸ Checking 360 state cells\n▸ Proving card_within_window","state":"running"},
    \\  {"toolId":"ag-2","output":"▸ Measuring descender clearance","state":"running"}
    \\]
;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, transcript_json: []const u8, progress_json: ?[]const u8) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = true;
        h.a.settings.set(.transcript_compact_mode, false);

        var chats = try std.json.parseFromSlice(std.json.Value, testing.allocator, synthetic_chats, .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.a.openChat("chat-syn", null);

        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, transcript_json, .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);

        if (progress_json) |pj| {
            var prog = try std.json.parseFromSlice(std.json.Value, testing.allocator, pj, .{});
            defer prog.deinit();
            try @import("app_progress.zig").apply(&h.a, "chat-syn", prog.value);
        }

        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1280, .height = 820, .dark = true });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }
};

test "809 footer Agent Work chip opens clamped popover and links into subagent surface" {
    var h: Harness = undefined;
    try h.init(live_fixture, live_progress);
    defer h.deinit();

    // Footer chip shows live agent count beside the context meter.
    try testing.expect(h.t.hasText("2 agents"));
    const anchor = h.a.view.agent_work.anchor orelse return error.MissingAgentWorkAnchor;

    // Click the footer chip to pin open the Agent Work popover card.
    h.t.click(anchor.x + anchor.w / 2, anchor.y + anchor.h / 2);
    h.t.advance(0.2);
    h.t.settle(1);

    try testing.expect(h.a.view.agent_work.open);
    try testing.expect(h.t.hasText("Tasks"));
    try testing.expect(h.t.hasText("1 of 3"));
    try testing.expect(h.t.hasText("Map adapter events"));
    try testing.expect(h.t.hasText("Prove state machine bounds"));
    try testing.expect(h.t.hasText("2 agents running"));
    try testing.expect(h.t.hasText("Lean verifier"));
    try testing.expect(h.t.hasText("Proving card_within_window"));
    try testing.expect(h.t.hasText("claude-opus-4-6"));
    try testing.expect(h.t.hasText("Agents"));
    try testing.expect(h.t.hasText("Terminal"));
    try testing.expect(h.t.hasText("Files"));

    const card = h.a.view.agent_work.card orelse return error.MissingAgentWorkCard;
    try testing.expect(card.x >= 8);
    try testing.expect(card.y >= 8);
    try testing.expect(card.x + card.w <= 1280 - 8 + 0.5);
    try testing.expect(card.y + card.h <= 820 - 8 + 0.5);

    snap(&h, "agent-work-popover-dark");
    h.a.dark = false;
    h.t.settle(1);
    snap(&h, "agent-work-popover-light");
    h.a.dark = true;
    h.t.settle(1);

    // Clicking a linked subagent row inside the popover opens the right-hand subagent surface with header + steer bar.
    try h.t.clickText("claude-opus-4-6");
    h.t.settle(2);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(@import("app_panels.zig").TabKind.subagent, h.a.panels.activeTab().?.kind);
    try testing.expect(h.t.containsText("Steer Lean verifier"));
    const child = h.a.panels.activeTab().?.agent.?;
    const child_frame = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"child-reply","role":"assistant","status":"streaming","parts":[{"id":"child-text","kind":"text","text":"Verifying the synthetic task boundaries and reporting progress."}]}]}
    , .{});
    defer child_frame.deinit();
    try child.transcript.apply(child_frame.value);
    child.loaded = true;
    h.t.settle(1);
    snap(&h, "subagent-surface-dark");
    const completed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"items":[{"toolId":"ag-1","output":"Synthetic check complete","state":"completed"}]}
    , .{});
    defer completed.deinit();
    try @import("app_progress.zig").apply(&h.a, "chat-syn", completed.value);
    h.t.settle(1);
    try testing.expect(h.t.containsText("Follow up on Lean verifier"));
    try testing.expect(h.t.hasText("Done"));
    h.a.dark = false;
    h.t.settle(1);
    snap(&h, "subagent-surface-light");
}

test "809 expanding Todo in the task tree renders a structured checklist instead of raw JSON" {
    // Amended for the activity card (docs/test-plans/activity-card.md): the
    // turn's latest todo is its own checklist card, shown without opening
    // anything. Issue 809's point stays: the structured checklist, never
    // the call's raw JSON.
    var h: Harness = undefined;
    try h.init(live_fixture, live_progress);
    defer h.deinit();

    // Top-level subagent rows stream live WatchToolProgress tails directly in the transcript.
    try testing.expect(h.t.hasText("Proving card_within_window"));

    const items = [_]struct { text: []const u8, state: []const u8 }{
        .{ .text = "Map adapter events", .state = "Done" },
        .{ .text = "Prove state machine bounds", .state = "In progress" },
        .{ .text = "Render showcase snapshots", .state = "Not started" },
    };
    for (items) |it| {
        const r = h.t.findText(it.text) orelse return error.ChecklistItemMissing;
        var named = false;
        for (h.t.ctx.a11y_items.items) |a11y| {
            const g = h.t.ctx.nodes.items[a11y.node_index].rect;
            if (a11y.role == .image and std.mem.eql(u8, a11y.label, it.state) and @abs((g.y + g.h / 2) - (r.y + r.h / 2)) < 2) named = true;
        }
        try testing.expect(named);
    }
    // The live checklist is not also a row in the group of calls.
    try testing.expect(!h.t.hasText("1/3 done"));
    snap(&h, "todo-checklist-dark");
    // Never dump raw JSON invocation text for structured todo checklists.
    try testing.expect(!h.t.containsText("\"kind\": \"todo\""));
    try testing.expect(!h.t.containsText("\"items\""));
}

test "Agent Work keeps same-named waiting workers with distinct IDs" {
    const progress = @import("app_tool_progress.zig");
    var workers = [_]progress.WaitingAgent{
        .{ .id = "bg-1", .name = "Reviewer", .task = "Check docs" },
        .{ .id = "bg-2", .name = "Reviewer", .task = "Check code" },
        .{ .id = "bg-1", .name = "Renamed reviewer" },
        .{ .name = "Reviewer" },
    };
    var state = progress.State.init(testing.allocator);
    defer state.deinit();
    state.waiting = .{ .agents = &workers };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const work = @import("agent_work.zig").derive(arena.allocator(), &.{}, &state, false);
    try testing.expectEqual(@as(usize, 2), work.agents.len);
    try testing.expectEqual(@as(usize, 2), work.runningAgents());
    try testing.expectEqualStrings("bg-1", work.agents[0].part_id);
    try testing.expectEqualStrings("bg-2", work.agents[1].part_id);
    try testing.expectEqualStrings("Check code", work.agents[1].detail);
}

test "809 parked session displays cross-turn graff/waiting subagent status until cleared" {
    const settled_turn =
        \\{"reset":[
        \\  {"id":"u1","role":"user","parts":[{"id":"up","kind":"text","text":"Spawn background audit"}]},
        \\  {"id":"a1","role":"assistant","status":"complete","parts":[
        \\    {"id":"p1","kind":"text","text":"Launched the background audit; I will wake when it reports back."}
        \\  ]}
        \\]}
    ;
    const waiting_progress =
        \\[{"toolId":"harness:graff-waiting","output":"{\"text\":\"Waiting on 1 background subagent\",\"wakes\":true,\"agents\":[{\"id\":\"bg-1\",\"name\":\"Security auditor\",\"model\":\"claude-opus-4-6\",\"task\":\"Scanning auth routes\"}]}","state":"parked"}]
    ;

    var h: Harness = undefined;
    try h.init(settled_turn, waiting_progress);
    defer h.deinit();

    try testing.expect(h.t.hasText("Waiting on 1 background subagent"));
    try testing.expect(h.t.hasText("· wakes when done"));
    try testing.expect(h.t.hasText("1 agent running"));

    snap(&h, "parked-waiting-dark");
    // Clearing graff/waiting removes both the banner and the running footer pill.
    var cleared = try std.json.parseFromSlice(std.json.Value, testing.allocator, "[]", .{});
    defer cleared.deinit();
    try @import("app_progress.zig").apply(&h.a, "chat-syn", cleared.value);
    h.t.settle(1);

    try testing.expect(!h.t.hasText("Waiting on 1 background subagent"));
    try testing.expect(!h.t.hasText("1 agent running"));
}

test "809 Agent Work synthetic regression" {
    var h: Harness = undefined;
    try h.init(live_fixture, live_progress);
    defer h.deinit();
    if (std.c.getenv("NANO_SNAP_DIR")) |dir| {
        var buf: [2048]u8 = undefined;
        try h.t.screenshot(try std.fmt.bufPrint(&buf, "{s}/agent-work.png", .{std.mem.span(dir)}));
    }
    try testing.expect(h.t.hasText("2 agents"));
}

/// The writing plane around node `from`: its nearest rounded ancestor
/// with a hairline edge.
fn planeOf(h: *Harness, from: u32) !u32 {
    var at = from;
    while (true) {
        const n = h.t.ctx.node(at);
        if (n.style.border != null and n.style.border_width > 0 and n.style.radius > 0) return at;
        if (at == 0 or n.parent == std.math.maxInt(u32)) return error.NoWritingPlane;
        at = n.parent;
    }
}

fn within(h: *Harness, index: u32, ancestor: u32) bool {
    var at = index;
    while (at != std.math.maxInt(u32)) : (at = h.t.ctx.node(at).parent) {
        if (at == ancestor) return true;
        if (at == 0) return false;
    }
    return false;
}

fn textNode(h: *Harness, s: []const u8) ?u32 {
    for (h.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
        .text => |t| if (std.mem.eql(u8, t.str, s) and n.rect.w > 0) return @intCast(i),
        else => {},
    };
    return null;
}

/// The round Send button inside plane `p`.
fn sendIn(h: *Harness, p: u32) ?u32 {
    for (h.t.ctx.nodes.items, 0..) |n, i| {
        if (n.style.corner_circular and (if (n.style.background) |bg| bg.a > 0 else false) and n.rect.w > 0 and within(h, @intCast(i), p)) return @intCast(i);
    }
    return null;
}

const PlaneLook = struct {
    radius: f32,
    background: ?ui.Color,
    border: ?ui.Color,
    border_width: f32,
    height: f32,
    shadows: usize,
    text_size: f32,
    line_height: f32,
    placeholder: ui.Color,
    send_size: f32,
    send_fill: ?ui.Color,

    fn of(h: *Harness, plane: u32, placeholder: u32) !PlaneLook {
        const n = h.t.ctx.node(plane);
        const ph = switch (h.t.ctx.node(placeholder).content) {
            .text => |t| t,
            else => return error.NoPlaceholder,
        };
        // No round Send in the plane reads as a 0-point one, so the
        // comparison below names what differs.
        const send: ?*const @TypeOf(n.*) = if (sendIn(h, plane)) |i| h.t.ctx.node(i) else null;
        return .{
            .radius = n.style.radius,
            .background = n.style.background,
            .border = n.style.border,
            .border_width = n.style.border_width,
            .height = n.rect.h,
            .shadows = n.style.shadows.len + @intFromBool(n.style.shadow != null),
            .text_size = ph.style.size,
            .line_height = ph.style.line_height,
            .placeholder = ph.color,
            .send_size = if (send) |s| s.rect.w else 0,
            .send_fill = if (send) |s| s.style.background else null,
        };
    }
};

fn composerPlane(h: *Harness) !u32 {
    for (h.t.ctx.nodes.items, 0..) |n, i| if (n.id == h.a.view.composer_id) return planeOf(h, @intCast(i));
    return error.NoComposerField;
}

fn openSubagent(h: *Harness, part_index: usize) *@import("app_subagents.zig").Agent {
    const part = &h.a.transcript.entries.items[1].parts.items[part_index];
    @import("app_subagents.zig").open(&h.a, "chat-syn", part);
    @import("app_subagents.zig").settleFrame(&h.a);
    h.t.settle(1);
    return h.a.panels.activeTab().?.agent.?;
}

test "steer field is the compact composer's writing plane: radius, fill, edge, type, height, Send and focus ring in Light and Dark, window and fullscreen" {
    for ([_]bool{ true, false }) |dark| for ([_]bool{ false, true }) |full| {
        var h: Harness = undefined;
        try h.init(live_fixture, live_progress);
        defer h.deinit();
        h.a.dark = dark;
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"WatchDocMessages":[],"FocusChat":{}}
        , .{});
        h.a.engine.state = .connected;
        if (full) h.a.setFullScreen(true);
        try testing.expectEqual(full, h.a.view.full_screen);
        _ = openSubagent(&h, 1);
        h.a.view.focus_composer = true;
        h.t.settle(1);
        var name: [64]u8 = undefined;
        snap(&h, try std.fmt.bufPrint(&name, "steer-plane-{s}-{s}", .{ if (dark) "dark" else "light", if (full) "fullscreen" else "window" }));

        const steer_ph = textNode(&h, "Steer Lean verifier…") orelse return error.NoSteerPlaceholder;
        const composer_ph = textNode(&h, "Do anything…") orelse return error.NoComposerPlaceholder;
        const steer = try planeOf(&h, steer_ph);
        const composer = try composerPlane(&h);
        try testing.expect(steer != composer);
        // The composer has the keys: its edge is the focus ring, the steer
        // field's the resting hairline.
        const ring = h.t.ctx.node(composer).style.border;
        const resting_steer = try PlaneLook.of(&h, steer, steer_ph);
        const focused_composer = try PlaneLook.of(&h, composer, composer_ph);

        // Everything but the edge is the composer's: corners, fill, hairline
        // width, height, shadow, type, placeholder colour and Send.
        var want = focused_composer;
        want.border = null;
        var got = resting_steer;
        got.border = null;
        testing.expectEqual(want, got) catch |err| {
            std.debug.print("dark={} full={}\nwant {any}\ngot  {any}\n", .{ dark, full, want, got });
            return err;
        };

        // Give the steer field the keys: the rings swap, to the composer's.
        const r = h.t.ctx.node(steer).rect;
        h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        h.t.settle(1);
        const steer2 = try planeOf(&h, textNode(&h, "Steer Lean verifier…") orelse return error.NoSteerPlaceholder);
        const composer2 = try composerPlane(&h);
        const resting = h.t.ctx.node(composer2).style.border;
        try testing.expect(!std.meta.eql(ring, resting));
        try testing.expectEqual(resting, resting_steer.border);
        try testing.expectEqual(ring, h.t.ctx.node(steer2).style.border);
    };
}

test "steer field leads with the subagent's own mark, named for what it runs on, with graff's when no model is known" {
    const fixture = try std.mem.replaceOwned(u8, testing.allocator, live_fixture,
        \\    {"id":"edit-1",
    ,
        \\    {"id":"ag-3","kind":"tool","resolved":false,"subagentRef":"doc-docs-3","call":{
        \\      "kind":"unknown","name":"Agent: Docs scout","input":{}}},
        \\    {"id":"edit-1",
    );
    defer testing.allocator.free(fixture);
    const icons_svg = @import("icons_svg");
    inline for ([_]struct { part: usize, title: []const u8, mark: []const u8, label: []const u8 }{
        .{ .part = 1, .title = "Lean verifier", .mark = "claude-mark", .label = "Lean verifier runs on claude-opus-4-6" },
        .{ .part = 2, .title = "Layout auditor", .mark = "openai-mark", .label = "Layout auditor runs on gpt-6.1-sol" },
        .{ .part = 3, .title = "Docs scout", .mark = "graff-mark", .label = "Docs scout runs on graff" },
    }) |case| {
        var h: Harness = undefined;
        try h.init(fixture, live_progress);
        defer h.deinit();
        const sub = openSubagent(&h, case.part);
        try testing.expectEqualStrings(case.title, sub.title);
        const placeholder = try std.fmt.allocPrint(testing.allocator, "Steer {s}…", .{case.title});
        defer testing.allocator.free(placeholder);
        const steer = try planeOf(&h, textNode(&h, placeholder) orelse return error.NoSteerPlaceholder);
        var mark: ?u32 = null;
        var generic = false;
        for (h.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
            .image => |img| if (img.source == .encoded and within(&h, @intCast(i), steer)) {
                if (std.mem.eql(u8, img.source.encoded, icons_svg.get(case.mark))) mark = @intCast(i);
                if (std.mem.eql(u8, img.source.encoded, icons_svg.get("bot"))) generic = true;
            },
            else => {},
        };
        const at = mark orelse return error.SubagentMarkMissing;
        try testing.expect(!generic);
        // Its accessible name says what the subagent runs on...
        var named = false;
        for (h.t.ctx.a11y_items.items) |item| {
            if (item.role == .image and std.mem.eql(u8, item.label, case.label)) named = true;
        }
        try testing.expect(named);
        // ...and so does its tooltip.
        const m = h.t.ctx.node(at).rect;
        h.t.moveTo(m.x + m.w / 2, m.y + m.h / 2);
        h.t.advance(1.2);
        h.t.settle(1);
        try testing.expectEqualStrings(case.label, h.t.tooltipText() orelse return error.NoMarkTooltip);
    }
}

fn snap(h: *Harness, name: []const u8) void {
    const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
    var buf: [2048]u8 = undefined;
    const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
    h.t.screenshot(path) catch {};
}

test "ACP Preview transient status is shown and clears without transcript changes" {
    var h: Harness = undefined;
    try h.init("{\"reset\":[]}", null);
    defer h.deinit();
    snap(&h, "preview-status-before");
    const states = [_]struct { state: []const u8, label: []const u8, name: []const u8 }{
        .{ .state = "waiting", .label = "Recovering agent connection", .name = "preview-recovery-after" },
        .{ .state = "child-permission", .label = "Subagent requested permission", .name = "preview-child-activity-after" },
    };
    for (states) |fixture| {
        const frame = try std.json.Stringify.valueAlloc(testing.allocator, .{.{ .toolId = "harness:acp-preview:synthetic", .output = "", .state = fixture.state }}, .{});
        defer testing.allocator.free(frame);
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        try @import("app_progress.zig").apply(&h.a, "chat-syn", parsed.value);
        h.t.settle(2);
        try testing.expect(h.t.hasText(fixture.label));
        snap(&h, fixture.name);
        const empty = try std.json.parseFromSlice(std.json.Value, testing.allocator, "[]", .{});
        defer empty.deinit();
        try @import("app_progress.zig").apply(&h.a, "chat-syn", empty.value);
        h.t.settle(2);
        try testing.expect(!h.t.hasText(fixture.label));
        try testing.expectEqual(@as(usize, 0), h.a.transcript.entries.items.len);
    }
}

test "ACP Preview communication links open only the associated local child" {
    const fixture =
        \\{"reset":[{"id":"assistant","role":"assistant","status":"complete","parts":[
        \\{"id":"first","kind":"tool","resolved":true,"call":{"kind":"agentCommunication","outgoing":true,"childKey":"acp2-child:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},"subagentRef":"chat-syn--sub--fd5d8f38f7cd3ace"},
        \\{"id":"second","kind":"tool","resolved":true,"call":{"kind":"agentCommunication","outgoing":false,"childKey":"acp2-child:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},"subagentRef":"chat-syn--sub--3b6f1494bd7cb2d8"},
        \\{"id":"collision","kind":"tool","resolved":true,"call":{"kind":"agentCommunication","outgoing":true,"childKey":"acp2-child:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},"subagentRef":"chat-syn--sub--3b6f1494bd7cb2d8"}]}]}
    ;
    var filler: std.ArrayList(u8) = .empty;
    defer filler.deinit(testing.allocator);
    try filler.appendSlice(testing.allocator, "\"id\":\"height\",\"kind\":\"text\",\"text\":\"");
    for (0..80) |_| try filler.appendSlice(testing.allocator, "Synthetic line\\n\\n");
    try filler.appendSlice(testing.allocator, "\"},{\"id\":\"first\"");
    const tall = try std.mem.replaceOwned(u8, testing.allocator, fixture, "\"id\":\"first\"", filler.items);
    defer testing.allocator.free(tall);
    var h: Harness = undefined;
    try h.init(tall, null);
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"WatchDocMessages\":[]}", .{});
    h.a.engine.state = .connected;
    h.a.composer.set("Synthetic draft");
    const attachment = try h.a.gpa.create(@import("app_attachments.zig").Item);
    attachment.* = .{
        .app = &h.a,
        .owner = try h.a.gpa.dupe(u8, "chat-syn"),
        .name = try h.a.gpa.dupe(u8, "fixture.txt"),
        .bytes = try h.a.gpa.dupe(u8, "fixture"),
        .target = null,
        .id = "00000000-0000-0000-0000-000000000001".*,
        .status = .ready,
    };
    try h.a.attachments.items.append(h.a.gpa, attachment);
    h.a.view.stick_end = false;
    const parts = h.a.transcript.entries.items[0].parts.items[1..];
    const api = @import("app_subagents.zig");
    api.open(&h.a, "chat-syn", &parts[2]);
    api.settleFrame(&h.a);
    try testing.expect(h.a.panels.activeTab() == null);
    h.t.settle(2);
    const scroll_key = std.hash.Wyhash.hash(0x5452_414e_5343_5250, "chat-syn");
    try testing.expect((h.t.ctx.scroll_max.get(scroll_key) orelse 0) > 80);
    try h.t.ctx.scroll.put(h.t.ctx.gpa, scroll_key, 80);
    try h.t.ctx.scroll_seen.put(h.t.ctx.gpa, scroll_key, 80);
    try h.t.ctx.scroll_follow.put(h.t.ctx.gpa, scroll_key, false);
    h.t.settle(1);
    const parent_offset = h.t.ctx.scroll.get(scroll_key) orelse 0;
    try testing.expectEqual(@as(f32, 80), parent_offset);
    const parent_follow = h.t.ctx.scroll_follow.get(scroll_key);
    const start = h.a.engine.sent.items.len;
    for (parts[0..2], 0..) |*part, index| {
        api.open(&h.a, "chat-syn", part);
        api.settleFrame(&h.a);
        const child = h.a.panels.activeTab().?.agent.?;
        try testing.expect(child.read_only);
        try testing.expectEqualStrings(part.subagent_ref, child.doc);
        const child_frame = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[{"id":"text","kind":"text","text":"Handoff reviewed."}]}]}
        , .{});
        defer child_frame.deinit();
        try child.transcript.apply(child_frame.value);
        h.t.settle(1);
        if (index == 0) snap(&h, "communication-linked");
        @import("view_host.zig").submitSubagentSteer(&h.a, child, "Must not send");
        @import("app_panels.zig").closeTab(&h.a, h.a.panels.active);
        try testing.expectEqualStrings("chat-syn", h.a.selected.?);
        try testing.expectEqualStrings("Synthetic draft", h.a.composer.text());
        try testing.expect(!h.a.view.stick_end);
        try testing.expectEqual(parent_offset, h.t.ctx.scroll.get(scroll_key) orelse 0);
        try testing.expectEqual(parent_follow, h.t.ctx.scroll_follow.get(scroll_key));
        try testing.expectEqual(@as(usize, 1), h.a.attachments.items.items.len);
        try testing.expect(h.a.attachments.items.items[0] == attachment);
        try testing.expectEqualStrings("fixture", attachment.bytes);
    }
    const frames = h.a.engine.sent.items[start..];
    try testing.expectEqual(@as(usize, 2), frames.len);
    for (frames) |frame| try testing.expect(std.mem.indexOf(u8, frame, "\"method\":\"WatchDocMessages\"") != null);
}

test "ACP Preview child pane displays linked terminal outcomes" {
    const fixture =
        \\{"reset":[{"id":"assistant","role":"assistant","status":"complete","parts":[
        \\{"id":"handoff","kind":"tool","resolved":true,"call":{"kind":"agentCommunication","outgoing":true,"childKey":"acp2-child:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},"subagentRef":"chat-syn--sub--fd5d8f38f7cd3ace","subagentStatus":"__status__"}]}]}
    ;
    const api = @import("app_subagents.zig");
    for ([_][2][]const u8{ .{ "failed", "Failed" }, .{ "cancelled", "Stopped" }, .{ "disconnected", "Ended" } }) |item| {
        const body = try std.mem.replaceOwned(u8, testing.allocator, fixture, "__status__", item[0]);
        defer testing.allocator.free(body);
        var h: Harness = undefined;
        try h.init(body, null);
        defer h.deinit();
        h.a.composer.set("Synthetic parent draft");
        const part = &h.a.transcript.entries.items[0].parts.items[0];
        api.open(&h.a, "chat-syn", part);
        api.settleFrame(&h.a);
        try testing.expect(h.a.panels.activeTab().?.agent.?.read_only);
        h.t.settle(2);
        snap(&h, if (std.mem.eql(u8, item[0], "failed")) "preview-child-failed" else "preview-child-terminal");
        try testing.expect(h.t.hasText(item[1]));
        try testing.expect(!h.t.hasText("Done"));
        @import("app_panels.zig").closeTab(&h.a, h.a.panels.active);
        try testing.expectEqualStrings("Synthetic parent draft", h.a.composer.text());
    }
}

test "ACP Preview read-only child pane keeps the running worker and parent composer separate" {
    var h: Harness = undefined;
    try h.init(live_fixture, live_progress);
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"WatchDocMessages":[],"QueueCommand":{}}
    , .{});
    h.a.engine.state = .connected;
    h.a.composer.set("Synthetic parent draft");
    h.a.view.focus_composer = true;
    const start = h.a.engine.sent.items.len;
    const part = &h.a.transcript.entries.items[1].parts.items[1];
    @import("app_subagents.zig").open(&h.a, "chat-syn", part);
    @import("app_subagents.zig").settleFrame(&h.a);
    const child = h.a.panels.activeTab().?.agent.?;
    try testing.expectEqualStrings("doc-lean-1", child.doc);
    const watch = child.watch orelse return error.MissingChildWatch;
    try testing.expect(h.a.engine.mux.pending.contains(watch));
    try testing.expectEqualStrings("chat-syn", h.a.selected.?);
    try testing.expectEqualStrings("Synthetic parent draft", h.a.composer.text());
    @import("app_panels.zig").closeTab(&h.a, h.a.panels.active);
    try testing.expect(!h.a.panels.host_open);
    try testing.expect(!h.a.engine.mux.pending.contains(watch));
    try testing.expectEqualStrings("chat-syn", h.a.selected.?);
    try testing.expectEqualStrings("Synthetic parent draft", h.a.composer.text());
    // The pane lifecycle may start/stop its observation, never a child run.
    const prior = h.a.engine.sent.items[start..];
    try testing.expectEqual(@as(usize, 1), prior.len);
    try testing.expect(std.mem.indexOf(u8, prior[0], "\"method\":\"WatchDocMessages\"") != null);
    const after_close = h.a.engine.sent.items.len;
    h.a.send();
    const frames = h.a.engine.sent.items[after_close..];
    try testing.expectEqual(@as(usize, 1), frames.len);
    try testing.expect(std.mem.indexOf(u8, frames[0], "\"method\":\"QueueCommand\"") != null);
    try testing.expect(std.mem.indexOf(u8, frames[0], "\"chatId\":\"chat-syn\"") != null);
    try testing.expect(std.mem.indexOf(u8, frames[0], "doc-lean-1") == null);
}

test "809 subagent follow-up routes through parent without consuming composer draft" {
    var h: Harness = undefined;
    try h.init(live_fixture, live_progress);
    defer h.deinit();
    const part = &h.a.transcript.entries.items[1].parts.items[1];
    @import("app_subagents.zig").open(&h.a, "chat-syn", part);
    @import("app_subagents.zig").settleFrame(&h.a);
    const sub = h.a.panels.activeTab().?.agent.?;
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"QueueMessage":{"id":"queued-synthetic"},"SteerQueuedMessageNow":{"sent":true}}
    , .{});
    h.a.engine.state = .connected;
    h.a.composer.set("Keep this draft and its attachments");
    h.a.view.subagent_steer.set("Check the final boundary case");
    @import("view_host.zig").submitSubagentSteer(&h.a, sub, h.a.view.subagent_steer.text());
    try testing.expectEqualStrings("Keep this draft and its attachments", h.a.composer.text());
    try testing.expectEqualStrings("chat-syn", h.a.selected.?);
    try testing.expectEqual(@as(usize, 1), h.a.engine.sent.items.len);
    const sent = try std.json.parseFromSlice(std.json.Value, testing.allocator, h.a.engine.sent.items[0], .{});
    defer sent.deinit();
    try testing.expectEqualStrings("QueueMessage", sent.value.object.get("method").?.string);
    const params = sent.value.object.get("params").?.object;
    try testing.expectEqualStrings("chat-syn", params.get("chatId").?.string);
    try testing.expectEqualStrings("For subagent \"Lean verifier\": Check the final boundary case", params.get("text").?.string);

    // A live steer uses the parent's established queue/promote path, never the child doc.
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"chat-syn","status":"working","updatedAt":1000}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    h.a.device_id = try testing.allocator.dupe(u8, "dev-syn");
    h.a.caps.queue = true;
    h.a.caps.actions = true;
    try testing.expect(@import("app_queue.zig").steerBlocker(&h.a, true, false) == null);
    @import("view_host.zig").submitSubagentSteer(&h.a, sub, "Continue the boundary audit");
    _ = h.a.engine.pump();
    _ = h.a.engine.pump();
    try testing.expectEqual(@as(usize, 3), h.a.engine.sent.items.len);
    const promoted = try std.json.parseFromSlice(std.json.Value, testing.allocator, h.a.engine.sent.items[2], .{});
    defer promoted.deinit();
    try testing.expectEqualStrings("SteerQueuedMessageNow", promoted.value.object.get("method").?.string);
    try testing.expectEqualStrings("chat-syn", promoted.value.object.get("params").?.object.get("chatId").?.string);
    try testing.expectEqualStrings("Keep this draft and its attachments", h.a.composer.text());
}

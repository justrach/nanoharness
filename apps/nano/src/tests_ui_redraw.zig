//! #814: synthetic working rows must not repeatedly parse an unchanged transcript.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const md = @import("markdown.zig");
const highlight = @import("highlight.zig");
const testing = std.testing;

fn fixture(a: *App, t: *ui.Tester) !void {
    @import("theme.zig").registerFonts();
    a.* = .init(testing.allocator, testing.io, 1);
    a.offscreen = true;
    a.dark = true;
    a.view.sidebar_open = false;
    a.settings.set(.transcript_compact_mode, false);
    a.openChat("synthetic", null);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[{"id":"answer","kind":"text","text":"# Synthetic reply\n\nA **complete** answer with `inline code`.\n\n```zig\nconst answer: u32 = 42;\n// Unchanged code\n```"}]}]}
    , .{});
    defer parsed.deinit();
    try a.transcript.apply(parsed.value);
    try t.init(testing.allocator, .init(a, @import("view.zig").view), .{ .width = 900, .height = 700, .dark = true });
    t.settle(1);
}

test "#814 unchanged animation frames avoid markdown and syntax work by at least 5x" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try fixture(&a, &t);
    defer a.deinit();
    defer t.deinit();
    md.test_parse_calls = 0;
    highlight.test_line_calls = 0;
    // Six animation ticks, with no text, palette or width changes.
    for (0..6) |_| t.frame();
    const warm_parses = md.test_parse_calls;
    const warm_lines = highlight.test_line_calls;
    // The old path parses and highlights on every frame. Compare actual
    // work against that path, independent of machine speed and scheduler.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const colors = @import("theme.zig").colors(true);
    for (0..6) |_| {
        _ = md.parse(arena.allocator(), "# Synthetic reply\n\nA **complete** answer.", .{ .code = colors.accent, .code_bg = colors.accent_wash, .link = colors.text, .muted = colors.muted });
        var state: highlight.State = .{};
        _ = highlight.line(arena.allocator(), "const answer: u32 = 42;", "zig", colors.syntax, &state);
    }
    try testing.expect((md.test_parse_calls - warm_parses) >= @max(1, warm_parses) * 5);
    try testing.expect((highlight.test_line_calls - warm_lines) >= @max(1, warm_lines) * 5);
    try testing.expect(t.containsText("Synthetic reply"));
    try testing.expect(t.containsText("const answer: u32 = 42;"));
}

test "#814 visible working indicators schedule at most two whole-window frames per second" {
    @import("theme.zig").registerFonts();
    var state: u8 = 0;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&state, struct {
        fn view(_: *u8, c: *ui.Context) void {
            @import("view_kit.zig").snake(c, @import("theme.zig").colors(true));
        }
    }.view), .{ .width = 900, .height = 700, .dark = true });
    defer t.deinit();
    t.frame();
    const tick = t.ctx.frame_in orelse return error.MissingWorkingTick;
    try testing.expect(tick >= 0.5);
}

test "#814 a different working chat builds at least 5x fewer transcript nodes" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try fixture(&a, &t);
    defer a.deinit();
    defer t.deinit();
    // Measure the intentionally full fixture tree as the reference. The
    // ordinary settled live path now culls too, even before another chat works.
    var history: std.ArrayList(u8) = .empty;
    defer history.deinit(testing.allocator);
    try history.appendSlice(testing.allocator, "{\"reset\":[");
    for (0..600) |i| {
        if (i > 0) try history.appendSlice(testing.allocator, ",");
        try history.print(testing.allocator, "{{\"id\":\"a{d}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{{\"id\":\"p\",\"kind\":\"text\",\"text\":\"## Findings\\n\\nSynthetic paragraph {d} with **bold** words.\\n\\n- First observation.\\n- Another observation with `code`.\"}}]}}", .{ i, i });
    }
    try history.appendSlice(testing.allocator, "]}");
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, history.items, .{});
    defer parsed.deinit();
    try a.transcript.apply(parsed.value);
    t.settle(1);
    const full_nodes = t.ctx.nodes.items.len;
    // Exercise the on-screen culling path with no engine or personal data.
    a.offscreen = false;
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"other-synthetic","status":"working"}]
    , .{});
    defer sessions.deinit();
    try a.sessions.replace(sessions.value);
    t.settle(1);
    try testing.expect(full_nodes >= t.ctx.nodes.items.len * 5);
    try testing.expect(t.containsText("Synthetic paragraph 599"));
}

test "perceived speed: the loader turns smoothly over other drawing and in small steps on its own" {
    const kit = @import("view_kit.zig");
    const SM = @import("ux_rules.zig").SpinnerMotion;
    // Regimes in one run: streaming (60 Hz frames drawn for the text), the
    // ring alone in a focused window (2 Hz, #814), the ring alone in a
    // background window (every 1.5 s), then streaming again.
    var clock: kit.SpinnerClock = .{};
    var time: f64 = 10;
    var frame: u64 = 1;
    var previous = clock.at(time, frame, false);
    const Leg = struct { dt: f64, frames: usize, max_turns: f32 };
    const legs = [_]Leg{
        .{ .dt = 1.0 / 60.0, .frames = 90, .max_turns = 0.02 },
        .{ .dt = 0.5, .frames = 12, .max_turns = 1.0 / 6.0 + 1e-6 },
        .{ .dt = 1.5, .frames = 6, .max_turns = 1.0 / 6.0 + 1e-6 },
        .{ .dt = 1.0 / 120.0, .frames = 60, .max_turns = 0.02 },
    };
    for (legs) |leg| for (0..leg.frames) |_| {
        time += leg.dt;
        frame += 1;
        const phase = clock.at(time, frame, false);
        const moved = @mod(phase - previous + 1, 1);
        // Forward, and less than half a turn: its direction always reads.
        try testing.expect(moved > 0 and moved < 0.5);
        // Never more than one 60° step, whatever the regime or a switch.
        try testing.expect(moved <= leg.max_turns);
        previous = phase;
    };
    // The 60 Hz leg turned smoothly at a turn a second: 90 frames, 1.5 turns.
    // (Checked through the rule both sides run.)
    try testing.expectEqual(@as(u64, 5760), SM.step(16, false));
    try testing.expectEqual(SM.max_step, SM.step(500, false));
    try testing.expectEqual(SM.max_step, SM.step(1500, false));
    // Two loaders in one frame share one advance.
    const same = clock.at(time, frame, false);
    try testing.expectEqual(previous, same);
    // Reduced motion holds the ring where it is.
    time += 0.5;
    frame += 1;
    try testing.expectEqual(previous, clock.at(time, frame, true));
}

/// What the capture driver drew last: the loader's angle in turns.
var captured_phase: f32 = 0;
var capture_streaming: bool = false;

fn ringView(_: *u8, c: *ui.Context) void {
    const kit = @import("view_kit.zig");
    const k = @import("theme.zig").colors(true);
    const box = ui.div(c).column().size(200, 200).center();
    defer box.end();
    captured_phase = kit.spinnerPhase(c);
    @import("view_agent_work.zig").paintSpinner(c, 160, 12, k.accent, k.accent.alpha(0.2));
    // As the ring's callers do (view_agent_work, view_working).
    kit.loaderFrame(c, 1.0 / 30.0);
    // A streaming reply's veil asks for every frame while it fades.
    if (capture_streaming) c.animationFrame();
}

test "perceived speed: spinner frames captured as the run loop would draw them" {
    @import("theme.zig").registerFonts();
    const SM = @import("ux_rules.zig").SpinnerMotion;
    const dir: ?[]const u8 = if (std.c.getenv("NANO_SPINNER_CAPTURE_DIR")) |d| std.mem.span(d) else null;
    const Situation = struct { name: []const u8, streaming: bool, active: bool };
    for ([_]Situation{
        .{ .name = "streaming", .streaming = true, .active = true },
        .{ .name = "idle", .streaming = false, .active = true },
        .{ .name = "background", .streaming = false, .active = false },
    }) |s| {
        capture_streaming = s.streaming;
        var state: u8 = 0;
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&state, ringView), .{ .width = 200, .height = 200, .dark = true });
        defer t.deinit();
        // Tester.frame adds its own dt after each frame; the loop sets the
        // clock itself so each frame lands exactly when the run loop would.
        var now: f64 = 20;
        t.time = now;
        t.ctx.input.window_active = s.active;
        t.frame();
        var previous = captured_phase;
        var log: std.ArrayList(u8) = .empty;
        defer log.deinit(testing.allocator);
        for (0..12) |i| {
            // The run loop: the next frame comes at the display's next beat
            // while something animates, else when the loader asked.
            const wait: f64 = if (t.ctx.animating) 1.0 / 60.0 else (t.ctx.frame_in orelse return error.NoLoaderFrame);
            const expected_wait: f64 = if (s.streaming) 1.0 / 60.0 else if (s.active) 0.5 else 1.5;
            try testing.expectApproxEqAbs(expected_wait, wait, 1e-3);
            now += wait;
            t.time = now;
            t.ctx.input.window_active = s.active;
            t.ctx.changed = true;
            t.frame();
            const moved = @mod(captured_phase - previous + 1, 1);
            // The clock reads whole milliseconds of the frame's time.
            const dt_ms: u64 = @as(u64, @intFromFloat(@round(now * 1000))) - @as(u64, @intFromFloat(@round((now - wait) * 1000)));
            const want: f32 = @as(f32, @floatFromInt(SM.step(dt_ms, false))) / @as(f32, @floatFromInt(SM.turn));
            try testing.expectApproxEqAbs(want, moved, 1e-4);
            previous = captured_phase;
            try log.print(testing.allocator, "{s},{d},{d:.3},{d:.4}\n", .{ s.name, i, wait, captured_phase * 360 });
            if (dir) |d| {
                var buf: [512]u8 = undefined;
                const path = try std.fmt.bufPrint(&buf, "{s}/{s}-{d:0>2}.png", .{ d, s.name, i });
                try t.screenshot(path);
            }
        }
        if (dir) |d| {
            var buf: [512]u8 = undefined;
            const path = try std.fmt.bufPrint(&buf, "{s}/{s}-model.csv", .{ d, s.name });
            try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = log.items });
        }
    }
    capture_streaming = false;
}

const Loader = enum { gradient, mini, label_skeleton, rows_skeleton };

fn spinnerView(comptime which: Loader) fn (*u8, *ui.Context) void {
    return struct {
        fn view(_: *u8, c: *ui.Context) void {
            const kit = @import("view_kit.zig");
            switch (which) {
                .gradient => kit.gradientSpinner(c),
                .mini => kit.miniSpinner(c, ui.Color.hex(0x808080)),
                .label_skeleton => @import("view_composer.zig").skeleton(c),
                .rows_skeleton => @import("view_settings_agents.zig").skeleton(c, @import("theme.zig").colors(true), 3),
            }
        }
    }.view;
}

test "perceived speed: under reduced motion the gradient and mini spinners and skeleton waves hold still and schedule no frames" {
    @import("theme.zig").registerFonts();
    inline for (comptime std.enums.values(Loader)) |which| {
        var state: u8 = 0;
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&state, spinnerView(which)), .{ .width = 300, .height = 200, .dark = true });
        defer t.deinit();
        t.ctx.reduced_motion = true;
        t.ctx.frame_in = null;
        t.frame();
        try testing.expect(t.ctx.frame_in == null);
        // With motion, the same spinner keeps its loader tick.
        t.ctx.reduced_motion = false;
        t.frame();
        try testing.expect(t.ctx.frame_in != null);
    }
}

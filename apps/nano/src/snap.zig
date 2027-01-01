//! `zig build snap -- scene.json out-dir`: the window drawn offscreen from a
//! made-up scene, a PNG per `snap` step, with no window on screen and no
//! engine. Steps press shortcuts, click and type as a person would
//! (nanoui's Tester), and `expect` fails the run when text isn't drawn.
//!
//!     {"width": 1200, "height": 780, "dark": false, "scale": 2,
//!      "darkTheme": "codegraff-dark", "lightTheme": "codegraff-light", // optional; catalog ids
//!      "spaces": [...], "chats": [...], "devices": [...], "sessions": [...],
//!      "open": "chat id", "surface": "frosted", // optional surface treatment
//!      "sessionsBefore": [[...], ...], // earlier session snapshots, in order
//!      "openTabs": ["chat id", ...], "queue": [...], // the open chat's queue
//!      "chatsAfterOpen": [...], // the chats once more, after the opens
//!      "transcriptCompactMode": false,          // optional; default on
//!      "env": {"DO_NOT_TRACK": "1"},            // optional; the app's environment
//!      "workspaceScope": "local", "auth": {...}, "codegraff": {...},
//!      "settings": {"mcpAppTabs": "[...]"},    // optional; text settings as saved
//!      "setupStep": 0, // optional, zero-based setup screen (voice step on supported Macs)
//!      "transcripts": {"chat id": [entry, ...]},  // as a doc reset's
//!      "openGitHub": true, "openGitHubRepository": true, // with "replies"
//!      "steps": [{"press": "cmd+d"}, {"key": "tab"}, {"composer": "hey"}, {"type": "x"},
//!                {"click": "visible text"}, {"clickAt": [x, y]},
//!                {"selectText": "One exact line"}, // drag across a transcript line
//!                {"inspectPick": {"selector": "#save"}}, // after Inspect, in place of WebKit
//!                {"clickPicture": [min_w, min_h]}, // the last raster picture at least that big
//!                {"openURL": "harness://open/folder?path=%2F…"},
//!                {"splitWith": "chat id"}, {"focusPane": 0}, {"fullScreen": true},
//!                {"openGitHubLink": "https://github.com/o/r/issues/1"},
//!                {"hover": [x, y]}, {"hover": "visible text"},
//!                {"drag": [x1, y1, x2, y2]},
//!                {"resize": [w, h]}, {"wait": 0.5},
//!                {"transcriptFrame": {"upsert": [...]}} (live delta in the open chat),
//!                {"expect": "text"}, {"expectNot": "text"},
//!                {"expectExact": "text"}, {"expectNotExact": "text"},
//!                {"snap": "name"}],
//!      "record": false} // true: no settling between steps, to film motion
//!                       // with {"wait": 0.033}, {"snap": ...} pairs, and
//!                       // {"dt": 0.004} for a shorter frame (slow motion)
//!
//! `expect` and `expectNot` match any drawn text containing the words;
//! `expectExact` and `expectNotExact` only a drawn text that is exactly
//! them (a "Signed in" chip, not "Signed in as ada@example.test").
//!
//! Without a `snap` step it saves the last frame as `final.png`.
//!
//! A scene with a `name` is the GPUI renderer's instead
//! (crates/ui/examples/ui-scenes.rs): the same state set up as it sets it
//! up, the same steps (`{"do": "click", "x", "y"}`, `hover`, `key` with
//! `keys`, `type` with `text`, `scroll` with `dy`, `wait` with `ms`; and,
//! nano's alone, `drag` from x, y to `x2`, `y2`), and
//! the same files, `<name>.png` then `<name>-NN.png` after each step, so
//! apps/nano/parity/check.py can set the two side by side.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const json = std.json;

pub fn main(init: std.process.Init) !void {
    theme.registerFonts();
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) {
        std.debug.print("usage: harness-nano-snap scene.json out-dir\n", .{});
        return error.Usage;
    }
    const text = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], gpa, .limited(64 << 20));
    defer gpa.free(text);
    const parsed = try json.parseFromSlice(json.Value, gpa, text, .{});
    defer parsed.deinit();
    const scene = parsed.value.object;
    const out = args[2];
    try std.Io.Dir.cwd().createDirPath(init.io, out);
    if (str(scene, "name")) |name| return parity(init, scene, name, out);

    // `"env": {"DO_NOT_TRACK": "1"}`: the only environment the app sees, so a
    // scene never depends on the shell that ran it. Without it, none.
    var scene_env = std.process.Environ.Map.init(gpa);
    defer scene_env.deinit();
    var a: App = .init(gpa, init.io, 1);
    defer a.deinit();
    if (scene.get("env")) |v| if (v == .object) {
        var it = v.object.iterator();
        while (it.next()) |e| if (e.value_ptr.* == .string) try scene_env.put(e.key_ptr.*, e.value_ptr.string);
        a.env = &scene_env;
    };
    a.new_harness = try gpa.dupe(u8, str(scene, "harness") orelse "graff");
    const dark = flag(scene, "dark");
    a.dark = dark;
    a.offscreen = true;
    if (str(scene, "surface")) |s| a.settings.setText("surface", s);
    // Text settings as a previous run saved them (the app tabs a restart
    // brings back, say).
    if (scene.get("settings")) |v| if (v == .object) {
        var sit = v.object.iterator();
        while (sit.next()) |e| if (e.value_ptr.* == .string) a.settings.setText(e.key_ptr.*, e.value_ptr.string);
    };
    // Earlier session snapshots, as the engine's watch would have sent them
    // before the scene's own: the history a row's state is read from.
    if (scene.get("sessionsBefore")) |v| if (v == .array) for (v.array.items) |snapshot| try a.sessions.replace(snapshot);
    inline for (.{ .{ "spaces", &a.spaces }, .{ "chats", &a.chats }, .{ "devices", &a.devices }, .{ "sessions", &a.sessions } }) |l| {
        if (scene.get(l[0])) |v| try l[1].replace(v);
    }
    @import("workspace.zig").sortChats(a.chats.items);
    // Optional synthetic RPC replies, as in parity scenes. Never connect a
    // fixture to the user's engine just to exercise project setup.
    if (scene.get("replies")) |v| {
        a.engine.scene = try json.parseFromSlice(json.Value, gpa, try json.Stringify.valueAlloc(init.arena.allocator(), v, .{}), .{});
        a.engine.state = .connected;
        a.device_id = try gpa.dupe(u8, first(scene, "spaces", "deviceId") orelse first(scene, "devices", "id") orelse "local");
    }
    // The account badge's: "workspaceScope", "auth" (an AuthStatus item),
    // "codegraff" (a CodegraffAuthStatus reply).
    const acct = @import("app_account.zig");
    a.account.scope = acct.readScope(scene);
    if (scene.get("auth")) |v| a.account.user = try acct.readUser(gpa, v);
    if (scene.get("codegraff")) |v| a.account.codegraff = try acct.readCodegraff(gpa, v);
    try applySceneExtras(&a, init.arena.allocator(), scene);
    if (str(scene, "selectedSpace") orelse first(scene, "spaces", "id")) |sp| {
        if (a.space == null) a.space = try gpa.dupe(u8, sp);
    }
    if (scene.get("openTabs")) |v| if (v == .array) for (v.array.items) |id| if (id == .string) a.openChatInTab(id.string);
    if (str(scene, "open")) |id| {
        if (scene.get("openTabs") != null) a.openChatInTab(id) else a.openChat(id, null);
        if (scene.get("queue")) |v| try a.queue.replace(v);
        // The chats again, as the engine's watch sends them after the opens:
        // tabs restored at launch hold chats not seen since.
        if (scene.get("chatsAfterOpen")) |v| {
            try a.chats.replace(v);
            @import("workspace.zig").sortChats(a.chats.items);
        }
        if (scene.get("toolProgress")) |v| try @import("app_progress.zig").apply(&a, id, v);
    }
    applyPostOpenExtras(&a, scene);
    if (str(scene, "openSettings")) |sec_key| {
        if (@import("settings.zig").Section.fromKey(sec_key)) |sec| a.settings.setSection(sec);
        @import("view_settings.zig").open(&a);
    } else if (flag(scene, "openSettings")) {
        @import("view_settings.zig").open(&a);
    }
    // Bots: a `BotsState` reply as "bots", the clock its times are read
    // against as "botsNow" (ms), and the page shown: "inbox", "new" or a
    // bot's name. "botsDetail" is what `BotDetail` would answer for its
    // "bot": that bot's memory and log.
    if (scene.get("bots")) |v| {
        const bots = @import("bots.zig");
        if (scene.get("botsNow")) |n| if (n == .integer) {
            a.bots.clock_ms = n.integer;
        };
        a.bots.launch_seen = true;
        try bots.apply(&a, v);
        if (scene.get("botsDetail")) |d| if (d == .object) {
            if (str(d.object, "bot")) |name| try a.bots.detail_of.appendSlice(gpa, name);
            if (d.object.get("memory")) |m| if (m == .string) try a.bots.memory.appendSlice(gpa, m.string);
            if (d.object.get("log")) |l| if (l == .string) try a.bots.log.appendSlice(gpa, l.string);
        };
        if (str(scene, "botsPage")) |p| {
            if (std.mem.eql(u8, p, "inbox")) a.bots.page = .inbox else if (std.mem.eql(u8, p, "new")) {
                a.bots.page = .new;
                a.bots.new_primary = false;
            } else {
                try a.bots.focus.appendSlice(gpa, p);
                a.bots.page = .bot;
            }
        }
    }

    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&a, @import("view.zig").view), .{
        .width = num(scene, "width") orelse 1200,
        .height = num(scene, "height") orelse 780,
        .scale = num(scene, "scale") orelse 2,
        .dark = dark,
        .theme = theme.ui(dark),
    });
    defer t.deinit();
    const transcripts = if (scene.get("transcripts")) |v| (if (v == .object) v.object else null) else null;
    const context_usage = scene.get("contextUsage");
    settle(&t, &a, transcripts, context_usage, init.arena.allocator());

    var snaps: usize = 0;
    const record = flag(scene, "record");
    const steps = if (scene.get("steps")) |v| (if (v == .array) v.array.items else &.{}) else &.{};
    for (steps, 1..) |step, n| {
        if (step != .object) continue;
        const o = step.object;
        if (str(o, "press")) |combo| {
            const s = parseShortcut(combo) orelse return fail(n, "no such shortcut: {s}", .{combo});
            _ = t.shortcut(s);
        } else if (str(o, "key")) |name| {
            // A plain key as text editing sees it ("tab" moves the focus).
            const Key = std.meta.Child(@TypeOf(t.ctx.input.key));
            const k = std.meta.stringToEnum(Key, name) orelse return fail(n, "no such key: {s}", .{name});
            t.key(k);
        } else if (str(o, "openURL")) |url| {
            // A link as the OS delivers it to a running app (`codegraff
            // FOLDER`, a conversation link). The scene's chats are its whole
            // list, so links waiting for the sidebar settle at once.
            a.chats_synced = true;
            a.external_navigation.openURL(&a, url);
        } else if (str(o, "composer")) |s| {
            a.composer.set(s);
        } else if (str(o, "type")) |s| {
            t.typeText(s);
        } else if (str(o, "click")) |s| {
            t.clickText(s) catch return fail(n, "no text to click: {s}", .{s});
        } else if (o.get("inspectPick")) |pick| {
            const b = @import("app_browser.zig").activeWebPreview(&a) orelse return error.MissingWebPreview;
            if (!b.inspecting) return error.InspectorNotActive;
            @import("dom_inspector.zig").onPicked(&a, b, try json.Stringify.valueAlloc(init.arena.allocator(), pick, .{}));
        } else if (workspaceStep(&t, &a, o) catch return fail(n, "step failed: {s}", .{"workspace step"})) {} else if (point(o, "clickAt")) |p| {
            t.click(p[0], p[1]);
        } else if (point(o, "clickPicture")) |p| {
            // The last raster picture drawn at least p[0] × p[1] (not an
            // SVG icon): a picture in the transcript, wherever layout put it.
            var at: ?ui.Rect = null;
            for (t.ctx.nodes.items) |node| switch (node.content) {
                .image => |img| if (!img.snap and img.source == .encoded and !std.mem.startsWith(u8, img.source.encoded, "<svg") and node.rect.w >= p[0] and node.rect.h >= p[1]) {
                    at = node.rect;
                },
                else => {},
            };
            const r = at orelse return fail(n, "no picture at least {d} x {d}", .{ p[0], p[1] });
            t.click(r.x + r.w / 2, r.y + r.h / 2);
        } else if (str(o, "hover")) |s| {
            t.hoverText(s) catch return fail(n, "no text to hover: {s}", .{s});
        } else if (point(o, "hover")) |p| {
            t.moveTo(p[0], p[1]);
        } else if (o.get("scroll")) |v| {
            const p = floats(v, 3) orelse return fail(n, "scroll takes [x, y, dy]", .{});
            t.scroll(p[0], p[1], p[2]);
        } else if (o.get("drag")) |v| {
            const p = floats(v, 4) orelse return fail(n, "drag takes [x1, y1, x2, y2]", .{});
            t.drag(p[0], p[1], p[2], p[3]);
        } else if (o.get("transcriptFrame")) |frame| {
            try a.transcript.applyLive(frame, t.time);
            t.frame();
        } else if (point(o, "resize")) |p| {
            t.resize(p[0], p[1]);
        } else if (num(o, "wait")) |s| {
            t.advance(s);
        } else if (num(o, "dt")) |s| {
            // The simulated frame's length: 1/240 filmed and played at 60
            // fps is a 4x slow motion.
            t.dt = s;
        } else if (expectation(&t, o)) |e| {
            if (!e.met) return if (e.drawn) fail(n, "drawn, and shouldn't be: {s}", .{e.text}) else fail(n, "not drawn: {s}", .{e.text});
        } else if (str(o, "snap")) |name| {
            snaps += 1;
            try save(&t, out, snaps, name);
            continue;
        }
        // "record": true films motion: a step takes its own frames and no
        // more, so `{"wait": 0.033}, {"snap": "f"}` pairs catch a tween
        // mid-way instead of after it settles.
        if (record) {
            // Chats opened by the step get their transcripts, as the engine
            // would answer, without settling anything else.
            fill(&t, &a, transcripts, context_usage, init.arena.allocator(), true);
            continue;
        }
        settle(&t, &a, transcripts, context_usage, init.arena.allocator());
    }
    if (snaps == 0) try save(&t, out, 0, "final");
}

/// A GPUI renderer's scene, drawn as that renderer draws it.
fn parity(init: std.process.Init, scene: json.ObjectMap, name: []const u8, out: []const u8) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    var a: App = .init(gpa, init.io, 1);
    defer a.deinit();
    a.updates.desktop_update = false;
    a.new_harness = try gpa.dupe(u8, str(scene, "harness") orelse "graff");
    // A data folder of its own, empty, as the renderer's temporary one: what
    // a scene saves (a theme it imports) goes there, never in ~/.harness.
    const data = try std.fs.path.join(arena, &.{ out, try std.fmt.allocPrint(arena, "data-{s}", .{name}) });
    std.Io.Dir.cwd().deleteTree(init.io, data) catch {};
    try std.Io.Dir.cwd().createDirPath(init.io, data);
    a.settings.path = try std.fs.path.join(gpa, &.{ data, "ui-settings.json" });
    // No file yet: a first run's settings, as the renderer's
    // `settings::init` reads them (`UiSettings::load` → `first_run`).
    a.settings.load();
    @import("themes.zig").loadLibrary(init.io, data);
    a.env = init.environ_map;
    // Match the scene's synthetic device, not the host's installed Codex or
    // the completion time of an asynchronous availability probe.
    a.dictation.probed.store(if (flag(scene, "dictationAvailable")) 1 else 2, .release);
    const dark = !std.mem.eql(u8, str(scene, "appearance") orelse "dark", "light");
    a.dark = dark;
    // As the renderer sets it: the scene's appearance is the chosen one.
    a.settings.setText("appearance", if (dark) "dark" else "light");
    a.offscreen = true;
    if (str(scene, "surface")) |s| a.settings.setText("surface", s);
    inline for (.{ .{ "spaces", &a.spaces }, .{ "chats", &a.chats }, .{ "sessions", &a.sessions } }) |l| {
        if (scene.get(l[0])) |v| try l[1].replace(v);
    }
    @import("workspace.zig").sortChats(a.chats.items);
    // As the GPUI renderer has it: connected, a local workspace, and this
    // device "Studio", the first chat's (or space's).
    a.engine.state = .connected;
    a.account.scope = .local;
    const device = first(scene, "chats", "deviceId") orelse first(scene, "spaces", "deviceId") orelse "local";
    a.device_id = try gpa.dupe(u8, device);
    const devices = try json.parseFromSliceLeaky(json.Value, arena, try std.fmt.allocPrint(arena, "[{{\"id\":\"{s}\",\"name\":\"Studio\",\"platform\":\"macos\",\"lastSeenAt\":null}}]", .{device}), .{});
    try a.devices.replace(devices);
    // More devices, after this one.
    if (scene.get("devices")) |v| if (v == .array and v.array.items.len > 0) {
        var all = devices.array;
        try all.appendSlice(v.array.items);
        try a.devices.replace(.{ .array = all });
    };
    // The engine's replies, by method, as the GPUI renderer's fake engine
    // answers them.
    if (scene.get("replies")) |v| {
        a.engine.scene = try json.parseFromSlice(json.Value, gpa, try json.Stringify.valueAlloc(arena, v, .{}), .{});
        // What the composer asks a live engine for, as the GPUI app's does.
        a.loadAgents();
    }
    // Settings › Accounts' replies in place of the engine's, as the GPUI
    // renderer's `SCENE_ACCOUNTS`.
    const accounts_page = @import("view_settings_accounts.zig");
    if (scene.get("accounts")) |v| accounts_page.scene_accounts = try json.Stringify.valueAlloc(gpa, v, .{});
    // The scene's cloud sandboxes reach the shell too (the running strip),
    // not just Settings › Accounts, as GPUI's renderer applies them at boot.
    if (scene.get("accounts")) |v| if (v == .object) if (v.object.get("codegraffSandboxes")) |sb| {
        @import("app_sandboxes.zig").apply(&a, sb);
    };
    defer if (accounts_page.scene_accounts) |text| {
        gpa.free(text);
        accounts_page.scene_accounts = null;
    };
    if (str(scene, "selectedSpace") orelse first(scene, "spaces", "id")) |sp| a.space = try gpa.dupe(u8, sp);
    try applySceneExtras(&a, arena, scene);
    if (str(scene, "selectedChat")) |id| {
        a.openChat(id, null);
        if (scene.get("toolProgress")) |v| try @import("app_progress.zig").apply(&a, id, v);
        if (scene.get("transcript")) |v| {
            var frame = (reset(arena, v) orelse return error.OutOfMemory);
            // The chat's context meter rides its transcript frame.
            if (scene.get("contextUsage")) |u| try frame.object.put(arena, "contextUsage", u);
            a.transcript.apply(frame) catch {};
        }
    }
    applyPostOpenExtras(&a, scene);
    if (str(scene, "openSettings")) |sec_key| {
        if (@import("settings.zig").Section.fromKey(sec_key)) |sec| a.settings.setSection(sec);
        @import("view_settings.zig").open(&a);
    } else if (flag(scene, "openSettings")) {
        @import("view_settings.zig").open(&a);
    }

    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&a, @import("view.zig").view), .{
        .width = num(scene, "width") orelse 1200,
        .height = num(scene, "height") orelse 780,
        .scale = 2,
        .dark = dark,
        .theme = theme.ui(dark),
    });
    defer t.deinit();
    // How long the GPUI renderer's run of this scene really took to reach
    // each frame (its steps.json, from NANO_GPUI_STEPS): the same moments
    // drawn here, where time is simulated.
    const timing = loadTiming(init, arena);
    settleScene(&t, &a);
    if (timing.initial) |ms| catchUp(&t, 0, ms);
    var buf: [4096]u8 = undefined;
    try shot(&t, try std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ out, name }));
    const steps = if (scene.get("steps")) |v| (if (v == .array) v.array.items else &.{}) else &.{};
    for (steps, 1..) |step, n| {
        if (step != .object) continue;
        const o = step.object;
        const started = t.time;
        const do = str(o, "do") orelse "";
        const x = num(o, "x") orelse 0;
        const y = num(o, "y") orelse 0;
        if (std.mem.eql(u8, do, "click")) {
            t.click(x, y);
        } else if (std.mem.eql(u8, do, "hover")) {
            t.moveTo(x, y);
        } else if (std.mem.eql(u8, do, "key")) {
            const keys = str(o, "keys") orelse "";
            _ = t.shortcut(parseShortcut(keys) orelse return fail(n, "no such shortcut: {s}", .{keys}));
        } else if (std.mem.eql(u8, do, "type")) {
            // A key at a time, as the input system hands them over.
            const s = str(o, "text") orelse "";
            var i: usize = 0;
            while (i < s.len) {
                const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
                t.textOps(&.{.{ .insert = s[i..@min(s.len, i + len)] }});
                i += len;
            }
        } else if (std.mem.eql(u8, do, "drag")) {
            // Pressed at x, y, carried to x2, y2 a frame at a time, let go.
            const x2 = num(o, "x2") orelse x;
            const y2 = num(o, "y2") orelse y;
            t.moveTo(x, y);
            t.ctx.pointerDown();
            t.frame();
            for (1..9) |i| {
                const f: f32 = @as(f32, @floatFromInt(i)) / 8;
                t.ctx.input.mouse = .{ .x = x + (x2 - x) * f, .y = y + (y2 - y) * f };
                t.frame();
            }
            t.ctx.pointerUp();
            t.frame();
        } else if (std.mem.eql(u8, do, "scroll")) {
            t.scroll(x, y, num(o, "dy") orelse 0);
        } else if (std.mem.eql(u8, do, "wait")) {
            t.advance((num(o, "ms") orelse 0) / 1000);
        } else return fail(n, "no such step: {s}", .{do});
        settleScene(&t, &a);
        if (n - 1 < timing.steps.len) {
            catchUp(&t, started, timing.steps[n - 1]);
        } else if (!std.mem.eql(u8, do, "wait")) {
            // Without its timings, the GPUI renderer's step as it mostly
            // runs: 20 frames 15 ms apart and their drawing.
            t.advance(0.36);
        }
        try shot(&t, try std.fmt.bufPrint(&buf, "{s}/{s}-{d:0>2}.png", .{ out, name, n }));
    }
}

/// Settled, with the scene's answers to the calls drawing made delivered
/// (and theirs), as the GPUI renderer runs until parked.
fn settleScene(t: *ui.Tester, a: *App) void {
    t.settle(1);
    var rounds: usize = 0;
    while (a.engine.queued.items.len > 0 and rounds < 16) : (rounds += 1) t.settle(1);
}

const Timing = struct { initial: ?f64 = null, steps: []const f64 = &.{} };

/// The GPUI renderer's steps.json: `initial_ms`, and each step's
/// `elapsed_ms`.
fn loadTiming(init: std.process.Init, arena: std.mem.Allocator) Timing {
    const path = init.environ_map.get("NANO_GPUI_STEPS") orelse return .{};
    const text = std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(1 << 20)) catch return .{};
    const v = json.parseFromSliceLeaky(json.Value, arena, text, .{}) catch return .{};
    if (v != .object) return .{};
    var out: Timing = .{ .initial = if (v.object.get("initial_ms")) |i| number(i) else null };
    if (v.object.get("steps")) |list| if (list == .array) {
        const times = arena.alloc(f64, list.array.items.len) catch return out;
        for (list.array.items, times) |e, *ms| ms.* = if (e == .object) (if (e.object.get("elapsed_ms")) |x| number(x) orelse 0 else 0) else 0;
        out.steps = times;
    };
    return out;
}

fn number(v: json.Value) ?f64 {
    return switch (v) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        else => null,
    };
}

/// Simulated time on to `ms` after `since`, if it isn't there yet.
fn catchUp(t: *ui.Tester, since: f64, ms: f64) void {
    const left = ms / 1000 - (t.time - since);
    if (left > 0) t.advance(@floatCast(left));
}

fn shot(t: *ui.Tester, path: []const u8) !void {
    try t.screenshot(path);
    std.debug.print("{s}\n", .{path});
}

/// `key` of the first item of the array `list`.
fn first(o: json.ObjectMap, list: []const u8, key: []const u8) ?[]const u8 {
    const v = o.get(list) orelse return null;
    if (v != .array or v.array.items.len == 0 or v.array.items[0] != .object) return null;
    return str(v.array.items[0].object, key);
}

fn copyFixed(dst: []u8, len_slot: *usize, src: []const u8) void {
    const n = @min(src.len, dst.len);
    @memcpy(dst[0..n], src[0..n]);
    len_slot.* = n;
}

fn applySceneExtras(a: *App, arena: std.mem.Allocator, scene: json.ObjectMap) !void {
    if (scene.get("localDictation")) |v| if (v == .object) localDictation(a, v.object);
    if (str(scene, "uiMode")) |m| {
        if (std.mem.eql(u8, m, "zen")) a.settings.applyUiMode(.zen) else if (std.mem.eql(u8, m, "developer")) a.settings.applyUiMode(.developer) else if (std.mem.eql(u8, m, "design")) a.settings.applyUiMode(.design);
    }
    if (str(scene, "darkTheme")) |id| a.settings.setTheme(true, id);
    if (str(scene, "lightTheme")) |id| a.settings.setTheme(false, id);
    // Snap-only re-hue: paint a candidate over the selected id without
    // adding a picker row. `themeOverride` is a key in themeOverrideFile.
    if (str(scene, "themeOverride")) |key| {
        const file = str(scene, "themeOverrideFile") orelse "scenes/brand-rehue-candidates.json";
        const text = try std.Io.Dir.cwd().readFileAlloc(a.io, file, arena, .limited(4 << 20));
        const parsed = try json.parseFromSlice(json.Value, arena, text, .{});
        const v = parsed.value.object.get(key) orelse return error.UnknownThemeOverride;
        if (v != .object) return error.UnknownThemeOverride;
        @import("themes.zig").setSnapOverlay(a.settings.themeId(true), v.object);
    }
    // "transcriptCompactMode": false draws the transcript expanded.
    if (scene.get("transcriptCompactMode")) |v| if (v == .bool) a.settings.set(.transcript_compact_mode, v.bool);
    if (str(scene, "uiFontFamily")) |f| {
        a.settings.setUiFontFamily(@import("settings.zig").UiFontFamily.fromKey(f));
    }
    if (str(scene, "motionScheme")) |ms| {
        a.settings.setMotionScheme(@import("settings.zig").MotionScheme.fromKey(ms));
    }
    if (scene.get("harnesses")) |v| try a.harnesses.replace(v);
    if (scene.get("models")) |v| {
        a.gpa.free(a.models_for);
        a.models_for = try a.gpa.dupe(u8, a.new_harness);
        try a.models.replace(v);
    }
    if (str(scene, "model")) |m| a.setModel(m);
    if (scene.get("agentAccounts")) |v| @import("view_settings_accounts.zig").setSnapshot(a, v);
    if (scene.get("agentUpdates")) |v| {
        if (a.device_id == null) {
            const dev_id = first(scene, "spaces", "deviceId") orelse first(scene, "devices", "id") orelse "local";
            a.device_id = try a.gpa.dupe(u8, dev_id);
        }
        const json_text = try json.Stringify.valueAlloc(arena, v, .{});
        try @import("agent_updates.zig").setTestStatuses(a, a.device_id orelse "local", true, json_text);
    }
    if (scene.get("updates")) |v| if (v == .object) {
        const u = v.object;
        if (u.get("desktopUpdate")) |b| if (b == .bool) {
            a.updates.desktop_update = b.bool;
        };
        if (u.get("appCanInstall")) |b| if (b == .bool) {
            a.updates.app_can_install = b.bool;
        };
        if (u.get("appDownloading")) |b| if (b == .bool) {
            a.updates.app_downloading = b.bool;
        };
        if (str(u, "appLatest")) |ver| {
            copyFixed(&a.release.latest, &a.release.latest_len, ver);
            a.release.succeeded = true;
            if (u.get("appReady")) |b| if (b == .bool and b.bool) {
                a.updates.setAppInstalled(ver);
            };
        }
        if (str(u, "graffKind")) |gk| {
            if (std.mem.eql(u8, gk, "none")) a.updates.graff_kind = .none else if (std.mem.eql(u8, gk, "updating")) a.updates.graff_kind = .updating else if (std.mem.eql(u8, gk, "updated")) a.updates.graff_kind = .updated else if (std.mem.eql(u8, gk, "available")) a.updates.graff_kind = .available;
        }
        if (str(u, "graffFrom")) |from| copyFixed(&a.updates.graff_from, &a.updates.graff_from_len, from);
        if (str(u, "graffTo")) |to| copyFixed(&a.updates.graff_to, &a.updates.graff_to_len, to);
    };
    if (flag(scene, "openUpdatesPopover")) a.view.updates_popover = true;
    if (flag(scene, "openCompactPicker")) a.togglePickerCompact();
    if (flag(scene, "openModelPicker")) a.togglePicker();
    if (flag(scene, "openAccountUsagePopover")) a.view.account_usage.open = true;
    if (flag(scene, "codingPlanUi")) a.view.coding_plan.ui = true;
    if (scene.get("codingPlanNowMs")) |v| {
        a.view.coding_plan.now_ms = switch (v) {
            .integer => |n| n,
            .float => |n| @intFromFloat(@round(n)),
            else => a.view.coding_plan.now_ms,
        };
    }
    if (scene.get("codingPlan")) |v| @import("coding_plan.zig").apply(a, v);
    if (flag(scene, "codingPlanWaitlist")) a.view.coding_plan.summary.waitlist = true;
    if (scene.get("setupStep")) |v| if (v == .integer and v.integer >= 0) {
        @import("view_setup.zig").open(a, @intCast(v.integer));
    };
    if (scene.get("setupExtrasOn")) |v| if (v == .array) if (a.view.setup) |*s| {
        for (0..@min(2, v.array.items.len)) |idx| if (v.array.items[idx] == .bool) {
            s.extras_on[idx] = v.array.items[idx].bool;
            s.extras_was[idx] = s.extras_on[idx];
        };
    };
    if (str(scene, "setupInstalling")) |id| if (a.view.setup) |*s| {
        if (std.mem.eql(u8, id, "claude-code")) s.installing = 0 else if (std.mem.eql(u8, id, "codex")) s.installing = 1;
    };
    if (scene.get("setupCopied")) |v| if (v == .integer and v.integer >= 0) if (a.view.setup) |*s| {
        s.copied = @intCast(v.integer);
        s.copied_until = 9999.0;
    };
}

/// `"localDictation": {"enabled": true, "installed": false, "phase":
/// "downloading", "partBytes": 365678784, "session": "listening",
/// "modelState": "ready", "refusal": "…", "detail": "…"}`: on-device
/// dictation's state as the card and the composer read it, with no model,
/// download or microphone behind it. A field left out keeps its default.
fn localDictation(a: *App, o: json.ObjectMap) void {
    const dictate = @import("app_dictation.zig");
    const local = @import("dictation_local.zig");
    const l = &a.dictation.local;
    if (str(o, "provider")) |raw| {
        if (local.Provider.fromKey(raw)) |p| {
            a.settings.setDictationProvider(p.key());
            dictate.setProvider(a, p);
        }
    } else if (o.get("enabled")) |v| if (v == .bool) {
        dictate.setProvider(a, if (v.bool) local.resolveProvider(true, null, true) else .codex);
    };
    if (o.get("installed")) |v| if (v == .bool) {
        l.installed = v.bool;
    };
    if (str(o, "phase")) |p| if (std.meta.stringToEnum(@import("dictation_download.zig").Phase, p)) |phase| {
        l.phase = phase;
    };
    if (o.get("partBytes")) |v| if (v == .integer and v.integer >= 0) {
        l.part_bytes = @intCast(v.integer);
    };
    if (str(o, "session")) |s| if (std.meta.stringToEnum(dictate.Session, s)) |session| {
        l.session = session;
    };
    if (str(o, "modelState")) |s| if (std.meta.stringToEnum(dictate.ModelState, s)) |state| {
        l.model_state = state;
    };
    if (flag(o, "heardNothing")) l.nothing_until = std.math.floatMax(f64);
    if (str(o, "refusal")) |t| dictate.setCardFailure(a, t);
    if (str(o, "detail")) |t| dictate.setFailureDetail(a, t);
}

fn applyPostOpenExtras(a: *App, scene: json.ObjectMap) void {
    if (str(scene, "splitChat")) |sid| {
        a.splitPane(.horizontal);
        a.openChat(sid, null);
        a.focusPane(0);
    }
    // The open chat's GitHub pane; its pages come from the scene's
    // "replies" (`BrowseCheckoutGitHub`, a `$seq` of made-up pages), and
    // "openGitHubRepository" goes straight to the repository list.
    if (flag(scene, "openGitHub")) {
        @import("app_git.zig").open(a, .github);
        // Scene rows arrive directly instead of through the normal WatchChats handler.
        if (scene.get("replies")) |replies| {
            if (replies == .object and replies.object.contains("WatchCheckoutChangeRequest"))
                @import("app_change_requests.zig").reconcile(a);
        }
        if (flag(scene, "openGitHubRepository")) @import("app_github_repository.zig").show(a);
    }
    if (str(scene, "openBrowserUrl")) |url| {
        @import("app_browser.zig").openLink(a, a.selected orelse "default", url);
        if (str(scene, "designPreviewPath")) |path| {
            if (a.panels.pending_browser) |b| {
                b.design_path = a.gpa.dupe(u8, path) catch return;
                b.title.set(std.fs.path.basename(path));
            }
        }
    }
    if (str(scene, "browseState")) |bs| {
        const bc = a.ensureBrowseClient();
        if (std.mem.eql(u8, bs, "needs_browse_install")) {
            bc.state = .needs_browse_install;
        } else if (std.mem.eql(u8, bs, "waiting_browse_launch")) {
            bc.state = .waiting_browse_launch;
        } else if (std.mem.eql(u8, bs, "pairing_pending")) {
            bc.state = .pairing_pending;
            bc.pair.code_display = "482 917".*;
        } else if (std.mem.eql(u8, bs, "discovered")) {
            bc.state = .discovered;
        }
    }
    if (scene.get("attachments")) |v| {
        if (v == .array) {
            for (v.array.items) |it| {
                if (it != .object) continue;
                const name = str(it.object, "name") orelse continue;
                const text = str(it.object, "text") orelse "synthetic attachment";
                @import("app_attachments.zig").stage(a, name, text) catch {};
            }
            if (a.attachments.items.items.len > 0) {
                a.attachments.items.items[a.attachments.items.items.len - 1].status = .ready;
            }
            a.clearNotice();
        }
    }
    if (flag(scene, "undoToast")) {
        const cid = str(scene, "open") orelse a.selected orelse "a";
        a.optimistic.setUndo(a.gpa, cid, "Session archived", true, 9999);
    }
    if (flag(scene, "openPalette")) {
        @import("view_palette.zig").toggle(a, .preserve_tabs);
        if (str(scene, "paletteQuery")) |q| a.view.palette.query.set(q);
    }
    if (str(scene, "sidebarSearch")) |q| {
        @import("view_sidebar_search.zig").toggle(a);
        a.view.search.query.set(q);
    }
}

/// Runs frames until the view is still, giving every chat on screen (the
/// open one, its split's other panes) its transcript from the scene.
fn settle(t: *ui.Tester, a: *App, transcripts: ?json.ObjectMap, context_usage: ?json.Value, arena: std.mem.Allocator) void {
    t.settle(1);
    fill(t, a, transcripts, context_usage, arena, false);
}

/// The steps that drive a workspace as the engine and the person would,
/// for walkthroughs; true when `o` was one.
/// - `{"clickPrefix": "+"}`: the first text drawn starting with it (a "+N"
///   chip whose count the scene doesn't know).
/// - `{"sessionsNow": [...]}`: the engine's session watch mid-scene (a run
///   finishes, a question arrives).
/// - `{"newTabChat": "id"}`: a new top-level tab holding that chat.
/// - `{"paneTab": "id"}`: a new tab in the focused pane, holding that chat.
/// - `{"mcpAppMessage": "<JSON-RPC>"}`: what the newest open MCP app's frame
///   posts through its shell (a `tools/call`, say); offscreen has no WebKit.
/// - `{"mcpAppPermission": "camera"}`: the newest app's frame asks for a
///   permission (`camera`, `microphone`, `geolocation`, `clipboardWrite`).
/// - `{"mcpAppProbe": {"text": "#000000", "backgroundOpaque": false}}`: what
///   a look at the newest app's pixels found (offscreen has none to look at).
/// - `{"mcpAppCovered": true}`: a menu or tooltip covers the newest app.
/// - `{"restoreAppTabs": true}`: the app tabs the `settings` saved come back
///   as at launch, and the person shows the first one.
fn workspaceStep(t: *ui.Tester, a: *App, o: json.ObjectMap) !bool {
    if (str(o, "selectText")) |s| {
        // Use the real drag gesture, at the rendered font metrics. A quoted
        // passage may also occur in the draft above the transcript.
        for (t.ctx.nodes.items) |node| {
            if (node.content != .text or !std.mem.eql(u8, node.content.text.str, s)) continue;
            const r = node.rect;
            if (a.view.composer_anchor) |p| {
                if (r.x >= p.x and r.x + r.w <= p.x + p.w + 1 and r.y >= p.y and r.y + r.h <= p.y + p.h + 1) continue;
            }
            const style = node.content.text.style;
            const y = r.y + t.ctx.text.lineHeight(style) / 2;
            t.drag(r.x, y, r.x + t.ctx.text.width(s, style), y);
            return true;
        }
        return error.NoSuchText;
    } else if (str(o, "clickPrefix")) |s| {
        const r = textWithPrefix(t, s) orelse return error.NoSuchText;
        t.click(r.x + r.w / 2, r.y + r.h / 2);
    } else if (o.get("sessionsNow")) |v| {
        try a.sessions.replace(v);
        a.redraw();
    } else if (str(o, "newTabChat")) |id| {
        a.newTab();
        a.openChat(id, null);
    } else if (str(o, "paneTab")) |id| {
        a.addChatTab(false);
        a.openChat(id, null);
    } else if (str(o, "splitWith")) |id| {
        // ⌘D, then the chat opened in the new pane.
        a.splitPane(.horizontal);
        a.openChat(id, null);
    } else if (o.get("focusPane")) |v| {
        if (v != .integer or v.integer < 0) return error.BadPane;
        a.focusPane(@intCast(v.integer));
    } else if (str(o, "openGitHubLink")) |url| {
        // A GitHub issue or pull request link clicked in the focused chat.
        const target = @import("github_link.zig").parse(url) orelse return error.NotAGitHubLink;
        @import("app_github_repository.zig").openLinked(a, target);
    } else if (o.get("fullScreen")) |v| {
        if (v != .bool) return error.BadFullScreen;
        a.setFullScreen(v.bool);
    } else if (flag(o, "clickMic")) {
        const mic_svg = @import("icons_svg").get("microphone");
        const r = micButtonRect(t, mic_svg) orelse return error.NoMicButton;
        t.click(r.x + r.w / 2, r.y + r.h / 2);
    } else if (str(o, "mcpAppMessage")) |raw| {
        (newestMcpApp(a) orelse return error.NoMcpApp).handleBridgeMessage(raw);
        a.redraw();
    } else if (str(o, "mcpAppPermission")) |name| {
        const policy = @import("mcp_app_policy.zig");
        const p = for (std.meta.tags(policy.Permission)) |pp| {
            if (std.mem.eql(u8, pp.wireName(), name)) break pp;
        } else return error.NoSuchPermission;
        const Sink = struct {
            var unused: u8 = 0;
            fn take(_: *anyopaque, _: bool) void {}
        };
        (newestMcpApp(a) orelse return error.NoMcpApp).requestPermission(p, .{ .ctx = &Sink.unused, .func = Sink.take });
        a.redraw();
    } else if (o.get("mcpAppProbe")) |v| {
        if (v != .object) return error.BadProbe;
        const text = str(v.object, "text") orelse return error.BadProbe;
        if (text.len != 7 or text[0] != '#') return error.BadProbe;
        const rgb = std.fmt.parseUnsigned(u24, text[1..], 16) catch return error.BadProbe;
        (newestMcpApp(a) orelse return error.NoMcpApp).probe = .{ .text = ui.Color.hex(rgb), .background_opaque = flag(v.object, "backgroundOpaque") };
        a.redraw();
    } else if (o.get("mcpAppCovered")) |v| {
        if (v != .bool) return error.BadCover;
        (newestMcpApp(a) orelse return error.NoMcpApp).setCovered(v.bool);
        a.redraw();
    } else if (flag(o, "restoreAppTabs")) {
        @import("app_mcp_apps.zig").restoreTabs(a);
        for (a.panels.tabs.items, 0..) |tab, i| if (tab.browser) |b| if (b.mcp_app != null) {
            @import("app_panels.zig").showTab(a, i);
            a.panels.host_open = true;
            break;
        };
        a.redraw();
    } else return false;
    return true;
}

fn newestMcpApp(a: *App) ?*@import("app_mcp_apps.zig").Session {
    var newest: ?*@import("app_mcp_apps.zig").Session = null;
    var it = a.mcp_apps.sessions.valueIterator();
    while (it.next()) |s| if (newest == null or s.*.id > newest.?.id) {
        newest = s.*;
    };
    return newest;
}

test "walkthrough steps open tabs, pane tabs and change a session's state" {
    const H = @import("tests_ui_tab_strip.zig").Harness;
    var h: H = undefined;
    try h.init(true);
    defer h.deinit();
    const step = struct {
        fn run(hh: *H, text: []const u8) !bool {
            const v = try json.parseFromSlice(json.Value, std.testing.allocator, text, .{});
            defer v.deinit();
            const handled = try workspaceStep(&hh.t, &hh.a, v.value.object);
            hh.t.settle(1);
            return handled;
        }
    }.run;
    // A third chat, open nowhere, for the pane tab.
    {
        const chats = try json.parseFromSlice(json.Value, std.testing.allocator,
            \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
            \\ {"id":"b","deviceId":"remote","title":"Beta","spaceId":"remote-project","archived":false},
            \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
    }
    try std.testing.expect(!try step(&h, "{\"wait\": 1}"));
    try std.testing.expect(try step(&h, "{\"newTabChat\": \"b\"}"));
    try std.testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try std.testing.expectEqualStrings("b", h.a.selected.?);
    h.a.splitPane(.horizontal);
    try std.testing.expect(try step(&h, "{\"paneTab\": \"c\"}"));
    try std.testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.groups[h.a.tabs.layout().?.focus].count());
    try std.testing.expect(try step(&h, "{\"sessionsNow\": [{\"chatId\": \"b\", \"status\": \"awaitingInput\"}]}"));
    try std.testing.expectEqual(@import("session_state.zig").State.needs_you, @import("view_status.zig").ofId(&h.a, "b"));
    try std.testing.expectError(error.NoSuchText, step(&h, "{\"clickPrefix\": \"No such text here\"}"));
}

fn micButtonRect(t: *ui.Tester, mic_svg: []const u8) ?ui.Rect {
    const none = std.math.maxInt(u32);
    for (t.ctx.nodes.items, 0..) |node, i| {
        const matched = switch (node.content) {
            .image => |im| im.source == .encoded and std.mem.eql(u8, im.source.encoded, mic_svg),
            else => false,
        };
        if (!matched) continue;
        var at: u32 = @intCast(i);
        while (at != none) : (at = t.ctx.nodes.items[at].parent) {
            const r = t.ctx.nodes.items[at].rect;
            if (r.w == 28 and r.h == 28) return r;
        }
    }
    return null;
}

/// The first text node drawn whose text starts with `prefix`.
fn textWithPrefix(t: *ui.Tester, prefix: []const u8) ?ui.Rect {
    for (t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, prefix)) return node.rect,
        else => {},
    };
    return null;
}

/// The engine's answers a scene stands in for (queued requests, the
/// transcripts of chats on screen), each followed by a frame; no settling.
fn fill(t: *ui.Tester, a: *App, transcripts: ?json.ObjectMap, context_usage: ?json.Value, arena: std.mem.Allocator, record: bool) void {
    var rounds: usize = 0;
    while (a.engine.queued.items.len > 0 and rounds < 16) : (rounds += 1) {
        _ = a.engine.pump();
        if (record) t.frame() else t.settle(1);
    }
    var filled = false;
    if (a.selected) |id| if (a.transcript.entries.items.len == 0) {
        const entries = if (transcripts) |all| all.get(id) else null;
        if (entries != null or (context_usage != null and a.transcript.window == null)) {
            if (reset(arena, entries orelse .{ .array = .init(arena) })) |frame_val| {
                var frame = frame_val;
                if (context_usage) |u| frame.object.put(arena, "contextUsage", u) catch {};
                a.transcript.apply(frame) catch {};
                filled = true;
            }
        }
    };
    if (transcripts) |all| {
        for (a.peers.items) |*p| if (p.transcript.entries.items.len == 0) if (all.get(p.id)) |v| {
            p.transcript.apply(reset(arena, v) orelse continue) catch {};
            filled = true;
        };
        for (a.panels.tabs.items) |tab| if (tab.agent) |sub| if (sub.transcript.entries.items.len == 0) if (all.get(sub.doc)) |v| {
            sub.transcript.apply(reset(arena, v) orelse continue) catch {};
            sub.loaded = true;
            filled = true;
        };
    }
    if (filled) {
        if (record) t.frame() else t.settle(1);
    }
}

/// `{"reset": entries}`, as the engine's first doc frame, in the run's
/// arena: the transcript copies what it keeps.
fn reset(gpa: std.mem.Allocator, entries: json.Value) ?json.Value {
    var o: json.ObjectMap = .empty;
    o.put(gpa, "reset", entries) catch return null;
    return .{ .object = o };
}

fn save(t: *ui.Tester, out: []const u8, n: usize, name: []const u8) !void {
    var buf: [4096]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, "{s}/{d:0>2}-{s}.png", .{ out, n, name });
    try t.screenshot(path);
    std.debug.print("{s}\n", .{path});
}

/// An `expect` step's verdict: whether it holds, and whether its text was
/// drawn. `expect` and `expectNot` match any drawn text containing the
/// words; `expectExact` and `expectNotExact` only a drawn text equal to
/// them. Null for a step that isn't an expectation.
const Expectation = struct { met: bool, drawn: bool, text: []const u8 };

fn expectation(t: *ui.Tester, o: json.ObjectMap) ?Expectation {
    const kinds = .{
        .{ "expect", false, true },
        .{ "expectNot", false, false },
        .{ "expectExact", true, true },
        .{ "expectNotExact", true, false },
    };
    inline for (kinds) |kind| if (str(o, kind[0])) |s| {
        const drawn = if (kind[1]) t.hasText(s) else t.containsText(s);
        return .{ .met = drawn == kind[2], .drawn = drawn, .text = s };
    };
    return null;
}

test "a scene's expectNotExact rules out a chip, not a line that starts with its words" {
    theme.registerFonts();
    // 0: the line alone; 1: the line and a "Signed in" chip beside it.
    var state: u8 = 0;
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&state, struct {
        fn view(s: *u8, c: *ui.Context) void {
            const k = theme.colors(false);
            ui.text(c, "Signed in as ops@example.test", .{ .size = 12, .color = k.text });
            if (s.* == 1) ui.text(c, "Signed in", .{ .size = 12, .color = k.text });
        }
    }.view), .{ .width = 400, .height = 200 });
    defer t.deinit();
    t.frame();
    const verdict = struct {
        fn of(tt: *ui.Tester, text: []const u8) !Expectation {
            const v = try json.parseFromSlice(json.Value, std.testing.allocator, text, .{});
            defer v.deinit();
            const e = expectation(tt, v.value.object) orelse return error.NotAnExpectation;
            return .{ .met = e.met, .drawn = e.drawn, .text = "" };
        }
    }.of;
    // The line alone: a contains match sees "Signed in"; an exact one doesn't.
    try std.testing.expect(!(try verdict(&t, "{\"expectNot\": \"Signed in\"}")).met);
    try std.testing.expect((try verdict(&t, "{\"expectNotExact\": \"Signed in\"}")).met);
    try std.testing.expect((try verdict(&t, "{\"expect\": \"Signed in as\"}")).met);
    try std.testing.expect((try verdict(&t, "{\"expectExact\": \"Signed in as ops@example.test\"}")).met);
    try std.testing.expect(!(try verdict(&t, "{\"expectExact\": \"Signed in as\"}")).met);
    // With the chip drawn, expectNotExact fails, saying it was drawn.
    state = 1;
    t.frame();
    const chip = try verdict(&t, "{\"expectNotExact\": \"Signed in\"}");
    try std.testing.expect(!chip.met and chip.drawn);
    try std.testing.expect((try verdict(&t, "{\"expectExact\": \"Signed in\"}")).met);
    // Other steps are not expectations.
    const snap_step = try json.parseFromSlice(json.Value, std.testing.allocator, "{\"snap\": \"x\"}", .{});
    defer snap_step.deinit();
    try std.testing.expect(expectation(&t, snap_step.value.object) == null);
}

fn fail(step: usize, comptime f: []const u8, args: anytype) error{StepFailed} {
    std.debug.print("step {d}: " ++ f ++ "\n", .{step} ++ args);
    return error.StepFailed;
}

/// "cmd+shift+d", "alt+cmd+left", "ctrl+cmd+=", "cmd+shift+enter".
pub fn parseShortcut(combo: []const u8) ?ui.Shortcut {
    const S = ui.Shortcut;
    var s: S = .{ .key = 0 };
    // "cmd++": the plus key itself.
    const plus = std.mem.endsWith(u8, combo, "++");
    if (plus) s.key = '+';
    var it = std.mem.splitScalar(u8, if (plus) combo[0 .. combo.len - 2] else combo, '+');
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, "cmd")) s.cmd = true else if (std.mem.eql(u8, part, "shift")) s.shift = true else if (std.mem.eql(u8, part, "alt")) s.alt = true else if (std.mem.eql(u8, part, "ctrl")) s.ctrl = true else {
            const names = .{ .{ "enter", S.enter }, .{ "escape", S.escape }, .{ "tab", S.tab }, .{ "up", S.up }, .{ "down", S.down }, .{ "left", S.left }, .{ "right", S.right }, .{ "f10", S.f(10) } };
            s.key = inline for (names) |x| {
                if (std.mem.eql(u8, part, x[0])) break x[1];
            } else blk: {
                if (part.len != 1) return null;
                break :blk std.ascii.toLower(part[0]);
            };
        }
    }
    return if (s.key == 0) null else s;
}

fn str(o: json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn flag(o: json.ObjectMap, key: []const u8) bool {
    const v = o.get(key) orelse return false;
    return v == .bool and v.bool;
}

fn num(o: json.ObjectMap, key: []const u8) ?f32 {
    return float(o.get(key) orelse return null);
}

fn float(v: json.Value) ?f32 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| @floatCast(f),
        else => null,
    };
}

fn floats(v: json.Value, comptime n: usize) ?[n]f32 {
    if (v != .array or v.array.items.len != n) return null;
    var out: [n]f32 = undefined;
    for (v.array.items, 0..) |x, i| out[i] = float(x) orelse return null;
    return out;
}

fn point(o: json.ObjectMap, key: []const u8) ?[2]f32 {
    return floats(o.get(key) orelse return null, 2);
}

test "shortcuts as the scenes write them" {
    const S = ui.Shortcut;
    try std.testing.expectEqual(S{ .key = 'd', .cmd = true, .shift = true }, parseShortcut("cmd+shift+d").?);
    try std.testing.expectEqual(S{ .key = S.left, .cmd = true, .alt = true }, parseShortcut("alt+cmd+left").?);
    try std.testing.expectEqual(S{ .key = '=', .cmd = true, .ctrl = true }, parseShortcut("ctrl+cmd+=").?);
    try std.testing.expectEqual(S{ .key = '+', .cmd = true }, parseShortcut("cmd++").?);
    try std.testing.expectEqual(S{ .key = S.f(10), .shift = true }, parseShortcut("shift+f10").?);
    try std.testing.expect(parseShortcut("cmd+") == null);
    try std.testing.expect(parseShortcut("cmd+nope") == null);
}

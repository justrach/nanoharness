//! The activity card's rules (activity_card.zig), as tables over synthetic
//! wire parts. Plan: docs/test-plans/activity-card.md (AC-R rows).
const std = @import("std");
const testing = std.testing;
const tr = @import("transcript.zig");
const tools = @import("tools.zig");
const card = @import("activity_card.zig");
const reply_images = @import("view_reply_images.zig");

/// One assistant entry's parts, parsed as the app parses them.
const Fixture = struct {
    t: tr.Transcript,

    fn init(f: *Fixture, parts_json: []const u8, status: []const u8) !void {
        f.t = .{ .gpa = testing.allocator };
        const doc = try std.fmt.allocPrint(testing.allocator,
            \\{{"reset":[{{"id":"reply","role":"assistant","status":"{s}","parts":[{s}]}}]}}
        , .{ status, parts_json });
        defer testing.allocator.free(doc);
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, doc, .{});
        defer parsed.deinit();
        try f.t.apply(parsed.value);
    }

    fn deinit(f: *Fixture) void {
        f.t.deinit();
    }

    fn parts(f: *Fixture) []tr.Part {
        return f.t.entries.items[0].parts.items;
    }
};

const RowCase = struct { part: []const u8, verb: []const u8, object: []const u8, kind: card.ObjectKind };

test "activity card rule each tool kind reads as a muted verb and its object" {
    const cases = [_]RowCase{
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build test"}}
        , .verb = "Ran", .object = "zig build test", .kind = .command },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"src/synthetic/parser.zig"}}
        , .verb = "Read", .object = "parser.zig", .kind = .path },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"writeFile","path":"notes/synthetic-plan.md"}}
        , .verb = "Wrote", .object = "synthetic-plan.md", .kind = .path },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"src/synthetic/lexer.zig"}}
        , .verb = "Edited", .object = "lexer.zig", .kind = .path },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"applyPatch","path":"src/synthetic/view.zig"}}
        , .verb = "Patched", .object = "view.zig", .kind = .path },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"applyPatch"}}
        , .verb = "Patched", .object = "workspace", .kind = .prose },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"search","pattern":"parse","path":"src"}}
        , .verb = "Searched", .object = "parse in src", .kind = .command },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"glob","pattern":"src/*.zig"}}
        , .verb = "Searched", .object = "src/*.zig", .kind = .command },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"webFetch","url":"https://example.invalid/synthetic/guide"}}
        , .verb = "Fetched", .object = "https://example.invalid/synthetic/guide", .kind = .url },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"webSearch","query":"synthetic parser grammar"}}
        , .verb = "Searched", .object = "synthetic parser grammar", .kind = .prose },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"mcp","server":"synthetic","tool":"render"}}
        , .verb = "Called", .object = "synthetic · render", .kind = .prose },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"unknown","name":"synthetic_probe"}}
        , .verb = "Called", .object = "synthetic_probe", .kind = .prose },
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"todo","items":[{"text":"Outline","done":true},{"text":"Draft","done":false}]}}
        , .verb = "Updated todos", .object = "1/2 done", .kind = .prose },
        // The agent's own controls keep their chip as the verb (tools.chipContent).
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"unknown","name":"agent_output"}}
        , .verb = "Waiting on", .object = "subagent", .kind = .prose },
        .{ .part = \\{"id":"x","kind":"reasoning","text":"Synthetic thinking"}
        , .verb = "Thought process", .object = "", .kind = .none },
    };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (cases) |case| {
        var f: Fixture = undefined;
        try f.init(case.part, "complete");
        defer f.deinit();
        const r = card.row(arena.allocator(), &f.parts()[0], false);
        testing.expectEqualStrings(case.verb, r.verb) catch |err| {
            std.debug.print("verb for {s}\n", .{case.part});
            return err;
        };
        try testing.expectEqualStrings(case.object, r.object);
        try testing.expectEqual(case.kind, r.kind);
    }
}

test "activity card rule a live call reads in the present tense, a settled one in the past" {
    const cases = [_]struct { call: []const u8, live: []const u8, done: []const u8 }{
        .{ .call = \\{"kind":"exec","command":"zig build test"}
        , .live = "Running", .done = "Ran" },
        .{ .call = \\{"kind":"readFile","path":"src/parser.zig"}
        , .live = "Reading", .done = "Read" },
        .{ .call = \\{"kind":"writeFile","path":"src/parser.zig"}
        , .live = "Writing", .done = "Wrote" },
        .{ .call = \\{"kind":"editFile","path":"src/parser.zig"}
        , .live = "Editing", .done = "Edited" },
        .{ .call = \\{"kind":"search","pattern":"parse"}
        , .live = "Searching", .done = "Searched" },
        .{ .call = \\{"kind":"webFetch","url":"https://example.invalid"}
        , .live = "Fetching", .done = "Fetched" },
        .{ .call = \\{"kind":"mcp","server":"synthetic","tool":"render"}
        , .live = "Calling", .done = "Called" },
    };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (cases) |case| {
        const json = try std.fmt.allocPrint(arena.allocator(),
            \\{{"id":"x","kind":"tool","resolved":false,"call":{s}}}
        , .{case.call});
        var f: Fixture = undefined;
        try f.init(json, "streaming");
        defer f.deinit();
        const p = &f.parts()[0];
        try testing.expectEqualStrings(case.live, card.row(arena.allocator(), p, true).verb);
        // The same unresolved call in a finished turn has finished.
        try testing.expectEqualStrings(case.done, card.row(arena.allocator(), p, false).verb);
    }
}

test "activity card rule a call's own description replaces its raw arguments" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cases = [_]RowCase{
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"mcp","server":"synthetic","tool":"render","input":{"description":"Render the synthetic chart"}}}
        , .verb = "Called", .object = "Render the synthetic chart", .kind = .prose },
        // Prose is one line: runs of whitespace become one space.
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"unknown","name":"synthetic_probe","input":{"description":"Check the\n  synthetic   glyphs"}}}
        , .verb = "Called", .object = "Check the synthetic glyphs", .kind = .prose },
        // An empty description is no description.
        .{ .part = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"unknown","name":"synthetic_probe","input":{"description":"  "}}}
        , .verb = "Called", .object = "synthetic_probe", .kind = .prose },
    };
    for (cases) |case| {
        var f: Fixture = undefined;
        try f.init(case.part, "complete");
        defer f.deinit();
        const r = card.row(arena.allocator(), &f.parts()[0], false);
        try testing.expectEqualStrings(case.verb, r.verb);
        try testing.expectEqualStrings(case.object, r.object);
        try testing.expectEqual(case.kind, r.kind);
    }
}

test "activity card rule subagents read as running or ran subagent with their task" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const aw = @import("agent_work.zig");
    const cases = [_]struct { status: []const u8, entry: []const u8, live: bool, verb: []const u8, st: card.Status }{
        .{ .status = "running", .entry = "streaming", .live = true, .verb = "Running subagent", .st = .running },
        .{ .status = "cancelled", .entry = "complete", .live = false, .verb = "Ran subagent", .st = .stopped },
        .{ .status = "failed", .entry = "complete", .live = false, .verb = "Ran subagent", .st = .failed },
        .{ .status = "done", .entry = "complete", .live = false, .verb = "Ran subagent", .st = .none },
        // Still "running" in a finished turn: no outcome recorded.
        .{ .status = "running", .entry = "complete", .live = false, .verb = "Ran subagent", .st = .ended },
    };
    for (cases) |case| {
        const json = try std.fmt.allocPrint(arena.allocator(),
            \\{{"id":"worker","kind":"tool","resolved":true,"subagentRef":"synthetic-child","subagentStatus":"{s}","call":{{"kind":"unknown","name":"Agent: Synthetic worker","input":{{"description":"Audit synthetic icons"}}}}}}
        , .{case.status});
        var f: Fixture = undefined;
        try f.init(json, case.entry);
        defer f.deinit();
        const p = &f.parts()[0];
        try testing.expect(p.agent);
        const r = card.row(arena.allocator(), p, case.live);
        try testing.expectEqualStrings(case.verb, r.verb);
        try testing.expectEqualStrings("Audit synthetic icons", r.object);
        try testing.expectEqual(card.ObjectKind.prose, r.kind);
        const state = aw.resolveAgentState(null, p.subagent_status, p.resolved, p.is_error, case.live);
        try testing.expectEqual(case.st, card.status(p, case.live, state));
    }
    // Waiting on a subagent is not spawning one: it keeps its chip as the verb.
    var f: Fixture = undefined;
    try f.init(
        \\{"id":"wait","kind":"tool","resolved":true,"isError":true,"call":{"kind":"unknown","name":"Wait for agent 7: ## Context","input":{"description":"Check glyphs"}}}
    , "complete");
    defer f.deinit();
    const wait = &f.parts()[0];
    try testing.expect(wait.agent);
    const r = card.row(arena.allocator(), wait, false);
    try testing.expectEqualStrings("Waiting on", r.verb);
    try testing.expectEqualStrings("Check glyphs", r.object);
    const state = aw.resolveAgentState(null, wait.subagent_status, wait.resolved, wait.is_error, false);
    try testing.expectEqual(card.Status.failed, card.status(wait, false, state));
}

test "activity card rule status words carry colour only for failure" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("", card.statusWord(.none));
    try testing.expectEqualStrings("Running", card.statusWord(.running));
    try testing.expectEqualStrings("Failed", card.statusWord(.failed));
    try testing.expectEqualStrings("Stopped", card.statusWord(.stopped));
    try testing.expectEqualStrings("Ended", card.statusWord(.ended));
    try testing.expectEqual(card.Tone.danger, card.statusTone(.failed));
    for ([_]card.Status{ .none, .running, .stopped, .ended }) |s| try testing.expectEqual(card.Tone.muted, card.statusTone(s));
    // Ordinary calls: failed when the call failed, running only while its
    // turn runs, otherwise nothing to say.
    const Case = struct { json: []const u8, entry: []const u8, live: bool, st: card.Status };
    const cases = [_]Case{
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"isError":true,"call":{"kind":"exec","command":"zig build check"},"output":"1 failed"}
        , .entry = "complete", .live = false, .st = .failed },
        .{ .json = \\{"id":"x","kind":"tool","resolved":false,"call":{"kind":"exec","command":"zig build check"}}
        , .entry = "streaming", .live = true, .st = .running },
        .{ .json = \\{"id":"x","kind":"tool","resolved":false,"call":{"kind":"exec","command":"zig build check"}}
        , .entry = "complete", .live = false, .st = .none },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build test"},"output":"48 passed"}
        , .entry = "complete", .live = false, .st = .none },
    };
    for (cases) |case| {
        var f: Fixture = undefined;
        try f.init(case.json, case.entry);
        defer f.deinit();
        try testing.expectEqual(case.st, card.status(&f.parts()[0], case.live, null));
    }
}

test "activity card rule paths and URLs truncate in the middle, commands and prose at the end" {
    try testing.expectEqual(card.Truncate.middle, card.truncation(.path));
    try testing.expectEqual(card.Truncate.middle, card.truncation(.url));
    try testing.expectEqual(card.Truncate.end, card.truncation(.command));
    try testing.expectEqual(card.Truncate.end, card.truncation(.prose));
    try testing.expectEqual(card.Truncate.end, card.truncation(.none));
}

test "activity card rule thumbnails only for raster images the transcript may load" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cwd = "/synthetic/workspace";
    const Case = struct { json: []const u8, cwd: ?[]const u8 = cwd, want: ?[]const u8 };
    const cases = [_]Case{
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"assets/diagram.png"}}
        , .want = "/synthetic/workspace/assets/diagram.png" },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"/synthetic/uploads/shot.JPG"}}
        , .want = "/synthetic/uploads/shot.JPG" },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"writeFile","path":"out/chart.webp"}}
        , .want = "/synthetic/workspace/out/chart.webp" },
        // Not raster: an SVG can name external resources.
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"assets/logo.svg"}}
        , .want = null },
        // Not an image at all.
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"src/parser.zig"}}
        , .want = null },
        // Escapes, URLs and encoded paths are refused as reply pictures refuse them.
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"../private/secret.png"}}
        , .want = null },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"assets/../../secret.png"}}
        , .want = null },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"%2e%2e/secret.png"}}
        , .want = null },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"file:///synthetic/secret.png"}}
        , .want = null },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"//remote/share/secret.png"}}
        , .want = null },
        // A relative path with no chat folder to resolve it against.
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"assets/diagram.png"}}
        , .cwd = null, .want = null },
        // A call that failed or hasn't finished reads nothing to show.
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"isError":true,"call":{"kind":"readFile","path":"assets/diagram.png"},"output":"not found"}
        , .want = null },
        .{ .json = \\{"id":"x","kind":"tool","resolved":false,"call":{"kind":"readFile","path":"assets/diagram.png"}}
        , .want = null },
        // A command that mentions an image is not an image row.
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"open assets/diagram.png"}}
        , .want = null },
    };
    for (cases) |case| {
        var f: Fixture = undefined;
        try f.init(case.json, "complete");
        defer f.deinit();
        const got = card.thumbnailPath(a, case.cwd, &f.parts()[0]);
        if (case.want) |want| {
            testing.expectEqualStrings(want, got orelse return error.ThumbnailPathMissing) catch |err| return err;
        } else try testing.expect(got == null);
    }
}

test "activity card rule a thumbnail is never wider than the transcript's image rule" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const srcs = [_][]const u8{
        "assets/diagram.png",        "/synthetic/uploads/shot.jpeg", "C:\\synthetic\\uploads\\shot.png",
        "../outside.png",            "assets/logo.svg",              "https://example.invalid/a.png",
        "data:image/png;base64,AAA", "picture.png?query",            "picture.png#fragment",
        "\\\\remote\\share\\a.png",  "bad\nname.png",                "/synthetic/notes.md",
    };
    var allowed: usize = 0;
    for (srcs) |src| {
        const call = try std.json.Stringify.valueAlloc(a, .{ .kind = "readFile", .path = src }, .{});
        const json = try std.fmt.allocPrint(a,
            \\{{"id":"x","kind":"tool","resolved":true,"call":{s}}}
        , .{call});
        var f: Fixture = undefined;
        try f.init(json, "complete");
        defer f.deinit();
        const rule = reply_images.resolve(a, "/synthetic/workspace", src);
        const got = card.thumbnailPath(a, "/synthetic/workspace", &f.parts()[0]);
        if (got) |path| {
            try testing.expectEqualStrings(rule orelse return error.ThumbnailWidensFileAccess, path);
            allowed += 1;
        } else try testing.expect(rule == null);
    }
    // The three the rule allows, and no others.
    try testing.expectEqual(@as(usize, 3), allowed);
}

test "activity card rule a large original waits for its off-thread preview" {
    const big = card.thumb_inline_max + 1;
    const small = card.thumb_inline_max;
    try testing.expectEqual(card.ThumbSource.none, card.thumbSource(.loading, 0, 0));
    try testing.expectEqual(card.ThumbSource.none, card.thumbSource(.failed, 0, 0));
    try testing.expectEqual(card.ThumbSource.none, card.thumbSource(.ready, 0, 0));
    try testing.expectEqual(card.ThumbSource.original, card.thumbSource(.ready, small, 0));
    try testing.expectEqual(card.ThumbSource.original, card.thumbSource(.ready, 1, 0));
    // Never decode a large original on the UI thread: nothing until the
    // worker's preview exists, then only that.
    try testing.expectEqual(card.ThumbSource.none, card.thumbSource(.ready, big, 0));
    try testing.expectEqual(card.ThumbSource.preview, card.thumbSource(.ready, big, 4096));
    try testing.expectEqual(card.ThumbSource.preview, card.thumbSource(.ready, small, 4096));
    // Past the attachment budget the cache has already failed the image.
    try testing.expectEqual(card.ThumbSource.none, card.thumbSource(.failed, 64 << 20, 0));
}

test "activity card rule a large original's inline picture waits for the worker's larger copy" {
    // Added by the implementer (AC-G4): the inline picture's own byte rule,
    // the preview's counterpart of `thumbSource`.
    const big = card.thumb_inline_max + 1;
    const small = card.thumb_inline_max;
    try testing.expectEqual(card.PreviewSource.none, card.previewSource(.loading, 0, 0));
    try testing.expectEqual(card.PreviewSource.none, card.previewSource(.failed, small, 0));
    try testing.expectEqual(card.PreviewSource.none, card.previewSource(.ready, 0, 0));
    try testing.expectEqual(card.PreviewSource.original, card.previewSource(.ready, small, 0));
    // Even with a larger copy at hand, a small original is drawn as it is.
    try testing.expectEqual(card.PreviewSource.original, card.previewSource(.ready, small, 4096));
    try testing.expectEqual(card.PreviewSource.none, card.previewSource(.ready, big, 0));
    try testing.expectEqual(card.PreviewSource.large, card.previewSource(.ready, big, 4096));
}

test "activity card rule a middle cut keeps the start's first characters and a short extension" {
    // Added by the implementer (AC-G5): how `middleEllipsized` splits the
    // characters it keeps.
    const plan = @import("view_tool_rows.zig").middlePlan;
    // Room for three: the start keeps them all ("vie…").
    try testing.expectEqual(@as(usize, 3), plan(3, 4).head);
    try testing.expectEqual(@as(usize, 0), plan(3, 4).tail);
    try testing.expectEqual(@as(usize, 2), plan(2, 0).head);
    // Room for twenty: three fifths at the start, the rest at the end.
    try testing.expectEqual(@as(usize, 12), plan(20, 4).head);
    try testing.expectEqual(@as(usize, 8), plan(20, 4).tail);
    // Room for eight: ".png" stays whole at the end.
    try testing.expectEqual(@as(usize, 4), plan(8, 4).head);
    try testing.expectEqual(@as(usize, 4), plan(8, 4).tail);
}

test "activity card rule an inline preview is offered exactly where a thumbnail is" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { json: []const u8, cwd: ?[]const u8 = "/synthetic/workspace", want: bool }{
        // No output at all: the picture is the detail.
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"assets/diagram.png"}}
        , .want = true },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"/synthetic/uploads/shot.jpeg"}}
        , .want = true },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"src/parser.zig"},"output":"fn parse() void {}"}
        , .want = false },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"../outside/secret.png"}}
        , .want = false },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"assets/logo.svg"}}
        , .want = false },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"assets/diagram.png"}}
        , .cwd = null, .want = false },
        .{ .json = \\{"id":"x","kind":"tool","resolved":true,"isError":true,"call":{"kind":"readFile","path":"assets/diagram.png"},"output":"not found"}
        , .want = false },
    };
    for (cases) |case| {
        var f: Fixture = undefined;
        try f.init(case.json, "complete");
        defer f.deinit();
        const p = &f.parts()[0];
        try testing.expectEqual(case.want, card.hasInlinePreview(a, case.cwd, p));
        // Never wider than the thumbnail rule.
        try testing.expectEqual(card.thumbnailPath(a, case.cwd, p) != null, card.hasInlinePreview(a, case.cwd, p));
    }
}

test "activity card rule the inline preview fits the card, never upscales, caps its height" {
    try testing.expectEqual(@as(f32, 320), card.previewStageHeight(600));
    try testing.expectEqual(@as(f32, 320), card.previewStageHeight(1200));
    try testing.expectEqual(@as(f32, 168), card.previewStageHeight(300));
    try testing.expectEqual(@as(f32, 0), card.previewStageHeight(0));
    const S = card.Size;
    const cases = [_]struct { natural: S, content_w: f32, want: S }{
        // Smaller than the stage: drawn at 1:1, never enlarged.
        .{ .natural = .{ .w = 240, .h = 120 }, .content_w = 600, .want = .{ .w = 240, .h = 120 } },
        // Taller than the stage: it meets the height cap (ratios exact in binary).
        .{ .natural = .{ .w = 960, .h = 640 }, .content_w = 600, .want = .{ .w = 480, .h = 320 } },
        .{ .natural = .{ .w = 160, .h = 1280 }, .content_w = 600, .want = .{ .w = 40, .h = 320 } },
        // Wider: it meets the content width.
        .{ .natural = .{ .w = 1280, .h = 640 }, .content_w = 600, .want = .{ .w = 600, .h = 300 } },
        .{ .natural = .{ .w = 2400, .h = 600 }, .content_w = 600, .want = .{ .w = 600, .h = 150 } },
        // A narrow card's stage is shorter (168 at 300 wide).
        .{ .natural = .{ .w = 512, .h = 672 }, .content_w = 300, .want = .{ .w = 128, .h = 168 } },
        // Nothing to draw.
        .{ .natural = .{ .w = 0, .h = 0 }, .content_w = 600, .want = .{ .w = 0, .h = 0 } },
        .{ .natural = .{ .w = 240, .h = 120 }, .content_w = 0, .want = .{ .w = 0, .h = 0 } },
    };
    for (cases) |case| {
        const got = card.previewFit(case.natural, case.content_w);
        try testing.expectEqual(case.want.w, got.w);
        try testing.expectEqual(case.want.h, got.h);
        try testing.expect(got.h <= card.preview_max_h);
    }
}

test "activity card rule a known picture's stage is its fitted height, an unknown one's the placeholder" {
    // Second round (AC-G6): no empty band under a small picture whose size
    // is known when the preview opens; the placeholder height only while
    // the size is unknown.
    const S = card.Size;
    try testing.expectEqual(@as(f32, 120), card.previewStage(S{ .w = 240, .h = 120 }, 600));
    try testing.expectEqual(@as(f32, 320), card.previewStage(S{ .w = 960, .h = 640 }, 600));
    try testing.expectEqual(@as(f32, 150), card.previewStage(S{ .w = 2400, .h = 600 }, 600));
    try testing.expectEqual(@as(f32, 168), card.previewStage(S{ .w = 512, .h = 672 }, 300));
    try testing.expectEqual(@as(f32, 0), card.previewStage(S{ .w = 0, .h = 0 }, 600));
    try testing.expectEqual(@as(f32, 320), card.previewStage(null, 600));
    try testing.expectEqual(@as(f32, 168), card.previewStage(null, 300));
    // Known or not, it never passes the cap or the placeholder.
    for ([_]f32{ 120, 300, 600, 1200 }) |w| {
        try testing.expect(card.previewStage(S{ .w = 4000, .h = 4000 }, w) <= card.previewStageHeight(w));
        try testing.expect(card.previewStage(null, w) <= card.preview_max_h);
    }
}

test "activity card rule a large original with no copy coming says it can't be previewed here" {
    // Second round (AC-G7): where no off-thread copy can be made (no worker
    // on this platform, or the worker gave up), the preview doesn't wait
    // forever.
    const big = card.thumb_inline_max + 1;
    const small = card.thumb_inline_max;
    try testing.expect(card.previewUnavailable(.ready, big, 0, false));
    try testing.expect(!card.previewUnavailable(.ready, big, 0, true));
    try testing.expect(!card.previewUnavailable(.ready, big, 4096, false));
    try testing.expect(!card.previewUnavailable(.ready, small, 0, false));
    try testing.expect(!card.previewUnavailable(.loading, 0, 0, false));
    // A refused read has its own line ("Couldn't load this image").
    try testing.expect(!card.previewUnavailable(.failed, big, 0, false));
    try testing.expectEqualStrings("Can't preview this image here", card.cant_preview);
}

test "activity card rule the tree's rail and result wash are gone from the code" {
    // Second round (AC-R14): the card has no rail, elbows or dotted wash, so
    // nothing that drew or timed them is left to drift.
    const rows = @import("tool_rows.zig");
    const state = @import("tool_ui_state.zig");
    const chrome = @import("view_tool_rows.zig");
    try testing.expect(!@hasDecl(rows, "connectorProgress"));
    try testing.expect(!@hasDecl(rows, "connectorParts"));
    try testing.expect(!@hasDecl(rows, "washCell"));
    try testing.expect(!@hasDecl(rows, "wash_width"));
    try testing.expect(!@hasDecl(rows, "gutter"));
    try testing.expect(!@hasDecl(rows.Result, "washed"));
    try testing.expect(!@hasDecl(state.Row, "wash"));
    try testing.expect(!@hasField(state.Row, "settled_at"));
    try testing.expect(!@hasDecl(chrome, "wash"));
    try testing.expect(!@hasDecl(chrome, "rail"));
}

test "activity card rule the preview caption and failure line read plainly" {
    var buf: [96]u8 = undefined;
    try testing.expectEqualStrings("1920 × 1080 · 284 KB", card.previewCaption(&buf, 1920, 1080, 284_000));
    try testing.expectEqualStrings("240 × 120 · 548 bytes", card.previewCaption(&buf, 240, 120, 548));
    try testing.expectEqualStrings("1 × 1 · 1 byte", card.previewCaption(&buf, 1, 1, 1));
    try testing.expectEqualStrings("4000 × 3000 · 1.2 MB", card.previewCaption(&buf, 4000, 3000, 1_200_000));
    try testing.expectEqualStrings("Couldn't load this image: Synthetic resource unavailable", card.previewFailure(&buf, "Synthetic resource unavailable"));
    try testing.expectEqualStrings("Couldn't load this image", card.previewFailure(&buf, null));
    try testing.expectEqualStrings("Couldn't load this image", card.previewFailure(&buf, ""));
}

fn todo(text: []const u8, done: bool) tr.TodoItem {
    return .{ .text = @constCast(text), .done = done };
}

test "activity card rule checklist items: done, the first unfinished in progress, the rest not started" {
    var buf: [8]card.ItemState = undefined;
    const S = card.ItemState;
    const Case = struct { items: []const tr.TodoItem, want: []const S };
    const cases = [_]Case{
        .{ .items = &.{ todo("Outline", true), todo("Draft", false), todo("Review", false) }, .want = &.{ .done, .in_progress, .pending } },
        .{ .items = &.{ todo("Outline", false), todo("Draft", false) }, .want = &.{ .in_progress, .pending } },
        .{ .items = &.{ todo("Outline", true), todo("Draft", true) }, .want = &.{ .done, .done } },
        // Done out of order: only the first unfinished one is in progress.
        .{ .items = &.{ todo("Outline", true), todo("Draft", false), todo("Review", true), todo("Ship", false) }, .want = &.{ .done, .in_progress, .done, .pending } },
        .{ .items = &.{}, .want = &.{} },
    };
    for (cases) |case| try testing.expectEqualSlices(S, case.want, card.itemStates(&buf, case.items));
}

test "activity card rule the in-progress ring turns only while the turn runs and motion is allowed" {
    const G = card.Glyph;
    try testing.expectEqual(G{ .shape = .ring, .animated = true, .ink = .text }, card.glyph(.in_progress, true, false));
    try testing.expectEqual(G{ .shape = .ring, .animated = false, .ink = .text }, card.glyph(.in_progress, false, false));
    try testing.expectEqual(G{ .shape = .ring, .animated = false, .ink = .text }, card.glyph(.in_progress, true, true));
    for ([_]bool{ false, true }) |live| for ([_]bool{ false, true }) |reduced| {
        try testing.expectEqual(G{ .shape = .filled_check, .animated = false, .ink = .muted }, card.glyph(.done, live, reduced));
        try testing.expectEqual(G{ .shape = .dashed_circle, .animated = false, .ink = .muted }, card.glyph(.pending, live, reduced));
    };
    try testing.expectEqualStrings("Done", card.itemLabel(.done));
    try testing.expectEqualStrings("In progress", card.itemLabel(.in_progress));
    try testing.expectEqualStrings("Not started", card.itemLabel(.pending));
}

test "activity card rule only the latest todo of a turn is the live card" {
    var f: Fixture = undefined;
    try f.init(
        \\{"id":"plan-1","kind":"tool","resolved":true,"call":{"kind":"todo","items":[{"text":"Outline","done":false}]}},
        \\{"id":"run","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build"}},
        \\{"id":"plan-2","kind":"tool","resolved":true,"call":{"kind":"todo","items":[{"text":"Outline","done":true},{"text":"Draft","done":false}]}},
        \\{"id":"empty","kind":"tool","resolved":true,"call":{"kind":"todo","items":[]}},
        \\{"id":"answer","kind":"text","text":"Synthetic answer"}
    , "complete");
    defer f.deinit();
    try testing.expectEqual(@as(?usize, 2), card.liveTodo(f.parts()));
    try testing.expectEqual(@as(?usize, 0), card.liveTodo(f.parts()[0..2]));
    try testing.expectEqual(@as(?usize, null), card.liveTodo(f.parts()[1..2]));
    try testing.expectEqual(@as(?usize, null), card.liveTodo(f.parts()[3..]));
}

test "activity card rule guard the collapsed summary keeps tools.label wording" {
    // Guard (passes before and after): the card changes how calls look,
    // not what the group's line says.
    var f: Fixture = undefined;
    try f.init(
        \\{"id":"a","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build test"},"output":"48 passed"},
        \\{"id":"b","kind":"tool","resolved":true,"isError":true,"call":{"kind":"exec","command":"zig build check"},"output":"1 failed"},
        \\{"id":"c","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"assets/a-very-long-synthetic-onboarding-diagram-name.png"}},
        \\{"id":"d","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"src/parser.zig"},"diffStats":[{"path":"src/parser.zig","additions":8,"deletions":3}]},
        \\{"id":"e","kind":"tool","resolved":true,"call":{"kind":"search","pattern":"parse","path":"src"}}
    , "complete");
    defer f.deinit();
    var buf: [160]u8 = undefined;
    try testing.expectEqualStrings("Ran 2 commands · edited 1 file · read 1 file · searched 1 time · 1 failed", tools.desktopLabel(&buf, f.parts(), false));
}

test "activity card rule a group summary counts blocked calls and empty searches apart from failures (#380)" {
    // Three shell calls, each with `isError` and the output the doc keeps:
    // one refused by the planning gate before it ran, one search that ran
    // and matched nothing (grep exits 1 and prints nothing), one that ran
    // and failed. Only the last is a failure.
    var f: Fixture = undefined;
    try f.init(
        \\{"id":"a","kind":"tool","resolved":true,"isError":true,"call":{"kind":"exec","command":"sed -n '1,1p' sample.txt"},"output":"orchestrator Phase 1 planning is read-only — only read-only commands run now. Include this command in exit_plan_mode(plan) for Phase 2."},
        \\{"id":"b","kind":"tool","resolved":true,"isError":true,"call":{"kind":"exec","command":"grep -nF -- beta sample.txt"},"output":"[exit code 1]"},
        \\{"id":"c","kind":"tool","resolved":true,"isError":true,"call":{"kind":"exec","command":"cat missing.txt"},"output":"cat: missing.txt: No such file or directory\n[exit code 1]"}
    , "complete");
    defer f.deinit();
    var buf: [160]u8 = undefined;
    try testing.expectEqualStrings("Ran 3 commands · 1 failed · 1 blocked · 1 no match", tools.desktopLabel(&buf, f.parts(), false));
}

test "activity card rule a blocked call and an empty search say so in muted words, a failure in danger (#380)" {
    var f: Fixture = undefined;
    try f.init(
        \\{"id":"a","kind":"tool","resolved":true,"isError":true,"call":{"kind":"exec","command":"sed -n '1,1p' sample.txt"},"output":"orchestrator Phase 1 planning is read-only — only read-only commands run now. Include this command in exit_plan_mode(plan) for Phase 2."},
        \\{"id":"b","kind":"tool","resolved":true,"isError":true,"call":{"kind":"exec","command":"grep -nF -- beta sample.txt"},"output":"[exit code 1]"},
        \\{"id":"c","kind":"tool","resolved":true,"isError":true,"call":{"kind":"exec","command":"cat missing.txt"},"output":"cat: missing.txt: No such file or directory\n[exit code 1]"},
        \\{"id":"d","kind":"tool","resolved":true,"isError":true,"call":{"kind":"writeFile","path":"notes.md"},"output":"user declined this tool call. Do not retry it, a reworded equivalent, or the same action through another tool or a subagent."}
    , "complete");
    defer f.deinit();
    const want = [_]card.Status{ .blocked, .no_match, .failed, .blocked };
    for (f.parts(), want) |*p, st| try testing.expectEqual(st, card.status(p, false, null));
    try testing.expectEqualStrings("Blocked", card.statusWord(.blocked));
    try testing.expectEqualStrings("No match", card.statusWord(.no_match));
    try testing.expectEqual(card.Tone.muted, card.statusTone(.blocked));
    try testing.expectEqual(card.Tone.muted, card.statusTone(.no_match));
    try testing.expectEqual(card.Tone.danger, card.statusTone(.failed));
    var buf: [160]u8 = undefined;
    try testing.expectEqualStrings("Ran 3 commands · edited 1 file · 1 failed · 2 blocked · 1 no match", tools.desktopLabel(&buf, f.parts(), false));
}

// ------------------------------------------------------------------ breaker

test "activity card breaker a call that finished while its turn still runs reads in the past tense" {
    // Breaker (AC-B1): `live` is the turn's state, not the call's. A call
    // that has resolved while the turn goes on has finished: "Ran", not
    // "Running". Kills the mutant `now = live` (dropping `!p.resolved`).
    const cases = [_]struct { call: []const u8, done: []const u8 }{
        .{ .call = \\{"kind":"exec","command":"zig build test"}
        , .done = "Ran" },
        .{ .call = \\{"kind":"readFile","path":"src/parser.zig"}
        , .done = "Read" },
        .{ .call = \\{"kind":"editFile","path":"src/parser.zig"}
        , .done = "Edited" },
        .{ .call = \\{"kind":"webFetch","url":"https://example.invalid"}
        , .done = "Fetched" },
        .{ .call = \\{"kind":"mcp","server":"synthetic","tool":"render"}
        , .done = "Called" },
    };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (cases) |case| {
        const json = try std.fmt.allocPrint(arena.allocator(),
            \\{{"id":"x","kind":"tool","resolved":true,"output":"ok","call":{s}}}
        , .{case.call});
        var f: Fixture = undefined;
        try f.init(json, "streaming");
        defer f.deinit();
        const p = &f.parts()[0];
        try testing.expectEqualStrings(case.done, card.row(arena.allocator(), p, true).verb);
        try testing.expectEqual(card.Status.none, card.status(p, true, null));
    }
}

test "activity card breaker an edited or patched picture gets a thumbnail like a read one" {
    // Breaker (AC-B2): the rule names four file calls (read, write, edit,
    // patch); the plan's table tested only read and write.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "editFile", "applyPatch" }) |kind| {
        const json = try std.fmt.allocPrint(a,
            \\{{"id":"x","kind":"tool","resolved":true,"call":{{"kind":"{s}","path":"assets/diagram.png"}}}}
        , .{kind});
        var f: Fixture = undefined;
        try f.init(json, "complete");
        defer f.deinit();
        const got = card.thumbnailPath(a, "/synthetic/workspace", &f.parts()[0]) orelse return error.ThumbnailPathMissing;
        try testing.expectEqualStrings("/synthetic/workspace/assets/diagram.png", got);
        try testing.expect(card.hasInlinePreview(a, "/synthetic/workspace", &f.parts()[0]));
    }
}

test "activity card breaker an engine reason on several lines or only blanks reads as one line" {
    // Breaker (AC-B3): the failure line is one line whatever the engine
    // sends; a reason of only blanks is no reason.
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "Couldn't load this image: Synthetic resource unavailable on this host",
        card.previewFailure(&buf, "Synthetic resource\nunavailable\r\n\ton   this host\n"),
    );
    try testing.expectEqualStrings("Couldn't load this image", card.previewFailure(&buf, " \n\t "));
    // A reason longer than the buffer is cut, never overflows.
    var small: [40]u8 = undefined;
    const cut = card.previewFailure(&small, "Synthetic resource unavailable because of a very long engine message");
    try testing.expect(cut.len <= small.len);
    try testing.expect(std.mem.startsWith(u8, cut, "Couldn't load this image"));
    // Cut on whole characters: what the row draws is always valid text.
    for (30..80) |n| {
        var tight: [80]u8 = undefined;
        const line = card.previewFailure(tight[0..n], "Ressource synth\u{e9}tique indisponible \u{2014} r\u{e9}essayez");
        try testing.expect(std.unicode.utf8ValidateSlice(line));
    }
}

test "activity card breaker a copy still waiting for a worker slot is coming, a finished one isn't" {
    // Breaker (AC-B4): `copyPending` is what keeps a large picture's
    // preview from saying "Can't preview this image here" while the worker
    // hasn't started yet (all four slots busy).
    const images = @import("app_attachment_images.zig");
    var im: images.Image = .{ .app = undefined, .device = &.{}, .path = &.{}, .status = .ready };
    try testing.expect(images.copyPending(&im));
    const big = card.thumb_inline_max + 1;
    try testing.expect(!card.previewUnavailable(.ready, big, 0, images.copyPending(&im)));
    im.shrink_attempted = true;
    im.shrinking = true;
    try testing.expect(images.copyPending(&im));
    im.shrinking = false;
    try testing.expect(!images.copyPending(&im));
    try testing.expect(card.previewUnavailable(.ready, big, 0, images.copyPending(&im)));
}

test "activity card breaker a short middle cut keeps three start characters before the extension" {
    // Breaker (AC-B15): the extension takes the end only when the start can
    // still keep three characters (`n >= ext + 3`); with five or six kept,
    // ".png" doesn't fit whole and the start keeps its share.
    const plan = @import("view_tool_rows.zig").middlePlan;
    try testing.expectEqual(@as(usize, 3), plan(5, 4).head);
    try testing.expectEqual(@as(usize, 2), plan(5, 4).tail);
    try testing.expectEqual(@as(usize, 4), plan(6, 4).head);
    try testing.expectEqual(@as(usize, 3), plan(7, 4).head);
    try testing.expectEqual(@as(usize, 4), plan(7, 4).tail);
}

test "activity card rule an original is drawn directly only when small in bytes and in pixels" {
    // Added by the implementer for the breaker's AC-B10 (AC-G8).
    const O = card.Original;
    const small = card.thumb_inline_max;
    try testing.expect(card.drawsDirectly(O{ .len = 548, .longest = 240 }));
    try testing.expect(card.drawsDirectly(O{ .len = small, .longest = card.direct_max_side }));
    // Large in pixels only, in bytes only, or of unknown size: never.
    try testing.expect(!card.drawsDirectly(O{ .len = 8229, .longest = card.direct_max_side + 1 }));
    try testing.expect(!card.drawsDirectly(O{ .len = small + 1, .longest = 240 }));
    try testing.expect(!card.drawsDirectly(O{ .len = 548, .longest = null }));
    try testing.expect(!card.drawsDirectly(O{ .len = 0, .longest = 240 }));
    // Read from the header: the 8 KB, 8192 × 8192 fixture is large.
    const huge = @embedFile("huge-dimension-fixture.png");
    const o = card.original(huge);
    try testing.expectEqual(@as(?u32, 8192), o.longest);
    try testing.expect(o.len <= small and !card.drawsDirectly(o));
    try testing.expect(card.needsCopy(huge));
    try testing.expect(!card.needsCopy(@embedFile("reply-image-fixture.png")));
    // Bytes that aren't a picture get no copy.
    try testing.expect(!card.needsCopy("synthetic bytes that are not a picture"));
    // The thumbnail, the inline picture and the can't-preview line follow it.
    try testing.expectEqual(card.ThumbSource.none, card.thumbSourceFor(.ready, o, 0));
    try testing.expectEqual(card.ThumbSource.preview, card.thumbSourceFor(.ready, o, 4096));
    try testing.expectEqual(card.PreviewSource.none, card.previewSourceFor(.ready, o, 0));
    try testing.expectEqual(card.PreviewSource.large, card.previewSourceFor(.ready, o, 4096));
    try testing.expect(card.previewUnavailableFor(.ready, o, 0, false));
    try testing.expect(!card.previewUnavailableFor(.ready, o, 0, true));
    try testing.expectEqual(@as(u32, 4096), card.direct_max_side);
}

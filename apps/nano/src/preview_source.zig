//! Turn untrusted development metadata into a project-relative editor target.
//! File access remains with the chat's workspace editor, on explicit request.
const std = @import("std");

pub const source_js =
    \\  // Read development metadata only on the pick, never on pointer movement.
    \\  // A component fiber's own source is its caller, not its definition.
    \\  const sourceFor = (el) => {
    \\    try {
    \\      const source = (file, line, column) => {
    \\        if (typeof file !== 'string' || !file || file.length > 4096) return;
    \\        return {file, line: Number(line) || undefined, column: Number(column) || undefined};
    \\      };
    \\      const data = el.closest('[data-source-file]')?.dataset;
    \\      if (data) return source(data.sourceFile, data.sourceLine, data.sourceColumn);
    \\      const key = Object.keys(el).find(k => k.startsWith('__reactFiber$') || k.startsWith('__reactInternalInstance$'));
    \\      const fiber = key && el[key];
    \\      const debug = fiber?._debugSource || fiber?.memoizedProps?.__source;
    \\      if (debug?.fileName) return source(debug.fileName, debug.lineNumber, debug.columnNumber);
    \\      // In React 19 + Vite the stack can name the original module, but
    \\      // its positions are in transformed code. Never invent a line number.
    \\      const stack = fiber?._debugStack?.stack;
    \\      if (typeof stack === 'string') for (const frame of stack.split('\n', 12)) {
    \\        const match = frame.match(/(https?:\/\/[^\s)]+):\d+:\d+\)?$/);
    \\        if (!match) continue;
    \\        const url = new URL(match[1]);
    \\        if (url.origin === location.origin && /^\/src\/.+\.[jt]sx?$/.test(url.pathname)) return source(url.pathname.slice(1));
    \\      }
    \\      const vue = el.__vueParentComponent?.type;
    \\      if (vue?.__file) return source(vue.__file);
    \\      const loc = el.__svelte_meta?.loc;
    \\      if (loc?.file) return source(loc.file, loc.line);
    \\    } catch (_) {}
    \\  };
;

pub const Location = struct {
    path: []const u8,
    line: ?u32 = null,
    column: ?u32 = null,

    pub fn label(loc: Location, arena: std.mem.Allocator) ![]const u8 {
        const line = loc.line orelse return loc.path;
        if (loc.column) |col| return std.fmt.allocPrint(arena, "{s}:{d}:{d}", .{ loc.path, line, col });
        return std.fmt.allocPrint(arena, "{s}:{d}", .{ loc.path, line });
    }
};

pub fn resolve(arena: std.mem.Allocator, root: []const u8, source: std.json.Value) ?Location {
    if (source != .object) return null;
    const file = source.object.get("file") orelse return null;
    if (file != .string or file.string.len > 4096) return null;
    if (std.mem.indexOfAny(u8, file.string, "`?#%") != null or std.mem.indexOf(u8, file.string, "//") != null) return null;
    const utf8 = std.unicode.Utf8View.init(file.string) catch return null;
    var chars = utf8.iterator();
    while (chars.nextCodepoint()) |ch| switch (ch) {
        0...31, 127...159, 0x2028...0x202e, 0x2066...0x2069 => return null,
        else => {},
    };

    // workspacePath collapses internal parent segments; reject them first.
    var parts = std.mem.tokenizeAny(u8, file.string, "/\\");
    while (parts.next()) |part| {
        if (std.mem.eql(u8, part, "..") or std.ascii.eqlIgnoreCase(part, "node_modules") or
            std.ascii.eqlIgnoreCase(part, "bower_components") or std.ascii.eqlIgnoreCase(part, "vendor")) return null;
    }
    const path = @import("tool_rows.zig").workspacePath(arena, root, file.string) orelse return null;
    if (!@import("app_file_editor.zig").validPath(path)) return null;
    const line = coordinate(source.object.get("line"));
    const ext = std.fs.path.extension(path);
    for ([_][]const u8{ ".tsx", ".jsx", ".js", ".ts", ".mjs", ".cjs", ".mts", ".cts", ".vue", ".svelte", ".astro", ".html", ".htm" }) |allowed| {
        if (std.ascii.eqlIgnoreCase(ext, allowed)) return .{
            .path = path,
            .line = line,
            .column = if (line != null) coordinate(source.object.get("column")) else null,
        };
    }
    return null;
}

fn coordinate(value: ?std.json.Value) ?u32 {
    const n = value orelse return null;
    if (n != .integer or n.integer <= 0) return null;
    return std.math.cast(u32, n.integer);
}

pub fn lineRange(text: []const u8, line: u32) ?[2]usize {
    if (line == 0) return null;
    var start: usize = 0;
    var remaining = line - 1;
    while (remaining > 0) : (remaining -= 1) {
        start = (std.mem.indexOfScalarPos(u8, text, start, '\n') orelse return null) + 1;
    }
    const end = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
    return .{ start, if (end > start and text[end - 1] == '\r') end - 1 else end };
}

test "preview source rule: relative web components preserve optional coordinates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = try std.json.parseFromSliceLeaky(std.json.Value, a,
        \\{"file":"./src/Button.tsx","line":37,"column":8}
    , .{});
    const button = resolve(a, "/project", source) orelse return error.MissingButtonSource;
    try std.testing.expectEqualStrings("src/Button.tsx", button.path);
    try std.testing.expectEqual(@as(?u32, 37), button.line);
    try std.testing.expectEqual(@as(?u32, 8), button.column);

    inline for (.{ "jsx", "js", "ts", "mjs", "vue", "svelte", "astro", "html" }) |ext| {
        const path = "src/Card." ++ ext;
        const card = try std.json.parseFromSliceLeaky(std.json.Value, a, "{\"file\":\"" ++ path ++ "\"}", .{});
        const location = resolve(a, "/project", card) orelse return error.MissingCardSource;
        try std.testing.expectEqualStrings(path, location.path);
        try std.testing.expect(location.line == null and location.column == null);
    }
}

test "preview source rule: only checkout source files become editor targets" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "/project-other/src/App.vue",           "/outside/App.vue",                "../App.vue",              "src/../App.vue",
        "/project/../App.vue",                  "https://example.invalid/App.vue", "file:///project/App.vue", "webpack:///src/App.vue",
        "src/Bad\tName.vue",                    "src/Bad\nName.vue",               "src/Bad\x00Name.vue",     "node_modules/pkg/App.vue",
        "/project/ui/node_modules/pkg/App.vue", ".git/App.vue",                    "src/App.vue.png",         "README.md",
        ".env",                                 "",
    }) |path| {
        var source = try std.json.parseFromSliceLeaky(std.json.Value, a, "{}", .{});
        try source.object.put(a, "file", .{ .string = path });
        try std.testing.expect(resolve(a, "/project", source) == null);
    }
    const source = try std.json.parseFromSliceLeaky(std.json.Value, a,
        \\{"file":"/project/src/App.vue","line":1}
    , .{});
    const app = resolve(a, "/project", source) orelse return error.MissingCheckoutSource;
    try std.testing.expectEqualStrings("src/App.vue", app.path);
    try std.testing.expectEqual(@as(?u32, 1), app.line);
    try std.testing.expect(app.column == null);
}

test "preview source rule: reject Unicode control characters in component names" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = try std.json.parseFromSliceLeaky(std.json.Value, a,
        \\{"file":"src/Bad\u0085Name.vue"}
    , .{});
    try std.testing.expect(resolve(a, "/project", source) == null);
}

test "preview source rule: one-based line ranges count UTF-8 bytes and never clamp" {
    const text = "é\n🦊!\n\nend";
    try std.testing.expect(lineRange(text, 0) == null);
    try std.testing.expect(lineRange(text, 5) == null);
    try std.testing.expectEqual(@as(?[2]usize, .{ 0, 2 }), lineRange(text, 1));
    try std.testing.expectEqual(@as(?[2]usize, .{ 3, 8 }), lineRange(text, 2));
    try std.testing.expectEqual(@as(?[2]usize, .{ 9, 9 }), lineRange(text, 3));
    try std.testing.expectEqual(@as(?[2]usize, .{ 10, 13 }), lineRange(text, 4));
}

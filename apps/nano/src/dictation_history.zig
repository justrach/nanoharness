//! Past system-wide dictations: pasted text, original text when replacements
//! or translation changed it, timestamp, audio duration, model, and latency.
//! Stored as newline-delimited JSON inside the app's data folder.
//!
//! Ported from nanowhisper's `history.zig` (MIT, Copyright (c) 2026 justrach).
const std = @import("std");

pub const Stats = struct {
    total_sessions: u64 = 0,
    total_words: u64 = 0,
    total_seconds: f64 = 0,
    translated_count: u64 = 0,
    estimated_minutes_saved: f64 = 0,
    active_days: u64 = 0,
    current_streak_days: u64 = 0,
};

fn countWords(text: []const u8) u64 {
    var words: u64 = 0;
    var in_word = false;
    for (text) |c| {
        const ws = c == ' ' or c == '\t' or c == '\n' or c == '\r';
        if (ws) {
            in_word = false;
        } else if (!in_word) {
            in_word = true;
            words += 1;
        }
    }
    return words;
}

fn containsDay(sorted_days: []const i64, day: i64) bool {
    var lo: usize = 0;
    var hi: usize = sorted_days.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (sorted_days[mid] == day) return true;
        if (sorted_days[mid] < day) lo = mid + 1 else hi = mid;
    }
    return false;
}

fn writeCsvField(w: anytype, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |c| {
        if (c == '"') try w.writeAll("\"\"") else try w.writeByte(c);
    }
    try w.writeByte('"');
}

pub const Entry = struct {
    id: u64 = 0,
    /// Seconds since 1970.
    at: i64 = 0,
    /// As pasted.
    text: []const u8 = "",
    /// As first transcribed, when tidying/replacements/translation changed it.
    raw: []const u8 = "",
    /// How long the take was.
    seconds: f32 = 0,
    /// From release to paste/delivery, in milliseconds.
    ms: u32 = 0,
    model: []const u8 = "",
};

/// The most entries kept, whatever the retention.
pub const max_entries = 10_000;

/// Retention presets matching Settings › Agents.
pub const Retention = enum {
    forever,
    day,
    week,
    off,

    pub const labels = [_][]const u8{ "Forever", "24 hours", "7 days", "Off" };

    pub fn key(r: Retention) []const u8 {
        return @tagName(r);
    }

    pub fn fromKey(raw: ?[]const u8) Retention {
        return std.meta.stringToEnum(Retention, raw orelse return .forever) orelse .forever;
    }

    pub fn seconds(r: Retention) ?i64 {
        return switch (r) {
            .forever => null,
            .day => 24 * 3600,
            .week => 7 * 24 * 3600,
            .off => 0,
        };
    }
};

pub const History = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// The file; null keeps history in memory only (tests).
    path: ?[]u8 = null,
    /// Oldest first. Each entry's strings are its own.
    entries: std.ArrayList(Entry) = .empty,
    next_id: u64 = 1,
    /// Bumped on every mutation so UI caches invalidate cleanly.
    revision: u64 = 0,

    pub fn open(gpa: std.mem.Allocator, io: std.Io, path: ?[]const u8, now: i64, keep: ?i64) History {
        var h: History = .{ .gpa = gpa, .io = io };
        const p = path orelse return h;
        h.path = gpa.dupe(u8, p) catch return h;
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(64 << 20)) catch return h;
        defer gpa.free(bytes);
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const parsed = std.json.parseFromSlice(Entry, gpa, line, .{ .ignore_unknown_fields = true }) catch continue;
            defer parsed.deinit();
            h.store(parsed.value) catch break;
        }
        if (h.prune(now, keep)) h.rewrite();
        return h;
    }

    pub fn deinit(h: *History) void {
        for (h.entries.items) |e| h.free(e);
        h.entries.deinit(h.gpa);
        if (h.path) |p| h.gpa.free(p);
    }

    pub fn add(h: *History, entry: Entry, now: i64, keep: ?i64) void {
        if (keep != null and keep.? == 0) {
            if (h.entries.items.len > 0) h.clear();
            return;
        }
        var e = entry;
        e.at = now;
        h.store(e) catch return;
        if (h.prune(now, keep)) h.rewrite() else h.append(h.entries.items[h.entries.items.len - 1]);
    }

    pub fn remove(h: *History, id: u64) void {
        for (h.entries.items, 0..) |e, i| if (e.id == id) {
            h.free(h.entries.orderedRemove(i));
            h.revision += 1;
            h.rewrite();
            return;
        };
    }

    pub fn clear(h: *History) void {
        for (h.entries.items) |e| h.free(e);
        h.entries.clearRetainingCapacity();
        h.revision += 1;
        h.rewrite();
    }

    pub fn last(h: *const History) ?Entry {
        const n = h.entries.items.len;
        return if (n > 0) h.entries.items[n - 1] else null;
    }

    pub fn find(h: *const History, id: u64) ?Entry {
        for (h.entries.items) |e| if (e.id == id) return e;
        return null;
    }

    /// Entries containing `query` (case-insensitive), newest first, as indices into `entries`.
    pub fn search(h: *const History, gpa: std.mem.Allocator, query: []const u8, out: *std.ArrayList(u32)) !void {
        out.clearRetainingCapacity();
        const q = std.mem.trim(u8, query, " ");
        var i = h.entries.items.len;
        while (i > 0) {
            i -= 1;
            if (q.len == 0 or std.ascii.findIgnoreCasePos(h.entries.items[i].text, 0, q) != null) {
                try out.append(gpa, @intCast(i));
            }
        }
    }

    pub fn computeStats(h: *const History, now: i64) Stats {
        var st: Stats = .{};
        var days: std.ArrayList(i64) = .empty;
        defer days.deinit(h.gpa);

        for (h.entries.items) |e| {
            st.total_sessions += 1;
            st.total_words += countWords(e.text);
            st.total_seconds += @as(f64, @floatCast(@max(@as(f32, 0), e.seconds)));
            if (e.raw.len > 0 and !std.mem.eql(u8, e.raw, e.text)) {
                st.translated_count += 1;
            }
            if (e.at > 0) {
                days.append(h.gpa, @divFloor(e.at, 86400)) catch {};
            }
        }

        st.estimated_minutes_saved = @as(f64, @floatFromInt(st.total_words)) * (1.0 / 38.0 - 1.0 / 140.0);

        if (days.items.len > 0) {
            std.mem.sort(i64, days.items, {}, std.sort.asc(i64));
            var unique: usize = 0;
            for (days.items) |d| {
                if (unique == 0 or days.items[unique - 1] != d) {
                    days.items[unique] = d;
                    unique += 1;
                }
            }
            const uniq = days.items[0..unique];
            st.active_days = uniq.len;

            const today = @divFloor(@max(now, 0), 86400);
            var cursor = if (containsDay(uniq, today)) today else today - 1;
            while (cursor >= 0 and containsDay(uniq, cursor)) {
                st.current_streak_days += 1;
                cursor -= 1;
            }
        }

        return st;
    }

    pub fn exportStatsJsonAlloc(h: *const History, gpa: std.mem.Allocator, now: i64) ![]u8 {
        const st = h.computeStats(now);
        const Payload = struct {
            schema_version: u32 = 1,
            updated_at: i64,
            total_sessions: u64,
            total_words: u64,
            total_seconds: f64,
            translated_count: u64,
            estimated_minutes_saved: f64,
            active_days: u64,
            current_streak_days: u64,
        };
        return std.json.Stringify.valueAlloc(gpa, Payload{
            .updated_at = now,
            .total_sessions = st.total_sessions,
            .total_words = st.total_words,
            .total_seconds = st.total_seconds,
            .translated_count = st.translated_count,
            .estimated_minutes_saved = st.estimated_minutes_saved,
            .active_days = st.active_days,
            .current_streak_days = st.current_streak_days,
        }, .{ .whitespace = .indent_2 });
    }

    pub fn exportStatsCsvAlloc(h: *const History, gpa: std.mem.Allocator) ![]u8 {
        var all: std.Io.Writer.Allocating = .init(gpa);
        errdefer all.deinit();
        try all.writer.writeAll("id,at,words,seconds,ms,translated,model,text\n");
        for (h.entries.items) |e| {
            const words = countWords(e.text);
            const translated: u8 = if (e.raw.len > 0 and !std.mem.eql(u8, e.raw, e.text)) 1 else 0;
            try all.writer.print("{d},{d},{d},{d:.2},{d},{d},", .{
                e.id,
                e.at,
                words,
                @max(@as(f32, 0), e.seconds),
                e.ms,
                translated,
            });
            try writeCsvField(&all.writer, e.model);
            try all.writer.writeByte(',');
            try writeCsvField(&all.writer, e.text);
            try all.writer.writeByte('\n');
        }
        return all.toOwnedSlice();
    }

    pub fn exportMarkdownSummaryAlloc(h: *const History, gpa: std.mem.Allocator, now: i64) ![]u8 {
        const st = h.computeStats(now);
        return std.fmt.allocPrint(
            gpa,
            "# CodeGraff Dictation Stats\n\n- **Total words:** {d}\n- **Dictations:** {d} ({d}s audio, {d} translated)\n- **Active streak:** {d} day(s) across {d} active day(s)\n- **Estimated time saved:** {d:.1} min\n",
            .{
                st.total_words,
                st.total_sessions,
                @as(u64, @intFromFloat(@round(st.total_seconds))),
                st.translated_count,
                st.current_streak_days,
                st.active_days,
                st.estimated_minutes_saved,
            },
        );
    }

    pub fn writeBackupFiles(h: *const History, dir_path: []const u8, now: i64) !void {
        try std.Io.Dir.cwd().createDirPath(h.io, dir_path);
        const json_bytes = try h.exportStatsJsonAlloc(h.gpa, now);
        defer h.gpa.free(json_bytes);
        const csv_bytes = try h.exportStatsCsvAlloc(h.gpa);
        defer h.gpa.free(csv_bytes);

        const json_path = try std.fs.path.join(h.gpa, &.{ dir_path, "codegraff-dictation-stats.json" });
        defer h.gpa.free(json_path);
        const csv_path = try std.fs.path.join(h.gpa, &.{ dir_path, "codegraff-dictation-stats.csv" });
        defer h.gpa.free(csv_path);

        try std.Io.Dir.cwd().writeFile(h.io, .{ .sub_path = json_path, .data = json_bytes });
        try std.Io.Dir.cwd().writeFile(h.io, .{ .sub_path = csv_path, .data = csv_bytes });
    }

    fn prune(h: *History, now: i64, keep_seconds: ?i64) bool {
        var drop: usize = 0;
        if (keep_seconds) |k| {
            while (drop < h.entries.items.len and h.entries.items[drop].at < now - k) drop += 1;
        }
        if (h.entries.items.len - drop > max_entries) drop = h.entries.items.len - max_entries;
        if (drop == 0) return false;
        for (h.entries.items[0..drop]) |e| h.free(e);
        h.entries.replaceRangeAssumeCapacity(0, drop, &.{});
        h.revision += 1;
        return true;
    }

    fn store(h: *History, e: Entry) !void {
        var own = e;
        own.id = h.next_id;
        own.text = try h.gpa.dupe(u8, e.text);
        errdefer h.gpa.free(own.text);
        own.raw = try h.gpa.dupe(u8, e.raw);
        errdefer h.gpa.free(own.raw);
        own.model = try h.gpa.dupe(u8, e.model);
        errdefer h.gpa.free(own.model);
        try h.entries.append(h.gpa, own);
        h.next_id += 1;
        h.revision += 1;
    }

    fn free(h: *History, e: Entry) void {
        h.gpa.free(e.text);
        h.gpa.free(e.raw);
        h.gpa.free(e.model);
    }

    fn ensureParent(h: *History, p: []const u8) void {
        if (std.fs.path.dirname(p)) |dir| {
            std.Io.Dir.cwd().createDirPath(h.io, dir) catch {};
        }
    }

    fn append(h: *History, e: Entry) void {
        const p = h.path orelse return;
        h.ensureParent(p);
        const line = std.json.Stringify.valueAlloc(h.gpa, e, .{}) catch return;
        defer h.gpa.free(line);
        const f = std.Io.Dir.cwd().createFile(h.io, p, .{ .truncate = false }) catch return;
        defer f.close(h.io);
        var buf: [1024]u8 = undefined;
        var w = f.writer(h.io, &buf);
        w.seekTo(f.length(h.io) catch return) catch return;
        w.interface.print("{s}\n", .{line}) catch return;
        w.interface.flush() catch {};
    }

    fn rewrite(h: *History) void {
        const p = h.path orelse return;
        h.ensureParent(p);
        var all: std.Io.Writer.Allocating = .init(h.gpa);
        defer all.deinit();
        for (h.entries.items) |e| {
            std.json.Stringify.value(e, .{}, &all.writer) catch return;
            all.writer.writeByte('\n') catch return;
        }
        std.Io.Dir.cwd().writeFile(h.io, .{ .sub_path = p, .data = all.written() }) catch {};
    }
};

const testing = std.testing;

fn tmpFile(tmp: *std.testing.TmpDir, buf: []u8) ![]const u8 {
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    return std.fmt.bufPrint(buf, "{s}/history.jsonl", .{dir});
}

test "dictation history: persists across open and supports remove" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try tmpFile(&tmp, &buf);
    {
        var h = History.open(gpa, testing.io, path, 1000, null);
        defer h.deinit();
        h.add(.{ .text = "First \"quoted\" line", .raw = " first quoted line", .seconds = 2.5, .ms = 420, .model = "Cohere 2B" }, 1000, null);
        h.add(.{ .text = "Second\nline" }, 1060, null);
        try testing.expectEqual(@as(usize, 2), h.entries.items.len);
    }
    var h = History.open(gpa, testing.io, path, 2000, null);
    defer h.deinit();
    try testing.expectEqual(@as(usize, 2), h.entries.items.len);
    try testing.expectEqualStrings("First \"quoted\" line", h.entries.items[0].text);
    try testing.expectEqualStrings("Cohere 2B", h.entries.items[0].model);
    try testing.expectEqual(@as(u32, 420), h.entries.items[0].ms);
    try testing.expectEqualStrings("Second\nline", h.last().?.text);

    h.remove(h.entries.items[0].id);
    var again = History.open(gpa, testing.io, path, 2000, null);
    defer again.deinit();
    try testing.expectEqual(@as(usize, 1), again.entries.items.len);
}

test "dictation history: retention pruning and case-insensitive search" {
    const gpa = testing.allocator;
    var h = History.open(gpa, testing.io, null, 0, null);
    defer h.deinit();
    const day = Retention.day.seconds().?;
    h.add(.{ .text = "Email Sam about the Zig talk" }, 1, null);
    h.add(.{ .text = "Buy oat milk" }, 2, null);
    h.add(.{ .text = "zig build test passes" }, 3, null);
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(gpa);
    try h.search(gpa, "ZIG", &out);
    try testing.expectEqualSlices(u32, &.{ 2, 0 }, out.items);
    try h.search(gpa, "  ", &out);
    try testing.expectEqualSlices(u32, &.{ 2, 1, 0 }, out.items);

    h.add(.{ .text = "newest" }, day + 10, day);
    try testing.expectEqual(@as(usize, 1), h.entries.items.len);
    h.add(.{ .text = "unkept" }, day + 20, Retention.off.seconds());
    try testing.expectEqual(@as(usize, 0), h.entries.items.len);
}

test "dictation history: computeStats, exports, and writeBackupFiles" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", gpa);
    defer gpa.free(dir);

    var h = History.open(gpa, testing.io, null, 0, null);
    defer h.deinit();

    const day1: i64 = 20_000 * 86400 + 3600;
    const day2: i64 = 20_001 * 86400 + 3600;
    h.add(.{ .text = "Hello world from macOS", .raw = "", .seconds = 3.0, .ms = 120, .model = "Cohere Nano" }, day1, null);
    h.add(.{ .text = "Hola mundo", .raw = "Hello world", .seconds = 2.0, .ms = 140, .model = "Cohere 2B" }, day2, null);

    const st = h.computeStats(day2 + 60);
    try testing.expectEqual(@as(u64, 2), st.total_sessions);
    try testing.expectEqual(@as(u64, 6), st.total_words);
    try testing.expectEqual(@as(u64, 1), st.translated_count);
    try testing.expectEqual(@as(u64, 2), st.active_days);
    try testing.expectEqual(@as(u64, 2), st.current_streak_days);
    try testing.expect(st.estimated_minutes_saved > 0);

    try h.writeBackupFiles(dir, day2 + 60);
    const json_path = try std.fs.path.join(gpa, &.{ dir, "codegraff-dictation-stats.json" });
    defer gpa.free(json_path);
    const csv_path = try std.fs.path.join(gpa, &.{ dir, "codegraff-dictation-stats.csv" });
    defer gpa.free(csv_path);

    const json_data = try std.Io.Dir.cwd().readFileAlloc(testing.io, json_path, gpa, .limited(65536));
    defer gpa.free(json_data);
    try testing.expect(std.mem.indexOf(u8, json_data, "\"total_words\": 6") != null);

    const csv_data = try std.Io.Dir.cwd().readFileAlloc(testing.io, csv_path, gpa, .limited(65536));
    defer gpa.free(csv_data);
    try testing.expect(std.mem.indexOf(u8, csv_data, "id,at,words,seconds,ms,translated,model,text") != null);
    try testing.expect(std.mem.indexOf(u8, csv_data, "\"Hola mundo\"") != null);

    const md = try h.exportMarkdownSummaryAlloc(gpa, day2 + 60);
    defer gpa.free(md);
    try testing.expect(std.mem.indexOf(u8, md, "Total words:** 6") != null);
}

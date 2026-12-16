//! Rules for the Artifacts pane beside a chat: which parts of a transcript
//! are its items, what a generated page is called, what a live frame does to
//! the pane, and what the composer's pill says. Pure: no App, no engine, so
//! tests call every rule directly (`tests_artifact_viewer.zig`).
const std = @import("std");
const tr = @import("transcript.zig");
const art = @import("artifact_url.zig");
const Allocator = std.mem.Allocator;

pub const Kind = enum { hosted, page };

/// One thing the pane can show. Slices are borrowed from the transcript (or
/// the arena `collect` was given) and last until either changes.
pub const Item = struct {
    kind: Kind,
    /// The artifact id (hosted) or the 32-hex view id (page).
    key: []const u8,
    title: []const u8,
    /// "HTML", "SVG", "Markdown" (hosted) or "Page".
    format_label: []const u8,
    /// "private" or "public" as the transcript said; empty for a page.
    visibility: []const u8,
    /// Changes when the title, format, visibility or link changes, and when
    /// an `update_artifact` call for it finishes (`collect`'s `with_updates`).
    sig: u64,
};

pub const max_title_scan: usize = 64 * 1024;
pub const max_title_chars: usize = 200;
pub const untitled_hosted = "Interactive Artifact";

/// Page titles read once per view id and kept: a view's page never changes.
pub const TitleCache = struct {
    map: std.StringHashMapUnmanaged([]u8) = .empty,

    pub fn deinit(c: *TitleCache, gpa: Allocator) void {
        var it = c.map.iterator();
        while (it.next()) |kv| {
            gpa.free(kv.key_ptr.*);
            gpa.free(kv.value_ptr.*);
        }
        c.map.deinit(gpa);
        c.* = .{};
    }

    /// The title the page `id` was drawn with, from its call JSON; null when
    /// the page has none. Reads `call` the first time `id` is asked for.
    pub fn get(c: *TitleCache, gpa: Allocator, id: []const u8, call: []const u8) ?[]const u8 {
        if (c.map.get(id)) |kept| return if (kept.len == 0) null else kept;
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        const found = extractTitle(scratch.allocator(), call) catch return null;
        const text = gpa.dupe(u8, found orelse "") catch return null;
        const key = gpa.dupe(u8, id) catch {
            gpa.free(text);
            return null;
        };
        c.map.put(gpa, key, text) catch {
            gpa.free(text);
            gpa.free(key);
            return null;
        };
        return if (text.len == 0) null else text;
    }
};

pub fn formatLabel(fmt: []const u8) []const u8 {
    if (std.mem.eql(u8, fmt, "html")) return "HTML";
    if (std.mem.eql(u8, fmt, "svg")) return "SVG";
    if (std.mem.eql(u8, fmt, "markdown")) return "Markdown";
    return "Artifact";
}

pub fn hostedSig(title: []const u8, format: []const u8, visibility: []const u8, url: []const u8, updates: u32) u64 {
    var h = std.hash.Wyhash.init(0x4152_5449_4641_4354);
    for ([_][]const u8{ title, format, visibility, url }) |part| {
        h.update(std.mem.asBytes(&part.len));
        h.update(part);
    }
    h.update(std.mem.asBytes(&updates));
    return h.final();
}

pub fn pageSig(view_id: []const u8) u64 {
    return std.hash.Wyhash.hash(0x5041_4745, view_id);
}

const update_chip_suffix = " · update_artifact";

/// The artifact a finished `update_artifact` call changed: a resolved,
/// successful MCP tool part whose chip reads "<server> · update_artifact",
/// with the id from its input. Null for any other part.
pub fn updateTarget(p: *const tr.Part) ?[]const u8 {
    if (p.kind != .tool or !p.resolved or p.is_error) return null;
    if (!std.mem.endsWith(u8, p.text.items, update_chip_suffix)) return null;
    const call = p.invocation;
    const key = "\"artifactId\"";
    var i = (std.mem.indexOf(u8, call, key) orelse return null) + key.len;
    while (i < call.len and isJsonSpace(call[i])) i += 1;
    if (i >= call.len or call[i] != ':') return null;
    i += 1;
    while (i < call.len and isJsonSpace(call[i])) i += 1;
    if (i >= call.len or call[i] != '"') return null;
    i += 1;
    if (i + art.id_len + 1 > call.len) return null;
    const id = call[i..][0..art.id_len];
    if (call[i + art.id_len] != '"' or !art.isValidId(id)) return null;
    return id;
}

/// The chat's items in transcript order: hosted artifacts (deduplicated by
/// id, at the first position with the latest metadata) and generated HTML
/// pages. An MCP app's saved result is not an item. `with_updates` folds the
/// finished `update_artifact` calls into each hosted item's `sig`; the
/// composer's per-frame reading leaves them out. The result and the page
/// keys live in `arena`; titles and ids are borrowed from `entries`.
pub fn collect(arena: Allocator, gpa: Allocator, cache: *TitleCache, entries: []const tr.Entry, with_updates: bool) Allocator.Error![]Item {
    var updates: std.StringHashMapUnmanaged(u32) = .empty;
    if (with_updates) for (entries) |*e| for (e.parts.items) |*p| {
        const id = updateTarget(p) orelse continue;
        const slot = try updates.getOrPut(arena, id);
        slot.value_ptr.* = if (slot.found_existing) slot.value_ptr.* + 1 else 1;
    };
    var out: std.ArrayList(Item) = .empty;
    var pages: usize = 0;
    for (entries) |*e| for (e.parts.items) |*p| switch (p.kind) {
        .artifact => {
            if (!art.isValidId(p.artifact_id)) continue;
            const item: Item = .{
                .kind = .hosted,
                .key = p.artifact_id,
                .title = if (p.text.items.len > 0) p.text.items else untitled_hosted,
                .format_label = formatLabel(p.artifact_format),
                .visibility = p.artifact_visibility,
                .sig = hostedSig(p.text.items, p.artifact_format, p.artifact_visibility, p.artifact_url, updates.get(p.artifact_id) orelse 0),
            };
            if (indexOf(out.items, .hosted, p.artifact_id)) |at| out.items[at] = item else try out.append(arena, item);
        },
        .tool => if (p.saved_view) |view| if (view.kind == .html) {
            const key = try arena.dupe(u8, &view.id);
            if (indexOf(out.items, .page, key) != null) continue;
            pages += 1;
            const title = cache.get(gpa, key, p.invocation) orelse try std.fmt.allocPrint(arena, "Generated page {d}", .{pages});
            try out.append(arena, .{ .kind = .page, .key = key, .title = title, .format_label = "Page", .visibility = "", .sig = pageSig(key) });
        },
        else => {},
    };
    return out.items;
}

fn indexOf(items: []const Item, kind: Kind, key: []const u8) ?usize {
    for (items, 0..) |it, i| if (it.kind == kind and std.mem.eql(u8, it.key, key)) return i;
    return null;
}

/// The title in a page's call JSON: its `<title>`, else its first `<h1>`,
/// tags stripped, entities decoded, spaces collapsed, at most
/// `max_title_chars` characters. Reads at most `max_title_scan` bytes of the
/// page. Null when there is none.
pub fn extractTitle(arena: Allocator, call: []const u8) Allocator.Error!?[]const u8 {
    const html = (try pageHead(arena, call)) orelse return null;
    for ([_][]const u8{ "title", "h1" }) |name| {
        const inner = elementText(html, name) orelse continue;
        if (try plainText(arena, inner)) |text| return text;
    }
    return null;
}

fn isJsonSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

/// The page's markup, from the call's `input.html` string, JSON-decoded and
/// cut at `max_title_scan` bytes: a page of megabytes costs no more to name.
fn pageHead(arena: Allocator, call: []const u8) Allocator.Error!?[]const u8 {
    const key = "\"html\"";
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, call, from, key)) |at| {
        from = at + 1;
        var i = at + key.len;
        while (i < call.len and isJsonSpace(call[i])) i += 1;
        if (i >= call.len or call[i] != ':') continue;
        i += 1;
        while (i < call.len and isJsonSpace(call[i])) i += 1;
        if (i >= call.len or call[i] != '"') continue;
        return try decodeJsonString(arena, call[i + 1 ..], max_title_scan);
    }
    return null;
}

fn hex4(s: []const u8, at: usize) ?u16 {
    if (at + 4 > s.len) return null;
    var v: u16 = 0;
    for (s[at..][0..4]) |c| v = v * 16 + (std.fmt.charToDigit(c, 16) catch return null);
    return v;
}

/// The string that starts `s` (after its opening quote), up to its closing
/// quote or `limit` decoded bytes.
fn decodeJsonString(arena: Allocator, s: []const u8, limit: usize) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(arena, @min(s.len, limit) + 4);
    var i: usize = 0;
    while (i < s.len and out.items.len < limit) {
        const c = s[i];
        if (c == '"') break;
        i += 1;
        if (c != '\\') {
            try out.append(arena, c);
            continue;
        }
        if (i >= s.len) break;
        const e = s[i];
        i += 1;
        switch (e) {
            'n' => try out.append(arena, '\n'),
            't' => try out.append(arena, '\t'),
            'r' => try out.append(arena, '\r'),
            'b' => try out.append(arena, 8),
            'f' => try out.append(arena, 12),
            'u' => {
                const first = hex4(s, i) orelse {
                    try out.append(arena, 'u');
                    continue;
                };
                i += 4;
                var cp: u21 = first;
                if (first >= 0xD800 and first < 0xDC00) {
                    // A high surrogate takes the low one after it.
                    cp = 0xFFFD;
                    if (i + 6 <= s.len and s[i] == '\\' and s[i + 1] == 'u') {
                        if (hex4(s, i + 2)) |low| if (low >= 0xDC00 and low < 0xE000) {
                            cp = 0x10000 + ((@as(u21, first) - 0xD800) << 10) + (@as(u21, low) - 0xDC00);
                            i += 6;
                        };
                    }
                } else if (first >= 0xDC00 and first < 0xE000) cp = 0xFFFD;
                var buf: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &buf) catch 0;
                try out.appendSlice(arena, buf[0..n]);
            },
            else => try out.append(arena, e),
        }
    }
    return out.items;
}

/// Where the tag that opens at `lt` ends: its `>`, not one inside a quoted
/// attribute value. Null when it never ends.
fn tagEnd(html: []const u8, lt: usize) ?usize {
    var quote: u8 = 0;
    var i = lt + 1;
    while (i < html.len) : (i += 1) {
        const ch = html[i];
        if (quote != 0) {
            if (ch == quote) quote = 0;
        } else if (ch == '"' or ch == '\'') {
            quote = ch;
        } else if (ch == '>') return i;
    }
    return null;
}

/// What lies between `<name ...>` and `</name` in `html`: null when there is
/// no such element or it never closes.
fn elementText(html: []const u8, name: []const u8) ?[]const u8 {
    var from: usize = 0;
    while (std.mem.indexOfScalarPos(u8, html, from, '<')) |lt| {
        from = lt + 1;
        const rest = html[lt + 1 ..];
        if (rest.len <= name.len or !std.ascii.startsWithIgnoreCase(rest, name)) continue;
        // `<h10>` and `<titles>` are other elements.
        const after = rest[name.len];
        if (!(after == '>' or after == '/' or std.ascii.isWhitespace(after))) continue;
        const gt = tagEnd(html, lt) orelse return null;
        const start = gt + 1;
        var search = start;
        while (std.mem.indexOfPos(u8, html, search, "</")) |close| {
            search = close + 2;
            const tail = html[close + 2 ..];
            if (tail.len < name.len or !std.ascii.startsWithIgnoreCase(tail, name)) continue;
            if (tail.len == name.len or tail[name.len] == '>' or std.ascii.isWhitespace(tail[name.len])) return html[start..close];
        }
        return null;
    }
    return null;
}

/// `raw` as a person reads it on one line: tags dropped, entities decoded,
/// runs of space made one, the ends trimmed, at most `max_title_chars`
/// characters. Null when nothing is left, or the text is not UTF-8.
fn plainText(arena: Allocator, raw: []const u8) Allocator.Error!?[]const u8 {
    var bare: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '<') {
            // A tag that never ends ends the text.
            i = (tagEnd(raw, i) orelse break) + 1;
            continue;
        }
        try bare.append(arena, raw[i]);
        i += 1;
    }
    var plain: std.ArrayList(u8) = .empty;
    i = 0;
    while (i < bare.items.len) {
        if (bare.items[i] == '&') if (std.mem.indexOfScalarPos(u8, bare.items, i, ';')) |semi| if (semi - i <= 10) {
            if (entityValue(bare.items[i + 1 .. semi])) |cp| {
                var buf: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &buf) catch 0;
                if (n > 0) {
                    try plain.appendSlice(arena, buf[0..n]);
                    i = semi + 1;
                    continue;
                }
            }
        };
        try plain.append(arena, bare.items[i]);
        i += 1;
    }
    if (!std.unicode.utf8ValidateSlice(plain.items)) return null;
    var out: std.ArrayList(u8) = .empty;
    var chars: usize = 0;
    var gap = false;
    var it = std.unicode.Utf8View.initUnchecked(plain.items).iterator();
    while (it.nextCodepointSlice()) |cp| {
        if (cp.len == 1 and std.ascii.isWhitespace(cp[0])) {
            gap = out.items.len > 0;
            continue;
        }
        if (gap) {
            if (chars >= max_title_chars) break;
            try out.append(arena, ' ');
            chars += 1;
            gap = false;
        }
        if (chars >= max_title_chars) break;
        try out.appendSlice(arena, cp);
        chars += 1;
    }
    return if (out.items.len == 0) null else out.items;
}

fn entityValue(name: []const u8) ?u21 {
    if (name.len == 0) return null;
    if (name[0] == '#') {
        const digits = name[1..];
        const hex = digits.len > 0 and (digits[0] == 'x' or digits[0] == 'X');
        const cp = std.fmt.parseInt(u21, if (hex) digits[1..] else digits, if (hex) 16 else 10) catch return null;
        return if (std.unicode.utf8ValidCodepoint(cp)) cp else null;
    }
    const named = [_]struct { []const u8, u21 }{ .{ "amp", '&' }, .{ "lt", '<' }, .{ "gt", '>' }, .{ "quot", '"' }, .{ "apos", '\'' }, .{ "nbsp", ' ' } };
    for (named) |e| if (std.mem.eql(u8, name, e[0])) return e[1];
    return null;
}

/// "Generated page N" for the page that has no title of its own.
pub fn fallbackTitle(buf: []u8, ordinal: usize) []const u8 {
    return std.fmt.bufPrint(buf, "Generated page {d}", .{ordinal}) catch "Generated page";
}

/// What a live frame found for an item the pane already knew or not.
pub const Event = enum { created, updated_shown, updated_other };

/// Where the right pane stands for this chat.
pub const Pane = enum {
    /// The pane is closed.
    closed,
    /// Open, but none of this chat's tabs is active.
    empty,
    /// This chat's Artifacts tab is the active tab, and on screen.
    viewer,
    /// Open on another tab (the person's pick), or covered by Settings.
    other,
};

pub const Action = enum {
    /// Nothing to do.
    none,
    /// Remember that the person hasn't seen it.
    mark_unseen,
    /// Keep an Artifacts tab behind the active one, on the item, unseen.
    background_unseen,
    /// Open the pane on the Artifacts tab, showing the item.
    open_and_show,
    /// The active Artifacts tab switches to the item.
    show,
    /// The shown item changed: load it again, in place.
    refresh,
};

/// An item the frame has seen before is an update when its signature moved,
/// and nothing when it didn't; one it has not seen is new.
pub fn classify(prev: ?u64, sig: u64, shown: bool) ?Event {
    const before = prev orelse return .created;
    if (before == sig) return null;
    return if (shown) .updated_shown else .updated_other;
}

/// The behaviour table: what a live frame's event does to the pane.
pub fn decide(ev: Event, pane: Pane, following: bool) Action {
    return switch (ev) {
        .created => switch (pane) {
            .closed, .empty => .open_and_show,
            .viewer => if (following) .show else .mark_unseen,
            .other => .background_unseen,
        },
        .updated_shown => if (pane == .viewer) .refresh else .mark_unseen,
        .updated_other => if (pane == .viewer and following) .show else .mark_unseen,
    };
}

pub const pill_min_footer_w: f32 = 260;

/// The pill's words: the item's title for one item, a count for several.
pub fn pillLabel(buf: []u8, count: usize, latest_title: []const u8) []const u8 {
    if (count == 0) return "";
    if (count == 1) return latest_title;
    return std.fmt.bufPrint(buf, "{d} artifacts", .{count}) catch "artifacts";
}

/// The pill shows with an item to open and room beside the model chip.
pub fn pillShown(count: usize, footer_w: f32) bool {
    return count > 0 and footer_w >= pill_min_footer_w;
}

/// Under the header's switcher: "HTML · Private", "Generated page · On this
/// computer".
pub fn caption(buf: []u8, item: Item, public: bool) []const u8 {
    return switch (item.kind) {
        .page => "Generated page · On this computer",
        .hosted => std.fmt.bufPrint(buf, "{s} · {s}", .{ item.format_label, if (public) "Public" else "Private" }) catch item.format_label,
    };
}

//! Fetches, validates, and caches brand logos from MCP server URLs/origins.
//! HTTP/HTTPS MCP servers derive safe HTTPS-only icon candidates from their
//! origin (`apple-touch-icon.png`, `favicon.ico`, registrable domain icons, and
//! a 64px favicon fallback), caching hits on disk under `{data_dir}/cache/mcp-logos`.
//! Non-URL / stdio servers and offline fallbacks use deterministic hues.
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("nanoui").ui;
const objc = if (builtin.os.tag == .macos) @import("nanoui").objc else struct {};
const alloc = std.heap.page_allocator;

pub const max_entries = 64;
const max_parallel = 4;
pub const max_bytes: usize = 512 * 1024;
const timeout_seconds = 8;
const max_redirects = 3;

var active: std.atomic.Value(usize) = .init(0);

pub const Format = enum(u8) { raster, svg };

pub const Entry = struct {
    refs: std.atomic.Value(usize) = .init(1),
    status: std.atomic.Value(Status) = .init(.queued),
    origin: []u8,
    host: []u8,
    cache_dir: ?[]u8 = null,
    bytes: []u8 = &.{},
    format: Format = .raster,
    hash: u64 = 0,

    pub const Status = enum(u8) { queued, loading, ready, failed };

    fn release(e: *Entry) void {
        if (e.refs.fetchSub(1, .acq_rel) != 1) return;
        alloc.free(e.origin);
        alloc.free(e.host);
        if (e.cache_dir) |d| alloc.free(d);
        alloc.free(e.bytes);
        alloc.destroy(e);
    }

    pub fn drawBytes(e: *const Entry) []const u8 {
        const portable = !(builtin.os.tag == .macos or builtin.os.tag == .ios);
        if (portable and e.format == .raster and isIco(e.bytes)) {
            if (extractPngFromIco(e.bytes)) |png| return png;
        }
        return e.bytes;
    }

    fn start(e: *Entry, io: std.Io) void {
        if (e.status.load(.acquire) != .queued) return;
        const running = active.fetchAdd(1, .acq_rel);
        if (running >= max_parallel) {
            _ = active.fetchSub(1, .acq_rel);
            return;
        }
        e.status.store(.loading, .release);
        _ = e.refs.fetchAdd(1, .monotonic);
        const thread = std.Thread.spawn(.{}, work, .{ e, io }) catch {
            _ = active.fetchSub(1, .acq_rel);
            e.status.store(.failed, .release);
            e.release();
            return;
        };
        thread.detach();
    }

    fn work(e: *Entry, io: std.Io) void {
        defer e.release();
        defer _ = active.fetchSub(1, .acq_rel);
        var url_bufs: [5][256]u8 = undefined;
        const urls = candidateUrls(&url_bufs, e.host);
        for (urls) |url| {
            const bytes = fetchUrl(alloc, io, url) catch continue;
            if (e.complete(bytes)) {
                if (e.cache_dir) |dir| writeDiskCache(io, dir, e.host, e.bytes, e.format);
                return;
            }
        }
        e.status.store(.failed, .release);
    }

    fn complete(e: *Entry, bytes: []u8) bool {
        const fmt = detectFormat(bytes) orelse {
            alloc.free(bytes);
            return false;
        };
        const portable = !(builtin.os.tag == .macos or builtin.os.tag == .ios);
        if (portable and fmt == .raster) {
            if (isIco(bytes) and extractPngFromIco(bytes) == null) {
                alloc.free(bytes);
                return false;
            }
            if (bytes.len >= 12 and std.mem.eql(u8, bytes[0..4], "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP")) {
                alloc.free(bytes);
                return false;
            }
        }
        e.bytes = bytes;
        e.format = fmt;
        e.hash = std.hash.Wyhash.hash(0, bytes);
        e.status.store(.ready, .release);
        return true;
    }
};

pub const Cache = struct {
    entries: [max_entries]?*Entry = @splat(null),
    cache_dir: ?[]u8 = null,

    pub fn deinit(c: *Cache) void {
        for (&c.entries) |*slot| {
            if (slot.*) |e| e.release();
            slot.* = null;
        }
        if (c.cache_dir) |d| alloc.free(d);
        c.cache_dir = null;
    }

    pub fn setDataDir(c: *Cache, data_dir: ?[]const u8) void {
        const dir = data_dir orelse return;
        if (dir.len == 0 or c.cache_dir != null) return;
        c.cache_dir = std.fs.path.join(alloc, &.{ dir, "cache", "mcp-logos" }) catch null;
    }

    pub fn get(c: *Cache, io: std.Io, origin: []const u8, network: bool) ?*Entry {
        const host = extractHost(origin) orelse return null;
        for (c.entries) |slot| if (slot) |e| {
            if (std.mem.eql(u8, e.origin, origin)) {
                if (network) e.start(io);
                return e;
            }
        };
        for (&c.entries) |*slot| if (slot.* == null) {
            const e = alloc.create(Entry) catch return null;
            const owned_origin = alloc.dupe(u8, origin) catch {
                alloc.destroy(e);
                return null;
            };
            const owned_host = alloc.dupe(u8, host) catch {
                alloc.free(owned_origin);
                alloc.destroy(e);
                return null;
            };
            const owned_dir = if (c.cache_dir) |d| alloc.dupe(u8, d) catch null else null;
            e.* = .{
                .origin = owned_origin,
                .host = owned_host,
                .cache_dir = owned_dir,
            };
            if (c.cache_dir) |dir| {
                if (readDiskCache(io, dir, host)) |cached| {
                    _ = e.complete(cached);
                }
            }
            slot.* = e;
            if (network and e.status.load(.acquire) == .queued) e.start(io);
            return e;
        };
        return null;
    }

    pub fn seed(c: *Cache, origin: []const u8, bytes: []const u8) !void {
        if (!builtin.is_test) return error.TestOnly;
        const e = c.get(std.testing.io, origin, false) orelse return error.InvalidOrigin;
        if (e.status.load(.acquire) == .ready) return;
        if (!e.complete(try alloc.dupe(u8, bytes))) return error.InvalidImage;
    }
};

/// Deterministic palette for fallback monograms when an MCP server is
/// stdio-based, offline, or provides no favicon.
pub fn hueForName(name: []const u8, dark: bool) ui.Color {
    const light_hues = [_]ui.Color{
        .hex(0x7c3aed), // violet
        .hex(0x2563eb), // blue
        .hex(0x0d9488), // teal
        .hex(0xd97706), // amber
        .hex(0xe11d48), // rose
        .hex(0x4f46e5), // indigo
        .hex(0x059669), // emerald
        .hex(0xea580c), // orange
    };
    const dark_hues = [_]ui.Color{
        .hex(0xa78bfa), // violet
        .hex(0x60a5fa), // blue
        .hex(0x2dd4bf), // teal
        .hex(0xfbbf24), // amber
        .hex(0xfb7185), // rose
        .hex(0x818cf8), // indigo
        .hex(0x34d399), // emerald
        .hex(0xfb923c), // orange
    };
    var sum: usize = 0;
    for (name) |ch| sum +%= std.ascii.toLower(ch);
    const palette = if (dark) dark_hues else light_hues;
    return palette[sum % palette.len];
}

/// Extracts a safe public hostname from an MCP origin (full URL or bare domain).
/// Rejects stdio command names without dots, localhost, `.local`, and IP literals.
pub fn extractHost(origin: []const u8) ?[]const u8 {
    var rest = std.mem.trim(u8, origin, " \t\r\n");
    if (rest.len == 0 or rest.len > 512) return null;
    for (rest) |ch| if (ch <= 0x20 or ch == 0x7f or ch == '\\') return null;
    if (std.mem.indexOf(u8, rest, "://")) |sep| {
        const scheme = rest[0..sep];
        if (!std.ascii.eqlIgnoreCase(scheme, "https") and !std.ascii.eqlIgnoreCase(scheme, "http")) return null;
        rest = rest[sep + 3 ..];
    }
    if (std.mem.indexOfAny(u8, rest, "/?#")) |cut| rest = rest[0..cut];
    if (std.mem.lastIndexOfScalar(u8, rest, '@')) |at| rest = rest[at + 1 ..];
    if (rest.len == 0 or rest[0] == '[') return null; // IPv6 literal
    if (std.mem.lastIndexOfScalar(u8, rest, ':')) |colon| {
        // Reject explicit port literals with non-digits, strip numeric port.
        const port_str = rest[colon + 1 ..];
        if (port_str.len == 0) return null;
        for (port_str) |ch| if (!std.ascii.isDigit(ch)) return null;
        rest = rest[0..colon];
    }
    rest = std.mem.trimEnd(u8, rest, ".");
    if (rest.len == 0 or rest.len > 253) return null;
    if (rest[0] == '.' or std.mem.indexOf(u8, rest, "..") != null) return null;
    if (std.mem.indexOfScalar(u8, rest, '.') == null) return null;
    for (rest) |ch| {
        if (!(std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '-')) return null;
    }
    if (isDisallowedHost(rest)) return null;
    return rest;
}

fn isDisallowedHost(host: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(host, "localhost") or
        endsWithIgnoreCase(host, ".localhost") or
        endsWithIgnoreCase(host, ".local") or
        endsWithIgnoreCase(host, ".internal") or
        endsWithIgnoreCase(host, ".lan"))
        return true;
    // Reject IPv4 dotted quads (all labels numeric or 4 numeric octets).
    var all_numeric = true;
    for (host) |ch| {
        if (ch != '.' and !std.ascii.isDigit(ch)) {
            all_numeric = false;
            break;
        }
    }
    return all_numeric;
}

fn endsWithIgnoreCase(haystack: []const u8, suffix: []const u8) bool {
    if (haystack.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[haystack.len - suffix.len ..], suffix);
}

/// Returns the registrable domain for `host` (e.g. `mcp.linear.app` -> `linear.app`,
/// `api.foo.co.uk` -> `foo.co.uk`).
pub fn registrableDomain(host: []const u8) ?[]const u8 {
    var starts: [16]usize = undefined;
    var ends: [16]usize = undefined;
    var count: usize = 0;
    var it = std.mem.splitScalar(u8, host, '.');
    var pos: usize = 0;
    while (it.next()) |seg| {
        if (seg.len == 0) return null;
        if (count >= starts.len) return host;
        starts[count] = pos;
        ends[count] = pos + seg.len;
        count += 1;
        pos += seg.len + 1;
    }
    if (count <= 2) return host;
    const tld_pair = host[starts[count - 2]..ends[count - 1]];
    const two_part_suffixes = [_][]const u8{
        "co.uk",  "org.uk", "ac.uk",  "gov.uk",
        "com.au", "net.au", "org.au", "co.jp",
        "ne.jp",  "or.jp",  "com.br", "com.sg",
        "co.kr",  "co.nz",  "co.za",  "co.in",
        "com.mx", "com.cn",
    };
    for (two_part_suffixes) |s| {
        if (std.ascii.eqlIgnoreCase(tld_pair, s)) {
            return if (count >= 3) host[starts[count - 3]..ends[count - 1]] else host;
        }
    }
    return host[starts[count - 2]..ends[count - 1]];
}

/// Builds prioritized HTTPS-only logo URL candidates into `buf`.
pub fn candidateUrls(buf: *[5][256]u8, host: []const u8) []const []const u8 {
    return candidateUrlsInner(buf, host);
}

fn candidateUrlsInner(buf: *[5][256]u8, host: []const u8) []const []const u8 {
    const holder = struct {
        threadlocal var slices: [5][]const u8 = undefined;
    };
    var n: usize = 0;
    if (std.fmt.bufPrint(&buf[n], "https://{s}/apple-touch-icon.png", .{host})) |s| {
        holder.slices[n] = s;
        n += 1;
    } else |_| {}
    if (std.fmt.bufPrint(&buf[n], "https://{s}/favicon.ico", .{host})) |s| {
        holder.slices[n] = s;
        n += 1;
    } else |_| {}
    const root = registrableDomain(host) orelse host;
    if (!std.ascii.eqlIgnoreCase(root, host)) {
        if (std.fmt.bufPrint(&buf[n], "https://{s}/apple-touch-icon.png", .{root})) |s| {
            holder.slices[n] = s;
            n += 1;
        } else |_| {}
        if (std.fmt.bufPrint(&buf[n], "https://{s}/favicon.ico", .{root})) |s| {
            holder.slices[n] = s;
            n += 1;
        } else |_| {}
    }
    if (std.fmt.bufPrint(&buf[n], "https://www.google.com/s2/favicons?domain={s}&sz=64", .{root})) |s| {
        holder.slices[n] = s;
        n += 1;
    } else |_| {}
    return holder.slices[0..n];
}

pub fn isIco(bytes: []const u8) bool {
    return bytes.len >= 6 and bytes[0] == 0 and bytes[1] == 0 and bytes[2] == 1 and bytes[3] == 0;
}

pub fn detectFormat(bytes: []const u8) ?Format {
    if (bytes.len == 0 or bytes.len > max_bytes) return null;
    if (std.mem.startsWith(u8, bytes, "\x89PNG\r\n\x1a\n")) return .raster;
    if (std.mem.startsWith(u8, bytes, "\xff\xd8\xff")) return .raster;
    if (std.mem.startsWith(u8, bytes, "GIF87a") or std.mem.startsWith(u8, bytes, "GIF89a")) return .raster;
    if (bytes.len >= 12 and std.mem.eql(u8, bytes[0..4], "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP")) return .raster;
    if (isIco(bytes)) return .raster;
    var head = bytes[0..@min(bytes.len, 512)];
    if (std.mem.startsWith(u8, head, "\xef\xbb\xbf")) head = head[3..];
    head = std.mem.trimStart(u8, head, " \t\r\n");
    if (startsWithIgnoreCase(head, "<svg")) return .svg;
    if (startsWithIgnoreCase(head, "<?xml") and indexOfIgnoreCase(head, "<svg") != null) return .svg;
    return null;
}

fn startsWithIgnoreCase(haystack: []const u8, prefix: []const u8) bool {
    if (haystack.len < prefix.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[0..prefix.len], prefix);
}

fn indexOfIgnoreCase(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return 0;
    if (haystack.len < needle.len) return null;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return i;
    }
    return null;
}

/// Extracts the largest PNG frame stored inside an `.ico` container.
pub fn extractPngFromIco(bytes: []const u8) ?[]const u8 {
    if (!isIco(bytes)) return null;
    const count = std.mem.readInt(u16, bytes[4..6], .little);
    if (count == 0) return null;
    const dir_end = @as(usize, 6) + @as(usize, count) * 16;
    if (dir_end > bytes.len) return null;
    var best: ?[]const u8 = null;
    var best_score: u32 = 0;
    for (0..count) |idx| {
        const off = 6 + idx * 16;
        const w: u32 = if (bytes[off] == 0) 256 else bytes[off];
        const h: u32 = if (bytes[off + 1] == 0) 256 else bytes[off + 1];
        const size: usize = std.mem.readInt(u32, bytes[off + 8 ..][0..4], .little);
        const offset: usize = std.mem.readInt(u32, bytes[off + 12 ..][0..4], .little);
        if (size < 8 or offset > bytes.len or size > bytes.len - offset) continue;
        const slice = bytes[offset .. offset + size];
        if (!std.mem.startsWith(u8, slice, "\x89PNG\r\n\x1a\n")) continue;
        const score = w * h;
        if (best == null or score > best_score) {
            best = slice;
            best_score = score;
        }
    }
    return best;
}

// ── Disk cache ───────────────────────────────────────────────────────────

fn cachePath(buf: *[std.fs.max_path_bytes]u8, dir: []const u8, host: []const u8, ext: []const u8) ?[]const u8 {
    var lower_buf: [256]u8 = undefined;
    if (host.len > lower_buf.len) return null;
    for (host, 0..) |ch, i| lower_buf[i] = std.ascii.toLower(ch);
    const hash = std.hash.Wyhash.hash(0x4d4350, lower_buf[0..host.len]);
    return std.fmt.bufPrint(buf, "{s}/{x:0>16}.{s}", .{ dir, hash, ext }) catch null;
}

fn readDiskCache(io: std.Io, dir: []const u8, host: []const u8) ?[]u8 {
    for ([_][]const u8{ "bin", "svg" }) |ext| {
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        const path = cachePath(&path_buf, dir, host, ext) orelse continue;
        const raw = std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(max_bytes)) catch continue;
        if (detectFormat(raw) != null) return raw;
        alloc.free(raw);
    }
    return null;
}

fn writeDiskCache(io: std.Io, dir: []const u8, host: []const u8, bytes: []const u8, fmt: Format) void {
    std.Io.Dir.cwd().createDirPath(io, dir) catch return;
    const ext = if (fmt == .svg) "svg" else "bin";
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    var tmp_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = cachePath(&path_buf, dir, host, ext) orelse return;
    const tmp = std.fmt.bufPrint(&tmp_buf, "{s}.part", .{path}) catch return;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = bytes }) catch return;
    std.Io.Dir.cwd().rename(tmp, std.Io.Dir.cwd(), path, io) catch {
        std.Io.Dir.cwd().deleteFile(io, tmp) catch {};
    };
}

// ── Credential-free HTTPS transport ──────────────────────────────────────

fn allowedRedirectUrl(url: []const u8) bool {
    if (!startsWithIgnoreCase(url, "https://")) return false;
    return extractHost(url) != null;
}

fn fetchUrl(gpa: std.mem.Allocator, io: std.Io, url: []const u8) ![]u8 {
    if (!allowedRedirectUrl(url)) return error.DisallowedLogoUrl;
    if (builtin.os.tag == .macos) return Mac.fetch(gpa, url);
    if (builtin.os.tag == .linux or builtin.os.tag == .windows) return portableFetch(gpa, io, url);
    return error.UnsupportedPlatform;
}

fn boundedLength(current: usize, incoming: usize) !usize {
    if (current > max_bytes or incoming > max_bytes - current) return error.LogoTooLarge;
    return current + incoming;
}

fn appendBounded(body: *std.ArrayList(u8), gpa: std.mem.Allocator, bytes: []const u8) !void {
    const length = try boundedLength(body.items.len, bytes.len);
    if (length > body.capacity) {
        const capacity = @min(max_bytes, @max(length, @max(@as(usize, 4 * 1024), body.capacity * 2)));
        try body.ensureTotalCapacityPrecise(gpa, capacity);
    }
    body.appendSliceAssumeCapacity(bytes);
}

const Outcome = union(enum) { done: void, expired: void };
const PortableResult = struct { body: ?[]u8 = null, failure: anyerror = error.FetchFailed };

fn portableFetch(gpa: std.mem.Allocator, io: std.Io, url: []const u8) ![]u8 {
    var result: PortableResult = .{};
    var buffer: [2]Outcome = undefined;
    var race: std.Io.Select(Outcome) = .init(io, &buffer);
    var joined = false;
    defer if (!joined) race.cancelDiscard();
    race.concurrent(.expired, expire, .{io}) catch return error.ConcurrencyUnavailable;
    race.concurrent(.done, receivePortable, .{ gpa, io, url, &result }) catch return error.ConcurrencyUnavailable;
    const outcome = race.await() catch {
        race.cancelDiscard();
        joined = true;
        if (result.body) |body| gpa.free(body);
        return error.FetchCancelled;
    };
    race.cancelDiscard();
    joined = true;
    if (outcome == .expired) {
        if (result.body) |body| gpa.free(body);
        return error.LogoFetchTimeout;
    }
    return result.body orelse return result.failure;
}

fn expire(io: std.Io) void {
    io.sleep(.fromSeconds(timeout_seconds), .awake) catch {};
}

fn receivePortable(gpa: std.mem.Allocator, io: std.Io, url: []const u8, result: *PortableResult) void {
    result.body = getPortable(gpa, io, url) catch |err| {
        result.failure = err;
        return;
    };
}

fn getPortable(gpa: std.mem.Allocator, io: std.Io, url: []const u8) ![]u8 {
    var client: std.http.Client = .{ .allocator = gpa, .io = io, .read_buffer_size = 8 * 1024, .write_buffer_size = 1024 };
    defer client.deinit();
    var current = try gpa.dupe(u8, url);
    defer gpa.free(current);
    var redirects: usize = 0;
    while (true) {
        var request = try client.request(.GET, try std.Uri.parse(current), .{
            .redirect_behavior = .unhandled,
            .keep_alive = false,
            .headers = .{
                .authorization = .omit,
                .user_agent = .{ .override = "harness-mcp-logos" },
                .accept_encoding = .{ .override = "identity" },
            },
        });
        defer request.deinit();
        try request.sendBodiless();
        var response = try request.receiveHead(&.{});
        const status = @backingInt(response.head.status);
        switch (status) {
            301, 302, 303, 307, 308 => {
                if (redirects >= max_redirects) return error.TooManyRedirects;
                const location = response.head.location orelse return error.LogoRedirectRejected;
                if (location.len == 0 or location.len > 4096) return error.LogoRedirectRejected;
                for (location) |ch| if (ch <= 0x20 or ch == 0x7f or ch == '\\') return error.LogoRedirectRejected;
                var storage: [16 * 1024]u8 = undefined;
                @memcpy(storage[0..location.len], location);
                var remaining: []u8 = &storage;
                const resolved = std.Uri.resolveInPlace(try std.Uri.parse(current), location.len, &remaining) catch return error.LogoRedirectRejected;
                const next = try std.fmt.allocPrint(gpa, "{f}", .{resolved});
                if (!allowedRedirectUrl(next)) {
                    gpa.free(next);
                    return error.LogoRedirectRejected;
                }
                gpa.free(current);
                current = next;
                redirects += 1;
                continue;
            },
            else => {},
        }
        if (status < 200 or status >= 300) return error.InvalidLogoResponse;
        if (response.head.content_length) |length| if (length > max_bytes) return error.LogoTooLarge;
        var transfer_buffer: [8 * 1024]u8 = undefined;
        const reader = response.reader(&transfer_buffer);
        var chunk: [8 * 1024]u8 = undefined;
        var body: std.ArrayList(u8) = .empty;
        defer body.deinit(gpa);
        while (true) {
            const n = try reader.readSliceShort(&chunk);
            if (n == 0) break;
            try appendBounded(&body, gpa, chunk[0..n]);
        }
        if (body.items.len == 0) return error.EmptyLogo;
        return try body.toOwnedSlice(gpa);
    }
}

const Mac = if (builtin.os.tag != .macos) struct {} else struct {
    const State = struct {
        refs: std.atomic.Value(u32) = .init(1),
        sem: objc.dispatch_semaphore_t,
        body: std.ArrayList(u8) = .empty,
        finished: bool = false,
        accepted: bool = false,
        redirects: usize = 0,
        failure: ?anyerror = error.FetchFailed,

        fn release(s: *State) void {
            if (s.refs.fetchSub(1, .acq_rel) != 1) return;
            s.body.deinit(alloc);
            objc.dispatch_release(@ptrCast(s.sem));
            alloc.destroy(s);
        }

        fn finish(s: *State, failure: ?anyerror) void {
            if (s.finished) return;
            s.failure = failure;
            s.finished = true;
            _ = objc.dispatch_semaphore_signal(s.sem);
        }
    };

    var registration: std.atomic.Value(u8) = .init(0);

    fn delegateClass() objc.Class {
        if (registration.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null) {
            _ = objc.defineClass(.{
                .name = "HarnessNanoMcpLogoDelegate",
                .protocols = &.{ "NSURLSessionDataDelegate", "NSURLSessionTaskDelegate" },
                .methods = &.{
                    .{ .name = "URLSession:dataTask:didReceiveResponse:completionHandler:", .imp = @ptrCast(&received), .types = "v@:@@@@" },
                    .{ .name = "URLSession:dataTask:didReceiveData:", .imp = @ptrCast(&receivedData), .types = "v@:@@@" },
                    .{ .name = "URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:", .imp = @ptrCast(&redirect), .types = "v@:@@@@@" },
                    .{ .name = "URLSession:task:didCompleteWithError:", .imp = @ptrCast(&completed), .types = "v@:@@@" },
                    .{ .name = "URLSession:didReceiveChallenge:completionHandler:", .imp = @ptrCast(&challenge), .types = "v@:@@@" },
                    .{ .name = "URLSession:task:didReceiveChallenge:completionHandler:", .imp = @ptrCast(&taskChallenge), .types = "v@:@@@@" },
                    .{ .name = "dealloc", .imp = @ptrCast(&dealloc), .types = "v@:" },
                },
            });
            registration.store(2, .release);
        } else {
            while (registration.load(.acquire) != 2) std.atomic.spinLoopHint();
        }
        return objc.class("HarnessNanoMcpLogoDelegate");
    }

    const Completion = extern struct {
        isa: *anyopaque,
        flags: i32,
        reserved: i32,
        invoke: *const anyopaque,
    };

    fn received(self: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object, response: objc.Object, block: *Completion) callconv(.c) void {
        const invoke: *const fn (*Completion, objc.NSInteger) callconv(.c) void = @ptrCast(@alignCast(block.invoke));
        var allow = false;
        if (objc.getZig(State, self)) |s| {
            if (!s.finished) {
                const status = objc.msg(objc.NSInteger, response, "statusCode", .{});
                const length = objc.msg(i64, response, "expectedContentLength", .{});
                if (status < 200 or status >= 300) {
                    s.finish(error.InvalidLogoResponse);
                } else if (length > max_bytes) {
                    s.finish(error.LogoTooLarge);
                } else {
                    s.accepted = true;
                    allow = true;
                }
            }
        }
        invoke(block, if (allow) 1 else 0);
    }

    fn receivedData(self: objc.Object, _: objc.SEL, _: objc.Object, task: objc.Object, data: objc.Object) callconv(.c) void {
        const s = objc.getZig(State, self) orelse return;
        if (s.finished) return;
        if (!s.accepted) {
            s.finish(error.InvalidLogoResponse);
            objc.msg(void, task, "cancel", .{});
            return;
        }
        const length = objc.msg(objc.NSUInteger, data, "length", .{});
        _ = boundedLength(s.body.items.len, length) catch {
            s.finish(error.LogoTooLarge);
            objc.msg(void, task, "cancel", .{});
            return;
        };
        if (length == 0) return;
        const bytes = objc.msg([*]const u8, data, "bytes", .{});
        appendBounded(&s.body, alloc, bytes[0..length]) catch |err| {
            s.finish(err);
            objc.msg(void, task, "cancel", .{});
        };
    }

    fn redirect(self: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object, _: objc.Object, proposed: objc.Object, block: *Completion) callconv(.c) void {
        const invoke: *const fn (*Completion, ?objc.Object) callconv(.c) void = @ptrCast(@alignCast(block.invoke));
        const s = objc.getZig(State, self) orelse return invoke(block, null);
        if (s.finished) return invoke(block, null);
        if (s.redirects >= max_redirects) {
            s.finish(error.TooManyRedirects);
            return invoke(block, null);
        }
        const url = objc.msg(?objc.Object, proposed, "URL", .{}) orelse {
            s.finish(error.LogoRedirectRejected);
            return invoke(block, null);
        };
        const absolute = objc.msg(?objc.Object, url, "absoluteString", .{});
        if (!allowedRedirectUrl(objc.fromNSString(absolute))) {
            s.finish(error.LogoRedirectRejected);
            return invoke(block, null);
        }
        s.redirects += 1;
        s.accepted = false;
        invoke(block, freshRequest(url));
    }

    fn freshRequest(url: objc.Object) objc.Object {
        const request = objc.msg(objc.Object, objc.class("NSMutableURLRequest"), "requestWithURL:", .{url});
        objc.msg(void, request, "setHTTPMethod:", .{objc.nsString("GET")});
        objc.msg(void, request, "setHTTPShouldHandleCookies:", .{objc.NO});
        objc.msg(void, request, "setCachePolicy:", .{@as(objc.NSUInteger, 1)});
        objc.msg(void, request, "setTimeoutInterval:", .{@as(f64, timeout_seconds)});
        objc.msg(void, request, "setValue:forHTTPHeaderField:", .{ objc.nsString("harness-mcp-logos"), objc.nsString("User-Agent") });
        objc.msg(void, request, "setValue:forHTTPHeaderField:", .{ objc.nsString("identity"), objc.nsString("Accept-Encoding") });
        return request;
    }

    fn completed(self: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object, failure: ?objc.Object) callconv(.c) void {
        if (objc.getZig(State, self)) |s| {
            if (failure != null) return s.finish(error.FetchFailed);
            if (!s.accepted) return s.finish(error.InvalidLogoResponse);
            if (s.body.items.len == 0) return s.finish(error.EmptyLogo);
            s.finish(null);
        }
    }

    fn challenge(_: objc.Object, _: objc.SEL, _: objc.Object, c: objc.Object, block: *Completion) callconv(.c) void {
        answerChallenge(c, block);
    }

    fn taskChallenge(_: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object, c: objc.Object, block: *Completion) callconv(.c) void {
        answerChallenge(c, block);
    }

    fn answerChallenge(c: objc.Object, block: *Completion) void {
        const space = objc.msg(objc.Object, c, "protectionSpace", .{});
        const method = objc.msg(?objc.Object, space, "authenticationMethod", .{});
        const trust = std.mem.eql(u8, objc.fromNSString(method), "NSURLAuthenticationMethodServerTrust");
        const invoke: *const fn (*Completion, objc.NSInteger, ?objc.Object) callconv(.c) void = @ptrCast(@alignCast(block.invoke));
        invoke(block, if (trust) 1 else 2, null);
    }

    fn dealloc(self: objc.Object, _: objc.SEL) callconv(.c) void {
        if (objc.getZig(State, self)) |s| {
            objc.setZig(self, null);
            s.release();
        }
        objc.msgSuper(void, self, objc.class("NSObject"), "dealloc", .{});
    }

    extern "c" fn dispatch_time(when: u64, delta: i64) u64;

    fn fetch(gpa: std.mem.Allocator, url_text: []const u8) ![]u8 {
        const pool = objc.Pool.push();
        defer pool.pop();
        const s = try alloc.create(State);
        s.* = .{ .sem = objc.dispatch_semaphore_create(0) };
        defer s.release();
        const delegate = objc.msg(objc.Object, objc.msg(objc.Object, delegateClass(), "alloc", .{}), "init", .{});
        _ = s.refs.fetchAdd(1, .monotonic);
        objc.setZig(delegate, s);
        defer objc.release(delegate);
        const config = objc.msg(objc.Object, objc.class("NSURLSessionConfiguration"), "ephemeralSessionConfiguration", .{});
        objc.msg(void, config, "setHTTPCookieStorage:", .{@as(?objc.Object, null)});
        objc.msg(void, config, "setHTTPShouldSetCookies:", .{objc.NO});
        objc.msg(void, config, "setURLCredentialStorage:", .{@as(?objc.Object, null)});
        objc.msg(void, config, "setURLCache:", .{@as(?objc.Object, null)});
        objc.msg(void, config, "setRequestCachePolicy:", .{@as(objc.NSUInteger, 1)});
        objc.msg(void, config, "setTimeoutIntervalForRequest:", .{@as(f64, timeout_seconds)});
        objc.msg(void, config, "setTimeoutIntervalForResource:", .{@as(f64, timeout_seconds)});
        objc.msg(void, config, "setWaitsForConnectivity:", .{objc.NO});
        const session = objc.retain(objc.msg(objc.Object, objc.class("NSURLSession"), "sessionWithConfiguration:delegate:delegateQueue:", .{ config, delegate, @as(?objc.Object, null) }));
        defer objc.release(session);
        defer objc.msg(void, session, "invalidateAndCancel", .{});
        const url = objc.msg(?objc.Object, objc.class("NSURL"), "URLWithString:", .{objc.nsString(url_text)}) orelse return error.DisallowedLogoUrl;
        const request = freshRequest(url);
        const task = objc.msg(objc.Object, session, "dataTaskWithRequest:", .{request});
        objc.msg(void, task, "resume", .{});
        if (objc.dispatch_semaphore_wait(s.sem, dispatch_time(0, timeout_seconds * std.time.ns_per_s)) != 0)
            return error.LogoFetchTimeout;
        if (s.failure) |err| return err;
        return try gpa.dupe(u8, s.body.items);
    }
};

// ── Unit tests ───────────────────────────────────────────────────────────

const testing = std.testing;

test "extractHost parses public URLs/domains and rejects stdio names and local addresses" {
    try testing.expectEqualStrings("mcp.linear.app", extractHost("https://mcp.linear.app/sse").?);
    try testing.expectEqualStrings("api.githubcopilot.com", extractHost("https://api.githubcopilot.com:443/mcp").?);
    try testing.expectEqualStrings("mcp.notion.com", extractHost("mcp.notion.com").?);
    try testing.expectEqualStrings("sentry.dev", extractHost("http://mcp@sentry.dev/api").?);
    try testing.expect(extractHost("codedb") == null);
    try testing.expect(extractHost("npx") == null);
    try testing.expect(extractHost("http://localhost:8080/mcp") == null);
    try testing.expect(extractHost("https://127.0.0.1/mcp") == null);
    try testing.expect(extractHost("https://192.168.1.10/mcp") == null);
    try testing.expect(extractHost("https://[::1]/mcp") == null);
    try testing.expect(extractHost("https://mybox.local/mcp") == null);
    try testing.expect(extractHost("ftp://example.com/icon.png") == null);
}

test "registrableDomain and candidateUrls build HTTPS-only fallback chain" {
    try testing.expectEqualStrings("linear.app", registrableDomain("mcp.linear.app").?);
    try testing.expectEqualStrings("foo.co.uk", registrableDomain("mcp.foo.co.uk").?);
    try testing.expectEqualStrings("notion.so", registrableDomain("notion.so").?);

    var buf: [5][256]u8 = undefined;
    const urls = candidateUrls(&buf, "mcp.linear.app");
    try testing.expectEqual(@as(usize, 5), urls.len);
    try testing.expectEqualStrings("https://mcp.linear.app/apple-touch-icon.png", urls[0]);
    try testing.expectEqualStrings("https://mcp.linear.app/favicon.ico", urls[1]);
    try testing.expectEqualStrings("https://linear.app/apple-touch-icon.png", urls[2]);
    try testing.expectEqualStrings("https://linear.app/favicon.ico", urls[3]);
    try testing.expectEqualStrings("https://www.google.com/s2/favicons?domain=linear.app&sz=64", urls[4]);

    const apex = candidateUrls(&buf, "linear.app");
    try testing.expectEqual(@as(usize, 3), apex.len);
    try testing.expectEqualStrings("https://linear.app/apple-touch-icon.png", apex[0]);
    try testing.expectEqualStrings("https://linear.app/favicon.ico", apex[1]);
    try testing.expectEqualStrings("https://www.google.com/s2/favicons?domain=linear.app&sz=64", apex[2]);
}

test "detectFormat and extractPngFromIco validate raster, SVG, and ICO payloads" {
    const png = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00\x00\x01\x00\x00\x00\x01";
    try testing.expectEqual(Format.raster, detectFormat(png).?);
    try testing.expectEqual(Format.svg, detectFormat("  <svg xmlns=\"http://www.w3.org/2000/svg\"></svg>").?);
    try testing.expectEqual(Format.svg, detectFormat("\xef\xbb\xbf<?xml version=\"1.0\"?><svg viewBox=\"0 0 24 24\"/>").?);
    try testing.expect(detectFormat("<!doctype html><html>404</html>") == null);
    try testing.expect(detectFormat("") == null);

    // Build a 1-entry ICO wrapping our synthetic PNG.
    var ico: [6 + 16 + png.len]u8 = undefined;
    @memset(&ico, 0);
    ico[2] = 1; // ICO type
    ico[4] = 1; // count = 1
    ico[6] = 32; // width
    ico[7] = 32; // height
    std.mem.writeInt(u32, ico[6 + 8 ..][0..4], png.len, .little);
    std.mem.writeInt(u32, ico[6 + 12 ..][0..4], 6 + 16, .little);
    @memcpy(ico[6 + 16 ..], png);
    try testing.expectEqual(Format.raster, detectFormat(&ico).?);
    try testing.expectEqualSlices(u8, png, extractPngFromIco(&ico).?);
}

test "disk cache round-trips validated logos and Cache.seed serves tests offline" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fs.path.join(testing.allocator, &.{ ".zig-cache", "tmp", &tmp.sub_path, "logos" });
    defer testing.allocator.free(dir);

    const svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 16 16\"><circle cx=\"8\" cy=\"8\" r=\"6\"/></svg>";
    writeDiskCache(testing.io, dir, "mcp.linear.app", svg, .svg);

    var cache: Cache = .{};
    defer cache.deinit();
    cache.cache_dir = try alloc.dupe(u8, dir);
    const e = cache.get(testing.io, "https://mcp.linear.app/sse", false).?;
    try testing.expectEqual(Entry.Status.ready, e.status.load(.acquire));
    try testing.expectEqual(Format.svg, e.format);
    try testing.expectEqualStrings(svg, e.bytes);

    try cache.seed("https://mcp.notion.com/mcp", "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00\x00\x01");
    const seeded = cache.get(testing.io, "https://mcp.notion.com/mcp", false).?;
    try testing.expectEqual(Entry.Status.ready, seeded.status.load(.acquire));
    try testing.expectEqual(Format.raster, seeded.format);
}

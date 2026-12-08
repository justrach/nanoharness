//! Isolated-origin loopback preview server for local workspace `.html`/`.htm` files.
//!
//! Each granted parent directory receives a random 32-hex path token on an
//! ephemeral `127.0.0.1:0` port and is served with an opaque sandbox CSP
//! (`sandbox allow-scripts; default-src 'none'`, no `allow-same-origin`).
//! Relative CSS, JS/ES modules, images, and fonts under that directory load
//! cleanly while dotfiles, `..`, symlinks escaping the root, and foreign Host
//! headers are refused.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const max_asset_bytes: usize = 30 * 1024 * 1024;
const max_grants: usize = 64;

pub const MimeEntry = struct { ext: []const u8, mime: []const u8 };

const mime_table = [_]MimeEntry{
    .{ .ext = ".html", .mime = "text/html; charset=utf-8" },
    .{ .ext = ".htm", .mime = "text/html; charset=utf-8" },
    .{ .ext = ".css", .mime = "text/css; charset=utf-8" },
    .{ .ext = ".js", .mime = "text/javascript; charset=utf-8" },
    .{ .ext = ".mjs", .mime = "text/javascript; charset=utf-8" },
    .{ .ext = ".json", .mime = "application/json" },
    .{ .ext = ".png", .mime = "image/png" },
    .{ .ext = ".jpg", .mime = "image/jpeg" },
    .{ .ext = ".jpeg", .mime = "image/jpeg" },
    .{ .ext = ".gif", .mime = "image/gif" },
    .{ .ext = ".webp", .mime = "image/webp" },
    .{ .ext = ".svg", .mime = "image/svg+xml" },
    .{ .ext = ".ico", .mime = "image/x-icon" },
    .{ .ext = ".avif", .mime = "image/avif" },
    .{ .ext = ".woff", .mime = "font/woff" },
    .{ .ext = ".woff2", .mime = "font/woff2" },
    .{ .ext = ".ttf", .mime = "font/ttf" },
    .{ .ext = ".otf", .mime = "font/otf" },
    .{ .ext = ".mp4", .mime = "video/mp4" },
    .{ .ext = ".webm", .mime = "video/webm" },
    .{ .ext = ".mp3", .mime = "audio/mpeg" },
    .{ .ext = ".wav", .mime = "audio/wav" },
};

pub fn mimeForPath(path: []const u8) ?[]const u8 {
    const ext = std.fs.path.extension(path);
    for (mime_table) |row| {
        if (std.ascii.eqlIgnoreCase(ext, row.ext)) return row.mime;
    }
    return null;
}

const Grant = struct {
    token: [32]u8,
    root: []u8,
};

pub const Server = struct {
    gpa: Allocator,
    io: Io,
    mu: Io.Mutex = .init,
    grants: std.ArrayList(Grant) = .empty,
    listener: ?Io.net.Server = null,
    port: u16 = 0,
    stopping: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,

    pub fn init(gpa: Allocator, io: Io) Server {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(self: *Server) void {
        self.stopping.store(true, .release);
        if (self.port != 0) {
            // Unblock accept() with a self-connect wake.
            if (Io.net.IpAddress.parseIp4("127.0.0.1", self.port)) |addr| {
                if (addr.connect(self.io, .{ .mode = .stream })) |s| s.close(self.io) else |_| {}
            } else |_| {}
        }
        if (self.thread) |t| {
            t.join();
            self.thread = null;
        }
        if (self.listener) |*l| {
            l.deinit(self.io);
            self.listener = null;
        }
        for (self.grants.items) |g| self.gpa.free(g.root);
        self.grants.deinit(self.gpa);
    }

    pub fn ensureStarted(self: *Server) !u16 {
        self.mu.lockUncancelable(self.io);
        defer self.mu.unlock(self.io);
        if (self.port != 0) return self.port;
        const addr = try Io.net.IpAddress.parseIp4("127.0.0.1", 0);
        const listener = try addr.listen(self.io, .{ .reuse_address = true });
        self.port = listener.socket.address.getPort();
        self.listener = listener;
        self.thread = try std.Thread.spawn(.{}, serveLoop, .{self});
        return self.port;
    }

    pub fn urlForFile(self: *Server, a: Allocator, abs_file_path: []const u8) ![]u8 {
        const port = try self.ensureStarted();
        const dir_raw = std.fs.path.dirname(abs_file_path) orelse return error.InvalidPath;
        const base = std.fs.path.basename(abs_file_path);
        if (base.len == 0 or base[0] == '.') return error.InvalidPath;
        const real_dir = try Io.Dir.cwd().realPathFileAlloc(self.io, dir_raw, self.gpa);
        defer self.gpa.free(real_dir);

        const token = try self.grantDir(real_dir);
        var encoded: Io.Writer.Allocating = .init(a);
        defer encoded.deinit();
        try percentEncodePathSeg(&encoded.writer, base);
        return std.fmt.allocPrint(a, "http://127.0.0.1:{d}/{s}/{s}", .{ port, token, encoded.writer.buffered() });
    }

    fn grantDir(self: *Server, real_dir: []const u8) ![32]u8 {
        self.mu.lockUncancelable(self.io);
        defer self.mu.unlock(self.io);
        for (self.grants.items) |g| {
            if (std.mem.eql(u8, g.root, real_dir)) return g.token;
        }
        if (self.grants.items.len >= max_grants) {
            const oldest = self.grants.orderedRemove(0);
            self.gpa.free(oldest.root);
        }
        var raw: [16]u8 = undefined;
        self.io.random(&raw);
        const hex = std.fmt.bytesToHex(raw, .lower);
        const duped = try self.gpa.dupe(u8, real_dir);
        errdefer self.gpa.free(duped);
        try self.grants.append(self.gpa, .{ .token = hex, .root = duped });
        return hex;
    }

    fn lookupRoot(self: *Server, a: Allocator, token: []const u8) ?[]u8 {
        if (token.len != 32) return null;
        self.mu.lockUncancelable(self.io);
        defer self.mu.unlock(self.io);
        for (self.grants.items) |g| {
            if (std.mem.eql(u8, &g.token, token)) return a.dupe(u8, g.root) catch null;
        }
        return null;
    }

    fn serveLoop(self: *Server) void {
        while (!self.stopping.load(.acquire)) {
            const listener = &(self.listener orelse return);
            var stream = listener.accept(self.io) catch continue;
            if (self.stopping.load(.acquire)) {
                stream.close(self.io);
                return;
            }
            self.handleConn(&stream);
            stream.close(self.io);
        }
    }

    fn handleConn(self: *Server, stream: *Io.net.Stream) void {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();

        var rbuf: [8192]u8 = undefined;
        var wbuf: [16384]u8 = undefined;
        var reader = stream.reader(self.io, &rbuf);
        var writer = stream.writer(self.io, &wbuf);
        const w = &writer.interface;

        const req_line = reader.interface.takeDelimiter('\n') catch return orelse return;
        var parts = std.mem.tokenizeScalar(u8, std.mem.trim(u8, req_line, " \t\r"), ' ');
        const method = parts.next() orelse return;
        const target = parts.next() orelse return;

        var host_header: []const u8 = "";
        while (reader.interface.takeDelimiter('\n') catch null) |hdr_raw| {
            const hdr = std.mem.trim(u8, hdr_raw, " \t\r");
            if (hdr.len == 0) break;
            if (std.mem.indexOfScalar(u8, hdr, ':')) |colon| {
                const k = std.mem.trim(u8, hdr[0..colon], " \t");
                if (std.ascii.eqlIgnoreCase(k, "host")) {
                    host_header = a.dupe(u8, std.mem.trim(u8, hdr[colon + 1 ..], " \t")) catch "";
                }
            }
        }

        var expected_host_buf: [32]u8 = undefined;
        const expected_host = std.fmt.bufPrint(&expected_host_buf, "127.0.0.1:{d}", .{self.port}) catch return;
        if (!std.mem.eql(u8, host_header, expected_host)) {
            writeResponse(w, 403, "text/plain; charset=utf-8", "Not a local preview address.", self.port, "");
            return;
        }
        if (!std.mem.eql(u8, method, "GET") and !std.mem.eql(u8, method, "HEAD")) {
            writeResponse(w, 405, "text/plain; charset=utf-8", "Method not allowed.", self.port, "");
            return;
        }

        const path_only = target[0 .. std.mem.indexOfAny(u8, target, "?#") orelse target.len];
        const decoded = percentDecode(a, path_only) catch {
            writeResponse(w, 404, "text/plain; charset=utf-8", "Preview file not found.", self.port, "");
            return;
        };
        if (decoded.len < 2 or decoded[0] != '/') {
            writeResponse(w, 404, "text/plain; charset=utf-8", "Preview file not found.", self.port, "");
            return;
        }
        const slash = std.mem.indexOfScalarPos(u8, decoded, 1, '/') orelse {
            writeResponse(w, 404, "text/plain; charset=utf-8", "Preview file not found.", self.port, "");
            return;
        };
        const grant = decoded[1..slash];
        const rel = decoded[slash + 1 ..];
        const root = self.lookupRoot(a, grant) orelse {
            writeResponse(w, 404, "text/plain; charset=utf-8", "Preview file not found.", self.port, "");
            return;
        };
        const resolved = resolveAsset(self.io, a, root, rel) orelse {
            writeResponse(w, 404, "text/plain; charset=utf-8", "Preview file not found.", self.port, "");
            return;
        };
        const mime = mimeForPath(resolved) orelse {
            writeResponse(w, 404, "text/plain; charset=utf-8", "Preview file not found.", self.port, "");
            return;
        };
        const st = Io.Dir.cwd().statFile(self.io, resolved, .{}) catch {
            writeResponse(w, 404, "text/plain; charset=utf-8", "Preview file not found.", self.port, "");
            return;
        };
        if (st.kind != .file) {
            writeResponse(w, 404, "text/plain; charset=utf-8", "Preview file not found.", self.port, "");
            return;
        }
        if (st.size > max_asset_bytes) {
            writeResponse(w, 413, "text/plain; charset=utf-8", "Preview asset exceeds 30 MB limit.", self.port, "");
            return;
        }
        const body = if (std.mem.eql(u8, method, "HEAD"))
            ""
        else
            Io.Dir.cwd().readFileAlloc(self.io, resolved, a, .limited(max_asset_bytes)) catch {
                writeResponse(w, 404, "text/plain; charset=utf-8", "Preview file not found.", self.port, "");
                return;
            };
        writeResponse(w, 200, mime, body, self.port, grant);
    }
};

/// Resolves `rel` strictly inside `real_root`, rejecting dotfiles, `..`,
/// backslashes, control characters, and symlinks that escape `real_root`.
pub fn resolveAsset(io: Io, a: Allocator, real_root: []const u8, rel: []const u8) ?[]u8 {
    if (rel.len == 0) return null;
    for (rel) |c| {
        if (c < 32 or c == '\\') return null;
    }
    var segs = std.mem.splitScalar(u8, rel, '/');
    var seg_count: usize = 0;
    while (segs.next()) |seg| {
        if (seg.len == 0 or seg[0] == '.') return null;
        seg_count += 1;
    }
    if (seg_count == 0) return null;
    const clean_root = std.mem.trimEnd(u8, real_root, "/\\");
    const joined = std.fmt.allocPrint(a, "{s}" ++ std.fs.path.sep_str ++ "{s}", .{ clean_root, rel }) catch return null;
    defer a.free(joined);
    if (std.fs.path.sep != '/') {
        for (joined[clean_root.len + 1 ..]) |*ch| {
            if (ch.* == '/') ch.* = std.fs.path.sep;
        }
    }
    const resolved = Io.Dir.cwd().realPathFileAlloc(io, joined, a) catch return null;
    defer a.free(resolved);
    if (!isStrictlyUnder(resolved, real_root)) return null;
    return a.dupe(u8, resolved) catch null;
}

fn isStrictlyUnder(path: []const u8, root: []const u8) bool {
    const clean_root = std.mem.trimEnd(u8, root, "/\\");
    if (path.len <= clean_root.len + 1) return false;
    if (!std.mem.startsWith(u8, path, clean_root)) return false;
    return path[clean_root.len] == '/' or path[clean_root.len] == '\\';
}

fn writeResponse(w: *Io.Writer, status: u16, mime: []const u8, body: []const u8, port: u16, grant: []const u8) void {
    const reason = switch (status) {
        200 => "OK",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        413 => "Payload Too Large",
        else => "Error",
    };
    w.print("HTTP/1.1 {d} {s}\r\n", .{ status, reason }) catch return;
    w.print("Content-Type: {s}\r\n", .{mime}) catch return;
    w.print("Content-Length: {d}\r\n", .{body.len}) catch return;
    w.writeAll("Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n") catch return;
    if (grant.len == 32) {
        w.print(
            "Content-Security-Policy: sandbox allow-scripts; default-src 'none'; script-src 'unsafe-inline' http://127.0.0.1:{d}/{s}/; style-src 'unsafe-inline' http://127.0.0.1:{d}/{s}/; img-src data: blob: http://127.0.0.1:{d}/{s}/; font-src data: http://127.0.0.1:{d}/{s}/; media-src http://127.0.0.1:{d}/{s}/; connect-src http://127.0.0.1:{d}/{s}/; base-uri 'none'; form-action 'none'; object-src 'none'\r\n\r\n",
            .{ port, grant, port, grant, port, grant, port, grant, port, grant, port, grant },
        ) catch return;
    } else {
        w.writeAll("Content-Security-Policy: sandbox; default-src 'none'\r\n\r\n") catch return;
    }
    if (body.len > 0) w.writeAll(body) catch return;
    w.flush() catch {};
}

fn percentEncodePathSeg(w: *Io.Writer, raw: []const u8) !void {
    for (raw) |b| {
        const safe = std.ascii.isAlphanumeric(b) or b == '-' or b == '_' or b == '.' or b == '~';
        if (safe) try w.writeByte(b) else try w.print("%{X:0>2}", .{b});
    }
}

fn percentDecode(a: Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '%' and i + 2 < raw.len) {
            const hi = std.fmt.charToDigit(raw[i + 1], 16) catch return error.BadEncoding;
            const lo = std.fmt.charToDigit(raw[i + 2], 16) catch return error.BadEncoding;
            try out.append(a, (hi << 4) | lo);
            i += 3;
        } else {
            try out.append(a, raw[i]);
            i += 1;
        }
    }
    return out.items;
}

var g_mu: Io.Mutex = .init;
var g_server: ?*Server = null;

pub fn globalUrlForFile(gpa: Allocator, io: Io, abs_file_path: []const u8) ![]u8 {
    g_mu.lockUncancelable(io);
    const srv = g_server orelse blk: {
        const s = try std.heap.page_allocator.create(Server);
        s.* = Server.init(std.heap.page_allocator, io);
        g_server = s;
        break :blk s;
    };
    g_mu.unlock(io);
    return srv.urlForFile(gpa, abs_file_path);
}

const testing = std.testing;

test "html_preview_server: serves granted HTML + relative assets with sandbox CSP and blocks traversal, dotfiles, and foreign Host" {
    const a = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "site/assets");
    try tmp.dir.writeFile(io, .{ .sub_path = "site/index.html", .data = "<!doctype html><h1>OK</h1>" });
    try tmp.dir.writeFile(io, .{ .sub_path = "site/assets/app.css", .data = "h1{color:red}" });
    try tmp.dir.writeFile(io, .{ .sub_path = "site/.env", .data = "SECRET=1" });
    try tmp.dir.writeFile(io, .{ .sub_path = "outside.css", .data = "nope" });

    const root = try tmp.dir.realPathFileAlloc(io, "site", a);
    defer a.free(root);
    const html_abs = try std.fs.path.join(a, &.{ root, "index.html" });
    defer a.free(html_abs);

    // Pure asset confinement checks (both POSIX and Windows separators).
    try testing.expect(isStrictlyUnder("C:\\tmp\\site\\assets\\app.css", "C:\\tmp\\site"));
    try testing.expect(!isStrictlyUnder("C:\\tmp\\site2\\app.css", "C:\\tmp\\site"));
    const ok_css = resolveAsset(io, a, root, "assets/app.css").?;
    defer a.free(ok_css);
    try testing.expect(std.mem.endsWith(u8, ok_css, "app.css"));
    try testing.expect(resolveAsset(io, a, root, ".env") == null);
    try testing.expect(resolveAsset(io, a, root, "../outside.css") == null);
    try testing.expect(resolveAsset(io, a, root, "assets\\app.css") == null);

    // Live loopback HTTP check.
    var srv = Server.init(a, io);
    defer srv.deinit();
    const url = try srv.urlForFile(a, html_abs);
    defer a.free(url);
    const path_start = std.mem.indexOf(u8, url["http://".len..], "/").? + "http://".len;
    const req_path = url[path_start..];
    const addr = try Io.net.IpAddress.parseIp4("127.0.0.1", srv.port);

    // Valid GET returns 200 + sandbox CSP (never allow-same-origin).
    {
        var conn = try addr.connect(io, .{ .mode = .stream });
        defer conn.close(io);
        var wb: [1024]u8 = undefined;
        var w = conn.writer(io, &wb);
        try w.interface.print("GET {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\n\r\n", .{ req_path, srv.port });
        try w.interface.flush();
        var rb: [4096]u8 = undefined;
        var r = conn.reader(io, &rb);
        const resp = try r.interface.allocRemaining(a, .limited(65536));
        defer a.free(resp);
        try testing.expect(std.mem.startsWith(u8, resp, "HTTP/1.1 200 OK\r\n"));
        try testing.expect(std.mem.indexOf(u8, resp, "sandbox allow-scripts; default-src 'none'") != null);
        try testing.expect(std.mem.indexOf(u8, resp, "allow-same-origin") == null);
        try testing.expect(std.mem.indexOf(u8, resp, "<h1>OK</h1>") != null);
    }
    // Foreign Host rejected with 403.
    {
        var conn = try addr.connect(io, .{ .mode = .stream });
        defer conn.close(io);
        var wb: [1024]u8 = undefined;
        var w = conn.writer(io, &wb);
        try w.interface.print("GET {s} HTTP/1.1\r\nHost: evil.example\r\n\r\n", .{req_path});
        try w.interface.flush();
        var rb: [4096]u8 = undefined;
        var r = conn.reader(io, &rb);
        const resp = try r.interface.allocRemaining(a, .limited(4096));
        defer a.free(resp);
        try testing.expect(std.mem.startsWith(u8, resp, "HTTP/1.1 403 Forbidden"));
    }
    // Dotfile rejected with 404.
    {
        const grant_end = std.mem.lastIndexOfScalar(u8, req_path, '/').?;
        var conn = try addr.connect(io, .{ .mode = .stream });
        defer conn.close(io);
        var wb: [1024]u8 = undefined;
        var w = conn.writer(io, &wb);
        try w.interface.print("GET {s}/.env HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\n\r\n", .{ req_path[0..grant_end], srv.port });
        try w.interface.flush();
        var rb: [4096]u8 = undefined;
        var r = conn.reader(io, &rb);
        const resp = try r.interface.allocRemaining(a, .limited(4096));
        defer a.free(resp);
        try testing.expect(std.mem.startsWith(u8, resp, "HTTP/1.1 404 Not Found"));
    }
}

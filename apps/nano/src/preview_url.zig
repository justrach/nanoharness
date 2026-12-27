//! Shared loopback preview URL and title validation rules matching
//! `crates/proto/src/preview.rs`. Pure functions with zero I/O.
const std = @import("std");
const browser_url = @import("browser_url.zig");
const ux_rules = @import("ux_rules.zig");

pub const max_url_bytes: usize = 2048;
pub const max_title_chars: usize = 120;

pub const UrlError = error{
    Empty,
    TooLong,
    InvalidUtf8,
    InvalidChars,
    MalformedPercent,
    InvalidScheme,
    EmptyHost,
    Credentials,
    PercentInAuthority,
    InvalidHost,
    InvalidPort,
};

pub const TitleError = error{
    InvalidUtf8,
    ControlChar,
    TooLong,
};

pub fn isControlCodepoint(cp: u21) bool {
    return cp < 0x20 or cp == 0x7f or (cp >= 0x80 and cp <= 0x9f);
}

pub fn isBidiControl(cp: u21) bool {
    return cp == 0x061c or
        cp == 0x200e or cp == 0x200f or
        (cp >= 0x202a and cp <= 0x202e) or
        (cp >= 0x2066 and cp <= 0x2069);
}

fn isUnicodeSpaceExceptNel(cp: u21) bool {
    return switch (cp) {
        0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 => true,
        else => false,
    };
}

pub fn isLoopbackHost(host: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(host, "localhost") or
        std.mem.eql(u8, host, "127.0.0.1") or
        std.mem.eql(u8, host, "[::1]"))
    {
        return true;
    }
    const suffix = ".localhost";
    if (host.len > suffix.len and std.ascii.endsWithIgnoreCase(host, suffix)) {
        const sub = host[0 .. host.len - suffix.len];
        var labels = std.mem.splitScalar(u8, sub, '.');
        while (labels.next()) |label| {
            if (label.len == 0) return false;
            if (label[0] == '-' or label[label.len - 1] == '-') return false;
            for (label) |b| {
                if (!std.ascii.isAlphanumeric(b) and b != '-') return false;
            }
        }
        return true;
    }
    return false;
}

/// Validate a loopback HTTP(S) preview URL without trimming.
pub fn validateUrl(url: []const u8) UrlError!void {
    if (url.len == 0) return error.Empty;
    if (url.len > max_url_bytes) return error.TooLong;
    if (!std.unicode.utf8ValidateSlice(url)) return error.InvalidUtf8;

    for (url, 0..) |b, i| {
        if (b <= 0x20 or b == 0x7f or b == '\\') return error.InvalidChars;
        if (b == '%' and (i + 2 >= url.len or !std.ascii.isHex(url[i + 1]) or !std.ascii.isHex(url[i + 2]))) {
            return error.MalformedPercent;
        }
    }
    const view = std.unicode.Utf8View.init(url) catch return error.InvalidUtf8;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        if (isControlCodepoint(cp) or isBidiControl(cp)) return error.InvalidChars;
    }

    const scheme_end = std.mem.indexOf(u8, url, "://") orelse return error.InvalidScheme;
    const raw_scheme = url[0..scheme_end];
    if (!(std.ascii.eqlIgnoreCase(raw_scheme, "http") or std.ascii.eqlIgnoreCase(raw_scheme, "https"))) {
        return error.InvalidScheme;
    }
    const rest = url[scheme_end + 3 ..];
    const auth_end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    const authority = rest[0..auth_end];
    if (authority.len == 0) return error.EmptyHost;
    if (std.mem.indexOfScalar(u8, authority, '@') != null) return error.Credentials;
    if (std.mem.indexOfScalar(u8, authority, '%') != null) return error.PercentInAuthority;

    var host: []const u8 = authority;
    var port: ?[]const u8 = null;
    if (authority[0] == '[') {
        const close = std.mem.indexOfScalar(u8, authority, ']') orelse return error.InvalidHost;
        host = authority[0 .. close + 1];
        const after = authority[close + 1 ..];
        if (after.len > 0) {
            if (after[0] != ':') return error.InvalidHost;
            port = after[1..];
        }
    } else if (std.mem.indexOfScalar(u8, authority, ':')) |colon| {
        host = authority[0..colon];
        port = authority[colon + 1 ..];
    }
    if (!isLoopbackHost(host)) return error.InvalidHost;
    if (port) |p| {
        if (p.len == 0) return error.InvalidPort;
        for (p) |b| if (!std.ascii.isDigit(b)) return error.InvalidPort;
        const parsed = std.fmt.parseInt(u16, p, 10) catch return error.InvalidPort;
        if (parsed == 0) return error.InvalidPort;
    }
}

/// Trim ASCII space/tab/CR/LF (matching `crates/proto/src/preview.rs`, leaving
/// form feed `\x0c`, vertical tab `\x0b`, and NBSP `\u00a0` unstripped so they
/// are rejected) and validate the preview URL.
pub fn checkRawUrl(raw: []const u8) UrlError![]const u8 {
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    try validateUrl(trimmed);
    return trimmed;
}

/// True when `url` passes preview URL validation plus the app's proven browser
/// and routing checks.
pub fn isAllowed(url: []const u8) bool {
    validateUrl(url) catch return false;
    return browser_url.allowedNavigation(url) and
        browser_url.loopbackPort(url) != null and
        ux_rules.BrowseConnect.routeUrl(url) == .local_preview;
}

/// Trim Unicode whitespace except U+0085 (NEL, a C1 control), turn blank into
/// `null`, reject control characters (C0/DEL/C1) and titles over 120 Unicode
/// codepoints. Matches `crates/proto/src/preview.rs::clean_preview_title`.
pub fn cleanTitle(raw: []const u8) TitleError!?[]const u8 {
    if (!std.unicode.utf8ValidateSlice(raw)) return error.InvalidUtf8;
    var start: usize = 0;
    while (start < raw.len) {
        const n = std.unicode.utf8ByteSequenceLength(raw[start]) catch return error.InvalidUtf8;
        if (start + n > raw.len) return error.InvalidUtf8;
        const cp = std.unicode.utf8Decode(raw[start .. start + n]) catch return error.InvalidUtf8;
        if (!isUnicodeSpaceExceptNel(cp)) break;
        start += n;
    }
    var end: usize = raw.len;
    while (end > start) {
        var k = end - 1;
        while (k > start and (raw[k] & 0xC0) == 0x80) k -= 1;
        const cp = std.unicode.utf8Decode(raw[k..end]) catch return error.InvalidUtf8;
        if (!isUnicodeSpaceExceptNel(cp)) break;
        end = k;
    }
    const trimmed = raw[start..end];
    if (trimmed.len == 0) return null;
    const view = std.unicode.Utf8View.init(trimmed) catch return error.InvalidUtf8;
    var it = view.iterator();
    var count: usize = 0;
    while (it.nextCodepoint()) |cp| {
        if (isControlCodepoint(cp)) return error.ControlChar;
        count += 1;
        if (count > max_title_chars) return error.TooLong;
    }
    return trimmed;
}

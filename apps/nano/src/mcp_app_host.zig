//! Pure SEP-1865 (`2026-01-26`) MCP Apps host protocol, CSP sanitizer/builder,
//! theme CSS variable mapper, and isolated `srcdoc` bridge HTML generator.
const std = @import("std");
const nanoui = @import("nanoui");
const theme = @import("theme.zig");
const json = std.json;
const Allocator = std.mem.Allocator;

pub const protocol_version = "2026-01-26";
pub const host_name = "CodeGraff";
/// Harness's own version (`Cargo.toml`), as the engine reports it.
pub const host_version = @import("build_info").version;
pub const max_bridge_message_bytes: usize = 512 * 1024;
pub const max_html_bytes: usize = 4 * 1024 * 1024;

pub const rpc_err_method_not_found: i32 = -32601;
pub const rpc_err_invalid_params: i32 = -32602;
pub const rpc_err_internal: i32 = -32603;
/// Server-defined JSON-RPC errors the host answers with.
pub const rpc_err_failed: i32 = -32000;
pub const rpc_err_declined: i32 = -32001;
pub const rpc_err_busy: i32 = -32002;
pub const rpc_err_not_allowed: i32 = -32003;

/// How deep and how large a JSON value from an app or a synced part may be
/// before the host stringifies it. `std.json.Stringify` panics past 256
/// levels (its nesting bit stack), and parsing accepts any depth.
pub const max_json_depth: usize = 64;
pub const max_json_nodes: usize = 50_000;

/// Whether `v` nests at most `max_depth` levels and holds at most
/// `max_nodes` values. Recursion stops one level past the limit.
pub fn jsonBounded(v: json.Value, max_depth: usize, max_nodes: usize) bool {
    var nodes: usize = 0;
    return boundedAt(v, 1, max_depth, max_nodes, &nodes);
}

fn boundedAt(v: json.Value, depth: usize, max_depth: usize, max_nodes: usize, nodes: *usize) bool {
    nodes.* += 1;
    if (nodes.* > max_nodes) return false;
    switch (v) {
        .array => |arr| {
            if (depth > max_depth) return false;
            for (arr.items) |item| if (!boundedAt(item, depth + 1, max_depth, max_nodes, nodes)) return false;
        },
        .object => |obj| {
            if (depth > max_depth) return false;
            var it = obj.iterator();
            while (it.next()) |e| if (!boundedAt(e.value_ptr.*, depth + 1, max_depth, max_nodes, nodes)) return false;
        },
        else => {},
    }
    return true;
}

pub const DisplayMode = enum {
    inline_mode,
    fullscreen,

    pub fn asWireString(self: DisplayMode) []const u8 {
        return switch (self) {
            .inline_mode => "inline",
            .fullscreen => "fullscreen",
        };
    }

    pub fn parse(raw: []const u8) ?DisplayMode {
        if (std.mem.eql(u8, raw, "inline")) return .inline_mode;
        if (std.mem.eql(u8, raw, "fullscreen")) return .fullscreen;
        return null;
    }
};

pub const Csp = struct {
    resource_domains: []const []const u8 = &.{},
    connect_domains: []const []const u8 = &.{},
    frame_domains: []const []const u8 = &.{},
};

pub const HostAccount = struct {
    codegraff_email: ?[]const u8 = null,
    harness_email: ?[]const u8 = null,
    active_harness: ?[]const u8 = null,
    active_model: ?[]const u8 = null,
};

const WireHostAccount = struct {
    codegraffEmail: ?[]const u8 = null,
    harnessEmail: ?[]const u8 = null,
    activeHarness: ?[]const u8 = null,
    activeModel: ?[]const u8 = null,
};

pub fn accountFingerprint(acct: HostAccount) u64 {
    var h = std.hash.Wyhash.init(0x4143_4354);
    inline for (.{ acct.codegraff_email, acct.harness_email, acct.active_harness, acct.active_model }) |opt| {
        if (opt) |s| {
            h.update(&.{1});
            h.update(s);
        } else {
            h.update(&.{0});
        }
    }
    return h.final();
}

pub const RpcId = union(enum) {
    int: i64,
    str: []const u8,
};

pub const OwnedRpcId = union(enum) {
    int: i64,
    str: []u8,

    pub fn dupe(gpa: Allocator, id: RpcId) !OwnedRpcId {
        return switch (id) {
            .int => |v| .{ .int = v },
            .str => |s| .{ .str = try gpa.dupe(u8, s) },
        };
    }

    pub fn asRef(self: *const OwnedRpcId) RpcId {
        return switch (self.*) {
            .int => |v| .{ .int = v },
            .str => |s| .{ .str = s },
        };
    }

    pub fn deinit(self: *OwnedRpcId, gpa: Allocator) void {
        switch (self.*) {
            .int => {},
            .str => |s| gpa.free(s),
        }
    }
};

pub const BridgeMessage = struct {
    id: ?RpcId = null,
    method: []const u8,
    params: ?json.Value = null,
};

pub const ParsedBridgeMessage = struct {
    arena: std.heap.ArenaAllocator,
    msg: BridgeMessage,

    pub fn deinit(self: *ParsedBridgeMessage) void {
        self.arena.deinit();
    }
};

fn isAsciiControlOrSpace(b: u8) bool {
    return b <= 0x20 or b >= 0x7f;
}

fn isValidPort(port_str: []const u8) bool {
    if (port_str.len == 0 or port_str.len > 5) return false;
    const port = std.fmt.parseUnsigned(u16, port_str, 10) catch return false;
    return port >= 1;
}

fn parseAuthorityHost(authority: []const u8) ?[]const u8 {
    if (authority.len == 0) return null;
    if (authority[0] == '[') {
        const close_idx = std.mem.indexOfScalar(u8, authority, ']') orelse return null;
        if (close_idx <= 1) return null;
        const inner = authority[1..close_idx];
        for (inner) |ch| {
            const ok = std.ascii.isHex(ch) or ch == ':' or ch == '.';
            if (!ok) return null;
        }
        const host = authority[0 .. close_idx + 1];
        const rest = authority[close_idx + 1 ..];
        if (rest.len > 0) {
            if (rest[0] != ':' or !isValidPort(rest[1..])) return null;
        }
        return host;
    }

    if (std.mem.indexOfAny(u8, authority, "[]/@\\") != null) return null;
    var host = authority;
    if (std.mem.indexOfScalar(u8, authority, ':')) |colon| {
        if (std.mem.lastIndexOfScalar(u8, authority, ':') != colon) return null;
        if (!isValidPort(authority[colon + 1 ..])) return null;
        host = authority[0..colon];
    }
    if (host.len == 0) return null;
    if (host[0] == '.' or host[host.len - 1] == '.' or host[0] == '-' or host[host.len - 1] == '-') return null;
    for (host) |ch| {
        const ok = std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '-';
        if (!ok) return null;
    }
    return host;
}

fn isLoopbackHost(host: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(host, "localhost")) return true;
    if (std.mem.eql(u8, host, "127.0.0.1")) return true;
    if (std.ascii.eqlIgnoreCase(host, "[::1]")) return true;
    return false;
}

/// Validates one origin entry from `_meta.ui.csp`.
/// Accepts only `https://<host>[:port]` or loopback `http://127.0.0.1[:port]`,
/// `http://localhost[:port]`, `http://[::1][:port]` (with optional trailing `/`).
pub fn validateCspOrigin(raw: []const u8) bool {
    if (raw.len == 0 or raw.len > 256) return false;
    for (raw) |b| {
        if (isAsciiControlOrSpace(b)) return false;
        switch (b) {
            '*', '?', '#', '@', ';', '\'', '"', '\\', '<', '>' => return false,
            else => {},
        }
    }
    const trimmed = if (raw[raw.len - 1] == '/') raw[0 .. raw.len - 1] else raw;
    if (std.mem.startsWith(u8, trimmed, "https://")) {
        const auth = trimmed["https://".len..];
        return parseAuthorityHost(auth) != null;
    }
    if (std.mem.startsWith(u8, trimmed, "http://")) {
        const auth = trimmed["http://".len..];
        const host = parseAuthorityHost(auth) orelse return false;
        return isLoopbackHost(host);
    }
    return false;
}

/// Validates a `ui/open-link` URL before opening it outside the sandbox.
/// Accepts only `https://...` or loopback `http://127.0.0.1|localhost|[::1]`.
pub fn validateOpenLinkUrl(raw: []const u8) bool {
    if (raw.len == 0 or raw.len > 2048) return false;
    for (raw) |b| {
        if (isAsciiControlOrSpace(b) or b == '\\') return false;
    }
    const rest, const require_loopback = if (std.mem.startsWith(u8, raw, "https://"))
        .{ raw["https://".len..], false }
    else if (std.mem.startsWith(u8, raw, "http://"))
        .{ raw["http://".len..], true }
    else
        return false;

    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    const auth = rest[0..end];
    if (std.mem.indexOfScalar(u8, auth, '@') != null) return false;
    const host = parseAuthorityHost(auth) orelse return false;
    if (require_loopback and !isLoopbackHost(host)) return false;
    return true;
}

/// Checks whether a destination `url` matches one sanitized `origin` (`https://host[:port]`).
pub fn urlMatchesOrigin(url: []const u8, origin: []const u8) bool {
    if (!validateCspOrigin(origin)) return false;
    const clean_origin = if (origin[origin.len - 1] == '/') origin[0 .. origin.len - 1] else origin;
    if (!std.mem.startsWith(u8, url, clean_origin)) return false;
    if (url.len == clean_origin.len) return true;
    const next = url[clean_origin.len];
    return next == '/' or next == '?' or next == '#';
}

fn writeValidatedOrigins(wr: *std.Io.Writer, domains: []const []const u8, had_prior_tokens: bool) !bool {
    var wrote_any = had_prior_tokens;
    for (domains) |raw| {
        const trimmed = std.mem.trim(u8, raw, " \t\r\n");
        if (!validateCspOrigin(trimmed)) continue;
        const clean = if (trimmed[trimmed.len - 1] == '/') trimmed[0 .. trimmed.len - 1] else trimmed;
        if (wrote_any) try wr.writeByte(' ');
        try wr.writeAll(clean);
        wrote_any = true;
    }
    return wrote_any;
}

/// The directives a declared resource origin reaches (SEP-1865
/// `resourceDomains`: "Maps to img-src, script-src, style-src, font-src,
/// media-src"), each after its own inline or data sources.
fn writeResourceDirectives(wr: *std.Io.Writer, resource_domains: []const []const u8) !void {
    try wr.writeAll("; script-src 'unsafe-inline'");
    _ = try writeValidatedOrigins(wr, resource_domains, true);
    try wr.writeAll("; style-src 'unsafe-inline'");
    _ = try writeValidatedOrigins(wr, resource_domains, true);
    try wr.writeAll("; img-src data: blob:");
    _ = try writeValidatedOrigins(wr, resource_domains, true);
    try wr.writeAll("; media-src data: blob:");
    _ = try writeValidatedOrigins(wr, resource_domains, true);
    try wr.writeAll("; font-src data:");
    _ = try writeValidatedOrigins(wr, resource_domains, true);
}

/// Builds the `<meta http-equiv="Content-Security-Policy">` string injected into the sandboxed `srcdoc` app.
/// Default deny: no `'self'` (the frame's origin is opaque, and `'self'`
/// would name the `mcp-app://` shell), no eval, no plugins, no forms, no
/// `<base>`. The origins in `csp` are the ones the person allowed
/// (`mcp_app_policy.approvedFor`), already canonical.
pub fn buildAppCsp(gpa: Allocator, csp: Csp) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const wr = &aw.writer;

    try wr.writeAll("default-src 'none'");
    try writeResourceDirectives(wr, csp.resource_domains);

    try wr.writeAll("; connect-src ");
    if (!(try writeValidatedOrigins(wr, csp.connect_domains, false))) {
        try wr.writeAll("'none'");
    }

    try wr.writeAll("; frame-src ");
    if (!(try writeValidatedOrigins(wr, csp.frame_domains, false))) {
        try wr.writeAll("'none'");
    }

    try wr.writeAll("; object-src 'none'; form-action 'none'; base-uri 'none'");
    return aw.toOwnedSlice();
}

/// Baseline outer shell CSP string (`mcp-app://host/<session-id>`).
pub fn buildShellCsp() []const u8 {
    return "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-src 'self' about:; child-src 'self' about:; object-src 'none'; form-action 'none'; base-uri 'none'";
}

/// Outer shell HTTP header CSP including sanitized app domains so WebKit's `srcdoc`
/// CSP inheritance permits validated `resourceDomains` / `connectDomains` / `frameDomains`
/// while enforcing `default-src 'none'`, `form-action 'none'`, and `base-uri 'none'`.
pub fn buildShellHeaderCsp(gpa: Allocator, csp: Csp) ![]u8 {
    if (csp.resource_domains.len == 0 and csp.connect_domains.len == 0 and csp.frame_domains.len == 0) {
        return gpa.dupe(u8, buildShellCsp());
    }
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const wr = &aw.writer;
    try wr.writeAll("default-src 'none'");
    try writeResourceDirectives(wr, csp.resource_domains);
    try wr.writeAll("; connect-src ");
    if (!(try writeValidatedOrigins(wr, csp.connect_domains, false))) {
        try wr.writeAll("'none'");
    }
    try wr.writeAll("; frame-src 'self' about:");
    _ = try writeValidatedOrigins(wr, csp.frame_domains, true);
    try wr.writeAll("; child-src 'self' about:");
    _ = try writeValidatedOrigins(wr, csp.frame_domains, true);
    try wr.writeAll("; object-src 'none'; form-action 'none'; base-uri 'none'");
    return aw.toOwnedSlice();
}

fn writeHtmlAttrEscaped(wr: *std.Io.Writer, text: []const u8) !void {
    for (text) |ch| switch (ch) {
        '&' => try wr.writeAll("&amp;"),
        '"' => try wr.writeAll("&quot;"),
        '\'' => try wr.writeAll("&#39;"),
        '<' => try wr.writeAll("&lt;"),
        '>' => try wr.writeAll("&gt;"),
        else => try wr.writeByte(ch),
    };
}

/// Where the CSP `<meta>` goes: before anything that can run. Leading
/// whitespace, comments and a doctype are skipped (a meta ahead of the
/// doctype would put the page in quirks mode); everything else, a `<head`
/// inside a comment or a script included, comes after the meta. The parser
/// puts a meta that opens the document into the implied `<head>`.
pub fn metaCspOffset(html: []const u8) usize {
    var i: usize = 0;
    if (std.mem.startsWith(u8, html, "\xEF\xBB\xBF")) i = 3;
    while (true) {
        while (i < html.len and std.ascii.isWhitespace(html[i])) i += 1;
        if (std.mem.startsWith(u8, html[i..], "<!--")) {
            const end = std.mem.indexOfPos(u8, html, i + 4, "-->") orelse return i;
            i = end + 3;
            continue;
        }
        if (html.len - i >= 9 and std.ascii.eqlIgnoreCase(html[i .. i + 9], "<!doctype")) {
            const end = std.mem.indexOfScalarPos(u8, html, i, '>') orelse return i;
            i = end + 1;
            continue;
        }
        return i;
    }
}

pub fn injectMetaCsp(gpa: Allocator, raw_html: []const u8, app_csp: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const wr = &aw.writer;
    const at = metaCspOffset(raw_html);
    try wr.writeAll(raw_html[0..at]);
    try wr.writeAll("<meta http-equiv=\"Content-Security-Policy\" content=\"");
    try writeHtmlAttrEscaped(wr, app_csp);
    try wr.writeAll("\">");
    try wr.writeAll(raw_html[at..]);
    return aw.toOwnedSlice();
}

/// Wraps untrusted app HTML inside an opaque-origin `sandbox="allow-scripts"` iframe
/// (`srcdoc`) with a strict `postMessage` JSON-RPC 2.0 allowlist bridge to `webkit.messageHandlers.mcpApp`.
pub fn buildHostShellHtml(gpa: Allocator, raw_html: []const u8, csp: Csp) ![]u8 {
    return buildHostShellHtmlWith(gpa, raw_html, csp, true);
}

/// `buildHostShellHtml`; `meta` false leaves the app's own CSP meta out, so
/// a test can check that the shell's header CSP alone reaches the frame.
pub fn buildHostShellHtmlWith(gpa: Allocator, raw_html: []const u8, csp: Csp, meta: bool) ![]u8 {
    return buildHostShellHtmlOpts(gpa, raw_html, csp, .{ .meta = meta });
}

pub const ShellOptions = struct {
    meta: bool = true,
    /// The frame's `allow` attribute (`mcp_app_policy.allowAttribute`):
    /// only `camera` and `microphone`, separated by `; `. Empty: none.
    allow: []const u8 = "",
};

/// Only the Permissions Policy names this host may put on the frame.
fn allowAttributeSafe(allow: []const u8) bool {
    var it = std.mem.splitSequence(u8, allow, "; ");
    while (it.next()) |name| {
        if (!std.mem.eql(u8, name, "camera") and !std.mem.eql(u8, name, "microphone")) return false;
    }
    return true;
}

pub fn buildHostShellHtmlOpts(gpa: Allocator, raw_html: []const u8, csp: Csp, opts: ShellOptions) ![]u8 {
    const meta = opts.meta;
    if (raw_html.len > max_html_bytes) return error.HtmlTooLarge;
    if (opts.allow.len > 0 and !allowAttributeSafe(opts.allow)) return error.InvalidAllow;
    const app_csp = try buildAppCsp(gpa, csp);
    defer gpa.free(app_csp);
    const app_with_csp = if (meta) try injectMetaCsp(gpa, raw_html, app_csp) else try gpa.dupe(u8, raw_html);
    defer gpa.free(app_with_csp);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const wr = &aw.writer;

    try wr.writeAll(
        \\<!doctype html>
        \\<html><head><meta charset="utf-8"><style>
        \\html,body{margin:0;padding:0;width:100%;height:100%;overflow:hidden;background:transparent;}
        \\#mcp-app-frame{width:100%;height:100%;border:0;display:block;}
        \\</style></head><body><iframe id="mcp-app-frame" sandbox="allow-scripts" referrerpolicy="no-referrer"
    );
    if (opts.allow.len > 0) {
        // Listing a feature grants nothing: each capture still asks the
        // host (`requestPermission`), which asks the person.
        try wr.writeAll(" allow=\"");
        try writeHtmlAttrEscaped(wr, opts.allow);
        try wr.writeByte('"');
    }
    try wr.writeAll(" srcdoc=\"");
    try writeHtmlAttrEscaped(wr, app_with_csp);
    try wr.writeAll(
        \\"></iframe><script>
        \\(function(){
        \\  var frame=document.getElementById('mcp-app-frame');
        \\  var loads=0;
        \\  var detached=false;
        \\  var outbox=[];
        \\  // Ids of the requests the host sent the app (ui/resource-teardown):
        \\  // the only responses that cross back, each once, rebuilt here.
        \\  var asked={};
        \\  var allowed={
        \\    'ui/initialize':1,
        \\    'ui/notifications/initialized':1,
        \\    'ui/notifications/size-changed':1,
        \\    'tools/call':1,
        \\    'ui/update-model-context':1,
        \\    'ui/open-link':1,
        \\    'ui/request-display-mode':1,
        \\    'ui/message':1
        \\  };
        \\  function bridge(raw){
        \\    if(window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.mcpApp){
        \\      window.webkit.messageHandlers.mcpApp.postMessage(raw);
        \\    }
        \\  }
        \\  function flush(){
        \\    if(detached||loads!==1||!frame||!frame.contentWindow)return;
        \\    while(outbox.length>0){
        \\      // The app frame's origin is opaque, which postMessage can't
        \\      // name; detaching on navigation keeps '*' to this document.
        \\      frame.contentWindow.postMessage(outbox.shift(),'*');
        \\    }
        \\  }
        \\  frame.addEventListener('load',function(){
        \\    loads++;
        \\    if(loads===1){flush();return;}
        \\    // The app's document navigated or reloaded itself: its CSP meta and
        \\    // the bridge belong to the first document only. Remove it, say so.
        \\    if(detached)return;
        \\    detached=true;
        \\    outbox=[];
        \\    try{frame.remove();}catch(_){}
        \\    frame=null;
        \\    bridge('{"jsonrpc":"2.0","method":"host/frame-navigated"}');
        \\  });
        \\  window.addEventListener('message',function(ev){
        \\    if(detached||loads!==1||!frame||ev.source!==frame.contentWindow)return;
        \\    var d=ev.data;
        \\    if(!d||typeof d!=='object'||d.jsonrpc!=='2.0')return;
        \\    if(d.method===undefined){
        \\      // A response: only to a request the host itself sent, and only
        \\      // whether it was a result or an error; nothing the app wrote.
        \\      var key=typeof d.id==='number'?String(d.id):null;
        \\      if(key===null||!Object.prototype.hasOwnProperty.call(asked,key))return;
        \\      delete asked[key];
        \\      bridge(JSON.stringify(d.error!==undefined?{jsonrpc:'2.0',id:d.id,error:{code:-32000,message:'error'}}:{jsonrpc:'2.0',id:d.id,result:{}}));
        \\      return;
        \\    }
        \\    if(typeof d.method!=='string')return;
        \\    if(!Object.prototype.hasOwnProperty.call(allowed,d.method)){
        \\      // Answered here: an unlisted method never reaches the host.
        \\      if(d.id!==undefined&&d.id!==null)ev.source.postMessage({jsonrpc:'2.0',id:d.id,error:{code:-32601,message:'Method not found'}},'*');
        \\      return;
        \\    }
        \\    var raw;
        \\    try{raw=JSON.stringify(d);}catch(_){return;}
        \\    if(!raw||raw.length>524288)return;
        \\    bridge(raw);
        \\  });
        \\  window.__mcpHostDeliver=function(b64){
        \\    if(detached)return;
        \\    var bin=atob(b64);
        \\    var bytes=new Uint8Array(bin.length);
        \\    for(var i=0;i<bin.length;i++)bytes[i]=bin.charCodeAt(i);
        \\    var text=new TextDecoder('utf-8').decode(bytes);
        \\    var msg=JSON.parse(text);
        \\    if(msg&&typeof msg.method==='string'&&typeof msg.id==='number')asked[String(msg.id)]=1;
        \\    outbox.push(msg);
        \\    flush();
        \\  };
        \\})();
        \\</script></body></html>
    );
    return aw.toOwnedSlice();
}

pub fn formatHexColor(buf: *[7]u8, col: nanoui.ui.Color) []const u8 {
    const r = toChannelByte(col.r);
    const g = toChannelByte(col.g);
    const b = toChannelByte(col.b);
    return std.fmt.bufPrint(buf, "#{x:0>2}{x:0>2}{x:0>2}", .{ r, g, b }) catch "#000000";
}

fn toChannelByte(v: f32) u8 {
    const clamped = std.math.clamp(v, 0.0, 1.0);
    return @intFromFloat(@round(clamped * 255.0));
}

/// Every theme role `writeHostContextFields` sends, so a theme that changes
/// any of them reaches the app (`ui/notifications/host-context-changed`).
pub fn colorFingerprint(k: theme.Colors) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(&.{@intFromBool(k.dark)});
    inline for (.{ k.background, k.panel, k.raised, k.sidebar, k.text, k.muted, k.faint, k.accent, k.on_accent, k.caret, k.border, k.border_strong, k.danger, k.warning, k.success }) |col| {
        const rgb = [3]u8{ toChannelByte(col.r), toChannelByte(col.g), toChannelByte(col.b) };
        h.update(&rgb);
    }
    return h.final();
}

/// The type an app should match: the system's own faces (the bundled
/// Nanosans isn't installed where the app's frame could load it) and the
/// desktop's compact scale (DESIGN.md: 11, 12 and 13 px; 15 for a title).
pub const font_sans = "-apple-system, BlinkMacSystemFont, \"Segoe UI\", system-ui, sans-serif";
pub const font_mono = "ui-monospace, \"SF Mono\", Menlo, Consolas, monospace";

/// `hostContext.styles.variables` (SEP-1865 "Theming"): the standard
/// names an app's stylesheet reads, mapped from the theme's roles. The
/// tinted fills are the hue over the panel's background, as the desktop's
/// own chips are. The last five are this host's older names, kept for apps
/// written against them.
pub fn styleVariables(k: theme.Colors, out: *[style_variable_count]StyleVariable, bufs: *[style_variable_count][7]u8) []const StyleVariable {
    const bg = k.background;
    const secondary_bg = if (k.panel.a > 0) k.panel else k.raised;
    const tint: f32 = if (k.dark) 0.16 else 0.12;
    const ring = if (k.caret.a > 0) k.caret else k.accent;
    const colors = [_]struct { []const u8, nanoui.ui.Color }{
        .{ "--color-background-primary", bg },
        .{ "--color-background-secondary", secondary_bg },
        .{ "--color-background-tertiary", k.sidebar },
        .{ "--color-background-inverse", k.text },
        .{ "--color-background-info", bg.mix(k.accent, tint) },
        .{ "--color-background-danger", bg.mix(k.danger, tint) },
        .{ "--color-background-success", bg.mix(k.success, tint) },
        .{ "--color-background-warning", bg.mix(k.warning, tint) },
        .{ "--color-background-disabled", bg.mix(k.text, 0.06) },
        .{ "--color-text-primary", k.text },
        .{ "--color-text-secondary", k.muted },
        .{ "--color-text-tertiary", k.faint },
        .{ "--color-text-inverse", bg },
        .{ "--color-text-info", k.accent },
        .{ "--color-text-danger", k.danger },
        .{ "--color-text-success", k.success },
        .{ "--color-text-warning", k.warning },
        .{ "--color-text-disabled", k.faint },
        .{ "--color-border-primary", k.border },
        .{ "--color-border-secondary", k.border_strong },
        .{ "--color-border-tertiary", k.border },
        .{ "--color-border-inverse", k.text },
        .{ "--color-border-info", k.accent },
        .{ "--color-border-danger", k.danger },
        .{ "--color-border-success", k.success },
        .{ "--color-border-warning", k.warning },
        .{ "--color-border-disabled", k.border },
        .{ "--color-ring-primary", ring },
        .{ "--color-ring-info", k.accent },
        .{ "--color-ring-danger", k.danger },
        .{ "--color-ring-success", k.success },
        .{ "--color-ring-warning", k.warning },
        .{ "--color-accent-primary", k.accent },
        .{ "--color-accent-text", k.on_accent },
        .{ "--color-danger", k.danger },
        .{ "--color-warning", k.warning },
        .{ "--color-success", k.success },
    };
    const fixed = [_]StyleVariable{
        .{ .name = "--font-sans", .value = font_sans },
        .{ .name = "--font-mono", .value = font_mono },
        .{ .name = "--font-weight-normal", .value = "400" },
        .{ .name = "--font-weight-medium", .value = "500" },
        .{ .name = "--font-weight-semibold", .value = "600" },
        .{ .name = "--font-weight-bold", .value = "700" },
        .{ .name = "--font-text-xs-size", .value = "11px" },
        .{ .name = "--font-text-sm-size", .value = "12px" },
        .{ .name = "--font-text-md-size", .value = "13px" },
        .{ .name = "--font-text-lg-size", .value = "15px" },
        .{ .name = "--font-text-xs-line-height", .value = "16px" },
        .{ .name = "--font-text-sm-line-height", .value = "18px" },
        .{ .name = "--font-text-md-line-height", .value = "20px" },
        .{ .name = "--font-text-lg-line-height", .value = "22px" },
        .{ .name = "--border-radius-xs", .value = "4px" },
        .{ .name = "--border-radius-sm", .value = "6px" },
        .{ .name = "--border-radius-md", .value = "8px" },
        .{ .name = "--border-radius-lg", .value = "12px" },
        .{ .name = "--border-radius-xl", .value = "16px" },
        .{ .name = "--border-radius-full", .value = "9999px" },
        .{ .name = "--border-width-regular", .value = "1px" },
    };
    for (colors, 0..) |c, i| out[i] = .{ .name = c[0], .value = formatHexColor(&bufs[i], c[1]) };
    for (fixed, 0..) |f, i| out[colors.len + i] = f;
    return out[0 .. colors.len + fixed.len];
}

pub const StyleVariable = struct { name: []const u8, value: []const u8 };
pub const style_variable_count = 37 + 21;

/// `acct` is null unless the person shared their account with this server
/// (Settings → MCP servers); then no account field is sent at all.
fn writeHostContextFields(wr: *std.Io.Writer, k: theme.Colors, mode: DisplayMode, acct: ?HostAccount, fullscreen_offered: bool) !void {
    try wr.writeAll("\"theme\":");
    try json.Stringify.value(if (k.dark) @as([]const u8, "dark") else "light", .{}, wr);
    try wr.writeAll(",\"displayMode\":");
    try json.Stringify.value(mode.asWireString(), .{}, wr);
    // Only the modes both this host and the app list (Q3).
    try wr.writeAll(if (fullscreen_offered) ",\"availableDisplayModes\":[\"inline\",\"fullscreen\"]" else ",\"availableDisplayModes\":[\"inline\"]");
    try wr.writeAll(",\"platform\":\"desktop\",\"userAgent\":");
    try json.Stringify.value(host_name ++ "/" ++ host_version, .{}, wr);
    if (acct) |ac| {
        try wr.writeAll(",\"account\":");
        try json.Stringify.value(WireHostAccount{
            .codegraffEmail = ac.codegraff_email,
            .harnessEmail = ac.harness_email,
            .activeHarness = ac.active_harness,
            .activeModel = ac.active_model,
        }, .{ .emit_null_optional_fields = false }, wr);
    }
    try wr.writeAll(",\"styles\":{\"variables\":{");
    var vars: [style_variable_count]StyleVariable = undefined;
    var bufs: [style_variable_count][7]u8 = undefined;
    for (styleVariables(k, &vars, &bufs), 0..) |v, idx| {
        if (idx > 0) try wr.writeByte(',');
        try json.Stringify.value(v.name, .{}, wr);
        try wr.writeByte(':');
        try json.Stringify.value(v.value, .{}, wr);
    }
    try wr.writeAll("}}");
}

fn writeRpcId(wr: *std.Io.Writer, id: RpcId) !void {
    switch (id) {
        .int => |v| try wr.print("{d}", .{v}),
        .str => |s| try json.Stringify.value(s, .{}, wr),
    }
}

pub fn buildInitializeResult(gpa: Allocator, id: RpcId, k: theme.Colors, mode: DisplayMode, acct: ?HostAccount) ![]u8 {
    return buildInitializeResultWith(gpa, id, k, mode, acct, .{});
}

/// What else a real app is told (docs/test-plans/mcp-apps-real-apps.md
/// A1, A3, A7, B2, B3): the modes it is offered, its container, the
/// locale and time zone, the call's tool, and what its sandbox holds.
pub const ContextExtra = struct {
    /// `availableDisplayModes`: the host's modes the app also lists.
    fullscreen_offered: bool = false,
    container: ?struct { width: u32, height: u32 } = null,
    locale: ?[]const u8 = null,
    time_zone: ?[]const u8 = null,
    /// The call's own `tools/list` entry, as JSON (`hostContext.toolInfo.tool`).
    tool_json: ?[]const u8 = null,
    /// `hostCapabilities.sandbox`, at `ui/initialize` only.
    sandbox: ?Sandbox = null,
};

pub const Sandbox = struct {
    /// What the app's frame may load: the origins the person allowed.
    csp: Csp = .{},
    camera: bool = false,
    microphone: bool = false,
};

fn writeExtraContext(wr: *std.Io.Writer, x: ContextExtra) !void {
    if (x.container) |d| try wr.print(",\"containerDimensions\":{{\"width\":{d},\"height\":{d}}}", .{ d.width, d.height });
    if (x.locale) |l| {
        try wr.writeAll(",\"locale\":");
        try json.Stringify.value(l, .{}, wr);
    }
    if (x.time_zone) |tz| {
        try wr.writeAll(",\"timeZone\":");
        try json.Stringify.value(tz, .{}, wr);
    }
    try wr.writeAll(",\"deviceCapabilities\":{\"touch\":false,\"hover\":true}");
    try wr.writeAll(",\"safeAreaInsets\":{\"top\":0,\"right\":0,\"bottom\":0,\"left\":0}");
    // The session keeps only a bounded JSON object it stringified itself.
    if (x.tool_json) |t| if (t.len > 1 and t[0] == '{') {
        try wr.writeAll(",\"toolInfo\":{\"tool\":");
        try wr.writeAll(t);
        try wr.writeByte('}');
    };
}

fn writeOriginList(wr: *std.Io.Writer, list: []const []const u8) !void {
    try wr.writeByte('[');
    var n: usize = 0;
    for (list) |o| {
        if (!validateCspOrigin(o)) continue;
        if (n > 0) try wr.writeByte(',');
        try json.Stringify.value(o, .{}, wr);
        n += 1;
    }
    try wr.writeByte(']');
}

fn writeSandbox(wr: *std.Io.Writer, sb: Sandbox) !void {
    try wr.writeAll(",\"sandbox\":{\"permissions\":{");
    var n: usize = 0;
    inline for (.{ "camera", "microphone" }) |name| if (@field(sb, name)) {
        if (n > 0) try wr.writeByte(',');
        try wr.writeAll("\"" ++ name ++ "\":{}");
        n += 1;
    };
    try wr.writeAll("},\"csp\":{\"resourceDomains\":");
    try writeOriginList(wr, sb.csp.resource_domains);
    try wr.writeAll(",\"connectDomains\":");
    try writeOriginList(wr, sb.csp.connect_domains);
    try wr.writeAll(",\"frameDomains\":");
    try writeOriginList(wr, sb.csp.frame_domains);
    try wr.writeAll("}}");
}

pub fn buildInitializeResultWith(gpa: Allocator, id: RpcId, k: theme.Colors, mode: DisplayMode, acct: ?HostAccount, extra: ContextExtra) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const wr = &aw.writer;

    try wr.writeAll("{\"jsonrpc\":\"2.0\",\"id\":");
    try writeRpcId(wr, id);
    try wr.writeAll(",\"result\":{\"protocolVersion\":");
    try json.Stringify.value(protocol_version, .{}, wr);
    try wr.writeAll(",\"hostInfo\":{\"name\":");
    try json.Stringify.value(host_name, .{}, wr);
    try wr.writeAll(",\"version\":");
    try json.Stringify.value(host_version, .{}, wr);
    try wr.writeAll("},\"hostCapabilities\":{\"openLinks\":{},\"serverTools\":{},\"message\":{}");
    if (extra.sandbox) |sb| try writeSandbox(wr, sb);
    try wr.writeAll("},\"hostContext\":{");
    try writeHostContextFields(wr, k, mode, acct, extra.fullscreen_offered);
    try writeExtraContext(wr, extra);
    try wr.writeAll("}}}");
    return aw.toOwnedSlice();
}

pub fn buildHostContextChangedNotification(gpa: Allocator, k: theme.Colors, mode: DisplayMode, acct: ?HostAccount) ![]u8 {
    return buildHostContextChangedWith(gpa, k, mode, acct, .{});
}

pub fn buildHostContextChangedWith(gpa: Allocator, k: theme.Colors, mode: DisplayMode, acct: ?HostAccount, extra: ContextExtra) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const wr = &aw.writer;

    try wr.writeAll("{\"jsonrpc\":\"2.0\",\"method\":\"ui/notifications/host-context-changed\",\"params\":{");
    try writeHostContextFields(wr, k, mode, acct, extra.fullscreen_offered);
    var no_sandbox = extra;
    no_sandbox.sandbox = null;
    try writeExtraContext(wr, no_sandbox);
    try wr.writeAll("}}");
    return aw.toOwnedSlice();
}

pub fn buildToolInputNotification(gpa: Allocator, raw_arguments_json: []const u8) ![]u8 {
    const parsed = try json.parseFromSlice(json.Value, gpa, raw_arguments_json, .{});
    defer parsed.deinit();

    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const wr = &aw.writer;
    try wr.writeAll("{\"jsonrpc\":\"2.0\",\"method\":\"ui/notifications/tool-input\",\"params\":{\"arguments\":");
    try json.Stringify.value(parsed.value, .{}, wr);
    try wr.writeAll("}}");
    return aw.toOwnedSlice();
}

pub fn buildToolResultNotification(gpa: Allocator, raw_result_json: []const u8) ![]u8 {
    const parsed = try json.parseFromSlice(json.Value, gpa, raw_result_json, .{});
    defer parsed.deinit();

    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const wr = &aw.writer;
    try wr.writeAll("{\"jsonrpc\":\"2.0\",\"method\":\"ui/notifications/tool-result\",\"params\":");
    if (parsed.value == .object) {
        try json.Stringify.value(parsed.value, .{}, wr);
    } else {
        try wr.writeAll("{\"content\":[],\"structuredContent\":");
        try json.Stringify.value(parsed.value, .{}, wr);
        try wr.writeByte('}');
    }
    try wr.writeByte('}');
    return aw.toOwnedSlice();
}

pub fn buildRpcResult(gpa: Allocator, id: RpcId, raw_result_json: []const u8) ![]u8 {
    const parsed = try json.parseFromSlice(json.Value, gpa, raw_result_json, .{});
    defer parsed.deinit();

    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const wr = &aw.writer;
    try wr.writeAll("{\"jsonrpc\":\"2.0\",\"id\":");
    try writeRpcId(wr, id);
    try wr.writeAll(",\"result\":");
    try json.Stringify.value(parsed.value, .{}, wr);
    try wr.writeByte('}');
    return aw.toOwnedSlice();
}

pub fn buildRpcResultValue(gpa: Allocator, id: RpcId, value: anytype) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const wr = &aw.writer;
    try wr.writeAll("{\"jsonrpc\":\"2.0\",\"id\":");
    try writeRpcId(wr, id);
    try wr.writeAll(",\"result\":");
    try json.Stringify.value(value, .{}, wr);
    try wr.writeByte('}');
    return aw.toOwnedSlice();
}

pub fn buildRpcError(gpa: Allocator, id: RpcId, code: i32, message: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const wr = &aw.writer;
    try wr.writeAll("{\"jsonrpc\":\"2.0\",\"id\":");
    try writeRpcId(wr, id);
    try wr.print(",\"error\":{{\"code\":{d},\"message\":", .{code});
    try json.Stringify.value(message, .{}, wr);
    try wr.writeAll("}}");
    return aw.toOwnedSlice();
}

pub fn buildTeardownRequest(gpa: Allocator, id: u64) ![]u8 {
    return buildTeardownRequestFor(gpa, id, "closed");
}

/// `ui/resource-teardown` with the spec's `reason` (`closed`, `reload`).
pub fn buildTeardownRequestFor(gpa: Allocator, id: u64, comptime reason: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"ui/resource-teardown\",\"params\":{{\"reason\":\"" ++ reason ++ "\"}}}}", .{id});
}

/// A response the shell bridged (`{"jsonrpc":"2.0","id":N,"result"|"error":…}`,
/// only ever to a request the host sent): its integer id, else null.
pub fn parseBridgeResponseId(gpa: Allocator, raw: []const u8) ?u64 {
    if (raw.len == 0 or raw.len > 4096) return null;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const val = json.parseFromSliceLeaky(json.Value, arena.allocator(), raw, .{}) catch return null;
    if (val != .object) return null;
    const obj = val.object;
    const ver = obj.get("jsonrpc") orelse return null;
    if (ver != .string or !std.mem.eql(u8, ver.string, "2.0")) return null;
    if (obj.get("method") != null) return null;
    if (obj.get("result") == null and obj.get("error") == null) return null;
    const id = obj.get("id") orelse return null;
    if (id != .integer or id.integer < 0) return null;
    return @intCast(id.integer);
}

pub fn parseBridgeMessage(gpa: Allocator, raw: []const u8) !ParsedBridgeMessage {
    if (raw.len == 0 or raw.len > max_bridge_message_bytes) return error.BridgeMessageTooLarge;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const val = try json.parseFromSliceLeaky(json.Value, a, raw, .{});
    if (val != .object) return error.InvalidBridgeMessage;
    const obj = val.object;
    const ver = obj.get("jsonrpc") orelse return error.InvalidBridgeMessage;
    if (ver != .string or !std.mem.eql(u8, ver.string, "2.0")) return error.InvalidBridgeMessage;
    const meth = obj.get("method") orelse return error.InvalidBridgeMessage;
    if (meth != .string or meth.string.len == 0 or meth.string.len > 128) return error.InvalidBridgeMessage;

    var parsed_id: ?RpcId = null;
    if (obj.get("id")) |id_val| {
        parsed_id = switch (id_val) {
            .integer => |n| .{ .int = n },
            .string => |s| if (s.len > 0 and s.len <= 128) .{ .str = s } else return error.InvalidBridgeMessage,
            .null => null,
            else => return error.InvalidBridgeMessage,
        };
    }
    return .{
        .arena = arena,
        .msg = .{
            .id = parsed_id,
            .method = meth.string,
            .params = obj.get("params"),
        },
    };
}

test "validateCspOrigin and validateOpenLinkUrl enforce strict scheme and host boundaries" {
    const testing = std.testing;
    try testing.expect(validateCspOrigin("https://cdn.example.com"));
    try testing.expect(validateCspOrigin("https://api.example.com:8443/"));
    try testing.expect(validateCspOrigin("http://127.0.0.1:4123"));
    try testing.expect(validateCspOrigin("http://localhost:3000"));
    try testing.expect(validateCspOrigin("http://[::1]:8080"));

    try testing.expect(!validateCspOrigin("https://*.example.com"));
    try testing.expect(!validateCspOrigin("https://example.com/path"));
    try testing.expect(!validateCspOrigin("https://user@example.com"));
    try testing.expect(!validateCspOrigin("http://example.com"));
    try testing.expect(!validateCspOrigin("javascript:alert(1)"));
    try testing.expect(!validateCspOrigin("https://example.com;script-src 'unsafe-eval'"));

    try testing.expect(validateOpenLinkUrl("https://docs.example.com/guide?q=1#top"));
    try testing.expect(validateOpenLinkUrl("http://localhost:8080/preview"));
    try testing.expect(validateOpenLinkUrl("http://127.0.0.1:9999/"));
    try testing.expect(!validateOpenLinkUrl("http://192.168.1.50/admin"));
    try testing.expect(!validateOpenLinkUrl("javascript:alert(1)"));
    try testing.expect(!validateOpenLinkUrl("file:///etc/passwd"));
    try testing.expect(!validateOpenLinkUrl("data:text/html,<script>1</script>"));
    try testing.expect(!validateOpenLinkUrl("https://user:pass@example.com/"));
}

test "buildAppCsp and buildHostShellHtml enforce sandbox, meta CSP, and escaping" {
    const testing = std.testing;
    const csp_str = try buildAppCsp(testing.allocator, .{
        .resource_domains = &.{ "https://cdn.example.com", "http://evil.example.com", "https://*.bad.com" },
        .connect_domains = &.{"https://api.example.com:8443/"},
        .frame_domains = &.{},
    });
    defer testing.allocator.free(csp_str);

    try testing.expectEqualStrings(
        "default-src 'none'; script-src 'unsafe-inline' https://cdn.example.com; style-src 'unsafe-inline' https://cdn.example.com; img-src data: blob: https://cdn.example.com; media-src data: blob: https://cdn.example.com; font-src data: https://cdn.example.com; connect-src https://api.example.com:8443; frame-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'",
        csp_str,
    );

    const raw_html = "<!doctype html><html><head><title>App</title></head><body><button data-quote=\"a&b\">Go</button></body></html>";
    const shell = try buildHostShellHtml(testing.allocator, raw_html, .{
        .resource_domains = &.{"https://cdn.example.com"},
    });
    defer testing.allocator.free(shell);

    try testing.expect(std.mem.indexOf(u8, shell, "sandbox=\"allow-scripts\"") != null);
    try testing.expect(std.mem.indexOf(u8, shell, "allow-same-origin") == null);
    try testing.expect(std.mem.indexOf(u8, shell, "Content-Security-Policy") != null);
    try testing.expect(std.mem.indexOf(u8, shell, "&quot;a&amp;b&quot;") != null);
    try testing.expect(std.mem.indexOf(u8, shell, "window.__mcpHostDeliver") != null);
}

test "buildInitializeResult, parseBridgeMessage, and buildRpcError round-trip SEP-1865 JSON-RPC" {
    const testing = std.testing;
    const k = theme.colors(true);
    const init_json = try buildInitializeResult(testing.allocator, .{ .int = 42 }, k, .inline_mode, .{
        .codegraff_email = "user@example.com",
        .active_harness = "graff",
    });
    defer testing.allocator.free(init_json);

    var parsed_init = try json.parseFromSlice(json.Value, testing.allocator, init_json, .{});
    defer parsed_init.deinit();
    const res = parsed_init.value.object.get("result").?.object;
    try testing.expectEqualStrings(protocol_version, res.get("protocolVersion").?.string);
    const ctx = res.get("hostContext").?.object;
    try testing.expectEqualStrings("dark", ctx.get("theme").?.string);
    try testing.expectEqualStrings("inline", ctx.get("displayMode").?.string);
    try testing.expectEqualStrings("user@example.com", ctx.get("account").?.object.get("codegraffEmail").?.string);
    const vars = ctx.get("styles").?.object.get("variables").?.object;
    try testing.expect(vars.get("--color-background-primary").?.string.len == 7);
    try testing.expect(vars.get("--color-accent-primary").?.string[0] == '#');

    var msg = try parseBridgeMessage(testing.allocator,
        \\{"jsonrpc":"2.0","id":"req-1","method":"tools/call","params":{"name":"inspect","arguments":{"ok":true}}}
    );
    defer msg.deinit();
    try testing.expectEqualStrings("tools/call", msg.msg.method);
    try testing.expectEqualStrings("req-1", msg.msg.id.?.str);

    const err_json = try buildRpcError(testing.allocator, .{ .str = "req-1" }, rpc_err_invalid_params, "Disallowed \"quoted\" param");
    defer testing.allocator.free(err_json);
    var parsed_err = try json.parseFromSlice(json.Value, testing.allocator, err_json, .{});
    defer parsed_err.deinit();
    try testing.expectEqual(@as(i64, rpc_err_invalid_params), parsed_err.value.object.get("error").?.object.get("code").?.integer);
}

test "jsonBounded refuses values nested past the limit or holding too many nodes" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var deep: std.ArrayList(u8) = .empty;
    for (0..300) |_| try deep.append(ar, '[');
    for (0..300) |_| try deep.append(ar, ']');
    const v = try json.parseFromSliceLeaky(json.Value, ar, deep.items, .{});
    try testing.expect(!jsonBounded(v, max_json_depth, max_json_nodes));
    var ok: std.ArrayList(u8) = .empty;
    for (0..max_json_depth) |_| try ok.append(ar, '[');
    for (0..max_json_depth) |_| try ok.append(ar, ']');
    try testing.expect(jsonBounded(try json.parseFromSliceLeaky(json.Value, ar, ok.items, .{}), max_json_depth, max_json_nodes));
    try ok.insert(ar, 0, '[');
    try ok.append(ar, ']');
    try testing.expect(!jsonBounded(try json.parseFromSliceLeaky(json.Value, ar, ok.items, .{}), max_json_depth, max_json_nodes));
    const wide = try json.parseFromSliceLeaky(json.Value, ar, "[1,2,3,4,5,6]", .{});
    try testing.expect(!jsonBounded(wide, max_json_depth, 5));
    try testing.expect(jsonBounded(wide, max_json_depth, 7));
}

test "the app CSP meta comes before any script, even after a <head> inside a comment or script" {
    const testing = std.testing;
    const cases = [_]struct { html: []const u8, at: usize }{
        .{ .html = "<script>fetch('x')</script><head></head>", .at = 0 },
        .{ .html = "<!-- <head> --><script>1</script><head>", .at = 15 },
        .{ .html = "  <!doctype html>\n<script>var s='<head>'</script>", .at = 18 },
        .{ .html = "<!DOCTYPE html><html><head><title>t</title></head>", .at = 15 },
    };
    for (cases) |cs| {
        try testing.expectEqual(cs.at, metaCspOffset(cs.html));
        const out = try injectMetaCsp(testing.allocator, cs.html, "default-src 'none'");
        defer testing.allocator.free(out);
        const meta = std.mem.indexOf(u8, out, "<meta http-equiv=\"Content-Security-Policy\"").?;
        if (std.mem.indexOf(u8, out, "<script")) |script| try testing.expect(meta < script);
    }
}

test "the shell bridges only the listed methods and detaches when the app frame loads again" {
    const testing = std.testing;
    const shell = try buildHostShellHtml(testing.allocator, "<p>x</p>", .{});
    defer testing.allocator.free(shell);
    // No prefix escape hatch: an unlisted `ui/*` method never reaches Zig.
    try testing.expect(std.mem.indexOf(u8, shell, "indexOf('ui/')") == null);
    try testing.expect(std.mem.indexOf(u8, shell, "if(!Object.prototype.hasOwnProperty.call(allowed,d.method)){") != null);
    try testing.expect(std.mem.indexOf(u8, shell, "host/frame-navigated") != null);
    try testing.expect(std.mem.indexOf(u8, shell, "loads!==1") != null);
    // Nested frames reach declared origins only; the shell never needs data: or blob: frames.
    try testing.expect(std.mem.indexOf(u8, buildShellCsp(), "data:") == null);
    const header = try buildShellHeaderCsp(testing.allocator, .{ .frame_domains = &.{"https://embed.example.com"} });
    defer testing.allocator.free(header);
    try testing.expect(std.mem.indexOf(u8, header, "frame-src 'self' about: https://embed.example.com;") != null);
    try testing.expect(std.mem.indexOf(u8, header, "child-src 'self' about: https://embed.example.com;") != null);
}

test "host context carries no account unless one is shared, and Harness's real version" {
    const testing = std.testing;
    const k = theme.colors(false);
    const none = try buildInitializeResult(testing.allocator, .{ .int = 1 }, k, .inline_mode, null);
    defer testing.allocator.free(none);
    try testing.expect(std.mem.indexOf(u8, none, "account") == null);
    // Nothing reaches the model, so the host doesn't offer model context.
    try testing.expect(std.mem.indexOf(u8, none, "updateModelContext") == null);
    try testing.expectEqualStrings(@import("build_info").version, host_version);
    const changed = try buildHostContextChangedNotification(testing.allocator, k, .inline_mode, null);
    defer testing.allocator.free(changed);
    try testing.expect(std.mem.indexOf(u8, changed, "account") == null);
}

/// SEP-1865's standardized `hostContext.styles.variables` names.
const spec_variables = [_][]const u8{
    "--color-background-primary",     "--color-background-secondary",  "--color-background-tertiary",   "--color-background-inverse",
    "--color-background-ghost",       "--color-background-info",       "--color-background-danger",     "--color-background-success",
    "--color-background-warning",     "--color-background-disabled",   "--color-text-primary",          "--color-text-secondary",
    "--color-text-tertiary",          "--color-text-inverse",          "--color-text-info",             "--color-text-danger",
    "--color-text-success",           "--color-text-warning",          "--color-text-disabled",         "--color-text-ghost",
    "--color-border-primary",         "--color-border-secondary",      "--color-border-tertiary",       "--color-border-inverse",
    "--color-border-ghost",           "--color-border-info",           "--color-border-danger",         "--color-border-success",
    "--color-border-warning",         "--color-border-disabled",       "--color-ring-primary",          "--color-ring-secondary",
    "--color-ring-inverse",           "--color-ring-info",             "--color-ring-danger",           "--color-ring-success",
    "--color-ring-warning",           "--font-sans",                   "--font-mono",                   "--font-weight-normal",
    "--font-weight-medium",           "--font-weight-semibold",        "--font-weight-bold",            "--font-text-xs-size",
    "--font-text-sm-size",            "--font-text-md-size",           "--font-text-lg-size",           "--font-heading-xs-size",
    "--font-heading-sm-size",         "--font-heading-md-size",        "--font-heading-lg-size",        "--font-heading-xl-size",
    "--font-heading-2xl-size",        "--font-heading-3xl-size",       "--font-text-xs-line-height",    "--font-text-sm-line-height",
    "--font-text-md-line-height",     "--font-text-lg-line-height",    "--font-heading-xs-line-height", "--font-heading-sm-line-height",
    "--font-heading-md-line-height",  "--font-heading-lg-line-height", "--font-heading-xl-line-height", "--font-heading-2xl-line-height",
    "--font-heading-3xl-line-height", "--border-radius-xs",            "--border-radius-sm",            "--border-radius-md",
    "--border-radius-lg",             "--border-radius-xl",            "--border-radius-full",          "--border-width-regular",
    "--shadow-hairline",              "--shadow-sm",                   "--shadow-md",                   "--shadow-lg",
};
/// This host's own names from before, still sent for apps that read them.
const legacy_variables = [_][]const u8{ "--color-accent-primary", "--color-accent-text", "--color-danger", "--color-warning", "--color-success" };

test "mcp app display: host context styles an app with SEP-1865's standard variables, fonts and type, in both appearances" {
    const testing = std.testing;
    var first_text: [2][]const u8 = undefined;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_]bool{ false, true }, 0..) |dark, i| {
        const raw = try buildInitializeResult(arena.allocator(), .{ .int = 1 }, theme.colors(dark), .inline_mode, null);
        const v = try json.parseFromSliceLeaky(json.Value, arena.allocator(), raw, .{});
        const ctx = v.object.get("result").?.object.get("hostContext").?.object;
        try testing.expectEqualStrings("desktop", (ctx.get("platform") orelse return error.MissingPlatform).string);
        const vars = ctx.get("styles").?.object.get("variables").?.object;
        // Every name is the spec's (or this host's older one): an app reads
        // none of the rest.
        var it = vars.iterator();
        while (it.next()) |e| {
            const known = for (spec_variables ++ legacy_variables) |n| {
                if (std.mem.eql(u8, n, e.key_ptr.*)) break true;
            } else false;
            if (!known) std.debug.print("non-standard variable: {s}\n", .{e.key_ptr.*});
            try testing.expect(known);
        }
        // The ones an app's danger, success and warning text, focus ring,
        // fonts, sizes and corners read.
        for ([_][]const u8{
            "--color-text-danger",   "--color-text-success", "--color-text-warning", "--color-background-danger",
            "--color-border-danger", "--color-ring-primary", "--color-text-inverse", "--font-sans",
            "--font-mono",           "--font-text-md-size",  "--border-radius-md",   "--border-width-regular",
        }) |name| {
            if (vars.get(name) == null) std.debug.print("missing variable: {s}\n", .{name});
            try testing.expect(vars.get(name) != null);
        }
        try testing.expect(std.mem.indexOf(u8, vars.get("--font-sans").?.string, "sans-serif") != null);
        try testing.expect(std.mem.indexOf(u8, vars.get("--font-mono").?.string, "monospace") != null);
        first_text[i] = vars.get("--color-text-primary").?.string;
    }
    try testing.expect(!std.mem.eql(u8, first_text[0], first_text[1]));
}

test "mcp app display: a theme that changes only a status colour still reaches the app" {
    const testing = std.testing;
    const base = theme.colors(true);
    inline for (.{ "danger", "warning", "success", "faint", "border_strong", "caret" }) |field| {
        var changed = base;
        @field(changed, field) = nanoui.ui.Color.hex(0x123456);
        try testing.expect(colorFingerprint(changed) != colorFingerprint(base));
    }
}

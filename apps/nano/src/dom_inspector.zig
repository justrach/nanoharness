//! Click-element DOM inspector for embedded loopback preview tabs.
//!
//! Only activates when the user explicitly toggles Inspect on a loopback URL
//! (`localhost`, `127.0.0.1`, `[::1]`, `*.localhost`). Never injected into
//! ordinary websites, `graff-view://` snapshots, or ephemeral artifacts.
//! Captures one clicked element's CSS selector, dimensions, computed styles,
//! and optional component name and source, and formats a concise Markdown note
//! into the composer draft (never auto-sent).
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const App = @import("app.zig").App;
const Browser = @import("app_browser.zig").Browser;
const sources = @import("preview_source.zig");

pub const max_payload_bytes: usize = 8192;
pub const handler_name = "cgInspect";

pub const enable_js =
    \\(() => {
    \\  if (window.__cgInspector && window.__cgInspector.stop) window.__cgInspector.stop();
    \\  const post = (obj) => {
    \\    try { window.webkit?.messageHandlers?.cgInspect?.postMessage(JSON.stringify(obj)); } catch (_) {}
    \\  };
    \\  const box = document.createElement('div');
    \\  box.id = '__cg-inspect-box';
    \\  Object.assign(box.style, {
    \\    position: 'fixed', pointerEvents: 'none', zIndex: '2147483647',
    \\    border: '2px solid #e8a33d', background: 'rgba(232,163,61,0.14)',
    \\    borderRadius: '4px', boxSizing: 'border-box', display: 'none',
    \\    transition: 'all 40ms ease-out'
    \\  });
    \\  const tip = document.createElement('div');
    \\  tip.id = '__cg-inspect-tip';
    \\  Object.assign(tip.style, {
    \\    position: 'fixed', pointerEvents: 'none', zIndex: '2147483647',
    \\    background: '#161412', color: '#f5efe6', border: '1px solid #e8a33d',
    \\    borderRadius: '6px', padding: '3px 7px', font: '11px/1.4 ui-monospace,SFMono-Regular,monospace',
    \\    boxShadow: '0 4px 14px rgba(0,0,0,0.4)', whiteSpace: 'nowrap', display: 'none'
    \\  });
    \\  (document.body || document.documentElement).appendChild(box);
    \\  (document.body || document.documentElement).appendChild(tip);
    \\  const shortTag = (el) => {
    \\    let s = (el.tagName || 'el').toLowerCase();
    \\    if (el.id) return s + '#' + el.id;
    \\    const dt = el.getAttribute && (el.getAttribute('data-testid') || el.getAttribute('data-test-id'));
    \\    if (dt) return s + '[data-testid="' + dt + '"]';
    \\    const cls = typeof el.className === 'string' ? el.className.trim().split(/\s+/).filter(Boolean).slice(0, 2) : [];
    \\    if (cls.length) s += '.' + cls.join('.');
    \\    return s;
    \\  };
    \\  const selectorFor = (el) => {
    \\    if (!el || el.nodeType !== 1) return '';
    \\    if (el.id) return '#' + CSS.escape(el.id);
    \\    const dt = el.getAttribute('data-testid') || el.getAttribute('data-test-id');
    \\    if (dt) return '[data-testid="' + dt.replace(/"/g, '\\"') + '"]';
    \\    const parts = [];
    \\    let cur = el;
    \\    while (cur && cur.nodeType === 1 && parts.length < 4) {
    \\      let seg = cur.tagName.toLowerCase();
    \\      if (cur.id) { parts.unshift('#' + CSS.escape(cur.id)); break; }
    \\      const cls = typeof cur.className === 'string' ? cur.className.trim().split(/\s+/).filter(Boolean).slice(0, 2) : [];
    \\      if (cls.length) seg += '.' + cls.map(c => CSS.escape(c)).join('.');
    \\      else if (cur.parentElement) {
    \\        const sibs = [...cur.parentElement.children].filter(c => c.tagName === cur.tagName);
    \\        if (sibs.length > 1) seg += ':nth-of-type(' + (sibs.indexOf(cur) + 1) + ')';
    \\      }
    \\      parts.unshift(seg);
    \\      if (seg === 'body' || seg === 'html') break;
    \\      cur = cur.parentElement;
    \\    }
    \\    return parts.join(' > ');
    \\  };
    \\  const componentFor = (el) => {
    \\    try {
    \\      for (const k of Object.keys(el)) {
    \\        if (k.startsWith('__reactFiber$') || k.startsWith('__reactInternalInstance$')) {
    \\          let f = el[k];
    \\          for (let i = 0; f && i < 12; i++, f = f.return) {
    \\            const t = f.type;
    \\            const nm = t && (typeof t === 'function' ? (t.displayName || t.name) : (t.displayName || t.render?.name));
    \\            if (nm && nm[0] === nm[0].toUpperCase()) return String(nm).slice(0, 64);
    \\          }
    \\        }
    \\      }
    \\      const vue = el.__vueParentComponent?.type;
    \\      if (vue && (vue.name || vue.__name)) return String(vue.name || vue.__name).slice(0, 64);
    \\    } catch (_) {}
    \\    return '';
    \\  };
++ "\n" ++ sources.source_js ++ "\n" ++ @embedFile("inspect_marks.js") ++ "\n" ++
    \\  const onMove = (ev) => {
    \\    const el = document.elementFromPoint(ev.clientX, ev.clientY);
    \\    if (!el || el === box || el === tip) return;
    \\    const r = el.getBoundingClientRect();
    \\    box.style.display = 'block';
    \\    box.style.left = r.left + 'px'; box.style.top = r.top + 'px';
    \\    box.style.width = r.width + 'px'; box.style.height = r.height + 'px';
    \\    const comp = componentFor(el);
    \\    tip.textContent = (comp ? comp + ' · ' : '') + shortTag(el) + ' · ' + Math.round(r.width) + '×' + Math.round(r.height);
    \\    tip.style.display = 'block';
    \\    tip.style.left = Math.max(6, Math.min(window.innerWidth - 220, r.left)) + 'px';
    \\    tip.style.top = (r.top > 28 ? r.top - 26 : Math.min(window.innerHeight - 28, r.bottom + 6)) + 'px';
    \\  };
    \\  const stop = () => {
    \\    document.removeEventListener('mousemove', onMove, true);
    \\    document.removeEventListener('click', onClick, true);
    \\    document.removeEventListener('keydown', onKey, true);
    \\    box.remove(); tip.remove();
    \\    if (window.__cgInspector && window.__cgInspector.stop === stop) delete window.__cgInspector;
    \\  };
    \\  const onKey = (ev) => {
    \\    if (ev.key === 'Escape') { ev.preventDefault(); ev.stopPropagation(); stop(); post({ cancelled: true }); }
    \\  };
    \\  const onClick = (ev) => {
    \\    ev.preventDefault(); ev.stopPropagation(); ev.stopImmediatePropagation();
    \\    const el = ev.target?.nodeType === 1 ? ev.target : document.elementFromPoint(ev.clientX, ev.clientY);
    \\    stop();
    \\    if (!el) { post({ cancelled: true }); return; }
    \\    window.__cgInspectMarks.picked(el);
    \\    const cs = getComputedStyle(el);
    \\    const r = el.getBoundingClientRect();
    \\    post({
    \\      selector: selectorFor(el),
    \\      tag: (el.tagName || '').toLowerCase(),
    \\      component: componentFor(el),
    \\      source: sourceFor(el),
    \\      text: (el.innerText || el.getAttribute('aria-label') || '').trim().replace(/\s+/g, ' ').slice(0, 120),
    \\      path: location.pathname,
    \\      viewport: { width: window.innerWidth, height: window.innerHeight },
    \\      rect: { x: Math.round(r.x), y: Math.round(r.y), w: Math.round(r.width), h: Math.round(r.height) },
    \\      styles: {
    \\        display: cs.display, position: cs.position,
    \\        fontFamily: cs.fontFamily, fontSize: cs.fontSize, fontWeight: cs.fontWeight, lineHeight: cs.lineHeight,
    \\        color: cs.color, backgroundColor: cs.backgroundColor,
    \\        padding: cs.padding, margin: cs.margin, gap: cs.gap, borderRadius: cs.borderRadius
    \\      }
    \\    });
    \\  };
    \\  document.addEventListener('mousemove', onMove, true);
    \\  document.addEventListener('click', onClick, true);
    \\  document.addEventListener('keydown', onKey, true);
    \\  window.__cgInspector = { stop };
    \\})();
;

pub const disable_js = "window.__cgInspector && window.__cgInspector.stop && window.__cgInspector.stop();";

pub const ElementInfo = struct {
    selector: []const u8 = "",
    tag: []const u8 = "",
    component: []const u8 = "",
    source: Value = .null,
    text: []const u8 = "",
    path: []const u8 = "",
    viewport: ?struct { width: u16, height: u16 } = null,
    x: i64 = 0,
    y: i64 = 0,
    w: i64 = 0,
    h: i64 = 0,
    display: []const u8 = "",
    position: []const u8 = "",
    font_family: []const u8 = "",
    font_size: []const u8 = "",
    font_weight: []const u8 = "",
    line_height: []const u8 = "",
    color: []const u8 = "",
    background_color: []const u8 = "",
    padding: []const u8 = "",
    margin: []const u8 = "",
    gap: []const u8 = "",
    border_radius: []const u8 = "",
};

pub const Parsed = union(enum) {
    cancelled,
    element: ElementInfo,
};

pub fn parsePayload(a: Allocator, raw: []const u8) ?Parsed {
    if (raw.len == 0 or raw.len > max_payload_bytes) return null;
    const val = std.json.parseFromSliceLeaky(Value, a, raw, .{}) catch return null;
    if (val != .object) return null;
    if (val.object.get("cancelled")) |c| if (c == .bool and c.bool) return .cancelled;

    const selector = cleanField(a, val.object, "selector", 240);
    const tag = cleanField(a, val.object, "tag", 32);
    if (selector.len == 0 and tag.len == 0) return null;

    var info: ElementInfo = .{
        .selector = if (selector.len > 0) selector else tag,
        .tag = tag,
        .component = cleanField(a, val.object, "component", 64),
        .source = val.object.get("source") orelse .null,
        .text = cleanField(a, val.object, "text", 120),
        .path = cleanField(a, val.object, "path", 200),
    };
    if (val.object.get("viewport")) |v| if (v == .object) {
        const width = viewportDimension(v.object, "width");
        const height = viewportDimension(v.object, "height");
        if (width > 0 and height > 0) info.viewport = .{ .width = width, .height = height };
    };
    if (val.object.get("rect")) |r| if (r == .object) {
        info.x = intField(r.object, "x");
        info.y = intField(r.object, "y");
        info.w = intField(r.object, "w");
        info.h = intField(r.object, "h");
    };
    if (val.object.get("styles")) |s| if (s == .object) {
        info.display = cleanField(a, s.object, "display", 32);
        info.position = cleanField(a, s.object, "position", 24);
        info.font_family = cleanField(a, s.object, "fontFamily", 80);
        info.font_size = cleanField(a, s.object, "fontSize", 24);
        info.font_weight = cleanField(a, s.object, "fontWeight", 24);
        info.line_height = cleanField(a, s.object, "lineHeight", 24);
        info.color = cleanField(a, s.object, "color", 48);
        info.background_color = cleanField(a, s.object, "backgroundColor", 48);
        info.padding = cleanField(a, s.object, "padding", 48);
        info.margin = cleanField(a, s.object, "margin", 48);
        info.gap = cleanField(a, s.object, "gap", 32);
        info.border_radius = cleanField(a, s.object, "borderRadius", 48);
    };
    return .{ .element = info };
}

pub fn formatForComposer(a: Allocator, info: ElementInfo, page_url: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    errdefer aw.deinit();
    const w = &aw.writer;

    try w.print("Inspecting `{s}`", .{info.selector});
    const url = if (page_url.len > 0) page_url else info.path;
    const path = url[0 .. std.mem.indexOfAny(u8, url, "?#") orelse url.len];
    if (path.len > 0) try w.print(" on `{s}`", .{path});
    if (info.component.len > 0) try w.print(" (Component: `{s}`)", .{info.component});
    try w.print(" — {d}×{d}px at ({d}, {d}):", .{ info.w, info.h, info.x, info.y });
    if (info.viewport) |vp| try w.print("\n- Viewport: {d}×{d} CSS px", .{ vp.width, vp.height });
    if (info.text.len > 0) try w.print("\n- Text: \"{s}\"", .{info.text});

    // Missing computed styles (for example on a newly mounted node)
    // should not leave an empty heading or a leading comma in the prompt.
    const Property = struct { name: []const u8, value: []const u8, skip: []const u8 = "0px" };
    var layout = false;
    for ([_]Property{
        .{ .name = "display", .value = info.display },
        .{ .name = "position", .value = info.position, .skip = "static" },
        .{ .name = "padding", .value = info.padding },
        .{ .name = "margin", .value = info.margin },
        .{ .name = "gap", .value = if (std.mem.eql(u8, info.gap, "normal")) "" else info.gap },
        .{ .name = "border-radius", .value = info.border_radius },
    }) |prop| {
        if (prop.value.len == 0 or std.mem.eql(u8, prop.value, prop.skip)) continue;
        try w.print("{s} `{s}: {s}`", .{ if (layout) "," else "\n- Layout:", prop.name, prop.value });
        layout = true;
    }
    var styled = info.font_size.len > 0;
    if (styled) try w.print("\n- Style: `{s}/{s} w{s} {s}`", .{ info.font_size, info.line_height, info.font_weight, info.font_family });
    for ([_]Property{
        .{ .name = "color", .value = info.color },
        .{ .name = "bg", .value = info.background_color, .skip = "rgba(0, 0, 0, 0)" },
    }) |prop| {
        if (prop.value.len == 0 or std.mem.eql(u8, prop.value, prop.skip)) continue;
        try w.print("{s} `{s}: {s}`", .{ if (styled) "," else "\n- Style:", prop.name, prop.value });
        styled = true;
    }
    try w.writeByte('\n');
    return aw.toOwnedSlice();
}

/// Appends `snippet` to an existing composer draft (separated by a blank line)
/// without sending it.
pub fn appendDraft(a: Allocator, existing: []const u8, snippet: []const u8) ![]u8 {
    // The chip owns exactly its separator and snippet, including when
    // the original prompt already ends with blank lines or indentation.
    if (existing.len == 0) return a.dupe(u8, snippet);
    return std.fmt.allocPrint(a, "{s}\n\n{s}", .{ existing, snippet });
}

/// Toggle one-shot click-element inspection on an embedded loopback preview tab.
pub fn toggle(a: *App, b: *Browser) void {
    if (!b.isLocalPreview()) {
        b.inspecting = false;
        a.redraw();
        return;
    }
    if (b.annotating) {
        @import("preview_feedback.zig").setAnnotating(a, b, false);
        return;
    }
    const want = !b.inspecting;
    if (want) {
        b.clearSource();
        b.inspect_origin = if (workspace(b)) |ws| ws.origin else null;
    }
    if (comptime builtin.os.tag == .macos) {
        if (b.native) |n| {
            if (want) {
                b.inspecting = n.setInspectMode(true, b, nativePicked);
                if (!b.inspecting) a.setNotice("Wait for the local preview to finish loading before inspecting.");
            } else {
                _ = n.setInspectMode(false, null, null);
                b.inspecting = false;
            }
            a.redraw();
            return;
        }
    }
    b.inspecting = want;
    a.redraw();
}

fn nativePicked(ctx: *anyopaque, payload: []const u8) void {
    const b: *Browser = @ptrCast(@alignCast(ctx));
    onPicked(b.app, b, payload);
}

const Workspace = struct { root: []const u8, origin: u64 };

pub fn workspace(b: *const Browser) ?Workspace {
    const a = b.app;
    const chat = a.findChat(b.parent) orelse return null;
    const device = chat.device_id orelse return null;
    if (chat.archived or !std.mem.eql(u8, device, a.device_id orelse return null)) return null;
    const root = chat.cwd orelse blk: {
        const space = a.findSpace(chat.space_id orelse return null) orelse return null;
        if (!std.mem.eql(u8, space.device_id orelse return null, device)) return null;
        break :blk space.path;
    };
    if (!std.fs.path.isAbsolute(root)) return null;
    return .{ .root = root, .origin = std.hash.Wyhash.hash(std.hash.Wyhash.hash(0, device), root) };
}

pub fn current(b: *const Browser) bool {
    const a = b.app;
    return b.isLocalPreview() and !b.choosing_site and a.panels.host_open and
        std.mem.eql(u8, b.parent, a.selected orelse return false) and
        (a.panels.activeTab() orelse return false).browser == b;
}

pub fn sourceTarget(b: *const Browser) ?sources.Location {
    const loc = b.inspected_source orelse return null;
    if (!current(b) or (workspace(b) orelse return null).origin != b.inspect_origin) return null;
    return loc;
}

/// Only an explicit click may ask the workspace editor to read the file.
pub fn openSource(b: *Browser) void {
    const loc = sourceTarget(b) orelse return;
    const a = b.app;
    if (!a.engine.up()) return a.setNotice("Can't open source while disconnected. Reconnect and try again.");
    const from = (a.panels.activeTab() orelse return).shown;
    @import("app_files.zig").openFile(a, loc.path);
    const tab = a.panels.activeTab() orelse return;
    const editor = tab.editor orelse return;
    if (!editor.matchesCurrent(a) or !std.mem.eql(u8, editor.path, loc.path)) return;
    editor.preview = false;
    editor.from_preview = from;
    editor.reveal_line = loc.line;
}

/// Handle a JSON element payload captured from the loopback DOM inspector.
/// Appends a formatted element note to the composer draft and focuses it — never auto-sends.
pub fn onPicked(a: *App, b: *Browser, payload: []const u8) void {
    if (!b.inspecting) return;
    b.inspecting = false;
    defer a.redraw();
    if (!current(b) or a.queue_edit != null or a.wizard != null) return;
    if (a.findChat(b.parent)) |chat| {
        if (chat.archived) return;
    } else if (a.chats_synced) return;
    const ws = workspace(b);
    if (b.inspect_origin != (if (ws) |w| w.origin else @as(?u64, null))) return;
    var arena = std.heap.ArenaAllocator.init(a.gpa);
    defer arena.deinit();
    const alloc = arena.allocator();
    const parsed = parsePayload(alloc, payload) orelse return;
    const info = switch (parsed) {
        .cancelled => return,
        .element => |el| el,
    };
    const location = if (ws) |w| sources.resolve(alloc, w.root, info.source) else null;
    var note = formatForComposer(alloc, info, b.url) catch return;
    if (location) |loc| {
        const label = loc.label(alloc) catch return;
        note = std.fmt.allocPrint(alloc, "{s}- Source: `{s}`\n", .{ note, label }) catch return;
    }
    note = std.fmt.allocPrint(alloc, "{s}- Element {d}", .{ note, if (b.links.submitted == null) b.links.next else 1 }) catch return;
    const joined = appendDraft(alloc, a.composer.text(), note) catch return;
    if (!@import("text_buffer.zig").reserveInline(&a.composer, joined.len -| a.composer.text().len))
        return a.setNotice("The draft is too long. Shorten it and inspect again.");
    if (location) |loc| {
        var owned = loc;
        owned.path = a.gpa.dupe(u8, loc.path) catch return;
        b.inspected_source = owned;
    }
    b.links.add(a.gpa, info.selector, note, joined.len - note.len) catch {
        b.clearSource();
        return a.setNotice("Couldn't link the element to your draft. Inspect it again.");
    };
    a.composer.set(joined);
    a.composer.want_caret = b.links.promptEnd();
    a.view.focus_composer = true;
    a.setCalmNotice(if (location != null) "Element and source added to draft." else "Element added to draft. No project source was available.");
}

fn cleanField(a: Allocator, obj: std.json.ObjectMap, key: []const u8, cap: usize) []const u8 {
    const v = obj.get(key) orelse return "";
    if (v != .string) return "";
    const trimmed = std.mem.trim(u8, v.string, " \t\r\n");
    if (trimmed.len == 0) return "";
    var take = @min(trimmed.len, cap);
    while (take < trimmed.len and take > 0 and trimmed[take] & 0xc0 == 0x80) take -= 1;
    const out = a.alloc(u8, take) catch return "";
    var n: usize = 0;
    for (trimmed[0..take]) |ch| {
        if (ch < 32 or ch == 127) {
            out[n] = ' ';
        } else {
            out[n] = ch;
        }
        n += 1;
    }
    return std.mem.trim(u8, out[0..n], " ");
}

fn viewportDimension(obj: std.json.ObjectMap, key: []const u8) u16 {
    const value = obj.get(key) orelse return 0;
    if (value != .integer) return 0;
    return std.math.cast(u16, value.integer) orelse 0;
}

fn intField(obj: std.json.ObjectMap, key: []const u8) i64 {
    return switch (obj.get(key) orelse .null) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => 0,
    };
}

const testing = std.testing;

test "design handoff: separate live CSS viewport from element size and omit URL suffixes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fields =
        \\{"selector":"#cta","tag":"button","rect":{"x":24,"y":128,"w":144,"h":36}
    ;
    const live = parsePayload(a, fields ++ ",\"viewport\":{\"width\":390,\"height\":704}}").?;
    const note = try formatForComposer(a, live.element, "http://localhost:3000/pricing?plan=demo#buy");
    try testing.expect(std.mem.indexOf(u8, note, "\n- Viewport: 390×704 CSS px\n") != null);
    try testing.expect(std.mem.indexOf(u8, note, "on `http://localhost:3000/pricing` — 144×36px at (24, 128):\n") != null);
    try testing.expect(std.mem.indexOfAny(u8, note, "?") == null);
    try testing.expect(std.mem.indexOf(u8, note, "#buy") == null);

    const legacy = parsePayload(a, fields ++ "}").?;
    const old_note = try formatForComposer(a, legacy.element, "http://localhost:3000/pricing#buy");
    try testing.expect(std.mem.indexOf(u8, old_note, "Viewport:") == null);
    try testing.expect(std.mem.indexOf(u8, old_note, "on `http://localhost:3000/pricing` — 144×36px at (24, 128):") != null);
}

test "dom_inspector: parses element payload, formats composer snippet, handles cancel and rejects oversized/malformed input" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expectEqual(Parsed.cancelled, parsePayload(a, "{\"cancelled\":true}").?);
    try testing.expect(parsePayload(a, "not json") == null);
    try testing.expect(parsePayload(a, "{}") == null);

    const payload =
        \\{"selector":"section.hero > button.cta","tag":"button","component":"HeroCard","text":"Get started","path":"/pricing",
        \\"rect":{"x":24,"y":128,"w":144,"h":36},
        \\"styles":{"display":"inline-flex","position":"relative","fontFamily":"Geist","fontSize":"14px","fontWeight":"600","lineHeight":"20px","color":"rgb(255, 255, 255)","backgroundColor":"rgb(232, 163, 61)","padding":"8px 16px","margin":"0px","gap":"6px","borderRadius":"8px"}}
    ;
    const parsed = parsePayload(a, payload).?;
    try testing.expect(parsed == .element);
    const note = try formatForComposer(a, parsed.element, "http://localhost:3000/pricing");
    try testing.expect(std.mem.indexOf(u8, note, "Inspecting `section.hero > button.cta` on `http://localhost:3000/pricing` (Component: `HeroCard`) — 144×36px at (24, 128):") != null);
    try testing.expect(std.mem.indexOf(u8, note, "`padding: 8px 16px`") != null);
    try testing.expect(std.mem.indexOf(u8, note, "`bg: rgb(232, 163, 61)`") != null);
    try testing.expect(std.mem.indexOf(u8, note, "`margin:") == null); // 0px omitted

    const appended = try appendDraft(a, "Make this button pop more", note);
    try testing.expect(std.mem.startsWith(u8, appended, "Make this button pop more\n\nInspecting "));
}

//! Click-element DOM inspector for embedded loopback preview tabs.
//!
//! Only activates when the user explicitly toggles Inspect on a loopback URL
//! (`localhost`, `127.0.0.1`, `[::1]`, `*.localhost`). Never injected into
//! ordinary websites, `graff-view://` snapshots, or ephemeral artifacts.
//! Captures one clicked element's CSS selector, dimensions, computed styles,
//! and optional React/Vue component name, and formats a concise Markdown note
//! into the composer draft (never auto-sent).
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const App = @import("app.zig").App;
const Browser = @import("app_browser.zig").Browser;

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
    \\  let lastEl = null;
    \\  const onMove = (ev) => {
    \\    const el = document.elementFromPoint(ev.clientX, ev.clientY);
    \\    if (!el || el === box || el === tip) return;
    \\    lastEl = el;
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
    \\    const el = lastEl || document.elementFromPoint(ev.clientX, ev.clientY) || (ev.target && ev.target.nodeType === 1 ? ev.target : null);
    \\    stop();
    \\    if (!el) { post({ cancelled: true }); return; }
    \\    const cs = getComputedStyle(el);
    \\    const r = el.getBoundingClientRect();
    \\    post({
    \\      selector: selectorFor(el),
    \\      tag: (el.tagName || '').toLowerCase(),
    \\      component: componentFor(el),
    \\      text: (el.innerText || el.getAttribute('aria-label') || '').trim().replace(/\s+/g, ' ').slice(0, 120),
    \\      path: location.pathname + location.search,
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
    text: []const u8 = "",
    path: []const u8 = "",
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
        .text = cleanField(a, val.object, "text", 120),
        .path = cleanField(a, val.object, "path", 200),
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
    if (page_url.len > 0) try w.print(" on `{s}`", .{page_url}) else if (info.path.len > 0) try w.print(" on `{s}`", .{info.path});
    if (info.component.len > 0) try w.print(" (Component: `{s}`)", .{info.component});
    try w.print(" — {d}×{d}px at ({d}, {d}):", .{ info.w, info.h, info.x, info.y });
    if (info.text.len > 0) try w.print("\n- Text: \"{s}\"", .{info.text});

    // Layout line
    try w.writeAll("\n- Layout:");
    if (info.display.len > 0) try w.print(" `display: {s}`", .{info.display});
    if (info.position.len > 0 and !std.mem.eql(u8, info.position, "static")) try w.print(", `position: {s}`", .{info.position});
    if (info.padding.len > 0 and !std.mem.eql(u8, info.padding, "0px")) try w.print(", `padding: {s}`", .{info.padding});
    if (info.margin.len > 0 and !std.mem.eql(u8, info.margin, "0px")) try w.print(", `margin: {s}`", .{info.margin});
    if (info.gap.len > 0 and !std.mem.eql(u8, info.gap, "normal") and !std.mem.eql(u8, info.gap, "0px")) try w.print(", `gap: {s}`", .{info.gap});
    if (info.border_radius.len > 0 and !std.mem.eql(u8, info.border_radius, "0px")) try w.print(", `border-radius: {s}`", .{info.border_radius});

    // Typography & color line
    try w.writeAll("\n- Style:");
    if (info.font_size.len > 0) try w.print(" `{s}/{s} w{s} {s}`", .{ info.font_size, info.line_height, info.font_weight, info.font_family });
    if (info.color.len > 0) try w.print(", `color: {s}`", .{info.color});
    if (info.background_color.len > 0 and !std.mem.eql(u8, info.background_color, "rgba(0, 0, 0, 0)")) try w.print(", `bg: {s}`", .{info.background_color});
    return aw.toOwnedSlice();
}

/// Appends `snippet` to an existing composer draft (separated by a blank line)
/// without sending it.
pub fn appendDraft(a: Allocator, existing: []const u8, snippet: []const u8) ![]u8 {
    const cur = std.mem.trim(u8, existing, " \t\r\n");
    if (cur.len == 0) return a.dupe(u8, snippet);
    return std.fmt.allocPrint(a, "{s}\n\n{s}", .{ cur, snippet });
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

/// Handle a JSON element payload captured from the loopback DOM inspector.
/// Appends a formatted element note to the composer draft and focuses it — never auto-sends.
pub fn onPicked(a: *App, b: *Browser, payload: []const u8) void {
    b.inspecting = false;
    var arena = std.heap.ArenaAllocator.init(a.gpa);
    defer arena.deinit();
    const parsed = parsePayload(arena.allocator(), payload) orelse {
        a.redraw();
        return;
    };
    const info = switch (parsed) {
        .cancelled => {
            a.redraw();
            return;
        },
        .element => |el| el,
    };
    const note = formatForComposer(arena.allocator(), info, b.url) catch {
        a.redraw();
        return;
    };
    const joined = appendDraft(a.gpa, a.composer.text(), note) catch {
        a.redraw();
        return;
    };
    defer a.gpa.free(joined);
    a.composer.set(joined);
    a.composer.want_caret = a.composer.text().len;
    a.view.focus_composer = true;
    a.setNotice("Added inspected element to draft.");
    a.redraw();
}

fn cleanField(a: Allocator, obj: std.json.ObjectMap, key: []const u8, cap: usize) []const u8 {
    const v = obj.get(key) orelse return "";
    if (v != .string) return "";
    const trimmed = std.mem.trim(u8, v.string, " \t\r\n");
    if (trimmed.len == 0) return "";
    const take = @min(trimmed.len, cap);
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

fn intField(obj: std.json.ObjectMap, key: []const u8) i64 {
    return switch (obj.get(key) orelse .null) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => 0,
    };
}

const testing = std.testing;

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

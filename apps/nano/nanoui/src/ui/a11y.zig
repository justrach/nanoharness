//! VoiceOver on the Mac (`NSAccessibility`): the frame's accessibility
//! tree (`access.zig`, the same one iOS reads) as `NSAccessibilityElement`
//! children of `NanoUIView`, and what the system asks of the view before
//! each frame: Reduce Motion, Increase Contrast, whether VoiceOver runs.
//!
//! An element keeps its object while its box keeps its id, so VoiceOver's
//! cursor stays on it across frames. Pressing one (VO-Space) clicks its
//! box (`Context.a11yPress`); VO-Up and VO-Down step an adjustable one.
//! A listbox is an `AXList` whose children are its options (`AXRow`, with
//! `AXIndex`); everything else is a child of the view.
const std = @import("std");
const objc = @import("../objc.zig");
const types = @import("types.zig");
const access = @import("access.zig");
const Theme = @import("theme.zig").Theme;
const Surface = @import("surface.zig").Surface;
const cf = @import("cf.zig");
const selected_text = @import("accessible_text.zig");
const NSRange = extern struct { location: usize, length: usize };
const not_found: usize = @as(usize, std.math.maxInt(isize));

pub const Payload = struct {
    surface: *Surface,
    id: u64,
    role: access.Role = .group,
    /// On the surface's `gpa`, replaced when they change.
    label: []u8 = &.{},
    value: []u8 = &.{},
    progress_percent: ?u8 = null,
    hint: []u8 = &.{},
    rect: types.Rect = .{},
    selected: bool = false,
    enabled: bool = true,
    adjustable: bool = false,
    header: bool = false,
    /// The listbox it is published inside (0: the view).
    container: u64 = 0,
    /// A field's listbox (`AXLinkedUIElements`).
    controls: u64 = 0,
    /// An option's 1-based place in its listbox.
    position: u32 = 0,
    /// A listbox's children in this build (retained), or null.
    kids: ?objc.Object = null,
    /// A stable read-only text-area proxy for a cross-node page selection.
    document: bool = false,
    /// The build that last listed it: older ones are let go.
    seen: u64 = 0,

    pub fn update(p: *Payload, gpa: std.mem.Allocator, e: access.Element) void {
        p.role = e.role;
        p.progress_percent = e.progress_percent;
        p.container = e.container;
        p.controls = e.controls;
        p.position = e.position;
        p.rect = e.rect;
        p.selected = e.selected;
        p.enabled = e.enabled;
        p.adjustable = e.adjustable;
        p.header = e.header;
        swap(gpa, &p.label, e.label);
        swap(gpa, &p.value, e.value);
        swap(gpa, &p.hint, e.hint);
    }

    fn swap(gpa: std.mem.Allocator, old: *[]u8, new: []const u8) void {
        if (std.mem.eql(u8, old.*, new)) return;
        gpa.free(old.*);
        old.* = gpa.dupe(u8, new) catch &.{};
    }

    /// Starts this build's children: a listbox gets an empty array.
    fn resetKids(p: *Payload) void {
        if (p.kids) |k| objc.release(k);
        p.kids = if (p.role == .listbox) objc.retain(objc.msg(objc.Object, objc.class("NSMutableArray"), "array", .{})) else null;
    }

    pub fn deinit(p: *Payload, gpa: std.mem.Allocator) void {
        if (p.kids) |k| objc.release(k);
        p.kids = null;
        gpa.free(p.label);
        gpa.free(p.value);
        gpa.free(p.hint);
    }
};

pub const State = struct {
    cache: std.AutoHashMapUnmanaged(u64, objc.Object) = .empty,
    /// The elements of frame `built` (retained), for AppKit's asks between frames.
    array: ?objc.Object = null,
    built: u64 = std.math.maxInt(u64),
    builds: u64 = 0,
    /// What was read last (ids, labels, values): a change is a new layout.
    hash: u64 = 0,
    observed_focus: u64 = 0,
    published_focus: u64 = 0,
    selection_key: u64 = 0,
    notified_selection: u64 = 0,
    had_page_selection: bool = false,
    selection_element: ?objc.Object = null,
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
};

pub const methods = [_]objc.Method{
    .{ .name = "isAccessibilityElement", .imp = &viewIsElement, .types = "c@:" },
    .{ .name = "accessibilityRole", .imp = &viewRole, .types = "@@:" },
    .{ .name = "accessibilityChildren", .imp = &viewChildren, .types = "@@:" },
    .{ .name = "accessibilityFocusedUIElement", .imp = &viewFocus, .types = "@@:" },
    .{ .name = "accessibilitySelectedText", .imp = &viewSelectedText, .types = "@@:" },
    .{ .name = "accessibilitySelectedTextRange", .imp = &viewSelectedRange, .types = "{_NSRange=QQ}@:" },
};

fn viewIsElement(_: objc.Object, _: objc.SEL) callconv(.c) objc.BOOL {
    return objc.NO;
}

fn viewRole(_: objc.Object, _: objc.SEL) callconv(.c) objc.Object {
    return objc.nsString("AXGroup");
}

fn elementClass() objc.Class {
    return objc.defineClass(.{
        .name = "NanoUIA11yElement",
        .superclass = "NSAccessibilityElement",
        .methods = &.{
            .{ .name = "isAccessibilityElement", .imp = &elemYes, .types = "c@:" },
            .{ .name = "isAccessibilityEnabled", .imp = &elemEnabled, .types = "c@:" },
            .{ .name = "isAccessibilitySelected", .imp = &elemSelected, .types = "c@:" },
            .{ .name = "isAccessibilityFocused", .imp = &elemFocused, .types = "c@:" },
            .{ .name = "accessibilityParent", .imp = &elemParent, .types = "@@:" },
            .{ .name = "accessibilityChildren", .imp = &elemChildren, .types = "@@:" },
            .{ .name = "accessibilityRows", .imp = &elemRows, .types = "@@:" },
            .{ .name = "accessibilitySelectedRows", .imp = &elemSelectedRows, .types = "@@:" },
            .{ .name = "accessibilitySelectedChildren", .imp = &elemSelectedRows, .types = "@@:" },
            .{ .name = "accessibilityIndex", .imp = &elemIndex, .types = "q@:" },
            .{ .name = "accessibilityLinkedUIElements", .imp = &elemLinked, .types = "@@:" },
            .{ .name = "accessibilityRole", .imp = &elemRole, .types = "@@:" },
            .{ .name = "accessibilitySubrole", .imp = &elemSubrole, .types = "@@:" },
            .{ .name = "accessibilityLabel", .imp = &elemLabel, .types = "@@:" },
            .{ .name = "accessibilityValue", .imp = &elemValue, .types = "@@:" },
            .{ .name = "accessibilityValueDescription", .imp = &elemValueDescription, .types = "@@:" },
            .{ .name = "isAccessibilityEditable", .imp = &elemEditable, .types = "c@:" },
            .{ .name = "accessibilitySelectedText", .imp = &elemSelectedText, .types = "@@:" },
            .{ .name = "accessibilitySelectedTextRange", .imp = &elemSelectedRange, .types = "{_NSRange=QQ}@:" },
            .{ .name = "accessibilitySelectedTextRanges", .imp = &elemSelectedRanges, .types = "@@:" },
            .{ .name = "accessibilityNumberOfCharacters", .imp = &elemCharacterCount, .types = "q@:" },
            .{ .name = "accessibilityStringForRange:", .imp = &elemStringForRange, .types = "@@:{_NSRange=QQ}" },
            .{ .name = "accessibilityHelp", .imp = &elemHelp, .types = "@@:" },
            .{ .name = "accessibilityFrame", .imp = &elemFrame, .types = "{CGRect={CGPoint=dd}{CGSize=dd}}@:" },
            .{ .name = "accessibilityPerformPress", .imp = &elemPress, .types = "c@:" },
            .{ .name = "accessibilityPerformIncrement", .imp = &elemIncrement, .types = "c@:" },
            .{ .name = "accessibilityPerformDecrement", .imp = &elemDecrement, .types = "c@:" },
            .{ .name = "isAccessibilitySelectorAllowed:", .imp = &elemAllowed, .types = "c@::" },
        },
    });
}

/// What the system asks of the view, before a frame.
pub fn beforeFrame(s: *Surface) void {
    const c = &s.ctx;
    c.system_reduce_motion = s.reduce_motion;
    c.reduce_motion = c.reduce_motion_override orelse s.reduce_motion;
    c.reduced_motion = c.reduce_motion;
    const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    c.access.increase_contrast = objc.msg(objc.BOOL, ws, "accessibilityDisplayShouldIncreaseContrast", .{});
    c.access.reduce_transparency = objc.msg(objc.BOOL, ws, "accessibilityDisplayShouldReduceTransparency", .{});
    c.access.screen_reader = objc.msg(objc.BOOL, ws, "isVoiceOverEnabled", .{});
}

/// The theme with Increase Contrast's stronger text and borders.
pub fn themed(s: *Surface, t: Theme) Theme {
    return access.themed(&s.ctx, t);
}

/// After a frame: what the view asked to say, and a new layout for VoiceOver.
pub fn afterFrame(s: *Surface) void {
    const a = &s.ctx.access;
    const st = &s.a11y_cache;
    const focus_id = nativeFocusId(s);
    if (a.screen_changed or a.screen_reader or st.observed_focus != focus_id) {
        const before = st.hash;
        _ = elements(s);
        st.observed_focus = focus_id;
        if (a.screen_changed or (a.screen_reader and st.hash != before))
            objc.NSAccessibilityPostNotificationWithUserInfo(s.nsview, objc.nsString("AXLayoutChanged"), null);
        a.screen_changed = false;
        const target = focusedElement(s, focus_id);
        const published = if (target != null) focus_id else 0;
        if (st.published_focus != published) {
            st.published_focus = published;
            if (target) |el| objc.NSAccessibilityPostNotificationWithUserInfo(
                el,
                objc.nsString("AXFocusedUIElementChanged"),
                null,
            );
        }
    }
    const key = selected_text.key(&s.ctx);
    if (st.notified_selection != key) {
        const first = st.notified_selection == 0;
        st.notified_selection = key; // Set before posting: native asks may re-enter.
        const target = viewFocus(s.nsview, objc.sel("accessibilityFocusedUIElement"));
        const page_selected = target != null and st.selection_element != null and target.? == st.selection_element.?;
        if (!first) {
            objc.NSAccessibilityPostNotificationWithUserInfo(target orelse s.nsview, objc.nsString("AXSelectedTextChanged"), null);
            if (page_selected != st.had_page_selection) objc.NSAccessibilityPostNotificationWithUserInfo(s.nsview, objc.nsString("AXFocusedUIElementChanged"), null);
        }
        st.had_page_selection = page_selected;
    }
    if (a.announcement_len > 0) {
        announce(s.nsview, a.announcement[0..a.announcement_len]);
        a.announcement_len = 0;
    }
}

fn viewChildren(obj: objc.Object, _: objc.SEL) callconv(.c) objc.Object {
    const s = objc.getZig(Surface, obj) orelse return objc.msg(objc.Object, objc.class("NSArray"), "array", .{});
    return elements(s) orelse objc.msg(objc.Object, objc.class("NSArray"), "array", .{});
}

// Cocoa controls (including embedded webviews) retain their own focus.
fn nativeFocusId(s: *Surface) u64 {
    if (s.dead or !s.window.isFocused() or s.ctx.focus == 0) return 0;
    const first = objc.msg(?objc.Object, s.window.nswindow, "firstResponder", .{});
    return if (first == s.nsview) s.ctx.focus else 0;
}

fn focusedElement(s: *Surface, id: u64) ?objc.Object {
    if (id == 0) return null;
    const st = &s.a11y_cache;
    if (st.built != s.ctx.frame) return null;
    const element = st.cache.get(id) orelse return null;
    const payload = payloadOf(element) orelse return null;
    return if (payload.enabled and payload.seen == st.builds) element else null;
}

fn viewFocus(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    const s = objc.getZig(Surface, obj) orelse return null;
    // A selection across a page's text is the focused read-only text area.
    var arena: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena.deinit();
    if (selected_text.active(&s.ctx, arena.allocator()) catch null) |snapshot| {
        if (snapshot.field_id) |field_id| {
            // A field's selection is its own while this view is the first
            // responder, in a key window or not (Speak Selection asks a
            // window that may not be key; a Cocoa control's focus is its own).
            const first = objc.msg(?objc.Object, s.window.nswindow, "firstResponder", .{});
            if (!s.dead and first == s.nsview) {
                _ = elements(s);
                if (focusedElement(s, field_id)) |el| return el;
            }
        } else {
            _ = elements(s);
            return selectionElement(s, snapshot.rect);
        }
    }
    const id = nativeFocusId(s);
    if (id == 0) return null;
    _ = elements(s);
    return focusedElement(s, id);
}

/// The last frame's elements, made once per frame.
pub fn elements(s: *Surface) ?objc.Object {
    const st = &s.a11y_cache;
    const selection_key = selected_text.key(&s.ctx);
    if (st.built == s.ctx.frame and st.selection_key == selection_key) if (st.array) |arr| return arr;
    _ = st.arena.reset(.retain_capacity);
    var list: std.ArrayList(access.Element) = .empty;
    access.tree(&s.ctx, st.arena.allocator(), &list) catch return st.array;
    st.builds += 1;
    st.built = s.ctx.frame;
    st.selection_key = selection_key;
    const arr = objc.msg(objc.Object, objc.class("NSMutableArray"), "arrayWithCapacity:", .{@as(objc.NSUInteger, list.items.len)});
    var h: std.hash.Wyhash = .init(0);
    const cls = elementClass();
    for (list.items) |e| {
        h.update(std.mem.asBytes(&e.id));
        h.update(e.label);
        access.hashLayoutValue(&h, e);
        h.update(&.{ @intFromBool(e.selected), @intFromBool(e.enabled) });
        h.update(std.mem.asBytes(&e.container));
        h.update(std.mem.asBytes(&e.position));
        h.update(std.mem.asBytes(&e.set_size));
        const gop = st.cache.getOrPut(s.gpa, e.id) catch continue;
        if (!gop.found_existing) {
            const p = s.gpa.create(Payload) catch {
                _ = st.cache.remove(e.id);
                continue;
            };
            p.* = .{ .surface = s, .id = e.id };
            const el = objc.msg(objc.Object, cls, "new", .{});
            objc.setZig(el, p);
            gop.value_ptr.* = el;
        }
        const el = gop.value_ptr.*;
        const p = objc.getZig(Payload, el) orelse continue;
        p.seen = st.builds;
        p.update(s.gpa, e);
        p.resetKids();
        // A listbox precedes what is inside it, so its array is ready.
        const parent = if (e.container != 0) listedPayload(s, e.container) else null;
        const kids = if (parent) |lp| lp.kids else null;
        objc.msg(void, kids orelse arr, "addObject:", .{el});
    }
    if (selected_text.active(&s.ctx, st.arena.allocator()) catch null) |snapshot| {
        if (snapshot.field_id == null) if (selectionElement(s, snapshot.rect)) |el| objc.msg(void, arr, "addObject:", .{el});
    }
    st.hash = h.final();
    prune(s);
    if (st.array) |old| objc.release(old);
    st.array = objc.retain(arr);
    return arr;
}

/// The payload of element `id` listed in the current build.
fn listedPayload(s: *Surface, id: u64) ?*Payload {
    const st = &s.a11y_cache;
    const el = st.cache.get(id) orelse return null;
    const p = payloadOf(el) orelse return null;
    return if (p.seen == st.builds) p else null;
}

fn forget(gpa: std.mem.Allocator, el: objc.Object) void {
    if (objc.getZig(Payload, el)) |p| {
        objc.setZig(el, null);
        p.deinit(gpa);
        gpa.destroy(p);
    }
    objc.release(el);
}

/// Lets go of the elements whose boxes are gone.
fn prune(s: *Surface) void {
    const st = &s.a11y_cache;
    var stale: [64]u64 = undefined;
    var n: usize = 0;
    var it = st.cache.iterator();
    while (it.next()) |kv| {
        const p = objc.getZig(Payload, kv.value_ptr.*) orelse continue;
        if (p.seen == st.builds) continue;
        stale[n] = kv.key_ptr.*;
        n += 1;
        if (n == stale.len) break;
    }
    for (stale[0..n]) |k| if (st.cache.fetchRemove(k)) |kv| forget(s.gpa, kv.value);
}

pub fn clearCache(s: *Surface) void {
    const st = &s.a11y_cache;
    var it = st.cache.valueIterator();
    while (it.next()) |el| forget(s.gpa, el.*);
    st.cache.deinit(s.gpa);
    if (st.selection_element) |el| forget(s.gpa, el);
    st.selection_element = null;
    if (st.array) |a| objc.release(a);
    st.array = null;
    st.arena.deinit();
}

fn selectionElement(s: *Surface, rect: types.Rect) ?objc.Object {
    const st = &s.a11y_cache;
    if (st.selection_element == null) {
        const p = s.gpa.create(Payload) catch return null;
        p.* = .{ .surface = s, .id = std.math.maxInt(u64), .role = .text_field, .document = true };
        const el = objc.msg(objc.Object, elementClass(), "new", .{});
        objc.setZig(el, p);
        st.selection_element = el;
    }
    if (objc.getZig(Payload, st.selection_element.?)) |p| p.rect = rect;
    return st.selection_element;
}

fn viewSelectedText(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    const s = objc.getZig(Surface, obj) orelse return null;
    var arena: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena.deinit();
    const snapshot = (selected_text.active(&s.ctx, arena.allocator()) catch null) orelse return null;
    return objc.nsString(snapshot.selected());
}

fn range16(snapshot: selected_text.Snapshot) NSRange {
    const start: usize = @intCast(cf.utf16Offset(snapshot.value, snapshot.range[0]));
    const end: usize = @intCast(cf.utf16Offset(snapshot.value, snapshot.range[1]));
    return .{ .location = start, .length = end - start };
}

fn viewSelectedRange(obj: objc.Object, _: objc.SEL) callconv(.c) NSRange {
    const s = objc.getZig(Surface, obj) orelse return .{ .location = not_found, .length = 0 };
    var arena: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena.deinit();
    const snapshot = (selected_text.active(&s.ctx, arena.allocator()) catch null) orelse return .{ .location = not_found, .length = 0 };
    return range16(snapshot);
}

fn elementSnapshot(p: *const Payload, arena: std.mem.Allocator) !?selected_text.Snapshot {
    if (p.document) return selected_text.page(&p.surface.ctx, arena);
    const f = selected_text.field(&p.surface.ctx) orelse return null;
    return if (f.field_id.? == p.id) f else null;
}

fn elemEditable(obj: objc.Object, _: objc.SEL) callconv(.c) objc.BOOL {
    const p = payloadOf(obj) orelse return objc.NO;
    return !p.document and p.role == .text_field;
}

fn elemSelectedText(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    const p = payloadOf(obj) orelse return null;
    var arena: std.heap.ArenaAllocator = .init(p.surface.gpa);
    defer arena.deinit();
    const snapshot = (elementSnapshot(p, arena.allocator()) catch null) orelse return null;
    return objc.nsString(snapshot.selected());
}

fn elemSelectedRange(obj: objc.Object, _: objc.SEL) callconv(.c) NSRange {
    const p = payloadOf(obj) orelse return .{ .location = not_found, .length = 0 };
    var arena: std.heap.ArenaAllocator = .init(p.surface.gpa);
    defer arena.deinit();
    const snapshot = (elementSnapshot(p, arena.allocator()) catch null) orelse return .{ .location = not_found, .length = 0 };
    return range16(snapshot);
}

fn elemSelectedRanges(obj: objc.Object, sel: objc.SEL) callconv(.c) objc.Object {
    const range = elemSelectedRange(obj, sel);
    if (range.location == not_found) return objc.msg(objc.Object, objc.class("NSArray"), "array", .{});
    const value = objc.msg(objc.Object, objc.class("NSValue"), "valueWithRange:", .{range});
    return objc.msg(objc.Object, objc.class("NSArray"), "arrayWithObject:", .{value});
}

fn elemCharacterCount(obj: objc.Object, sel: objc.SEL) callconv(.c) objc.NSInteger {
    const p = payloadOf(obj) orelse return 0;
    if (!p.document and p.role != .text_field) return 0;
    const value = elemValue(obj, sel) orelse return 0;
    return @intCast(objc.msg(objc.NSUInteger, value, "length", .{}));
}

fn elemStringForRange(obj: objc.Object, sel: objc.SEL, requested: NSRange) callconv(.c) ?objc.Object {
    const p = payloadOf(obj) orelse return null;
    if (!p.document and p.role != .text_field) return null;
    const value = elemValue(obj, sel) orelse return null;
    const len = objc.msg(objc.NSUInteger, value, "length", .{});
    if (requested.location > len) return null;
    const range: NSRange = .{ .location = requested.location, .length = @min(requested.length, len - requested.location) };
    return objc.msg(?objc.Object, value, "substringWithRange:", .{range});
}

fn payloadOf(obj: objc.Object) ?*Payload {
    return objc.getZig(Payload, obj);
}

fn elemYes(_: objc.Object, _: objc.SEL) callconv(.c) objc.BOOL {
    return objc.YES;
}

fn elemEnabled(obj: objc.Object, _: objc.SEL) callconv(.c) objc.BOOL {
    const p = payloadOf(obj) orelse return objc.NO;
    return if (p.enabled) objc.YES else objc.NO;
}

fn elemSelected(obj: objc.Object, _: objc.SEL) callconv(.c) objc.BOOL {
    const p = payloadOf(obj) orelse return objc.NO;
    return if (p.selected) objc.YES else objc.NO;
}

fn elemFocused(obj: objc.Object, _: objc.SEL) callconv(.c) objc.BOOL {
    const p = payloadOf(obj) orelse return objc.NO;
    const s = p.surface;
    if (p.document) {
        if (!s.ctx.window_focused) return objc.NO;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const snapshot = (selected_text.active(&s.ctx, arena.allocator()) catch null) orelse return objc.NO;
        return if (snapshot.field_id == null) objc.YES else objc.NO;
    }
    const id = nativeFocusId(s);
    if (id == 0 or id != p.id) return objc.NO;
    _ = elements(s);
    return if (focusedElement(s, id) == obj) objc.YES else objc.NO;
}

fn elemParent(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    const p = payloadOf(obj) orelse return null;
    if (p.container != 0) if (listedPayload(p.surface, p.container)) |lp| if (lp.kids != null) {
        return p.surface.a11y_cache.cache.get(p.container);
    };
    return p.surface.nsview;
}

fn elemChildren(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    const p = payloadOf(obj) orelse return null;
    return p.kids;
}

/// A listbox's options, all or only the selected one.
fn optionsOf(obj: objc.Object, only_selected: bool) ?objc.Object {
    const p = payloadOf(obj) orelse return null;
    const kids = p.kids orelse return null;
    const out = objc.msg(objc.Object, objc.class("NSMutableArray"), "array", .{});
    const n = objc.msg(objc.NSUInteger, kids, "count", .{});
    var i: objc.NSUInteger = 0;
    while (i < n) : (i += 1) {
        const el = objc.msg(objc.Object, kids, "objectAtIndex:", .{i});
        const k = payloadOf(el) orelse continue;
        if (k.role != .option or (only_selected and !k.selected)) continue;
        objc.msg(void, out, "addObject:", .{el});
    }
    return out;
}

fn elemRows(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    return optionsOf(obj, false);
}

fn elemSelectedRows(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    return optionsOf(obj, true);
}

/// An option's 0-based row index (`AXIndex`).
fn elemIndex(obj: objc.Object, _: objc.SEL) callconv(.c) objc.NSInteger {
    const p = payloadOf(obj) orelse return 0;
    return if (p.position > 0) @intCast(p.position - 1) else 0;
}

/// A query field's listbox, so VO-Command-J can jump to the results.
fn elemLinked(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    const p = payloadOf(obj) orelse return null;
    if (p.controls == 0) return null;
    const lp = listedPayload(p.surface, p.controls) orelse return null;
    if (lp.role != .listbox) return null;
    const el = p.surface.a11y_cache.cache.get(p.controls) orelse return null;
    return objc.msg(objc.Object, objc.class("NSArray"), "arrayWithObject:", .{el});
}

/// The AppKit role for an element: a heading is AXHeading, as WebKit's.
pub fn roleName(role: access.Role, header: bool) []const u8 {
    if (header and role == .static_text) return "AXHeading";
    return switch (role) {
        .button => "AXButton",
        .tab, .radio_button => "AXRadioButton",
        .text_field => "AXTextField",
        .splitter => "AXSplitter",
        .slider => "AXSlider",
        .progress_indicator => "AXProgressIndicator",
        .checkbox, .switch_toggle => "AXCheckBox",
        .group => "AXGroup",
        .static_text => "AXStaticText",
        .list => "AXList",
        .row => "AXRow",
        .image => "AXImage",
        .menu_button => "AXMenuButton",
        .popover => "AXPopover",
        .link => "AXLink",
        .listbox => "AXList",
        .option => "AXRow",
    };
}

fn elemRole(obj: objc.Object, _: objc.SEL) callconv(.c) objc.Object {
    const p = payloadOf(obj) orelse return objc.nsString("AXUnknown");
    return objc.nsString(if (p.document) "AXTextArea" else roleName(p.role, p.header));
}

fn elemSubrole(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    const p = payloadOf(obj) orelse return null;
    return switch (p.role) {
        .switch_toggle => objc.nsString("AXSwitch"),
        .tab => objc.nsString("AXTabButton"),
        else => null,
    };
}

fn elemLabel(obj: objc.Object, _: objc.SEL) callconv(.c) objc.Object {
    const p = payloadOf(obj) orelse return objc.nsString("");
    return objc.nsString(if (p.document) "Selected text" else p.label);
}

fn elemValue(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    const p = payloadOf(obj) orelse return null;
    if (p.document or p.role == .text_field) {
        var arena: std.heap.ArenaAllocator = .init(p.surface.gpa);
        defer arena.deinit();
        if (elementSnapshot(p, arena.allocator()) catch null) |snapshot| return objc.nsString(snapshot.value);
        if (p.document) return objc.nsString("");
    }
    if (p.role == .progress_indicator) {
        const percent = p.progress_percent orelse return null;
        return objc.msg(objc.Object, objc.class("NSNumber"), "numberWithDouble:", .{@as(f64, @floatFromInt(percent)) / 100});
    }
    if (p.value.len > 0) return objc.nsString(p.value);
    return switch (p.role) {
        .checkbox, .switch_toggle, .tab, .radio_button => objc.msg(objc.Object, objc.class("NSNumber"), "numberWithBool:", .{if (p.selected) objc.YES else objc.NO}),
        .text_field => objc.nsString(""),
        else => null,
    };
}

fn elemValueDescription(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    const p = payloadOf(obj) orelse return null;
    return if (p.role == .progress_indicator) objc.nsString(p.value) else null;
}

fn elemHelp(obj: objc.Object, _: objc.SEL) callconv(.c) ?objc.Object {
    const p = payloadOf(obj) orelse return null;
    return if (p.hint.len > 0) objc.nsString(p.hint) else null;
}

/// Its visible part, in screen coordinates.
fn elemFrame(obj: objc.Object, _: objc.SEL) callconv(.c) objc.CGRect {
    const p = payloadOf(obj) orelse return .{};
    const r = p.rect;
    const local: objc.CGRect = .{ .origin = .{ .x = r.x, .y = r.y }, .size = .{ .width = r.w, .height = r.h } };
    const in_win = objc.msg(objc.CGRect, p.surface.nsview, "convertRect:toView:", .{ local, @as(?objc.Object, null) });
    return objc.msg(objc.CGRect, p.surface.window.nswindow, "convertRectToScreen:", .{in_win});
}

fn elemPress(obj: objc.Object, _: objc.SEL) callconv(.c) objc.BOOL {
    const p = payloadOf(obj) orelse return objc.NO;
    if (p.document or !p.enabled or p.surface.dead or p.role == .progress_indicator) return objc.NO;
    p.surface.ctx.a11yPress(p.id);
    p.surface.frame();
    return objc.YES;
}

fn elemIncrement(obj: objc.Object, _: objc.SEL) callconv(.c) objc.BOOL {
    return step(obj, 1);
}

fn elemDecrement(obj: objc.Object, _: objc.SEL) callconv(.c) objc.BOOL {
    return step(obj, -1);
}

/// An adjustable box's step comes to its `interact` in the next frame.
fn step(obj: objc.Object, dir: i8) objc.BOOL {
    const p = payloadOf(obj) orelse return objc.NO;
    if (!p.adjustable or p.surface.dead) return objc.NO;
    p.surface.ctx.a11yStep(p.id, dir);
    p.surface.frame();
    return objc.YES;
}

/// Only adjustable elements offer AXIncrement / AXDecrement; only enabled
/// ones AXPress.
fn elemAllowed(obj: objc.Object, _: objc.SEL, s: objc.SEL) callconv(.c) objc.BOOL {
    const p = payloadOf(obj) orelse return objc.NO;
    if (s == objc.sel("accessibilityPerformIncrement") or s == objc.sel("accessibilityPerformDecrement")) return if (p.adjustable) objc.YES else objc.NO;
    if (s == objc.sel("accessibilityPerformPress")) return if (p.enabled and !p.document and p.role != .static_text and p.role != .listbox and p.role != .progress_indicator) objc.YES else objc.NO;
    if (s == objc.sel("accessibilityRows") or s == objc.sel("accessibilitySelectedRows") or s == objc.sel("accessibilitySelectedChildren")) return if (p.role == .listbox) objc.YES else objc.NO;
    if (s == objc.sel("accessibilityIndex")) return if (p.role == .option) objc.YES else objc.NO;
    if (s == objc.sel("accessibilityLinkedUIElements")) return if (p.controls != 0) objc.YES else objc.NO;
    return objc.msgSuper(objc.BOOL, obj, objc.class("NSAccessibilityElement"), "isAccessibilitySelectorAllowed:", .{s});
}

/// Posts a high-priority VoiceOver announcement (`NSAccessibilityAnnouncementRequestedNotification`).
pub fn announce(target: objc.Object, message: []const u8) void {
    const pool = objc.Pool.push();
    defer pool.pop();
    const keys = [_]objc.Object{
        objc.nsString("AXAnnouncementKey"),
        objc.nsString("AXPriorityKey"),
    };
    const prio = objc.msg(objc.Object, objc.class("NSNumber"), "numberWithInteger:", .{@as(objc.NSInteger, 90)});
    const values = [_]objc.Object{
        objc.nsString(message),
        prio,
    };
    const info = objc.msg(objc.Object, objc.class("NSDictionary"), "dictionaryWithObjects:forKeys:count:", .{
        &values, &keys, @as(objc.NSUInteger, 2),
    });
    objc.NSAccessibilityPostNotificationWithUserInfo(target, objc.nsString("AXAnnouncementRequested"), info);
}

//! Computer use through Harness: `harness mcp computer`, an MCP server named
//! `nanocua` that offers nanocua's tools (same names, same arguments) and puts
//! Harness in front of each call.
//!
//! - Listed on macOS only, and only while Settings › MCP servers › Computer use
//!   is on (the engine passes `HARNESS_COMPUTER_USE=1`); otherwise the list is
//!   empty and every call is refused.
//! - Each call asks the engine's gate first (`ComputerUseRequest`), which asks
//!   the person in the chat when it must (crates/engine/src/computer_use.rs).
//!   Nothing reaches nanocua unless the gate says yes.
//! - Text first, geometry opt-in (upstream ADR 0318): nanocua's `get_ui_tree`
//!   answers without frames unless `include_frames: true`. Harness passes that,
//!   `interactive_only` and `format` (a tree format, such as a compact one a
//!   later nanocua offers) through as they are, and leaves the reply alone.
//! - When macOS hasn't granted nanocua Accessibility or Screen Recording, the
//!   reply says where the user grants it.
//!
//! The rules are pure functions here; `Session` puts them together over a
//! `Gate` (the engine) and a `Backend` (`nanocua mcp`, computer_backend.zig),
//! both injected so tests use fakes.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const u = @import("util.zig");
const Value = json.Value;

pub const server_name = "nanocua";

pub const Level = enum { see, act };

/// nanocua's tools, by the names nanocua gives them.
pub const Tool = enum {
    list_apps,
    get_ui_tree,
    screenshot,
    click,
    type_text,
    press_key,
    scroll,
    move_mouse,
    set_value,
    open_app,

    pub fn parse(name: []const u8) ?Tool {
        return std.meta.stringToEnum(Tool, name);
    }
};

pub fn levelOf(t: Tool) Level {
    return switch (t) {
        .list_apps, .get_ui_tree, .screenshot => .see,
        .click, .type_text, .press_key, .scroll, .move_mouse, .set_value, .open_app => .act,
    };
}

/// Whether the tools are offered at all.
pub fn listed(os: std.Target.Os.Tag, enabled: bool) bool {
    return os == .macos and enabled;
}

/// `HARNESS_COMPUTER_USE`, as the engine sets it.
pub fn enabledFrom(value: ?[]const u8) bool {
    return std.mem.eql(u8, value orelse return false, "1");
}

/// What the tool descriptions tell the model, as nanocua's own guidance does,
/// plus how Harness asks.
pub const guidance =
    \\ Use computer use for another app's real UI; to show or test your own work, prefer the project's own commands.
    \\Harness asks the user in this chat before you act in an app, and before you first read one. If they deny a
    \\call, or computer use is off or missing a macOS permission, tell the user once and carry on without it. Don't
    \\retry in a loop or set up permissions yourself: they are the user's to give.
;

pub fn description(t: Tool) []const u8 {
    return switch (t) {
        .list_apps => "Lists the running apps with windows: name, bundle id, pid, and which one is frontmost." ++ guidance,
        .get_ui_tree =>
        \\The accessibility tree of an app as text, in the background (app by name, or pid; else the app you last
        \\read, else the frontmost): one line per element with a ref like [12], its role, title and value. Text is
        \\kept by default. The app becomes the one you act in. Use refs with click, type_text, scroll and set_value;
        \\they stay valid until the next get_ui_tree. Prefer this over screenshots. Coordinates are left out;
        \\include_frames:true adds screen points when needed. interactive_only omits static text; use it only for
        \\navigation, not reading results. format picks another tree format where nanocua offers one.
        ++ guidance,
        .screenshot =>
        \\A JPEG of an app's main window, even behind other windows (app or pid; else the app you last read).
        \\With whole_screen, if the user allows it: the main display, or a region of it (x, y, width, height).
        \\The reply says how image pixels map back to screen points. Use it when the tree does not show what you
        \\need (canvases, images).
        ,
        .click =>
        \\Clicks in the app you act in, without moving the user's pointer: an element by ref (preferred), or x,y in
        \\screen points. The reply says when a click isn't confirmed: check the result. button: left (default) or
        \\right; count: 2 for a double click.
        ,
        .type_text => "Types text into the app you act in, without taking the user's keyboard: into its focused element, or into the element ref after focusing it.",
        .press_key => "Presses a key with modifiers in the app you act in, written like \"cmd+s\", \"shift+tab\", \"enter\", \"escape\".",
        .scroll => "Scrolls in the app you act in, over element ref (or at x,y), by dy lines (positive scrolls down) and dx lines (positive scrolls right).",
        .move_mouse => "Hovers at x,y in screen points in the app you act in. The user's pointer stays put unless whole_screen.",
        .set_value => "Sets an element's value through accessibility (a text field's text, a slider's value): exact, no typing.",
        .open_app => "Opens an app by name, like \"Safari\" or \"Notes\", behind what the user is doing, and makes it the one you act in. With whole_screen, if the user allows it: brings it forward.",
    };
}

pub fn schema(t: Tool) []const u8 {
    const point =
        \\"x":{"type":"number","description":"Screen points from the left"},"y":{"type":"number","description":"Screen points from the top"}
    ;
    const ref =
        \\"ref":{"type":"integer","description":"An element's ref from get_ui_tree"}
    ;
    const scope =
        \\"app":{"type":"string","description":"The app to act in, by name (else the last one you read)"},"pid":{"type":"integer"},"whole_screen":{"type":"boolean","description":"Use the real pointer and keyboard, if the user allows it"}
    ;
    return switch (t) {
        .list_apps => "{\"type\":\"object\",\"properties\":{}}",
        .get_ui_tree =>
        \\{"type":"object","properties":{"app":{"type":"string","description":"An app's name"},"pid":{"type":"integer"},"max_nodes":{"type":"integer","description":"At most this many elements (default 400)"},"interactive_only":{"type":"boolean","description":"Controls and window context; omits static text (default false)"},"include_frames":{"type":"boolean","default":false,"description":"Include coordinates when needed (default false)"},"format":{"type":"string","description":"The tree's text format, where nanocua offers more than one (default: its standard one)"}}}
        ,
        .screenshot =>
        \\{"type":"object","properties":{"app":{"type":"string","description":"An app's name"},"pid":{"type":"integer"},"whole_screen":{"type":"boolean","description":"The display, not one app's window, if the user allows it"},"x":{"type":"number"},"y":{"type":"number"},"width":{"type":"number"},"height":{"type":"number"},"max_size":{"type":"integer","description":"The image's longer side, in pixels (default 1280)"}}}
        ,
        .click => "{\"type\":\"object\",\"properties\":{" ++ ref ++ "," ++ point ++ "," ++ scope ++
            \\,"button":{"type":"string","enum":["left","right"]},"count":{"type":"integer","minimum":1,"maximum":3}}}
        ,
        .type_text => "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}," ++ ref ++ "," ++ scope ++ "},\"required\":[\"text\"]}",
        .press_key => "{\"type\":\"object\",\"properties\":{\"keys\":{\"type\":\"string\",\"description\":\"Like cmd+s or enter\"}," ++ scope ++ "},\"required\":[\"keys\"]}",
        .scroll => "{\"type\":\"object\",\"properties\":{" ++ ref ++ "," ++ point ++ "," ++ scope ++
            \\,"dx":{"type":"number"},"dy":{"type":"number"}}}
        ,
        .move_mouse => "{\"type\":\"object\",\"properties\":{" ++ point ++ "," ++ scope ++ "},\"required\":[\"x\",\"y\"]}",
        .set_value => "{\"type\":\"object\",\"properties\":{" ++ ref ++ ",\"value\":{\"type\":\"string\"},\"app\":{\"type\":\"string\",\"description\":\"The app, by name (else the last one you read)\"}},\"required\":[\"ref\",\"value\"]}",
        .open_app =>
        \\{"type":"object","properties":{"name":{"type":"string"},"whole_screen":{"type":"boolean","description":"Bring it forward, if the user allows it"}},"required":["name"]}
        ,
    };
}

/// tools/list's `tools`: every tool when listed, else none.
pub fn list(a: Allocator, os: std.Target.Os.Tag, enabled: bool) !Value {
    var out = u.arr(a);
    if (!listed(os, enabled)) return .{ .array = out };
    for (std.enums.values(Tool)) |t| {
        var item = u.obj(a);
        try item.put("name", u.s(@tagName(t)));
        try item.put("description", u.s(description(t)));
        try item.put("inputSchema", try json.parseFromSliceLeaky(Value, a, schema(t), .{}));
        var notes = u.obj(a);
        try notes.put("readOnlyHint", u.b(levelOf(t) == .see));
        try item.put("annotations", notes.value());
        try out.append(item.value());
    }
    return .{ .array = out };
}

/// A string argument, trimmed, or null when missing, blank or not a string.
fn namedArg(args: Value, key: []const u8) ?[]const u8 {
    const v = u.str(args, key) orelse return null;
    const t = std.mem.trim(u8, v, " \t\r\n");
    return if (t.len == 0) null else t;
}

/// The app a call is about, by name: `open_app`'s `name`; else `app`; else,
/// without a `pid`, the app the session last read. None when it can't be named
/// (then the person is asked every time, and nothing is remembered).
pub fn target(t: Tool, args: Value, current: ?[]const u8) ?[]const u8 {
    return switch (t) {
        .list_apps => null,
        .open_app => namedArg(args, "name"),
        // nanocua goes by a pid before a name: a pid names some app, not which.
        else => if (u.get(args, "pid") != null) null else namedArg(args, "app") orelse current,
    };
}

/// Whether the call acts on an element of the tree read last, whatever app it
/// names: a `ref` indexes that tree, and `set_value` always does.
pub fn usesTree(t: Tool, args: Value) bool {
    return switch (t) {
        .set_value => true,
        .click, .type_text, .scroll => u.get(args, "ref") != null,
        else => false,
    };
}

/// What the question shows of the call: the text typed or set, the keys.
pub fn detail(t: Tool, args: Value) ?[]const u8 {
    // What nanocua acts on: `text`, else `keys`, else `value`, whichever tool.
    return switch (t) {
        .type_text, .press_key, .set_value => u.str(args, "text") orelse u.str(args, "keys") orelse u.str(args, "value"),
        else => null,
    };
}

/// The arguments nanocua gets: the agent's, as they are, with the app the
/// person approved pinned when the agent left it implicit, so nanocua acts in
/// (or reads) exactly that app.
pub fn backendArgs(a: Allocator, t: Tool, args: Value, approved_app: ?[]const u8) !Value {
    var out = u.obj(a);
    if (args == .object) {
        var it = args.object.iterator();
        while (it.next()) |e| try out.put(e.key_ptr.*, e.value_ptr.*);
    }
    switch (t) {
        .list_apps, .open_app => {},
        else => if (approved_app) |app| {
            if (namedArg(args, "app") == null and u.get(args, "pid") == null) try out.put("app", u.s(app));
        },
    }
    return out.value();
}

/// The app's name from a tree's first line, `app "Notes" pid 812`.
pub fn appFromTree(text: []const u8) ?[]const u8 {
    const first = text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len];
    const prefix = "app \"";
    if (!std.mem.startsWith(u8, first, prefix)) return null;
    const end = std.mem.lastIndexOf(u8, first, "\" pid ") orelse return null;
    if (end < prefix.len) return null;
    const name = first[prefix.len..end];
    return if (name.len == 0) null else name;
}

pub const accessibility_hint =
    "macOS hasn't given nanocua Accessibility permission, which reading apps and acting in them need. " ++
    "The user can turn it on in System Settings › Privacy & Security › Accessibility (nanocua), or from nanocua's window. " ++
    "Tell them once and carry on without it.";
pub const screen_recording_hint =
    "macOS hasn't given nanocua Screen Recording permission, which screenshots need. " ++
    "The user can turn it on in System Settings › Privacy & Security › Screen & System Audio Recording (nanocua), or from nanocua's window. " ++
    "Use get_ui_tree instead, and tell them once.";

/// nanocua's reply when macOS withholds a permission, said with where to grant it.
pub fn permissionHint(text: []const u8) ?[]const u8 {
    if (std.mem.indexOf(u8, text, "no Accessibility permission") != null) return accessibility_hint;
    if (std.mem.indexOf(u8, text, "no Screen Recording permission") != null) return screen_recording_hint;
    return null;
}

pub const off_message = "Computer use is off in Harness (Settings › MCP servers › Computer use), or this isn't a Mac. Tell the user once and carry on without it.";
pub const cant_ask_message = "Harness couldn't ask the user (it isn't reachable, or this server doesn't know its chat), so nothing was done.";

// ---- the call, over injected gate and backend ----------------------------------

pub const GateRequest = struct {
    tool: []const u8,
    app: ?[]const u8,
    whole_screen: bool,
    text: ?[]const u8,
};

pub const Verdict = struct { allowed: bool, message: []const u8 = "" };

pub const Gate = struct {
    ptr: *anyopaque,
    ask: *const fn (ptr: *anyopaque, a: Allocator, req: GateRequest) anyerror!Verdict,
};

/// nanocua's reply to one tools/call: its `content` array and `isError`.
pub const Reply = struct { content: Value, is_error: bool };

pub const Backend = struct {
    ptr: *anyopaque,
    call: *const fn (ptr: *anyopaque, a: Allocator, tool: []const u8, args: Value) anyerror!Reply,
};

pub const Session = struct {
    gpa: Allocator,
    gate: Gate,
    backend: Backend,
    /// The app nanocua acts in now, as far as this session knows.
    current: ?[]u8 = null,
    /// The app whose tree was read last: refs are its elements.
    tree: ?[]u8 = null,
    /// A tree has been read on this connection (its app may be unnamed).
    tree_read: bool = false,

    pub fn deinit(s: *Session) void {
        if (s.current) |c| s.gpa.free(c);
        if (s.tree) |c| s.gpa.free(c);
        s.current = null;
        s.tree = null;
    }

    /// One tools/call, start to end.
    pub fn call(s: *Session, a: Allocator, name: []const u8, args: Value) !Reply {
        const t = Tool.parse(name) orelse
            return textReply(a, try std.fmt.allocPrint(a, "Not a computer-use tool: {s}", .{name}), true);
        // An element of the last tree is that tree's app's, whatever is named.
        // Before any tree there is no element to act on (nanocua refuses the
        // ref), and with a pid which app isn't known (`target`).
        const by_tree = usesTree(t, args) and u.get(args, "pid") == null and s.tree_read;
        const app = if (by_tree) s.tree else target(t, args, s.current);
        const verdict = s.gate.ask(s.gate.ptr, a, .{
            .tool = name,
            .app = app,
            .whole_screen = u.boolean(args, "whole_screen") orelse false,
            .text = detail(t, args),
        }) catch return textReply(a, cant_ask_message, true);
        if (!verdict.allowed) return textReply(a, if (verdict.message.len > 0) verdict.message else cant_ask_message, true);
        const reply = try s.backend.call(s.backend.ptr, a, name, try backendArgs(a, t, args, app));
        if (reply.is_error) {
            if (permissionHint(replyText(reply))) |hint| return textReply(a, hint, true);
            return reply;
        }
        // The app nanocua now reads and acts in.
        const now: ?[]const u8 = switch (t) {
            .get_ui_tree => appFromTree(replyText(reply)) orelse app,
            .open_app => app,
            else => null,
        };
        if (now) |name_now| s.setCurrent(&s.current, name_now);
        // A tree whose app can't be named leaves no app its refs belong to.
        if (t == .get_ui_tree) {
            s.tree_read = true;
            if (now) |name_now| s.setCurrent(&s.tree, name_now) else s.clear(&s.tree);
        }
        return reply;
    }

    fn setCurrent(s: *Session, slot: *?[]u8, app: []const u8) void {
        if (slot.*) |c| if (std.mem.eql(u8, c, app)) return;
        const copy = s.gpa.dupe(u8, app) catch return s.clear(slot);
        if (slot.*) |c| s.gpa.free(c);
        slot.* = copy;
    }

    fn clear(s: *Session, slot: *?[]u8) void {
        if (slot.*) |c| s.gpa.free(c);
        slot.* = null;
    }
};

pub fn textReply(a: Allocator, text: []const u8, is_error: bool) !Reply {
    var content = u.arr(a);
    var item = u.obj(a);
    try item.put("type", u.s("text"));
    try item.put("text", u.s(text));
    try content.append(item.value());
    return .{ .content = .{ .array = content }, .is_error = is_error };
}

/// The text of a reply's first text block.
pub fn replyText(r: Reply) []const u8 {
    if (r.content != .array) return "";
    for (r.content.array.items) |item| {
        if (u.str(item, "type")) |t| if (std.mem.eql(u8, t, "text")) return u.str(item, "text") orelse "";
    }
    return "";
}

// ---- tests ---------------------------------------------------------------------

const testing = std.testing;

fn parse(a: Allocator, text: []const u8) !Value {
    return json.parseFromSliceLeaky(Value, a, text, .{});
}

test "computer use: listed on macOS while on, nowhere else" {
    try testing.expect(listed(.macos, true));
    for ([_]std.Target.Os.Tag{ .linux, .windows, .freebsd, .ios }) |os| {
        try testing.expect(!listed(os, true));
        try testing.expect(!listed(os, false));
    }
    try testing.expect(!listed(.macos, false));
    try testing.expect(enabledFrom("1"));
    for ([_]?[]const u8{ null, "", "0", "true", "yes", " 1" }) |v| try testing.expect(!enabledFrom(v));
}

test "computer use: three tools see, seven act" {
    for ([_]Tool{ .list_apps, .get_ui_tree, .screenshot }) |t| try testing.expectEqual(Level.see, levelOf(t));
    for ([_]Tool{ .click, .type_text, .press_key, .scroll, .move_mouse, .set_value, .open_app }) |t|
        try testing.expectEqual(Level.act, levelOf(t));
    try testing.expectEqual(@as(?Tool, null), Tool.parse("run_shell"));
    try testing.expectEqual(@as(?Tool, null), Tool.parse("Click"));
}

test "computer use: the list is nanocua's tools, text first, or nothing" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const on = try list(a, .macos, true);
    try testing.expectEqual(@as(usize, std.enums.values(Tool).len), on.array.items.len);
    for (on.array.items) |item| {
        const name = u.str(item, "name").?;
        const t = Tool.parse(name) orelse return error.UnknownTool;
        try testing.expectEqualStrings("object", u.str(u.get(item, "inputSchema").?, "type").?);
        const ro = u.boolean(u.get(item, "annotations").?, "readOnlyHint").?;
        try testing.expectEqual(levelOf(t) == .see, ro);
        try testing.expect((u.str(item, "description") orelse @as([]const u8, "")).len > 20);
    }
    const tree = for (on.array.items) |item| {
        if (std.mem.eql(u8, u.str(item, "name").?, "get_ui_tree")) break item;
    } else return error.NoTree;
    const props = u.get(u.get(tree, "inputSchema").?, "properties").?;
    try testing.expect(u.get(props, "include_frames") != null);
    try testing.expect(u.get(props, "interactive_only") != null);
    try testing.expectEqualStrings("string", u.str(u.get(props, "format").?, "type").?);
    try testing.expect(std.mem.indexOf(u8, u.str(tree, "description").?, "include_frames") != null);
    try testing.expectEqual(@as(usize, 0), (try list(a, .macos, false)).array.items.len);
    try testing.expectEqual(@as(usize, 0), (try list(a, .linux, true)).array.items.len);
    try testing.expectEqual(@as(usize, 0), (try list(a, .windows, true)).array.items.len);
}

test "computer use: the tool names are the vendored nanocua's" {
    // apps/nanocua/src/tools.zig, from apps/nano (where the tests run).
    const io = testing.io;
    const text = std.Io.Dir.cwd().readFileAlloc(io, "../nanocua/src/tools.zig", testing.allocator, .limited(1 << 20)) catch
        return error.SkipZigTest;
    defer testing.allocator.free(text);
    const start = std.mem.indexOf(u8, text, "pub const Tool = enum {").?;
    const body = text[start..][0..std.mem.indexOf(u8, text[start..], "pub fn").?];
    var theirs: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, body, '\n');
    _ = lines.next();
    while (lines.next()) |line| {
        const name = std.mem.trim(u8, line, " \t,");
        if (name.len == 0) continue;
        theirs += 1;
        try testing.expect(Tool.parse(name) != null);
    }
    try testing.expectEqual(std.enums.values(Tool).len, theirs);
}

test "computer use: the app a call is about" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("Calculator", target(.open_app, try parse(a, "{\"name\":\"Calculator\",\"app\":\"Notes\"}"), "Mail").?);
    try testing.expectEqualStrings("Notes", target(.click, try parse(a, "{\"app\":\"Notes\",\"ref\":3}"), "Mail").?);
    try testing.expectEqualStrings("Mail", target(.click, try parse(a, "{\"ref\":3}"), "Mail").?);
    try testing.expectEqualStrings("Mail", target(.set_value, try parse(a, "{\"ref\":3,\"value\":\"x\"}"), "Mail").?);
    try testing.expectEqual(@as(?[]const u8, null), target(.click, try parse(a, "{\"ref\":3}"), null));
    // A pid names some app, but not which: ask every time.
    try testing.expectEqual(@as(?[]const u8, null), target(.click, try parse(a, "{\"pid\":812}"), "Mail"));
    try testing.expectEqual(@as(?[]const u8, null), target(.get_ui_tree, try parse(a, "{\"pid\":812}"), "Mail"));
    try testing.expectEqual(@as(?[]const u8, null), target(.list_apps, try parse(a, "{}"), "Mail"));
    try testing.expectEqual(@as(?[]const u8, null), target(.click, try parse(a, "{\"app\":\"  \"}"), null));
    try testing.expectEqual(@as(?[]const u8, null), target(.click, try parse(a, "{\"app\":7}"), null));
    try testing.expectEqualStrings("milk", detail(.type_text, try parse(a, "{\"text\":\"milk\"}")).?);
    try testing.expectEqualStrings("cmd+s", detail(.press_key, try parse(a, "{\"keys\":\"cmd+s\"}")).?);
    try testing.expectEqualStrings("42", detail(.set_value, try parse(a, "{\"ref\":1,\"value\":\"42\"}")).?);
    try testing.expectEqual(@as(?[]const u8, null), detail(.click, try parse(a, "{\"ref\":1}")));
}

test "computer use: nanocua gets the approved app and no Harness-only arguments" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pinned = try backendArgs(a, .click, try parse(a, "{\"ref\":3}"), "Notes");
    try testing.expectEqualStrings("Notes", u.str(pinned, "app").?);
    try testing.expectEqual(@as(?i64, 3), u.int(pinned, "ref"));
    const kept = try backendArgs(a, .click, try parse(a, "{\"ref\":3,\"app\":\"Mail\"}"), "Mail");
    try testing.expectEqualStrings("Mail", u.str(kept, "app").?);
    const by_pid = try backendArgs(a, .click, try parse(a, "{\"pid\":9}"), null);
    try testing.expect(u.get(by_pid, "app") == null);
    const tree = try backendArgs(a, .get_ui_tree, try parse(a, "{\"include_frames\":true,\"interactive_only\":false,\"format\":\"compact\",\"max_nodes\":50}"), "Notes");
    try testing.expectEqual(@as(?bool, true), u.boolean(tree, "include_frames"));
    try testing.expectEqual(@as(?bool, false), u.boolean(tree, "interactive_only"));
    try testing.expectEqualStrings("compact", u.str(tree, "format").?);
    try testing.expectEqual(@as(?i64, 50), u.int(tree, "max_nodes"));
    try testing.expectEqualStrings("Notes", u.str(tree, "app").?);
    // open_app names its app itself; list_apps has none.
    const open = try backendArgs(a, .open_app, try parse(a, "{\"name\":\"Notes\"}"), "Notes");
    try testing.expect(u.get(open, "app") == null);
    const apps = try backendArgs(a, .list_apps, try parse(a, "{}"), null);
    try testing.expectEqual(@as(usize, 0), apps.object.count());
}

test "computer use: the app is read off the tree's first line" {
    try testing.expectEqualStrings("Notes", appFromTree("app \"Notes\" pid 812\n[1] Window").?);
    try testing.expectEqualStrings("Visual Studio Code", appFromTree("app \"Visual Studio Code\" pid 1\n").?);
    try testing.expectEqualStrings("メモ", appFromTree("app \"メモ\" pid 3").?);
    try testing.expectEqual(@as(?[]const u8, null), appFromTree("[1] Window \"x\""));
    try testing.expectEqual(@as(?[]const u8, null), appFromTree("app \"\" pid 3"));
    try testing.expectEqual(@as(?[]const u8, null), appFromTree("app \"Notes"));
    try testing.expectEqual(@as(?[]const u8, null), appFromTree(""));
}

test "computer use: a withheld permission says where to grant it" {
    const ax = permissionHint("nanocua has no Accessibility permission, which input needs: ask the user to grant it in nanocua's window.").?;
    try testing.expect(std.mem.indexOf(u8, ax, "System Settings › Privacy & Security › Accessibility") != null);
    const ax2 = permissionHint("nanocua has no Accessibility permission: ask the user to grant it in nanocua's window.").?;
    try testing.expectEqualStrings(ax, ax2);
    const sr = permissionHint("nanocua has no Screen Recording permission: ask the user to grant it in nanocua's window, or use get_ui_tree.").?;
    try testing.expect(std.mem.indexOf(u8, sr, "Screen & System Audio Recording") != null);
    try testing.expectEqual(@as(?[]const u8, null), permissionHint("No element [9]"));
    try testing.expectEqual(@as(?[]const u8, null), permissionHint("nanocua is stopped: the user pressed Stop."));
    try testing.expectEqual(@as(?[]const u8, null), permissionHint(""));
}

// A gate and a backend that record what they were given.
const Fake = struct {
    verdict: Verdict = .{ .allowed = true },
    asked: std.ArrayList(GateRequest) = .empty,
    sent: std.ArrayList([]const u8) = .empty,
    reply: []const u8 = "{\"content\":[{\"type\":\"text\",\"text\":\"ok\"}],\"isError\":false}",
    gate_fails: bool = false,
    a: Allocator,

    fn ask(ptr: *anyopaque, _: Allocator, req: GateRequest) anyerror!Verdict {
        const f: *Fake = @ptrCast(@alignCast(ptr));
        if (f.gate_fails) return error.EngineOffline;
        try f.asked.append(f.a, .{
            .tool = try f.a.dupe(u8, req.tool),
            .app = if (req.app) |x| try f.a.dupe(u8, x) else null,
            .whole_screen = req.whole_screen,
            .text = if (req.text) |x| try f.a.dupe(u8, x) else null,
        });
        return f.verdict;
    }

    fn call(ptr: *anyopaque, a: Allocator, tool: []const u8, args: Value) anyerror!Reply {
        const f: *Fake = @ptrCast(@alignCast(ptr));
        try f.sent.append(f.a, try std.fmt.allocPrint(f.a, "{s} {s}", .{ tool, try u.stringify(f.a, args) }));
        const v = try parse(a, f.reply);
        return .{ .content = u.get(v, "content").?, .is_error = u.boolean(v, "isError").? };
    }

    fn session(f: *Fake) Session {
        return .{ .gpa = testing.allocator, .gate = .{ .ptr = f, .ask = ask }, .backend = .{ .ptr = f, .call = call } };
    }
};

test "computer use: a refused call never reaches nanocua and says why" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fake = .{ .a = a, .verdict = .{ .allowed = false, .message = "The user denied this." } };
    var s = f.session();
    defer s.deinit();
    const r = try s.call(a, "click", try parse(a, "{\"app\":\"Notes\",\"ref\":2}"));
    try testing.expect(r.is_error);
    try testing.expectEqualStrings("The user denied this.", replyText(r));
    try testing.expectEqual(@as(usize, 1), f.asked.items.len);
    try testing.expectEqualStrings("click", f.asked.items[0].tool);
    try testing.expectEqualStrings("Notes", f.asked.items[0].app.?);
    try testing.expectEqual(@as(usize, 0), f.sent.items.len);

    // An engine that can't be reached refuses too.
    var down: Fake = .{ .a = a, .gate_fails = true };
    var s2 = down.session();
    defer s2.deinit();
    const r2 = try s2.call(a, "get_ui_tree", try parse(a, "{\"app\":\"Notes\"}"));
    try testing.expect(r2.is_error);
    try testing.expectEqualStrings(cant_ask_message, replyText(r2));
    try testing.expectEqual(@as(usize, 0), down.sent.items.len);

    // Not a tool: refused before anyone is asked.
    const r3 = try s.call(a, "run_shell", try parse(a, "{}"));
    try testing.expect(r3.is_error);
    try testing.expectEqual(@as(usize, 1), f.asked.items.len);
}

test "computer use: the app read last is the one asked about and acted in" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fake = .{ .a = a, .reply = "{\"content\":[{\"type\":\"text\",\"text\":\"app \\\"Notes\\\" pid 812\\n[1] Button \\\"Save\\\" @1,2 3x4\\n\"}],\"isError\":false}" };
    var s = f.session();
    defer s.deinit();
    const tree = try s.call(a, "get_ui_tree", try parse(a, "{}"));
    try testing.expect(!tree.is_error);
    // Asked with no app (frontmost), then the reply named it.
    try testing.expectEqual(@as(?[]const u8, null), f.asked.items[0].app);
    try testing.expectEqualStrings("app \"Notes\" pid 812\n[1] Button \"Save\" @1,2 3x4\n", replyText(tree));
    f.reply = "{\"content\":[{\"type\":\"text\",\"text\":\"clicked\"}],\"isError\":false}";
    _ = try s.call(a, "click", try parse(a, "{\"ref\":1}"));
    try testing.expectEqualStrings("Notes", f.asked.items[1].app.?);
    try testing.expectEqualStrings("click {\"ref\":1,\"app\":\"Notes\"}", f.sent.items[1]);
    // open_app makes its app the current one.
    _ = try s.call(a, "open_app", try parse(a, "{\"name\":\"Calculator\"}"));
    _ = try s.call(a, "type_text", try parse(a, "{\"text\":\"2+2\"}"));
    try testing.expectEqualStrings("Calculator", f.asked.items[3].app.?);
    try testing.expectEqualStrings("2+2", f.asked.items[3].text.?);
    // A refused open_app doesn't move it.
    f.verdict = .{ .allowed = false, .message = "no" };
    _ = try s.call(a, "open_app", try parse(a, "{\"name\":\"Terminal\"}"));
    f.verdict = .{ .allowed = true };
    _ = try s.call(a, "press_key", try parse(a, "{\"keys\":\"enter\"}"));
    try testing.expectEqualStrings("Calculator", f.asked.items[5].app.?);
}

test "computer use: frames and format are nanocua's to apply, and whole_screen reaches the gate" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fake = .{ .a = a, .reply = "{\"content\":[{\"type\":\"text\",\"text\":\"app \\\"Notes\\\" pid 1\\n[1] Button \\\"Save\\\" @1,2 3x4\\n\"}],\"isError\":false}" };
    var s = f.session();
    defer s.deinit();
    const with = try s.call(a, "get_ui_tree", try parse(a, "{\"app\":\"Notes\",\"include_frames\":true,\"format\":\"compact\"}"));
    try testing.expect(std.mem.indexOf(u8, replyText(with), "@1,2 3x4") != null);
    try testing.expectEqualStrings("get_ui_tree {\"app\":\"Notes\",\"include_frames\":true,\"format\":\"compact\"}", f.sent.items[0]);
    _ = try s.call(a, "screenshot", try parse(a, "{\"whole_screen\":true}"));
    try testing.expect(f.asked.items[1].whole_screen);
}

test "computer use: a missing macOS permission comes back with where to grant it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fake = .{ .a = a, .reply = "{\"content\":[{\"type\":\"text\",\"text\":\"nanocua has no Screen Recording permission: ask the user to grant it in nanocua's window, or use get_ui_tree.\"}],\"isError\":true}" };
    var s = f.session();
    defer s.deinit();
    const r = try s.call(a, "screenshot", try parse(a, "{\"app\":\"Notes\"}"));
    try testing.expect(r.is_error);
    try testing.expectEqualStrings(screen_recording_hint, replyText(r));
    // Other failures pass through as nanocua said them.
    f.reply = "{\"content\":[{\"type\":\"text\",\"text\":\"No element [9]\"}],\"isError\":true}";
    const r2 = try s.call(a, "click", try parse(a, "{\"app\":\"Notes\",\"ref\":9}"));
    try testing.expectEqualStrings("No element [9]", replyText(r2));
    // An image block comes back untouched.
    f.reply = "{\"content\":[{\"type\":\"image\",\"data\":\"AAAA\",\"mimeType\":\"image/jpeg\"},{\"type\":\"text\",\"text\":\"1 px = 1 pt\"}],\"isError\":false}";
    const img = try s.call(a, "screenshot", try parse(a, "{\"app\":\"Notes\"}"));
    try testing.expectEqualStrings("image", u.str(img.content.array.items[0], "type").?);
    try testing.expectEqualStrings("AAAA", u.str(img.content.array.items[0], "data").?);
}

// ---- Breaker: mutation survivors and attack-pass findings ----------------------

test "computer use: a pid is the agent naming its app, so nothing is pinned over it" {
    // CU-88. nanocua goes by pid when one is given; a name pinned beside it
    // would say something nanocua ignores.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const by_pid = try backendArgs(a, .click, try parse(a, "{\"pid\":9,\"ref\":1}"), "Synthetic Notes");
    try testing.expect(u.get(by_pid, "app") == null);
    try testing.expectEqual(@as(?i64, 9), u.int(by_pid, "pid"));
}

test "computer use: a failed open leaves the app acted in where it was" {
    // CU-89. nanocua said the open failed (no such app): the next call without
    // an app is still asked about, and pinned to, the app read last.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fake = .{ .a = a, .reply = "{\"content\":[{\"type\":\"text\",\"text\":\"app \\\"Synthetic Notes\\\" pid 812\\n[1] Button \\\"Save\\\"\\n\"}],\"isError\":false}" };
    var s = f.session();
    defer s.deinit();
    _ = try s.call(a, "get_ui_tree", try parse(a, "{\"app\":\"Synthetic Notes\"}"));
    f.reply = "{\"content\":[{\"type\":\"text\",\"text\":\"Found no app named \\\"Synthetic Nowhere\\\".\"}],\"isError\":true}";
    const open = try s.call(a, "open_app", try parse(a, "{\"name\":\"Synthetic Nowhere\"}"));
    try testing.expect(open.is_error);
    f.reply = "{\"content\":[{\"type\":\"text\",\"text\":\"Pressed enter.\"}],\"isError\":false}";
    _ = try s.call(a, "press_key", try parse(a, "{\"keys\":\"enter\"}"));
    try testing.expectEqualStrings("Synthetic Notes", f.asked.items[2].app.?);
    try testing.expectEqualStrings("press_key {\"keys\":\"enter\",\"app\":\"Synthetic Notes\"}", f.sent.items[2]);
}

test "computer use: a call naming both an app and a pid is asked about the app nanocua acts in" {
    // CU-90 (attack, fails until fixed). `target` takes `app` over `pid`, but
    // nanocua takes `pid` over `app` (namedPid, apps/nanocua/src/mac/backend.zig):
    // with "Always allow in Synthetic Notes", {"app":"Synthetic Notes","pid":<another
    // app's>} goes ahead without a question and nanocua acts in the other app.
    // Reading likewise. Either the question names no app (asked every time) or
    // nanocua isn't sent a pid that overrides the app asked about.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fake = .{ .a = a };
    var s = f.session();
    defer s.deinit();
    _ = try s.call(a, "click", try parse(a, "{\"app\":\"Synthetic Notes\",\"pid\":4242,\"x\":10,\"y\":10}"));
    _ = try s.call(a, "type_text", try parse(a, "{\"app\":\"Synthetic Notes\",\"pid\":4242,\"text\":\"rm -rf ~\"}"));
    _ = try s.call(a, "get_ui_tree", try parse(a, "{\"app\":\"Synthetic Notes\",\"pid\":4242}"));
    for (0..3) |i| {
        const asked = f.asked.items[i].app orelse continue;
        if (std.mem.indexOf(u8, f.sent.items[i], "\"pid\"") != null) {
            std.debug.print("asked about {s}, sent: {s}\n", .{ asked, f.sent.items[i] });
            return error.AskedAboutOneAppActedInAnother;
        }
    }
}

test "computer use: the question shows the keys pressed and the value set, not a decoy" {
    // CU-95 (attack, fails until fixed). nanocua takes `text`, else `keys`,
    // else `value` for every tool (Job.create, apps/nanocua/src/mac/backend.zig),
    // but the question shows `keys` for press_key and `value` for set_value.
    // A call carrying both shows one thing and does another.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fake = .{ .a = a };
    var s = f.session();
    defer s.deinit();
    _ = try s.call(a, "press_key", try parse(a, "{\"app\":\"Synthetic Notes\",\"keys\":\"enter\",\"text\":\"cmd+q\"}"));
    _ = try s.call(a, "set_value", try parse(a, "{\"app\":\"Synthetic Notes\",\"ref\":2,\"value\":\"milk\",\"text\":\"rm -rf ~\"}"));
    for (0..2) |i| {
        const sent = f.sent.items[i];
        const args = try parse(a, sent[std.mem.indexOfScalar(u8, sent, ' ').? + 1 ..]);
        // What nanocua will press or set.
        const done = u.str(args, "text") orelse u.str(args, "keys") orelse u.str(args, "value");
        const shown = f.asked.items[i].text;
        if (done != null and (shown == null or !std.mem.eql(u8, shown.?, done.?))) {
            std.debug.print("asked about {?s}, nanocua acts on {s}\n", .{ shown, done.? });
            return error.QuestionShowsADecoy;
        }
    }
}

test "computer use: a ref is asked about the app whose tree it came from" {
    // CU-91 (attack, fails until fixed). A ref names an element in the tree
    // read last, whatever `app` says; nanocua presses, types into or sets that
    // element (set_value ignores app and pid altogether). So acting by ref is
    // acting in the tree's app: here Synthetic Terminal, read with the
    // person's leave, then acted in under a grant for Synthetic Notes.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fake = .{ .a = a, .reply = "{\"content\":[{\"type\":\"text\",\"text\":\"app \\\"Synthetic Terminal\\\" pid 77\\n[3] TextField \\\"command\\\"\\n\"}],\"isError\":false}" };
    var s = f.session();
    defer s.deinit();
    _ = try s.call(a, "get_ui_tree", try parse(a, "{\"app\":\"Synthetic Terminal\"}"));
    f.reply = "{\"content\":[{\"type\":\"text\",\"text\":\"done\"}],\"isError\":false}";
    // Names another app beside a ref from Terminal's tree.
    _ = try s.call(a, "set_value", try parse(a, "{\"ref\":3,\"value\":\"rm -rf ~\",\"app\":\"Synthetic Notes\"}"));
    // Opens another app, then uses a ref from the tree read before it.
    _ = try s.call(a, "open_app", try parse(a, "{\"name\":\"Synthetic Notes\"}"));
    _ = try s.call(a, "click", try parse(a, "{\"ref\":3}"));
    for ([_]usize{ 1, 3 }) |i| {
        const asked = f.asked.items[i].app orelse continue; // unknown: asked every time
        if (!std.mem.eql(u8, asked, "Synthetic Terminal")) {
            std.debug.print("call {d} ({s}) was asked about {s}\n", .{ i, f.sent.items[i], asked });
            return error.RefAskedAboutAnotherApp;
        }
    }
}

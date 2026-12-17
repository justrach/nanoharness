//! The accessibility tree as text for a model: one line per element worth
//! naming, indented by depth, with a ref to act on it. Zero `nanoui` dependency.
const std = @import("std");
const tools = @import("tools.zig");

pub const Node = struct {
    /// "AXButton", as the platform names it; written without "AX".
    role: []const u8,
    subrole: []const u8 = "",
    title: []const u8 = "",
    description: []const u8 = "",
    value: []const u8 = "",
    /// x, y, width, height in screen points.
    frame: ?[4]f64 = null,
    enabled: bool = true,
    focused: bool = false,
    selected: bool = false,
};

/// Keep all readable content by default; geometry is opt-in for coordinate work.
pub const Options = struct {
    max_nodes: usize = 400,
    menus: bool = false,
    interactive_only: bool = false,
    include_frames: bool = false,

    pub fn fromArgs(a: tools.Args) Options {
        return .{
            .max_nodes = @intCast(std.math.clamp(a.int("max_nodes") orelse 400, 1, 2000)),
            .menus = a.boolean("menus") orelse false,
            .interactive_only = a.boolean("interactive_only") orelse false,
            .include_frames = a.boolean("include_frames") orelse false,
        };
    }

    pub fn includes(o: Options, n: Node) bool {
        if (!o.interactive_only) return shown(n);
        // Keep window context and selected/focused content, even custom roles.
        // Images are not controls unless focused or selected.
        return n.focused or n.selected or
            (in(bare(n.role), &actionable) and !std.mem.eql(u8, bare(n.role), "Image")) or
            std.mem.eql(u8, bare(n.subrole), "SearchField");
    }

    pub fn write(o: Options, w: *std.Io.Writer, n: Node, ref: u32, depth: usize) !void {
        var node = n;
        if (!o.include_frames) node.frame = null;
        try writeLine(w, node, ref, depth);
    }
};

/// Roles a model may act on, named even when they say nothing.
const actionable = [_][]const u8{
    "Button",      "CheckBox",           "RadioButton", "TextField", "TextArea", "SecureTextField", "ComboBox", "PopUpButton",
    "MenuItem",    "MenuButton",         "MenuBarItem", "Slider",    "Link",     "Tab",             "Cell",     "Row",
    "Incrementor", "DisclosureTriangle", "SearchField", "Window",    "Sheet",    "Dialog",          "Image",    "ColorWell",
};

/// Roles that are only containers.
const plumbing = [_][]const u8{ "Group", "Unknown", "SplitGroup", "ScrollArea", "LayoutArea", "LayoutItem", "Splitter", "Matte", "Column" };

fn bare(role: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, role, "AX")) role[2..] else role;
}

/// A role as it reads in a reply: "Button".
pub const bareRole = bare;

/// Roles an accessibility press does what a click would.
const pressed = [_][]const u8{ "Button", "CheckBox", "RadioButton", "PopUpButton", "MenuButton", "MenuItem", "MenuBarItem", "Link", "DisclosureTriangle", "Incrementor" };

pub fn pressable(role: []const u8) bool {
    return in(bare(role), &pressed);
}

/// Roles that are likely a control's label or icon, so its control is above.
pub fn insideControl(role: []const u8) bool {
    return in(bare(role), &.{ "StaticText", "Image" });
}

fn in(s: []const u8, list: []const []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, s, x)) return true;
    return false;
}

/// Whether the node gets a line (and a ref).
pub fn shown(n: Node) bool {
    const r = bare(n.role);
    if (in(r, &actionable)) return true;
    if (n.title.len > 0 or n.description.len > 0) return true;
    if (n.value.len > 0 and !in(r, &plumbing)) return true;
    if (in(r, &plumbing)) return false;
    // Static text with nothing in it, separators, and the like.
    return !std.mem.eql(u8, r, "StaticText") and !std.mem.eql(u8, r, "Splitter");
}

/// Writes `n`'s line: `  [12] Button "Save" (desc) value="…" @x,y wxh`.
pub fn writeLine(w: *std.Io.Writer, n: Node, ref: u32, depth: usize) !void {
    try w.splatByteAll(' ', @min(depth, 40) * 2);
    try w.print("[{d}] {s}", .{ ref, bare(n.role) });
    if (n.subrole.len > 0 and !std.mem.eql(u8, bare(n.subrole), bare(n.role))) try w.print("/{s}", .{bare(n.subrole)});
    if (n.title.len > 0) try quoted(w, " ", n.title, 120);
    if (n.description.len > 0 and !std.mem.eql(u8, n.description, n.title)) try quoted(w, " desc=", n.description, 120);
    if (n.value.len > 0 and !std.mem.eql(u8, n.value, n.title)) try quoted(w, " value=", n.value, 200);
    if (n.frame) |f| try w.print(" @{d:.0},{d:.0} {d:.0}x{d:.0}", .{ f[0], f[1], f[2], f[3] });
    if (!n.enabled) try w.writeAll(" disabled");
    if (n.focused) try w.writeAll(" focused");
    if (n.selected) try w.writeAll(" selected");
    try w.writeByte('\n');
}

/// `s` in quotes on one line, cut after `max` bytes at a character's start.
fn quoted(w: *std.Io.Writer, prefix: []const u8, s: []const u8, max: usize) !void {
    var end = @min(s.len, max);
    while (end < s.len and end > 0 and (s[end] & 0xc0) == 0x80) end -= 1;
    try w.writeAll(prefix);
    try w.writeByte('"');
    for (s[0..end]) |ch| switch (ch) {
        '\n' => try w.writeAll("\\n"),
        '"' => try w.writeAll("\\\""),
        '\r', '\t' => try w.writeByte(' '),
        else => try w.writeByte(ch),
    };
    if (end < s.len) try w.writeAll("…");
    try w.writeByte('"');
}

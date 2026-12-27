//! The themes, as the GPUI app offers them: the desktop catalog exported to
//! apps/nano/themes.json, which crates/theme's
//! `desktop_catalog_matches_nano_bundle` keeps in lockstep with the Rust
//! desktop registry, then the custom ones the theme library holds
//! (`theme-library.json` in Harness's data folder, which either app's Add
//! theme writes). Each variant is made nano's `theme.Colors` as
//! crates/ui/src/theme.rs derives its roles, a custom one's words made
//! readable as `harden_model_foreground` makes them.
const std = @import("std");
const nanoui = @import("nanoui");
const Color = nanoui.ui.Color;
const theme = @import("theme.zig");
const json = std.json;
const theme_library = @import("theme_library.zig");

pub const Variant = struct {
    id: []const u8,
    family: []const u8,
    name: []const u8,
    dark: bool,
    colors: theme.Colors,
};

var builtins: ?[]const Variant = null;
/// The built-ins, then the library's custom families, as last read.
var everything: []const Variant = &.{};
var custom_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
var builtin_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);

/// Every variant, built-ins first, each family's in its order.
pub fn all() []const Variant {
    if (builtins == null) {
        // In an arena: straight from the page allocator, each of the
        // catalog's thousands of strings and objects took a page of its own
        // (87 MB for a 103 KB file).
        builtins = parse(builtin_arena.allocator(), @import("themes_json").json, true) catch &.{};
        everything = builtins.?;
    }
    return everything;
}

/// Reads the theme library in `data_dir` again (`CustomThemeLibrary`):
/// its entries' families join the built-ins. A missing or unreadable file
/// leaves only the built-ins.
pub fn loadLibrary(io: std.Io, data_dir: []const u8) void {
    // The built-ins' own list: the combined one is the arena's, reset now.
    _ = all();
    const b = builtins.?;
    _ = custom_arena.reset(.retain_capacity);
    const a = custom_arena.allocator();
    everything = b;
    library = .{};
    load_warning = null;
    @import("custom_themes.zig").loadUserThemes(io, data_dir);
    library = theme_library.load(a, io, data_dir) catch {
        load_warning = a.dupe(u8, theme_library.last_error) catch null;
        return;
    };
    var out: std.ArrayList(Variant) = .empty;
    out.appendSlice(a, b) catch return;
    for (library.entries.items) |e| {
        if (e != .object) continue;
        const family = e.object.get("family") orelse continue;
        if (family != .object) continue;
        appendFamily(a, &out, family.object, false) catch continue;
    }
    everything = out.items;
}

/// The library as last read: its entries, in the arena `loadLibrary` resets.
pub var library: theme_library.Library = .{};
/// Why it couldn't be read (`load_warning`), until the next read.
pub var load_warning: ?[]const u8 = null;

/// A library or import variant's colours, made readable as an imported
/// theme's are.
pub fn colorsOf(o: json.ObjectMap) ?theme.Colors {
    return derive(o, std.mem.eql(u8, str(o, "appearance"), "dark"), false);
}

/// Saved `graff-moon` is the old opt-in id for today's default dark.
pub fn canonicalId(id: []const u8) []const u8 {
    return if (std.mem.eql(u8, id, "graff-moon")) "codegraff-dark" else id;
}

/// A snap-only palette painted over a bundled id. The picker catalog is
/// unchanged; `zig build snap` uses this so candidate re-hues can be
/// drawn without adding rows.
var snap_overlay: ?Variant = null;
var snap_focus_ring_px: f32 = 1;
var snap_focus_opaque: bool = false;

/// Paint `o` (a catalog variant object) over `id` for this process.
pub fn setSnapOverlay(id: []const u8, o: json.ObjectMap) void {
    snap_overlay = null;
    snap_focus_ring_px = 1;
    snap_focus_opaque = false;
    const base = find(id) orelse return;
    const dark = std.mem.eql(u8, str(o, "appearance"), "dark");
    var colors = derive(o, dark, true) orelse return;
    // Keep Codegraff's sidebar and frost behaviour even when the overlay
    // object has no catalog id.
    colors.is_harp = base.colors.is_harp;
    colors.is_warm_harp = base.colors.is_warm_harp;
    snap_overlay = .{
        .id = base.id,
        .family = base.family,
        .name = base.name,
        .dark = base.dark,
        .colors = colors,
    };
    if (o.get("snapFocusRing")) |v| {
        const px: f32 = switch (v) {
            .integer => @floatFromInt(v.integer),
            .float => @floatCast(v.float),
            else => 1,
        };
        snap_focus_ring_px = px;
        snap_focus_opaque = px >= 2;
    }
}

pub fn clearSnapOverlay() void {
    snap_overlay = null;
    snap_focus_ring_px = 1;
    snap_focus_opaque = false;
}

pub fn snapOverlayActive() bool {
    return snap_overlay != null;
}

/// Every bundled theme focuses the composer with the same calm 1px edge,
/// the caret colour at 55%. A snap overlay can pin another width.
pub fn composerFocusRingPx(k: theme.Colors) f32 {
    _ = k;
    if (snap_overlay != null) return snap_focus_ring_px;
    return 1;
}

pub fn composerFocusOpaque(k: theme.Colors) bool {
    _ = k;
    if (snap_overlay != null) return snap_focus_opaque;
    return false;
}

pub fn find(id: []const u8) ?*const Variant {
    const want = canonicalId(id);
    if (snap_overlay) |*v| if (std.mem.eql(u8, v.id, want)) return v;
    for (all()) |*v| if (std.mem.eql(u8, v.id, want)) return v;
    return @import("custom_themes.zig").findVariant(id);
}

/// True when `id` is present in the bundled `themes.json` catalog (requiring
/// no disk read of `theme-library.json` or custom user themes for frame 1).
pub fn hasBuiltin(id: []const u8) bool {
    const want = canonicalId(id);
    for (all()) |v| if (std.mem.eql(u8, v.id, want)) return true;
    return false;
}

fn parse(gpa: std.mem.Allocator, text: []const u8, curated: bool) ![]const Variant {
    const doc = try json.parseFromSliceLeaky(json.Value, gpa, text, .{});
    var out: std.ArrayList(Variant) = .empty;
    const families = (doc.object.get("families") orelse return error.Catalog).array.items;
    for (families) |f| if (f == .object) try appendFamily(gpa, &out, f.object, curated);
    return out.items;
}

fn appendFamily(gpa: std.mem.Allocator, out: *std.ArrayList(Variant), f: json.ObjectMap, curated: bool) !void {
    const variants = f.get("variants") orelse return;
    if (variants != .array) return;
    for (variants.array.items) |v| {
        if (v != .object) continue;
        const o = v.object;
        const dark = std.mem.eql(u8, str(o, "appearance"), "dark");
        try out.append(gpa, .{
            .id = str(o, "id"),
            .family = str(o, "familyId"),
            .name = str(o, "name"),
            .dark = dark,
            .colors = derive(o, dark, curated) orelse continue,
        });
    }
}

fn str(o: json.ObjectMap, key: []const u8) []const u8 {
    const v = o.get(key) orelse return "";
    return if (v == .string) v.string else "";
}

/// "#rrggbb" or "#rrggbbaa".
pub fn hex(s: []const u8) ?Color {
    if (s.len != 7 and s.len != 9 or s[0] != '#') return null;
    const n = std.fmt.parseInt(u32, s[1..], 16) catch return null;
    const rgba: u32 = if (s.len == 7) (n << 8) | 0xff else n;
    return .{
        .r = @as(f32, @floatFromInt((rgba >> 24) & 0xff)) / 255,
        .g = @as(f32, @floatFromInt((rgba >> 16) & 0xff)) / 255,
        .b = @as(f32, @floatFromInt((rgba >> 8) & 0xff)) / 255,
        .a = @as(f32, @floatFromInt(rgba & 0xff)) / 255,
    };
}

/// Light's chip wash is accent at 31/255 over the page. Codegraff Dark
/// uses the same alpha over the raised surface so chips read as a tinted
/// fill.
pub const chip_tint_alpha: f32 = 31.0 / 255.0;

/// `top` laid over the opaque `base` as the GPU blends it: its alpha in
/// 8 bits, the result to the byte.
pub fn over(base: Color, top: Color) Color {
    const a = @round(top.a * 255) / 255;
    const ch = struct {
        fn f(b: f32, t: f32, al: f32) f32 {
            return @round((b + (t - b) * al) * 255) / 255;
        }
    };
    return .{ .r = ch.f(base.r, top.r, a), .g = ch.f(base.g, top.g, a), .b = ch.f(base.b, top.b, a), .a = 1 };
}

/// A variant's roles, as theme.rs's `apply_model` and the paint helpers
/// derive them (`wash`, `user_bubble_bg`, the composer's flattened input).
fn derive(o: json.ObjectMap, dark: bool, curated: bool) ?theme.Colors {
    const cs = (o.get("colors") orelse return null).object;
    const acc = (o.get("accent") orelse return null).object;
    const term = (o.get("terminal") orelse return null).object;
    const syn = (o.get("syntax") orelse return null).object;
    const col = struct {
        fn get(m: json.ObjectMap, key: []const u8) Color {
            const v = m.get(key) orelse return .{};
            return if (v == .string) hex(v.string) orelse .{} else .{};
        }
    };
    const white: Color = .{ .r = 1, .g = 1, .b = 1 };
    const black: Color = .{};
    // `wash`: near-white (hsl 0.92) in dark, near-black (0.10) in light.
    const wash: Color = if (dark) Color.hex(0xebebeb) else Color.hex(0x1a1a1a);
    const codegraff = curated and (std.mem.eql(u8, str(o, "id"), "codegraff-dark") or std.mem.eql(u8, str(o, "id"), "codegraff-light"));
    const shell = col.get(cs, "shell");
    const background = col.get(cs, "background");
    const raised = col.get(cs, "raised");
    const accent = col.get(acc, "primary");
    const accent_wash = col.get(acc, "wash");
    // An authored `accent.chip` is the lighter hue on a Light-style wash
    // over raised (Codegraff Dark's blue chips). Other variants keep send
    // accent on `accent.wash`. `col.get` would treat a missing key as
    // opaque black, so presence has to be the JSON key.
    const chip = if (acc.get("chip")) |v| (if (v == .string) hex(v.string) orelse accent else accent) else accent;
    const derived_chip_wash = if (acc.get("chip") != null) over(raised, accent.alpha(chip_tint_alpha)) else accent_wash;
    const chip_wash = if (acc.get("chipWash")) |v|
        (if (v == .string) hex(v.string) orelse derived_chip_wash else derived_chip_wash)
    else
        derived_chip_wash;
    const selection = blk: {
        const s = col.get(acc, "selection");
        break :blk if (s.a > 0) s else col.get(acc, "primary").alpha(0.28);
    };
    const caret = blk: {
        const c = col.get(acc, "caret");
        break :blk if (c.a > 0) c else col.get(acc, "primary");
    };
    var text = col.get(cs, "text");
    var muted = col.get(cs, "textMuted");
    var on_solid = col.get(cs, "onSolid");
    if (!curated) {
        // An imported theme's words are made readable on every surface they
        // sit on (`harden_model_foreground`, 4.5:1).
        const mc = @import("model_color.zig");
        const m8 = struct {
            fn get(m: json.ObjectMap, key: []const u8) mc.Rgba {
                const v = m.get(key) orelse return .{};
                return if (v == .string) mc.Rgba.parse(v.string) orelse .{} else .{};
            }
        };
        const grounds = [_]mc.Rgba{ m8.get(cs, "background"), m8.get(cs, "shell"), m8.get(cs, "raised"), m8.get(cs, "card"), m8.get(cs, "dialog"), m8.get(cs, "overlay"), m8.get(cs, "input") };
        const safe_text = mc.harden(m8.get(cs, "text"), &grounds, 4.5, null);
        const safe_muted = mc.harden(m8.get(cs, "textMuted"), &grounds, 4.5, safe_text);
        const safe_on = mc.harden(m8.get(cs, "onSolid"), &.{m8.get(cs, "solid")}, 4.5, safe_text);
        text = safe_text.color();
        muted = safe_muted.color();
        on_solid = safe_on.color();
    }
    var glyph: [3]Color = .{ .{}, .{}, .{} };
    if (acc.get("glyph")) |g| if (g == .array) for (g.array.items[0..@min(3, g.array.items.len)], 0..) |c, i| {
        glyph[i] = if (c == .string) hex(c.string) orelse .{} else .{};
    };
    var ansi: [16]Color = @splat(.{});
    if (term.get("ansi")) |list| if (list == .array) for (list.array.items[0..@min(16, list.array.items.len)], 0..) |c, i| {
        ansi[i] = if (c == .string) hex(c.string) orelse .{} else .{};
    };
    // The Markdown hues come from the appearance's own palette
    // (`SyntaxPalette::dark`/`light`), which a variant's roles leave be.
    const base = theme.fallback(dark).syntax;
    return .{
        .dark = dark,
        .is_codegraff = codegraff,
        .is_harp = codegraff or (curated and (std.mem.eql(u8, str(o, "id"), "harp-light") or std.mem.eql(u8, str(o, "id"), "harp-dark") or std.mem.eql(u8, str(o, "id"), "warm-harp-light") or std.mem.eql(u8, str(o, "id"), "warm-harp-dark"))),
        .is_warm_harp = codegraff or (curated and (std.mem.eql(u8, str(o, "id"), "warm-harp-light") or std.mem.eql(u8, str(o, "id"), "warm-harp-dark"))),
        .active = col.get(cs, "active"),
        .recommended_frosted = std.mem.eql(u8, str(o, "recommendedSurfaceTreatment"), "frosted"),
        .input_tint = col.get(cs, "input"),
        .overlay = col.get(cs, "overlay"),
        .card = col.get(cs, "card"),
        .panel = shell,
        .background = background,
        .shell = shell,
        .sidebar = shell,
        .raised = raised,
        .text = text,
        .muted = muted,
        .faint = col.get(cs, "textFaint"),
        .subline = if (codegraff) col.get(cs, "textFaint") else over(shell, muted.alpha(0.5)),
        .accent = accent,
        .accent_strong = blk: {
            const strong = col.get(acc, "strong");
            break :blk if (strong.a > 0) strong else col.get(acc, "primary");
        },
        .on_accent = blk: {
            const on = col.get(acc, "on");
            break :blk if (on.a > 0) on else white;
        },
        .accent_wash = accent_wash,
        .chip = if (codegraff and !dark) theme.ensureContrast(chip, over(raised, chip_wash), 4.8) else chip,
        .chip_wash = chip_wash,
        .selection = selection,
        .caret = caret,
        .glyph = glyph,
        .danger = col.get(cs, "danger"),
        .danger_muted = col.get(cs, "dangerMuted"),
        .warning = col.get(cs, "warning"),
        .success = col.get(cs, "success"),
        .success_muted = col.get(cs, "successMuted"),
        .border = col.get(cs, "border"),
        .border_strong = col.get(cs, "borderStrong"),
        .hover = col.get(cs, "hover"),
        .selected = selection,
        // Separate the prompt and writing area from the reply by tone,
        // reserving the brighter amber for actions and focus.
        .user_bubble = if (codegraff and dark) text.alpha(0.115) else wash.alpha(if (dark) 0.08 else 0.04),
        .composer = if (codegraff and dark) over(raised, text.alpha(0.045)) else over(background, col.get(cs, "input")),
        .code_bg = (if (dark) white else black).alpha(0.035),
        .code_header = (if (dark) white else black).alpha(0.02),
        .tone = if (dark) white else black,
        .ansi = ansi,
        .solid = col.get(cs, "solid"),
        .on_solid = on_solid,
        .diff_add = col.get(cs, "diffAdd"),
        .diff_del = col.get(cs, "diffDelete"),
        .syntax = .{
            .comment = col.get(syn, "comment"),
            .keyword = col.get(syn, "keyword"),
            .string = col.get(syn, "string"),
            .number = col.get(syn, "number"),
            .type = col.get(syn, "type"),
            .function = col.get(syn, "function"),
            .property = col.get(syn, "property"),
            .variable = col.get(syn, "variable"),
            .punctuation = col.get(syn, "punctuation"),
            .tag = col.get(syn, "tag"),
            .attribute = col.get(syn, "attribute"),
            .invalid = col.get(syn, "invalid"),
            .markup_heading = base.markup_heading,
            .markup_raw = base.markup_raw,
            .markup_link = base.markup_link,
            .markup_reference = base.markup_reference,
            .markup_emphasis = base.markup_emphasis,
            .markup_strong = base.markup_strong,
        },
    };
}

const testing = std.testing;

fn same(a: Color, b: Color) bool {
    const near = struct {
        fn f(x: f32, y: f32) bool {
            return @abs(x - y) <= 1.5 / 255.0;
        }
    };
    return near.f(a.r, b.r) and near.f(a.g, b.g) and near.f(a.b, b.b) and near.f(a.a, b.a);
}

test "Codegraff uses the desktop palette rather than the mobile palette" {
    const dark = (find("codegraff-dark") orelse return error.Missing).colors;
    const light = (find("codegraff-light") orelse return error.Missing).colors;
    try testing.expect(same(dark.background, .hex(0x191a1d)));
    try testing.expect(same(dark.accent, .hex(0xefb183)));
    try testing.expect(same(light.shell, .hex(0xeae5dc)));
    try testing.expect(same(light.accent, .hex(0xb57931)));
    try testing.expect(theme.contrast(light.chip, over(light.raised, light.chip_wash)) >= 4.5);
    try testing.expect(same(light.chip_wash, light.accent_wash));
    try testing.expectEqual(dark.shell, dark.sidebar);
    try testing.expectEqual(light.shell, light.sidebar);
}

test "every built-in variant is offered, Codegraff among them" {
    try testing.expect(all().len >= 30);
    var light: usize = 0;
    var named_moon: usize = 0;
    for (all()) |v| {
        if (!v.dark) light += 1;
        if (std.mem.eql(u8, v.id, "graff-moon") or std.mem.eql(u8, v.name, "Graff Moon")) named_moon += 1;
    }
    try testing.expect(light >= 10);
    try testing.expectEqual(@as(usize, 0), named_moon);
    try testing.expectEqualStrings("Codegraff Dark", find("codegraff-dark").?.name);
    try testing.expectEqualStrings("codegraff-dark", find("graff-moon").?.id);
}

test "a snap overlay paints over Codegraff Dark without adding a picker row" {
    const n = all().len;
    const orig = find("codegraff-dark") orelse return error.Missing;
    try testing.expect(same(orig.colors.background, .hex(0x191a1d)));
    const doc = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"appearance":"dark","colors":{"background":"#1c212f","shell":"#202735","raised":"#262d3c","card":"#262d3c","dialog":"#262d3c","overlay":"#262d3c","hover":"#2f3647","active":"#2f3647","border":"#353d4f","borderStrong":"#4f586b","text":"#eae6df","textMuted":"#a7aebc","textFaint":"#a7aebc","solid":"#eae6df","onSolid":"#000000","danger":"#c3989f","dangerMuted":"#d5b7bc","warning":"#c4b49a","warningMuted":"#d6cab8","success":"#99b5b8","successMuted":"#b8cbcd","input":"#262d3c","cursor":"#eae6df66","diffAdd":"#99b5b8","diffDelete":"#c3989f","diffHunk":"#8394bb14"},"accent":{"primary":"#8394bb","strong":"#8394bb","chip":"#c1cfee","wash":"#8394bb47","on":"#000000","selection":"#8394bb52","caret":"#c9a46e","activity":"#8394bb","glyph":["#a7b3d0","#8394bb","#687798"]},"syntax":{"attribute":"#c8bc8e","boolean":"#c8bc8e","comment":"#9a96a5","constant":"#c8bc8e","constructor":"#d8a894","embedded":"#afabba","escape":"#c8bc8e","function":"#70a8c4","functionBuiltin":"#70a8c4","invalid":"#c3989f","keyword":"#c4b4d4","label":"#70a8c4","macro":"#c4b4d4","number":"#c8bc8e","operator":"#c4b4d4","parameter":"#eae6df","property":"#eae6df","punctuation":"#afabba","string":"#8fb8a8","stringSpecial":"#c8bc8e","tag":"#c3989f","type":"#d8a894","typeBuiltin":"#d8a894","variable":"#eae6df","variableSpecial":"#c4b4d4"},"terminal":{"background":"#1c212f","foreground":"#eae6df","selection":"#8394bb52","ansi":["#1c212f","#c3989f","#99b5b8","#c4b49a","#8394bb","#b4a3c4","#8bb7aa","#eae6df","#6e6a78","#d5b7bc","#b8cbcd","#d6cab8","#a7b3d0","#cbb8d8","#a2c8bd","#f4f2f8"]}}
    , .{});
    defer doc.deinit();
    defer clearSnapOverlay();
    setSnapOverlay("codegraff-dark", doc.value.object);
    try testing.expectEqual(n, all().len);
    const overlaid = find("codegraff-dark") orelse return error.Missing;
    try testing.expect(same(overlaid.colors.background, .hex(0x1c212f)));
    try testing.expect(same(overlaid.colors.accent, .hex(0x8394bb)));
    try testing.expectEqualStrings("Codegraff Dark", overlaid.name);
    try testing.expectEqualStrings("codegraff-dark", overlaid.id);
    try testing.expect(overlaid.colors.is_harp);
    try testing.expect(overlaid.colors.is_warm_harp);
    try testing.expectEqual(@as(f32, 1), composerFocusRingPx(overlaid.colors));
    try testing.expect(!composerFocusOpaque(overlaid.colors));
    var catalog_charcoal: usize = 0;
    for (all()) |v| {
        if (std.mem.eql(u8, v.id, "codegraff-dark") and same(v.colors.background, .hex(0x191a1d))) catalog_charcoal += 1;
    }
    try testing.expectEqual(@as(usize, 1), catalog_charcoal);
}

test "a saved graff-moon id aliases to Codegraff Dark" {
    const moon = find("graff-moon") orelse return error.Missing;
    const dark = find("codegraff-dark") orelse return error.Missing;
    try testing.expectEqualStrings("codegraff-dark", moon.id);
    try testing.expectEqualStrings(dark.id, moon.id);
    try testing.expect(same(moon.colors.accent, dark.colors.accent));
    try testing.expect(same(moon.colors.chip, dark.colors.chip));
}

test "Codegraff Dark is the default with peach accents on charcoal" {
    const dark = find("codegraff-dark") orelse return error.Missing;
    const light = find("codegraff-light") orelse return error.Missing;
    try testing.expect(dark.dark);
    try testing.expect(!dark.colors.inline_on_raised);
    try testing.expectEqualStrings("codegraff-dark", @import("view_settings_appearance.zig").default_dark_id);
    try testing.expectEqualStrings("codegraff-light", @import("view_settings_appearance.zig").default_light_id);
    try testing.expectEqualStrings("Codegraff Dark", dark.name);
    try testing.expect(same(dark.colors.background, .hex(0x191a1d)));
    try testing.expect(same(dark.colors.shell, .hex(0x131416)));
    try testing.expectEqual(dark.colors.shell, dark.colors.sidebar);
    try testing.expect(same(dark.colors.raised, .hex(0x26272b)));
    try testing.expect(same(dark.colors.active, .hex(0x383b42)));
    try testing.expect(same(dark.colors.hover, .hex(0x2b2d32)));
    try testing.expect(same(dark.colors.border, .hex(0x55575d)));
    try testing.expect(same(dark.colors.border_strong, .hex(0x6d7077)));
    try testing.expect(same(dark.colors.text, .hex(0xedeef2)));
    try testing.expect(same(dark.colors.muted, .hex(0xb8bbc3)));
    try testing.expect(same(dark.colors.faint, .hex(0xa4a7b0)));
    try testing.expect(same(dark.colors.accent, .hex(0xefb183)));
    try testing.expect(same(dark.colors.caret, .hex(0xf8b27f)));
    try testing.expect(!same(dark.colors.caret, dark.colors.accent));
    try testing.expect(same(dark.colors.danger, .hex(0xe69c9e)));
    try testing.expect(same(dark.colors.success, .hex(0x88ccb5)));
    try testing.expect(same(dark.colors.diff_add, .hex(0x88ccb5)));
    try testing.expect(same(dark.colors.diff_del, .hex(0xe69c9e)));
    try testing.expect(same(dark.colors.chip, .hex(0xfcdfc4)));
    try testing.expect(!same(dark.colors.chip, dark.colors.accent));
    try testing.expect(!same(dark.colors.chip, dark.colors.text));
    try testing.expect(same(dark.colors.chip_wash, over(dark.colors.raised, dark.colors.accent.alpha(chip_tint_alpha))));
    try testing.expect(same(dark.colors.chip_wash, .hex(0x3e3836)));
    try testing.expect(!same(dark.colors.chip_wash, dark.colors.raised));
    try testing.expect(!same(dark.colors.chip_wash, dark.colors.accent_wash));
    try testing.expect(!same(dark.colors.accent, light.colors.accent));
    try testing.expect(!same(dark.colors.syntax.keyword, dark.colors.accent));
    try testing.expect(!same(light.colors.syntax.keyword, light.colors.accent));
    // A calm focus edge: the shared 1px hairline in the caret colour at
    // 55%, not a 2px opaque ring.
    try testing.expectEqual(@as(f32, 1), composerFocusRingPx(dark.colors));
    try testing.expect(!composerFocusOpaque(dark.colors));
    const t = @import("theme.zig");
    const text_c = t.contrast(dark.colors.text, dark.colors.background);
    const muted_c = t.contrast(dark.colors.muted, dark.colors.background);
    const chip_c = t.contrast(dark.colors.chip, dark.colors.chip_wash);
    const ring_c = t.contrast(dark.colors.caret, dark.colors.raised);
    const border_c = t.contrast(dark.colors.border, dark.colors.background);
    try testing.expect(text_c >= 15);
    try testing.expect(muted_c >= 9);
    try testing.expect(chip_c >= 9);
    try testing.expect(ring_c >= 3);
    try testing.expect(border_c >= 2.4);
    // Limit glare on both the page and the raised content plane.
    try testing.expect(text_c <= 17);
    try testing.expect(t.contrast(dark.colors.text, dark.colors.raised) <= 14);
    // Three text tiers: faint is its own step below muted, and still
    // reads at 4.5:1 on every ground it is drawn on, the selected and
    // hovered rows included.
    try testing.expect(!same(dark.colors.faint, dark.colors.muted));
    try testing.expect(t.contrast(dark.colors.faint, dark.colors.background) < muted_c);
    for ([_]Color{ dark.colors.background, dark.colors.shell, dark.colors.raised, dark.colors.hover, over(dark.colors.shell, dark.colors.selection), over(dark.colors.raised, dark.colors.selection) }) |ground|
        try testing.expect(t.contrast(dark.colors.faint, ground) >= 4.5);
    // The focused composer edge, as the GPU blends it, still stands out
    // 3:1 from the plane inside it and the page around it.
    const edge = @import("view_composer.zig").planeEdge(dark.colors, true);
    try testing.expect(edge.a < 1);
    try testing.expect(t.contrast(over(dark.colors.raised, edge), dark.colors.raised) >= 3);
    try testing.expect(t.contrast(over(dark.colors.background, edge), dark.colors.background) >= 3);
    // Hairlines stay quieter than the strong edge, which still bounds a
    // control at 3:1 on the raised plane.
    try testing.expect(t.contrast(dark.colors.border, dark.colors.raised) < t.contrast(dark.colors.border_strong, dark.colors.raised));
    try testing.expect(t.contrast(dark.colors.border_strong, dark.colors.raised) >= 3);
    // The active row is a calm wash: no brighter than a hovered row.
    const black: Color = .hex(0x000000);
    try testing.expect(t.contrast(over(dark.colors.shell, dark.colors.selection), black) <= t.contrast(dark.colors.hover, black) + 0.05);
    const sel = over(dark.colors.background, dark.colors.selection);
    try testing.expect(t.contrast(dark.colors.text, sel) >= 9);
    try testing.expectEqual(dark.colors.selection, dark.colors.selected);
    try testing.expect(t.contrast(.hex(0x000000), dark.colors.accent) >= 8);
}

test "Codegraff Dark keeps neutral surfaces distinct and small labels readable" {
    const k = theme.builtin(true);
    try testing.expectEqual(Color.hex(0x212226), k.card);
    try testing.expectEqual(Color.hex(0x292b30), k.input_tint);
    try testing.expectEqual(Color.hex(0x2c2e33), k.overlay);
    try testing.expectEqual(hex("#b3c3ee24").?, k.selection);
    try testing.expectEqual(hex("#d1daf126").?, k.accent_wash);
    const layers = [_]Color{ k.shell, k.background, k.card, k.raised, k.overlay };
    for (layers[0 .. layers.len - 1], layers[1..]) |lower, higher| {
        try testing.expect(theme.contrast(lower, .black) < theme.contrast(higher, .black));
    }
    for ([_]Color{ k.card, k.input_tint, k.overlay, k.active, k.composer }) |ground| {
        try testing.expect(theme.contrast(k.faint, ground) >= 4.5);
        try testing.expect(theme.contrast(k.text, ground) >= 9);
    }
}

test "Codegraff Dark's lit sidebar row keeps its time readable on the row's fill" {
    const t = @import("theme.zig");
    const k = (find("codegraff-dark") orelse return error.Missing).colors;
    const sidebar = @import("view_sidebar.zig");
    const selected = over(k.shell, k.selected);
    // Unselected rows are still small text, not decorative marks.
    try testing.expect(t.contrast(sidebar.sublineInk(k, false), k.shell) >= 4.5);
    try testing.expect(t.contrast(sidebar.sublineInk(k, false), k.raised) >= 4.5);
    try testing.expect(t.contrast(sidebar.sublineInk(k, true), selected) >= 4.5);
    try testing.expect(t.contrast(sidebar.sublineInk(k, true), k.hover) >= 4.5);
    try testing.expect(t.contrast(k.text, selected) >= 7);
    try testing.expectEqual(k.subline, sidebar.sublineInk(k, false));
}

test "every bundled theme has a tinted selection wash and Light's text stays readable on it" {
    const t = @import("theme.zig");
    for (all()) |v| {
        try testing.expect(v.colors.selection.a > 0.05);
        try testing.expectEqual(v.colors.selection, v.colors.selected);
    }
    const light = find("codegraff-light") orelse return error.Missing;
    try testing.expect(same(light.colors.syntax.keyword, .hex(0x6e5b42)));
    const light_sel = over(light.colors.background, light.colors.selection);
    try testing.expect(t.contrast(light.colors.text, light_sel) >= 7);
}

test "Light and Codegraff Dark split dusty syntax roles at 4.5:1 on the code surface" {
    const t = @import("theme.zig");
    for ([_][]const u8{ "codegraff-light", "codegraff-dark" }) |id| {
        const v = find(id) orelse return error.Missing;
        const k = v.colors;
        const surface = over(k.background, k.code_bg);
        const syn = k.syntax;
        const roles = [_]Color{ syn.comment, syn.keyword, syn.function, syn.type, syn.string, syn.number };
        const floor: f32 = if (k.dark) 7 else 4.5;
        for (roles) |role| try testing.expect(t.contrast(role, surface) >= floor);
        for (roles, 0..) |a, i| for (roles[i + 1 ..]) |b| try testing.expect(!same(a, b));
        try testing.expect(!same(syn.function, k.accent));
        try testing.expect(!same(syn.keyword, syn.function));
        const add_wash = over(surface, k.diff_add.alpha(if (k.dark) 0.18 else 0.12));
        const del_wash = over(surface, k.diff_del.alpha(if (k.dark) 0.18 else 0.12));
        try testing.expect(t.contrast(k.text, add_wash) >= 4.5);
        try testing.expect(t.contrast(k.text, del_wash) >= 4.5);
    }
    const light = (find("codegraff-light") orelse return error.Missing).colors.syntax;
    try testing.expect(same(light.keyword, .hex(0x6e5b42)));
    try testing.expect(same(light.function, .hex(0x2f5580)));
    try testing.expect(same(light.type, .hex(0x5a4570)));
    try testing.expect(same(light.string, .hex(0x3f6a34)));
    try testing.expect(same(light.number, .hex(0x8a5a16)));
    try testing.expect(same(light.comment, .hex(0x5a5854)));
    const dark = (find("codegraff-dark") orelse return error.Missing).colors.syntax;
    try testing.expect(same(dark.keyword, .hex(0xc1b5f3)));
    try testing.expect(same(dark.function, .hex(0xabc7ee)));
    try testing.expect(same(dark.type, .hex(0xbfd9f4)));
    try testing.expect(same(dark.string, .hex(0x9fd7c8)));
    try testing.expect(same(dark.number, .hex(0xefb992)));
    try testing.expect(same(dark.comment, .hex(0xa8acb6)));
}

test "a custom theme from the library joins the built-ins, its words made readable" {
    // A made-up family: Codegraff Dark's roles, renamed, with grey text on
    // its near-black grounds that wouldn't read.
    const doc = try json.parseFromSlice(json.Value, testing.allocator, @import("themes_json").json, .{});
    defer doc.deinit();
    var v: json.Value = .null;
    for (doc.value.object.get("families").?.array.items) |f| for (f.object.get("variants").?.array.items) |x|
        if (std.mem.eql(u8, x.object.get("id").?.string, "codegraff-dark")) {
            v = x;
        };
    if (v != .object) return error.Missing;
    v.object.getPtr("id").?.* = .{ .string = "custom-dim-dark" };
    v.object.getPtr("name").?.* = .{ .string = "Dim Dark" };
    v.object.getPtr("colors").?.object.getPtr("text").?.* = .{ .string = "#3a3a3a" };
    const variant = try std.json.Stringify.valueAlloc(testing.allocator, v, .{});
    defer testing.allocator.free(variant);
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try aw.writer.print("{{\"entries\":[{{\"id\":\"custom-dim\",\"family\":{{\"id\":\"custom-dim\",\"name\":\"Dim\",\"variants\":[{s}]}}}}]}}", .{variant});
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "theme-library.json", .data = aw.written() });
    const dir = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer testing.allocator.free(dir);
    defer loadLibrary(testing.io, "/nonexistent");

    loadLibrary(testing.io, dir);
    const dim = find("custom-dim-dark") orelse return error.Missing;
    try testing.expectEqualStrings("Dim Dark", dim.name);
    try testing.expect(dim.dark);
    // After every built-in.
    try testing.expectEqualStrings("custom-dim-dark", all()[all().len - 1].id);
    // Its #3a3a3a text was lifted to read at 4.5:1 on its grounds.
    const mc = @import("model_color.zig");
    const text8: mc.Rgba = .{ .r = @intFromFloat(@round(dim.colors.text.r * 255)), .g = @intFromFloat(@round(dim.colors.text.g * 255)), .b = @intFromFloat(@round(dim.colors.text.b * 255)) };
    try testing.expect(text8.contrast(mc.Rgba.parse("#000000").?) >= 4.5);
    // A library gone, only the built-ins.
    loadLibrary(testing.io, "/nonexistent");
    try testing.expect(find("custom-dim-dark") == null);
}

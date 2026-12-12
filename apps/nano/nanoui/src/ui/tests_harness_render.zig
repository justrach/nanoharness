//! Harness's package-only offscreen regression gate.
const std = @import("std");
const ui = @import("ui.zig");
const text = @import("text.zig");
const gpu = @import("gpu.zig");
const testing = std.testing;

const Scene = struct {
    mode: enum { plain, grouped, glass } = .plain,

    fn view(s: *Scene, c: *ui.Context) void {
        const panel = ui.div(c).size(142, 68).bg(.hex(0x243678)).rounded(8).px(6).py(5);
        defer panel.end();
        if (s.mode == .grouped) {
            c.node(panel.index).style.group = true;
            c.node(panel.index).style.opacity = 0.6;
        }
        ui.text(c, "Nano 42", .{ .size = 16, .color = .white });
        ui.div(c).size(112, 23).rounded(6).bg(.hex(0x33cc88)).end();
        if (s.mode == .glass) {
            ui.div(c).absolute().offset(21, 12).size(84, 42).rounded(12).glass(.{}).end();
        }
    }
};

test "harness render selects Metal 4 for plain frames, falls back for glass and matches original pixels" {
    if (comptime text.portable) return error.SkipZigTest;
    var scene: Scene = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&scene, Scene.view), .{ .width = 154, .height = 83, .scale = 1 });
    defer t.deinit();
    if (comptime !@hasField(@TypeOf(t.renderer.*), "modern")) return error.MissingMetal4Renderer;
    const objc = @import("../objc.zig");
    const device = t.renderer.device;
    const capable = objc.msg(bool, device, "respondsToSelector:", .{objc.sel("newMTL4CommandQueue")}) and
        objc.msg(bool, device, "supportsFamily:", .{@as(usize, 5002)});
    const disabled = if (std.c.getenv("NANOUI_METAL4")) |v| std.mem.eql(u8, std.mem.span(v), "0") else false;
    const enabled = capable and !disabled;
    try testing.expectEqual(enabled, t.renderer.modern != null);
    t.theme.background = .transparent;
    // Draw the same three inputs on the original queue first. No frame is
    // outstanding when the optional queue moves. Restore it before deinit.
    const modes = [_]@FieldType(Scene, "mode"){ .plain, .grouped, .glass };
    var pixels: [modes.len]gpu.Pixels = undefined;
    var count: usize = 0;
    defer for (pixels[0..count]) |p| p.deinit(testing.allocator);
    {
        t.renderer.waitIdle();
        const modern = t.renderer.modern;
        t.renderer.modern = null;
        defer t.renderer.modern = modern;
        for (modes, &pixels) |mode, *p| {
            scene.mode = mode;
            t.frame();
            p.* = try t.render(testing.allocator);
            count += 1;
        }
    }
    try testing.expect(!std.mem.eql(u8, pixels[0].bytes, pixels[1].bytes));
    try testing.expect(!std.mem.eql(u8, pixels[0].bytes, pixels[2].bytes));
    // Wrap the ring before falling back. Exercise both transitions without
    // manually waiting or restoring the queue between frames.
    for ([_]usize{ 0, 0, 0, 0, 2, 0, 1, 0 }) |i| {
        scene.mode = modes[i];
        t.frame();
        const frame = try t.render(testing.allocator);
        defer frame.deinit(testing.allocator);
        if (enabled and scene.mode != .grouped) {
            try testing.expectEqual(scene.mode == .plain, t.renderer.modern.?.active);
        }
        if (enabled and scene.mode == .glass) {
            // A fallback can last for the rest of the window's lifetime.
            for (&t.renderer.modern.?.slots) |*slot| {
                for (slot.inputs) |input| try testing.expect(input == null);
            }
        }
        try testing.expectEqualSlices(u8, pixels[i].bytes, frame.bytes);
    }
}

test "harness render text layout keys distinguish shaping inputs, text and seed" {
    const key = text.TextSystem.key;
    const phrase = "fi 中";
    const base = key(phrase, .{}, 13);
    try testing.expectEqual(base, key(phrase, .{ .color = .white }, 13));
    try testing.expect(base != key(phrase, .{}, 14));
    try testing.expect(base != key("fi 日", .{}, 13));
    const styles = [_]ui.TextStyle{
        .{ .size = 13.5 },             .{ .weight = .black },  .{ .mono = true },     .{ .italic = true },
        .{ .system_font = true },      .{ .tabular = true },   .{ .tracking = 1.25 }, .{ .mono_scale = 1 },
        .{ .family = "ui-monospace" }, .{ .css_weight = 550 }, .{ .stretch = 85 },
    };
    for (styles, 0..) |style, i| {
        const k = key(phrase, style, 13);
        try testing.expect(k != base);
        for (styles[0..i]) |other| try testing.expect(k != key(phrase, other, 13));
    }
    if (!text.portable) {
        for ([_]ui.TextStyle{ .{ .rounded = true }, .{ .serif = true }, .{ .ligatures = false } }) |style| {
            try testing.expect(key(phrase, style, 13) != base);
        }
    }
}

const GradientScene = struct {
    extra: bool = false,
    const stops = [_]ui.GradientStop{
        .{ .at = 0, .color = .hex(0xff1000) },
        .{ .at = 0.45, .color = .hex(0x21ed43) },
        .{ .at = 1, .color = .hex(0x8050ff) },
    };

    fn view(s: *GradientScene, c: *ui.Context) void {
        const root = ui.div(c).sizeFull().bg(.black);
        defer root.end();
        ui.div(c).absolute().offset(4, 4).size(40, 64).bg(.white).gradientStops(&stops, null).end();
        const row = ui.div(c).absolute().offset(53, 5).size(95, 26);
        ui.text(c, "🌈", .{ .size = 20 });
        row.end();
        if (s.extra) ui.div(c).absolute().offset(54, 40).size(20, 10).bg(.white).end();
    }
};

test "harness render updates gradient address when a ring slot sees a new instance count" {
    if (comptime text.portable) return error.SkipZigTest;
    const gpa = testing.allocator;
    var scene: GradientScene = .{};
    var t: ui.Tester = undefined;
    try t.init(gpa, .init(&scene, GradientScene.view), .{ .width = 152, .height = 74, .scale = 1 });
    defer t.deinit();
    if (comptime !@hasField(@TypeOf(t.renderer.*), "modern")) return error.MissingMetal4Renderer;
    if (t.renderer.modern == null) return error.SkipZigTest;

    // Draw both layouts on the reference path. Neither changes the
    // atlases or the buffer capacity. Only the gradient offset moves.
    const reference = blk: {
        t.renderer.waitIdle();
        const modern = t.renderer.modern;
        t.renderer.modern = null;
        defer t.renderer.modern = modern;
        const count = t.instances.items.len;
        const short = try t.render(gpa);
        errdefer short.deinit(gpa);
        scene.extra = true;
        t.frame();
        try testing.expectEqual(count + 1, t.instances.items.len);
        try testing.expect(t.ctx.gradients.items.len > 0);
        break :blk [2]gpu.Pixels{ short, try t.render(gpa) };
    };
    defer for (reference) |pixels| pixels.deinit(gpa);

    const ring = t.renderer.modern.?.slots.len;
    for (0..ring * 2) |frame_index| {
        scene.extra = frame_index >= ring;
        t.frame();
        const pixels = try t.render(gpa);
        defer pixels.deinit(gpa);
        try testing.expect(t.renderer.modern.?.active);
        try testing.expectEqualSlices(u8, reference[@intFromBool(scene.extra)].bytes, pixels.bytes);
    }
}

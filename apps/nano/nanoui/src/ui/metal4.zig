//! Metal 4 for ordinary single-pass frames. The shader, pipeline, instance
//! ring and layer are shared with the original Metal renderer. Each slot
//! gets its own command memory, reusable once that slot's feedback arrives.
const std = @import("std");
const objc = @import("../objc.zig");
const cf = @import("cf.zig");
const gpu = @import("gpu.zig");
const types = @import("types.zig");
const Object = objc.Object;
const msg = objc.msg;
const ResourceID = extern struct { value: u64 };
const metal = @import("metal.zig");
const frames_in_flight = metal.frames_in_flight;

const Timing = metal.Renderer.Timing;

pub fn supported(device: Object) bool {
    return msg(bool, device, "respondsToSelector:", .{objc.sel("newMTL4CommandQueue")}) and
        msg(bool, device, "supportsFamily:", .{@as(usize, 5002)}); // MTLGPUFamilyMetal4
}

fn singlePass(instances: []const gpu.Instance) bool {
    for (instances) |*i| {
        const k = i.kind;
        if (k == gpu.Kind.glass or k == gpu.Kind.texture or k == gpu.Kind.hole or
            k == gpu.Kind.layer_begin or k == gpu.Kind.layer_end or k == gpu.Kind.layer_composite) return false;
    }
    return true;
}

const Slot = struct {
    allocator: Object,
    residency: Object,
    table: Object,
    done: objc.dispatch_semaphore_t,
    pending: bool = false,
    failed: bool = false,
    gpu_ms: f64 = 0,
    // Metal 4 command buffers don't retain their inputs. Keep the actual
    // objects, including an atlas that may be replaced on the next frame.
    inputs: [3]?Object = @splat(null),

    fn init(device: Object, desc: Object, args: Object) !Slot {
        const allocator = msg(?Object, device, "newCommandAllocator", .{}) orelse return error.NoAllocator;
        errdefer objc.release(allocator);
        const table = msg(?Object, device, "newArgumentTableWithDescriptor:error:", .{ args, @as(?*Object, null) }) orelse return error.NoTable;
        errdefer objc.release(table);
        const set = msg(?Object, device, "newResidencySetWithDescriptor:error:", .{ desc, @as(?*Object, null) }) orelse return error.NoResidency;
        return .{ .allocator = allocator, .residency = set, .table = table, .done = objc.dispatch_semaphore_create(0) };
    }

    // The legacy path can replace atlases or grow buffers without ever
    // returning here. Retain cached inputs only while this queue is active.
    fn drain(s: *Slot) void {
        s.wait();
        if (s.inputs[0] == null) return;
        msg(void, s.residency, "removeAllAllocations", .{});
        msg(void, s.residency, "commit", .{});
        for (s.inputs) |input| if (input) |o| objc.release(o);
        s.inputs = @splat(null);
    }

    fn deinit(s: *Slot) void {
        s.drain();
        objc.release(s.table);
        objc.release(s.residency);
        objc.release(s.allocator);
        objc.dispatch_release(s.done);
    }

    fn feedback(s: *Slot, result: Object) void {
        s.failed = msg(?Object, result, "error", .{}) != null;
        s.gpu_ms = (msg(f64, result, "GPUEndTime", .{}) - msg(f64, result, "GPUStartTime", .{})) * 1000;
        _ = objc.dispatch_semaphore_signal(s.done);
    }

    pub fn wait(s: *Slot) void {
        if (!s.pending) return;
        _ = objc.dispatch_semaphore_wait(s.done, objc.DISPATCH_TIME_FOREVER);
        s.pending = false;
    }

    fn bind(s: *Slot, buffer: Object, atlas: Object, images: ?Object, grad_offset: usize) void {
        // Gradient stops follow the instances and can move on every frame.
        const address = msg(u64, buffer, "gpuAddress", .{});
        msg(void, s.table, "setAddress:atIndex:", .{ address + grad_offset, @as(usize, 3) });
        const inputs = [3]?Object{ buffer, atlas, images };
        if (std.mem.eql(?Object, &s.inputs, &inputs)) return;
        msg(void, s.residency, "removeAllAllocations", .{});
        for (inputs) |input| if (input) |o| {
            msg(void, s.residency, "addAllocation:", .{objc.retain(o)});
        };
        msg(void, s.residency, "commit", .{});
        for (s.inputs) |input| if (input) |o| objc.release(o);
        s.inputs = inputs;
        msg(void, s.table, "setAddress:atIndex:", .{ address, @as(usize, 0) });
        msg(void, s.table, "setAddress:atIndex:", .{ address + viewportOffset(buffer), @as(usize, 1) });
        msg(void, s.table, "setAddress:atIndex:", .{ address + viewportOffset(buffer) + 8, @as(usize, 2) });
        const glyphs = msg(ResourceID, atlas, "gpuResourceID", .{});
        msg(void, s.table, "setTexture:atIndex:", .{ glyphs, @as(usize, 0) });
        msg(void, s.table, "setTexture:atIndex:", .{ if (images) |t| msg(ResourceID, t, "gpuResourceID", .{}) else glyphs, @as(usize, 1) });
        msg(void, s.table, "setTexture:atIndex:", .{ glyphs, @as(usize, 2) });
        msg(void, s.table, "setTexture:atIndex:", .{ glyphs, @as(usize, 3) });
    }
};

pub const Queue = struct {
    queue: Object,
    command: Object,
    pass: Object,
    attachment: Object,
    slots: [frames_in_flight]Slot,
    active: bool = false,

    pub fn init(device: Object, layer: Object) ?Queue {
        if (std.c.getenv("NANOUI_METAL4")) |v| if (std.mem.eql(u8, std.mem.span(v), "0")) return null;
        if (!supported(device)) return null;
        return create(device, layer) catch null;
    }

    fn create(device: Object, layer: Object) !Queue {
        const queue = msg(?Object, device, "newMTL4CommandQueue", .{}) orelse return error.NoQueue;
        errdefer objc.release(queue);
        const drawables = msg(?Object, layer, "residencySet", .{}) orelse return error.NoDrawables;
        msg(void, queue, "addResidencySet:", .{drawables});
        const command = msg(?Object, device, "newCommandBuffer", .{}) orelse return error.NoCommand;
        errdefer objc.release(command);
        const args = objc.new("MTL4ArgumentTableDescriptor");
        defer objc.release(args);
        msg(void, args, "setMaxBufferBindCount:", .{@as(usize, 4)});
        msg(void, args, "setMaxTextureBindCount:", .{@as(usize, 4)});
        msg(void, args, "setInitializeBindings:", .{true});
        const desc = objc.new("MTLResidencySetDescriptor");
        defer objc.release(desc);
        var slots: [frames_in_flight]Slot = undefined;
        var n: usize = 0;
        errdefer for (slots[0..n]) |*s| s.deinit();
        while (n < slots.len) : (n += 1) slots[n] = try Slot.init(device, desc, args);
        const pass = objc.new("MTL4RenderPassDescriptor");
        const ca = msg(Object, msg(Object, pass, "colorAttachments", .{}), "objectAtIndexedSubscript:", .{@as(usize, 0)});
        msg(void, ca, "setLoadAction:", .{@as(usize, 2)});
        msg(void, ca, "setStoreAction:", .{@as(usize, 1)});
        return .{ .queue = queue, .command = command, .pass = pass, .attachment = ca, .slots = slots };
    }

    pub fn drain(q: *Queue) void {
        for (&q.slots) |*s| s.drain();
        q.active = false;
    }

    pub fn deinit(q: *Queue) void {
        q.drain();
        objc.release(q.pass);
        objc.release(q.command);
        objc.release(q.queue);
        for (&q.slots) |*s| s.deinit();
    }

    /// Wait before the caller overwrites the slot's instance buffer.
    pub fn ready(q: *Queue, index: usize) bool {
        const s = &q.slots[index];
        s.wait();
        return !s.failed;
    }

    /// A drawable presents asynchronously. Offscreen callers wait for
    /// completion so they can read back pixels or get the GPU timestamps.
    fn draw(q: *Queue, renderer: *metal.Renderer, index: usize, drawable: ?Object, target: Object, buffer: Object, count: usize, atlas: Object, clear: types.Color, start: f64) ?Timing {
        const slot = &q.slots[index];
        slot.bind(buffer, atlas, renderer.images_texture, renderer.grad_offset);
        // The layer keeps drawable textures resident. Offscreen targets
        // belong to the caller and leave the set before the call returns.
        if (drawable == null) {
            msg(void, slot.residency, "addAllocation:", .{target});
            msg(void, slot.residency, "commit", .{});
        }
        defer if (drawable == null) {
            msg(void, slot.residency, "removeAllocation:", .{target});
            msg(void, slot.residency, "commit", .{});
        };
        msg(void, slot.allocator, "reset", .{});
        const cmd = q.command;
        msg(void, cmd, "beginCommandBufferWithAllocator:", .{slot.allocator});
        msg(void, cmd, "useResidencySet:", .{slot.residency});
        const ca = q.attachment;
        msg(void, ca, "setTexture:", .{target});
        defer msg(void, ca, "setTexture:", .{@as(?Object, null)});
        const Clear = extern struct { r: f64, g: f64, b: f64, a: f64 };
        msg(void, ca, "setClearColor:", .{Clear{ .r = clear.r, .g = clear.g, .b = clear.b, .a = clear.a }});
        const enc = msg(?Object, cmd, "renderCommandEncoderWithDescriptor:", .{q.pass}) orelse {
            msg(void, cmd, "endCommandBuffer", .{});
            return null;
        };
        msg(void, enc, "setRenderPipelineState:", .{renderer.pipeline});
        msg(void, enc, "setArgumentTable:atStages:", .{ slot.table, @as(usize, 3) }); // vertex and fragment
        if (count != 0) msg(void, enc, "drawPrimitives:vertexStart:vertexCount:instanceCount:", .{ @as(usize, 4), @as(usize, 0), @as(usize, 4), count });
        msg(void, enc, "endEncoding", .{});
        msg(void, cmd, "endCommandBuffer", .{});

        // Feedback handlers are consumed on commit, even when the
        // same command allocator and argument table can be reused.
        const options = objc.new("MTL4CommitOptions");
        defer objc.release(options);
        var done = objc.Block(Slot, &.{Object}).init(slot, Slot.feedback);
        msg(void, options, "addFeedbackHandler:", .{@as(*anyopaque, @ptrCast(&done))});
        slot.pending = true;
        if (drawable) |d| msg(void, q.queue, "waitForDrawable:", .{d});
        msg(void, q.queue, "commit:count:options:", .{ &cmd, @as(usize, 1), options });
        if (drawable) |d| {
            msg(void, q.queue, "signalDrawable:", .{d});
            msg(void, d, "present", .{});
            return .{ .encode_ms = (cf.CACurrentMediaTime() - start) * 1000, .gpu_ms = 0 };
        }
        const encoded = cf.CACurrentMediaTime();
        slot.wait();
        if (slot.failed) return null;
        return .{ .encode_ms = (encoded - start) * 1000, .gpu_ms = slot.gpu_ms };
    }
};

/// Keep the viewport at a fixed offset even when the instance count
/// changes, so viewport and time bindings survive until the buffer grows.
pub fn viewportOffset(buffer: Object) usize {
    return std.mem.alignBackward(usize, msg(usize, buffer, "length", .{}) - 12, 256);
}

// A caller of encodeInto can hold the ring until after a screenshot.
// Never wait here for the caller to commit its own command buffers.
fn ringFree(r: *metal.Renderer) bool {
    var held: usize = 0;
    defer {
        for (0..held) |_| _ = objc.dispatch_semaphore_signal(r.in_flight);
    }
    while (held < frames_in_flight) : (held += 1) {
        if (objc.dispatch_semaphore_wait(r.in_flight, 0) != 0) return false;
    }
    return true;
}

/// The queues share a ring of instance buffers. Drain only when changing
/// queues, before taking any semaphore permit or rewriting a ring slot.
pub fn submit(r: *metal.Renderer, drawable: ?Object, target: Object, instances: []const gpu.Instance, atlas: Object, size: types.Size, clear: types.Color, logging: bool) ?Timing {
    const q = if (r.modern) |*queue| queue else return null;
    const start = cf.CACurrentMediaTime();
    // An EDR transition can leave one last drawable of the old format.
    // Route by the actual texture, as encodeIn does.
    if (logging or r.live_resize or r.in_transaction or r.before_encode != null or
        msg(objc.NSUInteger, target, "pixelFormat", .{}) != metal.pixel_format or
        r.textures.len != 0 or instances.len == 0 or !singlePass(instances))
    {
        if (q.active) q.drain();
        return null;
    }
    if (!q.active) {
        if (drawable != null) {
            r.waitIdle();
        } else if (!ringFree(r)) return null;
        for (&r.held) |*held| r.frame_textures.release(held);
        q.active = true;
    }
    const i = r.next_buffer;
    if (q.ready(i)) {
        const cover = gpu.lastCover(instances, size);
        const frame_clear: types.Color = if (cover) |k| .{ .r = instances[k].color[0], .g = instances[k].color[1], .b = instances[k].color[2], .a = 1 } else clear;
        const visible = if (cover) |k| instances[k + 1 ..] else instances;
        const buffer = r.upload(visible, size).?;
        if (q.draw(r, i, drawable, target, buffer, visible.len, atlas, frame_clear, start)) |timing| return timing;
    }
    q.deinit();
    r.modern = null;
    std.log.warn("nanoui: Metal 4 submission failed, switching to Metal", .{});
    return null;
}

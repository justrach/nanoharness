//! Compose editable side-chat drafts. The caller owns the resulting bytes.
const Allocator = @import("std").mem.Allocator;

pub fn seed(_: Allocator, _: []const u8) ![]u8 {
    return error.Unimplemented;
}

pub fn appendAnswer(_: Allocator, _: []const u8, _: []const u8) ![]u8 {
    return error.Unimplemented;
}

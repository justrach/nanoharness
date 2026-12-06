//! User-facing product name for the shipped desktop app.
//!
//! Internal identifiers stay `harness`: bundle id `harness.codegraff.app`,
//! data dir `~/.harness` / `%LOCALAPPDATA%\Harness`, CLI `harness`, URL scheme
//! `harness`, preference keys, and the `Harness.app` bundle folder the updater
//! still stages and replaces.
const std = @import("std");

pub const product = "CodeGraff";
pub const company = "Standard Harness";
pub const company_mark = "by Standard Harness";
pub const copyright = "by Standard Harness\n© 2026 Standard Harness Pte. Ltd.";
/// Folder name the engine still uses under LOCALAPPDATA (Windows).
pub const data_dir_windows = "Harness";
/// The .app bundle folder the updater still stages and replaces.
pub const bundle_folder = "Harness.app";

test "shipped display name is CodeGraff, not Harness" {
    try std.testing.expectEqualStrings("CodeGraff", product);
    try std.testing.expectEqualStrings("by Standard Harness", company_mark);
    try std.testing.expect(std.mem.indexOf(u8, product, "Harness") == null);
    try std.testing.expectEqualStrings("Harness", data_dir_windows);
    try std.testing.expectEqualStrings("Harness.app", bundle_folder);
}

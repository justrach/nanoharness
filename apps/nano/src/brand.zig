//! User-facing product name for the shipped desktop app.
//!
//! Internal identifiers stay `harness`: bundle id `harness.codegraff.app`,
//! data dir `~/.harness` / `%LOCALAPPDATA%\Harness`, CLI `harness`, URL scheme
//! `harness`, and preference keys. The installed bundle folder is
//! `CodeGraff.app`; the updater tarball still holds `Harness.app`, the only
//! name shipped updaters stage, and the app renames an installed
//! `Harness.app` on first launch (bundle_rename.zig).
const std = @import("std");

pub const product = "CodeGraff";
pub const company = "Standard Harness";
pub const company_mark = "by Standard Harness";
pub const copyright = "by Standard Harness\n© 2026 Standard Harness Pte. Ltd.";
/// Folder name the engine still uses under LOCALAPPDATA (Windows).
pub const data_dir_windows = "Harness";
/// The installed .app bundle folder.
pub const bundle_folder = "CodeGraff.app";
/// The bundle folder before the rename, and the one inside the updater
/// tarball: every shipped updater (0.2.262 on) stages only this name.
pub const legacy_bundle_folder = "Harness.app";
/// Bundle folders this app may be installed as, preferred first.
pub const bundle_folders = [_][]const u8{ bundle_folder, legacy_bundle_folder };

test "shipped display name is CodeGraff, not Harness" {
    try std.testing.expectEqualStrings("CodeGraff", product);
    try std.testing.expectEqualStrings("by Standard Harness", company_mark);
    try std.testing.expect(std.mem.indexOf(u8, product, "Harness") == null);
    try std.testing.expectEqualStrings("Harness", data_dir_windows);
    try std.testing.expectEqualStrings("CodeGraff.app", bundle_folder);
    try std.testing.expectEqualStrings("Harness.app", legacy_bundle_folder);
    try std.testing.expectEqualStrings("CodeGraff.app", bundle_folders[0]);
}

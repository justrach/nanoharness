//! Build output in the worktrees the engine creates for chats.
//!
//! Chat worktrees are kept for good reasons (an unarchived chat, uncommitted
//! work), but their build output is regenerable and is most of their size.
//! The engine reclaims it from idle worktrees (`harness_engine::worktree_caches`)
//! and gives new worktrees of a Zig project one shared local cache per
//! repository. graff applies the same rules to the worktrees it creates.
//!
//! Rules:
//! - Build output is a directory whose name is in [`BUILD_OUTPUT_DIRS`], that
//!   git ignores in that worktree and that holds no tracked file. Symlinks are
//!   never followed and never count as build output.
//! - A worktree is idle when no agent run, terminal or preview server of this
//!   device is in it, and nothing outside its build output and `.git` changed
//!   for [`DEFAULT_IDLE_DAYS`] days (its git index, HEAD and HEAD log count as
//!   changes too). Anything that can't be checked keeps the worktree.
//! - Only worktrees directly under the engine's worktrees root
//!   (`<root>/<repo>/<name>`) are considered.

use serde::{Deserialize, Serialize};

/// Directory names that count as build output when git ignores them.
pub const BUILD_OUTPUT_DIRS: &[&str] =
    &["target", ".zig-cache", "zig-out", "node_modules", ".next"];

/// Days a worktree must be idle before its build output is removed.
pub const DEFAULT_IDLE_DAYS: u32 = 3;

/// `SweepWorktreeCaches` params.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct SweepWorktreeCachesParams {
    /// Report what would be removed, remove nothing.
    pub dry_run: bool,
}

/// One worktree's result.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorktreeCacheResult {
    pub path: String,
    /// Build-output directories removed (or, in a dry run, that would be),
    /// relative to the worktree, with `/` between parts on every platform.
    pub removed: Vec<String>,
    /// Bytes those directories held.
    pub reclaimed_bytes: u64,
    /// Why the worktree was left alone, when it was (`live`, `recent`,
    /// `unverified`, `not-a-worktree`, `nothing-to-remove`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kept: Option<String>,
}

/// One shared Zig cache's result.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SharedCacheResult {
    pub path: String,
    pub reclaimed_bytes: u64,
    /// Why the cache was left alone, when it was (`in-use`: a worktree
    /// linking to it isn't idle; `recent`, `unverified`, `nothing-to-remove`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kept: Option<String>,
}

/// `SweepWorktreeCaches` reply.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorktreeCacheSweep {
    pub dry_run: bool,
    pub idle_days: u32,
    pub worktrees: Vec<WorktreeCacheResult>,
    #[serde(default)]
    pub shared_caches: Vec<SharedCacheResult>,
    /// Total over worktrees and shared caches.
    pub reclaimed_bytes: u64,
}

// Defaults for the pinned zio version when compiled directly by Bazel.
pub const backend: ?[]const u8 = null;
pub const scheduling: []const u8 = "work_stealing";
pub const resolve_beneath_mode: []const u8 = "strict";
pub const no_hacks = false;
pub const scheduler_metrics = true;
pub const debug_cancel = false;

const std = @import("std");

pub fn build(b: *std.Build) void {
    _ = b.standardTargetOptions(.{});
    _ = b.standardOptimizeOption(.{});
    const options = b.addOptions();
    options.addOption(bool, "io_uring", b.option(bool, "io_uring", "Use io_uring on Linux") orelse true);
    const mod = b.addModule("xev", .{ .root_source_file = b.path("src/main.zig") });
    mod.addOptions("xev_options", options);
}

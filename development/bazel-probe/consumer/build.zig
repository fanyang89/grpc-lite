const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("cares_probe", .{
        .target = target,
        .optimize = optimize,
        .mbedtls = b.option(bool, "mbedtls", "Enable mbedTLS") orelse false,
    });
    const root = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
    });
    root.addImport("cares_probe", dep.module("cares_probe"));
    b.installArtifact(b.addExecutable(.{ .name = "consumer", .root_module = root }));
}

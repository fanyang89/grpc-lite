const std = @import("std");
const probe = @import("cares_probe");

pub fn main() void {
    std.debug.print("CARES_THREADS={s}\n", .{if (probe.threadsEnabled()) "ON" else "OFF"});
    std.debug.print("MBEDTLS_VERSION={x}\n", .{probe.tlsVersion()});
}

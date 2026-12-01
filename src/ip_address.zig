const std = @import("std");
const c = @import("cares_c.zig").api;

/// Numeric literals only. c-ares' portable inet_pton needs no resolver runtime.
pub fn parse(host: []const u8, port: u16) !std.Io.net.IpAddress {
    if (std.mem.indexOfScalar(u8, host, ':') == null)
        return std.Io.net.IpAddress.parseIp4(host, port);
    var buffer: [46]u8 = undefined;
    if (host.len >= buffer.len or std.mem.indexOfScalar(u8, host, 0) != null)
        return error.InvalidAddress;
    @memcpy(buffer[0..host.len], host);
    buffer[host.len] = 0;
    var bytes: [16]u8 = undefined;
    if (c.ares_inet_pton(c.AF_INET6, &buffer, &bytes) != 1) return error.InvalidAddress;
    return .{ .ip6 = .{ .bytes = bytes, .port = port } };
}

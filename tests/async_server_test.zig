const std = @import("std");
const grpc = @import("grpc_lite");
const rpc = @import("grpc_lite_async");
const zio = @import("zio");
const allocator = std.testing.allocator;
const method = "/test.Task/Call";

fn targetFor(server: *rpc.Server, buffer: []u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "127.0.0.1:{d}", .{try server.port()});
}

const Unary = struct {
    entered: std.Io.Event = .unset,
    release: std.Io.Event = .unset,

    fn invoke(self: *Unary, alloc: std.mem.Allocator, io: std.Io, ctx: *grpc.ServerContext, request: []const u8) !grpc.UnaryResponse {
        if (std.mem.eql(u8, request, "held")) {
            self.entered.set(io);
            try self.release.wait(io);
        }
        if (std.mem.eql(u8, request, "reject")) return grpc.UnaryResponse.fail(alloc, .init(.invalid_argument, "rejected ☃"));
        if (ctx.request_metadata.getFirst("x-request")) |value| try ctx.addInitialMetadata("x-request", value);
        try ctx.addTrailingMetadata("trace-bin", "\x00\xff");
        ctx.setResponseCompression(.gzip);
        try io.sleep(.fromMilliseconds(1), .awake);
        return grpc.UnaryResponse.ok(alloc, request);
    }
};

fn unaryRequest(client: *rpc.Client, request: []const u8) !void {
    var result = try client.callUnary(allocator, method, request, .{});
    defer result.deinit();
    try std.testing.expect(result.status.isOk());
    try std.testing.expectEqualStrings(request, result.payload);
}

test "unary task handlers suspend independently on one executor and multiple reactors" {
    const runtime = try zio.Runtime.init(allocator, .{ .executors = .exact(1) });
    defer runtime.deinit();
    const io = runtime.io();
    var handler: Unary = .{};
    var server = try rpc.Server.init(allocator, io, .{ .transport = .{ .reactor_count = 2 } });
    defer server.deinit();
    try server.registerUnary(method, rpc.UnaryHandler.bind(Unary, &handler, Unary.invoke));
    try server.start();
    var buffer: [32]u8 = undefined;
    var client = try rpc.Client.init(allocator, io, try targetFor(&server, &buffer), .{});
    defer client.deinit();
    var held = try io.concurrent(unaryRequest, .{ &client, "held" });
    defer held.cancel(io) catch {};
    try handler.entered.wait(io);
    var result = try client.callUnary(allocator, method, "independent", .{ .metadata = &.{.{ .key = "x-request", .value = "copied" }} });
    defer result.deinit();
    try std.testing.expect(result.status.isOk());
    try std.testing.expectEqualStrings("independent", result.payload);
    try std.testing.expectEqualStrings("copied", result.initial_metadata.getFirst("x-request").?);
    try std.testing.expectEqualStrings("\x00\xff", result.trailing_metadata.getFirst("trace-bin").?);
    var rejected = try client.callUnary(allocator, method, "reject", .{});
    defer rejected.deinit();
    try std.testing.expectEqual(grpc.StatusCode.invalid_argument, rejected.status.code);
    try std.testing.expectEqualStrings("rejected ☃", rejected.status.message);
    server.shutdownGracefully(std.time.ns_per_s);
    var waiter = try io.concurrent(rpc.Server.wait, .{&server});
    defer waiter.cancel(io);
    // Waiting for transport drain must suspend, leaving this executor able to
    // release a handler whose response is needed to finish that drain.
    try io.sleep(.fromMilliseconds(5), .awake);
    handler.release.set(io);
    try held.await(io);
    waiter.await(io);
    try std.testing.expectEqual(@as(usize, 0), server.activeCalls());
}

const Duplex = struct {
    const payload: [512]u8 = @splat('x');

    fn write(call: *rpc.ServerCall) !void {
        try call.sendInitialMetadata(&.{.{ .key = "x-handler", .value = "task" }}, .gzip);
        for (0..100) |_| try call.send(&payload, .{});
    }

    fn invoke(_: ?*anyopaque, call: *rpc.ServerCall) !void {
        const io = call.io();
        var writer = try io.concurrent(write, .{call});
        defer writer.cancel(io) catch {};
        var count: usize = 0;
        while (try call.receive(allocator)) |value| {
            var message = value;
            defer message.deinit();
            try std.testing.expectEqualStrings(&payload, message.payload);
            count += 1;
        }
        try std.testing.expectEqual(@as(usize, 100), count);
        try writer.await(io);
        try call.finish(.init(.ok, "done ☃"), &.{.{ .key = "trace-bin", .value = "\x00\xff" }});
    }

    fn clientWrite(stream: *rpc.Stream) !void {
        for (0..100) |_| try stream.send(&payload, .{});
        try stream.closeSend();
    }
};

test "duplex server reader and writer tasks progress through bounded flow control" {
    for ([_]u8{ 1, 2 }) |executors| {
        const runtime = try zio.Runtime.init(allocator, .{ .executors = .exact(executors) });
        defer runtime.deinit();
        const io = runtime.io();
        var warmup_handler: Unary = .{};
        var server = try rpc.Server.init(allocator, io, .{ .transport = .{
            .initial_stream_window_size = 1024,
            .stream_limits = .{ .max_message_size = 512, .max_inbound_buffer_size = 4096, .max_outbound_buffer_size = 1024 },
        } });
        defer server.deinit();
        try server.registerUnary("/test.Task/Ready", rpc.UnaryHandler.bind(Unary, &warmup_handler, Unary.invoke));
        try server.registerStream(method, .{ .invoke_fn = Duplex.invoke });
        try server.start();
        var buffer: [32]u8 = undefined;
        var client = try rpc.Client.init(allocator, io, try targetFor(&server, &buffer), .{ .initial_stream_window_size = 1024 });
        defer client.deinit();
        // Exchange SETTINGS before testing the negotiated 1 KiB window. Before
        // that exchange, HTTP/2 permits a 65,535-byte initial burst, which can
        // exceed this test's intentionally small 4 KiB inbound buffer.
        {
            var ready = try client.callUnary(allocator, "/test.Task/Ready", "ready", .{ .timeout_ns = std.time.ns_per_s * 5 });
            defer ready.deinit();
            try std.testing.expectEqual(grpc.StatusCode.ok, ready.status.code);
        }
        var stream = try client.openStream(allocator, method, .{
            .limits = .{ .max_message_size = 512, .max_inbound_buffer_size = 4096, .max_outbound_buffer_size = 1024 },
        });
        defer stream.deinit();
        var writer = try io.concurrent(Duplex.clientWrite, .{&stream});
        defer writer.cancel(io) catch {};
        var count: usize = 0;
        while (stream.receive(allocator) catch |err| {
            if (err != error.RpcFailed) return err;
            var failure = try stream.finish(allocator);
            defer failure.deinit();
            std.debug.print("duplex receive failed with {d} executors after {d} messages: {s}, status={s}: {s}\n", .{
                executors, count, @errorName(err), @tagName(failure.status.code), failure.status.message,
            });
            return err;
        }) |value| {
            var message = value;
            defer message.deinit();
            try std.testing.expectEqualStrings(&Duplex.payload, message.payload);
            count += 1;
        }
        try writer.await(io);
        try std.testing.expectEqual(@as(usize, 100), count);
        var result = try stream.finish(allocator);
        defer result.deinit();
        try std.testing.expect(result.status.isOk());
        try std.testing.expectEqualStrings("task", result.initial_metadata.getFirst("x-handler").?);
        try std.testing.expectEqualStrings("\x00\xff", result.trailing_metadata.getFirst("trace-bin").?);
    }
}

const Suspended = struct {
    entered: std.Io.Event = .unset,
    unwound: std.Io.Event = .unset,
    cancelled: bool = false,
    deadline_seen: bool = false,

    fn invoke(self: *Suspended, call: *rpc.ServerCall) !void {
        const io = call.io();
        defer self.unwound.set(io);
        self.deadline_seen = call.context().hasDeadline();
        self.entered.set(io);
        io.sleep(.fromSeconds(60), .awake) catch |err| {
            self.cancelled = err == error.Canceled;
            return err;
        };
        return error.ExpectedCancellation;
    }
};

test "peer cancellation deadline and shutdown interrupt unrelated handler Io waits" {
    const Mode = enum { cancel, deadline, shutdown };
    for ([_]Mode{ .cancel, .deadline, .shutdown }) |mode| {
        const runtime = try zio.Runtime.init(allocator, .{});
        defer runtime.deinit();
        const io = runtime.io();
        var handler: Suspended = .{};
        var server = try rpc.Server.init(allocator, io, .{});
        defer server.deinit();
        try server.registerStream(method, rpc.ServerHandler.bind(Suspended, &handler, Suspended.invoke));
        try server.start();
        var buffer: [32]u8 = undefined;
        var client = try rpc.Client.init(allocator, io, try targetFor(&server, &buffer), .{});
        defer client.deinit();
        var stream = try client.openStream(allocator, method, .{ .timeout_ns = if (mode == .deadline) 100 * std.time.ns_per_ms else null });
        defer stream.deinit();
        try handler.entered.wait(io);
        switch (mode) {
            .cancel => stream.cancel(),
            .deadline => {},
            .shutdown => server.shutdown(),
        }
        var result = try stream.finish(allocator);
        defer result.deinit();
        try std.testing.expect(!result.status.isOk());
        if (mode == .deadline) try std.testing.expectEqual(grpc.StatusCode.deadline_exceeded, result.status.code);
        try handler.unwound.wait(io);
        try std.testing.expect(handler.cancelled);
        try std.testing.expectEqual(mode == .deadline, handler.deadline_seen);
        server.shutdown();
        server.wait();
        try std.testing.expectEqual(@as(usize, 0), server.activeCalls());
    }
}

test "retained task admission rejects excess calls and teardown joins handlers" {
    const runtime = try zio.Runtime.init(allocator, .{});
    defer runtime.deinit();
    const io = runtime.io();
    var handler: Suspended = .{};
    var server = try rpc.Server.init(allocator, io, .{ .max_calls = 1 });
    var server_owned = true;
    defer if (server_owned) server.deinit();
    try server.registerStream(method, rpc.ServerHandler.bind(Suspended, &handler, Suspended.invoke));
    try server.start();
    var buffer: [32]u8 = undefined;
    var client = try rpc.Client.init(allocator, io, try targetFor(&server, &buffer), .{});
    defer client.deinit();
    var first = try client.openStream(allocator, method, .{});
    defer first.deinit();
    try handler.entered.wait(io);
    var rejected = try client.callUnary(allocator, method, "excess", .{});
    defer rejected.deinit();
    try std.testing.expectEqual(grpc.StatusCode.resource_exhausted, rejected.status.code);
    try std.testing.expectEqual(@as(usize, 1), server.activeCalls());
    first.cancel();
    try handler.unwound.wait(io);
    for (0..200) |_| {
        if (server.activeCalls() == 0) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqual(@as(usize, 0), server.activeCalls());
    handler = .{};
    var second = try client.openStream(allocator, method, .{});
    defer second.deinit();
    try handler.entered.wait(io);
    try std.testing.expectEqual(@as(usize, 1), server.activeCalls());
    server.deinit();
    server_owned = false;
    try std.testing.expect(handler.unwound.isSet());
    try std.testing.expect(handler.cancelled);
}

test "unary cardinality and handler failures produce final status" {
    const runtime = try zio.Runtime.init(allocator, .{});
    defer runtime.deinit();
    const io = runtime.io();
    var handler: Unary = .{};
    var server = try rpc.Server.init(allocator, io, .{ .transport = .{ .max_request_size = 8 } });
    defer server.deinit();
    try server.registerUnary(method, rpc.UnaryHandler.bind(Unary, &handler, Unary.invoke));
    const Failures = struct {
        fn missing(_: ?*anyopaque, _: *rpc.ServerCall) !void {}
        fn oom(_: ?*anyopaque, _: *rpc.ServerCall) !void {
            return error.OutOfMemory;
        }
    };
    try server.registerStream("/test.Task/Missing", .{ .invoke_fn = Failures.missing });
    try server.registerStream("/test.Task/Oom", .{ .invoke_fn = Failures.oom });
    try server.start();
    var buffer: [32]u8 = undefined;
    var client = try rpc.Client.init(allocator, io, try targetFor(&server, &buffer), .{});
    defer client.deinit();
    for ([_]usize{ 0, 2 }) |count| {
        var stream = try client.openStream(allocator, method, .{});
        defer stream.deinit();
        for (0..count) |_| try stream.send("request", .{});
        try stream.closeSend();
        var result = try stream.finish(allocator);
        defer result.deinit();
        try std.testing.expectEqual(grpc.StatusCode.invalid_argument, result.status.code);
    }
    inline for (.{
        .{ method, grpc.StatusCode.resource_exhausted },
        .{ "/test.Task/Missing", grpc.StatusCode.internal },
        .{ "/test.Task/Oom", grpc.StatusCode.resource_exhausted },
    }) |case| {
        var result = try client.callUnary(allocator, case[0], "oversized request", .{});
        defer result.deinit();
        try std.testing.expectEqual(case[1], result.status.code);
    }
}

test "task unary honors max_request_size independently of streaming limits" {
    const runtime = try zio.Runtime.init(allocator, .{});
    defer runtime.deinit();
    const io = runtime.io();
    const SmallResponse = struct {
        fn invoke(_: ?*anyopaque, alloc: std.mem.Allocator, _: std.Io, _: *grpc.ServerContext, _: []const u8) !grpc.UnaryResponse {
            return grpc.UnaryResponse.ok(alloc, "ok");
        }
    };
    const stream_request: [64]u8 = @splat('s');
    const StreamHandler = struct {
        fn invoke(_: ?*anyopaque, call: *rpc.ServerCall) !void {
            const expected: [64]u8 = @splat('s');
            while (try call.receive(allocator)) |value| {
                var message = value;
                defer message.deinit();
                try std.testing.expectEqualStrings(&expected, message.payload);
            }
            try call.finish(.ok, &.{});
        }
    };
    var server = try rpc.Server.init(allocator, io, .{ .transport = .{
        .max_request_size = 256,
        .initial_stream_window_size = 128,
        .stream_limits = .{ .max_message_size = 64, .max_inbound_buffer_size = 128, .max_outbound_buffer_size = 128 },
    } });
    defer server.deinit();
    try server.registerUnary(method, .{ .invoke_fn = SmallResponse.invoke });
    try server.registerStream("/test.Task/Stream", .{ .invoke_fn = StreamHandler.invoke });
    try server.start();
    var buffer: [32]u8 = undefined;
    var client = try rpc.Client.init(allocator, io, try targetFor(&server, &buffer), .{});
    defer client.deinit();

    const unary_request: [200]u8 = @splat('u');
    // Larger than both stream_limits.max_message_size and max_inbound_buffer_size.
    var accepted = try client.callUnary(allocator, method, &unary_request, .{});
    defer accepted.deinit();
    try std.testing.expect(accepted.status.isOk());
    try std.testing.expectEqualStrings("ok", accepted.payload);

    // Compressed requests decompress against max_request_size, not streaming limits.
    const compressed_request: [200]u8 = @splat('c');
    var compressed = try client.callUnary(allocator, method, &compressed_request, .{ .request_compression = .gzip });
    defer compressed.deinit();
    try std.testing.expect(compressed.status.isOk());
    try std.testing.expectEqualStrings("ok", compressed.payload);

    const oversized_request: [257]u8 = @splat('o');
    inline for ([_]grpc.Compression{ .identity, .gzip }) |compression| {
        var oversized = try client.callUnary(allocator, method, &oversized_request, .{ .request_compression = compression });
        defer oversized.deinit();
        try std.testing.expectEqual(grpc.StatusCode.resource_exhausted, oversized.status.code);
    }

    const over_wire_limit: [2048]u8 = @splat('x');
    var rejected = try client.callUnary(allocator, method, &over_wire_limit, .{});
    defer rejected.deinit();
    try std.testing.expectEqual(grpc.StatusCode.resource_exhausted, rejected.status.code);

    // Streaming still uses transport.stream_limits.max_message_size.
    {
        var stream = try client.openStream(allocator, "/test.Task/Stream", .{});
        defer stream.deinit();
        try stream.send(&stream_request, .{});
        try stream.closeSend();
        var result = try stream.finish(allocator);
        defer result.deinit();
        try std.testing.expect(result.status.isOk());
    }
    {
        const oversized_stream: [65]u8 = @splat('t');
        // Send the frame and END_STREAM together so rejection cannot race a
        // separate closeSend. The server still uses its streaming registration.
        var result = try client.callUnary(allocator, "/test.Task/Stream", &oversized_stream, .{});
        defer result.deinit();
        try std.testing.expectEqual(grpc.StatusCode.resource_exhausted, result.status.code);
    }
}

test "task server construction and registration clean up every allocation failure" {
    const runtime = try zio.Runtime.init(allocator, .{});
    defer runtime.deinit();
    const Check = struct {
        fn run(alloc: std.mem.Allocator, io: std.Io) !void {
            var handler: Unary = .{};
            var server = try rpc.Server.init(alloc, io, .{ .transport = .{ .reactor_count = 2 } });
            defer server.deinit();
            try server.registerUnary(method, rpc.UnaryHandler.bind(Unary, &handler, Unary.invoke));
            try server.registerStream("/test.Task/Stream", .{ .invoke_fn = Duplex.invoke });
        }
    };
    try std.testing.checkAllAllocationFailures(allocator, Check.run, .{runtime.io()});
}

test "server receive allocation failure preserves the request for retry" {
    const runtime = try zio.Runtime.init(allocator, .{});
    defer runtime.deinit();
    const Handler = struct {
        fn invoke(_: ?*anyopaque, call: *rpc.ServerCall) !void {
            var failing = std.testing.FailingAllocator.init(allocator, .{ .fail_index = 0 });
            try std.testing.expectError(error.OutOfMemory, call.receive(failing.allocator()));
            var request = (try call.receive(allocator)).?;
            defer request.deinit();
            try std.testing.expectEqualStrings("retained", request.payload);
            try std.testing.expect(try call.receive(allocator) == null);
            try call.send(request.payload, .{});
            try call.finish(.ok, &.{});
        }
    };
    var server = try rpc.Server.init(allocator, runtime.io(), .{});
    defer server.deinit();
    try server.registerStream(method, .{ .invoke_fn = Handler.invoke });
    try server.start();
    var buffer: [32]u8 = undefined;
    var client = try rpc.Client.init(allocator, runtime.io(), try targetFor(&server, &buffer), .{});
    defer client.deinit();
    try unaryRequest(&client, "retained");
}

test "server startup failure and unused server teardown do not wait on absent threads" {
    const runtime = try zio.Runtime.init(allocator, .{});
    defer runtime.deinit();
    var unused = try rpc.Server.init(allocator, runtime.io(), .{});
    unused.deinit();
    var invalid = try rpc.Server.init(allocator, runtime.io(), .{ .transport = .{ .host = "invalid" } });
    defer invalid.deinit();
    try std.testing.expectError(error.InvalidAddress, invalid.start());
}

test "task launch failures reject or abort the call and reclaim its reservation" {
    const Fail = struct {
        fn group(_: ?*anyopaque, _: *std.Io.Group, _: []const u8, _: std.mem.Alignment, _: *const fn (*const anyopaque) void) std.Io.ConcurrentError!void {
            return error.ConcurrencyUnavailable;
        }
        fn task(_: ?*anyopaque, _: usize, _: std.mem.Alignment, _: []const u8, _: std.mem.Alignment, _: *const fn (*const anyopaque, *anyopaque) void) std.Io.ConcurrentError!*std.Io.AnyFuture {
            return error.ConcurrencyUnavailable;
        }
    };
    for ([_]bool{ true, false }) |fail_group| {
        const runtime = try zio.Runtime.init(allocator, .{});
        defer runtime.deinit();
        var io = runtime.io();
        var vtable = io.vtable.*;
        if (fail_group) vtable.groupConcurrent = Fail.group else vtable.concurrent = Fail.task;
        io.vtable = &vtable;
        var handler: Unary = .{};
        var server = try rpc.Server.init(allocator, io, .{});
        defer server.deinit();
        try server.registerUnary(method, rpc.UnaryHandler.bind(Unary, &handler, Unary.invoke));
        try server.start();
        var buffer: [32]u8 = undefined;
        var client = try rpc.Client.init(allocator, runtime.io(), try targetFor(&server, &buffer), .{});
        defer client.deinit();
        var result = try client.callUnary(allocator, method, "request", .{});
        defer result.deinit();
        try std.testing.expect(!result.status.isOk());
        if (fail_group) try std.testing.expectEqual(grpc.StatusCode.resource_exhausted, result.status.code);
        server.shutdown();
        server.wait();
        try std.testing.expectEqual(@as(usize, 0), server.activeCalls());
    }
}

test "terminal notification unwinds blocked server send and receive tasks" {
    const Handler = struct {
        sending: bool,
        entered: std.Io.Event = .unset,
        unwound: std.Io.Event = .unset,
        fn invoke(self: *@This(), call: *rpc.ServerCall) !void {
            defer self.unwound.set(call.io());
            self.entered.set(call.io());
            if (self.sending) {
                const payload: [128 * 1024]u8 = @splat('x');
                // The client never consumes responses, so its receive window
                // prevents these messages from all fitting into bounded queues.
                for (0..100) |_| try call.send(&payload, .{});
                return error.ExpectedBackpressure;
            } else if (try call.receive(allocator)) |value| {
                var message = value;
                message.deinit();
                return error.UnexpectedRequest;
            }
        }
    };
    for ([_]bool{ true, false }) |sending| {
        const runtime = try zio.Runtime.init(allocator, .{});
        defer runtime.deinit();
        const io = runtime.io();
        var handler: Handler = .{ .sending = sending };
        var server = try rpc.Server.init(allocator, io, .{ .transport = .{
            .stream_limits = .{ .max_message_size = 128 * 1024, .max_outbound_buffer_size = 128 * 1024 + 5 },
        } });
        defer server.deinit();
        try server.registerStream(method, rpc.ServerHandler.bind(Handler, &handler, Handler.invoke));
        try server.start();
        var buffer: [32]u8 = undefined;
        var client = try rpc.Client.init(allocator, io, try targetFor(&server, &buffer), .{ .initial_stream_window_size = 1024 });
        defer client.deinit();
        var stream = try client.openStream(allocator, method, .{});
        defer stream.deinit();
        try handler.entered.wait(io);
        try io.sleep(.fromMilliseconds(5), .awake);
        try std.testing.expect(!handler.unwound.isSet());
        stream.cancel();
        try handler.unwound.wait(io);
        server.shutdown();
        server.wait();
        try std.testing.expectEqual(@as(usize, 0), server.activeCalls());
    }
}

fn appendRawFrame(
    wire: *std.ArrayList(u8),
    frame_type: u8,
    flags: u8,
    stream_id: u32,
    payload: []const u8,
) !void {
    try wire.appendSlice(allocator, &.{
        @intCast(payload.len >> 16),
        @intCast(payload.len >> 8),
        @intCast(payload.len),
        frame_type,
        flags,
        @intCast((stream_id >> 24) & 0x7f),
        @intCast(stream_id >> 16),
        @intCast(stream_id >> 8),
        @intCast(stream_id),
    });
    try wire.appendSlice(allocator, payload);
}

fn appendRawHeader(block: *std.ArrayList(u8), name: []const u8, value: []const u8) !void {
    try block.append(allocator, 0);
    try block.append(allocator, @intCast(name.len));
    try block.appendSlice(allocator, name);
    try block.append(allocator, @intCast(value.len));
    try block.appendSlice(allocator, value);
}

const RawHttp2Response = struct {
    messages: std.ArrayList([]u8) = .empty,
    saw_trailers: bool = false,
    saw_reset: bool = false,

    fn deinit(self: *RawHttp2Response) void {
        for (self.messages.items) |message| allocator.free(message);
        self.messages.deinit(allocator);
    }
};

fn rawHttp2CallWithoutGzip(port: u16, path: []const u8, body: []const u8) !RawHttp2Response {
    var header_block: std.ArrayList(u8) = .empty;
    defer header_block.deinit(allocator);
    try header_block.appendSlice(allocator, &.{ 0x83, 0x86, 0x04 });
    try header_block.append(allocator, @intCast(path.len));
    try header_block.appendSlice(allocator, path);
    try header_block.appendSlice(allocator, &.{ 0x01, 0x09 });
    try header_block.appendSlice(allocator, "localhost");
    try appendRawHeader(&header_block, "content-type", "application/grpc");
    try appendRawHeader(&header_block, "x-request", "raw");

    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    try wire.appendSlice(allocator, "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
    try appendRawFrame(&wire, 4, 0, 0, &.{}); // SETTINGS
    try appendRawFrame(&wire, 1, 4, 1, header_block.items); // HEADERS, END_HEADERS
    var frame_payload: std.ArrayList(u8) = .empty;
    defer frame_payload.deinit(allocator);
    try frame_payload.appendSlice(allocator, &.{
        0,
        @intCast(body.len >> 24),
        @intCast(body.len >> 16),
        @intCast(body.len >> 8),
        @intCast(body.len),
    });
    try frame_payload.appendSlice(allocator, body);
    try appendRawFrame(&wire, 0, 1, 1, frame_payload.items); // DATA, END_STREAM

    const address = try std.Io.net.IpAddress.parseIp4("127.0.0.1", port);
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const socket = try address.connect(io, .{ .mode = .stream, .timeout = .none });
    defer socket.close(io);
    var write_buffer: [512]u8 = undefined;
    var writer = socket.writer(io, &write_buffer);
    writer.interface.writeAll(wire.items) catch |err| return writer.err orelse err;
    writer.interface.flush() catch |err| return writer.err orelse err;

    var response: RawHttp2Response = .{};
    errdefer response.deinit();
    var raw_data: std.ArrayList(u8) = .empty;
    defer raw_data.deinit(allocator);
    var pending: std.ArrayList(u8) = .empty;
    defer pending.deinit(allocator);
    var parsed: usize = 0;
    var read_buffer: [2048]u8 = undefined;
    for (0..100) |_| {
        if (response.saw_trailers or response.saw_reset) break;
        var poll_fds = [_]std.posix.pollfd{.{
            .fd = socket.socket.handle,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        if (try std.posix.poll(&poll_fds, 5000) == 0) return error.TestTimeout;
        const length = try std.posix.read(socket.socket.handle, &read_buffer);
        if (length == 0) break;
        try pending.appendSlice(allocator, read_buffer[0..length]);
        while (parsed + 9 <= pending.items.len) {
            const payload_length = (@as(usize, pending.items[parsed]) << 16) |
                (@as(usize, pending.items[parsed + 1]) << 8) |
                @as(usize, pending.items[parsed + 2]);
            const end = parsed + 9 + payload_length;
            if (end > pending.items.len) break;
            const frame_type = pending.items[parsed + 3];
            const flags = pending.items[parsed + 4];
            const stream_id = (@as(u32, pending.items[parsed + 5] & 0x7f) << 24) |
                (@as(u32, pending.items[parsed + 6]) << 16) |
                (@as(u32, pending.items[parsed + 7]) << 8) |
                pending.items[parsed + 8];
            const payload = pending.items[parsed + 9 .. end];
            if (stream_id == 1) {
                switch (frame_type) {
                    0 => try raw_data.appendSlice(allocator, payload),
                    1 => response.saw_trailers = flags & 1 != 0,
                    3 => response.saw_reset = true,
                    else => {},
                }
            }
            parsed = end;
        }
    }

    var offset: usize = 0;
    while (offset + 5 <= raw_data.items.len) {
        const compressed = raw_data.items[offset];
        if (compressed != 0) return error.UnexpectedCompression;
        const payload_length = (@as(usize, raw_data.items[offset + 1]) << 24) |
            (@as(usize, raw_data.items[offset + 2]) << 16) |
            (@as(usize, raw_data.items[offset + 3]) << 8) |
            raw_data.items[offset + 4];
        if (offset + 5 + payload_length > raw_data.items.len) return error.TruncatedMessage;
        const payload = try allocator.dupe(u8, raw_data.items[offset + 5 .. offset + 5 + payload_length]);
        errdefer allocator.free(payload);
        try response.messages.append(allocator, payload);
        offset += 5 + payload_length;
    }
    try std.testing.expectEqual(raw_data.items.len, offset);
    return response;
}

test "async explicit identity rejects gzip when client lacks gzip acceptance" {
    const path = "/test.Task/IdentityStream";
    const Handler = struct {
        fn invoke(_: ?*anyopaque, call: *rpc.ServerCall) !void {
            while (try call.receive(allocator)) |value| {
                var message = value;
                message.deinit();
            }
            try call.sendInitialMetadata(&.{}, .identity);
            try std.testing.expectError(error.CompressionNotAccepted, call.send("gzip", .{ .compression = .gzip }));
            try call.send("identity", .{});
            try call.finish(.ok, &.{});
        }
    };
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    var server = try rpc.Server.init(allocator, threaded.io(), .{});
    defer server.deinit();
    try server.registerStream(path, .{ .invoke_fn = Handler.invoke });
    try server.start();
    var response = try rawHttp2CallWithoutGzip(try server.port(), path, "request");
    defer response.deinit();
    try std.testing.expect(response.saw_trailers);
    try std.testing.expect(!response.saw_reset);
    try std.testing.expectEqual(@as(usize, 1), response.messages.items.len);
    try std.testing.expectEqualStrings("identity", response.messages.items[0]);
}

test "async unary and streaming fall back to identity when client lacks gzip acceptance" {
    // The raw peer blocks in poll; handler tasks need an independent executor.
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var unary_handler: Unary = .{};
    const StreamHandler = struct {
        fn invoke(_: ?*anyopaque, call: *rpc.ServerCall) !void {
            try call.sendInitialMetadata(&.{}, .gzip);
            try call.send("stream-one", .{ .compression = .gzip });
            try call.send("stream-two", .{ .compression = .gzip });
            while (try call.receive(allocator)) |value| {
                var message = value;
                message.deinit();
            }
            try call.finish(.ok, &.{});
        }
    };
    var server = try rpc.Server.init(allocator, io, .{});
    defer server.deinit();
    try server.registerUnary(method, rpc.UnaryHandler.bind(Unary, &unary_handler, Unary.invoke));
    try server.registerStream("/test.Task/FallbackStream", .{ .invoke_fn = StreamHandler.invoke });
    try server.start();
    const port = try server.port();
    {
        var response = try rawHttp2CallWithoutGzip(port, method, "fallback");
        defer response.deinit();
        try std.testing.expect(response.saw_trailers);
        try std.testing.expect(!response.saw_reset);
        try std.testing.expectEqual(@as(usize, 1), response.messages.items.len);
        try std.testing.expectEqualStrings("fallback", response.messages.items[0]);
    }
    {
        var response = try rawHttp2CallWithoutGzip(port, "/test.Task/FallbackStream", "request");
        defer response.deinit();
        try std.testing.expect(response.saw_trailers);
        try std.testing.expect(!response.saw_reset);
        try std.testing.expectEqual(@as(usize, 2), response.messages.items.len);
        try std.testing.expectEqualStrings("stream-one", response.messages.items[0]);
        try std.testing.expectEqualStrings("stream-two", response.messages.items[1]);
    }
    server.shutdown();
    server.wait();
    try std.testing.expectEqual(@as(usize, 0), server.activeCalls());
}

---
title: Metadata, status & compression
description: Read and write ASCII and binary (-bin) metadata, inspect status codes and UTF-8 status messages, and configure per-message gzip compression.
---

# Metadata, status & compression

grpc-lite natively supports ASCII and binary (`-bin`) metadata, preserves percent-encoded UTF-8 status messages, and lets applications select `gzip` compression per message.

## 1. Reading and writing metadata

Inside server handlers, use `ServerContext` to inspect incoming request metadata and attach initial or trailing metadata (see [`examples/echo_server.zig`](../../examples/echo_server.zig)):

```zig
fn configureContext(_: *EchoService, context: *grpc.ServerContext) !void {
    try context.addInitialMetadata("x-grpc-lite-service", "demo.EchoService");
    try context.addTrailingMetadata("x-grpc-lite-method", "Echo");
    if (context.request_metadata.getFirst("x-consumer")) |value| {
        try context.addInitialMetadata("x-consumer-seen", value);
    }
}
```

Streaming servers can also attach metadata via `ServerCall.sendInitialMetadata` and `finish`. Metadata keys follow lowercase HTTP/2 header rules, and values fall into two types:

- **ASCII metadata:** Outbound values must contain visible ASCII characters; malformed inbound ASCII entries are ignored without failing the RPC.
- **Binary (`-bin`) metadata:** Represented as raw byte slices in the Zig API. Over the wire, grpc-lite emits padded Base64 and accepts padded, unpadded, and comma-joined Base64 values, failing only the current RPC if decoding is invalid.

Lifetime boundary: metadata returned in blocking `CallResult` or async `StreamResult` is owned by the result object and freed by `result.deinit()`; metadata delivered to raw async unary or streaming callbacks is borrowed only until the callback returns.

## 2. Status codes and messages

Check RPC status on the client (see [`examples/echo_client.zig`](../../examples/echo_client.zig)):

```zig
if (!result.raw.status.isOk()) {
    std.debug.print("RPC failed: {t}: {s}\n", .{
        result.raw.status.code,
        result.raw.status.message,
    });
    return error.RpcFailed;
}
```

- Every completed RPC yields a `grpc.Status` carrying a standard `StatusCode` and UTF-8 message slice.
- Non-OK status messages preserve percent-encoded UTF-8 bytes per the gRPC over HTTP/2 spec (verified by official `grpc-go` `special_status_message` interop).
- Remote non-OK statuses are returned in the result object; Zig error unions represent local validation failures, OOM, admission rejection, or local cancellation.

## 3. Per-message `gzip` compression

grpc-lite supports **`identity`** (uncompressed) and **`gzip`** only, selectable via initial metadata or per streaming message:

```zig
// In a task-based stream handler, advertise gzip and compress each reply:
try call.sendInitialMetadata(&.{}, .gzip);
try call.send(allocator, .{ .message = request.value.message }, .{ .compression = .gzip });
```

In raw streaming callbacks, pass `.compression = .gzip` (or `.identity`) inside `StreamSendOptions`. Keep two accounting caveats in mind:

- Compression shrinks wire bytes on the network, **not** logical request-byte charging in `unary_admission` (which charges the uncompressed payload length).
- Decompressing inbound `gzip` messages allocates storage for the inflated payload instead of borrowing the receive buffer zero-copy like `identity` unary payloads. See [Resource limits](../operations/resource-limits.md).

## Next steps

- Learn how `max_response_header_list_size` bounds incoming metadata in [Unary calls & Channel](channels-and-unary.md).
- See full typed `gzip` streaming and error mapping in [Task-based RPCs (`std.Io` / `zio`)](task-based.md).
- Compare compressed vs. uncompressed queue accounting in [Metrics & tuning](../operations/tuning-and-snapshots.md).

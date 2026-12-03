---
title: Streaming calls
description: Event-driven client, server, and bidirectional streaming with two-way backpressure, half-close, cancellation, and owning ServerCall handles.
---

# Streaming calls

Use streaming APIs when a single RPC exchanges sequences of messages (client streaming, server streaming, or bidirectional streaming). The native transport drives full-duplex streaming via **event callbacks** with bounded queues and explicit backpressure in both directions. If you prefer sequential `send()` / `receive()` loops instead of callbacks, see [Task-based RPCs (`std.Io` / `zio`)](task-based.md).

## 1. Client-side streaming

Open client-, server-, or bidirectional streams from a typed `ServiceClient` (see [Protobuf & code generation](protobuf.md)):

```zig
const StreamingApi = demo.StreamingEchoService(AppState, AppError);
var client = grpc_pb.ServiceClient(StreamingApi).init(&channel);

var call = try client.openStream(callback_allocator, "Chat", .{}, callbacks);
defer call.deinit();

try call.send(send_allocator, demo.EchoRequest{ .message = "hello" }, .{});
try call.closeSend(); // Half-close: ends client writes while keeping server reads open.
```

Without Protobuf code generation (`.protobuf = false`), call `channel.openStream("/package.Service/Method", .{}, callbacks)` and pass raw bytes to `call.send(protobuf_wire_bytes, .{})`.

### Client stream operations

| Operation | Behavior |
| --- | --- |
| `send(...)` | Copies and queues one message into the bounded outbound queue; returns `error.WouldBlock` when full. |
| `closeSend()` | **Half-closes** the local send direction once queued outbound messages flush; inbound responses continue flowing. |
| `resumeReceive()` | Resumes inbound delivery after `on_message` previously returned `.pause`. |
| `cancel()` | Terminates both send and receive directions immediately. |
| `deinit()` | Releases the application's `ClientStream` handle; if active, cancels the stream and suppresses subsequent callbacks. |

## 2. Two-way backpressure and callback rules

Client and server raw streaming callbacks share the same event-driven contract:

- **Callbacks must not block:** Every callback runs on the transport event loop thread. Offload slow computation, disk I/O, or downstream network work to application threads.
- **Outbound backpressure:** When the bounded outbound queue is full, `send()` returns `error.WouldBlock`. Instead of busy-spinning, keep the unsent payload and retry when `on_writable` fires.
- **Inbound backpressure:** Return `.pause` from `on_message` when processing cannot keep up; this pauses delivery and defers releasing HTTP/2 flow-control credit until you call `resumeReceive()`.
- **Borrowed vs. owning handles:** Callback stream arguments are borrowed views and must not be destroyed inside callbacks. Applications only call `deinit()` on the owning `ClientStream` returned by `openStream`.

## 3. Server streams and cross-thread handling (`ServerStream` and `ServerCall`)

Register raw stream handlers with `server.registerStream`. Replies that can be constructed immediately may respond inside callbacks; cross-thread work must retain an owning `ServerCall` via `stream.retain()`:

```zig
try server.registerStream("/demo.StreamingEchoService/Chat", .{
    .context = &handler,
    .on_start = Handler.onStart,
    .on_message = Handler.onMessage,
    .on_remote_end = Handler.onRemoteEnd,
    .on_writable = Handler.onWritable,
    .on_terminal = Handler.onTerminal,
});
```

Follow these ownership and control rules on native server streams:

- **Borrowed `ServerStream` vs. owning `ServerCall`:** `ServerStream` is valid only during the current callback—never store it or pass it to worker threads. Retain an owning `ServerCall` via `stream.retain()`, release all cloned `ServerCall` handles before `Server.deinit()`, and treat `CallClosed` as terminal. `on_terminal` fires once per call as its final callback.
- **Command storage and deferred initial metadata:** `send`, `finish`, `sendInitialMetadata`, and `resumeReceive` copy payloads into bounded shared command storage. To decide initial metadata outside `on_start`, configure `receive_initially_paused = true` and `initial_metadata_mode = .explicit`.
- **Emergency abort (`ServerCall.abort()`):** When cloning a retained `ServerCall` or queuing a reply command fails, call `ServerCall.abort()` for an allocation-free, thread-safe abort. The reactor resets the stream with `RST_STREAM(INTERNAL_ERROR)` without trailers; if `nghttp2` cannot allocate the reset command, grpc-lite closes the connection for local cleanup.

## 4. Advanced: stream admission and window checks

- **Stream admission caps:** Each `Channel` enforces an independent stream budget (default `max_streams = 1024`, `max_buffer_bytes = 1 GiB`). Exceeding either rejects `openStream` with `error.StreamAdmissionRejected` and fires no callbacks. Because budget stays reserved until both the handle and transport ownership end, call `ClientStream.deinit()` promptly once finished. See [Resource limits](../operations/resource-limits.md).
- **Inbound buffer vs. window validation:** Per-stream inbound capacity must be at least the advertised HTTP/2 initial stream window (shrinking per-stream buffers alongside large windows fails validation), and each direction requires at least `max_message_size + 5`.

## 5. Runnable lifecycle example

[`examples/streaming_lifecycle.zig`](../../examples/streaming_lifecycle.zig) demonstrates a single-process raw streaming lifecycle with zero `.proto` or external dependencies across three scenarios:

- **`normal`:** Exercises half-close, outbound `WouldBlock` followed by `on_writable` retry without polling, clean teardown, and zeroed admission stats.
- **`interrupt`:** Cancels an active stream from the client and verifies `CANCELLED` on the client and `peer_cancelled` on the server.
- **`pre_handler_failure`:** Calls an unregistered method, verifies `UNIMPLEMENTED` without invoking a handler, and checks zeroed budget reservation after cleanup.

Run commands (requires Linux and IPv4 loopback; add `-Dio_uring=false` to the Zig build options to force epoll):

```bash
# Run the full bounded lifecycle suite (with timeout protection)
mise run test-streaming-lifecycle

# Or run individual scenarios directly
zig build run-streaming-lifecycle -Dprotobuf=false -- normal
zig build run-streaming-lifecycle -Dprotobuf=false -- interrupt
zig build run-streaming-lifecycle -Dprotobuf=false -- pre_handler_failure
```

See [`tests/run_streaming_lifecycle.sh`](../../tests/run_streaming_lifecycle.sh) for the smoke-test harness.

## Next steps

- Prefer sequential `send()` / `receive()` loops over event callbacks? Continue to [Task-based RPCs (`std.Io` / `zio`)](task-based.md).
- Review multi-reactor scheduling and connection limits in [Servers](servers.md).
- Configure per-message `gzip` compression in [Metadata, status & compression](metadata-and-status.md).

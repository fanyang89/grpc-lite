---
title: Servers
description: Configure multi-reactor Zig servers, default connection and timeout limits, deadline checks, graceful shutdown, and production tooling.
---

# Servers

`grpc.Server` accepts HTTP/2 gRPC connections, dispatches registered unary and streaming handlers across one or more Linux reactor threads, and enforces bounded connection, stream, and timeout limits by default.

## 1. Starting a multi-reactor server

Typical typed server setup (see [`examples/echo_server.zig`](../../examples/echo_server.zig) for raw handler registration):

```zig
const std = @import("std");
const demo = @import("demo_proto");
const grpc = @import("grpc_lite");
const grpc_pb = @import("grpc_lite_protobuf");

var service = EchoService{ .allocator = allocator };
var registration = grpc_pb.ServiceRegistration(EchoApi).init(
    allocator,
    &service,
    .{ .Echo = EchoService.echo },
    .{},
);
defer registration.deinit();

var server = try grpc.Server.init(allocator, .{
    .host = "127.0.0.1",
    .port = 50051,
    .reactor_count = 4,
});
defer server.deinit();

try registration.register(&server);
try server.start();
server.wait();
```

Without Protobuf code generation (`.protobuf = false`), register raw unary or streaming handlers directly:

```zig
try server.registerUnary(
    "/demo.EchoService/Echo",
    grpc.UnaryHandler.bind(EchoService, &service, EchoService.echo),
);
```

## 2. Reactor and threading model

- `reactor_count` defaults to `1`. Increasing it spawns multiple Linux reactor threads, each with its own listener, HTTP/2 sessions, connection state, deadline heap, and write buffer pool.
- Listeners share the port via `SO_REUSEPORT`. Every accepted TCP connection and all HTTP/2 streams on it stay pinned to the same reactor, so multi-core scaling requires multiple connections or multiple `Channel`s.
- Each reactor uses a thread-local allocator for connection and stream state; page refills, oversized allocations, coordinator state, `std.Io.Threaded`, TLS configuration, and cross-thread stream commands serialize through a guarded wrapper around the allocator passed to `Server.init`, so that underlying allocator does not need to be thread-safe.
- The allocator exposed on `ServerContext` is reactor-local and **valid only during the callback**. Because handlers can run concurrently across reactors and must never block, shared application state and allocators must be thread-safe.

## 3. Default connection, stream, and timeout limits

Servers bound connections, per-connection concurrency, and timeouts by default; all four fields below must be non-zero (passing `0` or sentinel values for "unlimited" or "disabled" is rejected):

| Option | Default | Behavior |
| --- | --- | --- |
| `max_connections` | `1024` | Aggregate connection limit across all reactors. Initializing, draining, and asynchronously closing connections keep one slot occupied until final destruction. |
| `max_concurrent_streams_per_connection` | `100` | Advertised directly as HTTP/2 `SETTINGS_MAX_CONCURRENT_STREAMS`. Streams above the limit before peer acknowledgment reset with `REFUSED_STREAM`; afterward they trigger `GOAWAY` as an HTTP/2 protocol error. |
| `cleartext_preface_timeout_ns` | `10s` | Absolute deadline to receive the full client preface and first non-ACK `SETTINGS` frame. Partial or slow trickles do not reset this timer. |
| `connection_idle_timeout_ns` | `5m` | Maximum idle time **with no active inbound RPC streams**. `PING`, `SETTINGS`, and socket traffic do not reset it; any active unary or streaming RPC disarms the timer until the last stream closes. Expiry sends `GOAWAY(NO_ERROR)` and drains gracefully. |

## 4. Deadline checks and graceful shutdown

- **Handler deadlines:** Handlers can inspect deadlines via `ServerContext.hasDeadline()`, `remainingTimeNs()`, and `isDeadlineExceeded()`. Handlers are **not** forcibly aborted at expiry; any reply committed after the deadline is automatically replaced with `DEADLINE_EXCEEDED`.
- **Graceful shutdown:** Calling `server.shutdownGracefully(timeout_ns)` stops accepting new connections, sends `GOAWAY` to active peers, and waits up to `timeout_ns` for in-flight RPCs to finish before force-closing remaining connections. Always call `server.wait()` before `server.deinit()`, and release all retained `ServerCall` handles prior to teardown (see [Streaming calls](streaming.md)).
- **Task-friendly lifecycle:** Native `Server` supports `grpc.Server.initIo` so startup and shutdown cleanup suspend through the supplied `std.Io`.

## 5. Logging, metrics, and production tooling

For server development, grpc-lite bundles production observability and runtime tooling so you do not need to stitch together external logging, metrics, timing, or allocator profiling libraries:

- **Async global logger (`grpc.log`):** `nanozlog`-backed background async stderr logger with microsecond timestamps and thread IDs, five log levels (`err`, `warn`, `info`, `debug`, `trace`), and lock-free atomic `info` / `debug` runtime switching.
- **Lifecycle logging callback (`ServerOptions.logger`):** Attach a `grpc.Logger` to receive internal transport errors, warnings, and lifecycle events.
- **Live operational metrics (`server.operationalStats()`):** Lock-free reads of admitted connections, active RPCs, queued outbound bytes, and rejection/close counters for capacity planning and [Metrics & tuning](../operations/tuning-and-snapshots.md).
- **Low-overhead hardware clock (`fast_clock`):** Automatically warms up `libcpucycles` on `Server` startup for low-overhead nanosecond timeouts and connection timers, re-calibrating every 100 ms against the OS monotonic clock with automatic fallback; see [tcmalloc & profiling](../operations/profiling.md).
- **Allocator & profiling (`tcmalloc` / `gperftools`):** Enable `-Dgperftools=true` and `-Dtcmalloc=true` to use the thread-caching allocator along with CPU profiling, heap profiling, and guarded sampling; see [tcmalloc & profiling](../operations/profiling.md).

Example initializing and switching the async global logger:

```zig
try grpc.log.initGlobal(allocator, io, false); // false = info, true = debug
defer grpc.log.deinitGlobal(allocator);

grpc.log.info(@src(), "server listening on port {d}", .{listen_port});

// Atomic lock-free runtime switch (.debug includes source file and line numbers)
grpc.log.setRuntimeLevel(.debug);
grpc.log.debug(@src(), "active streams: {d}", .{stats.active_streams});
```

## Next steps

- Run cancelable sequential server handlers on [Task-based RPCs (`std.Io` / `zio`)](task-based.md).
- Configure encryption and mutual auth in [TLS & mTLS](tls.md).
- Inspect server metrics and close counters in [Metrics & tuning](../operations/tuning-and-snapshots.md).

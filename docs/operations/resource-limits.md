---
title: Resource limits
description: Unary and streaming admission budgets, buffer capacities, server connection caps, and ownership boundaries.
---

# Resource limits

Admission budgets in grpc-lite bound **retained work**, not total process RAM. Configured stream buffer capacities cap allowed reserved bytes without pre-allocating memory; queued bytes, allocator arenas, and process RSS measure distinct quantities.

## Client admission budgets

Each `Channel` enforces independent unary and streaming budgets:

| Budget category | Defaults | Released when |
| --- | --- | --- |
| Retained unary calls | `4096` calls, `64 MiB` logical request bytes | Operation storage drops after callback return or blocking result copy |
| Retained streams | `1024` streams, `1 GiB` configured inbound + outbound bytes | **Both** application handle ownership and transport ownership end |

### Unary admission details

- **Options:** `unary_admission.max_calls` (`4096`) and `unary_admission.max_request_bytes` (`64 * 1024 * 1024`), both required to be non-zero. C and C++ (ABI 1.7+) expose `max_unary_calls` and `max_unary_request_bytes` on `grpc_lite_channel_options` / `grpc_lite::ChannelOptions`.
- **Logical charge:** `method_path.len + 5 + uncompressed_payload.len + raw_metadata_key_and_value_bytes`. Compression does not shrink this charge; response storage, compression scratch buffers, allocator overhead, and streams are excluded. An owning blocking `CallResult` may outlive budget release, whereas chained calls issued inside a callback occupy budget alongside the active callback call until it returns.
- **Reservation & rejection:** Reserved before copying or compressing requests and held through building, offline connect waiting, and in-flight execution until operation storage releases (rolled back on validation/allocation errors).
  - **Zig:** Excess fails immediately with `error.UnaryAdmissionRejected` without firing `on_complete`. Inspect via `channel.unaryAdmissionStats()` (`{ retained_calls, retained_request_bytes, rejected_calls }`).
  - **C & C++:** Excess returns a result carrying gRPC `RESOURCE_EXHAUSTED` rather than a C API error. Inspect via `grpc_lite_channel_get_unary_admission_stats` or `Channel::GetUnaryAdmissionStats`.

### Stream admission details

- **Options:** `stream_admission.max_streams` (`1024`) and `stream_admission.max_buffer_bytes` (`1024 * 1024 * 1024`), both required to be non-zero. C and C++ (ABI 1.8+) expose `max_streams` and `max_stream_buffer_bytes` on `ChannelOptions`.
- **Capacity math:** Before allocating a stream, `openStream` charges 1 slot plus `max_inbound_buffer_size + max_outbound_buffer_size` (nothing is pre-allocated). At the default `8 MiB + 8 MiB = 16 MiB`, a `1 GiB` budget permits **at most 64 retained streams** per `Channel`. Shrink per-stream limits or raise the channel budget for higher stream fanout.
- **Lifetime & rejection:** Terminal status, half-close, and even `Channel` teardown **do not** release stream budget while the application still holds a stream handle. Stats storage stays alive alongside the handle, so destroy all streams before destroying underlying allocators.
  - **Zig:** Excess returns `error.StreamAdmissionRejected` with no callbacks. Inspect via `channel.streamAdmissionStats()` (`{ retained_streams, reserved_buffer_bytes, rejected_streams }`).
  - **C & C++:** Excess returns `GRPC_LITE_ERROR_WOULD_BLOCK` (`grpc_lite::ErrorCode::WouldBlock`), which the `grpcpp` facade maps to `RESOURCE_EXHAUSTED`.

### Task adapter (`grpc_lite_async`) slots

The optional `grpc_lite_async` stream adapter retains **at most one decoded message slot** per stream beyond transport buffers (up to `max_message_size` payload bytes plus copied metadata) and pauses raw delivery until consumed. This slot sits outside transport admission and queued-byte counters, and returned `StreamMessage` values are owned independently by callers. See [Task-based RPCs (`std.Io` / `zio`)](../zig/task-based.md#buffering-allocation-and-ownership).

## Buffers and server defaults

| Limit | Default | Scope |
| --- | --- | --- |
| Streaming single message | `4 MiB` | Uncompressed message |
| Inbound / outbound stream buffers | `8 MiB` / `8 MiB` | Per stream, per direction |
| Unary request / response | `4 MiB` / `4 MiB` | Single request or response |
| Server connections | `1024` | Across all server reactors |
| Server concurrent streams/conn | `100` | Per connection |
| Cleartext preface timeout | 10 s | Absolute setup deadline |
| Connection idle timeout | 5 m | Armed only with zero active inbound RPCs |

- **Backpressure:** Full outbound queues return retryable `WouldBlock` (wait for writable events); pausing inbound delivery defers HTTP/2 flow-control credit release; inbound overflow fails the RPC with `RESOURCE_EXHAUSTED`. Each direction's buffer capacity must be at least `max_message_size + 5`.
- **Socket batching and receive buffers:**
  - Cleartext servers coalesce ready HTTP/2 output into target `256 KiB` socket write batches, count queued batches toward write high-water marks, and flush partial batches immediately whenever no further output is ready rather than waiting to fill the buffer. Cleartext reads start in a `16 KiB` connection-inline buffer and may allocate a `64 KiB` buffer for the connection's remaining lifetime after a full read.
  - Native TLS coalesces ciphertext inside a `64 KiB` output queue and flushes when full, when TLS needs I/O, or when no more HTTP/2 output fits. Write high-water checks account for queued socket bytes plus buffered ciphertext before admitting the next HTTP/2 chunk (an already-admitted chunk can exceed the mark slightly).
- **Server ownership & timeouts:** Connection slots stay occupied through async close until final destruction. Transport stream lifecycles end independently of retained `ServerCall` ownership, so release every `ServerCall` before destroying `Server`. Active RPCs disarm connection idle timeouts; apply RPC deadlines to bound stalled work.
- **Task server (`grpc_lite_async.ServerOptions.max_calls`):** Defaults to `1024` across reactors, including handlers still unwinding after transport exit; excess requests fail with `RESOURCE_EXHAUSTED`, readable via `activeCalls()`. Each call also holds one decoded inbound slot (up to `transport.stream_limits.max_message_size`, or `transport.max_request_size` for unary) plus copied request metadata, and unary handlers retain the request until return. Task stacks, reply allocations, typed arenas, and handler heap usage sit outside this counter budget.

## Memory and ownership scope

Resource budgets exclude allocator overhead and fragmentation, container spare capacity, metadata/HPACK storage, compression/decoding scratch space, TLS/dependency internal allocations, application queues, thread stacks, and kernel socket buffers. Adding `Channel`s multiplies independent client budgets, and per-connection server stream limits are not a global byte cap.

Destroy C results, metadata, and stream handles explicitly; C++ RAII adds its own string, metadata, and Protobuf allocations. Keep callbacks non-blocking and retain owning `ServerCall`s rather than borrowed `ServerStream`s across threads. Process RSS does not necessarily drop immediately after queues drain or allocations free.

## Next steps

- Measure real-time ownership and plan tuning experiments in [Metrics & tuning](tuning-and-snapshots.md).
- Configure Zig parameters in [Unary calls & Channel](../zig/channels-and-unary.md) and [Servers](../zig/servers.md).

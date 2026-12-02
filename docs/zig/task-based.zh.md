---
title: 异步 RPC（std.Io / zio）
description: 用顺序式代码编写异步 Unary、流式客户端与可取消的服务端任务处理器。
---

# 异步 RPC（`std.Io` / `zio`）

如果不想编写事件回调和背压状态机，`grpc_lite_async` 与 `grpc_lite_protobuf_async` 允许你在 `std.Io` 协程或任务中以顺序方式编写异步 RPC。等待网络 I/O 时仅挂起当前任务，执行器可以继续调度其他任务；底层传输仍运行在独立的 `libxev` 线程上并遵守同一套资源上限。

## 1. 最简示例：顺序式异步 Unary 调用

本适配器不绑定具体异步运行时，首个已验证运行时为 **zio**（固定提交 `c5716c4698a7a25be4390812804638e9fb37cdd0`，Zig 0.17.0）；其他 `std.Io` 实现需支持跨线程 futex 唤醒。先添加 `zio` 依赖：

```sh
zig fetch --save=zio https://codeload.github.com/lalinsky/zio/tar.gz/c5716c4698a7a25be4390812804638e9fb37cdd0
```

在 `build.zig` 中导入 `grpc_lite_async` 与 `zio`（使用类型化 Protobuf 适配器时将 `.protobuf = false` 改为 `.protobuf = true` 并额外导入 `grpc_lite_protobuf_async`）：

```zig
const grpc = b.dependency("grpc_lite", .{
    .target = target,
    .optimize = optimize,
    .protobuf = false,
});
const zio = b.dependency("zio", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("grpc_lite_async", grpc.module("grpc_lite_async"));
exe.root_module.addImport("zio", zio.module("zio"));
```

创建任务式客户端并发起 Unary 调用（写法几乎与阻塞式一致，但等待会挂起任务而非阻塞执行器线程）：

```zig
const std = @import("std");
const zio = @import("zio");
const rpc = @import("grpc_lite_async");

pub fn main(init: std.process.Init) !void {
    const runtime = try zio.Runtime.init(init.gpa, .{ .executors = .exact(1) });
    defer runtime.deinit();
    const io = runtime.io();

    var client = try rpc.Client.init(init.gpa, io, "127.0.0.1:50051", .{});
    defer client.deinit();

    var result = try client.callUnary(init.gpa, "/demo.EchoService/Echo", "\x0a\x05hello", .{
        .timeout_ns = 2 * std.time.ns_per_s,
    });
    defer result.deinit();
    if (!result.status.isOk()) return error.RpcFailed;
    // result 独立持有自己的原始 Protobuf 字节、状态消息与元数据。
}
```

### 配合生成的类型使用

开启 `.protobuf = true` 并导入 `grpc_lite_protobuf_async` 后，可使用类型化 `ServiceClient`：

```zig
const pb_async = @import("grpc_lite_protobuf_async");
var typed = pb_async.ServiceClient(EchoApi).init(&client);
var result = try typed.callUnary(allocator, "Echo", .{ .message = "hello" }, .{});
defer result.deinit();

if (result.raw.status.isOk()) {
    const response = result.response.?;
    // response.message 在 result.deinit() 前保持有效。
    _ = response;
}
```

- `ServiceClient` 借用 `&client` 返回标准 `TypedResult`（非 OK 时 `response == null`），并在编译期拒绝流式方法名。
- 目标为主机名时，必须在创建 `zio` 或传输线程**之前**调用 `grpc.Runtime.init()`，将其地址传入 `ChannelOptions.runtime`，并在所有客户端销毁后再销毁它。IPv4 字面量无需解析器 `Runtime`。
- 已有原生 `Channel` 的调用方也可直接调用 `Channel.callUnaryIo(allocator, io, ...)` 或 `Channel.initIo(allocator, io, ...)`，无需替换整套客户端句柄。

## 2. 并发调用、取消与断线恢复

使用 `io.concurrent` 并发发起多个调用，并通过 `Future.await` 或 `Future.cancel` 等待完成。若使用 `std.Io.Group` 启动任意数量的调用，因 `Group` 仅接受 `std.Io.Cancelable!void` 任务，每个子任务需自行处理应用错误并释放各自的结果。

- **任务取消：** 取消任务返回 Zig `error.Canceled`，区别于 RPC 超时返回的带有 `deadline_exceeded` 状态的结果对象。已受理的 RPC 会在传输循环上被取消，随后当前任务会等待本地传输清理完成（不受取消中断），不影响其他并发调用，也不重放。
- **取消与完成竞态：** 正常完成可能先于取消胜出。如果 `Future.cancel` 返回了成功结果，请务必消费或调用 `deinit()` 释放（再次 await 或 cancel 不会重复转移所有权）。
- **离线重连（`allow_initial_offline`）：** 设置 `.reconnect = .{ .allow_initial_offline = true }` 后，客户端可在服务端尚不可达时完成初始化；等待建连的 Unary 调用会挂起并保留原始 Deadline（请务必设置 `timeout_ns`），已提交到断开连接的调用会失败而不重放；对端返回 `GOAWAY` 后会平滑替换连接。无可用连接时 `openStream` 直接返回 `error.ChannelUnavailable`。
- **关闭清理：** `client.shutdown()` 停止接收新请求并完成在途调用（永久性关闭，后续重连不会撤销）。在 `client.deinit()` 前必须 join 所有调用任务；`deinit` 需要独占访问权，并通过保存的 `io` 等待全部清理完成（不受取消中断）。

## 3. 顺序式流式调用

`Client.openStream`（以及类型化 `pb_async.ServiceClient.openStream`）支持用简单的收发循环驱动客户端流、服务端流与双向流。以下为类型化示例：

```zig
var typed = pb_async.ServiceClient(StreamingEchoApi).init(&client);
var stream = try typed.openStream(stream_allocator, "Chat", .{});
defer stream.deinit();

try stream.send(allocator, .{ .message = "hello" }, .{});
try stream.closeSend();

while (try stream.receive(allocator)) |value| {
    var message = value;
    defer message.deinit();
    // message.value 为生成的响应结构体，其 arena 归 message 所有。
}
var result = try stream.finish(allocator);
defer result.deinit();
```

原生字节流 `client.openStream` 写法相同，其中 `receive()` 在遭遇远端非 OK 状态时会返回 `error.RpcFailed`（在消费完已缓冲消息后触发），此时再调用 `finish()` 获取详细状态与尾部元数据。

| 操作 | 行为与要点 |
| --- | --- |
| `send(...)` | 在出站容量不足时挂起等待；返回成功仅表示已入队，不代表对端已收到。 |
| `closeSend()` | 在已入队消息发送完毕后半关闭发送方向，接收方向仍可继续读取。 |
| `receive(allocator)` | 返回拥有所有权的 `StreamMessage`（空载荷也是合法消息而非结束标记）；正常结束返回 `null`。 |
| `finish(allocator)` | 等待最终状态并返回包含初始与尾部元数据的独立 `StreamResult`。务必先消费完响应再等待 `finish`，否则未读消息施加的背压可能阻塞结束状态投递。 |
| `cancel()` | 请求中止双向流，最终状态通常为 `cancelled`。 |
| `deinit()` | 取消未完成工作、等待结束回调完成（不受取消中断）、屏蔽后续回调并释放流（需独占访问）。 |

全双工场景请使用独立的写任务和读任务：每条流最多允许**一个写入者和一个读取者**并发，重叠调用返回 `error.ConcurrentSend` / `error.ConcurrentReceive`。取消任一 `send`、`receive` 或 `finish` 任务会取消整条流，其他并发 RPC 互不影响。

## 4. 任务式服务端（Unary 与流式处理器）

`grpc_lite_async.Server` 与 `pb_async.ServiceServer` 将每个入站请求运行在结构化的可取消任务上，允许在处理器内部执行 `io.sleep` 或外部 `Io` 等待：

### 类型化 Unary 处理器

```zig
fn echoTyped(
    _: *App,
    arena: std.mem.Allocator,
    io: std.Io,
    ctx: *grpc.ServerContext,
    request: demo.EchoRequest,
) !demo.EchoReply {
    try io.sleep(.fromMilliseconds(1), .awake);
    try ctx.addTrailingMetadata("x-handler", "task");
    // 响应字段直接从调用级 arena 分配，无需手动释放。
    return .{ .message = try arena.dupe(u8, request.message) };
}

var service = pb_async.ServiceServer(EchoApi).init(&server);
try service.registerUnary("Echo", &app, echoTyped, .{ .map_error = mapError });
```

### 流式服务端处理器

```zig
fn echo(_: ?*anyopaque, call: *rpc.ServerCall) !void {
    while (try call.receive(std.heap.page_allocator)) |value| {
        var request = value;
        defer request.deinit();
        try call.io().sleep(.fromMilliseconds(10), .awake);
        try call.send(request.payload, .{});
    }
    try call.finish(.ok, &.{});
}

// 分配器必须线程安全；运行时须长于服务端生命周期。
var server = try rpc.Server.init(allocator, io, .{
    .transport = .{ .port = 50051 },
    .max_calls = 128,
});
defer server.deinit();
try server.registerStream("/example.Echo/Chat", .{ .invoke_fn = echo });
try server.start();
```

| `ServerCall` 操作 | 行为与要点 |
| --- | --- |
| `io()` | 当前调用使用的运行时（支持普通 `Io` 等待的取消传播）。 |
| `context()` | 只读请求元数据与 Deadline 副本，有效至处理器返回。 |
| `receive(allocator)` | 返回拥有所有权的原始消息，客户端半关闭后返回 `null`；分配失败时保留槽位供重试。 |
| `sendInitialMetadata(entries, compression)` | 在发送响应前显式发送初始元数据与响应压缩选项。 |
| `send(bytes, options)` | 拷贝并排队响应，遇出站背压时挂起。若未显式发过初始元数据，默认发送空元数据与 `identity`。 |
| `finish(status, trailers)` | 在待发响应之后排队结束状态，不等待网络送达。 |
| `abort()` | 通过 `RST_STREAM(INTERNAL_ERROR)` 进行无分配本地终止。 |

- **并发与错误映射：** 每条调用最多允许一个读任务和一个写任务并发（重叠返回 `ConcurrentSend` / `ConcurrentReceive`），处理器返回前必须在 `defer` 中 join 所有子任务，且不得保留借用的 `ServerCall`。未调用 `finish()` 即返回会产生 `internal`；未处理的 OOM 产生 `resource_exhausted`；取消错误产生 `cancelled`；其他错误产生 `internal`（类型化 Unary 支持 `.map_error` 映射业务错误）。
- **取消、关闭与并发上限：** 对端取消、超时或服务端关闭会自动取消并 join 处理器，打断可取消的 `Io` 等待。`ServerOptions.max_calls` 默认跨所有 Reactor 为 `1024`（包含正在退出的处理器），超限返回 `resource_exhausted`，可通过 `activeCalls()` 查看当前保留数。`wait()` 会阻塞等待传输与处理器清理完成（不受取消中断），`deinit()` 关闭并释放资源——务必在销毁分配器、运行时与上下文之前销毁服务端。

### 缓冲、分配与所有权

- **保留 Zig 默认调试 I/O：** **传输层使用的分配器严禁挂起任务。** `SafeAllocator` 会在分配和释放期间（含持有传输锁时）捕获堆栈；若将 `std_options_debug_io` 替换为 `zio.debug_io`，任务可能在持有调试信息锁时被挂起，导致另一任务在持有传输锁时等待该调试信息锁，进而阻塞执行器推进。RPC 与应用 I/O 仍使用传入的 `io`。
- **应用侧解码槽位：** 流式适配器在传输层之外额外保留**最多一条已解码消息**的槽位（至多 `max_message_size` 载荷字节 + 拷贝的元数据），收到后即暂停原始投递直到被消费。该槽位不计入传输层配额或运行队列字节指标。
- **所有权与分配器边界：** 返回的 `StreamMessage` 由调用方持有，可比流和 `Client` 存活更久。传入 `openStream` 的 `stream_allocator` 由传输回调与调用任务共用（按流串行访问），跨流或与 `Client` 共享请使用线程安全分配器；`receive` / `finish` 的结果分配器仅在调用任务上使用，任务局部结果分配器可以是非线程安全的，但不得与传输分配器共用。分配返回结果失败时，已缓冲槽位会保留以便重试；回调侧分配失败会取消 RPC。
- **关闭与唤醒：** `Client.shutdown` / `deinit` 会唤醒等待者。流句柄可比 `Client` 存活更久，但必须在所属分配器与 I/O 运行时销毁前释放（先 join 所有使用该流的任务）。

## 5. 完整可运行示例

仓库提供以下 `zio` 异步示例（`-Dzio=true` 仅用于在 grpc-lite 仓库自身内开启 `zio` 测试与示例；下游项目导入 `grpc_lite_async` 无需传递该选项）：

- [`examples/zio_typed.zig`](../../examples/zio_typed.zig) — 单执行器上运行完整类型化服务端与客户端，覆盖 Unary 错误映射与全部三种流式模式及 `gzip` 压缩：`mise run example-zio-typed`
- [`examples/zio_unary_client.zig`](../../examples/zio_unary_client.zig) — 并发 Unary 调用与任务取消：`zig build run-zio-unary -Dzio=true`
- [`examples/zio_stream_client.zig`](../../examples/zio_stream_client.zig) — 独立双向流客户端：`zig build run-zio-stream -Dzio=true`
- 单执行器异步服务端：`zig build run-zio-server -Dzio=true`

维护验证与 `grpc-go` 任务式异步互操作命令：`mise run test-async`、`mise run test-consumer-async`、`mise run interop-async`、`mise run interop-async-tls`（见[官方互操作矩阵](../../tests/official/README.md#task-handler-interoperability)）。

## 下一步

- 在[服务端配置](servers.zh.md)了解底层多 Reactor 调度与连接上限。
- 了解[元数据、状态码与压缩](metadata-and-status.zh.md)或配置 [TLS 与 mTLS](tls.zh.md)。
- 在[资源限制](../operations/resource-limits.zh.md)与[指标与调优](../operations/tuning-and-snapshots.zh.md)中规划资源配额与监控指标。

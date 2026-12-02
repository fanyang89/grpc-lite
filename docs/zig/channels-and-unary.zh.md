---
title: 一般调用（Unary 与 Channel）
description: 通过 Channel 连接到服务端并发起阻塞或异步 Unary 调用，配置主机名解析、超时、取消与断线重连。
---

# 一般调用（Unary 与 Channel）

Unary（单次请求-响应）是最常用的 gRPC 调用方式：客户端发送一条请求，服务端返回一条响应。`Channel` 负责管理到目标地址的持久 HTTP/2 连接，并调度客户端的所有 Unary 与流式调用。

## 1. 发起一次阻塞式 Unary 调用

常规应用使用类型化客户端 `ServiceClient`（参考 [`examples/echo_client.zig`](../../examples/echo_client.zig)）：

```zig
const std = @import("std");
const demo = @import("demo_proto");
const grpc = @import("grpc_lite");
const grpc_pb = @import("grpc_lite_protobuf");

const EchoApi = demo.EchoService(void, error{});

var channel = try grpc.Channel.init(allocator, "127.0.0.1:50051", .{});
defer channel.deinit();

var client = grpc_pb.ServiceClient(EchoApi).init(&channel);
var result = try client.callUnary(
    allocator,
    "Echo",
    demo.EchoRequest{ .message = "hello" },
    .{ .timeout_ns = 5 * std.time.ns_per_s },
);
defer result.deinit();

if (!result.raw.status.isOk()) return error.RpcFailed;
std.debug.print("response: {s}\n", .{result.response.?.message});
```

如果不使用 Protobuf 代码生成（`.protobuf = false`），直接调用 `channel.callUnary` 传入完整方法路径与原始字节即可：

```zig
var result = try channel.callUnary(
    allocator,
    "/demo.EchoService/Echo",
    protobuf_wire_bytes,
    .{ .timeout_ns = 5 * std.time.ns_per_s },
);
defer result.deinit();
```

- 远端返回的非 OK 状态会封装在结果对象中（`result.raw.status` 或 `result.status`）；Zig `error` 仅表示本地参数校验、内存分配、超限拒绝或取消失败。
- 每个 `CallResult` 通过传入 `callUnary` 的结果分配器持有载荷、状态消息与响应元数据，必须成对调用 `defer result.deinit()` 释放。
- 多线程共用同一个结果分配器时，调用方必须自行做线程同步；若结果分配器非线程安全，在 `Channel` 活跃期间不得与 `Channel` 底层分配器共用同一实例。

## 2. 设置超时与主动取消

通过 `CallOptions.timeout_ns` 设置单次调用的截止时间（Deadline）；需要主动中止尚未完成的调用时，传入一次性的 `grpc.Cancellation`（类型化与原生 `callUnary` / `callUnaryAsync` 均支持）：

```zig
var cancellation = try grpc.Cancellation.init(allocator);
defer cancellation.deinit();

try channel.callUnaryAsync("/demo.EchoService/Echo", protobuf_wire_bytes, .{
    .timeout_ns = 5 * std.time.ns_per_s,
    .cancellation = &cancellation,
}, callbacks);

cancellation.cancel(); // 线程安全且幂等，也可在其他线程调用。
```

- `cancel()` 仅请求中止而不阻塞等待结束；`deinit()` 仅释放句柄所有权，不会自动发起取消。
- 同一个 `Cancellation` 对象不能跨调用复用。
- 关于跨线程分配器生命周期，以及取消、超时与正常响应并发时的仲裁规则，详见 [Zig Unary 调用取消契约](../compatibility.zh.md#zig-unary-调用取消契约)。

## 3. 事件驱动异步调用（`callUnaryAsync`）

若不希望阻塞调用线程，可使用 `callUnaryAsync` 在请求完成后接收回调（若希望用顺序代码写法代替回调，请改用[异步 RPC（`std.Io` / `zio`）](task-based.zh.md)）：

```zig
try channel.callUnaryAsync(
    "/demo.EchoService/Echo",
    protobuf_wire_bytes,
    .{ .timeout_ns = 5 * std.time.ns_per_s },
    .{ .context = &state, .on_complete = State.onComplete },
);
```

- 请求字节在 `callUnaryAsync` 返回前即完成拷贝，调用返回后无需保留输入切片。
- 若函数返回成功，保证严格触发**一次** `on_complete` 回调；若参数校验、内存分配、Channel 不可用或通知失败，会直接返回 Zig 错误且不触发回调。
- `on_complete` 运行在传输事件循环线程上，**严禁在回调中阻塞或调用 `Channel.deinit`**；载荷、状态与元数据仅在回调返回前借用有效。
- `Channel.deinit` 会等待所有已受理的异步回调完成后再释放连接与内存。

## Runtime 与 Channel

连接主机名（如 `api.example.com:50051`）时，客户端通过 **c-ares** 在事件循环上异步解析 DNS，并采用 Happy Eyeballs 交替尝试 IPv4 与 IPv6 候选地址。连接主机名必须在应用创建其他线程**之前**初始化 `Runtime`，并保持其生命周期长于所有引用它的 `Channel`：

```zig
const grpc = @import("grpc_lite");

var runtime = try grpc.Runtime.init();
defer runtime.deinit();

var channel = try grpc.Channel.init(allocator, "api.example.com:50051", .{
    .runtime = &runtime,
    .reconnect = .{ .allow_initial_offline = true },
});
defer channel.deinit();
```

IPv4 与带方括号的 IPv6 字面量（如 `[::1]:50051`）无需传入 `Runtime`。

### 断线重连与并发销毁

- **重连退避：** 遵循 gRPC 默认策略：初始延迟 1 秒、1.6 倍指数退避、上限 120 秒、20% 随机抖动；建连成功后重置退避。连接恢复**不会重放**可能已到达服务端的 RPC。
- **并发调用与关闭：** `Channel.callUnary` 支持多线程并发调用。可在调用活跃时执行 `Channel.shutdown` 停止接收新请求，但在调用 `Channel.deinit` 前必须等待所有调用线程退出。`Channel` 会串行化访问传入 `Channel.init` 的分配器。

## 进阶：配额上限与响应头限制

- **Unary 配额上限：** 每条 `Channel` 默认限制同时保留的 Unary 调用数与请求总字节数（`max_calls = 4096`、`max_request_bytes = 64 MiB`）。超出配额时立即返回 `error.UnaryAdmissionRejected` 且不触发回调，可通过 `channel.unaryAdmissionStats()` 读取当前统计。
- **响应头列表上限：** `max_response_header_list_size` 默认为 `65536`（必须非零）。HTTP/2 协议设置按单个 header list 宣告，grpc-lite 按单次 RPC 累计统计所有初始 headers 与 trailers（每条解码后的物理字段按 `name.len + value.len + 32` 字节计费）。超限响应头块会被完整丢弃且仅使该 RPC 以 `RESOURCE_EXHAUSTED` 结束，底层连接仍可继续复用。

相关配额配置与所有权边界详见[资源限制](../operations/resource-limits.zh.md)。

## 下一步

- 需要在一个 RPC 内发送或接收多条消息，前往[流式调用](streaming.zh.md)。
- 希望在 `std.Io` / `zio` 任务中用顺序写法发起异步调用，查看[异步 RPC（`std.Io` / `zio`）](task-based.zh.md)。
- 需要搭建或调优服务端，查看[服务端配置](servers.zh.md)。

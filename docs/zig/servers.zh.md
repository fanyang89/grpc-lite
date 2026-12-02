---
title: 服务端
description: 配置多 Reactor Zig 服务端、默认连接与超时上限、Deadline 检查与优雅关闭。
---

# 服务端

`grpc.Server` 负责监听 HTTP/2 gRPC 连接，将已注册的 Unary 与流式处理器分发到一个或多个 Linux Reactor 线程执行，并默认启用有界的连接数与流并发数上限。

## 1. 启动多 Reactor 服务端

以下为结合类型化服务注册的典型配置（底层原始注册示例见 [`examples/echo_server.zig`](../../examples/echo_server.zig)）：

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

如果不使用 Protobuf 代码生成（`.protobuf = false`），可直接注册原生 Unary 或流式处理器：

```zig
try server.registerUnary(
    "/demo.EchoService/Echo",
    grpc.UnaryHandler.bind(EchoService, &service, EchoService.echo),
);
```

## 2. Reactor 与线程模型

- `reactor_count` 默认为 `1`。增大该值会创建多个独立的 Linux Reactor 线程，各自拥有独立的监听器、HTTP/2 会话、连接状态、超时堆与写缓冲池。
- 多个监听器通过 `SO_REUSEPORT` 共享同一端口。每条被接受的 TCP 连接及其上的所有 HTTP/2 流均固定绑定到同一个 Reactor，因此压测或生产多核扩展需要多条连接或多条 `Channel`。
- 每个 Reactor 使用局部分配器管理连接与流状态；页补充、大块分配、协调器状态、`std.Io.Threaded`、TLS 配置及跨线程流命令会通过受串行化保护的包装器访问传入 `Server.init` 的底层分配器，因此该底层分配器本身可以是非线程安全的。
- `ServerContext` 中提供的分配器属于 Reactor 局部，**仅在当前回调期间有效**。回调可能跨 Reactor 并发执行且严禁阻塞，处理器共享的应用状态与分配器必须线程安全。

## 3. 默认连接、流与超时上限

服务端默认对连接、并发流与超时设置上限，以下四项均必须为非零值（不支持用 `0` 或特殊值表示「不限制」或「禁用」）：

| 选项 | 默认值 | 行为说明 |
| --- | --- | --- |
| `max_connections` | `1024` | 跨所有 Reactor 的总连接数上限。初始化中、优雅关闭中以及异步关闭中的连接在最终销毁前均占用一个槽位。 |
| `max_concurrent_streams_per_connection` | `100` | 原样作为 HTTP/2 `SETTINGS_MAX_CONCURRENT_STREAMS` 宣告。对端确认前超出上限的流以 `REFUSED_STREAM` 重置；确认后超限属于 HTTP/2 协议错误并触发 `GOAWAY`。 |
| `cleartext_preface_timeout_ns` | `10s` | 接收完整客户端 preface 与首个非 ACK `SETTINGS` 帧的绝对截止时间。分片或慢速写入不会刷新该计时。 |
| `connection_idle_timeout_ns` | `5m` | 连续**没有活跃入站 RPC 流**的最大空闲时长。`PING`、`SETTINGS` 与普通读写均不刷新空闲计时；只要存在任意活跃的 Unary 或流式 RPC，空闲计时即解除，直至最后一个流关闭后重新开始。空闲到期后发送 `GOAWAY(NO_ERROR)` 并优雅关闭。 |

## 4. Deadline 检查与优雅关闭

- **处理器 Deadline：** 处理器可通过 `ServerContext` 的 `hasDeadline()`、`remainingTimeNs()` 与 `isDeadlineExceeded()` 检查超时。处理器**不会**在超时瞬间被强制打断；若超时后才提交响应，传输层会自动将其替换为 `DEADLINE_EXCEEDED`。
- **优雅关闭：** 调用 `server.shutdownGracefully(timeout_ns)` 会立即停止接收新请求、向活跃连接发送 `GOAWAY`，并最多等待 `timeout_ns` 让在途 RPC 完成；超时后强制关闭剩余连接。在调用 `server.deinit()` 之前必须先调用 `server.wait()`，并在销毁 `Server` 前释放所有保留的 `ServerCall`（参见[流式调用](streaming.zh.md)）。
- **任务友好生命周期：** 原生 `Server` 可使用 `grpc.Server.initIo`，使启动与关闭清理等待通过 `std.Io` 挂起。

## 5. 日志、指标与生产配套

在服务端开发场景下，grpc-lite 内置了开箱即用的生产配套能力，无需再单独拼装日志库、指标采集或内存剖析工具：

- **异步全局日志（`grpc.log`）：** 基于 `nanozlog` 的后台异步标准错误日志，输出微秒级时间戳与线程 ID，提供 `err`、`warn`、`info`、`debug`、`trace` 五个级别，并支持运行期原子热切换 `info` / `debug`。
- **服务端生命周期日志回调（`ServerOptions.logger`）：** 通过 `grpc.Logger` 接收传输层内部错误、警告与状态日志。
- **实时运行指标（`server.operationalStats()`）：** 无锁读取当前活跃连接数、活跃流数、队列深度与握手拒绝计数，配合[指标与调优](../operations/tuning-and-snapshots.zh.md)制定扩缩容与并发上限策略。
- **低开销硬件时钟（`fast_clock`）：** `Server` 启动时自动预热 `libcpucycles` 硬件周期计数器，为超时检查与连接计时提供低开销纳秒时钟，并按 100 ms 自动向系统单调时钟校准或安全回退；详见 [tcmalloc 与性能剖析](../operations/profiling.zh.md)。
- **内存与性能剖析（`tcmalloc` / `gperftools`）：** 编译期传入 `-Dgperftools=true` 与 `-Dtcmalloc=true`，即可接入高性能线程缓存分配器、CPU 剖析、堆剖析与内存采样；详见 [tcmalloc 与性能剖析](../operations/profiling.zh.md)。

以下示例演示如何初始化并使用异步全局日志 `grpc.log`：

```zig
try grpc.log.initGlobal(allocator, io, false); // false = info，true = debug
defer grpc.log.deinitGlobal(allocator);

grpc.log.info(@src(), "server listening on port {d}", .{listen_port});

// 运行期无锁原子热切换级别（开启 .debug 后输出源码文件与行号）
grpc.log.setRuntimeLevel(.debug);
grpc.log.debug(@src(), "active streams: {d}", .{stats.active_streams});
```

## 下一步

- 使用[异步 RPC（`std.Io` / `zio`）](task-based.zh.md)将处理器运行为可取消的顺序任务。
- 在 [TLS 与 mTLS](tls.zh.md) 中配置传输加密与双向认证。
- 在[指标与调优](../operations/tuning-and-snapshots.zh.md)中查看服务端指标与关闭计数。

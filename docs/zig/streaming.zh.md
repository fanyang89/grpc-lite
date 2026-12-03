---
title: 流式调用
description: 客户端流、服务端流与双向流的事件驱动用法、双向背压、半关闭、取消与服务端 ServerCall。
---

# 流式调用

当单个 RPC 需要连续发送或接收多条消息时（客户端流、服务端流或双向流），使用流式接口。grpc-lite 的原生传输层采用**事件回调**驱动全双工流式传输，并在发送与接收两个方向分别执行有界队列与背压（下游消费不过来时自动或显式要求上游降速）。如果偏好写顺序式的 `send()` / `receive()` 循环而非事件回调，可直接使用[异步 RPC（`std.Io` / `zio`）](task-based.zh.md)。

## 1. 客户端流式调用

使用类型化客户端 `ServiceClient`（参考 [Protobuf 与代码生成](protobuf.zh.md)）即可发起客户端流、服务端流或双向流：

```zig
const StreamingApi = demo.StreamingEchoService(AppState, AppError);
var client = grpc_pb.ServiceClient(StreamingApi).init(&channel);

var call = try client.openStream(callback_allocator, "Chat", .{}, callbacks);
defer call.deinit();

try call.send(send_allocator, demo.EchoRequest{ .message = "hello" }, .{});
try call.closeSend(); // 半关闭：仅结束客户端发送方向，仍可继续接收服务端响应。
```

若不使用 Protobuf 代码生成（`.protobuf = false`），直接调用 `channel.openStream("/package.Service/Method", .{}, callbacks)` 并通过 `call.send(protobuf_wire_bytes, .{})` 收发原始字节即可。

### 客户端常用操作

| 操作 | 说明 |
| --- | --- |
| `send(...)` | 拷贝并将单条消息写入有界出站队列；队列满时返回 `error.WouldBlock`。 |
| `closeSend()` | **半关闭**本地发送方向（待已入队消息发完后发出）；响应接收方向仍保持开启。 |
| `resumeReceive()` | 恢复此前在 `on_message` 中返回 `.pause` 暂停的入站消息投递。 |
| `cancel()` | 立即终止发送与接收两个方向的传输。 |
| `deinit()` | 释放应用持有的 `ClientStream` 句柄；对活跃流调用 `deinit()` 会取消该流并屏蔽后续回调。 |

## 2. 双向背压与回调约束

客户端与服务端的原生流回调共用同一套事件驱动约束：

- **回调不能阻塞：** 所有回调均运行在传输事件循环线程上。耗时操作、磁盘或下游网络 I/O 必须移交到应用工作线程处理。
- **发送方向背压：** 有界出站队列满时，`send()` 返回 `error.WouldBlock`。此时不要自旋轮询，应保留未发出的消息并等待 `on_writable` 回调触发后再重试。
- **接收方向背压：** 处理不过来时，在 `on_message` 回调中返回 `.pause` 可暂停入站投递并延迟释放 HTTP/2 流控信用；准备好读取后续消息时调用 `resumeReceive()` 恢复投递。
- **借用句柄与自有句柄：** 传入回调的视图句柄由运行时借出，不要在回调内部销毁；应用只应对 `openStream` 返回的自有 `ClientStream` 句柄调用 `deinit()`。

## 3. 服务端流与跨线程处理（`ServerStream` 与 `ServerCall`）

使用 `server.registerStream` 注册原生流式处理器。若响应可立即同步构造，可在回调中直接回复；若需要跨线程异步处理，必须在回调内调用 `stream.retain()` 获取拥有所有权的 `ServerCall`：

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

使用原生服务端流时需遵守以下所有权与控制规则：

- **借用 `ServerStream` 与拥有所有权的 `ServerCall`：** `ServerStream` 仅在当前回调期间有效，不要跨回调保存或传递给工作线程。跨线程处理时必须使用 `stream.retain()` 保留 `ServerCall`，在 `Server.deinit()` 前释放所有 `ServerCall` 克隆句柄，并将 `CallClosed` 视为调用已结束。`on_terminal` 每个调用仅触发一次，作为最终回调。
- **命令存储与延迟初始元数据：** `send`、`finish`、`sendInitialMetadata` 与 `resumeReceive` 会将命令数据拷贝进有界共享存储。若处理器需要在 `on_start` 之外再决定初始元数据，配置 `receive_initially_paused = true` 与 `initial_metadata_mode = .explicit`。
- **紧急终止（`ServerCall.abort()`）：** 当为已保留的 `ServerCall` 拷贝或入队响应命令失败时，调用 `ServerCall.abort()` 发起无分配、线程安全的紧急终止。Reactor 会发送不带状态 trailers 的 `RST_STREAM(INTERNAL_ERROR)`；若 `nghttp2` 无法分配重置命令，grpc-lite 会关闭整条连接以完成本地清理。

## 4. 进阶：流式配额与窗口校验

- **流式配额上限：** 每条 `Channel` 维护独立的流式配额（默认 `max_streams = 1024`、`max_buffer_bytes = 1 GiB`）。预算耗尽时 `openStream` 返回 `error.StreamAdmissionRejected` 且不触发回调。由于配额在流句柄与传输所有权均释放后才归还，请及时对已结束的流调用 `ClientStream.deinit()`。详见[资源限制](../operations/resource-limits.zh.md)。
- **入站缓冲与流窗口要求：** 单流入站缓冲容量必须大于或等于所宣告的 HTTP/2 初始流窗口（例如调小单流容量搭配大默认窗口会导致校验失败），且每方向容量至少需满足 `max_message_size + 5`。

## 5. 完整可运行示例

仓库内置了单进程原生流式生命周期示例 [`examples/streaming_lifecycle.zig`](../../examples/streaming_lifecycle.zig)，无需 `.proto` 或外部依赖即可运行，覆盖三种典型场景：

- **`normal`：** 演示半关闭、`send()` 队列满返回 `WouldBlock` 并在 `on_writable` 无轮询重试、优雅关闭与句柄释放后配额占用归零。
- **`interrupt`：** 演示在活跃流期间由客户端主动 `cancel()` 中断传输，验证客户端收到 `CANCELLED`、服务端收到 `peer_cancelled`。
- **`pre_handler_failure`：** 演示调用未注册方法时直接返回 `UNIMPLEMENTED`，未启动服务端处理器且清理后配额占用归零。

运行命令（需要 Linux 和 IPv4 回环；如需强制使用 epoll，在 Zig 构建选项中添加 `-Dio_uring=false`）：

```bash
# 运行完整有界生命周期测试（带超时保护）
mise run test-streaming-lifecycle

# 或单独运行某一种场景
zig build run-streaming-lifecycle -Dprotobuf=false -- normal
zig build run-streaming-lifecycle -Dprotobuf=false -- interrupt
zig build run-streaming-lifecycle -Dprotobuf=false -- pre_handler_failure
```

冒烟测试脚本见 [`tests/run_streaming_lifecycle.sh`](../../tests/run_streaming_lifecycle.sh)。

## 下一步

- 如果希望用顺序式 `send()` / `receive()` 代码代替回调与背压状态机，前往[异步 RPC（`std.Io` / `zio`）](task-based.zh.md)。
- 查看[服务端配置](servers.zh.md)，了解多 Reactor 调度、并发限制与优雅关闭。
- 查看[元数据、状态码与压缩](metadata-and-status.zh.md)了解逐消息 `gzip` 压缩写法。

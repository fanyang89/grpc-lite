---
title: 元数据、状态码与压缩
description: 读写 ASCII 与二进制（-bin）元数据、检查 gRPC 状态码、UTF-8 状态消息以及逐消息选择 gzip 压缩。
---

# 元数据、状态码与压缩

grpc-lite 原生支持 ASCII 与二进制（`-bin`）元数据，完整保留百分号编码的 UTF-8 状态消息，并允许按单条消息独立开启 `gzip` 压缩。

## 1. 读写元数据（Metadata）

在服务端处理器中，可通过 `ServerContext` 读取请求元数据并附加初始（Initial）或尾部（Trailing）元数据（参考 [`examples/echo_server.zig`](../../examples/echo_server.zig)）：

```zig
fn configureContext(_: *EchoService, context: *grpc.ServerContext) !void {
    try context.addInitialMetadata("x-grpc-lite-service", "demo.EchoService");
    try context.addTrailingMetadata("x-grpc-lite-method", "Echo");
    if (context.request_metadata.getFirst("x-consumer")) |value| {
        try context.addInitialMetadata("x-consumer-seen", value);
    }
}
```

流式服务端还可通过 `ServerCall.sendInitialMetadata` 与 `finish` 附加元数据。Metadata 键名遵循小写 HTTP/2 Header 语法，值分两类规则处理：

- **ASCII 元数据：** 出站值必须为可见 ASCII 字符；入站中格式无效的 ASCII 字段会被丢弃，不会导致整个 RPC 失败。
- **二进制（`-bin`）元数据：** 在 Zig API 中以原始字节表示。网络传输时，grpc-lite 发送标准补齐的 Base64，同时兼容接收补齐、未补齐以及逗号拼接的 Base64 值，仅当编码损坏时使当前 RPC 失败。

生命周期边界：阻塞式 `CallResult` 与异步 `StreamResult` 中返回的响应元数据归属于对应的结果对象，并在 `result.deinit()` 时释放；原生异步 Unary 回调或原生流回调中传入的元数据仅在回调返回前借用有效。

## 2. 状态码与状态消息

在客户端检查 RPC 返回状态（参考 [`examples/echo_client.zig`](../../examples/echo_client.zig)）：

```zig
if (!result.raw.status.isOk()) {
    std.debug.print("RPC failed: {t}: {s}\n", .{
        result.raw.status.code,
        result.raw.status.message,
    });
    return error.RpcFailed;
}
```

- 每次完成的 RPC 都会产出包含标准 gRPC `StatusCode` 与 UTF-8 消息切片的 `grpc.Status`。
- 非 OK 状态消息遵循 gRPC HTTP/2 规范以百分号编码保留 UTF-8 字节（已通过官方 `grpc-go` 的 `special_status_message` 互操作测试）。
- 远端非 OK 状态放在结果对象中返回；Zig 错误联合类型仅用于表示本地参数校验、内存分配、超限拒绝或取消失败。

## 3. 按单条消息开启 `gzip` 压缩

grpc-lite 仅支持 **`identity`**（不压缩）与 **`gzip`** 两种压缩方式，可在初始元数据或逐条流消息中独立指定：

```zig
// 在任务式流处理器中，为响应流默认协商 gzip 并逐条压缩发送：
try call.sendInitialMetadata(&.{}, .gzip);
try call.send(allocator, .{ .message = request.value.message }, .{ .compression = .gzip });
```

在原生流回调中也只需在 `StreamSendOptions` 传入 `.compression = .gzip`（或 `.identity`）。需要注意两项性能与配额边界：

- 压缩仅减小网络传输字节数，**不会**减少 Unary 配额的逻辑字节计费（`unary_admission` 按未压缩载荷长度计算）。
- 解压入站 `gzip` 消息会额外分配解压后载荷存储，无法像 `identity` Unary 载荷那样直接零拷贝借用接收缓冲。计费边界详见[资源限制](../operations/resource-limits.zh.md)。

## 下一步

- 在[一般调用（Unary 与 Channel）](channels-and-unary.zh.md)了解响应头列表大小限制如何作用于元数据。
- 在[异步 RPC（`std.Io` / `zio`）](task-based.zh.md)查看带 `gzip` 压缩和错误映射的完整示例。
- 在[指标与调优](../operations/tuning-and-snapshots.zh.md)对比压缩与未压缩消息的队列计费差异。

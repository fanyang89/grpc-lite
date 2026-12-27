---
title: 兼容性与能力边界
description: 支持的平台、协议范围、集成边界以及 Zig Unary 调用取消语义。
---

# 兼容性与能力边界

grpc-lite 聚焦可与官方实现互通的精选 gRPC 子集，而非覆盖上游 gRPC 的全部特性。本页列明受支持的平台与能力、明确排除的功能，以及 Zig Unary 调用的取消语义。

## 平台与网络栈

grpc-lite 支持 **Linux x86_64 与 ARM64**。传输层在首次使用时探测 `io_uring`。如果内核缺少所需操作，或沙箱禁止访问，同一二进制会自动使用 epoll。进程中的客户端和服务端共用该选择。省略该选项或指定 `-Dio_uring=auto` 即使用上述行为。`-Dio_uring=false` 跳过探测，固定使用 epoll；`-Dio_uring=true` 强制使用 io_uring，不回退。此前发布的 C 包仍遵循原有要求。

- **DNS 与 IPv6：** 客户端使用 c-ares 在事件循环上异步解析 IPv4（`A`）与 IPv6（`AAAA`）候选地址，同时也接受 IPv4 字面量与带方括号的 IPv6 字面量（例如 `[::1]:50051`）。
- **Happy Eyeballs：** DNS 解析返回后，客户端交替尝试两个地址族，每隔 250 ms 启动下一个 TCP 连接尝试（若前一尝试失败则立即启动下一个），并取消其余未完成尝试。只有最先建连成功的连接会进入 TLS 握手或发送 RPC。
- **服务端监听：** 服务端接受不带方括号的 IPv6 地址（例如 `::1`），并启用 `IPV6_V6ONLY=1`（IPv6 监听器不接受 IPv4 连接）。

## 能力支持矩阵

| 能力 | 支持状态 | 说明 |
| --- | --- | --- |
| Unary、客户端流、服务端流、双向流 | 支持 | 原生 Zig、类型化 Zig、`std.Io` 任务接口及精选同步 C++ 接口 |
| Metadata、Deadlines、`gzip` / `identity`、优雅关闭 | 支持 | 保留百分号编码的 UTF-8 状态消息；接受补齐、未补齐及逗号拼接的 `-bin` 元数据 |
| 显式取消 | 支持 | Zig Unary 调用使用 `Cancellation`，流式调用使用 `cancel()`。C ABI 1.10 新增 `grpc_lite_channel_call_unary_with_cancellation`，同步 C++ 调用使用 `ClientContext::TryCancel()`。 |
| TLS 1.2+ 与强制 ALPN `h2` | 仅原生 Zig | 可选系统 OpenSSL（3.5+ / 4.x）或固定版本 mbedTLS（`3.6.6`），需显式提供 PEM 根证书 |
| mTLS | 仅原生 Zig | 客户端 PEM 身份与服务端强制客户端证书校验，使用显式可信 CA |
| 转译 C 发布包 | Linux x86_64 / ARM64 明文 | 使用方无需安装 Zig；该发布包仅支持明文 |
| 断线重连与 `GOAWAY` 替换 | 支持 | 建立新连接后**不会**重放已提交的 RPC |

### 明确不支持的功能

应用需结合自身 RPC 语义显式决定是否重试。以下功能不在支持范围内：

- 自动 RPC 重试策略、对冲请求（hedging）与可缓存 Unary `GET` 请求
- Service config、客户端负载均衡与 xDS / ORCA / ALTS / 云厂商凭据
- 服务反射（Reflection）与 gRPC 健康检查服务
- 拦截器（Interceptors）与中间件层
- IPv6 Zone ID 与双栈单套接字监听
- 动态 TLS 凭据轮换与基于对端身份的逐 RPC 授权

### C 与 C++ 兼容边界

- C ABI 是 **grpc-lite 独立设计的 ABI**，并非 `grpc-core` 的 ABI。
- 类 `grpcpp` 的 C++ 兼容层仅对选定同步子集提供**源码兼容**，不承诺二进制 ABI 兼容，也不支持官方生成的服务绑定代码、`CompletionQueue` 或 callback / reactor 接口。
- 类型化 C++ 服务依赖应用自带的官方 Protobuf 运行时，以及由 `protoc-gen-grpc_lite_cpp` 重新生成的服务绑定代码。
- 不会安装任何替代性 `absl/*` 头文件。

## 互操作性验证

互操作性持续通过官方 **grpc-go** 对端与公开 HTTP/2 帧测试工具验证，覆盖 `empty_unary`、`large_unary`、`special_status_message`、`unimplemented_method`、`unimplemented_service`、压缩 Unary 调用、全部流式模式、`rpc_soak`、`channel_soak`，以及 TLS ALPN、最低协议版本与禁用加密套件等用例。这些验证表明上述精选子集可与官方实现互通，但不代表支持所有上游 gRPC 特性。

## Zig Unary 调用取消契约

通过 `CallOptions.cancellation` 向 `Channel.callUnary` 或 `Channel.callUnaryAsync` 传入一次性 `grpc.Cancellation`（类型化 Zig Unary 适配器会原样传递该选项）。未设置该选项的调用行为保持不变。

```zig
var cancellation = try grpc.Cancellation.init(allocator);
defer cancellation.deinit();
try channel.callUnaryAsync("/example.Echo/Unary", request, .{
    .cancellation = &cancellation,
}, callbacks);
cancellation.cancel(); // 也可在其他线程调用。
```

生命周期与竞态规则如下：

- `cancel()` 具有幂等性，且不等待取消完成。在请求提交前取消会阻止发出请求；对已发出的调用执行取消只会重置对应的 HTTP/2 流。
- 取消操作完成前不等待套接字写缓冲释放。即使应用已收到 `cancelled` 结果，传输层仍会保留请求及其配额占用，直至对应 HTTP/2 流彻底退出。
- 传输事件循环统一仲裁取消、超时与响应：**先提交的结束状态胜出**。已受理的异步调用仍保证严格触发一次 `on_complete`；在调用结束后（甚至在 `Channel` 销毁后）调用 `cancel()` 也是安全的。
- 取消不会回滚服务端已产生的业务副作用，也不会强行打断正在执行的同步服务端处理器。
- 禁止复制或跨调用复用同一个 `Cancellation` 对象（复用会触发 `CancellationAlreadyUsed`）；即使入队失败，同一 `Cancellation` 也可能已被标记为已消耗。
- `deinit()` 仅释放句柄所有权，不会发起取消；已受理的调用仍保留内部状态。
- 切勿并发访问正在执行 `deinit()` 的同一 `Cancellation` 对象。其分配器必须支持跨线程释放，并在流彻底退出前保持有效（以 `Channel` 销毁完成作为安全边界）。回调上下文与结果借用规则保持不变。

## 下一步

- 查看[升级指南](operations/upgrading.zh.md)，了解 ABI/API 稳定性边界与导出清单。
- 在 GitHub 查看[官方互操作测试矩阵](../tests/official/README.md)。
- 前往 [Zig 快速开始](zig/getting-started.zh.md) 或 [C 与 C++ 快速开始](c-cpp/getting-started.zh.md) 开始集成。

---
title: 资源限制
description: Unary 与流式配额上限、缓冲区容量、服务端连接上限与所有权边界。
---

# 资源限制

grpc-lite 中的配额限制约束的是**已保留的工作量**，而非进程总内存。配置缓冲区容量只是允许保留字节数的配额上限，并非预先分配内存。队列占用、分配器存储与进程 RSS 是完全不同的度量指标。

## 客户端配额限制

每条 `Channel` 维护相互独立的 Unary 与流式配额：

| 预算类别 | 默认值 | 释放时机 |
| --- | --- | --- |
| 保留的 Unary 调用 | `4096` 次调用、`64 MiB` 逻辑请求字节 | 回调返回或阻塞结果拷贝完成后，操作存储释放时 |
| 保留的流 | `1024` 条流、`1 GiB` 配置入站 + 出站总容量 | 应用所有权与传输所有权**均**结束时 |

### Unary 配额详情

- **配置选项：** `unary_admission.max_calls`（`4096`）与 `unary_admission.max_request_bytes`（`64 * 1024 * 1024`），均必须非零。在 C 与 C++（ABI 1.7+）中，`grpc_lite_channel_options` / `grpc_lite::ChannelOptions` 暴露 `max_unary_calls` 与 `max_unary_request_bytes`。
- **逻辑计费：** 按「方法路径字节数 + 5 字节帧头 + 未压缩载荷 + 原始元数据键值长度」计算。压缩不会减少这一计费；该计费也不包含响应存储、压缩工作区、分配器开销与流式调用。独立持有的阻塞 `CallResult` 可在配额释放后继续存活；而在回调内发起的后续调用，在原回调返回前会与当前调用同时占用配额。
- **配额保留与拒绝：** 在拷贝或压缩请求前即保留配额，覆盖构建、重连等待与在途过程直到操作存储释放；若分配或校验失败则会回滚保留。
  - **Zig：** 配额耗尽立即返回 `error.UnaryAdmissionRejected`；被拒的异步调用不会触发 `on_complete`。可通过 `channel.unaryAdmissionStats()` 读取 `{ retained_calls, retained_request_bytes, rejected_calls }`。
  - **C 与 C++：** 配额耗尽返回带有 gRPC `RESOURCE_EXHAUSTED` 状态的结果（而非 C API 错误）。通过 `grpc_lite_channel_get_unary_admission_stats` 或 `Channel::GetUnaryAdmissionStats` 查询。

### 流式配额详情

- **配置选项：** `stream_admission.max_streams`（`1024`）与 `stream_admission.max_buffer_bytes`（`1024 * 1024 * 1024`），均必须非零。C 与 C++（ABI 1.8+）的 `ChannelOptions` 暴露 `max_streams` 与 `max_stream_buffer_bytes`。
- **容量计算：** 在分配流之前，`openStream` 会占用 1 个槽位以及对应流的 `max_inbound_buffer_size` 与 `max_outbound_buffer_size` 之和（不会预先分配缓冲区）。按默认双向各 `8 MiB`（共 `16 MiB`）计算，`1 GiB` 预算每条 `Channel` **最多允许 64 条保留流**。如需更高流并发度，请调小单流容量或调大 `Channel` 预算。
- **生命周期与拒绝：** 结束状态、半关闭与 `Channel` 销毁本身**不会**释放仍由应用持有的流配额。只要流句柄尚存，统计存储就会继续存活，因此务必在销毁底层分配器前先销毁所有流句柄。
  - **Zig：** 配额耗尽返回 `error.StreamAdmissionRejected` 且不触发回调。可通过 `channel.streamAdmissionStats()` 读取 `{ retained_streams, reserved_buffer_bytes, rejected_streams }`。
  - **C 与 C++：** 配额耗尽返回 `GRPC_LITE_ERROR_WOULD_BLOCK`（`grpc_lite::ErrorCode::WouldBlock`），`grpcpp` 兼容层将其映射为 `RESOURCE_EXHAUSTED`。

### 任务适配器（`grpc_lite_async`）槽位

可选的 `grpc_lite_async` 流式适配器每条流额外保留**一个应用侧已解码消息槽位**（最多 `max_message_size` 载荷字节）及拷贝的元数据，并在消费前暂停原始投递。这一槽位叠加在传输容量之上，不计入传输层配额或占用计数器；返回给调用方的独立消息由调用方自行管理。详见[异步 RPC（`std.Io` / `zio`）](../zig/task-based.zh.md#缓冲分配与所有权)。

## 缓冲区与服务端上限

| 限制项 | 默认值 | 作用域 |
| --- | --- | --- |
| 流式单消息大小 | `4 MiB` | 未压缩消息 |
| 入站 / 出站流缓冲容量 | `8 MiB` / `8 MiB` | 每条流的每个方向 |
| Unary 请求 / 响应大小 | `4 MiB` / `4 MiB` | 单次请求或响应 |
| 服务端连接数 | `1024` | 跨所有服务端 Reactor |
| 服务端单连接并发流 | `100` | 每条连接 |
| 明文 preface 超时 | 10 秒 | 绝对初始化截止时间 |
| 空闲超时 | 5 分钟 | 仅在无活跃入站 RPC 流时计时 |

- **背压：** 出站队列满时返回可重试的 `WouldBlock`（等待可写通知）；接收暂停会延迟释放 HTTP/2 流控信用；入站溢出会使该 RPC 以 `RESOURCE_EXHAUSTED` 失败。单流每方向的容量必须至少为 `max_message_size + 5`。
- **套接字批处理与接收缓冲：**
  - 明文服务端会将就绪的 HTTP/2 输出合并为目标 `256 KiB` 的套接字写批次：将待发批次计入写高水位，并在没有更多输出时立即刷出部分批次，不会等待填满缓冲。明文输入初始使用连接内联的 `16 KiB` 缓冲；发生一次满读后，可为连接剩余生命周期分配 `64 KiB` 接收缓冲。
  - 原生 TLS 在其 `64 KiB` 输出队列中合并密文，在队列满、TLS 需要 I/O 或无法再接纳更多 HTTP/2 输出时刷出。写高水位检查在接纳下一块 HTTP/2 数据前，会同时统计已排队套接字字节与缓冲密文（已接纳的数据块仍可能略微超出水位线）。
- **服务端所有权与超时：** 连接槽位在异步关闭至最终销毁期间持续占用。传输层流生命周期的结束独立于应用保留的 `ServerCall` 所有权，因此销毁 `Server` 前必须释放所有保留的 `ServerCall`。活跃 RPC 会解除空闲超时，请使用 RPC Deadline 约束长时间停滞的在途工作。
- **任务服务端（`grpc_lite_async.ServerOptions.max_calls`）：** 默认跨 Reactor `1024`，包含传输终止后仍在退出的处理器；超限请求返回 `RESOURCE_EXHAUSTED`，可通过 `activeCalls()` 查看当前保留数。每个调用在传输计数之外还会占用一个解码入站消息槽位（流式上限为 `transport.stream_limits.max_message_size`，Unary 为 `transport.max_request_size`）与请求元数据副本，Unary 处理器还会在返回前保留请求。任务栈、返回消息、类型化 arena 与业务分配均不在这一计数预算内。

## 内存与所有权

资源配额不包含分配器开销、容器预留余量、元数据与 HPACK、压缩与解码工作区、TLS 与底层依赖分配、应用队列、线程栈以及内核套接字缓冲。增加 `Channel` 数量会成倍增加独立预算，服务端流限制也不构成全局字节上限。

请显式销毁 C 的结果、元数据与流句柄；C++ RAII 会带来自身的字符串、元数据与 Protobuf 存储。回调严禁阻塞传输线程，跨线程服务端工作必须保留拥有所有权的 `ServerCall` 而非借用的 `ServerStream`。队列清空或释放分配后，进程 RSS 不一定会立刻回落。

## 下一步

- 在[指标与调优](tuning-and-snapshots.zh.md)学习通过运行指标观测真实所有权并制定调优实验。
- 在[一般调用（Unary 与 Channel）](../zig/channels-and-unary.zh.md)和[服务端](../zig/servers.zh.md)配置 Zig 端参数。

---
title: 指标与调优
description: 采集 Channel 与 Server 运行指标、核算资源配额并诊断过载问题。
---

# 指标与调优

本运维手册用于观测实时传输所有权、确定部署相关的容量上限以及诊断过载问题；切勿据此直接推算通用的每核流数或进程 RSS 保证。关于配额与所有权边界的基础定义，请参见[资源限制](resource-limits.zh.md)。

## 前置条件与接口可用性

在依赖统计指标前，请确认已部署匹配的头文件与运行时库（升级旧应用时尤其重要）：

| 接口层 | 要求 |
| --- | --- |
| Unary 与流式配额选项及统计 | Zig：`unaryAdmissionStats()` / `streamAdmissionStats()`；C/C++：ABI 1.7（Unary）与 1.8（流式） |
| Zig 运行指标 | `Channel.operationalStats()`（`grpc.ChannelOperationalStats`）与 `Server.operationalStats()`（`grpc.ServerOperationalStats`） |
| C / C++ 运行指标 | 需 ABI **1.9** 头文件**与运行时**；仅限底层 `grpc_lite` 接口（`grpc_lite_channel_get_operational_stats`、`grpc_lite_server_get_operational_stats`、`grpc_lite::Channel::GetOperationalStats`、`grpc_lite::Server::GetOperationalStats`），`grpc::` 兼容层不提供 |
| 有界执行器参考示例 | 无 Zig 构建时将 [`examples/cpp_bounded_executor`](../../examples/cpp_bounded_executor/main.cc) 与同版本转译 C 资产包配对使用 |

若缺少上述接口，请结合配额统计、应用状态计数、连接日志与进程采样进行观测，并将缺失的运行期队列、重连与服务端指标标记为**不可用（unavailable）**而非零值。

## 运行指标接口

指标读取函数不做内存分配、不触发回调，并返回无需销毁的调用方独立值拷贝。

- **并发与所属对象生命周期：** 采样可与常规 RPC、`shutdown` 及 `wait` 并发执行（包括 `wait` 返回之后、对象尚未销毁前）。对 `Channel` 或 `Server` 执行 `deinit`（以及 C++ 移动赋值）要求独占访问：销毁前必须停止并 join 所有采样读取方，即使仍有客户端流句柄存活也是如此。共享的输出结构体需由调用方做好线程同步。
- **初始化与单调性：** 字段从所属对象初始化时归零（建连成功的 `Channel` 在 `init` 返回时可能已出现 `active_connections = 1`），无重置接口。事件计数器在 `maxInt(u64)` 饱和、高水位标记只增不减、局部当前值指标通过匹配加减维护，服务端汇总求和同样会饱和。采样结果**不是**跨字段或跨对象的全局原子事务。

### Zig

通过 `Channel` 与 `Server` 暴露的方法读取当前运行指标与配额统计；若构建时开启了 `.tcmalloc = true`，还可一并读取 `tcmalloc` 堆分配字节数（详见 [tcmalloc 与性能剖析](profiling.zh.md)）：

```zig
const grpc = @import("grpc_lite");

// 1. Channel 与服务端实时运行指标（无锁或轻量值拷贝，无需销毁）
const ch_stats: grpc.ChannelOperationalStats = channel.operationalStats();
const reserved_capacity = ch_stats.stream_admission.reserved_buffer_bytes;
const queued_frames = ch_stats.stream_outbound_bytes;

const srv_stats: grpc.ServerOperationalStats = server.operationalStats();
const active_rpcs = srv_stats.active_rpcs;

// 2. 单独查询客户端 Unary 与流式配额统计
const unary_stats = channel.unaryAdmissionStats();
const stream_stats = channel.streamAdmissionStats();
```

### C（ABI 1.9+）

使用 `GRPC_LITE_CHANNEL_OPERATIONAL_STATS_INIT` / `GRPC_LITE_SERVER_OPERATIONAL_STATS_INIT` 初始化：

```c
#include <grpc_lite/grpc_lite.h>

void sample(grpc_lite_channel *channel, const grpc_lite_server *server) {
  grpc_lite_channel_operational_stats cs =
      GRPC_LITE_CHANNEL_OPERATIONAL_STATS_INIT;
  grpc_lite_server_operational_stats ss =
      GRPC_LITE_SERVER_OPERATIONAL_STATS_INIT;
  grpc_lite_error ce = grpc_lite_channel_get_operational_stats(channel, &cs);
  grpc_lite_error se = grpc_lite_server_get_operational_stats(server, &ss);
  if (ce != GRPC_LITE_OK || se != GRPC_LITE_OK) return;
  /* 将 cs 与 ss 作为独立样本消费，而非跨对象事务。 */
}
```

截短输出结构体必须结束在完整的指标边界上（当前支持的 x86_64 与 ARM64 上，`GRPC_LITE_CHANNEL_OPERATIONAL_STATS_MIN_SIZE` 与 `GRPC_LITE_SERVER_OPERATIONAL_STATS_MIN_SIZE` 均为 16 字节）。接口仅写入结构体内存在的已知指标，同时保留 `struct_size` 与未知尾部字段。传入空输出指针或未对齐到字段边界的尺寸会返回 `GRPC_LITE_ERROR_INVALID_ARGUMENT` 且不写入；所属对象指针为空但输出结构体合法时，接口会将已存在字段清零并返回 `GRPC_LITE_ERROR_INVALID_ARGUMENT`。

### 底层 C++（ABI 1.9+）

```cpp
#include <grpc_lite/grpc_lite.hpp>

void Sample(const grpc_lite::Channel& channel, const grpc_lite::Server& server) {
  grpc_lite::ChannelOperationalStats cs;
  grpc_lite::ServerOperationalStats ss;
  const grpc_lite::Error ce = channel.GetOperationalStats(&cs);
  const grpc_lite::Error se = server.GetOperationalStats(&ss);
  if (!ce.ok() || !se.ok()) return;
  // 将 cs 与 ss 作为独立样本消费，而非跨对象事务。
}
```

空输出指针或空、已移走的所属对象返回 `ErrorCode::InvalidArgument`（包含 `Server`，而非 `InvalidState`）并清空非空输出。C 与 C++ 将 6 个配额字段展平为 `unary_*` 与 `stream_*` 前缀字段（如 `stream_reserved_buffer_bytes`）。

### Channel 运行字段说明

采样复杂度为 O(1)；运行字段在单个统计互斥锁下拷贝，两类配额统计各自独立获取。

| 字段 | 含义与所有权边界 |
| --- | --- |
| `unary_admission` | `UnaryAdmissionStats`：`retained_calls`、`retained_request_bytes`、`rejected_calls`（C/C++ 为 `unary_*`）。 |
| `stream_admission` | `StreamAdmissionStats`：`retained_streams`、`reserved_buffer_bytes`、`rejected_streams`（C/C++ 为 `stream_*`）。 |
| `active_unary_calls`, `active_streams` | 从受理入队或打开到首个结束状态（在回调前递减）；失败的入队/打开与已结束但仍持有的句柄均不计入。 |
| `active_connections` | 可用传输连接（含 `GOAWAY` 优雅关闭中），不含建连、退避与关闭中（至多为 1）。 |
| `pending_unary_calls` | 已受理但在开始提交或提交前结束之前的 Unary 任务，含重连等待中的调用。 |
| `pending_unary_calls_high_water` | `Channel` 生命周期内的排队 Unary 调用峰值。 |
| `stream_inbound_bytes` | 已排队待读的已解码未压缩载荷 + 每消息 5 字节帧计费（不含解码器存储及立即投递回调的载荷）。 |
| `stream_inbound_bytes_high_water` | `Channel` 生命周期内聚合入站队列计费峰值。 |
| `stream_outbound_bytes` | 完整已编码帧字节（含 `gzip` 编码后的字节大小）；部分消费的帧在完全消费或销毁前保留全额计费。 |
| `stream_outbound_bytes_high_water` | `Channel` 生命周期内聚合出站队列计费峰值（非单流峰值之和）。 |
| `socket_write_bytes` | 已持有待写套接字缓冲直到完全发送或丢弃，含在途写操作（启用 TLS 时为密文），不代表对端已接收。 |
| `socket_write_bytes_high_water` | `Channel` 生命周期内聚合套接字写缓冲峰值。 |
| `terminal_ok`, `terminal_cancelled`, `terminal_deadline_exceeded`, `terminal_other` | 每次已受理 Unary 或流式 RPC 互斥记入其中一个结束状态计数（即使回调被抑制）。`terminal_other` 含不可用、资源耗尽与业务失败。 |
| `reconnect_attempts` | 首次 TCP 尝试之后的 TCP 连接提交次数（含后续候选地址）；不含仅 DNS 失败与退避定时器。 |
| `reconnect_successes` | 这些后续 TCP 尝试中成功激活传输的次数。 |
| `reconnect_goaway` | 因 `GOAWAY` 进入优雅关闭的次数。 |
| `reconnect_transport_failure` | 开启重连时可用传输故障触发恢复的次数（与 `reconnect_goaway` 可能重叠）。 |

注意流队列字节指标包含已结束、已分离但仍由应用保留句柄的缓冲区，**因此可能在 `Channel.wait()` 之后依然非零**。

### Server 运行字段说明

采样复杂度为 O(reactors)，无锁读取各 Reactor 独立原子变量，因此结果为**近似值**，而非全局一致视图。

| 字段 | 含义与所有权边界 |
| --- | --- |
| `admitted_connections` | 协调器已接收连接计数：初始化、活跃、优雅关闭及异步关闭中的连接槽位直到最终销毁。 |
| `active_rpcs` | 已插入的入站 HTTP/2 请求流条目（含格式错误或未注册方法的请求）直到传输退出；不含退出后仍持有的 `ServerCall` 控制句柄。 |
| `rejected_connections` | 仅统计因总连接数上限被拒绝的 accept（不含优雅关闭与初始化失败）。 |
| `pre_ack_rejected_streams` | `SETTINGS` ACK 之前的流上限拒绝（`NGHTTP2_ERR_REFUSED_STREAM`）及防御性上限保护；通用 ACK 后协议拒流不可观测且未计入。 |
| `streaming_outbound_reserved_bytes` | 剩余已编码流式帧字节（含跨线程队列中的发送命令）。部分消费会扣减这一指标；不含 Unary 响应与临时编码。 |
| `streaming_outbound_reserved_bytes_high_water_sum` | 各 Reactor 生命周期出站配额保留峰值之和（非真实全局峰值）。 |
| `socket_queued_write_bytes` | 已持有待写套接字缓冲直到完成或丢弃（启用 TLS 时为密文）；不含 nghttp2 与 TLS 内部待处理数据。 |
| `socket_queued_write_bytes_high_water_sum` | 各 Reactor 生命周期套接字写缓冲峰值之和。 |
| `close_peer_transport` | 读写传输失败或 TLS 对端 EOF。 |
| `close_protocol_local` | 协议或本地错误，或 nghttp2 会话终止（含 TLS 握手超时）。 |
| `close_preface_timeout` | 明文 preface 绝对超时。 |
| `close_idle_timeout` | 空闲超时关闭（含 `GOAWAY` 写完或超时强制关闭路径）。 |
| `close_graceful_drain` | 优雅关闭完成后的连接关闭。 |
| `close_forced_shutdown` | 立即关闭或优雅关闭超时。 |

关闭计数对每个已占用连接槽位的连接对象互斥计数：首次有效关闭发起时锁定原因，并在最终对象销毁时累加一次。

### 内存范围警告

两类运行指标均不度量或限制进程总堆内存或 RSS。未计入部分包括容器预留余量、解码器、元数据与 HPACK 存储、压缩临时缓冲、TLS 与依赖库内部分配、内核缓冲、分配器开销与缓存以及应用拷贝。诊断内存增长时务必结合进程与分配器采样。

## 调整上限前先核对配额计算

以下示例均以 1024 为基数（`KiB`、`MiB`、`GiB`），仅用于说明配额计算逻辑，**不作为**通用容量推荐值：

- **Unary 调用计费示例：** 按「路径 + 5 + 未压缩载荷 + 原始元数据」计算 `charge`。对于 `/test.Echo/Unary`（16 B）、64 KiB 载荷与 `x-key: value`（10 B），单次计费为 `65,567` 字节——默认 `64 MiB` 最多容纳 `min(4096, floor(64 MiB / 65567)) = 1023` 个保留操作（1024 个将超出 64 MiB）。
- **Unary 接收存储与压缩：** 对于未压缩 Unary 消息，完整消息头到达时接收缓冲就会保留 `declared_payload + 5` 字节，因此未读完请求也可能提前占用这一存储。完整 `identity` Unary 载荷在服务端处理器与异步客户端回调中直接借用接收缓冲；阻塞或任务结果会拷贝一份，而 `gzip` 解压则会分配独立存储。
- **流式调用：** 按「入站配置容量 + 出站配置容量」计费（默认 `8 + 8 = 16 MiB`），与实际流量无关，`1 GiB` 默认配额最多容纳 `64` 条保留流。60 条活跃流加上 4 条已结束但未销毁的流仍占满 `1 GiB`。
- **容量不等于占用：** 4 条默认流保留 `64 MiB` 配额，但如果每条仅排队一条 `1 MiB` 出站消息，则 `stream_outbound_bytes` 为 `4 × (1048576 + 5) = 4,194,324` 字节。
- **缩小队列改变计算结果：** 若消息上限改为 `1 MiB`、双向各配 `2 MiB`（`2 + 2 = 4 MiB`），同一 `1 GiB` 预算可容纳 `256` 条流（每方向至少须为 `max_message_size + 5`）。多个 `Channel` 会独立叠加各自预算。

配额拒绝（`UnaryAdmissionRejected` / `StreamAdmissionRejected` / C `WOULD_BLOCK`）不同于出站队列满（`send` 返回 `WouldBlock`——此时应等待可写通知，切勿自旋或堆积无界重传队列）。

## 运行期日志（`Logger` 与 `nanozlog`）

除了数值指标之外，grpc-lite 还提供两类低开销的运行期事件日志能力：

### 1. 传输生命周期事件回调（`grpc.Logger` / `grpc_lite_logger`）

创建 `Channel` 或 `Server` 时可传入 `.logger`（`grpc.Logger`，C 接口为 `grpc_lite_logger`），用于接收建连、重连、`GOAWAY`、启动与优雅关闭等关键事件。内部格式化在栈上 1024 字节缓冲区完成，不产生堆分配；logger 配置仅在创建时借用，其上下文指针须长于所属 `Channel` / `Server` 生命周期：

```c
#include <grpc_lite/grpc_lite.h>
#include <stdio.h>

static void on_log(void *ctx, uint32_t level, grpc_lite_bytes_view msg) {
  (void)ctx;
  fprintf(stderr, "[grpc level=%u] %.*s\n", level, (int)msg.size, (const char *)msg.data);
}

grpc_lite_logger logger = {
    .struct_size = sizeof(grpc_lite_logger),
    .user_data = NULL,
    .log = on_log,
};
```

### 2. 异步全局日志与级别热切换（`grpc.log`）

`grpc.log` 基于 `nanozlog` 提供后台异步标准错误日志（默认每 100 ms 轮询、200 ms 刷盘），每条日志自动附带微秒级时间戳（`YYYY/MM/DD HH:MM:SS.mmmmmm`）与线程 ID，支持在运行期无锁原子切换 `info` / `debug` 级别（开启 `.debug` 时还会输出源码文件与行号）：

```zig
try grpc.log.initGlobal(allocator, io, false); // false = info，true = debug
defer grpc.log.deinitGlobal(allocator);

grpc.log.info(@src(), "server started on port {d}", .{listen_port});
grpc.log.warn(@src(), "connection backlog reached {d}", .{pending_count});
grpc.log.err(@src(), "listen failed: {s}", .{@errorName(err)});

grpc.log.setRuntimeLevel(.debug); // 运行期原子热切换为 debug
if (grpc.log.getRuntimeLevel() == .debug) {
    grpc.log.debug(@src(), "accepted stream {d}", .{stream_id});
    grpc.log.trace(@src(), "frame payload bytes={d}", .{payload.len});
}
```

## 通过对照实验调优

1. **先明确负载特征与 SLO：** 记录载荷与元数据分布、压缩方式、调用模式、慢消费者暂停、到达速率、延迟与错误目标以及主机或 cgroup 限制，固定二进制版本、分配器与构建选项。
2. **分阶段采集基线：** 使用 [tcmalloc 与性能剖析](profiling.zh.md)测量延迟与吞吐，并在预热、稳态、过载与空闲恢复阶段分别采样 RSS、FD 与线程数。注意固定并发压测模型在固定并发下会掩盖到达过载。
3. **分别扫描 Channel、流与 Reactor 维度：** 单条连接固定在一个服务端 Reactor 上，因此验证多 Reactor 扩展时至少使用与 `reactor_count` 相等的 `Channel` 数（且不要假定 `SO_REUSEPORT` 绝对均衡）。一旦延迟或资源余量超出目标即应停止扩容，即使吞吐仍在上升。
4. **按可在 Deadline 内消费完的突发量配置队列：** 观测 `WouldBlock` 频率、队列高水位与消费耗时。较小队列可降低尾延迟与保留内存；仅在确认消费者长期跟得上生产速率时再考虑增大队列缓冲突发。
5. **端到端预算 Deadline：** 将重连等待（未提交 Unary 调用保留原 Deadline，已提交的不会重放）、执行器排队与响应发送完的时间一并计入 SLO。注意服务端空闲超时不会打断长时间停滞的活跃流，优雅关闭超时也不会 join 应用工作线程。
6. **独立限制业务执行器：** 保持回调无阻塞，对工作线程数、等待队列深度与保留拷贝字节数设定上限（参考 [`examples/cpp_bounded_executor`](../../examples/cpp_bounded_executor/main.cc)）。
7. **可重复验证并留存记录：** 做同条件对比，验证空闲与所属对象销毁后的彻底回收，并保留配置与构建产物哈希以便回滚。

## 过载排查对照表

| 现象 | 关联指标与排查动作 |
| --- | --- |
| 新请求被拒绝 | 对比 `unary_admission.rejected_calls` / `stream_admission.rejected_streams` 与已保留计数及字节数，先排查是否存在未释放的已结束流句柄；服务端侧结合 `rejected_connections`、`pre_ack_rejected_streams` 及执行器自身拒绝计数定位瓶颈层。 |
| 慢消费者或频繁 `WouldBlock` | 关联查看 `stream_inbound_bytes`、`stream_outbound_bytes`、服务端 `streaming_outbound_reserved_bytes`、套接字实时字节数、暂停与可写事件及延迟。恢复读取或降速生产；仅在消费耗时满足 Deadline 时调大队列。 |
| 重连或超时上升 | 对比 `active_connections`、`pending_unary_calls`、`reconnect_*` 与 `terminal_*` 计数及 DNS/连接日志。核查对端健康与 Deadline 预算，不要盲目假定会重放或重试。 |
| 服务端连接槽位居高不下 | 对比 `admitted_connections`、`active_rpcs` 与各 `close_*` 增量（区分空闲或 preface 超时与优雅关闭），检查是否存在未释放的 `ServerCall`。 |
| 活跃负载下降但 RSS 升高 | 检查已占用的配额、队列与套接字实时字节数、执行器积压、FD、线程与空闲后 RSS。先销毁已结束的客户端句柄再观察实时计数是否归零；若实时计数归零而 RSS 仍不降，应采集堆与存活对象剖析数据。 |

## 已有实测数据的证明边界

历史流式长稳压测在一条 `grpc-go` 连接、一条持久双向流、ReleaseSafe 明文 x86_64 原生服务端配置下通过了初步资源增长基线验证。这一测试**不是**多 Channel、多 Reactor 容量扫描，不能证明绝对无内存泄漏，也不构成 TLS / mTLS、ARM64 或 C / C++ 的容量保证。请在上线前基于自身负载实测验证（原始报告见 GitHub 上的[历史基线证据](../../development/evidence/streaming-soak-baseline/README.md)）。

## 下一步

- 在 [tcmalloc 与性能剖析](profiling.zh.md) 开启 `tcmalloc`、gperftools 剖析并运行基准压测。
- 在[资源限制](resource-limits.zh.md)回顾默认值与所有权边界。

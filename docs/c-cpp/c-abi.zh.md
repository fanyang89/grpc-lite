---
title: C ABI 与纯 C 调用
description: 纯 C 原始字节调用示例、版本化 C ABI 兼容规则、托管 Channel 与配额上限。
---

# C ABI 与纯 C 调用

`<grpc_lite/grpc_lite.h>` 提供 grpc-lite 独立设计的版本化 C ABI（并非 `grpc-core` 或 `grpcpp` 的 ABI），采用不透明句柄、定宽错误码以及指针-长度字节视图（`grpc_lite_bytes_view`）。C 传输层及其头文件不依赖 Protobuf 或 Abseil，直接收发原始 Protobuf 字节且目前仅支持明文传输。

## 1. 纯 C 调用示例

以下 `main.c` 向监听在 `127.0.0.1:50051` 的 Echo 服务发起一次阻塞式 Unary 调用（请求与响应消息均只包含编号为 `1` 的字符串字段）：

```c
#include <grpc_lite/grpc_lite.h>
#include <stdio.h>
#include <string.h>

static grpc_lite_bytes_view text(const char *s) {
  return (grpc_lite_bytes_view){(const uint8_t *)s, strlen(s)};
}

int main(void) {
  grpc_lite_channel *channel = NULL;
  grpc_lite_error err = grpc_lite_channel_create(
      NULL, text("127.0.0.1:50051"), &channel);
  if (err != GRPC_LITE_OK) return 1;

  /* Protobuf 字段 1，长度前缀字符串 "hello"。 */
  const uint8_t request[] = {0x0a, 5, 'h', 'e', 'l', 'l', 'o'};
  grpc_lite_unary_result *result = NULL;
  err = grpc_lite_channel_call_unary(
      channel, text("/demo.EchoService/Echo"),
      (grpc_lite_bytes_view){request, sizeof(request)}, NULL, &result);
  int exit_code = 1;
  if (err == GRPC_LITE_OK) {
    if (grpc_lite_unary_result_status_code(result) == 0) {
      grpc_lite_bytes_view payload = grpc_lite_unary_result_payload(result);
      printf("Received %zu protobuf bytes\n", payload.size);
      exit_code = 0;
    }
    grpc_lite_unary_result_destroy(result);
  }
  grpc_lite_channel_destroy(channel);
  return exit_code;
}
```

如果通过 `zig build` 在 `zig-out` 安装了构建产物，可以直接编译并链接：

```bash
cc main.c \
  -Izig-out/include \
  -Lzig-out/lib -Wl,-rpath,"$PWD/zig-out/lib" \
  -lgrpc_lite
```

使用 C API 时请注意三条生命周期约束：

- 请**同时**检查 C API 返回码与 gRPC 状态码。
- 所有由库分配的句柄与结果对象都必须调用对应的 `*_destroy` 函数释放；响应视图借用自 `result`，必须在调用 `grpc_lite_unary_result_destroy` 前完成拷贝或解码。
- 如需取消 Unary 调用（ABI 1.10），请用 `grpc_lite_cancellation_create` 创建一次性句柄，传给 `grpc_lite_channel_call_unary_with_cancellation`。其他线程可调用 `grpc_lite_cancellation_cancel`。等调用和所有取消操作返回后，再用 `grpc_lite_cancellation_destroy` 释放句柄。原有 `grpc_lite_channel_call_unary` 保持不变。
- 若连接主机名而非 IP 字面量，请在创建任何应用线程前初始化 `grpc_lite_runtime`，并保持其存活至所有依赖句柄销毁完毕。

## 2. 版本化 C ABI 兼容规则

- **独立 ABI 版本：** 产品发布版本号与 C ABI 版本号相互独立。若代码中使用了新引入的 C 符号，部署到旧版本共享库环境前请先核对所需的最低 ABI 版本。
- **`struct_size` 与 `*_INIT` 宏：** 务必使用 `GRPC_LITE_*_INIT` 宏初始化选项和统计结构体并保留 `struct_size`。受支持的旧前缀结构体会自动为缺省尾部字段填充有界默认值。
- **特性探测：** `grpc_lite_features()` 报告的是**可通过 C ABI 使用的能力**，而非静态编入库中的所有 Zig 传输能力。为保持源码兼容，`GRPC_LITE_FEATURE_TLS` 仍保留定义，但返回掩码中该位保持清零（启用 `-Dtls=true` 仅对 Zig API 开启 TLS，不会改变 C 结构体布局）。
- **回调与紧急终止：** C / C++ 回调在 API 调用线程或传输线程上同步运行，可能并发触发；除同步兼容层明确允许外，回调**严禁阻塞**。`grpc_lite_server_call_abort`（以及 `grpc_lite::ServerCall::Abort`）可对已保留的服务端调用发起无分配、线程安全的紧急终止：发送 `RST_STREAM(INTERNAL_ERROR)`，若重置命令入队失败则关闭整条连接。

## 3. 托管 Channel 与优雅退出

`grpc_lite_channel_create_managed` 用于创建带重连与配额限制的持久托管 `Channel`：

- 设置 `allow_initial_offline` 可在首次建连成功前先行返回。托管 Channel 按有界指数退避重连，但**不会重放**已提交的 RPC；尚未提交的 Unary 调用在等待建连期间保留原始 Deadline。
- 可向 Channel 与 Server 选项传入 `grpc_lite_logger` 观测重连、`GOAWAY`、启动与优雅关闭事件（logger 配置仅在创建时借用，其用户数据须长于所属句柄生命周期）。
- 当可能存在并发调用时，先调用 `grpc_lite_channel_shutdown` 停止接收新请求并等待进行中的调用完成，随后调用 `grpc_lite_channel_wait`，最后再执行独占销毁 `grpc_lite_channel_destroy`。

## 4. 配额限制与服务端默认上限

### Unary 与流式配额（ABI 1.7 / 1.8）

- **Unary 配额（ABI 1.7）：** `grpc_lite_channel_options` 末尾新增 `max_unary_calls`（默认 `4096`）与 `max_unary_request_bytes`（默认 `64 MiB`），均须非零且适配 `size_t`。配额拒绝对外返回 gRPC `RESOURCE_EXHAUSTED` 状态结果，而非 C API 错误。计费包含方法路径、5 字节帧头、未压缩载荷及原始元数据键值长度，不含响应存储或总堆内存。查询时先使用 `GRPC_LITE_UNARY_ADMISSION_STATS_INIT` 初始化 `grpc_lite_unary_admission_stats`，再调用 `grpc_lite_channel_get_unary_admission_stats` 读取。
- **流式配额（ABI 1.8）：** 默认配额为 `1024` 个保留流与 `1 GiB` 聚合配置缓冲容量（按双向各 8 MiB 计算最多 64 条流），开启流被拒时返回 `GRPC_LITE_ERROR_WOULD_BLOCK`。`max_streams` 与 `max_stream_buffer_bytes` 均为非零 `size_t` 字段。即使流已进入结束状态，只要应用仍持有句柄，配额就会持续保留直到句柄与传输所有权均释放。查询时先使用 `GRPC_LITE_STREAM_ADMISSION_STATS_INIT` 初始化 `grpc_lite_stream_admission_stats`，再调用 `grpc_lite_channel_get_stream_admission_stats` 读取。

配额统计读取函数线程安全，但不得与 `Channel` 销毁竞争；两类配额相互独立。所有权边界详见[资源限制](../operations/resource-limits.zh.md)，ABI 1.9 运行指标详见[指标与调优](../operations/tuning-and-snapshots.zh.md)。

### 响应头列表与服务端默认上限

- **`max_response_header_list_size`：** 默认 `65536`（合法范围 `1..UINT32_MAX`），按单次 RPC 累计全部响应 headers 与 trailers 强制执行（每条物理字段计费 `name.len + value.len + 32`）。超限块会被完整丢弃且不返回给调用方，仅使该 RPC 以 `RESOURCE_EXHAUSTED` 结束，连接本身保持可复用。
- **服务端默认上限：** `grpc_lite_server_options` 默认配置跨 Reactor `max_connections = 1024`、`max_concurrent_streams_per_connection = 100`、`cleartext_preface_timeout_ns = 10_000_000_000`（明文 preface 到首个非 ACK `SETTINGS` 帧的 10 秒绝对超时）以及 `connection_idle_timeout_ns = 300_000_000_000`（无活跃入站 RPC 时的 5 分钟空闲超时）。四项均须非零，旧版 `struct_size` 前缀同样继承这些默认上限。对端确认 `SETTINGS` ACK 前超限流以 `REFUSED_STREAM` 重置，确认后超限则触发 `GOAWAY(PROTOCOL_ERROR)`；空闲淘汰发送 `GOAWAY(NO_ERROR)`。

## 下一步

- 在[指标与调优](../operations/tuning-and-snapshots.zh.md)学习通过 C 与 C++ 读取运行指标。
- 在[升级指南](../operations/upgrading.zh.md)核对 ABI 里程碑与公共头文件清单。

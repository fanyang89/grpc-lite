---
title: 升级指南
description: 受支持的 Zig、C 与 C++ 公开接口清单、兼容契约、ABI 里程碑与升级核对表。
---

# 升级指南

grpc-lite 当前处于 1.0 之前的预发布阶段（`0.x`）。本页列明 Zig、C 与 C++ 的受支持公开接口清单、兼容性承诺以及升级核对步骤。

## 兼容性边界

| 接口层 | 承诺契约 |
| --- | --- |
| Zig 包模块与构建辅助函数 | 面向当前固定 Zig 工具链（`0.17.0`）的源码 API。升级需重新编译使用方，不承诺 Zig 二进制 ABI。 |
| `<grpc_lite/grpc_lite.h>` | grpc-lite 独立设计的版本化 C ABI。已发布基线回归测试保护受支持原生 Linux 平台上「旧头文件 + 新共享库」的兼容使用。 |
| `<grpc_lite/cpp/...>` 与精选 `<grpcpp/...>` | 仅 C++17 源码 API。升级时需重新编译全部使用方并重新生成服务绑定代码；不承诺 C++ 对象布局或 `grpcpp` 二进制 ABI 兼容。 |
| gRPC 协议 | 仅覆盖选定互操作测试范围，不等同于与 `grpc-core` 的源码或二进制兼容。 |

> **1.0 之前的兼容说明：** 在 `1.0` 之前，Zig 与 C++ 接口仍可能发生源码级破坏性变更。回归测试用例用于防止意外破坏，**不代表承诺每个 `0.x` 版本间均完全源码兼容**。C ABI 仍遵守独立的主/次版本号与 SONAME 规则（产品版本号与 ABI 版本号相互独立，参见 [C ABI 与纯 C 调用](../c-cpp/c-abi.zh.md)）。

## 受支持公开接口清单

### Zig

请始终导入 `grpc_lite`（不要通过相对路径直接导入 `src/`）。以下根导出及其文档化操作构成受支持的传输源码接口：

| 分组 | 导出符号 |
| --- | --- |
| 运行时与连接 | `version`、`Runtime`、`Channel`、`ChannelOptions`、`ReconnectOptions`、`ClientTlsOptions`、`ClientTlsIdentity` |
| Unary 调用 | `CallOptions`、`Cancellation`、`CallResult`、`AsyncCallResult`、`UnaryCallCallbacks`、`UnaryHandler`、`UnaryResponse` |
| 配额与运行指标 | `UnaryAdmissionOptions`、`UnaryAdmissionStats`、`StreamAdmissionOptions`、`StreamAdmissionStats`、`ChannelOperationalStats`、`ServerOperationalStats` |
| 服务端 | `Server`、`ServerOptions`、`ServerTlsOptions`、`ServerLocalAddress`、`ServerContext` |
| 流式调用 | `StreamBufferLimits`、`StreamOptions`、`StreamSendOptions`、`StreamReceiveAction`、`ClientStream`、`ClientStreamCallbacks`、`ServerStream`、`ServerStreamHandler`、`ServerCall`、`ServerCallId`、`ServerTerminalReason`、`ServerInitialMetadataMode` |
| 共享值类型 | `Metadata`、`MetadataEntry`、`Status`、`StatusCode`、`Compression`、`Logger`、`LogLevel` |

- **命名空间：** 根模块还暴露 `call`、`channel`、`compression`、`frame`、`log`、`message`、`metadata`、`server`、`service`、`status`、`stream` 与 `xev`。建议优先使用上述根导出别名；其中 `log` 与 `xev` 暴露的是固定依赖 API，不单独提供版本保障。`grpc.internal`、帧与消息辅助工具、私有 Zig 模块、C 绑定、Reactor 内部状态与分配器内部实现均不在支持之列。
- **任务适配器（`grpc_lite_async` / `grpc_lite_protobuf_async`）：** `grpc_lite_async` 导出 `Client`、`Stream`、`StreamMessage`、`StreamResult`、`Server`、`ServerOptions`、`ServerCall`、`ServerHandler` 与 `UnaryHandler`（原生 `Channel.initIo`、`Channel.callUnaryIo` 与 `Server.initIo` 亦向原生调用方提供任务等待能力）。启用 `.protobuf = true` 时，`grpc_lite_protobuf_async` 额外导出 `ServiceClient`、`TypedResult`、`ClientStream(Request, Response)`、`StreamMessage(Response)`、`StreamResult`、`ServiceServer`、`ServerCall(Request, Response)` 与 `UnaryServerOptions`。详见[任务式异步 RPC](../zig/task-based.zh.md)。
- **类型化 Protobuf（`grpc_lite_protobuf` / `grpc_lite_protobuf_runtime`）：** 通过 `.protobuf = true` 按需启用，导出 `ServiceClient`、`ServiceRegistration`、`StreamRegistration`、`TypedResult`、`ClientStream`、`ClientStreamView`、`ClientStreamCallbacks`、`ServerStream`、`ServerStreamHandler`、`MethodKind`、`methodPath`、`methodKind`、`RequestType`、`ResponseType` 与 `runtime`。构建包导出 `createProtocStep` 与 `protobuf_codegen`（配合 `orelse return` 处理按需依赖拉取）。
- **性能剖析与 `tcmalloc`（`grpc_lite_gperftools`）：** 通过 `.gperftools = true` / `.tcmalloc = true` 按需启用，详见 [tcmalloc 与性能剖析](profiling.zh.md)。

### 已安装的 C 与 C++ 头文件

- **C（`grpc_lite/grpc_lite.h`）：** 不透明句柄、值结构体、回调、`*_INIT` 初始化宏、ABI 与特性探测以及声明函数。
- **底层 C++（`grpc_lite/grpc_lite.hpp` 及 `grpc_lite/cpp/{channel,client_stream,metadata,runtime,server,status,sync_service,typed_service}.hpp`）：** 仅支持移动（move-only）的所有权封装、元数据与状态值、运行指标、原生回调、类型化调用与注册以及应用独立管理的执行器与限流拦截接口（排除 `internal` 命名空间与私有成员）。
- **精选 `grpcpp` 兼容层：** `grpcpp/grpcpp.h`、`channel.h`、`channel_arguments.h`、`client_context.h`、`create_channel.h`、`server_context.h`、`security/credentials.h` 以及 `support/{status,status_code_enum,stub_options,sync_stream}.h`。支持状态码、上下文与元数据、明文 Channel 与参数、同步 Unary 与全部三种流式模式（`StubInterface`、`Stub`、`EventService` 与嵌套 `Service`）。仅提供这些头文件中实际声明的方法。
- **排除范围：** `grpcpp/impl/*` 仅供生成服务绑定代码使用（非应用 API）。官方 gRPC 生成服务绑定代码、`grpc-core` ABI、`CompletionQueue`、callback / reactor、generic service、拦截器、负载均衡、xDS、认证与云凭据 API、替代性 Abseil 头文件以及 C/C++ TLS 均排除在外。权威范围决策见 [AGENTS.md](../../AGENTS.md)。

## 升级核对清单

1. **记录基准版本：** 记录升级前后的提交或发布版本、Zig 版本、目标架构、特性开关、C/C++ 编译器及 Protobuf 编译器和运行时版本，并通读目标版本发布说明。
2. **统一工具链：** 为对应源码目录运行 `mise install` 与 `mise run bootstrap`（`mise.toml` 与 `build.zig.zon` 当前要求 **Zig 0.17.0**），运行环境为 Linux x86_64 或 ARM64。新版源码构建的程序在 `io_uring` 不可用时自动使用 epoll。
3. **Zig 项目：** 通过 `zig fetch` 重新解析 `grpc_lite` 包 URL 与哈希并从公开导入重建（仅使用原始字节的项目保持 `.protobuf = false`），按需显式开启类型化、剖析或 TLS 模块。
4. **C++17 项目：** 针对新安装前缀重新编译，使用匹配的官方 `protoc`（`--cpp_out`）生成 `*.pb.*`，并使用新版 `protoc-gen-grpc_lite_cpp`（`--grpc_lite_cpp_out`）重新生成 `*.grpc.pb.*`。切勿链接旧版官方 `grpcpp` 服务目标文件。
5. **无 Zig CMake 构建：** 将**同版本**源码 tag 与架构匹配的转译 C 资产包配对，校验 `.sha256`，并在离线环境提前准备好带哈希的 `nghttp2` / `c-ares` 归档（仅明文）。
6. **核查限制与验证：** 对照下表迁移变更并在代表性负载与关闭清理路径下充分测试（仓库维护者推送前必须通过 `mise run check`）。

### 近期接口变更与迁移操作

| 变更 | 迁移操作 |
| --- | --- |
| 独立同步流头文件 | `<grpcpp/support/sync_stream.h>` 现可作为首个 `#include`，不再需要调整头文件包含顺序的变通方案。 |
| 事件驱动流式与拥有所有权的 `ServerCall` | 保持回调无阻塞；使用 `closeSend` / `CloseSend` / `WritesDone` 半关闭，显式取消以终止双向；跨线程工作必须保留或克隆拥有所有权的 `ServerCall`，切勿保存借用的 `ServerStream` 或上下文。 |
| 异步 Unary 与 Zig 取消 | 使用 `UnaryCallCallbacks` / `AsyncCallResult`（已受理调用仅回调一次；同步失败不回调；返回前拷贝借用数据）。在 `CallOptions` 中传入一次性 `Cancellation`（`cancel()` 请求中止，`deinit()` 仅释放所有权），遵循 [Zig Unary 调用取消契约](../compatibility.zh.md#zig-unary-调用取消契约)。 |
| 服务端有界上限与 Unary 配额（C ABI 1.7） | 使用 `*_INIT` 宏初始化 C 选项并保留 `struct_size`（旧前缀自动继承有界默认值）。处理 C/C++ Unary 配额拒绝返回的 `RESOURCE_EXHAUSTED`。 |
| 流式配额（C ABI 1.8） | 按保留流数及 `inbound + outbound` 容量规划预算。处理 Zig `StreamAdmissionRejected`、底层 C/C++ `WOULD_BLOCK` / `WouldBlock` 或 `grpcpp` `RESOURCE_EXHAUSTED`。注意已结束的句柄在销毁前仍占用配额。 |
| 运行指标（C ABI 1.9） | 使用 Zig 根别名或底层 C/C++ getter（`grpc::` 无对应方法）。初始化 C 输出结构体；返回值为值类型，无需销毁，且不代表堆或 RSS 上限。销毁或移动所属对象前先 join 读取方。 |

### 通用升级注意事项

- 使用结果分配器或对应的 C 销毁函数释放阻塞 Unary 结果。
- Zig / C 回调视图为借用，仅在回调期间有效；底层 C++ 回调的载荷、状态与元数据为独立拷贝（`ServerStream` 仍为借用）。
- 仅在回调外部销毁由应用持有的客户端流。
- 在销毁 `Server` 之前，先停止并等待业务工作线程退出，并释放所有保留的 `ServerCall`。
- 在创建线程前初始化 `Runtime`，并保持其存活至所有依赖句柄销毁完毕。

## 验证应用升级

针对匹配的头文件与运行时重新编译应用、重新生成类型化 C++ 服务绑定代码，并在典型流量下覆盖全部使用的 RPC 形态、取消、Deadline、过载与关闭清理路径。项目内置的包集成测试与已发布 C ABI 基线测试仅保护精选回归场景，不保证覆盖所有编译器与平台组合或 C++ 二进制兼容。

## 下一步

- 回顾[兼容性与能力边界](../compatibility.zh.md)与[资源限制](resource-limits.zh.md)。
- 前往 [Zig 快速开始](../zig/getting-started.zh.md)或 [C 与 C++ 快速开始](../c-cpp/getting-started.zh.md)开始集成。

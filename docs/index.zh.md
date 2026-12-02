---
title: 简介
description: 面向 Zig、C 与 C++ 的轻量级、流式优先 gRPC 运行时。
---

# 简介

**grpc-lite** 是面向 Zig、C 与 C++ 的轻量级、流式优先 gRPC 运行时。它支持标准 HTTP/2 gRPC 协议互通，并将内存所有权与有界背压直接交给调用方管理。

与全量 gRPC 运行时相比，grpc-lite 不包含 service config、xDS、拦截器和隐式后台调度，以精简内核提供可预测的资源开销。内存分配器、并发配额和重试策略均由应用自行决定。

底层传输基于 **nghttp2**（HTTP/2 帧协议、HPACK、流状态与流控）、**libxev**（套接字与事件循环）与 **c-ares**（异步 DNS 解析与 Happy Eyeballs）构建。面向服务端开发场景，grpc-lite 亦内置了基于 `nanozlog` 的异步全局日志、无锁运行指标统计、并发资源上限、低开销硬件时钟（`fast_clock`），以及可选的 `tcmalloc` / `gperftools` 性能剖析与内存采样，单一依赖即可覆盖核心生产运行时需求。

## 与全量 gRPC 的核心差异

如果之前用过 `grpc-go`、`grpc-core` 或 `grpcpp`，可以先对照下表快速定位差异：

| 维度 | grpc-lite | 全量 gRPC（`grpc-core` / `grpc-go`） |
| --- | --- | --- |
| 传输内核 | 精简 Zig + nghttp2 + libxev 内核 | 全功能内核与完整的策略、插件层 |
| 流式与流控 | 支持 Unary（单次请求-响应）、客户端流、服务端流与双向流，收发双向由显式有界队列与背压控制 | 支持全部四种模式，由运行时内部缓冲与 HTTP/2 流控自动管理 |
| 所有权与内存 | 显式分配器、确定性 `deinit`、有界配额上限 | 由运行时内部维护缓冲池与生命周期 |
| Protobuf 依赖 | 可选（关闭代码生成即可直接收发原始 Protobuf 字节） | 在多数语言栈中深度绑定 |
| 能力范围 | 精选可互通子集；不含自动重试、xDS、反射与健康检查 | 覆盖完整 gRPC 规范 |

## 推荐阅读顺序

文档按「集成配置 → 代码生成 → 具体调用 → 进阶配置」由浅入深组织，可按所用语言选择路径：

### Zig 使用者

1. [快速开始](zig/getting-started.zh.md) — 添加依赖、配置 `build.zig` 并跑通第一个本地回环示例。
2. [Protobuf 与代码生成](zig/protobuf.zh.md) — 编写 `.proto`、在构建期生成 Zig 类型与服务绑定代码（含关闭 Protobuf 的选项）。
3. **具体调用：** 先看[一般调用（Unary 与 Channel）](zig/channels-and-unary.zh.md)学习通过 `Channel` 连接到服务端并发起请求，需要多消息双向传输看[流式调用](zig/streaming.zh.md)，偏好顺序写法不写回调则直接看[异步 RPC（`std.Io` / `zio`）](zig/task-based.zh.md)。
4. **进阶配置：** [服务端配置](zig/servers.zh.md)、[元数据、状态码与压缩](zig/metadata-and-status.zh.md)以及 [TLS 与 mTLS](zig/tls.zh.md)。

### C 与 C++ 使用者

1. [快速开始](c-cpp/getting-started.zh.md) — 通过无 Zig 转译 C 发布包或已安装包配置 CMake，运行首个类型化 C++ 示例。
2. [代码生成与 CMake 构建](c-cpp/codegen-and-build.zh.md) — 使用 `protoc-gen-grpc_lite_cpp` 生成服务绑定代码，配置离线构建、Abseil 策略与 sanitizer。
3. [C++ 接口](c-cpp/cpp-api.zh.md) — 使用同步 `grpcpp` 兼容层（Unary、流式与业务执行器）或底层 RAII C++ API。
4. [C ABI 与纯 C 调用](c-cpp/c-abi.zh.md) — 纯 C 原始字节调用示例、版本化 ABI 兼容规则与托管 Channel。

### 运维与生产

- [资源限制](operations/resource-limits.zh.md) — 了解客户端并发配额、缓冲容量与服务端连接上限。
- [指标与调优](operations/tuning-and-snapshots.zh.md) — 采集运行指标与生命周期日志、做压测调优并排查过载问题。
- [tcmalloc 与性能剖析](operations/profiling.zh.md) — 接入 `tcmalloc`、启用 gperftools CPU / 堆剖析与受保护采样，并运行内置基准测试。
- [升级指南](operations/upgrading.zh.md) — 核对公开 API 清单、ABI 兼容规则与升级步骤。

## 下一步

- 阅读[兼容性与能力边界](compatibility.zh.md)，了解平台要求、互操作测试范围及明确不支持的特性。
- 按 [Zig 快速开始](zig/getting-started.zh.md)或 [C 与 C++ 快速开始](c-cpp/getting-started.zh.md)运行第一个示例。

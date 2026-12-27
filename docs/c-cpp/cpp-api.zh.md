---
title: C++ 接口
description: 使用同步 grpcpp 兼容层发起 Unary 与流式调用、配置业务执行器，或选用底层 RAII C++ API。
---

# C++ 接口

grpc-lite 在 C ABI 之上提供两套 C++17 接口：大多数项目选用熟悉的同步 `grpcpp` 兼容层，需要细粒度流控回调或运行统计指标时再选用底层 RAII C++ API。两套原始接口均不依赖 Protobuf 或 Abseil。

| 接口层 | 头文件 | 适用场景 |
| --- | --- | --- |
| **同步 `grpcpp` 兼容层** | `<grpcpp/grpcpp.h>` + 生成的 `*.grpc.pb.h` | 迁移已有 `grpc::*` 同步代码、用阻塞读写编写 Unary 与流式调用 |
| **底层 RAII C++ API** | `<grpc_lite/grpc_lite.hpp>` | 需要非阻塞事件驱动回调、主机名 `Runtime` 管理，或采集运行指标与配额统计 |

## 1. 同步 `grpcpp` 兼容层（Unary 与流式调用）

在生成的 Stub 上直接发起同步调用并读写元数据（参考 [`examples/cpp/metadata_and_large.cc`](../../examples/cpp/metadata_and_large.cc)）：

```cpp
#include "echo.grpc.pb.h"
#include <grpcpp/grpcpp.h>

auto channel = grpc::CreateChannel("127.0.0.1:50051", grpc::InsecureChannelCredentials());
auto stub = demo::EchoService::NewStub(channel);

demo::EchoRequest request;
request.set_message("hello");
demo::EchoReply response;
grpc::ClientContext context;
context.AddMetadata("x-consumer", "cpp-client");

const grpc::Status status = stub->Echo(&context, request, &response);
if (!status.ok()) {
  // 处理非 OK 状态，例如 status.error_code() 与 status.error_message()
}
```

`<grpcpp/grpcpp.h>` 完整支持以下常用同步能力：

- `grpc::Status`、标准状态码、`grpc::ClientContext` 与 `grpc::ServerContext`
- `grpc::Channel` 和 `grpc::ChannelArguments` 支持配置初始离线模式、重连退避、压缩和日志。如需配置准入和响应头限制（`max_unary_calls`、`max_unary_request_bytes`、`max_streams`、`max_stream_buffer_bytes` 和 `max_response_header_list_size`），请使用底层 `grpc_lite::Channel` 和 `grpc_lite::ChannelOptions`。
- 同步 Unary、Client Streaming、Server Streaming 与 Bidirectional 客户端 Stub 调用
- 生成的嵌套 `Service` 基类，以及带双向有界背压的 `grpc::ServerReader<T>`、`grpc::ServerWriter<T>` 与 `grpc::ServerReaderWriter<W, R>`

> **兼容边界：** 该兼容层仅对选定同步子集提供**源码兼容**，**不**保证二进制 ABI 兼容，也不包含 `CompletionQueue`、callback / reactor API、generic service、拦截器或 `grpc-core` 内部接口。

注意两项行为边界：`grpc::CreateChannel` 接受 IPv4 与带方括号的 IPv6 字面量；当主机名解析需要显式 `Runtime` 所有权时，请使用 `grpc_lite::Runtime` 搭配 `grpc_lite::Channel::CreateManaged`。此外，流式配额拒绝（底层 `GRPC_LITE_ERROR_WOULD_BLOCK`）在兼容层中会统一映射为 `RESOURCE_EXHAUSTED`。

## 2. 同步服务端与业务执行器所有权

grpc-lite 不会内置或自动创建业务工作线程。若服务端处理器需要执行阻塞操作（例如读写数据库或阻塞式 `ServerReader` / `ServerWriter`），请继承生成的 `Service` 类，并通过 `CreateEventService(executor, options)` 传入应用自己管理的执行器：

```cpp
auto adapter = service.CreateEventService(executor, options);
if (!adapter->Register(server).ok()) return 1;
```

- **生命周期顺序：** 为每个 `Server` 实例创建独立的适配器；在 `Server` 停止之前保持 `service`、`executor` 与 `adapter` 存活，并在全部已提交的执行器任务处理完毕后再销毁 `service`。
- **执行器入队禁止阻塞：** `grpc_lite::ServerExecutor` 由应用持有，其 `Submit` 必须**无阻塞立即返回**（队列满时直接拒绝），处理器仅允许在执行器工作线程上阻塞；被执行器拒绝的请求以 `RESOURCE_EXHAUSTED` 结束。
- **Reactor 前置拦截与 `EventService`：** `SynchronousServiceOptions::admission` 支持传入非阻塞的 Reactor 钩子，在投递到执行器前按元数据拦截请求。如果直接继承 `EventService` 处理客户端流或双向流，回调是在 Reactor 线程收到流句柄的——调用阻塞式 `Read` 辅助方法前，请先将句柄转移到应用工作线程。

## 3. 底层 RAII C++ API

`<grpc_lite/cpp/...>` 头文件提供了仅支持移动（move-only）的所有权封装，包括 `grpc_lite::Runtime`、`Channel`、`ClientStream`、`Server`、`Metadata`、`Status`、`ChannelOperationalStats` 与 `ServerOperationalStats`。

- **适用场景：** 需要完整事件驱动流式控制与所有权掌控、又不想手写原始 C 句柄释放逻辑；或需要采集 `GetUnaryAdmissionStats`、`GetStreamAdmissionStats` 与 `GetOperationalStats` 运行指标（`grpc::Channel` / `grpc::Server` 不提供这些统计方法）。
- **选项一致性：** `grpc_lite::ChannelOptions` 与 `grpc_lite::ServerOptions` 的字段与配额默认值均与 C ABI 保持一致。
- **回调所有权：** 底层 C++ 回调中的载荷、状态与元数据参数是**拥有所有权的独立副本**（不同于 Zig / C 的借用视图），但 `ServerStream` 句柄本身仍为借用视图。

## 4. 无 Zig 有界执行器参考示例

[`examples/cpp_bounded_executor`](../../examples/cpp_bounded_executor/main.cc) 演示了如何在不引入任何 Protobuf 或 Zig 工具链的情况下，用纯 C++ 构建一个严格有界的业务执行器：单个工作线程、最多 1 个在途请求、不设等待队列，遇忙立即通过 `try_lock` 返回 `RESOURCE_EXHAUSTED`（属于应用层执行器限流，独立于传输层限制），并在写入失败时调用 `ServerCall::Abort()`。

在未安装 Zig 的环境中，将同版本源码与架构匹配的转译 C 发布资产配对构建运行：

```bash
cmake -S grpc-lite/examples/cpp_bounded_executor -B build-bounded -G Ninja \
  -DGRPC_LITE_SOURCE_DIR="$PWD/grpc-lite" \
  -DGRPC_LITE_TRANSPILED_C_DIR="$PWD/grpc-lite-transpiled-c-0.8.0-linux-x86_64" \
  -DGRPC_LITE_ENABLE_PROTOBUF=OFF \
  -DCMAKE_DISABLE_FIND_PACKAGE_Protobuf=ON
cmake --build build-bounded --target grpc_lite_bounded_executor
ctest --test-dir build-bounded --output-on-failure
```

根据宿主机选择 `linux-x86_64` 或 `linux-arm64` 资产包；该发布包**仅支持明文**，离线环境需额外准备 `nghttp2` 与 `c-ares` 归档（见[代码生成与 CMake 构建](codegen-and-build.zh.md#离线-cmake-构建)）。**生产环境注意：** 传输层优雅关闭超时不会自动 join 应用工作线程，应用必须自行有界或可取消地结束下游任务，并在 `Server` 销毁前释放所有保留的 `ServerCall`。

## 下一步

- 需要纯 C 语言接入或核对 `struct_size` / ABI 版本规则，查看 [C ABI 与纯 C 调用](c-abi.zh.md)。
- 在[指标与调优](../operations/tuning-and-snapshots.zh.md)查看 C++ 配额与运行指标用法。
- 在[升级指南](../operations/upgrading.zh.md)核对已安装的 C++ 头文件清单。

---
title: 快速开始
description: 将 grpc-lite 接入 CMake 工程并构建运行首个类型化 C++ 服务端与客户端。
---

# C 与 C++ 快速开始

本页介绍如何将 grpc-lite 接入 CMake 工程，使用 `.proto` 生成类型化 C++ 接口，并运行第一个服务端与客户端程序。

> **与官方 gRPC 的关键区别：**
> - C 与 C++ 接口目前**仅支持明文传输**（原生 Zig 的 TLS 支持不会自动开启），支持 Linux x86_64 和 ARM64。此前发布的 C 包需要 `io_uring`；从当前源码构建的版本在 `io_uring` 不可用时自动使用 epoll。
> - 无需安装 Zig：只需将发布 tag 源码包与对应架构的转译 C 发布包配对，即可直接用 CMake 和 Clang 构建。
> - grpc-lite **不安装**替代性 `absl/*` 头文件；对于已有的官方 C++ 服务定义，必须使用 `protoc-gen-grpc_lite_cpp` 重新生成 `*.grpc.pb.*`。

## 选择目标接口层

所有 C / C++ 接口共用同一套轻量传输内核：

| 应用需求 | 引入头文件 | 链接的 CMake 目标 |
| --- | --- | --- |
| 类型化 C++ 服务（最常用，同步 `grpcpp` 风格） | 生成的 `echo.grpc.pb.h` | `grpc_lite::grpcpp_protobuf` |
| 原始字节 C++（RAII 句柄 + 事件回调，无 Protobuf） | `<grpc_lite/grpc_lite.hpp>` | `grpc_lite::grpcpp` |
| 纯 C 语言原始字节（不透明句柄 + 稳定 ABI） | `<grpc_lite/grpc_lite.h>` | `grpc_lite::c` |

下面以最常用的**类型化 C++** 为例完成集成（纯 C 示例见 [C ABI 与纯 C 调用](c-abi.zh.md)）。

## 1. 获取依赖与库文件

### 方式 A：CMake 源码构建（无需安装 Zig）

需要 **CMake 3.20+**、**Ninja** 与 **Clang** C / C++ 编译器。

从 [GitHub Releases](https://github.com/fanyang89/grpc-lite/releases) 选定版本号（如 `0.7.0`），并**同时**下载对应 tag 的源码压缩包、同版本的转译 C 资产包以及 `.sha256` 校验文件（源码 tag 与资产包版本必须一致；单独的生成 C 资产包不是完整源码包）。设置 `VERSION`（不带 `v`）与 `ARCH`（`x86_64` 或 `arm64`）后执行：

```sh
VERSION=... # 所选发布版本号
ARCH=x86_64
BASE="https://github.com/fanyang89/grpc-lite"
BUNDLE="grpc-lite-transpiled-c-${VERSION}-linux-${ARCH}"
mkdir -p third_party
curl -fL "$BASE/archive/refs/tags/v${VERSION}.tar.gz" -o third_party/grpc-lite-source.tar.gz
curl -fL "$BASE/releases/download/v${VERSION}/${BUNDLE}.tar.gz" -o "third_party/${BUNDLE}.tar.gz"
curl -fL "$BASE/releases/download/v${VERSION}/${BUNDLE}.tar.gz.sha256" -o "third_party/${BUNDLE}.tar.gz.sha256"
(cd third_party && sha256sum --check "${BUNDLE}.tar.gz.sha256")
mkdir -p third_party/grpc-lite
tar -xzf third_party/grpc-lite-source.tar.gz --strip-components=1 -C third_party/grpc-lite
tar -xzf "third_party/${BUNDLE}.tar.gz" -C third_party
```

CMake 配置时会自动拉取固定版本的 `nghttp2` 与 `c-ares` 源码并编译（离线环境见[代码生成与 CMake 构建](codegen-and-build.zh.md#离线-cmake-构建)）。

### 方式 B：使用已安装包

若系统中已预先安装了 grpc-lite（例如通过 `zig build -Doptimize=ReleaseSafe --prefix /path/to/prefix` 安装），构建时只需在 CMake 中传入 `-DCMAKE_PREFIX_PATH=/path/to/prefix` 即可。

## 2. 定义服务接口并配置 `CMakeLists.txt`

请先通过包管理器安装官方 Protobuf C++ 运行时与匹配版本的 `protoc`（grpc-lite 仅提供服务代码生成插件，不负责安装 Protobuf）。

创建 `proto/echo.proto`：

```proto
syntax = "proto3";
package demo;

message EchoRequest { string message = 1; }
message EchoReply { string message = 1; }

service EchoService {
  rpc Echo(EchoRequest) returns (EchoReply);
}
```

创建 `CMakeLists.txt`（如果是已安装包，将 `find_package(Protobuf ...)`、`GRPC_LITE_ENABLE_PROTOBUF` 与 `add_subdirectory` 替换为 `find_package(grpc_lite CONFIG REQUIRED COMPONENTS protobuf)`）：

```cmake
cmake_minimum_required(VERSION 3.20)
project(echo_app LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(Protobuf REQUIRED)
set(GRPC_LITE_ENABLE_PROTOBUF ON CACHE BOOL "Enable typed C++")
add_subdirectory(third_party/grpc-lite)

set(generated "${CMAKE_CURRENT_BINARY_DIR}/generated")
set(schema "${CMAKE_CURRENT_SOURCE_DIR}/proto/echo.proto")
add_custom_command(
  OUTPUT "${generated}/echo.pb.cc" "${generated}/echo.pb.h"
         "${generated}/echo.grpc.pb.cc" "${generated}/echo.grpc.pb.h"
  COMMAND "${CMAKE_COMMAND}" -E make_directory "${generated}"
  COMMAND "$<TARGET_FILE:protobuf::protoc>"
    "--proto_path=${CMAKE_CURRENT_SOURCE_DIR}/proto"
    "--cpp_out=${generated}"
    "--plugin=protoc-gen-grpc_lite_cpp=$<TARGET_FILE:grpc_lite::protoc-gen-grpc_lite_cpp>"
    "--grpc_lite_cpp_out=${generated}" "${schema}"
  DEPENDS "${schema}" protobuf::protoc grpc_lite::protoc-gen-grpc_lite_cpp
  VERBATIM)

add_library(echo_proto STATIC
  "${generated}/echo.pb.cc" "${generated}/echo.pb.h"
  "${generated}/echo.grpc.pb.cc" "${generated}/echo.grpc.pb.h")
target_include_directories(echo_proto PUBLIC "${generated}")
target_link_libraries(echo_proto PUBLIC grpc_lite::grpcpp_protobuf)

add_executable(echo_app main.cc)
target_link_libraries(echo_app PRIVATE echo_proto)
```

> **编译器说明：** 建议按本指南使用 Clang。历史测试中 v0.5.0 x86_64 资产包已在 Clang 22.1.8 与 Protobuf 3.19.6 下验证，而同一主机上 GCC 16.2.1 曾出现服务插件在启动阶段挂起的情况；切换编译器时请使用全新的构建目录。

## 3. 编写客户端与服务端并运行

将 `main.cc` 写入以下内容（启动本地回环服务端并通过同步 `grpc::*` 兼容层发起调用；注意 `EventService` 处理器运行在传输线程上，不要执行阻塞操作）：

```cpp
#include "echo.grpc.pb.h"
#include <grpcpp/grpcpp.h>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <iostream>
#include <string>
#include <utility>

class EchoService final : public demo::EchoService::EventService {
 public:
  std::atomic<bool> finish_failed{false};
  void Echo(const grpc_lite::ServerContext&, demo::EchoRequest request,
            grpc_lite::UnaryCall<demo::EchoReply> call) noexcept override {
    demo::EchoReply response;
    response.set_message(request.message());
    if (!call.Finish(std::move(response)).ok()) finish_failed.store(true);
  }
};

int main() {
  EchoService service;
  grpc_lite::Server server;
  if (!grpc_lite::Server::Create({}, &server).ok()) return 1;
  if (!service.Register(server).ok() || !server.Start().ok()) return 1;
  std::uint32_t port = 0;
  if (!server.Port(&port).ok()) return 1;

  grpc::ChannelArguments args;
  args.SetAllowInitialOffline(false);
  auto channel = grpc::CreateCustomChannel(
      "127.0.0.1:" + std::to_string(port), grpc::InsecureChannelCredentials(), args);
  auto stub = demo::EchoService::NewStub(channel);

  demo::EchoRequest request;
  request.set_message("hello");
  demo::EchoReply response;
  grpc::ClientContext context;
  context.set_deadline(std::chrono::system_clock::now() + std::chrono::seconds(5));

  const grpc::Status status = stub->Echo(&context, request, &response);
  server.Shutdown();
  server.Wait();
  if (!status.ok()) {
    std::cerr << status.error_message() << '\n';
    return 1;
  }
  if (service.finish_failed.load()) return 1;
  std::cout << "Echo: " << response.message() << '\n';
}
```

配置、编译并运行：

```sh
cmake -S . -B build -G Ninja \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
  -DGRPC_LITE_TRANSPILED_C_DIR="$PWD/third_party/$BUNDLE"
cmake --build build
./build/echo_app
```

预期输出：`Echo: hello`。请在 `server` 停止之前保持 `service` 存活。如果服务端处理器需要执行阻塞操作，请改用生成的 `Service` 类搭配应用自己管理的有界执行器（见 [C++ 接口](cpp-api.zh.md)）。

## 下一步

- 前往[代码生成与 CMake 构建](codegen-and-build.zh.md)了解代码生成插件选项、离线 CMake 构建与 sanitizer 配置。
- 前往 [C++ 接口](cpp-api.zh.md)查看同步 Unary / 流式调用、执行器绑定与底层 RAII API。
- 如需接入纯 C 项目或了解 ABI 版本兼容规则，查看 [C ABI 与纯 C 调用](c-abi.zh.md)。

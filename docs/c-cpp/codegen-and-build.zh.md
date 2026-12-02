---
title: 代码生成与 CMake 构建
description: 生成 C++ 服务绑定代码、配置转译 C 与离线 CMake 构建，以及 Abseil 策略和 sanitizer 用法。
---

# 代码生成与 CMake 构建

本页介绍如何使用 `protoc-gen-grpc_lite_cpp` 生成 C++ 服务代码、配对转译 C 发布包进行在线或离线 CMake 构建，以及 Abseil 策略与 ASan / UBSan 配置。

## 1. 生成类型化 C++ 服务代码

`protoc-gen-grpc_lite_cpp` 在标准 `protoc` 生成的 C++ 消息文件（`*.pb.h` / `*.pb.cc`）旁生成同步服务绑定代码，覆盖 Unary、Client Streaming、Server Streaming 与 Bidirectional 四种模式。每个服务同时生成底层非阻塞 `EventService` 与类 `grpcpp` 嵌套 `Service`（含虚函数）。官方 `grpc_cpp_plugin` 生成的 `*.grpc.pb.cc` 无法直接链接到 grpc-lite，必须用本插件重新生成。

```bash
protoc -I proto \
  --cpp_out=generated \
  --plugin=protoc-gen-grpc_lite_cpp=zig-out/bin/protoc-gen-grpc_lite_cpp \
  --grpc_lite_cpp_out=generated \
  proto/echo.proto
```

请将生成的 `*.pb.*` 与 `*.grpc.pb.*` 保留在构建目录中，不要提交手改或混用官方 gRPC 生成的服务文件。

### 在 CMake 中选择链接目标

在已安装的 CMake 包中请求 `protobuf` 组件：

```cmake
find_package(grpc_lite 0.4 CONFIG REQUIRED COMPONENTS protobuf)
target_link_libraries(echo_proto PUBLIC grpc_lite::grpcpp_protobuf)
```

- `grpc_lite::grpcpp_protobuf` 会查找应用自身的官方 Protobuf 包并传递 `protobuf::libprotobuf`（同时保持 `grpc_lite::c` 与 `grpc_lite::grpcpp` 不依赖 Protobuf）。
- 当 Protobuf 包导出了 `protobuf::libprotobuf-lite` 时，会同时定义 `grpc_lite::grpcpp_protobuf_lite`，用于搭配 lite 运行时生成的消息。请确保 `protoc` 与所链接的运行时版本一致。
- 完整类型化接入示例见 [`examples/cpp`](../../examples/cpp)：
  ```bash
  cmake -S examples/cpp -B build-cpp -G Ninja \
    -DCMAKE_PREFIX_PATH="$PWD/zig-out"
  cmake --build build-cpp
  ```

## 2. CMake 源码构建与转译 C 资产包

GitHub 自动生成的源码压缩包刻意不包含转译后的 C 代码。无 Zig 环境进行 CMake 源码构建时，需将发布 tag 源码与同版本 `grpc-lite-transpiled-c-<version>-linux-<arch>.tar.gz` 资产配对使用（`linux-x86_64` 或 `linux-arm64`，架构不匹配时 CMake 会拒绝）：

```bash
sha256sum --check grpc-lite-transpiled-c-0.7.0-linux-x86_64.tar.gz.sha256
tar -xzf grpc-lite-transpiled-c-0.7.0-linux-x86_64.tar.gz
cmake -S grpc-lite -B build \
  -DGRPC_LITE_TRANSPILED_C_DIR="$PWD/grpc-lite-transpiled-c-0.7.0-linux-x86_64"
```

- **资产包边界：** 转译 C 资产包仅包含清单、两个生成的 C 编译单元以及对应的 `zig.h`，且仅支持 **Linux x86_64 与 ARM64 明文传输**（CMake 会拒绝 `GRPC_LITE_ENABLE_TLS=ON`）。`sha256sum --check` 仅用于校验文件完整性，不代表发布者身份认证。
- **链接目标差异：** 设置 `GRPC_LITE_TRANSPILED_C_DIR` 并调用 `add_subdirectory(third_party/grpc-lite)` 后，按需链接 `grpc_lite::c`、`grpc_lite::grpcpp` 或开启 `GRPC_LITE_ENABLE_PROTOBUF=ON` 后链接 `grpc_lite::grpcpp_protobuf`。注意在源码构建中 `grpc_lite::c` 与 `grpc_lite::c_static` 均指向静态传输库；在已安装包中 `grpc_lite::c` 指向带版本的共享库，`grpc_lite::c_static` 指向静态归档。

### 离线 CMake 构建

转译 C 资产包未打包 `nghttp2` 与 `c-ares`。完全离线构建时，请预先存放这两个依赖源码压缩包并提供 SHA-256 哈希，同时开启 `GRPC_LITE_NO_NETWORK=ON`：

```bash
cmake -S grpc-lite -B build \
  -DGRPC_LITE_TRANSPILED_C_DIR="$PWD/grpc-lite-transpiled-c-0.7.0-linux-x86_64" \
  -DGRPC_LITE_NO_NETWORK=ON \
  -DGRPC_LITE_NGHTTP2_URL="file://$PWD/deps/nghttp2.tar.gz" \
  -DGRPC_LITE_NGHTTP2_URL_HASH=SHA256=... \
  -DGRPC_LITE_CARES_URL="file://$PWD/deps/c-ares.tar.gz" \
  -DGRPC_LITE_CARES_URL_HASH=SHA256=...
```

未启用 `GRPC_LITE_NO_NETWORK` 时，`nghttp2` 可能使用嵌套源码目录，两个依赖默认均按固定归档拉取。

## 3. Abseil 策略

grpc-lite 在类 `grpcpp` API 中**不暴露** Abseil，也**不安装**替代性的 `absl/*` 头文件。所选 Protobuf 版本内部使用的 Abseil 仍作为该 Protobuf 包的传递依赖存在；若应用代码直接 `#include <absl/...>`，仍需应用自行提供 Abseil 或单独迁移这些调用点。

## 4. 在下游项目中启用 Sanitizer

Zig 的 C 后端会重建导入的 C 类型（包括不透明指针与 `nghttp2` 回调类型），导致 Clang UBSan 的 `function` 检查无法将重建签名匹配到原始 C 声明：

- 对 C 运行时及其 C 依赖使用 `-fsanitize=address,undefined -fno-sanitize=function` 编译（应用自身的 C++ 代码可保留完整的 `-fsanitize=address,undefined` 而不加此排除），链接时同样传入 sanitizer 参数。
- Zig 线程启动会安装独立的备用信号栈。运行启用 ASan 的程序时，请设置 `ASAN_OPTIONS=detect_leaks=1:halt_on_error=1:use_sigaltstack=0`，防止 ASan 在 pthread 销毁时错误 unmap 该信号栈（地址越界与内存泄漏检测仍正常开启），并建议同时设置 `UBSAN_OPTIONS=halt_on_error=1`。这些设置属于验证约束，不代表覆盖了完整的函数指针类型 sanitizer 检查。

## 下一步

- 前往 [C++ 接口](cpp-api.zh.md)学习同步 Unary / 流式调用、执行器绑定与底层 RAII C++ API。
- 在[升级指南](../operations/upgrading.zh.md)查看 C / C++ 公共头文件与升级清单。
- 在[资源限制](../operations/resource-limits.zh.md)为 C++ 服务端规划资源配额。

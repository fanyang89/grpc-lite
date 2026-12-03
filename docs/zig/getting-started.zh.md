---
title: 快速开始
description: 在 Zig 项目中集成 grpc-lite、配置依赖并运行第一个客户端与服务端示例。
---

# Zig 快速开始

本页介绍如何将 grpc-lite 添加到 Zig 项目，并在同一个进程内运行一个完整的可交互 Echo 服务端与客户端示例。

> **与官方 gRPC 的关键区别：**
> - 通过 Zig 包管理器直接接入，构建时会自动调用 CMake 和 Ninja 编译底层 C 依赖。
> - 运行时不维护隐式全局连接池或后台重试策略，内存分配器和重试逻辑由应用显式控制。
> - Protobuf 支持是可选的：如应用自带编解码方案，设置 `.protobuf = false` 即可直接收发原始字节。

## 前置条件

- **Zig 0.17.0**（Linux x86_64 或 ARM64）。
- `PATH` 中可用的 **CMake**、**Ninja** 与 POSIX shell。
- 首次构建需联网获取 `zig-protobuf` 等依赖。给 `zig build` 传入 `-fsys=protoc` 可使用已安装的 `protoc`，跳过固定版本编译器的下载。
- 传输层在 `io_uring` 不可用时自动使用 epoll。如需跳过探测并固定使用 epoll，在下方 `b.dependency("grpc_lite", ...)` 的选项中设置 `.io_uring = false`。

## 1. 添加 grpc-lite 依赖

新建项目并拉取指定版本的 `grpc_lite` 依赖：

```sh
mkdir echo-app
cd echo-app
zig init
zig fetch --save=grpc_lite https://github.com/fanyang89/grpc-lite/archive/d64dc5e653c2a57bd34ee9a34a7b6ae7487b32fd.tar.gz
```

`zig fetch` 会将依赖地址和内容哈希写入 `build.zig.zon`，请将该文件一并提交到版本库。已有项目在根目录执行上述 `zig fetch` 命令即可。

若 Zig 的 HTTP 拉取遇到 `HttpConnectionClosing`，可先用 `curl` 下载同一压缩包，再让 Zig 计算并写入哈希：

```sh
curl -fL https://github.com/fanyang89/grpc-lite/archive/d64dc5e653c2a57bd34ee9a34a7b6ae7487b32fd.tar.gz -o grpc-lite.tar.gz
zig fetch --save=grpc_lite ./grpc-lite.tar.gz
```

如需保持 `build.zig.zon` 可跨环境复用，可将本地路径改回上述 HTTPS URL，并保留生成的 `.hash` 字段不变。

## 2. 定义服务接口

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

## 3. 配置 `build.zig`

将 `build.zig` 替换为以下完整配置（构建时会自动调用 `protoc` 生成 `.proto` 对应的 Zig 代码并链接所需模块，可直接复制使用）：

```zig
const std = @import("std");
const grpc_build = @import("grpc_lite");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const grpc = b.dependency("grpc_lite", .{
        .target = target,
        .optimize = optimize,
        .protobuf = true,
    });
    const generated = grpc_build.createProtocStep(grpc, target, optimize, .{
        .source_files = &.{b.path("proto/echo.proto")},
        .include_directories = &.{b.path("proto")},
        .destination_directory = b.path(".zig-cache/echo-proto"),
    }) orelse return;
    const proto = b.createModule(.{
        .root_source_file = b.path(".zig-cache/echo-proto/demo.pb.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{
            .name = "protobuf",
            .module = grpc.module("grpc_lite_protobuf_runtime"),
        }},
    });
    const exe = b.addExecutable(.{
        .name = "echo-app",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "grpc_lite", .module = grpc.module("grpc_lite") },
                .{ .name = "grpc_lite_protobuf", .module = grpc.module("grpc_lite_protobuf") },
                .{ .name = "demo_proto", .module = proto },
            },
        }),
    });
    exe.step.dependOn(generated.step);
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    b.step("run", "Run the typed Echo example").dependOn(&run.step);
}
```

生成的 Zig 代码会按 `package` 名称分组输出到 `.zig-cache` 下（例如 `package demo` 生成 `demo.pb.zig`），每次构建自动更新；`orelse return` 用于配合 Zig 的按需依赖解析。

上方 `.protobuf = true` 配置导入了三个模块，各模块职责如下（若应用自行编解码原始 Protobuf 字节，可改为 `.protobuf = false` 并仅导入 `grpc_lite`）：

| 模块名 | 用途 |
| --- | --- |
| `grpc_lite` | `Channel`、`Server`、状态码与传输生命周期管理 |
| `grpc_lite_protobuf` | 类型化服务端注册与客户端适配器 |
| `grpc_lite_protobuf_runtime` | 生成代码通过 `protobuf` 导入的共享运行时 |

## 4. 编写服务端与客户端并运行

将 `src/main.zig` 替换为以下完整代码（启动一个随机端口本地服务端，并向其发起一次 Unary 调用）：

```zig
const std = @import("std");
const grpc = @import("grpc_lite");
const grpc_pb = @import("grpc_lite_protobuf");
const demo = @import("demo_proto");

const AppError = error{OutOfMemory};
const State = struct {
    allocator: std.mem.Allocator,

    fn echo(self: *State, request: demo.EchoRequest) AppError!demo.EchoReply {
        return .{ .message = try self.allocator.dupe(u8, request.message) };
    }
};
const EchoApi = demo.EchoService(State, AppError);

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    var state = State{ .allocator = allocator };
    var registration = grpc_pb.ServiceRegistration(EchoApi).init(
        allocator,
        &state,
        .{ .Echo = State.echo },
        .{},
    );
    defer registration.deinit();

    var server = try grpc.Server.init(allocator, .{});
    defer server.deinit();
    try registration.register(&server);
    try server.start();

    var address: [32]u8 = undefined;
    const target = try std.fmt.bufPrint(&address, "127.0.0.1:{d}", .{try server.port()});
    var channel = try grpc.Channel.init(allocator, target, .{});
    defer channel.deinit();

    var client = grpc_pb.ServiceClient(EchoApi).init(&channel);
    var result = try client.callUnary(
        allocator,
        "Echo",
        demo.EchoRequest{ .message = "hello" },
        .{},
    );
    defer result.deinit();
    if (!result.raw.status.isOk()) return error.RpcFailed;
    std.debug.print("Echo: {s}\n", .{result.response.?.message});
}
```

构建并运行：

```sh
zig build
zig build run
```

预期输出：`Echo: hello`。跨进程部署时，在客户端传入服务端实际地址即可；连接主机名而非 IP 字面量时，需要初始化并传入 `Runtime`（详见[一般调用（Unary 与 Channel）](channels-and-unary.zh.md#runtime-与-channel)）。

## 5. 编写代码时留意的三条约定

- **请求借用、响应可释放：** 处理器执行期间，请求字段为借用视图（仅本次调用有效）；返回的响应字段须可通过注册分配器释放，适配器会在编码后自动清理。
- **反序销毁：** `Server` 销毁前，必须保持 `state` 与 `registration` 处于有效且固定的内存地址。示例中的 `defer` 顺序保证了先销毁 `result`、`Channel` 与 `Server`，最后销毁 `registration`。
- **回调线程不阻塞：** 原生服务端处理器运行在传输回调线程上，不要执行阻塞操作。如需编写可挂起的异步处理器，请使用[异步 RPC（`std.Io` / `zio`）](task-based.zh.md)。

## 下一步

- 阅读 [Protobuf 与代码生成](protobuf.zh.md)，深入了解 `.proto` 生成规则、错误映射与流式接口绑定。
- 前往[一般调用（Unary 与 Channel）](channels-and-unary.zh.md)掌握超时、取消、断线重连与域名解析。
- 需要流式传输看[流式调用](streaming.zh.md)，偏好顺序式异步代码看[异步 RPC（`std.Io` / `zio`）](task-based.zh.md)。

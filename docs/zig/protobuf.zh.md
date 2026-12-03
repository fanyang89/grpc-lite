---
title: Protobuf 与代码生成
description: 定义 .proto 服务、在 build.zig 中自动生成 Zig 代码，以及使用类型化服务端与客户端。
---

# Protobuf 与代码生成

grpc-lite 通过 `zig-protobuf` 在构建期把 `.proto` 编译为类型安全的 Zig 消息结构体和服务接口，随后可直接配合 `ServiceRegistration`（服务端）和 `ServiceClient`（客户端）使用。如果项目自带序列化协议或只处理原始字节，也可以完全关闭代码生成。

## 1. 在 `build.zig` 中生成 `.proto` 代码

传入 `.protobuf = true` 获取依赖，并调用 `grpc_build.createProtocStep` 注册构建期代码生成步骤：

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

    // 将 proto、grpc_lite 与 grpc_lite_protobuf 加入可执行文件 imports，
    // 并添加编译前依赖：
    exe.step.dependOn(generated.step);
}
```

- 工具链：作为外部依赖时，传入 `.protobuf = true` 启用类型化支持。默认下载固定版本 `protoc` 36.2。运行 `zig build -fsys=protoc` 可直接使用 `PATH` 中的 `protoc`，跳过编译器下载。系统版本须支持 `.proto` 文件使用的语法。两种模式都会构建 Zig 插件，并将生成文件写入 `.zig-cache`。
- 按 `package` 输出：若 `.proto` 中声明了 `package demo;`，生成文件为 `demo.pb.zig`；若未声明包名，则按 `.proto` 文件主名输出。
- `orelse return` 用于配合 Zig 的按需依赖解析（尚未拉取工具链前允许构建脚本提前返回）。
- 除了上述基本类型化模块，如配合[异步 RPC（`std.Io` / `zio`）](task-based.zh.md)使用，再额外导入 `grpc.module("grpc_lite_protobuf_async")`。
- `createProtocStep` 底层封装了 `protobuf_codegen` 步骤；完整可构建示例见[快速开始](getting-started.zh.md)。

## 2. 使用生成的服务端接口

使用 `grpc_pb.ServiceRegistration(ServiceApi)` 将应用状态与方法实现注册到 `grpc.Server`：

```zig
const demo = @import("demo_proto");
const grpc = @import("grpc_lite");
const grpc_pb = @import("grpc_lite_protobuf");

const EchoApi = demo.EchoService(EchoState, EchoError);

var registration = grpc_pb.ServiceRegistration(EchoApi).init(
    allocator,
    &state,
    .{ .Echo = EchoState.echo },
    .{
        .map_error = mapError,
        .context_hook = configureContext,
    },
);
defer registration.deinit();

try registration.register(&server);
```

- `ServiceRegistration` 会自动推导出 `/demo.EchoService/Echo` 路径、在收到请求时解码 `EchoRequest`、调用对应方法并将返回的 `EchoReply` 编码发送。
- 可通过可选的 `.map_error` 将 Zig 业务错误映射为自定义 `grpc.Status`，通过 `.context_hook` 读写请求或响应元数据（详见[元数据、状态码与压缩](metadata-and-status.zh.md)）。
- 务必保持 `registration` 与 `state` 位于固定内存地址，直到 `server.deinit()` 完成后再释放。

## 3. 使用生成的客户端接口

`grpc_pb.ServiceClient(ServiceApi)` 同时支持 Unary 与全双工流式方法。

### 类型化 Unary 调用

```zig
const EchoApi = demo.EchoService(void, error{});
var client = grpc_pb.ServiceClient(EchoApi).init(&channel);
var result = try client.callUnary(allocator, "Echo", .{ .message = "hello" }, .{
    .timeout_ns = 5 * std.time.ns_per_s,
});
defer result.deinit();

if (!result.raw.status.isOk()) return error.RpcFailed;
const reply = result.response.?;
```

### 类型化事件驱动流

以下完整示例演示了「注册事件回调 → 发起流并发送消息 → 在回调中接收响应与完成信号 → 等待结束」的事件驱动流程：

```zig
const Receiver = struct {
    io: std.Io,
    done: std.Io.Event = .unset,

    fn onMessage(
        context: ?*anyopaque,
        _: grpc_pb.ClientStreamView(demo.EchoRequest),
        reply: *const demo.EchoReply,
        _: grpc.Compression,
    ) !grpc.StreamReceiveAction {
        _ = context;
        // reply 为借用视图，仅在当前回调返回前有效。
        std.debug.print("recv: {s}\n", .{reply.message});
        return .continue_receiving; // 处理不过来时可返回 .pause 触发背压。
    }

    fn onTerminal(
        context: ?*anyopaque,
        _: grpc_pb.ClientStreamView(demo.EchoRequest),
        status: grpc.Status,
        _: *const grpc.Metadata,
        local_err: ?anyerror,
    ) void {
        const self: *@This() = @ptrCast(@alignCast(context.?));
        if (local_err) |err| std.debug.print("local error: {s}\n", .{@errorName(err)});
        std.debug.print("status: {t}\n", .{status.code});
        self.done.set(self.io);
    }
};

const StreamingApi = demo.StreamingEchoService(void, error{});
var receiver = Receiver{ .io = io };
var client = grpc_pb.ServiceClient(StreamingApi).init(&channel);

// 1. 打开流并传入事件回调（可选 on_writable 用于出站队列满时重试发送）。
var call = try client.openStream(callback_allocator, "Chat", .{}, .{
    .context = &receiver,
    .on_message = Receiver.onMessage,
    .on_terminal = Receiver.onTerminal,
});
defer call.deinit();

// 2. 驱动发送并半关闭发送端，然后等待 onTerminal 触发完成信号。
try call.send(send_allocator, demo.EchoRequest{ .message = "hello" }, .{});
try call.closeSend();
receiver.done.waitUncancelable(io);
```

- 类型化流式接口（`ServiceClient` 与 `StreamRegistration`）保留原生传输层的全部语义，不会引入隐式无界队列；如果希望用顺序循环代替回调，可改用[异步 RPC（`std.Io` / `zio`）](task-based.zh.md)。
- 回调中收到的解码消息属于**借用视图**，仅在当前回调返回前有效；`send` 使用临时编码缓冲区，完整保留 `WouldBlock`、`on_writable`、暂停与恢复接收、取消以及逐消息压缩能力（详见[流式调用](streaming.zh.md)）。
- 在 `Server` 和所有活跃流停止之前，注册对象、上下文及分配器均须保持在稳定地址上。

## 4. 不使用 Protobuf（原始字节模式）

如果项目直接收发原始 Protobuf 字节或其他序列化格式（例如 FlatBuffers、自定义二进制帧）：

- 在 `build.zig` 中保持 `.protobuf = false`，仅导入 `grpc_lite`，无需拉取或编译 `zig-protobuf` 与 `protoc`。
- 直接使用 `Channel.callUnary`、`Channel.callUnaryAsync`、`Channel.openStream` 与 `Server.registerUnary` / `Server.registerStream` 收发 `[]const u8` 原始载荷。

具体用法请直接阅读后续各调用章节。

## 下一步

- 前往[一般调用（Unary 与 Channel）](channels-and-unary.zh.md)学习发起 Unary 请求、超时与取消、主机名解析和断线重连。
- 需要连续发送或接收多条消息，查看[流式调用](streaming.zh.md)。
- 希望在 `std.Io` / `zio` 任务中用顺序代码编写异步 RPC，查看[异步 RPC（`std.Io` / `zio`）](task-based.zh.md)。

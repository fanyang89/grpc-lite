---
title: tcmalloc 与性能剖析
description: 使用 tcmalloc 替换分配器并查询内存属性，启用 gperftools CPU 与堆剖析、受保护采样，以及内置低开销时钟和基准测试。
---

# tcmalloc 与性能剖析

Linux 构建提供可选的 **gperftools** 集成（含 `tcmalloc` 分配器、运行期内存属性查询、CPU 与堆剖析及受保护采样），并内置硬件周期计数器时钟（`fast_clock`）与代表性传输基准测试。

## 1. 接入 `tcmalloc` 与分配器控制

在源码仓库中，先准备 gperftools 依赖：

```sh
mise run prepare-gperftools
```

在下游 Zig 项目的 `build.zig` 中，按需传入 `.tcmalloc` 与 `.gperftools` 选项并导入 `grpc_lite_gperftools`：

```zig
const grpc = b.dependency("grpc_lite", .{
    .target = target,
    .optimize = optimize,
    .tcmalloc = true,    // 仅替换分配器时可设 .gperftools = false
    .gperftools = true,  // 开启剖析接口（默认同时启用 .tcmalloc = true）
});
exe.root_module.addImport("grpc_lite_gperftools", grpc.module("grpc_lite_gperftools"));
```

三种选项组合的差异如下：

| 构建选项 | 启用能力 | 适用场景 |
| --- | --- | --- |
| `.tcmalloc = true, .gperftools = false` | 仅精简 `tcmalloc`（替换进程 C 分配器） | 生产环境使用 `tcmalloc`，不编入 CPU 与堆剖析器 |
| `.gperftools = true` | `tcmalloc` + CPU 剖析 + 堆剖析 + 受保护采样 | 开发或压测期间全面排查 CPU 与堆内存 |
| `.gperftools = true, .tcmalloc = false` | 仅 CPU 剖析（保留系统默认 C 分配器） | 只采集 CPU 热点、不替换应用内存分配器 |

### 使用 `tcmalloc` 分配与查询内存指标

启用 `tcmalloc` 后，底层 `nghttp2`、`c-ares` 等 C 依赖会自动使用 `tcmalloc`；Zig 代码可传入 `perf.allocator`（内部绑定 `std.heap.c_allocator`），让 Zig 与 C 依赖共享同一个内存池并读取实时指标：

```zig
const std = @import("std");
const grpc = @import("grpc_lite");
const perf = @import("grpc_lite_gperftools");

pub fn main() !void {
    const allocator = perf.allocator;
    var server = try grpc.Server.init(allocator, .{ .port = 50051 });
    defer server.deinit();

    // 查询 tcmalloc 实时数值指标，或主动向内核归还空闲页：
    if (perf.has_tcmalloc) {
        if (perf.getNumericProperty("generic.current_allocated_bytes")) |bytes| {
            std.debug.print("allocated: {d} bytes\n", .{bytes});
        }
        perf.releaseFreeMemory();
    }
}
```

常用 `MallocExtension` 接口如下（均在未启用对应编译选项时触发 `@compileError`，可先用 `perf.has_tcmalloc` / `perf.has_cpu_profiler` / `perf.has_heap_profiler` 编译期判断）：

- `perf.owns(ptr)`：判断指针是否归 `tcmalloc` 堆管理。
- `perf.getNumericProperty(name)`：读取 `generic.current_allocated_bytes`、`generic.heap_size`、`tcmalloc.pageheap_free_bytes` 等运行期字节指标。
- `perf.releaseFreeMemory()`：触发 `tcmalloc` 将空闲内存页归还给操作系统。

> **平台与 Sanitizer 约束：** `gperftools` 与 `tcmalloc` 仅支持 **Linux**，且 `tcmalloc` 不能与 ThreadSanitizer（`-Dsanitize-thread=true`）同时启用。源码仓库内可用 `mise run build-gperftools` 与 `mise run test-gperftools` 验证集成。

## 2. gperftools CPU 剖析、堆剖析与受保护采样

### CPU 剖析

启用 `.gperftools = true` 后，可在代码中按需启停进程级 CPU 剖析，也支持直接通过环境变量 `CPUPROFILE` 控制：

```zig
const perf = @import("grpc_lite_gperftools");

try perf.startCpuProfiler("server.prof");
defer perf.stopCpuProfiler();

// 也可中途检查状态或手动刷盘：
if (perf.cpuProfilerRunning()) perf.flushCpuProfiler();
```

### 堆剖析与受保护分配采样

堆剖析需要同时开启 `.gperftools = true` 与 `.tcmalloc = true`（`perf.has_heap_profiler == true`），也支持通过环境变量 `HEAPPROFILE` 控制：

```zig
const perf = @import("grpc_lite_gperftools");

perf.startHeapProfiler("server-heap"); // 生成 server-heap.0001.heap 等文件
defer perf.stopHeapProfiler();

// 在关键阶段（如压测稳定后）主动转储一次堆剖析文件：
perf.dumpHeapProfile("steady-state");

// 开启受保护采样（Guarded Sampling），低开销抽样捕获越界写或释放后使用：
perf.setGuardedSamplingInterval(4096);
perf.activateGuardedSampling();
```

## 3. 内置低开销硬件时钟（`fast_clock`）

- **自动预热与使用场景：** `Server` 与 `Channel` 启动时会自动完成 10 ms 初始频率采样，无需额外配置。grpc-lite 内部将其用于高频 RPC 超时检查、连接空闲与序言超时管理以及 Happy Eyeballs 竞速计时，避免在热路径频繁触发系统调用。
- **硬件源严格校验：** 底层通过 `libcpucycles` 读取周期计数器，仅接受稳定的时钟实现（`amd64-tsc`、`amd64-tscasm`、`x86-tsc`、`x86-tscasm` 与 `arm64-vct`）：x86 / x86_64 需同时具备 `/proc/cpuinfo` 中的 `constant_tsc`、`nonstop_tsc` 标志及 `/sys/devices/system/clocksource/clocksource0/available_clocksource` 中的 `tsc`，ARM64 需具备 `arch_sys_counter`。
- **周期性校准与安全回退：** 时钟每隔 100 ms 自动向系统单调时钟重新校准一次，误差容忍为 2 ms，并在关键超时到期判定前额外核验单调时钟。当检测到不支持的实现、不稳定平台、频率异常、计数倒退、换算溢出、运行期漂移或启用 ThreadSanitizer 时，自动回退至内核单调时钟。

`grpc.internal` 提供了诊断与基准测试辅助接口（属于内部命名空间，不纳入稳定公共 API 承诺），可用于确认当前进程是否正在使用硬件周期时钟及回退原因（健康时 `fastClockFallbackReason()` 返回 `"none"`，回退时返回具体原因标签，如 `"unsupported_implementation"`、`"unstable_platform"`、`"runtime_drift"`）：

```zig
const uses_cycles = grpc.internal.fastClockUsesCpuCycles();
const impl_name = grpc.internal.fastClockImplementation();
const fallback = grpc.internal.fastClockFallbackReason();
const now_ns = grpc.internal.fastNowNs(io);
```

## 4. 分配器选型建议

开发与测试阶段建议对 `Channel.init` / `Server.init` 使用 Zig `DebugAllocator` 检查内存泄漏（如启用 `zio`，不要把 `std_options_debug_io` 替换为 `zio.debug_io`，见[异步 RPC](../zig/task-based.zh.md#缓冲分配与所有权)）；生产压测与上线部署推荐使用 `tcmalloc`（`perf.allocator`）配合 `.tcmalloc = true`，避免 Zig 与底层 C 依赖各自维护独立堆池。

## 5. 内置基准测试

在源码目录运行内置压测工具对比不同传输形态的性能表现：

```sh
mise run bench -- --scenario bidi-ping-pong --transport typed
mise run bench -- --reactors=4 --channels=16 --streams=512
mise run bench-all
```

- **场景：** `unary`、`bidi-ping-pong` 与 `bidi-throughput`。
- **常用参数：** `--warmup`、`--duration`、`--streams`、`--channels`、`--reactors`、`--pipeline`、`--payload-bytes`、`--payload-pattern` 与 `--compression`。
- **分离对端与 JSON 输出：** 使用 `mise run bench-server` 与 `mise run bench-client` 分别运行服务端与客户端。输出为 JSON（`--compact` 单行输出）。

### 解读压测结果

- **载荷校验会消耗客户端 CPU：** 所有原生与类型化场景均按长度与 `XXH64` 摘要校验响应（JSON 记录为 `payload_validation: "length-and-xxhash64"`）：预热前计算一次期望摘要，并在每次响应时完整计算哈希。这一概率性校验可能限制客户端吞吐，对比数据时请保持相同的校验配置。（选用 `std.hash.XxHash64` 是为了绕开 Zig 0.17 在 `std.mem.eql` 与 `std.hash.XxHash3` 上观察到的向量加载代码生成退化。）
- **统计口径按已完成交换与应用载荷计费：** 计数统计预热之后已完成的交换次数，而非发送队列入队数；字节数为应用载荷字节数，而非 HTTP/2 网络传输字节数。`unary` 计数单位为 RPC 次数，双向场景为持久流上的消息条数。类型化 Unary 压测包含 Protobuf 编解码与阻塞工作线程开销，不可直接视作纯传输层对比。
- **默认采用固定并发模型：** 工具等待当前请求完成后再发起下一批，并在有界关闭阶段允许符合条件的请求完成收尾；百分位与均值可能使用确定性水塘采样（reservoir sampling）。跨次对比请保持负载、硬件、分配器与构建参数一致，测试多 Reactor 扩展时请至少配置与 `reactor_count` 相等数量的 `Channel`。

使用 `mise run bench -- --arrival-rate=1000 --streams=32` 可按固定速率发起 raw unary RPC。所有 Channel 共享目标速率，`--streams` 限制在途请求总数。预热和测量使用相同速率，各窗口从起点开始调度，不含终点。调度线程醒晚时只尝试最近一次到达；错过调度（`rejected_missed`）、没有空闲槽位（`rejected_capacity`）或 Channel 拒绝准入（`rejected_admission`）均不排队、不补发。测量结束后停止发起请求，最多等待 5 秒，再关闭仍有在途请求的 Channel。

按计划到达时间统计：`offered = completed + rejected + timed_out + failed`。延迟从计划到达算到成功完成，包含排空期间完成的请求。解读 P99 时应同时查看拒绝和超时数；`rejected_missed` 也可能来自发压端调度延迟。仅有拒绝时进程正常退出；RPC 失败、超时或排空超时时，客户端先输出 JSON，再以非零状态退出。

## 下一步

- 结合[指标与调优](tuning-and-snapshots.zh.md)采集运行指标与 `tcmalloc` 内存统计，进行受控容量扫描。
- 压测高并发流前在[资源限制](resource-limits.zh.md)核对配额默认值。

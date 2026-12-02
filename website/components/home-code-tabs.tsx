import { highlight } from 'fumadocs-core/highlight';
import type { Locale } from '@/lib/i18n';
import {
  HomeCodeTabsClient,
  type HomeCodeTabItem,
  type TabKey,
} from '@/components/home-code-tabs-client';

type RawTabItem = {
  key: TabKey;
  label: string;
  filename: string;
  lang: 'zig' | 'cpp';
  code: string;
};

const tabsByLocale: Record<Locale, RawTabItem[]> = {
  en: [
    {
      key: 'zig-task',
      label: 'Zig (Task-based)',
      filename: 'client.zig',
      lang: 'zig',
      code: `const grpc = @import("grpc_lite");
const rpc = @import("grpc_lite_async");
const pb = @import("grpc_lite_protobuf_async");
const demo = @import("demo_proto");

var channel = try grpc.Channel.init(allocator, "127.0.0.1:50051", .{});
defer channel.deinit();

var client = rpc.Client.init(allocator, io, &channel);
var stub = pb.ServiceClient(demo.EchoService(void, anyerror)).init(&client);

var result = try stub.callUnary(allocator, "Echo", .{ .message = "hello" }, .{
    .timeout_ns = 5 * std.time.ns_per_s,
});
defer result.deinit();`,
    },
    {
      key: 'zig-stream',
      label: 'Zig (Raw Streaming)',
      filename: 'stream.zig',
      lang: 'zig',
      code: `const grpc = @import("grpc_lite");

var runtime = try grpc.Runtime.init();
defer runtime.deinit();

var channel = try grpc.Channel.init(allocator, "api.example.com:50051", .{
    .runtime = &runtime,
    .reconnect = .{ .allow_initial_offline = true },
});
defer channel.deinit();

var stream = try channel.openStream("/demo.StreamingEchoService/Chat", .{}, callbacks);
defer stream.deinit();

try stream.send(protobuf_wire_bytes, .{});
try stream.closeSend();`,
    },
    {
      key: 'cpp',
      label: 'C++ (grpcpp Facade)',
      filename: 'client.cc',
      lang: 'cpp',
      code: `#include "echo.grpc.pb.h"
#include <grpcpp/grpcpp.h>

auto channel = grpc::CreateChannel(
    "127.0.0.1:50051", grpc::InsecureChannelCredentials());
auto stub = demo::EchoService::NewStub(channel);

demo::EchoRequest request;
request.set_message("hello");
demo::EchoReply response;
grpc::ClientContext context;

grpc::Status status = stub->Echo(&context, request, &response);`,
    },
  ],
  zh: [
    {
      key: 'zig-task',
      label: 'Zig（任务式异步）',
      filename: 'client.zig',
      lang: 'zig',
      code: `const grpc = @import("grpc_lite");
const rpc = @import("grpc_lite_async");
const pb = @import("grpc_lite_protobuf_async");
const demo = @import("demo_proto");

var channel = try grpc.Channel.init(allocator, "127.0.0.1:50051", .{});
defer channel.deinit();

var client = rpc.Client.init(allocator, io, &channel);
var stub = pb.ServiceClient(demo.EchoService(void, anyerror)).init(&client);

var result = try stub.callUnary(allocator, "Echo", .{ .message = "hello" }, .{
    .timeout_ns = 5 * std.time.ns_per_s,
});
defer result.deinit();`,
    },
    {
      key: 'zig-stream',
      label: 'Zig（原生流式）',
      filename: 'stream.zig',
      lang: 'zig',
      code: `const grpc = @import("grpc_lite");

var runtime = try grpc.Runtime.init();
defer runtime.deinit();

var channel = try grpc.Channel.init(allocator, "api.example.com:50051", .{
    .runtime = &runtime,
    .reconnect = .{ .allow_initial_offline = true },
});
defer channel.deinit();

var stream = try channel.openStream("/demo.StreamingEchoService/Chat", .{}, callbacks);
defer stream.deinit();

try stream.send(protobuf_wire_bytes, .{});
try stream.closeSend();`,
    },
    {
      key: 'cpp',
      label: 'C++（grpcpp 兼容层）',
      filename: 'client.cc',
      lang: 'cpp',
      code: `#include "echo.grpc.pb.h"
#include <grpcpp/grpcpp.h>

auto channel = grpc::CreateChannel(
    "127.0.0.1:50051", grpc::InsecureChannelCredentials());
auto stub = demo::EchoService::NewStub(channel);

demo::EchoRequest request;
request.set_message("hello");
demo::EchoReply response;
grpc::ClientContext context;

grpc::Status status = stub->Echo(&context, request, &response);`,
    },
  ],
};

export async function HomeCodeTabs({ lang }: { lang: Locale }) {
  const rawTabs = tabsByLocale[lang];
  const highlightedTabs: HomeCodeTabItem[] = await Promise.all(
    rawTabs.map(async (tab) => {
      const highlighted = await highlight(tab.code, {
        lang: tab.lang,
        themes: {
          light: 'github-light',
          dark: 'github-dark',
        },
        defaultColor: false,
        components: {
          pre: ({ className, style: _style, ...props }) => (
            <pre
              {...props}
              className={`${className ?? 'shiki'} overflow-x-auto bg-transparent py-5 text-[13px] leading-6 font-mono`}
            />
          ),
          code: ({ className, ...props }) => (
            <code {...props} className={`${className ?? ''} grid min-w-max`} />
          ),
        },
      });

      return {
        key: tab.key,
        label: tab.label,
        filename: tab.filename,
        highlighted,
      };
    }),
  );

  return <HomeCodeTabsClient tabs={highlightedTabs} />;
}

import Link from 'next/link';
import { notFound } from 'next/navigation';
import { HomeLayout } from 'fumadocs-ui/layouts/home';
import { HomeCodeTabs } from '@/components/home-code-tabs';
import { baseOptions } from '@/lib/layout.shared';
import { i18n, isLocale, type Locale } from '@/lib/i18n';

const copyByLocale: Record<
  Locale,
  {
    eyebrow: string;
    titleTop: string;
    titleSub: string;
    subtitle: string;
    primaryCta: string;
    zigCta: string;
    cppCta: string;
    tracksHeading: string;
    tracks: { title: string; badge: string; description: string; href: string; cta: string }[];
    pillarsHeading: string;
    pillars: { title: string; description: string }[];
    compatPrefix: string;
    compatLink: string;
  }
> = {
  en: {
    eyebrow: 'ZIG · C · C++ · HTTP/2',
    titleTop: 'gRPC, without',
    titleSub: 'the bloat.',
    subtitle:
      'A lightweight, streaming-first gRPC runtime built on nghttp2 and libxev. Wire-compatible with official gRPC peers, with explicit ownership, bounded backpressure, and a deliberately small core.',
    primaryCta: 'Read the docs →',
    zigCta: 'Zig quickstart',
    cppCta: 'C & C++ guide',
    tracksHeading: 'Choose your path',
    tracks: [
      {
        title: 'Zig',
        badge: 'Native runtime',
        description:
          'Raw event-driven unary & full-duplex streams, sequential std.Io / zio tasks, optional zig-protobuf adapters, and native TLS/mTLS.',
        href: '/en/docs/zig/getting-started',
        cta: 'Start with Zig →',
      },
      {
        title: 'C & C++',
        badge: 'ABI & grpcpp facade',
        description:
          'Stable C ABI, focused synchronous grpcpp facade, and no-Zig transpiled-C release bundles for Linux x86_64 and ARM64.',
        href: '/en/docs/c-cpp/getting-started',
        cta: 'Start with C & C++ →',
      },
      {
        title: 'Operations',
        badge: 'Production readiness',
        description:
          'Configure client resource budgets and server connection caps, use built-in async logging, live operational metrics, and tcmalloc / gperftools profiling, and upgrade safely.',
        href: '/en/docs/operations/resource-limits',
        cta: 'View operations →',
      },
    ],
    pillarsHeading: 'Why grpc-lite',
    pillars: [
      {
        title: 'Fast builds, minimal footprint',
        description:
          'Skip the heavy full-stack gRPC build graph. A deliberately small core with no xDS, reflection, or substitute Abseil headers, plus no-Zig transpiled-C bundles for fast CMake builds.',
      },
      {
        title: 'High performance, predictable resources',
        description:
          'Built on nghttp2 and multi-reactor Linux io_uring with epoll fallback (libxev) with no hidden schedulers or unbounded queues. Explicit allocators, admission caps, and deterministic teardown keep overhead predictable.',
      },
      {
        title: 'Ergonomic APIs for Zig, C & C++',
        description:
          'Typed codegen and sequential std.Io / zio tasks for Zig, a familiar synchronous grpcpp facade for C++, and a stable C ABI—with Protobuf optional so you can get running in minutes.',
      },
      {
        title: 'Full-duplex streaming, wire-compatible',
        description:
          'Native unary, client-, server-, and bidirectional streaming with two-way backpressure, explicit half-close, cancellation, and per-message gzip, verified against official grpc-go interop suites.',
      },
    ],
    compatPrefix: 'Linux x86_64 & ARM64 (io_uring / epoll) · ',
    compatLink: 'Compatibility & scope matrix →',
  },
  zh: {
    eyebrow: 'ZIG · C · C++ · HTTP/2',
    titleTop: '轻量、流式优先的',
    titleSub: 'gRPC 运行时。',
    subtitle:
      '面向 Zig、C 与 C++ 的小内核 gRPC 运行时，支持标准 HTTP/2 协议互通，提供显式内存所有权、有界背压与可控的资源边界。',
    primaryCta: '阅读文档 →',
    zigCta: 'Zig 快速开始',
    cppCta: 'C 与 C++ 指南',
    tracksHeading: '选择接入路径',
    tracks: [
      {
        title: 'Zig',
        badge: '原生运行时',
        description:
          '原生事件驱动的 Unary 与全双工流式调用、基于 std.Io / zio 的顺序式任务接口、可选 zig-protobuf 适配以及原生 TLS / mTLS。',
        href: '/zh/docs/zig/getting-started',
        cta: '进入 Zig 文档 →',
      },
      {
        title: 'C 与 C++',
        badge: 'C ABI 与 grpcpp 兼容层',
        description:
          '稳定的 C ABI、聚焦常用同步能力的 grpcpp 兼容层，以及可在 Linux x86_64 和 ARM64 上无需 Zig 直接用 CMake 构建的转译 C 发布包。',
        href: '/zh/docs/c-cpp/getting-started',
        cta: '进入 C/C++ 文档 →',
      },
      {
        title: '运维与生产',
        badge: '容量与可观测性',
        description:
          '配置客户端资源配额与服务端连接上限，使用内置异步日志、运行指标与 tcmalloc / gperftools 剖析，并按兼容清单安全升级。',
        href: '/zh/docs/operations/resource-limits',
        cta: '查看运维指南 →',
      },
    ],
    pillarsHeading: '为什么选择 grpc-lite',
    pillars: [
      {
        title: '编译快，依赖精简',
        description:
          '告别庞大复杂的全量 gRPC 编译链。精简小内核不引入 xDS、反射或替代性 Abseil 头文件；C / C++ 也可直接通过转译 C 发布包用 CMake 快速集成，无需安装 Zig。',
      },
      {
        title: '高性能，资源可控',
        description:
          '基于 nghttp2 与 Linux io_uring（不可用时自动使用 epoll）的 libxev多 Reactor 架构，无隐式全局调度或无界队列。显式分配器、配额上限与确定性释放，让延迟与内存开销清晰可控。',
      },
      {
        title: '简单易用，按需接入',
        description:
          'Zig 提供类型化代码生成与顺序式 std.Io / zio 异步接口，C++ 提供熟悉的同步 grpcpp 兼容层，纯 C 提供稳定 ABI。Protobuf 按需开启，几分钟即可跑通首个服务。',
      },
      {
        title: '全双工流式，标准互通',
        description:
          '原生支持 Unary、客户端流、服务端流与双向流，具备双向背压、显式半关闭、主动取消与逐消息 gzip 压缩，持续通过官方 grpc-go 互操作与 HTTP/2 帧套件验证。',
      },
    ],
    compatPrefix: '支持 Linux x86_64 与 ARM64（io_uring / epoll）· ',
    compatLink: '查看兼容性与能力边界 →',
  },
};

export default async function LocalizedHomePage({
  params,
}: {
  params: Promise<{ lang: string }>;
}) {
  const { lang } = await params;
  if (!isLocale(lang)) notFound();

  const t = copyByLocale[lang];

  return (
    <HomeLayout {...baseOptions(lang)}>
      <div className="relative mx-auto w-full max-w-6xl px-6 py-16 md:py-24">
        <div aria-hidden className="hero-grid pointer-events-none absolute inset-0 -z-10 opacity-40" />

        <section className="grid items-center gap-10 lg:grid-cols-12">
          <div className="lg:col-span-6">
            <p className="mb-4 inline-flex items-center rounded-full border border-fd-border bg-fd-card px-3 py-1 font-mono text-xs text-fd-muted-foreground">
              {t.eyebrow}
            </p>
            <h1 className="text-4xl font-semibold tracking-tight md:text-6xl">
              {t.titleTop}
              <br />
              <span className="text-fd-muted-foreground">{t.titleSub}</span>
            </h1>
            <p className="mt-6 max-w-xl text-base leading-7 text-fd-muted-foreground md:text-lg">
              {t.subtitle}
            </p>
            <div className="mt-8 flex flex-wrap gap-3">
              <Link
                href={`/${lang}/docs`}
                className="rounded-full bg-fd-primary px-6 py-2.5 text-sm font-medium text-fd-primary-foreground transition-opacity hover:opacity-90"
              >
                {t.primaryCta}
              </Link>
              <Link
                href={`/${lang}/docs/zig/getting-started`}
                className="rounded-full border border-fd-border bg-fd-background px-5 py-2.5 text-sm font-medium transition-colors hover:bg-fd-accent"
              >
                {t.zigCta}
              </Link>
              <Link
                href={`/${lang}/docs/c-cpp/getting-started`}
                className="rounded-full border border-fd-border bg-fd-background px-5 py-2.5 text-sm font-medium transition-colors hover:bg-fd-accent"
              >
                {t.cppCta}
              </Link>
            </div>
          </div>

          <div className="lg:col-span-6">
            <HomeCodeTabs lang={lang} />
          </div>
        </section>

        <section className="mt-20">
          <h2 className="text-sm font-semibold uppercase tracking-wider text-fd-muted-foreground">
            {t.tracksHeading}
          </h2>
          <div className="mt-4 grid gap-5 md:grid-cols-3">
            {t.tracks.map((track) => (
              <Link
                key={track.title}
                href={track.href}
                className="group flex flex-col justify-between rounded-2xl border border-fd-border bg-fd-card p-6 transition-colors hover:border-fd-primary/50"
              >
                <div>
                  <div className="flex items-center justify-between gap-2">
                    <h3 className="text-lg font-semibold">{track.title}</h3>
                    <span className="rounded-md bg-fd-muted px-2 py-0.5 font-mono text-[11px] text-fd-muted-foreground">
                      {track.badge}
                    </span>
                  </div>
                  <p className="mt-3 text-sm leading-6 text-fd-muted-foreground">{track.description}</p>
                </div>
                <span className="mt-5 text-sm font-medium text-fd-primary group-hover:underline">
                  {track.cta}
                </span>
              </Link>
            ))}
          </div>
        </section>

        <section className="mt-16">
          <h2 className="text-sm font-semibold uppercase tracking-wider text-fd-muted-foreground">
            {t.pillarsHeading}
          </h2>
          <div className="mt-4 grid gap-5 md:grid-cols-2">
            {t.pillars.map((item) => (
              <div key={item.title} className="rounded-2xl border border-fd-border bg-fd-card/60 p-6">
                <h3 className="font-semibold">{item.title}</h3>
                <p className="mt-2 text-sm leading-6 text-fd-muted-foreground">{item.description}</p>
              </div>
            ))}
          </div>
        </section>

        <p className="mt-12 text-sm text-fd-muted-foreground">
          {t.compatPrefix}
          <Link href={`/${lang}/docs/compatibility`} className="font-medium text-fd-foreground underline underline-offset-4">
            {t.compatLink}
          </Link>
        </p>
      </div>
    </HomeLayout>
  );
}

export function generateStaticParams() {
  return i18n.languages.map((lang) => ({ lang }));
}

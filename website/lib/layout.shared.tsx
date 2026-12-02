import type { BaseLayoutProps } from 'fumadocs-ui/layouts/shared';
import type { Locale } from './i18n';

const navLabels: Record<Locale, { docs: string; zig: string; cCpp: string; ops: string }> = {
  en: {
    docs: 'Docs',
    zig: 'Zig',
    cCpp: 'C & C++',
    ops: 'Operations',
  },
  zh: {
    docs: '文档',
    zig: 'Zig',
    cCpp: 'C 与 C++',
    ops: '运维与生产',
  },
};

export function baseOptions(lang: Locale): BaseLayoutProps {
  const labels = navLabels[lang];
  return {
    i18n: true,
    nav: {
      title: <span className="font-mono font-semibold tracking-tight">grpc-lite</span>,
      url: `/${lang}`,
    },
    githubUrl: 'https://github.com/fanyang89/grpc-lite',
    links: [
      { text: labels.docs, url: `/${lang}/docs`, active: 'url' },
      { text: labels.zig, url: `/${lang}/docs/zig/getting-started`, active: 'nested-url' },
      { text: labels.cCpp, url: `/${lang}/docs/c-cpp/getting-started`, active: 'nested-url' },
      { text: labels.ops, url: `/${lang}/docs/operations/resource-limits`, active: 'nested-url' },
    ],
  };
}

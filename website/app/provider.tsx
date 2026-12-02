'use client';

import dynamic from 'next/dynamic';
import { useEffect, type ReactNode } from 'react';
import { usePathname } from 'next/navigation';
import { RootProvider } from 'fumadocs-ui/provider/next';
import SearchDialog from '@/components/search';
import { i18n, i18nUI, isLocale, type Locale } from '@/lib/i18n';

const DevAgentation =
  process.env.NODE_ENV === 'development'
    ? dynamic(() => import('agentation').then((mod) => mod.Agentation), { ssr: false })
    : null;

export function Provider({ children }: { children: ReactNode }) {
  const pathname = usePathname();
  const segment = pathname?.split('/')[1] ?? '';
  const lang: Locale = isLocale(segment) ? segment : i18n.defaultLanguage;

  useEffect(() => {
    document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
  }, [lang]);

  return (
    <RootProvider search={{ SearchDialog }} i18n={i18nUI.provider(lang)}>
      {children}
      {DevAgentation ? <DevAgentation /> : null}
    </RootProvider>
  );
}

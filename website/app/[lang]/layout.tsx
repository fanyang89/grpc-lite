import type { Metadata } from 'next';
import type { ReactNode } from 'react';
import { notFound } from 'next/navigation';
import { i18n, isLocale, type Locale } from '@/lib/i18n';

type Props = {
  children: ReactNode;
  params: Promise<{ lang: string }>;
};

const metadataByLocale: Record<Locale, Metadata> = {
  en: {
    title: { default: 'grpc-lite', template: '%s | grpc-lite' },
    description: 'A lightweight, streaming-first gRPC runtime for Zig, C, and C++.',
  },
  zh: {
    title: { default: 'grpc-lite', template: '%s | grpc-lite' },
    description: '面向 Zig、C 与 C++ 的轻量级、流式优先 gRPC 运行时。',
  },
};

export default async function LangLayout({ children, params }: Props) {
  const { lang } = await params;
  if (!isLocale(lang)) notFound();

  return <>{children}</>;
}

export function generateStaticParams() {
  return i18n.languages.map((lang) => ({ lang }));
}

export async function generateMetadata({ params }: { params: Promise<{ lang: string }> }): Promise<Metadata> {
  const { lang } = await params;
  if (!isLocale(lang)) return metadataByLocale.en;
  return metadataByLocale[lang];
}

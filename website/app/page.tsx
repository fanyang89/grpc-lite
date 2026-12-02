import Link from 'next/link';
import { LocaleRedirect } from '@/components/locale-redirect';

export default function RootRedirectPage() {
  return (
    <main className="mx-auto flex min-h-screen max-w-md flex-col items-center justify-center px-6 text-center">
      <meta httpEquiv="refresh" content="0; url=en/" />
      <LocaleRedirect />
      <p className="font-mono text-sm text-fd-muted-foreground">grpc-lite</p>
      <h1 className="mt-2 text-2xl font-semibold tracking-tight">Choose a language / 选择语言</h1>
      <div className="mt-6 flex gap-3">
        <Link href="/en" className="rounded-full bg-fd-primary px-5 py-2.5 text-sm font-medium text-fd-primary-foreground">
          English
        </Link>
        <Link href="/zh" className="rounded-full border bg-fd-background px-5 py-2.5 text-sm font-medium">
          中文
        </Link>
      </div>
    </main>
  );
}

import Link from 'next/link';

export default function LegacyDocsRedirectPage() {
  return (
    <main className="mx-auto flex min-h-screen max-w-md flex-col items-center justify-center px-6 text-center">
      <meta httpEquiv="refresh" content="0; url=../en/docs/" />
      <p className="font-mono text-sm text-fd-muted-foreground">grpc-lite</p>
      <h1 className="mt-2 text-xl font-semibold">Redirecting to documentation…</h1>
      <div className="mt-6 flex gap-3">
        <Link href="/en/docs" className="rounded-full bg-fd-primary px-5 py-2.5 text-sm font-medium text-fd-primary-foreground">
          English Docs
        </Link>
        <Link href="/zh/docs" className="rounded-full border bg-fd-background px-5 py-2.5 text-sm font-medium">
          中文文档
        </Link>
      </div>
    </main>
  );
}

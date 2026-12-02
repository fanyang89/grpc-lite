'use client';

import { useState, type ReactNode } from 'react';

export type TabKey = 'zig-task' | 'zig-stream' | 'cpp';

export type HomeCodeTabItem = {
  key: TabKey;
  label: string;
  filename: string;
  highlighted: ReactNode;
};

export function HomeCodeTabsClient({ tabs }: { tabs: HomeCodeTabItem[] }) {
  const [active, setActive] = useState<TabKey>('zig-task');
  const current = tabs.find((tab) => tab.key === active) ?? tabs[0];

  return (
    <div className="overflow-hidden rounded-2xl border border-fd-border bg-fd-card shadow-sm">
      <div className="flex flex-wrap items-center justify-between gap-2 border-b border-fd-border bg-fd-muted/40 px-4 py-2.5">
        <div className="flex flex-wrap gap-1.5" role="tablist">
          {tabs.map((tab) => {
            const isActive = tab.key === current.key;
            return (
              <button
                key={tab.key}
                type="button"
                role="tab"
                aria-selected={isActive}
                onClick={() => setActive(tab.key)}
                className={`cursor-pointer rounded-lg px-3 py-1.5 text-xs font-medium transition-colors ${
                  isActive
                    ? 'bg-fd-primary text-fd-primary-foreground'
                    : 'text-fd-muted-foreground hover:bg-fd-accent hover:text-fd-accent-foreground'
                }`}
              >
                {tab.label}
              </button>
            );
          })}
        </div>
        <span className="font-mono text-xs text-fd-muted-foreground">{current.filename}</span>
      </div>
      <div>{current.highlighted}</div>
    </div>
  );
}

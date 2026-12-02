'use client';

import { useEffect } from 'react';

export function LocaleRedirect() {
  useEffect(() => {
    const preferred = navigator.language.toLowerCase().startsWith('zh') ? 'zh' : 'en';
    window.location.replace(`/grpc-lite/${preferred}/`);
  }, []);

  return null;
}

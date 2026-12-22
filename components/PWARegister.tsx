"use client";

import { useEffect } from 'react';

export default function PWARegister() {
  useEffect(() => {
    if (!('serviceWorker' in navigator)) return;
    // Register only the production worker. Development should always use fresh files.
    if (process.env.NODE_ENV !== 'production') return;
    void navigator.serviceWorker.register('/sw.js', { scope: '/' }).catch(error => {
      console.error('SPLITR service worker registration failed:', error);
    });
  }, []);

  return null;
}

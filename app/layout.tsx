import type { Metadata, Viewport } from 'next';
import PWARegister from '../components/PWARegister';
import './globals.css';

export const metadata: Metadata = {
  applicationName: 'SPLITR',
  title: 'SPLITR — good times, squared up',
  description: 'Shared expenses for the people you share life with.',
  manifest: '/manifest.json',
  icons: {
    icon: [
      { url: '/splitr-mark.svg', type: 'image/svg+xml' },
      { url: '/icons/splitr-192.png', sizes: '192x192', type: 'image/png' },
      { url: '/icons/splitr-512.png', sizes: '512x512', type: 'image/png' },
    ],
    shortcut: '/splitr-mark.svg',
    apple: [{ url: '/icons/splitr-180.png', sizes: '180x180', type: 'image/png' }],
  },
  appleWebApp: {
    capable: true,
    title: 'SPLITR',
    statusBarStyle: 'black-translucent',
  },
  formatDetection: { telephone: false },
};

export const viewport: Viewport = {
  width: 'device-width',
  initialScale: 1,
  viewportFit: 'cover',
  themeColor: '#101210',
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return <html lang="en"><body><PWARegister />{children}</body></html>;
}

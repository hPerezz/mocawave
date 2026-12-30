import type { Metadata } from 'next';
import { appName } from '@/lib/shared';
import { Provider } from '@/components/provider';
import './global.css';

export const metadata: Metadata = {
  title: { default: appName, template: `%s | ${appName}` },
  robots: { index: false, follow: false },
  icons: '/moca.png',
};

export default function Layout({ children }: LayoutProps<'/'>) {
  return (
    <html lang="pt-BR" suppressHydrationWarning>
      <body className="flex flex-col min-h-screen">
        <Provider>{children}</Provider>
      </body>
    </html>
  );
}

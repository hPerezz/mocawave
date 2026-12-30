import type { BaseLayoutProps } from 'fumadocs-ui/layouts/shared';
import { appName } from './shared';

export function baseOptions(): BaseLayoutProps {
  return {
    nav: {
      title: (
        <>
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img src="/moca.png" alt="" width={26} height={26} className="invert dark:invert-0" />
          {appName}
        </>
      ),
      url: '/docs',
    },
  };
}

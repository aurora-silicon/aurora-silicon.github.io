import { existsSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import { deriveSupport, sanitizeFeatureReports } from './src/lib/hv-derive.mjs';

const ROOT = fileURLToPath(new URL('./', import.meta.url));
const VIRTUAL_SUPPORT_ID = 'virtual:support-data';
const RESOLVED_VIRTUAL_SUPPORT_ID = '\0' + VIRTUAL_SUPPORT_ID;
const VIRTUAL_REPORTS_ID = 'virtual:feature-reports';
const RESOLVED_VIRTUAL_REPORTS_ID = '\0' + VIRTUAL_REPORTS_ID;

function loadHvStatus() {
  const cachePath = resolve(ROOT, '.cache/hv-status.json');
  const snapshotPath = resolve(ROOT, 'src/data/hv-status-snapshot.json');
  const hvPath = existsSync(cachePath) ? cachePath : snapshotPath;
  return JSON.parse(readFileSync(hvPath, 'utf8'));
}

function hvSupportPlugin() {
  return {
    name: 'aurora-hv-support',
    resolveId(id) {
      if (id === VIRTUAL_SUPPORT_ID) return RESOLVED_VIRTUAL_SUPPORT_ID;
      if (id === VIRTUAL_REPORTS_ID) return RESOLVED_VIRTUAL_REPORTS_ID;
    },
    load(id) {
      if (id === RESOLVED_VIRTUAL_REPORTS_ID) {
        const hvStatus = loadHvStatus();
        const reports = sanitizeFeatureReports(hvStatus.feature_reports ?? {}, hvStatus.boards ?? {});
        return `export default ${JSON.stringify(reports)};`;
      }
      if (id !== RESOLVED_VIRTUAL_SUPPORT_ID) return;
      const baseSupport = JSON.parse(readFileSync(resolve(ROOT, 'src/data/support.json'), 'utf8'));
      const devices = JSON.parse(readFileSync(resolve(ROOT, 'src/data/devices.json'), 'utf8'));
      const hvStatus = loadHvStatus();
      const derived = deriveSupport(baseSupport, hvStatus, devices);
      return `export default ${JSON.stringify(derived)};`;
    },
  };
}

export default defineConfig({
  site: 'https://aurorasilicon.org',
  trailingSlash: 'always',
  devToolbar: { enabled: false },
  vite: {
    plugins: [hvSupportPlugin()],
  },
  integrations: [
    starlight({
      title: 'Aurora Silicon',
      description: 'Linux on Apple Silicon Macs. Downloads, device support, and project documentation.',
      logo: { src: './src/assets/aurora-silicon-mark.svg', replacesTitle: false },
      favicon: '/favicon.svg',
      social: [
        { icon: 'github', label: 'GitHub', href: 'https://github.com/aurora-silicon' },
        { icon: 'x.com', label: 'X', href: 'https://x.com/aurorasilicon' },
        { icon: 'discord', label: 'Discord', href: 'https://discord.gg/DXmsSSc5aY' },
      ],
      customCss: ['./src/styles/docs.css'],
      // Support and Blog sit in the docs header, as in the site's main navigation.
      components: { SocialIcons: './src/components/DocsSocialIcons.astro' },
      editLink: {
        baseUrl: 'https://github.com/aurora-silicon/aurora-silicon.github.io/edit/main/',
      },
      head: [
        { tag: 'meta', attrs: { property: 'og:image', content: 'https://aurorasilicon.org/og-image.png' } },
        { tag: 'link', attrs: { rel: 'apple-touch-icon', href: '/apple-touch-icon.png' } },
        { tag: 'link', attrs: { rel: 'manifest', href: '/site.webmanifest' } },
        { tag: 'link', attrs: { rel: 'alternate', type: 'application/atom+xml', title: 'Aurora Silicon Blog (Atom)', href: '/atom.xml' } },
        { tag: 'link', attrs: { rel: 'alternate', type: 'application/rss+xml', title: 'Aurora Silicon Blog (RSS)', href: '/rss.xml' } },
      ],
      sidebar: [
        { label: 'Start here', items: [
          { label: 'Introduction', slug: 'docs' },
          { label: 'Download', slug: 'docs/download' },
          { label: 'Finish in Recovery', slug: 'docs/recovery' },
          { label: 'Troubleshooting', slug: 'docs/troubleshooting' },
          { label: 'FAQ', slug: 'docs/faq' },
          { label: 'Project overview', slug: 'docs/project' },
          { label: 'Attribution', slug: 'docs/attribution' },
        ] },
        { label: 'Learn Hardware', items: [
          { label: 'J tag guide', slug: 'docs/j-tags' },
          { label: 'Support records', slug: 'docs/hardware' },
        ] },
        { label: 'Linux', slug: 'docs/linux' },
        { label: 'Platform Security', slug: 'docs/platform-security' },
        { label: 'Contribute', items: [
          { label: 'Getting involved', slug: 'docs/contributing' },
          { label: 'Policies & guidelines', slug: 'docs/policies' },
        ] },
      ],
    }),
  ],
});

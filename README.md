# Aurora Silicon website

Aurora’s Linux-first project website, built with Astro and Starlight. The monochrome homepage lives at `/`; documentation lives at `/docs/`. Light and dark themes share the same preference. Color is reserved for the Aurora mark and feature status tints.

## Development

Use Node.js 22.12 or later.

```sh
npm ci
npm run dev
```

Before committing:

```sh
npm run check
npm run build
```

To serve the production build locally, use `npm run preview`.

On Linux ARM64 with a page size above 4 KB (including Apple Silicon’s 16 KB kernels), the build script compiles a matching native Pagefind once and caches it in `.cache/`. This requires Rust/Cargo on that machine. Other platforms use Starlight’s bundled binary. An existing `PAGEFIND_BINARY_PATH` or `PAGEFIND_EXTENDED_BINARY_PATH` is respected.

## Structure

- `src/pages/index.astro`: custom homepage, with Linux as the primary focus.
- `src/content/docs/docs/`: Markdown documentation served by Starlight.
- `src/styles/brand.css`: original Aurora brand tokens.
- `src/styles/home.css`: monochrome homepage layout and responsive styles.
- `src/components/MacBook.astro`: vector MacBook illustration with the official A mark.
- `src/pages/devices.astro`: standalone SoC and device-class feature support page.
- `src/pages/download.astro`: redirect to `/docs/download/`.
- `src/layouts/Site.astro`: shared minimal header, metadata, and social links.
- `src/components/DeviceFinder.astro`: device and SoC selection, feature pills, and report details.
- `src/data/devices.json`: 65-device catalog, including A18 Pro and M1 through M6, linking each Mac to its `hardware-validation` board page.
- `src/data/support.json`: site-owned feature profiles, series order, and fallback rows for boards or site-only features not yet recorded in `hardware-validation`.
- `src/data/hv-status-snapshot.json`: last-good fallback snapshot of `aurora-silicon/hardware-validation` `data/status.json` (including per-board validation rows and `feature_reports`), used if the build-time fetch fails.
- `src/lib/hv-derive.mjs`: derives per-device feature status, `hardware-validation` board/feature anchors, and receipt links from `hardware-validation` at build time (exposed to Astro via `virtual:support-data` and `virtual:feature-reports`).
- `scripts/fetch-hv.mjs`: fetches live `hardware-validation` `data/status.json` into `.cache/` before `astro build`, falling back safely to `src/data/hv-status-snapshot.json`.
- `scripts/parity-check.mjs`: diffs hand-edited support data against `hardware-validation`-derived status.
- `src/pages/stats.astro`, `src/components/InstallCounter.astro`, `src/lib/install-stats.mjs`: install statistics, loaded in the browser from the public totals of [`aurora-silicon/telemetry`](https://github.com/aurora-silicon/telemetry). If the service is down, the home page counter stays hidden and `/stats/` says so. `src/data/mac-models.json` names model identifiers.
- `src/lib/support.ts`: shared status labels, history lookup, and summaries used by the homepage and device page.
- `src/components/FeaturedDevice.astro`: a monochrome Neo feature summary with links to individual feature notes.
- `src/config.ts`: GitHub, X, Discord, and Omarchy Mac links.
- `src/styles/docs.css`: Starlight branding for light and dark themes.
- `public/brand/`: official master and platform marks.
- `BRAND-GUIDE.md`: the supplied Aurora brand guide.
- `public/`: brand-kit favicons, web manifest, and social preview image.
- `astro.config.mjs`: site metadata, documentation navigation, and integrations.
- `scripts/build.mjs`: production build, local ARM64 search compatibility, and search-index verification.

The supplied brand kit is the source of the logos, palette, and social image. Keep the marks intact and follow its placement rules. The site and documentation focus on Linux. Omarchy Mac has a dedicated homepage section linked to the Aurora repository.

The page base is pure black or white. Logos retain their brand colors; Working and Partial feature pills use restrained green and orange tints. The social preview is a matching vector composition rendered to PNG.

The dependency override for `postcss-selector-parser` selects its patched release while Starlight’s syntax-highlighting dependency still requests the older major.

The device catalog and project policies carry over from the previous site. The catalog links to existing Linux hardware reports; being listed does not establish support. Linux uses the normal A mark; the Tux mark is not used.

The hero Download button jumps to the Omarchy Mac section. Its Download button links to the Omarchy Mac repository.

Feature pills use Working, Partial, Untested, Not working, and Not recorded derived live from `aurora-silicon/hardware-validation` (`data/status.json`), with fallback rows in `support.json` for boards or site-only features not yet recorded there. Use Untested (`untested`) for hardware the kernel describes but that has not been run on that Mac. Where only older observations exist, they show Reported. Historical dated reports are sourced live from `hardware-validation` (`feature-reports.yml` -> `data/status.json`) and remain available in feature details. Being in the catalog does not imply compatibility.

The support page starts with one row of chip-series tabs, newest first, then device classes. Pro, Max and Ultra are chosen with the model, through compact Size (or iMac Ports) and Chip controls that appear only when they offer a choice; a series with a single Mac skips straight to its results. Hardware-specific groups follow, with green Working and orange Partial pills in both themes. Without JavaScript, the same data is available through nested SoC and device-class disclosure groups. A feature can be linked directly with `/devices/?device=j700&feature=Vulkan`; legacy board hashes are also accepted.

Legacy `/docs/devices/` and `/docs/installation/` URLs redirect to `/devices/` and `/docs/download/`.

## Deployment

The GitHub Pages workflow installs locked dependencies, checks the source, builds `dist/`, and deploys on pushes to `main` or a manual workflow run.

The canonical URL and `public/CNAME` retain the existing `aurorasilicon.org` domain.

Starlight edit links target `main`.

## Typography, blog, and imagery

Shared typography uses the macOS system face on Macs and self-hosted Geist elsewhere, including buttons and documentation. Blog posts are Markdown in `src/content/blog/`, with title, description, and date frontmatter, plus optional `authors` and `draft` fields. Setting `draft: true` omits an unpublished post from the home page, `/blog/` index and post routes, and the `/rss.xml` and `/atom.xml` feeds.

The Omarchy desktop screenshot is the current official Vantablack theme preview, retrieved October 19, 2026 from `https://raw.githubusercontent.com/omacom/omarchy/quattro/themes/vantablack/preview.png`, resized to WebP for the site. Source: [Omarchy](https://github.com/omacom/omarchy), MIT license. It illustrates the Omarchy desktop, rather than a verified Aurora Mac build.

The first blog entry is imported from the supplied `neo_release.md`, with its referenced media copied to `public/blog/macbook-neo/`. It replaces the Hello world placeholder; the old URL redirects to the Neo article. Preserve the supplied prose, credits, and footnotes when updating it. The homepage keeps a pure black or white base, with a faint monochrome dot pattern in the hero, restrained button elevation, and rounded screenshot corners with a slight shadow in light mode.

## Alternate website import

Reviewed both `aurora-site-source.zip` and `aurora-site-built.zip` from Downloads. Carried over the latest-device summary, Linux device catalog/status data, profile-specific feature grouping, feature icon concept, and attribution notices. The pure black/white theme, current layout, Linux-only scope, blog, policy text, and Omarchy screenshot remain in place. `support.json` started as the archive’s `_data/support.yml`, imported on October 19, 2026, which had no test dates.

M1/M2 Thunderbolt/USB4, USB-C display output, VRR, Touch ID where fitted, and Secure Enclave statuses include the project owner’s confirmation. These corrections are recorded in `support.json`; other per-device states and earlier dated observations remain separate.

M5 Pro boot, external display, ProMotion, brightness, keyboard and backlight, trackpad, USB-C, HDMI, battery/charging, and fan control use the owner-confirmed Working status where fitted. GPU acceleration, Vulkan, and ray tracing are Partial. These corrections apply to M5 Pro records, not the grouped M5 Max records. Mobile layouts were checked at 320px and 390px, including the horizontally scrolling chip/device rows and two-column model variants.

## Interactive laptop hero

The hero’s live HTML content sits inside `MacBook.astro`, above a flat SVG base. One hinge angle combines the initial opening and scroll-driven closing, so transforms never add together. Perspective is derived from the untransformed lid height and the lid/base width ratio; the fully closing projection is limited to 99.5% of the base width. The perspective origin sits on the hinge, keeping the base and lid centered. Screen contents fade in the last part of closing. Reduced-motion preferences disable movement and keep the screen fully open and visible.

The shared header is sticky glass. Branding is hidden at the top of the homepage and appears after scrolling through the hero. The latest blog entry sits directly below About.

## Licence

Copyright © 2026 The Aurora Silicon Authors, the people listed in `AUTHORS`. All rights reserved. No licence is granted to copy, modify or redistribute this site; see `LICENSE`, which also lists the third-party material that keeps its own licence.

# Agent and contributor rules: aurora-silicon.github.io

**Rulebook:** follow the Aurora Silicon rulebook, https://github.com/aurora-silicon/agent-guidelines/blob/main/AGENTS.md. It applies to every agent and contributor, whoever runs them. This file adds the repo specifics.

## Repo notes

- Default branch: `main`. Open pull requests against it from `feat/`, `fix/` or `wip/` branches.
- Reviews and merges: the site's designated owners in `.github/CODEOWNERS`. Never merge or deploy the site without them.
- Device support status and historical feature reports come live at build time from `aurora-silicon/hardware-validation` (`data/status.json`, with `src/data/hv-status-snapshot.json` as fallback), and all device/feature report links point to `hardware-validation` board/feature anchors; `src/data/support.json` holds site-owned profiles, series, and fallback rows for boards or site-only features not yet in hardware-validation. No hand-written per-device support or install articles.

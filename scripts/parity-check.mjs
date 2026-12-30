#!/usr/bin/env node
// Parity check: diff hand-edited support.json against hardware-validation-derived support.
//
//   node scripts/parity-check.mjs                         # compare current support.json vs .cache or snapshot
//   node scripts/parity-check.mjs --baseline <path>       # compare explicit baseline support.json
//   node scripts/parity-check.mjs --hv <path>             # use explicit status.json
//   node scripts/parity-check.mjs --markdown              # emit markdown tables for PR body
//   node scripts/parity-check.mjs --prune-baseline        # remove HV-covered rows from src/data/support.json
//
// Run `node scripts/fetch-hv.mjs --update-snapshot` before --prune-baseline: the build uses the
// snapshot when the live fetch fails, so the snapshot has to cover the removed rows too.

import { existsSync } from 'node:fs';
import { readFile, writeFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  STATE_RANK,
  deriveSupport,
  pruneBaselineResults,
  selectHvCandidate,
  validateHvStatus,
} from '../src/lib/hv-derive.mjs';

const ROOT = fileURLToPath(new URL('../', import.meta.url));
const argv = process.argv.slice(2);

function flagValue(name) {
  const idx = argv.indexOf(name);
  return idx >= 0 ? argv[idx + 1] : undefined;
}

const baselinePath = resolve(ROOT, flagValue('--baseline') ?? 'src/data/support.json');
const defaultHvPath = existsSync(resolve(ROOT, '.cache/hv-status.json'))
  ? resolve(ROOT, '.cache/hv-status.json')
  : resolve(ROOT, 'src/data/hv-status-snapshot.json');
const hvPath = resolve(ROOT, flagValue('--hv') ?? defaultHvPath);
const asMarkdown = argv.includes('--markdown');
const pruneBaseline = argv.includes('--prune-baseline');

const baseSupport = JSON.parse(await readFile(baselinePath, 'utf8'));
const hvStatus = JSON.parse(await readFile(hvPath, 'utf8'));
const devices = JSON.parse(await readFile(resolve(ROOT, 'src/data/devices.json'), 'utf8'));
const history = hvStatus.feature_reports ?? {};

const check = validateHvStatus(hvStatus);
if (!check.ok) {
  console.error(`Invalid HV status file ${hvPath}: ${check.error}`);
  process.exit(1);
}

if (pruneBaseline) {
  const { pruned, removed, kept } = pruneBaselineResults(baseSupport, hvStatus, devices);
  const outPath = resolve(ROOT, 'src/data/support.json');
  await writeFile(outPath, JSON.stringify(pruned, null, 2) + '\n');
  console.log(`Pruned ${removed} HV-covered row(s) from src/data/support.json; kept ${kept} site-owned/fallback row(s).`);
  process.exit(0);
}

const derived = deriveSupport(baseSupport, hvStatus, devices, history);

const agreements = [];
const upgrades = [];
const downgrades = [];
const addedFromHv = [];
const preservedSpecial = [];
let preservedNoHvBoard = 0;
let preservedMissingInHv = 0;

for (const device of devices) {
  const bid = device.device;
  const baseDev = baseSupport.results?.[bid] ?? {};
  const derDev = derived.results?.[bid] ?? {};
  const hvBoard = hvStatus.boards?.[bid];
  const hvHasAny = hvBoard && Object.keys(hvBoard.features ?? {}).length > 0;
  const allFeatures = new Set([...Object.keys(baseDev), ...Object.keys(derDev)]);

  for (const feature of allFeatures) {
    const b = baseDev[feature];
    const d = derDev[feature];
    const match = selectHvCandidate(hvBoard, feature, b);

    if (!b && d) {
      addedFromHv.push({
        board: bid,
        feature,
        hvId: match?.hvFeatureId ?? '',
        state: d.state,
        date: d.date ?? '',
        evidence: d.evidence ?? '',
      });
      continue;
    }

    if (match?.preservedBaseline) {
      preservedSpecial.push({
        board: bid,
        feature,
        handState: b.state,
        hvId: match.candidate.id,
        hvState: match.candidate.state,
        reason: match.skippedReason,
      });
      continue;
    }

    if (!match) {
      if (hvHasAny) preservedMissingInHv += 1;
      else preservedNoHvBoard += 1;
      continue;
    }

    if (b.state === d.state) {
      agreements.push({ board: bid, feature, state: d.state, hvId: match.hvFeatureId });
    } else if (STATE_RANK[d.state] > STATE_RANK[b.state]) {
      upgrades.push({
        board: bid,
        feature,
        hvId: match.hvFeatureId,
        from: b.state,
        to: d.state,
        date: d.date ?? '',
        evidence: d.evidence ?? '',
        note: d.note ?? '',
      });
    } else {
      downgrades.push({
        board: bid,
        feature,
        hvId: match.hvFeatureId,
        from: b.state,
        to: d.state,
        date: d.date ?? '',
        evidence: d.evidence ?? '',
        note: d.note ?? '',
      });
    }
  }
}

const esc = s => String(s ?? '').replace(/\|/g, '\\|').replace(/\r?\n/g, ' ');
const clip = (s, n = 90) => (s.length > n ? `${s.slice(0, n - 1)}…` : s);

if (asMarkdown) {
  console.log(`- Exact agreements (HV replaces hand entry, same state + adds evidence link): **${agreements.length}**`);
  console.log(`- Upgrades (HV > hand): **${upgrades.length}**`);
  console.log(`- Downgrades (HV < hand, backed by HV receipt/issue): **${downgrades.length}**`);
  console.log(`- New cells from HV (previously unrecorded on site): **${addedFromHv.length}**`);
  console.log(`- Preserved baseline (HV \`untested\` or \`deep-sleep\` without \`s2idle\`, not silently downgraded): **${preservedSpecial.length}**`);
  console.log(`- Preserved baseline (no HV row yet on boards with partial HV data, or site-only features): **${preservedMissingInHv}**`);
  console.log(`- Preserved baseline (35 boards without HV status files yet): **${preservedNoHvBoard}**`);
  console.log('');

  console.log(`### Upgrades (${upgrades.length})`);
  console.log('| Board | Site feature | HV id | Hand -> HV | Date | Receipt |');
  console.log('|---|---|---|---|---|---|');
  for (const r of upgrades) {
    console.log(`| \`${r.board}\` | ${esc(r.feature)} | \`${r.hvId}\` | ${r.from} -> ${r.to} | ${r.date} | ${r.evidence ? `[link](${r.evidence})` : ''} |`);
  }
  console.log('');

  console.log(`### Downgrades (${downgrades.length})`);
  console.log('| Board | Site feature | HV id | Hand -> HV | Date | HV note | Receipt |');
  console.log('|---|---|---|---|---|---|---|');
  for (const r of downgrades) {
    console.log(`| \`${r.board}\` | ${esc(r.feature)} | \`${r.hvId}\` | ${r.from} -> ${r.to} | ${r.date} | ${esc(clip(r.note, 80))} | ${r.evidence ? `[link](${r.evidence})` : ''} |`);
  }
  console.log('');

  console.log(`### New cells from hardware-validation (${addedFromHv.length})`);
  console.log('| Board | Site feature | HV id | HV state | Date | Receipt |');
  console.log('|---|---|---|---|---|---|');
  for (const r of addedFromHv) {
    console.log(`| \`${r.board}\` | ${esc(r.feature)} | \`${r.hvId}\` | ${r.state} | ${r.date} | ${r.evidence ? `[link](${r.evidence})` : ''} |`);
  }
  console.log('');

  console.log(`### Preserved baseline over non-conclusive HV rows (${preservedSpecial.length})`);
  console.log('| Board | Site feature | Hand state | HV id | HV state | Reason |');
  console.log('|---|---|---|---|---|---|');
  for (const r of preservedSpecial) {
    console.log(`| \`${r.board}\` | ${esc(r.feature)} | ${r.handState} | \`${r.hvId}\` | ${r.hvState} | \`${r.reason}\` |`);
  }
} else {
  console.log(JSON.stringify({
    summary: {
      agreements: agreements.length,
      upgrades: upgrades.length,
      downgrades: downgrades.length,
      addedFromHv: addedFromHv.length,
      preservedSpecial: preservedSpecial.length,
      preservedMissingInHv,
      preservedNoHvBoard,
    },
    upgrades,
    downgrades,
    addedFromHv,
    preservedSpecial,
  }, null, 2));
}

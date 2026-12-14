#!/usr/bin/env node
// Fetch aurora-silicon/hardware-validation data/status.json for the Astro build.
// Falls back safely to the committed last-good snapshot (src/data/hv-status-snapshot.json)
// if the live fetch fails, times out, or returns invalid data.
//
//   node scripts/fetch-hv.mjs                    # fetch live into .cache/hv-status.json (safe fallback)
//   node scripts/fetch-hv.mjs --strict           # exit 1 if live fetch fails
//   node scripts/fetch-hv.mjs --update-snapshot  # also refresh src/data/hv-status-snapshot.json
//   HV_STATUS_JSON=path/or/url node scripts/fetch-hv.mjs

import { createHash } from 'node:crypto';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { validateHvStatus } from '../src/lib/hv-derive.mjs';

export const DEFAULT_HV_STATUS_URL =
  'https://raw.githubusercontent.com/aurora-silicon/hardware-validation/main/data/status.json';

const ROOT = fileURLToPath(new URL('../', import.meta.url));
export const DEFAULT_SNAPSHOT_PATH = resolve(ROOT, 'src/data/hv-status-snapshot.json');
export const DEFAULT_CACHE_PATH = resolve(ROOT, '.cache/hv-status.json');
export const DEFAULT_META_PATH = resolve(ROOT, '.cache/hv-sync-meta.json');

function sha256Hex(text) {
  return createHash('sha256').update(text).digest('hex');
}

function summarize(data) {
  const boards = Object.values(data.boards ?? {});
  const boardsWithRows = boards.filter(b => Object.keys(b.features ?? {}).length > 0).length;
  const rows = boards.reduce((sum, b) => sum + Object.keys(b.features ?? {}).length, 0);
  return { totalBoards: boards.length, boardsWithRows, rows };
}

async function readSourceText(source, timeoutMs) {
  if (!/^https?:\/\//.test(source)) {
    return await readFile(source, 'utf8');
  }
  const response = await fetch(source, {
    headers: { Accept: 'application/json' },
    signal: AbortSignal.timeout(timeoutMs),
  });
  if (!response.ok) {
    throw new Error(`HTTP ${response.status} ${response.statusText}`.trim());
  }
  return await response.text();
}

function parseAndValidate(text, label) {
  let data;
  try {
    data = JSON.parse(text);
  } catch (err) {
    throw new Error(`${label}: invalid JSON (${err.message})`);
  }
  const check = validateHvStatus(data);
  if (!check.ok) {
    throw new Error(`${label}: ${check.error}`);
  }
  return data;
}

export async function fetchHvStatus({
  source = process.env.HV_STATUS_JSON || DEFAULT_HV_STATUS_URL,
  snapshotPath = DEFAULT_SNAPSHOT_PATH,
  cachePath = DEFAULT_CACHE_PATH,
  metaPath = DEFAULT_META_PATH,
  strict = false,
  updateSnapshot = false,
  timeoutMs = 15000,
  logger = console,
} = {}) {
  await mkdir(dirname(cachePath), { recursive: true });
  await mkdir(dirname(metaPath), { recursive: true });

  try {
    const rawText = await readSourceText(source, timeoutMs);
    const data = parseAndValidate(rawText, source);
    const normalized = JSON.stringify(data, null, 1) + '\n';
    const hash = sha256Hex(rawText);
    const stats = summarize(data);

    await writeFile(cachePath, normalized);
    if (updateSnapshot) {
      await writeFile(snapshotPath, normalized);
      logger.log(`Updated snapshot ${snapshotPath} (${stats.boardsWithRows} boards, ${stats.rows} rows).`);
    }
    const meta = {
      mode: 'live',
      source,
      sha256: hash,
      ...stats,
    };
    await writeFile(metaPath, JSON.stringify(meta, null, 2) + '\n');
    logger.log(`Loaded live hardware-validation status from ${source} (${stats.boardsWithRows}/${stats.totalBoards} boards, ${stats.rows} rows, sha256=${hash.slice(0, 12)}).`);
    return meta;
  } catch (err) {
    if (strict) {
      throw new Error(`Failed to fetch hardware-validation status from ${source}: ${err.message}`);
    }
    logger.warn(`Warning: failed to fetch hardware-validation status from ${source} (${err.message}); falling back to last-good snapshot ${snapshotPath}.`);
    const snapshotText = await readFile(snapshotPath, 'utf8');
    const data = parseAndValidate(snapshotText, snapshotPath);
    const hash = sha256Hex(snapshotText);
    const stats = summarize(data);

    await writeFile(cachePath, snapshotText);
    const meta = {
      mode: 'snapshot',
      source: 'src/data/hv-status-snapshot.json',
      fallbackReason: err.message,
      sha256: hash,
      ...stats,
    };
    await writeFile(metaPath, JSON.stringify(meta, null, 2) + '\n');
    logger.log(`Using snapshot fallback (${stats.boardsWithRows}/${stats.totalBoards} boards, ${stats.rows} rows, sha256=${hash.slice(0, 12)}).`);
    return meta;
  }
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const args = new Set(process.argv.slice(2));
  await fetchHvStatus({
    strict: args.has('--strict'),
    updateSnapshot: args.has('--update-snapshot'),
  });
}

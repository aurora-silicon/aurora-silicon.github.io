#!/usr/bin/env node
// Sync hardware facts in src/data/devices.json from the hardware-validation information base.
//
// aurora-silicon/hardware-validation is the single source of hardware facts (boards.yml, chips.yml, gpus.yml);
// its CI writes data/hardware.json. This script fills the facts the site shows (year, soc, board page URL) from it
// and reports drift. Site-owned fields (model, chip, generation, profile, installerTested, experimental) are never
// changed: the site's support logic keys on them.
//
//   node scripts/sync-devices.mjs            # report drift only
//   node scripts/sync-devices.mjs --write    # also update src/data/devices.json
//   node scripts/sync-devices.mjs --check    # exit 1 on drift (for CI)
//   HARDWARE_JSON=path/or/url node scripts/sync-devices.mjs
import { readFile, writeFile } from 'node:fs/promises';

const SRC = process.env.HARDWARE_JSON ??
  'https://raw.githubusercontent.com/aurora-silicon/hardware-validation/main/data/hardware.json';
const DEVICES = new URL('../src/data/devices.json', import.meta.url);
const args = new Set(process.argv.slice(2));

const load = async (src) => {
  if (!/^https?:/.test(src)) return JSON.parse(await readFile(src, 'utf8'));
  const response = await fetch(src);
  if (!response.ok) throw new Error(`Cannot load hardware data from ${src}: HTTP ${response.status}`);
  return response.json();
};

const hw = await load(SRC);
const devices = JSON.parse(await readFile(DEVICES, 'utf8'));
const boards = new Map(hw.boards.filter(b => !b.easter_egg).map(b => [b.id, b]));

const changes = [];
const notes = [];
for (const device of devices) {
  const board = boards.get(device.device);
  if (!board) {
    notes.push(`${device.device}: not on the hardware-validation board`);
    continue;
  }
  boards.delete(device.device);
  if (board.year && String(board.year) !== String(device.year)) {
    changes.push(`${device.device}: year ${JSON.stringify(device.year)} -> ${board.year}`);
    device.year = String(board.year);
  }
  const boardPage = board.validation?.page ?? `https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/${device.device}.md`;
  if (device.discussion !== boardPage) {
    changes.push(`${device.device}: board page ${JSON.stringify(device.discussion)} -> ${boardPage}`);
    device.discussion = boardPage;
  }
  // soc: the board uses the kernel DT SoC id. Report a different site value, never rewrite it silently: some site
  // values are deliberate (e.g. a per-tier id the DT does not use).
  const soc = String(board.soc).toLowerCase();
  const aliases = (hw.chips.find(c => c.id === board.chip)?.aliases ?? []).map(a => String(a).toLowerCase());
  if (device.soc !== soc && !aliases.includes(device.soc)) {
    notes.push(`${device.device}: soc ${device.soc} here, ${soc} in the kernel DT`);
  }
}
for (const id of boards.keys()) notes.push(`${id}: on the hardware-validation board, missing here`);

for (const line of changes) console.log(`change  ${line}`);
for (const line of notes) console.log(`note    ${line}`);
const hasDrift = changes.length > 0 || notes.length > 0;
if (!hasDrift) console.log('devices.json facts match the hardware-validation board');

if (args.has('--write') && changes.length) {
  await writeFile(DEVICES, JSON.stringify(devices, null, 2) + '\n');
  console.log(`wrote ${changes.length} change(s) to src/data/devices.json`);
}
if (args.has('--check') && hasDrift) process.exitCode = 1;

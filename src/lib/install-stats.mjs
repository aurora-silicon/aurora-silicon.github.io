import macModels from '../data/mac-models.json' with { type: 'json' };

export const STATS_URL = 'https://telemetry.aurorasilicon.org/v1/public/stats';

const NAMES = {
  fedora: 'Fedora', arch: 'Arch Linux ARM', nixos: 'NixOS', debian: 'Debian', ubuntu: 'Ubuntu', omarchy: 'Omarchy',
  kde: 'KDE Plasma', gnome: 'GNOME', minimal: 'Minimal', hyprland: 'Hyprland',
  getting_ready: 'Getting ready', checking_mac: 'Checking your Mac', making_room: 'Making room on the disk',
  copying: 'Copying Aurora', first_startup: 'Preparing first startup',
  stable: 'Stable', rc: 'Beta', testing: 'Nightly', edge: 'Edge',
  alongside: 'Next to another system', free_space: 'In free space', reinstall: 'Reinstall', boot_update: 'Boot loader update only',
  prepare: 'Checking the system', disk: 'Protecting the disk', account: 'Creating the account', recovery_key: 'Recovery key',
  sign_in: 'Sign-in', startup_files: 'Startup files', desktop: 'Starting the desktop',
  true: 'Encrypted', false: 'Not encrypted',
  custom: 'Private build', unknown: 'Unknown', other: 'Other',
};

export const labelFor = value => (Object.hasOwn(NAMES, value) ? NAMES[value] : value);
export const modelName = value => (Object.hasOwn(macModels, value) ? macModels[value] : labelFor(value));

const isCount = value => Number.isSafeInteger(value) && value >= 0;
const isGroups = value => Array.isArray(value) && value.every(g => typeof g?.value === 'string' && isCount(g.count));
const isRate = value => value === null || (typeof value === 'number' && value >= 0 && value <= 1);

const GROUPS = ['by_chip', 'by_model', 'by_distro', 'by_desktop', 'by_system', 'by_channel', 'by_mode', 'by_encryption', 'failed_phases'];
const BOOT_GROUPS = ['by_stage1', 'by_stage2', 'by_uboot', 'by_boot_set', 'by_stub_firmware', 'setup_errors'];

/** The summary when it has the shape the page draws, otherwise null. */
export function parseSummary(raw) {
  if (raw?.ok !== true || !isCount(raw.installs) || !isCount(raw.failed)) return null;
  if (typeof raw.generated_at !== 'string' || Number.isNaN(Date.parse(raw.generated_at))) return null;
  if (raw.since !== null && !/^\d{4}-\d{2}-\d{2}$/.test(raw.since)) return null;
  if (!isRate(raw.success_rate) || (raw.median_minutes !== null && !isCount(raw.median_minutes))) return null;
  if (!GROUPS.every(key => isGroups(raw[key]))) return null;
  const boot = raw.first_boot;
  if (!boot || !isCount(boot.reports) || !isRate(boot.reached_rate) || (boot.median_seconds !== null && !isCount(boot.median_seconds))) return null;
  if (!BOOT_GROUPS.every(key => isGroups(boot[key]))) return null;
  if (!Array.isArray(raw.daily) || !raw.daily.every(d => /^\d{4}-\d{2}-\d{2}$/.test(d?.date) && isCount(d.installs) && isCount(d.failed))) return null;
  return raw;
}

export async function loadSummary(url = STATS_URL, fetcher = fetch) {
  try {
    const response = await fetcher(url, { signal: AbortSignal.timeout(6000), credentials: 'omit' });
    return response.ok ? parseSummary((await response.json())?.install_reports) : null;
  } catch {
    return null;
  }
}

/** Named rows, same-named groups added together, largest first and "Other" last. */
export function rows(groups, name = labelFor, limit = 10) {
  const totals = new Map();
  let other = 0;
  for (const { value, count } of groups) {
    if (value === 'other') other += count;
    else totals.set(name(value), (totals.get(name(value)) ?? 0) + count);
  }
  const sorted = [...totals].map(([label, count]) => ({ label, count })).sort((a, b) => b.count - a.count || a.label.localeCompare(b.label));
  other += sorted.slice(limit).reduce((sum, row) => sum + row.count, 0);
  return other ? [...sorted.slice(0, limit), { label: 'Other', count: other }] : sorted;
}

/**
 * Installs by system (rows) and Mac family (columns), from `family|distro|desktop`
 * groups. `hidden` counts installs in groups too small to show.
 */
export function systemGrid(groups) {
  const cells = new Map(), totals = new Map(), families = new Set();
  let hidden = 0;
  for (const { value, count } of groups) {
    const [family, distro, desktop] = value.split('|');
    if (!desktop) { hidden += count; continue; }
    const system = `${labelFor(distro)} · ${labelFor(desktop)}`;
    families.add(family);
    totals.set(system, (totals.get(system) ?? 0) + count);
    const key = `${system}|${family}`;
    cells.set(key, (cells.get(key) ?? 0) + count);
  }
  const columns = [...families].sort((a, b) => a.localeCompare(b, 'en', { numeric: true }));
  const lines = [...totals].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
    .map(([label, total]) => ({ label, total, counts: columns.map(family => cells.get(`${label}|${family}`) ?? 0) }));
  return { columns, lines, hidden, max: Math.max(0, ...cells.values()) };
}

/** Which Stage 1, Stage 2 and U-Boot started together. */
/** @param {{ value: string, count: number }[]} groups @returns {{ parts: string[], count: number }[]} */
export const bootSets = groups => groups.map(({ value, count }) => {
  const parts = value.split('|');
  return { parts: parts.length === 3 ? parts.map(labelFor) : [labelFor(value), '', ''], count };
});

const DAY = 86_400_000;
/** Weeks (from Monday, UTC) with no gaps. The rate needs 5 reports in the week. */
export function weekly(daily, now, weeks = 26) {
  const monday = time => { const day = Math.floor(time / DAY); return (day - ((day + 3) % 7)) * DAY; };
  const totals = new Map();
  for (const day of daily) {
    const start = monday(Date.parse(`${day.date}T00:00:00Z`));
    const week = totals.get(start) ?? { installs: 0, failed: 0 };
    week.installs += day.installs;
    week.failed += day.failed;
    totals.set(start, week);
  }
  if (!totals.size) return [];
  const last = monday(Date.parse(now));
  const first = Math.max(Math.min(...totals.keys()), last - (weeks - 1) * 7 * DAY);
  const out = [];
  for (let start = first; start <= last; start += 7 * DAY) {
    const { installs, failed } = totals.get(start) ?? { installs: 0, failed: 0 };
    const reports = installs + failed;
    out.push({ start: new Date(start).toISOString().slice(0, 10), installs, failed, rate: reports >= 5 ? installs / reports : null });
  }
  return out;
}

/** A round axis top with whole-number halves. @param {number} max */
export function axisTop(max) {
  if (max <= 2) return 2;
  const unit = 10 ** Math.floor(Math.log10(max));
  const top = [1, 2, 3, 4, 5, 6, 8, 10].map(step => step * unit).find(value => value >= max) ?? max;
  return top % 2 ? top + 1 : top;
}

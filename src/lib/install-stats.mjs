import macModels from '../data/mac-models.json' with { type: 'json' };

export const STATS_URL = 'https://telemetry.aurorasilicon.org/v1/public/installs';

const NAMES = {
  fedora: 'Fedora', arch: 'Arch Linux ARM', nixos: 'NixOS', debian: 'Debian', ubuntu: 'Ubuntu', omarchy: 'Omarchy',
  kde: 'KDE Plasma', gnome: 'GNOME', minimal: 'Minimal', hyprland: 'Hyprland',
  getting_ready: 'Getting ready', checking_mac: 'Checking your Mac', making_room: 'Making room on the disk',
  copying: 'Copying Aurora', first_startup: 'Preparing first startup',
  other: 'Other',
};

export const labelFor = value => (Object.hasOwn(NAMES, value) ? NAMES[value] : value);
export const modelName = value => (Object.hasOwn(macModels, value) ? macModels[value] : labelFor(value));

const isCount = value => Number.isSafeInteger(value) && value >= 0;
const isGroups = value => Array.isArray(value) && value.every(g => typeof g?.value === 'string' && isCount(g.count));
const isRate = value => value === null || (typeof value === 'number' && value >= 0 && value <= 1);

/** The summary when it has the shape the page draws, otherwise null. */
export function parseSummary(raw) {
  if (raw?.ok !== true || !isCount(raw.installs) || !isCount(raw.failed)) return null;
  if (typeof raw.generated_at !== 'string' || Number.isNaN(Date.parse(raw.generated_at))) return null;
  if (raw.since !== null && !/^\d{4}-\d{2}-\d{2}$/.test(raw.since)) return null;
  if (!isRate(raw.success_rate) || (raw.median_minutes !== null && !isCount(raw.median_minutes))) return null;
  if (!['by_chip', 'by_model', 'by_distro', 'by_desktop', 'failed_phases'].every(key => isGroups(raw[key]))) return null;
  if (!Array.isArray(raw.daily) || !raw.daily.every(d => /^\d{4}-\d{2}-\d{2}$/.test(d?.date) && isCount(d.installs) && isCount(d.failed))) return null;
  return raw;
}

export async function loadSummary(url = STATS_URL, fetcher = fetch) {
  try {
    const response = await fetcher(url, { signal: AbortSignal.timeout(6000), credentials: 'omit' });
    return response.ok ? parseSummary(await response.json()) : null;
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

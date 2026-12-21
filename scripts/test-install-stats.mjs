import assert from 'node:assert/strict';
import { test } from 'node:test';
import { axisTop, loadSummary, modelName, parseSummary, rows, weekly } from '../src/lib/install-stats.mjs';

const summary = {
  ok: true, generated_at: '2026-12-31T00:00:00.000Z', since: '2026-12-21', installs: 30, failed: 1,
  success_rate: 0.968, median_minutes: 9, by_chip: [{ value: 'M1', count: 30 }], by_model: [], by_distro: [],
  by_desktop: [], failed_phases: [], daily: [{ date: '2026-12-21', installs: 30, failed: 1 }],
};
const reply = (body, ok = true) => async () => ({ ok, json: async () => body });

test('an outage, an error or an unexpected reply gives null, never a throw', async () => {
  assert.equal(await loadSummary('x', async () => { throw new TypeError('offline'); }), null);
  assert.equal(await loadSummary('x', reply({}, false)), null);
  assert.equal(await loadSummary('x', reply(null)), null);
  assert.equal(await loadSummary('x', reply({ ...summary, installs: '30' })), null);
  assert.equal(await loadSummary('x', reply({ ...summary, by_chip: null })), null);
  assert.deepEqual(await loadSummary('x', reply(summary)), summary);
});

test('an empty service is a valid summary', () => {
  const empty = { ...summary, since: null, installs: 0, failed: 0, success_rate: null, median_minutes: null, by_chip: [], daily: [] };
  assert.equal(parseSummary(empty), empty);
  assert.deepEqual(weekly([], empty.generated_at), []);
});

test('rows name models, add same-named ones and keep Other last', () => {
  assert.equal(modelName('Mac16,7'), 'MacBook Pro 16-inch (M4 Pro, 2024)');
  assert.equal(modelName('Mac99,1'), 'Mac99,1');
  assert.equal(modelName('constructor'), 'constructor');
  assert.deepEqual(
    rows([{ value: 'other', count: 50 }, { value: 'Mac15,4', count: 5 }, { value: 'Mac15,5', count: 6 }, { value: 'Mac16,7', count: 9 }], modelName, 1),
    [{ label: 'iMac 24-inch (M3, 2023)', count: 11 }, { label: 'Other', count: 59 }],
  );
});

test('weeks start on Monday, fill gaps and hide thin rates', () => {
  const weeks = weekly([
    { date: '2026-12-21', installs: 9, failed: 1 }, { date: '2026-12-27', installs: 10, failed: 0 },
    { date: '2027-01-04', installs: 2, failed: 1 },
  ], '2027-01-05T00:00:00Z');
  assert.deepEqual(weeks, [
    { start: '2026-12-21', installs: 19, failed: 1, rate: 0.95 },
    { start: '2026-12-28', installs: 0, failed: 0, rate: null },
    { start: '2027-01-04', installs: 2, failed: 1, rate: null },
  ]);
});

test('axis tops are round, even and never below the data', () => {
  for (const max of [0, 1, 3, 5, 7, 41, 99, 100, 101, 1234]) {
    const top = axisTop(max);
    assert.ok(top >= max && top % 2 === 0, `${max} -> ${top}`);
  }
});

import assert from 'node:assert/strict';
import http from 'node:http';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { deriveSupport, isDiscussionUrl, sanitizeFeatureReports, selectHvCandidate, validateHvStatus } from '../src/lib/hv-derive.mjs';
import { fetchHvStatus } from './fetch-hv.mjs';

const ROOT = fileURLToPath(new URL('../', import.meta.url));

const silentLogger = { log() {}, warn() {} };

test('validateHvStatus accepts valid schema and rejects malformed payloads', () => {
  assert.equal(validateHvStatus(null).ok, false);
  assert.equal(validateHvStatus({}).ok, false);
  assert.equal(validateHvStatus({ schema_version: 2, features: [{ id: 'boot' }], boards: { j700: {} } }).ok, false);
  assert.equal(validateHvStatus({ schema_version: 1, features: [], boards: { j700: {} } }).ok, false);
  assert.equal(validateHvStatus({ schema_version: 1, features: [{ id: 'boot' }], boards: {} }).ok, false);
  assert.equal(validateHvStatus({ schema_version: 1, features: [{ id: 'boot' }], boards: { j700: { features: {} } } }).ok, true);
});

test('deriveSupport maps states, resolves evidence links, and preserves site-owned fields', () => {
  const baseSupport = {
    source: { note: 'base' },
    series: ['A18 Pro', 'M4'],
    profiles: {
      laptop: [
        { name: 'Platform', features: ['Boot', 'All CPU cores', 'Internal storage'] },
        { name: 'Power', features: ['Sleep / resume'] },
        { name: 'Connectivity', features: ['Thunderbolt / USB4', 'HDMI'] },
        { name: 'Security', features: ['Passkeys', 'Secure boot'] },
      ],
    },
    results: {
      j700: {
        Boot: { state: 'partial', note: 'old hand note' },
        HDMI: { state: 'works', note: 'hand-confirmed' },
        Passkeys: { state: 'works', note: 'site-only feature' },
        'Sleep / resume': { state: 'works', note: 's2idle verified' },
      },
      j999: {
        Boot: { state: 'works', note: 'board not yet in HV' },
      },
    },
  };
  const devices = [
    { device: 'j700', model: 'MacBook Neo', chip: 'A18 Pro', soc: 't8140', year: '2026', generation: 'A18 Pro', discussion: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md', profile: 'laptop' },
    { device: 'j999', model: 'MacBook Air', chip: 'M4', soc: 't8132', year: '2025', generation: 'M4', discussion: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j999.md', profile: 'laptop' },
  ];
  const hvStatus = {
    schema_version: 1,
    source: 'https://github.com/aurora-silicon/hardware-validation',
    features: [{ id: 'boot', name: 'Boot' }],
    boards: {
      j700: {
        page: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md',
        applicable_features: ['boot', 'cpufreq', 'cpu-info', 'nvme', 'hdmi-out', 'deep-sleep', 'usb', 'usb4-pcie', 'secure-boot'],
        features: {
          boot: { state: 'working', page: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#boot', date: '2026-12-14', evidence: 'https://example.com/boot-log', note: 'Boots cleanly' },
          cpufreq: { state: 'partial', page: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#cpufreq', date: '2026-12-14', evidence: 'https://example.com/cpufreq', note: 'partial' },
          'cpu-info': { state: 'working', page: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#cpu-info', date: '2026-12-14', evidence: 'https://example.com/cpuinfo', note: 'all cores online' },
          nvme: { state: 'broken', page: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#nvme', date: '2026-12-14', issue: 'https://example.com/nvme-issue', note: 'probe fails' },
          'hdmi-out': { state: 'untested', page: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#hdmi-out', note: 'no monitor attached' },
          'deep-sleep': { state: 'broken', page: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#deep-sleep', issue: 'https://example.com/s2r', note: 'S2R disabled' },
          usb: { state: 'partial', page: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#usb', evidence: 'https://example.com/usb', note: 'USB3 only' },
          'usb4-pcie': { state: 'working', page: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#usb4-pcie', evidence: 'https://example.com/usb4', note: '40 Gb/s dock' },
          'secure-boot': { state: 'untested', page: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#secure-boot', note: 'not tested yet' },
        },
      },
    },
    feature_reports: {
      j700: {
        boot: [{ date: '2026-10-01', title: 'Old', detail: 'Old note', url: 'https://github.com/aurora-silicon/linux/discussions/999' }],
      },
    },
  };

  const derived = deriveSupport(baseSupport, hvStatus, devices);

  // Site-owned fields preserved
  assert.deepEqual(derived.series, ['A18 Pro', 'M4']);
  assert.equal(derived.profiles, baseSupport.profiles);

  // working -> works with HV board anchor and receipt replacing hand note
  assert.deepEqual(derived.results.j700.Boot, {
    state: 'works',
    note: 'Boots cleanly',
    boardUrl: 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#boot',
    evidence: 'https://example.com/boot-log',
    date: '2026-12-14',
  });

  // best-rank multi-feature (cpu-info working beats cpufreq partial)
  assert.equal(derived.results.j700['All CPU cores'].state, 'works');
  assert.equal(derived.results.j700['All CPU cores'].evidence, 'https://example.com/cpuinfo');
  assert.equal(derived.results.j700['All CPU cores'].boardUrl, 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#cpu-info');

  // broken -> none with issue URL
  assert.equal(derived.results.j700['Internal storage'].state, 'none');
  assert.equal(derived.results.j700['Internal storage'].evidence, 'https://example.com/nvme-issue');

  // Thunderbolt / USB4 best-rank prefers usb4-pcie working over usb partial
  assert.equal(derived.results.j700['Thunderbolt / USB4'].state, 'works');
  assert.equal(derived.results.j700['Thunderbolt / USB4'].evidence, 'https://example.com/usb4');

  // HV untested does NOT downgrade already verified baseline
  assert.equal(derived.results.j700.HDMI.state, 'works');
  assert.equal(derived.results.j700.HDMI.note, 'hand-confirmed');
  assert.equal(derived.results.j700.HDMI.boardUrl, 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#hdmi-out');

  // HV untested DOES fill previously unrecorded feature with board feature anchor
  assert.equal(derived.results.j700['Secure boot'].state, 'untested');
  assert.equal(derived.results.j700['Secure boot'].boardUrl, 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#secure-boot');
  assert.equal(derived.results.j700['Secure boot'].evidence, undefined);

  // deep-sleep broken without s2idle does NOT silently downgrade verified Sleep / resume
  assert.equal(derived.results.j700['Sleep / resume'].state, 'works');

  // Site-only feature (Passkeys) links to #validation and unrecorded board (j999) preserved
  assert.equal(derived.results.j700.Passkeys.state, 'works');
  assert.equal(derived.results.j700.Passkeys.boardUrl, 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#validation');
  assert.equal(derived.results.j999.Boot.state, 'works');
  assert.equal(derived.results.j999.Boot.boardUrl, 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j999.md#boot');

  // Sanitized feature_reports never keep GitHub Discussions URLs
  const cleanReports = sanitizeFeatureReports(hvStatus.feature_reports, hvStatus.boards);
  assert.equal(cleanReports.j700.boot[0].url, 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/j700.md#validation');
});

test('selectHvCandidate sleep mode uses s2idle when recorded and prefers working deep-sleep', () => {
  const boardBoth = {
    page: 'https://example.com/b',
    features: {
      s2idle: { state: 'working', evidence: 'https://example.com/s2idle', note: 's2idle ok' },
      'deep-sleep': { state: 'broken', issue: 'https://example.com/s2r', note: 's2r broken' },
    },
  };
  const res = selectHvCandidate(boardBoth, 'Sleep / resume', { state: 'works', note: '' });
  assert.equal(res.preservedBaseline, false);
  assert.equal(res.hvFeatureId, 's2idle');
  assert.equal(res.record.state, 'works');

  const boardDeepOk = {
    page: 'https://example.com/b',
    features: {
      'deep-sleep': { state: 'working', evidence: 'https://example.com/s2r', note: 's2r ok' },
    },
  };
  const res2 = selectHvCandidate(boardDeepOk, 'Sleep / resume', undefined);
  assert.equal(res2.preservedBaseline, false);
  assert.equal(res2.hvFeatureId, 'deep-sleep');
  assert.equal(res2.record.state, 'works');
});

test('fetchHvStatus loads live HTTP payload and falls back safely on HTTP/JSON/schema errors', async () => {
  const work = await mkdtemp(join(tmpdir(), 'hv-fetch-test-'));
  const snapshotPath = resolve(ROOT, 'src/data/hv-status-snapshot.json');
  const validPayload = JSON.stringify({
    schema_version: 1,
    source: 'test-live',
    features: [{ id: 'boot', name: 'Boot' }],
    boards: {
      j700: {
        page: 'https://example.com/j700',
        features: { boot: { state: 'working', evidence: 'https://example.com/r', note: 'live ok' } },
      },
    },
  });

  let mode = 'ok';
  const server = http.createServer((_req, res) => {
    if (mode === 'ok') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(validPayload);
    } else if (mode === '500') {
      res.writeHead(500);
      res.end('server error');
    } else if (mode === 'badjson') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end('{not valid json');
    } else if (mode === 'badschema') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ schema_version: 99, boards: {} }));
    }
  });

  await new Promise(r => server.listen(0, '127.0.0.1', r));
  const { port } = server.address();
  const url = `http://127.0.0.1:${port}/status.json`;

  try {
    const cachePath = join(work, 'hv-status.json');
    const metaPath = join(work, 'hv-meta.json');

    // Live success
    mode = 'ok';
    const liveMeta = await fetchHvStatus({ source: url, snapshotPath, cachePath, metaPath, logger: silentLogger });
    assert.equal(liveMeta.mode, 'live');
    assert.equal(liveMeta.rows, 1);
    const cachedLive = JSON.parse(await readFile(cachePath, 'utf8'));
    assert.equal(cachedLive.source, 'test-live');

    // HTTP 500 -> safe snapshot fallback
    mode = '500';
    const fallback500 = await fetchHvStatus({ source: url, snapshotPath, cachePath, metaPath, logger: silentLogger });
    assert.equal(fallback500.mode, 'snapshot');
    assert.match(fallback500.fallbackReason, /HTTP 500/);

    // Invalid JSON -> safe snapshot fallback
    mode = 'badjson';
    const fallbackJson = await fetchHvStatus({ source: url, snapshotPath, cachePath, metaPath, logger: silentLogger });
    assert.equal(fallbackJson.mode, 'snapshot');
    assert.match(fallbackJson.fallbackReason, /invalid JSON/);

    // Invalid schema -> safe snapshot fallback
    mode = 'badschema';
    const fallbackSchema = await fetchHvStatus({ source: url, snapshotPath, cachePath, metaPath, logger: silentLogger });
    assert.equal(fallbackSchema.mode, 'snapshot');
    assert.match(fallbackSchema.fallbackReason, /schema_version/);

    // Strict mode throws on failure
    await assert.rejects(
      () => fetchHvStatus({ source: url, snapshotPath, cachePath, metaPath, strict: true, logger: silentLogger }),
      /Failed to fetch/
    );
  } finally {
    server.close();
    await rm(work, { recursive: true, force: true });
  }
});

test('repository data and committed snapshot derive cleanly for all 65 devices with zero discussion links', async () => {
  const baseSupport = JSON.parse(await readFile(resolve(ROOT, 'src/data/support.json'), 'utf8'));
  const hvStatus = JSON.parse(await readFile(resolve(ROOT, 'src/data/hv-status-snapshot.json'), 'utf8'));
  const devices = JSON.parse(await readFile(resolve(ROOT, 'src/data/devices.json'), 'utf8'));

  assert.equal(validateHvStatus(hvStatus).ok, true);
  assert.ok(hvStatus.feature_reports && Object.keys(hvStatus.feature_reports).length >= 25);

  for (const device of devices) {
    assert.equal(
      device.discussion,
      `https://github.com/aurora-silicon/hardware-validation/blob/main/Boards/${device.device}.md`,
      `${device.device} must point to hardware-validation board page`
    );
  }

  const derived = deriveSupport(baseSupport, hvStatus, devices);

  assert.equal(Object.keys(derived.results).length, devices.length);
  for (const feature of ['Internal display', 'GPU acceleration', 'Vulkan', 'Touch ID', 'Speakers', 'Camera', 'Wi-Fi', 'Bluetooth']) {
    assert.equal(derived.results.j700[feature]?.state, 'works', `j700 ${feature} should be works`);
    assert.match(derived.results.j700[feature]?.boardUrl ?? '', /^https:\/\/github\.com\/aurora-silicon\/hardware-validation\/blob\/main\/Boards\/j700\.md#[a-z0-9-]+$/);
    assert.match(derived.results.j700[feature]?.evidence ?? '', /^https:\/\//);
  }

  // Verify no GitHub Discussions links leak into derived results, feature URLs, or feature reports
  for (const [bid, recs] of Object.entries(derived.results)) {
    for (const [feat, rec] of Object.entries(recs)) {
      assert.equal(isDiscussionUrl(rec.boardUrl), false, `${bid}.${feat} boardUrl must not be a discussion`);
      assert.equal(isDiscussionUrl(rec.evidence), false, `${bid}.${feat} evidence must not be a discussion`);
      assert.match(rec.boardUrl ?? '', /^https:\/\/github\.com\/aurora-silicon\/hardware-validation\/blob\/main\/Boards\/[a-z0-9]+\.md#[a-z0-9-]+$/);
    }
  }
  const reports = sanitizeFeatureReports(hvStatus.feature_reports, hvStatus.boards);
  for (const [bid, feats] of Object.entries(reports)) {
    for (const [fkey, items] of Object.entries(feats)) {
      for (const item of items) {
        assert.equal(isDiscussionUrl(item.url), false, `${bid}.${fkey} report URL must not be a discussion`);
      }
    }
  }
});

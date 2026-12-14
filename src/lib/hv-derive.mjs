// Derive website device support records from the hardware-validation data/status.json export.
// Shared by astro.config.mjs (build-time virtual module), scripts/fetch-hv.mjs, and scripts/parity-check.mjs.

export const HV_REPO_URL = 'https://github.com/aurora-silicon/hardware-validation';
export const HV_BOARDS_BASE = `${HV_REPO_URL}/blob/main/Boards`;

const DISCUSSION_URL_RE = /^https?:\/\/github\.com\/aurora-silicon\/[^/]+\/discussions\//i;

export function isDiscussionUrl(url) {
  return typeof url === 'string' && DISCUSSION_URL_RE.test(url.trim());
}

export function boardPageUrl(bid, hvBoard) {
  return hvBoard?.page || `${HV_BOARDS_BASE}/${bid}.md`;
}

export function resolveFeatureBoardUrl(bid, siteFeature, hvBoard, chosenId) {
  const base = boardPageUrl(bid, hvBoard);
  if (chosenId) return `${base}#${chosenId}`;
  const spec = HV_FEATURE_MAP[siteFeature];
  if (spec?.ids?.length) {
    const applicable = Array.isArray(hvBoard?.applicable_features)
      ? new Set(hvBoard.applicable_features)
      : null;
    if (applicable) {
      const match = spec.ids.find(id => applicable.has(id));
      if (match) return `${base}#${match}`;
      return `${base}#validation`;
    }
    return `${base}#${spec.ids[0]}`;
  }
  return `${base}#validation`;
}

export function sanitizeFeatureReports(rawReports, hvBoards = {}) {
  const out = {};
  if (!rawReports || typeof rawReports !== 'object') return out;
  for (const [bid, feats] of Object.entries(rawReports)) {
    if (!feats || typeof feats !== 'object') continue;
    const hvBoard = hvBoards[bid];
    const base = boardPageUrl(bid, hvBoard);
    const cleanFeats = {};
    for (const [fkey, items] of Object.entries(feats)) {
      if (!Array.isArray(items)) continue;
      cleanFeats[fkey] = items.map(item => {
        const url = item?.url && !isDiscussionUrl(item.url) ? item.url : `${base}#validation`;
        return { ...item, url };
      });
    }
    if (Object.keys(cleanFeats).length > 0) out[bid] = cleanFeats;
  }
  return out;
}

export const HV_TO_SITE_STATE = {
  working: 'works',
  partial: 'partial',
  broken: 'none',
  untested: 'untested',
};

export const STATE_RANK = {
  works: 4,
  partial: 3,
  none: 2,
  untested: 1,
};

// Map website feature pill names to hardware-validation feature IDs.
// Features not listed here (AWDL, Camera noise filter, Passkeys, Encrypted disk unlock)
// are site-owned and stay in src/data/support.json until hardware-validation tracks them.
export const HV_FEATURE_MAP = {
  'Boot': { ids: ['boot'], mode: 'first' },
  'All CPU cores': { ids: ['cpufreq', 'cpu-info'], mode: 'best' },
  'Internal storage': { ids: ['nvme'], mode: 'first' },
  'Internal display': { ids: ['display'], mode: 'first' },
  'Brightness control': { ids: ['display'], mode: 'first' },
  'External display': { ids: ['ext-display'], mode: 'first' },
  'Display output': { ids: ['ext-display', 'hdmi-out'], mode: 'best' },
  'USB-C display': { ids: ['ext-display'], mode: 'first' },
  'ProMotion': { ids: ['refresh'], mode: 'first' },
  'Variable refresh rate': { ids: ['vrr'], mode: 'first' },
  'Keyboard': { ids: ['input'], mode: 'first' },
  'Trackpad': { ids: ['input'], mode: 'first' },
  'Keyboard backlight': { ids: ['kbd-backlight'], mode: 'first' },
  'Touch ID': { ids: ['touchid-internal'], mode: 'first' },
  'Speakers': { ids: ['speakers'], mode: 'first' },
  'Speaker': { ids: ['speakers'], mode: 'first' },
  'Microphone': { ids: ['mics'], mode: 'first' },
  'Camera': { ids: ['camera'], mode: 'first' },
  'Headset jack': { ids: ['headphones'], mode: 'first' },
  'USB-C': { ids: ['usb'], mode: 'first' },
  'USB-A': { ids: ['usb-a'], mode: 'first' },
  'Thunderbolt / USB4': { ids: ['usb4-pcie', 'tb-p2p', 'tb-display-tunnel', 'usb'], mode: 'best' },
  'HDMI': { ids: ['hdmi-out'], mode: 'first' },
  'SDXC card slot': { ids: ['sdcard'], mode: 'first' },
  'Ethernet': { ids: ['ethernet'], mode: 'first' },
  'Wi-Fi': { ids: ['wifi'], mode: 'first' },
  'Bluetooth': { ids: ['bluetooth'], mode: 'first' },
  'Battery / charging': { ids: ['battery'], mode: 'first' },
  'Fan control': { ids: ['smc'], mode: 'first' },
  'Sleep / resume': { ids: ['s2idle', 'deep-sleep'], mode: 'sleep' },
  'Wake-on-WLAN': { ids: ['wake-on-lan'], mode: 'first' },
  'Low Power Mode': { ids: ['power-profiles'], mode: 'first' },
  'Ambient light': { ids: ['sensors-aop'], mode: 'first' },
  'GPU acceleration': { ids: ['gpu'], mode: 'first' },
  'Vulkan': { ids: ['gpu'], mode: 'first' },
  'Ray tracing': { ids: ['gpu-rt-mesh'], mode: 'first' },
  'Video decoding': { ids: ['video'], mode: 'first' },
  'Video encoding': { ids: ['video-enc'], mode: 'first' },
  'ProRes encoding': { ids: ['prores'], mode: 'first' },
  'JPEG encoding': { ids: ['jpeg'], mode: 'first' },
  'Neural Engine': { ids: ['ane'], mode: 'first' },
  'Secure Enclave': { ids: ['sep'], mode: 'first' },
  'Secure boot': { ids: ['secure-boot'], mode: 'first' },
};

export function validateHvStatus(data) {
  if (!data || typeof data !== 'object' || Array.isArray(data)) {
    return { ok: false, error: 'root payload must be a JSON object' };
  }
  if (data.schema_version !== 1) {
    return { ok: false, error: `unsupported schema_version: ${JSON.stringify(data.schema_version)}` };
  }
  if (!Array.isArray(data.features) || data.features.length === 0) {
    return { ok: false, error: 'features list is missing or empty' };
  }
  if (!data.boards || typeof data.boards !== 'object' || Array.isArray(data.boards)) {
    return { ok: false, error: 'boards map is missing or invalid' };
  }
  if (Object.keys(data.boards).length === 0) {
    return { ok: false, error: 'boards map is empty' };
  }
  return { ok: true };
}

function getGroupsForDevice(baseSupport, device, historyData) {
  let groups = baseSupport.profiles[device.profile] ?? baseSupport.profiles.laptop;
  if (device.generation === 'M1' || device.generation === 'M2') {
    groups = groups.map(group => {
      const features = group.features.filter(feature =>
        feature !== 'Ray tracing' && !(device.soc === 't8103' && feature === 'ProRes encoding'));
      if (group.name === 'Platform') return { ...group, features: [...features, 'Secure Enclave'] };
      if (group.name === 'Display' || group.name === 'Display and input') {
        return { ...group, features: [...features, 'USB-C display', 'Variable refresh rate'] };
      }
      return { ...group, features };
    });
  }
  if (device.model === 'Mac mini' && ['M4', 'M6'].includes(device.generation)) {
    groups = groups.map(group =>
      group.name === 'Connectivity'
        ? { ...group, features: group.features.filter(feature => feature !== 'USB-A') }
        : group);
  }
  if (device.generation === 'M4' && device.profile === 'imac') {
    groups = groups.map(group =>
      group.name === 'Display'
        ? { ...group, features: [...new Set([...group.features, 'External display'])] }
        : group);
  }
  if ((['M1', 'M4', 'M6'].includes(device.generation) && device.profile === 'desktop') ||
      (device.generation === 'M4' && device.profile === 'imac') ||
      (['M5 Pro', 'M5 Max'].includes(device.chip) && device.profile === 'desktop')) {
    groups = groups.map(group =>
      group.name === 'Power'
        ? { ...group, features: [...new Set([...group.features, 'Fan control'])] }
        : group);
  }
  const hasAneHistory = (historyData?.[device.device]?.['neural-engine'] ?? []).length > 0;
  if (hasAneHistory && !groups.some(group => group.features.includes('Neural Engine'))) {
    groups = [...groups, { name: 'Research', features: ['Neural Engine'] }];
  }
  return groups;
}

function resolveEvidence(hvRow, siteState, boardFeatureUrl) {
  const candidate = hvRow.url
    || (siteState === 'none' ? (hvRow.issue || hvRow.evidence) : (hvRow.evidence || hvRow.issue));
  if (!candidate || isDiscussionUrl(candidate) || candidate === boardFeatureUrl) return undefined;
  return candidate;
}

export function selectHvCandidate(hvBoard, siteFeature, baselineRecord, bid = '') {
  const spec = HV_FEATURE_MAP[siteFeature];
  if (!spec || !hvBoard?.features) return null;

  const candidates = [];
  for (const id of spec.ids) {
    const row = hvBoard.features[id];
    if (!row || !(row.state in HV_TO_SITE_STATE)) continue;
    candidates.push({ id, state: HV_TO_SITE_STATE[row.state], row });
  }
  if (candidates.length === 0) return null;

  let chosen;
  if (spec.mode === 'sleep') {
    const s2idle = candidates.find(c => c.id === 's2idle');
    const deep = candidates.find(c => c.id === 'deep-sleep');
    if (s2idle) {
      chosen = deep && STATE_RANK[deep.state] > STATE_RANK[s2idle.state] ? deep : s2idle;
    } else if (deep) {
      // deep-sleep alone only establishes Sleep / resume when it works, or when there is no baseline.
      // A failing deep-sleep entry without an s2idle row does not prove s2idle is broken.
      if (deep.state !== 'works' && baselineRecord && baselineRecord.state !== 'untested') {
        return { preservedBaseline: true, skippedReason: 's2idle-unrecorded', candidate: deep };
      }
      chosen = deep;
    }
  } else if (spec.mode === 'best') {
    // Stable sort by descending rank; spec.ids order breaks ties.
    chosen = [...candidates].sort((a, b) => STATE_RANK[b.state] - STATE_RANK[a.state])[0];
  } else {
    chosen = candidates[0];
  }

  if (!chosen) return null;

  // Never downgrade an already verified baseline result to 'untested' purely because a lab sweep
  // has not exercised that accessory/feature yet.
  if (chosen.state === 'untested' && baselineRecord && baselineRecord.state !== 'untested') {
    return { preservedBaseline: true, skippedReason: 'hv-untested', candidate: chosen };
  }

  const boardUrl = chosen.row.page || resolveFeatureBoardUrl(bid, siteFeature, hvBoard, chosen.id);
  const record = {
    state: chosen.state,
    note: chosen.row.note ?? '',
    boardUrl,
  };
  const evidence = resolveEvidence(chosen.row, chosen.state, boardUrl);
  if (evidence) record.evidence = evidence;
  if (chosen.row.date) record.date = chosen.row.date;
  return { preservedBaseline: false, hvFeatureId: chosen.id, record };
}

export function deriveSupport(baseSupport, hvStatus, devices, historyData) {
  const results = {};
  const boardPages = {};
  const featureUrls = {};
  const hvBoards = hvStatus?.boards ?? {};
  const effectiveHistory = sanitizeFeatureReports(historyData ?? hvStatus?.feature_reports ?? {}, hvBoards);

  for (const device of devices) {
    const bid = device.device;
    const baseDevice = baseSupport.results?.[bid] ?? {};
    const hvBoard = hvBoards[bid];
    boardPages[bid] = boardPageUrl(bid, hvBoard);
    const groupFeatures = getGroupsForDevice(baseSupport, device, effectiveHistory).flatMap(g => g.features);
    const featureOrder = [...new Set([...Object.keys(baseDevice), ...groupFeatures])];
    const derivedDevice = {};
    const devUrls = {};

    for (const feature of featureOrder) {
      const baseRec = baseDevice[feature];
      const match = selectHvCandidate(hvBoard, feature, baseRec, bid);
      if (match && !match.preservedBaseline) {
        derivedDevice[feature] = match.record;
        devUrls[feature] = match.record.boardUrl;
      } else {
        const boardUrl = resolveFeatureBoardUrl(bid, feature, hvBoard);
        devUrls[feature] = boardUrl;
        if (baseRec) {
          const cleanBase = { ...baseRec, boardUrl };
          if (cleanBase.evidence && isDiscussionUrl(cleanBase.evidence)) delete cleanBase.evidence;
          derivedDevice[feature] = cleanBase;
        }
      }
    }

    featureUrls[bid] = devUrls;
    if (Object.keys(derivedDevice).length > 0) {
      results[bid] = derivedDevice;
    }
  }

  return {
    source: {
      ...baseSupport.source,
      hardwareValidation: hvStatus?.source ?? HV_REPO_URL,
    },
    series: [...baseSupport.series],
    profiles: baseSupport.profiles,
    boardPages,
    featureUrls,
    results,
  };
}

export function pruneBaselineResults(baseSupport, hvStatus, devices) {
  const hvBoards = hvStatus?.boards ?? {};
  const keptResults = {};
  let removed = 0;
  let kept = 0;

  for (const device of devices) {
    const bid = device.device;
    const baseDevice = baseSupport.results?.[bid];
    if (!baseDevice) continue;
    const hvBoard = hvBoards[bid];
    const keptDevice = {};
    for (const [feature, baseRec] of Object.entries(baseDevice)) {
      const match = selectHvCandidate(hvBoard, feature, baseRec, bid);
      if (match && !match.preservedBaseline) {
        removed += 1;
      } else {
        keptDevice[feature] = { ...baseRec };
        kept += 1;
      }
    }
    if (Object.keys(keptDevice).length > 0) {
      keptResults[bid] = keptDevice;
    }
  }

  return {
    pruned: {
      source: {
        ...baseSupport.source,
        hardwareValidation: 'Live feature status derived at build time from aurora-silicon/hardware-validation data/status.json (fallback snapshot: src/data/hv-status-snapshot.json); entries remaining below cover boards or site-only features not yet recorded there.',
      },
      series: [...baseSupport.series],
      profiles: baseSupport.profiles,
      results: keptResults,
    },
    removed,
    kept,
  };
}

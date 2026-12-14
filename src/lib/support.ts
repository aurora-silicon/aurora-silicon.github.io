import supportData from 'virtual:support-data';
import historyData from 'virtual:feature-reports';

export type State = 'works' | 'partial' | 'untested' | 'none' | 'unknown' | 'reported';
export interface Device {
  model: string; device: string; chip: string; soc: string; year: string;
  generation: string; discussion: string; profile: string;
  // Listed from its device tree before anyone on the team has tested one.
  experimental?: boolean;
  // The Aurora installer has been tested on this Mac.
  installerTested?: boolean;
}
export interface FeatureGroup { name: string; features: string[]; }
export interface Record { state: Exclude<State, 'unknown' | 'reported'>; note: string; boardUrl?: string; evidence?: string; date?: string; }
export interface History { date: string; title: string; detail: string; url: string; }
export const deviceClasses = ['MacBook Air', 'MacBook Neo', 'MacBook Pro', 'Mac mini', 'Mac Studio', 'Mac Pro', 'iMac'];
export function getDeviceClass(device: Device): string {
  return deviceClasses.find(name => device.model.startsWith(name)) ?? device.model;
}
export function featureLabel(device: Device, feature: string): string {
  if (feature === 'Wake-on-WLAN' &&
      (device.profile === 'desktop' || device.profile === 'imac')) return 'Wake-on-LAN';
  return feature === 'Variable refresh rate' && getDeviceClass(device) !== 'MacBook Pro'
    ? 'Variable refresh rate on external displays'
    : feature;
}
export const support = supportData as {
  profiles: { [profile: string]: FeatureGroup[] };
  boardPages?: { [device: string]: string };
  featureUrls?: { [device: string]: { [feature: string]: string } };
  results: { [device: string]: { [feature: string]: Record } };
  series: string[];
};
const HV_BOARDS_BASE = 'https://github.com/aurora-silicon/hardware-validation/blob/main/Boards';
export function getBoardUrl(device: Device): string {
  return support.boardPages?.[device.device] || device.discussion || `${HV_BOARDS_BASE}/${device.device}.md`;
}
export function getFeatureUrl(device: Device, feature: string): string {
  return support.results[device.device]?.[feature]?.boardUrl
    || support.featureUrls?.[device.device]?.[feature]
    || `${getBoardUrl(device)}#validation`;
}
// Chip series, newest first, as the Support page tabs show them.
export function getSeries(devices: Device[]): string[] {
  return support.series.filter(series => devices.some(device => device.generation === series));
}
// Pro, Max and Ultra chips are told apart within a series, after the base chip.
const chipTiers = ['Pro', 'Max', 'Ultra'];
export function getChipTier(device: Device): number {
  const tier = device.chip.match(/\b(Pro|Max|Ultra)\b/)?.[1];
  return tier ? chipTiers.indexOf(tier) + 1 : 0;
}
export const history = historyData as { [device: string]: { [feature: string]: History[] } };
export function installerLabel(device: Device): string {
  return device.installerTested ? 'Installer tested' : 'Installer untested';
}
export const labels: { [state in State]: string } = {
  works: 'Working', partial: 'Partial', untested: 'Untested', none: 'Not working', unknown: 'Not recorded', reported: 'Reported',
};
const historyKeys: { [feature: string]: string } = {
  Boot: 'boot', 'GPU acceleration': 'graphics', 'Internal display': 'display',
  'Internal storage': 'storage', Keyboard: 'keyboard', Trackpad: 'trackpad',
  'Wi-Fi': 'wifi', Bluetooth: 'bluetooth', Speakers: 'audio', Camera: 'camera',
  'USB-C': 'usb', 'Thunderbolt / USB4': 'thunderbolt', 'Touch ID': 'touch-id',
  'Sleep / resume': 'suspend', 'Neural Engine': 'neural-engine',
  'Display output': 'display', HDMI: 'hdmi', Speaker: 'audio', 'Headset jack': 'audio',
  Ethernet: 'ethernet', 'All CPU cores': 'cpu',
  'Wake-on-WLAN': 'wake-on-lan', 'Low Power Mode': 'low-power-mode',
  'ProRes encoding': 'prores', 'JPEG encoding': 'jpeg',
};
export function getHistory(device: string, feature: string): History[] {
  return history[device]?.[historyKeys[feature]] ?? [];
}
export function getState(device: string, feature: string): State {
  return support.results[device]?.[feature]?.state ?? (getHistory(device, feature).length ? 'reported' : 'unknown');
}
export function getGroups(device: Device): FeatureGroup[] {
  let groups = support.profiles[device.profile] ?? support.profiles.laptop;
  if (device.generation === 'M1' || device.generation === 'M2') {
    groups = groups.map(group => {
      const features = group.features.filter(feature =>
        feature !== 'Ray tracing' && !(device.soc === 't8103' && feature === 'ProRes encoding'));
      if (group.name === 'Platform') return { ...group, features: [...features, 'Secure Enclave'] };
      if (group.name === 'Display' || group.name === 'Display and input') return { ...group, features: [...features, 'USB-C display', 'Variable refresh rate'] };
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
    groups = groups.map(group => group.name === 'Display' ? { ...group, features: [...new Set([...group.features, 'External display'])] } : group);
  }
  if ((['M1', 'M4', 'M6'].includes(device.generation) && device.profile === 'desktop') ||
      (device.generation === 'M4' && device.profile === 'imac') ||
      (['M5 Pro', 'M5 Max'].includes(device.chip) && device.profile === 'desktop')) {
    groups = groups.map(group => group.name === 'Power' ? { ...group, features: [...new Set([...group.features, 'Fan control'])] } : group);
  }
  // Earlier research reports on the Neural Engine show under its feature pill.
  return getHistory(device.device, 'Neural Engine').length && !groups.some(group => group.features.includes('Neural Engine'))
    ? [...groups, { name: 'Research', features: ['Neural Engine'] }]
    : groups;
}
export function getSummary(device: Device) {
  const features = getGroups(device).flatMap(group => group.features);
  return {
    total: features.length,
    working: features.filter(feature => getState(device.device, feature) === 'works').length,
    partial: features.filter(feature => getState(device.device, feature) === 'partial').length,
    untested: features.filter(feature => getState(device.device, feature) === 'untested').length,
    notWorking: features.filter(feature => getState(device.device, feature) === 'none').length,
    reported: features.filter(feature => getState(device.device, feature) === 'reported').length,
    recorded: features.filter(feature => getState(device.device, feature) !== 'unknown').length,
  };
}

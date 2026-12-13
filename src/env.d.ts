/// <reference types="astro/client" />

declare module 'virtual:support-data' {
  export interface VirtualSupportRecord {
    state: 'works' | 'partial' | 'untested' | 'none';
    note: string;
    evidence?: string;
    date?: string;
  }
  export interface VirtualFeatureGroup {
    name: string;
    features: string[];
  }
  export interface VirtualSupportData {
    source?: Record<string, string>;
    profiles: Record<string, VirtualFeatureGroup[]>;
    results: Record<string, Record<string, VirtualSupportRecord>>;
    series: string[];
  }
  const supportData: VirtualSupportData;
  export default supportData;
}

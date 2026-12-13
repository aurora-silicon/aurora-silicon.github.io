/// <reference types="astro/client" />

declare module 'virtual:support-data' {
  export interface VirtualSupportRecord {
    state: 'works' | 'partial' | 'untested' | 'none';
    note: string;
    boardUrl?: string;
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
    boardPages?: Record<string, string>;
    featureUrls?: Record<string, Record<string, string>>;
    results: Record<string, Record<string, VirtualSupportRecord>>;
    series: string[];
  }
  const supportData: VirtualSupportData;
  export default supportData;
}

declare module 'virtual:feature-reports' {
  export interface VirtualFeatureReport {
    date: string;
    title: string;
    detail: string;
    url: string;
  }
  const featureReports: Record<string, Record<string, VirtualFeatureReport[]>>;
  export default featureReports;
}

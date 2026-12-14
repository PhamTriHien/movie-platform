import { config as defaultConfig } from '../config.js';
import { fetchInternetArchiveTitles } from './internet-archive.adapter.js';
import { fetchNguonCTitles } from './nguonc.adapter.js';
import { fetchPhimApiTitles } from './phimapi.adapter.js';

async function fetchExternalCatalogTitles({ externalCatalogApiUrl, tmdbApiKey }) {
  const headers = { accept: 'application/json' };
  if (tmdbApiKey) {
    headers.authorization = `Bearer ${tmdbApiKey}`;
  }

  const response = await fetch(externalCatalogApiUrl, {
    headers,
    signal: AbortSignal.timeout(10000),
  });
  if (!response.ok) {
    throw new Error(`External catalog feed returned HTTP ${response.status}`);
  }

  const payload = await response.json();
  const items = Array.isArray(payload) ? payload : Array.isArray(payload?.items) ? payload.items : [];
  return items.filter((item) => item?.slug && item?.title && item?.externalSource && item?.externalId);
}

export class MediaSourceRegistry {
  constructor(cfg = defaultConfig) {
    this.adapters = [];

    if (cfg.phimApiBaseUrl) {
      this.adapters.push({
        name: 'phimapi',
        fetchTitles: () =>
          fetchPhimApiTitles({
            baseUrl: cfg.phimApiBaseUrl,
            pages: cfg.phimApiSyncPages || 1,
          }),
      });
    }

    if (cfg.nguoncBaseUrl) {
      this.adapters.push({
        name: 'nguonc',
        fetchTitles: () =>
          fetchNguonCTitles({
            baseUrl: cfg.nguoncBaseUrl,
            pages: cfg.nguoncSyncPages || 1,
          }),
      });
    }

    if (cfg.enableInternetArchive) {
      this.adapters.push({
        name: 'internet_archive',
        fetchTitles: () => fetchInternetArchiveTitles({ rows: 5, page: 1 }),
      });
    }

    if (cfg.externalCatalogApiUrl) {
      this.adapters.push({
        name: 'external_catalog',
        fetchTitles: () =>
          fetchExternalCatalogTitles({
            externalCatalogApiUrl: cfg.externalCatalogApiUrl,
            tmdbApiKey: cfg.tmdbApiKey,
          }),
      });
    }
  }

  getEnabledProviders() {
    return this.adapters.map((adapter) => adapter.name);
  }

  async collectAllTitles() {
    if (this.adapters.length === 0) {
      return { titles: [], errors: [], providersRun: [] };
    }

    const settled = await Promise.allSettled(
      this.adapters.map(async (adapter) => ({
        name: adapter.name,
        items: await adapter.fetchTitles(),
      }))
    );

    const titles = [];
    const errors = [];
    const providersRun = [];

    for (let i = 0; i < settled.length; i += 1) {
      const outcome = settled[i];
      const adapterName = this.adapters[i].name;
      if (outcome.status === 'fulfilled') {
        providersRun.push(adapterName);
        if (Array.isArray(outcome.value.items)) {
          titles.push(...outcome.value.items);
        }
      } else {
        errors.push({
          provider: adapterName,
          message: outcome.reason instanceof Error ? outcome.reason.message : String(outcome.reason),
        });
      }
    }

    return { titles, errors, providersRun };
  }
}

export function createMediaSourceRegistry(cfg = defaultConfig) {
  return new MediaSourceRegistry(cfg);
}

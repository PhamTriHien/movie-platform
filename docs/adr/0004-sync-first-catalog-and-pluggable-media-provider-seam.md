---
status: accepted
---

# Sync-First Catalog and Pluggable Media Provider Seam

External movie APIs and metadata feeds are ingested asynchronously by `workers/media-sync` into Supabase PostgreSQL (and optionally Meilisearch) behind a normalized media provider seam, rather than being fetched live during user page requests.

## Considered Options

- **Live pass-through fetching from external movie APIs inside Next.js SSR**: Zero database sync needed, but breaks Google SEO, TTFB, and availability whenever an upstream free API changes domains, rate-limits, or goes offline.
- **Sync-first persistence + pluggable provider adapters**: Stores normalized titles, episodes, and media assets locally in `movie.*`, while isolating upstream JSON parsing (OPhim, KKPhim, NguonC, Stremio, TMDB) inside swappable adapters.

## Consequences

- Catalog discovery, SEO sitemaps, JSON-LD metadata, and Vietnamese accent-insensitive search stay fast and resilient even when upstream feeds are unavailable.
- Upstream `.m3u8` streams blocked by browser CORS policies are served through the signed `/v1/playback/hls-proxy` endpoint with SSRF validation.

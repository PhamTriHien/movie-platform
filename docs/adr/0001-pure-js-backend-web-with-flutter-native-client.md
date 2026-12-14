---
status: accepted
---

# Pure JavaScript Backend and SEO Web with Flutter Native Client

We use Pure JavaScript ESM (Express 5 + Next.js 16 `.js`/`.jsx`) for the backend API, background worker, and public SEO web client, while using Flutter for Android and Desktop native clients.

## Considered Options

- **Full-stack TypeScript (NestJS + Next.js TS) + Flutter**: Strong static types, but adds build/transpilation steps and NestJS decorator/ESM friction for Node-native tooling.
- **Flutter across all 3 platforms (including Flutter Web) + Express JS**: Single client codebase, but Flutter Web relies on canvas rendering with slow initial load and poor Google SEO crawlability.
- **Pure JS ESM (Express 5 + Next.js 16) + Flutter (Android & Desktop)**: Zero compilation overhead on backend/worker, fast Next.js SSR/ISR SEO pages, and native hardware decoding on mobile/desktop.

## Consequences

- `apps/api` and `workers/media-sync` run directly on Node 24 ESM with `node --check` and `node --test`, requiring explicit `.js` extensions on all relative imports.
- Shared API shape relies on `contracts/openapi.yaml` instead of shared TypeScript compilation packages.

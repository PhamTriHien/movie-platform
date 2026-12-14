# Movie Platform Monorepo (Pure Flutter + Pure JavaScript)

Cross-platform video streaming platform targeting **Web**, **Android**, and **Desktop (Windows/macOS/Linux)**.

## Architecture

- `apps/client-app`: **Unified Pure Flutter/Dart** application targeting **Web** (`WebVideoPlayerEngine` + `hls.js`, SPA served on port `3000`), **Android** (`Media3` + Widevine/Offline DRM), and **Desktop** (`media_kit` + AES-256-GCM local vault).
- `apps/api`: **Pure Node.js ESM + Express 5** Modular Monolith (`auth`, `catalog`, `search`, `playback`, `billing`, `activity`, `offline`).
- `workers/media-sync`: **Pure Node.js ESM** worker for catalog sync, Redis watch-progress flushing, and entitlement expiration.
- `contracts/openapi.yaml`: Authoritative OpenAPI 3.1 API specification (served live at `/docs`).
- `docs/ARCHITECTURE.md`: Clean Architecture review, deep-module seams, and dependency boundaries.
- `docs/MEDIA-PROVIDERS-RESEARCH.md`: Technical study of OPhim, KKPhim, NguonC, Stremio, Consumet, and normalization rules into `movie.*`.
- `docs/adr/`: Architectural Decision Records (`0001`–`0004`).
- `GLOSSARY.md`: Canonical domain vocabulary across catalog, playback, billing, and viewer activity.
- `infra/supabase/migrations`: Isolated `movie`-schema PostgreSQL migrations, RLS policies, and seed data.
- `infra/docker-compose.yml`: Optional local Redis and Meilisearch containers.

## Quick Verification

```bash
npm install
npm run check
npm run build
npm test
```

For the Flutter client:

```bash
cd apps/client-app
flutter pub get
flutter analyze
flutter test
```

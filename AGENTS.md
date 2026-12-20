# Movie Platform — Project Engineering Rules

Authoritative project rules aligned with [GLOSSARY.md](./GLOSSARY.md) and [docs/ARCHITECTURE.md](./docs/ARCHITECTURE.md).

## 1. Clean Architecture & Domain Vocabulary

- Use canonical terms from `GLOSSARY.md` (`Title`, `Season`, `Episode`, `Media Asset`, `Subtitle Track`, `Source Provider`, `Plan`, `Subscription`, `Entitlement`, `Device`, `Playback Session`, `Playback Lease`, `Offline Authorization`, `Watch Progress`, `Watchlist`).
- **Backend policy ownership**: `apps/api` owns entitlements, concurrent leases, offline authorization, SSRF validation, stream URL signing, and multi-source normalization. Clients only execute returned directives and capabilities.
- **Thin routes**: Keep `0` direct imports of `database/db.js` or `integrations/video-provider/` inside `apps/api/src/modules/**/*.routes.js`; encapsulate logic in `*.service.js`.
- **Client UI isolation**: Flutter `lib/ui/**` and ViewModels depend strictly on domain ports and repositories (`AuthSessionPort`, `*Repository`), never directly on raw `AuthService` or HTTP/SQLite internals.

## 2. Multi-Source Normalization & UI Contract (17 Families / 403+ Sources)

- Every provider item and detail payload MUST pass through `apps/api/src/integrations/video-provider/source-normalizer.js` (`normalizeTitleSummary` / `normalizeTitleDetail`):
  - Never leak raw foreign/Chinese badges (`国语`, `HD中字`, `更新至...`, `全12话`, raw ISO codes `'EN'`/`'US'`, or `'Original'`) onto `lang`, `episodeCurrent`, `statusLabel`, `countryName`, or `episodes[].title`.
  - Never render `'Full / 1'` on single-episode movies, `'Tập 1: Tập 01'` duplicate prefixes, or `'00:00'` when `durationSeconds <= 0`.
  - Keep prose synopses in natural sentence casing via `translateProseToVi` (dedicated cache `detail-synopsis-translations.v1.json`) — never pass prose through `formatVietnameseTitle`.
- Every entry returned by `getCatalogSourcesStatus()` MUST include `family`, `familyLabel`, `contentLanguage`, `playbackMode` (`native` | `hybrid` | `embed`), `posterAspect` (`portrait` | `landscape`), `isFeatured`, and `parentSource`.
- **Aspect-ratio fidelity**:
  - Landscape (`16:9`) sources MUST use `16:9` aspect in dedicated landscape rails and landscape search grids, or non-cropping framed presentation in mixed grids. Never hard-crop `16:9` covers into `2:3` or `2:3` posters into `96×56` boxes.
- **Navigation & Source Privacy**:
  - Backend providers (403+ sources) remain strictly internal to `apps/api` (exposed only through admin-only diagnostics on `/v1/catalog/sources` behind `requireAuth` + `admin` role).
  - Public catalog and search endpoints MUST strip `source`, `sourceLabel`, `provider`, and `providerLabel` from items/details (and `seoMeta`), and return `sources: []` on `/v1/catalog/home`.
  - Home rails and categories MUST use curated in-app names only (never backend provider brand names); playback server labels MUST normalize to neutral Vietnamese labels (`Máy chủ N` or `Máy chủ N · Vietsub|Thuyết minh|Lồng tiếng`).
  - Frontend UI MUST NOT display backend source pickers, source badges, upstream browser links, or raw provider errors.
  - All `Title` / `Watch` navigation MUST use `buildTitleRoute(slug)` and `buildWatchRoute(slug)` (URL-encoding slugs containing `:`, `~`, `%`).
- **UI cleanliness**: Render concise, purposeful end-user Vietnamese UI only. Never display internal library/protocol jargon (`HLS`, `MP4`, `MacCMS`, `WebView2`, `iframe`, `SQLite`) or developer spec notes on user controls.

## 3. Unified Player Capabilities & Embed-vs-Native Contract

- Both `createLivePlaybackSession` and `createPlaybackSession` in `apps/api/src/modules/playback/playback.service.js` MUST emit `capabilities`:
  `{ supportsNativeControls, supportsSubtitles, supportsAiDubbing, supportsDownload, supportsWatchParty, supportsProgressTracking }`.
- Every Watch HUD button, Title Detail download action, offline batch action, keyboard shortcut, heartbeat, and AI subtitle/dubbing trigger MUST gate on `capabilities` / `supportsDownload`.
- Embed streams MUST play inline across Web, Windows (`webview_win_floating`), and Android (`webview_flutter`) via signed `/v1/playback/embed-frame?token=...` with `Referrer-Policy: strict-origin-when-cross-origin`:
  - Render embed controls in a slim docked top bar outside the WebView/iframe bounds so controls neither cover player corners nor get occluded by Win32 HWND overlays.
  - On Windows (`webview_win_floating`), toggle `setVisibility(false)` whenever overlay panels, modal dialogs, loading spinners, locks, or error cards are shown.

## 4. Async Safety, Cloud Sync & Cross-Source Identity

- **Client concurrency**: Every async ViewModel flow (`WatchViewModel`, `SearchViewModel`, `HomeViewModel`, `TitleDetailViewModel`) MUST guard state mutations with monotonic request-epoch counters and `_disposed` checks after every `await`, cancel debounced timers on filter changes, make player listener setup idempotent, and release superseded server playback leases.
- **Persistent navigation & reactive bus**: Primary shell tabs (`/`, `/search`, `/library`, `/account`) MUST stay mounted under `StatefulShellRoute.indexedStack` and synchronize local/remote mutations via `UserActivityBus`.
- **Progress & sync integrity**:
  - Enforce unified completion threshold `WATCH_COMPLETION_RATIO = 0.95` across backend and client.
  - Heartbeat and `upsertWatchProgress` MUST preserve non-empty `title_name`, `episode_title`, `poster_url`, `episode_slug`, keep `GREATEST(duration_seconds)`, and enforce Last-Write-Wins (`updated_at <= EXCLUDED.updated_at`) across Postgres, Supabase REST, JSON store, and local DB.
  - Record deletions in `sync_tombstones` and apply timestamp-preserving merges (`SyncStartedAt` + tombstones) instead of destructive `replaceProfile*` wipes.
- **Atomic Web auth**: Persist Web auth state in a single atomic JSON key (`auth_session_v1`), filter `StorageEvent.key`, and coordinate token refreshes across tabs via lock + storage re-read before invalidating sessions.
- **Cross-source identity & recovery**: Match coin unlocks and rentals via `canonicalTitleSlug` + `episodeNumber` as well as exact `episodeId`; resolve live episodes asynchronously via `resolveAnyLiveEpisodeByIdAsync(episodeId, { titleSlug })` backed by `episode-slug-index.json`.

## 5. AI Subtitle, VietSub, Progressive ASR & AI Dubbing

- Resolve public backend URLs dynamically from request host (`resolveRequestPublicUrl(req)`) unless `API_PUBLIC_URL` is explicitly configured; normalize loopback/relative URLs in Flutter via `ApiClient.resolveApiUrl`. Verify own signed/cached subtitle routes locally without triggering external SSRF errors.
- Subtitle parsing & translation: preserve cue dialogue lines starting with `NOTE`/`STYLE`/`REGION` (`inCue` check), support `.vtt`/`.srt`/`.ass`/`.ssa` and multi-encoding decoding, drop the 1,800-cue truncation ceiling (`MAX_TRANSLATE_CUES = 6000`), send Google Translate payloads via `POST` form-urlencoded with `429`/`5xx` backoff, apply `thinkingConfig: { thinkingBudget: 0 }` for Gemini 2.5, and isolate `historical_kr_jp` localization from Chinese rules.
- Progressive ASR & AI Dubbing: default CPU Whisper model to `base`, return `GET /subtitles/auto-generate/:jobId` immediately without awaiting `job.queue`, invoke lazy `resolveLiveStream()` before audio extraction, support HLS `#EXT-X-MAP` + `#EXT-X-MEDIA:TYPE=AUDIO`, drain `proc.stderr` in Node TTS workers, trigger non-blocking background Piper model downloads with immediate Edge TTS fallback, handle `player.stream.error` + pause guards in `IoAiDubbingEngine`/`WebAiDubbingEngine`, support Web `setSubtitleDelay`, and update Android `Media3` overlay `SubtitleView` without reloading `MediaItem`.

## 6. Verification & Release Workflow

- **Backend check**: `cd apps/api && npm run check && npm test`
- **Client check**: `cd apps/client-app && flutter analyze && flutter test`
- **Production builds**: `flutter build web --release` and `flutter build windows --release`
- **Desktop binary rule**: After building Windows Release, terminate running app instances, sync build artifacts in-place to the installed desktop directory, and verify `SHA-256` equality.

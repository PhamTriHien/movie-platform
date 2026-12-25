# Kiến trúc Dự án Movie Platform (Clean Architecture & Deep Modules)

Tài liệu đặc tả kiến trúc hệ thống, các ranh giới (seams) và báo cáo kiểm toán phụ thuộc thực tế cho nền tảng xem phim đa nền tảng **Android + Desktop + Web SEO**.

Từ vựng miền nghiệp vụ tuân theo [GLOSSARY.md](../GLOSSARY.md); các quyết định kiến trúc không thể đảo ngược nhanh được ghi nhận tại [docs/adr/](./adr/).

---

## 1. Kiến trúc Tổng thể & Quy tắc Phụ thuộc (Dependency Rule)

Toàn hệ thống tổ chức theo 4 thành phần tách biệt vai trò:

```text
[Unified Flutter: Web (hls.js) / Android Media3 / Desktop media_kit]
                          │  Bearer JWT + Device Fingerprint
                          ▼
                       [apps/api — Express 5 Modular Monolith]
                     (Auth, Catalog, Search, Playback, Billing, Activity, Offline)
                          │                   │                    │
                          ▼                   ▼                    ▼
                  [Supabase Cloud]         [Redis]           [Meilisearch]
                  (Schema: movie)    (Cache + Lua Leases)    (Optional Search)
                          ▲
                          │ BullMQ / CLI Sync
                  [workers/media-sync]
                          │ MediaSourceRegistry Seam
         ┌────────────────┼─────────────────┬──────────────────┐
         ▼                ▼                 ▼                  ▼
  [Open CENC/HLS]   [OPhim / KKPhim]    [NguonC]         [TMDB Metadata]
```

### 1.1. Composition Root của từng Ứng dụng

Mọi quyết định chọn **Adapter** cụ thể chỉ nằm tại đúng một điểm ghép nối ngoài cùng (Composition Root):
- **`apps/api`**: [apps/api/src/app.js](../apps/api/src/app.js) gắn middleware xác thực, router các module và bộ xử lý lỗi.
- **`workers/media-sync`**: [workers/media-sync/src/main.js](../workers/media-sync/src/main.js) khởi tạo kết nối DB/Redis và điều phối các job đồng bộ/bảo trì.
- **`apps/client-app`**: [apps/client-app/lib/core/app_dependencies.dart](../apps/client-app/lib/core/app_dependencies.dart) khởi tạo service, repository, vault và tiêm xuống tầng UI; [app_player_engine.dart](../apps/client-app/lib/player/app_player_engine.dart) chọn `WebVideoPlayerEngine`, `AndroidMedia3PlayerEngine` hoặc `DesktopMpvPlayerEngine`.
- **Web Unified Host**: [scripts/serve-flutter-web.js](../scripts/serve-flutter-web.js) phục vụ bản biên dịch Flutter Web SPA trên cổng `3000`.

### 1.2. Policy Ownership (Ai nắm luật nghiệp vụ?)

Theo nguyên tắc Clean Architecture:
- **Backend (`apps/api`) sở hữu toàn bộ luật nghiệp vụ**: quyền xem theo `Plan` và `Subscription`, số luồng xem đồng thời (`Playback Lease`), hạn mức `Offline Authorization`, xác thực chữ ký thanh toán `PayOS` / `Google Play`, và kiểm tra `SSRF` cho proxy.
- **Clients (`client-app` trên Web/Android/Desktop) không tự tính lại quyền**: Client gửi yêu cầu cấp phiên phát hoặc tải ngoại tuyến lên `apps/api` và thực thi đúng quyết định trả về (`manifestUrl`, `drm`, `maxResolution`, `licenseExpiresAt`). Logic trình bày (format thời lượng, nhãn hiển thị, responsive breakpoint) nằm ở ViewModel/UI.

---

## 2. Thiết kế Các Deep Modules & Seams Cốt lõi

Một **Seam** chỉ thực sự có giá trị khi có từ **hai Adapter trở lên** thay thế nhau qua một **Interface** nhỏ gọn (giữ **Depth** cao và **Locality** rõ ràng):

| Seam | Interface gọn (Caller nhìn thấy) | Adapters thực tế | Phân loại phụ thuộc |
| :--- | :--- | :--- | :--- |
| **`MediaSourceRegistry`** *(Ingestion & Normalization)* | `listLatest(page)`, `search(keyword, page)`, `getTitleDetail(slug)` → trả về `NormalizedTitleInput` | `ExternalHlsFeedAdapter`, `TmdbMetadataAdapter`, mở rộng cho `OphimKkphimAdapter`, `NguonCAdapter`, `StremioAddonAdapter` | **True External** (timeout, validate schema, SSRF guard) |
| **`AppPlayerEngine`** *(Cross-Platform Player)* | `initialize()`, `load(source)`, `play()`, `pause()`, `seekTo()`, `setPlaybackSpeed()`, `buildVideoView()` | `AndroidMedia3PlayerEngine` (Media3 + Widevine) và `DesktopMpvPlayerEngine` (`media_kit` + Signed/Loopback URL) | **Platform Native** (MethodChannel/FFI) |
| **`BillingProvider`** *(Payment Gateway)* | `createCheckoutSession(input)` / `verifyPurchase(input)` | `PayOsProvider` (VietQR + HMAC-SHA256) và `GooglePlayBillingProvider` (AndroidPublisher v3) | **True External** |
| **`TitleSearchEngine`** *(Catalog Search)* | `searchTitles({ q, type, genre, year, page, limit })` | `MeilisearchAdapter` và `PostgresTrigramSearchAdapter` (`movie.search_titles`) | **Remote / Local-substitutable** |
| **`PlaybackLeaseStore`** *(Concurrency Guard)* | `acquireLease()`, `renewLease()`, `releaseLease()`, `countActiveLeases()` | `RedisLuaLeaseAdapter` và `PostgresLeaseAdapter` (`movie.playback_leases`) | **Remote / DB Fallback** |

### Nguyên tắc thiết kế Seam `MediaSourceRegistry` cho Nguồn Phim Miễn phí

Để tích hợp đồng thời nguồn hợp pháp (`TMDB + Open CENC`) lẫn các nguồn chia sẻ JSON (`OPhim`, `KKPhim`, `NguonC`, `Stremio Addon`) mà không làm phình giao diện bên trong:
- Mỗi **Adapter** tự chịu trách nhiệm: (1) gọi HTTP với `AbortSignal.timeout`, (2) ghép URL ảnh tuyệt đối, (3) ánh xạ `server_name` + `server_data[]` (hoặc `items[]`) thành mảng `episodes` kèm `mediaAssets` đã chuẩn hóa `providerType`, `audioLanguage` và `manifestUrl`.
- Toàn bộ logic `UPSERT` vào 5 bảng `movie.titles`, `movie.genres`, `movie.seasons`, `movie.episodes`, `movie.media_assets` nằm gọn trong **một Deep Module duy nhất** ([sync-catalog.job.js](../workers/media-sync/src/jobs/sync-catalog.job.js)). Khi thêm nguồn phim mới, chỉ cần viết thêm 1 Adapter mới (tuân thủ Open/Closed Principle).

---

## 3. Clean Architecture Review Report (Kiểm toán Mã nguồn Thực tế)

Đã tiến hành quét tĩnh toàn bộ `import` xuyên suốt `apps/api/src/modules` và `apps/client-app/lib` để kiểm chứng Dependency Rule.

### Summary
- **Overall Assessment:** `Good` — Cả Frontend Flutter (`lib/ui/**` qua `AuthSessionPort`) và Backend Express (`apps/api/src/modules/**/*.routes.js` với `0` import trực tiếp `database/db.js` hoặc `integrations/video-provider/`) đều tuân thủ đầy đủ Dependency Rule của Clean Architecture.

### Dependency Rule Analysis

1. **Đã xử lý — Flutter UI / ViewModel tách khỏi `data/services/auth_service.dart`:**
   - Toàn bộ 5 màn hình & ViewModel (`account`, `home`, `plans`, `title_detail`, `watch`) đã chuyển sang phụ thuộc vào `AuthSessionPort` (`lib/domain/ports/auth_session_port.dart`) do `AuthRepository` cài đặt và tiêm qua `AppDependencies`.

2. **Đã xử lý — Backend Express Route Handlers tách sạch khỏi `database/db.js` & `integrations/video-provider/` (`0` vi phạm còn lại):**
   - `apps/api/src/modules/activity/activity.routes.js` chỉ gọi `activity.service.js` (toàn bộ SQL và validation nằm trong `activity.service.js`).
   - `apps/api/src/modules/auth/devices.routes.js` chỉ gọi `devices.service.js` (toàn bộ SQL và quản lý thiết bị/lease nằm trong `devices.service.js`).
   - `apps/api/src/modules/offline/offline.routes.js` chỉ gọi `offline.service.js` (toàn bộ transaction, kiểm tra hạn mức và ký token HLS/DRM nằm trong `offline.service.js`).
   - `apps/api/src/modules/playback/playback.routes.js` chỉ nhập `playback.service.js`, `common/errors.js`, và `auth/supabase-auth.middleware.js`; logic `proxyHlsRequest` và `proxyWidevineLicenseRequest` đã được đóng gói trong `playback.service.js`.

### Layer Structure Review

- **Entities / Domain Models:** `Good` — `apps/client-app/lib/domain/models/*.dart` hoàn toàn thuần túy, chỉ chứa model bất biến và parse JSON, không import `http`, `sqflite`, hay Flutter UI (`playback_models.dart` chỉ import `title_models.dart`).
- **Use Cases / Backend Services:** `Good` — Toàn bộ module backend (`catalog`, `search`, `billing`, `playback`, `activity`, `devices`, `offline`, `shorts`) đã tách nghiệp vụ và SQL vào tầng `*.service.js`; `catalog`, `search`, `playback` và `shorts` hỗ trợ tổng hợp đa nguồn trực tiếp qua `multi-source.aggregator.js` (`phimapi.live.js`, `maccms.live.js`, `nguonc`, `archive`, `peertube`, `odysee`, `acfun`, ...) khi chưa cấu hình `DATABASE_URL`.
- **Interface Adapters:** `Good` — Flutter Unified Web (`apps/client-app` + `scripts/serve-flutter-web.js`), `AppPlayerEngine` (`WebVideoPlayerEngine`, `AndroidMedia3PlayerEngine`, `DesktopMpvPlayerEngine`), `apps/client-app/lib/ui/**` và toàn bộ `apps/api/src/modules/**/*.routes.js` chỉ đóng vai trò HTTP/UI Adapter mỏng.
- **Infrastructure:** `Good` — PostgreSQL pool (`db.js`), Redis Lua leases (`redis.js`), SSRF guard (`ssrf.js`), Android Kotlin Media3, Desktop AES-256 Vault, và `MediaSourceRegistry` (`workers/media-sync/src/providers/`) được đóng gói gọn và có test kiểm chứng độc lập.

### Recommendations

1. **Completed (Ranh giới kiến trúc & mở rộng nguồn phim):**
   - Đã tách `activity.service.js`, `devices.service.js`, `offline.service.js` và gom `proxyHlsRequest` / `proxyWidevineLicenseRequest` vào `playback.service.js` (`0` import trực tiếp `db.js` hoặc `video-provider/` trong `*.routes.js`).
   - Đã triển khai `MediaSourceRegistry` trong `workers/media-sync/src/providers/` kèm `phimapi.adapter.js` và `internet-archive.adapter.js` để chuẩn hóa đa nguồn phim trước khi `UPSERT` vào schema `movie.*`.
2. **Medium Priority (Kiểm thử qua interface của Deep Module):**
   - Bổ sung integration test trên `playback.service.js` và `billing.service.js` bằng in-memory/substitutable lease & DB test double thay vì test xuyên qua HTTP layer.
3. **Long-term:**
   - Khi lượng người dùng lớn, tách riêng worker đồng bộ và dịch vụ `playback` thành container độc lập sử dụng chung `movie.*` và Redis cluster mà không cần đổi contract OpenAPI.

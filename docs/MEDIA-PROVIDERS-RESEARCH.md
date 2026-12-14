# Nghiên cứu Hệ sinh thái Share API Nguồn Phim & Kiến trúc Web Phim Miễn Phí

Tài liệu tổng hợp phân tích kỹ thuật các mô hình mã nguồn mở quốc tế (`Stremio`, `Consumet`, `Jellyfin`), đặc tả cấu trúc JSON của các hệ thống chia sẻ API nguồn phim phổ biến tại Việt Nam (`OPhim`, `KKPhim / PhimAPI`, `NguonC`), cùng phương án ánh xạ chuẩn hóa vào schema `movie.*` của dự án.

---

## 1. Hệ sinh thái Mã nguồn mở Quốc tế Tham chiếu Kiến trúc

| Dự án / Chuẩn | Mô hình cốt lõi | Cơ chế tách nguồn phim | Điểm rút ra cho dự án |
| :--- | :--- | :--- | :--- |
| **Stremio** (`stremio-addon-sdk`, `stremio-web`) | Decoupled Addon Protocol | Giao thức REST chuẩn hóa 4 endpoint: `/manifest.json`, `/catalog/:type/:id.json`, `/meta/:type/:id.json`, `/stream/:type/:id.json` | Tách hẳn bộ thu thập/giải mã link khỏi ứng dụng lõi; ứng dụng chỉ làm việc với 1 chuẩn `Stream` và `Meta` duy nhất. |
| **Consumet** (`consumet.ts`) | OOP Provider Inheritance | Lớp trừu tượng `BaseParser` / `MovieParser` quy định `search()`, `fetchMediaInfo()`, `fetchEpisodeSources()`; mỗi trang nguồn là một adapter kế thừa | Chuẩn hóa nhiều cấu trúc JSON/HTML khác nhau về 1 model đầu ra đồng nhất, dễ bật/tắt khi một nguồn chết. |
| **Jellyfin** (`jellyfin`, `streamyfin`) | Self-hosted Media Server | Tách `MediaSourceInfo` (Direct Play / HLS Transcode), quản lý thư viện tập trung, đồng bộ tiến độ xem đa thiết bị | Mô hình tách Control Plane (metadata, progress) khỏi Data Plane (media stream) và kiểm soát phiên phát theo thiết bị. |
| **TMDB + Open CENC** (Blender / Shaka Demo) | Hợp pháp cho đồ án học thuật | TMDB cung cấp metadata đa ngôn ngữ (`vi-VN`), poster/backdrop CDN ổn định; Blender/Shaka cung cấp luồng HLS ABR & DASH Widevine CENC công khai | Đáp ứng đầy đủ kiểm thử Widevine DRM thật trên Android/Web và không vướng rủi ro bản quyền khi bảo vệ đồ án. |

---

## 2. Đặc tả Thực tế Hệ sinh thái Share API Nguồn Phim Việt Nam

Các kho mã nguồn web phim mở trên GitHub tại Việt Nam chủ yếu xoay quanh 3 chuẩn API JSON công khai: **OPhim**, **KKPhim (PhimAPI)** và **NguonC**.

### 2.1. OPhim (`ophim1.com`)

- **Endpoints tiêu chuẩn:**
  - Danh sách mới cập nhật: `GET /v1/api/danh-sach/phim-moi-cap-nhat?page={page}`
  - Tìm kiếm: `GET /v1/api/tim-kiem?keyword={keyword}&page={page}`
  - Chi tiết phim & tập: `GET /v1/api/phim/{slug}`
- **Đặc điểm cấu trúc JSON:**
  - Đường dẫn ảnh (`poster_url`, `thumb_url`) thường trả về dạng tương đối (ví dụ `ten-phim-thumb.jpg`), cần ghép với tiền tố `APP_DOMAIN_CDN_IMAGE` (hoặc cấu hình `CDN_IMAGE_BASE`) trong payload.
  - Danh sách phát lồng 2 cấp trong `episodes`:
    - Cấp 1 (`server_name`): phân nhóm nguồn phát như `"Vietsub #1"`, `"Thuyết Minh"`, `"Lồng Tiếng"`.
    - Cấp 2 (`server_data[]`): từng tập chứa `name`, `slug`, `filename`, `link_embed` (iframe), và `link_m3u8` (luồng HLS trực tiếp dùng cho player tùy biến).

### 2.2. KKPhim / PhimAPI (`phimapi.com`)

- **Endpoints tiêu chuẩn:**
  - Danh sách mới cập nhật: `GET /danh-sach/phim-moi-cap-nhat?page={page}`
  - Tìm kiếm: `GET /v1/api/tim-kiem?keyword={keyword}&page={page}`
  - Chi tiết phim & tập: `GET /phim/{slug}`
- **Đặc điểm cấu trúc JSON:**
  - Khuôn dữ liệu chi tiết gần như tương đồng hoàn toàn với OPhim (`movie` + `episodes[].server_data[]`), cho phép tái sử dụng chung một **Adapter chuẩn hóa** chỉ khác `baseUrl` và cách lấy tiền tố ảnh.

### 2.3. NguonC (`phim.nguonc.com`)

- **Endpoints tiêu chuẩn:**
  - Danh sách mới cập nhật: `GET /api/films/phim-moi-cap-nhat?page={page}`
  - Tìm kiếm: `GET /api/films/search?keyword={keyword}&page={page}`
  - Chi tiết phim & tập: `GET /api/film/{slug}`
- **Đặc điểm cấu trúc JSON:**
  - Đổi tên khóa cấp gốc sang `film` thay vì `movie` (`original_name`, `description`, `poster`, `category`, `episodes`).
  - Danh sách tập trong từng server dùng `items[]` với trường luồng trực tiếp (`m3u8` hoặc `embed`) thay cho `server_data[]` + `link_m3u8`.

---

## 3. Kiến trúc Phổ biến của các Repo Web / App Phim Miễn Phí trên GitHub

Qua khảo sát các dự án mã nguồn mở sử dụng nguồn API trên:

1. **Nhánh Web (Next.js App Router + Tailwind):**
   - Gọi trực tiếp API bên ngoài ngay trong Server Components hoặc Route Handlers, truyền `link_m3u8` xuống `Hls.js` / `Artplayer` / `Shaka Player`, hoặc fallback sang `link_embed` khi nguồn chặn CORS.
   - Lưu lịch sử xem và yêu thích tạm vào `localStorage` của trình duyệt (không đồng bộ liên thiết bị).
2. **Nhánh Mobile/Desktop (Flutter Clean Architecture):**
   - Chia 3 tầng `data / domain / presentation` dùng `Dio` gọi thẳng API nguồn phim, cache cục bộ bằng `Hive`/`SQLite`, phát `link_m3u8` bằng `media_kit` (`libmpv`) hoặc `ExoPlayer`.
   - Không có lớp xác thực tài khoản, thanh toán gói, giới hạn thiết bị đồng thời, hay DRM.

---

## 4. Bảng Ánh xạ Chuẩn hóa Đa nguồn vào Schema `movie.*`

Dự án không phụ thuộc vào cấu trúc JSON riêng của từng nguồn. Mọi nguồn đều được adapter của `workers/media-sync` chuẩn hóa trước khi lưu vào PostgreSQL:

| Trường nguồn (`OPhim / KKPhim`) | Trường nguồn (`NguonC`) | Chuẩn nội bộ (`movie.*`) | Quy tắc chuẩn hóa |
| :--- | :--- | :--- | :--- |
| `movie._id` / `movie.slug` | `film.id` / `film.slug` | `titles.external_source`, `titles.external_id`, `titles.slug` | Khóa duy nhất `(external_source, external_id)` chống trùng khi sync lại. |
| `movie.name` / `origin_name` | `film.name` / `original_name` | `titles.title`, `titles.original_title` | Tự động sinh `titles.search_text` không dấu phục vụ tìm kiếm tiếng Việt. |
| `movie.type` (`single`, `series`, `hoathinh`) | `film.category` / số tập | `titles.type` (`movie` \| `series`) | Quy chuẩn về 2 loại duy nhất (`movie` nếu 1 tập/phim lẻ, `series` nếu nhiều tập). |
| `poster_url` / `thumb_url` | `poster_url` / `thumb_url` | `titles.poster_url`, `titles.backdrop_url` | Bắt buộc chuyển thành URL tuyệt đối (`https://...`) ngay tại bước ingestion. |
| `episodes[].server_data[]` | `episodes[].items[]` | `movie.episodes` + `movie.media_assets` | **Quy tắc quan trọng:** Không nhân bản `episode` theo số server. Mỗi tập chỉ tạo 1 bản ghi `movie.episodes` theo `episode_number`; các server (`Vietsub #1`, `Thuyết Minh`, `Lồng Tiếng`) tách thành nhiều dòng `movie.media_assets` cùng trỏ về `episode_id` đó, phân biệt qua `provider_name` và `audio_language`. |
| `link_m3u8` | `m3u8` | `media_assets.manifest_url` (`provider_type = 'external_hls'`) | Bỏ qua `link_embed` iframe khi xây dựng player tùy biến; chỉ nhận luồng `.m3u8` hợp lệ. |
| Shaka / Open CENC DASH | — | `media_assets` (`provider_type = 'widevine_cenc'`, `drm_protected = true`) | Lưu kèm `drm_license_url` để đi qua `/v1/playback/drm/license` khi phát trên Android/Web. |

---

## 5. Sáu Điểm yếu của Repo Web Phim Free & Cách Kiến trúc Dự án Khắc phục

| # | Điểm yếu thường gặp ở repo web phim free | Giải pháp kiến trúc trong `movie-platform` |
| :---: | :--- | :--- |
| **1** | **Gọi API ngoài trực tiếp lúc user mở trang:** Nếu API nguồn chậm hoặc sập, Next.js SSR bị treo hoặc rớt Google SEO. | **Sync-First Catalog:** `workers/media-sync` đồng bộ bất đồng bộ vào Supabase PostgreSQL + Redis/Meilisearch; Next.js chỉ đọc dữ liệu nội bộ ổn định. |
| **2** | **Chết link hoặc bị chặn CORS trên trình duyệt Web:** Nhiều CDN `.m3u8` chặn `Origin` từ localhost/domain khác hoặc yêu cầu `Referer`. | **Signed HLS Proxy + SSRF Guard:** `/v1/playback/hls-proxy` ký URL bằng HMAC-SHA256 ngắn hạn, kiểm tra chặn IP nội bộ (`ssrf.js`), fetch upstream và viết lại URL segment với header CORS hợp lệ. |
| **3** | **Khóa chặt code vào 1 nhà cung cấp (OPhim hoặc KKPhim):** Đổi tên miền là phải sửa rải rác khắp UI và Backend. | **Pluggable Provider Seam:** Cô lập hoàn toàn logic parse JSON theo từng adapter; API, Web và Flutter chỉ nhìn thấy schema `movie.*` và `PlaybackSession`. |
| **4** | **Không hỗ trợ Widevine DRM & Offline bảo mật:** Chỉ phát HLS thô, ai cũng copy được link gốc. | **Dual DRM Architecture:** Android dùng Media3 (`Widevine L1/L3` + `OfflineLicenseHelper`), Web dùng Shaka EME, Desktop dùng `media_kit` + AES-256-GCM loopback vault; mọi phiên phát đều kiểm tra gói cước và lease trên Redis/PostgreSQL. |
| **5** | **Không đồng bộ tiến độ & thiết bị đa nền tảng:** Lưu lịch sử trong `localStorage` riêng từng máy. | **Centralized State & Leases:** `watch_progress`, `watchlist`, `user_devices`, `playback_leases` quản lý tập trung qua `apps/api`, đồng bộ liền mạch giữa Android, Desktop và Web. |
| **6** | **Rủi ro bản quyền khi bảo vệ đồ án:** Dùng phim thương mại lậu trực tiếp dễ vi phạm quy định học thuật. | **Clean Demo Provenance:** Dữ liệu seed mặc định sử dụng nguồn mở Creative Commons (Blender Foundation / Google Shaka Widevine CENC) kết hợp metadata chuẩn từ TMDB; lớp adapter đọc nguồn ngoài đóng vai trò minh họa khả năng mở rộng đa nguồn. |

---

## 6. Tổng hợp Đa nguồn Live, Bộ dữ liệu Đánh giá Thực tế & Reviews (`/v1/reviews/*`)

### 6.1. Multi-Source Live Aggregation (`multi-source.aggregator.js`)

Khi `DATABASE_URL` chưa cấu hình (hoặc khi client truy vấn theo `source`), `apps/api` tổng hợp song song (`Promise.allSettled`) từ các provider sau:

- **KKPhim (`phimapi.live.js`)**: Dùng `/danh-sach/phim-moi-cap-nhat-v3?page={page}` để lấy danh sách mới kèm `imdbId`, `tmdbId`, `voteCount`, `modified.time`, cùng các danh mục `phim-chieu-rap` (`theaters`), `phim-sap-chieu` (`upcoming`), `phim-le` (`movies`), `phim-bo` (`series`), `hoat-hinh` (`animation`), `tv-shows`.
- **Nguồn C (`nguonc.live.js`)**: Chuẩn hóa các nhóm `category` (`Định dạng`, `Thể loại`, `Quốc gia`), `casts`, `director`, `imdb`/`tmdb`, và danh sách tập (`m3u8` -> `hls`, `embed` -> `embed`). Các mục chỉ có ở Nguồn C được gắn tiền tố slug `nc:{slug}` khi tổng hợp, và chi tiết `nc:*` tự động đối chiếu không chặn lỗi với KKPhim để ưu tiên chèn thêm luồng `.m3u8` nếu có.
- **Phim4K / VSMov (`vsmov.live.js`)**: Truy vấn `VSMOV_BASE_URL` (`https://vsmov.com/api`) cho danh mục `phim-moi-cap-nhat`, `phim-le`, `phim-bo`, `the-loai/hoat-hinh`, tìm kiếm `/tim-kiem` và chi tiết `/phim/{slug}`. Gắn tiền tố `vs:{slug}` khi tổng hợp, tự suy dẫn luồng HLS trực tiếp `https://{host}.streamvsmov.com/stream/{id}/master.m3u8` từ `link_embed` kèm dự phòng embed và đối chiếu chéo với KKPhim.
- **FeiFan & iKun (`maccms.live.js`)**: Kết nối 2 kho MacCMS10 công khai có luồng HLS `.m3u8` & ảnh HTTPS ổn định cổng 443 (`FeiFan` slug `ff:{vodId}` ~`99.5k` phim qua `FFZY_BASE_URL`, `iKun` slug `ik:{vodId}` ~`68k` phim qua `IKUN_BASE_URL`, chặn chặt thể loại người lớn), hỗ trợ đầy đủ phim lẻ/phim bộ/hoạt hình, phân quyền xem trước 3 tập đầu và `seasons` chuẩn hóa.
- **Internet Archive (`internet-archive.live.js`)**: Truy vấn `collection:feature_films AND mediatype:movies AND format:MPEG4 AND num_reviews:[10 TO *] AND avg_rating:[4 TO 5] AND NOT subject:exploitation` sắp xếp theo `num_reviews desc`, gắn slug `ia:{identifier}`, lấy tệp `.mp4` tốt nhất (`streamType = 'mp4'`) và bộ nhớ đệm `reviews[]` cộng đồng.
- **PeerTube Films (`peertube.live.js`)**: Truy vấn `PEERTUBE_SEARCH_URL` (`https://sepiasearch.org/api/v1/search/videos`, `categoryOneOf=2`), gắn slug `pt:{host}~{uuid}`, gọi API chi tiết instance có kiểm tra SSRF để lấy ưu tiên `HLS (.m3u8)`, `MP4` chất lượng cao nhất (`<=1080p`) và `Embed`.
- **Dailymotion Phim (`dailymotion.live.js`)**: Truy vấn `DAILYMOTION_API_URL` (`https://api.dailymotion.com/videos`, `channel=shortfilms`, ưu tiên ngôn ngữ `vi` kèm fallback quốc tế), gắn slug `dm:{id}`, trích xuất luồng phát `embed` chính thức `https://geo.dailymotion.com/player.html?video={id}`.
- **Phim AI (`ai-films.live.js`, `cn-ai-films.live.js`)**: Tổng hợp đa nguồn song song từ cả kho quốc tế (`PeerTube / SepiaSearch` slug `ai:pt~{host}~{uuid}`, `Odysee / LBRY` slug `ai:od~{claimId}`, `Dailymotion AI Cinema` slug `ai:dm~{id}`, `Internet Archive Open-Source` slug `ai:ia~{identifier}`) lẫn 6 nguồn **Phim AI Trung Quốc (`AI漫剧`, `AI短剧`, `AI动漫`, `AI短片`, `AI电影`)** công khai miễn phí (`BaoFeng` `ai:cn~bfzy~{vodId}` `type=68`, `LiangZi` `ai:cn~lzi~{vodId}` `type=52`, `MoDu` `ai:cn~modu~{vodId}` `type=42`, `MaoTai` `ai:cn~mtzy~{vodId}` `type=54,56`, `WuJin` `ai:cn~wujin~{vodId}` `type=63`, và `AcFun` `ai:ac~{contentId}`).
- **Vietsub & Lồng tiếng AI (`subtitle.service.js`, `ai-dub.service.js`)**: Tự động tìm phụ đề theo IMDb (`OpenSubtitles v3`), sidecar `.srt`/`.vtt` trên `Internet Archive` và `PeerTube /captions`, chuẩn hóa `SRT -> WebVTT`, dịch tự động theo lô sang tiếng Việt (`AI Vietsub`) qua `/v1/playback/subtitles/vtt?token=...` (kèm nhập URL/text tùy chỉnh `POST /v1/playback/subtitles/vietsub`), và tổng hợp giọng đọc tiếng Việt MP3 chia câu `<=180` ký tự (`GET /v1/playback/ai-dub/tts`, `POST /v1/playback/ai-dub/cues`) đồng bộ với `WatchViewModel` và `AiDubbingEngine` (hạ âm lượng gốc khi đọc).
- **OPhim (`ophim.live.js`)**: Mirror dự phòng tùy chọn (domain gốc `ophim1.com`/`ophim.live` đã ngừng cấp endpoint công khai), chỉ kích hoạt khi `OPHIM_BASE_URL` được cấu hình.
- **Endpoints mới**: `GET /v1/catalog/sources`, `GET /v1/catalog/latest?source=&category=&page=&limit=`, `GET /v1/search?source=`, `GET /v1/playback/subtitles/vtt`, `GET /v1/playback/subtitles/episode/:episodeId`, `POST /v1/playback/subtitles/vietsub`, `GET /v1/playback/ai-dub/tts`, `POST /v1/playback/ai-dub/cues`. Luồng `mp4` phát trực tiếp qua URL HTTPS đã xác thực; luồng `embed` chỉ phát trực tuyến và bị từ chối tải ngoại tuyến với HTTP `422`.

### 6.2. Real Ratings Datasets (`apps/api/src/integrations/ratings/`)

- **IMDb (`title.ratings.tsv.gz`)**: Tải và giải nén luồng qua `zlib.createGunzip()` + `readline` vào bộ nhớ đệm gọn (`lookupImdbRating(imdbId)`).
- **MovieLens (`ml-latest-small.zip`)**: Đọc trực tiếp từ file ZIP bằng `zip-reader.js` (`node:zlib`), tổng hợp điểm trung bình thang 5, số lượt đánh giá, phân bố `1..5` sao và tối đa 6 tag phổ biến (`lookupMovieLensRating({ imdbId, tmdbId })`), lưu chỉ mục JSON cục bộ `movielens-index.json`.
- **Cinemeta Fallback (`lookupCinemetaRating`)**: Tra cứu dự phòng theo `imdbId` qua `CINEMETA_BASE_URL` với cache TTL giới hạn.
- **CLI đồng bộ**: Chạy `npm run sync:ratings` trong `apps/api` (`scripts/sync-ratings-datasets.js`), hoặc tự động warm-up bất đồng bộ khi `server.js` khởi động.

### 6.3. Reviews API (`/v1/reviews/*`)

- `GET /v1/reviews/datasets/status`: Trạng thái tải bộ dữ liệu IMDb và MovieLens.
- `GET /v1/reviews/titles/:slug`: Trả về tổng hợp điểm người dùng ứng dụng (`userSummary`), đánh giá của thiết bị/tài khoản hiện tại (`myReview`), bảng điểm đối chiếu thực tế (`externalRatings` từ `tmdb`, `imdb`, `movielens`, `archive`), và danh sách bình luận kết hợp (`origin: 'app' | 'community'`).
- `POST /v1/reviews/titles/:slug`: Tạo hoặc cập nhật đánh giá (`1..5` sao, `authorName`, `comment`) theo `userId` hoặc `deviceFingerprint`, lưu PostgreSQL (`movie.title_reviews`) khi có `DATABASE_URL` hoặc tệp JSON nguyên tử `user-reviews.json` khi chạy chế độ live.
- `DELETE /v1/reviews/titles/:slug/:reviewId`: Xóa đánh giá thuộc quyền sở hữu của người dùng hoặc thiết bị.

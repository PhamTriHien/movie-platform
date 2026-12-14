INSERT INTO movie.genres (id, slug, name)
VALUES
  ('10000000-0000-0000-0000-000000000001', 'hanh-dong', 'Hành động'),
  ('10000000-0000-0000-0000-000000000002', 'hoat-hinh', 'Hoạt hình'),
  ('10000000-0000-0000-0000-000000000003', 'khoa-hoc-vien-tuong', 'Khoa học viễn tưởng'),
  ('10000000-0000-0000-0000-000000000004', 'phieu-luu', 'Phiêu lưu'),
  ('10000000-0000-0000-0000-000000000005', 'hai-huoc', 'Hài hước')
ON CONFLICT (slug) DO NOTHING;

INSERT INTO movie.plans (
  id, code, name, description, price_vnd, billing_cycle_days,
  max_concurrent_streams, max_resolution, allow_offline_download,
  max_offline_downloads, google_play_product_id, is_active
)
VALUES
  (
    '20000000-0000-0000-0000-000000000001',
    'free',
    'Miễn phí',
    'Xem các nội dung miễn phí và bản xem thử ở độ phân giải HD.',
    0,
    0,
    1,
    '720p',
    false,
    0,
    NULL,
    true
  ),
  (
    '20000000-0000-0000-0000-000000000002',
    'standard_monthly',
    'Tiêu chuẩn',
    'Xem không giới hạn Full HD trên tối đa 2 thiết bị cùng lúc và tải về tối đa 5 tập.',
    49000,
    30,
    2,
    '1080p',
    true,
    5,
    'movie_standard_monthly',
    true
  ),
  (
    '20000000-0000-0000-0000-000000000003',
    'premium_monthly',
    'Cao cấp',
    'Chất lượng 4K Ultra HD trên tối đa 4 thiết bị đồng thời và tải ngoại tuyến lên đến 20 tập.',
    89000,
    30,
    4,
    '2160p',
    true,
    20,
    'movie_premium_monthly',
    true
  )
ON CONFLICT (code) DO NOTHING;

INSERT INTO movie.titles (
  id, slug, type, title, original_title, synopsis, release_year,
  country_code, age_rating, poster_url, backdrop_url, seo_meta,
  status, external_source, external_id
)
VALUES
  (
    '30000000-0000-0000-0000-000000000001',
    'sintel',
    'movie',
    'Sintel - Hành Trình Tìm Rồng',
    'Sintel',
    'Cô gái trẻ Sintel băng qua những vùng đất khắc nghiệt để tìm lại chú rồng nhỏ Scales mà cô từng cứu sống.',
    2010,
    'NL',
    'PG-13',
    'https://storage.googleapis.com/shaka-demo-assets/_images/sintel-poster.jpg',
    'https://storage.googleapis.com/shaka-demo-assets/_images/sintel-poster.jpg',
    '{"keywords":["sintel","blender","hoat hinh","phieu luu"]}'::jsonb,
    'published',
    'shaka-open-demo',
    'sintel-widevine'
  ),
  (
    '30000000-0000-0000-0000-000000000002',
    'angel-one',
    'series',
    'Angel One - Phi Đội Thiên Thần',
    'Angel One',
    'Loạt phim ngắn khoa học viễn tưởng theo chân phi hành đoàn điều tra tín hiệu lạ ngoài vành đai quỹ đạo.',
    2016,
    'US',
    'PG',
    'https://storage.googleapis.com/shaka-demo-assets/_images/angel-one.jpg',
    'https://storage.googleapis.com/shaka-demo-assets/_images/angel-one.jpg',
    '{"keywords":["angel one","khoa hoc vien tuong","phim bo"]}'::jsonb,
    'published',
    'shaka-open-demo',
    'angel-one-hls'
  ),
  (
    '30000000-0000-0000-0000-000000000003',
    'big-buck-bunny-dark-truths',
    'movie',
    'Big Buck Bunny - Sự Thật Bóng Tối',
    'Big Buck Bunny: Dark Truths',
    'Chú thỏ hiền lành Buck đối đầu nhóm gặm nhấm tinh quái để bảo vệ bình yên cho khu rừng xanh.',
    2008,
    'NL',
    'G',
    'https://storage.googleapis.com/shaka-demo-assets/_images/bbb-poster.jpg',
    'https://storage.googleapis.com/shaka-demo-assets/_images/bbb-poster.jpg',
    '{"keywords":["big buck bunny","hoat hinh","hai huoc"]}'::jsonb,
    'published',
    'shaka-open-demo',
    'bbb-dark-truths-hls'
  )
ON CONFLICT (slug) DO NOTHING;

INSERT INTO movie.title_genres (title_id, genre_id)
VALUES
  ('30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002'),
  ('30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000004'),
  ('30000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001'),
  ('30000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000003'),
  ('30000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000002'),
  ('30000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000005')
ON CONFLICT DO NOTHING;

INSERT INTO movie.seasons (id, title_id, season_number, name, synopsis)
VALUES
  (
    '40000000-0000-0000-0000-000000000002',
    '30000000-0000-0000-0000-000000000002',
    1,
    'Mùa 1',
    'Khởi đầu chiến dịch trinh sát tại vành đai Angel One.'
  )
ON CONFLICT (title_id, season_number) DO NOTHING;

INSERT INTO movie.episodes (
  id, title_id, season_id, episode_number, slug, title, synopsis,
  duration_seconds, is_free_preview, status
)
VALUES
  (
    '50000000-0000-0000-0000-000000000001',
    '30000000-0000-0000-0000-000000000001',
    NULL,
    1,
    'sintel-full',
    'Sintel (Bản đầy đủ)',
    'Phim ngắn hoàn chỉnh có bảo vệ bản quyền Widevine.',
    888,
    true,
    'published'
  ),
  (
    '50000000-0000-0000-0000-000000000002',
    '30000000-0000-0000-0000-000000000002',
    '40000000-0000-0000-0000-000000000002',
    1,
    'angel-one-tap-1',
    'Tập 1: Tín hiệu từ quỹ đạo',
    'Tập mở đầu với luồng phát thích ứng đa băng thông HLS.',
    60,
    true,
    'published'
  ),
  (
    '50000000-0000-0000-0000-000000000003',
    '30000000-0000-0000-0000-000000000003',
    NULL,
    1,
    'big-buck-bunny-dark-truths-full',
    'Big Buck Bunny: Dark Truths (Bản đầy đủ)',
    'Phim hoạt hình chuẩn HLS đa độ phân giải.',
    596,
    true,
    'published'
  )
ON CONFLICT (slug) DO NOTHING;

INSERT INTO movie.media_assets (
  id, episode_id, provider_type, provider_name, provider_asset_id,
  manifest_url, drm_protected, drm_license_url, drm_key_id,
  max_resolution, audio_language, status
)
VALUES
  (
    '60000000-0000-0000-0000-000000000001',
    '50000000-0000-0000-0000-000000000001',
    'widevine_cenc',
    'shaka-widevine-demo',
    'sintel-widevine',
    'https://storage.googleapis.com/shaka-demo-assets/sintel-widevine/dash.mpd',
    true,
    'https://cwip-shaka-proxy.appspot.com/no_auth',
    NULL,
    '1080p',
    'en',
    'ready'
  ),
  (
    '60000000-0000-0000-0000-000000000002',
    '50000000-0000-0000-0000-000000000002',
    'external_hls',
    'shaka-hls-demo',
    'angel-one-hls',
    'https://storage.googleapis.com/shaka-demo-assets/angel-one-hls/hls.m3u8',
    false,
    NULL,
    NULL,
    '1080p',
    'en',
    'ready'
  ),
  (
    '60000000-0000-0000-0000-000000000003',
    '50000000-0000-0000-0000-000000000003',
    'external_hls',
    'shaka-hls-demo',
    'bbb-dark-truths-hls',
    'https://storage.googleapis.com/shaka-demo-assets/bbb-dark-truths-hls/hls.m3u8',
    false,
    NULL,
    NULL,
    '1080p',
    'en',
    'ready'
  )
ON CONFLICT (id) DO NOTHING;

UPDATE movie.plans
SET description = 'Xem miễn phí 3 tập đầu mỗi phim (tối đa 720p), tập sau xem quảng cáo tích xu để mở khóa.'
WHERE code = 'free';

INSERT INTO movie.plans (
  id, code, name, description, price_vnd, billing_cycle_days,
  max_concurrent_streams, max_resolution, allow_offline_download,
  max_offline_downloads, google_play_product_id, is_active
)
VALUES (
  '20000000-0000-0000-0000-000000000004',
  'premium_yearly',
  'Premium Năm',
  'Toàn bộ quyền lợi Premium 4K Ultra HD, xem không giới hạn tập, không quảng cáo và tải ngoại tuyến tối đa 30 tập suốt 12 tháng.',
  799000,
  365,
  4,
  '2160p',
  true,
  30,
  'movie_premium_yearly',
  true
)
ON CONFLICT (code) DO NOTHING;

CREATE TABLE IF NOT EXISTS movie.coin_wallets (
  actor_key text PRIMARY KEY,
  user_id uuid NULL,
  device_fingerprint text NULL,
  balance integer NOT NULL DEFAULT 0 CHECK (balance >= 0),
  lifetime_earned integer NOT NULL DEFAULT 0 CHECK (lifetime_earned >= 0),
  lifetime_spent integer NOT NULL DEFAULT 0 CHECK (lifetime_spent >= 0),
  daily_checkin_date date NULL,
  streak_days integer NOT NULL DEFAULT 0 CHECK (streak_days >= 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS movie.coin_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_key text NOT NULL,
  user_id uuid NULL,
  tx_type text NOT NULL CHECK (
    tx_type IN (
      'daily_checkin',
      'watch_ad_reward',
      'unlock_episode',
      'redeem_reward',
      'admin_grant',
      'referral_bonus'
    )
  ),
  amount integer NOT NULL,
  balance_after integer NOT NULL CHECK (balance_after >= 0),
  ref_type text NULL,
  ref_id text NULL,
  description text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_coin_transactions_actor_created
  ON movie.coin_transactions (actor_key, created_at DESC);

CREATE TABLE IF NOT EXISTS movie.episode_unlocks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_key text NOT NULL,
  user_id uuid NULL,
  title_slug text NOT NULL,
  episode_id text NOT NULL,
  episode_number integer NULL,
  unlock_method text NOT NULL CHECK (unlock_method IN ('coins', 'ad_direct', 'vip', 'rental')),
  coins_spent integer NOT NULL DEFAULT 0 CHECK (coins_spent >= 0),
  unlocked_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NULL,
  UNIQUE (actor_key, episode_id)
);

CREATE INDEX IF NOT EXISTS idx_episode_unlocks_actor_slug
  ON movie.episode_unlocks (actor_key, title_slug);

CREATE TABLE IF NOT EXISTS movie.ad_reward_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_key text NOT NULL,
  user_id uuid NULL,
  campaign_id text NULL,
  episode_id text NULL,
  reward_coins integer NOT NULL DEFAULT 20 CHECK (reward_coins > 0),
  min_watch_seconds integer NOT NULL DEFAULT 10 CHECK (min_watch_seconds >= 1),
  status text NOT NULL DEFAULT 'issued' CHECK (status IN ('issued', 'completed', 'expired')),
  issued_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz NULL,
  expires_at timestamptz NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_ad_reward_tokens_actor_issued
  ON movie.ad_reward_tokens (actor_key, issued_at DESC);

CREATE TABLE IF NOT EXISTS movie.reward_items (
  code text PRIMARY KEY,
  name text NOT NULL,
  description text NOT NULL,
  reward_type text NOT NULL CHECK (reward_type IN ('vip_days', 'voucher_fixed')),
  cost_coins integer NOT NULL CHECK (cost_coins > 0),
  reward_value integer NOT NULL CHECK (reward_value > 0),
  is_active boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0
);

INSERT INTO movie.reward_items (code, name, description, reward_type, cost_coins, reward_value, is_active, sort_order)
VALUES
  ('vip_1_day', '1 ngày Premium', 'Mở khóa toàn bộ tập phim, 4K Ultra HD và không quảng cáo trong 24 giờ.', 'vip_days', 100, 1, true, 1),
  ('vip_3_days', '3 ngày Premium', 'Trải nghiệm gói Premium 4K trong 3 ngày liên tiếp.', 'vip_days', 250, 3, true, 2),
  ('vip_7_days', '7 ngày Premium', 'Trọn tuần xem phim 4K không giới hạn tập.', 'vip_days', 500, 7, true, 3),
  ('voucher_20k', 'Mã giảm giá 20.000đ', 'Voucher giảm trực tiếp 20.000đ khi nâng cấp gói hoặc thuê phim lẻ.', 'voucher_fixed', 180, 20000, true, 4)
ON CONFLICT (code) DO NOTHING;

CREATE TABLE IF NOT EXISTS movie.reward_redemptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_key text NOT NULL,
  user_id uuid NULL,
  reward_code text NOT NULL REFERENCES movie.reward_items(code),
  cost_coins integer NOT NULL,
  result_code text NULL,
  result_summary text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_reward_redemptions_actor_created
  ON movie.reward_redemptions (actor_key, created_at DESC);

DO $$
DECLARE
  tbl text;
BEGIN
  FOREACH tbl IN ARRAY ARRAY[
    'coin_wallets',
    'coin_transactions',
    'episode_unlocks',
    'ad_reward_tokens',
    'reward_items',
    'reward_redemptions'
  ]
  LOOP
    EXECUTE format('ALTER TABLE movie.%I ENABLE ROW LEVEL SECURITY', tbl);
    IF NOT EXISTS (
      SELECT 1
      FROM pg_policies
      WHERE schemaname = 'movie'
        AND tablename = tbl
        AND policyname = 'service_role_all'
    ) THEN
      EXECUTE format(
        'CREATE POLICY service_role_all ON movie.%I FOR ALL TO service_role USING (true) WITH CHECK (true)',
        tbl
      );
    END IF;
  END LOOP;
END $$;

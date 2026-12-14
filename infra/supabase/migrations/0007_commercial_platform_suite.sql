ALTER TABLE movie.episode_comments
  ADD COLUMN IF NOT EXISTS parent_id uuid NULL REFERENCES movie.episode_comments(id) ON DELETE CASCADE,
  ADD COLUMN IF NOT EXISTS is_spoiler boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS like_count integer NOT NULL DEFAULT 0;

CREATE INDEX IF NOT EXISTS idx_episode_comments_parent
  ON movie.episode_comments (parent_id)
  WHERE parent_id IS NOT NULL;

ALTER TABLE movie.episodes
  ADD COLUMN IF NOT EXISTS intro_start_seconds integer NULL,
  ADD COLUMN IF NOT EXISTS intro_end_seconds integer NULL,
  ADD COLUMN IF NOT EXISTS outro_start_seconds integer NULL;

CREATE TABLE IF NOT EXISTS movie.episode_comment_likes (
  comment_id uuid NOT NULL REFERENCES movie.episode_comments(id) ON DELETE CASCADE,
  actor_key text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (comment_id, actor_key)
);

CREATE TABLE IF NOT EXISTS movie.vouchers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL UNIQUE,
  discount_type text NOT NULL CHECK (discount_type IN ('percent', 'fixed')),
  discount_value integer NOT NULL CHECK (discount_value > 0),
  min_amount_vnd integer NOT NULL DEFAULT 0 CHECK (min_amount_vnd >= 0),
  max_discount_vnd integer NULL CHECK (max_discount_vnd IS NULL OR max_discount_vnd > 0),
  max_uses integer NULL CHECK (max_uses IS NULL OR max_uses > 0),
  used_count integer NOT NULL DEFAULT 0 CHECK (used_count >= 0),
  applicable_plan_codes text[] NOT NULL DEFAULT '{}',
  expires_at timestamptz NULL,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS movie.voucher_redemptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  voucher_id uuid NOT NULL REFERENCES movie.vouchers(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  order_code bigint NULL,
  discount_vnd integer NOT NULL DEFAULT 0 CHECK (discount_vnd >= 0),
  redeemed_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_voucher_redemptions_user
  ON movie.voucher_redemptions (user_id, redeemed_at DESC);

CREATE TABLE IF NOT EXISTS movie.title_rentals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  title_slug text NOT NULL,
  title_id uuid NULL,
  order_code bigint NULL UNIQUE,
  amount_vnd integer NOT NULL CHECK (amount_vnd >= 0),
  rental_hours integer NOT NULL DEFAULT 72 CHECK (rental_hours > 0),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'active', 'expired', 'canceled')),
  checkout_url text NULL,
  qr_code text NULL,
  expires_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_title_rentals_user_slug
  ON movie.title_rentals (user_id, title_slug, status);

CREATE TABLE IF NOT EXISTS movie.referral_codes (
  code text PRIMARY KEY,
  owner_user_id uuid NOT NULL UNIQUE,
  reward_days integer NOT NULL DEFAULT 7 CHECK (reward_days > 0),
  uses_count integer NOT NULL DEFAULT 0 CHECK (uses_count >= 0),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS movie.referral_redemptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL REFERENCES movie.referral_codes(code) ON DELETE CASCADE,
  referred_user_id uuid NOT NULL UNIQUE,
  rewarded_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS movie.content_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  report_type text NOT NULL CHECK (
    report_type IN (
      'broken_stream',
      'subtitle_issue',
      'comment_abuse',
      'review_abuse',
      'copyright_dmca',
      'support'
    )
  ),
  status text NOT NULL DEFAULT 'open' CHECK (
    status IN ('open', 'in_review', 'resolved', 'dismissed')
  ),
  title_slug text NULL,
  episode_id text NULL,
  target_id text NULL,
  reporter_user_id uuid NULL,
  reporter_email text NULL,
  device_fingerprint text NULL,
  reason text NOT NULL,
  details text NOT NULL DEFAULT '',
  resolution_note text NULL,
  resolved_by uuid NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_content_reports_status_created
  ON movie.content_reports (status, created_at DESC);

CREATE TABLE IF NOT EXISTS movie.admin_audit_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  admin_user_id uuid NOT NULL,
  action text NOT NULL,
  entity_type text NOT NULL,
  entity_id text NULL,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_admin_audit_logs_created
  ON movie.admin_audit_logs (created_at DESC);

CREATE TABLE IF NOT EXISTS movie.user_notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NULL,
  device_fingerprint text NULL,
  category text NOT NULL CHECK (
    category IN ('episode_update', 'billing', 'watch_party', 'system', 'support')
  ),
  title text NOT NULL,
  body text NOT NULL,
  action_url text NULL,
  is_read boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_user_notifications_target_created
  ON movie.user_notifications (user_id, device_fingerprint, created_at DESC);

CREATE TABLE IF NOT EXISTS movie.playback_telemetry_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  event_type text NOT NULL CHECK (
    event_type IN (
      'startup',
      'rebuffer',
      'error',
      'complete',
      'quality_switch',
      'paywall_view',
      'checkout_start'
    )
  ),
  title_slug text NULL,
  episode_id text NULL,
  source_id text NULL,
  provider text NULL,
  platform text NULL,
  duration_ms integer NULL,
  error_code text NULL,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_playback_telemetry_created
  ON movie.playback_telemetry_events (created_at DESC);

CREATE TABLE IF NOT EXISTS movie.ad_campaigns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  placement text NOT NULL CHECK (placement IN ('pre_roll', 'mid_roll')),
  media_url text NOT NULL,
  click_url text NULL,
  duration_seconds integer NOT NULL CHECK (duration_seconds > 0),
  skip_after_seconds integer NOT NULL DEFAULT 5 CHECK (skip_after_seconds >= 0),
  vast_tag_url text NULL,
  is_active boolean NOT NULL DEFAULT true,
  impressions_count integer NOT NULL DEFAULT 0 CHECK (impressions_count >= 0),
  completions_count integer NOT NULL DEFAULT 0 CHECK (completions_count >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS movie.ad_impressions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id uuid NOT NULL REFERENCES movie.ad_campaigns(id) ON DELETE CASCADE,
  event_type text NOT NULL CHECK (
    event_type IN ('impression', 'q25', 'q50', 'q75', 'complete', 'skip', 'click')
  ),
  episode_id text NULL,
  platform text NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_ad_impressions_campaign_created
  ON movie.ad_impressions (campaign_id, created_at DESC);

DO $$
DECLARE
  tbl text;
BEGIN
  FOREACH tbl IN ARRAY ARRAY[
    'episode_comment_likes',
    'vouchers',
    'voucher_redemptions',
    'title_rentals',
    'referral_codes',
    'referral_redemptions',
    'content_reports',
    'admin_audit_logs',
    'user_notifications',
    'playback_telemetry_events',
    'ad_campaigns',
    'ad_impressions'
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

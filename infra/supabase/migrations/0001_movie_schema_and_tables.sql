CREATE EXTENSION IF NOT EXISTS unaccent WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA extensions;

CREATE SCHEMA IF NOT EXISTS movie;

CREATE OR REPLACE FUNCTION movie.immutable_unaccent(input_text text)
RETURNS text
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
STRICT
SET search_path = extensions, public
AS $$
  SELECT lower(extensions.unaccent(input_text));
$$;

CREATE OR REPLACE FUNCTION movie.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = movie, pg_catalog
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

CREATE TABLE IF NOT EXISTS movie.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  display_name text,
  avatar_url text,
  role text NOT NULL DEFAULT 'viewer' CHECK (role IN ('viewer', 'admin')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS movie.user_devices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  device_fingerprint text NOT NULL,
  platform text NOT NULL CHECK (platform IN ('android', 'windows', 'macos', 'linux', 'web')),
  device_name text NOT NULL,
  last_active_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, device_fingerprint)
);

CREATE INDEX IF NOT EXISTS idx_movie_user_devices_user_active
  ON movie.user_devices (user_id, last_active_at DESC)
  WHERE revoked_at IS NULL;

CREATE TABLE IF NOT EXISTS movie.genres (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text NOT NULL UNIQUE,
  name text NOT NULL
);

CREATE TABLE IF NOT EXISTS movie.titles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text NOT NULL UNIQUE,
  type text NOT NULL CHECK (type IN ('movie', 'series')),
  title text NOT NULL,
  original_title text,
  synopsis text,
  release_year int CHECK (release_year IS NULL OR release_year BETWEEN 1888 AND 2100),
  country_code text,
  age_rating text,
  poster_url text,
  backdrop_url text,
  seo_meta jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'published' CHECK (status IN ('draft', 'published', 'archived')),
  external_source text,
  external_id text,
  search_text text GENERATED ALWAYS AS (
    movie.immutable_unaccent(coalesce(title, '') || ' ' || coalesce(original_title, ''))
  ) STORED,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_movie_titles_external_unique
  ON movie.titles (external_source, external_id)
  WHERE external_source IS NOT NULL AND external_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_movie_titles_status_year
  ON movie.titles (status, release_year DESC, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_movie_titles_search_trgm
  ON movie.titles USING gin (search_text extensions.gin_trgm_ops);

CREATE TABLE IF NOT EXISTS movie.title_genres (
  title_id uuid NOT NULL REFERENCES movie.titles(id) ON DELETE CASCADE,
  genre_id uuid NOT NULL REFERENCES movie.genres(id) ON DELETE CASCADE,
  PRIMARY KEY (title_id, genre_id)
);

CREATE INDEX IF NOT EXISTS idx_movie_title_genres_genre
  ON movie.title_genres (genre_id, title_id);

CREATE TABLE IF NOT EXISTS movie.people (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  avatar_url text,
  external_id text UNIQUE
);

CREATE TABLE IF NOT EXISTS movie.title_credits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title_id uuid NOT NULL REFERENCES movie.titles(id) ON DELETE CASCADE,
  person_id uuid NOT NULL REFERENCES movie.people(id) ON DELETE CASCADE,
  role text NOT NULL CHECK (role IN ('actor', 'director', 'writer')),
  character_name text,
  sort_order int NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_movie_title_credits_title
  ON movie.title_credits (title_id, sort_order);

CREATE TABLE IF NOT EXISTS movie.seasons (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title_id uuid NOT NULL REFERENCES movie.titles(id) ON DELETE CASCADE,
  season_number int NOT NULL CHECK (season_number >= 1),
  name text,
  synopsis text,
  UNIQUE (title_id, season_number)
);

CREATE TABLE IF NOT EXISTS movie.episodes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title_id uuid NOT NULL REFERENCES movie.titles(id) ON DELETE CASCADE,
  season_id uuid REFERENCES movie.seasons(id) ON DELETE SET NULL,
  episode_number int NOT NULL CHECK (episode_number >= 1),
  slug text NOT NULL UNIQUE,
  title text NOT NULL,
  synopsis text,
  duration_seconds int NOT NULL DEFAULT 0 CHECK (duration_seconds >= 0),
  still_url text,
  is_free_preview boolean NOT NULL DEFAULT false,
  status text NOT NULL DEFAULT 'published' CHECK (status IN ('draft', 'published', 'archived')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_movie_episodes_title_season_ep
  ON movie.episodes (title_id, coalesce(season_id, '00000000-0000-0000-0000-000000000000'::uuid), episode_number);

CREATE TABLE IF NOT EXISTS movie.media_assets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  episode_id uuid NOT NULL REFERENCES movie.episodes(id) ON DELETE CASCADE,
  provider_type text NOT NULL CHECK (provider_type IN ('external_hls', 'widevine_cenc')),
  provider_name text NOT NULL,
  provider_asset_id text,
  manifest_url text NOT NULL,
  drm_protected boolean NOT NULL DEFAULT false,
  drm_license_url text,
  drm_key_id text,
  max_resolution text NOT NULL DEFAULT '1080p' CHECK (max_resolution IN ('480p', '720p', '1080p', '2160p')),
  audio_language text NOT NULL DEFAULT 'vi',
  headers_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'ready' CHECK (status IN ('ready', 'processing', 'disabled')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_movie_media_assets_episode
  ON movie.media_assets (episode_id, status);

CREATE TABLE IF NOT EXISTS movie.subtitle_tracks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  episode_id uuid NOT NULL REFERENCES movie.episodes(id) ON DELETE CASCADE,
  language_code text NOT NULL,
  label text NOT NULL,
  format text NOT NULL DEFAULT 'vtt' CHECK (format IN ('vtt', 'srt', 'ass')),
  url text NOT NULL,
  is_default boolean NOT NULL DEFAULT false
);

CREATE INDEX IF NOT EXISTS idx_movie_subtitle_tracks_episode
  ON movie.subtitle_tracks (episode_id);

CREATE TABLE IF NOT EXISTS movie.plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL UNIQUE,
  name text NOT NULL,
  description text,
  price_vnd int NOT NULL CHECK (price_vnd >= 0),
  billing_cycle_days int NOT NULL CHECK (billing_cycle_days >= 0),
  max_concurrent_streams int NOT NULL CHECK (max_concurrent_streams >= 1),
  max_resolution text NOT NULL CHECK (max_resolution IN ('480p', '720p', '1080p', '2160p')),
  allow_offline_download boolean NOT NULL DEFAULT false,
  max_offline_downloads int NOT NULL DEFAULT 0 CHECK (max_offline_downloads >= 0),
  google_play_product_id text,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS movie.user_subscriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  plan_id uuid NOT NULL REFERENCES movie.plans(id),
  provider text NOT NULL CHECK (provider IN ('payos', 'google_play', 'system')),
  provider_subscription_id text,
  status text NOT NULL CHECK (status IN ('pending', 'active', 'grace_period', 'canceled', 'expired')),
  current_period_start timestamptz NOT NULL,
  current_period_end timestamptz NOT NULL,
  canceled_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_movie_user_subscriptions_active
  ON movie.user_subscriptions (user_id, current_period_end DESC)
  WHERE status IN ('active', 'grace_period');

CREATE TABLE IF NOT EXISTS movie.payment_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  plan_id uuid NOT NULL REFERENCES movie.plans(id),
  subscription_id uuid REFERENCES movie.user_subscriptions(id) ON DELETE SET NULL,
  provider text NOT NULL CHECK (provider IN ('payos', 'google_play', 'system')),
  order_code bigint UNIQUE,
  provider_tx_id text,
  idempotency_key text NOT NULL UNIQUE,
  amount_vnd int NOT NULL CHECK (amount_vnd >= 0),
  currency text NOT NULL DEFAULT 'VND',
  status text NOT NULL CHECK (status IN ('pending', 'paid', 'failed', 'canceled', 'refunded')),
  checkout_url text,
  qr_code text,
  raw_webhook jsonb,
  paid_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_movie_payment_transactions_user
  ON movie.payment_transactions (user_id, created_at DESC);

CREATE TABLE IF NOT EXISTS movie.watch_progress (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  episode_id uuid NOT NULL REFERENCES movie.episodes(id) ON DELETE CASCADE,
  title_id uuid NOT NULL REFERENCES movie.titles(id) ON DELETE CASCADE,
  position_seconds int NOT NULL DEFAULT 0 CHECK (position_seconds >= 0),
  duration_seconds int NOT NULL DEFAULT 0 CHECK (duration_seconds >= 0),
  completed boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, episode_id)
);

CREATE INDEX IF NOT EXISTS idx_movie_watch_progress_recent
  ON movie.watch_progress (user_id, updated_at DESC);

CREATE TABLE IF NOT EXISTS movie.watchlist (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  title_id uuid NOT NULL REFERENCES movie.titles(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, title_id)
);

CREATE TABLE IF NOT EXISTS movie.offline_downloads (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  device_id uuid NOT NULL REFERENCES movie.user_devices(id) ON DELETE CASCADE,
  episode_id uuid NOT NULL REFERENCES movie.episodes(id) ON DELETE CASCADE,
  drm_mode text NOT NULL CHECK (drm_mode IN ('widevine_offline', 'desktop_aes256')),
  license_expires_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'revoked', 'expired')),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, device_id, episode_id)
);

CREATE INDEX IF NOT EXISTS idx_movie_offline_downloads_user
  ON movie.offline_downloads (user_id, status);

CREATE TABLE IF NOT EXISTS movie.playback_leases (
  session_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  device_id uuid NOT NULL REFERENCES movie.user_devices(id) ON DELETE CASCADE,
  episode_id uuid NOT NULL REFERENCES movie.episodes(id) ON DELETE CASCADE,
  expires_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_movie_playback_leases_user_exp
  ON movie.playback_leases (user_id, expires_at);

CREATE OR REPLACE TRIGGER trg_movie_profiles_updated_at
  BEFORE UPDATE ON movie.profiles
  FOR EACH ROW EXECUTE FUNCTION movie.set_updated_at();

CREATE OR REPLACE TRIGGER trg_movie_titles_updated_at
  BEFORE UPDATE ON movie.titles
  FOR EACH ROW EXECUTE FUNCTION movie.set_updated_at();

CREATE OR REPLACE TRIGGER trg_movie_episodes_updated_at
  BEFORE UPDATE ON movie.episodes
  FOR EACH ROW EXECUTE FUNCTION movie.set_updated_at();

CREATE OR REPLACE TRIGGER trg_movie_media_assets_updated_at
  BEFORE UPDATE ON movie.media_assets
  FOR EACH ROW EXECUTE FUNCTION movie.set_updated_at();

CREATE OR REPLACE TRIGGER trg_movie_plans_updated_at
  BEFORE UPDATE ON movie.plans
  FOR EACH ROW EXECUTE FUNCTION movie.set_updated_at();

CREATE OR REPLACE TRIGGER trg_movie_user_subscriptions_updated_at
  BEFORE UPDATE ON movie.user_subscriptions
  FOR EACH ROW EXECUTE FUNCTION movie.set_updated_at();

CREATE OR REPLACE TRIGGER trg_movie_payment_transactions_updated_at
  BEFORE UPDATE ON movie.payment_transactions
  FOR EACH ROW EXECUTE FUNCTION movie.set_updated_at();

CREATE OR REPLACE FUNCTION movie.search_titles(
  p_query text DEFAULT '',
  p_type text DEFAULT NULL,
  p_genre_slug text DEFAULT NULL,
  p_year int DEFAULT NULL,
  p_limit int DEFAULT 20,
  p_offset int DEFAULT 0
)
RETURNS TABLE (
  id uuid,
  slug text,
  type text,
  title text,
  original_title text,
  synopsis text,
  release_year int,
  country_code text,
  age_rating text,
  poster_url text,
  backdrop_url text,
  rank_score real
)
LANGUAGE sql
STABLE
SET search_path = movie, extensions, pg_catalog
AS $$
  WITH normalized AS (
    SELECT trim(movie.immutable_unaccent(coalesce(p_query, ''))) AS q
  )
  SELECT
    t.id,
    t.slug,
    t.type,
    t.title,
    t.original_title,
    t.synopsis,
    t.release_year,
    t.country_code,
    t.age_rating,
    t.poster_url,
    t.backdrop_url,
    CASE
      WHEN n.q = '' THEN 1.0::real
      ELSE extensions.similarity(t.search_text, n.q)
    END AS rank_score
  FROM movie.titles t
  CROSS JOIN normalized n
  WHERE t.status = 'published'
    AND (p_type IS NULL OR t.type = p_type)
    AND (p_year IS NULL OR t.release_year = p_year)
    AND (
      p_genre_slug IS NULL
      OR EXISTS (
        SELECT 1
        FROM movie.title_genres tg
        JOIN movie.genres g ON g.id = tg.genre_id
        WHERE tg.title_id = t.id AND g.slug = p_genre_slug
      )
    )
    AND (
      n.q = ''
      OR t.search_text ILIKE '%' || n.q || '%'
      OR extensions.similarity(t.search_text, n.q) > 0.15
    )
  ORDER BY rank_score DESC, t.release_year DESC NULLS LAST, t.created_at DESC
  LIMIT greatest(1, least(p_limit, 100))
  OFFSET greatest(0, p_offset);
$$;

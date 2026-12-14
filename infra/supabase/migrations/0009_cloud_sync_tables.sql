CREATE TABLE IF NOT EXISTS movie.viewer_profiles (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  profile_id text NOT NULL,
  name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 32),
  avatar_color_hex bigint NOT NULL DEFAULT 4293571336,
  is_kids boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, profile_id)
);

CREATE TABLE IF NOT EXISTS movie.user_app_settings (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  settings_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  active_profile_id text NOT NULL DEFAULT 'default',
  kids_pin_hash text,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS movie.user_search_history (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  profile_id text NOT NULL DEFAULT 'default',
  query text NOT NULL CHECK (char_length(query) BETWEEN 1 AND 200),
  searched_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, profile_id, query)
);

CREATE TABLE IF NOT EXISTS movie.live_watch_progress (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  profile_id text NOT NULL DEFAULT 'default',
  episode_id text NOT NULL,
  title_id text NOT NULL,
  title_slug text NOT NULL,
  episode_slug text NOT NULL DEFAULT '',
  title_name text NOT NULL DEFAULT '',
  episode_title text NOT NULL DEFAULT '',
  poster_url text,
  position_seconds integer NOT NULL DEFAULT 0 CHECK (position_seconds >= 0),
  duration_seconds integer NOT NULL DEFAULT 0 CHECK (duration_seconds >= 0),
  completed boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, profile_id, episode_id)
);

CREATE TABLE IF NOT EXISTS movie.live_watchlist (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  profile_id text NOT NULL DEFAULT 'default',
  title_id text NOT NULL,
  title_slug text NOT NULL,
  title_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  saved_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, profile_id, title_id)
);

NOTIFY pgrst, 'reload schema';

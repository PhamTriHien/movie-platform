CREATE TABLE IF NOT EXISTS movie.sync_tombstones (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  entity_type text NOT NULL,
  profile_id text NOT NULL DEFAULT 'default',
  entity_id text NOT NULL,
  deleted_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, entity_type, profile_id, entity_id)
);

CREATE INDEX IF NOT EXISTS idx_sync_tombstones_user_deleted
  ON movie.sync_tombstones (user_id, deleted_at DESC);

ALTER TABLE movie.sync_tombstones ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie' AND tablename = 'sync_tombstones' AND policyname = 'service_role_all'
  ) THEN
    CREATE POLICY service_role_all ON movie.sync_tombstones FOR ALL TO service_role
      USING (true) WITH CHECK (true);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie' AND tablename = 'sync_tombstones' AND policyname = 'owner_all_sync_tombstones'
  ) THEN
    CREATE POLICY owner_all_sync_tombstones ON movie.sync_tombstones FOR ALL TO authenticated
      USING ((SELECT auth.uid()) = user_id) WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
END $$;

GRANT SELECT, INSERT, UPDATE, DELETE ON movie.sync_tombstones TO authenticated;

CREATE OR REPLACE FUNCTION movie.rpc_upsert_watch_progress(
  p_profile_id text DEFAULT 'default',
  p_episode_id text DEFAULT '',
  p_title_id text DEFAULT '',
  p_title_slug text DEFAULT '',
  p_episode_slug text DEFAULT '',
  p_title_name text DEFAULT '',
  p_episode_title text DEFAULT '',
  p_poster_url text DEFAULT NULL,
  p_position_seconds integer DEFAULT 0,
  p_duration_seconds integer DEFAULT 0,
  p_completed boolean DEFAULT NULL,
  p_updated_at timestamptz DEFAULT now()
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_profile_id text := COALESCE(NULLIF(trim(COALESCE(p_profile_id, '')), ''), 'default');
  v_episode_id text := NULLIF(trim(COALESCE(p_episode_id, '')), '');
  v_title_slug text := COALESCE(NULLIF(trim(COALESCE(p_title_slug, '')), ''), v_episode_id);
  v_title_id text := COALESCE(NULLIF(trim(COALESCE(p_title_id, '')), ''), v_title_slug);
  v_episode_slug text := trim(COALESCE(p_episode_slug, ''));
  v_title_name text := trim(COALESCE(p_title_name, ''));
  v_episode_title text := trim(COALESCE(p_episode_title, ''));
  v_poster_url text := NULLIF(trim(COALESCE(p_poster_url, '')), '');
  v_pos integer := GREATEST(0, COALESCE(p_position_seconds, 0));
  v_dur integer := GREATEST(0, COALESCE(p_duration_seconds, 0));
  v_completed boolean := COALESCE(
    p_completed,
    v_dur > 0 AND v_pos >= ROUND(v_dur * 0.95)::integer
  );
  v_updated_at timestamptz := COALESCE(p_updated_at, now());
  v_row movie.live_watch_progress%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTH_REQUIRED';
  END IF;
  IF v_episode_id IS NULL THEN
    RAISE EXCEPTION 'EPISODE_ID_REQUIRED';
  END IF;

  INSERT INTO movie.live_watch_progress (
    user_id, profile_id, episode_id, title_id, title_slug, episode_slug,
    title_name, episode_title, poster_url, position_seconds, duration_seconds, completed, updated_at
  )
  VALUES (
    v_uid, v_profile_id, v_episode_id, v_title_id, v_title_slug, v_episode_slug,
    v_title_name, v_episode_title, v_poster_url, v_pos, v_dur, v_completed, v_updated_at
  )
  ON CONFLICT (user_id, profile_id, episode_id)
  DO UPDATE SET
    title_id = COALESCE(NULLIF(trim(COALESCE(p_title_id, '')), ''), movie.live_watch_progress.title_id, EXCLUDED.title_id),
    title_slug = COALESCE(NULLIF(trim(COALESCE(p_title_slug, '')), ''), movie.live_watch_progress.title_slug, EXCLUDED.title_slug),
    episode_slug = COALESCE(NULLIF(EXCLUDED.episode_slug, ''), movie.live_watch_progress.episode_slug),
    title_name = COALESCE(NULLIF(EXCLUDED.title_name, ''), movie.live_watch_progress.title_name),
    episode_title = COALESCE(NULLIF(EXCLUDED.episode_title, ''), movie.live_watch_progress.episode_title),
    poster_url = COALESCE(NULLIF(EXCLUDED.poster_url, ''), movie.live_watch_progress.poster_url),
    position_seconds = EXCLUDED.position_seconds,
    duration_seconds = GREATEST(movie.live_watch_progress.duration_seconds, EXCLUDED.duration_seconds),
    completed = CASE
      WHEN p_completed IS NOT NULL THEN p_completed
      ELSE GREATEST(movie.live_watch_progress.duration_seconds, EXCLUDED.duration_seconds) > 0
        AND EXCLUDED.position_seconds >= ROUND(
          GREATEST(movie.live_watch_progress.duration_seconds, EXCLUDED.duration_seconds) * 0.95
        )::integer
    END,
    updated_at = EXCLUDED.updated_at
  WHERE movie.live_watch_progress.updated_at <= EXCLUDED.updated_at
  RETURNING * INTO v_row;

  IF NOT FOUND THEN
    SELECT * INTO v_row
    FROM movie.live_watch_progress
    WHERE user_id = v_uid AND profile_id = v_profile_id AND episode_id = v_episode_id
    LIMIT 1;
  END IF;

  RETURN to_jsonb(v_row);
END;
$$;

DROP FUNCTION IF EXISTS movie.rpc_coin_has_unlocked(text, text);

CREATE OR REPLACE FUNCTION movie.rpc_coin_has_unlocked(
  p_episode_id text,
  p_device_fp text DEFAULT NULL,
  p_title_slug text DEFAULT NULL,
  p_episode_number integer DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_actor record;
  v_clean_ep text := trim(COALESCE(p_episode_id, ''));
  v_canon_slug text := regexp_replace(lower(trim(COALESCE(p_title_slug, ''))), '^(nc|vs|op):', '');
BEGIN
  SELECT * INTO v_actor FROM movie._resolve_coin_actor(p_device_fp);
  RETURN EXISTS (
    SELECT 1 FROM movie.episode_unlocks
    WHERE actor_key = v_actor.actor_key
      AND (expires_at IS NULL OR expires_at > now())
      AND (
        (v_clean_ep <> '' AND episode_id = v_clean_ep)
        OR (
          v_canon_slug <> ''
          AND p_episode_number IS NOT NULL
          AND regexp_replace(lower(title_slug), '^(nc|vs|op):', '') = v_canon_slug
          AND episode_number = p_episode_number
        )
      )
  );
EXCEPTION WHEN OTHERS THEN
  RETURN false;
END;
$$;

CREATE OR REPLACE FUNCTION movie.rpc_coin_list_unlocks(
  p_title_slug text,
  p_device_fp text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_actor record;
  v_clean_slug text := trim(COALESCE(p_title_slug, ''));
  v_canon_slug text := regexp_replace(lower(v_clean_slug), '^(nc|vs|op):', '');
  v_ids jsonb := '[]'::jsonb;
  v_numbers jsonb := '[]'::jsonb;
BEGIN
  BEGIN
    SELECT * INTO v_actor FROM movie._resolve_coin_actor(p_device_fp);
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object(
      'titleSlug', v_clean_slug,
      'freeEpisodeLimit', 3,
      'unlockCostCoins', 20,
      'unlockedEpisodeIds', '[]'::jsonb,
      'unlockedEpisodeNumbers', '[]'::jsonb
    );
  END;

  SELECT
    COALESCE(jsonb_agg(DISTINCT episode_id), '[]'::jsonb),
    COALESCE(
      jsonb_agg(DISTINCT episode_number ORDER BY episode_number) FILTER (WHERE episode_number IS NOT NULL),
      '[]'::jsonb
    )
  INTO v_ids, v_numbers
  FROM movie.episode_unlocks
  WHERE actor_key = v_actor.actor_key
    AND (expires_at IS NULL OR expires_at > now())
    AND (
      title_slug = v_clean_slug
      OR (v_canon_slug <> '' AND regexp_replace(lower(title_slug), '^(nc|vs|op):', '') = v_canon_slug)
    );

  RETURN jsonb_build_object(
    'titleSlug', v_clean_slug,
    'freeEpisodeLimit', 3,
    'unlockCostCoins', 20,
    'unlockedEpisodeIds', v_ids,
    'unlockedEpisodeNumbers', v_numbers
  );
END;
$$;

GRANT EXECUTE ON FUNCTION
  movie.rpc_upsert_watch_progress(text, text, text, text, text, text, text, text, integer, integer, boolean, timestamptz)
TO authenticated;

GRANT EXECUTE ON FUNCTION
  movie.rpc_coin_has_unlocked(text, text, text, integer),
  movie.rpc_coin_list_unlocks(text, text)
TO anon, authenticated;

NOTIFY pgrst, 'reload config';
NOTIFY pgrst, 'reload schema';

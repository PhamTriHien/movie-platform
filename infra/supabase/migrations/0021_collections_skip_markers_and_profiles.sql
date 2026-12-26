CREATE TABLE IF NOT EXISTS movie.user_collections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  profile_id text NOT NULL DEFAULT 'default',
  name text NOT NULL CHECK (char_length(trim(name)) BETWEEN 1 AND 80),
  title_slugs jsonb NOT NULL DEFAULT '[]'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz NULL
);

CREATE INDEX IF NOT EXISTS idx_user_collections_user_profile
  ON movie.user_collections (user_id, profile_id, updated_at DESC)
  WHERE deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS movie.episode_skip_markers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title_slug text NOT NULL,
  episode_number integer NOT NULL CHECK (episode_number >= 0),
  intro_start_seconds integer NULL CHECK (intro_start_seconds IS NULL OR intro_start_seconds >= 0),
  intro_end_seconds integer NULL CHECK (intro_end_seconds IS NULL OR intro_end_seconds >= 0),
  outro_start_seconds integer NULL CHECK (outro_start_seconds IS NULL OR outro_start_seconds >= 0),
  submissions jsonb NOT NULL DEFAULT '[]'::jsonb,
  is_admin_override boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_episode_skip_markers_title_ep
  ON movie.episode_skip_markers (title_slug, episode_number);

ALTER TABLE movie.viewer_profiles
  ADD COLUMN IF NOT EXISTS pin_hash text;

ALTER TABLE movie.viewer_profiles
  ADD COLUMN IF NOT EXISTS max_maturity text NOT NULL DEFAULT 'adult';

ALTER TABLE movie.title_reminders
  ADD COLUMN IF NOT EXISTS last_known_episode text;

ALTER TABLE movie.user_collections ENABLE ROW LEVEL SECURITY;
ALTER TABLE movie.episode_skip_markers ENABLE ROW LEVEL SECURITY;

GRANT USAGE ON SCHEMA movie TO anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON movie.user_collections TO authenticated;
GRANT SELECT ON movie.episode_skip_markers TO anon, authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'user_collections'
      AND policyname = 'service_role_all'
  ) THEN
    CREATE POLICY service_role_all
      ON movie.user_collections
      FOR ALL
      TO service_role
      USING (true)
      WITH CHECK (true);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'user_collections'
      AND policyname = 'owner_all_user_collections'
  ) THEN
    CREATE POLICY owner_all_user_collections
      ON movie.user_collections
      FOR ALL
      TO authenticated
      USING ((SELECT auth.uid()) = user_id)
      WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'episode_skip_markers'
      AND policyname = 'service_role_all'
  ) THEN
    CREATE POLICY service_role_all
      ON movie.episode_skip_markers
      FOR ALL
      TO service_role
      USING (true)
      WITH CHECK (true);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'episode_skip_markers'
      AND policyname = 'public_read_episode_skip_markers'
  ) THEN
    CREATE POLICY public_read_episode_skip_markers
      ON movie.episode_skip_markers
      FOR SELECT
      TO anon, authenticated
      USING (true);
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

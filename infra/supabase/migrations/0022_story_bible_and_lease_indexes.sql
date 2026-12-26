CREATE TABLE IF NOT EXISTS movie.story_bible_glossaries (
  title_slug text PRIMARY KEY CHECK (char_length(trim(title_slug)) BETWEEN 1 AND 200),
  entries jsonb NOT NULL DEFAULT '[]'::jsonb,
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_movie_story_bible_glossaries_updated_at
  ON movie.story_bible_glossaries (updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_movie_playback_leases_expires_at
  ON movie.playback_leases (expires_at);

CREATE INDEX IF NOT EXISTS idx_movie_playback_leases_user_device
  ON movie.playback_leases (user_id, device_id);

ALTER TABLE movie.story_bible_glossaries ENABLE ROW LEVEL SECURITY;

GRANT USAGE ON SCHEMA movie TO anon, authenticated;
GRANT SELECT ON movie.story_bible_glossaries TO anon, authenticated;
GRANT INSERT, UPDATE ON movie.story_bible_glossaries TO authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'story_bible_glossaries'
      AND policyname = 'service_role_all'
  ) THEN
    CREATE POLICY service_role_all
      ON movie.story_bible_glossaries
      FOR ALL
      TO service_role
      USING (true)
      WITH CHECK (true);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'story_bible_glossaries'
      AND policyname = 'public_read_story_bible_glossaries'
  ) THEN
    CREATE POLICY public_read_story_bible_glossaries
      ON movie.story_bible_glossaries
      FOR SELECT
      TO anon, authenticated
      USING (true);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'story_bible_glossaries'
      AND policyname = 'authenticated_insert_story_bible_glossaries'
  ) THEN
    CREATE POLICY authenticated_insert_story_bible_glossaries
      ON movie.story_bible_glossaries
      FOR INSERT
      TO authenticated
      WITH CHECK (updated_by IS NULL OR (SELECT auth.uid()) = updated_by);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'story_bible_glossaries'
      AND policyname = 'authenticated_update_story_bible_glossaries'
  ) THEN
    CREATE POLICY authenticated_update_story_bible_glossaries
      ON movie.story_bible_glossaries
      FOR UPDATE
      TO authenticated
      USING (true)
      WITH CHECK (updated_by IS NULL OR (SELECT auth.uid()) = updated_by);
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

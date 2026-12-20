CREATE TABLE IF NOT EXISTS movie.short_likes (
  short_id text NOT NULL,
  actor_key text NOT NULL,
  user_id uuid NULL,
  device_fingerprint text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (short_id, actor_key)
);

CREATE INDEX IF NOT EXISTS idx_short_likes_short_id
  ON movie.short_likes (short_id);

ALTER TABLE movie.short_likes ENABLE ROW LEVEL SECURITY;

GRANT USAGE ON SCHEMA movie TO anon, authenticated;
GRANT SELECT ON movie.short_likes TO anon, authenticated;
GRANT INSERT, DELETE ON movie.short_likes TO authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'short_likes'
      AND policyname = 'service_role_all'
  ) THEN
    CREATE POLICY service_role_all
      ON movie.short_likes
      FOR ALL
      TO service_role
      USING (true)
      WITH CHECK (true);
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'short_likes'
      AND policyname = 'public_read_short_likes'
  ) THEN
    CREATE POLICY public_read_short_likes
      ON movie.short_likes
      FOR SELECT
      TO anon, authenticated
      USING (true);
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'short_likes'
      AND policyname = 'owner_insert_short_likes'
  ) THEN
    CREATE POLICY owner_insert_short_likes
      ON movie.short_likes
      FOR INSERT
      TO authenticated
      WITH CHECK (
        (SELECT auth.uid()) = user_id
        AND actor_key = ('u:' || (SELECT auth.uid())::text)
      );
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'short_likes'
      AND policyname = 'owner_delete_short_likes'
  ) THEN
    CREATE POLICY owner_delete_short_likes
      ON movie.short_likes
      FOR DELETE
      TO authenticated
      USING (
        (SELECT auth.uid()) = user_id
        AND actor_key = ('u:' || (SELECT auth.uid())::text)
      );
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS movie.episode_comments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title_slug text NOT NULL,
  title_id uuid NULL,
  episode_id text NOT NULL,
  episode_number integer NULL,
  episode_title text NULL,
  user_id uuid NULL,
  device_fingerprint text NULL,
  author_name text NOT NULL DEFAULT 'Khán giả',
  rating smallint NULL CHECK (rating IS NULL OR (rating >= 1 AND rating <= 5)),
  comment text NOT NULL CHECK (char_length(trim(comment)) BETWEEN 1 AND 1000),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_episode_comments_slug_episode_created
  ON movie.episode_comments (title_slug, episode_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_episode_comments_slug_created
  ON movie.episode_comments (title_slug, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_episode_comments_user
  ON movie.episode_comments (user_id)
  WHERE user_id IS NOT NULL;

ALTER TABLE movie.episode_comments ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'episode_comments'
      AND policyname = 'service_role_all'
  ) THEN
    EXECUTE 'CREATE POLICY service_role_all ON movie.episode_comments FOR ALL TO service_role USING (true) WITH CHECK (true)';
  END IF;
END $$;

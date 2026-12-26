ALTER TABLE movie.episode_skip_markers
  ADD COLUMN IF NOT EXISTS recap_start_seconds integer CHECK (recap_start_seconds IS NULL OR recap_start_seconds >= 0),
  ADD COLUMN IF NOT EXISTS recap_end_seconds integer CHECK (recap_end_seconds IS NULL OR recap_end_seconds >= 0),
  ADD COLUMN IF NOT EXISTS vote_count integer NOT NULL DEFAULT 1 CHECK (vote_count >= 0),
  ADD COLUMN IF NOT EXISTS confidence_score numeric(4,3) NOT NULL DEFAULT 0.5 CHECK (confidence_score >= 0 AND confidence_score <= 1);

CREATE INDEX IF NOT EXISTS idx_movie_title_rentals_status_expires
  ON movie.title_rentals (status, expires_at);

CREATE INDEX IF NOT EXISTS idx_movie_ad_reward_tokens_status_expires
  ON movie.ad_reward_tokens (status, expires_at);

CREATE TABLE IF NOT EXISTS movie.push_subscriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  endpoint text NOT NULL CHECK (char_length(trim(endpoint)) BETWEEN 10 AND 1000),
  p256dh text NOT NULL CHECK (char_length(trim(p256dh)) BETWEEN 16 AND 256),
  auth text NOT NULL CHECK (char_length(trim(auth)) BETWEEN 8 AND 128),
  device_label text NULL,
  user_agent text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, endpoint)
);

CREATE INDEX IF NOT EXISTS idx_movie_push_subscriptions_user_updated
  ON movie.push_subscriptions (user_id, updated_at DESC);

ALTER TABLE movie.push_subscriptions ENABLE ROW LEVEL SECURITY;

GRANT USAGE ON SCHEMA movie TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON movie.push_subscriptions TO authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'push_subscriptions'
      AND policyname = 'service_role_all'
  ) THEN
    CREATE POLICY service_role_all
      ON movie.push_subscriptions
      FOR ALL
      TO service_role
      USING (true)
      WITH CHECK (true);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'push_subscriptions'
      AND policyname = 'owner_all_push_subscriptions'
  ) THEN
    CREATE POLICY owner_all_push_subscriptions
      ON movie.push_subscriptions
      FOR ALL
      TO authenticated
      USING ((SELECT auth.uid()) = user_id)
      WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

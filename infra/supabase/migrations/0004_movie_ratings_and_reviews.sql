CREATE TABLE IF NOT EXISTS movie.title_reviews (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title_slug text NOT NULL,
  title_id uuid NULL REFERENCES movie.titles(id) ON DELETE SET NULL,
  user_id uuid NULL,
  device_fingerprint text NULL,
  author_name text NOT NULL,
  rating smallint NOT NULL CHECK (rating BETWEEN 1 AND 5),
  comment text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_title_reviews_slug_created
  ON movie.title_reviews (title_slug, created_at DESC);

CREATE UNIQUE INDEX IF NOT EXISTS uq_title_reviews_slug_user
  ON movie.title_reviews (title_slug, user_id)
  WHERE user_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS uq_title_reviews_slug_device
  ON movie.title_reviews (title_slug, device_fingerprint)
  WHERE user_id IS NULL AND device_fingerprint IS NOT NULL;

CREATE TABLE IF NOT EXISTS movie.external_ratings (
  imdb_id text PRIMARY KEY,
  tmdb_id text NULL,
  imdb_rating numeric(3,1) NULL,
  imdb_votes integer NULL,
  movielens_rating numeric(3,2) NULL,
  movielens_votes integer NULL,
  movielens_histogram jsonb NOT NULL DEFAULT '{}'::jsonb,
  movielens_tags text[] NOT NULL DEFAULT '{}'::text[],
  updated_at timestamptz NOT NULL DEFAULT now()
);

DO $$
DECLARE
  tbl text;
  tables text[] := ARRAY[
    'title_reviews',
    'external_ratings'
  ];
BEGIN
  FOREACH tbl IN ARRAY tables LOOP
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
END
$$;

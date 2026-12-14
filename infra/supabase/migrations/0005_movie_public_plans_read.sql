GRANT USAGE ON SCHEMA movie TO anon, authenticated;
GRANT SELECT ON movie.plans TO anon, authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'plans'
      AND policyname = 'public_read_active_plans'
  ) THEN
    CREATE POLICY public_read_active_plans
      ON movie.plans
      FOR SELECT
      TO anon, authenticated
      USING (is_active = true);
  END IF;
END
$$;

GRANT USAGE ON SCHEMA movie TO service_role;

GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA movie TO service_role;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA movie TO service_role;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA movie TO service_role;

ALTER DEFAULT PRIVILEGES IN SCHEMA movie
  GRANT ALL PRIVILEGES ON TABLES TO service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA movie
  GRANT ALL PRIVILEGES ON SEQUENCES TO service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA movie
  GRANT EXECUTE ON FUNCTIONS TO service_role;

DO $$
DECLARE
  tbl text;
  tables text[] := ARRAY[
    'profiles',
    'user_devices',
    'genres',
    'titles',
    'title_genres',
    'people',
    'title_credits',
    'seasons',
    'episodes',
    'media_assets',
    'subtitle_tracks',
    'plans',
    'user_subscriptions',
    'payment_transactions',
    'watch_progress',
    'watchlist',
    'offline_downloads',
    'playback_leases'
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

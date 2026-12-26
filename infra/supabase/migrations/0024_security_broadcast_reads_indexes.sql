-- 1. Fix broadcast_read_notifications RLS policy so guest notifications never leak to authenticated users.
DROP POLICY IF EXISTS broadcast_read_notifications ON movie.user_notifications;
CREATE POLICY broadcast_read_notifications
  ON movie.user_notifications
  FOR SELECT
  TO authenticated
  USING (user_id IS NULL AND device_fingerprint IS NULL);

-- 2. Per-user broadcast read receipts table + RLS.
CREATE TABLE IF NOT EXISTS movie.notification_broadcast_reads (
  notification_id uuid NOT NULL REFERENCES movie.user_notifications(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  read_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (notification_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_notification_broadcast_reads_user
  ON movie.notification_broadcast_reads (user_id, read_at DESC);

ALTER TABLE movie.notification_broadcast_reads ENABLE ROW LEVEL SECURITY;

GRANT SELECT, INSERT, DELETE ON movie.notification_broadcast_reads TO authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'notification_broadcast_reads'
      AND policyname = 'service_role_all'
  ) THEN
    CREATE POLICY service_role_all
      ON movie.notification_broadcast_reads
      FOR ALL
      TO service_role
      USING (true)
      WITH CHECK (true);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'notification_broadcast_reads'
      AND policyname = 'owner_all_notification_broadcast_reads'
  ) THEN
    CREATE POLICY owner_all_notification_broadcast_reads
      ON movie.notification_broadcast_reads
      FOR ALL
      TO authenticated
      USING ((SELECT auth.uid()) = user_id)
      WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
END $$;

-- Allow authenticated users in Supabase REST mode to cancel only their own active/grace_period subscriptions.
GRANT UPDATE (status, canceled_at, updated_at) ON movie.user_subscriptions TO authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie'
      AND tablename = 'user_subscriptions'
      AND policyname = 'owner_cancel_user_subscriptions'
  ) THEN
    CREATE POLICY owner_cancel_user_subscriptions
      ON movie.user_subscriptions
      FOR UPDATE
      TO authenticated
      USING ((SELECT auth.uid()) = user_id AND status IN ('active', 'grace_period'))
      WITH CHECK ((SELECT auth.uid()) = user_id AND status = 'canceled');
  END IF;
END $$;

-- 3. Widen movie.user_devices platform CHECK constraint.
DO $$
DECLARE
  con_name text;
BEGIN
  FOR con_name IN
    SELECT c.conname
    FROM pg_constraint c
    JOIN pg_class t ON t.oid = c.conrelid
    JOIN pg_namespace n ON n.oid = t.relnamespace
    WHERE n.nspname = 'movie'
      AND t.relname = 'user_devices'
      AND c.contype = 'c'
      AND pg_get_constraintdef(c.oid) ILIKE '%platform%'
  LOOP
    EXECUTE format('ALTER TABLE movie.user_devices DROP CONSTRAINT %I', con_name);
  END LOOP;

  ALTER TABLE movie.user_devices
    ADD CONSTRAINT user_devices_platform_check
    CHECK (platform IN ('android', 'ios', 'windows', 'macos', 'linux', 'web', 'desktop', 'tv', 'android_tv'));
END $$;

-- 4. Add is_completed flag to movie.title_reminders.
ALTER TABLE movie.title_reminders
  ADD COLUMN IF NOT EXISTS is_completed boolean NOT NULL DEFAULT false;

-- 5. Missing performance indexes.
CREATE INDEX IF NOT EXISTS idx_voucher_redemptions_order_code
  ON movie.voucher_redemptions (order_code);

CREATE INDEX IF NOT EXISTS idx_payment_transactions_pending_created
  ON movie.payment_transactions (status, created_at)
  WHERE status = 'pending';

CREATE INDEX IF NOT EXISTS idx_title_reminders_active_type_updated
  ON movie.title_reminders (reminder_type, updated_at)
  WHERE is_completed = false;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'movie'
      AND p.proname = 'immutable_unaccent'
  ) THEN
    EXECUTE 'CREATE INDEX IF NOT EXISTS idx_movie_people_unaccent_name ON movie.people (movie.immutable_unaccent(trim(name)))';
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_movie_titles_slug_pattern
  ON movie.titles (slug text_pattern_ops);

CREATE INDEX IF NOT EXISTS idx_movie_user_subscriptions_active_canceled
  ON movie.user_subscriptions (user_id, current_period_end DESC)
  WHERE status IN ('active', 'grace_period', 'canceled');

NOTIFY pgrst, 'reload schema';

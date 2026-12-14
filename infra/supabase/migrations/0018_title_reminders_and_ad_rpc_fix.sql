CREATE TABLE IF NOT EXISTS movie.title_reminders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  device_fingerprint text NULL,
  title_slug text NOT NULL,
  title_name text NOT NULL,
  poster_url text NULL,
  release_date text NULL,
  release_label text NULL,
  reminder_type text NOT NULL DEFAULT 'upcoming_premiere' CHECK (
    reminder_type IN ('upcoming_premiere', 'new_episode')
  ),
  notified_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_title_reminders_user_slug
  ON movie.title_reminders (user_id, title_slug)
  WHERE user_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_title_reminders_device_slug
  ON movie.title_reminders (device_fingerprint, title_slug)
  WHERE user_id IS NULL AND device_fingerprint IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_title_reminders_pending
  ON movie.title_reminders (notified_at, created_at DESC)
  WHERE notified_at IS NULL;

ALTER TABLE movie.title_reminders ENABLE ROW LEVEL SECURITY;

GRANT SELECT, INSERT, UPDATE, DELETE ON movie.title_reminders TO authenticated;
GRANT DELETE ON movie.user_notifications TO authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie' AND tablename = 'title_reminders' AND policyname = 'service_role_all'
  ) THEN
    CREATE POLICY service_role_all ON movie.title_reminders FOR ALL TO service_role
      USING (true) WITH CHECK (true);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie' AND tablename = 'title_reminders' AND policyname = 'owner_all_title_reminders'
  ) THEN
    CREATE POLICY owner_all_title_reminders ON movie.title_reminders FOR ALL TO authenticated
      USING ((SELECT auth.uid()) = user_id) WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie' AND tablename = 'user_notifications' AND policyname = 'owner_insert_notifications'
  ) THEN
    CREATE POLICY owner_insert_notifications ON movie.user_notifications FOR INSERT TO authenticated
      WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie' AND tablename = 'user_notifications' AND policyname = 'owner_delete_notifications'
  ) THEN
    CREATE POLICY owner_delete_notifications ON movie.user_notifications FOR DELETE TO authenticated
      USING ((SELECT auth.uid()) = user_id);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'movie' AND tablename = 'user_notifications' AND policyname = 'broadcast_read_notifications'
  ) THEN
    CREATE POLICY broadcast_read_notifications ON movie.user_notifications FOR SELECT TO authenticated
      USING (user_id IS NULL);
  END IF;
END $$;

CREATE OR REPLACE FUNCTION movie.rpc_record_ad_impression(
  p_campaign_id uuid, p_event_type text, p_episode_id text DEFAULT NULL, p_platform text DEFAULT 'unknown'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_raw text := trim(COALESCE(p_event_type, ''));
  v_type text := CASE v_raw
    WHEN 'quartile_25' THEN 'q25'
    WHEN 'quartile_50' THEN 'q50'
    WHEN 'quartile_75' THEN 'q75'
    ELSE v_raw
  END;
BEGIN
  IF v_type NOT IN ('impression', 'q25', 'q50', 'q75', 'complete', 'skip', 'click') THEN
    RAISE EXCEPTION 'INVALID_AD_EVENT';
  END IF;
  INSERT INTO movie.ad_impressions (campaign_id, event_type, episode_id, platform)
  VALUES (p_campaign_id, v_type, p_episode_id, COALESCE(NULLIF(trim(p_platform), ''), 'unknown'));
  IF v_type = 'impression' THEN
    UPDATE movie.ad_campaigns SET impressions_count = impressions_count + 1, updated_at = now() WHERE id = p_campaign_id;
  ELSIF v_type = 'complete' THEN
    UPDATE movie.ad_campaigns SET completions_count = completions_count + 1, updated_at = now() WHERE id = p_campaign_id;
  END IF;
  RETURN jsonb_build_object('recorded', true);
END;
$$;

CREATE OR REPLACE FUNCTION movie.rpc_coin_merge_guest_to_user(p_device_fp text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_fp text := NULLIF(trim(COALESCE(p_device_fp, '')), '');
  v_guest_key text;
  v_user_key text;
  v_guest movie.coin_wallets%ROWTYPE;
  v_user movie.coin_wallets%ROWTYPE;
  v_merged_coins int := 0;
  v_merged_unlocks int := 0;
  v_next_balance int := 0;
  v_already_merged boolean := false;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;
  IF v_fp IS NULL OR char_length(v_fp) < 4 THEN
    RETURN jsonb_build_object('mergedCoins', 0, 'mergedUnlocks', 0, 'wallet', movie.rpc_coin_get_wallet(NULL));
  END IF;

  v_guest_key := 'fp:' || v_fp;
  v_user_key := 'u:' || v_uid::text;

  SELECT EXISTS (
    SELECT 1 FROM movie.coin_transactions
    WHERE actor_key = v_user_key AND ref_type = 'device' AND COALESCE(ref_id, '') <> v_fp
  ) INTO v_already_merged;

  SELECT * INTO v_guest FROM movie.coin_wallets WHERE actor_key = v_guest_key FOR UPDATE;
  IF FOUND AND COALESCE(v_guest.balance, 0) > 0 AND NOT v_already_merged THEN
    v_merged_coins := v_guest.balance;
    INSERT INTO movie.coin_wallets (actor_key, user_id, device_fingerprint) VALUES (v_user_key, v_uid, NULL) ON CONFLICT (actor_key) DO NOTHING;
    SELECT * INTO v_user FROM movie.coin_wallets WHERE actor_key = v_user_key FOR UPDATE;
    v_next_balance := COALESCE(v_user.balance, 0) + v_merged_coins;

    UPDATE movie.coin_wallets
    SET balance = v_next_balance, lifetime_earned = lifetime_earned + v_merged_coins,
        streak_days = GREATEST(streak_days, COALESCE(v_guest.streak_days, 0)),
        daily_checkin_date = GREATEST(daily_checkin_date, v_guest.daily_checkin_date), updated_at = now()
    WHERE actor_key = v_user_key;

    UPDATE movie.coin_wallets SET balance = 0, lifetime_spent = lifetime_spent + v_merged_coins, updated_at = now()
    WHERE actor_key = v_guest_key;

    INSERT INTO movie.coin_transactions (actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description)
    VALUES (v_user_key, v_uid, 'admin_grant', v_merged_coins, v_next_balance, 'device', v_fp, 'Đồng bộ xu từ thiết bị vào tài khoản');
  END IF;

  WITH migrated AS (
    UPDATE movie.episode_unlocks AS src
    SET actor_key = v_user_key,
        user_id = v_uid
    WHERE src.actor_key = v_guest_key
      AND NOT EXISTS (
        SELECT 1 FROM movie.episode_unlocks AS dst
        WHERE dst.actor_key = v_user_key AND dst.episode_id = src.episode_id
      )
    RETURNING 1
  )
  SELECT count(*)::int INTO v_merged_unlocks FROM migrated;

  RETURN jsonb_build_object(
    'merged', NOT v_already_merged,
    'reason', CASE WHEN v_already_merged THEN 'already_merged' ELSE NULL END,
    'mergedCoins', v_merged_coins,
    'mergedUnlocks', v_merged_unlocks,
    'wallet', movie.rpc_coin_get_wallet(NULL)
  );
END;
$$;

GRANT EXECUTE ON FUNCTION movie.rpc_record_ad_impression(uuid, text, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION movie.rpc_coin_merge_guest_to_user(text) TO authenticated;
NOTIFY pgrst, 'reload config';
NOTIFY pgrst, 'reload schema';

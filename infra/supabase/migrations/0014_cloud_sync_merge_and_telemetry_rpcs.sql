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
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;
  IF v_fp IS NULL OR char_length(v_fp) < 4 THEN
    RETURN jsonb_build_object('mergedCoins', 0, 'mergedUnlocks', 0, 'wallet', movie.rpc_coin_get_wallet(NULL));
  END IF;

  v_guest_key := 'fp:' || v_fp;
  v_user_key := 'u:' || v_uid::text;

  SELECT * INTO v_guest FROM movie.coin_wallets WHERE actor_key = v_guest_key FOR UPDATE;
  IF FOUND AND COALESCE(v_guest.balance, 0) > 0 THEN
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
    VALUES (v_user_key, v_uid, 'guest_merge', v_merged_coins, v_next_balance, 'device', v_fp, 'Đồng bộ xu từ thiết bị vào tài khoản');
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

  RETURN jsonb_build_object('mergedCoins', v_merged_coins, 'mergedUnlocks', v_merged_unlocks, 'wallet', movie.rpc_coin_get_wallet(NULL));
END;
$$;

CREATE OR REPLACE FUNCTION movie.rpc_record_telemetry_event(
  p_event_type text, p_title_slug text DEFAULT NULL, p_episode_id text DEFAULT NULL,
  p_source_id text DEFAULT NULL, p_startup_ms integer DEFAULT NULL, p_rebuffer_ms integer DEFAULT NULL,
  p_error_code text DEFAULT NULL, p_platform text DEFAULT NULL, p_quality text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_type text := trim(COALESCE(p_event_type, ''));
  v_duration integer := COALESCE(p_startup_ms, p_rebuffer_ms);
BEGIN
  IF v_type NOT IN ('play_start', 'rebuffer', 'error', 'paywall_view') THEN
    RAISE EXCEPTION 'INVALID_TELEMETRY_EVENT';
  END IF;
  INSERT INTO movie.playback_telemetry_events (
    event_type, title_slug, episode_id, source_id, platform, duration_ms, error_code, metadata
  ) VALUES (
    v_type, p_title_slug, p_episode_id, p_source_id, COALESCE(p_platform, 'unknown'),
    v_duration, p_error_code,
    jsonb_build_object('quality', p_quality, 'startupMs', p_startup_ms, 'rebufferMs', p_rebuffer_ms)
  );
  RETURN jsonb_build_object('accepted', true);
END;
$$;

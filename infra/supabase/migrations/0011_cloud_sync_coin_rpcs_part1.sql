CREATE OR REPLACE FUNCTION movie._resolve_coin_actor(p_device_fp text DEFAULT NULL)
RETURNS TABLE(actor_key text, uid uuid, fp text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_fp text := NULLIF(trim(COALESCE(p_device_fp, '')), '');
BEGIN
  IF v_uid IS NOT NULL THEN
    RETURN QUERY SELECT ('u:' || v_uid::text), v_uid, NULL::text;
    RETURN;
  END IF;
  IF v_fp IS NULL OR char_length(v_fp) < 4 THEN
    RAISE EXCEPTION 'ACTOR_REQUIRED: Authentication or deviceFingerprint >= 4 chars required';
  END IF;
  RETURN QUERY SELECT ('fp:' || v_fp), NULL::uuid, v_fp;
END;
$$;

CREATE OR REPLACE FUNCTION movie.rpc_coin_get_wallet(p_device_fp text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_actor record;
  v_wallet record;
  v_today date := (now() AT TIME ZONE 'UTC')::date;
  v_yesterday date := ((now() AT TIME ZONE 'UTC') - interval '1 day')::date;
  v_effective_streak int := 0;
  v_can_checkin boolean := true;
  v_next_reward int := 10;
  v_txs jsonb := '[]'::jsonb;
  v_unlocks jsonb := '[]'::jsonb;
  v_redemptions jsonb := '[]'::jsonb;
BEGIN
  SELECT * INTO v_actor FROM movie._resolve_coin_actor(p_device_fp);

  SELECT * INTO v_wallet FROM movie.coin_wallets WHERE actor_key = v_actor.actor_key;
  IF FOUND THEN
    v_can_checkin := (v_wallet.daily_checkin_date IS DISTINCT FROM v_today);
    IF v_wallet.daily_checkin_date = v_today OR v_wallet.daily_checkin_date = v_yesterday THEN
      v_effective_streak := COALESCE(v_wallet.streak_days, 0);
    ELSE
      v_effective_streak := 0;
    END IF;
  END IF;

  IF v_can_checkin THEN
    v_next_reward := 10 + LEAST(GREATEST(0, v_effective_streak), 4) * 5;
  ELSE
    v_next_reward := 10 + LEAST(GREATEST(0, v_effective_streak - 1), 4) * 5;
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', id, 'txType', tx_type, 'amount', amount, 'balanceAfter', balance_after,
    'refType', ref_type, 'refId', ref_id, 'description', description, 'createdAt', created_at
  ) ORDER BY created_at DESC), '[]'::jsonb)
  INTO v_txs
  FROM (SELECT * FROM movie.coin_transactions WHERE actor_key = v_actor.actor_key ORDER BY created_at DESC LIMIT 25) t;

  SELECT COALESCE(jsonb_agg(episode_id), '[]'::jsonb) INTO v_unlocks
  FROM movie.episode_unlocks WHERE actor_key = v_actor.actor_key;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', id, 'rewardCode', reward_code, 'costCoins', cost_coins,
    'resultCode', result_code, 'resultSummary', result_summary, 'createdAt', created_at
  ) ORDER BY created_at DESC), '[]'::jsonb)
  INTO v_redemptions
  FROM (SELECT * FROM movie.reward_redemptions WHERE actor_key = v_actor.actor_key ORDER BY created_at DESC LIMIT 20) r;

  RETURN jsonb_build_object(
    'actorKey', v_actor.actor_key,
    'balance', COALESCE(v_wallet.balance, 0),
    'lifetimeEarned', COALESCE(v_wallet.lifetime_earned, 0),
    'lifetimeSpent', COALESCE(v_wallet.lifetime_spent, 0),
    'streakDays', v_effective_streak,
    'dailyCheckinDate', v_wallet.daily_checkin_date,
    'canCheckInToday', v_can_checkin,
    'nextCheckInRewardCoins', v_next_reward,
    'unlockedEpisodeIds', v_unlocks,
    'transactions', v_txs,
    'redemptions', v_redemptions
  );
END;
$$;

CREATE OR REPLACE FUNCTION movie.rpc_coin_checkin(p_device_fp text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_actor record;
  v_wallet movie.coin_wallets%ROWTYPE;
  v_today date := (now() AT TIME ZONE 'UTC')::date;
  v_yesterday date := ((now() AT TIME ZONE 'UTC') - interval '1 day')::date;
  v_next_streak int;
  v_reward int;
  v_next_balance int;
BEGIN
  SELECT * INTO v_actor FROM movie._resolve_coin_actor(p_device_fp);

  INSERT INTO movie.coin_wallets (actor_key, user_id, device_fingerprint)
  VALUES (v_actor.actor_key, v_actor.uid, v_actor.fp)
  ON CONFLICT (actor_key) DO NOTHING;

  SELECT * INTO v_wallet FROM movie.coin_wallets WHERE actor_key = v_actor.actor_key FOR UPDATE;
  IF v_wallet.daily_checkin_date = v_today THEN
    RAISE EXCEPTION 'ALREADY_CHECKED_IN';
  END IF;

  IF v_wallet.daily_checkin_date = v_yesterday THEN
    v_next_streak := COALESCE(v_wallet.streak_days, 0) + 1;
  ELSE
    v_next_streak := 1;
  END IF;

  v_reward := 10 + LEAST(GREATEST(0, v_next_streak - 1), 4) * 5;
  v_next_balance := COALESCE(v_wallet.balance, 0) + v_reward;

  UPDATE movie.coin_wallets
  SET balance = v_next_balance, lifetime_earned = lifetime_earned + v_reward,
      daily_checkin_date = v_today, streak_days = v_next_streak, updated_at = now()
  WHERE actor_key = v_actor.actor_key;

  INSERT INTO movie.coin_transactions (
    actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description
  )
  VALUES (
    v_actor.actor_key, v_actor.uid, 'daily_checkin', v_reward, v_next_balance,
    'checkin', v_today::text, format('Điểm danh ngày (chuỗi %s ngày)', v_next_streak)
  );

  RETURN jsonb_build_object(
    'awardedCoins', v_reward, 'streakDays', v_next_streak, 'balance', v_next_balance,
    'wallet', movie.rpc_coin_get_wallet(p_device_fp)
  );
END;
$$;

CREATE OR REPLACE FUNCTION movie.rpc_coin_start_ad_reward(
  p_device_fp text DEFAULT NULL,
  p_episode_id text DEFAULT NULL,
  p_title_slug text DEFAULT NULL,
  p_campaign_id text DEFAULT NULL,
  p_min_watch_seconds integer DEFAULT 10
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_actor record;
  v_used_today int := 0;
  v_daily_limit int := 20;
  v_min_sec int := GREATEST(1, COALESCE(p_min_watch_seconds, 10));
  v_token_id uuid := gen_random_uuid();
  v_today date := (now() AT TIME ZONE 'UTC')::date;
BEGIN
  SELECT * INTO v_actor FROM movie._resolve_coin_actor(p_device_fp);

  SELECT count(*)::int INTO v_used_today FROM movie.coin_transactions
  WHERE actor_key = v_actor.actor_key AND tx_type = 'watch_ad_reward'
    AND (created_at AT TIME ZONE 'UTC')::date = v_today;

  IF v_used_today >= v_daily_limit THEN
    RAISE EXCEPTION 'DAILY_AD_LIMIT_REACHED';
  END IF;

  INSERT INTO movie.ad_reward_tokens (
    id, actor_key, user_id, campaign_id, episode_id,
    reward_coins, min_watch_seconds, status, issued_at, expires_at
  )
  VALUES (
    v_token_id, v_actor.actor_key, v_actor.uid, NULLIF(trim(COALESCE(p_campaign_id, '')), ''),
    NULLIF(trim(COALESCE(p_episode_id, '')), ''),
    20, v_min_sec, 'issued', now(), now() + interval '15 minutes'
  );

  RETURN jsonb_build_object(
    'tokenId', v_token_id, 'rewardCoins', 20, 'minWatchSeconds', v_min_sec,
    'remainingToday', GREATEST(0, v_daily_limit - v_used_today), 'dailyLimit', v_daily_limit
  );
END;
$$;

CREATE OR REPLACE FUNCTION movie.rpc_coin_complete_ad_reward(
  p_token_id uuid,
  p_device_fp text DEFAULT NULL,
  p_auto_unlock_episode_id text DEFAULT NULL,
  p_title_slug text DEFAULT NULL,
  p_episode_number integer DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_actor record;
  v_token movie.ad_reward_tokens%ROWTYPE;
  v_wallet movie.coin_wallets%ROWTYPE;
  v_elapsed numeric;
  v_balance_after_reward int;
  v_final_balance int;
  v_unlocked_ep text := NULL;
  v_clean_ep text := NULLIF(trim(COALESCE(p_auto_unlock_episode_id, '')), '');
  v_unlock_cost int := 20;
BEGIN
  SELECT * INTO v_actor FROM movie._resolve_coin_actor(p_device_fp);

  SELECT * INTO v_token FROM movie.ad_reward_tokens
  WHERE id = p_token_id AND actor_key = v_actor.actor_key FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'AD_TOKEN_NOT_FOUND'; END IF;
  IF v_token.status <> 'issued' THEN RAISE EXCEPTION 'AD_TOKEN_ALREADY_COMPLETED'; END IF;
  IF v_token.expires_at <= now() THEN
    UPDATE movie.ad_reward_tokens SET status = 'expired' WHERE id = p_token_id;
    RAISE EXCEPTION 'AD_TOKEN_EXPIRED';
  END IF;

  v_elapsed := EXTRACT(EPOCH FROM (now() - v_token.issued_at));
  IF v_elapsed < (v_token.min_watch_seconds - 1) THEN
    RAISE EXCEPTION 'AD_WATCH_TOO_SHORT';
  END IF;

  UPDATE movie.ad_reward_tokens SET status = 'completed', completed_at = now() WHERE id = p_token_id;

  INSERT INTO movie.coin_wallets (actor_key, user_id, device_fingerprint)
  VALUES (v_actor.actor_key, v_actor.uid, v_actor.fp) ON CONFLICT (actor_key) DO NOTHING;

  SELECT * INTO v_wallet FROM movie.coin_wallets WHERE actor_key = v_actor.actor_key FOR UPDATE;
  v_balance_after_reward := COALESCE(v_wallet.balance, 0) + v_token.reward_coins;

  UPDATE movie.coin_wallets
  SET balance = v_balance_after_reward, lifetime_earned = lifetime_earned + v_token.reward_coins, updated_at = now()
  WHERE actor_key = v_actor.actor_key;

  INSERT INTO movie.coin_transactions (
    actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description
  )
  VALUES (
    v_actor.actor_key, v_actor.uid, 'watch_ad_reward', v_token.reward_coins,
    v_balance_after_reward, 'ad_token', p_token_id::text, 'Xem quảng cáo nhận xu thưởng'
  );

  v_final_balance := v_balance_after_reward;
  IF v_clean_ep IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM movie.episode_unlocks WHERE actor_key = v_actor.actor_key AND episode_id = v_clean_ep) THEN
      v_unlocked_ep := v_clean_ep;
    ELSIF v_final_balance >= v_unlock_cost THEN
      v_final_balance := v_final_balance - v_unlock_cost;
      v_unlocked_ep := v_clean_ep;
      UPDATE movie.coin_wallets SET balance = v_final_balance, lifetime_spent = lifetime_spent + v_unlock_cost, updated_at = now()
      WHERE actor_key = v_actor.actor_key;
      INSERT INTO movie.episode_unlocks (
        actor_key, user_id, title_slug, episode_id, episode_number, unlock_method, coins_spent
      ) VALUES (
        v_actor.actor_key, v_actor.uid, COALESCE(NULLIF(trim(p_title_slug), ''), 'unknown'),
        v_clean_ep, p_episode_number, 'ad_direct', v_unlock_cost
      ) ON CONFLICT (actor_key, episode_id) DO NOTHING;
      INSERT INTO movie.coin_transactions (
        actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description
      ) VALUES (
        v_actor.actor_key, v_actor.uid, 'unlock_episode', -v_unlock_cost, v_final_balance,
        'episode', v_clean_ep,
        CASE WHEN p_episode_number IS NOT NULL THEN format('Mở khóa Tập %s', p_episode_number) ELSE 'Mở khóa tập phim' END
      );
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'awardedCoins', v_token.reward_coins, 'balance', v_final_balance,
    'unlockedEpisodeId', v_unlocked_ep, 'wallet', movie.rpc_coin_get_wallet(p_device_fp)
  );
END;
$$;

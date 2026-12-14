CREATE OR REPLACE FUNCTION movie.rpc_coin_unlock_episode(
  p_episode_id text,
  p_title_slug text DEFAULT 'unknown',
  p_episode_number integer DEFAULT NULL,
  p_device_fp text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_actor record;
  v_clean_ep text := NULLIF(trim(COALESCE(p_episode_id, '')), '');
  v_wallet movie.coin_wallets%ROWTYPE;
  v_cost int := 20;
  v_next_balance int;
BEGIN
  SELECT * INTO v_actor FROM movie._resolve_coin_actor(p_device_fp);
  IF v_clean_ep IS NULL THEN RAISE EXCEPTION 'EPISODE_ID_REQUIRED'; END IF;

  IF p_episode_number IS NOT NULL AND p_episode_number <= 3 THEN
    RETURN jsonb_build_object(
      'unlocked', true, 'episodeId', v_clean_ep, 'alreadyUnlocked', true,
      'coinsSpent', 0, 'wallet', movie.rpc_coin_get_wallet(p_device_fp)
    );
  END IF;

  IF EXISTS (SELECT 1 FROM movie.episode_unlocks WHERE actor_key = v_actor.actor_key AND episode_id = v_clean_ep) THEN
    RETURN jsonb_build_object(
      'unlocked', true, 'episodeId', v_clean_ep, 'alreadyUnlocked', true,
      'coinsSpent', 0, 'wallet', movie.rpc_coin_get_wallet(p_device_fp)
    );
  END IF;

  INSERT INTO movie.coin_wallets (actor_key, user_id, device_fingerprint)
  VALUES (v_actor.actor_key, v_actor.uid, v_actor.fp) ON CONFLICT (actor_key) DO NOTHING;

  SELECT * INTO v_wallet FROM movie.coin_wallets WHERE actor_key = v_actor.actor_key FOR UPDATE;
  IF COALESCE(v_wallet.balance, 0) < v_cost THEN
    RAISE EXCEPTION 'INSUFFICIENT_COINS:%', COALESCE(v_wallet.balance, 0);
  END IF;

  v_next_balance := v_wallet.balance - v_cost;
  UPDATE movie.coin_wallets
  SET balance = v_next_balance, lifetime_spent = lifetime_spent + v_cost, updated_at = now()
  WHERE actor_key = v_actor.actor_key;

  INSERT INTO movie.episode_unlocks (
    actor_key, user_id, title_slug, episode_id, episode_number, unlock_method, coins_spent
  ) VALUES (
    v_actor.actor_key, v_actor.uid, COALESCE(NULLIF(trim(p_title_slug), ''), 'unknown'),
    v_clean_ep, p_episode_number, 'coins', v_cost
  );

  INSERT INTO movie.coin_transactions (
    actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description
  ) VALUES (
    v_actor.actor_key, v_actor.uid, 'unlock_episode', -v_cost, v_next_balance,
    'episode', v_clean_ep,
    CASE WHEN p_episode_number IS NOT NULL THEN format('Mở khóa Tập %s', p_episode_number) ELSE 'Mở khóa tập phim' END
  );

  RETURN jsonb_build_object(
    'unlocked', true, 'episodeId', v_clean_ep, 'alreadyUnlocked', false,
    'coinsSpent', v_cost, 'wallet', movie.rpc_coin_get_wallet(p_device_fp)
  );
END;
$$;

CREATE OR REPLACE FUNCTION movie.rpc_coin_list_unlocks(
  p_title_slug text,
  p_device_fp text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_actor record;
  v_ids jsonb := '[]'::jsonb;
BEGIN
  BEGIN
    SELECT * INTO v_actor FROM movie._resolve_coin_actor(p_device_fp);
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object(
      'titleSlug', COALESCE(p_title_slug, ''), 'freeEpisodeLimit', 3,
      'unlockCostCoins', 20, 'unlockedEpisodeIds', '[]'::jsonb
    );
  END;

  SELECT COALESCE(jsonb_agg(episode_id), '[]'::jsonb) INTO v_ids
  FROM movie.episode_unlocks
  WHERE actor_key = v_actor.actor_key AND title_slug = trim(COALESCE(p_title_slug, ''));

  RETURN jsonb_build_object(
    'titleSlug', trim(COALESCE(p_title_slug, '')),
    'freeEpisodeLimit', 3, 'unlockCostCoins', 20, 'unlockedEpisodeIds', v_ids
  );
END;
$$;

CREATE OR REPLACE FUNCTION movie.rpc_coin_has_unlocked(
  p_episode_id text,
  p_device_fp text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_actor record;
BEGIN
  SELECT * INTO v_actor FROM movie._resolve_coin_actor(p_device_fp);
  RETURN EXISTS (
    SELECT 1 FROM movie.episode_unlocks
    WHERE actor_key = v_actor.actor_key AND episode_id = trim(COALESCE(p_episode_id, ''))
  );
EXCEPTION WHEN OTHERS THEN
  RETURN false;
END;
$$;

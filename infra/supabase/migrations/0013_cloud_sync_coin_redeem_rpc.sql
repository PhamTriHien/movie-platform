CREATE OR REPLACE FUNCTION movie.rpc_coin_redeem_reward(
  p_reward_code text,
  p_device_fp text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_actor record;
  v_reward movie.reward_items%ROWTYPE;
  v_wallet movie.coin_wallets%ROWTYPE;
  v_next_balance int;
  v_plan_id uuid;
  v_existing_sub uuid;
  v_voucher_code text;
  v_result_code text;
  v_result_summary text;
  v_alphabet text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_i int;
BEGIN
  SELECT * INTO v_actor FROM movie._resolve_coin_actor(p_device_fp);

  SELECT * INTO v_reward FROM movie.reward_items
  WHERE code = trim(COALESCE(p_reward_code, '')) AND is_active = true;
  IF NOT FOUND THEN RAISE EXCEPTION 'REWARD_NOT_FOUND'; END IF;

  IF v_reward.reward_type = 'vip_days' AND v_actor.uid IS NULL THEN
    RAISE EXCEPTION 'AUTH_REQUIRED_FOR_VIP';
  END IF;

  INSERT INTO movie.coin_wallets (actor_key, user_id, device_fingerprint)
  VALUES (v_actor.actor_key, v_actor.uid, v_actor.fp) ON CONFLICT (actor_key) DO NOTHING;

  SELECT * INTO v_wallet FROM movie.coin_wallets WHERE actor_key = v_actor.actor_key FOR UPDATE;
  IF COALESCE(v_wallet.balance, 0) < v_reward.cost_coins THEN
    RAISE EXCEPTION 'INSUFFICIENT_COINS:%:%', v_reward.cost_coins, COALESCE(v_wallet.balance, 0);
  END IF;

  IF v_reward.reward_type = 'vip_days' THEN
    SELECT id INTO v_plan_id FROM movie.plans WHERE is_active = true
    ORDER BY CASE WHEN code = 'premium_monthly' THEN 0 WHEN code LIKE 'premium%' THEN 1 ELSE 2 END, price_vnd DESC LIMIT 1;
    IF v_plan_id IS NULL THEN RAISE EXCEPTION 'PLAN_NOT_FOUND'; END IF;

    SELECT id INTO v_existing_sub FROM movie.user_subscriptions
    WHERE user_id = v_actor.uid AND status IN ('active', 'grace_period') AND current_period_end > now()
    ORDER BY current_period_end DESC LIMIT 1 FOR UPDATE;

    IF v_existing_sub IS NOT NULL THEN
      UPDATE movie.user_subscriptions
      SET plan_id = v_plan_id, current_period_end = current_period_end + (v_reward.reward_value || ' days')::interval, updated_at = now()
      WHERE id = v_existing_sub;
    ELSE
      INSERT INTO movie.user_subscriptions (user_id, plan_id, provider, status, current_period_start, current_period_end)
      VALUES (v_actor.uid, v_plan_id, 'system', 'active', now(), now() + (v_reward.reward_value || ' days')::interval);
    END IF;

    v_result_code := 'premium_monthly';
    v_result_summary := format('Đã cộng %s ngày Premium vào tài khoản.', v_reward.reward_value);
    INSERT INTO movie.user_notifications (user_id, category, title, body, action_url)
    VALUES (v_actor.uid, 'billing', 'Nhận quyền lợi Premium', format('Tài khoản đã được cộng thêm %s ngày Premium (Đổi %s Xu).', v_reward.reward_value, v_reward.cost_coins), '/plans');
  ELSE
    v_voucher_code := 'XU';
    FOR v_i IN 1..6 LOOP
      v_voucher_code := v_voucher_code || substr(v_alphabet, 1 + floor(random() * length(v_alphabet))::int, 1);
    END LOOP;
    INSERT INTO movie.vouchers (code, discount_type, discount_value, min_amount_vnd, max_uses, applicable_plan_codes, expires_at, is_active)
    VALUES (v_voucher_code, 'fixed', v_reward.reward_value, 0, 1, '{}', now() + interval '30 days', true);

    v_result_code := v_voucher_code;
    v_result_summary := format('Mã giảm giá %s (-%sđ) đã sẵn sàng sử dụng.', v_voucher_code, v_reward.reward_value);
    IF v_actor.uid IS NOT NULL THEN
      INSERT INTO movie.user_notifications (user_id, category, title, body, action_url)
      VALUES (v_actor.uid, 'billing', 'Đổi mã giảm giá thành công', format('Mã %s trị giá %sđ đã sẵn sàng dùng tại trang Gói cước.', v_voucher_code, v_reward.reward_value), '/plans');
    END IF;
  END IF;

  v_next_balance := v_wallet.balance - v_reward.cost_coins;
  UPDATE movie.coin_wallets SET balance = v_next_balance, lifetime_spent = lifetime_spent + v_reward.cost_coins, updated_at = now()
  WHERE actor_key = v_actor.actor_key;

  INSERT INTO movie.coin_transactions (actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description)
  VALUES (v_actor.actor_key, v_actor.uid, 'redeem_reward', -v_reward.cost_coins, v_next_balance, 'reward', v_reward.code, format('Đổi thưởng: %s', v_reward.name));

  INSERT INTO movie.reward_redemptions (actor_key, user_id, reward_code, cost_coins, result_code, result_summary)
  VALUES (v_actor.actor_key, v_actor.uid, v_reward.code, v_reward.cost_coins, v_result_code, v_result_summary);

  RETURN jsonb_build_object(
    'redeemed', true,
    'reward', jsonb_build_object(
      'code', v_reward.code, 'name', v_reward.name, 'description', v_reward.description,
      'rewardType', v_reward.reward_type, 'costCoins', v_reward.cost_coins,
      'rewardValue', v_reward.reward_value, 'isActive', v_reward.is_active
    ),
    'resultCode', v_result_code, 'resultSummary', v_result_summary,
    'wallet', movie.rpc_coin_get_wallet(p_device_fp)
  );
END;
$$;

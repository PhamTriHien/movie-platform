CREATE OR REPLACE FUNCTION movie.rpc_record_ad_impression(
  p_campaign_id uuid, p_event_type text, p_episode_id text DEFAULT NULL, p_platform text DEFAULT 'unknown'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_type text := trim(COALESCE(p_event_type, ''));
BEGIN
  IF v_type NOT IN ('impression', 'quartile_25', 'quartile_50', 'quartile_75', 'complete', 'skip', 'click') THEN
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

CREATE OR REPLACE FUNCTION movie.rpc_billing_validate_voucher(
  p_code text, p_plan_code text DEFAULT NULL, p_amount_vnd integer DEFAULT 0
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_clean text := upper(trim(COALESCE(p_code, '')));
  v_row movie.vouchers%ROWTYPE;
  v_discount int := 0;
BEGIN
  IF v_clean = '' THEN RAISE EXCEPTION 'VOUCHER_CODE_REQUIRED'; END IF;
  SELECT * INTO v_row FROM movie.vouchers WHERE upper(code) = v_clean AND is_active = true;
  IF NOT FOUND THEN RAISE EXCEPTION 'VOUCHER_NOT_FOUND'; END IF;
  IF v_row.expires_at IS NOT NULL AND v_row.expires_at <= now() THEN RAISE EXCEPTION 'VOUCHER_EXPIRED'; END IF;
  IF v_row.used_count >= v_row.max_uses THEN RAISE EXCEPTION 'VOUCHER_MAX_USES'; END IF;
  IF p_amount_vnd > 0 AND p_amount_vnd < v_row.min_amount_vnd THEN RAISE EXCEPTION 'VOUCHER_MIN_AMOUNT:%', v_row.min_amount_vnd; END IF;
  IF p_plan_code IS NOT NULL AND array_length(v_row.applicable_plan_codes, 1) > 0
     AND NOT (p_plan_code = ANY(v_row.applicable_plan_codes)) THEN
    RAISE EXCEPTION 'VOUCHER_NOT_APPLICABLE_TO_PLAN';
  END IF;

  IF v_row.discount_type = 'percent' THEN
    v_discount := floor(GREATEST(0, p_amount_vnd) * (v_row.discount_value::numeric / 100.0))::int;
    IF v_row.max_discount_vnd IS NOT NULL THEN v_discount := LEAST(v_discount, v_row.max_discount_vnd); END IF;
  ELSE
    v_discount := LEAST(GREATEST(0, p_amount_vnd), v_row.discount_value);
  END IF;

  RETURN jsonb_build_object(
    'valid', true, 'code', v_row.code, 'discountType', v_row.discount_type,
    'discountValue', v_row.discount_value, 'discountVnd', v_discount,
    'finalAmountVnd', GREATEST(0, p_amount_vnd - v_discount), 'expiresAt', v_row.expires_at
  );
END;
$$;

CREATE OR REPLACE FUNCTION movie.rpc_billing_ensure_referral_code()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_row movie.referral_codes%ROWTYPE;
  v_code text;
  v_alphabet text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_i int;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;
  SELECT * INTO v_row FROM movie.referral_codes WHERE owner_user_id = v_uid LIMIT 1;
  IF NOT FOUND THEN
    v_code := 'CINE';
    FOR v_i IN 1..6 LOOP
      v_code := v_code || substr(v_alphabet, 1 + floor(random() * length(v_alphabet))::int, 1);
    END LOOP;
    INSERT INTO movie.referral_codes (code, owner_user_id, reward_days, uses_count)
    VALUES (v_code, v_uid, 7, 0) ON CONFLICT (owner_user_id) DO NOTHING;
    SELECT * INTO v_row FROM movie.referral_codes WHERE owner_user_id = v_uid LIMIT 1;
  END IF;
  RETURN jsonb_build_object('code', v_row.code, 'rewardDays', v_row.reward_days, 'usesCount', v_row.uses_count);
END;
$$;

CREATE OR REPLACE FUNCTION movie.rpc_billing_redeem_referral(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = movie, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_clean text := upper(trim(COALESCE(p_code, '')));
  v_ref movie.referral_codes%ROWTYPE;
  v_plan_id uuid;
  v_sub_id uuid;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;
  IF v_clean = '' THEN RAISE EXCEPTION 'REFERRAL_CODE_REQUIRED'; END IF;
  SELECT * INTO v_ref FROM movie.referral_codes WHERE upper(code) = v_clean FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'REFERRAL_NOT_FOUND'; END IF;
  IF v_ref.owner_user_id = v_uid THEN RAISE EXCEPTION 'SELF_REFERRAL_NOT_ALLOWED'; END IF;
  IF EXISTS (SELECT 1 FROM movie.referral_redemptions WHERE referred_user_id = v_uid) THEN RAISE EXCEPTION 'REFERRAL_ALREADY_REDEEMED'; END IF;

  INSERT INTO movie.referral_redemptions (code, referred_user_id) VALUES (v_ref.code, v_uid);
  UPDATE movie.referral_codes SET uses_count = uses_count + 1 WHERE code = v_ref.code;

  SELECT id INTO v_plan_id FROM movie.plans WHERE is_active = true AND code <> 'free'
  ORDER BY CASE WHEN code = 'standard_monthly' THEN 0 ELSE 1 END, price_vnd ASC LIMIT 1;

  IF v_plan_id IS NOT NULL THEN
    SELECT id INTO v_sub_id FROM movie.user_subscriptions
    WHERE user_id = v_uid AND status IN ('active', 'grace_period') AND current_period_end > now()
    ORDER BY current_period_end DESC LIMIT 1;
    IF v_sub_id IS NOT NULL THEN
      UPDATE movie.user_subscriptions SET current_period_end = current_period_end + (v_ref.reward_days || ' days')::interval, updated_at = now()
      WHERE id = v_sub_id;
    ELSE
      INSERT INTO movie.user_subscriptions (user_id, plan_id, provider, status, current_period_start, current_period_end)
      VALUES (v_uid, v_plan_id, 'system', 'active', now(), now() + (v_ref.reward_days || ' days')::interval);
    END IF;
  END IF;

  INSERT INTO movie.user_notifications (user_id, category, title, body, action_url)
  VALUES (v_uid, 'billing', 'Nhận thưởng giới thiệu', format('Bạn vừa nhận %s ngày xem phim miễn phí từ mã %s.', v_ref.reward_days, v_ref.code), '/plans');

  RETURN jsonb_build_object('redeemed', true, 'rewardDays', v_ref.reward_days, 'code', v_ref.code);
END;
$$;

GRANT EXECUTE ON FUNCTION
  movie.rpc_coin_get_wallet(text),
  movie.rpc_coin_checkin(text),
  movie.rpc_coin_start_ad_reward(text, text, text, text, integer),
  movie.rpc_coin_complete_ad_reward(uuid, text, text, text, integer),
  movie.rpc_coin_unlock_episode(text, text, integer, text),
  movie.rpc_coin_list_unlocks(text, text),
  movie.rpc_coin_has_unlocked(text, text),
  movie.rpc_coin_redeem_reward(text, text),
  movie.rpc_record_telemetry_event(text, text, text, text, integer, integer, text, text, text),
  movie.rpc_record_ad_impression(uuid, text, text, text),
  movie.rpc_billing_validate_voucher(text, text, integer)
TO anon, authenticated;

GRANT EXECUTE ON FUNCTION
  movie.rpc_coin_merge_guest_to_user(text),
  movie.rpc_billing_ensure_referral_code(),
  movie.rpc_billing_redeem_referral(text)
TO authenticated;

NOTIFY pgrst, 'reload config';
NOTIFY pgrst, 'reload schema';

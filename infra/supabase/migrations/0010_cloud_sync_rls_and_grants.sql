CREATE INDEX IF NOT EXISTS idx_user_search_history_recent
  ON movie.user_search_history (user_id, profile_id, searched_at DESC);
CREATE INDEX IF NOT EXISTS idx_live_watch_progress_recent
  ON movie.live_watch_progress (user_id, profile_id, completed, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_live_watchlist_recent
  ON movie.live_watchlist (user_id, profile_id, saved_at DESC);

DO $$
DECLARE
  tbl text;
  new_tables text[] := ARRAY[
    'viewer_profiles',
    'user_app_settings',
    'user_search_history',
    'live_watch_progress',
    'live_watchlist'
  ];
BEGIN
  FOREACH tbl IN ARRAY new_tables LOOP
    EXECUTE format('ALTER TABLE movie.%I ENABLE ROW LEVEL SECURITY', tbl);
    IF NOT EXISTS (
      SELECT 1 FROM pg_policies
      WHERE schemaname = 'movie' AND tablename = tbl AND policyname = 'service_role_all'
    ) THEN
      EXECUTE format(
        'CREATE POLICY service_role_all ON movie.%I FOR ALL TO service_role USING (true) WITH CHECK (true)',
        tbl
      );
    END IF;
  END LOOP;
END $$;

GRANT USAGE ON SCHEMA movie TO anon, authenticated;

GRANT SELECT ON
  movie.plans, movie.reward_items, movie.ad_campaigns, movie.genres,
  movie.titles, movie.title_genres, movie.seasons, movie.episodes,
  movie.media_assets, movie.subtitle_tracks, movie.people, movie.title_credits,
  movie.external_ratings, movie.title_reviews, movie.episode_comments, movie.episode_comment_likes
TO anon, authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON
  movie.viewer_profiles, movie.user_app_settings, movie.user_search_history,
  movie.live_watch_progress, movie.live_watchlist, movie.user_devices
TO authenticated;

GRANT SELECT, INSERT, UPDATE ON movie.profiles, movie.user_notifications TO authenticated;
GRANT SELECT, INSERT ON movie.content_reports TO authenticated;
GRANT INSERT, UPDATE, DELETE ON movie.title_reviews, movie.episode_comments TO authenticated;
GRANT INSERT, DELETE ON movie.episode_comment_likes TO authenticated;

GRANT SELECT ON
  movie.coin_wallets, movie.coin_transactions, movie.episode_unlocks,
  movie.reward_redemptions, movie.user_subscriptions, movie.payment_transactions,
  movie.title_rentals, movie.referral_codes, movie.referral_redemptions,
  movie.voucher_redemptions, movie.watch_progress, movie.watchlist
TO authenticated;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='viewer_profiles' AND policyname='owner_all_viewer_profiles') THEN
    CREATE POLICY owner_all_viewer_profiles ON movie.viewer_profiles FOR ALL TO authenticated
      USING ((SELECT auth.uid()) = user_id) WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='user_app_settings' AND policyname='owner_all_user_app_settings') THEN
    CREATE POLICY owner_all_user_app_settings ON movie.user_app_settings FOR ALL TO authenticated
      USING ((SELECT auth.uid()) = user_id) WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='user_search_history' AND policyname='owner_all_user_search_history') THEN
    CREATE POLICY owner_all_user_search_history ON movie.user_search_history FOR ALL TO authenticated
      USING ((SELECT auth.uid()) = user_id) WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='live_watch_progress' AND policyname='owner_all_live_watch_progress') THEN
    CREATE POLICY owner_all_live_watch_progress ON movie.live_watch_progress FOR ALL TO authenticated
      USING ((SELECT auth.uid()) = user_id) WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='live_watchlist' AND policyname='owner_all_live_watchlist') THEN
    CREATE POLICY owner_all_live_watchlist ON movie.live_watchlist FOR ALL TO authenticated
      USING ((SELECT auth.uid()) = user_id) WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='profiles' AND policyname='owner_select_profiles') THEN
    CREATE POLICY owner_select_profiles ON movie.profiles FOR SELECT TO authenticated USING ((SELECT auth.uid()) = id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='profiles' AND policyname='owner_insert_profiles') THEN
    CREATE POLICY owner_insert_profiles ON movie.profiles FOR INSERT TO authenticated WITH CHECK ((SELECT auth.uid()) = id AND role = 'viewer');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='profiles' AND policyname='owner_update_profiles') THEN
    CREATE POLICY owner_update_profiles ON movie.profiles FOR UPDATE TO authenticated USING ((SELECT auth.uid()) = id) WITH CHECK ((SELECT auth.uid()) = id AND role = 'viewer');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='user_devices' AND policyname='owner_all_user_devices') THEN
    CREATE POLICY owner_all_user_devices ON movie.user_devices FOR ALL TO authenticated
      USING ((SELECT auth.uid()) = user_id) WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='user_notifications' AND policyname='owner_select_notifications') THEN
    CREATE POLICY owner_select_notifications ON movie.user_notifications FOR SELECT TO authenticated USING ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='user_notifications' AND policyname='owner_update_notifications') THEN
    CREATE POLICY owner_update_notifications ON movie.user_notifications FOR UPDATE TO authenticated USING ((SELECT auth.uid()) = user_id) WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='reward_items' AND policyname='public_read_reward_items') THEN
    CREATE POLICY public_read_reward_items ON movie.reward_items FOR SELECT TO anon, authenticated USING (is_active = true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='ad_campaigns' AND policyname='public_read_ad_campaigns') THEN
    CREATE POLICY public_read_ad_campaigns ON movie.ad_campaigns FOR SELECT TO anon, authenticated USING (is_active = true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='title_reviews' AND policyname='public_read_title_reviews') THEN
    CREATE POLICY public_read_title_reviews ON movie.title_reviews FOR SELECT TO anon, authenticated USING (true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='title_reviews' AND policyname='owner_write_title_reviews') THEN
    CREATE POLICY owner_write_title_reviews ON movie.title_reviews FOR ALL TO authenticated USING ((SELECT auth.uid()) = user_id) WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='episode_comments' AND policyname='public_read_episode_comments') THEN
    CREATE POLICY public_read_episode_comments ON movie.episode_comments FOR SELECT TO anon, authenticated USING (true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='episode_comments' AND policyname='owner_write_episode_comments') THEN
    CREATE POLICY owner_write_episode_comments ON movie.episode_comments FOR ALL TO authenticated USING ((SELECT auth.uid()) = user_id) WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='episode_comment_likes' AND policyname='public_read_episode_comment_likes') THEN
    CREATE POLICY public_read_episode_comment_likes ON movie.episode_comment_likes FOR SELECT TO anon, authenticated USING (true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='episode_comment_likes' AND policyname='owner_write_episode_comment_likes') THEN
    CREATE POLICY owner_write_episode_comment_likes ON movie.episode_comment_likes FOR ALL TO authenticated USING (actor_key = ('u:' || (SELECT auth.uid())::text)) WITH CHECK (actor_key = ('u:' || (SELECT auth.uid())::text));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='content_reports' AND policyname='owner_select_content_reports') THEN
    CREATE POLICY owner_select_content_reports ON movie.content_reports FOR SELECT TO authenticated USING ((SELECT auth.uid()) = reporter_user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='content_reports' AND policyname='owner_insert_content_reports') THEN
    CREATE POLICY owner_insert_content_reports ON movie.content_reports FOR INSERT TO authenticated WITH CHECK ((SELECT auth.uid()) = reporter_user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='coin_wallets' AND policyname='owner_select_coin_wallets') THEN
    CREATE POLICY owner_select_coin_wallets ON movie.coin_wallets FOR SELECT TO authenticated USING ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='coin_transactions' AND policyname='owner_select_coin_transactions') THEN
    CREATE POLICY owner_select_coin_transactions ON movie.coin_transactions FOR SELECT TO authenticated USING ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='episode_unlocks' AND policyname='owner_select_episode_unlocks') THEN
    CREATE POLICY owner_select_episode_unlocks ON movie.episode_unlocks FOR SELECT TO authenticated USING ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='reward_redemptions' AND policyname='owner_select_reward_redemptions') THEN
    CREATE POLICY owner_select_reward_redemptions ON movie.reward_redemptions FOR SELECT TO authenticated USING ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='user_subscriptions' AND policyname='owner_select_user_subscriptions') THEN
    CREATE POLICY owner_select_user_subscriptions ON movie.user_subscriptions FOR SELECT TO authenticated USING ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='payment_transactions' AND policyname='owner_select_payment_transactions') THEN
    CREATE POLICY owner_select_payment_transactions ON movie.payment_transactions FOR SELECT TO authenticated USING ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='title_rentals' AND policyname='owner_select_title_rentals') THEN
    CREATE POLICY owner_select_title_rentals ON movie.title_rentals FOR SELECT TO authenticated USING ((SELECT auth.uid()) = user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='referral_codes' AND policyname='owner_select_referral_codes') THEN
    CREATE POLICY owner_select_referral_codes ON movie.referral_codes FOR SELECT TO authenticated USING ((SELECT auth.uid()) = owner_user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='referral_redemptions' AND policyname='owner_select_referral_redemptions') THEN
    CREATE POLICY owner_select_referral_redemptions ON movie.referral_redemptions FOR SELECT TO authenticated USING ((SELECT auth.uid()) = referred_user_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='movie' AND tablename='voucher_redemptions' AND policyname='owner_select_voucher_redemptions') THEN
    CREATE POLICY owner_select_voucher_redemptions ON movie.voucher_redemptions FOR SELECT TO authenticated USING ((SELECT auth.uid()) = user_id);
  END IF;
END $$;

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
  IF v_type NOT IN ('startup', 'play_start', 'rebuffer', 'error', 'complete', 'quality_switch', 'paywall_view', 'checkout_start') THEN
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
NOTIFY pgrst, 'reload schema';

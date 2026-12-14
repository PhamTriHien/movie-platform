import '../platform/platform_info.dart';

class AppConfig {
  const AppConfig._();

  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: '',
  );

  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://yvnbfurazjbhbopahtmx.supabase.co',
  );

  static const String supabasePublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue: 'sb_publishable_GGR7kRKyUpBeYvgtGj5tDw_cDqwXflB',
  );

  static String get defaultApiBaseUrl {
    if (apiBaseUrl.trim().isNotEmpty) {
      return apiBaseUrl.trim();
    }
    return PlatformInfo.defaultApiBaseUrl();
  }

  static bool get isSupabaseConfigured =>
      supabaseUrl.trim().isNotEmpty && supabasePublishableKey.trim().isNotEmpty;
}

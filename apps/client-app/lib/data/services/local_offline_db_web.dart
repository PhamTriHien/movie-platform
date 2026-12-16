import 'dart:convert';

import 'package:web/web.dart' as web;

import '../../domain/models/offline_models.dart';
import '../../domain/models/title_models.dart';
import '../../domain/models/viewer_profile.dart';

class LocalOfflineDb {
  LocalOfflineDb({
    Object? databaseFactoryOverride,
    String? databasePathOverride,
  });

  static const _prefix = 'movie_platform_db_v1_';

  String? _getRaw(String key) {
    try {
      return web.window.localStorage.getItem('$_prefix$key');
    } catch (_) {
      return null;
    }
  }

  void _setRaw(String key, String value) {
    try {
      web.window.localStorage.setItem('$_prefix$key', value);
    } catch (_) {}
  }

  List<Map<String, dynamic>> _readList(String key) {
    final raw = _getRaw(key);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {}
    return [];
  }

  void _writeList(String key, List<Map<String, dynamic>> list) {
    _setRaw(key, jsonEncode(list));
  }

  Map<String, dynamic> _readMap(String key) {
    final raw = _getRaw(key);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return {};
  }

  void _writeMap(String key, Map<String, dynamic> map) {
    _setRaw(key, jsonEncode(map));
  }

  Future<void> upsertDownload(LocalOfflineRecord record) async {
    throw UnsupportedError('Tải ngoại tuyến chỉ hỗ trợ trên Windows và Android.');
  }

  Future<List<LocalOfflineRecord>> listDownloads() async => const [];

  Future<LocalOfflineRecord?> getById(String id) async => null;

  Future<LocalOfflineRecord?> getByEpisodeId(String episodeId) async => null;

  Future<void> updateStatus({
    required String id,
    required OfflineDownloadStatus status,
    int? progressPercent,
  }) async {}

  Future<void> deleteDownload(String id) async {}

  Future<void> upsertWatchProgress(
    ContinueWatchingItem item, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watch_progress');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['episode_id'] == item.episodeId,
    );
    rows.add({
      'profile_id': profileId,
      'episode_id': item.episodeId,
      'title_id': item.titleId,
      'title_slug': item.titleSlug,
      'episode_slug': item.episodeSlug,
      'title_name': item.title,
      'episode_title': item.episodeTitle,
      'poster_url': item.posterUrl,
      'position_seconds': item.positionSeconds,
      'duration_seconds': item.durationSeconds,
      'completed': item.completed,
      'updated_at': item.updatedAt.toUtc().toIso8601String(),
    });
    _writeList('watch_progress', rows);
  }

  Future<List<ContinueWatchingItem>> listContinueWatching({
    int limit = 20,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watch_progress')
        .where((r) => r['profile_id'] == profileId && r['completed'] != true)
        .toList();
    rows.sort((a, b) =>
        (b['updated_at']?.toString() ?? '').compareTo(a['updated_at']?.toString() ?? ''));
    return rows.take(limit).map(_mapProgress).toList(growable: false);
  }

  Future<List<ContinueWatchingItem>> listWatchHistory({
    int limit = 60,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watch_progress')
        .where((r) => r['profile_id'] == profileId)
        .toList();
    rows.sort((a, b) =>
        (b['updated_at']?.toString() ?? '').compareTo(a['updated_at']?.toString() ?? ''));
    return rows.take(limit).map(_mapProgress).toList(growable: false);
  }

  Future<ContinueWatchingItem?> getWatchProgressByEpisode(
    String episodeId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    for (final row in _readList('watch_progress')) {
      if (row['profile_id'] == profileId && row['episode_id'] == episodeId) {
        return _mapProgress(row);
      }
    }
    return null;
  }

  Future<ContinueWatchingItem?> getLatestWatchProgressByTitle(
    String titleSlug, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watch_progress')
        .where((r) => r['profile_id'] == profileId && r['title_slug'] == titleSlug)
        .toList();
    if (rows.isEmpty) return null;
    rows.sort((a, b) =>
        (b['updated_at']?.toString() ?? '').compareTo(a['updated_at']?.toString() ?? ''));
    return _mapProgress(rows.first);
  }

  Future<void> deleteWatchProgress(
    String episodeId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watch_progress');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['episode_id'] == episodeId,
    );
    _writeList('watch_progress', rows);
  }

  Future<void> upsertWatchlist(
    TitleSummary title, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watchlist');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['title_id'] == title.id,
    );
    rows.insert(0, {
      'profile_id': profileId,
      'title_id': title.id,
      'slug': title.slug,
      'payload_json': title.toJson(),
      'saved_at': DateTime.now().toUtc().toIso8601String(),
    });
    _writeList('watchlist', rows);
  }

  Future<void> removeWatchlist(
    String titleId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watchlist');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['title_id'] == titleId,
    );
    _writeList('watchlist', rows);
  }

  Future<List<TitleSummary>> listWatchlist({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watchlist')
        .where((r) => r['profile_id'] == profileId)
        .toList();
    rows.sort((a, b) =>
        (b['saved_at']?.toString() ?? '').compareTo(a['saved_at']?.toString() ?? ''));
    final result = <TitleSummary>[];
    for (final row in rows) {
      final rawPayload = row['payload_json'];
      if (rawPayload is Map<String, dynamic>) {
        result.add(TitleSummary.fromJson(rawPayload));
      } else if (rawPayload is Map) {
        result.add(TitleSummary.fromJson(Map<String, dynamic>.from(rawPayload)));
      }
    }
    return result;
  }

  Future<bool> isInWatchlist(
    String titleId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    return _readList('watchlist').any(
      (r) => r['profile_id'] == profileId && r['title_id'] == titleId,
    );
  }

  Future<void> addSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final rows = _readList('search_history');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['query'] == normalized,
    );
    rows.insert(0, {
      'profile_id': profileId,
      'query': normalized,
      'searched_at': DateTime.now().toUtc().toIso8601String(),
    });
    _writeList('search_history', rows);
  }

  Future<List<String>> listSearchHistory({
    int limit = 12,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('search_history')
        .where((r) => r['profile_id'] == profileId)
        .toList();
    rows.sort((a, b) =>
        (b['searched_at']?.toString() ?? '').compareTo(a['searched_at']?.toString() ?? ''));
    return rows
        .take(limit)
        .map((r) => r['query']?.toString() ?? '')
        .where((q) => q.isNotEmpty)
        .toList(growable: false);
  }

  Future<void> deleteSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final rows = _readList('search_history');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['query'] == normalized,
    );
    _writeList('search_history', rows);
  }

  Future<void> clearSearchHistory({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('search_history');
    rows.removeWhere((r) => r['profile_id'] == profileId);
    _writeList('search_history', rows);
  }

  Future<void> clearAllWatchProgress({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watch_progress');
    rows.removeWhere((r) => r['profile_id'] == profileId);
    _writeList('watch_progress', rows);
  }

  Future<void> clearUserSyncData() async {
    _writeList('watch_progress', const []);
    _writeList('watchlist', const []);
    _writeList('search_history', const []);
    _writeList('viewer_profiles', const []);
    final settings = _readMap('settings');
    settings.remove('app_settings_v1');
    settings.remove('active_viewer_profile_id_v1');
    settings.remove('settings_updated_at_v1');
    _writeMap('settings', settings);
  }

  Future<void> replaceViewerProfiles(List<ViewerProfile> profiles) async {
    final nextProfiles = profiles.isNotEmpty
        ? profiles
        : [
            ViewerProfile(
              id: ViewerProfile.defaultProfileId,
              name: 'Chính',
              avatarColorHex: 0xFFEAB308,
              isKids: false,
              createdAt: DateTime.now().toUtc(),
            ),
          ];
    _writeList(
      'viewer_profiles',
      nextProfiles
          .map((p) => Map<String, dynamic>.from(p.toDbMap()))
          .toList(growable: false),
    );
  }

  Future<void> replaceProfileContinueWatching(
    String profileId,
    List<ContinueWatchingItem> items,
  ) async {
    final rows = _readList('watch_progress')
      ..removeWhere((r) => r['profile_id'] == profileId);
    for (final item in items) {
      rows.add({
        'profile_id': profileId,
        'episode_id': item.episodeId,
        'title_id': item.titleId,
        'title_slug': item.titleSlug,
        'episode_slug': item.episodeSlug,
        'title_name': item.title,
        'episode_title': item.episodeTitle,
        'poster_url': item.posterUrl,
        'position_seconds': item.positionSeconds,
        'duration_seconds': item.durationSeconds,
        'completed': item.completed,
        'updated_at': item.updatedAt.toUtc().toIso8601String(),
      });
    }
    _writeList('watch_progress', rows);
  }

  Future<void> replaceProfileWatchlist(
    String profileId,
    List<TitleSummary> items,
  ) async {
    final rows = _readList('watchlist')
      ..removeWhere((r) => r['profile_id'] == profileId);
    final nowUtc = DateTime.now().toUtc();
    for (var i = 0; i < items.length; i++) {
      final title = items[i];
      rows.add({
        'profile_id': profileId,
        'title_id': title.id,
        'slug': title.slug,
        'payload_json': title.toJson(),
        'saved_at': nowUtc.subtract(Duration(milliseconds: i)).toIso8601String(),
      });
    }
    _writeList('watchlist', rows);
  }

  Future<void> replaceProfileSearchHistory(
    String profileId,
    List<String> queries,
  ) async {
    final rows = _readList('search_history')
      ..removeWhere((r) => r['profile_id'] == profileId);
    final nowUtc = DateTime.now().toUtc();
    final seen = <String>{};
    var orderIndex = 0;
    for (final raw in queries) {
      final normalized = raw.trim();
      if (normalized.isEmpty || !seen.add(normalized)) continue;
      rows.add({
        'profile_id': profileId,
        'query': normalized,
        'searched_at': nowUtc
            .subtract(Duration(milliseconds: orderIndex))
            .toIso8601String(),
      });
      orderIndex++;
    }
    _writeList('search_history', rows);
  }

  Future<List<ViewerProfile>> listViewerProfiles() async {
    final raw = _readList('viewer_profiles');
    if (raw.isEmpty) {
      final profile = ViewerProfile(
        id: ViewerProfile.defaultProfileId,
        name: 'Chính',
        avatarColorHex: 0xFFEAB308,
        isKids: false,
        createdAt: DateTime.now().toUtc(),
      );
      _writeList('viewer_profiles', [Map<String, dynamic>.from(profile.toDbMap())]);
      return [profile];
    }
    return raw.map(ViewerProfile.fromDbMap).toList(growable: false);
  }

  Future<void> upsertViewerProfile(ViewerProfile profile) async {
    final rows = _readList('viewer_profiles');
    rows.removeWhere((r) => r['id'] == profile.id);
    rows.add(Map<String, dynamic>.from(profile.toDbMap()));
    _writeList('viewer_profiles', rows);
  }

  Future<void> deleteViewerProfile(String profileId) async {
    if (profileId == ViewerProfile.defaultProfileId) {
      throw StateError('Không thể xóa hồ sơ mặc định.');
    }
    final profiles = _readList('viewer_profiles')
      ..removeWhere((r) => r['id'] == profileId);
    _writeList('viewer_profiles', profiles);

    final progress = _readList('watch_progress')
      ..removeWhere((r) => r['profile_id'] == profileId);
    _writeList('watch_progress', progress);

    final watchlist = _readList('watchlist')
      ..removeWhere((r) => r['profile_id'] == profileId);
    _writeList('watchlist', watchlist);

    final history = _readList('search_history')
      ..removeWhere((r) => r['profile_id'] == profileId);
    _writeList('search_history', history);
  }

  Future<String?> getSetting(String key) async {
    if (key.startsWith('cached_')) {
      final direct = _getRaw('setting_$key');
      if (direct != null) {
        return direct;
      }
    }
    final map = _readMap('settings');
    return map[key]?.toString();
  }

  Future<void> setSetting(String key, String value) async {
    if (key.startsWith('cached_')) {
      _setRaw('setting_$key', value);
      return;
    }
    final map = _readMap('settings');
    map[key] = value;
    _writeMap('settings', map);
  }

  ContinueWatchingItem _mapProgress(Map<String, dynamic> row) {
    return ContinueWatchingItem(
      episodeId: row['episode_id'] as String,
      titleId: row['title_id'] as String,
      titleSlug: row['title_slug'] as String,
      episodeSlug: row['episode_slug'] as String,
      title: row['title_name'] as String,
      episodeTitle: row['episode_title'] as String,
      posterUrl: row['poster_url'] as String?,
      positionSeconds: (row['position_seconds'] as num).toInt(),
      durationSeconds: (row['duration_seconds'] as num).toInt(),
      completed: row['completed'] == true || row['completed'] == 1,
      updatedAt: DateTime.parse(row['updated_at'] as String),
    );
  }

  Future<void> close() async {}
}

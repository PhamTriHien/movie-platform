import 'dart:async';
import 'dart:collection';

import '../../domain/models/short_models.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';

class _CachedShortStream {
  const _CachedShortStream({
    required this.payload,
    required this.expiresAt,
  });

  final ShortStreamPayload payload;
  final DateTime expiresAt;
}

class ShortsRepository {
  ShortsRepository({
    required this._apiClient,
    required this._authSession,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const int maxStreamCacheEntries = 40;
  static const Duration streamCacheTtl = Duration(minutes: 15);
  static const int maxPrewarmCacheEntries = 80;
  static const Duration prewarmCooldown = Duration(seconds: 60);
  static const int maxPrewarmBatchSize = 3;

  final ApiClient _apiClient;
  final AuthSessionPort _authSession;
  final DateTime Function() _clock;

  final LinkedHashMap<String, _CachedShortStream> _streamCache =
      LinkedHashMap<String, _CachedShortStream>();
  final LinkedHashMap<String, DateTime> _prewarmedAt =
      LinkedHashMap<String, DateTime>();
  final Map<String, Future<ShortStreamPayload>> _inFlightStreams =
      <String, Future<ShortStreamPayload>>{};

  String _resolveUrl(String raw) => _apiClient.resolveApiUrl(raw);

  ShortVideoItem _resolveItem(ShortVideoItem item) {
    final streamUrl =
        item.streamUrl != null ? _resolveUrl(item.streamUrl!) : null;
    final posterUrl =
        item.posterUrl != null ? _resolveUrl(item.posterUrl!) : null;
    final backdropUrl =
        item.backdropUrl != null ? _resolveUrl(item.backdropUrl!) : null;
    if (streamUrl == item.streamUrl &&
        posterUrl == item.posterUrl &&
        backdropUrl == item.backdropUrl) {
      return item;
    }
    return item.copyWith(
      streamUrl: streamUrl,
      posterUrl: posterUrl,
      backdropUrl: backdropUrl,
    );
  }

  ShortStreamPayload _resolveStream(ShortStreamPayload payload) {
    final resolved = _resolveUrl(payload.streamUrl);
    if (resolved == payload.streamUrl) return payload;
    return payload.copyWith(streamUrl: resolved);
  }

  ShortStreamPayload? _readCachedStream(String shortId) {
    final entry = _streamCache.remove(shortId);
    if (entry == null) return null;
    if (!_clock().isBefore(entry.expiresAt)) {
      return null;
    }
    _streamCache[shortId] = entry;
    return entry.payload;
  }

  void _writeCachedStream(String shortId, ShortStreamPayload payload) {
    _streamCache.remove(shortId);
    while (_streamCache.length >= maxStreamCacheEntries) {
      _streamCache.remove(_streamCache.keys.first);
    }
    _streamCache[shortId] = _CachedShortStream(
      payload: payload,
      expiresAt: _clock().add(streamCacheTtl),
    );
  }

  Future<ShortsFeedResponse> fetchFeed({
    required String tab,
    int page = 1,
    int limit = 12,
    bool refresh = false,
    List<String>? excludeIds,
    bool isKids = false,
  }) async {
    final normalizedTab = tab == 'clips' ? 'clips' : 'drama';
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final queryParameters = <String, String>{
      'tab': normalizedTab,
      'page': '$page',
      'limit': '$limit',
      'platform': _authSession.getPlatformName(),
      'deviceFingerprint': fingerprint,
      'refresh': refresh ? 'true' : 'false',
      if (isKids) 'kids': '1',
    };
    if (excludeIds != null && excludeIds.isNotEmpty) {
      final sanitized = excludeIds
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty)
          .take(40)
          .toList(growable: false);
      if (sanitized.isNotEmpty) {
        queryParameters['excludeIds'] = sanitized.join(',');
      }
    }
    final json = await _apiClient.getJson(
      '/v1/shorts/feed',
      queryParameters: queryParameters,
      headers: {
        'x-device-fingerprint': fingerprint,
      },
    );
    final parsed = ShortsFeedResponse.fromJson(
      Map<String, dynamic>.from(json as Map),
    );
    return ShortsFeedResponse(
      tab: parsed.tab,
      page: parsed.page,
      limit: parsed.limit,
      hasMore: parsed.hasMore,
      items: List<ShortVideoItem>.unmodifiable(parsed.items.map(_resolveItem)),
    );
  }

  Future<ShortStreamPayload> fetchStream(
    String shortId, {
    bool bypassCache = false,
  }) {
    final key = shortId.trim();
    if (!bypassCache) {
      final cached = _readCachedStream(key);
      if (cached != null) {
        return Future<ShortStreamPayload>.value(cached);
      }
      final existing = _inFlightStreams[key];
      if (existing != null) {
        return existing;
      }
    }

    late final Future<ShortStreamPayload> task;
    task = () async {
      try {
        final json = await _apiClient.getJson(
          '/v1/shorts/${Uri.encodeComponent(key)}/stream',
          queryParameters: {
            'platform': _authSession.getPlatformName(),
          },
        );
        final resolved = _resolveStream(
          ShortStreamPayload.fromJson(Map<String, dynamic>.from(json as Map)),
        );
        if (resolved.streamUrl.isNotEmpty) {
          _writeCachedStream(key, resolved);
        }
        return resolved;
      } finally {
        if (identical(_inFlightStreams[key], task)) {
          _inFlightStreams.remove(key);
        }
      }
    }();
    _inFlightStreams[key] = task;
    return task;
  }

  void prefetchStream(String shortId) {
    final key = shortId.trim();
    if (key.isEmpty) return;
    if (_readCachedStream(key) != null || _inFlightStreams.containsKey(key)) {
      return;
    }
    unawaited(fetchStream(key).then((_) {}, onError: (_) {}));
  }

  void prewarmShorts(List<String> shortIds) {
    if (shortIds.isEmpty) return;
    final now = _clock();
    final toWarm = <String>[];
    final seen = <String>{};

    for (final rawId in shortIds) {
      if (toWarm.length >= maxPrewarmBatchSize) break;
      final id = rawId.trim();
      if (id.isEmpty || !seen.add(id)) continue;

      final lastWarmed = _prewarmedAt.remove(id);
      if (lastWarmed != null && now.difference(lastWarmed) < prewarmCooldown) {
        _prewarmedAt[id] = lastWarmed;
        continue;
      }
      while (_prewarmedAt.length >= maxPrewarmCacheEntries) {
        _prewarmedAt.remove(_prewarmedAt.keys.first);
      }
      _prewarmedAt[id] = now;
      toWarm.add(id);
    }

    if (toWarm.isEmpty) return;

    unawaited(
      _apiClient
          .postJson(
            '/v1/shorts/prewarm',
            body: {
              'shortIds': toWarm,
              'platform': _authSession.getPlatformName(),
            },
          )
          .then((_) {}, onError: (_) {}),
    );
  }

  Future<ShortEpisodesResponse> fetchEpisodes(String shortId) async {
    final json = await _apiClient.getJson(
      '/v1/shorts/${Uri.encodeComponent(shortId.trim())}/episodes',
      queryParameters: {
        'platform': _authSession.getPlatformName(),
      },
    );
    final parsed = ShortEpisodesResponse.fromJson(
      Map<String, dynamic>.from(json as Map),
    );
    return ShortEpisodesResponse(
      titleSlug: parsed.titleSlug,
      title: parsed.title,
      episodeTotal: parsed.episodeTotal,
      episodes: List<ShortEpisodeEntry>.unmodifiable(
        parsed.episodes.map(
          (ep) => ep.streamUrl != null
              ? ep.copyWith(streamUrl: _resolveUrl(ep.streamUrl!))
              : ep,
        ),
      ),
    );
  }

  Future<ShortLikeResult> toggleLike(String shortId) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.postJson(
      '/v1/shorts/${Uri.encodeComponent(shortId.trim())}/like',
      headers: {
        'x-device-fingerprint': fingerprint,
      },
      body: {
        'deviceFingerprint': fingerprint,
      },
    );
    return ShortLikeResult.fromJson(
      Map<String, dynamic>.from(json as Map),
    );
  }

  int get debugStreamCacheLength => _streamCache.length;
}

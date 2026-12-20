Map<String, String> _parseStringMap(Object? raw) {
  if (raw is! Map) return const {};
  final out = <String, String>{};
  raw.forEach((key, value) {
    final k = key?.toString().trim() ?? '';
    final v = value?.toString() ?? '';
    if (k.isNotEmpty) {
      out[k] = v;
    }
  });
  return Map<String, String>.unmodifiable(out);
}

int _parseInt(Object? raw, {int fallback = 0}) {
  if (raw is num) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim()) ?? fallback;
  return fallback;
}

double _parseDouble(Object? raw, {required double fallback}) {
  if (raw is num) {
    final value = raw.toDouble();
    return value.isFinite && value > 0 ? value : fallback;
  }
  if (raw is String) {
    final parsed = double.tryParse(raw.trim());
    if (parsed != null && parsed.isFinite && parsed > 0) return parsed;
  }
  return fallback;
}

String? _parseNullableString(Object? raw) {
  final text = raw?.toString().trim();
  return (text != null && text.isNotEmpty) ? text : null;
}

String _normalizeStreamType(Object? raw) {
  final text = raw?.toString().trim().toLowerCase();
  if (text == 'mp4') return 'mp4';
  return 'hls';
}

class ShortVideoItem {
  const ShortVideoItem({
    required this.shortId,
    required this.titleId,
    required this.titleSlug,
    required this.episodeId,
    required this.episodeNumber,
    required this.episodeTotal,
    required this.episodeLabel,
    required this.tab,
    required this.title,
    this.originalTitle,
    this.synopsis,
    this.posterUrl,
    this.backdropUrl,
    required this.aspectRatio,
    required this.isVertical,
    required this.durationSeconds,
    this.streamUrl,
    this.streamType = 'hls',
    this.headers = const {},
    this.supportsAiSubtitles = false,
    this.likeCount = 0,
    this.likedByMe = false,
    this.nextEpisodeShortId,
  });

  final String shortId;
  final String titleId;
  final String titleSlug;
  final String episodeId;
  final int episodeNumber;
  final int episodeTotal;
  final String episodeLabel;
  final String tab;
  final String title;
  final String? originalTitle;
  final String? synopsis;
  final String? posterUrl;
  final String? backdropUrl;
  final double aspectRatio;
  final bool isVertical;
  final int durationSeconds;
  final String? streamUrl;
  final String streamType;
  final Map<String, String> headers;
  final bool supportsAiSubtitles;
  final int likeCount;
  final bool likedByMe;
  final String? nextEpisodeShortId;

  bool get hasMultipleEpisodes => episodeTotal > 1;

  String get displayPosterUrl {
    final poster = posterUrl?.trim();
    if (poster != null && poster.isNotEmpty) return poster;
    return backdropUrl?.trim() ?? '';
  }

  factory ShortVideoItem.fromJson(Map<String, dynamic> json) {
    final isVertical = json['isVertical'] == true;
    final defaultAspect = isVertical ? 9 / 16 : 16 / 9;
    final episodeNumber = _parseInt(json['episodeNumber'], fallback: 1);
    final episodeTotal = _parseInt(json['episodeTotal'], fallback: 1);
    final rawLabel = _parseNullableString(json['episodeLabel']);
    final fallbackLabel =
        episodeTotal > 1 ? 'Tập $episodeNumber/$episodeTotal' : 'Tập $episodeNumber';

    return ShortVideoItem(
      shortId: json['shortId']?.toString().trim() ?? '',
      titleId: json['titleId']?.toString().trim() ?? '',
      titleSlug: json['titleSlug']?.toString().trim() ?? '',
      episodeId: json['episodeId']?.toString().trim() ?? '',
      episodeNumber: episodeNumber < 1 ? 1 : episodeNumber,
      episodeTotal: episodeTotal < 1 ? 1 : episodeTotal,
      episodeLabel: rawLabel ?? fallbackLabel,
      tab: json['tab']?.toString().trim().toLowerCase() == 'clips'
          ? 'clips'
          : 'drama',
      title: json['title']?.toString().trim() ?? '',
      originalTitle: _parseNullableString(json['originalTitle']),
      synopsis: _parseNullableString(json['synopsis']),
      posterUrl: _parseNullableString(json['posterUrl']),
      backdropUrl: _parseNullableString(json['backdropUrl']),
      aspectRatio: _parseDouble(json['aspectRatio'], fallback: defaultAspect),
      isVertical: isVertical,
      durationSeconds: _parseInt(json['durationSeconds']),
      streamUrl: _parseNullableString(json['streamUrl']),
      streamType: _normalizeStreamType(json['streamType']),
      headers: _parseStringMap(json['headers']),
      supportsAiSubtitles: json['supportsAiSubtitles'] == true,
      likeCount: _parseInt(json['likeCount']).clamp(0, 1 << 30),
      likedByMe: json['likedByMe'] == true,
      nextEpisodeShortId: _parseNullableString(json['nextEpisodeShortId']),
    );
  }

  ShortVideoItem copyWith({
    String? shortId,
    String? titleId,
    String? titleSlug,
    String? episodeId,
    int? episodeNumber,
    int? episodeTotal,
    String? episodeLabel,
    String? tab,
    String? title,
    String? originalTitle,
    String? synopsis,
    String? posterUrl,
    String? backdropUrl,
    double? aspectRatio,
    bool? isVertical,
    int? durationSeconds,
    String? streamUrl,
    bool clearStreamUrl = false,
    String? streamType,
    Map<String, String>? headers,
    bool? supportsAiSubtitles,
    int? likeCount,
    bool? likedByMe,
    String? nextEpisodeShortId,
    bool clearNextEpisodeShortId = false,
  }) {
    return ShortVideoItem(
      shortId: shortId ?? this.shortId,
      titleId: titleId ?? this.titleId,
      titleSlug: titleSlug ?? this.titleSlug,
      episodeId: episodeId ?? this.episodeId,
      episodeNumber: episodeNumber ?? this.episodeNumber,
      episodeTotal: episodeTotal ?? this.episodeTotal,
      episodeLabel: episodeLabel ?? this.episodeLabel,
      tab: tab ?? this.tab,
      title: title ?? this.title,
      originalTitle: originalTitle ?? this.originalTitle,
      synopsis: synopsis ?? this.synopsis,
      posterUrl: posterUrl ?? this.posterUrl,
      backdropUrl: backdropUrl ?? this.backdropUrl,
      aspectRatio: aspectRatio ?? this.aspectRatio,
      isVertical: isVertical ?? this.isVertical,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      streamUrl: clearStreamUrl ? null : (streamUrl ?? this.streamUrl),
      streamType: streamType ?? this.streamType,
      headers: headers ?? this.headers,
      supportsAiSubtitles: supportsAiSubtitles ?? this.supportsAiSubtitles,
      likeCount: likeCount ?? this.likeCount,
      likedByMe: likedByMe ?? this.likedByMe,
      nextEpisodeShortId: clearNextEpisodeShortId
          ? null
          : (nextEpisodeShortId ?? this.nextEpisodeShortId),
    );
  }
}

class ShortEpisodeEntry {
  const ShortEpisodeEntry({
    required this.shortId,
    required this.episodeId,
    required this.episodeNumber,
    required this.label,
    this.streamUrl,
    this.streamType = 'hls',
  });

  final String shortId;
  final String episodeId;
  final int episodeNumber;
  final String label;
  final String? streamUrl;
  final String streamType;

  factory ShortEpisodeEntry.fromJson(Map<String, dynamic> json) {
    final epNum = _parseInt(json['episodeNumber'], fallback: 1);
    return ShortEpisodeEntry(
      shortId: json['shortId']?.toString().trim() ?? '',
      episodeId: json['episodeId']?.toString().trim() ?? '',
      episodeNumber: epNum < 1 ? 1 : epNum,
      label: _parseNullableString(json['label']) ?? 'Tập $epNum',
      streamUrl: _parseNullableString(json['streamUrl']),
      streamType: _normalizeStreamType(json['streamType']),
    );
  }

  ShortEpisodeEntry copyWith({String? streamUrl}) {
    return ShortEpisodeEntry(
      shortId: shortId,
      episodeId: episodeId,
      episodeNumber: episodeNumber,
      label: label,
      streamUrl: streamUrl ?? this.streamUrl,
      streamType: streamType,
    );
  }
}

class ShortsFeedResponse {
  const ShortsFeedResponse({
    required this.tab,
    required this.page,
    required this.limit,
    required this.hasMore,
    required this.items,
  });

  final String tab;
  final int page;
  final int limit;
  final bool hasMore;
  final List<ShortVideoItem> items;

  factory ShortsFeedResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];
    final items = <ShortVideoItem>[];
    for (final raw in rawItems) {
      if (raw is Map<String, dynamic>) {
        items.add(ShortVideoItem.fromJson(raw));
      } else if (raw is Map) {
        items.add(ShortVideoItem.fromJson(Map<String, dynamic>.from(raw)));
      }
    }
    return ShortsFeedResponse(
      tab: json['tab']?.toString().trim().toLowerCase() == 'clips'
          ? 'clips'
          : 'drama',
      page: _parseInt(json['page'], fallback: 1),
      limit: _parseInt(json['limit'], fallback: 12),
      hasMore: json['hasMore'] == true,
      items: List<ShortVideoItem>.unmodifiable(items),
    );
  }
}

class ShortStreamPayload {
  const ShortStreamPayload({
    required this.shortId,
    required this.episodeId,
    required this.titleSlug,
    required this.episodeNumber,
    required this.episodeTotal,
    required this.episodeLabel,
    required this.streamUrl,
    required this.streamType,
    this.headers = const {},
    this.durationSeconds = 0,
    required this.aspectRatio,
    required this.isVertical,
    this.nextEpisodeShortId,
  });

  final String shortId;
  final String episodeId;
  final String titleSlug;
  final int episodeNumber;
  final int episodeTotal;
  final String episodeLabel;
  final String streamUrl;
  final String streamType;
  final Map<String, String> headers;
  final int durationSeconds;
  final double aspectRatio;
  final bool isVertical;
  final String? nextEpisodeShortId;

  factory ShortStreamPayload.fromJson(Map<String, dynamic> json) {
    final isVertical = json['isVertical'] == true;
    final defaultAspect = isVertical ? 9 / 16 : 16 / 9;
    final episodeNumber = _parseInt(json['episodeNumber'], fallback: 1);
    final episodeTotal = _parseInt(json['episodeTotal'], fallback: 1);
    final rawLabel = _parseNullableString(json['episodeLabel']);
    return ShortStreamPayload(
      shortId: json['shortId']?.toString().trim() ?? '',
      episodeId: json['episodeId']?.toString().trim() ?? '',
      titleSlug: json['titleSlug']?.toString().trim() ?? '',
      episodeNumber: episodeNumber < 1 ? 1 : episodeNumber,
      episodeTotal: episodeTotal < 1 ? 1 : episodeTotal,
      episodeLabel: rawLabel ??
          (episodeTotal > 1
              ? 'Tập $episodeNumber/$episodeTotal'
              : 'Tập $episodeNumber'),
      streamUrl: json['streamUrl']?.toString().trim() ?? '',
      streamType: _normalizeStreamType(json['streamType']),
      headers: _parseStringMap(json['headers']),
      durationSeconds: _parseInt(json['durationSeconds']),
      aspectRatio: _parseDouble(json['aspectRatio'], fallback: defaultAspect),
      isVertical: isVertical,
      nextEpisodeShortId: _parseNullableString(json['nextEpisodeShortId']),
    );
  }

  ShortStreamPayload copyWith({String? streamUrl}) {
    return ShortStreamPayload(
      shortId: shortId,
      episodeId: episodeId,
      titleSlug: titleSlug,
      episodeNumber: episodeNumber,
      episodeTotal: episodeTotal,
      episodeLabel: episodeLabel,
      streamUrl: streamUrl ?? this.streamUrl,
      streamType: streamType,
      headers: headers,
      durationSeconds: durationSeconds,
      aspectRatio: aspectRatio,
      isVertical: isVertical,
      nextEpisodeShortId: nextEpisodeShortId,
    );
  }
}

class ShortEpisodesResponse {
  const ShortEpisodesResponse({
    required this.titleSlug,
    required this.title,
    required this.episodeTotal,
    required this.episodes,
  });

  final String titleSlug;
  final String title;
  final int episodeTotal;
  final List<ShortEpisodeEntry> episodes;

  factory ShortEpisodesResponse.fromJson(Map<String, dynamic> json) {
    final rawEpisodes = (json['episodes'] as List<dynamic>?) ?? const [];
    final episodes = <ShortEpisodeEntry>[];
    for (final raw in rawEpisodes) {
      if (raw is Map<String, dynamic>) {
        episodes.add(ShortEpisodeEntry.fromJson(raw));
      } else if (raw is Map) {
        episodes.add(ShortEpisodeEntry.fromJson(Map<String, dynamic>.from(raw)));
      }
    }
    final fallbackTotal = episodes.isEmpty ? 1 : episodes.length;
    return ShortEpisodesResponse(
      titleSlug: json['titleSlug']?.toString().trim() ?? '',
      title: json['title']?.toString().trim() ?? '',
      episodeTotal: _parseInt(json['episodeTotal'], fallback: fallbackTotal),
      episodes: List<ShortEpisodeEntry>.unmodifiable(episodes),
    );
  }
}

class ShortLikeResult {
  const ShortLikeResult({
    required this.shortId,
    required this.liked,
    required this.likeCount,
  });

  final String shortId;
  final bool liked;
  final int likeCount;

  factory ShortLikeResult.fromJson(Map<String, dynamic> json) {
    return ShortLikeResult(
      shortId: json['shortId']?.toString().trim() ?? '',
      liked: json['liked'] == true,
      likeCount: _parseInt(json['likeCount']).clamp(0, 1 << 30),
    );
  }
}

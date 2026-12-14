class CatalogSourceOption {
  const CatalogSourceOption({
    required this.key,
    required this.label,
    this.available = true,
    this.titleCount,
  });

  final String key;
  final String label;
  final bool available;
  final int? titleCount;

  factory CatalogSourceOption.fromJson(Map<String, dynamic> json) {
    return CatalogSourceOption(
      key: json['key']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      available: (json['available'] as bool?) ?? true,
      titleCount: (json['titleCount'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'label': label,
        'available': available,
        if (titleCount != null) 'titleCount': titleCount,
      };
}

class Genre {
  const Genre({
    required this.id,
    required this.slug,
    required this.name,
  });

  final String id;
  final String slug;
  final String name;

  factory Genre.fromJson(Map<String, dynamic> json) {
    return Genre(
      id: json['id'] as String,
      slug: json['slug'] as String,
      name: json['name'] as String,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'slug': slug,
        'name': name,
      };
}

class CountryOption {
  const CountryOption({
    required this.id,
    required this.slug,
    required this.name,
  });

  final String id;
  final String slug;
  final String name;

  factory CountryOption.fromJson(Map<String, dynamic> json) {
    return CountryOption(
      id: json['id']?.toString() ?? '',
      slug: json['slug']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'slug': slug,
        'name': name,
      };
}

enum TitleType {
  movie('movie'),
  series('series');

  const TitleType(this.value);
  final String value;

  static TitleType fromString(String value) {
    return TitleType.values.firstWhere(
      (e) => e.value == value,
      orElse: () => TitleType.movie,
    );
  }
}

class TitleSummary {
  const TitleSummary({
    required this.id,
    required this.slug,
    required this.type,
    required this.title,
    required this.genres,
    this.originalTitle,
    this.synopsis,
    this.releaseYear,
    this.releaseDate,
    this.releaseMonth,
    this.releaseLabel,
    this.durationText,
    this.durationMinutes,
    this.status,
    this.statusLabel,
    this.isUpcoming = false,
    this.isTheatrical = false,
    this.countryCode,
    this.ageRating,
    this.posterUrl,
    this.backdropUrl,
    this.drmProtected = false,
    this.quality,
    this.lang,
    this.episodeCurrent,
    this.rating,
    this.countryName,
    this.source,
    this.sourceLabel,
    this.imdbId,
    this.tmdbId,
    this.voteCount,
    this.modifiedAt,
  });

  final String id;
  final String slug;
  final TitleType type;
  final String title;
  final String? originalTitle;
  final String? synopsis;
  final int? releaseYear;
  final String? releaseDate;
  final int? releaseMonth;
  final String? releaseLabel;
  final String? durationText;
  final int? durationMinutes;
  final String? status;
  final String? statusLabel;
  final bool isUpcoming;
  final bool isTheatrical;
  final String? countryCode;
  final String? ageRating;
  final String? posterUrl;
  final String? backdropUrl;
  final bool drmProtected;
  final List<Genre> genres;
  final String? quality;
  final String? lang;
  final String? episodeCurrent;
  final double? rating;
  final String? countryName;
  final String? source;
  final String? sourceLabel;
  final String? imdbId;
  final String? tmdbId;
  final int? voteCount;
  final String? modifiedAt;

  String? get formattedReleasePeriod {
    final label = releaseLabel?.trim();
    if (label != null && label.isNotEmpty) {
      return label;
    }
    if (releaseYear != null &&
        releaseMonth != null &&
        releaseMonth! >= 1 &&
        releaseMonth! <= 12) {
      return 'Tháng ${releaseMonth!.toString().padLeft(2, '0')}/$releaseYear';
    }
    if (releaseYear != null) {
      return isUpcoming ? 'Năm $releaseYear' : '$releaseYear';
    }
    return null;
  }

  factory TitleSummary.fromJson(Map<String, dynamic> json) {
    final rawGenres = (json['genres'] as List<dynamic>?) ?? const [];
    return TitleSummary(
      id: json['id'] as String,
      slug: json['slug'] as String,
      type: TitleType.fromString(json['type'] as String),
      title: json['title'] as String,
      originalTitle: json['originalTitle'] as String?,
      synopsis: json['synopsis'] as String?,
      releaseYear: (json['releaseYear'] as num?)?.toInt(),
      releaseDate: json['releaseDate']?.toString(),
      releaseMonth: (json['releaseMonth'] as num?)?.toInt(),
      releaseLabel: json['releaseLabel']?.toString(),
      durationText: json['durationText']?.toString(),
      durationMinutes: (json['durationMinutes'] as num?)?.toInt(),
      status: json['status']?.toString(),
      statusLabel: json['statusLabel']?.toString(),
      isUpcoming: (json['isUpcoming'] as bool?) ?? false,
      isTheatrical: (json['isTheatrical'] as bool?) ?? false,
      countryCode: json['countryCode'] as String?,
      ageRating: json['ageRating'] as String?,
      posterUrl: json['posterUrl'] as String?,
      backdropUrl: json['backdropUrl'] as String?,
      drmProtected: (json['drmProtected'] as bool?) ?? false,
      genres: rawGenres
          .map((item) => Genre.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      quality: json['quality'] as String?,
      lang: json['lang'] as String?,
      episodeCurrent: json['episodeCurrent'] as String?,
      rating: (json['rating'] as num?)?.toDouble(),
      countryName: json['countryName'] as String?,
      source: json['source'] as String?,
      sourceLabel: json['sourceLabel'] as String?,
      imdbId: json['imdbId'] as String?,
      tmdbId: json['tmdbId']?.toString(),
      voteCount: (json['voteCount'] as num?)?.toInt(),
      modifiedAt: json['modifiedAt']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'slug': slug,
        'type': type.value,
        'title': title,
        'originalTitle': originalTitle,
        'synopsis': synopsis,
        'releaseYear': releaseYear,
        if (releaseDate != null) 'releaseDate': releaseDate,
        if (releaseMonth != null) 'releaseMonth': releaseMonth,
        if (releaseLabel != null) 'releaseLabel': releaseLabel,
        if (durationText != null) 'durationText': durationText,
        if (durationMinutes != null) 'durationMinutes': durationMinutes,
        if (status != null) 'status': status,
        if (statusLabel != null) 'statusLabel': statusLabel,
        if (isUpcoming) 'isUpcoming': isUpcoming,
        if (isTheatrical) 'isTheatrical': isTheatrical,
        'countryCode': countryCode,
        'ageRating': ageRating,
        'posterUrl': posterUrl,
        'backdropUrl': backdropUrl,
        'drmProtected': drmProtected,
        'genres': genres.map((g) => g.toJson()).toList(growable: false),
        if (quality != null) 'quality': quality,
        if (lang != null) 'lang': lang,
        if (episodeCurrent != null) 'episodeCurrent': episodeCurrent,
        if (rating != null) 'rating': rating,
        if (countryName != null) 'countryName': countryName,
        if (source != null) 'source': source,
        if (sourceLabel != null) 'sourceLabel': sourceLabel,
        if (imdbId != null) 'imdbId': imdbId,
        if (tmdbId != null) 'tmdbId': tmdbId,
        if (voteCount != null) 'voteCount': voteCount,
        if (modifiedAt != null) 'modifiedAt': modifiedAt,
      };
}

class SubtitleTrack {
  const SubtitleTrack({
    required this.id,
    required this.languageCode,
    required this.label,
    required this.format,
    required this.url,
    required this.isDefault,
  });

  final String id;
  final String languageCode;
  final String label;
  final String format;
  final String url;
  final bool isDefault;

  factory SubtitleTrack.fromJson(Map<String, dynamic> json) {
    return SubtitleTrack(
      id: json['id'] as String,
      languageCode: json['languageCode'] as String,
      label: json['label'] as String,
      format: json['format'] as String,
      url: json['url'] as String,
      isDefault: (json['isDefault'] as bool?) ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'languageCode': languageCode,
        'label': label,
        'format': format,
        'url': url,
        'isDefault': isDefault,
      };
}

class EpisodeItem {
  const EpisodeItem({
    required this.id,
    required this.slug,
    required this.episodeNumber,
    required this.title,
    required this.durationSeconds,
    required this.isFreePreview,
    required this.drmProtected,
    this.seasonNumber,
    this.synopsis,
    this.stillUrl,
    this.availableServers = const [],
  });

  final String id;
  final String slug;
  final int? seasonNumber;
  final int episodeNumber;
  final String title;
  final String? synopsis;
  final int durationSeconds;
  final String? stillUrl;
  final bool isFreePreview;
  final bool drmProtected;
  final List<String> availableServers;

  factory EpisodeItem.fromJson(Map<String, dynamic> json) {
    final rawServers = (json['availableServers'] as List<dynamic>?) ?? const [];
    return EpisodeItem(
      id: json['id'] as String,
      slug: json['slug'] as String,
      seasonNumber: (json['seasonNumber'] as num?)?.toInt(),
      episodeNumber: (json['episodeNumber'] as num).toInt(),
      title: json['title'] as String,
      synopsis: json['synopsis'] as String?,
      durationSeconds: (json['durationSeconds'] as num).toInt(),
      stillUrl: json['stillUrl'] as String?,
      isFreePreview: (json['isFreePreview'] as bool?) ?? false,
      drmProtected: (json['drmProtected'] as bool?) ?? false,
      availableServers: rawServers
          .map((e) => e.toString())
          .toList(growable: false),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'slug': slug,
        'seasonNumber': seasonNumber,
        'episodeNumber': episodeNumber,
        'title': title,
        'synopsis': synopsis,
        'durationSeconds': durationSeconds,
        'stillUrl': stillUrl,
        'isFreePreview': isFreePreview,
        'drmProtected': drmProtected,
        if (availableServers.isNotEmpty) 'availableServers': availableServers,
      };
}

class SeasonItem {
  const SeasonItem({
    required this.id,
    required this.seasonNumber,
    required this.episodes,
    this.name,
    this.synopsis,
  });

  final String id;
  final int seasonNumber;
  final String? name;
  final String? synopsis;
  final List<EpisodeItem> episodes;

  factory SeasonItem.fromJson(Map<String, dynamic> json) {
    final rawEpisodes = (json['episodes'] as List<dynamic>?) ?? const [];
    return SeasonItem(
      id: json['id'] as String,
      seasonNumber: (json['seasonNumber'] as num).toInt(),
      name: json['name'] as String?,
      synopsis: json['synopsis'] as String?,
      episodes: rawEpisodes
          .map((item) => EpisodeItem.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'seasonNumber': seasonNumber,
        'name': name,
        'synopsis': synopsis,
        'episodes': episodes.map((e) => e.toJson()).toList(growable: false),
      };
}

class TitleDetail extends TitleSummary {
  const TitleDetail({
    required super.id,
    required super.slug,
    required super.type,
    required super.title,
    required super.genres,
    required this.seasons,
    required this.episodes,
    super.originalTitle,
    super.synopsis,
    super.releaseYear,
    super.releaseDate,
    super.releaseMonth,
    super.releaseLabel,
    super.durationText,
    super.durationMinutes,
    super.status,
    super.statusLabel,
    super.isUpcoming,
    super.isTheatrical,
    super.countryCode,
    super.ageRating,
    super.posterUrl,
    super.backdropUrl,
    super.drmProtected,
    super.quality,
    super.lang,
    super.episodeCurrent,
    super.rating,
    super.countryName,
    super.source,
    super.sourceLabel,
    super.imdbId,
    super.tmdbId,
    super.voteCount,
    super.modifiedAt,
    this.seoMeta = const {},
    this.trailerUrl,
    this.actors = const [],
    this.directors = const [],
    this.writers = const [],
    this.countries = const [],
    this.episodeTotal,
    this.relatedTitles = const [],
    this.showtimes,
    this.notify,
    this.alternativeNames = const [],
    this.awards,
    this.viewCount,
  });

  final Map<String, dynamic> seoMeta;
  final List<SeasonItem> seasons;
  final List<EpisodeItem> episodes;
  final String? trailerUrl;
  final List<String> actors;
  final List<String> directors;
  final List<String> writers;
  final List<CountryOption> countries;
  final String? episodeTotal;
  final List<TitleSummary> relatedTitles;
  final String? showtimes;
  final String? notify;
  final List<String> alternativeNames;
  final String? awards;
  final int? viewCount;

  String? get formattedReleaseDateFull {
    final raw = releaseDate?.trim();
    if (raw != null && raw.isNotEmpty) {
      final fullMatch = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(raw);
      if (fullMatch != null) {
        final y = fullMatch.group(1)!;
        final m = fullMatch.group(2)!;
        final d = fullMatch.group(3)!;
        return '$d/$m/$y (Tháng $m/$y)';
      }
      final monthMatch = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(raw);
      if (monthMatch != null) {
        final y = monthMatch.group(1)!;
        final m = monthMatch.group(2)!;
        return 'Tháng $m/$y';
      }
      if (RegExp(r'^\d{4}$').hasMatch(raw)) {
        return isUpcoming ? 'Năm $raw' : raw;
      }
    }
    return formattedReleasePeriod;
  }

  List<EpisodeItem> get allEpisodes {
    if (episodes.isNotEmpty) return episodes;
    return seasons.expand((s) => s.episodes).toList(growable: false);
  }

  factory TitleDetail.fromJson(Map<String, dynamic> json) {
    final summary = TitleSummary.fromJson(json);
    final rawSeasons = (json['seasons'] as List<dynamic>?) ?? const [];
    final rawEpisodes = (json['episodes'] as List<dynamic>?) ?? const [];
    final rawSeoMeta = (json['seoMeta'] as Map<String, dynamic>?) ?? const {};
    final rawActors = (json['actors'] as List<dynamic>?) ?? const [];
    final rawDirectors = (json['directors'] as List<dynamic>?) ?? const [];
    final rawWriters = (json['writers'] as List<dynamic>?) ?? const [];
    final rawCountries = (json['countries'] as List<dynamic>?) ?? const [];
    final rawRelated = (json['relatedTitles'] as List<dynamic>?) ?? const [];
    final rawAltNames =
        (json['alternativeNames'] as List<dynamic>?) ?? const [];

    return TitleDetail(
      id: summary.id,
      slug: summary.slug,
      type: summary.type,
      title: summary.title,
      originalTitle: summary.originalTitle,
      synopsis: summary.synopsis,
      releaseYear: summary.releaseYear,
      releaseDate: summary.releaseDate,
      releaseMonth: summary.releaseMonth,
      releaseLabel: summary.releaseLabel,
      durationText: summary.durationText,
      durationMinutes: summary.durationMinutes,
      status: summary.status,
      statusLabel: summary.statusLabel,
      isUpcoming: summary.isUpcoming,
      isTheatrical: summary.isTheatrical,
      countryCode: summary.countryCode,
      ageRating: summary.ageRating,
      posterUrl: summary.posterUrl,
      backdropUrl: summary.backdropUrl,
      drmProtected: summary.drmProtected,
      genres: summary.genres,
      quality: summary.quality,
      lang: summary.lang,
      episodeCurrent: summary.episodeCurrent,
      rating: summary.rating,
      countryName: summary.countryName,
      source: summary.source,
      sourceLabel: summary.sourceLabel,
      imdbId: summary.imdbId,
      tmdbId: summary.tmdbId,
      voteCount: summary.voteCount,
      modifiedAt: summary.modifiedAt,
      seoMeta: rawSeoMeta,
      seasons: rawSeasons
          .map((item) => SeasonItem.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      episodes: rawEpisodes
          .map((item) => EpisodeItem.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      trailerUrl: json['trailerUrl'] as String?,
      actors: rawActors.map((e) => e.toString()).toList(growable: false),
      directors: rawDirectors.map((e) => e.toString()).toList(growable: false),
      writers: rawWriters.map((e) => e.toString()).toList(growable: false),
      countries: rawCountries
          .map((item) => CountryOption.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      episodeTotal: json['episodeTotal'] as String?,
      relatedTitles: rawRelated
          .map((item) => TitleSummary.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      showtimes: json['showtimes']?.toString(),
      notify: json['notify']?.toString(),
      alternativeNames:
          rawAltNames.map((e) => e.toString()).toList(growable: false),
      awards: json['awards']?.toString(),
      viewCount: (json['viewCount'] as num?)?.toInt(),
    );
  }

  @override
  Map<String, dynamic> toJson() => {
        ...super.toJson(),
        'seoMeta': seoMeta,
        'seasons': seasons.map((s) => s.toJson()).toList(growable: false),
        'episodes': episodes.map((e) => e.toJson()).toList(growable: false),
        if (trailerUrl != null) 'trailerUrl': trailerUrl,
        if (actors.isNotEmpty) 'actors': actors,
        if (directors.isNotEmpty) 'directors': directors,
        if (writers.isNotEmpty) 'writers': writers,
        if (countries.isNotEmpty)
          'countries': countries.map((c) => c.toJson()).toList(growable: false),
        if (episodeTotal != null) 'episodeTotal': episodeTotal,
        if (relatedTitles.isNotEmpty)
          'relatedTitles':
              relatedTitles.map((t) => t.toJson()).toList(growable: false),
        if (showtimes != null) 'showtimes': showtimes,
        if (notify != null) 'notify': notify,
        if (alternativeNames.isNotEmpty) 'alternativeNames': alternativeNames,
        if (awards != null) 'awards': awards,
        if (viewCount != null) 'viewCount': viewCount,
      };
}

class HomeRail {
  const HomeRail({
    required this.key,
    required this.title,
    required this.items,
  });

  final String key;
  final String title;
  final List<TitleSummary> items;

  factory HomeRail.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];
    return HomeRail(
      key: json['key'] as String,
      title: json['title'] as String,
      items: rawItems
          .map((item) => TitleSummary.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'title': title,
        'items': items.map((e) => e.toJson()).toList(growable: false),
      };
}

class HomeCatalogResponse {
  const HomeCatalogResponse({
    required this.rails,
    required this.genres,
    this.featured,
    this.countries = const [],
    this.sources = const [],
  });

  final TitleSummary? featured;
  final List<HomeRail> rails;
  final List<Genre> genres;
  final List<CountryOption> countries;
  final List<CatalogSourceOption> sources;

  factory HomeCatalogResponse.fromJson(Map<String, dynamic> json) {
    final rawRails = (json['rails'] as List<dynamic>?) ?? const [];
    final rawGenres = (json['genres'] as List<dynamic>?) ?? const [];
    final rawCountries = (json['countries'] as List<dynamic>?) ?? const [];
    final rawSources = (json['sources'] as List<dynamic>?) ?? const [];
    final rawFeatured = json['featured'] as Map<String, dynamic>?;

    return HomeCatalogResponse(
      featured:
          rawFeatured != null ? TitleSummary.fromJson(rawFeatured) : null,
      rails: rawRails
          .map((item) => HomeRail.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      genres: rawGenres
          .map((item) => Genre.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      countries: rawCountries
          .map((item) => CountryOption.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      sources: rawSources
          .map(
            (item) => CatalogSourceOption.fromJson(item as Map<String, dynamic>),
          )
          .toList(growable: false),
    );
  }

  Map<String, dynamic> toJson() => {
        'featured': featured?.toJson(),
        'rails': rails.map((r) => r.toJson()).toList(growable: false),
        'genres': genres.map((g) => g.toJson()).toList(growable: false),
        if (countries.isNotEmpty)
          'countries': countries.map((c) => c.toJson()).toList(growable: false),
        if (sources.isNotEmpty)
          'sources': sources.map((s) => s.toJson()).toList(growable: false),
      };
}

class PagedTitlesResponse {
  const PagedTitlesResponse({
    required this.items,
    required this.total,
    required this.page,
    required this.limit,
  });

  final List<TitleSummary> items;
  final int total;
  final int page;
  final int limit;

  factory PagedTitlesResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];
    return PagedTitlesResponse(
      items: rawItems
          .map((item) => TitleSummary.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      total: (json['total'] as num).toInt(),
      page: (json['page'] as num).toInt(),
      limit: (json['limit'] as num).toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
        'items': items.map((e) => e.toJson()).toList(growable: false),
        'total': total,
        'page': page,
        'limit': limit,
      };
}

class ContinueWatchingItem {
  const ContinueWatchingItem({
    required this.episodeId,
    required this.titleId,
    required this.titleSlug,
    required this.episodeSlug,
    required this.title,
    required this.episodeTitle,
    required this.positionSeconds,
    required this.durationSeconds,
    required this.completed,
    required this.updatedAt,
    this.posterUrl,
  });

  final String episodeId;
  final String titleId;
  final String titleSlug;
  final String episodeSlug;
  final String title;
  final String episodeTitle;
  final String? posterUrl;
  final int positionSeconds;
  final int durationSeconds;
  final bool completed;
  final DateTime updatedAt;

  double get progressRatio {
    if (durationSeconds <= 0) return 0;
    return (positionSeconds / durationSeconds).clamp(0.0, 1.0);
  }

  factory ContinueWatchingItem.fromJson(Map<String, dynamic> json) {
    return ContinueWatchingItem(
      episodeId: json['episodeId'] as String,
      titleId: json['titleId'] as String,
      titleSlug: json['titleSlug'] as String,
      episodeSlug: json['episodeSlug'] as String,
      title: json['title'] as String,
      episodeTitle: json['episodeTitle'] as String,
      posterUrl: json['posterUrl'] as String?,
      positionSeconds: (json['positionSeconds'] as num).toInt(),
      durationSeconds: (json['durationSeconds'] as num).toInt(),
      completed: (json['completed'] as bool?) ?? false,
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
        'episodeId': episodeId,
        'titleId': titleId,
        'titleSlug': titleSlug,
        'episodeSlug': episodeSlug,
        'title': title,
        'episodeTitle': episodeTitle,
        'posterUrl': posterUrl,
        'positionSeconds': positionSeconds,
        'durationSeconds': durationSeconds,
        'completed': completed,
        'updatedAt': updatedAt.toIso8601String(),
      };
}

class RecommendationResponse {
  const RecommendationResponse({
    required this.items,
    this.reasonGenres = const [],
  });

  final List<TitleSummary> items;
  final List<String> reasonGenres;

  factory RecommendationResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];
    final rawReasons = (json['reasonGenres'] as List<dynamic>?) ?? const [];
    return RecommendationResponse(
      items: rawItems
          .map((item) => TitleSummary.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      reasonGenres:
          rawReasons.map((item) => item.toString()).toList(growable: false),
    );
  }

  Map<String, dynamic> toJson() => {
        'items': items.map((e) => e.toJson()).toList(growable: false),
        'reasonGenres': reasonGenres,
      };
}

class WatchlistEpisodeUpdate {
  const WatchlistEpisodeUpdate({
    required this.slug,
    this.latestEpisodeCurrent,
    this.hasNewEpisode = false,
  });

  final String slug;
  final String? latestEpisodeCurrent;
  final bool hasNewEpisode;

  factory WatchlistEpisodeUpdate.fromJson(Map<String, dynamic> json) {
    return WatchlistEpisodeUpdate(
      slug: json['slug']?.toString() ?? '',
      latestEpisodeCurrent: json['latestEpisodeCurrent']?.toString(),
      hasNewEpisode: (json['hasNewEpisode'] as bool?) ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'slug': slug,
        if (latestEpisodeCurrent != null)
          'latestEpisodeCurrent': latestEpisodeCurrent,
        'hasNewEpisode': hasNewEpisode,
      };
}

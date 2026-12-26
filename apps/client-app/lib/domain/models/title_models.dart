class CatalogSourceOption {
  const CatalogSourceOption({
    required this.key,
    required this.label,
    this.available = true,
    this.titleCount,
    this.family,
    this.familyLabel,
    this.contentLanguage,
    this.playbackMode,
    this.posterAspect,
    this.isFeatured = false,
    this.parentSource,
  });

  final String key;
  final String label;
  final bool available;
  final int? titleCount;
  final String? family;
  final String? familyLabel;
  final String? contentLanguage;
  final String? playbackMode;
  final String? posterAspect;
  final bool isFeatured;
  final String? parentSource;

  bool get isLandscapePoster => posterAspect == 'landscape';

  factory CatalogSourceOption.fromJson(Map<String, dynamic> json) {
    return CatalogSourceOption(
      key: json['key']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      available: (json['available'] as bool?) ?? true,
      titleCount: (json['titleCount'] as num?)?.toInt(),
      family: json['family']?.toString(),
      familyLabel: json['familyLabel']?.toString(),
      contentLanguage: json['contentLanguage']?.toString(),
      playbackMode: json['playbackMode']?.toString(),
      posterAspect: json['posterAspect']?.toString(),
      isFeatured: (json['isFeatured'] as bool?) ?? false,
      parentSource: json['parentSource']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'label': label,
        'available': available,
        if (titleCount != null) 'titleCount': titleCount,
        if (family != null) 'family': family,
        if (familyLabel != null) 'familyLabel': familyLabel,
        if (contentLanguage != null) 'contentLanguage': contentLanguage,
        if (playbackMode != null) 'playbackMode': playbackMode,
        if (posterAspect != null) 'posterAspect': posterAspect,
        if (isFeatured) 'isFeatured': isFeatured,
        if (parentSource != null) 'parentSource': parentSource,
      };
}

class CatalogSourceFamilyGroup {
  const CatalogSourceFamilyGroup({
    required this.family,
    required this.label,
    required this.sources,
  });

  final String family;
  final String label;
  final List<CatalogSourceOption> sources;
}

List<CatalogSourceFamilyGroup> groupCatalogSourcesByFamily(
  List<CatalogSourceOption> sources,
) {
  final order = <String>[];
  final labels = <String, String>{};
  final buckets = <String, List<CatalogSourceOption>>{};

  for (final src in sources) {
    final rawFamily = src.family?.trim();
    final key =
        (rawFamily != null && rawFamily.isNotEmpty) ? rawFamily : 'other';
    if (!buckets.containsKey(key)) {
      order.add(key);
      final rawLabel = src.familyLabel?.trim();
      labels[key] = (rawLabel != null && rawLabel.isNotEmpty)
          ? rawLabel
          : (key == 'other' ? 'Nguồn khác' : key);
      buckets[key] = <CatalogSourceOption>[];
    }
    buckets[key]!.add(src);
  }

  return [
    for (final key in order)
      CatalogSourceFamilyGroup(
        family: key,
        label: labels[key]!,
        sources: List<CatalogSourceOption>.unmodifiable(buckets[key]!),
      ),
  ];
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
    this.posterAspect,
    this.playbackMode,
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
  final String? posterAspect;
  final String? playbackMode;

  bool get isLandscapePoster => posterAspect == 'landscape';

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
      posterAspect: json['posterAspect']?.toString(),
      playbackMode: json['playbackMode']?.toString(),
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
        if (posterAspect != null) 'posterAspect': posterAspect,
        if (playbackMode != null) 'playbackMode': playbackMode,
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
    this.streamType,
    this.supportsDownload = true,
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
  final String? streamType;
  final bool supportsDownload;

  factory EpisodeItem.fromJson(Map<String, dynamic> json) {
    final rawServers = (json['availableServers'] as List<dynamic>?) ?? const [];
    final rawStreamType = json['streamType']?.toString().trim();
    final streamType =
        (rawStreamType != null && rawStreamType.isNotEmpty) ? rawStreamType : null;
    final rawSupportsDownload = json['supportsDownload'] as bool?;
    final supportsDownload =
        (rawSupportsDownload ?? true) && streamType?.toLowerCase() != 'embed';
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
      streamType: streamType,
      supportsDownload: supportsDownload,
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
        if (streamType != null) 'streamType': streamType,
        'supportsDownload': supportsDownload,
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

class RelatedSeasonRef {
  const RelatedSeasonRef({
    required this.slug,
    required this.title,
    required this.seasonNumber,
    this.releaseYear,
    this.posterUrl,
  });

  final String slug;
  final String title;
  final int seasonNumber;
  final int? releaseYear;
  final String? posterUrl;

  factory RelatedSeasonRef.fromJson(Map<String, dynamic> json) {
    return RelatedSeasonRef(
      slug: (json['slug'] ?? '').toString().trim(),
      title: (json['title'] ?? '').toString().trim(),
      seasonNumber: (json['seasonNumber'] as num?)?.toInt() ?? 1,
      releaseYear: (json['releaseYear'] as num?)?.toInt(),
      posterUrl: json['posterUrl']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'slug': slug,
        'title': title,
        'seasonNumber': seasonNumber,
        if (releaseYear != null) 'releaseYear': releaseYear,
        if (posterUrl != null) 'posterUrl': posterUrl,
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
    super.posterAspect,
    super.playbackMode,
    this.supportsDownload = true,
    this.seoMeta = const {},
    this.trailerUrl,
    this.actors = const [],
    this.directors = const [],
    this.writers = const [],
    this.countries = const [],
    this.episodeTotal,
    this.relatedTitles = const [],
    this.relatedSeasons = const [],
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
  final List<RelatedSeasonRef> relatedSeasons;
  final String? showtimes;
  final String? notify;
  final List<String> alternativeNames;
  final String? awards;
  final int? viewCount;
  final bool supportsDownload;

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
    final rawRelatedSeasons =
        (json['relatedSeasons'] as List<dynamic>?) ?? const [];
    final rawAltNames =
        (json['alternativeNames'] as List<dynamic>?) ?? const [];
    final parsedSeasons = rawSeasons
        .map((item) => SeasonItem.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
    final parsedEpisodes = rawEpisodes
        .map((item) => EpisodeItem.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
    final allParsedEpisodes = parsedEpisodes.isNotEmpty
        ? parsedEpisodes
        : parsedSeasons.expand((s) => s.episodes).toList(growable: false);
    final supportsDownload = json['supportsDownload'] as bool? ??
        allParsedEpisodes.any((e) => e.supportsDownload);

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
      posterAspect: summary.posterAspect,
      playbackMode: summary.playbackMode,
      supportsDownload: supportsDownload,
      seoMeta: rawSeoMeta,
      seasons: parsedSeasons,
      episodes: parsedEpisodes,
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
      relatedSeasons: rawRelatedSeasons
          .whereType<Map>()
          .map(
            (item) => RelatedSeasonRef.fromJson(
              item is Map<String, dynamic>
                  ? item
                  : Map<String, dynamic>.from(item),
            ),
          )
          .where((season) => season.slug.isNotEmpty)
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
        'supportsDownload': supportsDownload,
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
        if (relatedSeasons.isNotEmpty)
          'relatedSeasons':
              relatedSeasons.map((s) => s.toJson()).toList(growable: false),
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
    this.cardAspect,
  });

  final String key;
  final String title;
  final List<TitleSummary> items;
  final String? cardAspect;

  bool get isLandscapeRail => cardAspect == 'landscape';

  factory HomeRail.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];
    return HomeRail(
      key: json['key'] as String,
      title: json['title'] as String,
      cardAspect: json['cardAspect']?.toString(),
      items: rawItems
          .map((item) => TitleSummary.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'title': title,
        if (cardAspect != null) 'cardAspect': cardAspect,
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
    this.backdropUrl,
    this.posterAspect,
  });

  final String episodeId;
  final String titleId;
  final String titleSlug;
  final String episodeSlug;
  final String title;
  final String episodeTitle;
  final String? posterUrl;
  final String? backdropUrl;
  final String? posterAspect;
  final int positionSeconds;
  final int durationSeconds;
  final bool completed;
  final DateTime updatedAt;

  double get progressRatio {
    if (durationSeconds <= 0) return 0;
    return (positionSeconds / durationSeconds).clamp(0.0, 1.0);
  }

  String get displayTitle {
    final trimmed = title.trim();
    if (trimmed.isNotEmpty) return trimmed;
    var raw = titleSlug.trim();
    raw = raw.replaceFirst(RegExp(r'^[a-z0-9]+:(?:[a-z0-9]+~)*', caseSensitive: false), '');
    raw = raw.replaceAll(RegExp(r'[-_]+'), ' ').trim();
    if (raw.isEmpty || RegExp(r'^\d+$').hasMatch(raw)) {
      return 'Phim đã xem';
    }
    return raw
        .split(RegExp(r'\s+'))
        .map((w) => w.isEmpty ? '' : '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
  }

  String get displayEpisodeTitle {
    var raw = episodeTitle.trim();
    if (raw.isEmpty) {
      final slugMatch = RegExp(r'(?:^|[-_:])(?:ep|tap)[-_]?0*(\d+)$', caseSensitive: false)
          .firstMatch(episodeSlug.trim());
      if (slugMatch != null) {
        return 'Tập ${int.tryParse(slugMatch.group(1)!) ?? 1}';
      }
      return 'Full';
    }
    final epNumMatch = RegExp(
      r'(?:更新至\s*)?第\s*0*(\d+)\s*[集话期章回]',
      caseSensitive: false,
    ).firstMatch(raw);
    if (epNumMatch != null) {
      return 'Tập ${int.tryParse(epNumMatch.group(1)!) ?? 1}';
    }
    raw = raw
        .replaceAll(RegExp(r'(?:全集|已?完结|大结局|正片)'), 'Full')
        .replaceAll(RegExp(r'HD\s*中字|中文字幕|中字', caseSensitive: false), 'HD')
        .replaceAll(RegExp(r'HD\s*国语', caseSensitive: false), 'HD · Tiếng Trung')
        .replaceAll(RegExp(r'国语|汉语普通话|普通话', caseSensitive: false), 'Tiếng Trung')
        .replaceAll('粤语', 'Tiếng Quảng Đông')
        .replaceAll(RegExp(r'蓝光|超清'), 'FHD')
        .replaceAll('高清', 'HD')
        .replaceAll(RegExp(r'抢先版?|完整版'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return raw.isEmpty ? 'Full' : raw;
  }

  ContinueWatchingItem copyWith({
    String? episodeId,
    String? titleId,
    String? titleSlug,
    String? episodeSlug,
    String? title,
    String? episodeTitle,
    String? posterUrl,
    String? backdropUrl,
    String? posterAspect,
    int? positionSeconds,
    int? durationSeconds,
    bool? completed,
    DateTime? updatedAt,
  }) {
    return ContinueWatchingItem(
      episodeId: episodeId ?? this.episodeId,
      titleId: titleId ?? this.titleId,
      titleSlug: titleSlug ?? this.titleSlug,
      episodeSlug: episodeSlug ?? this.episodeSlug,
      title: title ?? this.title,
      episodeTitle: episodeTitle ?? this.episodeTitle,
      posterUrl: posterUrl ?? this.posterUrl,
      backdropUrl: backdropUrl ?? this.backdropUrl,
      posterAspect: posterAspect ?? this.posterAspect,
      positionSeconds: positionSeconds ?? this.positionSeconds,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      completed: completed ?? this.completed,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  factory ContinueWatchingItem.fromJson(Map<String, dynamic> json) {
    return ContinueWatchingItem(
      episodeId: json['episodeId'] as String? ?? json['episode_id'] as String? ?? '',
      titleId: json['titleId'] as String? ?? json['title_id'] as String? ?? '',
      titleSlug: json['titleSlug'] as String? ?? json['title_slug'] as String? ?? '',
      episodeSlug: json['episodeSlug'] as String? ?? json['episode_slug'] as String? ?? '',
      title: json['title'] as String? ?? json['title_name'] as String? ?? '',
      episodeTitle: json['episodeTitle'] as String? ?? json['episode_title'] as String? ?? '',
      posterUrl: json['posterUrl'] as String? ?? json['poster_url'] as String?,
      backdropUrl:
          json['backdropUrl'] as String? ?? json['backdrop_url'] as String?,
      posterAspect:
          json['posterAspect'] as String? ?? json['poster_aspect'] as String?,
      positionSeconds:
          (json['positionSeconds'] as num? ?? json['position_seconds'] as num?)
                  ?.toInt() ??
              0,
      durationSeconds:
          (json['durationSeconds'] as num? ?? json['duration_seconds'] as num?)
                  ?.toInt() ??
              0,
      completed: (json['completed'] as bool?) ?? false,
      updatedAt: DateTime.tryParse(
            json['updatedAt'] as String? ?? json['updated_at'] as String? ?? '',
          ) ??
          DateTime.now().toUtc(),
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
        if (backdropUrl != null && backdropUrl!.isNotEmpty)
          'backdropUrl': backdropUrl,
        if (posterAspect != null && posterAspect!.isNotEmpty)
          'posterAspect': posterAspect,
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

class RandomTitleResponse {
  const RandomTitleResponse({
    this.item,
    this.mood,
    this.totalCandidates = 0,
  });

  final TitleSummary? item;
  final String? mood;
  final int totalCandidates;

  factory RandomTitleResponse.fromJson(Map<String, dynamic> json) {
    final rawItem = json['item'];
    TitleSummary? parsedItem;
    if (rawItem is Map<String, dynamic>) {
      parsedItem = TitleSummary.fromJson(rawItem);
    } else if (rawItem is Map) {
      parsedItem = TitleSummary.fromJson(Map<String, dynamic>.from(rawItem));
    }
    final rawMood = json['mood']?.toString().trim();
    return RandomTitleResponse(
      item: parsedItem,
      mood: (rawMood != null && rawMood.isNotEmpty) ? rawMood : null,
      totalCandidates: (json['totalCandidates'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'item': item?.toJson(),
        'mood': mood,
        'totalCandidates': totalCandidates,
      };
}

class PersonFilmography {
  const PersonFilmography({
    required this.name,
    this.roles = const [],
    this.totalTitles = 0,
    this.directed = const [],
    this.written = const [],
    this.acted = const [],
    this.items = const [],
  });

  final String name;
  final List<String> roles;
  final int totalTitles;
  final List<TitleSummary> directed;
  final List<TitleSummary> written;
  final List<TitleSummary> acted;
  final List<TitleSummary> items;

  static List<TitleSummary> _parseTitles(Object? raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map(
          (entry) => TitleSummary.fromJson(
            entry is Map<String, dynamic>
                ? entry
                : Map<String, dynamic>.from(entry),
          ),
        )
        .toList(growable: false);
  }

  factory PersonFilmography.fromJson(Map<String, dynamic> json) {
    final rawRoles = (json['roles'] as List<dynamic>?) ?? const [];
    final parsedItems = _parseTitles(json['items']);
    return PersonFilmography(
      name: (json['name'] ?? '').toString().trim(),
      roles: rawRoles
          .map((r) => r.toString().trim())
          .where((r) => r.isNotEmpty)
          .toList(growable: false),
      totalTitles: (json['totalTitles'] as num?)?.toInt() ?? parsedItems.length,
      directed: _parseTitles(json['directed']),
      written: _parseTitles(json['written']),
      acted: _parseTitles(json['acted']),
      items: parsedItems,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'roles': roles,
        'totalTitles': totalTitles,
        'directed': directed.map((t) => t.toJson()).toList(growable: false),
        'written': written.map((t) => t.toJson()).toList(growable: false),
        'acted': acted.map((t) => t.toJson()).toList(growable: false),
        'items': items.map((t) => t.toJson()).toList(growable: false),
      };
}

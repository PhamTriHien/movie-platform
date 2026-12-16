import 'title_models.dart';

class SyncTombstone {
  const SyncTombstone({
    required this.entityType,
    this.profileId = 'default',
    required this.entityId,
    required this.deletedAt,
  });

  static const String typeWatchProgress = 'watch_progress';
  static const String typeWatchlist = 'watchlist';
  static const String typeSearchHistory = 'search_history';
  static const String typeViewerProfile = 'viewer_profile';

  final String entityType;
  final String profileId;
  final String entityId;
  final DateTime deletedAt;

  factory SyncTombstone.fromJson(Map<String, dynamic> json) {
    return SyncTombstone(
      entityType: json['entityType']?.toString() ??
          json['entity_type']?.toString() ??
          '',
      profileId: json['profileId']?.toString() ??
          json['profile_id']?.toString() ??
          'default',
      entityId: json['entityId']?.toString() ??
          json['entity_id']?.toString() ??
          '',
      deletedAt: DateTime.tryParse(
            json['deletedAt']?.toString() ??
                json['deleted_at']?.toString() ??
                '',
          )?.toUtc() ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }

  Map<String, dynamic> toJson() => {
        'entityType': entityType,
        'profileId': profileId,
        'entityId': entityId,
        'deletedAt': deletedAt.toUtc().toIso8601String(),
      };
}

class TimestampedWatchlistItem {
  const TimestampedWatchlistItem({
    required this.title,
    required this.savedAt,
    this.hasExplicitTimestamp = true,
  });

  final TitleSummary title;
  final DateTime savedAt;
  final bool hasExplicitTimestamp;
}

class TimestampedSearchHistoryItem {
  const TimestampedSearchHistoryItem({
    required this.query,
    required this.searchedAt,
    this.hasExplicitTimestamp = true,
  });

  final String query;
  final DateTime searchedAt;
  final bool hasExplicitTimestamp;
}

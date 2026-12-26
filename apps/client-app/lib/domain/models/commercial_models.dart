import 'title_models.dart';

class ContentReportItem {
  const ContentReportItem({
    required this.id,
    required this.reportType,
    required this.status,
    required this.reason,
    required this.details,
    required this.createdAt,
    required this.updatedAt,
    this.titleSlug,
    this.episodeId,
    this.targetId,
    this.reporterUserId,
    this.reporterEmail,
    this.resolutionNote,
    this.resolvedBy,
  });

  final String id;
  final String reportType;
  final String status;
  final String? titleSlug;
  final String? episodeId;
  final String? targetId;
  final String? reporterUserId;
  final String? reporterEmail;
  final String reason;
  final String details;
  final String? resolutionNote;
  final String? resolvedBy;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory ContentReportItem.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    return ContentReportItem(
      id: json['id']?.toString() ?? '',
      reportType: json['reportType']?.toString() ?? 'support',
      status: json['status']?.toString() ?? 'open',
      titleSlug: json['titleSlug']?.toString(),
      episodeId: json['episodeId']?.toString(),
      targetId: json['targetId']?.toString(),
      reporterUserId: json['reporterUserId']?.toString(),
      reporterEmail: json['reporterEmail']?.toString(),
      reason: json['reason']?.toString() ?? '',
      details: json['details']?.toString() ?? '',
      resolutionNote: json['resolutionNote']?.toString(),
      resolvedBy: json['resolvedBy']?.toString(),
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ?? now,
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? '') ?? now,
    );
  }
}

class AdminReportsResponse {
  const AdminReportsResponse({
    required this.items,
    required this.total,
    required this.page,
    required this.limit,
  });

  final List<ContentReportItem> items;
  final int total;
  final int page;
  final int limit;

  bool get hasMore => items.length < total;

  factory AdminReportsResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];
    return AdminReportsResponse(
      items: rawItems
          .whereType<Map<String, dynamic>>()
          .map(ContentReportItem.fromJson)
          .toList(growable: false),
      total: (json['total'] as num?)?.toInt() ?? rawItems.length,
      page: (json['page'] as num?)?.toInt() ?? 1,
      limit: (json['limit'] as num?)?.toInt() ?? 30,
    );
  }
}

class ResolveReportResult {
  const ResolveReportResult({
    required this.report,
    required this.deletedTarget,
  });

  final ContentReportItem report;
  final bool deletedTarget;

  factory ResolveReportResult.fromJson(Map<String, dynamic> json) {
    return ResolveReportResult(
      report: ContentReportItem.fromJson(
        (json['report'] as Map<String, dynamic>?) ?? const <String, dynamic>{},
      ),
      deletedTarget: (json['deletedTarget'] as bool?) ?? false,
    );
  }
}

class AdminAuditLogItem {
  const AdminAuditLogItem({
    required this.id,
    required this.adminUserId,
    required this.action,
    required this.entityType,
    this.entityId,
    this.metadata = const {},
    required this.createdAt,
  });

  final String id;
  final String adminUserId;
  final String action;
  final String entityType;
  final String? entityId;
  final Map<String, dynamic> metadata;
  final DateTime createdAt;

  factory AdminAuditLogItem.fromJson(Map<String, dynamic> json) {
    final rawMeta = json['metadata'];
    return AdminAuditLogItem(
      id: json['id']?.toString() ?? '',
      adminUserId: json['adminUserId']?.toString() ?? '',
      action: json['action']?.toString() ?? '',
      entityType: json['entityType']?.toString() ?? '',
      entityId: json['entityId']?.toString(),
      metadata: rawMeta is Map<String, dynamic>
          ? rawMeta
          : const <String, dynamic>{},
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now(),
    );
  }
}

class AppNotificationItem {
  const AppNotificationItem({
    required this.id,
    required this.category,
    required this.title,
    required this.body,
    this.actionUrl,
    required this.isRead,
    required this.createdAt,
  });

  final String id;
  final String category;
  final String title;
  final String body;
  final String? actionUrl;
  final bool isRead;
  final DateTime createdAt;

  AppNotificationItem copyWith({bool? isRead}) {
    return AppNotificationItem(
      id: id,
      category: category,
      title: title,
      body: body,
      actionUrl: actionUrl,
      isRead: isRead ?? this.isRead,
      createdAt: createdAt,
    );
  }

  factory AppNotificationItem.fromJson(Map<String, dynamic> json) {
    return AppNotificationItem(
      id: json['id']?.toString() ?? '',
      category: json['category']?.toString() ?? 'system',
      title: json['title']?.toString() ?? '',
      body: json['body']?.toString() ?? '',
      actionUrl: json['actionUrl']?.toString(),
      isRead: (json['isRead'] as bool?) ?? false,
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now(),
    );
  }
}

class NotificationsResponse {
  const NotificationsResponse({
    required this.items,
    required this.unreadCount,
  });

  final List<AppNotificationItem> items;
  final int unreadCount;

  factory NotificationsResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];
    final parsed = rawItems
        .whereType<Map<String, dynamic>>()
        .map(AppNotificationItem.fromJson)
        .toList(growable: false);
    return NotificationsResponse(
      items: parsed,
      unreadCount: (json['unreadCount'] as num?)?.toInt() ??
          parsed.where((e) => !e.isRead).length,
    );
  }
}

class UpcomingMonthOption {
  const UpcomingMonthOption({
    required this.key,
    required this.year,
    this.month,
    required this.label,
    required this.count,
  });

  final String key;
  final int year;
  final int? month;
  final String label;
  final int count;

  factory UpcomingMonthOption.fromJson(Map<String, dynamic> json) {
    return UpcomingMonthOption(
      key: json['key']?.toString() ?? '',
      year: (json['year'] as num?)?.toInt() ?? 0,
      month: (json['month'] as num?)?.toInt(),
      label: json['label']?.toString() ?? '',
      count: (json['count'] as num?)?.toInt() ?? 0,
    );
  }
}

class UpcomingMonthGroup {
  const UpcomingMonthGroup({
    required this.key,
    required this.year,
    this.month,
    required this.label,
    required this.count,
    required this.items,
  });

  final String key;
  final int year;
  final int? month;
  final String label;
  final int count;
  final List<TitleSummary> items;

  factory UpcomingMonthGroup.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];
    final parsedItems = rawItems
        .whereType<Map<String, dynamic>>()
        .map(TitleSummary.fromJson)
        .toList(growable: false);
    return UpcomingMonthGroup(
      key: json['key']?.toString() ?? '',
      year: (json['year'] as num?)?.toInt() ?? 0,
      month: (json['month'] as num?)?.toInt(),
      label: json['label']?.toString() ?? '',
      count: (json['count'] as num?)?.toInt() ?? parsedItems.length,
      items: parsedItems,
    );
  }
}

class UpcomingCatalogResponse {
  const UpcomingCatalogResponse({
    required this.items,
    required this.total,
    required this.page,
    required this.limit,
    this.groups = const [],
    this.availableYears = const [],
    this.availableMonths = const [],
  });

  final List<TitleSummary> items;
  final int total;
  final int page;
  final int limit;
  final List<UpcomingMonthGroup> groups;
  final List<int> availableYears;
  final List<UpcomingMonthOption> availableMonths;

  factory UpcomingCatalogResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];
    final rawGroups = (json['groups'] as List<dynamic>?) ?? const [];
    final rawYears = (json['availableYears'] as List<dynamic>?) ?? const [];
    final rawMonths = (json['availableMonths'] as List<dynamic>?) ?? const [];

    final parsedItems = rawItems
        .whereType<Map<String, dynamic>>()
        .map(TitleSummary.fromJson)
        .toList(growable: false);
    final parsedGroups = rawGroups
        .whereType<Map<String, dynamic>>()
        .map(UpcomingMonthGroup.fromJson)
        .toList(growable: false);

    return UpcomingCatalogResponse(
      items: parsedItems,
      total: (json['total'] as num?)?.toInt() ?? parsedItems.length,
      page: (json['page'] as num?)?.toInt() ?? 1,
      limit: (json['limit'] as num?)?.toInt() ?? 60,
      groups: parsedGroups,
      availableYears: rawYears
          .whereType<num>()
          .map((e) => e.toInt())
          .toList(growable: false),
      availableMonths: rawMonths
          .whereType<Map<String, dynamic>>()
          .map(UpcomingMonthOption.fromJson)
          .toList(growable: false),
    );
  }
}

class ScheduleDayGroup {
  const ScheduleDayGroup({
    required this.date,
    required this.dayLabel,
    required this.items,
  });

  final String date;
  final String dayLabel;
  final List<TitleSummary> items;

  factory ScheduleDayGroup.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];
    return ScheduleDayGroup(
      date: json['date']?.toString() ?? '',
      dayLabel: json['dayLabel']?.toString() ?? '',
      items: rawItems
          .whereType<Map<String, dynamic>>()
          .map(TitleSummary.fromJson)
          .toList(growable: false),
    );
  }
}

class ReleaseScheduleResponse {
  const ReleaseScheduleResponse({
    required this.generatedAt,
    required this.days,
    this.upcomingGroups = const [],
    this.upcomingTotal = 0,
    this.availableYears = const [],
    this.availableMonths = const [],
  });

  final DateTime generatedAt;
  final List<ScheduleDayGroup> days;
  final List<UpcomingMonthGroup> upcomingGroups;
  final int upcomingTotal;
  final List<int> availableYears;
  final List<UpcomingMonthOption> availableMonths;

  factory ReleaseScheduleResponse.fromJson(Map<String, dynamic> json) {
    final rawDays = (json['days'] as List<dynamic>?) ?? const [];
    final rawUpcomingGroups =
        (json['upcomingGroups'] as List<dynamic>?) ?? const [];
    final rawYears = (json['availableYears'] as List<dynamic>?) ?? const [];
    final rawMonths = (json['availableMonths'] as List<dynamic>?) ?? const [];

    final parsedGroups = rawUpcomingGroups
        .whereType<Map<String, dynamic>>()
        .map(UpcomingMonthGroup.fromJson)
        .toList(growable: false);
    final computedTotal =
        parsedGroups.fold<int>(0, (sum, group) => sum + group.count);

    return ReleaseScheduleResponse(
      generatedAt: DateTime.tryParse(json['generatedAt']?.toString() ?? '') ??
          DateTime.now(),
      days: rawDays
          .whereType<Map<String, dynamic>>()
          .map(ScheduleDayGroup.fromJson)
          .toList(growable: false),
      upcomingGroups: parsedGroups,
      upcomingTotal:
          (json['upcomingTotal'] as num?)?.toInt() ?? computedTotal,
      availableYears: rawYears
          .whereType<num>()
          .map((e) => e.toInt())
          .toList(growable: false),
      availableMonths: rawMonths
          .whereType<Map<String, dynamic>>()
          .map(UpcomingMonthOption.fromJson)
          .toList(growable: false),
    );
  }
}

class WatchPartyParticipant {
  const WatchPartyParticipant({
    String? id,
    String? clientId,
    String? name,
    String? displayName,
    required this.isHost,
    this.joinedAt,
  })  : clientId = clientId ?? id ?? '',
        id = id ?? clientId ?? '',
        displayName = displayName ?? name ?? 'Khách',
        name = name ?? displayName ?? 'Khách';

  final String id;
  final String clientId;
  final String name;
  final String displayName;
  final bool isHost;
  final DateTime? joinedAt;

  factory WatchPartyParticipant.fromJson(Map<String, dynamic> json) {
    final resolvedId =
        (json['clientId'] ?? json['id'])?.toString().trim() ?? '';
    final rawName =
        (json['displayName'] ?? json['name'])?.toString().trim() ?? '';
    final resolvedName = rawName.isNotEmpty ? rawName : 'Khách';
    final rawJoined = json['joinedAt']?.toString();
    return WatchPartyParticipant(
      id: resolvedId,
      clientId: resolvedId,
      name: resolvedName,
      displayName: resolvedName,
      isHost: (json['isHost'] as bool?) ?? false,
      joinedAt: rawJoined != null ? DateTime.tryParse(rawJoined) : null,
    );
  }
}

class WatchPartyReaction {
  const WatchPartyReaction({
    required this.id,
    required this.emoji,
    this.clientId = '',
    this.displayName = 'Khán giả',
    this.serverTimeMs = 0,
  });

  static const List<String> allowedEmojis = [
    '🔥',
    '😂',
    '😮',
    '❤️',
    '👏',
    '😢',
    '🍿',
    '⚡',
  ];

  final String id;
  final String emoji;
  final String clientId;
  final String displayName;
  final int serverTimeMs;

  factory WatchPartyReaction.fromJson(Map<String, dynamic> json) {
    final clientId = json['clientId']?.toString() ?? '';
    final emoji = json['emoji']?.toString().trim() ?? '';
    final serverTimeMs = (json['serverTimeMs'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch;
    final rawName = json['displayName']?.toString().trim() ?? '';
    return WatchPartyReaction(
      id: '$clientId-$serverTimeMs-$emoji',
      emoji: emoji,
      clientId: clientId,
      displayName: rawName.isNotEmpty ? rawName : 'Khán giả',
      serverTimeMs: serverTimeMs,
    );
  }
}

class WatchPartyChatMessage {
  const WatchPartyChatMessage({
    required this.id,
    required this.senderName,
    required this.text,
    required this.createdAt,
  });

  final String id;
  final String senderName;
  final String text;
  final DateTime createdAt;

  factory WatchPartyChatMessage.fromJson(Map<String, dynamic> json) {
    return WatchPartyChatMessage(
      id: json['id']?.toString() ?? '',
      senderName: json['senderName']?.toString() ?? 'Khán giả',
      text: json['text']?.toString() ?? '',
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now(),
    );
  }
}

class WatchPartyStateSnapshot {
  const WatchPartyStateSnapshot({
    required this.playing,
    required this.positionSeconds,
    this.playbackRate = 1.0,
    required this.episodeId,
    this.updatedBy,
    this.serverTimeMs,
  });

  final bool playing;
  final double positionSeconds;
  final double playbackRate;
  final String episodeId;
  final String? updatedBy;
  final int? serverTimeMs;

  bool get isPlaying => playing;

  factory WatchPartyStateSnapshot.fromJson(
    Map<String, dynamic> json, {
    int? fallbackServerTimeMs,
  }) {
    return WatchPartyStateSnapshot(
      playing:
          (json['isPlaying'] as bool?) ?? (json['playing'] as bool?) ?? false,
      positionSeconds: (json['positionSeconds'] as num?)?.toDouble() ?? 0.0,
      playbackRate: (json['playbackRate'] as num?)?.toDouble() ?? 1.0,
      episodeId: json['episodeId']?.toString() ?? '',
      updatedBy: json['updatedBy']?.toString(),
      serverTimeMs:
          (json['serverTimeMs'] as num?)?.toInt() ?? fallbackServerTimeMs,
    );
  }
}

class WatchPartyRoom {
  const WatchPartyRoom({
    required this.code,
    required this.titleSlug,
    required this.titleName,
    required this.episodeId,
    this.episodeNumber,
    required this.hostName,
    this.hostToken,
    required this.participantCount,
    required this.participants,
    required this.state,
    required this.messages,
    this.serverTimeMs,
  });

  final String code;
  final String titleSlug;
  final String titleName;
  final String episodeId;
  final int? episodeNumber;
  final String hostName;
  final String? hostToken;
  final int participantCount;
  final List<WatchPartyParticipant> participants;
  final WatchPartyStateSnapshot state;
  final List<WatchPartyChatMessage> messages;
  final int? serverTimeMs;

  factory WatchPartyRoom.fromJson(Map<String, dynamic> json) {
    final rawParticipants =
        (json['participants'] as List<dynamic>?) ?? const [];
    final rawMessages = (json['messages'] as List<dynamic>?) ?? const [];
    final parsedParticipants = rawParticipants
        .whereType<Map>()
        .map((e) => WatchPartyParticipant.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false);
    final parsedMessages = rawMessages
        .whereType<Map>()
        .map((e) => WatchPartyChatMessage.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false);
    final topServerTimeMs = (json['serverTimeMs'] as num?)?.toInt();
    final rawState = json['state'];
    final stateMap = rawState is Map
        ? Map<String, dynamic>.from(rawState)
        : const <String, dynamic>{};

    return WatchPartyRoom(
      code: json['code']?.toString() ?? '',
      titleSlug: json['titleSlug']?.toString() ?? '',
      titleName: json['titleName']?.toString() ?? '',
      episodeId: json['episodeId']?.toString() ?? '',
      episodeNumber: (json['episodeNumber'] as num?)?.toInt(),
      hostName: json['hostName']?.toString() ?? 'Chủ phòng',
      hostToken: json['hostToken']?.toString(),
      participantCount:
          (json['participantCount'] as num?)?.toInt() ?? parsedParticipants.length,
      participants: parsedParticipants,
      state: WatchPartyStateSnapshot.fromJson(
        stateMap,
        fallbackServerTimeMs: topServerTimeMs,
      ),
      messages: parsedMessages,
      serverTimeMs: topServerTimeMs,
    );
  }
}

class WatchPartyWsEvent {
  const WatchPartyWsEvent({
    required this.type,
    this.selfClientId,
    this.selfIsHost,
    this.room,
    this.participantCount,
    this.participants,
    this.state,
    this.message,
    this.errorMessage,
    this.isHost,
    this.serverTimeMs,
    this.hostToken,
    this.newHostClientId,
    this.newHostName,
    this.reason,
    this.reaction,
    this.reconnectAttempt,
    this.reconnectDelaySeconds,
  });

  final String type;
  final String? selfClientId;
  final bool? selfIsHost;
  final WatchPartyRoom? room;
  final int? participantCount;
  final List<WatchPartyParticipant>? participants;
  final WatchPartyStateSnapshot? state;
  final WatchPartyChatMessage? message;
  final String? errorMessage;
  final bool? isHost;
  final int? serverTimeMs;
  final String? hostToken;
  final String? newHostClientId;
  final String? newHostName;
  final String? reason;
  final WatchPartyReaction? reaction;
  final int? reconnectAttempt;
  final int? reconnectDelaySeconds;

  factory WatchPartyWsEvent.fromJson(Map<String, dynamic> json) {
    final type = json['type']?.toString() ?? '';
    final rawParticipants = json['participants'] as List<dynamic>?;
    final rawRoom = json['room'];
    final rawState = json['state'];
    final rawMessage = json['message'];
    final topServerTimeMs = (json['serverTimeMs'] as num?)?.toInt();
    WatchPartyStateSnapshot? parsedState;
    if (rawState is Map) {
      parsedState = WatchPartyStateSnapshot.fromJson(
        Map<String, dynamic>.from(rawState),
        fallbackServerTimeMs: topServerTimeMs,
      );
    } else if (type == 'state_sync' &&
        (json.containsKey('positionSeconds') ||
            json.containsKey('playing') ||
            json.containsKey('isPlaying'))) {
      parsedState = WatchPartyStateSnapshot.fromJson(
        json,
        fallbackServerTimeMs: topServerTimeMs,
      );
    }

    return WatchPartyWsEvent(
      type: type,
      selfClientId: json['selfClientId']?.toString(),
      selfIsHost: json['selfIsHost'] as bool?,
      room: rawRoom is Map
          ? WatchPartyRoom.fromJson(Map<String, dynamic>.from(rawRoom))
          : null,
      participantCount: (json['participantCount'] as num?)?.toInt(),
      participants: rawParticipants
          ?.whereType<Map>()
          .map(
            (e) => WatchPartyParticipant.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(growable: false),
      state: parsedState,
      message: rawMessage is Map
          ? WatchPartyChatMessage.fromJson(Map<String, dynamic>.from(rawMessage))
          : null,
      errorMessage: rawMessage is String ? rawMessage : null,
      isHost: json['isHost'] as bool?,
      serverTimeMs: topServerTimeMs,
      hostToken: json['hostToken']?.toString(),
      newHostClientId: json['newHostClientId']?.toString(),
      newHostName: json['newHostName']?.toString(),
      reason: json['reason']?.toString(),
      reaction: type == 'reaction' ? WatchPartyReaction.fromJson(json) : null,
      reconnectAttempt: (json['attempt'] as num?)?.toInt() ??
          (json['reconnectAttempt'] as num?)?.toInt(),
      reconnectDelaySeconds: (json['delaySeconds'] as num?)?.toInt() ??
          (json['reconnectDelaySeconds'] as num?)?.toInt(),
    );
  }
}

class TelemetrySourceMetric {
  const TelemetrySourceMetric({
    required this.source,
    required this.starts,
    required this.errors,
    required this.rebuffers,
  });

  final String source;
  final int starts;
  final int errors;
  final int rebuffers;

  factory TelemetrySourceMetric.fromJson(Map<String, dynamic> json) {
    return TelemetrySourceMetric(
      source: json['source']?.toString() ?? '',
      starts: (json['starts'] as num?)?.toInt() ?? 0,
      errors: (json['errors'] as num?)?.toInt() ?? 0,
      rebuffers: (json['rebuffers'] as num?)?.toInt() ?? 0,
    );
  }
}

class TelemetryAdminSummary {
  const TelemetryAdminSummary({
    this.windowDays = 7,
    required this.totalEvents,
    required this.startupCount,
    this.avgStartupMs,
    required this.rebufferCount,
    required this.errorCount,
    required this.completeCount,
    required this.errorRatePercent,
    required this.paywallViews,
    required this.checkoutStarts,
    required this.openReportsCount,
    required this.activeWatchPartyRooms,
    required this.watchPartyParticipants,
    required this.activeVouchersCount,
    required this.activeRentalsCount,
    this.bySource = const [],
  });

  final int windowDays;
  final int totalEvents;
  final int startupCount;
  final int? avgStartupMs;
  final int rebufferCount;
  final int errorCount;
  final int completeCount;
  final double errorRatePercent;
  final int paywallViews;
  final int checkoutStarts;
  final int openReportsCount;
  final int activeWatchPartyRooms;
  final int watchPartyParticipants;
  final int activeVouchersCount;
  final int activeRentalsCount;
  final List<TelemetrySourceMetric> bySource;

  factory TelemetryAdminSummary.fromJson(Map<String, dynamic> json) {
    final rawBySource = (json['bySource'] as List<dynamic>?) ?? const [];
    return TelemetryAdminSummary(
      windowDays: (json['windowDays'] as num?)?.toInt() ?? 7,
      totalEvents: (json['totalEvents'] as num?)?.toInt() ?? 0,
      startupCount: (json['startupCount'] as num?)?.toInt() ?? 0,
      avgStartupMs: (json['avgStartupMs'] as num?)?.toInt(),
      rebufferCount: (json['rebufferCount'] as num?)?.toInt() ?? 0,
      errorCount: (json['errorCount'] as num?)?.toInt() ?? 0,
      completeCount: (json['completeCount'] as num?)?.toInt() ?? 0,
      errorRatePercent: (json['errorRatePercent'] as num?)?.toDouble() ?? 0.0,
      paywallViews: (json['paywallViews'] as num?)?.toInt() ?? 0,
      checkoutStarts: (json['checkoutStarts'] as num?)?.toInt() ?? 0,
      openReportsCount: (json['openReportsCount'] as num?)?.toInt() ?? 0,
      activeWatchPartyRooms:
          (json['activeWatchPartyRooms'] as num?)?.toInt() ?? 0,
      watchPartyParticipants:
          (json['watchPartyParticipants'] as num?)?.toInt() ?? 0,
      activeVouchersCount: (json['activeVouchersCount'] as num?)?.toInt() ?? 0,
      activeRentalsCount: (json['activeRentalsCount'] as num?)?.toInt() ?? 0,
      bySource: rawBySource
          .whereType<Map<String, dynamic>>()
          .map(TelemetrySourceMetric.fromJson)
          .toList(growable: false),
    );
  }
}

class AdSlotItem {
  const AdSlotItem({
    required this.campaignId,
    required this.placement,
    required this.title,
    required this.mediaUrl,
    this.clickUrl,
    required this.durationSeconds,
    required this.skipAfterSeconds,
  });

  final String campaignId;
  final String placement;
  final String title;
  final String mediaUrl;
  final String? clickUrl;
  final int durationSeconds;
  final int skipAfterSeconds;

  factory AdSlotItem.fromJson(Map<String, dynamic> json) {
    return AdSlotItem(
      campaignId: json['campaignId']?.toString() ?? '',
      placement: json['placement']?.toString() ?? 'pre_roll',
      title: json['title']?.toString() ?? 'Quảng cáo',
      mediaUrl: json['mediaUrl']?.toString() ?? '',
      clickUrl: json['clickUrl']?.toString(),
      durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 15,
      skipAfterSeconds: (json['skipAfterSeconds'] as num?)?.toInt() ?? 5,
    );
  }
}

class AdScheduleResponse {
  const AdScheduleResponse({
    required this.adFree,
    this.reason,
    this.episodeId,
    this.slots = const [],
  });

  final bool adFree;
  final String? reason;
  final String? episodeId;
  final List<AdSlotItem> slots;

  factory AdScheduleResponse.fromJson(Map<String, dynamic> json) {
    final rawSlots = (json['slots'] as List<dynamic>?) ?? const [];
    return AdScheduleResponse(
      adFree: (json['adFree'] as bool?) ?? true,
      reason: json['reason']?.toString(),
      episodeId: json['episodeId']?.toString(),
      slots: rawSlots
          .whereType<Map<String, dynamic>>()
          .map(AdSlotItem.fromJson)
          .toList(growable: false),
    );
  }
}

class AdCampaignItem {
  const AdCampaignItem({
    required this.id,
    required this.name,
    required this.placement,
    required this.mediaUrl,
    this.clickUrl,
    required this.durationSeconds,
    required this.skipAfterSeconds,
    this.vastTagUrl,
    required this.isActive,
    this.impressionsCount = 0,
    this.completionsCount = 0,
    this.createdAt,
  });

  final String id;
  final String name;
  final String placement;
  final String mediaUrl;
  final String? clickUrl;
  final int durationSeconds;
  final int skipAfterSeconds;
  final String? vastTagUrl;
  final bool isActive;
  final int impressionsCount;
  final int completionsCount;
  final DateTime? createdAt;

  factory AdCampaignItem.fromJson(Map<String, dynamic> json) {
    return AdCampaignItem(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      placement: json['placement']?.toString() ?? 'pre_roll',
      mediaUrl: json['mediaUrl']?.toString() ?? '',
      clickUrl: json['clickUrl']?.toString(),
      durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 15,
      skipAfterSeconds: (json['skipAfterSeconds'] as num?)?.toInt() ?? 5,
      vastTagUrl: json['vastTagUrl']?.toString(),
      isActive: (json['isActive'] as bool?) ?? true,
      impressionsCount: (json['impressionsCount'] as num?)?.toInt() ?? 0,
      completionsCount: (json['completionsCount'] as num?)?.toInt() ?? 0,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'].toString())
          : null,
    );
  }
}

class TitleReminderItem {
  const TitleReminderItem({
    required this.id,
    required this.titleSlug,
    required this.titleName,
    this.posterUrl,
    this.releaseDate,
    this.releaseLabel,
    this.reminderType = 'upcoming_premiere',
    this.notifiedAt,
    required this.createdAt,
  });

  final String id;
  final String titleSlug;
  final String titleName;
  final String? posterUrl;
  final String? releaseDate;
  final String? releaseLabel;
  final String reminderType;
  final DateTime? notifiedAt;
  final DateTime createdAt;

  factory TitleReminderItem.fromJson(Map<String, dynamic> json) {
    return TitleReminderItem(
      id: json['id']?.toString() ?? '',
      titleSlug: json['titleSlug']?.toString() ??
          json['title_slug']?.toString() ??
          '',
      titleName: json['titleName']?.toString() ??
          json['title_name']?.toString() ??
          json['title']?.toString() ??
          '',
      posterUrl:
          json['posterUrl']?.toString() ?? json['poster_url']?.toString(),
      releaseDate:
          json['releaseDate']?.toString() ?? json['release_date']?.toString(),
      releaseLabel:
          json['releaseLabel']?.toString() ?? json['release_label']?.toString(),
      reminderType: json['reminderType']?.toString() ??
          json['reminder_type']?.toString() ??
          'upcoming_premiere',
      notifiedAt: DateTime.tryParse(
        (json['notifiedAt'] ?? json['notified_at'])?.toString() ?? '',
      ),
      createdAt: DateTime.tryParse(
            (json['createdAt'] ?? json['created_at'])?.toString() ?? '',
          ) ??
          DateTime.now(),
    );
  }
}

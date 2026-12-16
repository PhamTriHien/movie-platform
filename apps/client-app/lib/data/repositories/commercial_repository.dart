import '../../core/user_activity_bus.dart';
import '../../domain/models/commercial_models.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';

class CommercialRepository {
  CommercialRepository({
    required this._apiClient,
    required this._authSession,
    this.activityBus,
  });

  final ApiClient _apiClient;
  final AuthSessionPort _authSession;
  final UserActivityBus? activityBus;

  Future<ContentReportItem> createReport({
    required String reportType,
    String? titleSlug,
    String? episodeId,
    String? targetId,
    String? reporterEmail,
    required String reason,
    String details = '',
  }) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.postJson(
      '/v1/reports',
      headers: {
        'x-device-fingerprint': fingerprint,
      },
      body: {
        'reportType': reportType,
        if (titleSlug != null && titleSlug.isNotEmpty) 'titleSlug': titleSlug,
        if (episodeId != null && episodeId.isNotEmpty) 'episodeId': episodeId,
        if (targetId != null && targetId.isNotEmpty) 'targetId': targetId,
        if (reporterEmail != null && reporterEmail.trim().isNotEmpty)
          'reporterEmail': reporterEmail.trim(),
        'deviceFingerprint': fingerprint,
        'reason': reason.trim(),
        'details': details.trim(),
      },
    );
    return ContentReportItem.fromJson(json as Map<String, dynamic>);
  }

  Future<List<ContentReportItem>> fetchMyReports() async {
    final json = await _apiClient.getJson('/v1/reports/mine');
    final rawList = json is List
        ? json
        : (json is Map<String, dynamic> && json['items'] is List
            ? json['items'] as List<dynamic>
            : const <dynamic>[]);
    return rawList
        .whereType<Map<String, dynamic>>()
        .map(ContentReportItem.fromJson)
        .toList(growable: false);
  }

  Future<AdminReportsResponse> fetchAdminReports({
    String? status,
    String? reportType,
    int page = 1,
    int limit = 30,
  }) async {
    final json = await _apiClient.getJson(
      '/v1/reports/admin',
      queryParameters: {
        if (status != null && status.isNotEmpty) 'status': status,
        if (reportType != null && reportType.isNotEmpty)
          'reportType': reportType,
        'page': '$page',
        'limit': '$limit',
      },
    );
    return AdminReportsResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<ResolveReportResult> resolveAdminReport({
    required String reportId,
    required String status,
    String? resolutionNote,
    bool deleteTarget = false,
  }) async {
    final json = await _apiClient.patchJson(
      '/v1/reports/admin/${Uri.encodeComponent(reportId)}',
      body: {
        'status': status,
        if (resolutionNote != null && resolutionNote.trim().isNotEmpty)
          'resolutionNote': resolutionNote.trim(),
        if (deleteTarget) 'deleteTarget': true,
      },
    );
    return ResolveReportResult.fromJson(json as Map<String, dynamic>);
  }

  Future<List<AdminAuditLogItem>> fetchAdminAuditLogs({int limit = 40}) async {
    final json = await _apiClient.getJson(
      '/v1/reports/admin/audit-logs',
      queryParameters: {'limit': '$limit'},
    );
    final rawList = json is List
        ? json
        : (json is Map<String, dynamic> && json['items'] is List
            ? json['items'] as List<dynamic>
            : const <dynamic>[]);
    return rawList
        .whereType<Map<String, dynamic>>()
        .map(AdminAuditLogItem.fromJson)
        .toList(growable: false);
  }

  Future<NotificationsResponse> fetchNotifications({int limit = 30}) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.getJson(
      '/v1/notifications',
      queryParameters: {
        'deviceFingerprint': fingerprint,
        'limit': '$limit',
      },
      headers: {
        'x-device-fingerprint': fingerprint,
      },
    );
    return NotificationsResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<void> markNotificationRead(String notificationId) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    await _apiClient.patchJson(
      '/v1/notifications/${Uri.encodeComponent(notificationId)}/read',
      headers: {
        'x-device-fingerprint': fingerprint,
      },
      body: {'deviceFingerprint': fingerprint},
    );
    activityBus?.notifyNotificationsChanged();
  }

  Future<void> markAllNotificationsRead() async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    await _apiClient.postJson(
      '/v1/notifications/read-all',
      headers: {
        'x-device-fingerprint': fingerprint,
      },
      body: {'deviceFingerprint': fingerprint},
    );
    activityBus?.notifyNotificationsChanged();
  }

  Future<List<TitleReminderItem>> fetchReminders() async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.getJson(
      '/v1/notifications/reminders',
      queryParameters: {
        'deviceFingerprint': fingerprint,
      },
      headers: {
        'x-device-fingerprint': fingerprint,
      },
    );
    final rawList = json is List
        ? json
        : (json is Map<String, dynamic> && json['items'] is List
            ? json['items'] as List<dynamic>
            : const <dynamic>[]);
    return rawList
        .whereType<Map<String, dynamic>>()
        .map(TitleReminderItem.fromJson)
        .toList(growable: false);
  }

  Future<TitleReminderItem> setReminder({
    required String titleSlug,
    required String titleName,
    String? posterUrl,
    String? releaseDate,
    String? releaseLabel,
    String reminderType = 'upcoming_premiere',
  }) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.putJson(
      '/v1/notifications/reminders/${Uri.encodeComponent(titleSlug)}',
      headers: {
        'x-device-fingerprint': fingerprint,
      },
      body: {
        'deviceFingerprint': fingerprint,
        'titleName': titleName.trim(),
        if (posterUrl != null && posterUrl.trim().isNotEmpty)
          'posterUrl': posterUrl.trim(),
        if (releaseDate != null && releaseDate.trim().isNotEmpty)
          'releaseDate': releaseDate.trim(),
        if (releaseLabel != null && releaseLabel.trim().isNotEmpty)
          'releaseLabel': releaseLabel.trim(),
        'reminderType': reminderType,
      },
    );
    activityBus?.notifyNotificationsChanged();
    return TitleReminderItem.fromJson(json as Map<String, dynamic>);
  }

  Future<void> removeReminder(String titleSlug) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    await _apiClient.deleteJson(
      '/v1/notifications/reminders/${Uri.encodeComponent(titleSlug)}',
      queryParameters: {
        'deviceFingerprint': fingerprint,
      },
      headers: {
        'x-device-fingerprint': fingerprint,
      },
    );
    activityBus?.notifyNotificationsChanged();
  }

  Future<int> syncReminderAlerts() async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.postJson(
      '/v1/notifications/sync-alerts',
      headers: {
        'x-device-fingerprint': fingerprint,
      },
      body: {'deviceFingerprint': fingerprint},
    );
    if (json is Map<String, dynamic>) {
      final triggered = (json['triggeredCount'] as num?)?.toInt() ?? 0;
      if (triggered > 0) {
        activityBus?.notifyNotificationsChanged();
      }
      return triggered;
    }
    return 0;
  }

  Future<AppNotificationItem> broadcastAdminNotification({
    String category = 'system',
    required String title,
    required String body,
    String? actionUrl,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/notifications/admin/broadcast',
      body: {
        'category': category,
        'title': title.trim(),
        'body': body.trim(),
        if (actionUrl != null && actionUrl.trim().isNotEmpty)
          'actionUrl': actionUrl.trim(),
      },
    );
    return AppNotificationItem.fromJson(json as Map<String, dynamic>);
  }

  Future<void> recordTelemetryEvent({
    required String eventType,
    String? titleSlug,
    String? episodeId,
    String? sourceId,
    String? provider,
    int? durationMs,
    String? errorCode,
    Map<String, dynamic>? metadata,
  }) async {
    try {
      await _apiClient.postJson(
        '/v1/telemetry/events',
        body: {
          'eventType': eventType,
          if (titleSlug != null && titleSlug.isNotEmpty) 'titleSlug': titleSlug,
          if (episodeId != null && episodeId.isNotEmpty) 'episodeId': episodeId,
          if (sourceId != null && sourceId.isNotEmpty) 'sourceId': sourceId,
          if (provider != null && provider.isNotEmpty) 'provider': provider,
          'platform': _authSession.getPlatformName(),
          'durationMs': ?durationMs,
          if (errorCode != null && errorCode.isNotEmpty) 'errorCode': errorCode,
          if (metadata != null && metadata.isNotEmpty) 'metadata': metadata,
        },
      );
    } catch (_) {
      // Telemetry must never interrupt user playback or checkout flows.
    }
  }

  Future<TelemetryAdminSummary> fetchTelemetryAdminSummary({
    int days = 7,
  }) async {
    final json = await _apiClient.getJson(
      '/v1/telemetry/admin/summary',
      queryParameters: {'days': '$days'},
    );
    return TelemetryAdminSummary.fromJson(json as Map<String, dynamic>);
  }

  Future<AdScheduleResponse> fetchAdSchedule({
    String? titleSlug,
    String? episodeId,
  }) async {
    final json = await _apiClient.getJson(
      '/v1/ads/schedule',
      queryParameters: {
        if (titleSlug != null && titleSlug.isNotEmpty) 'titleSlug': titleSlug,
        if (episodeId != null && episodeId.isNotEmpty) 'episodeId': episodeId,
      },
    );
    return AdScheduleResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<void> recordAdImpression({
    required String campaignId,
    required String eventType,
    String? episodeId,
  }) async {
    try {
      await _apiClient.postJson(
        '/v1/ads/impression',
        body: {
          'campaignId': campaignId,
          'eventType': eventType,
          if (episodeId != null && episodeId.isNotEmpty) 'episodeId': episodeId,
          'platform': _authSession.getPlatformName(),
        },
      );
    } catch (_) {}
  }

  Future<List<AdCampaignItem>> fetchAdminAdCampaigns() async {
    final json = await _apiClient.getJson('/v1/ads/admin/campaigns');
    final rawList = json is List
        ? json
        : (json is Map<String, dynamic> && json['items'] is List
            ? json['items'] as List<dynamic>
            : const <dynamic>[]);
    return rawList
        .whereType<Map<String, dynamic>>()
        .map(AdCampaignItem.fromJson)
        .toList(growable: false);
  }

  Future<AdCampaignItem> createAdminAdCampaign({
    required String name,
    String placement = 'pre_roll',
    String mediaUrl = '',
    String? clickUrl,
    int durationSeconds = 15,
    int skipAfterSeconds = 5,
    String? vastTagUrl,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/ads/admin/campaigns',
      body: {
        'name': name.trim(),
        'placement': placement,
        'mediaUrl': mediaUrl.trim(),
        if (clickUrl != null && clickUrl.trim().isNotEmpty)
          'clickUrl': clickUrl.trim(),
        'durationSeconds': durationSeconds,
        'skipAfterSeconds': skipAfterSeconds,
        if (vastTagUrl != null && vastTagUrl.trim().isNotEmpty)
          'vastTagUrl': vastTagUrl.trim(),
      },
    );
    return AdCampaignItem.fromJson(json as Map<String, dynamic>);
  }

  Future<AdCampaignItem> updateAdminAdCampaign({
    required String campaignId,
    required bool isActive,
  }) async {
    final json = await _apiClient.patchJson(
      '/v1/ads/admin/campaigns/${Uri.encodeComponent(campaignId)}',
      body: {'isActive': isActive},
    );
    return AdCampaignItem.fromJson(json as Map<String, dynamic>);
  }
}

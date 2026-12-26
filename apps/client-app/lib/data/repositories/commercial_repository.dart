import '../../core/user_activity_bus.dart';
import '../../domain/models/commercial_models.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';

class AdminServiceCheck {
  const AdminServiceCheck({
    required this.configured,
    required this.ok,
    this.latencyMs,
  });

  final bool configured;
  final bool ok;
  final int? latencyMs;

  factory AdminServiceCheck.fromJson(Map<String, dynamic> json) {
    return AdminServiceCheck(
      configured: json['configured'] == true,
      ok: json['ok'] == true,
      latencyMs: (json['latencyMs'] as num?)?.toInt(),
    );
  }
}

class AdminProviderHealthItem {
  const AdminProviderHealthItem({
    required this.providerKey,
    required this.state,
    required this.failures,
    required this.successes,
    this.consecutiveFailures = 0,
    this.openUntil = 0,
    this.emaLatencyMs,
    this.priorityScore,
  });

  final String providerKey;
  final String state;
  final int failures;
  final int successes;
  final int consecutiveFailures;
  final int openUntil;
  final int? emaLatencyMs;
  final double? priorityScore;

  factory AdminProviderHealthItem.fromJson(Map<String, dynamic> json) {
    return AdminProviderHealthItem(
      providerKey: (json['providerKey'] ?? '').toString(),
      state: (json['state'] ?? 'closed').toString(),
      failures: (json['failures'] as num?)?.toInt() ?? 0,
      successes: (json['successes'] as num?)?.toInt() ?? 0,
      consecutiveFailures: (json['consecutiveFailures'] as num?)?.toInt() ?? 0,
      openUntil: (json['openUntil'] as num?)?.toInt() ?? 0,
      emaLatencyMs: (json['emaLatencyMs'] as num?)?.round(),
      priorityScore: (json['priorityScore'] as num?)?.toDouble(),
    );
  }
}

class AdminHttpMetrics {
  const AdminHttpMetrics({
    this.windowSeconds = 300,
    this.requests = 0,
    this.errors4xx = 0,
    this.errors5xx = 0,
    this.errorRate = 0.0,
    this.avgMs = 0.0,
    this.p50Ms = 0,
    this.p95Ms = 0,
    this.p99Ms = 0,
  });

  final int windowSeconds;
  final int requests;
  final int errors4xx;
  final int errors5xx;
  final double errorRate;
  final double avgMs;
  final int p50Ms;
  final int p95Ms;
  final int p99Ms;

  factory AdminHttpMetrics.fromJson(Map<String, dynamic> json) {
    return AdminHttpMetrics(
      windowSeconds: (json['windowSeconds'] as num?)?.toInt() ?? 300,
      requests: (json['requests'] as num?)?.toInt() ?? 0,
      errors4xx: (json['errors4xx'] as num?)?.toInt() ?? 0,
      errors5xx: (json['errors5xx'] as num?)?.toInt() ?? 0,
      errorRate: (json['errorRate'] as num?)?.toDouble() ?? 0.0,
      avgMs: (json['avgMs'] as num?)?.toDouble() ?? 0.0,
      p50Ms: (json['p50Ms'] as num?)?.round() ?? 0,
      p95Ms: (json['p95Ms'] as num?)?.round() ?? 0,
      p99Ms: (json['p99Ms'] as num?)?.round() ?? 0,
    );
  }
}

class AdminHttpRouteMetric {
  const AdminHttpRouteMetric({
    required this.route,
    required this.count,
    required this.errorCount,
    required this.avgMs,
    required this.p95Ms,
  });

  final String route;
  final int count;
  final int errorCount;
  final double avgMs;
  final int p95Ms;

  factory AdminHttpRouteMetric.fromJson(Map<String, dynamic> json) {
    return AdminHttpRouteMetric(
      route: (json['route'] ?? '').toString(),
      count: (json['count'] as num?)?.toInt() ?? 0,
      errorCount: (json['errorCount'] as num?)?.toInt() ?? 0,
      avgMs: (json['avgMs'] as num?)?.toDouble() ?? 0.0,
      p95Ms: (json['p95Ms'] as num?)?.round() ?? 0,
    );
  }

  static List<AdminHttpRouteMetric> parseFromDiagnosticsPayload(Object? raw) {
    if (raw is! Map) return const [];
    final map =
        raw is Map<String, dynamic> ? raw : Map<String, dynamic>.from(raw);
    Object? rawRoutes;
    final httpBlock = map['http'];
    if (httpBlock is Map && httpBlock['routes'] is List) {
      rawRoutes = httpBlock['routes'];
    }
    if (rawRoutes == null) {
      final httpMetricsBlock = map['httpMetrics'];
      if (httpMetricsBlock is Map && httpMetricsBlock['routes'] is List) {
        rawRoutes = httpMetricsBlock['routes'];
      }
    }
    if (rawRoutes == null) {
      final diagBlock = map['diagnostics'];
      if (diagBlock is Map) {
        final nestedHttp = diagBlock['http'] ?? diagBlock['httpMetrics'];
        if (nestedHttp is Map && nestedHttp['routes'] is List) {
          rawRoutes = nestedHttp['routes'];
        }
      }
    }
    if (rawRoutes is! List) return const [];
    return rawRoutes
        .whereType<Map>()
        .map(
          (entry) => AdminHttpRouteMetric.fromJson(
            entry is Map<String, dynamic>
                ? entry
                : Map<String, dynamic>.from(entry),
          ),
        )
        .where((item) => item.route.isNotEmpty)
        .toList(growable: false);
  }
}

class AdminHlsPrewarmStats {
  const AdminHlsPrewarmStats({
    this.playlists = 0,
    this.segments = 0,
    this.segmentBytes = 0,
    this.maxSegmentBytes = 0,
    this.inFlightPlaylists = 0,
    this.inFlightSegments = 0,
    this.activePrewarms = 0,
  });

  final int playlists;
  final int segments;
  final int segmentBytes;
  final int maxSegmentBytes;
  final int inFlightPlaylists;
  final int inFlightSegments;
  final int activePrewarms;

  factory AdminHlsPrewarmStats.fromJson(Map<String, dynamic> json) {
    return AdminHlsPrewarmStats(
      playlists: (json['playlists'] as num?)?.toInt() ?? 0,
      segments: (json['segments'] as num?)?.toInt() ?? 0,
      segmentBytes: (json['segmentBytes'] as num?)?.toInt() ?? 0,
      maxSegmentBytes: (json['maxSegmentBytes'] as num?)?.toInt() ?? 0,
      inFlightPlaylists: (json['inFlightPlaylists'] as num?)?.toInt() ?? 0,
      inFlightSegments: (json['inFlightSegments'] as num?)?.toInt() ?? 0,
      activePrewarms: (json['activePrewarms'] as num?)?.toInt() ?? 0,
    );
  }
}

class AdminSseStats {
  const AdminSseStats({
    this.activeUsers = 0,
    this.activeConnections = 0,
  });

  final int activeUsers;
  final int activeConnections;

  factory AdminSseStats.fromJson(Map<String, dynamic> json) {
    return AdminSseStats(
      activeUsers: (json['activeUsers'] as num?)?.toInt() ?? 0,
      activeConnections: (json['activeConnections'] as num?)?.toInt() ?? 0,
    );
  }
}

class AdminDiagnosticsSnapshot {
  const AdminDiagnosticsSnapshot({
    required this.status,
    required this.uptimeSeconds,
    required this.rssMb,
    required this.heapUsedMb,
    required this.checks,
    required this.providers,
    required this.httpMetrics,
    this.httpRouteMetrics = const [],
    required this.hlsPrewarm,
    required this.sse,
    required this.activePlaybackLeases,
  });

  final String status;
  final int uptimeSeconds;
  final double rssMb;
  final double heapUsedMb;
  final Map<String, AdminServiceCheck> checks;
  final List<AdminProviderHealthItem> providers;
  final AdminHttpMetrics httpMetrics;
  final List<AdminHttpRouteMetric> httpRouteMetrics;
  final AdminHlsPrewarmStats hlsPrewarm;
  final AdminSseStats sse;
  final int activePlaybackLeases;

  factory AdminDiagnosticsSnapshot.fromJson(Map<String, dynamic> json) {
    final memory = json['memory'] is Map
        ? Map<String, dynamic>.from(json['memory'] as Map)
        : const <String, dynamic>{};
    final rawChecks = json['checks'] is Map
        ? Map<String, dynamic>.from(json['checks'] as Map)
        : const <String, dynamic>{};
    final checks = <String, AdminServiceCheck>{};
    for (final entry in rawChecks.entries) {
      if (entry.value is Map) {
        checks[entry.key] = AdminServiceCheck.fromJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
      }
    }
    final rawProviders = json['providers'] is List
        ? json['providers'] as List<dynamic>
        : const <dynamic>[];
    final providers = rawProviders
        .whereType<Map>()
        .map((e) => AdminProviderHealthItem.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false);
    final rawHttp = json['httpMetrics'] is Map
        ? Map<String, dynamic>.from(json['httpMetrics'] as Map)
        : (json['http'] is Map
            ? Map<String, dynamic>.from(json['http'] as Map)
            : const <String, dynamic>{});
    final httpRouteMetrics =
        AdminHttpRouteMetric.parseFromDiagnosticsPayload(json);
    final rawHls = json['hlsPrewarm'] is Map
        ? Map<String, dynamic>.from(json['hlsPrewarm'] as Map)
        : const <String, dynamic>{};
    final rawSse = json['sse'] is Map
        ? Map<String, dynamic>.from(json['sse'] as Map)
        : const <String, dynamic>{};

    return AdminDiagnosticsSnapshot(
      status: (json['status'] ?? 'degraded').toString(),
      uptimeSeconds: (json['uptimeSeconds'] as num?)?.toInt() ?? 0,
      rssMb: (memory['rssMb'] as num?)?.toDouble() ?? 0.0,
      heapUsedMb: (memory['heapUsedMb'] as num?)?.toDouble() ?? 0.0,
      checks: checks,
      providers: providers,
      httpMetrics: AdminHttpMetrics.fromJson(rawHttp),
      httpRouteMetrics: httpRouteMetrics,
      hlsPrewarm: AdminHlsPrewarmStats.fromJson(rawHls),
      sse: AdminSseStats.fromJson(rawSse),
      activePlaybackLeases:
          (json['activePlaybackLeases'] as num?)?.toInt() ?? 0,
    );
  }
}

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

  Future<({bool enabled, String? publicKey, String? subject})>
      fetchPushConfig() async {
    final json = await _apiClient.getJson('/v1/notifications/push-config');
    final map = json is Map<String, dynamic>
        ? json
        : (json is Map
            ? Map<String, dynamic>.from(json)
            : const <String, dynamic>{});
    final rawKey = map['publicKey']?.toString().trim();
    final rawSubject = map['subject']?.toString().trim();
    final enabled = map['enabled'] == true || map['configured'] == true;
    return (
      enabled: enabled,
      publicKey: (rawKey != null && rawKey.isNotEmpty) ? rawKey : null,
      subject: (rawSubject != null && rawSubject.isNotEmpty)
          ? rawSubject
          : null,
    );
  }

  Future<void> savePushSubscription({
    required String endpoint,
    required String p256dh,
    required String auth,
    String? deviceLabel,
    String? userAgent,
  }) async {
    final cleanEndpoint = endpoint.trim();
    final cleanP256dh = p256dh.trim();
    final cleanAuth = auth.trim();
    if (cleanEndpoint.isEmpty || cleanP256dh.isEmpty || cleanAuth.isEmpty) {
      throw ArgumentError('Thông tin đăng ký thông báo đẩy không hợp lệ.');
    }
    final cleanLabel = deviceLabel?.trim();
    final cleanUserAgent = userAgent?.trim();
    await _apiClient.postJson(
      '/v1/notifications/push-subscription',
      body: {
        'endpoint': cleanEndpoint,
        'keys': {
          'p256dh': cleanP256dh,
          'auth': cleanAuth,
        },
        if (cleanLabel != null && cleanLabel.isNotEmpty)
          'deviceLabel': cleanLabel,
        if (cleanUserAgent != null && cleanUserAgent.isNotEmpty)
          'userAgent': cleanUserAgent,
      },
    );
  }

  Future<void> deletePushSubscription(String endpoint) async {
    final cleanEndpoint = endpoint.trim();
    if (cleanEndpoint.isEmpty) return;
    await _apiClient.deleteJson(
      '/v1/notifications/push-subscription',
      queryParameters: {'endpoint': cleanEndpoint},
      body: {'endpoint': cleanEndpoint},
    );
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

  Future<AdminDiagnosticsSnapshot> fetchAdminDiagnostics() async {
    final json = await _apiClient.getJson('/v1/admin/diagnostics');
    if (json is Map<String, dynamic>) {
      return AdminDiagnosticsSnapshot.fromJson(json);
    }
    if (json is Map) {
      return AdminDiagnosticsSnapshot.fromJson(Map<String, dynamic>.from(json));
    }
    throw const FormatException('Dữ liệu chẩn đoán hệ thống không hợp lệ.');
  }

  Future<String> resetAdminCircuits({String? providerKey}) async {
    final cleanKey = providerKey?.trim();
    final json = await _apiClient.postJson(
      '/v1/admin/reset-circuits',
      body: {
        if (cleanKey != null && cleanKey.isNotEmpty) 'providerKey': cleanKey,
      },
    );
    if (json is Map && json['providerKey'] != null) {
      return json['providerKey'].toString();
    }
    return (cleanKey != null && cleanKey.isNotEmpty) ? cleanKey : 'all';
  }

  Future<List<String>> resetAdminCache() async {
    final json = await _apiClient.postJson('/v1/admin/reset-cache');
    if (json is Map && json['cleared'] is List) {
      return (json['cleared'] as List<dynamic>)
          .map((e) => e.toString())
          .toList(growable: false);
    }
    return const <String>[];
  }
}

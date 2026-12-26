import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../../data/repositories/billing_repository.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/review_repository.dart';
import '../../../domain/models/billing_models.dart';
import '../../../domain/models/commercial_models.dart';
import '../../../domain/models/review_models.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../core/user_error_formatter.dart';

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

class AdminViewModel extends ChangeNotifier {
  AdminViewModel({
    required this._reviewRepository,
    required this._catalogRepository,
    required this._authSession,
    this.commercialRepository,
    this.billingRepository,
    this.fetchRouteMetrics,
  });

  static const int tabReviews = 0;
  static const int tabReports = 1;
  static const int tabAnalytics = 2;
  static const int tabSources = 3;
  static const int tabDiagnostics = 4;

  final ReviewRepository _reviewRepository;
  final CatalogRepository _catalogRepository;
  final AuthSessionPort _authSession;
  final CommercialRepository? commercialRepository;
  final BillingRepository? billingRepository;
  final Future<List<AdminHttpRouteMetric>> Function()? fetchRouteMetrics;

  bool isLoading = false;
  bool isLoadingMoreReviews = false;
  bool isLoadingReports = false;
  String? errorMessage;
  List<UserReviewItem> reviews = const [];
  int totalReviews = 0;
  int currentPage = 1;
  static const int pageSize = 30;
  RatingsDatasetStatus? datasetsStatus;
  List<CatalogSourceOption> sources = const [];
  final Set<String> _deletingIds = <String>{};

  String? reportFilterStatus;
  List<ContentReportItem> reports = const [];
  int totalReports = 0;
  TelemetryAdminSummary? telemetrySummary;
  List<AdminAuditLogItem> auditLogs = const [];
  List<VoucherItem> vouchers = const [];
  List<AdCampaignItem> adCampaigns = const [];

  AdminDiagnosticsSnapshot? diagnostics;
  List<AdminHttpRouteMetric> httpRouteMetrics = const [];
  bool isLoadingDiagnostics = false;
  String? diagnosticsError;
  bool isResettingCache = false;
  bool isResettingAllCircuits = false;
  final Set<String> _resettingCircuitKeys = <String>{};

  final Set<int> _loadedTabs = <int>{};
  final Set<int> _loadingTabs = <int>{};
  http.Client? _routeMetricsClient;
  int _routeMetricsEpoch = 0;
  bool _disposed = false;

  bool get hasMoreReviews => reviews.length < totalReviews;
  bool isDeletingReview(String id) => _deletingIds.contains(id);
  bool isResettingCircuit(String providerKey) =>
      _resettingCircuitKeys.contains(providerKey);
  bool isTabLoaded(int tabIndex) => _loadedTabs.contains(tabIndex);
  bool isTabLoading(int tabIndex) => _loadingTabs.contains(tabIndex);

  Future<void> load({int? activeTabIndex, bool force = false}) async {
    if (!_authSession.isSignedIn) {
      errorMessage = 'Vui lòng đăng nhập bằng tài khoản quản trị.';
      notifyListeners();
      return;
    }

    if (activeTabIndex != null) {
      await loadTab(activeTabIndex, force: force);
      return;
    }

    isLoading = true;
    errorMessage = null;
    currentPage = 1;
    _loadingTabs.addAll(const [
      tabReviews,
      tabReports,
      tabAnalytics,
      tabSources,
      tabDiagnostics,
    ]);
    notifyListeners();

    try {
      final results = await Future.wait<dynamic>([
        _reviewRepository.fetchAdminRecentReviews(page: 1, limit: pageSize),
        _catalogRepository.fetchCatalogSources(),
        _fetchDatasetsStatusFallback(),
        _loadReportsData(),
        _loadAnalyticsData(),
        _loadVouchersAndAdsData(),
        _loadDiagnosticsData(notify: false),
      ]);
      if (_disposed) return;

      final recent = results[0] as AdminRecentReviewsResponse;
      reviews = recent.reviews;
      totalReviews = recent.total;
      datasetsStatus = recent.datasets ?? (results[2] as RatingsDatasetStatus);
      sources = results[1] as List<CatalogSourceOption>;
      _loadedTabs.addAll(const [
        tabReviews,
        tabReports,
        tabAnalytics,
        tabSources,
        tabDiagnostics,
      ]);
    } catch (e) {
      if (_disposed) return;
      errorMessage = formatUserError(e);
    } finally {
      _loadingTabs.clear();
      if (!_disposed) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> ensureTabLoaded(int tabIndex) async {
    if (!_authSession.isSignedIn) return;
    if (_loadedTabs.contains(tabIndex) || _loadingTabs.contains(tabIndex)) {
      return;
    }
    await loadTab(tabIndex);
  }

  Future<void> refreshTab(int tabIndex) {
    return loadTab(tabIndex, force: true);
  }

  Future<void> loadTab(int tabIndex, {bool force = false}) async {
    if (!_authSession.isSignedIn) {
      errorMessage = 'Vui lòng đăng nhập bằng tài khoản quản trị.';
      notifyListeners();
      return;
    }
    if (!force &&
        (_loadedTabs.contains(tabIndex) || _loadingTabs.contains(tabIndex))) {
      return;
    }
    if (_loadingTabs.contains(tabIndex)) return;

    if (tabIndex == tabDiagnostics) {
      await loadDiagnostics();
      return;
    }

    _loadingTabs.add(tabIndex);
    final isPrimary = tabIndex == tabReviews;
    if (isPrimary) {
      isLoading = true;
      errorMessage = null;
      currentPage = 1;
    } else if (tabIndex == tabReports) {
      isLoadingReports = true;
    }
    notifyListeners();

    try {
      switch (tabIndex) {
        case tabReviews:
          final results = await Future.wait<dynamic>([
            _reviewRepository.fetchAdminRecentReviews(page: 1, limit: pageSize),
            _fetchDatasetsStatusFallback(),
          ]);
          if (_disposed) return;
          final recent = results[0] as AdminRecentReviewsResponse;
          reviews = recent.reviews;
          totalReviews = recent.total;
          datasetsStatus =
              recent.datasets ?? (results[1] as RatingsDatasetStatus);
          _loadedTabs.add(tabReviews);
        case tabReports:
          await _loadReportsData();
          if (_disposed) return;
          _loadedTabs.add(tabReports);
        case tabAnalytics:
          await _loadAnalyticsData();
          if (_disposed) return;
          _loadedTabs.add(tabAnalytics);
        case tabSources:
          final results = await Future.wait<dynamic>([
            _catalogRepository.fetchCatalogSources(),
            if (datasetsStatus == null) _fetchDatasetsStatusFallback(),
            _loadVouchersAndAdsData(),
          ]);
          if (_disposed) return;
          sources = results[0] as List<CatalogSourceOption>;
          if (datasetsStatus == null && results.length > 1) {
            final ds = results[1];
            if (ds is RatingsDatasetStatus) {
              datasetsStatus = ds;
            }
          }
          _loadedTabs.add(tabSources);
      }
    } catch (e) {
      if (_disposed) return;
      if (isPrimary) {
        errorMessage = formatUserError(e);
      }
    } finally {
      _loadingTabs.remove(tabIndex);
      if (isPrimary) {
        isLoading = false;
      } else if (tabIndex == tabReports) {
        isLoadingReports = false;
      }
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  Future<RatingsDatasetStatus> _fetchDatasetsStatusFallback() {
    return _reviewRepository.fetchDatasetsStatus().catchError(
          (_) => const RatingsDatasetStatus(
            imdb: RatingsDatasetInfo(
              loaded: false,
              loading: false,
              fileExists: false,
            ),
            community: RatingsDatasetInfo(
              loaded: false,
              loading: false,
              fileExists: false,
            ),
          ),
        );
  }

  Future<void> _loadReportsData() async {
    final comm = commercialRepository;
    if (comm == null) return;
    await _safeRun(() async {
      final res = await comm.fetchAdminReports(
        status: reportFilterStatus,
        page: 1,
        limit: 40,
      );
      if (_disposed) return;
      reports = res.items;
      totalReports = res.total;
    });
  }

  Future<void> _loadAnalyticsData() async {
    final comm = commercialRepository;
    if (comm == null) return;
    await Future.wait([
      _safeRun(() async {
        final summary = await comm.fetchTelemetryAdminSummary(days: 7);
        if (_disposed) return;
        telemetrySummary = summary;
      }),
      _safeRun(() async {
        final logs = await comm.fetchAdminAuditLogs(limit: 40);
        if (_disposed) return;
        auditLogs = logs;
      }),
    ]);
  }

  Future<void> _loadVouchersAndAdsData() async {
    final comm = commercialRepository;
    final billing = billingRepository;
    await Future.wait([
      if (comm != null)
        _safeRun(() async {
          final camps = await comm.fetchAdminAdCampaigns();
          if (_disposed) return;
          adCampaigns = camps;
        }),
      if (billing != null)
        _safeRun(() async {
          final items = await billing.fetchAdminVouchers();
          if (_disposed) return;
          vouchers = items;
        }),
    ]);
  }

  Future<void> _safeRun(Future<void> Function() task) async {
    try {
      await task();
    } catch (_) {}
  }

  Future<void> _loadDiagnosticsData({required bool notify}) async {
    final comm = commercialRepository;
    if (comm == null) return;
    if (notify) {
      isLoadingDiagnostics = true;
      diagnosticsError = null;
      _loadingTabs.add(tabDiagnostics);
      notifyListeners();
    }
    try {
      final snapshot = await comm.fetchAdminDiagnostics();
      if (_disposed) return;
      diagnostics = snapshot;
      diagnosticsError = null;
      _loadedTabs.add(tabDiagnostics);
      if (fetchRouteMetrics != null) {
        await _safeRun(() async {
          final routes = await fetchRouteMetrics!();
          if (!_disposed) {
            httpRouteMetrics = routes;
          }
        });
      } else {
        unawaited(_refreshHttpRouteMetricsInBackground());
      }
    } catch (e) {
      if (_disposed) return;
      diagnosticsError = formatUserError(e);
    } finally {
      if (notify) {
        isLoadingDiagnostics = false;
        _loadingTabs.remove(tabDiagnostics);
        if (!_disposed) {
          notifyListeners();
        }
      }
    }
  }

  Future<void> _refreshHttpRouteMetricsInBackground() async {
    if (_disposed || !_authSession.isSignedIn) return;
    final epoch = ++_routeMetricsEpoch;
    _routeMetricsClient?.close();
    final client = http.Client();
    _routeMetricsClient = client;

    try {
      final token = await _authSession.getValidAccessToken();
      if (_disposed || epoch != _routeMetricsEpoch) return;
      final base = _authSession.apiBaseUrl.replaceAll(RegExp(r'/+$'), '');
      final uri = Uri.tryParse('$base/v1/admin/diagnostics');
      if (uri == null) return;
      final headers = <String, String>{
        'Accept': 'application/json',
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      };
      final response = await client.get(uri, headers: headers);
      if (_disposed || epoch != _routeMetricsEpoch) return;
      if (response.statusCode < 200 || response.statusCode >= 300) return;
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final parsed = AdminHttpRouteMetric.parseFromDiagnosticsPayload(decoded);
      if (_disposed || epoch != _routeMetricsEpoch) return;
      httpRouteMetrics = parsed;
      notifyListeners();
    } catch (_) {
    } finally {
      if (identical(_routeMetricsClient, client)) {
        _routeMetricsClient = null;
      }
      client.close();
    }
  }

  Future<void> loadDiagnostics() {
    return _loadDiagnosticsData(notify: true);
  }

  Future<String?> resetCircuits({String? providerKey}) async {
    final comm = commercialRepository;
    if (comm == null) return 'Chưa kết nối dịch vụ quản trị.';
    final cleanKey = providerKey?.trim();
    final isSingle = cleanKey != null && cleanKey.isNotEmpty;
    if (isSingle) {
      if (_resettingCircuitKeys.contains(cleanKey)) return null;
      _resettingCircuitKeys.add(cleanKey);
    } else {
      if (isResettingAllCircuits) return null;
      isResettingAllCircuits = true;
    }
    notifyListeners();

    try {
      await comm.resetAdminCircuits(providerKey: isSingle ? cleanKey : null);
      if (_disposed) return null;
      await loadDiagnostics();
      return null;
    } catch (e) {
      return formatUserError(e);
    } finally {
      if (isSingle) {
        _resettingCircuitKeys.remove(cleanKey);
      } else {
        isResettingAllCircuits = false;
      }
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  Future<String?> resetCache() async {
    final comm = commercialRepository;
    if (comm == null) return 'Chưa kết nối dịch vụ quản trị.';
    if (isResettingCache) return null;
    isResettingCache = true;
    notifyListeners();

    try {
      await comm.resetAdminCache();
      if (_disposed) return null;
      await loadDiagnostics();
      return null;
    } catch (e) {
      return formatUserError(e);
    } finally {
      isResettingCache = false;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  Future<void> setReportFilterStatus(String? status) async {
    reportFilterStatus = status;
    final comm = commercialRepository;
    if (comm == null) return;
    isLoadingReports = true;
    notifyListeners();
    try {
      final res = await comm.fetchAdminReports(
        status: reportFilterStatus,
        page: 1,
        limit: 40,
      );
      if (_disposed) return;
      reports = res.items;
      totalReports = res.total;
      _loadedTabs.add(tabReports);
    } catch (_) {
    } finally {
      if (!_disposed) {
        isLoadingReports = false;
        notifyListeners();
      }
    }
  }

  Future<String?> resolveReport({
    required String reportId,
    required String status,
    String? resolutionNote,
    bool deleteTarget = false,
  }) async {
    final comm = commercialRepository;
    if (comm == null) return 'Chưa kết nối dịch vụ quản trị.';
    try {
      await comm.resolveAdminReport(
        reportId: reportId,
        status: status,
        resolutionNote: resolutionNote,
        deleteTarget: deleteTarget,
      );
      await Future.wait([
        setReportFilterStatus(reportFilterStatus),
        _safeRun(() async {
          auditLogs = await comm.fetchAdminAuditLogs(limit: 40);
        }),
      ]);
      if (!_disposed) notifyListeners();
      return null;
    } catch (e) {
      return formatUserError(e);
    }
  }

  Future<String?> createVoucher({
    required String code,
    required String discountType,
    required int discountValue,
    int minAmountVnd = 0,
    int? maxDiscountVnd,
    int? maxUses,
  }) async {
    final billing = billingRepository;
    if (billing == null) return 'Chưa kết nối dịch vụ ưu đãi.';
    try {
      final created = await billing.createAdminVoucher(
        code: code,
        discountType: discountType,
        discountValue: discountValue,
        minAmountVnd: minAmountVnd,
        maxDiscountVnd: maxDiscountVnd,
        maxUses: maxUses,
      );
      if (_disposed) return null;
      vouchers = [created, ...vouchers];
      notifyListeners();
      return null;
    } catch (e) {
      return formatUserError(e);
    }
  }

  Future<String?> toggleVoucher(VoucherItem item, bool nextActive) async {
    final billing = billingRepository;
    if (billing == null) return 'Chưa kết nối dịch vụ ưu đãi.';
    try {
      final updated = await billing.toggleAdminVoucher(
        voucherId: item.id,
        isActive: nextActive,
      );
      if (_disposed) return null;
      vouchers = vouchers
          .map((v) => v.id == updated.id ? updated : v)
          .toList(growable: false);
      notifyListeners();
      return null;
    } catch (e) {
      return formatUserError(e);
    }
  }

  Future<String?> createAdCampaign({
    required String name,
    String placement = 'pre_roll',
    required String mediaUrl,
    String? clickUrl,
    int durationSeconds = 15,
    int skipAfterSeconds = 5,
  }) async {
    final comm = commercialRepository;
    if (comm == null) return 'Chưa kết nối dịch vụ quảng cáo.';
    try {
      final created = await comm.createAdminAdCampaign(
        name: name,
        placement: placement,
        mediaUrl: mediaUrl,
        clickUrl: clickUrl,
        durationSeconds: durationSeconds,
        skipAfterSeconds: skipAfterSeconds,
      );
      if (_disposed) return null;
      adCampaigns = [created, ...adCampaigns];
      notifyListeners();
      return null;
    } catch (e) {
      return formatUserError(e);
    }
  }

  Future<String?> toggleAdCampaign(AdCampaignItem item, bool nextActive) async {
    final comm = commercialRepository;
    if (comm == null) return 'Chưa kết nối dịch vụ quảng cáo.';
    try {
      final updated = await comm.updateAdminAdCampaign(
        campaignId: item.id,
        isActive: nextActive,
      );
      if (_disposed) return null;
      adCampaigns = adCampaigns
          .map((c) => c.id == updated.id ? updated : c)
          .toList(growable: false);
      notifyListeners();
      return null;
    } catch (e) {
      return formatUserError(e);
    }
  }

  Future<String?> broadcastNotification({
    String category = 'system',
    required String title,
    required String body,
    String? actionUrl,
  }) async {
    final comm = commercialRepository;
    if (comm == null) return 'Chưa kết nối dịch vụ thông báo.';
    try {
      await comm.broadcastAdminNotification(
        category: category,
        title: title,
        body: body,
        actionUrl: actionUrl,
      );
      return null;
    } catch (e) {
      return formatUserError(e);
    }
  }

  Future<void> loadMoreReviews() async {
    if (isLoading || isLoadingMoreReviews || !hasMoreReviews) return;
    isLoadingMoreReviews = true;
    notifyListeners();

    final nextPage = currentPage + 1;
    try {
      final res = await _reviewRepository.fetchAdminRecentReviews(
        page: nextPage,
        limit: pageSize,
      );
      if (_disposed) return;
      reviews = [...reviews, ...res.reviews];
      totalReviews = res.total;
      currentPage = nextPage;
      if (res.datasets != null) {
        datasetsStatus = res.datasets;
      }
    } catch (e) {
      if (!_disposed) {
        errorMessage = formatUserError(e);
      }
    } finally {
      if (!_disposed) {
        isLoadingMoreReviews = false;
        notifyListeners();
      }
    }
  }

  Future<String?> deleteReview(UserReviewItem item) async {
    if (_deletingIds.contains(item.id)) return null;
    _deletingIds.add(item.id);
    notifyListeners();

    try {
      await _reviewRepository.deleteReview(
        slug: item.titleSlug,
        reviewId: item.id,
      );
      if (_disposed) return null;
      reviews = reviews.where((r) => r.id != item.id).toList(growable: false);
      if (totalReviews > 0) {
        totalReviews -= 1;
      }
      return null;
    } catch (e) {
      return formatUserError(e);
    } finally {
      _deletingIds.remove(item.id);
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _routeMetricsEpoch += 1;
    _routeMetricsClient?.close();
    _routeMetricsClient = null;
    super.dispose();
  }
}

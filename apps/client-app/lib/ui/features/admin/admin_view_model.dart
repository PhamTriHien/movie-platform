import 'dart:async';

import 'package:flutter/foundation.dart';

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

export '../../../data/repositories/commercial_repository.dart'
    show AdminHttpRouteMetric;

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
  String? reportsError;
  TelemetryAdminSummary? telemetrySummary;
  List<AdminAuditLogItem> auditLogs = const [];
  String? analyticsError;
  List<VoucherItem> vouchers = const [];
  List<AdCampaignItem> adCampaigns = const [];
  String? sourcesError;

  AdminDiagnosticsSnapshot? diagnostics;
  List<AdminHttpRouteMetric> httpRouteMetrics = const [];
  bool isLoadingDiagnostics = false;
  String? diagnosticsError;
  bool isResettingCache = false;
  bool isResettingAllCircuits = false;
  final Set<String> _resettingCircuitKeys = <String>{};

  final Set<int> _loadedTabs = <int>{};
  final Set<int> _loadingTabs = <int>{};
  int _reportsEpoch = 0;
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
    reportsError = null;
    analyticsError = null;
    sourcesError = null;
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
      reportsError = null;
    } else if (tabIndex == tabAnalytics) {
      analyticsError = null;
    } else if (tabIndex == tabSources) {
      sourcesError = null;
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
          if (reportsError == null) {
            _loadedTabs.add(tabReports);
          }
        case tabAnalytics:
          await _loadAnalyticsData();
          if (_disposed) return;
          if (analyticsError == null) {
            _loadedTabs.add(tabAnalytics);
          }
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
          if (sourcesError == null) {
            _loadedTabs.add(tabSources);
          }
      }
    } catch (e) {
      if (_disposed) return;
      final formatted = formatUserError(e);
      if (isPrimary) {
        errorMessage = formatted;
      } else if (tabIndex == tabReports) {
        reportsError = formatted;
      } else if (tabIndex == tabAnalytics) {
        analyticsError = formatted;
      } else if (tabIndex == tabSources) {
        sourcesError = formatted;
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
    final epoch = ++_reportsEpoch;
    reportsError = null;
    try {
      final res = await comm.fetchAdminReports(
        status: reportFilterStatus,
        page: 1,
        limit: 40,
      );
      if (_disposed || epoch != _reportsEpoch) return;
      reports = res.items;
      totalReports = res.total;
      reportsError = null;
    } catch (e) {
      if (_disposed || epoch != _reportsEpoch) return;
      reportsError = formatUserError(e);
    }
  }

  Future<void> _loadAnalyticsData() async {
    final comm = commercialRepository;
    if (comm == null) return;
    analyticsError = null;
    String? firstError;
    await Future.wait([
      () async {
        try {
          final summary = await comm.fetchTelemetryAdminSummary(days: 7);
          if (_disposed) return;
          telemetrySummary = summary;
        } catch (e) {
          firstError ??= formatUserError(e);
        }
      }(),
      () async {
        try {
          final logs = await comm.fetchAdminAuditLogs(limit: 40);
          if (_disposed) return;
          auditLogs = logs;
        } catch (e) {
          firstError ??= formatUserError(e);
        }
      }(),
    ]);
    if (!_disposed && firstError != null) {
      analyticsError = firstError;
    }
  }

  Future<void> _loadVouchersAndAdsData() async {
    final comm = commercialRepository;
    final billing = billingRepository;
    String? firstError;
    await Future.wait([
      if (comm != null)
        () async {
          try {
            final camps = await comm.fetchAdminAdCampaigns();
            if (_disposed) return;
            adCampaigns = camps;
          } catch (e) {
            firstError ??= formatUserError(e);
          }
        }(),
      if (billing != null)
        () async {
          try {
            final items = await billing.fetchAdminVouchers();
            if (_disposed) return;
            vouchers = items;
          } catch (e) {
            firstError ??= formatUserError(e);
          }
        }(),
    ]);
    if (!_disposed && firstError != null) {
      sourcesError ??= firstError;
    }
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
      httpRouteMetrics = snapshot.httpRouteMetrics;
      diagnosticsError = null;
      _loadedTabs.add(tabDiagnostics);
      if (fetchRouteMetrics != null) {
        await _safeRun(() async {
          final routes = await fetchRouteMetrics!();
          if (!_disposed) {
            httpRouteMetrics = routes;
          }
        });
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
    final epoch = ++_reportsEpoch;
    reportFilterStatus = status;
    reportsError = null;
    final comm = commercialRepository;
    if (comm == null) {
      if (!_disposed) notifyListeners();
      return;
    }
    isLoadingReports = true;
    notifyListeners();
    try {
      final res = await comm.fetchAdminReports(
        status: reportFilterStatus,
        page: 1,
        limit: 40,
      );
      if (_disposed || epoch != _reportsEpoch) return;
      reports = res.items;
      totalReports = res.total;
      reportsError = null;
      _loadedTabs.add(tabReports);
    } catch (e) {
      if (_disposed || epoch != _reportsEpoch) return;
      reportsError = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _reportsEpoch) {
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
    super.dispose();
  }
}

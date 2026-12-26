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

class AdminViewModel extends ChangeNotifier {
  AdminViewModel({
    required this._reviewRepository,
    required this._catalogRepository,
    required this._authSession,
    this.commercialRepository,
    this.billingRepository,
  });

  final ReviewRepository _reviewRepository;
  final CatalogRepository _catalogRepository;
  final AuthSessionPort _authSession;
  final CommercialRepository? commercialRepository;
  final BillingRepository? billingRepository;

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
  bool isLoadingDiagnostics = false;
  String? diagnosticsError;
  bool isResettingCache = false;
  bool isResettingAllCircuits = false;
  final Set<String> _resettingCircuitKeys = <String>{};

  bool _disposed = false;

  bool get hasMoreReviews => reviews.length < totalReviews;
  bool isDeletingReview(String id) => _deletingIds.contains(id);
  bool isResettingCircuit(String providerKey) =>
      _resettingCircuitKeys.contains(providerKey);

  Future<void> load() async {
    if (!_authSession.isSignedIn) {
      errorMessage = 'Vui lòng đăng nhập bằng tài khoản quản trị.';
      notifyListeners();
      return;
    }

    isLoading = true;
    errorMessage = null;
    currentPage = 1;
    notifyListeners();

    try {
      final results = await Future.wait<dynamic>([
        _reviewRepository.fetchAdminRecentReviews(page: 1, limit: pageSize),
        _catalogRepository.fetchCatalogSources(),
        _reviewRepository.fetchDatasetsStatus().catchError(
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
            ),
      ]);
      if (_disposed) return;

      final recent = results[0] as AdminRecentReviewsResponse;
      reviews = recent.reviews;
      totalReviews = recent.total;
      datasetsStatus = recent.datasets ?? (results[2] as RatingsDatasetStatus);
      sources = results[1] as List<CatalogSourceOption>;

      await Future.wait([
        _loadCommercialAdminData(),
      ]);
    } catch (e) {
      if (_disposed) return;
      errorMessage = e.toString();
    } finally {
      if (!_disposed) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> _loadCommercialAdminData() async {
    final comm = commercialRepository;
    final billing = billingRepository;
    await Future.wait([
      if (comm != null) ...[
        _safeRun(() async {
          final res = await comm.fetchAdminReports(
            status: reportFilterStatus,
            page: 1,
            limit: 40,
          );
          if (_disposed) return;
          reports = res.items;
          totalReports = res.total;
        }),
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
        _safeRun(() async {
          final camps = await comm.fetchAdminAdCampaigns();
          if (_disposed) return;
          adCampaigns = camps;
        }),
        _safeRun(loadDiagnostics),
      ],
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

  Future<void> loadDiagnostics() async {
    final comm = commercialRepository;
    if (comm == null) return;
    isLoadingDiagnostics = true;
    diagnosticsError = null;
    notifyListeners();
    try {
      final snapshot = await comm.fetchAdminDiagnostics();
      if (_disposed) return;
      diagnostics = snapshot;
    } catch (e) {
      if (_disposed) return;
      diagnosticsError = e.toString();
    } finally {
      if (!_disposed) {
        isLoadingDiagnostics = false;
        notifyListeners();
      }
    }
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
      return e.toString();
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
      return e.toString();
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
      return e.toString();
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
      return e.toString();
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
      return e.toString();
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
      return e.toString();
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
      return e.toString();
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
      return e.toString();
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
        errorMessage = e.toString();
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
      return e.toString();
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

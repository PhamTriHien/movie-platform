import 'package:flutter/foundation.dart';

import '../../core/user_activity_bus.dart';
import '../../domain/models/coin_models.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';

class CoinRepository extends ChangeNotifier {
  CoinRepository({
    required this._apiClient,
    required this._authSession,
    this.activityBus,
  });

  final ApiClient _apiClient;
  final AuthSessionPort _authSession;
  final UserActivityBus? activityBus;

  CoinWalletSummary? _currentWallet;
  CoinWalletSummary? get currentWallet => _currentWallet;
  int? get balance => _currentWallet?.balance;
  Future<CoinWalletSummary>? _inFlightWalletFetch;

  void _updateWallet(
    CoinWalletSummary? wallet, {
    bool notifyBus = true,
  }) {
    if (wallet == null) return;
    _currentWallet = wallet;
    notifyListeners();
    if (notifyBus) {
      activityBus?.notifyEntitlementChanged();
    }
  }

  void applySyncedWallet(CoinWalletSummary wallet) {
    _updateWallet(wallet, notifyBus: false);
  }

  void clearWalletCache() {
    _currentWallet = null;
    notifyListeners();
    activityBus?.notifyEntitlementChanged();
  }

  Future<void> mergeGuestWallet() async {
    if (!_authSession.isSignedIn) return;
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.postJson(
      '/v1/coins/merge-guest',
      headers: {'x-device-fingerprint': fingerprint},
      body: {'deviceFingerprint': fingerprint},
    );
    if (json is Map) {
      final map = json is Map<String, dynamic>
          ? json
          : Map<String, dynamic>.from(json);
      final rawWallet = map['wallet'];
      if (rawWallet is Map<String, dynamic>) {
        _updateWallet(CoinWalletSummary.fromJson(rawWallet));
      } else if (rawWallet is Map) {
        _updateWallet(
          CoinWalletSummary.fromJson(Map<String, dynamic>.from(rawWallet)),
        );
      }
    }
  }

  Future<Map<String, String>> _fingerprintHeaders() async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    return {'x-device-fingerprint': fingerprint};
  }

  Future<CoinPolicy> fetchPolicy() async {
    final json = await _apiClient.getJson('/v1/coins/policy');
    return CoinPolicy.fromJson(json as Map<String, dynamic>);
  }

  Future<CoinWalletSummary> fetchWallet() {
    final existing = _inFlightWalletFetch;
    if (existing != null) return existing;
    final future = () async {
      final headers = await _fingerprintHeaders();
      final json = await _apiClient.getJson(
        '/v1/coins/wallet',
        headers: headers,
      );
      final wallet = CoinWalletSummary.fromJson(json as Map<String, dynamic>);
      _updateWallet(wallet, notifyBus: false);
      return wallet;
    }();
    _inFlightWalletFetch = future;
    future.whenComplete(() {
      if (identical(_inFlightWalletFetch, future)) {
        _inFlightWalletFetch = null;
      }
    });
    return future;
  }

  Future<CheckInResult> checkIn() async {
    final headers = await _fingerprintHeaders();
    final json = await _apiClient.postJson(
      '/v1/coins/checkin',
      headers: headers,
    );
    final result = CheckInResult.fromJson(json as Map<String, dynamic>);
    _updateWallet(result.wallet);
    return result;
  }

  Future<AdRewardSession> startAdReward({
    String? episodeId,
    String? titleSlug,
  }) async {
    final headers = await _fingerprintHeaders();
    final json = await _apiClient.postJson(
      '/v1/coins/ad-reward/start',
      headers: headers,
      body: {
        if (episodeId != null && episodeId.isNotEmpty) 'episodeId': episodeId,
        if (titleSlug != null && titleSlug.isNotEmpty) 'titleSlug': titleSlug,
      },
    );
    return AdRewardSession.fromJson(json as Map<String, dynamic>);
  }

  Future<AdRewardCompleteResult> completeAdReward({
    required String tokenId,
    String? autoUnlockEpisodeId,
    String? titleSlug,
    int? episodeNumber,
  }) async {
    final headers = await _fingerprintHeaders();
    final json = await _apiClient.postJson(
      '/v1/coins/ad-reward/complete',
      headers: headers,
      body: {
        'tokenId': tokenId,
        if (autoUnlockEpisodeId != null && autoUnlockEpisodeId.isNotEmpty)
          'autoUnlockEpisodeId': autoUnlockEpisodeId,
        if (titleSlug != null && titleSlug.isNotEmpty) 'titleSlug': titleSlug,
        'episodeNumber': ?episodeNumber,
      },
    );
    final result = AdRewardCompleteResult.fromJson(json as Map<String, dynamic>);
    _updateWallet(result.wallet);
    return result;
  }

  Future<EpisodeUnlockStatus> fetchTitleUnlocks(String titleSlug) async {
    final headers = await _fingerprintHeaders();
    final json = await _apiClient.getJson(
      '/v1/coins/unlocks/${Uri.encodeComponent(titleSlug)}',
      headers: headers,
    );
    return EpisodeUnlockStatus.fromJson(json as Map<String, dynamic>);
  }

  Future<UnlockEpisodeResult> unlockEpisode({
    required String episodeId,
    required String titleSlug,
    int? episodeNumber,
  }) async {
    final headers = await _fingerprintHeaders();
    final json = await _apiClient.postJson(
      '/v1/coins/unlock-episode',
      headers: headers,
      body: {
        'episodeId': episodeId,
        'titleSlug': titleSlug,
        'episodeNumber': ?episodeNumber,
      },
    );
    final result = UnlockEpisodeResult.fromJson(json as Map<String, dynamic>);
    _updateWallet(result.wallet);
    return result;
  }

  Future<CoinRewardsCatalog> fetchRewardsCatalog() async {
    final headers = await _fingerprintHeaders();
    final json = await _apiClient.getJson(
      '/v1/coins/rewards',
      headers: headers,
    );
    return CoinRewardsCatalog.fromJson(json as Map<String, dynamic>);
  }

  Future<RedeemRewardResult> redeemReward(String code) async {
    final headers = await _fingerprintHeaders();
    final json = await _apiClient.postJson(
      '/v1/coins/rewards/${Uri.encodeComponent(code)}/redeem',
      headers: headers,
    );
    final result = RedeemRewardResult.fromJson(json as Map<String, dynamic>);
    _updateWallet(result.wallet);
    return result;
  }
}

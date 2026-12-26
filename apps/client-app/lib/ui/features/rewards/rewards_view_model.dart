import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/coin_repository.dart';
import '../../../domain/models/api_error.dart';
import '../../../domain/models/coin_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../core/user_error_formatter.dart';

class RewardsViewModel extends ChangeNotifier {
  RewardsViewModel({
    required this._coinRepository,
    required this._authSession,
    this.activityBus,
  }) {
    _wasSignedIn = _authSession.isSignedIn;
    _lastEntitlementVersion = activityBus?.entitlementVersion ?? 0;
    _coinRepository.addListener(_onCoinChanged);
    _authSession.addListener(_onAuthChanged);
    activityBus?.addListener(_onActivityBusChanged);
  }

  final CoinRepository _coinRepository;
  final AuthSessionPort _authSession;
  final UserActivityBus? activityBus;
  bool _wasSignedIn = false;
  int _lastEntitlementVersion = 0;

  void _onActivityBusChanged() {
    if (_disposed) return;
    final bus = activityBus;
    if (bus == null || bus.entitlementVersion == _lastEntitlementVersion) {
      return;
    }
    _lastEntitlementVersion = bus.entitlementVersion;
    load();
  }

  void _onCoinChanged() {
    if (_disposed) return;
    final nextWallet = _coinRepository.currentWallet;
    if (nextWallet == null) return;
    wallet = nextWallet;
    notifyListeners();
  }

  void _onAuthChanged() {
    if (_disposed) return;
    final nowSignedIn = _authSession.isSignedIn;
    if (nowSignedIn != _wasSignedIn) {
      _wasSignedIn = nowSignedIn;
      load();
    } else {
      notifyListeners();
    }
  }

  bool isLoading = false;
  bool isCheckingIn = false;
  bool isStartingAd = false;
  bool isClaimingAd = false;
  String? redeemingCode;
  String? errorMessage;
  String? actionErrorMessage;
  String? successMessage;
  bool needsSignInForReward = false;

  CoinWalletSummary? wallet;
  List<CoinRewardItem> rewards = const [];
  List<RewardRedemption> redemptions = const [];
  AdRewardSession? activeAdSession;
  int adCountdownSeconds = 0;
  final ValueNotifier<int> adCountdownNotifier = ValueNotifier<int>(0);
  RedeemRewardResult? lastRedeemResult;

  Timer? _adTimer;
  int _loadEpoch = 0;
  bool _disposed = false;

  bool get isSignedIn => _authSession.isSignedIn;
  bool get canClaimAd =>
      activeAdSession != null && adCountdownSeconds <= 0 && !isClaimingAd;

  Future<void> load() async {
    final epoch = ++_loadEpoch;
    isLoading = true;
    errorMessage = null;
    notifyListeners();

    try {
      final results = await Future.wait<dynamic>([
        _coinRepository.fetchWallet(),
        _coinRepository.fetchRewardsCatalog(),
      ]);
      if (_disposed || epoch != _loadEpoch) return;
      wallet = results[0] as CoinWalletSummary;
      final catalog = results[1] as CoinRewardsCatalog;
      rewards = catalog.rewards;
      redemptions = catalog.redemptions;
    } catch (e) {
      if (_disposed || epoch != _loadEpoch) return;
      errorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _loadEpoch) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<bool> checkIn() async {
    if (isCheckingIn) return false;
    isCheckingIn = true;
    actionErrorMessage = null;
    successMessage = null;
    needsSignInForReward = false;
    notifyListeners();

    try {
      final result = await _coinRepository.checkIn();
      if (_disposed) return true;
      if (result.wallet != null) {
        wallet = result.wallet;
      } else if (wallet != null) {
        wallet = CoinWalletSummary(
          balance: result.balance,
          lifetimeEarned: wallet!.lifetimeEarned + result.awardedCoins,
          lifetimeSpent: wallet!.lifetimeSpent,
          streakDays: result.streakDays,
          canCheckInToday: false,
          nextCheckInRewardCoins: wallet!.nextCheckInRewardCoins,
          dailyAdRewardsUsed: wallet!.dailyAdRewardsUsed,
          dailyAdRewardLimit: wallet!.dailyAdRewardLimit,
          policy: wallet!.policy,
          unlockedEpisodeIds: wallet!.unlockedEpisodeIds,
          transactions: wallet!.transactions,
        );
      }
      successMessage =
          'Điểm danh thành công! +${result.awardedCoins} Xu (chuỗi ${result.streakDays} ngày).';
      return true;
    } on DomainApiException catch (e) {
      if (_disposed) return false;
      actionErrorMessage = e.message;
      return false;
    } catch (e) {
      if (_disposed) return false;
      actionErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isCheckingIn = false;
        notifyListeners();
      }
    }
  }

  Future<bool> startRewardedAd() async {
    if (isStartingAd || activeAdSession != null) return false;
    isStartingAd = true;
    actionErrorMessage = null;
    successMessage = null;
    needsSignInForReward = false;
    notifyListeners();

    try {
      final session = await _coinRepository.startAdReward();
      if (_disposed) return true;
      activeAdSession = session;
      adCountdownSeconds = session.minWatchSeconds;
      adCountdownNotifier.value = adCountdownSeconds;
      _startAdCountdown();
      return true;
    } on DomainApiException catch (e) {
      if (_disposed) return false;
      actionErrorMessage = e.message;
      return false;
    } catch (e) {
      if (_disposed) return false;
      actionErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isStartingAd = false;
        notifyListeners();
      }
    }
  }

  void _startAdCountdown() {
    _adTimer?.cancel();
    if (adCountdownSeconds <= 0) return;
    _adTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_disposed || activeAdSession == null) {
        timer.cancel();
        return;
      }
      if (adCountdownSeconds <= 1) {
        adCountdownSeconds = 0;
        adCountdownNotifier.value = 0;
        timer.cancel();
      } else {
        adCountdownSeconds -= 1;
        adCountdownNotifier.value = adCountdownSeconds;
      }
    });
  }

  void cancelRewardedAd() {
    _adTimer?.cancel();
    _adTimer = null;
    activeAdSession = null;
    adCountdownSeconds = 0;
    adCountdownNotifier.value = 0;
    notifyListeners();
  }

  Future<bool> claimRewardedAd() async {
    final session = activeAdSession;
    if (session == null || adCountdownSeconds > 0 || isClaimingAd) {
      return false;
    }
    isClaimingAd = true;
    actionErrorMessage = null;
    successMessage = null;
    notifyListeners();

    try {
      final res = await _coinRepository.completeAdReward(
        tokenId: session.tokenId,
      );
      if (_disposed) return true;
      _adTimer?.cancel();
      _adTimer = null;
      activeAdSession = null;
      adCountdownSeconds = 0;
      adCountdownNotifier.value = 0;
      if (res.wallet != null) {
        wallet = res.wallet;
      }
      successMessage =
          'Đã nhận +${res.awardedCoins} Xu từ quảng cáo thưởng!';
      return true;
    } on DomainApiException catch (e) {
      if (_disposed) return false;
      actionErrorMessage = e.message;
      return false;
    } catch (e) {
      if (_disposed) return false;
      actionErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isClaimingAd = false;
        notifyListeners();
      }
    }
  }

  Future<RedeemRewardResult?> redeemReward(CoinRewardItem item) async {
    if (redeemingCode != null) return null;
    redeemingCode = item.code;
    actionErrorMessage = null;
    successMessage = null;
    needsSignInForReward = false;
    notifyListeners();

    try {
      final res = await _coinRepository.redeemReward(item.code);
      if (_disposed) return res;
      if (res.wallet != null) {
        wallet = res.wallet;
      }
      lastRedeemResult = res;
      successMessage = res.resultSummary.isNotEmpty
          ? res.resultSummary
          : 'Đổi "${item.name}" thành công!';
      if (res.resultCode != null && res.resultCode!.isNotEmpty) {
        redemptions = [
          RewardRedemption(
            id: 'local-${DateTime.now().millisecondsSinceEpoch}',
            rewardCode: item.code,
            costCoins: item.costCoins,
            resultCode: res.resultCode,
            resultSummary: res.resultSummary,
            createdAt: DateTime.now(),
          ),
          ...redemptions,
        ];
      }
      return res;
    } on DomainApiException catch (e) {
      if (_disposed) return null;
      if (e.isUnauthorized) {
        needsSignInForReward = true;
      }
      actionErrorMessage = e.message;
      return null;
    } catch (e) {
      if (_disposed) return null;
      actionErrorMessage = formatUserError(e);
      return null;
    } finally {
      if (!_disposed) {
        redeemingCode = null;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _coinRepository.removeListener(_onCoinChanged);
    _authSession.removeListener(_onAuthChanged);
    activityBus?.removeListener(_onActivityBusChanged);
    _adTimer?.cancel();
    adCountdownNotifier.dispose();
    super.dispose();
  }
}

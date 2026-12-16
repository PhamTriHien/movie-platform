class CoinPolicy {
  const CoinPolicy({
    this.freeEpisodeLimit = 3,
    this.freeMaxResolution = '720p',
    this.episodeUnlockCostCoins = 20,
    this.adRewardCoins = 20,
    this.adRewardMinWatchSeconds = 10,
    this.dailyAdRewardLimit = 20,
  });

  final int freeEpisodeLimit;
  final String freeMaxResolution;
  final int episodeUnlockCostCoins;
  final int adRewardCoins;
  final int adRewardMinWatchSeconds;
  final int dailyAdRewardLimit;

  factory CoinPolicy.fromJson(Map<String, dynamic> json) {
    return CoinPolicy(
      freeEpisodeLimit: (json['freeEpisodeLimit'] as num?)?.toInt() ?? 3,
      freeMaxResolution: json['freeMaxResolution']?.toString() ?? '720p',
      episodeUnlockCostCoins:
          (json['episodeUnlockCostCoins'] as num?)?.toInt() ?? 20,
      adRewardCoins: (json['adRewardCoins'] as num?)?.toInt() ?? 20,
      adRewardMinWatchSeconds:
          (json['adRewardMinWatchSeconds'] as num?)?.toInt() ?? 10,
      dailyAdRewardLimit: (json['dailyAdRewardLimit'] as num?)?.toInt() ?? 20,
    );
  }
}

class CoinTransaction {
  const CoinTransaction({
    required this.id,
    required this.txType,
    required this.amount,
    required this.balanceAfter,
    required this.description,
    required this.createdAt,
    this.refType,
    this.refId,
  });

  final String id;
  final String txType;
  final int amount;
  final int balanceAfter;
  final String? refType;
  final String? refId;
  final String description;
  final DateTime createdAt;

  factory CoinTransaction.fromJson(Map<String, dynamic> json) {
    return CoinTransaction(
      id: json['id']?.toString() ?? '',
      txType: json['txType']?.toString() ?? '',
      amount: (json['amount'] as num?)?.toInt() ?? 0,
      balanceAfter: (json['balanceAfter'] as num?)?.toInt() ?? 0,
      refType: json['refType']?.toString(),
      refId: json['refId']?.toString(),
      description: json['description']?.toString() ?? '',
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now(),
    );
  }
}

class CoinWalletSummary {
  const CoinWalletSummary({
    required this.balance,
    this.lifetimeEarned = 0,
    this.lifetimeSpent = 0,
    this.streakDays = 0,
    this.dailyCheckinDate,
    this.canCheckInToday = true,
    this.nextCheckInRewardCoins = 10,
    this.dailyAdRewardsUsed = 0,
    this.dailyAdRewardLimit = 20,
    this.policy = const CoinPolicy(),
    this.unlockedEpisodeIds = const [],
    this.transactions = const [],
  });

  final int balance;
  final int lifetimeEarned;
  final int lifetimeSpent;
  final int streakDays;
  final String? dailyCheckinDate;
  final bool canCheckInToday;
  final int nextCheckInRewardCoins;
  final int dailyAdRewardsUsed;
  final int dailyAdRewardLimit;
  final CoinPolicy policy;
  final List<String> unlockedEpisodeIds;
  final List<CoinTransaction> transactions;

  int get remainingAdRewardsToday =>
      (dailyAdRewardLimit - dailyAdRewardsUsed).clamp(0, dailyAdRewardLimit);

  factory CoinWalletSummary.fromJson(Map<String, dynamic> json) {
    final rawPolicy = json['policy'];
    final rawUnlocks = (json['unlockedEpisodeIds'] as List<dynamic>?) ?? const [];
    final rawTxs = (json['transactions'] as List<dynamic>?) ??
        (json['recentTransactions'] as List<dynamic>?) ??
        const [];

    return CoinWalletSummary(
      balance: (json['balance'] as num?)?.toInt() ?? 0,
      lifetimeEarned: (json['lifetimeEarned'] as num?)?.toInt() ?? 0,
      lifetimeSpent: (json['lifetimeSpent'] as num?)?.toInt() ?? 0,
      streakDays: (json['streakDays'] as num?)?.toInt() ?? 0,
      dailyCheckinDate: json['dailyCheckinDate']?.toString(),
      canCheckInToday: (json['canCheckInToday'] as bool?) ?? true,
      nextCheckInRewardCoins:
          (json['nextCheckInRewardCoins'] as num?)?.toInt() ??
              (json['nextCheckInReward'] as num?)?.toInt() ??
              10,
      dailyAdRewardsUsed: (json['dailyAdRewardsUsed'] as num?)?.toInt() ?? 0,
      dailyAdRewardLimit: (json['dailyAdRewardLimit'] as num?)?.toInt() ?? 20,
      policy: rawPolicy is Map<String, dynamic>
          ? CoinPolicy.fromJson(rawPolicy)
          : (rawPolicy is Map
              ? CoinPolicy.fromJson(Map<String, dynamic>.from(rawPolicy))
              : const CoinPolicy()),
      unlockedEpisodeIds:
          rawUnlocks.map((e) => e.toString()).toList(growable: false),
      transactions: rawTxs
          .whereType<Map>()
          .map((item) => CoinTransaction.fromJson(
                item is Map<String, dynamic>
                    ? item
                    : Map<String, dynamic>.from(item),
              ))
          .toList(growable: false),
    );
  }
}

class CheckInResult {
  const CheckInResult({
    required this.awardedCoins,
    required this.streakDays,
    required this.balance,
    this.wallet,
  });

  final int awardedCoins;
  final int streakDays;
  final int balance;
  final CoinWalletSummary? wallet;

  factory CheckInResult.fromJson(Map<String, dynamic> json) {
    final rawWallet = json['wallet'];
    return CheckInResult(
      awardedCoins: (json['awardedCoins'] as num?)?.toInt() ?? 0,
      streakDays: (json['streakDays'] as num?)?.toInt() ?? 1,
      balance: (json['balance'] as num?)?.toInt() ?? 0,
      wallet: rawWallet is Map<String, dynamic>
          ? CoinWalletSummary.fromJson(rawWallet)
          : (rawWallet is Map
              ? CoinWalletSummary.fromJson(Map<String, dynamic>.from(rawWallet))
              : null),
    );
  }
}

class AdRewardSlot {
  const AdRewardSlot({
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

  factory AdRewardSlot.fromJson(Map<String, dynamic> json) {
    return AdRewardSlot(
      campaignId: json['campaignId']?.toString() ?? '',
      placement: json['placement']?.toString() ?? 'rewarded',
      title: json['title']?.toString() ?? 'Nhà tài trợ đồng hành',
      mediaUrl: json['mediaUrl']?.toString() ?? '',
      clickUrl: json['clickUrl']?.toString(),
      durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 15,
      skipAfterSeconds: (json['skipAfterSeconds'] as num?)?.toInt() ?? 10,
    );
  }
}

class AdRewardSession {
  const AdRewardSession({
    required this.tokenId,
    required this.rewardCoins,
    required this.minWatchSeconds,
    required this.remainingToday,
    required this.dailyLimit,
    this.adSlot,
  });

  final String tokenId;
  final int rewardCoins;
  final int minWatchSeconds;
  final int remainingToday;
  final int dailyLimit;
  final AdRewardSlot? adSlot;

  factory AdRewardSession.fromJson(Map<String, dynamic> json) {
    final rawSlot = json['adSlot'];
    return AdRewardSession(
      tokenId: json['tokenId']?.toString() ?? '',
      rewardCoins: (json['rewardCoins'] as num?)?.toInt() ?? 20,
      minWatchSeconds: (json['minWatchSeconds'] as num?)?.toInt() ?? 10,
      remainingToday: (json['remainingToday'] as num?)?.toInt() ?? 0,
      dailyLimit: (json['dailyLimit'] as num?)?.toInt() ?? 20,
      adSlot: rawSlot is Map<String, dynamic>
          ? AdRewardSlot.fromJson(rawSlot)
          : (rawSlot is Map
              ? AdRewardSlot.fromJson(Map<String, dynamic>.from(rawSlot))
              : null),
    );
  }
}

class AdRewardCompleteResult {
  const AdRewardCompleteResult({
    required this.awardedCoins,
    required this.balance,
    this.unlockedEpisodeId,
    this.wallet,
  });

  final int awardedCoins;
  final int balance;
  final String? unlockedEpisodeId;
  final CoinWalletSummary? wallet;

  factory AdRewardCompleteResult.fromJson(Map<String, dynamic> json) {
    final rawWallet = json['wallet'];
    return AdRewardCompleteResult(
      awardedCoins: (json['awardedCoins'] as num?)?.toInt() ?? 0,
      balance: (json['balance'] as num?)?.toInt() ?? 0,
      unlockedEpisodeId: json['unlockedEpisodeId']?.toString(),
      wallet: rawWallet is Map<String, dynamic>
          ? CoinWalletSummary.fromJson(rawWallet)
          : (rawWallet is Map
              ? CoinWalletSummary.fromJson(Map<String, dynamic>.from(rawWallet))
              : null),
    );
  }
}

class EpisodeUnlockStatus {
  const EpisodeUnlockStatus({
    required this.titleSlug,
    this.freeEpisodeLimit = 3,
    this.unlockCostCoins = 20,
    this.unlockedEpisodeIds = const [],
    this.unlockedEpisodeNumbers = const [],
  });

  final String titleSlug;
  final int freeEpisodeLimit;
  final int unlockCostCoins;
  final List<String> unlockedEpisodeIds;
  final List<int> unlockedEpisodeNumbers;

  factory EpisodeUnlockStatus.fromJson(Map<String, dynamic> json) {
    final rawIds = (json['unlockedEpisodeIds'] as List<dynamic>?) ?? const [];
    final rawNumbers =
        (json['unlockedEpisodeNumbers'] as List<dynamic>?) ?? const [];
    return EpisodeUnlockStatus(
      titleSlug: json['titleSlug']?.toString() ?? '',
      freeEpisodeLimit: (json['freeEpisodeLimit'] as num?)?.toInt() ?? 3,
      unlockCostCoins: (json['unlockCostCoins'] as num?)?.toInt() ?? 20,
      unlockedEpisodeIds:
          rawIds.map((e) => e.toString()).toList(growable: false),
      unlockedEpisodeNumbers: rawNumbers
          .map((e) => e is num ? e.toInt() : int.tryParse(e.toString()))
          .whereType<int>()
          .where((n) => n > 0)
          .toList(growable: false),
    );
  }
}

class UnlockEpisodeResult {
  const UnlockEpisodeResult({
    required this.unlocked,
    required this.episodeId,
    this.alreadyUnlocked = false,
    this.coinsSpent = 0,
    this.wallet,
  });

  final bool unlocked;
  final String episodeId;
  final bool alreadyUnlocked;
  final int coinsSpent;
  final CoinWalletSummary? wallet;

  factory UnlockEpisodeResult.fromJson(Map<String, dynamic> json) {
    final rawWallet = json['wallet'];
    return UnlockEpisodeResult(
      unlocked: (json['unlocked'] as bool?) ?? false,
      episodeId: json['episodeId']?.toString() ?? '',
      alreadyUnlocked: (json['alreadyUnlocked'] as bool?) ?? false,
      coinsSpent: (json['coinsSpent'] as num?)?.toInt() ?? 0,
      wallet: rawWallet is Map<String, dynamic>
          ? CoinWalletSummary.fromJson(rawWallet)
          : (rawWallet is Map
              ? CoinWalletSummary.fromJson(Map<String, dynamic>.from(rawWallet))
              : null),
    );
  }
}

class CoinRewardItem {
  const CoinRewardItem({
    required this.code,
    required this.name,
    required this.description,
    required this.rewardType,
    required this.costCoins,
    required this.rewardValue,
    this.isActive = true,
  });

  final String code;
  final String name;
  final String description;
  final String rewardType;
  final int costCoins;
  final int rewardValue;
  final bool isActive;

  bool get requiresSignIn => rewardType == 'vip_days';

  factory CoinRewardItem.fromJson(Map<String, dynamic> json) {
    return CoinRewardItem(
      code: json['code']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      rewardType: json['rewardType']?.toString() ?? 'vip_days',
      costCoins: (json['costCoins'] as num?)?.toInt() ?? 0,
      rewardValue: (json['rewardValue'] as num?)?.toInt() ?? 0,
      isActive: (json['isActive'] as bool?) ?? true,
    );
  }
}

class RewardRedemption {
  const RewardRedemption({
    required this.id,
    required this.rewardCode,
    required this.costCoins,
    required this.resultSummary,
    required this.createdAt,
    this.resultCode,
  });

  final String id;
  final String rewardCode;
  final int costCoins;
  final String? resultCode;
  final String resultSummary;
  final DateTime createdAt;

  factory RewardRedemption.fromJson(Map<String, dynamic> json) {
    return RewardRedemption(
      id: json['id']?.toString() ?? '',
      rewardCode: json['rewardCode']?.toString() ?? '',
      costCoins: (json['costCoins'] as num?)?.toInt() ?? 0,
      resultCode: json['resultCode']?.toString(),
      resultSummary: json['resultSummary']?.toString() ?? '',
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now(),
    );
  }
}

class CoinRewardsCatalog {
  const CoinRewardsCatalog({
    required this.rewards,
    this.redemptions = const [],
  });

  final List<CoinRewardItem> rewards;
  final List<RewardRedemption> redemptions;

  factory CoinRewardsCatalog.fromJson(Map<String, dynamic> json) {
    final rawRewards = (json['rewards'] as List<dynamic>?) ??
        (json['items'] as List<dynamic>?) ??
        const [];
    final rawRedemptions =
        (json['redemptions'] as List<dynamic>?) ?? const [];

    return CoinRewardsCatalog(
      rewards: rawRewards
          .whereType<Map>()
          .map((item) => CoinRewardItem.fromJson(
                item is Map<String, dynamic>
                    ? item
                    : Map<String, dynamic>.from(item),
              ))
          .toList(growable: false),
      redemptions: rawRedemptions
          .whereType<Map>()
          .map((item) => RewardRedemption.fromJson(
                item is Map<String, dynamic>
                    ? item
                    : Map<String, dynamic>.from(item),
              ))
          .toList(growable: false),
    );
  }
}

class RedeemRewardResult {
  const RedeemRewardResult({
    required this.redeemed,
    required this.resultSummary,
    this.reward,
    this.resultCode,
    this.wallet,
  });

  final bool redeemed;
  final CoinRewardItem? reward;
  final String? resultCode;
  final String resultSummary;
  final CoinWalletSummary? wallet;

  factory RedeemRewardResult.fromJson(Map<String, dynamic> json) {
    final rawReward = json['reward'];
    final rawWallet = json['wallet'];
    return RedeemRewardResult(
      redeemed: (json['redeemed'] as bool?) ?? false,
      reward: rawReward is Map<String, dynamic>
          ? CoinRewardItem.fromJson(rawReward)
          : (rawReward is Map
              ? CoinRewardItem.fromJson(Map<String, dynamic>.from(rawReward))
              : null),
      resultCode: json['resultCode']?.toString(),
      resultSummary: json['resultSummary']?.toString() ?? '',
      wallet: rawWallet is Map<String, dynamic>
          ? CoinWalletSummary.fromJson(rawWallet)
          : (rawWallet is Map
              ? CoinWalletSummary.fromJson(Map<String, dynamic>.from(rawWallet))
              : null),
    );
  }
}

class LockedEpisodeDetails {
  const LockedEpisodeDetails({
    required this.code,
    required this.episodeId,
    required this.episodeNumber,
    this.freeEpisodeLimit = 3,
    this.requiredCoins = 20,
    this.currentBalance = 0,
    this.adRewardCoins = 20,
    this.adMinWatchSeconds = 10,
  });

  final String code;
  final String episodeId;
  final int episodeNumber;
  final int freeEpisodeLimit;
  final int requiredCoins;
  final int currentBalance;
  final int adRewardCoins;
  final int adMinWatchSeconds;

  bool get hasEnoughCoins => currentBalance >= requiredCoins;

  LockedEpisodeDetails copyWith({int? currentBalance}) {
    return LockedEpisodeDetails(
      code: code,
      episodeId: episodeId,
      episodeNumber: episodeNumber,
      freeEpisodeLimit: freeEpisodeLimit,
      requiredCoins: requiredCoins,
      currentBalance: currentBalance ?? this.currentBalance,
      adRewardCoins: adRewardCoins,
      adMinWatchSeconds: adMinWatchSeconds,
    );
  }

  factory LockedEpisodeDetails.fromDetails(
    Map<String, dynamic> details, {
    String fallbackEpisodeId = '',
    int fallbackEpisodeNumber = 4,
  }) {
    return LockedEpisodeDetails(
      code: details['code']?.toString() ?? 'EPISODE_LOCKED',
      episodeId: details['episodeId']?.toString() ?? fallbackEpisodeId,
      episodeNumber:
          (details['episodeNumber'] as num?)?.toInt() ?? fallbackEpisodeNumber,
      freeEpisodeLimit: (details['freeEpisodeLimit'] as num?)?.toInt() ?? 3,
      requiredCoins: (details['requiredCoins'] as num?)?.toInt() ?? 20,
      currentBalance: (details['currentBalance'] as num?)?.toInt() ?? 0,
      adRewardCoins: (details['adRewardCoins'] as num?)?.toInt() ?? 20,
      adMinWatchSeconds: (details['adMinWatchSeconds'] as num?)?.toInt() ?? 10,
    );
  }
}

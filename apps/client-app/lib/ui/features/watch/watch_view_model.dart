import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../core/platform/platform_info.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/coin_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/offline_repository.dart';
import '../../../data/repositories/playback_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/review_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/repositories/watch_party_repository.dart';
import '../../../domain/models/api_error.dart';
import '../../../domain/models/app_settings.dart';
import '../../../domain/models/coin_models.dart';
import '../../../domain/models/commercial_models.dart';
import '../../../domain/models/offline_models.dart';
import '../../../domain/models/playback_models.dart';
import '../../../domain/models/review_models.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../../domain/ports/window_control_port.dart';
import '../../../domain/models/offline_vault_models.dart';
import '../../../player/ai_dubbing_engine.dart';
import '../../../player/ai_dubbing_models.dart';
import '../../../player/app_player_engine.dart';
import '../../core/user_error_formatter.dart';
import '../../core/vi_text_matcher.dart';

part 'watch_view_model_subtitles_dub.dart';
part 'watch_view_model_community.dart';
part 'watch_view_model_commercial_party.dart';

enum SleepTimerPreset {
  off('Tắt', null),
  min15('15p', 15),
  min30('30p', 30),
  min45('45p', 45),
  min60('60p', 60),
  endOfEpisode('Hết tập này', null);

  const SleepTimerPreset(this.label, this.minutes);

  final String label;
  final int? minutes;
}

enum GestureFeedbackKind { brightness, volume }

class WatchViewModel extends ChangeNotifier {
  WatchViewModel({
    required this.slug,
    this.initialEpisodeId,
    this.offlineId,
    this.initialPartyCode,
    required this._catalogRepository,
    required this._playbackRepository,
    required this._offlineRepository,
    required this._authSession,
    required this._windowControl,
    required this._playerEngine,
    AiDubbingEngine? aiDubbingEngine,
    this.settingsRepository,
    this.profileRepository,
    this.reviewRepository,
    this.commercialRepository,
    this.watchPartyRepository,
    this.coinRepository,
    this.activityBus,
  }) : _aiDubbingEngine = aiDubbingEngine ?? createAiDubbingEngine() {
    _lastEntitlementVersion = activityBus?.entitlementVersion ?? 0;
    coinRepository?.addListener(_onCoinRepositoryChanged);
    activityBus?.addListener(_onActivityBusChanged);
  }

  void _onActivityBusChanged() {
    if (_disposed) return;
    final bus = activityBus;
    if (bus == null || bus.entitlementVersion == _lastEntitlementVersion) {
      return;
    }
    _lastEntitlementVersion = bus.entitlementVersion;
    final slugValue = detail?.slug ?? slug;
    if (slugValue.isNotEmpty) {
      unawaited(_loadCoinContext(slugValue));
    }
  }

  void _onCoinRepositoryChanged() {
    if (_disposed) return;
    final wallet = coinRepository?.currentWallet;
    if (wallet == null) {
      coinBalance = null;
      unlockedEpisodeIds.clear();
      unlockedEpisodeNumbers.clear();
      notifyListeners();
      return;
    }
    coinBalance = wallet.balance;
    if (wallet.unlockedEpisodeIds.isNotEmpty) {
      unlockedEpisodeIds.addAll(wallet.unlockedEpisodeIds);
    }
    notifyListeners();
  }

  final String slug;
  final String? initialEpisodeId;
  final String? offlineId;
  final String? initialPartyCode;

  final CatalogRepository _catalogRepository;
  final PlaybackRepository _playbackRepository;
  final OfflineRepository _offlineRepository;
  final AuthSessionPort _authSession;
  final WindowControlPort _windowControl;
  final AppPlayerEngine _playerEngine;
  final AiDubbingEngine _aiDubbingEngine;
  final SettingsRepository? settingsRepository;
  final ProfileRepository? profileRepository;
  final ReviewRepository? reviewRepository;
  final CommercialRepository? commercialRepository;
  final WatchPartyRepository? watchPartyRepository;
  final CoinRepository? coinRepository;
  final UserActivityBus? activityBus;
  int _lastEntitlementVersion = 0;

  AppPlayerEngine get playerEngine => _playerEngine;

  bool isLoading = true;
  bool isFullscreen = PlatformInfo.isAndroidTv;
  bool isAlwaysOnTop = false;
  bool showControls = true;
  bool isTouchLocked = false;
  bool autoNextEnabled = true;
  bool autoSkipIntro = false;
  String audioEnhancementMode = 'normal';
  bool concurrentLimitReached = false;
  List<ActivePlaybackSession> activeConcurrentSessions = const [];
  bool isTakingOverSession = false;
  final ValueNotifier<int?> autoNextCountdownNotifier =
      ValueNotifier<int?>(null);
  int? get autoNextCountdownSeconds => autoNextCountdownNotifier.value;
  set autoNextCountdownSeconds(int? value) =>
      autoNextCountdownNotifier.value = value;
  SleepTimerPreset sleepTimerPreset = SleepTimerPreset.off;
  final ValueNotifier<Duration?> sleepTimerRemainingNotifier =
      ValueNotifier<Duration?>(null);
  Duration? get sleepTimerRemaining => sleepTimerRemainingNotifier.value;
  set sleepTimerRemaining(Duration? value) =>
      sleepTimerRemainingNotifier.value = value;
  static const List<String> allowedAspectRatioPresets = [
    'default',
    '16:9',
    '4:3',
    '21:9',
    'zoom',
  ];

  VideoFitMode fitMode = VideoFitMode.contain;
  String aspectRatioPreset = 'default';
  Duration? abLoopStart;
  Duration? abLoopEnd;
  bool _isLoopSeeking = false;
  bool statsOverlayVisible = false;
  final ValueNotifier<PlaybackStats?> playbackStatsNotifier =
      ValueNotifier<PlaybackStats?>(null);
  Timer? _statsTimer;
  String? kidsRestrictedMessage;
  bool isSubmittingSkipMarkers = false;
  List<StoryBibleEntry> storyBibleEntries = const [];
  bool isLoadingStoryBible = false;
  bool isSavingStoryBible = false;
  String? storyBibleError;
  String? selectedSourceId;
  double screenBrightness = 0.5;
  GestureFeedbackKind? gestureFeedbackKind;
  double? gestureFeedbackValue;
  final ValueNotifier<String?> gestureFeedbackNotifier =
      ValueNotifier<String?>(null);
  String? get gestureFeedbackLabel => gestureFeedbackNotifier.value;
  set gestureFeedbackLabel(String? value) =>
      gestureFeedbackNotifier.value = value;
  final ValueNotifier<String?> playerNoticeNotifier =
      ValueNotifier<String?>(null);
  String? get playerNotice => playerNoticeNotifier.value;
  String? seekFeedbackLabel;
  bool seekFeedbackIsForward = true;
  double _lastNonZeroVolume = 1.0;
  double _userTargetVolume = 1.0;
  bool _isOriginalAudioDucked = false;
  bool _isRestoringDuckVolume = false;
  String? errorMessage;
  TitleDetail? detail;
  EpisodeItem? currentEpisode;
  PlaybackSession? activeSession;
  LocalOfflineRecord? offlineRecord;
  SubtitleTrack? selectedSubtitle;
  SubtitleTrack? secondarySubtitle;
  final ValueNotifier<String?> secondarySubtitleTextNotifier =
      ValueNotifier<String?>(null);
  List<SubtitleCue> _secondarySubtitleCues = const [];
  double _secondarySubtitleMaxDurationSec = 0.0;
  int _secondarySubtitleEpoch = 0;
  List<SubtitleCue> primarySubtitleCues = const [];
  int _primarySubtitleCuesEpoch = 0;
  bool isLoadingPrimarySubtitleCues = false;
  final Map<String, double> _episodeSubtitleDelayCache = <String, double>{};
  bool subtitlesEnabled = true;
  List<SubtitleTrack> _discoveredSubtitles = [];
  List<SubtitleTrack> externalSubtitles = [];
  double subtitleDelaySeconds = 0.0;
  bool isSearchingSubtitles = false;
  bool isTranslatingSubtitle = false;
  bool isGeneratingAiSubtitles = false;
  String? aiSubtitleStatusMessage;
  double? aiSubtitleProgress;
  static final RegExp _wsRegex = RegExp(r'\s+');

  String? _activeAiSubtitleJobId;
  int _aiSubtitleJobEpoch = 0;
  int _lastAppliedAiSubRevision = 0;
  String? _lastAppliedAiSubJobId;
  int _lastAiSubCueCount = 0;
  int _lastAiSubProcessedSeconds = 0;
  int _consecutiveAiSubPollErrors = 0;
  bool _isPollingAiSubtitles = false;
  Timer? _aiSubtitlePollTimer;
  List<List<double>> _coveredAiSubtitleRanges = const [];
  DateTime? _lastAutoRetargetAt;
  int? _pendingRetargetSeconds;
  Timer? _retargetCooldownTimer;
  Timer? _aiDubPrefetchDebounceTimer;
  Future<List<SubtitleTrack>>? _inFlightSubtitleSearchFuture;
  String? _inFlightSubtitleSearchEpisodeId;
  int _inFlightSubtitleSearchToken = 0;
  bool isAiDubbingEnabled = false;
  AiDubVoiceProfile aiDubVoice = AiDubVoiceProfile.female;
  double aiDubSpeechRate = kDefaultAiDubSpeechRate;
  AiDubState aiDubState = AiDubState.idle;
  String? aiDubError;
  int _consecutiveAiDubTtsErrors = 0;
  bool aiDubAutoplayBlocked = false;
  bool _isAiDubSpeaking = false;
  String? _activeSpokenCueKey;
  double _lastSpokenCueStartSeconds = -1.0;
  double _lastSpokenCueEndSeconds = -1.0;
  String? _lastSpokenNormalizedText;
  final Set<String> _spokenCueKeys = <String>{};
  int _aiDubPlaybackEpoch = 0;
  List<AiDubCue> _aiDubCues = const [];
  List<String> _aiDubNormalizedTexts = const [];
  List<String> _aiDubCueKeys = const [];
  double _maxAiDubCueDurationSeconds = 0.0;
  final ValueNotifier<String?> aiDubActiveCueNotifier =
      ValueNotifier<String?>(null);
  String? get aiDubActiveCueText => aiDubActiveCueNotifier.value;
  set aiDubActiveCueText(String? value) => aiDubActiveCueNotifier.value = value;
  double aiDubVolume = 1.0;
  double aiDubOriginalDuckRatio = 0.2;
  Duration _lastObservedPosition = Duration.zero;
  String? _loadedDubCueUrl;
  PlayerSnapshot playerSnapshot = const PlayerSnapshot();
  final ValueNotifier<PlayerSnapshot> playbackSnapshotNotifier =
      ValueNotifier<PlayerSnapshot>(const PlayerSnapshot());
  SubtitleStyleConfig _subtitleStyle = const SubtitleStyleConfig();

  bool isInWatchlist = false;
  bool isTogglingWatchlist = false;
  bool isCurrentEpisodeDownloaded = false;
  bool isDownloadingCurrentEpisode = false;
  double? currentEpisodeDownloadProgress;

  TitleReviewsResponse? reviewsResponse;
  bool isLoadingReviews = false;
  bool isLoadingMoreReviews = false;
  bool isSubmittingReview = false;
  String? reviewsErrorMessage;
  String? reviewActionErrorMessage;
  int _reviewsPage = 1;

  EpisodeCommentsResponse? episodeCommentsResponse;
  bool isLoadingEpisodeComments = false;
  bool isLoadingMoreEpisodeComments = false;
  bool isSubmittingEpisodeComment = false;
  String? episodeCommentsErrorMessage;
  String? episodeCommentActionErrorMessage;
  bool commentsOnlyCurrentEpisode = true;
  int _episodeCommentsPage = 1;
  static const int _communityPageSize = 15;

  EpisodeCommentItem? replyingToComment;
  bool commentIsSpoiler = false;
  final Set<String> revealedSpoilerCommentIds = <String>{};

  AdSlotItem? activeAdSlot;
  final ValueNotifier<int> adSecondsRemainingNotifier = ValueNotifier<int>(0);
  int get adSecondsRemaining => adSecondsRemainingNotifier.value;
  set adSecondsRemaining(int value) => adSecondsRemainingNotifier.value = value;
  int adElapsedSeconds = 0;
  Timer? _adTimer;

  LockedEpisodeDetails? lockedEpisodeDetails;
  bool isUnlockingWithCoins = false;
  bool isStartingUnlockAd = false;
  bool isClaimingUnlockAd = false;
  String? unlockErrorMessage;
  AdRewardSession? activeUnlockAdSession;
  int adCountdownSeconds = 0;
  Timer? _unlockAdTimer;
  final Set<String> unlockedEpisodeIds = <String>{};
  final Set<int> unlockedEpisodeNumbers = <int>{};
  int? coinBalance;

  WatchPartyRoom? watchPartyRoom;
  List<WatchPartyParticipant> watchPartyParticipants = const [];
  List<WatchPartyChatMessage> watchPartyMessages = const [];
  bool watchPartyIsHost = false;
  bool watchPartySyncEnabled = true;
  bool isWatchPartyConnecting = false;
  String? watchPartyErrorMessage;
  String? watchPartySelfClientId;
  final ValueNotifier<List<WatchPartyReaction>> watchPartyReactionsNotifier =
      ValueNotifier<List<WatchPartyReaction>>(const []);
  StreamSubscription<WatchPartyWsEvent>? _watchPartySub;
  Timer? _watchPartyHostSyncTimer;
  final Set<Timer> _watchPartyReactionTimers = <Timer>{};
  bool _hasAttemptedInitialPartyJoin = false;
  String? _watchPartyHostToken;
  String? _syncingWatchPartyEpisodeId;

  DateTime? _episodeLoadStartedAt;
  bool _startupTelemetrySent = false;
  bool _wasBuffering = false;

  StreamSubscription<PlayerSnapshot>? _snapshotSub;
  Timer? _heartbeatTimer;
  Timer? _controlsTimer;
  Timer? _seekFeedbackTimer;
  Timer? _gestureFeedbackTimer;
  Timer? _autoNextTimer;
  Timer? _sleepTimer;
  VaultProxySession? _vaultSession;
  bool _disposed = false;
  int _playbackEpoch = 0;
  int _subtitleSearchEpoch = 0;
  int _subtitleImportEpoch = 0;
  int _aiDubCueLoadEpoch = 0;
  int _episodeCommentsEpoch = 0;
  int _reviewsEpoch = 0;
  String? _loadedMediaEpisodeId;
  bool _engineInitialized = false;
  Duration? _pendingResumePosition;
  Future<void>? _inFlightExitFlush;
  bool _isAiDubEnginePaused = false;
  bool _wasPlaying = false;
  bool _brightnessAdjusted = false;
  bool _appliedDefaultQualityForEpisode = false;
  PlayerStatus _lastStatus = PlayerStatus.idle;
  final Set<String> _failedSourceIdsForEpisode = <String>{};
  bool _isAutoFailingOver = false;
  String? _prewarmedNextForEpisodeId;
  bool _lastKeepScreenOn = false;
  Timer? _settingsSaveTimer;
  AppSettings? _pendingSettingsSave;
  Timer? _playerNoticeTimer;
  String? _autoSkippedIntroEpisodeId;
  double? _speedBeforeTemporaryBoost;
  bool? _lastPipIsPlaying;
  bool? _lastPipAutoEnter;
  String? _lastMediaMetadataSignature;

  SubtitleStyleConfig get subtitleStyle => _subtitleStyle;

  int get aiDubCueCount => _aiDubCues.length;

  List<SubtitleTrack> get allSubtitles {
    final seenUrls = <String>{};
    final out = <SubtitleTrack>[];
    for (final list in [
      activeSession?.subtitles ?? const <SubtitleTrack>[],
      _discoveredSubtitles,
      externalSubtitles,
    ]) {
      for (final sub in list) {
        if (seenUrls.add(sub.url)) {
          out.add(sub);
        }
      }
    }
    return out;
  }

  double get volume => isAiDubbingEnabled && _isOriginalAudioDucked
      ? _userTargetVolume
      : playerSnapshot.volume;
  bool get isMuted => volume <= 0.001;
  List<PlaybackSource> get availableSources =>
      activeSession?.sources ?? const [];
  PlaybackSource? get activeSource {
    final sourceId = selectedSourceId;
    if (sourceId == null) return null;
    return availableSources.cast<PlaybackSource?>().firstWhere(
          (s) => s?.id == sourceId,
          orElse: () => null,
        );
  }

  String _resolvePlayableUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.startsWith('/v1/') ||
        trimmed == '/v1' ||
        trimmed.startsWith('/v1?')) {
      final base =
          _authSession.apiBaseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
      return '$base$trimmed';
    }
    return trimmed;
  }

  String? get activeEmbedUrl {
    final streamType =
        (activeSource?.streamType ?? activeSession?.streamType ?? '').toLowerCase();
    if (streamType != 'embed') return null;

    final source = activeSource;
    if (source != null) {
      if (source.manifestUrl.isNotEmpty) {
        return _resolvePlayableUrl(source.manifestUrl);
      }
      if (source.directManifestUrl.isNotEmpty) {
        return _resolvePlayableUrl(source.directManifestUrl);
      }
    }

    final session = activeSession;
    if (session == null) return null;
    if (session.manifestUrl.isNotEmpty) {
      return _resolvePlayableUrl(session.manifestUrl);
    }
    return session.directManifestUrl.isNotEmpty
        ? _resolvePlayableUrl(session.directManifestUrl)
        : null;
  }

  String? get activeDirectEmbedFallbackUrl {
    final streamType =
        (activeSource?.streamType ?? activeSession?.streamType ?? '').toLowerCase();
    if (streamType != 'embed') return null;

    final sourceDirect = activeSource?.directManifestUrl.trim();
    if (sourceDirect != null && sourceDirect.isNotEmpty) {
      return _resolvePlayableUrl(sourceDirect);
    }
    final sessionDirect = activeSession?.directManifestUrl.trim();
    if (sessionDirect != null && sessionDirect.isNotEmpty) {
      return _resolvePlayableUrl(sessionDirect);
    }
    return null;
  }

  PlaybackCapabilities get capabilities {
    if (offlineRecord != null) return PlaybackCapabilities.offlineLocal();
    final session = activeSession;
    if (session != null) {
      final streamIsEmbed =
          (activeSource?.streamType ?? session.streamType).toLowerCase() ==
              'embed';
      if (streamIsEmbed && session.capabilities.supportsNativeControls) {
        return PlaybackCapabilities.fallback(
          isEmbed: true,
          isWeb: PlatformInfo.isWeb,
        );
      }
      return session.capabilities;
    }
    return PlaybackCapabilities.fallback(
      isEmbed: activeEmbedUrl != null,
      isWeb: PlatformInfo.isWeb,
    );
  }

  List<VideoQualityOption> get videoQualities => playerSnapshot.videoQualities;
  String get selectedQualityId => playerSnapshot.selectedQualityId;
  List<AudioTrackOption> get audioTracks => playerSnapshot.audioTracks;
  String? get selectedAudioTrackId => playerSnapshot.selectedAudioTrackId;
  int get maxAllowedResolutionHeight =>
      activeSession?.maxAllowedResolutionHeight ?? 2160;
  bool get hasUnlimitedEpisodesAccess =>
      (activeSession?.entitlement.isPremium ?? false) ||
      (activeSession?.entitlement.hasRental ?? false);
  int get freeEpisodeLimit => activeSession?.entitlement.freeEpisodeLimit ?? 3;

  int? qualityHeightOf(VideoQualityOption option) {
    if (option.height != null) return option.height;
    if (option.id == 'auto') return null;
    final match = RegExp(r'(\d{3,4})').firstMatch('${option.id} ${option.label}');
    return match != null ? int.tryParse(match.group(1)!) : null;
  }

  bool isQualityLocked(VideoQualityOption option) {
    if (activeSession == null) return false;
    final h = qualityHeightOf(option);
    if (h == null) return false;
    return h > maxAllowedResolutionHeight;
  }

  bool isEpisodeLockedInList(EpisodeItem ep) {
    if (detail?.type != TitleType.series) return false;
    if (hasUnlimitedEpisodesAccess) return false;
    if (ep.isFreePreview || ep.episodeNumber <= freeEpisodeLimit) return false;
    return !unlockedEpisodeIds.contains(ep.id) &&
        !unlockedEpisodeNumbers.contains(ep.episodeNumber);
  }

  bool isEpisodeUnlockedByCoins(EpisodeItem ep) {
    if (detail?.type != TitleType.series) return false;
    if (hasUnlimitedEpisodesAccess) return false;
    if (ep.isFreePreview || ep.episodeNumber <= freeEpisodeLimit) return false;
    return unlockedEpisodeIds.contains(ep.id) ||
        unlockedEpisodeNumbers.contains(ep.episodeNumber);
  }

  bool get isAutoNextCountdownActive => autoNextCountdownSeconds != null;
  bool get canSkipAd =>
      activeAdSlot != null &&
      adElapsedSeconds >= activeAdSlot!.skipAfterSeconds;

  bool get hasExplicitIntroMarkers =>
      activeSession?.skipMarkers?.introEndSeconds != null;

  bool get shouldShowSkipIntro {
    if (!capabilities.supportsNativeControls ||
        offlineRecord != null ||
        activeAdSlot != null) {
      return false;
    }
    final markers = activeSession?.skipMarkers;
    final introEnd = markers?.introEndSeconds;
    if (introEnd == null) return false;
    final posSec = playerSnapshot.position.inSeconds;
    final start = markers!.introStartSeconds ?? 0;
    return posSec >= start && posSec < introEnd;
  }

  bool get isInIntroWindow {
    if (!capabilities.supportsNativeControls ||
        offlineRecord != null ||
        activeAdSlot != null) {
      return false;
    }
    final posSec = playerSnapshot.position.inSeconds;
    final markers = activeSession?.skipMarkers;
    if (markers?.introEndSeconds != null) {
      final start = markers!.introStartSeconds ?? 0;
      final end = markers.introEndSeconds!;
      return posSec >= start && posSec < end;
    }
    if (detail?.type == TitleType.series) {
      return posSec >= 5 && posSec < 180;
    }
    return false;
  }

  Future<void> skipIntro() async {
    final markers = activeSession?.skipMarkers;
    final introEnd = markers?.introEndSeconds;
    if (introEnd == null) return;
    var targetSec = introEnd;
    final maxSec = playerSnapshot.duration.inSeconds;
    if (maxSec > 0 && targetSec > maxSec) {
      targetSec = maxSec;
    }
    await seekTo(Duration(seconds: targetSec));
  }

  bool get isInOutroWindow {
    if (!capabilities.supportsNativeControls ||
        offlineRecord != null ||
        activeAdSlot != null) {
      return false;
    }
    if (nextEpisode == null || isAutoNextCountdownActive) return false;
    final outroStart = activeSession?.skipMarkers?.outroStartSeconds;
    if (outroStart == null) return false;
    return playerSnapshot.position.inSeconds >= outroStart;
  }

  bool get isAbLoopActive =>
      abLoopStart != null && abLoopEnd != null && abLoopEnd! > abLoopStart!;

  bool get isHudPinned =>
      isLoading ||
      errorMessage != null ||
      kidsRestrictedMessage != null ||
      lockedEpisodeDetails != null ||
      (capabilities.supportsNativeControls &&
          (playerSnapshot.status == PlayerStatus.error ||
              isAutoNextCountdownActive ||
              !playerSnapshot.isPlaying));

  bool get areControlsVisible =>
      !isTouchLocked && (showControls || isHudPinned);

  bool get isUnlockChipVisible =>
      isTouchLocked && (showControls || isHudPinned);

  EpisodeItem? get nextEpisode {
    final episodes = detail?.allEpisodes;
    final current = currentEpisode;
    if (episodes == null || current == null) return null;
    final index = episodes.indexWhere((e) => e.id == current.id);
    if (index < 0 || index + 1 >= episodes.length) return null;
    return episodes[index + 1];
  }

  bool get hasNextEpisode => nextEpisode != null;

  EpisodeItem? get previousEpisode {
    final episodes = detail?.allEpisodes;
    final current = currentEpisode;
    if (episodes == null || current == null) return null;
    final index = episodes.indexWhere((e) => e.id == current.id);
    if (index <= 0) return null;
    return episodes[index - 1];
  }

  bool get hasPreviousEpisode => previousEpisode != null;

  String get defaultAuthorName {
    final email = _authSession.currentEmail?.trim();
    if (email != null && email.isNotEmpty) {
      final prefix = email.split('@').first.trim();
      if (prefix.isNotEmpty) return prefix;
    }
    return 'Khán giả';
  }

  SubtitleStyleConfig _styleFromSettings(AppSettings s) {
    return SubtitleStyleConfig(
      fontSize: s.subtitleFontSize,
      colorHex: s.subtitleColorHex,
      backgroundOpacity: s.subtitleBgOpacity,
      outlineEnabled: s.subtitleOutlineEnabled,
      bottomOffset: s.subtitleBottomOffset,
    );
  }

  VideoFitMode _fitModeFromSettings(String value) {
    switch (value) {
      case 'cover':
        return VideoFitMode.cover;
      case 'fill':
        return VideoFitMode.fill;
      case 'contain':
      default:
        return VideoFitMode.contain;
    }
  }

  String _fitModeToSettings(VideoFitMode mode) {
    switch (mode) {
      case VideoFitMode.cover:
        return 'cover';
      case VideoFitMode.fill:
        return 'fill';
      case VideoFitMode.contain:
        return 'contain';
    }
  }

  AiDubVoiceProfile _voiceFromSettings(String? voiceId) {
    if (voiceId == null || voiceId.isEmpty) return AiDubVoiceProfile.female;
    return AiDubVoiceProfile.values.firstWhere(
      (v) => v.id == voiceId,
      orElse: () => AiDubVoiceProfile.female,
    );
  }

  void _saveSettingsImmediate(AppSettings Function(AppSettings current) updater) {
    final repo = settingsRepository;
    if (repo == null) return;
    _settingsSaveTimer?.cancel();
    _settingsSaveTimer = null;
    final base = _pendingSettingsSave ?? repo.current;
    _pendingSettingsSave = null;
    unawaited(repo.update(updater(base)));
  }

  void _scheduleSettingsSave(AppSettings Function(AppSettings current) updater) {
    final repo = settingsRepository;
    if (repo == null) return;
    final base = _pendingSettingsSave ?? repo.current;
    _pendingSettingsSave = updater(base);
    _settingsSaveTimer?.cancel();
    _settingsSaveTimer = Timer(const Duration(milliseconds: 350), () {
      final pending = _pendingSettingsSave;
      _pendingSettingsSave = null;
      _settingsSaveTimer = null;
      if (pending != null && !_disposed) {
        unawaited(repo.update(pending));
      }
    });
  }

  void _setKeepScreenOn(bool enabled) {
    if (_lastKeepScreenOn == enabled) return;
    _lastKeepScreenOn = enabled;
    unawaited(_windowControl.setKeepScreenOn(enabled));
  }

  void _showPlayerNotice(String message) {
    _playerNoticeTimer?.cancel();
    playerNoticeNotifier.value = message;
    _playerNoticeTimer = Timer(const Duration(milliseconds: 3500), () {
      if (_disposed) return;
      playerNoticeNotifier.value = null;
    });
  }

  void showNotice(String message) {
    if (_disposed || message.trim().isEmpty) return;
    _showPlayerNotice(message.trim());
  }

  String? _currentMediaSubtitle() {
    final offline = offlineRecord;
    if (offline != null) {
      final label = offline.episodeTitle.trim();
      return label.isNotEmpty ? label : null;
    }
    final ep = currentEpisode;
    if (ep == null) return null;
    final genericLabel = 'Tập ${ep.episodeNumber}';
    final epTitle = ep.title.trim();
    final hasMeaningfulTitle = epTitle.isNotEmpty &&
        epTitle.toLowerCase() != genericLabel.toLowerCase() &&
        epTitle.toLowerCase() != 'full';
    if (hasMeaningfulTitle) {
      return '$genericLabel · $epTitle';
    }
    final episodesCount = detail?.allEpisodes.length ?? 0;
    return episodesCount <= 1 ? null : genericLabel;
  }

  String? _currentMediaArtworkUrl() {
    final raw = offlineRecord?.posterUrl ??
        detail?.backdropUrl ??
        detail?.posterUrl;
    if (raw == null || raw.trim().isEmpty) return null;
    return _resolvePlayableUrl(raw);
  }

  void _syncWindowMediaAndPipState({bool forceMetadata = false}) {
    if (_disposed) return;
    final isPlaying = capabilities.supportsNativeControls &&
        playerSnapshot.isPlaying &&
        activeAdSlot == null &&
        lockedEpisodeDetails == null;
    final autoEnter = isPlaying &&
        capabilities.supportsNativeControls &&
        !PlatformInfo.isAndroidTv;
    if (_lastPipIsPlaying != isPlaying || _lastPipAutoEnter != autoEnter) {
      _lastPipIsPlaying = isPlaying;
      _lastPipAutoEnter = autoEnter;
      unawaited(
        _windowControl
            .setPipPlaybackState(
              isPlaying: isPlaying,
              autoEnterEnabled: autoEnter,
            )
            .catchError((_) => false),
      );
    }

    final title = (offlineRecord?.titleName ?? detail?.title ?? '').trim();
    if (title.isEmpty) return;
    final subtitle = _currentMediaSubtitle();
    final artworkUrl = _currentMediaArtworkUrl();
    final canGoNext = hasNextEpisode;
    final canGoPrevious = hasPreviousEpisode;
    final sig =
        '$title|${subtitle ?? ''}|${artworkUrl ?? ''}|$isPlaying|$canGoNext|$canGoPrevious';
    if (forceMetadata || _lastMediaMetadataSignature != sig) {
      _lastMediaMetadataSignature = sig;
      unawaited(
        _windowControl
            .updateMediaMetadata(
              title: title,
              subtitle: subtitle,
              artworkUrl: artworkUrl,
              isPlaying: isPlaying,
              canGoNext: canGoNext,
              canGoPrevious: canGoPrevious,
            )
            .catchError((_) => false),
      );
    }
  }

  bool _shouldAttachAuthHeader(String rawStreamUri) {
    final stream = Uri.tryParse(rawStreamUri.trim());
    final apiBase = Uri.tryParse(_authSession.apiBaseUrl.trim());
    if (stream == null || apiBase == null) return false;
    if (!stream.hasScheme || stream.host.isEmpty) return false;
    if (!apiBase.hasScheme || apiBase.host.isEmpty) return false;
    return stream.scheme.toLowerCase() == apiBase.scheme.toLowerCase() &&
        stream.host.toLowerCase() == apiBase.host.toLowerCase() &&
        _effectivePort(stream) == _effectivePort(apiBase);
  }

  int _effectivePort(Uri uri) {
    if (uri.hasPort) return uri.port;
    return uri.scheme.toLowerCase() == 'https' ? 443 : 80;
  }

  void _onSettingsChanged() {
    final settings = settingsRepository?.current;
    if (settings == null || _disposed) return;
    var changed = false;
    final nextStyle = _styleFromSettings(settings);
    final styleChanged = nextStyle.fontSize != _subtitleStyle.fontSize ||
        nextStyle.colorHex != _subtitleStyle.colorHex ||
        nextStyle.backgroundOpacity != _subtitleStyle.backgroundOpacity ||
        nextStyle.outlineEnabled != _subtitleStyle.outlineEnabled ||
        (nextStyle.bottomOffset - _subtitleStyle.bottomOffset).abs() > 0.01;
    if (styleChanged) {
      _subtitleStyle = nextStyle;
      _playerEngine.setSubtitleStyle(_subtitleStyle);
      changed = true;
    }
    if (settings.autoSkipIntro != autoSkipIntro) {
      autoSkipIntro = settings.autoSkipIntro;
      changed = true;
    }
    if (settings.audioEnhancementMode != audioEnhancementMode) {
      audioEnhancementMode = settings.audioEnhancementMode;
      unawaited(_playerEngine.setAudioEnhancement(audioEnhancementMode));
      changed = true;
    }
    if (changed) {
      notifyListeners();
    }
  }

  Future<void> initialize() async {
    final epoch = ++_playbackEpoch;
    isLoading = true;
    errorMessage = null;
    concurrentLimitReached = false;
    activeConcurrentSessions = const [];
    isTakingOverSession = false;
    showControls = true;

    if (!_engineInitialized) {
      _engineInitialized = true;
      final settings = settingsRepository?.current;
      if (settings != null) {
        autoNextEnabled = settings.autoPlayNext;
        autoSkipIntro = settings.autoSkipIntro;
        audioEnhancementMode = settings.audioEnhancementMode;
        _subtitleStyle = _styleFromSettings(settings);
        fitMode = _fitModeFromSettings(settings.fitMode);
        subtitlesEnabled = settings.subtitlesEnabled;
        subtitleDelaySeconds = 0.0;
        aiDubVoice = _voiceFromSettings(settings.aiDubVoice);
        final savedVolume = settings.volume.clamp(0.0, 1.0).toDouble();
        _userTargetVolume = settings.isMuted ? 0.0 : savedVolume;
        if (savedVolume > 0.01) {
          _lastNonZeroVolume = savedVolume;
        }
        settingsRepository?.addListener(_onSettingsChanged);
      }
      notifyListeners();

      await _playerEngine.initialize();
      if (_disposed || epoch != _playbackEpoch) return;
      await _playerEngine.setSubtitleStyle(_subtitleStyle);
      if (_disposed || epoch != _playbackEpoch) return;
      await _playerEngine.setAudioEnhancement(audioEnhancementMode);
      if (_disposed || epoch != _playbackEpoch) return;
      if (settings != null) {
        if (fitMode != VideoFitMode.contain) {
          await _playerEngine.setFitMode(fitMode);
          if (_disposed || epoch != _playbackEpoch) return;
        }
        if ((settings.playbackSpeed - 1.0).abs() > 0.01) {
          await _playerEngine.setPlaybackSpeed(
            settings.playbackSpeed.clamp(0.5, 2.0).toDouble(),
          );
          if (_disposed || epoch != _playbackEpoch) return;
        }
        if (settings.isMuted || settings.volume < 0.999) {
          await _playerEngine.setVolume(
            settings.isMuted ? 0.0 : settings.volume.clamp(0.0, 1.0).toDouble(),
          );
          if (_disposed || epoch != _playbackEpoch) return;
        }
      }
      _snapshotSub ??= _playerEngine.snapshotStream.listen(_onPlayerSnapshot);
    } else {
      notifyListeners();
    }

    try {
      if (offlineId != null && offlineId!.isNotEmpty) {
        await _loadOffline(offlineId!, expectedEpoch: epoch);
      } else {
        await _loadOnline(expectedEpoch: epoch);
      }
    } catch (e) {
      if (_disposed || epoch != _playbackEpoch) return;
      errorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _playbackEpoch) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  void _onPlayerSnapshot(PlayerSnapshot snapshot) {
    if (_disposed) return;
    final prev = playerSnapshot;
    final prevStatus = _lastStatus;
    final prevVolume = prev.volume;
    final prevShowIntro = isInIntroWindow;
    final prevShowRealIntro = shouldShowSkipIntro;
    final prevShowOutro = isInOutroWindow;
    final prevShowControls = showControls;
    final prevAiDubAutoplayBlocked = aiDubAutoplayBlocked;
    final prevAiDubState = aiDubState;
    final prevAiDubError = aiDubError;
    _lastStatus = snapshot.status;
    playerSnapshot = snapshot;
    playbackSnapshotNotifier.value = snapshot;
    if (snapshot.position > Duration.zero) {
      _pendingResumePosition = null;
    }

    if (!_isOriginalAudioDucked &&
        !_isRestoringDuckVolume &&
        (snapshot.volume - prevVolume).abs() > 0.001) {
      final normalized = snapshot.volume.clamp(0.0, 1.0);
      _userTargetVolume = normalized;
      if (normalized > 0.01) {
        _lastNonZeroVolume = normalized;
      }
    }

    if (!_startupTelemetrySent && snapshot.status == PlayerStatus.playing) {
      _startupTelemetrySent = true;
      final startedAt = _episodeLoadStartedAt;
      final ttffMs = startedAt != null
          ? DateTime.now().difference(startedAt).inMilliseconds
          : null;
      commercialRepository?.recordTelemetryEvent(
        eventType: 'startup',
        titleSlug: slug,
        episodeId: currentEpisode?.id,
        sourceId: selectedSourceId,
        durationMs: ttffMs,
      );
    }

    if (snapshot.isBuffering && !_wasBuffering && _startupTelemetrySent) {
      commercialRepository?.recordTelemetryEvent(
        eventType: 'rebuffer',
        titleSlug: slug,
        episodeId: currentEpisode?.id,
        sourceId: selectedSourceId,
      );
    }
    _wasBuffering = snapshot.isBuffering;

    if (snapshot.status == PlayerStatus.error &&
        prevStatus != PlayerStatus.error) {
      commercialRepository?.recordTelemetryEvent(
        eventType: 'error',
        titleSlug: slug,
        episodeId: currentEpisode?.id,
        sourceId: selectedSourceId,
        errorCode: snapshot.errorMessage,
      );
      final backup = _pickNextBackupSource();
      if (backup != null) {
        if (selectedSourceId != null && selectedSourceId!.isNotEmpty) {
          _failedSourceIdsForEpisode.add(selectedSourceId!);
        }
        _isAutoFailingOver = true;
        _showPlayerNotice(
          'Nguồn hiện tại gặp lỗi, đang chuyển máy chủ dự phòng...',
        );
        unawaited(_performAutoFailover(backup.id, _playbackEpoch));
        return;
      }
    }

    if (!_appliedDefaultQualityForEpisode && snapshot.videoQualities.length > 1) {
      _appliedDefaultQualityForEpisode = true;
      _applyPreferredQualityIfConfigured(snapshot.videoQualities);
    } else if (activeSession != null &&
        snapshot.selectedQualityId != 'auto' &&
        snapshot.videoQualities.isNotEmpty) {
      final selectedOption = snapshot.videoQualities
          .cast<VideoQualityOption?>()
          .firstWhere(
            (q) => q?.id == snapshot.selectedQualityId,
            orElse: () => null,
          );
      if (selectedOption != null && isQualityLocked(selectedOption)) {
        final fallback = _findHighestAllowedQualityId(snapshot.videoQualities);
        if (fallback != null && fallback != snapshot.selectedQualityId) {
          _playerEngine.selectVideoQuality(fallback);
        }
      }
    }

    if (snapshot.isPlaying && !_wasPlaying) {
      _setKeepScreenOn(true);
      _scheduleControlsHide();
    } else if (!snapshot.isPlaying) {
      if (_wasPlaying) {
        _setKeepScreenOn(false);
        _saveLocalProgress();
      }
      _controlsTimer?.cancel();
      showControls = true;
    }
    _wasPlaying = snapshot.isPlaying;
    _syncWindowMediaAndPipState();

    final epForIntro = currentEpisode;
    if (autoSkipIntro &&
        epForIntro != null &&
        _autoSkippedIntroEpisodeId != epForIntro.id &&
        snapshot.isPlaying &&
        shouldShowSkipIntro) {
      _autoSkippedIntroEpisodeId = epForIntro.id;
      unawaited(skipIntro());
      _showPlayerNotice('Đã tự động bỏ qua giới thiệu');
    }

    final currentEp = currentEpisode;
    final nextEp = nextEpisode;
    if (offlineRecord == null &&
        currentEp != null &&
        nextEp != null &&
        _prewarmedNextForEpisodeId != currentEp.id &&
        snapshot.duration > Duration.zero &&
        snapshot.position.inSeconds >= 5 &&
        (snapshot.position.inMilliseconds >=
                snapshot.duration.inMilliseconds * 0.8 ||
            (snapshot.duration - snapshot.position).inSeconds <= 90)) {
      _prewarmedNextForEpisodeId = currentEp.id;
      unawaited(_playbackRepository.prewarmEpisode(episodeId: nextEp.id));
    }

    _updateSecondarySubtitleText(snapshot.position);

    if (isAbLoopActive) {
      if (snapshot.position >= abLoopEnd! && !_isLoopSeeking) {
        _isLoopSeeking = true;
        unawaited(_seekBackForAbLoop(abLoopStart!));
      } else if (_isLoopSeeking && snapshot.position < abLoopEnd!) {
        _isLoopSeeking = false;
      }
      if (snapshot.status == PlayerStatus.completed &&
          prevStatus != PlayerStatus.completed) {
        _isLoopSeeking = true;
        unawaited(_seekBackForAbLoop(abLoopStart!, resumePlay: true));
      }
    } else if (snapshot.status == PlayerStatus.completed &&
        prevStatus != PlayerStatus.completed) {
      _handlePlaybackCompleted();
    }

    _syncAiDubWithSnapshot(snapshot);

    final prevCompleted = prev.status == PlayerStatus.completed;
    final nextCompleted = snapshot.status == PlayerStatus.completed;
    final structuralChanged = prev.status != snapshot.status ||
        prev.isPlaying != snapshot.isPlaying ||
        prev.isBuffering != snapshot.isBuffering ||
        prevCompleted != nextCompleted ||
        prev.duration != snapshot.duration ||
        prev.playbackSpeed != snapshot.playbackSpeed ||
        (prev.volume - snapshot.volume).abs() > 0.005 ||
        (prev.volume <= 0.001) != (snapshot.volume <= 0.001) ||
        prev.errorMessage != snapshot.errorMessage ||
        prev.selectedQualityId != snapshot.selectedQualityId ||
        prev.videoQualities.length != snapshot.videoQualities.length ||
        prev.selectedAudioTrackId != snapshot.selectedAudioTrackId ||
        prev.audioTracks.length != snapshot.audioTracks.length ||
        prevShowIntro != isInIntroWindow ||
        prevShowRealIntro != shouldShowSkipIntro ||
        prevShowOutro != isInOutroWindow ||
        prevShowControls != showControls ||
        prevAiDubAutoplayBlocked != aiDubAutoplayBlocked ||
        prevAiDubState != aiDubState ||
        prevAiDubError != aiDubError;

    if (!_disposed && structuralChanged) {
      notifyListeners();
    }
  }

  String? _findHighestAllowedQualityId(List<VideoQualityOption> qualities) {
    VideoQualityOption? best;
    int bestHeight = -1;
    var hasAuto = false;
    for (final q in qualities) {
      if (q.id == 'auto') {
        hasAuto = true;
        continue;
      }
      final h = qualityHeightOf(q);
      if (h != null && h <= maxAllowedResolutionHeight && h > bestHeight) {
        bestHeight = h;
        best = q;
      }
    }
    if (best != null) return best.id;
    return hasAuto ? 'auto' : null;
  }

  void _applyPreferredQualityIfConfigured(List<VideoQualityOption> qualities) {
    final preferred = settingsRepository?.current.defaultQuality ?? 'auto';
    if (preferred == 'auto') return;
    final rawTargetHeight = int.tryParse(preferred.replaceAll('p', ''));
    if (rawTargetHeight == null) return;
    final targetHeight = math.min(rawTargetHeight, maxAllowedResolutionHeight);

    VideoQualityOption? exactMatch;
    VideoQualityOption? closestBelow;
    for (final q in qualities) {
      final h = qualityHeightOf(q);
      if (q.id == 'auto' || h == null) continue;
      if (h == targetHeight) {
        exactMatch = q;
        break;
      }
      if (h <= targetHeight) {
        if (closestBelow == null || h > (qualityHeightOf(closestBelow) ?? 0)) {
          closestBelow = q;
        }
      }
    }

    final target = exactMatch ?? closestBelow;
    if (target != null && target.id != playerSnapshot.selectedQualityId) {
      _playerEngine.selectVideoQuality(target.id);
    }
  }

  void _notifyStateChanged() => notifyListeners();

  Future<void> _loadOffline(String id, {int? expectedEpoch}) async {
    _loadedMediaEpisodeId = null;
    _autoSkippedIntroEpisodeId = null;
    concurrentLimitReached = false;
    activeConcurrentSessions = const [];
    final record = await _offlineRepository.getLocalDownloadById(id);
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }
    if (record == null) {
      throw StateError('Không tìm thấy bản tải ngoại tuyến.');
    }
    offlineRecord = record;
    _clearSecondarySubtitleState();
    _clearPrimarySubtitleCues();
    abLoopStart = null;
    abLoopEnd = null;
    _isLoopSeeking = false;
    subtitleDelaySeconds = _savedDelaySecondsForEpisode(record.episodeId);

    final prepared = await _offlineRepository.prepareOfflinePlayback(record);
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      await prepared.vaultSession?.close();
      return;
    }
    _vaultSession = prepared.vaultSession;
    final localResume =
        await _playbackRepository.getLocalResumeSeconds(record.episodeId);
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }

    _pendingResumePosition = Duration(seconds: localResume);
    _appliedDefaultQualityForEpisode = false;
    await _playerEngine.load(
      PlayerMediaSource(
        uri: prepared.uri,
        streamType: prepared.streamType,
        drmLicenseUrl: prepared.drmLicenseUrl,
        drmToken: prepared.drmToken,
        isOffline: true,
        offlineKeySetId: prepared.offlineKeySetId,
        initialPosition: Duration(seconds: localResume),
        title: record.titleName,
        subtitle: record.episodeTitle.trim().isNotEmpty
            ? record.episodeTitle.trim()
            : null,
        artworkUrl: record.posterUrl != null && record.posterUrl!.trim().isNotEmpty
            ? _resolvePlayableUrl(record.posterUrl!)
            : null,
      ),
    );
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }
    _loadedMediaEpisodeId = record.episodeId;
    _syncWindowMediaAndPipState(forceMetadata: true);
  }

  Future<void> _loadOnline({int? expectedEpoch}) async {
    final titleDetail = await _catalogRepository.fetchTitleDetail(slug);
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }
    detail = titleDetail;
    if (profileRepository?.activeProfile.isKids == true &&
        !isKidsSafeTitle(titleDetail)) {
      kidsRestrictedMessage = 'Nội dung này không phù hợp với Hồ sơ Trẻ em.';
      await _playerEngine.pause();
      notifyListeners();
      return;
    }
    kidsRestrictedMessage = null;
    unawaited(_initOnlineCommunityAndStatus(titleDetail));
    unawaited(_loadCoinContext(titleDetail.slug));

    final episodes = titleDetail.allEpisodes;
    if (episodes.isEmpty) {
      throw StateError('Phim hiện chưa có tập khả dụng.');
    }

    final targetEpisode = episodes.firstWhere(
      (e) => e.id == initialEpisodeId,
      orElse: () => episodes.first,
    );

    await switchEpisode(targetEpisode);
  }

  PlaybackSource? _pickNextBackupSource() {
    final session = activeSession;
    if (session == null || offlineRecord != null || _isAutoFailingOver) {
      return null;
    }
    final currentId = selectedSourceId;
    for (final src in session.sources) {
      if (src.id.isEmpty ||
          src.id == currentId ||
          _failedSourceIdsForEpisode.contains(src.id)) {
        continue;
      }
      if (src.manifestUrl.trim().isNotEmpty ||
          src.directManifestUrl.trim().isNotEmpty) {
        return src;
      }
    }
    return null;
  }

  Future<void> _performAutoFailover(
    String backupSourceId,
    int expectedEpoch,
  ) async {
    try {
      if (_disposed || expectedEpoch != _playbackEpoch) return;
      await switchServer(backupSourceId, fromFailover: true);
    } finally {
      _isAutoFailingOver = false;
    }
  }

  Future<void> switchEpisode(
    EpisodeItem episode, {
    bool forceTakeover = false,
  }) async {
    final epoch = ++_playbackEpoch;
    cancelAutoNext();
    _failedSourceIdsForEpisode.clear();
    _isAutoFailingOver = false;
    _prewarmedNextForEpisodeId = null;
    _autoSkippedIntroEpisodeId = null;
    _speedBeforeTemporaryBoost = null;
    concurrentLimitReached = false;
    activeConcurrentSessions = const [];
    final previousEpisode = (_loadedMediaEpisodeId != null &&
            currentEpisode != null &&
            _loadedMediaEpisodeId == currentEpisode!.id)
        ? currentEpisode
        : null;
    if (previousEpisode != null) {
      await _saveLocalProgress(episodeOverride: previousEpisode);
      if (_disposed || epoch != _playbackEpoch) return;
    }
    _loadedMediaEpisodeId = null;
    _pendingResumePosition = null;
    await _releaseActiveResources();
    if (_disposed || epoch != _playbackEpoch) return;
    currentEpisode = episode;
    selectedSourceId = null;
    _cancelBackendAiSubtitleJob();
    _discoveredSubtitles = [];
    externalSubtitles = [];
    _clearSecondarySubtitleState();
    _clearPrimarySubtitleCues();
    abLoopStart = null;
    abLoopEnd = null;
    _isLoopSeeking = false;
    subtitleDelaySeconds = _savedDelaySecondsForEpisode(episode.id);
    await _resetAiDubState(disable: false, clearCueCache: true);
    if (_disposed || epoch != _playbackEpoch) return;
    errorMessage = null;
    lockedEpisodeDetails = null;
    unlockErrorMessage = null;
    _cancelUnlockAdTimer();
    activeUnlockAdSession = null;
    adCountdownSeconds = 0;
    isLoading = true;
    showControls = true;
    _appliedDefaultQualityForEpisode = false;
    _episodeLoadStartedAt = DateTime.now();
    _startupTelemetrySent = false;
    _wasBuffering = false;
    _stopAdPlayback(clearSlot: true);
    notifyListeners();
    unawaited(_onEpisodeChangedForCommunity(episode));

    try {
      final session = await _playbackRepository.createSession(
        episode.id,
        titleSlug: slug,
        preferredLanguage: settingsRepository?.current.preferredServerLanguage,
        forceTakeover: forceTakeover,
      );
      if (_disposed || epoch != _playbackEpoch) {
        unawaited(
          _playbackRepository
              .releaseSession(session.sessionId)
              .catchError((_) {}),
        );
        return;
      }

      await _checkAndPlayPreRollAd(episode);
      if (_disposed || epoch != _playbackEpoch) {
        unawaited(
          _playbackRepository
              .releaseSession(session.sessionId)
              .catchError((_) {}),
        );
        return;
      }

      activeSession = session;
      selectedSourceId = session.activeSourceId ??
          (session.sources.isNotEmpty ? session.sources.first.id : null);

      if (session.drm != null && !PlatformInfo.isAndroid) {
        errorMessage =
            'Nội dung có bảo vệ bản quyền hiện chỉ hỗ trợ phát trên ứng dụng Android.';
        return;
      }

      final localResume =
          await _playbackRepository.getLocalResumeSeconds(episode.id);
      if (_disposed || epoch != _playbackEpoch) return;
      final resumeSeconds = session.resumePositionSeconds > 0
          ? session.resumePositionSeconds
          : localResume;

      _pendingResumePosition = Duration(seconds: resumeSeconds);
      await _loadSessionMedia(
        session,
        initialPosition: Duration(seconds: resumeSeconds),
      );
      if (_disposed || epoch != _playbackEpoch) return;
      _loadedMediaEpisodeId = episode.id;
      if (!capabilities.supportsSubtitles) {
        await _syncSubtitlesAndDubAfterMediaLoad(
          episodeId: episode.id,
          expectedEpoch: epoch,
        );
      } else {
        unawaited(
          _syncSubtitlesAndDubAfterMediaLoad(
            episodeId: episode.id,
            expectedEpoch: epoch,
          ),
        );
      }
      if (_disposed || epoch != _playbackEpoch) return;
      if (capabilities.supportsWatchParty) {
        _broadcastWatchPartySyncIfHost(overrideEpisodeId: episode.id);
        final pendingPartyCode = initialPartyCode?.trim();
        if (!_hasAttemptedInitialPartyJoin &&
            pendingPartyCode != null &&
            pendingPartyCode.isNotEmpty &&
            offlineRecord == null &&
            watchPartyRepository != null &&
            watchPartyRoom == null) {
          _hasAttemptedInitialPartyJoin = true;
          unawaited(joinWatchParty(code: pendingPartyCode));
        }
      }
      if (activeAdSlot != null) {
        await _playerEngine.pause();
        if (_disposed || epoch != _playbackEpoch) return;
      }
      if (capabilities.supportsProgressTracking) {
        _startHeartbeat();
      } else {
        _stopHeartbeat();
      }
      _syncWindowMediaAndPipState(forceMetadata: true);
    } on DomainApiException catch (e) {
      if (_disposed || epoch != _playbackEpoch) return;
      final effectiveCode =
          (e.code ?? e.details?['code']?.toString() ?? '').toUpperCase();
      if (e.statusCode == 402 && effectiveCode == 'EPISODE_LOCKED') {
        lockedEpisodeDetails = LockedEpisodeDetails.fromDetails(
          e.details ?? const <String, dynamic>{},
          fallbackEpisodeId: episode.id,
          fallbackEpisodeNumber: episode.episodeNumber,
        );
        coinBalance = lockedEpisodeDetails!.currentBalance;
        errorMessage = null;
      } else if (e.statusCode == 429 &&
          effectiveCode == 'CONCURRENT_STREAM_LIMIT') {
        concurrentLimitReached = true;
        activeConcurrentSessions = _parseActiveSessions(e.details);
        errorMessage = formatUserError(e);
      } else {
        errorMessage = formatUserError(e);
      }
    } catch (e) {
      if (_disposed || epoch != _playbackEpoch) return;
      errorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _playbackEpoch) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> _syncSubtitlesAndDubAfterMediaLoad({
    required String episodeId,
    int? expectedEpoch,
  }) async {
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch) ||
        currentEpisode?.id != episodeId) {
      return;
    }
    if (!capabilities.supportsSubtitles) {
      _discoveredSubtitles = [];
      externalSubtitles = [];
      selectedSubtitle = null;
      _cancelBackendAiSubtitleJob();
      await _resetAiDubState(disable: true, clearCueCache: true);
      return;
    }

    if (!capabilities.supportsAiDubbing && isAiDubbingEnabled) {
      await _resetAiDubState(disable: true, clearCueCache: false);
    }

    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch) ||
        currentEpisode?.id != episodeId) {
      return;
    }

    if (capabilities.supportsAiDubbing && isAiDubbingEnabled) {
      if (selectedSubtitle == null && allSubtitles.isEmpty) {
        try {
          await refreshAutoVietsub();
        } catch (_) {}
      }
      if (_disposed ||
          (expectedEpoch != null && expectedEpoch != _playbackEpoch) ||
          currentEpisode?.id != episodeId) {
        return;
      }
      if (selectedSubtitle == null) {
        if (offlineRecord == null) {
          await generateAutoVietsubFromAudio(autoEnableDub: true);
        } else {
          await _loadCuesForSelectedSubtitle();
        }
      } else {
        await _loadCuesForSelectedSubtitle();
      }
      return;
    }

    if (selectedSubtitle == null &&
        allSubtitles.isEmpty &&
        offlineRecord == null) {
      unawaited(_discoverSubtitlesInBackground(episodeId));
    }
  }

  Future<void> switchServer(
    String sourceId, {
    bool fromFailover = false,
  }) async {
    final episode = currentEpisode;
    if (episode == null || sourceId == selectedSourceId) return;
    if (!fromFailover) {
      _failedSourceIdsForEpisode.remove(sourceId);
    }

    final epoch = ++_playbackEpoch;
    cancelAutoNext();
    final preservedPosition = playerSnapshot.position > Duration.zero
        ? playerSnapshot.position
        : (_pendingResumePosition ?? Duration.zero);
    _pendingResumePosition = preservedPosition;
    _loadedMediaEpisodeId = null;
    final preservedExternalSubtitle = (selectedSubtitle != null &&
            externalSubtitles.any((s) => s.url == selectedSubtitle!.url))
        ? selectedSubtitle
        : null;
    final preservedDelay = subtitleDelaySeconds;
    final currentSession = activeSession;
    final targetSource = currentSession?.sources.cast<PlaybackSource?>().firstWhere(
          (s) => s?.id == sourceId,
          orElse: () => null,
        );
    final canSwitchClientSide = currentSession != null &&
        targetSource != null &&
        currentSession.expiresAt
            .isAfter(DateTime.now().toUtc().add(const Duration(seconds: 30))) &&
        (targetSource.manifestUrl.trim().isNotEmpty ||
            targetSource.directManifestUrl.trim().isNotEmpty);

    _cancelBackendAiSubtitleJob();
    await _resetAiDubState(disable: false, clearCueCache: true);
    if (_disposed || epoch != _playbackEpoch) return;
    if (!canSwitchClientSide) {
      await _releaseActiveResources();
      if (_disposed || epoch != _playbackEpoch) return;
    }
    errorMessage = null;
    concurrentLimitReached = false;
    activeConcurrentSessions = const [];
    isLoading = true;
    showControls = true;
    _appliedDefaultQualityForEpisode = false;
    notifyListeners();

    try {
      final PlaybackSession session;
      if (canSwitchClientSide) {
        session = PlaybackSession(
          sessionId: currentSession.sessionId,
          episodeId: currentSession.episodeId,
          streamType: targetSource.streamType,
          manifestUrl: targetSource.manifestUrl.trim().isNotEmpty
              ? targetSource.manifestUrl
              : currentSession.manifestUrl,
          directManifestUrl: targetSource.directManifestUrl.trim().isNotEmpty
              ? targetSource.directManifestUrl
              : currentSession.directManifestUrl,
          maxResolution: currentSession.maxResolution,
          resumePositionSeconds: currentSession.resumePositionSeconds,
          drm: currentSession.drm,
          subtitles: currentSession.subtitles,
          expiresAt: currentSession.expiresAt,
          activeSourceId: targetSource.id,
          sources: currentSession.sources,
          skipMarkers: currentSession.skipMarkers,
          entitlement: currentSession.entitlement,
          capabilities: PlaybackCapabilities.fromJson(
            null,
            isEmbed: targetSource.isEmbed,
            hasDownloadableSource:
                !targetSource.isEmbed && currentSession.drm == null,
            hasDrm: currentSession.drm != null,
            isWeb: PlatformInfo.isWeb,
          ),
        );
      } else {
        final created = await _playbackRepository.createSession(
          episode.id,
          sourceId: sourceId,
          titleSlug: slug,
        );
        if (_disposed || epoch != _playbackEpoch) {
          unawaited(
            _playbackRepository
                .releaseSession(created.sessionId)
                .catchError((_) {}),
          );
          return;
        }
        session = created;
      }
      activeSession = session;
      selectedSourceId = session.activeSourceId ?? sourceId;

      if (session.drm != null && !PlatformInfo.isAndroid) {
        errorMessage =
            'Nội dung có bảo vệ bản quyền hiện chỉ hỗ trợ phát trên ứng dụng Android.';
        return;
      }

      await _loadSessionMedia(session, initialPosition: preservedPosition);
      if (_disposed || epoch != _playbackEpoch) return;
      _loadedMediaEpisodeId = episode.id;
      if (capabilities.supportsSubtitles && preservedExternalSubtitle != null) {
        selectedSubtitle = preservedExternalSubtitle;
        subtitleDelaySeconds = preservedDelay;
        await _playerEngine.addExternalSubtitle(preservedExternalSubtitle);
        if (_disposed || epoch != _playbackEpoch) return;
        if (preservedDelay.abs() >= 0.01) {
          await _playerEngine.setSubtitleDelay(preservedDelay);
          if (_disposed || epoch != _playbackEpoch) return;
        }
      }
      if (!capabilities.supportsSubtitles) {
        await _syncSubtitlesAndDubAfterMediaLoad(
          episodeId: episode.id,
          expectedEpoch: epoch,
        );
      } else {
        unawaited(
          _syncSubtitlesAndDubAfterMediaLoad(
            episodeId: episode.id,
            expectedEpoch: epoch,
          ),
        );
      }
      if (_disposed || epoch != _playbackEpoch) return;
      if (capabilities.supportsProgressTracking) {
        _startHeartbeat();
      } else {
        _stopHeartbeat();
      }
      _syncWindowMediaAndPipState(forceMetadata: true);
    } on DomainApiException catch (e) {
      if (_disposed || epoch != _playbackEpoch) return;
      final effectiveCode =
          (e.code ?? e.details?['code']?.toString() ?? '').toUpperCase();
      if (e.statusCode == 429 && effectiveCode == 'CONCURRENT_STREAM_LIMIT') {
        concurrentLimitReached = true;
        activeConcurrentSessions = _parseActiveSessions(e.details);
      }
      errorMessage = formatUserError(e);
    } catch (e) {
      if (_disposed || epoch != _playbackEpoch) return;
      errorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _playbackEpoch) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  List<ActivePlaybackSession> _parseActiveSessions(
    Map<String, dynamic>? details,
  ) {
    final raw = details?['activeSessions'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map(
          (item) => ActivePlaybackSession.fromJson(
            Map<String, dynamic>.from(item),
          ),
        )
        .toList(growable: false);
  }

  Future<void> takeoverAndRetryPlayback() async {
    if (isTakingOverSession) return;
    final episode = currentEpisode;
    if (episode == null) {
      await retryCurrentPlayback();
      return;
    }
    isTakingOverSession = true;
    notifyListeners();
    try {
      await switchEpisode(episode, forceTakeover: true);
    } finally {
      if (!_disposed) {
        isTakingOverSession = false;
        notifyListeners();
      }
    }
  }

  Future<void> retryCurrentPlayback() async {
    if (offlineRecord != null) {
      await initialize();
      return;
    }
    final episode = currentEpisode;
    if (episode != null) {
      await switchEpisode(episode);
      return;
    }
    await initialize();
  }

  Future<void> _loadSessionMedia(
    PlaybackSession session, {
    required Duration initialPosition,
  }) async {
    final effectiveStreamType =
        (activeSource?.streamType ?? session.streamType).toLowerCase();
    if (effectiveStreamType == 'embed') {
      selectedSubtitle = null;
      if (PlatformInfo.isWeb) {
        final embedUri = activeEmbedUrl ??
            _resolvePlayableUrl(
              session.manifestUrl.isNotEmpty
                  ? session.manifestUrl
                  : session.directManifestUrl,
            );
        await _playerEngine.load(
          PlayerMediaSource(
            uri: embedUri,
            streamType: 'embed',
            initialPosition: initialPosition,
          ),
        );
      } else {
        await _playerEngine.pause();
      }
      return;
    }

    final defaultSub = subtitlesEnabled
        ? session.subtitles.cast<SubtitleTrack?>().firstWhere(
              (s) => s?.isDefault ?? false,
              orElse: () => null,
            )
        : null;
    selectedSubtitle = defaultSub;

    final rawStreamUri = session.drm != null
        ? session.directManifestUrl
        : session.manifestUrl;
    final streamUri = _resolvePlayableUrl(rawStreamUri);

    final headers = <String, String>{};
    if (_shouldAttachAuthHeader(streamUri)) {
      final token = await _authSession.getValidAccessToken();
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    }

    await _playerEngine.load(
      PlayerMediaSource(
        uri: streamUri,
        streamType: effectiveStreamType.isNotEmpty
            ? effectiveStreamType
            : session.streamType,
        headers: headers,
        drmLicenseUrl: session.drm?.licenseUrl,
        drmToken: session.drm?.drmToken,
        subtitles: subtitlesEnabled ? session.subtitles : const [],
        initialPosition: initialPosition,
        title: detail?.title,
        subtitle: _currentMediaSubtitle(),
        artworkUrl: _currentMediaArtworkUrl(),
      ),
    );
    if (subtitlesEnabled && selectedSubtitle != null) {
      unawaited(_loadPrimarySubtitleCues(selectedSubtitle));
      if (subtitleDelaySeconds.abs() >= 0.01) {
        await _playerEngine.setSubtitleDelay(subtitleDelaySeconds);
      }
    }
  }

  Future<bool> selectVideoQuality(String qualityId) async {
    onUserInteraction();
    if (activeSession != null && qualityId != 'auto') {
      final matching = videoQualities.cast<VideoQualityOption?>().firstWhere(
            (q) => q?.id == qualityId,
            orElse: () => null,
          );
      final requestedHeight = matching != null
          ? qualityHeightOf(matching)
          : int.tryParse(qualityId.replaceAll(RegExp(r'[^0-9]'), ''));
      if (requestedHeight != null &&
          requestedHeight > maxAllowedResolutionHeight) {
        final fallback = _findHighestAllowedQualityId(videoQualities);
        if (fallback != null && fallback != playerSnapshot.selectedQualityId) {
          await _playerEngine.selectVideoQuality(fallback);
        }
        return false;
      }
    }
    await _playerEngine.selectVideoQuality(qualityId);
    return true;
  }

  Future<void> selectAudioTrack(String trackId) async {
    onUserInteraction();
    await _playerEngine.selectAudioTrack(trackId);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> cycleFitMode() async {
    final nextIndex =
        (VideoFitMode.values.indexOf(fitMode) + 1) % VideoFitMode.values.length;
    fitMode = VideoFitMode.values[nextIndex];
    aspectRatioPreset = fitMode == VideoFitMode.cover ? 'zoom' : 'default';
    onUserInteraction();
    await _playerEngine.setFitMode(fitMode);
    _saveSettingsImmediate((s) => s.copyWith(fitMode: _fitModeToSettings(fitMode)));
    notifyListeners();
  }

  Future<void> setFitMode(VideoFitMode mode) async {
    fitMode = mode;
    aspectRatioPreset = mode == VideoFitMode.cover ? 'zoom' : 'default';
    onUserInteraction();
    await _playerEngine.setFitMode(fitMode);
    _saveSettingsImmediate((s) => s.copyWith(fitMode: _fitModeToSettings(fitMode)));
    notifyListeners();
  }

  Future<void> setAspectRatioPreset(String preset) async {
    final normalized = preset.trim().toLowerCase();
    final safePreset = allowedAspectRatioPresets.contains(normalized)
        ? normalized
        : 'default';
    aspectRatioPreset = safePreset;
    if (safePreset == 'zoom') {
      fitMode = VideoFitMode.cover;
    } else if (safePreset == 'default') {
      fitMode = VideoFitMode.contain;
    }
    onUserInteraction();
    await _playerEngine.setAspectRatioPreset(safePreset);
    if (!_disposed) {
      notifyListeners();
    }
  }

  String _formatClockSeconds(int totalSeconds) {
    final safe = totalSeconds < 0 ? 0 : totalSeconds;
    final h = safe ~/ 3600;
    final m = (safe % 3600) ~/ 60;
    final s = safe % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  void setAbLoopPointA([Duration? position]) {
    final point = position ?? playerSnapshot.position;
    abLoopStart = point < Duration.zero ? Duration.zero : point;
    if (abLoopEnd != null && abLoopEnd! <= abLoopStart!) {
      abLoopEnd = null;
    }
    _isLoopSeeking = false;
    onUserInteraction();
    _showPlayerNotice('Đã đặt điểm A (${_formatClockSeconds(abLoopStart!.inSeconds)})');
    notifyListeners();
  }

  void setAbLoopPointB([Duration? position]) {
    final point = position ?? playerSnapshot.position;
    final start = abLoopStart ?? Duration.zero;
    if (point <= start) {
      _showPlayerNotice('Điểm B phải lớn hơn điểm A.');
      return;
    }
    abLoopStart = start;
    abLoopEnd = point;
    _isLoopSeeking = false;
    onUserInteraction();
    _showPlayerNotice(
      'Vòng lặp A-B: ${_formatClockSeconds(start.inSeconds)} → ${_formatClockSeconds(point.inSeconds)}',
    );
    notifyListeners();
  }

  void clearAbLoop() {
    if (abLoopStart == null && abLoopEnd == null) return;
    abLoopStart = null;
    abLoopEnd = null;
    _isLoopSeeking = false;
    onUserInteraction();
    _showPlayerNotice('Đã tắt vòng lặp A-B');
    notifyListeners();
  }

  Future<void> _seekBackForAbLoop(
    Duration target, {
    bool resumePlay = false,
  }) async {
    try {
      await _playerEngine.seekTo(target);
      if (resumePlay && !_disposed) {
        await _playerEngine.play();
      }
    } finally {
      _isLoopSeeking = false;
    }
  }

  Future<void> stepFrame({required bool forward}) async {
    if (!capabilities.supportsNativeControls) return;
    onUserInteraction();
    if (playerSnapshot.isPlaying) {
      await _playerEngine.pause();
    }
    await _playerEngine.stepFrame(forward: forward);
    _showPlayerNotice(forward ? 'Tiến 1 khung hình' : 'Lùi 1 khung hình');
  }

  void setStatsOverlayVisible(bool visible) {
    if (statsOverlayVisible == visible) return;
    statsOverlayVisible = visible;
    _statsTimer?.cancel();
    _statsTimer = null;
    if (visible) {
      unawaited(_refreshPlaybackStats());
      _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        unawaited(_refreshPlaybackStats());
      });
    } else {
      playbackStatsNotifier.value = null;
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  void toggleStatsOverlay() => setStatsOverlayVisible(!statsOverlayVisible);

  Future<void> _refreshPlaybackStats() async {
    if (_disposed || !statsOverlayVisible) return;
    try {
      final stats = await _playerEngine.getPlaybackStats();
      if (_disposed || !statsOverlayVisible) return;
      playbackStatsNotifier.value = stats;
    } catch (_) {}
  }

  Future<SkipMarkers?> submitSkipMarkers({
    int? introStartSeconds,
    int? introEndSeconds,
    int? outroStartSeconds,
    bool applyToSeries = false,
  }) async {
    if (isSubmittingSkipMarkers) return null;
    final targetSlug = (detail?.slug ?? slug).trim();
    if (targetSlug.isEmpty) return null;
    isSubmittingSkipMarkers = true;
    notifyListeners();
    try {
      final updated = await _playbackRepository.submitSkipMarkers(
        titleSlug: targetSlug,
        episodeNumber: currentEpisode?.episodeNumber ?? 0,
        introStartSeconds: introStartSeconds,
        introEndSeconds: introEndSeconds,
        outroStartSeconds: outroStartSeconds,
        applyToSeries: applyToSeries,
      );
      if (_disposed) return updated;
      if (updated != null && activeSession != null) {
        activeSession = activeSession!.copyWith(skipMarkers: updated);
        _showPlayerNotice('Đã lưu mốc Intro / Outro.');
      }
      return updated;
    } finally {
      if (!_disposed) {
        isSubmittingSkipMarkers = false;
        notifyListeners();
      }
    }
  }

  Future<List<StoryBibleEntry>> loadStoryBible() async {
    final targetSlug = (detail?.slug ?? slug).trim();
    if (targetSlug.isEmpty) return const [];
    isLoadingStoryBible = true;
    storyBibleError = null;
    notifyListeners();
    try {
      final entries = await _playbackRepository.fetchStoryBible(targetSlug);
      if (_disposed) return entries;
      storyBibleEntries = entries;
      return entries;
    } catch (e) {
      if (!_disposed) {
        storyBibleError = formatUserError(e);
      }
      return storyBibleEntries;
    } finally {
      if (!_disposed) {
        isLoadingStoryBible = false;
        notifyListeners();
      }
    }
  }

  Future<bool> saveStoryBible(List<StoryBibleEntry> entries) async {
    final targetSlug = (detail?.slug ?? slug).trim();
    if (targetSlug.isEmpty) return false;
    isSavingStoryBible = true;
    storyBibleError = null;
    notifyListeners();
    try {
      final saved = await _playbackRepository.saveStoryBible(targetSlug, entries);
      if (_disposed) return true;
      storyBibleEntries = saved;
      _showPlayerNotice('Đã lưu từ điển nhân vật.');
      return true;
    } catch (e) {
      if (!_disposed) {
        storyBibleError = formatUserError(e);
      }
      return false;
    } finally {
      if (!_disposed) {
        isSavingStoryBible = false;
        notifyListeners();
      }
    }
  }

  Uri? buildSubtitleExportUri(
    SubtitleTrack track, {
    required String format,
  }) {
    final epNum = currentEpisode?.episodeNumber ?? 1;
    final cleanSlug = (detail?.slug ?? slug).trim();
    final filename = cleanSlug.isNotEmpty ? '$cleanSlug-ep$epNum' : 'subtitle';
    return _playbackRepository.buildSubtitleExportUri(
      track,
      format: format,
      filename: filename,
    );
  }

  void setAutoSkipIntro(bool enabled) {
    if (autoSkipIntro == enabled) return;
    autoSkipIntro = enabled;
    onUserInteraction();
    _saveSettingsImmediate((s) => s.copyWith(autoSkipIntro: enabled));
    notifyListeners();
  }

  Future<void> setAudioEnhancementMode(String mode) async {
    final normalized = AppSettings.allowedAudioEnhancementModes.contains(mode)
        ? mode
        : 'normal';
    if (audioEnhancementMode == normalized) return;
    audioEnhancementMode = normalized;
    onUserInteraction();
    await _playerEngine.setAudioEnhancement(normalized);
    _saveSettingsImmediate(
      (s) => s.copyWith(audioEnhancementMode: normalized),
    );
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> setTemporarySpeed(double speed) async {
    if (_disposed) return;
    _speedBeforeTemporaryBoost ??= playerSnapshot.playbackSpeed;
    final clamped = speed.clamp(0.5, 2.5).toDouble();
    await _playerEngine.setPlaybackSpeed(clamped);
    if (isAiDubbingEnabled) {
      await _aiDubbingEngine.setRate(
        _computeStableAiDubRate(clamped),
        preservePitch: aiDubVoice.preservePitch,
      );
    }
  }

  Future<void> clearTemporarySpeed() async {
    final prior = _speedBeforeTemporaryBoost;
    _speedBeforeTemporaryBoost = null;
    if (prior == null || _disposed) return;
    await _playerEngine.setPlaybackSpeed(prior);
    if (isAiDubbingEnabled) {
      await _aiDubbingEngine.setRate(
        _computeStableAiDubRate(prior),
        preservePitch: aiDubVoice.preservePitch,
      );
    }
  }

  void onUserInteraction() {
    if (_disposed) return;
    if (!showControls) {
      showControls = true;
      notifyListeners();
    }
    _scheduleControlsHide();
  }

  void hideControls() {
    if (_disposed) return;
    _controlsTimer?.cancel();
    if (!showControls) return;
    showControls = false;
    notifyListeners();
  }

  void toggleControlsVisibility() {
    if (_disposed) return;
    if (isTouchLocked) {
      showControls = !showControls;
      if (showControls) {
        _scheduleControlsHide();
      } else {
        _controlsTimer?.cancel();
      }
      notifyListeners();
      return;
    }

    if (isHudPinned) {
      showControls = true;
      _controlsTimer?.cancel();
      notifyListeners();
      return;
    }

    showControls = !showControls;
    if (showControls) {
      _scheduleControlsHide();
    } else {
      _controlsTimer?.cancel();
    }
    notifyListeners();
  }

  void setTouchLocked(bool locked) {
    if (_disposed) return;
    isTouchLocked = locked;
    showControls = true;
    _scheduleControlsHide();
    notifyListeners();
  }

  void _scheduleControlsHide() {
    _controlsTimer?.cancel();
    if (isHudPinned) return;
    _controlsTimer = Timer(const Duration(milliseconds: 3500), () {
      if (_disposed || isHudPinned) return;
      showControls = false;
      notifyListeners();
    });
  }

  Future<void> seekBySeconds(int deltaSeconds) async {
    final rawTarget = playerSnapshot.position + Duration(seconds: deltaSeconds);
    final maxDuration = playerSnapshot.duration;
    var clamped = rawTarget < Duration.zero ? Duration.zero : rawTarget;
    if (maxDuration > Duration.zero && clamped > maxDuration) {
      clamped = maxDuration;
    }

    seekFeedbackIsForward = deltaSeconds >= 0;
    seekFeedbackLabel =
        deltaSeconds >= 0 ? '+${deltaSeconds}s' : '${deltaSeconds}s';
    _seekFeedbackTimer?.cancel();
    _seekFeedbackTimer = Timer(const Duration(milliseconds: 700), () {
      if (_disposed) return;
      seekFeedbackLabel = null;
      notifyListeners();
    });

    onUserInteraction();
    await seekTo(clamped);
  }

  Future<void> seekToPercent(double fraction) async {
    final total = playerSnapshot.duration;
    if (total <= Duration.zero) return;
    final targetMs = (total.inMilliseconds * fraction.clamp(0.0, 0.95)).round();
    await seekTo(Duration(milliseconds: targetMs));
  }

  Future<void> adjustBrightnessByDelta(double delta) async {
    screenBrightness = (screenBrightness + delta).clamp(0.05, 1.0);
    _brightnessAdjusted = true;
    await _windowControl.setScreenBrightness(screenBrightness);
    _showGestureFeedback(
      GestureFeedbackKind.brightness,
      screenBrightness,
      'Độ sáng ${(screenBrightness * 100).round()}%',
    );
  }

  Future<void> adjustVolumeByDelta(double delta) async {
    final nextVolume = (volume + delta).clamp(0.0, 1.0);
    await setVolume(nextVolume);
    _showGestureFeedback(
      GestureFeedbackKind.volume,
      nextVolume,
      'Âm lượng ${(nextVolume * 100).round()}%',
    );
  }

  void _showGestureFeedback(
    GestureFeedbackKind kind,
    double value,
    String label,
  ) {
    gestureFeedbackKind = kind;
    gestureFeedbackValue = value;
    gestureFeedbackLabel = label;
    _gestureFeedbackTimer?.cancel();
    _gestureFeedbackTimer = Timer(const Duration(milliseconds: 900), () {
      if (_disposed) return;
      gestureFeedbackKind = null;
      gestureFeedbackValue = null;
      gestureFeedbackLabel = null;
    });
  }

  Future<void> playNextEpisode() async {
    final next = nextEpisode;
    if (next == null) return;
    onUserInteraction();
    await switchEpisode(next);
  }

  Future<void> playPreviousEpisode() async {
    final prev = previousEpisode;
    if (prev == null) return;
    onUserInteraction();
    await switchEpisode(prev);
  }

  Future<void> togglePlayPause() async {
    onUserInteraction();
    if (playerSnapshot.isPlaying) {
      await _playerEngine.pause();
    } else {
      await _playerEngine.play();
    }
    _broadcastWatchPartySyncIfHost();
  }

  Future<void> seekTo(Duration position) async {
    onUserInteraction();
    if (isAiDubbingEnabled) {
      _resetAiDubCursorForSeek();
      _lastObservedPosition = position;
    }
    await _playerEngine.seekTo(position);
    if (isAiDubbingEnabled && _aiDubCues.isNotEmpty) {
      _prefetchUpcomingAiDubCues(
        overridePositionSeconds: position.inMilliseconds / 1000.0,
      );
    }
    if ((isAiDubbingEnabled || _activeAiSubtitleJobId != null) &&
        capabilities.supportsSubtitles &&
        capabilities.supportsAiDubbing &&
        offlineRecord == null &&
        _coveredAiSubtitleRanges.isNotEmpty) {
      final targetSec = position.inMilliseconds / 1000.0;
      if (!_isPositionCoveredByAiSubtitles(targetSec)) {
        _requestAutoRetarget(position.inSeconds);
      }
    }
    _broadcastWatchPartySyncIfHost();
  }

  Future<void> setSpeed(double speed) async {
    _speedBeforeTemporaryBoost = null;
    onUserInteraction();
    await _playerEngine.setPlaybackSpeed(speed);
    _saveSettingsImmediate(
      (s) => s.copyWith(playbackSpeed: speed.clamp(0.5, 2.0).toDouble()),
    );
    if (isAiDubbingEnabled) {
      await _aiDubbingEngine.setRate(
        _computeStableAiDubRate(speed),
        preservePitch: aiDubVoice.preservePitch,
      );
    }
    _broadcastWatchPartySyncIfHost(overrideSpeed: speed);
  }

  Future<void> setVolume(double nextVolume) async {
    onUserInteraction();
    final clamped = nextVolume.clamp(0.0, 1.0);
    _userTargetVolume = clamped;
    if (clamped > 0.01) {
      _lastNonZeroVolume = clamped;
    }
    final effective = isAiDubbingEnabled && _isOriginalAudioDucked
        ? (clamped * aiDubOriginalDuckRatio).clamp(0.0, 1.0)
        : clamped;
    await _playerEngine.setVolume(effective);
    _scheduleSettingsSave(
      (s) => s.copyWith(volume: clamped, isMuted: clamped <= 0.001),
    );
    if (_isOriginalAudioDucked && !_disposed) {
      notifyListeners();
    }
  }

  Future<void> toggleMute() async {
    onUserInteraction();
    final bool nextMuted;
    final double savedVolume;
    if (isMuted) {
      final restored = _lastNonZeroVolume > 0.01 ? _lastNonZeroVolume : 1.0;
      _userTargetVolume = restored;
      nextMuted = false;
      savedVolume = restored;
      final effective = isAiDubbingEnabled && _isOriginalAudioDucked
          ? (restored * aiDubOriginalDuckRatio).clamp(0.0, 1.0)
          : restored;
      await _playerEngine.setVolume(effective);
    } else {
      if (volume > 0.01) {
        _lastNonZeroVolume = volume;
      }
      _userTargetVolume = 0.0;
      nextMuted = true;
      savedVolume = _lastNonZeroVolume;
      await _playerEngine.setVolume(0.0);
    }
    _saveSettingsImmediate(
      (s) => s.copyWith(isMuted: nextMuted, volume: savedVolume),
    );
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> toggleAlwaysOnTop() async {
    isAlwaysOnTop = !isAlwaysOnTop;
    onUserInteraction();
    notifyListeners();
    await _windowControl.setAlwaysOnTop(isAlwaysOnTop);
  }

  Future<bool> enterPictureInPicture() async {
    onUserInteraction();
    return _windowControl.enterPictureInPicture();
  }

  Future<bool> togglePictureInPicture() async {
    onUserInteraction();
    if (_windowControl.isInPictureInPicture.value) {
      return _windowControl.exitPictureInPicture();
    }
    return _windowControl.enterPictureInPicture();
  }

  Future<void> toggleFullscreen() async {
    isFullscreen = !isFullscreen;
    onUserInteraction();
    notifyListeners();
    if (PlatformInfo.isAndroid) {
      if (isFullscreen) {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      } else {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
    } else {
      await _windowControl.setFullscreen(isFullscreen);
    }
  }

  Future<void> selectSubtitle(SubtitleTrack? track) async {
    if (!capabilities.supportsSubtitles) return;
    selectedSubtitle = track;
    subtitlesEnabled = track != null;
    subtitleDelaySeconds = 0.0;
    onUserInteraction();
    await _playerEngine.selectSubtitle(track);
    await _playerEngine.setSubtitleDelay(0.0);
    _updateSecondarySubtitleText(playerSnapshot.position);
    _persistEpisodeSubtitleDelay(0.0, immediate: true);
    _saveSettingsImmediate(
      (s) => s.copyWith(
        subtitlesEnabled: track != null,
        preferredSubtitleLanguage: track?.languageCode,
      ),
    );
    unawaited(_loadPrimarySubtitleCues(track));
    if (capabilities.supportsAiDubbing && isAiDubbingEnabled) {
      await _loadCuesForSelectedSubtitle();
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _startHeartbeat() {
    if (!capabilities.supportsProgressTracking) {
      _stopHeartbeat();
      return;
    }
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _sendHeartbeatTick(),
    );
  }

  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  Future<void> _sendHeartbeatTick() async {
    if (!capabilities.supportsProgressTracking) {
      _stopHeartbeat();
      return;
    }
    await _saveLocalProgress(syncRemote: true);

    final session = activeSession;
    final episode = currentEpisode;
    if (session == null || episode == null) return;

    final posSec = playerSnapshot.position.inSeconds;
    final durSec = playerSnapshot.duration.inSeconds;

    try {
      final hb = await _playbackRepository.sendHeartbeat(
        sessionId: session.sessionId,
        positionSeconds: posSec >= 0 ? posSec : 0,
        durationSeconds: durSec > 0 ? durSec : episode.durationSeconds,
      );
      if (!_disposed && activeSession?.sessionId == session.sessionId) {
        _applyHeartbeatResponse(hb);
      }
    } catch (_) {}
  }

  void _applyHeartbeatResponse(PlaybackHeartbeatResponse hb) {
    final session = activeSession;
    if (session == null) return;
    final tokens = hb.refreshedTokens;
    var nextManifest = session.manifestUrl;
    var nextDrm = session.drm;
    var nextSources = session.sources;

    if (tokens != null) {
      if (tokens.streamUrl != null && tokens.streamUrl!.isNotEmpty) {
        if (session.streamType.toLowerCase() != 'embed') {
          nextManifest = tokens.streamUrl!;
        }
        nextSources = session.sources
            .map((src) {
              if (!src.isEmbed &&
                  (src.id == selectedSourceId ||
                      src.id == session.activeSourceId)) {
                return PlaybackSource(
                  id: src.id,
                  label: src.label,
                  serverName: src.serverName,
                  streamType: src.streamType,
                  manifestUrl: tokens.streamUrl!,
                  directManifestUrl: src.directManifestUrl,
                  isDefault: src.isDefault,
                );
              }
              return src;
            })
            .toList(growable: false);
      }
      if (tokens.embedUrl != null && tokens.embedUrl!.isNotEmpty) {
        if (session.streamType.toLowerCase() == 'embed') {
          nextManifest = tokens.embedUrl!;
        }
        nextSources = nextSources
            .map((src) {
              if (src.isEmbed &&
                  (src.id == selectedSourceId ||
                      src.id == session.activeSourceId)) {
                return PlaybackSource(
                  id: src.id,
                  label: src.label,
                  serverName: src.serverName,
                  streamType: src.streamType,
                  manifestUrl: tokens.embedUrl!,
                  directManifestUrl: src.directManifestUrl,
                  isDefault: src.isDefault,
                );
              }
              return src;
            })
            .toList(growable: false);
      }
      if (tokens.drmLicenseToken != null &&
          tokens.drmLicenseToken!.isNotEmpty &&
          session.drm != null) {
        nextDrm = DrmConfig(
          scheme: session.drm!.scheme,
          licenseUrl: session.drm!.licenseUrl,
          drmToken: tokens.drmLicenseToken!,
        );
      }
    }

    activeSession = session.copyWith(
      manifestUrl: nextManifest,
      drm: nextDrm,
      expiresAt: hb.expiresAt,
      sources: nextSources,
    );
  }

  void prepareForSwitchOut() {
    if (_disposed) return;
    unawaited(_playerEngine.pause());
    unawaited(_playerEngine.setVolume(0.0));
    unawaited(_aiDubbingEngine.stop());
  }

  Future<void> flushProgressBeforeExit() {
    final active = _inFlightExitFlush;
    if (active != null) {
      return active;
    }
    final future = _performFlushProgressBeforeExit().whenComplete(() {
      _inFlightExitFlush = null;
    });
    _inFlightExitFlush = future;
    return future;
  }

  Future<void> _performFlushProgressBeforeExit() async {
    if (_disposed) return;
    try {
      await _saveLocalProgress(syncRemote: true).timeout(
        const Duration(milliseconds: 1500),
        onTimeout: () {},
      );
    } catch (_) {}
    activityBus?.notifyWatchProgressChanged();
  }

  Future<void> _saveLocalProgress({
    bool forceCompleted = false,
    bool syncRemote = true,
    EpisodeItem? episodeOverride,
  }) async {
    if (offlineRecord == null &&
        !capabilities.supportsProgressTracking &&
        !forceCompleted) {
      return;
    }
    final posSec = playerSnapshot.position.inSeconds;
    if (posSec < 1 && !forceCompleted) return;

    final titleDetail = detail;
    final episode = episodeOverride ?? currentEpisode;
    if (titleDetail != null && episode != null) {
      if (episodeOverride == null && _loadedMediaEpisodeId != episode.id) {
        return;
      }
      final durSec = playerSnapshot.duration.inSeconds > 0
          ? playerSnapshot.duration.inSeconds
          : episode.durationSeconds;
      final completed = forceCompleted ||
          (durSec > 0 && posSec >= (durSec * 0.95).round());

      try {
        await _playbackRepository.saveLocalWatchProgress(
          ContinueWatchingItem(
            episodeId: episode.id,
            titleId: titleDetail.id,
            titleSlug: titleDetail.slug,
            episodeSlug: episode.slug,
            title: titleDetail.title,
            episodeTitle: episode.title,
            posterUrl: titleDetail.posterUrl,
            backdropUrl: titleDetail.backdropUrl,
            positionSeconds: posSec,
            durationSeconds: durSec,
            completed: completed,
            updatedAt: DateTime.now().toUtc(),
          ),
        );
      } catch (_) {}

      if (syncRemote && _authSession.isSignedIn && (posSec > 0 || completed)) {
        try {
          await _playbackRepository.saveWatchProgress(
            episodeId: episode.id,
            titleId: titleDetail.id,
            titleSlug: titleDetail.slug,
            episodeSlug: episode.slug,
            title: titleDetail.title,
            episodeTitle: episode.title,
            posterUrl: titleDetail.posterUrl,
            backdropUrl: titleDetail.backdropUrl,
            positionSeconds: posSec,
            durationSeconds: durSec,
            completed: completed,
          );
        } catch (_) {}
      }
      return;
    }

    final offline = offlineRecord;
    if (offline != null) {
      if (episodeOverride == null && _loadedMediaEpisodeId != offline.episodeId) {
        return;
      }
      final durSec = playerSnapshot.duration.inSeconds;
      final completed = forceCompleted ||
          (durSec > 0 && posSec >= (durSec * 0.95).round());
      try {
        await _playbackRepository.saveLocalWatchProgress(
          ContinueWatchingItem(
            episodeId: offline.episodeId,
            titleId: offline.titleSlug,
            titleSlug: offline.titleSlug,
            episodeSlug: offline.episodeId,
            title: offline.titleName,
            episodeTitle: offline.episodeTitle,
            posterUrl: offline.posterUrl,
            positionSeconds: posSec,
            durationSeconds: durSec,
            completed: completed,
            updatedAt: DateTime.now().toUtc(),
          ),
        );
      } catch (_) {}
    }
  }

  Future<void> _releaseActiveResources() async {
    _stopHeartbeat();

    final session = activeSession;
    activeSession = null;
    if (session != null) {
      try {
        await _playbackRepository.releaseSession(session.sessionId);
      } catch (_) {}
    }

    final vault = _vaultSession;
    _vaultSession = null;
    if (vault != null) {
      await vault.close();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _playbackEpoch += 1;
    _subtitleSearchEpoch += 1;
    _subtitleImportEpoch += 1;
    _aiDubCueLoadEpoch += 1;
    _episodeCommentsEpoch += 1;
    _reviewsEpoch += 1;
    settingsRepository?.removeListener(_onSettingsChanged);
    coinRepository?.removeListener(_onCoinRepositoryChanged);
    activityBus?.removeListener(_onActivityBusChanged);
    _controlsTimer?.cancel();
    _seekFeedbackTimer?.cancel();
    _gestureFeedbackTimer?.cancel();
    _autoNextTimer?.cancel();
    _sleepTimer?.cancel();
    _adTimer?.cancel();
    _unlockAdTimer?.cancel();
    _retargetCooldownTimer?.cancel();
    _aiDubPrefetchDebounceTimer?.cancel();
    _playerNoticeTimer?.cancel();
    _statsTimer?.cancel();
    _statsTimer = null;
    _stopWatchPartyHostSyncTimer();
    _clearWatchPartyReactionTimers();
    final pendingSettings = _pendingSettingsSave;
    _pendingSettingsSave = null;
    _settingsSaveTimer?.cancel();
    _settingsSaveTimer = null;
    if (pendingSettings != null && settingsRepository != null) {
      unawaited(settingsRepository!.update(pendingSettings));
    }
    _cancelBackendAiSubtitleJob();
    _watchPartySub?.cancel();
    _watchPartyHostToken = null;
    _syncingWatchPartyEpisodeId = null;
    watchPartyRepository?.disconnect();

    if (_inFlightExitFlush == null) {
      unawaited(_saveLocalProgress());
    }

    if (isFullscreen) {
      if (PlatformInfo.isAndroid) {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      } else {
        _windowControl.setFullscreen(false);
      }
    }
    if (isAlwaysOnTop) {
      _windowControl.setAlwaysOnTop(false);
    }
    if (_brightnessAdjusted) {
      _windowControl.setScreenBrightness(-1.0);
    }
    if (_lastKeepScreenOn) {
      _lastKeepScreenOn = false;
      _windowControl.setKeepScreenOn(false);
    }
    if (_lastPipIsPlaying == true || _lastPipAutoEnter == true) {
      _lastPipIsPlaying = false;
      _lastPipAutoEnter = false;
      unawaited(
        _windowControl
            .setPipPlaybackState(isPlaying: false, autoEnterEnabled: false)
            .catchError((_) => false),
      );
    }

    _snapshotSub?.cancel();
    _releaseActiveResources();
    _aiDubbingEngine.dispose();
    _playerEngine.dispose();
    playbackSnapshotNotifier.dispose();
    aiDubActiveCueNotifier.dispose();
    gestureFeedbackNotifier.dispose();
    autoNextCountdownNotifier.dispose();
    sleepTimerRemainingNotifier.dispose();
    adSecondsRemainingNotifier.dispose();
    playerNoticeNotifier.dispose();
    secondarySubtitleTextNotifier.dispose();
    playbackStatsNotifier.dispose();
    watchPartyReactionsNotifier.dispose();
    super.dispose();
  }
}

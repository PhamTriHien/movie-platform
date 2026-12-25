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
import '../../../domain/ports/auth_session_port.dart';
import '../../../domain/ports/window_control_port.dart';
import '../../../offline/desktop_offline_vault.dart';
import '../../../player/ai_dubbing_engine.dart';
import '../../../player/ai_dubbing_models.dart';
import '../../../player/app_player_engine.dart';
import '../../core/user_error_formatter.dart';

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
    required this._catalogRepository,
    required this._playbackRepository,
    required this._offlineRepository,
    required this._authSession,
    required this._windowControl,
    required this._playerEngine,
    AiDubbingEngine? aiDubbingEngine,
    this.settingsRepository,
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

  final CatalogRepository _catalogRepository;
  final PlaybackRepository _playbackRepository;
  final OfflineRepository _offlineRepository;
  final AuthSessionPort _authSession;
  final WindowControlPort _windowControl;
  final AppPlayerEngine _playerEngine;
  final AiDubbingEngine _aiDubbingEngine;
  final SettingsRepository? settingsRepository;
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
  VideoFitMode fitMode = VideoFitMode.contain;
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
  StreamSubscription<WatchPartyWsEvent>? _watchPartySub;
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
    var targetSec = markers?.introEndSeconds ?? 180;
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

  bool get isHudPinned =>
      isLoading ||
      errorMessage != null ||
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
    final nextStyle = _styleFromSettings(settings);
    final styleChanged = nextStyle.fontSize != _subtitleStyle.fontSize ||
        nextStyle.colorHex != _subtitleStyle.colorHex ||
        nextStyle.backgroundOpacity != _subtitleStyle.backgroundOpacity;
    if (styleChanged) {
      _subtitleStyle = nextStyle;
      _playerEngine.setSubtitleStyle(_subtitleStyle);
      notifyListeners();
    }
  }

  Future<void> initialize() async {
    final epoch = ++_playbackEpoch;
    isLoading = true;
    errorMessage = null;
    showControls = true;

    if (!_engineInitialized) {
      _engineInitialized = true;
      final settings = settingsRepository?.current;
      if (settings != null) {
        autoNextEnabled = settings.autoPlayNext;
        _subtitleStyle = _styleFromSettings(settings);
        fitMode = _fitModeFromSettings(settings.fitMode);
        subtitlesEnabled = settings.subtitlesEnabled;
        subtitleDelaySeconds =
            (settings.subtitleDelayMs / 1000.0).clamp(-10.0, 10.0).toDouble();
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

    if (snapshot.status == PlayerStatus.completed &&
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

  Future<void> updateSubtitleStyle(SubtitleStyleConfig style) async {
    _subtitleStyle = style;
    await _playerEngine.setSubtitleStyle(style);
    final repo = settingsRepository;
    if (repo != null) {
      await repo.update(
        repo.current.copyWith(
          subtitleFontSize: style.fontSize,
          subtitleColorHex: style.colorHex,
          subtitleBgOpacity: style.backgroundOpacity,
        ),
      );
    } else if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> loadExternalSubtitle({
    required String pathOrUrl,
    String label = 'Phụ đề ngoài',
  }) async {
    if (!capabilities.supportsSubtitles) {
      throw StateError('Nguồn phát hiện tại không hỗ trợ phụ đề.');
    }
    final trimmed = pathOrUrl.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Đường dẫn phụ đề không được để trống.');
    }

    final isUri = trimmed.startsWith('http://') ||
        trimmed.startsWith('https://') ||
        trimmed.startsWith('file://') ||
        trimmed.startsWith('content://');

    if (isUri) {
      final parsed = Uri.tryParse(trimmed);
      if (parsed == null || !parsed.hasScheme) {
        throw const FormatException('Liên kết phụ đề không hợp lệ.');
      }
    } else {
      if (!PlatformInfo.localFileExistsSync(trimmed)) {
        throw StateError(
          PlatformInfo.isWeb
              ? 'Trình duyệt Web chỉ hỗ trợ phụ đề dạng liên kết (https://...).'
              : 'Không tìm thấy tệp phụ đề trên thiết bị.',
        );
      }
    }

    final lower = trimmed.toLowerCase();
    final format = lower.endsWith('.srt')
        ? 'srt'
        : (lower.endsWith('.ass') || lower.endsWith('.ssa'))
            ? 'ass'
            : 'vtt';

    final track = SubtitleTrack(
      id: 'ext-${DateTime.now().millisecondsSinceEpoch}',
      languageCode: 'ext',
      label: label.trim().isEmpty ? 'Phụ đề ngoài' : label.trim(),
      format: format,
      url: trimmed,
      isDefault: true,
    );

    externalSubtitles = [
      ...externalSubtitles.where((s) => s.url != trimmed),
      track,
    ];
    selectedSubtitle = track;
    subtitleDelaySeconds = 0.0;
    onUserInteraction();
    await _playerEngine.addExternalSubtitle(track);
    await _playerEngine.setSubtitleDelay(0.0);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> adjustSubtitleDelay(double deltaSeconds) async {
    final next = ((subtitleDelaySeconds + deltaSeconds) * 10).round() / 10.0;
    subtitleDelaySeconds = next.clamp(-10.0, 10.0).toDouble();
    if (isAiDubbingEnabled && !_isAiDubSpeaking) {
      _spokenCueKeys.clear();
      _lastSpokenCueStartSeconds = -1.0;
      _lastSpokenCueEndSeconds = -1.0;
      _lastSpokenNormalizedText = null;
    }
    onUserInteraction();
    await _playerEngine.setSubtitleDelay(subtitleDelaySeconds);
    _scheduleSettingsSave(
      (s) => s.copyWith(subtitleDelayMs: (subtitleDelaySeconds * 1000).round()),
    );
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> resetSubtitleDelay() async {
    subtitleDelaySeconds = 0.0;
    if (isAiDubbingEnabled && !_isAiDubSpeaking) {
      _spokenCueKeys.clear();
      _lastSpokenCueStartSeconds = -1.0;
      _lastSpokenCueEndSeconds = -1.0;
      _lastSpokenNormalizedText = null;
    }
    onUserInteraction();
    await _playerEngine.setSubtitleDelay(0.0);
    _saveSettingsImmediate((s) => s.copyWith(subtitleDelayMs: 0));
    if (!_disposed) {
      notifyListeners();
    }
  }

  String _subtitleIdentityKey(SubtitleTrack track) =>
      '${track.languageCode.trim().toLowerCase()}|${track.label.trim().toLowerCase()}';

  Map<String, dynamic> _buildSubtitleContext() {
    final d = detail;
    return {
      'titleSlug': slug,
      if (d != null) ...{
        'title': d.title,
        if (d.originalTitle != null && d.originalTitle!.trim().isNotEmpty)
          'originalTitle': d.originalTitle!.trim(),
        if (d.synopsis != null && d.synopsis!.trim().isNotEmpty)
          'synopsis': d.synopsis!.trim(),
        if (d.countryName != null && d.countryName!.trim().isNotEmpty)
          'countryName': d.countryName!.trim(),
        if (d.genres.isNotEmpty)
          'genres': d.genres.map((g) => g.name).toList(growable: false),
      },
    };
  }

  Future<List<SubtitleTrack>> _applyDiscoveredSubtitles(
    List<SubtitleTrack> fetched,
  ) async {
    final existingUrls = {
      ...(activeSession?.subtitles ?? const <SubtitleTrack>[]).map((s) => s.url),
      ...externalSubtitles.map((s) => s.url),
    };
    final existingKeys = {
      ...(activeSession?.subtitles ?? const <SubtitleTrack>[])
          .map(_subtitleIdentityKey),
      ...externalSubtitles.map(_subtitleIdentityKey),
    };
    final deduped = <SubtitleTrack>[];
    for (final track in fetched) {
      final identityKey = _subtitleIdentityKey(track);
      if (!existingUrls.contains(track.url) &&
          !existingKeys.contains(identityKey)) {
        existingUrls.add(track.url);
        existingKeys.add(identityKey);
        deduped.add(track);
      }
    }
    _discoveredSubtitles = deduped;

    final merged = allSubtitles;
    if (subtitlesEnabled && selectedSubtitle == null && merged.isNotEmpty) {
      final preferred = merged.cast<SubtitleTrack?>().firstWhere(
            (s) =>
                s != null &&
                (s.languageCode.toLowerCase().startsWith('vi') || s.isDefault),
            orElse: () => merged.first,
          );
      if (preferred != null) {
        selectedSubtitle = preferred;
        await _playerEngine.selectSubtitle(preferred);
        if (subtitleDelaySeconds.abs() >= 0.01) {
          await _playerEngine.setSubtitleDelay(subtitleDelaySeconds);
        }
      }
    }
    if (!_disposed && isAiDubbingEnabled && selectedSubtitle != null) {
      await _loadCuesForSelectedSubtitle();
    }
    return merged;
  }

  Future<List<SubtitleTrack>> _fetchEpisodeSubtitlesShared(String episodeId) {
    final inFlight = _inFlightSubtitleSearchFuture;
    if (inFlight != null && _inFlightSubtitleSearchEpisodeId == episodeId) {
      return inFlight;
    }
    final context = _buildSubtitleContext();
    final token = ++_inFlightSubtitleSearchToken;
    final future = () async {
      try {
        return await _playbackRepository.fetchEpisodeSubtitles(
          episodeId,
          titleSlug: slug,
          context: context,
        );
      } finally {
        if (_inFlightSubtitleSearchToken == token) {
          _inFlightSubtitleSearchFuture = null;
          _inFlightSubtitleSearchEpisodeId = null;
        }
      }
    }();
    _inFlightSubtitleSearchEpisodeId = episodeId;
    _inFlightSubtitleSearchFuture = future;
    return future;
  }

  Future<void> _discoverSubtitlesInBackground(String episodeId) async {
    if (!capabilities.supportsSubtitles) return;
    try {
      final fetched = await _fetchEpisodeSubtitlesShared(episodeId);
      if (_disposed ||
          !capabilities.supportsSubtitles ||
          currentEpisode?.id != episodeId ||
          fetched.isEmpty) {
        return;
      }
      await _applyDiscoveredSubtitles(fetched);
      if (!_disposed) {
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<List<SubtitleTrack>> refreshAutoVietsub() async {
    final ep = currentEpisode;
    if (ep == null || !capabilities.supportsSubtitles) {
      return allSubtitles;
    }
    final epoch = ++_subtitleSearchEpoch;
    isSearchingSubtitles = true;
    notifyListeners();
    try {
      final fetched = await _fetchEpisodeSubtitlesShared(ep.id);
      if (_disposed ||
          epoch != _subtitleSearchEpoch ||
          currentEpisode?.id != ep.id) {
        return allSubtitles;
      }
      final applied = await _applyDiscoveredSubtitles(fetched);
      if (_disposed ||
          epoch != _subtitleSearchEpoch ||
          currentEpisode?.id != ep.id) {
        return allSubtitles;
      }
      return applied;
    } catch (_) {
      return allSubtitles;
    } finally {
      if (!_disposed && epoch == _subtitleSearchEpoch) {
        isSearchingSubtitles = false;
        notifyListeners();
      }
    }
  }

  Future<SubtitleTrack> importAndTranslateVietsub({
    String? url,
    String? content,
    String? localFilePath,
    String? label,
    bool translateToVi = true,
  }) async {
    if (!capabilities.supportsSubtitles) {
      throw StateError('Nguồn phát hiện tại không hỗ trợ phụ đề.');
    }
    final epoch = ++_subtitleImportEpoch;
    final targetEpisodeId = currentEpisode?.id;
    isTranslatingSubtitle = true;
    onUserInteraction();
    notifyListeners();
    try {
      var resolvedUrl = url?.trim();
      var resolvedContent = content;
      final candidateLocal = (localFilePath != null &&
              localFilePath.trim().isNotEmpty)
          ? localFilePath.trim()
          : (resolvedContent == null &&
                  resolvedUrl != null &&
                  resolvedUrl.isNotEmpty &&
                  !resolvedUrl.startsWith('http://') &&
                  !resolvedUrl.startsWith('https://'))
              ? resolvedUrl
              : null;

      if (candidateLocal != null) {
        final localText = await PlatformInfo.readLocalFileText(candidateLocal);
        if (_disposed ||
            epoch != _subtitleImportEpoch ||
            currentEpisode?.id != targetEpisodeId) {
          throw StateError('Đã chuyển tập trong khi đọc phụ đề.');
        }
        if (localText == null || localText.trim().isEmpty) {
          throw StateError(
            PlatformInfo.isWeb
                ? 'Trình duyệt Web chỉ hỗ trợ phụ đề dạng liên kết (https://...).'
                : 'Không thể đọc tệp phụ đề trên thiết bị.',
          );
        }
        resolvedContent = localText;
        resolvedUrl = null;
      }

      final result = await _playbackRepository.createVietsubTrackWithProgress(
        url: resolvedUrl,
        content: resolvedContent,
        label: label,
        translateToVi: translateToVi,
        context: _buildSubtitleContext(),
        progressive: true,
        startSeconds: playerSnapshot.position.inSeconds,
      );
      final track = result.track;
      if (_disposed ||
          epoch != _subtitleImportEpoch ||
          currentEpisode?.id != targetEpisodeId) {
        return track;
      }
      externalSubtitles = [
        ...externalSubtitles.where((s) => s.url != track.url),
        track,
      ];
      selectedSubtitle = track;
      subtitleDelaySeconds = 0.0;
      await _playerEngine.addExternalSubtitle(track);
      if (_disposed ||
          epoch != _subtitleImportEpoch ||
          currentEpisode?.id != targetEpisodeId) {
        return track;
      }
      await _playerEngine.setSubtitleDelay(0.0);
      if (_disposed ||
          epoch != _subtitleImportEpoch ||
          currentEpisode?.id != targetEpisodeId) {
        return track;
      }
      final progJob = result.progressiveJob;
      if (progJob != null && !progJob.isTerminal) {
        _attachAiSubtitleJobPoller(progJob);
      }
      if (isAiDubbingEnabled) {
        if (progJob != null && progJob.cues.isNotEmpty) {
          _setAiDubCues(progJob.cues);
          _loadedDubCueUrl = track.url;
          aiDubState = AiDubState.active;
          aiDubError = null;
          _prefetchUpcomingAiDubCues();
          _syncAiDubWithSnapshot(playerSnapshot);
        } else {
          await _loadCuesForSelectedSubtitle();
        }
      }
      return track;
    } finally {
      if (!_disposed && epoch == _subtitleImportEpoch) {
        isTranslatingSubtitle = false;
        notifyListeners();
      }
    }
  }

  void _cancelAiSubtitleGeneration({bool clearStatus = true}) {
    _aiSubtitleJobEpoch += 1;
    _aiSubtitlePollTimer?.cancel();
    _aiSubtitlePollTimer = null;
    _activeAiSubtitleJobId = null;
    _lastAppliedAiSubRevision = 0;
    _lastAppliedAiSubJobId = null;
    _lastAiSubCueCount = 0;
    _lastAiSubProcessedSeconds = 0;
    _consecutiveAiSubPollErrors = 0;
    _isPollingAiSubtitles = false;
    isGeneratingAiSubtitles = false;
    if (clearStatus) {
      _retargetCooldownTimer?.cancel();
      _retargetCooldownTimer = null;
      _pendingRetargetSeconds = null;
      aiSubtitleStatusMessage = null;
      aiSubtitleProgress = null;
      _coveredAiSubtitleRanges = const [];
      _lastAutoRetargetAt = null;
    }
  }

  void _cancelBackendAiSubtitleJob() {
    final jobId = _activeAiSubtitleJobId;
    final shouldCancel =
        jobId != null && jobId.isNotEmpty && isGeneratingAiSubtitles;
    _cancelAiSubtitleGeneration(clearStatus: true);
    if (shouldCancel) {
      unawaited(
        _playbackRepository.cancelAutoGenerateVietsub(jobId).catchError((_) {}),
      );
    }
  }

  void _scheduleNextAiSubtitlePoll(
    String jobId,
    int jobEpoch,
    int cueCount,
    int processedSeconds,
  ) {
    _aiSubtitlePollTimer?.cancel();
    final int delayMs;
    if (cueCount <= 0) {
      delayMs = 1200;
    } else {
      final posSec = playerSnapshot.position.inMilliseconds / 1000.0;
      final aheadSec = processedSeconds - posSec;
      delayMs = aheadSec > 120.0 ? 4000 : 2500;
    }
    _aiSubtitlePollTimer = Timer(
      Duration(milliseconds: delayMs),
      () => unawaited(_pollAiSubtitleJob(jobId, jobEpoch)),
    );
  }

  void _attachAiSubtitleJobPoller(AiSubtitleJobSnapshot snapshot) {
    if (_disposed || snapshot.jobId.isEmpty || snapshot.isTerminal) return;
    _cancelAiSubtitleGeneration(clearStatus: false);
    final jobEpoch = _aiSubtitleJobEpoch;
    _activeAiSubtitleJobId = snapshot.jobId;
    _lastAppliedAiSubJobId = snapshot.jobId;
    _lastAppliedAiSubRevision = snapshot.revision;
    _lastAiSubCueCount = snapshot.cueCount;
    _lastAiSubProcessedSeconds = snapshot.processedSeconds;
    if (snapshot.coveredRanges.isNotEmpty) {
      _coveredAiSubtitleRanges = snapshot.coveredRanges;
    }
    isGeneratingAiSubtitles = true;
    aiSubtitleProgress = snapshot.progress;
    _consecutiveAiSubPollErrors = 0;
    _scheduleNextAiSubtitlePoll(
      snapshot.jobId,
      jobEpoch,
      snapshot.cueCount,
      snapshot.processedSeconds,
    );
  }

  Future<void> _pollAiSubtitleJob(String jobId, int jobEpoch) async {
    if (_disposed ||
        _activeAiSubtitleJobId != jobId ||
        jobEpoch != _aiSubtitleJobEpoch ||
        _isPollingAiSubtitles) {
      return;
    }
    _isPollingAiSubtitles = true;
    try {
      final next = await _playbackRepository.fetchAutoGenerateVietsubStatus(
        jobId,
        sinceRevision:
            _lastAppliedAiSubRevision > 0 ? _lastAppliedAiSubRevision : null,
      );
      if (_disposed ||
          _activeAiSubtitleJobId != jobId ||
          jobEpoch != _aiSubtitleJobEpoch) {
        return;
      }
      _consecutiveAiSubPollErrors = 0;
      await _applyAiSubtitleSnapshot(next);
      if (!next.isTerminal &&
          !_disposed &&
          _activeAiSubtitleJobId == jobId &&
          jobEpoch == _aiSubtitleJobEpoch) {
        _scheduleNextAiSubtitlePoll(
          jobId,
          jobEpoch,
          next.cueCount,
          next.processedSeconds,
        );
      }
    } catch (e) {
      if (_disposed ||
          _activeAiSubtitleJobId != jobId ||
          jobEpoch != _aiSubtitleJobEpoch) {
        return;
      }
      _consecutiveAiSubPollErrors += 1;
      if (_isTransientAiSubPollError(e) && _consecutiveAiSubPollErrors <= 5) {
        _scheduleNextAiSubtitlePoll(
          jobId,
          jobEpoch,
          _lastAiSubCueCount,
          _lastAiSubProcessedSeconds,
        );
        return;
      }
      _cancelAiSubtitleGeneration(clearStatus: false);
      aiSubtitleStatusMessage = formatUserError(e);
      if (isAiDubbingEnabled && selectedSubtitle == null) {
        aiDubState = AiDubState.error;
        aiDubError = aiSubtitleStatusMessage;
      }
      notifyListeners();
    } finally {
      _isPollingAiSubtitles = false;
    }
  }

  void _requestAutoRetarget(int targetSeconds) {
    final now = DateTime.now();
    final last = _lastAutoRetargetAt;
    if (last == null || now.difference(last).inSeconds >= 6) {
      _pendingRetargetSeconds = null;
      _retargetCooldownTimer?.cancel();
      _retargetCooldownTimer = null;
      unawaited(
        generateAutoVietsubFromAudio(
          autoEnableDub: isAiDubbingEnabled,
          forceStartSeconds: targetSeconds,
        ),
      );
      return;
    }
    _pendingRetargetSeconds = targetSeconds;
    if (_retargetCooldownTimer == null) {
      final elapsedMs = now.difference(last).inMilliseconds;
      final waitMs = math.max(50, 6000 - elapsedMs);
      _retargetCooldownTimer = Timer(Duration(milliseconds: waitMs), () {
        _retargetCooldownTimer = null;
        final pending = _pendingRetargetSeconds;
        _pendingRetargetSeconds = null;
        if (_disposed || pending == null) return;
        if (!capabilities.supportsSubtitles ||
            !capabilities.supportsAiDubbing ||
            offlineRecord != null ||
            _activeAiSubtitleJobId == null) {
          return;
        }
        if (!_isPositionCoveredByAiSubtitles(pending.toDouble())) {
          unawaited(
            generateAutoVietsubFromAudio(
              autoEnableDub: isAiDubbingEnabled,
              forceStartSeconds: pending,
            ),
          );
        }
      });
    }
  }

  bool _isTransientAiSubPollError(Object error) {
    if (error is TimeoutException) return true;
    if (error is DomainApiException) {
      final code = error.statusCode;
      if (code == 404 || code == 422 || code == 400 || code == 401 || code == 403) {
        return false;
      }
      return code == 408 || code == 0 || code == 429 || code >= 500;
    }
    return false;
  }

  Future<void> cancelAutoVietsub() async {
    final jobId = _activeAiSubtitleJobId;
    _cancelAiSubtitleGeneration(clearStatus: false);
    aiSubtitleProgress = null;
    aiSubtitleStatusMessage = 'Đã hủy tạo phụ đề AI.';
    if (isAiDubbingEnabled && selectedSubtitle == null) {
      aiDubState = AiDubState.noSubtitles;
      aiDubError =
          'Chưa có phụ đề để đọc. Hãy bấm Tìm Vietsub hoặc Nạp phụ đề ngoài.';
    }
    if (!_disposed) {
      notifyListeners();
    }
    if (jobId != null && jobId.isNotEmpty) {
      try {
        await _playbackRepository.cancelAutoGenerateVietsub(jobId);
      } catch (_) {}
    }
  }

  bool _isPositionCoveredByAiSubtitles(double sec) {
    if (_coveredAiSubtitleRanges.isEmpty) return true;
    for (final range in _coveredAiSubtitleRanges) {
      if (range.length >= 2 && sec >= range[0] - 1.0 && sec <= range[1] + 1.0) {
        return true;
      }
    }
    return false;
  }

  Future<void> _applyAiSubtitleSnapshot(
    AiSubtitleJobSnapshot snapshot,
  ) async {
    if (_disposed) return;
    aiSubtitleProgress = snapshot.progress;
    _lastAiSubCueCount = snapshot.cueCount;
    _lastAiSubProcessedSeconds = snapshot.processedSeconds;
    if (snapshot.coveredRanges.isNotEmpty) {
      _coveredAiSubtitleRanges = snapshot.coveredRanges;
    }

    if (snapshot.status == 'error') {
      _cancelAiSubtitleGeneration(clearStatus: false);
      aiSubtitleStatusMessage = snapshot.error ?? 'Không thể tạo phụ đề AI từ âm thanh.';
      if (isAiDubbingEnabled && selectedSubtitle == null) {
        aiDubState = AiDubState.error;
        aiDubError = aiSubtitleStatusMessage;
      }
      if (!_disposed) notifyListeners();
      return;
    }

    if (snapshot.status == 'completed') {
      _aiSubtitlePollTimer?.cancel();
      _aiSubtitlePollTimer = null;
      _isPollingAiSubtitles = false;
      isGeneratingAiSubtitles = false;
      aiSubtitleProgress = 1.0;
      aiSubtitleStatusMessage =
          'Đã tạo xong ${snapshot.cueCount} câu phụ đề tiếng Việt';
    } else if (snapshot.status == 'paused') {
      _aiSubtitlePollTimer?.cancel();
      _aiSubtitlePollTimer = null;
      _isPollingAiSubtitles = false;
      isGeneratingAiSubtitles = false;
      aiSubtitleStatusMessage =
          'Đã dịch ${snapshot.cueCount} câu thoại (tạm dừng, sẽ tiếp tục khi xem tới)';
    } else if (snapshot.cueCount > 0) {
      final pct = snapshot.progress != null
          ? ' (${(snapshot.progress! * 100).round()}%)'
          : '';
      aiSubtitleStatusMessage =
          'Đã nhận diện ${snapshot.cueCount} câu thoại, đang dịch tiếp$pct...';
    } else {
      aiSubtitleStatusMessage = 'Đang nghe và nhận diện lời thoại từ âm thanh...';
    }

    final track = snapshot.track;
    final isNewJob =
        snapshot.jobId.isNotEmpty && snapshot.jobId != _lastAppliedAiSubJobId;
    final needsApplyTrack = !snapshot.cuesUnchanged &&
        track != null &&
        snapshot.cueCount > 0 &&
        (isNewJob ||
            snapshot.revision > _lastAppliedAiSubRevision ||
            selectedSubtitle == null ||
            (isAiDubbingEnabled && _aiDubCues.isEmpty));
    if (needsApplyTrack) {
      _lastAppliedAiSubJobId = snapshot.jobId;
      _lastAppliedAiSubRevision = snapshot.revision;
      final isSameTrack = selectedSubtitle?.id == track.id;
      final preservedDelay = isSameTrack ? subtitleDelaySeconds : 0.0;
      externalSubtitles = [
        ...externalSubtitles.where(
          (s) => s.id != track.id && s.label != track.label,
        ),
        track,
      ];
      selectedSubtitle = track;
      subtitleDelaySeconds = preservedDelay;
      await _playerEngine.addExternalSubtitle(track);
      await _playerEngine.setSubtitleDelay(preservedDelay);

      if (!_disposed && isAiDubbingEnabled && snapshot.cues.isNotEmpty) {
        _setAiDubCues(snapshot.cues);
        _loadedDubCueUrl = track.url;
        aiDubState = AiDubState.active;
        aiDubError = null;
        _prefetchUpcomingAiDubCues();
        _syncAiDubWithSnapshot(playerSnapshot);
      }
    }

    if (!_disposed &&
        isAiDubbingEnabled &&
        aiDubState == AiDubState.loading &&
        (snapshot.status == 'completed' || snapshot.status == 'paused')) {
      if (_aiDubCues.isNotEmpty) {
        aiDubState = AiDubState.active;
        aiDubError = null;
        _prefetchUpcomingAiDubCues();
        _syncAiDubWithSnapshot(playerSnapshot);
      } else if (selectedSubtitle != null) {
        unawaited(_loadCuesForSelectedSubtitle());
      } else {
        aiDubState = AiDubState.noSubtitles;
        aiDubError =
            'Chưa có phụ đề để đọc. Hãy bấm Tìm Vietsub hoặc Nạp phụ đề ngoài.';
      }
    }

    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<bool> generateAutoVietsubFromAudio({
    bool autoEnableDub = false,
    int? forceStartSeconds,
  }) async {
    final ep = currentEpisode;
    if (ep == null ||
        !capabilities.supportsSubtitles ||
        !capabilities.supportsAiDubbing ||
        offlineRecord != null) {
      aiSubtitleStatusMessage =
          'Nguồn phát hiện tại không hỗ trợ nhận diện âm thanh trực tiếp.';
      if (isAiDubbingEnabled && selectedSubtitle == null) {
        aiDubState = AiDubState.noSubtitles;
        aiDubError = aiSubtitleStatusMessage;
      }
      if (!_disposed) notifyListeners();
      return false;
    }

    if (autoEnableDub || isAiDubbingEnabled) {
      unawaited(_aiDubbingEngine.prime());
    }

    if (forceStartSeconds == null &&
        isGeneratingAiSubtitles &&
        _activeAiSubtitleJobId != null) {
      return true;
    }

    if (forceStartSeconds != null) {
      _lastAutoRetargetAt = DateTime.now();
      _pendingRetargetSeconds = null;
      _retargetCooldownTimer?.cancel();
      _retargetCooldownTimer = null;
    }
    final priorRevision = _lastAppliedAiSubRevision;
    final priorJobId = _lastAppliedAiSubJobId;
    final priorRanges = _coveredAiSubtitleRanges;
    final priorCueCount = _lastAiSubCueCount;
    final priorProcessedSeconds = _lastAiSubProcessedSeconds;
    _cancelAiSubtitleGeneration(clearStatus: false);
    final jobEpoch = _aiSubtitleJobEpoch;
    _lastAppliedAiSubRevision = priorRevision;
    _lastAppliedAiSubJobId = priorJobId;
    _coveredAiSubtitleRanges = priorRanges;
    _lastAiSubCueCount = priorCueCount;
    _lastAiSubProcessedSeconds = priorProcessedSeconds;
    isGeneratingAiSubtitles = true;
    aiSubtitleProgress = null;
    aiSubtitleStatusMessage = 'Đang kết nối bộ nhận diện lời thoại...';
    if ((autoEnableDub || isAiDubbingEnabled) && _aiDubCues.isEmpty) {
      aiDubState = AiDubState.loading;
      aiDubError = null;
    }
    onUserInteraction();
    notifyListeners();

    try {
      final snapshot = await _playbackRepository.startAutoGenerateVietsub(
        episodeId: ep.id,
        sourceId: selectedSourceId,
        titleSlug: slug,
        startSeconds: forceStartSeconds ?? playerSnapshot.position.inSeconds,
        context: _buildSubtitleContext(),
      );
      if (_disposed ||
          currentEpisode?.id != ep.id ||
          jobEpoch != _aiSubtitleJobEpoch) {
        return false;
      }
      _activeAiSubtitleJobId = snapshot.jobId;
      _consecutiveAiSubPollErrors = 0;
      await _applyAiSubtitleSnapshot(snapshot);

      if (!snapshot.isTerminal &&
          _activeAiSubtitleJobId == snapshot.jobId &&
          jobEpoch == _aiSubtitleJobEpoch) {
        _scheduleNextAiSubtitlePoll(
          snapshot.jobId,
          jobEpoch,
          snapshot.cueCount,
          snapshot.processedSeconds,
        );
      }
      return true;
    } catch (e) {
      if (_disposed || jobEpoch != _aiSubtitleJobEpoch) return false;
      _cancelAiSubtitleGeneration(clearStatus: false);
      aiSubtitleStatusMessage = formatUserError(e);
      if (isAiDubbingEnabled && selectedSubtitle == null) {
        aiDubState = AiDubState.error;
        aiDubError = aiSubtitleStatusMessage;
      }
      notifyListeners();
      return false;
    }
  }

  double _computeNeuralServerRate() {
    return (aiDubSpeechRate * aiDubVoice.speedBias).clamp(0.75, 2.25).toDouble();
  }

  double _computeStableAiDubRate(double playbackSpeed) {
    final safeSpeed = playbackSpeed.clamp(0.5, 2.5).toDouble();
    return (_computeNeuralServerRate() * safeSpeed).clamp(0.6, 2.5).toDouble();
  }

  double? _computeCueMaxDuration(int cueIndex) {
    if (cueIndex < 0 || cueIndex >= _aiDubCues.length) return null;
    final cue = _aiDubCues[cueIndex];
    final cueDur = cue.endSeconds - cue.startSeconds;
    if (cueDur <= 0.1) return null;
    var available = cueDur + 0.45;
    if (cueIndex + 1 < _aiDubCues.length) {
      final gapUntilNext =
          _aiDubCues[cueIndex + 1].startSeconds - cue.startSeconds;
      available = gapUntilNext > 0.2
          ? math.min(cueDur + 0.45, gapUntilNext - 0.15)
          : cueDur;
    }
    final clamped = available.clamp(0.45, 30.0);
    return ((clamped * 20).round() / 20.0).toDouble();
  }

  void _setAiDubCues(List<AiDubCue> cues) {
    _aiDubCues = cues;
    if (cues.isEmpty) {
      _aiDubNormalizedTexts = const [];
      _aiDubCueKeys = const [];
      _maxAiDubCueDurationSeconds = 0.0;
      return;
    }
    final normalized = List<String>.filled(cues.length, '', growable: false);
    final keys = List<String>.filled(cues.length, '', growable: false);
    var maxDur = 0.0;
    for (var i = 0; i < cues.length; i += 1) {
      final cue = cues[i];
      final norm = _normalizeDubText(cue.text);
      normalized[i] = norm;
      keys[i] = '${(cue.startSeconds * 10).round()}|$norm';
      final dur = cue.endSeconds - cue.startSeconds;
      if (dur > maxDur) {
        maxDur = dur;
      }
    }
    _aiDubNormalizedTexts = normalized;
    _aiDubCueKeys = keys;
    _maxAiDubCueDurationSeconds = maxDur;
  }

  int _lowerBoundCueIndex(double targetSeconds) {
    final cues = _aiDubCues;
    if (cues.isEmpty) return 0;
    final threshold = targetSeconds - _maxAiDubCueDurationSeconds - 0.5;
    var low = 0;
    var high = cues.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (cues[mid].startSeconds < threshold) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  void _prefetchUpcomingAiDubCues({
    int? fromIndex,
    double? overridePositionSeconds,
  }) {
    if (_aiDubCues.isEmpty) return;
    var startIdx = fromIndex;
    if (startIdx == null) {
      final baseSec = overridePositionSeconds ??
          (playerSnapshot.position.inMilliseconds / 1000.0);
      final sec = baseSec - subtitleDelaySeconds;
      final candidate = _lowerBoundCueIndex(sec);
      var found = -1;
      for (var i = candidate; i < _aiDubCues.length; i += 1) {
        if (_aiDubCues[i].endSeconds >= sec) {
          found = i;
          break;
        }
      }
      startIdx = found >= 0 ? found : (candidate < _aiDubCues.length ? candidate : 0);
    } else {
      startIdx += 1;
    }
    final serverRate = _computeNeuralServerRate();
    for (var offset = 0; offset < 4; offset += 1) {
      final idx = startIdx + offset;
      if (idx >= 0 && idx < _aiDubCues.length) {
        _aiDubbingEngine.prefetchUrl(
          _playbackRepository.buildAiDubTtsUrl(
            _aiDubCues[idx].text,
            voice: aiDubVoice.id,
            rate: serverRate,
            maxDuration: _computeCueMaxDuration(idx),
          ),
        );
      }
    }
  }

  void _scheduleDebouncedAiDubPrefetch() {
    _aiDubPrefetchDebounceTimer?.cancel();
    _aiDubPrefetchDebounceTimer = Timer(const Duration(milliseconds: 220), () {
      _aiDubPrefetchDebounceTimer = null;
      if (_disposed || !isAiDubbingEnabled || _aiDubCues.isEmpty) return;
      _prefetchUpcomingAiDubCues();
    });
  }

  String _normalizeDubText(String text) =>
      text.replaceAll(_wsRegex, ' ').trim().toLowerCase();

  void _resetAiDubCursorForSeek() {
    _aiDubPlaybackEpoch += 1;
    _isAiDubSpeaking = false;
    _activeSpokenCueKey = null;
    _lastSpokenCueStartSeconds = -1.0;
    _lastSpokenCueEndSeconds = -1.0;
    _lastSpokenNormalizedText = null;
    _spokenCueKeys.clear();
    _isAiDubEnginePaused = false;
    aiDubActiveCueText = null;
    _aiDubbingEngine.cancelPrefetches();
    unawaited(_aiDubbingEngine.stop());
    unawaited(_setOriginalAudioDucked(false));
  }

  Future<void> unlockAiDubAudio() async {
    onUserInteraction();
    aiDubAutoplayBlocked = false;
    await _aiDubbingEngine.prime();
    _aiDubPlaybackEpoch += 1;
    _isAiDubSpeaking = false;
    _activeSpokenCueKey = null;
    _lastSpokenCueStartSeconds = -1.0;
    _lastSpokenCueEndSeconds = -1.0;
    _lastSpokenNormalizedText = null;
    _spokenCueKeys.clear();
    aiDubActiveCueText = null;
    if (!_disposed) {
      notifyListeners();
      _syncAiDubWithSnapshot(playerSnapshot);
    }
  }

  Future<void> toggleAiDubbing(bool enabled) async {
    onUserInteraction();
    if (!enabled) {
      await _resetAiDubState(disable: true, clearCueCache: false);
      return;
    }
    if (!capabilities.supportsAiDubbing) {
      await _resetAiDubState(disable: true, clearCueCache: false);
      aiDubError = 'Nguồn phát hiện tại không hỗ trợ lồng tiếng AI.';
      if (!_disposed) notifyListeners();
      return;
    }

    unawaited(_aiDubbingEngine.prime());
    isAiDubbingEnabled = true;
    aiDubError = null;
    aiDubAutoplayBlocked = false;
    _consecutiveAiDubTtsErrors = 0;
    if (aiDubState == AiDubState.error) {
      _spokenCueKeys.clear();
      _lastSpokenCueStartSeconds = -1.0;
      _lastSpokenCueEndSeconds = -1.0;
      _lastSpokenNormalizedText = null;
      _isAiDubSpeaking = false;
      _activeSpokenCueKey = null;
      aiDubActiveCueText = null;
    }
    notifyListeners();

    var triedLoadDuringRefresh = false;
    if (selectedSubtitle == null) {
      if (allSubtitles.isEmpty) {
        try {
          await refreshAutoVietsub();
          triedLoadDuringRefresh = selectedSubtitle != null;
        } catch (_) {}
      } else {
        final viFirst = allSubtitles.cast<SubtitleTrack?>().firstWhere(
              (s) =>
                  s != null &&
                  (s.languageCode.toLowerCase().startsWith('vi') ||
                      s.label.toLowerCase().contains('việt')),
              orElse: () => allSubtitles.first,
            );
        if (viFirst != null) {
          selectedSubtitle = viFirst;
          await _playerEngine.selectSubtitle(viFirst);
        }
      }
    }

    if (_disposed || !isAiDubbingEnabled) return;
    final posSec = playerSnapshot.position.inMilliseconds / 1000.0;
    final needsRetarget = _activeAiSubtitleJobId != null &&
        _coveredAiSubtitleRanges.isNotEmpty &&
        !_isPositionCoveredByAiSubtitles(posSec);

    if (selectedSubtitle == null || needsRetarget) {
      if (capabilities.supportsSubtitles &&
          capabilities.supportsAiDubbing &&
          currentEpisode != null &&
          offlineRecord == null) {
        await generateAutoVietsubFromAudio(
          autoEnableDub: true,
          forceStartSeconds: needsRetarget ? playerSnapshot.position.inSeconds : null,
        );
        return;
      }
      if (selectedSubtitle == null) {
        await _loadCuesForSelectedSubtitle();
        return;
      }
    }

    if (triedLoadDuringRefresh) {
      if (aiDubState == AiDubState.active &&
          playerSnapshot.isPlaying &&
          !_disposed) {
        _syncAiDubWithSnapshot(playerSnapshot);
      }
      return;
    }

    final loaded = await _loadCuesForSelectedSubtitle();
    if (loaded && playerSnapshot.isPlaying && !_disposed) {
      _syncAiDubWithSnapshot(playerSnapshot);
    }
  }

  Future<bool> _loadCuesForSelectedSubtitle() async {
    final epoch = ++_aiDubCueLoadEpoch;
    final track = selectedSubtitle;
    if (track == null) {
      _setAiDubCues(const []);
      _loadedDubCueUrl = null;
      aiDubState = AiDubState.noSubtitles;
      aiDubError =
          'Chưa có phụ đề để đọc. Hãy bấm Tìm Vietsub hoặc Nạp phụ đề ngoài.';
      if (!_disposed) notifyListeners();
      return false;
    }

    if (_loadedDubCueUrl == track.url && _aiDubCues.isNotEmpty) {
      aiDubState = AiDubState.active;
      aiDubError = null;
      if (!_disposed) notifyListeners();
      return true;
    }

    aiDubState = AiDubState.loading;
    aiDubError = null;
    if (!_disposed) notifyListeners();

    try {
      final lowerLang = track.languageCode.toLowerCase();
      final lowerLabel = track.label.toLowerCase();
      final lowerUrl = track.url.toLowerCase();
      final isViTrack = lowerLang.startsWith('vi') ||
          lowerLabel.contains('việt') ||
          lowerLabel.contains('vietsub') ||
          lowerUrl.contains('/subtitles/cached/');
      final trimmedUrl = track.url.trim();
      final isRemoteHttp = trimmedUrl.startsWith('http://') ||
          trimmedUrl.startsWith('https://');
      String? localText;
      if (!isRemoteHttp && !trimmedUrl.startsWith('content://')) {
        localText = await PlatformInfo.readLocalFileText(trimmedUrl);
        if (_disposed || epoch != _aiDubCueLoadEpoch) return false;
        if (localText == null || localText.trim().isEmpty) {
          if (!_disposed && isAiDubbingEnabled) {
            aiDubState = AiDubState.error;
            aiDubError = 'Không thể đọc tệp phụ đề cục bộ để lồng tiếng.';
            notifyListeners();
          }
          return false;
        }
      }
      final result = await _playbackRepository.fetchAiDubCuesProgressive(
        vttUrl: localText != null ? null : trimmedUrl,
        vttText: localText,
        translateToVi: !isViTrack,
        context: _buildSubtitleContext(),
        startSeconds: playerSnapshot.position.inSeconds,
      );
      if (_disposed || epoch != _aiDubCueLoadEpoch || !isAiDubbingEnabled) {
        return false;
      }
      final cues = result.cues;
      _setAiDubCues(cues);
      if (result.track != null && result.track!.url.isNotEmpty) {
        final resolvedTrack = result.track!;
        externalSubtitles = [
          ...externalSubtitles.where(
            (s) => s.id != resolvedTrack.id && s.url != resolvedTrack.url,
          ),
          resolvedTrack,
        ];
        selectedSubtitle = resolvedTrack;
        _loadedDubCueUrl = resolvedTrack.url;
      } else {
        _loadedDubCueUrl = track.url;
      }
      final progJob = result.progressiveJob;
      if (progJob != null && !progJob.isTerminal) {
        _attachAiSubtitleJobPoller(progJob);
      }
      _aiDubPlaybackEpoch += 1;
      _consecutiveAiDubTtsErrors = 0;
      _activeSpokenCueKey = null;
      _lastSpokenCueStartSeconds = -1.0;
      _lastSpokenCueEndSeconds = -1.0;
      _lastSpokenNormalizedText = null;
      _spokenCueKeys.clear();
      _isAiDubSpeaking = false;
      aiDubActiveCueText = null;
      if (cues.isEmpty) {
        aiDubState = AiDubState.noSubtitles;
        aiDubError = 'Phụ đề hiện tại chưa có câu thoại nào để lồng tiếng.';
        notifyListeners();
        return false;
      }
      aiDubState = AiDubState.active;
      _prefetchUpcomingAiDubCues();
      notifyListeners();
      return true;
    } catch (e) {
      if (!_disposed && epoch == _aiDubCueLoadEpoch) {
        aiDubState = AiDubState.error;
        aiDubError = formatUserError(e);
        notifyListeners();
      }
      return false;
    }
  }

  Future<void> setAiDubVoice(AiDubVoiceProfile voice) async {
    aiDubVoice = voice;
    onUserInteraction();
    _saveSettingsImmediate((s) => s.copyWith(aiDubVoice: voice.id));
    _aiDubbingEngine.cancelPrefetches();
    await _aiDubbingEngine.setRate(
      _computeStableAiDubRate(playerSnapshot.playbackSpeed),
      preservePitch: voice.preservePitch,
    );
    _scheduleDebouncedAiDubPrefetch();
    if (!_disposed) notifyListeners();
  }

  Future<void> setAiDubSpeechRate(double nextRate) async {
    aiDubSpeechRate = nextRate.clamp(0.75, 2.25).toDouble();
    onUserInteraction();
    _aiDubbingEngine.cancelPrefetches();
    await _aiDubbingEngine.setRate(
      _computeStableAiDubRate(playerSnapshot.playbackSpeed),
      preservePitch: aiDubVoice.preservePitch,
    );
    _scheduleDebouncedAiDubPrefetch();
    if (!_disposed) notifyListeners();
  }

  Future<void> setAiDubVolume(double nextVolume) async {
    aiDubVolume = nextVolume.clamp(0.0, 1.0);
    onUserInteraction();
    await _aiDubbingEngine.setVolume(aiDubVolume);
    if (!_disposed) notifyListeners();
  }

  Future<void> setAiDubOriginalDuckRatio(double nextRatio) async {
    aiDubOriginalDuckRatio = nextRatio.clamp(0.0, 1.0);
    onUserInteraction();
    if (_isOriginalAudioDucked) {
      await _playerEngine.setVolume(_userTargetVolume * aiDubOriginalDuckRatio);
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> _setOriginalAudioDucked(bool duck) async {
    if (_isOriginalAudioDucked == duck) return;
    _isOriginalAudioDucked = duck;
    if (_userTargetVolume <= 0.001) return;
    final target = (duck
            ? (_userTargetVolume * aiDubOriginalDuckRatio)
            : _userTargetVolume)
        .clamp(0.0, 1.0);
    if (!duck) {
      _isRestoringDuckVolume = true;
    }
    try {
      await _playerEngine.setVolume(target);
    } finally {
      if (!duck) {
        _isRestoringDuckVolume = false;
      }
    }
  }

  void _syncAiDubWithSnapshot(PlayerSnapshot snapshot) {
    final posSec = snapshot.position.inMilliseconds / 1000.0;
    final durSec = snapshot.duration.inSeconds;
    final lookaheadSec = durSec > 0
        ? math.min(posSec + 25.0, durSec.toDouble())
        : (posSec + 25.0);
    if (!isGeneratingAiSubtitles &&
        _activeAiSubtitleJobId != null &&
        _coveredAiSubtitleRanges.isNotEmpty &&
        !_isPositionCoveredByAiSubtitles(lookaheadSec) &&
        capabilities.supportsSubtitles &&
        capabilities.supportsAiDubbing &&
        offlineRecord == null) {
      _requestAutoRetarget(snapshot.position.inSeconds);
    }

    if (!capabilities.supportsAiDubbing ||
        !isAiDubbingEnabled ||
        aiDubState != AiDubState.active ||
        _aiDubCues.isEmpty) {
      _lastObservedPosition = snapshot.position;
      return;
    }

    if (!snapshot.isPlaying) {
      _lastObservedPosition = snapshot.position;
      if (!_isAiDubEnginePaused) {
        _isAiDubEnginePaused = true;
        unawaited(_aiDubbingEngine.pause());
        unawaited(_setOriginalAudioDucked(false));
      }
      return;
    }

    final safeSpeed = snapshot.playbackSpeed.clamp(0.5, 2.5).toDouble();
    final deltaMs = (snapshot.position - _lastObservedPosition).inMilliseconds;
    final forwardJumpThresholdMs = (4000 * safeSpeed).round();
    if ((deltaMs < -1200 || deltaMs > forwardJumpThresholdMs) &&
        (_isAiDubSpeaking || _spokenCueKeys.isNotEmpty)) {
      _resetAiDubCursorForSeek();
    }
    _lastObservedPosition = snapshot.position;

    if (_isAiDubSpeaking) {
      if (_isAiDubEnginePaused && aiDubActiveCueText != null) {
        _isAiDubEnginePaused = false;
        unawaited(_aiDubbingEngine.resume());
        unawaited(_setOriginalAudioDucked(true));
      }
      return;
    }

    final effectiveSec =
        (snapshot.position.inMilliseconds / 1000.0) - subtitleDelaySeconds;

    AiDubCue? nextToSpeak;
    var nextPos = -1;
    String? nextKey;
    String? nextNormText;

    final startIdx = _lowerBoundCueIndex(effectiveSec);
    for (var i = startIdx; i < _aiDubCues.length; i += 1) {
      final cue = _aiDubCues[i];
      if (cue.startSeconds > effectiveSec + 0.04) {
        break;
      }
      final normText = _aiDubNormalizedTexts[i];
      if (normText.isEmpty) {
        continue;
      }
      final key = _aiDubCueKeys[i];
      if (_spokenCueKeys.contains(key)) {
        continue;
      }
      if (_lastSpokenCueStartSeconds >= 0 &&
          cue.startSeconds < _lastSpokenCueStartSeconds - 0.05) {
        continue;
      }
      if (_lastSpokenNormalizedText == normText &&
          cue.startSeconds <= _lastSpokenCueEndSeconds + 0.25) {
        _spokenCueKeys.add(key);
        continue;
      }
      if (effectiveSec <= cue.endSeconds + 0.15) {
        nextToSpeak = cue;
        nextPos = i;
        nextKey = key;
        nextNormText = normText;
        break;
      }
    }

    if (nextToSpeak == null || nextKey == null) {
      if (_isOriginalAudioDucked) {
        unawaited(_setOriginalAudioDucked(false));
      }
      return;
    }

    final selectedCue = nextToSpeak;
    final key = nextKey;
    final epoch = _aiDubPlaybackEpoch;
    final prevStart = _lastSpokenCueStartSeconds;
    final prevEnd = _lastSpokenCueEndSeconds;
    final prevNormText = _lastSpokenNormalizedText;
    var droppedDueToPause = false;
    var cueFailed = false;
    _spokenCueKeys.add(key);
    _activeSpokenCueKey = key;
    _lastSpokenCueStartSeconds = selectedCue.startSeconds;
    _lastSpokenCueEndSeconds = selectedCue.endSeconds;
    _lastSpokenNormalizedText = nextNormText;
    _isAiDubSpeaking = true;
    _isAiDubEnginePaused = false;
    aiDubActiveCueText = selectedCue.text;
    aiDubAutoplayBlocked = false;

    _prefetchUpcomingAiDubCues(fromIndex: nextPos);

    final rate = _computeStableAiDubRate(safeSpeed);
    final serverRate = _computeNeuralServerRate();
    unawaited(
      _aiDubbingEngine.playUrl(
        _playbackRepository.buildAiDubTtsUrl(
          selectedCue.text,
          voice: aiDubVoice.id,
          rate: serverRate,
          maxDuration: _computeCueMaxDuration(nextPos),
        ),
        rate: rate,
        preservePitch: aiDubVoice.preservePitch,
        volume: aiDubVolume,
        onPlaybackStarted: () {
          if (_disposed ||
              epoch != _aiDubPlaybackEpoch ||
              _activeSpokenCueKey != key) {
            return;
          }
          unawaited(_setOriginalAudioDucked(true));
        },
        shouldStartPlayback: () {
          if (_disposed ||
              epoch != _aiDubPlaybackEpoch ||
              _activeSpokenCueKey != key ||
              !isAiDubbingEnabled) {
            return false;
          }
          if (!playerSnapshot.isPlaying) {
            droppedDueToPause = true;
            return false;
          }
          final currentEffectiveSec =
              (playerSnapshot.position.inMilliseconds / 1000.0) -
                  subtitleDelaySeconds;
          if (currentEffectiveSec > selectedCue.endSeconds + 1.20) {
            return false;
          }
          if (currentEffectiveSec > selectedCue.endSeconds + 0.50) {
            final startCheck = _lowerBoundCueIndex(currentEffectiveSec);
            for (var j = startCheck; j < _aiDubCues.length; j += 1) {
              final later = _aiDubCues[j];
              if (later.startSeconds > currentEffectiveSec + 0.04) break;
              if (later.startSeconds > selectedCue.startSeconds &&
                  _aiDubNormalizedTexts[j].isNotEmpty &&
                  currentEffectiveSec <= later.endSeconds + 0.15) {
                return false;
              }
            }
          }
          return true;
        },
        onError: () {
          if (_disposed ||
              epoch != _aiDubPlaybackEpoch ||
              _activeSpokenCueKey != key) {
            return;
          }
          cueFailed = true;
          _consecutiveAiDubTtsErrors += 1;
          if (_consecutiveAiDubTtsErrors >= 3) {
            final changed = aiDubState != AiDubState.error;
            aiDubState = AiDubState.error;
            aiDubError =
                'Không thể phát âm thanh lồng tiếng lúc này. Vui lòng kiểm tra kết nối và thử lại.';
            if (changed && !_disposed) {
              notifyListeners();
            }
          }
        },
        onCompleted: () {
          if (_disposed ||
              epoch != _aiDubPlaybackEpoch ||
              _activeSpokenCueKey != key) {
            return;
          }
          var shouldNotifyStatus = false;
          if (!cueFailed) {
            _consecutiveAiDubTtsErrors = 0;
            if (aiDubState == AiDubState.active && aiDubError != null) {
              aiDubError = null;
              shouldNotifyStatus = true;
            }
          }
          if (droppedDueToPause) {
            _spokenCueKeys.remove(key);
            _lastSpokenCueStartSeconds = prevStart;
            _lastSpokenCueEndSeconds = prevEnd;
            _lastSpokenNormalizedText = prevNormText;
          }
          _isAiDubSpeaking = false;
          _activeSpokenCueKey = null;
          aiDubActiveCueText = null;
          if (aiDubState == AiDubState.active) {
            _syncAiDubWithSnapshot(playerSnapshot);
          }
          if (!_isAiDubSpeaking) {
            unawaited(_setOriginalAudioDucked(false));
          }
          if (!_disposed && shouldNotifyStatus) {
            notifyListeners();
          }
        },
        onAutoplayBlocked: () {
          if (_disposed ||
              epoch != _aiDubPlaybackEpoch ||
              _activeSpokenCueKey != key) {
            return;
          }
          _consecutiveAiDubTtsErrors = 0;
          _isAiDubSpeaking = false;
          _activeSpokenCueKey = null;
          _spokenCueKeys.remove(key);
          aiDubAutoplayBlocked = true;
          unawaited(_setOriginalAudioDucked(false));
          notifyListeners();
        },
      ),
    );
  }

  Future<void> _resetAiDubState({
    bool disable = false,
    bool clearCueCache = true,
  }) async {
    _aiDubPlaybackEpoch += 1;
    _consecutiveAiDubTtsErrors = 0;
    _isAiDubSpeaking = false;
    _activeSpokenCueKey = null;
    _lastSpokenCueStartSeconds = -1.0;
    _lastSpokenCueEndSeconds = -1.0;
    _lastSpokenNormalizedText = null;
    _spokenCueKeys.clear();
    _isAiDubEnginePaused = false;
    aiDubAutoplayBlocked = false;
    aiDubActiveCueText = null;
    if (disable || clearCueCache) {
      _aiDubPrefetchDebounceTimer?.cancel();
      _aiDubPrefetchDebounceTimer = null;
    }
    if (clearCueCache) {
      _setAiDubCues(const []);
      _loadedDubCueUrl = null;
    }
    if (disable) {
      isAiDubbingEnabled = false;
      aiDubState = AiDubState.idle;
      aiDubError = null;
    }
    await _aiDubbingEngine.stop();
    if (disable) {
      await _aiDubbingEngine.releaseIdleResources();
    }
    await _setOriginalAudioDucked(false);
    if (!_disposed) notifyListeners();
  }

  void _handlePlaybackCompleted() {
    _saveLocalProgress(forceCompleted: true);
    commercialRepository?.recordTelemetryEvent(
      eventType: 'complete',
      titleSlug: slug,
      episodeId: currentEpisode?.id,
      sourceId: selectedSourceId,
    );

    if (sleepTimerPreset == SleepTimerPreset.endOfEpisode) {
      sleepTimerPreset = SleepTimerPreset.off;
      sleepTimerRemaining = null;
      cancelAutoNext();
      return;
    }

    if (autoNextEnabled && hasNextEpisode) {
      _startAutoNextCountdown();
    }
  }

  void _startAutoNextCountdown() {
    _autoNextTimer?.cancel();
    autoNextCountdownSeconds = 5;
    notifyListeners();
    _autoNextTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_disposed) {
        timer.cancel();
        return;
      }
      final current = autoNextCountdownSeconds;
      if (current == null) {
        timer.cancel();
        return;
      }
      if (current <= 1) {
        timer.cancel();
        autoNextCountdownSeconds = null;
        notifyListeners();
        playNextEpisode();
      } else {
        autoNextCountdownSeconds = current - 1;
      }
    });
  }

  void setAutoNextEnabled(bool enabled) {
    autoNextEnabled = enabled;
    if (!enabled) {
      cancelAutoNext();
    } else {
      notifyListeners();
    }
    final repo = settingsRepository;
    if (repo != null && repo.current.autoPlayNext != enabled) {
      repo.update(repo.current.copyWith(autoPlayNext: enabled));
    }
  }

  void cancelAutoNext() {
    _autoNextTimer?.cancel();
    _autoNextTimer = null;
    if (autoNextCountdownSeconds != null) {
      autoNextCountdownSeconds = null;
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> playNextNow() async {
    cancelAutoNext();
    await playNextEpisode();
  }

  void setSleepTimer(SleepTimerPreset preset) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    sleepTimerPreset = preset;
    onUserInteraction();

    if (preset == SleepTimerPreset.off ||
        preset == SleepTimerPreset.endOfEpisode) {
      sleepTimerRemaining = null;
      notifyListeners();
      return;
    }

    final minutes = preset.minutes ?? 0;
    sleepTimerRemaining = Duration(minutes: minutes);
    notifyListeners();

    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_disposed) {
        timer.cancel();
        return;
      }
      final remaining = sleepTimerRemaining;
      if (remaining == null) {
        timer.cancel();
        return;
      }
      final next = remaining - const Duration(seconds: 1);
      if (next <= Duration.zero) {
        timer.cancel();
        _sleepTimer = null;
        sleepTimerPreset = SleepTimerPreset.off;
        sleepTimerRemaining = null;
        cancelAutoNext();
        _playerEngine.pause();
        notifyListeners();
      } else {
        sleepTimerRemaining = next;
      }
    });
  }

  Future<void> _loadOffline(String id, {int? expectedEpoch}) async {
    _loadedMediaEpisodeId = null;
    final record = await _offlineRepository.getLocalDownloadById(id);
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }
    if (record == null) {
      throw StateError('Không tìm thấy bản tải ngoại tuyến.');
    }
    offlineRecord = record;
    subtitleDelaySeconds = 0.0;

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
      ),
    );
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }
    _loadedMediaEpisodeId = record.episodeId;
  }

  Future<void> _loadOnline({int? expectedEpoch}) async {
    final titleDetail = await _catalogRepository.fetchTitleDetail(slug);
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }
    detail = titleDetail;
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

  Future<void> _loadCoinContext(String titleSlug) async {
    final repo = coinRepository;
    if (repo == null) return;
    try {
      final unlocks = await repo.fetchTitleUnlocks(titleSlug);
      if (_disposed) return;
      unlockedEpisodeIds
        ..clear()
        ..addAll(unlocks.unlockedEpisodeIds);
      unlockedEpisodeNumbers
        ..clear()
        ..addAll(unlocks.unlockedEpisodeNumbers);
      notifyListeners();
    } catch (_) {}
    try {
      final wallet = await repo.fetchWallet();
      if (_disposed) return;
      coinBalance = wallet.balance;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> refreshEntitlementAndUnlocks() async {
    if (_disposed) return;
    await _loadCoinContext(detail?.slug ?? slug);
    if (_disposed) return;
    if (lockedEpisodeDetails != null ||
        (activeSession != null && !hasUnlimitedEpisodesAccess)) {
      await retryCurrentPlayback();
    }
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

  Future<void> switchEpisode(EpisodeItem episode) async {
    final epoch = ++_playbackEpoch;
    cancelAutoNext();
    _failedSourceIdsForEpisode.clear();
    _isAutoFailingOver = false;
    _prewarmedNextForEpisodeId = null;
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
    subtitleDelaySeconds =
        ((settingsRepository?.current.subtitleDelayMs ?? 0) / 1000.0)
            .clamp(-10.0, 10.0)
            .toDouble();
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
    } on DomainApiException catch (e) {
      if (_disposed || epoch != _playbackEpoch) return;
      if (e.statusCode == 402 && e.code == 'EPISODE_LOCKED') {
        lockedEpisodeDetails = LockedEpisodeDetails.fromDetails(
          e.details ?? const <String, dynamic>{},
          fallbackEpisodeId: episode.id,
          fallbackEpisodeNumber: episode.episodeNumber,
        );
        coinBalance = lockedEpisodeDetails!.currentBalance;
        errorMessage = null;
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

  Future<bool> unlockCurrentEpisodeWithCoins() async {
    final repo = coinRepository;
    final ep = currentEpisode;
    if (repo == null || ep == null || isUnlockingWithCoins) return false;

    isUnlockingWithCoins = true;
    unlockErrorMessage = null;
    notifyListeners();

    try {
      final res = await repo.unlockEpisode(
        episodeId: ep.id,
        titleSlug: slug,
        episodeNumber: ep.episodeNumber,
      );
      if (_disposed) return true;
      unlockedEpisodeIds.add(ep.id);
      if (ep.episodeNumber > 0) {
        unlockedEpisodeNumbers.add(ep.episodeNumber);
      }
      if (res.wallet != null) {
        coinBalance = res.wallet!.balance;
      }
      lockedEpisodeDetails = null;
      isUnlockingWithCoins = false;
      await switchEpisode(ep);
      return true;
    } on DomainApiException catch (e) {
      if (_disposed) return false;
      unlockErrorMessage = e.message;
      final balanceRaw = e.details?['currentBalance'];
      if (balanceRaw is num && lockedEpisodeDetails != null) {
        coinBalance = balanceRaw.toInt();
        lockedEpisodeDetails =
            lockedEpisodeDetails!.copyWith(currentBalance: coinBalance);
      }
      return false;
    } catch (e) {
      if (_disposed) return false;
      unlockErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isUnlockingWithCoins = false;
        notifyListeners();
      }
    }
  }

  Future<void> startRewardAdForUnlock() async {
    final repo = coinRepository;
    final ep = currentEpisode;
    if (repo == null ||
        ep == null ||
        isStartingUnlockAd ||
        activeUnlockAdSession != null) {
      return;
    }

    isStartingUnlockAd = true;
    unlockErrorMessage = null;
    notifyListeners();

    try {
      final session = await repo.startAdReward(
        episodeId: ep.id,
        titleSlug: slug,
      );
      if (_disposed) return;
      activeUnlockAdSession = session;
      adCountdownSeconds = session.minWatchSeconds;
      _cancelUnlockAdTimer();
      if (adCountdownSeconds > 0) {
        _unlockAdTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
          if (_disposed || activeUnlockAdSession == null) {
            timer.cancel();
            return;
          }
          if (adCountdownSeconds <= 1) {
            adCountdownSeconds = 0;
            timer.cancel();
          } else {
            adCountdownSeconds -= 1;
          }
          notifyListeners();
        });
      }
    } on DomainApiException catch (e) {
      if (_disposed) return;
      unlockErrorMessage = e.message;
    } catch (e) {
      if (_disposed) return;
      unlockErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed) {
        isStartingUnlockAd = false;
        notifyListeners();
      }
    }
  }

  void cancelRewardAdForUnlock() {
    _cancelUnlockAdTimer();
    activeUnlockAdSession = null;
    adCountdownSeconds = 0;
    notifyListeners();
  }

  void _cancelUnlockAdTimer() {
    _unlockAdTimer?.cancel();
    _unlockAdTimer = null;
  }

  Future<bool> completeRewardAdForUnlock() async {
    final repo = coinRepository;
    final ep = currentEpisode;
    final session = activeUnlockAdSession;
    if (repo == null ||
        ep == null ||
        session == null ||
        adCountdownSeconds > 0 ||
        isClaimingUnlockAd) {
      return false;
    }

    isClaimingUnlockAd = true;
    unlockErrorMessage = null;
    notifyListeners();

    try {
      final res = await repo.completeAdReward(
        tokenId: session.tokenId,
        autoUnlockEpisodeId: ep.id,
        titleSlug: slug,
        episodeNumber: ep.episodeNumber,
      );
      if (_disposed) return true;
      _cancelUnlockAdTimer();
      activeUnlockAdSession = null;
      adCountdownSeconds = 0;
      unlockedEpisodeIds.add(res.unlockedEpisodeId ?? ep.id);
      if (ep.episodeNumber > 0) {
        unlockedEpisodeNumbers.add(ep.episodeNumber);
      }
      if (res.wallet != null) {
        coinBalance = res.wallet!.balance;
      }
      lockedEpisodeDetails = null;
      isClaimingUnlockAd = false;
      await switchEpisode(ep);
      return true;
    } on DomainApiException catch (e) {
      if (_disposed) return false;
      unlockErrorMessage = e.message;
      return false;
    } catch (e) {
      if (_disposed) return false;
      unlockErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isClaimingUnlockAd = false;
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
      ),
    );
    if (subtitlesEnabled &&
        selectedSubtitle != null &&
        subtitleDelaySeconds.abs() >= 0.01) {
      await _playerEngine.setSubtitleDelay(subtitleDelaySeconds);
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
    onUserInteraction();
    await _playerEngine.setFitMode(fitMode);
    _saveSettingsImmediate((s) => s.copyWith(fitMode: _fitModeToSettings(fitMode)));
    notifyListeners();
  }

  Future<void> setFitMode(VideoFitMode mode) async {
    fitMode = mode;
    onUserInteraction();
    await _playerEngine.setFitMode(fitMode);
    _saveSettingsImmediate((s) => s.copyWith(fitMode: _fitModeToSettings(fitMode)));
    notifyListeners();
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
    _saveSettingsImmediate(
      (s) => s.copyWith(
        subtitlesEnabled: track != null,
        preferredSubtitleLanguage: track?.languageCode,
        subtitleDelayMs: 0,
      ),
    );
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
      await _playbackRepository.sendHeartbeat(
        sessionId: session.sessionId,
        positionSeconds: posSec >= 0 ? posSec : 0,
        durationSeconds: durSec > 0 ? durSec : episode.durationSeconds,
      );
    } catch (_) {}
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

  Future<void> _initOnlineCommunityAndStatus(TitleDetail titleDetail) async {
    try {
      if (_authSession.isSignedIn) {
        final watchlist =
            await _catalogRepository.fetchWatchlist(includeRemote: true);
        isInWatchlist = watchlist.any((item) => item.id == titleDetail.id);
      } else {
        isInWatchlist = await _catalogRepository.isTitleInLocalWatchlist(
          titleDetail.id,
        );
      }
      if (!_disposed) {
        notifyListeners();
      }
    } catch (_) {
      try {
        isInWatchlist = await _catalogRepository.isTitleInLocalWatchlist(
          titleDetail.id,
        );
        if (!_disposed) {
          notifyListeners();
        }
      } catch (_) {}
    }
    await loadReviews();
  }

  Future<void> _onEpisodeChangedForCommunity(EpisodeItem episode) async {
    await Future.wait([
      _refreshCurrentEpisodeDownloadState(episode.id),
      loadEpisodeComments(resetPage: true),
    ]);
  }

  Future<void> _refreshCurrentEpisodeDownloadState(String episodeId) async {
    try {
      final downloads = await _offlineRepository.syncAndListDownloads();
      if (_disposed || currentEpisode?.id != episodeId) return;
      final downloaded = downloads.any(
        (d) =>
            d.episodeId == episodeId &&
            d.status == OfflineDownloadStatus.active,
      );
      if (isCurrentEpisodeDownloaded != downloaded) {
        isCurrentEpisodeDownloaded = downloaded;
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> toggleWatchlist() async {
    final titleDetail = detail;
    if (titleDetail == null || isTogglingWatchlist) return;

    isTogglingWatchlist = true;
    notifyListeners();
    try {
      if (isInWatchlist) {
        await _catalogRepository.removeFromWatchlist(
          titleDetail.id,
          syncRemote: _authSession.isSignedIn,
        );
        isInWatchlist = false;
      } else {
        await _catalogRepository.saveToWatchlist(
          titleDetail,
          syncRemote: _authSession.isSignedIn,
        );
        isInWatchlist = true;
      }
    } catch (_) {
    } finally {
      isTogglingWatchlist = false;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  Future<String?> downloadCurrentEpisode() async {
    final titleDetail = detail;
    final episode = currentEpisode;
    if (titleDetail == null || episode == null) return null;
    if (!capabilities.supportsDownload) return null;
    if (isDownloadingCurrentEpisode || isCurrentEpisodeDownloaded) return null;

    isDownloadingCurrentEpisode = true;
    currentEpisodeDownloadProgress = 0.0;
    notifyListeners();

    try {
      await _offlineRepository.authorizeAndDownload(
        title: titleDetail,
        episode: episode,
        onProgress: (completed, total) {
          if (total > 0 && !_disposed && currentEpisode?.id == episode.id) {
            currentEpisodeDownloadProgress = completed / total;
            notifyListeners();
          }
        },
      );
      if (!_disposed && currentEpisode?.id == episode.id) {
        isCurrentEpisodeDownloaded = true;
      }
      return null;
    } on DownloadCancelledException {
      return null;
    } catch (e) {
      return formatUserError(e);
    } finally {
      if (!_disposed) {
        isDownloadingCurrentEpisode = false;
        currentEpisodeDownloadProgress = null;
        notifyListeners();
      }
    }
  }

  Future<void> loadReviews() async {
    final repo = reviewRepository;
    if (repo == null) return;

    final epoch = ++_reviewsEpoch;
    isLoadingReviews = true;
    isLoadingMoreReviews = false;
    reviewsErrorMessage = null;
    _reviewsPage = 1;
    if (!_disposed) {
      notifyListeners();
    }

    try {
      final fetched = await repo.fetchTitleReviews(
        slug,
        page: 1,
        limit: _communityPageSize,
      );
      if (_disposed || epoch != _reviewsEpoch) return;
      reviewsResponse = fetched;
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return;
      reviewsErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isLoadingReviews = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMoreReviews() async {
    final repo = reviewRepository;
    final current = reviewsResponse;
    if (repo == null ||
        current == null ||
        isLoadingMoreReviews ||
        isSubmittingReview ||
        !current.hasMore) {
      return;
    }

    final epoch = _reviewsEpoch;
    isLoadingMoreReviews = true;
    notifyListeners();

    try {
      final nextPage = _reviewsPage + 1;
      final fetched = await repo.fetchTitleReviews(
        slug,
        page: nextPage,
        limit: _communityPageSize,
      );
      if (_disposed || epoch != _reviewsEpoch || isSubmittingReview) return;
      final seenIds = current.reviews.map((item) => item.id).toSet();
      final merged = <UserReviewItem>[
        ...current.reviews,
        for (final item in fetched.reviews)
          if (!seenIds.contains(item.id)) item,
      ];
      _reviewsPage = nextPage;
      reviewsResponse = fetched.copyWith(reviews: merged);
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return;
      reviewActionErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isLoadingMoreReviews = false;
        notifyListeners();
      }
    }
  }

  Future<bool> submitTitleReview({
    required int rating,
    required String comment,
    required String authorName,
  }) async {
    final repo = reviewRepository;
    if (repo == null) return false;

    final epoch = ++_reviewsEpoch;
    isLoadingMoreReviews = false;
    isSubmittingReview = true;
    reviewActionErrorMessage = null;
    notifyListeners();

    try {
      final trimmedName = authorName.trim();
      final resolvedName = trimmedName.isEmpty ? defaultAuthorName : trimmedName;
      final result = await repo.submitReview(
        slug: slug,
        titleId: detail?.id,
        rating: rating,
        comment: comment.trim(),
        authorName: resolvedName,
      );
      if (_disposed || epoch != _reviewsEpoch) return true;

      final current = reviewsResponse;
      final existingReviews = current?.reviews ?? const <UserReviewItem>[];
      final existingIndex = existingReviews.indexWhere(
        (item) => item.id == result.review.id || item.isMine,
      );
      final updatedReviews = <UserReviewItem>[
        result.review,
        for (var i = 0; i < existingReviews.length; i++)
          if (i != existingIndex) existingReviews[i],
      ];
      final nextTotal = existingIndex >= 0
          ? math.max(current?.total ?? updatedReviews.length, updatedReviews.length)
          : math.max((current?.total ?? 0) + 1, result.userSummary.totalReviews);

      reviewsResponse = TitleReviewsResponse(
        titleSlug: current?.titleSlug.isNotEmpty == true ? current!.titleSlug : slug,
        userSummary: result.userSummary,
        myReview: result.review,
        externalRatings: current?.externalRatings ?? const [],
        reviews: updatedReviews,
        total: nextTotal,
      );
      return true;
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return false;
      reviewActionErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isSubmittingReview = false;
        notifyListeners();
      }
    }
  }

  Future<bool> deleteMyTitleReview() async {
    final repo = reviewRepository;
    final current = reviewsResponse;
    final myReview = current?.myReview;
    if (repo == null || current == null || myReview == null) return false;

    final epoch = ++_reviewsEpoch;
    isLoadingMoreReviews = false;
    isSubmittingReview = true;
    reviewActionErrorMessage = null;
    notifyListeners();

    try {
      final nextSummary = await repo.deleteReview(
        slug: slug,
        reviewId: myReview.id,
      );
      if (_disposed || epoch != _reviewsEpoch) return true;

      final remainingReviews = current.reviews
          .where((item) => item.id != myReview.id && !item.isMine)
          .toList(growable: false);

      reviewsResponse = current.copyWith(
        userSummary: nextSummary ?? current.userSummary,
        clearMyReview: true,
        reviews: remainingReviews,
        total: math.max(0, current.total - 1),
      );
      unawaited(loadReviews());
      return true;
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return false;
      reviewActionErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isSubmittingReview = false;
        notifyListeners();
      }
    }
  }

  Future<void> setCommentsFilterOnlyCurrentEpisode(bool onlyCurrent) async {
    if (commentsOnlyCurrentEpisode == onlyCurrent) return;
    commentsOnlyCurrentEpisode = onlyCurrent;
    await loadEpisodeComments(resetPage: true);
  }

  Future<void> loadEpisodeComments({bool resetPage = true}) async {
    final repo = reviewRepository;
    if (repo == null) return;

    final episodeId =
        commentsOnlyCurrentEpisode ? currentEpisode?.id : null;
    if (commentsOnlyCurrentEpisode && (episodeId == null || episodeId.isEmpty)) {
      return;
    }

    final epoch = ++_episodeCommentsEpoch;
    if (resetPage) {
      _episodeCommentsPage = 1;
    }
    isLoadingEpisodeComments = true;
    isLoadingMoreEpisodeComments = false;
    episodeCommentsErrorMessage = null;
    if (!_disposed) {
      notifyListeners();
    }

    try {
      final fetched = await repo.fetchEpisodeComments(
        slug,
        episodeId: episodeId,
        page: 1,
        limit: _communityPageSize,
      );
      if (_disposed || epoch != _episodeCommentsEpoch) return;
      episodeCommentsResponse = fetched;
    } catch (e) {
      if (_disposed || epoch != _episodeCommentsEpoch) return;
      episodeCommentsErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _episodeCommentsEpoch) {
        isLoadingEpisodeComments = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMoreEpisodeComments() async {
    final repo = reviewRepository;
    final current = episodeCommentsResponse;
    if (repo == null ||
        current == null ||
        isLoadingMoreEpisodeComments ||
        !current.hasMore) {
      return;
    }

    final epoch = _episodeCommentsEpoch;
    isLoadingMoreEpisodeComments = true;
    notifyListeners();

    try {
      final nextPage = _episodeCommentsPage + 1;
      final fetched = await repo.fetchEpisodeComments(
        slug,
        episodeId: commentsOnlyCurrentEpisode ? currentEpisode?.id : null,
        page: nextPage,
        limit: _communityPageSize,
      );
      if (_disposed || epoch != _episodeCommentsEpoch) return;
      final seenIds = current.comments.map((item) => item.id).toSet();
      final merged = <EpisodeCommentItem>[
        ...current.comments,
        for (final item in fetched.comments)
          if (!seenIds.contains(item.id)) item,
      ];
      _episodeCommentsPage = nextPage;
      episodeCommentsResponse = fetched.copyWith(comments: merged);
    } catch (e) {
      if (_disposed || epoch != _episodeCommentsEpoch) return;
      episodeCommentActionErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _episodeCommentsEpoch) {
        isLoadingMoreEpisodeComments = false;
        notifyListeners();
      }
    }
  }

  void setReplyingTo(EpisodeCommentItem? comment) {
    replyingToComment = comment;
    notifyListeners();
  }

  void setCommentIsSpoiler(bool value) {
    commentIsSpoiler = value;
    notifyListeners();
  }

  void revealSpoilerComment(String commentId) {
    if (revealedSpoilerCommentIds.add(commentId)) {
      notifyListeners();
    }
  }

  Future<bool> submitEpisodeComment({
    required String authorName,
    int? rating,
    required String comment,
  }) async {
    final repo = reviewRepository;
    final episode = currentEpisode;
    if (repo == null || episode == null) return false;

    final cleanComment = comment.trim();
    if (cleanComment.isEmpty) {
      episodeCommentActionErrorMessage = 'Vui lòng nhập nội dung bình luận.';
      notifyListeners();
      return false;
    }

    isSubmittingEpisodeComment = true;
    episodeCommentActionErrorMessage = null;
    notifyListeners();

    final parent = replyingToComment;

    try {
      final trimmedName = authorName.trim();
      final resolvedName = trimmedName.isEmpty ? defaultAuthorName : trimmedName;
      final result = await repo.createEpisodeComment(
        slug: slug,
        titleId: detail?.id,
        episodeId: episode.id,
        episodeNumber: episode.episodeNumber,
        episodeTitle: episode.title,
        parentId: parent?.id,
        isSpoiler: commentIsSpoiler,
        authorName: resolvedName,
        rating: parent != null ? null : rating,
        comment: cleanComment,
      );
      if (_disposed) return true;

      final current = episodeCommentsResponse;
      if (parent != null && current != null) {
        final updatedComments = current.comments.map((item) {
          if (item.id != parent.id) return item;
          final nextReplies = [...item.replies, result.comment];
          return item.copyWith(
            replyCount: nextReplies.length,
            replies: nextReplies,
          );
        }).toList(growable: false);
        episodeCommentsResponse = current.copyWith(
          summary: result.summary,
          comments: updatedComments,
        );
      } else {
        final nextComments = <EpisodeCommentItem>[
          result.comment,
          ...(current?.comments ?? const <EpisodeCommentItem>[]),
        ];
        final nextTotal = math.max(
          (current?.total ?? 0) + 1,
          nextComments.length,
        );
        episodeCommentsResponse = EpisodeCommentsResponse(
          titleSlug: slug,
          episodeId: commentsOnlyCurrentEpisode ? episode.id : null,
          summary: result.summary,
          comments: nextComments,
          page: current?.page ?? 1,
          limit: current?.limit ?? _communityPageSize,
          total: nextTotal,
        );
      }

      replyingToComment = null;
      commentIsSpoiler = false;
      return true;
    } catch (e) {
      if (_disposed) return false;
      episodeCommentActionErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isSubmittingEpisodeComment = false;
        notifyListeners();
      }
    }
  }

  Future<void> toggleCommentLike(String commentId) async {
    final repo = reviewRepository;
    if (repo == null) return;
    try {
      final res = await repo.toggleEpisodeCommentLike(
        slug: slug,
        commentId: commentId,
      );
      if (_disposed) return;
      final current = episodeCommentsResponse;
      if (current == null) return;

      EpisodeCommentItem updateNode(EpisodeCommentItem item) {
        final updatedReplies = item.replies.map(updateNode).toList(growable: false);
        if (item.id == res.commentId) {
          return item.copyWith(
            likeCount: res.likeCount,
            isLikedByMe: res.liked,
            replies: updatedReplies,
          );
        }
        return item.copyWith(replies: updatedReplies);
      }

      episodeCommentsResponse = current.copyWith(
        comments: current.comments.map(updateNode).toList(growable: false),
      );
      notifyListeners();
    } catch (e) {
      if (!_disposed) {
        episodeCommentActionErrorMessage = formatUserError(e);
        notifyListeners();
      }
    }
  }

  Future<String?> reportComment({
    required EpisodeCommentItem comment,
    required String reason,
    String details = '',
  }) async {
    final repo = commercialRepository;
    if (repo == null) return 'Chức năng báo cáo chưa khả dụng.';
    try {
      await repo.createReport(
        reportType: 'comment_abuse',
        titleSlug: slug,
        episodeId: comment.episodeId,
        targetId: comment.id,
        reason: reason,
        details: details,
      );
      return null;
    } catch (e) {
      return formatUserError(e);
    }
  }

  Future<String?> reportBrokenStream({
    String reportType = 'broken_stream',
    required String reason,
    String details = '',
  }) async {
    final repo = commercialRepository;
    if (repo == null) return 'Chức năng báo lỗi chưa khả dụng.';
    try {
      await repo.createReport(
        reportType: reportType,
        titleSlug: slug,
        episodeId: currentEpisode?.id,
        targetId: selectedSourceId,
        reason: reason,
        details: details,
      );
      return null;
    } catch (e) {
      return formatUserError(e);
    }
  }

  Future<void> _checkAndPlayPreRollAd(EpisodeItem episode) async {
    final repo = commercialRepository;
    if (repo == null || offlineRecord != null) return;
    try {
      final schedule = await repo.fetchAdSchedule(
        titleSlug: slug,
        episodeId: episode.id,
      );
      if (_disposed || schedule.adFree || schedule.slots.isEmpty) return;
      final slot = schedule.slots.first;
      activeAdSlot = slot;
      adSecondsRemaining = slot.durationSeconds;
      adElapsedSeconds = 0;
      notifyListeners();
      unawaited(
        repo.recordAdImpression(
          campaignId: slot.campaignId,
          eventType: 'impression',
          episodeId: episode.id,
        ),
      );
      _adTimer?.cancel();
      _adTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (_disposed || activeAdSlot == null) {
          timer.cancel();
          return;
        }
        adElapsedSeconds += 1;
        adSecondsRemaining = math.max(0, adSecondsRemaining - 1);
        if (adSecondsRemaining <= 0) {
          timer.cancel();
          unawaited(
            repo.recordAdImpression(
              campaignId: slot.campaignId,
              eventType: 'complete',
              episodeId: episode.id,
            ),
          );
          _stopAdPlayback(clearSlot: true);
          _playerEngine.play();
        }
      });
    } catch (_) {}
  }

  void skipAd() {
    final slot = activeAdSlot;
    if (slot == null || !canSkipAd) return;
    commercialRepository?.recordAdImpression(
      campaignId: slot.campaignId,
      eventType: 'skip',
      episodeId: currentEpisode?.id,
    );
    _stopAdPlayback(clearSlot: true);
    _playerEngine.play();
  }

  String? recordAdClick() {
    final slot = activeAdSlot;
    if (slot == null) return null;
    commercialRepository?.recordAdImpression(
      campaignId: slot.campaignId,
      eventType: 'click',
      episodeId: currentEpisode?.id,
    );
    return slot.clickUrl;
  }

  void _stopAdPlayback({bool clearSlot = false}) {
    _adTimer?.cancel();
    _adTimer = null;
    if (clearSlot && activeAdSlot != null) {
      activeAdSlot = null;
      adSecondsRemaining = 0;
      adElapsedSeconds = 0;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  Future<bool> createWatchParty({String? hostName}) async {
    final repo = watchPartyRepository;
    final episode = currentEpisode;
    if (repo == null || episode == null) {
      watchPartyErrorMessage = 'Tính năng xem chung chưa sẵn sàng.';
      notifyListeners();
      return false;
    }

    isWatchPartyConnecting = true;
    watchPartyErrorMessage = null;
    notifyListeners();

    try {
      final resolvedName =
          (hostName != null && hostName.trim().isNotEmpty)
              ? hostName.trim()
              : defaultAuthorName;
      final room = await repo.createRoom(
        titleSlug: slug,
        titleName: detail?.title ?? slug,
        episodeId: episode.id,
        episodeNumber: episode.episodeNumber,
        hostName: resolvedName,
      );
      _watchPartyHostToken = room.hostToken;
      await _connectWatchPartyRoom(room, name: resolvedName, isHost: true);
      return true;
    } catch (e) {
      watchPartyErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isWatchPartyConnecting = false;
        notifyListeners();
      }
    }
  }

  Future<bool> joinWatchParty({
    required String code,
    String? guestName,
  }) async {
    final repo = watchPartyRepository;
    final cleanCode = code.trim().toUpperCase();
    if (repo == null || cleanCode.isEmpty) {
      watchPartyErrorMessage = 'Vui lòng nhập mã phòng hợp lệ.';
      notifyListeners();
      return false;
    }

    isWatchPartyConnecting = true;
    watchPartyErrorMessage = null;
    notifyListeners();

    try {
      final resolvedName =
          (guestName != null && guestName.trim().isNotEmpty)
              ? guestName.trim()
              : defaultAuthorName;
      final room = await repo.fetchRoom(cleanCode);
      _watchPartyHostToken = null;
      await _connectWatchPartyRoom(room, name: resolvedName, isHost: false);
      return true;
    } catch (e) {
      watchPartyErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isWatchPartyConnecting = false;
        notifyListeners();
      }
    }
  }

  Future<void> _connectWatchPartyRoom(
    WatchPartyRoom room, {
    required String name,
    required bool isHost,
  }) async {
    final repo = watchPartyRepository;
    if (repo == null) return;
    await _watchPartySub?.cancel();
    watchPartyRoom = room;
    watchPartyParticipants = room.participants;
    watchPartyMessages = room.messages;
    watchPartyIsHost = isHost;

    final stream = await repo.connectToRoom(
      code: room.code,
      name: name,
      isHost: isHost,
      hostToken: isHost ? _watchPartyHostToken : null,
    );
    _watchPartySub = stream.listen(_onWatchPartyEvent);
  }

  void _onWatchPartyEvent(WatchPartyWsEvent event) {
    if (_disposed) return;
    switch (event.type) {
      case 'room_snapshot':
        if (event.room != null) {
          watchPartyRoom = event.room;
          watchPartyParticipants = event.room!.participants;
          watchPartyMessages = event.room!.messages;
          final token = event.room!.hostToken?.trim();
          if (token != null && token.isNotEmpty) {
            _watchPartyHostToken = token;
          }
        }
        if (event.selfIsHost != null) {
          watchPartyIsHost = event.selfIsHost!;
        }
        if (!watchPartyIsHost &&
            watchPartySyncEnabled &&
            event.room != null) {
          _applyRemoteWatchPartyState(event.room!.state);
        }
        notifyListeners();
      case 'participants_update':
        if (event.participants != null) {
          watchPartyParticipants = event.participants!;
          notifyListeners();
        }
      case 'host_promoted':
        watchPartyIsHost = event.isHost ?? true;
        notifyListeners();
      case 'state_sync':
        if (!watchPartyIsHost &&
            watchPartySyncEnabled &&
            event.state != null) {
          _applyRemoteWatchPartyState(event.state!);
        }
      case 'chat_message':
        if (event.message != null) {
          watchPartyMessages = [...watchPartyMessages, event.message!];
          notifyListeners();
        }
      case 'error':
        watchPartyErrorMessage = event.errorMessage;
        notifyListeners();
      case 'disconnected':
        notifyListeners();
    }
  }

  void _applyRemoteWatchPartyState(WatchPartyStateSnapshot state) {
    if (state.episodeId.isNotEmpty &&
        state.episodeId != currentEpisode?.id &&
        _syncingWatchPartyEpisodeId != state.episodeId) {
      final episodes = detail?.allEpisodes ?? const <EpisodeItem>[];
      final matchingEp = episodes.cast<EpisodeItem?>().firstWhere(
            (e) => e?.id == state.episodeId,
            orElse: () => null,
          );
      if (matchingEp != null) {
        _syncingWatchPartyEpisodeId = matchingEp.id;
        unawaited(_syncRemoteWatchPartyEpisode(matchingEp, state));
        return;
      }
    }
    _applyRemotePlaybackControls(state);
  }

  Future<void> _syncRemoteWatchPartyEpisode(
    EpisodeItem matchingEp,
    WatchPartyStateSnapshot state,
  ) async {
    try {
      await switchEpisode(matchingEp);
      if (_disposed || !watchPartySyncEnabled) return;
      _applyRemotePlaybackControls(state);
    } finally {
      if (_syncingWatchPartyEpisodeId == matchingEp.id) {
        _syncingWatchPartyEpisodeId = null;
      }
    }
  }

  void _applyRemotePlaybackControls(WatchPartyStateSnapshot state) {
    if ((playerSnapshot.playbackSpeed - state.playbackRate).abs() > 0.05) {
      _playerEngine.setPlaybackSpeed(state.playbackRate);
    }
    final diff = (playerSnapshot.position.inSeconds - state.positionSeconds).abs();
    if (diff > 2.5) {
      _playerEngine.seekTo(
        Duration(milliseconds: (state.positionSeconds * 1000).round()),
      );
    }
    if (state.playing && !playerSnapshot.isPlaying) {
      _playerEngine.play();
    } else if (!state.playing && playerSnapshot.isPlaying) {
      _playerEngine.pause();
    }
  }

  void _broadcastWatchPartySyncIfHost({
    double? overrideSpeed,
    String? overrideEpisodeId,
  }) {
    if (!capabilities.supportsWatchParty ||
        !watchPartyIsHost ||
        !watchPartySyncEnabled ||
        watchPartyRoom == null) {
      return;
    }
    watchPartyRepository?.sendStateSync(
      playing: playerSnapshot.isPlaying,
      positionSeconds: playerSnapshot.position.inMilliseconds / 1000.0,
      playbackRate: overrideSpeed ?? playerSnapshot.playbackSpeed,
      episodeId: overrideEpisodeId ?? currentEpisode?.id,
    );
  }

  void syncWatchPartyPlaybackNow() {
    _broadcastWatchPartySyncIfHost();
  }

  void setWatchPartySyncEnabled(bool enabled) {
    watchPartySyncEnabled = enabled;
    notifyListeners();
  }

  void sendWatchPartyChat(String text) {
    watchPartyRepository?.sendChat(text);
  }

  Future<void> leaveWatchParty() async {
    await _watchPartySub?.cancel();
    _watchPartySub = null;
    await watchPartyRepository?.disconnect();
    watchPartyRoom = null;
    watchPartyParticipants = const [];
    watchPartyMessages = const [];
    watchPartyIsHost = false;
    watchPartyErrorMessage = null;
    _watchPartyHostToken = null;
    _syncingWatchPartyEpisodeId = null;
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<bool> deleteEpisodeComment(String commentId) async {
    final repo = reviewRepository;
    if (repo == null) return false;

    episodeCommentActionErrorMessage = null;
    try {
      final ok = await repo.deleteEpisodeComment(
        slug: slug,
        commentId: commentId,
      );
      if (!ok || _disposed) return ok;

      final current = episodeCommentsResponse;
      if (current != null) {
        final remaining = current.comments
            .where((item) => item.id != commentId)
            .toList(growable: false);
        episodeCommentsResponse = current.copyWith(
          comments: remaining,
          total: math.max(0, current.total - 1),
        );
        notifyListeners();
      }
      unawaited(loadEpisodeComments(resetPage: false));
      return true;
    } catch (e) {
      if (!_disposed) {
        episodeCommentActionErrorMessage = formatUserError(e);
        notifyListeners();
      }
      return false;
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
    super.dispose();
  }
}

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../../core/platform/platform_info.dart';
import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/playback_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/review_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/repositories/shorts_repository.dart';
import '../../../domain/models/short_models.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../../player/ai_dubbing_engine.dart';
import '../../../player/ai_dubbing_models.dart';
import '../../../player/app_player_engine.dart';

class ShortsViewModel extends ChangeNotifier {
  ShortsViewModel({
    required this.shortsRepository,
    required this.catalogRepository,
    required this.playbackRepository,
    required this.reviewRepository,
    required this.authSession,
    required this.playerEngineFactory,
    this.settingsRepository,
    this.profileRepository,
    this.activityBus,
    AiDubbingEngine Function()? aiDubbingEngineFactory,
    this.pageLoadDebounce = const Duration(milliseconds: 30),
    this.isWebOverride,
    this.enableStandbyEngineOverride,
  }) : _aiDubbingEngineFactory = aiDubbingEngineFactory ?? createAiDubbingEngine {
    autoAdvanceEnabled = settingsRepository?.current.shortsAutoAdvance ?? false;
    aiVoice = _voiceFromSettings(settingsRepository?.current.aiDubVoice);
    playbackSpeed = _initialPlaybackSpeed(settingsRepository);
    _lastLoadedIsKids = _isKidsMode;
    activityBus?.addListener(_handleActivityBusChanged);
    settingsRepository?.addListener(_handleSettingsChanged);
    profileRepository?.addListener(_handleProfileChanged);
  }

  static const int _pageLimit = 12;
  static const double _aiDubDuckVolume = 0.2;
  static const int _maxPollErrors = 5;
  static const List<double> supportedPlaybackSpeeds = [
    0.75,
    1.0,
    1.25,
    1.5,
    2.0,
  ];
  static const String vietsubModeOff = 'off';
  static const String vietsubModeSubOnly = 'sub_only';
  static const String vietsubModeSubAndDub = 'sub_and_dub';

  final ShortsRepository shortsRepository;
  final CatalogRepository catalogRepository;
  final PlaybackRepository playbackRepository;
  final ReviewRepository reviewRepository;
  final AuthSessionPort authSession;
  final AppPlayerEngine Function() playerEngineFactory;
  final SettingsRepository? settingsRepository;
  final ProfileRepository? profileRepository;
  final UserActivityBus? activityBus;
  final AiDubbingEngine Function() _aiDubbingEngineFactory;
  final Duration pageLoadDebounce;
  final bool? isWebOverride;
  final bool? enableStandbyEngineOverride;

  final ValueNotifier<PlayerSnapshot> playbackSnapshotNotifier =
      ValueNotifier<PlayerSnapshot>(const PlayerSnapshot());
  final ValueNotifier<String?> activeSubtitleNotifier =
      ValueNotifier<String?>(null);
  final ValueNotifier<bool> playPauseFeedbackNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<bool> isSpeedBoostActiveNotifier =
      ValueNotifier<bool>(false);

  bool get isSpeedBoostActive => isSpeedBoostActiveNotifier.value;

  String activeTab = 'drama';
  List<ShortVideoItem> items = const [];
  int currentIndex = 0;
  bool isLoading = false;
  bool isLoadingMore = false;
  bool hasMore = true;
  String? errorMessage;
  String? itemErrorMessage;
  bool isMuted = false;
  bool isAutoplayMutedFallback = false;
  bool isUserPaused = false;
  bool get showPlayPauseFeedback => playPauseFeedbackNotifier.value;
  set showPlayPauseFeedback(bool value) =>
      playPauseFeedbackNotifier.value = value;
  bool isSavedCurrent = false;
  bool isTabActive = false;
  final Map<String, ShortEpisodesResponse> episodesCache =
      <String, ShortEpisodesResponse>{};
  bool isLoadingEpisodes = false;
  String? episodesError;

  bool autoAdvanceEnabled = false;
  VoidCallback? onAutoAdvanceToNextShort;
  double playbackSpeed = 1.0;

  bool isAiEnabled = false;
  bool isAiLoading = false;
  String vietsubMode = vietsubModeOff;
  String _preferredActiveVietsubMode = vietsubModeSubAndDub;
  AiDubState aiState = AiDubState.idle;
  String? aiError;
  bool aiAutoplayBlocked = false;
  AiDubVoiceProfile aiVoice = AiDubVoiceProfile.female;
  bool _lastLoadedIsKids = false;

  bool get isAiDubAudioEnabled => vietsubMode == vietsubModeSubAndDub;
  bool get _isKidsMode => profileRepository?.activeProfile.isKids ?? false;
  double get effectivePlaybackSpeed =>
      isSpeedBoostActiveNotifier.value ? 2.0 : playbackSpeed;

  static AiDubVoiceProfile _voiceFromSettings(String? voiceId) {
    if (voiceId == null || voiceId.isEmpty) return AiDubVoiceProfile.female;
    return AiDubVoiceProfile.values.firstWhere(
      (v) => v.id == voiceId,
      orElse: () => AiDubVoiceProfile.female,
    );
  }

  static double _initialPlaybackSpeed(SettingsRepository? repo) {
    final saved = repo?.current.playbackSpeed;
    if (saved == null || !saved.isFinite) return 1.0;
    return saved.clamp(0.75, 2.0).toDouble();
  }

  AppPlayerEngine? _playerEngine;
  StreamSubscription<PlayerSnapshot>? _snapshotSub;
  AppPlayerEngine? _standbyEngine;
  AiDubbingEngine? _aiDubbingEngine;
  Timer? _pageDebounceTimer;
  Timer? _feedbackTimer;
  Timer? _autoplayWatchdogTimer;
  Timer? _aiPollTimer;

  int _page = 1;
  int? _activeLoadedIndex;
  int _activeEngineSlotId = 0;
  int? _standbyLoadedIndex;
  String? _standbyShortId;
  int _standbyEngineSlotId = 1;
  int _standbyEpoch = 0;
  int _feedEpoch = 0;
  int _loadEpoch = 0;
  int _bookmarkEpoch = 0;
  int _aiJobEpoch = 0;
  int _aiPlaybackEpoch = 0;
  bool _isHandlingCompletion = false;
  bool _disposed = false;
  bool _isDucked = false;
  bool _isAiDubSpeaking = false;
  bool _isAiDubPaused = false;
  bool _isPollingAi = false;
  int _consecutiveAiPollErrors = 0;
  int _lastAiRevision = 0;
  int _lastAiCueCount = 0;
  int _lastAiProcessedSeconds = 0;
  String? _activeAiJobId;
  String? _activeSpokenCueKey;
  double _lastPositionSeconds = 0.0;
  List<AiDubCue> _aiCues = const [];
  List<String> _normalizedCueTexts = const [];
  final Set<String> _spokenCueKeys = <String>{};
  final LinkedHashSet<String> _seenShortIds = LinkedHashSet<String>();
  static const int _maxSeenShortIds = 100;

  List<String> get seenShortIds => List<String>.unmodifiable(_seenShortIds);

  void _markShortSeen(String shortId) {
    final id = shortId.trim();
    if (id.isEmpty) return;
    _seenShortIds.remove(id);
    while (_seenShortIds.length >= _maxSeenShortIds) {
      _seenShortIds.remove(_seenShortIds.first);
    }
    _seenShortIds.add(id);
  }

  Future<void> setPlaybackSpeed(double speed) async {
    if (_disposed || !speed.isFinite) return;
    final clamped = speed.clamp(0.75, 2.0).toDouble();
    playbackSpeed = clamped;
    _safeNotify();
    final applied = isSpeedBoostActiveNotifier.value ? 2.0 : playbackSpeed;
    try {
      await _playerEngine?.setPlaybackSpeed(applied);
    } catch (_) {}
    final repo = settingsRepository;
    if (repo != null && repo.current.playbackSpeed != clamped) {
      try {
        await repo.update(repo.current.copyWith(playbackSpeed: clamped));
      } catch (_) {}
    }
  }

  Future<void> toggleAutoAdvance() async {
    if (_disposed) return;
    autoAdvanceEnabled = !autoAdvanceEnabled;
    _safeNotify();
    final repo = settingsRepository;
    if (repo != null) {
      try {
        await repo.update(
          repo.current.copyWith(shortsAutoAdvance: autoAdvanceEnabled),
        );
      } catch (_) {}
    }
  }

  Future<void> setSpeedBoost(bool active) async {
    if (_disposed) return;
    if (isSpeedBoostActiveNotifier.value == active) return;
    isSpeedBoostActiveNotifier.value = active;
    try {
      await _playerEngine?.setPlaybackSpeed(active ? 2.0 : playbackSpeed);
    } catch (_) {}
  }

  void _resetSpeedBoost() {
    if (!isSpeedBoostActiveNotifier.value) return;
    isSpeedBoostActiveNotifier.value = false;
    unawaited(
      _playerEngine?.setPlaybackSpeed(playbackSpeed).catchError((_) {}),
    );
  }

  bool get _isWeb => isWebOverride ?? kIsWeb;
  bool get _enableStandbyEngine =>
      enableStandbyEngineOverride ?? (_isWeb || PlatformInfo.isDesktop);
  AppPlayerEngine? get playerEngine => _playerEngine;
  int? get activeLoadedIndex => _activeLoadedIndex;
  int? get standbyLoadedIndex => _standbyLoadedIndex;

  AppPlayerEngine? engineForIndex(int index) {
    if (_playerEngine != null && index == _activeLoadedIndex) {
      return _playerEngine;
    }
    if (_standbyEngine != null && index == _standbyLoadedIndex) {
      return _standbyEngine;
    }
    return null;
  }

  int? engineSlotIdForIndex(int index) {
    if (_playerEngine != null && index == _activeLoadedIndex) {
      return _activeEngineSlotId;
    }
    if (_standbyEngine != null && index == _standbyLoadedIndex) {
      return _standbyEngineSlotId;
    }
    return null;
  }
  ShortVideoItem? get currentItem =>
      (currentIndex >= 0 && currentIndex < items.length)
          ? items[currentIndex]
          : null;

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _handleActivityBusChanged() {
    if (_disposed) return;
    final item = currentItem;
    if (item != null) {
      unawaited(_refreshBookmarkState(item.titleId));
    }
  }

  void _handleSettingsChanged() {
    if (_disposed) return;
    final settings = settingsRepository?.current;
    if (settings == null) return;
    var changed = false;
    if (autoAdvanceEnabled != settings.shortsAutoAdvance) {
      autoAdvanceEnabled = settings.shortsAutoAdvance;
      changed = true;
    }
    final nextVoice = _voiceFromSettings(settings.aiDubVoice);
    if (aiVoice != nextVoice) {
      aiVoice = nextVoice;
      changed = true;
    }
    final nextSpeed = _initialPlaybackSpeed(settingsRepository);
    if (playbackSpeed != nextSpeed) {
      playbackSpeed = nextSpeed;
      if (!isSpeedBoostActiveNotifier.value) {
        unawaited(
          _playerEngine?.setPlaybackSpeed(playbackSpeed).catchError((_) {}),
        );
      }
      changed = true;
    }
    if (changed) {
      _safeNotify();
    }
  }

  void _handleProfileChanged() {
    if (_disposed) return;
    final nextIsKids = _isKidsMode;
    if (nextIsKids == _lastLoadedIsKids) return;
    _lastLoadedIsKids = nextIsKids;
    _seenShortIds.clear();
    episodesCache.clear();
    if (isTabActive) {
      unawaited(refreshFeed());
    } else {
      items = const [];
      currentIndex = 0;
      _activeLoadedIndex = null;
      _disposeStandbyEngine();
      _safeNotify();
    }
  }

  AppPlayerEngine _ensurePlayerEngine() {
    final existing = _playerEngine;
    if (existing != null) return existing;
    final created = playerEngineFactory();
    _playerEngine = created;
    _snapshotSub = created.snapshotStream.listen(_handlePlayerSnapshot);
    return created;
  }

  AiDubbingEngine _ensureAiDubbingEngine() {
    return _aiDubbingEngine ??= _aiDubbingEngineFactory();
  }

  void _handlePlayerSnapshot(PlayerSnapshot snapshot) {
    if (_disposed) return;
    playbackSnapshotNotifier.value = snapshot;

    final posSec = snapshot.position.inMilliseconds / 1000.0;
    if (posSec + 1.5 < _lastPositionSeconds) {
      _spokenCueKeys.clear();
    }
    _lastPositionSeconds = posSec;

    if (snapshot.status == PlayerStatus.playing) {
      _autoplayWatchdogTimer?.cancel();
      _autoplayWatchdogTimer = null;
      if (_isAiDubPaused && _isAiDubSpeaking) {
        _isAiDubPaused = false;
        unawaited(_aiDubbingEngine?.resume());
      }
    } else if (snapshot.status == PlayerStatus.paused) {
      if (_isAiDubSpeaking && !_isAiDubPaused) {
        _isAiDubPaused = true;
        unawaited(_aiDubbingEngine?.pause());
        unawaited(_setDucked(false));
      }
    } else if (snapshot.status == PlayerStatus.error) {
      final err = snapshot.errorMessage?.toLowerCase() ?? '';
      if (!isMuted &&
          !isUserPaused &&
          isTabActive &&
          (err.contains('notallowed') ||
              err.contains('autoplay') ||
              err.contains('gesture'))) {
        unawaited(_triggerMutedAutoplayFallback());
        return;
      }
      if (snapshot.errorMessage != null && snapshot.errorMessage!.isNotEmpty) {
        itemErrorMessage = snapshot.errorMessage;
        _safeNotify();
      }
    } else if (snapshot.status == PlayerStatus.completed) {
      unawaited(onVideoCompleted());
      return;
    }

    if (isAiEnabled) {
      _syncAiWithSnapshot(snapshot);
    }
  }

  Future<void> _triggerMutedAutoplayFallback() async {
    if (_disposed || !isTabActive || isUserPaused || isMuted) return;
    _autoplayWatchdogTimer?.cancel();
    _autoplayWatchdogTimer = null;
    isMuted = true;
    isAutoplayMutedFallback = true;
    final engine = _playerEngine;
    if (engine != null) {
      await engine.setVolume(0.0);
      await engine.play();
    }
    _safeNotify();
  }

  void _scheduleWebAutoplayWatchdog(int loadEpoch) {
    _autoplayWatchdogTimer?.cancel();
    _autoplayWatchdogTimer = null;
    if (!_isWeb || isMuted || isUserPaused || !isTabActive) return;
    _autoplayWatchdogTimer = Timer(const Duration(milliseconds: 750), () {
      if (_disposed ||
          loadEpoch != _loadEpoch ||
          !isTabActive ||
          isUserPaused ||
          isMuted) {
        return;
      }
      final status = playbackSnapshotNotifier.value.status;
      if (status == PlayerStatus.ready || status == PlayerStatus.paused) {
        unawaited(_triggerMutedAutoplayFallback());
      }
    });
  }

  Future<void> setTabActive(bool active) async {
    if (_disposed || isTabActive == active) return;
    isTabActive = active;

    if (!active) {
      _pageDebounceTimer?.cancel();
      _pageDebounceTimer = null;
      _autoplayWatchdogTimer?.cancel();
      _autoplayWatchdogTimer = null;
      _resetSpeedBoost();
      unawaited(_playerEngine?.pause());
      _disposeStandbyEngine();
      await _stopAiAndRelease(keepEnabledFlag: false);
      _safeNotify();
      return;
    }

    if (items.isEmpty && !isLoading) {
      await loadFeed();
      return;
    }
    if (items.isNotEmpty) {
      if (_activeLoadedIndex != currentIndex) {
        await _loadAndPlayItem(currentIndex);
      } else if (!isUserPaused) {
        await _playerEngine?.play();
        unawaited(_prewarmAndPreloadNeighbors(currentIndex));
      }
    }
    _safeNotify();
  }

  Future<void> switchTab(String tab) async {
    final normalized = tab == 'clips' ? 'clips' : 'drama';
    if (normalized == activeTab && items.isNotEmpty) return;

    _feedEpoch += 1;
    _loadEpoch += 1;
    _pageDebounceTimer?.cancel();
    _pageDebounceTimer = null;
    _autoplayWatchdogTimer?.cancel();
    _autoplayWatchdogTimer = null;
    _resetSpeedBoost();
    await _stopAiAndRelease(keepEnabledFlag: false);
    await _playerEngine?.pause();
    _disposeStandbyEngine();

    activeTab = normalized;
    items = const [];
    currentIndex = 0;
    _page = 1;
    hasMore = true;
    errorMessage = null;
    itemErrorMessage = null;
    _activeLoadedIndex = null;
    isSavedCurrent = false;
    isUserPaused = false;
    showPlayPauseFeedback = false;
    playbackSnapshotNotifier.value = const PlayerSnapshot();
    _safeNotify();

    await loadFeed(refresh: false);
  }

  Future<void> loadFeed({bool refresh = false}) async {
    if (_disposed) return;
    final epoch = ++_feedEpoch;
    final targetTab = activeTab;
    isLoading = true;
    isLoadingMore = false;
    errorMessage = null;
    itemErrorMessage = null;
    _safeNotify();

    final isKids = _isKidsMode;
    _lastLoadedIsKids = isKids;
    try {
      final response = await shortsRepository.fetchFeed(
        tab: targetTab,
        page: 1,
        limit: _pageLimit,
        refresh: refresh,
        excludeIds: refresh && _seenShortIds.isNotEmpty ? seenShortIds : null,
        isKids: isKids,
      );
      if (_disposed || epoch != _feedEpoch || targetTab != activeTab) return;

      if (refresh && _seenShortIds.isNotEmpty) {
        final unseen = <ShortVideoItem>[];
        final seen = <ShortVideoItem>[];
        for (final item in response.items) {
          if (_seenShortIds.contains(item.shortId)) {
            seen.add(item);
          } else {
            unseen.add(item);
          }
        }
        items = [...unseen, ...seen];
      } else {
        items = List<ShortVideoItem>.from(response.items);
      }
      _page = response.page;
      hasMore = response.hasMore;
      currentIndex = 0;
      _activeLoadedIndex = null;
      _standbyEpoch += 1;
      _standbyLoadedIndex = null;
      _standbyShortId = null;
      isUserPaused = false;
      isLoading = false;
      _safeNotify();

      if (items.isNotEmpty && isTabActive) {
        await _refreshBookmarkState(items.first.titleId);
        await _loadAndPlayItem(0);
      }
    } catch (e) {
      if (_disposed || epoch != _feedEpoch || targetTab != activeTab) return;
      isLoading = false;
      errorMessage = 'Không thể tải danh sách video ngắn. Vui lòng thử lại.';
      _safeNotify();
    }
  }

  Future<void> refreshFeed() async {
    await _stopAiAndRelease(keepEnabledFlag: false);
    await loadFeed(refresh: true);
  }

  Future<void> loadMore() async {
    if (_disposed || isLoading || isLoadingMore || !hasMore) return;
    final epoch = _feedEpoch;
    final targetTab = activeTab;
    final nextPage = _page + 1;
    isLoadingMore = true;
    _safeNotify();

    try {
      final response = await shortsRepository.fetchFeed(
        tab: targetTab,
        page: nextPage,
        limit: _pageLimit,
        isKids: _isKidsMode,
      );
      if (_disposed || epoch != _feedEpoch || targetTab != activeTab) return;

      final existingIds = items.map((e) => e.shortId).toSet();
      final appended = response.items
          .where((e) => e.shortId.isNotEmpty && existingIds.add(e.shortId))
          .toList(growable: false);
      items = List<ShortVideoItem>.from(items)..addAll(appended);
      _page = response.page;
      hasMore = response.hasMore;
      isLoadingMore = false;
      _safeNotify();

      if (currentIndex + 1 < items.length && appended.isNotEmpty) {
        if (isTabActive &&
            _activeLoadedIndex == currentIndex &&
            _standbyLoadedIndex == null) {
          unawaited(_prewarmAndPreloadNeighbors(currentIndex));
        } else if ((items[currentIndex + 1].streamUrl?.trim() ?? '').isEmpty) {
          shortsRepository.prefetchStream(items[currentIndex + 1].shortId);
        }
      }
    } catch (_) {
      if (_disposed || epoch != _feedEpoch || targetTab != activeTab) return;
      isLoadingMore = false;
      _safeNotify();
    }
  }

  void onPageChanged(int index) {
    if (_disposed || index < 0 || index >= items.length) return;
    if (index == currentIndex && _activeLoadedIndex == index) return;

    currentIndex = index;
    _resetSpeedBoost();
    isUserPaused = false;
    showPlayPauseFeedback = false;
    itemErrorMessage = null;
    _lastPositionSeconds = 0.0;
    _autoplayWatchdogTimer?.cancel();
    _autoplayWatchdogTimer = null;
    unawaited(_stopAiAndRelease(keepEnabledFlag: false));
    unawaited(_refreshBookmarkState(items[index].titleId));

    if (_enableStandbyEngine &&
        _standbyEngine != null &&
        _standbyLoadedIndex == index &&
        _standbyShortId == items[index].shortId) {
      _pageDebounceTimer?.cancel();
      _pageDebounceTimer = null;
      _promoteStandbyToActive(index);
      if (index >= items.length - 3) {
        unawaited(loadMore());
      }
      return;
    }

    _standbyEpoch += 1;
    unawaited(_playerEngine?.pause());
    _safeNotify();

    _pageDebounceTimer?.cancel();
    _pageDebounceTimer = Timer(pageLoadDebounce, () {
      if (_disposed || !isTabActive || currentIndex != index) return;
      unawaited(_loadAndPlayItem(index));
    });

    if (index >= items.length - 3) {
      unawaited(loadMore());
    }
  }

  void _promoteStandbyToActive(int index) {
    final epoch = ++_loadEpoch;
    _standbyEpoch += 1;

    final previousActive = _playerEngine;
    final promoted = _standbyEngine!;
    final previousActiveSlot = _activeEngineSlotId;
    final promotedSlot = _standbyEngineSlotId;

    unawaited(_snapshotSub?.cancel());
    _snapshotSub = null;
    unawaited(previousActive?.pause());

    _playerEngine = promoted;
    _activeEngineSlotId = promotedSlot;
    _standbyEngine = previousActive;
    _standbyEngineSlotId = previousActiveSlot;
    _activeLoadedIndex = index;
    _standbyLoadedIndex = null;
    _standbyShortId = null;

    if (index >= 0 && index < items.length) {
      _markShortSeen(items[index].shortId);
    }
    _snapshotSub = promoted.snapshotStream.listen(_handlePlayerSnapshot);
    playbackSnapshotNotifier.value = promoted.currentSnapshot;
    _safeNotify();

    if (!isUserPaused) {
      _scheduleWebAutoplayWatchdog(epoch);
    }

    unawaited(() async {
      try {
        await promoted.setVolume(isMuted ? 0.0 : 1.0);
        await promoted.setPlaybackSpeed(effectivePlaybackSpeed);
        if (_disposed || epoch != _loadEpoch || currentIndex != index) return;
        if (!isUserPaused) {
          await promoted.play();
        }
      } catch (_) {
        if (_disposed || epoch != _loadEpoch || currentIndex != index) return;
        itemErrorMessage = 'Không thể phát video này. Vui lòng thử lại.';
        _safeNotify();
      }
    }());

    unawaited(_prewarmAndPreloadNeighbors(index));
  }

  void _disposeStandbyEngine() {
    _standbyEpoch += 1;
    _standbyLoadedIndex = null;
    _standbyShortId = null;
    final standby = _standbyEngine;
    _standbyEngine = null;
    if (standby != null) {
      unawaited(standby.dispose());
    }
  }

  Future<void> _prewarmAndPreloadNeighbors(int index) async {
    if (_disposed || !isTabActive || index < 0 || index >= items.length) return;
    final standbyEpoch = ++_standbyEpoch;

    final toPrewarm = <String>[];
    if (index + 1 < items.length) {
      toPrewarm.add(items[index + 1].shortId);
    }
    if (index + 2 < items.length) {
      toPrewarm.add(items[index + 2].shortId);
    }
    final nextEpId = items[index].nextEpisodeShortId?.trim();
    if (nextEpId != null && nextEpId.isNotEmpty) {
      toPrewarm.add(nextEpId);
    }
    if (toPrewarm.isNotEmpty) {
      shortsRepository.prewarmShorts(toPrewarm);
    }

    final nextIdx = index + 1;
    if (nextIdx >= items.length) {
      final hadStandby = _standbyLoadedIndex != null;
      _standbyLoadedIndex = null;
      _standbyShortId = null;
      if (hadStandby) {
        _safeNotify();
      }
      return;
    }

    var nextItem = items[nextIdx];
    var resolvedUrl = nextItem.streamUrl?.trim() ?? '';
    var resolvedType = nextItem.streamType;
    var resolvedHeaders = nextItem.headers;

    if (resolvedUrl.isEmpty) {
      try {
        final payload = await shortsRepository.fetchStream(nextItem.shortId);
        if (_disposed ||
            !isTabActive ||
            standbyEpoch != _standbyEpoch ||
            currentIndex != index ||
            nextIdx >= items.length ||
            items[nextIdx].shortId != nextItem.shortId) {
          return;
        }
        resolvedUrl = payload.streamUrl.trim();
        resolvedType = payload.streamType;
        resolvedHeaders = payload.headers;
        nextItem = nextItem.copyWith(
          streamUrl: resolvedUrl,
          streamType: resolvedType,
          headers: resolvedHeaders,
          durationSeconds: payload.durationSeconds > 0
              ? payload.durationSeconds
              : nextItem.durationSeconds,
          aspectRatio: payload.aspectRatio,
          isVertical: payload.isVertical,
          nextEpisodeShortId: payload.nextEpisodeShortId,
          clearNextEpisodeShortId: payload.nextEpisodeShortId == null,
        );
        _updateItemAt(nextIdx, nextItem);
      } catch (_) {
        return;
      }
    }

    if (resolvedUrl.isEmpty) return;
    if (_disposed ||
        !isTabActive ||
        standbyEpoch != _standbyEpoch ||
        currentIndex != index ||
        nextIdx >= items.length ||
        items[nextIdx].shortId == items[currentIndex].shortId) {
      return;
    }

    if (!_enableStandbyEngine) return;

    if (_standbyEngine != null &&
        _standbyLoadedIndex == nextIdx &&
        _standbyShortId == nextItem.shortId) {
      return;
    }

    final hadStandby = _standbyLoadedIndex != null;
    _standbyLoadedIndex = null;
    _standbyShortId = null;
    if (hadStandby) {
      _safeNotify();
    }

    final standby = _standbyEngine ??= playerEngineFactory();
    try {
      await standby.initialize();
      if (_disposed ||
          !isTabActive ||
          standbyEpoch != _standbyEpoch ||
          currentIndex != index ||
          nextIdx >= items.length ||
          items[nextIdx].shortId != nextItem.shortId) {
        return;
      }
      await standby.setVolume(0.0);
      if (_disposed ||
          !isTabActive ||
          standbyEpoch != _standbyEpoch ||
          currentIndex != index) {
        return;
      }
      await standby.load(
        PlayerMediaSource(
          uri: resolvedUrl,
          streamType: resolvedType,
          headers: resolvedHeaders,
          bufferProfile: PlayerBufferProfile.shorts,
          autoPlay: false,
        ),
      );
      if (_disposed ||
          !isTabActive ||
          standbyEpoch != _standbyEpoch ||
          currentIndex != index ||
          nextIdx >= items.length ||
          items[nextIdx].shortId != nextItem.shortId) {
        return;
      }
      _standbyLoadedIndex = nextIdx;
      _standbyShortId = nextItem.shortId;
      _safeNotify();
    } catch (_) {
      if (standbyEpoch == _standbyEpoch) {
        _standbyLoadedIndex = null;
        _standbyShortId = null;
      }
    }
  }

  Future<void> retryCurrentItem() async {
    if (_disposed || items.isEmpty) {
      await loadFeed(refresh: true);
      return;
    }
    itemErrorMessage = null;
    _activeLoadedIndex = null;
    _safeNotify();
    await _loadAndPlayItem(currentIndex);
  }

  Future<void> _loadAndPlayItem(
    int index, {
    bool forceFetchStream = false,
  }) async {
    if (_disposed || !isTabActive || index < 0 || index >= items.length) return;
    final epoch = ++_loadEpoch;
    final initialItem = items[index];
    itemErrorMessage = null;

    var resolvedStreamUrl = initialItem.streamUrl?.trim() ?? '';
    var resolvedStreamType = initialItem.streamType;
    var resolvedHeaders = initialItem.headers;

    if (forceFetchStream || resolvedStreamUrl.isEmpty) {
      try {
        final payload = await shortsRepository.fetchStream(
          initialItem.shortId,
          bypassCache: forceFetchStream,
        );
        if (_disposed || epoch != _loadEpoch || currentIndex != index) return;
        resolvedStreamUrl = payload.streamUrl.trim();
        resolvedStreamType = payload.streamType;
        resolvedHeaders = payload.headers;
        _updateItemAt(
          index,
          initialItem.copyWith(
            streamUrl: resolvedStreamUrl,
            streamType: resolvedStreamType,
            headers: resolvedHeaders,
            durationSeconds: payload.durationSeconds > 0
                ? payload.durationSeconds
                : initialItem.durationSeconds,
            aspectRatio: payload.aspectRatio,
            isVertical: payload.isVertical,
            nextEpisodeShortId: payload.nextEpisodeShortId,
            clearNextEpisodeShortId: payload.nextEpisodeShortId == null,
          ),
        );
      } catch (_) {
        if (_disposed || epoch != _loadEpoch || currentIndex != index) return;
        itemErrorMessage = 'Không thể tải luồng phát cho video này.';
        _safeNotify();
        return;
      }
    }

    if (resolvedStreamUrl.isEmpty) {
      itemErrorMessage = 'Video hiện chưa có nguồn phát khả dụng.';
      _safeNotify();
      return;
    }

    _markShortSeen(initialItem.shortId);
    final engine = _ensurePlayerEngine();
    _activeLoadedIndex = index;
    _lastPositionSeconds = 0.0;
    _safeNotify();

    try {
      await engine.initialize();
      if (_disposed || epoch != _loadEpoch || currentIndex != index) return;
      await engine.setVolume(isMuted ? 0.0 : 1.0);
      await engine.setPlaybackSpeed(effectivePlaybackSpeed);
      await engine.load(
        PlayerMediaSource(
          uri: resolvedStreamUrl,
          streamType: resolvedStreamType,
          headers: resolvedHeaders,
          bufferProfile: PlayerBufferProfile.shorts,
        ),
      );
      if (_disposed || epoch != _loadEpoch || currentIndex != index) return;
      if (isUserPaused) {
        await engine.pause();
      } else {
        _scheduleWebAutoplayWatchdog(epoch);
      }
    } catch (_) {
      if (_disposed || epoch != _loadEpoch || currentIndex != index) return;
      itemErrorMessage = 'Không thể phát video này. Vui lòng thử lại.';
      _safeNotify();
      return;
    }

    unawaited(_prewarmAndPreloadNeighbors(index));
  }

  void _updateItemAt(int index, ShortVideoItem updated) {
    if (index < 0 || index >= items.length) return;
    final next = List<ShortVideoItem>.from(items);
    next[index] = updated;
    items = next;
  }

  Future<void> onVideoCompleted() async {
    if (_disposed || !isTabActive || _isHandlingCompletion) return;
    final item = currentItem;
    if (item == null) return;

    _isHandlingCompletion = true;
    try {
      final nextEpId = item.nextEpisodeShortId;
      if (item.episodeTotal > 1 &&
          item.episodeNumber < item.episodeTotal &&
          nextEpId != null &&
          nextEpId.isNotEmpty) {
        await _swapCurrentEpisodeByShortId(nextEpId);
      } else if (autoAdvanceEnabled && currentIndex + 1 < items.length) {
        onAutoAdvanceToNextShort?.call();
      } else {
        _spokenCueKeys.clear();
        _lastPositionSeconds = 0.0;
        final engine = _playerEngine;
        if (engine != null) {
          await engine.seekTo(Duration.zero);
          if (!isUserPaused) {
            await engine.play();
          }
        }
      }
    } finally {
      _isHandlingCompletion = false;
    }
  }

  Future<void> _swapCurrentEpisodeByShortId(String shortId) async {
    final idx = currentIndex;
    final baseItem = currentItem;
    if (baseItem == null) return;

    final epoch = ++_loadEpoch;
    final previousVietsubMode = vietsubMode;
    await _stopAiAndRelease(keepEnabledFlag: false);
    isUserPaused = false;
    itemErrorMessage = null;
    _safeNotify();

    try {
      final payload = await shortsRepository.fetchStream(shortId);
      if (_disposed || epoch != _loadEpoch || currentIndex != idx) return;

      final updated = baseItem.copyWith(
        shortId: payload.shortId.isNotEmpty ? payload.shortId : shortId,
        episodeId: payload.episodeId.isNotEmpty
            ? payload.episodeId
            : baseItem.episodeId,
        titleSlug: payload.titleSlug.isNotEmpty
            ? payload.titleSlug
            : baseItem.titleSlug,
        episodeNumber: payload.episodeNumber,
        episodeTotal: payload.episodeTotal,
        episodeLabel: payload.episodeLabel,
        streamUrl: payload.streamUrl,
        streamType: payload.streamType,
        headers: payload.headers,
        durationSeconds: payload.durationSeconds > 0
            ? payload.durationSeconds
            : baseItem.durationSeconds,
        aspectRatio: payload.aspectRatio,
        isVertical: payload.isVertical,
        nextEpisodeShortId: payload.nextEpisodeShortId,
        clearNextEpisodeShortId: payload.nextEpisodeShortId == null,
      );
      _updateItemAt(idx, updated);
      _activeLoadedIndex = null;
      _standbyEpoch += 1;
      _standbyLoadedIndex = null;
      _standbyShortId = null;
      _safeNotify();

      await _loadAndPlayItem(idx);
      if (previousVietsubMode != vietsubModeOff &&
          updated.supportsAiSubtitles &&
          !_disposed) {
        unawaited(setVietsubMode(previousVietsubMode));
      }
    } catch (_) {
      if (_disposed || epoch != _loadEpoch || currentIndex != idx) return;
      itemErrorMessage = 'Không thể chuyển sang tập tiếp theo.';
      _safeNotify();
    }
  }

  Future<ShortEpisodesResponse?> loadEpisodesForCurrent({
    bool force = false,
  }) async {
    final item = currentItem;
    if (item == null) return null;
    final cacheKey =
        item.titleSlug.isNotEmpty ? item.titleSlug : item.shortId;
    if (!force && episodesCache.containsKey(cacheKey)) {
      episodesError = null;
      _safeNotify();
      return episodesCache[cacheKey];
    }

    isLoadingEpisodes = true;
    episodesError = null;
    _safeNotify();

    try {
      final response = await shortsRepository.fetchEpisodes(item.shortId);
      if (_disposed) return null;
      episodesCache[cacheKey] = response;
      isLoadingEpisodes = false;
      _safeNotify();
      return response;
    } catch (_) {
      if (_disposed) return null;
      isLoadingEpisodes = false;
      episodesError = 'Không thể tải danh sách tập. Vui lòng thử lại.';
      _safeNotify();
      return null;
    }
  }

  Future<void> selectEpisode(ShortEpisodeEntry entry) async {
    final idx = currentIndex;
    final baseItem = currentItem;
    if (_disposed || baseItem == null) return;

    final epoch = ++_loadEpoch;
    await _stopAiAndRelease(keepEnabledFlag: false);
    isUserPaused = false;
    itemErrorMessage = null;

    final cacheKey =
        baseItem.titleSlug.isNotEmpty ? baseItem.titleSlug : baseItem.shortId;
    final cachedList = episodesCache[cacheKey];
    String? nextShortId;
    if (cachedList != null) {
      final pos = cachedList.episodes
          .indexWhere((ep) => ep.shortId == entry.shortId);
      if (pos >= 0 && pos + 1 < cachedList.episodes.length) {
        nextShortId = cachedList.episodes[pos + 1].shortId;
      }
    }

    final total = cachedList?.episodeTotal ?? baseItem.episodeTotal;
    final nextLabel = total > 1
        ? 'Tập ${entry.episodeNumber}/$total'
        : entry.label;
    final directUrl = entry.streamUrl?.trim();

    _updateItemAt(
      idx,
      baseItem.copyWith(
        shortId: entry.shortId,
        episodeId: entry.episodeId,
        episodeNumber: entry.episodeNumber,
        episodeTotal: total,
        episodeLabel: nextLabel,
        streamUrl: (directUrl != null && directUrl.isNotEmpty) ? directUrl : null,
        clearStreamUrl: directUrl == null || directUrl.isEmpty,
        streamType: entry.streamType,
        nextEpisodeShortId: nextShortId,
        clearNextEpisodeShortId: nextShortId == null,
      ),
    );
    _activeLoadedIndex = null;
    _standbyEpoch += 1;
    _standbyLoadedIndex = null;
    _standbyShortId = null;
    _safeNotify();

    if (_disposed || epoch != _loadEpoch) return;
    await _loadAndPlayItem(idx);
  }

  void togglePlayPause() {
    final engine = _playerEngine;
    if (engine == null) return;
    if (playbackSnapshotNotifier.value.isPlaying || !isUserPaused) {
      isUserPaused = true;
      unawaited(engine.pause());
    } else {
      isUserPaused = false;
      unawaited(engine.play());
    }
    _triggerPlayPauseFeedback();
  }

  void _triggerPlayPauseFeedback() {
    _feedbackTimer?.cancel();
    playPauseFeedbackNotifier.value = true;
    _feedbackTimer = Timer(const Duration(milliseconds: 650), () {
      if (_disposed) return;
      playPauseFeedbackNotifier.value = false;
    });
  }

  Future<void> toggleMute() async {
    isMuted = !isMuted;
    isAutoplayMutedFallback = false;
    final engine = _playerEngine;
    if (engine != null) {
      await engine.setVolume(
        isMuted ? 0.0 : (_isDucked ? _aiDubDuckVolume : 1.0),
      );
    }
    if (!isMuted && aiAutoplayBlocked) {
      aiAutoplayBlocked = false;
      unawaited(_aiDubbingEngine?.prime());
    }
    _safeNotify();
  }

  Future<void> unmuteFromFallback() async {
    if (!isMuted && !isAutoplayMutedFallback && !aiAutoplayBlocked) return;
    isMuted = false;
    isAutoplayMutedFallback = false;
    aiAutoplayBlocked = false;
    final engine = _playerEngine;
    if (engine != null) {
      await engine.setVolume(_isDucked ? _aiDubDuckVolume : 1.0);
      if (!isUserPaused && !playbackSnapshotNotifier.value.isPlaying) {
        await engine.play();
      }
    }
    unawaited(_aiDubbingEngine?.prime());
    _safeNotify();
  }

  Future<void> seekToFraction(double fraction) async {
    final dur = playbackSnapshotNotifier.value.duration;
    final engine = _playerEngine;
    if (engine == null || dur <= Duration.zero) return;
    final clamped = fraction.clamp(0.0, 1.0);
    final target = Duration(
      milliseconds: (dur.inMilliseconds * clamped).round(),
    );
    _spokenCueKeys.clear();
    await engine.seekTo(target);
  }

  Future<String?> toggleLike({bool onlyLikeIfNotLiked = false}) async {
    final idx = currentIndex;
    final item = currentItem;
    if (_disposed || item == null) return null;
    if (onlyLikeIfNotLiked && item.likedByMe) return null;

    final nextLiked = !item.likedByMe;
    final nextCount = math.max(0, item.likeCount + (nextLiked ? 1 : -1));
    _updateItemAt(
      idx,
      item.copyWith(likedByMe: nextLiked, likeCount: nextCount),
    );
    _safeNotify();

    try {
      final result = await shortsRepository.toggleLike(item.shortId);
      if (_disposed) return null;
      final latestIdx = items.indexWhere((e) => e.shortId == item.shortId);
      if (latestIdx >= 0) {
        _updateItemAt(
          latestIdx,
          items[latestIdx].copyWith(
            likedByMe: result.liked,
            likeCount: result.likeCount,
          ),
        );
        _safeNotify();
      }
      return null;
    } catch (_) {
      if (_disposed) return null;
      final latestIdx = items.indexWhere((e) => e.shortId == item.shortId);
      if (latestIdx >= 0) {
        _updateItemAt(
          latestIdx,
          items[latestIdx].copyWith(
            likedByMe: item.likedByMe,
            likeCount: item.likeCount,
          ),
        );
        _safeNotify();
      }
      return 'Không thể cập nhật lượt thích lúc này.';
    }
  }

  Future<void> _refreshBookmarkState(String titleId) async {
    if (titleId.isEmpty) return;
    final epoch = ++_bookmarkEpoch;
    try {
      final saved = await catalogRepository.isTitleInLocalWatchlist(titleId);
      if (_disposed || epoch != _bookmarkEpoch) return;
      if (isSavedCurrent != saved) {
        isSavedCurrent = saved;
        _safeNotify();
      }
    } catch (_) {}
  }

  Future<String> toggleBookmark() async {
    final item = currentItem;
    if (_disposed || item == null) return '';

    final previous = isSavedCurrent;
    isSavedCurrent = !previous;
    _safeNotify();

    try {
      if (previous) {
        await catalogRepository.removeFromWatchlist(item.titleId);
        return 'Đã bỏ lưu khỏi thư viện';
      }
      final summary = TitleSummary(
        id: item.titleId,
        slug: item.titleSlug,
        type: item.episodeTotal > 1 ? TitleType.series : TitleType.movie,
        title: item.title,
        originalTitle: item.originalTitle,
        synopsis: item.synopsis,
        posterUrl: item.posterUrl,
        backdropUrl: item.backdropUrl,
        genres: const [],
      );
      await catalogRepository.saveToWatchlist(summary);
      return 'Đã lưu vào thư viện';
    } catch (_) {
      if (!_disposed) {
        isSavedCurrent = previous;
        _safeNotify();
      }
      return 'Không thể cập nhật thư viện lúc này.';
    }
  }

  Future<void> saveCurrentProgressForFullWatch({ShortVideoItem? item}) async {
    final target = item ?? currentItem;
    if (_disposed || target == null) return;
    if (target.titleSlug.isEmpty || target.episodeId.isEmpty) return;

    final snap = playbackSnapshotNotifier.value;
    final posSec = snap.position.inSeconds;
    final durSec = snap.duration.inSeconds > 0
        ? snap.duration.inSeconds
        : target.durationSeconds;
    final completed = durSec > 0 && posSec >= (durSec * 0.95).round();

    unawaited(_playerEngine?.pause());
    try {
      await playbackRepository.saveLocalWatchProgress(
        ContinueWatchingItem(
          episodeId: target.episodeId,
          titleId: target.titleId.isNotEmpty ? target.titleId : target.titleSlug,
          titleSlug: target.titleSlug,
          episodeSlug: target.episodeId,
          title: target.title,
          episodeTitle: target.episodeLabel,
          posterUrl: target.posterUrl,
          backdropUrl: target.backdropUrl,
          positionSeconds: posSec,
          durationSeconds: durSec,
          completed: completed,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
    } catch (_) {}
  }

  String _normalizeVietsubMode(String mode) {
    switch (mode) {
      case vietsubModeSubOnly:
        return vietsubModeSubOnly;
      case vietsubModeSubAndDub:
        return vietsubModeSubAndDub;
      default:
        return vietsubModeOff;
    }
  }

  bool _isVietnameseSubtitleTrack(SubtitleTrack track) {
    final lang = track.languageCode.trim().toLowerCase();
    final label = track.label.trim().toLowerCase();
    final url = track.url.trim().toLowerCase();
    return lang == 'vi' ||
        lang.startsWith('vi-') ||
        lang.startsWith('vi_') ||
        lang == 'vie' ||
        label.contains('việt') ||
        label.contains('vietsub') ||
        url.contains('/subtitles/cached/');
  }

  void _setAiCues(List<AiDubCue> cues) {
    final sorted = List<AiDubCue>.from(cues)
      ..sort((a, b) => a.startSeconds.compareTo(b.startSeconds));
    _aiCues = sorted;
    _normalizedCueTexts = sorted
        .map((cue) => cue.text.replaceAll(RegExp(r'\s+'), ' ').trim())
        .toList(growable: false);
  }

  Future<void> _stopDubAudioOnly() async {
    _aiPlaybackEpoch += 1;
    _isAiDubSpeaking = false;
    _isAiDubPaused = false;
    _activeSpokenCueKey = null;
    aiAutoplayBlocked = false;
    final dubEngine = _aiDubbingEngine;
    if (dubEngine != null) {
      await dubEngine.stop();
      await dubEngine.releaseIdleResources();
    }
    await _setDucked(false);
  }

  Future<void> toggleVietsub() => toggleAiSubtitlesAndDubbing();

  Future<void> toggleAiSubtitlesAndDubbing() async {
    if (_disposed) return;
    if (isAiEnabled) {
      await setVietsubMode(vietsubModeOff);
      return;
    }
    await setVietsubMode(_preferredActiveVietsubMode);
  }

  Future<void> setVietsubMode(String mode) async {
    if (_disposed) return;
    final normalized = _normalizeVietsubMode(mode);
    if (normalized == vietsubModeOff) {
      await _stopAiAndRelease(keepEnabledFlag: false);
      _safeNotify();
      return;
    }

    final item = currentItem;
    if (item == null || !item.supportsAiSubtitles) return;

    _preferredActiveVietsubMode = normalized;

    if (isAiEnabled && aiState != AiDubState.error) {
      if (vietsubMode == normalized) return;
      vietsubMode = normalized;
      if (!isAiDubAudioEnabled) {
        await _stopDubAudioOnly();
      } else {
        unawaited(_ensureAiDubbingEngine().prime());
        _spokenCueKeys.clear();
        _syncAiWithSnapshot(playbackSnapshotNotifier.value);
      }
      _safeNotify();
      return;
    }

    await _startVietsubForItem(item, normalized);
  }

  Future<void> retryAi() async {
    if (_disposed) return;
    final targetMode = vietsubMode != vietsubModeOff
        ? vietsubMode
        : _preferredActiveVietsubMode;
    await _stopAiAndRelease(keepEnabledFlag: false);
    await setVietsubMode(targetMode);
  }

  Future<void> setAiVoice(AiDubVoiceProfile voice) async {
    if (_disposed) return;
    if (aiVoice == voice) return;
    aiVoice = voice;
    _aiDubbingEngine?.cancelPrefetches();
    if (isAiEnabled && isAiDubAudioEnabled && _isAiDubSpeaking) {
      _aiPlaybackEpoch += 1;
      _isAiDubSpeaking = false;
      _isAiDubPaused = false;
      final prevKey = _activeSpokenCueKey;
      _activeSpokenCueKey = null;
      if (prevKey != null) {
        _spokenCueKeys.remove(prevKey);
      }
      await _aiDubbingEngine?.stop();
      await _setDucked(false);
      _syncAiWithSnapshot(playbackSnapshotNotifier.value);
    }
    _safeNotify();
    final repo = settingsRepository;
    if (repo != null && repo.current.aiDubVoice != voice.id) {
      try {
        await repo.update(repo.current.copyWith(aiDubVoice: voice.id));
      } catch (_) {}
    }
  }

  Future<void> _startVietsubForItem(ShortVideoItem item, String mode) async {
    vietsubMode = mode;
    isAiEnabled = true;
    isAiLoading = true;
    aiState = AiDubState.loading;
    aiError = null;
    aiAutoplayBlocked = false;
    _consecutiveAiPollErrors = 0;
    _lastAiRevision = 0;
    _lastAiCueCount = 0;
    _lastAiProcessedSeconds = 0;
    _spokenCueKeys.clear();

    if (isAiDubAudioEnabled) {
      final dubEngine = _ensureAiDubbingEngine();
      unawaited(dubEngine.prime());
    }
    final jobEpoch = ++_aiJobEpoch;
    _safeNotify();

    final subtitleContext = <String, dynamic>{
      'title': item.title,
      if (item.originalTitle != null && item.originalTitle!.isNotEmpty)
        'originalTitle': item.originalTitle,
    };

    try {
      final tracks = await playbackRepository.fetchEpisodeSubtitles(
        item.episodeId,
        titleSlug: item.titleSlug,
        context: subtitleContext,
      );
      if (_disposed || jobEpoch != _aiJobEpoch || !isAiEnabled) return;
      SubtitleTrack? existingViTrack;
      for (final track in tracks) {
        if (track.url.trim().isNotEmpty && _isVietnameseSubtitleTrack(track)) {
          existingViTrack = track;
          break;
        }
      }
      if (existingViTrack != null) {
        final cues = await playbackRepository.fetchAiDubCues(
          vttUrl: existingViTrack.url,
          translateToVi: false,
          context: subtitleContext,
        );
        if (_disposed || jobEpoch != _aiJobEpoch || !isAiEnabled) return;
        if (cues.isNotEmpty) {
          _setAiCues(cues);
          isAiLoading = false;
          aiState = AiDubState.active;
          aiError = null;
          _syncAiWithSnapshot(playbackSnapshotNotifier.value);
          _safeNotify();
          return;
        }
      }
    } catch (_) {
      if (_disposed || jobEpoch != _aiJobEpoch || !isAiEnabled) return;
    }

    try {
      final snapshot = await playbackRepository.startAutoGenerateVietsub(
        episodeId: item.episodeId,
        titleSlug: item.titleSlug,
        startSeconds: playbackSnapshotNotifier.value.position.inSeconds,
        context: subtitleContext,
      );
      if (_disposed || jobEpoch != _aiJobEpoch || !isAiEnabled) return;

      _activeAiJobId = snapshot.jobId;
      _applyAiSnapshot(snapshot);
      if (!snapshot.isTerminal && snapshot.jobId.isNotEmpty) {
        _scheduleAiPoll(snapshot.jobId, jobEpoch);
      }
    } catch (_) {
      if (_disposed || jobEpoch != _aiJobEpoch) return;
      isAiLoading = false;
      aiState = AiDubState.error;
      aiError = isAiDubAudioEnabled
          ? 'Không thể khởi tạo phụ đề và lồng tiếng lúc này.'
          : 'Không thể khởi tạo phụ đề tiếng Việt lúc này.';
      _safeNotify();
    }
  }

  void _applyAiSnapshot(AiSubtitleJobSnapshot snapshot) {
    _lastAiRevision = snapshot.revision;
    _lastAiCueCount = snapshot.cueCount;
    _lastAiProcessedSeconds = snapshot.processedSeconds;

    if (!snapshot.cuesUnchanged && snapshot.cues.isNotEmpty) {
      _setAiCues(snapshot.cues);
    }

    if (snapshot.status == 'error') {
      isAiLoading = false;
      aiState = AiDubState.error;
      aiError = snapshot.error?.isNotEmpty == true
          ? snapshot.error
          : 'Không thể tạo phụ đề tiếng Việt cho video này.';
      _safeNotify();
      return;
    }

    if (_aiCues.isNotEmpty) {
      isAiLoading = false;
      aiState = AiDubState.active;
      aiError = null;
      _syncAiWithSnapshot(playbackSnapshotNotifier.value);
      _safeNotify();
      return;
    }

    if (snapshot.isTerminal) {
      isAiLoading = false;
      aiState = AiDubState.noSubtitles;
      _safeNotify();
    }
  }

  void _scheduleAiPoll(String jobId, int jobEpoch) {
    _aiPollTimer?.cancel();
    final delayMs = _lastAiCueCount <= 0
        ? 1200
        : ((_lastAiProcessedSeconds -
                    playbackSnapshotNotifier.value.position.inMilliseconds /
                        1000.0) >
                60.0
            ? 3500
            : 2200);
    _aiPollTimer = Timer(
      Duration(milliseconds: delayMs),
      () => unawaited(_pollAiJob(jobId, jobEpoch)),
    );
  }

  Future<void> _pollAiJob(String jobId, int jobEpoch) async {
    if (_disposed ||
        !isAiEnabled ||
        _activeAiJobId != jobId ||
        jobEpoch != _aiJobEpoch ||
        _isPollingAi) {
      return;
    }
    _isPollingAi = true;
    try {
      final next = await playbackRepository.fetchAutoGenerateVietsubStatus(
        jobId,
        sinceRevision: _lastAiRevision > 0 ? _lastAiRevision : null,
      );
      if (_disposed ||
          !isAiEnabled ||
          _activeAiJobId != jobId ||
          jobEpoch != _aiJobEpoch) {
        return;
      }
      _consecutiveAiPollErrors = 0;
      _applyAiSnapshot(next);
      if (!next.isTerminal &&
          !_disposed &&
          isAiEnabled &&
          _activeAiJobId == jobId &&
          jobEpoch == _aiJobEpoch) {
        _scheduleAiPoll(jobId, jobEpoch);
      }
    } catch (_) {
      if (_disposed ||
          !isAiEnabled ||
          _activeAiJobId != jobId ||
          jobEpoch != _aiJobEpoch) {
        return;
      }
      _consecutiveAiPollErrors += 1;
      if (_consecutiveAiPollErrors <= _maxPollErrors) {
        _scheduleAiPoll(jobId, jobEpoch);
        return;
      }
      isAiLoading = false;
      aiState = AiDubState.error;
      aiError = 'Kết nối phụ đề bị gián đoạn. Vui lòng thử lại.';
      _safeNotify();
    } finally {
      _isPollingAi = false;
    }
  }

  int _lowerBoundCueIndex(double posSec) {
    var lo = 0;
    var hi = _aiCues.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_aiCues[mid].endSeconds + 0.15 < posSec) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  double? _computeCueMaxDuration(int cueIndex) {
    if (cueIndex < 0 || cueIndex >= _aiCues.length) return null;
    final cue = _aiCues[cueIndex];
    final cueDur = cue.endSeconds - cue.startSeconds;
    if (cueDur <= 0.1) return null;
    var available = cueDur + 0.45;
    if (cueIndex + 1 < _aiCues.length) {
      final gapUntilNext = _aiCues[cueIndex + 1].startSeconds - cue.startSeconds;
      available = gapUntilNext > 0.2
          ? math.min(cueDur + 0.45, gapUntilNext - 0.15)
          : cueDur;
    }
    final clamped = available.clamp(0.45, 30.0);
    return ((clamped * 20).round() / 20.0).toDouble();
  }

  String _cueKey(AiDubCue cue) =>
      '${cue.index}_${(cue.startSeconds * 100).round()}';

  void _syncAiWithSnapshot(PlayerSnapshot snapshot) {
    if (!isAiEnabled || _aiCues.isEmpty) {
      if (activeSubtitleNotifier.value != null) {
        activeSubtitleNotifier.value = null;
      }
      return;
    }

    final posSec = snapshot.position.inMilliseconds / 1000.0;
    final startIdx = _lowerBoundCueIndex(posSec);

    AiDubCue? visibleCue;
    var visibleIdx = -1;
    for (var i = startIdx; i < _aiCues.length; i += 1) {
      final cue = _aiCues[i];
      if (cue.startSeconds > posSec + 0.08) break;
      if (posSec <= cue.endSeconds + 0.15 && _normalizedCueTexts[i].isNotEmpty) {
        visibleCue = cue;
        visibleIdx = i;
        break;
      }
    }

    final nextText = visibleCue?.text.trim();
    if (activeSubtitleNotifier.value != (nextText?.isNotEmpty == true ? nextText : null)) {
      activeSubtitleNotifier.value =
          nextText?.isNotEmpty == true ? nextText : null;
    }

    if (!isAiDubAudioEnabled) {
      if (_isDucked) {
        unawaited(_setDucked(false));
      }
      return;
    }

    if (!snapshot.isPlaying || !isTabActive || isMuted) {
      return;
    }

    if (_isAiDubSpeaking) {
      return;
    }

    if (visibleCue == null || visibleIdx < 0) {
      if (_isDucked) {
        unawaited(_setDucked(false));
      }
      return;
    }

    final key = _cueKey(visibleCue);
    if (_spokenCueKeys.contains(key)) {
      if (_isDucked) {
        unawaited(_setDucked(false));
      }
      return;
    }

    final dubEngine = _ensureAiDubbingEngine();
    final epoch = _aiPlaybackEpoch;
    _spokenCueKeys.add(key);
    _activeSpokenCueKey = key;
    _isAiDubSpeaking = true;
    _isAiDubPaused = false;
    var droppedDueToPause = false;

    for (var offset = 1; offset <= 2; offset += 1) {
      final nextIdx = visibleIdx + offset;
      if (nextIdx >= _aiCues.length) break;
      final upcoming = _aiCues[nextIdx];
      if (_normalizedCueTexts[nextIdx].isEmpty) continue;
      dubEngine.prefetchUrl(
        playbackRepository.buildAiDubTtsUrl(
          upcoming.text,
          voice: aiVoice.id,
          rate: aiVoice.speedBias,
          maxDuration: _computeCueMaxDuration(nextIdx),
        ),
      );
    }

    unawaited(
      dubEngine.playUrl(
        playbackRepository.buildAiDubTtsUrl(
          visibleCue.text,
          voice: aiVoice.id,
          rate: aiVoice.speedBias,
          maxDuration: _computeCueMaxDuration(visibleIdx),
        ),
        rate: aiVoice.speedBias,
        preservePitch: aiVoice.preservePitch,
        volume: 1.0,
        shouldStartPlayback: () {
          if (_disposed ||
              epoch != _aiPlaybackEpoch ||
              _activeSpokenCueKey != key ||
              !isAiEnabled ||
              !isAiDubAudioEnabled ||
              !isTabActive ||
              isMuted) {
            return false;
          }
          if (!playbackSnapshotNotifier.value.isPlaying) {
            droppedDueToPause = true;
            return false;
          }
          return true;
        },
        onPlaybackStarted: () {
          if (_disposed ||
              epoch != _aiPlaybackEpoch ||
              _activeSpokenCueKey != key ||
              isMuted) {
            return;
          }
          unawaited(_setDucked(true));
        },
        onCompleted: () {
          if (_disposed ||
              epoch != _aiPlaybackEpoch ||
              _activeSpokenCueKey != key) {
            return;
          }
          if (droppedDueToPause) {
            _spokenCueKeys.remove(key);
          }
          _isAiDubSpeaking = false;
          _activeSpokenCueKey = null;
          _isAiDubPaused = false;
          if (isAiEnabled && isTabActive) {
            _syncAiWithSnapshot(playbackSnapshotNotifier.value);
          }
          if (!_isAiDubSpeaking) {
            unawaited(_setDucked(false));
          }
        },
        onAutoplayBlocked: () {
          if (_disposed ||
              epoch != _aiPlaybackEpoch ||
              _activeSpokenCueKey != key) {
            return;
          }
          _isAiDubSpeaking = false;
          _activeSpokenCueKey = null;
          _spokenCueKeys.remove(key);
          aiAutoplayBlocked = true;
          unawaited(_setDucked(false));
          _safeNotify();
        },
        onError: () {
          if (_disposed ||
              epoch != _aiPlaybackEpoch ||
              _activeSpokenCueKey != key) {
            return;
          }
          unawaited(_setDucked(false));
        },
      ),
    );
  }

  Future<void> _setDucked(bool duck) async {
    if (_isDucked == duck) return;
    _isDucked = duck;
    final engine = _playerEngine;
    if (engine == null || isMuted) return;
    await engine.setVolume(duck ? _aiDubDuckVolume : 1.0);
  }

  Future<void> _stopAiAndRelease({required bool keepEnabledFlag}) async {
    _aiPollTimer?.cancel();
    _aiPollTimer = null;
    _aiJobEpoch += 1;
    _aiPlaybackEpoch += 1;

    final jobId = _activeAiJobId;
    _activeAiJobId = null;
    if (jobId != null && jobId.isNotEmpty) {
      unawaited(
        playbackRepository.cancelAutoGenerateVietsub(jobId).catchError((_) {}),
      );
    }

    _isAiDubSpeaking = false;
    _isAiDubPaused = false;
    _activeSpokenCueKey = null;
    _consecutiveAiPollErrors = 0;
    _lastAiRevision = 0;
    _lastAiCueCount = 0;
    _lastAiProcessedSeconds = 0;
    _aiCues = const [];
    _normalizedCueTexts = const [];
    _spokenCueKeys.clear();
    activeSubtitleNotifier.value = null;
    isAiLoading = false;
    aiAutoplayBlocked = false;
    if (!keepEnabledFlag) {
      isAiEnabled = false;
      vietsubMode = vietsubModeOff;
      aiState = AiDubState.idle;
      aiError = null;
    }

    final dubEngine = _aiDubbingEngine;
    if (dubEngine != null) {
      await dubEngine.stop();
      await dubEngine.releaseIdleResources();
    }
    await _setDucked(false);
  }

  @override
  void dispose() {
    _disposed = true;
    activityBus?.removeListener(_handleActivityBusChanged);
    settingsRepository?.removeListener(_handleSettingsChanged);
    profileRepository?.removeListener(_handleProfileChanged);
    _pageDebounceTimer?.cancel();
    _feedbackTimer?.cancel();
    _autoplayWatchdogTimer?.cancel();
    _aiPollTimer?.cancel();

    final jobId = _activeAiJobId;
    _activeAiJobId = null;
    if (jobId != null && jobId.isNotEmpty) {
      unawaited(
        playbackRepository.cancelAutoGenerateVietsub(jobId).catchError((_) {}),
      );
    }

    unawaited(_snapshotSub?.cancel());
    _snapshotSub = null;
    _disposeStandbyEngine();
    final engine = _playerEngine;
    _playerEngine = null;
    if (engine != null) {
      unawaited(engine.dispose());
    }
    final dubEngine = _aiDubbingEngine;
    _aiDubbingEngine = null;
    if (dubEngine != null) {
      unawaited(dubEngine.dispose());
    }

    playbackSnapshotNotifier.dispose();
    activeSubtitleNotifier.dispose();
    playPauseFeedbackNotifier.dispose();
    isSpeedBoostActiveNotifier.dispose();
    super.dispose();
  }
}

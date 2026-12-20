import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/playback_repository.dart';
import '../../../data/repositories/review_repository.dart';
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
    this.activityBus,
    AiDubbingEngine Function()? aiDubbingEngineFactory,
    this.pageLoadDebounce = const Duration(milliseconds: 120),
    this.isWebOverride,
  }) : _aiDubbingEngineFactory = aiDubbingEngineFactory ?? createAiDubbingEngine {
    activityBus?.addListener(_handleActivityBusChanged);
  }

  static const int _pageLimit = 12;
  static const double _aiDubDuckVolume = 0.2;
  static const int _maxPollErrors = 5;

  final ShortsRepository shortsRepository;
  final CatalogRepository catalogRepository;
  final PlaybackRepository playbackRepository;
  final ReviewRepository reviewRepository;
  final AuthSessionPort authSession;
  final AppPlayerEngine Function() playerEngineFactory;
  final UserActivityBus? activityBus;
  final AiDubbingEngine Function() _aiDubbingEngineFactory;
  final Duration pageLoadDebounce;
  final bool? isWebOverride;

  final ValueNotifier<PlayerSnapshot> playbackSnapshotNotifier =
      ValueNotifier<PlayerSnapshot>(const PlayerSnapshot());
  final ValueNotifier<String?> activeSubtitleNotifier =
      ValueNotifier<String?>(null);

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
  bool showPlayPauseFeedback = false;
  bool isSavedCurrent = false;
  bool isTabActive = false;
  final Map<String, ShortEpisodesResponse> episodesCache =
      <String, ShortEpisodesResponse>{};
  bool isLoadingEpisodes = false;
  String? episodesError;

  bool isAiEnabled = false;
  bool isAiLoading = false;
  AiDubState aiState = AiDubState.idle;
  String? aiError;
  bool aiAutoplayBlocked = false;
  AiDubVoiceProfile aiVoice = AiDubVoiceProfile.female;

  AppPlayerEngine? _playerEngine;
  StreamSubscription<PlayerSnapshot>? _snapshotSub;
  AiDubbingEngine? _aiDubbingEngine;
  Timer? _pageDebounceTimer;
  Timer? _feedbackTimer;
  Timer? _autoplayWatchdogTimer;
  Timer? _aiPollTimer;

  int _page = 1;
  int? _activeLoadedIndex;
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

  bool get _isWeb => isWebOverride ?? kIsWeb;
  AppPlayerEngine? get playerEngine => _playerEngine;
  int? get activeLoadedIndex => _activeLoadedIndex;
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
      unawaited(_playerEngine?.pause());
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
    await _stopAiAndRelease(keepEnabledFlag: false);
    await _playerEngine?.pause();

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

    try {
      final response = await shortsRepository.fetchFeed(
        tab: targetTab,
        page: 1,
        limit: _pageLimit,
        refresh: refresh,
      );
      if (_disposed || epoch != _feedEpoch || targetTab != activeTab) return;

      items = List<ShortVideoItem>.from(response.items);
      _page = response.page;
      hasMore = response.hasMore;
      currentIndex = 0;
      _activeLoadedIndex = null;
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
        shortsRepository.prefetchStream(items[currentIndex + 1].shortId);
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
    isUserPaused = false;
    showPlayPauseFeedback = false;
    itemErrorMessage = null;
    _lastPositionSeconds = 0.0;
    _autoplayWatchdogTimer?.cancel();
    _autoplayWatchdogTimer = null;
    unawaited(_playerEngine?.pause());
    unawaited(_stopAiAndRelease(keepEnabledFlag: false));
    unawaited(_refreshBookmarkState(items[index].titleId));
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

    final engine = _ensurePlayerEngine();
    _activeLoadedIndex = index;
    _lastPositionSeconds = 0.0;
    _safeNotify();

    try {
      await engine.initialize();
      if (_disposed || epoch != _loadEpoch || currentIndex != index) return;
      await engine.setVolume(isMuted ? 0.0 : 1.0);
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

    if (index + 1 < items.length) {
      shortsRepository.prefetchStream(items[index + 1].shortId);
    }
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
    final wasAiEnabled = isAiEnabled;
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
      _safeNotify();

      await _loadAndPlayItem(idx);
      if (wasAiEnabled && updated.supportsAiSubtitles && !_disposed) {
        unawaited(toggleAiSubtitlesAndDubbing());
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
    _safeNotify();
  }

  void _triggerPlayPauseFeedback() {
    _feedbackTimer?.cancel();
    showPlayPauseFeedback = true;
    _feedbackTimer = Timer(const Duration(milliseconds: 650), () {
      if (_disposed) return;
      showPlayPauseFeedback = false;
      _safeNotify();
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

  Future<void> toggleAiSubtitlesAndDubbing() async {
    if (_disposed) return;
    if (isAiEnabled) {
      await _stopAiAndRelease(keepEnabledFlag: false);
      _safeNotify();
      return;
    }

    final item = currentItem;
    if (item == null || !item.supportsAiSubtitles) return;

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

    final dubEngine = _ensureAiDubbingEngine();
    unawaited(dubEngine.prime());
    final jobEpoch = ++_aiJobEpoch;
    _safeNotify();

    try {
      final snapshot = await playbackRepository.startAutoGenerateVietsub(
        episodeId: item.episodeId,
        titleSlug: item.titleSlug,
        startSeconds: playbackSnapshotNotifier.value.position.inSeconds,
        context: {
          'title': item.title,
          if (item.originalTitle != null && item.originalTitle!.isNotEmpty)
            'originalTitle': item.originalTitle,
        },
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
      aiError = 'Không thể khởi tạo phụ đề và lồng tiếng lúc này.';
      _safeNotify();
    }
  }

  void _applyAiSnapshot(AiSubtitleJobSnapshot snapshot) {
    _lastAiRevision = snapshot.revision;
    _lastAiCueCount = snapshot.cueCount;
    _lastAiProcessedSeconds = snapshot.processedSeconds;

    if (!snapshot.cuesUnchanged && snapshot.cues.isNotEmpty) {
      final sorted = List<AiDubCue>.from(snapshot.cues)
        ..sort((a, b) => a.startSeconds.compareTo(b.startSeconds));
      _aiCues = sorted;
      _normalizedCueTexts = sorted
          .map((cue) => cue.text.replaceAll(RegExp(r'\s+'), ' ').trim())
          .toList(growable: false);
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
    super.dispose();
  }
}

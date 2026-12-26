import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/platform/platform_info.dart';
import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/playback_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/review_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/repositories/shorts_repository.dart';
import '../../../data/services/local_offline_store.dart';
import '../../../domain/models/playback_models.dart';
import '../../../domain/models/short_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../../player/app_player_engine.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/fade_in_network_image.dart';
import '../../core/proxied_image_url.dart';
import '../../core/skeleton_box.dart';
import '../../core/tv_focus_utils.dart';
import 'shorts_action_rail.dart';
import 'shorts_sheets.dart';
import 'shorts_view_model.dart';

class ShortsScreen extends StatefulWidget {
  const ShortsScreen({
    super.key,
    required this.shortsRepository,
    required this.catalogRepository,
    required this.playbackRepository,
    required this.reviewRepository,
    required this.authSession,
    required this.playerEngineFactory,
    this.settingsRepository,
    this.profileRepository,
    this.isTabActiveListenable,
    this.activityBus,
    this.localDb,
    this.commercialRepository,
    this.viewModelOverride,
  });

  final ShortsRepository shortsRepository;
  final CatalogRepository catalogRepository;
  final PlaybackRepository playbackRepository;
  final ReviewRepository reviewRepository;
  final AuthSessionPort authSession;
  final AppPlayerEngine Function() playerEngineFactory;
  final SettingsRepository? settingsRepository;
  final ProfileRepository? profileRepository;
  final ValueListenable<bool>? isTabActiveListenable;
  final UserActivityBus? activityBus;
  final LocalOfflineStore? localDb;
  final CommercialRepository? commercialRepository;
  final ShortsViewModel? viewModelOverride;

  @override
  State<ShortsScreen> createState() => _ShortsScreenState();
}

class _ShortsScreenState extends State<ShortsScreen>
    with WidgetsBindingObserver {
  static const int _maxPrecachedPosters = 60;

  late final ShortsViewModel _viewModel;
  late final bool _ownsViewModel;
  late final PageController _pageController;
  final FocusNode _stageFocusNode = FocusNode(debugLabel: 'shorts-stage');
  final FocusNode _railFirstFocusNode = FocusNode(debugLabel: 'shorts-rail-0');
  final FocusScopeNode _railScopeNode = FocusScopeNode(debugLabel: 'shorts-rail');
  final LinkedHashSet<String> _precachedPosters = LinkedHashSet<String>();
  int _lastPrecacheIndex = -1;
  int _lastPrecacheItemCount = -1;

  final ValueNotifier<List<_HeartBurst>> _heartsNotifier =
      ValueNotifier<List<_HeartBurst>>(const []);
  final ValueNotifier<int?> _seekFeedbackDeltaNotifier =
      ValueNotifier<int?>(null);
  Timer? _seekFeedbackTimer;
  late final Listenable _subtitleDisplayListenable;
  final math.Random _heartRandom = math.Random();
  int _nextHeartId = 0;
  bool _synopsisExpanded = false;
  int _lastExpandedItemIndex = -1;
  double _wheelDeltaAccum = 0.0;
  DateTime? _lastWheelEventAt;
  DateTime? _lastWheelPageChangeAt;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;
  bool _sheetOpen = false;
  bool _isCleanMode = false;
  bool _isLocalRouteCurrent = true;
  bool _isTopLevelOverlayActive = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pageController = PageController();
    if (widget.viewModelOverride != null) {
      _viewModel = widget.viewModelOverride!;
      _ownsViewModel = false;
    } else {
      _viewModel = ShortsViewModel(
        shortsRepository: widget.shortsRepository,
        catalogRepository: widget.catalogRepository,
        playbackRepository: widget.playbackRepository,
        reviewRepository: widget.reviewRepository,
        authSession: widget.authSession,
        playerEngineFactory: widget.playerEngineFactory,
        settingsRepository: widget.settingsRepository,
        profileRepository: widget.profileRepository,
        activityBus: widget.activityBus,
        localDb: widget.localDb,
        commercialRepository: widget.commercialRepository,
      );
      _ownsViewModel = true;
    }
    _viewModel.onAutoAdvanceToNextShort ??= _handleAutoAdvanceToNextShort;
    _subtitleDisplayListenable = Listenable.merge([
      _viewModel.activeSubtitleNotifier,
      _viewModel.activeSpeakerLabelNotifier,
    ]);
    widget.isTabActiveListenable?.addListener(_syncActivation);
    FocusManager.instance.addListener(_handleFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _syncActivation();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isLocalRouteCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    _syncTopLevelOverlayState();
  }

  void _handleFocusChanged() {
    if (!mounted) return;
    _syncTopLevelOverlayState();
  }

  bool _computeIsTopLevelOverlayActive() {
    if (!mounted || _sheetOpen) return false;
    if (!_isLocalRouteCurrent) return true;
    final localNavigator = Navigator.maybeOf(context);
    final rootNavigator = Navigator.maybeOf(context, rootNavigator: true);
    if (localNavigator != null &&
        rootNavigator != null &&
        !identical(localNavigator, rootNavigator) &&
        rootNavigator.canPop()) {
      return true;
    }
    return false;
  }

  void _syncTopLevelOverlayState() {
    if (!mounted) return;
    final nextObscured = _computeIsTopLevelOverlayActive();
    if (_isTopLevelOverlayActive == nextObscured) return;
    _isTopLevelOverlayActive = nextObscured;
    unawaited(_viewModel.setRouteObscured(nextObscured));
    if (!nextObscured &&
        _lifecycleState == AppLifecycleState.resumed &&
        (widget.isTabActiveListenable?.value ?? true)) {
      _requestStageFocusPostFrame();
    }
  }

  @override
  void didUpdateWidget(covariant ShortsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isTabActiveListenable != widget.isTabActiveListenable) {
      oldWidget.isTabActiveListenable?.removeListener(_syncActivation);
      widget.isTabActiveListenable?.addListener(_syncActivation);
      _syncActivation();
    }
  }

  void _requestStageFocusPostFrame() {
    if (_sheetOpen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _sheetOpen) return;
      final primary = FocusManager.instance.primaryFocus;
      if (primary == null ||
          primary == FocusManager.instance.rootScope ||
          (!_stageFocusNode.hasFocus && !_railScopeNode.hasFocus)) {
        _stageFocusNode.requestFocus();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_lifecycleState == state) return;
    _lifecycleState = state;
    final tabActive = widget.isTabActiveListenable?.value ?? true;
    if (!tabActive) return;

    switch (state) {
      case AppLifecycleState.inactive:
        unawaited(_viewModel.pauseForInactiveLifecycle());
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        unawaited(_viewModel.handleAppBackgrounded());
      case AppLifecycleState.resumed:
        unawaited(_viewModel.handleAppResumed());
        _requestStageFocusPostFrame();
    }
  }

  void _syncActivation() {
    final tabActive = widget.isTabActiveListenable?.value ?? true;
    if (!tabActive) {
      unawaited(_viewModel.setTabActive(false));
      return;
    }

    switch (_lifecycleState) {
      case AppLifecycleState.resumed:
        unawaited(_viewModel.setTabActive(true));
        _requestStageFocusPostFrame();
      case AppLifecycleState.inactive:
        unawaited(_viewModel.pauseForInactiveLifecycle());
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        unawaited(_viewModel.handleAppBackgrounded());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.isTabActiveListenable?.removeListener(_syncActivation);
    FocusManager.instance.removeListener(_handleFocusChanged);
    if (_viewModel.onAutoAdvanceToNextShort == _handleAutoAdvanceToNextShort) {
      _viewModel.onAutoAdvanceToNextShort = null;
    }
    _seekFeedbackTimer?.cancel();
    _seekFeedbackDeltaNotifier.dispose();
    _pageController.dispose();
    _stageFocusNode.dispose();
    _railFirstFocusNode.dispose();
    _railScopeNode.dispose();
    _heartsNotifier.dispose();
    if (_ownsViewModel) {
      _viewModel.dispose();
    }
    super.dispose();
  }

  void _goToPage(int targetIndex, {Duration duration = const Duration(milliseconds: 260)}) {
    if (!_pageController.hasClients) return;
    if (targetIndex < 0 || targetIndex >= _viewModel.items.length) return;
    unawaited(
      _pageController.animateToPage(
        targetIndex,
        duration: duration,
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _handleAutoAdvanceToNextShort() {
    if (!mounted) return;
    _goToPage(
      _viewModel.currentIndex + 1,
      duration: const Duration(milliseconds: 280),
    );
  }

  bool _isTypingInTextInput() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    if (focusContext.widget is EditableText) return true;
    return focusContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _hasBlockingKeyModifier() {
    final keyboard = HardwareKeyboard.instance;
    return keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed;
  }

  KeyEventResult _handleCommonShortcutKey(LogicalKeyboardKey key) {
    if (_sheetOpen || _isTypingInTextInput() || _hasBlockingKeyModifier()) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyM) {
      unawaited(_viewModel.toggleMute());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyH) {
      _toggleCleanMode();
      return KeyEventResult.handled;
    }
    final item = _viewModel.currentItem;
    if (item == null) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.keyL) {
      unawaited(_handleToggleLike());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyC) {
      unawaited(_handleOpenComments(item));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyB || key == LogicalKeyboardKey.keyS) {
      unawaited(_handleToggleBookmark());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyV) {
      if (item.supportsAiSubtitles) {
        unawaited(_viewModel.toggleVietsub());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyE) {
      if (item.hasMultipleEpisodes) {
        unawaited(_handleOpenEpisodes(item));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || _sheetOpen) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    final now = DateTime.now();
    if (_lastWheelEventAt != null &&
        now.difference(_lastWheelEventAt!) >
            const Duration(milliseconds: 160)) {
      _wheelDeltaAccum = 0.0;
    }
    _lastWheelEventAt = now;
    if (_lastWheelPageChangeAt != null &&
        now.difference(_lastWheelPageChangeAt!) <
            const Duration(milliseconds: 420)) {
      _wheelDeltaAccum = 0.0;
      return;
    }
    _wheelDeltaAccum += dy;
    if (_wheelDeltaAccum.abs() < 36.0) return;
    final direction = _wheelDeltaAccum > 0 ? 1 : -1;
    _wheelDeltaAccum = 0.0;
    _lastWheelPageChangeAt = now;
    _goToPage(_viewModel.currentIndex + direction);
  }

  void _handleSeekRelative(int deltaSeconds) {
    if (_viewModel.currentItem == null) return;
    unawaited(_viewModel.seekRelative(Duration(seconds: deltaSeconds)));
    final previous = _seekFeedbackDeltaNotifier.value;
    final accumulated = (previous != null &&
            ((previous > 0 && deltaSeconds > 0) ||
                (previous < 0 && deltaSeconds < 0)))
        ? previous + deltaSeconds
        : deltaSeconds;
    _seekFeedbackDeltaNotifier.value = accumulated;
    _seekFeedbackTimer?.cancel();
    _seekFeedbackTimer = Timer(const Duration(milliseconds: 700), () {
      if (!mounted) return;
      _seekFeedbackDeltaNotifier.value = null;
    });
  }

  KeyEventResult _handleStageKeyEvent(FocusNode node, KeyEvent event) {
    if (_sheetOpen || _isTypingInTextInput()) {
      return KeyEventResult.ignored;
    }
    final isDown = event is KeyDownEvent;
    final isRepeat = event is KeyRepeatEvent;
    if (!isDown && !isRepeat) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_viewModel.currentItem != null) {
        _handleSeekRelative(-5);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (_viewModel.currentItem != null) {
        _handleSeekRelative(5);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (!isDown) {
      return KeyEventResult.ignored;
    }

    if ((key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) &&
        _isCleanMode) {
      _toggleCleanMode();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.channelDown ||
        key == LogicalKeyboardKey.pageDown) {
      if (_viewModel.currentIndex + 1 < _viewModel.items.length) {
        _goToPage(_viewModel.currentIndex + 1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.channelUp ||
        key == LogicalKeyboardKey.pageUp) {
      if (_viewModel.currentIndex > 0) {
        _goToPage(_viewModel.currentIndex - 1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.mediaPlayPause) {
      _viewModel.togglePlayPause();
      return KeyEventResult.handled;
    }
    return _handleCommonShortcutKey(key);
  }

  KeyEventResult _handleRailKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || _sheetOpen || _isTypingInTextInput()) {
      return KeyEventResult.ignored;
    }
    if ((event.logicalKey == LogicalKeyboardKey.escape ||
            event.logicalKey == LogicalKeyboardKey.goBack) &&
        _isCleanMode) {
      _toggleCleanMode();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _stageFocusNode.requestFocus();
      return KeyEventResult.handled;
    }
    return _handleCommonShortcutKey(event.logicalKey);
  }

  void _showToast(String message) {
    if (!mounted || message.isEmpty) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _handleSwitchTab(String tab) async {
    if (_viewModel.activeTab == tab && _viewModel.items.isNotEmpty) return;
    _synopsisExpanded = false;
    if (_heartsNotifier.value.isNotEmpty) {
      _heartsNotifier.value = const [];
    }
    await _viewModel.switchTab(tab);
    if (_pageController.hasClients) {
      _pageController.jumpToPage(0);
    }
  }

  Future<void> _handleToggleLike({bool onlyLike = false}) async {
    final err = await _viewModel.toggleLike(onlyLikeIfNotLiked: onlyLike);
    if (err != null) {
      _showToast(err);
    }
  }

  Future<void> _handleToggleBookmark() async {
    final msg = await _viewModel.toggleBookmark();
    _showToast(msg);
  }

  Future<void> _handleShare(ShortVideoItem item) async {
    final route = item.titleSlug.isNotEmpty
        ? buildTitleRoute(item.titleSlug)
        : '/shorts';
    final origin = PlatformInfo.webOrigin?.trim();
    final base = (origin != null && origin.isNotEmpty)
        ? origin.replaceFirst(RegExp(r'/+$'), '')
        : widget.authSession.apiBaseUrl.replaceFirst(RegExp(r'/+$'), '');
    final shareUrl = base.isNotEmpty ? '$base$route' : route;
    await Clipboard.setData(ClipboardData(text: shareUrl));
    _showToast('Đã sao chép liên kết');
  }

  void _toggleCleanMode() {
    setState(() => _isCleanMode = !_isCleanMode);
    if (mounted && !_sheetOpen && (widget.isTabActiveListenable?.value ?? true)) {
      _stageFocusNode.requestFocus();
    }
  }

  Future<void> _handleToggleAutoAdvance() async {
    await _viewModel.toggleAutoAdvance();
    _showToast(
      _viewModel.autoAdvanceEnabled
          ? 'Đã bật tự chuyển video tiếp theo'
          : 'Đã tắt tự chuyển video tiếp theo',
    );
  }

  Future<void> _handleOpenAiOptions() async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      await showShortsAiOptionsSheet(
        context: context,
        viewModel: _viewModel,
      );
    } finally {
      _sheetOpen = false;
      _syncTopLevelOverlayState();
      if (mounted &&
          !_isTopLevelOverlayActive &&
          (widget.isTabActiveListenable?.value ?? true)) {
        _stageFocusNode.requestFocus();
      }
    }
  }

  Future<void> _handleOpenSpeedSheet() async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      await showShortsSpeedSheet(
        context: context,
        viewModel: _viewModel,
      );
    } finally {
      _sheetOpen = false;
      _syncTopLevelOverlayState();
      if (mounted &&
          !_isTopLevelOverlayActive &&
          (widget.isTabActiveListenable?.value ?? true)) {
        _stageFocusNode.requestFocus();
      }
    }
  }

  Future<void> _handleOpenFullWatch(ShortVideoItem item) async {
    if (item.titleSlug.isEmpty || item.episodeId.isEmpty) return;
    await _viewModel.saveCurrentProgressForFullWatch(item: item);
    if (!mounted) return;
    navigateAppRoute(
      context,
      buildWatchRoute(item.titleSlug, episodeId: item.episodeId),
    );
  }

  Future<void> _handleOpenEpisodes(ShortVideoItem item) async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      await showShortsEpisodesSheet(
        context: context,
        viewModel: _viewModel,
        item: item,
        onOpenDetail: () =>
            navigateAppRoute(context, buildTitleRoute(item.titleSlug)),
      );
    } finally {
      _sheetOpen = false;
      _syncTopLevelOverlayState();
      if (mounted &&
          !_isTopLevelOverlayActive &&
          (widget.isTabActiveListenable?.value ?? true)) {
        _stageFocusNode.requestFocus();
      }
    }
  }

  Future<void> _handleOpenComments(ShortVideoItem item) async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      await showShortsCommentsSheet(
        context: context,
        viewModel: _viewModel,
        item: item,
      );
    } finally {
      _sheetOpen = false;
      _syncTopLevelOverlayState();
      if (mounted &&
          !_isTopLevelOverlayActive &&
          (widget.isTabActiveListenable?.value ?? true)) {
        _stageFocusNode.requestFocus();
      }
    }
  }

  Future<void> _handleOpenWatchHistory() async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    ShortWatchHistoryEntry? selectedEntry;
    try {
      await showShortsWatchHistorySheet(
        context: context,
        viewModel: _viewModel,
        onSelectEntry: (entry) => selectedEntry = entry,
      );
    } finally {
      _sheetOpen = false;
      _syncTopLevelOverlayState();
      if (mounted &&
          !_isTopLevelOverlayActive &&
          (widget.isTabActiveListenable?.value ?? true)) {
        _stageFocusNode.requestFocus();
      }
    }
    final target = selectedEntry;
    if (target != null && mounted) {
      await _handleSelectHistoryEntry(target);
    }
  }

  Future<void> _handleSelectHistoryEntry(ShortWatchHistoryEntry entry) async {
    final targetIndex = await _viewModel.openHistoryEntry(entry);
    if (!mounted) return;
    if (targetIndex == null) {
      _showToast('Không thể mở lại video này lúc này.');
      return;
    }
    if (targetIndex == _viewModel.currentIndex) {
      if (_viewModel.activeLoadedIndex != targetIndex) {
        await _viewModel.retryCurrentItem();
      }
      return;
    }
    if (_pageController.hasClients) {
      final currentPage =
          _pageController.page?.round() ?? _viewModel.currentIndex;
      if (currentPage == targetIndex) {
        _viewModel.onPageChanged(targetIndex);
      } else if ((targetIndex - currentPage).abs() > 1) {
        _pageController.jumpToPage(targetIndex);
      } else {
        _goToPage(targetIndex);
      }
    } else {
      _viewModel.onPageChanged(targetIndex);
    }
  }

  void _handleDoubleTap(TapDownDetails details) {
    final burst = _HeartBurst(
      id: ++_nextHeartId,
      position: details.localPosition,
      tilt: (_heartRandom.nextDouble() * 0.52) - 0.26,
      driftX: (_heartRandom.nextDouble() * 34.0) - 17.0,
    );
    final current = _heartsNotifier.value;
    final trimmed = current.length >= 8
        ? current.sublist(current.length - 7)
        : current;
    _heartsNotifier.value = [...trimmed, burst];
    unawaited(_handleToggleLike(onlyLike: true));
  }

  void _removeHeartBurst(int id) {
    if (!mounted) return;
    final current = _heartsNotifier.value;
    if (current.isEmpty) return;
    _heartsNotifier.value =
        current.where((item) => item.id != id).toList(growable: false);
  }

  String _resolvePosterUrl(String rawUrl, {int? maxWidth}) {
    return resolveDisplayImageUrl(
          rawUrl,
          apiBaseUrl: widget.authSession.apiBaseUrl,
          maxWidth: maxWidth,
        ) ??
        '';
  }

  void _scheduleNeighborPosterPrecache(ShortsViewModel vm) {
    if (vm.items.isEmpty) return;
    if (_lastPrecacheIndex == vm.currentIndex &&
        _lastPrecacheItemCount == vm.items.length) {
      return;
    }
    _lastPrecacheIndex = vm.currentIndex;
    _lastPrecacheItemCount = vm.items.length;

    final urls = <String>[];
    for (var offset = 1; offset <= 2; offset += 1) {
      final nextIdx = vm.currentIndex + offset;
      if (nextIdx >= vm.items.length) break;
      final rawUrl = vm.items[nextIdx].displayPosterUrl;
      if (rawUrl.isEmpty) continue;
      final resolved = _resolvePosterUrl(rawUrl, maxWidth: 720);
      if (resolved.isEmpty || _precachedPosters.contains(resolved)) continue;
      urls.add(resolved);
    }
    if (urls.isEmpty) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final url in urls) {
        if (!_precachedPosters.add(url)) continue;
        while (_precachedPosters.length > _maxPrecachedPosters) {
          _precachedPosters.remove(_precachedPosters.first);
        }
        unawaited(
          precacheImage(
            ResizeImage.resizeIfNeeded(
              kIsWeb ? null : 720,
              null,
              NetworkImage(url),
            ),
            context,
            onError: (_, _) {},
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    return PopScope(
      canPop: !_isCleanMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _isCleanMode) {
          _toggleCleanMode();
        }
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              _isCleanMode &&
              !_sheetOpen &&
              !_isTypingInTextInput() &&
              (event.logicalKey == LogicalKeyboardKey.escape ||
                  event.logicalKey == LogicalKeyboardKey.goBack)) {
            _toggleCleanMode();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: ColoredBox(
          color: colors.background,
        child: ListenableBuilder(
          listenable: _viewModel,
          builder: (context, _) {
            final vm = _viewModel;
            if (_lastExpandedItemIndex != vm.currentIndex) {
              _lastExpandedItemIndex = vm.currentIndex;
              _synopsisExpanded = false;
            }
            _scheduleNeighborPosterPrecache(vm);

            return LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth >= 720;
                return Listener(
                  onPointerSignal: _handlePointerSignal,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (isWide && (vm.currentItem?.displayPosterUrl.isNotEmpty ?? false))
                        Positioned.fill(
                          child: RepaintBoundary(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                AnimatedSwitcher(
                                  duration: AppMotion.duration(
                                    context,
                                    const Duration(milliseconds: 280),
                                  ),
                                  switchInCurve: AppMotion.easeOut,
                                  switchOutCurve: Curves.easeOut,
                                  layoutBuilder:
                                      (currentChild, previousChildren) => Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      ...previousChildren,
                                      ?currentChild,
                                    ],
                                  ),
                                  child: FadeInNetworkImage(
                                    key: ValueKey(
                                      vm.currentItem!.displayPosterUrl,
                                    ),
                                    url: _resolvePosterUrl(
                                      vm.currentItem!.displayPosterUrl,
                                      maxWidth: 480,
                                    ),
                                    fit: BoxFit.cover,
                                    cacheWidth: kIsWeb ? null : 480,
                                    errorBuilder: (_, _, _) => ColoredBox(
                                      color: colors.background,
                                    ),
                                  ),
                                ),
                                ColoredBox(
                                  color:
                                      colors.background.withValues(alpha: 0.84),
                                ),
                              ],
                            ),
                          ),
                        ),
                      AppStateSwitcher(
                        slideOffsetY: 0.0,
                        child: _buildMainBody(vm, constraints, isWide),
                      ),
                      if (!_isCleanMode)
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: SafeArea(
                            bottom: false,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                              child: _TopShortsBar(
                                activeTab: vm.activeTab,
                                isLoading: vm.isLoading,
                                onSelectTab: _handleSwitchTab,
                                onRefresh: () => unawaited(vm.refreshFeed()),
                                onOpenHistory: () =>
                                    unawaited(_handleOpenWatchHistory()),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            );
          },
        ),
        ),
      ),
    );
  }

  Widget _buildMainBody(
    ShortsViewModel vm,
    BoxConstraints constraints,
    bool isWide,
  ) {
    if (vm.isLoading && vm.items.isEmpty) {
      return _ShortsFeedSkeleton(
        key: ValueKey('shorts-loading-${vm.activeTab}'),
        isWide: isWide,
      );
    }

    if (vm.errorMessage != null && vm.items.isEmpty) {
      return Center(
        key: ValueKey('shorts-error-${vm.activeTab}'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.video_collection_outlined,
                size: 48,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                vm.errorMessage!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  color: AppTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => unawaited(vm.loadFeed(refresh: true)),
                child: const Text('Thử lại'),
              ),
            ],
          ),
        ),
      );
    }

    if (vm.items.isEmpty) {
      return Center(
        key: ValueKey('shorts-empty-${vm.activeTab}'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.play_circle_outline_rounded,
                size: 48,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              const Text(
                'Chưa có video ngắn nào trong mục này.',
                style: TextStyle(color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () => unawaited(vm.refreshFeed()),
                child: const Text('Tải lại'),
              ),
            ],
          ),
        ),
      );
    }

    return PageView.builder(
      key: const ValueKey('shorts-feed'),
      controller: _pageController,
      scrollDirection: Axis.vertical,
      allowImplicitScrolling: true,
      itemCount: vm.items.length,
      onPageChanged: (index) {
        if (_heartsNotifier.value.isNotEmpty) {
          _heartsNotifier.value = const [];
        }
        vm.onPageChanged(index);
      },
      itemBuilder: (context, index) {
        final item = vm.items[index];
        final isActivePage = index == vm.currentIndex;
        final pageEngine = vm.engineForIndex(index);
        final pageSlotId = vm.engineSlotIdForIndex(index);

        if (!isWide) {
          return _buildMobilePage(
            vm,
            item,
            isActivePage,
            pageEngine,
            pageSlotId,
          );
        }
        return _buildDesktopPage(
          vm,
          item,
          constraints,
          isActivePage,
          pageEngine,
          pageSlotId,
        );
      },
    );
  }

  Widget _buildMobilePage(
    ShortsViewModel vm,
    ShortVideoItem item,
    bool isActivePage,
    AppPlayerEngine? pageEngine,
    int? pageSlotId,
  ) {
    final mediaFit = item.isVertical ? BoxFit.cover : BoxFit.contain;
    return Stack(
      fit: StackFit.expand,
      children: [
        _buildStageInteractiveLayer(
          vm: vm,
          item: item,
          mediaFit: mediaFit,
          isActivePage: isActivePage,
          pageEngine: pageEngine,
          pageSlotId: pageSlotId,
        ),
        if (!_isCleanMode) _buildBottomScrim(),
        if (!_isCleanMode)
          Positioned(
            right: 12,
            top: 76,
            bottom: 34,
            child: SafeArea(
              top: false,
              child: Align(
                alignment: Alignment.bottomRight,
                child: SingleChildScrollView(
                  child: _buildActionRail(vm, item, isActivePage),
                ),
              ),
            ),
          ),
        if (!_isCleanMode)
          Positioned(
            left: 14,
            right: 76,
            bottom: 20,
            child: SafeArea(
              top: false,
              child: _buildMetadataColumn(vm, item, isActivePage),
            ),
          ),
        if (_isCleanMode && isActivePage)
          Positioned(
            right: 14,
            bottom: 36,
            child: SafeArea(
              top: false,
              child: _buildExitCleanModeButton(),
            ),
          ),
        if (isActivePage)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: RepaintBoundary(
              child: _ShortsProgressBar(viewModel: vm),
            ),
          ),
      ],
    );
  }

  Widget _buildDesktopPage(
    ShortsViewModel vm,
    ShortVideoItem item,
    BoxConstraints constraints,
    bool isActivePage,
    AppPlayerEngine? pageEngine,
    int? pageSlotId,
  ) {
    final isLandscapeClip = vm.activeTab == 'clips' || !item.isVertical;
    final maxStageHeight = (constraints.maxHeight - 88).clamp(320.0, 960.0);
    final availableWidth = (constraints.maxWidth - 130).clamp(320.0, 1280.0);

    final double frameWidth;
    final double frameHeight;
    if (isLandscapeClip) {
      final candidateW = availableWidth.clamp(360.0, 960.0);
      final candidateH = candidateW / (16 / 9);
      if (candidateH <= maxStageHeight) {
        frameWidth = candidateW;
        frameHeight = candidateH;
      } else {
        frameHeight = maxStageHeight;
        frameWidth = frameHeight * (16 / 9);
      }
    } else {
      final candidateH = maxStageHeight;
      final candidateW = (candidateH * (9 / 16)).clamp(320.0, 480.0);
      frameWidth = candidateW.clamp(320.0, availableWidth);
      frameHeight = (frameWidth / (9 / 16)).clamp(320.0, maxStageHeight);
    }

    final mediaFit = isLandscapeClip ? BoxFit.contain : BoxFit.cover;

    return Center(
      child: Padding(
        padding: const EdgeInsets.only(top: 56, bottom: 20),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Container(
              width: frameWidth,
              height: frameHeight,
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: AppTheme.borderSubtle),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 32,
                    offset: Offset(0, 12),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _buildStageInteractiveLayer(
                    vm: vm,
                    item: item,
                    mediaFit: mediaFit,
                    isActivePage: isActivePage,
                    pageEngine: pageEngine,
                    pageSlotId: pageSlotId,
                  ),
                  if (!_isCleanMode) _buildBottomScrim(),
                  if (!_isCleanMode)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 18,
                      child: _buildMetadataColumn(vm, item, isActivePage),
                    ),
                  if (_isCleanMode && isActivePage)
                    Positioned(
                      right: 14,
                      bottom: 32,
                      child: _buildExitCleanModeButton(),
                    ),
                  if (isActivePage)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: RepaintBoundary(
                        child: _ShortsProgressBar(viewModel: vm),
                      ),
                    ),
                ],
              ),
            ),
            if (!_isCleanMode) ...[
              const SizedBox(width: 14),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: frameHeight),
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _buildActionRail(vm, item, isActivePage),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStageInteractiveLayer({
    required ShortsViewModel vm,
    required ShortVideoItem item,
    required BoxFit mediaFit,
    required bool isActivePage,
    required AppPlayerEngine? pageEngine,
    required int? pageSlotId,
  }) {
    final colors = AppThemeColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final posterUrl = _resolvePosterUrl(item.displayPosterUrl, maxWidth: 720);
    return Focus(
      focusNode: isActivePage ? _stageFocusNode : null,
      autofocus: isActivePage && (widget.isTabActiveListenable?.value ?? true),
      canRequestFocus: isActivePage,
      onKeyEvent: isActivePage ? _handleStageKeyEvent : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: isActivePage ? vm.togglePlayPause : null,
        onDoubleTapDown: isActivePage ? _handleDoubleTap : null,
        onDoubleTap: isActivePage ? () {} : null,
        onLongPressStart:
            isActivePage ? (_) => unawaited(vm.setSpeedBoost(true)) : null,
        onLongPressEnd:
            isActivePage ? (_) => unawaited(vm.setSpeedBoost(false)) : null,
        onLongPressCancel:
            isActivePage ? () => unawaited(vm.setSpeedBoost(false)) : null,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            if (posterUrl.isNotEmpty)
              FadeInNetworkImage(
                url: posterUrl,
                fit: mediaFit,
                cacheWidth: kIsWeb ? null : 720,
                errorBuilder: (_, _, _) =>
                    ColoredBox(color: colors.surfaceElevated),
              ),
            if (pageEngine != null && pageSlotId != null)
              IgnorePointer(
                ignoring: !isActivePage,
                child: RepaintBoundary(
                  child: pageEngine.buildVideoView(
                    key: ValueKey<String>('shorts-slot-$pageSlotId'),
                    fit: mediaFit,
                  ),
                ),
              ),
            if (isActivePage)
              ValueListenableBuilder<bool>(
                valueListenable: vm.isBufferingNotifier,
                builder: (context, isBuffering, _) {
                  if (vm.itemErrorMessage != null) {
                    return ColoredBox(
                      color: Colors.black54,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                vm.itemErrorMessage!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.white),
                              ),
                              const SizedBox(height: 12),
                              FilledButton(
                                onPressed: () => unawaited(vm.retryCurrentItem()),
                                child: const Text('Thử lại'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }
                  if (isBuffering && !vm.isUserPaused) {
                    return Center(
                      child: SizedBox(
                        width: 34,
                        height: 34,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.8,
                          color: primary,
                        ),
                      ),
                    );
                  }
                  return const SizedBox.shrink();
                },
              ),
            if (isActivePage)
              ValueListenableBuilder<bool>(
                valueListenable: vm.playPauseFeedbackNotifier,
                builder: (context, showFeedback, _) {
                  return AnimatedSwitcher(
                    duration: AppMotion.duration(
                      context,
                      const Duration(milliseconds: 170),
                    ),
                    switchInCurve: AppMotion.easeOut,
                    switchOutCurve: Curves.easeOut,
                    transitionBuilder: (child, animation) {
                      if (AppMotion.isReduced(context)) return child;
                      return FadeTransition(
                        opacity: animation,
                        child: ScaleTransition(
                          scale: Tween<double>(begin: 0.85, end: 1.0)
                              .animate(animation),
                          child: child,
                        ),
                      );
                    },
                    child: showFeedback
                        ? Center(
                            key: ValueKey(
                              'pp-${vm.isUserPaused ? 'pause' : 'play'}',
                            ),
                            child: Container(
                              width: 68,
                              height: 68,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.black.withValues(alpha: 0.56),
                              ),
                              child: Icon(
                                vm.isUserPaused
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 38,
                                color: Colors.white,
                              ),
                            ),
                          )
                        : const SizedBox.shrink(key: ValueKey('pp-off')),
                  );
                },
              ),
            if (isActivePage)
              ValueListenableBuilder<int?>(
                valueListenable: _seekFeedbackDeltaNotifier,
                builder: (context, deltaSeconds, _) {
                  return AnimatedSwitcher(
                    duration: AppMotion.duration(
                      context,
                      const Duration(milliseconds: 160),
                    ),
                    switchInCurve: AppMotion.easeOut,
                    switchOutCurve: Curves.easeOut,
                    child: deltaSeconds != null
                        ? IgnorePointer(
                            key: ValueKey('seek-$deltaSeconds'),
                            child: Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.72),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: primary.withValues(alpha: 0.78),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      deltaSeconds < 0
                                          ? Icons.replay_5_rounded
                                          : Icons.forward_5_rounded,
                                      size: 20,
                                      color: primary,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      '${deltaSeconds > 0 ? '+' : ''}${deltaSeconds}s',
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                        color: Colors.white,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(key: ValueKey('seek-off')),
                  );
                },
              ),
            if (isActivePage &&
                (vm.isAutoplayMutedFallback || (vm.isMuted && vm.aiAutoplayBlocked)))
              Positioned(
                top: 72,
                left: 0,
                right: 0,
                child: Center(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => unawaited(vm.unmuteFromFallback()),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: primary.withValues(alpha: 0.75),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.volume_up_rounded,
                            size: 16,
                            color: primary,
                          ),
                          const SizedBox(width: 6),
                          const Text(
                            'Chạm để bật tiếng',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (isActivePage)
              ValueListenableBuilder<bool>(
                valueListenable: vm.isSpeedBoostActiveNotifier,
                builder: (context, speedBoostActive, _) {
                  if (!speedBoostActive) return const SizedBox.shrink();
                  return Positioned(
                    top: 66,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: primary.withValues(alpha: 0.8),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.fast_forward_rounded,
                                size: 15,
                                color: primary,
                              ),
                              const SizedBox(width: 4),
                              const Text(
                                '2x',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            if (isActivePage)
              Positioned.fill(
                child: RepaintBoundary(
                  child: _HeartBurstLayer(
                    heartsListenable: _heartsNotifier,
                    onHeartFinished: _removeHeartBurst,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildExitCleanModeButton() {
    return TvFocusable(
      borderRadius: BorderRadius.circular(999),
      ensureVisible: false,
      semanticLabel: 'Thoát chế độ gọn',
      onTap: _toggleCleanMode,
      builder: (_, _, isHovered) => Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withValues(alpha: isHovered ? 0.72 : 0.48),
          border: Border.all(
            color: Colors.white.withValues(alpha: isHovered ? 0.45 : 0.2),
          ),
        ),
        alignment: Alignment.center,
        child: const Icon(
          Icons.visibility_rounded,
          size: 20,
          color: Colors.white,
        ),
      ),
    );
  }

  Widget _buildBottomScrim() {
    return const Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      height: 220,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0x00000000),
                Color(0x99000000),
                Color(0xD9000000),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActionRail(
    ShortsViewModel vm,
    ShortVideoItem item,
    bool isActivePage,
  ) {
    final rail = ShortsActionRail(
      item: item,
      isSaved: isActivePage ? vm.isSavedCurrent : false,
      isMuted: vm.isMuted,
      isAiEnabled: isActivePage ? vm.isAiEnabled : false,
      isAiLoading: isActivePage ? vm.isAiLoading : false,
      aiMode: isActivePage ? vm.vietsubMode : ShortsViewModel.vietsubModeOff,
      onOpenAiOptions: () => unawaited(_handleOpenAiOptions()),
      playbackSpeed: vm.playbackSpeed,
      onTapSpeed: () => unawaited(_handleOpenSpeedSheet()),
      autoAdvanceEnabled: vm.autoAdvanceEnabled,
      onToggleAutoAdvance: () => unawaited(_handleToggleAutoAdvance()),
      firstFocusNode: isActivePage ? _railFirstFocusNode : null,
      onToggleLike: () => unawaited(_handleToggleLike()),
      onOpenComments: () => unawaited(_handleOpenComments(item)),
      onToggleBookmark: () => unawaited(_handleToggleBookmark()),
      onOpenEpisodes: () => unawaited(_handleOpenEpisodes(item)),
      onToggleAi: () => unawaited(vm.toggleVietsub()),
      onToggleMute: () => unawaited(vm.toggleMute()),
      onShare: () => unawaited(_handleShare(item)),
      isCleanMode: _isCleanMode,
      onToggleCleanMode: _toggleCleanMode,
    );
    if (!isActivePage) return rail;
    return FocusScope(
      node: _railScopeNode,
      onKeyEvent: _handleRailKeyEvent,
      child: rail,
    );
  }

  String _formatEpisodeBadgeLabel(ShortVideoItem item) {
    final label = item.episodeLabel.trim();
    if (label.isEmpty) {
      return item.episodeTotal > 1
          ? 'Tập ${item.episodeNumber}/${item.episodeTotal}'
          : 'Tập ${item.episodeNumber}';
    }
    if (item.episodeTotal > 1 && !label.contains('/')) {
      return '$label/${item.episodeTotal}';
    }
    return label;
  }

  Widget _buildMetadataColumn(
    ShortsViewModel vm,
    ShortVideoItem item,
    bool isActivePage,
  ) {
    final primary = Theme.of(context).colorScheme.primary;
    final synopsis = item.synopsis?.trim() ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isActivePage)
          ListenableBuilder(
            listenable: _subtitleDisplayListenable,
            builder: (context, _) {
              final subtitle = vm.activeSubtitleNotifier.value;
              if (subtitle == null || subtitle.isEmpty) {
                return const SizedBox.shrink();
              }
              final speakerLabel = vm.activeSpeakerLabelNotifier.value;
              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (speakerLabel != null && speakerLabel.isNotEmpty) ...[
                      Text(
                        speakerLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                          color: primary,
                        ),
                      ),
                      const SizedBox(height: 2),
                    ],
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        if (isActivePage && vm.aiError != null && vm.aiError!.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: const Color(0xD91F1608),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: AppTheme.accent.withValues(alpha: 0.78),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.warning_amber_rounded,
                  size: 16,
                  color: AppTheme.accent,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    vm.aiError!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () {
                    unawaited(vm.retryAi());
                    _stageFocusNode.requestFocus();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.accent.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: AppTheme.accent.withValues(alpha: 0.65),
                      ),
                    ),
                    child: const Text(
                      'Thử lại',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.accent,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        Text(
          item.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: Colors.white,
            shadows: [
              Shadow(color: Color(0xAA000000), blurRadius: 8),
            ],
          ),
        ),
        if (item.hasMultipleEpisodes) ...[
          const SizedBox(height: 6),
          InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () => unawaited(_handleOpenEpisodes(item)),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: primary.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: primary.withValues(alpha: 0.65),
                ),
              ),
              child: Text(
                _formatEpisodeBadgeLabel(item),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: primary,
                ),
              ),
            ),
          ),
        ],
        if (synopsis.isNotEmpty) ...[
          const SizedBox(height: 8),
          GestureDetector(
            onTap: () => setState(() => _synopsisExpanded = !_synopsisExpanded),
            child: AnimatedSize(
              duration: AppMotion.duration(context, AppMotion.medium),
              curve: AppMotion.easeOut,
              alignment: Alignment.topLeft,
              child: Text(
                synopsis,
                maxLines: _synopsisExpanded ? 6 : 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.38,
                  color: Colors.white.withValues(alpha: 0.9),
                ),
              ),
            ),
          ),
        ],
        if (item.titleSlug.isNotEmpty && item.episodeId.isNotEmpty) ...[
          const SizedBox(height: 10),
          TvFocusable(
            borderRadius: BorderRadius.circular(999),
            ensureVisible: false,
            semanticLabel: 'Xem bản đầy đủ',
            onTap: () => unawaited(_handleOpenFullWatch(item)),
            builder: (_, _, isHovered) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: isHovered ? 0.24 : 0.16),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.play_circle_outline_rounded,
                    size: 15,
                    color: primary,
                  ),
                  const SizedBox(width: 5),
                  const Text(
                    'Xem bản đầy đủ',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: Colors.white,
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _TopShortsBar extends StatelessWidget {
  const _TopShortsBar({
    required this.activeTab,
    required this.isLoading,
    required this.onSelectTab,
    required this.onRefresh,
    required this.onOpenHistory,
  });

  final String activeTab;
  final bool isLoading;
  final ValueChanged<String> onSelectTab;
  final VoidCallback onRefresh;
  final VoidCallback onOpenHistory;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 224),
            child: Container(
              height: 38,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.56),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
              ),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: AnimatedAlign(
                      duration: AppMotion.duration(context, AppMotion.medium),
                      curve: AppMotion.easeOut,
                      alignment: activeTab == 'drama'
                          ? Alignment.centerLeft
                          : Alignment.centerRight,
                      child: FractionallySizedBox(
                        widthFactor: 0.5,
                        heightFactor: 1.0,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: primary,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: _TabPill(
                          label: 'Phim ngắn',
                          selected: activeTab == 'drama',
                          onTap: () => onSelectTab('drama'),
                        ),
                      ),
                      Expanded(
                        child: _TabPill(
                          label: 'Clip & Phim',
                          selected: activeTab == 'clips',
                          onTap: () => onSelectTab('clips'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        TvFocusable(
          borderRadius: BorderRadius.circular(999),
          ensureVisible: false,
          semanticLabel: 'Làm mới',
          onTap: isLoading ? null : onRefresh,
          builder: (_, _, isHovered) => AnimatedContainer(
            duration: AppMotion.duration(context, AppMotion.fast),
            curve: AppMotion.easeOut,
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.black.withValues(alpha: isHovered ? 0.72 : 0.52),
              border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            ),
            alignment: Alignment.center,
            child: _SpinningRefreshIcon(spinning: isLoading),
          ),
        ),
        const SizedBox(width: 8),
        Tooltip(
          message: 'Đã xem gần đây',
          child: TvFocusable(
            borderRadius: BorderRadius.circular(999),
            ensureVisible: false,
            semanticLabel: 'Đã xem gần đây',
            onTap: onOpenHistory,
            builder: (_, _, isHovered) => AnimatedContainer(
              duration: AppMotion.duration(context, AppMotion.fast),
              curve: AppMotion.easeOut,
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.black.withValues(alpha: isHovered ? 0.72 : 0.52),
                border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
              ),
              alignment: Alignment.center,
              child: const Icon(
                Icons.history_rounded,
                size: 18,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _TabPill extends StatelessWidget {
  const _TabPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    return TvFocusable(
      borderRadius: BorderRadius.circular(999),
      ensureVisible: false,
      onTap: onTap,
      builder: (_, _, _) => Center(
        child: AnimatedDefaultTextStyle(
          duration: AppMotion.duration(
            context,
            const Duration(milliseconds: 200),
          ),
          curve: AppMotion.easeOut,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: selected ? onPrimary : Colors.white,
          ),
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }
}

class _SpinningRefreshIcon extends StatefulWidget {
  const _SpinningRefreshIcon({required this.spinning});

  final bool spinning;

  @override
  State<_SpinningRefreshIcon> createState() => _SpinningRefreshIconState();
}

class _SpinningRefreshIconState extends State<_SpinningRefreshIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 780),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _SpinningRefreshIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spinning != widget.spinning) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    if (widget.spinning && !AppMotion.isReduced(context)) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else {
      _controller.stop();
      _controller.value = 0.0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RotationTransition(
      turns: _controller,
      child: const Icon(
        Icons.refresh_rounded,
        size: 18,
        color: Colors.white,
      ),
    );
  }
}

class _HeartBurst {
  const _HeartBurst({
    required this.id,
    required this.position,
    required this.tilt,
    required this.driftX,
  });

  final int id;
  final Offset position;
  final double tilt;
  final double driftX;
}

class _HeartBurstLayer extends StatelessWidget {
  const _HeartBurstLayer({
    required this.heartsListenable,
    required this.onHeartFinished,
  });

  final ValueListenable<List<_HeartBurst>> heartsListenable;
  final ValueChanged<int> onHeartFinished;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ValueListenableBuilder<List<_HeartBurst>>(
        valueListenable: heartsListenable,
        builder: (context, hearts, _) {
          if (hearts.isEmpty) return const SizedBox.shrink();
          return Stack(
            clipBehavior: Clip.none,
            children: [
              for (final heart in hearts)
                _HeartBurstItem(
                  key: ValueKey<int>(heart.id),
                  heart: heart,
                  onFinished: () => onHeartFinished(heart.id),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _HeartBurstItem extends StatefulWidget {
  const _HeartBurstItem({
    super.key,
    required this.heart,
    required this.onFinished,
  });

  final _HeartBurst heart;
  final VoidCallback onFinished;

  @override
  State<_HeartBurstItem> createState() => _HeartBurstItemState();
}

class _HeartBurstItemState extends State<_HeartBurstItem>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 680),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          widget.onFinished();
        }
      });
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  static const Widget _heartIcon = Icon(
    Icons.favorite_rounded,
    size: 88,
    color: Color(0xFFEF4444),
  );

  @override
  Widget build(BuildContext context) {
    final reduced = AppMotion.isReduced(context);
    return Positioned(
      left: widget.heart.position.dx - 44,
      top: widget.heart.position.dy - 44,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          child: _heartIcon,
          builder: (context, child) {
            final t = _controller.value;
            final scale = reduced
                ? 1.0
                : (t < 0.28
                    ? 0.55 + (t / 0.28) * 0.72
                    : 1.27 - ((t - 0.28) / 0.72) * 0.17);
            final alpha = (t < 0.65 ? 1.0 : (1.0 - (t - 0.65) / 0.35))
                .clamp(0.0, 1.0);
            final dy = reduced ? 0.0 : -72.0 * Curves.easeOut.transform(t);
            final dx = reduced ? 0.0 : widget.heart.driftX * t;
            return Transform.translate(
              offset: Offset(dx, dy),
              child: Transform.rotate(
                angle: widget.heart.tilt,
                child: Transform.scale(
                  scale: scale,
                  child: Opacity(
                    opacity: alpha,
                    child: child,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ShortsFeedSkeleton extends StatelessWidget {
  const _ShortsFeedSkeleton({super.key, required this.isWide});

  final bool isWide;

  @override
  Widget build(BuildContext context) {
    final skeletonContent = Stack(
      fit: StackFit.expand,
      children: [
        const SkeletonBox(borderRadius: 0),
        const Positioned(
          right: 12,
          bottom: 34,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SkeletonBox(width: 44, height: 44, borderRadius: 99),
              SizedBox(height: 18),
              SkeletonBox(width: 44, height: 44, borderRadius: 99),
              SizedBox(height: 18),
              SkeletonBox(width: 44, height: 44, borderRadius: 99),
              SizedBox(height: 18),
              SkeletonBox(width: 44, height: 44, borderRadius: 99),
            ],
          ),
        ),
        const Positioned(
          left: 16,
          right: 84,
          bottom: 24,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              SkeletonBox(width: 180, height: 18, borderRadius: 6),
              SizedBox(height: 10),
              SkeletonBox(width: 240, height: 12, borderRadius: 4),
              SizedBox(height: 6),
              SkeletonBox(width: 140, height: 12, borderRadius: 4),
            ],
          ),
        ),
      ],
    );

    return SkeletonPulseScope(
      child: isWide
          ? Center(
              child: Padding(
                padding: const EdgeInsets.only(top: 56, bottom: 20),
                child: AspectRatio(
                  aspectRatio: 9 / 16,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: skeletonContent,
                  ),
                ),
              ),
            )
          : skeletonContent,
    );
  }
}

class _ShortsProgressBar extends StatefulWidget {
  const _ShortsProgressBar({required this.viewModel});

  final ShortsViewModel viewModel;

  @override
  State<_ShortsProgressBar> createState() => _ShortsProgressBarState();
}

class _ShortsProgressBarState extends State<_ShortsProgressBar> {
  final ValueNotifier<double?> _dragFractionNotifier =
      ValueNotifier<double?>(null);
  late Listenable _repaintListenable;

  @override
  void initState() {
    super.initState();
    _repaintListenable = Listenable.merge([
      widget.viewModel.playbackSnapshotNotifier,
      _dragFractionNotifier,
    ]);
  }

  @override
  void didUpdateWidget(covariant _ShortsProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewModel.playbackSnapshotNotifier !=
        widget.viewModel.playbackSnapshotNotifier) {
      _repaintListenable = Listenable.merge([
        widget.viewModel.playbackSnapshotNotifier,
        _dragFractionNotifier,
      ]);
    }
  }

  @override
  void dispose() {
    _dragFractionNotifier.dispose();
    super.dispose();
  }

  double _fractionForDx(double dx, double width) {
    if (width <= 0) return 0.0;
    return (dx / width).clamp(0.0, 1.0);
  }

  String _formatDuration(int totalSeconds) {
    final safe = totalSeconds < 0 ? 0 : totalSeconds;
    final h = safe ~/ 3600;
    final m = (safe % 3600) ~/ 60;
    final s = safe % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final snapshotListenable = widget.viewModel.playbackSnapshotNotifier;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (details) {
            if (snapshotListenable.value.duration <= Duration.zero) return;
            unawaited(
              widget.viewModel.seekToFraction(
                _fractionForDx(details.localPosition.dx, width),
              ),
            );
          },
          onHorizontalDragStart: (details) {
            if (snapshotListenable.value.duration <= Duration.zero) return;
            _dragFractionNotifier.value = _fractionForDx(
              details.localPosition.dx,
              width,
            );
          },
          onHorizontalDragUpdate: (details) {
            if (_dragFractionNotifier.value == null) return;
            _dragFractionNotifier.value = _fractionForDx(
              details.localPosition.dx,
              width,
            );
          },
          onHorizontalDragEnd: (_) {
            final target = _dragFractionNotifier.value;
            _dragFractionNotifier.value = null;
            if (target != null) {
              unawaited(widget.viewModel.seekToFraction(target));
            }
          },
          onHorizontalDragCancel: () {
            _dragFractionNotifier.value = null;
          },
          child: SizedBox(
            height: 22,
            width: width,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.bottomCenter,
              children: [
                ValueListenableBuilder<double?>(
                  valueListenable: _dragFractionNotifier,
                  builder: (context, dragFraction, _) {
                    final duration = snapshotListenable.value.duration;
                    final totalMs = duration.inMilliseconds;
                    if (dragFraction == null || totalMs <= 0) {
                      return const SizedBox.shrink();
                    }
                    final thumbX = (dragFraction * width).clamp(0.0, width);
                    final labelCenterX =
                        thumbX.clamp(44.0, math.max(44.0, width - 44.0));
                    final previewSeconds =
                        ((totalMs * dragFraction) / 1000).round();
                    return Positioned(
                      left: labelCenterX - 44,
                      bottom: 22,
                      width: 88,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: colors.background.withValues(alpha: 0.9),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.white24),
                          ),
                          child: Text(
                            '${_formatDuration(previewSeconds)} / ${_formatDuration(duration.inSeconds)}',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                Positioned.fill(
                  child: CustomPaint(
                    painter: _ShortsProgressPainter(
                      snapshotListenable: snapshotListenable,
                      dragFractionListenable: _dragFractionNotifier,
                      primaryColor: primary,
                      repaint: _repaintListenable,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ShortsProgressPainter extends CustomPainter {
  _ShortsProgressPainter({
    required this.snapshotListenable,
    required this.dragFractionListenable,
    required this.primaryColor,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final ValueListenable<PlayerSnapshot> snapshotListenable;
  final ValueListenable<double?> dragFractionListenable;
  final Color primaryColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final snapshot = snapshotListenable.value;
    final dragFraction = dragFractionListenable.value;
    final isScrubbing = dragFraction != null;
    final totalMs = snapshot.duration.inMilliseconds;
    final posMs = snapshot.position.inMilliseconds;
    final currentRatio =
        totalMs > 0 ? (posMs / totalMs).clamp(0.0, 1.0) : 0.0;
    final ratio = isScrubbing ? dragFraction.clamp(0.0, 1.0) : currentRatio;
    final bufferedRatio = totalMs > 0
        ? (snapshot.bufferedPosition.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;

    final barHeight = isScrubbing ? 6.0 : 3.0;
    final top = size.height - barHeight;

    final trackPaint = Paint()..color = Colors.white.withValues(alpha: 0.2);
    canvas.drawRect(
      Rect.fromLTWH(0, top, size.width, barHeight),
      trackPaint,
    );

    if (bufferedRatio > 0) {
      final bufferedPaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.35);
      canvas.drawRect(
        Rect.fromLTWH(0, top, size.width * bufferedRatio, barHeight),
        bufferedPaint,
      );
    }

    if (ratio > 0) {
      final activePaint = Paint()..color = primaryColor;
      canvas.drawRect(
        Rect.fromLTWH(0, top, size.width * ratio, barHeight),
        activePaint,
      );
    }

    if (isScrubbing && totalMs > 0) {
      const thumbRadius = 6.0;
      final thumbCx = (ratio * size.width)
          .clamp(
            thumbRadius,
            math.max(thumbRadius, size.width - thumbRadius),
          )
          .toDouble();
      final thumbCy = math.min(top + barHeight / 2, size.height - thumbRadius);
      final shadowPaint = Paint()
        ..color = Colors.black54
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.0);
      canvas.drawCircle(Offset(thumbCx, thumbCy), thumbRadius, shadowPaint);
      final thumbPaint = Paint()..color = primaryColor;
      canvas.drawCircle(Offset(thumbCx, thumbCy), thumbRadius, thumbPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _ShortsProgressPainter oldDelegate) {
    return oldDelegate.snapshotListenable != snapshotListenable ||
        oldDelegate.dragFractionListenable != dragFractionListenable ||
        oldDelegate.primaryColor != primaryColor;
  }
}

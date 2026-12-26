import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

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
import '../../../data/services/realtime_events_service.dart';
import '../../../domain/models/app_settings.dart';
import '../../../domain/models/coin_models.dart';
import '../../../domain/models/commercial_models.dart';
import '../../../domain/models/playback_models.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../../domain/ports/window_control_port.dart';
import '../../../player/ai_dubbing_models.dart';
import '../../../player/app_player_engine.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/fade_in_network_image.dart';
import '../../core/inline_embed_player.dart';
import '../../core/proxied_image_url.dart';
import '../../core/skeleton_box.dart';
import '../../core/tv_focus_utils.dart';
import '../../core/user_error_formatter.dart';
import '../../core/vi_text_matcher.dart';
import 'cinema_scrubber_painter.dart';
import 'trickplay_preview_card.dart';
import 'watch_community_section.dart';
import 'watch_handoff_sheet.dart';
import 'watch_moment_storage.dart';
import 'watch_view_model.dart';

part 'watch_overlay_panels.dart';
part 'watch_hub_sections.dart';
part 'watch_cinema_chrome.dart';
part 'watch_cinema_scrubber.dart';

final RegExp _cleanServerLabelPattern = RegExp(
  r'^Máy chủ \d+(?:\s*·\s*(?:Vietsub|Thuyết minh|Lồng tiếng))?$',
);

String formatPlaybackServerDisplayLabel(PlaybackSource src, int index) {
  final trimmedLabel = src.label.trim();
  if (_cleanServerLabelPattern.hasMatch(trimmedLabel)) {
    return trimmedLabel;
  }
  final normalized = normalizeViText('${src.label} ${src.serverName}');
  String? variant;
  if (normalized.contains('thuyet minh')) {
    variant = 'Thuyết minh';
  } else if (normalized.contains('long tieng')) {
    variant = 'Lồng tiếng';
  } else if (normalized.contains('vietsub')) {
    variant = 'Vietsub';
  }
  return variant != null
      ? 'Máy chủ ${index + 1} · $variant'
      : 'Máy chủ ${index + 1}';
}

enum _WatchOverlayPanel {
  none,
  episodes,
  community,
  watchParty,
  subtitles,
  aiDub,
  settings,
}

enum _CanvasDragMode {
  none,
  verticalBrightness,
  verticalVolume,
  horizontalSeek,
  pinchZoom,
}

class WatchScreen extends StatefulWidget {
  const WatchScreen({
    super.key,
    required this.slug,
    this.episodeId,
    this.offlineId,
    this.initialPartyCode,
    this.initialResumeSeconds,
    this.initialSourceId,
    required this.catalogRepository,
    required this.playbackRepository,
    required this.offlineRepository,
    required this.authSession,
    required this.windowControl,
    required this.playerEngineFactory,
    this.settingsRepository,
    this.profileRepository,
    this.reviewRepository,
    this.commercialRepository,
    this.watchPartyRepository,
    this.coinRepository,
    this.activityBus,
    this.realtimeEventsService,
  });

  final String slug;
  final String? episodeId;
  final String? offlineId;
  final String? initialPartyCode;
  final int? initialResumeSeconds;
  final String? initialSourceId;
  final CatalogRepository catalogRepository;
  final PlaybackRepository playbackRepository;
  final OfflineRepository offlineRepository;
  final AuthSessionPort authSession;
  final WindowControlPort windowControl;
  final AppPlayerEngine Function() playerEngineFactory;
  final SettingsRepository? settingsRepository;
  final ProfileRepository? profileRepository;
  final ReviewRepository? reviewRepository;
  final CommercialRepository? commercialRepository;
  final WatchPartyRepository? watchPartyRepository;
  final CoinRepository? coinRepository;
  final UserActivityBus? activityBus;
  final RealtimeEventsService? realtimeEventsService;

  @override
  State<WatchScreen> createState() => _WatchScreenState();
}

class _WatchScreenState extends State<WatchScreen> {
  late WatchViewModel _viewModel;
  GlobalKey _videoSurfaceKey = GlobalKey();
  _WatchOverlayPanel _activePanel = _WatchOverlayPanel.none;
  final ValueNotifier<IconData?> _centerFlashIconNotifier =
      ValueNotifier<IconData?>(null);
  Timer? _centerFlashTimer;
  Offset? _doubleTapPosition;
  bool _allowImmediatePop = false;
  bool _hasPopped = false;
  bool _didFlushOnExit = false;
  bool _isFlushingOnExit = false;
  bool _isScrubbingViaArrows = false;
  final FocusNode _playerFocusNode = FocusNode(debugLabel: 'watch-player-root');
  final FocusScopeNode _panelFocusScopeNode =
      FocusScopeNode(debugLabel: 'watch-side-panel');
  final FocusNode _scrubberFocusNode = FocusNode(debugLabel: 'watch-scrubber');
  int _openModalDialogCount = 0;
  bool get _isModalDialogOpen => _openModalDialogCount > 0;
  bool _isInPip = false;
  bool _pipHovering = false;
  final ValueNotifier<bool> _longPressSpeedActiveNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<({Duration target, int deltaSeconds})?>
      _horizontalSeekPreviewNotifier =
      ValueNotifier<({Duration target, int deltaSeconds})?>(null);
  final ValueNotifier<Duration?> _tvScrubTargetNotifier =
      ValueNotifier<Duration?>(null);
  Timer? _tvScrubCommitTimer;
  Duration _tvScrubOriginPosition = Duration.zero;
  _CanvasDragMode _canvasDragMode = _CanvasDragMode.none;
  Offset _scaleStartFocalPoint = Offset.zero;
  double _dragStartOriginX = 0.0;
  Duration _horizontalSeekStartPosition = Duration.zero;
  Duration? _horizontalSeekTarget;
  bool _pinchTriggered = false;
  String _episodeFilter = '';
  int _selectedEpisodeRangeIndex = 0;
  static const int _episodeRangeSize = 50;
  bool _episodesHubExpanded = false;
  bool _episodesFilterExpanded = false;
  bool _synopsisExpanded = false;
  final ScrollController _hubScrollController = ScrollController();
  final ScrollController _partyChatScrollController = ScrollController();
  int _lastPartyMessageCount = 0;
  final TextEditingController _partyCodeController = TextEditingController();
  final TextEditingController _partyChatController = TextEditingController();

  void _setViewState(VoidCallback fn) => setState(fn);

  @override
  void initState() {
    super.initState();
    _viewModel = _createViewModel()..initialize();
    _viewModel.remoteStopRequestedNotifier.addListener(_onRemoteStopRequested);
    _attachWindowControlListeners(widget.windowControl);
  }

  void _onRemoteStopRequested() {
    if (!mounted || !_viewModel.remoteStopRequestedNotifier.value) return;
    _viewModel.remoteStopRequestedNotifier.value = false;
    unawaited(_handleBack());
  }

  void _attachWindowControlListeners(WindowControlPort control) {
    _isInPip = control.isInPictureInPicture.value;
    control.isInPictureInPicture.addListener(_onPipModeChanged);
  }

  void _detachWindowControlListeners(WindowControlPort control) {
    control.isInPictureInPicture.removeListener(_onPipModeChanged);
  }

  void _onPipModeChanged() {
    if (!mounted) return;
    final next = widget.windowControl.isInPictureInPicture.value;
    if (next == _isInPip) return;
    setState(() {
      _isInPip = next;
      if (next) {
        _activePanel = _WatchOverlayPanel.none;
        _pipHovering = false;
        _viewModel.setWatchPartyPanelOpen(false);
      }
    });
  }

  WatchViewModel _createViewModel() {
    return WatchViewModel(
      slug: widget.slug,
      initialEpisodeId: widget.episodeId,
      offlineId: widget.offlineId,
      initialPartyCode: widget.initialPartyCode,
      initialResumeSeconds: widget.initialResumeSeconds,
      initialSourceId: widget.initialSourceId,
      catalogRepository: widget.catalogRepository,
      playbackRepository: widget.playbackRepository,
      offlineRepository: widget.offlineRepository,
      authSession: widget.authSession,
      windowControl: widget.windowControl,
      playerEngine: widget.playerEngineFactory(),
      settingsRepository: widget.settingsRepository,
      profileRepository: widget.profileRepository,
      reviewRepository: widget.reviewRepository,
      commercialRepository: widget.commercialRepository,
      watchPartyRepository: widget.watchPartyRepository,
      coinRepository: widget.coinRepository,
      activityBus: widget.activityBus,
      realtimeEventsService: widget.realtimeEventsService,
    );
  }

  @override
  void didUpdateWidget(covariant WatchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.windowControl != oldWidget.windowControl) {
      _detachWindowControlListeners(oldWidget.windowControl);
      _attachWindowControlListeners(widget.windowControl);
    }
    if (widget.slug != oldWidget.slug ||
        widget.episodeId != oldWidget.episodeId ||
        widget.offlineId != oldWidget.offlineId) {
      final outgoing = _viewModel;
      outgoing.remoteStopRequestedNotifier
          .removeListener(_onRemoteStopRequested);
      outgoing.prepareForSwitchOut();
      unawaited(
        outgoing.flushProgressBeforeExit().whenComplete(outgoing.dispose),
      );
      _activePanel = _WatchOverlayPanel.none;
      _episodeFilter = '';
      _selectedEpisodeRangeIndex = 0;
      _episodesHubExpanded = false;
      _episodesFilterExpanded = false;
      _synopsisExpanded = false;
      _allowImmediatePop = false;
      _hasPopped = false;
      _didFlushOnExit = false;
      _isFlushingOnExit = false;
      _openModalDialogCount = 0;
      _lastPartyMessageCount = 0;
      _longPressSpeedActiveNotifier.value = false;
      _horizontalSeekPreviewNotifier.value = null;
      _cancelTvScrub();
      _canvasDragMode = _CanvasDragMode.none;
      _horizontalSeekTarget = null;
      _videoSurfaceKey = GlobalKey();
      _viewModel = _createViewModel()..initialize();
      _viewModel.remoteStopRequestedNotifier
          .addListener(_onRemoteStopRequested);
    } else {
      if (widget.initialPartyCode != oldWidget.initialPartyCode) {
        final code = widget.initialPartyCode?.trim().toUpperCase();
        if (code != null &&
            code.isNotEmpty &&
            _viewModel.watchPartyRoom?.code != code) {
          unawaited(_viewModel.joinWatchParty(code: code));
        }
      }
      final nextSourceId = widget.initialSourceId?.trim();
      final sourceChanged =
          widget.initialSourceId != oldWidget.initialSourceId &&
              nextSourceId != null &&
              nextSourceId.isNotEmpty &&
              nextSourceId != _viewModel.selectedSourceId;
      final nextResume = widget.initialResumeSeconds;
      final resumeChanged =
          widget.initialResumeSeconds != oldWidget.initialResumeSeconds &&
              nextResume != null &&
              nextResume > 0;
      if (sourceChanged) {
        unawaited(
          _viewModel.switchServer(nextSourceId).then((_) {
            if (mounted && resumeChanged) {
              unawaited(_viewModel.seekTo(Duration(seconds: nextResume)));
            }
          }),
        );
      } else if (resumeChanged) {
        unawaited(_viewModel.seekTo(Duration(seconds: nextResume)));
      }
    }
  }

  @override
  void dispose() {
    _detachWindowControlListeners(widget.windowControl);
    if (widget.windowControl.isInPictureInPicture.value) {
      unawaited(
        widget.windowControl.exitPictureInPicture().catchError((_) => false),
      );
    }
    _viewModel.remoteStopRequestedNotifier
        .removeListener(_onRemoteStopRequested);
    _centerFlashTimer?.cancel();
    _tvScrubCommitTimer?.cancel();
    _centerFlashIconNotifier.dispose();
    _longPressSpeedActiveNotifier.dispose();
    _horizontalSeekPreviewNotifier.dispose();
    _tvScrubTargetNotifier.dispose();
    _playerFocusNode.dispose();
    _panelFocusScopeNode.dispose();
    _scrubberFocusNode.dispose();
    _hubScrollController.dispose();
    _partyChatScrollController.dispose();
    _partyCodeController.dispose();
    _partyChatController.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  bool get _isTouchPlatform => PlatformInfo.isTouchDevice;

  String _primaryTitle() {
    if (_viewModel.offlineRecord != null) {
      return _viewModel.offlineRecord!.titleName;
    }
    return _viewModel.detail?.title ?? 'Trình phát';
  }

  String? _secondarySubtitle() {
    final offline = _viewModel.offlineRecord;
    if (offline != null) {
      return offline.episodeTitle.trim().isNotEmpty
          ? offline.episodeTitle.trim()
          : null;
    }
    final episodesCount = _viewModel.detail?.allEpisodes.length ?? 0;
    final episode = _viewModel.currentEpisode;
    if (episode == null) return null;

    final genericLabel = 'Tập ${episode.episodeNumber}';
    final epTitle = episode.title.trim();
    final hasMeaningfulTitle = epTitle.isNotEmpty &&
        epTitle.toLowerCase() != genericLabel.toLowerCase() &&
        epTitle.toLowerCase() != 'full';

    if (episodesCount <= 1 && !hasMeaningfulTitle) {
      return null;
    }
    if (hasMeaningfulTitle) {
      return '$genericLabel · $epTitle';
    }
    return genericLabel;
  }

  Future<void> _flushOnceBeforeExit() async {
    if (_didFlushOnExit || _isFlushingOnExit) return;
    _didFlushOnExit = true;
    _isFlushingOnExit = true;
    try {
      await _viewModel.flushProgressBeforeExit();
    } finally {
      _isFlushingOnExit = false;
    }
  }

  Future<void> _handleBack() async {
    if (_activePanel != _WatchOverlayPanel.none) {
      _closePanel();
      return;
    }
    if (_viewModel.isFullscreen && !PlatformInfo.isAndroidTv) {
      _viewModel.toggleFullscreen();
      return;
    }
    if (_isFlushingOnExit || _hasPopped) return;
    await _flushOnceBeforeExit();
    if (!mounted || _hasPopped || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _hasPopped = true;
    setState(() => _allowImmediatePop = true);
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  Future<void> _handleSystemPopInvoked(bool didPop, Object? _) async {
    if (didPop) {
      if (!_didFlushOnExit) {
        unawaited(_flushOnceBeforeExit());
      }
      return;
    }
    if (_activePanel != _WatchOverlayPanel.none) {
      _closePanel();
      return;
    }
    if (_viewModel.isFullscreen && !PlatformInfo.isAndroidTv) {
      _viewModel.toggleFullscreen();
      return;
    }
    if (_isFlushingOnExit || _hasPopped) return;
    await _flushOnceBeforeExit();
    if (!mounted || _hasPopped || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _hasPopped = true;
    setState(() => _allowImmediatePop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (context.canPop()) {
        context.pop();
      } else {
        context.go('/');
      }
    });
  }

  void _incrementModalGuard() {
    if (mounted) {
      setState(() => _openModalDialogCount += 1);
    } else {
      _openModalDialogCount += 1;
    }
  }

  void _decrementModalGuard() {
    if (mounted) {
      setState(() {
        _openModalDialogCount = math.max(0, _openModalDialogCount - 1);
      });
    } else {
      _openModalDialogCount = math.max(0, _openModalDialogCount - 1);
    }
  }

  Future<void> _runWithModalGuard(Future<void> Function() action) async {
    _incrementModalGuard();
    try {
      await action();
    } finally {
      _decrementModalGuard();
    }
  }

  bool _isPanelAllowed(_WatchOverlayPanel panel, PlaybackCapabilities caps) {
    return switch (panel) {
      _WatchOverlayPanel.none => true,
      _WatchOverlayPanel.episodes => true,
      _WatchOverlayPanel.community => _viewModel.offlineRecord == null,
      _WatchOverlayPanel.watchParty =>
        _viewModel.offlineRecord == null &&
            widget.watchPartyRepository != null &&
            caps.supportsWatchParty,
      _WatchOverlayPanel.subtitles => caps.supportsSubtitles,
      _WatchOverlayPanel.aiDub => caps.supportsAiDubbing,
      _WatchOverlayPanel.settings => caps.supportsNativeControls,
    };
  }

  void _scrollPartyChatToBottom({bool animate = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_partyChatScrollController.hasClients) return;
      final maxExtent = _partyChatScrollController.position.maxScrollExtent;
      if (!animate || AppMotion.isReduced(context)) {
        _partyChatScrollController.jumpTo(maxExtent);
      } else {
        _partyChatScrollController.animateTo(
          maxExtent,
          duration: AppMotion.fast,
          curve: AppMotion.easeOut,
        );
      }
    });
  }

  void _togglePanel(_WatchOverlayPanel panel) {
    if (!_isPanelAllowed(panel, _viewModel.capabilities)) return;
    _viewModel.onUserInteraction();
    final opening = _activePanel != panel;
    final nextPanel = opening ? panel : _WatchOverlayPanel.none;
    setState(() {
      _activePanel = nextPanel;
    });
    _viewModel.setWatchPartyPanelOpen(
      nextPanel == _WatchOverlayPanel.watchParty,
    );
    if (nextPanel == _WatchOverlayPanel.watchParty) {
      _lastPartyMessageCount = _viewModel.watchPartyMessages.length;
      _scrollPartyChatToBottom(animate: false);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (opening && _activePanel != _WatchOverlayPanel.none) {
        _panelFocusScopeNode.requestFocus();
      } else {
        _playerFocusNode.requestFocus();
      }
    });
  }

  void _closePanel() {
    if (_activePanel == _WatchOverlayPanel.none) return;
    _viewModel.onUserInteraction();
    setState(() => _activePanel = _WatchOverlayPanel.none);
    _viewModel.setWatchPartyPanelOpen(false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _playerFocusNode.requestFocus();
    });
  }

  Future<void> _openHandoffSheet() async {
    _viewModel.onUserInteraction();
    await _runWithModalGuard(() async {
      await showWatchHandoffSheet(context, viewModel: _viewModel);
    });
  }

  Future<void> _showSaveMomentDialog() async {
    _viewModel.onUserInteraction();
    final posSec = _viewModel.playerSnapshot.position.inSeconds;
    final noteController = TextEditingController();
    try {
      await _runWithModalGuard(() async {
        final confirmed = await showAppDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Row(
              children: [
                const Icon(
                  Icons.bookmark_add_rounded,
                  size: 20,
                  color: AppTheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Ghim khoảnh khắc · ${formatDurationShort(posSec)}',
                    style: const TextStyle(fontSize: 16),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 360,
              child: TextField(
                controller: noteController,
                autofocus: true,
                maxLength: 120,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => Navigator.of(dialogContext).pop(true),
                decoration: const InputDecoration(
                  hintText: 'Thêm ghi chú (không bắt buộc)...',
                  isDense: true,
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Hủy'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Lưu khoảnh khắc'),
              ),
            ],
          ),
        );
        if (confirmed == true && mounted) {
          await _viewModel.captureAndSaveMoment(
            note: noteController.text,
            positionSeconds: posSec,
          );
        }
      });
    } finally {
      noteController.dispose();
    }
  }

  void _showCenterFlash(IconData icon) {
    if (!mounted) return;
    _centerFlashTimer?.cancel();
    _centerFlashIconNotifier.value = icon;
    _centerFlashTimer = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      _centerFlashIconNotifier.value = null;
    });
  }

  Future<void> _onDesktopCanvasTap() async {
    final willPlay = !_viewModel.playerSnapshot.isPlaying;
    await _viewModel.togglePlayPause();
    _showCenterFlash(willPlay ? Icons.play_arrow_rounded : Icons.pause_rounded);
  }

  Future<void> _showShortcutsDialog() async {
    await _runWithModalGuard(() async {
      await showAppDialog<void>(
        context: context,
        builder: (context) {
          const shortcuts = [
            ('Space / K', 'Phát hoặc tạm dừng'),
            ('← / J', 'Tua lại 10 giây'),
            ('→ / L', 'Tua tới 10 giây'),
            ('↑ / ↓', 'Tăng / giảm âm lượng'),
            ('0 – 9', 'Nhảy tới 0% – 90% thời lượng'),
            ('M', 'Tắt / bật tiếng'),
            ('F', 'Bật / tắt toàn màn hình'),
            ('P', 'Bật / tắt cửa sổ nổi'),
            ('E', 'Mở / đóng danh sách tập'),
            ('C', 'Mở / đóng bình luận & đánh giá'),
            ('N', 'Chuyển tập tiếp theo'),
            ('[ / ]', 'Chỉnh trễ phụ đề ±0.1 giây'),
            (', / .', 'Lùi / tiến từng khung hình khi tạm dừng'),
            ('I / O', 'Đặt điểm A / điểm B cho vòng lặp A-B'),
            ('Esc', 'Đóng bảng nổi / thoát toàn màn hình'),
            ('? / Ctrl+/', 'Mở bảng phím tắt'),
          ];

          return AlertDialog(
            title: const Text('Phím tắt trình phát'),
            content: SizedBox(
              width: 380,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final item in shortcuts)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.surfaceElevated,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: AppTheme.borderSubtle,
                                ),
                              ),
                              child: Text(
                                item.$1,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.primary,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(child: Text(item.$2)),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Đóng'),
              ),
            ],
          );
        },
      );
    });
  }

  Future<void> _showExternalSubtitleDialog({bool autoEnableDub = false}) async {
    await _runWithModalGuard(() async {
      await showAppDialog<void>(
        context: context,
        builder: (_) => _ExternalSubtitleImportDialog(
          viewModel: _viewModel,
          autoEnableDub: autoEnableDub,
        ),
      );
    });
  }

  Future<void> _showTranscriptSearchDialog() async {
    await _runWithModalGuard(() async {
      await showAppDialog<void>(
        context: context,
        builder: (_) => _TranscriptSearchDialog(viewModel: _viewModel),
      );
    });
  }

  Future<void> _showStoryBibleDialog() async {
    await _runWithModalGuard(() async {
      await showAppDialog<void>(
        context: context,
        builder: (_) => _StoryBibleDialog(viewModel: _viewModel),
      );
    });
  }

  Future<void> _showSkipMarkersDialog() async {
    await _runWithModalGuard(() async {
      await showAppDialog<void>(
        context: context,
        builder: (_) => _SkipMarkersDialog(viewModel: _viewModel),
      );
    });
  }

  String _buildWatchPartyInviteUrl(String roomCode) {
    final encodedSlug = Uri.encodeComponent(widget.slug);
    final encodedCode = Uri.encodeQueryComponent(roomCode.trim().toUpperCase());
    if (PlatformInfo.isWeb) {
      return '${Uri.base.origin}/watch/$encodedSlug?party=$encodedCode';
    }
    return 'movieplatform://watch/$encodedSlug?party=$encodedCode';
  }

  String _formatSubtitleDelay(double delaySeconds) {
    if (delaySeconds.abs() < 0.05) return '0.0s';
    final prefix = delaySeconds > 0 ? '+' : '';
    return '$prefix${delaySeconds.toStringAsFixed(1)}s';
  }

  Widget _buildCinemaLoadingOverlay(BuildContext context) {
    final isInitialLoad = _viewModel.isLoading;
    final rawBackdrop = _viewModel.detail?.backdropUrl ??
        _viewModel.detail?.posterUrl ??
        _viewModel.offlineRecord?.posterUrl;
    final backdropUrl = isInitialLoad
        ? resolveDisplayImageUrl(
            rawBackdrop,
            apiBaseUrl: widget.authSession.apiBaseUrl,
            maxWidth: kIsWeb ? 1280 : null,
            fit: kIsWeb ? 'inside' : null,
          )
        : null;

    return Stack(
      key: ValueKey('cinema-loading-$isInitialLoad'),
      fit: StackFit.expand,
      children: [
        if (backdropUrl != null) ...[
          FadeInNetworkImage(
            url: backdropUrl,
            fit: BoxFit.cover,
            cacheWidth: kIsWeb ? null : 1280,
            filterQuality: FilterQuality.low,
            errorBuilder: (_, _, _) => const ColoredBox(color: Colors.black),
          ),
          const ColoredBox(color: Color(0xBA000000)),
        ] else
          ColoredBox(
            color: isInitialLoad
                ? const Color(0xCC000000)
                : const Color(0x55000000),
          ),
        Center(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xB80C1018),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white12),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 20,
                vertical: 14,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 28,
                    height: 28,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      color: AppTheme.primary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    isInitialLoad ? 'Đang tải phim...' : 'Đang đệm video...',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildSharedStageOverlays(
    BuildContext context, {
    required PlaybackCapabilities capabilities,
    required bool hasMultipleEpisodes,
  }) {
    final snapshot = _viewModel.playerSnapshot;
    final showBuffering =
        capabilities.supportsNativeControls && snapshot.isBuffering;
    final showNativeError =
        capabilities.supportsNativeControls && snapshot.status == PlayerStatus.error;

    return [
      Positioned.fill(
        child: IgnorePointer(
          child: AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 200),
            child: (_viewModel.isLoading || showBuffering) &&
                    _viewModel.errorMessage == null &&
                    _viewModel.activeAdSlot == null &&
                    !showNativeError
                ? _buildCinemaLoadingOverlay(context)
                : const SizedBox.shrink(
                    key: ValueKey('cinema-loading-idle'),
                  ),
          ),
        ),
      ),
      if (_viewModel.errorMessage != null || showNativeError)
        Container(
          color: Colors.black.withValues(alpha: 0.78),
          padding: const EdgeInsets.all(16),
          child: Center(
            child: SingleChildScrollView(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      size: 36,
                      color: Colors.redAccent,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _viewModel.errorMessage ??
                          snapshot.errorMessage ??
                          'Không thể phát video.',
                      textAlign: TextAlign.center,
                    ),
                    if (_viewModel.concurrentLimitReached &&
                        _viewModel.activeConcurrentSessions.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'Thiết bị đang phát:',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            for (final active in _viewModel
                                .activeConcurrentSessions
                                .take(3))
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2),
                                child: Row(
                                  children: [
                                    const Icon(
                                      Icons.devices_rounded,
                                      size: 14,
                                      color: AppTheme.primary,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        active.title.isNotEmpty
                                            ? '${active.deviceName} · ${active.title}'
                                            : active.deviceName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          color: AppTheme.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        if (_viewModel.concurrentLimitReached)
                          FilledButton.icon(
                            onPressed: _viewModel.isTakingOverSession
                                ? null
                                : _viewModel.takeoverAndRetryPlayback,
                            icon: _viewModel.isTakingOverSession
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.swap_horiz_rounded, size: 18),
                            label: Text(
                              _viewModel.isTakingOverSession
                                  ? 'Đang chuyển phiên...'
                                  : 'Ngắt thiết bị khác & xem ngay',
                            ),
                          ),
                        FilledButton.tonalIcon(
                          onPressed: _viewModel.retryCurrentPlayback,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Thử lại'),
                        ),
                        if (!_viewModel.concurrentLimitReached)
                          OutlinedButton.icon(
                            onPressed: _viewModel.availableSources.length > 1
                                ? _showSourceSwitcherDialog
                                : null,
                            icon: const Icon(Icons.dns_outlined, size: 18),
                            label: const Text('Đổi máy chủ'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      if (_viewModel.kidsRestrictedMessage != null && !_viewModel.isLoading)
        Container(
          color: Colors.black.withValues(alpha: 0.9),
          padding: const EdgeInsets.all(24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.shield_outlined,
                    size: 48,
                    color: AppTheme.primary,
                  ),
                  const SizedBox(height: 14),
                  Text(
                    _viewModel.kidsRestrictedMessage!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _handleBack,
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    label: const Text('Quay lại'),
                  ),
                ],
              ),
            ),
          ),
        ),
      if (_viewModel.lockedEpisodeDetails != null && !_viewModel.isLoading)
        _EpisodeUnlockGateOverlay(
          details: _viewModel.lockedEpisodeDetails!,
          currentBalance: _viewModel.coinBalance ??
              _viewModel.lockedEpisodeDetails!.currentBalance,
          isUnlockingWithCoins: _viewModel.isUnlockingWithCoins,
          isStartingAd: _viewModel.isStartingUnlockAd,
          isClaimingAd: _viewModel.isClaimingUnlockAd,
          activeAdSession: _viewModel.activeUnlockAdSession,
          adCountdownSeconds: _viewModel.adCountdownSeconds,
          errorMessage: _viewModel.unlockErrorMessage,
          hasMultipleEpisodes: hasMultipleEpisodes,
          onUnlockWithCoins: _viewModel.unlockCurrentEpisodeWithCoins,
          onStartRewardAd: _viewModel.startRewardAdForUnlock,
          onCompleteRewardAd: _viewModel.completeRewardAdForUnlock,
          onCancelRewardAd: _viewModel.cancelRewardAdForUnlock,
          onOpenPlans: () => _runWithModalGuard(() async {
            await context.push('/plans');
            if (mounted) {
              await _viewModel.refreshEntitlementAndUnlocks();
            }
          }),
          onOpenEpisodes: () => _togglePanel(_WatchOverlayPanel.episodes),
        ),
      if (_viewModel.activeAdSlot != null)
        RepaintBoundary(
          child: ValueListenableBuilder<int>(
            valueListenable: _viewModel.adSecondsRemainingNotifier,
            builder: (context, secondsRemaining, _) {
              final slot = _viewModel.activeAdSlot;
              if (slot == null) return const SizedBox.shrink();
              return _PreRollAdOverlay(
                slot: slot,
                secondsRemaining: secondsRemaining,
                canSkip: _viewModel.canSkipAd,
                skipRemainingSeconds: math.max(
                  0,
                  slot.skipAfterSeconds - _viewModel.adElapsedSeconds,
                ),
                onVisible: _viewModel.startPreRollAdCountdown,
                onSkip: _viewModel.skipAd,
                onTapAd: () async {
                  final url = _viewModel.recordAdClick();
                  if (url != null && url.isNotEmpty) {
                    final uri = Uri.tryParse(url);
                    if (uri != null) {
                      await launchUrl(
                        uri,
                        mode: LaunchMode.externalApplication,
                      );
                    }
                  }
                },
              );
            },
          ),
        ),
    ];
  }

  Widget _buildEmbedPlayerCanvas(
    BuildContext context,
    Size screenSize,
    PlaybackCapabilities capabilities,
  ) {
    final embedUrl = _viewModel.activeEmbedUrl;
    final effectivePanel = _isPanelAllowed(_activePanel, capabilities)
        ? _activePanel
        : _WatchOverlayPanel.none;
    final hasPanelOpen = effectivePanel != _WatchOverlayPanel.none;
    final hideNativeWebView = hasPanelOpen ||
        _isModalDialogOpen ||
        _viewModel.isLoading ||
        _viewModel.errorMessage != null ||
        _viewModel.lockedEpisodeDetails != null ||
        _viewModel.activeAdSlot != null;
    final episodeCount = _viewModel.detail?.allEpisodes.length ?? 0;
    final hasMultipleEpisodes = episodeCount > 1;

    return ColoredBox(
      color: Colors.black,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DockedEmbedTopBar(
            title: _primaryTitle(),
            subtitle: _secondarySubtitle(),
            sources: _viewModel.availableSources,
            selectedSourceId: _viewModel.selectedSourceId,
            hasEpisodes: hasMultipleEpisodes,
            currentEpisodeNumber: _viewModel.currentEpisode?.episodeNumber,
            totalEpisodes: episodeCount,
            isEpisodesOpen: effectivePanel == _WatchOverlayPanel.episodes,
            hasNextEpisode: _viewModel.hasNextEpisode,
            hasCommunity: _viewModel.offlineRecord == null,
            isCommunityOpen: effectivePanel == _WatchOverlayPanel.community,
            communityCount: _viewModel.episodeCommentsResponse?.total ?? 0,
            isDesktop: !_isTouchPlatform && !PlatformInfo.isWeb,
            isAlwaysOnTop: _viewModel.isAlwaysOnTop,
            isFullscreen: _viewModel.isFullscreen,
            onBack: _handleBack,
            onSourceMenuOpened: _incrementModalGuard,
            onSourceMenuCanceled: _decrementModalGuard,
            onSourceChanged: (sourceId) {
              _decrementModalGuard();
              _viewModel.switchServer(sourceId);
            },
            onToggleEpisodes: () => _togglePanel(_WatchOverlayPanel.episodes),
            onNextEpisode: _viewModel.playNextEpisode,
            onToggleCommunity: () => _togglePanel(_WatchOverlayPanel.community),
            onToggleAlwaysOnTop: _viewModel.toggleAlwaysOnTop,
            onToggleFullscreen: _viewModel.toggleFullscreen,
          ),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (PlatformInfo.isWeb)
                  RepaintBoundary(
                    child: _viewModel.playerEngine.buildVideoView(
                      key: _videoSurfaceKey,
                      fit: _viewModel.fitMode.boxFit,
                      subtitleStyle: _viewModel.subtitleStyle,
                    ),
                  )
                else if (embedUrl != null)
                  InlineEmbedPlayer(
                    embedUrl: embedUrl,
                    directFallbackUrl:
                        _viewModel.activeDirectEmbedFallbackUrl ??
                            _viewModel.activeSession?.directManifestUrl,
                    hidden: hideNativeWebView,
                    onOpenExternal: null,
                  ),
                ..._buildSharedStageOverlays(
                  context,
                  capabilities: capabilities,
                  hasMultipleEpisodes: hasMultipleEpisodes,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatSignedDeltaSeconds(int deltaSeconds) {
    final sign = deltaSeconds >= 0 ? '+' : '-';
    final absDelta = deltaSeconds.abs();
    final deltaMins = (absDelta ~/ 60).toString().padLeft(2, '0');
    final deltaSecs = (absDelta % 60).toString().padLeft(2, '0');
    return '$sign$deltaMins:$deltaSecs';
  }

  void _stepTvScrub(int deltaSeconds) {
    final total = _viewModel.playerSnapshot.duration;
    if (total <= Duration.zero) return;
    if (_tvScrubTargetNotifier.value == null) {
      _tvScrubOriginPosition = _viewModel.playerSnapshot.position;
    }
    final base = _tvScrubTargetNotifier.value ?? _tvScrubOriginPosition;
    final rawMs = base.inMilliseconds + deltaSeconds * 1000;
    final clampedMs = rawMs.clamp(0, total.inMilliseconds);
    _tvScrubTargetNotifier.value = Duration(milliseconds: clampedMs);
    _tvScrubCommitTimer?.cancel();
    _tvScrubCommitTimer = Timer(
      const Duration(milliseconds: 350),
      _commitTvScrub,
    );
  }

  void _commitTvScrub() {
    _tvScrubCommitTimer?.cancel();
    _tvScrubCommitTimer = null;
    final target = _tvScrubTargetNotifier.value;
    if (target == null) return;
    _tvScrubTargetNotifier.value = null;
    unawaited(_viewModel.seekTo(target));
  }

  void _cancelTvScrub() {
    _tvScrubCommitTimer?.cancel();
    _tvScrubCommitTimer = null;
    if (_tvScrubTargetNotifier.value != null) {
      _tvScrubTargetNotifier.value = null;
    }
  }

  void _startLongPressSpeed() {
    if (_viewModel.isTouchLocked ||
        !_viewModel.capabilities.supportsNativeControls ||
        _viewModel.activeAdSlot != null ||
        _viewModel.lockedEpisodeDetails != null) {
      return;
    }
    _longPressSpeedActiveNotifier.value = true;
    unawaited(_viewModel.setTemporarySpeed(2.0));
  }

  void _endLongPressSpeed() {
    if (!_longPressSpeedActiveNotifier.value) return;
    _longPressSpeedActiveNotifier.value = false;
    unawaited(_viewModel.clearTemporarySpeed());
  }

  void _handleCanvasPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (_isTouchPlatform ||
        !_viewModel.isFullscreen ||
        _activePanel != _WatchOverlayPanel.none ||
        _viewModel.isTouchLocked ||
        !_viewModel.capabilities.supportsNativeControls ||
        _viewModel.activeAdSlot != null ||
        _viewModel.lockedEpisodeDetails != null) {
      return;
    }
    if (event.scrollDelta.dy.abs() < 0.1) return;
    final delta = event.scrollDelta.dy < 0 ? 0.05 : -0.05;
    unawaited(_viewModel.adjustVolumeByDelta(delta));
  }

  String? _resolveAudioOnlyPosterUrl({int maxWidth = 420}) {
    final rawPoster = _viewModel.offlineRecord?.posterUrl ??
        _viewModel.detail?.posterUrl ??
        _viewModel.detail?.backdropUrl;
    if (rawPoster == null || rawPoster.trim().isEmpty) return null;
    return resolveDisplayImageUrl(
      rawPoster,
      apiBaseUrl: widget.authSession.apiBaseUrl,
      maxWidth: maxWidth,
    );
  }

  Widget _buildAudioOnlyOverlay({bool compact = false}) {
    return ValueListenableBuilder<bool>(
      valueListenable: _viewModel.audioEqController.audioOnlyNotifier,
      builder: (context, isAudioOnly, _) {
        if (!isAudioOnly) {
          return const SizedBox.shrink();
        }
        return Positioned.fill(
          child: _AudioOnlyBackdrop(
            posterUrl: _resolveAudioOnlyPosterUrl(
              maxWidth: compact ? 240 : 420,
            ),
            title: _primaryTitle(),
            subtitle: _secondarySubtitle(),
            compact: compact,
          ),
        );
      },
    );
  }

  Widget _buildPictureInPictureView(BuildContext context) {
    final videoSurface = RepaintBoundary(
      child: _viewModel.playerEngine.buildVideoView(
        key: _videoSurfaceKey,
        fit: _viewModel.fitMode.boxFit,
        subtitleStyle: _viewModel.subtitleStyle,
      ),
    );
    if (!PlatformInfo.isDesktop) {
      return ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            videoSurface,
            _buildAudioOnlyOverlay(compact: true),
          ],
        ),
      );
    }

    return MouseRegion(
      onEnter: (_) {
        if (!_pipHovering) setState(() => _pipHovering = true);
      },
      onExit: (_) {
        if (_pipHovering) setState(() => _pipHovering = false);
      },
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            videoSurface,
            _buildAudioOnlyOverlay(compact: true),
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) {
                  unawaited(
                    widget.windowControl
                        .startWindowDrag()
                        .catchError((_) => false),
                  );
                },
                onDoubleTap: () {
                  unawaited(
                    widget.windowControl
                        .exitPictureInPicture()
                        .catchError((_) => false),
                  );
                },
              ),
            ),
            if (_pipHovering)
              Positioned(
                top: 8,
                right: 8,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _GlassCircleButton(
                      tooltip: _viewModel.playerSnapshot.isPlaying
                          ? 'Tạm dừng'
                          : 'Phát',
                      icon: _viewModel.playerSnapshot.isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 18,
                      padding: 6,
                      onPressed: _viewModel.togglePlayPause,
                    ),
                    const SizedBox(width: 6),
                    _GlassCircleButton(
                      tooltip: 'Mở lại cửa sổ lớn',
                      icon: Icons.open_in_full_rounded,
                      size: 18,
                      padding: 6,
                      onPressed: () {
                        unawaited(
                          widget.windowControl
                              .exitPictureInPicture()
                              .catchError((_) => false),
                        );
                      },
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPlayerCanvas(BuildContext context, Size screenSize) {
    final capabilities = _viewModel.capabilities;
    if (!capabilities.supportsNativeControls) {
      return _buildEmbedPlayerCanvas(context, screenSize, capabilities);
    }

    final colors = AppThemeColors.of(context);
    final snapshot = _viewModel.playerSnapshot;
    final isFullscreen = _viewModel.isFullscreen;
    final isTouch = _isTouchPlatform;
    final effectivePanel = _isPanelAllowed(_activePanel, capabilities)
        ? _activePanel
        : _WatchOverlayPanel.none;
    final hasPanelOpen = effectivePanel != _WatchOverlayPanel.none;
    final episodeCount = _viewModel.detail?.allEpisodes.length ?? 0;
    final hasMultipleEpisodes = episodeCount > 1;

    return Listener(
      onPointerSignal: _handleCanvasPointerSignal,
      child: ValueListenableBuilder<bool>(
        valueListenable: _viewModel.showControlsNotifier,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return Container(
              color: Colors.black,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: ExcludeFocus(
                      excluding: hasPanelOpen,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          RepaintBoundary(
                            child: _viewModel.playerEngine.buildVideoView(
                              key: _videoSurfaceKey,
                              fit: _viewModel.fitMode.boxFit,
                              subtitleStyle: _viewModel.subtitleStyle,
                            ),
                          ),
                          _buildAudioOnlyOverlay(),
                          if (capabilities.supportsSubtitles)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: _DualSubtitleOverlay(
                                  secondaryTextListenable:
                                      _viewModel.secondarySubtitleTextNotifier,
                                  primaryTextListenable:
                                      _viewModel.primarySubtitleTextNotifier,
                                  showControlsListenable:
                                      _viewModel.showControlsNotifier,
                                  isHudPinned: _viewModel.isHudPinned,
                                  isTouchLocked: _viewModel.isTouchLocked,
                                  hasPrimaryTrack:
                                      _viewModel.selectedSubtitle != null &&
                                          _viewModel.subtitlesEnabled,
                                  style: _viewModel.subtitleStyle,
                                  secondaryScale:
                                      _viewModel.secondarySubtitleScale,
                                  secondaryColorHex:
                                      _viewModel.secondarySubtitleColorHex,
                                ),
                              ),
                            ),
                          if (capabilities.supportsAiDubbing &&
                              _viewModel.isAiDubbingEnabled &&
                              _viewModel.multiSpeakerDubbing)
                            Positioned(
                              top: 64,
                              right: 16,
                              child: IgnorePointer(
                                child: _AiDubLiveSpeakerOverlay(
                                  speakerListenable:
                                      _viewModel.aiDubActiveSpeakerNotifier,
                                ),
                              ),
                            ),
                          if (_viewModel.watchPartyRoom != null)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: _WatchPartyFloatingReactionsOverlay(
                                  reactionsListenable:
                                      _viewModel.watchPartyReactionsNotifier,
                                ),
                              ),
                            ),
                if (capabilities.supportsNativeControls)
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: isTouch
                          ? _viewModel.toggleControlsVisibility
                          : _onDesktopCanvasTap,
                      onDoubleTapDown: (details) {
                        _doubleTapPosition = details.localPosition;
                      },
                      onDoubleTap: _viewModel.isTouchLocked
                          ? null
                          : isTouch
                              ? () {
                                  final dx =
                                      _doubleTapPosition?.dx ??
                                      constraints.maxWidth / 2;
                                  final isLeftHalf = dx < constraints.maxWidth / 2;
                                  _viewModel.seekBySeconds(isLeftHalf ? -10 : 10);
                                }
                              : _viewModel.toggleFullscreen,
                      onLongPressStart: _viewModel.isTouchLocked
                          ? null
                          : (_) => _startLongPressSpeed(),
                      onLongPressEnd: _viewModel.isTouchLocked
                          ? null
                          : (_) => _endLongPressSpeed(),
                      onLongPressCancel: _endLongPressSpeed,
                      onScaleStart: _viewModel.isTouchLocked
                          ? null
                          : (details) {
                              if (_longPressSpeedActiveNotifier.value) {
                                _canvasDragMode = _CanvasDragMode.none;
                                return;
                              }
                              _scaleStartFocalPoint = details.localFocalPoint;
                              _dragStartOriginX = details.localFocalPoint.dx;
                              _pinchTriggered = false;
                              _horizontalSeekStartPosition =
                                  _viewModel.playerSnapshot.position;
                              _horizontalSeekTarget = null;
                              _canvasDragMode = details.pointerCount >= 2
                                  ? _CanvasDragMode.pinchZoom
                                  : _CanvasDragMode.none;
                            },
                      onScaleUpdate: _viewModel.isTouchLocked
                          ? null
                          : (details) {
                              if (_longPressSpeedActiveNotifier.value) return;
                              if (details.pointerCount >= 2 ||
                                  _canvasDragMode == _CanvasDragMode.pinchZoom) {
                                if (_canvasDragMode ==
                                    _CanvasDragMode.horizontalSeek) {
                                  _horizontalSeekPreviewNotifier.value = null;
                                  _horizontalSeekTarget = null;
                                }
                                _canvasDragMode = _CanvasDragMode.pinchZoom;
                                if (!_pinchTriggered) {
                                  if (details.scale > 1.18 &&
                                      _viewModel.fitMode != VideoFitMode.cover) {
                                    _pinchTriggered = true;
                                    unawaited(
                                      _viewModel.setFitMode(VideoFitMode.cover),
                                    );
                                    _viewModel.showNotice('Toàn khung');
                                  } else if (details.scale < 0.84 &&
                                      _viewModel.fitMode !=
                                          VideoFitMode.contain) {
                                    _pinchTriggered = true;
                                    unawaited(
                                      _viewModel
                                          .setFitMode(VideoFitMode.contain),
                                    );
                                    _viewModel.showNotice('Vừa khung');
                                  }
                                }
                                return;
                              }

                              if (_canvasDragMode == _CanvasDragMode.none) {
                                final totalDx =
                                    details.localFocalPoint.dx -
                                    _scaleStartFocalPoint.dx;
                                final totalDy =
                                    details.localFocalPoint.dy -
                                    _scaleStartFocalPoint.dy;
                                if (totalDx.abs() < 14 && totalDy.abs() < 14) {
                                  return;
                                }
                                if (totalDx.abs() >= totalDy.abs() * 1.15) {
                                  if (_viewModel.playerSnapshot.duration >
                                      Duration.zero) {
                                    _canvasDragMode =
                                        _CanvasDragMode.horizontalSeek;
                                  }
                                } else if (isTouch) {
                                  _canvasDragMode =
                                      _dragStartOriginX <
                                              constraints.maxWidth / 2
                                          ? _CanvasDragMode.verticalBrightness
                                          : _CanvasDragMode.verticalVolume;
                                }
                              }

                              if (_canvasDragMode ==
                                  _CanvasDragMode.verticalBrightness) {
                                final delta = -details.focalPointDelta.dy / 220.0;
                                if (delta.abs() >= 0.002) {
                                  _viewModel.adjustBrightnessByDelta(delta);
                                }
                              } else if (_canvasDragMode ==
                                  _CanvasDragMode.verticalVolume) {
                                final delta = -details.focalPointDelta.dy / 220.0;
                                if (delta.abs() >= 0.002) {
                                  _viewModel.adjustVolumeByDelta(delta);
                                }
                              } else if (_canvasDragMode ==
                                  _CanvasDragMode.horizontalSeek) {
                                final totalSec =
                                    _viewModel.playerSnapshot.duration.inSeconds;
                                if (totalSec <= 0) return;
                                final totalDx =
                                    details.localFocalPoint.dx -
                                    _scaleStartFocalPoint.dx;
                                final spanSec = math
                                    .min(180.0, math.max(60.0, totalSec * 0.25));
                                final rawDelta =
                                    ((totalDx /
                                                math.max(
                                                  240.0,
                                                  constraints.maxWidth,
                                                )) *
                                            spanSec)
                                        .round();
                                final startSec =
                                    _horizontalSeekStartPosition.inSeconds;
                                final targetSec =
                                    (startSec + rawDelta).clamp(0, totalSec);
                                final clampedDelta = targetSec - startSec;
                                final targetDuration = Duration(
                                  seconds: targetSec,
                                );
                                _horizontalSeekTarget = targetDuration;
                                _horizontalSeekPreviewNotifier.value = (
                                  target: targetDuration,
                                  deltaSeconds: clampedDelta,
                                );
                              }
                            },
                      onScaleEnd: _viewModel.isTouchLocked
                          ? null
                          : (_) {
                              final target = _horizontalSeekTarget;
                              final wasSeek =
                                  _canvasDragMode ==
                                  _CanvasDragMode.horizontalSeek;
                              _canvasDragMode = _CanvasDragMode.none;
                              _horizontalSeekTarget = null;
                              _horizontalSeekPreviewNotifier.value = null;
                              _pinchTriggered = false;
                              if (wasSeek && target != null) {
                                unawaited(_viewModel.seekTo(target));
                              }
                            },
                      child: const SizedBox.expand(),
                    ),
                  ),
                ValueListenableBuilder<bool>(
                  valueListenable:
                      _viewModel.audioEqController.audioOnlyNotifier,
                  builder: (context, isAudioOnly, _) {
                    if (!isAudioOnly) return const SizedBox.shrink();
                    return Align(
                      alignment: const Alignment(0, 0.36),
                      child: FilledButton.tonalIcon(
                        onPressed: () => _viewModel.setAudioOnlyMode(false),
                        icon: const Icon(Icons.videocam_rounded, size: 18),
                        label: const Text('Bật lại hình ảnh'),
                      ),
                    );
                  },
                ),
                Center(
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _viewModel.showControlsNotifier,
                    builder: (context, _, _) {
                      final showHud =
                          _viewModel.areControlsVisible || hasPanelOpen;
                      return AnimatedSwitcher(
                        duration: AppMotion.duration(context, AppMotion.fast),
                        switchInCurve: AppMotion.easeOut,
                        switchOutCurve: Curves.easeOut,
                        transitionBuilder: (child, animation) {
                          if (AppMotion.isReduced(context)) return child;
                          return FadeTransition(
                            opacity: animation,
                            child: ScaleTransition(
                              scale: Tween<double>(begin: 0.9, end: 1.0)
                                  .animate(animation),
                              child: child,
                            ),
                          );
                        },
                        child: (isTouch &&
                                showHud &&
                                capabilities.supportsNativeControls &&
                                !_viewModel.isLoading &&
                                !snapshot.isBuffering &&
                                _viewModel.errorMessage == null &&
                                _viewModel.lockedEpisodeDetails == null &&
                                snapshot.status != PlayerStatus.error &&
                                !_viewModel.isAutoNextCountdownActive)
                            ? Row(
                                key: const ValueKey('touch-center-controls'),
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _GlassCircleButton(
                                    tooltip: 'Tua lại 10 giây',
                                    icon: Icons.replay_10,
                                    size: 26,
                                    padding: 12,
                                    onPressed: () =>
                                        _viewModel.seekBySeconds(-10),
                                  ),
                                  const SizedBox(width: 24),
                                  _GlassCircleButton(
                                    tooltip: snapshot.isPlaying
                                        ? 'Tạm dừng'
                                        : 'Phát',
                                    icon: snapshot.isPlaying
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    iconColor: colors.primary,
                                    size: 34,
                                    padding: 14,
                                    onPressed: _viewModel.togglePlayPause,
                                  ),
                                  const SizedBox(width: 24),
                                  _GlassCircleButton(
                                    tooltip: 'Tua tới 10 giây',
                                    icon: Icons.forward_10,
                                    size: 26,
                                    padding: 12,
                                    onPressed: () =>
                                        _viewModel.seekBySeconds(10),
                                  ),
                                ],
                              )
                            : const SizedBox.shrink(
                                key: ValueKey('touch-center-hidden'),
                              ),
                      );
                    },
                  ),
                ),
                Center(
                  child: IgnorePointer(
                    child: RepaintBoundary(
                      child: ValueListenableBuilder<IconData?>(
                        valueListenable: _centerFlashIconNotifier,
                        builder: (context, flashIcon, _) {
                          return AnimatedSwitcher(
                            duration:
                                AppMotion.duration(context, AppMotion.fast),
                            switchInCurve: AppMotion.easeOut,
                            switchOutCurve: Curves.easeOut,
                            transitionBuilder: (child, animation) {
                              if (AppMotion.isReduced(context)) return child;
                              return FadeTransition(
                                opacity: animation,
                                child: ScaleTransition(
                                  scale: Tween<double>(begin: 0.82, end: 1.0)
                                      .animate(animation),
                                  child: child,
                                ),
                              );
                            },
                            child: flashIcon != null
                                ? Container(
                                    key: ValueKey(flashIcon),
                                    width: 68,
                                    height: 68,
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.black.withValues(alpha: 0.62),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color:
                                            Colors.white.withValues(alpha: 0.2),
                                      ),
                                    ),
                                    child: Icon(
                                      flashIcon,
                                      size: 36,
                                      color: AppTheme.primary,
                                    ),
                                  )
                                : const SizedBox.shrink(
                                    key: ValueKey('flash-off'),
                                  ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
                RepaintBoundary(
                  child: ValueListenableBuilder<({String label, bool isForward})?>(
                    valueListenable: _viewModel.seekFeedbackNotifier,
                    builder: (context, feedback, _) {
                      final isForward = feedback?.isForward ?? true;
                      return Align(
                        alignment: isForward
                            ? const Alignment(0.55, 0)
                            : const Alignment(-0.55, 0),
                        child: IgnorePointer(
                          child: AnimatedSwitcher(
                            duration:
                                AppMotion.duration(context, AppMotion.fast),
                            switchInCurve: AppMotion.easeOut,
                            switchOutCurve: Curves.easeOut,
                            transitionBuilder: (child, animation) {
                              if (AppMotion.isReduced(context)) return child;
                              return FadeTransition(
                                opacity: animation,
                                child: ScaleTransition(
                                  scale: Tween<double>(begin: 0.88, end: 1.0)
                                      .animate(animation),
                                  child: child,
                                ),
                              );
                            },
                            child: feedback != null
                                ? DecoratedBox(
                                    key: ValueKey(feedback.label),
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.black.withValues(alpha: 0.72),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: AppTheme.borderSubtle,
                                      ),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 8,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            feedback.isForward
                                                ? Icons.forward_10
                                                : Icons.replay_10,
                                            color: colors.primary,
                                            size: 20,
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            feedback.label,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w700,
                                              color: AppTheme.textPrimary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(
                                    key: ValueKey('seek-off'),
                                  ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Center(
                  child: IgnorePointer(
                    child: RepaintBoundary(
                      child: ValueListenableBuilder<String?>(
                        valueListenable: _viewModel.gestureFeedbackNotifier,
                        builder: (context, label, _) {
                          return AnimatedSwitcher(
                            duration:
                                AppMotion.duration(context, AppMotion.fast),
                            switchInCurve: AppMotion.easeOut,
                            switchOutCurve: Curves.easeOut,
                            transitionBuilder: (child, animation) {
                              if (AppMotion.isReduced(context)) return child;
                              return FadeTransition(
                                opacity: animation,
                                child: ScaleTransition(
                                  scale: Tween<double>(begin: 0.9, end: 1.0)
                                      .animate(animation),
                                  child: child,
                                ),
                              );
                            },
                            child: label != null
                                ? DecoratedBox(
                                    key: ValueKey(
                                      'gesture-${_viewModel.gestureFeedbackKind?.name}',
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.black.withValues(alpha: 0.78),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: AppTheme.borderSubtle,
                                      ),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                        vertical: 10,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            _viewModel.gestureFeedbackKind ==
                                                    GestureFeedbackKind
                                                        .brightness
                                                ? Icons.brightness_6_outlined
                                                : Icons.volume_up,
                                            color: AppTheme.primary,
                                            size: 20,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            label,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w700,
                                              color: AppTheme.textPrimary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(
                                    key: ValueKey('gesture-off'),
                                  ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 68,
                  left: 16,
                  right: 16,
                  child: IgnorePointer(
                    child: Center(
                      child: RepaintBoundary(
                        child: ValueListenableBuilder<bool>(
                          valueListenable: _longPressSpeedActiveNotifier,
                          builder: (context, isSpeedBoost, _) {
                            if (isSpeedBoost) {
                              return Container(
                                key: const ValueKey('speed-hold-pill'),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.78),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: AppTheme.primary
                                        .withValues(alpha: 0.7),
                                  ),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.fast_forward_rounded,
                                      size: 16,
                                      color: AppTheme.primary,
                                    ),
                                    SizedBox(width: 6),
                                    Text(
                                      'Đang tua 2x',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }
                            return ValueListenableBuilder<String?>(
                              valueListenable: _viewModel.playerNoticeNotifier,
                              builder: (context, notice, _) {
                                return AnimatedSwitcher(
                                  duration: AppMotion.duration(
                                    context,
                                    AppMotion.fast,
                                  ),
                                  switchInCurve: AppMotion.easeOut,
                                  switchOutCurve: Curves.easeOut,
                                  child: notice != null
                                      ? Container(
                                          key: ValueKey(notice),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.black
                                                .withValues(alpha: 0.78),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            border: Border.all(
                                              color: AppTheme.primary
                                                  .withValues(alpha: 0.65),
                                            ),
                                          ),
                                          child: Text(
                                            notice,
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                              color: AppTheme.textPrimary,
                                            ),
                                          ),
                                        )
                                      : const SizedBox.shrink(
                                          key: ValueKey('notice-off'),
                                        ),
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                Center(
                  child: IgnorePointer(
                    child: RepaintBoundary(
                      child: ListenableBuilder(
                        listenable: Listenable.merge([
                          _horizontalSeekPreviewNotifier,
                          _tvScrubTargetNotifier,
                          _viewModel.trickplayCuesNotifier,
                        ]),
                        builder: (context, _) {
                          final swipe = _horizontalSeekPreviewNotifier.value;
                          final tvTarget = _tvScrubTargetNotifier.value;
                          if (swipe == null && tvTarget == null) {
                            return const SizedBox.shrink();
                          }
                          final targetPos = swipe?.target ?? tvTarget!;
                          final deltaSec = swipe != null
                              ? swipe.deltaSeconds
                              : (targetPos.inSeconds -
                                  _tvScrubOriginPosition.inSeconds);
                          return TrickplayPreviewCard(
                            position: targetPos,
                            duration: _viewModel.playerSnapshot.duration,
                            cues: _viewModel.trickplayCues,
                            deltaLabel: _formatSignedDeltaSeconds(deltaSec),
                            imageHeaders: _viewModel.trickplayImageHeaders,
                            previewWidth: 196,
                            highlighted: tvTarget != null,
                          );
                        },
                      ),
                    ),
                  ),
                ),
                if (_viewModel.statsOverlayVisible)
                  Positioned(
                    top: 64,
                    left: 16,
                    child: _PlaybackStatsOverlayCard(
                      statsListenable: _viewModel.playbackStatsNotifier,
                      onClose: () => _viewModel.setStatsOverlayVisible(false),
                    ),
                  ),
                if (_viewModel.watchPartyRoom != null &&
                    !_viewModel.isTouchLocked)
                  Positioned(
                    left: 16,
                    bottom: 96,
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _viewModel.showControlsNotifier,
                      builder: (context, _, _) {
                        final showHud =
                            _viewModel.areControlsVisible || hasPanelOpen;
                        if (!showHud) return const SizedBox.shrink();
                        return _WatchPartyQuickReactionBar(
                          onSendReaction: _viewModel.sendWatchPartyReaction,
                        );
                      },
                    ),
                  ),
                Positioned(
                  right: 18,
                  bottom: 96,
                  child: AnimatedSwitcher(
                    duration: AppMotion.duration(context, AppMotion.fast),
                    switchInCurve: AppMotion.easeOut,
                    switchOutCurve: Curves.easeOut,
                    transitionBuilder: (child, animation) {
                      if (AppMotion.isReduced(context)) return child;
                      return FadeTransition(
                        opacity: animation,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0, 0.14),
                            end: Offset.zero,
                          ).animate(animation),
                          child: child,
                        ),
                      );
                    },
                    child: (_viewModel.isAutoNextCountdownActive &&
                            _viewModel.nextEpisode != null)
                        ? RepaintBoundary(
                            key: const ValueKey('auto-next-card'),
                            child: Card(
                              color: AppTheme.surface.withValues(alpha: 0.94),
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    ValueListenableBuilder<int?>(
                                      valueListenable:
                                          _viewModel.autoNextCountdownNotifier,
                                      builder: (context, seconds, _) => Text(
                                        'Tập tiếp theo sau ${seconds ?? 0}s',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          color: AppTheme.primary,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Tập ${_viewModel.nextEpisode!.episodeNumber}: ${_viewModel.nextEpisode!.title}',
                                      style: const TextStyle(
                                        fontSize: 13,
                                        color: AppTheme.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        FilledButton.tonal(
                                          onPressed: _viewModel.playNextNow,
                                          child: const Text('Phát ngay'),
                                        ),
                                        const SizedBox(width: 8),
                                        OutlinedButton(
                                          onPressed: _viewModel.cancelAutoNext,
                                          child: const Text('Hủy'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        : (_viewModel.shouldShowSkipRecap &&
                                !_viewModel.isAutoNextCountdownActive)
                            ? FilledButton.tonalIcon(
                                key: const ValueKey('skip-recap-btn'),
                                onPressed: _viewModel.skipRecap,
                                icon: const Icon(
                                  Icons.fast_forward_rounded,
                                  size: 18,
                                ),
                                label: const Text('Bỏ qua tóm tắt'),
                              )
                            : (_viewModel.shouldShowSkipIntro &&
                                    !_viewModel.isAutoNextCountdownActive)
                                ? FilledButton.tonalIcon(
                                    key: const ValueKey('skip-intro-btn'),
                                    onPressed: _viewModel.skipIntro,
                                    icon: const Icon(
                                      Icons.fast_forward_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('Bỏ qua giới thiệu'),
                                  )
                            : _viewModel.isInOutroWindow
                                ? FilledButton.tonalIcon(
                                    key: const ValueKey('skip-outro-btn'),
                                    onPressed: _viewModel.playNextNow,
                                    icon: const Icon(
                                      Icons.skip_next_rounded,
                                      size: 18,
                                    ),
                                    label: const Text(
                                      'Bỏ qua phần kết · Tập tiếp',
                                    ),
                                  )
                                : const SizedBox.shrink(
                                    key: ValueKey('skip-cta-none'),
                                  ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _viewModel.showControlsNotifier,
                    builder: (context, _, child) {
                      final showHud =
                          _viewModel.areControlsVisible || hasPanelOpen;
                      return IgnorePointer(
                        ignoring: !showHud,
                        child: ExcludeFocus(
                          excluding: !showHud,
                          child: AnimatedOpacity(
                            opacity: showHud ? 1.0 : 0.0,
                            duration: AppMotion.duration(
                              context,
                              const Duration(milliseconds: 200),
                            ),
                            curve: AppMotion.easeOut,
                            child: child,
                          ),
                        ),
                      );
                    },
                    child: _TopCinemaBar(
                      title: _primaryTitle(),
                      subtitle: _secondarySubtitle(),
                      sleepTimerRemainingListenable:
                          _viewModel.sleepTimerRemainingNotifier,
                      audioOnlyListenable:
                          _viewModel.audioEqController.audioOnlyNotifier,
                      isDesktop: !isTouch && !PlatformInfo.isWeb,
                      isWeb: PlatformInfo.isWeb,
                      isTouch: isTouch,
                      showHandoff: _viewModel.isSignedIn &&
                          _viewModel.offlineRecord == null,
                      showPip: capabilities.supportsNativeControls &&
                          !PlatformInfo.isAndroidTv,
                      isAlwaysOnTop: _viewModel.isAlwaysOnTop,
                      onBack: _handleBack,
                      onCaptureMoment: capabilities.supportsNativeControls
                          ? _showSaveMomentDialog
                          : null,
                      onToggleAudioOnly: capabilities.supportsNativeControls
                          ? _viewModel.toggleAudioOnlyMode
                          : null,
                      onOpenHandoff: _openHandoffSheet,
                      onToggleAlwaysOnTop: _viewModel.toggleAlwaysOnTop,
                      onEnterPip: _viewModel.togglePictureInPicture,
                      onLockTouch: () => _viewModel.setTouchLocked(true),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _viewModel.showControlsNotifier,
                    builder: (context, _, child) {
                      final showHud =
                          _viewModel.areControlsVisible || hasPanelOpen;
                      return IgnorePointer(
                        ignoring: !showHud,
                        child: ExcludeFocus(
                          excluding: !showHud,
                          child: AnimatedOpacity(
                            opacity: showHud ? 1.0 : 0.0,
                            duration: AppMotion.duration(
                              context,
                              const Duration(milliseconds: 200),
                            ),
                            curve: AppMotion.easeOut,
                            child: child,
                          ),
                        ),
                      );
                    },
                    child: _BottomCinemaBar(
                      snapshot: snapshot,
                      playbackSnapshotListenable:
                          _viewModel.playbackSnapshotNotifier,
                      scrubberFocusNode: _scrubberFocusNode,
                      skipMarkers: _viewModel.activeSession?.skipMarkers,
                      abLoopStart: _viewModel.abLoopStart,
                      abLoopEnd: _viewModel.abLoopEnd,
                      momentsListenable:
                          _viewModel.momentsController.momentsNotifier,
                      trickplayCuesListenable: _viewModel.trickplayCuesNotifier,
                      trickplayImageHeaders: _viewModel.trickplayImageHeaders,
                      sources: _viewModel.availableSources,
                      selectedSourceId: _viewModel.selectedSourceId,
                      hasEpisodes: hasMultipleEpisodes,
                      currentEpisodeNumber:
                          _viewModel.currentEpisode?.episodeNumber,
                      totalEpisodes: episodeCount,
                      isEpisodesOpen:
                          effectivePanel == _WatchOverlayPanel.episodes,
                      hasCommunity: _viewModel.offlineRecord == null,
                      isCommunityOpen:
                          effectivePanel == _WatchOverlayPanel.community,
                      communityCount:
                          _viewModel.episodeCommentsResponse?.total ?? 0,
                      hasWatchParty: _viewModel.offlineRecord == null &&
                          widget.watchPartyRepository != null &&
                          capabilities.supportsWatchParty,
                      isWatchPartyOpen:
                          effectivePanel == _WatchOverlayPanel.watchParty,
                      watchPartyCount:
                          _viewModel.watchPartyParticipants.length,
                      watchPartyUnreadCountListenable:
                          _viewModel.watchPartyUnreadCountNotifier,
                      hasSubtitles: capabilities.supportsSubtitles,
                      isSubtitlesOpen:
                          effectivePanel == _WatchOverlayPanel.subtitles,
                      isSubtitleActive: _viewModel.selectedSubtitle != null,
                      hasAiDub: capabilities.supportsAiDubbing,
                      isAiDubOpen: effectivePanel == _WatchOverlayPanel.aiDub,
                      isAiDubActive: _viewModel.isAiDubbingEnabled,
                      isAiDubError: _viewModel.aiDubState == AiDubState.error,
                      isSettingsOpen:
                          effectivePanel == _WatchOverlayPanel.settings,
                      isMuted: _viewModel.isMuted,
                      volume: _viewModel.volume,
                      isFullscreen: isFullscreen,
                      hasNextEpisode: _viewModel.hasNextEpisode,
                      isDesktop: !isTouch,
                      onTogglePlayPause: _viewModel.togglePlayPause,
                      onSeek: _viewModel.seekTo,
                      onSeekBackward: () => _viewModel.seekBySeconds(-10),
                      onSeekForward: () => _viewModel.seekBySeconds(10),
                      onToggleMute: _viewModel.toggleMute,
                      onVolumeChanged: _viewModel.setVolume,
                      onSourceChanged: _viewModel.switchServer,
                      onToggleEpisodes: () =>
                          _togglePanel(_WatchOverlayPanel.episodes),
                      onToggleCommunity: () =>
                          _togglePanel(_WatchOverlayPanel.community),
                      onToggleWatchParty: () =>
                          _togglePanel(_WatchOverlayPanel.watchParty),
                      onToggleSubtitles: () =>
                          _togglePanel(_WatchOverlayPanel.subtitles),
                      onToggleAiDub: () =>
                          _togglePanel(_WatchOverlayPanel.aiDub),
                      onToggleSettings: () =>
                          _togglePanel(_WatchOverlayPanel.settings),
                      onToggleFullscreen: _viewModel.toggleFullscreen,
                      onNextEpisode: _viewModel.playNextEpisode,
                      onCaptureMoment: _showSaveMomentDialog,
                      onInteract: _viewModel.onUserInteraction,
                    ),
                  ),
                ),
                      ],
                    ),
                  ),
                ),
                ..._buildSharedStageOverlays(
                  context,
                  capabilities: capabilities,
                  hasMultipleEpisodes: hasMultipleEpisodes,
                ),
                if (_viewModel.isTouchLocked)
                  Positioned(
                    bottom: 20,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: ValueListenableBuilder<bool>(
                        valueListenable: _viewModel.showControlsNotifier,
                        builder: (context, _, child) {
                          final showUnlock = _viewModel.isUnlockChipVisible;
                          return IgnorePointer(
                            ignoring: !showUnlock,
                            child: ExcludeFocus(
                              excluding: !showUnlock || hasPanelOpen,
                              child: AnimatedOpacity(
                                opacity: showUnlock ? 1.0 : 0.0,
                                duration: AppMotion.duration(
                                  context,
                                  const Duration(milliseconds: 200),
                                ),
                                curve: AppMotion.easeOut,
                                child: child,
                              ),
                            ),
                          );
                        },
                        child: ActionChip(
                          avatar: Icon(
                            Icons.lock_open,
                            size: 18,
                            color: colors.primary,
                          ),
                          label: const Text('Mở khóa cảm ứng'),
                          backgroundColor: Colors.black.withValues(alpha: 0.78),
                          side: BorderSide(
                            color: colors.primary.withValues(alpha: 0.6),
                          ),
                          onPressed: () => _viewModel.setTouchLocked(false),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
        ),
        builder: (context, _, stageChild) {
          final showHud = _viewModel.areControlsVisible || hasPanelOpen;
          final shouldHideCursor =
              !isTouch && !showHud && !hasPanelOpen && snapshot.isPlaying;
          return MouseRegion(
            cursor: shouldHideCursor
                ? SystemMouseCursors.none
                : MouseCursor.defer,
            onHover: isTouch ? null : (_) => _viewModel.onUserInteraction(),
            child: stageChild,
          );
        },
      ),
    );
  }

  bool get _isTypingInTextField {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    if (focusContext.widget is EditableText) return true;
    return focusContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool get _isInteractiveMenuOrSliderFocused {
    if (mounted && ModalRoute.of(context)?.isCurrent != true) return true;
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    final widget = focusContext.widget;
    if (widget is EditableText || widget is Slider) return true;
    return focusContext.findAncestorWidgetOfExactType<EditableText>() != null ||
        focusContext.findAncestorWidgetOfExactType<Slider>() != null ||
        focusContext.findAncestorWidgetOfExactType<PopupMenuItem<dynamic>>() !=
            null;
  }

  KeyEventResult _handleWatchKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyUpEvent) {
      if (key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.arrowRight) {
        _isScrubbingViaArrows = false;
      }
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final isRepeat = event is KeyRepeatEvent;

    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      if (isRepeat) return KeyEventResult.handled;
      if (_isInPip) {
        unawaited(
          widget.windowControl.exitPictureInPicture().catchError((_) => false),
        );
        return KeyEventResult.handled;
      }
      if (_viewModel.isTouchLocked) {
        _viewModel.setTouchLocked(false);
        return KeyEventResult.handled;
      }
      if (_tvScrubTargetNotifier.value != null) {
        _cancelTvScrub();
        return KeyEventResult.handled;
      }
      if (_activePanel != _WatchOverlayPanel.none) {
        _closePanel();
        return KeyEventResult.handled;
      }
      if (_viewModel.isFullscreen &&
          _viewModel.capabilities.supportsNativeControls &&
          _viewModel.showControls &&
          !_viewModel.isHudPinned) {
        _viewModel.hideControls();
        _playerFocusNode.requestFocus();
        return KeyEventResult.handled;
      }
      if (_viewModel.isFullscreen && !PlatformInfo.isAndroidTv) {
        _viewModel.toggleFullscreen();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (_isTypingInTextField || _viewModel.isTouchLocked) {
      return KeyEventResult.ignored;
    }

    final keyboard = HardwareKeyboard.instance;
    final isCtrlPressed = keyboard.isControlPressed;
    final isMetaPressed = keyboard.isMetaPressed;
    final isAltPressed = keyboard.isAltPressed;
    final isShiftPressed = keyboard.isShiftPressed;
    if (!isRepeat &&
        !_isModalDialogOpen &&
        (isCtrlPressed || isMetaPressed) &&
        !isAltPressed &&
        key == LogicalKeyboardKey.slash) {
      _showShortcutsDialog();
      return KeyEventResult.handled;
    }
    if (!isRepeat &&
        !_isModalDialogOpen &&
        _activePanel == _WatchOverlayPanel.none &&
        !isMetaPressed &&
        event.character == '?') {
      _showShortcutsDialog();
      return KeyEventResult.handled;
    }
    if (isCtrlPressed || isMetaPressed || isAltPressed) {
      return KeyEventResult.ignored;
    }

    if (_viewModel.areControlsVisible) {
      _viewModel.onUserInteraction();
    }

    final canControlPlayback = _viewModel.capabilities.supportsNativeControls &&
        _viewModel.activeAdSlot == null &&
        _viewModel.lockedEpisodeDetails == null;

    if (canControlPlayback) {
      if (key == LogicalKeyboardKey.mediaPlayPause && !isRepeat) {
        final willPlay = !_viewModel.playerSnapshot.isPlaying;
        unawaited(_viewModel.togglePlayPause());
        _showCenterFlash(
          willPlay ? Icons.play_arrow_rounded : Icons.pause_rounded,
        );
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.mediaPlay && !isRepeat) {
        if (!_viewModel.playerSnapshot.isPlaying) {
          unawaited(_viewModel.togglePlayPause());
          _showCenterFlash(Icons.play_arrow_rounded);
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.mediaPause && !isRepeat) {
        if (_viewModel.playerSnapshot.isPlaying) {
          unawaited(_viewModel.togglePlayPause());
          _showCenterFlash(Icons.pause_rounded);
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.mediaFastForward) {
        unawaited(_viewModel.seekBySeconds(10));
        _showCenterFlash(Icons.forward_10);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.mediaRewind) {
        unawaited(_viewModel.seekBySeconds(-10));
        _showCenterFlash(Icons.replay_10);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.mediaTrackNext && !isRepeat) {
        if (_viewModel.hasNextEpisode) {
          unawaited(_viewModel.playNextEpisode());
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.mediaStop && !isRepeat) {
        unawaited(_handleBack());
        return KeyEventResult.handled;
      }
    }

    final isUiNavActive = _activePanel != _WatchOverlayPanel.none ||
        !_viewModel.isFullscreen ||
        _viewModel.areControlsVisible ||
        _viewModel.activeAdSlot != null ||
        _viewModel.lockedEpisodeDetails != null ||
        _isModalDialogOpen;

    if (canControlPlayback &&
        !PlatformInfo.isAndroidTv &&
        _activePanel == _WatchOverlayPanel.none &&
        !_isModalDialogOpen &&
        !_isInteractiveMenuOrSliderFocused) {
      if (key == LogicalKeyboardKey.arrowUp) {
        unawaited(_viewModel.adjustVolumeByDelta(0.05));
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        unawaited(_viewModel.adjustVolumeByDelta(-0.05));
        return KeyEventResult.handled;
      }
    }

    if (_tvScrubTargetNotifier.value != null && canControlPlayback) {
      if ((key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter) &&
          !isRepeat) {
        _commitTvScrub();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowLeft) {
        _stepTvScrub(-10);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        _stepTvScrub(10);
        return KeyEventResult.handled;
      }
    }

    if (canControlPlayback &&
        isRepeat &&
        _isScrubbingViaArrows &&
        _activePanel == _WatchOverlayPanel.none &&
        !_isModalDialogOpen) {
      if (key == LogicalKeyboardKey.arrowLeft) {
        if (PlatformInfo.isAndroidTv) {
          _stepTvScrub(-10);
        } else {
          unawaited(_viewModel.seekBySeconds(-10));
          _showCenterFlash(Icons.replay_10);
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        if (PlatformInfo.isAndroidTv) {
          _stepTvScrub(10);
        } else {
          unawaited(_viewModel.seekBySeconds(10));
          _showCenterFlash(Icons.forward_10);
        }
        return KeyEventResult.handled;
      }
    }

    if (!isUiNavActive && _viewModel.capabilities.supportsNativeControls) {
      if ((key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter ||
              key == LogicalKeyboardKey.space) &&
          !isRepeat) {
        _viewModel.onUserInteraction();
        final willPlay = !_viewModel.playerSnapshot.isPlaying;
        unawaited(_viewModel.togglePlayPause());
        _showCenterFlash(
          willPlay ? Icons.play_arrow_rounded : Icons.pause_rounded,
        );
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowLeft) {
        _isScrubbingViaArrows = true;
        if (PlatformInfo.isAndroidTv) {
          _stepTvScrub(-10);
        } else {
          unawaited(_viewModel.seekBySeconds(-10));
          _showCenterFlash(Icons.replay_10);
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        _isScrubbingViaArrows = true;
        if (PlatformInfo.isAndroidTv) {
          _stepTvScrub(10);
        } else {
          unawaited(_viewModel.seekBySeconds(10));
          _showCenterFlash(Icons.forward_10);
        }
        return KeyEventResult.handled;
      }
      if ((key == LogicalKeyboardKey.arrowUp ||
              key == LogicalKeyboardKey.arrowDown) &&
          !isRepeat) {
        _viewModel.onUserInteraction();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scrubberFocusNode.canRequestFocus) {
            _scrubberFocusNode.requestFocus();
          }
        });
        return KeyEventResult.handled;
      }
    } else if (isUiNavActive &&
        (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight ||
            key == LogicalKeyboardKey.arrowUp ||
            key == LogicalKeyboardKey.arrowDown ||
            key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.space)) {
      return KeyEventResult.ignored;
    }

    if (isRepeat ||
        _activePanel != _WatchOverlayPanel.none ||
        _isModalDialogOpen) {
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.keyF) {
      _viewModel.toggleFullscreen();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyP &&
        _viewModel.capabilities.supportsNativeControls &&
        !PlatformInfo.isAndroidTv) {
      unawaited(_viewModel.togglePictureInPicture());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyE) {
      if ((_viewModel.detail?.allEpisodes.length ?? 0) > 1) {
        _togglePanel(_WatchOverlayPanel.episodes);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyC && _viewModel.offlineRecord == null) {
      _togglePanel(_WatchOverlayPanel.community);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyN) {
      if (_viewModel.hasNextEpisode) {
        _viewModel.playNextEpisode();
      }
      return KeyEventResult.handled;
    }
    if (event.character == '?' ||
        key == LogicalKeyboardKey.question ||
        (key == LogicalKeyboardKey.slash && isShiftPressed)) {
      _showShortcutsDialog();
      return KeyEventResult.handled;
    }

    if (!_viewModel.capabilities.supportsNativeControls) {
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.keyK) {
      _viewModel.togglePlayPause();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyJ) {
      _viewModel.seekBySeconds(-10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyL) {
      _viewModel.seekBySeconds(10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      _viewModel.toggleMute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.bracketLeft &&
        _viewModel.capabilities.supportsSubtitles &&
        _viewModel.selectedSubtitle != null) {
      unawaited(
        _viewModel.adjustSubtitleDelay(-0.1).then((_) {
          _viewModel.showNotice(
            'Trễ phụ đề: ${_formatSubtitleDelay(_viewModel.subtitleDelaySeconds)}',
          );
        }),
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.bracketRight &&
        _viewModel.capabilities.supportsSubtitles &&
        _viewModel.selectedSubtitle != null) {
      unawaited(
        _viewModel.adjustSubtitleDelay(0.1).then((_) {
          _viewModel.showNotice(
            'Trễ phụ đề: ${_formatSubtitleDelay(_viewModel.subtitleDelaySeconds)}',
          );
        }),
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.comma &&
        !_viewModel.playerSnapshot.isPlaying) {
      unawaited(_viewModel.stepFrame(forward: false));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.period &&
        !_viewModel.playerSnapshot.isPlaying) {
      unawaited(_viewModel.stepFrame(forward: true));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyI) {
      _viewModel.setAbLoopPointA();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyO) {
      _viewModel.setAbLoopPointB();
      return KeyEventResult.handled;
    }

    final digitPercents = <LogicalKeyboardKey, double>{
      LogicalKeyboardKey.digit0: 0.0,
      LogicalKeyboardKey.digit1: 0.1,
      LogicalKeyboardKey.digit2: 0.2,
      LogicalKeyboardKey.digit3: 0.3,
      LogicalKeyboardKey.digit4: 0.4,
      LogicalKeyboardKey.digit5: 0.5,
      LogicalKeyboardKey.digit6: 0.6,
      LogicalKeyboardKey.digit7: 0.7,
      LogicalKeyboardKey.digit8: 0.8,
      LogicalKeyboardKey.digit9: 0.9,
    };
    final pct = digitPercents[key];
    if (pct != null) {
      _viewModel.seekToPercent(pct);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _showSourceSwitcherDialog() async {
    final sources = _viewModel.availableSources;
    if (sources.length <= 1) return;
    await _runWithModalGuard(() async {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Đổi máy chủ phát'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < sources.length; i++)
                  ListTile(
                    leading: Icon(
                      sources[i].id == _viewModel.selectedSourceId
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: sources[i].id == _viewModel.selectedSourceId
                          ? AppTheme.primary
                          : AppTheme.textSecondary,
                    ),
                    title: Text(
                      formatPlaybackServerDisplayLabel(sources[i], i),
                    ),
                    onTap: () {
                      Navigator.of(dialogContext).pop();
                      _viewModel.switchServer(sources[i].id);
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Đóng'),
            ),
          ],
        ),
      );
    });
  }

  Future<void> _copyShareLink() async {
    final ep = _viewModel.currentEpisode;
    final encodedSlug = Uri.encodeComponent(widget.slug);
    final query = ep != null
        ? '?episodeId=${Uri.encodeQueryComponent(ep.id)}'
        : '';
    final link = PlatformInfo.isWeb
        ? '${Uri.base.origin}/watch/$encodedSlug$query'
        : 'movieplatform://watch/$encodedSlug$query';
    await Clipboard.setData(ClipboardData(text: link));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Đã sao chép liên kết xem phim.')),
    );
  }

  Future<void> _handleDownloadCurrentEpisode() async {
    final err = await _viewModel.downloadCurrentEpisode();
    if (!mounted) return;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không thể tải tập này: $err')),
      );
    } else if (_viewModel.isCurrentEpisodeDownloaded) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã lưu tập phim để xem ngoại tuyến.')),
      );
    }
  }

  Future<void> _openBrokenStreamReportDialog() async {
    final reasonController = TextEditingController();
    final detailsController = TextEditingController();
    var selectedType = 'broken_stream';
    var isSubmitting = false;
    final messenger = ScaffoldMessenger.of(context);

    try {
      await _runWithModalGuard(() async {
        await showAppDialog<void>(
          context: context,
          builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              return AlertDialog(
                title: const Text('Báo lỗi phát video'),
                content: SizedBox(
                  width: 400,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('Không phát được / Giật lag'),
                            selected: selectedType == 'broken_stream',
                            onSelected: (_) => setDialogState(
                              () => selectedType = 'broken_stream',
                            ),
                          ),
                          ChoiceChip(
                            label: const Text('Sai / Thiếu phụ đề'),
                            selected: selectedType == 'subtitle_issue',
                            onSelected: (_) => setDialogState(
                              () => selectedType = 'subtitle_issue',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: reasonController,
                        decoration: const InputDecoration(
                          labelText: 'Tóm tắt lỗi',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: detailsController,
                        minLines: 2,
                        maxLines: 4,
                        decoration: const InputDecoration(
                          labelText: 'Mô tả thêm (tùy chọn)',
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: isSubmitting
                        ? null
                        : () => Navigator.of(dialogContext).pop(),
                    child: const Text('Hủy'),
                  ),
                  FilledButton(
                    onPressed: isSubmitting
                        ? null
                        : () async {
                            if (reasonController.text.trim().length < 2) {
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text('Vui lòng nhập tóm tắt lỗi.'),
                                ),
                              );
                              return;
                            }
                            setDialogState(() => isSubmitting = true);
                            final err = await _viewModel.reportBrokenStream(
                              reportType: selectedType,
                              reason: reasonController.text,
                              details: detailsController.text,
                            );
                            if (!dialogContext.mounted) return;
                            setDialogState(() => isSubmitting = false);
                            if (err != null) {
                              messenger.showSnackBar(SnackBar(content: Text(err)));
                              return;
                            }
                            Navigator.of(dialogContext).pop();
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text('Đã gửi báo lỗi phát video.'),
                              ),
                            );
                          },
                    child: Text(isSubmitting ? 'Đang gửi...' : 'Gửi báo lỗi'),
                  ),
                ],
              );
            },
            );
          },
        );
      });
    } finally {
      reasonController.dispose();
      detailsController.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _viewModel,
      builder: (context, _) {
        final isFullscreen = _viewModel.isFullscreen;
        final isOffline = _viewModel.offlineRecord != null;
        final size = MediaQuery.sizeOf(context);
        final capabilities = _viewModel.capabilities;
        final effectivePanel = _isPanelAllowed(_activePanel, capabilities)
            ? _activePanel
            : _WatchOverlayPanel.none;
        final hasPanelOpen = effectivePanel != _WatchOverlayPanel.none;

        return PopScope<Object?>(
          canPop: _allowImmediatePop,
          onPopInvokedWithResult: _handleSystemPopInvoked,
          child: Focus(
            focusNode: _playerFocusNode,
            autofocus: true,
            onKeyEvent: _handleWatchKeyEvent,
            child: _isInPip
                ? Scaffold(
                    backgroundColor: Colors.black,
                    body: _buildPictureInPictureView(context),
                  )
                : Scaffold(
              backgroundColor: isFullscreen || isOffline
                  ? Colors.black
                  : AppThemeColors.of(context).background,
              body: Stack(
                fit: StackFit.expand,
                children: [
                  ExcludeFocus(
                    excluding: hasPanelOpen,
                    child: isFullscreen || isOffline
                        ? _buildPlayerCanvas(context, size)
                        : _buildWindowedWatchHub(context, size),
                  ),
                  Positioned.fill(
                    child: IgnorePointer(
                      ignoring: !hasPanelOpen,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: _closePanel,
                        child: AnimatedOpacity(
                          opacity: hasPanelOpen ? 1.0 : 0.0,
                          duration: AppMotion.duration(context, AppMotion.fast),
                          curve: AppMotion.easeOut,
                          child: const ColoredBox(color: Color(0x4D000000)),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    child: IgnorePointer(
                      ignoring: !hasPanelOpen,
                      child: ExcludeFocus(
                        excluding: !hasPanelOpen,
                        child: FocusScope(
                          node: _panelFocusScopeNode,
                          child: AnimatedSwitcher(
                            duration: AppMotion.duration(
                              context,
                              AppMotion.medium,
                            ),
                            reverseDuration: AppMotion.duration(
                              context,
                              const Duration(milliseconds: 170),
                            ),
                            switchInCurve: AppMotion.drawer,
                            switchOutCurve: Curves.easeInCubic,
                            layoutBuilder: (currentChild, previousChildren) {
                              return Stack(
                                alignment: Alignment.centerRight,
                                children: [
                                  ...previousChildren,
                                  ?currentChild,
                                ],
                              );
                            },
                            transitionBuilder: (child, animation) {
                              if (AppMotion.isReduced(context)) return child;
                              return SlideTransition(
                                position: Tween<Offset>(
                                  begin: const Offset(1.0, 0.0),
                                  end: Offset.zero,
                                ).animate(animation),
                                child: FadeTransition(
                                  opacity: animation,
                                  child: child,
                                ),
                              );
                            },
                            child: hasPanelOpen
                                ? _buildSideOverlayPanel(
                                    context,
                                    size,
                                    effectivePanel,
                                  )
                                : const SizedBox.shrink(
                                    key: ValueKey('watch-panel-closed'),
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

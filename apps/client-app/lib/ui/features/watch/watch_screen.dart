import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb;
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
import '../../../data/repositories/review_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/repositories/watch_party_repository.dart';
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
import 'watch_community_section.dart';
import 'watch_view_model.dart';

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

class WatchScreen extends StatefulWidget {
  const WatchScreen({
    super.key,
    required this.slug,
    this.episodeId,
    this.offlineId,
    required this.catalogRepository,
    required this.playbackRepository,
    required this.offlineRepository,
    required this.authSession,
    required this.windowControl,
    required this.playerEngineFactory,
    this.settingsRepository,
    this.reviewRepository,
    this.commercialRepository,
    this.watchPartyRepository,
    this.coinRepository,
    this.activityBus,
  });

  final String slug;
  final String? episodeId;
  final String? offlineId;
  final CatalogRepository catalogRepository;
  final PlaybackRepository playbackRepository;
  final OfflineRepository offlineRepository;
  final AuthSessionPort authSession;
  final WindowControlPort windowControl;
  final AppPlayerEngine Function() playerEngineFactory;
  final SettingsRepository? settingsRepository;
  final ReviewRepository? reviewRepository;
  final CommercialRepository? commercialRepository;
  final WatchPartyRepository? watchPartyRepository;
  final CoinRepository? coinRepository;
  final UserActivityBus? activityBus;

  @override
  State<WatchScreen> createState() => _WatchScreenState();
}

class _WatchScreenState extends State<WatchScreen> {
  late WatchViewModel _viewModel;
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
  bool _dragIsLeftHalf = true;
  String _episodeFilter = '';
  int _selectedEpisodeRangeIndex = 0;
  static const int _episodeRangeSize = 50;
  bool _episodesHubExpanded = false;
  bool _episodesFilterExpanded = false;
  bool _synopsisExpanded = false;
  final ScrollController _hubScrollController = ScrollController();
  final TextEditingController _partyCodeController = TextEditingController();
  final TextEditingController _partyChatController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _viewModel = _createViewModel()..initialize();
  }

  WatchViewModel _createViewModel() {
    return WatchViewModel(
      slug: widget.slug,
      initialEpisodeId: widget.episodeId,
      offlineId: widget.offlineId,
      catalogRepository: widget.catalogRepository,
      playbackRepository: widget.playbackRepository,
      offlineRepository: widget.offlineRepository,
      authSession: widget.authSession,
      windowControl: widget.windowControl,
      playerEngine: widget.playerEngineFactory(),
      settingsRepository: widget.settingsRepository,
      reviewRepository: widget.reviewRepository,
      commercialRepository: widget.commercialRepository,
      watchPartyRepository: widget.watchPartyRepository,
      coinRepository: widget.coinRepository,
      activityBus: widget.activityBus,
    );
  }

  @override
  void didUpdateWidget(covariant WatchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.slug != oldWidget.slug ||
        widget.episodeId != oldWidget.episodeId ||
        widget.offlineId != oldWidget.offlineId) {
      final outgoing = _viewModel;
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
      _viewModel = _createViewModel()..initialize();
    }
  }

  @override
  void dispose() {
    _centerFlashTimer?.cancel();
    _centerFlashIconNotifier.dispose();
    _playerFocusNode.dispose();
    _panelFocusScopeNode.dispose();
    _scrubberFocusNode.dispose();
    _hubScrollController.dispose();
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

  void _togglePanel(_WatchOverlayPanel panel) {
    if (!_isPanelAllowed(panel, _viewModel.capabilities)) return;
    _viewModel.onUserInteraction();
    final opening = _activePanel != panel;
    setState(() {
      _activePanel = opening ? panel : _WatchOverlayPanel.none;
    });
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _playerFocusNode.requestFocus();
    });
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
            ('E', 'Mở / đóng danh sách tập'),
            ('C', 'Mở / đóng bình luận & đánh giá'),
            ('N', 'Chuyển tập tiếp theo'),
            ('Esc', 'Đóng bảng nổi / thoát toàn màn hình'),
            ('?', 'Mở bảng phím tắt'),
          ];

          return AlertDialog(
            title: const Text('Phím tắt trình phát'),
            content: SizedBox(
              width: 380,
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
                              border: Border.all(color: AppTheme.borderSubtle),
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

  String _formatSubtitleDelay(double delaySeconds) {
    if (delaySeconds.abs() < 0.05) return '0.0s';
    final prefix = delaySeconds > 0 ? '+' : '';
    return '$prefix${delaySeconds.toStringAsFixed(1)}s';
  }

  Widget _buildSideOverlayPanel(
    BuildContext context,
    Size screenSize,
    _WatchOverlayPanel panel,
  ) {
    final panelWidth = (panel == _WatchOverlayPanel.community ||
            panel == _WatchOverlayPanel.watchParty)
        ? math.min(410.0, screenSize.width * 0.9)
        : math.min(350.0, screenSize.width * 0.86);
    final Widget body = switch (panel) {
      _WatchOverlayPanel.episodes => _buildEpisodesPanelContent(),
      _WatchOverlayPanel.community => _buildCommunityPanelContent(),
      _WatchOverlayPanel.watchParty => _buildWatchPartyPanelContent(),
      _WatchOverlayPanel.subtitles => _buildSubtitlesPanelContent(),
      _WatchOverlayPanel.aiDub => _buildAiDubPanelContent(),
      _WatchOverlayPanel.settings => _buildSettingsPanelContent(),
      _WatchOverlayPanel.none => const SizedBox.shrink(),
    };

    return RepaintBoundary(
      key: ValueKey(panel),
      child: SizedBox(
        width: panelWidth,
        height: double.infinity,
        child: Material(
          color: const Color(0xF50B0F17),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              border: Border(left: BorderSide(color: Colors.white12)),
            ),
            child: SafeArea(
              left: false,
              child: body,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPanelHeader({required String title, String? badge}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
                if (badge != null) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.navIndicator,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      badge,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.primary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            tooltip: 'Đóng',
            onPressed: _closePanel,
            icon: const Icon(Icons.close, size: 20, color: AppTheme.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildEpisodesPanelContent() {
    final episodes = _viewModel.detail?.allEpisodes ?? const <EpisodeItem>[];
    final currentEp = _viewModel.currentEpisode;
    final trimmedFilter = _episodeFilter.trim().toLowerCase();
    final filtered = trimmedFilter.isEmpty
        ? episodes
        : episodes
            .where(
              (ep) =>
                  '${ep.episodeNumber}'.contains(trimmedFilter) ||
                  ep.title.toLowerCase().contains(trimmedFilter),
            )
            .toList(growable: false);

    final useRanges =
        trimmedFilter.isEmpty && episodes.length > _episodeRangeSize;
    final rangeCount =
        useRanges ? (episodes.length / _episodeRangeSize).ceil() : 1;
    final safeRangeIndex =
        _selectedEpisodeRangeIndex.clamp(0, rangeCount > 0 ? rangeCount - 1 : 0);

    final isFilteredCapped = trimmedFilter.isNotEmpty &&
        !_episodesFilterExpanded &&
        filtered.length > _episodeRangeSize;
    final visibleEpisodes = useRanges
        ? filtered.sublist(
            safeRangeIndex * _episodeRangeSize,
            ((safeRangeIndex + 1) * _episodeRangeSize).clamp(0, filtered.length),
          )
        : (isFilteredCapped
            ? filtered.take(_episodeRangeSize).toList(growable: false)
            : filtered);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(
          title: 'Danh sách tập',
          badge: currentEp != null
              ? '${currentEp.episodeNumber}/${episodes.length}'
              : '${episodes.length}',
        ),
        const Divider(height: 1, color: Colors.white12),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (episodes.length > 15) ...[
                TextField(
                  onChanged: (value) {
                    setState(() {
                      _episodeFilter = value;
                      _episodesFilterExpanded = false;
                    });
                  },
                  decoration: const InputDecoration(
                    hintText: 'Tìm nhanh số tập...',
                    isDense: true,
                    prefixIcon: Icon(Icons.search, size: 18),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (useRanges) ...[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var i = 0; i < rangeCount; i++)
                      ChoiceChip(
                        label: Text(
                          '${i * _episodeRangeSize + 1}–${((i + 1) * _episodeRangeSize).clamp(0, episodes.length)}',
                        ),
                        selected: safeRangeIndex == i,
                        onSelected: (_) {
                          setState(() => _selectedEpisodeRangeIndex = i);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              LayoutBuilder(
                builder: (context, constraints) {
                  const columns = 4;
                  const spacing = 8.0;
                  final tileWidth =
                      ((constraints.maxWidth - spacing * (columns - 1)) /
                              columns)
                          .clamp(56.0, 120.0);

                  return Wrap(
                    spacing: spacing,
                    runSpacing: spacing,
                    children: [
                      for (final ep in visibleEpisodes)
                        _EpisodeTileButton(
                          width: tileWidth,
                          episodeNumber: ep.episodeNumber,
                          selected: ep.id == currentEp?.id,
                          isLocked: _viewModel.isEpisodeLockedInList(ep),
                          isUnlockedByCoins:
                              _viewModel.isEpisodeUnlockedByCoins(ep),
                          onTap: () {
                            _viewModel.switchEpisode(ep);
                            _closePanel();
                          },
                        ),
                    ],
                  );
                },
              ),
              if (trimmedFilter.isNotEmpty &&
                  filtered.length > _episodeRangeSize) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () => setState(
                    () => _episodesFilterExpanded = !_episodesFilterExpanded,
                  ),
                  icon: Icon(
                    _episodesFilterExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                  ),
                  label: Text(
                    _episodesFilterExpanded
                        ? 'Thu gọn'
                        : 'Xem thêm (${filtered.length - _episodeRangeSize} tập)',
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCommunityPanelContent() {
    final total =
        (_viewModel.episodeCommentsResponse?.total ?? 0) +
        (_viewModel.reviewsResponse?.total ?? 0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(
          title: 'Bình luận & Đánh giá',
          badge: total > 0 ? '$total' : null,
        ),
        const Divider(height: 1, color: Colors.white12),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              WatchCommunitySection(
                viewModel: _viewModel,
                compact: true,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildWatchPartyPanelContent() {
    final room = _viewModel.watchPartyRoom;
    final participants = _viewModel.watchPartyParticipants;
    final messages = _viewModel.watchPartyMessages;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(
          title: 'Xem chung',
          badge: room != null ? '${participants.length} người' : null,
        ),
        const Divider(height: 1, color: Colors.white12),
        if (room == null)
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  'Tạo phòng xem chung hoặc nhập mã phòng từ bạn bè để đồng bộ phát phim và trò chuyện trực tiếp.',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppTheme.textSecondary,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: _viewModel.isWatchPartyConnecting
                      ? null
                      : () => _viewModel.createWatchParty(),
                  icon: _viewModel.isWatchPartyConnecting
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add_circle_outline, size: 18),
                  label: const Text('Tạo phòng xem chung'),
                ),
                const Divider(height: 28, color: Colors.white12),
                TextField(
                  controller: _partyCodeController,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Mã phòng (6 ký tự)',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _viewModel.isWatchPartyConnecting
                      ? null
                      : () => _viewModel.joinWatchParty(
                            code: _partyCodeController.text,
                          ),
                  icon: const Icon(Icons.login_rounded, size: 18),
                  label: const Text('Tham gia phòng'),
                ),
                if (_viewModel.watchPartyErrorMessage != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _viewModel.watchPartyErrorMessage!,
                    style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                  ),
                ],
              ],
            ),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.borderSubtle),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Mã phòng: ${room.code}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                color: AppTheme.primary,
                              ),
                            ),
                            Text(
                              _viewModel.watchPartyIsHost
                                  ? 'Vai trò: Chủ phòng'
                                  : 'Vai trò: Thành viên',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppTheme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Sao chép mã phòng',
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: room.code));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Đã sao chép mã phòng xem chung.'),
                            ),
                          );
                        },
                        icon: const Icon(Icons.copy, size: 18),
                      ),
                      TextButton(
                        onPressed: _viewModel.leaveWatchParty,
                        child: const Text(
                          'Rời phòng',
                          style: TextStyle(color: Colors.redAccent),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text(
                          'Đồng bộ phát',
                          style: TextStyle(fontSize: 13),
                        ),
                        value: _viewModel.watchPartySyncEnabled,
                        onChanged: _viewModel.setWatchPartySyncEnabled,
                      ),
                    ),
                    if (_viewModel.watchPartyIsHost)
                      OutlinedButton(
                        onPressed: _viewModel.syncWatchPartyPlaybackNow,
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        child: const Text('Đồng bộ ngay'),
                      ),
                  ],
                ),
                if (participants.isNotEmpty)
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final p in participants)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text(
                            p.isHost ? '${p.name} (Chủ)' : p.name,
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Expanded(
            child: messages.isEmpty
                ? const Center(
                    child: Text(
                      'Chưa có tin nhắn. Hãy gửi lời chào!',
                      style: TextStyle(color: AppTheme.textSecondary),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(14),
                    itemCount: messages.length,
                    itemBuilder: (context, index) {
                      final m = messages[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: RichText(
                            text: TextSpan(
                              style: const TextStyle(
                                fontSize: 13,
                                color: AppTheme.textPrimary,
                              ),
                              children: [
                                TextSpan(
                                  text: '${m.senderName}: ',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: AppTheme.primary,
                                  ),
                                ),
                                TextSpan(text: m.text),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _partyChatController,
                    onSubmitted: (text) {
                      _viewModel.sendWatchPartyChat(text);
                      _partyChatController.clear();
                    },
                    decoration: const InputDecoration(
                      hintText: 'Nhắn tin trong phòng...',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  tooltip: 'Gửi',
                  onPressed: () {
                    _viewModel.sendWatchPartyChat(_partyChatController.text);
                    _partyChatController.clear();
                  },
                  icon: const Icon(Icons.send_rounded, size: 18),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSubtitlesPanelContent() {
    final subtitles = _viewModel.allSubtitles;
    final style = _viewModel.subtitleStyle;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(title: 'Phụ đề & Kiểu chữ'),
        const Divider(height: 1, color: Colors.white12),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Tắt phụ đề'),
                    selected: _viewModel.selectedSubtitle == null,
                    onSelected: (_) => _viewModel.selectSubtitle(null),
                  ),
                  for (final sub in subtitles)
                    ChoiceChip(
                      label: Text(sub.label),
                      selected: _viewModel.selectedSubtitle?.id == sub.id,
                      onSelected: (_) => _viewModel.selectSubtitle(sub),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (_viewModel.offlineRecord == null)
                    OutlinedButton.icon(
                      onPressed: _viewModel.isSearchingSubtitles
                          ? null
                          : () async {
                              final tracks =
                                  await _viewModel.refreshAutoVietsub();
                              if (!mounted) return;
                              if (tracks.isEmpty) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Chưa tìm thấy phụ đề có sẵn cho tập này. Bạn có thể nạp tệp hoặc liên kết ngoài.',
                                    ),
                                  ),
                                );
                              }
                            },
                      icon: Icon(
                        _viewModel.isSearchingSubtitles
                            ? Icons.hourglass_top_rounded
                            : Icons.auto_awesome_outlined,
                        size: 16,
                      ),
                      label: Text(
                        _viewModel.isSearchingSubtitles
                            ? 'Đang tìm Vietsub...'
                            : 'Tìm Vietsub tự động',
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: _showExternalSubtitleDialog,
                    icon: const Icon(Icons.add_circle_outline, size: 16),
                    label: const Text('Nạp / dịch phụ đề'),
                  ),
                  if (_viewModel.offlineRecord == null &&
                      _viewModel.capabilities.supportsSubtitles &&
                      _viewModel.capabilities.supportsAiDubbing)
                    OutlinedButton.icon(
                      onPressed: _viewModel.isGeneratingAiSubtitles
                          ? null
                          : () => _viewModel.generateAutoVietsubFromAudio(),
                      icon: Icon(
                        _viewModel.isGeneratingAiSubtitles
                            ? Icons.graphic_eq_rounded
                            : Icons.record_voice_over_outlined,
                        size: 16,
                      ),
                      label: Text(
                        _viewModel.isGeneratingAiSubtitles
                            ? 'Đang tạo Vietsub AI...'
                            : 'Tạo Vietsub AI từ âm thanh',
                      ),
                    ),
                ],
              ),
              if (_viewModel.isGeneratingAiSubtitles ||
                  _viewModel.aiSubtitleStatusMessage != null) ...[
                const SizedBox(height: 10),
                if (_viewModel.isGeneratingAiSubtitles) ...[
                  LinearProgressIndicator(
                    minHeight: 3,
                    value: _viewModel.aiSubtitleProgress,
                  ),
                  const SizedBox(height: 6),
                ],
                if (_viewModel.aiSubtitleStatusMessage != null)
                  Text(
                    _viewModel.aiSubtitleStatusMessage!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                if (_viewModel.isGeneratingAiSubtitles) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: _viewModel.cancelAutoVietsub,
                      icon: const Icon(Icons.stop_circle_outlined, size: 16),
                      label: const Text('Hủy tạo Vietsub AI'),
                    ),
                  ),
                ],
                if (!_viewModel.isAiDubbingEnabled &&
                    (_viewModel.isGeneratingAiSubtitles ||
                        _viewModel.selectedSubtitle != null)) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.tonalIcon(
                      onPressed: () => _viewModel.toggleAiDubbing(true),
                      icon: const Icon(Icons.record_voice_over_outlined, size: 16),
                      label: const Text('Bật kèm lồng tiếng AI'),
                    ),
                  ),
                ],
              ],
              const Divider(height: 28, color: Colors.white12),
              const _PanelSectionLabel('Đồng bộ phụ đề'),
              const SizedBox(height: 10),
              Row(
                children: [
                  OutlinedButton(
                    onPressed: _viewModel.selectedSubtitle == null
                        ? null
                        : () => _viewModel.adjustSubtitleDelay(-0.5),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                    child: const Text('-0.5s'),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TvFocusable(
                      trackHover: false,
                      borderRadius: BorderRadius.circular(8),
                      onTap: _viewModel.selectedSubtitle == null ||
                              _viewModel.subtitleDelaySeconds.abs() < 0.01
                          ? null
                          : _viewModel.resetSubtitleDelay,
                      builder: (context, isFocused, isHovered) => Container(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceElevated,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppTheme.borderSubtle),
                        ),
                        child: Text(
                          _formatSubtitleDelay(_viewModel.subtitleDelaySeconds),
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: _viewModel.selectedSubtitle == null
                        ? null
                        : () => _viewModel.adjustSubtitleDelay(0.5),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                    child: const Text('+0.5s'),
                  ),
                ],
              ),
              const Divider(height: 28, color: Colors.white12),
              Text(
                'Cỡ chữ: ${style.fontSize.round()}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.textSecondary,
                ),
              ),
              TvFriendlySlider(
                builder: (context, focusNode) => Slider(
                  focusNode: focusNode,
                  value: style.fontSize.clamp(14.0, 36.0),
                  min: 14,
                  max: 36,
                  divisions: 11,
                  onChanged: (value) {
                    _viewModel.updateSubtitleStyle(
                      SubtitleStyleConfig(
                        fontSize: value,
                        colorHex: style.colorHex,
                        backgroundOpacity: style.backgroundOpacity,
                      ),
                    );
                  },
                ),
              ),
              Text(
                'Độ mờ nền: ${(style.backgroundOpacity * 100).round()}%',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.textSecondary,
                ),
              ),
              TvFriendlySlider(
                builder: (context, focusNode) => Slider(
                  focusNode: focusNode,
                  value: style.backgroundOpacity.clamp(0.0, 1.0),
                  min: 0,
                  max: 1,
                  divisions: 10,
                  onChanged: (value) {
                    _viewModel.updateSubtitleStyle(
                      SubtitleStyleConfig(
                        fontSize: style.fontSize,
                        colorHex: style.colorHex,
                        backgroundOpacity: value,
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [
                  for (final swatch in const [
                    (hex: 0xFFFFFFFF, label: 'Trắng'),
                    (hex: 0xFFEAB308, label: 'Vàng'),
                    (hex: 0xFF38BDF8, label: 'Xanh'),
                  ])
                    ChoiceChip(
                      label: Text(swatch.label),
                      selected: style.colorHex == swatch.hex,
                      onSelected: (_) {
                        _viewModel.updateSubtitleStyle(
                          SubtitleStyleConfig(
                            fontSize: style.fontSize,
                            colorHex: swatch.hex,
                            backgroundOpacity: style.backgroundOpacity,
                          ),
                        );
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAiDubPanelContent() {
    final dubEnabled = _viewModel.isAiDubbingEnabled;
    final dubState = _viewModel.aiDubState;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(
          title: 'Lồng tiếng AI',
          badge: dubEnabled && _viewModel.aiDubCueCount > 0
              ? '${_viewModel.aiDubCueCount} câu'
              : null,
        ),
        const Divider(height: 1, color: Colors.white12),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Bật lồng tiếng AI tiếng Việt',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  dubState == AiDubState.error && _viewModel.aiDubError != null
                      ? _viewModel.aiDubError!
                      : dubState == AiDubState.loading ||
                              _viewModel.isGeneratingAiSubtitles
                          ? (_viewModel.aiSubtitleStatusMessage ??
                              'Đang đồng bộ lời thoại...')
                          : dubEnabled &&
                                  !_viewModel.playerSnapshot.isPlaying &&
                                  _viewModel.aiDubCueCount > 0
                              ? 'Phim đang tạm dừng · bấm Phát để nghe lồng tiếng'
                              : dubEnabled && _viewModel.aiDubCueCount > 0
                                  ? 'Đang đọc theo phụ đề (${_viewModel.aiDubCueCount} câu thoại)'
                                  : 'Tự động đọc phụ đề tiếng Việt và giảm âm thanh gốc khi nói',
                  style: TextStyle(
                    fontSize: 12,
                    color: dubState == AiDubState.error
                        ? Colors.amberAccent
                        : AppTheme.textSecondary,
                  ),
                ),
                value: dubEnabled,
                onChanged: (val) => _viewModel.toggleAiDubbing(val),
              ),
              if (dubState == AiDubState.loading ||
                  _viewModel.isGeneratingAiSubtitles)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    value: _viewModel.aiSubtitleProgress,
                  ),
                ),
              if (_viewModel.isGeneratingAiSubtitles) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _viewModel.cancelAutoVietsub,
                    icon: const Icon(Icons.stop_circle_outlined, size: 16),
                    label: const Text('Hủy tạo Vietsub AI'),
                  ),
                ),
              ],
              if (_viewModel.aiDubAutoplayBlocked) ...[
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: _viewModel.unlockAiDubAudio,
                  icon: const Icon(Icons.volume_up_rounded, size: 18),
                  label: const Text('Bấm để bật âm thanh lồng tiếng'),
                ),
              ],
              RepaintBoundary(
                child: ValueListenableBuilder<String?>(
                  valueListenable: _viewModel.aiDubActiveCueNotifier,
                  builder: (context, activeText, _) {
                    if (activeText == null || activeText.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    return Container(
                      margin: const EdgeInsets.only(top: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppTheme.surfaceElevated,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppTheme.primary.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Text(
                        activeText,
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (_viewModel.aiDubError != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0x33F59E0B),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0x66F59E0B)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        _viewModel.aiDubError!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (dubState == AiDubState.error &&
                          _viewModel.selectedSubtitle != null) ...[
                        FilledButton.tonalIcon(
                          onPressed: () => _viewModel.toggleAiDubbing(true),
                          icon: const Icon(Icons.refresh_rounded, size: 16),
                          label: const Text('Thử lại lồng tiếng'),
                        ),
                        const SizedBox(height: 6),
                      ],
                      if (_viewModel.capabilities.supportsSubtitles &&
                          _viewModel.capabilities.supportsAiDubbing &&
                          _viewModel.offlineRecord == null) ...[
                        FilledButton.tonalIcon(
                          onPressed: _viewModel.isGeneratingAiSubtitles
                              ? null
                              : () => _viewModel.generateAutoVietsubFromAudio(
                                    autoEnableDub: true,
                                  ),
                          icon: const Icon(Icons.graphic_eq_rounded, size: 16),
                          label: const Text('Tạo Vietsub AI từ âm thanh'),
                        ),
                        const SizedBox(height: 6),
                      ],
                      OutlinedButton.icon(
                        onPressed: () =>
                            _showExternalSubtitleDialog(autoEnableDub: true),
                        icon: const Icon(Icons.subtitles_outlined, size: 16),
                        label: const Text('Nạp phụ đề ngoài'),
                      ),
                    ],
                  ),
                ),
              ],
              const Divider(height: 28, color: Colors.white12),
              const _PanelSectionLabel('Giọng đọc'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final voice in AiDubVoiceProfile.values)
                    ChoiceChip(
                      label: Text(voice.label),
                      selected: _viewModel.aiDubVoice == voice,
                      onSelected: (_) => _viewModel.setAiDubVoice(voice),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              const _PanelSectionLabel('Tốc độ đọc'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final speed in kAiDubSpeechRatePresets)
                    ChoiceChip(
                      label: Text(
                        '${speed == speed.roundToDouble() ? speed.toInt() : speed}x',
                      ),
                      selected: (_viewModel.aiDubSpeechRate - speed).abs() < 0.01,
                      onSelected: (_) => _viewModel.setAiDubSpeechRate(speed),
                    ),
                ],
              ),
              const Divider(height: 28, color: Colors.white12),
              Text(
                'Âm lượng giọng đọc: ${(_viewModel.aiDubVolume * 100).round()}%',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              TvFriendlySlider(
                builder: (context, focusNode) => Slider(
                  focusNode: focusNode,
                  min: 0.2,
                  max: 1.0,
                  divisions: 8,
                  value: _viewModel.aiDubVolume.clamp(0.2, 1.0),
                  onChanged: _viewModel.setAiDubVolume,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Âm lượng gốc khi đọc: ${(_viewModel.aiDubOriginalDuckRatio * 100).round()}%',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              TvFriendlySlider(
                builder: (context, focusNode) => Slider(
                  focusNode: focusNode,
                  min: 0.0,
                  max: 0.6,
                  divisions: 6,
                  value: _viewModel.aiDubOriginalDuckRatio.clamp(0.0, 0.6),
                  onChanged: _viewModel.setAiDubOriginalDuckRatio,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _showQualityUpgradePrompt(String label) async {
    await _runWithModalGuard(() async {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Chất lượng dành cho gói nâng cấp'),
          content: Text(
            'Tài khoản miễn phí hỗ trợ tối đa 720p. Nâng cấp gói Tiêu chuẩn hoặc Premium để mở khóa $label.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Đóng'),
            ),
            FilledButton(
              onPressed: () async {
                Navigator.of(dialogContext).pop();
                await context.push('/plans');
                if (mounted) {
                  await _viewModel.refreshEntitlementAndUnlocks();
                }
              },
              child: const Text('Xem gói cước'),
            ),
          ],
        ),
      );
    });
  }

  Widget _buildSettingsPanelContent() {
    final snapshot = _viewModel.playerSnapshot;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPanelHeader(title: 'Cài đặt phát'),
        const Divider(height: 1, color: Colors.white12),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (_viewModel.videoQualities.length > 1) ...[
                const _PanelSectionLabel('Chất lượng video'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final q in _viewModel.videoQualities)
                      ChoiceChip(
                        avatar: _viewModel.isQualityLocked(q)
                            ? const Icon(
                                Icons.lock_outline,
                                size: 15,
                                color: AppTheme.primary,
                              )
                            : null,
                        label: Text(
                          _viewModel.isQualityLocked(q)
                              ? '${q.label} · VIP'
                              : q.label,
                        ),
                        selected: q.id == _viewModel.selectedQualityId,
                        onSelected: (_) async {
                          final applied =
                              await _viewModel.selectVideoQuality(q.id);
                          if (!applied && mounted) {
                            _closePanel();
                            await _showQualityUpgradePrompt(q.label);
                          }
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 18),
              ],
              if (_viewModel.audioTracks.length > 1) ...[
                const _PanelSectionLabel('Âm thanh'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final track in _viewModel.audioTracks)
                      ChoiceChip(
                        label: Text(track.label),
                        selected: track.id == _viewModel.selectedAudioTrackId,
                        onSelected: (_) => _viewModel.selectAudioTrack(track.id),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
              ],
              const _PanelSectionLabel('Tốc độ phát'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final speed in const [0.75, 1.0, 1.25, 1.5, 2.0])
                    ChoiceChip(
                      label: Text('${speed}x'),
                      selected: (snapshot.playbackSpeed - speed).abs() < 0.01,
                      onSelected: (_) => _viewModel.setSpeed(speed),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              const _PanelSectionLabel('Tỷ lệ khung hình'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final mode in VideoFitMode.values)
                    ChoiceChip(
                      label: Text(mode.label),
                      selected: _viewModel.fitMode == mode,
                      onSelected: (_) => _viewModel.setFitMode(mode),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              const _PanelSectionLabel('Hẹn giờ tắt'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final preset in SleepTimerPreset.values)
                    ChoiceChip(
                      label: Text(preset.label),
                      selected: _viewModel.sleepTimerPreset == preset,
                      onSelected: (_) => _viewModel.setSleepTimer(preset),
                    ),
                ],
              ),
              if (_viewModel.hasNextEpisode) ...[
                const SizedBox(height: 14),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Tự động chuyển tập tiếp theo'),
                  value: _viewModel.autoNextEnabled,
                  onChanged: _viewModel.setAutoNextEnabled,
                ),
              ],
              const Divider(height: 28, color: Colors.white12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.keyboard_outlined),
                title: const Text('Phím tắt trình phát'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  _closePanel();
                  _showShortcutsDialog();
                },
              ),
            ],
          ),
        ),
      ],
    );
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
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: _viewModel.retryCurrentPlayback,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Thử lại'),
                        ),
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

  Widget _buildPlayerCanvas(BuildContext context, Size screenSize) {
    final capabilities = _viewModel.capabilities;
    if (!capabilities.supportsNativeControls) {
      return _buildEmbedPlayerCanvas(context, screenSize, capabilities);
    }

    final snapshot = _viewModel.playerSnapshot;
    final isFullscreen = _viewModel.isFullscreen;
    final isTouch = _isTouchPlatform;
    final effectivePanel = _isPanelAllowed(_activePanel, capabilities)
        ? _activePanel
        : _WatchOverlayPanel.none;
    final hasPanelOpen = effectivePanel != _WatchOverlayPanel.none;
    final showHud = _viewModel.areControlsVisible || hasPanelOpen;
    final showUnlock = _viewModel.isUnlockChipVisible;
    final episodeCount = _viewModel.detail?.allEpisodes.length ?? 0;
    final hasMultipleEpisodes = episodeCount > 1;
    final shouldHideCursor =
        !isTouch && !showHud && !hasPanelOpen && snapshot.isPlaying;

    return MouseRegion(
      cursor: shouldHideCursor ? SystemMouseCursors.none : MouseCursor.defer,
      onHover: isTouch ? null : (_) => _viewModel.onUserInteraction(),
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
                            fit: _viewModel.fitMode.boxFit,
                            subtitleStyle: _viewModel.subtitleStyle,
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
                      onVerticalDragStart: isTouch && !_viewModel.isTouchLocked
                          ? (details) {
                              _dragIsLeftHalf =
                                  details.localPosition.dx <
                                  constraints.maxWidth / 2;
                            }
                          : null,
                      onVerticalDragUpdate: isTouch && !_viewModel.isTouchLocked
                          ? (details) {
                              final delta = -details.delta.dy / 220.0;
                              if (delta.abs() < 0.002) return;
                              if (_dragIsLeftHalf) {
                                _viewModel.adjustBrightnessByDelta(delta);
                              } else {
                                _viewModel.adjustVolumeByDelta(delta);
                              }
                            }
                          : null,
                      child: const SizedBox.expand(),
                    ),
                  ),
                Center(
                  child: AnimatedSwitcher(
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
                                onPressed: () => _viewModel.seekBySeconds(-10),
                              ),
                              const SizedBox(width: 24),
                              _GlassCircleButton(
                                tooltip: snapshot.isPlaying ? 'Tạm dừng' : 'Phát',
                                icon: snapshot.isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                iconColor: AppTheme.primary,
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
                                onPressed: () => _viewModel.seekBySeconds(10),
                              ),
                            ],
                          )
                        : const SizedBox.shrink(
                            key: ValueKey('touch-center-hidden'),
                          ),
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
                Align(
                  alignment: _viewModel.seekFeedbackIsForward
                      ? const Alignment(0.55, 0)
                      : const Alignment(-0.55, 0),
                  child: IgnorePointer(
                    child: AnimatedSwitcher(
                      duration: AppMotion.duration(context, AppMotion.fast),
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
                      child: _viewModel.seekFeedbackLabel != null
                          ? DecoratedBox(
                              key: ValueKey(_viewModel.seekFeedbackLabel),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.72),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: AppTheme.borderSubtle),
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
                                      _viewModel.seekFeedbackIsForward
                                          ? Icons.forward_10
                                          : Icons.replay_10,
                                      color: AppTheme.primary,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      _viewModel.seekFeedbackLabel!,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : const SizedBox.shrink(key: ValueKey('seek-off')),
                    ),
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
                        child: ValueListenableBuilder<String?>(
                          valueListenable: _viewModel.playerNoticeNotifier,
                          builder: (context, notice, _) {
                            return AnimatedSwitcher(
                              duration:
                                  AppMotion.duration(context, AppMotion.fast),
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
                        ),
                      ),
                    ),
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
                        : (_viewModel.isInIntroWindow &&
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
                  child: IgnorePointer(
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
                        child: _TopCinemaBar(
                          title: _primaryTitle(),
                          subtitle: _secondarySubtitle(),
                          sleepTimerRemainingListenable:
                              _viewModel.sleepTimerRemainingNotifier,
                          isDesktop: !isTouch && !PlatformInfo.isWeb,
                          isWeb: PlatformInfo.isWeb,
                          isTouch: isTouch,
                          showPip: (isTouch || PlatformInfo.isWeb) &&
                              capabilities.supportsNativeControls,
                          isAlwaysOnTop: _viewModel.isAlwaysOnTop,
                          onBack: _handleBack,
                          onToggleAlwaysOnTop: _viewModel.toggleAlwaysOnTop,
                          onEnterPip: _viewModel.enterPictureInPicture,
                          onLockTouch: () => _viewModel.setTouchLocked(true),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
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
                        child: _BottomCinemaBar(
                          snapshot: snapshot,
                          playbackSnapshotListenable:
                              _viewModel.playbackSnapshotNotifier,
                          scrubberFocusNode: _scrubberFocusNode,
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
                          hasSubtitles: capabilities.supportsSubtitles,
                          isSubtitlesOpen:
                              effectivePanel == _WatchOverlayPanel.subtitles,
                          isSubtitleActive: _viewModel.selectedSubtitle != null,
                          hasAiDub: capabilities.supportsAiDubbing,
                          isAiDubOpen:
                              effectivePanel == _WatchOverlayPanel.aiDub,
                          isAiDubActive: _viewModel.isAiDubbingEnabled,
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
                          onInteract: _viewModel.onUserInteraction,
                        ),
                      ),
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
                      child: IgnorePointer(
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
                            child: ActionChip(
                              avatar: const Icon(
                                Icons.lock_open,
                                size: 18,
                                color: AppTheme.primary,
                              ),
                              label: const Text('Mở khóa cảm ứng'),
                              backgroundColor:
                                  Colors.black.withValues(alpha: 0.78),
                              side: BorderSide(
                                color: AppTheme.primary.withValues(alpha: 0.6),
                              ),
                              onPressed: () => _viewModel.setTouchLocked(false),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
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
      if (_viewModel.isTouchLocked) {
        _viewModel.setTouchLocked(false);
        return KeyEventResult.handled;
      }
      if (_activePanel != _WatchOverlayPanel.none) {
        _closePanel();
        return KeyEventResult.handled;
      }
      if (_viewModel.isFullscreen &&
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
        isRepeat &&
        _isScrubbingViaArrows &&
        _activePanel == _WatchOverlayPanel.none &&
        !_isModalDialogOpen) {
      if (key == LogicalKeyboardKey.arrowLeft) {
        unawaited(_viewModel.seekBySeconds(-10));
        _showCenterFlash(Icons.replay_10);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        unawaited(_viewModel.seekBySeconds(10));
        _showCenterFlash(Icons.forward_10);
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
        unawaited(_viewModel.seekBySeconds(-10));
        _showCenterFlash(Icons.replay_10);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        _isScrubbingViaArrows = true;
        unawaited(_viewModel.seekBySeconds(10));
        _showCenterFlash(Icons.forward_10);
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

    if (isRepeat || _activePanel != _WatchOverlayPanel.none) {
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.keyF) {
      _viewModel.toggleFullscreen();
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
    if (key == LogicalKeyboardKey.slash &&
        HardwareKeyboard.instance.isShiftPressed) {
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

  Widget _buildWatchHubTitleCard(TitleDetail detail) {
    final currentEp = _viewModel.currentEpisode;
    final capabilities = _viewModel.capabilities;
    final avgRating = _viewModel.reviewsResponse?.userSummary.averageRating ??
        detail.rating;
    final synopsis = detail.synopsis?.trim() ?? '';
    final canExpandSynopsis = synopsis.length > 180;
    final sources = _viewModel.availableSources;

    return RepaintBoundary(
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.borderSubtle),
        ),
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      detail.title,
                      style: const TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    if (detail.originalTitle != null &&
                        detail.originalTitle!.trim().isNotEmpty &&
                        detail.originalTitle!.trim().toLowerCase() !=
                            detail.title.trim().toLowerCase()) ...[
                      const SizedBox(height: 3),
                      Text(
                        detail.originalTitle!,
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (avgRating != null && avgRating > 0) ...[
                const SizedBox(width: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.navIndicator,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: AppTheme.primary.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.star_rounded,
                        size: 16,
                        color: AppTheme.primary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        avgRating.toStringAsFixed(1),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (currentEp != null)
                _MetaBadge('Đang phát: Tập ${currentEp.episodeNumber}'),
              if (detail.releaseYear != null)
                _MetaBadge('${detail.releaseYear}'),
              if (detail.quality != null && detail.quality!.isNotEmpty)
                _MetaBadge(detail.quality!),
              if (detail.ageRating != null && detail.ageRating!.isNotEmpty)
                _MetaBadge(detail.ageRating!),
              for (final genre in detail.genres.take(4))
                _MetaBadge(genre.name),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _viewModel.isTogglingWatchlist
                    ? null
                    : _viewModel.toggleWatchlist,
                icon: Icon(
                  _viewModel.isInWatchlist
                      ? Icons.bookmark_rounded
                      : Icons.bookmark_add_outlined,
                  size: 18,
                  color: _viewModel.isInWatchlist ? AppTheme.primary : null,
                ),
                label: Text(_viewModel.isInWatchlist ? 'Đã lưu' : 'Lưu phim'),
              ),
              if (capabilities.supportsDownload && currentEp != null)
                OutlinedButton.icon(
                  onPressed: _viewModel.isDownloadingCurrentEpisode ||
                          _viewModel.isCurrentEpisodeDownloaded
                      ? null
                      : _handleDownloadCurrentEpisode,
                  icon: _viewModel.isDownloadingCurrentEpisode
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          _viewModel.isCurrentEpisodeDownloaded
                              ? Icons.download_done_rounded
                              : Icons.download_rounded,
                          size: 18,
                          color: _viewModel.isCurrentEpisodeDownloaded
                              ? AppTheme.primary
                              : null,
                        ),
                  label: Text(
                    _viewModel.isDownloadingCurrentEpisode
                        ? 'Đang tải ${((_viewModel.currentEpisodeDownloadProgress ?? 0) * 100).round()}%'
                        : _viewModel.isCurrentEpisodeDownloaded
                            ? 'Đã tải tập này'
                            : 'Tải tập này',
                  ),
                ),
              OutlinedButton.icon(
                onPressed: _copyShareLink,
                icon: const Icon(Icons.share_outlined, size: 18),
                label: const Text('Chia sẻ'),
              ),
              if (widget.watchPartyRepository != null &&
                  capabilities.supportsWatchParty)
                OutlinedButton.icon(
                  onPressed: () => _togglePanel(_WatchOverlayPanel.watchParty),
                  icon: const Icon(Icons.groups_outlined, size: 18),
                  label: Text(
                    _viewModel.watchPartyRoom != null
                        ? 'Xem chung (${_viewModel.watchPartyParticipants.length})'
                        : 'Xem chung',
                  ),
                ),
              if (capabilities.supportsSubtitles)
                OutlinedButton.icon(
                  onPressed: () => _togglePanel(_WatchOverlayPanel.subtitles),
                  icon: const Icon(Icons.subtitles_outlined, size: 18),
                  label: Text(
                    _viewModel.selectedSubtitle != null
                        ? 'Phụ đề · Bật'
                        : 'Phụ đề',
                  ),
                ),
              if (capabilities.supportsAiDubbing)
                OutlinedButton.icon(
                  onPressed: () => _togglePanel(_WatchOverlayPanel.aiDub),
                  icon: const Icon(Icons.record_voice_over_outlined, size: 18),
                  label: Text(
                    _viewModel.aiDubState == AiDubState.error &&
                            _viewModel.aiDubError != null
                        ? 'Lồng tiếng AI · Lỗi'
                        : _viewModel.isAiDubbingEnabled
                            ? 'Lồng tiếng AI · Bật'
                            : 'Lồng tiếng AI',
                  ),
                ),
              if (widget.commercialRepository != null)
                OutlinedButton.icon(
                  onPressed: _openBrokenStreamReportDialog,
                  icon: const Icon(Icons.report_problem_outlined, size: 18),
                  label: const Text('Báo lỗi'),
                ),
              TextButton.icon(
                onPressed: () => context.push(buildTitleRoute(detail.slug)),
                icon: const Icon(Icons.info_outline_rounded, size: 18),
                label: const Text('Chi tiết phim'),
              ),
            ],
          ),
          if (sources.length > 1) ...[
            const SizedBox(height: 14),
            const _PanelSectionLabel('Máy chủ phát'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < sources.length; i++)
                  ChoiceChip(
                    label: Text(
                      formatPlaybackServerDisplayLabel(sources[i], i),
                    ),
                    selected: sources[i].id == _viewModel.selectedSourceId,
                    onSelected: (_) => _viewModel.switchServer(sources[i].id),
                  ),
              ],
            ),
          ],
          if (synopsis.isNotEmpty) ...[
            const SizedBox(height: 14),
            AnimatedSize(
              duration: AppMotion.duration(context, AppMotion.medium),
              curve: AppMotion.easeOut,
              alignment: Alignment.topLeft,
              child: Text(
                synopsis,
                maxLines: _synopsisExpanded ? null : 3,
                overflow: _synopsisExpanded
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  height: 1.5,
                  color: AppTheme.textSecondary,
                ),
              ),
            ),
            if (canExpandSynopsis)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () =>
                      setState(() => _synopsisExpanded = !_synopsisExpanded),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.only(top: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(_synopsisExpanded ? 'Thu gọn' : 'Xem thêm'),
                ),
              ),
          ],
        ],
      ),
    ),
    );
  }

  Widget _buildWatchHubEpisodesCard(TitleDetail detail) {
    final episodes = detail.allEpisodes;
    final currentEp = _viewModel.currentEpisode;
    final trimmedFilter = _episodeFilter.trim().toLowerCase();
    final filtered = trimmedFilter.isEmpty
        ? episodes
        : episodes
            .where(
              (ep) =>
                  '${ep.episodeNumber}'.contains(trimmedFilter) ||
                  ep.title.toLowerCase().contains(trimmedFilter),
            )
            .toList(growable: false);

    final useRanges =
        trimmedFilter.isEmpty && episodes.length > _episodeRangeSize;
    final rangeCount =
        useRanges ? (episodes.length / _episodeRangeSize).ceil() : 1;
    final safeRangeIndex =
        _selectedEpisodeRangeIndex.clamp(0, rangeCount > 0 ? rangeCount - 1 : 0);

    final rangeSlice = useRanges
        ? filtered.sublist(
            safeRangeIndex * _episodeRangeSize,
            ((safeRangeIndex + 1) * _episodeRangeSize).clamp(0, filtered.length),
          )
        : filtered;

    const previewLimit = 24;
    final filterOverCap =
        trimmedFilter.isNotEmpty && filtered.length > _episodeRangeSize;
    final visibleEpisodes = filterOverCap
        ? (_episodesFilterExpanded
            ? filtered
            : filtered.take(_episodeRangeSize).toList(growable: false))
        : ((!_episodesHubExpanded && rangeSlice.length > previewLimit)
            ? rangeSlice.take(previewLimit).toList(growable: false)
            : rangeSlice);

    return RepaintBoundary(
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.borderSubtle),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Chọn tập',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              if (currentEp != null)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppTheme.navIndicator,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${currentEp.episodeNumber}/${episodes.length}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.primary,
                    ),
                  ),
                ),
            ],
          ),
          if (episodes.length > 12) ...[
            const SizedBox(height: 12),
            TextField(
              onChanged: (value) => setState(() {
                _episodeFilter = value;
                _episodesFilterExpanded = false;
              }),
              decoration: const InputDecoration(
                hintText: 'Tìm nhanh số tập...',
                isDense: true,
                prefixIcon: Icon(Icons.search, size: 18),
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
            ),
          ],
          if (useRanges) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < rangeCount; i++)
                  ChoiceChip(
                    label: Text(
                      '${i * _episodeRangeSize + 1}–${((i + 1) * _episodeRangeSize).clamp(0, episodes.length)}',
                    ),
                    selected: safeRangeIndex == i,
                    onSelected: (_) =>
                        setState(() => _selectedEpisodeRangeIndex = i),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              const spacing = 8.0;
              final columns = constraints.maxWidth >= 340 ? 4 : 3;
              final tileWidth =
                  ((constraints.maxWidth - spacing * (columns - 1)) / columns)
                      .clamp(56.0, 120.0);

              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (final ep in visibleEpisodes)
                    _EpisodeTileButton(
                      width: tileWidth,
                      episodeNumber: ep.episodeNumber,
                      selected: ep.id == currentEp?.id,
                      isLocked: _viewModel.isEpisodeLockedInList(ep),
                      isUnlockedByCoins:
                          _viewModel.isEpisodeUnlockedByCoins(ep),
                      onTap: () => _viewModel.switchEpisode(ep),
                    ),
                ],
              );
            },
          ),
          if (filterOverCap) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => setState(
                () => _episodesFilterExpanded = !_episodesFilterExpanded,
              ),
              icon: Icon(
                _episodesFilterExpanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
              ),
              label: Text(
                _episodesFilterExpanded
                    ? 'Thu gọn danh sách tập'
                    : 'Xem thêm (${filtered.length - _episodeRangeSize} tập)',
              ),
            ),
          ] else if (rangeSlice.length > previewLimit) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () =>
                  setState(() => _episodesHubExpanded = !_episodesHubExpanded),
              icon: Icon(
                _episodesHubExpanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
              ),
              label: Text(
                _episodesHubExpanded
                    ? 'Thu gọn danh sách tập'
                    : 'Xem toàn bộ ${rangeSlice.length} tập',
              ),
            ),
          ],
        ],
      ),
    ),
    );
  }

  Widget _buildRelatedTitlesCard(TitleDetail detail) {
    if (detail.relatedTitles.isEmpty) return const SizedBox.shrink();

    return RepaintBoundary(
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.borderSubtle),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Phim tương tự',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: AppTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 12),
            for (final item in detail.relatedTitles.take(6))
              TvFocusable(
                trackHover: false,
                borderRadius: BorderRadius.circular(10),
                onTap: () => context.push(buildTitleRoute(item.slug)),
              builder: (context, isFocused, isHovered) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 52,
                        height: 74,
                        child: () {
                          final posterUrl = resolveDisplayImageUrl(
                            item.posterUrl,
                            apiBaseUrl: widget.authSession.apiBaseUrl,
                            maxWidth: kIsWeb ? 160 : null,
                            maxHeight: kIsWeb ? 240 : null,
                            fit: kIsWeb ? 'cover' : null,
                          );
                          return posterUrl != null
                              ? FadeInNetworkImage(
                                  url: posterUrl,
                                  fit: BoxFit.cover,
                                  cacheHeight: kIsWeb ? null : 240,
                                  filterQuality: FilterQuality.low,
                                  errorBuilder: (_, _, _) => const ColoredBox(
                                    color: AppTheme.surfaceElevated,
                                    child: Icon(
                                      Icons.movie_outlined,
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                )
                              : const ColoredBox(
                                  color: AppTheme.surfaceElevated,
                                  child: Icon(
                                    Icons.movie_outlined,
                                    color: AppTheme.textSecondary,
                                  ),
                                );
                        }(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            [
                              if (item.releaseYear != null) '${item.releaseYear}',
                              if (item.quality != null &&
                                  item.quality!.isNotEmpty)
                                item.quality!,
                              if (item.episodeCurrent != null &&
                                  item.episodeCurrent!.isNotEmpty)
                                item.episodeCurrent!,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
    );
  }

  Widget _buildWatchHubLoadingSkeleton(bool isWide) {
    const titleSkeleton = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SkeletonBox(width: 280, height: 26, borderRadius: 6),
        SizedBox(height: 12),
        SkeletonBox(width: double.infinity, height: 84, borderRadius: 12),
        SizedBox(height: 16),
        SkeletonBox(width: double.infinity, height: 140, borderRadius: 12),
      ],
    );
    const sideSkeleton = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SkeletonBox(height: 180, borderRadius: 12),
        SizedBox(height: 16),
        SkeletonBox(height: 140, borderRadius: 12),
      ],
    );

    return SkeletonPulseScope(
      child: isWide
          ? const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 7, child: titleSkeleton),
                SizedBox(width: 22),
                SizedBox(width: 390, child: sideSkeleton),
              ],
            )
          : titleSkeleton,
    );
  }

  Widget _buildWindowedWatchHub(BuildContext context, Size screenSize) {
    final playerHeight =
        math.min(screenSize.height * 0.72, screenSize.width * 9 / 16).clamp(
              240.0,
              680.0,
            );
    final detail = _viewModel.detail;
    final isWide = screenSize.width >= 1000;
    final horizontalPadding = screenSize.width >= 900 ? 24.0 : 14.0;

    return SingleChildScrollView(
      controller: _hubScrollController,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: double.infinity,
            height: playerHeight,
            child: _buildPlayerCanvas(
              context,
              Size(screenSize.width, playerHeight),
            ),
          ),
          if (detail != null)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1420),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPadding,
                    18,
                    horizontalPadding,
                    32,
                  ),
                  child: isWide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 7,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _buildWatchHubTitleCard(detail),
                                  const SizedBox(height: 18),
                                  RepaintBoundary(
                                    child: WatchCommunitySection(
                                      viewModel: _viewModel,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 22),
                            SizedBox(
                              width: 390,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (detail.allEpisodes.isNotEmpty) ...[
                                    _buildWatchHubEpisodesCard(detail),
                                    const SizedBox(height: 18),
                                  ],
                                  _buildRelatedTitlesCard(detail),
                                ],
                              ),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildWatchHubTitleCard(detail),
                            if (detail.allEpisodes.isNotEmpty) ...[
                              const SizedBox(height: 16),
                              _buildWatchHubEpisodesCard(detail),
                            ],
                            const SizedBox(height: 16),
                            RepaintBoundary(
                              child: WatchCommunitySection(
                                viewModel: _viewModel,
                              ),
                            ),
                            if (detail.relatedTitles.isNotEmpty) ...[
                              const SizedBox(height: 16),
                              _buildRelatedTitlesCard(detail),
                            ],
                          ],
                        ),
                ),
              ),
            )
          else if (_viewModel.isLoading)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1420),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPadding,
                    18,
                    horizontalPadding,
                    32,
                  ),
                  child: _buildWatchHubLoadingSkeleton(isWide),
                ),
              ),
            ),
        ],
      ),
    );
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
            child: Scaffold(
              backgroundColor:
                  isFullscreen || isOffline ? Colors.black : AppTheme.background,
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

class _MetaBadge extends StatelessWidget {
  const _MetaBadge(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AppTheme.textSecondary,
        ),
      ),
    );
  }
}

class _EpisodeTileButton extends StatelessWidget {
  const _EpisodeTileButton({
    required this.width,
    required this.episodeNumber,
    required this.selected,
    this.isLocked = false,
    this.isUnlockedByCoins = false,
    required this.onTap,
  });

  final double width;
  final int episodeNumber;
  final bool selected;
  final bool isLocked;
  final bool isUnlockedByCoins;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: 40,
      child: Material(
        color: selected ? AppTheme.navIndicator : AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected ? AppTheme.primary : AppTheme.borderSubtle,
                width: selected ? 1.4 : 1.0,
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (selected) ...[
                  const Icon(
                    Icons.play_arrow_rounded,
                    size: 15,
                    color: AppTheme.primary,
                  ),
                  const SizedBox(width: 2),
                ] else if (isLocked) ...[
                  const Icon(
                    Icons.lock_outline,
                    size: 13,
                    color: AppTheme.primary,
                  ),
                  const SizedBox(width: 3),
                ] else if (isUnlockedByCoins) ...[
                  const Icon(
                    Icons.check_circle_outline,
                    size: 13,
                    color: Colors.greenAccent,
                  ),
                  const SizedBox(width: 3),
                ],
                Flexible(
                  child: Text(
                    'Tập $episodeNumber',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color:
                          selected ? AppTheme.primary : AppTheme.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EpisodeUnlockGateOverlay extends StatelessWidget {
  const _EpisodeUnlockGateOverlay({
    required this.details,
    required this.currentBalance,
    required this.isUnlockingWithCoins,
    required this.isStartingAd,
    required this.isClaimingAd,
    required this.activeAdSession,
    required this.adCountdownSeconds,
    this.errorMessage,
    required this.hasMultipleEpisodes,
    required this.onUnlockWithCoins,
    required this.onStartRewardAd,
    required this.onCompleteRewardAd,
    required this.onCancelRewardAd,
    required this.onOpenPlans,
    required this.onOpenEpisodes,
  });

  final LockedEpisodeDetails details;
  final int currentBalance;
  final bool isUnlockingWithCoins;
  final bool isStartingAd;
  final bool isClaimingAd;
  final AdRewardSession? activeAdSession;
  final int adCountdownSeconds;
  final String? errorMessage;
  final bool hasMultipleEpisodes;
  final VoidCallback onUnlockWithCoins;
  final VoidCallback onStartRewardAd;
  final VoidCallback onCompleteRewardAd;
  final VoidCallback onCancelRewardAd;
  final VoidCallback onOpenPlans;
  final VoidCallback onOpenEpisodes;

  @override
  Widget build(BuildContext context) {
    final canAffordCoins = currentBalance >= details.requiredCoins;

    return Container(
      color: Colors.black.withValues(alpha: 0.9),
      padding: const EdgeInsets.fromLTRB(20, 62, 20, 20),
      child: Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Card(
              color: AppTheme.surface,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: AppTheme.navIndicator,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.lock_outline_rounded,
                        color: AppTheme.primary,
                        size: 26,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Mở khóa Tập ${details.episodeNumber}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Miễn phí ${details.freeEpisodeLimit} tập đầu. Mở khóa tập này bằng ${details.requiredCoins} Xu (hiện có $currentBalance Xu) hoặc xem quảng cáo ngắn.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppTheme.textSecondary,
                        height: 1.4,
                      ),
                    ),
                    if (errorMessage != null && errorMessage!.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        errorMessage!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.redAccent,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                    if (activeAdSession != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppTheme.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              activeAdSession!.adSlot?.title ??
                                  'Nhà tài trợ đồng hành',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13.5,
                              ),
                            ),
                            const SizedBox(height: 8),
                            LinearProgressIndicator(
                              value: activeAdSession!.minWatchSeconds > 0
                                  ? ((activeAdSession!.minWatchSeconds -
                                              adCountdownSeconds) /
                                          activeAdSession!.minWatchSeconds)
                                      .clamp(0.0, 1.0)
                                  : 1.0,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              adCountdownSeconds > 0
                                  ? 'Vui lòng xem thêm ${adCountdownSeconds}s để mở khóa'
                                  : 'Đã hoàn tất! Nhấn nhận +${activeAdSession!.rewardCoins} Xu để phát ngay',
                              style: TextStyle(
                                fontSize: 12,
                                color: adCountdownSeconds > 0
                                    ? AppTheme.textSecondary
                                    : Colors.greenAccent,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                TextButton(
                                  onPressed:
                                      isClaimingAd ? null : onCancelRewardAd,
                                  child: const Text('Hủy'),
                                ),
                                const SizedBox(width: 8),
                                FilledButton(
                                  onPressed:
                                      (adCountdownSeconds > 0 || isClaimingAd)
                                          ? null
                                          : onCompleteRewardAd,
                                  child: Text(
                                    isClaimingAd
                                        ? 'Đang mở...'
                                        : adCountdownSeconds > 0
                                            ? 'Chờ ${adCountdownSeconds}s'
                                            : 'Nhận +${activeAdSession!.rewardCoins} Xu & Mở tập',
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ] else ...[
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: (!canAffordCoins || isUnlockingWithCoins)
                              ? null
                              : onUnlockWithCoins,
                          icon: const Icon(Icons.monetization_on_outlined),
                          label: Text(
                            isUnlockingWithCoins
                                ? 'Đang mở khóa...'
                                : 'Mở khóa bằng ${details.requiredCoins} Xu',
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: isStartingAd ? null : onStartRewardAd,
                          icon: const Icon(Icons.ondemand_video_outlined),
                          label: Text(
                            isStartingAd
                                ? 'Đang chuẩn bị quảng cáo...'
                                : 'Xem quảng cáo nhận +${details.adRewardCoins} Xu (${details.adMinWatchSeconds}s)',
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 10,
                        runSpacing: 6,
                        alignment: WrapAlignment.center,
                        children: [
                          TextButton.icon(
                            onPressed: onOpenPlans,
                            icon: const Icon(
                              Icons.workspace_premium_outlined,
                              size: 18,
                            ),
                            label: const Text('Đăng ký Premium'),
                          ),
                          if (hasMultipleEpisodes)
                            TextButton(
                              onPressed: onOpenEpisodes,
                              child: const Text('Chọn tập khác'),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PanelSectionLabel extends StatelessWidget {
  const _PanelSectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: AppTheme.textPrimary,
      ),
    );
  }
}

class _DockedEmbedTopBar extends StatelessWidget {
  const _DockedEmbedTopBar({
    required this.title,
    this.subtitle,
    required this.sources,
    required this.selectedSourceId,
    required this.hasEpisodes,
    this.currentEpisodeNumber,
    required this.totalEpisodes,
    required this.isEpisodesOpen,
    required this.hasNextEpisode,
    required this.hasCommunity,
    required this.isCommunityOpen,
    required this.communityCount,
    required this.isDesktop,
    required this.isAlwaysOnTop,
    required this.isFullscreen,
    required this.onBack,
    required this.onSourceMenuOpened,
    required this.onSourceMenuCanceled,
    required this.onSourceChanged,
    required this.onToggleEpisodes,
    required this.onNextEpisode,
    required this.onToggleCommunity,
    required this.onToggleAlwaysOnTop,
    required this.onToggleFullscreen,
  });

  final String title;
  final String? subtitle;
  final List<PlaybackSource> sources;
  final String? selectedSourceId;
  final bool hasEpisodes;
  final int? currentEpisodeNumber;
  final int totalEpisodes;
  final bool isEpisodesOpen;
  final bool hasNextEpisode;
  final bool hasCommunity;
  final bool isCommunityOpen;
  final int communityCount;
  final bool isDesktop;
  final bool isAlwaysOnTop;
  final bool isFullscreen;
  final VoidCallback onBack;
  final VoidCallback onSourceMenuOpened;
  final VoidCallback onSourceMenuCanceled;
  final ValueChanged<String> onSourceChanged;
  final VoidCallback onToggleEpisodes;
  final VoidCallback onNextEpisode;
  final VoidCallback onToggleCommunity;
  final VoidCallback onToggleAlwaysOnTop;
  final VoidCallback onToggleFullscreen;

  String _activeSourceLabel() {
    final idx = sources.indexWhere((s) => s.id == selectedSourceId);
    if (idx < 0) return 'Máy chủ';
    return formatPlaybackServerDisplayLabel(sources[idx], idx);
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF0C1018),
      child: Container(
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: Colors.white12)),
        ),
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: 48,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth >= 680;
                final showCommunityCount =
                    constraints.maxWidth >= 780 && communityCount > 0;
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      _DockedIconButton(
                        tooltip: 'Quay lại',
                        icon: Icons.arrow_back_rounded,
                        onPressed: onBack,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.textPrimary,
                                height: 1.15,
                              ),
                            ),
                            if (subtitle != null)
                              Text(
                                subtitle!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  color: AppTheme.textPrimary
                                      .withValues(alpha: 0.7),
                                  height: 1.15,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      if (sources.length > 1) ...[
                        PopupMenuButton<String>(
                          tooltip: 'Đổi máy chủ phát',
                          initialValue: selectedSourceId,
                          onOpened: onSourceMenuOpened,
                          onCanceled: onSourceMenuCanceled,
                          onSelected: onSourceChanged,
                          itemBuilder: (context) => [
                            for (var i = 0; i < sources.length; i++)
                              PopupMenuItem<String>(
                                value: sources[i].id,
                                child: Text(
                                  formatPlaybackServerDisplayLabel(
                                    sources[i],
                                    i,
                                  ),
                                ),
                              ),
                          ],
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 140),
                            child: _PlayerPillButton(
                              icon: Icons.dns_outlined,
                              label: isWide ? _activeSourceLabel() : null,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (hasEpisodes) ...[
                        Tooltip(
                          message: 'Danh sách tập',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: onToggleEpisodes,
                            child: _PlayerPillButton(
                              icon: Icons.view_list_rounded,
                              label: isWide
                                  ? (currentEpisodeNumber != null
                                      ? 'Tập $currentEpisodeNumber/$totalEpisodes'
                                      : '$totalEpisodes tập')
                                  : null,
                              highlighted: isEpisodesOpen,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                      if (hasNextEpisode)
                        _DockedIconButton(
                          tooltip: 'Tập tiếp theo',
                          icon: Icons.skip_next_rounded,
                          onPressed: onNextEpisode,
                        ),
                      if (hasCommunity)
                        showCommunityCount
                            ? Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Tooltip(
                                  message: 'Bình luận & Đánh giá',
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: onToggleCommunity,
                                    child: _PlayerPillButton(
                                      icon: Icons.forum_outlined,
                                      label: '$communityCount',
                                      highlighted: isCommunityOpen,
                                    ),
                                  ),
                                ),
                              )
                            : _DockedIconButton(
                                tooltip: 'Bình luận & Đánh giá',
                                icon: Icons.forum_outlined,
                                highlighted: isCommunityOpen,
                                onPressed: onToggleCommunity,
                              ),
                      if (isDesktop)
                        _DockedIconButton(
                          tooltip: isAlwaysOnTop
                              ? 'Bỏ ghim nổi'
                              : 'Ghim cửa sổ nổi',
                          icon: isAlwaysOnTop
                              ? Icons.push_pin_rounded
                              : Icons.push_pin_outlined,
                          highlighted: isAlwaysOnTop,
                          onPressed: onToggleAlwaysOnTop,
                        ),
                      _DockedIconButton(
                        tooltip: isFullscreen ? 'Thu nhỏ' : 'Toàn màn hình',
                        icon: isFullscreen
                            ? Icons.fullscreen_exit_rounded
                            : Icons.fullscreen_rounded,
                        onPressed: onToggleFullscreen,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _DockedIconButton extends StatelessWidget {
  const _DockedIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.highlighted = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
      visualDensity: VisualDensity.compact,
      icon: Icon(
        icon,
        size: 19,
        color: highlighted ? AppTheme.primary : AppTheme.textPrimary,
      ),
    );
  }
}

class _TopCinemaBar extends StatelessWidget {
  const _TopCinemaBar({
    required this.title,
    this.subtitle,
    required this.sleepTimerRemainingListenable,
    required this.isDesktop,
    required this.isWeb,
    required this.isTouch,
    required this.showPip,
    required this.isAlwaysOnTop,
    required this.onBack,
    required this.onToggleAlwaysOnTop,
    required this.onEnterPip,
    required this.onLockTouch,
  });

  final String title;
  final String? subtitle;
  final ValueListenable<Duration?> sleepTimerRemainingListenable;
  final bool isDesktop;
  final bool isWeb;
  final bool isTouch;
  final bool showPip;
  final bool isAlwaysOnTop;
  final VoidCallback onBack;
  final VoidCallback onToggleAlwaysOnTop;
  final VoidCallback onEnterPip;
  final VoidCallback onLockTouch;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.55, 1.0],
          colors: [
            Colors.black.withValues(alpha: 0.85),
            Colors.black.withValues(alpha: 0.38),
            Colors.transparent,
          ],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
          child: Row(
            children: [
              _GlassCircleButton(
                tooltip: 'Quay lại',
                icon: Icons.arrow_back_rounded,
                onPressed: onBack,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                        shadows: [Shadow(color: Colors.black54, blurRadius: 6)],
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: AppTheme.textPrimary.withValues(alpha: 0.72),
                          shadows: const [
                            Shadow(color: Colors.black54, blurRadius: 4),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              RepaintBoundary(
                child: ValueListenableBuilder<Duration?>(
                  valueListenable: sleepTimerRemainingListenable,
                  builder: (context, remaining, _) {
                    if (remaining == null) return const SizedBox.shrink();
                    return Container(
                      margin: const EdgeInsets.only(left: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: AppTheme.primary.withValues(alpha: 0.7),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.bedtime_outlined,
                            size: 13,
                            color: AppTheme.primary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            formatDurationShort(remaining.inSeconds),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.primary,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 8),
              if (isDesktop && !isWeb)
                _GlassCircleButton(
                  tooltip: isAlwaysOnTop ? 'Bỏ ghim nổi' : 'Ghim cửa sổ nổi',
                  icon: isAlwaysOnTop
                      ? Icons.push_pin_rounded
                      : Icons.push_pin_outlined,
                  iconColor:
                      isAlwaysOnTop ? AppTheme.primary : AppTheme.textPrimary,
                  onPressed: onToggleAlwaysOnTop,
                )
              else ...[
                if (showPip)
                  _GlassCircleButton(
                    tooltip: 'Cửa sổ nổi',
                    icon: Icons.picture_in_picture_alt_outlined,
                    onPressed: onEnterPip,
                  ),
                if (isTouch) ...[
                  if (showPip) const SizedBox(width: 8),
                  _GlassCircleButton(
                    tooltip: 'Khóa cảm ứng',
                    icon: Icons.lock_outline_rounded,
                    onPressed: onLockTouch,
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _GlassCircleButton extends StatelessWidget {
  const _GlassCircleButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.iconColor = AppTheme.textPrimary,
    this.size = 19,
    this.padding = 8,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final Color iconColor;
  final double size;
  final double padding;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: TvFocusable(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(999),
        ensureVisible: false,
        semanticLabel: tooltip,
        builder: (_, isFocused, isHovered) => AnimatedContainer(
          duration: AppMotion.duration(context, AppMotion.fast),
          curve: AppMotion.easeOut,
          padding: EdgeInsets.all(padding),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.black.withValues(
              alpha: isFocused || isHovered ? 0.68 : 0.44,
            ),
            border: Border.all(
              color: isFocused
                  ? AppTheme.primary
                  : Colors.white.withValues(alpha: 0.14),
              width: isFocused ? 2.0 : 1.0,
            ),
          ),
          child: Icon(icon, size: size, color: iconColor),
        ),
      ),
    );
  }
}

class _PlayerPillButton extends StatelessWidget {
  const _PlayerPillButton({
    this.label,
    this.icon,
    this.highlighted = false,
    this.focused = false,
  });

  final String? label;
  final IconData? icon;
  final bool highlighted;
  final bool focused;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: label == null ? 8 : 10,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: highlighted
            ? AppTheme.navIndicator
            : Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: focused
              ? AppTheme.primary
              : highlighted
                  ? AppTheme.primary.withValues(alpha: 0.65)
                  : Colors.white.withValues(alpha: 0.14),
          width: focused ? 2.0 : 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(
              icon,
              size: 16,
              color: highlighted ? AppTheme.primary : AppTheme.textPrimary,
            ),
            if (label != null) const SizedBox(width: 5),
          ],
          if (label != null)
            Flexible(
              child: Text(
                label!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: highlighted ? AppTheme.primary : AppTheme.textPrimary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PlayerSourceMenuButton extends StatefulWidget {
  const _PlayerSourceMenuButton({
    required this.sources,
    required this.selectedSourceId,
    required this.activeLabel,
    required this.onOpened,
    required this.onSelected,
  });

  final List<PlaybackSource> sources;
  final String? selectedSourceId;
  final String activeLabel;
  final VoidCallback onOpened;
  final ValueChanged<String> onSelected;

  @override
  State<_PlayerSourceMenuButton> createState() =>
      _PlayerSourceMenuButtonState();
}

class _PlayerSourceMenuButtonState extends State<_PlayerSourceMenuButton> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (_isFocused != focused) {
          setState(() => _isFocused = focused);
        }
      },
      child: PopupMenuButton<String>(
        tooltip: 'Máy chủ phát',
        initialValue: widget.selectedSourceId,
        onOpened: widget.onOpened,
        onSelected: widget.onSelected,
        itemBuilder: (context) => [
          for (var i = 0; i < widget.sources.length; i++)
            PopupMenuItem(
              value: widget.sources[i].id,
              child: Text(
                formatPlaybackServerDisplayLabel(widget.sources[i], i),
              ),
            ),
        ],
        child: _PlayerPillButton(
          icon: Icons.dns_outlined,
          label: widget.activeLabel,
          focused: _isFocused,
        ),
      ),
    );
  }
}

class _CinemaScrubber extends StatefulWidget {
  const _CinemaScrubber({
    this.focusNode,
    required this.position,
    required this.buffered,
    required this.duration,
    required this.isDesktop,
    required this.onSeek,
    required this.onInteract,
  });

  final FocusNode? focusNode;
  final Duration position;
  final Duration buffered;
  final Duration duration;
  final bool isDesktop;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onInteract;

  @override
  State<_CinemaScrubber> createState() => _CinemaScrubberState();
}

class _CinemaScrubberState extends State<_CinemaScrubber> {
  bool _isHovering = false;
  bool _isDragging = false;
  bool _isFocused = false;
  double? _hoverFraction;
  double? _dragFraction;

  double _fractionForDx(double dx, double width) {
    if (width <= 0) return 0.0;
    return (dx / width).clamp(0.0, 1.0);
  }

  void _seekFromFraction(double fraction) {
    final totalMs = widget.duration.inMilliseconds;
    if (totalMs <= 0) return;
    final targetMs = (totalMs * fraction.clamp(0.0, 1.0)).round();
    widget.onSeek(Duration(milliseconds: targetMs));
  }

  void _seekByDeltaSeconds(int deltaSeconds) {
    final totalMs = widget.duration.inMilliseconds;
    if (totalMs <= 0) return;
    widget.onInteract();
    final targetMs =
        (widget.position.inMilliseconds + deltaSeconds * 1000).clamp(0, totalMs);
    widget.onSeek(Duration(milliseconds: targetMs));
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekByDeltaSeconds(-10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _seekByDeltaSeconds(10);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final totalMs = widget.duration.inMilliseconds;
    final currentFraction = totalMs > 0
        ? (widget.position.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final bufferedFraction = totalMs > 0
        ? (widget.buffered.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final effectiveFraction =
        _isDragging ? (_dragFraction ?? currentFraction) : currentFraction;
    final isExpanded = _isHovering || _isDragging || _isFocused;

    return Focus(
      focusNode: widget.focusNode,
      onFocusChange: (focused) {
        if (_isFocused != focused) {
          setState(() => _isFocused = focused);
        }
        if (focused) {
          widget.onInteract();
        }
      },
      onKeyEvent: _handleKeyEvent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final previewFraction = _isDragging
              ? _dragFraction
              : (_isFocused
                  ? effectiveFraction
                  : (widget.isDesktop ? _hoverFraction : null));
          final previewSeconds = totalMs > 0 && previewFraction != null
              ? ((totalMs * previewFraction) / 1000).round()
              : null;

          return MouseRegion(
            cursor: totalMs > 0
                ? SystemMouseCursors.click
                : MouseCursor.defer,
            onEnter: (_) => setState(() => _isHovering = true),
            onExit: (_) => setState(() {
              _isHovering = false;
              _hoverFraction = null;
            }),
            onHover: (event) {
              widget.onInteract();
              setState(() {
                _hoverFraction = _fractionForDx(event.localPosition.dx, width);
              });
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: totalMs > 0
                  ? (details) {
                      widget.onInteract();
                      _seekFromFraction(
                        _fractionForDx(details.localPosition.dx, width),
                      );
                    }
                  : null,
              onHorizontalDragStart: totalMs > 0
                  ? (details) {
                      widget.onInteract();
                      setState(() {
                        _isDragging = true;
                        _dragFraction = _fractionForDx(
                          details.localPosition.dx,
                          width,
                        );
                      });
                    }
                  : null,
              onHorizontalDragUpdate: totalMs > 0
                  ? (details) {
                      widget.onInteract();
                      setState(() {
                        _dragFraction = _fractionForDx(
                          details.localPosition.dx,
                          width,
                        );
                      });
                    }
                  : null,
              onHorizontalDragEnd: totalMs > 0
                  ? (_) {
                      final target = _dragFraction;
                      setState(() {
                        _isDragging = false;
                        _dragFraction = null;
                      });
                      if (target != null) {
                        _seekFromFraction(target);
                      }
                    }
                  : null,
              onHorizontalDragCancel: () {
                setState(() {
                  _isDragging = false;
                  _dragFraction = null;
                });
              },
              child: SizedBox(
                height: 26,
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.centerLeft,
                  children: [
                    if (previewSeconds != null &&
                        previewFraction != null &&
                        isExpanded)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 24,
                        child: Align(
                          alignment: Alignment(previewFraction * 2 - 1, 0),
                          child: IgnorePointer(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minWidth: 52),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xE60B0D14),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: _isFocused
                                        ? AppTheme.primary
                                        : Colors.white24,
                                    width: _isFocused ? 1.5 : 1.0,
                                  ),
                                ),
                                child: Text(
                                  formatDurationShort(previewSeconds),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: AppTheme.textPrimary,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      height: isExpanded ? 7.0 : 3.0,
                      width: width,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(999),
                        border: _isFocused
                            ? Border.all(color: AppTheme.primary, width: 1.5)
                            : null,
                      ),
                      child: Stack(
                        children: [
                          FractionallySizedBox(
                            widthFactor: bufferedFraction,
                            alignment: Alignment.centerLeft,
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.38),
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),
                          FractionallySizedBox(
                            widthFactor: effectiveFraction,
                            alignment: Alignment.centerLeft,
                            child: Container(
                              decoration: BoxDecoration(
                                color: AppTheme.primary,
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (totalMs > 0)
                      Positioned(
                        left: (effectiveFraction * width - (isExpanded ? 6.5 : 0))
                            .clamp(0.0, math.max(0.0, width - 13.0)),
                        child: AnimatedScale(
                          scale: isExpanded ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 120),
                          child: Container(
                            width: 13,
                            height: 13,
                            decoration: const BoxDecoration(
                              color: AppTheme.primary,
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black54,
                                  blurRadius: 4,
                                ),
                              ],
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
      ),
    );
  }
}

class _PreRollAdOverlay extends StatelessWidget {
  const _PreRollAdOverlay({
    required this.slot,
    required this.secondsRemaining,
    required this.canSkip,
    required this.skipRemainingSeconds,
    required this.onSkip,
    required this.onTapAd,
  });

  final AdSlotItem slot;
  final int secondsRemaining;
  final bool canSkip;
  final int skipRemainingSeconds;
  final VoidCallback onSkip;
  final VoidCallback onTapAd;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black.withValues(alpha: 0.9),
      padding: const EdgeInsets.all(24),
      child: Stack(
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.campaign_outlined,
                        size: 38,
                        color: AppTheme.primary,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        slot.title,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Phát phim sau ${secondsRemaining}s',
                        style: const TextStyle(color: AppTheme.textSecondary),
                      ),
                      if (slot.clickUrl != null &&
                          slot.clickUrl!.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        OutlinedButton.icon(
                          onPressed: onTapAd,
                          icon: const Icon(Icons.open_in_new, size: 16),
                          label: const Text('Tìm hiểu thêm'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: 12,
            bottom: 12,
            child: FilledButton(
              onPressed: canSkip ? onSkip : null,
              child: Text(
                canSkip
                    ? 'Bỏ qua quảng cáo'
                    : 'Bỏ qua sau ${skipRemainingSeconds}s',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BottomCinemaBar extends StatelessWidget {
  const _BottomCinemaBar({
    required this.snapshot,
    required this.playbackSnapshotListenable,
    this.scrubberFocusNode,
    required this.sources,
    required this.selectedSourceId,
    required this.hasEpisodes,
    this.currentEpisodeNumber,
    required this.totalEpisodes,
    required this.isEpisodesOpen,
    required this.hasCommunity,
    required this.isCommunityOpen,
    required this.communityCount,
    this.hasWatchParty = false,
    this.isWatchPartyOpen = false,
    this.watchPartyCount = 0,
    this.hasSubtitles = true,
    required this.isSubtitlesOpen,
    required this.isSubtitleActive,
    this.hasAiDub = true,
    required this.isAiDubOpen,
    required this.isAiDubActive,
    required this.isSettingsOpen,
    required this.isMuted,
    required this.volume,
    required this.isFullscreen,
    required this.hasNextEpisode,
    required this.isDesktop,
    required this.onTogglePlayPause,
    required this.onSeek,
    required this.onSeekBackward,
    required this.onSeekForward,
    required this.onToggleMute,
    required this.onVolumeChanged,
    required this.onSourceChanged,
    required this.onToggleEpisodes,
    required this.onToggleCommunity,
    this.onToggleWatchParty,
    required this.onToggleSubtitles,
    required this.onToggleAiDub,
    required this.onToggleSettings,
    required this.onToggleFullscreen,
    required this.onNextEpisode,
    required this.onInteract,
  });

  final PlayerSnapshot snapshot;
  final ValueListenable<PlayerSnapshot> playbackSnapshotListenable;
  final FocusNode? scrubberFocusNode;
  final List<PlaybackSource> sources;
  final String? selectedSourceId;
  final bool hasEpisodes;
  final int? currentEpisodeNumber;
  final int totalEpisodes;
  final bool isEpisodesOpen;
  final bool hasCommunity;
  final bool isCommunityOpen;
  final int communityCount;
  final bool hasWatchParty;
  final bool isWatchPartyOpen;
  final int watchPartyCount;
  final bool hasSubtitles;
  final bool isSubtitlesOpen;
  final bool isSubtitleActive;
  final bool hasAiDub;
  final bool isAiDubOpen;
  final bool isAiDubActive;
  final bool isSettingsOpen;
  final bool isMuted;
  final double volume;
  final bool isFullscreen;
  final bool hasNextEpisode;
  final bool isDesktop;
  final VoidCallback onTogglePlayPause;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onSeekBackward;
  final VoidCallback onSeekForward;
  final VoidCallback onToggleMute;
  final ValueChanged<double> onVolumeChanged;
  final ValueChanged<String> onSourceChanged;
  final VoidCallback onToggleEpisodes;
  final VoidCallback onToggleCommunity;
  final VoidCallback? onToggleWatchParty;
  final VoidCallback onToggleSubtitles;
  final VoidCallback onToggleAiDub;
  final VoidCallback onToggleSettings;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onNextEpisode;
  final VoidCallback onInteract;

  String _activeSourceLabel() {
    final idx = sources.indexWhere((s) => s.id == selectedSourceId);
    if (idx < 0) return 'Máy chủ';
    return formatPlaybackServerDisplayLabel(sources[idx], idx);
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final showVolumeSlider = width >= 640;

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          stops: const [0.0, 0.52, 1.0],
          colors: [
            Colors.black.withValues(alpha: 0.92),
            Colors.black.withValues(alpha: 0.56),
            Colors.transparent,
          ],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 28, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              RepaintBoundary(
                child: ValueListenableBuilder<PlayerSnapshot>(
                  valueListenable: playbackSnapshotListenable,
                  builder: (context, liveSnapshot, _) => _CinemaScrubber(
                    focusNode: scrubberFocusNode,
                    position: liveSnapshot.position,
                    buffered: liveSnapshot.bufferedPosition,
                    duration: liveSnapshot.duration,
                    isDesktop: isDesktop,
                    onSeek: onSeek,
                    onInteract: onInteract,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: snapshot.isPlaying ? 'Tạm dừng' : 'Phát',
                            onPressed: onTogglePlayPause,
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              snapshot.isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              color: AppTheme.primary,
                              size: 26,
                            ),
                          ),
                          IconButton(
                            tooltip: 'Tua lại 10 giây',
                            onPressed: onSeekBackward,
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.replay_10, size: 20),
                          ),
                          IconButton(
                            tooltip: 'Tua tới 10 giây',
                            onPressed: onSeekForward,
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.forward_10, size: 20),
                          ),
                          if (hasNextEpisode)
                            IconButton(
                              tooltip: 'Tập tiếp theo',
                              onPressed: onNextEpisode,
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(
                                Icons.skip_next_rounded,
                                size: 24,
                              ),
                            ),
                          IconButton(
                            tooltip: isMuted ? 'Bật tiếng' : 'Tắt tiếng',
                            onPressed: onToggleMute,
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              isMuted
                                  ? Icons.volume_off_rounded
                                  : Icons.volume_up_rounded,
                              size: 20,
                            ),
                          ),
                          if (showVolumeSlider)
                            SizedBox(
                              width: 72,
                              child: SliderTheme(
                                data: Theme.of(context).sliderTheme.copyWith(
                                      trackHeight: 2.5,
                                      thumbShape: const RoundSliderThumbShape(
                                        enabledThumbRadius: 4.5,
                                      ),
                                      overlayShape: const RoundSliderOverlayShape(
                                        overlayRadius: 10,
                                      ),
                                    ),
                                child: TvFriendlySlider(
                                  builder: (context, focusNode) => Slider(
                                    focusNode: focusNode,
                                    value: volume.clamp(0.0, 1.0),
                                    onChanged: onVolumeChanged,
                                  ),
                                ),
                              ),
                            ),
                          const SizedBox(width: 6),
                          RepaintBoundary(
                            child: ValueListenableBuilder<PlayerSnapshot>(
                              valueListenable: playbackSnapshotListenable,
                              builder: (context, liveSnapshot, _) => Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text: formatDurationShort(
                                        liveSnapshot.position.inSeconds,
                                      ),
                                      style: const TextStyle(
                                        color: AppTheme.textPrimary,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    TextSpan(
                                      text:
                                          ' / ${formatDurationShort(liveSnapshot.duration.inSeconds)}',
                                      style: TextStyle(
                                        color:
                                            Colors.white.withValues(alpha: 0.56),
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (hasEpisodes) ...[
                    Tooltip(
                      message: 'Danh sách tập',
                      child: TvFocusable(
                        trackHover: false,
                        borderRadius: BorderRadius.circular(8),
                        onTap: onToggleEpisodes,
                        showFocusRing: false,
                        builder: (context, isFocused, isHovered) =>
                            _PlayerPillButton(
                          icon: Icons.view_list_rounded,
                          label: currentEpisodeNumber != null
                              ? 'Tập $currentEpisodeNumber/$totalEpisodes'
                              : '$totalEpisodes tập',
                          highlighted: isEpisodesOpen,
                          focused: isFocused,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (hasCommunity) ...[
                    Tooltip(
                      message: 'Bình luận & Đánh giá',
                      child: TvFocusable(
                        trackHover: false,
                        borderRadius: BorderRadius.circular(8),
                        onTap: onToggleCommunity,
                        showFocusRing: false,
                        builder: (context, isFocused, isHovered) =>
                            _PlayerPillButton(
                          icon: Icons.forum_outlined,
                          label: communityCount > 0 ? '$communityCount' : null,
                          highlighted: isCommunityOpen,
                          focused: isFocused,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (hasWatchParty && onToggleWatchParty != null) ...[
                    Tooltip(
                      message: 'Xem chung',
                      child: TvFocusable(
                        trackHover: false,
                        borderRadius: BorderRadius.circular(8),
                        onTap: onToggleWatchParty,
                        showFocusRing: false,
                        builder: (context, isFocused, isHovered) =>
                            _PlayerPillButton(
                          icon: Icons.groups_outlined,
                          label: watchPartyCount > 0 ? '$watchPartyCount' : null,
                          highlighted: isWatchPartyOpen,
                          focused: isFocused,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (sources.length > 1) ...[
                    _PlayerSourceMenuButton(
                      sources: sources,
                      selectedSourceId: selectedSourceId,
                      activeLabel: _activeSourceLabel(),
                      onOpened: onInteract,
                      onSelected: onSourceChanged,
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (hasSubtitles) ...[
                    Tooltip(
                      message: 'Phụ đề',
                      child: TvFocusable(
                        trackHover: false,
                        borderRadius: BorderRadius.circular(8),
                        onTap: onToggleSubtitles,
                        showFocusRing: false,
                        builder: (context, isFocused, isHovered) =>
                            _PlayerPillButton(
                          icon: Icons.subtitles_outlined,
                          highlighted: isSubtitlesOpen || isSubtitleActive,
                          focused: isFocused,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (hasAiDub) ...[
                    Tooltip(
                      message: 'Lồng tiếng AI',
                      child: TvFocusable(
                        trackHover: false,
                        borderRadius: BorderRadius.circular(8),
                        onTap: onToggleAiDub,
                        showFocusRing: false,
                        builder: (context, isFocused, isHovered) =>
                            _PlayerPillButton(
                          icon: Icons.record_voice_over_outlined,
                          highlighted: isAiDubOpen || isAiDubActive,
                          focused: isFocused,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Tooltip(
                    message: 'Cài đặt phát',
                    child: TvFocusable(
                      trackHover: false,
                      borderRadius: BorderRadius.circular(8),
                      onTap: onToggleSettings,
                      showFocusRing: false,
                      builder: (context, isFocused, isHovered) =>
                          _PlayerPillButton(
                        icon: Icons.settings_rounded,
                        highlighted: isSettingsOpen,
                        focused: isFocused,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: isFullscreen ? 'Thu nhỏ' : 'Toàn màn hình',
                    onPressed: onToggleFullscreen,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      isFullscreen
                          ? Icons.fullscreen_exit_rounded
                          : Icons.fullscreen_rounded,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExternalSubtitleImportDialog extends StatefulWidget {
  const _ExternalSubtitleImportDialog({
    required this.viewModel,
    required this.autoEnableDub,
  });

  final WatchViewModel viewModel;
  final bool autoEnableDub;

  @override
  State<_ExternalSubtitleImportDialog> createState() =>
      _ExternalSubtitleImportDialogState();
}

class _ExternalSubtitleImportDialogState
    extends State<_ExternalSubtitleImportDialog> {
  final _pathController = TextEditingController();
  final _contentController = TextEditingController();
  final _labelController = TextEditingController(text: 'Vietsub ngoài');
  bool _translateToVi = true;
  bool _isSubmitting = false;
  String? _validationError;

  @override
  void dispose() {
    _pathController.dispose();
    _contentController.dispose();
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final rawPath = _pathController.text.trim();
    final rawContent = _contentController.text.trim();
    if (rawPath.isEmpty && rawContent.isEmpty) {
      setState(() {
        _validationError = 'Vui lòng nhập liên kết hoặc dán nội dung phụ đề.';
      });
      return;
    }

    setState(() {
      _isSubmitting = true;
      _validationError = null;
    });

    try {
      final isHttp =
          rawPath.startsWith('http://') || rawPath.startsWith('https://');
      final isContentUri = rawPath.startsWith('content://');
      if (rawContent.isNotEmpty) {
        await widget.viewModel.importAndTranslateVietsub(
          content: rawContent,
          label: _labelController.text.trim(),
          translateToVi: _translateToVi,
        );
      } else if (isHttp) {
        await widget.viewModel.importAndTranslateVietsub(
          url: rawPath,
          label: _labelController.text.trim(),
          translateToVi: _translateToVi,
        );
      } else if (!isContentUri) {
        final fileText = await PlatformInfo.readLocalFileText(rawPath);
        if (fileText != null && fileText.trim().isNotEmpty) {
          await widget.viewModel.importAndTranslateVietsub(
            content: fileText,
            label: _labelController.text.trim(),
            translateToVi: _translateToVi,
          );
        } else if (!_translateToVi &&
            PlatformInfo.localFileExistsSync(rawPath)) {
          await widget.viewModel.loadExternalSubtitle(
            pathOrUrl: rawPath,
            label: _labelController.text,
          );
        } else {
          throw StateError(
            PlatformInfo.isWeb
                ? 'Trình duyệt Web chỉ hỗ trợ phụ đề dạng liên kết (https://...) hoặc dán nội dung.'
                : 'Không thể đọc tệp phụ đề trên thiết bị.',
          );
        }
      } else {
        if (_translateToVi) {
          throw StateError(
            'Không hỗ trợ dịch trực tiếp liên kết content://. Vui lòng chọn tệp hoặc dán nội dung.',
          );
        }
        await widget.viewModel.loadExternalSubtitle(
          pathOrUrl: rawPath,
          label: _labelController.text,
        );
      }
      if (widget.autoEnableDub) {
        await widget.viewModel.toggleAiDubbing(true);
      }
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _validationError = formatUserError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Nạp & dịch phụ đề Vietsub'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _pathController,
                decoration: const InputDecoration(
                  labelText: 'Liên kết tệp phụ đề (.srt / .vtt)',
                  hintText: 'https://... (hoặc bỏ trống nếu dán bên dưới)',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _contentController,
                minLines: 3,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Hoặc dán nội dung phụ đề (.srt / .vtt)',
                  hintText: '1\n00:00:01,000 --> 00:00:04,000\nHello world',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _labelController,
                decoration: const InputDecoration(
                  labelText: 'Tên hiển thị',
                ),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _translateToVi,
                onChanged: _isSubmitting
                    ? null
                    : (val) => setState(() {
                          _translateToVi = val ?? true;
                        }),
                title: const Text('Tự động dịch sang tiếng Việt'),
                controlAffinity: ListTileControlAffinity.leading,
              ),
              if (_validationError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _validationError!,
                  style: const TextStyle(
                    color: Colors.redAccent,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSubmitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Hủy'),
        ),
        FilledButton(
          onPressed: _isSubmitting ? null : _submit,
          child: Text(_isSubmitting ? 'Đang xử lý...' : 'Nạp phụ đề'),
        ),
      ],
    );
  }
}

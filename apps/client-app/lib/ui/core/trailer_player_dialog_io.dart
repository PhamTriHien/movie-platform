import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_win_floating/webview_win_floating.dart';

import '../../core/platform/platform_info.dart';
import '../../player/app_player_engine.dart';
import 'app_motion.dart';
import 'trailer_url_helper.dart';
import 'tv_focus_utils.dart';

Future<void> showInlineTrailerDialog(
  BuildContext context, {
  required String trailerUrl,
  required String title,
  String? apiBaseUrl,
}) async {
  final trimmed = trailerUrl.trim();
  final resolved = resolveTrailerMediaSource(trimmed);
  if (resolved == null) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Trailer chưa hỗ trợ phát trực tiếp trong ứng dụng.'),
        ),
      );
    }
    return;
  }

  final embedPageUri = resolved.kind == TrailerMediaKind.embed
      ? buildTrailerEmbedPageUri(
          trailerUrl: trimmed,
          apiBaseUrl: apiBaseUrl,
        )
      : null;

  await showAppDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierColor: Colors.black.withValues(alpha: 0.78),
    builder: (_) => _InlineTrailerDialog(
      title: title,
      source: resolved,
      embedPageUri: embedPageUri,
    ),
  );
}

class _InlineTrailerDialog extends StatelessWidget {
  const _InlineTrailerDialog({
    required this.title,
    required this.source,
    this.embedPageUri,
  });

  final String title;
  final ResolvedTrailerSource source;
  final Uri? embedPageUri;

  KeyEventResult _handleDialogKeyEvent(
    BuildContext context,
    FocusNode node,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final displayTitle =
        title.trim().isNotEmpty ? 'Trailer: ${title.trim()}' : 'Trailer';

    return Focus(
      canRequestFocus: false,
      onKeyEvent: (node, event) => _handleDialogKeyEvent(context, node, event),
      child: Dialog(
        backgroundColor: const Color(0xFF131724),
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: Colors.white.withValues(alpha: 0.08),
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 24,
                        height: 20,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(
                            color: const Color(0xFFEAB308),
                            width: 1.5,
                          ),
                        ),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          size: 14,
                          color: Color(0xFFEAB308),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFF8FAFC),
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Color(0xFFF8FAFC),
                        ),
                        tooltip: 'Đóng',
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ColoredBox(
                      color: Colors.black,
                      child: source.kind == TrailerMediaKind.directVideo
                          ? _DirectTrailerPlayerView(source: source)
                          : _EmbeddedTrailerPlayerView(
                              source: source,
                              embedPageUri: embedPageUri,
                            ),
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

class _DirectTrailerPlayerView extends StatefulWidget {
  const _DirectTrailerPlayerView({required this.source});

  final ResolvedTrailerSource source;

  @override
  State<_DirectTrailerPlayerView> createState() =>
      _DirectTrailerPlayerViewState();
}

class _DirectTrailerPlayerViewState extends State<_DirectTrailerPlayerView> {
  AppPlayerEngine? _engine;
  StreamSubscription<PlayerSnapshot>? _snapshotSub;
  PlayerSnapshot _snapshot = const PlayerSnapshot(status: PlayerStatus.loading);
  double _lastNonZeroVolume = 1.0;

  @override
  void initState() {
    super.initState();
    unawaited(_initAndLoad());
  }

  Future<void> _initAndLoad() async {
    final engine = createAppPlayerEngine();
    _engine = engine;
    _snapshotSub = engine.snapshotStream.listen((snap) {
      if (!mounted) return;
      setState(() => _snapshot = snap);
    });
    try {
      await engine.initialize();
      await engine.load(
        PlayerMediaSource(
          uri: widget.source.playableUrl,
          streamType: widget.source.streamType,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _snapshot = _snapshot.copyWith(
          status: PlayerStatus.error,
          errorMessage: 'Không thể phát trailer trong ứng dụng.',
        );
      });
    }
  }

  Future<void> _retry() async {
    final engine = _engine;
    if (engine == null) {
      await _initAndLoad();
      return;
    }
    setState(() {
      _snapshot = _snapshot.copyWith(
        status: PlayerStatus.loading,
        clearError: true,
      );
    });
    try {
      await engine.load(
        PlayerMediaSource(
          uri: widget.source.playableUrl,
          streamType: widget.source.streamType,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _snapshot = _snapshot.copyWith(
          status: PlayerStatus.error,
          errorMessage: 'Không thể phát trailer trong ứng dụng.',
        );
      });
    }
  }

  Future<void> _togglePlayPause() async {
    final engine = _engine;
    if (engine == null) return;
    if (_snapshot.isPlaying) {
      await engine.pause();
    } else {
      await engine.play();
    }
  }

  Future<void> _toggleMute() async {
    final engine = _engine;
    if (engine == null) return;
    if (_snapshot.volume > 0.01) {
      _lastNonZeroVolume = _snapshot.volume;
      await engine.setVolume(0);
    } else {
      await engine.setVolume(_lastNonZeroVolume > 0.05 ? _lastNonZeroVolume : 1.0);
    }
  }

  String _formatDuration(Duration value) {
    final totalSeconds = value.inSeconds.clamp(0, 86400);
    final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  void dispose() {
    unawaited(_snapshotSub?.cancel());
    unawaited(_engine?.dispose());
    super.dispose();
  }

  KeyEventResult _handleMediaKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final isRepeat = event is KeyRepeatEvent;
    final key = event.logicalKey;
    final engine = _engine;
    if (engine == null || _snapshot.status == PlayerStatus.error) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.mediaPlayPause && !isRepeat) {
      unawaited(_togglePlayPause());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaFastForward) {
      _seekBySeconds(10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaRewind) {
      _seekBySeconds(-10);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _seekBySeconds(int deltaSeconds) {
    final engine = _engine;
    final durationMs = _snapshot.duration.inMilliseconds;
    if (engine == null || durationMs <= 0) return;
    final targetMs = (_snapshot.position.inMilliseconds + deltaSeconds * 1000)
        .clamp(0, durationMs);
    unawaited(engine.seekTo(Duration(milliseconds: targetMs)));
  }

  @override
  Widget build(BuildContext context) {
    final engine = _engine;
    final durationMs = _snapshot.duration.inMilliseconds;
    final positionMs = durationMs > 0
        ? _snapshot.position.inMilliseconds.clamp(0, durationMs)
        : 0;

    return Focus(
      canRequestFocus: false,
      onKeyEvent: _handleMediaKeyEvent,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (engine != null)
            ExcludeFocus(
              child: engine.buildVideoView(fit: BoxFit.contain),
            ),
        if (_snapshot.status == PlayerStatus.error)
          Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    color: Color(0xFFEAB308),
                    size: 36,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _snapshot.errorMessage ??
                        'Không thể tải trailer trong ứng dụng.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFFF8FAFC)),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _retry,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Thử lại'),
                  ),
                ],
              ),
            ),
          )
        else if (_snapshot.isBuffering || _snapshot.status == PlayerStatus.idle)
          const Center(
            child: CircularProgressIndicator(color: Color(0xFFEAB308)),
          ),
        if (_snapshot.status != PlayerStatus.error)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.78),
                  ],
                ),
              ),
              child: Row(
                children: [
                  IconButton(
                    autofocus: true,
                    onPressed: _togglePlayPause,
                    icon: Icon(
                      _snapshot.isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      color: Colors.white,
                    ),
                    tooltip: _snapshot.isPlaying ? 'Tạm dừng' : 'Phát',
                  ),
                  Expanded(
                    child: TvFriendlySlider(
                      builder: (context, focusNode) => Slider(
                        focusNode: focusNode,
                        value: positionMs.toDouble(),
                        max: durationMs > 0 ? durationMs.toDouble() : 1.0,
                        onChanged: durationMs > 0
                            ? (value) {
                                engine?.seekTo(
                                  Duration(milliseconds: value.round()),
                                );
                              }
                            : null,
                      ),
                    ),
                  ),
                  Text(
                    '${_formatDuration(_snapshot.position)} / ${_formatDuration(_snapshot.duration)}',
                    style: const TextStyle(
                      color: Color(0xFFE2E8F0),
                      fontSize: 12,
                    ),
                  ),
                  IconButton(
                    onPressed: _toggleMute,
                    icon: Icon(
                      _snapshot.volume <= 0.01
                          ? Icons.volume_off_rounded
                          : Icons.volume_up_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    tooltip: _snapshot.volume <= 0.01 ? 'Bật tiếng' : 'Tắt tiếng',
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmbeddedTrailerPlayerView extends StatefulWidget {
  const _EmbeddedTrailerPlayerView({
    required this.source,
    this.embedPageUri,
  });

  final ResolvedTrailerSource source;
  final Uri? embedPageUri;

  @override
  State<_EmbeddedTrailerPlayerView> createState() =>
      _EmbeddedTrailerPlayerViewState();
}

class _EmbeddedTrailerPlayerViewState extends State<_EmbeddedTrailerPlayerView> {
  WebViewController? _controller;
  bool _platformUnavailable = false;
  bool _isLoading = true;
  String? _errorMessage;
  Uri? _embedTargetUri;

  @override
  void initState() {
    super.initState();
    _embedTargetUri = Uri.tryParse(widget.source.playableUrl);
    _initializeWebView();
  }

  void _initializeWebView() {
    if (WebViewPlatform.instance == null) {
      _platformUnavailable = true;
      _isLoading = false;
      return;
    }

    final controller = WebViewController();
    unawaited(controller.setJavaScriptMode(JavaScriptMode.unrestricted));
    unawaited(controller.setBackgroundColor(Colors.black));

    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      unawaited(platform.setMediaPlaybackRequiresUserGesture(false));
    } else if (platform is WindowsPlatformWebViewController) {
      unawaited(platform.controller.setStatusBar(false));
      unawaited(
        platform.controller.setDefaultContextMenu(WinContextMenuMode.none),
      );
    }

    unawaited(
      controller.setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (!mounted) return;
            setState(() {
              _isLoading = true;
              _errorMessage = null;
            });
            _setWindowsVisibility(true);
          },
          onPageFinished: (_) {
            if (!mounted) return;
            setState(() => _isLoading = false);
          },
          onWebResourceError: (WebResourceError error) {
            if (!mounted) return;
            if (error.isForMainFrame == false) return;
            _setWindowsVisibility(false);
            setState(() {
              _isLoading = false;
              _errorMessage = 'Không thể tải trailer trong ứng dụng.';
            });
          },
          onNavigationRequest: (NavigationRequest request) {
            final uri = Uri.tryParse(request.url);
            if (uri == null) {
              return NavigationDecision.prevent;
            }
            if (request.isMainFrame || PlatformInfo.isWindows) {
              return isAllowedTrailerNavigationUri(
                uri,
                initialEmbedPageUri: widget.embedPageUri,
                embedTargetUri: _embedTargetUri,
              )
                  ? NavigationDecision.navigate
                  : NavigationDecision.prevent;
            }
            final host = uri.host.toLowerCase();
            final scheme = uri.scheme.toLowerCase();
            if ((scheme != 'https' && scheme != 'about') ||
                host == 'youtu.be' ||
                host == 'm.youtube.com' ||
                ((host == 'youtube.com' || host == 'www.youtube.com') &&
                    uri.path.toLowerCase().startsWith('/watch'))) {
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      ),
    );

    _controller = controller;
    unawaited(_loadContent());
  }

  void _setWindowsVisibility(bool visible) {
    final platform = _controller?.platform;
    if (platform is WindowsPlatformWebViewController) {
      unawaited(platform.controller.setVisibility(visible));
    }
  }

  Future<void> _loadContent() async {
    final controller = _controller;
    if (controller == null) return;

    _setWindowsVisibility(true);
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final embedPageUri = widget.embedPageUri;
    if (embedPageUri != null) {
      await controller.loadRequest(embedPageUri);
      return;
    }

    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      await controller.loadHtmlString(
        buildInlineTrailerEmbedHtml(widget.source.playableUrl),
        baseUrl: 'https://www.youtube-nocookie.com',
      );
      return;
    }

    final fallbackUri = Uri.tryParse(widget.source.playableUrl);
    if (fallbackUri != null) {
      await controller.loadRequest(fallbackUri);
    }
  }

  @override
  void dispose() {
    final platform = _controller?.platform;
    if (platform is WindowsPlatformWebViewController) {
      unawaited(platform.controller.dispose());
    } else if (_controller != null) {
      unawaited(_controller!.loadRequest(Uri.parse('about:blank')));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_platformUnavailable || _controller == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Trình phát trailer chưa khả dụng trên nền tảng này.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xFFF8FAFC)),
          ),
        ),
      );
    }

    if (_errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline_rounded,
                color: Color(0xFFEAB308),
                size: 36,
              ),
              const SizedBox(height: 10),
              Text(
                _errorMessage!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFF8FAFC)),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _loadContent,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Thử lại'),
              ),
            ],
          ),
        ),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        WebViewWidget(controller: _controller!),
        if (_isLoading)
          const Center(
            child: CircularProgressIndicator(color: Color(0xFFEAB308)),
          ),
      ],
    );
  }
}

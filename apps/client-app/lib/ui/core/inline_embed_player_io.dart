import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_win_floating/webview_win_floating.dart';

import '../../core/platform/platform_info.dart';
import 'inline_embed_player_navigation.dart';

class InlineEmbedPlayer extends StatefulWidget {
  const InlineEmbedPlayer({
    super.key,
    required this.embedUrl,
    this.directFallbackUrl,
    this.hidden = false,
    this.onOpenExternal,
  });

  final String embedUrl;
  final String? directFallbackUrl;
  final bool hidden;
  final VoidCallback? onOpenExternal;

  @override
  State<InlineEmbedPlayer> createState() => _InlineEmbedPlayerState();
}

class _InlineEmbedPlayerState extends State<InlineEmbedPlayer> {
  WebViewController? _controller;
  bool _platformUnavailable = false;
  bool _isLoading = true;
  bool _triedDirectFallback = false;
  String? _errorMessage;
  Uri? _initialEmbedUri;
  Uri? _directFallbackUri;
  String _activeUrl = '';

  @override
  void initState() {
    super.initState();
    _syncTargetUris();
    _initializeWebView();
  }

  void _syncTargetUris() {
    _activeUrl = widget.embedUrl.trim();
    _initialEmbedUri = Uri.tryParse(_activeUrl);
    final rawFallback = widget.directFallbackUrl?.trim() ?? '';
    _directFallbackUri = rawFallback.isNotEmpty ? Uri.tryParse(rawFallback) : null;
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
            if (!widget.hidden) {
              _setWindowsVisibility(true);
            }
          },
          onPageFinished: (_) {
            if (!mounted) return;
            setState(() => _isLoading = false);
            if (widget.hidden) {
              _setWindowsVisibility(false);
            }
          },
          onWebResourceError: (WebResourceError error) {
            if (!mounted) return;
            if (error.isForMainFrame == false) return;
            if (_tryLoadDirectFallback()) return;
            _setWindowsVisibility(false);
            setState(() {
              _isLoading = false;
              _errorMessage = 'Không thể tải nguồn phát trong ứng dụng.';
            });
          },
          onNavigationRequest: (NavigationRequest request) {
            final uri = Uri.tryParse(request.url);
            if (uri == null) {
              return NavigationDecision.prevent;
            }
            return isAllowedInlineEmbedNavigationUri(
              uri,
              isMainFrame: request.isMainFrame,
              isWindows: PlatformInfo.isWindows,
              initialEmbedUri: _initialEmbedUri,
              directFallbackUri: _directFallbackUri,
            )
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
        ),
      ),
    );

    _controller = controller;
    if (widget.hidden) {
      _setWindowsVisibility(false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.hidden) {
          _setWindowsVisibility(false);
        }
      });
    }
    unawaited(_loadUrl(_activeUrl, notify: false));
  }

  @override
  void didUpdateWidget(covariant InlineEmbedPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final urlChanged = oldWidget.embedUrl.trim() != widget.embedUrl.trim();
    final fallbackChanged =
        oldWidget.directFallbackUrl?.trim() != widget.directFallbackUrl?.trim();

    if (fallbackChanged || urlChanged) {
      _syncTargetUris();
    }

    if (urlChanged) {
      _triedDirectFallback = false;
      _errorMessage = null;
      _isLoading = true;
      if (_controller != null) {
        _setWindowsVisibility(!widget.hidden);
        unawaited(_loadUrl(_activeUrl, notify: false));
      }
      return;
    }

    if (oldWidget.hidden != widget.hidden) {
      _setWindowsVisibility(
        !widget.hidden && _errorMessage == null && !_platformUnavailable,
      );
    }
  }

  bool _tryLoadDirectFallback() {
    if (_triedDirectFallback) return false;
    final fallback = _directFallbackUri;
    if (fallback == null) return false;
    final scheme = fallback.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    final fallbackText = fallback.toString();
    if (fallbackText.isEmpty || fallbackText == _activeUrl) return false;

    _triedDirectFallback = true;
    _activeUrl = fallbackText;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    unawaited(_loadUrl(fallbackText));
    return true;
  }

  void _setWindowsVisibility(bool visible) {
    final platform = _controller?.platform;
    if (platform is WindowsPlatformWebViewController) {
      unawaited(platform.controller.setVisibility(visible));
    }
  }

  Future<void> _loadUrl(String rawUrl, {bool notify = true}) async {
    final controller = _controller;
    if (controller == null) return;

    final uri = Uri.tryParse(rawUrl.trim());
    final scheme = uri?.scheme.toLowerCase() ?? '';
    if (uri == null ||
        uri.host.isEmpty ||
        (scheme != 'http' && scheme != 'https')) {
      _setWindowsVisibility(false);
      _isLoading = false;
      _errorMessage = 'Liên kết nguồn phát không hợp lệ.';
      if (notify && mounted) {
        setState(() {});
      }
      return;
    }

    if (!widget.hidden) {
      _setWindowsVisibility(true);
    }
    _isLoading = true;
    _errorMessage = null;
    if (notify && mounted) {
      setState(() {});
    }
    await controller.loadRequest(uri);
  }

  void _retry() {
    _triedDirectFallback = false;
    _activeUrl = widget.embedUrl.trim();
    unawaited(_loadUrl(_activeUrl));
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
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.open_in_browser,
                    size: 32,
                    color: Color(0xFFEAB308),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Thiết bị này chưa hỗ trợ phát trực tiếp video này.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Color(0xFFF8FAFC),
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (widget.onOpenExternal != null) ...[
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: widget.onOpenExternal,
                      icon: const Icon(Icons.open_in_new),
                      label: const Text('Mở trình duyệt'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (_errorMessage != null) {
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    color: Color(0xFFEAB308),
                    size: 32,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _errorMessage!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFFF8FAFC)),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.icon(
                        onPressed: _retry,
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Thử lại'),
                      ),
                      if (widget.onOpenExternal != null)
                        OutlinedButton.icon(
                          onPressed: widget.onOpenExternal,
                          icon: const Icon(Icons.open_in_new),
                          label: const Text('Mở trình duyệt'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          WebViewWidget(controller: _controller!),
          if (_isLoading)
            const Center(
              child: CircularProgressIndicator(color: Color(0xFFEAB308)),
            ),
        ],
      ),
    );
  }
}

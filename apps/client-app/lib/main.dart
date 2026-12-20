import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core/app_dependencies.dart';
import 'core/bootstrap/platform_bootstrap.dart';
import 'core/platform/platform_info.dart';
import 'domain/models/api_error.dart';
import 'ui/app_router.dart';
import 'ui/core/app_theme.dart';

class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
      };
}

void configurePlatformImageCache({
  required bool isAndroid,
  required bool isAndroidTv,
  ImageCache? cache,
}) {
  final target = cache ?? PaintingBinding.instance.imageCache;
  if (isAndroid || isAndroidTv) {
    target.maximumSize = 100;
    target.maximumSizeBytes = 48 << 20;
  } else {
    target.maximumSize = 160;
    target.maximumSizeBytes = 80 << 20;
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  initializePlatformBindings();
  await detectAndroidTvEnvironment();
  configurePlatformImageCache(
    isAndroid: PlatformInfo.isAndroid,
    isAndroidTv: PlatformInfo.isAndroidTv,
  );

  final deps = AppDependencies.create();
  await Future.wait([
    deps.authRepository.initialize(),
    deps.profileRepository.load(),
    deps.settingsRepository.load(),
  ]);
  await ensureLocalApiServerRunning(
    apiBaseUrl: deps.authRepository.apiBaseUrl,
  );
  var handledWebAuthCallback = false;
  if (PlatformInfo.isWeb) {
    final currentUri = PlatformInfo.webCurrentUri;
    final cleanWebPath = currentUri?.path.replaceFirst(RegExp(r'/+$'), '') ?? '';
    final isPayOsPlansReturn =
        cleanWebPath == '/plans' || cleanWebPath == '/goi-cuoc';
    if (currentUri != null &&
        !isPayOsPlansReturn &&
        (currentUri.path == '/auth/callback' ||
            currentUri.queryParameters.containsKey('code') ||
            currentUri.queryParameters.containsKey('error') ||
            currentUri.fragment.contains('access_token=') ||
            currentUri.fragment.contains('error='))) {
      handledWebAuthCallback = true;
      try {
        await deps.authRepository.completeOAuthCallback(currentUri);
        if (PlatformInfo.isWebPopupWindow) {
          PlatformInfo.closeWebWindowIfPopup();
        }
      } catch (e) {
        deps.pendingAuthError =
            e is DomainApiException ? e.message : e.toString();
      }
      PlatformInfo.replaceWebPath('/account');
    }
  }
  deps.startAutoSync();

  runApp(
    MoviePlatformApp(
      dependencies: deps,
      initialLocation: handledWebAuthCallback ? '/account' : null,
    ),
  );
}

class MoviePlatformApp extends StatefulWidget {
  const MoviePlatformApp({
    super.key,
    required this.dependencies,
    this.initialLocation,
  });

  final AppDependencies dependencies;
  final String? initialLocation;

  @override
  State<MoviePlatformApp> createState() => _MoviePlatformAppState();
}

class _MoviePlatformAppState extends State<MoviePlatformApp>
    with WidgetsBindingObserver {
  late final _router = createAppRouter(
    widget.dependencies,
    initialLocation: widget.initialLocation,
  );
  final _scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<Uri>? _deepLinkSub;
  void Function()? _stopWebStorageListener;
  Timer? _webAuthStorageDebounce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _stopWebStorageListener = PlatformInfo.listenWebStorageChanges(
      _handleWebStorageChange,
    );
    _deepLinkSub =
        widget.dependencies.deepLinkService.uriStream.listen(_handleDeepLink);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _handleInitialDeepLink();
    });
  }

  void _handleWebStorageChange(String? key) {
    if (!mounted) return;
    if (key == null || key.isEmpty) {
      _scheduleExternalAuthReload();
      return;
    }
    if (key.startsWith('movie_platform_db_v1_setting_cached_')) {
      return;
    }
    final normalizedKey = key.startsWith('movie_platform_kv_')
        ? key.substring('movie_platform_kv_'.length)
        : key;
    if (normalizedKey == 'auth_refresh_lock_v1') {
      return;
    }
    if (normalizedKey == 'auth_session_v1' ||
        (normalizedKey.startsWith('auth_') &&
            normalizedKey != 'auth_device_fingerprint' &&
            normalizedKey != 'auth_pkce_verifier')) {
      _scheduleExternalAuthReload();
      return;
    }
    if (key.startsWith('movie_platform_db_v1_')) {
      unawaited(widget.dependencies.handleExternalDbStorageChange());
    }
  }

  void _scheduleExternalAuthReload() {
    _webAuthStorageDebounce?.cancel();
    _webAuthStorageDebounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      unawaited(widget.dependencies.handleExternalAuthStorageChange());
    });
  }

  @override
  void didHaveMemoryPressure() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden) &&
        (PlatformInfo.isAndroid || PlatformInfo.isIOS)) {
      PaintingBinding.instance.imageCache.clear();
    }
    if (state == AppLifecycleState.resumed) {
      unawaited(
        widget.dependencies.syncIfSignedIn(
          minInterval: const Duration(seconds: 20),
        ),
      );
    }
  }

  Future<void> _handleInitialDeepLink() async {
    final initial = await widget.dependencies.deepLinkService.getInitialUri();
    if (initial != null && mounted) {
      await _handleDeepLink(initial);
    }
  }

  Future<void> _handleDeepLink(Uri uri) async {
    if (uri.scheme.toLowerCase() != 'movieplatform') return;

    final isAuthCallback =
        (uri.host.toLowerCase() == 'auth' &&
            uri.pathSegments.contains('callback')) ||
            uri.path == '/auth/callback';

    if (isAuthCallback) {
      try {
        await widget.dependencies.authRepository.completeOAuthCallback(uri);
        if (!mounted) return;
        _router.go('/account');
        _scaffoldMessengerKey.currentState?.showSnackBar(
          const SnackBar(content: Text('Đăng nhập thành công!')),
        );
      } catch (e) {
        if (!mounted) return;
        _router.go('/account');
        final msg = e is DomainApiException ? e.message : e.toString();
        _scaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(content: Text(msg)),
        );
      }
      return;
    }

    final normalized = normalizeDeepLinkUri(uri);
    if (normalized != null && mounted) {
      if (isShellBranchPath(normalized)) {
        _router.go(normalized);
      } else {
        _router.push(normalized);
      }
    }
  }

  @override
  void dispose() {
    _webAuthStorageDebounce?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _stopWebStorageListener?.call();
    _deepLinkSub?.cancel();
    widget.dependencies.dispose();
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'Rạp Phim Trực Tuyến',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: _scaffoldMessengerKey,
      scrollBehavior: const AppScrollBehavior(),
      shortcuts: <ShortcutActivator, Intent>{
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.select):
            const ActivateIntent(),
        const SingleActivator(LogicalKeyboardKey.gameButtonA):
            const ActivateIntent(),
        const SingleActivator(LogicalKeyboardKey.goBack): const DismissIntent(),
        const SingleActivator(LogicalKeyboardKey.browserBack):
            const DismissIntent(),
      },
      theme: AppTheme.dark(),
      routerConfig: _router,
    );
  }
}

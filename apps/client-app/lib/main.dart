import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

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

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSize = 500;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 200 << 20;
  initializePlatformBindings();

  final deps = AppDependencies.create();
  await Future.wait([
    deps.authRepository.initialize(),
    deps.profileRepository.load(),
    deps.settingsRepository.load(),
  ]);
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
  deps.startAutoSync(deferInitialSync: true);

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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _stopWebStorageListener = PlatformInfo.listenWebStorageChanges(
      () => unawaited(widget.dependencies.handleExternalStorageChange()),
    );
    _deepLinkSub =
        widget.dependencies.deepLinkService.uriStream.listen(_handleDeepLink);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _handleInitialDeepLink();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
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
      _router.go(normalized);
    }
  }

  @override
  void dispose() {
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
      theme: AppTheme.dark(),
      routerConfig: _router,
    );
  }
}

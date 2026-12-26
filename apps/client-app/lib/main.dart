import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core/app_dependencies.dart';
import 'core/bootstrap/platform_bootstrap.dart';
import 'core/platform/platform_info.dart';
import 'domain/models/viewer_profile.dart';
import 'ui/app_router.dart';
import 'ui/core/app_shell.dart';
import 'ui/core/app_theme.dart';
import 'ui/core/tv_focus_utils.dart';
import 'ui/core/user_error_formatter.dart';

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

bool isWebOAuthCallbackUri(Uri? uri) {
  if (uri == null) return false;
  final cleanWebPath = uri.path.replaceFirst(RegExp(r'/+$'), '');
  if (cleanWebPath == '/plans' || cleanWebPath == '/goi-cuoc') {
    return false;
  }
  if (cleanWebPath == '/auth/callback') return true;
  if (cleanWebPath.isEmpty &&
      (uri.queryParameters.containsKey('code') ||
          uri.queryParameters.containsKey('error') ||
          uri.fragment.contains('error='))) {
    return true;
  }
  return uri.fragment.contains('access_token=');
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
    deps.profileRepository.load().then((_) async {
      try {
        await deps.catalogRepository.readCachedHome(
          isKids: deps.profileRepository.activeProfile.isKids,
        );
      } catch (_) {}
    }),
    deps.settingsRepository.load(),
  ]);
  unawaited(
    ensureLocalApiServerRunning(
      apiBaseUrl: deps.authRepository.apiBaseUrl,
    ),
  );
  var handledWebAuthCallback = false;
  if (PlatformInfo.isWeb) {
    final currentUri = PlatformInfo.webCurrentUri;
    if (currentUri != null && isWebOAuthCallbackUri(currentUri)) {
      handledWebAuthCallback = true;
      try {
        await deps.authRepository.completeOAuthCallback(currentUri);
        if (PlatformInfo.isWebPopupWindow) {
          PlatformInfo.closeWebWindowIfPopup();
        }
      } catch (e) {
        deps.pendingAuthError = formatUserError(e);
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
    this.enableProfileGate = true,
  });

  final AppDependencies dependencies;
  final String? initialLocation;
  final bool enableProfileGate;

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
  final _pinGateController = TextEditingController();
  StreamSubscription<Uri>? _deepLinkSub;
  void Function()? _stopWebStorageListener;
  Timer? _webAuthStorageDebounce;

  bool _profileGateCompleted = false;
  ViewerProfile? _pendingPinProfile;
  String? _pinGateError;
  bool _verifyingGatePin = false;
  late String _themeSurfaceMode;
  late String _accentColorKey;
  late bool _minimizeToTray;
  late ThemeData _cachedTheme;

  static String _themeColorHexFor(String surfaceMode) =>
      surfaceMode.trim().toLowerCase() == 'oled' ? '#000000' : '#0B0D14';

  void _syncBrowserThemeColor(String surfaceMode) {
    unawaited(
      widget.dependencies.windowControl.syncThemeColor(
        _themeColorHexFor(surfaceMode),
      ),
    );
  }

  void _syncMinimizeToTray(bool enabled) {
    if (!PlatformInfo.isWindows) return;
    unawaited(
      widget.dependencies.windowControl.setMinimizeToTray(enabled),
    );
  }

  void _handleSettingsChanged() {
    final settings = widget.dependencies.settingsRepository.current;
    if (settings.minimizeToTray != _minimizeToTray) {
      _minimizeToTray = settings.minimizeToTray;
      _syncMinimizeToTray(_minimizeToTray);
    }
    if (settings.themeSurfaceMode == _themeSurfaceMode &&
        settings.accentColorKey == _accentColorKey) {
      return;
    }
    _themeSurfaceMode = settings.themeSurfaceMode;
    _accentColorKey = settings.accentColorKey;
    _cachedTheme = AppTheme.dark(
      surfaceMode: _themeSurfaceMode,
      accentColorKey: _accentColorKey,
    );
    _syncBrowserThemeColor(_themeSurfaceMode);
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    final initialSettings = widget.dependencies.settingsRepository.current;
    _themeSurfaceMode = initialSettings.themeSurfaceMode;
    _accentColorKey = initialSettings.accentColorKey;
    _minimizeToTray = initialSettings.minimizeToTray;
    _cachedTheme = AppTheme.dark(
      surfaceMode: _themeSurfaceMode,
      accentColorKey: _accentColorKey,
    );
    widget.dependencies.settingsRepository.addListener(_handleSettingsChanged);
    _syncBrowserThemeColor(_themeSurfaceMode);
    _syncMinimizeToTray(_minimizeToTray);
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

  @override
  void didUpdateWidget(covariant MoviePlatformApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dependencies.settingsRepository !=
        widget.dependencies.settingsRepository) {
      oldWidget.dependencies.settingsRepository
          .removeListener(_handleSettingsChanged);
      widget.dependencies.settingsRepository
          .addListener(_handleSettingsChanged);
      _handleSettingsChanged();
    }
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
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'movieplatform' &&
        scheme != 'web+movieplatform' &&
        scheme != 'http' &&
        scheme != 'https') {
      return;
    }

    final isCustomScheme =
        scheme == 'movieplatform' || scheme == 'web+movieplatform';
    final cleanPath = uri.path.length > 1
        ? uri.path.replaceFirst(RegExp(r'/+$'), '')
        : uri.path;
    final isAuthCallback =
        (isCustomScheme &&
            uri.host.toLowerCase() == 'auth' &&
            uri.pathSegments.contains('callback')) ||
        cleanPath == '/auth/callback';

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
        final msg = formatUserError(e);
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

  bool _shouldShowProfileGate() {
    if (!widget.enableProfileGate || _profileGateCompleted) {
      return false;
    }
    final profiles = widget.dependencies.profileRepository.profiles;
    if (profiles.length < 2) {
      return false;
    }
    return profiles.any((p) => p.isKids || p.hasPin);
  }

  bool _profileNeedsPinAtGate(ViewerProfile target) {
    final repo = widget.dependencies.profileRepository;
    if (target.hasPin) return true;
    if (repo.activeProfile.isKids && !target.isKids && repo.hasKidsPin) {
      return true;
    }
    return false;
  }

  Future<void> _selectProfileFromGate(ViewerProfile target) async {
    if (_profileNeedsPinAtGate(target)) {
      _pinGateController.clear();
      setState(() {
        _pendingPinProfile = target;
        _pinGateError = null;
      });
      return;
    }
    final repo = widget.dependencies.profileRepository;
    try {
      if (repo.activeProfileId != target.id) {
        await repo.switchProfile(target.id);
      }
      if (!mounted) return;
      setState(() {
        _pendingPinProfile = null;
        _pinGateError = null;
        _profileGateCompleted = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _pinGateError = formatUserError(e);
      });
    }
  }

  Future<void> _submitGatePin() async {
    final target = _pendingPinProfile;
    if (target == null || _verifyingGatePin) return;
    final pin = _pinGateController.text.trim();
    if (pin.length != 4) {
      setState(() => _pinGateError = 'Vui lòng nhập đủ 4 chữ số.');
      return;
    }

    setState(() {
      _verifyingGatePin = true;
      _pinGateError = null;
    });

    final repo = widget.dependencies.profileRepository;
    try {
      if (repo.activeProfileId == target.id) {
        final ok = target.hasPin
            ? await repo.verifyProfilePin(target.id, pin)
            : true;
        if (!ok) {
          throw StateError('Mã PIN hồ sơ không chính xác.');
        }
      } else {
        await repo.switchProfile(target.id, pin: pin);
      }
      if (!mounted) return;
      setState(() {
        _verifyingGatePin = false;
        _pendingPinProfile = null;
        _pinGateError = null;
        _profileGateCompleted = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _verifyingGatePin = false;
        _pinGateError = formatUserError(e);
      });
    }
  }

  String _maturityBadgeLabel(ViewerProfile profile) {
    if (profile.isKids || profile.maxMaturity == ViewerProfile.maturityKids) {
      return 'Trẻ em';
    }
    if (profile.maxMaturity == ViewerProfile.maturityTeen) {
      return 'Thiếu niên';
    }
    return '';
  }

  Widget _buildProfileGateOverlay(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final secondaryTextColor = textTheme.bodySmall?.color ??
        colorScheme.onSurface.withValues(alpha: 0.72);
    final profiles = widget.dependencies.profileRepository.profiles;
    final pendingTarget = _pendingPinProfile;

    return Positioned.fill(
      child: FocusScope(
        autofocus: true,
        child: Material(
          color: colors.background.withValues(alpha: 0.98),
          child: SafeArea(
            child: TvOverscanGuard(
              backgroundColor: Colors.transparent,
              child: Center(
                child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: pendingTarget != null
                    ? Card(
                        color: colors.surface,
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CircleAvatar(
                                radius: 30,
                                backgroundColor:
                                    Color(pendingTarget.avatarColorHex),
                                child: Icon(
                                  pendingTarget.isKids
                                      ? Icons.child_care
                                      : Icons.lock_outline,
                                  size: 28,
                                  color: Colors.black,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Text(
                                pendingTarget.name,
                                style: Theme.of(context)
                                    .textTheme
                                    .titleLarge
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                pendingTarget.hasPin
                                    ? 'Nhập mã PIN 4 chữ số để mở hồ sơ này'
                                    : 'Nhập mã PIN phụ huynh để chuyển hồ sơ',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: secondaryTextColor,
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(height: 18),
                              SizedBox(
                                width: 220,
                                child: TvTextFieldEscape(
                                  controller: _pinGateController,
                                  builder: (context, focusNode) => TextField(
                                    controller: _pinGateController,
                                    focusNode: focusNode,
                                    obscureText: true,
                                    maxLength: 4,
                                    autofocus: true,
                                    textAlign: TextAlign.center,
                                    keyboardType: TextInputType.number,
                                    decoration: const InputDecoration(
                                      labelText: 'Mã PIN',
                                      counterText: '',
                                    ),
                                    onSubmitted: (_) => _submitGatePin(),
                                  ),
                                ),
                              ),
                              if (_pinGateError != null) ...[
                                const SizedBox(height: 10),
                                Text(
                                  _pinGateError!,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: colorScheme.error,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 18),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  TextButton(
                                    onPressed: _verifyingGatePin
                                        ? null
                                        : () {
                                            setState(() {
                                              _pendingPinProfile = null;
                                              _pinGateError = null;
                                            });
                                          },
                                    child: const Text('Quay lại'),
                                  ),
                                  const SizedBox(width: 12),
                                  FilledButton(
                                    onPressed: _verifyingGatePin
                                        ? null
                                        : _submitGatePin,
                                    child: _verifyingGatePin
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Text('Xác nhận'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Ai đang xem?',
                            textAlign: TextAlign.center,
                            style: Theme.of(context)
                                .textTheme
                                .headlineMedium
                                ?.copyWith(fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 28),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 20,
                            runSpacing: 20,
                            children: [
                              for (var i = 0; i < profiles.length; i++)
                                Builder(
                                  builder: (context) {
                                    final p = profiles[i];
                                    final isActive = widget.dependencies
                                            .profileRepository
                                            .activeProfileId ==
                                        p.id;
                                    return TvFocusable(
                                      autofocus: i == 0,
                                      borderRadius: BorderRadius.circular(16),
                                      scaleOnFocus: 1.04,
                                      scaleOnHover: 1.03,
                                      semanticLabel: p.name,
                                      onTap: () => _selectProfileFromGate(p),
                                      builder: (context, isFocused, isHovered) {
                                        return Container(
                                          width: 128,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 16,
                                          ),
                                          decoration: BoxDecoration(
                                            color: isHovered
                                                ? colors.surfaceElevated
                                                : colors.surface,
                                            borderRadius:
                                                BorderRadius.circular(16),
                                            border: Border.all(
                                              color: isActive || isHovered
                                                  ? colorScheme.primary
                                                      .withValues(alpha: 0.75)
                                                  : colorScheme.outline,
                                            ),
                                          ),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Stack(
                                                clipBehavior: Clip.none,
                                                children: [
                                                  CircleAvatar(
                                                    radius: 30,
                                                    backgroundColor: Color(
                                                      p.avatarColorHex,
                                                    ),
                                                    child: Icon(
                                                      p.isKids
                                                          ? Icons.child_care
                                                          : Icons.person,
                                                      size: 30,
                                                      color: Colors.black,
                                                    ),
                                                  ),
                                                  if (p.hasPin)
                                                    Positioned(
                                                      right: -2,
                                                      bottom: -2,
                                                      child: Container(
                                                        padding:
                                                            const EdgeInsets
                                                                .all(4),
                                                        decoration:
                                                            BoxDecoration(
                                                          color: colors
                                                              .surfaceElevated,
                                                          shape:
                                                              BoxShape.circle,
                                                          border: Border.all(
                                                            color: colorScheme
                                                                .primary,
                                                          ),
                                                        ),
                                                        child: Icon(
                                                          Icons.lock_rounded,
                                                          size: 12,
                                                          color: colorScheme
                                                              .primary,
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              ),
                                              const SizedBox(height: 10),
                                              Text(
                                                p.name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  fontWeight: FontWeight.w700,
                                                  fontSize: 14,
                                                  color: colorScheme.onSurface,
                                                ),
                                              ),
                                              if (_maturityBadgeLabel(p)
                                                  .isNotEmpty) ...[
                                                const SizedBox(height: 4),
                                                Text(
                                                  _maturityBadgeLabel(p),
                                                  style: TextStyle(
                                                    color: colorScheme.primary,
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        );
                                      },
                                    );
                                  },
                                ),
                            ],
                          ),
                          if (_pinGateError != null) ...[
                            const SizedBox(height: 16),
                            Text(
                              _pinGateError!,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: colorScheme.error),
                            ),
                          ],
                        ],
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
      ),
    );
  }

  @override
  void dispose() {
    widget.dependencies.settingsRepository
        .removeListener(_handleSettingsChanged);
    _webAuthStorageDebounce?.cancel();
    _pinGateController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _stopWebStorageListener?.call();
    _deepLinkSub?.cancel();
    shutdownOwnedLocalApiServer();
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
        const SingleActivator(
          LogicalKeyboardKey.select,
          includeRepeats: false,
        ): const ActivateIntent(),
        const SingleActivator(
          LogicalKeyboardKey.gameButtonA,
          includeRepeats: false,
        ): const ActivateIntent(),
        const SingleActivator(
          LogicalKeyboardKey.goBack,
          includeRepeats: false,
        ): const DismissIntent(),
        const SingleActivator(
          LogicalKeyboardKey.browserBack,
          includeRepeats: false,
        ): const DismissIntent(),
      },
      theme: _cachedTheme,
      routerConfig: _router,
      builder: (context, child) {
        return ListenableBuilder(
          listenable: widget.dependencies.profileRepository,
          builder: (context, _) {
            final content = GlobalOverlayHost(
              dependencies: widget.dependencies,
              router: _router,
              child: child ?? const SizedBox.shrink(),
            );
            if (!_shouldShowProfileGate()) {
              return content;
            }
            return Stack(
              fit: StackFit.expand,
              children: [
                ExcludeFocus(
                  excluding: true,
                  child: ExcludeSemantics(
                    excluding: true,
                    child: IgnorePointer(
                      ignoring: true,
                      child: content,
                    ),
                  ),
                ),
                _buildProfileGateOverlay(context),
              ],
            );
          },
        );
      },
    );
  }
}

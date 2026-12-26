import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/app_dependencies.dart';
import '../data/repositories/playback_repository.dart';
import '../data/repositories/watch_party_repository.dart';
import 'core/app_motion.dart';
import 'core/app_shell.dart';
import 'core/app_theme.dart';
import 'core/app_transitions.dart';
import 'core/tv_focus_utils.dart';
import 'core/user_error_formatter.dart';
import 'features/account/account_screen.dart' deferred as account_screen_lib;
import 'features/admin/admin_screen.dart' deferred as admin_screen_lib;
import 'features/home/home_screen.dart';
import 'features/library/library_screen.dart' deferred as library_screen_lib;
import 'features/notifications/notifications_screen.dart'
    deferred as notifications_screen_lib;
import 'features/person/person_detail_screen.dart'
    deferred as person_detail_screen_lib;
import 'features/plans/plans_screen.dart' deferred as plans_screen_lib;
import 'features/rewards/rewards_screen.dart' deferred as rewards_screen_lib;
import 'features/schedule/schedule_screen.dart'
    deferred as schedule_screen_lib;
import 'features/search/search_screen.dart' deferred as search_screen_lib;
import 'features/shorts/shorts_screen.dart' deferred as shorts_screen_lib;
import 'features/support/support_screen.dart'
    deferred as support_screen_lib;
import 'features/title_detail/title_detail_screen.dart'
    deferred as title_detail_screen_lib;
import 'features/watch/watch_screen.dart' deferred as watch_screen_lib;

final Map<String, bool> _loadedLibraries = <String, bool>{};
final Map<String, Future<void>> _inFlightLibraryLoads =
    <String, Future<void>>{};

class _DeferredScreenLoader extends StatefulWidget {
  const _DeferredScreenLoader({
    required this.libraryKey,
    required this.loadLibrary,
    required this.builder,
  });

  final String libraryKey;
  final Future<void> Function() loadLibrary;
  final WidgetBuilder builder;

  @override
  State<_DeferredScreenLoader> createState() => _DeferredScreenLoaderState();
}

class _DeferredScreenLoaderState extends State<_DeferredScreenLoader> {
  late bool _isLoaded;
  Object? _loadError;

  @override
  void initState() {
    super.initState();
    _isLoaded = _loadedLibraries[widget.libraryKey] == true;
    if (!_isLoaded) {
      _triggerLoad();
    }
  }

  @override
  void didUpdateWidget(covariant _DeferredScreenLoader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.libraryKey != widget.libraryKey) {
      _loadError = null;
      _isLoaded = _loadedLibraries[widget.libraryKey] == true;
      if (!_isLoaded) {
        _triggerLoad();
      }
    }
  }

  void _triggerLoad() {
    final key = widget.libraryKey;
    var future = _inFlightLibraryLoads[key];
    if (future == null) {
      late final Future<void> created;
      created = widget.loadLibrary().then((_) {
        _loadedLibraries[key] = true;
      }).whenComplete(() {
        if (identical(_inFlightLibraryLoads[key], created)) {
          _inFlightLibraryLoads.remove(key);
        }
      });
      _inFlightLibraryLoads[key] = created;
      future = created;
    }

    future.then(
      (_) {
        if (!mounted || widget.libraryKey != key) return;
        setState(() {
          _isLoaded = true;
          _loadError = null;
        });
      },
      onError: (Object error) {
        if (!mounted || widget.libraryKey != key) return;
        setState(() {
          _loadError = error;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoaded) {
      return widget.builder(context);
    }
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    if (_loadError != null) {
      return Scaffold(
        backgroundColor: colors.background,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.cloud_off_rounded,
                  size: 44,
                  color: textTheme.bodySmall?.color,
                ),
                const SizedBox(height: 12),
                const Text(
                  'Không thể tải màn hình. Vui lòng thử lại.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () {
                    setState(() => _loadError = null);
                    _triggerLoad();
                  },
                  child: const Text('Thử lại'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return ColoredBox(
      color: colors.background,
      child: Center(
        child: SizedBox(
          width: 28,
          height: 28,
          child: CircularProgressIndicator(
            strokeWidth: 2.5,
            color: colorScheme.primary,
          ),
        ),
      ),
    );
  }
}

String buildTitleRoute(String slug) => '/title/${Uri.encodeComponent(slug)}';

String buildPersonRoute(String name) =>
    '/person/${Uri.encodeComponent(name.trim())}';

bool isShellBranchPath(String route) {
  final rawPath = Uri.tryParse(route)?.path ?? route;
  final cleanPath =
      rawPath.length > 1 ? rawPath.replaceFirst(RegExp(r'/+$'), '') : rawPath;
  return cleanPath == '' ||
      cleanPath == '/' ||
      cleanPath == '/shorts' ||
      cleanPath == '/search' ||
      cleanPath == '/library' ||
      cleanPath == '/account';
}

void navigateAppRoute(BuildContext context, String route) {
  if (isShellBranchPath(route)) {
    context.go(route);
  } else {
    context.push(route);
  }
}

String buildWatchRoute(
  String slug, {
  String? episodeId,
  String? offlineId,
  String? partyCode,
  String? sourceId,
  int? resumeSeconds,
}) {
  final base = '/watch/${Uri.encodeComponent(slug)}';
  final params = <String, String>{
    if (episodeId != null && episodeId.isNotEmpty) 'episodeId': episodeId,
    if (offlineId != null && offlineId.isNotEmpty) 'offlineId': offlineId,
    if (partyCode != null && partyCode.isNotEmpty) 'party': partyCode,
    if (sourceId != null && sourceId.isNotEmpty) 'sourceId': sourceId,
    if (resumeSeconds != null && resumeSeconds > 0)
      'resume': '$resumeSeconds',
  };
  if (params.isEmpty) return base;
  return Uri(path: base, queryParameters: params).toString();
}

int? parseWatchResumeSeconds(Map<String, String> queryParameters) {
  final raw = (queryParameters['resume'] ?? queryParameters['t'])?.trim();
  if (raw == null || raw.isEmpty) return null;
  final parsed = double.tryParse(raw);
  if (parsed == null || !parsed.isFinite || parsed < 0) return null;
  return parsed.round();
}

class _WatchPartyDeepLinkResolver extends StatefulWidget {
  const _WatchPartyDeepLinkResolver({
    required this.code,
    required this.watchPartyRepository,
    this.fallbackSlug,
    this.fallbackEpisodeId,
    this.sourceId,
    this.resumeSeconds,
  });

  final String code;
  final WatchPartyRepository watchPartyRepository;
  final String? fallbackSlug;
  final String? fallbackEpisodeId;
  final String? sourceId;
  final int? resumeSeconds;

  @override
  State<_WatchPartyDeepLinkResolver> createState() =>
      _WatchPartyDeepLinkResolverState();
}

class _WatchPartyDeepLinkResolverState
    extends State<_WatchPartyDeepLinkResolver> {
  String? _errorMessage;
  bool _isResolving = true;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  Future<void> _resolve() async {
    if (mounted) {
      setState(() {
        _isResolving = true;
        _errorMessage = null;
      });
    }
    try {
      final room = await widget.watchPartyRepository.fetchRoom(widget.code);
      if (!mounted) return;
      final slug = room.titleSlug.trim().isNotEmpty
          ? room.titleSlug.trim()
          : (widget.fallbackSlug?.trim() ?? '');
      if (slug.isEmpty) {
        setState(() {
          _isResolving = false;
          _errorMessage = 'Không tìm thấy phim cho phòng xem chung này.';
        });
        return;
      }
      final resolvedEpisodeId = room.episodeId.trim().isNotEmpty
          ? room.episodeId.trim()
          : widget.fallbackEpisodeId;
      final resolvedCode = room.code.trim().isNotEmpty
          ? room.code.trim().toUpperCase()
          : widget.code;
      final target = buildWatchRoute(
        slug,
        episodeId: resolvedEpisodeId,
        partyCode: resolvedCode,
        sourceId: widget.sourceId,
        resumeSeconds: widget.resumeSeconds,
      );
      context.pushReplacement(target);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isResolving = false;
        _errorMessage = formatUserError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    if (_isResolving) {
      return Scaffold(
        backgroundColor: colors.background,
        body: Center(
          child: SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              color: colorScheme.primary,
            ),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: colors.background,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.groups_outlined,
                size: 48,
                color: textTheme.bodySmall?.color,
              ),
              const SizedBox(height: 12),
              Text(
                _errorMessage ?? 'Không thể tham gia phòng xem chung.',
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium,
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton(
                    onPressed: _resolve,
                    child: const Text('Thử lại'),
                  ),
                  FilledButton(
                    onPressed: () => context.go('/'),
                    child: const Text('Về Trang chủ'),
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

class _HandoffClaimResolver extends StatefulWidget {
  const _HandoffClaimResolver({
    required this.handoffId,
    required this.playbackRepository,
  });

  final String handoffId;
  final PlaybackRepository playbackRepository;

  @override
  State<_HandoffClaimResolver> createState() => _HandoffClaimResolverState();
}

class _HandoffClaimResolverState extends State<_HandoffClaimResolver> {
  String? _errorMessage;
  bool _isResolving = true;
  int _resolveEpoch = 0;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _HandoffClaimResolver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.handoffId != widget.handoffId) {
      _resolve();
    }
  }

  Future<void> _resolve() async {
    final epoch = ++_resolveEpoch;
    if (mounted) {
      setState(() {
        _isResolving = true;
        _errorMessage = null;
      });
    }
    try {
      final handoff = await widget.playbackRepository.claimHandoff(
        widget.handoffId,
      );
      if (!mounted || epoch != _resolveEpoch) return;
      final slug = handoff?.titleSlug.trim() ?? '';
      if (handoff == null || slug.isEmpty) {
        setState(() {
          _isResolving = false;
          _errorMessage = 'Liên kết chuyển tiếp đã hết hạn hoặc không hợp lệ.';
        });
        return;
      }
      final resumeSeconds = handoff.positionSeconds.round();
      final target = buildWatchRoute(
        slug,
        episodeId: handoff.episodeId,
        sourceId: handoff.sourceId,
        resumeSeconds: resumeSeconds > 0 ? resumeSeconds : null,
      );
      context.pushReplacement(target);
    } catch (e) {
      if (!mounted || epoch != _resolveEpoch) return;
      setState(() {
        _isResolving = false;
        _errorMessage = formatUserError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    if (_isResolving) {
      return Scaffold(
        backgroundColor: colors.background,
        body: Center(
          child: SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              color: colorScheme.primary,
            ),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: colors.background,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.devices_rounded,
                size: 48,
                color: textTheme.bodySmall?.color,
              ),
              const SizedBox(height: 12),
              Text(
                _errorMessage ?? 'Không thể tiếp tục phiên phát từ thiết bị khác.',
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium,
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton(
                    onPressed: _resolve,
                    child: const Text('Thử lại'),
                  ),
                  FilledButton(
                    onPressed: () => context.go('/'),
                    child: const Text('Về Trang chủ'),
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

String? normalizeDeepLinkUri(Uri uri) {
  if (uri.scheme.toLowerCase() == 'movieplatform') {
    final segments = <String>[
      if (uri.host.isNotEmpty) uri.host,
      ...uri.pathSegments.where((s) => s.isNotEmpty),
    ];

    if (segments.length >= 2 && segments[0] == 'auth' && segments[1] == 'callback') {
      return '/account';
    }

    if (segments.length >= 2 && segments[0] == 'title') {
      final targetPath = buildTitleRoute(segments[1]);
      return uri.hasQuery ? '$targetPath?${uri.query}' : targetPath;
    }

    if (segments.length >= 2 && segments[0] == 'watch') {
      final targetPath = buildWatchRoute(segments[1]);
      return uri.hasQuery ? '$targetPath?${uri.query}' : targetPath;
    }

    if (segments.length >= 2 && segments[0] == 'person') {
      final targetPath = buildPersonRoute(segments[1]);
      return uri.hasQuery ? '$targetPath?${uri.query}' : targetPath;
    }

    if (segments.length >= 2 && segments[0] == 'shorts') {
      final shortId = segments[1].trim();
      final params = <String, String>{
        ...uri.queryParameters,
        if (shortId.isNotEmpty) 'shortId': shortId,
      };
      return params.isEmpty
          ? '/shorts'
          : Uri(path: '/shorts', queryParameters: params).toString();
    }

    if (segments.isNotEmpty && segments[0] == 'handoff') {
      final rawId = segments.length >= 2
          ? segments[1]
          : (uri.queryParameters['id'] ??
              uri.queryParameters['handoffId'] ??
              '');
      final handoffId = rawId.trim();
      if (handoffId.isNotEmpty) {
        final remainingQuery = Map<String, String>.from(uri.queryParameters)
          ..remove('id')
          ..remove('handoffId');
        final basePath = '/handoff/${Uri.encodeComponent(handoffId)}';
        return remainingQuery.isEmpty
            ? basePath
            : Uri(path: basePath, queryParameters: remainingQuery).toString();
      }
    }

    if (segments.isNotEmpty && segments[0] == 'party') {
      final rawCode = segments.length >= 2
          ? segments[1]
          : (uri.queryParameters['code'] ?? '');
      final code = rawCode.trim().toUpperCase();
      if (code.isNotEmpty) {
        final slug =
            (uri.queryParameters['slug'] ?? uri.queryParameters['title'] ?? '')
                .trim();
        if (slug.isNotEmpty) {
          return buildWatchRoute(
            slug,
            episodeId: uri.queryParameters['episodeId'],
            sourceId: uri.queryParameters['sourceId'],
            partyCode: code,
            resumeSeconds: parseWatchResumeSeconds(uri.queryParameters),
          );
        }
        final remainingQuery = Map<String, String>.from(uri.queryParameters)
          ..remove('code');
        final basePath = '/party/${Uri.encodeComponent(code)}';
        return remainingQuery.isEmpty
            ? basePath
            : Uri(path: basePath, queryParameters: remainingQuery).toString();
      }
    }

    if (segments.length == 1 && segments[0] == 'downloads') {
      const targetPath = '/library?tab=3';
      return uri.hasQuery ? '$targetPath&${uri.query}' : targetPath;
    }

    if (segments.length == 1 &&
        const {
          'plans',
          'rewards',
          'library',
          'search',
          'shorts',
          'account',
          'admin',
          'schedule',
          'notifications',
          'support',
        }.contains(segments[0])) {
      final targetPath = '/${segments[0]}';
      return uri.hasQuery ? '$targetPath?${uri.query}' : targetPath;
    }

    return '/';
  }

  final rawPath = uri.path;
  final cleanPath =
      rawPath.length > 1 ? rawPath.replaceFirst(RegExp(r'/+$'), '') : rawPath;
  if (cleanPath == '/auth/callback') {
    return '/account';
  }
  if (cleanPath == '/' &&
      (uri.queryParameters.containsKey('code') ||
          uri.queryParameters.containsKey('error') ||
          uri.queryParameters.containsKey('error_description'))) {
    return '/account';
  }
  const staticAliases = <String, String>{
    '/goi-cuoc': '/plans',
    '/downloads': '/library?tab=3',
    '/doi-thuong': '/rewards',
    '/lich-chieu': '/schedule',
    '/sap-chieu': '/schedule?tab=upcoming',
    '/phim-sap-chieu': '/schedule?tab=upcoming',
    '/ho-tro': '/support',
    '/tai-khoan': '/account',
    '/tim-kiem': '/search',
    '/phim-ngan': '/shorts',
    '/login': '/account',
    '/dang-nhap': '/account',
  };
  final directTarget = staticAliases[cleanPath];
  if (directTarget != null) {
    if (!uri.hasQuery) return directTarget;
    final sep = directTarget.contains('?') ? '&' : '?';
    return '$directTarget$sep${uri.query}';
  }

  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.length >= 2 && segments[0] == 'phim') {
    final targetPath = buildTitleRoute(segments[1]);
    return uri.hasQuery ? '$targetPath?${uri.query}' : targetPath;
  }
  if (segments.length >= 2 && segments[0] == 'xem') {
    final targetPath = buildWatchRoute(segments[1]);
    return uri.hasQuery ? '$targetPath?${uri.query}' : targetPath;
  }
  if (segments.length >= 2 && segments[0] == 'shorts') {
    final shortId = segments[1].trim();
    final params = <String, String>{
      ...uri.queryParameters,
      if (shortId.isNotEmpty) 'shortId': shortId,
    };
    return params.isEmpty
        ? '/shorts'
        : Uri(path: '/shorts', queryParameters: params).toString();
  }

  if (cleanPath != rawPath) {
    return uri.hasQuery ? '$cleanPath?${uri.query}' : cleanPath;
  }

  return null;
}

bool _isShortsLocation(String route) {
  final rawPath = Uri.tryParse(route)?.path ?? route;
  final cleanPath =
      rawPath.length > 1 ? rawPath.replaceFirst(RegExp(r'/+$'), '') : rawPath;
  return cleanPath == '/shorts';
}

GoRouter createAppRouter(
  AppDependencies deps, {
  String? initialLocation,
}) {
  GoRouter.optionURLReflectsImperativeAPIs = true;
  final rootNavigatorKey = GlobalKey<NavigatorState>();
  final homeRetapSignal = ValueNotifier<int>(0);
  final shortsActiveSignal = ValueNotifier<bool>(
    _isShortsLocation(initialLocation ?? '/'),
  );
  String? lastTriggeredSearchUri;
  var searchRouteEpoch = 0;

  final router = GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: initialLocation ?? '/',
    overridePlatformDefaultLocation: initialLocation != null,
    redirect: (context, state) {
      final normalized = normalizeDeepLinkUri(state.uri);
      if (normalized != null) return normalized;

      final currentPath = state.uri.path;
      final currentUri = state.uri.toString();
      if (currentPath == '/search') {
        if (state.uri.queryParameters.isEmpty) {
          lastTriggeredSearchUri = null;
        } else if (currentUri != lastTriggeredSearchUri) {
          searchRouteEpoch += 1;
          lastTriggeredSearchUri = currentUri;
        }
      }
      return null;
    },
    errorBuilder: (context, state) {
      final textTheme = Theme.of(context).textTheme;
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.explore_off_outlined,
                  size: 56,
                  color: textTheme.bodySmall?.color,
                ),
                const SizedBox(height: 16),
                Text(
                  'Không tìm thấy trang',
                  style: textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  state.uri.path,
                  textAlign: TextAlign.center,
                  style: textTheme.bodySmall,
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => context.go('/'),
                  child: const Text('Về Trang chủ'),
                ),
              ],
            ),
          ),
        ),
      );
    },
    routes: [
      StatefulShellRoute(
        navigatorContainerBuilder: (context, navigationShell, children) {
          return FocusSafeBranchContainer(
            currentIndex: navigationShell.currentIndex,
            children: children,
          );
        },
        builder: (context, state, navigationShell) {
          return AppShell(
            navigationShell: navigationShell,
            onReselectHome: () => homeRetapSignal.value++,
            connectivityMonitor: deps.connectivityMonitor,
            realtimeEventsService: deps.realtimeEventsService,
            pwaInstallService: deps.pwaInstallService,
            catalogRepository: deps.catalogRepository,
            profileRepository: deps.profileRepository,
            settingsRepository: deps.settingsRepository,
            playbackRepository: deps.playbackRepository,
          );
        },
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/',
                pageBuilder: (context, state) => buildShellTabPage(
                  key: state.pageKey,
                  child: HomeScreen(
                    catalogRepository: deps.catalogRepository,
                    authSession: deps.authRepository,
                    playbackRepository: deps.playbackRepository,
                    profileRepository: deps.profileRepository,
                    settingsRepository: deps.settingsRepository,
                    commercialRepository: deps.commercialRepository,
                    coinRepository: deps.coinRepository,
                    userSyncRepository: deps.userSyncRepository,
                    activityBus: deps.activityBus,
                    homeRetapSignal: homeRetapSignal,
                  ),
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/shorts',
                pageBuilder: (context, state) => buildShellTabPage(
                  key: state.pageKey,
                  child: _DeferredScreenLoader(
                    libraryKey: 'shorts',
                    loadLibrary: shorts_screen_lib.loadLibrary,
                    builder: (_) => shorts_screen_lib.ShortsScreen(
                      shortsRepository: deps.shortsRepository,
                      catalogRepository: deps.catalogRepository,
                      playbackRepository: deps.playbackRepository,
                      reviewRepository: deps.reviewRepository,
                      authSession: deps.authRepository,
                      playerEngineFactory: deps.playerEngineFactory,
                      isTabActiveListenable: shortsActiveSignal,
                      activityBus: deps.activityBus,
                      settingsRepository: deps.settingsRepository,
                      profileRepository: deps.profileRepository,
                      localDb: deps.localDb,
                      commercialRepository: deps.commercialRepository,
                    ),
                  ),
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/search',
                pageBuilder: (context, state) {
                  final rawCategory = state.uri.queryParameters['category'];
                  final legacySource =
                      state.uri.queryParameters['source']?.trim().toLowerCase();
                  final resolvedCategory =
                      (rawCategory != null && rawCategory.trim().isNotEmpty)
                          ? rawCategory
                          : (legacySource == 'ai' || legacySource == 'archive')
                              ? legacySource
                              : null;
                  return buildShellTabPage(
                    key: state.pageKey,
                    child: _DeferredScreenLoader(
                      libraryKey: 'search',
                      loadLibrary: search_screen_lib.loadLibrary,
                      builder: (_) => search_screen_lib.SearchScreen(
                        catalogRepository: deps.catalogRepository,
                        profileRepository: deps.profileRepository,
                        authSession: deps.authRepository,
                        userSyncRepository: deps.userSyncRepository,
                        activityBus: deps.activityBus,
                        routeTriggerEpoch: searchRouteEpoch,
                        initialQuery: state.uri.queryParameters['q'],
                        initialSort: state.uri.queryParameters['sort'],
                        initialGenre: state.uri.queryParameters['genre'],
                        initialType: state.uri.queryParameters['type'],
                        initialCountry: state.uri.queryParameters['country'],
                        initialCategory: resolvedCategory,
                        initialYear: int.tryParse(
                          state.uri.queryParameters['year'] ?? '',
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/library',
                pageBuilder: (context, state) {
                  final rawTab =
                      state.uri.queryParameters['tab']?.trim().toLowerCase();
                  final tab = rawTab == 'downloads'
                      ? 3
                      : (int.tryParse(rawTab ?? '0') ?? 0);
                  return buildShellTabPage(
                    key: state.pageKey,
                    child: _DeferredScreenLoader(
                      libraryKey: 'library',
                      loadLibrary: library_screen_lib.loadLibrary,
                      builder: (_) => library_screen_lib.LibraryScreen(
                        initialTab: tab,
                        catalogRepository: deps.catalogRepository,
                        offlineRepository: deps.offlineRepository,
                        authSession: deps.authRepository,
                        playbackRepository: deps.playbackRepository,
                        profileRepository: deps.profileRepository,
                        userSyncRepository: deps.userSyncRepository,
                        activityBus: deps.activityBus,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/account',
                pageBuilder: (context, state) => buildShellTabPage(
                  key: state.pageKey,
                  child: _DeferredScreenLoader(
                    libraryKey: 'account',
                    loadLibrary: account_screen_lib.loadLibrary,
                    builder: (_) => account_screen_lib.AccountScreen(
                      authSession: deps.authRepository,
                      billingRepository: deps.billingRepository,
                      settingsRepository: deps.settingsRepository,
                      profileRepository: deps.profileRepository,
                      coinRepository: deps.coinRepository,
                      userSyncRepository: deps.userSyncRepository,
                      activityBus: deps.activityBus,
                      consumePendingAuthError: deps.consumePendingAuthError,
                      appUpdateService: deps.appUpdateService,
                      pwaInstallService: deps.pwaInstallService,
                      windowControl: deps.windowControl,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/schedule',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) => buildDetailTransitionPage(
          key: state.pageKey,
          child: TvOverscanGuard(
            child: _DeferredScreenLoader(
              libraryKey: 'schedule',
              loadLibrary: schedule_screen_lib.loadLibrary,
              builder: (_) => schedule_screen_lib.ScheduleScreen(
                catalogRepository: deps.catalogRepository,
                profileRepository: deps.profileRepository,
                commercialRepository: deps.commercialRepository,
                activityBus: deps.activityBus,
                initialTab: state.uri.queryParameters['tab'],
              ),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/notifications',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) => buildDetailTransitionPage(
          key: state.pageKey,
          child: TvOverscanGuard(
            child: _DeferredScreenLoader(
              libraryKey: 'notifications',
              loadLibrary: notifications_screen_lib.loadLibrary,
              builder: (_) => notifications_screen_lib.NotificationsScreen(
                commercialRepository: deps.commercialRepository,
                activityBus: deps.activityBus,
                settingsRepository: deps.settingsRepository,
              ),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/support',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) => buildDetailTransitionPage(
          key: state.pageKey,
          child: TvOverscanGuard(
            child: _DeferredScreenLoader(
              libraryKey: 'support',
              loadLibrary: support_screen_lib.loadLibrary,
              builder: (_) => support_screen_lib.SupportScreen(
                commercialRepository: deps.commercialRepository,
                authSession: deps.authRepository,
              ),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/plans',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) => buildDetailTransitionPage(
          key: state.pageKey,
          child: TvOverscanGuard(
            child: _DeferredScreenLoader(
              libraryKey: 'plans',
              loadLibrary: plans_screen_lib.loadLibrary,
              builder: (_) => plans_screen_lib.PlansScreen(
                billingRepository: deps.billingRepository,
                authSession: deps.authRepository,
                commercialRepository: deps.commercialRepository,
                userSyncRepository: deps.userSyncRepository,
                activityBus: deps.activityBus,
                initialPaymentStatus: state.uri.queryParameters['status'],
              ),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/rewards',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) => buildDetailTransitionPage(
          key: state.pageKey,
          child: TvOverscanGuard(
            child: _DeferredScreenLoader(
              libraryKey: 'rewards',
              loadLibrary: rewards_screen_lib.loadLibrary,
              builder: (_) => rewards_screen_lib.RewardsScreen(
                coinRepository: deps.coinRepository,
                authSession: deps.authRepository,
                activityBus: deps.activityBus,
              ),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/admin',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) => buildDetailTransitionPage(
          key: state.pageKey,
          child: TvOverscanGuard(
            child: _DeferredScreenLoader(
              libraryKey: 'admin',
              loadLibrary: admin_screen_lib.loadLibrary,
              builder: (_) => admin_screen_lib.AdminScreen(
                reviewRepository: deps.reviewRepository,
                catalogRepository: deps.catalogRepository,
                authSession: deps.authRepository,
                commercialRepository: deps.commercialRepository,
                billingRepository: deps.billingRepository,
              ),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/person/:name',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) {
          final personName = state.pathParameters['name']!;
          return buildDetailTransitionPage(
            key: state.pageKey,
            child: TvOverscanGuard(
              child: _DeferredScreenLoader(
                libraryKey: 'person_detail',
                loadLibrary: person_detail_screen_lib.loadLibrary,
                builder: (_) => person_detail_screen_lib.PersonDetailScreen(
                  personName: personName,
                  catalogRepository: deps.catalogRepository,
                  profileRepository: deps.profileRepository,
                ),
              ),
            ),
          );
        },
      ),
      GoRoute(
        path: '/title/:slug',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) {
          final slug = state.pathParameters['slug']!;
          return buildDetailTransitionPage(
            key: state.pageKey,
            child: TvOverscanGuard(
              child: _DeferredScreenLoader(
                libraryKey: 'title_detail',
                loadLibrary: title_detail_screen_lib.loadLibrary,
                builder: (_) => title_detail_screen_lib.TitleDetailScreen(
                  slug: slug,
                  catalogRepository: deps.catalogRepository,
                  offlineRepository: deps.offlineRepository,
                  reviewRepository: deps.reviewRepository,
                  authSession: deps.authRepository,
                  profileRepository: deps.profileRepository,
                  settingsRepository: deps.settingsRepository,
                  billingRepository: deps.billingRepository,
                  commercialRepository: deps.commercialRepository,
                  coinRepository: deps.coinRepository,
                  userSyncRepository: deps.userSyncRepository,
                  activityBus: deps.activityBus,
                  windowControl: deps.windowControl,
                ),
              ),
            ),
          );
        },
      ),
      GoRoute(
        path: '/party/:code',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) {
          final code = state.pathParameters['code']!.trim().toUpperCase();
          return buildDetailTransitionPage(
            key: state.pageKey,
            child: TvOverscanGuard(
              child: _WatchPartyDeepLinkResolver(
                code: code,
                watchPartyRepository: deps.watchPartyRepository,
                fallbackSlug: state.uri.queryParameters['slug'],
                fallbackEpisodeId: state.uri.queryParameters['episodeId'],
                sourceId: state.uri.queryParameters['sourceId'],
                resumeSeconds:
                    parseWatchResumeSeconds(state.uri.queryParameters),
              ),
            ),
          );
        },
      ),
      GoRoute(
        path: '/handoff/:handoffId',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) {
          final handoffId = state.pathParameters['handoffId']!.trim();
          return buildDetailTransitionPage(
            key: state.pageKey,
            child: TvOverscanGuard(
              child: _HandoffClaimResolver(
                handoffId: handoffId,
                playbackRepository: deps.playbackRepository,
              ),
            ),
          );
        },
      ),
      GoRoute(
        path: '/watch/:slug',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) {
          final slug = state.pathParameters['slug']!;
          final episodeId = state.uri.queryParameters['episodeId'];
          final offlineId = state.uri.queryParameters['offlineId'];
          final initialPartyCode = state.uri.queryParameters['party'];
          final sourceId = state.uri.queryParameters['sourceId'];
          final resumeSeconds =
              parseWatchResumeSeconds(state.uri.queryParameters);
          return buildCinemaPlayerTransitionPage(
            key: state.pageKey,
            child: _DeferredScreenLoader(
              libraryKey: 'watch',
              loadLibrary: watch_screen_lib.loadLibrary,
              builder: (_) => watch_screen_lib.WatchScreen(
                slug: slug,
                episodeId: episodeId,
                offlineId: offlineId,
                initialPartyCode: initialPartyCode,
                initialResumeSeconds: resumeSeconds,
                initialSourceId: sourceId,
                catalogRepository: deps.catalogRepository,
                playbackRepository: deps.playbackRepository,
                offlineRepository: deps.offlineRepository,
                authSession: deps.authRepository,
                windowControl: deps.windowControl,
                playerEngineFactory: deps.playerEngineFactory,
                settingsRepository: deps.settingsRepository,
                reviewRepository: deps.reviewRepository,
                commercialRepository: deps.commercialRepository,
                watchPartyRepository: deps.watchPartyRepository,
                coinRepository: deps.coinRepository,
                activityBus: deps.activityBus,
                profileRepository: deps.profileRepository,
                realtimeEventsService: deps.realtimeEventsService,
              ),
            ),
          );
        },
      ),
    ],
  );

  void syncShortsActive() {
    final currentPath = router.routerDelegate.currentConfiguration.uri.path;
    final nextActive = _isShortsLocation(currentPath);
    if (shortsActiveSignal.value != nextActive) {
      shortsActiveSignal.value = nextActive;
    }
  }

  router.routerDelegate.addListener(syncShortsActive);
  syncShortsActive();
  return router;
}

class FocusSafeBranchContainer extends StatefulWidget {
  const FocusSafeBranchContainer({
    super.key,
    required this.currentIndex,
    required this.children,
  });

  final int currentIndex;
  final List<Widget> children;

  @override
  State<FocusSafeBranchContainer> createState() =>
      _FocusSafeBranchContainerState();
}

class _FocusSafeBranchContainerState extends State<FocusSafeBranchContainer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 190),
    value: 1.0,
  )..addStatusListener(_handleStatus);
  late final Animation<double> _fadeAnimation = _controller.drive(
    CurveTween(curve: AppMotion.easeOut),
  );

  int? _previousIndex;
  int _direction = 1;
  bool _reduceMotion = false;

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _previousIndex != null) {
      if (mounted) {
        setState(() => _previousIndex = null);
      } else {
        _previousIndex = null;
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = AppMotion.isReduced(context);
    if (_reduceMotion && _previousIndex != null) {
      _previousIndex = null;
      _controller.value = 1.0;
    }
  }

  @override
  void didUpdateWidget(covariant FocusSafeBranchContainer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.currentIndex == oldWidget.currentIndex) return;
    if (_reduceMotion) {
      _previousIndex = null;
      _controller.value = 1.0;
      return;
    }
    _previousIndex = oldWidget.currentIndex;
    _direction = widget.currentIndex > oldWidget.currentIndex ? 1 : -1;
    _controller.forward(from: 0.0);
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isDesktop = size.width >= 720;
    final isAnimating = _controller.isAnimating && !_reduceMotion;
    final width = size.width.clamp(1.0, double.infinity);
    final height = size.height.clamp(1.0, double.infinity);
    final enterOffset = isDesktop
        ? Offset(0, _direction * 10.0 / height)
        : Offset(_direction * 10.0 / width, 0);
    final leaveOffset = isDesktop
        ? Offset(0, -_direction * 6.0 / height)
        : Offset(-_direction * 6.0 / width, 0);

    final orderedIndices = <int>[
      for (var i = 0; i < widget.children.length; i++)
        if (i != widget.currentIndex) i,
      if (widget.currentIndex >= 0 &&
          widget.currentIndex < widget.children.length)
        widget.currentIndex,
    ];

    return Stack(
      fit: StackFit.expand,
      children: [
        for (final i in orderedIndices)
          _buildBranchSlot(
            index: i,
            child: widget.children[i],
            isAnimating: isAnimating,
            enterOffset: enterOffset,
            leaveOffset: leaveOffset,
          ),
      ],
    );
  }

  Widget _buildBranchSlot({
    required int index,
    required Widget child,
    required bool isAnimating,
    required Offset enterOffset,
    required Offset leaveOffset,
  }) {
    final isCurrent = index == widget.currentIndex;
    final isLeaving = index == _previousIndex && isAnimating;
    final isVisible = isCurrent || isLeaving;

    final Animation<double> fadeAnimation = isAnimating && isCurrent
        ? _fadeAnimation
        : const AlwaysStoppedAnimation<double>(1.0);
    final Animation<Offset> slideAnimation = isAnimating && isCurrent
        ? _controller.drive(
            Tween<Offset>(
              begin: enterOffset,
              end: Offset.zero,
            ).chain(CurveTween(curve: AppMotion.easeOut)),
          )
        : isLeaving
            ? _controller.drive(
                Tween<Offset>(
                  begin: Offset.zero,
                  end: leaveOffset,
                ).chain(CurveTween(curve: AppMotion.easeOut)),
              )
            : const AlwaysStoppedAnimation<Offset>(Offset.zero);

    return Offstage(
      key: ValueKey<int>(index),
      offstage: !isVisible,
      child: TickerMode(
        enabled: isCurrent,
        child: ExcludeFocus(
          excluding: !isCurrent,
          child: IgnorePointer(
            ignoring: !isCurrent,
            child: FadeTransition(
              opacity: fadeAnimation,
              child: SlideTransition(
                position: slideAnimation,
                child: ColoredBox(
                  color: AppThemeColors.of(context).background,
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

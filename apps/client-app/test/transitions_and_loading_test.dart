import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/coin_repository.dart';
import 'package:movie_client_app/data/repositories/commercial_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/profile_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/domain/models/app_settings.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/short_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/ui/app_router.dart';
import 'package:movie_client_app/ui/core/app_brand_logo.dart';
import 'package:movie_client_app/ui/core/app_motion.dart';
import 'package:movie_client_app/ui/core/app_shell.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/core/app_transitions.dart';
import 'package:movie_client_app/ui/core/fade_in_network_image.dart';
import 'package:movie_client_app/ui/core/proxied_image_url.dart';
import 'package:movie_client_app/ui/core/skeleton_box.dart';
import 'package:movie_client_app/ui/core/title_card.dart';
import 'package:movie_client_app/ui/core/tv_focus_utils.dart';
import 'package:movie_client_app/ui/core/user_error_formatter.dart';
import 'package:movie_client_app/ui/features/home/home_screen.dart';
import 'package:movie_client_app/ui/features/home/home_view_model.dart';
import 'package:movie_client_app/ui/features/schedule/schedule_screen.dart';
import 'package:movie_client_app/ui/features/shorts/shorts_action_rail.dart';
import 'package:movie_client_app/ui/features/title_detail/title_detail_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final Uint8List _kTransparent1x1Png = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

class _FakePngHttpClient extends Fake implements HttpClient {
  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    return _FakePngHttpClientRequest();
  }
}

class _FakePngHttpClientRequest extends Fake implements HttpClientRequest {
  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  Future<HttpClientResponse> close() async => _FakePngHttpClientResponse();
}

class _FakeHttpHeaders extends Fake implements HttpHeaders {
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class _FakePngHttpClientResponse extends Fake implements HttpClientResponse {
  @override
  int get statusCode => HttpStatus.ok;

  @override
  int get contentLength => _kTransparent1x1Png.length;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable([_kTransparent1x1Png]).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

class _MemoryPinStore implements SecureKeyValueStore {
  final Map<String, String> _data = {};

  @override
  Future<void> delete({required String key}) async => _data.remove(key);

  @override
  Future<String?> read({required String key}) async => _data[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
  }
}

class _TestAuthSession extends ChangeNotifier implements AuthSessionPort {
  bool _signedIn = false;

  void setSignedIn(bool value) {
    _signedIn = value;
    notifyListeners();
  }

  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => _signedIn ? 'viewer@example.com' : null;

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => _signedIn ? 'user-1' : null;

  @override
  String getDeviceName() => 'Test-PC';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-test-suite';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async => null;

  @override
  Future<void> initialize() async {}

  @override
  bool get isSignedIn => _signedIn;

  @override
  bool get pendingPasswordRecovery => false;

  @override
  void clearPendingPasswordRecovery() {}

  @override
  Future<void> reloadFromStorage() async {}

  @override
  Future<void> resendConfirmationEmail(String email) async {}

  @override
  Future<Set<String>> fetchEnabledOAuthProviders({
    bool forceRefresh = false,
  }) async =>
      const {'google'};

  @override
  Future<AuthSession> signInWithPassword({
    required String email,
    required String password,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> signOut() async {}

  @override
  Future<void> deleteAccount() async {}

  @override
  Future<void> sendPasswordResetEmail(String email) async {}

  @override
  Future<void> updatePassword(String newPassword) async {}

  @override
  Future<Uri> startOAuthSignIn(String provider, {String? redirectTo}) =>
      throw UnimplementedError();

  @override
  Future<AuthSession> completeOAuthCallback(Uri callbackUri) =>
      throw UnimplementedError();

  @override
  Future<OAuthSignInResult> signInWithOAuthProvider(
    String provider, {
    Future<bool> Function(Uri uri)? openExternalUrl,
    void Function(Uri authorizeUri)? onAuthorizeUriReady,
  }) async =>
      const OAuthSignInResult(status: OAuthSignInStatus.cancelled);

  @override
  Future<void> cancelPendingOAuth() async {}

  @override
  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> updateApiBaseUrl(String url) async {}
}

http.Response _jsonResponse(Object payload, [int status = 200]) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

Map<String, dynamic> _movieJson({
  required String id,
  required String slug,
  required String title,
  String source = 'phimapi',
  String sourceLabel = 'KKPhim',
}) {
  return <String, dynamic>{
    'id': id,
    'slug': slug,
    'type': 'movie',
    'title': title,
    'genres': const [
      {'id': 'g-1', 'slug': 'hanh-dong', 'name': 'Hành Động'},
    ],
    'releaseYear': 2026,
    'source': source,
    'sourceLabel': sourceLabel,
  };
}

void main() {
  sqfliteFfiInit();

  group('Route transitions & AppTheme', () {
    test(
      'AppTheme.dark configures AppFadeSlidePageTransitionsBuilder with snapshotting disabled',
      () {
        final builders = AppTheme.dark().pageTransitionsTheme.builders;
        for (final platform in TargetPlatform.values) {
          final builder = builders[platform];
          expect(builder, isA<AppFadeSlidePageTransitionsBuilder>());
          expect(
            (builder as AppFadeSlidePageTransitionsBuilder).allowSnapshotting,
            isFalse,
          );
        }
      },
    );

    testWidgets(
      'AppFadeSlidePageTransitionsBuilder animates forward and honors disableAnimations',
      (tester) async {
        Future<void> pumpWithDisableAnimations(bool disable) async {
          final navKey = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(disableAnimations: disable),
              child: MaterialApp(
                navigatorKey: navKey,
                theme: AppTheme.dark(),
                home: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const Scaffold(
                            body: Text('Next Route Page'),
                          ),
                        ),
                      );
                    },
                    child: const Text('Push'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Push'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
        }

        await pumpWithDisableAnimations(false);
        expect(find.text('Next Route Page'), findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('Next Route Page'),
            matching: find.byType(SlideTransition),
          ),
          findsWidgets,
        );
        expect(
          find.ancestor(
            of: find.text('Next Route Page'),
            matching: find.byType(FadeTransition),
          ),
          findsWidgets,
        );
        await tester.pumpAndSettle();

        await pumpWithDisableAnimations(true);
        expect(find.text('Next Route Page'), findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('Next Route Page'),
            matching: find.byType(SlideTransition),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Shell, detail, and cinema transition pages animate properly and bypass animations when disabled',
      (tester) async {
        final shellPage = buildShellTabPage(
          key: const ValueKey('shell'),
          child: const SizedBox.shrink(),
        );
        expect(shellPage.transitionDuration, const Duration(milliseconds: 200));
        expect(
          shellPage.reverseTransitionDuration,
          const Duration(milliseconds: 160),
        );

        final detailPage = buildDetailTransitionPage(
          key: const ValueKey('detail'),
          child: const SizedBox.shrink(),
        );
        expect(
          detailPage.transitionDuration,
          const Duration(milliseconds: 260),
        );
        expect(
          detailPage.reverseTransitionDuration,
          const Duration(milliseconds: 200),
        );

        final cinemaPage = buildCinemaPlayerTransitionPage(
          key: const ValueKey('watch'),
          child: const SizedBox.shrink(),
        );
        expect(
          cinemaPage.transitionDuration,
          const Duration(milliseconds: 240),
        );
        expect(
          cinemaPage.reverseTransitionDuration,
          const Duration(milliseconds: 180),
        );

        Future<void> pumpRouteFlow({required bool disableAnimations}) async {
          final router = GoRouter(
            initialLocation: '/',
            routes: [
              GoRoute(
                path: '/',
                pageBuilder: (context, state) => buildShellTabPage(
                  key: state.pageKey,
                  child: Scaffold(
                    body: Column(
                      children: [
                        TextButton(
                          onPressed: () => context.go('/tab'),
                          child: const Text('GoTab'),
                        ),
                        TextButton(
                          onPressed: () => context.push('/detail'),
                          child: const Text('GoDetail'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              GoRoute(
                path: '/tab',
                pageBuilder: (context, state) => buildShellTabPage(
                  key: state.pageKey,
                  child: const Scaffold(body: Text('Tab Screen')),
                ),
              ),
              GoRoute(
                path: '/detail',
                pageBuilder: (context, state) => buildDetailTransitionPage(
                  key: state.pageKey,
                  child: Scaffold(
                    body: TextButton(
                      onPressed: () => context.push('/watch'),
                      child: const Text('GoWatch'),
                    ),
                  ),
                ),
              ),
              GoRoute(
                path: '/watch',
                pageBuilder: (context, state) =>
                    buildCinemaPlayerTransitionPage(
                  key: state.pageKey,
                  child: const Scaffold(body: Text('Watch Cinema')),
                ),
              ),
            ],
          );
          addTearDown(router.dispose);

          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: MaterialApp.router(
                theme: AppTheme.dark(),
                routerConfig: router,
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('GoDetail'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          expect(find.text('GoWatch'), findsOneWidget);
          expect(find.byType(SnapshotWidget), findsNothing);
          if (disableAnimations) {
            expect(
              find.ancestor(
                of: find.text('GoWatch'),
                matching: find.byType(ScaleTransition),
              ),
              findsNothing,
            );
          } else {
            expect(
              find.ancestor(
                of: find.text('GoWatch'),
                matching: find.byType(ScaleTransition),
              ),
              findsOneWidget,
            );
          }
          await tester.pumpAndSettle();

          await tester.tap(find.text('GoWatch'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          expect(find.text('Watch Cinema'), findsOneWidget);
          expect(find.byType(SnapshotWidget), findsNothing);
          if (disableAnimations) {
            expect(
              find.ancestor(
                of: find.text('Watch Cinema'),
                matching: find.byType(ScaleTransition),
              ),
              findsNothing,
            );
          } else {
            expect(
              find.ancestor(
                of: find.text('Watch Cinema'),
                matching: find.byType(ScaleTransition),
              ),
              findsOneWidget,
            );
          }
          await tester.pumpAndSettle();

          router.go('/tab');
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          expect(find.text('Tab Screen'), findsOneWidget);
          if (disableAnimations) {
            expect(
              find.ancestor(
                of: find.text('Tab Screen'),
                matching: find.byType(SlideTransition),
              ),
              findsNothing,
            );
          } else {
            expect(
              find.ancestor(
                of: find.text('Tab Screen'),
                matching: find.byType(SlideTransition),
              ),
              findsOneWidget,
            );
          }
          await tester.pumpAndSettle();
        }

        await pumpRouteFlow(disableAnimations: false);
        await pumpRouteFlow(disableAnimations: true);
      },
    );
  });

  group('Image proxy URL & FadeInNetworkImage & TitleCard', () {
    test(
      'resolveDisplayImageUrl appends resize params on Web and preserves native URLs untouched',
      () {
        const raw = 'https://cdn.example.com/posters/movie.jpg';

        final webUrl = resolveDisplayImageUrl(
          raw,
          apiBaseUrl: 'https://api.example.com/',
          isWeb: true,
          maxWidth: 320,
          maxHeight: 480,
          fit: 'cover',
          quality: 82,
        );
        expect(
          webUrl,
          'https://api.example.com/v1/catalog/image-proxy?url=${Uri.encodeQueryComponent(raw)}&w=320&h=480&fit=cover&q=82',
        );

        final webFiltered = resolveDisplayImageUrl(
          raw,
          apiBaseUrl: 'https://api.example.com',
          isWeb: true,
          maxWidth: 0,
          maxHeight: -10,
          fit: 'invalid-fit',
          quality: 120,
        );
        expect(
          webFiltered,
          'https://api.example.com/v1/catalog/image-proxy?url=${Uri.encodeQueryComponent(raw)}',
        );

        final nativeUrl = resolveDisplayImageUrl(
          raw,
          apiBaseUrl: 'https://api.example.com',
          isWeb: false,
          maxWidth: 320,
          maxHeight: 480,
          fit: 'cover',
          quality: 82,
        );
        expect(nativeUrl, raw);
      },
    );

    testWidgets(
      'FadeInNetworkImage fades async frame from 0->1 and skips animation on sync cache hit',
      (tester) async {
        addTearDown(() {
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
        });

        await HttpOverrides.runZoned(
          () async {
            const url = 'https://cdn.example.com/test-poster-fade.png';

            await tester.pumpWidget(
              const MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: 120,
                    height: 180,
                    child: FadeInNetworkImage(url: url),
                  ),
                ),
              ),
            );

            expect(find.byType(Image), findsOneWidget);
            expect(find.byType(AnimatedOpacity), findsNothing);
            expect(
              find.descendant(
                of: find.byType(FadeInNetworkImage),
                matching: find.byType(ColoredBox),
              ),
              findsOneWidget,
            );

            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)),
            );
            await tester.pump();
            await tester.pump();
            final loadedImage = tester.widget<Image>(find.byType(Image));
            expect(loadedImage.opacity, isNotNull);
            expect(loadedImage.opacity!.value, lessThan(1.0));
            await tester.pumpAndSettle();
            final settledImage = tester.widget<Image>(find.byType(Image));
            expect(settledImage.opacity, isNull);
            expect(find.byType(AnimatedOpacity), findsNothing);

            // Second mount with a distinct key hits imageCache synchronously
            // (wasSynchronouslyLoaded == true) with zero AnimatedOpacity.
            await tester.pumpWidget(
              const MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: 120,
                    height: 180,
                    child: FadeInNetworkImage(
                      key: ValueKey('cached-hit'),
                      url: url,
                    ),
                  ),
                ),
              ),
            );
            expect(find.byType(Image), findsOneWidget);
            expect(find.byType(AnimatedOpacity), findsNothing);
          },
          createHttpClient: (_) => _FakePngHttpClient(),
        );
      },
    );

    testWidgets(
      'TitleCard uses ClipRRect without ClipPath or BoxShadow, preserves hover & ResizeImage bounds',
      (tester) async {
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetDevicePixelRatio);

        const sample = TitleSummary(
          id: 't-1',
          slug: 'clip-rect-test',
          type: TitleType.movie,
          title: 'Kiểm Tra Hiệu Năng Card',
          posterUrl: 'https://cdn.example.com/poster-card.jpg',
          genres: [],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: Center(
                child: TitleCard(
                  title: sample,
                  width: 148,
                  onTap: () {},
                ),
              ),
            ),
          ),
        );

        expect(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(ClipRRect),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(InkWell),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(GestureDetector),
          ),
          findsOneWidget,
        );

        final image = tester.widget<Image>(find.byType(Image));
        final resized = image.image as ResizeImage;
        expect(resized.height, 480);

        final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(gesture.removePointer);
        await gesture.addPointer(location: Offset.zero);
        await tester.pump();
        await gesture.moveTo(tester.getCenter(find.byType(TitleCard)));
        await tester.pump();
        expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

        final decoratedBoxes = tester.widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(DecoratedBox),
          ),
        );
        for (final box in decoratedBoxes) {
          final dec = box.decoration as BoxDecoration;
          expect(dec.boxShadow, isNull);
        }
      },
    );

    testWidgets(
      'AppBrandLogo applies bounded cacheWidth to Image.asset',
      (tester) async {
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: const Scaffold(
              body: AppBrandLogo(size: 26),
            ),
          ),
        );

        final image = tester.widget<Image>(find.byType(Image));
        final resized = image.image as ResizeImage;
        expect(resized.width, 52);
      },
    );
  });

  group('HomeViewModel, CatalogRepository & Screen Loading Polish', () {
    test(
      'CatalogRepository._persistCachedHome slims cached rails to first 10 while returning all rails live',
      () async {
        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        addTearDown(localDb.close);

        final client = MockClient((request) async {
          if (request.url.path == '/v1/catalog/home') {
            return _jsonResponse({
              'featured': _movieJson(
                id: 'feat-1',
                slug: 'feat-1',
                title: 'Phim Nổi Bật',
              ),
              'rails': [
                for (var i = 1; i <= 15; i++)
                  {
                    'key': 'rail-$i',
                    'title': 'Danh sách $i',
                    'items': [
                      _movieJson(
                        id: 'm-$i',
                        slug: 'movie-$i',
                        title: 'Phim $i',
                      ),
                    ],
                  },
              ],
              'genres': const [],
              'countries': const [],
              'sources': const [],
            });
          }
          return _jsonResponse({'message': 'Not found'}, 404);
        });

        final repo = CatalogRepository(
          apiClient: ApiClient(
            baseUrl: 'http://localhost:4000',
            httpClient: client,
          ),
          localDb: localDb,
        );

        final full = await repo.fetchHome();
        expect(full.rails.length, 15);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final rawCached = await localDb.getSetting('cached_home_catalog_v5');
        expect(rawCached, isNotNull);
        final decoded = jsonDecode(rawCached!) as Map<String, dynamic>;
        final cachedRails = decoded['rails'] as List<dynamic>;
        expect(cachedRails.length, 10);
      },
    );

    test(
      'HomeViewModel isolates headerStateVersion and latestSectionVersion notifications',
      () async {
        final auth = _TestAuthSession();
        var walletCalls = 0;
        final api = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/catalog/home') {
              return _jsonResponse({
                'featured': null,
                'rails': const [],
                'genres': const [],
                'countries': const [],
                'sources': const [
                  {'key': 'phimapi', 'label': 'KKPhim', 'available': true},
                  {'key': 'offline', 'label': 'Ẩn', 'available': false},
                ],
              });
            }
            if (request.url.path == '/v1/catalog/latest') {
              return _jsonResponse({
                'items': [
                  _movieJson(id: 'm-1', slug: 'm-1', title: 'Phim 1'),
                ],
                'total': 1,
                'page': 1,
                'limit': 16,
              });
            }
            if (request.url.path == '/v1/coins/wallet') {
              walletCalls++;
              final bal = walletCalls == 1 ? 120 : 150;
              return _jsonResponse({'balance': bal, 'totalEarned': bal});
            }
            if (request.url.path == '/v1/notifications') {
              return _jsonResponse({
                'items': const [],
                'unreadCount': 4,
              });
            }
            return _jsonResponse({'message': 'Not found'}, 404);
          }),
        );
        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        addTearDown(localDb.close);

        final profileRepo = ProfileRepository(
          localDb: localDb,
          secureStore: _MemoryPinStore(),
        );
        await profileRepo.load();

        final coinRepo = CoinRepository(apiClient: api, authSession: auth);
        final commercialRepo =
            CommercialRepository(apiClient: api, authSession: auth);

        final vm = HomeViewModel(
          catalogRepository: CatalogRepository(apiClient: api),
          authSession: auth,
          profileRepository: profileRepo,
          coinRepository: coinRepo,
          commercialRepository: commercialRepo,
        );
        addTearDown(vm.dispose);

        await vm.load();

        var fullNotifications = 0;
        vm.addListener(() => fullNotifications += 1);

        final startHeaderVersion = vm.headerStateVersion.value;
        final startLatestVersion = vm.latestSectionVersion.value;

        await vm.refreshCoinBalance();
        expect(vm.coinBalance, 150);
        expect(vm.headerStateVersion.value, startHeaderVersion + 1);
        expect(fullNotifications, 0);

        await vm.refreshUnreadNotifications();
        expect(vm.unreadNotificationsCount, 4);
        expect(vm.headerStateVersion.value, startHeaderVersion + 2);
        expect(fullNotifications, 0);

        await profileRepo.updateProfile(
          profileRepo.activeProfile,
          name: 'Hồ sơ 2',
        );
        expect(vm.headerStateVersion.value, startHeaderVersion + 3);
        expect(fullNotifications, 0);

        await vm.selectLatestCategory('theaters');
        expect(vm.latestSectionVersion.value, startLatestVersion + 2);
        expect(fullNotifications, 0);
      },
    );

    testWidgets(
      'HomeScreen shows skeleton inside _LatestHighlightSection when switching category with existing items and resets horizontal scroll',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 960);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        Completer<http.Response>? delayedSwitchCompleter;
        final client = MockClient((request) async {
          if (request.url.path == '/v1/catalog/home') {
            return _jsonResponse({
              'featured': _movieJson(
                id: 'feat-1',
                slug: 'feat-1',
                title: 'Phim Tiêu Điểm',
              ),
              'rails': const [],
              'genres': const [],
              'countries': const [],
              'sources': const [
                {'key': 'phimapi', 'label': 'KKPhim', 'available': true},
              ],
            });
          }
          if (request.url.path == '/v1/catalog/latest') {
            final category = request.url.queryParameters['category'];
            if (category == 'theaters' && delayedSwitchCompleter != null) {
              return delayedSwitchCompleter.future;
            }
            return _jsonResponse({
              'items': [
                for (var i = 1; i <= 12; i++)
                  _movieJson(
                    id: 'm-$i',
                    slug: 'slug-$i',
                    title: 'Phim Mới $i',
                  ),
              ],
              'total': 12,
              'page': 1,
              'limit': 16,
            });
          }
          return _jsonResponse({'message': 'Not found'}, 404);
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: HomeScreen(
              catalogRepository: CatalogRepository(
                apiClient: ApiClient(
                  baseUrl: 'http://localhost:4000',
                  httpClient: client,
                ),
              ),
              authSession: _TestAuthSession(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final outerScrollable = find
            .descendant(
              of: find.byType(RefreshIndicator),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('Phim mới nhất'),
          240,
          scrollable: outerScrollable,
        );
        await tester.pumpAndSettle();

        final latestCard = find.text('Phim Mới 1');
        expect(latestCard, findsOneWidget);
        final horizontalList = find
            .ancestor(
              of: latestCard,
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.drag(horizontalList, const Offset(-320, 0));
        await tester.pumpAndSettle();
        final scrolledCard = find.text('Phim Mới 4');
        expect(scrolledCard, findsOneWidget);
        final scrolledList = find
            .ancestor(
              of: scrolledCard,
              matching: find.byType(Scrollable),
            )
            .first;
        expect(
          tester.state<ScrollableState>(scrolledList).position.pixels,
          greaterThan(0),
        );

        delayedSwitchCompleter = Completer<http.Response>();
        await tester.tap(find.widgetWithText(ChoiceChip, 'Chiếu rạp'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));

        expect(find.byType(TitleCardSkeleton), findsWidgets);

        delayedSwitchCompleter.complete(
          _jsonResponse({
            'items': [
              _movieJson(
                id: 'th-1',
                slug: 'th-1',
                title: 'Phim Chiếu Rạp Mới',
              ),
            ],
            'total': 1,
            'page': 1,
            'limit': 16,
          }),
        );
        await tester.pumpAndSettle();

        expect(find.text('Phim Chiếu Rạp Mới'), findsOneWidget);
        final newHorizontalList = find
            .ancestor(
              of: find.text('Phim Chiếu Rạp Mới'),
              matching: find.byType(Scrollable),
            )
            .first;
        expect(
          tester.state<ScrollableState>(newHorizontalList).position.pixels,
          0.0,
        );
      },
    );

    testWidgets(
      'TitleDetailScreen exposes back button during loading skeleton and animates to loaded detail',
      (tester) async {
        final completer = Completer<http.Response>();
        final auth = _TestAuthSession();
        final api = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/catalog/titles/demo-slug') {
              return completer.future;
            }
            return _jsonResponse({'items': const [], 'total': 0});
          }),
        );
        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        addTearDown(localDb.close);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: TitleDetailScreen(
              slug: 'demo-slug',
              catalogRepository: CatalogRepository(apiClient: api),
              offlineRepository: OfflineRepository(
                apiClient: api,
                authSession: auth,
                localDb: localDb,
                desktopVault: DesktopOfflineVault(),
                androidBridge: AndroidMedia3OfflineBridge(),
              ),
              reviewRepository: ReviewRepository(
                apiClient: api,
                authSession: auth,
              ),
              authSession: auth,
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(SkeletonPulseScope), findsOneWidget);
        expect(find.byIcon(Icons.arrow_back), findsOneWidget);

        completer.complete(
          _jsonResponse({
            'id': 'title-demo',
            'slug': 'demo-slug',
            'type': 'movie',
            'title': 'Phim Demo Chi Tiết',
            'genres': const [],
            'seasons': const [],
            'episodes': const [],
          }),
        );
        for (var i = 0;
            i < 60 && find.text('Phim Demo Chi Tiết').evaluate().isEmpty;
            i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(find.text('Phim Demo Chi Tiết'), findsOneWidget);
      },
    );

    testWidgets(
      'ScheduleScreen uses SkeletonPulseScope with full-width TitleCardSkeleton while loading',
      (tester) async {
        final completer = Completer<http.Response>();
        final client = MockClient((request) async {
          if (request.url.path == '/v1/catalog/schedule') {
            return completer.future;
          }
          return _jsonResponse({'message': 'Not found'}, 404);
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: ScheduleScreen(
              catalogRepository: CatalogRepository(
                apiClient: ApiClient(
                  baseUrl: 'http://localhost:4000',
                  httpClient: client,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(SkeletonPulseScope), findsOneWidget);
        final skeletons = tester
            .widgetList<TitleCardSkeleton>(find.byType(TitleCardSkeleton))
            .toList();
        expect(skeletons, isNotEmpty);
        expect(skeletons.first.width, double.infinity);

        completer.complete(
          _jsonResponse({
            'generatedAt': '2026-12-16T00:00:00.000Z',
            'days': const [],
            'upcomingTotal': 0,
            'availableYears': const [],
            'availableMonths': const [],
            'upcomingGroups': const [],
          }),
        );
        await tester.pumpAndSettle();

        expect(find.text('Chưa có lịch phát sóng tuần này.'), findsOneWidget);
      },
    );

    testWidgets(
      'HomeScreen scrolls smoothly back to top on homeRetapSignal when scrolled and calls ?refresh=1 when already at top',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 960);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final homeRequests = <Uri>[];
        final client = MockClient((request) async {
          if (request.url.path == '/v1/catalog/home') {
            homeRequests.add(request.url);
            return _jsonResponse({
              'featured': _movieJson(
                id: 'feat-1',
                slug: 'feat-1',
                title: 'Phim Tiêu Điểm',
              ),
              'rails': [
                for (var r = 1; r <= 4; r++)
                  {
                    'key': 'rail-$r',
                    'title': 'Danh mục $r',
                    'items': [
                      for (var i = 1; i <= 4; i++)
                        _movieJson(
                          id: 'r$r-$i',
                          slug: 'r$r-$i',
                          title: 'Phim $r-$i',
                        ),
                    ],
                  },
              ],
              'genres': const [],
              'countries': const [],
              'sources': const [],
            });
          }
          if (request.url.path == '/v1/catalog/latest') {
            return _jsonResponse({
              'items': [
                _movieJson(id: 'm-1', slug: 'm-1', title: 'Phim Mới 1'),
              ],
              'total': 1,
              'page': 1,
              'limit': 16,
            });
          }
          return _jsonResponse({'message': 'Not found'}, 404);
        });

        final retapSignal = ValueNotifier<int>(0);
        addTearDown(retapSignal.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: HomeScreen(
              catalogRepository: CatalogRepository(
                apiClient: ApiClient(
                  baseUrl: 'http://localhost:4000',
                  httpClient: client,
                ),
              ),
              authSession: _TestAuthSession(),
              homeRetapSignal: retapSignal,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(homeRequests, hasLength(1));
        expect(homeRequests.first.queryParameters['refresh'], isNull);

        final outerScrollable = find
            .descendant(
              of: find.byType(RefreshIndicator),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.drag(outerScrollable, const Offset(0, -500));
        await tester.pumpAndSettle();

        expect(
          tester.state<ScrollableState>(outerScrollable).position.pixels,
          greaterThan(8),
        );

        retapSignal.value++;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();

        expect(
          tester.state<ScrollableState>(outerScrollable).position.pixels,
          0.0,
        );
        expect(homeRequests, hasLength(1));

        retapSignal.value++;
        await tester.pumpAndSettle();

        expect(homeRequests, hasLength(2));
        expect(homeRequests.last.queryParameters['refresh'], '1');

        await tester.drag(outerScrollable, const Offset(0, -450));
        await tester.pumpAndSettle();
        expect(
          tester.state<ScrollableState>(outerScrollable).position.pixels,
          greaterThan(8),
        );

        await tester.tap(find.text('Khám phá'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();

        expect(
          tester.state<ScrollableState>(outerScrollable).position.pixels,
          0.0,
        );
        expect(homeRequests, hasLength(2));

        await tester.tap(find.text('Khám phá'));
        await tester.pumpAndSettle();

        expect(homeRequests, hasLength(3));
        expect(homeRequests.last.queryParameters['refresh'], '1');
      },
    );

    testWidgets(
      'HomeScreen Làm mới button calls ?refresh=1, shows LinearProgressIndicator, disables duplicate taps, and recovers cleanly',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 960);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final homeRequests = <Uri>[];
        Completer<http.Response>? refreshCompleter;

        final client = MockClient((request) async {
          if (request.url.path == '/v1/catalog/home') {
            homeRequests.add(request.url);
            if (refreshCompleter != null) {
              return refreshCompleter.future;
            }
            return _jsonResponse({
              'featured': _movieJson(
                id: 'feat-1',
                slug: 'feat-1',
                title: 'Phim Ban Đầu',
              ),
              'rails': const [],
              'genres': const [],
              'countries': const [],
              'sources': const [],
            });
          }
          if (request.url.path == '/v1/catalog/latest') {
            return _jsonResponse({
              'items': [
                _movieJson(id: 'm-1', slug: 'm-1', title: 'Phim Mới 1'),
              ],
              'total': 1,
              'page': 1,
              'limit': 16,
            });
          }
          return _jsonResponse({'message': 'Not found'}, 404);
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: HomeScreen(
              catalogRepository: CatalogRepository(
                apiClient: ApiClient(
                  baseUrl: 'http://localhost:4000',
                  httpClient: client,
                ),
              ),
              authSession: _TestAuthSession(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.byTooltip('Làm mới'), findsOneWidget);
        expect(find.text('Phim Ban Đầu'), findsOneWidget);

        refreshCompleter = Completer<http.Response>();
        await tester.tap(find.byTooltip('Làm mới'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(homeRequests, hasLength(2));
        expect(
          homeRequests.last.toString(),
          endsWith('/v1/catalog/home?refresh=1'),
        );
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(find.byKey(const ValueKey('home-loading')), findsNothing);
        expect(find.byKey(const ValueKey('home-content')), findsOneWidget);

        final refreshingBtn = tester.widget<IconButton>(
          find.ancestor(
            of: find.byIcon(Icons.refresh),
            matching: find.byType(IconButton),
          ),
        );
        expect(refreshingBtn.onPressed, isNull);
        expect(refreshingBtn.tooltip, 'Đang làm mới...');

        await tester.tap(find.byTooltip('Đang làm mới...'));
        await tester.pump();
        expect(homeRequests, hasLength(2));

        refreshCompleter.complete(
          _jsonResponse({
            'featured': _movieJson(
              id: 'feat-2',
              slug: 'feat-2',
              title: 'Phim Sau Làm Mới',
            ),
            'rails': const [],
            'genres': const [],
            'countries': const [],
            'sources': const [],
          }),
        );
        await tester.pumpAndSettle();

        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.byTooltip('Làm mới'), findsOneWidget);
        expect(find.text('Phim Sau Làm Mới'), findsOneWidget);

        refreshCompleter = Completer<http.Response>();
        await tester.tap(find.byTooltip('Làm mới'));
        await tester.pump();
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(homeRequests, hasLength(3));

        refreshCompleter.complete(_jsonResponse({'message': 'Error'}, 500));
        await tester.pumpAndSettle();

        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.byTooltip('Làm mới'), findsOneWidget);
        expect(find.byKey(const ValueKey('home-content')), findsOneWidget);
        expect(find.text('Phim Sau Làm Mới'), findsOneWidget);
      },
    );
  });

  group('Unified AppMotion system', () {
    testWidgets('AppMotion.duration honors disableAnimations', (tester) async {
      Duration? resolvedNormal;
      Duration? resolvedReduced;

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: false),
          child: Builder(
            builder: (context) {
              resolvedNormal = AppMotion.duration(context, AppMotion.medium);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(resolvedNormal, AppMotion.medium);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Builder(
            builder: (context) {
              resolvedReduced = AppMotion.duration(context, AppMotion.medium);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(resolvedReduced, Duration.zero);
    });

    testWidgets(
      'showAppDialog animates with ScaleTransition + FadeTransition and bypasses when disabled',
      (tester) async {
        Future<void> openAndVerify({required bool disableAnimations}) async {
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: MaterialApp(
                theme: AppTheme.dark(),
                home: Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () {
                        showAppDialog<void>(
                          context: context,
                          builder: (dialogCtx) => AlertDialog(
                            title: const Text('Motion Dialog Title'),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.of(dialogCtx).pop(),
                                child: const Text('Đóng'),
                              ),
                            ],
                          ),
                        );
                      },
                      child: const Text('Open Dialog'),
                    ),
                  ),
                ),
              ),
            ),
          );

          await tester.tap(find.text('Open Dialog'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 90));
          expect(find.text('Motion Dialog Title'), findsOneWidget);

          final scaleFinder = find.ancestor(
            of: find.text('Motion Dialog Title'),
            matching: find.byType(ScaleTransition),
          );
          final fadeFinder = find.ancestor(
            of: find.text('Motion Dialog Title'),
            matching: find.byType(FadeTransition),
          );
          if (disableAnimations) {
            expect(scaleFinder, findsNothing);
          } else {
            expect(scaleFinder, findsWidgets);
            expect(fadeFinder, findsWidgets);
          }

          await tester.tap(find.text('Đóng'));
          await tester.pumpAndSettle();
          expect(find.text('Motion Dialog Title'), findsNothing);
        }

        await openAndVerify(disableAnimations: false);
        await openAndVerify(disableAnimations: true);
      },
    );

    testWidgets(
      'AppStateSwitcher transitions cleanly and bypasses motion when disabled',
      (tester) async {
        Future<void> check({required bool disableAnimations}) async {
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: const MaterialApp(
                home: Scaffold(
                  body: AppStateSwitcher(
                    child: Text('State A', key: ValueKey('a')),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: const MaterialApp(
                home: Scaffold(
                  body: AppStateSwitcher(
                    child: Text('State B', key: ValueKey('b')),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));

          final translationFinder = find.descendant(
            of: find.byType(AppStateSwitcher),
            matching: find.byType(FractionalTranslation),
          );
          if (disableAnimations) {
            expect(translationFinder, findsNothing);
          } else {
            final translations = tester
                .widgetList<FractionalTranslation>(translationFinder)
                .toList();
            expect(translations, isNotEmpty);
            expect(translations.any((t) => t.translation.dy > 0), isTrue);
          }
          await tester.pumpAndSettle();
          expect(find.text('State B'), findsOneWidget);
        }

        await check(disableAnimations: false);
        await check(disableAnimations: true);
      },
    );

    testWidgets(
      'FocusSafeBranchContainer animates 5-tab switches, preserves state, excludes inactive focus, and drops opacity layer after settle',
      (tester) async {
        Future<void> runShellSwitchTest({required bool disableAnimations}) async {
          final counters = <int, int>{};
          final router = GoRouter(
            initialLocation: '/',
            routes: [
              StatefulShellRoute(
                navigatorContainerBuilder: (context, navigationShell, children) {
                  return FocusSafeBranchContainer(
                    currentIndex: navigationShell.currentIndex,
                    children: children,
                  );
                },
                builder: (context, state, navigationShell) => AppShell(
                  navigationShell: navigationShell,
                ),
                branches: [
                  for (final entry in const <(int, String, String)>[
                    (0, '/', 'Tab Home Body'),
                    (1, '/shorts', 'Tab Shorts Body'),
                    (2, '/search', 'Tab Search Body'),
                    (3, '/library', 'Tab Library Body'),
                    (4, '/account', 'Tab Account Body'),
                  ])
                    StatefulShellBranch(
                      routes: [
                        GoRoute(
                          path: entry.$2,
                          builder: (_, _) {
                            final id = counters.putIfAbsent(
                              entry.$1,
                              () => entry.$1 + 10,
                            );
                            return Center(child: Text('${entry.$3} #$id'));
                          },
                        ),
                      ],
                    ),
                ],
              ),
            ],
          );
          addTearDown(router.dispose);

          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: MaterialApp.router(
                theme: AppTheme.dark(),
                routerConfig: router,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('Tab Home Body #10'), findsOneWidget);
          await tester.tap(find.text('Shorts'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));

          if (!disableAnimations) {
            final fades = tester
                .widgetList<FadeTransition>(
                  find.descendant(
                    of: find.byType(FocusSafeBranchContainer),
                    matching: find.byType(FadeTransition),
                  ),
                )
                .toList();
            expect(fades.any((f) => f.opacity.value < 1.0), isTrue);
          } else {
            final fades = tester
                .widgetList<FadeTransition>(
                  find.descendant(
                    of: find.byType(FocusSafeBranchContainer),
                    matching: find.byType(FadeTransition),
                  ),
                )
                .toList();
            expect(fades.every((f) => f.opacity.value == 1.0), isTrue);
          }

          await tester.pumpAndSettle();
          final settledFades = tester
              .widgetList<FadeTransition>(
                find.descendant(
                  of: find.byType(FocusSafeBranchContainer),
                  matching: find.byType(FadeTransition),
                ),
              )
              .toList();
          expect(settledFades.every((f) => f.opacity.value == 1.0), isTrue);
          expect(
            find.descendant(
              of: find.byType(FocusSafeBranchContainer),
              matching: find.byType(Opacity),
            ),
            findsNothing,
          );
          final excludeFocusWidgets = tester
              .widgetList<ExcludeFocus>(
                find.descendant(
                  of: find.byType(FocusSafeBranchContainer),
                  matching: find.byType(ExcludeFocus),
                ),
              )
              .toList();
          expect(excludeFocusWidgets.where((w) => !w.excluding), hasLength(1));

          await tester.tap(find.text('Tìm kiếm'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Thư viện'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Tài khoản'));
          await tester.pumpAndSettle();
          expect(find.text('Tab Account Body #14'), findsOneWidget);

          await tester.tap(find.text('Khám phá'));
          await tester.pumpAndSettle();
          expect(find.text('Tab Home Body #10'), findsOneWidget);
        }

        await runShellSwitchTest(disableAnimations: false);
        await runShellSwitchTest(disableAnimations: true);
      },
    );

    testWidgets(
      'TitleCard animates hover with AnimatedContainer/AnimatedScale and keeps zero BoxShadow, while TvFocusable scales on press',
      (tester) async {
        var tapped = 0;
        const sample = TitleSummary(
          id: 't-hover',
          slug: 'hover-motion',
          type: TitleType.movie,
          title: 'Phim Hover Mượt',
          posterUrl: 'https://cdn.example.com/poster-hover.jpg',
          genres: [],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: Center(
                child: TitleCard(
                  title: sample,
                  width: 148,
                  onTap: () => tapped++,
                ),
              ),
            ),
          ),
        );

        final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(gesture.removePointer);
        await gesture.addPointer(location: Offset.zero);
        await tester.pump();
        await gesture.moveTo(tester.getCenter(find.byType(TitleCard)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        expect(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(AnimatedContainer),
          ),
          findsWidgets,
        );
        expect(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(AnimatedScale),
          ),
          findsWidgets,
        );
        final decoratedBoxes = tester.widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(DecoratedBox),
          ),
        );
        for (final box in decoratedBoxes) {
          final dec = box.decoration as BoxDecoration;
          expect(dec.boxShadow, isNull);
        }

        final tapGesture = await tester.startGesture(
          tester.getCenter(find.byType(TitleCard)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.descendant(
            of: find.byType(TvFocusable),
            matching: find.byType(AnimatedScale),
          ),
          findsWidgets,
        );
        await tapGesture.up();
        await tester.pumpAndSettle();
        expect(tapped, 1);
      },
    );

    testWidgets(
      'ShortsActionRail animates like and bookmark toggles cleanly',
      (tester) async {
        const baseItem = ShortVideoItem(
          shortId: 'short-1',
          titleId: 'title-1',
          titleSlug: 'short-slug',
          episodeId: 'ep-1',
          episodeNumber: 1,
          episodeTotal: 3,
          episodeLabel: 'Tập 1',
          tab: 'drama',
          title: 'Short Demo',
          aspectRatio: 9 / 16,
          isVertical: true,
          durationSeconds: 90,
          likeCount: 10,
          likedByMe: false,
        );

        Widget buildRail(ShortVideoItem item, {required bool saved}) {
          return MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: ShortsActionRail(
                item: item,
                isSaved: saved,
                isMuted: false,
                isAiEnabled: false,
                isAiLoading: false,
                onToggleLike: () {},
                onOpenComments: () {},
                onToggleBookmark: () {},
                onOpenEpisodes: () {},
                onToggleAi: () {},
                onToggleMute: () {},
              ),
            ),
          );
        }

        await tester.pumpWidget(buildRail(baseItem, saved: false));
        expect(find.byType(AnimatedContainer), findsWidgets);
        expect(find.byType(AnimatedSwitcher), findsWidgets);
        expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
        expect(find.byIcon(Icons.bookmark_border_rounded), findsOneWidget);

        await tester.pumpWidget(
          buildRail(
            const ShortVideoItem(
              shortId: 'short-1',
              titleId: 'title-1',
              titleSlug: 'short-slug',
              episodeId: 'ep-1',
              episodeNumber: 1,
              episodeTotal: 3,
              episodeLabel: 'Tập 1',
              tab: 'drama',
              title: 'Short Demo',
              aspectRatio: 9 / 16,
              isVertical: true,
              durationSeconds: 90,
              likeCount: 11,
              likedByMe: true,
            ),
            saved: true,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
        expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget);
        await tester.pumpAndSettle();
      },
    );

    test('formatUserError translates technical errors into friendly Vietnamese',
        () {
      expect(
        formatUserError(
          const ApiException(
            statusCode: 429,
            message: 'Concurrent stream limit (1) reached',
            details: {'code': 'CONCURRENT_STREAM_LIMIT'},
          ),
        ),
        contains('thiết bị'),
      );
      expect(
        formatUserError(
          const ApiException(statusCode: 401, message: 'Unauthorized'),
        ),
        contains('đăng nhập'),
      );
      expect(
        formatUserError(
          const ApiException(statusCode: 408, message: 'Timeout'),
        ),
        contains('thời gian'),
      );
      expect(
        formatUserError(const SocketException('Connection refused')),
        isNot(contains('SocketException')),
      );
      expect(
        formatUserError(Exception('libmpv demux error failed to open')),
        isNot(contains('libmpv')),
      );
    });

    test('AppSettings round-trips extended playback preferences cleanly', () {
      const settings = AppSettings(
        preferredServerLanguage: 'thuyet-minh',
        defaultQuality: '1080p',
        autoPlayNext: false,
        playbackSpeed: 1.5,
        volume: 0.72,
        isMuted: true,
        fitMode: 'cover',
        preferredAudioLanguage: 'vi',
        subtitlesEnabled: false,
        preferredSubtitleLanguage: 'en',
        subtitleDelayMs: -450,
        aiDubVoice: 'tram_am',
      );
      final json = settings.toJson();
      final decoded = AppSettings.fromJson(json);
      expect(decoded.playbackSpeed, 1.5);
      expect(decoded.volume, 0.72);
      expect(decoded.isMuted, isTrue);
      expect(decoded.fitMode, 'cover');
      expect(decoded.preferredAudioLanguage, 'vi');
      expect(decoded.subtitlesEnabled, isFalse);
      expect(decoded.preferredSubtitleLanguage, 'en');
      expect(decoded.subtitleDelayMs, -450);
      expect(decoded.aiDubVoice, 'tram_am');

      final legacy = AppSettings.fromJson(const {
        'preferredServerLanguage': 'vietsub',
        'defaultQuality': 'auto',
      });
      expect(legacy.playbackSpeed, 1.0);
      expect(legacy.volume, 1.0);
      expect(legacy.isMuted, isFalse);
      expect(legacy.fitMode, 'contain');
      expect(legacy.subtitlesEnabled, isTrue);
      expect(legacy.subtitleDelayMs, 0);
    });

    testWidgets(
      'TitleCard keeps FadeInNetworkImage Element mounted across first hover',
      (tester) async {
        const sample = TitleSummary(
          id: 't-remount',
          slug: 'remount-check',
          type: TitleType.movie,
          title: 'Kiểm Tra Remount',
          posterUrl: 'https://cdn.example.com/poster-remount.jpg',
          genres: [],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: Center(
                child: TitleCard(
                  title: sample,
                  width: 148,
                  onTap: () {},
                ),
              ),
            ),
          ),
        );

        final elementBefore =
            tester.element(find.byType(FadeInNetworkImage));
        final gesture =
            await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(gesture.removePointer);
        await gesture.addPointer(location: Offset.zero);
        await tester.pump();
        await gesture.moveTo(tester.getCenter(find.byType(TitleCard)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        final elementAfter = tester.element(find.byType(FadeInNetworkImage));
        expect(identical(elementAfter, elementBefore), isTrue);
      },
    );
  });
}

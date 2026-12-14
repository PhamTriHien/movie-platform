import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/auth_repository.dart';
import 'package:movie_client_app/data/repositories/billing_repository.dart';
import 'package:movie_client_app/data/repositories/settings_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/auth_service.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/oauth_loopback_listener.dart';
import 'package:movie_client_app/data/services/oauth_relay_client.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/ui/app_router.dart';
import 'package:movie_client_app/ui/features/account/account_view_model.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _PassthroughHttpOverrides extends HttpOverrides {}

class _InMemorySecureStore implements SecureKeyValueStore {
  final Map<String, String> _data = {};

  @override
  Future<void> delete({required String key}) async {
    _data.remove(key);
  }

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

void main() {
  sqfliteFfiInit();

  group('AuthRepository', () {
    test('normalizes, validates, and persists custom API base URL', () async {
      final store = _InMemorySecureStore();
      final repo1 = AuthRepository(
        authService: AuthService(secureStorage: store),
        secureStore: store,
        defaultApiBaseUrl: 'http://localhost:4000/',
      );
      await repo1.initialize();
      expect(repo1.apiBaseUrl, equals('http://localhost:4000'));

      await expectLater(
        repo1.updateApiBaseUrl('ftp://invalid.local'),
        throwsA(isA<FormatException>()),
      );

      await repo1.updateApiBaseUrl('https://api.example.com/');
      expect(repo1.apiBaseUrl, equals('https://api.example.com'));

      final repo2 = AuthRepository(
        authService: AuthService(secureStorage: store),
        secureStore: store,
        defaultApiBaseUrl: 'http://localhost:4000',
      );
      await repo2.initialize();
      expect(repo2.apiBaseUrl, equals('https://api.example.com'));

      await repo2.updateApiBaseUrl('');
      expect(repo2.apiBaseUrl, equals('http://localhost:4000'));
    });

    test('builds OAuth PKCE authorize URI and exchanges callback code', () async {
      final store = _InMemorySecureStore();
      String? capturedVerifier;
      String? capturedAuthCode;

      final mockHttp = MockClient((request) async {
        if (request.url.path == '/auth/v1/token' &&
            request.url.queryParameters['grant_type'] == 'pkce') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          capturedAuthCode = body['auth_code'] as String?;
          capturedVerifier = body['code_verifier'] as String?;
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'access_token': 'oauth-access-token',
              'refresh_token': 'oauth-refresh-token',
              'expires_in': 3600,
              'user': {
                'id': 'user-oauth-1',
                'email': 'oauth@example.com',
              },
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Not found', 404);
      });

      final repo = AuthRepository(
        authService: AuthService(secureStorage: store, httpClient: mockHttp),
        secureStore: store,
      );

      final authorizeUri = await repo.startOAuthSignIn('google');
      expect(authorizeUri.path, '/auth/v1/authorize');
      expect(authorizeUri.queryParameters['provider'], 'google');
      expect(
        authorizeUri.queryParameters['redirect_to'],
        'movieplatform://auth/callback',
      );
      expect(authorizeUri.queryParameters['code_challenge_method'], 's256');
      expect(authorizeUri.queryParameters['code_challenge'], isNotEmpty);
      expect(authorizeUri.queryParameters['prompt'], 'select_account');

      final savedVerifier = await store.read(key: 'auth_pkce_verifier');
      expect(savedVerifier, isNotNull);

      final session = await repo.completeOAuthCallback(
        Uri.parse('movieplatform://auth/callback?code=auth-code-123'),
      );
      expect(capturedAuthCode, 'auth-code-123');
      expect(capturedVerifier, savedVerifier);
      expect(session.accessToken, 'oauth-access-token');
      expect(session.userId, 'user-oauth-1');
      expect(repo.isSignedIn, isTrue);
      expect(await store.read(key: 'auth_pkce_verifier'), isNull);
    });

    test('normalizes deep links including auth callback and admin', () {
      expect(
        normalizeDeepLinkUri(Uri.parse('movieplatform://title/mai')),
        '/title/mai',
      );
      expect(
        normalizeDeepLinkUri(
          Uri.parse('movieplatform://watch/mai?episodeId=ep-1'),
        ),
        '/watch/mai?episodeId=ep-1',
      );
      expect(
        normalizeDeepLinkUri(
          Uri.parse('movieplatform://auth/callback?code=abc'),
        ),
        '/account',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('movieplatform://admin')),
        '/admin',
      );
    });

    test('localizes Supabase auth errors cleanly in Vietnamese', () async {
      final store = _InMemorySecureStore();
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/auth/v1/token') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['email'] == 'unconfirmed@example.com') {
            return http.Response(
              jsonEncode({'msg': 'Email not confirmed'}),
              400,
            );
          }
          return http.Response(
            jsonEncode({'msg': 'Invalid login credentials'}),
            400,
          );
        }
        if (request.url.path == '/auth/v1/resend') {
          return http.Response(jsonEncode({}), 200);
        }
        if (request.url.path == '/auth/v1/settings') {
          return http.Response(
            jsonEncode({
              'external': {'google': true, 'github': false},
            }),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final repo = AuthRepository(
        authService: AuthService(secureStorage: store, httpClient: mockHttp),
        secureStore: store,
      );

      await expectLater(
        repo.signInWithPassword(
          email: 'unconfirmed@example.com',
          password: 'password123',
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.code, 'code', 'EMAIL_NOT_CONFIRMED')
              .having((e) => e.message, 'message', contains('Email chưa được xác nhận')),
        ),
      );

      await expectLater(
        repo.signInWithPassword(
          email: 'wrong@example.com',
          password: 'wrong',
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.code, 'code', 'INVALID_CREDENTIALS')
              .having((e) => e.message, 'message', 'Email hoặc mật khẩu không chính xác.'),
        ),
      );

      await repo.resendConfirmationEmail('unconfirmed@example.com');
      final providers = await repo.fetchEnabledOAuthProviders(forceRefresh: true);
      expect(providers, {'google'});
    });

    test('clears expired invalid session on initialize and getValidAccessToken and tracks recovery',
        () async {
      final store = _InMemorySecureStore();
      await store.write(key: 'auth_access_token', value: 'expired-jwt');
      await store.write(key: 'auth_refresh_token', value: 'bad-refresh');
      await store.write(
        key: 'auth_expires_at',
        value: DateTime.utc(2020, 1, 1).toIso8601String(),
      );
      await store.write(key: 'auth_user_id', value: 'u-1');

      final mockHttp = MockClient((request) async {
        if (request.url.path == '/auth/v1/token' &&
            request.url.queryParameters['grant_type'] == 'refresh_token') {
          return http.Response(
            jsonEncode({'msg': 'Invalid Refresh Token'}),
            400,
          );
        }
        if (request.url.path == '/auth/v1/user') {
          return http.Response(
            jsonEncode({'id': 'u-rec', 'email': 'rec@example.com'}),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final repo = AuthRepository(
        authService: AuthService(secureStorage: store, httpClient: mockHttp),
        secureStore: store,
      );
      await repo.initialize();
      expect(repo.isSignedIn, isFalse);
      expect(await repo.getValidAccessToken(), isNull);

      await repo.completeOAuthCallback(
        Uri.parse(
          'http://localhost:8080/auth/callback#access_token=rec-jwt&expires_in=3600&refresh_token=rec-ref&type=recovery',
        ),
      );
      expect(repo.isSignedIn, isTrue);
      expect(repo.pendingPasswordRecovery, isTrue);
      repo.clearPendingPasswordRecovery();
      expect(repo.pendingPasswordRecovery, isFalse);
    });

    test('buildTitleRoute, buildWatchRoute, and normalizeDeepLinkUri handle colons and trailing slashes', () {
      expect(
        buildTitleRoute('ai:cn~wujin~177785'),
        '/title/ai%3Acn~wujin~177785',
      );
      expect(
        buildWatchRoute('ai:cn~wujin~177785', episodeId: 'ep-1'),
        '/watch/ai%3Acn~wujin~177785?episodeId=ep-1',
      );
      expect(normalizeDeepLinkUri(Uri.parse('/plans/')), '/plans');
      expect(
        normalizeDeepLinkUri(Uri.parse('/goi-cuoc/?status=success')),
        '/plans?status=success',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('/schedule/?tab=upcoming')),
        '/schedule?tab=upcoming',
      );
    });

    testWidgets(
      'GoRouter reflects pushed secondary routes into browser URL for safe Web reload',
      (tester) async {
        final prevFlag = GoRouter.optionURLReflectsImperativeAPIs;
        GoRouter.optionURLReflectsImperativeAPIs = true;
        addTearDown(() {
          GoRouter.optionURLReflectsImperativeAPIs = prevFlag;
        });

        late BuildContext capturedContext;
        final router = GoRouter(
          initialLocation: '/',
          redirect: (context, state) => normalizeDeepLinkUri(state.uri),
          routes: [
            ShellRoute(
              builder: (context, state, child) => Scaffold(body: child),
              routes: [
                GoRoute(
                  path: '/',
                  builder: (context, state) {
                    capturedContext = context;
                    return const Text('home');
                  },
                ),
                GoRoute(
                  path: '/schedule',
                  builder: (context, state) => const Text('schedule'),
                ),
                GoRoute(
                  path: '/rewards',
                  builder: (context, state) => const Text('rewards'),
                ),
                GoRoute(
                  path: '/notifications',
                  builder: (context, state) => const Text('notifications'),
                ),
              ],
            ),
            GoRoute(
              path: '/title/:slug',
              builder: (context, state) =>
                  Text('title:${state.pathParameters['slug']}'),
            ),
            GoRoute(
              path: '/watch/:slug',
              builder: (context, state) => Text(
                'watch:${state.pathParameters['slug']}:${state.uri.queryParameters['episodeId']}',
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        await tester.pumpAndSettle();

        Uri currentRestoredUri() => router.routeInformationParser
            .restoreRouteInformation(router.routerDelegate.currentConfiguration)!
            .uri;

        expect(currentRestoredUri().toString(), '/');

        for (final target in [
          '/schedule',
          '/rewards',
          '/notifications',
          buildTitleRoute('ai:cn~wujin~177785'),
          buildWatchRoute('ai:cn~wujin~177785', episodeId: 'ep-1'),
        ]) {
          capturedContext.push(target);
          await tester.pumpAndSettle();
          expect(currentRestoredUri().toString(), target);
          router.pop();
          await tester.pumpAndSettle();
          expect(currentRestoredUri().toString(), '/');
        }
      },
    );

    test('startOAuthSignIn preserves custom redirectTo in authorize URI',
        () async {
      final store = _InMemorySecureStore();
      final repo = AuthRepository(
        authService: AuthService(secureStorage: store),
        secureStore: store,
      );

      final uri = await repo.startOAuthSignIn(
        'google',
        redirectTo: 'http://127.0.0.1:4000/v1/auth/oauth/callback/test',
      );
      expect(uri.path, '/auth/v1/authorize');
      expect(
        uri.queryParameters['redirect_to'],
        'http://127.0.0.1:4000/v1/auth/oauth/callback/test',
      );
      expect(uri.queryParameters['code_challenge_method'], 's256');
    });

    test(
        'completeOAuthCallback clears PKCE verifier and localizes 404 flow_state_not_found',
        () async {
      final store = _InMemorySecureStore();
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/auth/v1/token' &&
            request.url.queryParameters['grant_type'] == 'pkce') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'code': 404,
              'error_code': 'flow_state_not_found',
              'msg': 'Flow state not found',
            })),
            404,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Not found', 404);
      });

      final repo = AuthRepository(
        authService: AuthService(secureStorage: store, httpClient: mockHttp),
        secureStore: store,
      );

      await repo.startOAuthSignIn('google');
      expect(await store.read(key: 'auth_pkce_verifier'), isNotNull);

      await expectLater(
        repo.completeOAuthCallback(
          Uri.parse('http://127.0.0.1:51234/auth/callback?code=stale-code'),
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 404)
              .having((e) => e.code, 'code', 'OAUTH_STATE_EXPIRED')
              .having(
                (e) => e.message,
                'message',
                'Phiên đăng nhập đã hết hạn hoặc đã được sử dụng. Vui lòng thử đăng nhập lại.',
              ),
        ),
      );
      expect(await store.read(key: 'auth_pkce_verifier'), isNull);
    });

    test(
        'OAuthLoopbackListener binds ephemeral port, serves 200 HTML, and returns callback URI',
        () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final listener = await OAuthLoopbackListener.start();
        addTearDown(listener.cancel);

        expect(listener.callbackUri.host, '127.0.0.1');
        expect(listener.callbackUri.port, greaterThan(0));
        expect(listener.callbackUri.path, '/auth/callback');

        final callbackFuture = listener.waitForCallback(
          timeout: const Duration(seconds: 5),
        );

        final client = http.Client();
        addTearDown(client.close);

        final faviconResp = await client.get(
          listener.callbackUri.replace(path: '/favicon.ico'),
        );
        expect(faviconResp.statusCode, 404);

        final callbackResp = await client.get(
          listener.callbackUri.replace(queryParameters: const {'code': 'abc'}),
        );
        expect(callbackResp.statusCode, 200);
        expect(callbackResp.headers['content-type'], contains('text/html'));
        final body = utf8.decode(callbackResp.bodyBytes);
        expect(body, contains('#0B0F17'));
        expect(body, contains('Đăng nhập thành công'));

        final received = await callbackFuture;
        expect(received, isNotNull);
        expect(received!.path, '/auth/callback');
        expect(received.queryParameters['code'], 'abc');
      }, _PassthroughHttpOverrides());
    });

    test(
        'OAuthRelayClient creates session, triggers openSystemBrowser, and polls pending to ready',
        () async {
      var pollCount = 0;
      String? openedAuthorizeUrl;
      final mockHttp = MockClient((request) async {
        if (request.method == 'POST' &&
            request.url.path == '/v1/auth/oauth/sessions') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'sessionId': 'sess-1',
              'pollToken': 'tok-1',
              'callbackUrl':
                  'http://127.0.0.1:4000/v1/auth/oauth/callback/sess-1',
              'canOpenSystemBrowser': true,
            })),
            201,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.method == 'POST' &&
            request.url.path == '/v1/auth/oauth/sessions/sess-1/open-browser') {
          expect(request.headers['X-OAuth-Relay-Token'], 'tok-1');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          openedAuthorizeUrl = body['authorizeUrl'] as String?;
          return http.Response(jsonEncode({'opened': true}), 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/v1/auth/oauth/sessions/sess-1' &&
            request.url.queryParameters['wait'] == '1') {
          expect(request.headers['X-OAuth-Relay-Token'], 'tok-1');
          pollCount++;
          if (pollCount == 1) {
            return http.Response(jsonEncode({'status': 'pending'}), 200);
          }
          return http.Response(
            jsonEncode({'status': 'ready', 'code': 'relay-code-123'}),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final client = OAuthRelayClient(httpClient: mockHttp);
      final session = await client.createSession('http://localhost:4000/');
      expect(session.sessionId, 'sess-1');
      expect(session.pollToken, 'tok-1');
      expect(
        session.callbackUrl,
        'http://127.0.0.1:4000/v1/auth/oauth/callback/sess-1',
      );
      expect(session.canOpenSystemBrowser, isTrue);

      final authorizeUri = Uri.parse('https://example.com/auth?provider=google');
      final opened = await client.openSystemBrowser(
        'http://localhost:4000',
        session,
        authorizeUri,
      );
      expect(opened, isTrue);
      expect(openedAuthorizeUrl, authorizeUri.toString());

      final result = await client.waitForResult(
        'http://localhost:4000',
        session,
        isCancelled: () => false,
      );
      expect(pollCount, 2);
      expect(result.cancelled, isFalse);
      expect(result.expired, isFalse);
      expect(result.error, isNull);
      expect(result.code, 'relay-code-123');

      final expiredClient = OAuthRelayClient(
        httpClient: MockClient((request) async {
          if (request.method == 'GET') {
            return http.Response(jsonEncode({'status': 'expired'}), 200);
          }
          return http.Response('', 204);
        }),
      );
      final expiredResult = await expiredClient.waitForResult(
        'http://localhost:4000',
        session,
        isCancelled: () => false,
      );
      expect(expiredResult.expired, isTrue);
      expect(expiredResult.cancelled, isFalse);
      await expiredClient.cancelSession('http://localhost:4000', session);
    });

    test(
        'AccountViewModel completes desktop loopback OAuth and supports cancellation',
        () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final store = _InMemorySecureStore();
        final db = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        addTearDown(db.close);

        final mockHttp = MockClient((request) async {
          if (request.url.path == '/auth/v1/token' &&
              request.url.queryParameters['grant_type'] == 'pkce') {
            return http.Response.bytes(
              utf8.encode(jsonEncode({
                'access_token': 'desktop-jwt',
                'refresh_token': 'desktop-refresh',
                'expires_in': 3600,
                'user': {
                  'id': 'u-desktop',
                  'email': 'desktop@example.com',
                },
              })),
              200,
              headers: const {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (request.url.path == '/auth/v1/settings') {
            return http.Response(
              jsonEncode({'external': {'google': true}}),
              200,
            );
          }
          if (request.url.path == '/v1/auth/me') {
            return http.Response(
              jsonEncode({
                'id': 'u-desktop',
                'email': 'desktop@example.com',
                'role': 'viewer',
              }),
              200,
            );
          }
          if (request.url.path == '/v1/devices/register') {
            return http.Response(
              jsonEncode({
                'id': 'dev-1',
                'deviceFingerprint': 'fp-desktop-1',
                'platform': 'windows',
                'deviceName': 'Desktop-PC',
                'lastActiveAt': '2026-12-14T00:00:00.000Z',
                'isRevoked': false,
              }),
              200,
            );
          }
          if (request.url.path == '/v1/devices') {
            return http.Response('[]', 200);
          }
          return http.Response('{}', 200);
        });

        final authRepo = AuthRepository(
          authService: AuthService(secureStorage: store, httpClient: mockHttp),
          secureStore: store,
          defaultApiBaseUrl: 'http://localhost:4000',
        );
        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          tokenProvider: authRepo.getValidAccessToken,
          httpClient: mockHttp,
        );
        final billingRepo = BillingRepository(
          apiClient: apiClient,
          authSession: authRepo,
        );
        addTearDown(billingRepo.dispose);
        final settingsRepo = SettingsRepository(localDb: db);
        await settingsRepo.load();

        final vm = AccountViewModel(
          authSession: authRepo,
          billingRepository: billingRepo,
          settingsRepository: settingsRepo,
        );
        addTearDown(vm.dispose);

        final launchedCompleter = Completer<Uri>();
        final signInFuture = vm.signInWithOAuthProvider(
          'google',
          openExternalUrl: (uri) async {
            launchedCompleter.complete(uri);
            return true;
          },
        );

        final authorizeUri = await launchedCompleter.future;
        expect(vm.isOAuthPending, isTrue);
        expect(vm.pendingOAuthProvider, 'google');
        expect(vm.pendingOAuthUri, authorizeUri);

        final redirectUri = Uri.parse(authorizeUri.queryParameters['redirect_to']!);
        expect(redirectUri.host, '127.0.0.1');
        expect(redirectUri.path, '/auth/callback');

        final callbackClient = http.Client();
        addTearDown(callbackClient.close);
        final resp = await callbackClient.get(
          redirectUri.replace(queryParameters: const {'code': 'desktop-code'}),
        );
        expect(resp.statusCode, 200);

        await signInFuture;
        expect(vm.isOAuthPending, isFalse);
        expect(vm.isSignedIn, isTrue);
        expect(vm.errorMessage, isNull);

        await vm.signOut();
        expect(vm.isSignedIn, isFalse);

        final cancelLaunched = Completer<void>();
        final cancelledFuture = vm.signInWithOAuthProvider(
          'google',
          openExternalUrl: (uri) async {
            cancelLaunched.complete();
            return true;
          },
        );
        await cancelLaunched.future;
        expect(vm.isOAuthPending, isTrue);
        await vm.cancelPendingOAuth();
        await cancelledFuture;
        expect(vm.isOAuthPending, isFalse);
        expect(vm.pendingOAuthUri, isNull);
        expect(vm.errorMessage, isNull);
      }, _PassthroughHttpOverrides());
    });
  });
}

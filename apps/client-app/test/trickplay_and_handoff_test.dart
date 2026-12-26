import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/core/user_activity_bus.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/repositories/settings_repository.dart';
import 'package:movie_client_app/data/repositories/watch_party_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/realtime_events_service.dart';
import 'package:movie_client_app/domain/models/app_settings.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/playback_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/ui/features/watch/watch_handoff_remote_controller.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestAuthSession extends ChangeNotifier implements AuthSessionPort {
  _TestAuthSession({
    this.apiBaseUrl = 'http://127.0.0.1:4000',
    this.isSignedIn = true,
    this.accessToken = 'jwt-token-v1029',
  });

  @override
  final String apiBaseUrl;

  @override
  bool isSignedIn;

  String accessToken;
  static const String _deviceFingerprint = 'fp-living-room-tv';
  static const String _deviceName = 'Living Room TV';
  static const String _platformName = 'windows';

  @override
  AuthSession? get currentSession => isSignedIn
      ? AuthSession(
          accessToken: accessToken,
          refreshToken: 'refresh-v1029',
          expiresAt: DateTime.utc(2030, 1, 1),
          userId: 'user-v1029',
          email: 'viewer@example.com',
        )
      : null;

  @override
  String? get currentUserId => isSignedIn ? 'user-v1029' : null;

  @override
  String? get currentEmail => isSignedIn ? 'viewer@example.com' : null;

  @override
  bool get pendingPasswordRecovery => false;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> reloadFromStorage() async {}

  @override
  void clearPendingPasswordRecovery() {}

  @override
  Future<String> getOrCreateDeviceFingerprint() async => _deviceFingerprint;

  @override
  String getPlatformName() => _platformName;

  @override
  String getDeviceName() => _deviceName;

  @override
  Future<String?> getValidAccessToken() async =>
      isSignedIn ? accessToken : null;

  @override
  Future<AuthSession> signInWithPassword({
    required String email,
    required String password,
  }) =>
      throw UnimplementedError();

  @override
  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  }) async =>
      null;

  @override
  Future<void> resendConfirmationEmail(String email) async {}

  @override
  Future<void> signOut() async {
    isSignedIn = false;
    notifyListeners();
  }

  @override
  Future<void> deleteAccount() async {}

  @override
  Future<void> sendPasswordResetEmail(String email) async {}

  @override
  Future<void> updatePassword(String newPassword) async {}

  @override
  Future<Set<String>> fetchEnabledOAuthProviders({
    bool forceRefresh = false,
  }) async =>
      const {};

  @override
  Future<Uri> startOAuthSignIn(String provider, {String? redirectTo}) async =>
      Uri.parse(apiBaseUrl);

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
  Future<void> updateApiBaseUrl(String url) async {}
}

http.Response _jsonResp(Object data, [int statusCode = 200]) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(data)),
    statusCode,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  sqfliteFfiInit();

  group('Trickplay VTT parser & binary search', () {
    test(
      'parseTrickplayVtt resolves relative sheet URLs, parses #xywh, sorts cues, and skips invalid blocks',
      () {
        const vtt = '''\uFEFFWEBVTT

NOTE generated storyboard

00:00:20.000 --> 00:00:30.000
sheet-1.webp#xywh=0,90,160,90

1
00:00:00.000 --> 00:00:10.000
sheet-0.webp#xywh=0,0,160,90

00:00:10.000 --> 00:00:20.000
sheet-0.webp#xywh=160,0,160,90

00:00:30.000 --> 00:00:40.000
https://cdn.example.com/custom/sheet-2.webp#xywh=320,180,160,90

00:00:40.000 --> 00:00:50.000
sheet-broken.webp

00:00:50.000 --> 00:01:00.000
sheet-zero.webp#xywh=0,0,0,90
''';

        const vttUrl =
            'https://api.example.com/v1/playback/trickplay/abc123/storyboard.vtt';
        final cues = parseTrickplayVtt(vtt, vttUrl);

        expect(cues, hasLength(4));
        expect(cues[0].startSeconds, 0.0);
        expect(cues[0].endSeconds, 10.0);
        expect(
          cues[0].sheetUrl,
          'https://api.example.com/v1/playback/trickplay/abc123/sheet-0.webp',
        );
        expect(cues[0].x, 0);
        expect(cues[0].y, 0);
        expect(cues[0].width, 160);
        expect(cues[0].height, 90);

        expect(cues[1].startSeconds, 10.0);
        expect(cues[1].x, 160);
        expect(cues[1].y, 0);

        expect(cues[2].startSeconds, 20.0);
        expect(
          cues[2].sheetUrl,
          'https://api.example.com/v1/playback/trickplay/abc123/sheet-1.webp',
        );
        expect(cues[2].y, 90);

        expect(cues[3].startSeconds, 30.0);
        expect(
          cues[3].sheetUrl,
          'https://cdn.example.com/custom/sheet-2.webp',
        );
        expect(cues[3].x, 320);
        expect(cues[3].y, 180);

        // Binary search boundary checks
        expect(findTrickplayCueAt(cues, -1.0), isNull);
        expect(findTrickplayCueAt(cues, double.nan), isNull);
        expect(findTrickplayCueAt(cues, 0.0), cues[0]);
        expect(findTrickplayCueAt(cues, 9.99), cues[0]);
        expect(findTrickplayCueAt(cues, 10.0), cues[1]);
        expect(findTrickplayCueAt(cues, 25.5), cues[2]);
        expect(findTrickplayCueAt(cues, 40.0), cues[3]);
        expect(findTrickplayCueAt(cues, 40.1), isNull);
        expect(findTrickplayCueAt(const <TrickplayCue>[], 5.0), isNull);
      },
    );

    test('findTrickplayCueAt returns null inside gaps between cues', () {
      const cues = [
        TrickplayCue(
          startSeconds: 0,
          endSeconds: 10,
          sheetUrl: 'https://cdn.example.com/sheet-0.webp',
          x: 0,
          y: 0,
          width: 160,
          height: 90,
        ),
        TrickplayCue(
          startSeconds: 20,
          endSeconds: 30,
          sheetUrl: 'https://cdn.example.com/sheet-0.webp',
          x: 160,
          y: 0,
          width: 160,
          height: 90,
        ),
      ];

      expect(findTrickplayCueAt(cues, 5.0), cues[0]);
      expect(findTrickplayCueAt(cues, 15.0), isNull);
      expect(findTrickplayCueAt(cues, 20.0), cues[1]);
    });
  });

  group('SkipMarkers recap, PlaybackSession trickplayUrl, Handoff & AppSettings', () {
    test('SkipMarkers parses, validates, checks bounds, and serializes recap markers', () {
      const legacy = SkipMarkers(
        introStartSeconds: 5,
        introEndSeconds: 85,
        outroStartSeconds: 1320,
      );
      expect(legacy.hasRecap, isFalse);
      expect(legacy.isInRecap(10), isFalse);
      expect(legacy.toJson().containsKey('recapStartSeconds'), isFalse);

      final parsed = SkipMarkers.fromJson({
        'introStartSeconds': 70,
        'introEndSeconds': 155,
        'recapStartSeconds': 5,
        'recapEndSeconds': 65,
        'outroStartSeconds': 1320,
        'source': 'community',
      });
      expect(parsed.hasRecap, isTrue);
      expect(parsed.recapStartSeconds, 5);
      expect(parsed.recapEndSeconds, 65);
      expect(parsed.isInRecap(4), isFalse);
      expect(parsed.isInRecap(5), isTrue);
      expect(parsed.isInRecap(64), isTrue);
      expect(parsed.isInRecap(65), isFalse);

      final json = parsed.toJson();
      expect(json['recapStartSeconds'], 5);
      expect(json['recapEndSeconds'], 65);

      const invalidRecap = SkipMarkers(
        recapStartSeconds: 50,
        recapEndSeconds: 40,
      );
      expect(invalidRecap.hasRecap, isFalse);
      expect(invalidRecap.isInRecap(45), isFalse);
    });

    test('PlaybackSession parses, copies, and clears trickplayUrl', () {
      final session = PlaybackSession.fromJson({
        'sessionId': 'sess-1',
        'episodeId': 'ep-1',
        'streamType': 'hls',
        'manifestUrl': 'http://localhost:4000/v1/playback/hls-proxy?token=a',
        'directManifestUrl': 'https://cdn.example.com/a.m3u8',
        'maxResolution': '1080p',
        'resumePositionSeconds': 0,
        'subtitles': const [],
        'trickplayUrl':
            'http://localhost:4000/v1/playback/trickplay/abc/storyboard.vtt',
        'expiresAt': '2027-01-01T00:00:00.000Z',
      });
      expect(
        session.trickplayUrl,
        'http://localhost:4000/v1/playback/trickplay/abc/storyboard.vtt',
      );
      expect(
        session.toJson()['trickplayUrl'],
        'http://localhost:4000/v1/playback/trickplay/abc/storyboard.vtt',
      );

      final updated = session.copyWith(
        trickplayUrl: 'https://api.example.com/v1/playback/trickplay/abc/storyboard.vtt',
      );
      expect(
        updated.trickplayUrl,
        'https://api.example.com/v1/playback/trickplay/abc/storyboard.vtt',
      );

      final cleared = updated.copyWith(clearTrickplayUrl: true);
      expect(cleared.trickplayUrl, isNull);
    });

    test('OnlineDevice, PlaybackHandoffEvent & RemoteControlCommand roundtrip cleanly', () {
      final device = OnlineDevice.fromJson({
        'deviceId': 'fp-tv-1',
        'deviceName': 'Smart TV Phòng Khách',
        'platform': 'android_tv',
        'isOnline': true,
        'connectedAt': '2026-12-26T10:00:00.000Z',
        'lastSeenAt': '2026-12-26T10:05:00.000Z',
      });
      expect(device.deviceId, 'fp-tv-1');
      expect(device.deviceName, 'Smart TV Phòng Khách');
      expect(device.platform, 'android_tv');
      expect(device.isOnline, isTrue);
      expect(device.connectedAt, DateTime.utc(2026, 12, 26, 10, 0, 0));
      expect(device.lastSeenAt, DateTime.utc(2026, 12, 26, 10, 5, 0));
      expect(OnlineDevice.fromJson(device.toJson()).deviceId, 'fp-tv-1');

      final handoff = PlaybackHandoffEvent.fromJson({
        'handoffId': 'hf-123',
        'titleSlug': 'dao-hai-tac',
        'titleName': 'Đảo Hải Tặc',
        'episodeId': 'ep-1100',
        'episodeLabel': 'Tập 1100',
        'sourceId': 'src-vietsub',
        'positionSeconds': 612.5,
        'durationSeconds': 1440.0,
        'isPlaying': true,
        'playbackSpeed': 1.25,
        'subtitleLanguage': 'vi',
        'aiDubVoice': 'female_story',
        'senderDeviceId': 'fp-phone-1',
        'senderDeviceName': 'Pixel 9',
      });
      expect(handoff.handoffId, 'hf-123');
      expect(handoff.titleSlug, 'dao-hai-tac');
      expect(handoff.titleName, 'Đảo Hải Tặc');
      expect(handoff.episodeId, 'ep-1100');
      expect(handoff.episodeLabel, 'Tập 1100');
      expect(handoff.sourceId, 'src-vietsub');
      expect(handoff.positionSeconds, 612.5);
      expect(handoff.durationSeconds, 1440.0);
      expect(handoff.isPlaying, isTrue);
      expect(handoff.playbackSpeed, 1.25);
      expect(handoff.subtitleLanguage, 'vi');
      expect(handoff.aiDubVoice, 'female_story');
      expect(handoff.senderDeviceId, 'fp-phone-1');
      expect(handoff.senderDeviceName, 'Pixel 9');
      expect(
        PlaybackHandoffEvent.fromJson(handoff.toJson()).positionSeconds,
        612.5,
      );

      final cmd = RemoteControlCommand.fromJson({
        'command': 'SEEK_DELTA',
        'value': 15,
        'senderDeviceId': 'fp-phone-1',
        'senderDeviceName': 'Pixel 9',
      });
      expect(cmd.command, 'seek_delta');
      expect(cmd.value, 15);
      expect(cmd.senderDeviceId, 'fp-phone-1');
      expect(cmd.senderDeviceName, 'Pixel 9');
      expect(RemoteControlCommand.fromJson(cmd.toJson()).value, 15);
    });

    test('AppSettings supports autoSkipRecap, multiSpeakerDubbing, and ambientCinemaGlow', () {
      const defaults = AppSettings();
      expect(defaults.autoSkipRecap, isFalse);
      expect(defaults.multiSpeakerDubbing, isTrue);
      expect(defaults.ambientCinemaGlow, isTrue);

      final updated = defaults.copyWith(
        autoSkipRecap: true,
        multiSpeakerDubbing: false,
        ambientCinemaGlow: false,
      );
      expect(updated, isNot(equals(defaults)));
      expect(updated.autoSkipRecap, isTrue);
      expect(updated.multiSpeakerDubbing, isFalse);
      expect(updated.ambientCinemaGlow, isFalse);

      final roundTrip = AppSettings.fromJson(updated.toJson());
      expect(roundTrip, equals(updated));
      expect(roundTrip.hashCode, equals(updated.hashCode));

      final fromLegacy = AppSettings.fromJson(const <String, dynamic>{});
      expect(fromLegacy.autoSkipRecap, isFalse);
      expect(fromLegacy.multiSpeakerDubbing, isTrue);
      expect(fromLegacy.ambientCinemaGlow, isTrue);
    });

    test(
      'AppSettings v1.0.31 fields serialize, clamp/sanitize, clear quiet hours, and evaluate isInQuietHours',
      () {
        const defaults = AppSettings();
        expect(defaults.autoSkipOutro, isFalse);
        expect(defaults.bingeCountdownSeconds, 5);
        expect(defaults.subtitleFontFamily, 'sans');
        expect(defaults.subtitleEdgeStyle, 'outline');
        expect(defaults.subtitleBackgroundColorHex, 0x000000);
        expect(defaults.secondarySubtitleScale, 0.85);
        expect(defaults.secondarySubtitleColorHex, 0xFFE2E8F0);
        expect(defaults.audioEqGainsDb, const [0.0, 0.0, 0.0, 0.0, 0.0]);
        expect(defaults.minimizeToTray, isFalse);
        expect(defaults.tasteGenres, isEmpty);
        expect(defaults.tastePickerDismissed, isFalse);
        expect(defaults.quietHoursStartHour, isNull);
        expect(defaults.quietHoursEndHour, isNull);
        expect(defaults.mutedNotificationTypes, isEmpty);
        expect(defaults.isInQuietHours(DateTime(2026, 12, 26, 2)), isFalse);

        final updated = defaults.copyWith(
          autoSkipOutro: true,
          bingeCountdownSeconds: 10,
          subtitleFontFamily: 'serif',
          subtitleEdgeStyle: 'raised',
          subtitleBackgroundColorHex: 0x112233,
          secondarySubtitleScale: 1.1,
          secondarySubtitleColorHex: 0xFFCBD5E1,
          audioEqGainsDb: const [-18.0, -3.5, 0.0, 4.5, 25.0],
          minimizeToTray: true,
          tasteGenres: const ['hanh-dong', 'sci-fi', 'hanh-dong', ' '],
          tastePickerDismissed: true,
          quietHoursStartHour: 23,
          quietHoursEndHour: 7,
          mutedNotificationTypes: const ['promo', 'system', 'promo'],
        );

        expect(updated.autoSkipOutro, isTrue);
        expect(updated.bingeCountdownSeconds, 10);
        expect(updated.subtitleFontFamily, 'serif');
        expect(updated.subtitleEdgeStyle, 'raised');
        expect(updated.subtitleBackgroundColorHex, 0x112233);
        expect(updated.secondarySubtitleScale, 1.1);
        expect(updated.secondarySubtitleColorHex, 0xFFCBD5E1);
        expect(updated.audioEqGainsDb, const [-12.0, -3.5, 0.0, 4.5, 12.0]);
        expect(updated.minimizeToTray, isTrue);
        expect(updated.tasteGenres, const ['hanh-dong', 'sci-fi']);
        expect(updated.tastePickerDismissed, isTrue);
        expect(updated.quietHoursStartHour, 23);
        expect(updated.quietHoursEndHour, 7);
        expect(updated.mutedNotificationTypes, const ['promo', 'system']);

        // Wrap-around quiet hours (23 -> 7)
        expect(updated.isInQuietHours(DateTime(2026, 12, 26, 22, 59)), isFalse);
        expect(updated.isInQuietHours(DateTime(2026, 12, 26, 23, 0)), isTrue);
        expect(updated.isInQuietHours(DateTime(2026, 12, 26, 0, 30)), isTrue);
        expect(updated.isInQuietHours(DateTime(2026, 12, 26, 6, 59)), isTrue);
        expect(updated.isInQuietHours(DateTime(2026, 12, 26, 7, 0)), isFalse);

        // Non-wrap quiet hours (9 -> 17)
        final daytimeQuiet = updated.copyWith(
          quietHoursStartHour: 9,
          quietHoursEndHour: 17,
        );
        expect(daytimeQuiet.isInQuietHours(DateTime(2026, 12, 26, 8)), isFalse);
        expect(daytimeQuiet.isInQuietHours(DateTime(2026, 12, 26, 9)), isTrue);
        expect(daytimeQuiet.isInQuietHours(DateTime(2026, 12, 26, 16)), isTrue);
        expect(daytimeQuiet.isInQuietHours(DateTime(2026, 12, 26, 17)), isFalse);

        // Equal start/end means disabled
        final zeroWindow = updated.copyWith(
          quietHoursStartHour: 22,
          quietHoursEndHour: 22,
        );
        expect(zeroWindow.isInQuietHours(DateTime(2026, 12, 26, 22)), isFalse);

        final roundTrip = AppSettings.fromJson(updated.toJson());
        expect(roundTrip, equals(updated));
        expect(roundTrip.hashCode, equals(updated.hashCode));

        final clearedQuiet = updated.copyWith(clearQuietHours: true);
        expect(clearedQuiet.quietHoursStartHour, isNull);
        expect(clearedQuiet.quietHoursEndHour, isNull);
        expect(clearedQuiet.toJson().containsKey('quietHoursStartHour'), isTrue);
        expect(clearedQuiet.toJson()['quietHoursStartHour'], isNull);
        expect(clearedQuiet.toJson().containsKey('quietHoursEndHour'), isTrue);
        expect(clearedQuiet.toJson()['quietHoursEndHour'], isNull);

        final sanitized = AppSettings.fromJson({
          'bingeCountdownSeconds': 99,
          'subtitleFontFamily': 'comic-sans',
          'subtitleEdgeStyle': 'glow',
          'audioEqGainsDb': [15, -20],
          'quietHoursStartHour': 30,
          'quietHoursEndHour': -2,
        });
        expect(sanitized.bingeCountdownSeconds, 10);
        expect(sanitized.subtitleFontFamily, 'sans');
        expect(sanitized.subtitleEdgeStyle, 'outline');
        expect(sanitized.audioEqGainsDb, const [12.0, -12.0, 0.0, 0.0, 0.0]);
        expect(sanitized.quietHoursStartHour, 23);
        expect(sanitized.quietHoursEndHour, 0);
      },
    );

    test(
      'PlaybackSource healthScore/latencyMs, DevicePlaybackState, OnlineDevice.playbackState, RemoteCommandAck, TimestampMoment, ShortWatchHistoryEntry & SubtitleAutoSyncResult roundtrip',
      () {
        final source = PlaybackSource.fromJson({
          'id': 'src-1',
          'label': 'Máy chủ 1',
          'serverName': 'Máy chủ 1',
          'streamType': 'hls',
          'manifestUrl': 'https://cdn.example/a.m3u8',
          'directManifestUrl': 'https://cdn.example/a.m3u8',
          'isDefault': true,
          'healthScore': 92,
          'latencyMs': 115,
        });
        expect(source.healthScore, 92);
        expect(source.latencyMs, 115);
        expect(source.toJson()['healthScore'], 92);
        expect(source.toJson()['latencyMs'], 115);

        final legacySource = PlaybackSource.fromJson({
          'id': 'src-2',
          'label': 'Máy chủ 2',
          'serverName': 'Máy chủ 2',
          'streamType': 'hls',
          'manifestUrl': 'https://cdn.example/b.m3u8',
        });
        expect(legacySource.healthScore, isNull);
        expect(legacySource.latencyMs, isNull);
        expect(legacySource.toJson().containsKey('healthScore'), isFalse);

        final device = OnlineDevice.fromJson({
          'deviceId': 'fp-tv-living',
          'deviceName': 'TV Phòng Khách',
          'platform': 'android_tv',
          'isOnline': true,
          'playbackState': {
            'titleSlug': 'inception-2010',
            'titleName': 'Inception',
            'episodeId': 'ep-full',
            'episodeLabel': 'Full HD',
            'positionSeconds': 1920.25,
            'durationSeconds': 8880.0,
            'isPlaying': true,
            'volume': 75,
            'updatedAt': '2026-12-26T15:00:00.000Z',
          },
        });
        expect(device.playbackState, isNotNull);
        expect(device.playbackState!.titleSlug, 'inception-2010');
        expect(device.playbackState!.positionSeconds, 1920.25);
        expect(device.playbackState!.durationSeconds, 8880.0);
        expect(device.playbackState!.isPlaying, isTrue);
        expect(device.playbackState!.volume, 75.0);
        expect(
          OnlineDevice.fromJson(device.toJson()).playbackState,
          equals(device.playbackState),
        );

        final pausedDevice = device.copyWith(
          playbackState: device.playbackState!.copyWith(isPlaying: false),
        );
        expect(pausedDevice.playbackState!.isPlaying, isFalse);
        expect(
          pausedDevice.copyWith(clearPlaybackState: true).playbackState,
          isNull,
        );

        final ack = RemoteCommandAck.fromJson({
          'deviceId': 'fp-tv-living',
          'command': 'SEEK_DELTA',
          'ok': true,
          'positionSeconds': 1935.5,
          'isPlaying': true,
          'volume': 75,
        });
        expect(ack.deviceId, 'fp-tv-living');
        expect(ack.command, 'seek_delta');
        expect(ack.ok, isTrue);
        expect(ack.positionSeconds, 1935.5);
        expect(ack.isPlaying, isTrue);
        expect(ack.volume, 75.0);
        expect(ack.error, isNull);

        final moment = TimestampMoment(
          id: 'm-1',
          episodeId: 'ep-1',
          titleSlug: 'one-piece',
          titleName: 'One Piece',
          episodeLabel: 'Tập 1',
          positionSeconds: 315,
          note: 'Cảnh hay',
          thumbnailPath: '/tmp/m1.png',
          createdAt: DateTime.utc(2026, 12, 26, 10, 0),
        );
        expect(TimestampMoment.fromMap(moment.toMap()), equals(moment));
        expect(TimestampMoment.fromJson(moment.toJson()), equals(moment));

        final shortEntry = ShortWatchHistoryEntry(
          shortId: 's-1',
          title: 'Clip 1',
          posterUrl: 'https://cdn.example/s1.jpg',
          watchedAt: DateTime.utc(2026, 12, 26, 11, 0),
          positionSeconds: 20,
          durationSeconds: 45,
        );
        expect(
          ShortWatchHistoryEntry.fromMap(shortEntry.toMap()),
          equals(shortEntry),
        );

        final syncResult = SubtitleAutoSyncResult.fromJson({
          'shiftSeconds': 3.2,
          'confidence': 0.91,
          'matchedOnsets': 5,
          'method': 'audio-vad',
        });
        expect(syncResult.shiftSeconds, 3.2);
        expect(syncResult.confidence, 0.91);
        expect(syncResult.matchedOnsets, 5);
        expect(syncResult.method, 'audio-vad');
      },
    );
  });

  group('CatalogRepository, PlaybackRepository & SettingsRepository upgrades', () {
    test('CatalogRepository.clearAllWatchHistory clears both local DB and cloud endpoint', () async {
      final tempDir = await Directory.systemTemp.createTemp('catalog_clear_');
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'vault.db'),
      );
      addTearDown(() async {
        await db.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final remoteDeletes = <Uri>[];
      final mockHttp = MockClient((request) async {
        if (request.method == 'DELETE' &&
            request.url.path == '/v1/activity/progress') {
          remoteDeletes.add(request.url);
          return _jsonResp({'cleared': true});
        }
        return _jsonResp({});
      });

      final auth = _TestAuthSession(isSignedIn: true);
      final api = ApiClient(
        baseUrl: 'http://127.0.0.1:4000',
        httpClient: mockHttp,
        tokenProvider: auth.getValidAccessToken,
      );
      final catalogRepo = CatalogRepository(
        apiClient: api,
        localDb: db,
        activeProfileIdProvider: () => 'profile-main',
        authSession: auth,
      );

      await db.upsertWatchProgress(
        ContinueWatchingItem(
          episodeId: 'ep-99',
          titleId: 't-99',
          titleSlug: 'phim-test',
          episodeSlug: 'tap-1',
          title: 'Phim Test',
          episodeTitle: 'Tập 1',
          positionSeconds: 120,
          durationSeconds: 1200,
          completed: false,
          updatedAt: DateTime.utc(2026, 12, 26),
        ),
        profileId: 'profile-main',
      );

      await catalogRepo.clearAllWatchHistory();

      expect(
        await db.listContinueWatching(profileId: 'profile-main'),
        isEmpty,
      );
      expect(remoteDeletes, hasLength(1));
      expect(remoteDeletes.single.queryParameters['profileId'], 'profile-main');
    });

    test(
      'PlaybackRepository handles trickplay generate/fetch, online devices, handoff, remote command, and recap skip markers',
      () async {
        Map<String, dynamic>? capturedSkipBody;
        Map<String, dynamic>? capturedHandoffBody;
        Map<String, dynamic>? capturedRemoteBody;
        String? vttAuthHeader;

        final mockHttp = MockClient((request) async {
          if (request.method == 'POST' &&
              request.url.path == '/v1/playback/session') {
            return _jsonResp({
              'sessionId': 'sess-9',
              'episodeId': 'ep-1',
              'streamType': 'hls',
              'manifestUrl':
                  'http://localhost:4000/v1/playback/hls-proxy?token=x',
              'directManifestUrl': 'https://cdn.example.com/ep1.m3u8',
              'maxResolution': '1080p',
              'resumePositionSeconds': 0,
              'subtitles': const [],
              'trickplayUrl':
                  '/v1/playback/trickplay/${'a' * 40}/storyboard.vtt',
              'expiresAt': '2027-01-01T00:00:00.000Z',
            });
          }
          if (request.method == 'POST' &&
              request.url.path == '/v1/playback/ai-dub/cues') {
            return _jsonResp({
              'cues': [
                {
                  'index': 0,
                  'startSeconds': 1.0,
                  'endSeconds': 3.5,
                  'text': 'Xin chào!',
                  'speaker': 'spk_1',
                  'speakerName': 'Luffy',
                  'gender': 'male',
                  'suggestedVoice': 'male_youth',
                },
              ],
            });
          }
          if (request.method == 'POST' &&
              request.url.path == '/v1/playback/trickplay/generate') {
            return _jsonResp({
              'cacheId': 'a' * 40,
              'status': 'ready',
              'trickplayUrl':
                  'http://localhost:4000/v1/playback/trickplay/${'a' * 40}/storyboard.vtt',
              'statusUrl':
                  '/v1/playback/trickplay/${'a' * 40}/status',
              'sheetCount': 1,
              'tileCount': 2,
            });
          }
          if (request.method == 'GET' &&
              request.url.path ==
                  '/v1/playback/trickplay/${'a' * 40}/status') {
            return _jsonResp({
              'cacheId': 'a' * 40,
              'status': 'ready',
              'trickplayUrl':
                  '/v1/playback/trickplay/${'a' * 40}/storyboard.vtt',
              'tileCount': 12,
            });
          }
          if (request.method == 'GET' &&
              request.url.path ==
                  '/v1/playback/trickplay/${'a' * 40}/storyboard.vtt') {
            vttAuthHeader = request.headers['Authorization'];
            return http.Response(
              'WEBVTT\n\n00:00:00.000 --> 00:00:10.000\nsheet-0.webp#xywh=0,0,160,90\n\n00:00:10.000 --> 00:00:20.000\nsheet-0.webp#xywh=160,0,160,90\n',
              200,
              headers: const {'content-type': 'text/vtt; charset=utf-8'},
            );
          }
          if (request.method == 'GET' &&
              request.url.path == '/v1/devices/online') {
            return _jsonResp({
              'items': [
                {
                  'deviceId': 'fp-tv-1',
                  'deviceName': 'TV Phòng Khách',
                  'platform': 'android_tv',
                  'isOnline': true,
                  'connectedAt': '2026-12-26T10:00:00.000Z',
                  'lastSeenAt': '2026-12-26T10:01:00.000Z',
                },
              ],
            });
          }
          if (request.method == 'POST' &&
              request.url.path == '/v1/devices/handoff') {
            capturedHandoffBody =
                jsonDecode(request.body) as Map<String, dynamic>;
            return _jsonResp({
              'handoffId': 'hf-1',
              'targetDeviceId': 'fp-tv-1',
              'delivered': 1,
              'online': true,
              'expiresInSeconds': 60,
            });
          }
          if (request.method == 'POST' &&
              request.url.path == '/v1/devices/fp-tv-1/remote-command') {
            capturedRemoteBody =
                jsonDecode(request.body) as Map<String, dynamic>;
            return _jsonResp({
              'deviceId': 'fp-tv-1',
              'command': 'volume',
              'delivered': 1,
            });
          }
          if (request.method == 'POST' &&
              request.url.path == '/v1/playback/skip-markers') {
            capturedSkipBody =
                jsonDecode(request.body) as Map<String, dynamic>;
            return _jsonResp({
              'skipMarkers': {
                'introStartSeconds': 70,
                'introEndSeconds': 155,
                'recapStartSeconds': 5,
                'recapEndSeconds': 65,
                'source': 'community',
              },
            });
          }
          return _jsonResp({});
        });

        final auth = _TestAuthSession(apiBaseUrl: 'https://stream.example.com');
        final api = ApiClient(
          baseUrl: 'https://stream.example.com',
          httpClient: mockHttp,
          tokenProvider: auth.getValidAccessToken,
        );
        final repo = PlaybackRepository(
          apiClient: api,
          authSession: auth,
          httpClient: mockHttp,
        );
        addTearDown(repo.dispose);

        final session = await repo.createSession('ep-1');
        expect(
          session.trickplayUrl,
          'https://stream.example.com/v1/playback/trickplay/${'a' * 40}/storyboard.vtt',
        );

        final dubCues = await repo.fetchAiDubCues(
          vttText: 'WEBVTT\n\n00:00:01.000 --> 00:00:03.500\nXin chào!\n',
        );
        expect(dubCues, hasLength(1));
        expect(dubCues.single.speakerId, 'spk_1');
        expect(dubCues.single.speakerName, 'Luffy');
        expect(dubCues.single.gender, 'male');
        expect(dubCues.single.suggestedVoiceId, 'male_youth');

        final generated = await repo.requestTrickplay(
          episodeId: 'ep-1',
          streamUrl: 'https://cdn.example.com/ep1.m3u8',
          intervalSeconds: 10,
        );
        expect(generated.status, 'ready');
        expect(generated.tileCount, 2);
        expect(
          generated.trickplayUrl,
          'https://stream.example.com/v1/playback/trickplay/${'a' * 40}/storyboard.vtt',
        );
        expect(
          generated.statusUrl,
          'https://stream.example.com/v1/playback/trickplay/${'a' * 40}/status',
        );

        final polledStatus = await repo.getTrickplayStatus('a' * 40);
        expect(polledStatus.cacheId, 'a' * 40);
        expect(polledStatus.status, 'ready');
        expect(polledStatus.tileCount, 12);
        expect(
          polledStatus.trickplayUrl,
          'https://stream.example.com/v1/playback/trickplay/${'a' * 40}/storyboard.vtt',
        );

        final cues = await repo.fetchTrickplayCues(generated.trickplayUrl!);
        expect(vttAuthHeader, 'Bearer jwt-token-v1029');
        expect(cues, hasLength(2));
        expect(
          cues.first.sheetUrl,
          'https://stream.example.com/v1/playback/trickplay/${'a' * 40}/sheet-0.webp',
        );

        final onlineDevices = await repo.listOnlineDevices();
        expect(onlineDevices, hasLength(1));
        expect(onlineDevices.single.deviceId, 'fp-tv-1');
        expect(onlineDevices.single.isOnline, isTrue);

        final handoffRes = await repo.sendPlaybackHandoff(
          targetDeviceId: 'fp-tv-1',
          titleSlug: 'dao-hai-tac',
          titleName: 'Đảo Hải Tặc',
          episodeId: 'ep-1',
          positionSeconds: 120.5,
          isPlaying: true,
        );
        expect(handoffRes.handoffId, 'hf-1');
        expect(handoffRes.online, isTrue);
        expect(handoffRes.delivered, 1);
        expect(capturedHandoffBody?['senderDeviceId'], 'fp-living-room-tv');
        expect(capturedHandoffBody?['senderDeviceName'], 'Living Room TV');

        final cmdRes = await repo.sendRemoteCommand(
          deviceId: 'fp-tv-1',
          command: 'volume',
          value: 75,
        );
        expect(cmdRes.delivered, 1);
        expect(capturedRemoteBody?['command'], 'volume');
        expect(capturedRemoteBody?['value'], 75);

        final markers = await repo.submitSkipMarkers(
          titleSlug: 'dao-hai-tac',
          episodeNumber: 1,
          introStartSeconds: 70,
          introEndSeconds: 155,
          recapStartSeconds: 5,
          recapEndSeconds: 65,
        );
        expect(capturedSkipBody?['recapStartSeconds'], 5);
        expect(capturedSkipBody?['recapEndSeconds'], 65);
        expect(markers?.hasRecap, isTrue);
        expect(markers?.recapEndSeconds, 65);
      },
    );

    test('SettingsRepository exportUserBackupJson & importUserBackupJson validate JSON and roundtrip', () async {
      final tempDir = await Directory.systemTemp.createTemp('settings_backup_');
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'vault.db'),
      );
      addTearDown(() async {
        await db.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final repo = SettingsRepository(localDb: db);
      await repo.load();
      await repo.update(
        repo.current.copyWith(
          autoSkipRecap: true,
          multiSpeakerDubbing: false,
          ambientCinemaGlow: false,
        ),
      );

      final exported = await repo.exportUserBackupJson();
      final decoded = jsonDecode(exported);
      expect(decoded, isA<Map<String, dynamic>>());

      await expectLater(
        repo.importUserBackupJson('   '),
        throwsFormatException,
      );
      await expectLater(
        repo.importUserBackupJson('[1, 2, 3]'),
        throwsFormatException,
      );

      await repo.update(const AppSettings());
      expect(repo.current.autoSkipRecap, isFalse);

      var notified = 0;
      repo.addListener(() => notified += 1);
      final imported = await repo.importUserBackupJson(exported);
      expect(imported, greaterThanOrEqualTo(0));
      expect(notified, greaterThan(0));
      expect(repo.current.autoSkipRecap, isTrue);
      expect(repo.current.multiSpeakerDubbing, isFalse);
      expect(repo.current.ambientCinemaGlow, isFalse);
    });
  });

  group('RealtimeEventsService SSE ticket, Last-Event-ID, handoff & remote command', () {
    test(
      'mints single-use SSE ticket, attaches device presence, parses id:/handoff/remote_command, and sends Last-Event-ID on reconnect',
      () async {
        final streamRequests = <http.BaseRequest>[];
        var ticketCallCount = 0;
        var streamCallCount = 0;

        final mockClient = MockClient.streaming((request, _) async {
          if (request.method == 'POST' &&
              request.url.path == '/v1/events/ticket') {
            ticketCallCount += 1;
            return http.StreamedResponse(
              Stream<List<int>>.value(
                utf8.encode(
                  jsonEncode({
                    'ticket': 'sse-ticket-$ticketCallCount',
                    'expiresInSeconds': 30,
                  }),
                ),
              ),
              200,
              headers: const {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (request.method == 'GET' &&
              request.url.path == '/v1/events/stream') {
            streamCallCount += 1;
            streamRequests.add(request);
            if (streamCallCount == 1) {
              final payload = [
                'event: connected\ndata: {"ok":true}\n\n',
                'id: 41\nevent: playback_handoff\ndata: {"handoffId":"hf-41","titleSlug":"one-piece","titleName":"One Piece","episodeId":"ep-10","positionSeconds":320.5,"isPlaying":true,"senderDeviceName":"Phone"}\n\n',
                'id: 42\nevent: remote_command\ndata: {"command":"seek","value":450,"senderDeviceId":"fp-phone","senderDeviceName":"Phone"}\n\n',
              ].join();
              return http.StreamedResponse(
                Stream<List<int>>.value(utf8.encode(payload)),
                200,
                headers: const {
                  'content-type': 'text/event-stream; charset=utf-8',
                },
              );
            }
            return http.StreamedResponse(
              const Stream<List<int>>.empty(),
              200,
              headers: const {
                'content-type': 'text/event-stream; charset=utf-8',
              },
            );
          }
          return http.StreamedResponse(
            const Stream<List<int>>.empty(),
            404,
          );
        });

        final auth = _TestAuthSession();
        final bus = UserActivityBus();
        final service = RealtimeEventsService(
          authSession: auth,
          activityBus: bus,
          enableRealtimeEvents: true,
          httpClientFactory: () => mockClient,
          deviceIdProvider: () async => 'fp-desktop-main',
          deviceNameProvider: () => 'Desktop Workstation',
          platformProvider: () => 'windows',
        );
        addTearDown(() async {
          await service.dispose();
          bus.dispose();
        });

        final events = <RealtimeEvent>[];
        final handoffs = <PlaybackHandoffEvent>[];
        final commands = <RemoteControlCommand>[];
        final s1 = service.events.listen(events.add);
        final s2 = service.handoffEvents.listen(handoffs.add);
        final s3 = service.remoteCommands.listen(commands.add);
        addTearDown(() async {
          await s1.cancel();
          await s2.cancel();
          await s3.cancel();
        });

        service.start();
        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(ticketCallCount, greaterThanOrEqualTo(1));
        expect(streamRequests, isNotEmpty);
        final firstReq = streamRequests.first;
        expect(firstReq.url.queryParameters['ticket'], 'sse-ticket-1');
        expect(firstReq.url.queryParameters.containsKey('access_token'), isFalse);
        expect(firstReq.url.queryParameters['deviceId'], 'fp-desktop-main');
        expect(
          firstReq.url.queryParameters['deviceName'],
          'Desktop Workstation',
        );
        expect(firstReq.url.queryParameters['platform'], 'windows');

        expect(service.lastEventId, '42');
        expect(handoffs, hasLength(1));
        expect(handoffs.single.handoffId, 'hf-41');
        expect(handoffs.single.titleSlug, 'one-piece');
        expect(handoffs.single.positionSeconds, 320.5);
        expect(commands, hasLength(1));
        expect(commands.single.command, 'seek');
        expect(commands.single.value, 450);

        final handoffEvt = events.firstWhere((e) => e.type == 'playback_handoff');
        expect(handoffEvt.eventId, '41');
        expect(handoffEvt.handoffEvent?.episodeId, 'ep-10');

        // Wait for automatic reconnect after stream 1 ends (initialReconnectDelay = 3s)
        await Future<void>.delayed(const Duration(milliseconds: 3300));
        expect(streamRequests.length, greaterThanOrEqualTo(2));
        final secondReq = streamRequests[1];
        expect(secondReq.url.queryParameters['ticket'], 'sse-ticket-2');
        expect(secondReq.url.queryParameters['lastEventId'], '42');
        expect(secondReq.headers['Last-Event-ID'], '42');
      },
    );

    test('falls back to Authorization header without query access_token when POST /v1/events/ticket returns 404', () async {
      http.BaseRequest? seenStreamReq;
      final mockClient = MockClient.streaming((request, _) async {
        if (request.url.path == '/v1/events/ticket') {
          return http.StreamedResponse(
            Stream<List<int>>.value(utf8.encode('{"message":"Not Found"}')),
            404,
          );
        }
        if (request.url.path == '/v1/events/stream') {
          seenStreamReq = request;
          return http.StreamedResponse(
            Stream<List<int>>.value(
              utf8.encode('event: connected\ndata: {"ok":true}\n\n'),
            ),
            200,
            headers: const {'content-type': 'text/event-stream; charset=utf-8'},
          );
        }
        return http.StreamedResponse(const Stream<List<int>>.empty(), 404);
      });

      final auth = _TestAuthSession(accessToken: 'legacy-jwt-token');
      final service = RealtimeEventsService(
        authSession: auth,
        enableRealtimeEvents: true,
        httpClientFactory: () => mockClient,
      );
      addTearDown(service.dispose);

      service.start();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(seenStreamReq, isNotNull);
      expect(
        seenStreamReq!.url.queryParameters.containsKey('access_token'),
        isFalse,
      );
      expect(seenStreamReq!.headers['Authorization'], 'Bearer legacy-jwt-token');
    });

    test(
      'parses device_playback_state and remote_command_ack SSE events onto typed streams',
      () async {
        final auth = _TestAuthSession();
        final service = RealtimeEventsService(
          authSession: auth,
          enableRealtimeEvents: false,
        );
        addTearDown(service.dispose);

        final playbackStates =
            <({String deviceId, DevicePlaybackState state})>[];
        final commandAcks = <RemoteCommandAck>[];
        final s1 = service.devicePlaybackStates.listen(playbackStates.add);
        final s2 = service.remoteCommandAcks.listen(commandAcks.add);
        addTearDown(() async {
          await s1.cancel();
          await s2.cancel();
        });

        service.handleRawEvent(
          'device_playback_state',
          jsonEncode({
            'deviceId': 'fp-living-room-tv',
            'titleSlug': 'inception-2010',
            'titleName': 'Inception',
            'episodeId': 'ep-full',
            'episodeLabel': 'Full HD',
            'positionSeconds': 1920.25,
            'durationSeconds': 8880,
            'isPlaying': true,
            'volume': 75,
            'updatedAt': '2026-12-26T16:00:00.000Z',
          }),
          eventId: '101',
        );

        service.handleRawEvent(
          'remote_command_ack',
          jsonEncode({
            'deviceId': 'fp-living-room-tv',
            'targetDeviceId': 'fp-iphone-16',
            'command': 'seek_delta',
            'ok': true,
            'positionSeconds': 1935.5,
            'isPlaying': true,
            'volume': 75,
          }),
          eventId: '102',
        );

        service.handleRawEvent(
          'remote_command_ack',
          jsonEncode({
            'deviceId': 'fp-living-room-tv',
            'command': 'next_episode',
            'ok': false,
            'error': 'No next episode available',
          }),
          eventId: '103',
        );

        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(playbackStates, hasLength(1));
        expect(playbackStates.single.deviceId, 'fp-living-room-tv');
        expect(playbackStates.single.state.titleSlug, 'inception-2010');
        expect(playbackStates.single.state.positionSeconds, 1920.25);
        expect(playbackStates.single.state.volume, 75.0);

        expect(commandAcks, hasLength(2));
        expect(commandAcks.first.deviceId, 'fp-living-room-tv');
        expect(commandAcks.first.command, 'seek_delta');
        expect(commandAcks.first.ok, isTrue);
        expect(commandAcks.first.positionSeconds, 1935.5);
        expect(commandAcks.last.ok, isFalse);
        expect(commandAcks.last.error, 'No next episode available');
        expect(service.lastEventId, '103');
      },
    );
  });

  group('PlaybackRepository v1.0.31 telemetry, handoff claim, auto-sync & moments', () {
    test(
      'supports sendDevicePlaybackState, sendRemoteCommandAck, claimHandoff, autoSyncSubtitles and local moments CRUD',
      () async {
        Map<String, dynamic>? capturedStateBody;
        Map<String, dynamic>? capturedAckBody;
        Map<String, dynamic>? capturedSyncBody;
        var claimCalls = 0;

        final mockHttp = MockClient((request) async {
          if (request.method == 'POST' &&
              request.url.path == '/v1/devices/fp-tv-1/playback-state') {
            capturedStateBody =
                jsonDecode(request.body) as Map<String, dynamic>;
            return _jsonResp({
              'deviceId': 'fp-tv-1',
              'delivered': 1,
              'playbackState': capturedStateBody,
            });
          }
          if (request.method == 'POST' &&
              request.url.path == '/v1/devices/fp-phone-1/remote-ack') {
            capturedAckBody = jsonDecode(request.body) as Map<String, dynamic>;
            return _jsonResp({
              'deviceId': 'fp-phone-1',
              'command': capturedAckBody?['command'],
              'ok': capturedAckBody?['ok'],
              'delivered': 1,
            });
          }
          if (request.method == 'POST' &&
              request.url.path == '/v1/devices/handoff/hf-claim-1/claim') {
            claimCalls += 1;
            if (claimCalls == 1) {
              return _jsonResp({
                'handoffId': 'hf-claim-1',
                'titleSlug': 'inception-2010',
                'titleName': 'Inception',
                'episodeId': 'ep-full',
                'positionSeconds': 1842.5,
                'isPlaying': true,
                'claimed': true,
              });
            }
            return _jsonResp({'message': 'Already claimed'}, 404);
          }
          if (request.method == 'POST' &&
              request.url.path == '/v1/playback/subtitles/auto-sync') {
            capturedSyncBody = jsonDecode(request.body) as Map<String, dynamic>;
            return _jsonResp({
              'shiftSeconds': -1.75,
              'confidence': 0.88,
              'matchedOnsets': 6,
              'method': 'audio-vad',
            });
          }
          return _jsonResp({'message': 'Error'}, 500);
        });

        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        final auth = _TestAuthSession(apiBaseUrl: 'https://stream.example.com');
        final api = ApiClient(
          baseUrl: 'https://stream.example.com',
          httpClient: mockHttp,
          tokenProvider: auth.getValidAccessToken,
        );
        final repo = PlaybackRepository(
          apiClient: api,
          authSession: auth,
          localDb: localDb,
          httpClient: mockHttp,
        );
        addTearDown(() async {
          repo.dispose();
          await localDb.close();
        });

        final stateOk = await repo.sendDevicePlaybackState(
          deviceId: 'fp-tv-1',
          state: const DevicePlaybackState(
            titleSlug: 'inception-2010',
            titleName: 'Inception',
            episodeId: 'ep-full',
            episodeLabel: 'Full HD',
            positionSeconds: 1920.25,
            durationSeconds: 8880,
            isPlaying: true,
            volume: 75,
          ),
        );
        expect(stateOk, isTrue);
        expect(capturedStateBody?['titleSlug'], 'inception-2010');
        expect(capturedStateBody?['positionSeconds'], 1920.25);
        expect(capturedStateBody?['volume'], 75.0);
        expect(
          await repo.sendDevicePlaybackState(
            deviceId: 'fp-failing',
            state: const DevicePlaybackState(isPlaying: false),
          ),
          isFalse,
        );

        final ackOk = await repo.sendRemoteCommandAck(
          deviceId: 'fp-phone-1',
          command: 'pause',
          ok: true,
          positionSeconds: 1925.0,
          isPlaying: false,
          volume: 75.0,
        );
        expect(ackOk, isTrue);
        expect(capturedAckBody?['command'], 'pause');
        expect(capturedAckBody?['ok'], isTrue);
        expect(capturedAckBody?['responderDeviceId'], 'fp-living-room-tv');
        expect(capturedAckBody?['positionSeconds'], 1925.0);

        final firstClaim = await repo.claimHandoff('hf-claim-1');
        expect(firstClaim, isNotNull);
        expect(firstClaim!.handoffId, 'hf-claim-1');
        expect(firstClaim.titleSlug, 'inception-2010');
        expect(firstClaim.positionSeconds, 1842.5);

        final secondClaim = await repo.claimHandoff('hf-claim-1');
        expect(secondClaim, isNull);

        final syncRes = await repo.autoSyncSubtitles(
          streamUrl: 'https://cdn.example/video.m3u8',
          episodeId: 'ep-1',
          vttText: 'WEBVTT\n\n00:00:05.000 --> 00:00:07.000\nHello\n',
        );
        expect(capturedSyncBody?['streamUrl'], 'https://cdn.example/video.m3u8');
        expect(capturedSyncBody?['episodeId'], 'ep-1');
        expect(syncRes.shiftSeconds, -1.75);
        expect(syncRes.confidence, 0.88);
        expect(syncRes.matchedOnsets, 6);
        expect(syncRes.method, 'audio-vad');

        final moment = TimestampMoment(
          id: 'repo-m-1',
          episodeId: 'ep-1',
          titleSlug: 'inception-2010',
          titleName: 'Inception',
          episodeLabel: 'Full',
          positionSeconds: 512,
          note: 'Con quay',
          createdAt: DateTime.utc(2026, 12, 26, 17, 0),
        );
        await repo.saveTimestampMoment(moment);
        final loaded = await repo.listTimestampMoments(episodeId: 'ep-1');
        expect(loaded, [moment]);

        await repo.deleteTimestampMoment('repo-m-1');
        expect(await repo.listTimestampMoments(episodeId: 'ep-1'), isEmpty);
      },
    );
  });

  group('WatchPartyRepository clock sync, reconnectNow & dispose', () {
    test('calibrates server clock offset via clock_ping/clock_pong, supports reconnectNow, and disposes cleanly', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var connectionCount = 0;
      const simulatedOffsetMs = 2500;
      final sockets = <WebSocket>[];

      server.listen((request) async {
        if (request.uri.path == '/v1/watch-party/ws') {
          connectionCount += 1;
          final ws = await WebSocketTransformer.upgrade(request);
          sockets.add(ws);
          ws.listen((raw) {
            final msg = jsonDecode(raw.toString()) as Map<String, dynamic>;
            if (msg['type'] == 'clock_ping') {
              final sentAt = (msg['clientSentAtMs'] as num).toInt();
              ws.add(
                jsonEncode({
                  'type': 'clock_pong',
                  'clientSentAtMs': sentAt,
                  'serverTimeMs':
                      DateTime.now().millisecondsSinceEpoch + simulatedOffsetMs,
                }),
              );
            }
          });
        } else {
          request.response.statusCode = 404;
          await request.response.close();
        }
      });

      addTearDown(() async {
        for (final ws in sockets) {
          await ws.close();
        }
        await server.close(force: true);
      });

      final apiClient = ApiClient(baseUrl: 'http://127.0.0.1:${server.port}');
      final repo = WatchPartyRepository(apiClient: apiClient);

      final stream = await repo.connectToRoom(
        code: 'SYNC01',
        name: 'Viewer',
        isHost: false,
      );
      final sub = stream.listen((_) {});
      addTearDown(sub.cancel);

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(connectionCount, 1);
      expect(repo.isConnected, isTrue);
      expect(
        repo.serverClockOffsetMs,
        inInclusiveRange(simulatedOffsetMs - 250, simulatedOffsetMs + 250),
      );
      final diffMs = repo.calibratedServerNow.millisecondsSinceEpoch -
          DateTime.now().millisecondsSinceEpoch;
      expect(
        diffMs,
        inInclusiveRange(simulatedOffsetMs - 250, simulatedOffsetMs + 250),
      );

      // Trigger manual reconnectNow()
      await repo.reconnectNow();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(connectionCount, 2);
      expect(repo.isConnected, isTrue);

      // Dispose closes reactions stream and prevents future connects
      var reactionsClosed = false;
      final rSub = repo.reactions.listen(
        (_) {},
        onDone: () => reactionsClosed = true,
      );
      addTearDown(rSub.cancel);

      await repo.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(reactionsClosed, isTrue);
      expect(repo.isConnected, isFalse);
      await expectLater(
        repo.connectToRoom(code: 'SYNC01', name: 'Viewer', isHost: false),
        throwsStateError,
      );
    });

    test('emits reconnecting event immediately with attempt and delaySeconds before retry timer fires', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      WebSocket? serverWs;
      server.listen((request) async {
        if (request.uri.path == '/v1/watch-party/ws') {
          serverWs = await WebSocketTransformer.upgrade(request);
        } else {
          request.response.statusCode = 404;
          await request.response.close();
        }
      });
      addTearDown(() async {
        await serverWs?.close();
        await server.close(force: true);
      });

      final apiClient = ApiClient(baseUrl: 'http://127.0.0.1:${server.port}');
      final repo = WatchPartyRepository(apiClient: apiClient);
      addTearDown(repo.dispose);

      final stream = await repo.connectToRoom(
        code: 'RECON1',
        name: 'Host',
        isHost: true,
      );
      final reconnectingCompleter = Completer<dynamic>();
      final sub = stream.listen((event) {
        if (event.type == 'reconnecting' && !reconnectingCompleter.isCompleted) {
          reconnectingCompleter.complete(event);
        }
      });
      addTearDown(sub.cancel);

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(repo.isConnected, isTrue);

      // Force-drop server socket and assert reconnecting fires well before 2s timer.
      await serverWs!.close();
      final event = await reconnectingCompleter.future.timeout(
        const Duration(milliseconds: 500),
      );
      expect(event.type, 'reconnecting');
      expect(event.reconnectAttempt, 1);
      expect(event.reconnectDelaySeconds, 2);
      expect(repo.isConnected, isFalse);
    });
  });

  group('WatchHandoffRemoteController v1.0.32 hardening', () {
    test(
      'coalesces forced broadcastSelfPlaybackState with 300ms trailing debounce and single-flight dirty tracking',
      () async {
        final sentBodies = <Map<String, dynamic>>[];
        Completer<void>? gateFirstPost;
        var concurrentPosts = 0;
        var maxConcurrentPosts = 0;

        final mockHttp = MockClient((request) async {
          if (request.method == 'POST' &&
              request.url.path.endsWith('/playback-state')) {
            concurrentPosts += 1;
            if (concurrentPosts > maxConcurrentPosts) {
              maxConcurrentPosts = concurrentPosts;
            }
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            sentBodies.add(body);
            final gate = gateFirstPost;
            if (gate != null && !gate.isCompleted) {
              await gate.future;
            }
            concurrentPosts -= 1;
            return _jsonResp({'delivered': 1});
          }
          return _jsonResp({});
        });

        final auth = _TestAuthSession(isSignedIn: true);
        final api = ApiClient(
          baseUrl: 'http://127.0.0.1:4000',
          httpClient: mockHttp,
          tokenProvider: auth.getValidAccessToken,
        );
        final repo = PlaybackRepository(
          apiClient: api,
          authSession: auth,
          httpClient: mockHttp,
        );
        final controller = WatchHandoffRemoteController(
          playbackRepository: repo,
          authSession: auth,
        );
        addTearDown(() {
          controller.dispose();
          repo.dispose();
        });

        // Rapid burst of 10 forced volume changes should coalesce to 1 trailing POST
        for (var v = 10; v <= 100; v += 10) {
          controller.broadcastSelfPlaybackState(
            state: DevicePlaybackState(
              titleSlug: 'movie-a',
              episodeId: 'ep-1',
              positionSeconds: 45,
              durationSeconds: 600,
              isPlaying: true,
              volume: v.toDouble(),
            ),
            force: true,
          );
        }
        expect(sentBodies, isEmpty);

        await Future<void>.delayed(const Duration(milliseconds: 380));
        expect(sentBodies, hasLength(1));
        expect(sentBodies.single['volume'], 100.0);

        // Trigger an in-flight POST and issue another forced update while busy
        gateFirstPost = Completer<void>();
        controller.broadcastSelfPlaybackState(
          state: const DevicePlaybackState(
            titleSlug: 'movie-a',
            episodeId: 'ep-1',
            positionSeconds: 60,
            durationSeconds: 600,
            isPlaying: true,
            volume: 60.0,
          ),
          force: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 360));
        expect(sentBodies, hasLength(2));
        expect(sentBodies.last['volume'], 60.0);

        // While POST #2 is still in flight, fire forced update -> must stay single-flight
        controller.broadcastSelfPlaybackState(
          state: const DevicePlaybackState(
            titleSlug: 'movie-a',
            episodeId: 'ep-1',
            positionSeconds: 75,
            durationSeconds: 600,
            isPlaying: true,
            volume: 35.0,
          ),
          force: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(sentBodies, hasLength(2));
        expect(maxConcurrentPosts, 1);

        // Release in-flight POST -> pending dirty state dispatches after debounce
        gateFirstPost.complete();
        await Future<void>.delayed(const Duration(milliseconds: 420));
        expect(sentBodies, hasLength(3));
        expect(sentBodies.last['volume'], 35.0);
        expect(sentBodies.last['positionSeconds'], 75.0);
        expect(maxConcurrentPosts, 1);
      },
    );

    test(
      'uses 0..100 volume scale, correlates commandId ACKs ignoring stale ACKs, and marks missing target offline on loadDevices',
      () async {
        var commandCounter = 0;
        var onlineDevicesPayload = <Map<String, dynamic>>[
          {
            'deviceId': 'fp-tv-target',
            'deviceName': 'TV Phòng Khách',
            'platform': 'android_tv',
            'isOnline': true,
          },
        ];

        final mockHttp = MockClient((request) async {
          if (request.method == 'POST' &&
              request.url.path == '/v1/devices/fp-tv-target/remote-command') {
            commandCounter += 1;
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            return _jsonResp({
              'deviceId': 'fp-tv-target',
              'command': body['command'],
              'delivered': 1,
              'commandId': 'cmd-$commandCounter',
            });
          }
          if (request.method == 'GET' && request.url.path == '/v1/devices/online') {
            return _jsonResp({'items': onlineDevicesPayload});
          }
          return _jsonResp({});
        });

        final auth = _TestAuthSession(isSignedIn: true);
        final api = ApiClient(
          baseUrl: 'http://127.0.0.1:4000',
          httpClient: mockHttp,
          tokenProvider: auth.getValidAccessToken,
        );
        final repo = PlaybackRepository(
          apiClient: api,
          authSession: auth,
          httpClient: mockHttp,
        );
        final realtime = RealtimeEventsService(
          authSession: auth,
          enableRealtimeEvents: false,
        );
        final controller = WatchHandoffRemoteController(
          playbackRepository: repo,
          authSession: auth,
          realtimeEventsService: realtime,
        );
        addTearDown(() {
          controller.dispose();
          realtime.dispose();
          repo.dispose();
        });

        controller.selectRemoteTarget(
          const OnlineDevice(
            deviceId: 'fp-tv-target',
            deviceName: 'TV Phòng Khách',
            platform: 'android_tv',
            isOnline: true,
            playbackState: DevicePlaybackState(
              positionSeconds: 100,
              durationSeconds: 600,
              isPlaying: true,
              volume: 50,
            ),
          ),
        );

        // Volume 1.0 must remain 1.0% (NOT 100.0%)
        final volOk = await controller.sendRemoteCommand(
          command: 'volume',
          value: 1,
        );
        expect(volOk, isTrue);
        expect(controller.activeTargetPlaybackState?.volume, 1.0);

        // Send two consecutive seeks -> cmd-2 then cmd-3
        await controller.sendRemoteCommand(command: 'seek', value: 120);
        await controller.sendRemoteCommand(command: 'seek', value: 260);
        expect(controller.activeTargetPlaybackState?.positionSeconds, 260.0);

        // Stale ACK for cmd-2 must be ignored
        realtime.handleRawEvent(
          'remote_command_ack',
          jsonEncode({
            'deviceId': 'fp-tv-target',
            'command': 'seek',
            'commandId': 'cmd-2',
            'ok': true,
            'positionSeconds': 120.0,
            'isPlaying': true,
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(controller.activeTargetPlaybackState?.positionSeconds, 260.0);
        expect(controller.lastCommandAck, isNull);

        // Matching ACK for cmd-3 is accepted
        realtime.handleRawEvent(
          'remote_command_ack',
          jsonEncode({
            'deviceId': 'fp-tv-target',
            'command': 'seek',
            'commandId': 'cmd-3',
            'ok': true,
            'positionSeconds': 261.0,
            'isPlaying': true,
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(controller.activeTargetPlaybackState?.positionSeconds, 261.0);
        expect(controller.lastCommandAck?.commandId, 'cmd-3');

        // Target disappears from online devices -> marked offline cleanly
        onlineDevicesPayload = const [];
        await controller.loadDevices();
        expect(controller.activeRemoteTarget, isNotNull);
        expect(controller.activeRemoteTarget!.isOnline, isFalse);
      },
    );
  });
}

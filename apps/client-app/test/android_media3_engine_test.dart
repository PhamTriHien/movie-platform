import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/player/android_media3_player_engine.dart';
import 'package:movie_client_app/player/app_player_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  MethodChannel scopedMethodChannel(int viewId) =>
      MethodChannel('com.movieplatform/media3_player_$viewId');

  MethodChannel scopedEventChannel(int viewId) =>
      MethodChannel('com.movieplatform/media3_player_events_$viewId');

  const legacyMethodChannel = MethodChannel('com.movieplatform/media3_player');

  late Map<int, List<MethodCall>> recordedByView;
  late List<MethodCall> legacyCalls;

  void registerViewChannels(int viewId) {
    recordedByView[viewId] = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(scopedMethodChannel(viewId),
            (MethodCall call) async {
      recordedByView[viewId]!.add(call);
      return null;
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(scopedEventChannel(viewId),
            (MethodCall call) async {
      return null;
    });
  }

  setUp(() {
    recordedByView = <int, List<MethodCall>>{};
    legacyCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(legacyMethodChannel, (MethodCall call) async {
      legacyCalls.add(call);
      return null;
    });
    registerViewChannels(1);
    registerViewChannels(2);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(legacyMethodChannel, null);
    for (final viewId in recordedByView.keys) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(scopedMethodChannel(viewId), null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(scopedEventChannel(viewId), null);
    }
  });

  test('load forwards title, subtitle, artworkUrl, autoPlay, bufferProfile, and media parameters on scoped view channel',
      () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.load(
      const PlayerMediaSource(
        uri: 'https://cdn.example.com/hls/ep1/master.m3u8',
        streamType: 'hls',
        headers: {'Authorization': 'Bearer token-123'},
        initialPosition: Duration(seconds: 45),
        bufferProfile: PlayerBufferProfile.shorts,
        autoPlay: false,
        title: 'Hành Trình Điện Ảnh',
        subtitle: 'Tập 1 · Khởi đầu',
        artworkUrl: 'https://cdn.example.com/posters/film.jpg',
        subtitles: [
          SubtitleTrack(
            id: 'sub-vi',
            languageCode: 'vi',
            label: 'Tiếng Việt',
            format: 'vtt',
            url: 'https://cdn.example.com/subs/ep1.vtt',
            isDefault: true,
          ),
        ],
      ),
    );

    expect(legacyCalls, isEmpty);
    final loadCall =
        recordedByView[1]!.singleWhere((c) => c.method == 'load');
    final args = Map<String, dynamic>.from(loadCall.arguments as Map);
    expect(args['uri'], 'https://cdn.example.com/hls/ep1/master.m3u8');
    expect(args['streamType'], 'hls');
    expect(args['initialPositionMs'], 45000);
    expect(args['autoPlay'], isFalse);
    expect(args['bufferProfile'], 'shorts');
    expect(args['title'], 'Hành Trình Điện Ảnh');
    expect(args['subtitle'], 'Tập 1 · Khởi đầu');
    expect(args['artworkUrl'], 'https://cdn.example.com/posters/film.jpg');
    expect((args['subtitles'] as List).length, 1);
  });

  test('pre-mount commands queue cleanly and flush onto per-instance channel without touching legacy channel',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final standby = AndroidMedia3PlayerEngine(
      bufferProfile: 'shorts',
      isPrimary: false,
    );
    addTearDown(standby.dispose);

    await standby.setVolume(0.0);
    await standby.load(
      const PlayerMediaSource(
        uri: 'https://cdn.example.com/shorts/next.m3u8',
        streamType: 'hls',
        bufferProfile: PlayerBufferProfile.shorts,
        autoPlay: false,
      ),
    );

    expect(legacyCalls, isEmpty);
    expect(recordedByView[2], isEmpty);

    final excludeFocus = standby.buildVideoView() as ExcludeFocus;
    final androidView = excludeFocus.child as AndroidView;
    final creationParams =
        Map<String, dynamic>.from(androidView.creationParams as Map);
    expect(creationParams['bufferProfile'], 'shorts');
    expect(creationParams['isPrimary'], isFalse);

    standby.onPlatformViewCreated(2);
    await standby.flushForTesting();

    expect(legacyCalls, isEmpty);
    final methods = recordedByView[2]!.map((c) => c.method).toList();
    expect(methods, ['setVolume', 'load']);

    await standby.setPrimary(true);
    final primaryCall =
        recordedByView[2]!.singleWhere((c) => c.method == 'setPrimary');
    expect(
      Map<String, dynamic>.from(primaryCall.arguments as Map),
      {'isPrimary': true},
    );
  });

  test('multi-instance engines stay isolated across view channels and preserve subtitle delay',
      () async {
    final primary = AndroidMedia3PlayerEngine(isPrimary: true);
    final standby = AndroidMedia3PlayerEngine(
      bufferProfile: 'shorts',
      isPrimary: false,
    );
    addTearDown(primary.dispose);
    addTearDown(standby.dispose);

    primary.onPlatformViewCreated(1);
    standby.onPlatformViewCreated(2);
    await Future.wait([primary.flushForTesting(), standby.flushForTesting()]);

    const sub = SubtitleTrack(
      id: 'sub-vi',
      languageCode: 'vi',
      label: 'Tiếng Việt',
      format: 'vtt',
      url: 'https://cdn.example.com/subs/vi.vtt',
      isDefault: false,
    );
    await primary.selectSubtitle(sub);
    await primary.addExternalSubtitle(sub);
    await standby.pause();

    final selectArgs = Map<String, dynamic>.from(
      recordedByView[1]!
          .singleWhere((c) => c.method == 'selectSubtitle')
          .arguments as Map,
    );
    final addExtArgs = Map<String, dynamic>.from(
      recordedByView[1]!
          .singleWhere((c) => c.method == 'addExternalSubtitle')
          .arguments as Map,
    );
    expect(selectArgs['resetDelay'], isFalse);
    expect(addExtArgs['resetDelay'], isFalse);
    expect(recordedByView[1]!.any((c) => c.method == 'pause'), isFalse);
    expect(recordedByView[2]!.map((c) => c.method), ['pause']);
  });

  test('setAudioEnhancement sends exact mode and boostPercent payloads',
      () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.setAudioEnhancement('normal');
    await engine.setAudioEnhancement('loudness');
    await engine.setAudioEnhancement('night');
    await engine.setAudioEnhancement('boost');
    await engine.setAudioEnhancement('unknown_mode');

    final calls = recordedByView[1]!
        .where((c) => c.method == 'setAudioEnhancement')
        .map((c) => Map<String, dynamic>.from(c.arguments as Map))
        .toList(growable: false);

    expect(calls, [
      {'mode': 'normal', 'boostPercent': 100},
      {'mode': 'loudness', 'boostPercent': 100},
      {'mode': 'night', 'boostPercent': 100},
      {'mode': 'boost', 'boostPercent': 150},
      {'mode': 'normal', 'boostPercent': 100},
    ]);
  });

  test('setSubtitleStyle forwards outlineEnabled and bottomOffset', () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.setSubtitleStyle(
      const SubtitleStyleConfig(
        fontSize: 26.0,
        colorHex: 0xFFEAB308,
        backgroundOpacity: 0.4,
        outlineEnabled: false,
        bottomOffset: 48.0,
      ),
    );

    final call =
        recordedByView[1]!.singleWhere((c) => c.method == 'setSubtitleStyle');
    final args = Map<String, dynamic>.from(call.arguments as Map);
    expect(args['fontSize'], 26.0);
    expect(args['colorHex'], 0xFFEAB308);
    expect(args['backgroundOpacity'], 0.4);
    expect(args['outlineEnabled'], isFalse);
    expect(args['bottomOffset'], 48.0);
  });

  test('re-hydrates recreated PlatformView at current position with cached settings',
      () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    const sub = SubtitleTrack(
      id: 'sub-vi',
      languageCode: 'vi',
      label: 'Tiếng Việt',
      format: 'vtt',
      url: 'https://cdn.example.com/subs/vi.vtt',
      isDefault: false,
    );
    const style = SubtitleStyleConfig(
      fontSize: 24.0,
      colorHex: 0xFFFFFFFF,
      backgroundOpacity: 0.5,
      outlineEnabled: true,
      bottomOffset: 32.0,
    );

    await engine.load(
      const PlayerMediaSource(
        uri: 'https://cdn.example.com/hls/ep1/master.m3u8',
        streamType: 'hls',
        initialPosition: Duration(seconds: 10),
        autoPlay: true,
        title: 'Phim Thử Nghiệm',
      ),
    );
    await engine.setVolume(0.65);
    await engine.setPlaybackSpeed(1.25);
    await engine.setSubtitleStyle(style);
    await engine.setAudioEnhancement('boost');
    await engine.setFitMode(VideoFitMode.cover);
    await engine.setAspectRatioPreset('21:9');
    await engine.selectSubtitle(sub);
    await engine.setSubtitleDelay(1.5);
    await engine.pause();

    final encoded = const StandardMethodCodec().encodeSuccessEnvelope({
      'status': 'paused',
      'positionMs': 125000,
      'durationMs': 600000,
    });
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'com.movieplatform/media3_player_events_1',
      encoded,
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);

    expect(engine.currentSnapshot.position, const Duration(seconds: 125));

    engine.onPlatformViewCreated(2);
    await engine.flushForTesting();

    final calls2 = recordedByView[2]!;
    final methods2 = calls2.map((c) => c.method).toList();
    expect(methods2, contains('load'));
    expect(methods2, contains('setVolume'));
    expect(methods2, contains('setSpeed'));
    expect(methods2, contains('setSubtitleStyle'));
    expect(methods2, contains('setAudioEnhancement'));
    expect(methods2, contains('setResizeMode'));
    expect(methods2, contains('setAspectRatioPreset'));
    expect(methods2, contains('selectSubtitle'));
    expect(methods2, contains('setSubtitleDelay'));

    final loadIdx = methods2.indexOf('load');
    final subIdx = methods2.indexOf('selectSubtitle');
    final delayIdx = methods2.indexOf('setSubtitleDelay');
    final fitIdx = methods2.indexOf('setResizeMode');
    final aspectIdx = methods2.indexOf('setAspectRatioPreset');
    expect(subIdx, greaterThan(loadIdx));
    expect(delayIdx, greaterThan(loadIdx));
    expect(aspectIdx, greaterThan(fitIdx));

    final loadArgs = Map<String, dynamic>.from(
      calls2.singleWhere((c) => c.method == 'load').arguments as Map,
    );
    expect(loadArgs['uri'], 'https://cdn.example.com/hls/ep1/master.m3u8');
    expect(loadArgs['initialPositionMs'], 125000);
    expect(loadArgs['autoPlay'], isFalse);

    final delayArgs = Map<String, dynamic>.from(
      calls2.singleWhere((c) => c.method == 'setSubtitleDelay').arguments as Map,
    );
    expect(delayArgs['delayMs'], 1500);

    final volArgs = Map<String, dynamic>.from(
      calls2.singleWhere((c) => c.method == 'setVolume').arguments as Map,
    );
    expect(volArgs['volume'], 0.65);

    final speedArgs = Map<String, dynamic>.from(
      calls2.singleWhere((c) => c.method == 'setSpeed').arguments as Map,
    );
    expect(speedArgs['speed'], 1.25);
  });

  test('re-hydration preserves external subtitle and playing autoPlay state',
      () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    const extSub = SubtitleTrack(
      id: 'ai-vi',
      languageCode: 'vi',
      label: 'AI Vietsub',
      format: 'vtt',
      url: 'https://cdn.example.com/subs/ai_vi.vtt',
      isDefault: true,
    );

    await engine.load(
      const PlayerMediaSource(
        uri: 'https://cdn.example.com/hls/ep2/master.m3u8',
        streamType: 'hls',
        initialPosition: Duration(seconds: 30),
        autoPlay: false,
      ),
    );
    await engine.addExternalSubtitle(extSub);
    await engine.play();

    engine.onPlatformViewCreated(2);
    await engine.flushForTesting();

    final calls2 = recordedByView[2]!;
    final loadArgs = Map<String, dynamic>.from(
      calls2.singleWhere((c) => c.method == 'load').arguments as Map,
    );
    expect(loadArgs['initialPositionMs'], 30000);
    expect(loadArgs['autoPlay'], isTrue);
    final extCall =
        calls2.singleWhere((c) => c.method == 'addExternalSubtitle');
    expect(
      Map<String, dynamic>.from(extCall.arguments as Map)['url'],
      'https://cdn.example.com/subs/ai_vi.vtt',
    );
  });

  test('SubtitleStyleConfig supports new fields, copyWith, == and hashCode', () {
    const base = SubtitleStyleConfig();
    expect(base.fontFamily, 'sans');
    expect(base.edgeStyle, 'outline');
    expect(base.backgroundColorHex, 0x000000);

    final updated = base.copyWith(
      fontFamily: 'serif',
      edgeStyle: 'shadow',
      backgroundColorHex: 0x1A237E,
    );
    const expected = SubtitleStyleConfig(
      fontFamily: 'serif',
      edgeStyle: 'shadow',
      backgroundColorHex: 0x1A237E,
    );
    expect(updated, expected);
    expect(updated.hashCode, expected.hashCode);
    expect(updated == base, isFalse);
  });

  test('setVideoTrackDisabled sends disabled payload and queues pre-mount', () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);

    await engine.setVideoTrackDisabled(true);
    expect(recordedByView[1], isEmpty);

    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.setVideoTrackDisabled(false);

    final calls = recordedByView[1]!
        .where((c) => c.method == 'setVideoTrackDisabled')
        .map((c) => Map<String, dynamic>.from(c.arguments as Map))
        .toList(growable: false);
    expect(calls, [
      {'disabled': true},
      {'disabled': false},
    ]);
  });

  test('setEqualizerBands clamps 5-band gains and handles empty reset', () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.setEqualizerBands([18.0, -15.5, 3.0, double.nan, 4.5]);
    await engine.setEqualizerBands(const []);

    final calls = recordedByView[1]!
        .where((c) => c.method == 'setEqualizerBands')
        .map((c) => Map<String, dynamic>.from(c.arguments as Map))
        .toList(growable: false);
    expect(calls, [
      {
        'gainsDb': [12.0, -12.0, 3.0, 0.0, 4.5],
      },
      {
        'gainsDb': <double>[],
      },
    ]);
  });

  test('captureFrame returns PNG bytes and safely returns null on empty or error', () async {
    final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    var mode = 'bytes';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(scopedMethodChannel(1), (MethodCall call) async {
      recordedByView[1]!.add(call);
      if (call.method == 'captureFrame') {
        if (mode == 'bytes') return pngBytes;
        if (mode == 'null') return null;
        throw PlatformException(code: 'DRM_BLOCKED');
      }
      return null;
    });

    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    expect(await engine.captureFrame(), isNull);

    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    expect(await engine.captureFrame(), pngBytes);
    mode = 'null';
    expect(await engine.captureFrame(), isNull);
    mode = 'error';
    expect(await engine.captureFrame(), isNull);
  });

  test('setSubtitleStyle forwards fontFamily, edgeType, and ARGB backgroundColor', () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.setSubtitleStyle(
      const SubtitleStyleConfig(
        fontSize: 28.0,
        colorHex: 0xFFFFFFFF,
        backgroundOpacity: 0.5,
        outlineEnabled: true,
        bottomOffset: 20.0,
        fontFamily: 'serif',
        edgeStyle: 'shadow',
        backgroundColorHex: 0x1A237E,
      ),
    );
    await engine.setSubtitleStyle(
      const SubtitleStyleConfig(
        backgroundOpacity: 0.0,
        fontFamily: 'mono',
        edgeStyle: 'raised',
        backgroundColorHex: 0xFF112233,
      ),
    );

    final calls = recordedByView[1]!
        .where((c) => c.method == 'setSubtitleStyle')
        .map((c) => Map<String, dynamic>.from(c.arguments as Map))
        .toList(growable: false);
    expect(calls[0]['fontFamily'], 'serif');
    expect(calls[0]['edgeType'], 'shadow');
    expect(calls[0]['backgroundColor'], 0x801A237E);
    expect(calls[1]['fontFamily'], 'mono');
    expect(calls[1]['edgeType'], 'raised');
    expect(calls[1]['backgroundColor'], 0);
  });

  test('re-hydration replays cached videoTrackDisabled and equalizerBands before load', () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.load(
      const PlayerMediaSource(
        uri: 'https://cdn.example.com/hls/audio_eq/master.m3u8',
        streamType: 'hls',
        autoPlay: true,
      ),
    );
    await engine.setVideoTrackDisabled(true);
    await engine.setEqualizerBands(const [4.0, 2.0, 0.0, -1.5, 3.0]);

    engine.onPlatformViewCreated(2);
    await engine.flushForTesting();

    final calls2 = recordedByView[2]!;
    final methods2 = calls2.map((c) => c.method).toList();
    expect(methods2, contains('setVideoTrackDisabled'));
    expect(methods2, contains('setEqualizerBands'));
    expect(methods2, contains('load'));

    final loadIdx = methods2.indexOf('load');
    expect(methods2.indexOf('setVideoTrackDisabled'), lessThan(loadIdx));
    expect(methods2.indexOf('setEqualizerBands'), lessThan(loadIdx));

    final videoDisabledArgs = Map<String, dynamic>.from(
      calls2.singleWhere((c) => c.method == 'setVideoTrackDisabled').arguments as Map,
    );
    expect(videoDisabledArgs, {'disabled': true});

    final eqArgs = Map<String, dynamic>.from(
      calls2.singleWhere((c) => c.method == 'setEqualizerBands').arguments as Map,
    );
    expect(eqArgs, {
      'gainsDb': [4.0, 2.0, 0.0, -1.5, 3.0],
    });
  });

  test('re-hydration across multi-step PiP view recreations replays latest style, audio-only, EQ, and captures frame on active view',
      () async {
    final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]);
    registerViewChannels(3);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(scopedMethodChannel(3), (MethodCall call) async {
      recordedByView[3]!.add(call);
      if (call.method == 'captureFrame') return pngBytes;
      return null;
    });

    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.load(
      const PlayerMediaSource(
        uri: 'https://cdn.example.com/hls/pip/master.m3u8',
        streamType: 'hls',
        autoPlay: true,
      ),
    );
    await engine.setSubtitleStyle(
      const SubtitleStyleConfig(
        fontSize: 24.0,
        fontFamily: 'serif',
        edgeStyle: 'shadow',
        backgroundOpacity: 0.5,
        backgroundColorHex: 0x112233,
      ),
    );
    await engine.setVideoTrackDisabled(true);
    await engine.setEqualizerBands(const [5.0, 2.5, 0.0, -1.0, 3.0]);

    engine.onPlatformViewCreated(2);
    await engine.flushForTesting();

    expect(
      recordedByView[2]!
          .singleWhere((c) => c.method == 'setVideoTrackDisabled')
          .arguments,
      {'disabled': true},
    );

    await engine.setSubtitleStyle(
      const SubtitleStyleConfig(
        fontSize: 30.0,
        fontFamily: 'mono',
        edgeStyle: 'raised',
        backgroundOpacity: 0.75,
        backgroundColorHex: 0x000000,
      ),
    );
    await engine.setVideoTrackDisabled(false);
    await engine.setEqualizerBands(const [0.0, 0.0, 0.0, 0.0, 0.0]);

    engine.onPlatformViewCreated(3);
    await engine.flushForTesting();

    final calls3 = recordedByView[3]!;
    final styleArgs3 = Map<String, dynamic>.from(
      calls3.singleWhere((c) => c.method == 'setSubtitleStyle').arguments as Map,
    );
    expect(styleArgs3['fontSize'], 30.0);
    expect(styleArgs3['fontFamily'], 'mono');
    expect(styleArgs3['edgeType'], 'raised');
    expect(
      Map<String, dynamic>.from(
        calls3.singleWhere((c) => c.method == 'setVideoTrackDisabled').arguments
            as Map,
      ),
      {'disabled': false},
    );
    expect(
      Map<String, dynamic>.from(
        calls3.singleWhere((c) => c.method == 'setEqualizerBands').arguments
            as Map,
      ),
      {'gainsDb': [0.0, 0.0, 0.0, 0.0, 0.0]},
    );
    expect(await engine.captureFrame(), pngBytes);
  });

  test('re-hydration replays cached style, audio-only, and EQ even when view recreates before load',
      () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.setSubtitleStyle(
      const SubtitleStyleConfig(
        fontSize: 25.0,
        fontFamily: 'rounded',
        edgeStyle: 'outline',
        backgroundOpacity: 0.5,
        backgroundColorHex: 0x202020,
      ),
    );
    await engine.setVideoTrackDisabled(true);
    await engine.setEqualizerBands(const [3.5, 1.0, 0.0, -2.0, 2.5]);

    engine.onPlatformViewCreated(2);
    await engine.flushForTesting();

    final methods2 = recordedByView[2]!.map((c) => c.method).toList();
    expect(
      methods2,
      containsAll([
        'setSubtitleStyle',
        'setVideoTrackDisabled',
        'setEqualizerBands',
      ]),
    );
    expect(methods2, isNot(contains('load')));
  });

  test('re-hydration survives auxiliary command failure and still loads media',
      () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(scopedMethodChannel(2), (MethodCall call) async {
      recordedByView[2]!.add(call);
      if (call.method == 'setEqualizerBands') {
        throw PlatformException(code: 'EQ_UNAVAILABLE');
      }
      return null;
    });

    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.load(
      const PlayerMediaSource(
        uri: 'https://cdn.example.com/hls/resilient/master.m3u8',
        streamType: 'hls',
        autoPlay: true,
      ),
    );
    await engine.setSubtitleStyle(const SubtitleStyleConfig(fontSize: 26.0));
    await engine.setVideoTrackDisabled(true);
    await engine.setEqualizerBands(const [4.0, 2.0, 0.0, -1.5, 3.0]);

    engine.onPlatformViewCreated(2);
    await engine.flushForTesting();

    final methods2 = recordedByView[2]!.map((c) => c.method).toList();
    expect(methods2, contains('setSubtitleStyle'));
    expect(methods2, contains('setVideoTrackDisabled'));
    expect(methods2, contains('setEqualizerBands'));
    expect(methods2, contains('load'));
  });

  test('captureFrame returns null while video track is disabled and resumes after re-enabling',
      () async {
    final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(scopedMethodChannel(1), (MethodCall call) async {
      recordedByView[1]!.add(call);
      if (call.method == 'captureFrame') return pngBytes;
      return null;
    });

    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.setVideoTrackDisabled(true);
    expect(await engine.captureFrame(), isNull);
    expect(recordedByView[1]!.where((c) => c.method == 'captureFrame'), isEmpty);

    await engine.setVideoTrackDisabled(false);
    expect(await engine.captureFrame(), pngBytes);
    expect(recordedByView[1]!.where((c) => c.method == 'captureFrame'), hasLength(1));
  });

  test('captureFrame waits for in-flight re-hydration before invoking on recreated channel',
      () async {
    final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x01]);
    final loadGate = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(scopedMethodChannel(2), (MethodCall call) async {
      recordedByView[2]!.add(call);
      if (call.method == 'load') {
        await loadGate.future;
      }
      if (call.method == 'captureFrame') return pngBytes;
      return null;
    });

    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.load(
      const PlayerMediaSource(
        uri: 'https://cdn.example.com/hls/capture_wait/master.m3u8',
        streamType: 'hls',
        autoPlay: true,
      ),
    );

    engine.onPlatformViewCreated(2);
    final captureFuture = engine.captureFrame();
    await Future<void>.delayed(Duration.zero);
    expect(recordedByView[2]!.where((c) => c.method == 'captureFrame'), isEmpty);

    loadGate.complete();
    expect(await captureFuture, pngBytes);
    final methods2 = recordedByView[2]!.map((c) => c.method).toList();
    expect(methods2.indexOf('captureFrame'), greaterThan(methods2.indexOf('load')));
  });

  test('setSubtitleStyle sanitizes non-finite numeric fields safely', () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);
    engine.onPlatformViewCreated(1);
    await engine.flushForTesting();

    await engine.setSubtitleStyle(
      const SubtitleStyleConfig(
        fontSize: double.nan,
        backgroundOpacity: double.infinity,
        bottomOffset: double.negativeInfinity,
        backgroundColorHex: 0x1A237E,
      ),
    );

    final call =
        recordedByView[1]!.singleWhere((c) => c.method == 'setSubtitleStyle');
    final args = Map<String, dynamic>.from(call.arguments as Map);
    expect(args['fontSize'], 22.0);
    expect(args['backgroundOpacity'], 0.65);
    expect(args['bottomOffset'], 0.0);
    expect(args['backgroundColor'], 0xA61A237E);
  });
}

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/player/android_media3_player_engine.dart';
import 'package:movie_client_app/player/app_player_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel('com.movieplatform/media3_player');
  const eventChannel = MethodChannel('com.movieplatform/media3_player_events');

  late List<MethodCall> recordedCalls;

  setUp(() {
    recordedCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
      recordedCalls.add(call);
      return null;
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(eventChannel, (MethodCall call) async {
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(eventChannel, null);
  });

  test('load forwards title, subtitle, artworkUrl, and media parameters',
      () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);

    await engine.load(
      const PlayerMediaSource(
        uri: 'https://cdn.example.com/hls/ep1/master.m3u8',
        streamType: 'hls',
        headers: {'Authorization': 'Bearer token-123'},
        initialPosition: Duration(seconds: 45),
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

    final loadCall = recordedCalls.singleWhere((c) => c.method == 'load');
    final args = Map<String, dynamic>.from(loadCall.arguments as Map);
    expect(args['uri'], 'https://cdn.example.com/hls/ep1/master.m3u8');
    expect(args['streamType'], 'hls');
    expect(args['initialPositionMs'], 45000);
    expect(args['title'], 'Hành Trình Điện Ảnh');
    expect(args['subtitle'], 'Tập 1 · Khởi đầu');
    expect(args['artworkUrl'], 'https://cdn.example.com/posters/film.jpg');
    expect((args['subtitles'] as List).length, 1);
  });

  test('setAudioEnhancement sends exact mode and boostPercent payloads',
      () async {
    final engine = AndroidMedia3PlayerEngine();
    addTearDown(engine.dispose);

    await engine.setAudioEnhancement('normal');
    await engine.setAudioEnhancement('loudness');
    await engine.setAudioEnhancement('night');
    await engine.setAudioEnhancement('boost');
    await engine.setAudioEnhancement('unknown_mode');

    final calls = recordedCalls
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
        recordedCalls.singleWhere((c) => c.method == 'setSubtitleStyle');
    final args = Map<String, dynamic>.from(call.arguments as Map);
    expect(args['fontSize'], 26.0);
    expect(args['colorHex'], 0xFFEAB308);
    expect(args['backgroundOpacity'], 0.4);
    expect(args['outlineEnabled'], isFalse);
    expect(args['bottomOffset'], 48.0);
  });
}

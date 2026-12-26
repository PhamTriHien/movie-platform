import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_client_app/player/ai_dub_cue_scheduler.dart';
import 'package:movie_client_app/player/ai_dubbing_engine_io.dart';
import 'package:movie_client_app/player/ai_dubbing_models.dart';

class _RealLoopbackHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AiDubCueScheduler', () {
    test('computeMaxCueDuration handles unsorted and overlapping end times', () {
      expect(AiDubCueScheduler.computeMaxCueDuration(const []), 0.0);

      const cues = <AiDubCue>[
        AiDubCue(index: 0, startSeconds: 0.0, endSeconds: 12.5, text: 'Long narration'),
        AiDubCue(index: 1, startSeconds: 2.0, endSeconds: 4.0, text: 'Nested reply'),
        AiDubCue(index: 2, startSeconds: 5.0, endSeconds: 3.0, text: 'Invalid reversed'),
        AiDubCue(index: 3, startSeconds: 6.0, endSeconds: 9.0, text: 'Normal cue'),
      ];
      expect(AiDubCueScheduler.computeMaxCueDuration(cues), closeTo(12.5, 1e-6));
    });

    test('lowerBoundCueIndex never skips overlapping long cues', () {
      const cues = <AiDubCue>[
        AiDubCue(index: 0, startSeconds: 0.0, endSeconds: 2.0, text: 'Intro'),
        AiDubCue(index: 1, startSeconds: 3.0, endSeconds: 18.0, text: 'Long overlapping'),
        AiDubCue(index: 2, startSeconds: 4.0, endSeconds: 6.0, text: 'Short overlap A'),
        AiDubCue(index: 3, startSeconds: 7.0, endSeconds: 9.0, text: 'Short overlap B'),
        AiDubCue(index: 4, startSeconds: 20.0, endSeconds: 23.0, text: 'Later cue'),
      ];
      final maxDur = AiDubCueScheduler.computeMaxCueDuration(cues);
      expect(maxDur, closeTo(15.0, 1e-6));

      final idxAt14 = AiDubCueScheduler.lowerBoundCueIndex(
        cues,
        14.0,
        maxCueDurationSeconds: maxDur,
      );
      expect(idxAt14, lessThanOrEqualTo(1));

      final idxAt22 = AiDubCueScheduler.lowerBoundCueIndex(
        cues,
        22.0,
        maxCueDurationSeconds: maxDur,
      );
      expect(idxAt22, lessThanOrEqualTo(3));
    });

    test('findActiveCueIndex resolves overlapping cues, strict hits, lead-in, and tail-slack', () {
      const cues = <AiDubCue>[
        AiDubCue(index: 0, startSeconds: 1.0, endSeconds: 12.0, text: 'Long overlap'),
        AiDubCue(index: 1, startSeconds: 3.0, endSeconds: 5.0, text: 'Nested reply'),
        AiDubCue(index: 2, startSeconds: 12.0, endSeconds: 15.0, text: 'Back to back'),
        AiDubCue(index: 3, startSeconds: 16.0, endSeconds: 18.0, text: '   '),
        AiDubCue(index: 4, startSeconds: 20.0, endSeconds: 22.0, text: 'Final cue'),
      ];
      final maxDur = AiDubCueScheduler.computeMaxCueDuration(cues);

      // Lead-in before first cue (1.0 - 0.18 = 0.82)
      expect(
        AiDubCueScheduler.findActiveCueIndex(
          cues,
          0.5,
          maxCueDurationSeconds: maxDur,
        ),
        -1,
      );
      expect(
        AiDubCueScheduler.findActiveCueIndex(
          cues,
          0.85,
          maxCueDurationSeconds: maxDur,
        ),
        0,
      );

      // During overlap, once cue 0 is already spoken, eligible check finds cue 1
      expect(
        AiDubCueScheduler.findActiveCueIndex(
          cues,
          4.0,
          maxCueDurationSeconds: maxDur,
        ),
        0,
      );
      expect(
        AiDubCueScheduler.findActiveCueIndex(
          cues,
          4.0,
          maxCueDurationSeconds: maxDur,
          isEligible: (index, _) => index != 0,
        ),
        1,
      );

      // After nested cue 1 ends (5.0), long cue 0 is STILL active at 8.0
      expect(
        AiDubCueScheduler.findActiveCueIndex(
          cues,
          8.0,
          maxCueDurationSeconds: maxDur,
        ),
        0,
      );

      // Back-to-back cues: at 12.10 strict cue 2 wins over cue 0 tail-slack
      expect(
        AiDubCueScheduler.findActiveCueIndex(
          cues,
          12.10,
          maxCueDurationSeconds: maxDur,
        ),
        2,
      );

      // Blank cue 3 is skipped
      expect(
        AiDubCueScheduler.findActiveCueIndex(
          cues,
          17.0,
          maxCueDurationSeconds: maxDur,
        ),
        -1,
      );

      // Tail-slack after final cue (22.0 + 0.25 = 22.25)
      expect(
        AiDubCueScheduler.findActiveCueIndex(
          cues,
          22.20,
          maxCueDurationSeconds: maxDur,
        ),
        4,
      );
      expect(
        AiDubCueScheduler.findActiveCueIndex(
          cues,
          22.30,
          maxCueDurationSeconds: maxDur,
        ),
        -1,
      );
    });

    test('isCueStaleForPlayback guards against lagging behind cue end', () {
      const cue = AiDubCue(
        index: 0,
        startSeconds: 10.0,
        endSeconds: 13.0,
        text: 'Hello',
      );

      expect(AiDubCueScheduler.isCueStaleForPlayback(cue, 9.9), isFalse);
      expect(AiDubCueScheduler.isCueStaleForPlayback(cue, 12.5), isFalse);
      expect(AiDubCueScheduler.isCueStaleForPlayback(cue, 13.44), isFalse);
      expect(AiDubCueScheduler.isCueStaleForPlayback(cue, 13.46), isTrue);
      expect(
        AiDubCueScheduler.isCueStaleForPlayback(
          cue,
          13.80,
          maxLagPastEndSeconds: 1.0,
        ),
        isFalse,
      );
      expect(
        AiDubCueScheduler.isCueStaleForPlayback(cue, double.nan),
        isTrue,
      );
    });

    test('computeEffectiveDubRate scales with video speed, voice bias, user multiplier, and clamps', () {
      expect(
        AiDubCueScheduler.computeEffectiveDubRate(
          videoPlaybackSpeed: 1.0,
          voice: AiDubVoiceProfile.female,
        ),
        closeTo(1.0, 1e-6),
      );
      expect(
        AiDubCueScheduler.computeEffectiveDubRate(
          videoPlaybackSpeed: 1.5,
          voice: AiDubVoiceProfile.female,
        ),
        closeTo(1.5, 1e-6),
      );
      expect(
        AiDubCueScheduler.computeEffectiveDubRate(
          videoPlaybackSpeed: 1.5,
          voice: AiDubVoiceProfile.maleAction,
          userRateMultiplier: 1.25,
        ),
        closeTo(1.5 * 1.10 * 1.25, 1e-6),
      );
      // Clamped at upper bound
      expect(
        AiDubCueScheduler.computeEffectiveDubRate(
          videoPlaybackSpeed: 2.0,
          voice: AiDubVoiceProfile.narrator,
          userRateMultiplier: 1.5,
        ),
        closeTo(2.25, 1e-6),
      );
      // Clamped at lower bound
      expect(
        AiDubCueScheduler.computeEffectiveDubRate(
          videoPlaybackSpeed: 0.5,
          voice: AiDubVoiceProfile.femaleGentle,
        ),
        closeTo(0.75, 1e-6),
      );
    });

    test('selectPrefetchWindow returns upcoming non-empty cues up to count', () {
      const cues = <AiDubCue>[
        AiDubCue(index: 0, startSeconds: 0, endSeconds: 2, text: 'One'),
        AiDubCue(index: 1, startSeconds: 2, endSeconds: 4, text: '   '),
        AiDubCue(index: 2, startSeconds: 4, endSeconds: 6, text: 'Two'),
        AiDubCue(index: 3, startSeconds: 6, endSeconds: 8, text: 'Three'),
        AiDubCue(index: 4, startSeconds: 8, endSeconds: 10, text: 'Four'),
      ];

      final window = AiDubCueScheduler.selectPrefetchWindow(cues, 0, count: 3);
      expect(window.map((c) => c.text).toList(), ['One', 'Two', 'Three']);

      final afterZero = AiDubCueScheduler.selectPrefetchWindow(cues, 1, count: 2);
      expect(afterZero.map((c) => c.text).toList(), ['Two', 'Three']);

      final clampedStart = AiDubCueScheduler.selectPrefetchWindow(cues, -5, count: 2);
      expect(clampedStart.map((c) => c.text).toList(), ['One', 'Two']);

      expect(AiDubCueScheduler.selectPrefetchWindow(cues, 99, count: 3), isEmpty);
      expect(AiDubCueScheduler.selectPrefetchWindow(cues, 0, count: 0), isEmpty);
    });
  });

  group('Multi-Speaker AiDubCue & Voice Routing', () {
    test('AiDubCue.fromJson preserves backward compatibility and parses speaker metadata', () {
      final legacy = AiDubCue.fromJson(const {
        'index': 3,
        'startSeconds': 12.5,
        'endSeconds': 15.25,
        'text': 'Xin chào',
      });
      expect(legacy.index, 3);
      expect(legacy.startSeconds, 12.5);
      expect(legacy.endSeconds, 15.25);
      expect(legacy.text, 'Xin chào');
      expect(legacy.speakerId, isNull);
      expect(legacy.speakerName, isNull);
      expect(legacy.gender, isNull);
      expect(legacy.suggestedVoiceId, isNull);

      final backendFormat = AiDubCue.fromJson(const {
        'index': 4,
        'startSeconds': 16.0,
        'endSeconds': 19.0,
        'text': 'Đi thôi!',
        'speaker': 'spk_2',
        'speakerName': 'Minh',
        'gender': 'MALE',
        'suggestedVoice': 'male_action',
      });
      expect(backendFormat.speakerId, 'spk_2');
      expect(backendFormat.speakerName, 'Minh');
      expect(backendFormat.gender, 'male');
      expect(backendFormat.suggestedVoiceId, 'male_action');

      final canonicalFormat = AiDubCue.fromJson(const {
        'index': 5,
        'startSeconds': 20.0,
        'endSeconds': 22.0,
        'text': 'Cẩn thận!',
        'speakerId': 'spk_3',
        'suggestedVoiceId': 'female_story',
      });
      expect(canonicalFormat.speakerId, 'spk_3');
      expect(canonicalFormat.suggestedVoiceId, 'female_story');
    });

    test('AiDubVoiceProfile.fromId resolves canonical IDs and aliases', () {
      for (final profile in AiDubVoiceProfile.values) {
        expect(AiDubVoiceProfile.fromId(profile.id), profile);
      }
      expect(AiDubVoiceProfile.fromId('female_review'), AiDubVoiceProfile.narrator);
      expect(AiDubVoiceProfile.fromId('male_dramatic'), AiDubVoiceProfile.maleAction);
      expect(AiDubVoiceProfile.fromId('unknown_voice'), isNull);
      expect(AiDubVoiceProfile.fromId(null), isNull);
    });

    test('resolveVoiceForCue respects disabled mode, overrides, suggestedVoiceId, and deterministic gender mapping', () {
      const cue = AiDubCue(
        index: 0,
        startSeconds: 0.0,
        endSeconds: 3.0,
        text: 'Lời thoại',
        speakerId: 'spk_2',
        gender: 'male',
        suggestedVoiceId: 'male_youth',
      );

      // Multi-speaker off -> always fallback
      expect(
        resolveVoiceForCue(
          cue: cue,
          fallbackVoice: AiDubVoiceProfile.femaleGentle,
          multiSpeakerEnabled: false,
          speakerOverrides: const {'spk_2': AiDubVoiceProfile.maleAction},
        ),
        AiDubVoiceProfile.femaleGentle,
      );

      // Speaker override beats suggestedVoiceId
      expect(
        resolveVoiceForCue(
          cue: cue,
          fallbackVoice: AiDubVoiceProfile.female,
          multiSpeakerEnabled: true,
          speakerOverrides: const {'spk_2': AiDubVoiceProfile.maleNarrator},
        ),
        AiDubVoiceProfile.maleNarrator,
      );

      // Suggested voice used when no override matches
      expect(
        resolveVoiceForCue(
          cue: cue,
          fallbackVoice: AiDubVoiceProfile.female,
          multiSpeakerEnabled: true,
        ),
        AiDubVoiceProfile.maleYouth,
      );

      // Deterministic mapping by speakerId + gender without suggestedVoiceId
      final male1 = resolveVoiceForCue(
        cue: const AiDubCue(
          index: 0,
          startSeconds: 0,
          endSeconds: 2,
          text: 'A',
          speakerId: 'spk_1',
          gender: 'male',
        ),
        fallbackVoice: AiDubVoiceProfile.female,
        multiSpeakerEnabled: true,
      );
      final male2 = resolveVoiceForCue(
        cue: const AiDubCue(
          index: 1,
          startSeconds: 2,
          endSeconds: 4,
          text: 'B',
          speakerId: 'spk_2',
          gender: 'male',
        ),
        fallbackVoice: AiDubVoiceProfile.female,
        multiSpeakerEnabled: true,
      );
      expect(male1, isNot(equals(male2)));
      expect(
        {
          AiDubVoiceProfile.male,
          AiDubVoiceProfile.maleNarrator,
          AiDubVoiceProfile.maleYouth,
          AiDubVoiceProfile.maleAction,
        },
        containsAll([male1, male2]),
      );

      // Unknown speaker metadata falls back cleanly
      expect(
        resolveVoiceForCue(
          cue: const AiDubCue(index: 2, startSeconds: 4, endSeconds: 6, text: 'C'),
          fallbackVoice: AiDubVoiceProfile.femaleStory,
          multiSpeakerEnabled: true,
        ),
        AiDubVoiceProfile.femaleStory,
      );
    });

    test('displaySpeakerLabel formats speakerName and spk_N labels cleanly', () {
      expect(
        displaySpeakerLabel(
          const AiDubCue(
            index: 0,
            startSeconds: 0,
            endSeconds: 1,
            text: 'A',
            speakerId: 'spk_1',
            speakerName: 'Lan',
          ),
        ),
        'Lan',
      );
      expect(
        displaySpeakerLabel(
          const AiDubCue(
            index: 1,
            startSeconds: 1,
            endSeconds: 2,
            text: 'B',
            speakerId: 'spk_3',
          ),
        ),
        'Nhân vật 3',
      );
      expect(
        displaySpeakerLabel(
          const AiDubCue(index: 2, startSeconds: 2, endSeconds: 3, text: 'C'),
        ),
        '',
      );
    });
  });

  group('IoAiDubbingEngine prefetch cancellation & Android pause/resume', () {
    const androidDubChannel = MethodChannel('com.movieplatform/android_dub_audio');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(androidDubChannel, null);
    });

    test('cancelPrefetches stops retries and prevents cache pollution while preserving promoted fetches', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final cancelledGate = Completer<void>();
      final cancelledHit = Completer<void>();
      final promotedGate = Completer<void>();
      final promotedHit = Completer<void>();
      var cancelledRequestCount = 0;
      var promotedRequestCount = 0;

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/cancelled.mp3') {
          cancelledRequestCount += 1;
          if (!cancelledHit.isCompleted) cancelledHit.complete();
          await cancelledGate.future;
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.set('content-type', 'audio/mpeg')
            ..add(const <int>[0x49, 0x44, 0x33, 0x03, 0x00, 0x00]);
          await req.response.close();
          return;
        }
        if (req.uri.path == '/promoted.mp3') {
          promotedRequestCount += 1;
          if (!promotedHit.isCompleted) promotedHit.complete();
          await promotedGate.future;
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.set('content-type', 'audio/mpeg')
            ..add(const <int>[0x49, 0x44, 0x33, 0x03, 0x00, 0x01]);
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final recordedMethods = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(androidDubChannel, (MethodCall call) async {
        recordedMethods.add(call.method);
        return true;
      });

      final engine = IoAiDubbingEngine(useAndroidNativeChannelOverride: true);
      addTearDown(engine.dispose);

      final cancelledUrl = 'http://127.0.0.1:${server.port}/cancelled.mp3';
      final promotedUrl = 'http://127.0.0.1:${server.port}/promoted.mp3';

      // Start both prefetches
      engine.prefetchUrl(cancelledUrl);
      engine.prefetchUrl(promotedUrl);
      await Future.wait([cancelledHit.future, promotedHit.future]);

      // Promote promotedUrl to active playback BEFORE cancelling prefetches
      final playFuture = engine.playUrl(
        promotedUrl,
        rate: 1.0,
        preservePitch: true,
        volume: 0.9,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Cancel prefetches while both requests are still in flight
      engine.cancelPrefetches();

      // Release server responses
      cancelledGate.complete();
      promotedGate.complete();
      await playFuture;
      await Future<void>.delayed(const Duration(milliseconds: 400));

      // Cancelled prefetch must NOT retry and must NOT have polluted cache
      expect(cancelledRequestCount, 1);
      // Promoted prefetch completed cleanly and triggered playFile without refetching
      expect(promotedRequestCount, 1);
      expect(recordedMethods, contains('playFile'));
      }, _RealLoopbackHttpOverrides());
    });

    test('Android pause invokes native pause (not stop) and resume invokes native resume without dropping cue', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.set('content-type', 'audio/mpeg')
          ..add(const <int>[0x49, 0x44, 0x33, 0x03, 0x00, 0x02]);
        await req.response.close();
      });

      final calls = <String>[];
      var resumeReturnValue = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(androidDubChannel, (MethodCall call) async {
        calls.add(call.method);
        if (call.method == 'pause') return true;
        if (call.method == 'resume') return resumeReturnValue;
        return null;
      });

      final engine = IoAiDubbingEngine(useAndroidNativeChannelOverride: true);
      addTearDown(engine.dispose);

      var completedCount = 0;
      await engine.playUrl(
        'http://127.0.0.1:${server.port}/cue.mp3',
        rate: 1.0,
        preservePitch: true,
        volume: 1.0,
        onCompleted: () => completedCount += 1,
      );

      await engine.pause();
      expect(calls, contains('pause'));
      expect(calls, isNot(contains('stop')));
      expect(completedCount, 0);

      await engine.resume();
      expect(calls.where((m) => m == 'resume').length, 1);
      expect(completedCount, 0);

      // If native resume fails (returns false), engine falls back cleanly to completing the cue
      resumeReturnValue = false;
      await engine.pause();
      await engine.resume();
      expect(completedCount, 1);
      }, _RealLoopbackHttpOverrides());
    });

    test('Android singleton channel owner guard prevents Watch dispose from killing Shorts dubbing', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.set('content-type', 'audio/mpeg')
            ..add(const <int>[0x49, 0x44, 0x33, 0x03, 0x00, 0x03]);
          await req.response.close();
        });

        final nativeMethods = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(androidDubChannel, (MethodCall call) async {
          nativeMethods.add(call.method);
          return true;
        });

        final watchEngine =
            IoAiDubbingEngine(useAndroidNativeChannelOverride: true);
        final shortsEngine =
            IoAiDubbingEngine(useAndroidNativeChannelOverride: true);
        addTearDown(() async {
          await watchEngine.dispose();
          await shortsEngine.dispose();
        });

        await watchEngine.playUrl(
          'http://127.0.0.1:${server.port}/watch.mp3',
          rate: 1.0,
          preservePitch: true,
          volume: 0.8,
        );

        var shortsCompleted = 0;
        await shortsEngine.playUrl(
          'http://127.0.0.1:${server.port}/shorts.mp3',
          rate: 1.0,
          preservePitch: true,
          volume: 0.9,
          onCompleted: () => shortsCompleted += 1,
        );

        // Watch dispose MUST NOT invoke native 'dispose' or clear Shorts's callback handler.
        await watchEngine.dispose();
        expect(nativeMethods, isNot(contains('dispose')));

        final completedEnvelope = const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onPlaybackState', {'state': 'completed'}),
        );
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
          androidDubChannel.name,
          completedEnvelope,
          (_) {},
        );
        expect(shortsCompleted, 1);

        // Shorts is the active owner, so its dispose DOES release native resources.
        await shortsEngine.dispose();
        expect(nativeMethods.where((m) => m == 'dispose').length, 1);
      }, _RealLoopbackHttpOverrides());
    });

    test('Android pause during in-flight playFile pauses immediately once playFile completes', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.set('content-type', 'audio/mpeg')
            ..add(const <int>[0x49, 0x44, 0x33, 0x03, 0x00, 0x04]);
          await req.response.close();
        });

        final playFileEntered = Completer<void>();
        final playFileGate = Completer<void>();
        final nativeSequence = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(androidDubChannel, (MethodCall call) async {
          nativeSequence.add(call.method);
          if (call.method == 'playFile') {
            if (!playFileEntered.isCompleted) playFileEntered.complete();
            await playFileGate.future;
            return null;
          }
          if (call.method == 'pause') return true;
          return null;
        });

        final engine = IoAiDubbingEngine(useAndroidNativeChannelOverride: true);
        addTearDown(engine.dispose);

        final playFuture = engine.playUrl(
          'http://127.0.0.1:${server.port}/race.mp3',
          rate: 1.0,
          preservePitch: true,
          volume: 1.0,
        );
        await playFileEntered.future;

        // Pause fires while playFile is still awaiting platform completion.
        await engine.pause();
        playFileGate.complete();
        await playFuture;

        // Post-await guard must issue a native pause after playFile finishes.
        expect(nativeSequence.first, 'playFile');
        expect(nativeSequence.last, 'pause');
        expect(nativeSequence.where((m) => m == 'pause').length, greaterThanOrEqualTo(2));
      }, _RealLoopbackHttpOverrides());
    });
  });
}

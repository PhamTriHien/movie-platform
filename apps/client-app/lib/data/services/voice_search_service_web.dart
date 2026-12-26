import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

@JS()
extension type _JsSpeechRecognition._(JSObject _) implements JSObject {
  external set lang(String value);
  external set interimResults(bool value);
  external set continuous(bool value);
  external set maxAlternatives(int value);
  external set onresult(JSFunction? handler);
  external set onerror(JSFunction? handler);
  external set onend(JSFunction? handler);
  external void start();
  external void stop();
  external void abort();
}

class VoiceSearchService {
  VoiceSearchService();

  _JsSpeechRecognition? _activeRecognition;
  Completer<String?>? _activeCompleter;
  Timer? _timeoutTimer;

  JSFunction? _resolveConstructor() {
    try {
      final win = web.window as JSObject;
      final standard = win.getProperty<JSAny?>('SpeechRecognition'.toJS);
      if (standard != null && standard.isA<JSFunction>()) {
        return standard as JSFunction;
      }
      final webkit = win.getProperty<JSAny?>('webkitSpeechRecognition'.toJS);
      if (webkit != null && webkit.isA<JSFunction>()) {
        return webkit as JSFunction;
      }
    } catch (_) {}
    return null;
  }

  String? _extractTranscript(JSAny? rawEvent) {
    if (rawEvent == null || !rawEvent.isA<JSObject>()) return null;
    try {
      final event = rawEvent as JSObject;
      final results = event.getProperty<JSAny?>('results'.toJS);
      if (results == null || !results.isA<JSObject>()) return null;
      final firstResult = (results as JSObject).getProperty<JSAny?>(0.toJS);
      if (firstResult == null || !firstResult.isA<JSObject>()) return null;
      final firstAlt = (firstResult as JSObject).getProperty<JSAny?>(0.toJS);
      if (firstAlt == null || !firstAlt.isA<JSObject>()) return null;
      final transcript =
          (firstAlt as JSObject).getProperty<JSAny?>('transcript'.toJS);
      if (transcript != null && transcript.isA<JSString>()) {
        final trimmed = (transcript as JSString).toDart.trim();
        return trimmed.isNotEmpty ? trimmed : null;
      }
    } catch (_) {}
    return null;
  }

  Future<bool> isAvailable() async {
    return _resolveConstructor() != null;
  }

  Future<String?> listenOnce({
    String language = 'vi-VN',
    String prompt = 'Nói tên phim bạn muốn tìm',
  }) async {
    final ctor = _resolveConstructor();
    if (ctor == null) return null;

    cancel();

    final completer = Completer<String?>();
    _activeCompleter = completer;

    try {
      final recognition = ctor.callAsConstructor<_JsSpeechRecognition>();
      _activeRecognition = recognition;
      recognition.lang = language.trim().isNotEmpty ? language.trim() : 'vi-VN';
      recognition.interimResults = false;
      recognition.continuous = false;
      recognition.maxAlternatives = 1;

      String? captured;

      void finish([String? result]) {
        _timeoutTimer?.cancel();
        _timeoutTimer = null;
        if (identical(_activeRecognition, recognition)) {
          _activeRecognition = null;
        }
        try {
          recognition.onresult = null;
          recognition.onerror = null;
          recognition.onend = null;
        } catch (_) {}
        if (!completer.isCompleted) {
          completer.complete(result);
        }
        if (identical(_activeCompleter, completer)) {
          _activeCompleter = null;
        }
      }

      recognition.onresult = ((JSAny? event) {
        final text = _extractTranscript(event);
        if (text != null) {
          captured = text;
        }
        finish(captured);
      }).toJS;

      recognition.onerror = ((JSAny? _) {
        finish(captured);
      }).toJS;

      recognition.onend = ((JSAny? _) {
        finish(captured);
      }).toJS;

      _timeoutTimer = Timer(const Duration(seconds: 12), () {
        try {
          recognition.stop();
        } catch (_) {}
        finish(captured);
      });

      recognition.start();
    } catch (_) {
      cancel();
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    }

    return completer.future;
  }

  void cancel() {
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    final recognition = _activeRecognition;
    _activeRecognition = null;
    if (recognition != null) {
      try {
        recognition.onresult = null;
        recognition.onerror = null;
        recognition.onend = null;
        recognition.abort();
      } catch (_) {}
    }
    final completer = _activeCompleter;
    _activeCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(null);
    }
  }
}

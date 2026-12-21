import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

import 'trailer_url_helper.dart';

const String _modalElementId = 'mp-trailer-modal-overlay';

@JS('Hls')
external JSFunction? get _hlsConstructor;

@JS('Hls.isSupported')
external bool _hlsIsSupported();

Future<void> showInlineTrailerDialog(
  BuildContext context, {
  required String trailerUrl,
  required String title,
  String? apiBaseUrl,
}) async {
  final trimmed = trailerUrl.trim();
  final resolved = resolveTrailerMediaSource(trimmed);
  if (resolved == null) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Trailer chưa hỗ trợ phát trực tiếp trong ứng dụng.'),
        ),
      );
    }
    return;
  }

  final body = web.document.body;
  if (body == null) return;

  web.document.getElementById(_modalElementId)?.remove();

  final completer = Completer<void>();
  final displayTitle =
      title.trim().isNotEmpty ? 'Trailer: ${title.trim()}' : 'Trailer';

  final overlay = web.document.createElement('div') as web.HTMLDivElement
    ..id = _modalElementId
    ..setAttribute('role', 'dialog')
    ..setAttribute('aria-modal', 'true');
  final reduceMotion =
      web.window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  overlay.style.cssText =
      'position:fixed;inset:0;z-index:2147483647;background:rgba(0,0,0,0.78);'
      'backdrop-filter:blur(4px);display:flex;align-items:center;'
      'justify-content:center;padding:24px;box-sizing:border-box;'
      '${reduceMotion ? '' : 'opacity:0;transition:opacity 200ms cubic-bezier(0.22,1,0.36,1);'}';

  final card = web.document.createElement('div') as web.HTMLDivElement;
  card.style.cssText =
      'width:100%;max-width:860px;max-height:calc(100vh - 48px);'
      'background:#131724;border:1px solid rgba(255,255,255,0.08);'
      'border-radius:16px;overflow:hidden;box-shadow:0 24px 64px rgba(0,0,0,0.65);'
      'display:flex;flex-direction:column;color:#F8FAFC;'
      'font-family:system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;'
      '${reduceMotion ? '' : 'opacity:0;transform:scale(0.96);transition:opacity 200ms cubic-bezier(0.22,1,0.36,1),transform 200ms cubic-bezier(0.22,1,0.36,1);'}';

  final header = web.document.createElement('div') as web.HTMLDivElement;
  header.style.cssText =
      'display:flex;align-items:center;gap:10px;padding:12px 16px;'
      'border-bottom:1px solid rgba(255,255,255,0.08);flex-shrink:0;';

  final badge = web.document.createElement('span') as web.HTMLSpanElement
    ..textContent = '▶';
  badge.style.cssText =
      'display:inline-flex;align-items:center;justify-content:center;'
      'width:24px;height:20px;border-radius:5px;border:1.5px solid #EAB308;'
      'color:#EAB308;font-size:10px;line-height:1;flex-shrink:0;';

  final titleEl = web.document.createElement('span') as web.HTMLSpanElement
    ..textContent = displayTitle;
  titleEl.style.cssText =
      'flex:1;min-width:0;font-size:16px;font-weight:700;'
      'white-space:nowrap;overflow:hidden;text-overflow:ellipsis;';

  final closeBtn = web.document.createElement('button') as web.HTMLButtonElement
    ..type = 'button'
    ..textContent = '✕'
    ..title = 'Đóng'
    ..setAttribute('aria-label', 'Đóng');
  closeBtn.style.cssText =
      'background:transparent;color:#F8FAFC;border:none;cursor:pointer;'
      'font-size:18px;line-height:1;padding:6px 10px;border-radius:8px;'
      'flex-shrink:0;';

  header.appendChild(badge);
  header.appendChild(titleEl);
  header.appendChild(closeBtn);

  final videoBox = web.document.createElement('div') as web.HTMLDivElement;
  videoBox.style.cssText =
      'width:100%;aspect-ratio:16 / 9;max-height:calc(100vh - 120px);'
      'background:#000000;position:relative;';

  web.HTMLIFrameElement? iframeElement;
  web.HTMLVideoElement? videoElement;
  JSObject? hlsInstance;

  if (resolved.kind == TrailerMediaKind.embed) {
    final iframe = web.document.createElement('iframe') as web.HTMLIFrameElement
      ..src = resolved.playableUrl
      ..allow =
          'accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share; fullscreen'
      ..allowFullscreen = true
      ..setAttribute('referrerpolicy', 'strict-origin-when-cross-origin');
    iframe.style.cssText = 'width:100%;height:100%;border:none;display:block;';
    iframeElement = iframe;
    videoBox.appendChild(iframe);
  } else {
    final video = web.document.createElement('video') as web.HTMLVideoElement
      ..controls = true
      ..autoplay = true
      ..playsInline = true
      ..preload = 'metadata';
    video.style.cssText =
        'width:100%;height:100%;background:#000000;display:block;object-fit:contain;';
    videoElement = video;
    videoBox.appendChild(video);

    final useHlsJs = resolved.streamType == 'hls' &&
        _hlsConstructor != null &&
        _hlsIsSupported();
    if (useHlsJs) {
      final config = <String, Object?>{
        'enableWorker': true,
        'lowLatencyMode': false,
      }.jsify();
      final hls = _hlsConstructor!.callAsConstructor<JSObject>(config);
      hlsInstance = hls;

      final eventsObj = _hlsConstructor!.getProperty('Events'.toJS) as JSObject?;
      final manifestEvent =
          (eventsObj?.getProperty('MANIFEST_PARSED'.toJS) as JSString?)?.toDart ??
              'hlsManifestParsed';
      void onManifestParsed(JSAny? _, JSAny? _) {
        unawaited(video.play().toDart.catchError((_) => null));
      }

      hls.callMethod('on'.toJS, manifestEvent.toJS, onManifestParsed.toJS);
      hls.callMethod('loadSource'.toJS, resolved.playableUrl.toJS);
      hls.callMethod('attachMedia'.toJS, video);
    } else {
      video.src = resolved.playableUrl;
      unawaited(video.play().toDart.catchError((_) => null));
    }
  }

  card.appendChild(header);
  card.appendChild(videoBox);
  overlay.appendChild(card);

  var closed = false;
  late final JSFunction onOverlayClick;
  late final JSFunction onCloseClick;
  late final JSFunction onKeyDown;
  late final JSFunction onPopState;

  void closeModal() {
    if (closed) return;
    closed = true;
    overlay.removeEventListener('click', onOverlayClick);
    closeBtn.removeEventListener('click', onCloseClick);
    web.window.removeEventListener('keydown', onKeyDown);
    web.window.removeEventListener('popstate', onPopState);
    if (hlsInstance != null) {
      try {
        hlsInstance.callMethod('destroy'.toJS);
      } catch (_) {}
    }
    if (videoElement != null) {
      try {
        videoElement.pause();
        videoElement.removeAttribute('src');
        videoElement.load();
        videoElement.remove();
      } catch (_) {}
    }
    if (iframeElement != null) {
      try {
        iframeElement.src = 'about:blank';
        iframeElement.remove();
      } catch (_) {}
    }
    try {
      overlay.remove();
    } catch (_) {}
    if (!completer.isCompleted) {
      completer.complete();
    }
  }

  onOverlayClick = ((web.Event event) {
    if (event.target == overlay) {
      closeModal();
    }
  }).toJS;
  onCloseClick = ((web.Event _) {
    closeModal();
  }).toJS;
  onKeyDown = ((web.Event event) {
    final keyEvent = event as web.KeyboardEvent;
    if (keyEvent.key == 'Escape' ||
        keyEvent.key == 'GoBack' ||
        keyEvent.key == 'BrowserBack') {
      event.preventDefault();
      closeModal();
      return;
    }
    if (videoElement != null &&
        (keyEvent.code == 'Space' || keyEvent.key == 'MediaPlayPause')) {
      event.preventDefault();
      if (videoElement.paused) {
        unawaited(videoElement.play().toDart.catchError((_) => null));
      } else {
        videoElement.pause();
      }
    }
  }).toJS;
  onPopState = ((web.Event _) {
    closeModal();
  }).toJS;

  overlay.addEventListener('click', onOverlayClick);
  closeBtn.addEventListener('click', onCloseClick);
  web.window.addEventListener('keydown', onKeyDown);
  web.window.addEventListener('popstate', onPopState);

  body.appendChild(overlay);
  if (!reduceMotion) {
    web.window.requestAnimationFrame(
      ((JSNumber _) {
        overlay.style.opacity = '1';
        card.style.opacity = '1';
        card.style.transform = 'scale(1)';
      }).toJS,
    );
  }
  closeBtn.focus();

  await completer.future;
}

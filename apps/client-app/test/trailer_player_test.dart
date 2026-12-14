import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_client_app/ui/core/trailer_player_dialog.dart';

void main() {
  group('Trailer URL resolution & navigation safety', () {
    test('extracts YouTube IDs across watch, short, shorts, and embed formats', () {
      expect(
        extractYouTubeVideoId('https://www.youtube.com/watch?v=oQwCYDTFvBI'),
        'oQwCYDTFvBI',
      );
      expect(
        extractYouTubeVideoId('https://youtu.be/dQw4w9WgXcQ?t=15'),
        'dQw4w9WgXcQ',
      );
      expect(
        extractYouTubeVideoId('https://www.youtube.com/shorts/AbCdEf12345'),
        'AbCdEf12345',
      );
      expect(
        extractYouTubeVideoId(
          'https://www.youtube-nocookie.com/embed/oQwCYDTFvBI',
        ),
        'oQwCYDTFvBI',
      );
      expect(extractYouTubeVideoId('javascript:alert(1)'), isNull);
    });

    test('resolves YouTube, Vimeo, Dailymotion, and generic HTTPS embeds', () {
      expect(
        resolveTrailerEmbedUrl('https://www.youtube.com/watch?v=oQwCYDTFvBI'),
        'https://www.youtube-nocookie.com/embed/oQwCYDTFvBI?autoplay=1&rel=0&playsinline=1&modestbranding=1',
      );
      expect(
        resolveTrailerEmbedUrl('https://vimeo.com/76979871'),
        'https://player.vimeo.com/video/76979871?autoplay=1&dnt=1',
      );
      expect(
        resolveTrailerEmbedUrl('https://www.dailymotion.com/video/x8abcde_clip'),
        'https://geo.dailymotion.com/player.html?video=x8abcde',
      );
      expect(
        resolveTrailerEmbedUrl('https://dai.ly/x8abcde'),
        'https://geo.dailymotion.com/player.html?video=x8abcde',
      );
      expect(
        resolveTrailerEmbedUrl('https://cdn.example.com/player/embed/123'),
        'https://cdn.example.com/player/embed/123',
      );
      expect(
        resolveTrailerEmbedUrl('https://example.com/watch?v=123'),
        isNull,
      );
    });

    test('distinguishes direct video trailers, embeds, and invalid URLs', () {
      final mp4 = resolveTrailerMediaSource(
        'https://cdn.example.com/trailers/sample.mp4?token=abc',
      );
      expect(mp4, isNotNull);
      expect(mp4!.kind, TrailerMediaKind.directVideo);
      expect(mp4.streamType, 'mp4');

      final hls = resolveTrailerMediaSource(
        'https://stream.example.com/trailer/master.m3u8',
      );
      expect(hls, isNotNull);
      expect(hls!.kind, TrailerMediaKind.directVideo);
      expect(hls.streamType, 'hls');

      final yt = resolveTrailerMediaSource('https://youtu.be/oQwCYDTFvBI');
      expect(yt, isNotNull);
      expect(yt!.kind, TrailerMediaKind.embed);
      expect(yt.streamType, 'embed');

      expect(resolveTrailerMediaSource('https://example.com/page'), isNull);
      expect(resolveTrailerMediaSource('ftp://example.com/trailer.mp4'), isNull);
    });

    test('builds /v1/catalog/trailer-embed URI and enforces in-app navigation', () {
      final embedPageUri = buildTrailerEmbedPageUri(
        trailerUrl: 'https://www.youtube.com/watch?v=oQwCYDTFvBI',
        apiBaseUrl: 'http://localhost:4000/',
      );
      expect(embedPageUri, isNotNull);
      expect(embedPageUri!.scheme, 'http');
      expect(embedPageUri.host, 'localhost');
      expect(embedPageUri.port, 4000);
      expect(embedPageUri.path, '/v1/catalog/trailer-embed');
      expect(
        embedPageUri.queryParameters['url'],
        'https://www.youtube.com/watch?v=oQwCYDTFvBI',
      );

      final embedTarget = Uri.parse(
        'https://www.youtube-nocookie.com/embed/oQwCYDTFvBI?autoplay=1',
      );

      expect(
        isAllowedTrailerNavigationUri(
          embedPageUri,
          initialEmbedPageUri: embedPageUri,
          embedTargetUri: embedTarget,
        ),
        isTrue,
      );
      expect(
        isAllowedTrailerNavigationUri(
          embedTarget,
          initialEmbedPageUri: embedPageUri,
          embedTargetUri: embedTarget,
        ),
        isTrue,
      );
      expect(
        isAllowedTrailerNavigationUri(
          Uri.parse('about:blank'),
          initialEmbedPageUri: embedPageUri,
          embedTargetUri: embedTarget,
        ),
        isTrue,
      );

      expect(
        isAllowedTrailerNavigationUri(
          Uri.parse('https://www.youtube.com/watch?v=oQwCYDTFvBI'),
          initialEmbedPageUri: embedPageUri,
          embedTargetUri: embedTarget,
        ),
        isFalse,
      );
      expect(
        isAllowedTrailerNavigationUri(
          Uri.parse('https://youtu.be/oQwCYDTFvBI'),
          initialEmbedPageUri: embedPageUri,
          embedTargetUri: embedTarget,
        ),
        isFalse,
      );
      expect(
        isAllowedTrailerNavigationUri(
          Uri.parse('https://m.youtube.com/watch?v=oQwCYDTFvBI'),
          initialEmbedPageUri: embedPageUri,
          embedTargetUri: embedTarget,
        ),
        isFalse,
      );
      expect(
        isAllowedTrailerNavigationUri(
          Uri.parse('https://external-ad.example.com/click'),
          initialEmbedPageUri: embedPageUri,
          embedTargetUri: embedTarget,
        ),
        isFalse,
      );
    });
  });

  group('showInlineTrailerDialog (IO widget)', () {
    testWidgets('shows snackbar for unsupported URL without external redirect', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showInlineTrailerDialog(
                    context,
                    trailerUrl: 'https://example.com/unsupported-page',
                    title: 'Phim Thử Nghiệm',
                  );
                },
                child: const Text('Mở trailer'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Mở trailer'));
      await tester.pump();

      expect(find.byType(Dialog), findsNothing);
      expect(
        find.text('Trailer chưa hỗ trợ phát trực tiếp trong ứng dụng.'),
        findsOneWidget,
      );
    });

    testWidgets(
      'opens in-app trailer dialog without external link button and closes cleanly',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    showInlineTrailerDialog(
                      context,
                      trailerUrl: 'https://www.youtube.com/watch?v=oQwCYDTFvBI',
                      title: 'Hành Trình Bất Tận',
                      apiBaseUrl: 'http://localhost:4000',
                    );
                  },
                  child: const Text('Xem trailer'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Xem trailer'));
        await tester.pumpAndSettle();

        expect(find.byType(Dialog), findsOneWidget);
        expect(find.text('Trailer: Hành Trình Bất Tận'), findsOneWidget);
        expect(find.text('Mở trên YouTube'), findsNothing);
        expect(find.byTooltip('Đóng'), findsOneWidget);

        await tester.tap(find.byTooltip('Đóng'));
        await tester.pumpAndSettle();

        expect(find.byType(Dialog), findsNothing);
      },
    );
  });
}

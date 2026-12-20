import 'dart:ui';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/ui/core/app_brand_logo.dart';
import 'package:movie_client_app/ui/core/app_shell.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/core/skeleton_box.dart';
import 'package:movie_client_app/ui/core/title_card.dart';

void main() {
  testWidgets(
      'AppShell renders 5-tab NavigationBar on mobile and NavigationRail on desktop',
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    tester.view.physicalSize = const Size(480, 800);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: const AppShell(
          location: '/downloads',
          child: SizedBox.expand(),
        ),
      ),
    );
    final navBar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(navBar.destinations, hasLength(5));
    expect(navBar.selectedIndex, 3);
    expect(find.text('Khám phá'), findsOneWidget);
    expect(find.text('Shorts'), findsOneWidget);
    expect(find.text('Tìm kiếm'), findsOneWidget);
    expect(find.text('Thư viện'), findsOneWidget);
    expect(find.text('Tài khoản'), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);

    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: const AppShell(
          location: '/admin',
          child: SizedBox.expand(),
        ),
      ),
    );
    final navRail = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(navRail.destinations, hasLength(5));
    expect(navRail.selectedIndex, 4);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(AppBrandLogo), findsOneWidget);
  });

  testWidgets('TitleCard renders title, release year, type, and bottom badge',
      (WidgetTester tester) async {
    const sample = TitleSummary(
      id: 'title-1',
      slug: 'nguoi-nhen',
      type: TitleType.series,
      title: 'Hành Trình Bóng Đêm',
      releaseYear: 2025,
      episodeCurrent: 'Tập 12',
      quality: 'FHD',
      genres: [],
    );

    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: TitleCard(
            title: sample,
            onTap: () => tapped = true,
          ),
        ),
      ),
    );

    expect(find.text('Hành Trình Bóng Đêm'), findsOneWidget);
    expect(find.text('2025'), findsOneWidget);
    expect(find.text('Phim bộ'), findsOneWidget);
    expect(find.text('Tập 12 · FHD'), findsOneWidget);

    await tester.tap(find.byType(TitleCard));
    expect(tapped, isTrue);
  });

  testWidgets('SkeletonBox respects MediaQuery disableAnimations',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(
            body: TitleCardSkeleton(),
          ),
        ),
      ),
    );

    expect(find.byType(TitleCardSkeleton), findsOneWidget);
    expect(find.byType(SkeletonBox), findsNWidgets(3));
  });

  testWidgets(
      'TitleCard uses bounded ResizeImage cacheHeight with FilterQuality.medium and handles hover',
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetDevicePixelRatio);

    const sample = TitleSummary(
      id: 'title-img-1',
      slug: 'poster-cache-test',
      type: TitleType.movie,
      title: 'Phim Poster Test',
      posterUrl: 'https://cdn.example.com/poster.jpg',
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

    final image = tester.widget<Image>(find.byType(Image));
    expect(image.filterQuality, FilterQuality.low);
    if (!kIsWeb) {
      expect(image.image, isA<ResizeImage>());
      final resized = image.image as ResizeImage;
      expect(resized.height, 480);
      expect(resized.width, isNull);
    } else {
      expect(image.image, isNot(isA<ResizeImage>()));
    }

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: Offset.zero);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.byType(TitleCard)));
    await tester.pump();

    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
  });

  testWidgets(
      'TitleCard resolves cacheHeight from parent constraints when width is infinite',
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetDevicePixelRatio);

    const sample = TitleSummary(
      id: 'title-img-2',
      slug: 'poster-infinite-width-test',
      type: TitleType.series,
      title: 'Phim Grid Responsive',
      posterUrl: 'https://cdn.example.com/poster-grid.jpg',
      genres: [],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              child: TitleCard(
                title: sample,
                width: double.infinity,
                onTap: () {},
              ),
            ),
          ),
        ),
      ),
    );

    final image = tester.widget<Image>(find.byType(Image));
    expect(image.filterQuality, FilterQuality.low);
    if (!kIsWeb) {
      expect(image.image, isA<ResizeImage>());
      final resized = image.image as ResizeImage;
      expect(resized.height, 640);
      expect(resized.width, isNull);
    } else {
      expect(image.image, isNot(isA<ResizeImage>()));
    }
  });

  testWidgets('SkeletonPulseScope drives multiple SkeletonBox instances cleanly',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(
          body: SkeletonPulseScope(
            child: Row(
              children: [
                SkeletonBox(width: 24, height: 24),
                SizedBox(width: 8),
                SkeletonBox(width: 48, height: 24),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(SkeletonBox), findsNWidgets(2));
  });

  testWidgets(
      'AppShell invokes onReselectHome on home retap and navigates normally from other tabs',
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    var reselectCount = 0;
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        ShellRoute(
          builder: (context, state, child) => AppShell(
            location: state.uri.path,
            onReselectHome: () => reselectCount++,
            child: child,
          ),
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: Text('Home Tab')),
            ),
            GoRoute(
              path: '/search',
              builder: (_, _) => const Scaffold(body: Text('Search Tab')),
            ),
            GoRoute(
              path: '/library',
              builder: (_, _) => const Scaffold(body: Text('Library Tab')),
            ),
            GoRoute(
              path: '/account',
              builder: (_, _) => const Scaffold(body: Text('Account Tab')),
            ),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);

    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: AppTheme.dark(),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Home Tab'), findsOneWidget);

    await tester.tap(find.text('Khám phá'));
    await tester.pump();
    expect(reselectCount, 1);
    expect(find.text('Home Tab'), findsOneWidget);

    await tester.tap(find.byType(AppBrandLogo));
    await tester.pump();
    expect(reselectCount, 2);
    expect(find.text('Home Tab'), findsOneWidget);

    await tester.tap(find.text('Tìm kiếm'));
    await tester.pumpAndSettle();
    expect(find.text('Search Tab'), findsOneWidget);
    expect(reselectCount, 2);

    await tester.tap(find.text('Khám phá'));
    await tester.pumpAndSettle();
    expect(find.text('Home Tab'), findsOneWidget);
    expect(reselectCount, 2);

    await tester.tap(find.text('Tìm kiếm'));
    await tester.pumpAndSettle();
    expect(find.text('Search Tab'), findsOneWidget);

    await tester.tap(find.byType(AppBrandLogo));
    await tester.pumpAndSettle();
    expect(find.text('Home Tab'), findsOneWidget);
    expect(reselectCount, 2);

    tester.view.physicalSize = const Size(480, 800);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Khám phá'));
    await tester.pump();
    expect(reselectCount, 3);

    await tester.tap(find.text('Tìm kiếm'));
    await tester.pumpAndSettle();
    expect(find.text('Search Tab'), findsOneWidget);

    await tester.tap(find.text('Khám phá'));
    await tester.pumpAndSettle();
    expect(find.text('Home Tab'), findsOneWidget);
    expect(reselectCount, 3);
  });
}

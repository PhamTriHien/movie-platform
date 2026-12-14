import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/ui/core/app_brand_logo.dart';
import 'package:movie_client_app/ui/core/app_shell.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/core/skeleton_box.dart';
import 'package:movie_client_app/ui/core/title_card.dart';

void main() {
  testWidgets(
      'AppShell renders 4-tab NavigationBar on mobile and NavigationRail on desktop',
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
    expect(navBar.destinations, hasLength(4));
    expect(navBar.selectedIndex, 2);
    expect(find.text('Khám phá'), findsOneWidget);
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
    expect(navRail.destinations, hasLength(4));
    expect(navRail.selectedIndex, 3);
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
}

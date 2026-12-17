import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'discovery/phone_render.dart';

const _feedTitle = 'أحدث الحلقات (Witanime)';
final _sample = MultimediaItem(
  title: 'حلقة تجريبية',
  url: 'https://witanime.site/fixture/home-view-all',
  posterUrl: '',
);

Future<void> _openViewAll(WidgetTester tester, double scale) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 28);
  tester.view.viewPadding = const FakeViewPadding(top: 28);
  addTearDown(tester.view.reset);
  await useDiscoveryFonts(tester);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => Scaffold(
          body: SafeArea(
            child: MediaHorizontalList(
              title: _feedTitle,
              mediaList: [_sample],
              category: ViewAllCategory.providerContent,
              initialViewAllHasMore: false,
              forcePortrait: true,
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/view-all',
        builder: (context, state) =>
            ViewAllRoute($extra: state.extra! as ViewAllRouteExtra)
                .build(context, state),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, navigator) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: navigator!,
        ),
      ),
    ),
  );
  await tester.tap(find.text('عرض الكل'));
  await tester.pumpAndSettle();
  expect(find.byType(ViewAllScreen), findsOneWidget);
}

void main() {
  testWidgets('View All preserves the Home source title at Arabic 300% text', (
    tester,
  ) async {
    await _openViewAll(tester, 3);
    await captureDiscovery(tester, 'view-all-witanime-rtl-300');
    final heading = tester.renderObject<RenderParagraph>(find.text(_feedTitle));
    final appBar = tester.getRect(find.byType(AppBar));
    final firstCard = tester.getRect(find.byType(MultimediaCard).first);
    final back = find.byType(AppBackButton).hitTestable();
    final inkBottom = heading
        .getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: _feedTitle.length),
        )
        .map((box) => heading.localToGlobal(box.toRect().bottomRight).dy)
        .reduce((a, b) => a > b ? a : b);
    debugPrint(
      'View All: elided=${heading.didExceedMaxLines}, ink bottom=$inkBottom, header bottom=${appBar.bottom}, first card top=${firstCard.top}',
    );
    expect(heading.didExceedMaxLines, isFalse);
    expect(heading.textScaler.scale(20), 60);
    expect(inkBottom, lessThanOrEqualTo(appBar.bottom));
    expect(firstCard.top, greaterThanOrEqualTo(appBar.bottom + 16));
    expect(back, findsOneWidget);
    expect(tester.getCenter(back).dx, lessThan(appBar.center.dx));
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('عرض الكل'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('normal-size View All retains the standard toolbar height', (
    tester,
  ) async {
    await _openViewAll(tester, 1);
    final toolbar = tester.widget<AppPageAppBar>(find.byType(AppPageAppBar));
    expect(toolbar.preferredSize.height, kToolbarHeight);
    expect(tester.takeException(), isNull);
  });
}

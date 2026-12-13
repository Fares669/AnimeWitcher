import 'dart:async';

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_watch_page.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

void main() {
  for (final (platform, expanded) in [
    (TargetPlatform.iOS, false),
    (TargetPlatform.iOS, true),
    (TargetPlatform.android, false),
  ]) {
    testWidgets('episode back: $platform expanded=$expanded', (tester) async {
      tester.view
        ..physicalSize = const Size(390, 844)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const picture = ValueKey('inert-player');
      final panel = ValueNotifier(false);
      addTearDown(panel.dispose);
      var exits = 0;
      var requests = 0;
      var seeks = 0;
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const Text('Details')),
          GoRoute(
            path: '/episode',
            pageBuilder: (_, state) => MaterialPage<void>(
              key: state.pageKey,
              child: EpisodePageBackScope(
                allowSwipe: !expanded,
                onBack: () {
                  if (panel.value) {
                    panel.value = false;
                  } else {
                    requests++;
                  }
                },
                onPopped: () => exits++,
                child: ValueListenableBuilder(
                  valueListenable: panel,
                  builder: (_, open, _) => PopScope(
                    canPop: !open,
                    child: GestureDetector(
                      key: picture,
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragEnd: (_) => seeks++,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        MaterialApp.router(
          routerConfig: router,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(router.push<void>('/episode'));
      await tester.pumpAndSettle();
      final screen = find.byKey(picture);
      final context = tester.element(screen);
      final route = ModalRoute.of(context)!;
      expect(Directionality.of(context), TextDirection.rtl);
      final interactive = platform == TargetPlatform.iOS && !expanded;
      expect(route.popGestureEnabled, interactive);

      await tester.dragFrom(const Offset(85, 150), const Offset(255, 0));
      await tester.pumpAndSettle();
      expect((seeks, requests, exits), (1, 0, 0));
      panel.value = true;
      await tester.pump();
      expect(route.popGestureEnabled, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(panel.value, isFalse);
      expect((requests, exits), (0, 0));
      expect(screen, findsOneWidget);
      if (!interactive) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect((requests, exits), (1, 0));
        expect(screen, findsOneWidget);
        return;
      }

      expect(route.popGestureEnabled, isTrue);
      await tester.timedDragFrom(
        const Offset(1, 420),
        const Offset(65, 0),
        const Duration(milliseconds: 500),
      );
      await tester.pumpAndSettle();
      expect((seeks, requests, exits), (1, 0, 0));
      expect(screen, findsOneWidget);

      final drag = await tester.startGesture(const Offset(1, 150));
      await drag.moveBy(const Offset(25, 0));
      await drag.moveBy(const Offset(85, 0));
      await tester.pump();
      expect(route.popGestureInProgress, isTrue);
      expect(route.animation!.value, inExclusiveRange(0, 1));
      expect(exits, 0);
      await drag.moveBy(const Offset(210, 0));
      await drag.up();
      await tester.pumpAndSettle();
      expect((seeks, requests, exits), (1, 0, 1));
      expect(screen, findsNothing);
      expect(find.text('Details'), findsOneWidget);
      expect(router.canPop(), isFalse);
    }, variant: TargetPlatformVariant.only(platform));
  }
}

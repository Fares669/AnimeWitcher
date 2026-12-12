import 'dart:async';

import 'package:animewitcher/features/player/data/adaptive_line_source.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/presentation/widgets/anime4k_player_sheet.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Use the same Flutter Material widgets as the player.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalRoutes {
  _LocalRoutes({this.coverOnChoice = false});

  final bool coverOnChoice;
  final navigatorKey = GlobalKey<NavigatorState>();
  final modes = <Anime4kMode>[];
  final lines = <AdaptiveLines>[];
  NavigatorState get navigator => navigatorKey.currentState!;

  static final home = find.text('player attached');
  static final cover = find.text('newer offline overlay');
  static final sheet = find.text('ANIME4K');

  Future<void> start(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 960));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: Center(child: Text('app home'))),
      ),
    );
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          settings: const RouteSettings(name: '/fake-player'),
          builder: (context) => Scaffold(
            body: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Text('player attached'),
                TextButton(
                  onPressed: () => Anime4kPlayerSheet.show(
                    context: context,
                    currentMode: Anime4kMode.a,
                    onModeSelected: (mode) {
                      modes.add(mode);
                      if (coverOnChoice) showCover();
                    },
                    lineStrength: AdaptiveLines.medium,
                    onLineStrengthSelected: lines.add,
                  ),
                  child: const Text('open enhancements'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await open(tester);
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('open enhancements'));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
  }

  void showCover() {
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          settings: const RouteSettings(name: '/fake-cover'),
          builder: (_) => const Scaffold(
            body: Center(child: Text('newer offline overlay')),
          ),
        ),
      ),
    );
  }

  VoidCallback queuedTap(WidgetTester tester, String label) => tester
      .widget<InkWell>(
        find
            .ancestor(of: find.text(label), matching: find.byType(InkWell))
            .first,
      )
      .onTap!;

  Future<void> close(WidgetTester tester) async {
    final icon = find.descendant(
      of: find.byType(Dialog),
      matching: find.byIcon(Icons.close_rounded),
    );
    await tester.tap(icon);
  }

  void expectPlayerCurrent(WidgetTester tester) {
    expect(home, findsOneWidget);
    expect(ModalRoute.of(tester.element(home))?.isCurrent, isTrue);
    expect(sheet, findsNothing);
    expect(cover, findsNothing);
  }
}

void main() {
  group('enhancement sheet ownership', () {
    for (final (code, scenario) in [
      ('P549', 'mode and line activations cannot both win one opening'),
      ('P550', 'the close button retires a previously queued row activation'),
      ('P551', 'a covered sheet cannot dismiss a newer route'),
      ('P552', 'a choice callback can open another route without losing it'),
      ('P553', 'the next opening still accepts a separate legitimate choice'),
      ('P554', 'an ordinary close leaves both choices untouched'),
    ]) {
      testWidgets('$code $scenario', (tester) async {
        final routes = _LocalRoutes(coverOnChoice: code == 'P552');
        await routes.start(tester);
        switch (code) {
          case 'P549':
            // A queued semantic/key activation can already have captured the
            // handler before the first activation starts the exit animation.
            final mode = routes.queuedTap(tester, 'النمط B');
            final strength = routes.queuedTap(tester, 'قوي جدًا');
            mode();
            strength();
            await tester.pumpAndSettle();
            debugPrint(
              'SHEET549 modes=${routes.modes} lines=${routes.lines} '
              'player=${_LocalRoutes.home.evaluate().length}',
            );
            expect(routes.modes, [Anime4kMode.b]);
            expect(routes.lines, isEmpty);
            routes.expectPlayerCurrent(tester);
          case 'P550':
            final outdated = routes.queuedTap(tester, 'النمط B');
            await routes.close(tester);
            outdated();
            await tester.pumpAndSettle();
            debugPrint(
              'SHEET550 modes=${routes.modes} '
              'player=${_LocalRoutes.home.evaluate().length}',
            );
            expect(routes.modes, isEmpty);
            expect(routes.lines, isEmpty);
            routes.expectPlayerCurrent(tester);
          case 'P551':
            final outdated = routes.queuedTap(tester, 'النمط B');
            routes.showCover();
            await tester.pumpAndSettle();
            expect(_LocalRoutes.cover, findsOneWidget);
            outdated();
            await tester.pumpAndSettle();
            debugPrint(
              'SHEET551 modes=${routes.modes} '
              'cover=${_LocalRoutes.cover.evaluate().length}',
            );
            expect(routes.modes, isEmpty);
            expect(_LocalRoutes.cover, findsOneWidget);
            routes.navigator.pop<void>();
            await tester.pumpAndSettle();
            expect(_LocalRoutes.sheet, findsOneWidget);
            await tester.tap(find.text('النمط B'));
            await tester.pumpAndSettle();
            expect(routes.modes, [Anime4kMode.b]);
            routes.expectPlayerCurrent(tester);
          case 'P552':
            await tester.tap(find.text('النمط B'));
            await tester.pumpAndSettle();
            debugPrint(
              'SHEET552 cover=${_LocalRoutes.cover.evaluate().length} '
              'sheet=${_LocalRoutes.sheet.evaluate().length}',
            );
            expect(routes.modes, [Anime4kMode.b]);
            expect(_LocalRoutes.cover, findsOneWidget);
            expect(
              ModalRoute.of(tester.element(_LocalRoutes.cover))?.isCurrent,
              isTrue,
            );
            routes.navigator.pop<void>();
            await tester.pumpAndSettle();
            routes.expectPlayerCurrent(tester);
          case 'P553':
            await tester.tap(find.text('النمط B'));
            await tester.pumpAndSettle();
            routes.expectPlayerCurrent(tester);
            await routes.open(tester);
            final strength = find.text('قوي جدًا');
            await tester.ensureVisible(strength);
            await tester.pumpAndSettle();
            await tester.tap(strength);
            await tester.pumpAndSettle();
            expect(routes.modes, [Anime4kMode.b]);
            expect(routes.lines, [AdaptiveLines.veryStrong]);
            routes.expectPlayerCurrent(tester);
          case 'P554':
            await routes.close(tester);
            await tester.pumpAndSettle();
            expect(routes.modes, isEmpty);
            expect(routes.lines, isEmpty);
            routes.expectPlayerCurrent(tester);
        }
        expect(tester.takeException(), isNull);
      });
    }
  });
}

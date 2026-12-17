import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/features/player/presentation/widgets/next_episode_overlay.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _PromptFixture {
  _PromptFixture(bool accessibleNavigation)
    : accessible = ValueNotifier(accessibleNavigation);

  final ValueNotifier<bool> accessible;
  int choices = 0;
  int closes = 0;

  static final _autoClaim = RegExp(
    r'تلقائي|خلال .* ثاني|auto.?play|automatic|in [0-9]+ seconds',
    caseSensitive: false,
  );
  Finder get prompt => find.byType(NextEpisodeOverlay);

  Future<void> start(WidgetTester tester, Size viewport) async {
    tester.view.physicalSize = viewport;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    // Only the real prompt, local timers and two inert callbacks. No player,
    // artwork, provider, session or route transition participates here.
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => ValueListenableBuilder<bool>(
              valueListenable: accessible,
              child: PlayerLtr(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    NextEpisodeOverlay(
                      nextEpisodeTitle: 'لقاء على الشاطئ',
                      nextEpisodeNumber: 8,
                      onPlayNext: () => choices++,
                      onDismiss: () => closes++,
                    ),
                  ],
                ),
              ),
              builder: (_, navigation, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  accessibleNavigation: navigation,
                  disableAnimations: true,
                ),
                child: child!,
              ),
            ),
          ),
        ),
      ),
    );
  }

  ({String play, String close}) labels(WidgetTester tester) {
    final context = tester.element(prompt);
    return (
      play: AppLocalizations.of(context)!.playNow,
      close: MaterialLocalizations.of(context).closeButtonTooltip,
    );
  }

  void checkManualActions(WidgetTester tester) {
    final (:play, :close) = labels(tester);
    for (final label in [play, close]) {
      final action = find.semantics.byLabel(label);
      expect(action, findsOne);
      expect(
        action.evaluate().single.getSemanticsData().hasAction(
          SemanticsAction.tap,
        ),
        isTrue,
      );
    }
    expect(find.textContaining(_autoClaim), findsNothing);
    expect(
      find.semantics.byPredicate((node) {
        final data = node.getSemanticsData();
        return [data.label, data.value, data.hint].any(_autoClaim.hasMatch);
      }),
      findsNothing,
    );
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    accessible.dispose();
  }
}

void main() {
  for (final (name, viewport, compact) in const [
    ('compact', Size(800, 430), true),
    ('desktop', Size(1024, 700), false),
  ]) {
    testWidgets('keyboard focus on $name Close pauses Up Next', (tester) async {
      final fixture = _PromptFixture(false);
      try {
        await fixture.start(tester, viewport);
        await tester.pump(const Duration(seconds: 6));
        final closeContent = compact
            ? find.byIcon(Icons.close)
            : find.text(fixture.labels(tester).close.toUpperCase());
        final close = Focus.of(tester.element(closeContent));
        for (var tab = 0; tab < 4 && !close.hasPrimaryFocus; tab++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(close.hasPrimaryFocus, isTrue);

        await tester.pump(const Duration(seconds: 20));
        expect((fixture.choices, fixture.closes), (0, 0));
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect((fixture.choices, fixture.closes), (0, 1));
        expect(tester.takeException(), isNull);
      } finally {
        await fixture.finish(tester);
      }
    });
  }

  testWidgets('P585 accessible navigation keeps Up Next a manual choice', (
    tester,
  ) async {
    for (final compact in [false, true]) {
      final fixture = _PromptFixture(!compact);
      try {
        await fixture.start(
          tester,
          compact ? const Size(800, 430) : const Size(1024, 700),
        );
        if (compact) {
          // A screen reader can be started after the prompt already appears.
          await tester.pump(const Duration(seconds: 6));
          expect(fixture.choices, 0);
          fixture.accessible.value = true;
          await tester.pump();
        }
        await tester.pump(const Duration(seconds: 20));
        debugPrint(
          'NEXT585 compact=$compact automaticChoices=${fixture.choices}',
        );
        expect((fixture.choices, fixture.closes), (0, 0));
        fixture.checkManualActions(tester);
        final (:play, :close) = fixture.labels(tester);
        if (!compact) {
          expect(find.text(play).hitTestable(), findsOneWidget);
          expect(find.text(close).hitTestable(), findsOneWidget);
        }

        // Exercise both the wide Play Now and compact Close semantic targets.
        tester.semantics.tap(find.semantics.byLabel(compact ? close : play));
        await tester.pump();
        await tester.pump(const Duration(seconds: 20));
        expect((fixture.choices, fixture.closes), compact ? (0, 1) : (1, 0));
        expect(tester.takeException(), isNull);
      } finally {
        await fixture.finish(tester);
      }
    }

    final resumed = _PromptFixture(false);
    try {
      await resumed.start(tester, const Size(800, 430));
      await tester.pump(const Duration(seconds: 6));
      resumed.accessible.value = true;
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));
      expect(resumed.choices, 0);
      resumed.accessible.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 8999));
      expect(resumed.choices, 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(resumed.choices, 1);
      debugPrint(
        'NEXT585 remaining 9000ms preserved after accessibility pause',
      );
    } finally {
      await resumed.finish(tester);
    }
  });

  testWidgets('P586 default Up Next still dispatches once at fifteen seconds', (
    tester,
  ) async {
    final fixture = _PromptFixture(false);
    try {
      await fixture.start(tester, const Size(800, 430));
      await tester.pump(const Duration(milliseconds: 14999));
      expect((fixture.choices, fixture.closes), (0, 0));
      await tester.pump(const Duration(milliseconds: 1));
      expect((fixture.choices, fixture.closes), (1, 0));
      await tester.pump(const Duration(seconds: 20));
      expect((fixture.choices, fixture.closes), (1, 0));
      debugPrint('NEXT586 t14999=0 t15000=1 later=1');
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.finish(tester);
    }
  });
}

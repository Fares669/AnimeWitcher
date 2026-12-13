import 'dart:async';

import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _viewport = Size(390, 844);
const _source = ValueKey('second-copy');
const _page = ValueKey('destination');
final _clip = find.byKey(const ValueKey('card-flight-clip'));

RRect? _geometry(WidgetTester tester) =>
    tester.widget<ClipRRect>(_clip).clipper?.getClip(tester.getSize(_clip));

class _Deck {
  final scroll = ScrollController(initialScrollOffset: 120);
  final present = ValueNotifier(true);
  final focus = FocusNode();
  int layouts = 0;
  int builds = 0;
  int origins = 0;
  int opens = 0;

  Future<void> mount(WidgetTester tester, {bool reduced = false}) async {
    tester.view.physicalSize = _viewport;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(scroll.dispose);
    addTearDown(present.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createDarkTheme(null),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: child!,
        ),
        home: Builder(
          builder: (context) {
            origins++;
            void open() {
              opens++;
              Navigator.of(context).push(
                CardFlight.route<void>(
                  builder: (_) {
                    builds++;
                    return LayoutBuilder(
                      builder: (_, constraints) {
                        layouts++;
                        expect(constraints.biggest, _viewport);
                        return const Scaffold(
                          key: _page,
                          body: Text('صفحة العمل'),
                        );
                      },
                    );
                  },
                ),
              );
            }

            return Scaffold(
              body: SingleChildScrollView(
                controller: scroll,
                child: Column(
                  children: [
                    const SizedBox(height: 180),
                    for (final second in [false, true])
                      Padding(
                        padding: const EdgeInsets.only(bottom: 44),
                        child: ValueListenableBuilder<bool>(
                          valueListenable: present,
                          builder: (_, visible, _) => (second && !visible)
                              ? const SizedBox(width: 118, height: 190)
                              : CardsWrapper(
                                  key: second
                                      ? _source
                                      : const ValueKey('first-copy'),
                                  focusNode: second ? focus : null,
                                  onTap: open,
                                  child: const SizedBox(
                                    width: 118,
                                    height: 190,
                                    child: Text('نفس العمل'),
                                  ),
                                ),
                        ),
                      ),
                    const SizedBox(height: 1600),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> enter(WidgetTester tester) async {
    await tester.tap(find.byKey(_source));
    await tester.pump(); // Navigator measures a new page offstage first.
    await tester.pump();
  }
}

void main() {
  testWidgets('card flight replaces the legacy character Hero, not the route', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: SizedBox(
                width: 130,
                height: 240,
                child: CharacterPosterCard(
                  character: const AnimeWitcherCharacterHit(
                    id: '11',
                    name: 'ران',
                  ),
                  onTap: () => Navigator.of(context).push(
                    CardFlight.route<void>(
                      builder: (_) => const Scaffold(
                        key: _page,
                        body: Hero(tag: 'character-11', child: Text('ران')),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final source = find.byType(CharacterPosterCard);
    final rect = tester.getRect(source);
    await tester.tap(source);
    await tester.pump();
    await tester.pump();
    expect(_geometry(tester)!.outerRect, rect);
    await tester.pump(const Duration(milliseconds: 130));
    expect(_geometry(tester)!.width, greaterThan(rect.width));
    expect(
      tester
          .widgetList<HeroMode>(
            find.ancestor(
              of: find.byKey(_page),
              matching: find.byType(HeroMode),
            ),
          )
          .any((mode) => !mode.enabled),
      isTrue,
    );
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.getRect(source), rect);
  });

  testWidgets(
    'card flight discards an async origin unmounted before navigation',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final gate = Completer<void>();
      final push = CardFlight.run(
        tester.element(find.byKey(_source)),
        () async {
          await gate.future;
          return CardFlight.take();
        },
      );
      deck.present.value = false;
      await tester.pumpAndSettle();
      gate.complete();
      expect(await push, isNull);
    },
  );

  testWidgets(
    'card flight starts at the activated duplicate and reverses without relayout',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final start = tester.getRect(find.byKey(_source));
      final offset = deck.scroll.offset;
      await deck.enter(tester);
      expect(_geometry(tester)!.outerRect, start);
      expect(_geometry(tester)!.tlRadiusX, greaterThan(0));
      // The first presented frame must leave the tapped card intact. A
      // destination without decoded artwork must not flash over it.
      double pageTop() {
        final transform = tester.widget<ClipRRect>(_clip).child! as Transform;
        return transform.transform.getTranslation().y;
      }

      expect(pageTop(), closeTo(start.bottom, 0.01));
      final originBuilds = deck.origins;
      final pageBuilds = deck.builds;
      final pageLayouts = deck.layouts;
      final pageElement = tester.element(find.byKey(_page));
      for (var i = 1; i <= 5; i++) {
        await tester.pump(const Duration(milliseconds: 26));
        final rect = _geometry(tester)!.outerRect;
        expect(rect.width, inExclusiveRange(start.width, _viewport.width));
        expect(rect.height, inExclusiveRange(start.height, _viewport.height));
        if (i == 1) {
          expect(pageTop(), inExclusiveRange(rect.top, rect.bottom));
        } else {
          expect(pageTop(), closeTo(rect.top, 0.01));
        }
      }
      final halfway = _geometry(tester)!;
      expect(halfway.width, closeTo((start.width + _viewport.width) / 2, 0.3));
      expect(deck.origins, originBuilds);
      expect(deck.builds, pageBuilds);
      expect(deck.layouts, pageLayouts);
      await tester.pumpAndSettle();
      expect(tester.element(find.byKey(_page)), same(pageElement));
      expect(_geometry(tester), isNull);
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      expect(_geometry(tester)!.outerRect, halfway.outerRect);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byKey(_source)), start);
      expect(deck.scroll.offset, offset);
      expect(deck.opens, 1);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'card flight remains interactive on physical left in RTL, including cancellation',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      await deck.enter(tester);
      await tester.pumpAndSettle();
      final context = tester.element(find.byKey(_page));
      final route = ModalRoute.of(context)!;
      expect(Directionality.of(context), TextDirection.rtl);
      for (final cancel in [true, false]) {
        final gesture = await tester.startGesture(const Offset(1, 400));
        await gesture.moveBy(const Offset(28, 0));
        await gesture.moveBy(const Offset(72, 0));
        await tester.pump();
        expect(route.popGestureInProgress, isTrue);
        expect(_geometry(tester)!.width, inExclusiveRange(118, 390));
        await tester.pump(const Duration(milliseconds: 200));
        if (cancel) {
          await gesture.moveBy(const Offset(-35, 0));
        } else {
          await gesture.moveBy(const Offset(222, 0));
        }
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.byKey(_page), cancel ? findsOneWidget : findsNothing);
      }
      expect(deck.scroll.offset, 120);
      expect(deck.opens, 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'card flight honors reduced motion on first paint and on return',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester, reduced: true);
      await deck.enter(tester);
      expect(_geometry(tester), isNull);
      expect(
        ModalRoute.of(tester.element(find.byKey(_page)))!
            .animation!
            .isCompleted,
        isTrue,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(_source), findsOneWidget);
    },
  );

  for (final removed in [true, false]) {
    testWidgets(
      'card flight skips a ${removed ? "removed" : "scrolled-away"} origin on pop',
      (tester) async {
        final deck = _Deck();
        await deck.mount(tester);
        await deck.enter(tester);
        await tester.pumpAndSettle();
        if (removed) {
          deck.present.value = false;
        } else {
          deck.scroll.jumpTo(920);
        }
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(_geometry(tester), isNull);
        await tester.pumpAndSettle();
        expect(find.byKey(_page), findsNothing);
        expect(deck.scroll.offset, removed ? 120 : 920);
      },
    );
  }

  testWidgets(
    'card flight works with keyboard activation and async choices do not leak',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final context = tester.element(find.byKey(_source));
      final gate = Completer<void>();
      final first = CardFlight.run(context, () async {
        await gate.future;
        final flight = CardFlight.take();
        expect(CardFlight.take(), isNull);
        return flight;
      }, identity: 'A');
      expect(CardFlight.take(), isNull);
      final second = CardFlight.run(context, CardFlight.take, identity: 'B');
      expect(second?.identity, 'B');
      gate.complete();
      expect((await first)?.identity, 'A');
      expect(CardFlight.take(), isNull);
      deck.focus.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      expect(_geometry(tester), isNotNull);
      await tester.pumpAndSettle();
      expect(deck.opens, 1);
    },
  );
}

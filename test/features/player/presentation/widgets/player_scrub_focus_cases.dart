part of 'player_scrub_safety_test.dart';

void _registerScrubJourneys() {
  for (final (code, scenario) in [
    ('P066', 'non-TV scrub is pointer-only even with a known duration'),
    ('P067', 'a replacement TV focus node owns the scrub immediately'),
    ('P068', 'removing an external focus node leaves it usable by its owner'),
    ('P069', 'switching from supplied to fallback focus drops a queued seek'),
    ('P070', 'a newly supplied focus node supersedes the internal one'),
    ('P071', 'two remote pushes between frames both contribute to a jump'),
    ('P072', 'a rapid reversal uses the requested position, not a stale tick'),
    ('P073', 'an episode change without a new source id cancels a held seek'),
    (
      'P074',
      'an oversized hover clock stays inside the right end of the track',
    ),
    ('P075', 'an extremely narrow transport does not invert hover bounds'),
    ('P076', 'remote preview takes precedence over a parked cursor'),
    ('P077', 'hover timestamp can never obscure the track at large text'),
    ('P078', 'D-pad assignment changes clear obsolete preview and focus'),
    ('P079', 'clock playback remains live while changing remaining time mode'),
  ]) {
    testWidgets('$code $scenario', (tester) async {
      final tv =
          code != 'P066' && code != 'P074' && code != 'P075' && code != 'P077';
      final fixture = await _mount(
        tester,
        tv: tv,
        external: code != 'P070',
        width: code == 'P075' ? 52 : 430,
        textScale: const ['P074', 'P077'].contains(code) ? 2.8 : 1,
        duration: code == 'P074'
            ? const Duration(hours: 9, minutes: 25)
            : const Duration(minutes: 2),
      );
      final other = FocusNode(debugLabel: 'new TV track');
      TestPointer? hover;
      Future<void> pointAt(double fraction) async {
        final p = hover = TestPointer(3, PointerDeviceKind.mouse);
        final rect = tester.getRect(fixture.track);
        final target = Offset(
          rect.left + rect.width * fraction,
          rect.center.dy,
        );
        await tester.sendEventToBinding(p.addPointer(location: target));
        await tester.pump();
        await tester.sendEventToBinding(p.hover(target + const Offset(.1, 0)));
        await tester.pumpAndSettle();
      }

      final tooltip = find.descendant(
        of: fixture.track,
        matching: find.byType(Text),
      );
      try {
        if (tv && code != 'P070') {
          fixture.focus.requestFocus();
          await tester.pumpAndSettle();
          expect(fixture.focus.hasPrimaryFocus, isTrue);
        }
        switch (code) {
          case 'P066':
            expect(fixture.focus.canRequestFocus, isFalse);
            expect(fixture.focus.skipTraversal, isTrue);
            await tester.tap(fixture.track);
            await tester.pump();
            expect(fixture.controller.seeks, [const Duration(minutes: 1)]);
          case 'P067':
          case 'P070':
            fixture.focusOwner.value = other;
            await tester.pumpAndSettle();
            other.requestFocus();
            await tester.pumpAndSettle();
            expect(other.hasPrimaryFocus, isTrue);
            // Flutter may retain a reference to a defunct Focus element.
            expect(fixture.focus.context?.mounted, isNot(true));
            expect(fixture.focus.hasFocus, isFalse);
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pump(const Duration(milliseconds: 510));
            expect(fixture.controller.seeks, [const Duration(seconds: 35)]);
          case 'P068':
            fixture.focusOwner.value = null;
            await tester.pumpAndSettle();
            await fixture.unmount();
            void listener() {}
            fixture.focus.addListener(listener);
            fixture.focus.removeListener(listener);
          case 'P069':
          case 'P078':
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pump();
            if (code == 'P069') {
              fixture.focusOwner.value = null;
            } else {
              fixture.mode.value = false;
            }
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 510));
            expect(fixture.controller.seeks, isEmpty);
            expect(fixture.ends, 1);
            expect(fixture.focus.hasFocus, isFalse);
            expect(find.text('0:05 / 2:00'), findsOneWidget);
          case 'P071':
          case 'P072':
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.sendKeyEvent(
              code == 'P071'
                  ? LogicalKeyboardKey.arrowRight
                  : LogicalKeyboardKey.arrowLeft,
            );
            await tester.pump(const Duration(milliseconds: 510));
            expect(fixture.controller.seeks, [
              Duration(seconds: code == 'P071' ? 65 : 5),
            ]);
            expect(fixture.ends, 1);
          case 'P073':
            final drag = await tester.startGesture(
              tester.getCenter(fixture.track),
            );
            await drag.moveBy(const Offset(35, 0));
            await tester.pump();
            fixture.controller.publishEpisodeChange();
            await tester.pump();
            await drag.up();
            await tester.pumpAndSettle();
            expect(fixture.controller.seeks, isEmpty);
            expect(fixture.ends, 1);
          case 'P074':
            await pointAt(.985);
            final clock = tester.getRect(tooltip);
            final bounds = tester.getRect(fixture.track);
            debugPrint('SCRUB074 clock=$clock bounds=$bounds');
            expect(clock.right, lessThanOrEqualTo(bounds.right));
            expect(clock.left, greaterThanOrEqualTo(bounds.left));
            expect(tester.widget<Text>(tooltip).data, startsWith('9:'));
          case 'P075':
            await pointAt(.43);
            expect(tester.takeException(), isNull);
            expect(tooltip, findsOneWidget);
          case 'P076':
            await pointAt(.9);
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pump();
            expect(find.text('0:35 / 2:00'), findsOneWidget);
            expect(tester.widget<Text>(tooltip).data, '0:35');
          case 'P077':
            await pointAt(.4);
            final clock = tester.getRect(tooltip);
            final bounds = tester.getRect(fixture.track);
            debugPrint('SCRUB077 clock=$clock bounds=$bounds');
            expect(clock.bottom, lessThanOrEqualTo(bounds.top));
          case 'P079':
            await tester.tap(find.text('0:05 / 2:00'));
            await tester.pumpAndSettle();
            fixture.media.publishPosition(const Duration(seconds: 7));
            await tester.pumpAndSettle();
            expect(find.text('-1:53 / 2:00'), findsOneWidget);
            expect(fixture.controller.seeks, isEmpty);
        }
      } finally {
        if (hover != null) {
          await tester.sendEventToBinding(hover!.removePointer());
        }
        await fixture.unmount();
        other.dispose();
      }
    });
  }
}

part of 'player_skip_journey_test.dart';

class _AuditFocus extends FocusNode {
  int disposals = 0;

  @override
  void dispose() {
    if (++disposals == 1) super.dispose();
  }
}

void _registerSkipAuthorityCases() {
  final outro = SkipSegment(startTime: 82, endTime: 98, type: SkipType.outro);
  final skip = find.byType(SkipPill);
  group('skip authority', () {
    testWidgets('P487 a missing native clock cannot display a standby intro', (
      t,
    ) async {
      final f = _Fixture(t, startNative: true, position: 5000);
      await f.mount();
      expect(skip.hitTestable(), findsNothing);
      await f.unmount();
    });

    testWidgets('P488 standby clock events cannot auto-skip native playback', (
      t,
    ) async {
      final f = _Fixture(t, startNative: true, autoSkip: true);
      await f.mount();
      await f.tick(13000);
      expect(f.controller.seeks, isEmpty);
      expect(f.active, isEmpty);
      await f.unmount();
    });

    testWidgets('P489 an unseekable native channel does not offer a skip', (
      t,
    ) async {
      final f = _Fixture(
        t,
        startNative: true,
        videoView: true,
        seekable: false,
      );
      await f.mount();
      await f.nativeTick(5000);
      expect(skip.hitTestable(), findsNothing);
      await f.unmount();
    });

    testWidgets('P490 unseekable credits cannot force the next episode', (
      t,
    ) async {
      final f = _Fixture(
        t,
        startNative: true,
        videoView: true,
        seekable: false,
        autoCredits: true,
      );
      f.segments.value = [outro];
      await f.mount();
      await f.nativeTick(84000);
      expect(f.controller.nextOverlayRequests, 0);
      expect(f.controller.seeks, isEmpty);
      await f.unmount();
    });

    testWidgets('P491 a detached view clears an already visible native cue', (
      t,
    ) async {
      final f = _Fixture(
        t,
        startNative: true,
        videoView: true,
        position: 13000,
      );
      await f.mount();
      await f.nativeTick(5000);
      expect(t.widget<SkipPill>(skip).label, f.labels.skipIntro);
      f.visibleRenderer.value = null;
      await t.pumpAndSettle();
      expect(skip.hitTestable(), findsNothing);
      expect(f.active, [true, false]);
      await f.unmount();
    });

    testWidgets('P492 a tap waiting through a backend handoff is retired', (
      t,
    ) async {
      final f = _Fixture(t, videoView: true);
      await f.mount();
      await f.tick(5000);
      final tap = t.widget<SkipPill>(skip).onPressed;
      f.controller.useVideoView(true);
      tap();
      expect(f.controller.seeks, isEmpty);
      await t.pumpAndSettle();
      await f.unmount();
    });

    testWidgets(
      'P493 stale credits activation does not act after seekability changes',
      (t) async {
        final f = _Fixture(t, startNative: true, videoView: true);
        f.segments.value = [outro];
        await f.mount();
        await f.nativeTick(84000);
        final tap = t.widget<SkipPill>(skip).onPressed;
        f.controller.setSeekable(false);
        tap();
        expect(f.controller.nextOverlayRequests, 0);
        expect(f.controller.seeks, isEmpty);
        await t.pumpAndSettle();
        await f.unmount();
      },
    );

    testWidgets(
      'P494 paused seekability recovery restores the cue from the same clock',
      (t) async {
        final f = _Fixture(t, startNative: true, videoView: true);
        await f.mount();
        await f.nativeTick(5000);
        f.controller.setSeekable(false);
        await t.pumpAndSettle();
        f.controller.setSeekable(true);
        await t.pumpAndSettle();
        expect(f.active, [true, false, true]);
        await t.tap(skip.hitTestable());
        expect(f.controller.seeks, [const Duration(seconds: 10)]);
        await f.unmount();
      },
    );

    testWidgets('P495 reassigning focus uses the new parent node for the cue', (
      t,
    ) async {
      final replacement = _AuditFocus();
      addTearDown(replacement.dispose);
      final f = _Fixture(t, position: 5000);
      await f.mount();
      expect(t.widget<SkipPill>(skip).focusNode, isNot(same(replacement)));
      f.focusTarget.value = replacement;
      await t.pumpAndSettle();
      replacement.requestFocus();
      await t.pump();
      expect(t.widget<SkipPill>(skip).focusNode, same(replacement));
      expect(replacement.hasPrimaryFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(f.controller.seeks, [const Duration(seconds: 10)]);
      await f.unmount();
    });

    testWidgets(
      'P496 switching to a new borrowed node retires the old key target',
      (t) async {
        final first = _AuditFocus();
        final second = _AuditFocus();
        addTearDown(first.dispose);
        addTearDown(second.dispose);
        final f = _Fixture(t, position: 5000, focus: first);
        await f.mount();
        expect(first.parent, isNotNull);
        f.focusTarget.value = second;
        await t.pumpAndSettle();
        expect(first.parent, isNull);
        expect(second.parent, isNotNull);
        await f.unmount();
        expect(first.disposals + second.disposals, 0);
      },
    );

    testWidgets(
      'P497 exiting never disposes a previously borrowed focus node',
      (t) async {
        final borrowed = _AuditFocus();
        addTearDown(borrowed.dispose);
        final f = _Fixture(t, position: 5000, focus: borrowed);
        await f.mount();
        f.focusTarget.value = null;
        await t.pumpAndSettle();
        await f.unmount();
        expect(borrowed.disposals, 0);
      },
    );

    testWidgets('P498 the Arabic prompt stays readable over a bright frame', (
      t,
    ) async {
      final f = _Fixture(t, position: 5000);
      await f.mount();
      final ink = t.widget<Ink>(
        find.descendant(of: skip, matching: find.byType(Ink)),
      );
      final scrim = (ink.decoration as BoxDecoration).color!;
      final composited = Color.alphaBlend(scrim, Colors.white);
      final contrast = 1.05 / (composited.computeLuminance() + 0.05);
      debugPrintSynchronously(
        'SKIP_CONTRAST overWhite=${contrast.toStringAsFixed(2)}',
      );
      expect(contrast, greaterThanOrEqualTo(4.5));
      await f.unmount();
    });

    testWidgets('P499 a seekable native credits button still advances once', (
      t,
    ) async {
      final f = _Fixture(t, startNative: true, videoView: true);
      f.segments.value = [outro];
      await f.mount();
      await f.nativeTick(84000);
      await t.tap(skip);
      await t.tap(skip);
      expect(f.controller.seeks, [const Duration(seconds: 98)]);
      expect(f.controller.nextOverlayRequests, 1);
      await f.unmount();
    });

    testWidgets('P500 a native capability hint cannot hide a MediaKit recap', (
      t,
    ) async {
      final f = _Fixture(t, position: 13000, seekable: false);
      await f.mount();
      expect(t.widget<SkipPill>(skip).label, f.labels.skipRecap);
      f.controller.setSeekable(true);
      await t.pumpAndSettle();
      expect(f.active, [true]);
      await t.tap(skip);
      expect(f.controller.seeks, [const Duration(seconds: 16)]);
      await f.unmount();
    });
  });
}

import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/widgets/next_airing_chip.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const _quiesce = bool.fromEnvironment(
  'AW_AIRING_QUIESCENT',
  defaultValue: true,
);
const _soon = 'الحلقة القادمة بعد أقل من دقيقة';
const _released = 'الحلقة القادمة متاحة';

NextAiring _airingAt(DateTime time) =>
    NextAiring(episode: 6, unixTime: time.millisecondsSinceEpoch ~/ 1000);

class _Polls {
  int scheduled = 0;
  int fired = 0;
  final intervals = <Duration>[];

  Future<void> watch(Future<void> Function() action) => runZoned(
    action,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        // Both stock and candidate run the actual NextAiringChip. Ignore
        // unrelated framework timers (including Navigator and test pumps).
        if (!StackTrace.current.toString().contains(
          '_NextAiringChipState._schedule',
        )) {
          return parent.createTimer(zone, duration, callback);
        }
        scheduled++;
        intervals.add(duration);
        return parent.createTimer(zone, duration, () {
          fired++;
          callback();
        });
      },
    ),
  );
}

class _Fixture {
  _Fixture(NextAiring initial) : airing = ValueNotifier(initial);
  final ValueNotifier<NextAiring> airing;
  final boundary = GlobalKey();
  final navigator = GlobalKey<NavigatorState>();

  Widget app({Locale locale = const Locale('ar', 'JO')}) => MaterialApp(
    navigatorKey: navigator,
    debugShowCheckedModeBanner: false,
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    theme: ThemeData.dark(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: child!,
    ),
    home: Scaffold(
      body: Center(
        child: RepaintBoundary(
          key: boundary,
          child: ValueListenableBuilder<NextAiring>(
            valueListenable: airing,
            builder: (_, next, _) => NextAiringChip(nextAiring: next),
          ),
        ),
      ),
    ),
  );

  void cover({required bool opaque}) {
    unawaited(
      navigator.currentState!.push<void>(
        PageRouteBuilder<void>(
          opaque: opaque,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => opaque
              ? const ColoredBox(color: Colors.black)
              : const SizedBox.expand(),
        ),
      ),
    );
  }

  bool isOnstage(WidgetTester tester) => TickerMode.getValuesNotifier(
    tester.element(find.byKey(kNextAiringChipKey, skipOffstage: false)),
  ).value.enabled;

  Future<String> raster(WidgetTester tester) async {
    final layer = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(boundary),
    );
    return (await tester.runAsync(() async {
      final image = await layer.toImage();
      try {
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        return sha256.convert(data.buffer.asUint8List()).toString();
      } finally {
        image.dispose();
      }
    }))!;
  }
}

void _lifecycle(WidgetTester tester, Iterable<AppLifecycleState> sequence) {
  for (final state in sequence) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

void main() {
  testWidgets(
    'opaque routes park the actual chip; transparent and inactive remain live',
    (tester) async {
      final counts = _Polls();
      await counts.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final now = DateTime.now().toUtc();
        final fixture = _Fixture(
          _airingAt(now.add(const Duration(seconds: 48))),
        );
        addTearDown(fixture.airing.dispose);
        await tester.pumpWidget(fixture.app());
        expect(fixture.isOnstage(tester), isTrue);
        final chip = find.byKey(kNextAiringChipKey);
        expect(find.text(_soon), findsOneWidget);
        expect(MediaQuery.disableAnimationsOf(tester.element(chip)), isTrue);
        final rasters = [await fixture.raster(tester)];
        final before = counts.fired;
        await tester.pump(const Duration(seconds: 6));
        final visible = counts.fired - before;
        expect(visible, 6);
        expect(find.text(_soon), findsOneWidget);

        fixture.cover(opaque: false);
        await tester.pump();
        expect(fixture.isOnstage(tester), isTrue);
        _lifecycle(tester, [AppLifecycleState.inactive]);
        final inactiveStart = counts.fired;
        await tester.pump(const Duration(seconds: 5));
        expect(counts.fired - inactiveStart, 5);
        rasters.add(await fixture.raster(tester));
        fixture.navigator.currentState!.pop();
        await tester.pump();
        _lifecycle(tester, [AppLifecycleState.resumed]);

        fixture.cover(opaque: true);
        await tester.pump();
        expect(fixture.isOnstage(tester), isFalse);
        final opaqueStart = counts.fired;
        await tester.pump(const Duration(seconds: 20));
        final opaque = counts.fired - opaqueStart;
        expect(opaque, _quiesce ? 0 : 20);
        fixture.navigator.currentState!.pop();
        await tester.pump();
        expect(fixture.isOnstage(tester), isTrue);
        final revealedStart = counts.fired;
        await tester.pump(const Duration(seconds: 4));
        expect(counts.fired - revealedStart, 4);
        expect(find.text(_soon), findsOneWidget);
        rasters.add(await fixture.raster(tester));
        expect(rasters.toSet().length, 1);

        final hiddenStart = counts.fired;
        _lifecycle(tester, [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]);
        await tester.pump(const Duration(seconds: 20));
        final hidden = counts.fired - hiddenStart;
        expect(hidden, _quiesce ? 0 : 20);
        _lifecycle(tester, [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        final exitStart = counts.fired;
        await tester.pump(const Duration(seconds: 3));
        expect(counts.fired - exitStart, 3);
        expect(find.text(_soon), findsOneWidget);
        expect(await fixture.raster(tester), rasters.first);
        expect(
          counts.intervals.every((each) => each == const Duration(seconds: 1)),
          isTrue,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        final cleanup = counts.fired;
        await tester.pump(const Duration(seconds: 5));
        _lifecycle(tester, [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.resumed,
        ]);
        await tester.pump(const Duration(seconds: 5));
        expect(counts.fired, cleanup);
        expect(tester.takeException(), isNull);
        print(
          'NEXT_AIRING_WAKEUP near visible=$visible inactive=5 opaque=$opaque background=$hidden revealed=4 resumed=3',
        );
        print('NEXT_AIRING_RASTER last-minute ${rasters.join(',')}');
      });
    },
  );

  testWidgets(
    'replacement while hidden checks wall time and does not relatch expiry',
    (tester) async {
      final counts = _Polls();
      await counts.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final future = DateTime.now().toUtc().add(
          const Duration(days: 1, hours: 3),
        );
        final fixture = _Fixture(_airingAt(future.toLocal()));
        addTearDown(fixture.airing.dispose);
        await tester.pumpWidget(fixture.app());
        expect(find.text('الحلقة القادمة بعد يوم'), findsOneWidget);
        expect(counts.intervals.last, const Duration(seconds: 30));
        final visibleStart = counts.fired;
        await tester.pump(const Duration(minutes: 1));
        expect(counts.fired - visibleStart, 2);
        final expectedDay = await fixture.raster(tester);
        fixture.cover(opaque: true);
        await tester.pump();
        expect(fixture.isOnstage(tester), isFalse);
        final hiddenStart = counts.fired;
        await tester.pump(const Duration(minutes: 2));
        final behind = counts.fired - hiddenStart;
        expect(behind, _quiesce ? 0 : 4);

        // UTC/offset inputs represent the same absolute air date; changing the
        // local formatting and theme must not alter the duration projection.
        fixture.airing.value = _airingAt(future);
        await tester.pumpWidget(fixture.app(locale: const Locale('ar')));
        final expired = DateTime.now().toUtc().add(const Duration(seconds: 2));
        fixture.airing.value = _airingAt(expired.toLocal());
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2200)),
        );
        fixture.navigator.currentState!.pop();
        await tester.pump();
        expect(fixture.isOnstage(tester), isTrue);
        if (_quiesce) expect(find.text(_released), findsOneWidget);
        // The stock polling cadence can take one tick after reveal.
        await tester.pump(const Duration(seconds: 1));
        expect(find.text(_released), findsOneWidget);
        final expiredHash = await fixture.raster(tester);
        final done = counts.fired;
        await tester.pump(const Duration(seconds: 4));
        expect(counts.fired, done);

        fixture.airing.value = _airingAt(future);
        await tester.pump();
        expect(find.text('الحلقة القادمة بعد يوم'), findsOneWidget);
        expect(await fixture.raster(tester), expectedDay);
        expect(counts.intervals.last, const Duration(seconds: 30));
        final restart = counts.fired;
        await tester.pump(const Duration(seconds: 30));
        expect(counts.fired - restart, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
        print('NEXT_AIRING_WAKEUP days visible=2 opaque=$behind restarted=1');
        print('NEXT_AIRING_RASTER days $expectedDay,$expiredHash');
      });
    },
  );
}

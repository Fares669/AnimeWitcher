import 'package:animewitcher/shared/widgets/card_flight.dart';
// Match the app's Material route.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const _size = Size(390, 844);
const _slot = ValueKey('registry-source-slot');
const _page = ValueKey('registry-destination');
final _clip = find.byKey(const ValueKey('card-flight-clip'));
final _lift = find.byKey(const ValueKey('card-flight-lift'));

RRect? _clipNow(WidgetTester t) =>
    t.widget<ClipRRect>(_clip).clipper?.getClip(t.getSize(_clip));

class _RegistryFixture {
  _RegistryFixture({this.reduced = false});

  final bool reduced;
  final current = ValueNotifier<String?>('original');
  final Stopwatch scanTime = Stopwatch();
  int checks = 0;
  int itemsRead = 0;

  final inventory = ['original', ...List.generate(5000, (i) => 'work-$i')];

  late final registry = CardFlightSourceRegistry((identity) {
    checks++;
    scanTime.start();
    var matches = 0;
    for (final item in inventory) {
      itemsRead++;
      if (item == identity) matches++;
    }
    scanTime.stop();
    return matches == 1;
  });

  RenderOpacity render(WidgetTester t) =>
      t.renderObject<RenderOpacity>(find.byKey(_slot, skipOffstage: false));

  Future<void> mount(WidgetTester t) async {
    t.view.physicalSize = _size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    addTearDown(current.dispose);
    addTearDown(registry.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: child!,
        ),
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: current,
            builder: (_, identity, _) => Align(
              alignment: const Alignment(-.7, -.3),
              child: identity == null
                  ? const SizedBox(width: 135, height: 150)
                  : CardFlightSource(
                      key: _slot,
                      registry: registry,
                      identity: identity,
                      child: Builder(
                        builder: (context) => GestureDetector(
                          onTap: () => CardFlight.run(
                            context,
                            () => Navigator.of(context).push(
                              CardFlight.route<void>(
                                builder: (_) => const Scaffold(
                                  key: _page,
                                  backgroundColor: Colors.blue,
                                  body: SizedBox.expand(),
                                ),
                              ),
                            ),
                          ),
                          child: SizedBox(
                            width: 135,
                            height: 150,
                            child: ColoredBox(
                              color: switch (identity) {
                                'original' => Colors.red,
                                'remount' => Colors.amber,
                                _ => Colors.green,
                              },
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
    await t.pumpAndSettle();
  }

  Future<void> enter(WidgetTester t) async {
    await t.tap(find.byKey(_slot));
    await t.pumpAndSettle();
    expect(find.byKey(_page), findsOneWidget);
  }

  Future<void> back(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await t.pump();
    await t.pump(const Duration(milliseconds: 125));
  }
}

void main() {
  testWidgets('recycling the same render box does not lend the new work', (
    t,
  ) async {
    final fixture = _RegistryFixture();
    await fixture.mount(t);
    final originalBox = fixture.render(t);
    await fixture.enter(t);
    fixture.current.value = 'work-0';
    await t.pumpAndSettle();
    expect(fixture.render(t), same(originalBox));
    expect(originalBox.attached, isTrue);
    await fixture.back(t);
    final clip = _clipNow(t)!.outerRect;
    final viewport = t.getSize(_clip);
    expect(
      (clip.center - viewport.center(Offset.zero)).distance,
      lessThan(.001),
    );
    expect(clip.width, inExclusiveRange(0, viewport.width));
    expect(_lift, findsNothing);
    expect(originalBox.opacity, 1);
    await t.pumpAndSettle();
    expect(find.byKey(_page), findsNothing);
    expect(fixture.checks, 1, reason: 'no lookups for an unrelated source');
  });

  testWidgets('a scoped remount after Back starts never changes its target', (
    t,
  ) async {
    final fixture = _RegistryFixture();
    await fixture.mount(t);
    final box = fixture.render(t);
    await fixture.enter(t);
    await fixture.back(t);
    final clip = _clipNow(t)!;
    fixture.current.value = null;
    await t.pump();
    expect(_clipNow(t), clip);
    await t.pump(const Duration(milliseconds: 8));
    expect(box.attached, isFalse);
    final redirect = _clipNow(t)!;
    expect(redirect.width, lessThan(clip.width));
    fixture.current.value = 'original';
    await t.pump(const Duration(milliseconds: 24));
    expect(fixture.render(t), isNot(same(box)));
    expect(fixture.render(t).opacity, 1);
    expect(_clipNow(t)!.width, lessThan(redirect.width));
    expect(_lift, findsNothing);
    await t.pumpAndSettle();
    expect(fixture.checks, 1, reason: 'never resolve again on a Back tick');
  });

  testWidgets('a long shelf only checks uniqueness once on an ordinary trip', (
    t,
  ) async {
    final fixture = _RegistryFixture();
    await fixture.mount(t);
    expect(fixture.itemsRead, 0);
    fixture.current.value = null;
    await t.pumpAndSettle();
    fixture.current.value = 'original';
    await t.pumpAndSettle();
    expect(fixture.itemsRead, 0, reason: 'an idle registry has no inventory');
    await fixture.enter(t);
    await fixture.back(t);
    expect(_clipNow(t), isNotNull);
    await t.pumpAndSettle();
    expect(fixture.checks, 1);
    expect(fixture.itemsRead, 5001);
    debugPrint(
      'CARD_SOURCE_LONG_SHELF reads=${fixture.itemsRead} '
      'passes=${fixture.checks} predicate_us=${fixture.scanTime.elapsedMicroseconds}',
    );
    fixture.current.value = null;
    await t.pumpAndSettle();
    fixture.current.value = 'original';
    await t.pumpAndSettle();
    expect(fixture.itemsRead, 5001);
  });

  testWidgets('reduced motion never registers a remount watch', (t) async {
    final fixture = _RegistryFixture(reduced: true);
    await fixture.mount(t);
    await fixture.enter(t);
    fixture.current.value = null;
    await t.pumpAndSettle();
    fixture.current.value = 'original';
    await t.pumpAndSettle();
    await fixture.back(t);
    expect(find.byKey(_page), findsNothing);
    expect(_clip, findsNothing);
    expect(fixture.render(t).opacity, 1);
    expect(fixture.checks, 0);
  });
}

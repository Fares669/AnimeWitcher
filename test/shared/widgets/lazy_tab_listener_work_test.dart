import 'package:animewitcher/shared/widgets/underline_segment_tabs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _ObservedAnimation extends Animation<double> {
  _ObservedAnimation(this.parent);

  final Animation<double> parent;
  final registered = <VoidCallback, VoidCallback>{};
  int callbacks = 0;

  @override
  double get value => parent.value;
  @override
  AnimationStatus get status => parent.status;

  @override
  void addListener(VoidCallback listener) {
    void wrapped() {
      callbacks++;
      listener();
    }

    registered[listener] = wrapped;
    parent.addListener(wrapped);
  }

  @override
  void removeListener(VoidCallback listener) {
    final wrapped = registered.remove(listener);
    if (wrapped != null) parent.removeListener(wrapped);
  }

  @override
  void addStatusListener(AnimationStatusListener listener) =>
      parent.addStatusListener(listener);
  @override
  void removeStatusListener(AnimationStatusListener listener) =>
      parent.removeStatusListener(listener);
}

class _ObservedController extends TabController {
  _ObservedController({int initialIndex = 0})
    : super(length: 4, vsync: const TestVSync(), initialIndex: initialIndex) {
    observed = _ObservedAnimation(super.animation!);
  }

  late final _ObservedAnimation observed;

  @override
  Animation<double>? get animation => super.animation == null ? null : observed;
}

Widget _tabs(_ObservedController controller, List<int> builds) => MaterialApp(
  home: Column(
    children: [
      for (var index = 0; index < 4; index++)
        LazyTabChild(
          controller: controller,
          index: index,
          builder: (_) {
            builds[index]++;
            return Text('tab content $index');
          },
        ),
    ],
  ),
);

Future<void> _animate(
  WidgetTester tester,
  TabController owner,
  int index,
) async {
  owner.animateTo(index, duration: const Duration(milliseconds: 120));
  await tester.pump();
  for (var frame = 0; frame < 6; frame++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets(
    'visited catalog tabs leave only still-needed animation callbacks',
    (tester) async {
      final controller = _ObservedController();
      addTearDown(controller.dispose);
      final builds = [0, 0, 0, 0];
      await tester.pumpWidget(_tabs(controller, builds));
      expect(builds, [1, 0, 0, 0]);
      final initialSubscriptions = controller.observed.registered.length;
      for (final index in [1, 2, 3]) {
        await _animate(tester, controller, index);
        expect(find.text('tab content $index'), findsOneWidget);
      }
      expect(builds, [1, 1, 1, 1]);
      final settledSubscriptions = controller.observed.registered.length;
      controller.observed.callbacks = 0;
      for (final index in [0, 1, 2, 3]) {
        await _animate(tester, controller, index);
      }
      final settledCallbacks = controller.observed.callbacks;
      debugPrint(
        'NAV0778 first_subscriptions=$initialSubscriptions settled_subscriptions=$settledSubscriptions revisiting_callbacks=$settledCallbacks',
      );
      const stock = bool.fromEnvironment('NAV_BATCH22_STOCK');
      expect(initialSubscriptions, stock ? 4 : 3);
      expect(settledSubscriptions, stock ? 4 : 0);
      expect(settledCallbacks, stock ? greaterThan(0) : 0);
      expect(builds, [1, 1, 1, 1]);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(controller.observed.registered, isEmpty);
    },
  );

  testWidgets('an unvisited tab listens to its replacement controller', (
    tester,
  ) async {
    // Older builds never move the subscription; this is a paired lifetime
    // regression rather than part of the stock work-count fixture.
    if (const bool.fromEnvironment('NAV_BATCH22_STOCK')) return;
    final initial = _ObservedController();
    final replacement = _ObservedController();
    addTearDown(initial.dispose);
    addTearDown(replacement.dispose);
    final builds = [0, 0, 0, 0];
    await tester.pumpWidget(_tabs(initial, builds));
    expect(initial.observed.registered.length, 3);
    await tester.pumpWidget(_tabs(replacement, builds));
    expect(initial.observed.registered, isEmpty);
    expect(replacement.observed.registered.length, 3);
    await _animate(tester, replacement, 1);
    expect(find.text('tab content 1'), findsOneWidget);
    expect(replacement.observed.registered.length, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(replacement.observed.registered, isEmpty);
  });
}

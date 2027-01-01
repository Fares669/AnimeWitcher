import 'dart:async';

import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/shared/widgets/desktop_scroll_wrapper.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Rail {
  _Rail(int initialCount) : cards = ValueNotifier(initialCount);

  final ValueNotifier<int> cards;
  final ScrollController scroll = ScrollController();

  void dispose() {
    cards.dispose();
    scroll.dispose();
  }
}

class _TraceScrollController extends ScrollController {
  final _listeners = <VoidCallback, VoidCallback>{};
  int dispatches = 0;

  int get listenerCount => _listeners.length;

  @override
  void addListener(VoidCallback listener) {
    assert(!_listeners.containsKey(listener));
    final wrapped = () {
      dispatches++;
      listener();
    };
    _listeners[listener] = wrapped;
    super.addListener(wrapped);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(_listeners.remove(listener) ?? listener);
  }
}

typedef _ArrowConfig = ({
  _TraceScrollController controller,
  bool? showButtons,
});

Future<void> _mountTracedRail(
  WidgetTester t, {
  required ValueNotifier<_ArrowConfig> config,
  required Future<DeviceProfile> profile,
}) async {
  await t.pumpWidget(
    ProviderScope(
      overrides: [deviceProfileProvider.overrideWith((_) => profile)],
      child: MaterialApp(
        scrollBehavior: const MaterialScrollBehavior().copyWith(
          scrollbars: false,
        ),
        home: Scaffold(
          body: Center(
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: SizedBox(
                width: 440,
                height: 100,
                child: ValueListenableBuilder<_ArrowConfig>(
                  valueListenable: config,
                  builder: (_, value, _) => DesktopScrollWrapper(
                    controller: value.controller,
                    showButtons: value.showButtons,
                    scrollAmount: 120,
                    child: SingleChildScrollView(
                      key: ObjectKey(value.controller),
                      scrollDirection: Axis.horizontal,
                      controller: value.controller,
                      physics: const ClampingScrollPhysics(),
                      child: const SizedBox(width: 840, height: 100),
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

void _moveEightTimes(_TraceScrollController controller) {
  controller.jumpTo(0);
  controller.dispatches = 0;
  for (var i = 1; i <= 8; i++) {
    controller.jumpTo(i * 20.0);
  }
  expect(controller.offset, 160);
}

final _left = find.byIcon(Icons.chevron_left);
final _right = find.byIcon(Icons.chevron_right);
final _rail = find.byType(PagedRail);

Future<_Rail> _mount(WidgetTester t, int initialCount) async {
  final model = _Rail(initialCount);
  addTearDown(model.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        deviceProfileProvider.overrideWith(
          (_) async => const DeviceProfile(isDesktopOS: true),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Center(
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: SizedBox(
                width: 440,
                height: 100,
                child: ValueListenableBuilder<int>(
                  valueListenable: model.cards,
                  builder: (context, count, _) => DesktopScrollWrapper(
                    controller: model.scroll,
                    scrollAmount: 120,
                    showButtons: true,
                    child: PagedRail(
                      controller: model.scroll,
                      itemExtent: 120,
                      itemCount: count,
                      physics: const ClampingScrollPhysics(),
                      itemBuilder: (_, index) =>
                          Center(child: Text('بطاقة ${index + 1}')),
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
  expect(model.scroll.position.axisDirection, AxisDirection.left);
  expect(t.takeException(), isNull);
  return model;
}

void _arrows({required bool left, required bool right}) {
  expect(_left.hitTestable(), left ? findsOneWidget : findsNothing);
  expect(_right.hitTestable(), right ? findsOneWidget : findsNothing);
}

void _currentRtlEdges(ScrollController controller) {
  final position = controller.position;
  expect(position.axisDirection, AxisDirection.left);
  _arrows(
    left: position.pixels < position.maxScrollExtent,
    right: position.pixels > position.minScrollExtent,
  );
}

void main() {
  testWidgets('hidden touch arrows do no scroll work and track the active rail only', (t) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = previousPlatform);

    final first = _TraceScrollController();
    final second = _TraceScrollController();
    final config = ValueNotifier<_ArrowConfig>((
      controller: first,
      showButtons: null,
    ));
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    addTearDown(config.dispose);
    await _mountTracedRail(
      t,
      config: config,
      profile: Future<DeviceProfile>.value(const DeviceProfile()),
    );

    _arrows(left: false, right: false);
    expect(first.listenerCount, 0);
    _moveEightTimes(first);
    expect(first.dispatches, 0);
    await t.pumpAndSettle();

    // The same rail can show arrows on a larger layout. Its current metrics
    // must be sampled again even when no scroll notification has arrived.
    config.value = (controller: first, showButtons: true);
    await t.pumpAndSettle();
    expect(first.listenerCount, 1);
    _currentRtlEdges(first);
    first.jumpTo(0);
    await t.pumpAndSettle();
    _arrows(left: true, right: false);
    _moveEightTimes(first);
    expect(first.dispatches, 8);
    await t.pumpAndSettle();
    _arrows(left: true, right: true);
    first.jumpTo(first.position.maxScrollExtent);
    await t.pumpAndSettle();
    _arrows(left: false, right: true);

    // Replacing the controller removes the old listener and re-probes the
    // new one. Its initial RTL edge is the opposite of the previous rail.
    config.value = (controller: second, showButtons: true);
    await t.pumpAndSettle();
    expect(first.listenerCount, 0);
    expect(second.listenerCount, 1);
    expect(second.offset, 0);
    _arrows(left: true, right: false);

    config.value = (controller: second, showButtons: false);
    await t.pumpAndSettle();
    expect(second.listenerCount, 0);
    _arrows(left: false, right: false);
    _moveEightTimes(second);
    expect(second.dispatches, 0);
    await t.pumpAndSettle();

    config.value = (controller: second, showButtons: true);
    await t.pumpAndSettle();
    expect(second.listenerCount, 1);
    _currentRtlEdges(second);
    second.jumpTo(second.position.maxScrollExtent);
    await t.pumpAndSettle();
    _arrows(left: false, right: true);

    await t.pumpWidget(const SizedBox.shrink());
    expect(second.listenerCount, 0);
    expect(t.takeException(), isNull);
  });

  testWidgets('late TV profile retires arrow listener despite explicit desktop buttons', (t) async {
    final controller = _TraceScrollController();
    final profile = Completer<DeviceProfile>();
    final config = ValueNotifier<_ArrowConfig>((
      controller: controller,
      showButtons: true,
    ));
    addTearDown(controller.dispose);
    addTearDown(config.dispose);
    await _mountTracedRail(t, config: config, profile: profile.future);
    // Before device information resolves the existing explicit policy applies.
    expect(controller.listenerCount, 1);
    _arrows(left: true, right: false);

    profile.complete(const DeviceProfile(isTv: true));
    await t.pumpAndSettle();
    expect(controller.listenerCount, 0);
    _arrows(left: false, right: false);
    _moveEightTimes(controller);
    expect(controller.dispatches, 0);
    await t.pumpAndSettle();
    expect(controller.offset, 160);
    _arrows(left: false, right: false);
    expect(t.takeException(), isNull);

    await t.pumpWidget(const SizedBox.shrink());
    expect(controller.listenerCount, 0);
  });

  testWidgets(
    'F10K-040 a stationary desktop rail updates arrows as cards arrive or fit',
    (t) async {
      final model = await _mount(t, 2);
      expect(model.scroll.position.maxScrollExtent, 0);
      expect(model.scroll.offset, 0);
      _arrows(left: false, right: false);

      var offsetChanges = 0;
      void observeOffset() => offsetChanges++;
      model.scroll.addListener(observeOffset);
      model.cards.value = 6;
      await t.pumpAndSettle();
      expect(model.scroll.position.maxScrollExtent, 280);
      expect(model.scroll.offset, 0);
      expect(offsetChanges, 0);
      expect(
        _left.hitTestable(),
        findsOneWidget,
        reason: '280dp became scrollable at an unchanged offset of 0.',
      );
      expect(t.getCenter(_left).dx, lessThan(t.getCenter(_rail).dx));
      expect(_right.hitTestable(), findsNothing);

      model.cards.value = 2;
      await t.pumpAndSettle();
      expect(model.scroll.position.maxScrollExtent, 0);
      expect(model.scroll.offset, 0);
      expect(offsetChanges, 0);
      _arrows(left: false, right: false);
      model.scroll.removeListener(observeOffset);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'F10K-041 normal RTL arrow clicks still scroll one existing card stride',
    (t) async {
      final model = await _mount(t, 6);
      expect(model.scroll.offset, 0);
      _arrows(left: true, right: false);

      await t.tap(_left);
      await t.pumpAndSettle();
      expect(model.scroll.offset, 120);
      _arrows(left: true, right: true);

      await t.tap(_right);
      await t.pumpAndSettle();
      expect(model.scroll.offset, 0);
      _arrows(left: true, right: false);
      expect(t.takeException(), isNull);
    },
  );
}

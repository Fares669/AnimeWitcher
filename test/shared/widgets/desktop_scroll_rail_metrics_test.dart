import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/shared/widgets/desktop_scroll_wrapper.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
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

void main() {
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

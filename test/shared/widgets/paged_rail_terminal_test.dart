import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:flutter/gestures.dart';
// Use the same Material facade as PagedRail.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final direction in TextDirection.values) {
    testWidgets(
      'PagedRail keeps the last partial stride and still snaps within $direction',
      (t) async {
        final controller = ScrollController(initialScrollOffset: 500);
        addTearDown(controller.dispose);
        await t.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: direction,
              child: Align(
                child: SizedBox(
                  width: 380,
                  height: 120,
                  child: PagedRail(
                    controller: controller,
                    itemExtent: 100,
                    itemCount: 10,
                    itemBuilder: (_, index) => ColoredBox(
                      key: ValueKey(index),
                      color: index.isEven ? Colors.blue : Colors.amber,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final rail = find.byType(PagedRail);
        final sign = direction == TextDirection.rtl ? 1.0 : -1.0;

        Future<void> drag(double distance) async {
          final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
          await mouse.down(t.getCenter(rail));
          await mouse.moveBy(Offset(sign * distance, 0));
          await t.pump();
          await mouse.up();
          await t.pumpAndSettle();
        }

        await drag(164);
        expect(controller.position.maxScrollExtent, 620);
        expect(controller.offset, 620);
        final end = t.getRect(find.byKey(const ValueKey(9)));
        expect(t.getRect(rail).intersect(end), end);
        await drag(-86);
        expect(controller.offset, 500);
      },
    );
  }
}

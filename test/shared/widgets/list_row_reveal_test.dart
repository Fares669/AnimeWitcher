import 'package:animewitcher/shared/widgets/list_row_reveal.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _Progress extends AnimationController {
  _Progress(TickerProvider vsync) : super(vsync: vsync);

  var listeners = 0;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    listeners++;
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    listeners--;
  }
}

void main() {
  testWidgets('row follows just the current reveal, without a tick build', (
    tester,
  ) async {
    final a = _Progress(tester)..value = .25;
    final b = _Progress(tester)..value = .5;
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    const key = ValueKey('row');
    const content = SizedBox(key: key, width: 140, height: 100);
    final row = find.byKey(key);
    Widget fixture(_Progress? animation) => Center(
      child: RepaintBoundary(
        child: ListRowReveal.wrap(
          animation: animation,
          begin: const Offset(0, -.1),
          child: content,
        ),
      ),
    );

    await tester.pumpWidget(fixture(a));
    final origin = tester.getTopLeft(row);
    final view = tester.renderObject(row);
    final listeners = a.listeners;
    expect(listeners, isPositive);

    await tester.pumpWidget(fixture(b));
    expect(a.listeners, 0);
    expect(b.listeners, listeners);
    expect(tester.renderObject(row), same(view));
    expect(tester.getTopLeft(row), origin + const Offset(0, 2.5));

    final previous = debugOnRebuildDirtyWidget;
    final rebuilt = <String>[];
    debugOnRebuildDirtyWidget = (element, _) {
      rebuilt.add(element.widget.runtimeType.toString());
    };
    try {
      b.value = .8;
      a.value = 1;
      await tester.pump();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(rebuilt, isEmpty);
    expect(tester.getTopLeft(row), origin + const Offset(0, 5.5));
    expect(tester.renderObject(row), same(view));

    await tester.pumpWidget(fixture(null));
    expect(b.listeners, 0);
    expect(find.byType(FadeTransition), findsNothing);
    expect(tester.getTopLeft(row), origin + const Offset(0, 7.5));
  });
}

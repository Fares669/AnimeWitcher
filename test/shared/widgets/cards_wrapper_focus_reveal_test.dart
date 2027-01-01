import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderObject;
import 'package:flutter_test/flutter_test.dart';

typedef _Reveal = ({
  RenderObject target,
  double alignment,
  Duration duration,
  Curve curve,
});

class _TraceController extends ScrollController {
  final reveals = <_Reveal>[];

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _TracePosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    reveals: reveals,
  );
}

class _TracePosition extends ScrollPositionWithSingleContext {
  _TracePosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    super.initialPixels,
    super.keepScrollOffset,
    required this.reveals,
  });

  final List<_Reveal> reveals;

  @override
  Future<void> ensureVisible(
    RenderObject object, {
    double alignment = 0,
    Duration duration = Duration.zero,
    Curve curve = Curves.ease,
    ScrollPositionAlignmentPolicy alignmentPolicy =
        ScrollPositionAlignmentPolicy.explicit,
    RenderObject? targetRenderObject,
  }) {
    reveals.add((
      target: object,
      alignment: alignment,
      duration: duration,
      curve: curve,
    ));
    return super.ensureVisible(
      object,
      alignment: alignment,
      duration: duration,
      curve: curve,
      alignmentPolicy: alignmentPolicy,
      targetRenderObject: targetRenderObject,
    );
  }
}

void main() {
  testWidgets('rapid A-B-A focus reveals only the currently focused card', (
    tester,
  ) async {
    final manager = FocusManager.instance;
    final oldHighlightStrategy = manager.highlightStrategy;
    manager.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => manager.highlightStrategy = oldHighlightStrategy);

    final a = FocusNode(debugLabel: 'A');
    final aChild = FocusNode(debugLabel: 'A child');
    final b = FocusNode(debugLabel: 'B');
    final outside = FocusNode(debugLabel: 'Navigation outside cards');
    final controller = _TraceController();
    final title = ValueNotifier('A');
    addTearDown(a.dispose);
    addTearDown(aChild.dispose);
    addTearDown(b.dispose);
    addTearDown(outside.dispose);
    addTearDown(controller.dispose);
    addTearDown(title.dispose);

    const aKey = ValueKey('card-a');
    const bKey = ValueKey('card-b');
    const railKey = ValueKey('rail');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Focus(focusNode: outside, child: const Text('Navigation')),
                SizedBox(
                  width: 240,
                  height: 100,
                  child: SingleChildScrollView(
                    key: railKey,
                    controller: controller,
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        const SizedBox(width: 120, height: 100),
                        SizedBox(
                          width: 120,
                          height: 100,
                          child: ValueListenableBuilder<String>(
                            valueListenable: title,
                            builder: (context, value, _) => CardsWrapper(
                              key: aKey,
                              focusNode: a,
                              onTap: () {},
                              child: Focus(
                                focusNode: aChild,
                                child: Center(child: Text(value)),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 120,
                          height: 100,
                          child: CardsWrapper(
                            key: bKey,
                            focusNode: b,
                            onTap: () {},
                            child: const Center(child: Text('B')),
                          ),
                        ),
                        const SizedBox(width: 120, height: 100),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.reveals.clear();

    void focus(FocusNode node) {
      node.requestFocus();
      // Resolve the focus changes without painting intervening frames or
      // involving traversal's separate scroll request.
      manager.applyFocusChangesIfNeeded();
      expect(manager.primaryFocus, same(node));
    }

    void expectSingleReveal(Key key) {
      final reveal = controller.reveals.single;
      expect(
        reveal.target,
        same(tester.element(find.byKey(key)).findRenderObject()),
      );
      expect(reveal.alignment, .5);
      expect(reveal.duration, const Duration(milliseconds: 380));
      expect(reveal.curve, Curves.fastOutSlowIn);
      expect(
        tester.getCenter(find.byKey(key)).dx,
        closeTo(tester.getCenter(find.byKey(railKey)).dx, .1),
      );
    }

    // A owns focus via a child: the current card must still center, and a
    // rebuild of its content before paint must not lose that final reveal.
    focus(aChild);
    expect(a.hasFocus, isTrue);
    focus(b);
    focus(aChild);
    title.value = 'Updated A';
    expect(controller.reveals, isEmpty);
    await tester.pumpAndSettle();
    expect(manager.primaryFocus, same(aChild));
    expectSingleReveal(aKey);

    // A normal subsequent D-pad/keyboard focus change still centers B.
    controller.reveals.clear();
    focus(b);
    await tester.pumpAndSettle();
    expectSingleReveal(bKey);

    // A focus request superseded by navigation outside the row must not
    // move the rail or start an obsolete card animation.
    final offset = controller.offset;
    controller.reveals.clear();
    focus(aChild);
    focus(outside);
    await tester.pumpAndSettle();
    expect(controller.reveals, isEmpty);
    expect(controller.offset, offset);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}

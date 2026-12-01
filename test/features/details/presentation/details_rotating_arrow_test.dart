import 'package:animewitcher/features/details/presentation/widgets/details_rotating_arrow.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _turns(WidgetTester tester, Finder arrow) => tester
    .widget<RotationTransition>(
      find.descendant(of: arrow, matching: find.byType(RotationTransition)),
    )
    .turns
    .value;

void main() {
  testWidgets('the arrow matches native ExpansionTile even when reversed', (
    tester,
  ) async {
    final controller = ExpansibleController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              ExpansionTile(
                controller: controller,
                title: const Text('Other names'),
                children: const [Text('Another title')],
              ),
              ListenableBuilder(
                listenable: controller,
                builder: (_, _) => DetailsRotatingArrow(
                  icon: Icons.keyboard_arrow_down_rounded,
                  flipped: controller.isExpanded,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final native = find.byType(ExpansionTile);
    final arrow = find.byType(DetailsRotatingArrow);
    expect(_turns(tester, arrow), 0);

    controller.expand();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final halfway = _turns(tester, arrow);
    expect(halfway, allOf(greaterThan(0), lessThan(0.5)));
    expect(halfway, closeTo(_turns(tester, native), 0.0001));

    controller.collapse();
    await tester.pump();
    expect(_turns(tester, arrow), closeTo(halfway, 0.0001));
    await tester.pump(const Duration(milliseconds: 40));
    expect(_turns(tester, arrow), lessThan(halfway));
    expect(_turns(tester, arrow), closeTo(_turns(tester, native), 0.0001));
    await tester.pumpAndSettle();
    expect(_turns(tester, arrow), 0);
  });

  testWidgets('reduced motion snaps to the new orientation without rotating', (
    tester,
  ) async {
    Widget app({required bool flipped, required bool reduceMotion}) =>
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(disableAnimations: reduceMotion),
              child: DetailsRotatingArrow(
                icon: Icons.arrow_upward_rounded,
                flipped: flipped,
              ),
            ),
          ),
        );

    final arrow = find.byType(DetailsRotatingArrow);
    await tester.pumpWidget(app(flipped: true, reduceMotion: false));
    expect(_turns(tester, arrow), 0.5);
    await tester.pumpWidget(app(flipped: false, reduceMotion: false));
    await tester.pump(const Duration(milliseconds: 80));
    expect(_turns(tester, arrow), allOf(greaterThan(0), lessThan(0.5)));

    await tester.pumpWidget(app(flipped: false, reduceMotion: true));
    expect(_turns(tester, arrow), 0);
    await tester.pumpWidget(app(flipped: true, reduceMotion: true));
    expect(_turns(tester, arrow), 0.5);
  });
}

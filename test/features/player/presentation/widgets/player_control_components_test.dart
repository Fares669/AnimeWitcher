import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void _noop() {}

void main() {
  testWidgets(
    '923 enlarged system type does not spill digits outside seek glyph',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(3)),
                child: const Center(
                  child: SeekIcon(forward: true, seconds: 30, size: 28),
                ),
              ),
            ),
          ),
        ),
      );
      final number = find.text('30');
      final rendered = tester.renderObject<RenderParagraph>(number);
      final glyph = tester.getRect(find.byType(SeekIcon));
      expect(rendered.textScaler.scale(10), 10);
      final line = rendered
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 2),
          )
          .single;
      final points = [
        rendered.localToGlobal(line.toRect().topLeft),
        rendered.localToGlobal(line.toRect().bottomRight),
      ];
      expect(points.every(glyph.contains), isTrue);
    },
  );

  testWidgets('player uses the same plain left back glyph as pages', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('ar'),
        home: Scaffold(
          body: PlayerTopBar(title: 'Episode', onBack: _noop),
        ),
      ),
    );

    expect(find.byIcon(Icons.arrow_back_ios_new_rounded), findsOneWidget);
  });

  testWidgets('renders the player title left-to-right', (tester) async {
    const title = 'Ore dake Level Up na Ken';
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('ar'),
        home: Scaffold(body: PlayerTopBar(title: title)),
      ),
    );

    final text = tester.widget<Text>(find.text(title));
    expect(text.textDirection, TextDirection.ltr);
    expect(text.textAlign, TextAlign.start);
  });
}

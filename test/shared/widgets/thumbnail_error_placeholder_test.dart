import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
// Match the app's Material compatibility API.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('icon-only error placeholders do not mount a wrapper Container', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_0018_BASELINE');
    final theme = ThemeData.dark();
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Wrap(
            children: [
              for (var index = 0; index < 36; index++)
                SizedBox(
                  width: 40,
                  height: 24,
                  child: ThumbnailErrorPlaceholder(
                    label: index % 3 == 0 ? null : 'Artwork $index',
                    isBackdrop: index % 3 == 1,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final placeholders = find.byType(ThumbnailErrorPlaceholder);
    expect(placeholders, findsNWidgets(36));
    final boxes = find.descendant(
      of: placeholders,
      matching: find.byType(ColoredBox),
    );
    expect(boxes, findsNWidgets(36));
    final expectedColor = Color.alphaBlend(
      theme.colorScheme.primary.withValues(alpha: 0.08),
      theme.colorScheme.surfaceContainerHighest,
    );
    expect(
      tester.widgetList<ColoredBox>(boxes).map((w) => w.color),
      everyElement(expectedColor),
    );
    expect(
      find.descendant(of: placeholders, matching: find.byType(Container)),
      findsNWidgets(baseline ? 36 : 0),
    );
    for (final icon in [
      Icons.broken_image,
      Icons.movie_outlined,
      Icons.image_not_supported_outlined,
    ]) {
      final icons = find.descendant(
        of: placeholders,
        matching: find.byIcon(icon),
      );
      expect(icons, findsNWidgets(12));
      expect(
        tester.widgetList<Icon>(icons).map((w) => w.size),
        everyElement(closeTo(19.2, 0.01)),
      );
    }
  });

  testWidgets('a tall error placeholder still shows its label', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 100,
              height: 110,
              child: ThumbnailErrorPlaceholder(label: 'Missing poster'),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Missing poster'), findsOneWidget);
    expect(find.byIcon(Icons.image_not_supported_outlined), findsOneWidget);
  });
}

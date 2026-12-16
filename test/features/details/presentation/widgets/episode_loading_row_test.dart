import 'package:animewitcher/core/utils/layout_constants.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_action_chip.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shimmer/shimmer.dart';

Widget _host(
  Widget content, {
  TextDirection direction = TextDirection.rtl,
  double scale = 1,
  bool dark = true,
}) => MaterialApp(
  theme: dark ? ThemeData.dark() : ThemeData.light(),
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(scale), disableAnimations: true),
      child: Directionality(
        textDirection: direction,
        child: Scaffold(body: Center(child: content)),
      ),
    ),
  ),
);

({Size size, Path path}) _shape(WidgetTester tester, Finder node) {
  final shimmer = tester.widget<ShimmerPlaceholder>(node);
  final size = tester.getSize(node);
  return (
    size: size,
    path: shimmer.shapeBorder.getOuterPath(Offset.zero & size),
  );
}

double _lineFraction(
  WidgetTester tester,
  Finder node, {
  required bool secondary,
}) {
  final s = _shape(tester, node);
  const avatarWidth = 140.0;
  const start = avatarWidth + LayoutConstants.spacingMd;
  final available =
      s.size.width -
      start -
      EpisodeActionChip.defaultSize -
      LayoutConstants.spacingXs;
  final y = secondary
      ? 13 * 1.2 + LayoutConstants.spacingXs + 11 * 1.2 / 2
      : 13 * 1.2 / 2;
  final hits = List.generate(
    1000,
    (i) => s.path.contains(
      Offset(s.size.width - start - (i + 0.5) * available / 1000, y),
    ),
  ).where((hit) => hit).length;
  return hits / 1000;
}

void main() {
  testWidgets('short title and varied 25–75% secondary bars stay stable', (
    tester,
  ) async {
    final rows = SizedBox(
      width: 390,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(
            10,
            (index) => EpisodeLoadingRow(index: index),
          ),
        ),
      ),
    );
    await tester.pumpWidget(_host(rows));
    final silhouettes = find.byType(ShimmerPlaceholder);
    expect(silhouettes, findsNWidgets(10)); // One layer per loading card.
    expect(find.byType(Shimmer), findsNothing); // Reduce Motion is respected.
    List<double> widths() => List.generate(
      10,
      (i) => _lineFraction(tester, silhouettes.at(i), secondary: true),
    );
    final before = widths();
    expect(before, everyElement(inInclusiveRange(0.25, 0.75)));
    expect(before.toSet().length, greaterThan(6));
    expect(
      _lineFraction(tester, silhouettes.first, secondary: false),
      closeTo(0.4, 0.002),
    );
    await tester.pumpWidget(_host(rows, dark: false));
    await tester.pumpAndSettle();
    expect(widths(), before);
    expect(tester.takeException(), isNull);
  });

  testWidgets('paired landscape rows show small action circles at the end', (
    tester,
  ) async {
    final rows = SizedBox(
      width: 760,
      child: const IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: EpisodeLoadingRow()),
            Expanded(child: EpisodeLoadingRow(index: 1, showComments: false)),
          ],
        ),
      ),
    );
    final silhouettes = find.byType(ShimmerPlaceholder);
    for (final direction in TextDirection.values) {
      await tester.pumpWidget(_host(rows, direction: direction));
      expect(tester.takeException(), isNull);
      final a = _shape(tester, silhouettes.first);
      final b = _shape(tester, silhouettes.last);
      const slot = EpisodeActionChip.defaultSize;
      final x = direction == TextDirection.rtl
          ? slot / 2
          : a.size.width - slot / 2;
      expect(a.size, b.size);
      expect(a.path.contains(Offset(x, slot / 2)), isTrue);
      expect(a.path.contains(Offset(x + 9, slot / 2)), isFalse);
      expect(a.path.contains(Offset(x, slot * 1.5 + 8)), isTrue);
      expect(b.path.contains(Offset(x, slot * 1.5 + 8)), isFalse);
    }
    expect(find.byType(InkWell), findsNothing);
  });

  testWidgets('vertical placeholder fits a real episode rail at 300% text', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 300,
          child: Builder(
            builder: (context) => SizedBox(
              height: EpisodeCard.railHeight(context, width: 300),
              child: const EpisodeLoadingRow(index: 4, vertical: true),
            ),
          ),
        ),
        scale: 3,
      ),
    );
    final s = _shape(tester, find.byType(ShimmerPlaceholder));
    const actionX = EpisodeActionChip.defaultSize / 2;
    final labelsY = s.size.width / (16 / 9) + LayoutConstants.spacingSm;
    expect(s.path.contains(Offset(s.size.width / 2, 20)), isTrue);
    expect(s.path.contains(Offset(s.size.width - 12, 20)), isTrue);
    expect(s.path.contains(Offset(actionX, labelsY + 17)), isTrue);
    expect(s.path.contains(Offset(actionX, labelsY + 59)), isTrue);
    expect(s.path.getBounds().bottom, lessThanOrEqualTo(s.size.height));
    expect(tester.takeException(), isNull);
  });
}

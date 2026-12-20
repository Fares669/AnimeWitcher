import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:animewitcher/shared/widgets/source_picker_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final compact in [false, true]) {
    for (final direction in TextDirection.values) {
      testWidgets(
        'four individual server names and actions: $compact $direction',
        (tester) async {
          const width = 300.0;
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: Directionality(
                textDirection: direction,
                child: Theme(
                  data: ThemeData.dark(),
                  child: Center(
                    child: SizedBox(
                      width: width,
                      child: SourcePickerSkeletonGroup(
                        index: 0,
                        compact: compact,
                        loadingLabel: 'Loading',
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          final surface = find.byType(ShimmerPlaceholder);
          final actual = tester.widget<ShimmerPlaceholder>(surface);
          final path = actual.shapeBorder.getOuterPath(
            Offset.zero & tester.getSize(surface),
          );
          double x(double offset) =>
              direction == TextDirection.ltr ? offset : width - offset;
          List<int> centers(double offset) {
            final result = <int>[];
            var wasInside = false;
            for (var y = 0; y < tester.getSize(surface).height; y++) {
              final inside = path.contains(Offset(x(offset), y.toDouble()));
              if (inside && !wasInside) result.add(y);
              wasInside = inside;
            }
            return result;
          }

          // Test the silhouette, rather than counting a single shimmer widget.
          // On this lane x is beyond the quality heading but inside the name.
          final actionX = compact ? 18.0 : 48.0;
          final nameX = compact ? 62.0 : 108.0;
          final gapX = compact ? 32.0 : 72.0;
          final actions = centers(actionX).skip(1); // Quality header is first.
          final names = centers(nameX);
          expect(actions, hasLength(4));
          expect(names, hasLength(4));
          for (final (row, nameStart) in names.indexed) {
            // A 24 px action and a 12 px line are vertically centered together.
            final actionStart = actions.elementAt(row);
            expect(nameStart - actionStart, inInclusiveRange(5, 7));
            expect(path.contains(Offset(x(gapX), nameStart + 6)), isFalse);
          }
          expect(find.bySemanticsLabel('Loading'), findsOneWidget);
          expect(find.byType(InkWell), findsNothing);
        },
      );
    }
  }
}

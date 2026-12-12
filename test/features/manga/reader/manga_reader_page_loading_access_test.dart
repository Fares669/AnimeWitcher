import 'dart:ui' show SemanticsRole;

import 'package:animewitcher/features/manga/reader/widgets/manga_reader_page_loading.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _loadingLabel = 'جارٍ تحميل الصفحة';

Future<void> _pumpLoading(WidgetTester tester, {double? progress}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Align(
          alignment: Alignment.topCenter,
          child: MangaReaderPageLoadingPlaceholder(progress: progress),
        ),
      ),
    ),
  );
  // The indeterminate spinner is intentionally animated.
  await tester.pump();
}

void main() {
  testWidgets(
    'R10K-024 a blind reader can identify the pending page before and during measurable progress',
    (tester) async {
      final result = <(SemanticsRole, String, TextDirection?)>[];
      for (final (progress, role) in [
        (null, SemanticsRole.loadingSpinner),
        (0.44, SemanticsRole.progressBar),
      ]) {
        await _pumpLoading(tester, progress: progress);
        final nodes = tester.semantics
            .simulatedAccessibilityTraversal()
            .map((node) => node.getSemanticsData())
            .where((data) => data.role == role);
        debugPrint(
          'reader-page-loading role=$role visible-nodes=${nodes.length}',
        );
        for (final data in nodes) {
          result.add((data.role, data.label, data.textDirection));
          debugPrint(
            'reader-page-loading label="${data.label}" '
            'value="${data.value}" direction=${data.textDirection} '
            'live=${data.flagsCollection.isLiveRegion}',
          );
          // Do not announce every page or byte report unprompted on scroll.
          expect(data.flagsCollection.isLiveRegion, isFalse);
        }
      }
      expect(result, [
        (SemanticsRole.loadingSpinner, _loadingLabel, TextDirection.rtl),
        (SemanticsRole.progressBar, _loadingLabel, TextDirection.rtl),
      ]);
    },
  );

  testWidgets(
    'R10K-025 control: determinate progress keeps its native numeric value and range',
    (tester) async {
      final progress = mangaReaderChunkProgress(
        const ImageChunkEvent(
          cumulativeBytesLoaded: 37,
          expectedTotalBytes: 100,
        ),
      );
      expect(progress, 0.37);
      await _pumpLoading(tester, progress: progress);
      final data = tester.semantics
          .simulatedAccessibilityTraversal()
          .map((node) => node.getSemanticsData())
          .singleWhere((data) => data.role == SemanticsRole.progressBar);
      expect(data.value, '37');
      expect(data.minValue, '0');
      expect(data.maxValue, '100');
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .value,
        progress,
      );
    },
  );

  testWidgets(
    'R10K-026 control: pending artwork keeps its stable viewport space and centered spinner',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 520);
      addTearDown(tester.view.reset);
      final placeholder = find.byKey(
        const ValueKey<String>('manga-reader-page-loading-placeholder'),
      );
      for (final progress in <double?>[null, 0.44]) {
        await _pumpLoading(tester, progress: progress);
        expect(tester.getSize(placeholder), const Size(320, 416));
        expect(
          tester.getCenter(find.byType(CircularProgressIndicator)),
          const Offset(160, 208),
        );
      }
    },
  );
}

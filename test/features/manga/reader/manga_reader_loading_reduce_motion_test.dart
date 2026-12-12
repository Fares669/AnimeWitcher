import 'dart:ui' show SemanticsRole;

import 'package:animewitcher/features/manga/reader/widgets/manga_reader_page_loading.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _loadingLabel = 'جارٍ تحميل الصفحة';
const _placeholder = ValueKey<String>('manga-reader-page-loading-placeholder');

Future<void> _pumpLoading(
  WidgetTester tester, {
  required bool reduceMotion,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 520);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.iOS),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(reduceMotion: reduceMotion, disableAnimations: false),
          child: const Directionality(
            textDirection: TextDirection.rtl,
            child: Align(
              alignment: Alignment.topCenter,
              child: MangaReaderPageLoadingPlaceholder(),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<List<int>> _pendingFrameCallbacks(WidgetTester tester) async {
  final counts = <int>[];
  for (final sample in const [
    Duration(milliseconds: 125),
    Duration(milliseconds: 875),
  ]) {
    // Two samples after mounting, including one after other implicit
    // transitions have settled. The fixture has no running downloads.
    await tester.pump(sample);
    counts.add(tester.binding.transientCallbackCount);
  }
  return counts;
}

void _expectLoadingSemantics(WidgetTester tester) {
  final loading = tester.semantics
      .simulatedAccessibilityTraversal()
      .map((node) => node.getSemanticsData())
      .singleWhere((data) => data.role == SemanticsRole.loadingSpinner);
  expect(loading.label, _loadingLabel);
  expect(loading.value, isEmpty);
  expect(loading.textDirection, TextDirection.rtl);
  expect(loading.flagsCollection.isLiveRegion, isFalse);
  expect(tester.getSize(find.byKey(_placeholder)), const Size(320, 416));
}

void main() {
  testWidgets(
    'R10K-048 Reduce Motion keeps the pending page recognizable without animation frames',
    (tester) async {
      await _pumpLoading(tester, reduceMotion: true);
      final counts = await _pendingFrameCallbacks(tester);
      debugPrint('reader_pending_page reduceMotion=true callbacks=$counts');
      expect(counts, [0, 0]);
      final indicator = find.byIcon(Icons.hourglass_top_rounded);
      expect(indicator, findsOneWidget);
      expect(tester.getCenter(indicator), const Offset(160, 208));
      _expectLoadingSemantics(tester);
    },
  );

  testWidgets(
    'R10K-049 control: ordinary motion keeps the animated loading indicator',
    (tester) async {
      await _pumpLoading(tester, reduceMotion: false);
      final counts = await _pendingFrameCallbacks(tester);
      debugPrint('reader_pending_page reduceMotion=false callbacks=$counts');
      for (final count in counts) {
        expect(count, greaterThan(0));
      }
      final indicator = find.byType(CircularProgressIndicator);
      expect(indicator, findsOneWidget);
      expect(tester.getCenter(indicator), const Offset(160, 208));
      _expectLoadingSemantics(tester);
    },
  );
}

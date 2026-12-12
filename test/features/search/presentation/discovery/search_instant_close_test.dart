import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_instant_results.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _result = MultimediaItem(
  title: 'قصة الغروب',
  url: '/local/wide-preview',
  posterUrl: '',
  contentType: MultimediaContentType.series,
);
const _pageLabel = 'نتائج البحث المحفوظة في الصفحة';
final _closeButton = find.byKey(const ValueKey('search-instant-close'));

class _OfflineWidePreview {
  final firstResult = FocusNode(debugLabel: 'synthetic preview result');
  final pageFocus = FocusNode(debugLabel: 'synthetic query area');
  final previewOpen = ValueNotifier(true);
  final opened = <MultimediaItem>[];
  int closeCalls = 0;
  int seeAllCalls = 0;

  void close() {
    closeCalls++;
    previewOpen.value = false;
    pageFocus.requestFocus();
  }

  void dispose() {
    firstResult.dispose();
    pageFocus.dispose();
    previewOpen.dispose();
  }
}

Future<_OfflineWidePreview> _showPreview(WidgetTester tester) async {
  final beforeArtwork = artworkFallbackEnabled.value;
  artworkFallbackEnabled.value = false;
  tester.view.physicalSize = const Size(1024, 650);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    artworkFallbackEnabled.value = beforeArtwork;
    tester.view.reset();
  });
  final preview = _OfflineWidePreview();
  addTearDown(preview.dispose);
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Column(
            children: [
              TextButton(
                focusNode: preview.pageFocus,
                onPressed: () {},
                child: const Text(_pageLabel),
              ),
              Expanded(
                child: ValueListenableBuilder<bool>(
                  valueListenable: preview.previewOpen,
                  builder: (context, visible, _) => visible
                      ? SearchInstantResults(
                          items: [_result],
                          loading: false,
                          firstFocusNode: preview.firstResult,
                          onOpen: preview.opened.add,
                          onSeeAll: () => preview.seeAllCalls++,
                          onClose: preview.close,
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return preview;
}

void _expectClosed(_OfflineWidePreview preview) {
  expect(preview.closeCalls, 1);
  expect(preview.pageFocus.hasPrimaryFocus, isTrue);
  expect(preview.opened, isEmpty);
  expect(preview.seeAllCalls, 0);
  expect(_closeButton, findsNothing);
  expect(find.text(_pageLabel), findsOneWidget);
}

void main() {
  testWidgets(
    'Search preview close: Escape closes the preview from an active result',
    (tester) async {
      final preview = await _showPreview(tester);
      preview.firstResult.requestFocus();
      await tester.pumpAndSettle();
      expect(preview.firstResult.hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      debugPrint(
        'Search close: Escape from result closeCalls=${preview.closeCalls}',
      );
      _expectClosed(preview);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(preview.closeCalls, 1);
    },
  );

  testWidgets(
    'Search preview close: The Arabic close action identifies what closes',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await _showPreview(tester);
        final close = find.bySemanticsLabel(RegExp('^إغلاق معاينة البحث'));
        debugPrint(
          'Search close: Arabic named actions=${close.evaluate().length}',
        );
        expect(close, findsOneWidget);
        final data = tester.getSemantics(close).getSemanticsData();
        expect(data.hasAction(SemanticsAction.tap), isTrue);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Search preview close: Pointer Close still keeps the Search page',
    (tester) async {
      final preview = await _showPreview(tester);
      await tester.tap(_closeButton);
      await tester.pumpAndSettle();
      _expectClosed(preview);
    },
  );

  testWidgets(
    'Search preview close: Other keys leave the real result actionable',
    (tester) async {
      final preview = await _showPreview(tester);
      preview.firstResult.requestFocus();
      await tester.pumpAndSettle();
      expect(preview.firstResult.hasPrimaryFocus, isTrue);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      try {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }
      await tester.pumpAndSettle();
      expect(preview.closeCalls, 0);
      expect(_closeButton, findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(preview.opened, [_result]);
      expect(preview.seeAllCalls, 0);
    },
  );
}

import 'dart:async';
import 'dart:collection';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/shared/widgets/catalog_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(int row) => MultimediaItem(
  title: 'Row $row',
  url: 'https://fixture.invalid/$row',
  posterUrl: '',
);

class _CountedRows extends ListBase<MultimediaItem> {
  final values = [for (var index = 0; index < 60; index++) _item(index)];
  int lastReads = 0;
  @override
  int get length => values.length;

  @override
  set length(int value) => throw UnsupportedError('read-only');

  @override
  MultimediaItem operator [](int index) {
    if (index == values.length - 1) lastReads++;
    return values[index];
  }

  @override
  void operator []=(int index, MultimediaItem value) =>
      throw UnsupportedError('read-only');
}

void main() {
  testWidgets('View All layout-only changes preserve request and scroll state', (
    tester,
  ) async {
    final originalFallback = artworkFallbackEnabled.value;
    artworkFallbackEnabled.value = false;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.reset();
      artworkFallbackEnabled.value = originalFallback;
    });
    final offsets = <int>[];
    Future<ProviderMediaPage> load(int offset) async {
      offsets.add(offset);
      return ProviderMediaPage(
        items: [for (var index = 0; index < 60; index++) _item(index)],
        nextOffset: 60,
        hasMore: false,
      );
    }

    Widget layout({required bool forced}) => MaterialApp(
      home: ViewAllScreen(
        title: 'Layout-invariant catalogue',
        initialMediaList: const [],
        category: ViewAllCategory.providerContent,
        loadPage: load,
        forcePortrait: forced,
      ),
    );
    await tester.pumpWidget(layout(forced: true));
    await tester.pumpAndSettle();
    expect(offsets, [0]);
    final controller = tester
        .widget<GridView>(find.byType(GridView))
        .controller!;
    controller.jumpTo(780);
    await tester.pumpAndSettle();
    expect(controller.offset, 780);
    await tester.pumpWidget(layout(forced: false));
    await tester.pumpAndSettle();
    debugPrint(
      'NAV0709 provider_requests=${offsets.length} axis_offset=${controller.offset}',
    );
    expect(offsets, [0]);
    expect(controller.offset, 780);
  });

  testWidgets('standalone View All does not seed an unused provider copy', (
    tester,
  ) async {
    final oldFallback = artworkFallbackEnabled.value;
    artworkFallbackEnabled.value = false;
    tester.view.physicalSize = const Size(390, 430);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.reset();
      artworkFallbackEnabled.value = oldFallback;
    });
    final rows = _CountedRows();
    await tester.pumpWidget(
      MaterialApp(
        home: ViewAllScreen(
          title: 'Standalone catalogue',
          initialMediaList: rows,
          category: ViewAllCategory.trending,
          forcePortrait: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Row 0'), findsWidgets);
    expect(find.text('Row 59'), findsNothing);
    final beforeScroll = rows.lastReads;
    debugPrint('NAV0699 offscreen_last_seed_reads=$beforeScroll');
    expect(beforeScroll, 0);
    final scroll = tester.widget<GridView>(find.byType(GridView)).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('Row 59'), findsWidgets);
    expect(rows.lastReads, greaterThan(beforeScroll));
  });

  testWidgets('View All creates the full error panel only when it is needed', (
    tester,
  ) async {
    final oldFallback = artworkFallbackEnabled.value;
    artworkFallbackEnabled.value = false;
    addTearDown(() => artworkFallbackEnabled.value = oldFallback);
    var requests = 0;
    final firstPage = <MultimediaItem>[];
    final pending = Completer<ProviderMediaPage>();
    Future<ProviderMediaPage> load(int offset) async {
      requests++;
      if (requests == 1) return pending.future;
      return ProviderMediaPage(
        items: [_item(7)],
        nextOffset: 1,
        hasMore: false,
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: ViewAllScreen(
          title: 'Provider catalogue',
          initialMediaList: firstPage,
          category: ViewAllCategory.providerContent,
          loadPage: load,
          forcePortrait: true,
        ),
      ),
    );
    final body = find.byType(CatalogBody);
    final loadingHadErrorPanel =
        tester.widget<CatalogBody>(body).errorWidget != null;
    debugPrint('NAV0700 pre_error_config_allocated=$loadingHadErrorPanel');
    expect(loadingHadErrorPanel, isFalse);
    pending.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(tester.widget<CatalogBody>(body).errorWidget, isNotNull);
    expect(find.text('تعذر تحميل النتائج.'), findsOneWidget);
    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(tester.widget<CatalogBody>(body).errorWidget, isNull);
    expect(find.text('Row 7'), findsWidgets);
  });
}

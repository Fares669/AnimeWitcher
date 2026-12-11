import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_paged_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/manga_image_fixtures.dart';

const _tailKey = ValueKey<String>('fixture-tail');
final _view = find.byType(PageView);
Finder _art(int index) => find.byWidgetPredicate(
  (widget) => widget is MangaPageImage && widget.page.index == index,
  skipOffstage: false,
);

Future<PageController> _reader(WidgetTester t, {required int page}) async {
  final folder = Directory.systemTemp.createTempSync('reader-late-sizes-');
  addTearDown(() => folder.deleteSync(recursive: true));
  final pages = <MangaPage>[
    for (var i = 0; i < 4; i++)
      MangaPage(
        index: i,
        imageUrl: (File(
          '${folder.path}/art-$i.gif',
        )..writeAsBytesSync(tinyMangaJpeg)).uri.toString(),
      ),
  ];
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MangaPagedReader(
          pages: pages,
          initialPage: page,
          rtl: true,
          onPageChanged: (_) {},
          settings: const MangaReaderSettings(
            splitWidePages: true,
            pagePreloadAmount: 0,
          ),
          trailingPage: const Center(
            child: Text('الفصل التالي', key: _tailKey),
          ),
        ),
      ),
    ),
  );
  await t.pump();
  return t.widget<PageView>(_view).controller!;
}

Future<void> _newDimensions(WidgetTester t, int index) async {
  // Explicit delivery models the completion order negotiated by the image
  // backend, while the actual PageView, reader and mounted row receive it.
  expect(_art(index), findsWidgets);
  t.widget<MangaPageImage>(_art(index).first).onImageSize!(const Size(100, 40));
  await t.pump();
  await t.pump();
}

void main() {
  testWidgets(
    'reader C793: late neighbouring dimensions cannot rewind the active second half',
    (t) async {
      final pager = await _reader(t, page: 1);
      await _newDimensions(t, 1);
      pager.jumpTo(pager.position.viewportDimension * 2.2);
      await t.pump();
      expect(pager.page!.round(), 2);
      await _newDimensions(t, 2);
      expect(
        pager.page!.round(),
        2,
        reason: 'artwork at source index 1 must stay on the second half',
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C794: late final artwork dimensions cannot close the open chapter transition',
    (t) async {
      final pager = await _reader(t, page: 3);
      pager.jumpTo(pager.position.viewportDimension * 3.8);
      await t.pump();
      expect(find.byKey(_tailKey).hitTestable(), findsOneWidget);
      await _newDimensions(t, 3);
      expect(pager.page, 5);
      expect(find.byKey(_tailKey).hitTestable(), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}

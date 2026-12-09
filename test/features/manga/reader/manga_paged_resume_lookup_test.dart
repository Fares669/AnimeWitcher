import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_paged_reader.dart';
// The reader's widget harness uses Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (singleFirst, rtl, index, left, right) in [
    (false, false, 88, 176, 177),
    (true, true, 89, 177, 178),
  ]) {
    testWidgets(
      'paged resume locates the expected spread (singleFirst=$singleFirst)',
      (tester) async {
        final pages = List.generate(
          180,
          (i) => MangaPage(index: i, imageUrl: 'fixture:$i'),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: MangaPagedReader(
              pages: pages,
              initialPage: 177,
              rtl: rtl,
              doublePage: true,
              settings: MangaReaderSettings(
                doublePageSingleFirstPage: singleFirst,
              ),
              pageBuilder: (context, page) => Text('page-${page.index}'),
              onPageChanged: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        final view = tester.widget<PageView>(find.byType(PageView));
        expect(view.controller!.initialPage, index);
        expect(find.text('page-$left').hitTestable(), findsOneWidget);
        expect(find.text('page-$right').hitTestable(), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}

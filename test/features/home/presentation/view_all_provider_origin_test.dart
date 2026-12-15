import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(String title, String url) =>
    MultimediaItem(title: title, url: url, posterUrl: '');

void main() {
  testWidgets(
    'View All preserves external keys across a provider page append',
    (tester) async {
      tester.view.physicalSize = const Size(1260, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const wit = 'https://witanime.site/anime/%D8%A7/';
      const arab = 'https://anime3rb.com/titles/fixture';
      const nativeKey = 'animewitcher:watch:fixture';
      const nested =
          'https://witanime.site/https://animewitcher.com/watch/fixture';
      const userInfo = 'https://witanime.site@ANIMEWITCHER.com/watch/%66ixture';
      final rows = [
        _item('Witanime first', '  $wit  '),
        _item('Anime3rb first', arab),
        _item('Native first', 'https://animewitcher.com/watch/fixture'),
      ];
      final distinctRows = [
        _item('Witanime distinct', '$wit?season=2'),
        _item('Anime3rb distinct', '$arab?episode=2'),
        _item('Nested native-looking path', nested),
        _item(
          'External prefix lookalike',
          'https://witanime.site.evil/watch/fixture',
        ),
      ];
      final page = Completer<ProviderMediaPage>();
      final offsets = <int>[];
      final opened = <MultimediaItem>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ViewAllScreen(
            title: 'Mixed provider catalog',
            initialMediaList: rows,
            category: ViewAllCategory.providerContent,
            initialOffset: 3,
            forcePortrait: true,
            onTap: opened.add,
            loadPage: (offset) async {
              offsets.add(offset);
              return page.future;
            },
          ),
        ),
      );
      await tester.pump();
      expect(offsets, [3]);
      final cards = find.byType(MultimediaCard);
      Finder cardNamed(String title) => find.byWidgetPredicate(
        (widget) => widget is MultimediaCard && widget.title == title,
      );
      List<Key?> cardKeys() => tester
          .widgetList<MultimediaCard>(cards)
          .map((card) => card.key)
          .toList();
      final initialKeys = cardKeys();
      expect(initialKeys, hasLength(rows.length));
      expect(initialKeys.last, const ValueKey<String>(nativeKey));

      page.complete(
        ProviderMediaPage(
          items: [
            _item('Duplicate Witanime', wit),
            _item('Duplicate Anime3rb', arab),
            _item(
              'Canonical native alias',
              'https://ANIMEWITCHER.com/watch/%66ixture',
            ),
            _item('Noncanonical user-info URL', userInfo),
            ...distinctRows,
          ],
          nextOffset: 10,
          hasMore: false,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final appendedKeys = cardKeys();
      expect(appendedKeys.take(rows.length), initialKeys);
      expect(appendedKeys, hasLength(rows.length + distinctRows.length + 1));
      expect(appendedKeys.toSet(), hasLength(appendedKeys.length));
      expect(
        appendedKeys.where((key) => key == const ValueKey(nativeKey)),
        hasLength(1),
      );
      expect(find.text('Duplicate Witanime'), findsNothing);
      expect(find.text('Duplicate Anime3rb'), findsNothing);
      expect(find.text('Canonical native alias'), findsNothing);
      expect(cardNamed('Noncanonical user-info URL'), findsOneWidget);
      await tester.tap(cardNamed('Nested native-looking path').hitTestable());
      expect(opened.single, same(distinctRows[2]));
      // No additional request or key change after settling.
      await tester.pumpAndSettle();
      expect(offsets, [3]);
    },
  );
}

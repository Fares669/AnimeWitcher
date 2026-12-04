import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/more/presentation/coming_soon_screen.dart';
import 'package:animewitcher/features/more/presentation/seasons_screen.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _CatalogFixture extends AnimeWitcherNativeProvider {
  _CatalogFixture() : super(Dio(), SettingsRepository(StorageService()));

  static const count = 60;
  final offsets = <int>[];
  final pageTwo = Completer<ProviderMediaPage>();
  final metadata = {
    for (var i = 0; i < count; i++)
      i: <String, String>{'awMalScore': '7.1', 'malId': '77'},
  };

  @override
  Future<AnimeWitcherSeasonConfig> getSeasonConfig() async =>
      const AnimeWitcherSeasonConfig(
        past: 'Past',
        current: 'This season',
        next: 'Next',
      );

  @override
  Future<ProviderMediaPage> getSeasonPage(
    String season, {
    int offset = 0,
    int limit = 30,
  }) => _page(offset);

  @override
  Future<ProviderMediaPage> getUpcomingPage({
    int offset = 0,
    CancelToken? cancelToken,
  }) => _page(offset);

  Future<ProviderMediaPage> _page(int offset) async {
    offsets.add(offset);
    if (offset > 0) return pageTwo.future;
    return ProviderMediaPage(
      items: [
        for (var index = 0; index < count; index++)
          MultimediaItem(
            title: '$index',
            url: 'https://fixture.invalid/$index',
            posterUrl: '',
            syncData: metadata[index],
          ),
      ],
      nextOffset: count,
      hasMore: true,
    );
  }
}

Map<String, MultimediaCard> _visibleCards(WidgetTester tester) => {
  for (final card in tester.widgetList<MultimediaCard>(
    find.byType(MultimediaCard).hitTestable(),
  ))
    card.heroTag: card,
};

({int common, int replacements}) _replacements(
  Map<String, MultimediaCard> before,
  Map<String, MultimediaCard> after, {
  String? except,
}) {
  final sameContent = before.entries.where(
    (entry) => entry.key != except && after.containsKey(entry.key),
  );
  return (
    common: sameContent.length,
    replacements: sameContent
        .where((entry) => !identical(entry.value, after[entry.key]))
        .length,
  );
}

void main() {
  const baseline = bool.fromEnvironment('AW_CATALOG_REBUILD_BASELINE');
  for (final scenario in [
    ('upcoming', const ComingSoonScreen()),
    ('season', const SeasonsScreen()),
  ]) {
    testWidgets('${scenario.$1} append keeps unchanged visible poster rows', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final provider = _CatalogFixture();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [activeProviderProvider.overrideWithValue(provider)],
          child: MaterialApp(home: scenario.$2),
        ),
      );
      await tester.pumpAndSettle();
      final grid = tester.widget<ScrollView>(
        find
            .byWidgetPredicate(
              (widget) =>
                  widget is ScrollView && widget.controller?.hasClients == true,
            )
            .hitTestable()
            .first,
      );
      final scroll = grid.controller!.position;
      scroll.jumpTo(scroll.maxScrollExtent - 520);
      await tester.pump();
      expect(provider.offsets, [0]);
      final before = _visibleCards(tester);

      final target = scroll.maxScrollExtent - 485;
      scroll.jumpTo(target);
      await tester.pump();
      expect(provider.offsets, [0, _CatalogFixture.count]);
      final pending = _visibleCards(tester);
      final mid = _replacements(before, pending);

      final changed = pending.values.elementAt(pending.length ~/ 2);
      final metadata = provider.metadata[int.parse(changed.title)]!;
      expect(changed.catalogRating?.score, 7.1);
      expect(changed.malId, 77);
      metadata['awMalScore'] = '9.3';
      metadata['malId'] = '88';

      provider.pageTwo.complete(
        ProviderMediaPage(
          items: [
            MultimediaItem(
              title: 'Appended title',
              url: 'https://fixture.invalid/appended',
              posterUrl: '',
            ),
          ],
          nextOffset: _CatalogFixture.count + 1,
          hasMore: false,
        ),
      );
      await tester.pumpAndSettle();
      final after = _visibleCards(tester);
      final done = _replacements(pending, after, except: changed.heroTag);
      expect(after[changed.heroTag]?.catalogRating?.score, 9.3);
      expect(after[changed.heroTag]?.malId, 88);
      expect(scroll.pixels, closeTo(target, 0.1));

      debugPrint(
        'METRIC ${scenario.$1}_poster_replacements='
        '${mid.replacements + done.replacements} '
        'unchanged_visible_opportunities=${mid.common + done.common}',
      );
      expect(mid.common, greaterThan(3));
      expect(done.common, greaterThan(3));
      expect(mid.replacements, baseline ? mid.common : 0);
      expect(done.replacements, baseline ? done.common : 0);

      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('Appended title').hitTestable(), findsWidgets);
      expect(provider.offsets, [0, _CatalogFixture.count]);
      expect(tester.takeException(), isNull);
    });
  }
}

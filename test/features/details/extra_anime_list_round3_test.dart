import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/details/presentation/extra_anime_list_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(String title, {String? provider}) => MultimediaItem(
  title: title,
  url: 'https://animewitcher.com/anime/$title',
  posterUrl: '',
  provider: provider,
);

class _CatalogFixture {
  final requests = <Completer<List<MultimediaItem>>>[];
  final source = ValueNotifier(_item('root'));
  final tab = ValueNotifier('related');
  final provider = AnimeWitcherNativeProvider(
    Dio(),
    SettingsRepository(StorageService()),
  );
  Future<List<MultimediaItem>> load(AnimeWitcherProvider itemProvider) {
    expect(itemProvider, same(provider));
    final gate = Completer<List<MultimediaItem>>();
    requests.add(gate);
    return gate.future;
  }

  Future<void> start(WidgetTester t, {bool missing = false}) async {
    addTearDown(source.dispose);
    addTearDown(tab.dispose);
    await t.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          itemSourceProvider(null).overrideWithValue(missing ? null : provider),
          itemSourceProvider('missing').overrideWithValue(null),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: ListenableBuilder(
            listenable: Listenable.merge([source, tab]),
            builder: (_, _) => ExtraAnimeListScreen(
              source: source.value,
              title: 'نتائج ${tab.value}',
              emptyMessage: 'لا توجد عناوين',
              keyPrefix: tab.value,
              showRelationBadge: tab.value == 'related',
              load: load,
            ),
          ),
        ),
      ),
    );
    await t.pump();
  }

  Future<void> answer(
    WidgetTester t,
    int index,
    List<MultimediaItem> items,
  ) async {
    requests[index].complete(items);
    await t.pumpAndSettle();
  }

  Future<void> fail(WidgetTester t, int index) async {
    requests[index].completeError(StateError('Failure at fixture endpoint'));
    await t.pumpAndSettle();
  }

  Future<void> refresh(WidgetTester t) async {
    // The route's real RefreshIndicator callback, after the platform drag
    // animation, so the fixture measures response handling independently.
    unawaited(
      t.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh(),
    );
    await t.pump();
  }
}

Finder _card(String title) => find.byWidgetPredicate(
  (widget) => widget is MultimediaCard && widget.title == title,
);

void main() {
  testWidgets(
    'C403 failed refresh preserves result posters and offers visible recovery',
    (t) async {
      final fixture = _CatalogFixture();
      await fixture.start(t);
      await fixture.answer(t, 0, [_item('Existing title')]);
      await fixture.refresh(t);
      await fixture.fail(t, 1);
      expect(_card('Existing title'), findsOneWidget);
      expect(find.text('تعذر تحديث النتائج'), findsOneWidget);
      final retry = find.byTooltip('إعادة محاولة تحديث النتائج');
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry);
      await t.pump();
      await fixture.answer(t, 2, [_item('Refreshed title')]);
      expect(_card('Refreshed title'), findsOneWidget);
      expect(_card('Existing title'), findsNothing);
      expect(retry, findsNothing);
    },
  );

  testWidgets(
    'C404 switching related to similar on the same title replaces stale cards',
    (t) async {
      final fixture = _CatalogFixture();
      await fixture.start(t);
      await fixture.answer(t, 0, [_item('Related result')]);
      fixture.tab.value = 'similar';
      await t.pump();
      await t.pump();
      expect(fixture.requests, hasLength(2));
      expect(find.byType(AnimePosterShimmer), findsWidgets);
      expect(_card('Related result'), findsNothing);
      await fixture.answer(t, 1, [_item('Similar result')]);
      expect(_card('Similar result'), findsOneWidget);
      expect(find.byKey(const ValueKey('similar-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('related-0')), findsNothing);
    },
  );

  testWidgets(
    'C405 pending related result is ignored when the same title opens similar',
    (t) async {
      final fixture = _CatalogFixture();
      await fixture.start(t);
      fixture.tab.value = 'similar';
      await t.pump();
      await t.pump();
      expect(fixture.requests, hasLength(2));
      await fixture.answer(t, 1, [_item('Current results')]);
      await fixture.answer(t, 0, [_item('Late related results')]);
      expect(_card('Current results'), findsOneWidget);
      expect(_card('Late related results'), findsNothing);
    },
  );

  testWidgets(
    'C406 provider disappearance is not reported as an empty result',
    (t) async {
      final fixture = _CatalogFixture();
      await fixture.start(t, missing: true);
      await t.pumpAndSettle();
      expect(fixture.requests, isEmpty);
      expect(find.text('تعذر تحميل النتائج'), findsOneWidget);
      expect(find.text('لا توجد عناوين'), findsNothing);
    },
  );

  testWidgets(
    'C407 an initially failed query can recover to a truthful empty state',
    (t) async {
      final fixture = _CatalogFixture();
      await fixture.start(t);
      await fixture.fail(t, 0);
      expect(find.textContaining('fixture endpoint'), findsNothing);
      await t.tap(find.text('إعادة المحاولة'));
      await t.pump();
      await fixture.answer(t, 1, []);
      expect(find.text('لا توجد عناوين'), findsOneWidget);
      expect(find.text('تعذر تحميل النتائج'), findsNothing);
    },
  );

  testWidgets(
    'C408 existing posters are preserved while a refresh is pending',
    (t) async {
      final fixture = _CatalogFixture();
      await fixture.start(t);
      await fixture.answer(t, 0, [_item('Existing title')]);
      await fixture.refresh(t);
      expect(_card('Existing title'), findsOneWidget);
      expect(find.byType(AnimePosterShimmer), findsNothing);
      await fixture.answer(t, 1, []);
      expect(_card('Existing title'), findsNothing);
    },
  );

  testWidgets(
    'C409 failed source request cannot paint over the newly selected title',
    (t) async {
      final fixture = _CatalogFixture();
      await fixture.start(t);
      fixture.source.value = _item('different-root');
      await t.pump();
      await t.pump();
      await fixture.answer(t, 1, [_item('New result')]);
      await fixture.fail(t, 0);
      expect(_card('New result'), findsOneWidget);
      expect(find.text('تعذر تحميل النتائج'), findsNothing);
      expect(find.text('تعذر تحديث النتائج'), findsNothing);
    },
  );

  testWidgets(
    'C410 provider change clears previous results instead of misrouting cards',
    (t) async {
      final fixture = _CatalogFixture();
      await fixture.start(t);
      await fixture.answer(t, 0, [_item('Existing title')]);
      fixture.source.value = _item('root', provider: 'missing');
      await t.pumpAndSettle();
      expect(_card('Existing title'), findsNothing);
      expect(find.text('تعذر تحميل النتائج'), findsOneWidget);
      expect(fixture.requests, hasLength(1));
    },
  );
}

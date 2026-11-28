import 'dart:async';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_anime_news.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

ProviderNewsPage _page(
  String animeId, {
  int offset = 0,
  int count = 1,
  bool more = false,
}) => ProviderNewsPage(
  items: List.generate(count, (i) {
    final id = '$animeId-${offset + i}';
    return NewsItem(
      id: id,
      title: id,
      imageUrl: '',
      newsUrl: 'https://example.test/$id',
      animeId: animeId,
    );
  }),
  nextOffset: offset + 10,
  hasMore: more,
);

Widget _app(Widget body, {List<NavigatorObserver> observers = const []}) =>
    ProviderScope(
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        navigatorObservers: observers,
        home: Scaffold(body: body),
      ),
    );

class _NewsObserver extends NavigatorObserver {
  late Route<dynamic> topRoute;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    topRoute = route;
  }
}

class _FixtureCatalog extends AnimeWitcherNativeProvider {
  _FixtureCatalog() : super(Dio(), SettingsRepository(StorageService()));
  final ids = <String>[];

  @override
  Future<ProviderNewsPage> getAnimeNewsPage(
    String animeId, {
    int offset = 0,
  }) async {
    ids.add(animeId);
    return _page(animeId);
  }
}

void main() {
  testWidgets(
    'waits for viewport, requests once, and keeps pagination scoped',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final offsets = <int>[];
      final scroller = ScrollController();
      addTearDown(scroller.dispose);
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            controller: scroller,
            child: Column(
              children: [
                const SizedBox(height: 1600),
                DetailsAnimeNewsSection(
                  animeId: 'naruto',
                  animeTitle: 'ناروتو',
                  loadPage: (offset) async {
                    offsets.add(offset);
                    return _page(
                      'naruto',
                      offset: offset,
                      count: offset == 0 ? 10 : 1,
                      more: offset == 0,
                    );
                  },
                ),
                const SizedBox(height: 240),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(offsets, isEmpty);
      scroller.jumpTo(scroller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(offsets, [0]);
      expect(find.text('أخبار الأنمي'), findsOneWidget);
      expect(find.byIcon(Icons.link_rounded), findsNothing);
      await tester.tap(find.text('عرض المزيد'));
      await tester.pumpAndSettle();
      expect(find.byType(NewsListScreen), findsOneWidget);
      expect(find.text('أخبار ناروتو'), findsOneWidget);
      expect(offsets, [0]);
      final list = tester.widget<ListView>(find.byType(ListView));
      list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(offsets, [0, 10]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'old results cannot replace a new anime and empty/error rails disappear',
    (tester) async {
      final oldResult = Completer<ProviderNewsPage>();
      Widget section(String id, Future<ProviderNewsPage> Function(int) load) =>
          _app(
            DetailsAnimeNewsSection(
              animeId: id,
              animeTitle: id,
              loadPage: load,
            ),
          );
      await tester.pumpWidget(section('old', (_) => oldResult.future));
      await tester.pumpWidget(section('new', (_) async => _page('new')));
      await tester.pumpAndSettle();
      oldResult.complete(_page('old'));
      await tester.pumpAndSettle();
      expect(find.text('new-0'), findsOneWidget);
      expect(find.text('old-0'), findsNothing);
      expect(find.text('عرض المزيد'), findsNothing);

      for (final fail in [false, true]) {
        await tester.pumpWidget(
          section('empty-$fail', (_) async {
            if (fail) throw StateError('offline');
            return _page('empty', count: 0);
          }),
        );
        await tester.pumpAndSettle();
        expect(find.text('أخبار الأنمي'), findsNothing);
        expect(find.byType(NewsCard), findsNothing);
        expect(tester.getSize(find.byType(DetailsAnimeNewsSection)).height, 0);
      }
    },
  );

  testWidgets('same article opens its URL and comments for that news document', (
    tester,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final observer = _NewsObserver();
    await tester.pumpWidget(
      _app(
        DetailsAnimeNewsSection(
          animeId: 'series',
          animeTitle: 'عنوان',
          loadPage: (_) async => _page('series'),
        ),
        observers: [observer],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('series-0'));
    await tester.pump();
    expect(calls.single.arguments['url'], 'https://example.test/series-0');

    await tester.tap(find.byIcon(Icons.chat_bubble_outline_rounded));
    // Inspect the route before mounting a live account-backed comments screen.
    final route = observer.topRoute as MaterialPageRoute<void>;
    final target = (route.builder(
      tester.element(find.byType(NewsCard)),
    ) as AnimeWitcherCommentsScreen).target;
    expect(target.sourceDocumentPath, 'news/series-0');
    expect(target.collectionPath, 'news/series-0/comments');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a saved native item resolves its own catalog and decodes its ID once',
    (tester) async {
      final catalog = _FixtureCatalog();
      await tester.pumpWidget(
        _app(
          ProviderScope(
            overrides: [
              itemSourceProvider(animeWitcherNativeProviderId)
                  .overrideWithValue(catalog),
            ],
            child: DetailsAnimeNews(
              item: MultimediaItem(
                title: 'Shared title',
                provider: 'Local',
                posterUrl: '',
                contentType: MultimediaContentType.anime,
                url: 'https://animewitcher.com/watch/literal%2520id',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(catalog.ids, ['literal%20id']);
      expect(find.text('literal%20id-0'), findsOneWidget);
    },
  );

  testWidgets('other providers never expose the Anime Witcher section', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        DetailsAnimeNews(
          item: MultimediaItem(
            title: 'Different source',
            provider: 'other',
            posterUrl: '',
            contentType: MultimediaContentType.anime,
            url: 'https://animewitcher.com/watch/same-id',
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(DetailsAnimeNewsSection), findsNothing);
  });
}

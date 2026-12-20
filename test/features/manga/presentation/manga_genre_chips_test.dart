import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_genre_chips.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

class _Catalog extends AnimeWitcherNativeProvider {
  _Catalog(this.packageName, this.replies)
    : super(Dio(), SettingsRepository(StorageService()));

  @override
  final String packageName;
  final List<Object> replies;
  CancelToken? lastToken;
  final calls = <({int offset, String query, Set<String> genres})>[];

  @override
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    calls.add((offset: offset, query: query, genres: filters.genres));
    lastToken = cancelToken;
    final next = replies.removeAt(0);
    if (next is! ProviderMediaPage) throw next;
    return next;
  }
}

final class _Manager extends ExtensionManager {
  _Manager(this.catalogs);
  final List<AnimeWitcherProvider> catalogs;

  @override
  List<AnimeWitcherProvider> build() => catalogs;
}

ProviderMediaPage _page(List<String> ids, int next, {bool more = false}) {
  return ProviderMediaPage(
    items: [
      for (final id in ids)
        MultimediaItem(
          title: 'مانجا $id',
          url: 'https://example.test/manga/$id',
          posterUrl: '',
          contentType: MultimediaContentType.manga,
        ),
    ],
    nextOffset: next,
    hasMore: more,
  );
}

Future<void> _openApp(
  WidgetTester tester,
  List<AnimeWitcherProvider> sources, {
  String sourceId = 'original',
  Locale locale = const Locale('ar'),
}) async {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => Scaffold(
          body: Center(
            child: MangaGenreChips(
              genres: const ['خيال', 'مغامرات'],
              sourceId: sourceId,
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/manga-details',
        builder: (_, state) {
          final item = (state.extra! as MangaDetailsRouteExtra).item;
          return Scaffold(
            body: Text('تفاصيل: ${item.title} (${item.provider})'),
          );
        },
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        extensionManagerProvider.overrideWith(() => _Manager(sources)),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('English genre labels leave catalogue filters unchanged', (
    tester,
  ) async {
    final original = _Catalog('original', [
      _page(['1'], 1),
    ]);
    await _openApp(tester, [original], locale: const Locale('en'));

    final chip = find.widgetWithText(ActionChip, 'Fantasy');
    expect(chip, findsOneWidget);
    expect(original.calls, isEmpty);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ViewAllScreen>(find.byType(ViewAllScreen)).title,
      'Fantasy',
    );
    expect(original.calls.single.genres, {'خيال'});
    expect(original.calls.single.query, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a genre opens only its source, pages and opens manga details', (
    tester,
  ) async {
    final other = _Catalog('other', []);
    final original = _Catalog('original', [
      _page(['1', '2'], 7, more: true),
      _page(['2', '3'], 11),
    ]);
    await _openApp(tester, [other, original]);
    expect(original.calls, isEmpty);

    final tag = find.byKey(const ValueKey('manga-genre-خيال'));
    await tester.tap(tag);
    await tester.pumpAndSettle();
    expect(find.byType(ViewAllScreen), findsOneWidget);
    expect(original.calls.map((c) => c.offset), [0, 7]);
    expect(
      original.calls.every((c) => c.query.isEmpty && c.genres.single == 'خيال'),
      isTrue,
    );
    expect(other.calls, isEmpty);
    // The overlap is displayed once even though its key is provider-scoped.
    Finder cardNamed(String title) => find.byWidgetPredicate(
      (widget) => widget is MultimediaCard && widget.title == title,
    );
    expect(cardNamed('مانجا 2'), findsOneWidget);
    expect(
      tester.getCenter(cardNamed('مانجا 1')).dx,
      greaterThan(tester.getCenter(cardNamed('مانجا 2')).dx),
    );
    await tester.tap(cardNamed('مانجا 3').hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('تفاصيل: مانجا 3 (original)'), findsOneWidget);

    GoRouter.of(tester.element(find.text('تفاصيل: مانجا 3 (original)'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('مانجا 3'), findsWidgets);
    expect(original.calls, hasLength(2));
    expect(original.lastToken!.isCancelled, isFalse);
    Navigator.of(tester.element(find.byType(ViewAllScreen))).pop();
    await tester.pumpAndSettle();
    expect(tag, findsOneWidget);
    expect(original.lastToken!.isCancelled, isTrue);
  });

  testWidgets('failure is retryable and distinct from an empty genre', (
    tester,
  ) async {
    final original = _Catalog('original', [
      StateError('offline'),
      _page([], 0),
    ]);
    await _openApp(tester, [original]);
    await tester.tap(find.text('مغامرات'));
    await tester.pumpAndSettle();
    expect(original.calls, hasLength(1));
    expect(find.text('لم يتم العثور على نتائج.'), findsNothing);
    final retry = find.byIcon(Icons.refresh_rounded);
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(original.calls.map((c) => c.offset), [0, 0]);
    expect(find.text('لم يتم العثور على نتائج.'), findsOneWidget);
  });

  testWidgets(
    'an unavailable source retains its labels without switching catalogs',
    (tester) async {
      final other = _Catalog('other', []);
      await _openApp(tester, [other], sourceId: 'missing');
      final chip = tester.widget<ActionChip>(
        find.byKey(const ValueKey('manga-genre-خيال')),
      );
      expect(chip.onPressed, isNull);
      expect(other.calls, isEmpty);
    },
  );
}
